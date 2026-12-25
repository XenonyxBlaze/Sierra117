// port/sdk/runtime (Darwin host): hardware gamepads via SDL3 Gamepad API + libusb-1.0 Xbox GIP
// (headless-safe when HALO3_HEADLESS=1).
// Interface: port/sdk/input/port_input.h.
#include "../input/port_input.h"

#include <SDL3/SDL.h>

#include <dlfcn.h>
#include <pthread.h>
#include <stdint.h>
#include <stdlib.h>
#include <string.h>
#include <sys/types.h>
#include <time.h>

// ---- Minimal binary-compatible libusb-1.0 ABI definitions (loaded via dlopen) ----

#define GIP_LIBUSB_CLASS_VENDOR_SPEC         0xffu
#define GIP_LIBUSB_ENDPOINT_DIR_MASK         0x80u
#define GIP_LIBUSB_ENDPOINT_OUT              0x00u
#define GIP_LIBUSB_ENDPOINT_IN               0x80u
#define GIP_LIBUSB_TRANSFER_TYPE_MASK        0x03u
#define GIP_LIBUSB_TRANSFER_TYPE_BULK        0x02u
#define GIP_LIBUSB_TRANSFER_TYPE_INTERRUPT   0x03u

#define GIP_LIBUSB_SUCCESS                   0
#define GIP_LIBUSB_ERROR_NO_DEVICE          -4
#define GIP_LIBUSB_ERROR_TIMEOUT            -7

typedef struct gip_libusb_context gip_libusb_context;
typedef struct gip_libusb_device gip_libusb_device;
typedef struct gip_libusb_device_handle gip_libusb_device_handle;

struct gip_libusb_device_descriptor {
    uint8_t  bLength;
    uint8_t  bDescriptorType;
    uint16_t bcdUSB;
    uint8_t  bDeviceClass;
    uint8_t  bDeviceSubClass;
    uint8_t  bDeviceProtocol;
    uint8_t  bMaxPacketSize0;
    uint16_t idVendor;
    uint16_t idProduct;
    uint16_t bcdDevice;
    uint8_t  iManufacturer;
    uint8_t  iProduct;
    uint8_t  iSerialNumber;
    uint8_t  bNumConfigurations;
};

struct gip_libusb_endpoint_descriptor {
    uint8_t  bLength;
    uint8_t  bDescriptorType;
    uint8_t  bEndpointAddress;
    uint8_t  bmAttributes;
    uint16_t wMaxPacketSize;
    uint8_t  bInterval;
    uint8_t  bRefresh;
    uint8_t  bSynchAddress;
    const unsigned char *extra;
    int extra_length;
};

struct gip_libusb_interface_descriptor {
    uint8_t  bLength;
    uint8_t  bDescriptorType;
    uint8_t  bInterfaceNumber;
    uint8_t  bAlternateSetting;
    uint8_t  bNumEndpoints;
    uint8_t  bInterfaceClass;
    uint8_t  bInterfaceSubClass;
    uint8_t  bInterfaceProtocol;
    uint8_t  iInterface;
    const struct gip_libusb_endpoint_descriptor *endpoint;
    const unsigned char *extra;
    int extra_length;
};

struct gip_libusb_interface {
    const struct gip_libusb_interface_descriptor *altsetting;
    int num_altsetting;
};

struct gip_libusb_config_descriptor {
    uint8_t  bLength;
    uint8_t  bDescriptorType;
    uint16_t wTotalLength;
    uint8_t  bNumInterfaces;
    uint8_t  bConfigurationValue;
    uint8_t  iConfiguration;
    uint8_t  bmAttributes;
    uint8_t  MaxPower;
    const struct gip_libusb_interface *interface;
    const unsigned char *extra;
    int extra_length;
};

typedef struct gip_libusb_api {
    void *dl;
    int attempted;
    int available;
    gip_libusb_context *ctx;
    int (*init)(gip_libusb_context **ctx);
    void (*exit)(gip_libusb_context *ctx);
    ssize_t (*get_device_list)(gip_libusb_context *ctx, gip_libusb_device ***list);
    void (*free_device_list)(gip_libusb_device **list, int unref_devices);
    int (*get_device_descriptor)(gip_libusb_device *dev, struct gip_libusb_device_descriptor *desc);
    int (*get_active_config_descriptor)(gip_libusb_device *dev, struct gip_libusb_config_descriptor **config);
    void (*free_config_descriptor)(struct gip_libusb_config_descriptor *config);
    uint8_t (*get_bus_number)(gip_libusb_device *dev);
    uint8_t (*get_device_address)(gip_libusb_device *dev);
    int (*open)(gip_libusb_device *dev, gip_libusb_device_handle **dev_handle);
    void (*close)(gip_libusb_device_handle *dev_handle);
    int (*claim_interface)(gip_libusb_device_handle *dev_handle, int interface_number);
    int (*release_interface)(gip_libusb_device_handle *dev_handle, int interface_number);
    int (*set_auto_detach_kernel_driver)(gip_libusb_device_handle *dev_handle, int enable);
    int (*interrupt_transfer)(gip_libusb_device_handle *dev_handle, unsigned char endpoint,
        unsigned char *data, int length, int *transferred, unsigned int timeout);
    int (*bulk_transfer)(gip_libusb_device_handle *dev_handle, unsigned char endpoint,
        unsigned char *data, int length, int *transferred, unsigned int timeout);
    int (*get_string_descriptor_ascii)(gip_libusb_device_handle *dev_handle, uint8_t desc_index,
        unsigned char *data, int length);
} gip_libusb_api;

// ---- Xbox GIP constants ----

#define GIP_INTERFACE_CLASS      0xffu
#define GIP_INTERFACE_SUBCLASS   0x47u
#define GIP_INTERFACE_PROTOCOL   0xd0u

#define GIP_CMD_ACK              0x01u
#define GIP_CMD_ANNOUNCE         0x02u
#define GIP_CMD_POWER            0x05u
#define GIP_CMD_GUIDE            0x07u
#define GIP_CMD_RUMBLE           0x09u
#define GIP_CMD_INPUT            0x20u

#define GIP_FLAG_ACK_REQUIRED    0x10u

#define GIP_READ_BUF_SIZE        64
#define GIP_READ_TIMEOUT_MS      50u
#define GIP_WRITE_TIMEOUT_MS     100u

static pthread_mutex_t g_pads_lock = PTHREAD_MUTEX_INITIALIZER;
static pthread_mutex_t g_gip_tx_locks[PORT_INPUT_USER_COUNT] = {
    PTHREAD_MUTEX_INITIALIZER,
    PTHREAD_MUTEX_INITIALIZER,
    PTHREAD_MUTEX_INITIALIZER,
    PTHREAD_MUTEX_INITIALIZER
};

static struct {
    SDL_Gamepad *pad;
    SDL_JoystickID id;
    long long next_probe;
    unsigned short prev_buttons;
    unsigned short pressed;
    unsigned char prev_lt, prev_rt;
    unsigned char pulled_lt, pulled_rt;
    long long last_poll;
    unsigned short rumble_left, rumble_right;
    long long rumble_started;
} g_pads[PORT_INPUT_USER_COUNT];

typedef struct gip_pad_slot {
    int active;
    int stopping;
    int disconnected;
    int thread_running;
    pthread_t thread;

    gip_libusb_device_handle *handle;
    uint8_t bus;
    uint8_t addr;
    uint16_t vid;
    uint16_t pid;
    int iface_num;
    uint8_t ep_in;
    uint8_t ep_out;
    uint8_t ep_in_type;
    uint8_t ep_out_type;
    uint8_t seq;

    SDL_JoystickID vjoy_id;
    SDL_Joystick *vjoy_js;
    char name[128];

    port_input_gamepad state;
    uint16_t lt10;
    uint16_t rt10;
    unsigned short pressed;
    unsigned char pulled_lt;
    unsigned char pulled_rt;
    long long last_poll;

    unsigned short rumble_left;
    unsigned short rumble_right;
    unsigned short rumble_lt;
    unsigned short rumble_rt;
    long long rumble_started;
} gip_pad_slot;

