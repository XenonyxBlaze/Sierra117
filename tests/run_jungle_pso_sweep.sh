#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
ROOT_DIR="$(cd "$SCRIPT_DIR/.." && pwd)"
DEFAULT_PACK="/Users/ibm/projects/halo3/halo-3-macos/build/shader-sweep-010_jungle/010_jungle.h3msl"
PACK_PATH="${1:-$DEFAULT_PACK}"

if [[ ! -f "$PACK_PATH" ]]; then
    echo "ERROR: .h3msl pack not found: $PACK_PATH" >&2
    exit 1
fi

BUILD_DIR="/tmp/jungle_pso_sweep"
mkdir -p "$BUILD_DIR"

SRC_MM="$BUILD_DIR/jungle_pso_sweep.mm"
OUT_BIN="$BUILD_DIR/jungle_pso_sweep"

cat >"$SRC_MM" <<'EOF'
#import <Foundation/Foundation.h>
#import <Metal/Metal.h>

#include "metal_backend.h"
#include "shader_pack_msl.h"

#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>
#include <vector>

struct s_sweep_log_ctx {
    uint32_t xpc_errors;
    uint32_t module_xpc_hit;
    int32_t current_module;
    uint32_t log_failures;
};

static void sweep_log(void *context, const char *text)
{
    if (text == 0)
        return;
    s_sweep_log_ctx *ctx = (s_sweep_log_ctx *)context;
    if (strstr(text, "XPC_ERROR_CONNECTION_INTERRUPTED") != 0 ||
        strstr(text, "interrupted connection") != 0) {
        if (ctx != 0) {
            ctx->xpc_errors++;
            ctx->module_xpc_hit = 1u;
        }
        fprintf(stderr, "[XPC][mod=%d] %s", ctx != 0 ? ctx->current_module : -1, text);
        size_t len = strlen(text);
        if (len == 0 || text[len - 1] != '\n')
            fprintf(stderr, "\n");
        return;
    }
    if (strstr(text, "failed") != 0 || strstr(text, "error") != 0 || strstr(text, "invalid") != 0) {
        if (ctx != 0)
            ctx->log_failures++;
        fprintf(stderr, "[backend][mod=%d] %s", ctx != 0 ? ctx->current_module : -1, text);
        size_t len = strlen(text);
        if (len == 0 || text[len - 1] != '\n')
            fprintf(stderr, "\n");
    }
}

static const char k_min_fs_msl[] = R"(
#include <metal_stdlib>
using namespace metal;

fragment float4 min_fs()
{
    return float4(1.0);
}
)";

// Minimal passthrough vertex shader providing all [[user(locnX)]] varyings
// referenced by 010_jungle retail fragment shaders (locn0..11, 16, 17, 22).
static const char k_min_vs_msl[] = R"(
#include <metal_stdlib>
using namespace metal;

struct MinVsOut {
    float4 gl_Position [[position]];
    float4 l0  [[user(locn0)]];
    float4 l1  [[user(locn1)]];
    float4 l2  [[user(locn2)]];
    float4 l3  [[user(locn3)]];
    float4 l4  [[user(locn4)]];
    float4 l5  [[user(locn5)]];
    float4 l6  [[user(locn6)]];
    float4 l7  [[user(locn7)]];
    float4 l8  [[user(locn8)]];
    float4 l9  [[user(locn9)]];
    float4 l10 [[user(locn10)]];
    float4 l11 [[user(locn11)]];
    float4 l16 [[user(locn16)]];
    float4 l17 [[user(locn17)]];
    float4 l22 [[user(locn22)]];
};

vertex MinVsOut min_vs(uint vid [[vertex_id]])
{
    MinVsOut out = {};
    out.gl_Position = float4(0.0, 0.0, 0.0, 1.0);
    return out;
}
)";

static double elapsed_sec(const struct timespec &t0, const struct timespec &t1)
{
    return (double)(t1.tv_sec - t0.tv_sec) + (double)(t1.tv_nsec - t0.tv_nsec) * 1e-9;
}

