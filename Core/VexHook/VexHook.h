/*
 * VexHook.h
 * Core/VexHook
 *
 * Clean-room first-party ARM64 inline function hooking, Mach-O GOT/lazy-pointer
 * symbol rebinding, Objective-C method swizzling, and CydiaSubstrate (`MS*`) ABI
 * layer for `VexSubstrate.framework` and guest container runtime isolation.
 */

#ifndef VEX_HOOK_H
#define VEX_HOOK_H

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

#ifdef __APPLE__
#include <objc/runtime.h>
#endif

#ifdef __cplusplus
extern "C" {
#endif

#define VEX_HOOK_EXPORT __attribute__((visibility("default")))

typedef enum {
    VEX_HOOK_OK = 0,
    VEX_HOOK_ERR_INVALID_ARG = -1,
    VEX_HOOK_ERR_UNSUPPORTED_ARCH = -2,
    VEX_HOOK_ERR_TRAMPOLINE_ALLOC = -3,
    VEX_HOOK_ERR_REL_OVERFLOW = -4,
    VEX_HOOK_ERR_CODE_PATCH = -5
} VexHookStatus;

typedef struct {
    const char *name;
    void *replacement;
    void **replaced;
} VexSymbolRebind;

typedef const void *MSImageRef;

/* Pure ARMv8-A A64 prologue relocator (portable across host test architectures).
 * Decodes `insn_count` 32-bit A64 instructions starting at virtual address `src_pc`,
 * rewrites PC-relative forms (`ADR`, `ADRP`, `B`, `BL`, `B.cond`, `CBZ`/`CBNZ`,
 * `TBZ`/`TBNZ`, `LDR` literal), and appends a 16-byte absolute jump to
 * `src_pc + insn_count * 4`. */
VEX_HOOK_EXPORT VexHookStatus VexRelocateARM64Prologue(
    const uint32_t *src_insns,
    size_t insn_count,
    uint64_t src_pc,
    uint32_t *out_words,
    size_t out_cap_words,
    size_t *out_written_words
);

/* Emits a 16-byte absolute branch stub (`LDR X16, #8; BR X16; .quad dst`) into `out_stub[4]`. */
VEX_HOOK_EXPORT void VexBuildARM64AbsoluteJump(uint64_t destination, uint32_t out_stub[4]);

/* Installs an inline ARM64 detour from `symbol` to `replace`, storing a callable
 * RX trampoline to the displaced prologue in `*result` when `result != NULL`. */
VEX_HOOK_EXPORT VexHookStatus VexHookFunction(void *symbol, void *replace, void **result);

/* Rebinds imported Mach-O symbol pointers (`__got`, `__la_symbol_ptr`, `__nl_symbol_ptr`)
 * across loaded dyld images without requiring executable text-page modification. */
VEX_HOOK_EXPORT VexHookStatus VexRebindSymbols(const VexSymbolRebind *rebinds, size_t count);

#ifdef __APPLE__
/* Swizzles an Objective-C instance or class method (`cls` may be a metaclass). */
VEX_HOOK_EXPORT void VexHookMessageEx(Class cls, SEL sel, IMP imp, IMP *result);

/* CydiaSubstrate / tweak ABI exports (`@rpath/VexSubstrate.framework/VexSubstrate`). */
VEX_HOOK_EXPORT void MSHookFunction(void *symbol, void *replace, void **result);
VEX_HOOK_EXPORT void MSHookMessageEx(Class cls, SEL sel, IMP imp, IMP *result);
VEX_HOOK_EXPORT MSImageRef MSGetImageByName(const char *file);
VEX_HOOK_EXPORT void *MSFindSymbol(MSImageRef image, const char *name);
#else
VEX_HOOK_EXPORT void MSHookFunction(void *symbol, void *replace, void **result);
#endif

#ifdef __cplusplus
}
#endif

#endif /* VEX_HOOK_H */
