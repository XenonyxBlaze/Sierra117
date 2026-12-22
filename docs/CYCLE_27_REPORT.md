# Cycle 27 Report — Lock-Free Async PSO Compilation, Render State Cache, and Deep-Combat Stress Test

**Date:** 2026-12-23
**Branch:** `feat/combat-60fps` (merged `--no-ff` to `main`)

## Root Causes Fixed

1. **Multi-second PSO freezes (`2.4–4.9 s`) in deep `010_jungle` combat ([metal_backend.mm](file:///Users/ibm/projects/halo3/halo-3-macos/port/sdk/d3d/metal_backend.mm), [patch_vulkan_device_darwin.py](file:///Users/ibm/projects/halo3/halo-3-macos/tools/patch_vulkan_device_darwin.py)):**
   - `op_graphics_pipeline_create`, `op_compute_pipeline_create`, and `compile_library_locked` held `m->compiler_mutex` across Metal's blocking `newRenderPipelineStateWithDescriptor:`, `newComputePipelineStateWithDescriptor:`, and `newLibraryWithSource:` calls. When `s_mono_jobs` spawned dozens of background workers at once, the draw thread blocked behind all queued workers on `compiler_mutex`.
   - Removed `compiler_mutex` around Metal's thread-safe compile/PSO creation calls (retaining `compiler_mutex` only for the `<1 ms` `session_rpd_buckets` / `MTLBinaryArchive` mutation), and capped concurrent `s_mono_jobs` workers at 6.
   - Verified `PSO +167` and `PSO +91` compiled asynchronously while maintaining `61 FPS` with zero freeze.

2. **Render-encoder CPU overhead & full-screen discard clears ([metal_backend.mm](file:///Users/ibm/projects/halo3/halo-3-macos/port/sdk/d3d/metal_backend.mm)):**
   - Added `s_metal_render_enc_cache` (`enc_cache`) to deduplicate `setRenderPipelineState:`, `setDepthStencilState:`, graphics state, `setViewport:`, `setScissorRect:`, textures, samplers, and vertex/fragment buffers (using `setVertexBufferOffset:` / `setFragmentBufferOffset:` when only dynamic offset changes).
   - Switched `k_gpu_discard_color` in `op_cmd_begin_rendering` from `MTLLoadActionClear` to `MTLLoadActionDontCare`.
   - Boosted `010_jungle` combat walkthrough (`t=36–43s`) from `49–53 FPS` (`GPU 15–16 ms`) to **`88.8–115.3 FPS`** (`GPU 7.6–8.8 ms`).

3. **Real Deep-Combat Stress Test ([run_heavy_combat_stress_c26.sh](file:///Users/ibm/projects/halo3/halo-3-macos/tests/run_heavy_combat_stress_c26.sh)):**
   - Upgraded from 24s spawn-only `peak_fps` checks to deeper checkpoints (`050_floodvoi` `ins=2` for 35s with movement + firing; `010_jungle` `ins=1` 45s combat walkthrough with movement + firing) gating on **sustained `steady_fps >= 60.0`**, `0` PSO stalls `>2 ms`, and `0` segv/xpc.
