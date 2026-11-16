#include "shader_pack_msl_bridge.h"

#include "metal_backend.h"
#include "shader_pack_msl.h"

#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#define CHECK(cond, msg)                                                       \
    do {                                                                       \
        if (!(cond)) {                                                         \
            fprintf(stderr, "FAIL [%s:%d]: %s\n", __FILE__, __LINE__, (msg));  \
            return 1;                                                          \
        }                                                                      \
    } while (0)

static int has_metal_binding(const s_metal_binding_entry *entries, uint32_t count,
                             uint8_t set, uint16_t binding, uint8_t kind, uint16_t metal_index)
{
    for (uint32_t i = 0; i < count; ++i) {
        if (entries[i].set == set && entries[i].binding == binding &&
            entries[i].kind == kind && entries[i].metal_index == metal_index) {
            return 1;
        }
    }
    return 0;
}

int main(int argc, char **argv)
{
    const char *mainmenu_path =
        (argc > 1 && argv[1] && argv[1][0] != '\0')
            ? argv[1]
            : "/Users/ibm/projects/halo3/halo-3-macos/build/shader-sweep/mainmenu.h3msl";
    const char *jungle_path =
        (argc > 2 && argv[2] && argv[2][0] != '\0')
            ? argv[2]
            : "/Users/ibm/projects/halo3/halo-3-macos/build/shader-sweep-010_jungle/010_jungle.h3msl";

    CHECK(shader_pack_msl_bridge_is_open() == 0, "bridge initially closed");

    /* 1. Open mainmenu.h3msl */
    CHECK(shader_pack_msl_bridge_open(mainmenu_path) == 0, "bridge open mainmenu.h3msl");
    CHECK(shader_pack_msl_bridge_is_open() == 1, "bridge is_open == 1");

    /* 2. Check VS 502 + cached pointer stability */
    {
        const char *msl1 = nullptr;
        size_t sz1 = 0;
        uint32_t stage1 = 0xFFu;
        uint32_t alpha1 = 0xFFu;
        const s_metal_binding_entry *b1 = nullptr;
        uint32_t bcnt1 = 0;

        CHECK(shader_pack_msl_bridge_get_module(502u, &msl1, &sz1, &stage1, &alpha1, &b1, &bcnt1) == 0,
              "get_module(502) first lookup");
        CHECK(msl1 != nullptr && sz1 > 0u && msl1[sz1] == '\0', "VS 502 MSL valid and NUL-terminated");
        CHECK(strstr(msl1, "#include <metal_stdlib>") != nullptr, "VS 502 contains metal_stdlib");
        CHECK(stage1 == H3MSL_STAGE_VERTEX, "VS 502 stage == vertex");
        CHECK(alpha1 == 0u, "VS 502 has_alpha_test == 0");
        CHECK(b1 != nullptr && bcnt1 == 7u, "VS 502 binding_count == 7");
        CHECK(has_metal_binding(b1, bcnt1, 0u, 1u, k_metal_binding_buffer, 0u), "VS 502 XeFloatVS -> buffer(0)");
        CHECK(has_metal_binding(b1, bcnt1, 1u, 20u, k_metal_binding_texture, 0u), "VS 502 tf20_2d -> texture(0)");
        CHECK(has_metal_binding(b1, bcnt1, 1u, 244u, k_metal_binding_sampler, 0u), "VS 502 tf20_sampler3 -> sampler(0)");

        const char *msl2 = nullptr;
        size_t sz2 = 0;
        uint32_t stage2 = 0xFFu;
        uint32_t alpha2 = 0xFFu;
        const s_metal_binding_entry *b2 = nullptr;
        uint32_t bcnt2 = 0;

        CHECK(shader_pack_msl_bridge_get_module(502u, &msl2, &sz2, &stage2, &alpha2, &b2, &bcnt2) == 0,
              "get_module(502) second lookup");
        CHECK(msl2 == msl1, "VS 502 cached MSL pointer stable");
        CHECK(sz2 == sz1, "VS 502 cached size matches");
        CHECK(b2 == b1, "VS 502 cached bindings pointer stable");
        CHECK(bcnt2 == bcnt1, "VS 502 cached binding_count matches");
        CHECK(stage2 == stage1 && alpha2 == alpha1, "VS 502 cached metadata matches");
        printf("Verified mainmenu VS 502: msl_size=%zu bindings=%u has_alpha_test=%u (cache stable)\n",
               sz1, bcnt1, alpha1);
    }

    /* 3. Check PS 237 + cached pointer stability + has_alpha_test */
    {
        const char *msl1 = nullptr;
        size_t sz1 = 0;
        uint32_t stage1 = 0xFFu;
        uint32_t alpha1 = 0u;
        const s_metal_binding_entry *b1 = nullptr;
        uint32_t bcnt1 = 0;

        CHECK(shader_pack_msl_bridge_get_module(237u, &msl1, &sz1, &stage1, &alpha1, &b1, &bcnt1) == 0,
              "get_module(237) first lookup");
        CHECK(msl1 != nullptr && sz1 > 0u && msl1[sz1] == '\0', "PS 237 MSL valid");
        CHECK(stage1 == H3MSL_STAGE_FRAGMENT, "PS 237 stage == fragment");
        CHECK(alpha1 == 1u, "PS 237 has_alpha_test == 1");
        CHECK(b1 != nullptr && bcnt1 == 36u, "PS 237 binding_count == 36");
        CHECK(has_metal_binding(b1, bcnt1, 0u, 2u, k_metal_binding_buffer, 0u), "PS 237 XeFloatPS -> buffer(0)");
        CHECK(has_metal_binding(b1, bcnt1, 1u, 66u, k_metal_binding_texture, 16u), "PS 237 tf2_cube -> texture(16)");
        CHECK(has_metal_binding(b1, bcnt1, 1u, 290u, k_metal_binding_sampler, 14u), "PS 237 tf2_sampler5 -> sampler(14)");

        const char *msl2 = nullptr;
        size_t sz2 = 0;
        uint32_t stage2 = 0xFFu;
        uint32_t alpha2 = 0u;
        const s_metal_binding_entry *b2 = nullptr;
        uint32_t bcnt2 = 0;

        CHECK(shader_pack_msl_bridge_get_module(237u, &msl2, &sz2, &stage2, &alpha2, &b2, &bcnt2) == 0,
              "get_module(237) second lookup");
        CHECK(msl2 == msl1, "PS 237 cached MSL pointer stable");
        CHECK(sz2 == sz1, "PS 237 cached size matches");
        CHECK(b2 == b1, "PS 237 cached bindings pointer stable");
        CHECK(bcnt2 == bcnt1, "PS 237 cached binding_count matches");
        CHECK(stage2 == stage1 && alpha2 == alpha1, "PS 237 cached metadata matches");
        printf("Verified mainmenu PS 237: msl_size=%zu bindings=%u has_alpha_test=%u (cache stable)\n",
               sz1, bcnt1, alpha1);
    }

    /* Negative checks on skipped / out-of-bounds modules */
    {
        const char *bad_msl = reinterpret_cast<const char *>(0x1);
        uint32_t bad_cnt = 99u;
        CHECK(shader_pack_msl_bridge_get_module(583u, &bad_msl, nullptr, nullptr, nullptr, nullptr, &bad_cnt) < 0,
              "skipped geometry module 583 returns error");
        CHECK(bad_msl == nullptr && bad_cnt == 0u, "failed get_module resets outputs");
        CHECK(shader_pack_msl_bridge_get_module(602u, nullptr, nullptr, nullptr, nullptr, nullptr, nullptr) < 0,
              "out-of-range module index returns error");
    }

    /* 4. Close and verify closed state */
    shader_pack_msl_bridge_close();
    CHECK(shader_pack_msl_bridge_is_open() == 0, "bridge closed after close()");
    CHECK(shader_pack_msl_bridge_get_module(502u, nullptr, nullptr, nullptr, nullptr, nullptr, nullptr) < 0,
          "get_module fails when closed");

    /* 5. Load 010_jungle.h3msl via HALO3_SHADER_PACK_MSL + try_env */
    CHECK(setenv("HALO3_SHADER_PACK_MSL", jungle_path, 1) == 0, "setenv HALO3_SHADER_PACK_MSL");
    CHECK(shader_pack_msl_bridge_try_env() == 0, "bridge try_env loaded 010_jungle.h3msl");
    CHECK(shader_pack_msl_bridge_is_open() == 1, "bridge is_open == 1 after try_env");

    /* 6. Verify tessellation module 1036 has bindings > 0 */
    {
        const char *msl1 = nullptr;
        size_t sz1 = 0;
        uint32_t stage1 = 0xFFu;
        uint32_t alpha1 = 0xFFu;
        const s_metal_binding_entry *b1 = nullptr;
        uint32_t bcnt1 = 0;

        CHECK(shader_pack_msl_bridge_get_module(1036u, &msl1, &sz1, &stage1, &alpha1, &b1, &bcnt1) == 0,
              "get_module(1036) in 010_jungle");
        CHECK(msl1 != nullptr && sz1 > 0u && msl1[sz1] == '\0', "module 1036 MSL valid");
        CHECK(stage1 == H3MSL_STAGE_TESS_EVAL, "module 1036 stage == tess_eval");
        CHECK(b1 != nullptr && bcnt1 > 0u, "module 1036 binding_count > 0");
        CHECK(strstr(msl1, "[[ patch(") != nullptr, "module 1036 contains [[ patch(...) ]]");
        CHECK(has_metal_binding(b1, bcnt1, 0u, 1u, k_metal_binding_buffer, 0u), "1036 XeFloatVS -> buffer(0)");
        CHECK(has_metal_binding(b1, bcnt1, 1u, 23u, k_metal_binding_texture, 0u), "1036 tf23_2d -> texture(0)");
        CHECK(has_metal_binding(b1, bcnt1, 1u, 311u, k_metal_binding_sampler, 0u), "1036 tf23_sampler5 -> sampler(0)");

        const char *msl2 = nullptr;
        const s_metal_binding_entry *b2 = nullptr;
        uint32_t bcnt2 = 0;
        CHECK(shader_pack_msl_bridge_get_module(1036u, &msl2, nullptr, nullptr, nullptr, &b2, &bcnt2) == 0,
              "get_module(1036) second lookup");
        CHECK(msl2 == msl1 && b2 == b1 && bcnt2 == bcnt1, "module 1036 cached pointers stable");
        printf("Verified 010_jungle tessellation module 1036: msl_size=%zu bindings=%u stage=%u\n",
               sz1, bcnt1, stage1);
    }

    shader_pack_msl_bridge_close();
    CHECK(shader_pack_msl_bridge_is_open() == 0, "bridge closed cleanly at exit");
    printf("PASS: test_msl_bridge\n");
    return 0;
}
