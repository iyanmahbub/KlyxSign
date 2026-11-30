/*
 * KlyxSandboxHooks.h
 * Core/KlyxGuestRuntime
 *
 * Clean-room first-party guest container sandbox isolation hooks for iOS 16.0+.
 * Redirects `NSBundle.mainBundle`, `NSHomeDirectory()` / `NSSearchPathForDirectoriesInDomains`
 * (`Documents/`, `Library/`, `Caches/`, `tmp/`), `NSUserDefaults.standardUserDefaults`,
 * and `SecItem*` Keychain operations to an isolated per-guest container directory.
 */

#ifndef KLYX_SANDBOX_HOOKS_H
#define KLYX_SANDBOX_HOOKS_H

#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

typedef struct {
    const char *guest_bundle_path;
    const char *guest_bundle_id;
    const char *sandbox_root_path;
    const char *container_uuid;
} KlyxGuestSandboxConfig;

#ifdef __cplusplus
extern "C" {
#endif

/* Installs filesystem, NSBundle, NSUserDefaults, and Keychain isolation hooks
 * for the active guest container. Must be called before `dlopen()`ing the guest. */
BOOL KlyxInstallGuestSandboxHooks(const KlyxGuestSandboxConfig *config,
                                  NSString * _Nullable __autoreleasing * _Nullable outError);

/* Returns the active guest sandbox root path when guest isolation is active, or nil. */
NSString * _Nullable KlyxActiveGuestSandboxRoot(void);

#ifdef __cplusplus
}
#endif

NS_ASSUME_NONNULL_END

#endif /* KLYX_SANDBOX_HOOKS_H */
