// Simulator-only implementation of the pairing transport ABI. A device link
// with no Rust library must fail, never fall back to these error responses.
#include <TargetConditionals.h>
#if TARGET_OS_SIMULATOR
#include "sayoidev.h"

#include <stdlib.h>
#include <string.h>

struct SayoCancel {
    int signalled;
};

static void sayo_idev_unavailable(char *err, size_t err_len) {
    static const char msg[] =
        "Pairing is unavailable in the iOS Simulator.";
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

#endif /* TARGET_OS_SIMULATOR */
