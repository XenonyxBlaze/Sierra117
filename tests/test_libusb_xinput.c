// Tests for Darwin libusb-1.0 GIP Xbox controller support + SDL3 Virtual Joystick + XInput mapping.
#include "port_abi.h"
#include "port_input.h"

#include <SDL3/SDL.h>
#include <libusb-1.0/libusb.h>

#include <assert.h>
#include <dlfcn.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

// Helpers exported by port/sdk/runtime/input_darwin.c
extern int port_input_gip_is_supported_interface(uint8_t cls, uint8_t sub, uint8_t proto);
extern int port_input_gip_is_known_vid(uint16_t vid);
extern int port_input_gip_decode_packet(const unsigned char *buf, int len, port_input_gamepad *state,
    uint16_t *out_lt10, uint16_t *out_rt10);
extern int port_input_gip_format_rumble(unsigned char out[15], unsigned char seq,
    unsigned short left, unsigned short right, unsigned short lt, unsigned short rt);
extern int port_input_gip_probe_usb(int *out_device_count, int *out_gip_count);

static void write_le16(unsigned char *p, uint16_t v)
{
    p[0] = (unsigned char)(v & 0xffu);
    p[1] = (unsigned char)((v >> 8) & 0xffu);
}

static void test_libusb_dlopen_enumeration(void)
{
    void *dl = dlopen("/opt/local/lib/libusb-1.0.dylib", RTLD_LAZY);
    assert(dl != 0);

    int (*fn_init)(libusb_context **) = 0;
    void (*fn_exit)(libusb_context *) = 0;
    ssize_t (*fn_get_device_list)(libusb_context *, libusb_device ***) = 0;
    void (*fn_free_device_list)(libusb_device **, int) = 0;
    int (*fn_get_dev_desc)(libusb_device *, struct libusb_device_descriptor *) = 0;
    int (*fn_get_cfg_desc)(libusb_device *, struct libusb_config_descriptor **) = 0;
    void (*fn_free_cfg_desc)(struct libusb_config_descriptor *) = 0;

    void *s = 0;
    s = dlsym(dl, "libusb_init"); memcpy(&fn_init, &s, sizeof(s));
    s = dlsym(dl, "libusb_exit"); memcpy(&fn_exit, &s, sizeof(s));
    s = dlsym(dl, "libusb_get_device_list"); memcpy(&fn_get_device_list, &s, sizeof(s));
    s = dlsym(dl, "libusb_free_device_list"); memcpy(&fn_free_device_list, &s, sizeof(s));
    s = dlsym(dl, "libusb_get_device_descriptor"); memcpy(&fn_get_dev_desc, &s, sizeof(s));
    s = dlsym(dl, "libusb_get_active_config_descriptor"); memcpy(&fn_get_cfg_desc, &s, sizeof(s));
    s = dlsym(dl, "libusb_free_config_descriptor"); memcpy(&fn_free_cfg_desc, &s, sizeof(s));

    assert(fn_init && fn_exit && fn_get_device_list && fn_free_device_list &&
           fn_get_dev_desc && fn_get_cfg_desc && fn_free_cfg_desc);

    libusb_context *ctx = 0;
    assert(fn_init(&ctx) == LIBUSB_SUCCESS);
    assert(ctx != 0);

    libusb_device **list = 0;
    ssize_t n = fn_get_device_list(ctx, &list);
    assert(n >= 0);
    assert(list != 0);

    int gip_found = 0;
    for (ssize_t i = 0; i < n; i++) {
        struct libusb_device_descriptor dd;
        assert(fn_get_dev_desc(list[i], &dd) == LIBUSB_SUCCESS);
        struct libusb_config_descriptor *cfg = 0;
        if (fn_get_cfg_desc(list[i], &cfg) == LIBUSB_SUCCESS && cfg != 0) {
            for (uint8_t j = 0; j < cfg->bNumInterfaces; j++) {
                const struct libusb_interface *intf = &cfg->interface[j];
                for (int a = 0; a < intf->num_altsetting; a++) {
                    const struct libusb_interface_descriptor *alt = &intf->altsetting[a];
                    if (port_input_gip_is_supported_interface(
                            alt->bInterfaceClass, alt->bInterfaceSubClass, alt->bInterfaceProtocol))
                        gip_found++;
                }
            }
            fn_free_cfg_desc(cfg);
        }
    }
    fn_free_device_list(list, 1);
    fn_exit(ctx);
    dlclose(dl);

    int probe_devs = -1, probe_gip = -1;
    assert(port_input_gip_probe_usb(&probe_devs, &probe_gip) == 1);
    assert(probe_devs == (int)n);
    assert(probe_gip == gip_found);

    printf("PASS: libusb dlopen + bus enumeration (devices=%d, gip=%d)\n", probe_devs, probe_gip);
}

