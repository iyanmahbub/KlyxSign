//
//  Compat.m
//  KlyxSign
//
//  Link-level shims for symbols that KlyxSandbox *declares and calls* but does not
//  define outside of upstream's own target graph.
//
//  FOUND BY: grepping declarations in LiveContainerSwiftUI/Utilities/LCUtils.h against
//  definitions across Engines/.
//
//    refreshFile                     declared, never called  -> no definition needed
//    dyld_get_program_sdk_version    declared, never called  -> no definition needed
//    dyld_get_sdk_version            declared and CALLED from
//                                      LiveContainerSwiftUI/Models/LCAppInfo.m:823
//                                      LiveContainerSwiftUI/Utilities/OfflineClassicModeProbe.m:258
//                                    but defined nowhere in the vendored tree.
//                                    -> defined here, or the app fails to link.
//
//  The version encoding is dyld's: for LC_VERSION_MIN_IPHONEOS / LC_BUILD_VERSION the
//  value is xxxx.yy.zz packed as (major << 16) | (minor << 8) | patch. Callers compare
//  against 0x20000 (iOS 2.0) and 0xb0000 (iOS 11.0) — see LCAppInfo.m setSpoofSDKVersion —
//  so returning the raw packed field is the correct contract.
//

#import <Foundation/Foundation.h>
#import <mach-o/loader.h>
#import <mach-o/nlist.h>
#import <stdint.h>

// Brings in the declaration so the signature cannot drift from LCUtils.h.
#import "LCUtils.h"

uint32_t dyld_get_sdk_version(const struct mach_header *mh) {
    if (!mh) return 0;

    const uint32_t magic = mh->magic;
    if (magic != MH_MAGIC_64 && magic != MH_MAGIC) {
        return 0;
    }

    const BOOL is64 = (magic == MH_MAGIC_64);
    const uint32_t ncmds = mh->ncmds;

    // Walk the load commands. The struct layouts differ between 32/64-bit, so step
    // through raw bytes using each command's cmdsize rather than a typed pointer.
    const uint8_t *cursor = (const uint8_t *)mh + (is64 ? sizeof(struct mach_header_64)
                                                       : sizeof(struct mach_header));

    for (uint32_t i = 0; i < ncmds; i++) {
        const struct load_command *lc = (const struct load_command *)cursor;
        if (lc->cmdsize < sizeof(struct load_command)) {
            break;  // malformed; stop rather than walk off the buffer
        }

        switch (lc->cmd) {
            case LC_VERSION_MIN_IPHONEOS:
            case LC_VERSION_MIN_MACOSX:
            case LC_VERSION_MIN_TVOS:
            case LC_VERSION_MIN_WATCHOS: {
                const struct version_min_command *vc = (const struct version_min_command *)lc;
                return vc->sdk;
            }
            case LC_BUILD_VERSION: {
                const struct build_version_command *bv = (const struct build_version_command *)lc;
                return bv->sdk;
            }
            default:
                break;
        }

        cursor += lc->cmdsize;
    }

    return 0;
}
