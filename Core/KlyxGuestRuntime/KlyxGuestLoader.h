/*
 * KlyxGuestLoader.h
 * Core/KlyxGuestRuntime
 *
 * Clean-room first-party guest `.app` Mach-O loader and process-entry dispatcher
 * for iOS 16.0+.
 */

#ifndef KLYX_GUEST_LOADER_H
#define KLYX_GUEST_LOADER_H

#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

#ifdef __cplusplus
extern "C" {
#endif

/* Process-level guest dispatcher invoked from `GuestLaunchGate.dispatch()` prior
 * to `KlyxSignApp.main()`.
 * Returns 0 immediately when no guest launch is pending so the host SwiftUI UI starts.
 * When a guest launch is pending, installs sandbox hooks, loads enabled tweaks,
 * `dlopen()`s the guest executable, and invokes its `main(argc, argv)`. */
int KlyxGuestRuntimeMain(int argc, char * _Nullable * _Nullable argv);

/* Records a pending guest launch ticket in the host standard defaults prior to
 * process re-entry. */
void KlyxScheduleGuestLaunch(NSString *bundlePath,
                             NSString *bundleIdentifier,
                             NSString *sandboxRootPath,
                             NSString *containerUUID,
                             NSArray<NSString *> *tweakDylibPaths,
                             BOOL bypassTweaks);

#ifdef __cplusplus
}
#endif

NS_ASSUME_NONNULL_END

#endif /* KLYX_GUEST_LOADER_H */
