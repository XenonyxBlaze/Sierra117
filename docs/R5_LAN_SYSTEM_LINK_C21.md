# R5 LAN / System Link Socket Verification — Cycle 21

**Branch:** `feat/lan-system-link`  
**Test:** [`tests/run_lan_test_c21.sh`](../tests/run_lan_test_c21.sh) + [`tests/test_lan_darwin.c`](../tests/test_lan_darwin.c)

## Results
- Compiled `port/sdk/online/lan_darwin.c` (`x86_64`, `-Wall -Wextra -Werror`) against `lan_host.h` and verified:
  - `lan_host_startup()` (`dlsym(RTLD_NEXT, ...)` resolution of BSD socket symbols)
  - `lan_host_interfaces()` (`1` active non-loopback IPv4 broadcast interface discovered)
  - `lan_host_open()` (`SO_NOSIGPIPE`, `SO_BROADCAST`, non-blocking `O_NONBLOCK` + `FD_CLOEXEC`) on UDP ports `31074` & `31075`
  - `lan_host_send()` -> `lan_host_wait_readable()` -> `lan_host_receive()` (`127.0.0.1` loopback payload & sender address/port round-trip)
  - `lan_host_microseconds()` & `lan_host_close()`
- Outcome: **`PASS`** (`lan_darwin loopback & socket lifecycle`).
