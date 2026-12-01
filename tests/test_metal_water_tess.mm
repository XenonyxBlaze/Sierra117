// Metal 3 water tessellation prep test:
//   1. Compiles and dispatches `water_tess_factors` on float[4], float[3], and
//      Xenos `water_tessellation` (1038) uint32[3] factor buffers, verifying
//      exact `MTLTriangleTessellationFactorsHalf` readback values.
//   2. Loads module 1036 (`[[ patch(triangle, 0) ]]`) from `010_jungle.h3msl`,
//      applies the `XeStreamDesc` BDA struct rewrite, creates an
//      `MTLRenderPipelineState` via `metal_water_tess_configure_rpd`, binds the
//      generated tessellation factor buffer, and executes `drawPatches:` into an
//      offscreen `RGBA8Unorm` render target on AMD Radeon Pro 5300M.

#import <Foundation/Foundation.h>
#import <Metal/Metal.h>

#include "metal_water_tess.h"
#include "shader_pack_msl.h"

#include <math.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <string>

#define CHECK(cond, msg)                                                       \
    do {                                                                       \
        if (!(cond)) {                                                         \
            fprintf(stderr, "FAIL [%s:%d]: %s\n", __FILE__, __LINE__, (msg));  \
            return 1;                                                          \
        }                                                                      \
    } while (0)

static const char k_default_pack_path[] =
    "/Users/ibm/projects/halo3/halo-3-macos/build/shader-sweep-010_jungle/010_jungle.h3msl";

static const char k_min_fs_msl[] = R"(
#include <metal_stdlib>
using namespace metal;

fragment float4 min_fs()
{
    return float4(0.25, 0.75, 1.0, 1.0);
}
)";

static float f16_to_f32(uint16_t h)
{
    const uint32_t sign = (uint32_t)(h & 0x8000u) << 16u;
    const uint32_t exp = (h >> 10u) & 0x1fu;
    const uint32_t mant = h & 0x03ffu;
    uint32_t bits = 0u;
    if (exp == 0u) {
        if (mant == 0u) {
            bits = sign;
        } else {
            uint32_t m = mant;
            int e = -14;
            while ((m & 0x0400u) == 0u) {
                m <<= 1u;
                e--;
            }
            m &= 0x03ffu;
            bits = sign | ((uint32_t)(e + 127) << 23u) | (m << 13u);
        }
    } else if (exp == 31u) {
        bits = sign | 0x7f800000u | (mant << 13u);
    } else {
        bits = sign | ((exp + 112u) << 23u) | (mant << 13u);
    }
    float f = 0.0f;
    memcpy(&f, &bits, sizeof(f));
    return f;
}

static uint32_t float_bits_be(float f)
{
    uint32_t bits = 0u;
    memcpy(&bits, &f, sizeof(bits));
    return __builtin_bswap32(bits);
}

static size_t find_matching_paren(const std::string &s, size_t open_idx)
{
    int depth = 0;
    for (size_t i = open_idx; i < s.size(); i++) {
        if (s[i] == '(')
            depth++;
        else if (s[i] == ')') {
            depth--;
            if (depth == 0)
                return i;
        }
    }
    return std::string::npos;
}

static void replace_all_substr(std::string &s, const std::string &from, const std::string &to)
{
    size_t pos = 0;
    while ((pos = s.find(from, pos)) != std::string::npos) {
        s.replace(pos, from.size(), to);
        pos += to.size();
    }
}