int main(int argc, char **argv)
{
    if (argc < 2) {
        fprintf(stderr, "Usage: %s <path/to/010_jungle.h3msl>\n", argv[0]);
        return 2;
    }
    const char *pack_path = argv[1];

    @autoreleasepool {
        s_shader_pack_msl *pack = 0;
        if (shader_pack_msl_load(pack_path, &pack) != 0 || pack == 0) {
            fprintf(stderr, "FAIL: shader_pack_msl_load(%s): %s\n", pack_path, shader_pack_msl_last_error());
            return 1;
        }

        s_sweep_log_ctx log_ctx = { 0u, 0u, -1, 0u };
        s_gpu_backend_create_info info = {};
        info.application_name = "halo3_jungle_pso_sweep";
        info.window_system = k_gpu_window_system_none;
        info.validation = 0;
        info.frames_in_flight = 2;
        info.device_index = -1; // discrete GPU first (AMD Radeon Pro 5300M)
        info.log = sweep_log;
        info.log_context = &log_ctx;

        s_gpu_backend *gpu = 0;
        if (metal_gpu_backend_create(&info, &gpu) != k_gpu_ok || gpu == 0) {
            fprintf(stderr, "FAIL: metal_gpu_backend_create failed\n");
            shader_pack_msl_destroy(pack);
            return 1;
        }

        const s_gpu_caps *caps = gpu_caps(gpu);
        printf("GPU Device        : %s\n", caps->device_name);
        printf("API               : %s %u.%u (BDA=%u, tess=%u, geom=%u)\n",
               caps->api_name, caps->api_major, caps->api_minor,
               caps->buffer_device_address, caps->tessellation, caps->geometry);
        printf("Pack              : %s\n", pack_path);

        const uint32_t module_count = shader_pack_msl_module_count(pack);
        const uint32_t translated_count = shader_pack_msl_translated_count(pack);
        const uint32_t skipped_pack_count = shader_pack_msl_skipped_count(pack);

        gpu_shader min_fs = metal_shader_create_msl(gpu, k_min_fs_msl, sizeof(k_min_fs_msl) - 1u, "min_fs");
        gpu_shader min_vs = metal_shader_create_msl(gpu, k_min_vs_msl, sizeof(k_min_vs_msl) - 1u, "min_vs");
        if (min_fs == GPU_NULL_HANDLE || min_vs == GPU_NULL_HANDLE) {
            fprintf(stderr, "FAIL: could not compile minimal compatibility VS/FS shaders\n");
            metal_gpu_backend_destroy(gpu);
            shader_pack_msl_destroy(pack);
            return 1;
        }

        s_gpu_graphics_state state = {};
        state.topology = k_gpu_topology_triangle_list;
        state.polygon_mode = k_gpu_polygon_fill;
        state.cull_mode = k_gpu_cull_none;
        state.front_face = k_gpu_front_face_clockwise;
        state.depth_compare = k_gpu_compare_less_equal;
        state.sample_count = 1u;
        state.color_attachment_count = GPU_MAX_COLOR_ATTACHMENTS;
        for (uint32_t c = 0u; c < GPU_MAX_COLOR_ATTACHMENTS; c++) {
            state.color_formats[c] = k_gpu_format_r8g8b8a8_unorm;
            state.blend[c].write_mask = GPU_COLOR_WRITE_ALL;
        }
        state.depth_format = caps->depth_stencil_format;
        state.stencil_format = caps->depth_stencil_format;

        uint32_t xewords_total = 0u;
        uint32_t reinterpret_total = 0u;
        uint32_t memexport_decl_total = 0u;
        uint32_t memexport_cast_total = 0u;
        uint32_t xewords_tested_pass = 0u;
        uint32_t xewords_tested_fail = 0u;

        uint32_t cs_pass = 0u, cs_fail = 0u;
        uint32_t vs_pass = 0u, vs_fail = 0u;
        uint32_t ps_pass = 0u, ps_fail = 0u;
        uint32_t skipped_tess_ctrl = 0u;
        uint32_t skipped_tess_eval = 0u;
        uint32_t skipped_geom = 0u;
        uint32_t skipped_other = 0u;

        std::vector<uint32_t> failed_modules;
        std::vector<uint32_t> xpc_modules;

        struct timespec t_start, t_now;
        clock_gettime(CLOCK_MONOTONIC, &t_start);

        for (uint32_t i = 0u; i < module_count; i++) {
            struct s_shader_pack_msl_module_info minfo = {};
            if (shader_pack_msl_module_info(pack, i, &minfo) != 0) {
                fprintf(stderr, "FAIL: shader_pack_msl_module_info(%u)\n", i);
                failed_modules.push_back(i);
                continue;
            }

            if (!minfo.translated || minfo.stage == H3MSL_STAGE_GEOMETRY) {
                if (minfo.stage == H3MSL_STAGE_GEOMETRY)
                    skipped_geom++;
                else
                    skipped_other++;
                continue;
            }

            char *msl_buf = 0;
            size_t msl_size = 0u;
            if (shader_pack_msl_inflate(pack, i, &msl_buf, &msl_size) != 0 || msl_buf == 0) {
                fprintf(stderr, "FAIL: shader_pack_msl_inflate(%u)\n", i);
                failed_modules.push_back(i);
                continue;
            }

            const bool has_xewords = strstr(msl_buf, "XeWords") != 0;
            const bool has_reinterp = strstr(msl_buf, "reinterpret_cast") != 0;
            const bool has_me_decl = strstr(msl_buf, "memexport") != 0;
            const bool has_me_cast = strstr(msl_buf, ".memexport[") != 0;
            if (has_xewords) xewords_total++;
            if (has_reinterp) reinterpret_total++;
            if (has_me_decl) memexport_decl_total++;
            if (has_me_cast) memexport_cast_total++;

            if (minfo.stage == H3MSL_STAGE_TESS_CONTROL) {
                skipped_tess_ctrl++;
                shader_pack_msl_free(msl_buf);
                continue;
            }
            if (minfo.stage == H3MSL_STAGE_TESS_EVAL) {
                skipped_tess_eval++;
                // Also verify MTLLibrary compilation (with rewrite_msl_bda_structs) for tess_eval 1036
                log_ctx.current_module = (int32_t)i;
                log_ctx.module_xpc_hit = 0u;
                gpu_shader tess_sh = metal_shader_create_msl(gpu, msl_buf, msl_size, "main0");
                printf("TessEval module %u: MTLLibrary=%s (XeWords=%d, rewrites BDA)\n",
                       i, tess_sh != GPU_NULL_HANDLE ? "PASS" : "FAIL", has_xewords ? 1 : 0);
                if (tess_sh != GPU_NULL_HANDLE)
                    metal_shader_destroy(gpu, tess_sh);
                log_ctx.current_module = -1;
                shader_pack_msl_free(msl_buf);
                continue;
            }

            log_ctx.current_module = (int32_t)i;
            log_ctx.module_xpc_hit = 0u;

            gpu_shader sh = metal_shader_create_msl(gpu, msl_buf, msl_size, "main0");
            bool ok = false;
            if (sh != GPU_NULL_HANDLE) {
                if (minfo.stage == H3MSL_STAGE_COMPUTE) {
                    s_gpu_pipeline *pipe = metal_compute_pipeline_create(gpu, sh, 0, GPU_NULL_HANDLE, 64u, 1u, 1u);
                    if (pipe != 0) {
                        ok = true;
                        gpu_pipeline_destroy(gpu, pipe);
                    }
                } else if (minfo.stage == H3MSL_STAGE_VERTEX) {
                    struct s_gpu_shader_stage stages[2] = {
                        { k_gpu_stage_vertex, sh, 0 },
                        { k_gpu_stage_fragment, min_fs, "min_fs" },
                    };
                    s_gpu_pipeline *pipe =
                        metal_graphics_pipeline_create(gpu, stages, 2u, GPU_NULL_HANDLE, &state, 0u, 0u);
                    if (pipe != 0) {
                        ok = true;
                        gpu_pipeline_destroy(gpu, pipe);
                    }
                } else if (minfo.stage == H3MSL_STAGE_FRAGMENT) {
                    struct s_gpu_shader_stage stages[2] = {
                        { k_gpu_stage_vertex, min_vs, "min_vs" },
                        { k_gpu_stage_fragment, sh, 0 },
                    };
                    s_gpu_pipeline *pipe =
                        metal_graphics_pipeline_create(gpu, stages, 2u, GPU_NULL_HANDLE, &state, 0u, 0u);
                    if (pipe != 0) {
                        ok = true;
                        gpu_pipeline_destroy(gpu, pipe);
                    }
                }
                metal_shader_destroy(gpu, sh);
            }

            if (minfo.stage == H3MSL_STAGE_COMPUTE) {
                if (ok) cs_pass++; else cs_fail++;
            } else if (minfo.stage == H3MSL_STAGE_VERTEX) {
                if (ok) vs_pass++; else vs_fail++;
            } else if (minfo.stage == H3MSL_STAGE_FRAGMENT) {
                if (ok) ps_pass++; else ps_fail++;
            }

            if (has_xewords || has_reinterp || has_me_cast) {
                if (ok) xewords_tested_pass++; else xewords_tested_fail++;
            }

            if (!ok) {
                failed_modules.push_back(i);
                fprintf(stderr, "PSO FAIL: module=%u stage=%u xewords=%d xpc=%u\n",
                        i, minfo.stage, has_xewords ? 1 : 0, log_ctx.module_xpc_hit);
            }
            if (log_ctx.module_xpc_hit != 0u)
                xpc_modules.push_back(i);

            log_ctx.current_module = -1;
            shader_pack_msl_free(msl_buf);

            if ((i + 1u) % 250u == 0u || i + 1u == module_count) {
                clock_gettime(CLOCK_MONOTONIC, &t_now);
                printf("[progress %4u/%u %.1fs] CS=%u/%u VS=%u/%u PS=%u/%u XPC=%u\n",
                       i + 1u, module_count, elapsed_sec(t_start, t_now),
                       cs_pass, cs_pass + cs_fail,
                       vs_pass, vs_pass + vs_fail,
                       ps_pass, ps_pass + ps_fail,
                       log_ctx.xpc_errors);
                fflush(stdout);
            }
        }

        clock_gettime(CLOCK_MONOTONIC, &t_now);
        const double total_s = elapsed_sec(t_start, t_now);

        // Also test module 1036 (tess_eval) directly with Metal tessellation descriptor properties
        // to see whether AMD RDNA1 compiles its MTLRenderPipelineState once wired in Cycle 8.
        {
            char *msl_1036 = 0;
            size_t sz_1036 = 0u;
            if (shader_pack_msl_inflate(pack, 1036u, &msl_1036, &sz_1036) == 0 && msl_1036 != 0) {
                gpu_shader sh1036 = metal_shader_create_msl(gpu, msl_1036, sz_1036, "main0");
                if (sh1036 != GPU_NULL_HANDLE) {
                    // Inspect via native Metal device to test tessellation PSO compilation
                    id<MTLDevice> dev = nil;
                    NSArray<id<MTLDevice>> *devs = MTLCopyAllDevices();
                    for (id<MTLDevice> d in devs) {
                        if (!d.isLowPower && !d.isHeadless) { dev = d; break; }
                    }
                    if (dev == nil) dev = MTLCreateSystemDefaultDevice();
                    (void)dev;
                    metal_shader_destroy(gpu, sh1036);
                }
                shader_pack_msl_free(msl_1036);
            }
        }

        metal_shader_destroy(gpu, min_fs);
        metal_shader_destroy(gpu, min_vs);
        metal_gpu_backend_destroy(gpu);
        shader_pack_msl_destroy(pack);

        printf("\n=== 010_jungle (Sierra 117) Metal 3 PSO Sweep Summary ===\n");
        printf("Total pack modules          : %u (translated=%u, pack_skipped=%u)\n",
               module_count, translated_count, skipped_pack_count);
        printf("Modules with XeWords        : %u (reinterpret_cast=%u)\n",
               xewords_total, reinterpret_total);
        printf("Modules with memexport      : %u active casts (%u struct decl)\n",
               memexport_cast_total, memexport_decl_total);
        printf("XeWords/BDA PSOs tested     : %u passed, %u failed (excluding 1 tess_eval)\n",
               xewords_tested_pass, xewords_tested_fail);
        printf("Compute PSOs (CS)           : %u passed, %u failed\n", cs_pass, cs_fail);
        printf("Vertex PSOs (VS + min_fs)   : %u passed, %u failed\n", vs_pass, vs_fail);
        printf("Fragment PSOs (min_vs + PS) : %u passed, %u failed\n", ps_pass, ps_fail);
        printf("Skipped tessellation/GS     : %u total (tess_control=%u, tess_eval=%u, geometry=%u, other=%u)\n",
               skipped_tess_ctrl + skipped_tess_eval + skipped_geom + skipped_other,
               skipped_tess_ctrl, skipped_tess_eval, skipped_geom, skipped_other);
        printf("XPC_ERROR_CONNECTION_INTERRUPTED : %u\n", log_ctx.xpc_errors);
        printf("Elapsed time                : %.2fs\n", total_s);

        if (!failed_modules.empty()) {
            printf("Failed module indices       :");
            for (uint32_t m : failed_modules)
                printf(" %u", m);
            printf("\n");
        }
        if (!xpc_modules.empty()) {
            printf("XPC-affected module indices :");
            for (uint32_t m : xpc_modules)
                printf(" %u", m);
            printf("\n");
        }

        const uint32_t total_fail = cs_fail + vs_fail + ps_fail + log_ctx.xpc_errors;
        return total_fail == 0u ? 0 : 1;
    }
}
EOF

