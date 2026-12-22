# R3 — Multiplayer Maps Batch 2 (`salvation`, `shrine`, `snowbound`, `zanzibar`) MSL 3.0 Shader Packs & Sweep (Cycle 14)

**Date:** December 19, 2026  
**Worktree / Branch:** `worktrees/maps-mp-2` (`feat/maps-mp-2`)  
**Host:** macOS (`x86_64`), `AMD Radeon Pro 5300M` (`MTLCreateSystemDefaultDevice`, Metal 3.0)  
**Sweep Script:** [`tools/sweep_map_shaders_msl.sh`](../tools/sweep_map_shaders_msl.sh) (`JOBS=4`)  
**Pack Builder:** [`tools/build_msl_shaderpack.py`](../tools/build_msl_shaderpack.py) (`--reuse-msl`)  
**Shared Inputs & Tools:**
- Maps: `/Users/ibm/projects/halo3/halo-3-macos/local/disc/maps/{salvation,shrine,snowbound,zanzibar}.map`
- Executable: `/Users/ibm/projects/halo3/halo-3-macos/local/reference/default.pe` (`19,496,960` bytes, `14` embedded shader functions)
- Xenos SPIR-V Packer: `/Users/ibm/projects/halo3/halo-3-macos/build/tools/shaderpack --xenos` (ABI version `5`)
- Translator: `/opt/local/bin/spirv-cross --msl --msl-version 30000`
- Validator: `MTLDevice.makeLibrary(source:options:)` with `MTLLanguageVersion.version3_0`

---

## 1. Summary Table (All 4 Maps)

All 4 multiplayer maps achieved **`0` unexpected failures** across Xenos -> SPIR-V extraction (`shaderpack --xenos`), `spirv-cross` MSL 3.0 translation, and `MTLDevice.makeLibrary` (`MTLLanguageVersion.version3_0`) compilation on `AMD Radeon Pro 5300M`. Every non-Geometry module compiled cleanly (`100%` pass rate).

| Map | Retail Shaders (`vs` / `ps`) | Unique SPIR-V | `VS` | `FS` | `CS` | `TCS` | `TES` | `GS` (Skipped) | `MTLDevice.makeLibrary` Pass / Fail | Unexpected Failures | `XeWords` / BDA | `.pack` Size | `.h3msl` Size | `.h3msl` Bindings |
| --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| `salvation` | `2,045` (`237` / `1,808`) | `999` | `103` | `866` | `8` | `1` | `0` | `21` | `978` / `0` | `0` | `109` | `12,576,154` B (`12.58 MB`) | `7,208,029` B (`7.21 MB`) | `12,917` |
| `shrine` | `2,341` (`237` / `2,104`) | `1,124` | `103` | `991` | `8` | `1` | `0` | `21` | `1,103` / `0` | `0` | `109` | `14,653,179` B (`14.65 MB`) | `8,388,539` B (`8.39 MB`) | `15,129` |
| `snowbound` | `2,340` (`237` / `2,103`) | `1,071` | `103` | `938` | `8` | `1` | `0` | `21` | `1,050` / `0` | `0` | `109` | `13,803,391` B (`13.80 MB`) | `7,894,351` B (`7.89 MB`) | `14,211` |
| `zanzibar` | `2,453` (`264` / `2,189`) | `1,136` | `125` | `977` | `9` | `1` | `1` | `23` | `1,113` / `0` | `0` | `133` | `14,573,516` B (`14.57 MB`) | `8,332,304` B (`8.33 MB`) | `14,534` |

### Common Geometry Shader Exclusion

Across all 4 maps, the only `spirv-cross` failures are the `rect_gs` helper modules (`OpExecutionModel Geometry`, `21` on `salvation`/`shrine`/`snowbound` and `23` on `zanzibar`) used for `D3DPT_RECTLIST`, which fail with:
```text
SPIRV-Cross threw an exception: MSL cannot emit arrays-of-arrays in input and output variables.
```
Metal does not support Geometry Shaders; `D3DPT_RECTLIST` expansion is handled on the vertex path.

---

## 2. Per-Map Details

### 2.1 `salvation.map` (Epitaph)

**Commands:**
```bash
cd /Users/ibm/projects/halo3/halo-3-macos
JOBS=4 bash tools/sweep_map_shaders_msl.sh --map salvation --out "build/shader-sweep-salvation"
python3 tools/build_msl_shaderpack.py "build/shader-sweep-salvation" --reuse-msl "build/shader-sweep-salvation/msl" --out "build/shader-sweep-salvation/salvation.h3msl"
```

