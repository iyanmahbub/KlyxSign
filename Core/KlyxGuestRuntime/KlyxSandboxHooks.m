/*
 * KlyxSandboxHooks.m
 * Core/KlyxGuestRuntime
 *
 * Clean-room Objective-C (ARC) + Mach-O GOT rebinding hooks isolating guest
 * containers inside KlyxSign on iOS 16.0+:
 *   1. `NSBundle.mainBundle` & bundle metadata redirection
 *   2. `NSHomeDirectory`, `NSTemporaryDirectory`, `NSSearchPathForDirectoriesInDomains`,
 *      and `NSFileManager` URLs (`Documents`, `Library`, `Caches`, `tmp`)
 *   3. `NSUserDefaults.standardUserDefaults` suite scoping
 *   4. `SecItemAdd`, `SecItemCopyMatching`, `SecItemUpdate`, `SecItemDelete`
 *      per-container Keychain namespace isolation
 */

#import "KlyxSandboxHooks.h"

#import <Security/Security.h>
#import <mach/mach.h>
#import <mach-o/dyld.h>
#import <mach-o/loader.h>
#import <mach-o/nlist.h>
#import <objc/runtime.h>
#import <stdlib.h>
#import <string.h>
#import <unistd.h>

static NSBundle *g_guestMainBundle = nil;
static NSString *g_guestBundleID = nil;
static NSString *g_sandboxRootPath = nil;
static NSString *g_containerUUID = nil;
static NSUserDefaults *g_guestStandardDefaults = nil;
static BOOL g_hooksInstalled = NO;

/* Original C function pointers populated during GOT rebinding. */
static NSString *(*orig_NSHomeDirectory)(void) = NULL;
static NSString *(*orig_NSTemporaryDirectory)(void) = NULL;
static NSArray<NSString *> *(*orig_NSSearchPathForDirectoriesInDomains)(
    NSSearchPathDirectory, NSSearchPathDomainMask, BOOL
) = NULL;
static OSStatus (*orig_SecItemAdd)(CFDictionaryRef, CFTypeRef _Nullable *) = NULL;
static OSStatus (*orig_SecItemCopyMatching)(CFDictionaryRef, CFTypeRef _Nullable *) = NULL;
static OSStatus (*orig_SecItemUpdate)(CFDictionaryRef, CFDictionaryRef) = NULL;
static OSStatus (*orig_SecItemDelete)(CFDictionaryRef) = NULL;

NSString * _Nullable KlyxActiveGuestSandboxRoot(void) {
    return g_sandboxRootPath;
}

/* ============================================================================
 * 1. Internal Mach-O Indirect Symbol Rebinder (Zero External Dependencies)
 * ============================================================================ */

typedef struct {
    const char *symbol_name;
    void *replacement;
    void **original_out;
} KlyxLocalRebindEntry;

static void rebind_image_section(const struct section_64 *sect,
                                 intptr_t slide,
                                 const struct nlist_64 *symtab,
                                 const char *strtab,
                                 const uint32_t *indirect_syms,
                                 const KlyxLocalRebindEntry *entries,
                                 size_t entry_count) {
    uint32_t *indices = (uint32_t *)(indirect_syms + sect->reserved1);
    void **slots = (void **)((uintptr_t)sect->addr + (uintptr_t)slide);
    size_t count = (size_t)(sect->size / sizeof(void *));

    size_t pg = (size_t)sysconf(_SC_PAGESIZE);
    if (pg == 0U) {
        pg = 16384U;
    }
    uintptr_t page_start = (uintptr_t)slots & ~(uintptr_t)(pg - 1U);
    uintptr_t page_end = ((uintptr_t)slots + (size_t)sect->size + pg - 1U) & ~(uintptr_t)(pg - 1U);
    (void)vm_protect(
        mach_task_self(),
        (vm_address_t)page_start,
        (vm_size_t)(page_end - page_start),
        FALSE,
        VM_PROT_READ | VM_PROT_WRITE | VM_PROT_COPY
    );

    for (size_t i = 0U; i < count; ++i) {
        uint32_t sym_idx = indices[i];
        if (sym_idx == INDIRECT_SYMBOL_ABS || sym_idx == INDIRECT_SYMBOL_LOCAL ||
            sym_idx == (INDIRECT_SYMBOL_LOCAL | INDIRECT_SYMBOL_ABS)) {
            continue;
        }
        const char *raw_name = strtab + symtab[sym_idx].n_un.n_strx;
        if (raw_name[0] != '_') {
            continue;
        }
        const char *clean_name = raw_name + 1;
        for (size_t e = 0U; e < entry_count; ++e) {
            if (strcmp(clean_name, entries[e].symbol_name) == 0) {
                if (entries[e].original_out != NULL && *entries[e].original_out == NULL &&
                    slots[i] != entries[e].replacement) {
                    *entries[e].original_out = slots[i];
                }
                slots[i] = entries[e].replacement;
                break;
            }
        }
    }
}

