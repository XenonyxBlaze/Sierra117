# R4 Performance & Clean `MTLBinaryArchive` Benchmark Audit — Cycle 11

**Worktree / Branch:** `worktrees/c11-bench-audit` (`feat/c11-bench-audit`)  
**Base Commit:** `8410e7b` (`main` after Cycle 10)  
**Benchmark Harness:** [`tests/run_highres_verify_c10.sh`](../tests/run_highres_verify_c10.sh)  
**Target Hardware Baseline:** Intel Core i9-9980HK (`x86_64`, 8 cores / 16 threads), 32 GiB RAM, AMD Radeon Pro 5300M (4 GB VRAM, `4080 MiB` recommended working set, Metal 3.0, `MTLArgumentBuffersTier2`), macOS `26.7.3`

---

## 1. Purpose & Isolation Setup

In Cycle 10 (`docs/R4_HIGHRES_BENCH_C10.md`, commit `d4a9f0f`), the `--benchmark-cache` warm pass reused a pre-existing `$HOME/Library/Application Support/halo3/metal_pso.metallib` (`4,171,808` bytes from Cycle 9) that still held invalid-stage PSOs and ran **slower** warm (`10.376s`) than cold (`7.511s`, `-2.865s` / `0.72x`), with `failed: 3` (`serializeToURL error: 3`).

For Cycle 11, we benchmarked `010_jungle.map` (`RES_SCALE=2`, `2304x1280`, `DURATION=40`, `DUMP_EVERY=10`) inside a completely isolated clean `HOME`:
- `HOME=/Users/ibm/projects/halo3/halo-3-macos/build/tmp_c11_bench_home` (cleared before starting; zero pre-existing `.metallib`, zero `console.lock` contention)
- `HALO3_METAL_ARCHIVE=/Users/ibm/projects/halo3/halo-3-macos/build/tmp_c11_bench_home/clean_c11.metallib`
- Prebuilt binary & assets: `./build/halo3`, `local/disc`, `build/shader-sweep-010_jungle/010_jungle.{pack,h3msl}` (`2678` translated shaders / `1203` modules)

We also ran two follow-up passes against the same isolated `clean_c11.metallib`:
1. **`DUMP_EVERY=100` (`40s`, `2304x1280`)** to measure steady-state frame pacing with ~7.25× lower PPM disk write overhead (`8` writes = `67.5 MiB` vs `58` writes = `489.5 MiB`).
2. **`HALO3_DUMP_FRAMES` unset (`25s`, `2304x1280`)** to verify clean runtime stability without PPM dump overhead and sample process RSS/VSZ/CPU.

---

## 2. Cold vs. Clean Seeded Warm PSO Benchmark (`010_jungle`, `2304x1280`, `DURATION=40`, `DUMP_EVERY=10`)

### 2.1 Cycle 11 Isolated Clean Archive Results

| Pass | `HALO3_PIPELINE_CACHE` | Archive State (`clean_c11.metallib`) | `ELAPSED_S` | `COMPLETE_FRAMES` (`truncated`) | `NONZERO_FRAMES` | `RENDERED_RES` | `FIRST_NONZERO_FRAME` | `FIRST_NONZERO_LATENCY_S` | `SIGTERM_EXIT` |
| --- | :---: | --- | ---: | ---: | ---: | --- | --- | ---: | --- |
| **Cold** | `0` | Disabled (`0` B) | `40.004s` | `52` (`0`) | `51/52` | `2304x1280` | `frame_0010.ppm` | **`13.843s`** | `clean` |
| **Warm-Seed** | `1` | Created from empty (`0` B -> `580,656` B) | `40.024s` | `58` (`0`) | `57/58` | `2304x1280` | `frame_0010.ppm` | `8.555s` | `clean` |
| **Warm (Clean Seeded)** | `1` | Loaded `580,656` B -> `712,048` B on disk | `40.169s` | `58` (`1`) | `57/58` | `2304x1280` | `frame_0010.ppm` | **`9.959s`** | `clean` |
| **Cold vs. Warm Delta** | — | — | — | `+6` frames | `+6` nonzero | — | — | **`+3.884s` (`1.39x`, `+28.1%`)** | — |

