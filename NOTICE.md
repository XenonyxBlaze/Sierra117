# Third-Party Notices and Attribution

`halo-3-macos` is an independent macOS engineering plan, research repository, and portability workspace. It contains no copyrighted Halo 3 game assets, `.iso` / `.xex` / `.pe` / `.map` / `.bik` / `.pack` files, retail shaders, XDK headers, or MCC files.

This project builds on the research, decompilation, static recompilation, and documentation of the following projects:

## 1. Halo 3 Reloaded
- **Project:** [Halo 3 Reloaded by Jordan (@madebyjordan)](https://github.com/madebyjordan/halo-3-reloaded)
- **Role in this plan:** Primary architectural foundation (byte-matching `tu/` C++ decompilation, clean-room Xbox 360 API headers, load-time `.map` byte-swapper, clean-room XMA2/Bink decoders, `gpu_backend.h` GPU seam, and Odin-based build/shader tools).
- **License note:** Contributions original to Halo 3 Reloaded are licensed under the Halo 3 Reloaded permissive attribution terms (requiring credit and notice retention in README/CREDITS/NOTICE for source distributions and documentation/in-app credits for binaries).
- **Upstream note:** Halo 3 Reloaded builds on [Aaron Summers's Halo 3 port](https://github.com/summers-aaron/halo-3), which carries an **Amended MIT License** containing a non-standard usage clause in its license text. Contributors should review `halo-3-reloaded/LICENSE` carefully for legal/licensing implications before importing or redistributing upstream code.

## 2. Halo 3 Recomp
- **Project:** [Halo 3 Recomp](https://github.com/george0815/halo-3-recomp) by George Hunter Shipman
- **License:** MIT License
- **Role in this plan:** Reference for vertex-shader `RECTLIST` expansion and vertex-shader uniform-grid water tessellation (`H3Recomp/gpu/shader/translator.cpp`), SDL3 `SDL_GPU` integration patterns, `H3Native` gradual decompilation & film determinism/verification ideas, and optional fast-track macOS gameplay oracle.

## 3. Xenia & XenonRecomp
- **Xenia:** [xenia-project/xenia](https://github.com/xenia-project/xenia) — foundational Xbox 360 kernel, Xenos GPU, EDRAM, and XMA research referenced by both `halo-3-recomp` and `halo-3-reloaded`.
- **XenonRecomp:** [hedge-dev/XenonRecomp](https://github.com/hedge-dev/XenonRecomp) — static PowerPC-to-C++ recompiler used by `halo-3-recomp`.
