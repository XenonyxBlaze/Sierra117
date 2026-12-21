# R4 Render-Scale FPS & 4 GB VRAM Benchmark — Cycle 20

**Branch:** `feat/render-scale-tuning`  
**Harness:** [`tests/run_res_scale_bench_c20.sh`](../tests/run_res_scale_bench_c20.sh)  
**Target:** `010_jungle` (*Sierra 117*, `35s` per scale, pre-warmed PSO archive, `HALO3_FRAME_STATS=60`, no PPM dump overhead)

## Results on AMD Radeon Pro 5300M (4 GB / `4080 MiB` working set)
| `HALO3_RES_SCALE` | Resolution | Steady FPS (`frames >= 121`) | Peak FPS | Avg GPU Time | Peak AMD VRAM | VRAM % | Errors (`XPC` / `SEGV` / `SER`) |
| :---: | --- | ---: | ---: | ---: | ---: | ---: | :---: |
| `1` | `1152x640` | `29.89 FPS` | `30.1 FPS` | `25.79 ms` | `1431.8 MiB` | `35.1%` | `0 / 0 / 0` |
| **`2` (default)** | **`2304x1280`** | **`26.85 FPS`** | **`28.2 FPS`** | **`35.29 ms`** | **`1769.6 MiB`** | **`43.4%`** | **`0 / 0 / 0`** |
| `3` | `3456x1920` | `18.56 FPS` | `19.1 FPS` | `53.91 ms` | `2036.9 MiB` | `49.9%` | `0 / 0 / 0` |

## Takeaway
- `HALO3_RES_SCALE=2` (`2304x1280`) remains the optimal default: sharp ~1440p clarity, `26.85–28.2 FPS` steady pacing, and `43.4%` VRAM usage (`>2.2 GiB` headroom).
- Players preferring locked `30.0 FPS` can set `HALO3_RES_SCALE=1` (`29.89 FPS` steady, `25.79 ms` GPU).
- Even `3x` (`3456x1920`) stays under `50%` of the 5300M's 4 GB VRAM (`2036.9 MiB`).
