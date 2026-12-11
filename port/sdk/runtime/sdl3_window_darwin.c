// port/sdk/runtime (Darwin host): SDL3 window + Metal view/layer + resize/event poll.
#include "sdl3_window_darwin.h"

#include <SDL3/SDL.h>
#include <SDL3/SDL_metal.h>

#include <dispatch/dispatch.h>
#include <pthread.h>
#include <stdlib.h>
#include <string.h>

struct port_sdl3_window {
    SDL_Window *window;
    SDL_MetalView metal_view;
    void *metal_layer;
    SDL_WindowID window_id;
    unsigned int width;
    unsigned int height;
    unsigned int logical_width;
    unsigned int logical_height;
    unsigned long revision;
    int focused;
    int should_close;
    int owns_sdl_video;
    port_sdl3_event_callback event_cb;
    void *event_userdata;
};

static int g_sdl3_video_owners = 0;

static void sdl3_run_on_main_sync(void (*fn)(void *), void *ctx)
{
    if (pthread_main_np() != 0)
        fn(ctx);
    else
        dispatch_sync_f(dispatch_get_main_queue(), ctx, fn);
}

static int sdl3_headless_env(void)
{
    const char *headless = getenv("HALO3_HEADLESS");
    return headless != 0 && headless[0] == '1' && headless[1] == 0;
}

static void sdl3_refresh_extent(port_sdl3_window *win, int bump_revision)
{
    int lw = 0;
    int lh = 0;
    if (SDL_GetWindowSize(win->window, &lw, &lh) && lw > 0 && lh > 0) {
        __atomic_store_n(&win->logical_width, (unsigned int)lw, __ATOMIC_RELAXED);
        __atomic_store_n(&win->logical_height, (unsigned int)lh, __ATOMIC_RELAXED);
    }

    int pw = 0;
    int ph = 0;
    if (!SDL_GetWindowSizeInPixels(win->window, &pw, &ph) || pw <= 0 || ph <= 0) {
        const float density = SDL_GetWindowPixelDensity(win->window);
        const float scale = density > 0.0f ? density : 1.0f;
        pw = lw > 0 ? (int)((float)lw * scale + 0.5f) : 0;
        ph = lh > 0 ? (int)((float)lh * scale + 0.5f) : 0;
    }
    if (pw > 0 && ph > 0) {
        const unsigned int cur_w = __atomic_load_n(&win->width, __ATOMIC_RELAXED);
        const unsigned int cur_h = __atomic_load_n(&win->height, __ATOMIC_RELAXED);
        if (bump_revision && ((unsigned int)pw != cur_w || (unsigned int)ph != cur_h))
            __atomic_add_fetch(&win->revision, 1ul, __ATOMIC_RELEASE);
        __atomic_store_n(&win->width, (unsigned int)pw, __ATOMIC_RELAXED);
        __atomic_store_n(&win->height, (unsigned int)ph, __ATOMIC_RELAXED);
    }
}

typedef struct {
    const char *title;
    unsigned int width;
    unsigned int height;
    int resizable;
    int hidden;
    port_sdl3_window *result;
} sdl3_create_ctx;