- **Input map:** `salvation.map` (`83,066,880` bytes)
- **Extraction & Optimization (`shaderpack --xenos`, `4` threads):**
  - Read map in `134.465ms`; translated `2,045` unique retail shaders (`vs 237`, `ps 1,808`; execution models `vertex 229`, `tessellation evaluation 0`, `fragment 1,808`, `compute 8`; plus `2` tessellation helpers, `21` rectangle-list geometry shaders) in `189.55ms` (`0` failed).
  - `spirv-opt -O`: `999` unique SPIR-V modules, `57.18 MB -> 41.89 MB` (`26.7%` smaller) in `43.40s` (`102.6 MB` total pre-dedup SPIR-V; `12.17 MB` compressed in `5.25s`).
- **Sweep Results:**
  - `spirv-cross` (`--msl --msl-version 30000`, `4` workers): **`978 / 999` passed**, **`21 / 999` failed** (`25.00s`).
  - `MTLDevice.makeLibrary` (`MTLLanguageVersion.version3_0`, `AMD Radeon Pro 5300M`): **`978 / 978` passed**, **`0` failed** (`45.74s`).
  - Unexpected (non-Geometry) failures: **`0`**.

| SPIR-V `OpExecutionModel` | MSL Entry Kind | Total | `spirv-cross` PASS | `spirv-cross` FAIL | `MTLDevice.makeLibrary` PASS | `MTLDevice.makeLibrary` FAIL | Notes |
| --- | --- | ---: | ---: | ---: | ---: | ---: | --- |
| `Vertex` (`0`) | `vertex` | 103 | 103 | 0 | 103 | 0 | `102` retail VS + `tess_vs` (`976`) |
| `Fragment` (`4`) | `fragment` | 866 | 866 | 0 | 866 | 0 | All `866` carry `[[function_constant(0)]]` |
| `GLCompute` (`5`) | `kernel` | 8 | 8 | 0 | 8 | 0 | Memexport compute (`829, 831, 847, 848, 868, 869, 873, 892`) |
| `TessellationControl` (`1`) | `kernel` | 1 | 1 | 0 | 1 | 0 | `tess_tcs` (`977`) |
| `TessellationEvaluation` (`2`) | `vertex` (`[[patch]]`) | 0 | 0 | 0 | 0 | 0 | None in `salvation.map` |
| `Geometry` (`3`) | *(skipped)* | 21 | 0 | 21 | — | — | `rect_gs` (`978..998`) |
| **Total** | | **999** | **978** | **21** | **978** | **0** | **`100%` non-Geometry pass** |

- **Artifact Verification (`build/shader-sweep-salvation/`):**
  - `salvation.pack` (`H3SP` v3, ABI v5): **`12,576,154` bytes** (`12.58 MB`), `header_size=104`, `blob_size=12,173,362` (`blob_offset=402,792`), `table_crc32=0x73e66940`, `xenos_count=2,045`, `tex_count=8,174`, `el_count=991`, `def_count=10,060`, `stream_count=56`, `str_size=17,760`, `tess_vs=976`, `tess_tcs=977`, `rect_count=21`.
  - `salvation.h3msl` (`H3MS` v1, ABI v5): **`7,208,029` bytes** (`7.21 MB`), `header_size=64`, `module_offset=64`, `binding_offset=32,032`, `blob_offset=135,368`, `blob_size=7,072,661` (`7.07 MB` zlib from `35,224,282` bytes uncompressed MSL), `table_crc32=0x99af2fe8`, `pack_table_crc32=0x73e66940`.
  - Bindings: **`12,917`** (`3,645` buffer, `4,730` texture, `4,542` sampler); peak resources: `5` buffers (mod `829`), `17` textures / `15` samplers / `36` total bindings (mod `702`).
  - `XeWords` / BDA (`MOD_FLAG_USES_BDA`): **`109 / 978`** (`100` `vertex`, `8` `compute`, `1` `fragment` at slot `907`).

---

### 2.2 `shrine.map` (Sandtrap)

**Commands:**
```bash
cd /Users/ibm/projects/halo3/halo-3-macos
JOBS=4 bash tools/sweep_map_shaders_msl.sh --map shrine --out "build/shader-sweep-shrine"
python3 tools/build_msl_shaderpack.py "build/shader-sweep-shrine" --reuse-msl "build/shader-sweep-shrine/msl" --out "build/shader-sweep-shrine/shrine.h3msl"
```

