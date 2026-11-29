/* Host ABI smoke only. No device, network, keys, or pairing record required. */
#include "sayoidev.h"
#include <string.h>

int main(void) {
    SayoCancel *cancel = sayo_idev_cancel_new();
    if (!cancel) return 1;
    sayo_idev_cancel_signal(cancel);
    sayo_idev_cancel_free(cancel);

    char error[64] = {0};
    int status = sayo_idev_check(NULL, NULL, 0, NULL, 0, error, sizeof(error));
    /* Distinguishes the Rust argument check from the simulator unavailable stub. */
    return status == -1 && strcmp(error, "missing argument") == 0 ? 0 : 1;
}
