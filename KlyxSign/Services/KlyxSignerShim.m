//
//  KlyxSignerShim.m
//  KlyxSign
//
//  Drop-in implementation of the `ZSigner` class that KlyxSandbox expects.
//
//  WHY THIS EXISTS
//  ---------------
//  Engines/KlyxSandbox/LiveContainerSwiftUI/Utilities/LCUtils.m does
//  `#import "../../ZSign/zsigner.h"` and calls `ZSigner` for every JIT-less
//  package/sign operation. Engines/KlyxSandbox/ZSign is C++ that requires
//  OpenSSL (`openssl/cms.h`, `openssl/provider.h`, ...). That OpenSSL build is
//  NOT vendored here, because upstream ships it as an ignored xcframework:
//  see Engines/KlyxSandbox/.gitignore, which ignores
//  Dependencies/OpenSSL.xcframework and Resources/Frameworks/OpenSSL.framework.
//  Building ZSign without it fails at the first `#include <openssl/...>`.
//
//  KlyxCoreC is a self-contained C signer with no OpenSSL dependency: it takes
//  an RSA signing callback (sayo_identity.sign) and KlyxSign implements that
//  callback with Security.framework via SecKeyCreateSignature. So the whole
//  signing path can be satisfied without OpenSSL by implementing ZSigner on top
//  of KlyxCoreC. That is what this file does, which is also why project.yml does
//  not compile Engines/KlyxSandbox/ZSign into the target.
//
//  CONTRACT NOTES (verified against KlyxCoreC/include/sayo.h)
//  --------------------------------------------------------
//  * sayo_sign_app(app_dir, provision, provision_len, identity, opts, progress, ctx)
//    signs an UNPACKED .app directory; sayo_sign_ipa(...) unpacks, calls it and
//    re-packs. A NULL provisioning profile is the "keep the bundle's own
//    entitlements" mode: KlyxCoreC falls back to the app's embedded
//    .mobileprovision and then to a minimal wildcard entitlement set (see
//    Tools/klyx-engine-patches.py), so re-signing a guest does not strip what it
//    shipped with. An explicit profile can still be stored in the shared suite
//    under "LCProvisionData" and is preferred when present.
//  * sayo_identity wants `chain_der` as an array of DER pointers. A .p12 carries
//    no Apple intermediate/root, so the chain is resolved from the vendored
//    Apple root/intermediates via sayo_apple_chain().
//  * `sign` must produce RSASSA-PKCS1-v1_5 over a SHA-256 digest of `msg`.
//    SecKeyCreateSignature(.rsaSignatureMessagePKCS1v15SHA256) does exactly
//    that (it hashes `msg` itself), which matches CoreC's `sayo_rsa_sign_fn`
//    usage in Engines/KlyxSignerUI/Sources/Core.swift:31.
//  * Identity loading mirrors SayoSign's own `SayoCore.importP12`
//    (Engines/KlyxSignerUI/Sources/Core.swift): SecPKCS12Import first, because it
//    is the only thing that reads legacy 3DES/RC2 .p12 files (Apple's export
//    format), then KlyxCoreC's sayo_p12_parse for OpenSSL 3 files (AES +
//    PBKDF2) that iOS refuses with errSecDecode. Apple ID certificates keep no
//    .p12 at all: they are a DER in the certificate store plus a keychain key
//    tag, mirrored into the shared suite by CertificateSyncService.
//  * Secrets: the .p12 blob and its password are read from the shared app-group
//    UserDefaults, exactly as LCUtils.m expects ("LCCertificateData" /
//    "LCCertificatePassword"). The suite is resolved with +[LCSharedUtils
//    appGroupID], the same helper the engines use, so the two sides cannot drift
//    apart when the sandbox runs under a store's app group. Nothing is written
//    to disk in this file.
//

#import <Foundation/Foundation.h>
#import <Security/Security.h>

#include <stdio.h>
#include <string.h>

#import "sayo.h"
#import "zsigner.h"
#import "LCSharedUtils.h"

NS_ASSUME_NONNULL_BEGIN

static NSString *const KlyxCertificateDataKey = @"LCCertificateData";
static NSString *const KlyxCertificatePasswordKey = @"LCCertificatePassword";
static NSString *const KlyxCertificateDERKey = @"LCCertificateDER";
static NSString *const KlyxCertificateKeyTagKey = @"LCCertificateKeyTag";
static NSString *const KlyxProvisionDataKey = @"LCProvisionData";
static NSString *const KlyxErrorDomain = @"com.klyxsign.signer";

