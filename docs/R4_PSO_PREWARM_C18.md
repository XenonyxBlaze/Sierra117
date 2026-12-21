# R4 Metal PSO Pre-Warm & `MTLBinaryArchive` Zero-Error Flush — Cycle 18

**Worktree / Branch:** `worktrees/pso-prewarm-no-stutter` (`feat/pso-prewarm-no-stutter`)  
**Base Commit:** `1529758` (`main`)  
**Target Hardware:** Intel Core i9-9980HK (`x86_64`), 32 GiB RAM, AMD Radeon Pro 5300M (4 GB VRAM, Metal 3.0, `MTLArgumentBuffersTier2`), macOS `26.7.3`  
**Shared Assets Used (Read-Only):** `/Users/ibm/projects/halo3/halo-3-macos/local/disc`, `/Users/ibm/projects/halo3/halo-3-macos/build/shader-sweep-all/halo3_shaders.{pack,h3msl}` (`8,341` translated shaders / `2,896` modules)

---

## 1. Summary

1. **Eliminated `MTLBinaryArchive` `serializeToURL error` (`3` -> `0`, `failed`: `3` -> `0`) and Archive Shrinkage (`233 KB` -> `14.5 MB`):**
   - Diagnosed why `com.apple.gpuarchiver` (`amdgpu_gfx1012`) emitted `expecting 'fragment' stage` / `missing 'vertex' stage` errors and shrank `metal_pso.metallib` across flushes even after Cycle 12's `rpd_eligible_for_binary_archive` color-attachment guard.
   - Implemented single-shot fresh `MTLBinaryArchive` serialization per flush (`serialize_session_archive_to_url_locked`), structural RPD/CPD deduplication (`rpd_archive_hash` / `rpd_archive_equals` / `session_cpd_fns`), read-only base + delta shard loading (`.d1`..`.d16`), and `MTLPipelineOptionFailOnBinaryArchiveMiss` fast-path cache hits in [`port/sdk/d3d/metal_backend.mm`](../port/sdk/d3d/metal_backend.mm).
2. **Pre-Warm Campaign PSO Cache & `Halo3.app` Seeding:**
   - Added [`tools/prewarm_pso_cache.sh`](../tools/prewarm_pso_cache.sh) (`chmod +x`) to warm `010_jungle` (`45s`) + `005_intro` (`40s`) + `mainmenu` (`30s`) inside an isolated `HOME` with `0` `serializeToURL` errors, `0` `failed`, `0` `XPC_ERROR`, and `0` crashes (`15,191,392` B base + `5,584,112` B `.d1` + `3,286,336` B `.d2` = `24,061,840` B).
   - Updated [`port/sdk/d3d/metal_backend.mm`](../port/sdk/d3d/metal_backend.mm), [`port/sdk/runtime/entry_darwin.c`](../port/sdk/runtime/entry_darwin.c), and [`tools/package_macos_app.sh`](../tools/package_macos_app.sh) to bundle `Contents/Resources/shaders/metal_pso*.metallib` inside `Halo3.app` (`109M`, ad-hoc signed, `0` `/opt/local/` dylib refs) and automatically seed `~/Library/Application Support/halo3/metal_pso*.metallib` on first launch when missing or smaller.

---

## 2. Root Cause of `serializeToURL error` & Archive Shrinkage

Diagnostic isolation runs on `010_jungle` (`40s`, `2304x1280`, clean `HOME`) revealed the exact failure mechanism in Apple's `com.apple.gpuarchiver` (`amdgpu_gfx1012`):

1. **Every Halo 3 PSO batch succeeded in isolation and together in a fresh archive:**
   - When the first flush (`44` RPDs + `20` CPDs) was serialized to `diag.metallib` (`5,807,232` B) and reopened via `newBinaryArchiveWithDescriptor:url`, adding `22` new RPDs and calling `serializeToURL` failed with `expecting 'fragment' stage in pipeline no. '48'`.
   - When all `66` RPDs + `20` CPDs were added to a **brand-new** `MTLBinaryArchive` (`url = nil`) and serialized **once**, `serializeToURL` succeeded with **`ok=1`, `err=none`, `7,014,384` bytes**.
