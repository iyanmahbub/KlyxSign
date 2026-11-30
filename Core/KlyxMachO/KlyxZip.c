/*
 * KlyxZip.c
 * Core/KlyxMachO
 *
 * Clean-room hardened C11 ZIP/IPA extractor and creator using zlib.
 */

#if !defined(_POSIX_C_SOURCE) && !defined(__APPLE__)
#define _POSIX_C_SOURCE 200809L
#endif

#include "KlyxZip.h"

#include <ctype.h>
#include <dirent.h>
#include <errno.h>
#include <stdarg.h>
#include <stdbool.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>
#include <zlib.h>

#define ZIP_SIG_LOCAL       0x04034B50U
#define ZIP_SIG_CENTRAL     0x02014B50U
#define ZIP_SIG_EOCD        0x06054B50U

#define ZIP_METHOD_STORED   0U
#define ZIP_METHOD_DEFLATE  8U

#define KLYX_ZIP_MAX_ENTRIES            65535U
#define KLYX_ZIP_MAX_ENTRY_BYTES        (512ULL * 1024ULL * 1024ULL)
#define KLYX_ZIP_MAX_TOTAL_BYTES        (2ULL * 1024ULL * 1024ULL * 1024ULL)
#define KLYX_ZIP_MAX_PATH_LEN           1024U
#define KLYX_ZIP_IO_CHUNK               65536U

static void set_zip_err(char *buf, size_t cap, const char *fmt, ...) {
    if (buf == NULL || cap == 0U) {
        return;
    }
    va_list args;
    va_start(args, fmt);
    vsnprintf(buf, cap, fmt, args);
    va_end(args);
}

static uint16_t rd16le(const uint8_t *p) {
    return (uint16_t)p[0] | ((uint16_t)p[1] << 8);
}

static uint32_t rd32le(const uint8_t *p) {
    return (uint32_t)p[0]
         | ((uint32_t)p[1] << 8)
         | ((uint32_t)p[2] << 16)
         | ((uint32_t)p[3] << 24);
}

static uint64_t rd64le(const uint8_t *p) {
    return (uint64_t)rd32le(p) | (((uint64_t)rd32le(p + 4)) << 32);
}

static void wr16le(uint8_t *p, uint16_t v) {
    p[0] = (uint8_t)(v & 0xFFU);
    p[1] = (uint8_t)((v >> 8) & 0xFFU);
}

static void wr32le(uint8_t *p, uint32_t v) {
    p[0] = (uint8_t)(v & 0xFFU);
    p[1] = (uint8_t)((v >> 8) & 0xFFU);
    p[2] = (uint8_t)((v >> 16) & 0xFFU);
    p[3] = (uint8_t)((v >> 24) & 0xFFU);
}

static bool is_safe_zip_path(const char *path, size_t len, bool *out_is_dir) {
    if (len == 0U || len >= KLYX_ZIP_MAX_PATH_LEN) {
        return false;
    }
    if (path[0] == '/' || path[0] == '\\') {
        return false;
    }
    for (size_t i = 0; i < len; ++i) {
        if (path[i] == '\0' || path[i] == '\\') {
            return false;
        }
    }
    bool is_dir = (path[len - 1U] == '/');
    size_t effective_len = is_dir ? (len - 1U) : len;
    if (effective_len == 0U) {
        return false;
    }

    size_t seg_start = 0U;
    for (size_t i = 0U; i <= effective_len; ++i) {
        if (i == effective_len || path[i] == '/') {
            size_t seg_len = i - seg_start;
            if (seg_len == 0U) {
                return false;
            }
            if ((seg_len == 1U && path[seg_start] == '.') ||
                (seg_len == 2U && path[seg_start] == '.' && path[seg_start + 1U] == '.')) {
                return false;
            }
            seg_start = i + 1U;
        }
    }
    if (out_is_dir != NULL) {
        *out_is_dir = is_dir;
    }
    return true;
}

static int ensure_parent_dirs(const char *full_path, bool include_leaf) {
    char tmp[4096];
    size_t n = strlen(full_path);
    if (n == 0U || n >= sizeof(tmp)) {
        return -1;
    }
    memcpy(tmp, full_path, n + 1U);
    for (char *p = tmp + 1; *p != '\0'; ++p) {
        if (*p == '/') {
            *p = '\0';
            if (mkdir(tmp, 0755) != 0 && errno != EEXIST) {
                return -1;
            }
            *p = '/';
        }
    }
    if (include_leaf) {
        if (mkdir(tmp, 0755) != 0 && errno != EEXIST) {
            return -1;
        }
    }
    return 0;
}