static NSError *KlyxError(NSInteger code, NSString *message) {
    return [NSError errorWithDomain:KlyxErrorDomain
                               code:code
                           userInfo:@{NSLocalizedDescriptionKey: message}];
}

static NSString *SayoLastError(NSString *fallback) {
    const char *e = sayo_last_error();
    if (e && *e) return [NSString stringWithUTF8String:e];
    return fallback;
}

#pragma mark - Signing context

/// Bridges `sayo_identity.sign` to Security.framework.
/// `sayo_rsa_sign_fn` is `int (*)(void *ctx, const uint8_t *msg, size_t len, sayo_buf *out)`.
typedef struct {
    SecKeyRef key;            // retained for the duration of the call
    CFAllocatorRef allocator;
} KlyxSignatureContext;

static int KlyxSignThunk(void *ctx, const uint8_t *msg, size_t len, sayo_buf *out) {
    if (!ctx || !msg || !out) return -1;
    KlyxSignatureContext *c = (KlyxSignatureContext *)ctx;
    if (!c->key) return -1;

    CFDataRef data = CFDataCreateWithBytesNoCopy(c->allocator, msg, (CFIndex)len, kCFAllocatorNull);
    if (!data) return -1;

    CFErrorRef error = NULL;
    CFDataRef sig = SecKeyCreateSignature(c->key,
                                          kSecKeyAlgorithmRSASignatureMessagePKCS1v15SHA256,
                                          data,
                                          &error);
    CFRelease(data);
    if (error) CFRelease(error);
    if (!sig) return -1;

    sayo_buf_init(out);
    const UInt8 *bytes = CFDataGetBytePtr(sig);
    CFIndex n = CFDataGetLength(sig);
    int rc = sayo_buf_append(out, bytes, (size_t)n);
    CFRelease(sig);
    return rc;
}

/// Bridges `sayo_progress_fn` to the NSProgress the callers observe.
static void KlyxProgressThunk(void *ctx, double fraction, const char *stage) {
    (void)stage;
    NSProgress *progress = (__bridge NSProgress *)ctx;
    if (!progress) return;
    int64_t total = progress.totalUnitCount;
    progress.completedUnitCount = (int64_t)(fraction * (double)(total > 0 ? total : 100));
}

#pragma mark - Shared defaults

/// The suite the KlyxSandbox engines read, resolved with the very helper they
/// use. LCUtils.certificateData falls back to standard defaults when the group
/// is unavailable; mirroring that order here is what keeps the JIT-less path
/// working when KlyxSign is sideloaded under a store's app group.
static NSUserDefaults *KlyxSharedDefaults(void) {
    static NSUserDefaults *shared = nil;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        NSString *group = [LCSharedUtils appGroupID];
        if (group.length && ![group isEqualToString:@"Unknown"]) {
            shared = [[NSUserDefaults alloc] initWithSuiteName:group];
        }
    });
    return shared;
}

static id _Nullable KlyxReadShared(NSString *key) {
    id value = [KlyxSharedDefaults() objectForKey:key];
    return value ?: [NSUserDefaults.standardUserDefaults objectForKey:key];
}

#pragma mark - Key material helpers

static SecKeyRef _Nullable KlyxKeychainKeyByTag(NSData *tag) {
    NSDictionary *query = @{
        (__bridge id)kSecClass: (__bridge id)kSecClassKey,
        (__bridge id)kSecAttrApplicationTag: tag,
        (__bridge id)kSecAttrKeyType: (__bridge id)kSecAttrKeyTypeRSA,
        (__bridge id)kSecAttrKeyClass: (__bridge id)kSecAttrKeyClassPrivate,
        (__bridge id)kSecReturnRef: @YES,
    };
    CFTypeRef out = NULL;
    if (SecItemCopyMatching((__bridge CFDictionaryRef)query, &out) != errSecSuccess || !out) {
        return NULL;
    }
    return (SecKeyRef)out; // caller owns
}