static gip_pad_slot g_gip[PORT_INPUT_USER_COUNT];
static gip_libusb_api g_usb;
static long long g_gip_next_probe = 0;

static int g_pads_init = 0;
static int g_owns_gamepad_subsys = 0;

// ---- Forward declarations for public test/diagnostic helpers ----

int port_input_gip_is_supported_interface(uint8_t cls, uint8_t sub, uint8_t proto);
int port_input_gip_is_known_vid(uint16_t vid);
int port_input_gip_decode_packet(const unsigned char *buf, int len, port_input_gamepad *state,
    uint16_t *out_lt10, uint16_t *out_rt10);
int port_input_gip_format_rumble(unsigned char out[15], unsigned char seq,
    unsigned short left, unsigned short right, unsigned short lt, unsigned short rt);
int port_input_gip_probe_usb(int *out_device_count, int *out_gip_count);

static long long now_ms(void)
{
    struct timespec ts;
    clock_gettime(CLOCK_MONOTONIC, &ts);
    return (long long)ts.tv_sec * 1000ll + ts.tv_nsec / 1000000ll;
}

static int input_headless(void)
{
    const char *headless = getenv("HALO3_HEADLESS");
    return headless != 0 && headless[0] == '1' && headless[1] == 0;
}

static short negate_axis(Sint16 v)
{
    return v == -32768 ? 32767 : (short)(-v);
}

static unsigned char axis_to_trigger(Sint16 v)
{
    if (v <= 0)
        return 0;
    return (unsigned char)(((int)v * 255) / 32767);
}

static Sint16 trigger10_to_sdl_axis(uint16_t v10)
{
    if (v10 > 1023u)
        v10 = 1023u;
    return (Sint16)(-32768 + ((int)v10 * 65535) / 1023);
}

static unsigned char scale_rumble_100(unsigned short v)
{
    return (unsigned char)(((unsigned int)v * 100u + 32767u) / 65535u);
}

// ---- GIP protocol helpers ----

int port_input_gip_is_supported_interface(uint8_t cls, uint8_t sub, uint8_t proto)
{
    return cls == GIP_INTERFACE_CLASS && sub == GIP_INTERFACE_SUBCLASS && proto == GIP_INTERFACE_PROTOCOL;
}

int port_input_gip_is_known_vid(uint16_t vid)
{
    switch (vid) {
    case 0x045eu: /* Microsoft */
    case 0x20d6u: /* PowerA */
    case 0x24c6u: /* PowerA / BDA */
    case 0x0e6fu: /* PDP */
    case 0x1532u: /* Razer */
    case 0x044fu: /* Thrustmaster */
    case 0x0f0du: /* Hori */
        return 1;
    default:
        return 0;
    }
}

static const char *gip_vendor_name(uint16_t vid)
{
    switch (vid) {
    case 0x045eu: return "Microsoft Xbox Controller";
    case 0x20d6u:
    case 0x24c6u: return "PowerA Xbox Controller";
    case 0x0e6fu: return "PDP Xbox Controller";
    case 0x1532u: return "Razer Xbox Controller";
    case 0x044fu: return "Thrustmaster Xbox Controller";
    case 0x0f0du: return "Hori Xbox Controller";
    default:      return "Xbox GIP Controller";
    }
}

static uint16_t read_le16(const unsigned char *p)
{
    return (uint16_t)((uint16_t)p[0] | ((uint16_t)p[1] << 8));
}

#define PORT_INPUT_BTN_SHARE 0x0800u

static int sc_tolower(int c)
{
    return (c >= 'A' && c <= 'Z') ? (c + ('a' - 'A')) : c;
}

static int sc_ieq(const char *a, size_t alen, const char *b)
{
    size_t blen = strlen(b);
    if (alen != blen)
        return 0;
    for (size_t i = 0; i < alen; i++) {
        if (sc_tolower((unsigned char)a[i]) != sc_tolower((unsigned char)b[i]))
            return 0;
    }
    return 1;
}

static unsigned short parse_screenshot_mask(const char *val)
{
    if (val == 0 || val[0] == '\0')
        return 0u;
    unsigned short mask = 0u;
    const char *p = val;
    while (*p != '\0') {
        while (*p == ' ' || *p == '\t' || *p == '+')
            p++;
        if (*p == '\0')
            break;
        const char *start = p;
        while (*p != '\0' && *p != '+' && *p != ' ' && *p != '\t' && *p != '\r' && *p != '\n')
            p++;
        size_t len = (size_t)(p - start);
        if (sc_ieq(start, len, "none") || sc_ieq(start, len, "off"))
            return 0u;
        else if (sc_ieq(start, len, "share") || sc_ieq(start, len, "misc1")) mask |= PORT_INPUT_BTN_SHARE;
        else if (sc_ieq(start, len, "guide") || sc_ieq(start, len, "xbox")) mask |= PORT_XINPUT_GUIDE;
        else if (sc_ieq(start, len, "back") || sc_ieq(start, len, "view")) mask |= PORT_XINPUT_BACK;
        else if (sc_ieq(start, len, "start") || sc_ieq(start, len, "menu")) mask |= PORT_XINPUT_START;
        else if (sc_ieq(start, len, "a")) mask |= PORT_XINPUT_A;
        else if (sc_ieq(start, len, "b")) mask |= PORT_XINPUT_B;
        else if (sc_ieq(start, len, "x")) mask |= PORT_XINPUT_X;
        else if (sc_ieq(start, len, "y")) mask |= PORT_XINPUT_Y;
        else if (sc_ieq(start, len, "lb") || sc_ieq(start, len, "left_shoulder")) mask |= PORT_XINPUT_LEFT_SHOULDER;
        else if (sc_ieq(start, len, "rb") || sc_ieq(start, len, "right_shoulder")) mask |= PORT_XINPUT_RIGHT_SHOULDER;
        else if (sc_ieq(start, len, "ls") || sc_ieq(start, len, "left_thumb") || sc_ieq(start, len, "l3")) mask |= PORT_XINPUT_LEFT_THUMB;
        else if (sc_ieq(start, len, "rs") || sc_ieq(start, len, "right_thumb") || sc_ieq(start, len, "r3")) mask |= PORT_XINPUT_RIGHT_THUMB;
        else if (sc_ieq(start, len, "dpad_up") || sc_ieq(start, len, "up")) mask |= PORT_XINPUT_DPAD_UP;
        else if (sc_ieq(start, len, "dpad_down") || sc_ieq(start, len, "down")) mask |= PORT_XINPUT_DPAD_DOWN;
        else if (sc_ieq(start, len, "dpad_left") || sc_ieq(start, len, "left")) mask |= PORT_XINPUT_DPAD_LEFT;
        else if (sc_ieq(start, len, "dpad_right") || sc_ieq(start, len, "right")) mask |= PORT_XINPUT_DPAD_RIGHT;
    }
    return mask;
}