static void parse_zip64_extra(const uint8_t *extra,
                              size_t extra_len,
                              uint64_t *uncomp_size,
                              uint64_t *comp_size,
                              uint64_t *local_offset) {
    size_t pos = 0U;
    while (pos + 4U <= extra_len) {
        uint16_t header_id = rd16le(extra + pos);
        uint16_t data_sz = rd16le(extra + pos + 2U);
        pos += 4U;
        if (pos + data_sz > extra_len) {
            break;
        }
        if (header_id == 0x0001U) {
            size_t zpos = pos;
            if (*uncomp_size == 0xFFFFFFFFULL && zpos + 8U <= pos + data_sz) {
                *uncomp_size = rd64le(extra + zpos);
                zpos += 8U;
            }
            if (*comp_size == 0xFFFFFFFFULL && zpos + 8U <= pos + data_sz) {
                *comp_size = rd64le(extra + zpos);
                zpos += 8U;
            }
            if (*local_offset == 0xFFFFFFFFULL && zpos + 8U <= pos + data_sz) {
                *local_offset = rd64le(extra + zpos);
            }
            return;
        }
        pos += data_sz;
    }
}

static int compare_cstrings(const void *lhs, const void *rhs) {
    const char *a = *(const char *const *)lhs;
    const char *b = *(const char *const *)rhs;
    return strcmp(a, b);
}

static void free_string_list(char **items, size_t count) {
    if (items == NULL) {
        return;
    }
    for (size_t i = 0; i < count; ++i) {
        free(items[i]);
    }
    free(items);
}

typedef struct {
    char *name;
    uint16_t method;
    uint32_t crc;
    uint64_t comp_size;
    uint64_t uncomp_size;
    uint64_t local_offset;
    uint32_t unix_mode;
    bool is_dir;
} ZipCentralEntry;

static void free_central_entries(ZipCentralEntry *entries, size_t count) {
    if (entries == NULL) {
        return;
    }
    for (size_t i = 0; i < count; ++i) {
        free(entries[i].name);
    }
    free(entries);
}

static int find_eocd(FILE *fp, uint64_t file_size, uint8_t *out_eocd22, uint64_t *out_eocd_off) {
    uint64_t max_back = file_size < (65535ULL + 22ULL) ? file_size : (65535ULL + 22ULL);
    if (max_back < 22ULL) {
        return -1;
    }
    uint8_t *tail = (uint8_t *)malloc((size_t)max_back);
    if (tail == NULL) {
        return -1;
    }
    uint64_t start_off = file_size - max_back;
    if (fseek(fp, (long)start_off, SEEK_SET) != 0 ||
        fread(tail, 1, (size_t)max_back, fp) != (size_t)max_back) {
        free(tail);
        return -1;
    }
    for (size_t back = 22U; back <= (size_t)max_back; ++back) {
        size_t idx = (size_t)max_back - back;
        if (rd32le(tail + idx) == ZIP_SIG_EOCD) {
            uint16_t comment_len = rd16le(tail + idx + 20U);
            if (idx + 22U + comment_len == (size_t)max_back) {
                memcpy(out_eocd22, tail + idx, 22U);
                *out_eocd_off = start_off + (uint64_t)idx;
                free(tail);
                return 0;
            }
        }
    }
    free(tail);
    return -1;
}

