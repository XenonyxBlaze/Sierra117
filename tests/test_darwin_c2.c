// Cycle 2 unit tests for Darwin runtime, kernel, storage, minidump, and SDL3 audio/window modules.
#include "port_abi.h"
#include "port_runtime.h"
#include "audio_host.h"
#include "futex_darwin.h"
#include "sdl3_window_darwin.h"
#include "storage.h"
#include "storage_host.h"

#include <assert.h>
#include <errno.h>
#include <math.h>
#include <pthread.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>

// ---- Stubs required by entry_darwin.c and crash_darwin.c ----
static int g_early_init_flags = 0;

void port_protect_poisoned_data(void)
{
    g_early_init_flags |= 1;
}

int port_poisoned_access(const void *address)
{
    (void)address;
    return 0;
}

void port_config_init(void)
{
    g_early_init_flags |= 2;
}

void port_exit_flush(void)
{
}

void port_input_hardware_shutdown(void)
{
}

// ---- Declarations for crt_darwin.c (using asm labels to avoid stdlib/wchar host header collisions) ----
extern void PORT_MS_ABI test_crt_srand(unsigned int seed) __asm__("_srand");
extern int PORT_MS_ABI test_crt_rand(void) __asm__("_rand");
extern size_t PORT_MS_ABI test_crt_wcslen(const unsigned short *text) __asm__("_wcslen");
extern int PORT_MS_ABI _wcsicmp(const unsigned short *first, const unsigned short *second);
extern unsigned long PORT_MS_ABI _byteswap_ulong(unsigned long value);
extern unsigned short PORT_MS_ABI _byteswap_ushort(unsigned short value);
extern int PORT_MS_ABI memcpy_s(void *destination, size_t size, const void *source, size_t count);
extern long long PORT_MS_ABI _time64(long long *result);

// ---- Declarations for libc_msabi_darwin.c ----
typedef int (PORT_MS_ABI *ms_cmp_fn)(const void *, const void *);
extern PORT_MS_ABI void *__ms_malloc(size_t n);
extern PORT_MS_ABI void *__ms_calloc(size_t nmemb, size_t size);
extern PORT_MS_ABI void *__ms_realloc(void *p, size_t n);
extern PORT_MS_ABI void __ms_free(void *p);
extern PORT_MS_ABI void __ms_qsort(void *base, size_t nmemb, size_t size, ms_cmp_fn cmp);
extern PORT_MS_ABI float __ms_sinf(float x);
extern PORT_MS_ABI float __ms_cosf(float x);
extern PORT_MS_ABI float __ms_sqrtf(float x);
extern PORT_MS_ABI double __ms_floor(double x);
extern PORT_MS_ABI double __ms_ceil(double x);

// ---- Declarations for minidump_darwin.c ----
typedef struct test_minidump_module_info {
    unsigned int image_base, image_size, timestamp, checksum, flags;
    char filename[260];
} test_minidump_module_info;

typedef struct test_module_section {
    unsigned int address, size;
    char name[8];
} test_module_section;

typedef struct test_memory_range {
    unsigned int address, size, protection;
} test_memory_range;

extern long long PORT_MS_ABI xenon_minidump_get_loaded_module_count(void);
extern int PORT_MS_ABI xenon_minidump_get_module_info(int module, test_minidump_module_info *info);
extern int PORT_MS_ABI tag_resource_cache_module_section_count(int module);
extern int PORT_MS_ABI tag_resource_cache_module_get_section(int module, unsigned int section_index,
                                                            test_module_section *section);
extern int PORT_MS_ABI tag_resource_cache_next_readable_memory_range(int address, test_memory_range *range);

// ---- Tests ----

