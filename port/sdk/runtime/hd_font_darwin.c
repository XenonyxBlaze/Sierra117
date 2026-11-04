#include "hd_font.h"

#ifndef _WIN32
#include "port_config.h"
#include <dlfcn.h>
#include <stddef.h>
#include <stdlib.h>
#include <string.h>
#include <ft2build.h>
#include FT_FREETYPE_H

static struct {
    FT_Error (*init)(FT_Library *);
    FT_Error (*new_memory_face)(FT_Library, const FT_Byte *, FT_Long, FT_Long, FT_Face *);
    FT_Error (*new_face)(FT_Library, const char *, FT_Long, FT_Face *);
    FT_Error (*set_pixel_sizes)(FT_Face, FT_UInt, FT_UInt);
    FT_Error (*load_char)(FT_Face, FT_ULong, FT_Int32);
    FT_UInt (*get_char_index)(FT_Face, FT_ULong);
    FT_Face faces[PORT_HD_FONT_FAMILY_COUNT];
    float scale_x;
    float digit_scale_x;
    float scale_y;
    float tracking;
    int is_ddin;
    int initialized;
} font;

static float parse_env_float(const char *name, float fallback)
{
    const char *v = getenv(name);
    if (!v || !v[0])
        return fallback;
    char *end = NULL;
    float parsed = strtof(v, &end);
    return (end != v && parsed > 0.0f) ? parsed : fallback;
}

static FT_Face open_face(FT_Library library, const char *path)
{
    FT_Face face;
    return path && *path && !font.new_face(library, path, 0, &face) ? face : NULL;
}

PORT_MS_ABI int port_hd_font_available(void)
{
    const char *guide_enabled = getenv("HALO3_GUIDE_HD_TEXT");
    if (!port_config_hd_text() && (!guide_enabled || strcmp(guide_enabled, "1") != 0))
        return 0;
    if (font.initialized)
        return font.faces[0] || font.faces[1];
    font.initialized = 1;

    void *module = dlopen("/opt/local/lib/libfreetype.6.dylib", RTLD_LAZY | RTLD_LOCAL);
    if (!module)
        module = dlopen("libfreetype.6.dylib", RTLD_LAZY | RTLD_LOCAL);
    if (!module)
        return 0;
    font.init = dlsym(module, "FT_Init_FreeType");
    font.new_memory_face = dlsym(module, "FT_New_Memory_Face");
    font.new_face = dlsym(module, "FT_New_Face");
    font.set_pixel_sizes = dlsym(module, "FT_Set_Pixel_Sizes");
    font.load_char = dlsym(module, "FT_Load_Char");
    font.get_char_index = dlsym(module, "FT_Get_Char_Index");
    FT_Library library;
    if (font.init && font.new_memory_face && font.new_face && font.set_pixel_sizes && font.load_char &&
        font.get_char_index && !font.init(&library)) {
        for (int i = 0; i < PORT_HD_FONT_FAMILY_COUNT; ++i) {
            FT_Face face = NULL;
            if (i == PORT_HD_FONT_CONDUIT) {
                face = open_face(library, getenv("HALO3_HD_FONT"));
                if (!face)
                    face = open_face(library, getenv("HALO3_GUIDE_FONT"));
            }
            if (!face) {
                uint32_t length;
                const uint8_t *data = port_hd_font_data(i, &length);
                if (font.new_memory_face(library, data, length, 0, &face))
                    continue;
            }
            font.faces[i] = face;
        }
        FT_Face conduit = font.faces[PORT_HD_FONT_CONDUIT];
        if (conduit) {
            const char *family = conduit->family_name;
            font.is_ddin = family && strncmp(family, "D-DIN", 5) == 0;
            const int condensed = font.is_ddin && (strstr(family, "Condensed") ||
                (conduit->style_name && strstr(conduit->style_name, "Condensed")));
            font.scale_x = parse_env_float("HALO3_GUIDE_FONT_SCALE_X",
                condensed ? 1.32f : (font.is_ddin ? 1.05f : 1.0f));
            font.digit_scale_x = parse_env_float("HALO3_GUIDE_FONT_DIGIT_SCALE_X", font.scale_x);
            font.scale_y = parse_env_float("HALO3_GUIDE_FONT_SCALE_Y", font.is_ddin ? 1.12f : 1.0f);
            const char *trk = getenv("HALO3_GUIDE_FONT_TRACKING");
            font.tracking = (trk && trk[0]) ? strtof(trk, NULL) : 0.0f;
        }
        return font.faces[0] || font.faces[1];
    }
    dlclose(module);
    return 0;
}

