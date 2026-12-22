# Cycle 26 Report — Zero-Sync Uploads, Per-Pass BDA Residency, and Post-Exit Main Menu Fix

**Date:** 2026-12-22
**Branch:** `feat/zero-sync-uploads` (merged `--no-ff` to `main`)
**Target Machine:** MacBookPro16,1 (`x86_64`, AMD Radeon Pro 5300M 4 GB Metal 3.0)

---

## Summary of Fixes

1. **Async Monolithic PSO Fix for Export-Flagged Particle/Projectile Draws ([patch_vulkan_device_darwin.py](file:///Users/ibm/projects/halo3/halo-3-macos/tools/patch_vulkan_device_darwin.py)):**
   - Removed `|| (g_export.base != 0)` from the `exports` gate in `xe_pipeline_async_metal_monolithic` so normal draws occurring while `BeginExport..EndExport` is active no longer force synchronous Metal PSO compilation on the draw thread.
2. **Deferred In-Pass Texture Uploads ([metal_backend.mm](file:///Users/ibm/projects/halo3/halo-3-macos/port/sdk/d3d/metal_backend.mm)):**
   - Updated `op_image_upload` (`packed16_rgba8` and standard upload paths) to end the active encoder, blit asynchronously on the active command buffer, and reopen the active render pass via `reopen_render_pass(m)` instead of blocking on `[cb waitUntilCompleted]`.
   - Verified `0 sync uploads (0.0/frame)` across `010_jungle` gameplay.
3. **Per-Pass BDA Residency & Fast Stale-Resource Eviction ([metal_backend.mm](file:///Users/ibm/projects/halo3/halo-3-macos/port/sdk/d3d/metal_backend.mm), [patch_vulkan_device_darwin.py](file:///Users/ibm/projects/halo3/halo-3-macos/tools/patch_vulkan_device_darwin.py)):**
   - **Root cause of post-exit Main Menu slowdown (`95–100 FPS` → `28–33 FPS`, `VRAM 1360 MB`):** `sample` profiling showed `823` CPU samples in `amdMtl_HwCmdBufAddIndirectRsrc` inside `mark_live_buffers_resident_render`, because `m->live_buffers` tracked every static `k_gpu_buffer_vertex` and per-draw `g_xe_buffers` (`k_gpu_buffer_storage`) across unloaded maps and called `useResources:` on all of them across all ~115 passes/frame.
   - **Fix:**
     - Excluded `k_gpu_buffer_vertex`-only buffers and per-draw `g_xe_buffers` (`usage == k_gpu_buffer_storage`) from global `m->live_buffers` (keeping only global ring/storage buffers).
     - Populated `stream_views` in `xe_vertex_fetch_fill` whenever `views != 0` and routed Xenos stream residency through `op_cmd_xenos_bind_memory` deduplicated per render/compute pass (`resident_render_serial` / `resident_compute_serial`).
     - Reduced `evict_stale_gpu_resources()` idle threshold from `5400` frames to `300` frames and raised `k_scan_budget = 256`, `k_evict_cap = 64` across `evict_stale_gpu_resources()` and `xenos_evict_stale_buffers()`.

---

## Verification Results

| Check | Result | Key Metrics |
|---|---|---|
| `tests/run_metal_backend_test.sh` | **PASS** | All Metal 3 smoke tests, occlusion, D24S8, and `MTLBinaryArchive` checks passed |
| `mainmenu` → `005_intro` → Save & Quit → `CAMPAIGN LOBBY` (`1x`) | **PASS** | Post-exit `CAMPAIGN LOBBY`: **`95.8–102.1 FPS`** (`avg 9.8 ms`, `GPU 9.6–9.9 ms`), VRAM reclaimed **`1402 MB → 475 MB`** (`0` SIGSEGV) |
| `tests/run_heavy_combat_stress_c26.sh` (`050_floodvoi 1x`) | **PASS** | **`122.1` FPS peak** (up from `94.9`), `0` PSO stalls `>2 ms`, `0` segv/xpc |
| `tests/run_heavy_combat_stress_c26.sh` (`010_jungle 1x`) | **PASS** | **`142.8` FPS peak** (up from `58.7`), `0` PSO stalls `>2 ms`, `0` segv/xpc |
| `tests/run_live_campaign_handoff_c22.sh` (`2304x1280` live windowed) | **PASS** | `rc=0`, `11` dumped frames, `0` XPC/SIGSEGV/archive errors, `~39–43.5 FPS` (`2x` 4× fill-rate) |
