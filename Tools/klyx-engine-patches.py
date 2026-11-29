#!/usr/bin/env python3
"""klyx-engine-patches.py — the scripted deltas to Engines/ that fix real defects.

Why this file exists
--------------------
CI asserts that `git checkout -- Engines && ./Tools/klyx-prepare.sh` reproduces the
committed Engines/ tree byte-for-byte ("Re-vendored trees must be reproducible").
Everything that changes a vendored file must therefore live in a script, and this is
where the *behavioural* patches live (klyx-prepare.sh itself carries the collision
renames and the brand pass).

Each patch is an anchored text replacement with three outcomes:

    old text present   -> replace with new text
    new text present   -> already applied, no-op (idempotent re-run)
    neither            -> the file has an unexpected shape; fail loudly

Patches (all verified against the pinned tree):

  sign.c       NULL provisioning profile no longer hard-fails `sayo_sign_app`:
               it falls back to the bundle's own embedded.mobileprovision, then to
               a minimal wildcard entitlement set derived from the signing
               certificate's team. `copy_provision` no longer overwrites a good
               embedded profile with an empty file when no profile is supplied.
               New `sayo_sign_macho_file` signs one loose Mach-O (tweak dylibs,
               the archive path) instead of pretending a file is an .app.

  macho.c      `macho_sign` accepts a NULL identity for ad-hoc signatures (code
               directory only, no CMS slot) — the shape ldid -S produces and what
               LCUtils.archiveIPAWithBundleName: needs for TrollStore.

  sayo.h       Declares sayo_sign_macho_file.

  LCUtils.m    `loadStoreFrameworksWithError2:` succeeds when ZSigner is already
               linked statically (KlyxSignerShim.m) instead of dlopen()ing a
               ZSign.dylib that is never bundled; uninitialized `NSError *error`
               locals become `nil` (they were checked before being written).
               Certificate data/password reads and writes go through the
               device-only Keychain adapter.
  LCSettingsView.swift  Legacy .p12 imports, SideStore callbacks, and removal use
               the Keychain adapter and clear pre-Keychain UserDefaults copies.

  LCBootstrap.m  The tail of LiveContainerMain() no longer asserts/crashes when
               LiveContainerSwiftUI.framework is absent: KlyxSign compiles the UI
               into the main binary, so control returns to the host entry point.

  AppleID.swift / AppleIDViews.swift / AppState.swift (credential_patches.py)
               Routes Apple certificate conflicts through a narrow host port. Default
               behavior reuses a matching local key; otherwise the UI offers import,
               a secondary Apple ID or explicit certificate revocation with a warning.
               The Apple ID flow also validates six-digit codes, adds action/status-aware
               trusted-device and SMS diagnostics, offers bidirectional fallback/resend,
               enables SwiftUI one-time-code autofill, and carries the October 2026
               GrandSlam JSON 2FA patch: X-Mme-Client-Info is forced to the
               anisette-aligned form (empty client info fails closed), the
               trusted-device challenge and security-code submission use the JSON
               /auth/verify endpoints first with the legacy bag endpoints only on
               404/405/410, and client-info rejections surface as their own
               diagnostic. Request shapes live in
               KlyxSign/Services/GrandSlamTwoFactorService.swift (unit-tested).
               All deltas are scripted.

  zip.c          Rejects unsafe, duplicate and ASCII case-alias paths, symlinks and
               special files; bounds archive, central-directory, entry-count and
               expanded-size budgets; verifies
               local/central names, actual deflate output and CRC before accepting
               extracted files. The regular ZIP reader remains the implementation.

  unarchive.m    Restricts the separate LiveContainer picker to ZIP; preflights paths,
               entry types/count/size, repeats checks during extraction, applies
               libarchive's secure path flags and propagates write/copy failures.

Run from klyx-prepare.sh; also runnable directly (`python3 Tools/klyx-engine-patches.py`).
"""

from __future__ import annotations

import os
import sys

import credential_patches

ROOT = os.path.abspath(os.path.join(os.path.dirname(__file__), ".."))


class PatchFailure(RuntimeError):
    pass


def replace(rel: str, old: str, new: str, why: str) -> str:
    """Anchor-style replacement, idempotent in both directions.

    `new` must not be a substring of `old`. Some patches append before an anchor
    (new = inserted text + old), so the "already applied" test runs FIRST:
    otherwise a re-run would insert twice.
    """
    path = os.path.join(ROOT, rel)
    with open(path, encoding="utf-8") as fh:
        text = fh.read()
    # Upstream contains whitespace-only spacer lines; normalize them before matching
    # so generated source stays diff-clean and anchors are stable across vendoring.
    text = "\n".join(line.rstrip() for line in text.splitlines()) + "\n"
    if new in text:
        return "ok"
    if old in text:
        if text.count(old) != 1:
            raise PatchFailure(
                f"{rel}: anchor for {why!r} matches {text.count(old)} places, expected 1"
            )
        with open(path, "w", encoding="utf-8") as fh:
            fh.write(text.replace(old, new, 1))
        return "patched"
    raise PatchFailure(f"{rel}: anchor for {why!r} not found (file has an unexpected shape)")


# ---------------------------------------------------------------------------
# sign.c — NULL provisioning profile, and a real loose-Mach-O entry point
# ---------------------------------------------------------------------------

SIGN_C_COPY_PROVISION_OLD = """\
static void copy_provision(const char *dir, const uint8_t *prov, size_t len) {
    char p[4096];
    path_join(p, sizeof p, dir, "embedded.mobileprovision");
    sayo_write_file(p, prov, len);
"""

SIGN_C_COPY_PROVISION_NEW = """\
static void copy_provision(const char *dir, const uint8_t *prov, size_t len) {
    char p[4096];
    /* No profile supplied: keep whatever embedded.mobileprovision the bundle has
       instead of truncating it to an empty file. */
    if (!prov || !len) return;
    path_join(p, sizeof p, dir, "embedded.mobileprovision");
    sayo_write_file(p, prov, len);
"""

SIGN_C_HEAD_OLD = """\
    sayo_buf px;
    if (sayo_provision_plist_xml(provision, provision_len, &px)) return -1;
    pl_node *prof = pl_parse(px.data, px.len);
    sayo_buf_free(&px);
    if (!prof) { sayo_set_error("cannot parse provisioning profile"); return -1; }
    pl_node *ents = pl_clone(pl_get(prof, "Entitlements"));
    pl_node *teams = pl_get(prof, "TeamIdentifier");
    char team[64] = "";
    if (teams && teams->type == PL_ARRAY && teams->count && teams->items[0]->type == PL_STRING)
        snprintf(team, sizeof team, "%s", teams->items[0]->str);
    pl_free(prof);
    if (!ents || !*team) { pl_free(ents); sayo_set_error("profile is missing entitlements or team"); return -1; }
"""

SIGN_C_HEAD_NEW = """\
    sayo_buf px;
    pl_node *ents = NULL;
    char team[64] = "";
    const uint8_t *prov = provision;
    size_t prov_len = provision_len;
    sayo_buf embedded;
    sayo_buf_init(&embedded);
    if (!prov || !prov_len) {
        /* Entitlements-preserving mode: no profile was handed in (the KlyxSign
           shim re-signs apps that already carry their entitlements). Use the
           bundle's own embedded.mobileprovision when it has one. */
        char ep[4096];
        path_join(ep, sizeof ep, app, "embedded.mobileprovision");
        if (is_file(ep) && sayo_read_file(ep, &embedded) == 0 && embedded.len) {
            prov = embedded.data;
            prov_len = embedded.len;
        }
    }
    if (prov && prov_len) {
        if (sayo_provision_plist_xml(prov, prov_len, &px)) { sayo_buf_free(&embedded); return -1; }
        pl_node *prof = pl_parse(px.data, px.len);
        sayo_buf_free(&px);
        if (!prof) { sayo_buf_free(&embedded); sayo_set_error("cannot parse provisioning profile"); return -1; }
        ents = pl_clone(pl_get(prof, "Entitlements"));
        pl_node *teams = pl_get(prof, "TeamIdentifier");
        if (teams && teams->type == PL_ARRAY && teams->count && teams->items[0]->type == PL_STRING)
            snprintf(team, sizeof team, "%s", teams->items[0]->str);
        pl_free(prof);
    } else {
        /* No profile at all: synthesise a minimal wildcard set from the signing
           certificate's team so the bundle keeps its identity and can still be
           debugged (get-task-allow), which is what a sideloaded re-sign needs. */
        sayo_cert_info ci;
        memset(&ci, 0, sizeof ci);
        if (id && id->cert_der && sayo_cert_parse(id->cert_der, id->cert_len, &ci) == 0 && ci.subject_ou[0])
            snprintf(team, sizeof team, "%s", ci.subject_ou);
        else
            snprintf(team, sizeof team, "UNKNOWN");
        ents = pl_new(PL_DICT);
        char appid[600];
        snprintf(appid, sizeof appid, "%s.*", team);
        pl_set(ents, "application-identifier", pl_new_str(appid));
        pl_set(ents, "com.apple.developer.team-identifier", pl_new_str(team));
        pl_node *gta = pl_new(PL_BOOL);
        gta->i = 1;
        pl_set(ents, "get-task-allow", gta);
    }
    sayo_buf_free(&embedded);
    if (!ents || !*team) { pl_free(ents); sayo_set_error("profile is missing entitlements or team"); return -1; }
"""

