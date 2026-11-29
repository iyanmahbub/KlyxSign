#include "internal.h"
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>
#include <unistd.h>
#include <zlib.h>

#define CHUNK 262144
/* KlyxSign accepts untrusted IPA files. Keep expansion and metadata bounded. */
#define KLYX_MAX_ARCHIVE_BYTES (2ULL * 1024 * 1024 * 1024)
#define KLYX_MAX_CENTRAL_DIRECTORY_BYTES (64ULL * 1024 * 1024)
#define KLYX_MAX_ZIP_ENTRIES 100000ULL
#define KLYX_MAX_ENTRY_BYTES (512ULL * 1024 * 1024)
#define KLYX_MAX_TOTAL_BYTES (1024ULL * 1024 * 1024)

static uint16_t r16(const uint8_t *p) { return (uint16_t)(p[0] | (p[1] << 8)); }
static uint32_t r32(const uint8_t *p) { return (uint32_t)p[0] | ((uint32_t)p[1] << 8) | ((uint32_t)p[2] << 16) | ((uint32_t)p[3] << 24); }
static uint64_t r64(const uint8_t *p) { return (uint64_t)r32(p) | ((uint64_t)r32(p + 4) << 32); }

static int safe_name(const char *n) {
    if (!*n || n[0] == '/' || n[0] == '\\' || strchr(n, '\\')) return 0;
    const char *p = n;
    while (*p) {
        const char *s = strchr(p, '/');
        size_t len = s ? (size_t)(s - p) : strlen(p);
        /* Permit one final empty component for directory names ending in '/'. */
        if (!len && s) return 0;
        if ((len == 1 && p[0] == '.') || (len == 2 && p[0] == '.' && p[1] == '.')) return 0;
        if (!s) break;
        p = s + 1;
    }
    return 1;
}

static uint64_t klyx_path_hash(const char *name, size_t length)
{
    uint64_t hash = 1469598103934665603ULL;
    for (size_t i = 0; i < length; i++) {
        unsigned char ch = (unsigned char)name[i];
        if (ch >= 'A' && ch <= 'Z') ch = (unsigned char)(ch + ('a' - 'A'));
        hash = (hash ^ ch) * 1099511628211ULL;
    }
    return hash;
}

static int klyx_remember_zip_path(char **slots, size_t capacity, const char *name, int is_dir)
{
    size_t length = strlen(name);
    if (is_dir && length && name[length - 1] == '/') length--;
    if (!length || !capacity) return -1;
    uint64_t hash = klyx_path_hash(name, length);
    size_t slot = (size_t)hash & (capacity - 1);
    for (size_t probe = 0; probe < capacity; probe++, slot = (slot + 1) & (capacity - 1)) {
        if (!slots[slot]) {
            char *copy = malloc(length + 1);
            if (!copy) return -1;
            for (size_t i = 0; i < length; i++) {
                unsigned char ch = (unsigned char)name[i];
                copy[i] = (char)(ch >= 'A' && ch <= 'Z' ? ch + ('a' - 'A') : ch);
            }
            copy[length] = 0;
            slots[slot] = copy;
            return 1;
        }
        size_t existing_length = strlen(slots[slot]);
        if (existing_length == length && klyx_path_hash(slots[slot], existing_length) == hash) {
            int equal_folded = 1;
            for (size_t i = 0; i < length; i++) {
                unsigned char ch = (unsigned char)name[i];
                if (ch >= 'A' && ch <= 'Z') ch = (unsigned char)(ch + ('a' - 'A'));
                if ((unsigned char)slots[slot][i] != ch) { equal_folded = 0; break; }
            }
            if (equal_folded) return 0;
        }
    }
    return -1;
}

static int parent_dirs(const char *path) {
    char tmp[4096];
    snprintf(tmp, sizeof tmp, "%s", path);
    char *s = strrchr(tmp, '/');
    if (!s) return 0;
    *s = 0;
    return mkdirs(tmp);
}

