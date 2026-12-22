# R3 — Campaign Maps Batch 1 (`030_outskirts`, `040_voi`, `050_floodvoi`, `070_waste`) MSL 3.0 Shader Sweeps & `.h3msl` Packs (Cycle 14)

**Date:** December 19, 2026  
**Worktree / Branch:** `worktrees/maps-campaign-1` (`feat/maps-campaign-1`)  
**Host:** macOS (`x86_64`), `AMD Radeon Pro 5300M` (`MTLCreateSystemDefaultDevice`, `MTLLanguageVersion.version3_0`)  
**Sweep Script:** [`tools/sweep_map_shaders_msl.sh`](../tools/sweep_map_shaders_msl.sh) (`JOBS=4`)  
**Pack Builder:** [`tools/build_msl_shaderpack.py`](../tools/build_msl_shaderpack.py) (`--reuse-msl`)  
**Shared Inputs:**
- Maps dir: `/Users/ibm/projects/halo3/halo-3-macos/local/disc/maps/`
- Executable: `/Users/ibm/projects/halo3/halo-3-macos/local/reference/default.pe` (`19,496,960` bytes, `14` embedded shader functions)
- Xenos SPIR-V Packer: `/Users/ibm/projects/halo3/halo-3-macos/build/tools/shaderpack --xenos` (ABI version `5`)
- Translator: `/opt/local/bin/spirv-cross --msl --msl-version 30000`
- Compiler: `MTLDevice.makeLibrary(source:options:)` (`MTLLanguageVersion.version3_0`)

---

## 1. Batch Summary Table

All four Batch 1 campaign maps achieved **`0` unexpected (`non-Geometry`) failures** across both `spirv-cross` MSL 3.0 translation and `MTLDevice.makeLibrary` compilation (**`5,376 / 5,376`** non-Geometry modules passed across the batch; all `93` failures are unsupported `rect_gs` `OpExecutionModel Geometry` helpers).

| Map | Retail Shaders (`vs` / `ps`) | Unique SPIR-V Modules | Stage Breakdown (`VS` / `FS` / `CS` / `TCS` / `TES` / `GS skipped`) | `MTLDevice.makeLibrary` Pass / Fail (Unexpected) | `XeWords` / BDA Modules | `.pack` Size (bytes / MB) | `.h3msl` Size (bytes / MB) | `.h3msl` Bindings |
| --- | ---: | ---: | --- | --- | ---: | ---: | ---: | ---: |
| `030_outskirts` | `3,057` (`276` / `2,781`) | `1,275` | `137` / `1,103` / `9` / `1` / `1` / `24` | `1,251` / `0` (`0`) | `145` | `17,206,478` (`17.21 MB`) | `9,790,144` (`9.79 MB`) | `16,871` |
| `040_voi` | `3,385` (`273` / `3,112`) | `1,374` | `136` / `1,206` / `8` / `1` / `0` / `23` | `1,351` / `0` (`0`) | `142` | `18,540,611` (`18.54 MB`) | `10,544,428` (`10.54 MB`) | `18,538` |
| `050_floodvoi` | `3,558` (`276` / `3,282`) | `1,450` | `137` / `1,278` / `9` / `1` / `1` / `24` | `1,426` / `0` (`0`) | `145` | `19,621,632` (`19.62 MB`) | `11,132,382` (`11.13 MB`) | `19,907` |
| `070_waste` | `3,305` (`282` / `3,023`) | `1,370` | `115` / `1,224` / `8` / `1` / `0` / `22` | `1,348` / `0` (`0`) | `121` | `18,096,733` (`18.10 MB`) | `10,297,342` (`10.30 MB`) | `18,748` |

### Shared Geometry Shader Exclusion (`rect_gs`)
Across all four maps, every `spirv-cross` failure is an `OpExecutionModel Geometry` `rect_gs` helper module failing with:
```text
SPIRV-Cross threw an exception: MSL cannot emit arrays-of-arrays in input and output variables.
```
Metal does not support Geometry Shaders; `D3DPT_RECTLIST` expansion is handled on the vertex path.

---

## 2. Per-Map Details

### 2.1 `030_outskirts` (`030_outskirts.map`, `362,065,920` bytes)

- **Commands:**
  ```bash
  cd /Users/ibm/projects/halo3/halo-3-macos
  JOBS=4 bash tools/sweep_map_shaders_msl.sh --map "030_outskirts" --out "build/shader-sweep-030_outskirts"
  python3 tools/build_msl_shaderpack.py "build/shader-sweep-030_outskirts" --reuse-msl "build/shader-sweep-030_outskirts/msl" --out "build/shader-sweep-030_outskirts/030_outskirts.h3msl"
  ```
