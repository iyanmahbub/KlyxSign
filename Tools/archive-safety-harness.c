#include "sayo.h"

#include <errno.h>
#include <stdarg.h>
#include <stdio.h>
#include <string.h>
#include <sys/stat.h>
#include <sys/types.h>

static char last_error[1024];

const char *sayo_last_error(void) { return last_error; }

void sayo_set_error(const char *fmt, ...) {
    va_list args;
    va_start(args, fmt);
    vsnprintf(last_error, sizeof last_error, fmt, args);
    va_end(args);
}

int path_join(char *out, size_t cap, const char *a, const char *b) {
    int n = snprintf(out, cap, "%s/%s", a, b);
    return n < 0 || (size_t)n >= cap ? -1 : 0;
}

int mkdirs(const char *path) {
    char buffer[4096];
    size_t n = strlen(path);
    if (n == 0 || n >= sizeof buffer) return -1;
    memcpy(buffer, path, n + 1);
    for (char *p = buffer + 1; *p; p++) {
        if (*p != '/') continue;
        *p = '\0';
        if (mkdir(buffer, 0700) && errno != EEXIST) return -1;
        *p = '/';
    }
    if (mkdir(buffer, 0700) && errno != EEXIST) return -1;
    return 0;
}

int main(int argc, char **argv) {
    if (argc != 4) {
        fprintf(stderr, "usage: archive-safety-harness ZIP DEST expect-success|expect-failure\n");
        return 2;
    }
    int expected_success = strcmp(argv[3], "expect-success") == 0;
    if (!expected_success && strcmp(argv[3], "expect-failure") != 0) return 2;

    int result = sayo_unzip(argv[1], argv[2], NULL, NULL);
    int succeeded = result == 0;
    if (succeeded != expected_success) {
        fprintf(stderr, "unexpected unzip result (%d): %s\n", result, sayo_last_error());
        return 1;
    }
    if (!succeeded) fprintf(stdout, "rejected: %s\n", sayo_last_error());
    return 0;
}
