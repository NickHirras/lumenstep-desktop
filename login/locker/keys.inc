// SPDX-License-Identifier: MIT
// The compositor delivers input to the lock surface or its indicator child.
// Keep a press only until lift, and discard it on cancellation or a slide off.
#include <linux/input-event-codes.h>

static int key_at(struct swaylock_seat *seat, struct wl_surface *window,
        wl_fixed_t x, wl_fixed_t y) {
    if (!window) return 0;
    struct swaylock_surface *s;
    wl_list_for_each(s, &seat->state->surfaces, link) {
        if (window == s->child || window == s->surface)
            return sign_in_hit(s, window == s->surface, wl_fixed_to_double(x), wl_fixed_to_double(y));
    }
    return 0;
}

static void activate_key(struct swaylock_state *state, int code) {
    if (!code || state->auth_state == AUTH_STATE_VALIDATING) return;
    if (sign_in_action(&state->keys, code)) {
        damage_state(state);
    } else if (code == SignInEnter) {
        if (state->password.len) swaylock_handle_key(state, XKB_KEY_Return, 0);
    } else if (code == SignInDelete) {
        swaylock_handle_key(state, XKB_KEY_BackSpace, 0);
    } else {
        swaylock_handle_key(state, XKB_KEY_NoSymbol, code);
    }
}

static void touch_down(void *data, struct wl_touch *touch, uint32_t serial,
        uint32_t time, struct wl_surface *window, int32_t id, wl_fixed_t x, wl_fixed_t y) {
    struct swaylock_seat *seat = data;
    if (seat->finger_window) return;
    seat->finger = id;
    seat->finger_window = window;
    seat->finger_key = key_at(seat, window, x, y);
}

static void touch_motion(void *data, struct wl_touch *touch, uint32_t time,
        int32_t id, wl_fixed_t x, wl_fixed_t y) {
    struct swaylock_seat *seat = data;
    if (seat->finger == id && seat->finger_key != key_at(seat, seat->finger_window, x, y))
        seat->finger_key = 0;
}

static void touch_cancel(void *data, struct wl_touch *touch) {
    struct swaylock_seat *seat = data;
    seat->finger_window = NULL;
    seat->finger_key = 0;
}

static void touch_up(void *data, struct wl_touch *touch, uint32_t serial, uint32_t time, int32_t id) {
    struct swaylock_seat *seat = data;
    if (seat->finger != id) return;
    int code = seat->finger_key;
    touch_cancel(data, touch);
    activate_key(seat->state, code);
}

static void touch_frame(void *data, struct wl_touch *touch) {}

static const struct wl_touch_listener touch_listener = {
    .down = touch_down, .motion = touch_motion, .up = touch_up,
    .cancel = touch_cancel, .frame = touch_frame,
};

static void wl_pointer_enter(void *data, struct wl_pointer *pointer, uint32_t serial,
        struct wl_surface *window, wl_fixed_t x, wl_fixed_t y) {
    struct swaylock_seat *seat = data;
    seat->pointer_window = window;
    seat->pointer_x = x;
    seat->pointer_y = y;
}

static void wl_pointer_leave(void *data, struct wl_pointer *pointer, uint32_t serial,
        struct wl_surface *window) {
    struct swaylock_seat *seat = data;
    seat->pointer_window = NULL;
    seat->pointer_key = 0;
}

static void wl_pointer_motion(void *data, struct wl_pointer *pointer, uint32_t time,
        wl_fixed_t x, wl_fixed_t y) {
    struct swaylock_seat *seat = data;
    seat->pointer_x = x;
    seat->pointer_y = y;
    if (seat->pointer_key && seat->pointer_key != key_at(seat, seat->pointer_window, x, y))
        seat->pointer_key = 0;
}

static void wl_pointer_button(void *data, struct wl_pointer *pointer,
        uint32_t serial, uint32_t time, uint32_t button, uint32_t state) {
    struct swaylock_seat *seat = data;
    if (button != BTN_LEFT || !seat->pointer_window) return;
    int code = key_at(seat, seat->pointer_window, seat->pointer_x, seat->pointer_y);
    if (state == WL_POINTER_BUTTON_STATE_PRESSED) seat->pointer_key = code;
    else {
        if (seat->pointer_key == code) activate_key(seat->state, code);
        seat->pointer_key = 0;
    }
}