static void check_controller_screenshot(unsigned long user, port_input_gamepad *out, int poll)
{
    static int s_init = 0;
    static int s_custom = 0;
    static unsigned short s_custom_mask = 0u;
    static unsigned short s_prev_btns[PORT_INPUT_USER_COUNT] = {0};

    if (!s_init) {
        s_init = 1;
        const char *env = getenv("HALO3_SCREENSHOT_BUTTON");
        const char *home = getenv("HOME");
        if (env != 0 && env[0] != '\0') {
            s_custom = 1;
            s_custom_mask = parse_screenshot_mask(env);
        } else if (home != 0 && home[0] != '\0') {
            char ini_path[1024];
            snprintf(ini_path, sizeof(ini_path), "%s/Library/Application Support/halo3/halo3.ini", home);
            FILE *fp = fopen(ini_path, "r");
            if (fp != 0) {
                char line[512];
                while (fgets(line, sizeof(line), fp) != 0) {
                    char *eq = strchr(line, '=');
                    if (eq == 0)
                        continue;
                    char *ks = line;
                    while (*ks == ' ' || *ks == '\t') ks++;
                    char *ke = eq;
                    while (ke > ks && (ke[-1] == ' ' || ke[-1] == '\t')) ke--;
                    if (sc_ieq(ks, (size_t)(ke - ks), "screenshot_button")) {
                        char *vs = eq + 1;
                        while (*vs == ' ' || *vs == '\t') vs++;
                        char *ve = vs + strlen(vs);
                        while (ve > vs && (ve[-1] == '\n' || ve[-1] == '\r' || ve[-1] == ' ' || ve[-1] == '\t'))
                            *--ve = '\0';
                        s_custom = 1;
                        s_custom_mask = parse_screenshot_mask(vs);
                        break;
                    }
                }
                fclose(fp);
            }
        }
    }

    const unsigned short cur = out->buttons;
    if (poll) {
        const unsigned short prev = s_prev_btns[user];
        int fire = 0;
        if (s_custom) {
            if (s_custom_mask != 0u && (cur & s_custom_mask) == s_custom_mask &&
                (prev & s_custom_mask) != s_custom_mask) {
                fire = 1;
            }
        } else {
            const unsigned short def_combo = PORT_XINPUT_BACK | PORT_XINPUT_DPAD_DOWN;
            if (((cur & PORT_INPUT_BTN_SHARE) != 0u && (prev & PORT_INPUT_BTN_SHARE) == 0u) ||
                ((cur & def_combo) == def_combo && (prev & def_combo) != def_combo)) {
                fire = 1;
            }
        }

        extern int metal_debug_ui_is_open(void) __attribute__((weak));
        extern void metal_debug_ui_toggle(void) __attribute__((weak));
        extern void metal_debug_ui_nav(int action) __attribute__((weak));
        const unsigned short ui_combo = PORT_XINPUT_BACK | PORT_XINPUT_Y;
        if ((cur & ui_combo) == ui_combo && (prev & ui_combo) != ui_combo && metal_debug_ui_toggle != 0) {
            metal_debug_ui_toggle();
        } else if (metal_debug_ui_is_open != 0 && metal_debug_ui_is_open() != 0 && metal_debug_ui_nav != 0) {
            if ((cur & PORT_XINPUT_DPAD_UP) && !(prev & PORT_XINPUT_DPAD_UP)) metal_debug_ui_nav(0);
            if ((cur & PORT_XINPUT_DPAD_DOWN) && !(prev & PORT_XINPUT_DPAD_DOWN)) metal_debug_ui_nav(1);
            if ((cur & PORT_XINPUT_A) && !(prev & PORT_XINPUT_A)) metal_debug_ui_nav(2);
            if ((cur & PORT_XINPUT_B) && !(prev & PORT_XINPUT_B)) metal_debug_ui_nav(3);
            out->buttons &= (unsigned short)(~(PORT_XINPUT_DPAD_UP | PORT_XINPUT_DPAD_DOWN | PORT_XINPUT_A | PORT_XINPUT_B));
        }

        s_prev_btns[user] = cur;
        if (fire) {
            extern void metal_request_screenshot(void) __attribute__((weak));
            if (metal_request_screenshot != 0)
                metal_request_screenshot();
        }
    }
    out->buttons &= (unsigned short)(~PORT_INPUT_BTN_SHARE);
}

int port_input_gip_decode_packet(const unsigned char *buf, int len, port_input_gamepad *state,
    uint16_t *out_lt10, uint16_t *out_rt10)
{
    if (buf == 0 || state == 0 || len < 4)
        return 0;

    if (buf[0] == GIP_CMD_INPUT) {
        if (len < 18)
            return 0;
        const uint8_t b0 = buf[4];
        const uint8_t b1 = buf[5];
        unsigned short btns = (unsigned short)(state->buttons & PORT_XINPUT_GUIDE);
        if (b0 & 0x04u) btns |= PORT_XINPUT_START;
        if (b0 & 0x08u) btns |= PORT_XINPUT_BACK;
        if (b0 & 0x10u) btns |= PORT_XINPUT_A;
        if (b0 & 0x20u) btns |= PORT_XINPUT_B;
        if (b0 & 0x40u) btns |= PORT_XINPUT_X;
        if (b0 & 0x80u) btns |= PORT_XINPUT_Y;

        if (b1 & 0x01u) btns |= PORT_XINPUT_DPAD_UP;
        if (b1 & 0x02u) btns |= PORT_XINPUT_DPAD_DOWN;
        if (b1 & 0x04u) btns |= PORT_XINPUT_DPAD_LEFT;
        if (b1 & 0x08u) btns |= PORT_XINPUT_DPAD_RIGHT;
        if (b1 & 0x10u) btns |= PORT_XINPUT_LEFT_SHOULDER;
        if (b1 & 0x20u) btns |= PORT_XINPUT_RIGHT_SHOULDER;
        if (b1 & 0x40u) btns |= PORT_XINPUT_LEFT_THUMB;
        if (b1 & 0x80u) btns |= PORT_XINPUT_RIGHT_THUMB;
        if ((len >= 19 && (buf[18] & 0x01u)) || (len >= 23 && (buf[22] & 0x01u)))
            btns |= PORT_INPUT_BTN_SHARE;

        const uint16_t lt10 = (uint16_t)(read_le16(buf + 6) & 0x03ffu);
        const uint16_t rt10 = (uint16_t)(read_le16(buf + 8) & 0x03ffu);

        state->buttons = btns;
        state->left_trigger = (unsigned char)((lt10 * 255u) / 1023u);
        state->right_trigger = (unsigned char)((rt10 * 255u) / 1023u);
        state->thumb_lx = (short)read_le16(buf + 10);
        state->thumb_ly = (short)read_le16(buf + 12);
        state->thumb_rx = (short)read_le16(buf + 14);
        state->thumb_ry = (short)read_le16(buf + 16);

        if (out_lt10 != 0)
            *out_lt10 = lt10;
        if (out_rt10 != 0)
            *out_rt10 = rt10;
        return 1;
    }

    if (buf[0] == GIP_CMD_GUIDE) {
        if (len < 5)
            return 0;
        if (buf[4] & 0x01u)
            state->buttons |= PORT_XINPUT_GUIDE;
        else
            state->buttons &= (unsigned short)(~PORT_XINPUT_GUIDE);
        return 2;
    }

    if (buf[0] == GIP_CMD_ANNOUNCE)
        return 3;

    return 0;
}

int port_input_gip_format_rumble(unsigned char out[15], unsigned char seq,
    unsigned short left, unsigned short right, unsigned short lt, unsigned short rt)
{
    if (out == 0)
        return 0;
    out[0] = GIP_CMD_RUMBLE;
    out[1] = 0x00u;
    out[2] = seq;
    out[3] = 0x09u;
    out[4] = 0x00u;
    out[5] = 0x0fu;
    out[6] = 0x00u;
    out[7] = 0x00u;
    out[8] = scale_rumble_100(lt);
    out[9] = scale_rumble_100(rt);
    out[10] = scale_rumble_100(left);
    out[11] = scale_rumble_100(right);
    out[12] = 0xffu;
    out[13] = 0x00u;
    out[14] = 0xebu;
    return 15;
}

// ---- Dynamic libusb-1.0 loader ----

static int load_usb_sym(void *dl, const char *name, void *fn_out)
{
    void *sym = dlsym(dl, name);
    if (sym == 0)
        return 0;
    memcpy(fn_out, &sym, sizeof(sym));
    return 1;
}

static void unload_libusb(void)
{
    if (g_usb.available && g_usb.ctx != 0 && g_usb.exit != 0)
        g_usb.exit(g_usb.ctx);
    if (g_usb.dl != 0)
        dlclose(g_usb.dl);
    memset(&g_usb, 0, sizeof(g_usb));
}

