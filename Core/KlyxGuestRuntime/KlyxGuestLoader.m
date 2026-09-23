/*
 * KlyxGuestLoader.m
 * Core/KlyxGuestRuntime
 *
 * Clean-room Objective-C (ARC) guest `.app` loader:
 *   1. Consumes pending launch ticket from host `NSUserDefaults` BEFORE installing
 *      `NSUserDefaults` sandbox swizzles (preventing crash-relaunch loops).
 *   2. Checks `KlyxGuestInfo.plist` (`dontLoadTweakLoader` / `dontInjectTweakLoader`).
 *   3. Patches `MH_EXECUTE` -> `MH_DYLIB` on a working executable when required.
 *   4. Installs `KlyxInstallGuestSandboxHooks` (`NSBundle`, filesystem, `NSUserDefaults`,
 *      `SecItem*` Keychain).
 *   5. `dlopen()`s `KlyxSubstrate.framework` + enabled `.dylib` tweaks, then loads the
 *      guest Mach-O and invokes `main(argc, argv)` via `dlsym` or `LC_MAIN`.
 */

#import "KlyxGuestLoader.h"
#import "KlyxSandboxHooks.h"
#import "KlyxMachO.h"

#import <dlfcn.h>
#import <mach-o/dyld.h>
#import <mach-o/loader.h>
#import <stdlib.h>
#import <string.h>

static NSString *const kPendingTicketKey = @"KlyxPendingGuestTicket";
static NSString *const kLegacySelectedKey = @"selected";
static NSString *const kLaunchErrorKey = @"error";

typedef int (*KlyxGuestMainFn)(int argc, char **argv);

void KlyxScheduleGuestLaunch(NSString *bundlePath,
                             NSString *bundleIdentifier,
                             NSString *sandboxRootPath,
                             NSString *containerUUID,
                             NSArray<NSString *> *tweakDylibPaths,
                             BOOL bypassTweaks) {
    NSDictionary *ticket = @{
        @"bundlePath": bundlePath ?: @"",
        @"bundleIdentifier": bundleIdentifier ?: @"",
        @"sandboxRootPath": sandboxRootPath ?: @"",
        @"containerUUID": containerUUID ?: @"default",
        @"tweakPaths": tweakDylibPaths ?: @[],
        @"bypassTweaks": @(bypassTweaks)
    };
    NSUserDefaults *hostDefaults = [NSUserDefaults standardUserDefaults];
    [hostDefaults setObject:ticket forKey:kPendingTicketKey];
    [hostDefaults setObject:(bundleIdentifier ?: bundlePath.lastPathComponent) forKey:kLegacySelectedKey];
    [hostDefaults removeObjectForKey:kLaunchErrorKey];
    [hostDefaults synchronize];
}

static void record_host_error(NSUserDefaults *hostDefaults, NSString *reason) {
    if (reason != nil) {
        [hostDefaults setObject:reason forKey:kLaunchErrorKey];
        [hostDefaults synchronize];
    }
}

static const struct mach_header_64 *find_loaded_image_header(NSString *resolvedExecPath) {
    const char *target = resolvedExecPath.fileSystemRepresentation;
    if (target == NULL) {
        return NULL;
    }
    uint32_t count = _dyld_image_count();
    for (uint32_t i = 0U; i < count; ++i) {
        const char *name = _dyld_get_image_name(i);
        if (name == NULL) {
            continue;
        }
        if (strcmp(name, target) == 0) {
            return (const struct mach_header_64 *)_dyld_get_image_header(i);
        }
    }
    /* Fallback: match trailing `/App.app/Executable` suffix across `/private/var` symlinks. */
    NSString *suffix = [NSString stringWithFormat:@"/%@/%@",
                        resolvedExecPath.stringByDeletingLastPathComponent.lastPathComponent,
                        resolvedExecPath.lastPathComponent];
    const char *suffixCStr = suffix.UTF8String;
    for (uint32_t i = 0U; i < count; ++i) {
        const char *name = _dyld_get_image_name(i);
        if (name != NULL && suffixCStr != NULL && strstr(name, suffixCStr) != NULL) {
            return (const struct mach_header_64 *)_dyld_get_image_header(i);
        }
    }
    return NULL;
}

