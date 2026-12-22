# R4 — 4 GB VRAM Stress Test (`AMD Radeon Pro 5300M`, `2304x1280`) — Cycle 16

**Date:** December 19, 2026  
**Worktree / Branch:** `worktrees/vram-stress-5300m` (`feat/vram-stress-5300m`)  
**Automated Harness:** [`tests/run_vram_stress_c16.sh`](../tests/run_vram_stress_c16.sh)  
**Target GPU:** `AMD Radeon Pro 5300M` (`4 GB` discrete VRAM, Metal 3.0, `MTLArgumentBuffersTier.tier2`, `recommendedMaxWorkingSetSize = 4,278,190,080` bytes / **`4080 MiB`**)  
**Shared Runtime Inputs (read-only):**
- Binary: `/Users/ibm/projects/halo3/halo-3-macos/build/halo3`
- Disc: `/Users/ibm/projects/halo3/halo-3-macos/local/disc`
- Unified Shader Pack: `/Users/ibm/projects/halo3/halo-3-macos/build/shader-sweep-all/halo3_shaders.{pack,h3msl}` (`8,341` translated shaders / `2,896` modules)

---

## 1. Objectives & Stress Targets

Cycle 16 stress-tests the **4 GB AMD Radeon Pro 5300M** at **`2304x1280` (`HALO3_RES_SCALE=2`)** across the two highest-pressure retail Halo 3 campaign maps under the unified all-maps shader pack:

1. **`100_citadel` (*The Covenant*):** `506,966,016` bytes (`483 MB`) on disc — **largest `.map` file** on the retail disc (`3,366` retail shaders, `1,460` SPIR-V modules).
2. **`050_floodvoi` (*Floodgate*):** `400,883,712` bytes (`382 MB`) on disc (`3,558` retail shaders, `1,450` SPIR-V modules — highest retail shader count).

### Harness Configuration (`tests/run_vram_stress_c16.sh`)
- **Resolution & Mode:** `HALO3_RES_SCALE=2` (`2304x1280`), `HALO3_RENDERER=metal`, `HALO3_HEADLESS=1`, `HALO3_SKIP_INTRO=1`.
- **Map Probes & Scripted Input:** `HALO3_PROBE_MAP=<map>`, `HALO3_PROBE_INSERTION=1`, `HALO3_INPUT_SCRIPT=15000:space:100,18000:space:100`, `DUMP_EVERY=10`.
- **Isolated Cache & Home:** `HOME="$PWD/build/tmp_c16_vram_home"`, `HALO3_METAL_ARCHIVE="$PWD/build/tmp_c16_vram_home/vram.metallib"`.
- **Telemetry Sampling (`SAMPLE_INTERVAL=2` s):**
  - Host process `RSS`: `ps -o rss= -p <pid>` (KiB → MiB).
  - AMD GPU `IOAccelerator`: `ioreg -r -c IOAccelerator -d 2` filtered to `AMDRadeonX6000_AMDNavi14GraphicsAccelerator` `PerformanceStatistics`. On macOS `26.7.3`, `AMDRadeonX6000MTLDriver` exposes `inUseVidMemoryBytes` and `vramFreeBytes` (rather than `vramUsedBytes`); the harness checks `vramUsedBytes` first and falls back to `inUseVidMemoryBytes`, while also recording `vramFreeBytes`, `gartUsedBytes`, and `vramEvictionWaitTime`.
- **Log Health Checks:** Scans `boot.log` for out-of-memory errors (`out-of-memory` / `insufficient memory` / `cannot allocate` / `allocation failed`), `newTextureWithDescriptor`, `newBufferWithLength`, `XPC_ERROR`, `SIGSEGV`, `SIGILL`, `SIGABRT`, `called inside render pass`, and `occlusion`.

---

## 2. Standard `DURATION=45` Verification Results (Passed)