static int extract_entry_stream(FILE *in_fp,
                                const ZipCentralEntry *entry,
                                const char *dest_file_path,
                                char *err_buf,
                                size_t err_cap) {
    if (fseek(in_fp, (long)entry->local_offset, SEEK_SET) != 0) {
        set_zip_err(err_buf, err_cap, "corrupt local header offset");
        return -1;
    }
    uint8_t lhdr[30];
    if (fread(lhdr, 1, sizeof(lhdr), in_fp) != sizeof(lhdr) || rd32le(lhdr) != ZIP_SIG_LOCAL) {
        set_zip_err(err_buf, err_cap, "missing local file header signature");
        return -1;
    }

    uint16_t local_method = rd16le(lhdr + 8U);
    uint16_t local_name_len = rd16le(lhdr + 26U);
    uint16_t local_extra_len = rd16le(lhdr + 28U);
    if (local_method != entry->method) {
        set_zip_err(err_buf, err_cap, "local/central compression method mismatch");
        return -1;
    }
    size_t central_name_len = strlen(entry->name);
    if (local_name_len != central_name_len) {
        set_zip_err(err_buf, err_cap, "local/central filename length mismatch");
        return -1;
    }

    char *local_name = (char *)malloc(local_name_len + 1U);
    if (local_name == NULL) {
        set_zip_err(err_buf, err_cap, "out of memory");
        return -1;
    }
    if (fread(local_name, 1, local_name_len, in_fp) != local_name_len) {
        free(local_name);
        set_zip_err(err_buf, err_cap, "truncated local filename");
        return -1;
    }
    local_name[local_name_len] = '\0';
    bool same_name = (strcmp(local_name, entry->name) == 0);
    free(local_name);
    if (!same_name) {
        set_zip_err(err_buf, err_cap, "local/central filename mismatch");
        return -1;
    }

    if (local_extra_len > 0U && fseek(in_fp, (long)local_extra_len, SEEK_CUR) != 0) {
        set_zip_err(err_buf, err_cap, "truncated local extra field");
        return -1;
    }

    if (entry->is_dir) {
        if (ensure_parent_dirs(dest_file_path, true) != 0) {
            set_zip_err(err_buf, err_cap, "could not create directory");
            return -1;
        }
        return 0;
    }

    if (ensure_parent_dirs(dest_file_path, false) != 0) {
        set_zip_err(err_buf, err_cap, "could not create parent directory");
        return -1;
    }

    FILE *out_fp = fopen(dest_file_path, "wb");
    if (out_fp == NULL) {
        set_zip_err(err_buf, err_cap, "could not open destination file for writing");
        return -1;
    }

    uint8_t *in_buf = (uint8_t *)malloc(KLYX_ZIP_IO_CHUNK);
    uint8_t *out_buf = (uint8_t *)malloc(KLYX_ZIP_IO_CHUNK);
    if (in_buf == NULL || out_buf == NULL) {
        free(in_buf);
        free(out_buf);
        fclose(out_fp);
        set_zip_err(err_buf, err_cap, "out of memory");
        return -1;
    }

    uint32_t running_crc = (uint32_t)crc32(0L, Z_NULL, 0);
    uint64_t comp_rem = entry->comp_size;
    uint64_t uncomp_written = 0ULL;
    int status = 0;

    if (entry->method == ZIP_METHOD_STORED) {
        if (entry->comp_size != entry->uncomp_size) {
            set_zip_err(err_buf, err_cap, "stored entry compressed/uncompressed size mismatch");
            status = -1;
        }
        while (status == 0 && comp_rem > 0ULL) {
            size_t step = comp_rem > KLYX_ZIP_IO_CHUNK ? KLYX_ZIP_IO_CHUNK : (size_t)comp_rem;
            if (fread(in_buf, 1, step, in_fp) != step) {
                set_zip_err(err_buf, err_cap, "unexpected EOF in stored entry");
                status = -1;
                break;
            }
            if (fwrite(in_buf, 1, step, out_fp) != step) {
                set_zip_err(err_buf, err_cap, "failed writing extracted bytes");
                status = -1;
                break;
            }
            running_crc = (uint32_t)crc32(running_crc, in_buf, (uInt)step);
            comp_rem -= step;
            uncomp_written += step;
        }
    } else if (entry->method == ZIP_METHOD_DEFLATE) {
        z_stream zs;
        memset(&zs, 0, sizeof(zs));
        if (inflateInit2(&zs, -MAX_WBITS) != Z_OK) {
            set_zip_err(err_buf, err_cap, "zlib inflateInit2 failed");
            status = -1;
        } else {
            bool stream_end = false;
            while (status == 0 && !stream_end) {
                if (zs.avail_in == 0U && comp_rem > 0ULL) {
                    size_t step = comp_rem > KLYX_ZIP_IO_CHUNK ? KLYX_ZIP_IO_CHUNK : (size_t)comp_rem;
                    if (fread(in_buf, 1, step, in_fp) != step) {
                        set_zip_err(err_buf, err_cap, "truncated deflate stream");
                        status = -1;
                        break;
                    }
                    zs.next_in = in_buf;
                    zs.avail_in = (uInt)step;
                    comp_rem -= step;
                }

                zs.next_out = out_buf;
                zs.avail_out = KLYX_ZIP_IO_CHUNK;
                int zrc = inflate(&zs, Z_NO_FLUSH);
                size_t produced = KLYX_ZIP_IO_CHUNK - zs.avail_out;
                if (produced > 0U) {
                    if (uncomp_written + produced > entry->uncomp_size) {
                        set_zip_err(err_buf, err_cap, "decompressed data exceeds declared size");
                        status = -1;
                        break;
                    }
                    if (fwrite(out_buf, 1, produced, out_fp) != produced) {
                        set_zip_err(err_buf, err_cap, "failed writing inflated bytes");
                        status = -1;
                        break;
                    }
                    running_crc = (uint32_t)crc32(running_crc, out_buf, (uInt)produced);
                    uncomp_written += produced;
                }

                if (zrc == Z_STREAM_END) {
                    stream_end = true;
                } else if (zrc != Z_OK) {
                    set_zip_err(err_buf, err_cap, "corrupt deflate payload");
                    status = -1;
                } else if (zs.avail_in == 0U && comp_rem == 0ULL && produced == 0U) {
                    set_zip_err(err_buf, err_cap, "incomplete deflate stream");
                    status = -1;
                }
            }
            inflateEnd(&zs);
        }
    } else {
        set_zip_err(err_buf, err_cap, "unsupported compression method %u", (unsigned)entry->method);
        status = -1;
    }

    free(in_buf);
    free(out_buf);
    fclose(out_fp);

    if (status == 0 && uncomp_written != entry->uncomp_size) {
        set_zip_err(err_buf, err_cap, "uncompressed byte count mismatch");
        status = -1;
    }
    if (status == 0 && running_crc != entry->crc) {
        set_zip_err(err_buf, err_cap, "CRC-32 integrity check failed");
        status = -1;
    }
    if (status != 0) {
        remove(dest_file_path);
        return -1;
    }

    mode_t perms = (entry->unix_mode & 0111U) ? 0755 : 0644;
    (void)chmod(dest_file_path, perms);
    return 0;
}