- **Input map:** `shrine.map` (`106,246,144` bytes)
- **Extraction & Optimization (`shaderpack --xenos`, `4` threads):**
  - Read map in `177.09ms`; translated `2,341` unique retail shaders (`vs 237`, `ps 2,104`; execution models `vertex 229`, `tessellation evaluation 0`, `fragment 2,104`, `compute 8`; plus `2` tessellation helpers, `21` rectangle-list geometry shaders) in `287.14ms` (`0` failed).
  - `spirv-opt -O`: `1,124` unique SPIR-V modules, `67.04 MB -> 48.86 MB` (`27.1%` smaller) in `43.11s` (`122.2 MB` total pre-dedup SPIR-V; `14.19 MB` compressed in `5.36s`).
- **Sweep Results:**
  - `spirv-cross` (`--msl --msl-version 30000`, `4` workers): **`1,103 / 1,124` passed**, **`21 / 1,124` failed** (`20.20s`).
  - `MTLDevice.makeLibrary` (`MTLLanguageVersion.version3_0`, `AMD Radeon Pro 5300M`): **`1,103 / 1,103` passed**, **`0` failed** (`128.16s`).
  - Unexpected (non-Geometry) failures: **`0`**.

| SPIR-V `OpExecutionModel` | MSL Entry Kind | Total | `spirv-cross` PASS | `spirv-cross` FAIL | `MTLDevice.makeLibrary` PASS | `MTLDevice.makeLibrary` FAIL | Notes |
| --- | --- | ---: | ---: | ---: | ---: | ---: | --- |
| `Vertex` (`0`) | `vertex` | 103 | 103 | 0 | 103 | 0 | `102` retail VS + `tess_vs` (`1101`) |
| `Fragment` (`4`) | `fragment` | 991 | 991 | 0 | 991 | 0 | All `991` carry `[[function_constant(0)]]` |
| `GLCompute` (`5`) | `kernel` | 8 | 8 | 0 | 8 | 0 | Memexport compute (`919, 921, 937, 938, 958, 959, 963, 982`) |
| `TessellationControl` (`1`) | `kernel` | 1 | 1 | 0 | 1 | 0 | `tess_tcs` (`1102`) |
| `TessellationEvaluation` (`2`) | `vertex` (`[[patch]]`) | 0 | 0 | 0 | 0 | 0 | None in `shrine.map` |
| `Geometry` (`3`) | *(skipped)* | 21 | 0 | 21 | — | — | `rect_gs` (`1103..1123`) |
| **Total** | | **1,124** | **1,103** | **21** | **1,103** | **0** | **`100%` non-Geometry pass** |

- **Artifact Verification (`build/shader-sweep-shrine/`):**
  - `shrine.pack` (`H3SP` v3, ABI v5): **`14,653,179` bytes** (`14.65 MB`), `header_size=104`, `blob_size=14,188,275` (`blob_offset=464,904`), `table_crc32=0xe7c21d0d`, `xenos_count=2,341`, `tex_count=9,845`, `el_count=991`, `def_count=11,732`, `stream_count=56`, `str_size=18,988`, `tess_vs=1101`, `tess_tcs=1102`, `rect_count=21`.
  - `shrine.h3msl` (`H3MS` v1, ABI v5): **`8,388,539` bytes** (`8.39 MB`), `header_size=64`, `module_offset=64`, `binding_offset=36,032`, `blob_offset=157,064`, `blob_size=8,231,475` (`8.23 MB` zlib from `41,039,977` bytes uncompressed MSL), `table_crc32=0x57db713f`, `pack_table_crc32=0xe7c21d0d`.
  - Bindings: **`15,129`** (`4,139` buffer, `5,611` texture, `5,379` sampler); peak resources: `5` buffers (mod `919`), `17` textures / `15` samplers / `36` total bindings (mod `189`).
  - `XeWords` / BDA (`MOD_FLAG_USES_BDA`): **`109 / 1,103`** (`100` `vertex`, `8` `compute`, `1` `fragment` at slot `997`).

---

### 2.3 `snowbound.map` (Snowbound)

**Commands:**
```bash
cd /Users/ibm/projects/halo3/halo-3-macos
JOBS=4 bash tools/sweep_map_shaders_msl.sh --map snowbound --out "build/shader-sweep-snowbound"
python3 tools/build_msl_shaderpack.py "build/shader-sweep-snowbound" --reuse-msl "build/shader-sweep-snowbound/msl" --out "build/shader-sweep-snowbound/snowbound.h3msl"
```