int sayo_unzip(const char *zip_path, const char *dest_dir, sayo_progress_fn progress, void *ctx) {
    FILE *f = fopen(zip_path, "rb");
    if (!f) { sayo_set_error("cannot open %s", zip_path); return -1; }
    if (fseeko(f, 0, SEEK_END)) { fclose(f); sayo_set_error("cannot seek archive"); return -1; }
    off_t fsize = ftello(f);
    if (fsize < 22 || (uint64_t)fsize > KLYX_MAX_ARCHIVE_BYTES) {
        fclose(f); sayo_set_error("archive size is invalid or exceeds the 2 GiB limit"); return -1;
    }
    size_t tail = fsize < 65557 + 20 ? (size_t)fsize : 65557 + 20;
    uint8_t *t = malloc(tail);
    if (!t) { fclose(f); sayo_set_error("out of memory reading zip tail"); return -1; }
    fseeko(f, fsize - (off_t)tail, SEEK_SET);
    if (fread(t, 1, tail, f) != tail) { free(t); fclose(f); sayo_set_error("read error"); return -1; }
    long eocd = -1;
    for (long i = (long)tail - 22; i >= 0; i--) {
        if (r32(t + i) == 0x06054b50) { eocd = i; break; }
    }
    if (eocd < 0) { free(t); fclose(f); sayo_set_error("not a zip file"); return -1; }
    if ((size_t)eocd + 22 > tail
        || r16(t + eocd + 20) != tail - ((size_t)eocd + 22)
        || r16(t + eocd + 4) != 0 || r16(t + eocd + 6) != 0
        || r16(t + eocd + 8) != r16(t + eocd + 10)) {
        free(t); fclose(f); sayo_set_error("multi-disk or malformed zip archive"); return -1;
    }
    uint64_t entries = r16(t + eocd + 10);
    uint64_t cd_size = r32(t + eocd + 12);
    uint64_t cd_off = r32(t + eocd + 16);
    if (eocd >= 20 && r32(t + eocd - 20) == 0x07064b50) {
        uint64_t z64 = r64(t + eocd - 20 + 8);
        uint8_t z[56];
        fseeko(f, (off_t)z64, SEEK_SET);
        if (fread(z, 1, 56, f) == 56 && r32(z) == 0x06064b50) {
            entries = r64(z + 32);
            cd_size = r64(z + 40);
            cd_off = r64(z + 48);
        }
    }
    free(t);
    if (entries > KLYX_MAX_ZIP_ENTRIES || cd_size > KLYX_MAX_CENTRAL_DIRECTORY_BYTES
        || cd_size > SIZE_MAX - 1 || cd_off > (uint64_t)fsize
        || cd_size > (uint64_t)fsize - cd_off) {
        fclose(f); sayo_set_error("zip directory exceeds safety limits or is corrupt"); return -1;
    }
    uint8_t *cd = malloc((size_t)cd_size + 1);
    if (!cd) { fclose(f); sayo_set_error("out of memory reading zip directory"); return -1; }
    fseeko(f, (off_t)cd_off, SEEK_SET);
    if (fread(cd, 1, cd_size, f) != cd_size) { free(cd); fclose(f); sayo_set_error("read error"); return -1; }
    if (mkdirs(dest_dir)) { free(cd); fclose(f); return -1; }
    uint8_t *in = malloc(CHUNK), *out = malloc(CHUNK);
    if (!in || !out) {
        free(in); free(out); free(cd); fclose(f);
        sayo_set_error("out of memory preparing archive extraction"); return -1;
    }
    size_t pos = 0;
    uint64_t total_declared = 0;
    uint64_t total_written = 0;
    int rc = 0;
    size_t path_capacity = 2;
    while (path_capacity < entries * 2) path_capacity <<= 1;
    char **seen_paths = calloc(path_capacity, sizeof *seen_paths);
    if (!seen_paths) {
        free(in); free(out); free(cd); fclose(f);
        sayo_set_error("out of memory tracking archive paths"); return -1;
    }
    for (uint64_t e = 0; e < entries && rc == 0; e++) {
        if (pos + 46 > cd_size || r32(cd + pos) != 0x02014b50) { rc = -1; sayo_set_error("corrupt zip entry"); break; }
        uint8_t *h = cd + pos;
        uint16_t method = r16(h + 10);
        uint64_t csize = r32(h + 20), usize = r32(h + 24);
        uint16_t nlen = r16(h + 28), xlen = r16(h + 30), clen = r16(h + 32);
        uint32_t ext = r32(h + 38);
        uint64_t loff = r32(h + 42);
        if (pos + 46 + nlen + xlen + clen > cd_size) { rc = -1; sayo_set_error("corrupt zip entry"); break; }
        char name[4096];
        if (!nlen || nlen >= sizeof name || memchr(h + 46, 0, nlen)) {
            rc = -1; sayo_set_error("invalid or overlong zip path"); break;
        }
        size_t nl = nlen;
        memcpy(name, h + 46, nl);
        name[nl] = 0;
        uint8_t *x = h + 46 + nlen, *xe = x + xlen;
        while (x + 4 <= xe) {
            uint16_t id = r16(x), sz = r16(x + 2);
            if ((size_t)(xe - (x + 4)) < sz) { rc = -1; sayo_set_error("corrupt zip extra field"); break; }
            if (id == 1) {
                uint8_t *q = x + 4;
                uint8_t *extra_end = q + sz;
                if (usize == 0xffffffff) {
                    if ((size_t)(extra_end - q) < 8) { rc = -1; break; }
                    usize = r64(q); q += 8;
                }
                if (csize == 0xffffffff) {
                    if ((size_t)(extra_end - q) < 8) { rc = -1; break; }
                    csize = r64(q); q += 8;
                }
                if (loff == 0xffffffff) {
                    if ((size_t)(extra_end - q) < 8) { rc = -1; break; }
                    loff = r64(q);
                }
            }
            x += 4 + sz;
        }
        if (rc) break;
        pos += 46 + nlen + xlen + clen;
        if (progress && (e % 32 == 0)) progress(ctx, (double)e / (double)entries, "unzip");
        uint32_t mode = ext >> 16;
        uint32_t file_type = mode & 0170000;
        if (!safe_name(name)) { rc = -1; sayo_set_error("unsafe zip path"); break; }
        int path_status = klyx_remember_zip_path(seen_paths, path_capacity, name,
            file_type == 0040000 || (nl && name[nl - 1] == '/'));
        if (path_status <= 0) {
            rc = -1;
            sayo_set_error(path_status == 0 ? "duplicate or case-colliding zip path" : "could not track zip paths");
            break;
        }
        if (file_type == 0120000) { rc = -1; sayo_set_error("zip symlink entries are not allowed"); break; }
        if (file_type && file_type != 0100000 && file_type != 0040000) {
            rc = -1; sayo_set_error("special filesystem entries are not allowed"); break;
        }
        if (usize > KLYX_MAX_ENTRY_BYTES || usize > KLYX_MAX_TOTAL_BYTES - total_declared) {
            rc = -1; sayo_set_error("archive expanded size exceeds safety limits"); break;
        }
        total_declared += usize;
        if (!strncmp(name, "__MACOSX/", 9)) continue;
        char full[4096];
        if (path_join(full, sizeof full, dest_dir, name)) { rc = -1; break; }
        if (nl && name[nl - 1] == '/') {
            if (usize || csize || mkdirs(full)) { rc = -1; sayo_set_error("invalid zip directory entry"); }
            continue;
        }
        if (method == 0 && csize != usize) { rc = -1; sayo_set_error("stored zip entry has inconsistent sizes"); break; }
        uint64_t entry_written = 0;
        uLong entry_crc = crc32(0L, Z_NULL, 0);
        uint8_t lh[30];
        if (loff > (uint64_t)fsize || (uint64_t)fsize - loff < 30
            || fseeko(f, (off_t)loff, SEEK_SET)
            || fread(lh, 1, 30, f) != 30 || r32(lh) != 0x04034b50) {
            rc = -1; sayo_set_error("bad local header for %s", name); break;
        }
        uint16_t local_name_len = r16(lh + 26), local_extra_len = r16(lh + 28);
        uint64_t data_off = loff + 30 + (uint64_t)local_name_len + local_extra_len;
        char local_name[4096];
        if (local_name_len != nlen || data_off > (uint64_t)fsize
            || csize > (uint64_t)fsize - data_off || data_off + csize > cd_off
            || r16(lh + 6) != r16(h + 8) || r16(lh + 8) != method || (r16(h + 8) & 0x41)
            || fread(local_name, 1, local_name_len, f) != local_name_len
            || memcmp(local_name, h + 46, nlen) || fseeko(f, (off_t)data_off, SEEK_SET)) {
            rc = -1; sayo_set_error("local and central zip headers disagree for %s", name); break;
        }
        fseeko(f, (off_t)loff, SEEK_SET);
        if (fread(lh, 1, 30, f) != 30 || r32(lh) != 0x04034b50) { rc = -1; sayo_set_error("bad local header for %s", name); break; }
        fseeko(f, (off_t)(loff + 30 + r16(lh + 26) + r16(lh + 28)), SEEK_SET);
        if (parent_dirs(full)) { rc = -1; break; }
        unlink(full);
        FILE *o = fopen(full, "wb");
        if (!o) { rc = -1; sayo_set_error("cannot create %s", full); break; }
        uint64_t left = csize;
        if (method == 0) {
            while (left) {
                size_t n = left < CHUNK ? (size_t)left : CHUNK;
                if (fread(in, 1, n, f) != n) { rc = -1; sayo_set_error("truncated zip"); break; }
                if ((uint64_t)n > usize - entry_written || (uint64_t)n > KLYX_MAX_TOTAL_BYTES - total_written) {
                    rc = -1; sayo_set_error("zip entry expands beyond declared or allowed size"); break;
                }
                if (fwrite(in, 1, n, o) != n) { rc = -1; sayo_set_error("write failed (disk full?)"); break; }
                entry_crc = crc32(entry_crc, in, (uInt)n);
                entry_written += n;
                total_written += n;
                left -= n;
            }
        } else if (method == 8) {
            z_stream zs;
            memset(&zs, 0, sizeof zs);
            if (inflateInit2(&zs, -MAX_WBITS) != Z_OK) {
                rc = -1; sayo_set_error("cannot initialize zip decompressor"); break;
            }
            int zr = Z_OK;
            while (zr != Z_STREAM_END && rc == 0) {
                if (zs.avail_in == 0) {
                    if (!left) { rc = -1; sayo_set_error("truncated deflate stream in %s", name); break; }
                    size_t n = left < CHUNK ? (size_t)left : CHUNK;
                    if (fread(in, 1, n, f) != n) { rc = -1; sayo_set_error("truncated zip"); break; }
                    left -= n;
                    zs.next_in = in;
                    zs.avail_in = (uInt)n;
                }
                zs.next_out = out;
                zs.avail_out = CHUNK;
                zr = inflate(&zs, Z_NO_FLUSH);
                if (zr != Z_OK && zr != Z_STREAM_END && zr != Z_BUF_ERROR) { rc = -1; sayo_set_error("inflate error in %s", name); break; }
                uInt avail_before = zs.avail_in;
                zr = inflate(&zs, Z_NO_FLUSH);
                if (zr != Z_OK && zr != Z_STREAM_END && zr != Z_BUF_ERROR) { rc = -1; sayo_set_error("inflate error in %s", name); break; }
                size_t got = CHUNK - zs.avail_out;
                if (zr == Z_BUF_ERROR && got == 0 && zs.avail_in == avail_before) {
                    rc = -1; sayo_set_error("deflate stream made no progress in %s", name); break;
                }
                if ((uint64_t)got > usize - entry_written || (uint64_t)got > KLYX_MAX_TOTAL_BYTES - total_written) {
                    rc = -1; sayo_set_error("zip entry expands beyond declared or allowed size"); break;
                }
                if (got && fwrite(out, 1, got, o) != got) { rc = -1; sayo_set_error("write failed (disk full?)"); break; }
                entry_crc = crc32(entry_crc, out, (uInt)got);
                entry_written += got;
                total_written += got;
            }
            if (zr == Z_STREAM_END && (left || zs.avail_in)) { rc = -1; sayo_set_error("trailing compressed data in zip entry"); }
            inflateEnd(&zs);
        } else {
            rc = -1;
            sayo_set_error("unsupported zip method %d", method);
        }
        if (o && fclose(o) && rc == 0) { rc = -1; sayo_set_error("could not close extracted file"); }
        if (rc == 0 && (entry_written != usize || (uint32_t)entry_crc != r32(h + 16))) {
            rc = -1; sayo_set_error("zip size or CRC validation failed for %s", name);
        }
        if (rc == 0 && mode) chmod(full, (mode & 0777) | 0600);
    }
    for (size_t i = 0; i < path_capacity; i++) free(seen_paths[i]);
    free(seen_paths);
    free(in);
    free(out);
    free(cd);
    fclose(f);
    if (progress && rc == 0) progress(ctx, 1.0, "unzip");
    return rc;
}