static void sdl3_window_create_on_main(void *raw)
{
    sdl3_create_ctx *ctx = (sdl3_create_ctx *)raw;
    ctx->result = 0;
    if (ctx->width == 0 || ctx->height == 0)
        return;
    const int headless = sdl3_headless_env();
    if (!ctx->hidden && headless)
        return;
    if (headless)
        (void)SDL_SetHint(SDL_HINT_NO_SIGNAL_HANDLERS, "1");

    int owns_video = 0;
    if (!(SDL_WasInit(SDL_INIT_VIDEO) & SDL_INIT_VIDEO)) {
        if (!SDL_InitSubSystem(SDL_INIT_VIDEO))
            return;
        owns_video = 1;
        g_sdl3_video_owners++;
    } else if (g_sdl3_video_owners > 0) {
        owns_video = 1;
        g_sdl3_video_owners++;
    }

    /* SDL_WINDOW_HIGH_PIXEL_DENSITY + SDL_Metal_CreateView configures the CAMetalLayer
     * contentsScale to match SDL_GetWindowPixelDensity(window) (e.g. 2.0 on Retina) and
     * keeps drawableSize sized to SDL_GetWindowSizeInPixels across window resizes. */
    SDL_WindowFlags flags = SDL_WINDOW_METAL | SDL_WINDOW_HIGH_PIXEL_DENSITY;
    if (ctx->resizable)
        flags |= SDL_WINDOW_RESIZABLE;
    if (ctx->hidden)
        flags |= SDL_WINDOW_HIDDEN;

    SDL_Window *window = SDL_CreateWindow(ctx->title != 0 ? ctx->title : "Halo 3",
                                          (int)ctx->width, (int)ctx->height, flags);
    if (window == 0) {
        if (owns_video && --g_sdl3_video_owners == 0)
            SDL_QuitSubSystem(SDL_INIT_VIDEO);
        return;
    }

    SDL_MetalView view = SDL_Metal_CreateView(window);
    if (view == 0) {
        SDL_DestroyWindow(window);
        if (owns_video && --g_sdl3_video_owners == 0)
            SDL_QuitSubSystem(SDL_INIT_VIDEO);
        return;
    }

    void *layer = SDL_Metal_GetLayer(view);
    if (layer == 0) {
        SDL_Metal_DestroyView(view);
        SDL_DestroyWindow(window);
        if (owns_video && --g_sdl3_video_owners == 0)
            SDL_QuitSubSystem(SDL_INIT_VIDEO);
        return;
    }

    port_sdl3_window *win = (port_sdl3_window *)calloc(1, sizeof(port_sdl3_window));
    if (win == 0) {
        SDL_Metal_DestroyView(view);
        SDL_DestroyWindow(window);
        if (owns_video && --g_sdl3_video_owners == 0)
            SDL_QuitSubSystem(SDL_INIT_VIDEO);
        return;
    }

    if (!ctx->hidden) {
        (void)SDL_ShowWindow(window);
        (void)SDL_RaiseWindow(window);
    }

    win->window = window;
    win->metal_view = view;
    win->metal_layer = layer;
    win->window_id = SDL_GetWindowID(window);
    win->width = ctx->width;
    win->height = ctx->height;
    win->logical_width = ctx->width;
    win->logical_height = ctx->height;
    win->revision = 1;
    win->focused = (SDL_GetWindowFlags(window) & SDL_WINDOW_INPUT_FOCUS) != 0 ? 1 : 0;
    win->should_close = 0;
    win->owns_sdl_video = owns_video;
    win->event_cb = 0;
    win->event_userdata = 0;
    sdl3_refresh_extent(win, 0);
    ctx->result = win;
}

static port_sdl3_window *sdl3_window_create_internal(const char *title, unsigned int width, unsigned int height,
                                                      int resizable, int hidden)
{
    sdl3_create_ctx ctx;
    ctx.title = title;
    ctx.width = width;
    ctx.height = height;
    ctx.resizable = resizable;
    ctx.hidden = hidden;
    ctx.result = 0;
    sdl3_run_on_main_sync(sdl3_window_create_on_main, &ctx);
    return ctx.result;
}

port_sdl3_window *port_sdl3_window_create(const char *title, unsigned int width, unsigned int height, int resizable)
{
    return sdl3_window_create_internal(title, width, height, resizable, 0);
}

port_sdl3_window *port_sdl3_window_create_hidden(const char *title, unsigned int width, unsigned int height,
                                                  int resizable)
{
    return sdl3_window_create_internal(title, width, height, resizable, 1);
}

static void sdl3_window_destroy_on_main(void *raw)
{
    port_sdl3_window *win = (port_sdl3_window *)raw;
    if (win == 0)
        return;
    if (win->metal_view != 0)
        SDL_Metal_DestroyView(win->metal_view);
    if (win->window != 0)
        SDL_DestroyWindow(win->window);
    if (win->owns_sdl_video && --g_sdl3_video_owners == 0)
        SDL_QuitSubSystem(SDL_INIT_VIDEO);
    free(win);
}

void port_sdl3_window_destroy(port_sdl3_window *win)
{
    if (win == 0)
        return;
    sdl3_run_on_main_sync(sdl3_window_destroy_on_main, win);
}

