# R4 Post-Spawn SIGSEGV Root Cause & 90s Long-Run Stability Verification — Cycle 17 (`feat/post-spawn-sigsegv-fix`)

**Worktree / Branch:** `worktrees/post-spawn-sigsegv-fix` (`feat/post-spawn-sigsegv-fix`)  
**Automated Harness:** [`tests/run_longrun_c17.sh`](../tests/run_longrun_c17.sh)  
**Fix Files:** [`port/sdk/runtime/ms_libc_darwin64.map`](../port/sdk/runtime/ms_libc_darwin64.map), [`port/sdk/runtime/port_msabi_darwin.c`](../port/sdk/runtime/port_msabi_darwin.c)  
**Reference Docs & Harnesses:** [`docs/R4_MP_TRANSITION_C16.md`](R4_MP_TRANSITION_C16.md), [`tests/run_mp_transition_c16.sh`](../tests/run_mp_transition_c16.sh), [`tests/run_transition_verify_c15.sh`](../tests/run_transition_verify_c15.sh)

---

## 1. Reproduction of the Cycle 16 Late-Match `SIGSEGV`

Running [`tests/run_mp_transition_c16.sh`](../tests/run_mp_transition_c16.sh) against the pre-fix `/Users/ibm/projects/halo3/halo-3-macos/build/halo3` binary with `DURATION=90`, isolated `HOME="/Users/ibm/projects/halo3/halo-3-macos/build/tmp_c17_sigsegv_home"`, and `HALO3_METAL_ARCHIVE="$HOME/sigsegv.metallib"` reproduced the exact crash observed in Cycle 16:

- **Exit behavior:** Process `75758` exited early at **`69.284s`** (`SIGTERM_EXIT=early_exit`) after reaching `frame_0960.ppm` (`97` complete frames, `96/97` non-zero `2304x1280`) post-spawn inside `zanzibar.map` (*Last Resort*).
- **Crash log (`boot.log`):**
  ```text
  port: signal SIGSEGV at address 0x0000000000000000
  port: at 0x0000000009d72999, frames: 0x0000000009d7250f 0x0000000009c74423 0x0000000000000000
  port: stack: 0x00007ff7b69fa390 0x0000000009d7250f 0x692f73726573552f 0x656a6f72702f6d62 ...
  ```
- **Stack ASCII:** `0x692f73726573552f ...` decodes little-endian to `"/Users/ibm/projects/halo3/halo-3-macos/build/tmp_c17_sigsegv_home/Library/Application Support/halo3\0"`, matching the Cycle 16 stack signature (`...999` crash RIP offset modulo `0x1000` and `.../Library/Application Support/halo3` on the stack).

---

## 2. Root Cause Analysis

### 2.1 Exact Symbolization (`ASLR slide = 0x94de000`)

Subtracting the run's ASLR slide `0x94de000` from the crash RIP and frame chain resolves directly into `build/halo3`:

| Runtime Address | Unslid VA | Symbol + Offset | Source Location |
|---|---|---|---|
| `0x09d72999` | `0x894999` | `_port_join_subpath + 0xf9` | `halo-3-reloaded/port/sdk/kernel/storage.c` (`movdqu %xmm4, (%rdi,%rcx)` with `%rdi == 0`) |
| `0x09d7250f` | `0x89450f` | `_port_storage_data_file + 0x6f` | `halo-3-reloaded/port/sdk/kernel/storage.c:192` |
| `0x09c74423` | `0x796423` | `?bot_play_log_on@?A0xEA6A4597@@YA_NXZ + 0x83` | `halo-3-reloaded/port/sdk/online/mp_bots.cpp:6163` |

### 2.2 Calling-Convention (ABI) Mismatch Across `halo3_sdk` (MS-ABI) ↔ `halo3_runtime` (SysV ABI)

1. `halo-3-reloaded/port/sdk/online/mp_bots.cpp` is compiled as an `sdk` unit under **Win64 MS-ABI** (`%rcx`, `%rdx`, `%r8`, `%r9`), whereas `halo-3-reloaded/port/sdk/kernel/storage.c` is compiled as a `runtime` unit under **Darwin SysV AMD64 ABI** (`%rdi`, `%rsi`, `%rdx`, `%rcx`, `%r8`, `%r9`).
2. `halo-3-reloaded/port/sdk/kernel/storage.h:31` declares:
   ```c
   int port_storage_data_file(const char *name, char host_path[PORT_STORAGE_PATH]);
   ```
   **without** `PORT_MS_ABI`, unlike its sibling functions (`port_storage_data_read`, `port_storage_data_write`, `port_storage_data_set_aside`, `port_storage_data_remove`).
