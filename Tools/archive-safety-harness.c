#include "KlyxZip.h"

#include <stdio.h>
#include <string.h>

int main(int argc, char **argv) {
    if (argc != 4) {
        fprintf(stderr, "usage: archive-safety-harness ZIP DEST expect-success|expect-failure\n");
        return 2;
    }
    int expected_success = strcmp(argv[3], "expect-success") == 0;
    if (!expected_success && strcmp(argv[3], "expect-failure") != 0) {
        return 2;
    }

    char err_buf[512] = {0};
    int result = klyx_zip_extract(argv[1], argv[2], NULL, NULL, err_buf, sizeof(err_buf));
    int succeeded = result == 0;
    if (succeeded != expected_success) {
        fprintf(stderr, "unexpected unzip result (%d): %s\n", result, err_buf);
        return 1;
    }
    if (!succeeded) {
        fprintf(stdout, "rejected: %s\n", err_buf);
    }
    return 0;
}