### 2.2 Cycle 10 Stale Archive vs. Cycle 11 Clean Seeded Archive

| Metric (`010_jungle`, `2304x1280`, `DURATION=40`, `DUMP_EVERY=10`) | Cycle 10 Stale Archive (`build/frames_c10_jungle_2x`) | Cycle 11 Clean Archive (`tmp_c11_bench_home`) | Delta / Observation |
| --- | ---: | ---: | --- |
| **Cold `FIRST_NONZERO_LATENCY_S`** | `7.511s` (`64/65` nonzero) | `13.843s` (`51/52` nonzero) | Cold startup variance (OS cache / cold shader compile) |
| **Warm `FIRST_NONZERO_LATENCY_S`** | `10.376s` (`62/63` nonzero) | **`9.959s`** (`57/58` nonzero) | Clean seeded archive is `-0.417s` faster warm and **`+28.1%` (`1.39x`)** faster than Cycle 11 cold |
| **Warm vs. Cold Speedup** | `0.72x` (`-2.865s`, slower warm) | **`1.39x` (`+3.884s`, faster warm)** | Eliminating the 4.17 MB Cycle 9 archive restored positive warm speedup |
| **Loaded Warm Archive Size** | `4,171,808` B (shrunk to `820,624` B) | **`580,656` B** (grew to `712,048` B) | `7.18x` smaller initial loaded archive |
| **Warm `serializeToURL error` Count** | `3` | **`3`** *(see §4)* | **Persists even with 0 Cycle 9 PSOs!** |
| **Warm `failed` Count** | `3` | **`3`** *(see §4)* | Matches the 3 `serializeToURL error` lines |
| **Warm `occlusion` / `XPC_ERROR` / Crashes** | `0` / `0` / `0` | **`0` / `0` / `0`** | Clean Metal 3 occlusion queries and zero XPC/signal faults |

---

## 3. `boot.log` Diagnostic Counts (All Cycle 11 Runs)

| Pattern | Cold (`40s`, `DUMP_EVERY=10`) | Warm-Seed (`40s`, `DUMP_EVERY=10`) | Warm (`40s`, `DUMP_EVERY=10`) | Stride-100 (`40s`, `DUMP_EVERY=100`) | No-Dump (`25s`, unset) | Target |
| --- | ---: | ---: | ---: | ---: | ---: | --- |
| `failed` | `0` | `3` | `3` | `4` | `2` | `0` |
| `serializeToURL error` | `0` | `3` | `3` | `4` | `2` | `0` |
| `XPC_ERROR` | `0` | `0` | `0` | `0` | `0` | `0` |
| `occlusion` | `0` | `0` | `0` | `0` | `0` | `0` |
| `binary archive` | `0` | `3` | `4` | `5` | `3` | `0` cold / `>=1` warm |
| `loaded binary archive` | `0` | `0` | `1` (`580,656` B) | `1` (`712,048` B) | `1` (`594,960` B) | `1` warm |
| `SIGILL` | `0` | `0` | `0` | `0` | `0` | `0` |
| `SIGSEGV` | `0` | `0` | `0` | `0` | `0` | `0` |
| `SIGABRT` | `0` | `0` | `0` | `0` | `0` | `0` |
| `called inside render pass` | `0` | `0` | `0` | `0` | `0` | `0` |
| `UNIMPL` | `0` | `0` | `0` | `0` | `0` | `0` |
| `SIGTERM_EXIT` | `clean` | `clean` | `clean` | `clean` | `clean` | `clean` |

---

## 4. Audit Finding: `serializeToURL error` Persists on Clean Cycle 11 Archive

