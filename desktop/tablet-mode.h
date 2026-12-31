/* SPDX-License-Identifier: GPL-2.0-only */
/* Included at the bottom of src/seat.c.
 *
 * Convertible tablet-mode & touch activity state for LumenStep:
 *   - Tracks physical WLR_INPUT_DEVICE_SWITCH (TABLET_MODE) switches
 *   - Tracks touch devices, the physical (non-virtual) keyboard count and how
 *     many of those have letters: a power button and a lid are keyboards too
 *   - Tracks last input kind ("touch", "keyboard", "pointer")
 *   - Publishes atomic 0600 $XDG_RUNTIME_DIR/lumen-tablet-state.json and
 *     streams newline JSON over $XDG_RUNTIME_DIR/lumen-tablet.sock
 *   - Accepts same-UID requests: status, set_tablet_mode (enabled, has_touch
 *     and keyboard, for tests), touch_ping, dock_reveal
 */
#include <ctype.h>
#include <errno.h>
#include <fcntl.h>
#include <limits.h>
#include <linux/input-event-codes.h>
#include <stdbool.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <strings.h>
#include <sys/socket.h>
#include <sys/stat.h>
#include <sys/un.h>
#include <unistd.h>
#include <wlr/types/wlr_layer_shell_v1.h>
#include <wlr/types/wlr_output.h>

#include "layers.h"
#include "fold-input.h"
#include "fold-posture.h"

#define LUMEN_TABLET_MAX_CLIENTS 8
#define LUMEN_TABLET_RX_MAX 1024

struct lumen_tablet_client {
	int fd;
	struct wl_event_source *source;
	char rx[LUMEN_TABLET_RX_MAX];
	size_t rx_len;
};

static struct {
	struct server *server;
	int listen_fd;
	struct wl_event_source *listen_source;
	struct lumen_tablet_client clients[LUMEN_TABLET_MAX_CLIENTS];
	char socket_path[sizeof(((struct sockaddr_un *)0)->sun_path)];
	char state_path[PATH_MAX];
	char *last_json;

	struct lumen_fold_posture posture;
	bool watching, suppress;
	bool has_touch;
	bool has_tablet_switch;
	bool tablet_mode;
	bool test_override;
	bool test_has_touch;
	bool test_tablet_mode;
	bool test_keyboard;
	int physical_keyboards;
	int typing_keyboards;
	char last_input[16];
	bool back_both;
	uint64_t dismiss_seq;
	uint64_t touch_seq;
	uint64_t key_seq;
} g_tab = {
	.listen_fd = -1,
	.last_input = "pointer",
};

static bool
lumen_tablet_is_internal_name(const char *name)
{
	if (!name || !*name) {
		return false;
	}
	return !strncasecmp(name, "eDP-", 4)
		|| !strncasecmp(name, "DSI-", 4)
		|| !strncasecmp(name, "LVDS-", 5)
		|| !strncasecmp(name, "DPI-", 4)
		|| !strcasecmp(name, "eDP")
		|| !strcasecmp(name, "DSI")
		|| !strcasecmp(name, "LVDS")
		|| !strcasecmp(name, "DPI");
}

struct wlr_output *
lumen_tablet_default_touch_output(struct server *server)
{
	if (!server) {
		return NULL;
	}
	struct output *out;
	struct output *single = NULL;
	int usable = 0;
	wl_list_for_each(out, &server->outputs, link) {
		if (!output_is_usable(out)) {
			continue;
		}
		if (lumen_tablet_is_internal_name(out->wlr_output->name)) {
			return out->wlr_output;
		}
		single = out;
		usable++;
	}
	return usable == 1 && single ? single->wlr_output : NULL;
}

/* A keyboard to type on. The buttons of a tablet's case are keyboards without letters. */
static bool
lumen_tablet_types_text(struct wlr_input_device *dev)
{
	if (!wlr_input_device_is_libinput(dev)) {
		return true;
	}
	struct libinput_device *ldev = wlr_libinput_get_device_handle(dev);
	return !ldev || libinput_device_keyboard_has_key(ldev, KEY_Q) > 0;
}

