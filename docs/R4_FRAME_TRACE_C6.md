# R4 Frame Trace & Capture Baseline — Cycle 6 (`feat/macho-c6-verify`)

**Date:** December 19, 2026  
**Worktree / Branch:** `/Users/ibm/projects/halo3/worktrees/macho-c6-verify` (`feat/macho-c6-verify`)  
**Binary Tested (Pre-Fix Cycle 5):** `/Users/ibm/projects/halo3/halo-3-macos/build/halo3` (`Mach-O 64-bit executable x86_64`)  
**Capture Script:** [`tests/run_frame_capture_c6.sh`](../tests/run_frame_capture_c6.sh)

---

## 1. Trace Command & Process Lifecycle Observation

Executed against the unmodified Cycle 5 binary with single-thread / no-prewarm overrides and frame 1 tracing enabled:

```bash
cd /Users/ibm/projects/halo3/halo-3-macos
rm -rf build/frames_c6_trace && mkdir -p build/frames_c6_trace
HALO3_HEADLESS=1 HALO3_RENDERER=metal HALO3_VULKAN=1 \
  HALO3_DISC=local/disc \
  HALO3_SHADER_PACK=build/shader-sweep/mainmenu.pack \
  HALO3_SHADER_PACK_MSL=build/shader-sweep/mainmenu.h3msl \
  HALO3_TRACE_FRAME=1 HALO3_PIPELINE_PREWARM=0 HALO3_PIPELINE_THREADS=1 \
  HALO3_DUMP_FRAMES=build/frames_c6_trace \
  ./build/halo3 > build/frames_c6_trace/boot.log 2>&1 &
PID=$!; sleep 12; kill -TERM $PID 2>/dev/null || true; wait $PID 2>/dev/null || true
```

### Critical Process Signal Finding (`SIGTERM` Swallowed)

- Although `kill -TERM $PID` was sent at 12 seconds (`02:03:40`), the process **did not exit on `SIGTERM`**.
- File modification timestamps (`stat`) show:
  - `frame_0000.ppm`: `02:03:30` (2s)
  - `frame_0028.ppm`: `02:03:31` (3s)
  - `frame_0749.ppm`: `02:03:58` (30s — 18s *after* `SIGTERM`)
  - `boot.log` ended: `02:04:05` (37s, terminated by `SIGILL`)
- A separate 3-second probe confirmed `halo3` reports `ALIVE AFTER SIGTERM!` 2s after `kill -TERM`. Cause: SDL3 audio initialization installs a `SIGTERM` signal handler that enqueues `SDL_EVENT_QUIT`, which is never drained when `HALO3_HEADLESS=1` (`port_window_pump()` returns `0` immediately when `g_win == 0`).
- Accordingly, [`tests/run_frame_capture_c6.sh`](../tests/run_frame_capture_c6.sh) sends `kill -TERM`, waits up to 2s, falls back to `kill -KILL` if still alive, and skips any partial final `.ppm` truncated by `SIGKILL`.

---

## 2. Exact `boot.log` Output (37 Lines)

