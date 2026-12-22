# R4 High-Resolution (`2304x1280`) & PSO Cache Benchmark Plan — Cycle 10

**Worktree / Branch:** `worktrees/c10-highres-verify` (`feat/c10-highres-verify`)  
**Benchmark Harness:** [`tests/run_highres_verify_c10.sh`](../tests/run_highres_verify_c10.sh)  
**Target Hardware Baseline:** Intel Core i9-9980HK (`x86_64`, 16 threads), 32 GiB RAM, AMD Radeon Pro 5300M (4 GB VRAM, Metal 3.0, `MTLArgumentBuffersTier2`), macOS `26.7.3`

---

## 1. Purpose & Verification Objectives

Cycle 9 achieved full-color playable 3D Sierra 117 (`010_jungle.map`) gameplay at the native Xbox 360 back-buffer resolution (`1152x640`, `HALO3_RES_SCALE=1`), 60-second windowed Cocoa `CAMetalLayer` + 48 kHz SDL3 audio, and `MTLBinaryArchive` persistence (`metal_pso.metallib`).

For Cycle 10, [`tests/run_highres_verify_c10.sh`](../tests/run_highres_verify_c10.sh) establishes a repeatable verification and latency-benchmarking harness to:

1. **Verify `res_scale=2` (`2304x1280`) rendering parity** on `010_jungle.map` (and `mainmenu` / custom `RESOLUTION=WxH`) by inspecting dumped P6 `.ppm` headers (`W x H`), payload completeness, and non-zero pixel/luminance statistics.
2. **Measure startup + shader compile latency (`FIRST_NONZERO_LATENCY_S`)** as wall-clock seconds from `halo3` launch until the first complete non-zero `frame_*.ppm` (strictly past `frame_0000.ppm`) is written to disk.
3. **Benchmark cold vs. warm `MTLBinaryArchive` (`metal_pso.metallib`) latency** via `--benchmark-cache` (`HALO3_PIPELINE_CACHE=0` vs. warm `HALO3_PIPELINE_CACHE=1`).
4. **Track Cycle 10 stability & log regressions** (`failed`, `XPC_ERROR`, `occlusion`, `binary archive`, `SIGILL`, `SIGSEGV`, `SIGTERM_EXIT`, plus `called inside render pass`, `SIGABRT`, `UNIMPL`, `serializeToURL error`).

---

## 2. Resolution & Pixel Footprint Comparison

In `port/sdk/d3d/vulkan_device.cpp` and `port/sdk/runtime/port_config.c`, `HALO3_RES_SCALE` (`1..3`) scales primary EDRAM render targets, depth buffers, and the back buffer by `N x N` while keeping reduced-resolution post-processing targets at guest resolution with box-filter downscaling (`resolve_downscale`). Setting a custom `HALO3_RESOLUTION=WxH` renders at `1x` (`HALO3_RES_SCALE=1`) at that explicit dimensions pair.

| Mode | `RES_SCALE` / `RESOLUTION` | Rendered Resolution (`WxH`) | Pixels / Frame | Pixel Multiplier vs `1152x640` | Raw RGB24 Payload (`W * H * 3`) | Aspect | Notes |
| --- | --- | --- | ---: | ---: | ---: | --- | --- |
| Native 1x (Cycle 9 Baseline) | `RES_SCALE=1` | `1152x640` | `737,280` | `1.00x` | `2,211,840` B (`2.11 MiB`) | `9:5` | Default Xbox 360 Halo 3 EDRAM back buffer |
| **High-Res 2x (Cycle 10 Target)** | **`RES_SCALE=2`** | **`2304x1280`** | **`2,949,120`** | **`4.00x`** | **`8,847,360` B (`8.44 MiB`)** | `9:5` | **Default in `run_highres_verify_c10.sh`; 4× fragment/EDRAM load** |
| Custom 1080p | `RESOLUTION=1920x1080` | `1920x1080` | `2,073,600` | `2.81x` | `6,220,800` B (`5.93 MiB`) | `16:9` | `port_config.c` enforces `HALO3_RES_SCALE=1` |
| High-Res 3x (Stretch) | `RES_SCALE=3` | `3456x1920` | `6,635,520` | `9.00x` | `19,906,560` B (`18.98 MiB`) | `9:5` | 9× pixel load; monitor 4 GB Radeon Pro 5300M VRAM |