static void test_gip_interface_and_vids(void)
{
    assert(port_input_gip_is_supported_interface(0xff, 0x47, 0xd0) == 1);
    assert(port_input_gip_is_supported_interface(0x03, 0x00, 0x00) == 0);
    assert(port_input_gip_is_supported_interface(0xff, 0x47, 0xd1) == 0);
    assert(port_input_gip_is_supported_interface(0xff, 0x5d, 0x01) == 0);

    assert(port_input_gip_is_known_vid(0x045e) == 1); /* Microsoft */
    assert(port_input_gip_is_known_vid(0x20d6) == 1); /* PowerA */
    assert(port_input_gip_is_known_vid(0x24c6) == 1); /* PowerA / BDA */
    assert(port_input_gip_is_known_vid(0x0e6f) == 1); /* PDP */
    assert(port_input_gip_is_known_vid(0x1532) == 1); /* Razer */
    assert(port_input_gip_is_known_vid(0x044f) == 1); /* Thrustmaster */
    assert(port_input_gip_is_known_vid(0x0f0d) == 1); /* Hori */
    assert(port_input_gip_is_known_vid(0x1234) == 0);

    printf("PASS: GIP interface triple & VID classification\n");
}

static void test_gip_packet_decoding(void)
{
    port_input_gamepad st;
    memset(&st, 0, sizeof(st));

    /* Short/invalid packets rejected */
    unsigned char bad[4] = { 0x20, 0x00, 0x01, 0x0e };
    assert(port_input_gip_decode_packet(bad, 4, &st, 0, 0) == 0);
    assert(port_input_gip_decode_packet(0, 18, &st, 0, 0) == 0);

    /* Announcement packet 0x02 */
    unsigned char ann[6] = { 0x02, 0x20, 0x05, 0x02, 0x00, 0x00 };
    assert(port_input_gip_decode_packet(ann, 6, &st, 0, 0) == 3);

    /* GIP 0x20 input report: all buttons + 10-bit triggers + signed sticks */
    unsigned char pkt[18];
    memset(pkt, 0, sizeof(pkt));
    pkt[0] = 0x20;
    pkt[1] = 0x00;
    pkt[2] = 0x01;
    pkt[3] = 0x0e;
    pkt[4] = 0x04u | 0x08u | 0x10u | 0x20u | 0x40u | 0x80u; /* Start, Back, A, B, X, Y */
    pkt[5] = 0x01u | 0x02u | 0x04u | 0x08u | 0x10u | 0x20u | 0x40u | 0x80u; /* D-Pad + LB/RB/LS/RS */
    write_le16(pkt + 6, 1023u | 0xfc00u); /* 10-bit masked LT = 1023 -> 255 */
    write_le16(pkt + 8, 512u);            /* RT = 512 -> 127 */
    write_le16(pkt + 10, (uint16_t)(int16_t)-32768);
    write_le16(pkt + 12, (uint16_t)(int16_t)32767);
    write_le16(pkt + 14, (uint16_t)(int16_t)12345);
    write_le16(pkt + 16, (uint16_t)(int16_t)-23456);

    uint16_t lt10 = 0, rt10 = 0;
    assert(port_input_gip_decode_packet(pkt, sizeof(pkt), &st, &lt10, &rt10) == 1);
    assert(lt10 == 1023u);
    assert(rt10 == 512u);
    assert(st.left_trigger == 255u);
    assert(st.right_trigger == 127u);
    assert(st.thumb_lx == -32768);
    assert(st.thumb_ly == 32767);
    assert(st.thumb_rx == 12345);
    assert(st.thumb_ry == -23456);
    assert(st.buttons == (PORT_XINPUT_START | PORT_XINPUT_BACK |
                          PORT_XINPUT_A | PORT_XINPUT_B | PORT_XINPUT_X | PORT_XINPUT_Y |
                          PORT_XINPUT_DPAD_UP | PORT_XINPUT_DPAD_DOWN |
                          PORT_XINPUT_DPAD_LEFT | PORT_XINPUT_DPAD_RIGHT |
                          PORT_XINPUT_LEFT_SHOULDER | PORT_XINPUT_RIGHT_SHOULDER |
                          PORT_XINPUT_LEFT_THUMB | PORT_XINPUT_RIGHT_THUMB));

    /* Individual button checks */
    const struct { uint8_t b4; uint8_t b5; unsigned short bit; } cases[] = {
        { 0x04, 0x00, PORT_XINPUT_START },
        { 0x08, 0x00, PORT_XINPUT_BACK },
        { 0x10, 0x00, PORT_XINPUT_A },
        { 0x20, 0x00, PORT_XINPUT_B },
        { 0x40, 0x00, PORT_XINPUT_X },
        { 0x80, 0x00, PORT_XINPUT_Y },
        { 0x00, 0x01, PORT_XINPUT_DPAD_UP },
        { 0x00, 0x02, PORT_XINPUT_DPAD_DOWN },
        { 0x00, 0x04, PORT_XINPUT_DPAD_LEFT },
        { 0x00, 0x08, PORT_XINPUT_DPAD_RIGHT },
        { 0x00, 0x10, PORT_XINPUT_LEFT_SHOULDER },
        { 0x00, 0x20, PORT_XINPUT_RIGHT_SHOULDER },
        { 0x00, 0x40, PORT_XINPUT_LEFT_THUMB },
        { 0x00, 0x80, PORT_XINPUT_RIGHT_THUMB },
    };
    for (size_t i = 0; i < sizeof(cases) / sizeof(cases[0]); i++) {
        memset(&st, 0, sizeof(st));
        memset(pkt, 0, sizeof(pkt));
        pkt[0] = 0x20;
        pkt[4] = cases[i].b4;
        pkt[5] = cases[i].b5;
        assert(port_input_gip_decode_packet(pkt, sizeof(pkt), &st, 0, 0) == 1);
        assert(st.buttons == cases[i].bit);
    }

    /* GIP 0x07 Guide button report preserves other buttons, and 0x20 preserves Guide */
    memset(&st, 0, sizeof(st));
    st.buttons = PORT_XINPUT_A | PORT_XINPUT_X;
    unsigned char guide_on[6] = { 0x07, 0x30, 0x02, 0x02, 0x01, 0x5b };
    assert(port_input_gip_decode_packet(guide_on, sizeof(guide_on), &st, 0, 0) == 2);
    assert(st.buttons == (PORT_XINPUT_A | PORT_XINPUT_X | PORT_XINPUT_GUIDE));

    memset(pkt, 0, sizeof(pkt));
    pkt[0] = 0x20;
    pkt[4] = 0x20; /* B */
    assert(port_input_gip_decode_packet(pkt, sizeof(pkt), &st, 0, 0) == 1);
    assert(st.buttons == (PORT_XINPUT_B | PORT_XINPUT_GUIDE));

    unsigned char guide_off[6] = { 0x07, 0x30, 0x03, 0x02, 0x00, 0x5b };
    assert(port_input_gip_decode_packet(guide_off, sizeof(guide_off), &st, 0, 0) == 2);
    assert(st.buttons == PORT_XINPUT_B);

    printf("PASS: GIP 0x20 + 0x07 + 0x02 packet decoding\n");
}