static int ensure_libusb(void)
{
    static const char *const k_paths[] = {
        "@executable_path/../Frameworks/libusb-1.0.dylib",
        "/opt/local/lib/libusb-1.0.dylib",
        "/usr/local/lib/libusb-1.0.dylib",
        "libusb-1.0.dylib"
    };

    if (g_usb.available)
        return 1;
    if (g_usb.attempted)
        return 0;
    g_usb.attempted = 1;

    void *dl = 0;
    for (size_t i = 0; i < sizeof(k_paths) / sizeof(k_paths[0]); i++) {
        dl = dlopen(k_paths[i], RTLD_LAZY);
        if (dl != 0)
            break;
    }
    if (dl == 0)
        return 0;

    int ok = 1;
    ok &= load_usb_sym(dl, "libusb_init", &g_usb.init);
    ok &= load_usb_sym(dl, "libusb_exit", &g_usb.exit);
    ok &= load_usb_sym(dl, "libusb_get_device_list", &g_usb.get_device_list);
    ok &= load_usb_sym(dl, "libusb_free_device_list", &g_usb.free_device_list);
    ok &= load_usb_sym(dl, "libusb_get_device_descriptor", &g_usb.get_device_descriptor);
    ok &= load_usb_sym(dl, "libusb_get_active_config_descriptor", &g_usb.get_active_config_descriptor);
    ok &= load_usb_sym(dl, "libusb_free_config_descriptor", &g_usb.free_config_descriptor);
    ok &= load_usb_sym(dl, "libusb_get_bus_number", &g_usb.get_bus_number);
    ok &= load_usb_sym(dl, "libusb_get_device_address", &g_usb.get_device_address);
    ok &= load_usb_sym(dl, "libusb_open", &g_usb.open);
    ok &= load_usb_sym(dl, "libusb_close", &g_usb.close);
    ok &= load_usb_sym(dl, "libusb_claim_interface", &g_usb.claim_interface);
    ok &= load_usb_sym(dl, "libusb_release_interface", &g_usb.release_interface);
    ok &= load_usb_sym(dl, "libusb_interrupt_transfer", &g_usb.interrupt_transfer);

    (void)load_usb_sym(dl, "libusb_set_auto_detach_kernel_driver", &g_usb.set_auto_detach_kernel_driver);
    (void)load_usb_sym(dl, "libusb_bulk_transfer", &g_usb.bulk_transfer);
    (void)load_usb_sym(dl, "libusb_get_string_descriptor_ascii", &g_usb.get_string_descriptor_ascii);

    if (!ok) {
        dlclose(dl);
        memset(&g_usb, 0, sizeof(g_usb));
        g_usb.attempted = 1;
        return 0;
    }

    if (g_usb.init(&g_usb.ctx) != GIP_LIBUSB_SUCCESS) {
        dlclose(dl);
        memset(&g_usb, 0, sizeof(g_usb));
        g_usb.attempted = 1;
        return 0;
    }

    g_usb.dl = dl;
    g_usb.available = 1;
    return 1;
}

// ---- USB transfer helpers ----

static int gip_usb_xfer(gip_libusb_device_handle *handle, uint8_t ep, uint8_t ep_type,
    unsigned char *data, int length, int *transferred, unsigned int timeout_ms)
{
    if (handle == 0 || !g_usb.available)
        return GIP_LIBUSB_ERROR_NO_DEVICE;
    if (ep_type == GIP_LIBUSB_TRANSFER_TYPE_BULK && g_usb.bulk_transfer != 0)
        return g_usb.bulk_transfer(handle, ep, data, length, transferred, timeout_ms);
    return g_usb.interrupt_transfer(handle, ep, data, length, transferred, timeout_ms);
}

static int gip_slot_write(unsigned long user, gip_libusb_device_handle *handle, uint8_t ep_out,
    uint8_t ep_out_type, const unsigned char *data, int length)
{
    unsigned char buf[64];
    int transferred = 0;
    if (length <= 0 || length > (int)sizeof(buf) || handle == 0)
        return 0;
    memcpy(buf, data, (size_t)length);
    pthread_mutex_lock(&g_gip_tx_locks[user]);
    const int rc = gip_usb_xfer(handle, ep_out, ep_out_type, buf, length, &transferred, GIP_WRITE_TIMEOUT_MS);
    pthread_mutex_unlock(&g_gip_tx_locks[user]);
    return rc == GIP_LIBUSB_SUCCESS;
}

static void gip_send_ack(unsigned long user, gip_libusb_device_handle *handle, uint8_t ep_out,
    uint8_t ep_out_type, uint8_t pkt_seq)
{
    const unsigned char ack[13] = {
        GIP_CMD_ACK, 0x20u, pkt_seq, 0x09u, 0x00u,
        GIP_CMD_GUIDE, 0x20u, 0x02u, 0x00u, 0x00u, 0x00u, 0x00u, 0x00u
    };
    (void)gip_slot_write(user, handle, ep_out, ep_out_type, ack, (int)sizeof(ack));
}

static void gip_send_power_on(unsigned long user, gip_libusb_device_handle *handle, uint8_t ep_out,
    uint8_t ep_out_type, uint8_t seq)
{
    const unsigned char pwr[5] = { GIP_CMD_POWER, 0x20u, seq, 0x01u, 0x00u };
    (void)gip_slot_write(user, handle, ep_out, ep_out_type, pwr, (int)sizeof(pwr));
}

static void gip_send_init_sequence(unsigned long user, gip_pad_slot *slot)
{
    gip_send_power_on(user, slot->handle, slot->ep_out, slot->ep_out_type, slot->seq++);
    const unsigned char init_ext[13] = {
        GIP_CMD_POWER, 0x20u, slot->seq++, 0x09u, 0x06u,
        0x00u, 0x00u, 0x00u, 0x00u, 0x00u, 0x00u, 0x55u, 0x53u
    };
    (void)gip_slot_write(user, slot->handle, slot->ep_out, slot->ep_out_type, init_ext, (int)sizeof(init_ext));
}

static int gip_send_rumble_locked(unsigned long user, unsigned short left, unsigned short right,
    unsigned short lt, unsigned short rt)
{
    gip_pad_slot *slot = &g_gip[user];
    if (!slot->active || slot->disconnected || slot->stopping || slot->handle == 0)
        return 0;

    unsigned char pkt[15];
    const uint8_t seq = slot->seq++;
    const int len = port_input_gip_format_rumble(pkt, seq, left, right, lt, rt);
    gip_libusb_device_handle *handle = slot->handle;
    const uint8_t ep_out = slot->ep_out;
    const uint8_t ep_out_type = slot->ep_out_type;

    return gip_slot_write(user, handle, ep_out, ep_out_type, pkt, len);
}

// ---- SDL3 Virtual Joystick bridge ----

static bool SDLCALL gip_vjoy_rumble(void *userdata, Uint16 low_frequency_rumble, Uint16 high_frequency_rumble)
{
    const unsigned long user = (unsigned long)(uintptr_t)userdata;
    if (user >= PORT_INPUT_USER_COUNT)
        return false;
    pthread_mutex_lock(&g_pads_lock);
    const int ok = gip_send_rumble_locked(user, low_frequency_rumble, high_frequency_rumble,
        g_gip[user].rumble_lt, g_gip[user].rumble_rt);
    if (ok) {
        g_gip[user].rumble_left = low_frequency_rumble;
        g_gip[user].rumble_right = high_frequency_rumble;
        g_gip[user].rumble_started = now_ms();
    }
    pthread_mutex_unlock(&g_pads_lock);
    return ok ? true : false;
}

static bool SDLCALL gip_vjoy_rumble_triggers(void *userdata, Uint16 left_rumble, Uint16 right_rumble)
{
    const unsigned long user = (unsigned long)(uintptr_t)userdata;
    if (user >= PORT_INPUT_USER_COUNT)
        return false;
    pthread_mutex_lock(&g_pads_lock);
    const int ok = gip_send_rumble_locked(user, g_gip[user].rumble_left, g_gip[user].rumble_right,
        left_rumble, right_rumble);
    if (ok) {
        g_gip[user].rumble_lt = left_rumble;
        g_gip[user].rumble_rt = right_rumble;
        g_gip[user].rumble_started = now_ms();
    }
    pthread_mutex_unlock(&g_pads_lock);
    return ok ? true : false;
}

