// Unit tests for port/sdk/kernel/kernel_darwin.c: low-4GiB XPhysicalAlloc, cached RO window alias,
// VirtualAlloc/VirtualFree, critical sections, events, and threads.
#include "port_abi.h"
#include "port_runtime.h"
#include "futex_darwin.h"

#include <assert.h>
#include <mach/mach.h>
#include <mach/mach_vm.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>

typedef unsigned int port_dword;
typedef unsigned long port_size;

#define MEM_COMMIT   0x1000ul
#define MEM_RESERVE  0x2000ul
#define MEM_DECOMMIT 0x4000ul
#define MEM_RELEASE  0x8000ul

#define PAGE_NOACCESS  0x01ul
#define PAGE_READONLY  0x02ul
#define PAGE_READWRITE 0x04ul

#define WAIT_OBJECT_0 0ul
#define WAIT_TIMEOUT  0x102ul
#define INFINITE      0xfffffffful

// Declarations for port/sdk/kernel/kernel_darwin.c
extern void *PORT_MS_ABI XPhysicalAlloc(port_size size, port_size address, port_size alignment, port_dword protect);
extern void PORT_MS_ABI XPhysicalFree(void *address);
extern port_dword PORT_MS_ABI XMemGetPageSize(const void *address);

extern void *PORT_MS_ABI VirtualAlloc(void *address, port_size size, port_dword type, port_dword protect);
extern int PORT_MS_ABI VirtualFree(void *address, port_size size, port_dword type);
extern port_dword PORT_MS_ABI GetLastError(void);

extern void PORT_MS_ABI RtlInitializeCriticalSection(void *section);
extern void PORT_MS_ABI RtlInitializeCriticalSectionAndSpinCount(void *section, port_dword spin_count);
extern void PORT_MS_ABI RtlEnterCriticalSection(void *section);
extern void PORT_MS_ABI RtlLeaveCriticalSection(void *section);
extern port_dword PORT_MS_ABI RtlTryEnterCriticalSection(void *section);

#define InitializeCriticalSection             RtlInitializeCriticalSection
#define InitializeCriticalSectionAndSpinCount RtlInitializeCriticalSectionAndSpinCount
#define EnterCriticalSection                  RtlEnterCriticalSection
#define LeaveCriticalSection                  RtlLeaveCriticalSection
#define TryEnterCriticalSection               RtlTryEnterCriticalSection

extern void *PORT_MS_ABI CreateEventA(void *security, int manual_reset, int initial_state, const char *name);
extern int PORT_MS_ABI SetEvent(void *handle);
extern int PORT_MS_ABI ResetEvent(void *handle);
extern port_dword PORT_MS_ABI WaitForSingleObject(void *handle, port_dword milliseconds);

extern void *PORT_MS_ABI CreateThread(void *security, port_size stack_size,
                                      port_dword (PORT_MS_ABI *start)(void *), void *parameter,
                                      port_dword flags, port_dword *thread_id);
extern int PORT_MS_ABI GetExitCodeThread(void *handle, port_dword *exit_code);
extern int PORT_MS_ABI CloseHandle(void *handle);

// Stubs required by kernel_darwin.c and crash_darwin.c when linking standalone
static int g_phys_alloc_calls = 0;
static int g_phys_free_calls = 0;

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
    (void)address;
    return 0;
}

void port_physical_allocated(void *address, unsigned long size, unsigned long protect)
{
    (void)address;
    (void)size;
    (void)protect;
    g_phys_alloc_calls++;
}

void port_physical_released(void *address)
{
    (void)address;
    g_phys_free_calls++;
}

port_dword port_nt_status_to_win32(long status)
{
    (void)status;
    return 0;
}

int port_storage_path(const char *xbox_path, int access, char host_path[1024], unsigned long *error)
{
    (void)xbox_path;
    (void)access;
    (void)host_path;
    if (error)
        *error = 3ul;
    return 0;
}

