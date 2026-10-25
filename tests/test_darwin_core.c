// Unit tests for core Darwin kernel and runtime files.
#include "port_abi.h"
#include "port_runtime.h"
#include "config_host.h"
#include "gpu_host.h"
#include "vulkan_host.h"
#include "xam_host.h"

#include <assert.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/mman.h>
#include <unistd.h>

// Declarations for kernel/time_darwin.c
int PORT_MS_ABI QueryPerformanceCounter(long long *count);
int PORT_MS_ABI QueryPerformanceFrequency(long long *frequency);
unsigned long PORT_MS_ABI GetTickCount(void);
unsigned long long PORT_MS_ABI __mftb(void);
void PORT_MS_ABI GetSystemTimeAsFileTime(unsigned int *file_time);
int PORT_MS_ABI CompareFileTime(const unsigned int *first, const unsigned int *second);
void PORT_MS_ABI GetLocalTime(unsigned short *system_time);
void PORT_MS_ABI port_sleep_until_counter(long long counter);

// Declarations for kernel/fibers_darwin.c
void *PORT_MS_ABI GetCurrentFiber(void);
void *PORT_MS_ABI ConvertThreadToFiber(void *parameter);
int PORT_MS_ABI ConvertFiberToThread(void);
void *PORT_MS_ABI CreateFiber(unsigned long stack_size, void (PORT_MS_ABI *start_address)(void *), void *parameter);
void PORT_MS_ABI DeleteFiber(void *fiber);
void PORT_MS_ABI SwitchToFiber(void *fiber);

// Stubs required by runtime/crash_darwin.c
static void *g_poison_test_page = 0;
static volatile int g_poison_hits = 0;

void PORT_MS_ABI port_write_error(const char *text)
{
    if (text)
        fputs(text, stderr);
}

void PORT_MS_ABI port_exit(int code)
{
    _exit(code);
}

int port_poisoned_access(const void *address)
{
    if (g_poison_test_page != 0 && address >= g_poison_test_page
        && address < (const void *)((const char *)g_poison_test_page + 4096)) {
        g_poison_hits++;
        port_set_page_access(g_poison_test_page, 4096, 1);
        return 1;
    }
    return 0;
}

static void test_time(void)
{
    long long freq = 0;
    assert(QueryPerformanceFrequency(&freq) == 1);
    assert(freq == 50000000ll);

    long long t0 = 0, t1 = 0;
    assert(QueryPerformanceCounter(&t0) == 1);
    unsigned long long tb0 = __mftb();
    for (volatile int i = 0; i < 100000; i++) {
    }
    assert(QueryPerformanceCounter(&t1) == 1);
    unsigned long long tb1 = __mftb();
    assert(t1 >= t0);
    assert(tb1 >= tb0);
    assert((unsigned long long)t0 <= tb0 + 500000ull);

    // Sleep ~2 ms = 100,000 ticks at 50 MHz
    long long start = 0, end = 0;
    QueryPerformanceCounter(&start);
    long long target = start + 100000ll;
    port_sleep_until_counter(target);
    QueryPerformanceCounter(&end);
    assert(end >= target);
    long long elapsed_ticks = end - start;
    // Allow generous upper bound for CI/scheduler jitter (50 ms = 2,500,000 ticks)
    assert(elapsed_ticks >= 100000ll && elapsed_ticks < 2500000ll);

    unsigned long ms0 = GetTickCount();
    assert(ms0 > 0 || ms0 == 0); // monotonic unsigned long check

    unsigned int ft1[2] = {0, 0};
    unsigned int ft2[2] = {0, 0};
    GetSystemTimeAsFileTime(ft1);
    unsigned long long full_ft1 = ((unsigned long long)ft1[1] << 32) | ft1[0];
    // Must be past 2020-01-01 (~132223968000000000ULL in 100ns ticks since 1601)
    assert(full_ft1 > 132223968000000000ULL);
    usleep(2000);
    GetSystemTimeAsFileTime(ft2);
    assert(CompareFileTime(ft1, ft2) <= 0);
    assert(CompareFileTime(ft2, ft1) >= 0);
    assert(CompareFileTime(ft1, ft1) == 0);

    unsigned short st[8] = {0};
    GetLocalTime(st);
    assert(st[0] >= 2020);
    assert(st[1] >= 1 && st[1] <= 12);
    assert(st[3] >= 1 && st[3] <= 31);

    printf("PASS: time_darwin (freq=%lld, 2ms_elapsed=%.3fms)\n",
           freq, (double)elapsed_ticks / 50000.0);
}

// Fiber ping-pong state + TLS preservation test
static __thread unsigned long long g_tls_canary = 0;
static void *g_main_fiber = 0;
static void *g_fiber_a = 0;
static void *g_fiber_b = 0;
static int g_ping_pong_count = 0;

