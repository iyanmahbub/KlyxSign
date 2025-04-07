/*
 * KlyxHook.c
 * Core/KlyxHook
 *
 * Clean-room first-party ARM64 inline hooking engine, PC-relative instruction
 * relocator, Mach-O GOT/lazy-symbol rebinder, and CydiaSubstrate (`MS*`) ABI
 * exports for iOS 16.0+.
 */

#include "KlyxHook.h"

#include <pthread.h>
#include <stdlib.h>
#include <string.h>
#include <sys/mman.h>
#include <unistd.h>

#ifdef __APPLE__
#include <dlfcn.h>
#include <libkern/OSCacheControl.h>
#include <mach/mach.h>
#include <mach-o/dyld.h>
#include <mach-o/loader.h>
#include <mach-o/nlist.h>
#include <TargetConditionals.h>
#endif

/* ============================================================================
 * 1. ARMv8-A A64 PC-Relative Prologue Decoder & Relocator
 * ============================================================================ */

#define A64_REG_IP0         16U
#define A64_REG_IP1         17U
#define A64_INSN_NOP        0xD503201FU
#define A64_LDR_X16_LIT8    0x58000050U
#define A64_LDR_X17_LIT8    0x58000051U
#define A64_BR_X16          0xD61F0200U
#define A64_BR_X17          0xD61F0220U
#define A64_BLR_X17         0xD63F0220U

static int64_t sign_extend_u64(uint64_t val, unsigned bits) {
    uint64_t shift = 64U - bits;
    return (int64_t)(val << shift) >> shift;
}

static bool emit_word(uint32_t *buf, size_t cap, size_t *pos, uint32_t word) {
    if (*pos >= cap) {
        return false;
    }
    buf[*pos] = word;
    *pos += 1U;
    return true;
}

static bool emit_u64_literal(uint32_t *buf, size_t cap, size_t *pos, uint64_t value) {
    if (*pos + 2U > cap) {
        return false;
    }
    buf[*pos] = (uint32_t)(value & 0xFFFFFFFFULL);
    buf[*pos + 1U] = (uint32_t)((value >> 32) & 0xFFFFFFFFULL);
    *pos += 2U;
    return true;
}

static bool emit_mov_abs64(uint32_t *buf, size_t cap, size_t *pos, uint32_t rd, uint64_t addr) {
    if (rd == 31U) {
        return emit_word(buf, cap, pos, A64_INSN_NOP);
    }
    uint32_t h0 = (uint32_t)(addr & 0xFFFFULL);
    uint32_t h1 = (uint32_t)((addr >> 16) & 0xFFFFULL);
    uint32_t h2 = (uint32_t)((addr >> 32) & 0xFFFFULL);
    uint32_t h3 = (uint32_t)((addr >> 48) & 0xFFFFULL);

    if (!emit_word(buf, cap, pos, 0xD2800000U | (h0 << 5) | rd)) {
        return false;
    }
    if (h1 != 0U && !emit_word(buf, cap, pos, 0xF2A00000U | (h1 << 5) | rd)) {
        return false;
    }
    if (h2 != 0U && !emit_word(buf, cap, pos, 0xF2C00000U | (h2 << 5) | rd)) {
        return false;
    }
    if (h3 != 0U && !emit_word(buf, cap, pos, 0xF2E00000U | (h3 << 5) | rd)) {
        return false;
    }
    return true;
}

static bool emit_skipped_abs_branch(uint32_t *buf,
                                    size_t cap,
                                    size_t *pos,
                                    uint32_t skip_branch_insn,
                                    uint64_t target_addr) {
    /* Layout (5 words = 20 bytes):
     *   [0] <inverted branch> .+20
     *   [1] LDR X17, #8
     *   [2] BR  X17
     *   [3..4] .quad target_addr
     */
    return emit_word(buf, cap, pos, skip_branch_insn)
        && emit_word(buf, cap, pos, A64_LDR_X17_LIT8)
        && emit_word(buf, cap, pos, A64_BR_X17)
        && emit_u64_literal(buf, cap, pos, target_addr);
}