```text
1: port: config: scripted or headless launch (HALO3_WINDOW set, or no display): no halo3.ini
2: port: entering main()
3: port: rasterizer: rendering at 1152x640 (native)
4: metal: precompiled 11/11 helper compute pipelines
5: metal: AMD Radeon Pro 5300M (Metal 3.0, discrete, argbuf tier 2, BC=1, D24S8=1)
6: metal: no geometry shaders: rectangle lists are skipped with the Xenos shader pack
7: metal: no tessellation shaders: tessellated water is skipped with the Xenos shader pack
8: metal: up on AMD Radeon Pro 5300M (Metal 3.0), Xenos shader pack (version 3, ABI 5) 1115 translated shaders / 602 modules, back buffer 1152x640, dumping frames to build/frames_c6_trace
9: port: audio: output sdl3, stereo at 48000 Hz
10: metal: newRenderPipelineStateWithDescriptor failed: Compilation failed due to an interrupted connection: XPC_ERROR_CONNECTION_INTERRUPTED. This error occurred after multiple retries.
11: metal device: Xenos pipeline creation failed (draws with it are skipped): vs executable+0x7c62e8, ps executable+0x7c7400
12: trace clear (deferred): flags f color 0,0,0,1 z 1 stencil 1 rects 1 (0,0,1152,640) rt0 0x2093a020:1152x640/f1a2201bf/r16g16b16a16_sfloat/t1/b5 rt1 - ds -
13: trace draw 0: vs executable+0x7c62e8 ps executable+0x7c7400 pt 5 start 0 count 4 vp 0,0 1152x640 z 0..1 sc 0,0,65535,65535(1) tile 0,0 z 0/0/3 blend 07060706 cw f stencil 0 rt0 0x2093a020:1152x640/f1a2201bf/r16g16b16a16_sfloat/t1/b5 rt1 - ds -
14: trace   ps c0 0 0 0 0 c210 0 0 0 0 c211 0 0 0 0 c212 0 0 0 0 | vs c233 0 0 0 0 c234 0 0 0 0 c235 0 0 0 0
15: trace   ps c1 0 0 0 0 c2 0 0 0 0 c3 1.16412 1.59579 0 -0.870655
16: trace   ps c4 1.16412 -0.813477 -0.391449 0.529705 c5 1.16412 0 2.01782 -1.08167 c6 1 0 0 0.03125 c7 0 0 0 0
17: trace   ps c8 0 0 0 0 c9 0 0 0 0 c10 0 0 0 0 c11 0 0 0 0
18: trace   ps c12 0 0 0 0 c13 0 0 0 0 c14 0 0 0 0 c15 0 0 0 0
19: trace   sampler 0: tex 0xc4aa794 fmt 28000002 dim 0 1280x960x1 levels 1 base 0xa9453000 mip 0x0 id 0 fetch 0a000002 a9453002 0077e4ff 00001400 00000000 00000200 min level 0
20: trace   sampler 1: tex 0xc4aa7c8 fmt 28000002 dim 0 640x480x1 levels 1 base 0xa957f000 mip 0x0 id 0 fetch 06000002 a957f002 003be27f 00001400 00000000 00000200 min level 0
21: trace   sampler 2: tex 0xc4aa7fc fmt 28000002 dim 0 640x480x1 levels 1 base 0xa95d9000 mip 0x0 id 0 fetch 06000002 a95d9002 003be27f 00001400 00000000 00000200 min level 0
22: trace   sampler 3: tex 0xc4aa830 fmt 28000002 dim 0 16x16x1 levels 1 base 0xa9633000 mip 0x0 id 0 fetch 02000002 a9633002 0001e00f 00001400 00000000 00000200 min level 0
23: trace resolve 0: flags 0 rect 0,0,1152,640 -> tex 0xd0f4b88 (fmt 28280136 1152x640 base 0x20b20000) at 0,0 level 0 slice 0 src 0x2093a0a0:1152x640/f1a2001b6/a2b10g10r10_unorm/t1/b0
24: metal device: PORT_VK_PT_RECTLIST without caps.geometry (skipped; CPU/VS expansion seam via metal_rect_expand.h): rasterizer\shaders\pixel_copy
25: metal: newRenderPipelineStateWithDescriptor failed: Compilation failed due to an interrupted connection: XPC_ERROR_CONNECTION_INTERRUPTED. This error occurred after multiple retries.
26: metal device: Xenos pipeline creation failed (draws with it are skipped): vs rasterizer\shaders\decorator_no_wind, ps rasterizer\shaders\decorator_no_wind
27: metal: newRenderPipelineStateWithDescriptor failed: Compilation failed due to an interrupted connection: XPC_ERROR_CONNECTION_INTERRUPTED. This error occurred after multiple retries.
28: metal device: Xenos pipeline creation failed (draws with it are skipped): vs rasterizer\shaders\decorator_default, ps rasterizer\shaders\decorator_default
29: metal: newRenderPipelineStateWithDescriptor failed: Compilation failed due to an interrupted connection: XPC_ERROR_CONNECTION_INTERRUPTED. This error occurred after multiple retries.
30: metal device: Xenos pipeline creation failed (draws with it are skipped): vs shaders\shader, ps shaders\shader_templates\_0_2_0_0_0_0_1_0_0_0
31: metal: newRenderPipelineStateWithDescriptor failed: Compilation failed due to an interrupted connection: XPC_ERROR_CONNECTION_INTERRUPTED. This error occurred after multiple retries.
32: metal device: Xenos pipeline creation failed (draws with it are skipped): vs shaders\shader, ps shaders\shader_templates\_0_1_0_1_2_1_1_0_0_0
33: metal: newRenderPipelineStateWithDescriptor failed: Compilation failed due to an interrupted connection: XPC_ERROR_CONNECTION_INTERRUPTED. This error occurred after multiple retries.
34: metal device: Xenos pipeline creation failed (draws with it are skipped): vs shaders\shader, ps shaders\shader_templates\_0_0_0_0_0_0_0_0_0_0
35: port: signal SIGILL at address 0x00007ff8141c9748
36: port: at 0x00007ff8141c9748, frames: 0x00007ff820ac330b 0x00007ff820ac8189 0x00007ff820abc74a 0x00007ff820b204a9 0x00007ff8141b08b2 0x00007ff81419e32e 0x00007ff820ae3bf5 0x00007ff8141a71b4 0x00007ff8141b08b2 0x00007ff8141a11f7 0x00007ff8141a1c45 0x00007ff8141aa9f3 0x00007ff8141aa3b5 0x00007ff81435081f 0x00007ff81434f81b 0x0000000000000000
37: port: stack: 0x00007ff81419bffc 0x0000700005517590 0x00007ff820ac330b 0x0000000000000000 0x00006000004641e0 0x00007fce8780c0a0 0x0000700005517640 0x0000600000460000 0x0000000000000001 0x000060000117a6a0 0x0000000000000000 0x0000700005517620 0x00007ff820ac8189 0x00007000055175e8 0x00007ff820bbe7d0 0x00006000020d97d8
```

