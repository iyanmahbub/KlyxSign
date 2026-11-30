/*
 * KlyxMachO.h
 * Core/KlyxMachO
 *
 * Clean-room C11 Mach-O 64-bit & Universal (FAT) binary parser, dylib load
 * command injector, executable-to-dylib header patcher, and CS_SuperBlob
 * __LINKEDIT code-signature embedder for ARM64 iOS binaries.
 */

#ifndef KLYX_MACHO_H
#define KLYX_MACHO_H

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

/* Portable Mach-O constants (independent of <mach-o/loader.h> for host tests). */
#define KLYX_MH_MAGIC_64                0xFEEDFACFU
#define KLYX_MH_CIGAM_64                0xCFFAEDFEU
#define KLYX_FAT_MAGIC                  0xCAFEBABEU
#define KLYX_FAT_CIGAM                  0xBEBAFECAUL
#define KLYX_FAT_MAGIC_64               0xCAFEBABFU

#define KLYX_CPU_ARCH_ABI64             0x01000000
#define KLYX_CPU_TYPE_ARM               12
#define KLYX_CPU_TYPE_ARM64             (KLYX_CPU_TYPE_ARM | KLYX_CPU_ARCH_ABI64)

#define KLYX_MH_EXECUTE                 0x2U
#define KLYX_MH_DYLIB                   0x6U
#define KLYX_MH_BUNDLE                  0x8U
#define KLYX_MH_PIE                     0x00200000U

#define KLYX_LC_REQ_DYLD                0x80000000U
#define KLYX_LC_SYMTAB                  0x02U
#define KLYX_LC_DYSYMTAB                0x0BU
#define KLYX_LC_LOAD_DYLIB              0x0CU
#define KLYX_LC_ID_DYLIB                0x0DU
#define KLYX_LC_LOAD_WEAK_DYLIB         (0x18U | KLYX_LC_REQ_DYLD)
#define KLYX_LC_SEGMENT_64              0x19U
#define KLYX_LC_RPATH                   (0x1CU | KLYX_LC_REQ_DYLD)
#define KLYX_LC_CODE_SIGNATURE          0x1DU
#define KLYX_LC_SEGMENT_SPLIT_INFO      0x1EU
#define KLYX_LC_REEXPORT_DYLIB          (0x1FU | KLYX_LC_REQ_DYLD)
#define KLYX_LC_DYLD_INFO               0x22U
#define KLYX_LC_DYLD_INFO_ONLY          (0x22U | KLYX_LC_REQ_DYLD)
#define KLYX_LC_FUNCTION_STARTS         0x26U
#define KLYX_LC_MAIN                    (0x28U | KLYX_LC_REQ_DYLD)
#define KLYX_LC_DATA_IN_CODE            0x29U
#define KLYX_LC_ENCRYPTION_INFO_64      0x2CU
#define KLYX_LC_DYLD_EXPORTS_TRIE       (0x33U | KLYX_LC_REQ_DYLD)
#define KLYX_LC_DYLD_CHAINED_FIXUPS     (0x34U | KLYX_LC_REQ_DYLD)

/* Apple Embedded Code Signature Blob Magic values (big-endian on wire). */
#define KLYX_CSMAGIC_REQUIREMENT                0xFADE0C00U
#define KLYX_CSMAGIC_REQUIREMENTS               0xFADE0C01U
#define KLYX_CSMAGIC_CODEDIRECTORY              0xFADE0C02U
#define KLYX_CSMAGIC_EMBEDDED_SIGNATURE         0xFADE0CC0U
#define KLYX_CSMAGIC_EMBEDDED_ENTITLEMENTS      0xFADE7171U
#define KLYX_CSMAGIC_EMBEDDED_DER_ENTITLEMENTS  0xFADE7172U
#define KLYX_CSMAGIC_BLOBWRAPPER                0xFADE0B01U

typedef enum {
    KLYX_MACHO_OK = 0,
    KLYX_MACHO_ERR_INVALID_ARG = -1,
    KLYX_MACHO_ERR_TRUNCATED = -2,
    KLYX_MACHO_ERR_UNSUPPORTED_FORMAT = -3,
    KLYX_MACHO_ERR_NO_ARM64_SLICE = -4,
    KLYX_MACHO_ERR_MALFORMED_COMMANDS = -5,
    KLYX_MACHO_ERR_NO_HEADER_PADDING = -6,
    KLYX_MACHO_ERR_NO_LINKEDIT = -7,
    KLYX_MACHO_ERR_IO = -8,
    KLYX_MACHO_ERR_OOM = -9
} KlyxMachOStatus;

typedef struct {
    size_t slice_offset;
    size_t slice_size;
    int32_t cputype;
    int32_t cpusubtype;
    uint32_t filetype;
    uint32_t ncmds;
    uint32_t sizeofcmds;
    uint32_t flags;
    uint64_t first_section_offset;
    size_t header_padding_bytes;
    uint64_t text_vmaddr;
    uint64_t text_fileoff;
    uint64_t text_filesize;
    bool has_linkedit;
    uint64_t linkedit_vmaddr;
    uint64_t linkedit_vmsize;
    uint64_t linkedit_fileoff;
    uint64_t linkedit_filesize;
    bool has_code_signature;
    uint32_t codesig_dataoff;
    uint32_t codesig_datasize;
    bool is_encrypted;
    uint32_t cryptid;
    bool has_main_entry;
    uint64_t main_entryoff;
    uint32_t load_dylib_count;
} KlyxMachOSliceInfo;