void KlyxBuildARM64AbsoluteJump(uint64_t destination, uint32_t out_stub[4]) {
    if (out_stub == NULL) {
        return;
    }
    out_stub[0] = A64_LDR_X16_LIT8;
    out_stub[1] = A64_BR_X16;
    out_stub[2] = (uint32_t)(destination & 0xFFFFFFFFULL);
    out_stub[3] = (uint32_t)((destination >> 32) & 0xFFFFFFFFULL);
}

KlyxHookStatus KlyxRelocateARM64Prologue(
    const uint32_t *src_insns,
    size_t insn_count,
    uint64_t src_pc,
    uint32_t *out_words,
    size_t out_cap_words,
    size_t *out_written_words
) {
    if (src_insns == NULL || out_words == NULL || insn_count == 0U) {
        return KLYX_HOOK_ERR_INVALID_ARG;
    }

    size_t pos = 0U;
    for (size_t idx = 0U; idx < insn_count; ++idx) {
        uint32_t insn = src_insns[idx];
        uint64_t pc = src_pc + (uint64_t)(idx * 4U);
        bool ok = false;

        if ((insn & 0x1F000000U) == 0x10000000U) {
            /* ADR / ADRP */
            uint32_t is_adrp = (insn >> 31) & 1U;
            uint32_t rd = insn & 0x1FU;
            uint64_t immlo = (insn >> 29) & 0x3U;
            uint64_t immhi = (insn >> 5) & 0x7FFFFU;
            int64_t imm21 = sign_extend_u64((immhi << 2) | immlo, 21U);
            uint64_t target = (is_adrp != 0U)
                ? ((pc & ~0xFFFULL) + (uint64_t)(imm21 << 12))
                : (pc + (uint64_t)imm21);
            ok = emit_mov_abs64(out_words, out_cap_words, &pos, rd, target);
        } else if ((insn & 0x7C000000U) == 0x14000000U) {
            /* B / BL imm26 */
            uint32_t is_bl = (insn >> 31) & 1U;
            int64_t imm26 = sign_extend_u64(insn & 0x03FFFFFFU, 26U);
            uint64_t target = pc + (uint64_t)(imm26 << 2);
            ok = emit_mov_abs64(out_words, out_cap_words, &pos, A64_REG_IP1, target)
                && emit_word(out_words, out_cap_words, &pos, is_bl ? A64_BLR_X17 : A64_BR_X17);
        } else if ((insn & 0xFF000010U) == 0x54000000U) {
            /* B.cond imm19 */
            uint32_t cond = insn & 0xFU;
            int64_t imm19 = sign_extend_u64((insn >> 5) & 0x7FFFFU, 19U);
            uint64_t target = pc + (uint64_t)(imm19 << 2);
            uint32_t skip_insn = 0x54000000U | (5U << 5) | (cond ^ 1U);
            ok = emit_skipped_abs_branch(out_words, out_cap_words, &pos, skip_insn, target);
        } else if ((insn & 0x7E000000U) == 0x34000000U) {
            /* CBZ / CBNZ (32-bit & 64-bit) */
            uint32_t sf = (insn >> 31) & 1U;
            uint32_t op_nz = (insn >> 24) & 1U;
            uint32_t rt = insn & 0x1FU;
            int64_t imm19 = sign_extend_u64((insn >> 5) & 0x7FFFFU, 19U);
            uint64_t target = pc + (uint64_t)(imm19 << 2);
            uint32_t skip_insn = (sf << 31) | 0x34000000U | ((op_nz ^ 1U) << 24) | (5U << 5) | rt;
            ok = emit_skipped_abs_branch(out_words, out_cap_words, &pos, skip_insn, target);
        } else if ((insn & 0x7E000000U) == 0x36000000U) {
            /* TBZ / TBNZ */
            uint32_t b5 = (insn >> 31) & 1U;
            uint32_t op_nz = (insn >> 24) & 1U;
            uint32_t b40 = (insn >> 19) & 0x1FU;
            uint32_t rt = insn & 0x1FU;
            int64_t imm14 = sign_extend_u64((insn >> 5) & 0x3FFFU, 14U);
            uint64_t target = pc + (uint64_t)(imm14 << 2);
            uint32_t skip_insn = (b5 << 31) | 0x36000000U | ((op_nz ^ 1U) << 24)
                | (b40 << 19) | (5U << 5) | rt;
            ok = emit_skipped_abs_branch(out_words, out_cap_words, &pos, skip_insn, target);
        } else if ((insn & 0x3B000000U) == 0x18000000U) {
            /* LDR (literal) Wt/Xt/LDRSW/St/Dt/Qt & PRFM */
            uint32_t opc = (insn >> 30) & 0x3U;
            uint32_t is_fp = (insn >> 26) & 0x1U;
            uint32_t rt = insn & 0x1FU;
            int64_t imm19 = sign_extend_u64((insn >> 5) & 0x7FFFFU, 19U);
            uint64_t lit_addr = pc + (uint64_t)(imm19 << 2);
            if (is_fp == 0U && opc == 3U) {
                ok = emit_word(out_words, out_cap_words, &pos, A64_INSN_NOP);
            } else {
                uint32_t ldr_op = 0U;
                if (is_fp == 0U) {
                    ldr_op = (opc == 0U) ? 0xB9400000U : ((opc == 1U) ? 0xF9400000U : 0xB9800000U);
                } else {
                    ldr_op = (opc == 0U) ? 0xBD400000U : ((opc == 1U) ? 0xFD400000U : 0x3DC00000U);
                }
                ok = emit_mov_abs64(out_words, out_cap_words, &pos, A64_REG_IP1, lit_addr)
                    && emit_word(out_words, out_cap_words, &pos, ldr_op | (A64_REG_IP1 << 5) | rt);
            }
        } else {
            ok = emit_word(out_words, out_cap_words, &pos, insn);
        }

        if (!ok) {
            return KLYX_HOOK_ERR_REL_OVERFLOW;
        }
    }

    /* Append 16-byte continuation jump back to `src_pc + insn_count * 4`. */
    uint64_t resume_pc = src_pc + (uint64_t)(insn_count * 4U);
    if (!emit_word(out_words, out_cap_words, &pos, A64_LDR_X17_LIT8) ||
        !emit_word(out_words, out_cap_words, &pos, A64_BR_X17) ||
        !emit_u64_literal(out_words, out_cap_words, &pos, resume_pc)) {
        return KLYX_HOOK_ERR_REL_OVERFLOW;
    }

    if (out_written_words != NULL) {
        *out_written_words = pos;
    }
    return KLYX_HOOK_OK;
}

