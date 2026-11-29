//
//  KlyxSign-Bridging-Header.h
//  KlyxSign
//
//  The single bridging header for the merged target. This is the file set as
//  SWIFT_OBJC_BRIDGING_HEADER in project.yml.
//
//  It has to expose BOTH vendored C/Objective-C surfaces plus the host's own, because
//  Swift in KlyxSign/, KlyxSandbox/ and KlyxSignerUI/ all compile into one module and
//  therefore share one bridging header. Xcode allows exactly one per target.
//
//  Every include below was checked against the actual file in Engines/:
//    KlyxCoreC/include/sayo.h                       (public C signer API)
//    KlyxSandbox/LiveContainer/LCSharedUtils.h      (@import Foundation)
//    KlyxSandbox/LiveContainer/LCMachOUtils.h
//    KlyxSandbox/LiveContainer/utils.h
//    KlyxSandbox/LiveContainer/Localization.h
//    KlyxSandbox/LiveContainer/LivePlugInSupport/LivePlugInServer.h
//    KlyxSandbox/LiveContainerSwiftUI/Models/LCAppInfo.h
//    KlyxSandbox/LiveContainerSwiftUI/Utilities/LCUtils.h
//    KlyxSandbox/LiveContainerSwiftUI/Utilities/unarchive.h
//    KlyxSandbox/LiveContainerSwiftUI/MultitaskSupport/*.h
//
//  HEADER_SEARCH_PATHS in project.yml makes the sandbox-relative includes resolve, so
//  the quoted paths in LiveContainerSwiftUI-Bridging-Header.h (e.g. "Utilities/LCUtils.h")
//  keep working without editing the vendored header.
//
//  Deliberately NOT included:
//    * KlyxSandbox/ZSign/zsigner.h  -> provided by KlyxSign/Services/KlyxSignerShim.h
//      (ZSign itself needs OpenSSL, which is not vendored; see that file's header).
//    * LiveContainer/main.c         -> defines a competing main().
//    * LaunchAppExtension/*         -> separate extension target.
//

#ifndef KLYX_SIGN_BRIDGING_HEADER_H
#define KLYX_SIGN_BRIDGING_HEADER_H

// ---- Host -------------------------------------------------------------------
#import "../Services/KlyxSignerShim.h"

// ---- Engines/KlyxCoreC ------------------------------------------------------
// Reached through HEADER_SEARCH_PATHS ("$(SRCROOT)/Engines/KlyxCoreC/include").
#include "sayo.h"

// ---- Engines/KlyxSignerUI: pairing tunnel -----------------------------------
// Declaration-only; the link is satisfied by KlyxSign/Services/SayoIdevStubs.c
// until a real libsayoidev.a is provided (see that file's header).
#include "sayoidev.h"

// ---- Engines/KlyxSandbox: runtime -------------------------------------------
#include "LCSharedUtils.h"
#include "LCMachOUtils.h"
#include "utils.h"
#include "Localization.h"
#include "LivePlugInSupport/LivePlugInServer.h"

// The guest dispatcher, defined in LiveContainer/LCBootstrap.m (compiled into
// this target). Upstream reaches it with dlsym from LiveContainer/main.c, which
// project.yml excludes because it is a competing main(); the host calls it
// directly before its own UI starts (KlyxSignApp.main).
int LiveContainerMain(int argc, char *argv[]);

// crt_externs.h (<crt_externs.h> is not in the iOS SDK's Swift overlay): the
// process argc/argv pointers the guest dispatcher is called with.
int *_NSGetArgc(void);
char ***_NSGetArgv(void);

// ---- Engines/KlyxSandbox: SwiftUI model layer -------------------------------
#include "Models/LCAppInfo.h"
#include "Utilities/LCUtils.h"
#include "Utilities/unarchive.h"

// ---- Engines/KlyxSandbox: multitasking --------------------------------------
#include "MultitaskSupport/AppSceneViewController.h"
#include "MultitaskSupport/DecoratedAppSceneViewController.h"
#include "MultitaskSupport/LCStatusBarManager.h"
#include "MultitaskSupport/PiPManager.h"
#include "MultitaskSupport/VirtualWindowsHostView.h"

#endif /* KLYX_SIGN_BRIDGING_HEADER_H */