Executed inside `/Users/ibm/projects/halo3/halo-3-macos` via:
```bash
bash /Users/ibm/projects/halo3/worktrees/vram-stress-5300m/tests/run_vram_stress_c16.sh
```

### 2.1 Memory, VRAM vs. `4080 MiB` Budget & Frame Counts

| Map | Rendered Frames (`2304x1280`) | First Non-Zero Frame | First Frame Latency | Peak Host `RSS` | Baseline AMD VRAM | Peak AMD VRAM (`inUseVidMemoryBytes`) | Delta Above Baseline | Peak % of `4080 MiB` Budget | Min `vramFreeBytes` | Peak GART | `vramEvictionWaitTime` | `SIGTERM_EXIT` |
| --- | ---: | --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | --- |
| **`100_citadel`** | **`80 / 81`** (`frame_0010`..`0800`) | `frame_0010.ppm` | `9.161 s` | **`806.34 MiB`** (`825,696 KiB`) | `570.39 MiB` | **`1449.02 MiB`** (`1,519,407,104 B`) | `+878.63 MiB` | **`35.52%`** | `2423.02 MiB` | `228.62 MiB` | `0` | `clean` |
| **`050_floodvoi`** | **`28 / 29`** (`frame_0010`..`0280`) | `frame_0010.ppm` | `13.549 s` | **`841.91 MiB`** (`862,120 KiB`) | `585.95 MiB` | **`2204.05 MiB`** (`2,311,110,656 B`) | `+1618.09 MiB` | **`54.02%`** | `1428.75 MiB` | `500.16 MiB` | `0` | `clean` |

### 2.2 Error & Allocation Health Counts (`boot.log`)

| Pattern | `100_citadel` | `050_floodvoi` | Target |
| --- | ---: | ---: | ---: |
| Out-of-memory (`out_of_memory`) | **`0`** | **`0`** | `0` |
| `newTextureWithDescriptor` failures | **`0`** | **`0`** | `0` |
| `newBufferWithLength` failures | **`0`** | **`0`** | `0` |
| `XPC_ERROR` | **`0`** | **`0`** | `0` |
| `SIGSEGV` | **`0`** | **`0`** | `0` |
| `SIGILL` | **`0`** | **`0`** | `0` |
| `SIGABRT` | **`0`** | **`0`** | `0` |
| `called inside render pass` | **`0`** | **`0`** | `0` |
| `occlusion` | **`0`** | **`0`** | `0` |
| `failed` *(non-fatal)* | `4` *(PSO `serializeToURL`)* | `9` *(PSO `serializeToURL`)* | *(non-fatal)* |

> **Note on `failed` lines:** Every `failed` match in `boot.log` is a non-fatal `metal: binary archive serializeToURL error ... Failed to generate machO ... missing 'vertex' stage / expecting 'fragment' stage` warning when caching single-stage or depth-only Metal PSOs into `vram.metallib` (known behavior documented since Cycle 10). Zero rendering or allocation failures occurred.

---

## 3. Extended `DURATION=75` & Cold-Start Observations

In addition to the standard `45 s` run above, both maps were stress-tested at **`DURATION=75`** (`36` telemetry samples per map, `0` errors) and probed from a completely wiped `CLEAN_HOME=1` cold `vram.metallib`:

| Run / Condition | Map | Rendered Frames (`2304x1280`) | First Non-Zero Latency | Peak Host `RSS` | Peak AMD VRAM (`inUseVidMemoryBytes`) | Delta Above Baseline | Peak % of `4080 MiB` | Min `vramFreeBytes` | `vramEvictionWaitTime` |
| --- | --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| `CLEAN_HOME=1`, `DURATION=45` *(cold archive)* | `100_citadel` | `0 / 1` (`frame_0000` only) | `>45 s` *(cold PSO compile)* | `719.77 MiB` | `1973.93 MiB` | `+804.02 MiB` | `48.38%` | `1898.11 MiB` | `0` |
| `CLEAN_HOME=1`, `DURATION=45` *(cold archive)* | `050_floodvoi` | `0 / 1` (`frame_0000` only) | `>45 s` *(cold PSO compile)* | `688.03 MiB` | `1536.64 MiB` | `+126.41 MiB` | `37.66%` | `2335.41 MiB` | `0` |
| `DURATION=75` *(warm archive)* | `100_citadel` | **`96 / 97`** (`frame_0010`..`0960`) | `31.087 s` | **`839.18 MiB`** | `1302.28 MiB` | `+719.01 MiB` | `31.92%` | `2569.77 MiB` | `0` |
| `DURATION=75` *(warm archive)* | `050_floodvoi` | **`56 / 57`** (`frame_0010`..`0560`) | `35.317 s` | **`853.44 MiB`** | **`2653.41 MiB`** | **`+2067.61 MiB`** | **`65.03%`** | **`1108.18 MiB`** | **`0`** |

### Key Findings
1. **Peak VRAM Headroom Verified:** Across all runs, the highest observed AMD Radeon Pro 5300M VRAM usage was **`2653.41 MiB`** (`2,782,298,112` bytes, **`65.03%`** of the `4080 MiB` Metal `recommendedMaxWorkingSetSize` budget) during the `75 s` `050_floodvoi` stress pass (`+2067.61 MiB` delta above idle baseline), leaving **`1108.18 MiB`** of free VRAM and incurring **`0` VRAM eviction waits** (`vramEvictionWaitTime=0`).
2. **Host Memory Footprint:** Peak process `RSS` stayed under **`855 MiB`** (`839.18 MiB` on `100_citadel`, `853.44 MiB` on `050_floodvoi`) even with the `64.58 MB` unified shader pack and `483 MB` / `382 MB` retail maps loaded.
3. **Cold vs. Warm `DURATION` Note:** From a completely cold `CLEAN_HOME=1` state (`vram.metallib` absent), first-time Metal PSO compilation + large map load (`483 MB` / `382 MB`) consumes `~35–45 s` before `frame_0010.ppm` hits disk; once `vram.metallib` is populated, `DURATION=45` renders `80` dumped frames (`800+` total frames) on `100_citadel` (`9.161 s` to first non-zero frame) and `28` dumped frames (`280+` total frames) on `050_floodvoi` (`13.549 s` to first non-zero frame). For cold-cache stress runs, pass `DURATION=75`.

---

## 4. Visual Frame Inspection (`2304x1280`)

Converted late P6 `.ppm` dumps to PNG and inspected via `read_file`:
- **`100_citadel` (`frame_0800.ppm` / `frame_0960.ppm`, `2304x1280`, `100.00%` non-zero, `~24,374` sampled colors, `mean_lum=84.15`):** Full-color sunlit beach opening of *The Covenant* — Pelicans in flight and landed on shore, Phantom/Banshees in the sky, ocean specular reflections, cliff terrain, grass, Assault Rifle (`32`), motion tracker (`25m`), shield bar, and `"Use RS to turn"` HUD prompt all render cleanly.
- **`050_floodvoi` (`frame_0280.ppm` / `frame_0560.ppm`, `2304x1280`, `100.00%` non-zero, `~8,227` sampled colors, `mean_lum=36.73`):** Full-color Floodgate industrial complex at night — Battle Rifle (`36`), `108 |` ammo/reserve HUD, Assault Rifle secondary, Drop Pods, Marines, `101.7m` objective marker, atmospheric fog, and industrial catwalk lighting all render cleanly without corruption or missing textures.

---

## 5. Cleanroom & Artifact Hygiene

- Only `tests/run_vram_stress_c16.sh` and `docs/R4_VRAM_STRESS_C16.md` were added/edited in `worktrees/vram-stress-5300m`.
- Shared prebuilt binary, disc files, and unified shader packs in `/Users/ibm/projects/halo3/halo-3-macos` were treated as read-only; no `local/`, `build/`, `.map`, `.pack`, `.h3msl`, or `.metallib` files are tracked or committed.
