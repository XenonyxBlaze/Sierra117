#!/usr/bin/env bash
# Verify MS-ABI emulated TLS (-femulated-tls) end-to-end on Darwin:
#   1. Compile MS-ABI C++ TUs via tools/ms-macho-compile.sh
#   2. Compile port/sdk/runtime/emutls_darwin.c with strict Darwin host flags
#   3. Compile a 2-thread Darwin C harness and link with Apple ld
#   4. Assert each thread sees independent g_tls_a == 0 and g_tls_b == 77
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"
RELOADED_SDK="/Users/ibm/projects/halo3/halo-3-reloaded/port/sdk"
WRAPPER="$REPO_ROOT/tools/ms-macho-compile.sh"
EMUTLS_C="$REPO_ROOT/port/sdk/runtime/emutls_darwin.c"

BUILD_DIR="$(mktemp -d)"
trap 'rm -rf "$BUILD_DIR"' EXIT

cat > "$BUILD_DIR/tls_def.cpp" << 'EOF'
__declspec(thread) int g_tls_a;
EOF

cat > "$BUILD_DIR/tls_tu.cpp" << 'EOF'
extern __declspec(thread) int g_tls_a;
__declspec(thread) int g_tls_b = 77;

struct __declspec(align(32)) aligned_tls_t {
    long long v[4];
};
__declspec(thread) aligned_tls_t g_tls_aligned = {{11, 22, 33, 44}};

extern "C" {
int ms_get_a(void) { return g_tls_a; }
void ms_set_a(int v) { g_tls_a = v; }
int ms_get_b(void) { return g_tls_b; }
void ms_set_b(int v) { g_tls_b = v; }
unsigned long long ms_get_aligned_addr(void) {
    return (unsigned long long)(void *)&g_tls_aligned;
}
long long ms_get_aligned_v0(void) { return g_tls_aligned.v[0]; }
void ms_set_aligned_v0(long long v) { g_tls_aligned.v[0] = v; }
}
EOF

cat > "$BUILD_DIR/harness.c" << 'EOF'
#include "port_abi.h"

#include <pthread.h>
#include <stdio.h>
#include <stdlib.h>

extern PORT_MS_ABI int ms_get_a(void);
extern PORT_MS_ABI void ms_set_a(int v);
extern PORT_MS_ABI int ms_get_b(void);
extern PORT_MS_ABI void ms_set_b(int v);
extern PORT_MS_ABI unsigned long long ms_get_aligned_addr(void);
extern PORT_MS_ABI long long ms_get_aligned_v0(void);
extern PORT_MS_ABI void ms_set_aligned_v0(long long v);

typedef struct thread_ctx {
    int id;
    int init_a;
    int init_b;
    int post_a;
    int post_b;
    long long init_aligned;
    long long post_aligned;
    unsigned long long aligned_addr;
} thread_ctx;

static pthread_mutex_t g_barrier_mu = PTHREAD_MUTEX_INITIALIZER;
static pthread_cond_t g_barrier_cv = PTHREAD_COND_INITIALIZER;
static int g_barrier_count = 0;

static void sync_two_threads(void)
{
    pthread_mutex_lock(&g_barrier_mu);
    g_barrier_count++;
    if (g_barrier_count < 2) {
        while (g_barrier_count < 2)
            pthread_cond_wait(&g_barrier_cv, &g_barrier_mu);
    } else {
        pthread_cond_broadcast(&g_barrier_cv);
    }
    pthread_mutex_unlock(&g_barrier_mu);
}

static void *worker(void *arg)
{
    thread_ctx *ctx = (thread_ctx *)arg;
    ctx->init_a = ms_get_a();
    ctx->init_b = ms_get_b();
    ctx->init_aligned = ms_get_aligned_v0();
    ctx->aligned_addr = ms_get_aligned_addr();

    ms_set_a(ctx->id * 100 + 1);
    ms_set_b(ctx->id * 100 + 2);
    ms_set_aligned_v0((long long)(ctx->id * 1000 + 9));

    sync_two_threads();

    ctx->post_a = ms_get_a();
    ctx->post_b = ms_get_b();
    ctx->post_aligned = ms_get_aligned_v0();
    return NULL;
}

