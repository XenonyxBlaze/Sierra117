# R3 — `mainmenu.map` 602-Module MSL 3.0 Sweep & Binding Audit

**Date:** December 18, 2026  
**Host:** macOS (`x86_64`), AMD Radeon Pro 5300M (`MTLCreateSystemDefaultDevice`)  
**Sweep Script:** [`tools/sweep_map_shaders_msl.sh`](../tools/sweep_map_shaders_msl.sh)  
**Inputs:**
- Map: `/Users/ibm/projects/halo3/halo-3-macos/local/disc/maps/mainmenu.map`
- Executable: `/Users/ibm/projects/halo3/halo-3-macos/local/reference/default.pe` (`14` embedded shader functions)
- Pack builder: `/Users/ibm/projects/halo3/halo-3-macos/build/tools/shaderpack --xenos` (ABI version `5`)
- Translator: `/opt/local/bin/spirv-cross --msl --msl-version 30000`
- Compiler: `MTLDevice.makeLibrary(source:options:)` with `MTLLanguageVersion.version3_0`

---

## 1. Sweep Pass / Fail Counts (All 602 Unique Modules)

`shaderpack --xenos` extracted `1,115` unique retail shaders (`vs 186`, `ps 929`) from `mainmenu.map` + `default.pe` and deduplicated + optimized (`spirv-opt -O`) them into **`602` unique SPIR-V modules** (`22.84 MB` unique SPIR-V, `6.87 MB` v3 pack).

- **SPIRV-Cross (`--msl --msl-version 30000`, 8 parallel workers):** **`583 / 602` passed**, **`19 / 602` failed** (`4.78s`)
- **`MTLDevice.makeLibrary` (`MTLLanguageVersion.version3_0`, AMD Radeon Pro 5300M):** **`583 / 583` emitted modules passed**, **`0` failed** (`45.14s`)
- **Unexpected (non-Geometry) failures:** **`0`**

### Breakdown by SPIR-V Execution Model / Stage

| SPIR-V `OpExecutionModel` | MSL Entry Kind | Total Modules | `spirv-cross` PASS | `spirv-cross` FAIL | `MTLDevice.makeLibrary` PASS | `MTLDevice.makeLibrary` FAIL | Notes |
| --- | --- | ---: | ---: | ---: | ---: | ---: | --- |
| `Vertex` (`0`) | `vertex` | 81 | 81 | 0 | 81 | 0 | `80` retail VS + `1` `tess_vs` helper (`581`) |
| `Fragment` (`4`) | `fragment` | 493 | 493 | 0 | 493 | 0 | All retail PS modules |
| `GLCompute` (`5`) | `kernel` | 8 | 8 | 0 | 8 | 0 | Memexport-only retail VS shaders |
| `TessellationControl` (`1`) | `kernel` | 1 | 1 | 0 | 1 | 0 | `tess_tcs` helper (`582`) |
| `Geometry` (`3`) | *(unsupported)* | 19 | 0 | 19 | — | — | `rect_gs` (`583..601`) for `D3DPT_RECTLIST` |
| **Total** | | **602** | **583** | **19** | **583** | **0** | **`100%` of non-Geometry modules pass** |

### Geometry Shader Exclusion (`19 / 602`)
All `19` failures are the `rect_gs` helper modules (`583..601`, `OpExecutionModel Geometry`), which fail in `spirv-cross` with:
```text
SPIRV-Cross threw an exception: MSL cannot emit arrays-of-arrays in input and output variables.
```
Metal has no Geometry Shader stage; as documented in [`docs/R3_SHADER_PIPELINE_RESULTS.md`](R3_SHADER_PIPELINE_RESULTS.md), `D3DPT_RECTLIST` quad expansion is handled on CPU/VS rather than via SPIR-V geometry shaders.

---

## 2. Sample `.metal` Inspections (VS & PS)

### Sample Vertex Shader (`502.metal` — `rasterizer\shaders\decorator_default`, richest VS)
`502.metal` is the only retail vertex shader in `mainmenu.map` that exercises all 5 `set 0` uniform buffers plus a vertex texture fetch (`tf20`):
```metal
vertex main0_out main0(
    constant XeFloatVS& _27 [[buffer(0)]],
    constant XeBoolLoop& _34 [[buffer(1)]],
    constant XeFetch& _41 [[buffer(2)]],
    constant XeSystem& _48 [[buffer(3)]],
    constant XeVertexFetch& _54 [[buffer(4)]],
    texture2d<float> tf20_2d [[texture(0)]],
    sampler tf20_sampler3 [[sampler(0)]],
    uint gl_VertexIndex [[vertex_id]])
```
Key observations:
- **Buffer compaction:** SPIRV-Cross assigns `[[buffer(0..K-1)]]` sequentially in SPIR-V variable declaration order, omitting unused UBOs. For example, in `1.metal` (`shaders\halogram`, where `XeBoolLoop` and `XeFetch` are unused), `XeSystem` drops from `[[buffer(3)]]` to `[[buffer(1)]]` and `XeVertexFetch` drops from `[[buffer(4)]]` to `[[buffer(2)]]`:
  ```metal
  vertex main0_out main0(constant XeFloatVS& _27 [[buffer(0)]], constant XeSystem& _48 [[buffer(1)]], constant XeVertexFetch& _54 [[buffer(2)]], uint gl_VertexIndex [[vertex_id]])
  ```
