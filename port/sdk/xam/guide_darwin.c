// port/sdk/xam (Darwin host): guide host window/thread shim (guide_host.h).
#include "guide_host.h"

#include <pthread.h>
#include <stdlib.h>

int guide_host_show(unsigned long session)
{
    (void)session;
    return 0;
}

void guide_host_wake(void)
{
}

int guide_host_x11_key(unsigned long keysym, unsigned int state, const char *typed, int typed_count,
                       unsigned long *character)
{
    (void)keysym;
    (void)state;
    (void)typed;
    (void)typed_count;
    if (character != 0)
        *character = 0;
    return -1;
}

typedef struct {
    void (*entry)(void *argument);
    void *argument;
} guide_thread_start;

static void *guide_thread_main(void *start_argument)
{
    guide_thread_start start = *(guide_thread_start *)start_argument;
    free(start_argument);
    start.entry(start.argument);
    return 0;
}

int guide_host_thread_start(void (*entry)(void *argument), void *argument)
{
    guide_thread_start *start = (guide_thread_start *)malloc(sizeof(*start));
    if (start == 0)
        return 0;
    start->entry = entry;
    start->argument = argument;
    pthread_attr_t attributes;
    pthread_t thread;
    pthread_attr_init(&attributes);
    pthread_attr_setdetachstate(&attributes, PTHREAD_CREATE_DETACHED);
    const int started = pthread_create(&thread, &attributes, guide_thread_main, start) == 0;
    pthread_attr_destroy(&attributes);
    if (!started)
        free(start);
    return started;
}
