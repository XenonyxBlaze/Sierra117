// port/sdk/runtime (Darwin host): SDL3 window + Metal view/layer + resize/event poll.
#include "sdl3_window_darwin.h"

#include <SDL3/SDL.h>
#include <SDL3/SDL_metal.h>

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
        win->logical_width = (unsigned int)lw;
        win->logical_height = (unsigned int)lh;
    }

    int pw = 0;
    int ph = 0;
    if (!SDL_GetWindowSizeInPixels(win->window, &pw, &ph)) {
        pw = lw;
        ph = lh;
    }
    if (pw > 0 && ph > 0) {
        if (bump_revision && ((unsigned int)pw != win->width || (unsigned int)ph != win->height))
            win->revision++;
        win->width = (unsigned int)pw;
        win->height = (unsigned int)ph;
    }
}

static port_sdl3_window *sdl3_window_create_internal(const char *title, unsigned int width, unsigned int height,
                                                      int resizable, int hidden)
{
    if (width == 0 || height == 0)
        return 0;
    const int headless = sdl3_headless_env();
    if (!hidden && headless)
        return 0;
    if (headless)
        (void)SDL_SetHint(SDL_HINT_NO_SIGNAL_HANDLERS, "1");

    int owns_video = 0;
    if (!(SDL_WasInit(SDL_INIT_VIDEO) & SDL_INIT_VIDEO)) {
        if (!SDL_InitSubSystem(SDL_INIT_VIDEO))
            return 0;
        owns_video = 1;
        g_sdl3_video_owners++;
    } else if (g_sdl3_video_owners > 0) {
        owns_video = 1;
        g_sdl3_video_owners++;
    }

    SDL_WindowFlags flags = SDL_WINDOW_METAL | SDL_WINDOW_HIGH_PIXEL_DENSITY;
    if (resizable)
        flags |= SDL_WINDOW_RESIZABLE;
    if (hidden)
        flags |= SDL_WINDOW_HIDDEN;

    SDL_Window *window = SDL_CreateWindow(title != 0 ? title : "Halo 3", (int)width, (int)height, flags);
    if (window == 0) {
        if (owns_video && --g_sdl3_video_owners == 0)
            SDL_QuitSubSystem(SDL_INIT_VIDEO);
        return 0;
    }

    SDL_MetalView view = SDL_Metal_CreateView(window);
    if (view == 0) {
        SDL_DestroyWindow(window);
        if (owns_video && --g_sdl3_video_owners == 0)
            SDL_QuitSubSystem(SDL_INIT_VIDEO);
        return 0;
    }

    void *layer = SDL_Metal_GetLayer(view);
    if (layer == 0) {
        SDL_Metal_DestroyView(view);
        SDL_DestroyWindow(window);
        if (owns_video && --g_sdl3_video_owners == 0)
            SDL_QuitSubSystem(SDL_INIT_VIDEO);
        return 0;
    }

    port_sdl3_window *win = (port_sdl3_window *)calloc(1, sizeof(port_sdl3_window));
    if (win == 0) {
        SDL_Metal_DestroyView(view);
        SDL_DestroyWindow(window);
        if (owns_video && --g_sdl3_video_owners == 0)
            SDL_QuitSubSystem(SDL_INIT_VIDEO);
        return 0;
    }

    win->window = window;
    win->metal_view = view;
    win->metal_layer = layer;
    win->window_id = SDL_GetWindowID(window);
    win->width = width;
    win->height = height;
    win->logical_width = width;
    win->logical_height = height;
    win->revision = 1;
    win->focused = (SDL_GetWindowFlags(window) & SDL_WINDOW_INPUT_FOCUS) != 0 ? 1 : 0;
    win->should_close = 0;
    win->owns_sdl_video = owns_video;
    win->event_cb = 0;
    win->event_userdata = 0;
    sdl3_refresh_extent(win, 0);
    return win;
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

void port_sdl3_window_destroy(port_sdl3_window *win)
{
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
        *width = win->width;
    if (height != 0)
        *height = win->height;
    if (revision != 0)
        *revision = win->revision;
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
        *width = win->logical_width;
    if (height != 0)
        *height = win->logical_height;
}

unsigned int port_sdl3_window_id(const port_sdl3_window *win)
{
    return win != 0 ? (unsigned int)win->window_id : 0u;
}

int port_sdl3_window_is_focused(const port_sdl3_window *win)
{
    return win != 0 ? win->focused : 0;
}

void port_sdl3_window_set_event_callback(port_sdl3_window *win, port_sdl3_event_callback callback, void *userdata)
{
    if (win == 0)
        return;
    win->event_cb = callback;
    win->event_userdata = userdata;
}

int port_sdl3_window_poll(port_sdl3_window *win)
{
    if (win == 0)
        return 0;

    SDL_Event ev;
    while (SDL_PollEvent(&ev)) {
        switch (ev.type) {
        case SDL_EVENT_QUIT:
            win->should_close = 1;
            break;
        case SDL_EVENT_WINDOW_CLOSE_REQUESTED:
            if (ev.window.windowID == win->window_id)
                win->should_close = 1;
            break;
        case SDL_EVENT_WINDOW_RESIZED:
        case SDL_EVENT_WINDOW_PIXEL_SIZE_CHANGED:
        case SDL_EVENT_WINDOW_METAL_VIEW_RESIZED:
            if (ev.window.windowID == win->window_id)
                sdl3_refresh_extent(win, 1);
            break;
        case SDL_EVENT_WINDOW_FOCUS_GAINED:
            if (ev.window.windowID == win->window_id)
                win->focused = 1;
            break;
        case SDL_EVENT_WINDOW_FOCUS_LOST:
            if (ev.window.windowID == win->window_id)
                win->focused = 0;
            break;
        default:
            break;
        }
        if (win->event_cb != 0)
            win->event_cb(&ev, win->event_userdata);
    }
    return win->should_close ? 0 : 1;
}