---

## 3. Diagnostic Breakdown

### A. Log Metric Counts

| Pattern | Count | Lines | Notes |
| --- | ---: | --- | --- |
| `XPC_ERROR` | 6 | 10, 25, 27, 29, 31, 33 | All `XPC_ERROR_CONNECTION_INTERRUPTED` in `newRenderPipelineStateWithDescriptor` |
| `failed` | 12 | 10–11, 25–34 | 6 Metal PSO failures + 6 Xenos draw-skip reports |
| `RECTLIST` | 1 | 24 | `rasterizer\shaders\pixel_copy`; fixed `report(0x4d524543ull, ...)` ID suppresses subsequent skips |
| `UNIMPL` | 0 | — | None logged |
| `buffer_device_address` / `BDA` | 0 | — | Disabled (`caps->buffer_device_address = 0u` in `port/sdk/d3d/metal_backend.mm`) |
| `0`-byte draws | 0 | — | `draw 0` has `count 4` |
| `SIGILL` | 1 | 35 | Fatal crash at `0x00007ff8141c9748` (~37s, after mainmenu shader draws begin) |

### B. `XPC_ERROR_CONNECTION_INTERRUPTED` Under Single-Thread (`PREWARM=0`, `THREADS=1`)

**`XPC_ERROR_CONNECTION_INTERRUPTED` still occurs even with `HALO3_PIPELINE_PREWARM=0 HALO3_PIPELINE_THREADS=1`.**