3. Once a live MP match on `zanzibar.map` completes bot navigation/vantage scoring (~25–35 s post-spawn), `bot_tele_on()` invokes `bot_play_log_on()` (`mp_bots.cpp:6163`), which calls `port_storage_data_file("bot_logs.on", path)` in MS-ABI (`%rcx = "bot_logs.on"`, `%rdx = &path`).
4. Before that call, `bot_play_log_on()` executed `xorl %esi, %esi` (`0x7963c1` / `0x7963fe`), leaving **`%rsi = 0`**. Meanwhile `%rdi` still held a non-empty pointer from the preceding call sequence.
5. `_port_storage_data_file` read its SysV parameters (`%rdi` = `name`, `%rsi` = `host_path = NULL`), allocated `char base[1024]` on its stack, populated `base` with `"$HOME/Library/Application Support/halo3"` via `port_resolve_data_root(base)`, and called `port_join_subpath(NULL, base, name)` — triggering an immediate `movdqu %xmm4, (%rdi,%rcx)` write fault at `0x0000000000000000` with `base` still on the stack.

### 2.3 Full Cross-ABI Audit (552 Symbols)

Auditing all `552` cross-ABI symbol references between MS-ABI objects (`redef_objects.txt`) and SysV host objects (`host_objects.txt`) in `build/stage1-darwin` uncovered **one additional** shared `halo-3-reloaded` helper whose header omits `PORT_MS_ABI`:

- `halo-3-reloaded/port/sdk/online/live.h:93` (`live.c:931`): `int port_live_user_signed_in(unsigned int user_index);` — called in MS-ABI by `halo-3-reloaded/port/sdk/online/xlive_offline.cpp:1863`, while its SysV definition reads `%edi` instead of `%ecx`.

All other cross-ABI symbols already carried `PORT_MS_ABI` (or `WINAPI`/`___ms_*` forwarders).

---

## 3. Fix & Build Verification

Because `../halo-3-reloaded` is shared read-only upstream source (and SysV host callers in `storage.c`, `content.c`, `port_config.c`, `profiles.c`, `lan.c`, `bot_registry.c`, `live.c`, `xam.c`, `guide.c`, and `vulkan_device.cpp` also call `port_storage_data_file` and `port_live_user_signed_in` directly using SysV ABI), the fix uses `halo-3-macos`'s existing `llvm-objcopy --redefine-syms` MS-ABI bridge mechanism:

1. **[`port/sdk/runtime/ms_libc_darwin64.map`](../port/sdk/runtime/ms_libc_darwin64.map):** added:
   - `_port_live_user_signed_in ___ms_port_live_user_signed_in`
   - `_port_storage_data_file ___ms_port_storage_data_file`
   Redirecting only MS-ABI (`halo3_game`, `halo3_sdk`, `halo3_extra`) objects while leaving all SysV host objects (`halo3_runtime`, `halo3_data`, `halo3_gpu`, `halo3_gpu_mm`) calling the native SysV symbols.
2. **[`port/sdk/runtime/port_msabi_darwin.c`](../port/sdk/runtime/port_msabi_darwin.c):** added `PORT_MS_ABI` trampolines `__ms_port_storage_data_file` and `__ms_port_live_user_signed_in` (automatically compiled as a `runtime` unit by `tools/build_stage1_darwin.sh`, and kept separate from `libc_msabi_darwin.c` so standalone C2 runtime unit tests in `tests/run_darwin_c2_tests.sh` do not require `storage.c` / `live.c`).

