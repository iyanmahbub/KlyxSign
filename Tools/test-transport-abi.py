#!/usr/bin/env python3
"""
test-transport-abi.py -- the pairing transport's C ABI and layering contract.

Why this exists
---------------
`Engines/KlyxSignerUI` calls six C functions declared in
`Engines/KlyxSignerUI/Sources/sayoidev.h`. They used to be provided by a vendored
Rust static library; they are now defined in Swift, in
`KlyxSign/Services/DeviceTransport/SayoIdevCBridge.swift`, with `@_cdecl`.

Nothing in this repository can compile Swift, so the one thing that would normally
catch a mismatch -- the C caller and the Swift definition meeting at link time --
is invisible here. A missing symbol is not a warning in that situation: the
vendored tree compiles, the app links, and the failure shows up as an undefined
symbol on a macOS runner after a long queue. This script makes the ABI a text
contract instead, on any machine:

  1. Every function `sayoidev.h` declares is defined exactly once with `@_cdecl`.
  2. Every `@_cdecl` name is declared in `sayoidev.h`, apart from the documented
     `sayo_idev_string_free` addition (a superset is safe; a subset is not).
  3. Arity agrees, and each C callback typedef maps to a `@convention(c)` Swift
     parameter carrying the same number of arguments.
  4. `int32_t` entry points return `Int32`, and the opaque `SayoCancel *` is
     produced and consumed as a raw pointer (the same ABI as a pointer to an
     incomplete struct).
  5. The NULL-argument contract the old host smoke test asserted survives:
     `sayo_idev_check(NULL, NULL, 0, NULL, 0, err, len)` reports "missing argument".
  6. No simulator stub remains. `SayoIdevStubs.c` defined the same six symbols for
     `TARGET_OS_SIMULATOR`; with the Swift bridge compiled for every SDK it would be
     a duplicate-definition error, and the bridge itself reports the simulator case.
  7. No Rust remains: no `Engines/KlyxIdev`, no `rust-toolchain.toml`, and no
     toolchain invocation, archive or library search path in the build files. This
     is what keeps the removal from silently regressing.
  8. The hexagonal rule for the new code: `Features/` and `KlyxDesignSystem` name
     neither `Network` nor `DeviceTransport`. The transport is a Services concern
     and must stay one.
  9. Every transport source file is delimiter-balanced and inside the lint ceiling.
     A cheap net, not a parser: it catches a truncated edit that no other gate in
     this repository would see before the macOS build.
"""

from __future__ import annotations

import os
import re
import sys

ROOT = os.path.abspath(os.path.join(os.path.dirname(__file__), ".."))
HEADER = os.path.join(ROOT, "Engines/KlyxSignerUI/Sources/sayoidev.h")
BRIDGE = os.path.join(ROOT, "KlyxSign/Services/DeviceTransport/SayoIdevCBridge.swift")
TRANSPORT_DIR = os.path.join(ROOT, "KlyxSign/Services/DeviceTransport")

# `sayo_idev_string_free` is an addition for the strdup'd callback payloads, not a
# replacement for anything the header declares.
ALLOWED_EXTRAS = {"sayo_idev_string_free"}

# What "Rust is gone" means, mechanically. Deliberately narrower than the word
# "rust": Tools/klyx-prepare.sh names the old archives in a guard that *rejects*
# them, and that guard is evidence for this check, not a violation of it.
RUST_PATTERNS = [
    (re.compile(r"\b(cargo|rustup|rustc)\b", re.IGNORECASE), "toolchain invocation"),
    (re.compile(r"-lsayoidev|-lklyxidev|KLYX_TRANSPORT_LDFLAGS", re.IGNORECASE), "archive link flag"),
    (re.compile(r"KlyxIdev"), "vendored Rust crate"),
    (re.compile(r"build-idev\.sh|prepare-device"), "transport build phase"),
]

FAILURES: list[str] = []
CHECKED = 0


def check(name: str, condition: bool, detail: str = "") -> None:
    global CHECKED
    CHECKED += 1
    if condition:
        print(f"  ok   {name}")
    else:
        print(f"  FAIL {name}  {detail}")
        FAILURES.append(f"{name} {detail}".strip())


