#!/usr/bin/env bash
# Compile one MS-ABI translation unit (C or C++) to a Mach-O x86_64 object file (.o)
# while preserving LLP64 semantics (sizeof(long) == 4, sizeof(void*) == 8) and MSVC ABI mangling.
#
# Pipeline:
#   1. Compile to LLVM IR with --target=x86_64-pc-windows-msvc-elf (-S -emit-llvm)
#   2. Strip ELF/COFF COMDATs and rewrite datalayout/triple to Mach-O
#   3. Lower rewritten IR to Mach-O .o with clang++ --target=x86_64-pc-windows-msvc-macho -x ir -Wno-override-module -c
set -euo pipefail

compiler="clang++"
is_c_mode=0
out_file=""
has_compile_only=0
forward_args=()
backend_args=()
positional_inputs=()

while [[ $# -gt 0 ]]; do
    arg="$1"
    case "$arg" in
        -c)
            has_compile_only=1
            shift
            ;;
        -o)
            if [[ $# -lt 2 ]]; then
                echo "ms-macho-compile.sh: missing argument after -o" >&2
                exit 2
            fi
            out_file="$2"
            shift 2
            ;;
        -o?*)
            out_file="${arg#-o}"
            shift
            ;;
        -x)
            if [[ $# -lt 2 ]]; then
                echo "ms-macho-compile.sh: missing argument after -x" >&2
                exit 2
            fi
            if [[ "$2" == "c" ]]; then
                is_c_mode=1
                compiler="clang"
            else
                forward_args+=("-x" "$2")
            fi
            shift 2
            ;;
        -xc)
            is_c_mode=1
            compiler="clang"
            shift
            ;;
        -O0|-O1|-O2|-O3|-Os|-Oz|-Ofast|-Og)
            forward_args+=("$arg")
            backend_args+=("$arg")
            shift
            ;;
        -g|-g0|-g1|-g2|-g3|-gdwarf*)
            forward_args+=("$arg")
            backend_args+=("$arg")
            shift
            ;;
        -S|-emit-llvm)
            shift
            ;;
        -isystem|-include|-imacros|-I|-D|-U|-MF|-MT|-MQ)
            if [[ $# -lt 2 ]]; then
                echo "ms-macho-compile.sh: missing argument after $arg" >&2
                exit 2
            fi
            forward_args+=("$arg" "$2")
            shift 2
            ;;
        --)
            shift
            while [[ $# -gt 0 ]]; do
                forward_args+=("$1")
                positional_inputs+=("$1")
                shift
            done
            ;;
        -*)
            forward_args+=("$arg")
            shift
            ;;
        *)
            forward_args+=("$arg")
            positional_inputs+=("$arg")
            shift
            ;;
    esac
done

if [[ -z "$out_file" ]]; then
    if [[ ${#positional_inputs[@]} -eq 0 ]]; then
        echo "ms-macho-compile.sh: no input file specified" >&2
        exit 2
    fi
    base="$(basename "${positional_inputs[0]}")"
    out_file="${base%.*}.o"
fi

tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT

lang_args=()
if [[ "$is_c_mode" -eq 1 ]]; then
    lang_args=(-x c)
fi

ir_raw="$tmp/unit.ll"
ir_macho="$tmp/unit_macho.ll"

"$compiler" \
    ${lang_args[@]+"${lang_args[@]}"} \
    ${forward_args[@]+"${forward_args[@]}"} \
    --target=x86_64-pc-windows-msvc-elf \
    -S -emit-llvm \
    -o "$ir_raw"

python3 - "$ir_raw" "$ir_macho" << 'PY'
import re
import sys

with open(sys.argv[1], "r", encoding="utf-8") as f:
    ir = f.read()

# Strip COMDAT group declarations and per-symbol/global COMDAT clauses.
ir = re.sub(r"^\$[^\n]* = comdat [^\n]*\n", "", ir, flags=re.M)
ir = re.sub(r", comdat(\([^)]*\))?", "", ir)

# Rewrite ELF/COFF mangling prefix (e-m:e- / e-m:w-) to Mach-O (e-m:o-) and set Mach-O MSVC triple.
ir = re.sub(r'^(target datalayout = ")e-m:[ew]-', r'\1e-m:o-', ir, flags=re.M)
ir = re.sub(r'^target triple = ".*"$', 'target triple = "x86_64-pc-windows-msvc19.33.0-macho"', ir, flags=re.M)

with open(sys.argv[2], "w", encoding="utf-8") as f:
    f.write(ir)
PY

clang++ \
    --target=x86_64-pc-windows-msvc-macho \
    -x ir \
    -Wno-override-module \
    ${backend_args[@]+"${backend_args[@]}"} \
    -c "$ir_macho" \
    -o "$out_file"
