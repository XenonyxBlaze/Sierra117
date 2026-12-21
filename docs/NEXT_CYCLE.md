# Next Cycle Plan — Cycle 22 (Phase 4B: Live Campaign Playability Gate)

**Target:** Make live windowed **Campaign** (`Halo3.app`, `HALO3_HEADLESS=0`) run smoothly with working cutscenes, accurate lighting, and seamless `005_intro` → `010_jungle` level handoff.  
**Predecessor:** Cycle 21 (`main`, `docs/CYCLE_21_REPORT.md`; Phase 5 MP paused until Campaign is flawless)

## Workstreams (3 Feature Tracks)
1. **`feat/live-window-fps-fix` (`port/sdk/runtime/` + `port/sdk/d3d/`):**
   - Fix `halo3.ini` `3584x2240` trap and audit live windowed (`HALO3_HEADLESS=0`) `CAMetalLayer` / `nextDrawable` / `fps_cap` / PSO stutter so `Halo3.app` holds smooth playable FPS without A/V desync.
2. **`feat/cutscene-lighting-fix` (`port/sdk/d3d/metal_backend.mm`):**
   - Diagnose and fix the black/green-edged foliage & flat olive sky lighting bug in `005_intro` (`010la_jungle_intro_01` / `02`) and static-image cutscene stall (Arbiter reveal).
3. **`feat/campaign-level-handoff` (`port/` + `tests/`):**
   - Diagnose why skipping/finishing `005_intro` fades to black without loading `010_jungle`, and verify live windowed `mainmenu` → `005_intro` → `010_jungle` transition end-to-end.
