# Target Architecture: `halo-3-macos`

This document defines the architecture to achieve **true native 64-bit Halo 3 gameplay on macOS (`x86_64` + Metal 3)**, alongside an optional fast-track macOS oracle path.

---

## 1. High-Level System Block Diagram

```text
+-----------------------------------------------------------------------------+
|                        Halo 3 Decompiled C++ (tu/)                          |
|     1,097 translation units (x86_64-pc-windows-msvc-elf -> IR -> Mach-O)    |
|   + Clean-Room Xbox API Headers (port/sdk/xbox-api) + port/sdk/*/*.cpp      |
+--------------------------------------+--------------------------------------+
                                       |  PORT_MS_ABI / -mstackrealign
                                       v
+-----------------------------------------------------------------------------+
|                     Native Host Runtime & Data Layer                        |
|  - port/data/: Load-time .map byte-swapper, texture/geometry converters     |
|  - port/sdk/kernel/: mach_vm_remap / ulock / x86_64 asm fibers / Mach time  |
|  - port/sdk/runtime/: SDL3 window, input, audio + CoreText HD fonts         |
|  - port/sdk/audio & bink: Clean-room XMA2 & Bink decoders -> SDL3 audio     |
+--------------------------------------+--------------------------------------+
                                       |  gpu_backend.h (caps.bda = 0)
                                       v
+-----------------------------------------------------------------------------+
|                   Native Metal 3 Backend (metal_backend.mm)                 |
|  - Xenos Frontend (vulkan_device.cpp) with VS RECTLIST & CPU/Metal water    |
|  - Precompiled Shader Pack (Xenos -> SPIR-V -> SPIRV-Cross -> MSL / AIR)    |
|  - MTLBinaryArchive persistent pipeline cache on AMD Radeon Pro 5300M       |
+-----------------------------------------------------------------------------+
```

---

## 2. MS-ABI → Mach-O Compilation & Link Pipeline

`halo-3-reloaded`'s `tu/` and `port/sdk/*/*.cpp` rely on **Win64 MS C++ ABI** (`sizeof(long) == 4`, MS struct layout, MS vtable layout, MS name mangling).

### Why the Linux Pipeline Differs
On Linux, `halo-3-reloaded` compiles with `--target=x86_64-pc-windows-msvc-elf`, renames `@` → `!` in symbol names (`elf-names.sh`) to avoid ELF symbol-version parsing, and uses `llvm-lto2` + `ld.lld`.