static FT_Face set_size(e_port_hd_font_family family, uint32_t pixel_height, int is_digit)
{
    if ((unsigned)family >= PORT_HD_FONT_FAMILY_COUNT || !pixel_height || !port_hd_font_available())
        return NULL;
    FT_Face face = font.faces[family];
    if (!face)
        return NULL;
    float width = pixel_height, height = pixel_height;
    if (family == PORT_HD_FONT_CONDUIT) {
        width *= is_digit ? font.digit_scale_x : font.scale_x;
        height *= font.scale_y;
    }
    if (!(width < 65535.5f && height < 65535.5f))
        return NULL;
    FT_UInt w = (FT_UInt)(width + 0.5f), h = (FT_UInt)(height + 0.5f);
    if (!w) w = 1;
    if (!h) h = 1;
    if ((face->size->metrics.x_ppem != w || face->size->metrics.y_ppem != h) &&
        font.set_pixel_sizes(face, w, h))
        return NULL;
    return face;
}

PORT_MS_ABI int port_hd_font_metrics(e_port_hd_font_family family, uint32_t pixel_height,
                                     int32_t *out_ascender, int32_t *out_descender, int32_t *out_line_height)
{
    FT_Face face = set_size(family, pixel_height, 0);
    if (!face || !out_ascender || !out_descender || !out_line_height)
        return 0;
    const FT_Size_Metrics *metrics = &face->size->metrics;
    *out_ascender = (int32_t)(metrics->ascender / 64);
    *out_descender = (int32_t)(metrics->descender / 64);
    *out_line_height = (int32_t)((metrics->height + 32) / 64);
    return 1;
}

PORT_MS_ABI int port_hd_font_glyph(e_port_hd_font_family family, uint32_t pixel_height, uint32_t codepoint, s_port_hd_glyph *out,
                                 uint8_t *alpha_buf, uint32_t alpha_buf_size)
{
    const int is_digit = (codepoint >= '0' && codepoint <= '9');
    FT_Face face = set_size(family, pixel_height, is_digit);
    if (!face || !out || !font.get_char_index(face, codepoint) ||
        font.load_char(face, codepoint, FT_LOAD_RENDER | FT_LOAD_NO_BITMAP))
        return 0;
    const FT_GlyphSlot slot = face->glyph;
    const FT_Bitmap *bitmap = &slot->bitmap;
    if (bitmap->width && bitmap->rows) {
        if (!alpha_buf || bitmap->pixel_mode != FT_PIXEL_MODE_GRAY || bitmap->num_grays != 256 ||
            bitmap->rows > alpha_buf_size / bitmap->width)
            return 0;
        for (uint32_t y = 0; y < bitmap->rows; y++) {
            const ptrdiff_t row_index = bitmap->pitch >= 0 ? y : (ptrdiff_t)y - (bitmap->rows - 1);
            const uint8_t *row = bitmap->buffer + row_index * bitmap->pitch;
            memcpy(alpha_buf + y * bitmap->width, row, bitmap->width);
        }
    }
    const float trk = family == PORT_HD_FONT_CONDUIT ?
        font.tracking + (is_digit && font.is_ddin ? 0.03f : 0.0f) : 0.0f;
    const int32_t extra = (int32_t)(pixel_height * trk + (trk >= 0.0f ? 0.5f : -0.5f));
    int32_t adv = (int32_t)((slot->advance.x + 32) / 64) + extra;
    if (adv < 0)
        adv = 0;
    *out = (s_port_hd_glyph){ (int32_t)bitmap->width, (int32_t)bitmap->rows, slot->bitmap_left, slot->bitmap_top, adv };
    return 1;
}
#endif
