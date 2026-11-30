/*
 * KlyxZip.h
 * Core/KlyxMachO
 *
 * Clean-room hardened C11 ZIP/IPA archive extractor and creator backed by zlib.
 * Enforces strict path-traversal, symlink, case-collision, local/central header
 * consistency, CRC-32, and decompression-bomb bounds.
 */

#ifndef KLYX_ZIP_H
#define KLYX_ZIP_H

#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

typedef void (*klyx_zip_progress_fn)(void *ctx, double progress, const char *stage);

/* Extracts `zip_path` into `dest_dir`. Returns 0 on success, -1 on error
 * (writing a diagnostic message into `err_buf` when non-NULL). */
int klyx_zip_extract(const char *zip_path,
                     const char *dest_dir,
                     klyx_zip_progress_fn progress,
                     void *progress_ctx,
                     char *err_buf,
                     size_t err_cap);

/* Packages the contents of `src_dir` into `zip_path` at `compression_level` (0..9),
 * preserving POSIX executable permissions in external attributes. */
int klyx_zip_create(const char *src_dir,
                    const char *zip_path,
                    int compression_level,
                    klyx_zip_progress_fn progress,
                    void *progress_ctx,
                    char *err_buf,
                    size_t err_cap);

#ifdef __cplusplus
}
#endif

#endif /* KLYX_ZIP_H */
