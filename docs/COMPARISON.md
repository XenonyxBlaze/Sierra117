# Technical Comparison: `halo-3-recomp` vs `halo-3-reloaded`

This document compares the two Halo 3 PC projects in this workspace based on direct inspection of their source trees, build systems, and documentation as of December 2026.

## Executive Matrix

| Dimension | `halo-3-recomp` (`george0815/halo-3-recomp`, branch `native-port`) | `halo-3-reloaded` (`madebyjordan/halo-3-reloaded`, `master`) |
| --- | --- | --- |
| **Execution Model** | **Static Recompilation + HLE** (`XenonRecomp` PPC → C++, gradually replaced by `H3Native/`) | **100% Byte-Matching Decompilation** (`tu/` compiled natively for `x86_64`) |
| **Native Function Coverage** | **692 / ~22,400** functions (**3.09%**) in `H3Native` (`docs/NATIVE_PORT_STATUS.md`) | **100%** of game translation units (`1,097` `.cpp` files, `3,654` headers, zero runtime stubs) |
| **Supported OS / Arch** | Windows & Linux (`x86_64`) | Windows & Linux (`x86_64`; `port/build` also retains `i686` support) |
| **Campaign / MP / Online** | Campaign, Custom Games, Forge, Theater, Split-screen (4p), System Link (UDP), 60 Hz fixes | Full retail game + 4p co-op/split-screen, System Link LAN, Halo 3 Online matchmaking + bots + ODST DLC |
| **CPU ABI & Compiler Pipeline** | Standard host C++ ABI (`PPCContext&`, `uint8_t* base`, `be<T>` big-endian wrappers) | **Win64 MS C++ ABI** (`x86_64-pc-windows-msvc-elf` on Linux + `llvm-lto2` + `@`→`!` ELF symbol rename + `PORT_MS_ABI` bridge) |
| **Guest Memory Model** | **4 GiB contiguous reservation** (`0xA0000000`/`0xC0000000`/`0xE0000000` aliased via `memfd_create` + `mmap`) | Native 64-bit host heap + `memfd_create` Xbox physical allocator (`kernel_linux.c`) + load-time `.map` byte-swapper (`port/data/`) |
| **GPU Abstraction** | `SDL3` `SDL_GPU` (currently Vulkan + SPIR-V only; `H3Recomp/gpu/`: 16,014 LOC) | Clean API-agnostic seam (`port/sdk/d3d/gpu_backend.h`: 1,201 LOC) with **Vulkan 1.3** (`7,972` LOC) and **D3D12** (`5,625` LOC) backends |
| **Shader Pipeline** | Runtime Xenos microcode → GLSL → `shaderc` → SPIR-V (`H3Recomp/gpu/shader/`) | Ahead-of-time Odin `xenos_spirv` / `shaderpack` (SPIR-V v3 / DXIL v4) + HLSL helper passes |
| **Xenos Geometry & Water** | **VS-only expansion**: `RECTLIST` & uniform-grid water tessellation in vertex shader (`translator.cpp`) | Uses Geometry Shader (`D3DPT_RECTLIST`, point fallback) & HW Tessellation (`water_shading`), **plus** existing CPU rect extrapolation & CPU water tessellation factors in `vulkan_device.cpp` |
| **Audio / Video** | FFmpeg (`xmaframes` XMA decoder) + SDL3 audio; Bink via recompiled code + frame readback | Clean-room XMA2 decoder + clean-room Bink decoder (`port/sdk/bink/`); WASAPI / PulseAudio+ALSA |
| **Platform Layer Size** | Small (`H3Recomp/kernel` 8,200 LOC; `video` 513; `input` 1,010; SDL3 abstracts window/input/audio) | Larger (`26` `*_linux.*` files = **14,142 LOC**, custom X11/Wayland, evdev, PulseAudio/ALSA, in-game Guide UI) |
| **Build Tooling** | CMake + Ninja + Clang 18+ + SDL3 + `shaderc` + Qt6 (optional launcher) + FFmpeg | CMake + Ninja + LLVM/LLD + **Odin** (`xiso`, `xex2pe`, `shaderpack`, `xenos_spirv`, `stubgen`, `datagen`) + FreeType |
| **Verification / Testing** | Film library determinism (`H3_LOCKSTEP`), per-tick state hashes, `H3_CHECK_NATIVE`, call-replay | Stage-1 link poisoning (`datagen`), ABI static assertions, server smoke tests (`server/test/smoke.js`), bot sim (`port/tools/botsim`) |
| **Licensing** | **MIT License** (George Hunter Shipman) | **Halo 3 Reloaded License** (permissive w/ attribution) + **Upstream Aaron Summers Amended MIT** (contains non-standard 343i/Halo Studios exclusion clause) |