SIGN_C_SIGN_IPA_ANCHOR = "static int find_app(const char *payload, char *out, size_t cap) {"

SIGN_C_MACHO_FILE_NEW = """\
int sayo_sign_macho_file(const char *path, const char *ident, const char *team,
                         const uint8_t *ent_xml, size_t ent_xml_len,
                         const sayo_identity *id) {
    /* Signs one loose Mach-O in place: tweak dylibs (signMachOPathArr:) and the
       executable the archive path ad-hoc-signs. `id` NULL means ad-hoc. */
    uint8_t cdh[20];
    sayo_buf eder;
    sayo_buf_init(&eder);
    if (ent_xml && ent_xml_len) {
        pl_node *e = pl_parse(ent_xml, ent_xml_len);
        if (e && e->type == PL_DICT) ent_to_der(e, &eder);
        pl_free(e);
    }
    int rc = macho_sign(path,
                        (ident && *ident) ? ident : "adhoc",
                        (team && *team) ? team : "UNKNOWN",
                        ent_xml, ent_xml_len,
                        eder.len ? eder.data : NULL, eder.len,
                        NULL, false, NULL, false, false, false,
                        id, cdh);
    sayo_buf_free(&eder);
    return rc;
}

static int find_app(const char *payload, char *out, size_t cap) {"""

# ---------------------------------------------------------------------------
# macho.c — NULL identity == ad-hoc (no CMS blob)
# ---------------------------------------------------------------------------

MACHO_C_CHAIN_OLD = """\
    size_t chain_total = id->cert_len;
    for (size_t i = 0; i < id->chain_count; i++) chain_total += id->chain_len[i];
    size_t cms_reserve = chain_total + 4096;
    size_t nblobs = 2 + (has_ent ? 1 : 0) + (has_dent ? 1 : 0) + 1;
    size_t sb_len = 12 + nblobs * 8 + cd_len + reqs.len + ents.len + dents.len + 8 + cms_reserve;
"""

MACHO_C_CHAIN_NEW = """\
    /* id == NULL means ad-hoc: no CMS slot at all (ldid-style code directory). */
    size_t chain_total = id ? id->cert_len : 0;
    for (size_t i = 0; id && i < id->chain_count; i++) chain_total += id->chain_len[i];
    size_t cms_reserve = id ? chain_total + 4096 : 0;
    size_t nblobs = 2 + (has_ent ? 1 : 0) + (has_dent ? 1 : 0) + (id ? 1 : 0);
    size_t sb_len = 12 + nblobs * 8 + cd_len + reqs.len + ents.len + dents.len + (id ? 8 + cms_reserve : 0);
"""

MACHO_C_CMS_OLD = """\
    sayo_buf cms;
    if (cms_sign(id, cd.data, cd.len, cdh, &cms)) {
"""

MACHO_C_CMS_NEW = """\
    sayo_buf cms;
    sayo_buf_init(&cms);
    if (id && cms_sign(id, cd.data, cd.len, cdh, &cms)) {
"""

MACHO_C_REALLEN_OLD = """\
    uint32_t real_len = (uint32_t)(12 + nblobs * 8 + cd.len + reqs.len + ents.len + dents.len + 8 + cms.len);
"""

MACHO_C_REALLEN_NEW = """\
    uint32_t real_len = (uint32_t)(12 + nblobs * 8 + cd.len + reqs.len + ents.len + dents.len + (id ? 8 + cms.len : 0));
"""

MACHO_C_BLOB_OLD = """\
    blob_hdr(&sb, 0xfade0b01, (uint32_t)(8 + cms.len));
    sayo_buf_append(&sb, cms.data, cms.len);
"""

MACHO_C_BLOB_NEW = """\
    if (id) {
        blob_hdr(&sb, 0xfade0b01, (uint32_t)(8 + cms.len));
        sayo_buf_append(&sb, cms.data, cms.len);
    }
"""

# The CMS slot's index entry is written unconditionally; ad-hoc signatures have no
# such slot, and a dangling index entry makes the SuperBlob malformed.
MACHO_C_INDEX_OLD = """\
    if (has_dent) { sayo_buf_be32(&sb, 7); sayo_buf_be32(&sb, off); off += (uint32_t)dents.len; }
    sayo_buf_be32(&sb, 0x10000); sayo_buf_be32(&sb, off);
"""

MACHO_C_INDEX_NEW = """\
    if (has_dent) { sayo_buf_be32(&sb, 7); sayo_buf_be32(&sb, off); off += (uint32_t)dents.len; }
    if (id) { sayo_buf_be32(&sb, 0x10000); sayo_buf_be32(&sb, off); }
"""

# ---------------------------------------------------------------------------
# sayo.h — declare sayo_sign_macho_file
# ---------------------------------------------------------------------------

SAYO_H_OLD = """\
int sayo_sign_ipa(const char *ipa_in, const char *ipa_out, const char *work_dir,
                  const uint8_t *provision, size_t provision_len,
                  const sayo_identity *identity,
                  const sayo_sign_options *opts,
                  sayo_progress_fn progress, void *ctx);
"""

SAYO_H_NEW = """\
int sayo_sign_ipa(const char *ipa_in, const char *ipa_out, const char *work_dir,
                  const uint8_t *provision, size_t provision_len,
                  const sayo_identity *identity,
                  const sayo_sign_options *opts,
                  sayo_progress_fn progress, void *ctx);

/* Signs one Mach-O file (dylib or executable) in place. `identity` may be NULL for
   an ad-hoc signature (code directory only, no CMS) -- the shape TrollStore
   archives need. `ent_xml` may be NULL to keep the binary free of entitlements. */
int sayo_sign_macho_file(const char *path, const char *ident, const char *team,
                         const uint8_t *ent_xml, size_t ent_xml_len,
                         const sayo_identity *identity);
"""

# ---------------------------------------------------------------------------
# LCUtils.m — static ZSigner, initialised error locals
# ---------------------------------------------------------------------------

LCUTILS_LOAD_OLD = """\
    void* handle = dlopen("@executable_path/Frameworks/ZSign.dylib", RTLD_GLOBAL);
"""

LCUTILS_LOAD_NEW = """\
    // KlyxSign links ZSigner statically (KlyxSign/Services/KlyxSignerShim.m); there
    // is no ZSign.dylib to dlopen. When the class is already present the signer is
    // ready and this must succeed, or every sign/check call fails before reaching it.
    if (NSClassFromString(@"ZSigner")) {
        loaded = YES;
        return;
    }

    void* handle = dlopen("@executable_path/Frameworks/ZSign.dylib", RTLD_GLOBAL);
"""

LCUTILS_ERROR_OLD = "    NSError *error;\n"
LCUTILS_ERROR_NEW = "    NSError *error = nil;\n"

# ---------------------------------------------------------------------------
# LCBootstrap.m — LiveContainerMain tail without LiveContainerSwiftUI.framework
# ---------------------------------------------------------------------------

LCBOOT_TAIL_OLD = """\
    void *LiveContainerSwiftUIHandle = dlopen("@executable_path/Frameworks/LiveContainerSwiftUI.framework/LiveContainerSwiftUI", RTLD_LAZY);
    NSCAssert(LiveContainerSwiftUIHandle, @"%s", dlerror());
"""

LCBOOT_TAIL_NEW = """\
    void *LiveContainerSwiftUIHandle = dlopen("@executable_path/Frameworks/LiveContainerSwiftUI.framework/LiveContainerSwiftUI", RTLD_LAZY);
    if (!LiveContainerSwiftUIHandle) {
        /* KlyxSign compiles the UI into the main binary instead of shipping
           LiveContainerSwiftUI.framework (project.yml merges all three trees into
           one target). Hand control back to the host entry point, which shows its
           own UI -- the same way LiveContainerSwiftUIMain() would have. */
        return 0;
    }
    NSCAssert(LiveContainerSwiftUIHandle, @"%s", dlerror());
"""