- **Extraction & Optimization (`shaderpack --xenos`):**
  - Map read: `488.247 ms`; translated **`3,057`** unique retail shaders (`vs 276`, `ps 2,781`; execution models `vertex 266`, `tessellation evaluation 1`, `fragment 2,781`, `compute 9`; `+ 2` tessellation helpers, `24` rectangle-list geometry shaders) in `370.634 ms` on `4` threads (`0` failed).
  - `spirv-opt -O`: **`1,275`** unique modules, `78.37 MB -> 57.19 MB` (`27.0%` smaller) in `1m3.03s` on `4` threads (`163.9 MB` total pre-dedup SPIR-V).
- **MSL 3.0 Sweep (`spirv-cross` `25.90s`, `MTLDevice.makeLibrary` `140.51s`):**

| SPIR-V `OpExecutionModel` | MSL Entry Kind | Total Modules | `spirv-cross` PASS | `spirv-cross` FAIL | `MTLDevice.makeLibrary` PASS | `MTLDevice.makeLibrary` FAIL | Notes |
| --- | --- | ---: | ---: | ---: | ---: | ---: | --- |
| `Vertex` (`0`) | `vertex` | 137 | 137 | 0 | 137 | 0 | `136` retail VS + `tess_vs` (`1249`) |
| `Fragment` (`4`) | `fragment` | 1,103 | 1,103 | 0 | 1,103 | 0 | All `1,103` carry `[[function_constant(0)]]` |
| `GLCompute` (`5`) | `kernel` | 9 | 9 | 0 | 9 | 0 | Modules `996, 998, 1014, 1015, 1035, 1036, 1040, 1059, 1210` |
| `TessellationControl` (`1`) | `kernel` | 1 | 1 | 0 | 1 | 0 | `tess_tcs` (`1250`) |
| `TessellationEvaluation` (`2`) | `vertex` (`[[patch]]`) | 1 | 1 | 0 | 1 | 0 | Module `1208` (`128,775` B MSL, `12` bindings, `USES_BDA`) |
| `Geometry` (`3`) | *(skipped)* | 24 | 0 | 24 | — | — | `rect_gs` (`1251..1274`) |
| **Total** | | **1,275** | **1,251** | **24** | **1,251** | **0** | **`0` unexpected failures** |

- **`.pack` Artifact (`build/shader-sweep-030_outskirts/030_outskirts.pack`):**
  - `H3SP` v3, ABI `v5`, **`17,206,478` bytes** (`17.21 MB`), `header_size=104`, `blob_offset=608,204`, compressed SPIR-V blob **`16,598,274` bytes** (`16.60 MB`, `7.05s`), `table_crc32=0xba4c1160`.
  - Tables: `xenos_count=3,057`, `tex_count=12,432`, `el_count=1,221`, `def_count=15,880`, `stream_count=58`, `str_size=21,444`, `tess_vs=1249`, `tess_tcs=1250`, `rect_count=24`.
- **`.h3msl` Artifact (`build/shader-sweep-030_outskirts/030_outskirts.h3msl`):**
  - `H3MS` v1, ABI `v5`, **`9,790,144` bytes** (`9.79 MB`), `header_size=64`, `module_offset=64`, `binding_offset=40,864`, `blob_offset=175,832`.
  - Uncompressed MSL **`47,986,475` bytes** (`47.99 MB`) -> zlib blob **`9,614,312` bytes** (`9.61 MB`); `table_crc32=0x851c0bbf`, `pack_table_crc32=0xba4c1160`.
  - **`16,871` bindings** (`4,731` buffer, `6,207` texture, `5,933` sampler); max per-module: `5` buffers (mod `359`), `17` textures / `15` samplers / `36` total bindings (mod `172`).
  - `XeWords` / BDA (`MOD_FLAG_USES_BDA`): **`145`** modules (`134` `vertex`, `9` `compute`, `1` `tess_eval` (`1208`), `1` `fragment` (`1074`, `7` bindings, `14,063` B MSL)).
  - `MOD_FLAG_ALPHA_TEST_FC0`: **`1,103`** modules (`1,103 / 1,103` `fragment`).

---

### 2.2 `040_voi` (`040_voi.map`, `403,927,040` bytes)