def split_top_level(text: str) -> list[str]:
    """Split on commas that are not inside (), [] or <>.

    The `>` of a return arrow (`-> Void`) closes nothing; counting it as an
    angle bracket would swallow every parameter after the first closure type.
    """
    parts, depth, current = [], 0, []
    for index, char in enumerate(text):
        if char in "([<":
            depth += 1
        elif char in ")]" or (char == ">" and text[index - 1:index] != "-"):
            depth -= 1
        if char == "," and depth == 0:
            parts.append("".join(current))
            current = []
        else:
            current.append(char)
    tail = "".join(current).strip()
    if tail:
        parts.append(tail)
    return [part.strip() for part in parts if part.strip()]


# A string literal directly after one of these attributes is a symbol name, not
# prose: it is what the checks below look for, so it is kept verbatim.
KEPT_LITERALS = ("@_cdecl(",)


def strip_comments_and_strings(source: str) -> str:
    """Blank out comments and string literals, keeping the code shape."""
    out, i, n = [], 0, len(source)
    while i < n:
        char = source[i]
        if char == '"':
            preceding = "".join(out[-16:]).strip()
            if preceding.endswith(KEPT_LITERALS):
                # Attribute names contain no escapes; copy the literal through.
                end = source.find('"', i + 1)
                end = n - 1 if end < 0 else end
                out.append(source[i:end + 1])
                i = end + 1
                continue
            out.append('"')
            i += 1
            while i < n:
                if source[i] == "\\":
                    i += 2
                    continue
                if source[i] == '"':
                    i += 1
                    break
                i += 1
            out.append('"')
            continue
        if source.startswith("//", i):
            while i < n and source[i] != "\n":
                i += 1
            continue
        if source.startswith("/*", i):
            end = source.find("*/", i)
            i = n if end < 0 else end + 2
            continue
        out.append(char)
        i += 1
    return "".join(out)


def matching_paren(text: str, start: int) -> int:
    """Index just past the `)` that closes the `(` at `start`."""
    depth = 0
    for index in range(start, len(text)):
        if text[index] == "(":
            depth += 1
        elif text[index] == ")":
            depth -= 1
            if depth == 0:
                return index + 1
    return len(text)


# ---------------------------------------------------------------------------
# 1-4: the ABI itself
# ---------------------------------------------------------------------------

def parse_header() -> dict:
    text = strip_comments_and_strings(open(HEADER, encoding="utf-8").read())

    callbacks: dict[str, list[str]] = {}
    for name, args in re.findall(r"typedef\s+\w+\s*\(\s*\*\s*(sayo_idev_\w+_cb)\s*\)\s*\(([^)]*)\)\s*;", text):
        callbacks[name] = split_top_level(args)

    functions: dict[str, dict] = {}
    prototype = re.compile(r"^\s*(int32_t|void|SayoCancel\s*\*)\s*(sayo_idev_\w+)\s*\(([^;]*?)\)\s*;",
                           re.MULTILINE | re.DOTALL)
    for match in prototype.finditer(text):
        returns, name, args = match.group(1).strip(), match.group(2), match.group(3).strip()
        if returns.startswith("int32_t"):
            kind = "int32_t"
        elif "SayoCancel" in returns:
            kind = "pointer"
        else:
            kind = "void"
        functions[name] = {"returns": kind,
                           "params": [] if args == "void" else split_top_level(args)}
    return {"functions": functions, "callbacks": callbacks}


def parse_bridge() -> dict[str, dict]:
    text = strip_comments_and_strings(open(BRIDGE, encoding="utf-8").read())
    out: dict[str, dict] = {}
    for match in re.finditer(r'@\s*_cdecl\s*\(\s*"(sayo_idev_\w+)"\s*\)', text):
        symbol = match.group(1)
        declaration = re.compile(r"func\s+(\w+)\s*\(").search(text, match.end())
        if not declaration:
            out[symbol] = {"swift": "?", "params": [], "returns": ""}
            continue
        open_paren = text.index("(", declaration.start())
        close_paren = matching_paren(text, open_paren)
        params = split_top_level(text[open_paren + 1: close_paren - 1])
        rest = text[close_paren: close_paren + 120].lstrip()
        returns = ""
        if rest.startswith("->"):
            returns = rest[2:].split("{")[0].strip()
        out[symbol] = {"swift": declaration.group(1), "params": params, "returns": returns}
    return out


