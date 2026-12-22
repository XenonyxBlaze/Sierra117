# Cycle 1 Report (`halo-3-macos`)

**Date:** December 18, 2026  
**Host:** MacBook Pro `x86_64` (Intel Core i9-9980HK, 32 GiB RAM, AMD Radeon Pro 5300M 4 GB Metal 3, macOS 26.7.3)  
**Workflow:** Tech Lead / Integrator (`main`) + 4 parallel low-context feature workers in isolated git worktrees (`/Users/ibm/projects/halo3/worktrees/*`).

---

## 1. Executive Summary

Cycle 1 successfully validated retail Halo 3 asset extraction, core Darwin runtime primitives, a compiling/running Metal 3 GPU backend scaffold on the Radeon Pro 5300M, and real `halo-3-reloaded` C++ translation-unit lowering to Mach-O. All 4 feature branches were verified on `main` via `--no-ff` merges, and both sibling repositories (`halo-3-recomp`, `halo-3-reloaded`) remain completely untouched.

---

## 2. Feature Workstream Results

### A. `feat/iso-extractor` (ISO & Asset Engineer) — **PASSED**
- **Deliverables:** [`tools/xiso.py`](../tools/xiso.py), [`tools/verify_disc.sh`](../tools/verify_disc.sh)
- **Commits:** `ad74a80`, `c19ec45`
- **Verification (`bash tools/verify_disc.sh local/disc`):**
  - Detected XGD2 retail partition (`0x0FD90000`) in `/Users/ibm/Downloads/Halo 3 [RF][ENG].iso`.
  - Extracted **167 files** (**6,109,969,470 bytes / 5.69 GiB**) cleanly into `local/disc/` (git-ignored; `git ls-files local/` = `0`).
  - `default.xex` (8,929,280 bytes) SHA-1: `927a8c49062a55179d84116e33f8a5a0b3db13c1` — **exact retail match**.
  - Verified presence of `maps/mainmenu.map` (55,234,560 B), `maps/shared.map` (195,923,968 B), `maps/campaign.map` (542,720,000 B), and all 25 retail `.map` files (`005_intro.map` through `130_epilogue.map` + 11 multiplayer maps).

### B. `feat/macho-toolchain` (Toolchain & ABI Engineer) — **PASSED WITH R1 FINDINGS**
- **Deliverables:** [`cmake/toolchains/x86_64-apple-darwin.cmake`](../cmake/toolchains/x86_64-apple-darwin.cmake), [`tools/ms-macho-compile.sh`](../tools/ms-macho-compile.sh), [`tools/test_reloaded_tu_compile.sh`](../tools/test_reloaded_tu_compile.sh), [`docs/R1_TU_COMPILE_RESULTS.md`](R1_TU_COMPILE_RESULTS.md)
- **Commits:** `0d91feb`, `3b5430f` (fixed function-level `define ... comdat` stripping), `e21dc46`
- **Verification (`bash tools/test_reloaded_tu_compile.sh`):**
  - **5 / 15 passed** with default `halo-3-reloaded` include list (`tu/zlibxbox/*`, verified `Mach-O 64-bit object x86_64`).
  - **12 / 15 passed** diagnostically when omitting `port/sdk/xdk-compat/include/xbox` (including `/J` `-funsigned-char` and C++ vtables/deleting destructors in `hkbase` and `d3d9`).
  - **Two concrete macOS blockers isolated for Cycle 2:**
    1. **APFS case-insensitive `#include_next` loop (9/15 baseline):** `port/sdk/include/ppcintrinsics.h` <-> `port/sdk/xdk-compat/include/xbox/PPCIntrinsics.h` recurses on case-insensitive APFS (`vectorintrinsics.h` has the same hazard).
    2. **COFF `@SECREL32` TLS relocation (3/15 total):** `extern __declspec(thread)` (`thread_local`) globals in `include/memory/tls_globals.h` emit Windows COFF `@SECREL32` relocations under `x86_64-pc-windows-msvc-macho`. (`-femulated-tls` compiled `game_globals.cpp` cleanly to Mach-O in a diagnostic check, pending ABI/runtime design in Cycle 2.)

