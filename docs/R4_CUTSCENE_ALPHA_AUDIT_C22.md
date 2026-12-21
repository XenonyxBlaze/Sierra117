# R4 Cutscene & Foliage Alpha-Test Audit — Cycle 22

**Branch:** `feat/cutscene-lighting-fix`

## Findings
1. **`005_intro` (*Arrival*) Lighting & Cutscene Flow:**
   - The dark trees / neon-green fern edges seen in `010la_jungle_intro_01` (`c22_diag_frame_0810.png`) occur during the scripted pre-impact black fade (`cinematic_snap_to_black`). Immediately upon advancing to `010la_jungle_intro_02` (`c22_005_010_0600.png`), sunbeams, characters (Sgt. Johnson, Marine Tech), and terrain lighting render normally.
   - The "static image" Arbiter reveal / cutscene freeze reported during manual `Halo3.app` testing was caused by the `3584x2240` `halo3.ini` trap + `vsync=auto` quantizing frame times to `8–12 FPS` (fixed in `feat/live-window-fps-fix`).
2. **Open Visual Defect — Foliage / Decorator Alpha-Discard:**
   - In `005_intro` (`010la_jungle_intro_01` palm fronds) and `010_jungle` (`c22_005_010_1500.png` fern quads, `c10_jungle_2304x1280_0580.png` hanging vines), `shaders\foliage_templates\_0_1_0` and `decorator_shaded` render opaque olive-tan/dark quad backgrounds instead of discarding `alpha < 0.5`.
   - Verified `halo3_shaders.h3msl` emits both `[[function_constant(0)]]` (`alpha_test_enable`) and shader-level `discard_fragment()` (`spvFSub(-0.5, -alpha)`). Further per-draw alpha/swizzle inspection is tracked as a follow-up visual parity item.
