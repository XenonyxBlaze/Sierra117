// port/sdk/runtime (Darwin host): the game window (port_window.h). Headless-safe when HALO3_HEADLESS=1 or
// HALO3_WINDOW=0; otherwise delegates to sdl3_window_darwin.h (SDL3 + CAMetalLayer).
#include "port_window.h"
#include "port_config.h"
#include "port_runtime.h"
#include "sdl3_window_darwin.h"
#include "../d3d/metal_backend.h"
#include "../input/port_input.h"
#include "../xam/guide_host.h"
#include "../xam/guide_ingame.h"

#include <SDL3/SDL.h>

#include <dispatch/dispatch.h>
#include <pthread.h>
#include <signal.h>
#include <stdlib.h>
#include <string.h>

static pthread_mutex_t g_window_lock = PTHREAD_MUTEX_INITIALIZER;
static port_sdl3_window *g_win = 0;

static struct {
    int guide;
    int capture_applied;
    int text_input_active;
    int window_mode;
    unsigned long mode_revision;
    unsigned char keys_down[(SDL_SCANCODE_COUNT + 7) / 8];
    unsigned char keys_held_over[(SDL_SCANCODE_COUNT + 7) / 8];
    double motion_frac_x;
    double motion_frac_y;
    float wheel_accum;
} g_dw;

static int key_bit(const unsigned char *bits, unsigned int code)
{
    if (code >= SDL_SCANCODE_COUNT)
        return 0;
    return (bits[code >> 3] >> (code & 7u)) & 1;
}

static void key_bit_set(unsigned char *bits, unsigned int code, int on)
{
    if (code >= SDL_SCANCODE_COUNT)
        return;
    const unsigned char mask = (unsigned char)(1u << (code & 7u));
    if (on)
        bits[code >> 3] |= mask;
    else
        bits[code >> 3] &= (unsigned char)~mask;
}

static enum e_port_key key_of_sdl_scancode(SDL_Scancode sc)
{
    if (sc >= SDL_SCANCODE_A && sc <= SDL_SCANCODE_Z)
        return (enum e_port_key)(k_port_key_a + (int)(sc - SDL_SCANCODE_A));
    if (sc >= SDL_SCANCODE_1 && sc <= SDL_SCANCODE_9)
        return (enum e_port_key)(k_port_key_1 + (int)(sc - SDL_SCANCODE_1));
    if (sc >= SDL_SCANCODE_F1 && sc <= SDL_SCANCODE_F12)
        return (enum e_port_key)(k_port_key_f1 + (int)(sc - SDL_SCANCODE_F1));
    switch (sc) {
    case SDL_SCANCODE_0: return k_port_key_0;
    case SDL_SCANCODE_ESCAPE: return k_port_key_escape;
    case SDL_SCANCODE_TAB: return k_port_key_tab;
    case SDL_SCANCODE_SPACE: return k_port_key_space;
    case SDL_SCANCODE_RETURN:
    case SDL_SCANCODE_KP_ENTER: return k_port_key_return;
    case SDL_SCANCODE_BACKSPACE: return k_port_key_backspace;
    case SDL_SCANCODE_UP: return k_port_key_up;
    case SDL_SCANCODE_DOWN: return k_port_key_down;
    case SDL_SCANCODE_LEFT: return k_port_key_left;
    case SDL_SCANCODE_RIGHT: return k_port_key_right;
    case SDL_SCANCODE_LSHIFT: return k_port_key_lshift;
    case SDL_SCANCODE_RSHIFT: return k_port_key_rshift;
    case SDL_SCANCODE_LCTRL: return k_port_key_lctrl;
    case SDL_SCANCODE_RCTRL: return k_port_key_rctrl;
    case SDL_SCANCODE_LALT: return k_port_key_lalt;
    case SDL_SCANCODE_RALT: return k_port_key_ralt;
    case SDL_SCANCODE_CAPSLOCK: return k_port_key_capslock;
    case SDL_SCANCODE_HOME: return k_port_key_home;
    case SDL_SCANCODE_END: return k_port_key_end;
    case SDL_SCANCODE_INSERT: return k_port_key_insert;
    case SDL_SCANCODE_DELETE: return k_port_key_delete;
    case SDL_SCANCODE_PAGEUP: return k_port_key_pageup;
    case SDL_SCANCODE_PAGEDOWN: return k_port_key_pagedown;
    case SDL_SCANCODE_GRAVE: return k_port_key_grave;
    case SDL_SCANCODE_MINUS: return k_port_key_minus;
    case SDL_SCANCODE_EQUALS: return k_port_key_equals;
    case SDL_SCANCODE_LEFTBRACKET: return k_port_key_lbracket;
    case SDL_SCANCODE_RIGHTBRACKET: return k_port_key_rbracket;
    case SDL_SCANCODE_BACKSLASH:
    case SDL_SCANCODE_NONUSHASH: return k_port_key_backslash;
    case SDL_SCANCODE_SEMICOLON: return k_port_key_semicolon;
    case SDL_SCANCODE_APOSTROPHE: return k_port_key_apostrophe;
    case SDL_SCANCODE_COMMA: return k_port_key_comma;
    case SDL_SCANCODE_PERIOD: return k_port_key_period;
    case SDL_SCANCODE_SLASH: return k_port_key_slash;
    default: return k_port_key_none;
    }
}