/* ============================================================================
 * 2. Executable Trampoline Page Allocator & ARM64 Inline Detour
 * ============================================================================ */

#if defined(__aarch64__)
#define KLYX_TRAMPOLINE_SLOT_BYTES 128U

static pthread_mutex_t g_hook_mutex = PTHREAD_MUTEX_INITIALIZER;
static uint8_t *g_trampoline_page = NULL;
static size_t g_trampoline_offset = 0U;
static size_t g_trampoline_page_size = 0U;

static void *strip_arm64e_ptr(void *ptr) {
    return (void *)((uintptr_t)ptr & 0x0000007FFFFFFFFFULL);
}

static uint8_t *alloc_trampoline_slot(const uint32_t *words, size_t word_count) {
    size_t byte_len = word_count * sizeof(uint32_t);
    if (byte_len > KLYX_TRAMPOLINE_SLOT_BYTES) {
        return NULL;
    }
    if (g_trampoline_page_size == 0U) {
        long sys_pg = sysconf(_SC_PAGESIZE);
        g_trampoline_page_size = (sys_pg > 0) ? (size_t)sys_pg : 16384U;
    }
    if (g_trampoline_page == NULL || g_trampoline_offset + KLYX_TRAMPOLINE_SLOT_BYTES > g_trampoline_page_size) {
        void *mapped = mmap(
            NULL,
            g_trampoline_page_size,
            PROT_READ | PROT_WRITE,
            MAP_PRIVATE | MAP_ANON,
            -1,
            0
        );
        if (mapped == MAP_FAILED) {
            return NULL;
        }
        g_trampoline_page = (uint8_t *)mapped;
        g_trampoline_offset = 0U;
    }

    /* Transition page to RW, write relocated words, then flip to RX + flush icache. */
#ifdef __APPLE__
    if (vm_protect(
            mach_task_self(),
            (vm_address_t)g_trampoline_page,
            (vm_size_t)g_trampoline_page_size,
            FALSE,
            VM_PROT_READ | VM_PROT_WRITE
        ) != KERN_SUCCESS) {
        return NULL;
    }
#else
    if (mprotect(g_trampoline_page, g_trampoline_page_size, PROT_READ | PROT_WRITE) != 0) {
        return NULL;
    }
#endif

    uint8_t *slot = g_trampoline_page + g_trampoline_offset;
    memcpy(slot, words, byte_len);

#ifdef __APPLE__
    if (vm_protect(
            mach_task_self(),
            (vm_address_t)g_trampoline_page,
            (vm_size_t)g_trampoline_page_size,
            FALSE,
            VM_PROT_READ | VM_PROT_EXECUTE
        ) != KERN_SUCCESS) {
        return NULL;
    }
    sys_icache_invalidate(slot, byte_len);
#else
    if (mprotect(g_trampoline_page, g_trampoline_page_size, PROT_READ | PROT_EXEC) != 0) {
        return NULL;
    }
    __builtin___clear_cache((char *)slot, (char *)(slot + byte_len));
#endif

    g_trampoline_offset += KLYX_TRAMPOLINE_SLOT_BYTES;
    return slot;
}