static void gip_push_vjoy_state(SDL_Joystick *js, const port_input_gamepad *st, uint16_t lt10, uint16_t rt10)
{
    if (js == 0 || st == 0)
        return;

    const unsigned short b = st->buttons;
    SDL_SetJoystickVirtualButton(js, 0,  (b & PORT_XINPUT_A) != 0);
    SDL_SetJoystickVirtualButton(js, 1,  (b & PORT_XINPUT_B) != 0);
    SDL_SetJoystickVirtualButton(js, 2,  (b & PORT_XINPUT_X) != 0);
    SDL_SetJoystickVirtualButton(js, 3,  (b & PORT_XINPUT_Y) != 0);
    SDL_SetJoystickVirtualButton(js, 4,  (b & PORT_XINPUT_BACK) != 0);
    SDL_SetJoystickVirtualButton(js, 5,  (b & PORT_XINPUT_GUIDE) != 0);
    SDL_SetJoystickVirtualButton(js, 6,  (b & PORT_XINPUT_START) != 0);
    SDL_SetJoystickVirtualButton(js, 7,  (b & PORT_XINPUT_LEFT_THUMB) != 0);
    SDL_SetJoystickVirtualButton(js, 8,  (b & PORT_XINPUT_RIGHT_THUMB) != 0);
    SDL_SetJoystickVirtualButton(js, 9,  (b & PORT_XINPUT_LEFT_SHOULDER) != 0);
    SDL_SetJoystickVirtualButton(js, 10, (b & PORT_XINPUT_RIGHT_SHOULDER) != 0);
    SDL_SetJoystickVirtualButton(js, 11, false);

    Uint8 hat = SDL_HAT_CENTERED;
    if (b & PORT_XINPUT_DPAD_UP)    hat |= SDL_HAT_UP;
    if (b & PORT_XINPUT_DPAD_RIGHT) hat |= SDL_HAT_RIGHT;
    if (b & PORT_XINPUT_DPAD_DOWN)  hat |= SDL_HAT_DOWN;
    if (b & PORT_XINPUT_DPAD_LEFT)  hat |= SDL_HAT_LEFT;
    SDL_SetJoystickVirtualHat(js, 0, hat);

    SDL_SetJoystickVirtualAxis(js, 0, st->thumb_lx);
    SDL_SetJoystickVirtualAxis(js, 1, negate_axis(st->thumb_ly));
    SDL_SetJoystickVirtualAxis(js, 2, st->thumb_rx);
    SDL_SetJoystickVirtualAxis(js, 3, negate_axis(st->thumb_ry));
    SDL_SetJoystickVirtualAxis(js, 4, trigger10_to_sdl_axis(lt10));
    SDL_SetJoystickVirtualAxis(js, 5, trigger10_to_sdl_axis(rt10));
}

static void gip_attach_vjoy_locked(unsigned long user)
{
    gip_pad_slot *slot = &g_gip[user];
    if (input_headless())
        return;

    SDL_VirtualJoystickDesc desc;
    SDL_INIT_INTERFACE(&desc);
    desc.type = SDL_JOYSTICK_TYPE_GAMEPAD;
    desc.vendor_id = slot->vid;
    desc.product_id = slot->pid;
    desc.naxes = 6;
    desc.nbuttons = 12;
    desc.nhats = 1;
    desc.name = slot->name;
    desc.userdata = (void *)(uintptr_t)user;
    desc.Rumble = gip_vjoy_rumble;
    desc.RumbleTriggers = gip_vjoy_rumble_triggers;

    const SDL_JoystickID vjoy_id = SDL_AttachVirtualJoystick(&desc);
    if (vjoy_id == 0)
        return;

    const SDL_GUID guid = SDL_GetJoystickGUIDForID(vjoy_id);
    char gstr[64];
    SDL_GUIDToString(guid, gstr, (int)sizeof(gstr));

    char mapbuf[512];
    SDL_snprintf(mapbuf, sizeof(mapbuf),
        "%s,%s,type:xboxone,a:b0,b:b1,x:b2,y:b3,back:b4,guide:b5,start:b6,"
        "leftstick:b7,rightstick:b8,leftshoulder:b9,rightshoulder:b10,misc1:b11,"
        "dpup:h0.1,dpright:h0.2,dpdown:h0.4,dpleft:h0.8,"
        "leftx:a0,lefty:a1,rightx:a2,righty:a3,lefttrigger:a4,righttrigger:a5,",
        gstr, slot->name);
    (void)SDL_AddGamepadMapping(mapbuf);

    SDL_Joystick *js = SDL_OpenJoystick(vjoy_id);
    if (js == 0) {
        (void)SDL_DetachVirtualJoystick(vjoy_id);
        return;
    }

    slot->vjoy_id = vjoy_id;
    slot->vjoy_js = js;
    gip_push_vjoy_state(js, &slot->state, 0, 0);
}

// ---- Background USB reader thread ----

static void *gip_reader_thread(void *arg)
{
    const unsigned long user = (unsigned long)(uintptr_t)arg;
    unsigned char buf[GIP_READ_BUF_SIZE];
    int consec_errors = 0;

    for (;;) {
        pthread_mutex_lock(&g_pads_lock);
        const int stop = !g_gip[user].active || g_gip[user].stopping || g_gip[user].disconnected;
        gip_libusb_device_handle *handle = g_gip[user].handle;
        const uint8_t ep_in = g_gip[user].ep_in;
        const uint8_t ep_in_type = g_gip[user].ep_in_type;
        const uint8_t ep_out = g_gip[user].ep_out;
        const uint8_t ep_out_type = g_gip[user].ep_out_type;
        pthread_mutex_unlock(&g_pads_lock);

        if (stop || handle == 0)
            break;

        int transferred = 0;
        const int rc = gip_usb_xfer(handle, ep_in, ep_in_type, buf, (int)sizeof(buf),
            &transferred, GIP_READ_TIMEOUT_MS);

        if (rc == GIP_LIBUSB_ERROR_TIMEOUT) {
            consec_errors = 0;
            continue;
        }

        if (rc == GIP_LIBUSB_ERROR_NO_DEVICE || (rc != GIP_LIBUSB_SUCCESS && ++consec_errors >= 5)) {
            pthread_mutex_lock(&g_pads_lock);
            g_gip[user].disconnected = 1;
            pthread_mutex_unlock(&g_pads_lock);
            break;
        }

        if (rc != GIP_LIBUSB_SUCCESS || transferred <= 0)
            continue;

        consec_errors = 0;

        if (buf[0] == GIP_CMD_ANNOUNCE && transferred >= 4) {
            gip_send_ack(user, handle, ep_out, ep_out_type, buf[2]);
            pthread_mutex_lock(&g_pads_lock);
            const uint8_t pseq = g_gip[user].seq++;
            pthread_mutex_unlock(&g_pads_lock);
            gip_send_power_on(user, handle, ep_out, ep_out_type, pseq);
            continue;
        }

        if (buf[0] == GIP_CMD_GUIDE && transferred >= 5 && (buf[1] & GIP_FLAG_ACK_REQUIRED) != 0)
            gip_send_ack(user, handle, ep_out, ep_out_type, buf[2]);

        pthread_mutex_lock(&g_pads_lock);
        if (!g_gip[user].active || g_gip[user].stopping) {
            pthread_mutex_unlock(&g_pads_lock);
            break;
        }

        port_input_gamepad next_state = g_gip[user].state;
        uint16_t lt10 = g_gip[user].lt10;
        uint16_t rt10 = g_gip[user].rt10;
        const int kind = port_input_gip_decode_packet(buf, transferred, &next_state, &lt10, &rt10);
        if (kind == 1 || kind == 2) {
            g_gip[user].pressed |= (unsigned short)(next_state.buttons & ~g_gip[user].state.buttons);
            if (kind == 1) {
                const unsigned char lt = next_state.left_trigger;
                const unsigned char rt = next_state.right_trigger;
                if (lt > g_gip[user].pulled_lt && (g_gip[user].state.left_trigger == 0 || g_gip[user].pulled_lt > 0))
                    g_gip[user].pulled_lt = lt;
                if (rt > g_gip[user].pulled_rt && (g_gip[user].state.right_trigger == 0 || g_gip[user].pulled_rt > 0))
                    g_gip[user].pulled_rt = rt;
                g_gip[user].lt10 = lt10;
                g_gip[user].rt10 = rt10;
            }
            g_gip[user].state = next_state;
        }
        SDL_Joystick *js = g_gip[user].vjoy_js;
        pthread_mutex_unlock(&g_pads_lock);

        if ((kind == 1 || kind == 2) && js != 0)
            gip_push_vjoy_state(js, &next_state, lt10, rt10);

        {
            extern void metal_debug_set_gip_info(const char *summary) __attribute__((weak));
            if (metal_debug_set_gip_info != 0) {
                char pkt_info[128];
                const unsigned int b18 = (transferred >= 19) ? buf[18] : 0u;
                const unsigned int b22 = (transferred >= 23) ? buf[22] : 0u;
                snprintf(pkt_info, sizeof(pkt_info), "GIP cmd=0x%02x len=%d b4=%02x b18=%02x b22=%02x",
                         (unsigned int)buf[0], transferred, (unsigned int)(transferred > 4 ? buf[4] : 0u), b18, b22);
                metal_debug_set_gip_info(pkt_info);
            }
        }
    }

    return 0;
}