- **Input map:** `snowbound.map` (`88,969,216` bytes)
- **Extraction & Optimization (`shaderpack --xenos`, `4` threads):**
  - Read map in `147.365ms`; translated `2,340` unique retail shaders (`vs 237`, `ps 2,103`; execution models `vertex 229`, `tessellation evaluation 0`, `fragment 2,103`, `compute 8`; plus `2` tessellation helpers, `21` rectangle-list geometry shaders) in `250.12ms` (`0` failed).
  - `spirv-opt -O`: `1,071` unique SPIR-V modules, `62.88 MB -> 45.92 MB` (`27.0%` smaller) in `40.12s` (`119.9 MB` total pre-dedup SPIR-V; `13.34 MB` compressed in `4.93s`).
- **Sweep Results:**
  - `spirv-cross` (`--msl --msl-version 30000`, `4` workers): **`1,050 / 1,071` passed**, **`21 / 1,071` failed** (`19.31s`).
  - `MTLDevice.makeLibrary` (`MTLLanguageVersion.version3_0`, `AMD Radeon Pro 5300M`): **`1,050 / 1,050` passed**, **`0` failed** (`25.91s`).
  - Unexpected (non-Geometry) failures: **`0`**.

| SPIR-V `OpExecutionModel` | MSL Entry Kind | Total | `spirv-cross` PASS | `spirv-cross` FAIL | `MTLDevice.makeLibrary` PASS | `MTLDevice.makeLibrary` FAIL | Notes |
| --- | --- | ---: | ---: | ---: | ---: | ---: | --- |
| `Vertex` (`0`) | `vertex` | 103 | 103 | 0 | 103 | 0 | `102` retail VS + `tess_vs` (`1048`) |
| `Fragment` (`4`) | `fragment` | 938 | 938 | 0 | 938 | 0 | All `938` carry `[[function_constant(0)]]` |
| `GLCompute` (`5`) | `kernel` | 8 | 8 | 0 | 8 | 0 | Memexport compute (`849, 851, 867, 868, 888, 889, 893, 912`) |
| `TessellationControl` (`1`) | `kernel` | 1 | 1 | 0 | 1 | 0 | `tess_tcs` (`1049`) |
| `TessellationEvaluation` (`2`) | `vertex` (`[[patch]]`) | 0 | 0 | 0 | 0 | 0 | None in `snowbound.map` |
| `Geometry` (`3`) | *(skipped)* | 21 | 0 | 21 | — | — | `rect_gs` (`1050..1070`) |
| **Total** | | **1,071** | **1,050** | **21** | **1,050** | **0** | **`100%` non-Geometry pass** |

- **Artifact Verification (`build/shader-sweep-snowbound/`):**
  - `snowbound.pack` (`H3SP` v3, ABI v5): **`13,803,391` bytes** (`13.80 MB`), `header_size=104`, `blob_size=13,341,147` (`blob_offset=462,244`), `table_crc32=0x4a68bd3f`, `xenos_count=2,340`, `tex_count=9,623`, `el_count=991`, `def_count=11,712`, `stream_count=56`, `str_size=18,948`, `tess_vs=1048`, `tess_tcs=1049`, `rect_count=21`.
  - `snowbound.h3msl` (`H3MS` v1, ABI v5): **`7,894,351` bytes** (`7.89 MB`), `header_size=64`, `module_offset=64`, `binding_offset=34,336`, `blob_offset=148,024`, `blob_size=7,746,327` (`7.75 MB` zlib from `38,562,719` bytes uncompressed MSL), `table_crc32=0x1fe3ace8`, `pack_table_crc32=0x4a68bd3f`.
  - Bindings: **`14,211`** (`3,925` buffer, `5,250` texture, `5,036` sampler); peak resources: `5` buffers (mod `849`), `17` textures / `15` samplers / `36` total bindings (mod `725`).
  - `XeWords` / BDA (`MOD_FLAG_USES_BDA`): **`109 / 1,050`** (`100` `vertex`, `8` `compute`, `1` `fragment` at slot `927`).

---

### 2.4 `zanzibar.map` (Last Resort)

