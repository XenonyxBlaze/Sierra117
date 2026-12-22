# R4 End-to-End Main Menu to Custom Games (MP) Transition Verification — Cycle 16 (`feat/custom-games-transition`)

**Worktree / Branch:** `worktrees/custom-games-transition` (`feat/custom-games-transition`)  
**Automated Harness:** [`tests/run_mp_transition_c16.sh`](../tests/run_mp_transition_c16.sh)  
**Reference Harnesses & Docs:** [`tests/run_transition_verify_c15.sh`](../tests/run_transition_verify_c15.sh), [`docs/R4_TRANSITION_VERIFY_C15.md`](R4_TRANSITION_VERIFY_C15.md), [`docs/R4_INPUT_NAV_C8.md`](R4_INPUT_NAV_C8.md)

---

## 1. Purpose & Verification Objectives

Following Cycle 15's un-probed `mainmenu.map` → `CAMPAIGN LOBBY` → `005_intro.map` (*Arrival*) campaign verification, Cycle 16 verifies the **live, un-probed end-to-end Custom Games multiplayer flow** at `2304x1280` (`RES_SCALE=2`) using the unified all-23-maps `halo3_shaders.{pack,h3msl}` shader pack:

1. **Natural `mainmenu.map` Boot (No `HALO3_PROBE_MAP`):** explicitly unsets `HALO3_PROBE_MAP`, `HALO3_PROBE_INSERTION`, `HALO3_SHADER_PACK`, and `HALO3_SHADER_PACK_MSL` via `env -u`, exercising `port_auto_discover_env()` (`./build/shader-sweep-all/halo3_shaders.{pack,h3msl}`) and `HALO3_SKIP_INTRO=1`.
2. **Deterministic Initial Cursor State (`HOME_DIR` & `METAL_ARCHIVE`):** runs with isolated `HOME="$PWD/build/tmp_c16_mp_home"`, `HALO3_METAL_ARCHIVE="$HOME_DIR/mp.metallib"`, and deletes `cache0/preferences.dat` and `console.lock` prior to launch so the main menu cursor always starts on row 0 (`START SOLO GAME`).
3. **Exact 3-Row Custom Games Navigation:** uses `HALO3_INPUT_SCRIPT` (`:down:80` x3) to step `START SOLO GAME` → `CAMPAIGN` → `MATCHMAKING` → `CUSTOM GAMES`, enter `CUSTOM GAMES LOBBY` (`MAP: LAST RESORT`, `GAME: SLAYER`), wait for lobby map precaching (`Loading...` → `Ready`), activate `START GAME`, and spawn into the live multiplayer match on `zanzibar.map` (*Last Resort*).
4. **Frame & Log Verification:** checks P6 `.ppm` completeness, `2304x1280` resolution (`RES_VERIFIED=1`), visual transition spikes (`>= 15%`), 3 D-Pad down events (`20`), `life cycle: none -> pre-game lobby -> start game -> in game`, zero fatal errors (`XPC_ERROR=0`, `occlusion=0`, `SIGILL=0`, `SIGSEGV=0`, `SIGABRT=0`, `called inside render pass=0`), and `SIGTERM_EXIT=clean`, emitting `summary.json`.

---

## 2. Scripted Input Timeline & Timing Findings

Default harness configuration (`tests/run_mp_transition_c16.sh`):

- **`DURATION=65`**, **`DUMP_EVERY=10`**, **`RES_SCALE=2`** (`2304x1280`), **`HEADLESS=1`**, **`SKIP_INTRO=1`**, **`PIPELINE_CACHE=1`**
- **`HOME_DIR="$PWD/build/tmp_c16_mp_home"`**, **`METAL_ARCHIVE="$HOME_DIR/mp.metallib"`**
- **`HALO3_INPUT_SCRIPT="18000:down:80,19500:down:80,21000:down:80,23000:space:100,32000:space:150,38000:space:150"`**

