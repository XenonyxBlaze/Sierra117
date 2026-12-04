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

#include <CoreFoundation/CFRunLoop.h>
#include <SDL3/SDL.h>

#include <dispatch/dispatch.h>
#include <dlfcn.h>
#include <pthread.h>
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

typedef struct port_main_thread_ctx {
    int code;
    int done;
    CFRunLoopRef (*cf_get_main)(void);
    void (*cf_stop)(CFRunLoopRef);
} port_main_thread_ctx;

static void port_stop_main_runloop(void *raw)
{
    port_main_thread_ctx *ctx = (port_main_thread_ctx *)raw;
    if (ctx != 0 && ctx->cf_stop != 0 && ctx->cf_get_main != 0)
        ctx->cf_stop(ctx->cf_get_main());
}

static void *port_game_thread_entry(void *raw)
{
    port_main_thread_ctx *ctx = (port_main_thread_ctx *)raw;
    ctx->code = port_game_main();
    __atomic_store_n(&ctx->done, 1, __ATOMIC_RELEASE);
    dispatch_async_f(dispatch_get_main_queue(), ctx, port_stop_main_runloop);
    return 0;
}

static int port_run_with_main_runloop(void)
{
    void *cf = dlopen("/System/Library/Frameworks/CoreFoundation.framework/CoreFoundation",
                      RTLD_LAZY | RTLD_GLOBAL);
    CFRunLoopRef (*cf_get_main)(void) = 0;
    void (*cf_run)(void) = 0;
    void (*cf_stop)(CFRunLoopRef) = 0;
    CFRunLoopSourceRef (*cf_src_create)(CFAllocatorRef, CFIndex, CFRunLoopSourceContext *) = 0;
    void (*cf_add_src)(CFRunLoopRef, CFRunLoopSourceRef, CFRunLoopMode) = 0;
    CFRunLoopMode *cf_common_modes = 0;
    void (*cf_release)(CFTypeRef) = 0;
    if (cf != 0) {
        cf_get_main = (CFRunLoopRef (*)(void))dlsym(cf, "CFRunLoopGetMain");
        cf_run = (void (*)(void))dlsym(cf, "CFRunLoopRun");
        cf_stop = (void (*)(CFRunLoopRef))dlsym(cf, "CFRunLoopStop");
        cf_src_create = (CFRunLoopSourceRef (*)(CFAllocatorRef, CFIndex, CFRunLoopSourceContext *))dlsym(
            cf, "CFRunLoopSourceCreate");
        cf_add_src = (void (*)(CFRunLoopRef, CFRunLoopSourceRef, CFRunLoopMode))dlsym(cf, "CFRunLoopAddSource");
        cf_common_modes = (CFRunLoopMode *)dlsym(cf, "kCFRunLoopCommonModes");
        cf_release = (void (*)(CFTypeRef))dlsym(cf, "CFRelease");
    }
    if (cf_get_main == 0 || cf_run == 0 || cf_stop == 0 || cf_src_create == 0 ||
        cf_add_src == 0 || cf_common_modes == 0) {
        return port_game_main();
    }

    // Keep the main CFRunLoop alive until port_game_main() finishes on the worker thread.
    CFRunLoopSourceContext src_ctx;
    memset(&src_ctx, 0, sizeof(src_ctx));
    CFRunLoopSourceRef keepalive_src = cf_src_create(0, 0, &src_ctx);
    if (keepalive_src != 0)
        cf_add_src(cf_get_main(), keepalive_src, *cf_common_modes);

    port_main_thread_ctx ctx;
    ctx.code = 0;
    ctx.done = 0;
    ctx.cf_get_main = cf_get_main;
    ctx.cf_stop = cf_stop;

    pthread_t game_thread;
    pthread_attr_t attr;
    pthread_attr_init(&attr);
    pthread_attr_setstacksize(&attr, 8u * 1024u * 1024u);
    const int rc = pthread_create(&game_thread, &attr, port_game_thread_entry, &ctx);
    pthread_attr_destroy(&attr);

    int code = 0;
    if (rc == 0) {
        while (!__atomic_load_n(&ctx.done, __ATOMIC_ACQUIRE))
            cf_run();
        pthread_join(game_thread, 0);
        code = ctx.code;
    } else {
        code = port_game_main();
    }

    if (keepalive_src != 0 && cf_release != 0)
        cf_release(keepalive_src);
    return code;
}

int main(int argc, char **argv, char **envp)
{
    (void)argc;
    (void)argv;
    (void)envp;
    port_write_error("port: entering main()\n");
    const int code = port_window_disabled_env() ? port_game_main() : port_run_with_main_runloop();
    port_exit_flush();
    port_input_hardware_shutdown();
    exit(code);
}