static enum e_port_key key_of_win32_vk(unsigned int vk)
{
    if (vk >= 'A' && vk <= 'Z')
        return (enum e_port_key)(k_port_key_a + (int)(vk - 'A'));
    if (vk >= '0' && vk <= '9')
        return (enum e_port_key)(k_port_key_0 + (int)(vk - '0'));
    if (vk >= 0x70 && vk <= 0x7b)
        return (enum e_port_key)(k_port_key_f1 + (int)(vk - 0x70));
    switch (vk) {
    case 0x1b: return k_port_key_escape;
    case 0x09: return k_port_key_tab;
    case 0x20: return k_port_key_space;
    case 0x0d: return k_port_key_return;
    case 0x08: return k_port_key_backspace;
    case 0x26: return k_port_key_up;
    case 0x28: return k_port_key_down;
    case 0x25: return k_port_key_left;
    case 0x27: return k_port_key_right;
    case 0x10:
    case 0xa0: return k_port_key_lshift;
    case 0xa1: return k_port_key_rshift;
    case 0x11:
    case 0xa2: return k_port_key_lctrl;
    case 0xa3: return k_port_key_rctrl;
    case 0x12:
    case 0xa4: return k_port_key_lalt;
    case 0xa5: return k_port_key_ralt;
    case 0x14: return k_port_key_capslock;
    case 0x24: return k_port_key_home;
    case 0x23: return k_port_key_end;
    case 0x2d: return k_port_key_insert;
    case 0x2e: return k_port_key_delete;
    case 0x21: return k_port_key_pageup;
    case 0x22: return k_port_key_pagedown;
    case 0xc0: return k_port_key_grave;
    case 0xbd: return k_port_key_minus;
    case 0xbb: return k_port_key_equals;
    case 0xdb: return k_port_key_lbracket;
    case 0xdd: return k_port_key_rbracket;
    case 0xdc: return k_port_key_backslash;
    case 0xba: return k_port_key_semicolon;
    case 0xde: return k_port_key_apostrophe;
    case 0xbc: return k_port_key_comma;
    case 0xbe: return k_port_key_period;
    case 0xbf: return k_port_key_slash;
    default: return k_port_key_none;
    }
}

static void darwin_run_on_main_sync(void (*fn)(void *), void *ctx)
{
    if (pthread_main_np() != 0)
        fn(ctx);
    else
        dispatch_sync_f(dispatch_get_main_queue(), ctx, fn);
}

typedef struct {
    SDL_Window *sdl_win;
    int set_capture;
    int capture;
    int set_text;
    int text;
} darwin_cursor_text_ctx;

