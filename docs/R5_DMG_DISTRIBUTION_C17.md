# R5 — macOS `.dmg` Distribution Packaging & Verification (Cycle 17)

**Date:** 2026-12-19  
**Branch:** `feat/dmg-distribution`  
**Script:** [`tools/package_dmg.sh`](../tools/package_dmg.sh) (uses [`tools/package_macos_app.sh`](../tools/package_macos_app.sh))  
**Output Image (git-ignored):** `/Users/ibm/projects/halo3/halo-3-macos/build/Halo3-macOS-x86_64.dmg` (`72M` / `75,795,398` bytes)

---

## 1. Overview & Build Workflow

[`tools/package_dmg.sh`](../tools/package_dmg.sh) automates creation and verification of a self-contained, compressed `UDZO` macOS disk image around `build/Halo3.app`:

1. **Bundle Ensure & Pre-Flight Audit (`build/Halo3.app`):**
   - Auto-detects the `halo-3-macos` root (or accepts `--root`, `--app`, `--out`, `--volname`, `--rebuild`).
   - Invokes [`tools/package_macos_app.sh`](../tools/package_macos_app.sh) if `build/Halo3.app` is missing, stale relative to `build/halo3`, or `--rebuild` is specified.
   - Verifies the source bundle before staging:
     - `codesign --verify --deep --strict` passes.
     - `otool -L` across `Contents/MacOS/halo3` and `Contents/Frameworks/*.dylib` reports **`0`** `/opt/local/` dylib references.
     - `Contents/Resources/shaders/halo3_shaders.pack` (`41,339,345` bytes) and `Contents/Resources/shaders/halo3_shaders.h3msl` (`23,235,920` bytes) are present and non-empty.
2. **Temporary Staging (`build/dmg-staging.XXXXXX`):**
   - Copies `Halo3.app` with `ditto` (preserving bundle permissions, symlinks, and ad-hoc code signature).
   - Creates an `/Applications` symlink for drag-and-drop installation.
   - Generates `README_MACOS.txt` covering first-launch disc-data placement (`HALO3_DISC` auto-discovery order), pre-bundled unified shader pack status, `2304x1280` (`HALO3_RES_SCALE=2`) default resolution, and `xattr -cr /Applications/Halo3.app` / Gatekeeper instructions for ad-hoc signed apps.
   - Re-checks `codesign --verify --deep --strict` on the staged bundle.
3. **Compressed `UDZO` Image Creation (`hdiutil create`):**
   - Writes a zlib-compressed (`-format UDZO -imagekey zlib-level=9`) disk image with volume name `Halo 3 macOS` to `/Users/ibm/projects/halo3/halo-3-macos/build/Halo3-macOS-x86_64.dmg`.
4. **Checksum, Read-Only Mount & Content Verification:**
   - Runs `hdiutil verify` on the generated `.dmg`.
   - Attaches the `.dmg` read-only (`hdiutil attach -readonly -nobrowse -mountpoint ...`) into a temporary mount directory under `build/`.
   - Verifies `/Applications` symlink target, non-empty `README_MACOS.txt`, `codesign --verify --deep --strict` on mounted `Halo3.app`, `0` `/opt/local/` dylib references, and presence of `Contents/Resources/shaders/halo3_shaders.{pack,h3msl}`.
   - Detaches cleanly via `hdiutil detach` and removes temporary staging/mount directories on exit (`trap cleanup EXIT`).

---

## 2. Staged `.dmg` Layout

```text
Halo 3 macOS (Halo3-macOS-x86_64.dmg)
├── Applications -> /Applications
├── Halo3.app/                       (86M uncompressed)
│   └── Contents/
│       ├── Info.plist               (CFBundleShortVersionString: 0.16.0, NSSupportsAutomaticGraphicsSwitching: false)
│       ├── Frameworks/
│       │   ├── libSDL3.0.dylib      (@executable_path/../Frameworks/libSDL3.0.dylib)
│       │   └── libz.1.dylib         (@executable_path/../Frameworks/libz.1.dylib)
│       ├── MacOS/
│       │   ├── Halo3Launcher
│       │   └── halo3
│       └── Resources/
│           └── shaders/
│               ├── halo3_shaders.pack   (41,339,345 bytes — 8,341 shaders / 2,896 SPIR-V modules)
│               └── halo3_shaders.h3msl  (23,235,920 bytes — 2,872 validated MSL 3.0 modules)
└── README_MACOS.txt
```