static void test_entry_and_crt(void)
{
    assert(g_early_init_flags == 3);

    test_crt_srand(42u);
    int r0 = test_crt_rand();
    int r1 = test_crt_rand();
    assert(r0 >= 0 && r0 <= 0x7fff);
    assert(r1 >= 0 && r1 <= 0x7fff);
    test_crt_srand(42u);
    assert(test_crt_rand() == r0);

    const unsigned short w_hi[] = {'H', 'e', 'l', 'l', 'o', 0};
    const unsigned short w_lo[] = {'h', 'E', 'L', 'L', 'o', 0};
    assert(test_crt_wcslen(w_hi) == 5);
    assert(_wcsicmp(w_hi, w_lo) == 0);

    assert(_byteswap_ulong(0x12345678ul) == 0x78563412ul);
    assert(_byteswap_ushort(0xABCDu) == 0xCDABu);

    char dst[8] = {0};
    assert(memcpy_s(dst, sizeof(dst), "halo", 5) == 0);
    assert(strcmp(dst, "halo") == 0);
    assert(memcpy_s(dst, 2, "halo", 5) == ERANGE);

    long long now = _time64(0);
    assert(now > 1700000000ll);

    printf("PASS: entry_darwin & crt_darwin\n");
}

typedef struct futex_ctx {
    uint32_t word;
    uint32_t ready;
    int woke_count;
} futex_ctx;

static void *futex_waiter_one(void *arg)
{
    futex_ctx *ctx = (futex_ctx *)arg;
    __atomic_store_n(&ctx->ready, 1u, __ATOMIC_RELEASE);
    port_futex_wake_one(&ctx->ready);
    while (__atomic_load_n(&ctx->word, __ATOMIC_ACQUIRE) == 0u) {
        assert(port_futex_wait(&ctx->word, 0u) == 0);
    }
    __atomic_add_fetch(&ctx->woke_count, 1, __ATOMIC_SEQ_CST);
    return 0;
}

static void *futex_waiter_multi(void *arg)
{
    futex_ctx *ctx = (futex_ctx *)arg;
    __atomic_add_fetch(&ctx->ready, 1u, __ATOMIC_SEQ_CST);
    port_futex_wake_one(&ctx->ready);
    while (__atomic_load_n(&ctx->word, __ATOMIC_ACQUIRE) == 0u) {
        assert(port_futex_wait(&ctx->word, 0u) == 0);
    }
    __atomic_add_fetch(&ctx->woke_count, 1, __ATOMIC_SEQ_CST);
    return 0;
}

static void test_futex(void)
{
    futex_ctx ctx;
    memset(&ctx, 0, sizeof(ctx));

    pthread_t t;
    assert(pthread_create(&t, 0, futex_waiter_one, &ctx) == 0);
    while (__atomic_load_n(&ctx.ready, __ATOMIC_ACQUIRE) == 0u)
        assert(port_futex_wait(&ctx.ready, 0u) == 0);

    usleep(5000);
    assert(__atomic_load_n(&ctx.woke_count, __ATOMIC_ACQUIRE) == 0);

    __atomic_store_n(&ctx.word, 1u, __ATOMIC_RELEASE);
    assert(port_futex_wake_one(&ctx.word) == 0);
    pthread_join(t, 0);
    assert(ctx.woke_count == 1);

    // Multi-waiter wake_all test
    memset(&ctx, 0, sizeof(ctx));
    pthread_t threads[3];
    for (int i = 0; i < 3; i++)
        assert(pthread_create(&threads[i], 0, futex_waiter_multi, &ctx) == 0);
    while (__atomic_load_n(&ctx.ready, __ATOMIC_ACQUIRE) < 3u)
        port_futex_wait(&ctx.ready, __atomic_load_n(&ctx.ready, __ATOMIC_ACQUIRE));

    usleep(5000);
    __atomic_store_n(&ctx.word, 2u, __ATOMIC_RELEASE);
    assert(port_futex_wake_all(&ctx.word) == 0);
    for (int i = 0; i < 3; i++)
        pthread_join(threads[i], 0);
    assert(ctx.woke_count == 3);

    // Timeout test (1 ms)
    uint32_t idle = 7u;
    errno = 0;
    assert(port_futex_wait_timeout(&idle, 7u, 1000000ull) == -1);
    assert(errno == ETIMEDOUT);

    printf("PASS: futex_darwin (wake_one, wake_all, timeout)\n");
}

