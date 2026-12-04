// port/sdk/audio (Darwin host): SDL3 audio device backend for audio_output.c (interface: audio_host.h).
#include "../runtime/port_runtime.h"
#include "port_audio.h"
#include "audio_host.h"

#include <SDL3/SDL.h>

#include <errno.h>
#include <pthread.h>
#include <pthread/qos.h>
#include <stdlib.h>
#include <string.h>
#include <stdio.h>
#include <time.h>
#include <unistd.h>

int PORT_MS_ABI port_audio_getenv(const char *name, char *value, unsigned capacity)
{
    const char *v = getenv(name);
    if (v == 0 || capacity == 0)
        return 0;
    unsigned i = 0;
    for (; v[i] != 0 && i + 1 < capacity; i++)
        value[i] = v[i];
    value[i] = 0;
    return 1;
}

void PORT_MS_ABI port_audio_log(const char *text)
{
    port_write_error(text);
}

// ---- threads, time, files ----

static pthread_t g_drain_thread;
static void (*g_drain_main)(void);

void *PORT_MS_ABI port_audio_thread_boost(void)
{
    pthread_set_qos_class_self_np(QOS_CLASS_USER_INTERACTIVE, 0);
    return 0;
}

void PORT_MS_ABI port_audio_thread_unboost(void *token)
{
    (void)token;
}

static pthread_mutex_t g_wake_mu = PTHREAD_MUTEX_INITIALIZER;
static pthread_cond_t g_wake_cv;
static pthread_once_t g_wake_once = PTHREAD_ONCE_INIT;
static unsigned g_wake_seq;

static void wake_init_once(void)
{
    pthread_cond_init(&g_wake_cv, 0);
}

void port_audio_host_wake_init(void)
{
    pthread_once(&g_wake_once, wake_init_once);
    pthread_mutex_lock(&g_wake_mu);
    __atomic_store_n(&g_wake_seq, 0u, __ATOMIC_RELEASE);
    pthread_mutex_unlock(&g_wake_mu);
}

void port_audio_host_wake_close(void)
{
}

unsigned port_audio_host_wake_seq(void)
{
    return __atomic_load_n(&g_wake_seq, __ATOMIC_ACQUIRE);
}

void port_audio_host_wake_signal(void)
{
    pthread_once(&g_wake_once, wake_init_once);
    pthread_mutex_lock(&g_wake_mu);
    __atomic_add_fetch(&g_wake_seq, 1u, __ATOMIC_SEQ_CST);
    pthread_cond_broadcast(&g_wake_cv);
    pthread_mutex_unlock(&g_wake_mu);
}

void port_audio_host_wake_wait(unsigned seq, unsigned timeout_ms)
{
    pthread_once(&g_wake_once, wake_init_once);
    const unsigned long long deadline_us = port_audio_host_time_us() + (unsigned long long)timeout_ms * 1000ull;
    pthread_mutex_lock(&g_wake_mu);
    while (__atomic_load_n(&g_wake_seq, __ATOMIC_ACQUIRE) == seq) {
        const unsigned long long now_us = port_audio_host_time_us();
        if (now_us >= deadline_us)
            break;
        const unsigned long long rem_us = deadline_us - now_us;
        struct timespec rel = {
            (time_t)(rem_us / 1000000ull),
            (long)((rem_us % 1000000ull) * 1000ull)
        };
        if (pthread_cond_timedwait_relative_np(&g_wake_cv, &g_wake_mu, &rel) == ETIMEDOUT)
            break;
    }
    pthread_mutex_unlock(&g_wake_mu);
}

static void *drain_entry(void *parameter)
{
    (void)parameter;
    if (g_drain_main != 0)
        g_drain_main();
    return 0;
}

void port_audio_host_thread_start(void (*main)(void))
{
    g_drain_main = main;
    pthread_create(&g_drain_thread, 0, drain_entry, 0);
}

void port_audio_host_thread_join(void)
{
    pthread_join(g_drain_thread, 0);
}

void port_audio_host_sleep_us(unsigned microseconds)
{
    struct timespec t = {
        (time_t)(microseconds / 1000000u),
        (long)(microseconds % 1000000u) * 1000L
    };
    while (nanosleep(&t, &t) != 0 && errno == EINTR)
        ;
}

unsigned long long port_audio_host_time_us(void)
{
    struct timespec t;
    clock_gettime(CLOCK_MONOTONIC, &t);
    return (unsigned long long)t.tv_sec * 1000000ull + (unsigned long long)t.tv_nsec / 1000ull;
}

void *port_audio_host_file_create(const char *path)
{
    return fopen(path, "wb");
}

int port_audio_host_file_write(void *file, const void *data, unsigned bytes)
{
    return fwrite(data, 1, bytes, (FILE *)file) == bytes;
}

void port_audio_host_file_update_header(void *file, const void *header, unsigned bytes)
{
    fseek((FILE *)file, 0, SEEK_SET);
    fwrite(header, 1, bytes, (FILE *)file);
    fseek((FILE *)file, 0, SEEK_END);
    fflush((FILE *)file);
}

