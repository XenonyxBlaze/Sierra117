# R4: Frame Pacing & A/V Sync Audit, Fixes, and Verification (C18)

**Branch:** `feat/frame-pacing-av-sync`  
**Owner Scope:** Render/Present Frame Pacing & Bink/CoreAudio A/V Sync (`port/sdk/d3d/metal_backend.mm`, `tests/run_av_pacing_c18.sh`, `docs/R4_AV_PACING_C18.md`)  
**Machine:** x86_64 macOS, AMD Radeon Pro 5300M (Metal 3.0, discrete, Argument Buffers Tier 2, `BDA=1`, `BC=1`, `D24S8=1`)  
**Target Scale:** `HALO3_RES_SCALE=2` (`2304x1280` render target, `1152x640` windowed / `2304x1280` offscreen)

---

## 1. Audit & Root Causes

Baseline profiling (`build/baseline_c18/` against prebuilt `halo-3-macos/build/halo3`, with `HALO3_FRAME_STATS=30/60`, `HALO3_FRAME_TRACE`, `HALO3_BINK_TRACE=1`, `HALO3_AUDIO_TRACE=1`) identified four primary frame-pacing and A/V sync bottlenecks in `port/sdk/d3d/metal_backend.mm`:

1. **Synchronous Texture & Buffer Uploads (`op_image_upload`, `op_buffer_upload`)**
   - `metal_backend.mm` previously had no deferred upload command buffer and no per-frame staging ring. Every `op_image_upload` and `op_buffer_upload` allocated a fresh `MTLBuffer` (`newBufferWithBytes` / `newBufferWithLength`), created a standalone `MTLCommandBuffer`, committed it, and called `[cb waitUntilCompleted]` (`immediate_submits++`).
   - During `intro_60.bik`, Bink allocates and uploads 3 planar textures (`Y`/`Cr`/`Cb`) per frame (`sync 3 alloc 3 tex 3`), stalling **4.25–31.54 ms/frame** synchronously on the draw thread (`87 sync uploads (2.9/frame), 0 batched`).
   - Because CoreAudio (`port/sdk/audio/audio_darwin.c` via SDL3 `AudioStream`, 48 kHz stereo) plays continuously at wall-clock `1.000x` while the 30 Hz game loop caps `intro_60.bik` (`29.97 FPS`) to at most 1 video frame per tick, early upload + archive stalls pushed Bink video behind audio (`late 396 ms` at frame 31 -> `1138 ms` at frame 181 -> **`1213–1226 ms` behind** through frame 541).
   - During `010_jungle` (`2304x1280`) and `005_intro`, map/texture streaming triggered `622–643` synchronous uploads in the first 30–60 frames (`44.74 ms/frame` average `submit+GPU wait+present`) plus `30–65 ms` mid-gameplay stalls.

2. **Double-Buffered Frame Ring (`frames_in_flight = 2`) Serialization**
   - `populate_caps()` and `metal_gpu_backend_create()` defaulted `frames_in_flight` to `2u`, causing `op_frame_begin()`'s `dispatch_semaphore_wait(f.semaphore, DISPATCH_TIME_FOREVER)` to block waiting for frame `N-2` on the GPU.
   - In non-headless `mainmenu` (`win_menu.log`), CPU recording took only **11.4–13.1 ms/frame**, yet `op_frame_begin()` blocked **38–47 ms** every frame, capping the 3D menu at **11.2–21.0 FPS** (`47.73–88.94 ms/frame`).
   - In `010_jungle` (`2304x1280`), `begin` blocked **20–42 ms** whenever GPU+CPU overlap exceeded one frame interval.
   - `configure_metal_layer()` also did not configure `CAMetalLayer.maximumDrawableCount = 3`.

3. **Missing GPU Frame Timestamps (`gpu_frame_ms`)**
   - `s_metal_state::stats.gpu_frame_ms` was initialized to `-1.0f` and never updated upon `MTLCommandBuffer` completion, so `HALO3_FRAME_STATS` always reported `GPU 0.00 ms/frame (timestamps)`.

4. **Per-Pass Heap Allocations in `mark_live_buffers_resident_*`**
   - `mark_live_buffers_resident_render()` and `mark_live_buffers_resident_compute()` heap-allocated a new `std::vector<__unsafe_unretained id<MTLResource>>` on every render/compute encoder open.

*(Note: `MTLBinaryArchive` / `serializeToURL` / `rpd_eligible_for_binary_archive` paths in `metal_backend.mm` belong to `feat/pso-prewarm-no-stutter` and were left untouched.)*

---

## 2. Implemented Fixes (`port/sdk/d3d/metal_backend.mm`)