// ---- GIP slot lifecycle & USB scanning ----

static void gip_close_slot(unsigned long user)
{
    pthread_mutex_lock(&g_pads_lock);
    if (!g_gip[user].active) {
        pthread_mutex_unlock(&g_pads_lock);
        return;
    }
    g_gip[user].stopping = 1;
    const int has_thread = g_gip[user].thread_running;
    pthread_t th = g_gip[user].thread;
    g_gip[user].thread_running = 0;
    pthread_mutex_unlock(&g_pads_lock);

    if (has_thread)
        pthread_join(th, 0);

    pthread_mutex_lock(&g_pads_lock);
    SDL_Joystick *js = g_gip[user].vjoy_js;
    const SDL_JoystickID vjoy_id = g_gip[user].vjoy_id;
    g_gip[user].vjoy_js = 0;
    g_gip[user].vjoy_id = 0;

    if (g_gip[user].handle != 0 && !g_gip[user].disconnected)
        (void)gip_send_rumble_locked(user, 0, 0, 0, 0);

    gip_libusb_device_handle *handle = g_gip[user].handle;
    const int iface_num = g_gip[user].iface_num;
    g_gip[user].handle = 0;
    memset(&g_gip[user], 0, sizeof(g_gip[user]));
    pthread_mutex_unlock(&g_pads_lock);

    if (js != 0)
        SDL_CloseJoystick(js);
    if (vjoy_id != 0)
        (void)SDL_DetachVirtualJoystick(vjoy_id);

    if (handle != 0 && g_usb.available) {
        (void)g_usb.release_interface(handle, iface_num);
        g_usb.close(handle);
    }
}

static int gip_bus_addr_in_use_locked(uint8_t bus, uint8_t addr)
{
    for (unsigned long i = 0; i < PORT_INPUT_USER_COUNT; i++) {
        if (g_gip[i].active && g_gip[i].bus == bus && g_gip[i].addr == addr)
            return 1;
    }
    return 0;
}

static int gip_find_free_slot_locked(void)
{
    for (unsigned long i = 0; i < PORT_INPUT_USER_COUNT; i++) {
        if (g_pads[i].pad == 0 && !g_gip[i].active)
            return (int)i;
    }
    return -1;
}

static int gip_find_interface_and_endpoints(const struct gip_libusb_config_descriptor *cfg,
    int *out_iface, uint8_t *out_ep_in, uint8_t *out_ep_in_type,
    uint8_t *out_ep_out, uint8_t *out_ep_out_type)
{
    if (cfg == 0 || cfg->interface == 0)
        return 0;

    for (uint8_t i = 0; i < cfg->bNumInterfaces; i++) {
        const struct gip_libusb_interface *intf = &cfg->interface[i];
        if (intf->altsetting == 0)
            continue;
        for (int a = 0; a < intf->num_altsetting; a++) {
            const struct gip_libusb_interface_descriptor *alt = &intf->altsetting[a];
            if (!port_input_gip_is_supported_interface(alt->bInterfaceClass,
                    alt->bInterfaceSubClass, alt->bInterfaceProtocol))
                continue;
            if (alt->endpoint == 0)
                continue;

            uint8_t ep_in = 0, ep_in_type = 0;
            uint8_t ep_out = 0, ep_out_type = 0;
            for (uint8_t e = 0; e < alt->bNumEndpoints; e++) {
                const struct gip_libusb_endpoint_descriptor *ep = &alt->endpoint[e];
                const uint8_t xtype = (uint8_t)(ep->bmAttributes & GIP_LIBUSB_TRANSFER_TYPE_MASK);
                if (xtype != GIP_LIBUSB_TRANSFER_TYPE_INTERRUPT && xtype != GIP_LIBUSB_TRANSFER_TYPE_BULK)
                    continue;
                if ((ep->bEndpointAddress & GIP_LIBUSB_ENDPOINT_DIR_MASK) == GIP_LIBUSB_ENDPOINT_IN) {
                    if (ep_in == 0 || xtype == GIP_LIBUSB_TRANSFER_TYPE_INTERRUPT) {
                        ep_in = ep->bEndpointAddress;
                        ep_in_type = xtype;
                    }
                } else {
                    if (ep_out == 0 || xtype == GIP_LIBUSB_TRANSFER_TYPE_INTERRUPT) {
                        ep_out = ep->bEndpointAddress;
                        ep_out_type = xtype;
                    }
                }
            }

            if (ep_in != 0 && ep_out != 0) {
                *out_iface = alt->bInterfaceNumber;
                *out_ep_in = ep_in;
                *out_ep_in_type = ep_in_type;
                *out_ep_out = ep_out;
                *out_ep_out_type = ep_out_type;
                return 1;
            }
        }
    }
    return 0;
}

