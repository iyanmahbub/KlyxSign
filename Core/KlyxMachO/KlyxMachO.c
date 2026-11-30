/*
 * KlyxMachO.c
 * Core/KlyxMachO
 *
 * Clean-room C11 Mach-O 64-bit & FAT parser, load-command mutator, and
 * __LINKEDIT CS_SuperBlob embedder.
 */

#include "KlyxMachO.h"

#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#define MACHO_HEADER_64_SIZE    32U
#define LOAD_COMMAND_MIN_SIZE   8U
#define SEGMENT_CMD_64_SIZE     72U
#define SECTION_64_SIZE         80U
#define DYLIB_CMD_BASE_SIZE     24U
#define LINKEDIT_DATA_CMD_SIZE  16U
#define ENCRYPTION_CMD_64_SIZE  24U
#define ENTRY_POINT_CMD_SIZE    24U
#define ARM64_PAGE_SIZE         0x4000ULL

static uint32_t rd_u32_le(const uint8_t *p) {
    return ((uint32_t)p[0])
         | ((uint32_t)p[1] << 8)
         | ((uint32_t)p[2] << 16)
         | ((uint32_t)p[3] << 24);
}

static uint64_t rd_u64_le(const uint8_t *p) {
    return ((uint64_t)rd_u32_le(p)) | (((uint64_t)rd_u32_le(p + 4)) << 32);
}

static uint32_t rd_u32_be(const uint8_t *p) {
    return ((uint32_t)p[0] << 24)
         | ((uint32_t)p[1] << 16)
         | ((uint32_t)p[2] << 8)
         | ((uint32_t)p[3]);
}

static uint64_t rd_u64_be(const uint8_t *p) {
    return (((uint64_t)rd_u32_be(p)) << 32) | ((uint64_t)rd_u32_be(p + 4));
}

static void wr_u32_le(uint8_t *p, uint32_t v) {
    p[0] = (uint8_t)(v & 0xFFU);
    p[1] = (uint8_t)((v >> 8) & 0xFFU);
    p[2] = (uint8_t)((v >> 16) & 0xFFU);
    p[3] = (uint8_t)((v >> 24) & 0xFFU);
}

static void wr_u64_le(uint8_t *p, uint64_t v) {
    wr_u32_le(p, (uint32_t)(v & 0xFFFFFFFFULL));
    wr_u32_le(p + 4, (uint32_t)((v >> 32) & 0xFFFFFFFFULL));
}

static void wr_u32_be(uint8_t *p, uint32_t v) {
    p[0] = (uint8_t)((v >> 24) & 0xFFU);
    p[1] = (uint8_t)((v >> 16) & 0xFFU);
    p[2] = (uint8_t)((v >> 8) & 0xFFU);
    p[3] = (uint8_t)(v & 0xFFU);
}

static uint64_t align_up_u64(uint64_t val, uint64_t align) {
    if (align <= 1ULL) {
        return val;
    }
    uint64_t rem = val % align;
    return rem == 0ULL ? val : (val + (align - rem));
}

static size_t align_up_sz(size_t val, size_t align) {
    return (size_t)align_up_u64((uint64_t)val, (uint64_t)align);
}

const char *klyx_macho_status_string(KlyxMachOStatus status) {
    switch (status) {
    case KLYX_MACHO_OK:                     return "ok";
    case KLYX_MACHO_ERR_INVALID_ARG:        return "invalid argument";
    case KLYX_MACHO_ERR_TRUNCATED:          return "truncated Mach-O image";
    case KLYX_MACHO_ERR_UNSUPPORTED_FORMAT: return "unsupported binary format (expected 64-bit Mach-O or FAT)";
    case KLYX_MACHO_ERR_NO_ARM64_SLICE:     return "no arm64 architecture slice found";
    case KLYX_MACHO_ERR_MALFORMED_COMMANDS: return "malformed Mach-O load commands";
    case KLYX_MACHO_ERR_NO_HEADER_PADDING:  return "insufficient Mach-O header padding before first section";
    case KLYX_MACHO_ERR_NO_LINKEDIT:        return "missing __LINKEDIT segment";
    case KLYX_MACHO_ERR_IO:                 return "file I/O error";
    case KLYX_MACHO_ERR_OOM:                return "out of memory";
    }
    return "unknown Mach-O error";
}

void klyx_macho_free(void *ptr) {
    free(ptr);
}