static bool patch_executable_bytes(void *target_addr, const void *patch_bytes, size_t patch_len) {
    size_t pg = (size_t)sysconf(_SC_PAGESIZE);
    if (pg == 0U) {
        pg = 16384U;
    }
    uintptr_t page_start = (uintptr_t)target_addr & ~(uintptr_t)(pg - 1U);
    uintptr_t page_end = ((uintptr_t)target_addr + patch_len + pg - 1U) & ~(uintptr_t)(pg - 1U);
    size_t span = (size_t)(page_end - page_start);

#ifdef __APPLE__
    mach_port_t self_task = mach_task_self();
    kern_return_t kr = vm_protect(
        self_task,
        (vm_address_t)page_start,
        (vm_size_t)span,
        FALSE,
        VM_PROT_READ | VM_PROT_WRITE | VM_PROT_COPY
    );
    if (kr == KERN_SUCCESS) {
        memcpy(target_addr, patch_bytes, patch_len);
        (void)vm_protect(
            self_task,
            (vm_address_t)page_start,
            (vm_size_t)span,
            FALSE,
            VM_PROT_READ | VM_PROT_EXECUTE
        );
        sys_icache_invalidate(target_addr, patch_len);
        return true;
    }

    /* Fallback: dual-mapped RW mirror via `vm_remap` when TX/debugger allows remapping. */
    vm_address_t mirror = 0;
    vm_prot_t cur_prot = 0;
    vm_prot_t max_prot = 0;
    kr = vm_remap(
        self_task,
        &mirror,
        (vm_size_t)span,
        0,
        VM_FLAGS_ANYWHERE,
        self_task,
        (vm_address_t)page_start,
        FALSE,
        &cur_prot,
        &max_prot,
        VM_INHERIT_NONE
    );
    if (kr == KERN_SUCCESS) {
        if (vm_protect(self_task, mirror, (vm_size_t)span, FALSE, VM_PROT_READ | VM_PROT_WRITE) == KERN_SUCCESS) {
            size_t in_page_off = (size_t)((uintptr_t)target_addr - page_start);
            memcpy((uint8_t *)mirror + in_page_off, patch_bytes, patch_len);
            (void)vm_deallocate(self_task, mirror, (vm_size_t)span);
            sys_icache_invalidate(target_addr, patch_len);
            return true;
        }
        (void)vm_deallocate(self_task, mirror, (vm_size_t)span);
    }
    return false;
#else
    if (mprotect((void *)page_start, span, PROT_READ | PROT_WRITE | PROT_EXEC) != 0) {
        return false;
    }
    memcpy(target_addr, patch_bytes, patch_len);
    (void)mprotect((void *)page_start, span, PROT_READ | PROT_EXEC);
    __builtin___clear_cache((char *)target_addr, (char *)target_addr + patch_len);
    return true;
#endif
}
#endif /* defined(__aarch64__) */