static void w16(sayo_buf *b, uint16_t v) { uint8_t t[2] = { v, v >> 8 }; sayo_buf_append(b, t, 2); }
static void w32(sayo_buf *b, uint32_t v) { uint8_t t[4] = { v, v >> 8, v >> 16, v >> 24 }; sayo_buf_append(b, t, 4); }
static void w64(sayo_buf *b, uint64_t v) { w32(b, (uint32_t)v); w32(b, (uint32_t)(v >> 32)); }

static void fw16(uint8_t *p, uint16_t v) { p[0] = v; p[1] = v >> 8; }
static void fw32(uint8_t *p, uint32_t v) { p[0] = v; p[1] = v >> 8; p[2] = v >> 16; p[3] = v >> 24; }

int sayo_zip_dir(const char *src_dir, const char *zip_path, int level, sayo_progress_fn progress, void *ctx) {
    strlist files = { 0 };
    if (list_tree(src_dir, "", &files, true)) return -1;
    sl_sort(&files);
    FILE *o = fopen(zip_path, "wb");
    if (!o) { sl_free(&files); sayo_set_error("cannot create %s", zip_path); return -1; }
    sayo_buf cd;
    sayo_buf_init(&cd);
    uint8_t *in = malloc(CHUNK), *out = malloc(CHUNK);
    int rc = 0;
    uint64_t count = 0;
    for (size_t i = 0; i < files.count && rc == 0; i++) {
        const char *name = files.items[i];
        char full[4096];
        path_join(full, sizeof full, src_dir, name);
        struct stat st;
        if (lstat(full, &st)) continue;
        bool dir = S_ISDIR(st.st_mode);
        bool link = S_ISLNK(st.st_mode);
        if (progress && (i % 32 == 0)) progress(ctx, (double)i / (double)files.count, "zip");
        uint64_t loff = (uint64_t)ftello(o);
        size_t nlen = strlen(name);
        int method = (dir || link || level == 0) ? 0 : 8;
        uint8_t lh[30] = { 0 };
        fw32(lh, 0x04034b50);
        fw16(lh + 4, 45);
        fw16(lh + 6, 0x0800);
        fw16(lh + 8, (uint16_t)method);
        fw16(lh + 10, 0);
        fw16(lh + 12, 0x21);
        fw16(lh + 26, (uint16_t)nlen);
        fw16(lh + 28, 20);
        fwrite(lh, 1, 30, o);
        fwrite(name, 1, nlen, o);
        uint8_t z64x[20] = { 0 };
        fw16(z64x, 1);
        fw16(z64x + 2, 16);
        fwrite(z64x, 1, 20, o);
        uint32_t crc = (uint32_t)crc32(0, Z_NULL, 0);
        uint64_t usize = 0, csize = 0;
        if (link) {
            char target[4096];
            ssize_t n = readlink(full, target, sizeof target);
            if (n < 0) { rc = -1; break; }
            crc = (uint32_t)crc32(crc, (const Bytef *)target, (uInt)n);
            fwrite(target, 1, (size_t)n, o);
            usize = csize = (uint64_t)n;
        } else if (!dir) {
            FILE *f = fopen(full, "rb");
            if (!f) { rc = -1; sayo_set_error("cannot read %s", full); break; }
            z_stream zs;
            memset(&zs, 0, sizeof zs);
            if (method == 8) deflateInit2(&zs, level < 0 ? Z_DEFAULT_COMPRESSION : level, Z_DEFLATED, -MAX_WBITS, 8, Z_DEFAULT_STRATEGY);
            size_t n;
            int eof = 0;
            while (!eof && rc == 0) {
                n = fread(in, 1, CHUNK, f);
                if (n < CHUNK) eof = 1;
                crc = (uint32_t)crc32(crc, in, (uInt)n);
                usize += n;
                if (method == 0) {
                    if (n && fwrite(in, 1, n, o) != n) { rc = -1; sayo_set_error("write failed"); }
                    csize += n;
                    continue;
                }
                zs.next_in = in;
                zs.avail_in = (uInt)n;
                do {
                    zs.next_out = out;
                    zs.avail_out = CHUNK;
                    deflate(&zs, eof ? Z_FINISH : Z_NO_FLUSH);
                    size_t got = CHUNK - zs.avail_out;
                    if (got && fwrite(out, 1, got, o) != got) { rc = -1; sayo_set_error("write failed"); break; }
                    csize += got;
                } while (zs.avail_out == 0);
            }
            if (method == 8) deflateEnd(&zs);
            fclose(f);
        }
        off_t endpos = ftello(o);
        uint8_t fix[12];
        fw32(fix, crc);
        fw32(fix + 4, 0xffffffff);
        fw32(fix + 8, 0xffffffff);
        fseeko(o, (off_t)loff + 14, SEEK_SET);
        fwrite(fix, 1, 12, o);
        uint8_t sizes[16];
        for (int k = 0; k < 8; k++) { sizes[k] = (uint8_t)(usize >> (8 * k)); sizes[8 + k] = (uint8_t)(csize >> (8 * k)); }
        fseeko(o, (off_t)(loff + 30 + nlen + 4), SEEK_SET);
        fwrite(sizes, 1, 16, o);
        fseeko(o, endpos, SEEK_SET);

        uint32_t mode = (uint32_t)st.st_mode;
        if (!dir && !link) mode = (mode & 0111) ? 0100755 : 0100644;
        if (dir) mode = 040755;
        w32(&cd, 0x02014b50);
        w16(&cd, 0x032d);
        w16(&cd, 45);
        w16(&cd, 0x0800);
        w16(&cd, (uint16_t)method);
        w16(&cd, 0);
        w16(&cd, 0x21);
        w32(&cd, crc);
        w32(&cd, 0xffffffff);
        w32(&cd, 0xffffffff);
        w16(&cd, (uint16_t)nlen);
        w16(&cd, 28);
        w16(&cd, 0);
        w16(&cd, 0);
        w16(&cd, 0);
        w32(&cd, (mode << 16) | (dir ? 0x10 : 0));
        w32(&cd, 0xffffffff);
        sayo_buf_append(&cd, name, nlen);
        w16(&cd, 1);
        w16(&cd, 24);
        w64(&cd, usize);
        w64(&cd, csize);
        w64(&cd, loff);
        count++;
    }
    uint64_t cd_off = (uint64_t)ftello(o);
    fwrite(cd.data, 1, cd.len, o);
    uint64_t z64_off = (uint64_t)ftello(o);
    sayo_buf e;
    sayo_buf_init(&e);
    w32(&e, 0x06064b50);
    w64(&e, 44);
    w16(&e, 0x032d);
    w16(&e, 45);
    w32(&e, 0);
    w32(&e, 0);
    w64(&e, count);
    w64(&e, count);
    w64(&e, cd.len);
    w64(&e, cd_off);
    w32(&e, 0x07064b50);
    w32(&e, 0);
    w64(&e, z64_off);
    w32(&e, 1);
    w32(&e, 0x06054b50);
    w16(&e, 0);
    w16(&e, 0);
    w16(&e, count > 0xffff ? 0xffff : (uint16_t)count);
    w16(&e, count > 0xffff ? 0xffff : (uint16_t)count);
    w32(&e, cd.len > 0xffffffffu ? 0xffffffffu : (uint32_t)cd.len);
    w32(&e, cd_off > 0xffffffffu ? 0xffffffffu : (uint32_t)cd_off);
    w16(&e, 0);
    fwrite(e.data, 1, e.len, o);
    sayo_buf_free(&e);
    sayo_buf_free(&cd);
    free(in);
    free(out);
    if (fclose(o)) rc = -1;
    sl_free(&files);
    if (progress && rc == 0) progress(ctx, 1.0, "zip");
    return rc;
}
