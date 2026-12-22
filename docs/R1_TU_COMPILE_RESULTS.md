# R1 Real `halo-3-reloaded` TU -> Mach-O Compilation Results

**Date:** December 18, 2026  
**Branch:** `feat/macho-toolchain`  
**Compiler / Host:** Apple Clang `21.0.0` (`clang-2100.1.1.101`, `x86_64-apple-darwin25.6.0`), macOS `26.7.3` (APFS case-insensitive)  
**Test Script:** [`tools/test_reloaded_tu_compile.sh`](../tools/test_reloaded_tu_compile.sh)  
**Wrapper:** [`tools/ms-macho-compile.sh`](../tools/ms-macho-compile.sh)  

---

## 1. Executive Summary

Running `bash tools/test_reloaded_tu_compile.sh` against 15 real translation units from `/Users/ibm/projects/halo3/halo-3-reloaded/tu/` using the exact `CMakeLists.txt` include order, `halo3_defines`, `halo3_flags`, and `// @flags` (`/TC`, `/J`) yielded:

- **Baseline R1 run (`bash tools/test_reloaded_tu_compile.sh`):** **5 / 15 passed**, **10 / 15 failed**.
- Every produced `.o` from the 5 passing units was verified by `file -b` as **`Mach-O 64-bit object x86_64`**.
- **Two real Darwin-specific blockers** accounted for all 10 baseline failures:
  1. **9 / 15 failures:** Infinite `#include_next` recursion between `port/sdk/include/ppcintrinsics.h` and `port/sdk/xdk-compat/include/xbox/PPCIntrinsics.h` on macOS's case-insensitive APFS filesystem.
  2. **1 / 15 failure in baseline (3 / 15 total when `xdk-compat` is omitted):** `thread_local` (`__declspec(thread)`) globals in `include/memory/tls_globals.h` emit Windows COFF `@SECREL32` TLS relocations under `x86_64-pc-windows-msvc-macho`, which the Mach-O assembler rejects.
- **One wrapper bug discovered and fixed during R1 (`3b5430f`):** LLVM IR function definitions (`define ... unnamed_addr #5 comdat align 2`) carry `comdat` *without* a leading comma, unlike globals (`, comdat`). `tools/ms-macho-compile.sh` was updated (`strip_define_comdat`) to strip function-level `comdat` clauses as well.
- **Diagnostic follow-up (omitting `port/sdk/xdk-compat/include/xbox`):** **12 / 15 pass** as `Mach-O 64-bit object x86_64` (including `/TC` C mode and `/J` `-funsigned-char` mode and C++ vtables/deleting destructors in `hkbase`); the remaining **3 / 15** (`aim_assist.cpp`, `game_time.cpp`, `game_globals.cpp`) fail solely on `thread_local` `@SECREL32`.

---

## 2. Per-TU Baseline Results (`bash tools/test_reloaded_tu_compile.sh`)

| # | Translation Unit | `// @flags` | Mapped Flags | R1 Result | `file -b` / Failure Cause | Diagnostic (no `xdk-compat`) |
| --- | --- | --- | --- | --- | --- | --- |
| 1 | `tu/zlibxbox/adler32.cpp` | `/TC /O2` | `-x c` | **PASS** | `Mach-O 64-bit object x86_64` | PASS |
| 2 | `tu/zlibxbox/compress.cpp` | `/TP /O2` | — | **PASS** | `Mach-O 64-bit object x86_64` | PASS |
| 3 | `tu/zlibxbox/infblock.cpp` | `/TP /O2` | — | **PASS** | `Mach-O 64-bit object x86_64` | PASS |
| 4 | `tu/zlibxbox/trees.cpp` | `/TP /O2 /Oc` | — | **PASS** | `Mach-O 64-bit object x86_64` | PASS |
| 5 | `tu/zlibxbox/zutil.cpp` | `/TP /O2` | — | **PASS** | `Mach-O 64-bit object x86_64` | PASS |
| 6 | `tu/blamlibxbox/aim_assist.cpp` | `/TP /O2 /Oc` | — | **FAIL** | `ppcintrinsics.h` <-> `PPCIntrinsics.h` include loop | FAIL (`@SECREL32` TLS) |
| 7 | `tu/blamlibxbox/camera.cpp` | `/TP /O2 /J` | `-funsigned-char` | **FAIL** | `ppcintrinsics.h` <-> `PPCIntrinsics.h` include loop | **PASS** (`Mach-O 64-bit object x86_64`) |
| 8 | `tu/blamlibxbox/color_math.cpp` | `/TP /O2 /Oc` | — | **FAIL** | `ppcintrinsics.h` <-> `PPCIntrinsics.h` include loop | **PASS** (`Mach-O 64-bit object x86_64`) |
| 9 | `tu/blamlibxbox/game_time.cpp` | `/TP /O2` | — | **FAIL** | `ppcintrinsics.h` <-> `PPCIntrinsics.h` include loop | FAIL (`@SECREL32` TLS) |
| 10 | `tu/blamlibxbox/game_globals.cpp` | `/TP /O2` | — | **FAIL** | `unsupported symbol modifier in relocation` (`@SECREL32` TLS) | FAIL (`@SECREL32` TLS) |
| 11 | `tu/hkbase/hkArray.cpp` | `/TP /O2` | — | **FAIL** | `ppcintrinsics.h` <-> `PPCIntrinsics.h` include loop | **PASS** (`Mach-O 64-bit object x86_64`) |
| 12 | `tu/hkbase/hkError.cpp` | `/TP /O2 /Oc` | — | **FAIL** | `ppcintrinsics.h` <-> `PPCIntrinsics.h` include loop | **PASS** (`Mach-O 64-bit object x86_64`) |
| 13 | `tu/hkbase/hkMemory.cpp` | `/TP /O2 /Oc` | — | **FAIL** | `ppcintrinsics.h` <-> `PPCIntrinsics.h` include loop | **PASS** (`Mach-O 64-bit object x86_64`) |
| 14 | `tu/d3d9/initialize.cpp` | `/TP /O2 /Oc` | — | **FAIL** | `ppcintrinsics.h` <-> `PPCIntrinsics.h` include loop | **PASS** (`Mach-O 64-bit object x86_64`) |
| 15 | `tu/d3d9/state.cpp` | `/TP /O2 /Oc` | — | **FAIL** | `ppcintrinsics.h` <-> `PPCIntrinsics.h` include loop | **PASS** (`Mach-O 64-bit object x86_64`) |