static void gip_scan_and_attach_locked(void)
{
    if (gip_find_free_slot_locked() < 0)
        return;

    const long long now = now_ms();
    if (now < g_gip_next_probe)
        return;
    g_gip_next_probe = now + 2000;

    if (!ensure_libusb())
        return;

    gip_libusb_device **list = 0;
    const ssize_t count = g_usb.get_device_list(g_usb.ctx, &list);
    if (count < 0 || list == 0)
        return;

    for (ssize_t i = 0; i < count; i++) {
        const int slot_idx = gip_find_free_slot_locked();
        if (slot_idx < 0)
            break;

        gip_libusb_device *dev = list[i];
        const uint8_t bus = g_usb.get_bus_number(dev);
        const uint8_t addr = g_usb.get_device_address(dev);
        if (gip_bus_addr_in_use_locked(bus, addr))
            continue;

        struct gip_libusb_device_descriptor ddesc;
        if (g_usb.get_device_descriptor(dev, &ddesc) != GIP_LIBUSB_SUCCESS)
            continue;

        struct gip_libusb_config_descriptor *cfg = 0;
        if (g_usb.get_active_config_descriptor(dev, &cfg) != GIP_LIBUSB_SUCCESS || cfg == 0)
            continue;

        int iface_num = 0;
        uint8_t ep_in = 0, ep_in_type = 0, ep_out = 0, ep_out_type = 0;
        const int found = gip_find_interface_and_endpoints(cfg, &iface_num,
            &ep_in, &ep_in_type, &ep_out, &ep_out_type);
        g_usb.free_config_descriptor(cfg);

        if (!found)
            continue;

        gip_libusb_device_handle *handle = 0;
        if (g_usb.open(dev, &handle) != GIP_LIBUSB_SUCCESS || handle == 0)
            continue;

        if (g_usb.set_auto_detach_kernel_driver != 0)
            (void)g_usb.set_auto_detach_kernel_driver(handle, 1);

        if (g_usb.claim_interface(handle, iface_num) != GIP_LIBUSB_SUCCESS) {
            g_usb.close(handle);
            continue;
        }

        const unsigned long u = (unsigned long)slot_idx;
        gip_pad_slot *slot = &g_gip[u];
        memset(slot, 0, sizeof(*slot));
        slot->active = 1;
        slot->handle = handle;
        slot->bus = bus;
        slot->addr = addr;
        slot->vid = ddesc.idVendor;
        slot->pid = ddesc.idProduct;
        slot->iface_num = iface_num;
        slot->ep_in = ep_in;
        slot->ep_in_type = ep_in_type;
        slot->ep_out = ep_out;
        slot->ep_out_type = ep_out_type;

        const char *fallback = gip_vendor_name(ddesc.idVendor);
        SDL_strlcpy(slot->name, fallback, sizeof(slot->name));
        if (ddesc.iProduct != 0 && g_usb.get_string_descriptor_ascii != 0) {
            unsigned char prod[128];
            const int slen = g_usb.get_string_descriptor_ascii(handle, ddesc.iProduct, prod, (int)sizeof(prod));
            if (slen > 0 && prod[0] != 0) {
                prod[slen < (int)sizeof(prod) ? slen : (int)sizeof(prod) - 1] = 0;
                SDL_strlcpy(slot->name, (const char *)prod, sizeof(slot->name));
            }
        }

        gip_send_init_sequence(u, slot);
        gip_attach_vjoy_locked(u);

        if (pthread_create(&slot->thread, 0, gip_reader_thread, (void *)(uintptr_t)u) == 0) {
            slot->thread_running = 1;
        } else {
            /* Fall back cleanly if thread creation fails */
            SDL_Joystick *js = slot->vjoy_js;
            const SDL_JoystickID vid = slot->vjoy_id;
            slot->vjoy_js = 0;
            slot->vjoy_id = 0;
            slot->active = 0;
            slot->handle = 0;
            if (js != 0)
                SDL_CloseJoystick(js);
            if (vid != 0)
                (void)SDL_DetachVirtualJoystick(vid);
            (void)g_usb.release_interface(handle, iface_num);
            g_usb.close(handle);
        }
    }

    g_usb.free_device_list(list, 1);
}

static void gip_reap_disconnected(void)
{
    for (unsigned long i = 0; i < PORT_INPUT_USER_COUNT; i++) {
        pthread_mutex_lock(&g_pads_lock);
        const int disc = g_gip[i].active && g_gip[i].disconnected;
        pthread_mutex_unlock(&g_pads_lock);
        if (disc)
            gip_close_slot(i);
    }
}

int port_input_gip_probe_usb(int *out_device_count, int *out_gip_count)
{
    if (out_device_count != 0)
        *out_device_count = 0;
    if (out_gip_count != 0)
        *out_gip_count = 0;

    pthread_mutex_lock(&g_pads_lock);
    if (!ensure_libusb()) {
        pthread_mutex_unlock(&g_pads_lock);
        return 0;
    }

    gip_libusb_device **list = 0;
    const ssize_t count = g_usb.get_device_list(g_usb.ctx, &list);
    if (count < 0 || list == 0) {
        pthread_mutex_unlock(&g_pads_lock);
        return 0;
    }

    int gip_count = 0;
    for (ssize_t i = 0; i < count; i++) {
        struct gip_libusb_config_descriptor *cfg = 0;
        if (g_usb.get_active_config_descriptor(list[i], &cfg) != GIP_LIBUSB_SUCCESS || cfg == 0)
            continue;

        int iface_num = 0;
        uint8_t ep_in = 0, ep_in_type = 0, ep_out = 0, ep_out_type = 0;
        if (gip_find_interface_and_endpoints(cfg, &iface_num, &ep_in, &ep_in_type, &ep_out, &ep_out_type))
            gip_count++;
        g_usb.free_config_descriptor(cfg);
    }

    g_usb.free_device_list(list, 1);
    pthread_mutex_unlock(&g_pads_lock);

    if (out_device_count != 0)
        *out_device_count = (int)count;
    if (out_gip_count != 0)
        *out_gip_count = gip_count;
    return 1;
}

// ---- SDL3 Gamepad helpers & public port_input_hardware_* API ----

static int id_in_use(SDL_JoystickID id)
{
    for (unsigned long i = 0; i < PORT_INPUT_USER_COUNT; i++) {
        if (g_pads[i].pad != 0 && g_pads[i].id == id)
            return 1;
        if (g_gip[i].active && g_gip[i].vjoy_id == id)
            return 1;
    }
    return 0;
}

static int ensure_sdl_gamepad(void)
{
    if (input_headless())
        return 0;
    if (!g_pads_init) {
        memset(g_pads, 0, sizeof(g_pads));
        memset(g_gip, 0, sizeof(g_gip));
        g_gip_next_probe = 0;
        g_pads_init = 1;
    }
    if (SDL_WasInit(SDL_INIT_GAMEPAD) & SDL_INIT_GAMEPAD)
        return 1;
    if (!SDL_InitSubSystem(SDL_INIT_GAMEPAD))
        return 0;
    g_owns_gamepad_subsys = 1;
    return 1;
}

static void close_pad(unsigned long user)
{
    if (g_pads[user].pad != 0) {
        SDL_RumbleGamepad(g_pads[user].pad, 0, 0, 0);
        SDL_CloseGamepad(g_pads[user].pad);
        g_pads[user].pad = 0;
        g_pads[user].id = 0;
    }
    g_pads[user].prev_buttons = 0;
    g_pads[user].pressed = 0;
    g_pads[user].prev_lt = g_pads[user].prev_rt = 0;
    g_pads[user].pulled_lt = g_pads[user].pulled_rt = 0;
    g_pads[user].rumble_left = g_pads[user].rumble_right = 0;
    g_pads[user].next_probe = now_ms() + 2000;
}

static unsigned short read_buttons(SDL_Gamepad *pad)
{
    unsigned short b = 0;
    if (SDL_GetGamepadButton(pad, SDL_GAMEPAD_BUTTON_DPAD_UP)) b |= PORT_XINPUT_DPAD_UP;
    if (SDL_GetGamepadButton(pad, SDL_GAMEPAD_BUTTON_DPAD_DOWN)) b |= PORT_XINPUT_DPAD_DOWN;
    if (SDL_GetGamepadButton(pad, SDL_GAMEPAD_BUTTON_DPAD_LEFT)) b |= PORT_XINPUT_DPAD_LEFT;
    if (SDL_GetGamepadButton(pad, SDL_GAMEPAD_BUTTON_DPAD_RIGHT)) b |= PORT_XINPUT_DPAD_RIGHT;
    if (SDL_GetGamepadButton(pad, SDL_GAMEPAD_BUTTON_START)) b |= PORT_XINPUT_START;
    if (SDL_GetGamepadButton(pad, SDL_GAMEPAD_BUTTON_BACK)) b |= PORT_XINPUT_BACK;
    if (SDL_GetGamepadButton(pad, SDL_GAMEPAD_BUTTON_LEFT_STICK)) b |= PORT_XINPUT_LEFT_THUMB;
    if (SDL_GetGamepadButton(pad, SDL_GAMEPAD_BUTTON_RIGHT_STICK)) b |= PORT_XINPUT_RIGHT_THUMB;
    if (SDL_GetGamepadButton(pad, SDL_GAMEPAD_BUTTON_LEFT_SHOULDER)) b |= PORT_XINPUT_LEFT_SHOULDER;
    if (SDL_GetGamepadButton(pad, SDL_GAMEPAD_BUTTON_RIGHT_SHOULDER)) b |= PORT_XINPUT_RIGHT_SHOULDER;
    if (SDL_GetGamepadButton(pad, SDL_GAMEPAD_BUTTON_GUIDE)) b |= PORT_XINPUT_GUIDE;
    if (SDL_GetGamepadButton(pad, SDL_GAMEPAD_BUTTON_SOUTH)) b |= PORT_XINPUT_A;
    if (SDL_GetGamepadButton(pad, SDL_GAMEPAD_BUTTON_EAST)) b |= PORT_XINPUT_B;
    if (SDL_GetGamepadButton(pad, SDL_GAMEPAD_BUTTON_WEST)) b |= PORT_XINPUT_X;
    if (SDL_GetGamepadButton(pad, SDL_GAMEPAD_BUTTON_NORTH)) b |= PORT_XINPUT_Y;
    if (SDL_GetGamepadButton(pad, SDL_GAMEPAD_BUTTON_MISC1)) b |= PORT_INPUT_BTN_SHARE;
    return b;
}

