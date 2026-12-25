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
#include <limits.h>
#include <mach-o/dyld.h>
#include <pthread.h>
#include <signal.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>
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

static int port_ascii_space(char c)
{
    return c == ' ' || c == '\t' || c == '\r' || c == '\n' || c == '\v' || c == '\f';
}

static char port_ascii_lower(char c)
{
    return (c >= 'A' && c <= 'Z') ? (char)(c + ('a' - 'A')) : c;
}

static int port_eq_nocase(const char *s, size_t len, const char *word)
{
    size_t i = 0;
    for (; i < len && word[i] != 0; i++) {
        if (port_ascii_lower(s[i]) != port_ascii_lower(word[i]))
            return 0;
    }
    return i == len && word[i] == 0;
}

static int port_file_exists_reg(const char *path)
{
    struct stat st;
    return path != 0 && path[0] != 0 && stat(path, &st) == 0 && S_ISREG(st.st_mode);
}

static int port_executable_dir(char *out, size_t cap)
{
    if (cap < 2)
        return 0;
    char raw[PATH_MAX];
    uint32_t raw_size = (uint32_t)sizeof(raw);
    if (_NSGetExecutablePath(raw, &raw_size) != 0)
        return 0;
    char resolved[PATH_MAX];
    const char *chosen = realpath(raw, resolved) != 0 ? resolved : raw;
    const size_t len = strlen(chosen);
    if (len == 0 || len >= cap)
        return 0;
    memcpy(out, chosen, len + 1);
    char *slash = strrchr(out, '/');
    if (slash == 0)
        return 0;
    if (slash == out)
        slash[1] = 0;
    else
        *slash = 0;
    return 1;
}

static int port_portable_folder(const char *dir)
{
    if (dir == 0 || dir[0] == 0)
        return 0;
    char probe[PATH_MAX];
    if (snprintf(probe, sizeof(probe), "%s/halo3.ini", dir) > 0 && port_file_exists_reg(probe))
        return 1;
    if (snprintf(probe, sizeof(probe), "%s/maps/mainmenu.map", dir) > 0 && port_file_exists_reg(probe))
        return 1;
    return 0;
}

// Mirrors port_config_init() INI discovery: sets *interactive_out (whether first_display_defaults() can run)
// and *ini_path (empty when no halo3.ini is active, e.g. HALO3_WINDOW=1 or HALO3_CONFIG=0).
static void port_resolve_ini_path(char *ini_path, size_t cap, int *interactive_out)
{
    ini_path[0] = 0;
    const char *vk = getenv("HALO3_VULKAN");
    const int vk_ok = (vk == 0) || (vk[0] == '1' && vk[1] == 0);
    const int interactive = !port_window_disabled_env() && getenv("HALO3_WINDOW") == 0 && vk_ok;
    *interactive_out = interactive;

    const char *named = getenv("HALO3_CONFIG");
    if (named != 0) {
        if (named[0] != 0 && !(named[0] == '0' && named[1] == 0))
            (void)snprintf(ini_path, cap, "%s", named);
        return;
    }
    if (!interactive)
        return;

    char dir[PATH_MAX];
    if (port_executable_dir(dir, sizeof(dir)) && port_portable_folder(dir)) {
        (void)snprintf(ini_path, cap, "%s/halo3.ini", dir);
        return;
    }
    if (getcwd(dir, sizeof(dir)) != 0 && port_portable_folder(dir)) {
        (void)snprintf(ini_path, cap, "%s/halo3.ini", dir);
        return;
    }
    const char *home = getenv("HOME");
    if (home != 0 && home[0] != 0)
        (void)snprintf(ini_path, cap, "%s/Library/Application Support/halo3/halo3.ini", home);
}