- **Commands:**
  ```bash
  cd /Users/ibm/projects/halo3/halo-3-macos
  JOBS=4 bash tools/sweep_map_shaders_msl.sh --map "040_voi" --out "build/shader-sweep-040_voi"
  python3 tools/build_msl_shaderpack.py "build/shader-sweep-040_voi" --reuse-msl "build/shader-sweep-040_voi/msl" --out "build/shader-sweep-040_voi/040_voi.h3msl"
  ```
- **Extraction & Optimization (`shaderpack --xenos`):**
  - Map read: `483.049 ms`; translated **`3,385`** unique retail shaders (`vs 273`, `ps 3,112`; execution models `vertex 265`, `tessellation evaluation 0`, `fragment 3,112`, `compute 8`; `+ 2` tessellation helpers, `23` rectangle-list geometry shaders) in `398.696 ms` on `4` threads (`0` failed).
  - `spirv-opt -O`: **`1,374`** unique modules, `84.63 MB -> 61.55 MB` (`27.3%` smaller) in `56.64s` on `4` threads (`179.2 MB` total pre-dedup SPIR-V).
- **MSL 3.0 Sweep (`spirv-cross` `25.38s`, `MTLDevice.makeLibrary` `164.02s`):**

| SPIR-V `OpExecutionModel` | MSL Entry Kind | Total Modules | `spirv-cross` PASS | `spirv-cross` FAIL | `MTLDevice.makeLibrary` PASS | `MTLDevice.makeLibrary` FAIL | Notes |
| --- | --- | ---: | ---: | ---: | ---: | ---: | --- |
| `Vertex` (`0`) | `vertex` | 136 | 136 | 0 | 136 | 0 | `135` retail VS + `tess_vs` (`1349`) |
| `Fragment` (`4`) | `fragment` | 1,206 | 1,206 | 0 | 1,206 | 0 | All `1,206` carry `[[function_constant(0)]]` |
| `GLCompute` (`5`) | `kernel` | 8 | 8 | 0 | 8 | 0 | Modules `1090, 1092, 1108, 1109, 1129, 1130, 1134, 1153` |
| `TessellationControl` (`1`) | `kernel` | 1 | 1 | 0 | 1 | 0 | `tess_tcs` (`1350`) |
| `TessellationEvaluation` (`2`) | `vertex` (`[[patch]]`) | 0 | 0 | 0 | 0 | 0 | None in `040_voi.map` |
| `Geometry` (`3`) | *(skipped)* | 23 | 0 | 23 | — | — | `rect_gs` (`1351..1373`) |
| **Total** | | **1,374** | **1,351** | **23** | **1,351** | **0** | **`0` unexpected failures** |

- **`.pack` Artifact (`build/shader-sweep-040_voi/040_voi.pack`):**
  - `H3SP` v3, ABI `v5`, **`18,540,611` bytes** (`18.54 MB`), `header_size=104`, `blob_offset=668,784`, compressed SPIR-V blob **`17,871,827` bytes** (`17.87 MB`, `6.89s`), `table_crc32=0x1c0bd861`.
  - Tables: `xenos_count=3,385`, `tex_count=13,891`, `el_count=1,180`, `def_count=17,408`, `stream_count=56`, `str_size=23,752`, `tess_vs=1349`, `tess_tcs=1350`, `rect_count=23`.
- **`.h3msl` Artifact (`build/shader-sweep-040_voi/040_voi.h3msl`):**
  - `H3MS` v1, ABI `v5`, **`10,544,428` bytes** (`10.54 MB`), `header_size=64`, `module_offset=64`, `binding_offset=44,032`, `blob_offset=192,336`.
  - Uncompressed MSL **`51,555,934` bytes** (`51.56 MB`) -> zlib blob **`10,352,092` bytes** (`10.35 MB`); `table_crc32=0x83108c5c`, `pack_table_crc32=0x1c0bd861`.
  - **`18,538` bindings** (`5,118` buffer, `6,860` texture, `6,560` sampler); max per-module: `5` buffers (mod `476`), `17` textures / `15` samplers / `36` total bindings (mod `669`).
  - `XeWords` / BDA (`MOD_FLAG_USES_BDA`): **`142`** modules (`133` `vertex`, `8` `compute`, `1` `fragment` (`1168`, `7` bindings, `14,063` B MSL)).
  - `MOD_FLAG_ALPHA_TEST_FC0`: **`1,206`** modules (`1,206 / 1,206` `fragment`).

---

### 2.3 `050_floodvoi` (`050_floodvoi.map`, `400,883,712` bytes)