---

## 1. Execution Model & "True Native" Readiness

### `halo-3-recomp`
`halo-3-recomp` translates PowerPC instructions from `default.xex` into C++ functions (`sub_XXXXXXXX(PPCContext& ctx, uint8_t* base)`) using `XenonRecomp`. Every multi-byte memory access inside recompiled code passes through big-endian wrappers (`be<T>`), a 4 GiB guest virtual address reservation (`g_base`), and HLE implementations of `xboxkrnl` and `xam` exports (`H3Recomp/kernel/`).

Its `native-port` branch adds `H3Native/` (currently 111 `.cpp` files, 692 of ~22,400 functions rewritten, primarily `cseries/`, `cache/`, `tags/`, and leaf `ai/`/`objects/` tag readers), plus a host-endian tag cache (`Native milestone A`). However, per `docs/ROADMAP.md`, **Havok (~8% of code), simulation, rendering, UI, and most of the engine are still recompiled PowerPC**, and full native milestone D is a long-term multi-year effort.

### `halo-3-reloaded`
`halo-3-reloaded` **is already a true native 64-bit PC port**:
- `tu/` contains 1,097 decompiled C++ translation units covering the engine, simulation, Havok, rasterizer, UI, networking, and audio.
- `port/data/` converts retail `.map` files and Xenos geometry/textures at load time into native host endianness.
- `port/sdk/` implements the Xbox 360 D3D9/XAudio/XAPI/XNet interfaces directly on native host threads and native memory, with zero PowerPC emulation and zero function stubs remaining in gameplay.

**Verdict:** For **true native** gameplay on macOS, `halo-3-reloaded` is years ahead of `halo-3-recomp` because the 22,400-function decompilation and host data conversion are already finished.

---

## 2. ABI & Compiler Pipeline Comparison

### `halo-3-recomp`
Uses standard host C++ ABI (`clang++` on Linux/Windows) for all code. There is no cross-ABI boundary; `x86_64-apple-darwin` compiles `H3Recomp` and `H3Native` with normal Mach-O semantics once OS headers (`memfd_create`, `ucontext`) are adapted.

### `halo-3-reloaded`
The decompiled `tu/*.cpp` files were originally compiled by the Xbox 360 MSVC-derived compiler (`_M_PPC`, MS C++ layout, MS mangling, LLP64 4-byte `long`, `__forceinline` cross-unit behavior, `-fno-rtti`, `-fno-exceptions`, `-fmax-type-align=4`). On Linux `x86_64`, `halo-3-reloaded` solves this with a split-ABI link:
1. `halo3_game` (`tu/`) and `halo3_sdk` (`port/sdk/*/*.cpp`) compile with `--target=x86_64-pc-windows-msvc-elf` (MS C++ ABI emitted in ELF64 objects).
2. `halo3_runtime`, `halo3_data`, and `halo3_gpu` compile with the native host ABI (`x86_64-linux-gnu`) plus `-mstackrealign` (since MS-ABI code only guarantees 4-byte stack alignment across certain call patterns while SysV expects 16-byte alignment).
3. Cross-ABI calls use `PORT_MS_ABI` (`__attribute__((ms_abi))`) in `port/sdk/runtime/port_abi.h`, and `ms_libc_linux64.map` redirects CRT calls emitted by MS-ABI objects to `__ms_*` wrappers.
4. Because ELF linkers interpret `@@` in MS-mangled C++ names (`?f@@YAXXZ`) as symbol versioning, `port/build/elf-names.sh` renames `@` → `!` via `llvm-objcopy`, and `lto-ms-elf.sh` runs `llvm-lto2` separately for MS-ABI bitcode.

