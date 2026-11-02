// port/sdk/runtime (Darwin host): process entry. dyld runs prioritized module initializers
// (__attribute__((constructor(101)))) before main(); main() invokes the game's MS-ABI entry point (port_game_main)
// and flushes state on normal return. Static destructors registered via __ms_atexit run via Darwin's atexit() in exit().
#include "port_config.h"
#include "port_runtime.h"

#if defined(__has_include)
#if __has_include("../input/port_input.h")
#include "../input/port_input.h"
#elif __has_include("port_input.h")
#include "port_input.h"
#else
void port_input_hardware_shutdown(void);
#endif
#else
void port_input_hardware_shutdown(void);
#endif

#include <stdlib.h>
#include <unistd.h>

extern int PORT_MS_ABI port_game_main(void);

void PORT_MS_ABI port_write_error(const char *text)
{
    if (text == 0)
        return;
    unsigned int length = 0;
    while (text[length] != 0)
        length++;
    while (length > 0) {
        ssize_t written = write(2, text, length);
        if (written <= 0)
            return;
        text += written;
        length -= (unsigned int)written;
    }
}

// Every way out of the process but a return from main: no controller is left vibrating.
void PORT_MS_ABI port_exit(int code)
{
    port_input_hardware_shutdown();
    _exit(code);
}

void PORT_MS_ABI port_run_atexit(void)
{
}

// Before the game's static constructors: the crash handler first, so poisoned data faults are reported by name;
// then the settings (halo3.ini), which set the HALO3_* variables the launch left unset before anything reads them.
__attribute__((constructor(101))) static void port_early_initialize(void)
{
    port_install_crash_handler();
    port_protect_poisoned_data();
    port_config_init();
}

int main(int argc, char **argv, char **envp)
{
    (void)argc;
    (void)argv;
    (void)envp;
    port_write_error("port: entering main()\n");
    const int code = port_game_main();
    port_exit_flush();
    port_input_hardware_shutdown();
    exit(code);
}