2. **Repeated `serializeToURL` calls on the same `MTLBinaryArchive` (even without reopening) also triggered `gpuarchiver` failures and truncation:**
   - Calling `serializeToURL` a second time on the same `MTLBinaryArchive` after adding more PSOs triggered `missing 'vertex' stage in pipeline no. '53'` / `expecting 'fragment' stage in pipeline no. '14'`.
   - After any failed `serializeToURL`, Apple's `MTLBinaryArchive` dropped its earlier entries on subsequent flushes, shrinking the on-disk archive (e.g. `5,807,232` B -> `4,042,848` B -> `1,059,088` B -> `233,568` B).
3. **Duplicate RPD submissions:**
   - Multiple `s_gpu_pipeline` objects sharing identical shader/attachment/blend descriptors (differing only in `MTLDepthStencilState` or cull/depth-bias dynamic state) bypassed descriptor deduplication and triggered redundant `~1.7s` synchronous flushes on `op_frame_end`.

---

## 3. Code Changes

- **[`port/sdk/d3d/metal_backend.mm`](../port/sdk/d3d/metal_backend.mm)** *(only archive, PSO creation, `op_destroy`, and `op_get_pipeline_cache` sections modified; `op_frame_end` and `op_frame_wait` untouched)*:
  - Added `rpd_eligible_for_binary_archive` tessellation step/partition guard (`MTLTessellationPartitionModePow2`, `MTLTessellationFactorStepFunctionConstant`) alongside `patchType == MTLPatchTypeNone` and writable color attachment check.
  - Added structural RPD/CPD deduplication (`rpd_archive_hash`, `rpd_archive_equals`, `session_rpd_buckets`, `session_cpd_fns`) so duplicate PSO variants are never queued or flushed repeatedly.
  - Replaced in-place archive re-serialization with `serialize_session_archive_to_url_locked()` (instantiates a fresh `MTLBinaryArchive` with `url = nil`, adds `session_rpds` + `session_cpds`, and calls `serializeToURL` once before atomic `rename()`).
  - Loaded existing disk archives (`metal_pso.metallib` + `.d1`..`.d16` shards) read-only into `loaded_binary_archives` and checked `MTLPipelineOptionFailOnBinaryArchiveMiss` (~`0.04 ms` miss / `0.17 ms` hit) first so cached PSOs are never re-compiled or re-serialized, writing only missed session PSOs to the next free `.dN.metallib` shard.
  - Added `find_bundled_seed_archive_path()` and `seed_archive_if_missing_or_smaller()` (`HALO3_METAL_ARCHIVE_SEED`, `<exe_dir>/../Resources/shaders/metal_pso.metallib`, `NSBundle`) to atomically seed `~/Library/Application Support/halo3/metal_pso*.metallib` when missing or smaller than the bundled archive (preserving larger user caches), with read-only fallback if destination is unwritable.
  - Tuned flush cadence constants (`k_binary_archive_bulk_flush_adds = 32u`, `k_binary_archive_frame_flush_adds = 8u`, `k_binary_archive_quiet_frames = 10u`).
- **[`port/sdk/runtime/entry_darwin.c`](../port/sdk/runtime/entry_darwin.c)**:
  - In `port_auto_discover_env()`, auto-discovers `<exe_dir>/../Resources/shaders/metal_pso.metallib` into `HALO3_METAL_ARCHIVE_SEED` when `HALO3_PIPELINE_CACHE != 0` and neither `HALO3_METAL_ARCHIVE` nor `HALO3_METAL_ARCHIVE_SEED` is set.
- **[`tools/prewarm_pso_cache.sh`](../tools/prewarm_pso_cache.sh)** *(new, `chmod +x`)*:
  - Runs headless `2304x1280` warm-up passes for `010_jungle` (`45s`, Rally Point Alpha + skip), `005_intro` (`40s`, cutscene skip), and `mainmenu` (`30s`, Campaign Lobby navigation) into an isolated `HOME` and fails if any `serializeToURL`, `failed`, `XPC_ERROR`, or crash appears.
- **[`tools/package_macos_app.sh`](../tools/package_macos_app.sh)**:
  - Added `--pso-cache <path>` and auto-discovery of `metal_pso.metallib` (+ `.d*.metallib` shards) into `Contents/Resources/shaders/`, plus `HALO3_METAL_ARCHIVE_SEED` export in `Halo3Launcher`.
- **[`tests/test_metal_backend.mm`](../tests/test_metal_backend.mm)**:
  - Added `test_binary_archive_bundle_seeding()` verifying missing/smaller destination seeding, larger destination preservation, and `0` `serializeToURL` errors.

---