---

## 3. Verification Harness Usage (`tests/run_highres_verify_c10.sh`)

### 3.1 Supported Options & Environment Variables

- **Modes:**
  - Default (no flag): runs a single capture pass and prints PPM + `boot.log` analysis.
  - `--benchmark-cache`: runs a cold pass (`HALO3_PIPELINE_CACHE=0` into `$OUT_DIR/cold`), ensures `metal_pso.metallib` exists (running a priming pass into `$OUT_DIR/warm_seed` if needed), runs a warm pass (`HALO3_PIPELINE_CACHE=1` into `$OUT_DIR/warm`), and prints a cold-vs-warm speedup summary.
  - `--analyze-only`: skips launching `halo3` and analyzes an existing `OUT_DIR`.
- **Key Environment Variables:**
  - `MAP`: `010_jungle` (default, automatically sets `HALO3_PROBE_MAP=010_jungle`, `HALO3_PROBE_INSERTION=1`, `HALO3_INPUT_SCRIPT=15000:space:100,18000:space:100`, `HALO3_SKIP_INTRO=1`), `mainmenu`, or another map with matching `build/shader-sweep-<MAP>/<MAP>.{pack,h3msl}`.
  - `DURATION` (default `45`), `DUMP_EVERY` (default `10`).
  - `RES_SCALE` (default `2` → `2304x1280`), `RESOLUTION` (optional `WxH`, e.g. `1920x1080`).
  - `HEADLESS` (`1` default offscreen, `0` windowed Cocoa `CAMetalLayer`).
  - `PIPELINE_CACHE` (`1` default, `0` disables `MTLBinaryArchive`), `METAL_ARCHIVE` (optional `HALO3_METAL_ARCHIVE` override).
  - `OUT_DIR` (default `build/frames_c10_highres`), `BIN` (`./build/halo3`), `DISC` (`local/disc`).

### 3.2 Recommended Coordinator Commands (Post-Merge on `main`)

```bash
# 1. Single 2304x1280 (RES_SCALE=2) Sierra 117 headless verification
bash tests/run_highres_verify_c10.sh

# 2. Cold vs Warm MTLBinaryArchive (metal_pso.metallib) benchmark at 2304x1280
bash tests/run_highres_verify_c10.sh --benchmark-cache

# 3. Windowed Cocoa CAMetalLayer 2304x1280 spot-check (for visual/audio verification)
HEADLESS=0 DURATION=45 OUT_DIR=build/frames_c10_highres_win bash tests/run_highres_verify_c10.sh

# 4. Custom 1920x1080 comparison run
RESOLUTION=1920x1080 OUT_DIR=build/frames_c10_1080p bash tests/run_highres_verify_c10.sh

# 5. Offline re-analysis of any capture directory
OUT_DIR=build/frames_c10_highres bash tests/run_highres_verify_c10.sh --analyze-only
```

---

## 4. Cold vs. Warm PSO Cache Methodology

In `port/sdk/d3d/metal_backend.mm`:
- **Cold Pass (`HALO3_PIPELINE_CACHE=0`):** `is_pipeline_cache_enabled()` returns `false`, skipping both reading and writing `metal_pso.metallib`. All Metal render/compute pipelines compile from MSL 3.0 source at runtime.
- **Warm Pass (`HALO3_PIPELINE_CACHE=1`):** loads `$HOME/Library/Application Support/halo3/metal_pso.metallib` (or `$HALO3_METAL_ARCHIVE`) at backend init (`metal: loaded binary archive (<bytes>) from <path>`) and reuses cached binary PSOs across frames.
- **Latency Metric (`FIRST_NONZERO_LATENCY_S`):** `run_highres_verify_c10.sh` polls `OUT_DIR/frame_*.ppm` every `0.2s` from process spawn, parses P6 headers and verifies payload byte completeness (`len == W * H * 3`), skips `frame_0000.ppm`, and records the exact wall-clock elapsed time when the first non-zero complete frame hits disk.

---

## 5. Coordinator Post-Merge Measurements & Screenshots

