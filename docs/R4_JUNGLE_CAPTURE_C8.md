# R4 Sierra 117 (`010_jungle`) Boot & Capture — Cycle 8 (`feat/jungle-pack-capture`)

**Date:** 2026-12-18  
**Worktree / Branch:** `/Users/ibm/projects/halo3/worktrees/jungle-pack-capture` (`feat/jungle-pack-capture`)  
**Binary & Assets (Read-Only):**
- `/Users/ibm/projects/halo3/halo-3-macos/build/halo3`
- `/Users/ibm/projects/halo3/halo-3-macos/local/disc` (`010_jungle.map`: `302M`)
- `/Users/ibm/projects/halo3/halo-3-macos/build/shader-sweep-010_jungle/010_jungle.pack` (`16,078,960` B)
- `/Users/ibm/projects/halo3/halo-3-macos/build/shader-sweep-010_jungle/010_jungle.h3msl` (`9,171,141` B, `1,203` modules)
**Capture Wrapper:** [`tests/run_jungle_capture_c8.sh`](../tests/run_jungle_capture_c8.sh) (wraps [`tests/run_frame_capture_c7.sh`](../tests/run_frame_capture_c7.sh))

---

## 1. Executive Summary

`build/halo3` booted cleanly on the **AMD Radeon Pro 5300M (Metal 3.0)** with the full `010_jungle` Xenos/MSL shader pack (`2,678` translated shaders / `1,203` modules), skipped `intro_60.bik` via `HALO3_SKIP_INTRO=1`, launched `HALO3_PROBE_MAP=010_jungle`, rendered **`192` complete `1152x640` frames** (`frame_0000.ppm` .. `frame_0955.ppm`) over 40s with **zero Metal/XPC/shader errors** and a **clean `SIGTERM` exit**.

However, **visual gameplay parity was NOT yet achieved**:
- Only **`2 / 192`** dumped frames (`frame_0005.ppm` and `frame_0010.ppm`) are non-zero, showing the **Halo 3 Campaign Loading Progress Bar** fading out (`max=(254,254,254)` -> `(184,184,184)`).
- All subsequent **`189`** dumped frames (`frame_0015.ppm` .. `frame_0955.ppm`) are **completely black (`(0,0,0)`)**.
- A follow-up `TRACE_FRAME=200` + `HALO3_DUMP_RESOLVES=200:200` diagnostic (and a matching `HALO3_PROBE_INSERTION=1` Rally Point Alpha probe) showed that `010_jungle` **is** running its post-processing pipeline (`displacement_motion_blur`, bloom pyramid, `exposure_downsample`, `final_composite`, 3× `copy_surface`, `player_emblem_screen`) with **zero GPU/shader skips**, but **zero 3D world/object/sky draws were emitted by the engine** between the G-buffer clear (`trace clear (deferred)`) and `resolve 0`.

---

## 2. Capture Configuration & Command

[`tests/run_jungle_capture_c8.sh`](../tests/run_jungle_capture_c8.sh) exports Sierra 117 (`010_jungle`) defaults and `exec`s `tests/run_frame_capture_c7.sh`:

- `DURATION="${DURATION:-40}"`
- `DUMP_EVERY="${DUMP_EVERY:-5}"`
- `OUT_DIR="${OUT_DIR:-build/frames_c8_jungle}"`
- `SHADER_PACK="${SHADER_PACK:-build/shader-sweep-010_jungle/010_jungle.pack}"`
- `SHADER_PACK_MSL="${SHADER_PACK_MSL:-build/shader-sweep-010_jungle/010_jungle.h3msl}"`
- `EXTRA_ENV="${EXTRA_ENV:-HALO3_SKIP_INTRO=1 HALO3_PROBE_MAP=010_jungle}"`

**Exact run executed from `/Users/ibm/projects/halo3/halo-3-macos`:**

```bash
cd /Users/ibm/projects/halo3/halo-3-macos && \
  BIN=./build/halo3 DISC=local/disc \
  bash /Users/ibm/projects/halo3/worktrees/jungle-pack-capture/tests/run_jungle_capture_c8.sh
```

- **Exit code:** `0` (`42s` total elapsed)
- **`SIGTERM_EXIT`:** `clean` (no `SIGKILL` fallback needed)

---

## 3. Capture & `boot.log` Metrics

### 3.1 PPM Frame Summary (`build/frames_c8_jungle`)