## 4. Before / After Metrics (`2304x1280`, `RES_SCALE=2`, Isolated `HOME`)

### 4.1 `010_jungle` (`40s`, `DUMP_EVERY=10`)

| Metric | Baseline `HEAD` (`40s`, `tmp_c18_diag_home`) | Post-Fix Cold Seed (`40s`, `tmp_c18_pso_home`) | Post-Fix Warm (`40s`, `13,999,136` B `metal_pso.metallib`) | Post-Fix `Halo3.app` Warm (`40s`, `15.2M` + `3` shards) | Cold `PIPELINE_CACHE=0` (`40s`, system shader cache warm) |
| --- | ---: | ---: | ---: | ---: | ---: |
| `serializeToURL error` | **`3`** | **`0`** | **`0`** | **`0`** | `0` |
| `failed` | **`3`** | **`0`** | **`0`** | **`0`** | `0` |
| `XPC_ERROR` / crashes | `0` / `0` | `0` / `0` | `0` / `0` | `0` / `0` | `0` / `0` |
| `FIRST_NONZERO_LATENCY_S` | `13.373s` | `15.025s` | **`5.903s`** (`-9.122s`, **`2.55x`**) | **`6.132s`** (`-8.893s`, **`2.45x`**) | `6.724s` |
| `COMPLETE_FRAMES` (`truncated`) | `27` (`0`) | `34` (`0`) | **`71`** (`0`, **`2.09x`**) | **`58`** (`0`, **`1.71x`**) | `63` (`0`) |
| `NONZERO_FRAMES` | `26/27` | `33/34` | **`70/71`** | **`57/58`** | `62/63` |
| On-disk archive size | `579,824` B *(truncated)* | `13,999,136` B | `13,999,136` B | `15,191,392` B + shards | `0` B |

*(Note: On `Halo3.app` first-ever launch into a brand-new `tmp_c18_pso_home` with `010_jungle`, `task-351` also passed with `0` errors and `31` complete frames; second launch in `task-357` dropped `FIRST_NONZERO_LATENCY_S` from `23.210s` to **`6.132s`** once `cache1` and MTLCompilerService system state were initialized.)*

### 4.2 `mainmenu` (`30s`, `DUMP_EVERY=10`)

| Metric | Cold `PIPELINE_CACHE=0` (`tmp_c18_pso_home_mm_cold`) | `Halo3.app` 1st-Launch Auto-Seed (`tmp_c18_pso_home`) | `Halo3.app` Warm 2nd Launch (`tmp_c18_pso_home`) |
| --- | ---: | ---: | ---: |
| `serializeToURL error` / `failed` | `0` / `0` | **`0` / `0`** | **`0` / `0`** |
| `FIRST_NONZERO_LATENCY_S` | `2.486s` | `18.295s` *(first-launch copy + init)* | **`2.243s`** (`-0.243s`, **`1.11x`**) |
| `COMPLETE_FRAMES` (`NONZERO_FRAMES`) | `67` (`66/67`) | `30` (`29/30`) | **`68`** (`67/68`) |
| Seeded files | — | `15,191,392` B + `.d1` (`5,584,112` B) + `.d2` (`3,286,336` B) | Loaded `15,191,392` B + `2` shards |

---

## 5. Verification Checklist

- **Full Stage-1 Build (`HALO3_BUILD_ROOT="$PWD/build" bash tools/build_stage1_darwin.sh`):** `1212/1212` ready (`0` failed, `0` stubs).
- **Pre-Warm Script (`bash tools/prewarm_pso_cache.sh`):** `010_jungle` (`0/0/0/0`), `005_intro` (`0/0/0/0`), `mainmenu` (`0/0/0/0`) — generated `15,191,392` B + `5,584,112` B + `3,286,336` B archives cleanly.
- **App Bundle (`tools/package_macos_app.sh`):** `build/Halo3.app` (`109M`), `codesign --verify --deep --strict` **PASS**, `0` `/opt/local/` dylib refs.
- **Unit & Runtime Suites:**
  - `bash tests/run_metal_backend_test.sh` — **PASS** (occlusion, D24S8, `MTLBinaryArchive` persistence, depth-only/zero-color-write zero-errors, bundle seeding).
  - `bash tests/run_darwin_core_tests.sh` — **ALL DARWIN CORE TESTS PASSED**.
  - `bash tests/run_darwin_c2_tests.sh` — **ALL DARWIN C2 TESTS PASSED**.
