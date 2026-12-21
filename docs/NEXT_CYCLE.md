# Next Cycle Plan — Cycle 23 (Phase 4B Exit Gate)

**Target:** Fix Foliage Alpha-Discard (`foliage_templates` / `decorator_shaded`), Eliminate Remaining `sync uploads` in `005_intro`, and Close Phase 4B  
**Predecessor:** Cycle 22 (`main`, `docs/CYCLE_22_REPORT.md`)

## Workstreams
1. **`feat/foliage-alpha-discard` (`port/sdk/d3d/metal_backend.mm`):**
   - Diagnose and fix why `foliage_templates` and `decorator_shaded` quads render opaque olive-tan/dark borders instead of discarding `alpha < 0.5` (inspect `xe_system.alpha_test`, `BC3` alpha swizzle, and `function_constant(0)` specialization on those draws).
2. **`feat/elim-sync-uploads-005` (`port/sdk/d3d/metal_backend.mm`):**
   - Eliminate the remaining `~40 sync uploads / 60 frames` (`70 ms/frame`) seen in `005_intro` (`frames 1141..1440`) so `005_intro` holds `25–30 FPS` in live windowed mode.
3. **`feat/phase4b-live-signoff` (`tests/` + `tools/`):**
   - Re-verify `mainmenu` → `005_intro` → `010_jungle` in live windowed mode (`HALO3_HEADLESS=0`) with clean foliage & smooth FPS, repackage `Halo3.app` + `.dmg`, and close Phase 4B before resuming Phase 5.