static std::string rewrite_msl_bda_structs(const std::string &src)
{
    static const char k_needle[] = "as_type<ulong>(";
    if (src.find(k_needle) == std::string::npos || src.find("struct XeWords") == std::string::npos)
        return src;

    std::string rewritten;
    rewritten.reserve(src.size() + 256u);
    bool rewrote_stream = false;
    bool rewrote_memexport = false;

    const std::string p_const = "reinterpret_cast<const device XeWords*>(";
    const std::string p_mut = "reinterpret_cast<device XeWords*>(";
    size_t pos = 0;
    while (pos < src.size()) {
        size_t hit = src.find(k_needle, pos);
        if (hit == std::string::npos) {
            rewritten.append(src, pos, src.size() - pos);
            break;
        }
        size_t cast_start = hit;
        bool has_cast = false;
        bool is_const_cast = false;
        if (hit >= p_const.size() && src.compare(hit - p_const.size(), p_const.size(), p_const) == 0) {
            cast_start = hit - p_const.size();
            has_cast = true;
            is_const_cast = true;
        } else if (hit >= p_mut.size() && src.compare(hit - p_mut.size(), p_mut.size(), p_mut) == 0) {
            cast_start = hit - p_mut.size();
            has_cast = true;
        }
        if (!has_cast) {
            rewritten.append(src, pos, hit - pos + 1u);
            pos = hit + 1u;
            continue;
        }
        size_t cast_open = hit - 1u;
        size_t cast_close = find_matching_paren(src, cast_open);
        size_t ulong_open = hit + sizeof(k_needle) - 2u;
        size_t ulong_close = find_matching_paren(src, ulong_open);
        if (cast_close == std::string::npos || ulong_close == std::string::npos || ulong_close > cast_close) {
            rewritten.append(src, pos, hit - pos + 1u);
            pos = hit + 1u;
            continue;
        }

        std::string inner = src.substr(ulong_open + 1u, ulong_close - ulong_open - 1u);
        if (inner.compare(0u, 6u, "uint2(") == 0 && inner.back() == ')')
            inner = inner.substr(6u, inner.size() - 7u);

        if (inner.size() > 3u && inner.compare(inner.size() - 3u, 3u, ".xy") == 0 &&
            inner.find(".stream[") != std::string::npos && inner.find(',') == std::string::npos) {
            rewritten.append(src, pos, cast_start - pos);
            rewritten.append(inner.substr(0, inner.size() - 3u));
            rewritten.append(".ptr");
            rewrote_stream = true;
            pos = cast_close + 1u;
            continue;
        }

        int depth = 0;
        size_t comma = std::string::npos;
        for (size_t i = 0; i < inner.size(); i++) {
            if (inner[i] == '(')
                depth++;
            else if (inner[i] == ')')
                depth--;
            else if (inner[i] == ',' && depth == 0) {
                comma = i;
                break;
            }
        }
        if (comma != std::string::npos) {
            std::string lo = inner.substr(0, comma);
            if (lo.find(".memexport[") != std::string::npos && lo.find(".z") != std::string::npos) {
                const char *null_ptr = is_const_cast ? ": (const device XeWords*)0" : ": (device XeWords*)0";
                replace_all_substr(lo, ".z", ".ptr");
                replace_all_substr(lo, ": 0u)", std::string(null_ptr) + ")");
                if (lo.size() >= 4u && lo.compare(lo.size() - 4u, 4u, ": 0u") == 0)
                    lo.replace(lo.size() - 4u, 4u, null_ptr);
                rewritten.append(src, pos, cast_start - pos);
                rewritten.append("(");
                rewritten.append(lo);
                rewritten.append(")");
                rewrote_memexport = true;
                pos = cast_close + 1u;
                continue;
            }
        }

        rewritten.append(src, pos, cast_close - pos + 1u);
        pos = cast_close + 1u;
    }

    if (!rewrote_stream && !rewrote_memexport)
        return src;

    std::string decls;
    if (rewrote_stream) {
        decls += "\n\nstruct XeStreamDesc\n{\n    device XeWords* ptr;\n    uint z;\n    uint w;\n};";
        replace_all_substr(rewritten, "uint4 stream[16];", "XeStreamDesc stream[16];");
    }
    if (rewrote_memexport) {
        decls += "\n\nstruct XeMemexportDesc\n{\n    uint x;\n    uint y;\n    device XeWords* ptr;\n};";
        replace_all_substr(rewritten, "uint4 memexport[4];", "XeMemexportDesc memexport[4];");
    }

    size_t xw_def = rewritten.find("struct XeWords\n{");
    if (xw_def == std::string::npos)
        xw_def = rewritten.find("struct XeWords {");
    if (xw_def != std::string::npos) {
        size_t semi = rewritten.find("};", xw_def);
        if (semi != std::string::npos)
            rewritten.insert(semi + 2u, decls);
    }
    return rewritten;
}

static id<MTLDevice> select_discrete_metal_device(void)
{
    NSArray<id<MTLDevice>> *devices = MTLCopyAllDevices();
    for (id<MTLDevice> d in devices) {
        if (!d.isLowPower && !d.isHeadless)
            return d;
    }
    for (id<MTLDevice> d in devices) {
        if (!d.isLowPower)
            return d;
    }
    return MTLCreateSystemDefaultDevice();
}