static void darwin_cursor_text_on_main(void *raw)
{
    darwin_cursor_text_ctx *ctx = (darwin_cursor_text_ctx *)raw;
    if (ctx->set_capture)
        (void)SDL_SetWindowRelativeMouseMode(ctx->sdl_win, ctx->capture != 0);
    if (ctx->set_text) {
        if (ctx->text)
            (void)SDL_StartTextInput(ctx->sdl_win);
        else
            (void)SDL_StopTextInput(ctx->sdl_win);
    }
}

static void darwin_sync_cursor_and_text(port_sdl3_window *win)
{
    if (win == 0)
        return;
    SDL_Window *sdl_win = (SDL_Window *)port_sdl3_window_sdl_handle(win);
    if (sdl_win == 0)
        return;
    darwin_cursor_text_ctx ctx;
    memset(&ctx, 0, sizeof(ctx));
    ctx.sdl_win = sdl_win;

    const int focused = port_sdl3_window_is_focused(win);
    const int want_capture = focused && !g_dw.guide && port_input_mouse_capture();
    if (want_capture != g_dw.capture_applied) {
        g_dw.capture_applied = want_capture;
        ctx.set_capture = 1;
        ctx.capture = want_capture;
    }
    const int want_text = focused && g_dw.guide;
    if (want_text != g_dw.text_input_active) {
        g_dw.text_input_active = want_text;
        ctx.set_text = 1;
        ctx.text = want_text;
    }
    if (ctx.set_capture || ctx.set_text)
        darwin_run_on_main_sync(darwin_cursor_text_on_main, &ctx);
}

typedef struct {
    SDL_Window *sdl_win;
    int mode;
} darwin_window_mode_ctx;

static void darwin_window_mode_on_main(void *raw)
{
    darwin_window_mode_ctx *ctx = (darwin_window_mode_ctx *)raw;
    SDL_Window *sdl_win = ctx->sdl_win;
    const int mode = ctx->mode;
    if (mode == PORT_WINDOW_MODE_FULLSCREEN) {
        (void)SDL_SetWindowFullscreenMode(sdl_win, 0);
        (void)SDL_SetWindowFullscreen(sdl_win, true);
    } else if (mode == PORT_WINDOW_MODE_BORDERLESS) {
        (void)SDL_SetWindowFullscreen(sdl_win, false);
        (void)SDL_SetWindowBordered(sdl_win, false);
        SDL_DisplayID display = SDL_GetDisplayForWindow(sdl_win);
        SDL_Rect bounds;
        if (display != 0 && SDL_GetDisplayUsableBounds(display, &bounds) && bounds.w > 0 && bounds.h > 0) {
            (void)SDL_SetWindowPosition(sdl_win, bounds.x, bounds.y);
            (void)SDL_SetWindowSize(sdl_win, bounds.w, bounds.h);
        }
    } else {
        (void)SDL_SetWindowFullscreen(sdl_win, false);
        (void)SDL_SetWindowBordered(sdl_win, true);
    }
}

static void darwin_window_mode_apply(port_sdl3_window *win, int mode)
{
    if (win == 0)
        return;
    SDL_Window *sdl_win = (SDL_Window *)port_sdl3_window_sdl_handle(win);
    if (sdl_win == 0)
        return;
    darwin_window_mode_ctx ctx;
    ctx.sdl_win = sdl_win;
    ctx.mode = mode;
    darwin_run_on_main_sync(darwin_window_mode_on_main, &ctx);
    g_dw.window_mode = mode;
}

static void darwin_window_mode_follow(port_sdl3_window *win)
{
    const unsigned long rev = port_config_revision();
    if (rev == g_dw.mode_revision)
        return;
    g_dw.mode_revision = rev;
    const int mode = port_config_window_mode();
    if (mode != g_dw.window_mode)
        darwin_window_mode_apply(win, mode);
}