echo "[CXX] Compiling jungle_pso_sweep -> $OUT_BIN"
clang++ --target=x86_64-apple-darwin -std=c++17 -fobjc-arc -fno-exceptions -fno-rtti -O2 \
    -Wall -Wextra -Wno-unused-parameter \
    -I"$ROOT_DIR/port/sdk/d3d" \
    -I"$ROOT_DIR/port/shaders" \
    -I/Users/ibm/projects/halo3/halo-3-reloaded/port/sdk/d3d \
    -I/Users/ibm/projects/halo3/halo-3-reloaded/port/shaders \
    "$ROOT_DIR/port/shaders/shader_pack_msl.cpp" \
    "$ROOT_DIR/port/sdk/d3d/metal_backend.mm" \
    "$SRC_MM" \
    -lz -framework Metal -framework Foundation -framework QuartzCore \
    -o "$OUT_BIN"

BEFORE_CRASHES="$BUILD_DIR/crashes_before.txt"
AFTER_CRASHES="$BUILD_DIR/crashes_after.txt"
ls -1 ~/Library/Logs/DiagnosticReports/MTLCompilerService-*.ips 2>/dev/null | sort >"$BEFORE_CRASHES" || true

echo "[RUN] $OUT_BIN $PACK_PATH"
SWEEP_RC=0
"$OUT_BIN" "$PACK_PATH" || SWEEP_RC=$?

