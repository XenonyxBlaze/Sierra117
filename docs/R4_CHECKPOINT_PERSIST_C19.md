# R4 Campaign Checkpoint & Savedata Persistence — Cycle 19

**Branch:** `feat/campaign-checkpoint-save`  
**Harness:** [`tests/run_checkpoint_persist_c19.sh`](../tests/run_checkpoint_persist_c19.sh)

## Verification Summary
Tested a two-phase Campaign save & reload flow using an isolated `HOME` (`$PWD/build/tmp_c19_ckpt_home`) seeded with the pre-warmed `metal_pso*.metallib` archive at `2304x1280` (`HALO3_RES_SCALE=2`):
- **Run 1 (`run1_save`, `55s`):** Booted `mainmenu` → `CAMPAIGN LOBBY` → `START GAME` → `005_intro` (skipped opening black fade at `38s` + `w:800` movement).
  - `lobby=1`, `frames=38/40` non-zero, `res_2304x1280=40/40`, `XPC_ERROR=0`, `SIGSEGV=0`, `serializeToURL=0`, `exit_rc=143` (`SIGTERM` clean).
- **Run 2 (`run2_reload`, `35s`, same `HOME` preserved):** Relaunched with existing `preferences.dat`, `profile_settings.bin`, `savegame0.bin`, and `savegame1.bin` intact → entered `CAMPAIGN LOBBY` cleanly.
  - `lobby=1`, `frames=30/31` non-zero, `res_2304x1280=31/31`, `XPC_ERROR=0`, `SIGSEGV=0`, `serializeToURL=0`, `exit_rc=143` (`SIGTERM` clean).

## Verified Persistent Files (`~/Library/Application Support/halo3`)
- `cache0/preferences.dat` (`184,320` bytes)
- `profiles/E000000000000001/profile_settings.bin` (`340` bytes)
- `cache1/savegame0.bin` (`8,257,536` bytes)
- `cache1/savegame1.bin` (`8,257,536` bytes)