static KlyxMachOStatus locate_fat_slice(const uint8_t *data,
                                        size_t len,
                                        uint32_t index,
                                        size_t *out_off,
                                        size_t *out_size,
                                        int32_t *out_cputype,
                                        int32_t *out_cpusubtype) {
    if (len < 8U) {
        return KLYX_MACHO_ERR_TRUNCATED;
    }
    uint32_t magic_be = rd_u32_be(data);
    uint32_t nfat = rd_u32_be(data + 4);
    if (nfat == 0U || nfat > 32U) {
        return KLYX_MACHO_ERR_UNSUPPORTED_FORMAT;
    }
    if (index >= nfat) {
        return KLYX_MACHO_ERR_INVALID_ARG;
    }

    if (magic_be == KLYX_FAT_MAGIC) {
        size_t table_end = 8U + (size_t)nfat * 20U;
        if (len < table_end) {
            return KLYX_MACHO_ERR_TRUNCATED;
        }
        const uint8_t *entry = data + 8U + (size_t)index * 20U;
        int32_t cputype = (int32_t)rd_u32_be(entry);
        int32_t cpusubtype = (int32_t)rd_u32_be(entry + 4);
        uint32_t off = rd_u32_be(entry + 8);
        uint32_t sz = rd_u32_be(entry + 12);
        if ((uint64_t)off + (uint64_t)sz > (uint64_t)len || sz < MACHO_HEADER_64_SIZE) {
            return KLYX_MACHO_ERR_TRUNCATED;
        }
        *out_off = (size_t)off;
        *out_size = (size_t)sz;
        if (out_cputype) *out_cputype = cputype;
        if (out_cpusubtype) *out_cpusubtype = cpusubtype;
        return KLYX_MACHO_OK;
    }

    if (magic_be == KLYX_FAT_MAGIC_64) {
        size_t table_end = 8U + (size_t)nfat * 32U;
        if (len < table_end) {
            return KLYX_MACHO_ERR_TRUNCATED;
        }
        const uint8_t *entry = data + 8U + (size_t)index * 32U;
        int32_t cputype = (int32_t)rd_u32_be(entry);
        int32_t cpusubtype = (int32_t)rd_u32_be(entry + 4);
        uint64_t off = rd_u64_be(entry + 8);
        uint64_t sz = rd_u64_be(entry + 16);
        if (off > (uint64_t)len || sz > (uint64_t)len - off || sz < MACHO_HEADER_64_SIZE) {
            return KLYX_MACHO_ERR_TRUNCATED;
        }
        *out_off = (size_t)off;
        *out_size = (size_t)sz;
        if (out_cputype) *out_cputype = cputype;
        if (out_cpusubtype) *out_cpusubtype = cpusubtype;
        return KLYX_MACHO_OK;
    }

    return KLYX_MACHO_ERR_UNSUPPORTED_FORMAT;
}

KlyxMachOStatus klyx_macho_slice_count(const uint8_t *data,
                                       size_t len,
                                       uint32_t *out_count) {
    if (data == NULL || out_count == NULL) {
        return KLYX_MACHO_ERR_INVALID_ARG;
    }
    if (len < 8U) {
        return KLYX_MACHO_ERR_TRUNCATED;
    }
    if (rd_u32_le(data) == KLYX_MH_MAGIC_64) {
        if (len < MACHO_HEADER_64_SIZE) {
            return KLYX_MACHO_ERR_TRUNCATED;
        }
        *out_count = 1U;
        return KLYX_MACHO_OK;
    }
    uint32_t magic_be = rd_u32_be(data);
    if (magic_be == KLYX_FAT_MAGIC || magic_be == KLYX_FAT_MAGIC_64) {
        uint32_t nfat = rd_u32_be(data + 4);
        if (nfat == 0U || nfat > 32U) {
            return KLYX_MACHO_ERR_UNSUPPORTED_FORMAT;
        }
        *out_count = nfat;
        return KLYX_MACHO_OK;
    }
    return KLYX_MACHO_ERR_UNSUPPORTED_FORMAT;
}