KlyxHookStatus KlyxHookFunction(void *symbol, void *replace, void **result) {
    if (symbol == NULL || replace == NULL) {
        return KLYX_HOOK_ERR_INVALID_ARG;
    }
#if !defined(__aarch64__)
    (void)result;
    return KLYX_HOOK_ERR_UNSUPPORTED_ARCH;
#else
    void *clean_sym = strip_arm64e_ptr(symbol);
    void *clean_rep = strip_arm64e_ptr(replace);
    if (clean_sym == clean_rep) {
        return KLYX_HOOK_ERR_INVALID_ARG;
    }

    pthread_mutex_lock(&g_hook_mutex);

    if (result != NULL) {
        uint32_t relocated[32];
        size_t written = 0U;
        KlyxHookStatus rel_st = KlyxRelocateARM64Prologue(
            (const uint32_t *)clean_sym,
            4U,
            (uint64_t)(uintptr_t)clean_sym,
            relocated,
            32U,
            &written
        );
        if (rel_st != KLYX_HOOK_OK) {
            pthread_mutex_unlock(&g_hook_mutex);
            return rel_st;
        }
        uint8_t *tramp = alloc_trampoline_slot(relocated, written);
        if (tramp == NULL) {
            pthread_mutex_unlock(&g_hook_mutex);
            return KLYX_HOOK_ERR_TRAMPOLINE_ALLOC;
        }
        *result = (void *)tramp;
    }

    uint32_t branch_stub[4];
    KlyxBuildARM64AbsoluteJump((uint64_t)(uintptr_t)clean_rep, branch_stub);
    if (!patch_executable_bytes(clean_sym, branch_stub, sizeof(branch_stub))) {
        pthread_mutex_unlock(&g_hook_mutex);
        return KLYX_HOOK_ERR_CODE_PATCH;
    }

    pthread_mutex_unlock(&g_hook_mutex);
    return KLYX_HOOK_OK;
#endif
}

/* ============================================================================
 * 3. Mach-O Symbol Table Rebinding (Non-JIT iOS 16+ Compatible)
 * ============================================================================ */

