# R5 Guide Overlay & KBM Preset Verification — Cycle 21

**Branch:** `feat/guide-pause-presets`  
**Harness:** [`tests/run_guide_presets_c21.sh`](../tests/run_guide_presets_c21.sh)

## Results (`2304x1280`, `HALO3_RES_SCALE=2`, `HALO3_KBM_TRACE=1`)
- Audited `port/sdk/xam/guide_darwin.c`, `port/sdk/runtime/window_darwin.c` (`SDL_SetWindowRelativeMouseMode` ungrab/regrab on focus & Guide), `kbm_bindings.{h,c}`, and `port_config.h` (`HALO3_KBM_PRESET=modern | classic`).
- Verified `tests/run_guide_presets_c21.sh`:
  - `modern`: `lobby=1`, `frames=17/19`, `res_2304x1280=19/19`, `XPC_ERROR=0`, `SIGSEGV=0`, `serializeToURL=0`, `rc=143` (**PASS**)
  - `classic`: `lobby=1`, `frames=17/19`, `res_2304x1280=19/19`, `XPC_ERROR=0`, `SIGSEGV=0`, `serializeToURL=0`, `rc=143` (**PASS**)