### C. `feat/darwin-runtime-core` (Darwin Runtime Engineer) — **PASSED**
- **Deliverables:** [`port/sdk/kernel/time_darwin.c`](../port/sdk/kernel/time_darwin.c), [`port/sdk/kernel/fibers_darwin.c`](../port/sdk/kernel/fibers_darwin.c), [`port/sdk/runtime/config_darwin.c`](../port/sdk/runtime/config_darwin.c), [`port/sdk/runtime/gpu_host_darwin.c`](../port/sdk/runtime/gpu_host_darwin.c), [`port/sdk/runtime/crash_darwin.c`](../port/sdk/runtime/crash_darwin.c), [`port/sdk/runtime/vulkan_host_darwin.c`](../port/sdk/runtime/vulkan_host_darwin.c), [`port/sdk/xam/locale_darwin.c`](../port/sdk/xam/locale_darwin.c), [`tests/test_darwin_core.c`](../tests/test_darwin_core.c), [`tests/run_darwin_core_tests.sh`](../tests/run_darwin_core_tests.sh)
- **Commits:** `4e33d5f`, `be7f5c8`, `8ceeebd`
- **Verification (`bash tests/run_darwin_core_tests.sh`):**
  - All 7 `.c` modules compiled with `-Wall -Wextra -Werror -mstackrealign -fms-extensions -fno-builtin`.
  - Unit tests passed: `time_darwin` (`freq=50000000`, `2ms_elapsed=2.314ms`), `fibers_darwin` (1,000 ping-pong `SwitchToFiber` calls with TLS preservation), `config_darwin`, `locale_darwin`, `gpu_host_darwin` (`cpus=16`), `crash_darwin` (`poison_hits=1` via `SIGSEGV`/`SIGBUS` `mprotect` handler), `vulkan_host_darwin`.

### D. `feat/metal-backend-scaffold` (Metal 3 Graphics Engineer) — **PASSED**
- **Deliverables:** [`port/sdk/d3d/metal_backend.h`](../port/sdk/d3d/metal_backend.h), [`port/sdk/d3d/metal_backend.mm`](../port/sdk/d3d/metal_backend.mm), [`tests/test_metal_backend.mm`](../tests/test_metal_backend.mm), [`tests/run_metal_backend_test.sh`](../tests/run_metal_backend_test.sh)
- **Commits:** `865d3a0`, `7738d8c`, `f479721`
- **Verification (`bash tests/run_metal_backend_test.sh`):**
  - Compiled cleanly with zero warnings (`-Wall -Wextra -Wno-unused-parameter -std=c++17 -fobjc-arc -fno-exceptions -fno-rtti`).
  - Selected **AMD Radeon Pro 5300M** (`Metal 3.0`, discrete, `argbuf tier 2`, `BC=1`, `D24S8=1`). Also verified `HALO3_METAL_DEVICE=0` selects Intel UHD 630 with automatic `Depth24Unorm_Stencil8` → `Depth32Float_Stencil8` fallback.
  - Executed buffer create/map/write/read/unmap/destroy + RGBA8 & BC1 `MTLTexture` + `MTLTextureView` creation cleanly (`allocations=4 immediate_submits=2`).

---

## 3. Blockers & Cleanroom Verification

- **MacPorts installs deferred:** `sudo` requires an interactive password (`SUDO_NEEDS_PASSWORD`), so `SDL3`, `odin`, `spirv-cross`, `shaderc`, `MoltenVK`, and `llvm-22` were not installed in Cycle 1.
- **Cleanroom check:** `git ls-files local/` returned `0` tracked files.
- **Upstream repos:** `halo-3-recomp` (`native-port`) and `halo-3-reloaded` (`master`) have zero modifications.
- **Persistent worktrees:** All 4 worktrees remain intact under `/Users/ibm/projects/halo3/worktrees/` for Cycle 2.
