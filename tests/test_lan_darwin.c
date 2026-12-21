#include <assert.h>
#include <stdarg.h>
#include <stdio.h>
#include <string.h>
#include "lan_host.h"

void port_write_error(const char *fmt, ...) {
    va_list ap;
    va_start(ap, fmt);
    vfprintf(stderr, fmt, ap);
    va_end(ap);
}

int main(void) {
    assert(lan_host_startup() == 0);

    lan_host_interface ifaces[8];
    int n_if = lan_host_interfaces(ifaces, 8);
    printf("lan_host_interfaces=%d\n", n_if);

    lan_host_socket s1 = LAN_HOST_NO_SOCKET, s2 = LAN_HOST_NO_SOCKET;
    assert(lan_host_open(31074, &s1) == LAN_HOST_OK);
    assert(lan_host_open(31075, &s2) == LAN_HOST_OK);

    const char msg[] = "HALO3_SL_PING";
    assert(lan_host_send(s1, msg, (unsigned int)sizeof(msg), 0x7f000001u, 31075) == LAN_HOST_OK);
    assert(lan_host_wait_readable(s2, 500) == 1);

    char buf[64] = {0};
    unsigned int from_addr = 0;
    unsigned short from_port = 0;
    int got = lan_host_receive(s2, buf, (unsigned int)sizeof(buf), &from_addr, &from_port);
    assert(got == (int)sizeof(msg));
    assert(strcmp(buf, msg) == 0);
    assert(from_addr == 0x7f000001u);
    assert(from_port == 31074);

    assert(lan_host_microseconds() > 0);
    lan_host_close(s1);
    lan_host_close(s2);
    printf("PASS: lan_darwin loopback & socket lifecycle\n");
    return 0;
}
