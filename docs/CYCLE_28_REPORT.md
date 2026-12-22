# Cycle 28 Report — CAS Upscaling, Opt-In MetalFX, Full-Campaign PSO Prewarming & Portable `libusb`

**Date:** 2026-12-23
**Branch:** `feat/metalfx-and-pass-opt` (merged `--no-ff` to `main`)

## Summary of Changes

1. **Contrast Adaptive Sharpening (CAS) Swapchain Blit + Opt-In MetalFX ([metal_backend.mm](file:///Users/ibm/projects/halo3/halo-3-macos/port/sdk/d3d/metal_backend.mm), [entry_darwin.c](file:///Users/ibm/projects/halo3/halo-3-macos/port/sdk/runtime/entry_darwin.c)):**
   - Implemented `MTLFXSpatialScaler` (`HALO3_METALFX=1`) in `op_cmd_blit_to_swapchain`, and benchmarked it live on Radeon Pro 5300M (`19.0–19.8 ms` GPU / `51.4–51.9 FPS` vs `16.9–17.0 ms` / `58.3–58.9 FPS` without MetalFX).
   - Upgraded `blit_fs` in `ensure_blit_pipeline` with a zero-extra-pass 5-tap **Contrast Adaptive Sharpening (CAS)** filter for crisp upscaling on Retina displays, kept `HALO3_METALFX=1` opt-in, and set `entry_darwin.c` default to `HALO3_RES_SCALE=1` (with `HALO3_RES_SCALE=2` still selectable via env/`halo3.ini`).

2. **Full-Campaign PSO Prewarming (`build/prewarm/metal_pso*.metallib`):**
   - Prewarmed all 9 remaining campaign maps (`020_base` through `130_epilogue`, 25 s each at `2x` with `HALO3_PIPELINE_ASYNC=0`) into `metal_pso.metallib` + `d1..d10` (`0` crashes, `0` XPC errors, `0` archive serialization errors).

3. **Portable USB Controller Support ([input_darwin.c](file:///Users/ibm/projects/halo3/halo-3-macos/port/sdk/runtime/input_darwin.c), [package_macos_app.sh](file:///Users/ibm/projects/halo3/halo-3-macos/tools/package_macos_app.sh)):**
   - Verified connected PowerA Xbox Series X wired controller (`VID 0x20d6`, `PID 0x2004`) opens and claims interface `0` via `libusb-1.0`.
   - Updated `ensure_libusb()` to check `@executable_path/../Frameworks/libusb-1.0.dylib` first, and updated `package_macos_app.sh` to bundle & sign `libusb-1.0.dylib` inside `Halo3.app/Contents/Frameworks/`.

4. **Disk Housekeeping:**
   - Cleaned old `build/tmp_c*` / `build/frames_c*` directories and pruned merged worktrees, freeing **80 GB** (`127 Gi` → `207 Gi` free).
