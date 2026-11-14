#include "shader_pack_msl.h"

#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#define CHECK(cond, msg)                                                       \
    do {                                                                       \
        if (!(cond)) {                                                         \
            fprintf(stderr, "FAIL [%s:%d]: %s (last_err='%s')\n", __FILE__,    \
                    __LINE__, (msg), shader_pack_msl_last_error());            \
            return 1;                                                          \
        }                                                                      \
    } while (0)

static int check_binding(const s_shader_pack_msl_binding *bindings, uint32_t count,
                         uint16_t set, uint16_t binding, uint8_t metal_index, uint8_t kind)
{
    for (uint32_t i = 0; i < count; ++i) {
        if (bindings[i].set == set && bindings[i].binding == binding &&
            bindings[i].metal_index == metal_index && bindings[i].kind == kind) {
            return 1;
        }
    }
    return 0;
}

int main(int argc, char **argv)
{
    const char *pack_path = (argc > 1 && argv[1] && argv[1][0] != '\0')
                                ? argv[1]
                                : "/Users/ibm/projects/halo3/halo-3-macos/build/shader-sweep/mainmenu.h3msl";

    s_shader_pack_msl *pack = nullptr;
    CHECK(shader_pack_msl_load(pack_path, &pack) == 0, "shader_pack_msl_load succeeded");
    CHECK(pack != nullptr, "pack handle is non-null");

    const uint32_t mod_count = shader_pack_msl_module_count(pack);
    const uint32_t hdr_translated = shader_pack_msl_translated_count(pack);
    const uint32_t hdr_skipped = shader_pack_msl_skipped_count(pack);
    const uint32_t abi_ver = shader_pack_msl_abi_version(pack);

    printf("Loaded %s: modules=%u translated=%u skipped=%u abi=v%u table_crc32=0x%08x\n",
           pack_path, mod_count, hdr_translated, hdr_skipped, abi_ver,
           shader_pack_msl_table_crc32(pack));

    CHECK(mod_count == 602u, "module_count == 602");
    CHECK(hdr_translated == 583u, "translated_count == 583");
    CHECK(hdr_skipped == 19u, "skipped_count == 19");
    CHECK(abi_ver == 5u, "source_abi_version == 5");

    uint32_t obs_translated = 0;
    uint32_t obs_skipped = 0;
    uint32_t stage_counts[256] = {};

    for (uint32_t i = 0; i < mod_count; ++i) {
        s_shader_pack_msl_module_info info = {};
        CHECK(shader_pack_msl_module_info(pack, i, &info) == 0, "shader_pack_msl_module_info");
        CHECK(info.module_index == i, "module_index matches");
        stage_counts[info.stage]++;
        if (info.translated) {
            ++obs_translated;
            CHECK(info.msl_size > 0u && info.compressed_size > 0u, "translated module has non-zero sizes");
        } else {
            ++obs_skipped;
            CHECK(info.stage == H3MSL_STAGE_GEOMETRY, "skipped module is geometry stage");
            CHECK(info.msl_size == 0u && info.compressed_size == 0u && info.binding_count == 0u,
                  "skipped module has zero payload");
        }
    }

    CHECK(obs_translated == 583u, "observed translated == 583");
    CHECK(obs_skipped == 19u, "observed skipped == 19");
    CHECK(stage_counts[H3MSL_STAGE_VERTEX] == 81u, "vertex stage == 81");
    CHECK(stage_counts[H3MSL_STAGE_FRAGMENT] == 493u, "fragment stage == 493");
    CHECK(stage_counts[H3MSL_STAGE_COMPUTE] == 8u, "compute stage == 8");
    CHECK(stage_counts[H3MSL_STAGE_TESS_CONTROL] == 1u, "tess_control stage == 1");
    CHECK(stage_counts[H3MSL_STAGE_GEOMETRY] == 19u, "geometry stage == 19");

    printf("Stage breakdown: vertex=%u fragment=%u compute=%u tess_control=%u geometry=%u\n",
           stage_counts[H3MSL_STAGE_VERTEX], stage_counts[H3MSL_STAGE_FRAGMENT],
           stage_counts[H3MSL_STAGE_COMPUTE], stage_counts[H3MSL_STAGE_TESS_CONTROL],
           stage_counts[H3MSL_STAGE_GEOMETRY]);

    /* Inflate 20 translated modules (first 18 translated + sample VS 502 + sample PS 237). */
    uint32_t sample_ids[20] = {};
    uint32_t sample_count = 0;
    for (uint32_t i = 0; i < mod_count && sample_count < 18u; ++i) {
        if (i == 502u || i == 237u)
            continue;
        s_shader_pack_msl_module_info info = {};
        CHECK(shader_pack_msl_module_info(pack, i, &info) == 0, "module_info for sample");
        if (info.translated)
            sample_ids[sample_count++] = i;
    }
    sample_ids[sample_count++] = 502u;
    sample_ids[sample_count++] = 237u;
    CHECK(sample_count == 20u, "collected 20 translated sample modules");

    for (uint32_t s = 0; s < sample_count; ++s) {
        const uint32_t mid = sample_ids[s];
        char *msl_src = nullptr;
        size_t msl_len = 0;
        CHECK(shader_pack_msl_inflate(pack, mid, &msl_src, &msl_len) == 0, "shader_pack_msl_inflate");
        CHECK(msl_src != nullptr && msl_len > 0u, "inflated buffer non-empty");
        CHECK(msl_src[msl_len] == '\0', "inflated buffer is NUL-terminated");
        CHECK(strstr(msl_src, "#include <metal_stdlib>") != nullptr,
              "inflated MSL contains #include <metal_stdlib>");
        CHECK(strstr(msl_src, "main0") != nullptr, "inflated MSL contains main0");
        shader_pack_msl_free(msl_src);
    }
    printf("Inflated and verified 20 translated modules (#include <metal_stdlib> present)\n");

    /* Check sample VS 502 (all 5 set-0 UBOs + vertex texture fetch tf20). */
    {
        s_shader_pack_msl_module_info info = {};
        CHECK(shader_pack_msl_module_info(pack, 502u, &info) == 0, "module_info(502)");
        CHECK(info.stage == H3MSL_STAGE_VERTEX, "VS 502 stage == vertex");
        CHECK(info.translated == 1u, "VS 502 translated");
        CHECK(info.uses_bda == 1u, "VS 502 uses_bda");
        CHECK(info.has_alpha_test == 0u, "VS 502 has_alpha_test == 0");
        CHECK(info.binding_count == 7u, "VS 502 binding_count == 7");

        uint32_t bcount = 0;
        const s_shader_pack_msl_binding *b = shader_pack_msl_bindings(pack, 502u, &bcount);
        CHECK(b != nullptr && bcount == 7u, "shader_pack_msl_bindings(502) returned 7 entries");
        CHECK(check_binding(b, bcount, 0u, 1u, 0u, H3MSL_BIND_KIND_BUFFER), "VS 502 XeFloatVS -> buffer(0)");
        CHECK(check_binding(b, bcount, 0u, 3u, 1u, H3MSL_BIND_KIND_BUFFER), "VS 502 XeBoolLoop -> buffer(1)");
        CHECK(check_binding(b, bcount, 0u, 4u, 2u, H3MSL_BIND_KIND_BUFFER), "VS 502 XeFetch -> buffer(2)");
        CHECK(check_binding(b, bcount, 0u, 0u, 3u, H3MSL_BIND_KIND_BUFFER), "VS 502 XeSystem -> buffer(3)");
        CHECK(check_binding(b, bcount, 0u, 5u, 4u, H3MSL_BIND_KIND_BUFFER), "VS 502 XeVertexFetch -> buffer(4)");
        CHECK(check_binding(b, bcount, 1u, 20u, 0u, H3MSL_BIND_KIND_TEXTURE), "VS 502 tf20_2d -> texture(0)");
        CHECK(check_binding(b, bcount, 1u, 244u, 0u, H3MSL_BIND_KIND_SAMPLER), "VS 502 tf20_sampler3 -> sampler(0)");
        printf("Verified VS 502 bindings: %u entries (5 buffers, 1 texture, 1 sampler)\n", bcount);
    }

    /* Check sample PS 237 (4 set-0 UBOs, 17 textures, 15 samplers, alpha_test_fc0). */
    {
        s_shader_pack_msl_module_info info = {};
        CHECK(shader_pack_msl_module_info(pack, 237u, &info) == 0, "module_info(237)");
        CHECK(info.stage == H3MSL_STAGE_FRAGMENT, "PS 237 stage == fragment");
        CHECK(info.translated == 1u, "PS 237 translated");
        CHECK(info.has_alpha_test == 1u, "PS 237 has_alpha_test == 1");
        CHECK(info.binding_count == 36u, "PS 237 binding_count == 36");

        uint32_t bcount = 0;
        const s_shader_pack_msl_binding *b = shader_pack_msl_bindings(pack, 237u, &bcount);
        CHECK(b != nullptr && bcount == 36u, "shader_pack_msl_bindings(237) returned 36 entries");
        CHECK(check_binding(b, bcount, 0u, 2u, 0u, H3MSL_BIND_KIND_BUFFER), "PS 237 XeFloatPS -> buffer(0)");
        CHECK(check_binding(b, bcount, 0u, 3u, 1u, H3MSL_BIND_KIND_BUFFER), "PS 237 XeBoolLoop -> buffer(1)");
        CHECK(check_binding(b, bcount, 0u, 4u, 2u, H3MSL_BIND_KIND_BUFFER), "PS 237 XeFetch -> buffer(2)");
        CHECK(check_binding(b, bcount, 0u, 0u, 3u, H3MSL_BIND_KIND_BUFFER), "PS 237 XeSystem -> buffer(3)");
        CHECK(check_binding(b, bcount, 1u, 45u, 0u, H3MSL_BIND_KIND_TEXTURE), "PS 237 tf13_3d -> texture(0)");
        CHECK(check_binding(b, bcount, 1u, 66u, 16u, H3MSL_BIND_KIND_TEXTURE), "PS 237 tf2_cube -> texture(16)");
        CHECK(check_binding(b, bcount, 1u, 141u, 0u, H3MSL_BIND_KIND_SAMPLER), "PS 237 tf13_sampler0 -> sampler(0)");
        CHECK(check_binding(b, bcount, 1u, 290u, 14u, H3MSL_BIND_KIND_SAMPLER), "PS 237 tf2_sampler5 -> sampler(14)");
        printf("Verified PS 237 bindings: %u entries (4 buffers, 17 textures, 15 samplers, has_alpha_test=1)\n",
               bcount);
    }

    /* Negative validation checks: skipped inflate, out-of-range index, corrupt magic/CRC. */
    {
        char *tmp_buf = nullptr;
        size_t tmp_sz = 0;
        CHECK(shader_pack_msl_inflate(pack, 583u, &tmp_buf, &tmp_sz) < 0,
              "inflate fails cleanly on skipped geometry module 583");
        CHECK(tmp_buf == nullptr && tmp_sz == 0u, "failed inflate resets outputs");

        s_shader_pack_msl_module_info bad_info = {};
        CHECK(shader_pack_msl_module_info(pack, 602u, &bad_info) < 0,
              "module_info rejects out-of-range index");
        uint32_t bad_bcount = 999u;
        CHECK(shader_pack_msl_bindings(pack, 583u, &bad_bcount) == nullptr && bad_bcount == 0u,
              "bindings on skipped module returns NULL with count 0");

        uint8_t bogus[H3MSL_HEADER_SIZE] = {};
        s_shader_pack_msl *bad_pack = nullptr;
        CHECK(shader_pack_msl_load_memory(bogus, sizeof(bogus), &bad_pack) < 0 && bad_pack == nullptr,
              "load_memory rejects bad magic");
    }

    shader_pack_msl_destroy(pack);
    printf("PASS: test_shader_pack_msl\n");
    return 0;
}