static KlyxMachOStatus parse_thin_slice(const uint8_t *slice,
                                        size_t slice_len,
                                        size_t slice_offset_in_file,
                                        KlyxMachOSliceInfo *out_info,
                                        size_t *out_linkedit_cmd_off,
                                        size_t *out_codesig_cmd_off) {
    if (slice_len < MACHO_HEADER_64_SIZE) {
        return KLYX_MACHO_ERR_TRUNCATED;
    }
    if (rd_u32_le(slice) != KLYX_MH_MAGIC_64) {
        return KLYX_MACHO_ERR_UNSUPPORTED_FORMAT;
    }

    KlyxMachOSliceInfo info;
    memset(&info, 0, sizeof(info));
    info.slice_offset = slice_offset_in_file;
    info.slice_size = slice_len;
    info.cputype = (int32_t)rd_u32_le(slice + 4);
    info.cpusubtype = (int32_t)rd_u32_le(slice + 8);
    info.filetype = rd_u32_le(slice + 12);
    info.ncmds = rd_u32_le(slice + 16);
    info.sizeofcmds = rd_u32_le(slice + 20);
    info.flags = rd_u32_le(slice + 24);

    size_t cmds_end = MACHO_HEADER_64_SIZE + (size_t)info.sizeofcmds;
    if (cmds_end > slice_len) {
        return KLYX_MACHO_ERR_MALFORMED_COMMANDS;
    }

    uint64_t min_sect_off = (uint64_t)slice_len;
    size_t pos = MACHO_HEADER_64_SIZE;
    if (out_linkedit_cmd_off) *out_linkedit_cmd_off = 0;
    if (out_codesig_cmd_off) *out_codesig_cmd_off = 0;

    for (uint32_t i = 0; i < info.ncmds; ++i) {
        if (pos + LOAD_COMMAND_MIN_SIZE > cmds_end) {
            return KLYX_MACHO_ERR_MALFORMED_COMMANDS;
        }
        uint32_t cmd = rd_u32_le(slice + pos);
        uint32_t cmdsize = rd_u32_le(slice + pos + 4);
        if (cmdsize < LOAD_COMMAND_MIN_SIZE || (cmdsize % 4U) != 0U || pos + cmdsize > cmds_end) {
            return KLYX_MACHO_ERR_MALFORMED_COMMANDS;
        }

        if (cmd == KLYX_LC_SEGMENT_64) {
            if (cmdsize < SEGMENT_CMD_64_SIZE) {
                return KLYX_MACHO_ERR_MALFORMED_COMMANDS;
            }
            char segname[17];
            memcpy(segname, slice + pos + 8, 16);
            segname[16] = '\0';
            uint64_t vmaddr = rd_u64_le(slice + pos + 24);
            uint64_t vmsize = rd_u64_le(slice + pos + 32);
            uint64_t fileoff = rd_u64_le(slice + pos + 40);
            uint64_t filesize = rd_u64_le(slice + pos + 48);
            uint32_t nsects = rd_u32_le(slice + pos + 64);

            if ((uint64_t)SEGMENT_CMD_64_SIZE + (uint64_t)nsects * SECTION_64_SIZE > cmdsize) {
                return KLYX_MACHO_ERR_MALFORMED_COMMANDS;
            }
            if (strcmp(segname, "__TEXT") == 0) {
                info.text_vmaddr = vmaddr;
                info.text_fileoff = fileoff;
                info.text_filesize = filesize;
            } else if (strcmp(segname, "__LINKEDIT") == 0) {
                info.has_linkedit = true;
                info.linkedit_vmaddr = vmaddr;
                info.linkedit_vmsize = vmsize;
                info.linkedit_fileoff = fileoff;
                info.linkedit_filesize = filesize;
                if (out_linkedit_cmd_off) {
                    *out_linkedit_cmd_off = pos;
                }
            }

            for (uint32_t s = 0; s < nsects; ++s) {
                size_t sect_pos = pos + SEGMENT_CMD_64_SIZE + (size_t)s * SECTION_64_SIZE;
                uint64_t sect_size = rd_u64_le(slice + sect_pos + 40);
                uint32_t sect_off = rd_u32_le(slice + sect_pos + 48);
                uint32_t sect_flags = rd_u32_le(slice + sect_pos + 64);
                uint32_t sect_type = sect_flags & 0xFFU;
                /* S_ZEROFILL (0x1) and S_GB_ZEROFILL (0xC) occupy no file bytes. */
                if (sect_type != 0x1U && sect_type != 0xCU && sect_size > 0ULL && sect_off > 0U) {
                    if ((uint64_t)sect_off < min_sect_off && (uint64_t)sect_off >= cmds_end) {
                        min_sect_off = (uint64_t)sect_off;
                    }
                }
            }
        } else if (cmd == KLYX_LC_LOAD_DYLIB ||
                   cmd == KLYX_LC_LOAD_WEAK_DYLIB ||
                   cmd == KLYX_LC_REEXPORT_DYLIB) {
            if (cmdsize < DYLIB_CMD_BASE_SIZE) {
                return KLYX_MACHO_ERR_MALFORMED_COMMANDS;
            }
            uint32_t str_off = rd_u32_le(slice + pos + 8);
            if (str_off < DYLIB_CMD_BASE_SIZE || str_off >= cmdsize) {
                return KLYX_MACHO_ERR_MALFORMED_COMMANDS;
            }
            info.load_dylib_count += 1U;
        } else if (cmd == KLYX_LC_CODE_SIGNATURE) {
            if (cmdsize < LINKEDIT_DATA_CMD_SIZE) {
                return KLYX_MACHO_ERR_MALFORMED_COMMANDS;
            }
            info.has_code_signature = true;
            info.codesig_dataoff = rd_u32_le(slice + pos + 8);
            info.codesig_datasize = rd_u32_le(slice + pos + 12);
            if (out_codesig_cmd_off) {
                *out_codesig_cmd_off = pos;
            }
        } else if (cmd == KLYX_LC_ENCRYPTION_INFO_64) {
            if (cmdsize < ENCRYPTION_CMD_64_SIZE) {
                return KLYX_MACHO_ERR_MALFORMED_COMMANDS;
            }
            uint32_t cryptid = rd_u32_le(slice + pos + 16);
            info.cryptid = cryptid;
            if (cryptid != 0U) {
                info.is_encrypted = true;
            }
        } else if (cmd == KLYX_LC_MAIN) {
            if (cmdsize < ENTRY_POINT_CMD_SIZE) {
                return KLYX_MACHO_ERR_MALFORMED_COMMANDS;
            }
            info.has_main_entry = true;
            info.main_entryoff = rd_u64_le(slice + pos + 8);
        }

        pos += cmdsize;
    }

    if (pos != cmds_end) {
        return KLYX_MACHO_ERR_MALFORMED_COMMANDS;
    }

    info.first_section_offset = min_sect_off;
    info.header_padding_bytes = min_sect_off > cmds_end ? (size_t)(min_sect_off - cmds_end) : 0U;
    *out_info = info;
    return KLYX_MACHO_OK;
}

