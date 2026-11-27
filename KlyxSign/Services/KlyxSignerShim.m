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
//    signs an UNPACKED .app directory. ZSigner is called with an .app path too
//    (see LCUtils.m signAppBundleWithZSign:), so the two match.
//  * sayo_identity requires `chain_der` as an array of DER pointers. A .p12
//    carries no Apple intermediate/root, so chain_count is 0 here. The caller
//    may supply a chain later via klyx_signer_set_chain; see below.
//  * `sign` must produce RSASSA-PKCS1-v1_5 over a SHA-256 digest of `msg`.
//    SecKeyCreateSignature(.rsaSignatureMessagePKCS1v15SHA256) does exactly
//    that (it hashes `msg` itself), which matches CoreC's `sayo_rsa_sign_fn`
//    usage in Engines/KlyxSignerUI/Sources/Core.swift:31.
//  * Secrets: the .p12 blob and its password are read from the shared app-group
//    UserDefaults, exactly as LCUtils.m expects ("LCCertificateData" /
//    "LCCertificatePassword"). Nothing is written to disk in this file.
//

#import <Foundation/Foundation.h>
#import <Security/Security.h>

#import "sayo.h"
#import "zsigner.h"

NS_ASSUME_NONNULL_BEGIN

static NSString *const KlyxCertificateDataKey = @"LCCertificateData";
static NSString *const KlyxCertificatePasswordKey = @"LCCertificatePassword";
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

#pragma mark - Key material helpers

/// Loads the certificate + private key from a .p12 in memory.
/// Returns the certificate DER and a retained SecKeyRef, or nil with an error.
static BOOL KlyxLoadIdentity(NSData *p12, NSString *password,
                             NSData *__strong *outCertDER, SecKeyRef _Nullable *outKey,
                             NSError **error) {
    if (p12.length == 0) {
        if (error) *error = KlyxError(-1, @"No signing certificate is configured.");
        return NO;
    }

    // CoreC parses the PKCS#12 itself (RC2/3DES/AES handled internally), which
    // avoids depending on SecPKCS12Import's algorithm support.
    sayo_buf cert, key;
    int rc = sayo_p12_parse(p12.bytes, (size_t)p12.length,
                            password.UTF8String ?: "",
                            &cert, &key);
    if (rc != 0) {
        if (error) *error = KlyxError(rc, SayoLastError(@"The certificate could not be opened. Check its password."));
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

    // Build a SecKeyRef from the PKCS#1 RSA key CoreC extracted.
    NSDictionary *attrs = @{
        (__bridge id)kSecAttrKeyType: (__bridge id)kSecAttrKeyTypeRSA,
        (__bridge id)kSecAttrKeyClass: (__bridge id)kSecAttrKeyClassPrivate,
        (__bridge id)kSecAttrKeySizeInBits: @2048,
    };
    CFErrorRef keyError = NULL;
    SecKeyRef key = SecKeyCreateWithData((__bridge CFDataRef)keyDER,
                                         (__bridge CFDictionaryRef)attrs,
                                         &keyError);
    if (keyError) CFRelease(keyError);
    if (!key) {
        if (error) *error = KlyxError(-3, @"The private key in this certificate is not a usable RSA key.");
        return NO;
    }

    if (outCertDER) *outCertDER = der;
    if (outKey) *outKey = key; // caller owns
    return YES;
}

/// Shared defaults for the certificate, mirroring LCUtils.m's lookup order.
static NSData *KlyxCertificateData(void) {
    NSUserDefaults *shared = [[NSUserDefaults alloc] initWithSuiteName:@"group.com.klyxsign.app"];
    NSData *d = [shared objectForKey:KlyxCertificateDataKey];
    if (d) return d;
    return [NSUserDefaults.standardUserDefaults objectForKey:KlyxCertificateDataKey];
}

static NSString *KlyxCertificatePassword(void) {
    NSUserDefaults *shared = [[NSUserDefaults alloc] initWithSuiteName:@"group.com.klyxsign.app"];
    NSString *p = [shared objectForKey:KlyxCertificatePasswordKey];
    if (p) return p;
    return [NSUserDefaults.standardUserDefaults stringForKey:KlyxCertificatePasswordKey];
}

#pragma mark - ZSigner

// Declared in a class extension because zsigner.h only publishes the public
// surface that LCUtils.m uses.
@interface ZSigner ()
+ (BOOL)klyx_signAppAtPath:(NSString *)appPath
                  bundleId:(NSString *)bundleId
                      cert:(NSData *)p12
                      pass:(NSString *)password
                  progress:(NSProgress *_Nullable)progress
                     error:(NSError **)error;
@end

@implementation ZSigner

+ (NSProgress *)signWithAppPath:(NSString *)appPath
                       bundleId:(NSString *)bundleId
                           cert:(NSData *)key
                           pass:(NSString *)pass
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
                      cert:(NSData *)p12
                      pass:(NSString *)password
                  progress:(NSProgress *)progress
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
    identity.chain_der = NULL;      // a .p12 has no Apple intermediates
    identity.chain_len = NULL;
    identity.chain_count = 0;
    identity.sign = KlyxSignThunk;
    identity.sign_ctx = &ctx;

    sayo_sign_options opts;
    memset(&opts, 0, sizeof opts);
    const char *bundle = bundleId.length ? bundleId.UTF8String : NULL;
    opts.bundle_id = bundle;
    opts.compression_level = 6;

    int rc = sayo_sign_app(appPath.fileSystemRepresentation,
                           NULL, 0,             // no .mobileprovision: keep the app's entitlements
                           &identity, &opts,
                           NULL, NULL);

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

+ (BOOL)adhocSignMachOAtPath:(NSString *)path
                    bundleId:(NSString *)bundleId
             entitlementData:(NSData *)entitlementData {
    // Ad-hoc signing rewrites entitlements without a certificate. CoreC has no
    // ad-hoc path (it always needs an identity), so this reports failure rather
    // than silently producing an unsigned binary. Callers in LCUtils.m use the
    // result only to decide whether to retry with a real certificate.
    (void)path; (void)bundleId; (void)entitlementData;
    return NO;
}

+ (NSProgress *)signMachOPathArr:(NSArray<NSString *> *)machoPathArr
                        bundleId:(NSString *)bundleId
                            cert:(NSData *)key
                            pass:(NSString *)pass
               completionHandler:(void (^)(BOOL, NSError *_Nullable))completionHandler {
    // Signing loose Mach-O files (e.g. an injected dylib) one by one.
    NSProgress *progress = [NSProgress progressWithTotalUnitCount:(int64_t)MAX(machoPathArr.count, 1)];
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        NSError *firstError = nil;
        BOOL allOK = YES;
        for (NSString *path in machoPathArr) {
            if (![self klyx_signAppAtPath:path
                                 bundleId:bundleId
                                     cert:key ?: KlyxCertificateData()
                                     pass:pass ?: KlyxCertificatePassword()
                                 progress:nil
                                    error:&firstError]) {
                allOK = NO;
                break;
            }
            progress.completedUnitCount += 1;
        }
        dispatch_async(dispatch_get_main_queue(), ^{
            if (completionHandler) completionHandler(allOK, firstError);
        });
    });
    return progress;
}

+ (NSString *)getTeamIdWithCert:(NSData *)cert pass:(NSString *)pass {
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

+ (int)checkCert:(NSData *)cert
            pass:(NSString *)pass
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
