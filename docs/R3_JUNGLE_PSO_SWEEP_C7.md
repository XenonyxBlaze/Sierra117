# R3 — `010_jungle.h3msl` (Sierra 117) Metal 3 PSO Sweep & Module `1036` Tessellation Audit (Cycle 7)

**Date:** December 19, 2026  
**Branch / Worktree:** `feat/jungle-pso-sweep` (`/Users/ibm/projects/halo3/worktrees/jungle-pso-sweep`)  
**Host:** macOS `26.7.3` (`x86_64`), Intel Core i9-9980HK, **AMD Radeon Pro 5300M** (`Metal 3.0`, `BDA=1`, `MTLArgumentBuffersTier2`)  
**Sweep Script:** [`tests/run_jungle_pso_sweep.sh`](../tests/run_jungle_pso_sweep.sh)  
**Input Pack:** `/Users/ibm/projects/halo3/halo-3-macos/build/shader-sweep-010_jungle/010_jungle.h3msl` (`1,203` modules, ABI `v5`, `15,983` bindings)

---

## 1. Executive Summary

All **1,177** non-tessellation / non-geometry modules in `010_jungle.h3msl` (`9` compute, `136` vertex, `1,032` fragment) — including **699** campaign SPIR-V modules not present in `mainmenu.h3msl` and **58** new `XeWords` / BDA campaign modules — were compiled through Cycle 6's `port/sdk/d3d/metal_backend.mm` (`rewrite_msl_bda_structs`) into **real `MTLComputePipelineState` and `MTLRenderPipelineState` objects** on the **AMD Radeon Pro 5300M**:

- **Compute PSOs (`MTLComputePipelineState`):** **`9 / 9` PASS (`0` failed)**
- **Vertex PSOs (`MTLRenderPipelineState`, paired with `min_fs`):** **`136 / 136` PASS (`0` failed)**
- **Fragment PSOs (`MTLRenderPipelineState`, paired with `min_vs`):** **`1,032 / 1,032` PASS (`0` failed)**
- **`XeWords` / BDA PSOs tested in sweep:** **`143 / 143` PASS (`0` failed)** (`133` VS + `9` CS + `1` PS module `1000`), plus **`1 / 1` PASS** for `TessEval` module `1036` (`MTLLibrary` in sweep + real `MTLRenderPipelineState` in standalone tessellation descriptor probe) → **`144 / 144` `XeWords` modules clean**
- **`XPC_ERROR_CONNECTION_INTERRUPTED`:** **`0`**
- **New `MTLCompilerService-*.ips` crashes (`libAMDIL902.dylib`):** **`0`** (count before: `30`, count after: `30`)
- **Elapsed sweep time (serialized via `compiler_mutex`):** **`559.30s`** (`9m29s`)

Cycle 6's `rewrite_msl_bda_structs` (`XeStreamDesc` / `XeMemexportDesc`) completely eliminates the `libAMDIL902.dylib` `llvm::ILTargetLowering::getPtrRsrcId` crash across **every** Sierra 117 campaign shader.

---

## 2. Exact Sweep Counts & Methodology

[`tests/run_jungle_pso_sweep.sh`](../tests/run_jungle_pso_sweep.sh) builds a temporary Objective-C++ harness in `/tmp/jungle_pso_sweep/jungle_pso_sweep` linking [`port/shaders/shader_pack_msl.cpp`](../port/shaders/shader_pack_msl.cpp) and [`port/sdk/d3d/metal_backend.mm`](../port/sdk/d3d/metal_backend.mm), initializes `metal_gpu_backend_create` on the discrete **AMD Radeon Pro 5300M**, and exercises `metal_shader_create_msl` (which invokes `rewrite_msl_bda_structs`), `metal_compute_pipeline_create`, and `metal_graphics_pipeline_create`:

| Category | Count | Passed | Failed | Notes |
| --- | ---: | ---: | ---: | --- |
| Total `.h3msl` modules | 1,203 | — | — | `translated=1,179`, `pack_skipped=24` |
| Modules with `XeWords` (`reinterpret_cast`) | 144 | 143 (+1 probe) | 0 | `133` VS, `9` CS, `1` PS (`1000`), `1` TessEval (`1036`) |
| Modules with `.memexport[` active casts | 10 | 10 | 0 | `9` CS (`922, 924, 940, 941, 961, 962, 966, 985, 1038`) + `1` PS (`1000` `screenshot_memexport`); `1,177` declare `XeSystem.memexport[4]` |
| **Compute PSOs (`H3MSL_STAGE_COMPUTE`)** | **9** | **9** | **0** | Memexport CS shaders (`tg = 64x1x1`) |
| **Vertex PSOs (`H3MSL_STAGE_VERTEX`)** | **136** | **136** | **0** | `135` retail VS + `1` `tess_vs` (`1177`), paired with `min_fs` |
| **Fragment PSOs (`H3MSL_STAGE_FRAGMENT`)** | **1,032** | **1,032** | **0** | Paired with `min_vs` (`[[user(locn0..11, 16, 17, 22)]]`), 4x `RGBA8Unorm` + `D32FS8` |
| Skipped: `H3MSL_STAGE_TESS_CONTROL` | 1 | — | — | `1178` (`tess_tcs` helper; requires `stage_in` + outputs `MTLQuadTessellationFactorsHalf`) |
| Skipped: `H3MSL_STAGE_TESS_EVAL` | 1 | — | — | `1036` (`shaders\water` `[[patch(triangle, 0)]]`); `MTLLibrary` PASS in sweep & tess PSO PASS in probe |
| Skipped: `H3MSL_STAGE_GEOMETRY` | 24 | — | — | `1179..1202` (`rect_gs` stubs; handled by `metal_rect_expand.h`) |
| `XPC_ERROR_CONNECTION_INTERRUPTED` | — | — | 0 | Zero retries/disconnects |
| New `MTLCompilerService-*.ips` crashes | — | — | 0 | Verified against `~/Library/Logs/DiagnosticReports/MTLCompilerService-*.ips` |

### Compatibility Shaders Used (Avoiding `VS x PS` Cartesian Product)
- **`min_fs`** (for all `136` VS PSOs): `fragment float4 min_fs() { return float4(1.0); }` (consumes no `[[stage_in]]` attributes).
- **`min_vs`** (for all `1,032` PS PSOs): outputs `float4 gl_Position [[position]]` and `float4` varyings at `[[user(locn0)]]..[[user(locn11)]]`, `[[user(locn16)]]`, `[[user(locn17)]]`, and `[[user(locn22)]]` (covering every `main0_in` attribute used across all `1,032` `010_jungle` fragment shaders), paired with `color_attachment_count = 4` (`RGBA8Unorm`) for MRT `oC0..oC2` outputs and `D32FS8` depth/stencil.

### Progress Output Observed
```text
GPU Device        : AMD Radeon Pro 5300M
API               : Metal 3.0 (BDA=1, tess=0, geom=0)
Pack              : /Users/ibm/projects/halo3/halo-3-macos/build/shader-sweep-010_jungle/010_jungle.h3msl
[progress  250/1203 100.3s] CS=0/0 VS=45/45 PS=205/205 XPC=0
[progress  500/1203 228.8s] CS=0/0 VS=64/64 PS=436/436 XPC=0
[progress  750/1203 359.1s] CS=0/0 VS=65/65 PS=685/685 XPC=0
[progress 1000/1203 467.4s] CS=8/8 VS=93/93 PS=899/899 XPC=0
TessEval module 1036: MTLLibrary=PASS (XeWords=1, rewrites BDA)
```

---

## 3. Module `1036` (`[[patch(triangle, 0)]]`) Water Tessellation Audit

### 3.1 Identity & Pack Metadata
- **Pack module index:** `1036` (`010_jungle.pack.tsv`: `8ad36077ae9b783c vs tess_eval 1036 l -1 0 fff 0 ... shaders\water`)
- **Stage / Flags in `010_jungle.h3msl`:** `stage = 4` (`H3MSL_STAGE_TESS_EVAL`), `flags = 0x05` (`H3MSL_MOD_FLAG_TRANSLATED | H3MSL_MOD_FLAG_USES_BDA`), `msl_size = 128,775` bytes (`1,830` lines), `binding_count = 12` (`first_binding = 13859`)
- **Companions in `010_jungle`:**
  - `1038`: `shaders\water` (`water_tessellation` memexport compute shader, `1,113` lines) — exports per-patch edge tessellation factors (`3` floats/patch) into the factor buffer via `XeSystem.memexport[...]`.
  - `1177`: `tess_vs` helper (`43` lines) — reads raw 32-bit float factor bits via `gl_VertexIndex` (`[[vertex_id]]`), endian-swaps per `XeSystem.tessellation.z`, adds `1.0`, clamps to `[XeSystem.tessellation.x, XeSystem.tessellation.y]`.
  - `1178`: `tess_tcs` helper (`26` lines) — SPIRV-Cross compute shader consuming `main0_in [[stage_in]]` (`float in_edge_factor [[attribute(0)]]`) and writing `device MTLQuadTessellationFactorsHalf* spvTessLevel [[buffer(26)]]`.