/// Loads the certificate + private key for signing.
///
/// Three sources, in order:
///   1. Apple ID certificates (no .p12): "LCCertificateDER" + a keychain key tag.
///   2. SecPKCS12Import — the only reader for legacy 3DES/RC2 .p12 files.
///   3. sayo_p12_parse — KlyxCoreC's parser for OpenSSL 3 (AES + PBKDF2) files
///      that iOS refuses with errSecDecode.
///
/// Returns the certificate DER and a retained SecKeyRef, or nil with an error.
static BOOL KlyxLoadIdentity(NSData *_Nullable p12, NSString *_Nullable password,
                             NSData *__strong *_Nullable outCertDER,
                             SecKeyRef _Nullable *_Nullable outKey,
                             NSError *_Nullable *_Nullable error) {
    // 1. Apple ID: DER + keychain key, mirrored by CertificateSyncService.
    if (p12.length == 0) {
        NSData *der = KlyxReadShared(KlyxCertificateDERKey);
        NSData *tag = KlyxReadShared(KlyxCertificateKeyTagKey);
        if ([der isKindOfClass:NSData.class] && ((NSData *)der).length &&
            [tag isKindOfClass:NSData.class] && ((NSData *)tag).length) {
            SecKeyRef key = KlyxKeychainKeyByTag((NSData *)tag);
            if (key) {
                if (outCertDER) *outCertDER = (NSData *)der;
                if (outKey) *outKey = key; // caller owns
                return YES;
            }
        }
        if (error) *error = KlyxError(-1, @"No signing certificate is configured.");
        return NO;
    }

    // 2. The system importer first: it handles the .p12 files Apple exports
    //    (3DES/RC2), which sayo_p12_parse refuses by design (p12.c is PBES2-only).
    CFArrayRef items = NULL;
    NSDictionary *options = @{(__bridge id)kSecImportExportPassphrase: password ?: @""};
    OSStatus status = SecPKCS12Import((__bridge CFDataRef)p12,
                                      (__bridge CFDictionaryRef)options,
                                      &items);
    if (status == errSecSuccess && items && CFArrayGetCount(items) > 0) {
        NSDictionary *first = (__bridge NSDictionary *)CFArrayGetValueAtIndex(items, 0);
        SecIdentityRef identity = (__bridge SecIdentityRef)first[(__bridge id)kSecImportItemIdentity];
        SecKeyRef key = NULL;
        SecCertificateRef certificate = NULL;
        if (identity) {
            SecIdentityCopyPrivateKey(identity, &key);
            SecIdentityCopyCertificate(identity, &certificate);
        }
        NSData *der = certificate ? (__bridge_transfer NSData *)SecCertificateCopyData(certificate) : nil;
        if (certificate) CFRelease(certificate);
        if (items) CFRelease(items);
        if (key && der.length) {
            if (outCertDER) *outCertDER = der;
            if (outKey) *outKey = key; // caller owns
            return YES;
        }
        if (key) CFRelease(key);
    } else if (items) {
        CFRelease(items);
    }

    // 3. Engine parser for OpenSSL 3 files.
    sayo_buf cert, key;
    int rc = sayo_p12_parse(p12.bytes, (size_t)p12.length,
                            password.UTF8String ?: "",
                            &cert, &key);
    if (rc != 0) {
        if (error) {
            *error = KlyxError(rc, SayoLastError(@"The certificate could not be opened. Check its password."));
        }
        return NO;
    }

    NSData *der = [NSData dataWithBytes:cert.data length:cert.len];
    NSData *keyDER = [NSData dataWithBytes:key.data length:key.len];
    sayo_buf_free(&cert);
    sayo_buf_free(&key);

    if (der.length == 0) {
        if (error) *error = KlyxError(-2, @"The certificate file contains no certificate.");
        return NO;
    }

    // Key size is read from the key data itself; hardcoding 2048 rejected every
    // non-2048-bit RSA key (Core.swift does the same).
    NSDictionary *attrs = @{
        (__bridge id)kSecAttrKeyType: (__bridge id)kSecAttrKeyTypeRSA,
        (__bridge id)kSecAttrKeyClass: (__bridge id)kSecAttrKeyClassPrivate,
    };
    CFErrorRef keyError = NULL;
    SecKeyRef secKey = SecKeyCreateWithData((__bridge CFDataRef)keyDER,
                                            (__bridge CFDictionaryRef)attrs,
                                            &keyError);
    if (keyError) CFRelease(keyError);
    if (!secKey) {
        if (error) *error = KlyxError(-3, @"The private key in this certificate is not a usable RSA key.");
        return NO;
    }

    if (outCertDER) *outCertDER = der;
    if (outKey) *outKey = secKey; // caller owns
    return YES;
}