static void
lumen_tablet_refresh_counts(struct server *server)
{
	if (!server) {
		return;
	}
	bool has_touch = false;
	bool has_switch = false;
	bool tablet_on = false;
	int phys_kb = 0;
	int typing_kb = 0;

	struct input *input;
	wl_list_for_each(input, &server->seat.inputs, link) {
		if (!input->wlr_input_device) {
			continue;
		}
		switch (input->wlr_input_device->type) {
		case WLR_INPUT_DEVICE_TOUCH:
			has_touch = true;
			break;
		case WLR_INPUT_DEVICE_KEYBOARD: {
			struct keyboard *kb = (struct keyboard *)input;
			if (!kb->is_virtual) {
				phys_kb++;
				if (!input->fold_blocked && lumen_tablet_types_text(input->wlr_input_device)) {
					typing_kb++;
				}
			}
			break;
		}
		case WLR_INPUT_DEVICE_SWITCH:
			if (input->is_tablet_switch) {
				has_switch = true;
				if (input->tablet_switch_on) {
					tablet_on = true;
				}
			}
			break;
		default:
			break;
		}
	}
	g_tab.has_touch = has_touch;
	g_tab.has_tablet_switch = has_switch;
	g_tab.tablet_mode = tablet_on;
	g_tab.physical_keyboards = phys_kb;
	g_tab.typing_keyboards = typing_kb;
}

bool
lumen_tablet_edges(bool *both)
{
	*both = g_tab.back_both;
	if (g_tab.test_override) {
		return g_tab.test_tablet_mode || (g_tab.test_has_touch && !g_tab.test_keyboard);
	}
	return g_tab.tablet_mode || (g_tab.has_touch && !g_tab.typing_keyboards);
}

static int
lumen_tablet_format_json(char *buf, size_t cap)
{
	bool has_touch = g_tab.test_override ? g_tab.test_has_touch : g_tab.has_touch;
	bool tablet_mode = g_tab.test_override ? g_tab.test_tablet_mode : g_tab.tablet_mode;
	bool has_switch = g_tab.test_override ? true : g_tab.has_tablet_switch;
	int typing = g_tab.test_override ? g_tab.test_keyboard : g_tab.typing_keyboards;
	return snprintf(buf, cap,
		"{\"type\":\"tablet\",\"has_touch\":%s,\"has_tablet_switch\":%s,"
		"\"tablet_mode\":%s,\"physical_keyboards\":%d,\"typing_keyboards\":%d,"
		"\"last_input\":\"%s\",\"dismiss_seq\":%llu,"
		"\"touch_seq\":%llu,\"key_seq\":%llu}\n",
		has_touch ? "true" : "false",
		has_switch ? "true" : "false",
		tablet_mode ? "true" : "false",
		g_tab.physical_keyboards,
		typing,
		g_tab.last_input[0] ? g_tab.last_input : "pointer",
		(unsigned long long)g_tab.dismiss_seq,
		(unsigned long long)g_tab.touch_seq,
		(unsigned long long)g_tab.key_seq);
}

static void
lumen_tablet_send_fd(int fd, const char *data, size_t len)
{
	size_t off = 0;
	while (off < len) {
		ssize_t n = send(fd, data + off, len - off, MSG_NOSIGNAL);
		if (n < 0) {
			if (errno == EINTR) {
				continue;
			}
			break;
		}
		if (n == 0) {
			break;
		}
		off += (size_t)n;
	}
}

static void
lumen_tablet_drop_client(struct lumen_tablet_client *c)
{
	if (c->source) {
		wl_event_source_remove(c->source);
		c->source = NULL;
	}
	if (c->fd >= 0) {
		close(c->fd);
		c->fd = -1;
	}
	c->rx_len = 0;
}

static void
lumen_tablet_write_state(const char *json, size_t len)
{
	if (!g_tab.state_path[0]) {
		return;
	}
	if (g_tab.last_json && strlen(g_tab.last_json) == len
			&& memcmp(g_tab.last_json, json, len) == 0) {
		return;
	}
	char tmp[PATH_MAX + 32];
	if (snprintf(tmp, sizeof(tmp), "%s.%ld.tmp", g_tab.state_path, (long)getpid())
			>= (int)sizeof(tmp)) {
		return;
	}
	int fd = open(tmp, O_WRONLY | O_CREAT | O_TRUNC, 0600);
	if (fd < 0) {
		return;
	}
	fcntl(fd, F_SETFD, FD_CLOEXEC);
	size_t off = 0;
	bool ok = true;
	while (off < len) {
		ssize_t w = write(fd, json + off, len - off);
		if (w <= 0) {
			if (w < 0 && errno == EINTR) {
				continue;
			}
			ok = false;
			break;
		}
		off += (size_t)w;
	}
	if (close(fd) != 0 || !ok || rename(tmp, g_tab.state_path) != 0) {
		unlink(tmp);
		return;
	}
	char *copy = malloc(len + 1);
	if (copy) {
		memcpy(copy, json, len);
		copy[len] = '\0';
		free(g_tab.last_json);
		g_tab.last_json = copy;
	}
}