// Returns 1 if an existing halo3.ini explicitly sets [display] res_scale or a non-"native" resolution.
static int port_ini_has_display_override(const char *path)
{
    struct stat st;
    if (stat(path, &st) != 0 || !S_ISREG(st.st_mode) || st.st_size > 32768)
        return 0;
    FILE *f = fopen(path, "rb");
    if (f == 0)
        return 0;

    char line[1024];
    int in_display = 0;
    int first_line = 1;
    int has_res_scale = 0;
    int has_custom_res = 0;
    while (fgets(line, sizeof(line), f) != 0) {
        const char *p = line;
        size_t len = strlen(line);
        if (first_line) {
            first_line = 0;
            if (len >= 3 && (unsigned char)p[0] == 0xef && (unsigned char)p[1] == 0xbb && (unsigned char)p[2] == 0xbf) {
                p += 3;
                len -= 3;
            }
        }
        while (len > 0 && (p[len - 1] == '\n' || p[len - 1] == '\r'))
            len--;
        size_t i = 0;
        while (i < len && port_ascii_space(p[i]))
            i++;
        if (i == len || p[i] == ';' || p[i] == '#')
            continue;
        if (p[i] == '[') {
            size_t end = i + 1;
            while (end < len && p[end] != ']')
                end++;
            if (end == len)
                continue;
            const char *sec = p + i + 1;
            size_t sec_len = end - i - 1;
            while (sec_len > 0 && port_ascii_space(sec[0])) {
                sec++;
                sec_len--;
            }
            while (sec_len > 0 && port_ascii_space(sec[sec_len - 1]))
                sec_len--;
            in_display = port_eq_nocase(sec, sec_len, "display");
            continue;
        }
        if (!in_display)
            continue;
        size_t eq = i;
        while (eq < len && p[eq] != '=')
            eq++;
        if (eq == len)
            continue;
        const char *key = p + i;
        size_t key_len = eq - i;
        while (key_len > 0 && port_ascii_space(key[key_len - 1]))
            key_len--;
        const char *val = p + eq + 1;
        size_t val_len = len - eq - 1;
        while (val_len > 0 && port_ascii_space(val[0])) {
            val++;
            val_len--;
        }
        if (val_len > 0 && val[0] == '"') {
            size_t close = 1;
            while (close < val_len && val[close] != '"')
                close++;
            if (close < val_len) {
                val++;
                val_len = close - 1;
            }
        } else {
            for (size_t k = 0; k < val_len; k++) {
                if ((val[k] == ';' || val[k] == '#') && (k == 0 || port_ascii_space(val[k - 1]))) {
                    val_len = k;
                    break;
                }
            }
        }
        while (val_len > 0 && port_ascii_space(val[0])) {
            val++;
            val_len--;
        }
        while (val_len > 0 && port_ascii_space(val[val_len - 1]))
            val_len--;

        if (port_eq_nocase(key, key_len, "res_scale")) {
            int s = 0;
            for (size_t k = 0; k < val_len && val[k] >= '0' && val[k] <= '9'; k++)
                s = s * 10 + (val[k] - '0');
            has_res_scale = (val_len > 0 && s != 1) ? 1 : 0;
        } else if (port_eq_nocase(key, key_len, "resolution")) {
            int w = 0;
            for (size_t k = 0; k < val_len && val[k] >= '0' && val[k] <= '9'; k++)
                w = w * 10 + (val[k] - '0');
            if (w >= 2800) {
                /* Ignore oversized Retina fullscreen default (e.g. 3584x2240) so 4 GB 5300M stays at 2304x1280. */
                has_custom_res = 0;
            } else {
                has_custom_res = (val_len > 0 && !port_eq_nocase(val, val_len, "native")) ? 1 : 0;
            }
        }
    }
    fclose(f);
    return has_res_scale || has_custom_res;
}

static int port_env_missing_or_empty(const char *name)
{
    const char *v = getenv(name);
    return v == 0 || v[0] == 0;
}

static void port_setenv_default(const char *name, const char *value)
{
    if (name == 0 || value == 0 || value[0] == 0)
        return;
    const char *cur = getenv(name);
    if (cur != 0) {
        if (cur[0] != 0)
            return;
        (void)unsetenv(name);
    }
    (void)setenv(name, value, 0);
}

static int port_derive_sidecar_h3msl(const char *pack_path, char *out, size_t cap)
{
    if (pack_path == 0 || pack_path[0] == 0 || cap == 0)
        return 0;
    const char *slash = strrchr(pack_path, '/');
    const char *dot = strrchr(pack_path, '.');
    int n = 0;
    if (dot != 0 && (slash == 0 || dot > slash)) {
        const size_t stem_len = (size_t)(dot - pack_path);
        if (stem_len >= cap)
            return 0;
        n = snprintf(out, cap, "%.*s.h3msl", (int)stem_len, pack_path);
    } else {
        n = snprintf(out, cap, "%s.h3msl", pack_path);
    }
    return n > 0 && (size_t)n < cap;
}

static void port_probe_shader_pack_env(const char *env_name,
                                       const char *unified_rel,
                                       const char *home_rel,
                                       const char *fallback_rel,
                                       const char *home,
                                       int has_home)
{
    if (port_file_exists_reg(unified_rel)) {
        port_setenv_default(env_name, unified_rel);
        return;
    }
    if (has_home) {
        char home_path[PATH_MAX];
        const int n = snprintf(home_path, sizeof(home_path), "%s/%s", home, home_rel);
        if (n > 0 && (size_t)n < sizeof(home_path) && port_file_exists_reg(home_path)) {
            port_setenv_default(env_name, home_path);
            return;
        }
    }
    if (port_file_exists_reg(fallback_rel))
        port_setenv_default(env_name, fallback_rel);
}