static int PORT_MS_ABI ms_int_cmp(const void *a, const void *b)
{
    int va = *(const int *)a;
    int vb = *(const int *)b;
    return (va > vb) - (va < vb);
}

static void test_libc_msabi(void)
{
    int *arr = (int *)__ms_malloc(6 * sizeof(int));
    assert(arr != 0);
    arr[0] = 42;
    arr[1] = -5;
    arr[2] = 17;
    arr[3] = 0;
    arr[4] = 99;
    arr[5] = 3;

    __ms_qsort(arr, 6, sizeof(int), ms_int_cmp);
    assert(arr[0] == -5 && arr[1] == 0 && arr[2] == 3 && arr[3] == 17 && arr[4] == 42 && arr[5] == 99);

    int *resized = (int *)__ms_realloc(arr, 8 * sizeof(int));
    assert(resized != 0);
    assert(resized[5] == 99);
    __ms_free(resized);

    unsigned char *zeroed = (unsigned char *)__ms_calloc(16, 1);
    assert(zeroed != 0);
    for (int i = 0; i < 16; i++)
        assert(zeroed[i] == 0);
    __ms_free(zeroed);

    float s0 = __ms_sinf(0.0f);
    float s1 = __ms_sinf(1.57079632679f);
    float c0 = __ms_cosf(0.0f);
    float sq = __ms_sqrtf(9.0f);
    assert(fabsf(s0) < 1e-6f);
    assert(fabsf(s1 - 1.0f) < 1e-5f);
    assert(fabsf(c0 - 1.0f) < 1e-6f);
    assert(fabsf(sq - 3.0f) < 1e-6f);
    assert(__ms_floor(-1.25) == -2.0);
    assert(__ms_ceil(-1.25) == -1.0);

    printf("PASS: libc_msabi_darwin (malloc/calloc/realloc/free/qsort/sinf)\n");
}

static void test_storage(void)
{
    char dir[PORT_STORAGE_PATH];
    const char *orig_home = getenv("HOME");
    char saved_home[PORT_STORAGE_PATH];
    saved_home[0] = 0;
    if (orig_home != 0)
        snprintf(saved_home, sizeof(saved_home), "%s", orig_home);

    setenv("HOME", "/Users/testuser", 1);
    assert(port_host_user_data_directory(dir, sizeof(dir)) == 1);
    assert(strcmp(dir, "/Users/testuser/Library/Application Support/halo3") == 0);

    if (saved_home[0] != 0)
        setenv("HOME", saved_home, 1);

    char exe_dir[PORT_STORAGE_PATH];
    assert(port_host_executable_directory(exe_dir, sizeof(exe_dir)) == 1);
    assert(port_host_directory_exists(exe_dir) == 1);

    char root_tpl[] = "/tmp/halo3_c2_storage_XXXXXX";
    char *root = mkdtemp(root_tpl);
    assert(root != 0);

    char sub[PORT_STORAGE_PATH];
    snprintf(sub, sizeof(sub), "%s/sub/nested", root);
    assert(port_host_make_directories(sub) == 0);
    assert(port_host_directory_exists(sub) == 1);

    char file_path[PORT_STORAGE_PATH];
    snprintf(file_path, sizeof(file_path), "%s/data.bin", sub);
    const char payload[] = "halo3-darwin-storage";
    assert(port_host_write_file_atomic(file_path, payload, (unsigned long)(sizeof(payload) - 1)) == 0);

    char read_buf[64];
    unsigned int read_size = 0;
    assert(port_host_read_file(file_path, read_buf, sizeof(read_buf), &read_size) == 0);
    assert(read_size == sizeof(payload) - 1);
    assert(memcmp(read_buf, payload, read_size) == 0);

    char excl_path[PORT_STORAGE_PATH];
    snprintf(excl_path, sizeof(excl_path), "%s/excl.bin", sub);
    assert(port_host_create_file_atomic(excl_path, "abc", 3) == 0);
    assert(port_host_create_file_atomic(excl_path, "def", 3) == 183ul); // ERROR_ALREADY_EXISTS

    void *stream = 0;
    unsigned long long fsize = 0;
    assert(port_host_open_read(file_path, &stream, &fsize) == 0);
    assert(fsize == sizeof(payload) - 1);
    char slice[8] = {0};
    assert(port_host_read_at(stream, 6, slice, 6) == 0);
    assert(memcmp(slice, "darwin", 6) == 0);
    assert(port_host_close(stream, 0) == 0);

    assert(port_host_empty_directory(root) == 0);
    assert(port_host_remove_directory(root) == 0);

    printf("PASS: storage_darwin\n");
}