> **Status:** **PASSED — Verified `2304x1280` (`RES_SCALE=2`) Sierra 117 (`010_jungle`) rendering on `main` (`d4a9f0f`).**

### 5.1 Resolution Verification Matrix (`010_jungle`, `DURATION=40`, `DUMP_EVERY=10`)

| Run | `MAP` | Mode | Expected Res | Rendered Res (`RENDERED_RES`) | `COMPLETE_FRAMES` | `NONZERO_FRAMES` | `FIRST_NONZERO_FRAME` | `FIRST_NONZERO_LATENCY_S` | `SIGTERM_EXIT` |
| --- | --- | --- | --- | --- | ---: | ---: | --- | ---: | --- |
| Baseline `1x` (Cycle 9 ref) | `010_jungle` | `RES_SCALE=1`, `HEADLESS=1` | `1152x640` | `1152x640` | `21` | `20/21` | `frame_0010.ppm` | — | `clean` |
| Cycle 10 `2x` Cold | `010_jungle` | `RES_SCALE=2`, `PIPELINE_CACHE=0` | `2304x1280` | `2304x1280` | `65` | `64/65` | `frame_0010.ppm` | `7.511s` | `clean` |
| Cycle 10 `2x` Warm | `010_jungle` | `RES_SCALE=2`, `PIPELINE_CACHE=1` | `2304x1280` | `2304x1280` | `63` | `62/63` | `frame_0010.ppm` | `10.376s` | `clean` |

### 5.2 Cold vs. Warm `metal_pso.metallib` Benchmark (`--benchmark-cache`, `RES_SCALE=2`)

| Pass | `HALO3_PIPELINE_CACHE` | Archive Size (`bytes`) | `FIRST_NONZERO_FRAME` | `FIRST_NONZERO_LATENCY_S` | `NONZERO_FRAMES` | `SIGTERM_EXIT` | Notes |
| --- | :---: | ---: | --- | ---: | ---: | --- | --- |
| Cold | `0` | `0` (disabled) | `frame_0010.ppm` | `7.511s` | `64/65` | `clean` | `failed: 0`, `occlusion: 0`, fastest cold startup |
| Warm | `1` | `4,171,808` (pre-existing) -> `820,624` | `frame_0010.ppm` | `10.376s` | `62/63` | `clean` | Pre-existing Cycle 9 archive still held 3 invalid-stage PSOs |
| **Delta / Speedup** | — | — | — | **`-2.865s` (`0.72x`)** | — | — | Loading a large `.metallib` added ~2.8s overhead vs `PIPELINE_CACHE=0` |

### 5.3 `boot.log` Diagnostic Counts (`2304x1280` Runs)

| Pattern | Cold Run | Warm Run | Target |
| --- | ---: | ---: | --- |
| `failed` | `0` | `3` (stale Cycle 9 archive `serializeToURL`) | `0` |
| `XPC_ERROR` | `0` | `0` | `0` |
| `occlusion` | **`0`** | **`0`** | `0` |
| `binary archive` | `0` | `4` (`loaded binary archive 4171808 bytes`) | `0` cold / `>=1` warm |
| `SIGILL` | `0` | `0` | `0` |
| `SIGSEGV` | `0` | `0` | `0` |
| `called inside render pass` | `0` | `0` | `0` |

### 5.4 Visual Screenshots *(Post-Merge)*

- Converted `build/frames_c10_jungle_2x/warm/frame_0170.ppm` and `frame_0580.ppm` (`2304x1280`) to PNG and inspected via `read_file`:
- **Sharpness improvement vs Cycle 9 `1152x640`:** HUD text (`32`, `352 |`, `25m`), reticle, shield bar, Assault Rifle silhouette/normal edges, moss/foliage, and sunlit rock surfaces are dramatically crisper with zero coarse staircase pixelation.

---

## 6. Cleanroom & Quota Transparency Note

- Cleanroom compliance: `halo-3-recomp` and `halo-3-reloaded` were not modified; `local/`, `build/`, and binary game assets are excluded from git.
- Quota note: No live quota % API is exposed in this environment; no quota, capacity, or rate-limit errors occurred while creating this harness and benchmark plan.