static KlyxGuestMainFn resolve_guest_entry(void *dlHandle, NSString *execPath) {
    void *sym = dlsym(dlHandle, "main");
    if (sym == NULL) {
        sym = dlsym(dlHandle, "_main");
    }
    if (sym != NULL) {
        return (KlyxGuestMainFn)sym;
    }

    /* Release iOS binaries frequently strip the `main` symbol; resolve via `LC_MAIN`. */
    NSData *machoBytes = [NSData dataWithContentsOfFile:execPath options:NSDataReadingMappedIfSafe error:nil];
    if (machoBytes == nil || machoBytes.length == 0U) {
        return NULL;
    }
    KlyxMachOSliceInfo sliceInfo;
    if (klyx_macho_inspect_arm64((const uint8_t *)machoBytes.bytes, machoBytes.length, &sliceInfo) != KLYX_MACHO_OK ||
        !sliceInfo.has_main_entry) {
        return NULL;
    }

    const struct mach_header_64 *loadedHdr = find_loaded_image_header(execPath.stringByResolvingSymlinksInPath);
    if (loadedHdr == NULL) {
        return NULL;
    }
    uintptr_t entryAddr = (uintptr_t)loadedHdr + (uintptr_t)sliceInfo.main_entryoff;
    return (KlyxGuestMainFn)entryAddr;
}

static void load_substrate_and_tweaks(NSBundle *hostBundle, NSArray<NSString *> *tweakPaths) {
    if (tweakPaths.count == 0U) {
        return;
    }
    NSString *fwRoot = hostBundle.privateFrameworksPath;
    if (fwRoot.length > 0U) {
        NSString *substratePath = [fwRoot stringByAppendingPathComponent:@"KlyxSubstrate.framework/KlyxSubstrate"];
        if ([[NSFileManager defaultManager] fileExistsAtPath:substratePath]) {
            (void)dlopen(substratePath.fileSystemRepresentation, RTLD_NOW | RTLD_GLOBAL);
        }
    }
    for (NSString *tweakPath in tweakPaths) {
        if (![tweakPath isKindOfClass:[NSString class]] || tweakPath.length == 0U) {
            continue;
        }
        if ([tweakPath.lowercaseString hasSuffix:@".disabled"]) {
            continue;
        }
        if ([[NSFileManager defaultManager] fileExistsAtPath:tweakPath]) {
            void *h = dlopen(tweakPath.fileSystemRepresentation, RTLD_NOW | RTLD_GLOBAL);
            if (h == NULL) {
                const char *err = dlerror();
                NSLog(@"[KlyxGuestRuntime] Skipped tweak %@: %s",
                      tweakPath.lastPathComponent, err != NULL ? err : "dlopen error");
            }
        }
    }
}

