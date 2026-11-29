//
//  KlyxSignerShim.h
//  KlyxSign
//
//  Public declaration of the `ZSigner` interface that KlyxSandbox calls, implemented
//  on top of KlyxCoreC in KlyxSign/Services/KlyxSignerShim.m.
//
//  This replaces Engines/KlyxSandbox/ZSign/zsigner.h in the bridging header. The
//  method signatures are copied verbatim from that header so LCUtils.m's
//  `[ZSigner signWithAppPath:c…]` calls bind to this implementation. Credential
//  accessors read the device-only Keychain record written by CertificateSyncService;
//  private signing material is never read from UserDefaults.
//
//  Reason for the substitution: ZSign is C++ over OpenSSL. OpenSSL is not vendored
//  (Engines/KlyxSandbox/.gitignore ignores Dependencies/OpenSSL.xcframework and
//  Resources/Frameworks/OpenSSL.framework), so ZSign cannot compile here. KlyxCoreC is a
//  self-contained C signer, and Security.framework supplies the RSA callback.
//

#ifndef KLYX_SIGNER_SHIM_H
#define KLYX_SIGNER_SHIM_H

#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

#ifndef KLYX_ZSIGNER_INTERFACE
#define KLYX_ZSIGNER_INTERFACE
@interface ZSigner : NSObject

+ (NSProgress *)signWithAppPath:(NSString *)appPath
                       bundleId:(NSString *)bundleId
                           cert:(nullable NSData *)key
                           pass:(nullable NSString *)pass
              completionHandler:(void (^_Nullable)(BOOL success, NSError *_Nullable error))completionHandler;

// Signs an .ipa (or .tipa) archive: unpacks to workDir, signs the .app inside and
// re-packs to outputPath. This is the entry the host's SigningEngineService uses;
// signWithAppPath: stays the unpacked-.app path LCUtils.m calls.
+ (NSProgress *)signIPAAtPath:(NSString *)ipaPath
                   outputPath:(NSString *)outPath
                      workDir:(NSString *)workDir
                     bundleId:(nullable NSString *)bundleId
                         cert:(nullable NSData *)key
                         pass:(nullable NSString *)pass
            completionHandler:(void (^_Nullable)(BOOL success, NSError *_Nullable error))completionHandler;

+ (BOOL)adhocSignMachOAtPath:(NSString *)path
                    bundleId:(NSString *)bundleId
             entitlementData:(NSData *)entitlementData;

+ (NSProgress *)signMachOPathArr:(NSArray<NSString *> *)machoPathArr
                        bundleId:(NSString *)bundleId
                            cert:(nullable NSData *)key
                            pass:(nullable NSString *)pass
               completionHandler:(void (^_Nullable)(BOOL success, NSError *_Nullable error))completionHandler;

// Used for ADP/Enterprise certificates only; not part of the normal JIT-less path.
+ (nullable NSString *)getTeamIdWithCert:(nullable NSData *)cert pass:(nullable NSString *)pass;

+ (int)checkCert:(nullable NSData *)cert
            pass:(nullable NSString *)pass
completionHandler:(void (^_Nullable)(int status, NSDate *_Nullable expirationDate,
                            NSString *_Nullable organizationalUnitName,
                            NSString *_Nullable error))completionHandler;

/// Device-only Keychain accessors used by the vendored LiveContainer wrappers.
+ (nullable NSData *)certificateData;
+ (nullable NSString *)certificatePassword;
+ (nullable NSData *)certificateDER;
+ (nullable NSData *)certificateKeyTag;
+ (BOOL)setCertificateData:(nullable NSData *)data password:(nullable NSString *)password;
+ (void)setCertificatePassword:(nullable NSString *)password;

@end
#endif // KLYX_ZSIGNER_INTERFACE

NS_ASSUME_NONNULL_END

#endif /* KLYX_SIGNER_SHIM_H */