struct s_xe_system_host {
    float ndc_scale[4];
    float ndc_offset[4];
    float pixel_scale[4];
    uint32_t alpha_test[4];
    float color_exp_bias[4];
    uint32_t memexport[4][4];
    float point[4];
    uint32_t vertex0[4];
    float tessellation[4];
    float clip_planes[6][4];
};
static_assert(sizeof(s_xe_system_host) == 288u, "s_xe_system_host must match XeSystem (288 bytes)");

struct s_xe_stream_desc_host {
    uint64_t ptr;
    uint32_t z;
    uint32_t w;
};

struct s_xe_vertex_fetch_host {
    s_xe_stream_desc_host stream[16];
    uint32_t element[32][4];
    uint32_t unpack[32][4];
    float denominator[32][4];
};
static_assert(sizeof(s_xe_vertex_fetch_host) == 1792u, "s_xe_vertex_fetch_host must match XeVertexFetch");

static int verify_factor_patch(const MTLTriangleTessellationFactorsHalf &got,
                               float e0, float e1, float e2, float inside,
                               const char *label, uint32_t patch_idx)
{
    const float g0 = f16_to_f32(got.edgeTessellationFactor[0]);
    const float g1 = f16_to_f32(got.edgeTessellationFactor[1]);
    const float g2 = f16_to_f32(got.edgeTessellationFactor[2]);
    const float gi = f16_to_f32(got.insideTessellationFactor);
    if (g0 != e0 || g1 != e1 || g2 != e2 || gi != inside) {
        fprintf(stderr,
                "FAIL (%s patch %u): expected (%.4f, %.4f, %.4f; in=%.4f), got (%.4f, %.4f, %.4f; in=%.4f)\n",
                label, patch_idx, e0, e1, e2, inside, g0, g1, g2, gi);
        return 1;
    }
    return 0;
}

