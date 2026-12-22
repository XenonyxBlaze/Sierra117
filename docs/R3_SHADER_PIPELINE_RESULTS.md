# R3 — SPIRV-Cross → MSL 3.0 Shader Pipeline Results

**Date:** December 18, 2026  
**Host:** macOS `26.7.3` (`x86_64`), AMD Radeon Pro 5300M (Metal 3.0)  
**Pipeline Script:** [`tools/compile_helper_shaders.sh`](../tools/compile_helper_shaders.sh)  
**Tools:** `/opt/local/bin/spirv-cross`, `/Users/ibm/projects/halo3/halo-3-macos/build/tools/shaderpack`, `xcrun metal`, `MTLDevice.makeLibrary` (`MTLLanguageVersion.version3_0`)

---

## 1. Helper Shader SPIR-V → MSL 3.0 Results (`11 / 11` PASS)

All 9 embedded SPIR-V headers in `/Users/ibm/projects/halo3/halo-3-reloaded/port/sdk/d3d/*_spirv.h` (containing 11 distinct `uint32_t` SPIR-V modules: `depth_pack_spirv.h` and `pwl_convert_spirv.h` each define two arrays) were extracted into `.spv`, translated via `/opt/local/bin/spirv-cross --msl --msl-version 30000`, and validated:

| Helper Shader | Source Header | SPIR-V Words | `spirv-cross` MSL 3.0 | MSL Lines | `xcrun metal` | `MTLDevice.makeLibrary` (MSL 3.0) |
| --- | --- | ---: | --- | ---: | --- | --- |
| `depth_gather` | `depth_gather_spirv.h` | 1,459 | **PASS** | 126 | Blocked (`MetalToolchain` uninstalled) | **PASS** (`main0`) |
| `depth_pack_20e4` | `depth_pack_spirv.h` | 655 | **PASS** | 40 | Blocked (`MetalToolchain` uninstalled) | **PASS** (`main0`) |
| `depth_pack_unorm24` | `depth_pack_spirv.h` | 522 | **PASS** | 29 | Blocked (`MetalToolchain` uninstalled) | **PASS** (`main0`) |
| `display_gamma` | `display_gamma_spirv.h` | 3,171 | **PASS** | 227 | Blocked (`MetalToolchain` uninstalled) | **PASS** (`main0`) |
| `edram_7e3` | `edram_7e3_spirv.h` | 839 | **PASS** | 59 | Blocked (`MetalToolchain` uninstalled) | **PASS** (`main0`) |
| `edram_decode_7e3` | `edram_decode_7e3_spirv.h` | 721 | **PASS** | 72 | Blocked (`MetalToolchain` uninstalled) | **PASS** (`main0`) |
| `pwl_decode` | `pwl_convert_spirv.h` | 735 | **PASS** | 68 | Blocked (`MetalToolchain` uninstalled) | **PASS** (`main0`) |
| `pwl_encode` | `pwl_convert_spirv.h` | 705 | **PASS** | 65 | Blocked (`MetalToolchain` uninstalled) | **PASS** (`main0`) |
| `resolve_downscale` | `resolve_downscale_spirv.h` | 519 | **PASS** | 49 | Blocked (`MetalToolchain` uninstalled) | **PASS** (`main0`) |
| `resolve_scale` | `resolve_scale_spirv.h` | 549 | **PASS** | 44 | Blocked (`MetalToolchain` uninstalled) | **PASS** (`main0`) |
| `resolve_scale_any` | `resolve_scale_any_spirv.h` | 551 | **PASS** | 44 | Blocked (`MetalToolchain` uninstalled) | **PASS** (`main0`) |

### `xcrun metal` Toolchain Note
- `xcrun metal -std=metal3.0 -c -o "$tmp/out.air"` exits `1` on this host with:
  ```text
  error: error: cannot execute tool 'metal' due to missing Metal Toolchain; use: xcodebuild -downloadComponent MetalToolchain
  ```
  (`xcodebuild -showComponent MetalToolchain` reports `Build Version: 17F42`, `Status: uninstalled`).
- **Runtime Metal 3.0 Compiler (`MTLDevice.makeLibrary`):** Because macOS ships the live GPU shader compiler in `GPUCompiler.framework`, `tools/compile_helper_shaders.sh` automatically runs a secondary `MTLDevice.makeLibrary(source:options:)` validation (`MTLLanguageVersion.version3_0`) on the Radeon Pro 5300M whenever `xcrun metal` lacks the offline `MetalToolchain` component. All **11 / 11** helper shaders compiled cleanly.
- To enable offline `.air` / `.metallib` precompilation via `xcrun metal`, install the Xcode component (`xcodebuild -downloadComponent MetalToolchain`).

---

## 2. `shaderpack --xenos` + `mainmenu.map` Sample Results

Running the natively compiled `/Users/ibm/projects/halo3/halo-3-macos/build/tools/shaderpack`:
- **CLI probe (`shaderpack --help`):** prints usage (`--maps`, `--all`, `--maps-dir`, `--dlc-dir`, `--hlsl`, `--work`, `--out`, `-j`, `--rebuild`, `--cache-dir`, `--only`, `--list`, `--executable`, `--xenos`, `--xenos-abi 5|6`, `--progress`).
- **Retail Xenos extraction (`mainmenu.map` + `default.pe`, ABI v5):**
  - `14` embedded shader functions discovered in `local/reference/default.pe`
  - `1,115` unique retail shaders (`vs 186`, `ps 929`) translated by `xenos_spirv` in `46.68 ms` on 8 threads (`0 failed`)
  - Execution models: `178` vertex, `0` tessellation evaluation, `929` fragment, `8` compute; plus `2` tessellation helpers and `19` rectangle-list geometry shaders
  - `spirv-opt -O` produced **`602` unique SPIR-V modules** (`30.56 MB` → `22.84 MB`, `6.87 MB` compressed pack)
- **Sample MSL 3.0 Translation & Compilation (first `50 / 602` unique modules from `mainmenu.map`):**
  - **`spirv-cross --msl --msl-version 30000`:** **`50 / 50` passed** (`0` failed)
  - **`MTLDevice.makeLibrary` (`MTLLanguageVersion.version3_0`):** **`50 / 50` passed** (`0` failed)

---

## 3. Conclusions for `R3.1`

1. **Path A (`xenos_spirv` → `SPIRV-Cross --msl --msl-version 30000` → MSL 3.0) is validated end-to-end on macOS.** All 11 helper compute/graphics shaders and 50/50 sampled `mainmenu.map` shaders translate and compile cleanly on the AMD Radeon Pro 5300M.
2. **Next step for `R3` / `metal_backend.mm`:** Sweep all `602` `mainmenu.map` modules plus `010_jungle.map`, audit MSL argument-buffer/descriptor remapping (`--msl-argument-buffers` vs discrete Metal buffer/texture/sampler slots for `caps.buffer_device_address = 0`), and handle the `19` `RECTLIST` geometry shaders on CPU/VS.