int klyx_zip_extract(const char *zip_path,
                     const char *dest_dir,
                     klyx_zip_progress_fn progress,
                     void *progress_ctx,
                     char *err_buf,
                     size_t err_cap) {
    if (zip_path == NULL || dest_dir == NULL) {
        set_zip_err(err_buf, err_cap, "missing archive or destination path");
        return -1;
    }
    FILE *fp = fopen(zip_path, "rb");
    if (fp == NULL) {
        set_zip_err(err_buf, err_cap, "cannot open archive");
        return -1;
    }
    if (fseek(fp, 0, SEEK_END) != 0) {
        fclose(fp);
        set_zip_err(err_buf, err_cap, "cannot seek archive");
        return -1;
    }
    long raw_sz = ftell(fp);
    if (raw_sz < 22L) {
        fclose(fp);
        set_zip_err(err_buf, err_cap, "archive is too small to be a valid ZIP");
        return -1;
    }
    uint64_t file_size = (uint64_t)raw_sz;

    uint8_t eocd[22];
    uint64_t eocd_off = 0ULL;
    if (find_eocd(fp, file_size, eocd, &eocd_off) != 0) {
        fclose(fp);
        set_zip_err(err_buf, err_cap, "missing ZIP End of Central Directory");
        return -1;
    }

    uint16_t entry_count = rd16le(eocd + 10U);
    uint32_t cd_size = rd32le(eocd + 12U);
    uint32_t cd_offset = rd32le(eocd + 16U);
    if ((uint64_t)cd_offset + (uint64_t)cd_size > eocd_off) {
        fclose(fp);
        set_zip_err(err_buf, err_cap, "central directory extends past EOCD");
        return -1;
    }

    ZipCentralEntry *entries = (ZipCentralEntry *)calloc(entry_count > 0U ? entry_count : 1U, sizeof(ZipCentralEntry));
    char **lowered_names = (char **)calloc(entry_count > 0U ? entry_count : 1U, sizeof(char *));
    if (entries == NULL || lowered_names == NULL) {
        free(entries);
        free(lowered_names);
        fclose(fp);
        set_zip_err(err_buf, err_cap, "out of memory");
        return -1;
    }

    if (fseek(fp, (long)cd_offset, SEEK_SET) != 0) {
        free(entries);
        free(lowered_names);
        fclose(fp);
        set_zip_err(err_buf, err_cap, "cannot seek to central directory");
        return -1;
    }

    uint64_t total_expanded = 0ULL;
    size_t parsed_count = 0U;

    for (uint16_t idx = 0U; idx < entry_count; ++idx) {
        uint8_t chdr[46];
        if (fread(chdr, 1, sizeof(chdr), fp) != sizeof(chdr) || rd32le(chdr) != ZIP_SIG_CENTRAL) {
            free_central_entries(entries, parsed_count);
            free_string_list(lowered_names, parsed_count);
            fclose(fp);
            set_zip_err(err_buf, err_cap, "corrupt central directory entry");
            return -1;
        }

        uint16_t version_made = rd16le(chdr + 4U);
        uint16_t flags = rd16le(chdr + 8U);
        uint16_t method = rd16le(chdr + 10U);
        uint32_t crc = rd32le(chdr + 16U);
        uint64_t comp_sz = rd32le(chdr + 20U);
        uint64_t uncomp_sz = rd32le(chdr + 24U);
        uint16_t name_len = rd16le(chdr + 28U);
        uint16_t extra_len = rd16le(chdr + 30U);
        uint16_t comment_len = rd16le(chdr + 32U);
        uint32_t ext_attr = rd32le(chdr + 38U);
        uint64_t local_off = rd32le(chdr + 42U);

        if ((flags & 0x0001U) != 0U) {
            free_central_entries(entries, parsed_count);
            free_string_list(lowered_names, parsed_count);
            fclose(fp);
            set_zip_err(err_buf, err_cap, "encrypted ZIP entries are unsupported");
            return -1;
        }

        char *name = (char *)malloc((size_t)name_len + 1U);
        if (name == NULL || fread(name, 1, name_len, fp) != name_len) {
            free(name);
            free_central_entries(entries, parsed_count);
            free_string_list(lowered_names, parsed_count);
            fclose(fp);
            set_zip_err(err_buf, err_cap, "truncated entry filename");
            return -1;
        }
        name[name_len] = '\0';

        if (extra_len > 0U) {
            uint8_t *extra = (uint8_t *)malloc(extra_len);
            if (extra == NULL || fread(extra, 1, extra_len, fp) != extra_len) {
                free(extra);
                free(name);
                free_central_entries(entries, parsed_count);
                free_string_list(lowered_names, parsed_count);
                fclose(fp);
                set_zip_err(err_buf, err_cap, "truncated central extra field");
                return -1;
            }
            parse_zip64_extra(extra, extra_len, &uncomp_sz, &comp_sz, &local_off);
            free(extra);
        }
        if (comment_len > 0U && fseek(fp, (long)comment_len, SEEK_CUR) != 0) {
            free(name);
            free_central_entries(entries, parsed_count);
            free_string_list(lowered_names, parsed_count);
            fclose(fp);
            set_zip_err(err_buf, err_cap, "truncated central comment");
            return -1;
        }

        bool is_dir = false;
        if (!is_safe_zip_path(name, name_len, &is_dir)) {
            free(name);
            free_central_entries(entries, parsed_count);
            free_string_list(lowered_names, parsed_count);
            fclose(fp);
            set_zip_err(err_buf, err_cap, "unsafe archive entry path rejected");
            return -1;
        }

        uint8_t creator_os = (uint8_t)(version_made >> 8);
        uint32_t unix_mode = (creator_os == 3U) ? (ext_attr >> 16) : 0U;
        if ((unix_mode & 0170000U) == 0120000U) {
            free(name);
            free_central_entries(entries, parsed_count);
            free_string_list(lowered_names, parsed_count);
            fclose(fp);
            set_zip_err(err_buf, err_cap, "symbolic link archive entries are forbidden");
            return -1;
        }

        if (uncomp_sz > KLYX_ZIP_MAX_ENTRY_BYTES ||
            total_expanded + uncomp_sz > KLYX_ZIP_MAX_TOTAL_BYTES) {
            free(name);
            free_central_entries(entries, parsed_count);
            free_string_list(lowered_names, parsed_count);
            fclose(fp);
            set_zip_err(err_buf, err_cap, "archive exceeds maximum expanded size");
            return -1;
        }
        total_expanded += uncomp_sz;

        char *lowered = (char *)malloc((size_t)name_len + 1U);
        if (lowered == NULL) {
            free(name);
            free_central_entries(entries, parsed_count);
            free_string_list(lowered_names, parsed_count);
            fclose(fp);
            set_zip_err(err_buf, err_cap, "out of memory");
            return -1;
        }
        size_t norm_len = is_dir ? (name_len - 1U) : name_len;
        for (size_t c = 0U; c < norm_len; ++c) {
            lowered[c] = (char)tolower((unsigned char)name[c]);
        }
        lowered[norm_len] = '\0';

        entries[parsed_count].name = name;
        entries[parsed_count].method = method;
        entries[parsed_count].crc = crc;
        entries[parsed_count].comp_size = comp_sz;
        entries[parsed_count].uncomp_size = uncomp_sz;
        entries[parsed_count].local_offset = local_off;
        entries[parsed_count].unix_mode = unix_mode;
        entries[parsed_count].is_dir = is_dir;
        lowered_names[parsed_count] = lowered;
        parsed_count += 1U;
    }

    /* Reject duplicate or case-colliding paths BEFORE touching disk. */
    if (parsed_count > 1U) {
        qsort(lowered_names, parsed_count, sizeof(char *), compare_cstrings);
        for (size_t i = 1U; i < parsed_count; ++i) {
            if (strcmp(lowered_names[i - 1U], lowered_names[i]) == 0) {
                free_central_entries(entries, parsed_count);
                free_string_list(lowered_names, parsed_count);
                fclose(fp);
                set_zip_err(err_buf, err_cap, "duplicate or case-colliding archive path");
                return -1;
            }
        }
    }
    free_string_list(lowered_names, parsed_count);

    if (ensure_parent_dirs(dest_dir, true) != 0) {
        free_central_entries(entries, parsed_count);
        fclose(fp);
        set_zip_err(err_buf, err_cap, "cannot create destination root");
        return -1;
    }

    for (size_t i = 0U; i < parsed_count; ++i) {
        char out_path[4096];
        int n = snprintf(out_path, sizeof(out_path), "%s/%s", dest_dir, entries[i].name);
        if (n < 0 || (size_t)n >= sizeof(out_path)) {
            free_central_entries(entries, parsed_count);
            fclose(fp);
            set_zip_err(err_buf, err_cap, "destination path too long");
            return -1;
        }
        if (extract_entry_stream(fp, &entries[i], out_path, err_buf, err_cap) != 0) {
            free_central_entries(entries, parsed_count);
            fclose(fp);
            return -1;
        }
        if (progress != NULL && parsed_count > 0U) {
            progress(progress_ctx, (double)(i + 1U) / (double)parsed_count, entries[i].name);
        }
    }

    free_central_entries(entries, parsed_count);
    fclose(fp);
    return 0;
}

