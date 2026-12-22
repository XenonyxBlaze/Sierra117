# Cycle 8 Report — Campaign Lobby Navigation, Persistent `MTLBinaryArchive`, Water Tessellation & Sierra 117 Diagnostics

**Date:** 2026-12-19  
**Base commit:** `de80c9d` (end of Cycle 7)  
**Pre-docs HEAD:** `05c2dbe`  
**Hardware:** Intel Core i9-9980HK (`x86_64`, 16 threads), 32 GiB RAM, AMD Radeon Pro 5300M (4 GB VRAM, Metal 3.0, `MTLArgumentBuffersTier2`), macOS `26.7.3`  
**Outcome:** **Campaign Lobby entered interactively (`START SOLO GAME -> CAMPAIGN -> CAMPAIGN LOBBY`), live SDL3 Cocoa `CAMetalLayer` window verified, atomic `MTLBinaryArchive` persistence working, Metal 3 water tessellation `drawPatches` verified on GPU, and `010_jungle.map` boot trace isolated!**

---

## Usage-Limit Transparency Note
There is no live billing or quota API in this environment to read an exact remaining `5%` usage percentage. This cycle completed with zero quota, capacity, or rate-limit errors. If any such error occurs in a future cycle, development stops immediately and a handoff report is written.

---

## Headline Results

1. **Interactive Menu Navigation into `CAMPAIGN LOBBY` (`tests/run_menu_nav_c8.sh`):**
   - Verified `HALO3_INPUT_SCRIPT="18000:down:80,20000:space:100"` on `build/halo3` (`mainmenu.map`, `HALO3_SKIP_INTRO=1`) with isolated `HOME`:
     - **`SIGTERM_EXIT=clean`**, **`COMPLETE_FRAMES=123`** (`truncated=0`), **`NONZERO_FRAMES=122/123`**.
     - **`UI_PANEL_DELTA=74.10%`**, **`FULL_FRAME_DELTA=65.91%`**, **`LOG_TRACE dpad=1 accept=1 lobby=1`**, **`0` `XPC_ERROR`**, **`0` `called inside render pass`**, **`0` `SIGILL`/`SIGSEGV`**.
     - Visually confirmed in PNG captures (`c8_nav_frame_0170.png` → `c8_nav_frame_0195.png`): highlight moves from `START SOLO GAME` to `CAMPAIGN`, then enters `CAMPAIGN LOBBY` (`NETWORK: LOCAL`, `MISSION: ARRIVAL`, `DIFFICULTY: HEROIC`, `START GAME`, `Campaign Options`, `1 Player (16 max)`, `Player 1` + Master Chief/Arrival mission preview).
   - Non-headless SDL3 Cocoa `CAMetalLayer` window smoke test (`HALO3_HEADLESS=0 HALO3_WINDOW=1`, 6s): opened `window 1152x640` on `AMD Radeon Pro 5300M` with zero window/surface errors (`docs/R4_INPUT_NAV_C8.md`).

