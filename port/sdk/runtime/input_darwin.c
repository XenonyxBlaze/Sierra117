// port/sdk/runtime (Darwin host): hardware gamepads via SDL3 Gamepad API (headless-safe when HALO3_HEADLESS=1).
// Interface: port/sdk/input/port_input.h.
#include "../input/port_input.h"

#include <SDL3/SDL.h>

#include <pthread.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>

static pthread_mutex_t g_pads_lock = PTHREAD_MUTEX_INITIALIZER;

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

static int g_pads_init = 0;
static int g_owns_gamepad_subsys = 0;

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

static int id_in_use(SDL_JoystickID id)
{
    for (unsigned long i = 0; i < PORT_INPUT_USER_COUNT; i++) {
        if (g_pads[i].pad != 0 && g_pads[i].id == id)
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
    return b;
}

int port_input_hardware_state(unsigned long user, port_input_gamepad *out, int poll)
{
    if (out == 0)
        return 0;
    memset(out, 0, sizeof(*out));
    if (user >= PORT_INPUT_USER_COUNT)
        return 0;

    pthread_mutex_lock(&g_pads_lock);
    if (!ensure_sdl_gamepad()) {
        pthread_mutex_unlock(&g_pads_lock);
        return 0;
    }

    SDL_UpdateGamepads();

    if (g_pads[user].pad != 0 && !SDL_GamepadConnected(g_pads[user].pad))
        close_pad(user);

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
    pthread_mutex_unlock(&g_pads_lock);
    return 1;
}

int port_input_hardware_vibration(unsigned long user, unsigned short left, unsigned short right)
{
    if (user >= PORT_INPUT_USER_COUNT)
        return 0;
    pthread_mutex_lock(&g_pads_lock);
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
    pthread_mutex_lock(&g_pads_lock);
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
    g_pads_init = 0;
    pthread_mutex_unlock(&g_pads_lock);
}