/// Shared defaults for the certificate, mirroring LCUtils.m's lookup order.
static NSData *_Nullable KlyxCertificateData(void) {
    NSData *d = KlyxReadShared(KlyxCertificateDataKey);
    return [d isKindOfClass:NSData.class] ? d : nil;
}

static NSString *_Nullable KlyxCertificatePassword(void) {
    NSString *p = KlyxReadShared(KlyxCertificatePasswordKey);
    return [p isKindOfClass:NSString.class] ? p : nil;
}

/// An explicit provisioning profile stored next to the certificate, if any.
static NSData *_Nullable KlyxProvisionData(void) {
    NSData *d = KlyxReadShared(KlyxProvisionDataKey);
    return [d isKindOfClass:NSData.class] && ((NSData *)d).length ? d : nil;
}

#pragma mark - ZSigner

// Declared in a class extension because zsigner.h only publishes the public
// surface that LCUtils.m uses.
@interface ZSigner ()
+ (BOOL)klyx_signAppAtPath:(NSString *)appPath
                  bundleId:(NSString *)bundleId
                      cert:(NSData *_Nullable)p12
                      pass:(NSString *_Nullable)password
                  progress:(NSProgress *_Nullable)progress
                     error:(NSError **)error;
@end

@implementation ZSigner

+ (NSProgress *)signWithAppPath:(NSString *)appPath
                       bundleId:(NSString *)bundleId
                           cert:(NSData *_Nullable)key
                           pass:(NSString *_Nullable)pass
              completionHandler:(void (^)(BOOL, NSError *_Nullable))completionHandler {
    NSProgress *progress = [NSProgress progressWithTotalUnitCount:100];

    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        NSError *error = nil;
        BOOL ok = [self klyx_signAppAtPath:appPath
                                  bundleId:bundleId
                                      cert:key ?: KlyxCertificateData()
                                      pass:pass ?: KlyxCertificatePassword()
                                  progress:progress
                                     error:&error];
        dispatch_async(dispatch_get_main_queue(), ^{
            if (completionHandler) completionHandler(ok, error);
        });
    });

    return progress;
}

+ (BOOL)klyx_signAppAtPath:(NSString *)appPath
                  bundleId:(NSString *)bundleId
                      cert:(NSData *_Nullable)p12
                      pass:(NSString *_Nullable)password
                  progress:(NSProgress *_Nullable)progress
                     error:(NSError **)error {
    NSData *certDER = nil;
    SecKeyRef key = NULL;
    if (!KlyxLoadIdentity(p12, password, &certDER, &key, error)) {
        return NO;
    }

    KlyxSignatureContext ctx = { .key = key, .allocator = kCFAllocatorDefault };

    sayo_identity identity;
    memset(&identity, 0, sizeof identity);
    identity.cert_der = (const uint8_t *)certDER.bytes;
    identity.cert_len = (size_t)certDER.length;
    // A .p12 carries no Apple intermediates: resolve them from the vendored
    // Apple root/intermediate store so the CMS chain is complete.
    const uint8_t *chain_ptrs[4];
    size_t chain_lens[4];
    size_t chain_count = sayo_apple_chain((const uint8_t *)certDER.bytes,
                                          (size_t)certDER.length,
                                          chain_ptrs, chain_lens, 4);
    identity.chain_der = chain_count ? chain_ptrs : NULL;
    identity.chain_len = chain_count ? chain_lens : NULL;
    identity.chain_count = chain_count;
    identity.sign = KlyxSignThunk;
    identity.sign_ctx = &ctx;

    sayo_sign_options opts;
    memset(&opts, 0, sizeof opts);
    const char *bundle = bundleId.length ? bundleId.UTF8String : NULL;
    opts.bundle_id = bundle;
    opts.compression_level = 6;

    // NULL profile = keep the app's own entitlements (embedded.mobileprovision
    // first, then a minimal wildcard set); an explicitly stored profile wins.
    NSData *provision = KlyxProvisionData();
    int rc = sayo_sign_app(appPath.fileSystemRepresentation,
                           provision.bytes, (size_t)provision.length,
                           &identity, &opts,
                           progress ? KlyxProgressThunk : NULL,
                           (__bridge void *)progress);

    CFRelease(key);

    if (progress) {
        progress.completedUnitCount = progress.totalUnitCount;
    }

    if (rc != 0) {
        if (error) *error = KlyxError(rc, SayoLastError(@"Signing failed."));
        return NO;
    }
    return YES;
}