- **Commands:**
  ```bash
  cd /Users/ibm/projects/halo3/halo-3-macos
  JOBS=4 bash tools/sweep_map_shaders_msl.sh --map "050_floodvoi" --out "build/shader-sweep-050_floodvoi"
  python3 tools/build_msl_shaderpack.py "build/shader-sweep-050_floodvoi" --reuse-msl "build/shader-sweep-050_floodvoi/msl" --out "build/shader-sweep-050_floodvoi/050_floodvoi.h3msl"
  ```
- **Extraction & Optimization (`shaderpack --xenos`):**
  - Map read: `488.535 ms`; translated **`3,558`** unique retail shaders (`vs 276`, `ps 3,282`; execution models `vertex 266`, `tessellation evaluation 1`, `fragment 3,282`, `compute 9`; `+ 2` tessellation helpers, `24` rectangle-list geometry shaders) in `371.150 ms` on `4` threads (`0` failed).
  - `spirv-opt -O`: **`1,450`** unique modules, `89.42 MB -> 65.14 MB` (`27.2%` smaller) in `58.88s` on `4` threads (`190.5 MB` total pre-dedup SPIR-V).
- **MSL 3.0 Sweep (`spirv-cross` `24.93s`, `MTLDevice.makeLibrary` `170.37s`):**

| SPIR-V `OpExecutionModel` | MSL Entry Kind | Total Modules | `spirv-cross` PASS | `spirv-cross` FAIL | `MTLDevice.makeLibrary` PASS | `MTLDevice.makeLibrary` FAIL | Notes |
| --- | --- | ---: | ---: | ---: | ---: | ---: | --- |
| `Vertex` (`0`) | `vertex` | 137 | 137 | 0 | 137 | 0 | `136` retail VS + `tess_vs` (`1424`) |
| `Fragment` (`4`) | `fragment` | 1,278 | 1,278 | 0 | 1,278 | 0 | All `1,278` carry `[[function_constant(0)]]` |
| `GLCompute` (`5`) | `kernel` | 9 | 9 | 0 | 9 | 0 | Modules `1107, 1109, 1125, 1126, 1146, 1147, 1151, 1170, 1372` |
| `TessellationControl` (`1`) | `kernel` | 1 | 1 | 0 | 1 | 0 | `tess_tcs` (`1425`) |
| `TessellationEvaluation` (`2`) | `vertex` (`[[patch]]`) | 1 | 1 | 0 | 1 | 0 | Module `1370` (`128,775` B MSL, `12` bindings, `USES_BDA`) |
| `Geometry` (`3`) | *(skipped)* | 24 | 0 | 24 | — | — | `rect_gs` (`1426..1449`) |
| **Total** | | **1,450** | **1,426** | **24** | **1,426** | **0** | **`0` unexpected failures** |

- **`.pack` Artifact (`build/shader-sweep-050_floodvoi/050_floodvoi.pack`):**
  - `H3SP` v3, ABI `v5`, **`19,621,632` bytes** (`19.62 MB`), `header_size=104`, `blob_offset=706,184`, compressed SPIR-V blob **`18,915,448` bytes** (`18.92 MB`, `7.34s`), `table_crc32=0xe448db54`.
  - Tables: `xenos_count=3,558`, `tex_count=15,090`, `el_count=1,221`, `def_count=18,408`, `stream_count=58`, `str_size=23,972`, `tess_vs=1424`, `tess_tcs=1425`, `rect_count=24`.
- **`.h3msl` Artifact (`build/shader-sweep-050_floodvoi/050_floodvoi.h3msl`):**
  - `H3MS` v1, ABI `v5`, **`11,132,382` bytes** (`11.13 MB`), `header_size=64`, `module_offset=64`, `binding_offset=46,464`, `blob_offset=205,720`.
  - Uncompressed MSL **`54,473,727` bytes** (`54.47 MB`) -> zlib blob **`10,926,662` bytes** (`10.93 MB`); `table_crc32=0x3f1160ed`, `pack_table_crc32=0xe448db54`.
  - **`19,907` bindings** (`5,416` buffer, `7,405` texture, `7,086` sampler); max per-module: `5` buffers (mod `461`), `18` textures / `16` samplers / `38` total bindings (mod `1348`).
  - `XeWords` / BDA (`MOD_FLAG_USES_BDA`): **`145`** modules (`134` `vertex`, `9` `compute`, `1` `tess_eval` (`1370`), `1` `fragment` (`1185`, `7` bindings, `14,063` B MSL)).
  - `MOD_FLAG_ALPHA_TEST_FC0`: **`1,278`** modules (`1,278 / 1,278` `fragment`).

---