/* =========================================================================
 *  ZIP Creator
 * ========================================================================= */

typedef struct {
    char *rel_path;
    char *disk_path;
    uint32_t unix_mode;
} ZipPendingFile;

typedef struct {
    ZipPendingFile *items;
    size_t count;
    size_t cap;
} ZipPendingList;

static int pending_push(ZipPendingList *list, const char *rel, const char *disk, uint32_t mode) {
    if (list->count == list->cap) {
        size_t next_cap = list->cap == 0U ? 64U : list->cap * 2U;
        ZipPendingFile *grown = (ZipPendingFile *)realloc(list->items, next_cap * sizeof(ZipPendingFile));
        if (grown == NULL) {
            return -1;
        }
        list->items = grown;
        list->cap = next_cap;
    }
    size_t rlen = strlen(rel) + 1U;
    size_t dlen = strlen(disk) + 1U;
    char *rcopy = (char *)malloc(rlen);
    char *dcopy = (char *)malloc(dlen);
    if (rcopy == NULL || dcopy == NULL) {
        free(rcopy);
        free(dcopy);
        return -1;
    }
    memcpy(rcopy, rel, rlen);
    memcpy(dcopy, disk, dlen);
    list->items[list->count].rel_path = rcopy;
    list->items[list->count].disk_path = dcopy;
    list->items[list->count].unix_mode = mode;
    list->count += 1U;
    return 0;
}

