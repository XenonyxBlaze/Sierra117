# R4 Rendering Parity Audit (EDRAM / 7e3 / PWL / Cubemap / Bloom) — Cycle 19

**Branch:** `feat/rendering-parity-audit`

## Audit Findings
1. **EDRAM 7e3, PWL, Downscale & Depth/Stencil Compute Helpers (`port/sdk/d3d/metal_backend.mm:6084–6155`):**
   - `op_cmd_reinterpret_7e3` (`edram_7e3`), `op_cmd_convert_pwl` (`pwl_encode` / `pwl_decode`), `op_cmd_downscale_image` (`resolve_downscale`), and `op_cmd_pack_depth_stencil` all dispatch the exact SPIRV-Cross-translated MSL compute pipelines compiled from `halo-3-reloaded/port/sdk/d3d/*_spirv.h`.
   - `11/11` helper compute pipelines precompile cleanly on AMD Radeon Pro 5300M with zero errors.
2. **Water-Template Cube Texture Warning (`shaders\water_templates\_0_1_1_1_2_0_2_1`):**
   - Logged as `a texture fetch of another dimension than the bound texture's (dummy texture used): ... fetch 1 (2D) of a cube texture (format 1a207f75 128x128x1)`.
   - Traced to `halo-3-reloaded/port/sdk/d3d/vulkan_device.cpp:14266` (upstream Xenos shader/sampler dimension guard shared with Linux/Windows Vulkan, not a Metal-backend divergence).
3. **HDR Bloom / Exposure in *Arrival* (`005_intro`) & Mid/Late Campaign Maps:**
   - The bright orange/white flash observed around `frame_1530`–`1890` (`c18_arr_1680.png`) is the scripted meteor crash / atmospheric flash in `010la_jungle_intro_02` before Chief's visor initializes.
   - Inspected `2304x1280` captures across `040_voi` (*The Storm*), `070_waste` (*The Ark*), and `120_halo` (*Halo*) confirm accurate skybox exposure, shadows, foliage/sand/metallic reflections, and HUD/weapon bloom parity.