static KlyxLocalRebindEntry g_active_rebinds[8];
static size_t g_active_rebind_count = 0U;

static void dyld_image_added_callback(const struct mach_header *mh, intptr_t slide) {
    if (mh == NULL || mh->magic != MH_MAGIC_64 || g_active_rebind_count == 0U) {
        return;
    }
    const struct mach_header_64 *mh64 = (const struct mach_header_64 *)mh;
    const struct segment_command_64 *linkedit = NULL;
    const struct symtab_command *symtab_cmd = NULL;
    const struct dysymtab_command *dysymtab_cmd = NULL;

    uintptr_t cur = (uintptr_t)mh64 + sizeof(struct mach_header_64);
    for (uint32_t i = 0U; i < mh64->ncmds; ++i) {
        const struct load_command *lc = (const struct load_command *)cur;
        if (lc->cmd == LC_SEGMENT_64) {
            const struct segment_command_64 *seg = (const struct segment_command_64 *)lc;
            if (strcmp(seg->segname, SEG_LINKEDIT) == 0) {
                linkedit = seg;
            }
        } else if (lc->cmd == LC_SYMTAB) {
            symtab_cmd = (const struct symtab_command *)lc;
        } else if (lc->cmd == LC_DYSYMTAB) {
            dysymtab_cmd = (const struct dysymtab_command *)lc;
        }
        cur += lc->cmdsize;
    }
    if (linkedit == NULL || symtab_cmd == NULL || dysymtab_cmd == NULL || dysymtab_cmd->nindirectsyms == 0U) {
        return;
    }

    uintptr_t base = (uintptr_t)slide + (uintptr_t)linkedit->vmaddr - (uintptr_t)linkedit->fileoff;
    const struct nlist_64 *symtab = (const struct nlist_64 *)(base + symtab_cmd->symoff);
    const char *strtab = (const char *)(base + symtab_cmd->stroff);
    const uint32_t *indirect_syms = (const uint32_t *)(base + dysymtab_cmd->indirectsymoff);

    cur = (uintptr_t)mh64 + sizeof(struct mach_header_64);
    for (uint32_t i = 0U; i < mh64->ncmds; ++i) {
        const struct load_command *lc = (const struct load_command *)cur;
        if (lc->cmd == LC_SEGMENT_64) {
            const struct segment_command_64 *seg = (const struct segment_command_64 *)lc;
            if (strcmp(seg->segname, SEG_DATA) == 0 ||
                strcmp(seg->segname, "__DATA_CONST") == 0 ||
                strcmp(seg->segname, "__AUTH_CONST") == 0) {
                const struct section_64 *sects = (const struct section_64 *)(seg + 1);
                for (uint32_t s = 0U; s < seg->nsects; ++s) {
                    uint32_t stype = sects[s].flags & SECTION_TYPE;
                    if (stype == S_LAZY_SYMBOL_POINTERS || stype == S_NON_LAZY_SYMBOL_POINTERS) {
                        rebind_image_section(
                            &sects[s], slide, symtab, strtab, indirect_syms,
                            g_active_rebinds, g_active_rebind_count
                        );
                    }
                }
            }
        }
        cur += lc->cmdsize;
    }
}

/* ============================================================================
 * 2. Sandboxed Filesystem Hooks (`Documents`, `Library`, `Caches`, `tmp`)
 * ============================================================================ */

static NSString * _Nullable resolve_guest_directory(NSSearchPathDirectory directory) {
    if (g_sandboxRootPath == nil) {
        return nil;
    }
    switch (directory) {
    case NSDocumentDirectory:
        return [g_sandboxRootPath stringByAppendingPathComponent:@"Documents"];
    case NSLibraryDirectory:
        return [g_sandboxRootPath stringByAppendingPathComponent:@"Library"];
    case NSCachesDirectory:
        return [g_sandboxRootPath stringByAppendingPathComponent:@"Library/Caches"];
    case NSApplicationSupportDirectory:
        return [g_sandboxRootPath stringByAppendingPathComponent:@"Library/Application Support"];
    case NSAutosavedInformationDirectory:
        return [g_sandboxRootPath stringByAppendingPathComponent:@"Library/Autosave Information"];
    default:
        return nil;
    }
}

