# Cycle 24 Report — Foliage Alpha-Discard & Cutscene After-Image Fixes (Phase 4B Complete)

## Goals
1. Fix the foliage/decorator alpha-discard defect (`005_intro` / `010_jungle` opaque fern/palmetto quad borders).
2. Fix the cutscene after-image / ghosting defect (`005_intro` Arrival / `010_jungle` cutscenes leaving stale frame trails).
3. Merge fixes to `main`, rebuild, verify `tests/run_metal_backend_test.sh` & `tests/run_live_campaign_handoff_c22.sh`, repackage `Halo3.app` + `Halo3-macOS-x86_64.dmg`, and close Phase 4B.

## What Was Achieved
- **`feat/foliage-alpha-discard` (`0ec6594` → `5ae00b2`):**
  - Isolated the opaque palmetto/fern quad bug to `decorator_default` / `decorator_no_wind` (4393-byte fragment MSL, slot 688 in `halo3_shaders.h3msl`). GPU false-color readouts proved `alpha_test_enable=1`, `alpha_test.x=6` (`GREATEREQUAL`), `alpha_test.y=0.501961`, and texture alpha `0.0`, yet the AMD Radeon Pro 5300M Metal compiler miscompiled the deeply nested `spirv-cross` `if (!(((((<A> < <R>) && ...) ... )))) discard_fragment();` check.
  - Implemented `rewrite_msl_alpha_test` in `port/sdk/d3d/metal_backend.mm` (`compile_msl_shader`) to rewrite the nested condition into a flat bitmask check (`uint _at_cmp = ...; if (sys.alpha_test.x != 7u && (sys.alpha_test.x & _at_cmp) == 0u)`), preserving `alpha_test_enable`, all `D3DCMP_*` compare modes, and NaN semantics.
  - Verified visually on `005_intro` (`frame_0450.png`, `frame_0600.png`): zero opaque quad borders on all ferns, grass, palmetto fronds, and tree canopy cutouts.
- **`feat/cutscene-afterimage-fix` (`cb8dc3f` → `9c10220`):**
  - Diagnosed cutscene after-images in `op_cmd_begin_rendering` (`port/sdk/d3d/metal_backend.mm`), where `k_gpu_discard_color` mapped to `MTLLoadActionDontCare`, preserving stale previous-frame VRAM on AMD Metal across uncovered cutscene background pixels.
  - Changed `k_gpu_discard_color` loadAction to `MTLLoadActionClear` (`0, 0, 0, 0`).
  - Verified on `005_intro` Arrival cutscene (`frame_1500.png` .. `frame_2100.png`): Chief meteor and foreground camera render cleanly with zero stale-frame bloom or character after-images.
- **Main Build, Verification & Packaging:**
  - `tools/build_stage1_darwin.sh`: PASS (`0` errors).
  - `tests/run_metal_backend_test.sh`: PASS (`MTLBinaryArchive` seeding + Metal 3 smoke test).
  - `tests/run_live_campaign_handoff_c22.sh`: PASS (`rc=0 dumped_frames=4 xpc=0 segv=0 ser=0`, `2304x1280` `2x` live Cocoa window).
  - `tools/package_macos_app.sh` + `tools/package_dmg.sh`: PASS (`codesign --verify --deep --strict build/Halo3.app` + `hdiutil verify build/Halo3-macOS-x86_64.dmg` VALID).

## Phase Gate Status
- **Phase 4B (Live Windowed Campaign Playability Gate): COMPLETE.**
- **Phase 5 (Multiplayer, Guide UI, Voice & Polish): RESUMING in Cycle 25.**