### Build & Unit Test Checks
- `bash tools/build_stage1_darwin.sh`: **`1212/1212` ready (`0 failed`)**, **`0` stubs**, linked `/Users/ibm/projects/halo3/halo-3-macos/build/halo3` (`Mach-O 64-bit executable x86_64`).
- Verified `otool -tv` on rebuilt `build/halo3`: `bot_play_log_on` (`0x79641e`) now calls `___ms_port_storage_data_file` (`0x8f55b0`), and `___ms_port_live_user_signed_in` (`0x8f5650`) is present with MS-ABI register preservation.
- `bash tests/run_darwin_c2_tests.sh`: **`ALL DARWIN C2 TESTS PASSED`**.
- Post-fix re-run of the Cycle 16 reproducer (`DURATION=90` with `tmp_c17_sigsegv_home` / `sigsegv.metallib` into `frames_c17_sigsegv_repro_fixed`): completed **`140` complete frames** (`139/140` non-zero `2304x1280`, `frame_1390.ppm` `mean_lum=69.97`), **`SIGTERM_EXIT=clean`**, and zero `port: signal SIGSEGV` occurrences in `boot.log` (note: `run_mp_transition_c16.sh`'s unanchored `SIGSEGV` substring regex matched the `"sigsegv.metallib"` filename in Metal archive warnings).

---

## 4. Cycle 17 90s Long-Run Verification (`tests/run_longrun_c17.sh`)

Executed `bash tests/run_longrun_c17.sh` (`DURATION=90`, `RES_SCALE=2` / `2304x1280`, `HEADLESS=1`, `PIPELINE_CACHE=1`, isolated `HOME` & `HALO3_METAL_ARCHIVE` per scenario, natural `mainmenu.map` boot with `HALO3_PROBE_MAP` unset, auto-discovered `./build/shader-sweep-all/halo3_shaders.{pack,h3msl}`) — **PASS (`exit 0`)**:

| Metric | Custom Games MP (`zanzibar.map`) | Campaign (`005_intro.map`) |
|---|---|---|
| Scenario Flow | `mainmenu` → `CUSTOM GAMES` → `Slayer` (*Last Resort*) | `mainmenu` → `CAMPAIGN` → *Arrival* |
| Isolated `HOME` | `build/tmp_c17_longrun_mp_home` | `build/tmp_c17_longrun_campaign_home` |
| `ELAPSED_S` | **`90.026s`** | **`90.057s`** |
| `IN_GAME_WALL_S` / `POST_SPAWN_S` | `38.120s` / **`51.906s`** | `30.225s` / **`59.832s`** |
| `COMPLETE_FRAMES` (`truncated`) | **`151`** (`0`) | **`91`** (`0`) |
| `NONZERO_FRAMES` (`tail_nonzero`) | **`150/151`** (`5/5`) | **`89/91`** (`5/5`) |
| `RENDERED_RES` (`RES_VERIFIED`) | **`2304x1280`** (`1`) | **`2304x1280`** (`1`) |
| `FIRST_NONZERO_FRAME` (`LATENCY_S`) | `frame_0010.ppm` (`3.888s`) | `frame_0010.ppm` (`4.279s`) |
| Final Frame (`nz_pct` / `mean_lum` / `unique`) | `frame_1500.ppm`: `100.00%` / `69.23` / `~24,783` | `frame_0900.ppm`: `100.00%` / `41.62` / `~22,925` |
| Lifecycle Transitions | `none -> pre-game lobby -> start game -> in game` | `none -> pre-game lobby -> start game -> in game` |
| `SIGSEGV` / `SIGILL` / `SIGABRT` | **`0` / `0` / `0`** | **`0` / `0` / `0`** |
| `XPC_ERROR` / `occlusion` / `called inside render pass` | **`0` / `0` / `0`** | **`0` / `0` / `0`** |
| `SIGTERM_EXIT` | **`clean`** | **`clean`** |

> [!NOTE]
> In `campaign_005_intro`, `frame_0000.ppm` is the pre-render buffer and `frame_0440.ppm` corresponds to the normal map-load black fade before `010la_jungle_intro_01`; all frames from `frame_0480.ppm` through `frame_0900.ppm` (`59.832s` post-spawn) rendered non-zero `2304x1280` frames. Combined summary artifact written to `/Users/ibm/projects/halo3/halo-3-macos/build/frames_c17_longrun/summary.json`.

---

## 5. Usage Examples

```bash
# Full Cycle 17 90s verification (Custom Games MP zanzibar + Campaign 005_intro)
bash tests/run_longrun_c17.sh

# Run only Custom Games MP or Campaign
bash tests/run_longrun_c17.sh --mp-only
bash tests/run_longrun_c17.sh --campaign-only

# Clean isolated homes from scratch
CLEAN_HOME=1 bash tests/run_longrun_c17.sh

# Offline re-analysis of existing capture directory
bash tests/run_longrun_c17.sh --analyze-only
```