void port_audio_host_file_close(void *file)
{
    fclose((FILE *)file);
}

// ---- SDL3 AudioStream playback sink ----

static struct {
    SDL_AudioStream *stream;
    unsigned channels;
    int owns_sdl_audio;
} g_sdl;

static void sdl_close(void)
{
    if (g_sdl.stream != 0) {
        SDL_DestroyAudioStream(g_sdl.stream);
        g_sdl.stream = 0;
    }
    if (g_sdl.owns_sdl_audio) {
        SDL_QuitSubSystem(SDL_INIT_AUDIO);
        g_sdl.owns_sdl_audio = 0;
    }
    g_sdl.channels = 0;
}

static int sdl_write(const float *frames, unsigned count)
{
    if (g_sdl.stream == 0)
        return 0;
    if (count == 0 || frames == 0)
        return 1;

    const unsigned frame_bytes = g_sdl.channels * (unsigned)sizeof(float);
    const int target_queued_bytes = (int)(PORT_AUDIO_RATE * 60u / 1000u * frame_bytes);

    // Pace the drain thread to ~60 ms of queued audio, matching audio_linux.c.
    for (;;) {
        int queued = SDL_GetAudioStreamQueued(g_sdl.stream);
        if (queued < 0)
            return 0;
        if (queued <= target_queued_bytes)
            break;
        port_audio_host_sleep_us(2000);
    }

    const int bytes = (int)(count * frame_bytes);
    return SDL_PutAudioStreamData(g_sdl.stream, frames, bytes) ? 1 : 0;
}

static int open_sdl(unsigned channels, port_audio_sink *sink)
{
    if (channels == 0 || channels > 8 || sink == 0)
        return 0;

    if (g_sdl.stream != 0)
        sdl_close();

    if (!(SDL_WasInit(SDL_INIT_AUDIO) & SDL_INIT_AUDIO)) {
        if (!SDL_InitSubSystem(SDL_INIT_AUDIO)) {
            port_audio_log("port: audio: SDL_InitSubSystem(SDL_INIT_AUDIO) failed\n");
            return 0;
        }
        g_sdl.owns_sdl_audio = 1;
    }

    SDL_AudioSpec spec;
    memset(&spec, 0, sizeof(spec));
    spec.format = SDL_AUDIO_F32;
    spec.channels = (int)channels;
    spec.freq = (int)PORT_AUDIO_RATE;

    g_sdl.stream = SDL_OpenAudioDeviceStream(SDL_AUDIO_DEVICE_DEFAULT_PLAYBACK, &spec, 0, 0);
    if (g_sdl.stream == 0) {
        port_audio_log("port: audio: SDL_OpenAudioDeviceStream failed\n");
        sdl_close();
        return 0;
    }
    if (!SDL_ResumeAudioStreamDevice(g_sdl.stream)) {
        port_audio_log("port: audio: SDL_ResumeAudioStreamDevice failed\n");
        sdl_close();
        return 0;
    }

    g_sdl.channels = channels;
    sink->name = "sdl3";
    sink->channels = channels;
    sink->exact = 0;
    sink->write = sdl_write;
    sink->close = sdl_close;
    return 1;
}

// ---- Silent null sink (used when HALO3_HEADLESS=1 and HALO3_AUDIO != 1) ----

static unsigned long long g_null_clock_start_us;
static unsigned long long g_null_clock_frames;

static void null_close(void)
{
    g_null_clock_frames = 0;
}

static int null_write(const float *frames, unsigned count)
{
    (void)frames;
    if (count == 0)
        return 1;
    if (g_null_clock_frames == 0)
        g_null_clock_start_us = port_audio_host_time_us();
    g_null_clock_frames += count;
    const unsigned long long due = g_null_clock_start_us + g_null_clock_frames * 1000000ull / PORT_AUDIO_RATE;
    const unsigned long long now = port_audio_host_time_us();
    if (due > now)
        port_audio_host_sleep_us((unsigned)(due - now));
    return 1;
}

static int audio_headless_muted(void)
{
    const char *headless = getenv("HALO3_HEADLESS");
    if (headless == 0 || headless[0] != '1' || headless[1] != 0)
        return 0;
    const char *audio = getenv("HALO3_AUDIO");
    if (audio != 0 && audio[0] == '1' && audio[1] == 0)
        return 0;
    return 1;
}

int port_audio_host_open(const char *forced, unsigned channels, port_audio_sink *sink)
{
    if (channels == 0 || channels > 8 || sink == 0)
        return 0;
    if (audio_headless_muted()) {
        g_null_clock_frames = 0;
        sink->name = "null";
        sink->channels = channels;
        sink->exact = 0;
        sink->write = null_write;
        sink->close = null_close;
        return 1;
    }
    if (forced != 0 && strcmp(forced, "sdl") != 0 && strcmp(forced, "sdl3") != 0
        && strcmp(forced, "coreaudio") != 0) {
        port_audio_log("port: audio: unknown HALO3_AUDIO_BACKEND on Darwin; using SDL3\n");
    }
    return open_sdl(channels, sink);
}