int port_input_hardware_state(unsigned long user, port_input_gamepad *out, int poll)
{
    if (out == 0)
        return 0;
    memset(out, 0, sizeof(*out));
    if (user >= PORT_INPUT_USER_COUNT)
        return 0;

    gip_reap_disconnected();

    pthread_mutex_lock(&g_pads_lock);
    if (!ensure_sdl_gamepad()) {
        pthread_mutex_unlock(&g_pads_lock);
        return 0;
    }

    SDL_UpdateGamepads();

    if (g_pads[user].pad != 0 && !SDL_GamepadConnected(g_pads[user].pad))
        close_pad(user);

    if (g_pads[user].pad == 0 && !g_gip[user].active)
        gip_scan_and_attach_locked();

    if (g_gip[user].active) {
        gip_pad_slot *slot = &g_gip[user];
        *out = slot->state;
        if (poll) {
            const long long now = now_ms();
            const int taps = slot->last_poll != 0 && now - slot->last_poll <= PORT_INPUT_TAP_WINDOW_MS;
            slot->last_poll = now;
            if (taps) {
                out->buttons |= slot->pressed;
                if (slot->pulled_lt > out->left_trigger)
                    out->left_trigger = slot->pulled_lt;
                if (slot->pulled_rt > out->right_trigger)
                    out->right_trigger = slot->pulled_rt;
            }
            slot->pressed = 0;
            slot->pulled_lt = slot->pulled_rt = 0;
        }
        check_controller_screenshot(user, out, poll);
        pthread_mutex_unlock(&g_pads_lock);
        return 1;
    }

    if (g_pads[user].pad == 0) {
        const long long now = now_ms();
        if (now < g_pads[user].next_probe) {
            pthread_mutex_unlock(&g_pads_lock);
            return 0;
        }
        int count = 0;
        SDL_JoystickID *ids = SDL_GetGamepads(&count);
        if (ids != 0) {
            for (int i = 0; i < count; i++) {
                if (id_in_use(ids[i]))
                    continue;
                SDL_Gamepad *pad = SDL_OpenGamepad(ids[i]);
                if (pad != 0) {
                    g_pads[user].pad = pad;
                    g_pads[user].id = ids[i];
                    break;
                }
            }
            SDL_free(ids);
        }
        if (g_pads[user].pad == 0) {
            g_pads[user].next_probe = now + 2000;
            pthread_mutex_unlock(&g_pads_lock);
            return 0;
        }
    }

    SDL_Gamepad *pad = g_pads[user].pad;
    const unsigned short buttons = read_buttons(pad);
    const unsigned char lt = axis_to_trigger(SDL_GetGamepadAxis(pad, SDL_GAMEPAD_AXIS_LEFT_TRIGGER));
    const unsigned char rt = axis_to_trigger(SDL_GetGamepadAxis(pad, SDL_GAMEPAD_AXIS_RIGHT_TRIGGER));

    g_pads[user].pressed |= (unsigned short)(buttons & ~g_pads[user].prev_buttons);
    g_pads[user].prev_buttons = buttons;
    if (lt > g_pads[user].pulled_lt && (g_pads[user].prev_lt == 0 || g_pads[user].pulled_lt > 0))
        g_pads[user].pulled_lt = lt;
    if (rt > g_pads[user].pulled_rt && (g_pads[user].prev_rt == 0 || g_pads[user].pulled_rt > 0))
        g_pads[user].pulled_rt = rt;
    g_pads[user].prev_lt = lt;
    g_pads[user].prev_rt = rt;

    out->buttons = buttons;
    out->left_trigger = lt;
    out->right_trigger = rt;
    out->thumb_lx = SDL_GetGamepadAxis(pad, SDL_GAMEPAD_AXIS_LEFTX);
    out->thumb_ly = negate_axis(SDL_GetGamepadAxis(pad, SDL_GAMEPAD_AXIS_LEFTY));
    out->thumb_rx = SDL_GetGamepadAxis(pad, SDL_GAMEPAD_AXIS_RIGHTX);
    out->thumb_ry = negate_axis(SDL_GetGamepadAxis(pad, SDL_GAMEPAD_AXIS_RIGHTY));

    if (poll) {
        const long long now = now_ms();
        const int taps = g_pads[user].last_poll != 0 && now - g_pads[user].last_poll <= PORT_INPUT_TAP_WINDOW_MS;
        g_pads[user].last_poll = now;
        if (taps) {
            out->buttons |= g_pads[user].pressed;
            if (g_pads[user].pulled_lt > out->left_trigger)
                out->left_trigger = g_pads[user].pulled_lt;
            if (g_pads[user].pulled_rt > out->right_trigger)
                out->right_trigger = g_pads[user].pulled_rt;
        }
        g_pads[user].pressed = 0;
        g_pads[user].pulled_lt = g_pads[user].pulled_rt = 0;
    }
    check_controller_screenshot(user, out, poll);
    pthread_mutex_unlock(&g_pads_lock);
    return 1;
}

int port_input_hardware_vibration(unsigned long user, unsigned short left, unsigned short right)
{
    if (user >= PORT_INPUT_USER_COUNT)
        return 0;
    pthread_mutex_lock(&g_pads_lock);
    if (g_gip[user].active && !g_gip[user].disconnected) {
        const long long now = now_ms();
        const int on = left != 0 || right != 0;
        if (left == g_gip[user].rumble_left && right == g_gip[user].rumble_right &&
            (!on || now - g_gip[user].rumble_started < 30000)) {
            pthread_mutex_unlock(&g_pads_lock);
            return 1;
        }
        (void)gip_send_rumble_locked(user, left, right, g_gip[user].rumble_lt, g_gip[user].rumble_rt);
        g_gip[user].rumble_left = left;
        g_gip[user].rumble_right = right;
        g_gip[user].rumble_started = now;
        pthread_mutex_unlock(&g_pads_lock);
        return 1;
    }

    if (!g_pads_init || g_pads[user].pad == 0) {
        pthread_mutex_unlock(&g_pads_lock);
        return 0;
    }
    const long long now = now_ms();
    const int on = left != 0 || right != 0;
    if (left == g_pads[user].rumble_left && right == g_pads[user].rumble_right &&
        (!on || now - g_pads[user].rumble_started < 30000)) {
        pthread_mutex_unlock(&g_pads_lock);
        return 1;
    }
    (void)SDL_RumbleGamepad(g_pads[user].pad, left, right, on ? 65535u : 0u);
    g_pads[user].rumble_left = left;
    g_pads[user].rumble_right = right;
    g_pads[user].rumble_started = now;
    pthread_mutex_unlock(&g_pads_lock);
    return 1;
}

void port_input_hardware_shutdown(void)
{
    for (unsigned long i = 0; i < PORT_INPUT_USER_COUNT; i++)
        gip_close_slot(i);

    pthread_mutex_lock(&g_pads_lock);
    unload_libusb();
    if (!g_pads_init) {
        pthread_mutex_unlock(&g_pads_lock);
        return;
    }
    for (unsigned long i = 0; i < PORT_INPUT_USER_COUNT; i++)
        close_pad(i);
    if (g_owns_gamepad_subsys) {
        SDL_QuitSubSystem(SDL_INIT_GAMEPAD);
        g_owns_gamepad_subsys = 0;
    }
    g_gip_next_probe = 0;
    g_pads_init = 0;
    pthread_mutex_unlock(&g_pads_lock);
}