| Metric | Value |
| --- | --- |
| `COMPLETE_FRAMES` | `192` (`truncated=0`) |
| `NONZERO_FRAMES` | `2 / 192` (`frame_0005.ppm`, `frame_0010.ppm`) |
| Resolution / Format | `1152x640`, P6 PPM (`maxval=255`, `737,280` pixels/frame) |
| Frame Range & Stride | `frame_0000.ppm` .. `frame_0955.ppm` (`DUMP_EVERY=5`) |
| `SIGTERM_EXIT` | `clean` |

#### Detailed RGB / Luminance Stats (Representative & Non-Zero Frames)

| Frame | Role | RGB Min | RGB Max | Non-Zero Pixels | Mean Luminance | Exact Unique Colors |
| --- | --- | --- | --- | ---: | ---: | ---: |
| `frame_0000.ppm` | First frame | `(0, 0, 0)` | `(0, 0, 0)` | `0 / 737,280` (`0.00%`) | `0.00` | `1` |
| `frame_0005.ppm` | First non-zero | `(0, 0, 0)` | `(254, 254, 254)` | `1,716 / 737,280` (`0.23%`) | `0.1826` | `18` |
| `frame_0010.ppm` | Second non-zero (mid) | `(0, 0, 0)` | `(184, 184, 184)` | `1,716 / 737,280` (`0.23%`) | `0.1287` | `22` |
| `frame_0015.ppm` .. `frame_0950.ppm` | All intermediate frames | `(0, 0, 0)` | `(0, 0, 0)` | `0 / 737,280` (`0.00%`) | `0.00` | `1` |
| `frame_0955.ppm` | Last frame | `(0, 0, 0)` | `(0, 0, 0)` | `0 / 737,280` (`0.00%`) | `0.00` | `1` |

### 3.2 `boot.log` Full Output (`9` lines)

```text
1: port: config: scripted or headless launch (HALO3_WINDOW set, or no display): no halo3.ini
2: port: entering main()
3: port: rasterizer: rendering at 1152x640 (native)
4: metal: precompiled 11/11 helper compute pipelines
5: metal: AMD Radeon Pro 5300M (Metal 3.0, discrete, argbuf tier 2, BDA=1, BC=1, D24S8=1)
6: metal: no geometry shaders: rectangle lists are skipped with the Xenos shader pack
7: metal: no tessellation shaders: tessellated water is skipped with the Xenos shader pack
8: metal: up on AMD Radeon Pro 5300M (Metal 3.0), Xenos shader pack (version 3, ABI 5) 2678 translated shaders / 1203 modules, back buffer 1152x640, dumping frames to build/frames_c8_jungle
9: port: audio: output sdl3, stereo at 48000 Hz
```

### 3.3 Error & Warning Counts (`boot.log`)

| Pattern | Count | Notes |
| --- | ---: | --- |
| `called inside render pass` | `0` | Clean |
| `XPC_ERROR` | `0` | Clean |
| `failed` | `0` | Clean |
| `RECTLIST` | `0` | Startup line 6 uses lowercase `rectangle lists` (capability notice, 0 draw skips) |
| `SIGILL` | `0` | Clean |
| `SIGABRT` | `0` | Clean |
| `UNIMPL` | `0` | Clean |
| `tessellation` / `tessellated` | `2` | Startup line 7 capability notice (`no tessellation shaders: tessellated water is skipped...`); no runtime draw skips logged |
| `memexport` | `0` | Clean |
| `buffer_device_address` / `BDA` | `1` | `BDA=1` capability line |
| `skipped` | `2` | Startup capability lines 6 & 7 only; `0` runtime draw skips |
| `error` / `warning` | `0` / `0` | Note: Cycle 7's `mainmenu` 4x MSAA depth-view warning did not appear (`010_jungle` used `1152x640` single-sample targets) |

---

## 4. Visual Inspection (`c8_jungle_*.png`)

Three representative frames were converted to PNG via `sips` and visually inspected:
- `c8_jungle_first_0005.png` (`frame_0005.ppm`)
- `c8_jungle_mid_0010.png` (`frame_0010.ppm`)
- `c8_jungle_last_0955.png` (`frame_0955.ppm`)