KlyxMachOStatus klyx_macho_inspect_slice(const uint8_t *data,
                                         size_t len,
                                         uint32_t slice_index,
                                         KlyxMachOSliceInfo *out_info) {
    if (data == NULL || out_info == NULL) {
        return KLYX_MACHO_ERR_INVALID_ARG;
    }
    if (len < 8U) {
        return KLYX_MACHO_ERR_TRUNCATED;
    }
    if (rd_u32_le(data) == KLYX_MH_MAGIC_64) {
        if (slice_index != 0U) {
            return KLYX_MACHO_ERR_INVALID_ARG;
        }
        return parse_thin_slice(data, len, 0U, out_info, NULL, NULL);
    }

    size_t off = 0;
    size_t sz = 0;
    KlyxMachOStatus st = locate_fat_slice(data, len, slice_index, &off, &sz, NULL, NULL);
    if (st != KLYX_MACHO_OK) {
        return st;
    }
    return parse_thin_slice(data + off, sz, off, out_info, NULL, NULL);
}

KlyxMachOStatus klyx_macho_inspect_arm64(const uint8_t *data,
                                         size_t len,
                                         KlyxMachOSliceInfo *out_info) {
    uint32_t count = 0;
    KlyxMachOStatus st = klyx_macho_slice_count(data, len, &count);
    if (st != KLYX_MACHO_OK) {
        return st;
    }
    for (uint32_t i = 0; i < count; ++i) {
        KlyxMachOSliceInfo candidate;
        st = klyx_macho_inspect_slice(data, len, i, &candidate);
        if (st == KLYX_MACHO_OK && candidate.cputype == KLYX_CPU_TYPE_ARM64) {
            *out_info = candidate;
            return KLYX_MACHO_OK;
        }
    }
    return KLYX_MACHO_ERR_NO_ARM64_SLICE;
}

KlyxMachOStatus klyx_macho_enumerate_dylibs(const uint8_t *slice_data,
                                            size_t slice_len,
                                            klyx_macho_dylib_iter_fn callback,
                                            void *ctx) {
    if (slice_data == NULL || callback == NULL) {
        return KLYX_MACHO_ERR_INVALID_ARG;
    }
    KlyxMachOSliceInfo info;
    KlyxMachOStatus st = parse_thin_slice(slice_data, slice_len, 0U, &info, NULL, NULL);
    if (st != KLYX_MACHO_OK) {
        return st;
    }

    size_t pos = MACHO_HEADER_64_SIZE;
    size_t cmds_end = MACHO_HEADER_64_SIZE + (size_t)info.sizeofcmds;
    for (uint32_t i = 0; i < info.ncmds && pos < cmds_end; ++i) {
        uint32_t cmd = rd_u32_le(slice_data + pos);
        uint32_t cmdsize = rd_u32_le(slice_data + pos + 4);
        if (cmd == KLYX_LC_LOAD_DYLIB ||
            cmd == KLYX_LC_LOAD_WEAK_DYLIB ||
            cmd == KLYX_LC_REEXPORT_DYLIB) {
            uint32_t str_off = rd_u32_le(slice_data + pos + 8);
            size_t max_chars = cmdsize - str_off;
            char name_buf[1024];
            size_t copy_len = max_chars < sizeof(name_buf) - 1U ? max_chars : sizeof(name_buf) - 1U;
            memcpy(name_buf, slice_data + pos + str_off, copy_len);
            name_buf[copy_len] = '\0';
            if (!callback(name_buf, cmd, ctx)) {
                break;
            }
        }
        pos += cmdsize;
    }
    return KLYX_MACHO_OK;
}

typedef struct {
    const char *needle;
    bool found;
} DylibSearchCtx;

static bool match_dylib_cb(const char *install_name, uint32_t cmd, void *raw_ctx) {
    (void)cmd;
    DylibSearchCtx *ctx = (DylibSearchCtx *)raw_ctx;
    if (strcmp(install_name, ctx->needle) == 0) {
        ctx->found = true;
        return false;
    }
    return true;
}

