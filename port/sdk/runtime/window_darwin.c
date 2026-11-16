// port/sdk/runtime (Darwin host): the game window (port_window.h). Headless-safe when HALO3_HEADLESS=1 or
// HALO3_WINDOW=0; otherwise delegates to sdl3_window_darwin.h (SDL3 + CAMetalLayer).
#include "port_window.h"
#include "port_config.h"
#include "port_runtime.h"
#include "sdl3_window_darwin.h"
#include "../d3d/metal_backend.h"
#include "../input/port_input.h"

#include <pthread.h>
#include <stdlib.h>

static pthread_mutex_t g_window_lock = PTHREAD_MUTEX_INITIALIZER;
static port_sdl3_window *g_win = 0;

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
        port_window_input_unlock();
        return 0;
    }
    port_sdl3_window *win = port_sdl3_window_create(title, width, height, 1);
    if (win == 0) {
        port_write_error("window: cannot open SDL3 Metal window\n");
        port_window_input_unlock();
        return 0;
    }
    __atomic_store_n(&g_win, win, __ATOMIC_RELEASE);
    port_input_keyboard_attach(1);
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
    (void)host_key;
    (void)host_flags;
    return k_port_key_none;
}

void port_window_cursor_mode_changed(void)
{
}

void port_window_poll_input(void)
{
    port_sdl3_window *win = __atomic_load_n(&g_win, __ATOMIC_ACQUIRE);
    if (win != 0)
        (void)port_sdl3_window_poll(win);
}

int port_window_pump(void)
{
    port_window_input_lock();
    port_sdl3_window *win = g_win;
    int keep_open = win != 0 ? port_sdl3_window_poll(win) : 0;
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
    if (win != 0) {
        port_input_keyboard_attach(0);
        __atomic_store_n(&g_win, 0, __ATOMIC_RELEASE);
        port_sdl3_window_destroy(win);
    }
    port_window_input_unlock();
}
