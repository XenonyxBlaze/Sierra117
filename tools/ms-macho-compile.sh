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
    -femulated-tls \
    -S -emit-llvm \
    -o "$ir_raw"

python3 - "$ir_raw" "$ir_macho" << 'PY'
import re
import sys

with open(sys.argv[1], "r", encoding="utf-8") as f:
    ir = f.read()

def macho_section_name(sec: str, default_seg: str) -> str:
    if "," in sec:
        return sec
    if default_seg == "__DATA" and sec.startswith(".rdata"):
        return "__TEXT,__const"
    if default_seg == "__TEXT" and sec.startswith(".text"):
        return "__TEXT,__text"
    cleaned = re.sub(r"[^A-Za-z0-9_]", "_", sec)[:16]
    if not cleaned:
        cleaned = "__text" if default_seg == "__TEXT" else "__data"
    if default_seg == "__TEXT":
        return f"__TEXT,{cleaned},regular,pure_instructions"
    return f"{default_seg},{cleaned}"

def rewrite_define_header(line: str) -> str:
    if not line.startswith("define "):
        return line
    at_idx = line.find("@")
    if at_idx == -1:
        return line
    # Skip past @"..." if quoted symbol name, then find parameter list '('.
    i = at_idx + 1
    if i < len(line) and line[i] == '"':
        i += 1
        while i < len(line) and line[i] != '"':
            if line[i] == "\\":
                i += 1
            i += 1
        i += 1
    paren_start = line.find("(", i)
    if paren_start == -1:
        return line
    depth = 0
    in_quote = False
    j = paren_start
    while j < len(line):
        ch = line[j]
        if in_quote:
            if ch == "\\":
                j += 1
            elif ch == '"':
                in_quote = False
        else:
            if ch == '"':
                in_quote = True
            elif ch == "(":
                depth += 1
            elif ch == ")":
                depth -= 1
                if depth == 0:
                    head = line[: j + 1]
                    tail = re.sub(r" comdat(?:\([^)]*\))?(?=[ \t\r\n{])", "", line[j + 1 :])
                    tail = re.sub(
                        r' section "([^",]+)"',
                        lambda m: f' section "{macho_section_name(m.group(1), "__TEXT")}"',
                        tail,
                    )
                    return head + tail
        j += 1
    return line

def rewrite_global_section(line: str) -> str:
    if not line.startswith("@"):
        return line
    return re.sub(
        r', section "([^",]+)"(?=(?:, [a-z_!]|$))',
        lambda m: f', section "{macho_section_name(m.group(1), "__DATA")}"',
        line,
    )

def _macho_asm_sym(sym: str, quoted: bool) -> str:
    if not sym.startswith("_") and not sym.startswith("."):
        sym = "_" + sym
    return f'"{sym}"' if quoted else sym

def _rewrite_asm_stmt(stmt: str) -> str:
    stmt = re.sub(
        r'(\.globl\s+)(?:"([^"]+)"|([A-Za-z$._?@][A-Za-z0-9$._?@]*))',
        lambda m: m.group(1) + _macho_asm_sym(
            m.group(2) if m.group(2) is not None else m.group(3),
            m.group(2) is not None,
        ),
        stmt,
    )
    stmt = re.sub(
        r'(\.set\s+)(?:"([^"]+)"|([A-Za-z$._?@][A-Za-z0-9$._?@]*))(\s*,\s*)(?:"([^"]+)"|([A-Za-z$._?@][A-Za-z0-9$._?@]*))',
        lambda m: (
            m.group(1)
            + _macho_asm_sym(m.group(2) if m.group(2) is not None else m.group(3), m.group(2) is not None)
            + m.group(4)
            + _macho_asm_sym(m.group(5) if m.group(5) is not None else m.group(6), m.group(5) is not None)
        ),
        stmt,
    )
    return stmt

def rewrite_module_asm(line: str) -> str:
    m = re.match(r'^(module asm ")(.*)("(?:\r?\n)?)$', line)
    if not m:
        return line
    prefix, body, suffix = m.group(1), m.group(2), m.group(3)
    decoded = re.sub(r"\\([0-9A-Fa-f]{2})", lambda hm: chr(int(hm.group(1), 16)), body)
    rewritten = "\n".join(_rewrite_asm_stmt(s) for s in decoded.split("\n"))
    encoded = "".join(
        ch if (32 <= ord(ch) < 127 and ch not in ('"', "\\")) else f"\\{ord(ch):02X}"
        for ch in rewritten
    )
    return prefix + encoded + suffix

# Strip COMDAT group declarations and per-symbol/global/function COMDAT clauses,
# rewrite COFF section specifiers (e.g. "BINK", ".CRT$XCU") to Mach-O segment,section pairs,
# and add Mach-O leading `_` to module-level inline asm .globl/.set symbol aliases.
ir = re.sub(r"^\$[^\n]* = comdat [^\n]*\n", "", ir, flags=re.M)
ir = re.sub(r", comdat(?:\([^)]*\))?", "", ir)
ir = "".join(
    rewrite_module_asm(rewrite_global_section(rewrite_define_header(line)))
    for line in ir.splitlines(keepends=True)
)

# Rewrite ELF/COFF mangling prefix (e-m:e- / e-m:w-) to Mach-O (e-m:o-) and set Mach-O MSVC triple.
ir = re.sub(r'^(target datalayout = ")e-m:[ew]-', r'\1e-m:o-', ir, flags=re.M)
ir = re.sub(r'^target triple = ".*"$', 'target triple = "x86_64-pc-windows-msvc19.33.0-macho"', ir, flags=re.M)

with open(sys.argv[2], "w", encoding="utf-8") as f:
    f.write(ir)
PY

clang++ \
    --target=x86_64-pc-windows-msvc-macho \
    -femulated-tls \
    -x ir \
    -Wno-override-module \
    ${backend_args[@]+"${backend_args[@]}"} \
    -c "$ir_macho" \
    -o "$out_file"