+ (NSProgress *)signIPAAtPath:(NSString *)ipaPath
           outputPath:(NSString *)outPath
              workDir:(NSString *)workDir
             bundleId:(NSString *_Nullable)bundleId
                 cert:(NSData *_Nullable)key
                 pass:(NSString *_Nullable)pass
    completionHandler:(void (^)(BOOL success, NSError *_Nullable error))completionHandler {
    NSProgress *progress = [NSProgress progressWithTotalUnitCount:100];

    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        NSError *error = nil;
        NSData *certDER = nil;
        SecKeyRef secKey = NULL;
        BOOL ok = KlyxLoadIdentity(key ?: KlyxCertificateData(),
                                   pass ?: KlyxCertificatePassword(),
                                   &certDER, &secKey, &error);
        if (ok) {
            KlyxSignatureContext ctx = { .key = secKey, .allocator = kCFAllocatorDefault };

            sayo_identity identity;
            memset(&identity, 0, sizeof identity);
            identity.cert_der = (const uint8_t *)certDER.bytes;
            identity.cert_len = (size_t)certDER.length;
            const uint8_t *chain_ptrs[4];
            size_t chain_lens[4];
            size_t chain_count = sayo_apple_chain((const uint8_t *)certDER.bytes,
                                                  (size_t)certDER.length,
                                                  chain_ptrs, chain_lens, 4);
            identity.chain_der = chain_count ? chain_ptrs : NULL;
            identity.chain_len = chain_count ? chain_lens : NULL;
            identity.chain_count = chain_count;
            identity.sign = KlyxSignThunk;
            identity.sign_ctx = &ctx;

            sayo_sign_options opts;
            memset(&opts, 0, sizeof opts);
            opts.bundle_id = bundleId.length ? bundleId.UTF8String : NULL;
            opts.compression_level = 6;

            NSData *provision = KlyxProvisionData();
            int rc = sayo_sign_ipa(ipaPath.fileSystemRepresentation,
                                   outPath.fileSystemRepresentation,
                                   workDir.fileSystemRepresentation,
                                   provision.bytes, (size_t)provision.length,
                                   &identity, &opts,
                                   KlyxProgressThunk, (__bridge void *)progress);
            CFRelease(secKey);
            if (rc != 0) {
                error = KlyxError(rc, SayoLastError(@"Signing the IPA failed."));
                ok = NO;
            }
        }
        dispatch_async(dispatch_get_main_queue(), ^{
            progress.completedUnitCount = progress.totalUnitCount;
            if (completionHandler) completionHandler(ok, error);
        });
    });

    return progress;
}

+ (BOOL)adhocSignMachOAtPath:(NSString *)path
                    bundleId:(NSString *)bundleId
             entitlementData:(NSData *_Nullable)entitlementData {
    // Ad-hoc signing: a code directory with no CMS slot (what `ldid -S` writes).
    // LCUtils.archiveIPAWithBundleName: uses this before handing a bundle to
    // TrollStore, which accepts ad-hoc signatures.
    const char *ident = bundleId.length ? bundleId.UTF8String : "adhoc";
    int rc = sayo_sign_macho_file(path.fileSystemRepresentation, ident, NULL,
                                  entitlementData.bytes, (size_t)entitlementData.length,
                                  NULL);
    return rc == 0;
}