# ---------------------------------------------------------------------------
# zip.c — bound hostile IPA extraction and forbid filesystem symlinks
# ---------------------------------------------------------------------------

ZIP_LIMITS_OLD = "#define CHUNK 262144\n"
ZIP_LIMITS_NEW = """\
#define CHUNK 262144
/* KlyxSign accepts untrusted IPA files. Keep expansion and metadata bounded. */
#define KLYX_MAX_ARCHIVE_BYTES (2ULL * 1024 * 1024 * 1024)
#define KLYX_MAX_CENTRAL_DIRECTORY_BYTES (64ULL * 1024 * 1024)
#define KLYX_MAX_ZIP_ENTRIES 100000ULL
#define KLYX_MAX_ENTRY_BYTES (512ULL * 1024 * 1024)
#define KLYX_MAX_TOTAL_BYTES (1024ULL * 1024 * 1024)
"""

ZIP_SAFE_NAME_OLD = """\
static int safe_name(const char *n) {
    if (!*n || n[0] == '/') return 0;
    const char *p = n;
    while (*p) {
        const char *s = strchr(p, '/');
        size_t len = s ? (size_t)(s - p) : strlen(p);
        if (len == 2 && p[0] == '.' && p[1] == '.') return 0;
        if (!s) break;
        p = s + 1;
    }
    return 1;
}
"""

ZIP_SAFE_NAME_NEW = """\
static int safe_name(const char *n) {
    if (!*n || n[0] == '/' || n[0] == '\\\\' || strchr(n, '\\\\')) return 0;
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
"""

ZIP_FSIZE_OLD = """\
    fseeko(f, 0, SEEK_END);
    off_t fsize = ftello(f);
    size_t tail = fsize < 65557 + 20 ? (size_t)fsize : 65557 + 20;
"""
ZIP_FSIZE_NEW = """\
    if (fseeko(f, 0, SEEK_END)) { fclose(f); sayo_set_error("cannot seek archive"); return -1; }
    off_t fsize = ftello(f);
    if (fsize < 22 || (uint64_t)fsize > KLYX_MAX_ARCHIVE_BYTES) {
        fclose(f); sayo_set_error("archive size is invalid or exceeds the 2 GiB limit"); return -1;
    }
    size_t tail = fsize < 65557 + 20 ? (size_t)fsize : 65557 + 20;
"""

ZIP_TAIL_ALLOC_OLD = "uint8_t *t = malloc(tail);\n"
ZIP_TAIL_ALLOC_NEW = "uint8_t *t = malloc(tail);\n    if (!t) { fclose(f); sayo_set_error(\"out of memory reading zip tail\"); return -1; }\n"

ZIP_EOCD_OLD = """\
    if (eocd < 0) { free(t); fclose(f); sayo_set_error("not a zip file"); return -1; }
"""
ZIP_EOCD_NEW = """\
    if (eocd < 0) { free(t); fclose(f); sayo_set_error("not a zip file"); return -1; }
    if ((size_t)eocd + 22 > tail
        || r16(t + eocd + 20) != tail - ((size_t)eocd + 22)
        || r16(t + eocd + 4) != 0 || r16(t + eocd + 6) != 0
        || r16(t + eocd + 8) != r16(t + eocd + 10)) {
        free(t); fclose(f); sayo_set_error("multi-disk or malformed zip archive"); return -1;
    }
"""

ZIP_BOUNDS_OLD = """\
    free(t);
    if (cd_off + cd_size > (uint64_t)fsize) { fclose(f); sayo_set_error("corrupt zip directory"); return -1; }
    uint8_t *cd = malloc(cd_size + 1);
"""
ZIP_BOUNDS_NEW = """\
    free(t);
    if (entries > KLYX_MAX_ZIP_ENTRIES || cd_size > KLYX_MAX_CENTRAL_DIRECTORY_BYTES
        || cd_size > SIZE_MAX - 1 || cd_off > (uint64_t)fsize
        || cd_size > (uint64_t)fsize - cd_off) {
        fclose(f); sayo_set_error("zip directory exceeds safety limits or is corrupt"); return -1;
    }
    uint8_t *cd = malloc((size_t)cd_size + 1);
    if (!cd) { fclose(f); sayo_set_error("out of memory reading zip directory"); return -1; }
"""

ZIP_OUTPUT_ALLOC_OLD = """\
    mkdirs(dest_dir);
    uint8_t *in = malloc(CHUNK), *out = malloc(CHUNK);
    size_t pos = 0;
"""
ZIP_OUTPUT_ALLOC_NEW = """\
    if (mkdirs(dest_dir)) { free(cd); fclose(f); return -1; }
    uint8_t *in = malloc(CHUNK), *out = malloc(CHUNK);
    if (!in || !out) {
        free(in); free(out); free(cd); fclose(f);
        sayo_set_error("out of memory preparing archive extraction"); return -1;
    }
    size_t pos = 0;
"""

ZIP_COUNTERS_OLD = """\
    size_t pos = 0;
    int rc = 0;
    for (uint64_t e = 0; e < entries && rc == 0; e++) {
"""
ZIP_COUNTERS_NEW = """\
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
"""

ZIP_NAME_SIZE_OLD = """\
        char name[4096];
        size_t nl = nlen < sizeof name - 1 ? nlen : sizeof name - 1;
        memcpy(name, h + 46, nl);
        name[nl] = 0;
"""
ZIP_NAME_SIZE_NEW = """\
        char name[4096];
        if (!nlen || nlen >= sizeof name || memchr(h + 46, 0, nlen)) {
            rc = -1; sayo_set_error("invalid or overlong zip path"); break;
        }
        size_t nl = nlen;
        memcpy(name, h + 46, nl);
        name[nl] = 0;
"""

ZIP_EXTRA_OLD = """\
        while (x + 4 <= xe) {
            uint16_t id = r16(x), sz = r16(x + 2);
            if (id == 1) {
                uint8_t *q = x + 4;
                if (usize == 0xffffffff && q + 8 <= x + 4 + sz) { usize = r64(q); q += 8; }
                if (csize == 0xffffffff && q + 8 <= x + 4 + sz) { csize = r64(q); q += 8; }
                if (loff == 0xffffffff && q + 8 <= x + 4 + sz) { loff = r64(q); q += 8; }
            }
            x += 4 + sz;
        }
"""
ZIP_EXTRA_NEW = """\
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
"""

ZIP_ENTRY_GUARDS_OLD = """\
        pos += 46 + nlen + xlen + clen;
        if (progress && (e % 32 == 0)) progress(ctx, (double)e / (double)entries, "unzip");
        if (!strncmp(name, "__MACOSX/", 9)) continue;
        if (!safe_name(name)) continue;
"""
ZIP_ENTRY_GUARDS_NEW = """\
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
"""

ZIP_DIR_GUARD_OLD = """\
        if (nl && name[nl - 1] == '/') { mkdirs(full); continue; }
        uint8_t lh[30];
"""
ZIP_DIR_GUARD_NEW = """\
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
"""

ZIP_LINK_SETUP_OLD = """\
        parent_dirs(full);
        uint32_t mode = ext >> 16;
        bool link = (mode & 0170000) == 0120000;
        sayo_buf linkbuf;
        sayo_buf_init(&linkbuf);
        FILE *o = NULL;
        if (!link) {
            unlink(full);
            o = fopen(full, "wb");
            if (!o) { rc = -1; sayo_set_error("cannot create %s", full); break; }
        }
"""
ZIP_LINK_SETUP_NEW = """\
        if (parent_dirs(full)) { rc = -1; break; }
        unlink(full);
        FILE *o = fopen(full, "wb");
        if (!o) { rc = -1; sayo_set_error("cannot create %s", full); break; }
"""

ZIP_STORED_OLD = """\
                if (fread(in, 1, n, f) != n) { rc = -1; sayo_set_error("truncated zip"); break; }
                if (link) sayo_buf_append(&linkbuf, in, n);
                else if (fwrite(in, 1, n, o) != n) { rc = -1; sayo_set_error("write failed (disk full?)"); break; }
                left -= n;
"""
ZIP_STORED_NEW = """\
                if (fread(in, 1, n, f) != n) { rc = -1; sayo_set_error("truncated zip"); break; }
                if ((uint64_t)n > usize - entry_written || (uint64_t)n > KLYX_MAX_TOTAL_BYTES - total_written) {
                    rc = -1; sayo_set_error("zip entry expands beyond declared or allowed size"); break;
                }
                if (fwrite(in, 1, n, o) != n) { rc = -1; sayo_set_error("write failed (disk full?)"); break; }
                entry_crc = crc32(entry_crc, in, (uInt)n);
                entry_written += n;
                total_written += n;
                left -= n;
"""

