#!/usr/bin/env python3
"""Clean-room Mach-O x86_64 stage-1 stub generator for Apple ld.

Reads undefined symbols, data-owners metadata, and defined symbols (plus optional
Mach-O relocation dumps and retail data survey TSVs), then emits:
  1. Mach-O x86_64 assembly (--out-asm) with leading `_`, `.section __TEXT,__text,regular,pure_instructions`,
     function stubs trapping to `_port_stub_called`, normal `.bss` data stubs,
     4 KiB page-aligned poisoned data stubs in `.section __DATA,__h3poison` with `.p2align 12`,
     `_port_poison_table` / `_port_poison_count` in `.section __DATA,__const`,
     and `.subsections_via_symbols`.
  2. Apple ld `-alias_list` file (--out-aliases) mapping `<real_sym> <alias_sym>`.
  3. Tab-separated stub manifest (--out-manifest) with `kind\\tname`.
"""

from __future__ import annotations

import argparse
import os
import re
import sys
from collections import defaultdict
from pathlib import Path
from typing import Dict, List, Optional, Set, Tuple

IMAGE_BASE = 0x82000000
CODE_VA_START = IMAGE_BASE + 0x80000
CODE_VA_END = IMAGE_BASE + 0x720000
MAX_DATA_STUB_SIZE = 0x10000
DEFAULT_DATA_STUB_SIZE = 4096
POISON_ALIGN_BYTES = 4096

RETAIL_VALUED_CLASSES = frozenset(
    {"text", "wtext", "scalar", "strings", "pointers", "vtable"}
)

_SAFE_ASM_IDENT_RE = re.compile(r"^[A-Za-z_.$][A-Za-z0-9_.$]*$")


def read_nonempty_lines(path: Path) -> List[str]:
    lines: List[str] = []
    with path.open("r", encoding="utf-8", errors="replace") as fh:
        for raw in fh:
            s = raw.rstrip("\r\n ")
            if s and not s.startswith("#"):
                lines.append(s)
    return lines


def normalize_symbol(raw: str, raw_names: bool) -> Tuple[str, str]:
    """Return (macho_asm_symbol, neutral_ms_or_c_name)."""
    if raw_names:
        return (f"_{raw}", raw)
    if raw.startswith("_"):
        return (raw, raw[1:])
    return (f"_{raw}", raw)


def asm_sym(sym: str) -> str:
    """Format a Mach-O symbol for Apple/LLVM gas assembly."""
    if _SAFE_ASM_IDENT_RE.match(sym):
        return sym
    escaped = sym.replace("\\", "\\\\").replace('"', '\\"')
    return f'"{escaped}"'


def asm_str_escape(text: str) -> str:
    out: List[str] = []
    for ch in text:
        if ch == "\\":
            out.append("\\\\")
        elif ch == '"':
            out.append('\\"')
        elif ch == "\n":
            out.append("\\n")
        elif ch == "\r":
            out.append("\\r")
        elif ch == "\t":
            out.append("\\t")
        elif 32 <= ord(ch) < 127:
            out.append(ch)
        else:
            out.append(f"\\{ord(ch):03o}")
    return "".join(out)


def classify_symbol(ms_name: str, is_called: bool) -> str:
    """Classify a symbol as 'function' or 'data' using MS mangling + call evidence."""
    if ms_name.startswith("?"):
        if ms_name.startswith("??_7") or ms_name.startswith("??_8"):
            return "data"
        at = ms_name.find("@@")
        if at >= 0 and at + 2 < len(ms_name):
            c = ms_name[at + 2]
            if "0" <= c <= "4":
                return "data"
        return "function"
    if ms_name.startswith("DAT_"):
        return "data"
    if ms_name.startswith("FUN_"):
        return "function"
    return "function" if is_called else "data"


