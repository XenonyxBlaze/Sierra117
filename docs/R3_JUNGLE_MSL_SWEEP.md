# R3 — `010_jungle.map` 1,203-Module MSL 3.0 Sweep Results

**Date:** December 18, 2026  
**Host:** macOS (`x86_64`), AMD Radeon Pro 5300M (`MTLCreateSystemDefaultDevice`)  
**Sweep Script:** [`tools/sweep_map_shaders_msl.sh`](../tools/sweep_map_shaders_msl.sh) (`./tools/sweep_map_shaders_msl.sh --map 010_jungle`)  
**Inputs:**
- Map: `/Users/ibm/projects/halo3/halo-3-macos/local/disc/maps/010_jungle.map`
- Executable: `/Users/ibm/projects/halo3/halo-3-macos/local/reference/default.pe` (`14` embedded shader functions)
- Pack builder: `/Users/ibm/projects/halo3/halo-3-macos/build/tools/shaderpack --xenos` (ABI version `5`)
- Translator: `/opt/local/bin/spirv-cross --msl --msl-version 30000`
- Compiler: `MTLDevice.makeLibrary(source:options:)` with `MTLLanguageVersion.version3_0`

---

## 1. Sweep Pass / Fail Counts (All 1,203 Unique Modules)

`shaderpack --xenos` extracted `2,678` unique retail shaders (`vs 275`, `ps 2,403`) from `010_jungle.map` + `default.pe` (`318.86ms` on 8 threads, `0` failed) and deduplicated + optimized (`spirv-opt -O`, `42.58s`) them into **`1,203` unique SPIR-V modules** (`73.12 MB -> 53.57 MB`, `26.7%` smaller; `16.08 MB` v3 pack).

- **SPIRV-Cross (`--msl --msl-version 30000`, 8 parallel workers):** **`1,179 / 1,203` passed**, **`24 / 1,203` failed** (`10.82s`)
- **`MTLDevice.makeLibrary` (`MTLLanguageVersion.version3_0`, AMD Radeon Pro 5300M):** **`1,179 / 1,179` emitted modules passed**, **`0` failed** (`129.47s`)
- **Unexpected (non-Geometry) failures:** **`0`**

### Breakdown by SPIR-V Execution Model / Stage

| SPIR-V `OpExecutionModel` | MSL Entry Kind | Total Modules | `spirv-cross` PASS | `spirv-cross` FAIL | `MTLDevice.makeLibrary` PASS | `MTLDevice.makeLibrary` FAIL | Notes |
| --- | --- | ---: | ---: | ---: | ---: | ---: | --- |
| `Vertex` (`0`) | `vertex` | 136 | 136 | 0 | 136 | 0 | `135` retail VS + `1` `tess_vs` helper (`1177`) |
| `Fragment` (`4`) | `fragment` | 1,032 | 1,032 | 0 | 1,032 | 0 | All retail PS modules |
| `GLCompute` (`5`) | `kernel` | 9 | 9 | 0 | 9 | 0 | Memexport-only retail VS shaders |
| `TessellationControl` (`1`) | `kernel` | 1 | 1 | 0 | 1 | 0 | `tess_tcs` helper (`1178`) |
| `TessellationEvaluation` (`2`) | `vertex` (`[[patch]]`) | 1 | 1 | 0 | 1 | 0 | Water tessellation shader (`1036`, `[[ patch(triangle, 0) ]]`) |
| `Geometry` (`3`) | *(unsupported)* | 24 | 0 | 24 | — | — | `rect_gs` (`1179..1202`) for `D3DPT_RECTLIST` |
| **Total** | | **1,203** | **1,179** | **24** | **1,179** | **0** | **`100%` of non-Geometry modules pass** |

### Geometry Shader Exclusion (`24 / 1,203`)
All `24` failures are the `rect_gs` helper modules (`1179..1202`, `OpExecutionModel Geometry`), which fail in `spirv-cross` with:
```text
SPIRV-Cross threw an exception: MSL cannot emit arrays-of-arrays in input and output variables.
```
Metal has no Geometry Shader stage; `D3DPT_RECTLIST` quad expansion is handled on CPU/VS via `metal_rect_expand.h` rather than via SPIR-V geometry shaders.

---

## 2. Companion `.h3msl` Build & Follow-Up Observation

Building the companion `.h3msl` pack with `tools/build_msl_shaderpack.py` from the `010_jungle` sweep outputs produced:
- `010_jungle.h3msl`: `1,203` modules (`1,179` translated, `24` skipped), `15,971` bindings
- Sizes: `45,026,859` bytes (`45.03 MB`) uncompressed MSL -> `9,004,717` bytes (`9.00 MB`) zlib blob, `9,171,045` bytes (`9.17 MB`) total pack (`table_crc32=0xbf85268a`, `pack_table_crc32=0xc236f42d`)
- **`TessellationEvaluation` (`1036`) note:** Module `1036` compiles to MSL with a patch attribute prefix (`[[ patch(triangle, 0) ]] vertex main0_out main0(...)`). Because `tools/build_msl_shaderpack.py`'s `SIG_RE` currently anchors on `^(vertex|fragment|kernel)`, `1036` recorded `binding_count = 0` in the `.h3msl` binding table instead of its 5 uniform buffers, 4 textures, and 3 samplers. Updating `SIG_RE` to allow an optional `[[ ... ]]` prefix will capture `TessellationEvaluation` bindings when water tessellation is wired up.
