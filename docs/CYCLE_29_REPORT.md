# Cycle 29 Report — Render-Thread Freeze Fix (`prewarm_lock` / `s_xe_layout_lock` Contention)

## Root Cause Analysis (`perf_latest.tsv` + Live Sampling)
- Analyzed the 34.4-minute (`2065.26 s`) fullscreen `1x` playthrough (`~/Library/Application Support/halo3/perf_latest.tsv`):
  - Sustained median framerate was **67.4 FPS** (max **117.7 FPS**, median GPU **12.8 ms**).
  - However, **11 multi-second freezes (3.1 s – 13.3 s)** occurred even when `pso_delta` was `0..9` and `gpu_ms` was `0.6–25.2 ms`, with `cpu_pct` dropping to `34–59%` while audio and controls kept running.
- Reproduced the exact freeze in cold-cache `050_floodvoi` (`1848.6 ms` and `1863.4 ms` hitches at `t=19–22s`) and captured a live `sample` trace:
  - **Root cause #1 (`xe_module` -> `prewarm_lock`):** Background `s_mono_jobs` threads called `xe_pipeline_monolithic()` -> `xe_module()` -> `prewarm_lock()` (`g_prewarm.monitor`) -> `darwin_metal_load_module()` -> `compile_msl_shader()` (`MTLCompilerService` XPC). Holding `g_prewarm.monitor` across 1.5–13 s MSL compilations blocked `port_vk_present` on the render thread (`1223 ms` in `port_gpu_monitor_lock`), freezing visuals while audio/input kept running.
  - **Root cause #2 (`xe_pipeline_monolithic` -> `s_xe_layout_lock(true)`):** Background `s_mono_jobs` threads also held `s_xe_layout_lock(true)` (`g_xe_layout_readers++`) across `gpu_graphics_pipeline_create_stages()`, blocking `xe_layout_call` writers on the render thread.
  - **Root cause #3 (`darwin_metal_load_module` & `s_mono_jobs`):** `g_metal_module_shaders` lacked a dedicated mutex when `g_prewarm.monitor == 0`, and `s_mono_jobs` used an $O(N)$ linear scan instead of an $O(1)$ hash map.

## Changes Implemented
- **`tools/patch_vulkan_device_darwin.py`:**
  - `xe_module_metal_loader`: On Metal (`k_gpu_backend_metal`), `xe_module()` bypasses `prewarm_lock()` and calls `darwin_metal_load_module()` directly.
  - `darwin_metal_load_module`: Protected `g_metal_module_shaders` with a dedicated `s_metal_module_mtx` locked only around cache lookup and insertion (never during `metal_shader_create_msl`).
  - `xe_pipeline_monolithic_skip_layout_lock_metal`: Skipped `s_xe_layout_lock` on Metal (`g_xe_layout` is immutable).
  - `s_mono_jobs`: Replaced the $O(N)$ linear scan with `s_map s_mono_index` ($O(1)$ lookup) and avoided synchronous fallback recompile when an async job already failed (`status == 1 && pipeline == 0`).
- **`port/sdk/d3d/metal_backend.mm`:**
  - Added per-phase hitch breakdown (`beg_wait`, `acq`, `end`) to `[perf-hitch]` and `~/Library/Application Support/halo3/perf_hitches.log`.

## Verification
- **Cold-cache `050_floodvoi` (`ins=2`, `1x`, `HALO3_HEADLESS=1`, `35 s`):**
  - Before fix: `frame=2024 wall=1848.6ms`, `frame=2142 wall=1863.4ms`.
  - After fix: **0 multi-second freezes** (`201–227 FPS`, `worst=7.6–11.8ms` during `PSO +3`/`PSO +6`; only 2 brief `261–298ms` map/zone load hitches).
- **Heavy combat stress (`050_floodvoi` `ins=2` with prewarmed cache):** `steady_fps=144.6`, `peak_fps=248.7`, `pso_stalls_over_2ms=0`, `segv=0`, `xpc=0`.