static void
lumen_tablet_publish(struct server *server)
{
	if (!getenv("LUMEN_SESSION")) {
		return;
	}
	if (server) {
		lumen_tablet_refresh_counts(server);
	}
	char buf[512];
	int n = lumen_tablet_format_json(buf, sizeof(buf));
	if (n <= 0 || n >= (int)sizeof(buf)) {
		return;
	}
	lumen_tablet_write_state(buf, (size_t)n);
	for (int i = 0; i < LUMEN_TABLET_MAX_CLIENTS; i++) {
		if (g_tab.clients[i].fd >= 0) {
			lumen_tablet_send_fd(g_tab.clients[i].fd, buf, (size_t)n);
		}
	}
}

void
lumen_tablet_dismiss_keyboard(struct server *server)
{
	g_tab.dismiss_seq++;
	lumen_tablet_publish(server);
}

/* Folding affects input only. Leave the physical tablet switch, the
 * shell's policy and the test override independent of the hinge angle. */
static void
fold_cancel(void *data)
{
	struct server *server = data;
	lumen_fold_cancel_contacts(&server->seat);
}

static void
fold_changed(void *data, bool suppress)
{
	struct server *server = data;
	g_tab.suppress = suppress;
	struct input *input;
	wl_list_for_each(input, &server->seat.inputs, link)
		fold_set_input(input, suppress);
	if (suppress) fold_cancel(server);
	lumen_tablet_publish(server);
}

void
lumen_tablet_devices_changed(struct server *server)
{
	if (!g_tab.server || !getenv("LUMEN_SESSION")) return;
	bool had_switch = g_tab.has_tablet_switch;
	lumen_tablet_refresh_counts(server);
	struct input *input;
	wl_list_for_each(input, &server->seat.inputs, link) {
		if (input->fold_checked) continue;
		input->fold_checked = true;
		if (!wlr_input_device_is_libinput(input->wlr_input_device)) continue;
		if (!g_tab.watching) {
			g_tab.watching = true;
			lumen_fold_posture_init_at(&g_tab.posture, server->wl_event_loop, fold_changed, server, NULL);
			g_tab.posture.reopening = fold_cancel;
		}
		input->fold_internal = fold_device(input->wlr_input_device);
		fold_set_input(input, g_tab.suppress);
	}
	if (g_tab.watching && g_tab.posture.timer) {
		if (!had_switch && g_tab.has_tablet_switch && server->session
				&& getenv("LUMEN_INSTALLED") && !getenv("WLR_BACKENDS")) {
			lumen_fold_start_reader(&g_tab.posture, server->wl_event_loop, "/sys/bus/iio/devices");
		} else if (had_switch && !g_tab.has_tablet_switch) {
			lumen_fold_stop_reader(&g_tab.posture);
			g_tab.posture.angle_until = 0;
			lumen_fold_update(&g_tab.posture, lumen_fold_clock());
		}
		lumen_fold_posture_switch(&g_tab.posture, g_tab.has_tablet_switch, g_tab.tablet_mode);
	}
	lumen_tablet_publish(server);
}

void
lumen_tablet_note_touch(struct server *server, bool non_osk)
{
	bool changed = strcmp(g_tab.last_input, "touch") != 0 || non_osk;
	snprintf(g_tab.last_input, sizeof(g_tab.last_input), "%s", "touch");
	if (non_osk) {
		g_tab.touch_seq++;
	}
	if (changed) {
		lumen_tablet_publish(server);
	}
}

void
lumen_tablet_note_physical_key(struct server *server)
{
	snprintf(g_tab.last_input, sizeof(g_tab.last_input), "%s", "keyboard");
	g_tab.key_seq++;
	lumen_tablet_publish(server);
}