static NSString *hook_NSHomeDirectory(void) {
    if (g_sandboxRootPath != nil) {
        return g_sandboxRootPath;
    }
    return orig_NSHomeDirectory != NULL ? orig_NSHomeDirectory() : @"";
}

static NSString *hook_NSTemporaryDirectory(void) {
    if (g_sandboxRootPath != nil) {
        return [[g_sandboxRootPath stringByAppendingPathComponent:@"tmp"] stringByAppendingString:@"/"];
    }
    return orig_NSTemporaryDirectory != NULL ? orig_NSTemporaryDirectory() : @"/tmp/";
}

static NSArray<NSString *> *hook_NSSearchPathForDirectoriesInDomains(
    NSSearchPathDirectory directory,
    NSSearchPathDomainMask domainMask,
    BOOL expandTilde
) {
    if ((domainMask & NSUserDomainMask) != 0) {
        NSString *redirected = resolve_guest_directory(directory);
        if (redirected != nil) {
            if (!expandTilde && [redirected hasPrefix:g_sandboxRootPath]) {
                NSString *suffix = [redirected substringFromIndex:g_sandboxRootPath.length];
                return @[[@"~" stringByAppendingString:suffix]];
            }
            return @[redirected];
        }
    }
    if (orig_NSSearchPathForDirectoriesInDomains != NULL) {
        return orig_NSSearchPathForDirectoriesInDomains(directory, domainMask, expandTilde);
    }
    return @[];
}

/* ============================================================================
 * 3. Keychain (`SecItem*`) Per-Guest Container Scoping
 * ============================================================================ */

static NSDictionary *scoped_keychain_dictionary(CFDictionaryRef rawDict, BOOL isAttributesUpdate) {
    NSDictionary *incoming = (__bridge NSDictionary *)rawDict;
    NSMutableDictionary *scoped = incoming != nil
        ? [incoming mutableCopy]
        : [NSMutableDictionary dictionary];

    /* Strip foreign App Store access groups that would fail entitlement checks (-34018). */
    [scoped removeObjectForKey:(__bridge id)kSecAttrAccessGroup];

    NSString *prefix = [NSString stringWithFormat:@"klyx.guest.%@:", g_containerUUID ?: @"default"];
    NSString *existingService = scoped[(__bridge id)kSecAttrService];
    if ([existingService isKindOfClass:[NSString class]]) {
        if (![existingService hasPrefix:prefix]) {
            scoped[(__bridge id)kSecAttrService] = [prefix stringByAppendingString:existingService];
        }
    } else if (!isAttributesUpdate) {
        scoped[(__bridge id)kSecAttrService] = [prefix stringByAppendingString:(g_guestBundleID ?: @"app")];
    }
    return scoped;
}

static OSStatus hook_SecItemAdd(CFDictionaryRef attributes, CFTypeRef _Nullable *result) {
    NSDictionary *scoped = scoped_keychain_dictionary(attributes, NO);
    return orig_SecItemAdd != NULL
        ? orig_SecItemAdd((__bridge CFDictionaryRef)scoped, result)
        : errSecUnimplemented;
}

static OSStatus hook_SecItemCopyMatching(CFDictionaryRef query, CFTypeRef _Nullable *result) {
    NSDictionary *scoped = scoped_keychain_dictionary(query, NO);
    return orig_SecItemCopyMatching != NULL
        ? orig_SecItemCopyMatching((__bridge CFDictionaryRef)scoped, result)
        : errSecUnimplemented;
}

static OSStatus hook_SecItemUpdate(CFDictionaryRef query, CFDictionaryRef attributesToUpdate) {
    NSDictionary *scopedQuery = scoped_keychain_dictionary(query, NO);
    NSDictionary *scopedUpdate = scoped_keychain_dictionary(attributesToUpdate, YES);
    return orig_SecItemUpdate != NULL
        ? orig_SecItemUpdate((__bridge CFDictionaryRef)scopedQuery, (__bridge CFDictionaryRef)scopedUpdate)
        : errSecUnimplemented;
}

static OSStatus hook_SecItemDelete(CFDictionaryRef query) {
    NSDictionary *scoped = scoped_keychain_dictionary(query, NO);
    return orig_SecItemDelete != NULL
        ? orig_SecItemDelete((__bridge CFDictionaryRef)scoped)
        : errSecUnimplemented;
}

/* ============================================================================
 * 4. Objective-C Swizzles (`NSBundle`, `NSUserDefaults`, `NSFileManager`)
 * ============================================================================ */

@interface NSBundle (KlyxGuestSandbox)
+ (NSBundle *)klyx_guest_mainBundle;
@end