bool klyx_macho_slice_has_dylib(const uint8_t *slice_data,
                                size_t slice_len,
                                const char *install_name) {
    if (slice_data == NULL || install_name == NULL) {
        return false;
    }
    DylibSearchCtx ctx = {.needle = install_name, .found = false};
    if (klyx_macho_enumerate_dylibs(slice_data, slice_len, match_dylib_cb, &ctx) != KLYX_MACHO_OK) {
        return false;
    }
    return ctx.found;
}

static KlyxMachOStatus inject_dylib_thin(uint8_t *slice,
                                         size_t slice_len,
                                         const char *install_name,
                                         bool weak_import) {
    if (klyx_macho_slice_has_dylib(slice, slice_len, install_name)) {
        return KLYX_MACHO_OK;
    }
    KlyxMachOSliceInfo info;
    KlyxMachOStatus st = parse_thin_slice(slice, slice_len, 0U, &info, NULL, NULL);
    if (st != KLYX_MACHO_OK) {
        return st;
    }

    size_t str_bytes = strlen(install_name) + 1U;
    size_t cmdsize = align_up_sz(DYLIB_CMD_BASE_SIZE + str_bytes, 8U);
    if (cmdsize > info.header_padding_bytes) {
        return KLYX_MACHO_ERR_NO_HEADER_PADDING;
    }

    size_t insert_off = MACHO_HEADER_64_SIZE + (size_t)info.sizeofcmds;
    memset(slice + insert_off, 0, cmdsize);
    wr_u32_le(slice + insert_off + 0, weak_import ? KLYX_LC_LOAD_WEAK_DYLIB : KLYX_LC_LOAD_DYLIB);
    wr_u32_le(slice + insert_off + 4, (uint32_t)cmdsize);
    wr_u32_le(slice + insert_off + 8, DYLIB_CMD_BASE_SIZE); /* dylib.name.offset */
    wr_u32_le(slice + insert_off + 12, 2U);                 /* timestamp */
    wr_u32_le(slice + insert_off + 16, 0x00010000U);        /* current_version 1.0.0 */
    wr_u32_le(slice + insert_off + 20, 0x00010000U);        /* compatibility_version 1.0.0 */
    memcpy(slice + insert_off + DYLIB_CMD_BASE_SIZE, install_name, str_bytes);

    wr_u32_le(slice + 16, info.ncmds + 1U);
    wr_u32_le(slice + 20, info.sizeofcmds + (uint32_t)cmdsize);
    return KLYX_MACHO_OK;
}

KlyxMachOStatus klyx_macho_inject_dylib(uint8_t *data,
                                        size_t len,
                                        const char *install_name,
                                        bool weak_import) {
    if (data == NULL || install_name == NULL || install_name[0] == '\0') {
        return KLYX_MACHO_ERR_INVALID_ARG;
    }
    uint32_t count = 0;
    KlyxMachOStatus st = klyx_macho_slice_count(data, len, &count);
    if (st != KLYX_MACHO_OK) {
        return st;
    }
    if (rd_u32_le(data) == KLYX_MH_MAGIC_64) {
        return inject_dylib_thin(data, len, install_name, weak_import);
    }

    bool patched_any = false;
    for (uint32_t i = 0; i < count; ++i) {
        size_t off = 0;
        size_t sz = 0;
        st = locate_fat_slice(data, len, i, &off, &sz, NULL, NULL);
        if (st != KLYX_MACHO_OK) {
            return st;
        }
        if (rd_u32_le(data + off) == KLYX_MH_MAGIC_64) {
            st = inject_dylib_thin(data + off, sz, install_name, weak_import);
            if (st != KLYX_MACHO_OK) {
                return st;
            }
            patched_any = true;
        }
    }
    return patched_any ? KLYX_MACHO_OK : KLYX_MACHO_ERR_NO_ARM64_SLICE;
}