static void test_gip_rumble_formatting(void)
{
    unsigned char r[15];
    assert(port_input_gip_format_rumble(r, 0x07, 65535u, 0u, 32768u, 65535u) == 15);
    assert(r[0] == 0x09u && r[1] == 0x00u && r[2] == 0x07u && r[3] == 0x09u);
    assert(r[4] == 0x00u && r[5] == 0x0fu && r[6] == 0x00u && r[7] == 0x00u);
    assert(r[8] == 50u);  /* lt_rumble */
    assert(r[9] == 100u); /* rt_rumble */
    assert(r[10] == 100u); /* left_motor */
    assert(r[11] == 0u);   /* right_motor */
    assert(r[12] == 0xffu && r[13] == 0x00u && r[14] == 0xebu);

    assert(port_input_gip_format_rumble(r, 0x08, 0u, 65535u, 0u, 0u) == 15);
    assert(r[2] == 0x08u && r[8] == 0u && r[9] == 0u && r[10] == 0u && r[11] == 100u);

    printf("PASS: GIP 0x09 rumble packet formatting\n");
}

typedef struct vjoy_rumble_capture {
    int calls;
    Uint16 low;
    Uint16 high;
} vjoy_rumble_capture;

static bool SDLCALL test_vjoy_rumble_cb(void *userdata, Uint16 low, Uint16 high)
{
    vjoy_rumble_capture *cap = (vjoy_rumble_capture *)userdata;
    cap->calls++;
    cap->low = low;
    cap->high = high;
    return true;
}

