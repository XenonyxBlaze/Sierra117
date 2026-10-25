// port/sdk/runtime (Darwin host): the environment, folders and files port_config.c asks about (config_host.h).
#include "config_host.h"

#include <stdio.h>
#include <stdlib.h>
#include <sys/stat.h>
#include <unistd.h>

const char *port_config_host_getenv(const char *name)
{
    return getenv(name);
}

int port_config_host_setenv(const char *name, const char *value)
{
    return setenv(name, value, 1) == 0;
}

int port_config_host_config_directory(char *path, unsigned long size)
{
    const char *home = getenv("HOME");
    if (home == 0 || home[0] == 0)
        return 0;
    const int written = snprintf(path, size, "%s/Library/Application Support/halo3", home);
    return written > 0 && (unsigned long)written < size;
}

int port_config_host_current_directory(char *path, unsigned long size)
{
    return getcwd(path, size) != 0;
}

int port_config_host_display(void)
{
    const char *headless = getenv("HALO3_HEADLESS");
    if (headless != 0 && headless[0] != 0 && !(headless[0] == '0' && headless[1] == 0))
        return 0;
    return 1;
}

int port_config_host_file_exists(const char *path)
{
    struct stat info;
    return stat(path, &info) == 0 && S_ISREG(info.st_mode);
}

int port_config_host_absolute(const char *path)
{
    return path[0] == '/';
}