---

## 3. Exact Failure Snippets & Root Causes

### Failure Pattern A: APFS Case-Insensitive `#include_next` Recursion (9 / 15 TUs)

Affected units: `aim_assist.cpp`, `camera.cpp`, `color_math.cpp`, `game_time.cpp`, `hkArray.cpp`, `hkError.cpp`, `hkMemory.cpp`, `initialize.cpp`, `state.cpp`.

Exact compiler output snippet (`tu/d3d9/state.cpp`):
```text
In file included from /Users/ibm/projects/halo3/halo-3-reloaded/tu/d3d9/state.cpp:3:
In file included from /Users/ibm/projects/halo3/halo-3-reloaded/port/sdk/xbox-api/include/xtl.h:43:
In file included from /Users/ibm/projects/halo3/halo-3-reloaded/port/sdk/xbox-api/include/d3d9.h:36:
In file included from /Users/ibm/projects/halo3/halo-3-reloaded/port/sdk/include/PPCIntrinsics.h:11:
In file included from /Users/ibm/projects/halo3/halo-3-reloaded/port/sdk/xdk-compat/include/xbox/ppcintrinsics.h:2:
In file included from /Users/ibm/projects/halo3/halo-3-reloaded/port/sdk/include/PPCIntrinsics.h:11:
In file included from /Users/ibm/projects/halo3/halo-3-reloaded/port/sdk/xdk-compat/include/xbox/ppcintrinsics.h:2:
...
```

**Root Cause:**  
- `port/sdk/include/ppcintrinsics.h:11` uses `#include_next <ppcintrinsics.h>` to forward to `port/sdk/xbox-api/include/ppcintrinsics.h`.
- `port/sdk/xdk-compat/include/xbox/PPCIntrinsics.h:2` is a Linux case-sensitivity forwarder containing `#include <ppcintrinsics.h>`.
- On case-sensitive Linux ext4, `#include_next <ppcintrinsics.h>` skips `PPCIntrinsics.h` and lands in `xbox-api/include/ppcintrinsics.h`. On case-insensitive macOS APFS, `#include_next <ppcintrinsics.h>` resolves to `xdk-compat/include/xbox/PPCIntrinsics.h`, whose `#include <ppcintrinsics.h>` restarts the search at `port/sdk/include/ppcintrinsics.h`, looping until the preprocessor nesting limit.
- `port/sdk/include/vectorintrinsics.h` <-> `port/sdk/xdk-compat/include/xbox/VectorIntrinsics.h` has the identical case-collision hazard on APFS.

### Failure Pattern B: Win64 COFF `@SECREL32` TLS Relocation in Mach-O Backend (1 / 15 baseline; 3 / 15 total)

Affected units: `tu/blamlibxbox/game_globals.cpp` (and `tu/blamlibxbox/aim_assist.cpp`, `tu/blamlibxbox/game_time.cpp` once Pattern A is bypassed).