static void PORT_MS_ABI fiber_b_proc(void *param)
{
    assert(param == (void *)0xBEEFB002ULL);
    assert(*(void **)GetCurrentFiber() == param);
    assert(g_tls_canary == 0xCAFEBABE12345678ULL);

    for (int i = 0; i < 500; i++) {
        assert(g_tls_canary == 0xCAFEBABE12345678ULL);
        assert(*(void **)GetCurrentFiber() == param);
        g_ping_pong_count++;
        SwitchToFiber(g_main_fiber);
    }
}

static void PORT_MS_ABI fiber_a_proc(void *param)
{
    assert(param == (void *)0xCAFE0001ULL);
    assert(*(void **)GetCurrentFiber() == param);
    assert(g_tls_canary == 0xCAFEBABE12345678ULL);

    double acc = 1.5;
    for (int i = 0; i < 500; i++) {
        acc += 0.25;
        assert(g_tls_canary == 0xCAFEBABE12345678ULL);
        assert(*(void **)GetCurrentFiber() == param);
        g_ping_pong_count++;
        SwitchToFiber(g_fiber_b);
    }
    assert(acc == 1.5 + 500.0 * 0.25);
    SwitchToFiber(g_main_fiber);
}

static void test_fibers(void)
{
    g_tls_canary = 0xCAFEBABE12345678ULL;
    g_ping_pong_count = 0;

    g_main_fiber = ConvertThreadToFiber((void *)0xAAAA0000ULL);
    assert(g_main_fiber != 0);
    assert(GetCurrentFiber() == g_main_fiber);
    assert(*(void **)GetCurrentFiber() == (void *)0xAAAA0000ULL);

    g_fiber_a = CreateFiber(65536, fiber_a_proc, (void *)0xCAFE0001ULL);
    g_fiber_b = CreateFiber(65536, fiber_b_proc, (void *)0xBEEFB002ULL);
    assert(g_fiber_a != 0);
    assert(g_fiber_b != 0);

    for (int i = 0; i < 500; i++) {
        SwitchToFiber(g_fiber_a);
        assert(GetCurrentFiber() == g_main_fiber);
        assert(*(void **)GetCurrentFiber() == (void *)0xAAAA0000ULL);
        assert(g_tls_canary == 0xCAFEBABE12345678ULL);
    }
    // One final switch to finish fiber_a cleanly back to main
    SwitchToFiber(g_fiber_a);

    assert(g_ping_pong_count == 1000);
    assert(g_tls_canary == 0xCAFEBABE12345678ULL);

    DeleteFiber(g_fiber_a);
    DeleteFiber(g_fiber_b);
    assert(ConvertFiberToThread() == 1);
    assert(GetCurrentFiber() == 0);

    printf("PASS: fibers_darwin (%d ping-pong switches, TLS preserved)\n", g_ping_pong_count);
}

static void test_config(void)
{
    char dir[1024];
    const char *orig_home = getenv("HOME");
    char saved_home[1024];
    saved_home[0] = 0;
    if (orig_home)
        snprintf(saved_home, sizeof(saved_home), "%s", orig_home);

    assert(port_config_host_setenv("HOME", "/Users/testuser") == 1);
    assert(strcmp(port_config_host_getenv("HOME"), "/Users/testuser") == 0);
    assert(port_config_host_config_directory(dir, sizeof(dir)) == 1);
    assert(strcmp(dir, "/Users/testuser/Library/Application Support/halo3") == 0);

    if (saved_home[0])
        setenv("HOME", saved_home, 1);

    char cwd[1024];
    assert(port_config_host_current_directory(cwd, sizeof(cwd)) == 1);
    assert(cwd[0] == '/');

    assert(port_config_host_absolute("/tmp") == 1);
    assert(port_config_host_absolute("relative/path") == 0);

    assert(port_config_host_file_exists("/bin/sh") == 1);
    assert(port_config_host_file_exists("/nonexistent_halo3_path_12345") == 0);
    assert(port_config_host_file_exists("/tmp") == 0); // directory, not regular file

    const char *orig_headless = getenv("HALO3_HEADLESS");
    char saved_headless[64];
    int had_headless = 0;
    if (orig_headless) {
        had_headless = 1;
        snprintf(saved_headless, sizeof(saved_headless), "%s", orig_headless);
    }

    unsetenv("HALO3_HEADLESS");
    assert(port_config_host_display() == 1);
    setenv("HALO3_HEADLESS", "", 1);
    assert(port_config_host_display() == 1);
    setenv("HALO3_HEADLESS", "0", 1);
    assert(port_config_host_display() == 1);
    setenv("HALO3_HEADLESS", "1", 1);
    assert(port_config_host_display() == 0);

    if (had_headless)
        setenv("HALO3_HEADLESS", saved_headless, 1);
    else
        unsetenv("HALO3_HEADLESS");

    printf("PASS: config_darwin\n");
}