void
lumen_tablet_note_pointer(struct server *server)
{
	if (strcmp(g_tab.last_input, "pointer") != 0) {
		snprintf(g_tab.last_input, sizeof(g_tab.last_input), "%s", "pointer");
		lumen_tablet_publish(server);
	}
}

static const char *
lumen_tab_json_value(const char *json, const char *key)
{
	char pat[64];
	int n = snprintf(pat, sizeof(pat), "\"%s\"", key);
	if (n <= 0 || n >= (int)sizeof(pat)) {
		return NULL;
	}
	const char *p = json;
	while ((p = strstr(p, pat)) != NULL) {
		p += n;
		while (*p && isspace((unsigned char)*p)) {
			p++;
		}
		if (*p != ':') {
			continue;
		}
		p++;
		while (*p && isspace((unsigned char)*p)) {
			p++;
		}
		return p;
	}
	return NULL;
}

static bool
lumen_tab_json_bool(const char *json, const char *key, bool *out)
{
	const char *v = lumen_tab_json_value(json, key);
	if (!v) {
		return false;
	}
	if (!strncmp(v, "true", 4)) {
		*out = true;
		return true;
	}
	if (!strncmp(v, "false", 5)) {
		*out = false;
		return true;
	}
	return false;
}

static void
lumen_tablet_handle_line(struct lumen_tablet_client *c, const char *line)
{
	if (strstr(line, "\"status\"")) {
		char buf[512];
		int n = lumen_tablet_format_json(buf, sizeof(buf));
		if (n > 0 && n < (int)sizeof(buf)) {
			lumen_tablet_send_fd(c->fd, buf, (size_t)n);
		}
		return;
	}
	if (strstr(line, "\"set_tablet_mode\"")) {
		bool enabled = g_tab.test_tablet_mode;
		bool has_touch = g_tab.test_has_touch;
		bool keyboard = true;
		lumen_tab_json_bool(line, "enabled", &enabled);
		if (!lumen_tab_json_bool(line, "has_touch", &has_touch)) {
			has_touch = enabled || g_tab.has_touch;
		}
		lumen_tab_json_bool(line, "keyboard", &keyboard);
		g_tab.test_override = true;
		g_tab.test_keyboard = keyboard;
		g_tab.test_tablet_mode = enabled;
		g_tab.test_has_touch = has_touch;
		lumen_tablet_publish(g_tab.server);
		return;
	}
	if (lumen_tab_json_bool(line, "back_both", &g_tab.back_both)) {
		return;
	}
	const char *dock_output = lumen_tab_json_value(line, "dock_reveal");
	if (dock_output && *dock_output == '"') {
		bool reveal;
		if (!lumen_tab_json_bool(line, "reveal", &reveal)) {
			return;
		}
		struct output *output;
		wl_list_for_each(output, &g_tab.server->outputs, link) {
			const char *name = output->wlr_output->name;
			size_t len = strlen(name);
			if (!strncmp(dock_output + 1, name, len) && dock_output[len + 1] == '"') {
				lumen_dock_reveal(output, reveal);
				break;
			}
		}
		return;
	}
	if (strstr(line, "\"touch_ping\"")) {
		lumen_tablet_note_touch(g_tab.server, true);
		return;
	}
}

static int
lumen_tablet_client_readable(int fd, uint32_t mask, void *data)
{
	struct lumen_tablet_client *c = data;
	/* One that asks and hangs up at once is still read: the end of it comes as no bytes. */
	if ((mask & (WL_EVENT_HANGUP | WL_EVENT_ERROR)) && !(mask & WL_EVENT_READABLE)) {
		lumen_tablet_drop_client(c);
		return 0;
	}
	char tmp[256];
	ssize_t n = recv(fd, tmp, sizeof(tmp), 0);
	if (n <= 0) {
		if (n < 0 && (errno == EINTR || errno == EAGAIN)) {
			return 0;
		}
		lumen_tablet_drop_client(c);
		return 0;
	}
	for (ssize_t i = 0; i < n; i++) {
		char ch = tmp[i];
		if (ch == '\n') {
			c->rx[c->rx_len] = '\0';
			if (c->rx_len > 0) {
				lumen_tablet_handle_line(c, c->rx);
			}
			c->rx_len = 0;
		} else if (c->rx_len + 1 < sizeof(c->rx)) {
			c->rx[c->rx_len++] = ch;
		} else {
			c->rx_len = 0;
		}
	}
	return 0;
}

