# Cycle 22 Report — Phase 4B: Live Windowed FPS, `3584x2240` Fix & `005_intro` → `010_jungle` Handoff

**Date:** 2026-12-21  
**Base Commit:** `66ed55c` (`main`)  
**Merge Commits:**
- `feat/live-window-fps-fix` — Clamped oversized Retina `3584x2240` `halo3.ini` defaults to `2304x1280` (`2x`) and defaulted `HALO3_VSYNC=0`
- `feat/cutscene-lighting-fix` — Audited *Arrival* (`005_intro`) lighting, cutscene freeze cause, and foliage alpha-discard defect
- `feat/campaign-level-handoff` — Added live windowed (`HALO3_HEADLESS=0`) `005_intro` → `010_jungle` handoff test

## Summary
1. **Live Windowed FPS & `3584x2240` `halo3.ini` Fix (`feat/live-window-fps-fix`):**
   - Identified that `~/Library/Application Support/halo3/halo3.ini` had `resolution = 3584x2240` (`8.0M` pixels/frame) + `res_scale = 1` from `first_display_defaults()`, crushing the 4 GB Radeon Pro 5300M down to ~12 FPS, and `CAMetalLayer.displaySyncEnabled = YES` (`vsync = auto`) quantized `35–41 ms` frames to `66.7–80 ms` (`12.5–13 FPS`).
   - Updated [entry_darwin.c](file:///Users/ibm/projects/halo3/halo-3-macos/port/sdk/runtime/entry_darwin.c) to clamp oversized Retina `halo3.ini` entries (`w >= 2800` with `res_scale <= 1`) back to `native` + `HALO3_RES_SCALE=2` (`2304x1280`) and default `HALO3_VSYNC=0` (`displaySyncEnabled = NO`), lifting live windowed `010_jungle` (`2304x1280`) from `12.5–13 FPS` to **`24.7–27.4 FPS` (`median 35.06–38.89 ms`)** (`29.8–30.0 FPS` on `mainmenu`).
2. **Cutscene & Foliage Alpha-Discard Audit (`feat/cutscene-lighting-fix`):**
   - Confirmed `010la_jungle_intro_02` sunbeams/characters render normally once `010la_jungle_intro_01`'s black fade advances, and that the "static image" cutscene freeze was caused by the `3584x2240` + `vsync=auto` stall.
   - Isolated an open visual defect: `shaders\foliage_templates\_0_1_0` and `decorator_shaded` render opaque olive-tan/dark quad backgrounds instead of discarding `alpha < 0.5` (`c22_005_010_1500.png` ferns, `c10_jungle_2304x1280_0580.png` hanging vines). Tracked for Cycle 23.
3. **Live Windowed `005_intro` → `010_jungle` Handoff & Repackaging (`feat/campaign-level-handoff`):**
   - Verified `005_intro` → loading ring → `010_jungle` (*Sierra 117*, Arbiter reveal + playable HUD) transitions cleanly in live windowed mode (`HALO3_HEADLESS=0`, `tests/run_live_campaign_handoff_c22.sh` **PASS**, `0` XPC/`SIGSEGV`/`serializeToURL` errors).
   - Rebuilt `build/halo3`, `build/Halo3.app`, and `build/Halo3-macOS-x86_64.dmg`.