1. **Deferred Per-Frame Upload Command Buffer & 16 MiB Staging Ring**
   - Added `k_metal_staging_ring_size = 16u * 1024u * 1024u` (`MTLResourceStorageModeShared`), per-frame `upload_cb`, `upload_blit_enc`, `submitted_upload_cb`, `staging_ring`, `staging_cursor`, and `retired_upload_buffers` to `s_metal_frame`.
   - Added `ensure_upload_blit()`, `staging_ring_alloc()` (with overflow `MTLBuffer` fallback retired to `f.retired_upload_buffers`), and `flush_pending_uploads_sync()` (for synchronous `op_buffer_download` / `op_wait_idle` / `op_destroy` barriers).
   - Added `uploads` / `upload_serial` to `s_gpu_buffer` and `used` / `upload_serial` to `s_gpu_image` (marking `used = true` across `op_cmd_begin_rendering`, `op_cmd_copy_image`, `op_cmd_copy_rects`, `op_cmd_copy_buffer_to_image`, and `op_cmd_copy_image_to_buffer`).
   - Updated `op_buffer_upload()` and `op_image_upload()` (both standard and `packed16_rgba8` unpack paths) to batch first-time and same-frame pending uploads into `f.upload_cb` (`stats.deferred_uploads++`) when `m->recording != 0`, eliminating per-frame `[cb waitUntilCompleted]` stalls.
   - Committed `f.upload_cb` strictly ahead of `cb` on `m->queue` inside `op_frame_end()`, and waited/cleaned up `submitted_upload_cb`, `staging_ring`, and `retired_upload_buffers` in `destroy_frame_retired()`, `op_frame_wait()`, and `op_destroy()`.

2. **Triple Buffering (`frames_in_flight = 3`) & Layer Drawable Count**
   - Added `resolve_frame_count()` used consistently by both `populate_caps()` and `metal_gpu_backend_create()`: honors explicit `info->frames_in_flight` when non-zero (preserving existing unit tests that set `frames_in_flight = 2`), defaults to `3u` when `info->frames_in_flight == 0` (such as `halo3`), and supports `HALO3_FRAMES_IN_FLIGHT=1..4`.
   - Set `m->layer.maximumDrawableCount = 3` (under `@available(macOS 10.13.2, *)`) in `configure_metal_layer()`, preserving `displaySyncEnabled` behavior (`vsync != 0u`).

3. **Real Metal GPU Frame Timing & Residency Scratch Reuse**
   - Populated `m->stats.gpu_frame_ms` in `op_frame_end()`'s completion handler via `(float)((completed.GPUEndTime - completed.GPUStartTime) * 1000.0)` (`@available(macOS 10.15, *)`).
   - Replaced per-pass stack vectors in `mark_live_buffers_resident_render()` and `mark_live_buffers_resident_compute()` with reusable `s_metal_state::live_buffers_scratch`.

---

## 3. Build & Verification Results

### 3.1 Build & Unit Tests
All builds and tests ran cleanly inside `/Users/ibm/projects/halo3/worktrees/frame-pacing-av-sync` (`HALO3_BUILD_ROOT="$PWD/build"`):
- `HALO3_BUILD_ROOT="$PWD/build" HALO3_RETAIL_PE="/Users/ibm/projects/halo3/halo-3-macos/local/reference/default.pe" bash tools/build_stage1_darwin.sh` -> **PASS** (`1212/1212` compiled, 0 failed; linked `build/halo3`).
- `bash tests/run_metal_backend_test.sh` -> **PASS** (`Metal 3 backend smoke test completed cleanly`).
- `bash tests/run_metal_swapchain_test.sh` -> **PASS** (`CAMetalLayer drawable acquired (640x360), cleared to Halo 3 cobalt blue, and presented`).
- `bash tests/check_darwin_all_compile.sh` -> **PASS** (`28` Darwin SDK C files with `-Wall -Wextra -Werror`).
- `bash tests/run_darwin_c2_tests.sh` -> **PASS** (`ALL DARWIN C2 TESTS PASSED`).

### 3.2 Before vs After Frame Pacing & A/V Sync Metrics

