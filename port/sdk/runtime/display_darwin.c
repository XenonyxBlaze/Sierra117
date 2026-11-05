// port/sdk/runtime (Darwin host): first-boot primary display mode probe via CoreGraphics (loaded at run time
// with dlopen so headless builds carry no framework link dependency). Interface: config_host.h.
#include "config_host.h"

#include <dlfcn.h>
#include <stddef.h>
#include <stdint.h>
#include <stdlib.h>

void port_config_host_display_mode(port_display_mode *mode)
{
    if (mode == 0)
        return;
    const char *headless = getenv("HALO3_HEADLESS");
    if (headless != 0 && headless[0] == '1' && headless[1] == 0)
        return;

    void *cg = dlopen("/System/Library/Frameworks/CoreGraphics.framework/CoreGraphics", RTLD_LAZY | RTLD_LOCAL);
    if (cg == 0)
        return;

    uint32_t (*main_display)(void) = 0;
    void *(*copy_mode)(uint32_t) = 0;
    void (*release_mode)(void *) = 0;
    size_t (*pixel_width)(void *) = 0;
    size_t (*pixel_height)(void *) = 0;
    size_t (*point_width)(void *) = 0;
    size_t (*point_height)(void *) = 0;
    double (*refresh_rate)(void *) = 0;

    *(void **)&main_display = dlsym(cg, "CGMainDisplayID");
    *(void **)&copy_mode = dlsym(cg, "CGDisplayCopyDisplayMode");
    *(void **)&release_mode = dlsym(cg, "CGDisplayModeRelease");
    *(void **)&pixel_width = dlsym(cg, "CGDisplayModeGetPixelWidth");
    *(void **)&pixel_height = dlsym(cg, "CGDisplayModeGetPixelHeight");
    *(void **)&point_width = dlsym(cg, "CGDisplayModeGetWidth");
    *(void **)&point_height = dlsym(cg, "CGDisplayModeGetHeight");
    *(void **)&refresh_rate = dlsym(cg, "CGDisplayModeGetRefreshRate");

    if (main_display != 0 && copy_mode != 0 && release_mode != 0) {
        void *dm = copy_mode(main_display());
        if (dm != 0) {
            size_t w = pixel_width != 0 ? pixel_width(dm) : (point_width != 0 ? point_width(dm) : 0);
            size_t h = pixel_height != 0 ? pixel_height(dm) : (point_height != 0 ? point_height(dm) : 0);
            if (w == 0 && point_width != 0)
                w = point_width(dm);
            if (h == 0 && point_height != 0)
                h = point_height(dm);
            double hz = refresh_rate != 0 ? refresh_rate(dm) : 0.0;
            if (w > 0 && h > 0) {
                mode->width = (unsigned int)w;
                mode->height = (unsigned int)h;
                mode->hz = hz > 0.5 ? (unsigned int)(hz + 0.5) : 60u;
            }
            release_mode(dm);
        }
    }
    dlclose(cg);
}