- Because `HALO3_PIPELINE_PREWARM=0` disables the background prewarm pool (`prewarm_start()` returns early in `vulkan_device.cpp`), all PSO creation ran synchronously on the single render thread with zero worker contention.
- **Succeeded:**
  - `11/11` internal Metal helper compute pipelines (`metal: precompiled 11/11 helper compute pipelines`).
  - `MTLLibrary` / `MTLFunction` MSL compilation for every encountered Xenos shader (zero `newLibraryWithSource` failures logged).
  - `0` Xenos compute pipeline XPC errors occurred in this run (because `PREWARM=0` prevented background prewarming of Xenos compute shaders; contrast with Cycle 5's `PREWARM=1` run which hit 2 `newComputePipelineStateWithDescriptor` XPC failures).
- **Failed (6/6 attempted Xenos render PSOs):**
  1. `vs executable+0x7c62e8, ps executable+0x7c7400`
  2. `vs rasterizer\shaders\decorator_no_wind, ps rasterizer\shaders\decorator_no_wind`
  3. `vs rasterizer\shaders\decorator_default, ps rasterizer\shaders\decorator_default`
  4. `vs shaders\shader, ps shaders\shader_templates\_0_2_0_0_0_0_1_0_0_0`
  5. `vs shaders\shader, ps shaders\shader_templates\_0_1_0_1_2_1_1_0_0_0`
  6. `vs shaders\shader, ps shaders\shader_templates\_0_0_0_0_0_0_0_0_0_0`

This rules out multi-threaded `MTLCompilerService` contention as the cause and points to a per-pipeline descriptor or MSL codegen issue inside `newRenderPipelineStateWithDescriptor`.

### C. Frame 1 (`g_presented == 1`) Clear / Draw / Resolve / Present Sequence

`HALO3_TRACE_FRAME=1` filters tracing to `g_presented == 1` (`frame_0001.ppm`):

1. **Deferred Clear (line 12):** `flags=0xf`, `color=(0, 0, 0, 1)`, `z=1`, `stencil=1`, `rect=(0,0,1152,640)` on `rt0 0x2093a020:1152x640/f1a2201bf/r16g16b16a16_sfloat/t1/b5`.
2. **Draw 0 (lines 13–22):** `vs executable+0x7c62e8`, `ps executable+0x7c7400`, `pt 5` (`PORT_VK_PT_TRIANGLEFAN`), `start 0 count 4`, viewport `1152x640`, `blend 07060706`, `cw f`.
   - PS constants `c3`–`c5` carry BT.601 YCbCr-to-RGB conversion coefficients (`1.16412, 1.59579, 0, -0.870655`, etc.) and 4 samplers (`1280x960`, `640x480`, `640x480`, `16x16`) — i.e., the intro Bink video quad.
   - **Draw skipped** because pipeline creation for `executable+0x7c62e8` + `executable+0x7c7400` failed with `XPC_ERROR_CONNECTION_INTERRUPTED` (lines 10–11).
3. **Resolve 0 (line 23):** `rect 0,0,1152,640 -> tex 0xd0f4b88 (fmt 28280136 1152x640 base 0x20b20000)` from `src 0x2093a0a0:1152x640/f1a2001b6/a2b10g10r10_unorm/t1/b0`.
4. **Present / Dump:** Writes `frame_0001.ppm` containing the cleared `(0, 0, 0)` image.
5. **Subsequent frames (`frame_0002.ppm`..`frame_0749.ppm`):** Not traced individually (`g_presented == g_trace_frame` only matches frame 1). Once intro playback finishes (~frame 750), mainmenu rendering triggers `PORT_VK_PT_RECTLIST` (`pixel_copy`, skipped) and 5 more `XPC_ERROR_CONNECTION_INTERRUPTED` render PSO failures before crashing.

### D. `D3DPT_RECTLIST` Skips

- **Logged count:** `1` (`rasterizer\shaders\pixel_copy`, line 24).
- **Important deduplication behavior:** `tools/patch_vulkan_device_darwin.py` calls `report(0x4d524543ull, ...)` with a constant ID (`first_report()` in `vulkan_device.cpp`), so every `PORT_VK_PT_RECTLIST` draw after `pixel_copy` is silently skipped without additional log lines.

### E. Dumped `.ppm` Pixel Statistics (`build/frames_c6_trace`)

- **Files captured:** `750` (`frame_0000.ppm` .. `frame_0749.ppm`)
- **Format & dimensions:** Binary `P6`, `1152x640`, `maxval=255`, `2,211,856` bytes per file (`16`-byte header + `2,211,840` RGB bytes)
- **Min / Max RGB:** `(0, 0, 0)` / `(0, 0, 0)` across all 750 frames
- **Nonzero pixels:** `0 / 737,280` (`0.00%`) in every frame
- **`NONZERO_FRAMES=0/750`**

---

## 4. Newly Discovered Blockers & Verification Script Status

1. **Single-thread XPC crash (`XPC_ERROR_CONNECTION_INTERRUPTED`):** Confirmed on `executable+0x7c62e8` + `0x7c7400`, `decorator_no_wind`, `decorator_default`, and 3 `shaders\shader` pipelines with `PREWARM=0` and `THREADS=1`.
2. **Main-menu transition crash (`SIGILL` at `0x00007ff8141c9748`):** Occurs around ~37s after `750` frames complete and `mainmenu` shaders (`pixel_copy`, `decorator_*`, `shaders\shader`) are first exercised. Backtrace addresses (`0x7ff8141...`, `0x7ff820a...`) lie in macOS system libraries.
3. **Headless `SIGTERM` ignored:** SDL3 catches `SIGTERM` as `SDL_EVENT_QUIT`, which is not drained in `HALO3_HEADLESS=1`. [`tests/run_frame_capture_c6.sh`](../tests/run_frame_capture_c6.sh) handles this via `kill -TERM` + 2s poll + `kill -KILL` fallback and safely skips any truncated final `.ppm`.
4. **Script verification (`tests/run_frame_capture_c6.sh`):** Verified with `DURATION=5 TRACE_FRAME=1 PIPELINE_PREWARM=0 PIPELINE_THREADS=1`: captured `157` complete `1152x640` frames (`COMPLETE_FRAMES=157 (truncated=0)`, `NONZERO_FRAMES=0/157`, `XPC_ERROR: 1`, `failed: 3`, exit `0`).