+ (NSProgress *)signMachOPathArr:(NSArray<NSString *> *)machoPathArr
                        bundleId:(NSString *)bundleId
                            cert:(NSData *_Nullable)key
                            pass:(NSString *_Nullable)pass
               completionHandler:(void (^)(BOOL, NSError *_Nullable))completionHandler {
    // Loose Mach-O files (tweak dylibs and the like), signed one by one with the
    // same identity — sayo_sign_macho_file, NOT sayo_sign_app, which needs an
    // .app directory with an Info.plist.
    NSProgress *progress = [NSProgress progressWithTotalUnitCount:(int64_t)MAX(machoPathArr.count, 1)];
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        NSError *firstError = nil;
        BOOL allOK = YES;

        NSData *certDER = nil;
        SecKeyRef secKey = NULL;
        if (!KlyxLoadIdentity(key ?: KlyxCertificateData(),
                              pass ?: KlyxCertificatePassword(),
                              &certDER, &secKey, &firstError)) {
            allOK = NO;
        } else {
            KlyxSignatureContext ctx = { .key = secKey, .allocator = kCFAllocatorDefault };
            sayo_identity identity;
            memset(&identity, 0, sizeof identity);
            identity.cert_der = (const uint8_t *)certDER.bytes;
            identity.cert_len = (size_t)certDER.length;
            const uint8_t *chain_ptrs[4];
            size_t chain_lens[4];
            size_t chain_count = sayo_apple_chain((const uint8_t *)certDER.bytes,
                                                  (size_t)certDER.length,
                                                  chain_ptrs, chain_lens, 4);
            identity.chain_der = chain_count ? chain_ptrs : NULL;
            identity.chain_len = chain_count ? chain_lens : NULL;
            identity.chain_count = chain_count;
            identity.sign = KlyxSignThunk;
            identity.sign_ctx = &ctx;

            // Team for the loose files: the certificate's OU, the same source
            // sayo_sign_app uses for the bundles it stamps.
            char team[64] = "";
            sayo_cert_info info;
            memset(&info, 0, sizeof info);
            if (sayo_cert_parse(certDER.bytes, (size_t)certDER.length, &info) == 0 && info.subject_ou[0]) {
                snprintf(team, sizeof team, "%s", info.subject_ou);
            }

            for (NSString *path in machoPathArr) {
                const char *base = path.lastPathComponent.UTF8String ?: "tweak";
                char ident[300];
                snprintf(ident, sizeof ident, "%s", base);
                char *dot = strrchr(ident, '.');
                if (dot && dot != ident) *dot = 0;
                if (sayo_sign_macho_file(path.fileSystemRepresentation, ident, team,
                                         NULL, 0, &identity) != 0) {
                    firstError = KlyxError(-4, SayoLastError(
                        [NSString stringWithFormat:@"Could not sign %@.", path.lastPathComponent]));
                    allOK = NO;
                    break;
                }
                progress.completedUnitCount += 1;
            }
            CFRelease(secKey);
        }

        dispatch_async(dispatch_get_main_queue(), ^{
            if (completionHandler) completionHandler(allOK, firstError);
        });
    });
    return progress;
}

+ (nullable NSString *)getTeamIdWithCert:(NSData *_Nullable)cert pass:(NSString *_Nullable)pass {
    NSData *certDER = nil;
    SecKeyRef key = NULL;
    if (!KlyxLoadIdentity(cert, pass, &certDER, &key, NULL)) return nil;
    CFRelease(key);

    sayo_cert_info info;
    memset(&info, 0, sizeof info);
    if (sayo_cert_parse(certDER.bytes, (size_t)certDER.length, &info) != 0) return nil;

    // Apple puts the 10-character team id in the OU of a development certificate.
    NSString *ou = [NSString stringWithUTF8String:info.subject_ou];
    return ou.length ? ou : nil;
}

+ (int)checkCert:(NSData *_Nullable)cert
            pass:(NSString *_Nullable)pass
completionHandler:(void (^)(int, NSDate *_Nullable, NSString *_Nullable, NSString *_Nullable))completionHandler {
    NSData *certDER = nil;
    SecKeyRef key = NULL;
    NSError *error = nil;
    if (!KlyxLoadIdentity(cert, pass, &certDER, &key, &error)) {
        if (completionHandler) {
            dispatch_async(dispatch_get_main_queue(), ^{
                completionHandler(-1, nil, nil, error.localizedDescription);
            });
        }
        return -1;
    }
    CFRelease(key);

    sayo_cert_info info;
    memset(&info, 0, sizeof info);
    if (sayo_cert_parse(certDER.bytes, (size_t)certDER.length, &info) != 0) {
        if (completionHandler) {
            dispatch_async(dispatch_get_main_queue(), ^{
                completionHandler(-1, nil, nil, SayoLastError(@"The certificate could not be parsed."));
            });
        }
        return -1;
    }

    NSDate *expiry = [NSDate dateWithTimeIntervalSince1970:(NSTimeInterval)info.not_after];
    NSString *ou = [NSString stringWithUTF8String:info.subject_ou];
    BOOL expired = expiry.timeIntervalSinceNow < 0;

    if (completionHandler) {
        dispatch_async(dispatch_get_main_queue(), ^{
            completionHandler(expired ? -1 : 0, expiry, ou, expired ? @"The certificate has expired." : nil);
        });
    }
    return expired ? -1 : 0;
}

@end

NS_ASSUME_NONNULL_END
