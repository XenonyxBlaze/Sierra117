// port/sdk/xhv (Darwin host): voice runtime host services (xhv_host.h).
#include "xhv_host.h"
#include "../runtime/port_config.h"
#include "../runtime/port_runtime.h"

#include <errno.h>
#include <pthread.h>
#include <stdlib.h>
#include <time.h>

const char *xhv_host_getenv(const char *name)
{
    return getenv(name);
}

void xhv_host_log(const char *text)
{
    port_write_error(text);
}

unsigned xhv_host_mic_device(char *out, unsigned capacity)
{
    return (unsigned)port_config_mic_device(out, (unsigned long)capacity);
}

unsigned xhv_host_time_ms(void)
{
    struct timespec t;
    clock_gettime(CLOCK_MONOTONIC, &t);
    return (unsigned)((unsigned long long)t.tv_sec * 1000ull + (unsigned long long)t.tv_nsec / 1000000ull);
}

void xhv_host_sleep_ms(unsigned milliseconds)
{
    struct timespec t = {(time_t)(milliseconds / 1000u), (long)(milliseconds % 1000u) * 1000000L};
    while (nanosleep(&t, &t) != 0 && errno == EINTR)
        ;
}

static pthread_t g_thread;
static void (*g_thread_main)(void);

static void *thread_entry(void *parameter)
{
    (void)parameter;
    g_thread_main();
    return 0;
}

int xhv_host_thread_start(void (*main_fn)(void))
{
    g_thread_main = main_fn;
    return pthread_create(&g_thread, 0, thread_entry, 0) == 0;
}

void xhv_host_thread_join(void)
{
    pthread_join(g_thread, 0);
}

unsigned xhv_host_capture_devices(xhv_capture_device *out, unsigned capacity)
{
    (void)out;
    (void)capacity;
    return 0;
}

int xhv_host_capture_open(const char *device_id, const char **backend)
{
    (void)device_id;
    (void)backend;
    return 0;
}

int xhv_host_capture_read(short *pcm, unsigned samples)
{
    (void)pcm;
    (void)samples;
    return -1;
}

void xhv_host_capture_close(void)
{
}
