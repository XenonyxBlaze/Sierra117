# R3 — `riverworld.map` (Valhalla) 1,127-Module MSL 3.0 Shader Pack & Sweep Results (Cycle 12)

**Date:** December 19, 2026  
**Worktree / Branch:** `worktrees/shaderpack-riverworld` (`feat/shaderpack-riverworld`)  
**Host:** macOS (`x86_64`), `AMD Radeon Pro 5300M` (`MTLCreateSystemDefaultDevice`)  
**Sweep Script:** [`tools/sweep_map_shaders_msl.sh`](../tools/sweep_map_shaders_msl.sh) (`bash tools/sweep_map_shaders_msl.sh --map riverworld --out build/shader-sweep-riverworld`)  
**Pack Builder:** [`tools/build_msl_shaderpack.py`](../tools/build_msl_shaderpack.py) (`python3 tools/build_msl_shaderpack.py build/shader-sweep-riverworld --reuse-msl build/shader-sweep-riverworld/msl --out build/shader-sweep-riverworld/riverworld.h3msl`)  
**Inputs:**
- Map: `/Users/ibm/projects/halo3/halo-3-macos/local/disc/maps/riverworld.map` (`109,146,112` bytes)
- Executable: `/Users/ibm/projects/halo3/halo-3-macos/local/reference/default.pe` (`19,496,960` bytes, `14` embedded shader functions)
- Xenos SPIR-V Packer: `/Users/ibm/projects/halo3/halo-3-macos/build/tools/shaderpack --xenos` (ABI version `5`)
- Translator: `/opt/local/bin/spirv-cross --msl --msl-version 30000`
- Compiler: `MTLDevice.makeLibrary(source:options:)` with `MTLLanguageVersion.version3_0`

---

## 1. Sweep Pass / Fail Counts (All 1,127 Unique Modules)

`shaderpack --xenos` read `riverworld.map` in `156.83ms`, translated `2,288` unique retail shaders (`vs 264`, `ps 2,024`) in `113.44ms` on 8 threads (`0` failed), and deduplicated + optimized (`spirv-opt -O`, `27.55s` on 8 threads) them into **`1,127` unique SPIR-V modules** (`65.30 MB -> 48.01 MB`, `26.5%` smaller; `117.0 MB` total SPIR-V across all shader references, `13.95 MB` compressed blob).

- **SPIRV-Cross (`--msl --msl-version 30000`, 8 parallel workers):** **`1,104 / 1,127` passed**, **`23 / 1,127` failed** (`16.93s`)
- **`MTLDevice.makeLibrary` (`MTLLanguageVersion.version3_0`, `AMD Radeon Pro 5300M`):** **`1,104 / 1,104` emitted modules passed**, **`0` failed** (`115.90s`)
- **Unexpected (non-Geometry) failures:** **`0`**

### Breakdown by SPIR-V Execution Model / Stage

| SPIR-V `OpExecutionModel` | MSL Entry Kind | Total Modules | `spirv-cross` PASS | `spirv-cross` FAIL | `MTLDevice.makeLibrary` PASS | `MTLDevice.makeLibrary` FAIL | Notes |
| --- | --- | ---: | ---: | ---: | ---: | ---: | --- |
| `Vertex` (`0`) | `vertex` | 125 | 125 | 0 | 125 | 0 | `124` retail VS + `1` `tess_vs` helper (`1102`) |
| `Fragment` (`4`) | `fragment` | 968 | 968 | 0 | 968 | 0 | All retail PS modules (all `968` carry `[[function_constant(0)]]`) |
| `GLCompute` (`5`) | `kernel` | 9 | 9 | 0 | 9 | 0 | Memexport-only retail VS shaders (`923, 925, 941, 942, 962, 963, 967, 986, 1077`) |
| `TessellationControl` (`1`) | `kernel` | 1 | 1 | 0 | 1 | 0 | `tess_tcs` helper (`1103`) |
| `TessellationEvaluation` (`2`) | `vertex` (`[[patch]]`) | 1 | 1 | 0 | 1 | 0 | Water tessellation shader (`1075`, `12` bindings captured) |
| `Geometry` (`3`) | *(unsupported)* | 23 | 0 | 23 | — | — | `rect_gs` helpers (`1104..1126`) for `D3DPT_RECTLIST` |
| **Total** | | **1,127** | **1,104** | **23** | **1,104** | **0** | **`100%` of non-Geometry modules pass** |

### Geometry Shader Exclusion (`23 / 1,127`)
All `23` skipped modules are `rect_gs` (`1104..1126`, `OpExecutionModel Geometry`), which fail in `spirv-cross` with:
```text
SPIRV-Cross threw an exception: MSL cannot emit arrays-of-arrays in input and output variables.
```
Metal does not support Geometry Shaders; `D3DPT_RECTLIST` expansion is handled on the vertex path via `metal_rect_expand.h`.

---

## 2. Generated Pack & `.h3msl` Artifact Verification

Both git-ignored output packs exist under `/Users/ibm/projects/halo3/halo-3-macos/build/shader-sweep-riverworld/`:

1. **`riverworld.pack` (`H3SP` v3, ABI v5):**
   - File size: **`14,406,126` bytes** (`14.41 MB`), `header_size = 104`, `table_crc32 = 0xc46ee8fc`
   - Modules: **`1,127`** (`tess_vs = 1102`, `tess_tcs = 1103`, `rect_count = 23`)
   - Pack tables: `xenos_count = 2,288`, `tex_count = 9,308`, `el_count = 1,147`, `def_count = 11,296`, `stream_count = 58`
   - Compressed SPIR-V blob: **`13,954,734` bytes** (`13.95 MB`)

2. **`riverworld.h3msl` (`H3MS` v1, ABI v5, verified by `build_msl_shaderpack.py`):**
   - File size: **`8,249,859` bytes** (`8.25 MB`)
   - Uncompressed MSL: **`40,332,657` bytes** (`40.33 MB`) -> zlib blob: **`8,096,459` bytes** (`8.10 MB`)
   - Checksums: `table_crc32 = 0x18496efa`, `pack_table_crc32 = 0xc46ee8fc`
   - Modules: **`1,127`** total (`1,104` translated, `23` `rect_gs` skipped)
   - Stage breakdown: `vertex=125`, `fragment=968`, `compute=9`, `tess_control=1`, `tess_eval=1`, `geometry=23`
   - Bindings: **`14,659`** total (`4,141` buffer, `5,372` texture, `5,146` sampler)
   - `TessellationEvaluation` (`1075`) bindings: **`12`** bindings captured directly in `.h3msl` (`SIG_RE` patch-attribute prefix handling active)
   - `MOD_FLAG_ALPHA_TEST_FC0` (`[[function_constant(0)]]`): **`968`** modules (all `968` `fragment` modules)

### `XeWords` / Buffer Device Address (BDA) Modules

Confirmed both by `MOD_FLAG_USES_BDA` in `riverworld.h3msl` and direct inspection of `msl/*.metal` (`XeWords` references):
- **Total `XeWords` / BDA modules:** **`133 / 1,104`** translated modules
  - `vertex`: **`122`**
  - `compute`: **`9`** (all 9 memexport compute shaders)
  - `fragment`: **`1`**
  - `tess_eval`: **`1`** (module `1075`)
