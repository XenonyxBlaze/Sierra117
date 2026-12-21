# Cycle 19 Report — Phase 4: Campaign Persistence, Multi-Map Sweep & Rendering Parity

**Date:** 2026-12-21  
**Base Commit:** `3414d70` (`main`)  
**Merge Commits:**
- `f3ac70a` (`feat/campaign-checkpoint-save`) — Two-phase Campaign savedata/checkpoint persistence verification
- `30c5a36` (`feat/campaign-map-sweep`) — 5-map mid/late Campaign live smoke sweep at `2304x1280`
- `c60b664` (`feat/rendering-parity-audit`) — EDRAM/7e3/PWL/cubemap/HDR bloom rendering parity audit

## Summary
1. **Campaign Checkpoint & Savedata Persistence (`feat/campaign-checkpoint-save`):**
   - [run_checkpoint_persist_c19.sh](file:///Users/ibm/projects/halo3/halo-3-macos/tests/run_checkpoint_persist_c19.sh) verified two-phase Campaign boot & reload (`run1_save` `55s` → `run2_reload` `35s`) against an isolated `HOME`, confirming `cache0/preferences.dat` (`184,320` B), `profiles/E000000000000001/profile_settings.bin` (`340` B), `cache1/savegame0.bin` (`8,257,536` B), and `cache1/savegame1.bin` (`8,257,536` B) persist across restarts with `0` XPC/`SIGSEGV`/`serializeToURL` errors (`38/40` and `30/31` non-zero `2304x1280` frames).
2. **Multi-Map Campaign Smoke Sweep (`feat/campaign-map-sweep`):**
   - [run_campaign_map_sweep_c19.sh](file:///Users/ibm/projects/halo3/halo-3-macos/tests/run_campaign_map_sweep_c19.sh) verified live `2304x1280` rendering with the unified `halo3_shaders.{pack,h3msl}` pack across 5 mid/late Campaign missions:
     - `020_base` (*Crow's Nest*): `14/15` frames (`25s`), `0` errors
     - `040_voi` (*The Storm*): `16/17` frames (`25s`), `0` errors
     - `070_waste` (*The Ark*): `36/37` frames (`45s`), `0` errors
     - `100_citadel` (*The Covenant*): `24/25` frames (`25s`), `0` errors
     - `120_halo` (*Halo*): `35/40` frames (`45s`), `0` errors
   - Visually inspected `040_voi`, `070_waste`, and `120_halo` PNGs confirming accurate skyboxes, shadows, textures, vehicles, and HUD.
3. **Rendering Parity Audit (`feat/rendering-parity-audit`):**
   - Verified `op_cmd_reinterpret_7e3`, `op_cmd_convert_pwl`, `op_cmd_downscale_image`, and `op_cmd_pack_depth_stencil` in `metal_backend.mm` match upstream SPIRV-Cross compute helpers (`11/11` precompiled).
   - Traced the `water_templates` cube-map dimension warning to upstream `vulkan_device.cpp:14266` and confirmed *Arrival* (`005_intro`) bright flare frames match the scripted meteor crash flash.