static void darwin_guide_follow(port_sdl3_window *win)
{
    const int guide = guide_ingame_input();
    if (guide == g_dw.guide)
        return;
    g_dw.guide = guide;
    if (!guide)
        memcpy(g_dw.keys_held_over, g_dw.keys_down, sizeof(g_dw.keys_held_over));
    port_input_release_all();
    g_dw.motion_frac_x = 0.0;
    g_dw.motion_frac_y = 0.0;
    g_dw.wheel_accum = 0.0f;
    darwin_sync_cursor_and_text(win);
}

static void darwin_release_all_inputs(port_sdl3_window *win)
{
    port_input_release_all();
    memset(g_dw.keys_down, 0, sizeof(g_dw.keys_down));
    memset(g_dw.keys_held_over, 0, sizeof(g_dw.keys_held_over));
    g_dw.motion_frac_x = 0.0;
    g_dw.motion_frac_y = 0.0;
    g_dw.wheel_accum = 0.0f;
    guide_keys_released();
    darwin_sync_cursor_and_text(win);
}

static unsigned long decode_utf8_next(const char **cursor)
{
    const unsigned char *s = (const unsigned char *)(*cursor);
    if (s == 0 || s[0] == 0)
        return 0;
    unsigned long cp = 0;
    if (s[0] < 0x80u) {
        cp = s[0];
        *cursor = (const char *)(s + 1);
    } else if ((s[0] & 0xe0u) == 0xc0u && (s[1] & 0xc0u) == 0x80u) {
        cp = ((unsigned long)(s[0] & 0x1fu) << 6) | (unsigned long)(s[1] & 0x3fu);
        *cursor = (const char *)(s + 2);
    } else if ((s[0] & 0xf0u) == 0xe0u && (s[1] & 0xc0u) == 0x80u && (s[2] & 0xc0u) == 0x80u) {
        cp = ((unsigned long)(s[0] & 0x0fu) << 12) | ((unsigned long)(s[1] & 0x3fu) << 6) |
             (unsigned long)(s[2] & 0x3fu);
        *cursor = (const char *)(s + 3);
    } else if ((s[0] & 0xf8u) == 0xf0u && (s[1] & 0xc0u) == 0x80u && (s[2] & 0xc0u) == 0x80u &&
               (s[3] & 0xc0u) == 0x80u) {
        cp = ((unsigned long)(s[0] & 0x07u) << 18) | ((unsigned long)(s[1] & 0x3fu) << 12) |
             ((unsigned long)(s[2] & 0x3fu) << 6) | (unsigned long)(s[3] & 0x3fu);
        *cursor = (const char *)(s + 4);
    } else {
        cp = s[0];
        *cursor = (const char *)(s + 1);
    }
    return cp;
}

