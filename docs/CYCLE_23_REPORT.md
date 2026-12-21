# Cycle 23 Report — Phase 4B: Eliminating Sync Upload Stalls & Repackaging

**Date:** 2026-12-21  
**Base Commit:** `1280bab` (`main`)  
**Merge Commits:**
- `feat/elim-sync-uploads-005` — Eliminated synchronous `[cb waitUntilCompleted]` upload stalls across `op_buffer_upload` and `op_image_upload`
- `feat/phase4b-live-signoff` — Updated `test_metal_backend.mm` expectation (`1` immediate submit for readback only) & repackaged `Halo3.app` + `.dmg`

## Summary
1. **Eliminated Remaining Sync Upload Stalls (`feat/elim-sync-uploads-005`):**
   - Routed `first_upload || pending` buffer uploads inside active render passes (`m->rendering != 0u`) through `f.upload_cb` (`ensure_upload_blit`), routed mid-frame updates between render passes (`m->recording != 0u && m->rendering == 0u`) through `ensure_blit_encoder` + the 16 MiB `staging_ring`, and removed `[cb waitUntilCompleted]` on `m->recording == 0u` pre-frame uploads by retaining the staging buffer via `[cb addCompletedHandler:]` on Metal's FIFO queue.
   - Live windowed (`HALO3_HEADLESS=0`) `005_intro` (`2304x1280`): `frames 361..540` dropped from `41 sync uploads / 60f` (`14.2 FPS`) to **`0` sync uploads (`0.0/frame`)** and **`25.4–26.3 FPS`** (`38.05–39.37 ms/frame`, `GPU 37.94–38.66 ms/frame`).
   - `tests/run_metal_backend_test.sh`: **PASS** (`Stats: allocations=6 immediate_submits=1`).
2. **Packaging & Signatures (`feat/phase4b-live-signoff`):**
   - Rebuilt `build/halo3` (`1212/1212`, `0` stubs), `build/Halo3.app` (`codesign --verify --deep --strict` **PASS**), and `build/Halo3-macOS-x86_64.dmg` (`hdiutil verify` **VALID**).
3. **Remaining Open Item for Cycle 24:**
   - `foliage_templates` / `decorator_shaded` alpha-discard defect (opaque olive-tan/dark quad borders in `005_intro` / `010_jungle`) remains open for Cycle 24 before closing Phase 4B.
