# R4 Un-Skipped *Arrival* (`005_intro.map`) Live Cutscene Verification — Cycle 18

**Worktree / Branch:** `worktrees/arrival-live-cutscene` (`feat/arrival-live-cutscene`)  
**Harness:** [`tests/run_arrival_live_c18.sh`](../tests/run_arrival_live_c18.sh)  
**Target Hardware:** Intel Core i9-9980HK (`x86_64`), 32 GiB RAM, AMD Radeon Pro 5300M (4 GB VRAM, Metal 3.0), macOS `26.7.3`

---

## 1. Diagnosis of Live Un-Skipped *Arrival* Behavior

During pre-Cycle 18 live testing without pressing `Space` to skip cinematics, the user observed:
1. `START GAME` in `CAMPAIGN LOBBY` played the countdown beep without showing the timer.
2. Screen cut to black, followed by Chief's spawn with untextured environment instead of the *Arrival* cutscene.

**Root Cause Analysis (Confirmed against `005_intro.map` & pre-C18 vs post-C18 captures):**
- **Lobby countdown timer hidden by main-thread PSO/upload stalls:** Before Cycle 18's `feat/pso-prewarm-no-stutter` and `feat/frame-pacing-av-sync` fixes, synchronous `[cb waitUntilCompleted]` stalls and `serializeToURL` archive flushes froze the render thread during `CAMPAIGN LOBBY` precaching while CoreAudio continued playing the countdown beeps.
- **Intentional black opening (`010la_jungle_intro_01`):** *Arrival* (`005_intro.map`) opens with `cinematic_snap_to_black` + Cortana's monologue (`010la_jungle_intro_01`) before fading into the meteor crash / jungle crater (`010la_jungle_intro_02`).
- **Stalled texture/PSO residency on pre-C18 cold boot:** Under severe pre-C18 frame stalls, texture uploads and Metal PSO compilation lagged behind the cinematic clock when `010la_jungle_intro_02` began.
- **Post-C18 verification:** With `feat/pso-prewarm-no-stutter` + `feat/frame-pacing-av-sync` merged on `main`, the un-skipped `mainmenu` → `CAMPAIGN LOBBY` → `005_intro` flow renders:
  - Visible `"The game starts in 1 seconds."` countdown in `CAMPAIGN LOBBY` (`frame_0540.ppm` / `c18_live_0540.png`).
  - Smooth transition through `010la_jungle_intro_01` into the textured, letterboxed `010la_jungle_intro_02` jungle crater cutscene (`c18_live_1980.png`, `c18_live_2310.png`) with Sgt. Johnson, Chief, and jungle foliage.

---

## 2. Verification Results (`tests/run_arrival_live_c18.sh`, Merged `main` Binary)

Ran `bash tests/run_arrival_live_c18.sh` (`DURATION=150`, `DUMP_EVERY=30`, `RES_SCALE=2`, `2304x1280`, isolated `HOME=$PWD/build/tmp_c18_arrival_home`, **no `Space`/skip after `START GAME`**):

| Metric | Pre-Fix (`frames_c18_arrival_150`) | Post-C18 Merged `main` (`frames_c18_arrival_live`) |
| --- | ---: | ---: |
| `LIFECYCLE` (`lobby` / `start` / `in_game`) | `1 / 1 / 1` | `1 / 1 / 1` |
| `FRAMES` (`total` / `nonzero`) | `97 / 93` | `78 / 74` |
| `letterboxed_cinematic` | `73` (`frame_0630`..`frame_2880`) | `55` (`frame_0600`..`frame_2310`) |
| `RENDERED_RES` | `2304x1280` | `2304x1280` |
| `SERIALIZE_TO_URL_ERRORS` | **`6`** (FAIL) | **`0`** (PASS) |
| `XPC_ERROR` / `SIGSEGV` / `SIGILL` / `SIGABRT` / `MIDPASS` | `0 / 0 / 0 / 0 / 0` | `0 / 0 / 0 / 0 / 0` |
| `SIGTERM_EXIT` | `clean` | `clean` |
| **Harness Result** | `FAIL` | **`PASS`** |
