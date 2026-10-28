#!/usr/bin/env bash
# Sweep ALL tu/**/*.cpp files in halo-3-reloaded through tools/ms-macho-compile.sh
# in parallel (xargs -P16), verifying Mach-O 64-bit x86_64 object generation,
# printing exact pass/total/fail counts, elapsed seconds, and grouped error patterns.
set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"
WRAPPER="$REPO_ROOT/tools/ms-macho-compile.sh"
RELOADED_ROOT="${HALO3_RELOADED_ROOT:-/Users/ibm/projects/halo3/halo-3-reloaded}"

HALO3_DEFINES=(
    -D_M_PPC=1
    -D_M_PPCBE
    -D_XBOX
    -DXBOX
    -DNDEBUG
    -D_WIN32
    -D_Complex=_cplx_arg
    -D__stdcall=
    -D_stdcall=
    -D__forceinline=inline
    -D_STATIC_CPPLIB
    "-DPORT_XDK_CRT_INTRIN_H=\"$RELOADED_ROOT/port/sdk/xbox-api/include/intrin.h\""
    -DPORT_ZERO_XDK=1
    -DHALO3_64BIT=1
)

HALO3_FLAGS=(
    -O2
    -msse2
    -mfpmath=sse
    -fno-strict-aliasing
    -fwrapv
    -fno-delete-null-pointer-checks
    -ftrivial-auto-var-init=zero
    -fms-extensions
    -fms-compatibility
    -fms-compatibility-version=14
    -fno-builtin
    -nobuiltininc
    -U_M_X64
    -U_M_AMD64
    -U_M_IX86
    -U__x86_64__
    -U__i386__
    -U_X86_
    -U__SSE__
    -U__SSE2__
    -U__MMX__
    -Wno-everything
    -ferror-limit=0
    -fno-caret-diagnostics
    -fdiagnostics-show-option
    -fno-rtti
    -fno-exceptions
    -fmax-type-align=4
    -include "$RELOADED_ROOT/port/sdk/include/port_game_compat.h"
    -include "$RELOADED_ROOT/port/sdk/include/port_seh.h"
)

HALO3_INCLUDES=(
    "-I$RELOADED_ROOT/port/sdk/include"
    "-I$RELOADED_ROOT/include"
)
if [[ "$(uname -s)" != "Darwin" ]]; then
    HALO3_INCLUDES+=(-isystem "$RELOADED_ROOT/port/sdk/xdk-compat/include/xbox")
fi
HALO3_INCLUDES+=(
    -isystem "$RELOADED_ROOT/metadata/judge-inputs"
    -isystem "$RELOADED_ROOT/port/sdk/xbox-api/include"
)

if [[ "${1:-}" == "--worker" ]]; then
    out_dir="$2"
    rel="$3"
    src="$RELOADED_ROOT/$rel"
    safe_name="$(echo "$rel" | tr '/' '_')"
    obj="$out_dir/${safe_name%.cpp}.o"
    err_log="$out_dir/${safe_name%.cpp}.err"
    status_file="$out_dir/${safe_name%.cpp}.status"

    flags_line="$(grep -m1 '^// @flags' "$src" | tr -d '\r' || true)"
    unit_args=()
    if [[ "$flags_line" =~ [[:space:]]/TC([[:space:]]|$) ]]; then
        unit_args+=(-x c)
    fi
    if [[ "$flags_line" =~ [[:space:]]/J([[:space:]]|$) ]]; then
        unit_args+=(-funsigned-char)
    fi

    if "$WRAPPER" \
        ${unit_args[@]+"${unit_args[@]}"} \
        "${HALO3_DEFINES[@]}" \
        "${HALO3_FLAGS[@]}" \
        "${HALO3_INCLUDES[@]}" \
        -c "$src" \
        -o "$obj" 2>"$err_log"; then
        file_desc="$(file -b "$obj" 2>&1 || true)"
        if [[ "$file_desc" == *"Mach-O 64-bit object x86_64"* ]]; then
            rm -f "$err_log"
            printf 'PASS\t%s\n' "$rel" > "$status_file"
            exit 0
        else
            printf 'unexpected file(1) output: %s\n' "$file_desc" > "$err_log"
            printf 'FAIL\t%s\n' "$rel" > "$status_file"
            exit 0
        fi
    else
        printf 'FAIL\t%s\n' "$rel" > "$status_file"
        exit 0
    fi
