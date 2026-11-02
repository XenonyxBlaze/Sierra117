// port/sdk/kernel (Darwin host): the loaded-module and address-space queries of the game's minidump writer and
// tag resource thread lock (cseries/xenon_minidump.cpp, cache/tag_resource_cache_thread_lock.cpp).
// Uses dyld image inspection (_dyld_image_count / _dyld_get_image_header) and Mach VM region queries (mach_vm_region).
#include "port_abi.h"

#include <mach-o/dyld.h>
#include <mach-o/loader.h>
#include <mach/mach.h>
#include <mach/mach_vm.h>
#include <stdint.h>
#include <stdio.h>
#include <string.h>

typedef unsigned int port_dword;

typedef struct port_minidump_module_info { // s_xenon_minidump_module_info, 280 bytes
    port_dword image_base, image_size, timestamp, checksum, flags; // flags bit 0: a shared library (dylib)
    char filename[260];
} port_minidump_module_info;

typedef struct port_module_section { // the PE section record retail reads: address, size, name
    port_dword address, size;
    char name[8];
} port_module_section;

typedef struct port_memory_range {
    port_dword address, size, protection; // protection: 4 (PAGE_READWRITE) as retail reports
} port_memory_range;

static int port_module_query_run(int module, port_minidump_module_info *info, long section_wanted,
                                 port_module_section *section_out, long *section_count_out)
{
    if (module < 0)
        return 0;
    const uint32_t count = _dyld_image_count();
    if ((uint32_t)module >= count)
        return 0;

    const struct mach_header *hdr = _dyld_get_image_header((uint32_t)module);
    if (hdr == 0 || hdr->magic != MH_MAGIC_64)
        return 0;

    const struct mach_header_64 *mh = (const struct mach_header_64 *)hdr;
    const uint64_t slide = (uint64_t)_dyld_get_image_vmaddr_slide((uint32_t)module);
    const uint8_t *cursor = (const uint8_t *)(mh + 1);

    uint64_t low = ~UINT64_C(0);
    uint64_t high = 0;
    long loads = 0;

    for (uint32_t i = 0; i < mh->ncmds; i++) {
        const struct load_command *cmd = (const struct load_command *)cursor;
        if (cmd->cmdsize == 0)
            break;
        if (cmd->cmd == LC_SEGMENT_64) {
            const struct segment_command_64 *seg = (const struct segment_command_64 *)cmd;
            if (strcmp(seg->segname, SEG_PAGEZERO) != 0 && seg->vmsize > 0) {
                const uint64_t start = seg->vmaddr + slide;
                const uint64_t end = start + seg->vmsize;
                if (start < low)
                    low = start;
                if (end > high)
                    high = end;
                if (section_out != 0 && loads == section_wanted) {
                    section_out->address = (port_dword)start;
                    section_out->size = (port_dword)seg->vmsize;
                    const char *name = (seg->initprot & VM_PROT_EXECUTE) ? ".text"
                                     : (seg->initprot & VM_PROT_WRITE)   ? ".data"
                                                                         : ".rdata";
                    memset(section_out->name, 0, sizeof(section_out->name));
                    memcpy(section_out->name, name, strlen(name));
                }
                loads++;
            }
        }
        cursor += cmd->cmdsize;
    }

    if (section_count_out != 0)
        *section_count_out = loads;

    if (info != 0) {
        memset(info, 0, sizeof(*info));
        if (high > low) {
            info->image_base = (port_dword)low;
            info->image_size = (port_dword)(high - low);
        }
        info->flags = mh->filetype != MH_EXECUTE ? 1u : 0u;
        const char *name = _dyld_get_image_name((uint32_t)module);
        snprintf(info->filename, sizeof(info->filename), "%s", name != 0 ? name : "");
    }
    return 1;
}

long long PORT_MS_ABI xenon_minidump_get_loaded_module_count(void)
{
    return (long long)_dyld_image_count();
}

int PORT_MS_ABI xenon_minidump_get_module_info(int module, port_minidump_module_info *info)
{
    memset(info, 0, sizeof(*info));
    return port_module_query_run(module, info, -1, 0, 0);
}

int PORT_MS_ABI tag_resource_cache_module_section_count(int module)
{
    long section_count = 0;
    return port_module_query_run(module, 0, -1, 0, &section_count) ? (int)section_count : 0;
}

int PORT_MS_ABI tag_resource_cache_module_get_section(int module, unsigned int section_index, port_module_section *section)
{
    long section_count = 0;
    if (!port_module_query_run(module, 0, (long)section_index, section, &section_count))
        return 0;
    return (long)section_index < section_count;
}

// The next readable range at or above `address` (a handle: 0 starts the walk) in the 32-bit address space: fills
// *range and returns where the walk continues (the range's end), or 0 when no readable memory is left.
int PORT_MS_ABI tag_resource_cache_next_readable_memory_range(int address, port_memory_range *range)
{
    range->address = range->size = range->protection = 0;
    const mach_vm_address_t limit = UINT64_C(0x100000000);
    const mach_vm_address_t from = (mach_vm_address_t)(unsigned int)address;
    mach_vm_address_t cur = from;

    while (cur < limit) {
        mach_vm_size_t size = 0;
        vm_region_basic_info_data_64_t info;
        mach_msg_type_number_t count = VM_REGION_BASIC_INFO_COUNT_64;
        mach_port_t object_name = MACH_PORT_NULL;
        kern_return_t kr = mach_vm_region(mach_task_self(), &cur, &size, VM_REGION_BASIC_INFO_64,
                                          (vm_region_info_t)&info, &count, &object_name);
        if (object_name != MACH_PORT_NULL)
            mach_port_deallocate(mach_task_self(), object_name);
        if (kr != KERN_SUCCESS || size == 0 || cur >= limit)
            return 0;

        mach_vm_address_t end = cur + size;
        if (end < cur || end > limit)
            end = limit;
        if ((info.protection & VM_PROT_READ) != 0 && end > from) {
            mach_vm_address_t start = cur < from ? from : cur;
            range->address = (port_dword)start;
            range->size = (port_dword)(end - start);
            range->protection = 4;
            return (int)(unsigned int)end;
        }
        cur = end;
    }
    return 0;
}
