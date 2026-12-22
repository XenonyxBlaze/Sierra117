# R3 — `005_intro.map` (*Arrival*) 883-Module MSL 3.0 Sweep & `.h3msl` Pack Validation (Cycle 12)

**Date:** December 19, 2026  
**Host:** macOS (`x86_64`), AMD Radeon Pro 5300M (`MTLCreateSystemDefaultDevice`)  
**Sweep Script:** [`tools/sweep_map_shaders_msl.sh`](../tools/sweep_map_shaders_msl.sh) (`bash tools/sweep_map_shaders_msl.sh --map 005_intro --out build/shader-sweep-005_intro`)  
**Pack Builder:** [`tools/build_msl_shaderpack.py`](../tools/build_msl_shaderpack.py) (`python3 tools/build_msl_shaderpack.py build/shader-sweep-005_intro --out build/shader-sweep-005_intro/005_intro.h3msl --reuse-msl build/shader-sweep-005_intro/msl`)  
**Inputs:**
- Map: `/Users/ibm/projects/halo3/halo-3-macos/local/disc/maps/005_intro.map` (Mission 1: *Arrival* cutscene)
- Executable: `/Users/ibm/projects/halo3/halo-3-macos/local/reference/default.pe` (`14` embedded shader functions)
- Pack builder: `/Users/ibm/projects/halo3/halo-3-macos/build/tools/shaderpack --xenos` (ABI version `5`)
- Translator: `/opt/local/bin/spirv-cross --msl --msl-version 30000`
- Compiler: `MTLDevice.makeLibrary(source:options:)` with `MTLLanguageVersion.version3_0`

---

## 1. SPIR-V Extraction & MSL 3.0 Validation Sweep (`883` Unique Modules)

`shaderpack --xenos` read `005_intro.map` (`215.408 ms`), translated `1,718` unique retail shaders (`vs 275`, `ps 1,443`; execution models `vertex 265`, `tessellation evaluation 1`, `fragment 1,443`, `compute 9`; plus `2` tessellation helpers and `24` rectangle-list geometry shaders) in `116.232 ms` on `8` threads with `0` failures, and deduplicated + optimized (`spirv-opt -O`, `20.52 s`) them into **`883` unique SPIR-V modules** (`47.26 MB -> 35.32 MB`, `25.3%` smaller; `82.5 MB` total pre-dedup SPIR-V).

- **`005_intro.pack` (H3SP v3):** `10,617,141` bytes (`10.62 MB`), `883` modules, `10,285,809`-byte (`10.29 MB`) compressed blob (`3.24 s`), `table_crc32=0x9a3d9ce1`, `xenos_count=1,718`, `tex_count=6,312`, `el_count=1,217`, `def_count=8,016`, `stream_count=58`, `tess_vs=857`, `tess_tcs=858`, `rect_count=24`.
- **SPIRV-Cross (`--msl --msl-version 30000`, `8` parallel workers):** **`859 / 883` passed**, **`24 / 883` failed** (`14.68 s`).
- **`MTLDevice.makeLibrary` (`MTLLanguageVersion.version3_0`, AMD Radeon Pro 5300M):** **`859 / 859` emitted modules passed**, **`0` failed** (`89.77 s`).
- **Unexpected (non-Geometry) failures:** **`0`**.

### Breakdown by SPIR-V Execution Model / Stage

| SPIR-V `OpExecutionModel` | MSL Entry Kind | Total Modules | `spirv-cross` PASS | `spirv-cross` FAIL | `MTLDevice.makeLibrary` PASS | `MTLDevice.makeLibrary` FAIL | Notes |
| --- | --- | ---: | ---: | ---: | ---: | ---: | --- |
| `Vertex` (`0`) | `vertex` | 136 | 136 | 0 | 136 | 0 | `135` retail VS + `1` `tess_vs` helper (`857`) |
| `Fragment` (`4`) | `fragment` | 712 | 712 | 0 | 712 | 0 | All retail PS modules |
| `GLCompute` (`5`) | `kernel` | 9 | 9 | 0 | 9 | 0 | Memexport-only retail VS shaders |
| `TessellationControl` (`1`) | `kernel` | 1 | 1 | 0 | 1 | 0 | `tess_tcs` helper (`858`) |
| `TessellationEvaluation` (`2`) | `vertex` (`[[patch]]`) | 1 | 1 | 0 | 1 | 0 | `shaders\water` (`784`) |
| `Geometry` (`3`) | *(unsupported)* | 24 | 0 | 24 | — | — | `rect_gs` (`859..882`) for `D3DPT_RECTLIST` |
| **Total** | | **883** | **859** | **24** | **859** | **0** | **`100%` of non-Geometry modules pass** |

