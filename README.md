# halo-3-macos

> **Cleanroom Notice:** This repository contains no copyrighted Halo 3 game assets, `.iso`, `.xex`, `.pe`, `.map`, `.bik`, `.pack`, retail shaders, XDK headers, or MCC files. You must supply your own retail Halo 3 Xbox 360 disc image locally. See [NOTICE.md](NOTICE.md).

**`halo-3-macos`** is an engineering blueprint, comparative analysis, research workspace, and feasibility spike suite for achieving **true native 64-bit Halo 3 gameplay on macOS** — targeting the current Intel `x86_64` + **AMD Radeon Pro 5300M (Metal 3)** machine first, with a clean path to Apple Silicon (`arm64`) afterwards.

## Strategic Summary

After comparing the two sibling repositories in this workspace — [`halo-3-recomp`](../halo-3-recomp) and [`halo-3-reloaded`](../halo-3-reloaded) — the engineering plan adopts a **two-track strategy**:

1. **Primary Track — True Native Decompiled Port (Built on `halo-3-reloaded`)**:
   - `halo-3-reloaded` already provides a **100% byte-matching C++ decompilation** (`tu/`: 1,097 `.cpp` files; `include/`: 3,654 headers), load-time `.map` byte-swapping (`port/data/`), clean-room XMA2 & Bink decoders, zero third-party runtime DLLs, and a clean GPU backend seam (`port/sdk/d3d/gpu_backend.h`: 1,201 LOC).
   - To run natively on this Mac, we replace its ELF64 Linux link/ABI pipeline with an **LLP64 MS-ABI IR → COMDAT-stripped Mach-O pipeline** (`x86_64-pc-windows-msvc-elf` IR → `e-m:o-` / `-macho` lowering → Apple `ld` / `ld64.lld`), implement a native **Metal 3 GPU backend (`metal_backend.mm`)** behind `gpu_backend.h`, and build a **lean Darwin platform layer** using SDL3 for window/input/audio plus native Darwin kernel primitives (`mach_vm_remap`, `os_sync_wait_on_address`/`ulock`, x86_64 fiber context swap).

2. **Borrowed Techniques & Optional Fast-Track Oracle (From `halo-3-recomp`)**:
   - **Adopted Graphics Techniques:** Metal has **no geometry shaders**. `halo-3-reloaded` currently skips `D3DPT_RECTLIST` when `!caps.geometry` (though it has CPU rect extrapolation helpers in `vulkan_device.cpp`). We borrow `halo-3-recomp`'s vertex-shader `RECTLIST` expansion and vertex-shader uniform-grid water tessellation (`translator.cpp`), and can later upgrade water to native Metal 3 `[[patch(triangle, 3)]]` hardware tessellation fed by `halo-3-reloaded`'s CPU tessellation factors.
   - **Optional Fast-Track Local Oracle:** `halo-3-recomp` (static PowerPC→C++ recompilation + SDL3 `SDL_GPU` + `H3Native` at 3.09% native) has a tiny OS-specific footprint (`memfd_create`, `fallocate`, `ucontext` fibers, SPIR-V-only `SDL_GPU` calls). Porting `halo-3-recomp` to macOS via `SDL_GPU` Metal + SPIRV-Cross is a ~1–2 week spike if we want a working local macOS visual/gameplay reference while completing the full native port.

## Documentation Map

| Document | Purpose |
| --- | --- |
| [docs/COMPARISON.md](docs/COMPARISON.md) | Deep side-by-side comparison of `halo-3-recomp` vs `halo-3-reloaded` across execution model, ABI, memory, GPU/shaders, OS surface area, and licenses |
| [docs/MACHINE_BASELINE.md](docs/MACHINE_BASELINE.md) | Verified hardware/GPU/toolchain specs of this MacBook Pro (`x86_64`, Radeon Pro 5300M, Metal 3) and missing tool install commands |
| [docs/ARCHITECTURE.md](docs/ARCHITECTURE.md) | Detailed target architecture: MS-ABI Mach-O pipeline, Metal 3 backend over `gpu_backend.h`, Darwin platform layer, and optional `halo-3-recomp` oracle |
| [NOTICE.md](NOTICE.md) | Attribution and license analysis for upstream projects |

## Running the Feasibility Spikes

Before writing port code, three standalone spikes in `spikes/` validate the riskiest macOS assumptions on this machine:

```bash
# 1. Verify multi-TU MS-ABI C++ (vtables + callbacks) -> LLVM IR COMDAT strip -> Mach-O link & run
bash spikes/01_msabi_macho_spike.sh

# 2. Probe Metal 3 capabilities on AMD Radeon Pro 5300M and Intel UHD 630
swift spikes/02_metal_caps_probe.swift

# 3. Verify 4 GiB reservation + 3-view Xbox 360 physical memory aliasing via mach_vm_remap
bash spikes/run_vm_alias_spike.sh
```