**Commands:**
```bash
cd /Users/ibm/projects/halo3/halo-3-macos
JOBS=4 bash tools/sweep_map_shaders_msl.sh --map zanzibar --out "build/shader-sweep-zanzibar"
python3 tools/build_msl_shaderpack.py "build/shader-sweep-zanzibar" --reuse-msl "build/shader-sweep-zanzibar/msl" --out "build/shader-sweep-zanzibar/zanzibar.h3msl"
```

- **Input map:** `zanzibar.map` (`129,523,712` bytes)
- **Extraction & Optimization (`shaderpack --xenos`, `4` threads):**
  - Read map in `244.261ms`; translated `2,453` unique retail shaders (`vs 264`, `ps 2,189`; execution models `vertex 254`, `tessellation evaluation 1`, `fragment 2,189`, `compute 9`; plus `2` tessellation helpers, `23` rectangle-list geometry shaders) in `321.58ms` (`0` failed).
  - `spirv-opt -O`: `1,136` unique SPIR-V modules, `66.18 MB -> 48.49 MB` (`26.7%` smaller) in `46.12s` (`125.0 MB` total pre-dedup SPIR-V; `14.09 MB` compressed in `5.18s`).
- **Sweep Results:**
  - `spirv-cross` (`--msl --msl-version 30000`, `4` workers): **`1,113 / 1,136` passed**, **`23 / 1,136` failed** (`18.94s`).
  - `MTLDevice.makeLibrary` (`MTLLanguageVersion.version3_0`, `AMD Radeon Pro 5300M`): **`1,113 / 1,113` passed**, **`0` failed** (`32.26s`).
  - Unexpected (non-Geometry) failures: **`0`**.

| SPIR-V `OpExecutionModel` | MSL Entry Kind | Total | `spirv-cross` PASS | `spirv-cross` FAIL | `MTLDevice.makeLibrary` PASS | `MTLDevice.makeLibrary` FAIL | Notes |
| --- | --- | ---: | ---: | ---: | ---: | ---: | --- |
| `Vertex` (`0`) | `vertex` | 125 | 125 | 0 | 125 | 0 | `124` retail VS + `tess_vs` (`1111`) |
| `Fragment` (`4`) | `fragment` | 977 | 977 | 0 | 977 | 0 | All `977` carry `[[function_constant(0)]]` |
| `GLCompute` (`5`) | `kernel` | 9 | 9 | 0 | 9 | 0 | Memexport compute (`863, 865, 881, 882, 902, 903, 907, 926, 1042`) |
| `TessellationControl` (`1`) | `kernel` | 1 | 1 | 0 | 1 | 0 | `tess_tcs` (`1112`) |
| `TessellationEvaluation` (`2`) | `vertex` (`[[patch]]`) | 1 | 1 | 0 | 1 | 0 | Water tessellation evaluation shader (`1040`, `MOD_FLAG_USES_BDA`) |
| `Geometry` (`3`) | *(skipped)* | 23 | 0 | 23 | — | — | `rect_gs` (`1113..1135`) |
| **Total** | | **1,136** | **1,113** | **23** | **1,113** | **0** | **`100%` non-Geometry pass** |

- **Artifact Verification (`build/shader-sweep-zanzibar/`):**
  - `zanzibar.pack` (`H3SP` v3, ABI v5): **`14,573,516` bytes** (`14.57 MB`), `header_size=104`, `blob_size=14,090,152` (`blob_offset=483,364`), `table_crc32=0x0f87392a`, `xenos_count=2,453`, `tex_count=9,668`, `el_count=1,147`, `def_count=12,284`, `stream_count=58`, `str_size=19,460`, `tess_vs=1111`, `tess_tcs=1112`, `rect_count=23`.
  - `zanzibar.h3msl` (`H3MS` v1, ABI v5): **`8,332,304` bytes** (`8.33 MB`), `header_size=64`, `module_offset=64`, `binding_offset=36,416`, `blob_offset=152,688`, `blob_size=8,179,616` (`8.18 MB` zlib from `40,645,681` bytes uncompressed MSL), `table_crc32=0x05b6087e`, `pack_table_crc32=0x0f87392a`.
  - Bindings: **`14,534`** (`4,174` buffer, `5,294` texture, `5,066` sampler); peak resources: `5` buffers (mod `863`), `17` textures / `15` samplers / `36` total bindings (mod `775`).
  - `XeWords` / BDA (`MOD_FLAG_USES_BDA`): **`133 / 1,113`** (`122` `vertex`, `9` `compute`, `1` `fragment` at slot `941`, `1` `tess_eval` at slot `1040`).
