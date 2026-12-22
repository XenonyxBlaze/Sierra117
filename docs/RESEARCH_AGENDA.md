# Research Agenda (`R1`–`R5`)

Before full implementation, the following concrete technical unknowns must be resolved through targeted experiments. Each item specifies a **question**, **hypothesis**, **experiment**, **success criterion**, and **fallback**.

---

## `R1` — MS-ABI → Mach-O Compilation, ThinLTO & Linker Behavior

### `R1.1` Multi-TU LLP64 IR Lowering, COMDAT Stripping & Scale Across 1,097 Units
- **Question:** Does compiling the C++ frontend with `--target=x86_64-pc-windows-msvc-elf` (to preserve LLP64 `sizeof(long) == 4`), stripping COMDAT metadata, rewriting `e-m:e-` → `e-m:o-` and triple → `-macho`, and lowering to Mach-O scale cleanly across all 1,097 `tu/*.cpp` files without symbol collisions, broken debug info, or missing inline instantiations?
- **Hypothesis:** `linkonce_odr` functions, inline globals, and vtables (`??_7...`) lower to Mach-O coalesced weak symbols (`S`/`T`), which Apple `ld` (or `ld64.lld`) merges identically to ELF COMDATs.
- **Experiment:** Run `spikes/01_msabi_macho_spike.sh` (multi-TU vtable test), then test an LLVM IR filter script on a representative subset of `tu/` (including `tu/blamlibxbox`, `tu/hkbase`, `tu/d3d9` with inline functions listed in `port/build/cross-unit-inline.txt`).
- **Success Criterion:** Zero `duplicate symbol` or `undefined symbol` errors caused by COMDAT removal; `cross-unit-inline.txt` `-force-attribute=...:noinline` flags work on Mach-O IR.
- **Fallback:** Use upstream LLVM's `llvm-lto2` (`x86_64-pc-windows-msvc-macho` bitcode merged into a single Mach-O object before linking, mirroring `port/build/lto-ms-elf.sh`).

### `R1.2` Apple `ld` vs `ld64.lld` for `/force:multiple` & `main` Wrapping
- **Question:** `halo-3-reloaded` links with `--allow-multiple-definition` on Linux (`link-stage1.sh:148`) because the Xbox build places some globals/functions by address. How does Apple `ld` vs `ld64.lld` handle duplicate strong definitions and wrapping `main`?
- **Hypothesis:** Apple `ld` rejects duplicate strong definitions unless `-Wl,-multiply_defined,suppress` (or `ld64.lld` with `-Wl,-mllvm` / dead-stripping) is used, or `tu/` duplicates are isolated.
- **Experiment:** Audit `halo-3-reloaded` duplicate symbol list during a Linux/trial link log and test Apple `ld` flags vs MacPorts `ld64.lld`.
- **Success Criterion:** Clean final link of all `halo3_game` + `halo3_sdk` objects with deterministic symbol resolution.
- **Fallback:** Use `ld64.lld` from MacPorts `lld` or resolve the finite set of duplicate definitions via weak/exclude lists at the IR stage.

### `R1.3` Mach-O Data Poisoning & Constructor Ordering
- **Question:** Does `port_protect_poisoned_data()` (`mprotect(..., PROT_NONE)`) + `SIGSEGV`/`SIGBUS` handling work identically on macOS Mach-O sections (`__DATA` page alignment), and does `__attribute__((constructor(101)))` reliably precede C++ static initializers?
- **Hypothesis:** On macOS `x86_64`, page size is 4 KiB; `stubgen` aligning poisoned data blocks to 4 KiB in `__DATA,__h3poison` lets `mprotect(PROT_NONE)` trap any accidental read/write cleanly.
- **Experiment:** Test `mprotect(PROT_NONE)` on a 4 KiB-aligned Mach-O data symbol and verify signal handler catches `SIGBUS`/`SIGSEGV` with the faulting address in `ucontext_t`.
- **Success Criterion:** Faulting address and symbol name logged reliably in `crash_darwin.c`.

---

## `R2` — Metal 3 & AMD Radeon Pro 5300M GPU Architecture