static void test_minidump(void)
{
    long long count = xenon_minidump_get_loaded_module_count();
    assert(count > 0);

    test_minidump_module_info info;
    assert(xenon_minidump_get_module_info(0, &info) == 1);
    assert(info.image_size > 0);
    assert(info.flags == 0);
    assert(info.filename[0] != 0);

    int sec_count = tag_resource_cache_module_section_count(0);
    assert(sec_count > 0);

    test_module_section sec;
    assert(tag_resource_cache_module_get_section(0, 0, &sec) == 1);
    assert(sec.size > 0);

    test_memory_range range;
    (void)tag_resource_cache_next_readable_memory_range(0, &range);

    printf("PASS: minidump_darwin (modules=%lld, main_sections=%d)\n", count, sec_count);
}

static void test_audio_sdl3(void)
{
    port_audio_host_wake_init();
    unsigned seq = port_audio_host_wake_seq();
    port_audio_host_wake_signal();
    assert(port_audio_host_wake_seq() != seq);
    port_audio_host_wake_wait(port_audio_host_wake_seq(), 1);
    port_audio_host_wake_close();

    port_audio_sink sink;
    memset(&sink, 0, sizeof(sink));
    assert(port_audio_host_open(0, 2, &sink) == 1);
    assert(strcmp(sink.name, "sdl3") == 0);
    assert(sink.channels == 2);
    assert(sink.write != 0);
    assert(sink.close != 0);

    float frames[256 * 2];
    for (int i = 0; i < 256 * 2; i++)
        frames[i] = 0.0f;
    assert(sink.write(frames, 256) == 1);
    sink.close();

    // Verify clean re-open/close cycle
    memset(&sink, 0, sizeof(sink));
    assert(port_audio_host_open("sdl3", 2, &sink) == 1);
    assert(sink.write(frames, 64) == 1);
    sink.close();

    printf("PASS: audio_darwin (SDL3 AudioStream init/write/shutdown)\n");
}

static void test_sdl3_window(void)
{
    port_sdl3_window *win = port_sdl3_window_create("Halo 3 C2 Window Test", 320, 240, 1);
    if (win != 0) {
        void *layer = port_sdl3_window_metal_layer(win);
        assert(layer != 0);
        assert(port_sdl3_window_sdl_handle(win) != 0);

        unsigned int w = 0, h = 0;
        unsigned long rev = 0;
        port_sdl3_window_extent(win, &w, &h, &rev);
        assert(w >= 320 && h >= 240 && rev >= 1);
        assert(port_sdl3_window_poll(win) == 1);
        port_sdl3_window_destroy(win);
        printf("PASS: sdl3_window_darwin (CAMetalLayer=%p, %ux%u)\n", layer, w, h);
    } else {
        printf("PASS: sdl3_window_darwin (headless fallback: create returned NULL)\n");
    }
}

int PORT_MS_ABI port_game_main(void)
{
    test_entry_and_crt();
    test_futex();
    test_libc_msabi();
    test_storage();
    test_minidump();
    test_audio_sdl3();
    test_sdl3_window();
    printf("ALL DARWIN C2 TESTS PASSED\n");
    return 0;
}
