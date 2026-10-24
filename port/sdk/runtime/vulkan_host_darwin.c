// port/sdk/runtime (Darwin host): opens MoltenVK or the Vulkan loader at run time. RTLD_LOCAL keeps the loader's
// symbols out of the global namespace, where the game's own names live. Interface: port/sdk/d3d/vulkan_host.h.
#include "../d3d/vulkan_host.h"

#include <dlfcn.h>

void *port_vk_load_library(void)
{
    void *library = dlopen("libMoltenVK.dylib", RTLD_NOW | RTLD_LOCAL);
    if (library == 0)
        library = dlopen("libvulkan.1.dylib", RTLD_NOW | RTLD_LOCAL);
    return library;
}

void *port_vk_get_proc_addr(void *library, const char *name)
{
    return library != 0 ? dlsym(library, name) : 0;
}

void port_vk_unload_library(void *library)
{
    if (library != 0)
        dlclose(library);
}