def parse_data_owners(
    path: Path,
) -> Tuple[Dict[str, int], Dict[int, int], Dict[str, int], Dict[int, str]]:
    """Parse data-owners.tsv into size maps, VA map, and __real@ constant bits."""
    owners: List[Tuple[int, str]] = []
    va_of: Dict[str, int] = {}
    real_at: Dict[int, str] = {}

    with path.open("r", encoding="utf-8", errors="replace") as fh:
        for idx, raw in enumerate(fh):
            if idx == 0:
                continue
            line = raw.rstrip("\r\n")
            if not line:
                continue
            cols = line.split("\t")
            if len(cols) < 5:
                continue
            if len(cols) >= 6 and cols[5].strip() != "0":
                continue
            va_str = cols[0].strip()
            if va_str.startswith(("0x", "0X")):
                va_str = va_str[2:]
            try:
                va = int(va_str, 16)
            except ValueError:
                continue
            name = cols[4].strip()
            owners.append((va, name))
            if name not in va_of:
                va_of[name] = va
            if name.startswith("__real@"):
                bits = name[len("__real@") :]
                if len(bits) in (8, 16) and all(
                    c in "0123456789abcdefABCDEF" for c in bits
                ):
                    real_at[va] = bits

    owners.sort(key=lambda pair: pair[0])
    size_by_name: Dict[str, int] = {}
    size_by_va: Dict[int, int] = {}
    for i, (va, name) in enumerate(owners):
        size = DEFAULT_DATA_STUB_SIZE
        if i + 1 < len(owners) and owners[i + 1][0] > va:
            size = min(owners[i + 1][0] - va, MAX_DATA_STUB_SIZE)
        size_by_name[name] = size
        size_by_va[va] = size

    return size_by_name, size_by_va, va_of, real_at


def lookup_va(name: str, va_of: Dict[str, int]) -> Optional[int]:
    if name in va_of:
        return va_of[name]
    if name.startswith("?"):
        at = name.find("@@")
        if at > 1:
            base = name[1:at]
            if base in va_of:
                return va_of[base]
    return None


def data_size(
    neutral: str, size_by_name: Dict[str, int], size_by_va: Dict[int, int]
) -> Tuple[int, bool]:
    if neutral in size_by_name:
        return size_by_name[neutral], True
    if neutral.startswith("DAT_"):
        try:
            va = int(neutral[4:], 16)
            if va in size_by_va:
                return size_by_va[va], True
        except ValueError:
            pass
    return DEFAULT_DATA_STUB_SIZE, False


def parse_relocs(
    path: Optional[Path], wanted_macho: Set[str]
) -> Tuple[Set[str], Set[str]]:
    """Parse Mach-O `objdump -r` / `llvm-objdump -r` output for call relocations."""
    called: Set[str] = set()
    referenced: Set[str] = set()
    if path is None:
        return called, referenced

    for line in read_nonempty_lines(path):
        fields = line.split()
        if len(fields) < 3:
            continue
        rel_type = fields[1]
        sym = fields[2]
        # Strip optional +/-0x... addend if printed
        for sep in ("+0x", "-0x"):
            pos = sym.find(sep)
            if pos > 0:
                sym = sym[:pos]
                break
        if sym not in wanted_macho:
            if f"_{sym}" in wanted_macho:
                sym = f"_{sym}"
            else:
                continue
        referenced.add(sym)
        if rel_type in ("X86_64_RELOC_BRANCH", "R_X86_64_PLT32", "IMAGE_REL_AMD64_REL32"):
            called.add(sym)
    return called, referenced


def parse_retail_data(
    path: Optional[Path],
) -> Tuple[Set[str], Set[str], Dict[str, int]]:
    retail_valued: Set[str] = set()
    retail_code: Set[str] = set()
    retail_size: Dict[str, int] = {}
    if path is None:
        return retail_valued, retail_code, retail_size

    with path.open("r", encoding="utf-8", errors="replace") as fh:
        for idx, raw in enumerate(fh):
            if idx == 0:
                continue
            cols = raw.rstrip("\r\n").split("\t")
            if len(cols) < 12:
                continue
            sym = cols[0]
            if cols[2].strip() == "code":
                retail_code.add(sym)
            try:
                sz = int(cols[3].strip(), 10)
                if sz > 0:
                    retail_size[sym] = min(sz, MAX_DATA_STUB_SIZE)
            except ValueError:
                pass
            if cols[11].strip() in RETAIL_VALUED_CLASSES:
                retail_valued.add(sym)
    return retail_valued, retail_code, retail_size


