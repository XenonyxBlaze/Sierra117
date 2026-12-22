# Cycle 24 — Cutscene After-Image / Ghosting Fix (`feat/cutscene-afterimage-fix`)

## Root Cause
- In `port/sdk/d3d/metal_backend.mm` (`op_cmd_begin_rendering`), attachments flagged with `k_gpu_discard_color` (and not `k_gpu_clear_color`) set `ca.loadAction = MTLLoadActionDontCare`.
- On AMD Radeon Pro 5300M (Metal 3.0), `MTLLoadActionDontCare` preserves previous-frame VRAM contents in the render target rather than clearing it. During cutscenes where background/sky pixels are not overwritten by full-screen opaque geometry, previous frames remained visible and smeared across subsequent frames as after-images.

## Fix
- Changed the `discard` (`k_gpu_discard_color`) branch in `op_cmd_begin_rendering` (`port/sdk/d3d/metal_backend.mm`) from `MTLLoadActionDontCare` to `MTLLoadActionClear` with `MTLClearColorMake(0.0, 0.0, 0.0, 0.0)`.

## Verification
- Rebuilt `build/halo3` and captured `005_intro` Arrival cutscene frames (`frame_1500.png` .. `frame_2100.png`): the meteor streak and foreground camera move cleanly with zero stale-frame bloom or character after-images.
