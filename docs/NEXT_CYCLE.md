# Next Cycle Plan — Cycle 22 (Phase 5 Exit Gate)

**Target:** Complete Remaining 5 MP Maps (`chill`, `cyberdyne`, `isolation`, `salvation`, `shrine`), Online/Live & Voice/Mic Audit, and Controller/Haptics Check to Close Phase 5  
**Predecessor:** Cycle 21 (`main`, `docs/CYCLE_21_REPORT.md`)

## Workstreams (3 Feature Tracks)
1. **`feat/mp-remaining-maps` (`tests/` + `docs/`):**
   - Smoke-verify the remaining 5 MP maps (`chill` *Narrows*, `cyberdyne` *The Pit*, `isolation` *Isolation*, `salvation` *Epitaph*, `shrine` *Sandtrap*) at `2304x1280` (`11/11` MP maps live-verified, completing all 23/23 retail maps).
2. **`feat/live-voice-audit` (`tests/` + `port/sdk/online/` + `port/sdk/audio/`):**
   - Audit & unit-compile `live_darwin.c` and `xhv_capture_darwin.c` (microphone capture / `NSMicrophoneUsageDescription` in `Halo3.app/Contents/Info.plist`).
3. **`feat/controller-haptics-check` (`tests/` + `port/sdk/runtime/`):**
   - Verify SDL3 controller/haptics (`input_darwin.c`) and `libusb-1.0` Xbox GIP unit suite (`run_libusb_xinput_test.sh`) on `main` to close Phase 5.