### Skipped `rect_gs` Geometry Shaders (`24 / 883`)

All `24` failures are the `rect_gs` helper modules (`859..882`, `OpExecutionModel Geometry`), which fail in `spirv-cross` with:
```text
SPIRV-Cross threw an exception: MSL cannot emit arrays-of-arrays in input and output variables.
```
As on `mainmenu.map` and `010_jungle.map`, Metal has no Geometry Shader stage and `D3DPT_RECTLIST` expansion is handled in CPU/VS helpers.

---

## 2. Companion `005_intro.h3msl` Binary Pack Metrics

Built and verified via `tools/build_msl_shaderpack.py`:

| Metric | Value | Notes |
| --- | --- | --- |
| Output path | `build/shader-sweep-005_intro/005_intro.h3msl` | Git-ignored output directory |
| Format / ABI | Magic `'H3MS'` (`0x534d3348`), version `1`, ABI `v5` | `table_crc32=0x94e1d3a8`, `pack_table_crc32=0x9a3d9ce1` |
| Modules | `883` total (`859` translated, `24` skipped) | Skipped slots: `859..882` (`geometry`) |
| Total `.h3msl` size | `6,075,632` bytes (`6.08 MB`) | `blob_offset=111,168` |
| Uncompressed MSL size | `29,745,370` bytes (`29.75 MB`) | `5,964,464` bytes (`5.96 MB`) zlib blob |
| Total bindings | `10,356` | `3,186` buffers, `3,664` textures, `3,506` samplers |
| Max per-module resources | `5` buffers (mod `460`), `16` textures & `14` samplers (mod `159`) | Within Metal discrete resource limits |
| `XeWords*` / BDA modules (`H3MSL_MOD_FLAG_USES_BDA`) | `144` total | `133` `vertex`, `9` `compute`, `1` `tess_eval` (`784`), `1` `fragment` (`741`) |
| Alpha-test `function_constant(0)` (`H3MSL_MOD_FLAG_ALPHA_TEST_FC0`) | `712` total | `712 / 712` `fragment` modules |

### Notable Module Observations
- **Tessellation modules:** `tess_vs` (`857`, `vertex`, `1,019` B MSL, `1` binding), `tess_tcs` (`858`, `tess_control`, `1,285` B MSL, `2` bindings: `spvIndirectParams` + `spvTessLevel`), and `shaders\water` (`784`, `tess_eval`, `128,775` B MSL, `12` bindings: `5` buffers, `4` textures, `3` samplers, `flags=0x5` with `USES_BDA`).
- **Fragment memexport BDA (`741`):** Module `741` (`rasterizer\shaders\screenshot_memexport`, stream `c5`) is the sole `fragment` module carrying `H3MSL_MOD_FLAG_USES_BDA` (`flags=0x7`), writing via `device XeWords*` from `XeSystem.memexport[i].zw`.
- **Peak resource shaders:** Vertex module `460` (`shaders\cortana`) binds `5` buffers, `1` texture, and `1` sampler (`7` total bindings); fragment module `159` (`shaders\shader_templates\_0_2_0_1_1_2_1_0_0_1`) binds `4` buffers, `16` textures, and `14` samplers (`34` total bindings).

---

## 3. Runtime Loader & Bridge Verification

1. **Standard bridge test (`bash tests/run_msl_bridge_test.sh`):** **PASS** (`mainmenu.h3msl` VS `502` + PS `237`, `010_jungle.h3msl` tessellation `1036`).
2. **Full `005_intro.h3msl` `shader_pack_msl` + `shader_pack_msl_bridge` load check:** Compiled an ephemeral C++17 harness against [`port/shaders/shader_pack_msl.cpp`](../port/shaders/shader_pack_msl.cpp) and [`port/shaders/shader_pack_msl_bridge.cpp`](../port/shaders/shader_pack_msl_bridge.cpp) (`-std=c++17 -Wall -Wextra -Werror -fno-exceptions -fno-rtti -fno-threadsafe-statics -lz`) and opened `005_intro.h3msl` via `HALO3_SHADER_PACK_MSL` + `shader_pack_msl_bridge_try_env()`:
   - **PASS:** Validated header counts (`883` modules, `859` translated, `24` skipped, ABI `v5`), inflated and verified all `859 / 859` translated modules (`#include <metal_stdlib>`, `main0`, NUL termination, `10,356` bindings, `712` alpha-test modules, stages `vs=136 fs=712 cs=9 tcs=1 tes=1`), verified cached pointer stability on repeat `shader_pack_msl_bridge_get_module` lookups, and verified clean failure/zeroed outputs on all `24` skipped `rect_gs` modules (`859..882`) plus out-of-range index `883`.