### `README_MACOS.txt` Summary
- **First-launch disc data:** Explains the cleanroom boundary (no copyrighted retail files included) and documents `Halo3Launcher` `HALO3_DISC` probe precedence (`Halo3.app/Contents/Resources/disc`, `~/Library/Application Support/halo3/disc`, workspace `local/disc`, or explicit `HALO3_DISC=/path/to/disc`).
- **Unified shader packs:** Documents that `halo3_shaders.pack` and `halo3_shaders.h3msl` are pre-bundled inside `Contents/Resources/shaders/`.
- **Default resolution & graphics:** Documents `2304x1280` (`HALO3_RES_SCALE=2`, ~1440p HiDPI 2x), Metal 3 backend (`HALO3_RENDERER=metal`, `HALO3_VULKAN=1`), discrete GPU preference, and overrides (`HALO3_RES_SCALE`, `HALO3_RESOLUTION`, `~/Library/Application Support/halo3/halo3.ini`).
- **Gatekeeper / ad-hoc signing:** Documents `xattr -cr /Applications/Halo3.app` (and Control-click → Open / Privacy & Security) for un-notarized ad-hoc signed builds.

---

## 3. Image Metrics & Verification Output

Executed from `/Users/ibm/projects/halo3/worktrees/dmg-distribution`:

```bash
bash tools/package_dmg.sh --root /Users/ibm/projects/halo3/halo-3-macos
bash tools/package_dmg.sh
```

| Metric / Check | Observed Value |
| --- | --- |
| Output `.dmg` path | `/Users/ibm/projects/halo3/halo-3-macos/build/Halo3-macOS-x86_64.dmg` |
| `.dmg` size on disk | `72M` (`75,795,398` bytes) |
| Source `Halo3.app` size | `86M` |
| Format / Compression | `UDZO` (`UDIF read-only compressed (zlib)`, `zlib-level=9`) |
| `hdiutil imageinfo` total / compressed | `110,313,984` total bytes, `73,973,758` compressed bytes (`~0.804` ratio) |
| `hdiutil verify` | **VALID** (`CRC32 $653DEE49`) |
| Mounted `Halo3.app` `codesign --verify --deep --strict` | **PASS** |
| Mounted `Halo3.app` `/opt/local/` dylib refs | **`0`** |
| Mounted `Contents/Resources/shaders/` | `halo3_shaders.pack` (`41,339,345` B), `halo3_shaders.h3msl` (`23,235,920` B) |
| Temp staging/mount cleanup | Verified `0` leftover `dmg-staging.*` / `dmg-mount.*` directories in `build/` |

### Verification Transcript (`bash tools/package_dmg.sh`)

```text
=== Verifying source Halo3.app ===
  [source] codesign --verify --deep --strict: PASS
  [source] /opt/local/ dylib refs: 0
  [source] shader packs: halo3_shaders.pack (41339345 B), halo3_shaders.h3msl (23235920 B)
=== Staging DMG contents in /Users/ibm/projects/halo3/halo-3-macos/build/dmg-staging.fTzeZu ===
=== Creating compressed UDZO DMG: /Users/ibm/projects/halo3/halo-3-macos/build/Halo3-macOS-x86_64.dmg ===
...................................................................
created: /Users/ibm/projects/halo3/halo-3-macos/build/Halo3-macOS-x86_64.dmg
=== Verifying DMG with hdiutil verify ===
...
verified   CRC32 $653DEE49
hdiutil: verify: checksum of "/Users/ibm/projects/halo3/halo-3-macos/build/Halo3-macOS-x86_64.dmg" is VALID
=== Mounting DMG read-only for content & signature verification ===
  [mounted-dmg] codesign --verify --deep --strict: PASS
  [mounted-dmg] /opt/local/ dylib refs: 0
  [mounted-dmg] shader packs: halo3_shaders.pack (41339345 B), halo3_shaders.h3msl (23235920 B)
=== Detaching DMG ===
=== PASS: /Users/ibm/projects/halo3/halo-3-macos/build/Halo3-macOS-x86_64.dmg (72M / 75795398 bytes) ===
```
