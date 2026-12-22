# Cycle 25 Report: Cutscene Parity, Uncapped Frame Pacing & GPU Profiling

**Date:** 2026-12-22  
**Branch / Target:** `main` (via `feat/cutscene-clear-dof`, `feat/gpu-perf-60fps`, `feat/gpu-perf-uncapped`)  
**Hardware:** Intel MacBook Pro 16" (x86_64), AMD Radeon Pro 5300M (20 CUs, 4 GB GDDR6, Metal 3.0)

---

## 1. Cutscene Root Causes & Fixes

### 1.1 Missing Sub-Rect Clears (`op_cmd_clear_attachments`)
- **Symptom:** *Arrival* (`005_intro` Cutscene 1) rendered with a solid white `(1,1,1)` skybox cutout, pitch-black geometry/AR, concentric rings, neon-gold ferns, a frozen explosion across frames `2000..2500`, and 4 repeated Forerunner plates + vertical sky stripes in `rt1`.
- **Root cause:** `op_cmd_clear_attachments` in `port/sdk/d3d/metal_backend.mm` was an empty `TODO(phase3)` stub. Every letterboxed cutscene clear (`rects 1 (0,75,1152,565)`) and shadow-map sub-rect clear (`912x912`, `808x808`) failed `can_defer` in `port_vk_clear` (`vulkan_device_darwin.cpp`) and was silently dropped. Stale `rt0`, `rt1`, `ds`, and shadow-map contents persisted from frame to frame.
- **Fix:** Implemented `op_cmd_clear_attachments` in `port/sdk/d3d/metal_backend.mm` using cached clear PSOs (`ensure_clear_pipeline`), per-attachment `writeMask`, depth/stencil replace state (`get_depth_stencil_state`), `occlusion_suspend`/`occlusion_resume`, and scissor-clipped triangle draws for every rect.

### 1.2 Half-Resolution DoF Buffer Scaling (`t32` `576x320`)
- **Symptom:** Stepped/ghosted edges on moving silhouettes where `kernel_5` depth-of-field blur ran at `2x` (`1152x640`) using guest-texel offsets (`1/576, 1/320`).
- **Root cause:** `target_res_scale()` only clamped `<= g_back_buffer_width / 4u && <= g_back_buffer_height / 4u` to `1x`, letting `576x320` (`t32`) scale to `2x`.
- **Fix:** Added `target_res_scale_half_res` anchor in `tools/patch_vulkan_device_darwin.py` clamping `<= g_back_buffer_width / 2u && <= g_back_buffer_height / 2u` to `1u`.

### 1.3 Verification (Headless `005_intro` & `010_jungle`)
- Re-captured `005_intro` frames `1350..2700` (`HALO3_DUMP_EVERY=150`): meteor streak (`1350`), jungle canopy/mist (`1950`, `2100`), Marines/Johnson/Arbiter (`2250`), Johnson close-up (`2400`), Marine/Chief (`2550`, `2700`) all render cleanly with zero skybox corruption, zero frozen explosion, and zero after-images.

---

## 2. Performance & Uncapped FPS Analysis (`HALO3_FPS=0`)

### 2.1 Optimizations Landed
1. **Read/Write BDA Buffer Residency Split (`metal_backend.mm`):**
   - `mark_live_buffers_resident_render` / `compute` previously marked all live buffers as `MTLResourceUsageRead | MTLResourceUsageWrite`, forcing AMD GFX10 write barriers between passes. Split into `MTLResourceUsageRead` for vertex/index/uniform/transfer buffers and `Read | Write` only for `k_gpu_buffer_storage`.
2. **Concurrent Memexport Compute + Dependency-Only Barriers (`metal_backend.mm`, `tools/patch_vulkan_device_darwin.py`):**
   - Switched `ensure_compute_encoder` to `MTLDispatchTypeConcurrent`, coalesced duplicate compute barriers, and added `xe_memexport_concurrent_metal` so `memexport` dispatches only emit barriers when `xe_memexport_sync_ranges` finds overlapping ranges (`sync.count > 0`).