int port_volume_information(const char *root, char *volume_name, unsigned int volume_name_size,
                            unsigned int *serial_number, unsigned int *max_component_length,
                            unsigned int *file_system_flags, char *file_system_name,
                            unsigned int file_system_name_size, unsigned int *error)
{
    (void)root;
    (void)volume_name;
    (void)volume_name_size;
    (void)serial_number;
    (void)max_component_length;
    (void)file_system_flags;
    (void)file_system_name;
    (void)file_system_name_size;
    if (error)
        *error = 3ul;
    return 0;
}

void port_map_swap_after_read(void *buffer, unsigned long requested, unsigned long done, unsigned long long offset)
{
    (void)buffer;
    (void)requested;
    (void)done;
    (void)offset;
}

const void *port_map_swap_before_write(const void *buffer, unsigned long bytes, unsigned long long offset, void *scratch)
{
    (void)bytes;
    (void)offset;
    (void)scratch;
    return buffer;
}

// ---- Test (a): Explicit physical window 0xa0000000 + RO alias 0xc0000000 ----
static void test_physical_window_and_alias(void)
{
    void *rw = XPhysicalAlloc(16 * 1024 * 1024, 0, 0x10000, PAGE_READWRITE);
    assert(rw != 0);
    assert((uintptr_t)rw == 0xa0000000ul);
    assert(XMemGetPageSize(rw) == 0x10000u);

    volatile uint32_t *rw_ptr = (volatile uint32_t *)(uintptr_t)(0xa0000000ul + 0x2000ul);
    const volatile uint32_t *ro_ptr = (const volatile uint32_t *)(uintptr_t)(0xc0000000ul + 0x2000ul);

    const uint32_t magic1 = 0xCAFEBABEu;
    const uint32_t magic2 = 0x48414C33u; // "HAL3"
    *rw_ptr = magic1;
    assert(*ro_ptr == magic1);

    rw_ptr[1] = magic2;
    assert(ro_ptr[1] == magic2);

    // Verify VM protections: RW window is read+write, cached RO alias is read-only
    mach_vm_address_t reg_addr = (mach_vm_address_t)(uintptr_t)rw;
    mach_vm_size_t reg_size = 0;
    vm_region_basic_info_data_64_t info;
    mach_msg_type_number_t info_count = VM_REGION_BASIC_INFO_COUNT_64;
    mach_port_t obj_name = MACH_PORT_NULL;
    kern_return_t kr = mach_vm_region(mach_task_self(), &reg_addr, &reg_size, VM_REGION_BASIC_INFO_64,
                                      (vm_region_info_t)&info, &info_count, &obj_name);
    assert(kr == KERN_SUCCESS);
    assert((info.protection & (VM_PROT_READ | VM_PROT_WRITE)) == (VM_PROT_READ | VM_PROT_WRITE));

    reg_addr = (mach_vm_address_t)0xc0000000ul;
    info_count = VM_REGION_BASIC_INFO_COUNT_64;
    obj_name = MACH_PORT_NULL;
    kr = mach_vm_region(mach_task_self(), &reg_addr, &reg_size, VM_REGION_BASIC_INFO_64,
                        (vm_region_info_t)&info, &info_count, &obj_name);
    assert(kr == KERN_SUCCESS);
    assert((info.protection & VM_PROT_READ) == VM_PROT_READ);
    assert((info.protection & VM_PROT_WRITE) == 0);

    XPhysicalFree(rw);

    // Also verify Halo 3's main physical reservation window [0x05470000 .. 0x1FC00000)
    void *h3_phys = XPhysicalAlloc(0x1a790000ul, 0x05470000ul, 0x10000, PAGE_READWRITE);
    assert((uintptr_t)h3_phys == 0xa5470000ul);
    volatile uint32_t *h3_rw = (volatile uint32_t *)(uintptr_t)(0xa5470000ul + 0x10000ul);
    const volatile uint32_t *h3_ro = (const volatile uint32_t *)(uintptr_t)(0xc5470000ul + 0x10000ul);
    *h3_rw = 0x13572468u;
    assert(*h3_ro == 0x13572468u);
    assert(VirtualFree(h3_phys, 0, MEM_RELEASE) == 1);

    assert(g_phys_alloc_calls >= 2);
    assert(g_phys_free_calls >= 2);
    printf("PASS: XPhysicalAlloc fixed window 0x%lx + RO alias 0x%lx (and 0xa5470000..0xbfc00000)\n",
           (unsigned long)(uintptr_t)rw, 0xc0000000ul);
}