/* Returns human-readable description for a KlyxMachOStatus value. */
const char *klyx_macho_status_string(KlyxMachOStatus status);

/* Returns the number of architecture slices (1 for thin 64-bit, >=1 for FAT). */
KlyxMachOStatus klyx_macho_slice_count(const uint8_t *data,
                                       size_t len,
                                       uint32_t *out_count);

/* Inspects the slice at `slice_index` (0 for thin Mach-O). */
KlyxMachOStatus klyx_macho_inspect_slice(const uint8_t *data,
                                         size_t len,
                                         uint32_t slice_index,
                                         KlyxMachOSliceInfo *out_info);

/* Locates and inspects the preferred CPU_TYPE_ARM64 slice (or thin ARM64 image). */
KlyxMachOStatus klyx_macho_inspect_arm64(const uint8_t *data,
                                         size_t len,
                                         KlyxMachOSliceInfo *out_info);

/* Enumerates LC_LOAD_DYLIB / LC_LOAD_WEAK_DYLIB / LC_REEXPORT_DYLIB paths in a slice. */
typedef bool (*klyx_macho_dylib_iter_fn)(const char *install_name,
                                         uint32_t cmd,
                                         void *ctx);

KlyxMachOStatus klyx_macho_enumerate_dylibs(const uint8_t *slice_data,
                                            size_t slice_len,
                                            klyx_macho_dylib_iter_fn callback,
                                            void *ctx);

/* Checks if `install_name` is already present in `slice_data`. */
bool klyx_macho_slice_has_dylib(const uint8_t *slice_data,
                                size_t slice_len,
                                const char *install_name);

/* Injects `LC_LOAD_DYLIB` (or `LC_LOAD_WEAK_DYLIB`) into all 64-bit slices in-place,
 * verifying sufficient header padding prior to `__TEXT` section 0. */
KlyxMachOStatus klyx_macho_inject_dylib(uint8_t *data,
                                        size_t len,
                                        const char *install_name,
                                        bool weak_import);

/* Rewrites an existing LC_LOAD_DYLIB install_name matching `old_name` to `new_name`
 * across all 64-bit slices (removing and re-injecting if `new_name` is longer). */
KlyxMachOStatus klyx_macho_rewrite_dylib(uint8_t *data,
                                         size_t len,
                                         const char *old_name,
                                         const char *new_name);

/* Patches MH_EXECUTE -> MH_DYLIB (and neutralizes __PAGEZERO) in-place for dlopen(). */
KlyxMachOStatus klyx_macho_patch_execute_to_dylib(uint8_t *data, size_t len);
KlyxMachOStatus klyx_macho_patch_file_to_dylib(const char *file_path);

/* Prepares a thin 64-bit Mach-O slice for signing with an exact `superblob_size`:
 *   1. Strips any existing trailing LC_CODE_SIGNATURE bytes and 16-byte aligns codeLimit.
 *   2. Ensures LC_CODE_SIGNATURE exists in the load commands (checking header padding).
 *   3. Updates LC_CODE_SIGNATURE (dataoff = codeLimit, datasize = superblob_size) and
 *      __LINKEDIT (filesize & page-aligned vmsize) BEFORE CodeDirectory page hashing!
 *   4. Allocates `*out_prepared` of size `codeLimit + superblob_size` with the updated
 *      unsigned prefix in `[0 .. codeLimit)` and zeroes in `[codeLimit .. total)`. */
KlyxMachOStatus klyx_macho_prepare_slice_signature(const uint8_t *slice_data,
                                                   size_t slice_len,
                                                   size_t superblob_size,
                                                   uint8_t **out_prepared,
                                                   size_t *out_code_limit,
                                                   size_t *out_total_size);

/* Copies `superblob` (`CSMAGIC_EMBEDDED_SIGNATURE`) into a prepared slice buffer at
 * `code_limit`, validating the SuperBlob big-endian header magic and byte length. */
KlyxMachOStatus klyx_macho_write_superblob(uint8_t *prepared_slice,
                                           size_t total_size,
                                           size_t code_limit,
                                           const uint8_t *superblob,
                                           size_t superblob_size);

/* Frees buffers allocated by `klyx_macho_prepare_slice_signature` or `klyx_macho_reassemble_fat`. */
void klyx_macho_free(void *ptr);

/* Rebuilds a FAT binary from an array of signed slice buffers (aligned to 16 KiB pages). */
KlyxMachOStatus klyx_macho_reassemble_fat(const uint8_t *original_fat,
                                          size_t original_len,
                                          const uint8_t *const *new_slices,
                                          const size_t *new_slice_sizes,
                                          size_t slice_count,
                                          uint8_t **out_fat,
                                          size_t *out_fat_len);

#ifdef __cplusplus
}
#endif

#endif /* KLYX_MACHO_H */