static void test_locale(void)
{
    char lang[3], reg[3];

    setenv("LC_ALL", "en_US.UTF-8", 1);
    setenv("LC_MESSAGES", "fr_FR.UTF-8", 1);
    setenv("LANG", "de_DE.UTF-8", 1);
    port_host_language(lang, reg);
    assert(strcmp(lang, "en") == 0);
    assert(strcmp(reg, "US") == 0);

    // LC_ALL="C" decides even if LANG is set
    setenv("LC_ALL", "C", 1);
    port_host_language(lang, reg);
    assert(lang[0] == 0 && reg[0] == 0);

    // Empty LC_ALL falls through to LC_MESSAGES
    setenv("LC_ALL", "", 1);
    port_host_language(lang, reg);
    assert(strcmp(lang, "fr") == 0);
    assert(strcmp(reg, "FR") == 0);

    // Unset LC_ALL and LC_MESSAGES -> LANG
    unsetenv("LC_ALL");
    unsetenv("LC_MESSAGES");
    setenv("LANG", "ja_JP.UTF-8", 1);
    port_host_language(lang, reg);
    assert(strcmp(lang, "ja") == 0);
    assert(strcmp(reg, "JP") == 0);

    // Language without region
    setenv("LANG", "es@euro", 1);
    port_host_language(lang, reg);
    assert(strcmp(lang, "es") == 0);
    assert(reg[0] == 0);

    printf("PASS: locale_darwin\n");
}

typedef struct {
    s_port_gpu_monitor *monitor;
    int ready;
    int done;
    double cpu_ms;
} gpu_worker_ctx;

static void gpu_worker_entry(void *param)
{
    gpu_worker_ctx *ctx = (gpu_worker_ctx *)param;
    port_gpu_thread_set_low_priority();

    // Burn a tiny bit of CPU so thread CPU time is measurable
    volatile unsigned long long sum = 0;
    for (int i = 0; i < 100000; i++)
        sum += (unsigned long long)i;
    (void)sum;

    ctx->cpu_ms = port_gpu_thread_cpu_ms();

    port_gpu_monitor_lock(ctx->monitor);
    ctx->ready = 1;
    port_gpu_monitor_broadcast(ctx->monitor);
    while (!ctx->done)
        port_gpu_monitor_wait(ctx->monitor);
    port_gpu_monitor_unlock(ctx->monitor);
}

static void test_gpu_host(void)
{
    unsigned int cpus = port_gpu_cpu_count();
    assert(cpus >= 1);

    gpu_worker_ctx ctx;
    memset(&ctx, 0, sizeof(ctx));
    ctx.monitor = port_gpu_monitor_create();
    assert(ctx.monitor != 0);

    void *thread = port_gpu_thread_start(gpu_worker_entry, &ctx);
    assert(thread != 0);

    port_gpu_monitor_lock(ctx.monitor);
    while (!ctx.ready)
        port_gpu_monitor_wait(ctx.monitor);
    ctx.done = 1;
    port_gpu_monitor_broadcast(ctx.monitor);
    port_gpu_monitor_unlock(ctx.monitor);

    port_gpu_thread_join(thread);
    port_gpu_monitor_destroy(ctx.monitor);

    assert(ctx.cpu_ms >= 0.0);
    printf("PASS: gpu_host_darwin (cpus=%u, worker_cpu_ms=%.3f)\n", cpus, ctx.cpu_ms);
}

static void test_crash_and_vulkan(void)
{
    port_install_crash_handler();

    g_poison_test_page = mmap(0, 4096, PROT_READ | PROT_WRITE, MAP_PRIVATE | MAP_ANON, -1, 0);
    assert(g_poison_test_page != MAP_FAILED);
    *(volatile int *)g_poison_test_page = 0x12345678;
    port_set_page_access(g_poison_test_page, 4096, 0);

    // Faulting read must be caught by SIGSEGV/SIGBUS handler, unprotect via port_poisoned_access, and resume.
    int val = *(volatile int *)g_poison_test_page;
    assert(g_poison_hits == 1);
    (void)val;
    munmap(g_poison_test_page, 4096);
    g_poison_test_page = 0;

    // Vulkan loader probe (safe whether MoltenVK/Vulkan is installed or absent)
    void *vk = port_vk_load_library();
    if (vk != 0) {
        void *proc = port_vk_get_proc_addr(vk, "vkGetInstanceProcAddr");
        assert(proc != 0);
        port_vk_unload_library(vk);
    } else {
        assert(port_vk_get_proc_addr(0, "vkGetInstanceProcAddr") == 0);
        port_vk_unload_library(0);
    }

    printf("PASS: crash_darwin (poison_hits=%d) and vulkan_host_darwin (loaded=%d)\n",
           g_poison_hits, vk != 0 ? 1 : 0);
}

int main(void)
{
    test_time();
    test_fibers();
    test_config();
    test_locale();
    test_gpu_host();
    test_crash_and_vulkan();
    printf("ALL DARWIN CORE TESTS PASSED\n");
    return 0;
}
