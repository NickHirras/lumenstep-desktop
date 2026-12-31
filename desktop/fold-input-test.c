/* SPDX-License-Identifier: GPL-2.0-only */
/* Preloaded only into a disposable headless labwc. Supply the device
 * metadata and send-events controls that the headless backend lacks. */
#define _GNU_SOURCE
#include <assert.h>
#include <dlfcn.h>
#include <libinput.h>
#include <libudev.h>
#include <linux/input-event-codes.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <wlr/backend/libinput.h>
#include <wlr/interfaces/wlr_keyboard.h>
#include <wlr/interfaces/wlr_switch.h>
#include <wlr/interfaces/wlr_pointer.h>
#include <wlr/interfaces/wlr_touch.h>
#include <wlr/types/wlr_cursor.h>
#include <wlr/types/wlr_seat.h>

static struct wlr_keyboard builtin, usb, keyd, buttons, added;
static struct wlr_pointer pad, bluetooth;
static struct wlr_touch screen;
static struct wlr_switch hinge;
static struct wlr_backend *root;
static struct wl_event_loop *loop;
static struct wl_event_source *timer;
static struct wlr_cursor *pointer;
static bool internal_keyd;

struct fixture {
	struct wlr_input_device *dev;
	const char *bus;
	uint32_t mode;
	bool attached;
};
static struct fixture devices[] = {
	{ &builtin.base, "i8042", 0, true }, { &usb.base, "usb", 0, true },
	{ &keyd.base, "usb", 0, true }, { &buttons.base, "platform", 0, true },
	{ &added.base, "i2c", 0, true },
	{ &pad.base, "i2c", LIBINPUT_CONFIG_SEND_EVENTS_DISABLED_ON_EXTERNAL_MOUSE, false },
	{ &bluetooth.base, "bluetooth", 0, false }, { &screen.base, "i2c", 0, false },
};

static struct fixture *device(struct wlr_input_device *dev)
{
	for (size_t i = 0; i < sizeof(devices)/sizeof(devices[0]); ++i)
		if (devices[i].dev == dev) return &devices[i];
	return NULL;
}

/* Keep the headless backend's normal pointer setup, then supply metadata
 * when the seat inspects the newly attached device. */
void wlr_cursor_attach_input_device(struct wlr_cursor *cursor, struct wlr_input_device *dev)
{
	__typeof__(&wlr_cursor_attach_input_device) real = dlsym(RTLD_NEXT, "wlr_cursor_attach_input_device");
	real(cursor, dev);
	pointer = cursor;
	if (device(dev)) device(dev)->attached = true;
}

bool wlr_input_device_is_libinput(struct wlr_input_device *dev)
{
	return device(dev) && device(dev)->attached;
}

struct libinput_device *wlr_libinput_get_device_handle(struct wlr_input_device *dev)
{
	return (void *)device(dev);
}

int libinput_device_keyboard_has_key(struct libinput_device *ld, uint32_t key)
{
	return key == KEY_Q && ((struct fixture *)ld)->dev != &buttons.base;
}

int libinput_device_config_tap_get_finger_count(struct libinput_device *ld)
{
	(void)ld;
	return 3;
}

unsigned libinput_device_get_id_vendor(struct libinput_device *ld) { (void)ld; return 0x0fac; }
unsigned libinput_device_get_id_product(struct libinput_device *ld) { (void)ld; return 0x0ade; }
struct udev_device *libinput_device_get_udev_device(struct libinput_device *ld) { return (void *)ld; }
struct udev_device *udev_device_unref(struct udev_device *u) { (void)u; return NULL; }
const char *udev_device_get_syspath(struct udev_device *u)
{
	return ((struct fixture *)u)->dev == &keyd.base ? "/sys/devices/virtual/input/input3" : NULL;
}
const char *udev_device_get_property_value(struct udev_device *u, const char *name)
{
	struct wlr_input_device *dev = ((struct fixture *)u)->dev;
	if (!strcmp(name, "LUMENSTEP_PADLOCK") && (dev == &builtin.base || dev == &keyd.base)) return "1";
	return !strcmp(name, "ID_BUS") ? ((struct fixture *)u)->bus : NULL;
}
uint32_t libinput_device_config_send_events_get_mode(struct libinput_device *ld)
{
	return ((struct fixture *)ld)->mode;
}
enum libinput_config_status libinput_device_config_send_events_set_mode(struct libinput_device *ld, uint32_t mode)
{
	struct fixture *f = (void *)ld;
	assert(f->dev == &builtin.base || f->dev == &pad.base || f->dev == &added.base
		|| (internal_keyd && f->dev == &keyd.base));
	f->mode = mode;
	return LIBINPUT_CONFIG_STATUS_SUCCESS;
}

static void toggle(bool on)
{
	struct wlr_switch_toggle_event e = {
		.switch_type = WLR_SWITCH_TYPE_TABLET_MODE,
		.switch_state = on ? WLR_SWITCH_STATE_ON : WLR_SWITCH_STATE_OFF,
	};
	wl_signal_emit_mutable(&hinge.events.toggle, &e);
}

static void add_key(struct wlr_keyboard *kb, const char *name)
{
	static const struct wlr_keyboard_impl impl = { .name = "fixture" };
	wlr_keyboard_init(kb, &impl, name);
	wl_signal_emit_mutable(&root->events.new_input, &kb->base);
}

