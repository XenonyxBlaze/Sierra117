# Next Cycle Plan — Cycle 18 (Phase 3 Exit Gate)

**Target:** Close Phase 3 — Smooth Live Campaign (`mainmenu` → *Arrival* `005_intro` → *Sierra 117* `010_jungle`) with Zero Severe PSO Stutter or A/V Desync  
**Predecessor:** Cycle 17 (`main`, `docs/CYCLE_17_REPORT.md`)

> **Phase 3 Hard Boundary:** Only Campaign boot/menu/cutscene/gameplay smoothness and A/V sync are in scope for Cycle 18. Rendering parity & full-campaign sweeps move to **Phase 4**; Multiplayer, Guide UI, and LAN move to **Phase 5**.

## Workstreams (3 Parallel Feature Worktrees)
1. **`feat/pso-prewarm-no-stutter` (`port/sdk/d3d/metal_backend.mm` + `tools/`):**
   - Fix the remaining `2–4` `MTLBinaryArchive` `serializeToURL` stage-mismatch errors so the archive flushes reliably without discarding batches.
   - Pre-warm / bundle a seeded `metal_pso.metallib` (or background pre-compile common `intro`/`mainmenu`/`005_intro`/`010_jungle` PSOs) so first live launch in `Halo3.app` does not stall the UI/intro on synchronous PSO compilation.
2. **`feat/frame-pacing-av-sync` (`port/sdk/d3d/metal_backend.mm` + `port/sdk/video/` + `port/sdk/audio/`):**
   - Audit and remove unnecessary synchronous `[cb waitUntilCompleted]` stalls on the render path and tune swapchain/frame-ring pacing so `intro_60.bik` audio/video stay in sync and `mainmenu` / `CAMPAIGN LOBBY` countdown timers render smoothly.
3. **`feat/arrival-live-cutscene` (`port/` + `tests/`):**
   - Diagnose and fix why un-skipped *Arrival* (`005_intro`) in live play showed a blank screen / untextured Chief spawn instead of playing `010la_jungle_intro_01` → `010la_jungle_intro_02` cleanly, and verify smooth end-to-end live Campaign (`mainmenu` → `005_intro` → `010_jungle`).
