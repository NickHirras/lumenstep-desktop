// SPDX-License-Identifier: GPL-2.0-or-later
// A made-up touchscreen for the headless compositor of a test. No Wayland
// protocol lets a client send touches, so this is preloaded into labwc, where
// it adds one more input device to the backend. Fingers come as lines on
// $XDG_RUNTIME_DIR/test-touch: "down|move ID X Y" with X and Y from 0 to 1, or
// "up ID" or "cancel ID". With LUMEN_TEST_TABLET=1 the same socket also accepts pen-in,
// pen-out, axis, tip and lift followed by pressure (0..100), X, Y. "eraser-in" and
// "eraser-out" bring the other end of the pen, which the samples after it belong to, and
// "side 1|2 1|0" presses and lets go of the lower or the upper button on its side.
// With LUMEN_TEST_PINCH=1, "spread ID X Y X2 Y2" moves two contacts in one
// frame. "point 0 X Y" positions a simulated touchpad cursor and
// "pinch 0 0", "pinch 1 SCALE", "pinch 2 CANCELLED" drive its gesture.
// "wheel -1" and "wheel 1" send one vertical mouse wheel detent up or down.
// With LUMEN_TEST_NAV=1, "axis begin DELTA" and "axis update DELTA" send
// horizontal finger-scroll samples; "axis stop" ends the axis. "button
// back|forward" sends a mouse side button press and release.
// Never packaged.
#define _GNU_SOURCE
#include <dlfcn.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/socket.h>
#include <sys/un.h>
#include <time.h>
#include <unistd.h>
#include <linux/input-event-codes.h>
#include <wayland-server-core.h>
#include <wlr/backend.h>
#include <wlr/interfaces/wlr_touch.h>
#include <wlr/interfaces/wlr_pointer.h>
#include <wlr/interfaces/wlr_tablet_tool.h>

static const struct wlr_touch_impl impl = { .name = "test-touch" };
static struct wlr_touch touch;
static const struct wlr_pointer_impl pointer_impl = { .name = "test-touchpad" };
static struct wlr_pointer pointer;
static bool with_pinch;
static bool with_nav;
static const struct wlr_tablet_impl tablet_impl = { .name = "test-tablet" };
static struct wlr_tablet tablet;
static struct wlr_tablet_tool pen = {
	.type = WLR_TABLET_TOOL_TYPE_PEN, .tilt = true, .pressure = true
};
static struct wlr_tablet_tool eraser = {
	.type = WLR_TABLET_TOOL_TYPE_ERASER, .tilt = true, .pressure = true
};
static struct wlr_tablet_tool *tool = &pen;
static bool with_tablet;
static struct wl_event_loop *loop;
static struct wlr_backend *root;

static void tablet_sample(const char *kind, uint32_t ms, int pressure, double x, double y)
{
	if (!strcmp(kind, "pen-in") || !strcmp(kind, "pen-out")
			|| !strcmp(kind, "eraser-in") || !strcmp(kind, "eraser-out")) {
		tool = kind[0] == 'e' ? &eraser : &pen;
		struct wlr_tablet_tool_proximity_event e = {
			&tablet, tool, ms, x, y, !strcmp(strchr(kind, '-'), "-in")
		};
		wl_signal_emit_mutable(&tablet.events.proximity, &e);
	} else if (!strcmp(kind, "side")) {
		struct wlr_tablet_tool_button_event e = {
			&tablet, tool, ms, pressure == 2 ? BTN_STYLUS2 : BTN_STYLUS,
			x ? WLR_BUTTON_PRESSED : WLR_BUTTON_RELEASED
		};
		wl_signal_emit_mutable(&tablet.events.button, &e);
	} else if (!strcmp(kind, "axis")) {
		struct wlr_tablet_tool_axis_event e = {
			.tablet = &tablet, .tool = tool, .time_msec = ms,
			.updated_axes = WLR_TABLET_TOOL_AXIS_X | WLR_TABLET_TOOL_AXIS_Y |
				WLR_TABLET_TOOL_AXIS_PRESSURE | WLR_TABLET_TOOL_AXIS_TILT_X |
				WLR_TABLET_TOOL_AXIS_TILT_Y,
			.x = x, .y = y, .pressure = pressure / 100., .tilt_x = -14, .tilt_y = 12
		};
		wl_signal_emit_mutable(&tablet.events.axis, &e);
	} else if (!strcmp(kind, "tip") || !strcmp(kind, "lift")) {
		struct wlr_tablet_tool_tip_event e = {
			&tablet, tool, ms, x, y, !strcmp(kind, "tip")
		};
		wl_signal_emit_mutable(&tablet.events.tip, &e);
	}
}