static void tap_lock(struct wlr_keyboard *kb)
{
	struct wlr_keyboard_key_event e = {
		.keycode = KEY_SCREENLOCK, .state = WL_KEYBOARD_KEY_STATE_PRESSED, .update_state = true,
	};
	wlr_keyboard_notify_key(kb, &e);
	e.state = WL_KEYBOARD_KEY_STATE_RELEASED;
	wlr_keyboard_notify_key(kb, &e);
}

static int verify(void *unused)
{
	(void)unused;
	static int step;
	struct wlr_keyboard *typing = internal_keyd ? &keyd : &builtin;
	if (step++ == 0) {
		/* On XKB with the name collision, the workaround must not
		 * change what a USB keyboard or a mixed remapper does. */
		if (xkb_keysym_from_name("XF86ScreenSaver", XKB_KEYSYM_CASE_INSENSITIVE)
				!= XKB_KEY_XF86ScreenSaver) {
			tap_lock(&usb);
			if (!internal_keyd) tap_lock(&keyd);
		}
		/* Taeko's padlock after the udev mapping, held across the fold.
		 * Exercise both direct delivery and the internal remapper. */
		struct wlr_keyboard_key_event e = {
			.keycode = KEY_SCREENLOCK, .state = WL_KEYBOARD_KEY_STATE_PRESSED, .update_state = true,
		};
		wlr_keyboard_notify_key(typing, &e);
		assert(typing->num_keycodes == 1);
		e.keycode = KEY_LEFTSHIFT;
		wlr_keyboard_notify_key(&builtin, &e);
		e.keycode = KEY_B;
		wlr_keyboard_notify_key(&usb, &e);
		assert(builtin.num_keycodes && usb.num_keycodes);
		struct wlr_touch_down_event down = { &screen, 1000, 0, .5, .5 };
		struct wlr_touch_up_event up = { &screen, 1010, 0 };
		wl_signal_emit_mutable(&screen.events.down, &down);
		double start = pointer->x;
		assert(start > 0);
		toggle(true);
		assert(!builtin.num_keycodes && !typing->num_keycodes && usb.num_keycodes);
		assert(device(&builtin.base)->mode == 1 && device(&pad.base)->mode == 1);
		assert(device(&keyd.base)->mode == (unsigned)internal_keyd);
		struct wlr_touch_motion_event motion = { &screen, 1008, 0, .7, .5 };
		wl_signal_emit_mutable(&screen.events.motion, &motion);
		assert(pointer->x == start);
		wl_signal_emit_mutable(&screen.events.up, &up);
		down.x = .8;
		wl_signal_emit_mutable(&screen.events.down, &down);
		wl_signal_emit_mutable(&screen.events.up, &up);
		assert(pointer->x > start);
		add_key(&added, "Reconnected keyboard");
		assert(device(&added.base)->mode == 1);
		wl_signal_emit_mutable(&screen.events.down, &down);
		start = pointer->x;
		toggle(false);
		wl_signal_emit_mutable(&screen.events.motion, &motion);
		assert(pointer->x == start);
		wl_signal_emit_mutable(&screen.events.up, &up);
		assert(device(&builtin.base)->mode == 1);
		toggle(true);
		wlr_switch_finish(&hinge);
		wl_event_source_timer_update(timer, 300);
	} else if (step == 2) {
		assert(device(&builtin.base)->mode == 0 && device(&added.base)->mode == 0);
		assert(device(&keyd.base)->mode == 0);
		assert(device(&pad.base)->mode == LIBINPUT_CONFIG_SEND_EVENTS_DISABLED_ON_EXTERNAL_MOUSE);
		tap_lock(typing);
		wl_event_source_timer_update(timer, 300);
	} else {
		puts("PASS: held keys including Lock, active touch, hotplug, remapper, external devices and switch removal");
		exit(0);
	}
	return 0;
}

struct wlr_backend *wlr_backend_autocreate(struct wl_event_loop *l, struct wlr_session **session)
{
	__typeof__(&wlr_backend_autocreate) real = dlsym(RTLD_NEXT, "wlr_backend_autocreate");
	loop = l;
	return root = real(l, session);
}

bool wlr_backend_start(struct wlr_backend *backend)
{
	__typeof__(&wlr_backend_start) real = dlsym(RTLD_NEXT, "wlr_backend_start");
	bool ok = real(backend);
	if (!ok || backend != root) return ok;
	unsetenv("LD_PRELOAD");
	internal_keyd = getenv("EXPECT_INTERNAL") != NULL;
	add_key(&builtin, "Built-in keyboard");
	add_key(&usb, "USB keyboard");
	add_key(&buttons, "Case buttons");
	add_key(&keyd, "keyd virtual keyboard");
	static const struct wlr_pointer_impl pointer_impl = { .name = "fixture" };
	static const struct wlr_switch_impl switch_impl = { .name = "fixture" };
	static const struct wlr_touch_impl touch_impl = { .name = "fixture" };
	wlr_pointer_init(&pad, &pointer_impl, "Touchpad");
	wlr_pointer_init(&bluetooth, &pointer_impl, "Bluetooth touchpad");
	wlr_touch_init(&screen, &touch_impl, "Screen");
	wlr_switch_init(&hinge, &switch_impl, "Tablet switch");
	wl_signal_emit_mutable(&root->events.new_input, &pad.base);
	wl_signal_emit_mutable(&root->events.new_input, &bluetooth.base);
	wl_signal_emit_mutable(&root->events.new_input, &screen.base);
	wl_signal_emit_mutable(&root->events.new_input, &hinge.base);
	timer = wl_event_loop_add_timer(loop, verify, NULL);
	wl_event_source_timer_update(timer, 100);
	return true;
}