static KlyxMachOStatus rewrite_dylib_thin(uint8_t *slice,
                                          size_t slice_len,
                                          const char *old_name,
                                          const char *new_name) {
    KlyxMachOSliceInfo info;
    KlyxMachOStatus st = parse_thin_slice(slice, slice_len, 0U, &info, NULL, NULL);
    if (st != KLYX_MACHO_OK) {
        return st;
    }

    size_t pos = MACHO_HEADER_64_SIZE;
    size_t cmds_end = MACHO_HEADER_64_SIZE + (size_t)info.sizeofcmds;
    for (uint32_t i = 0; i < info.ncmds && pos < cmds_end; ++i) {
        uint32_t cmd = rd_u32_le(slice + pos);
        uint32_t cmdsize = rd_u32_le(slice + pos + 4);
        if (cmd == KLYX_LC_LOAD_DYLIB || cmd == KLYX_LC_LOAD_WEAK_DYLIB) {
            uint32_t str_off = rd_u32_le(slice + pos + 8);
            size_t max_chars = cmdsize - str_off;
            if (memchr(slice + pos + str_off, '\0', max_chars) != NULL &&
                strcmp((const char *)(slice + pos + str_off), old_name) == 0) {
                bool is_weak = (cmd == KLYX_LC_LOAD_WEAK_DYLIB);
                size_t new_bytes = strlen(new_name) + 1U;
                if (DYLIB_CMD_BASE_SIZE + new_bytes <= cmdsize) {
                    memset(slice + pos + str_off, 0, cmdsize - str_off);
                    memcpy(slice + pos + str_off, new_name, new_bytes);
                    return KLYX_MACHO_OK;
                }
                /* Compact out old load command and re-inject at tail. */
                size_t tail_bytes = cmds_end - (pos + cmdsize);
                if (tail_bytes > 0U) {
                    memmove(slice + pos, slice + pos + cmdsize, tail_bytes);
                }
                memset(slice + cmds_end - cmdsize, 0, cmdsize);
                wr_u32_le(slice + 16, info.ncmds - 1U);
                wr_u32_le(slice + 20, info.sizeofcmds - cmdsize);
                return inject_dylib_thin(slice, slice_len, new_name, is_weak);
            }
        }
        pos += cmdsize;
    }
    return KLYX_MACHO_OK;
}

KlyxMachOStatus klyx_macho_rewrite_dylib(uint8_t *data,
                                         size_t len,
                                         const char *old_name,
                                         const char *new_name) {
    if (data == NULL || old_name == NULL || new_name == NULL) {
        return KLYX_MACHO_ERR_INVALID_ARG;
    }
    if (rd_u32_le(data) == KLYX_MH_MAGIC_64) {
        return rewrite_dylib_thin(data, len, old_name, new_name);
    }
    uint32_t count = 0;
    KlyxMachOStatus st = klyx_macho_slice_count(data, len, &count);
    if (st != KLYX_MACHO_OK) {
        return st;
    }
    for (uint32_t i = 0; i < count; ++i) {
        size_t off = 0;
        size_t sz = 0;
        st = locate_fat_slice(data, len, i, &off, &sz, NULL, NULL);
        if (st != KLYX_MACHO_OK) {
            return st;
        }
        if (rd_u32_le(data + off) == KLYX_MH_MAGIC_64) {
            st = rewrite_dylib_thin(data + off, sz, old_name, new_name);
            if (st != KLYX_MACHO_OK) {
                return st;
            }
        }
    }
    return KLYX_MACHO_OK;
}

static KlyxMachOStatus patch_execute_to_dylib_thin(uint8_t *slice, size_t slice_len) {
    KlyxMachOSliceInfo info;
    KlyxMachOStatus st = parse_thin_slice(slice, slice_len, 0U, &info, NULL, NULL);
    if (st != KLYX_MACHO_OK) {
        return st;
    }
    if (info.filetype == KLYX_MH_EXECUTE) {
        wr_u32_le(slice + 12, KLYX_MH_DYLIB);
        wr_u32_le(slice + 24, info.flags & ~KLYX_MH_PIE);
    }

    /* Neutralize __PAGEZERO so dyld allows dlopen() in the shared address space. */
    size_t pos = MACHO_HEADER_64_SIZE;
    size_t cmds_end = MACHO_HEADER_64_SIZE + (size_t)info.sizeofcmds;
    for (uint32_t i = 0; i < info.ncmds && pos < cmds_end; ++i) {
        uint32_t cmd = rd_u32_le(slice + pos);
        uint32_t cmdsize = rd_u32_le(slice + pos + 4);
        if (cmd == KLYX_LC_SEGMENT_64 && cmdsize >= SEGMENT_CMD_64_SIZE) {
            if (memcmp(slice + pos + 8, "__PAGEZERO", 10) == 0) {
                static const char replacement_seg[16] = "__KLXZERO\0\0\0\0\0\0";
                memcpy(slice + pos + 8, replacement_seg, 16);
                wr_u64_le(slice + pos + 24, 0xFFFFFC000ULL);
                wr_u64_le(slice + pos + 32, 0x4000ULL);
            }
        }
        pos += cmdsize;
    }
    return KLYX_MACHO_OK;
}

KlyxMachOStatus klyx_macho_patch_execute_to_dylib(uint8_t *data, size_t len) {
    if (data == NULL) {
        return KLYX_MACHO_ERR_INVALID_ARG;
    }
    if (len < 8U) {
        return KLYX_MACHO_ERR_TRUNCATED;
    }
    if (rd_u32_le(data) == KLYX_MH_MAGIC_64) {
        return patch_execute_to_dylib_thin(data, len);
    }
    uint32_t count = 0;
    KlyxMachOStatus st = klyx_macho_slice_count(data, len, &count);
    if (st != KLYX_MACHO_OK) {
        return st;
    }
    for (uint32_t i = 0; i < count; ++i) {
        size_t off = 0;
        size_t sz = 0;
        st = locate_fat_slice(data, len, i, &off, &sz, NULL, NULL);
        if (st != KLYX_MACHO_OK) {
            return st;
        }
        if (rd_u32_le(data + off) == KLYX_MH_MAGIC_64) {
            st = patch_execute_to_dylib_thin(data + off, sz);
            if (st != KLYX_MACHO_OK) {
                return st;
            }
        }
    }
    return KLYX_MACHO_OK;
}