static void pinch_sample(uint32_t ms, int phase, double value)
{
	if (phase == 0) {
		struct wlr_pointer_pinch_begin_event event = {
			.pointer = &pointer, .time_msec = ms, .fingers = 2,
		};
		wl_signal_emit_mutable(&pointer.events.pinch_begin, &event);
	} else if (phase == 1) {
		struct wlr_pointer_pinch_update_event event = {
			.pointer = &pointer, .time_msec = ms, .fingers = 2, .scale = value,
		};
		wl_signal_emit_mutable(&pointer.events.pinch_update, &event);
	} else if (phase == 2) {
		struct wlr_pointer_pinch_end_event event = {
			.pointer = &pointer, .time_msec = ms, .cancelled = value != 0,
		};
		wl_signal_emit_mutable(&pointer.events.pinch_end, &event);
	}
}

static void pointer_axis(uint32_t ms, double delta, bool wheel)
{
	struct wlr_pointer_axis_event event = {
		.pointer = &pointer, .time_msec = ms,
		.source = wheel ? WL_POINTER_AXIS_SOURCE_WHEEL : WL_POINTER_AXIS_SOURCE_FINGER,
		.orientation = wheel ? WL_POINTER_AXIS_VERTICAL_SCROLL : WL_POINTER_AXIS_HORIZONTAL_SCROLL,
		.relative_direction = WL_POINTER_AXIS_RELATIVE_DIRECTION_IDENTICAL,
		.delta = wheel ? 15 * delta : delta, .delta_discrete = wheel ? 120 * (int)delta : 0,
	};
	wl_signal_emit_mutable(&pointer.events.axis, &event);
	wl_signal_emit_mutable(&pointer.events.frame, &pointer);
}

static void nav_button(uint32_t ms, uint32_t button)
{
	struct wlr_pointer_button_event event = {
		.pointer = &pointer, .time_msec = ms, .button = button,
		.state = WL_POINTER_BUTTON_STATE_PRESSED,
	};
	wl_signal_emit_mutable(&pointer.events.button, &event);
	event.state = WL_POINTER_BUTTON_STATE_RELEASED;
	wl_signal_emit_mutable(&pointer.events.button, &event);
	wl_signal_emit_mutable(&pointer.events.frame, &pointer);
}