- **Vertex fetch BDA (`XeWords`):** `const device XeWords* _133 = reinterpret_cast<const device XeWords*>(as_type<ulong>(uint2(_54.stream[_110].xy)));` — vertex stream addresses are passed as 64-bit GPU addresses inside `XeVertexFetch.stream[i].xy` (`MTLBuffer.gpuAddress`, requiring `useResource` residency).
- **Stage outputs (`main0_out`):** `out_TexcoordN [[user(locnN)]]`, `gl_Position [[position, invariant]]`, `gl_ClipDistance [[clip_distance]] [6]`.

### Sample Pixel Shader (`237.metal` — `shaders\shader_templates\_3_2_0_1_1_2_7_0_0_1`, richest PS)
```metal
fragment main0_out main0(
    main0_in in [[stage_in]],
    constant XeFloatPS& _23 [[buffer(0)]],
    constant XeBoolLoop& _30 [[buffer(1)]],
    constant XeFetch& _37 [[buffer(2)]],
    constant XeSystem& _44 [[buffer(3)]],
    texture3d<float> tf13_3d [[texture(0)]],
    texture2d_array<float> tf13_stacked [[texture(1)]],
    texture3d<float> tf12_3d [[texture(2)]],
    texture2d_array<float> tf12_stacked [[texture(3)]],
    texture2d<float> tf4_2d [[texture(4)]],
    /* ... tf5_2d..tf10_2d, tf8_2d, tf14_2d, tf9_2d, tf7_2d ... */
    texturecube<float> tf1_cube [[texture(15)]],
    texturecube<float> tf2_cube [[texture(16)]],
    sampler tf13_sampler0 [[sampler(0)]],
    sampler tf12_sampler0 [[sampler(1)]],
    /* ... tf4_sampler0..tf7_sampler0 ... */
    sampler tf1_sampler5 [[sampler(13)]],
    sampler tf2_sampler5 [[sampler(14)]],
    float4 gl_FragCoord [[position]],
    bool gl_FrontFacing [[front_facing]],
    float2 gl_PointCoord [[point_coord]])
```
Key observations:
- **Alpha-test function constant:** All `493 / 493` fragment shaders declare `constant bool alpha_test_enable_tmp [[function_constant(0)]];` (default `false`), allowing PSO specialization via `MTLFunctionConstantValues`.
- **Simpler PS (`0.metal`, `shaders\shader`):** Unused `XeBoolLoop` is omitted, shifting `XeFetch` to `[[buffer(1)]]` and `XeSystem` to `[[buffer(2)]]`.

---

## 3. SPIR-V ABI v5 → MSL 3.0 Binding Mapping Audit

Under `spirv-cross --msl --msl-version 30000` (without `--msl-decoration-binding` or `--msl-argument-buffers`), SPIRV-Cross assigns discrete Metal resource indices sequentially starting at `0` per module, in SPIR-V `OpVariable` declaration order, **skipping unused bindings**.

### `set 0` Uniform Buffers (`[[buffer(N)]]`)

| SPIR-V Binding (`xenos_spirv_abi.h`) | MSL Struct | Size (bytes) | Stages Using | Observed MSL `[[buffer(N)]]` Range |
| --- | --- | ---: | --- | --- |
| `set 0, binding 1` (`XE_BINDING_FLOAT_VS`) | `XeFloatVS` (`float4 c[256]`) | 4,096 | `vertex` (71), `kernel` (8) | `[[buffer(0)]]` (always first when present) |
| `set 0, binding 2` (`XE_BINDING_FLOAT_PS`) | `XeFloatPS` (`float4 c[256]`) | 4,096 | `fragment` (482) | `[[buffer(0)]]` (always first when present) |
| `set 0, binding 3` (`XE_BINDING_BOOL_LOOP`) | `XeBoolLoop` (`b[2], i[8]`) | 160 | `vertex` (15), `fragment` (380), `kernel` (1) | `[[buffer(0..1)]]` |
| `set 0, binding 4` (`XE_BINDING_FETCH`) | `XeFetch` (`f[48], derived[32]`) | 1,280 | `vertex` (1), `fragment` (480), `kernel` (1) | `[[buffer(0..2)]]` |
| `set 0, binding 0` (`XE_BINDING_SYSTEM`) | `XeSystem` | 288 | `vertex` (81), `fragment` (493), `kernel` (8) | `[[buffer(0..3)]]` |
| `set 0, binding 5` (`XE_BINDING_VERTEX_FETCH`) | `XeVertexFetch` | 1,792 | `vertex` (78), `kernel` (6) | `[[buffer(1..4)]]` |
| *(TCS helper `582` only)* | `MTLQuadTessellationFactorsHalf*` / `uint*` | — | `kernel` (`tess_tcs`) | `[[buffer(26)]]` (`spvTessLevel`), `[[buffer(29)]]` (`spvIndirectParams`) |

