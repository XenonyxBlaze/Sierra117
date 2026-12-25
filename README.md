# halo-3-macos (Sierra117)

> **Cleanroom Notice:** This repository contains no copyrighted Halo 3 game assets, `.iso`, `.xex`, `.pe`, `.map`, `.bik`, `.pack`, retail shaders, XDK headers, or MCC files. You must supply your own retail Halo 3 Xbox 360 disc image locally. See [NOTICE.md](NOTICE.md).

**`halo-3-macos`** is a **native 64-bit macOS Metal 3 port of Halo 3** (built from the byte-matching C++ decompilation in `halo-3-reloaded`), targeting Intel `x86_64` + **AMD Radeon Pro 5300M (Metal 3)** today with a documented path to Apple Silicon (`arm64`).

## Current Status

- **Native Binary & Bundle:** All **1,093+ game TUs** compile via an LLP64 MS-ABI LLVM IR → COMDAT-stripped Mach-O pipeline and link cleanly with **0 stubs** into `build/halo3`, packaged into `build/Halo3.app` and `build/Halo3-macOS-x86_64.dmg`.
- **Native Metal 3 Backend (`port/sdk/d3d/metal_backend.mm`):** Implements `gpu_backend.h` with BDA Tier-2 buffers, `MTLBinaryArchive` PSO caching, lock-free async PSO compilation, 16 MiB deferred upload ring, Metal 3 occlusion queries, hardware water tessellation, EDRAM/PWL/7e3 compute helpers, and **5-tap Contrast Adaptive Sharpening (CAS)** upscaling (with opt-in `HALO3_METALFX=1`).
- **Full 23-Map Shader Pack:** All 23 retail maps (`mainmenu`, 10 Campaign maps `005_intro`–`130_epilogue`, 12 Multiplayer maps) are translated to MSL 3.0 (`halo3_shaders.{pack,h3msl}`) with prewarmed Campaign PSO archives (`metal_pso.metallib`).
- **Playability & Performance:** Verified smooth live windowed/fullscreen Campaign playthrough from *Arrival* through *The Ark* at **65.0 FPS median** (`max 118.3 FPS`, `1x` + CAS, zero multi-second freezes across 76.2 minutes).
- **Darwin Host Platform (`port/sdk/runtime/`):** `x86_64` fiber context switching, `mach_vm_remap` 3-view physical memory aliasing, `os_sync_wait_on_address` futexes, SDL3 window/audio, Xbox Guide UI + `MCC Modern`/`Classic` KBM presets, `libusb-1.0` Xbox GIP + PowerA wired controller support, System Link LAN sockets, and **in-game PNG screenshot capture**.

## Quick Start (macOS x86_64)

### 1. Supply Retail Disc Assets
Extract your retail Halo 3 Xbox 360 `.iso` into `local/disc/` and verify checksums:
```bash
python3 tools/xiso.py /path/to/halo3.iso local/disc
bash tools/verify_disc.sh
```

### 2. Build & Package
```bash
# Build native halo3 executable (Mach-O x86_64 + Metal 3)
./tools/build_stage1_darwin.sh

# Package standalone Halo3.app (144 MB) and distributable DMG (102 MB)
./tools/package_macos_app.sh
./tools/package_dmg.sh
```

### 3. Controls, Screenshots & Configuration
Configuration is stored in `~/Library/Application Support/halo3/halo3.ini` (performance telemetry writes to `perf_latest.tsv` and `perf_hitches.log` in the same folder).

- **In-Game Screenshots:** Press **`F12`** on keyboard, or **`Share`** / **`Back + D-Pad Down`** on controller. PNGs save to `~/Library/Application Support/halo3/screenshots/` without stalling the render thread.
- **Custom Controller Screenshot Mapping:** Set under `[input]` in `halo3.ini` (or `HALO3_SCREENSHOT_BUTTON` env var), supporting single buttons or `+` combos (`share`, `guide`, `back`, `start`, `a`, `b`, `x`, `y`, `lb`, `rb`, `ls`, `rs`, `dpad_up`, `dpad_down`, `dpad_left`, `dpad_right`, `none`):
  ```ini
  [input]
  screenshot_button = back+dpad_down
  ```
- **Useful Runtime Environment Variables:**
  - `HALO3_RES_SCALE=1|2|3` — Internal render scale (`1` = `1152x640` + CAS default; `2` = `2304x1280`).
  - `HALO3_FPS=0|30|60` — Frame cap (`0` = uncapped).
  - `HALO3_VSYNC=0|1` — Display sync (`0` = uncapped/low-latency default).
  - `HALO3_METALFX=1` — Enable MetalFX spatial upscaling instead of CAS.
  - `HALO3_HEADLESS=1` — Silent headless mode for automated probes/CI.

## Documentation Map

| Document | Purpose |
| --- | --- |
| [docs/ROADMAP.md](docs/ROADMAP.md) | Phased roadmap (Phases 0–4C complete, Phase 4D active, Phase 5/6) |
| [docs/ARCHITECTURE.md](docs/ARCHITECTURE.md) | MS-ABI Mach-O pipeline, Metal 3 backend over `gpu_backend.h`, and Darwin runtime layer |
| [docs/COMPARISON.md](docs/COMPARISON.md) | Side-by-side comparison of `halo-3-recomp` vs `halo-3-reloaded` |
| [docs/MACHINE_BASELINE.md](docs/MACHINE_BASELINE.md) | Target hardware specs (`x86_64`, AMD Radeon Pro 5300M, Metal 3) and toolchain |
| [docs/CYCLE_29_REPORT.md](docs/CYCLE_29_REPORT.md) | Root-cause fix for 3–13 s render-thread freezes (`prewarm_lock` / `s_xe_layout_lock`) |
| [docs/CYCLE_30_REPORT.md](docs/CYCLE_30_REPORT.md) | 76.2-min Ark playthrough analysis, screenshot capture, and repo maintenance |
| [NOTICE.md](NOTICE.md) | Attribution and license analysis for upstream projects |
