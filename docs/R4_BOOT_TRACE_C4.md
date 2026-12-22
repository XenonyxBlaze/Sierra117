# R4 Boot Trace — Cycle 4 (`feat/macho-stage1-link`)

**Date:** December 19, 2026  
**Branch / Worktree:** `feat/macho-stage1-link` (`/Users/ibm/projects/halo3/worktrees/macho-stage1-link`)  
**Binary:** `/Users/ibm/projects/halo3/halo-3-macos/build/halo3` (`22,942,456` bytes / `22M`, `Mach-O 64-bit executable x86_64`)

---

## 1. Stage-1 Link Summary

- **Driver:** `bash tools/build_stage1_darwin.sh`
- **Total objects linked:** `1,209` objects in `objects.txt` (+ `stubs.o` providing empty `_port_poison_table` / `_port_poison_count` metadata)
  - `game`: `1,093`
  - `sdk`: `25`
  - `extra` (`halo-3-reloaded/port/probe/extra/*.cpp`): `9` (`achievements_exit_flush.cpp`, `guide_ingame_ui.cpp`, `guide_menu.cpp`, `high_hz_interpolation.cpp`, `invite_lobby.cpp`, `lobby_friends.cpp`, `sim_noop.cpp`, `start_menu_pc_settings.cpp`, `ui_mouse.cpp`)
  - `runtime`: `69`
  - `data`: `4`
  - `gpu`: `8`
  - `gpu_mm`: `1`
- **Duplicate external symbols resolved via `llvm-objcopy`:** `4` across `3` objects
- **Trial link undefined symbols:** `2` (`_port_poison_count`, `_port_poison_table`)
- **Stub count:** `0` (`stubgen_macho64: 0 functions (0 quiet), 0 data (0 poisoned), 0 constants, 0 aliases`; down from `15` in Cycle 3)

---

## 2. `__PAGEZERO` Segment (`-Wl,-pagezero_size,0x10000`)

Command:

```bash
otool -l /Users/ibm/projects/halo3/halo-3-macos/build/halo3 | grep -A4 __PAGEZERO
```

Output:

```text
  segname __PAGEZERO
   vmaddr 0x0000000000000000
   vmsize 0x0000000000010000
  fileoff 0
 filesize 0
```

`__PAGEZERO` is `64 KiB` (`0x10000`), leaving `0xa0000000` (`PORT_XBOX_PHYSICAL_WINDOW`) and `0xc0000000` (`PORT_XBOX_CACHED_READONLY_WINDOW`) unreserved below 4 GiB.

---

## 3. Headless Boot Trace (5-Second Timeout)

Command (run via Python `subprocess.run(..., timeout=5, capture_output=True)`):

```bash
HALO3_HEADLESS=1 HALO3_DISC=/Users/ibm/projects/halo3/halo-3-macos/local/disc /Users/ibm/projects/halo3/halo-3-macos/build/halo3
```

- **Exit code / status:** Timed out at 5 seconds (`subprocess.TimeoutExpired`; process remained alive past the 5s limit, advancing past Cycle 3's `XPhysicalAlloc` exit `7`).
- **Stdout:** *(empty)*
- **Stderr:**

```text
port: config: scripted or headless launch (HALO3_WINDOW set, or no display): no halo3.ini
port: entering main()
port: rasterizer: rendering at 1152x640 (native)
port: console: new MAC address, kept in console.txt: 22:08:73:46:c4:78
port: audio: output sdl3, stereo at 48000 Hz
```