fi

if [[ ! -x "$WRAPPER" ]]; then
    echo "ERROR: compiler wrapper not executable: $WRAPPER" >&2
    exit 2
fi
if [[ ! -d "$RELOADED_ROOT/tu" ]]; then
    echo "ERROR: halo-3-reloaded tu/ directory not found at $RELOADED_ROOT/tu" >&2
    exit 2
fi

OUT_DIR="$(mktemp -d)"
trap 'rm -rf "$OUT_DIR"' EXIT

JOBS="${HALO3_SWEEP_JOBS:-16}"
TU_LIST="$OUT_DIR/tu_list.txt"
(cd "$RELOADED_ROOT" && find tu -name '*.cpp' | sort) > "$TU_LIST"
total="$(wc -l < "$TU_LIST" | tr -d ' ')"

echo "=== halo-3-reloaded Full TU -> Mach-O Sweep ($total units, -P$JOBS) ==="
echo "Output dir: $OUT_DIR"

start_ts="$(python3 -c 'import time; print(time.monotonic())')"
xargs -P "$JOBS" -I {} "$0" --worker "$OUT_DIR" "{}" < "$TU_LIST"
end_ts="$(python3 -c 'import time; print(time.monotonic())')"

python3 - "$OUT_DIR" "$start_ts" "$end_ts" << 'PY'
import collections
import glob
import os
import re
import sys

out_dir = sys.argv[1]
elapsed = float(sys.argv[3]) - float(sys.argv[2])

passes = []
fails = []
for sf in sorted(glob.glob(os.path.join(out_dir, "*.status"))):
    with open(sf, "r", encoding="utf-8", errors="replace") as f:
        line = f.read().strip()
    if not line:
        continue
    status, rel = line.split("\t", 1)
    if status == "PASS":
        passes.append(rel)
    else:
        fails.append((rel, sf[:-7] + ".err"))

total = len(passes) + len(fails)
print(f"Elapsed: {elapsed:.2f}s")
print(f"Result: {len(passes)}/{total} passed, {len(fails)}/{total} failed")

if fails:
    patterns = collections.Counter()
    samples = {}
    for rel, err_path in fails:
        try:
            with open(err_path, "r", encoding="utf-8", errors="replace") as ef:
                lines = [l.rstrip() for l in ef if l.strip()]
        except OSError:
            lines = ["<missing err log>"]
        err_lines = [l for l in lines if "error:" in l or "fatal error:" in l]
        key_lines = err_lines[:1] if err_lines else lines[:1]
        raw_key = key_lines[0] if key_lines else "<empty error>"
        # Normalize file paths, line/col numbers, and quoted symbol names for grouping
        norm = re.sub(r"/[^\s:]+/unit_macho\.ll:\d+:\d+:", "<unit_macho.ll>:<line>:<col>:", raw_key)
        norm = re.sub(r"/Users/[^\s:]+:\d+:\d+:", "<src>:<line>:<col>:", norm)
        norm = re.sub(r"/Users/[^\s:]+", "<path>", norm)
        norm = re.sub(r"'[^']+'", "'<sym>'", norm)
        norm = re.sub(r'"[^"]+"', '"<str>"', norm)
        patterns[norm] += 1
        if norm not in samples:
            samples[norm] = (rel, raw_key, lines[:12])

    print("\n=== Top Grouped Error Patterns ===")
    for idx, (pat, count) in enumerate(patterns.most_common(20), 1):
        rel, raw_key, snippet = samples[pat]
        print(f"\n[{idx}] ({count} TUs) {pat}")
        print(f"    Sample TU: {rel}")
        print(f"    Raw line : {raw_key}")
        for sl in snippet[:6]:
            print(f"      | {sl}")

    print("\n=== Failed TUs (first 50) ===")
    for rel, _ in fails[:50]:
        print(f"  {rel}")
    if len(fails) > 50:
        print(f"  ... and {len(fails) - 50} more")

sys.exit(0 if len(fails) == 0 else 1)
PY
