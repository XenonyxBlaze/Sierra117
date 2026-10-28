#!/usr/bin/env bash
# Compile 15 real halo-3-reloaded translation units through tools/ms-macho-compile.sh
# and verify each produced object file is a valid Mach-O 64-bit x86_64 object.
set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"
WRAPPER="$REPO_ROOT/tools/ms-macho-compile.sh"
RELOADED_ROOT="${HALO3_RELOADED_ROOT:-/Users/ibm/projects/halo3/halo-3-reloaded}"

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

# 15 representative translation units (5 zlibxbox, 5 blamlibxbox, 3 hkbase, 2 d3d9)
UNITS=(
    "tu/zlibxbox/adler32.cpp"
    "tu/zlibxbox/compress.cpp"
    "tu/zlibxbox/infblock.cpp"
    "tu/zlibxbox/trees.cpp"
    "tu/zlibxbox/zutil.cpp"
    "tu/blamlibxbox/aim_assist.cpp"
    "tu/blamlibxbox/camera.cpp"
    "tu/blamlibxbox/color_math.cpp"
    "tu/blamlibxbox/game_time.cpp"
    "tu/blamlibxbox/game_globals.cpp"
    "tu/hkbase/hkArray.cpp"
    "tu/hkbase/hkError.cpp"
    "tu/hkbase/hkMemory.cpp"
    "tu/d3d9/initialize.cpp"
    "tu/d3d9/state.cpp"
)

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

pass_count=0
fail_count=0
total=${#UNITS[@]}

echo "=== halo-3-reloaded TU -> Mach-O compile test ($total units) ==="
echo "Output dir: $OUT_DIR"
echo ""

for rel in "${UNITS[@]}"; do
    src="$RELOADED_ROOT/$rel"
    obj_name="$(echo "$rel" | tr '/' '_')"
    obj="$OUT_DIR/${obj_name%.cpp}.o"
    err_log="$OUT_DIR/${obj_name%.cpp}.err"

    if [[ ! -f "$src" ]]; then
        echo "[FAIL] $rel : source file missing"
        fail_count=$((fail_count + 1))
        continue
    fi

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
            echo "[PASS] $rel | flags=[${flags_line#// @flags }] | $file_desc"
            pass_count=$((pass_count + 1))
        else
            echo "[FAIL] $rel | unexpected file(1) output: $file_desc"
            fail_count=$((fail_count + 1))
        fi
    else
        echo "[FAIL] $rel | flags=[${flags_line#// @flags }] | compiler error:"
        head -n 30 "$err_log" | sed 's/^/    /'
        fail_count=$((fail_count + 1))
    fi
done

echo ""
echo "=== Summary: $pass_count/$total passed, $fail_count/$total failed ==="
if [[ "$fail_count" -ne 0 ]]; then
    exit 1
fi