// Populate HALO3_DISC, HALO3_SHADER_PACK, and HALO3_SHADER_PACK_MSL defaults via setenv(..., 0)
// when unset/empty. When HALO3_SHADER_PACK is explicitly set by the caller and HALO3_SHADER_PACK_MSL
// is not, only pair a matching side-by-side <pack_without_ext>.h3msl so we never mix packs.
static void port_auto_discover_env(void)
{
    const char *home = getenv("HOME");
    const int has_home = (home != 0 && home[0] != 0);

    if (port_env_missing_or_empty("HALO3_DISC")) {
        if (port_file_exists_reg("./local/disc/default.xex")) {
            port_setenv_default("HALO3_DISC", "./local/disc");
        } else if (has_home) {
            char disc_dir[PATH_MAX];
            char disc_xex[PATH_MAX];
            const int nd = snprintf(disc_dir, sizeof(disc_dir),
                                    "%s/Library/Application Support/halo3/disc", home);
            const int nx = snprintf(disc_xex, sizeof(disc_xex),
                                    "%s/Library/Application Support/halo3/disc/default.xex", home);
            if (nd > 0 && (size_t)nd < sizeof(disc_dir) &&
                nx > 0 && (size_t)nx < sizeof(disc_xex) &&
                port_file_exists_reg(disc_xex)) {
                port_setenv_default("HALO3_DISC", disc_dir);
            }
        }
    }

    const int pack_was_explicit = !port_env_missing_or_empty("HALO3_SHADER_PACK");
    if (!pack_was_explicit) {
        port_probe_shader_pack_env("HALO3_SHADER_PACK",
                                   "./build/shader-sweep-all/halo3_shaders.pack",
                                   "Library/Application Support/halo3/shaders/halo3_shaders.pack",
                                   "./build/shader-sweep/mainmenu.pack",
                                   home, has_home);
    }

    if (port_env_missing_or_empty("HALO3_SHADER_PACK_MSL")) {
        const char *pack_path = getenv("HALO3_SHADER_PACK");
        char sidecar[PATH_MAX];
        if (pack_path != 0 && pack_path[0] != 0 &&
            port_derive_sidecar_h3msl(pack_path, sidecar, sizeof(sidecar)) &&
            port_file_exists_reg(sidecar)) {
            port_setenv_default("HALO3_SHADER_PACK_MSL", sidecar);
        } else if (!pack_was_explicit) {
            port_probe_shader_pack_env("HALO3_SHADER_PACK_MSL",
                                       "./build/shader-sweep-all/halo3_shaders.h3msl",
                                       "Library/Application Support/halo3/shaders/halo3_shaders.h3msl",
                                       "./build/shader-sweep/mainmenu.h3msl",
                                       home, has_home);
        }
    }

    const char *cache_env = getenv("HALO3_PIPELINE_CACHE");
    const int cache_on = (cache_env == 0 || strcmp(cache_env, "0") != 0);
    if (cache_on && port_env_missing_or_empty("HALO3_METAL_ARCHIVE") &&
        port_env_missing_or_empty("HALO3_METAL_ARCHIVE_SEED")) {
        char exe_dir[PATH_MAX];
        char seed_path[PATH_MAX];
        if (port_executable_dir(exe_dir, sizeof(exe_dir))) {
            const int n = snprintf(seed_path, sizeof(seed_path),
                                   "%s/../Resources/shaders/metal_pso.metallib", exe_dir);
            if (n > 0 && (size_t)n < sizeof(seed_path) && port_file_exists_reg(seed_path))
                port_setenv_default("HALO3_METAL_ARCHIVE_SEED", seed_path);
        }
    }
}

// Before the game's static constructors: the crash handler first, so poisoned data faults are reported by name;
// then auto-discover HALO3_DISC / HALO3_SHADER_PACK / HALO3_SHADER_PACK_MSL defaults (preserving explicit env);
// then default HALO3_RES_SCALE=2 (2304x1280, ~1440p) when neither env nor an existing halo3.ini sets res_scale
// or a custom resolution, avoiding Xbox 640p pixelation while preserving port_config_init() precedence (where
// env overrides halo3.ini, and halo3.ini overrides compiled fallbacks). On a first-boot interactive launch with
// no halo3.ini yet, let port_config_init() run first_display_defaults() first, falling back to 2x if needed.
// In headless/windowless runs, disable SDL3 signal handlers before any subsystem (e.g. audio) initializes SDL events,
// so SIGTERM/SIGINT terminate the process instead of queueing an undrained SDL_EVENT_QUIT.
__attribute__((constructor(101))) static void port_early_initialize(void)
{
    port_install_crash_handler();
    port_protect_poisoned_data();
    port_auto_discover_env();

    port_setenv_default("HALO3_VSYNC", "0");
    port_setenv_default("HALO3_FPS", "0");
    port_setenv_default("HALO3_PIPELINE_ASYNC", "1");
    port_setenv_default("MTL_CAPTURE_ENABLED", "1");

    if (getenv("HALO3_RES_SCALE") == 0 && getenv("HALO3_RESOLUTION") == 0) {
        char ini_path[PATH_MAX];
        int interactive = 0;
        port_resolve_ini_path(ini_path, sizeof(ini_path), &interactive);
        const int has_ini = ini_path[0] != 0 && port_file_exists_reg(ini_path);
        if (!has_ini || !port_ini_has_display_override(ini_path)) {
            (void)setenv("HALO3_RESOLUTION", "native", 0);
            (void)setenv("HALO3_RES_SCALE", "1", 0);
        }
    }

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
