// port/sdk/runtime/port_msabi_darwin.c: Win64 ms_abi -> Darwin SysV AMD64 trampolines for shared
// halo-3-reloaded SDK/kernel helpers whose headers omit PORT_MS_ABI.
// MS-ABI callers in halo3_game/halo3_sdk/halo3_extra are redirected here via ms_libc_darwin64.map,
// while SysV host callers in halo3_runtime/halo3_gpu continue calling the native SysV symbols directly.
#ifdef __x86_64__

#include "port_abi.h"
#include "storage.h"

int port_live_user_signed_in(unsigned int user_index);

int PORT_MS_ABI __ms_port_storage_data_file(const char *name, char host_path[PORT_STORAGE_PATH])
{
    return port_storage_data_file(name, host_path);
}

int PORT_MS_ABI __ms_port_live_user_signed_in(unsigned int user_index)
{
    return port_live_user_signed_in(user_index);
}

#endif
