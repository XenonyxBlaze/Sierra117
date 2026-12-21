# R4 Campaign Multi-Map Live Smoke Sweep — Cycle 19

**Branch:** `feat/campaign-map-sweep`  
**Harness:** [`tests/run_campaign_map_sweep_c19.sh`](../tests/run_campaign_map_sweep_c19.sh)

## Results (`2304x1280`, `HALO3_RES_SCALE=2`, Unified `halo3_shaders.{pack,h3msl}`)
All 5 tested mid/late Campaign missions loaded `8341 translated shaders / 2896 modules` cleanly and rendered `2304x1280` frames with `0` `XPC_ERROR`, `0` `SIGSEGV`/`SIGILL`/`SIGABRT`, `0` mid-render-pass errors, and `0` `serializeToURL` errors:

| Map | Mission | Duration | Non-Zero Frames | Resolution Verified | Errors (`XPC` / `SEGV` / `SER`) |
| --- | --- | ---: | ---: | ---: | :---: |
| `020_base` | *Crow's Nest* | `25s` | `14 / 15` | `15 / 15` (`2304x1280`) | `0 / 0 / 0` |
| `040_voi` | *The Storm* | `25s` | `16 / 17` | `17 / 17` (`2304x1280`) | `0 / 0 / 0` |
| `070_waste` | *The Ark* | `45s` | `36 / 37` | `37 / 37` (`2304x1280`) | `0 / 0 / 0` |
| `100_citadel` | *The Covenant* | `25s` | `24 / 25` | `25 / 25` (`2304x1280`) | `0 / 0 / 0` |
| `120_halo` | *Halo* | `45s` | `35 / 40` | `40 / 40` (`2304x1280`) | `0 / 0 / 0` |
