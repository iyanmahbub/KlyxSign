/* Host-only C11 test harness wrapping Core/KlyxMachO for Python ctypes tests. */
#include "KlyxMachO.h"
#include "KlyxZip.h"
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

int klyx_harness_prepare_file(const char *path,
                              size_t superblob_size,
                              uint8_t **out_buf,
                              size_t *out_code_limit,
                              size_t *out_total_size) {
    FILE *fp = fopen(path, "rb");
    if (!fp) return -1;
    if (fseek(fp, 0, SEEK_END) != 0) { fclose(fp); return -1; }
    long sz = ftell(fp);
    if (sz <= 0 || fseek(fp, 0, SEEK_SET) != 0) { fclose(fp); return -1; }
    uint8_t *raw = (uint8_t *)malloc((size_t)sz);
    if (!raw) { fclose(fp); return -1; }
    if (fread(raw, 1, (size_t)sz, fp) != (size_t)sz) {
        free(raw);
        fclose(fp);
        return -1;
    }
    fclose(fp);
    KlyxMachOStatus rc = klyx_macho_prepare_slice_signature(
        raw, (size_t)sz, superblob_size, out_buf, out_code_limit, out_total_size
    );
    free(raw);
    return (int)rc;
}

int klyx_harness_commit_file(const char *path,
                             uint8_t *prepared,
                             size_t total_size,
                             size_t code_limit,
                             const uint8_t *superblob,
                             size_t superblob_size) {
    KlyxMachOStatus rc = klyx_macho_write_superblob(
        prepared, total_size, code_limit, superblob, superblob_size
    );
    if (rc != KLYX_MACHO_OK) return (int)rc;
    FILE *fp = fopen(path, "wb");
    if (!fp) return -1;
    size_t written = fwrite(prepared, 1, total_size, fp);
    fclose(fp);
    return written == total_size ? 0 : -1;
}
