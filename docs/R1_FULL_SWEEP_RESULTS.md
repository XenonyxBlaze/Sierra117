# R1 Full 1,097-TU `halo-3-reloaded` -> Mach-O Compilation Sweep Results

**Date:** December 18, 2026  
**Branch:** `feat/macho-toolchain`  
**Compiler / Host:** Apple Clang `21.0.0` (`clang-2100.1.1.101`, `x86_64-apple-darwin25.6.0`), macOS `26.7.3` (APFS case-insensitive)  
**Sweep Script:** [`tools/sweep_all_tus.sh`](../tools/sweep_all_tus.sh) (`xargs -P16`)  
**Wrapper:** [`tools/ms-macho-compile.sh`](../tools/ms-macho-compile.sh)  
**TLS Runtime & Test:** [`port/sdk/runtime/emutls_darwin.c`](../port/sdk/runtime/emutls_darwin.c), [`tests/test_emutls.sh`](../tests/test_emutls.sh)

---

## 1. Executive Summary

Following the `-femulated-tls` Mach-O lowering update in `tools/ms-macho-compile.sh`, `port/sdk/runtime/emutls_darwin.c`, and APFS `xdk-compat` omission (`0beef47`), all **1,097** translation units in `/Users/ibm/projects/halo3/halo-3-reloaded/tu/` were compiled in parallel (`-P16`) to `Mach-O 64-bit object x86_64` object files:

| Run | Configuration | Pass / Total | Fail / Total | Elapsed |
| --- | --- | --- | --- | --- |
| **15-TU Gate** (`test_reloaded_tu_compile.sh`) | `-femulated-tls`, no `xdk-compat` | **15 / 15** | 0 / 15 | — |
| **Full Sweep Run 1** (pre-section-rewrite, no `port_seh.h`) | `-femulated-tls`, no `xdk-compat` | **1,095 / 1,097** (99.82%) | 2 / 1,097 | 84.18s |
| **Full Sweep Run 2** (with COFF section rewrite `2946631` + `port_seh.h`) | `-femulated-tls`, COFF section -> Mach-O rewrite, `-include port_seh.h`, no `xdk-compat` | **1,097 / 1,097** (100.00%) | 0 / 1,097 | 87.38s |

Every produced `.o` in Run 2 was verified by `file -b` as **`Mach-O 64-bit object x86_64`**.

---

## 2. Emulated TLS Verification (`tests/test_emutls.sh`)

Before the full sweep, `tests/test_emutls.sh` compiled two MS-ABI C++ TUs (`extern __declspec(thread) int g_tls_a;`, `__declspec(thread) int g_tls_b = 77;`, and a 32-byte aligned TLS struct) via `tools/ms-macho-compile.sh`, compiled `port/sdk/runtime/emutls_darwin.c` under `-Wall -Wextra -Werror -mstackrealign -fms-extensions -fno-builtin`, linked with a 2-thread Darwin C harness via Apple `ld`, and verified:

```text
PASS test_emutls: t1 init=(0,77) post=(101,102), t2 init=(0,77) post=(201,202), main=(0,77)
```

- `emutls_darwin.c` defines `PORT_MS_ABI void *__emutls_get_address(struct __emutls_object *)`, `PORT_MS_ABI void __dyn_tls_on_demand_init(void)`, `int _tls_index = 0`, and `___emutls_v.__tls_guard` (emitted by MSVC frontend for `extern __declspec(thread)` accesses).

---

## 3. Categorized Failure Patterns Found in Run 1 (2 / 1,097 TUs)

Run 1 uncovered **2** distinct failures across the entire 1,097-TU codebase:

### Pattern 1 (1 TU): Single-Token COFF Section Specifier in Mach-O Backend
- **Affected TU:** `tu/blamlibxbox/bink_playback.cpp` (line 1133: `#pragma code_seg(push, "BINK")`)
- **LLVM IR emitted:**
  ```llvm
  define void @bink_thread_work_function(ptr noundef %0, i32 noundef %1, i32 noundef %2) local_unnamed_addr #2 section "BINK" {
  ```
- **Error:**
  ```text
  fatal error: error in backend: Global variable 'bink_thread_work_function' has an invalid section specifier 'BINK': mach-o section specifier requires a segment and section separated by a comma.
  ```
- **Resolution (`2946631`):** Updated `tools/ms-macho-compile.sh` (`macho_section_name`, `rewrite_define_header`, `rewrite_global_section`) to rewrite any single-token COFF section specifier without a comma (e.g. `section "BINK"` -> `section "__TEXT,BINK"`, `.rdata*` -> `__TEXT,__const`, global `.CRT$*` / custom sections -> `__DATA,<sanitized_16>`). Verified on both a synthetic `.CRT$XCU` / `.rdata$custom` / `BINK` test and `tu/blamlibxbox/bink_playback.cpp`.

### Pattern 2 (1 TU): Win64 SEH (`__try` / `__except`) Without `port_seh.h`
- **Affected TU:** `tu/blamlibxbox/threads.cpp` (lines 188 and 220: `__try` / `__except`; `SetThreadName` and `thread_execute_start_routine`)
- **LLVM IR emitted:** `@__C_specific_handler`, `catchpad`, `@llvm.localescape`, `@llvm.eh.recoverfp`
- **Error:**
  ```text
  <unknown>:0: error: unsupported relocation of undefined symbol 'Lthread_execute_start_routine$parent_frame_offset'
  error: cannot compile inline asm
  ```
- **Resolution:** Added `-include "$RELOADED_ROOT/port/sdk/include/port_seh.h"` to `HALO3_FLAGS` in `tools/sweep_all_tus.sh`, matching `halo-3-reloaded/port/build/CMakeLists.txt` (which already force-includes `port_seh.h` for non-Windows targets because neither Linux ELF nor Darwin Mach-O has a Win64 SEH runtime).

---

## 4. Verification Summary After All Fixes

- `bash tests/test_emutls.sh`: **PASS** (`t1 init=(0,77) post=(101,102), t2 init=(0,77) post=(201,202), main=(0,77)`)
- `bash tools/test_reloaded_tu_compile.sh`: **15/15 passed, 0/15 failed**
- `bash tools/sweep_all_tus.sh` (`-P16`): **1097/1097 passed, 0/1097 failed** in **87.38s**