int main(int argc, char **argv)
{
    const char *pack_path = (argc >= 2 && argv[1] != nullptr) ? argv[1] : k_default_pack_path;

    @autoreleasepool {
        id<MTLDevice> dev = select_discrete_metal_device();
        CHECK(dev != nil, "Metal device available");
        printf("Selected GPU: %s (Metal3=%d)\n",
               dev.name.UTF8String, [dev supportsFamily:MTLGPUFamilyMetal3] ? 1 : 0);

        id<MTLCommandQueue> queue = [dev newCommandQueue];
        CHECK(queue != nil, "MTLCommandQueue created");

        // ---- 1. Compile and test the water tessellation factor compute kernel ----
        NSError *err = nil;
        id<MTLComputePipelineState> comp_pso = metal_water_tess_compile_kernel(dev, &err);
        if (comp_pso == nil) {
            fprintf(stderr, "Compute compile error: %s\n",
                    err != nil ? err.localizedDescription.UTF8String : "unknown");
        }
        CHECK(comp_pso != nil && err == nil, "metal_water_tess_compile_kernel succeeded");

        // 1a. float[4] mode: normal + out-of-range + NaN clamping
        {
            const float in_f4[3][4] = {
                { 1.0f, 4.0f, 8.0f, 2.0f },
                { 0.0f, 64.0f, 3.5f, 1.5f },
                { -5.0f, 16.0f, NAN, 100.0f },
            };
            id<MTLBuffer> src_buf = [dev newBufferWithBytes:in_f4
                                                    length:sizeof(in_f4)
                                                   options:MTLResourceStorageModeShared];
            id<MTLBuffer> dst_buf = [dev newBufferWithLength:3u * METAL_WATER_TESS_FACTOR_BYTES
                                                     options:MTLResourceStorageModeShared];
            CHECK(src_buf != nil && dst_buf != nil, "float4 test buffers created");

            id<MTLCommandBuffer> cb = [queue commandBuffer];
            id<MTLComputeCommandEncoder> enc = [cb computeCommandEncoder];
            metal_water_tess_dispatch_factors(enc, comp_pso, src_buf, 0u, dst_buf, 0u, 3u,
                                              k_metal_water_tess_input_float4,
                                              k_metal_water_tess_endian_none, 0u, 1.0f, 16.0f);
            [enc endEncoding];
            [cb commit];
            [cb waitUntilCompleted];
            CHECK(cb.status == MTLCommandBufferStatusCompleted && cb.error == nil,
                  "float4 compute dispatch completed with zero errors");

            const MTLTriangleTessellationFactorsHalf *out =
                (const MTLTriangleTessellationFactorsHalf *)dst_buf.contents;
            CHECK(verify_factor_patch(out[0], 1.0f, 4.0f, 8.0f, 2.0f, "float4", 0u) == 0, "float4 patch 0");
            CHECK(verify_factor_patch(out[1], 1.0f, 16.0f, 3.5f, 1.5f, "float4", 1u) == 0, "float4 patch 1");
            CHECK(verify_factor_patch(out[2], 1.0f, 16.0f, 1.0f, 16.0f, "float4", 2u) == 0, "float4 patch 2");
        }

        // 1b. float[3] mode: auto inside = min(e0, e1, e2)
        {
            const float in_f3[2][3] = {
                { 2.0f, 7.0f, 4.0f },
                { 0.25f, 32.0f, 5.5f },
            };
            id<MTLBuffer> src_buf = [dev newBufferWithBytes:in_f3
                                                    length:sizeof(in_f3)
                                                   options:MTLResourceStorageModeShared];
            id<MTLBuffer> dst_buf = [dev newBufferWithLength:2u * METAL_WATER_TESS_FACTOR_BYTES
                                                     options:MTLResourceStorageModeShared];
            CHECK(src_buf != nil && dst_buf != nil, "float3 test buffers created");

            id<MTLCommandBuffer> cb = [queue commandBuffer];
            id<MTLComputeCommandEncoder> enc = [cb computeCommandEncoder];
            metal_water_tess_dispatch_factors(enc, comp_pso, src_buf, 0u, dst_buf, 0u, 2u,
                                              k_metal_water_tess_input_float3,
                                              k_metal_water_tess_endian_none, 0u, 1.0f, 16.0f);
            [enc endEncoding];
            [cb commit];
            [cb waitUntilCompleted];
            CHECK(cb.status == MTLCommandBufferStatusCompleted && cb.error == nil,
                  "float3 compute dispatch completed with zero errors");

            const MTLTriangleTessellationFactorsHalf *out =
                (const MTLTriangleTessellationFactorsHalf *)dst_buf.contents;
            CHECK(verify_factor_patch(out[0], 2.0f, 7.0f, 4.0f, 2.0f, "float3", 0u) == 0, "float3 patch 0");
            CHECK(verify_factor_patch(out[1], 1.0f, 16.0f, 5.5f, 1.0f, "float3", 1u) == 0, "float3 patch 1");
        }

        // 1c. Xenos water_tessellation (1038) uint32[3] mode: GPUENDIAN_8IN32 + 1.0f + clamp + (e1, e2, e0) remap
        {
            const uint32_t in_xe[2][3] = {
                { float_bits_be(0.0f), float_bits_be(3.0f), float_bits_be(7.0f) },
                { float_bits_be(15.0f), float_bits_be(30.0f), float_bits_be(2.5f) },
            };
            id<MTLBuffer> src_buf = [dev newBufferWithBytes:in_xe
                                                    length:sizeof(in_xe)
                                                   options:MTLResourceStorageModeShared];
            id<MTLBuffer> dst_buf = [dev newBufferWithLength:2u * METAL_WATER_TESS_FACTOR_BYTES
                                                     options:MTLResourceStorageModeShared];
            CHECK(src_buf != nil && dst_buf != nil, "xenos_u32x3 test buffers created");

            id<MTLCommandBuffer> cb = [queue commandBuffer];
            id<MTLComputeCommandEncoder> enc = [cb computeCommandEncoder];
            metal_water_tess_dispatch_factors(enc, comp_pso, src_buf, 0u, dst_buf, 0u, 2u,
                                              k_metal_water_tess_input_xenos_u32x3,
                                              k_metal_water_tess_endian_8in32, 1u, 1.0f, 16.0f);
            [enc endEncoding];
            [cb commit];
            [cb waitUntilCompleted];
            CHECK(cb.status == MTLCommandBufferStatusCompleted && cb.error == nil,
                  "xenos_u32x3 compute dispatch completed with zero errors");

            const MTLTriangleTessellationFactorsHalf *out =
                (const MTLTriangleTessellationFactorsHalf *)dst_buf.contents;
            // Patch 0: +1.0 -> (1, 4, 8), remap (e1, e2, e0) -> (4, 8, 1), inside = 1
            CHECK(verify_factor_patch(out[0], 4.0f, 8.0f, 1.0f, 1.0f, "xenos_u32x3", 0u) == 0,
                  "xenos_u32x3 patch 0");
            // Patch 1: +1.0 -> (16, 31, 3.5), clamp [1,16] -> (16, 16, 3.5), remap -> (16, 3.5, 16), inside = 3.5
            CHECK(verify_factor_patch(out[1], 16.0f, 3.5f, 16.0f, 3.5f, "xenos_u32x3", 1u) == 0,
                  "xenos_u32x3 patch 1");
        }
        printf("PASS: water_tess_factors compute kernel verified (float4, float3, xenos_u32x3)\n");

        // ---- 2. Load module 1036 from 010_jungle.h3msl, build tess PSO, and execute drawPatches: ----
        s_shader_pack_msl *pack = 0;
        if (shader_pack_msl_load(pack_path, &pack) != 0 || pack == 0) {
            fprintf(stderr, "FAIL: shader_pack_msl_load(%s): %s\n",
                    pack_path, shader_pack_msl_last_error());
            return 1;
        }
        struct s_shader_pack_msl_module_info minfo = {};
        CHECK(shader_pack_msl_module_info(pack, 1036u, &minfo) == 0, "module 1036 metadata loaded");
        CHECK(minfo.stage == H3MSL_STAGE_TESS_EVAL && minfo.translated != 0,
              "module 1036 is translated H3MSL_STAGE_TESS_EVAL");

        char *raw_msl = 0;
        size_t raw_size = 0u;
        CHECK(shader_pack_msl_inflate(pack, 1036u, &raw_msl, &raw_size) == 0 && raw_msl != 0,
              "module 1036 inflated");
        std::string patched_msl = rewrite_msl_bda_structs(std::string(raw_msl, raw_size));
        shader_pack_msl_free(raw_msl);
        shader_pack_msl_destroy(pack);

        CHECK(patched_msl.find("struct XeStreamDesc") != std::string::npos,
              "module 1036 BDA XeStreamDesc rewrite applied");

        MTLCompileOptions *opts = [[MTLCompileOptions alloc] init];
        if ([dev supportsFamily:MTLGPUFamilyMetal3])
            opts.languageVersion = MTLLanguageVersion3_0;

        NSString *src_1036 = [[NSString alloc] initWithBytes:patched_msl.data()
                                                      length:patched_msl.size()
                                                    encoding:NSUTF8StringEncoding];
        err = nil;
        id<MTLLibrary> lib_1036 = [dev newLibraryWithSource:src_1036 options:opts error:&err];
        if (lib_1036 == nil) {
            fprintf(stderr, "1036 compile error: %s\n",
                    err != nil ? err.localizedDescription.UTF8String : "unknown");
        }
        CHECK(lib_1036 != nil && err == nil, "module 1036 MTLLibrary compiled");

        id<MTLFunction> fn_1036 = [lib_1036 newFunctionWithName:@"main0"];
        CHECK(fn_1036 != nil, "module 1036 main0 resolved");
        CHECK(fn_1036.patchType == MTLPatchTypeTriangle, "module 1036 patchType == MTLPatchTypeTriangle");
        CHECK(fn_1036.patchControlPointCount == 0, "module 1036 patchControlPointCount == 0");

        NSString *fs_src = [[NSString alloc] initWithBytes:k_min_fs_msl
                                                    length:sizeof(k_min_fs_msl) - 1u
                                                  encoding:NSUTF8StringEncoding];
        id<MTLLibrary> lib_fs = [dev newLibraryWithSource:fs_src options:opts error:&err];
        CHECK(lib_fs != nil && err == nil, "min_fs MTLLibrary compiled");
        id<MTLFunction> fn_fs = [lib_fs newFunctionWithName:@"min_fs"];
        CHECK(fn_fs != nil, "min_fs resolved");

        MTLRenderPipelineDescriptor *rpd = [[MTLRenderPipelineDescriptor alloc] init];
        rpd.vertexFunction = fn_1036;
        rpd.fragmentFunction = fn_fs;
        rpd.colorAttachments[0].pixelFormat = MTLPixelFormatRGBA8Unorm;
        metal_water_tess_configure_rpd(rpd);

        err = nil;
        id<MTLRenderPipelineState> render_pso = [dev newRenderPipelineStateWithDescriptor:rpd error:&err];
        if (render_pso == nil) {
            fprintf(stderr, "1036 PSO error: %s\n",
                    err != nil ? err.localizedDescription.UTF8String : "unknown");
        }
        CHECK(render_pso != nil && err == nil, "module 1036 tessellation MTLRenderPipelineState created");

        // Allocate shader resources for module 1036
        id<MTLBuffer> buf_float_vs = [dev newBufferWithLength:4096u options:MTLResourceStorageModeShared];
        id<MTLBuffer> buf_bool_loop = [dev newBufferWithLength:160u options:MTLResourceStorageModeShared];
        id<MTLBuffer> buf_fetch = [dev newBufferWithLength:1280u options:MTLResourceStorageModeShared];
        id<MTLBuffer> buf_system = [dev newBufferWithLength:sizeof(s_xe_system_host)
                                                   options:MTLResourceStorageModeShared];
        id<MTLBuffer> buf_vfetch = [dev newBufferWithLength:sizeof(s_xe_vertex_fetch_host)
                                                   options:MTLResourceStorageModeShared];
        id<MTLBuffer> buf_dummy_vtx = [dev newBufferWithLength:4096u options:MTLResourceStorageModeShared];
        CHECK(buf_float_vs != nil && buf_bool_loop != nil && buf_fetch != nil &&
              buf_system != nil && buf_vfetch != nil && buf_dummy_vtx != nil,
              "1036 constant and BDA vertex buffers allocated");

        memset(buf_float_vs.contents, 0, 4096u);
        memset(buf_bool_loop.contents, 0, 160u);
        memset(buf_fetch.contents, 0, 1280u);
        memset(buf_system.contents, 0, sizeof(s_xe_system_host));
        memset(buf_vfetch.contents, 0, sizeof(s_xe_vertex_fetch_host));
        memset(buf_dummy_vtx.contents, 0, 4096u);

        s_xe_system_host *sys = (s_xe_system_host *)buf_system.contents;
        for (int i = 0; i < 4; i++)
            sys->ndc_scale[i] = 1.0f;
        for (int p = 0; p < 6; p++)
            sys->clip_planes[p][3] = 1.0f;

        s_xe_vertex_fetch_host *vf = (s_xe_vertex_fetch_host *)buf_vfetch.contents;
        const uint64_t dummy_addr = buf_dummy_vtx.gpuAddress;
        for (int i = 0; i < 16; i++) {
            vf->stream[i].ptr = dummy_addr;
            vf->stream[i].z = 0u;
            vf->stream[i].w = 16u;
        }
        for (int i = 0; i < 32; i++) {
            for (int c = 0; c < 4; c++)
                vf->denominator[i][c] = 1.0f;
        }

        // Dummy textures matching tf23_2d, tf22_3d, tf22_stacked, tf21_2d
        MTLTextureDescriptor *td2d = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatRGBA8Unorm
                                                                                      width:1u
                                                                                     height:1u
                                                                                  mipmapped:NO];
        td2d.usage = MTLTextureUsageShaderRead;
        id<MTLTexture> tex_2d = [dev newTextureWithDescriptor:td2d];

        MTLTextureDescriptor *td3d = [[MTLTextureDescriptor alloc] init];
        td3d.textureType = MTLTextureType3D;
        td3d.pixelFormat = MTLPixelFormatRGBA8Unorm;
        td3d.width = 1u;
        td3d.height = 1u;
        td3d.depth = 1u;
        td3d.usage = MTLTextureUsageShaderRead;
        id<MTLTexture> tex_3d = [dev newTextureWithDescriptor:td3d];

        MTLTextureDescriptor *td_arr = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatRGBA8Unorm
                                                                                        width:1u
                                                                                       height:1u
                                                                                    mipmapped:NO];
        td_arr.textureType = MTLTextureType2DArray;
        td_arr.arrayLength = 1u;
        td_arr.usage = MTLTextureUsageShaderRead;
        id<MTLTexture> tex_arr = [dev newTextureWithDescriptor:td_arr];

        MTLSamplerDescriptor *sd = [[MTLSamplerDescriptor alloc] init];
        id<MTLSamplerState> sampler = [dev newSamplerStateWithDescriptor:sd];

        // Offscreen 64x64 RGBA8Unorm render target
        MTLTextureDescriptor *rt_desc = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatRGBA8Unorm
                                                                                         width:64u
                                                                                        height:64u
                                                                                     mipmapped:NO];
        rt_desc.usage = MTLTextureUsageRenderTarget | MTLTextureUsageShaderRead;
        rt_desc.storageMode = MTLStorageModePrivate;
        id<MTLTexture> rt_tex = [dev newTextureWithDescriptor:rt_desc];
        CHECK(tex_2d != nil && tex_3d != nil && tex_arr != nil && sampler != nil && rt_tex != nil,
              "textures, sampler, and offscreen RGBA8Unorm render target created");

        // Generate 1-patch tessellation factor buffer via compute kernel and run drawPatches:
        const float patch_factors[4] = { 4.0f, 6.0f, 8.0f, 4.0f };
        id<MTLBuffer> factor_src = [dev newBufferWithBytes:patch_factors
                                                   length:sizeof(patch_factors)
                                                  options:MTLResourceStorageModeShared];
        id<MTLBuffer> factor_dst = [dev newBufferWithLength:METAL_WATER_TESS_FACTOR_BYTES
                                                   options:MTLResourceStorageModeShared];
        CHECK(factor_src != nil && factor_dst != nil, "drawPatches factor buffers created");

        id<MTLCommandBuffer> cb = [queue commandBuffer];
        CHECK(cb != nil, "command buffer created");

        id<MTLComputeCommandEncoder> comp_enc = [cb computeCommandEncoder];
        CHECK(comp_enc != nil, "compute encoder created");
        metal_water_tess_dispatch_factors(comp_enc, comp_pso, factor_src, 0u, factor_dst, 0u, 1u,
                                          k_metal_water_tess_input_float4,
                                          k_metal_water_tess_endian_none, 1u, 1.0f, 16.0f);
        [comp_enc endEncoding];

        MTLRenderPassDescriptor *pass = [MTLRenderPassDescriptor renderPassDescriptor];
        pass.colorAttachments[0].texture = rt_tex;
        pass.colorAttachments[0].loadAction = MTLLoadActionClear;
        pass.colorAttachments[0].clearColor = MTLClearColorMake(0.0, 0.0, 0.0, 1.0);
        pass.colorAttachments[0].storeAction = MTLStoreActionStore;

        id<MTLRenderCommandEncoder> render_enc = [cb renderCommandEncoderWithDescriptor:pass];
        CHECK(render_enc != nil, "render command encoder created");
        [render_enc setRenderPipelineState:render_pso];
        [render_enc setViewport:MTLViewport{ 0.0, 0.0, 64.0, 64.0, 0.0, 1.0 }];
        [render_enc setScissorRect:MTLScissorRect{ 0u, 0u, 64u, 64u }];
        [render_enc useResource:buf_dummy_vtx usage:MTLResourceUsageRead stages:MTLRenderStageVertex];
        [render_enc setVertexBuffer:buf_float_vs offset:0u atIndex:0u];
        [render_enc setVertexBuffer:buf_bool_loop offset:0u atIndex:1u];
        [render_enc setVertexBuffer:buf_fetch offset:0u atIndex:2u];
        [render_enc setVertexBuffer:buf_system offset:0u atIndex:3u];
        [render_enc setVertexBuffer:buf_vfetch offset:0u atIndex:4u];
        [render_enc setVertexTexture:tex_2d atIndex:0u];
        [render_enc setVertexTexture:tex_3d atIndex:1u];
        [render_enc setVertexTexture:tex_arr atIndex:2u];
        [render_enc setVertexTexture:tex_2d atIndex:3u];
        [render_enc setVertexSamplerState:sampler atIndex:0u];
        [render_enc setVertexSamplerState:sampler atIndex:1u];
        [render_enc setVertexSamplerState:sampler atIndex:2u];
        [render_enc setTessellationFactorBuffer:factor_dst offset:0u instanceStride:0u];
        [render_enc drawPatches:0u
                     patchStart:0u
                     patchCount:1u
               patchIndexBuffer:nil
         patchIndexBufferOffset:0u
                  instanceCount:1u
                   baseInstance:0u];
        [render_enc endEncoding];

        [cb commit];
        [cb waitUntilCompleted];
        if (cb.error != nil) {
            fprintf(stderr, "Command buffer error: %s\n", cb.error.localizedDescription.UTF8String);
        }
        CHECK(cb.status == MTLCommandBufferStatusCompleted && cb.error == nil,
              "module 1036 drawPatches completed on GPU with zero Metal errors");

        printf("PASS: module 1036 PSO + drawPatches(patchCount=1) completed with zero Metal errors on %s\n",
               dev.name.UTF8String);
        return 0;
    }
}