| Script Timestamp | Key → Controller Action | Hold (ms) | Observed Engine / UI Transition |
|---:|---|---:|---|
| `0–18,000 ms` | *(boot & shader init)* | — | Natural `mainmenu.map` boot; cursor on `START SOLO GAME` |
| `18,000 ms` | `down` → `PORT_XINPUT_DPAD_DOWN` (`20`) | `80` | `START SOLO GAME` → `CAMPAIGN` |
| `19,500 ms` | `down` → `PORT_XINPUT_DPAD_DOWN` (`20`) | `80` | `CAMPAIGN` → `MATCHMAKING` |
| `21,000 ms` | `down` → `PORT_XINPUT_DPAD_DOWN` (`20`) | `80` | `MATCHMAKING` → `CUSTOM GAMES` (`c16_mp_0480.png`) |
| `23,000 ms` | `space` → `PORT_XINPUT_A` (`accept`) | `100` | Enters `CUSTOM GAMES LOBBY` (`life cycle: none -> pre-game lobby`); begins preloading `Last Resort` (`Loading... 43%`, `c16_mp_0560.png`) |
| `32,000 ms` | `space` → `PORT_XINPUT_A` (`accept`) | `150` | Activates `START GAME` once `Ready`; begins 5-second countdown (`c16_mp_0720.png`) |
| `38,000 ms` | `space` → `PORT_XINPUT_A` (`accept`) | `150` | Follow-up / countdown-decrement safety press; transitions `pre-game lobby -> start game -> in game` and loads `zanzibar.map` |
| `65,000 ms` | `SIGTERM` | — | Clean shutdown (`SIGTERM_EXIT=clean`) |

> [!NOTE]
> **Why `32000:space:150,38000:space:150` replaces `28000:space:100`:**
> Initial testing with `28000:space:100` (`DURATION=70`) entered `CUSTOM GAMES LOBBY` cleanly (`life cycle: none -> pre-game lobby`), but `START GAME` remained disabled (`Loading... 40%`..`93%` while `zanzibar.map` precached) past `28,000 ms`, so `28000:space:100` did not trigger the countdown. Moving the start trigger to `32000:space:150` with a `38000:space:150` follow-up reliably catches `Ready` (`game_start_status == 5`) and transitions into gameplay.

---

## 3. Verification Results (`/Users/ibm/projects/halo3/halo-3-macos`)

Executed default `bash tests/run_mp_transition_c16.sh` inside `/Users/ibm/projects/halo3/halo-3-macos` against shared prebuilt `./build/halo3`, `local/disc`, and auto-discovered `./build/shader-sweep-all/halo3_shaders.{pack,h3msl}` (**PASS**, exit `0`):

### 3.1 Run Summary (`build/frames_c16_mp_transition/summary.json`)

| Metric | Observed Value |
|---|---|
| `SHADER_PACK` / `SHADER_PACK_MSL` | Auto-discovered `./build/shader-sweep-all/halo3_shaders.{pack,h3msl}` (`8341 translated shaders / 2896 modules`) |
| `COMPLETE_FRAMES` / `NONZERO_FRAMES` | **`121`** (`truncated=1` at `SIGTERM` boundary on `frame_1210.ppm`) / **`119/121`** |
| `RENDERED_RES` (`EXPECTED_RES=2304x1280`) | **`2304x1280`** (`RES_VERIFIED=1`) |
| `FIRST_NONZERO_FRAME` / `FIRST_NONZERO_LATENCY_S` | `frame_0010.ppm` / **`3.680s`** |
| `ELAPSED_S` / `SIGTERM_EXIT` | `65.193s` / **`clean`** |

### 3.2 Transition Milestones & Visual Spikes