static void pending_free(ZipPendingList *list) {
    for (size_t i = 0U; i < list->count; ++i) {
        free(list->items[i].rel_path);
        free(list->items[i].disk_path);
    }
    free(list->items);
}

static int compare_pending(const void *lhs, const void *rhs) {
    const ZipPendingFile *a = (const ZipPendingFile *)lhs;
    const ZipPendingFile *b = (const ZipPendingFile *)rhs;
    return strcmp(a->rel_path, b->rel_path);
}

static int walk_dir_for_zip(const char *root_dir,
                            const char *rel_prefix,
                            ZipPendingList *list) {
    char current_dir[4096];
    int n = rel_prefix[0] == '\0'
        ? snprintf(current_dir, sizeof(current_dir), "%s", root_dir)
        : snprintf(current_dir, sizeof(current_dir), "%s/%s", root_dir, rel_prefix);
    if (n < 0 || (size_t)n >= sizeof(current_dir)) {
        return -1;
    }

    DIR *dir = opendir(current_dir);
    if (dir == NULL) {
        return -1;
    }

    struct dirent *ent = NULL;
    while ((ent = readdir(dir)) != NULL) {
        if (strcmp(ent->d_name, ".") == 0 || strcmp(ent->d_name, "..") == 0) {
            continue;
        }
        char rel_child[4096];
        char disk_child[4096];
        int rn = rel_prefix[0] == '\0'
            ? snprintf(rel_child, sizeof(rel_child), "%s", ent->d_name)
            : snprintf(rel_child, sizeof(rel_child), "%s/%s", rel_prefix, ent->d_name);
        int dn = snprintf(disk_child, sizeof(disk_child), "%s/%s", current_dir, ent->d_name);
        if (rn < 0 || (size_t)rn >= sizeof(rel_child) || dn < 0 || (size_t)dn >= sizeof(disk_child)) {
            closedir(dir);
            return -1;
        }

        struct stat st;
        if (lstat(disk_child, &st) != 0) {
            closedir(dir);
            return -1;
        }
        if (S_ISLNK(st.st_mode)) {
            continue;
        }
        if (S_ISDIR(st.st_mode)) {
            if (walk_dir_for_zip(root_dir, rel_child, list) != 0) {
                closedir(dir);
                return -1;
            }
        } else if (S_ISREG(st.st_mode)) {
            if (pending_push(list, rel_child, disk_child, (uint32_t)st.st_mode) != 0) {
                closedir(dir);
                return -1;
            }
        }
    }
    closedir(dir);
    return 0;
}

