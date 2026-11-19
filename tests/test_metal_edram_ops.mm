// GPU dispatch verification for all 6 Metal 3 EDRAM/PWL/gamma/resolve compute helper ops.

#import <Foundation/Foundation.h>
#import <Metal/Metal.h>

#include "metal_backend.h"

#include <math.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <vector>

#define CHECK(cond, msg)                                                       \
    do {                                                                       \
        if (!(cond)) {                                                         \
            fprintf(stderr, "FAIL [%s:%d]: %s\n", __FILE__, __LINE__, (msg));  \
            return 1;                                                          \
        }                                                                      \
    } while (0)

static void test_log(void *context, const char *text)
{
    (void)context;
    if (text != 0)
        fprintf(stdout, "[backend] %s", text);
}

static uint16_t float_to_f16(float value)
{
    uint32_t bits = 0u;
    memcpy(&bits, &value, sizeof(bits));
    const uint32_t sign = (bits >> 16u) & 0x8000u;
    const int32_t exp = (int32_t)((bits >> 23u) & 0xffu) - 127 + 15;
    uint32_t mant = bits & 0x7fffffu;
    if (exp <= 0) {
        if (exp < -10)
            return (uint16_t)sign;
        mant = (mant | 0x800000u) >> (uint32_t)(1 - exp);
        return (uint16_t)(sign | ((mant + 0x1000u) >> 13u));
    }
    if (exp >= 31)
        return (uint16_t)(sign | 0x7c00u);
    return (uint16_t)(sign | ((uint32_t)exp << 10u) | ((mant + 0x1000u) >> 13u));
}

static uint32_t u8_abs_diff(uint8_t a, uint8_t b)
{
    return a >= b ? (uint32_t)(a - b) : (uint32_t)(b - a);
}