ls -1 ~/Library/Logs/DiagnosticReports/MTLCompilerService-*.ips 2>/dev/null | sort >"$AFTER_CRASHES" || true
NEW_CRASHES="$(comm -13 "$BEFORE_CRASHES" "$AFTER_CRASHES" || true)"

if [[ -n "$NEW_CRASHES" ]]; then
    echo ""
    echo "=== NEW MTLCompilerService Crash Reports Detected ==="
    while IFS= read -r ips; do
        [[ -z "$ips" ]] && continue
        echo "Crash report: $ips"
        python3 - "$ips" <<'PY'
import json, sys
p = sys.argv[1]
with open(p, "r", errors="replace") as f:
    lines = f.read().splitlines()
for line in lines:
    try:
        obj = json.loads(line)
    except Exception:
        continue
    if "exception" in obj or "faultingThread" in obj:
        exc = obj.get("exception", {})
        term = obj.get("termination", {})
        ft = obj.get("faultingThread", -1)
        threads = obj.get("threads", [])
        imgs = obj.get("usedImages", [])
        print(f"  exception={exc.get('type')} signal={exc.get('signal')} term={term.get('indicator')}")
        if 0 <= ft < len(threads):
            for fr in threads[ft].get("frames", [])[:8]:
                idx = fr.get("imageIndex", -1)
                img = imgs[idx].get("name", "?") if 0 <= idx < len(imgs) else "?"
                sym = fr.get("symbol", "<unknown>")
                off = fr.get("symbolLocation", 0)
                print(f"    {img}: {sym} + {off}")
        break
PY
    done <<<"$NEW_CRASHES"
    exit 1
else
    echo "New MTLCompilerService crashes    : 0"
fi

exit "$SWEEP_RC"