**Observations:**
1. **`frame_0005.ppm` (`c8_jungle_first_0005.png`):** Pure black background with the **Halo 3 Campaign Loading Progress Bar** centered near the bottom edge — square Bungie/Marathon-style emblem on the left, empty horizontal progress bar with crisp top/bottom borders (`max=254`), and the double-triangle up/down indicator on the right. No text, cutscene imagery, HUD, or 3D geometry is visible.
2. **`frame_0010.ppm` (`c8_jungle_mid_0010.png`):** The exact same `1,716`-pixel loading progress bar fading out (`max=184`), still at empty/0% fill.
3. **`frame_0955.ppm` (`c8_jungle_last_0955.png`):** Completely black `(0, 0, 0)` across all `737,280` pixels. No opening cutscene, jungle foliage, skybox, Master Chief, or HUD rendered within the 40s (`955`-frame) capture window.

---

## 5. Diagnostic Trace & Newly Surfaced Campaign Blockers

To distinguish between a Metal/shader skip, a slow map load, and a campaign boot/render state issue, two non-destructive diagnostic probes were run into `/tmp` (not modifying `build/frames_c8_jungle`):

1. **`TRACE_FRAME=200 HALO3_DUMP_RESOLVES=200:200` (Mission Start, `HALO3_PROBE_INSERTION=0`):**
   - `341` log lines (`0` errors, `0` skipped draws).
   - Map atmosphere constants (`vs c234 77.4498 96.6402 94.8152 65536`) and single-sample `1152x640` campaign G-buffer targets (`rt0 r16g16b16a16_unorm`, `rt1 a2b10g10r10_unorm`, `ds d32_sfloat_s8_uint`) confirm `010_jungle` loaded past the loading screen and entered the in-game post-processing pipeline (`displacement_motion_blur`, `downsample_4x4_block_bloom`, `downsample_4x4_block_bloom_ldr`, `downsample_4x4_gaussian`, `exposure_downsample`, `blur_11_horizontal`, `kernel_5`, `bloom_add_alpha1`, `add`, `final_composite`, 3× `copy_surface` sampling `1x1` textures, and `player_emblem_screen`).
   - **Root cause of black output:** Between `trace clear (deferred)` (`rt0` sky-blue `(0.106, 0.235, 0.553)`, `rt1` normal-neutral `(0.502, 0.502, 1.0)`) and `trace resolve 0..1`, **zero 3D world/object/sky draws were emitted by the engine**. Resolve dumps confirm `r00.ppm` (`rt0`) is all zero, `r01.ppm` (`rt1`) contains only the `(128,128,255)` clear color, `r05..r17` HDR bloom buffers contain near-zero (`<= 2.86e-4`, `r09.pfm` log-luminance `-12.0547`), and `r18.ppm` / `frame_0200.ppm` output `(0,0,0)` with `alpha = 255`.
2. **`HALO3_PROBE_INSERTION=1` (Rally Point Alpha, `TRACE_FRAME=200`, `15s`):**
   - Produced the **exact same `341`-line frame-200 trace** (`vs c234 77.4498 96.6402 94.8152`, `0` 3D world draws) and `0/12` non-zero frames.
   - Note in `halo-3-reloaded/tu/blamlibxbox/main_game.cpp` (`lines 310, 336–348`): on direct launch (`HALO3_PROBE_MAP=010_jungle`), the level list is not yet enumerated so `levels_try_and_get_insertion()` cannot pre-select Rally Point Alpha's zone set (`initial_zone_set_index` stays default/zone set `0` until the insertion script runs).

### Surfaced Blockers for Next Cycle
1. **Zero 3D scene draws on `HALO3_PROBE_MAP=010_jungle` (P0):** Investigate on the engine/TU/render-thread side why `010_jungle` executes the post-processing pass (`final_composite` + `copy_surface` + `player_emblem_screen`) while submitting `0` world/BSP/object draws (e.g., whether `HALO3_PROBE_MAP=010_jungle` leaves the director/cinematic blackout active, fails to activate zone set / BSP visibility on direct cold boot without `mainmenu` level enumeration, or requires `HALO3_INPUT_SCRIPT` / an active player / simulation tick).
2. **Water tessellation (`1036`, P1):** `metal: no tessellation shaders: tessellated water is skipped` remains expected until `feat/metal-water-tess` lands native Metal 3 triangle tessellation (`drawPatches:0`).
3. **Concurrent `console.lock` contention (minor test note):** Running multiple headless `halo3` instances concurrently against `local/disc` triggers `another instance runs on this data directory (it holds console.lock)`; ensure capture runs serialize access to `local/disc` or use isolated `HALO3_DATA` directories.

---

## 6. Quota Transparency Note

- This environment exposes no live API for checking remaining model/API quota %. No quota, capacity, or rate-limit errors were encountered during this task.