### 2.4 `070_waste` (`070_waste.map`, `431,624,192` bytes)

- **Commands:**
  ```bash
  cd /Users/ibm/projects/halo3/halo-3-macos
  JOBS=4 bash tools/sweep_map_shaders_msl.sh --map "070_waste" --out "build/shader-sweep-070_waste"
  python3 tools/build_msl_shaderpack.py "build/shader-sweep-070_waste" --reuse-msl "build/shader-sweep-070_waste/msl" --out "build/shader-sweep-070_waste/070_waste.h3msl"
  ```
- **Extraction & Optimization (`shaderpack --xenos`):**
  - Map read: `545.406 ms`; translated **`3,305`** unique retail shaders (`vs 282`, `ps 3,023`; execution models `vertex 274`, `tessellation evaluation 0`, `fragment 3,023`, `compute 8`; `+ 2` tessellation helpers, `22` rectangle-list geometry shaders) in `332.288 ms` on `4` threads (`0` failed).
  - `spirv-opt -O`: **`1,370`** unique modules, `82.76 MB -> 60.04 MB` (`27.5%` smaller) in `43.10s` on `4` threads (`175.8 MB` total pre-dedup SPIR-V).
- **MSL 3.0 Sweep (`spirv-cross` `20.47s`, `MTLDevice.makeLibrary` `38.86s`):**

| SPIR-V `OpExecutionModel` | MSL Entry Kind | Total Modules | `spirv-cross` PASS | `spirv-cross` FAIL | `MTLDevice.makeLibrary` PASS | `MTLDevice.makeLibrary` FAIL | Notes |
| --- | --- | ---: | ---: | ---: | ---: | ---: | --- |
| `Vertex` (`0`) | `vertex` | 115 | 115 | 0 | 115 | 0 | `114` retail VS + `tess_vs` (`1346`) |
| `Fragment` (`4`) | `fragment` | 1,224 | 1,224 | 0 | 1,224 | 0 | All `1,224` carry `[[function_constant(0)]]` |
| `GLCompute` (`5`) | `kernel` | 8 | 8 | 0 | 8 | 0 | Modules `1103, 1105, 1121, 1122, 1142, 1143, 1147, 1166` |
| `TessellationControl` (`1`) | `kernel` | 1 | 1 | 0 | 1 | 0 | `tess_tcs` (`1347`) |
| `TessellationEvaluation` (`2`) | `vertex` (`[[patch]]`) | 0 | 0 | 0 | 0 | 0 | None in `070_waste.map` |
| `Geometry` (`3`) | *(skipped)* | 22 | 0 | 22 | — | — | `rect_gs` (`1348..1369`) |
| **Total** | | **1,370** | **1,348** | **22** | **1,348** | **0** | **`0` unexpected failures** |

- **`.pack` Artifact (`build/shader-sweep-070_waste/070_waste.pack`):**
  - `H3SP` v3, ABI `v5`, **`18,096,733` bytes** (`18.10 MB`), `header_size=104`, `blob_offset=653,596`, compressed SPIR-V blob **`17,443,137` bytes** (`17.44 MB`, `5.47s`), `table_crc32=0x74f109d0`.
  - Tables: `xenos_count=3,305`, `tex_count=13,980`, `el_count=1,279`, `def_count=16,876`, `stream_count=56`, `str_size=23,356`, `tess_vs=1346`, `tess_tcs=1347`, `rect_count=22`.
- **`.h3msl` Artifact (`build/shader-sweep-070_waste/070_waste.h3msl`):**
  - `H3MS` v1, ABI `v5`, **`10,297,342` bytes** (`10.30 MB`), `header_size=64`, `module_offset=64`, `binding_offset=43,904`, `blob_offset=193,888`.
  - Uncompressed MSL **`50,338,929` bytes** (`50.34 MB`) -> zlib blob **`10,103,454` bytes** (`10.10 MB`); `table_crc32=0xf6b52138`, `pack_table_crc32=0x74f109d0`.
  - **`18,748` bindings** (`5,106` buffer, `6,961` texture, `6,681` sampler); max per-module: `5` buffers (mod `647`), `17` textures / `15` samplers / `36` total bindings (mod `446`).
  - `XeWords` / BDA (`MOD_FLAG_USES_BDA`): **`121`** modules (`112` `vertex`, `8` `compute`, `1` `fragment` (`1181`, `7` bindings, `14,063` B MSL)).
  - `MOD_FLAG_ALPHA_TEST_FC0`: **`1,224`** modules (`1,224 / 1,224` `fragment`).