ZIP_INFLATE_INIT_OLD = """\
            memset(&zs, 0, sizeof zs);
            inflateInit2(&zs, -MAX_WBITS);
            int zr = Z_OK;
"""
ZIP_INFLATE_INIT_NEW = """\
            memset(&zs, 0, sizeof zs);
            if (inflateInit2(&zs, -MAX_WBITS) != Z_OK) {
                rc = -1; sayo_set_error("cannot initialize zip decompressor"); break;
            }
            int zr = Z_OK;
"""

ZIP_DEFLATE_OLD = """\
                size_t got = CHUNK - zs.avail_out;
                if (link) sayo_buf_append(&linkbuf, out, got);
                else if (got && fwrite(out, 1, got, o) != got) { rc = -1; sayo_set_error("write failed (disk full?)"); break; }
            }
            inflateEnd(&zs);
"""
ZIP_DEFLATE_NEW = """\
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
"""

ZIP_LINK_FINISH_OLD = """\
        (void)usize;
        if (o) fclose(o);
        if (link && rc == 0) {
            sayo_buf_byte(&linkbuf, 0);
            unlink(full);
            if (symlink((char *)linkbuf.data, full)) { rc = -1; sayo_set_error("symlink failed %s", full); }
        } else if (rc == 0 && mode) {
            chmod(full, (mode & 0777) | 0600);
        }
        sayo_buf_free(&linkbuf);
"""
ZIP_LINK_FINISH_NEW = """\
        if (o && fclose(o) && rc == 0) { rc = -1; sayo_set_error("could not close extracted file"); }
        if (rc == 0 && (entry_written != usize || (uint32_t)entry_crc != r32(h + 16))) {
            rc = -1; sayo_set_error("zip size or CRC validation failed for %s", name);
        }
        if (rc == 0 && mode) chmod(full, (mode & 0777) | 0600);
"""



# ---------------------------------------------------------------------------
# LiveContainer unarchive.m — validate paths/links/limits before libarchive writes
# ---------------------------------------------------------------------------

UNARCHIVE_HELPER_OLD = """\
#include "archive_entry.h"
"""
UNARCHIVE_HELPER_NEW = """\
#include "archive_entry.h"
#include <stdint.h>
#include <string.h>

#define KLYX_UNARCHIVE_MAX_ENTRIES 100000ULL
#define KLYX_UNARCHIVE_MAX_ENTRY_BYTES (512ULL * 1024 * 1024)
#define KLYX_UNARCHIVE_MAX_TOTAL_BYTES (1024ULL * 1024 * 1024)
#define KLYX_UNARCHIVE_MAX_PATH_BYTES (32ULL * 1024 * 1024)

static int klyx_safe_archive_path(const char *path)
{
    if (!path || !*path || path[0] == '/' || strchr(path, '\\\\')) return 0;
    if (strlen(path) > 4096) return 0;
    const char *part = path;
    while (*part) {
        const char *slash = strchr(part, '/');
        size_t length = slash ? (size_t)(slash - part) : strlen(part);
        if ((!length && slash) || (length == 1 && part[0] == '.')
            || (length == 2 && part[0] == '.' && part[1] == '.')) return 0;
        if (!slash) break;
        part = slash + 1;
    }
    return 1;
}
"""

UNARCHIVE_FORMAT_OLD = "archive_read_support_format_all(a);"
UNARCHIVE_FORMAT_NEW = "archive_read_support_format_zip(a);"
UNARCHIVE_FILTER_OLD = "archive_read_support_filter_all(a);"
UNARCHIVE_FILTER_NEW = "archive_read_support_filter_none(a);"

UNARCHIVE_FLAGS_OLD = """\
    flags |= ARCHIVE_EXTRACT_FFLAGS;
"""
UNARCHIVE_FLAGS_NEW = """\
    flags |= ARCHIVE_EXTRACT_FFLAGS;
    flags |= ARCHIVE_EXTRACT_SECURE_SYMLINKS;
    flags |= ARCHIVE_EXTRACT_SECURE_NODOTDOT;
    flags |= ARCHIVE_EXTRACT_SECURE_NOABSOLUTEPATHS;
    flags |= ARCHIVE_EXTRACT_SAFE_WRITES;
"""

UNARCHIVE_FIRST_PASS_OLD = """\
    while ((r = archive_read_next_header(a, &entry)) != ARCHIVE_EOF) {
        if (r < ARCHIVE_OK)
            fprintf(stderr, "%s\\n", archive_error_string(a));
        if (r < ARCHIVE_WARN) {
            archive_read_close(a);
            archive_read_free(a);
            return 1;
        }
        progress.totalUnitCount += archive_entry_size(entry);
    }
"""
UNARCHIVE_FIRST_PASS_NEW = """\
    uint64_t entries = 0;
    uint64_t expanded = 0;
    NSMutableSet<NSString *> *seenPaths = [NSMutableSet set];
    uint64_t tracked_path_bytes = 0;
    while ((r = archive_read_next_header(a, &entry)) != ARCHIVE_EOF) {
        if (r < ARCHIVE_OK)
            fprintf(stderr, "%s\\n", archive_error_string(a));
        if (r < ARCHIVE_WARN) {
            archive_read_close(a);
            archive_read_free(a);
            return 1;
        }
        const char *entry_path = archive_entry_pathname(entry);
        la_int64_t entry_size = archive_entry_size(entry);
        mode_t file_type = archive_entry_filetype(entry);
        if (++entries > KLYX_UNARCHIVE_MAX_ENTRIES
            || !klyx_safe_archive_path(entry_path)
            || archive_entry_symlink(entry) || archive_entry_hardlink(entry)
            || (file_type != AE_IFREG && file_type != AE_IFDIR)
            || entry_size < 0 || (uint64_t)entry_size > KLYX_UNARCHIVE_MAX_ENTRY_BYTES
            || (uint64_t)entry_size > KLYX_UNARCHIVE_MAX_TOTAL_BYTES - expanded) {
            archive_read_close(a);
            archive_read_free(a);
            return 1;
        }
        size_t path_length = strlen(entry_path);
        if (path_length > KLYX_UNARCHIVE_MAX_PATH_BYTES - tracked_path_bytes) {
            archive_read_close(a);
            archive_read_free(a);
            return 1;
        }
        tracked_path_bytes += path_length;
        NSString *normalizedPath = [[NSString stringWithUTF8String:entry_path] lowercaseString];
        if (!normalizedPath) {
            archive_read_close(a);
            archive_read_free(a);
            return 1;
        }
        if ([normalizedPath hasSuffix:@"/"])
            normalizedPath = [normalizedPath substringToIndex:normalizedPath.length - 1];
        if ([seenPaths containsObject:normalizedPath]) {
            archive_read_close(a);
            archive_read_free(a);
            return 1;
        }
        [seenPaths addObject:normalizedPath];
        expanded += (uint64_t)entry_size;
        progress.totalUnitCount += entry_size;
    }
"""

UNARCHIVE_COPY_OLD = """\
static int
copy_data(struct archive *ar, struct archive *aw, NSProgress *progress)
{
  int r;
  const void *buff;
  size_t size;
  la_int64_t offset;
"""
UNARCHIVE_COPY_NEW = """\
static int
copy_data(struct archive *ar, struct archive *aw, NSProgress *progress,
          uint64_t entry_limit, uint64_t *entry_written, uint64_t *total_written)
{
  int r;
  const void *buff;
  size_t size;
  la_int64_t offset;
"""

UNARCHIVE_COPY_BLOCK_OLD = """\
    if (r < ARCHIVE_OK)
      return (r);
    r = archive_write_data_block(aw, buff, size, offset);
"""
UNARCHIVE_COPY_BLOCK_NEW = """\
    if (r < ARCHIVE_OK)
      return (r);
    if (offset < 0 || (uint64_t)offset > entry_limit
        || (uint64_t)size > entry_limit - (uint64_t)offset
        || (uint64_t)size > KLYX_UNARCHIVE_MAX_ENTRY_BYTES - *entry_written
        || (uint64_t)size > KLYX_UNARCHIVE_MAX_TOTAL_BYTES - *total_written) {
      archive_set_error(aw, 0, "archive expansion limit exceeded");
      return (ARCHIVE_FATAL);
    }
    *entry_written += (uint64_t)size;
    *total_written += (uint64_t)size;
    r = archive_write_data_block(aw, buff, size, offset);
"""