int main(void)
{
    @autoreleasepool {
        s_gpu_backend_create_info info = {};
        info.application_name = "halo3_metal_edram_ops_test";
        info.window_system = k_gpu_window_system_none;
        info.validation = 0;
        info.frames_in_flight = 2;
        info.device_index = -1; // discrete GPU first (AMD Radeon Pro 5300M)
        info.log = test_log;

        s_gpu_backend *gpu = 0;
        CHECK(metal_gpu_backend_create(&info, &gpu) == k_gpu_ok && gpu != 0,
              "metal_gpu_backend_create succeeded");

        const s_gpu_caps *caps = gpu_caps(gpu);
        CHECK(caps != 0, "gpu_caps non-null");
        printf("Selected GPU: %s (Metal %u.%u)\n",
               caps->device_name, caps->api_major, caps->api_minor);

        const uint32_t helper_count = metal_backend_helper_pipeline_count(gpu);
        printf("Helper compute pipelines compiled: %u / 11\n", helper_count);
        CHECK(helper_count == 11u, "all 11 helper compute pipelines compiled");

        // ---- 1. op_cmd_convert_pwl (encode + decode) ----
        {
            const uint32_t k_w = 20u;
            const uint32_t k_h = 12u;
            const uint32_t k_bytes = k_w * k_h * 4u;

            s_gpu_image_desc src_desc = {};
            src_desc.view_type = k_gpu_view_2d;
            src_desc.format = k_gpu_format_r8g8b8a8_unorm;
            src_desc.width = k_w;
            src_desc.height = k_h;
            src_desc.usage = k_gpu_image_sampled | k_gpu_image_transfer_dst;

            s_gpu_image_desc dst_desc = {};
            dst_desc.view_type = k_gpu_view_2d;
            dst_desc.format = k_gpu_format_r8g8b8a8_unorm;
            dst_desc.width = k_w;
            dst_desc.height = k_h;
            dst_desc.usage = k_gpu_image_sampled | k_gpu_image_storage | k_gpu_image_transfer_src;

            s_gpu_image *img_src = gpu_image_create(gpu, &src_desc);
            s_gpu_image *img_enc = gpu_image_create(gpu, &dst_desc);
            s_gpu_image *img_dec = gpu_image_create(gpu, &dst_desc);
            CHECK(img_src != 0 && img_enc != 0 && img_dec != 0, "PWL images created");

            std::vector<uint8_t> pixels(k_bytes, 0u);
            // (0, 0): (0, 64, 128, 200) -> PWL encode -> (0, 128, 192, 200) -> PWL decode -> (0, 64, 128, 200)
            pixels[0] = 0u;
            pixels[1] = 64u;
            pixels[2] = 128u;
            pixels[3] = 200u;
            // (19, 11): (16, 32, 255, 77) -> PWL encode -> (64, 96, 255, 77) -> PWL decode -> (16, 32, 255, 77)
            const size_t last = ((size_t)(k_h - 1u) * k_w + (k_w - 1u)) * 4u;
            pixels[last + 0u] = 16u;
            pixels[last + 1u] = 32u;
            pixels[last + 2u] = 255u;
            pixels[last + 3u] = 77u;

            s_gpu_image_region reg = {};
            reg.width = k_w;
            reg.height = k_h;
            reg.depth = 1u;
            reg.layer_count = 1u;
            CHECK(gpu_image_upload(gpu, img_src, &reg, 1u, pixels.data(), k_bytes) == k_gpu_ok,
                  "PWL source uploaded");

            s_gpu_buffer *rb_enc = gpu_buffer_create(gpu, k_bytes, k_gpu_buffer_transfer_dst, k_gpu_memory_readback);
            s_gpu_buffer *rb_dec = gpu_buffer_create(gpu, k_bytes, k_gpu_buffer_transfer_dst, k_gpu_memory_readback);
            CHECK(rb_enc != 0 && rb_dec != 0, "PWL readback buffers created");

            CHECK(gpu_frame_begin(gpu) == k_gpu_ok, "PWL frame begin");
            CHECK(gpu_cmd_convert_pwl(gpu, img_src, img_enc, 1u) == 1u, "pwl_encode dispatched");
            CHECK(gpu_cmd_convert_pwl(gpu, img_enc, img_dec, 0u) == 1u, "pwl_decode dispatched");
            gpu_cmd_copy_image_to_buffer(gpu, img_enc, 0u, 0u, 0, 0, k_w, k_h, rb_enc, 0u);
            gpu_cmd_copy_image_to_buffer(gpu, img_dec, 0u, 0u, 0, 0, k_w, k_h, rb_dec, 0u);
            CHECK(gpu_frame_end(gpu, 1u) == k_gpu_ok, "PWL frame end");

            const uint8_t *enc_out = (const uint8_t *)gpu_buffer_mapped(gpu, rb_enc);
            const uint8_t *dec_out = (const uint8_t *)gpu_buffer_mapped(gpu, rb_dec);
            CHECK(enc_out != 0 && dec_out != 0, "PWL readback mapped");

            printf("PWL (0,0): in=(0,64,128,200) -> enc=(%u,%u,%u,%u) -> dec=(%u,%u,%u,%u)\n",
                   enc_out[0], enc_out[1], enc_out[2], enc_out[3],
                   dec_out[0], dec_out[1], dec_out[2], dec_out[3]);
            CHECK(enc_out[0] == 0u && u8_abs_diff(enc_out[1], 128u) <= 1u &&
                  u8_abs_diff(enc_out[2], 192u) <= 1u && enc_out[3] == 200u,
                  "pwl_encode (0,0) matched expected PWL code");
            CHECK(dec_out[0] == 0u && u8_abs_diff(dec_out[1], 64u) <= 1u &&
                  u8_abs_diff(dec_out[2], 128u) <= 1u && dec_out[3] == 200u,
                  "pwl_decode (0,0) round-tripped");

            printf("PWL (19,11): in=(16,32,255,77) -> enc=(%u,%u,%u,%u) -> dec=(%u,%u,%u,%u)\n",
                   enc_out[last + 0u], enc_out[last + 1u], enc_out[last + 2u], enc_out[last + 3u],
                   dec_out[last + 0u], dec_out[last + 1u], dec_out[last + 2u], dec_out[last + 3u]);
            CHECK(u8_abs_diff(enc_out[last + 0u], 64u) <= 1u &&
                  u8_abs_diff(enc_out[last + 1u], 96u) <= 1u &&
                  enc_out[last + 2u] == 255u && enc_out[last + 3u] == 77u,
                  "pwl_encode (19,11) matched expected PWL code");
            CHECK(u8_abs_diff(dec_out[last + 0u], 16u) <= 1u &&
                  u8_abs_diff(dec_out[last + 1u], 32u) <= 1u &&
                  dec_out[last + 2u] == 255u && dec_out[last + 3u] == 77u,
                  "pwl_decode (19,11) round-tripped");

            gpu_buffer_destroy(gpu, rb_dec);
            gpu_buffer_destroy(gpu, rb_enc);
            gpu_image_destroy(gpu, img_dec);
            gpu_image_destroy(gpu, img_enc);
            gpu_image_destroy(gpu, img_src);
        }

        // ---- 2. op_cmd_reinterpret_7e3 ----
        {
            const uint32_t k_w = 16u;
            const uint32_t k_h = 8u;
            const uint32_t k_src_bytes = k_w * k_h * 8u;
            const uint32_t k_dst_bytes = k_w * k_h * 4u;

            s_gpu_image_desc src_desc = {};
            src_desc.view_type = k_gpu_view_2d;
            src_desc.format = k_gpu_format_r16g16b16a16_sfloat;
            src_desc.width = k_w;
            src_desc.height = k_h;
            src_desc.usage = k_gpu_image_sampled | k_gpu_image_transfer_dst;

            s_gpu_image_desc dst_desc = {};
            dst_desc.view_type = k_gpu_view_2d;
            dst_desc.format = k_gpu_format_a2b10g10r10_unorm;
            dst_desc.width = k_w;
            dst_desc.height = k_h;
            dst_desc.usage = k_gpu_image_sampled | k_gpu_image_storage | k_gpu_image_transfer_src;

            s_gpu_image *img_src = gpu_image_create(gpu, &src_desc);
            s_gpu_image *img_dst = gpu_image_create(gpu, &dst_desc);
            CHECK(img_src != 0 && img_dst != 0, "7e3 images created");

            std::vector<uint16_t> fp16_pixels(k_w * k_h * 4u, 0u);
            // (0, 0): (1.0, 0.5, 2.0, 0.75) -> 7e3 = (384, 256, 512, A=2)
            fp16_pixels[0] = float_to_f16(1.0f);
            fp16_pixels[1] = float_to_f16(0.5f);
            fp16_pixels[2] = float_to_f16(2.0f);
            fp16_pixels[3] = float_to_f16(0.75f);
            // (15, 7): (0.0, 4.0, 31.875, 1.0) -> 7e3 = (0, 640, 1023, A=3)
            const size_t last_idx = ((size_t)(k_h - 1u) * k_w + (k_w - 1u)) * 4u;
            fp16_pixels[last_idx + 0u] = float_to_f16(0.0f);
            fp16_pixels[last_idx + 1u] = float_to_f16(4.0f);
            fp16_pixels[last_idx + 2u] = float_to_f16(31.875f);
            fp16_pixels[last_idx + 3u] = float_to_f16(1.0f);

            s_gpu_image_region reg = {};
            reg.width = k_w;
            reg.height = k_h;
            reg.depth = 1u;
            reg.layer_count = 1u;
            CHECK(gpu_image_upload(gpu, img_src, &reg, 1u, fp16_pixels.data(), k_src_bytes) == k_gpu_ok,
                  "7e3 source uploaded");

            s_gpu_buffer *rb = gpu_buffer_create(gpu, k_dst_bytes, k_gpu_buffer_transfer_dst, k_gpu_memory_readback);
            CHECK(rb != 0, "7e3 readback buffer created");

            CHECK(gpu_frame_begin(gpu) == k_gpu_ok, "7e3 frame begin");
            gpu_cmd_reinterpret_7e3(gpu, img_src, img_dst);
            gpu_cmd_copy_image_to_buffer(gpu, img_dst, 0u, 0u, 0, 0, k_w, k_h, rb, 0u);
            CHECK(gpu_frame_end(gpu, 1u) == k_gpu_ok, "7e3 frame end");

            const uint32_t *words = (const uint32_t *)gpu_buffer_mapped(gpu, rb);
            CHECK(words != 0, "7e3 readback mapped");

            const uint32_t w0 = words[0];
            const uint32_t r0 = w0 & 0x3ffu;
            const uint32_t g0 = (w0 >> 10u) & 0x3ffu;
            const uint32_t b0 = (w0 >> 20u) & 0x3ffu;
            const uint32_t a0 = (w0 >> 30u) & 0x3u;
            printf("7e3 (0,0): word=0x%08x -> (r=%u, g=%u, b=%u, a=%u)\n", w0, r0, g0, b0, a0);
            CHECK(r0 == 384u && g0 == 256u && b0 == 512u && a0 == 2u, "7e3 (0,0) encoded accurately");

            const uint32_t w1 = words[(size_t)(k_h - 1u) * k_w + (k_w - 1u)];
            const uint32_t r1 = w1 & 0x3ffu;
            const uint32_t g1 = (w1 >> 10u) & 0x3ffu;
            const uint32_t b1 = (w1 >> 20u) & 0x3ffu;
            const uint32_t a1 = (w1 >> 30u) & 0x3u;
            printf("7e3 (15,7): word=0x%08x -> (r=%u, g=%u, b=%u, a=%u)\n", w1, r1, g1, b1, a1);
            CHECK(r1 == 0u && g1 == 640u && b1 == 1023u && a1 == 3u, "7e3 (15,7) encoded accurately");

            gpu_buffer_destroy(gpu, rb);
            gpu_image_destroy(gpu, img_dst);
            gpu_image_destroy(gpu, img_src);
        }

        // ---- 3. op_cmd_apply_display_gamma (with non-zero ramp_offset & odd width) ----
        {
            const uint32_t k_w = 65u;
            const uint32_t k_h = 5u;
            const uint32_t k_bytes = k_w * k_h * 4u;
            const uint32_t k_ramp_offset = caps->uniform_offset_alignment > 0u ? caps->uniform_offset_alignment : 256u;

            s_gpu_image_desc src_desc = {};
            src_desc.view_type = k_gpu_view_2d;
            src_desc.format = k_gpu_format_r8g8b8a8_unorm;
            src_desc.width = k_w;
            src_desc.height = k_h;
            src_desc.usage = k_gpu_image_sampled | k_gpu_image_transfer_dst;

            s_gpu_image_desc dst_desc = {};
            dst_desc.view_type = k_gpu_view_2d;
            dst_desc.format = k_gpu_format_r8g8b8a8_unorm;
            dst_desc.width = k_w;
            dst_desc.height = k_h;
            dst_desc.usage = k_gpu_image_sampled | k_gpu_image_storage | k_gpu_image_transfer_src;

            s_gpu_image *img_src = gpu_image_create(gpu, &src_desc);
            s_gpu_image *img_dst = gpu_image_create(gpu, &dst_desc);
            CHECK(img_src != 0 && img_dst != 0, "display_gamma images created");

            std::vector<uint8_t> pixels(k_bytes, 0u);
            // (0, 0): (40, 100, 20, 123)
            pixels[0] = 40u;
            pixels[1] = 100u;
            pixels[2] = 20u;
            pixels[3] = 123u;
            // (64, 4): (200, 50, 10, 0) - tests odd rightmost pixel (2*32 + 0)
            const size_t last = ((size_t)(k_h - 1u) * k_w + (k_w - 1u)) * 4u;
            pixels[last + 0u] = 200u;
            pixels[last + 1u] = 50u;
            pixels[last + 2u] = 10u;
            pixels[last + 3u] = 0u;

            s_gpu_image_region reg = {};
            reg.width = k_w;
            reg.height = k_h;
            reg.depth = 1u;
            reg.layer_count = 1u;
            CHECK(gpu_image_upload(gpu, img_src, &reg, 1u, pixels.data(), k_bytes) == k_gpu_ok,
                  "display_gamma source uploaded");

            // mode=1 (256-entry 10-bit LUT, bits 6..15), normal [0,1] input (header.y = 0)
            std::vector<uint32_t> ramp_data(GPU_DISPLAY_GAMMA_RAMP_SIZE / 4u, 0u);
            ramp_data[0] = 1u; // mode = 1
            ramp_data[1] = 0u; // non-7e3
            for (uint32_t i = 0u; i < 256u; i++) {
                const uint32_t idx = 4u + i * 4u;
                ramp_data[idx + 0u] = ((255u - i) * 4u) << 6u; // invert R
                ramp_data[idx + 1u] = (i * 4u) << 6u;          // pass G
                ramp_data[idx + 2u] = 1023u << 6u;             // saturate B
                ramp_data[idx + 3u] = 0u;
            }

            s_gpu_buffer *ramp_buf = gpu_buffer_create(
                gpu, k_ramp_offset + GPU_DISPLAY_GAMMA_RAMP_SIZE,
                k_gpu_buffer_uniform | k_gpu_buffer_transfer_dst, k_gpu_memory_gpu);
            CHECK(ramp_buf != 0, "display_gamma ramp buffer created");
            CHECK(gpu_buffer_upload(gpu, ramp_buf, k_ramp_offset, ramp_data.data(), GPU_DISPLAY_GAMMA_RAMP_SIZE) ==
                      k_gpu_ok,
                  "display_gamma ramp uploaded");

            s_gpu_buffer *rb = gpu_buffer_create(gpu, k_bytes, k_gpu_buffer_transfer_dst, k_gpu_memory_readback);
            CHECK(rb != 0, "display_gamma readback buffer created");

            CHECK(gpu_frame_begin(gpu) == k_gpu_ok, "display_gamma frame begin");
            gpu_cmd_apply_display_gamma(gpu, img_src, img_dst, ramp_buf, k_ramp_offset);
            gpu_cmd_copy_image_to_buffer(gpu, img_dst, 0u, 0u, 0, 0, k_w, k_h, rb, 0u);
            CHECK(gpu_frame_end(gpu, 1u) == k_gpu_ok, "display_gamma frame end");

            const uint8_t *out = (const uint8_t *)gpu_buffer_mapped(gpu, rb);
            CHECK(out != 0, "display_gamma readback mapped");

            printf("Display gamma (0,0): (%u,%u,%u,%u) (expected ~214,100,255,255)\n",
                   out[0], out[1], out[2], out[3]);
            CHECK(u8_abs_diff(out[0], 214u) <= 1u && u8_abs_diff(out[1], 100u) <= 1u &&
                  out[2] == 255u && out[3] == 255u,
                  "display_gamma (0,0) LUT applied");

            printf("Display gamma (64,4): (%u,%u,%u,%u) (expected ~55,50,255,255)\n",
                   out[last + 0u], out[last + 1u], out[last + 2u], out[last + 3u]);
            CHECK(u8_abs_diff(out[last + 0u], 55u) <= 1u && u8_abs_diff(out[last + 1u], 50u) <= 1u &&
                  out[last + 2u] == 255u && out[last + 3u] == 255u,
                  "display_gamma (64,4) odd-width tail pixel LUT applied");

            gpu_buffer_destroy(gpu, rb);
            gpu_buffer_destroy(gpu, ramp_buf);
            gpu_image_destroy(gpu, img_dst);
            gpu_image_destroy(gpu, img_src);
        }

        // ---- 4. op_cmd_downscale_image ----
        {
            const uint32_t k_sw = 8u, k_sh = 8u;
            const uint32_t k_dw = 4u, k_dh = 4u;

            s_gpu_image_desc src_desc = {};
            src_desc.view_type = k_gpu_view_2d;
            src_desc.format = k_gpu_format_r8g8b8a8_unorm;
            src_desc.width = k_sw;
            src_desc.height = k_sh;
            src_desc.usage = k_gpu_image_sampled | k_gpu_image_transfer_dst;

            s_gpu_image_desc dst_desc = {};
            dst_desc.view_type = k_gpu_view_2d;
            dst_desc.format = k_gpu_format_r8g8b8a8_unorm;
            dst_desc.width = k_dw;
            dst_desc.height = k_dh;
            dst_desc.usage = k_gpu_image_sampled | k_gpu_image_storage | k_gpu_image_transfer_src;

            s_gpu_image *img_src = gpu_image_create(gpu, &src_desc);
            s_gpu_image *img_dst = gpu_image_create(gpu, &dst_desc);
            CHECK(img_src != 0 && img_dst != 0, "downscale images created");

            std::vector<uint8_t> src_px(k_sw * k_sh * 4u, 0u);
            auto set_src = [&](uint32_t x, uint32_t y, uint8_t r, uint8_t g, uint8_t b, uint8_t a) {
                const size_t idx = ((size_t)y * k_sw + x) * 4u;
                src_px[idx + 0u] = r;
                src_px[idx + 1u] = g;
                src_px[idx + 2u] = b;
                src_px[idx + 3u] = a;
            };
            // Top-left 2x2 block -> average (100, 100, 0, 255)
            set_src(0u, 0u, 0u, 0u, 0u, 255u);
            set_src(1u, 0u, 100u, 0u, 0u, 255u);
            set_src(0u, 1u, 100u, 200u, 0u, 255u);
            set_src(1u, 1u, 200u, 200u, 0u, 255u);
            // Bottom-right 2x2 block -> average (20, 40, 60, 255)
            set_src(6u, 6u, 20u, 40u, 60u, 255u);
            set_src(7u, 6u, 20u, 40u, 60u, 255u);
            set_src(6u, 7u, 20u, 40u, 60u, 255u);
            set_src(7u, 7u, 20u, 40u, 60u, 255u);

            s_gpu_image_region reg = {};
            reg.width = k_sw;
            reg.height = k_sh;
            reg.depth = 1u;
            reg.layer_count = 1u;
            CHECK(gpu_image_upload(gpu, img_src, &reg, 1u, src_px.data(), (uint32_t)src_px.size()) == k_gpu_ok,
                  "downscale source uploaded");

            s_gpu_buffer *rb = gpu_buffer_create(gpu, k_dw * k_dh * 4u, k_gpu_buffer_transfer_dst, k_gpu_memory_readback);
            CHECK(rb != 0, "downscale readback buffer created");

            CHECK(gpu_frame_begin(gpu) == k_gpu_ok, "downscale frame begin");
            CHECK(gpu_cmd_downscale_image(gpu, img_src, img_dst) == 1u, "downscale dispatched");
            gpu_cmd_copy_image_to_buffer(gpu, img_dst, 0u, 0u, 0, 0, k_dw, k_dh, rb, 0u);
            CHECK(gpu_frame_end(gpu, 1u) == k_gpu_ok, "downscale frame end");

            const uint8_t *out = (const uint8_t *)gpu_buffer_mapped(gpu, rb);
            CHECK(out != 0, "downscale readback mapped");
            printf("Downscale (0,0): (%u,%u,%u,%u), (3,3): (%u,%u,%u,%u)\n",
                   out[0], out[1], out[2], out[3],
                   out[60], out[61], out[62], out[63]);
            CHECK(u8_abs_diff(out[0], 100u) <= 1u && u8_abs_diff(out[1], 100u) <= 1u &&
                  out[2] == 0u && out[3] == 255u,
                  "downscale (0,0) 2x2 average matched");
            CHECK(u8_abs_diff(out[60], 20u) <= 1u && u8_abs_diff(out[61], 40u) <= 1u &&
                  u8_abs_diff(out[62], 60u) <= 1u && out[63] == 255u,
                  "downscale (3,3) 2x2 average matched");

            gpu_buffer_destroy(gpu, rb);
            gpu_image_destroy(gpu, img_dst);
            gpu_image_destroy(gpu, img_src);
        }

        // ---- 5. op_cmd_scale_image_rect (resolve_scale & resolve_scale_any) ----
        {
            const uint32_t k_w = 8u, k_h = 8u;
            const uint32_t k_param_off = caps->uniform_offset_alignment > 0u ? caps->uniform_offset_alignment : 256u;

            struct s_scale_params {
                int32_t rect[4];
                float scale[4];
            } params = {
                { 2, 1, 4, 3 },
                { 4.0f, 1.0f, 0.0f, 10.0f },
            };

            s_gpu_buffer *param_buf = gpu_buffer_create(
                gpu, k_param_off + GPU_SCALE_IMAGE_PARAMETERS_SIZE,
                k_gpu_buffer_uniform | k_gpu_buffer_transfer_dst, k_gpu_memory_gpu);
            CHECK(param_buf != 0, "scale params buffer created");
            CHECK(gpu_buffer_upload(gpu, param_buf, k_param_off, &params, sizeof(params)) == k_gpu_ok,
                  "scale params uploaded");

            // 5a: r16g16b16a16_sfloat -> resolve_scale
            s_gpu_image_desc d16 = {};
            d16.view_type = k_gpu_view_2d;
            d16.format = k_gpu_format_r16g16b16a16_sfloat;
            d16.width = k_w;
            d16.height = k_h;
            d16.usage = k_gpu_image_sampled | k_gpu_image_storage | k_gpu_image_transfer_src | k_gpu_image_transfer_dst;

            s_gpu_image *s16 = gpu_image_create(gpu, &d16);
            s_gpu_image *o16 = gpu_image_create(gpu, &d16);
            CHECK(s16 != 0 && o16 != 0, "scale f16 images created");

            std::vector<uint16_t> s16_px(k_w * k_h * 4u, 0u);
            const size_t idx16 = (1u * k_w + 2u) * 4u;
            s16_px[idx16 + 0u] = float_to_f16(0.5f);
            s16_px[idx16 + 1u] = float_to_f16(1.5f);
            s16_px[idx16 + 2u] = float_to_f16(3.0f);
            s16_px[idx16 + 3u] = float_to_f16(-0.5f);

            s_gpu_image_region reg = {};
            reg.width = k_w;
            reg.height = k_h;
            reg.depth = 1u;
            reg.layer_count = 1u;
            CHECK(gpu_image_upload(gpu, s16, &reg, 1u, s16_px.data(), (uint32_t)(s16_px.size() * 2u)) == k_gpu_ok,
                  "scale f16 source uploaded");

            // 5b: r32g32b32a32_sfloat -> resolve_scale_any
            s_gpu_image_desc d32 = d16;
            d32.format = k_gpu_format_r32g32b32a32_sfloat;
            s_gpu_image *s32 = gpu_image_create(gpu, &d32);
            s_gpu_image *o32 = gpu_image_create(gpu, &d32);
            CHECK(s32 != 0 && o32 != 0, "scale f32 images created");

            std::vector<float> s32_px(k_w * k_h * 4u, 0.0f);
            s32_px[idx16 + 0u] = 0.5f;
            s32_px[idx16 + 1u] = 1.5f;
            s32_px[idx16 + 2u] = 3.0f;
            s32_px[idx16 + 3u] = -0.5f;
            CHECK(gpu_image_upload(gpu, s32, &reg, 1u, s32_px.data(), (uint32_t)(s32_px.size() * 4u)) == k_gpu_ok,
                  "scale f32 source uploaded");

            s_gpu_buffer *rb16 = gpu_buffer_create(gpu, k_w * k_h * 8u, k_gpu_buffer_transfer_dst, k_gpu_memory_readback);
            s_gpu_buffer *rb32 = gpu_buffer_create(gpu, k_w * k_h * 16u, k_gpu_buffer_transfer_dst, k_gpu_memory_readback);
            CHECK(rb16 != 0 && rb32 != 0, "scale readback buffers created");

            CHECK(gpu_frame_begin(gpu) == k_gpu_ok, "scale frame begin");
            CHECK(gpu_cmd_scale_image_rect(gpu, s16, o16, param_buf, k_param_off, 4u, 3u) == 1u,
                  "resolve_scale dispatched");
            CHECK(gpu_cmd_scale_image_rect(gpu, s32, o32, param_buf, k_param_off, 4u, 3u) == 1u,
                  "resolve_scale_any dispatched");
            gpu_cmd_copy_image_to_buffer(gpu, o16, 0u, 0u, 0, 0, k_w, k_h, rb16, 0u);
            gpu_cmd_copy_image_to_buffer(gpu, o32, 0u, 0u, 0, 0, k_w, k_h, rb32, 0u);
            CHECK(gpu_frame_end(gpu, 1u) == k_gpu_ok, "scale frame end");

            const uint16_t *out16 = (const uint16_t *)gpu_buffer_mapped(gpu, rb16);
            const float *out32 = (const float *)gpu_buffer_mapped(gpu, rb32);
            CHECK(out16 != 0 && out32 != 0, "scale readbacks mapped");

            printf("resolve_scale (2,1) f16 bits: (%04x,%04x,%04x,%04x)\n",
                   out16[idx16 + 0u], out16[idx16 + 1u], out16[idx16 + 2u], out16[idx16 + 3u]);
            CHECK(out16[idx16 + 0u] == float_to_f16(2.0f) &&
                  out16[idx16 + 1u] == float_to_f16(6.0f) &&
                  out16[idx16 + 2u] == float_to_f16(10.0f) &&
                  out16[idx16 + 3u] == float_to_f16(0.0f),
                  "resolve_scale (2,1) scaled and clamped");

            printf("resolve_scale_any (2,1) f32: (%.2f, %.2f, %.2f, %.2f)\n",
                   out32[idx16 + 0u], out32[idx16 + 1u], out32[idx16 + 2u], out32[idx16 + 3u]);
            CHECK(fabsf(out32[idx16 + 0u] - 2.0f) < 1e-4f &&
                  fabsf(out32[idx16 + 1u] - 6.0f) < 1e-4f &&
                  fabsf(out32[idx16 + 2u] - 10.0f) < 1e-4f &&
                  fabsf(out32[idx16 + 3u] - 0.0f) < 1e-4f,
                  "resolve_scale_any (2,1) scaled and clamped");

            gpu_buffer_destroy(gpu, rb32);
            gpu_buffer_destroy(gpu, rb16);
            gpu_image_destroy(gpu, o32);
            gpu_image_destroy(gpu, s32);
            gpu_image_destroy(gpu, o16);
            gpu_image_destroy(gpu, s16);
            gpu_buffer_destroy(gpu, param_buf);
        }

        // ---- 6. op_cmd_pack_depth_stencil (unorm24 + 20e4) ----
        {
            const uint32_t k_w = 8u, k_h = 8u;
            const uint32_t k_bytes = k_w * k_h * 4u;

            s_gpu_image_desc ds_desc = {};
            ds_desc.view_type = k_gpu_view_2d;
            ds_desc.format = caps->depth_stencil_format;
            ds_desc.width = k_w;
            ds_desc.height = k_h;
            ds_desc.usage = k_gpu_image_depth_stencil_attachment | k_gpu_image_sampled;

            s_gpu_image_desc dst_desc = {};
            dst_desc.view_type = k_gpu_view_2d;
            dst_desc.format = k_gpu_format_r8g8b8a8_unorm;
            dst_desc.width = k_w;
            dst_desc.height = k_h;
            dst_desc.usage = k_gpu_image_sampled | k_gpu_image_storage | k_gpu_image_transfer_src;

            s_gpu_image *ds_img = gpu_image_create(gpu, &ds_desc);
            s_gpu_image *packed_u24 = gpu_image_create(gpu, &dst_desc);
            s_gpu_image *packed_20e4 = gpu_image_create(gpu, &dst_desc);
            CHECK(ds_img != 0 && packed_u24 != 0 && packed_20e4 != 0, "depth_pack images created");

            s_gpu_buffer *rb_u24 = gpu_buffer_create(gpu, k_bytes, k_gpu_buffer_transfer_dst, k_gpu_memory_readback);
            s_gpu_buffer *rb_20e4 = gpu_buffer_create(gpu, k_bytes, k_gpu_buffer_transfer_dst, k_gpu_memory_readback);
            CHECK(rb_u24 != 0 && rb_20e4 != 0, "depth_pack readback buffers created");

            s_gpu_clear clr = {};
            clr.flags = k_gpu_clear_depth | k_gpu_clear_stencil;
            clr.depth = 0.5f;
            clr.stencil = 0xABu;

            CHECK(gpu_frame_begin(gpu) == k_gpu_ok, "depth_pack frame begin");
            gpu_cmd_begin_rendering(gpu, 0, 0u, ds_img, &clr);
            gpu_cmd_end_rendering(gpu);
            CHECK(gpu_cmd_pack_depth_stencil(gpu, ds_img, packed_u24, 0u) == 1u,
                  "depth_pack_unorm24 dispatched");
            CHECK(gpu_cmd_pack_depth_stencil(gpu, ds_img, packed_20e4, 1u) == 1u,
                  "depth_pack_20e4 dispatched");
            gpu_cmd_copy_image_to_buffer(gpu, packed_u24, 0u, 0u, 0, 0, k_w, k_h, rb_u24, 0u);
            gpu_cmd_copy_image_to_buffer(gpu, packed_20e4, 0u, 0u, 0, 0, k_w, k_h, rb_20e4, 0u);
            CHECK(gpu_frame_end(gpu, 1u) == k_gpu_ok, "depth_pack frame end");

            const uint32_t *u24_words = (const uint32_t *)gpu_buffer_mapped(gpu, rb_u24);
            const uint32_t *f20_words = (const uint32_t *)gpu_buffer_mapped(gpu, rb_20e4);
            CHECK(u24_words != 0 && f20_words != 0, "depth_pack readbacks mapped");

            printf("depth_pack_unorm24 (0,0): 0x%08x (stencil=0x%02x, depth24=0x%06x)\n",
                   u24_words[0], u24_words[0] & 0xffu, u24_words[0] >> 8u);
            CHECK((u24_words[0] & 0xffu) == 0xABu && (u24_words[0] >> 8u) == 0x800000u,
                  "depth_pack_unorm24 packed depth=0.5 and stencil=0xAB");

            printf("depth_pack_20e4    (0,0): 0x%08x (stencil=0x%02x, depth20e4=0x%06x)\n",
                   f20_words[0], f20_words[0] & 0xffu, f20_words[0] >> 8u);
            CHECK((f20_words[0] & 0xffu) == 0xABu && (f20_words[0] >> 8u) == 0xe00000u,
                  "depth_pack_20e4 packed depth=0.5 and stencil=0xAB");

            gpu_buffer_destroy(gpu, rb_20e4);
            gpu_buffer_destroy(gpu, rb_u24);
            gpu_image_destroy(gpu, packed_20e4);
            gpu_image_destroy(gpu, packed_u24);
            gpu_image_destroy(gpu, ds_img);
        }

        metal_gpu_backend_destroy(gpu);
        printf("PASS: All 6 Metal 3 EDRAM/PWL/gamma/resolve/depth compute helper ops verified on GPU\n");
        return 0;
    }
}