### The macOS Mach-O Pipeline
1. **No `@` → `!` symbol renaming needed:** Mach-O linkers (`ld` and `ld64.lld`) treat `@` inside C++ mangled names (`_?calc@Foo@@UEAAHH@Z`) as literal identifier characters, not symbol versions.
2. **Workaround for Apple Clang `msvc-macho` LP64 & Mach-O COMDAT crash:**
   Direct compilation with `clang++ --target=x86_64-pc-windows-msvc-macho -c` has two blockers in Apple Clang 21.0.0:
   - It defaults to **LP64 (`sizeof(long) == 8`)** instead of Windows/Xbox **LLP64 (`sizeof(long) == 4`)**.
   - It fails in the backend on virtual classes:
   ```text
   fatal error: error in backend: MachO doesn't support COMDATs, '??_7Foo@@6B@' cannot be lowered.
   ```
   **Solution (verified in `spikes/01_msabi_macho_spike.sh`):** Emit LLVM IR with `--target=x86_64-pc-windows-msvc-elf` (true LLP64 `sizeof(long) == 4`, matching `halo-3-reloaded`'s Linux frontend), strip COMDAT declarations (`$... = comdat ...`) and COMDAT attributes (`, comdat(...)`), rewrite `target datalayout` `e-m:[ew]-` → `e-m:o-` and `target triple` → `x86_64-pc-windows-msvc19.33.0-macho`, and compile the IR with `clang++ --target=x86_64-pc-windows-msvc-macho -x ir -Wno-override-module -c`. LLVM preserves `linkonce_odr` linkage, which lowers to Mach-O `.weak_definition` coalesced symbols (`S` / `T`) that Apple `ld` coalesces across TUs.
   *(Alternative to evaluate in Research `R1`: upstream LLVM `llvm-lto2` or an LLVM pass plugin that strips COMDATs in-process without intermediate `.ll` files.)*
3. **Host-ABI Bridge (`port_abi.h`):**
   - `halo3_runtime`, `halo3_data`, and `halo3_gpu` compile with `--target=x86_64-apple-darwin` + `-mstackrealign`.
   - Functions called across the boundary use `PORT_MS_ABI` (`__attribute__((ms_abi))`).
4. **CRT / Math Symbol Redirection (`ms_libc_darwin64.map`):**
   - Equivalent to `ms_libc_linux64.map`: redirect MS-ABI CRT/libm references (`malloc`, `memcpy`, `sinf`, `fopen`, etc.) to `__ms_*` host wrappers so MS-ABI `FILE*` / `errno` / `wchar_t` (2-byte vs 4-byte) never collide with `libSystem.B.dylib`.
   - Mach-O symbol names have a leading `_`, handled in `stubgen` (`macho64` target) and symbol alias maps.
5. **Entry Hook & Constructors:**
   - Linux uses `-Wl,--wrap=main` (`entry_linux.c`). On macOS, Apple `ld` has no `--wrap` flag for non-lazy symbols in the same way; instead, either:
     - Rename the game's `main` at the IR/header boundary (`#define main port_game_main` or symbol rename in IR/obj), and let `entry_darwin.c` define the real `main()`, **or**
     - Use `ld64.lld` / `nlist` alias. Renaming `main` → `_port_game_main` in the game TU header is zero-magic and portable.
   - Early initialization uses `__attribute__((constructor(101)))` (`__DATA,__mod_init_func`), which runs before plain C++ global constructors.
6. **Stage-1 Link & `stubgen` (`macho64`):**
   - Extend `port/tools/stubgen/main.odin` with a `macho64` output format emitting valid Mach-O x86_64 assembly (`.section __TEXT,__text`, `.globl _sym`, `_` prefixes, `.subsections_via_symbols`) and `datagen` support for `macho64` data poisoning (`mprotect` read-only page guards on `port_poison_table`).

---

## 3. Graphics Architecture: Native Metal 3 Backend (`gpu_backend.h`)

`halo-3-reloaded` already cleanly isolates the Xenos D3D9 frontend (`vulkan_device.cpp` + `xenos_*.cpp`) from the host graphics API behind `port/sdk/d3d/gpu_backend.h` (1,201 LOC).

### 3.1 Why Native Metal 3 over MoltenVK
- **MoltenVK** translates Vulkan 1.3 → Metal at runtime, adding translation overhead, imperfect `VK_EXT_graphics_pipeline_library` emulation, and potential snags on `VK_KHR_synchronization2` or dynamic rendering edge cases.
- **Native Metal 3 (`metal_backend.mm`)** directly implements the ~45 operations in `s_gpu_backend_ops` (`gpu_backend.h`) on top of `id<MTLDevice>`, `id<MTLCommandQueue>`, `MTLRenderCommandEncoder`, `MTLComputeCommandEncoder`, and `MTLBinaryArchive`.
- *Note:* MoltenVK can still be tested as a quick smoke test in Phase 2 (`R2`) if installed, but **Native Metal 3 is the primary production target**.

### 3.2 Mapping `gpu_backend.h` Caps to AMD Radeon Pro 5300M
Our probe (`spikes/02_metal_caps_probe.swift`) confirmed **`MTLArgumentBuffersTier.tier2` (`rawValue = 1`)** on both the Radeon Pro 5300M and Intel UHD 630. That gives us two clean options:
- **Phase 3 Bring-Up (`caps.buffer_device_address = 0`):** Vertex streams (`t0–t15`) and memexport (`u0–u3`) are bound explicitly via `gpu_cmd_xenos_bind_memory` (matching the D3D12 backend) with zero argument-buffer indirection overhead during initial debugging.
- **Phase 4 Optimization (`caps.buffer_device_address = 1` / Tier 2 `MTLArgumentEncoder`):** Because the hardware supports Tier 2 Argument Buffers and `MTLBuffer.gpuAddress`, we can upgrade to bindless `xenos_abi6`-style argument buffers if CPU bind overhead becomes measurable.
- `caps.vertex_id_excludes_base_vertex = 0`: Metal `[[vertex_id]]` includes `baseVertex` (matches Vulkan; verify edge cases with `baseInstance` / `vertexStart`).
- `caps.point_sprites = 1`: Metal supports `[[point_size]]` natively in vertex shaders.
- `caps.triangle_fans = 0`: Metal has no triangle fan primitive; `vulkan_device.cpp` already converts triangle fans to triangle lists when `caps.triangle_fans == 0`!
- `caps.geometry = 0`: Metal has no geometry shaders (see §3.3).
- `caps.tessellation = 0` initially (VS grid), upgrading to `1` via Metal 3 patch tessellation (see §3.4).

### 3.3 Solving `D3DPT_RECTLIST` Without Geometry Shaders
Halo 3 draws screen-aligned UI/post-process quads using Xbox 360 `D3DPT_RECTLIST` (3 vertices per quad; hardware synthesizes the 4th corner).
Two clean solutions already exist across the two repos:
1. **CPU 4th-vertex extrapolation (already partially built in `halo-3-reloaded`):** `vulkan_device.cpp:7923` already implements `rect_extrapolate_element()` for screen quads when no GS is available; wire this path into `gpu_cmd_draw` when `!caps.geometry`.
2. **Vertex-shader expansion (borrowed from `halo-3-recomp`):** Emit 4 vertices (6 indices as 2 triangles) and compute the 4th vertex inside a `rect_expand` vertex prelude when vertex shaders are non-affine. Combining (1) for standard screen quads and (2) for general rect lists gives 100% coverage with zero geometry shaders.

### 3.4 Solving Water Tessellation Without `VK_EXT` / GS
- **Step A (Immediate — Borrowed from `halo-3-recomp`):** Uniform tessellation grid inside the water vertex shader (`kVertexMain` style) for immediate water rendering on Metal.
- **Step B (High-Fidelity Native Metal 3):** `vulkan_device.cpp:10608` (`water_tessellation_factors()`) **already computes exact Halo 3 edge tessellation factors on the CPU** when compute/export tessellation is bypassed. Feed those factors directly into a Metal 3 `MTLRenderPipelineDescriptor` with `tessellationFactorStepFunction = MTLTessellationFactorStepFunctionPerPatch` and a `[[patch(triangle, 3)]]` post-tessellation vertex function (`water_shading`).

### 3.5 Xenos Shaders → MSL Pipeline
`halo-3-reloaded`'s `port/tools/xenos_spirv` and `shaderpack` already translate Xenos microcode into structured HLSL and SPIR-V (v3) / DXIL (v4). For macOS, three translation paths are evaluated in `R3`:
1. **Primary Candidate: SPIR-V v3 → `SPIRV-Cross` → MSL** (built into `shaderpack` at install time, emitting a version-5 `shader_pack` containing MSL text or precompiled `.metallib` bitcode).
2. **Alternative A: Direct MSL emitter in `port/tools/xenos_spirv`** (Odin codebase already generates HLSL and SPIR-V cleanly; emitting MSL directly avoids SPIRV-Cross quirks on Xenos texel/sampler/swizzle patterns).
3. **Alternative B: DXIL v4 → Apple Metal Shader Converter (`metal-shaderconverter`)** (macOS-native Apple tool, though requires Apple's converter library/CLI at build or install time).
- All 6 helper passes (`edram_7e3`, `pwl_convert`, `depth_pack`, `display_gamma`, `resolve_scale`, `resolve_downscale`) already have clean HLSL sources in `port/sdk/d3d/*.hlsl` and compile trivially to MSL compute shaders.

### 3.6 EDRAM & 4 GB VRAM Management
- `readWriteTextureSupport: Tier 2` on the Radeon Pro 5300M supports image load/store formats needed for EDRAM format reinterpretation (`edram_7e3`, depth/stencil pack/unpack).
- Keep `k_staging_ring_bytes` tuned (e.g., 16 MiB × 2–3 frames in flight) and enforce an explicit texture cache VRAM cap (~2.5 GiB soft limit) so 1080p/1440p render scales never thrash VRAM on the 4 GB 5300M.

---

## 4. Darwin Platform Layer (`port/sdk/*_darwin.*`)

Rather than porting all 26 `*_linux.*` files (14,142 LOC) 1-to-1 against raw AppKit/IOKit/CoreAudio, we split the Darwin layer into **SDL3-backed presentation/input/audio** + **thin native Darwin kernel primitives**:

| Subsystem | Linux Files (LOC) | macOS Implementation Strategy |
| --- | --- | --- |
| **Window, Display, Events, Input** | `window_linux.c` (3,732), `display_linux.c` (292), `input_linux.c` (568), `keyboard_ui_linux.c` (1,029), `clipboard_linux.c` (736) | **`SDL3`** (`NSWindow`/Metal layer via `SDL_Metal_CreateView`, raw mouse delta, gamepads + rumble, clipboard, text input). Cuts ~6,300 LOC down to ~1,200 LOC. |
| **Audio & Voice** | `audio_linux.c` (435), `xhv_capture_linux.c` (676) | **`SDL3` AudioStream** (or `AudioQueue` / `AVAudioEngine` for 5.1 surround + mic capture). |
| **Kernel Primitives** | `kernel_linux.c` (2,183) | **Native Darwin**: replace `SYS_futex` with `os_sync_wait_on_address` / `__ulock_wait` (or `pthread_cond` fallback); replace `memfd_create` with `mach_vm_allocate` + `mach_vm_remap` (or `shm_open` fallback). |
| **Fibers** | `fibers_linux.c` (210) | Reuse `port_fiber_swap` `x86_64` naked assembly almost verbatim (`__thread` TLS works on macOS 10.7+; swap stack `mmap` to `MAP_ANON | MAP_PRIVATE`). |
| **Timers & Sleep** | `time_linux.c` (102) | `clock_gettime(CLOCK_MONOTONIC)` works on macOS; replace `prctl(PR_SET_TIMERSLACK)` with `mach_wait_until` / `pthread_set_qos_class_self_np(QOS_CLASS_USER_INTERACTIVE)`. |
| **Entry, Crash, Fonts** | `entry_linux.c` (57), `crash_linux.c` (150), `hd_font_linux.c` (164) | Darwin `ucontext_t` (`__ss.__rip`, `__ss.__rsp`, `SA_SIGINFO`), `dladdr` / `backtrace`, **CoreText** (`CTFont`) or MacPorts `FreeType` for HD fonts. |
| **Storage, Networking, Guide** | `storage_linux.c` (492), `lan_linux.c` (323), `live_linux.c` (609), `guide_linux.c` (1,003) | POSIX paths (`~/Library/Application Support/halo3`), BSD sockets (`kqueue` or `poll`), `CommonCrypto` / `Security.framework` / `libcurl` for HTTPS (`Halo 3 Online`), portable Guide UI over `gpu_backend.h`. |

---

## 5. Optional Fast-Track Oracle: `halo-3-recomp` on macOS

If we want playable Halo 3 on this Mac **before** the native Metal 3 + Darwin port of `halo-3-reloaded` reaches first boot, `halo-3-recomp` only needs four focused changes:
1. **`H3Recomp/memory.cpp`:** Replace `memfd_create` + `fallocate(FALLOC_FL_PUNCH_HOLE)` with `mach_vm_allocate` + `mach_vm_remap` + `vm_deallocate` / `mprotect` / `memset` zeroing.
2. **`H3Recomp/hooks/fibers.cpp`:** Replace `<ucontext.h>` with an `x86_64` naked-asm context swapper (identical in concept to `halo-3-reloaded`'s `port_fiber_swap`).
3. **`H3Recomp/gpu/` + `video/window.cpp`:** When `SDL_GPU` selects `"metal"` instead of `"vulkan"`, translate `shaderc` SPIR-V to MSL via **SPIRV-Cross** (`SDL_GPU_SHADERFORMAT_MSL`) at shader load/warmup time (`shaders.cpp`, `pipelines.cpp`, `queries.cpp`, `memexport.cpp`).
4. **`CMakeLists.txt`:** Enable Apple Clang / macOS SDL3 + SPIRV-Cross + FFmpeg static link targets.

This gives a working local visual & gameplay parity oracle on the Radeon Pro 5300M to diff screenshots and frame timings against `halo-3-macos`.