// ---- Test (b): Unfixed low-4GiB XPhysicalAlloc (~0u) ----
static void test_physical_low4g(void)
{
    void *p = XPhysicalAlloc(4 * 1024 * 1024, (port_size)(~0u), 0x1000, PAGE_READWRITE);
    assert(p != 0);
    uintptr_t addr = (uintptr_t)p;
    assert(addr < 0x100000000ull);
    assert((addr & 0xffful) == 0);
    assert(!(addr < 0xe0000000ull && (addr + 4u * 1024u * 1024u) > 0xa0000000ull));

    volatile uint32_t *words = (volatile uint32_t *)p;
    words[0] = 0xDEADBEEFu;
    words[(4 * 1024 * 1024) / sizeof(uint32_t) - 1] = 0x12345678u;
    assert(words[0] == 0xDEADBEEFu);
    assert(words[(4 * 1024 * 1024) / sizeof(uint32_t) - 1] == 0x12345678u);

    // Second unfixed allocation must not collide with the first and must also stay < 4GiB
    void *p2 = XPhysicalAlloc(1024 * 1024, (port_size)(~0u), 0x10000, PAGE_READWRITE);
    assert(p2 != 0);
    uintptr_t addr2 = (uintptr_t)p2;
    assert(addr2 < 0x100000000ull);
    assert((addr2 & 0xfffful) == 0);
    assert(addr2 + 1024u * 1024u <= addr || addr2 >= addr + 4u * 1024u * 1024u);
    *(volatile uint32_t *)p2 = 0xA5A55A5Au;
    assert(*(volatile uint32_t *)p2 == 0xA5A55A5Au);

    XPhysicalFree(p2);
    XPhysicalFree(p);
    printf("PASS: XPhysicalAlloc unfixed low-4GiB @ 0x%lx, 0x%lx\n",
           (unsigned long)addr, (unsigned long)addr2);
}

// ---- Test (c): VirtualAlloc/VirtualFree + CriticalSection + Event + Thread ----
static void test_virtual_alloc(void)
{
    const port_size reserve_sz = 2u * 1024u * 1024u;
    void *base = VirtualAlloc(0, reserve_sz, MEM_RESERVE, PAGE_NOACCESS);
    assert(base != 0);
    assert((uintptr_t)base < 0x100000000ull);

    void *commit = VirtualAlloc((unsigned char *)base + 0x10000, 0x10000, MEM_COMMIT, PAGE_READWRITE);
    assert(commit == (unsigned char *)base + 0x10000);

    volatile uint32_t *v = (volatile uint32_t *)commit;
    *v = 0x55AA33CCu;
    assert(*v == 0x55AA33CCu);

    assert(VirtualFree(commit, 0x10000, MEM_DECOMMIT) == 1);
    assert(VirtualAlloc(commit, 0x10000, MEM_COMMIT, PAGE_READWRITE) == commit);
    assert(*v == 0u); // freshly decommitted & recommitted pages are zeroed

    assert(VirtualFree(base, 0, MEM_RELEASE) == 1);

    // Explicit-address VirtualAlloc just below the Xbox physical window
    void *fixed = VirtualAlloc((void *)0x9ff00000ul, 0x100000, MEM_RESERVE | MEM_COMMIT, PAGE_READWRITE);
    assert((uintptr_t)fixed == 0x9ff00000ul);
    *(volatile uint32_t *)fixed = 0xF00DCAFEu;
    assert(*(volatile uint32_t *)fixed == 0xF00DCAFEu);
    assert(VirtualFree(fixed, 0, MEM_RELEASE) == 1);

    // Also test combined MEM_RESERVE | MEM_COMMIT with NULL address
    void *rw = VirtualAlloc(0, 65536, MEM_RESERVE | MEM_COMMIT, PAGE_READWRITE);
    assert(rw != 0);
    assert((uintptr_t)rw < 0x100000000ull);
    *(volatile uint64_t *)rw = 0x0102030405060708ull;
    assert(*(volatile uint64_t *)rw == 0x0102030405060708ull);
    assert(VirtualFree(rw, 0, MEM_RELEASE) == 1);

    printf("PASS: VirtualAlloc/VirtualFree (low-4G @ 0x%lx, fixed @ 0x%lx)\n",
           (unsigned long)(uintptr_t)base, (unsigned long)(uintptr_t)fixed);
}