**macOS Implication:**
- On macOS, Mach-O linkers (`ld` / `ld64.lld`) **do not** parse `@` as ELF symbol versioning, so the `@` → `!` rename hack is unnecessary.
- **Critical LLP64 & COMDAT discovery (Apple Clang 21.0.0):**
  1. Compiling directly with `--target=x86_64-pc-windows-msvc-macho` uses **LP64 (`sizeof(long) == 8`)** instead of Windows/Xbox LLP64 (`sizeof(long) == 4`), **and** crashes in the Mach-O backend on any class with a vtable (`MachO doesn't support COMDATs, '??_7Foo@@6B@' cannot be lowered`).
  2. Compiling the C++ frontend to LLVM IR with `--target=x86_64-pc-windows-msvc-elf` (or `-msvc`) enforces true **LLP64 (`sizeof(long) == 4`)**, MS struct/vtable layout, and Win64 ABI. Stripping COMDATs (`$... = comdat ...`, `, comdat(...)`), rewriting `target datalayout` `e-m:e-` → `e-m:o-` and `target triple` → `x86_64-pc-windows-msvc19.33.0-macho`, and lowering with `clang++ --target=x86_64-pc-windows-msvc-macho -x ir -c` produces valid Mach-O objects that Apple `ld` links cleanly against native `x86_64-apple-darwin` code. (Validated in `spikes/01_msabi_macho_spike.sh`.)

---

## 3. Graphics & Shader Pipeline Comparison (Critical for Metal 3)

| Feature | `halo-3-recomp` | `halo-3-reloaded` | macOS / AMD Radeon Pro 5300M Impact |
| --- | --- | --- | --- |
| **API Layer** | `SDL3` `SDL_GPU` (calls `SDL_CreateGPUDevice` requesting `"vulkan"` + `SPIRV`) | `gpu_backend.h` seam with **Vulkan 1.3** (`vulkan_backend.cpp`) and **D3D12** (`d3d12_backend.cpp`) | `halo-3-reloaded`'s `gpu_backend.h` is far cleaner to implement as a native `metal_backend.mm` (Metal 3). |
| **Shader Input** | Runtime Xenos → GLSL → `shaderc` → SPIR-V | Ahead-of-time `shaderpack` (SPIR-V v3 / DXIL v4) + HLSL helper passes | Metal needs **MSL** (`MTLLibrary`). SPIR-V → MSL via `SPIRV-Cross` (or DXIL → Metal Shader Converter, or direct MSL in `xenos_spirv`). |
| **Vertex Fetch / Memexport** | Storage buffers + per-flush constant storage buffer (no BDA) | `caps.buffer_device_address = 1` (Vulkan BDA) **OR** `caps.buffer_device_address = 0` (D3D12 view + offset tables) | AMD 5300M reports **`MTLArgumentBuffersTier.tier2`** (`raw=1`), so both D3D12-style `caps.buffer_device_address = 0` (clean initial bring-up) **and** Tier 2 `MTLBuffer.gpuAddress` / MoltenVK BDA are supported. |
| **`D3DPT_RECTLIST`** | Expanded directly in the **Vertex Shader** (no geometry shader) | Uses **Geometry Shader** (`shader_pack_xenos_rect_gs`); skipped if `!caps.geometry`, though `rect_extrapolate_element` exists in `vulkan_device.cpp:7923` | **Metal has no geometry shaders.** Adopt `halo-3-recomp`'s VS expansion or enable `vulkan_device.cpp`'s CPU 4th-vertex extrapolation. |
| **Water Tessellation** | Uniform grid expanded in the **Vertex Shader** (`kVertexMain`) | `caps.tessellation` + `water_tessellation_factors()` CPU fallback already in `vulkan_device.cpp:10608` | Phase 1: VS uniform grid (from `halo-3-recomp`). Phase 2: Metal 3 `[[patch(triangle, 3)]]` hardware tessellation using `vulkan_device.cpp`'s existing CPU edge factors. |
| **Point Lists** | `PA_SU_POINT_SIZE` in VS + Vulkan `largePoints` | `caps.point_sprites = 1` (VS `PointSize`) or GS fallback | Metal natively supports `[[point_size]]` in vertex shaders (`caps.point_sprites = 1`). |
| **Pipeline Warmup** | Background thread compiles SPIR-V & pipelines; `pipelines.txt` | `VK_EXT_graphics_pipeline_library` / `ID3D12PipelineLibrary` | Metal 3 `MTLBinaryArchive` caches compiled `MTLRenderPipelineState` / `MTLComputePipelineState` on disk. |

---