static void test_sdl3_virtual_joystick_and_xinput(void)
{
    assert(SDL_Init(SDL_INIT_GAMEPAD));

    vjoy_rumble_capture rcap = { 0, 0, 0 };
    SDL_VirtualJoystickDesc desc;
    SDL_INIT_INTERFACE(&desc);
    desc.type = SDL_JOYSTICK_TYPE_GAMEPAD;
    desc.vendor_id = 0x20d6u; /* PowerA */
    desc.product_id = 0x4012u;
    desc.naxes = 6;
    desc.nbuttons = 12; /* 11+1 */
    desc.nhats = 1;
    desc.name = "PowerA Xbox Series X|S Virtual";
    desc.userdata = &rcap;
    desc.Rumble = test_vjoy_rumble_cb;

    SDL_JoystickID vjoy_id = SDL_AttachVirtualJoystick(&desc);
    assert(vjoy_id != 0);
    assert(SDL_IsJoystickVirtual(vjoy_id));

    SDL_GUID guid = SDL_GetJoystickGUIDForID(vjoy_id);
    char gstr[64];
    SDL_GUIDToString(guid, gstr, (int)sizeof(gstr));
    char mapbuf[512];
    SDL_snprintf(mapbuf, sizeof(mapbuf),
        "%s,%s,type:xboxone,a:b0,b:b1,x:b2,y:b3,back:b4,guide:b5,start:b6,"
        "leftstick:b7,rightstick:b8,leftshoulder:b9,rightshoulder:b10,misc1:b11,"
        "dpup:h0.1,dpright:h0.2,dpdown:h0.4,dpleft:h0.8,"
        "leftx:a0,lefty:a1,rightx:a2,righty:a3,lefttrigger:a4,righttrigger:a5,",
        gstr, desc.name);
    assert(SDL_AddGamepadMapping(mapbuf) >= 0);
    assert(SDL_IsGamepad(vjoy_id));

    SDL_Joystick *js = SDL_OpenJoystick(vjoy_id);
    assert(js != 0);
    SDL_Gamepad *gp = SDL_OpenGamepad(vjoy_id);
    assert(gp != 0);
    assert(SDL_GetGamepadType(gp) == SDL_GAMEPAD_TYPE_XBOXONE);
    assert(SDL_GetGamepadJoystick(gp) == js);

    SDL_SetJoystickVirtualButton(js, 0, true);  /* A */
    SDL_SetJoystickVirtualButton(js, 5, true);  /* Guide */
    SDL_SetJoystickVirtualButton(js, 11, true); /* Share/Misc1 */
    SDL_SetJoystickVirtualHat(js, 0, SDL_HAT_UP | SDL_HAT_RIGHT);
    SDL_SetJoystickVirtualAxis(js, 0, -16384); /* LX */
    SDL_SetJoystickVirtualAxis(js, 1, -32768); /* LY (up in SDL) */
    SDL_SetJoystickVirtualAxis(js, 4, 32767);  /* LT full */
    SDL_SetJoystickVirtualAxis(js, 5, -32768); /* RT rest */
    SDL_UpdateGamepads();

    assert(SDL_GetGamepadButton(gp, SDL_GAMEPAD_BUTTON_SOUTH) == true);
    assert(SDL_GetGamepadButton(gp, SDL_GAMEPAD_BUTTON_GUIDE) == true);
    assert(SDL_GetGamepadButton(gp, SDL_GAMEPAD_BUTTON_MISC1) == true);
    assert(SDL_GetGamepadButton(gp, SDL_GAMEPAD_BUTTON_DPAD_UP) == true);
    assert(SDL_GetGamepadButton(gp, SDL_GAMEPAD_BUTTON_DPAD_RIGHT) == true);
    assert(SDL_GetGamepadButton(gp, SDL_GAMEPAD_BUTTON_DPAD_DOWN) == false);
    assert(SDL_GetGamepadAxis(gp, SDL_GAMEPAD_AXIS_LEFTX) == -16384);
    assert(SDL_GetGamepadAxis(gp, SDL_GAMEPAD_AXIS_LEFTY) == -32768);
    assert(SDL_GetGamepadAxis(gp, SDL_GAMEPAD_AXIS_LEFT_TRIGGER) == 32767);
    assert(SDL_GetGamepadAxis(gp, SDL_GAMEPAD_AXIS_RIGHT_TRIGGER) == 0);

    assert(SDL_RumbleGamepad(gp, 0x8000u, 0x4000u, 500u));
    assert(rcap.calls == 1 && rcap.low == 0x8000u && rcap.high == 0x4000u);

    /* Reset virtual joystick to neutral and close our SDL_Gamepad handle so port_input_hardware_state opens it fresh */
    SDL_SetJoystickVirtualButton(js, 0, false);
    SDL_SetJoystickVirtualButton(js, 5, false);
    SDL_SetJoystickVirtualButton(js, 11, false);
    SDL_SetJoystickVirtualHat(js, 0, SDL_HAT_CENTERED);
    SDL_SetJoystickVirtualAxis(js, 0, 0);
    SDL_SetJoystickVirtualAxis(js, 1, 0);
    SDL_SetJoystickVirtualAxis(js, 4, -32768);
    SDL_SetJoystickVirtualAxis(js, 5, -32768);
    SDL_UpdateGamepads();
    SDL_CloseGamepad(gp);

    /* Headless guard check */
    setenv("HALO3_HEADLESS", "1", 1);
    port_input_gamepad xpad;
    assert(port_input_hardware_state(0, &xpad, 1) == 0);
    unsetenv("HALO3_HEADLESS");

    /* Discover the virtual joystick slot via port_input_hardware_state, then drive inputs through it */
    int open_mask = 0;
    for (unsigned long u = 0; u < PORT_INPUT_USER_COUNT; u++) {
        if (port_input_hardware_state(u, &xpad, 1))
            open_mask |= (1 << u);
    }
    assert(open_mask != 0);

    SDL_SetJoystickVirtualButton(js, 0, true);  /* A */
    SDL_SetJoystickVirtualButton(js, 5, true);  /* Guide */
    SDL_SetJoystickVirtualHat(js, 0, SDL_HAT_UP | SDL_HAT_RIGHT);
    SDL_SetJoystickVirtualAxis(js, 0, -16384); /* LX */
    SDL_SetJoystickVirtualAxis(js, 1, -32768); /* LY (up in SDL) */
    SDL_SetJoystickVirtualAxis(js, 4, 32767);  /* LT full */
    SDL_SetJoystickVirtualAxis(js, 5, -32768); /* RT rest */

    int matched_user = -1;
    for (unsigned long u = 0; u < PORT_INPUT_USER_COUNT; u++) {
        if (!(open_mask & (1 << u)))
            continue;
        if (port_input_hardware_state(u, &xpad, 1)) {
            if ((xpad.buttons & (PORT_XINPUT_A | PORT_XINPUT_GUIDE | PORT_XINPUT_DPAD_UP | PORT_XINPUT_DPAD_RIGHT)) ==
                    (PORT_XINPUT_A | PORT_XINPUT_GUIDE | PORT_XINPUT_DPAD_UP | PORT_XINPUT_DPAD_RIGHT) &&
                xpad.left_trigger == 255u && xpad.right_trigger == 0u &&
                xpad.thumb_lx == -16384 && xpad.thumb_ly == 32767) {
                matched_user = (int)u;
                break;
            }
        }
    }
    assert(matched_user >= 0);

    int prev_calls = rcap.calls;
    assert(port_input_hardware_vibration((unsigned long)matched_user, 0x2222u, 0x1111u) == 1);
    assert(rcap.calls == prev_calls + 1 && rcap.low == 0x2222u && rcap.high == 0x1111u);

    port_input_hardware_shutdown();
    SDL_CloseJoystick(js);
    assert(SDL_DetachVirtualJoystick(vjoy_id));
    SDL_Quit();

    printf("PASS: SDL3 Virtual Joystick (SDL_GAMEPAD_TYPE_XBOXONE) -> port_input_hardware_state/vibration (slot=%d)\n",
           matched_user);
}

int main(void)
{
    test_libusb_dlopen_enumeration();
    test_gip_interface_and_vids();
    test_gip_packet_decoding();
    test_gip_rumble_formatting();
    test_sdl3_virtual_joystick_and_xinput();
    port_input_hardware_shutdown();
    puts("ALL LIBUSB XINPUT TESTS PASSED");
    return 0;
}
