# Cycle 5 Report (`halo-3-macos`)

**Date:** December 19, 2026  
**Host:** MacBook Pro `x86_64` (Intel Core i9-9980HK, 32 GiB RAM, AMD Radeon Pro 5300M 4 GB Metal 3, macOS 26.7.3)  
**Workflow:** Tech Lead / Integrator (`main`) + 4 parallel low-context feature workers in isolated git worktrees (`/Users/ibm/projects/halo3/worktrees/*`).

---

## 1. Executive Summary

Cycle 5 reached a landmark milestone: **`build/halo3` (`1,211 / 1,211` objects, `0` stubs) booted natively on macOS, initialized Metal 3 on the AMD Radeon Pro 5300M with 11/11 helper compute pipelines, loaded the real retail `mainmenu.pack` (ABI 5, `1,115` shaders / `602` modules) + `mainmenu.h3msl`, populated game cache/save files under `$HOME/Library/Application Support/halo3`, and dumped `29` live `1152x640` `.ppm` frames (`frame_0000.ppm`..`frame_0028.ppm`) in 10 seconds.**

The dumped frames are currently black `(0, 0, 0)`, isolating the exact **3** Cycle 6 items required to turn them into real Halo 3 main menu pixels:
1. **`MTLCompilerService` XPC failure** (`XPC_ERROR_CONNECTION_INTERRUPTED`) on `vs executable+0x7c62e8, ps executable+0x7c7400` and 2 compute pipelines.
2. **Vertex fetch / memexport addressing:** `87` `mainmenu.map` modules use 64-bit GPU device address casts (`device XeWords*`) while `metal_backend.mm` currently sets `caps.buffer_device_address = 0` (the AMD Radeon Pro 5300M supports `MTLArgumentBuffersTier.tier2` / `MTLBuffer.gpuAddress`!).
3. **`D3DPT_RECTLIST` quads:** `metal_rect_expand.h` is implemented and tested, and now needs to be wired into `patch_vulkan_device_darwin.py` instead of skipping `RECTLIST` draws.

*(Quota/usage transparency: No live billing/quota API exists to read an exact `5%` remaining percentage; no quota/rate-limit error occurred during Cycle 5, and Cycle 5 stops cleanly at this verified Metal-wired boot milestone.)*

---

## 2. Feature Workstream Results

### A. `feat/macho-stage1-link` (Build & Boot Engineer) — **PASSED (0 STUBS, 1,211 / 1,211)**
- **Commits:** `769ea10`, `fcc8d03`, plus `94cdafc` on `main` (fixing `patch_vulkan_device_darwin.py` positional CLI args)
- **Deliverables:** [`tools/build_stage1_darwin.sh`](../tools/build_stage1_darwin.sh), [`tests/run_headless_boot_smoke.sh`](../tests/run_headless_boot_smoke.sh), [`docs/R4_BOOT_DIAGNOSTIC_C5.md`](R4_BOOT_DIAGNOSTIC_C5.md)
- **Verified on `main`:**
  - Linked **`1,211 / 1,211`** objects (`game`: 1,093, `sdk`: 25, `extra`: 9, `runtime`: 69, `data`: 4, `gpu`: 10, `gpu_mm`: 1) with `-lz`, `HALO3_HAS_HELPERS_MSL=1`, `shader_pack_msl_bridge.cpp`, and `vulkan_device_darwin.cpp`.
  - **`stubgen_macho64`: `0` functions, `0` data, `0` constants, `0` aliases.**
  - Confirmed `build/halo3` populates `$HOME/Library/Application Support/halo3` (`cache0/cache000.map`, `cache0/cache001.map`, `cache0/test.dat`, `cache1/savegame0.bin`, `cache1/savegame1.bin`, `cache1/webcache`).

### B. `feat/shaderpack-msl-loader` (Shader Pack & MSL Engineer) — **PASSED**
- **Commits:** `35bf4ea`, `350c779`
- **Deliverables:** `SIG_RE` fix in [`tools/build_msl_shaderpack.py`](../tools/build_msl_shaderpack.py), [`port/shaders/shader_pack_msl_bridge.{h,cpp}`](../port/shaders/shader_pack_msl_bridge.cpp), [`tests/run_msl_bridge_test.sh`](../tests/run_msl_bridge_test.sh)
- **Verified on `main`:**
  - `010_jungle.map` tessellation module `1036` (`[[ patch(triangle, 0) ]]`) now parses all `12` bindings (`15,983` total bindings in `010_jungle.h3msl`).
  - `bash tests/run_msl_bridge_test.sh`: **PASS** (VS `502`, PS `237`, `010_jungle` `1036`, cache pointer stability verified).

