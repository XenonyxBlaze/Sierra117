# R4 Remaining Campaign Maps Smoke Verification — Cycle 20

**Branch:** `feat/campaign-remaining-maps`  
**Harness:** [`tests/run_campaign_map_sweep_c19.sh`](../tests/run_campaign_map_sweep_c19.sh)

## Results (`2304x1280`, `HALO3_RES_SCALE=2`, `45s` per map)
All 4 remaining Campaign maps rendered `2304x1280` frames cleanly using the unified `halo3_shaders.{pack,h3msl}` shader pack with `0` `XPC_ERROR`, `0` `SIGSEGV`/`SIGILL`/`SIGABRT`, `0` mid-render-pass errors, and `0` `serializeToURL` errors:

| Map | Mission | Duration | Non-Zero Frames | Resolution Verified | Errors (`XPC` / `SEGV` / `SER`) |
| --- | --- | ---: | ---: | ---: | :---: |
| `030_outskirts` | *Tsavo Highway* | `45s` | `30 / 31` | `31 / 31` (`2304x1280`) | `0 / 0 / 0` |
| `050_floodvoi` | *Floodgate* | `45s` | `23 / 24` | `24 / 24` (`2304x1280`) | `0 / 0 / 0` |
| `110_hc` | *Cortana* | `45s` | `8 / 18` | `18 / 18` (`2304x1280`) | `0 / 0 / 0` |
| `130_epilogue` | *Epilogue* | `45s` | `39 / 41` | `41 / 41` (`2304x1280`) | `0 / 0 / 0` |

Together with Cycles 15, 18, and 19, **all 11/11 Campaign maps** (`005_intro`..`130_epilogue`) are live-verified at `2304x1280`.
