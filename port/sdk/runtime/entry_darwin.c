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

#include <SDL3/SDL.h>

#include <signal.h>
#include <stdlib.h>
#include <string.h>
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

static int port_window_disabled_env(void)
{
    const char *headless = getenv("HALO3_HEADLESS");
    if (headless != 0 && headless[0] == '1' && headless[1] == 0)
        return 1;
    const char *win = getenv("HALO3_WINDOW");
    if (win != 0 && win[0] == '0' && win[1] == 0)
        return 1;
    return 0;
}

static void port_restore_default_signal(int sig)
{
    struct sigaction sa;
    if (sigaction(sig, 0, &sa) == 0 && sa.sa_handler != SIG_IGN && sa.sa_handler != SIG_DFL) {
        struct sigaction dfl;
        memset(&dfl, 0, sizeof(dfl));
        dfl.sa_handler = SIG_DFL;
        sigemptyset(&dfl.sa_mask);
        (void)sigaction(sig, &dfl, 0);
    }
}

// Before the game's static constructors: the crash handler first, so poisoned data faults are reported by name;
// then the settings (halo3.ini), which set the HALO3_* variables the launch left unset before anything reads them.
// In headless/windowless runs, disable SDL3 signal handlers before any subsystem (e.g. audio) initializes SDL events,
// so SIGTERM/SIGINT terminate the process instead of queueing an undrained SDL_EVENT_QUIT.
__attribute__((constructor(101))) static void port_early_initialize(void)
{
    port_install_crash_handler();
    port_protect_poisoned_data();
    port_config_init();
    if (port_window_disabled_env()) {
        (void)SDL_SetHint(SDL_HINT_NO_SIGNAL_HANDLERS, "1");
        if ((SDL_WasInit(SDL_INIT_EVENTS) & SDL_INIT_EVENTS) != 0) {
            port_restore_default_signal(SIGTERM);
            port_restore_default_signal(SIGINT);
        }
    }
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
