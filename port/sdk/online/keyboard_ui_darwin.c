// port/sdk/online (Darwin host): virtual keyboard host shim (keyboard_ui_host.h).
#include "keyboard_ui_host.h"

#include <stdlib.h>

PORT_MS_ABI int keyboard_ui_host_show(keyboard_ui_host_request *request)
{
    (void)request;
    return 0;
}

PORT_MS_ABI int keyboard_ui_host_scripted_text(char *utf8, unsigned int capacity)
{
    const char *text = getenv("HALO3_KBD_TEXT");
    if (text == 0 || capacity == 0)
        return 0;
    unsigned long n = 0;
    for (; text[n] != 0 && n + 1 < capacity; n++)
        utf8[n] = text[n];
    utf8[n] = 0;
    return 1;
}