Exact compiler output snippet (`tu/blamlibxbox/game_globals.cpp`):
```text
<unknown>:0: error: unsupported symbol modifier in relocation
error: cannot compile inline asm
<unknown>:0: error: unsupported symbol modifier in relocation
error: cannot compile inline asm
<unknown>:0: error: unsupported symbol modifier in relocation
error: cannot compile inline asm
<unknown>:0: error: unsupported symbol modifier in relocation
error: cannot compile inline asm
4 errors generated.
```

**Root Cause:**  
`include/memory/tls_globals.h` declares `extern __declspec(thread)` globals (`game_globals`, `player_data`, `game_time_globals`, etc.), which emit LLVM IR `thread_local` globals:
```llvm
@"?game_globals@@3PEAUgame_globals_storage@@EA" = external thread_local local_unnamed_addr global ptr, align 8
```
Because the rewritten module target triple is `x86_64-pc-windows-msvc19.33.0-macho` (OS=`windows`), LLVM's X86 backend lowers `thread_local` accesses to Windows COFF TLS instructions:
```asm
movl __tls_index(%rip), %eax
movq %gs:88, %rdx
movq "_?game_globals@@3PEAUgame_globals_storage@@EA"@SECREL32(%rax), %rdx
```
Mach-O does not support `@SECREL32` COFF section-relative relocations, causing the integrated assembler to fail.  
*(Verification note: compiling `game_globals.cpp` with `-femulated-tls` passed to both step 1 and step 2 produced a valid `Mach-O 64-bit object x86_64` referencing `___emutls_get_address` and `___emutls_v.*`, though calling-convention compatibility of `___emutls_get_address` across MS-ABI and Darwin runtime must be explicitly designed before enabling it.)*

### Failure Pattern C (Fixed in `3b5430f`): Function-Level `comdat` Clauses in LLVM IR

Observed during diagnostic compilation of `tu/hkbase/hkError.cpp` and `tu/hkbase/hkMemory.cpp` before `3b5430f`:
```text
.../unit_macho.ll:188:153: error: use of undefined comdat '$??_Gphys_err_stream@@UEAAPEAXI@Z'
  188 | define linkonce_odr noundef ptr @"??_Gphys_err_stream@@UEAAPEAXI@Z"(ptr noundef align 4 dereferenceable_or_null(24) %0, i32 noundef %1) unnamed_addr #5 comdat align 2 {
```

**Root Cause & Fix:**  
Global variables carry `, comdat` (with a leading comma), whereas `define` function headers carry ` comdat` / ` comdat($sym)` (space-separated, no comma). Added `strip_define_comdat()` in [`tools/ms-macho-compile.sh`](../tools/ms-macho-compile.sh) (`3b5430f`), resolving both `hkError.cpp` and `hkMemory.cpp`.

---

## 4. LLVM IR Edge-Case Audit (All 15 TUs)

Scanning the `--target=x86_64-pc-windows-msvc-elf` LLVM IR across all 15 TUs (with `xdk-compat` omitted so all 15 emit IR):

| Edge Case | Count / Presence Across 15 TUs | Notes |
| --- | --- | --- |
| `$... = comdat` / `, comdat` / `define ... comdat` | Present in 7 TUs (`compress`, `aim_assist`, `game_time`, `hkError`, `hkMemory`, `initialize`, `state`) | All stripped cleanly by `ms-macho-compile.sh` after `3b5430f` |
| `dllimport` / `dllexport` | **0** across all 15 TUs | `_STATIC_CPPLIB` and `PORT_ZERO_XDK=1` avoid DLL imports here |
| `@llvm.global_ctors` | **1** (`tu/blamlibxbox/game_time.cpp`) | Needs verification once TLS lowering is chosen |
| Custom `section "..."` | **0** across all 15 TUs | Not hit in this 15-TU sample (full-tree sweep may still encounter COFF section names like `.CRT$XCU`) |
| `thread_local` (`__declspec(thread)`) | Present in 3 TUs (`aim_assist`: 7, `game_time`: 6, `game_globals`: 2) | Fails Mach-O lowering (`@SECREL32`) without emulated TLS or Darwin TLV shim |

---

## 5. Recommended Next Steps (R2)

1. **Darwin include path / `xdk-compat` handling:** In the Darwin CMake configuration, omit `port/sdk/xdk-compat/include/xbox` when building against clean-room `port/sdk/xbox-api/include` (which already uses lowercase header names matching `#include_next`), or create Darwin-safe shim headers so APFS never hits `#include_next` <-> `#include` cycles.
2. **TLS ABI decision:** Evaluate `-femulated-tls` (with an MS-ABI-annotated `___emutls_get_address` or `-mstackrealign` bridge in `port/sdk/`) vs. rewriting `tls_globals.h` TLS accessors for Darwin.
3. **Full-tree sweep:** Once steps 1–2 are resolved, sweep all `tu/**/*.cpp` in `halo-3-reloaded` to catch any remaining IR edge cases (`.CRT$*` section names, `dllimport`, `__try` SEH, `global_ctors`).