UNARCHIVE_SECOND_PASS_OLD = """\
    while ((r = archive_read_next_header(a, &entry)) != ARCHIVE_EOF) {
        if (r == ARCHIVE_EOF)
            break;
        if (r < ARCHIVE_OK)
            fprintf(stderr, "%s\\n", archive_error_string(a));
        if (r < ARCHIVE_WARN)
            break;

        NSString* currentFile = [NSString stringWithUTF8String:archive_entry_pathname(entry)];
"""
UNARCHIVE_SECOND_PASS_NEW = """\
    uint64_t total_written = 0;
    int extraction_failed = 0;
    NSMutableSet<NSString *> *extractedPaths = [NSMutableSet set];
    uint64_t extracted_path_bytes = 0;
    while ((r = archive_read_next_header(a, &entry)) != ARCHIVE_EOF) {
        if (r == ARCHIVE_EOF)
            break;
        if (r < ARCHIVE_OK)
            fprintf(stderr, "%s\\n", archive_error_string(a));
        if (r < ARCHIVE_WARN) {
            extraction_failed = 1;
            break;
        }
        const char *entry_path = archive_entry_pathname(entry);
        la_int64_t entry_size = archive_entry_size(entry);
        mode_t file_type = archive_entry_filetype(entry);
        if (!klyx_safe_archive_path(entry_path) || archive_entry_symlink(entry)
            || archive_entry_hardlink(entry) || (file_type != AE_IFREG && file_type != AE_IFDIR)
            || entry_size < 0 || (uint64_t)entry_size > KLYX_UNARCHIVE_MAX_ENTRY_BYTES) {
            r = ARCHIVE_FATAL;
            extraction_failed = 1;
            break;
        }

        size_t path_length = strlen(entry_path);
        if (path_length > KLYX_UNARCHIVE_MAX_PATH_BYTES - extracted_path_bytes) {
            extraction_failed = 1; r = ARCHIVE_FATAL; break;
        }
        extracted_path_bytes += path_length;
        NSString *normalizedPath = [[NSString stringWithUTF8String:entry_path] lowercaseString];
        if (!normalizedPath) { extraction_failed = 1; r = ARCHIVE_FATAL; break; }
        if ([normalizedPath hasSuffix:@"/"])
            normalizedPath = [normalizedPath substringToIndex:normalizedPath.length - 1];
        if ([extractedPaths containsObject:normalizedPath]) { extraction_failed = 1; r = ARCHIVE_FATAL; break; }
        [extractedPaths addObject:normalizedPath];
                NSString* currentFile = [NSString stringWithUTF8String:entry_path];
        if (!currentFile) { extraction_failed = 1; r = ARCHIVE_FATAL; break; }
"""

UNARCHIVE_EXTRACT_BLOCK_OLD = """\
        else if (archive_entry_size(entry) > 0) {
            r = copy_data(a, ext, progress);
"""
UNARCHIVE_EXTRACT_BLOCK_NEW = """\
        else if (archive_entry_size(entry) > 0) {
            uint64_t entry_written = 0;
            r = copy_data(a, ext, progress, (uint64_t)archive_entry_size(entry),
                          &entry_written, &total_written);
"""

UNARCHIVE_WRITE_OLD = """\
        r = archive_write_header(ext, entry);
        if (r < ARCHIVE_OK)
            fprintf(stderr, "%s\\n", archive_error_string(ext));
        else if (archive_entry_size(entry) > 0) {
            r = copy_data(a, ext, progress);
            if (r < ARCHIVE_OK)
                fprintf(stderr, "%s\\n", archive_error_string(ext));
            if (r < ARCHIVE_WARN)
                break;
        }
        r = archive_write_finish_entry(ext);
        if (r < ARCHIVE_OK)
            fprintf(stderr, "%s\\n", archive_error_string(ext));
        if (r < ARCHIVE_WARN)
            break;
"""
UNARCHIVE_WRITE_NEW = """\
        r = archive_write_header(ext, entry);
        if (r < ARCHIVE_OK) {
            fprintf(stderr, "%s\\n", archive_error_string(ext));
            extraction_failed = 1;
            break;
        }
        if (archive_entry_size(entry) > 0) {
            uint64_t entry_written = 0;
            r = copy_data(a, ext, progress, (uint64_t)archive_entry_size(entry),
                          &entry_written, &total_written);
            if (r < ARCHIVE_OK) {
                fprintf(stderr, "%s\\n", archive_error_string(ext));
                extraction_failed = 1;
                break;
            }
        }
        r = archive_write_finish_entry(ext);
        if (r < ARCHIVE_WARN) {
            fprintf(stderr, "%s\\n", archive_error_string(ext));
            extraction_failed = 1;
            break;
        }
"""

UNARCHIVE_LIMIT_ERROR_OLD = """\
    if (offset < 0 || (uint64_t)offset > entry_limit
        || (uint64_t)size > entry_limit - (uint64_t)offset
        || (uint64_t)size > KLYX_UNARCHIVE_MAX_ENTRY_BYTES - *entry_written
        || (uint64_t)size > KLYX_UNARCHIVE_MAX_TOTAL_BYTES - *total_written)
      return (ARCHIVE_FATAL);
"""
UNARCHIVE_LIMIT_ERROR_NEW = """\
    if (offset < 0 || (uint64_t)offset > entry_limit
        || (uint64_t)size > entry_limit - (uint64_t)offset
        || (uint64_t)size > KLYX_UNARCHIVE_MAX_ENTRY_BYTES - *entry_written
        || (uint64_t)size > KLYX_UNARCHIVE_MAX_TOTAL_BYTES - *total_written) {
      archive_set_error(aw, 0, "archive expansion limit exceeded");
      return (ARCHIVE_FATAL);
    }
"""

UNARCHIVE_STRING_PATH_OLD = "NSString* currentFile = [NSString stringWithUTF8String:entry_path];"
UNARCHIVE_STRING_PATH_NEW = """\
        NSString* currentFile = [NSString stringWithUTF8String:entry_path];
        if (!currentFile) { extraction_failed = 1; r = ARCHIVE_FATAL; break; }
"""

UNARCHIVE_FAILURE_RETURN_OLD = """\
    archive_write_close(ext);
    archive_write_free(ext);

    return 0;
"""
UNARCHIVE_FAILURE_RETURN_NEW = """\
    int result = extraction_failed || r != ARCHIVE_EOF ? 1 : 0;
    if (archive_write_close(ext) < ARCHIVE_WARN) result = 1;
    archive_write_free(ext);

    return result;
"""