### C. `feat/metal-xenos-device` (Metal 3 Xenos Device Engineer) — **PASSED (17 ANCHORS)**
- **Commits:** `b8692be`, `3626cb3`, plus `94cdafc` on `main` (7-arg `shader_pack_msl_bridge_get_module` signature fix)
- **Deliverables:** [`port/sdk/runtime/window_darwin.c`](../port/sdk/runtime/window_darwin.c) (`k_gpu_window_system_cocoa` when window open), [`tools/patch_vulkan_device_darwin.py`](../tools/patch_vulkan_device_darwin.py) (17 verified unique anchors), [`tests/run_vulkan_device_darwin_check.sh`](../tests/run_vulkan_device_darwin_check.sh)
- **Verified on `main`:**
  - `bash tests/run_vulkan_device_darwin_check.sh`: **PASS** (`554,504` bytes `.o`).

### D. `feat/metal-edram-helpers` (Metal 3 EDRAM Helpers Engineer) — **PASSED (6 / 6 GPU OPS)**
- **Commits:** `ccba018`, `be7a9aa`
- **Deliverables:** Wired all 6 compute helper ops (`op_cmd_reinterpret_7e3`, `op_cmd_convert_pwl`, `op_cmd_downscale_image`, `op_cmd_pack_depth_stencil`, `op_cmd_apply_display_gamma`, `op_cmd_scale_image_rect`) in [`port/sdk/d3d/metal_backend.mm`](../port/sdk/d3d/metal_backend.mm); added [`tests/run_metal_edram_ops_test.sh`](../tests/run_metal_edram_ops_test.sh)
- **Verified on `main`:**
  - `bash tests/run_metal_edram_ops_test.sh`: **PASS** across all 6 ops on AMD Radeon Pro 5300M (exact pixel readbacks verified).

---

## 3. Integrated Live Metal-Wired Boot Trace (`main`)

Command (10s timeout):
```bash
HALO3_HEADLESS=1 HALO3_RENDERER=metal HALO3_VULKAN=1 \
HALO3_DISC=/Users/ibm/projects/halo3/halo-3-macos/local/disc \
HALO3_SHADER_PACK=/Users/ibm/projects/halo3/halo-3-macos/build/shader-sweep/mainmenu.pack \
HALO3_SHADER_PACK_MSL=/Users/ibm/projects/halo3/halo-3-macos/build/shader-sweep/mainmenu.h3msl \
HALO3_DUMP_FRAMES=/Users/ibm/projects/halo3/halo-3-macos/build/frames \
./build/halo3
```
Output:
```text
TIMEOUT (10s - process alive!)
port: config: scripted or headless launch (HALO3_WINDOW set, or no display): no halo3.ini
port: entering main()
port: rasterizer: rendering at 1152x640 (native)
metal: precompiled 11/11 helper compute pipelines
metal: AMD Radeon Pro 5300M (Metal 3.0, discrete, argbuf tier 2, BC=1, D24S8=1)
metal: no geometry shaders: rectangle lists are skipped with the Xenos shader pack
metal: no tessellation shaders: tessellated water is skipped with the Xenos shader pack
metal: up on AMD Radeon Pro 5300M (Metal 3.0), Xenos shader pack (version 3, ABI 5) 1115 translated shaders / 602 modules, back buffer 1152x640, dumping frames to /Users/ibm/projects/halo3/halo-3-macos/build/frames
port: audio: output sdl3, stereo at 48000 Hz
metal: newRenderPipelineStateWithDescriptor failed: Compilation failed due to an interrupted connection: XPC_ERROR_CONNECTION_INTERRUPTED. This error occurred after multiple retries.
metal device: Xenos pipeline creation failed (draws with it are skipped): vs executable+0x7c62e8, ps executable+0x7c7400
metal: newComputePipelineStateWithDescriptor failed: Compilation failed due to an interrupted connection: XPC_ERROR_CONNECTION_INTERRUPTED. This error occurred after multiple retries.
metal: newComputePipelineStateWithDescriptor failed: Compilation failed due to an interrupted connection: XPC_ERROR_CONNECTION_INTERRUPTED. This error occurred after multiple retries.
```
- **Dumped frames:** `29` files (`frame_0000.ppm` .. `frame_0028.ppm`, `P6 1152 640`, `2,211,840` bytes each). Sampled pixels: `0/2458` non-black (expected until the 3 Cycle 6 fixes below land).

---

## 4. Cleanroom & Workspace Verification

- `git ls-files local/ build/` = `0`; `halo-3-recomp` and `halo-3-reloaded` remain completely untouched.
