# R5 — macOS `.app` Bundle Packaging & Launch Driver (Cycle 16)

**Date:** 2026-12-19  
**Branch:** `feat/macos-app-bundle`  
**Scripts:** [`tools/package_macos_app.sh`](../tools/package_macos_app.sh), [`tools/play_macos.sh`](../tools/play_macos.sh)  
**Output Bundle (git-ignored):** `build/Halo3.app` (`86M` / `88,520` KB)

---

## 1. Non-System Dynamic Library Audit (`build/halo3`)

Inspecting `/Users/ibm/projects/halo3/halo-3-macos/build/halo3` with `otool -L` and `otool -l` revealed two MacPorts (`/opt/local/lib`) dependencies and one `/opt/local/lib` `LC_RPATH`:

| Dependency | Version | Transitive Non-System Deps | Bundled Target |
|---|---|---|---|
| `/opt/local/lib/libz.1.dylib` (symlink → `libz.1.3.2.dylib`) | compat `1.0.0`, current `1.3.2` | None (`libSystem.B.dylib` only) | `Contents/Frameworks/libz.1.dylib` (`98K`) |
| `/opt/local/lib/libSDL3.0.dylib` | compat `401.0.0`, current `401.18.0` | None (Apple system frameworks & `libSystem.B.dylib` / `libobjc.A.dylib` only) | `Contents/Frameworks/libSDL3.0.dylib` (`2.5M`) |

All other dependencies of `build/halo3` are macOS system libraries/frameworks (`/usr/lib/libSystem.B.dylib`, `/usr/lib/libc++.1.dylib`, `/usr/lib/libobjc.A.dylib`, `Metal.framework`, `Foundation.framework`, `QuartzCore.framework`, `CoreFoundation.framework`).

---

## 2. Bundle Layout (`build/Halo3.app`)

[`tools/package_macos_app.sh`](../tools/package_macos_app.sh) constructs a self-contained, ad-hoc signed macOS application bundle at `build/Halo3.app`:

```text
build/Halo3.app/
└── Contents/
    ├── Info.plist
    ├── Frameworks/
    │   ├── libSDL3.0.dylib          (2.5M, @executable_path/../Frameworks/libSDL3.0.dylib)
    │   └── libz.1.dylib             (98K,  @executable_path/../Frameworks/libz.1.dylib)
    ├── MacOS/
    │   ├── Halo3Launcher            (1.4K, CFBundleExecutable wrapper script)
    │   └── halo3                    (22M,  Mach-O x86_64 executable)
    └── Resources/
        └── shaders/
            ├── halo3_shaders.pack   (39M,  unified all-23-maps SPIR-V pack)
            └── halo3_shaders.h3msl  (22M,  unified all-23-maps MSL 3.0 pack)
```

### Key Configuration Details
- **`Contents/Info.plist`** (validated with `plutil -lint`):
  - `CFBundleExecutable`: `Halo3Launcher`
  - `CFBundleIdentifier`: `com.halo3macos.app`
  - `CFBundleName` / `CFBundleDisplayName`: `Halo 3`
  - `LSMinimumSystemVersion`: `14.0`
  - `NSHighResolutionCapable`: `true`
  - `NSSupportsAutomaticGraphicsSwitching`: `false` (requests discrete GPU — `AMD Radeon Pro 5300M` on the baseline MacBook Pro)
- **Mach-O Relocation (`install_name_tool`)**:
  - Discovers non-system dependencies recursively via `otool -L`, copies dereferenced dylibs (`cp -L`) into `Contents/Frameworks/`, sets `LC_ID_DYLIB` to `@executable_path/../Frameworks/<name>`, rewrites `Contents/MacOS/halo3` load commands (`-change`) to `@executable_path/../Frameworks/<name>`, removes `/opt/local/lib` `LC_RPATH`, and adds `@executable_path/../Frameworks` `LC_RPATH`.
- **`Contents/MacOS/Halo3Launcher`**:
  - Sets `HALO3_SHADER_PACK` and `HALO3_SHADER_PACK_MSL` to `Contents/Resources/shaders/halo3_shaders.{pack,h3msl}` when unset (preserving caller overrides and sidecar pairing).
  - Sets `HALO3_VULKAN="${HALO3_VULKAN:-1}"` and `HALO3_RENDERER="${HALO3_RENDERER:-metal}"` so headless and interactive launches initialize the Metal GPU backend consistently.
  - Probes `HALO3_DISC` (when unset) in order:
    1. `Contents/Resources/disc`
    2. `$HOME/Library/Application Support/halo3/disc`
    3. `/Users/ibm/projects/halo3/halo-3-macos/local/disc`
  - Transfers execution via `exec "$DIR/halo3" "$@"`.
- **Ad-Hoc Code Signing**:
  - Signs `Contents/Frameworks/*.dylib`, `Contents/MacOS/halo3`, and `build/Halo3.app` (`codesign --force --deep --sign -`), then verifies with `codesign --verify --deep --strict`.

---

## 3. Launch Wrapper (`tools/play_macos.sh`)

[`tools/play_macos.sh`](../tools/play_macos.sh) launches `build/Halo3.app/Contents/MacOS/Halo3Launcher "$@"` (or via macOS LaunchServices with `--open`). If `build/Halo3.app` is missing or `build/halo3` is newer than the bundled executable (or `--rebuild` is passed), it invokes [`tools/package_macos_app.sh`](../tools/package_macos_app.sh) first.

---

## 4. Verification Results

All checks were executed inside `/Users/ibm/projects/halo3/halo-3-macos`:

1. **Dylib Relocation (`otool -L`):**
   - `otool -L build/Halo3.app/Contents/MacOS/halo3` reported **`0`** `/opt/local/` paths; `libz.1.dylib` and `libSDL3.0.dylib` both resolve to `@executable_path/../Frameworks/...`, and `LC_RPATH` is `@executable_path/../Frameworks`.
2. **Code Signature (`codesign --verify --deep --strict build/Halo3.app`):**
   - **PASS** (`build/Halo3.app: valid on disk`, `satisfies its Designated Requirement`).
3. **8-Second Headless Smoke Tests (`HALO3_HEADLESS=1` with isolated `HOME="$PWD/build/tmp_c16_app_home"`):**
   - **Direct `Halo3Launcher` test:** remained alive through `8.04s`, loaded `AMD Radeon Pro 5300M (Metal 3.0)` and `Xenos shader pack (version 3, ABI 5) 8341 translated shaders / 2896 modules` at `2304x1280` (`2x`), and exited cleanly on `SIGTERM` (`RC=-15`).
   - **`tools/play_macos.sh` auto-rebuild + launch test (after removing `build/Halo3.app`):** automatically rebuilt and signed `build/Halo3.app`, booted Metal + unified shader pack (`8341 translated shaders / 2896 modules`), stayed alive through `8.05s`, and exited cleanly on `SIGTERM` (`RC=-15`).
   - Temporary `build/tmp_c16_app_home` directory was cleaned up after verification.
