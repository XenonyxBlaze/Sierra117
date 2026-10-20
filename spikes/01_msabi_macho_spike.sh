#!/usr/bin/env bash
# Phase 0 Spike 1: Multi-TU Win64 MS-ABI C++ -> LLVM IR COMDAT strip -> Mach-O link with Darwin host C.
# Verifies:
#   1. Shared inline class + virtual table (`??_7...`) across TWO MS-ABI translation units (coalesced by Apple ld).
#   2. LLP64 data model inside MS-ABI TUs (`sizeof(long) == 4`, `sizeof(void*) == 8`).
#   3. Cross-ABI calls: MS-ABI C++ -> Darwin host C (`__attribute__((ms_abi))` + `-mstackrealign`).
#   4. Early constructor priority (`__attribute__((constructor(101)))`) ordering before C++ globals.
set -euo pipefail

tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT

cat > "$tmp/shared.hpp" << 'EOF'
#pragma once
extern "C" int __cdecl host_add(int a, int b);
extern "C" void __cdecl host_record_ctor(int tag);

static_assert(sizeof(long) == 4, "MS-ABI LLP64 requires 4-byte long");
static_assert(sizeof(void*) == 8, "64-bit pointer required");

struct BaseWidget {
    virtual int compute(int x) { return host_add(x, 10); }
    virtual ~BaseWidget() {}
};

inline int inline_helper(int v) {
    BaseWidget w;
    return w.compute(v);
}
EOF

cat > "$tmp/tu1.cpp" << 'EOF'
#include "shared.hpp"

struct DerivedWidget : BaseWidget {
    int compute(int x) override { return host_add(x, 42); }
};

struct GlobalInit {
    GlobalInit() { host_record_ctor(200); }
};
static GlobalInit g_tu1_init;

extern "C" int tu1_run(int v) {
    DerivedWidget d;
    BaseWidget* p = &d;
    return p->compute(v) + inline_helper(1);
}
EOF

cat > "$tmp/tu2.cpp" << 'EOF'
#include "shared.hpp"

extern "C" int tu2_run(int v) {
    BaseWidget b;
    return b.compute(v) + inline_helper(2);
}
EOF

cat > "$tmp/host.c" << 'EOF'
#include <stdio.h>
#include <stdint.h>

static int g_ctor_log[8];
static int g_ctor_count = 0;

__attribute__((constructor(101))) static void host_early_init(void) {
    if (g_ctor_count < 8) {
        g_ctor_log[g_ctor_count++] = 101;
    }
}

__attribute__((ms_abi)) void host_record_ctor(int tag) {
    if (g_ctor_count < 8) {
        g_ctor_log[g_ctor_count++] = tag;
    }
}

__attribute__((ms_abi)) int host_add(int a, int b) {
    return a + b;
}

__attribute__((ms_abi)) int tu1_run(int v);
__attribute__((ms_abi)) int tu2_run(int v);

int main(void) {
    int r1 = tu1_run(100); // (100+42) + (1+10) = 153
    int r2 = tu2_run(50);  // (50+10) + (2+10) = 72
    printf("CTORS:");
    for (int i = 0; i < g_ctor_count; i++) {
        printf(" %d", g_ctor_log[i]);
    }
    printf("\nR1=%d R2=%d\n", r1, r2);
    if (g_ctor_count != 2 || g_ctor_log[0] != 101 || g_ctor_log[1] != 200) {
        fprintf(stderr, "FAIL: unexpected constructor order\n");
        return 1;
    }
    if (r1 != 153 || r2 != 72) {
        fprintf(stderr, "FAIL: unexpected arithmetic result\n");
        return 1;
    }
    printf("PASS: multi-TU MS-ABI Mach-O spike succeeded\n");
    return 0;
}
EOF

lower_ir_to_macho() {
    python3 - "$1" "$2" << 'PY'
import re, sys
src = open(sys.argv[1], "r", encoding="utf-8").read()
src = re.sub(r"^\$[^\n]* = comdat [^\n]*\n", "", src, flags=re.M)
src = re.sub(r", comdat(\([^)]*\))?", "", src)
src = re.sub(r'^(target datalayout = ")e-m:[ew]-', r'\1e-m:o-', src, flags=re.M)
src = re.sub(r'^target triple = ".*"$', 'target triple = "x86_64-pc-windows-msvc19.33.0-macho"', src, flags=re.M)
open(sys.argv[2], "w", encoding="utf-8").write(src)
PY
}

MS_FLAGS=(
    --target=x86_64-pc-windows-msvc-elf
    -fms-extensions -fms-compatibility -fms-compatibility-version=14
    -fno-rtti -fno-exceptions -fmax-type-align=4 -O2
)

for tu in tu1 tu2; do
    clang++ "${MS_FLAGS[@]}" -S -emit-llvm "$tmp/$tu.cpp" -o "$tmp/$tu.ll"
    lower_ir_to_macho "$tmp/$tu.ll" "$tmp/${tu}_nocd.ll"
    clang++ --target=x86_64-pc-windows-msvc-macho -x ir -Wno-override-module -c "$tmp/${tu}_nocd.ll" -o "$tmp/$tu.o"
done

clang --target=x86_64-apple-darwin -mstackrealign -O2 -Wall -Wextra -Werror -c "$tmp/host.c" -o "$tmp/host.o"
clang --target=x86_64-apple-darwin "$tmp/tu1.o" "$tmp/tu2.o" "$tmp/host.o" -o "$tmp/spike01"

echo "=== Linked Mach-O symbols (tu1.o) ==="
nm "$tmp/tu1.o" | head -n 20
echo "=== Running spike01 ==="
"$tmp/spike01"