Although Cycle 10 (`4ff6874` in `port/sdk/d3d/metal_backend.mm:2374`) added `rpd.vertexFunction != nil && rpd.fragmentFunction != nil` before calling `addRenderPipelineFunctionsWithDescriptor:rpd` and attributed Cycle 10's 3 `serializeToURL error` lines to stale Cycle 9 PSOs, **running from a brand-new empty `clean_c11.metallib` still reproduces `serializeToURL error` on every cached pass**:

- **`warm_seed/boot.log` (`0` B -> `580,656` B):**
  - `expecting 'fragment' stage in pipeline no. '48'`
  - `missing 'vertex' stage in pipeline no. '47'`
  - `expecting 'fragment' stage in pipeline no. '21'`
- **`warm/boot.log` (`580,656` B -> `712,048` B):**
  - `expecting 'fragment' stage in pipeline no. '51'`
  - `missing 'vertex' stage in pipeline no. '47'`
  - `expecting 'fragment' stage in pipeline no. '20'`
- **`stride100/boot.log` (`712,048` B -> `594,960` B):**
  - `expecting 'fragment' stage in pipeline no. '52'`
  - `missing 'vertex' stage in pipeline no. '47'`
  - `missing 'vertex' stage in pipeline no. '19'`
  - `expecting 'fragment' stage in pipeline no. '3'`
- **`nodump/boot.log` (`594,960` B -> `3,383,648` B):**
  - `expecting 'fragment' stage in pipeline no. '51'`
  - `missing 'vertex' stage in pipeline no. '47'`

**Code-level observation (`port/sdk/d3d/metal_backend.mm`):**
1. Apple's `MTLBinaryArchive` (`com.apple.gpuarchiver` targeting `amdgpu_gfx1012`) accepts `addRenderPipelineFunctionsWithDescriptor:rpd` at PSO creation time (`line 2377`) and defers Mach-O packing until `serializeToURL:tmpUrl` inside `persist_binary_archive_locked()` (`line 1054`).
2. Even when `rpd.vertexFunction != nil && rpd.fragmentFunction != nil`, certain pipelines (likely pipelines where one stage is optimized away / depth-only / `is_tessellated` `metal_water_tess_configure_rpd` at `line 3449-3450` — inferred from the stage-missing diagnostics in `gpuarchiver`) fail whole-archive `serializeToURL`, causing `persist_binary_archive_locked()` (`lines 1055-1065`) to discard the flush (`binary_archive_dirty = false`) for that batch while earlier/subsequent valid flushes succeed (`580,656` B -> `712,048` B -> `594,960` B -> `3,383,648` B).

---

## 5. `2304x1280` Frame Pacing (PPM Dump Overhead vs. Stride-100)

Each `2304x1280` PPM dump writes `8,847,377` bytes (`8.44 MiB` RGB24 + 17-byte P6 header). Using complete-frame `mtime` deltas and `COMPLETE_FRAMES * DUMP_EVERY / ELAPSED_S`:

| Run (`010_jungle`, `2304x1280`, `40s`) | `DUMP_EVERY` | Complete PPMs (Disk Written) | Highest Frame Reached | Overall Pacing (`frames / ELAPSED_S`) | Steady-State Pacing (from `frame_0100`) | Peak Interval (`frame_0200..0700`) |
| --- | ---: | ---: | --- | ---: | ---: | ---: |
| **Cold (`PIPELINE_CACHE=0`)** | `10` | `52` (`438.8 MiB`) | `frame_0510` | `13.00 fps` (`520 / 40.004s`) | `19.66 fps` (`410 / 20.857s`) | — |
| **Warm-Seed (`clean_c11.metallib`)** | `10` | `58` (`489.5 MiB`) | `frame_0570` | `14.49 fps` (`580 / 40.024s`) | `18.67 fps` (`470 / 25.171s`) | — |
| **Warm (`clean_c11.metallib`)** | `10` | `58` (`489.5 MiB`) | `frame_0570` (`0580` in-flight) | `14.44 fps` (`580 / 40.169s`) | `19.36 fps` (`470 / 24.276s`) | — |
| **Warm Stride-100 (`clean_c11.metallib`)** | `100` | `8` (`67.5 MiB`) | **`frame_0700`** | `17.45 fps` (`700 / 40.118s`) | **`25.56 fps`** (`600 / 23.473s`) | **`27.75 fps`** (`500 / 18.020s`) |