static void darwin_on_sdl_event(const void *raw_event, void *userdata)
{
    const SDL_Event *ev = (const SDL_Event *)raw_event;
    port_sdl3_window *win = (port_sdl3_window *)userdata;
    if (ev == 0 || win == 0)
        return;

    const SDL_WindowID win_id = (SDL_WindowID)port_sdl3_window_id(win);
    unsigned int lw = 0, lh = 0;
    port_sdl3_window_logical_extent(win, &lw, &lh);
    if (lw == 0 || lh == 0)
        port_sdl3_window_extent(win, &lw, &lh, 0);

    switch (ev->type) {
    case SDL_EVENT_KEY_DOWN:
    case SDL_EVENT_KEY_UP: {
        if (ev->key.windowID != 0 && ev->key.windowID != win_id)
            break;
        darwin_guide_follow(win);
        const int down = (ev->type == SDL_EVENT_KEY_DOWN);
        if (down && !ev->key.repeat) {
            extern void metal_request_screenshot(void) __attribute__((weak));
            extern void metal_request_burst_capture(unsigned int frame_count) __attribute__((weak));
            extern void metal_request_gpu_trace(void) __attribute__((weak));
            extern int metal_debug_ui_is_open(void) __attribute__((weak));
            extern void metal_debug_ui_toggle(void) __attribute__((weak));
            extern void metal_debug_ui_nav(int action) __attribute__((weak));
            if (ev->key.scancode == SDL_SCANCODE_F9 && metal_debug_ui_toggle != 0) {
                metal_debug_ui_toggle();
                break;
            }
            if (ev->key.scancode == SDL_SCANCODE_F10 && metal_request_burst_capture != 0) {
                metal_request_burst_capture(30u);
                break;
            }
            if (ev->key.scancode == SDL_SCANCODE_F11 && metal_request_gpu_trace != 0) {
                metal_request_gpu_trace();
                break;
            }
            if (ev->key.scancode == SDL_SCANCODE_F12 && metal_request_screenshot != 0) {
                metal_request_screenshot();
                break;
            }
            if (metal_debug_ui_is_open != 0 && metal_debug_ui_is_open() != 0 && metal_debug_ui_nav != 0) {
                if (ev->key.scancode == SDL_SCANCODE_UP) { metal_debug_ui_nav(0); break; }
                if (ev->key.scancode == SDL_SCANCODE_DOWN) { metal_debug_ui_nav(1); break; }
                if (ev->key.scancode == SDL_SCANCODE_RETURN || ev->key.scancode == SDL_SCANCODE_SPACE) {
                    metal_debug_ui_nav(2);
                    break;
                }
                if (ev->key.scancode == SDL_SCANCODE_ESCAPE) { metal_debug_ui_nav(3); break; }
            }
        }
        const unsigned int sc = (unsigned int)ev->key.scancode;
        key_bit_set(g_dw.keys_down, sc, down);
        if (!down)
            key_bit_set(g_dw.keys_held_over, sc, 0);

        const enum e_port_key pk = key_of_sdl_scancode(ev->key.scancode);
        if (g_dw.guide) {
            const int shift = (ev->key.mod & SDL_KMOD_SHIFT) != 0;
            const int ctrl = (ev->key.mod & SDL_KMOD_CTRL) != 0;
            int guide_key = -1;
            if ((ctrl && ev->key.scancode == SDL_SCANCODE_V) || (shift && ev->key.scancode == SDL_SCANCODE_INSERT))
                guide_key = GUIDE_KEY_PASTE;
            else
                guide_key = guide_host_navigation_key((int)pk, shift);
            if (guide_key >= 0) {
                guide_ingame_key_action(guide_key, 0,
                                        !down ? GUIDE_KEY_RELEASED
                                              : ev->key.repeat ? GUIDE_KEY_REPEATED : GUIDE_KEY_PRESSED);
            }
            if (!down && pk != k_port_key_none)
                port_input_key(pk, 0);
            break;
        }
        if (down && key_bit(g_dw.keys_held_over, sc))
            break;
        if (pk != k_port_key_none)
            port_input_key(pk, down);
        break;
    }
    case SDL_EVENT_TEXT_INPUT: {
        if (ev->text.windowID != 0 && ev->text.windowID != win_id)
            break;
        darwin_guide_follow(win);
        if (!g_dw.guide || ev->text.text == 0)
            break;
        const char *p = ev->text.text;
        while (*p != 0) {
            const unsigned long cp = decode_utf8_next(&p);
            if (cp >= 0x20u && cp != 0x7fu)
                guide_ingame_key_action(GUIDE_KEY_CHARACTER, cp, GUIDE_KEY_PRESSED);
        }
        break;
    }
    case SDL_EVENT_MOUSE_MOTION: {
        if (ev->motion.windowID != 0 && ev->motion.windowID != win_id)
            break;
        if (ev->motion.which == SDL_TOUCH_MOUSEID)
            break;
        darwin_guide_follow(win);
        const int mx = (int)ev->motion.x;
        const int my = (int)ev->motion.y;
        if (lw > 0 && lh > 0)
            port_input_mouse_position(mx, my, (int)lw, (int)lh);
        if (g_dw.guide) {
            if (lw > 0 && lh > 0)
                guide_ingame_pointer(GUIDE_POINTER_MOVE, 0, mx, my, (int)lw, (int)lh);
            break;
        }
        if (!port_sdl3_window_is_focused(win))
            break;
        const double dx = (double)ev->motion.xrel;
        const double dy = (double)ev->motion.yrel;
        if (port_input_mouse_raw()) {
            if (dx != 0.0 || dy != 0.0)
                port_input_mouse_raw_motion(dx, dy);
        } else {
            g_dw.motion_frac_x += dx;
            g_dw.motion_frac_y += dy;
            const int ix = (int)g_dw.motion_frac_x;
            const int iy = (int)g_dw.motion_frac_y;
            if (ix != 0 || iy != 0) {
                g_dw.motion_frac_x -= (double)ix;
                g_dw.motion_frac_y -= (double)iy;
                port_input_mouse_motion(ix, iy);
            }
        }
        break;
    }
    case SDL_EVENT_MOUSE_BUTTON_DOWN:
    case SDL_EVENT_MOUSE_BUTTON_UP: {
        if (ev->button.windowID != 0 && ev->button.windowID != win_id)
            break;
        if (ev->button.which == SDL_TOUCH_MOUSEID)
            break;
        darwin_guide_follow(win);
        const int down = (ev->type == SDL_EVENT_MOUSE_BUTTON_DOWN);
        const int bx = (int)ev->button.x;
        const int by = (int)ev->button.y;
        if (lw > 0 && lh > 0)
            port_input_mouse_position(bx, by, (int)lw, (int)lh);

        enum e_port_mouse_button btn = k_port_mouse_button_count;
        int guide_btn = 0;
        switch (ev->button.button) {
        case SDL_BUTTON_LEFT: btn = k_port_mouse_left; guide_btn = 1; break;
        case SDL_BUTTON_MIDDLE: btn = k_port_mouse_middle; guide_btn = 2; break;
        case SDL_BUTTON_RIGHT: btn = k_port_mouse_right; guide_btn = 3; break;
        case SDL_BUTTON_X1: btn = k_port_mouse_4; break;
        case SDL_BUTTON_X2: btn = k_port_mouse_5; break;
        default: break;
        }
        if (down && g_dw.guide) {
            if (guide_btn != 0 && lw > 0 && lh > 0)
                guide_ingame_pointer(GUIDE_POINTER_PRESS, guide_btn, bx, by, (int)lw, (int)lh);
            break;
        }
        if (down && port_sdl3_window_is_focused(win) && !g_dw.guide)
            darwin_sync_cursor_and_text(win);
        if (btn < k_port_mouse_button_count)
            port_input_mouse_button(btn, down);
        break;
    }
    case SDL_EVENT_MOUSE_WHEEL: {
        if (ev->wheel.windowID != 0 && ev->wheel.windowID != win_id)
            break;
        if (ev->wheel.which == SDL_TOUCH_MOUSEID)
            break;
        darwin_guide_follow(win);
        const int wx = (int)ev->wheel.mouse_x;
        const int wy = (int)ev->wheel.mouse_y;
        if (lw > 0 && lh > 0)
            port_input_mouse_position(wx, wy, (int)lw, (int)lh);
        float wy_delta = ev->wheel.y;
        if (ev->wheel.direction == SDL_MOUSEWHEEL_FLIPPED)
            wy_delta = -wy_delta;
        g_dw.wheel_accum += wy_delta;
        const int notches = (int)g_dw.wheel_accum;
        g_dw.wheel_accum -= (float)notches;
        if (notches != 0) {
            if (g_dw.guide) {
                if (lw > 0 && lh > 0) {
                    const int count = notches > 0 ? notches : -notches;
                    const int dir = notches > 0 ? -1 : 1;
                    for (int i = 0; i < count; i++)
                        guide_ingame_pointer(GUIDE_POINTER_WHEEL, dir, wx, wy, (int)lw, (int)lh);
                }
            } else {
                port_input_mouse_wheel(notches);
            }
        }
        break;
    }
    case SDL_EVENT_WINDOW_FOCUS_GAINED:
        if (ev->window.windowID == win_id)
            darwin_sync_cursor_and_text(win);
        break;
    case SDL_EVENT_WINDOW_FOCUS_LOST:
        if (ev->window.windowID == win_id)
            darwin_release_all_inputs(win);
        break;
    case SDL_EVENT_WINDOW_MOUSE_LEAVE:
        if (ev->window.windowID == win_id)
            g_dw.wheel_accum = 0.0f;
        break;
    default:
        break;
    }
}

