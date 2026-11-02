// port/sdk/kernel (Darwin host): futex wrapper over <os/os_sync_wait_on_address.h> (macOS 14.4+).
#ifndef PORT_KERNEL_FUTEX_DARWIN_H
#define PORT_KERNEL_FUTEX_DARWIN_H

#include <errno.h>
#include <os/os_sync_wait_on_address.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

static inline int port_futex_wait(volatile void *addr, uint32_t expected)
{
    for (;;) {
        if (__atomic_load_n((const volatile uint32_t *)addr, __ATOMIC_RELAXED) != expected)
            return 0;
        int ret = os_sync_wait_on_address((void *)(uintptr_t)addr, (uint64_t)expected,
                                          sizeof(uint32_t), OS_SYNC_WAIT_ON_ADDRESS_NONE);
        if (ret >= 0)
            return 0;
        if (errno != EINTR && errno != EFAULT)
            return -1;
    }
}

static inline int port_futex_wait_timeout(volatile void *addr, uint32_t expected, uint64_t timeout_ns)
{
    if (timeout_ns == 0) {
        if (__atomic_load_n((const volatile uint32_t *)addr, __ATOMIC_RELAXED) != expected)
            return 0;
        errno = ETIMEDOUT;
        return -1;
    }
    int ret = os_sync_wait_on_address_with_timeout((void *)(uintptr_t)addr, (uint64_t)expected,
                                                   sizeof(uint32_t), OS_SYNC_WAIT_ON_ADDRESS_NONE,
                                                   OS_CLOCK_MACH_ABSOLUTE_TIME, timeout_ns);
    return ret >= 0 ? 0 : -1;
}

static inline int port_futex_wake_one(volatile void *addr)
{
    int ret = os_sync_wake_by_address_any((void *)(uintptr_t)addr, sizeof(uint32_t),
                                          OS_SYNC_WAKE_BY_ADDRESS_NONE);
    if (ret < 0 && errno != ENOENT)
        return -1;
    return 0;
}

static inline int port_futex_wake_all(volatile void *addr)
{
    int ret = os_sync_wake_by_address_all((void *)(uintptr_t)addr, sizeof(uint32_t),
                                          OS_SYNC_WAKE_BY_ADDRESS_NONE);
    if (ret < 0 && errno != ENOENT)
        return -1;
    return 0;
}

#ifdef __cplusplus
}
#endif

#endif /* PORT_KERNEL_FUTEX_DARWIN_H */