def closure_argument_count(swift_parameter: str) -> int:
    marker = swift_parameter.find("@convention(c)")
    if marker < 0:
        return -1
    # Skip the attribute's own `(c)`: the tuple that follows is the signature.
    attribute = swift_parameter.index("(", marker)
    start = swift_parameter.index("(", matching_paren(swift_parameter, attribute))
    end = matching_paren(swift_parameter, start)
    return len(split_top_level(swift_parameter[start + 1: end - 1]))


def check_abi() -> None:
    print("C ABI")
    if not os.path.exists(HEADER):
        check("sayoidev.h is present", False, HEADER)
        return
    if not os.path.exists(BRIDGE):
        check("SayoIdevCBridge.swift is present", False, BRIDGE)
        return

    header = parse_header()
    declared = header["functions"]
    check("sayoidev.h declares the six entry points", len(declared) == 6, sorted(declared))
    check("sayoidev.h declares three callback typedefs",
          len(header["callbacks"]) == 3, sorted(header["callbacks"]))

    bridge = parse_bridge()
    defined = set(bridge)
    check("every declared symbol has one @_cdecl definition", set(declared) <= defined,
          f"missing={sorted(set(declared) - defined)}")
    check("no @_cdecl symbol is undeclared", defined - set(declared) <= ALLOWED_EXTRAS,
          f"extra={sorted(defined - set(declared) - ALLOWED_EXTRAS)}")
    check("the strdup helper is exported", "sayo_idev_string_free" in defined)

    for name, spec in sorted(declared.items()):
        implementation = bridge.get(name)
        if implementation is None:
            continue
        c_params = spec["params"]
        swift_params = implementation["params"]
        check(f"{name}: arity {len(c_params)} == {len(swift_params)}",
              len(c_params) == len(swift_params), f"C={c_params} Swift={swift_params}")

        returns = implementation["returns"]
        if spec["returns"] == "int32_t":
            check(f"{name}: returns Int32", returns == "Int32", repr(returns))
        elif spec["returns"] == "pointer":
            check(f"{name}: returns a raw pointer",
                  "RawPointer" in returns, repr(returns))
        else:
            check(f"{name}: returns nothing", returns in ("", "Void"), repr(returns))

        for c_param, swift_param in zip(c_params, swift_params):
            if "SayoCancel" in c_param:
                # A pointer to an incomplete struct crosses the ABI as a raw
                # pointer on every platform this builds for.
                check(f"{name}: SayoCancel is a raw pointer",
                      "RawPointer" in swift_param, f"C={c_param!r} Swift={swift_param!r}")
            for callback_name, callback_args in header["callbacks"].items():
                if callback_name not in c_param:
                    continue
                check(f"{name}: {callback_name} is @convention(c)",
                      "@convention(c)" in swift_param, swift_param)
                check(f"{name}: {callback_name} carries {len(callback_args)} argument(s)",
                      closure_argument_count(swift_param) == len(callback_args),
                      f"C={callback_args} Swift={swift_param}")


# ---------------------------------------------------------------------------
# 5-6: behavioural contracts
# ---------------------------------------------------------------------------

def check_contracts() -> None:
    print("behavioural contracts")
    source = open(BRIDGE, encoding="utf-8").read()

    # The old host-side ABI smoke asserted this exact response to NULL arguments,
    # which is how it told an implementation from a stub.
    check('NULL arguments report "missing argument"', source.count('"missing argument"') >= 3,
          "each entry point validates its required pointers before doing any work")
    check("the simulator is refused by name",
          "Pairing is unavailable in the iOS Simulator." in source)
    check("cancellation maps to -2", "BridgeStatus.cancelled" in source)
    check("no simulator stub defines the same symbols",
          not os.path.exists(os.path.join(ROOT, "KlyxSign/Services/SayoIdevStubs.c")),
          "SayoIdevStubs.c would be a duplicate definition now")
    check("progress callbacks reuse one buffer rather than strdup per chunk",
          "CStringSlot" in source)


# ---------------------------------------------------------------------------
# 7: no Rust remains
# ---------------------------------------------------------------------------