## 4. Platform & OS Surface Area Comparison

### `halo-3-recomp`
Because `H3Recomp` uses **SDL3** for windowing, presentation, gamepad/keyboard/mouse input, and audio output, plus **FFmpeg** for XMA decoding, its Linux-specific code is remarkably small:
- `H3Recomp/memory.cpp`: `memfd_create` + `fallocate(FALLOC_FL_PUNCH_HOLE)` for the 3-view physical memory alias (`0xA0000000`, `0xC0000000`, `0xE0000000`).
- `H3Recomp/hooks/fibers.cpp`: `<ucontext.h>` (`getcontext`/`makecontext`/`swapcontext` — deprecated on macOS and unsafe on modern Darwin without replacement).
- `H3Recomp/debug/`: `/proc/self/pagemap`, `/proc/self/maps`, `ucontext_t` signal handlers (debug-only).

### `halo-3-reloaded`
`halo-3-reloaded` implements its own zero-dependency OS layer across **26 `*_linux.*` files totaling 14,142 LOC**:
- **Large custom UI/windowing/input/audio code** that can be dramatically simplified on macOS via SDL3:
  - `window_linux.c` (3,732 LOC — X11/Wayland)
  - `keyboard_ui_linux.c` (1,029 LOC)
  - `guide_linux.c` (1,003 LOC — Guide overlay; partially reusable logic, host rendering/windowing differs)
  - `clipboard_linux.c` (736 LOC)
  - `xhv_capture_linux.c` (676 LOC)
  - `input_linux.c` (568 LOC — evdev/X11)
  - `audio_linux.c` (435 LOC — PulseAudio/ALSA)
  - `display_linux.c` (292 LOC)
- **Low-level kernel/ABI runtime** that needs true Darwin implementations:
  - `kernel_linux.c` (2,183 LOC — uses `SYS_futex`, `memfd_create`)
  - `fibers_linux.c` (210 LOC — already has clean `x86_64` naked-asm `port_fiber_swap`! Only `MAP_ANONYMOUS` / stack alloc needs verification)
  - `time_linux.c` (102 LOC — `prctl(PR_SET_TIMERSLACK)` needs `mach_wait_until` / QoS)
  - `crt_linux.c`, `libc_msabi_linux.c`, `ms_printf_linux.c`, `entry_linux.c`, `crash_linux.c`, `storage_linux.c`, `hd_font_linux.c`, `lan_linux.c`, `live_linux.c`, `vulkan_host_linux.c`, `gpu_host_linux.c`, `config_linux.c`, `minidump_linux.c`, `locale_linux.c`.

---

## 5. Verdict: What to Take From Each Project

| Decision | Source | Rationale |
| --- | --- | --- |
| **Game Engine & Data Layer** | **`halo-3-reloaded`** | Already 100% decompiled C++, 64-bit clean, load-time `.map` byte-swapper, clean-room XMA2 & Bink decoders. |
| **GPU Seam & Device Logic** | **`halo-3-reloaded`** | `gpu_backend.h` + `vulkan_device.cpp` already separate Xenos semantics from the host API and already include D3D12-style non-BDA bindings (`buffer_device_address = 0`) and CPU water tessellation factor computation. |
| **Metal 3 Shader Workarounds** | **`halo-3-recomp`** | Adopt vertex-shader `RECTLIST` expansion and vertex-shader uniform-grid water tessellation (`translator.cpp`) so Metal needs zero geometry shaders. |
| **Host Window/Input/Audio** | **SDL3 (inspired by `halo-3-recomp`)** | Replace ~7,000+ LOC of X11/Wayland/evdev/PulseAudio boilerplate with SDL3 (`window_darwin.c`, `input_darwin.c`, `audio_darwin.c`, `display_darwin.c`). |
| **Optional Visual/Gameplay Oracle** | **`halo-3-recomp`** | Can be brought up quickly on macOS via `SDL_GPU` Metal + SPIRV-Cross + `mach_vm_remap` to validate visuals, frame pacing, and gameplay parity on this Mac while `halo-3-macos` is built. |
| **Licensing Vigilance** | **Both** | `halo-3-recomp` is standard MIT; `halo-3-reloaded` combines Jordan's permissive attribution license with Aaron Summers's non-standard Amended MIT license (`LICENSE` lines 67–72). Review legal compatibility before redistributing. |
