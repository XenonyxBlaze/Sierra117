# Next Cycle Plan — Cycle 19 (Phase 4 Start: Rendering Parity, Persistence & Campaign Sweep)

**Target:** Begin Phase 4 — Campaign Checkpoint Persistence, Multi-Map Campaign Smoke Sweep, and Visual/HDR Parity  
**Predecessor:** Cycle 18 (`main`, `docs/CYCLE_18_REPORT.md`, **Phase 3 Closed**)

## Workstreams (3 Parallel Feature Worktrees)
1. **`feat/campaign-checkpoint-save` (`tests/` + `port/sdk/kernel/`):**
   - Test Campaign checkpoint save/reload persistence (`005_intro` → `010_jungle`) across restarts and verify `preferences.dat` / save-state writes under `~/Library/Application Support/halo3`.
2. **`feat/campaign-map-sweep` (`tests/` + `docs/`):**
   - Run `2304x1280` live spawn & render smoke checks across mid/late Campaign missions (`020_base`, `040_voi`, `070_waste`, `100_citadel`, `120_halo`) using the unified `halo3_shaders.{pack,h3msl}` to verify zero missing shaders or Metal PSO errors.
3. **`feat/rendering-parity-audit` (`port/sdk/d3d/metal_backend.mm` + `docs/`):**
   - Audit EDRAM resolves, 7e3 HDR conversion, bloom/exposure (`c18_arr_1680.png` bright bloom), and cube-map dimension fallback (`fetch 1 (2D) of a cube texture`) for Phase 4 visual parity.