int klyx_zip_create(const char *src_dir,
                    const char *zip_path,
                    int compression_level,
                    klyx_zip_progress_fn progress,
                    void *progress_ctx,
                    char *err_buf,
                    size_t err_cap) {
    if (src_dir == NULL || zip_path == NULL) {
        set_zip_err(err_buf, err_cap, "missing source directory or output path");
        return -1;
    }
    if (compression_level < 0) compression_level = 0;
    if (compression_level > 9) compression_level = 9;

    ZipPendingList pending = {0};
    if (walk_dir_for_zip(src_dir, "", &pending) != 0) {
        pending_free(&pending);
        set_zip_err(err_buf, err_cap, "failed enumerating source directory");
        return -1;
    }
    if (pending.count > KLYX_ZIP_MAX_ENTRIES) {
        pending_free(&pending);
        set_zip_err(err_buf, err_cap, "too many files for standard ZIP archive");
        return -1;
    }
    if (pending.count > 1U) {
        qsort(pending.items, pending.count, sizeof(ZipPendingFile), compare_pending);
    }

    if (ensure_parent_dirs(zip_path, false) != 0) {
        pending_free(&pending);
        set_zip_err(err_buf, err_cap, "cannot create output directory");
        return -1;
    }

    FILE *out_fp = fopen(zip_path, "wb");
    if (out_fp == NULL) {
        pending_free(&pending);
        set_zip_err(err_buf, err_cap, "cannot create output ZIP");
        return -1;
    }

    ZipCentralEntry *written_entries = (ZipCentralEntry *)calloc(
        pending.count > 0U ? pending.count : 1U,
        sizeof(ZipCentralEntry)
    );
    uint8_t *in_buf = (uint8_t *)malloc(KLYX_ZIP_IO_CHUNK);
    uint8_t *out_buf = (uint8_t *)malloc(KLYX_ZIP_IO_CHUNK);
    if (written_entries == NULL || in_buf == NULL || out_buf == NULL) {
        free(written_entries);
        free(in_buf);
        free(out_buf);
        fclose(out_fp);
        pending_free(&pending);
        set_zip_err(err_buf, err_cap, "out of memory");
        return -1;
    }

    int status = 0;
    for (size_t i = 0U; i < pending.count && status == 0; ++i) {
        const ZipPendingFile *item = &pending.items[i];
        size_t name_len = strlen(item->rel_path);
        uint16_t method = (compression_level == 0) ? ZIP_METHOD_STORED : ZIP_METHOD_DEFLATE;

        long hdr_pos = ftell(out_fp);
        if (hdr_pos < 0L) {
            status = -1;
            break;
        }

        uint8_t lhdr[30];
        memset(lhdr, 0, sizeof(lhdr));
        wr32le(lhdr + 0U, ZIP_SIG_LOCAL);
        wr16le(lhdr + 4U, 20U);
        wr16le(lhdr + 8U, method);
        wr16le(lhdr + 26U, (uint16_t)name_len);

        if (fwrite(lhdr, 1, sizeof(lhdr), out_fp) != sizeof(lhdr) ||
            fwrite(item->rel_path, 1, name_len, out_fp) != name_len) {
            status = -1;
            break;
        }

        FILE *in_fp = fopen(item->disk_path, "rb");
        if (in_fp == NULL) {
            status = -1;
            break;
        }

        uint32_t crc = (uint32_t)crc32(0L, Z_NULL, 0);
        uint32_t uncomp_sz = 0U;
        uint32_t comp_sz = 0U;

        if (method == ZIP_METHOD_STORED) {
            size_t got = 0U;
            while ((got = fread(in_buf, 1, KLYX_ZIP_IO_CHUNK, in_fp)) > 0U) {
                if (fwrite(in_buf, 1, got, out_fp) != got) {
                    status = -1;
                    break;
                }
                crc = (uint32_t)crc32(crc, in_buf, (uInt)got);
                uncomp_sz += (uint32_t)got;
                comp_sz += (uint32_t)got;
            }
        } else {
            z_stream zs;
            memset(&zs, 0, sizeof(zs));
            if (deflateInit2(&zs, compression_level, Z_DEFLATED, -MAX_WBITS, 8, Z_DEFAULT_STRATEGY) != Z_OK) {
                status = -1;
            } else {
                bool eof = false;
                while (status == 0 && !eof) {
                    size_t got = fread(in_buf, 1, KLYX_ZIP_IO_CHUNK, in_fp);
                    if (ferror(in_fp)) {
                        status = -1;
                        break;
                    }
                    eof = (got == 0U);
                    if (got > 0U) {
                        crc = (uint32_t)crc32(crc, in_buf, (uInt)got);
                        uncomp_sz += (uint32_t)got;
                    }
                    zs.next_in = in_buf;
                    zs.avail_in = (uInt)got;
                    do {
                        zs.next_out = out_buf;
                        zs.avail_out = KLYX_ZIP_IO_CHUNK;
                        int zrc = deflate(&zs, eof ? Z_FINISH : Z_NO_FLUSH);
                        if (zrc == Z_STREAM_ERROR) {
                            status = -1;
                            break;
                        }
                        size_t have = KLYX_ZIP_IO_CHUNK - zs.avail_out;
                        if (have > 0U) {
                            if (fwrite(out_buf, 1, have, out_fp) != have) {
                                status = -1;
                                break;
                            }
                            comp_sz += (uint32_t)have;
                        }
                    } while (zs.avail_out == 0U);
                }
                deflateEnd(&zs);
            }
        }
        fclose(in_fp);
        if (status != 0) {
            break;
        }

        long after_data = ftell(out_fp);
        wr32le(lhdr + 14U, crc);
        wr32le(lhdr + 18U, comp_sz);
        wr32le(lhdr + 22U, uncomp_sz);
        if (fseek(out_fp, hdr_pos, SEEK_SET) != 0 ||
            fwrite(lhdr, 1, sizeof(lhdr), out_fp) != sizeof(lhdr) ||
            fseek(out_fp, after_data, SEEK_SET) != 0) {
            status = -1;
            break;
        }

        written_entries[i].method = method;
        written_entries[i].crc = crc;
        written_entries[i].comp_size = comp_sz;
        written_entries[i].uncomp_size = uncomp_sz;
        written_entries[i].local_offset = (uint64_t)hdr_pos;
        written_entries[i].unix_mode = item->unix_mode;

        if (progress != NULL && pending.count > 0U) {
            progress(progress_ctx, (double)(i + 1U) / (double)pending.count, item->rel_path);
        }
    }

    long cd_start = ftell(out_fp);
    if (cd_start < 0L) {
        status = -1;
    }

    for (size_t i = 0U; i < pending.count && status == 0; ++i) {
        const char *name = pending.items[i].rel_path;
        size_t name_len = strlen(name);
        uint32_t unix_attr = ((written_entries[i].unix_mode & 0111U) ? 0100755U : 0100644U) << 16;

        uint8_t chdr[46];
        memset(chdr, 0, sizeof(chdr));
        wr32le(chdr + 0U, ZIP_SIG_CENTRAL);
        wr16le(chdr + 4U, (3U << 8) | 20U); /* UNIX creator */
        wr16le(chdr + 6U, 20U);
        wr16le(chdr + 10U, written_entries[i].method);
        wr32le(chdr + 16U, written_entries[i].crc);
        wr32le(chdr + 20U, (uint32_t)written_entries[i].comp_size);
        wr32le(chdr + 24U, (uint32_t)written_entries[i].uncomp_size);
        wr16le(chdr + 28U, (uint16_t)name_len);
        wr32le(chdr + 38U, unix_attr);
        wr32le(chdr + 42U, (uint32_t)written_entries[i].local_offset);

        if (fwrite(chdr, 1, sizeof(chdr), out_fp) != sizeof(chdr) ||
            fwrite(name, 1, name_len, out_fp) != name_len) {
            status = -1;
        }
    }

    long cd_end = ftell(out_fp);
    if (status == 0 && cd_end >= cd_start) {
        uint8_t eocd[22];
        memset(eocd, 0, sizeof(eocd));
        wr32le(eocd + 0U, ZIP_SIG_EOCD);
        wr16le(eocd + 8U, (uint16_t)pending.count);
        wr16le(eocd + 10U, (uint16_t)pending.count);
        wr32le(eocd + 12U, (uint32_t)(cd_end - cd_start));
        wr32le(eocd + 16U, (uint32_t)cd_start);
        if (fwrite(eocd, 1, sizeof(eocd), out_fp) != sizeof(eocd)) {
            status = -1;
        }
    } else {
        status = -1;
    }

    free(written_entries);
    free(in_buf);
    free(out_buf);
    fclose(out_fp);
    pending_free(&pending);

    if (status != 0) {
        remove(zip_path);
        set_zip_err(err_buf, err_cap, "failed writing ZIP archive");
        return -1;
    }
    return 0;
}