@implementation NSBundle (KlyxGuestSandbox)
+ (NSBundle *)klyx_guest_mainBundle {
    if (g_guestMainBundle != nil) {
        return g_guestMainBundle;
    }
    return [self klyx_guest_mainBundle];
}
@end

@interface NSUserDefaults (KlyxGuestSandbox)
+ (NSUserDefaults *)klyx_guest_standardUserDefaults;
@end

@implementation NSUserDefaults (KlyxGuestSandbox)
+ (NSUserDefaults *)klyx_guest_standardUserDefaults {
    if (g_guestStandardDefaults != nil) {
        return g_guestStandardDefaults;
    }
    return [self klyx_guest_standardUserDefaults];
}
@end

@interface NSFileManager (KlyxGuestSandbox)
- (NSArray<NSURL *> *)klyx_guest_URLsForDirectory:(NSSearchPathDirectory)directory
                                        inDomains:(NSSearchPathDomainMask)domainMask;
- (nullable NSURL *)klyx_guest_URLForDirectory:(NSSearchPathDirectory)directory
                                      inDomain:(NSSearchPathDomainMask)domain
                             appropriateForURL:(nullable NSURL *)url
                                        create:(BOOL)shouldCreate
                                         error:(NSError * _Nullable __autoreleasing *)error;
@end

@implementation NSFileManager (KlyxGuestSandbox)
- (NSArray<NSURL *> *)klyx_guest_URLsForDirectory:(NSSearchPathDirectory)directory
                                        inDomains:(NSSearchPathDomainMask)domainMask {
    if ((domainMask & NSUserDomainMask) != 0) {
        NSString *redirected = resolve_guest_directory(directory);
        if (redirected != nil) {
            return @[[NSURL fileURLWithPath:redirected isDirectory:YES]];
        }
    }
    return [self klyx_guest_URLsForDirectory:directory inDomains:domainMask];
}

- (nullable NSURL *)klyx_guest_URLForDirectory:(NSSearchPathDirectory)directory
                                      inDomain:(NSSearchPathDomainMask)domain
                             appropriateForURL:(nullable NSURL *)url
                                        create:(BOOL)shouldCreate
                                         error:(NSError * _Nullable __autoreleasing *)error {
    if ((domain & NSUserDomainMask) != 0) {
        NSString *redirected = resolve_guest_directory(directory);
        if (redirected != nil) {
            if (shouldCreate) {
                [[NSFileManager defaultManager] createDirectoryAtPath:redirected
                                          withIntermediateDirectories:YES
                                                           attributes:nil
                                                                error:error];
            }
            return [NSURL fileURLWithPath:redirected isDirectory:YES];
        }
    }
    return [self klyx_guest_URLForDirectory:directory
                                   inDomain:domain
                          appropriateForURL:url
                                     create:shouldCreate
                                      error:error];
}
@end

static void swizzle_methods(Class cls, SEL originalSel, SEL swizzledSel, BOOL classMethod) {
    Method m1 = classMethod
        ? class_getClassMethod(cls, originalSel)
        : class_getInstanceMethod(cls, originalSel);
    Method m2 = classMethod
        ? class_getClassMethod(cls, swizzledSel)
        : class_getInstanceMethod(cls, swizzledSel);
    if (m1 != NULL && m2 != NULL) {
        method_exchangeImplementations(m1, m2);
    }
}

/* ============================================================================
 * 5. Public Activation Entry Point
 * ============================================================================ */