int main(void)
{
    thread_ctx t1 = { .id = 1 };
    thread_ctx t2 = { .id = 2 };
    pthread_t p1, p2;

    if (pthread_create(&p1, NULL, worker, &t1) != 0)
        return 10;
    if (pthread_create(&p2, NULL, worker, &t2) != 0)
        return 11;

    pthread_join(p1, NULL);
    pthread_join(p2, NULL);

    int main_a = ms_get_a();
    int main_b = ms_get_b();

    if (t1.init_a != 0 || t1.init_b != 77 || t1.init_aligned != 11 ||
        t2.init_a != 0 || t2.init_b != 77 || t2.init_aligned != 11 ||
        main_a != 0 || main_b != 77) {
        fprintf(stderr, "FAIL initial values: t1=(%d,%d,%lld) t2=(%d,%d,%lld) main=(%d,%d)\n",
                t1.init_a, t1.init_b, t1.init_aligned,
                t2.init_a, t2.init_b, t2.init_aligned,
                main_a, main_b);
        return 1;
    }
    if (t1.post_a != 101 || t1.post_b != 102 || t1.post_aligned != 1009 ||
        t2.post_a != 201 || t2.post_b != 202 || t2.post_aligned != 2009) {
        fprintf(stderr, "FAIL post-barrier values: t1=(%d,%d,%lld) t2=(%d,%d,%lld)\n",
                t1.post_a, t1.post_b, t1.post_aligned,
                t2.post_a, t2.post_b, t2.post_aligned);
        return 2;
    }
    if ((t1.aligned_addr & 31ULL) != 0 || (t2.aligned_addr & 31ULL) != 0 ||
        t1.aligned_addr == t2.aligned_addr) {
        fprintf(stderr, "FAIL alignment/uniqueness: t1=0x%llx t2=0x%llx\n",
                t1.aligned_addr, t2.aligned_addr);
        return 3;
    }

    printf("PASS test_emutls: t1 init=(%d,%d) post=(%d,%d), t2 init=(%d,%d) post=(%d,%d), main=(%d,%d)\n",
           t1.init_a, t1.init_b, t1.post_a, t1.post_b,
           t2.init_a, t2.init_b, t2.post_a, t2.post_b,
           main_a, main_b);
    return 0;
}
EOF

echo "[MS-CXX] tls_def.cpp"
"$WRAPPER" -O2 -fms-extensions -c "$BUILD_DIR/tls_def.cpp" -o "$BUILD_DIR/tls_def.o"

echo "[MS-CXX] tls_tu.cpp"
"$WRAPPER" -O2 -fms-extensions -c "$BUILD_DIR/tls_tu.cpp" -o "$BUILD_DIR/tls_tu.o"

HOST_CFLAGS=(
    --target=x86_64-apple-darwin
    -Wall -Wextra -Werror
    -mstackrealign
    -fms-extensions
    -fno-builtin
    -include "$RELOADED_SDK/runtime/port_abi.h"
    -I"$RELOADED_SDK/runtime"
)

echo "[CC] emutls_darwin.c"
clang "${HOST_CFLAGS[@]}" -O2 -c "$EMUTLS_C" -o "$BUILD_DIR/emutls_darwin.o"

echo "[CC] harness.c"
clang "${HOST_CFLAGS[@]}" -O2 -c "$BUILD_DIR/harness.c" -o "$BUILD_DIR/harness.o"

echo "[LD] test_emutls"
clang --target=x86_64-apple-darwin \
    "$BUILD_DIR/tls_def.o" \
    "$BUILD_DIR/tls_tu.o" \
    "$BUILD_DIR/emutls_darwin.o" \
    "$BUILD_DIR/harness.o" \
    -lpthread \
    -o "$BUILD_DIR/test_emutls"

echo "[RUN] test_emutls"
"$BUILD_DIR/test_emutls"
