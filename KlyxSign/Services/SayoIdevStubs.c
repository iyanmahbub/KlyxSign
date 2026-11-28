//
//  SayoIdevStubs.c
//  KlyxSign
//
//  Link stubs for the rust/sayoidev pairing-tunnel C API.
//
//  WHY STUBS
//  ---------
//  Engines/KlyxSignerUI/Sources/Pairing.swift calls the `sayo_idev_*` functions
//  declared in Engines/KlyxSignerUI/Sources/sayoidev.h (the tunnel used for
//  iOS 27 on-device installs). The real implementation is a Rust staticlib
//  (Engines/KlyxIdev) whose dependency is fetched by git, so it cannot be built
//  by an Xcode build phase offline -- and CI rejects committed `.a` binaries
//  ("Reject committed binaries" in .github/workflows/ci.yml). Without something
//  on the link line the target fails to link, and Pairing.swift's calls would
  //  never reach a working tunnel anyway.
//
//  These stubs keep the target linking and make every pairing/tunnel entry point
//  fail with a clear message instead of crashing. To build with the real tunnel:
//
//      1. cargo build --release   (in Engines/KlyxIdev)
//      2. cp target/release/libsayoidev.a Engines/KlyxIdev/lib/
//      3. In project.yml: add KLYX_IDEV to SWIFT_ACTIVE_COMPILATION_CONDITIONS
//         and GCC_PREPROCESSOR_DEFINITIONS, add Engines/KlyxIdev/lib to
//         LIBRARY_SEARCH_PATHS, and add -lsayoidev to OTHER_LDFLAGS.
//
//  With KLYX_IDEV defined this file compiles to nothing and the staticlib
//  provides the symbols.
//

#ifndef KLYX_IDEV

#include "sayoidev.h"

#include <stdlib.h>
#include <string.h>

struct SayoCancel {
    int signalled;
};

static void sayo_idev_unavailable(char *err, size_t err_len) {
    static const char msg[] =
        "This build does not include the pairing tunnel (libsayoidev). "
        "See Engines/README.md for how to build it.";
    if (err && err_len) {
        size_t n = sizeof(msg) - 1;
        if (n >= err_len) n = err_len - 1;
        memcpy(err, msg, n);
        err[n] = '\0';
    }
}

SayoCancel *sayo_idev_cancel_new(void) {
    return calloc(1, sizeof(struct SayoCancel));
}

void sayo_idev_cancel_signal(const SayoCancel *c) {
    if (c) ((SayoCancel *)c)->signalled = 1;
}

void sayo_idev_cancel_free(SayoCancel *c) {
    free(c);
}

int32_t sayo_idev_pair_host(const char *name, const char *model, const char *out_path,
                            sayo_idev_ready_cb ready, sayo_idev_pin_cb pin, void *ctx,
                            const SayoCancel *cancel, char *err, size_t err_len) {
    (void)name; (void)model; (void)out_path;
    (void)ready; (void)pin; (void)ctx; (void)cancel;
    sayo_idev_unavailable(err, err_len);
    return -1;
}

int32_t sayo_idev_check(const char *pairing_path, const char *addr, uint16_t port,
                        char *out, size_t out_len, char *err, size_t err_len) {
    (void)pairing_path; (void)addr; (void)port;
    (void)out; (void)out_len;
    sayo_idev_unavailable(err, err_len);
    return -1;
}

int32_t sayo_idev_install(const char *pairing_path, const char *addr, uint16_t port,
                          const char *ipa_path, sayo_idev_progress_cb progress, void *ctx,
                          char *err, size_t err_len) {
    (void)pairing_path; (void)addr; (void)port; (void)ipa_path;
    (void)progress; (void)ctx;
    sayo_idev_unavailable(err, err_len);
    return -1;
}

#endif /* !KLYX_IDEV */