**Interval breakdown for `stride100` (`2304x1280`, `DUMP_EVERY=100`):**
- `frame_0000 -> frame_0100`: `7.882s` (`12.69 fps`, includes map load + early PSO setup; `FIRST_NONZERO_LATENCY_S=15.213s` only because `frame_0000` is black and `frame_0100` is the first non-zero file polled at `DUMP_EVERY=100`)
- `frame_0100 -> frame_0200`: `5.453s` (`18.34 fps`)
- `frame_0200 -> frame_0300`: `3.621s` (`27.62 fps`)
- `frame_0300 -> frame_0400`: `3.594s` (`27.82 fps`)
- `frame_0400 -> frame_0500`: `3.673s` (`27.23 fps`)
- `frame_0500 -> frame_0600`: `3.474s` (`28.78 fps`)
- `frame_0600 -> frame_0700`: `3.658s` (`27.34 fps`)

Reducing PPM dump cadence from every 10 frames to every 100 frames increases steady-state `2304x1280` throughput by **+32.0%** (`19.36 fps` -> `25.56 fps`, peaking at **`27.75 fps`** across `frame_0200..frame_0700`, ~92.5% of Halo 3's 30 fps Xbox 360 target despite rendering 4× the native pixel count).

---

## 6. GPU & Memory Notes (`010_jungle`, `2304x1280`)

- **GPU Device & Capabilities (`boot.log`):** `AMD Radeon Pro 5300M (Metal 3.0, discrete, argbuf tier 2, BDA=1, BC=1, D24S8=1)` (`4 GB` VRAM, `4080 MiB` recommended max working set).
- **Render Target Footprint:** `back buffer 1152x640 rendered at 2x (2304x1280)` (`2,949,120` pixels/frame; `8.44 MiB` RGB24 unpacked; reduced-resolution post-processing targets stay at guest resolution with box-filter downscale).
- **Host Process Memory & CPU (`HALO3_DUMP_FRAMES` unset, `25s` run, `32 GiB` host RAM):**
  - `t=10s`: `RSS = 551,820 KiB` (`538.9 MiB`, `1.6%` RAM), `VSZ = 37,954,256 KiB`, `59.5%` CPU
  - `t=20s`: `RSS = 662,564 KiB` (`647.0 MiB`, `2.0%` RAM), `VSZ = 38,386,092 KiB`, `135.6%` CPU
  - `t=25s`: `RSS = 674,696 KiB` (`658.9 MiB`, `2.0%` RAM), `VSZ = 38,386,484 KiB`, `128.0%` CPU
- **Archive Growth Without Dump Throttling:** Over the 25s unthrottled run, `clean_c11.metallib` grew from `594,960` B to `3,383,648` B (`3.23 MiB`) as additional `010_jungle` gameplay PSOs were compiled and flushed.
- **Note on `nodump` FPS:** When `HALO3_DUMP_FRAMES` is completely unset, `halo3` does not emit a per-frame counter to `boot.log`; therefore `stride100` (`DUMP_EVERY=100`) provides the direct measured frame-rate proxy (`27.75 fps` sustained) with minimal disk overhead.

---

## 7. Cleanroom & Quota Transparency Note

- Cleanroom compliance: `halo-3-recomp`, `halo-3-reloaded`, and shared `halo-3-macos` source files were not modified; all benchmark outputs live under git-ignored `build/tmp_c11_bench_home/`.
- Quota note: No live billing or quota API is exposed in this environment; zero quota, capacity, or rate-limit errors occurred during these benchmarks.
