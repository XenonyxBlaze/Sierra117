# Next Cycle Plan — Cycle 21 (Phase 5 Start: Multiplayer, Guide UI & Polish)

**Target:** Begin Phase 5 — Multi-Map Multiplayer Smoke Sweep, Guide/Pause UI & Preset Switching, and LAN/System Link Readiness  
**Predecessor:** Cycle 20 (`main`, `docs/CYCLE_20_REPORT.md`, **Phase 4 Closed**)

## Workstreams (3 Feature Tracks)
1. **`feat/mp-map-sweep` (`tests/` + `docs/`):**
   - Run `2304x1280` live spawn & render smoke checks across representative Halo 3 MP maps (`riverworld`, `guardian`, `construct`, `deadlock`, `snowbound`, `zanzibar`) using unified `halo3_shaders.{pack,h3msl}`.
2. **`feat/guide-pause-presets` (`tests/` + `port/sdk/runtime/`):**
   - Verify Xbox Guide overlay toggle, in-game pause/settings resolution & control preset switching (`MCC Modern` vs `MCC Classic`), and clean ungrab/regrab on focus change.
3. **`feat/lan-system-link` (`tests/` + `port/sdk/network/`):**
   - Audit and smoke-test `lan_darwin.c` / BSD socket System Link lobby creation & discovery on macOS.