#ifdef __APPLE__
static void rebind_section_64(const struct section_64 *sect,
                              intptr_t slide,
                              const struct nlist_64 *symtab,
                              const char *strtab,
                              const uint32_t *indirect_symtab,
                              const KlyxSymbolRebind *rebinds,
                              size_t rebind_count) {
    uint32_t *indirect_indices = (uint32_t *)(indirect_symtab + sect->reserved1);
    void **bindings = (void **)((uintptr_t)sect->addr + (uintptr_t)slide);
    size_t slot_count = (size_t)(sect->size / sizeof(void *));

    /* Temporarily ensure __DATA_CONST.__got is writable before updating pointer slots. */
    size_t pg = (size_t)sysconf(_SC_PAGESIZE);
    if (pg == 0U) {
        pg = 16384U;
    }
    uintptr_t page_base = (uintptr_t)bindings & ~(uintptr_t)(pg - 1U);
    uintptr_t page_end = ((uintptr_t)bindings + sect->size + pg - 1U) & ~(uintptr_t)(pg - 1U);
    (void)vm_protect(
        mach_task_self(),
        (vm_address_t)page_base,
        (vm_size_t)(page_end - page_base),
        FALSE,
        VM_PROT_READ | VM_PROT_WRITE | VM_PROT_COPY
    );

    for (size_t i = 0U; i < slot_count; ++i) {
        uint32_t sym_idx = indirect_indices[i];
        if (sym_idx == INDIRECT_SYMBOL_ABS || sym_idx == INDIRECT_SYMBOL_LOCAL ||
            sym_idx == (INDIRECT_SYMBOL_LOCAL | INDIRECT_SYMBOL_ABS)) {
            continue;
        }
        uint32_t str_off = symtab[sym_idx].n_un.n_strx;
        const char *sym_name = strtab + str_off;
        if (sym_name[0] == '\0') {
            continue;
        }
        const char *trimmed = (sym_name[0] == '_') ? (sym_name + 1) : sym_name;
        for (size_t r = 0U; r < rebind_count; ++r) {
            const char *target = rebinds[r].name;
            if (target == NULL || rebinds[r].replacement == NULL) {
                continue;
            }
            const char *trimmed_target = (target[0] == '_') ? (target + 1) : target;
            if (strcmp(trimmed, trimmed_target) == 0) {
                if (rebinds[r].replaced != NULL && *rebinds[r].replaced == NULL &&
                    bindings[i] != rebinds[r].replacement) {
                    *rebinds[r].replaced = bindings[i];
                }
                bindings[i] = rebinds[r].replacement;
                break;
            }
        }
    }
}

static void rebind_mach_header(const struct mach_header *mh,
                               intptr_t slide,
                               const KlyxSymbolRebind *rebinds,
                               size_t rebind_count) {
    if (mh == NULL || mh->magic != MH_MAGIC_64) {
        return;
    }
    const struct mach_header_64 *mh64 = (const struct mach_header_64 *)mh;
    const struct segment_command_64 *linkedit_seg = NULL;
    const struct symtab_command *symtab_cmd = NULL;
    const struct dysymtab_command *dysymtab_cmd = NULL;

    uintptr_t cur = (uintptr_t)mh64 + sizeof(struct mach_header_64);
    for (uint32_t i = 0U; i < mh64->ncmds; ++i) {
        const struct load_command *lc = (const struct load_command *)cur;
        if (lc->cmd == LC_SEGMENT_64) {
            const struct segment_command_64 *seg = (const struct segment_command_64 *)lc;
            if (strcmp(seg->segname, SEG_LINKEDIT) == 0) {
                linkedit_seg = seg;
            }
        } else if (lc->cmd == LC_SYMTAB) {
            symtab_cmd = (const struct symtab_command *)lc;
        } else if (lc->cmd == LC_DYSYMTAB) {
            dysymtab_cmd = (const struct dysymtab_command *)lc;
        }
        cur += lc->cmdsize;
    }
    if (linkedit_seg == NULL || symtab_cmd == NULL || dysymtab_cmd == NULL || dysymtab_cmd->nindirectsyms == 0U) {
        return;
    }

    uintptr_t linkedit_base = (uintptr_t)slide + (uintptr_t)linkedit_seg->vmaddr - (uintptr_t)linkedit_seg->fileoff;
    const struct nlist_64 *symtab = (const struct nlist_64 *)(linkedit_base + symtab_cmd->symoff);
    const char *strtab = (const char *)(linkedit_base + symtab_cmd->stroff);
    const uint32_t *indirect_symtab = (const uint32_t *)(linkedit_base + dysymtab_cmd->indirectsymoff);

    cur = (uintptr_t)mh64 + sizeof(struct mach_header_64);
    for (uint32_t i = 0U; i < mh64->ncmds; ++i) {
        const struct load_command *lc = (const struct load_command *)cur;
        if (lc->cmd == LC_SEGMENT_64) {
            const struct segment_command_64 *seg = (const struct segment_command_64 *)lc;
            if (strcmp(seg->segname, SEG_DATA) == 0 || strcmp(seg->segname, "__DATA_CONST") == 0 ||
                strcmp(seg->segname, "__AUTH_CONST") == 0) {
                const struct section_64 *sects = (const struct section_64 *)(seg + 1);
                for (uint32_t s = 0U; s < seg->nsects; ++s) {
                    uint32_t stype = sects[s].flags & SECTION_TYPE;
                    if (stype == S_LAZY_SYMBOL_POINTERS || stype == S_NON_LAZY_SYMBOL_POINTERS) {
                        rebind_section_64(&sects[s], slide, symtab, strtab, indirect_symtab, rebinds, rebind_count);
                    }
                }
            }
        }
        cur += lc->cmdsize;
    }
}
#endif