KlyxMachOStatus klyx_macho_patch_file_to_dylib(const char *file_path) {
    if (file_path == NULL) {
        return KLYX_MACHO_ERR_INVALID_ARG;
    }
    FILE *fp = fopen(file_path, "rb");
    if (fp == NULL) {
        return KLYX_MACHO_ERR_IO;
    }
    if (fseek(fp, 0, SEEK_END) != 0) {
        fclose(fp);
        return KLYX_MACHO_ERR_IO;
    }
    long raw_len = ftell(fp);
    if (raw_len <= 0 || fseek(fp, 0, SEEK_SET) != 0) {
        fclose(fp);
        return KLYX_MACHO_ERR_IO;
    }
    size_t len = (size_t)raw_len;
    uint8_t *buf = (uint8_t *)malloc(len);
    if (buf == NULL) {
        fclose(fp);
        return KLYX_MACHO_ERR_OOM;
    }
    if (fread(buf, 1, len, fp) != len) {
        free(buf);
        fclose(fp);
        return KLYX_MACHO_ERR_IO;
    }
    fclose(fp);

    KlyxMachOStatus st = klyx_macho_patch_execute_to_dylib(buf, len);
    if (st != KLYX_MACHO_OK) {
        free(buf);
        return st;
    }

    fp = fopen(file_path, "wb");
    if (fp == NULL) {
        free(buf);
        return KLYX_MACHO_ERR_IO;
    }
    size_t written = fwrite(buf, 1, len, fp);
    fclose(fp);
    free(buf);
    return written == len ? KLYX_MACHO_OK : KLYX_MACHO_ERR_IO;
}

KlyxMachOStatus klyx_macho_prepare_slice_signature(const uint8_t *slice_data,
                                                   size_t slice_len,
                                                   size_t superblob_size,
                                                   uint8_t **out_prepared,
                                                   size_t *out_code_limit,
                                                   size_t *out_total_size) {
    if (slice_data == NULL || out_prepared == NULL || out_code_limit == NULL || out_total_size == NULL) {
        return KLYX_MACHO_ERR_INVALID_ARG;
    }

    KlyxMachOSliceInfo info;
    size_t linkedit_cmd_off = 0;
    size_t codesig_cmd_off = 0;
    KlyxMachOStatus st = parse_thin_slice(
        slice_data,
        slice_len,
        0U,
        &info,
        &linkedit_cmd_off,
        &codesig_cmd_off
    );
    if (st != KLYX_MACHO_OK) {
        return st;
    }
    if (!info.has_linkedit || linkedit_cmd_off == 0U) {
        return KLYX_MACHO_ERR_NO_LINKEDIT;
    }
    if (!info.has_code_signature && info.header_padding_bytes < LINKEDIT_DATA_CMD_SIZE) {
        return KLYX_MACHO_ERR_NO_HEADER_PADDING;
    }

    size_t unsigned_end = slice_len;
    if (info.has_code_signature &&
        info.codesig_dataoff >= info.linkedit_fileoff &&
        (size_t)info.codesig_dataoff <= slice_len) {
        unsigned_end = (size_t)info.codesig_dataoff;
    } else if (info.linkedit_fileoff + info.linkedit_filesize <= (uint64_t)slice_len) {
        unsigned_end = (size_t)(info.linkedit_fileoff + info.linkedit_filesize);
    }

    size_t code_limit = align_up_sz(unsigned_end, 16U);
    size_t total_size = code_limit + superblob_size;

    uint8_t *buf = (uint8_t *)calloc(1, total_size);
    if (buf == NULL) {
        return KLYX_MACHO_ERR_OOM;
    }
    memcpy(buf, slice_data, unsigned_end);

    if (!info.has_code_signature) {
        codesig_cmd_off = MACHO_HEADER_64_SIZE + (size_t)info.sizeofcmds;
        wr_u32_le(buf + codesig_cmd_off + 0, KLYX_LC_CODE_SIGNATURE);
        wr_u32_le(buf + codesig_cmd_off + 4, LINKEDIT_DATA_CMD_SIZE);
        wr_u32_le(buf + 16, info.ncmds + 1U);
        wr_u32_le(buf + 20, info.sizeofcmds + LINKEDIT_DATA_CMD_SIZE);
    }

    wr_u32_le(buf + codesig_cmd_off + 8, (uint32_t)code_limit);
    wr_u32_le(buf + codesig_cmd_off + 12, (uint32_t)superblob_size);

    uint64_t new_linkedit_filesize = (uint64_t)total_size - info.linkedit_fileoff;
    uint64_t page_align = (info.cputype == KLYX_CPU_TYPE_ARM64) ? ARM64_PAGE_SIZE : 0x1000ULL;
    uint64_t new_linkedit_vmsize = align_up_u64(new_linkedit_filesize, page_align);
    if (new_linkedit_vmsize < info.linkedit_vmsize && superblob_size > 0U) {
        /* Shrink cleanly to the actual aligned __LINKEDIT span. */
        new_linkedit_vmsize = align_up_u64(new_linkedit_filesize, page_align);
    }

    wr_u64_le(buf + linkedit_cmd_off + 32, new_linkedit_vmsize);
    wr_u64_le(buf + linkedit_cmd_off + 48, new_linkedit_filesize);

    *out_prepared = buf;
    *out_code_limit = code_limit;
    *out_total_size = total_size;
    return KLYX_MACHO_OK;
}