void port_window_input_lock(void)
{
    pthread_mutex_lock(&g_window_lock);
}

void port_window_input_unlock(void)
{
    pthread_mutex_unlock(&g_window_lock);
}

static int window_disabled_by_env(void)
{
    const char *headless = getenv("HALO3_HEADLESS");
    if (headless != 0 && headless[0] == '1' && headless[1] == 0)
        return 1;
    const char *win = getenv("HALO3_WINDOW");
    if (win != 0 && win[0] == '0' && win[1] == 0)
        return 1;
    return 0;
}

static void restore_default_signal(int sig)
{
    struct sigaction sa;
    if (sigaction(sig, 0, &sa) == 0 && sa.sa_handler != SIG_IGN && sa.sa_handler != SIG_DFL) {
        struct sigaction dfl;
        memset(&dfl, 0, sizeof(dfl));
        dfl.sa_handler = SIG_DFL;
        sigemptyset(&dfl.sa_mask);
        (void)sigaction(sig, &dfl, 0);
    }
}

int port_window_system(void)
{
    port_sdl3_window *win = __atomic_load_n(&g_win, __ATOMIC_ACQUIRE);
    return win != 0 ? (int)k_gpu_window_system_cocoa : PORT_WINDOW_SYSTEM_NONE;
}

int port_window_open(const char *title, unsigned int width, unsigned int height)
{
    port_window_input_lock();
    if (g_win != 0) {
        port_window_input_unlock();
        return 1;
    }
    if (window_disabled_by_env()) {
        (void)SDL_SetHint(SDL_HINT_NO_SIGNAL_HANDLERS, "1");
        if ((SDL_WasInit(SDL_INIT_EVENTS) & SDL_INIT_EVENTS) != 0) {
            restore_default_signal(SIGTERM);
            restore_default_signal(SIGINT);
        }
        port_window_input_unlock();
        return 0;
    }
    port_window_input_unlock();

    // Create the SDL3 window on the main thread without holding g_window_lock.
    port_sdl3_window *win = port_sdl3_window_create(title, width, height, 1);
    if (win == 0) {
        port_write_error("window: cannot open SDL3 Metal window\n");
        return 0;
    }

    port_window_input_lock();
    if (g_win != 0) {
        port_window_input_unlock();
        port_sdl3_window_destroy(win);
        return 1;
    }
    memset(&g_dw, 0, sizeof(g_dw));
    g_dw.window_mode = PORT_WINDOW_MODE_WINDOWED;
    g_dw.mode_revision = port_config_revision();
    const int initial_mode = port_config_window_mode();
    if (initial_mode != PORT_WINDOW_MODE_WINDOWED)
        darwin_window_mode_apply(win, initial_mode);
    port_sdl3_window_set_event_callback(win, darwin_on_sdl_event, win);
    __atomic_store_n(&g_win, win, __ATOMIC_RELEASE);
    port_input_keyboard_attach(1);
    darwin_guide_follow(win);
    darwin_sync_cursor_and_text(win);
    port_window_input_unlock();
    return 1;
}