def apply_archive_collision_patches() -> list[tuple[str, str]]:
    """Add bounded duplicate-path tracking to both native ZIP extractors."""
    rows: list[tuple[str, str]] = []
    zip_rel = "Engines/KlyxCoreC/src/zip.c"
    old = "static int parent_dirs(const char *path) {"
    new = '''static uint64_t klyx_path_hash(const char *name, size_t length)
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

static int parent_dirs(const char *path) {'''
    rows.append((zip_rel, replace(zip_rel, old, new, "track case-folded ZIP paths")))

    old = '''    int rc = 0;
    for (uint64_t e = 0; e < entries && rc == 0; e++) {'''
    new = '''    int rc = 0;
    size_t path_capacity = 2;
    while (path_capacity < entries * 2) path_capacity <<= 1;
    char **seen_paths = calloc(path_capacity, sizeof *seen_paths);
    if (!seen_paths) {
        free(in); free(out); free(cd); fclose(f);
        sayo_set_error("out of memory tracking archive paths"); return -1;
    }
    for (uint64_t e = 0; e < entries && rc == 0; e++) {'''
    rows.append((zip_rel, replace(zip_rel, old, new, "allocate bounded ZIP path table")))

    old = '''        if (!safe_name(name)) { rc = -1; sayo_set_error("unsafe zip path"); break; }
'''
    new = '''        if (!safe_name(name)) { rc = -1; sayo_set_error("unsafe zip path"); break; }
        int path_status = klyx_remember_zip_path(seen_paths, path_capacity, name,
            file_type == 0040000 || (nl && name[nl - 1] == '/'));
        if (path_status <= 0) {
            rc = -1;
            sayo_set_error(path_status == 0 ? "duplicate or case-colliding zip path" : "could not track zip paths");
            break;
        }
'''
    rows.append((zip_rel, replace(zip_rel, old, new, "reject duplicate ZIP paths")))

    old = '''    free(in);
    free(out);
    free(cd);
    fclose(f);'''
    new = '''    for (size_t i = 0; i < path_capacity; i++) free(seen_paths[i]);
    free(seen_paths);
    free(in);
    free(out);
    free(cd);
    fclose(f);'''
    rows.append((zip_rel, replace(zip_rel, old, new, "release ZIP path table")))

    rel = "Engines/KlyxSandbox/LiveContainerSwiftUI/Utilities/unarchive.m"
    old = '''    uint64_t entries = 0;
    uint64_t expanded = 0;'''
    new = '''    uint64_t entries = 0;
    uint64_t expanded = 0;
    NSMutableSet<NSString *> *seenPaths = [NSMutableSet set];'''
    rows.append((rel, replace(rel, old, new, "track LiveContainer paths in preflight")))

    old = '''        expanded += (uint64_t)entry_size;
        progress.totalUnitCount += entry_size;'''
    new = '''        NSString *normalizedPath = [[NSString stringWithUTF8String:entry_path] lowercaseString];
        if (!normalizedPath) {
            archive_read_close(a);
            archive_read_free(a);
            return 1;
        }
        if ([normalizedPath hasSuffix:@"/"])
            normalizedPath = [normalizedPath substringToIndex:normalizedPath.length - 1];
        if ([seenPaths containsObject:normalizedPath]) {
            archive_read_close(a);
            archive_read_free(a);
            return 1;
        }
        [seenPaths addObject:normalizedPath];
        expanded += (uint64_t)entry_size;
        progress.totalUnitCount += entry_size;'''
    rows.append((rel, replace(rel, old, new, "reject duplicate LiveContainer preflight paths")))

    old = '''    uint64_t total_written = 0;
    int extraction_failed = 0;'''
    new = '''    uint64_t total_written = 0;
    int extraction_failed = 0;
    NSMutableSet<NSString *> *extractedPaths = [NSMutableSet set];'''
    rows.append((rel, replace(rel, old, new, "track LiveContainer extraction paths")))

    old = '''                NSString* currentFile = [NSString stringWithUTF8String:entry_path];
        if (!currentFile) { extraction_failed = 1; r = ARCHIVE_FATAL; break; }'''
    new = '''        NSString *normalizedPath = [[NSString stringWithUTF8String:entry_path] lowercaseString];
        if (!normalizedPath) { extraction_failed = 1; r = ARCHIVE_FATAL; break; }
        if ([normalizedPath hasSuffix:@"/"])
            normalizedPath = [normalizedPath substringToIndex:normalizedPath.length - 1];
        if ([extractedPaths containsObject:normalizedPath]) { extraction_failed = 1; r = ARCHIVE_FATAL; break; }
        [extractedPaths addObject:normalizedPath];
                NSString* currentFile = [NSString stringWithUTF8String:entry_path];
        if (!currentFile) { extraction_failed = 1; r = ARCHIVE_FATAL; break; }'''
    rows.append((rel, replace(rel, old, new, "revalidate LiveContainer path uniqueness")))
    return rows