Observed unique buffer binding signatures across all `583` modules:
- **`fragment` (493):** `7` patterns — `(FloatPS,BoolLoop,Fetch,System)` (`373`), `(FloatPS,Fetch,System)` (`100`), `(Fetch,System)` (`7`), `(FloatPS,BoolLoop,System)` (`6`), `(FloatPS,System)` (`3`), `(System)` (`3`), `(BoolLoop,System)` (`1`).
- **`vertex` (81):** `5` patterns — `(FloatVS,System,VertexFetch)` (`56`), `(FloatVS,BoolLoop,System,VertexFetch)` (`14`), `(System,VertexFetch)` (`7`), `(System)` (`3`), `(FloatVS,BoolLoop,Fetch,System,VertexFetch)` (`1`).
- **`kernel` (9):** `4` patterns — `(FloatVS,System,VertexFetch)` (`5`), `(FloatVS,System)` (`2`), `(FloatVS,BoolLoop,Fetch,System,VertexFetch)` (`1`), plus `tess_tcs` (`uint* [[buffer(29)]]`, `MTLQuadTessellationFactorsHalf* [[buffer(26)]]`).

### `set 1` Textures & Samplers (`[[texture(N)]]`, `[[sampler(N)]]`)

| SPIR-V Binding (`xenos_spirv_abi.h`) | MSL Naming Pattern | Metal Type | Max Observed Index (`mainmenu.map`) |
| --- | --- | --- | --- |
| `set 1, binding 0 + n` (`XE_BINDING_TEX_2D`) | `tf{n}_2d` | `texture2d<float>` | `[[texture(0..16)]]` (17 textures in `237.metal`) |
| `set 1, binding 32 + n` (`XE_BINDING_TEX_3D`) | `tf{n}_3d` | `texture3d<float>` | Included in `[[texture(0..16)]]` |
| `set 1, binding 64 + n` (`XE_BINDING_TEX_CUBE`) | `tf{n}_cube` | `texturecube<float>` | Included in `[[texture(0..16)]]` |
| `set 1, binding 96 + n` (`XE_BINDING_TEX_STACKED`) | `tf{n}_stacked` | `texture2d_array<float>` | Included in `[[texture(0..16)]]` |
| `set 1, binding 128 + 32*v + n` (`XE_BINDING_SAMPLER`) | `tf{n}_sampler{v}` | `sampler` | `[[sampler(0..14)]]` (15 samplers in `237.metal`) |

### Backend Binding Implications
1. **Why `--msl-decoration-binding` is NOT viable for `set 1`:** `XE_BINDING_SAMPLER` spans SPIR-V bindings `128..319`, which exceeds Metal's discrete sampler table limit (`16` samplers per stage). Default SPIRV-Cross compaction keeps all `mainmenu.map` modules within `<= 5` buffers, `<= 17` textures, and `<= 15` samplers.
2. **Per-module binding remapping:** Because `[[buffer(N)]]`, `[[texture(N)]]`, and `[[sampler(N)]]` indices are compacted per module (e.g. `XeSystem` moves across `buffer(0..3)`), the Metal backend needs per-module binding maps (either persisted in the `.h3msl` pack metadata or parsed from the MSL signature / `MTLRenderPipelineReflection`) mapping each MSL slot back to its `xenos_spirv_abi.h` resource (`XE_BINDING_*`, fetch constant `n`, dimension, sampler variant `v`).
3. **Device-address (`BDA`) resources:** `87` modules (`78` retail VS + `1` `tess_vs` + `8` compute) cast `uint2` addresses in `XeVertexFetch.stream[i].xy` or `XeSystem.memexport[i].zw` to `device XeWords*` via `as_type<ulong>`. `metal_backend.mm` must call `useResource` on active vertex/memexport `MTLBuffer`s for encoder residency.