void *port_window_native_display(void)
{
    port_sdl3_window *win = __atomic_load_n(&g_win, __ATOMIC_ACQUIRE);
    return port_sdl3_window_sdl_handle(win);
}

__UINTPTR_TYPE__ port_window_native_window(void)
{
    port_sdl3_window *win = __atomic_load_n(&g_win, __ATOMIC_ACQUIRE);
    return (__UINTPTR_TYPE__)port_sdl3_window_metal_layer(win);
}

void port_window_extent(unsigned int *width, unsigned int *height, unsigned long *revision)
{
    port_sdl3_window *win = __atomic_load_n(&g_win, __ATOMIC_ACQUIRE);
    port_sdl3_window_extent(win, width, height, revision);
}

int port_window_has_viewporter(void)
{
    return 0;
}

int port_window_key_code(__UINTPTR_TYPE__ host_key, __INTPTR_TYPE__ host_flags)
{
    if (host_flags == 1)
        return (int)key_of_win32_vk((unsigned int)host_key);
    return (int)key_of_sdl_scancode((SDL_Scancode)host_key);
}

void port_window_cursor_mode_changed(void)
{
    port_sdl3_window *win = __atomic_load_n(&g_win, __ATOMIC_ACQUIRE);
    if (win == 0)
        return;
    g_dw.motion_frac_x = 0.0;
    g_dw.motion_frac_y = 0.0;
    g_dw.wheel_accum = 0.0f;
    darwin_sync_cursor_and_text(win);
}

