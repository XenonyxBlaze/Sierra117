# R4 Live Windowed FPS & `3584x2240` Clamp — Cycle 22

**Branch:** `feat/live-window-fps-fix`  
**Modified:** `port/sdk/runtime/entry_darwin.c`

## Root Causes Fixed
1. **Retina `3584x2240` `halo3.ini` Trap:** On 16" Retina MacBook Pros, `first_display_defaults()` wrote `resolution = 3584x2240` (`8.0M` pixels/frame) + `res_scale = 1` into `~/Library/Application Support/halo3/halo3.ini`, bypassing the `2304x1280` default and crushing the 4 GB Radeon Pro 5300M down to ~12 FPS. Updated `port_ini_has_display_override()` and `port_early_initialize()` so oversized Retina defaults (`w >= 2800` with `res_scale <= 1`) clamp cleanly to `native` + `HALO3_RES_SCALE=2` (`2304x1280`) unless explicitly overridden via `HALO3_RESOLUTION` / `HALO3_RES_SCALE`.
2. **`CAMetalLayer.displaySyncEnabled = YES` VSync Quantization:** With `vsync = auto`, `35–41 ms` GPU frames at `2304x1280` missed the `33.33 ms` vsync window and quantized to `66.7–80 ms` (`12.5–13 FPS` in live windowed mode). Defaulting `HALO3_VSYNC=0` via `port_setenv_default` (preserving explicit `HALO3_VSYNC=1` overrides) restored live windowed `010_jungle` pacing to **`24.7–27.4 FPS` (`median 35.06–38.89 ms`)**.
