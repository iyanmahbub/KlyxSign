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

  LCBootstrap.m  The tail of LiveContainerMain() no longer asserts/crashes when
               LiveContainerSwiftUI.framework is absent: KlyxSign compiles the UI
               into the main binary, so control returns to the host entry point.

Run from klyx-prepare.sh; also runnable directly (`python3 Tools/klyx-engine-patches.py`).
"""

from __future__ import annotations

import os
import sys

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

    for row in actions:
        print(f"{row[1]:<10} {row[0]}")
    return 0


if __name__ == "__main__":
    try:
        sys.exit(main())
    except PatchFailure as exc:
        print(f"error: {exc}", file=sys.stderr)
        sys.exit(1)
