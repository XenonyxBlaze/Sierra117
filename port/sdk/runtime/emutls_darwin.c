// port/sdk/runtime (Darwin host): Emulated TLS runtime for MS-ABI Mach-O objects compiled with -femulated-tls.
#ifndef PORT_ABI_H
#include "port_abi.h"
#endif

#include <pthread.h>
#include <stddef.h>
#include <stdint.h>
#include <stdlib.h>
#include <string.h>

struct __emutls_object {
    size_t size;
    size_t align;
    union {
        size_t offset;
        void *ptr;
    } loc;
    void *templ;
};

typedef struct emutls_thread_array {
    size_t capacity;
    void **slots;
} emutls_thread_array;

static pthread_key_t g_emutls_key;
static pthread_once_t g_emutls_once = PTHREAD_ONCE_INIT;
static pthread_mutex_t g_emutls_lock = PTHREAD_MUTEX_INITIALIZER;
static size_t g_emutls_num_objects = 0;

static void emutls_thread_destroy(void *ptr)
{
    emutls_thread_array *arr = (emutls_thread_array *)ptr;
    if (arr == NULL)
        return;
    for (size_t i = 0; i < arr->capacity; i++) {
        free(arr->slots[i]);
    }
    free(arr->slots);
    free(arr);
}

static void emutls_init_key(void)
{
    if (pthread_key_create(&g_emutls_key, emutls_thread_destroy) != 0)
        abort();
}

static size_t emutls_get_index(struct __emutls_object *obj)
{
    size_t idx = __atomic_load_n(&obj->loc.offset, __ATOMIC_ACQUIRE);
    if (__builtin_expect(idx == 0, 0)) {
        pthread_mutex_lock(&g_emutls_lock);
        idx = __atomic_load_n(&obj->loc.offset, __ATOMIC_RELAXED);
        if (idx == 0) {
            idx = ++g_emutls_num_objects;
            __atomic_store_n(&obj->loc.offset, idx, __ATOMIC_RELEASE);
        }
        pthread_mutex_unlock(&g_emutls_lock);
    }
    return idx;
}

PORT_MS_ABI void *__emutls_get_address(struct __emutls_object *obj)
{
    pthread_once(&g_emutls_once, emutls_init_key);

    size_t idx = emutls_get_index(obj);

    emutls_thread_array *arr = (emutls_thread_array *)pthread_getspecific(g_emutls_key);
    if (__builtin_expect(arr == NULL, 0)) {
        arr = (emutls_thread_array *)calloc(1, sizeof(emutls_thread_array));
        if (arr == NULL)
            abort();
        if (pthread_setspecific(g_emutls_key, arr) != 0)
            abort();
    }

    if (__builtin_expect(idx > arr->capacity, 0)) {
        size_t new_cap = arr->capacity == 0 ? 32 : arr->capacity;
        while (new_cap < idx)
            new_cap *= 2;
        void **new_slots = (void **)realloc(arr->slots, new_cap * sizeof(void *));
        if (new_slots == NULL)
            abort();
        memset(new_slots + arr->capacity, 0, (new_cap - arr->capacity) * sizeof(void *));
        arr->slots = new_slots;
        arr->capacity = new_cap;
    }

    void *val = arr->slots[idx - 1];
    if (__builtin_expect(val == NULL, 0)) {
        size_t align = obj->align;
        if (align < sizeof(void *))
            align = sizeof(void *);
        if ((align & (align - 1)) != 0) {
            size_t p = sizeof(void *);
            while (p < align)
                p <<= 1;
            align = p;
        }
        size_t alloc_size = obj->size == 0 ? 1 : obj->size;
        void *mem = NULL;
        if (posix_memalign(&mem, align, alloc_size) != 0 || mem == NULL)
            abort();
        if (obj->templ != NULL) {
            if (obj->size > 0)
                memcpy(mem, obj->templ, obj->size);
        } else {
            memset(mem, 0, alloc_size);
        }
        arr->slots[idx - 1] = mem;
        val = mem;
    }

    return val;
}

PORT_MS_ABI void __dyn_tls_on_demand_init(void)
{
}

int _tls_index = 0;

static unsigned char emutls_tls_guard_init = 1;
extern struct __emutls_object emutls_tls_guard __asm__("___emutls_v.__tls_guard");
struct __emutls_object emutls_tls_guard = {
    1,
    1,
    { 0 },
    &emutls_tls_guard_init
};
