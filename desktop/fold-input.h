/* SPDX-License-Identifier: GPL-2.0-only */
/* Included by tablet-mode.h. Treat an unknown device as external. */
#include <glib.h>
#include <libudev.h>
#include <time.h>
#include <wlr/interfaces/wlr_keyboard.h>

/* The public libinput API doesn't expose AttrKeyboardIntegration. Only
 * recognize an explicit, local declaration for the remapper. A wildcard
 * keyd setup may merge external keyboards into the very same event node. */
static bool
fold_internal_remapper(struct libinput_device *ld)
{
	g_autoptr(GKeyFile) file = g_key_file_new();
	if (!g_key_file_load_from_file(file, "/etc/libinput/local-overrides.quirks",
			G_KEY_FILE_NONE, NULL)) return false;
	g_auto(GStrv) groups = g_key_file_get_groups(file, NULL);
	bool found = false;
	for (char **g = groups; *g; ++g) {
		g_autofree char *integration = g_key_file_get_string(file, *g, "AttrKeyboardIntegration", NULL);
		if (!integration) continue;
		g_autofree char *name = g_key_file_get_string(file, *g, "MatchName", NULL);
		if (name && !g_pattern_match_simple(name, "keyd virtual keyboard")) continue;
		gsize count = 0;
		g_auto(GStrv) keys = g_key_file_get_keys(file, *g, &count, NULL);
		g_autofree char *type = g_key_file_get_string(file, *g, "MatchUdevType", NULL);
		g_autofree char *vendor = g_key_file_get_string(file, *g, "MatchVendor", NULL);
		g_autofree char *product = g_key_file_get_string(file, *g, "MatchProduct", NULL);
		char vid[16], pid[16];
		snprintf(vid, sizeof(vid), "0x%04X", libinput_device_get_id_vendor(ld));
		snprintf(pid, sizeof(pid), "0x%04X", libinput_device_get_id_product(ld));
		if (found || count != 5 || g_strcmp0(name, "keyd virtual keyboard")
				|| g_strcmp0(type, "keyboard") || strcmp(integration, "internal")
				|| !vendor || g_ascii_strcasecmp(vendor, vid)
				|| !product || g_ascii_strcasecmp(product, pid)) return false;
		found = true;
	}
	return found;
}

static bool
fold_builtin(const char *integration, const char *bus, const char *path)
{
	if (integration) return !strcmp(integration, "internal");
	if (bus && *bus) {
		return !strcmp(bus, "i8042") || !strcmp(bus, "i2c")
			|| !strcmp(bus, "spi") || !strcmp(bus, "platform");
	}
	return path && !strstr(path, "/usb") && !strstr(path, "/bluetooth")
		&& (strstr(path, "/i2c-") || strstr(path, "/serio") || strstr(path, "/spi"));
}

static bool
fold_device(struct input *input)
{
	struct wlr_input_device *dev = input->wlr_input_device;
	if (!wlr_input_device_is_libinput(dev)) return false;
	struct libinput_device *ld = wlr_libinput_get_device_handle(dev);
	const char *prop;
	switch (dev->type) {
	case WLR_INPUT_DEVICE_KEYBOARD:
		if (libinput_device_keyboard_has_key(ld, KEY_Q) <= 0) return false;
		prop = "ID_INPUT_KEYBOARD_INTEGRATION";
		break;
	case WLR_INPUT_DEVICE_POINTER: {
		enum lab_libinput_device_type type = device_type_from_wlr_device(dev);
		if (type != LAB_LIBINPUT_DEVICE_TOUCHPAD && type != LAB_LIBINPUT_DEVICE_STICK)
			return false;
		prop = "ID_INPUT_TOUCHPAD_INTEGRATION";
		break;
	}
	case WLR_INPUT_DEVICE_TOUCH:
		prop = "ID_INPUT_TOUCHSCREEN_INTEGRATION";
		break;
	default:
		return false;
	}
	struct udev_device *u = libinput_device_get_udev_device(ld);
	if (!u) return false;
	const char *integration = udev_device_get_property_value(u, prop);
	const char *path = udev_device_get_syspath(u);
	bool internal = fold_builtin(integration, udev_device_get_property_value(u, "ID_BUS"), path);
	if (!integration && dev->type == WLR_INPUT_DEVICE_KEYBOARD && path
			&& strstr(path, "/virtual/input/") && dev->name
			&& !strcmp(dev->name, "keyd virtual keyboard")) {
		internal = fold_internal_remapper(ld);
	}
	input->fold_padlock = internal && dev->type == WLR_INPUT_DEVICE_KEYBOARD
		&& !g_strcmp0(udev_device_get_property_value(u, "LUMENSTEP_PADLOCK"), "1");
	udev_device_unref(u);
	return internal;
}

/* Release held keys through wlroots so both the group and client lose
 * their modifiers and repeat. Duplicate releases from libinput are inert. */
static void
fold_release_keys(struct keyboard *keyboard)
{
	struct wlr_keyboard *kb = keyboard->wlr_keyboard;
	keyboard_cancel_keybind_repeat(keyboard);
	if (!kb->num_keycodes) return;
	keyboard_reset_current_keybind();
	struct timespec now;
	clock_gettime(CLOCK_MONOTONIC, &now);
	while (kb->num_keycodes) {
		struct wlr_keyboard_key_event release = {
			.time_msec = now.tv_sec * 1000 + now.tv_nsec / 1000000,
			.keycode = kb->keycodes[kb->num_keycodes - 1],
			.update_state = true,
			.state = WL_KEYBOARD_KEY_STATE_RELEASED,
		};
		wlr_keyboard_notify_key(kb, &release);
	}
}

static void
fold_set_input(struct input *input, bool suppress)
{
	struct wlr_input_device *dev = input->wlr_input_device;
	if (!input->fold_internal || dev->type == WLR_INPUT_DEVICE_TOUCH
			|| input->fold_blocked == suppress) return;
	struct libinput_device *ld = wlr_libinput_get_device_handle(dev);
	if (suppress) input->fold_restore = libinput_device_config_send_events_get_mode(ld);
	uint32_t mode = suppress ? LIBINPUT_CONFIG_SEND_EVENTS_DISABLED : input->fold_restore;
	if (libinput_device_config_send_events_set_mode(ld, mode) != LIBINPUT_CONFIG_STATUS_SUCCESS) {
		wlr_log(WLR_ERROR, "Cannot change send-events for built-in input");
		return;
	}
	input->fold_blocked = suppress;
	if (suppress && dev->type == WLR_INPUT_DEVICE_KEYBOARD)
		fold_release_keys((struct keyboard *)input);
}
