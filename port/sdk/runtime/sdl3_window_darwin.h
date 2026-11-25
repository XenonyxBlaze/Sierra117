// port/sdk/runtime (Darwin host): SDL3 window + CAMetalLayer surface + event polling helper.
#ifndef PORT_RUNTIME_SDL3_WINDOW_DARWIN_H
#define PORT_RUNTIME_SDL3_WINDOW_DARWIN_H

#ifdef __cplusplus
extern "C" {
#endif

typedef struct port_sdl3_window port_sdl3_window;

/* Creates an SDL3 window configured with SDL_WINDOW_METAL, attaches an SDL_MetalView,
 * and caches the backing CAMetalLayer* (void *). Returns NULL on failure. */
port_sdl3_window *port_sdl3_window_create(const char *title, unsigned int width, unsigned int height, int resizable);

/* Same as port_sdl3_window_create, with SDL_WINDOW_HIDDEN for offscreen/CI swapchain tests. */
port_sdl3_window *port_sdl3_window_create_hidden(const char *title, unsigned int width, unsigned int height,
                                                  int resizable);

/* Destroys the SDL_MetalView, SDL_Window, and owned SDL video state. */
void port_sdl3_window_destroy(port_sdl3_window *win);

/* Returns the CAMetalLayer* (void *) obtained from SDL_Metal_GetLayer, or NULL. */
void *port_sdl3_window_metal_layer(const port_sdl3_window *win);

/* Returns the underlying SDL_Window* (void *), or NULL. */
void *port_sdl3_window_sdl_handle(const port_sdl3_window *win);

/* Writes current drawable pixel dimensions and monotonic resize revision (any pointer may be NULL). */
void port_sdl3_window_extent(const port_sdl3_window *win, unsigned int *width, unsigned int *height,
                             unsigned long *revision);

/* Writes current logical window dimensions matching SDL mouse coordinates (any pointer may be NULL). */
void port_sdl3_window_logical_extent(const port_sdl3_window *win, unsigned int *width, unsigned int *height);

/* Returns the SDL_WindowID for this window, or 0. */
unsigned int port_sdl3_window_id(const port_sdl3_window *win);

/* Returns 1 when the window currently has focus, 0 otherwise. */
int port_sdl3_window_is_focused(const port_sdl3_window *win);

/* Registers an optional per-event callback invoked inside port_sdl3_window_poll after internal
 * window state (close, extent, focus) has been updated. `sdl_event` points to `const SDL_Event *`. */
typedef void (*port_sdl3_event_callback)(const void *sdl_event, void *userdata);
void port_sdl3_window_set_event_callback(port_sdl3_window *win, port_sdl3_event_callback callback, void *userdata);

/* Polls pending SDL events without blocking, updating extent, revision, and focus.
 * Returns 1 while open, 0 when quit or close is requested. */
int port_sdl3_window_poll(port_sdl3_window *win);

#ifdef __cplusplus
}
#endif

#endif /* PORT_RUNTIME_SDL3_WINDOW_DARWIN_H */