int KlyxGuestRuntimeMain(int argc, char * _Nullable * _Nullable argv) {
    @autoreleasepool {
        NSUserDefaults *hostDefaults = [NSUserDefaults standardUserDefaults];
        NSDictionary *ticket = [hostDefaults dictionaryForKey:kPendingTicketKey];
        if (![ticket isKindOfClass:[NSDictionary class]]) {
            return 0;
        }

        /* Consume and clear the launch ticket immediately before running guest code. */
        [hostDefaults removeObjectForKey:kPendingTicketKey];
        [hostDefaults removeObjectForKey:kLegacySelectedKey];
        [hostDefaults synchronize];

        NSString *bundlePath = ticket[@"bundlePath"];
        NSString *bundleID = ticket[@"bundleIdentifier"];
        NSString *sandboxRoot = ticket[@"sandboxRootPath"];
        NSString *containerUUID = ticket[@"containerUUID"];
        NSArray<NSString *> *tweakPaths = ticket[@"tweakPaths"];
        BOOL bypassTweaks = [ticket[@"bypassTweaks"] boolValue];

        if (![bundlePath isKindOfClass:[NSString class]] || bundlePath.length == 0U ||
            ![sandboxRoot isKindOfClass:[NSString class]] || sandboxRoot.length == 0U) {
            record_host_error(hostDefaults, @"Incomplete guest launch ticket.");
            return -1;
        }

        /* Honor persisted Safe Mode flags (`dontLoadTweakLoader` / `dontInjectTweakLoader`)
         * in the guest's `KlyxGuestInfo.plist`. */
        NSString *guestConfigPath = [bundlePath stringByAppendingPathComponent:@"KlyxGuestInfo.plist"];
        NSDictionary *guestConfig = [NSDictionary dictionaryWithContentsOfFile:guestConfigPath];
        if ([guestConfig isKindOfClass:[NSDictionary class]]) {
            BOOL dontLoad = [guestConfig[@"dontLoadTweakLoader"] boolValue];
            BOOL dontInject = [guestConfig[@"dontInjectTweakLoader"] boolValue];
            if (dontLoad || dontInject) {
                bypassTweaks = YES;
            }
        }

        NSString *infoPlistPath = [bundlePath stringByAppendingPathComponent:@"Info.plist"];
        NSDictionary *infoDict = [NSDictionary dictionaryWithContentsOfFile:infoPlistPath];
        NSString *execName = infoDict[@"CFBundleExecutable"];
        if (![execName isKindOfClass:[NSString class]] || execName.length == 0U) {
            record_host_error(hostDefaults, @"Guest Info.plist has no CFBundleExecutable.");
            return -2;
        }

        NSString *execPath = [bundlePath stringByAppendingPathComponent:execName];
        if (![[NSFileManager defaultManager] fileExistsAtPath:execPath]) {
            record_host_error(hostDefaults, @"Guest Mach-O executable is missing on disk.");
            return -3;
        }

        /* Ensure MH_EXECUTE is patched to MH_DYLIB before dlopen() on iOS 16+. */
        NSData *probeData = [NSData dataWithContentsOfFile:execPath options:NSDataReadingMappedIfSafe error:nil];
        if (probeData.length > 0U) {
            KlyxMachOSliceInfo sliceInfo;
            if (klyx_macho_inspect_arm64((const uint8_t *)probeData.bytes, probeData.length, &sliceInfo) == KLYX_MACHO_OK &&
                sliceInfo.filetype == KLYX_MH_EXECUTE) {
                (void)klyx_macho_patch_file_to_dylib(execPath.fileSystemRepresentation);
            }
        }

        NSBundle *hostBundle = [NSBundle mainBundle];

        /* Add guest Frameworks/ directory to DYLD_FRAMEWORK_PATH / rpath lookup context. */
        NSString *guestFrameworksDir = [bundlePath stringByAppendingPathComponent:@"Frameworks"];
        if ([[NSFileManager defaultManager] fileExistsAtPath:guestFrameworksDir]) {
            setenv("DYLD_FALLBACK_FRAMEWORK_PATH", guestFrameworksDir.fileSystemRepresentation, 1);
            setenv("DYLD_FALLBACK_LIBRARY_PATH", guestFrameworksDir.fileSystemRepresentation, 1);
        }

        KlyxGuestSandboxConfig cfg = {
            .guest_bundle_path = bundlePath.UTF8String,
            .guest_bundle_id = ([bundleID isKindOfClass:[NSString class]] && bundleID.length > 0U)
                ? bundleID.UTF8String
                : NULL,
            .sandbox_root_path = sandboxRoot.UTF8String,
            .container_uuid = ([containerUUID isKindOfClass:[NSString class]] && containerUUID.length > 0U)
                ? containerUUID.UTF8String
                : "default"
        };
        NSString *hookError = nil;
        if (!KlyxInstallGuestSandboxHooks(&cfg, &hookError)) {
            record_host_error(hostDefaults, hookError ?: @"Failed installing guest sandbox hooks.");
            return -4;
        }

        if (!bypassTweaks && [tweakPaths isKindOfClass:[NSArray class]]) {
            load_substrate_and_tweaks(hostBundle, tweakPaths);
        }

        void *guestHandle = dlopen(execPath.fileSystemRepresentation, RTLD_NOW | RTLD_GLOBAL);
        if (guestHandle == NULL) {
            const char *dlErr = dlerror();
            NSString *msg = [NSString stringWithFormat:@"dlopen failed for %@: %s",
                             execName, dlErr != NULL ? dlErr : "unknown"];
            record_host_error(hostDefaults, msg);
            return -5;
        }

        KlyxGuestMainFn guestMain = resolve_guest_entry(guestHandle, execPath);
        if (guestMain == NULL) {
            record_host_error(hostDefaults, @"Could not locate guest main() or LC_MAIN entry.");
            return -6;
        }

        char *fallbackArg0 = strdup(execPath.fileSystemRepresentation);
        char *fallbackArgv[2] = {fallbackArg0, NULL};
        int guestArgc = (argc > 0 && argv != NULL) ? argc : 1;
        char **guestArgv = (argc > 0 && argv != NULL) ? argv : fallbackArgv;
        if (guestArgv[0] != NULL && fallbackArg0 != NULL) {
            guestArgv[0] = fallbackArg0;
        }

        int exitCode = guestMain(guestArgc, guestArgv);
        free(fallbackArg0);
        return exitCode;
    }
}