### 3.2 MSL Entry Signature & `[[patch(...)]]` Attributes
From `/Users/ibm/projects/halo3/halo-3-macos/build/shader-sweep-010_jungle/msl/1036.metal`:

```metal
[[ patch(triangle, 0) ]] vertex main0_out main0(
    constant XeFloatVS& _27 [[buffer(0)]],
    constant XeBoolLoop& _34 [[buffer(1)]],
    constant XeFetch& _41 [[buffer(2)]],
    constant XeSystem& _48 [[buffer(3)]],
    constant XeVertexFetch& _54 [[buffer(4)]],
    texture2d<float> tf23_2d [[texture(0)]],
    texture3d<float> tf22_3d [[texture(1)]],
    texture2d_array<float> tf22_stacked [[texture(2)]],
    texture2d<float> tf21_2d [[texture(3)]],
    sampler tf23_sampler5 [[sampler(0)]],
    sampler tf22_sampler5 [[sampler(1)]],
    sampler tf21_sampler5 [[sampler(2)]],
    float3 gl_TessCoord [[position_in_patch]],
    uint gl_PrimitiveID [[patch_id]])
```

- **Patch attributes (`id<MTLFunction>` verified at runtime):** `[[ patch(triangle, 0) ]]` → `patchType = MTLPatchTypeTriangle (1)`, `patchControlPointCount = 0`.
- **Stage inputs:** **No `[[stage_in]]` / control-point input struct!** Only system values:
  - `float3 gl_TessCoord [[position_in_patch]]` (reordered immediately as `float4 _132 = float4(gl_TessCoord.zyx, 1.0);` matching Xenos barycentric convention)
  - `uint gl_PrimitiveID [[patch_id]]` (offset by `_48.vertex0.x`: `float(int(gl_PrimitiveID) + int(_48.vertex0.x))`)
- **Stage outputs (`struct main0_out`):**
  - `float4 out_Texcoord0` .. `out_Texcoord11` (`[[user(locn0)]]..[[user(locn11)]]`)
  - `float4 gl_Position [[position, invariant]]`
  - `float gl_ClipDistance [[clip_distance]] [6]` and `float gl_ClipDistance_0..5 [[user(clip0..5)]]`

### 3.3 Resource Bindings & BDA Vertex Fetch
Recorded in `010_jungle.h3msl` (`binding_count = 12`):

| Kind | Metal Slot | ABI Slot (`XE_*`) | Subtype | SPIR-V `(set, binding)` | Notes |
| --- | --- | --- | --- | --- | --- |
| Buffer | `[[buffer(0)]]` | `1` (`XE_BINDING_FLOAT_VS`) | `XeFloatVS` (`1`) | `(0, 1)` | Uses `c[0..3, 7, 12..22, 128..129, 131, 133..134, 136..137, 233..238, 250..251]` |
| Buffer | `[[buffer(1)]]` | `3` (`XE_BINDING_BOOL_LOOP`) | `XeBoolLoop` (`3`) | `(0, 3)` | Uses `b[0]` |
| Buffer | `[[buffer(2)]]` | `4` (`XE_BINDING_FETCH`) | `XeFetch` (`4`) | `(0, 4)` | Uses `f[32..35]`, `derived[21..23]` |
| Buffer | `[[buffer(3)]]` | `0` (`XE_BINDING_SYSTEM`) | `XeSystem` (`0`) | `(0, 0)` | Uses `ndc_scale`, `ndc_offset`, `vertex0`, `clip_planes[6]` |
| Buffer | `[[buffer(4)]]` | `5` (`XE_BINDING_VERTEX_FETCH`) | `XeVertexFetch` (`5`) | `(0, 5)` | **24 `reinterpret_cast<const device XeWords*>` BDA fetches** (`element[0..23]`: `Color0..2` triangle indices + 3 corners × 7 attributes) |
| Texture | `[[texture(0)]]` | `23` (`tf23`) | `2D` (`0`) | `(1, 23)` | Water displacement / surface texture |
| Texture | `[[texture(1)]]` | `22` (`tf22`) | `3D` (`1`) | `(1, 54)` | 3D volume texture |
| Texture | `[[texture(2)]]` | `22` (`tf22`) | `Stacked` (`3`) | `(1, 118)` | 2D array texture |
| Texture | `[[texture(3)]]` | `21` (`tf21`) | `2D` (`0`) | `(1, 21)` | 2D texture |
| Sampler | `[[sampler(0)]]` | `23` (`tf23`) | `NO_ANISO` (`5`) | `(1, 311)` | `tf23_sampler5` |
| Sampler | `[[sampler(1)]]` | `22` (`tf22`) | `NO_ANISO` (`5`) | `(1, 310)` | `tf22_sampler5` |
| Sampler | `[[sampler(2)]]` | `21` (`tf21`) | `NO_ANISO` (`5`) | `(1, 309)` | `tf21_sampler5` |

