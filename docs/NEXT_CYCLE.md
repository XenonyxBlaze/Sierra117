# Next Cycle Plan — Cycle 20 (Phase 4 Exit Gate)

**Target:** Complete Remaining Campaign Map Coverage & Render-Scale Tuning to Close Phase 4  
**Predecessor:** Cycle 19 (`main`, `docs/CYCLE_19_REPORT.md`)

## Workstreams (3 Parallel Feature Worktrees)
1. **`feat/campaign-remaining-maps` (`tests/` + `docs/`):**
   - Smoke-verify the remaining Campaign maps (`030_earth` *Tsavo Highway*, `050_floodvoi` *Floodgate*, `130_epilogue` *Epilogue*) at `2304x1280` so all 10/10 Campaign maps have live post-C18 render verification.
2. **`feat/render-scale-tuning` (`tests/` + `docs/`):**
   - Benchmark `HALO3_RES_SCALE=1` (`1152x640`), `1.5` (`1728x960` if supported), and `2` (`2304x1280`) FPS + AMD Radeon Pro 5300M VRAM telemetry on `010_jungle` and `100_citadel`.
3. **`feat/prewarm-full-campaign` (`tools/` + `docs/`):**
   - Optionally expand `tools/prewarm_pso_cache.sh` / verify `Halo3.app` + `Halo3-macOS-x86_64.dmg` with Cycle 19/20 Campaign coverage to close Phase 4.