KlyxMachOStatus klyx_macho_write_superblob(uint8_t *prepared_slice,
                                           size_t total_size,
                                           size_t code_limit,
                                           const uint8_t *superblob,
                                           size_t superblob_size) {
    if (prepared_slice == NULL || superblob == NULL || superblob_size < 12U) {
        return KLYX_MACHO_ERR_INVALID_ARG;
    }
    if (code_limit > total_size || superblob_size > total_size - code_limit) {
        return KLYX_MACHO_ERR_INVALID_ARG;
    }
    if (rd_u32_be(superblob) != KLYX_CSMAGIC_EMBEDDED_SIGNATURE) {
        return KLYX_MACHO_ERR_INVALID_ARG;
    }
    if ((size_t)rd_u32_be(superblob + 4) != superblob_size) {
        return KLYX_MACHO_ERR_INVALID_ARG;
    }
    memcpy(prepared_slice + code_limit, superblob, superblob_size);
    if (code_limit + superblob_size < total_size) {
        memset(prepared_slice + code_limit + superblob_size, 0, total_size - (code_limit + superblob_size));
    }
    return KLYX_MACHO_OK;
}

KlyxMachOStatus klyx_macho_reassemble_fat(const uint8_t *original_fat,
                                          size_t original_len,
                                          const uint8_t *const *new_slices,
                                          const size_t *new_slice_sizes,
                                          size_t slice_count,
                                          uint8_t **out_fat,
                                          size_t *out_fat_len) {
    if (original_fat == NULL || new_slices == NULL || new_slice_sizes == NULL ||
        out_fat == NULL || out_fat_len == NULL || slice_count == 0U) {
        return KLYX_MACHO_ERR_INVALID_ARG;
    }
    if (original_len < 8U || rd_u32_be(original_fat) != KLYX_FAT_MAGIC) {
        return KLYX_MACHO_ERR_UNSUPPORTED_FORMAT;
    }
    uint32_t nfat = rd_u32_be(original_fat + 4);
    if ((size_t)nfat != slice_count || original_len < 8U + slice_count * 20U) {
        return KLYX_MACHO_ERR_INVALID_ARG;
    }

    size_t cursor = align_up_sz(8U + slice_count * 20U, (size_t)ARM64_PAGE_SIZE);
    for (size_t i = 0; i < slice_count; ++i) {
        cursor = align_up_sz(cursor, (size_t)ARM64_PAGE_SIZE);
        cursor += new_slice_sizes[i];
    }

    uint8_t *fat_buf = (uint8_t *)calloc(1, cursor);
    if (fat_buf == NULL) {
        return KLYX_MACHO_ERR_OOM;
    }
    wr_u32_be(fat_buf, KLYX_FAT_MAGIC);
    wr_u32_be(fat_buf + 4, nfat);

    size_t write_off = align_up_sz(8U + slice_count * 20U, (size_t)ARM64_PAGE_SIZE);
    for (size_t i = 0; i < slice_count; ++i) {
        write_off = align_up_sz(write_off, (size_t)ARM64_PAGE_SIZE);
        const uint8_t *orig_entry = original_fat + 8U + i * 20U;
        uint8_t *dst_entry = fat_buf + 8U + i * 20U;
        memcpy(dst_entry, orig_entry, 8U); /* cputype + cpusubtype */
        wr_u32_be(dst_entry + 8, (uint32_t)write_off);
        wr_u32_be(dst_entry + 12, (uint32_t)new_slice_sizes[i]);
        wr_u32_be(dst_entry + 16, 14U); /* 2^14 = 16384 alignment */
        memcpy(fat_buf + write_off, new_slices[i], new_slice_sizes[i]);
        write_off += new_slice_sizes[i];
    }

    *out_fat = fat_buf;
    *out_fat_len = write_off;
    return KLYX_MACHO_OK;
}
