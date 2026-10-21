# 64-bit native macOS / Darwin (x86_64).
# Game code (halo3_game, halo3_sdk) uses the MS C++ ABI (LLP64: 4-byte long, 8-byte pointers) compiled via
# tools/ms-macho-compile.sh (LLVM IR from x86_64-pc-windows-msvc-elf lowered to x86_64-pc-windows-msvc-macho).
# Host runtime / Metal / data code (halo3_runtime, halo3_data, halo3_gpu) uses native x86_64-apple-darwin
# so it links directly against macOS frameworks (Foundation, Metal, Cocoa, AudioToolbox, etc.).
set(CMAKE_SYSTEM_NAME Darwin)
set(CMAKE_SYSTEM_PROCESSOR x86_64)
set(CMAKE_C_COMPILER clang)
set(CMAKE_CXX_COMPILER clang++)
set(CMAKE_C_COMPILER_TARGET x86_64-apple-darwin)
set(CMAKE_CXX_COMPILER_TARGET x86_64-apple-darwin)
set(HALO3_PORT_TARGET darwin)
set(HALO3_PORT_ARCH x86_64)
set(CMAKE_TRY_COMPILE_TARGET_TYPE STATIC_LIBRARY)
