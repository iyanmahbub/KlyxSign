//
//  KlyxSignerShim.h
//  KlyxSign
//
//  Public declaration of the `ZSigner` interface that KlyxSandbox calls, implemented
//  on top of KlyxCoreC in KlyxSign/Services/KlyxSignerShim.m.
//
//  This replaces Engines/KlyxSandbox/ZSign/zsigner.h in the bridging header. The
//  method signatures are copied verbatim from that header so LCUtils.m's
//  `[ZSigner signWithAppPath:c…]` calls bind to this implementation with no changes to
//  the vendored Objective-C.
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

@interface ZSigner : NSObject

+ (NSProgress *)signWithAppPath:(NSString *)appPath
                       bundleId:(NSString *)bundleId
                           cert:(NSData *)key
                           pass:(NSString *)pass
              completionHandler:(void (^)(BOOL success, NSError *_Nullable error))completionHandler;

+ (BOOL)adhocSignMachOAtPath:(NSString *)path
                    bundleId:(NSString *)bundleId
             entitlementData:(NSData *)entitlementData;

+ (NSProgress *)signMachOPathArr:(NSArray<NSString *> *)machoPathArr
                        bundleId:(NSString *)bundleId
                            cert:(NSData *)key
                            pass:(NSString *)pass
               completionHandler:(void (^)(BOOL success, NSError *_Nullable error))completionHandler;

// Used for ADP/Enterprise certificates only; not part of the normal JIT-less path.
+ (nullable NSString *)getTeamIdWithCert:(NSData *)cert pass:(NSString *)pass;

+ (int)checkCert:(NSData *)cert
            pass:(NSString *)pass
completionHandler:(void (^)(int status, NSDate *_Nullable expirationDate,
                            NSString *_Nullable organizationalUnitName,
                            NSString *_Nullable error))completionHandler;

@end

NS_ASSUME_NONNULL_END

#endif /* KLYX_SIGNER_SHIM_H */
