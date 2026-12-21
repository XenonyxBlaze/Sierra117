# Next Cycle Plan — Cycle 24 (Phase 4B Exit Gate)

**Target:** Fix `foliage_templates` / `decorator_shaded` Alpha-Discard Defect and Close Phase 4B  
**Predecessor:** Cycle 23 (`main`, `docs/CYCLE_23_REPORT.md`)

## Workstreams
1. **`feat/foliage-alpha-discard` (`port/sdk/d3d/metal_backend.mm`):**
   - Capture/inspect `alpha_test_enable` (`function_constant(0)`), `xe_system.alpha_test`, and `BC3` (`fmt 1a207f75` / `1a200154`) alpha swizzle on `foliage_templates` and `decorator_shaded` draws in `010_jungle` (`frame_1500` ferns / hanging vines) and fix why transparent texels are not discarded.
2. **`feat/phase4b-final-verify` (`tests/` + `tools/`):**
   - Run live windowed (`HALO3_HEADLESS=0`) `mainmenu` → `005_intro` → `010_jungle` verification with clean foliage, `0` sync uploads, and repackaged `Halo3.app` + `.dmg`, then close Phase 4B and resume Phase 5.
