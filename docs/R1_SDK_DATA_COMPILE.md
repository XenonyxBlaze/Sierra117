# R1 `halo3_sdk`, `halo3_data`, `halo3_gpu`, and Shared `halo3_runtime` Mach-O Compile Audit

**Date:** December 18, 2026  
**Branch:** `feat/macho-stage1-link`  
**Compiler / Host:** Apple Clang `21.0.0` (`clang-2100.1.1.101`, `x86_64-apple-darwin25.6.0`), macOS `26.7.3` (APFS case-insensitive)  
**Output Dir:** `/Users/ibm/projects/halo3/halo-3-macos/build/c3-obj/` (git-ignored, outside worktree)

---

## 1. Executive Summary

All four non-`tu/` target groups from `halo-3-reloaded` (plus all existing `halo-3-macos` Darwin host sources) were test-compiled to `Mach-O 64-bit object x86_64` object files:

| Target Group | Source Selection | Compiler / Pipeline | Pass / Total | Fail | Warnings / Notes |
| --- | --- | --- | --- | --- | --- |
| **`halo3_sdk`** | `halo-3-reloaded/port/sdk/*/*.cpp` excl. `d3d/{vulkan,gpu,xenos,d3d12}_*.cpp` | `tools/ms-macho-compile.sh` (`x86_64-pc-windows-msvc-elf` → Mach-O) | **25 / 25** | 0 | Omit `xdk-compat`; pass `-include port_game_compat.h`, `-include port_seh.h`, `-include port_abi.h` |
| **`halo3_data`** | `halo-3-reloaded/port/data/*.cpp` | `clang++ --target=x86_64-apple-darwin -std=c++17 -Wall -Wextra -Werror` | **4 / 4** | 0 | Clean with `-Wall -Wextra -Werror -mstackrealign -include port_abi.h` |
| **`halo3_runtime` (shared)** | `halo-3-reloaded/port/sdk/*/*.c` excl. `_(windows\|linux).c` | `clang --target=x86_64-apple-darwin -Wall -Wextra -Werror` | **42 / 42** | 0 | `port/sdk/runtime/hd_font.c` requires `-std=c23` for `#embed` |
| **`halo3_gpu`** | `port/shaders/*.cpp` + `port/sdk/d3d/{gpu,xenos,vulkan}_*.cpp` | `clang++ --target=x86_64-apple-darwin -std=c++17` | **8 / 8** | 0 | 7/8 clean under `-Wall -Wextra`; `vulkan_device.cpp` emits 3 `-Wunused-function` warnings |
| **Darwin host (`*_darwin.c` + `metal_backend.mm`)** | `halo-3-macos/port/sdk/**/*_darwin.c` + `d3d/metal_backend.mm` | `clang` (`-Wall -Wextra -Werror`) / `clang++ -fobjc-arc` | **16 / 16** | 0 | `locale_darwin.c` needs `-I halo-3-reloaded/port/sdk/xam`; `metal_backend.mm` links `-lc++` |

Total across the four `halo-3-reloaded` target groups: **79 / 79 passed (100%)**, **0 failed**.

---

## 2. Per-Target Details & Darwin Findings

### 2.1 `halo3_sdk` (25 / 25 PASS)

Compiled via [`tools/ms-macho-compile.sh`](../tools/ms-macho-compile.sh) with the same `HALO3_DEFINES` / `HALO3_FLAGS` as `tu/`:
- `-D_M_PPC=1 -D_M_PPCBE -D_XBOX -DXBOX -DNDEBUG -D_WIN32 -D_Complex=_cplx_arg -D__stdcall= -D_stdcall= -D__forceinline=inline -D_STATIC_CPPLIB -DPORT_ZERO_XDK=1 -DHALO3_64BIT=1`
- `-fno-rtti -fno-exceptions -fmax-type-align=4 -fms-extensions -fms-compatibility -fms-compatibility-version=14 -fno-builtin -nobuiltininc`
- `-include port_game_compat.h -include port_seh.h -include port_abi.h`
- `-I <worktree>/port/sdk/runtime` ahead of `halo-3-reloaded/port/sdk/include` and `halo-3-reloaded/include`, omitting `port/sdk/xdk-compat/include/xbox`.

All 25 files produced valid `Mach-O 64-bit object x86_64` objects:
- `audio/xaudio_engine.cpp` (1)
- `bink/bink_{checksound,fft,idct,radcb,read,xaudio,xaudio_voice}.cpp` (7)
- `d3d/{d3dx_decode,d3dx_encode,d3dx_image,d3dx_math,null_device,xgraphics}.cpp` (6)
- `kernel/rockall.cpp` (1)
- `online/{guide_ui,keyboard_ui,mp_bots,winsock_offline,xlive_offline}.cpp` (5)
- `runtime/{stl_throw,zlib_shim}.cpp` (2)
- `vmx/{vmx128,xboxmath}.cpp` (2)
- `xhv/xhv_engine.cpp` (1)

**Mach-O symbol redefinition verification:**
Testing `/opt/local/libexec/llvm-22/bin/llvm-objcopy --redefine-syms=port/sdk/runtime/ms_libc_darwin64.map` on `port_sdk_runtime_zlib_shim.o` succeeded (`exit 0`), rewriting `_memcpy` → `___ms_memcpy`, `_memmove` → `___ms_memmove`, and `_memset` → `___ms_memset` cleanly while leaving Win32/game symbols (`_GetProcessHeap`, `_RtlAllocateHeap`, `_RtlFreeHeap`, `_z_adler32`) untouched.

