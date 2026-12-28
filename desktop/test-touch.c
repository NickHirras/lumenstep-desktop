// SPDX-License-Identifier: GPL-2.0-or-later
// A made-up touchscreen for the headless compositor of a test. No Wayland
// protocol lets a client send touches, so this is preloaded into labwc, where
// it adds one more input device to the backend. Fingers come as lines on
// $XDG_RUNTIME_DIR/test-touch: "down|move ID X Y" with X and Y from 0 to 1, or
// "up ID". Never packaged.
#define _GNU_SOURCE
#include <dlfcn.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/socket.h>
#include <sys/un.h>
#include <time.h>
#include <unistd.h>
#include <wayland-server-core.h>
#include <wlr/backend.h>
#include <wlr/interfaces/wlr_touch.h>

static const struct wlr_touch_impl impl = { .name = "test-touch" };
static struct wlr_touch touch;
static struct wl_event_loop *loop;
static struct wlr_backend *root;

static int receive(int fd, uint32_t mask, void *data)
{
	char line[128], kind[8];
	int id;
	double x = 0, y = 0;
	(void)mask; (void)data;
	ssize_t n = recv(fd, line, sizeof(line) - 1, MSG_DONTWAIT);
	if (n <= 0) return 0;
	line[n] = 0;
	if (sscanf(line, "%7s %d %lf %lf", kind, &id, &x, &y) < 2) return 0;
	struct timespec now;
	clock_gettime(CLOCK_MONOTONIC, &now);
	uint32_t ms = now.tv_sec * 1000 + now.tv_nsec / 1000000;
	if (!strcmp(kind, "down")) {
		struct wlr_touch_down_event e = { &touch, ms, id, x, y };
		wl_signal_emit_mutable(&touch.events.down, &e);
	} else if (!strcmp(kind, "move")) {
		struct wlr_touch_motion_event e = { &touch, ms, id, x, y };
		wl_signal_emit_mutable(&touch.events.motion, &e);
	} else {
		struct wlr_touch_up_event e = { &touch, ms, id };
		wl_signal_emit_mutable(&touch.events.up, &e);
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
	return ok;
}