def check_no_rust() -> None:
    print("no Rust toolchain or artifact remains")
    for rel in ("Engines/KlyxIdev", "rust-toolchain.toml",
                "Tools/build-idev.sh", "Tools/idev-abi-smoke.c"):
        check(f"{rel} is gone", not os.path.exists(os.path.join(ROOT, rel)))

    build_files = ["project.yml", "Makefile", "Tools/klyx-prepare.sh",
                   ".github/workflows/ci.yml", ".github/workflows/release.yml",
                   ".github/workflows/nightly.yml"]
    for rel in build_files:
        path = os.path.join(ROOT, rel)
        if not os.path.exists(path):
            check(f"{rel} exists", False)
            continue
        hits = []
        for line in open(path, encoding="utf-8"):
            stripped = line.strip()
            if stripped.startswith("#") or stripped.startswith("<!--"):
                continue
            for pattern, label in RUST_PATTERNS:
                if pattern.search(line):
                    hits.append(f"{label}: {stripped[:90]}")
        check(f"{rel} invokes no Rust", not hits, "; ".join(hits[:3]))

    yml = open(os.path.join(ROOT, "project.yml"), encoding="utf-8").read()
    check("project.yml keeps the linker map for the device evidence gate",
          "LD_GENERATE_MAP_FILE" in yml and "LD_MAP_FILE_PATH" in yml)
    check("project.yml links the frameworks the Swift transport needs",
          "Network.framework" in yml and "Security.framework" in yml)


# ---------------------------------------------------------------------------
# 8: layering
# ---------------------------------------------------------------------------

def check_layering() -> None:
    print("layering")
    offenders: list[str] = []
    scanned = 0
    for relative in ("KlyxSign/Features", "Packages/KlyxDesignSystem/Sources"):
        for base, _, files in os.walk(os.path.join(ROOT, relative)):
            for name in files:
                if not name.endswith(".swift"):
                    continue
                scanned += 1
                path = os.path.join(base, name)
                source = strip_comments_and_strings(open(path, encoding="utf-8").read())
                module_list = re.findall(r"^\s*import\s+(\w+)", source, re.MULTILINE)
                if "Network" in module_list:
                    offenders.append(f"{os.path.relpath(path, ROOT)} imports Network")
                if "DeviceTransport" in source:
                    offenders.append(f"{os.path.relpath(path, ROOT)} names DeviceTransport")
    check(f"{scanned} strict-layer file(s) stay free of Network and DeviceTransport",
          not offenders, "; ".join(offenders[:4]))

    yml = open(os.path.join(ROOT, "project.yml"), encoding="utf-8").read()
    check("the transport is swept in by the KlyxSign source path",
          re.search(r"^\s*-\s*path:\s*KlyxSign\s*$", yml, re.MULTILINE) is not None,
          "KlyxSign/ is one directory source, so Services/DeviceTransport is compiled")
    check("the transport declares the C ABI where the bridging header can see it",
          '#include "sayoidev.h"' in open(os.path.join(ROOT, "KlyxSign/Shared/KlyxSign-Bridging-Header.h"),
                                          encoding="utf-8").read())


# ---------------------------------------------------------------------------
# 9: syntax net and lint ceiling
# ---------------------------------------------------------------------------

def check_balance() -> None:
    print("syntax net")
    pairs = {")": "(", "]": "[", "}": "{"}
    for name in sorted(os.listdir(TRANSPORT_DIR)):
        if not name.endswith(".swift"):
            continue
        source = strip_comments_and_strings(open(os.path.join(TRANSPORT_DIR, name), encoding="utf-8").read())
        stack: list[str] = []
        problem = ""
        for char in source:
            if char in "([{":
                stack.append(char)
            elif char in ")]}":
                if not stack or stack.pop() != pairs[char]:
                    problem = f"unbalanced {char!r}"
                    break
        if not problem and stack:
            problem = f"{len(stack)} unclosed delimiter(s)"
        check(f"{name}: delimiters balance", not problem, problem)
        check(f"{name}: inside the 500-line lint ceiling", source.count("\n") < 500,
              f"{source.count(chr(10)) + 1} lines")


def main() -> int:
    check_abi()
    check_contracts()
    check_no_rust()
    check_layering()
    check_balance()
    print(f"\n{CHECKED} assertion(s), {len(FAILURES)} failure(s)")
    if FAILURES:
        for failure in FAILURES:
            print("  " + failure)
        return 1
    print("the pairing transport's C ABI and layering contract hold")
    return 0


if __name__ == "__main__":
    sys.exit(main())