BOOL KlyxInstallGuestSandboxHooks(const KlyxGuestSandboxConfig *config,
                                  NSString * _Nullable __autoreleasing * _Nullable outError) {
    if (config == NULL || config->guest_bundle_path == NULL || config->sandbox_root_path == NULL) {
        if (outError != NULL) {
            *outError = @"Invalid guest sandbox configuration.";
        }
        return NO;
    }

    NSString *bundlePath = [NSString stringWithUTF8String:config->guest_bundle_path];
    NSString *sandboxRoot = [NSString stringWithUTF8String:config->sandbox_root_path];
    NSBundle *guestBundle = [NSBundle bundleWithPath:bundlePath];
    if (guestBundle == nil) {
        if (outError != NULL) {
            *outError = [NSString stringWithFormat:@"Cannot open guest NSBundle at %@", bundlePath];
        }
        return NO;
    }

    /* Prepare isolated sandbox directory hierarchy. */
    NSFileManager *fm = [NSFileManager defaultManager];
    NSArray<NSString *> *subdirs = @[
        @"Documents",
        @"Library",
        @"Library/Caches",
        @"Library/Preferences",
        @"Library/Application Support",
        @"SystemData",
        @"tmp"
    ];
    for (NSString *rel in subdirs) {
        NSString *full = [sandboxRoot stringByAppendingPathComponent:rel];
        NSError *dirErr = nil;
        if (![fm createDirectoryAtPath:full withIntermediateDirectories:YES attributes:nil error:&dirErr]) {
            if (outError != NULL) {
                *outError = dirErr.localizedDescription ?: @"Failed creating guest sandbox folders.";
            }
            return NO;
        }
    }

    g_guestMainBundle = guestBundle;
    g_sandboxRootPath = [sandboxRoot copy];
    g_containerUUID = config->container_uuid != NULL
        ? [NSString stringWithUTF8String:config->container_uuid]
        : @"default";
    g_guestBundleID = config->guest_bundle_id != NULL
        ? [NSString stringWithUTF8String:config->guest_bundle_id]
        : (guestBundle.bundleIdentifier ?: @"guest.app");

    NSString *suiteName = [NSString stringWithFormat:@"com.klyxsign.guest.%@.%@",
                           g_containerUUID, g_guestBundleID];
    g_guestStandardDefaults = [[NSUserDefaults alloc] initWithSuiteName:suiteName];

    /* Update POSIX process environment before guest frameworks initialize. */
    NSString *tmpPath = [[sandboxRoot stringByAppendingPathComponent:@"tmp"] stringByAppendingString:@"/"];
    setenv("HOME", sandboxRoot.fileSystemRepresentation, 1);
    setenv("CFFIXED_USER_HOME", sandboxRoot.fileSystemRepresentation, 1);
    setenv("TMPDIR", tmpPath.fileSystemRepresentation, 1);

    if (!g_hooksInstalled) {
        g_hooksInstalled = YES;

        swizzle_methods([NSBundle class], @selector(mainBundle), @selector(klyx_guest_mainBundle), YES);
        swizzle_methods([NSUserDefaults class], @selector(standardUserDefaults),
                        @selector(klyx_guest_standardUserDefaults), YES);
        swizzle_methods([NSFileManager class],
                        @selector(URLsForDirectory:inDomains:),
                        @selector(klyx_guest_URLsForDirectory:inDomains:),
                        NO);
        swizzle_methods([NSFileManager class],
                        @selector(URLForDirectory:inDomain:appropriateForURL:create:error:),
                        @selector(klyx_guest_URLForDirectory:inDomain:appropriateForURL:create:error:),
                        NO);

        orig_NSHomeDirectory = &NSHomeDirectory;
        orig_NSTemporaryDirectory = &NSTemporaryDirectory;
        orig_NSSearchPathForDirectoriesInDomains = &NSSearchPathForDirectoriesInDomains;
        orig_SecItemAdd = &SecItemAdd;
        orig_SecItemCopyMatching = &SecItemCopyMatching;
        orig_SecItemUpdate = &SecItemUpdate;
        orig_SecItemDelete = &SecItemDelete;

        g_active_rebinds[0] = (KlyxLocalRebindEntry){"NSHomeDirectory", (void *)&hook_NSHomeDirectory, (void **)&orig_NSHomeDirectory};
        g_active_rebinds[1] = (KlyxLocalRebindEntry){"NSTemporaryDirectory", (void *)&hook_NSTemporaryDirectory, (void **)&orig_NSTemporaryDirectory};
        g_active_rebinds[2] = (KlyxLocalRebindEntry){"NSSearchPathForDirectoriesInDomains", (void *)&hook_NSSearchPathForDirectoriesInDomains, (void **)&orig_NSSearchPathForDirectoriesInDomains};
        g_active_rebinds[3] = (KlyxLocalRebindEntry){"SecItemAdd", (void *)&hook_SecItemAdd, (void **)&orig_SecItemAdd};
        g_active_rebinds[4] = (KlyxLocalRebindEntry){"SecItemCopyMatching", (void *)&hook_SecItemCopyMatching, (void **)&orig_SecItemCopyMatching};
        g_active_rebinds[5] = (KlyxLocalRebindEntry){"SecItemUpdate", (void *)&hook_SecItemUpdate, (void **)&orig_SecItemUpdate};
        g_active_rebinds[6] = (KlyxLocalRebindEntry){"SecItemDelete", (void *)&hook_SecItemDelete, (void **)&orig_SecItemDelete};
        g_active_rebind_count = 7U;

        /* `_dyld_register_func_for_add_image` immediately invokes our callback for all
         * already-loaded images AND automatically rebinds every newly `dlopen()`ed
         * guest executable, framework, and tweak `.dylib`! */
        _dyld_register_func_for_add_image(&dyld_image_added_callback);
    }

    return YES;
}