3. **O(1) Binding-Remap LUT (`s_metal_binding_lut` in `metal_backend.mm`):**
   - Replaced linear `std::vector` scans in `find_binding_remap` (previously #1 CPU hotspot in `apply_bind_group_render`) with a `[4][3][256]` lookup table built once per pipeline.
4. **Compute-Only `Untracked` Storage + `MTLFence` (`metal_backend.mm`):**
   - Marked `k_gpu_buffer_storage` as `MTLResourceHazardTrackingModeUntracked` with `storage_fence` updated only on compute/blit encoders and waited on once at the next render/compute/blit encoder (zero fence overhead on render-to-render transitions).

### 2.2 What Did Not Help (Documented for Future Cycles)
- **`MTLResourceStorageModeManaged` for `g_rings[i]` + `didModifyRange:`:** Tested and **reverted**. `didModifyRange:` on the 64 MB upload ring slowed `pass=3` (`6.22 ms -> 10.92 ms`) and `pass=7` (`7.04 ms -> 9.17 ms`) due to macOS page-tracking/DMA overhead.
- **Global `MTLFence` on all render passes:** Updating/waiting on `MTLFence` on every render pass regressed `010_jungle` GPU time (`21.1 ms -> 26.7 ms`); restricting `updateFence` to compute/blit encoders avoided that penalty.
- **Default `HALO3_FPS=60` at `RES_SCALE=2` (`2304x1280`):** Kept default `HALO3_FPS=30` in `port/sdk/runtime/entry_darwin.c` because `RES_SCALE=2` is GPU-bound at `~32–41 ms` on the 5300M, making `30 FPS` steadier at `2x` (`20.1 FPS` vs `14.3 FPS` during live handoff).

### 2.3 Per-Pass GPU Breakdown (`010_jungle`, `1152x640`, Radeon Pro 5300M)
- `pass=0` (55 `1x64` `memexport` compute dispatches): `~5.9–6.5 ms`
- `pass=3` (804 prepass draws): `~6.2 ms`
- `pass=7` (635 lighting draws): `~7.0 ms`
- Remaining ~70 passes (shadows, bloom, DoF, composite): `~2.5 ms`

### 2.4 Uncapped Benchmark Results (`HALO3_FPS=0 HALO3_RES_SCALE=1`, Headless)
| Map / Scene | Wall ms/frame (median) | FPS | GPU ms/frame |
|---|---:|---:|---:|
| `mainmenu` (`1152x640`) | `12.10 ms` (`worst 13.00 ms`) | **82.8 FPS** | `12.09 ms` |
| `010_jungle` (`1152x640`) | `24.23 ms` (`worst 25.76 ms`) | **41.2 FPS** | `22.07 ms` |
| `005_intro` (`1152x640`) | `25.20 ms` (`avg 25.06 ms`) | **40.0 FPS** | `25.05 ms` |

At `1x` (`1152x640`), CPU/driver overhead above GPU hardware time is down to `0.01–2.16 ms`. Further gains beyond `~41 FPS` in `010_jungle` on the 20-CU Radeon Pro 5300M require reducing GPU-side shader/memexport cost (e.g., batching `memexport` dispatches or a small `Private` VRAM ring mirror via `upload_cb` blit).

---

## 3. Reproducible Commands for Future Cycles
- **Uncapped 1x (`1152x640`) benchmark:**
  ```bash
  HALO3_RENDERER=metal HALO3_VULKAN=1 HALO3_DISC=local/disc \
  HALO3_PROBE_MAP=010_jungle HALO3_HEADLESS=1 HALO3_SKIP_INTRO=1 \
  HALO3_PIPELINE_CACHE=1 HALO3_FPS=0 HALO3_RES_SCALE=1 HALO3_FRAME_STATS=60 \
  HALO3_INPUT_SCRIPT="90000:noop:10" ./build/halo3
  ```
- **Headless *Arrival* cutscene frame capture (`frame_*.ppm`):**
  ```bash
  HALO3_RENDERER=metal HALO3_VULKAN=1 HALO3_DISC=local/disc \
  HALO3_PROBE_MAP=005_intro HALO3_HEADLESS=1 HALO3_SKIP_INTRO=1 \
  HALO3_PIPELINE_CACHE=1 HALO3_INPUT_SCRIPT="90000:noop:10" \
  HALO3_DUMP_FRAMES=/tmp/arr_frames HALO3_DUMP_EVERY=150 ./build/halo3
  ```
  *(Note: frame dump env var is `HALO3_DUMP_FRAMES` and output format is `.ppm`, convertible via `sips -s format png`.)*