### 3.4 Standalone Tessellation PSO Probe (`AMD Radeon Pro 5300M`)
A standalone Metal 3 probe (`probe_1036.mm`) tested creating an actual `MTLRenderPipelineState` for module `1036` (post-`rewrite_msl_bda_structs`) paired with `min_fs` and Metal tessellation pipeline state, and also tested `1178` (`tess_tcs`):

- **`1036` (`MTLRenderPipelineState`):** **`PASS`** (`patchType=1`, `patchControlPointCount=0`, `0` XPC errors, `0` crashes) with:
  - `tessellationPartitionMode = MTLTessellationPartitionModeFractionalEven`
  - `maxTessellationFactor = 16`
  - `tessellationFactorScaleEnabled = NO`
  - `tessellationFactorFormat = MTLTessellationFactorFormatHalf`
  - `tessellationControlPointIndexType = MTLTessellationControlPointIndexTypeNone`
  - `tessellationFactorStepFunction = MTLTessellationFactorStepFunctionPerPatch`
  - `tessellationOutputWindingOrder = MTLWindingClockwise`
- **`1178` (`tess_tcs` `MTLComputePipelineState`):** **`FAIL`** (`Function requires stage_in attributes but no descriptor was set`), and its MSL hardcodes `device MTLQuadTessellationFactorsHalf*` (quad domain) rather than `MTLTriangleTessellationFactorsHalf` (triangle domain).

### 3.5 Cycle 8 Implementation Plan for Metal 3 Hardware Water Tessellation
Because `1036` uses `[[ patch(triangle, 0) ]]` (zero control points; all corner data is fetched via `XeVertexFetch` BDA using `[[patch_id]] + XeSystem.vertex0.x`), Metal 3 hardware water tessellation does **not** need `1177` (`tess_vs`), `1178` (`tess_tcs`), or `INDEX32` float-bits-as-vertex-index abuse:

1. **Compute Factor-Conversion Helper (`helpers_msl.h`):** Add a small native Metal compute kernel (e.g. `water_tess_factors`) that takes the `water_tessellation` factor buffer (`float[3]` per patch, from memexport `1038` or CPU fallback) and `xe_system.tessellation` (`min_level + 1`, `max_level + 1`, `endian`), applies Xenos endian-swap + `+ 1.0f` + clamp (`[min, max]`, max `16.0`), and writes `device MTLTriangleTessellationFactorsHalf*` (`8` bytes/patch: `half edgeTessellationFactor[3]`, `half insideTessellationFactor = min(e0, e1, e2)`).
   - *Verify edge-order mapping in Cycle 8:* Check whether Xenos `(edge0, edge1, edge2)` + `gl_TessCoord.zyx` matches Metal's `MTLTriangleTessellationFactorsHalf.edgeTessellationFactor[0..2]` vs `1178.metal` (`[1, 2, 0]`).
2. **`metal_backend.mm` Pipeline Support:**
   - In `create_graphics_pipeline_internal`, when `state->topology == k_gpu_topology_patch_list` (or `vs->default_function.patchType == MTLPatchTypeTriangle`), configure `rpd` with `MTLTessellationPartitionModeFractionalEven`, `maxTessellationFactor = 16`, `tessellationFactorFormat = MTLTessellationFactorFormatHalf`, `tessellationControlPointIndexType = MTLTessellationControlPointIndexTypeNone`, `tessellationFactorStepFunction = MTLTessellationFactorStepFunctionPerPatch`, `tessellationOutputWindingOrder = MTLWindingClockwise` (matching D3D/Xenos front-face winding).
   - Flip `caps->tessellation = 1u` once draw-path wiring is complete.
3. **`metal_backend.mm` / `vulkan_device_darwin.cpp` Draw Dispatch:**
   - Dispatch `water_tess_factors` compute pass before entering the render pass (or bind the cached/ring `MTLTriangleTessellationFactorsHalf` buffer), call `[render_enc setTessellationFactorBuffer:factorBuf offset:factorOffset instanceStride:0]`, and issue `[render_enc drawPatches:0 patchStart:0 patchCount:index_count patchIndexBuffer:nil patchIndexBufferOffset:0 instanceCount:1 baseInstance:0]` (passing `start_index` via `XeSystem.vertex0.x = base_patch + start_index`, or `patchStart:start_index`).
   - Also check `metal_backend.mm` `rpd.inputPrimitiveTopology` (leave `Unspecified` for patch draws) and `MTLPixelFormat` / `color_exp_bias` compatibility for water's HDR render target.