static int receive(int fd, uint32_t mask, void *data)
{
	char line[128], kind[16], action[16];
	int id;
	double x = 0, y = 0, x2, y2;
	(void)mask; (void)data;
	ssize_t n = recv(fd, line, sizeof(line) - 1, MSG_DONTWAIT);
	if (n <= 0) return 0;
	line[n] = 0;
	struct timespec now;
	clock_gettime(CLOCK_MONOTONIC, &now);
	uint32_t ms = now.tv_sec * 1000 + now.tv_nsec / 1000000;
	if (with_nav) {
		int parts = sscanf(line, "%15s %15s %lf", kind, action, &x);
		if (parts >= 2 && !strcmp(kind, "button")) {
			if (!strcmp(action, "back")) nav_button(ms, BTN_BACK);
			else if (!strcmp(action, "forward")) nav_button(ms, BTN_FORWARD);
			return 0;
		}
		if (parts >= 2 && !strcmp(kind, "axis")) {
			if (!strcmp(action, "stop")) pointer_axis(ms, 0, false);
			else if (parts == 3 && (!strcmp(action, "begin") || !strcmp(action, "update")))
				pointer_axis(ms, x, false);
			return 0;
		}
	}
	int fields = sscanf(line, "%15s %d %lf %lf %lf %lf", kind, &id, &x, &y, &x2, &y2);
	if (fields < 2) return 0;
	if ((with_pinch || with_nav) && !strcmp(kind, "point")) {
		struct wlr_pointer_motion_absolute_event event = {
			.pointer = &pointer, .time_msec = ms, .x = x, .y = y,
		};
		wl_signal_emit_mutable(&pointer.events.motion_absolute, &event);
		wl_signal_emit_mutable(&pointer.events.frame, &pointer);
		return 0;
	} else if (with_pinch && !strcmp(kind, "wheel") && (id == -1 || id == 1)) {
		pointer_axis(ms, id, true);
		return 0;
	} else if (with_pinch && !strcmp(kind, "pinch")) {
		pinch_sample(ms, id, x);
		return 0;
	} else if (with_pinch && fields == 6 && !strcmp(kind, "spread")) {
		struct wlr_touch_motion_event first = { &touch, ms, id, x, y };
		struct wlr_touch_motion_event second = { &touch, ms, id + 1, x2, y2 };
		wl_signal_emit_mutable(&touch.events.motion, &first);
		wl_signal_emit_mutable(&touch.events.motion, &second);
	} else if (!strcmp(kind, "down")) {
		struct wlr_touch_down_event e = { &touch, ms, id, x, y };
		wl_signal_emit_mutable(&touch.events.down, &e);
	} else if (!strcmp(kind, "move")) {
		struct wlr_touch_motion_event e = { &touch, ms, id, x, y };
		wl_signal_emit_mutable(&touch.events.motion, &e);
	} else if (!strcmp(kind, "up")) {
		struct wlr_touch_up_event e = { &touch, ms, id };
		wl_signal_emit_mutable(&touch.events.up, &e);
	} else if (!strcmp(kind, "cancel")) {
		struct wlr_touch_cancel_event e = { &touch, ms, id };
		wl_signal_emit_mutable(&touch.events.cancel, &e);
	} else {
		if (with_tablet) tablet_sample(kind, ms, id, x, y);
		return 0;
	}
	wl_signal_emit_mutable(&touch.events.frame, NULL);
	return 0;
}

struct wlr_backend *wlr_backend_autocreate(struct wl_event_loop *l, struct wlr_session **session)
{
	struct wlr_backend *(*real)(struct wl_event_loop *, struct wlr_session **) =
		dlsym(RTLD_NEXT, "wlr_backend_autocreate");
	loop = l;
	return root = real(l, session);
}

bool wlr_backend_start(struct wlr_backend *backend)
{
	bool (*real)(struct wlr_backend *) = dlsym(RTLD_NEXT, "wlr_backend_start");
	bool ok = real(backend);
	if (!ok || backend != root) return ok;
	unsetenv("LD_PRELOAD");
	struct sockaddr_un at = { .sun_family = AF_UNIX };
	snprintf(at.sun_path, sizeof(at.sun_path), "%s/test-touch", getenv("XDG_RUNTIME_DIR"));
	int fd = socket(AF_UNIX, SOCK_DGRAM | SOCK_CLOEXEC, 0);
	if (fd < 0 || bind(fd, (struct sockaddr *)&at, sizeof(at))) abort();
	wl_event_loop_add_fd(loop, fd, WL_EVENT_READABLE, receive, NULL);
	wlr_touch_init(&touch, &impl, "Test touchscreen");
	wl_signal_emit_mutable(&backend->events.new_input, &touch.base);
	const char *pinch_enabled = getenv("LUMEN_TEST_PINCH");
	with_pinch = pinch_enabled && !strcmp(pinch_enabled, "1");
	const char *nav_enabled = getenv("LUMEN_TEST_NAV");
	with_nav = nav_enabled && !strcmp(nav_enabled, "1");
	if (with_pinch || with_nav) {
		wlr_pointer_init(&pointer, &pointer_impl, "Test touchpad");
		wl_signal_emit_mutable(&backend->events.new_input, &pointer.base);
	}
	const char *enabled = getenv("LUMEN_TEST_TABLET");
	with_tablet = enabled && !strcmp(enabled, "1");
	if (with_tablet) {
		wlr_tablet_init(&tablet, &tablet_impl, "Test tablet");
		wl_signal_init(&pen.events.destroy);
		wl_signal_init(&eraser.events.destroy);
		tablet.width_mm = 300;
		tablet.height_mm = 180;
		wl_signal_emit_mutable(&backend->events.new_input, &tablet.base);
	}
	return ok;
}