void *port_sdl3_window_metal_layer(const port_sdl3_window *win)
{
    return win != 0 ? win->metal_layer : 0;
}

void *port_sdl3_window_sdl_handle(const port_sdl3_window *win)
{
    return win != 0 ? (void *)win->window : 0;
}

void port_sdl3_window_extent(const port_sdl3_window *win, unsigned int *width, unsigned int *height,
                             unsigned long *revision)
{
    if (win == 0) {
        if (width != 0)
            *width = 0;
        if (height != 0)
            *height = 0;
        if (revision != 0)
            *revision = 0;
        return;
    }
    if (width != 0)
        *width = __atomic_load_n(&win->width, __ATOMIC_RELAXED);
    if (height != 0)
        *height = __atomic_load_n(&win->height, __ATOMIC_RELAXED);
    if (revision != 0)
        *revision = __atomic_load_n(&win->revision, __ATOMIC_ACQUIRE);
}

void port_sdl3_window_logical_extent(const port_sdl3_window *win, unsigned int *width, unsigned int *height)
{
    if (win == 0) {
        if (width != 0)
            *width = 0;
        if (height != 0)
            *height = 0;
        return;
    }
    if (width != 0)
        *width = __atomic_load_n(&win->logical_width, __ATOMIC_RELAXED);
    if (height != 0)
        *height = __atomic_load_n(&win->logical_height, __ATOMIC_RELAXED);
}

unsigned int port_sdl3_window_id(const port_sdl3_window *win)
{
    return win != 0 ? (unsigned int)win->window_id : 0u;
}

int port_sdl3_window_is_focused(const port_sdl3_window *win)
{
    return win != 0 ? __atomic_load_n(&win->focused, __ATOMIC_RELAXED) : 0;
}

void port_sdl3_window_set_event_callback(port_sdl3_window *win, port_sdl3_event_callback callback, void *userdata)
{
    if (win == 0)
        return;
    win->event_cb = callback;
    win->event_userdata = userdata;
}

typedef struct {
    port_sdl3_window *win;
    int keep_open;
} sdl3_poll_ctx;

static void sdl3_window_poll_on_main(void *raw)
{
    sdl3_poll_ctx *ctx = (sdl3_poll_ctx *)raw;
    port_sdl3_window *win = ctx->win;
    SDL_Event ev;
    while (SDL_PollEvent(&ev)) {
        switch (ev.type) {
        case SDL_EVENT_QUIT:
            __atomic_store_n(&win->should_close, 1, __ATOMIC_RELEASE);
            break;
        case SDL_EVENT_WINDOW_CLOSE_REQUESTED:
            if (ev.window.windowID == win->window_id)
                __atomic_store_n(&win->should_close, 1, __ATOMIC_RELEASE);
            break;
        case SDL_EVENT_WINDOW_RESIZED:
        case SDL_EVENT_WINDOW_PIXEL_SIZE_CHANGED:
        case SDL_EVENT_WINDOW_METAL_VIEW_RESIZED:
        case SDL_EVENT_WINDOW_DISPLAY_CHANGED:
        case SDL_EVENT_WINDOW_DISPLAY_SCALE_CHANGED:
            if (ev.window.windowID == win->window_id)
                sdl3_refresh_extent(win, 1);
            break;
        case SDL_EVENT_WINDOW_FOCUS_GAINED:
            if (ev.window.windowID == win->window_id)
                __atomic_store_n(&win->focused, 1, __ATOMIC_RELAXED);
            break;
        case SDL_EVENT_WINDOW_FOCUS_LOST:
            if (ev.window.windowID == win->window_id)
                __atomic_store_n(&win->focused, 0, __ATOMIC_RELAXED);
            break;
        default:
            break;
        }
        if (win->event_cb != 0)
            win->event_cb(&ev, win->event_userdata);
    }
    ctx->keep_open = __atomic_load_n(&win->should_close, __ATOMIC_ACQUIRE) ? 0 : 1;
}

int port_sdl3_window_poll(port_sdl3_window *win)
{
    if (win == 0)
        return 0;
    sdl3_poll_ctx ctx;
    ctx.win = win;
    ctx.keep_open = 1;
    sdl3_run_on_main_sync(sdl3_window_poll_on_main, &ctx);
    return ctx.keep_open;
}