typedef struct cs_thread_ctx {
    unsigned char cs[28];
    void *start_event;
    void *done_event;
    volatile int shared_counter;
    int iterations;
} cs_thread_ctx;

static port_dword PORT_MS_ABI cs_worker_proc(void *param)
{
    cs_thread_ctx *ctx = (cs_thread_ctx *)param;
    assert(WaitForSingleObject(ctx->start_event, INFINITE) == WAIT_OBJECT_0);
    for (int i = 0; i < ctx->iterations; i++) {
        EnterCriticalSection(ctx->cs);
        // Nested recursion test
        EnterCriticalSection(ctx->cs);
        ctx->shared_counter++;
        LeaveCriticalSection(ctx->cs);
        LeaveCriticalSection(ctx->cs);
    }
    assert(SetEvent(ctx->done_event) == 1);
    return 0x42u;
}

static void test_sync_and_threads(void)
{
    cs_thread_ctx ctx;
    memset(&ctx, 0, sizeof(ctx));
    InitializeCriticalSection(ctx.cs);
    assert(TryEnterCriticalSection(ctx.cs) == 1);
    assert(TryEnterCriticalSection(ctx.cs) == 1);
    LeaveCriticalSection(ctx.cs);
    LeaveCriticalSection(ctx.cs);

    ctx.start_event = CreateEventA(0, 1 /* manual_reset */, 0, 0);
    ctx.done_event = CreateEventA(0, 0 /* auto_reset */, 0, 0);
    assert(ctx.start_event != 0);
    assert(ctx.done_event != 0);
    assert(WaitForSingleObject(ctx.start_event, 0) == WAIT_TIMEOUT);

    ctx.iterations = 50000;
    port_dword tid = 0;
    void *thread = CreateThread(0, 0, cs_worker_proc, &ctx, 0, &tid);
    assert(thread != 0);
    assert(tid != 0);

    assert(SetEvent(ctx.start_event) == 1);
    for (int i = 0; i < ctx.iterations; i++) {
        EnterCriticalSection(ctx.cs);
        ctx.shared_counter++;
        LeaveCriticalSection(ctx.cs);
    }

    assert(WaitForSingleObject(ctx.done_event, INFINITE) == WAIT_OBJECT_0);
    assert(WaitForSingleObject(ctx.done_event, 0) == WAIT_TIMEOUT); // auto-reset consumed
    assert(ctx.shared_counter == ctx.iterations * 2);

    assert(WaitForSingleObject(thread, INFINITE) == WAIT_OBJECT_0);
    port_dword exit_code = 0;
    assert(GetExitCodeThread(thread, &exit_code) == 1);
    assert(exit_code == 0x42u);

    assert(CloseHandle(thread) == 1);
    assert(CloseHandle(ctx.start_event) == 1);
    assert(CloseHandle(ctx.done_event) == 1);

    printf("PASS: CriticalSection + Event + CreateThread/Wait/CloseHandle (counter=%d)\n",
           ctx.shared_counter);
}

int main(void)
{
    test_physical_window_and_alias();
    test_physical_low4g();
    test_virtual_alloc();
    test_sync_and_threads();
    printf("ALL KERNEL DARWIN TESTS PASSED\n");
    return 0;
}