### 2.2 `halo3_data` (4 / 4 PASS)

Compiled with:
```text
clang++ --target=x86_64-apple-darwin -std=c++17 -O2 -fno-exceptions -fno-rtti -fno-threadsafe-statics \
  -Wall -Wextra -Werror -mstackrealign -DHALO3_64BIT=1 -include port_abi.h
```
All 4 files (`cache_swap.cpp`, `geometry_swap.cpp`, `resource_swap.cpp`, `texture_convert.cpp`) compiled with zero warnings (`-Wall -Wextra -Werror`) to `Mach-O 64-bit object x86_64`.

### 2.3 Shared `halo3_runtime` (42 / 42 PASS)

Compiled with:
```text
clang --target=x86_64-apple-darwin -O2 -DHALO3_64BIT=1 -fms-extensions -fno-builtin -mstackrealign \
  -Wall -Wextra -Werror -include port_abi.h
```
All 42 platform-neutral `.c` files across `audio/`, `bink/`, `input/`, `kernel/`, `online/`, `runtime/`, `vmx/`, `xam/`, and `xhv/` compiled cleanly with `-Wall -Wextra -Werror`.

**Darwin-specific flag requirement:**
- `port/sdk/runtime/hd_font.c` uses C23 `#embed "../../data/fonts/halo3.otf"` and `#embed "../../data/fonts/halo3_tvnord.otf"`. It fails under default C17 mode unless `-std=c23` is passed (matching `halo-3-reloaded/port/build/CMakeLists.txt`).

**Darwin host files (`halo-3-macos/port/sdk/**/*_darwin.c`):**
- All 15 `*_darwin.c` files compiled cleanly with `-Wall -Wextra -Werror`.
- `port/sdk/xam/locale_darwin.c` includes `"xam_host.h"` without a relative path, so compiling it requires `-I halo-3-reloaded/port/sdk/xam` (in general, passing `-I <reloaded>/port/sdk/<subdir>` for each unit's subdirectory resolves sibling headers across overrides).

### 2.4 `halo3_gpu` (8 / 8 PASS) & Metal Integration Status

Compiled with:
```text
clang++ --target=x86_64-apple-darwin -std=c++17 -O2 -fno-exceptions -fno-rtti -fno-threadsafe-statics \
  -mstackrealign -DHALO3_64BIT=1 -include port_abi.h -I <reloaded>/include
```
All 8 `halo-3-reloaded` GPU/shader units compiled to `Mach-O 64-bit object x86_64`:
- `port/shaders/shader_pack.cpp` (`-Wall -Wextra` clean)
- `port/sdk/d3d/gpu_backend.cpp` (`-Wall -Wextra` clean)
- `port/sdk/d3d/xenos_vertex.cpp` (`-Wall -Wextra` clean)
- `port/sdk/d3d/vulkan_backend.cpp` (`-Wall -Wextra` clean)
- `port/sdk/d3d/vulkan_device.cpp` (emits 3 `-Wunused-function` warnings on `write_hex`, `hash_text`, `xe_texture_view`; therefore do **not** pass `-Werror` to `halo3_gpu`, matching `CMakeLists.txt`)
- `port/sdk/d3d/vulkan_fastpath.cpp` (`-Wall -Wextra` clean)
- `port/sdk/d3d/vulkan_gpu.cpp` (`-Wall -Wextra` clean)
- `port/sdk/d3d/vulkan_pack.cpp` (`-Wall -Wextra` clean)

**Does `metal_backend.mm` replace `vulkan_backend.cpp`?**
- **No — not directly at this stage.** All 5 `vulkan_*.cpp` units compile cleanly on Darwin (backed at runtime by `port/sdk/runtime/vulkan_host_darwin.c`, which `dlopen`s `libMoltenVK.dylib` / `libvulkan.1.dylib`).
- `halo-3-reloaded/port/sdk/d3d/gpu_backend.cpp` registers only `k_gpu_backend_vulkan` (`vulkan_gpu_backend_create`) and `k_gpu_backend_d3d12` (`NULL` on non-Windows), and forwards `gpu_cmd_gather_depth` to `vulkan_gpu_gather_depth`; `vulkan_device.cpp` also references `vulkan_backend_*` symbols when `g_gpu->caps.kind == k_gpu_backend_vulkan`.
- `halo-3-macos/port/sdk/d3d/metal_backend.mm` compiles cleanly (`clang++ -std=c++17 -fobjc-arc -fno-exceptions -fno-rtti`) and exports `metal_gpu_backend_create` (`k_gpu_backend_metal = 3u`) with zero symbol collisions against `vulkan_*.cpp`. Note that `metal_backend.mm` uses `std::vector` and `std::string`, so linking it requires `-lc++` (plus `-framework Metal -framework Foundation -framework QuartzCore`).
- Until `feat/metal-swapchain-xenos` provides a Darwin `gpu_backend` override (`gpu_backend_darwin.cpp` or `gpu_backend.cpp` registering `metal_gpu_backend_create`), Stage-1 links both `vulkan_*.cpp` and `metal_backend.mm` (and swaps `gpu_backend_darwin.cpp` in automatically if present).