2. **Atomic `MTLBinaryArchive` Persistent PSO Cache (`metal_backend.mm`, `ee95c07`, `05c2dbe`):**
   - Implemented `$HOME/Library/Application Support/halo3/metal_pso.metallib` (or `HALO3_METAL_ARCHIVE`, opt-out via `HALO3_PIPELINE_CACHE=0`) with sibling `.tmp.<pid>` + atomic `rename()`, rebinding after rename (avoiding Apple `MTLBinaryArchive`'s stale-URL quirk), bulk/frame-end/destroy flushes, and corrupt-archive recovery.
   - Integration fix (`05c2dbe`): excluded depth-only PSOs (`rpd.fragmentFunction == nil`) from `addRenderPipelineFunctionsWithDescriptor:` (Apple's `gpuarchiver` for `amdgpu_gfx1012` rejects fragment-less pipelines on `serializeToURL:`) and cleared `binary_archive_dirty` on serialization failure. Produced a clean `111 KB` `metal_pso.metallib` during `run_menu_nav_c8.sh`.
   - Verified `run_metal_backend_test.sh` PASS (`34288 bytes` archive roundtrip, corrupt recovery, `HALO3_PIPELINE_CACHE=0`).
   - Audited `vulkan_device.cpp` (`gather_depth_samples`) and confirmed `"a 4x multisampled depth view over a surface of another format or scale"` is an informational `first_report()` diagnostic.

3. **Native Metal 3 Water Tessellation (`port/sdk/d3d/metal_water_tess.h`, `0f1acf5`, `61e1673`):**
   - Implemented `water_tess_factors` MSL compute kernel (`float4`, `float3`, and Xenos `1038` `uint32[3]` endian-swapped `+1.0f` with `(e0,e1,e2) -> (e1,e2,e0)` edge remap) writing `MTLTriangleTessellationFactorsHalf`, plus `metal_water_tess_configure_rpd()`.
   - Verified `tests/run_metal_water_tess_test.sh` PASS on `AMD Radeon Pro 5300M` (even under `MTL_DEBUG_LAYER=1`): exact compute readback + real `drawPatches:0 patchCount:1` using `010_jungle.h3msl` module `1036` with **zero Metal errors**.

4. **Sierra 117 (`010_jungle.map`) Headless Boot & Frame Trace (`tests/run_jungle_capture_c8.sh`, `docs/R4_JUNGLE_CAPTURE_C8.md`):**
   - Loaded `2678 translated shaders / 1203 modules` (`010_jungle.pack` + `010_jungle.h3msl`) with **`0` XPC errors, `0` failed, `0` crashes, `0` mid-pass errors, `SIGTERM_EXIT=clean`**.
   - Rendered the Halo 3 Campaign Loading Progress Bar (`frame_0005`, `frame_0010`), then ran `010_jungle`'s full post-processing pipeline (`displacement_motion_blur`, bloom pyramid, `exposure_downsample`, `final_composite`, `copy_surface`, `player_emblem_screen`) at `(77.45, 96.64, 94.82)` — **but emitted 0 3D world/object/sky draws between G-buffer clear and resolve**, leaving the 3D scene black (`NONZERO_FRAMES=2/192`). Ready for Cycle 9 root-cause investigation!

---

## Merged Feature Branches (`git merge --no-ff`, zero conflicts)

| Branch | Commits | Summary |
|---|---|---|
| `feat/jungle-pack-capture` | `bd3bb84`, `a6db0a0` | `tests/run_jungle_capture_c8.sh` + Sierra 117 capture & G-buffer empty-draw trace (`docs/R4_JUNGLE_CAPTURE_C8.md`). |
| `feat/metal-pso-archive` | `ee95c07`, `51da8a0` | Atomic `MTLBinaryArchive` persistence, corrupt recovery, `HALO3_PIPELINE_CACHE=0` + `vulkan_device.cpp` depth-view audit. |
| `feat/darwin-input-script-test` | `0923f88`, `d2ec60a` | `tests/run_menu_nav_c8.sh` (`CAMPAIGN LOBBY` nav proof) + non-headless Cocoa window smoke (`docs/R4_INPUT_NAV_C8.md`). |
| `feat/metal-water-tess-prep` | `0f1acf5`, `61e1673` | `port/sdk/d3d/metal_water_tess.h` compute factor kernel + module `1036` `drawPatches:0` GPU test (`tests/run_metal_water_tess_test.sh`). |
| `main` integration fix | `05c2dbe` | Skip depth-only (`fragmentFunction == nil`) PSOs in `MTLBinaryArchive` and clear dirty flag on serialize failure (`metal_backend.mm`). |

---

## Verification Results on `main`
- `bash tools/build_stage1_darwin.sh`: **`1211/1211 ready (0 failed)`**, **`0` stubs**, linked `build/halo3` (`34s`).
- `bash tests/run_metal_backend_test.sh`: **PASS** (`MTLBinaryArchive` + Tier 2 `BDA=1`).
- `bash tests/run_metal_water_tess_test.sh`: **PASS** (compute factor kernel + module `1036` `drawPatches:0`).
- `HOME="$PWD/build/tmp_nav_home_c8" bash tests/run_menu_nav_c8.sh`: **PASS** (`COMPLETE_FRAMES=123`, `NONZERO_FRAMES=122/123`, `UI_PANEL_DELTA=74.10%`, `lobby=1`).
- Cleanroom: `git ls-files local/ build/` = **`0`**, `halo-3-recomp` dirty = **`0`**, `halo-3-reloaded` dirty = **`0`**.