| Milestone | Status | Frame / Log Evidence |
|---|---|---|
| `[1]` Natural `mainmenu.map` boot (no `HALO3_PROBE_MAP`) | **OK** | `frame_0010.ppm`..`0480.ppm` (`2304x1280`, Main Menu) |
| `[2]` Unified shader pack auto-discovery | **OK** | `8341 translated shaders / 2896 modules` logged in `boot.log` |
| `[3]` Scripted D-Pad `down` x3 (`START SOLO GAME` → `CUSTOM GAMES`) | **OK** | `dpad_down_events=3`; `frame_0480 -> 0490`: `96.67%` delta (`c16_mp_0480.png`) |
| `[4]` `life cycle: none -> pre-game lobby` (`CUSTOM GAMES LOBBY`) | **OK** | `accept_events=3`; `frame_0490 -> 0500`: `83.50%` delta (`c16_mp_0560.png`, `c16_mp_0720.png`) |
| `[5]` `life cycle: pre-game lobby -> start game -> in game` | **OK** | All 3 lifecycle lines logged; `frame_0820 -> 0830 -> 0840`: `54.58%` / `83.53%` spikes |
| `[6]` Live spawned MP match (`zanzibar.map` / *Last Resort*) | **OK** | `frame_0840.ppm`..`1200.ppm`: `100.00%` nonzero, `mean_lum=67.71`, `unique~24,575` |

### 3.3 `boot.log` Health Counts

| Pattern | Count | Target |
|---|---:|---:|
| `XPC_ERROR` | **`0`** | `0` |
| `occlusion` | **`0`** | `0` |
| `SIGILL` | **`0`** | `0` |
| `SIGSEGV` | **`0`** | `0` |
| `SIGABRT` | **`0`** | `0` |
| `called inside render pass` | **`0`** | `0` |
| `UNIMPL` | **`0`** | `0` |

### 3.4 Visual Inspection (`c16_mp_*.png`)

Converted and inspected `2304x1280` PNGs in `/Users/ibm/.gemini/antigravity/brain/28d31db3-f125-4e03-b15f-c2e5f55b2978/scratch/`:

- `c16_mp_0480.png`: Main Menu (`HALO 3` / `BUNGIE` over Ark backdrop) with orange highlight cleanly positioned on **`CUSTOM GAMES`** (3 steps below `START SOLO GAME`).
- `c16_mp_0560.png`: **`CUSTOM GAMES LOBBY`** (`NETWORK: LOCAL`, `GAME: SLAYER`, `MAP: LAST RESORT`, Chief + Arbiter 3D models, `"Loading... 43%"` precache bar over *Last Resort* preview).
- `c16_mp_0720.png`: **`CUSTOM GAMES LOBBY`** countdown active (`"Press (X) to cancel the countdown. The game starts in 4 seconds."`).
- `c16_mp_0840.png`: Live first-person spawn on **`zanzibar.map` (*Last Resort*)** with `"Slayer — Kill the enemy"` banner, Assault Rifle (`32` / `64`), `2` frag grenades, motion tracker (`25m`), and `Slayer 0` HUD.
- `c16_mp_1040.png` & `c16_mp_1200.png`: Sustained crisp `2304x1280` live MP gameplay inside *Last Resort* (rotating turbine wheel, Battle Rifle wall pickup, clean lighting/shadows, zero rendering glitches).

> [!WARNING]
> **Observed Late-Match `SIGSEGV` Beyond `DURATION=65` (Warm `mp.metallib`):**
> During an earlier `DURATION=75` run that reached `frame_1210` (~32 s after spawning into *Last Resort*), the process exited early at ~72–74 s with `port: signal SIGSEGV at address 0x0000000000000000` (`port: at 0x000000000e2ee999`, stack containing `.../Library/Application Support/halo3`), whereas a prior `DURATION=75` run that reached `frame_1050` (~25 s post-spawn) and two `DURATION=65` runs (`frame_1040`, `frame_1200`) all exited cleanly with `SIGSEGV=0` and `SIGTERM_EXIT=clean`. Worth investigating in runtime storage/film-flush code in a future cycle.

---

## 4. Usage Examples

```bash
# Default 2304x1280 (RES_SCALE=2) Custom Games MP transition test
bash tests/run_mp_transition_c16.sh

# Clean isolated HOME from scratch
CLEAN_HOME=1 bash tests/run_mp_transition_c16.sh

# Offline re-analysis of an existing capture
OUT_DIR=build/frames_c16_mp_transition bash tests/run_mp_transition_c16.sh --analyze-only
```