### `R2.1` Descriptor & Argument Buffer Strategy Under `MTLArgumentBuffersTier.tier2`
- **Question:** Should `metal_backend.mm` start with direct non-BDA bindings (`caps.buffer_device_address = 0`: `setVertexBuffer`/`setFragmentBuffer` + `setFragmentTextures:withRange:` / `setFragmentSamplers:withRange:`) or immediately use Metal **Tier 2** `MTLArgumentEncoder` + `MTLBuffer.gpuAddress` (`caps.buffer_device_address = 1`, `xenos_abi6`) for `gpu_backend.h`'s bind group 0 (6 constant blocks) and bind group 1 (up to 128 sampled textures + 192 sampler variants)?
- **Hypothesis:** Direct bindings (`caps.buffer_device_address = 0`) are simpler and lower-risk for Phase 3 bring-up (note `vulkan_device.cpp` caps actual textures written per draw at `k_max_texture_images = 96`, under Metal's 128-texture limit), while **Tier 2 Argument Buffers** (`rawValue = 1`, confirmed on both Radeon Pro 5300M and Intel UHD 630) unlock `gpuAddress` BDA and bindless `xenos_abi6` in Phase 4 — and also enable MoltenVK `VK_KHR_buffer_device_address` testing.
- **Experiment:** Query `MTLDevice` texture/sampler slot limits and benchmark direct `setFragmentTextures` vs Tier 2 `MTLArgumentEncoder` (`gpuAddress`) for 1,500+ draws/frame.
- **Success Criterion:** Zero out-of-range binding errors and <2 ms CPU draw-encoding overhead per frame on i9-9980HK.
- **Fallback:** Compact active sampler/texture indices in shader metadata (remap sparse 0..191 sampler table indices to 0..15 per-shader slots) under direct bindings.

### `R2.2` Xenos `RECTLIST` & Water Tessellation Visual Parity
- **Question:** Do `vulkan_device.cpp`'s CPU `rect_extrapolate_element()` + vertex-shader `RECTLIST` fallback handle **every** `D3DPT_RECTLIST` draw in Halo 3 (including non-affine shaders, UI, bloom, shadows), and does Metal 3 `[[patch(triangle, 3)]]` match Xenos adaptive water tessellation?
- **Hypothesis:** Screen-space quads are affine and handled by CPU/VS 4th-vertex expansion; water patches map cleanly to Metal `MTLTessellationPartitionModeFractionalEven` with CPU-computed edge factors from `vulkan_device.cpp:10608`.
- **Experiment:** Catalog all `D3DPT_RECTLIST` shaders in a Halo 3 shader pack and build a standalone Metal test harness drawing a `water_shading` patch + screen quad.
- **Success Criterion:** Pixel-accurate quad rendering and smooth animated water tessellation on Radeon Pro 5300M.

### `R2.3` 4 GB VRAM Budget & Pipeline Warm-Up Timing
- **Question:** What is the peak VRAM footprint of Halo 3 at 1x (1152×640), 1.5x, and 2x (2304×1280) render scales on the 4 GB AMD Radeon Pro 5300M, and how fast does `MTLDevice newRenderPipelineState` compile ~2,000+ Xenos pipelines?
- **Hypothesis:** 1x and 2x fit comfortably inside 4 GB VRAM if staging rings are capped at 16 MiB/frame and unused map textures are evicted; `MTLBinaryArchive` cuts warm launch time to <1 s, while cold compilation takes ~10–30 s on 16 threads.
- **Experiment:** Measure `device.currentAllocatedSize` during heavy campaign scenes (e.g., The Ark / The Covenant) and time cold vs `MTLBinaryArchive` pipeline creation.
- **Success Criterion:** No `OutOfMemory` or macOS GPU watchdog resets (`kIOAccelerator` timeout) during cold warmup or 2x gameplay.

---

## `R3` — Xenos Microcode → MSL Shader Translation

### `R3.1` Best Translation Path: `SPIRV-Cross` vs Direct MSL vs `metal-shaderconverter`
- **Question:** Which translation path produces the fastest, cleanest, most faithful MSL for Halo 3's Xenos shaders?
  - Path A: `xenos_spirv` (SPIR-V v3) → `SPIRV-Cross` → MSL
  - Path B: Direct MSL backend inside `port/tools/xenos_spirv`
  - Path C: `shaderpack` DXIL v4 → Apple `metal-shaderconverter`
- **Hypothesis:** **Path A (`SPIRV-Cross`)** is fastest to bring up because `xenos_spirv` already outputs valid Vulkan SPIR-V and `SPIRV-Cross` is battle-tested in MoltenVK and `SDL_GPU` for `dFdx`/`dFdy`, depth-compare samplers, cube/array sampling, and `discard` (`demote_to_helper_invocation`). Path B offers ultimate control over Metal Tier 1 binding compactness if SPIRV-Cross hits edge cases.
- **Experiment:** Run `SPIRV-Cross --msl --msl-version 30000` across every shader extracted from `mainmenu.map` and `010_jungle.map` (Sierra 117), then compile every generated `.metal` file with `xcrun metal` and log error/warning rates.
- **Success Criterion:** 100% of shaders in `mainmenu` and `Sierra 117` compile cleanly through Apple's `metal` compiler with zero semantic regressions (especially D3D9 `0 * NaN = 0` semantics and PWL gamma).

---

## `R4` — Darwin Kernel, Fibers & SDL3 Integration

### `R4.1` `mach_vm_remap` 3-View Aliasing & Fiber Stack Safety
- **Question:** Does `mach_vm_remap` cleanly alias a 512 MiB physical pool across `0xA0000000`, `0xC0000000`, and `0xE0000000 + 0x1000` inside a 4 GiB reservation on macOS 26.7.3, and does `port_fiber_swap` (`fibers_linux.c`) work safely with Darwin TLS (`__thread`) and macOS stack unwinding?
- **Hypothesis:** `mach_vm_remap` with `VM_FLAGS_FIXED | VM_FLAGS_OVERWRITE` aliases physical pages cleanly (`spikes/03_mach_vm_alias_spike.c`), and `port_fiber_swap` swaps callee-saved GPRs + `mxcsr` + `x87_cw` identically on Darwin `x86_64`.
- **Experiment:** Run `spikes/03_mach_vm_alias_spike.c`, then build a multi-threaded fiber-switch stress test touching `__thread` variables before and after `port_fiber_swap`.
- **Success Criterion:** 100,000+ fiber switches across threads with zero TLS corruption or crashes.

### `R4.2` Futex Replacement (`ulock` vs `os_sync_wait_on_address`)
- **Question:** `kernel_linux.c` uses `SYS_futex` (`FUTEX_WAIT_PRIVATE` / `FUTEX_WAKE_PRIVATE`) heavily for Xbox critical sections and kernel events. What is the lowest-latency public Darwin equivalent?
- **Hypothesis:** macOS 14.4+ provides public `<os/os_sync_wait_on_address.h>` (`os_sync_wait_on_address` / `os_sync_wake_by_address_any` / `all`), avoiding private `__ulock_wait` SPIs altogether!
- **Experiment:** Verify `<os/os_sync_wait_on_address.h>` availability in Xcode 26.5 SDK (`MACOSX_DEPLOYMENT_TARGET=15.0` or `14.4`) and benchmark contention latency against `pthread_mutex`/`pthread_cond`.
- **Success Criterion:** Public API compiles cleanly with zero private-SPI App Store/Gatekeeper flags and matches Linux futex wait/wake semantics.

---

## `R5` — Build Tooling, Legal & Oracle Verification

### `R5.1` Native macOS `odin` Build of `halo-3-reloaded` Tools
- **Question:** Do `port/tools/{xiso,xex2pe,xenos_spirv,shaderpack,stubgen,datagen}` compile and run natively on macOS `x86_64` once Odin is installed?
- **Experiment:** Install `odin` (via MacPorts or upstream macOS release), build all 6 tools, and run `xex2pe` + `shaderpack` on a local retail disc dump.
- **Success Criterion:** All 6 tools execute natively on macOS with no Docker container required for daily iteration.

### `R5.2` License Audit Before Upstream Code Import
- **Question:** `halo-3-reloaded/LICENSE` includes Aaron Summers's Amended MIT License (lines 67–72) alongside Jordan's permissive attribution license. What are the exact boundaries between cleanroom headers/tools and upstream `tu/` code if `halo-3-macos` is ever distributed publicly?
- **Action:** Keep `halo-3-macos` strictly as a **build/port layer & patchset** (or clearly document license obligations in `NOTICE.md`) until legal terms are reviewed.
