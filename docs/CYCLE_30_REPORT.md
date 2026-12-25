# Cycle 30 Report — Ark Playthrough Validation, In-Game Screenshots & Repo Maintenance

## Summary
- **76.2-Minute Ark Playthrough Telemetry (`perf_latest.tsv` & `perf_hitches.log`):**
  - Verified Cycle 29's `prewarm_lock` / `s_xe_layout_lock` fix in a continuous 4,570.1 s (~295,000 frames) live playthrough from *Arrival* through *The Ark*.
  - Achieved **65.0 FPS median** (`p5 = 40.9`, `p95 = 87.5`, `max = 118.3 FPS`), **13.5 ms median GPU**, **~700–1,175 MB VRAM** in gameplay, and **0 multi-second freezes** (99.98% hitch-free; worst single hitch was 1,008.3 ms once during initial campaign map load, 0 swapchain/semaphore waits).
- **In-Game PNG Screenshot Capture (`feat/screenshot-and-vfx`, `d52001e`):**
  - Added zero-stall swapchain PNG capture (`maybe_capture_swapchain_screenshot` in `port/sdk/d3d/metal_backend.mm` via `ImageIO`/`CoreGraphics` on a utility dispatch queue).
  - Added `F12` keyboard trigger (`port/sdk/runtime/window_darwin.c`), Xbox Series X / PowerA `Share` (`SDL_GAMEPAD_BUTTON_MISC1` & GIP byte 22) + `Back + D-Pad Down` default controller trigger, and configurable `[input] screenshot_button = ...` in `halo3.ini` (`port/sdk/runtime/input_darwin.c`).
  - Linked `-framework ImageIO` and `-framework CoreGraphics` in `tools/build_stage1_darwin.sh` (`0` stubbed functions) and repackaged `Halo3.app` (144 MB) + `Halo3-macOS-x86_64.dmg` (102 MB).
- **Repository Maintenance & Documentation:**
  - Pruned **75** merged feature worktrees and local branches (`330 MB` in `../worktrees/` removed) and ran `git gc --prune=now`.
  - Updated `README.md` and `docs/ROADMAP.md` (closing Phase 4C and opening Phase 4D for final Campaign completion and VFX/cutscene polish).