KlyxHookStatus KlyxRebindSymbols(const KlyxSymbolRebind *rebinds, size_t count) {
    if (rebinds == NULL || count == 0U) {
        return KLYX_HOOK_ERR_INVALID_ARG;
    }
#ifdef __APPLE__
    uint32_t img_count = _dyld_image_count();
    for (uint32_t idx = 0U; idx < img_count; ++idx) {
        const struct mach_header *hdr = _dyld_get_image_header(idx);
        intptr_t slide = _dyld_get_image_vmaddr_slide(idx);
        rebind_mach_header(hdr, slide, rebinds, count);
    }
    return KLYX_HOOK_OK;
#else
    return KLYX_HOOK_ERR_UNSUPPORTED_ARCH;
#endif
}

/* ============================================================================
 * 4. Objective-C Swizzling & CydiaSubstrate (`MS*`) Exported Aliases
 * ============================================================================ */

#ifdef __APPLE__
void KlyxHookMessageEx(Class cls, SEL sel, IMP imp, IMP *result) {
    if (cls == Nil || sel == NULL || imp == NULL) {
        return;
    }
    Method method = class_getInstanceMethod(cls, sel);
    if (method == NULL) {
        return;
    }
    const char *types = method_getTypeEncoding(method);
    IMP prev = class_replaceMethod(cls, sel, imp, types);
    if (prev == NULL) {
        prev = method_getImplementation(method);
    }
    if (result != NULL) {
        *result = prev;
    }
}

void MSHookMessageEx(Class cls, SEL sel, IMP imp, IMP *result) {
    KlyxHookMessageEx(cls, sel, imp, result);
}

MSImageRef MSGetImageByName(const char *file) {
    if (file == NULL) {
        return NULL;
    }
    void *handle = dlopen(file, RTLD_NOLOAD | RTLD_LAZY);
    if (handle != NULL) {
        return (MSImageRef)handle;
    }
    uint32_t count = _dyld_image_count();
    for (uint32_t idx = 0U; idx < count; ++idx) {
        const char *img_name = _dyld_get_image_name(idx);
        if (img_name != NULL && strstr(img_name, file) != NULL) {
            return (MSImageRef)dlopen(img_name, RTLD_NOLOAD | RTLD_LAZY);
        }
    }
    return NULL;
}

void *MSFindSymbol(MSImageRef image, const char *name) {
    if (name == NULL) {
        return NULL;
    }
    const char *lookup = (name[0] == '_') ? (name + 1) : name;
    return dlsym(image != NULL ? (void *)image : RTLD_DEFAULT, lookup);
}
#endif

void MSHookFunction(void *symbol, void *replace, void **result) {
    if (KlyxHookFunction(symbol, replace, result) != KLYX_HOOK_OK && symbol != NULL) {
#ifdef __APPLE__
        /* Automatic GOT/lazy-pointer fallback when running without JIT on iOS 16+. */
        Dl_info info;
        if (dladdr(symbol, &info) != 0 && info.dli_sname != NULL) {
            KlyxSymbolRebind item = {
                .name = info.dli_sname,
                .replacement = replace,
                .replaced = result
            };
            (void)KlyxRebindSymbols(&item, 1U);
        }
#endif
    }
}
