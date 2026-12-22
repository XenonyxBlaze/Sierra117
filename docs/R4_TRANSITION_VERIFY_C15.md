# R4 End-to-End Menu-to-Campaign Transition Verification Plan — Cycle 15 (`feat/c15-transition-verify`)

**Worktree / Branch:** `worktrees/c15-transition-verify` (`feat/c15-transition-verify`)  
**Automated Harness:** [`tests/run_transition_verify_c15.sh`](../tests/run_transition_verify_c15.sh)  
**Read-Only Reference Harnesses:** [`tests/run_menu_nav_c8.sh`](../tests/run_menu_nav_c8.sh), [`tests/run_highres_verify_c10.sh`](../tests/run_highres_verify_c10.sh)  
**Related Design & Trace Docs:** [`docs/R4_INPUT_NAV_C8.md`](R4_INPUT_NAV_C8.md), [`docs/R4_HIGHRES_BENCH_C10.md`](R4_HIGHRES_BENCH_C10.md), [`docs/R4_INTRO_CUTSCENE_C13.md`](R4_INTRO_CUTSCENE_C13.md)

---

## 1. Purpose & Verification Objectives

Prior cycles verified `mainmenu.map` → `CAMPAIGN LOBBY` navigation (`Cycle 8`, `1152x640`) and direct-probed `005_intro.map` (*Arrival*) cutscene/training rendering (`Cycle 13`, `HALO3_PROBE_MAP=005_intro` at `2304x1280`) in isolation.

For Cycle 15, [`tests/run_transition_verify_c15.sh`](../tests/run_transition_verify_c15.sh) verifies the **live, un-probed end-to-end player flow** at `2304x1280` (`RES_SCALE=2`) using unified `halo3_shaders.{pack,h3msl}`:

1. **Natural `mainmenu.map` Boot (No `HALO3_PROBE_MAP`):** explicitly unsets `HALO3_PROBE_MAP` and `HALO3_PROBE_INSERTION` via `env -u` so `./build/halo3` boots organically into `mainmenu.map` (`HALO3_SKIP_INTRO=1` skips only the `intro_60.bik` startup splash).
2. **Deterministic Initial Cursor State (`HOME_DIR`):** runs with isolated `HOME="$PWD/build/tmp_c15_trans_home"` and removes `preferences.dat` (and `console.lock`) before each launch so the main menu cursor deterministically starts on `START SOLO GAME` rather than resuming a prior lobby selection.
3. **Unified Shader Pack Resolution:** auto-discovers `halo3_shaders.{pack,h3msl}` from `$(dirname "$BIN")/`, `build/`, `build/shaders/`, `build/shader-sweep/`, `shaders/`, or `local/shaders/`, or accepts explicit `SHADER_PACK` / `SHADER_PACK_MSL` overrides (leaving env vars unset to test runtime auto-discovery if no local candidate path matches).
4. **Live `mainmenu` → `CAMPAIGN LOBBY` → `005_intro.map` Transition:** drives scripted controller events through `CAMPAIGN`, `START GAME`, and `005_intro`'s opening black fade (`010la_jungle_intro_01` → `010la_jungle_intro_02` / `look_training`).
5. **Frame & Log Verification:** validates `2304x1280` P6 `.ppm` completeness, non-zero frames, visual transition spikes, lifecycle transitions, `005_intro` load/switch markers, zero fatal errors (`XPC_ERROR`, `SIGILL`, `SIGSEGV`, `SIGABRT`, `called inside render pass`), and clean `SIGTERM` shutdown (`SIGTERM_EXIT=clean`).

---

## 2. Scripted Input Timeline & Configuration

Default harness settings:

- **`DURATION=70`**, **`DUMP_EVERY=10`**, **`RES_SCALE=2`** (`2304x1280`), **`HEADLESS=1`**, **`SKIP_INTRO=1`**, **`PIPELINE_CACHE=1`**
- **`HALO3_INPUT_SCRIPT="18000:down:80,20000:space:100,24000:space:100,45000:space:100,50000:space:100"`**

| Script Timestamp | Key → Controller Action | Hold (ms) | Expected UI / Engine Transition |
|---:|---|---:|---|
| `0–18,000 ms` | *(boot & shader precompile)* | — | Natural `mainmenu.map` boot; cursor on `START SOLO GAME` |
| `18,000 ms` | `down` → `PORT_XINPUT_DPAD_DOWN` (`20`) | `80` | Single-step menu move (under ~150 ms auto-repeat threshold): `START SOLO GAME` → `CAMPAIGN` |
| `20,000 ms` | `space` → `PORT_XINPUT_A` (`accept`) | `100` | Enters `CAMPAIGN LOBBY` (`MISSION: ARRIVAL`); logs `life cycle: none -> pre-game lobby` |
| `24,000 ms` | `space` → `PORT_XINPUT_A` (`accept`) | `100` | Activates `START GAME`; logs `life cycle: pre-game lobby -> in-game` and loads `005_intro` |
| `45,000 ms` | `space` → `PORT_XINPUT_A` (`skip_cinematic`) | `100` | Skips `005_intro` opening `010la_jungle_intro_01` black fade after map load settles |
| `50,000 ms` | `space` → `PORT_XINPUT_A` (`skip_cinematic`) | `100` | Safety follow-up skip into `010la_jungle_intro_02` / `look_training` 3D rendering |
| `70,000 ms` | `SIGTERM` | — | Clean shutdown (`SIGTERM_EXIT=clean`) |

---

## 3. Pass/Fail Criteria & Output Artifacts

`tests/run_transition_verify_c15.sh` writes `boot.log`, `frame_*.ppm`, `timing.env`, and `summary.json` into `OUT_DIR` (default `build/frames_c15_transition`), prints a **Transition Milestones** report, and exits `0` only if all checks pass:

- **Frame & Resolution Checks:** `COMPLETE_FRAMES >= 1`, `NONZERO_FRAMES >= 1`, and `RENDERED_RES == EXPECTED_RES` (`2304x1280` at `RES_SCALE=2`).
- **Lifecycle & Map Milestones in `boot.log`:**
  - `life cycle: none -> pre-game lobby` present
  - `life cycle: pre-game lobby -> in-game` present
  - `005_intro` referenced in `boot.log`
- **Log Health & Shutdown:**
  - `XPC_ERROR == 0`, `SIGILL == 0`, `SIGSEGV == 0`, `SIGABRT == 0`, `called inside render pass == 0` (also reports `occlusion`, `UNIMPL`, and `failed` counts)
  - `SIGTERM_EXIT == clean` (for live runs)

---

## 4. Recommended Coordinator Commands (Post-Merge on `main`)

```bash
# 1. Default 2304x1280 (RES_SCALE=2) end-to-end headless transition test (auto-discovers halo3_shaders.{pack,h3msl})
bash tests/run_transition_verify_c15.sh

# 2. Explicit unified shader pack override
SHADER_PACK=build/halo3_shaders.pack SHADER_PACK_MSL=build/halo3_shaders.h3msl \
  bash tests/run_transition_verify_c15.sh

# 3. Clean isolated HOME from scratch (re-initializes cache0/cache1 partitions)
CLEAN_HOME=1 bash tests/run_transition_verify_c15.sh

# 4. Windowed Cocoa CAMetalLayer spot-check at 2304x1280
HEADLESS=0 OUT_DIR=build/frames_c15_transition_win bash tests/run_transition_verify_c15.sh

# 5. Offline re-analysis of an existing capture directory
OUT_DIR=build/frames_c15_transition bash tests/run_transition_verify_c15.sh --analyze-only
```

---

## 5. Coordinator Post-Merge Verification Results

> **Status:** **PASSED — Seamless `mainmenu.map` → `CAMPAIGN LOBBY` → `START GAME` → `005_intro.map` (*Arrival*) transition verified at `2304x1280` (`RES_SCALE=2`) with auto-discovered unified `halo3_shaders.{pack,h3msl}`!**

### 5.1 Run Summary

| Parameter | Observed Value |
|---|---|
| `SHADER_PACK` / `SHADER_PACK_MSL` | Auto-discovered `./build/shader-sweep-all/halo3_shaders.{pack,h3msl}` |
| `COMPLETE_FRAMES` / `NONZERO_FRAMES` | `114` / **`112/114`** |
| `RENDERED_RES` (`EXPECTED_RES=2304x1280`) | **`2304x1280`** (`RES_VERIFIED=1`) |
| `FIRST_NONZERO_FRAME` / `FIRST_NONZERO_LATENCY_S` | `frame_0010.ppm` / **`5.492s`** |
| `SIGTERM_EXIT` | **`clean`** |

### 5.2 Transition Milestones & Visual Spikes

| Milestone | Status | Frame / Log Evidence |
|---|---|---|
| `[1]` Natural `mainmenu.map` boot (no `HALO3_PROBE_MAP`) | **OK** | `frame_0010.ppm`..`0380.ppm` (`2304x1280`, Main Menu) |
| `[2]` Scripted D-Pad `down` (`START SOLO GAME` → `CAMPAIGN`) | **OK** | `frame_0380 -> 0390`: `94.92%` pixel delta |
| `[3]` `life cycle: none -> pre-game lobby` (`CAMPAIGN LOBBY`) | **OK** | `frame_0450.ppm`: 3D Chief + Arbiter, `Arrival on Normal` |
| `[4]` `life cycle: pre-game lobby -> start game -> in game` | **OK** | Logged all 3 lifecycle transitions cleanly |
| `[5]` `005_intro` map & unified shader load | **OK** | `frame_0600`..`0750`: loading / visor diagnostic sweep |
| `[6]` Post-skip `005_intro` 3D rendering | **OK** | `frame_0900`..`1130`: `100.00%` nonzero, `~22,895` colors, `mean_lum=41.37` |

### 5.3 `boot.log` Health Counts

| Pattern | Count | Target |
|---|---:|---:|
| `XPC_ERROR` | **`0`** | `0` |
| `occlusion` | **`0`** | `0` |
| `SIGILL` | **`0`** | `0` |
| `SIGSEGV` | **`0`** | `0` |
| `SIGABRT` | **`0`** | `0` |
| `called inside render pass` | **`0`** | `0` |
| `UNIMPL` | **`0`** | `0` |

### 5.4 Visual Frame Inspection Notes

- `c15_trans_0450.png`: Crisp `2304x1280` 3D `CAMPAIGN LOBBY` with Chief & Arbiter, `Arrival on Normal`, `"The game starts in 5 seconds."`
- `c15_trans_0750.png`: *Arrival* jungle clearing visor diagnostic sweep
- `c15_trans_0980.png`: Sgt. Johnson & Marine Tech holding glowing red PDA in sunlit jungle
- `c15_trans_1130.png`: `"Use RS to look up"` in-game HUD prompt rendered crisply over the scene

---

## 6. Pre-Merge Harness Validation (`feat/c15-transition-verify`)

- `bash -n tests/run_transition_verify_c15.sh`: **`SYNTAX_OK`**
- `./tests/run_transition_verify_c15.sh --help`: **PASS** (exit `0`, prints usage and environment contract)
- Synthetic `--analyze-only` smoke test (`16x16` P6 `.ppm` + mock `boot.log` in a temporary directory, removed after run): **PASS** (`COMPLETE_FRAMES=3`, `NONZERO_FRAMES=2/3`, all 6 transition milestones and `summary.json` emission verified)