def main() -> int:
    actions = []

    actions.append(("sign.c copy_provision",) + tuple(
        [replace("Engines/KlyxCoreC/src/sign.c",
                 SIGN_C_COPY_PROVISION_OLD, SIGN_C_COPY_PROVISION_NEW,
                 "copy_provision keeps embedded profile when provision is NULL")]))

    actions.append(("sign.c NULL profile",) + tuple(
        [replace("Engines/KlyxCoreC/src/sign.c",
                 SIGN_C_HEAD_OLD, SIGN_C_HEAD_NEW,
                 "sayo_sign_app accepts NULL provisioning profile")]))

    # A single explicit profile must not opt the user into stripping bundles.
    # Reject before editing Info.plist; only explicit options may delete them.
    sign = "Engines/KlyxCoreC/src/sign.c"
    for old, new, reason in [
        ('    if (progress) progress(pctx, 0.2, "prepare");',
         '''    if (!wildcard) {
        char child[4096];
        const char *names[] = { "PlugIns", "Extensions", "Watch" };
        for (size_t i = 0; i < 3; i++) {
            path_join(child, sizeof child, app, names[i]);
            if (is_dir(child) && !(i == 2 ? o->remove_watch : o->remove_plugins)) {
                pl_free(ents);
                sayo_set_error("explicit profile cannot provision nested %s; no bundles removed", names[i]);
                return -1;
            }
        }
    }
    if (progress) progress(pctx, 0.2, "prepare");''', "refuse implicit removal"),
        ("if (o->remove_plugins || (!wildcard && is_dir(pp)))", "if (o->remove_plugins)", "require explicit PlugIns removal"),
        ("if (o->remove_watch || !wildcard)", "if (o->remove_watch)", "require explicit Watch removal"),
        (
            "        if (extra && extra->type == PL_DICT) {\n"
            "            for (size_t i = 0; i < extra->count; i++) pl_set(ents, extra->items[i]->key, pl_clone(extra->items[i]));\n"
            "        }",
            "        if (extra && extra->type == PL_DICT) {\n"
            "            for (size_t i = 0; i < extra->count; i++) {\n"
            "                pl_node *item = extra->items[i];\n"
            "                if (item->key && strcmp(item->key, \"com.apple.security.application-groups\") == 0\n"
            "                    && item->type == PL_ARRAY && item->count == 0) {\n"
            "                    pl_remove(ents, item->key);\n"
            "                } else {\n"
            "                    pl_set(ents, item->key, pl_clone(item));\n"
            "                }\n"
            "            }\n"
            "        }",
            "allow empty application-groups override to strip App Groups entitlement",
        ),
    ]:
        actions.append((reason, replace(sign, old, new, reason)))

    actions.append(("sign.c sayo_sign_macho_file",) + tuple(
        [replace("Engines/KlyxCoreC/src/sign.c",
                 SIGN_C_SIGN_IPA_ANCHOR, SIGN_C_MACHO_FILE_NEW,
                 "sayo_sign_macho_file loose Mach-O entry point")]))

    actions.append(("macho.c adhoc chain",) + tuple(
        [replace("Engines/KlyxCoreC/src/macho.c",
                 MACHO_C_CHAIN_OLD, MACHO_C_CHAIN_NEW,
                 "macho_sign ad-hoc: no CMS reservation")]))

    actions.append(("macho.c adhoc cms call",) + tuple(
        [replace("Engines/KlyxCoreC/src/macho.c",
                 MACHO_C_CMS_OLD, MACHO_C_CMS_NEW,
                 "macho_sign ad-hoc: skip cms_sign")]))

    actions.append(("macho.c adhoc real_len",) + tuple(
        [replace("Engines/KlyxCoreC/src/macho.c",
                 MACHO_C_REALLEN_OLD, MACHO_C_REALLEN_NEW,
                 "macho_sign ad-hoc: real_len without CMS")]))

    actions.append(("macho.c adhoc blob",) + tuple(
        [replace("Engines/KlyxCoreC/src/macho.c",
                 MACHO_C_BLOB_OLD, MACHO_C_BLOB_NEW,
                 "macho_sign ad-hoc: omit CMS blob")]))

    actions.append(("macho.c adhoc index",) + tuple(
        [replace("Engines/KlyxCoreC/src/macho.c",
                 MACHO_C_INDEX_OLD, MACHO_C_INDEX_NEW,
                 "macho_sign ad-hoc: omit CMS index entry")]))

    actions.append(("sayo.h declare",) + tuple(
        [replace("Engines/KlyxCoreC/include/sayo.h",
                 SAYO_H_OLD, SAYO_H_NEW,
                 "declare sayo_sign_macho_file")]))

    actions.extend(credential_patches.apply(replace))

    # Persist feed checksums in the signer's existing source model so a process
    # restart does not erase the integrity metadata needed by the unified catalog.
    models = "Engines/KlyxSignerUI/Sources/Models.swift"
    actions.append(("persist repository checksum", replace(
        models,
        """    var downloadURL: String
    var size: Int64""",
        """    var downloadURL: String
    var sha256: String? = nil
    var size: Int64""",
        "persist optional repo app SHA-256 without breaking older state files")))

    services = "Engines/KlyxSignerUI/Sources/Services.swift"
    actions.append(("parse legacy repository checksum", replace(
        services,
        """            var size = int(latest, ["size"])
            if size == 0 { size = int(a, ["size"]) }""",
        """            var size = int(latest, ["size"])
            if size == 0 { size = int(a, ["size"]) }
            let versionSHA = str(latest, ["sha256", "sha256sum", "hash"])
            let sha256 = versionSHA.isEmpty ? str(a, ["sha256", "sha256sum", "hash"]) : versionSHA""",
        "read checksum from the selected repository version")))
    actions.append(("persist legacy repository checksum", replace(
        services,
        "                                version: version, date: date, downloadURL: download, size: size,",
        "                                version: version, date: date, downloadURL: download, sha256: sha256, size: size,",
        "save the selected repository version's checksum")))

    # Route LiveContainer's legacy signing accessors through the host shim's
    # device-only Keychain record, never through the app-group defaults suite.
    lcutils_header = "Engines/KlyxSandbox/LiveContainerSwiftUI/Utilities/LCUtils.h"
    actions.append(("LCUtils declare secure credential importer", replace(
        lcutils_header,
        "+ (NSData *)certificateData;",
        "+ (NSData *)certificateData;\n+ (BOOL)setCertificateData:(nullable NSData *)data password:(nullable NSString *)password;",
        "expose the secure credential importer to the legacy Swift settings view")))

    lcutils = "Engines/KlyxSandbox/LiveContainerSwiftUI/Utilities/LCUtils.m"
    actions.append(("LCUtils secure credential importer", replace(
        lcutils,
        '''+ (void)setCertificatePassword:(NSString *)certPassword {
    [ZSigner setCertificatePassword:certPassword];
}''',
        '''+ (BOOL)setCertificateData:(NSData *)data password:(NSString *)password {
    return [ZSigner setCertificateData:data password:password];
}

+ (void)setCertificatePassword:(NSString *)certPassword {
    [ZSigner setCertificatePassword:certPassword];
}''',
        "write imported engine credentials to the device-only Keychain")))
    actions.append(("LCUtils import Keychain credential adapter", replace(
        lcutils,
        '''#import "LCUtils.h"
#import "../../LiveContainer/LCSharedUtils.h"''',
        '''#import "LCUtils.h"
#import "KlyxSignerShim.h"
#import "../../LiveContainer/LCSharedUtils.h"''',
        "expose device-only signing credential accessors to LCUtils")))
    actions.append(("LCUtils Keychain certificate reads", replace(
        lcutils,
        '''+ (NSData *)certificateData {
    NSUserDefaults* nud = [[NSUserDefaults alloc] initWithSuiteName:[LCSharedUtils appGroupID]];
    if(!nud) {
        nud = NSUserDefaults.standardUserDefaults;
    }
    return [nud objectForKey:@"LCCertificateData"];
}''',
        '''+ (NSData *)certificateData {
    return [ZSigner certificateData];
}''',
        "read signing certificate bytes from the device-only Keychain")))
    actions.append(("LCUtils Keychain password writes", replace(
        lcutils,
        '''+ (void)setCertificatePassword:(NSString *)certPassword {
    [NSUserDefaults.standardUserDefaults setObject:certPassword forKey:@"LCCertificatePassword"];
    [[[NSUserDefaults alloc] initWithSuiteName:[LCSharedUtils appGroupID]] setObject:certPassword forKey:@"LCCertificatePassword"];
}''',
        '''+ (void)setCertificatePassword:(NSString *)certPassword {
    [ZSigner setCertificatePassword:certPassword];
}''',
        "store engine password changes in the device-only Keychain")))

    lcshared = "Engines/KlyxSandbox/LiveContainer/LCSharedUtils.m"
    lcsettings = "Engines/KlyxSandbox/LiveContainerSwiftUI/Views/Settings/LCSettingsView.swift"
    actions.append(("LCSettingsView import .p12 credentials into Keychain", replace(
        lcsettings,
        '''        LCUtils.appGroupUserDefault.set(certificateData, forKey: "LCCertificateData")
        LCUtils.appGroupUserDefault.set(certificatePassword, forKey: "LCCertificatePassword")''',
        '''        guard LCUtils.setCertificateData(certificateData, password: certificatePassword) else {
            errorInfo = "The signing identity could not be saved to the device-only Keychain."
            errorShow = true
            return
        }
        LCUtils.appGroupUserDefault.removeObject(forKey: "LCCertificateData")
        LCUtils.appGroupUserDefault.removeObject(forKey: "LCCertificatePassword")
        UserDefaults.standard.removeObject(forKey: "LCCertificateData")
        UserDefaults.standard.removeObject(forKey: "LCCertificatePassword")''',
        "store imported signing identity securely and remove its legacy defaults copies")))
    actions.append(("LCSettingsView callback credentials into Keychain", replace(
        lcsettings,
        '''        LCUtils.appGroupUserDefault.set(certificateData, forKey: "LCCertificateData")
        LCUtils.appGroupUserDefault.set(password, forKey: "LCCertificatePassword")''',
        '''        guard LCUtils.setCertificateData(certificateData, password: password) else {
            errorInfo = "The signing identity could not be saved to the device-only Keychain."
            errorShow = true
            certificateDataFound = LCSharedUtils.certificatePassword() != nil
            return
        }
        LCUtils.appGroupUserDefault.removeObject(forKey: "LCCertificateData")
        LCUtils.appGroupUserDefault.removeObject(forKey: "LCCertificatePassword")
        UserDefaults.standard.removeObject(forKey: "LCCertificateData")
        UserDefaults.standard.removeObject(forKey: "LCCertificatePassword")''',
        "securely store callback credentials and clear the old defaults mirror")))
    actions.append(("LCSettingsView remove secure engine credentials", replace(
        lcsettings,
        '''        LCUtils.appGroupUserDefault.set(nil, forKey: "LCCertificateData")
        LCUtils.appGroupUserDefault.set(nil, forKey: "LCCertificatePassword")
        LCUtils.appGroupUserDefault.set(nil, forKey: "LCCertificateUpdateDate")''',
        '''        guard LCUtils.setCertificateData(nil, password: nil) else {
            errorInfo = "The signing identity could not be cleared from the device-only Keychain."
            errorShow = true
            return
        }
        LCUtils.appGroupUserDefault.removeObject(forKey: "LCCertificateData")
        LCUtils.appGroupUserDefault.removeObject(forKey: "LCCertificatePassword")
        UserDefaults.standard.removeObject(forKey: "LCCertificateData")
        UserDefaults.standard.removeObject(forKey: "LCCertificatePassword")
        LCUtils.appGroupUserDefault.removeObject(forKey: "LCCertificateUpdateDate")''',
        "clear signing credentials from Keychain and remove pre-Keychain defaults copies")))

    actions.append(("LCSharedUtils import Keychain credential adapter", replace(
        lcshared,
        '''#import "LCSharedUtils.h"
#import "FoundationPrivate.h"''',
        '''#import "LCSharedUtils.h"
#import "KlyxSignerShim.h"
#import "FoundationPrivate.h"''',
        "expose device-only signing credential accessors to LCSharedUtils")))
    actions.append(("LCSharedUtils Keychain password reads", replace(
        lcshared,
        '''+ (NSString *)certificatePassword {
    NSUserDefaults* nud = NSUserDefaults.lcSharedDefaults ?: NSUserDefaults.standardUserDefaults;
    return [nud objectForKey:@"LCCertificatePassword"];
}''',
        '''+ (NSString *)certificatePassword {
    return [ZSigner certificatePassword];
}''',
        "read engine password from the device-only Keychain")))

    # UIApplication.open returns a Bool. A false result is not an OTA request.
    installer = "Engines/KlyxSignerUI/Sources/Installer.swift"
    actions.append(("report refused OTA requests", replace(installer,
        'else { return false }\n        await UIApplication.shared.open(u)\n        return false',
        'else { throw SayoError("Cannot construct the install URL") }\n        guard await UIApplication.shared.open(u) else { throw SayoError("iOS refused the install request") }\n        return false',
        "distinguish OTA dispatch failure from user confirmation")))

    # Optional Codable fields preserve existing library records. On new records
    # delivery and reminders use the actual profile, not a guessed account tier.
    src = "Engines/KlyxSignerUI/Sources/"
    for name, old, new in [
        ("Models.swift", "    var viaAppleID: Bool? = nil", """    var viaAppleID: Bool? = nil
    var certificateID: UUID? = nil
    var localProvision: Bool? = nil
    var validUntil: Date? = nil"""),
        ("AppState.swift", "        let profileData = profile", """        let profileData = profile
        let actualProfile = SayoCore.profilePlist(profile)
        let localProvision = actualProfile?["LocalProvision"] as? Bool
        let validUntil = (actualProfile?["ExpirationDate"] as? Date).map { min($0, ident.details.notAfter) }"""),
        ("AppState.swift", "                                 container: container ? true : nil)", """                                 certificateID: c.id, localProvision: localProvision, validUntil: validUntil,
                                 container: container ? true : nil)"""),
        ("AppState.swift", "let fire = app.signedAt.addingTimeInterval(6 * 24 * 3600).timeIntervalSinceNow",
         "guard let expiry = app.validUntil else { return }\n            let fire = expiry.addingTimeInterval(-24 * 3600).timeIntervalSinceNow"),
        ("Installer.swift", "    /// Whether this app goes through the pairing tunnel", """    // Host adapter: library re-installs must use the same probe and serialization as routed installs.
    @MainActor static var pairedDelivery: ((URL, @escaping (Int, String) -> Void) async throws -> Void)?

    /// Whether this app goes through the pairing tunnel"""),
        ("Installer.swift", "        switch state.settings.installMethod {", """        if app.localProvision == true { return true }
        switch state.settings.installMethod {"""),
        ("Installer.swift", "        if usesPairing(app, state: state) {", """        if let expiry = app.validUntil, expiry <= Date() { throw SayoError("The signed profile or certificate has expired.") }
        if usesPairing(app, state: state) {"""),
        ("Installer.swift", "            try await DeviceLink.install(ipa: state.ipaURL(app), address: state.settings.tunnelAddress, port: 49152)",
         "            guard let pairedDelivery else { throw SayoError(\"The device installer is unavailable\") }\n            try await pairedDelivery(state.ipaURL(app))"),
    ]:
        actions.append((name + " profile-aware delivery", replace(src + name, old, new, "profile-aware delivery")))

    actions.append(("LCUtils.m loadStore",) + tuple(
        [replace("Engines/KlyxSandbox/LiveContainerSwiftUI/Utilities/LCUtils.m",
                 LCUTILS_LOAD_OLD, LCUTILS_LOAD_NEW,
                 "loadStoreFrameworksWithError2 accepts statically linked ZSigner")]))

    # Blanket replace inside LCUtils.m only: four checked-before-written locals.
    lcutils = os.path.join(ROOT, "Engines/KlyxSandbox/LiveContainerSwiftUI/Utilities/LCUtils.m")
    with open(lcutils, encoding="utf-8") as fh:
        text = fh.read()
    n = text.count(LCUTILS_ERROR_OLD)
    if n:
        with open(lcutils, "w", encoding="utf-8") as fh:
            fh.write(text.replace(LCUTILS_ERROR_OLD, LCUTILS_ERROR_NEW))
        actions.append(("LCUtils.m NSError init", f"patched ({n} locals)"))
    else:
        actions.append(("LCUtils.m NSError init", "ok"))

    actions.append(("LCBootstrap.m ui tail",) + tuple(
        [replace("Engines/KlyxSandbox/LiveContainer/LCBootstrap.m",
                 LCBOOT_TAIL_OLD, LCBOOT_TAIL_NEW,
                 "LiveContainerMain returns to the host when no UI framework exists")]))

    for old, new, why in [
        (ZIP_LIMITS_OLD, ZIP_LIMITS_NEW, "define bounded IPA extraction limits"),
        (ZIP_SAFE_NAME_OLD, ZIP_SAFE_NAME_NEW, "reject unsafe ZIP path components"),
        (ZIP_FSIZE_OLD, ZIP_FSIZE_NEW, "bound ZIP input file size"),
        (ZIP_TAIL_ALLOC_OLD, ZIP_TAIL_ALLOC_NEW, "handle ZIP tail allocation failure"),
        (ZIP_EOCD_OLD, ZIP_EOCD_NEW, "reject malformed and multi-disk ZIP records"),
        (ZIP_BOUNDS_OLD, ZIP_BOUNDS_NEW, "bound ZIP central-directory allocation"),
        (ZIP_OUTPUT_ALLOC_OLD, ZIP_OUTPUT_ALLOC_NEW, "check extraction directory and buffer allocation"),
        (ZIP_COUNTERS_OLD, ZIP_COUNTERS_NEW, "track expanded ZIP byte totals"),
        (ZIP_NAME_SIZE_OLD, ZIP_NAME_SIZE_NEW, "reject invalid or truncated ZIP paths"),
        (ZIP_EXTRA_OLD, ZIP_EXTRA_NEW, "bounds-check ZIP64 extra fields"),
        (ZIP_ENTRY_GUARDS_OLD, ZIP_ENTRY_GUARDS_NEW, "reject unsafe entries and expansion bombs"),
        (ZIP_DIR_GUARD_OLD, ZIP_DIR_GUARD_NEW, "validate directory entries and initialize checksums"),
        (ZIP_LINK_SETUP_OLD, ZIP_LINK_SETUP_NEW, "remove symlink extraction support"),
        (ZIP_STORED_OLD, ZIP_STORED_NEW, "bound stored ZIP output and verify CRC inputs"),
        (ZIP_INFLATE_INIT_OLD, ZIP_INFLATE_INIT_NEW, "check deflate initialization"),
        (ZIP_DEFLATE_OLD, ZIP_DEFLATE_NEW, "bound deflate output and reject trailing data"),
        (ZIP_LINK_FINISH_OLD, ZIP_LINK_FINISH_NEW, "verify actual ZIP sizes and CRCs"),
    ]:
        actions.append(("zip.c IPA safety", replace(
            "Engines/KlyxCoreC/src/zip.c", old, new, why)))

    for old, new, why in [
        (UNARCHIVE_HELPER_OLD, UNARCHIVE_HELPER_NEW, "add bounded path validation for libarchive imports"),
        (UNARCHIVE_FLAGS_OLD, UNARCHIVE_FLAGS_NEW, "enable libarchive secure extraction flags"),
        (UNARCHIVE_FIRST_PASS_OLD, UNARCHIVE_FIRST_PASS_NEW, "preflight libarchive entry types and total size"),
        (UNARCHIVE_COPY_OLD, UNARCHIVE_COPY_NEW, "track libarchive extraction byte limits"),
        (UNARCHIVE_COPY_BLOCK_OLD, UNARCHIVE_COPY_BLOCK_NEW, "bound actual libarchive block offsets and sizes"),
        (UNARCHIVE_SECOND_PASS_OLD, UNARCHIVE_SECOND_PASS_NEW, "revalidate entries during libarchive extraction"),
        (UNARCHIVE_WRITE_OLD, UNARCHIVE_WRITE_NEW, "propagate libarchive write and copy failures"),
        (UNARCHIVE_LIMIT_ERROR_OLD, UNARCHIVE_LIMIT_ERROR_NEW, "record libarchive output-limit diagnostic"),
        (UNARCHIVE_STRING_PATH_OLD, UNARCHIVE_STRING_PATH_NEW, "reject invalid UTF-8 archive paths"),
        (UNARCHIVE_FAILURE_RETURN_OLD, UNARCHIVE_FAILURE_RETURN_NEW, "return libarchive extraction failures to callers"),
    ]:
        actions.append(("unarchive.m IPA safety", replace(
            "Engines/KlyxSandbox/LiveContainerSwiftUI/Utilities/unarchive.m", old, new, why)))

    for rel, result in apply_archive_collision_patches():
        actions.append(("archive path uniqueness", result))

    unarchive_path = os.path.join(ROOT, "Engines/KlyxSandbox/LiveContainerSwiftUI/Utilities/unarchive.m")
    with open(unarchive_path, encoding="utf-8") as fh:
        unarchive_text = fh.read()
    for old_api, new_api in [
        (UNARCHIVE_FORMAT_OLD, UNARCHIVE_FORMAT_NEW),
        (UNARCHIVE_FILTER_OLD, UNARCHIVE_FILTER_NEW),
    ]:
        old_count = unarchive_text.count(old_api)
        new_count = unarchive_text.count(new_api)
        if old_count == 2:
            unarchive_text = unarchive_text.replace(old_api, new_api)
        elif old_count != 0 or new_count != 2:
            raise PatchFailure(f"unarchive.m: expected two {old_api} call sites")
    with open(unarchive_path, "w", encoding="utf-8") as fh:
        fh.write(unarchive_text)
    actions.append(("unarchive.m format", "zip-only; no outer filters"))

    for row in actions:
        print(f"{row[1]:<10} {row[0]}")
    return 0


if __name__ == "__main__":
    try:
        sys.exit(main())
    except PatchFailure as exc:
        print(f"error: {exc}", file=sys.stderr)
        sys.exit(1)