void port_window_poll_input(void)
{
    port_sdl3_window *win = __atomic_load_n(&g_win, __ATOMIC_ACQUIRE);
    if (win != 0) {
        (void)port_sdl3_window_poll(win);
        darwin_guide_follow(win);
        darwin_sync_cursor_and_text(win);
    }
}

int port_window_pump(void)
{
    port_window_input_lock();
    port_sdl3_window *win = g_win;
    int keep_open = 0;
    if (win != 0) {
        darwin_window_mode_follow(win);
        keep_open = port_sdl3_window_poll(win);
        darwin_guide_follow(win);
        darwin_sync_cursor_and_text(win);
    }
    port_window_input_unlock();
    return keep_open;
}

int port_window_is_focused(void)
{
    port_sdl3_window *win = __atomic_load_n(&g_win, __ATOMIC_ACQUIRE);
    if (win == 0)
        return 1;
    return port_sdl3_window_is_focused(win);
}

void port_window_close(void)
{
    port_window_input_lock();
    port_sdl3_window *win = g_win;
    const int was_text = g_dw.text_input_active;
    const int was_capture = g_dw.capture_applied;
    if (win != 0) {
        port_sdl3_window_set_event_callback(win, 0, 0);
        __atomic_store_n(&g_win, 0, __ATOMIC_RELEASE);
        memset(&g_dw, 0, sizeof(g_dw));
    }
    port_window_input_unlock();

    if (win != 0) {
        port_input_keyboard_attach(0);
        SDL_Window *sdl_win = (SDL_Window *)port_sdl3_window_sdl_handle(win);
        if (sdl_win != 0 && (was_text || was_capture)) {
            darwin_cursor_text_ctx ctx;
            memset(&ctx, 0, sizeof(ctx));
            ctx.sdl_win = sdl_win;
            ctx.set_text = was_text;
            ctx.text = 0;
            ctx.set_capture = was_capture;
            ctx.capture = 0;
            darwin_run_on_main_sync(darwin_cursor_text_on_main, &ctx);
        }
        port_sdl3_window_destroy(win);
    }
}

static void darwin_set_title_on_main(void *raw)
{
    char *title = (char *)raw;
    port_sdl3_window *win = __atomic_load_n(&g_win, __ATOMIC_ACQUIRE);
    if (win != 0) {
        SDL_Window *sdl_win = (SDL_Window *)port_sdl3_window_sdl_handle(win);
        if (sdl_win != 0)
            SDL_SetWindowTitle(sdl_win, title);
    }
    free(title);
}

void port_darwin_set_window_title_perf(const char *title)
{
    if (title == 0 || __atomic_load_n(&g_win, __ATOMIC_ACQUIRE) == 0)
        return;
    char *copy = strdup(title);
    if (copy != 0)
        dispatch_async_f(dispatch_get_main_queue(), copy, darwin_set_title_on_main);
}