def parse_null_functions(path: Optional[Path]) -> List[str]:
    if path is None:
        return []
    return [line.strip() for line in read_nonempty_lines(path) if line.strip()]


def is_quiet_function(neutral: str, quiet_prefixes: List[str]) -> bool:
    if neutral.startswith("?"):
        return False
    return any(neutral.startswith(prefix) for prefix in quiet_prefixes)


def generate_stubs(args: argparse.Namespace) -> int:
    raw_undefined = read_nonempty_lines(Path(args.undefined))
    undefined_pairs: List[Tuple[str, str]] = []
    seen_macho: Set[str] = set()
    for line in raw_undefined:
        macho_sym, neutral = normalize_symbol(line, args.raw_names)
        if macho_sym in seen_macho:
            continue
        seen_macho.add(macho_sym)
        undefined_pairs.append((macho_sym, neutral))

    wanted_macho = {m for m, _ in undefined_pairs}
    called, referenced = parse_relocs(
        Path(args.relocs) if args.relocs else None, wanted_macho
    )
    size_by_name, size_by_va, va_of, real_at = parse_data_owners(
        Path(args.data_owners)
    )
    retail_valued, retail_code, retail_size = parse_retail_data(
        Path(args.retail_data) if args.retail_data else None
    )
    quiet_prefixes = parse_null_functions(
        Path(args.null_functions) if args.null_functions else None
    )

    poison_explicit: Set[str] = set()
    if args.poison_list:
        for line in read_nonempty_lines(Path(args.poison_list)):
            _, neutral = normalize_symbol(line, args.raw_names)
            poison_explicit.add(neutral)

    defined_lines: List[str] = []
    if args.defined:
        defined_lines = read_nonempty_lines(Path(args.defined))

    cpp_by_base: Dict[str, List[str]] = defaultdict(list)
    defined_at: Dict[int, List[str]] = defaultdict(list)
    for raw_def in defined_lines:
        def_macho, def_neutral = normalize_symbol(raw_def, args.raw_names)
        if def_neutral.startswith("?"):
            at = def_neutral.find("@@3")
            if at > 1 and "@" not in def_neutral[1:at]:
                cpp_by_base[def_neutral[1:at]].append(def_macho)
        va = lookup_va(def_neutral, va_of)
        if va is not None and not (CODE_VA_START <= va < CODE_VA_END):
            defined_at[va].append(def_macho)

    asm_lines: List[str] = [
        f"// Generated by tools/stubgen_macho64.py: {len(undefined_pairs)} undefined inputs. Do not edit.",
    ]
    cstring_lines: List[str] = []
    poison_table_rows: List[str] = []
    alias_lines: List[str] = [
        "# Generated by tools/stubgen_macho64.py: Apple ld -alias_list (<real> <alias>). Do not edit."
    ]
    manifest_lines: List[str] = ["kind\tname"]

    counts = {
        "function": 0,
        "quiet": 0,
        "data": 0,
        "poisoned": 0,
        "constant": 0,
        "alias": 0,
    }

    for idx, (macho_sym, neutral) in enumerate(undefined_pairs):
        if neutral in ("port_poison_table", "port_poison_count"):
            continue

        va = lookup_va(neutral, va_of)
        has_cpp_data_alias = (
            not neutral.startswith("?") and len(cpp_by_base.get(neutral, [])) == 1
        )
        is_known_data = (
            (va is not None and not (CODE_VA_START <= va < CODE_VA_END))
            or has_cpp_data_alias
        )
        is_called = (
            (not is_known_data and (macho_sym in called or macho_sym not in referenced))
            or (neutral in retail_code)
        )
        kind = classify_symbol(neutral, is_called)
        sym_q = asm_sym(macho_sym)

        if kind == "function":
            counts["function"] += 1
            if is_quiet_function(neutral, quiet_prefixes):
                counts["quiet"] += 1
                manifest_lines.append(f"quiet\t{neutral}")
                asm_lines.extend(
                    [
                        "\t.section __TEXT,__text,regular,pure_instructions",
                        f"\t.globl {sym_q}",
                        "\t.p2align 4",
                        f"{sym_q}:",
                        "\txorl\t%eax, %eax",
                        "\tretq",
                    ]
                )
                continue

            manifest_lines.append(f"function\t{neutral}")
            mangled = neutral.startswith("?")
            free_fn = (not mangled) or ("@@YA" in neutral)
            no_arg_member = mangled and (not free_fn) and neutral.endswith("XZ")
            can_return = 1
            lbl = f"L_stub_name_{idx}"
            ret_inst = "\tmovq\t%rcx, %rax" if no_arg_member else "\txorl\t%eax, %eax"

            # Win64 ms_abi caller -> SysV AMD64 _port_stub_called(const char *name, int can_return).
            # pushq %rcx preserves `this` (rcx) and aligns rsp to 16 bytes prior to callq.
            asm_lines.extend(
                [
                    "\t.section __TEXT,__text,regular,pure_instructions",
                    f"\t.globl {sym_q}",
                    "\t.p2align 4",
                    f"{sym_q}:",
                    "\tpushq\t%rcx",
                    f"\tleaq\t{lbl}(%rip), %rdi",
                    f"\tmovl\t${can_return}, %esi",
                    "\tcallq\t_port_stub_called",
                    "\tpopq\t%rcx",
                    ret_inst,
                    "\tretq",
                ]
            )
            cstring_lines.extend(
                [
                    f"{lbl}:",
                    f'\t.asciz\t"{asm_str_escape(neutral)}"',
                ]
            )
            continue

        # Data: check C <-> C++ single-definition alias
        if not neutral.startswith("?") and len(cpp_by_base.get(neutral, [])) == 1:
            target = cpp_by_base[neutral][0]
            alias_lines.append(f"{target} {macho_sym}")
            counts["alias"] += 1
            manifest_lines.append(f"alias\t{neutral}")
            continue

        # Data: check same-retail-VA single-definition alias or __real@ constant
        if va is not None:
            defs = defined_at.get(va, [])
            if len(defs) == 1:
                alias_lines.append(f"{defs[0]} {macho_sym}")
                counts["alias"] += 1
                manifest_lines.append(f"alias\t{neutral}")
                continue
            if va in real_at:
                bits = real_at[va]
                directive = ".long" if len(bits) == 8 else ".quad"
                asm_lines.extend(
                    [
                        "\t.section __DATA,__const",
                        f"\t.globl {sym_q}",
                        "\t.p2align 3",
                        f"{sym_q}:",
                        f"\t{directive}\t0x{bits}",
                    ]
                )
                counts["constant"] += 1
                manifest_lines.append(f"constant\t{neutral}")
                continue

        sz, known = data_size(neutral, size_by_name, size_by_va)
        if not known and neutral in retail_size:
            sz = max(sz, retail_size[neutral])

        is_poisoned = (
            (neutral in retail_valued)
            or (neutral in poison_explicit)
            or (args.poison_owned_data and is_known_data)
        )
        if is_poisoned:
            counts["poisoned"] += 1
            pages = ((sz + POISON_ALIGN_BYTES - 1) // POISON_ALIGN_BYTES) * POISON_ALIGN_BYTES
            plbl = f"L_poison_name_{idx}"
            manifest_lines.append(f"poisoned\t{neutral}")
            asm_lines.extend(
                [
                    "\t.section __DATA,__h3poison",
                    f"\t.globl {sym_q}",
                    "\t.p2align 12",
                    f"{sym_q}:",
                    f"\t.zero\t{pages}",
                ]
            )
            cstring_lines.extend(
                [
                    f"{plbl}:",
                    f'\t.asciz\t"{asm_str_escape(neutral)}"',
                ]
            )
            poison_table_rows.append(f"\t.quad\t{sym_q}, {pages}, {plbl}")
            continue

        counts["data"] += 1
        manifest_lines.append(f"data\t{neutral}")
        asm_lines.extend(
            [
                "\t.section __DATA,__bss",
                f"\t.globl {sym_q}",
                "\t.p2align 4",
                f"{sym_q}:",
                f"\t.zero\t{sz}",
            ]
        )

    if cstring_lines:
        asm_lines.append("\t.section __TEXT,__cstring,cstring_literals")
        asm_lines.extend(cstring_lines)

    # Emit port_poison_table & port_poison_count in __DATA,__const (contains relocatable pointers).
    asm_lines.extend(
        [
            "\t.section __DATA,__const",
            "\t.globl _port_poison_table",
            "\t.p2align 3",
            "_port_poison_table:",
        ]
    )
    asm_lines.extend(poison_table_rows)
    asm_lines.extend(
        [
            "\t.quad\t0, 0, 0",
            "\t.globl _port_poison_count",
            "\t.p2align 3",
            "_port_poison_count:",
            f"\t.quad\t{counts['poisoned']}",
            "",
            "\t.subsections_via_symbols",
        ]
    )

    out_asm = Path(args.out_asm)
    out_asm.parent.mkdir(parents=True, exist_ok=True)
    out_asm.write_text("\n".join(asm_lines) + "\n", encoding="utf-8")

    out_aliases = Path(args.out_aliases)
    out_aliases.parent.mkdir(parents=True, exist_ok=True)
    out_aliases.write_text("\n".join(alias_lines) + "\n", encoding="utf-8")

    out_manifest = Path(args.out_manifest)
    out_manifest.parent.mkdir(parents=True, exist_ok=True)
    out_manifest.write_text("\n".join(manifest_lines) + "\n", encoding="utf-8")

    print(
        f"stubgen_macho64: {counts['function']} functions ({counts['quiet']} quiet), "
        f"{counts['data'] + counts['poisoned']} data ({counts['poisoned']} poisoned), "
        f"{counts['constant']} constants, {counts['alias']} aliases",
        file=sys.stderr,
    )
    return 0


def build_arg_parser() -> argparse.ArgumentParser:
    p = argparse.ArgumentParser(
        description="Generate Mach-O x86_64 stage-1 link stubs for halo-3-macos."
    )
    p.add_argument("--undefined", required=True, help="Undefined symbol list (1 per line)")
    p.add_argument("--data-owners", required=True, help="Path to data-owners.tsv")
    p.add_argument("--defined", required=False, default="", help="Defined symbol list (1 per line)")
    p.add_argument("--out-asm", required=True, help="Output Mach-O x86_64 assembly (.s)")
    p.add_argument("--out-aliases", required=True, help="Output Apple ld -alias_list file")
    p.add_argument("--out-manifest", required=True, help="Output stub manifest (.tsv)")
    p.add_argument("--relocs", required=False, default="", help="Optional llvm-objdump -r output")
    p.add_argument("--retail-data", required=False, default="", help="Optional RETAIL_DATA.tsv survey")
    p.add_argument("--null-functions", required=False, default="", help="Optional null-functions.txt")
    p.add_argument("--poison-list", required=False, default="", help="Optional explicit symbol list to poison")
    p.add_argument(
        "--poison-owned-data",
        action="store_true",
        help="Poison unknown data symbols found in data-owners.tsv (for testing without RETAIL_DATA.tsv)",
    )
    p.add_argument(
        "--raw-names",
        action="store_true",
        help="Treat all input symbols as unprefixed C/MS names (always prepend leading _)",
    )
    return p


def main() -> int:
    parser = build_arg_parser()
    args = parser.parse_args()
    return generate_stubs(args)


if __name__ == "__main__":
    raise SystemExit(main())