| Scenario (`RES_SCALE=2`) | Before (`baseline_c18/`) | After (Isolated `after_c18/` & `tests/run_av_pacing_c18.sh`) |
|---|---|---|
| **Non-headless `intro_60.bik` (`1152x640` window, `2304x1280` render)** | `frames 1..30`: **21.6 FPS** (`46.27 ms`, worst `282.43 ms`), `70` sync uploads, `0` batched<br>`frames 31..240`: **20.9–29.5 FPS** (`33.85–47.77 ms`), `87` sync uploads/window, `0` batched<br>Bink A/V lag: `late 396 -> 1225 -> 1213 ms` (only reached frame 541 in 22s)<br>Audio: `drop-outs 0` | Warm (`win_intro_warm.log`): `frames 1..30`: **28.9 FPS** (`34.60 ms`, `submit 0.36 ms`), `0` sync, `79` batched; `frames 31..480`: **30.0 FPS locked** (`33.31–33.36 ms`, `GPU 5.73–8.10 ms`, `submit 0.04–0.05 ms`), Bink lag **`52–76 ms`** (`drop-outs 0`).<br>Cold C18 harness (`intro.log`): `steady_fps=28.79` (`frames 121..600`: `26.1–30.0 FPS`, `GPU 4.83 ms`), `sync=0`, `batched=1740`, `drop-outs=0`, `SIGTERM_EXIT=clean`. |
| **Non-headless `mainmenu` 3D background (`1152x640` window, `2304x1280` render)** | `frames 1..30`: **11.2 FPS** (`88.94 ms`)<br>`frames 31..150`: **16.6 -> 18.5 -> 18.4 -> 21.0 FPS** (`47.73–60.38 ms`, `begin` blocked `38–47 ms`) | `win_menu.log` (`frames 61..150`): **30.0 FPS locked** (`33.30–33.36 ms`, `median 33.26–33.37 ms`, `worst 34.28 ms`, `submit 0.03–0.04 ms`, `GPU 28.23–28.51 ms`, `sync=0`)<br>C18 harness (`mainmenu.log`, `frames >= 61`): **`steady_fps=27.88`**, `frames 241..390`: **28.1–30.0 FPS** (`submit 0.03–0.04 ms`), `SIGTERM_EXIT=clean`. |
| **Non-headless `CAMPAIGN LOBBY` (`win_menu.log`)** | `frames 151..270`: **22.3–27.3 FPS** (`36.67–44.75 ms`, `25` sync uploads) | `frames 241..330`: **29.5–30.0 FPS** (`33.33–33.90 ms`, `GPU 29.37–31.29 ms`, `sync=0`). |
| **`010_jungle` (`2304x1280`, `RES_SCALE=2`)** | `frames 1..60`: **7.3 FPS** (`137.48 ms`, `submit 44.74 ms`), `622` sync uploads, `0` batched<br>`frames 61..180`: **14.4–15.0 FPS**, `144` sync uploads<br>`frames 181..540`: **22.2–29.3 FPS** (`34.13–45.08 ms`, `GPU` unmeasured `0.00 ms`) | `jungle2.log`: `frames 1..60`: `3` sync uploads, `1054` batched; `frames 181..240`: **26.5 FPS** (`37.71 ms`, `submit 0.02 ms`, `GPU 37.71 ms`, `sync=0`)<br>C18 harness (`jungle_2x.log`, 45s cold `av.metallib` through `frame 840`): **`steady_fps=22.14`**, **`steady_sync=1`** (`frames 61..840`: `1` sync upload vs `157` before; `GPU 41.92 ms`), `SIGTERM_EXIT=clean`. |

### 3.3 C18 Automated Harness (`tests/run_av_pacing_c18.sh`)
Command: `bash tests/run_av_pacing_c18.sh` (using isolated `HOME="$PWD/build/tmp_c18_av_home"` and `HALO3_METAL_ARCHIVE="$HOME/av.metallib"`):
- `intro` (`HALO3_HEADLESS=0`, `HALO3_WINDOW=1`, `RES_SCALE=2`): `steady_fps=28.79`, `sync=0`, `batched=1740`, `drop-outs=0`, `XPC_ERROR=0`, `SIGSEGV=0`, `SIGILL=0`, `SIGABRT=0`, `called_inside_render_pass=0`, `SIGTERM_EXIT=clean`.
- `mainmenu` (`HALO3_HEADLESS=0`, `HALO3_WINDOW=1`, `RES_SCALE=2`): `steady_fps=27.88` (tail `frames 331..390`: `30.0 FPS`), `XPC_ERROR=0`, `SIGSEGV=0`, `SIGILL=0`, `SIGABRT=0`, `called_inside_render_pass=0`, `SIGTERM_EXIT=clean`.
- `jungle_2x` (`HALO3_HEADLESS=1`, `HALO3_PROBE_MAP=010_jungle`, `RES_SCALE=2`, `2304x1280`): `steady_fps=22.14` (`last_frame=840`), `steady_sync=1`, `XPC_ERROR=0`, `SIGSEGV=0`, `SIGILL=0`, `SIGABRT=0`, `called_inside_render_pass=0`, `SIGTERM_EXIT=clean`.
- Final result: **`PASS: C18 Frame Pacing & A/V Sync verification passed all checks.`**
