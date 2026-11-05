// port/sdk/xam (Darwin host): host clipboard shim (clipboard.h). Returns 0 when offline/headless so
// clipboard.c keeps the port's own in-process clipboard copy.
#include "clipboard.h"

int port_clipboard_host_set(const char *text)
{
    (void)text;
    return 0;
}

int port_clipboard_host_get(char *text, unsigned long capacity)
{
    if (text != 0 && capacity > 0)
        text[0] = 0;
    return 0;
}