static int
lumen_tablet_accept(int fd, uint32_t mask, void *data)
{
	(void)mask;
	struct server *server = data;
	int cfd = accept(fd, NULL, NULL);
	if (cfd < 0) {
		return 0;
	}
	int flags = fcntl(cfd, F_GETFL, 0);
	if (flags >= 0) {
		fcntl(cfd, F_SETFL, flags | O_NONBLOCK);
	}
	fcntl(cfd, F_SETFD, FD_CLOEXEC);
	int slot = -1;
	for (int i = 0; i < LUMEN_TABLET_MAX_CLIENTS; i++) {
		if (g_tab.clients[i].fd < 0) {
			slot = i;
			break;
		}
	}
	if (slot < 0) {
		close(cfd);
		return 0;
	}
	g_tab.clients[slot].fd = cfd;
	g_tab.clients[slot].rx_len = 0;
	g_tab.clients[slot].source = wl_event_loop_add_fd(
		server->wl_event_loop, cfd, WL_EVENT_READABLE,
		lumen_tablet_client_readable, &g_tab.clients[slot]);
	if (!g_tab.clients[slot].source) {
		close(cfd);
		g_tab.clients[slot].fd = -1;
		return 0;
	}
	char buf[512];
	int n = lumen_tablet_format_json(buf, sizeof(buf));
	if (n > 0 && n < (int)sizeof(buf)) {
		lumen_tablet_send_fd(cfd, buf, (size_t)n);
	}
	return 0;
}

void
lumen_tablet_init(struct server *server)
{
	g_tab.server = server;
	for (int i = 0; i < LUMEN_TABLET_MAX_CLIENTS; i++) {
		g_tab.clients[i].fd = -1;
		g_tab.clients[i].source = NULL;
	}
	if (!getenv("LUMEN_SESSION")) {
		return;
	}
	const char *run = getenv("XDG_RUNTIME_DIR");
	if (!run || !*run) {
		return;
	}
	int n1 = snprintf(g_tab.socket_path, sizeof(g_tab.socket_path), "%s/lumen-tablet.sock", run);
	int n2 = snprintf(g_tab.state_path, sizeof(g_tab.state_path), "%s/lumen-tablet-state.json", run);
	if (n1 <= 0 || n1 >= (int)sizeof(g_tab.socket_path)
			|| n2 <= 0 || n2 >= (int)sizeof(g_tab.state_path)) {
		g_tab.socket_path[0] = '\0';
		g_tab.state_path[0] = '\0';
		return;
	}
	unlink(g_tab.socket_path);
	int fd = socket(AF_UNIX, SOCK_STREAM | SOCK_NONBLOCK | SOCK_CLOEXEC, 0);
	if (fd < 0) {
		return;
	}
	struct sockaddr_un addr = { .sun_family = AF_UNIX };
	snprintf(addr.sun_path, sizeof(addr.sun_path), "%s", g_tab.socket_path);
	if (bind(fd, (struct sockaddr *)&addr, sizeof(addr)) != 0) {
		close(fd);
		return;
	}
	chmod(g_tab.socket_path, 0600);
	if (listen(fd, 8) != 0) {
		close(fd);
		unlink(g_tab.socket_path);
		return;
	}
	g_tab.listen_fd = fd;
	g_tab.listen_source = wl_event_loop_add_fd(
		server->wl_event_loop, fd, WL_EVENT_READABLE, lumen_tablet_accept, server);
	lumen_tablet_publish(server);
}

void
lumen_tablet_finish(struct server *server)
{
	(void)server;
	g_tab.server = NULL;
	if (g_tab.watching) lumen_fold_posture_finish(&g_tab.posture);
	for (int i = 0; i < LUMEN_TABLET_MAX_CLIENTS; i++) {
		lumen_tablet_drop_client(&g_tab.clients[i]);
	}
	if (g_tab.listen_source) {
		wl_event_source_remove(g_tab.listen_source);
		g_tab.listen_source = NULL;
	}
	if (g_tab.listen_fd >= 0) {
		close(g_tab.listen_fd);
		g_tab.listen_fd = -1;
	}
	if (g_tab.socket_path[0]) {
		unlink(g_tab.socket_path);
		g_tab.socket_path[0] = '\0';
	}
	free(g_tab.last_json);
	g_tab.last_json = NULL;
}
