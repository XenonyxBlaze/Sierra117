// Phase 0 Spike 3: Verify 4 GiB contiguous reservation + 3-view Xbox 360 physical memory aliasing on macOS
// using mach_vm_allocate + mach_vm_remap (mirroring 0xA0000000, 0xC0000000, and 0xE0000000 + 0x1000).
#include <mach/mach.h>
#include <mach/mach_vm.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

enum {
    kGuestSize = 0x100000000ULL,     // 4 GiB guest window
    kBackingSize = 16ULL << 20,      // 16 MiB test pool (representative of 512 MiB physical pool)
    kViewA = 0xA0000000ULL,
    kViewC = 0xC0000000ULL,
    kViewE = 0xE0000000ULL,
    kViewEOffset = 0x1000ULL,
};

static int remap_view(mach_vm_address_t dst, mach_vm_address_t src, mach_vm_size_t size) {
    vm_prot_t cur_prot = VM_PROT_NONE;
    vm_prot_t max_prot = VM_PROT_NONE;
    kern_return_t kr = mach_vm_remap(
        mach_task_self(),
        &dst,
        size,
        0,
        VM_FLAGS_FIXED | VM_FLAGS_OVERWRITE,
        mach_task_self(),
        src,
        FALSE, // shared alias (copy = FALSE)
        &cur_prot,
        &max_prot,
        VM_INHERIT_NONE
    );
    if (kr != KERN_SUCCESS) {
        fprintf(stderr, "FAIL: mach_vm_remap(dst=0x%llx, size=0x%llx) failed: %s (%d)\n",
                (unsigned long long)dst, (unsigned long long)size, mach_error_string(kr), kr);
        return -1;
    }
    return 0;
}

int main(void) {
    mach_vm_address_t guest_base = 0;
    kern_return_t kr = mach_vm_allocate(mach_task_self(), &guest_base, kGuestSize, VM_FLAGS_ANYWHERE);
    if (kr != KERN_SUCCESS) {
        fprintf(stderr, "FAIL: mach_vm_allocate(4 GiB) failed: %s (%d)\n", mach_error_string(kr), kr);
        return 1;
    }
    printf("Reserved 4 GiB guest base at 0x%llx\n", (unsigned long long)guest_base);

    // Protect the entire 4 GiB reservation as PROT_NONE initially (guard unallocated ranges),
    // or allocate our backing storage separately and remap into views A, C, E.
    mach_vm_address_t phys_backing = 0;
    kr = mach_vm_allocate(mach_task_self(), &phys_backing, kBackingSize, VM_FLAGS_ANYWHERE);
    if (kr != KERN_SUCCESS) {
        fprintf(stderr, "FAIL: mach_vm_allocate(backing) failed: %s (%d)\n", mach_error_string(kr), kr);
        mach_vm_deallocate(mach_task_self(), guest_base, kGuestSize);
        return 1;
    }

    if (remap_view(guest_base + kViewA, phys_backing, kBackingSize) != 0 ||
        remap_view(guest_base + kViewC, phys_backing, kBackingSize) != 0 ||
        remap_view(guest_base + kViewE, phys_backing + kViewEOffset, kBackingSize - kViewEOffset) != 0) {
        mach_vm_deallocate(mach_task_self(), phys_backing, kBackingSize);
        mach_vm_deallocate(mach_task_self(), guest_base, kGuestSize);
        return 1;
    }

    volatile uint32_t *ptrA = (volatile uint32_t *)(uintptr_t)(guest_base + kViewA + 0x2000);
    volatile uint32_t *ptrC = (volatile uint32_t *)(uintptr_t)(guest_base + kViewC + 0x2000);
    volatile uint32_t *ptrE = (volatile uint32_t *)(uintptr_t)(guest_base + kViewE + (0x2000 - kViewEOffset));

    const uint32_t magic1 = 0xCAFEBABEU;
    *ptrA = magic1;
    if (*ptrC != magic1 || *ptrE != magic1) {
        fprintf(stderr, "FAIL: alias mismatch after write to A: C=0x%x E=0x%x\n", *ptrC, *ptrE);
        return 1;
    }

    const uint32_t magic2 = 0x3430BEEFU;
    *ptrE = magic2;
    if (*ptrA != magic2 || *ptrC != magic2) {
        fprintf(stderr, "FAIL: alias mismatch after write to E: A=0x%x C=0x%x\n", *ptrA, *ptrC);
        return 1;
    }

    // Verify page zeroing / release semantics (analogous to ZeroPages / MADV_DONTNEED)
    memset((void *)(uintptr_t)phys_backing, 0, 0x4000);
    if (*ptrA != 0 || *ptrC != 0 || *ptrE != 0) {
        fprintf(stderr, "FAIL: zeroing failed\n");
        return 1;
    }

    mach_vm_deallocate(mach_task_self(), phys_backing, kBackingSize);
    mach_vm_deallocate(mach_task_self(), guest_base, kGuestSize);
    printf("PASS: 4 GiB reservation + 3-view mach_vm_remap physical aliasing verified\n");
    return 0;
}
