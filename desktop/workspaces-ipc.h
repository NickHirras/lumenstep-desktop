/* SPDX-License-Identifier: GPL-2.0-only */
/* Included at the bottom of src/workspaces.c.
 *
 * Dynamic virtual desktops (1..8) for LumenStep:
 *   - Calm single-desk start ("Workspace 1")
 *   - Create, rename, switch, non-destructive remove (never closes windows;
 *     preserves non-conflicting tile groups on target workspace)
 *   - Safe window migration with automatic split unpairing when moving a
 *     single tiled member
 *   - Omnipresent PiP support with optional per-workspace pin
 *   - Multi-client UNIX socket ($XDG_RUNTIME_DIR/lumen-workspaces.sock)
 *     and atomic JSON state file ($XDG_RUNTIME_DIR/lumen-workspaces)
 */
#include <ctype.h>
#include <errno.h>
#include <fcntl.h>
#include <limits.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <strings.h>
#include <sys/socket.h>
#include <sys/stat.h>
#include <sys/un.h>
#include <unistd.h>
#include <wlr/types/wlr_xdg_shell.h>
#include "common/buf.h"
#include "tile-geometry.h"

#define LUMEN_WORKSPACES_MAX 8
#define LUMEN_WS_MAX_CLIENTS 8
#define LUMEN_WS_RX_MAX 2048
#define LUMEN_WS_NAME_MAX 32

struct lumen_ws_client {
	int fd;
	struct wl_event_source *source;
	char rx[LUMEN_WS_RX_MAX];
	size_t rx_len;
};

static struct {
	struct server *server;
	int listen_fd;
	struct wl_event_source *listen_source;
	struct lumen_ws_client clients[LUMEN_WS_MAX_CLIENTS];
	char socket_path[sizeof(((struct sockaddr_un *)0)->sun_path)];
	char state_path[PATH_MAX];
	char *last_json;
	uint32_t next_id;
	int last_from;
	int last_to;
	int last_dir;
	bool last_reduced_motion;
	unsigned switch_seq;
} g_ws;

static bool
lumen_ws_reduced_motion(void)
{
	const char *env = getenv("LUMEN_REDUCED_MOTION");
	if (env && *env && strcmp(env, "0") && strcasecmp(env, "no")
			&& strcasecmp(env, "false")) {
		return true;
	}
	const char *run = getenv("XDG_RUNTIME_DIR");
	if (run && *run) {
		char path[PATH_MAX];
		int n = snprintf(path, sizeof(path), "%s/lumen-reduced-motion", run);
		if (n > 0 && n < (int)sizeof(path) && access(path, F_OK) == 0) {
			return true;
		}
	}
	return false;
}

static uint32_t
lumen_ws_alloc_id(void)
{
	if (!g_ws.next_id) {
		g_ws.next_id = 1;
	}
	return g_ws.next_id++;
}

static void
lumen_ws_buf_json_str(struct buf *b, const char *s)
{
	buf_add_char(b, '"');
	for (const unsigned char *p = (const unsigned char *)(s ? s : ""); *p; p++) {
		if (*p == '"' || *p == '\\') {
			buf_add_char(b, '\\');
			buf_add_char(b, (char)*p);
		} else if (*p < 0x20) {
			buf_add_fmt(b, "\\u%04x", *p);
		} else {
			buf_add_char(b, (char)*p);
		}
	}
	buf_add_char(b, '"');
}

static bool
lumen_ws_sanitize_name(const char *raw, char out[LUMEN_WS_NAME_MAX + 1])
{
	if (!raw) {
		return false;
	}
	while (*raw && isspace((unsigned char)*raw)) {
		raw++;
	}
	size_t len = 0;
	for (const unsigned char *p = (const unsigned char *)raw; *p; p++) {
		if (*p < 0x20 || *p == 0x7f) {
			continue;
		}
		if (len >= LUMEN_WS_NAME_MAX) {
			break;
		}
		out[len++] = (char)*p;
	}
	while (len > 0 && isspace((unsigned char)out[len - 1])) {
		len--;
	}
	/* Don't split a trailing UTF-8 multibyte sequence if truncated. */
	if (len == LUMEN_WS_NAME_MAX) {
		size_t orig_len = len;
		while (len > 0 && ((unsigned char)out[len - 1] & 0xC0) == 0x80) {
			len--;
		}
		if (len > 0 && ((unsigned char)out[len - 1] & 0x80) != 0) {
			unsigned char lead = (unsigned char)out[len - 1];
			size_t expected = (lead & 0xE0) == 0xC0 ? 2 :
				(lead & 0xF0) == 0xE0 ? 3 :
				(lead & 0xF8) == 0xF0 ? 4 : 1;
			if (orig_len - (len - 1) < expected) {
				len--;
			} else {
				len = orig_len;
			}
		} else {
			len = orig_len;
		}
	}
	out[len] = '\0';
	return len > 0;
}

int
lumen_workspace_count(struct server *server)
{
	if (!server) {
		return 0;
	}
	return wl_list_length(&server->workspaces.all);
}

int
lumen_workspace_index(struct server *server, struct workspace *target)
{
	if (!server || !target) {
		return 0;
	}
	int i = 0;
	struct workspace *ws;
	wl_list_for_each(ws, &server->workspaces.all, link) {
		if (ws == target) {
			return i;
		}
		i++;
	}
	return 0;
}

struct workspace *
lumen_workspace_at(struct server *server, int index)
{
	if (!server || index < 0) {
		return NULL;
	}
	int i = 0;
	struct workspace *ws;
	wl_list_for_each(ws, &server->workspaces.all, link) {
		if (i == index) {
			return ws;
		}
		i++;
	}
	return NULL;
}

static struct workspace *
lumen_workspace_by_id(struct server *server, uint32_t id)
{
	if (!server || !id) {
		return NULL;
	}
	struct workspace *ws;
	wl_list_for_each(ws, &server->workspaces.all, link) {
		if (ws->lumen_id == id) {
			return ws;
		}
	}
	return NULL;
}

static bool
lumen_ws_view_alive(struct view *v)
{
	if (!v || (!v->mapped && !v->minimized)) {
		return false;
	}
	if (v->type == LAB_XDG_SHELL_VIEW) {
		return v->surface && wlr_xdg_surface_try_from_wlr_surface(v->surface) != NULL;
	}
	return v->surface != NULL || v->mapped;
}

static int
lumen_workspace_window_count(struct server *server, struct workspace *ws,
		int *out_tiled)
{
	int count = 0;
	int tiled = 0;
	struct view *v;
	wl_list_for_each(v, &server->views, link) {
		if (!lumen_ws_view_alive(v) || v->workspace != ws
				|| v->visible_on_all_workspaces
				|| v != view_get_root(v)
				|| view_contains_window_type(v, NET_WM_WINDOW_TYPE_DIALOG)
				|| view_has_strut_partial(v)) {
			continue;
		}
		count++;
		if (v->tile.group) {
			tiled++;
		}
	}
	if (out_tiled) {
		*out_tiled = tiled;
	}
	return count;
}

static bool
lumen_ws_name_exists(struct server *server, const char *name)
{
	struct workspace *ws;
	wl_list_for_each(ws, &server->workspaces.all, link) {
		if (ws->name && !strcasecmp(ws->name, name)) {
			return true;
		}
	}
	return false;
}

static void
lumen_ws_record_switch(struct server *server, int from_idx, int to_idx)
{
	(void)server;
	g_ws.last_from = from_idx;
	g_ws.last_to = to_idx;
	g_ws.last_dir = to_idx > from_idx ? 1 : (to_idx < from_idx ? -1 : 0);
	g_ws.last_reduced_motion = lumen_ws_reduced_motion();
	g_ws.switch_seq++;
}

static void
lumen_ws_send_fd(int fd, const char *data, size_t len)
{
	if (fd < 0 || !data || !len) {
		return;
	}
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
lumen_ws_drop_client(struct lumen_ws_client *c)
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
lumen_ws_broadcast(const char *data, size_t len)
{
	for (int i = 0; i < LUMEN_WS_MAX_CLIENTS; i++) {
		if (g_ws.clients[i].fd >= 0) {
			lumen_ws_send_fd(g_ws.clients[i].fd, data, len);
		}
	}
}

static void
lumen_ws_build_state(struct server *server, struct buf *b)
{
	int count = lumen_workspace_count(server);
	int active_idx = lumen_workspace_index(server, server->workspaces.current);
	uint32_t active_id = server->workspaces.current ? server->workspaces.current->lumen_id : 0;
	bool reduced = lumen_ws_reduced_motion();

	buf_add_fmt(b,
		"{\"type\":\"state\",\"active\":%d,\"active_id\":%u,\"count\":%d,\"max\":%d,"
		"\"reduced_motion\":%s,"
		"\"last_switch\":{\"from\":%d,\"to\":%d,\"direction\":%d,\"reduced_motion\":%s,\"seq\":%u},"
		"\"workspaces\":[",
		active_idx, active_id, count, LUMEN_WORKSPACES_MAX,
		reduced ? "true" : "false",
		g_ws.last_from, g_ws.last_to, g_ws.last_dir,
		g_ws.last_reduced_motion ? "true" : "false",
		g_ws.switch_seq);

	int i = 0;
	struct workspace *ws;
	wl_list_for_each(ws, &server->workspaces.all, link) {
		int tiled = 0;
		int windows = lumen_workspace_window_count(server, ws, &tiled);
		if (i > 0) {
			buf_add_char(b, ',');
		}
		buf_add_fmt(b, "{\"index\":%d,\"number\":%d,\"id\":%u,\"name\":",
			i, i + 1, ws->lumen_id);
		lumen_ws_buf_json_str(b, ws->name ? ws->name : "Workspace");
		buf_add_fmt(b, ",\"active\":%s,\"windows\":%d,\"tiled\":%d}",
			ws == server->workspaces.current ? "true" : "false",
			windows, tiled);
		i++;
	}
	buf_add(b, "]}\n");
}

static void
lumen_ws_write_state_file(const char *data, size_t len)
{
	if (!g_ws.state_path[0]) {
		return;
	}
	char tmp[PATH_MAX + 32];
	if (snprintf(tmp, sizeof(tmp), "%s.%ld.tmp", g_ws.state_path, (long)getpid())
			>= (int)sizeof(tmp)) {
		return;
	}
	int fd = open(tmp, O_WRONLY | O_CREAT | O_TRUNC, 0600);
	if (fd < 0) {
		return;
	}
	size_t off = 0;
	while (off < len) {
		ssize_t w = write(fd, data + off, len - off);
		if (w <= 0) {
			if (w < 0 && errno == EINTR) {
				continue;
			}
			close(fd);
			unlink(tmp);
			return;
		}
		off += (size_t)w;
	}
	if (close(fd) != 0 || rename(tmp, g_ws.state_path) != 0) {
		unlink(tmp);
	}
}

void
lumen_workspaces_publish(struct server *server)
{
	if (!server || !g_ws.server || !getenv("LUMEN_SESSION")
			|| wl_list_empty(&server->workspaces.all)) {
		return;
	}
	struct buf b = BUF_INIT;
	lumen_ws_build_state(server, &b);
	if (!g_ws.last_json || strcmp(g_ws.last_json, b.data) != 0) {
		lumen_ws_write_state_file(b.data, (size_t)b.len);
		lumen_ws_broadcast(b.data, (size_t)b.len);
		char *copy = malloc((size_t)b.len + 1);
		if (copy) {
			memcpy(copy, b.data, (size_t)b.len + 1);
			free(g_ws.last_json);
			g_ws.last_json = copy;
		}
	}
	buf_reset(&b);
}

void
lumen_workspaces_toggle_popover(struct server *server)
{
	if (!server || !getenv("LUMEN_SESSION")) {
		return;
	}
	struct output *out = NULL;
	if (server->active_view && output_is_usable(server->active_view->output)) {
		out = server->active_view->output;
	}
	if (!out) {
		out = output_nearest_to_cursor(server);
	}
	if (!out || !output_is_usable(out)) {
		struct output *iter;
		wl_list_for_each(iter, &server->outputs, link) {
			if (output_is_usable(iter)) {
				out = iter;
				break;
			}
		}
	}
	const char *out_name = (out && out->wlr_output && out->wlr_output->name)
		? out->wlr_output->name : "";
	struct buf b = BUF_INIT;
	buf_add(&b, "{\"type\":\"popover\",\"toggle\":true,\"output\":");
	lumen_ws_buf_json_str(&b, out_name);
	buf_add(&b, "}\n");
	lumen_ws_broadcast(b.data, (size_t)b.len);
	buf_reset(&b);
}

struct workspace *
lumen_workspace_create(struct server *server, const char *name, bool switch_to)
{
	if (!server || lumen_workspace_count(server) >= LUMEN_WORKSPACES_MAX) {
		return NULL;
	}
	char clean[LUMEN_WS_NAME_MAX + 1];
	if (!lumen_ws_sanitize_name(name, clean)) {
		int n = lumen_workspace_count(server) + 1;
		for (int attempt = 0; attempt < 32; attempt++, n++) {
			snprintf(clean, sizeof(clean), "Workspace %d", n);
			if (!lumen_ws_name_exists(server, clean)) {
				break;
			}
		}
	}
	add_workspace(server, clean);
	struct workspace *ws = wl_container_of(server->workspaces.all.prev, ws, link);
	if (switch_to) {
		workspaces_switch_to(ws, /* update_focus */ true);
	}
	lumen_workspaces_publish(server);
	lumen_switcher_publish_windows(server);
	return ws;
}

bool
lumen_workspace_rename(struct server *server, struct workspace *ws, const char *name)
{
	if (!server || !ws) {
		return false;
	}
	char clean[LUMEN_WS_NAME_MAX + 1];
	if (!lumen_ws_sanitize_name(name, clean)) {
		return false;
	}
	if (!ws->name || strcmp(ws->name, clean) != 0) {
		free(ws->name);
		ws->name = xstrdup(clean);
		lab_cosmic_workspace_set_name(ws->cosmic_workspace, ws->name);
		lab_ext_workspace_set_name(ws->ext_workspace, ws->name);
	}
	lumen_workspaces_publish(server);
	return true;
}

static bool
lumen_ws_view_conflicts_on(struct server *server, struct view *m,
		struct workspace *target)
{
	if (!m->output || !output_is_usable(m->output)) {
		return false;
	}
	struct wlr_box area = output_usable_area_in_layout_coords(m->output);
	if (wlr_box_empty(&area)) {
		return false;
	}
	struct wlr_box m_box = tile_box(m->tile, area);
	struct view *other;
	wl_list_for_each(other, &server->views, link) {
		if (other == m || other->workspace != target || other->output != m->output
				|| !lumen_ws_view_alive(other)) {
			continue;
		}
		struct wlr_box overlap;
		if (other->tile.group) {
			struct wlr_box taken = tile_box(other->tile, area);
			if (wlr_box_intersection(&overlap, &taken, &m_box)) {
				return true;
			}
		} else if (view_is_tiled(other)
				&& wlr_box_intersection(&overlap, &other->pending, &m_box)) {
			return true;
		}
	}
	return false;
}

static void
lumen_ws_untile_to_floating(struct view *v)
{
	lumen_view_anim_cancel(v);
	view_invalidate_last_layout_geometry(v);
	view_set_untiled(v);
	if (!wlr_box_empty(&v->natural_geometry)) {
		view_apply_natural_geometry(v);
	} else {
		view_constrain_size_to_that_of_usable_area(v);
	}
}

bool
lumen_workspace_remove(struct server *server, struct workspace *ws)
{
	if (!server || !ws || lumen_workspace_count(server) <= 1) {
		return false;
	}
	struct workspace *target = ws->link.prev != &server->workspaces.all
		? wl_container_of(ws->link.prev, target, link)
		: wl_container_of(ws->link.next, target, link);
	if (!target || target == ws) {
		return false;
	}

	tile_reset();
	overlay_hide(&server->seat);

	/* Determine which tile groups on ws conflict with tiles already on target. */
	unsigned groups[32];
	bool conflict[32] = {0};
	int ngroups = 0;
	struct view *v;
	wl_list_for_each(v, &server->views, link) {
		if (v->workspace != ws || !v->tile.group || v->visible_on_all_workspaces
				|| !lumen_ws_view_alive(v)) {
			continue;
		}
		int gi = -1;
		for (int i = 0; i < ngroups; i++) {
			if (groups[i] == v->tile.group) {
				gi = i;
				break;
			}
		}
		if (gi < 0 && ngroups < 32) {
			gi = ngroups++;
			groups[gi] = v->tile.group;
		}
		if (gi >= 0 && !conflict[gi] && lumen_ws_view_conflicts_on(server, v, target)) {
			conflict[gi] = true;
		}
	}

	/* Never close or kill any view: migrate every window to target. */
	wl_list_for_each(v, &server->views, link) {
		if (v->workspace != ws) {
			continue;
		}
		if (v->visible_on_all_workspaces) {
			v->workspace = target;
			if (!view_is_always_on_top(v) && !view_is_always_on_bottom(v) && v->scene_tree) {
				wlr_scene_node_reparent(&v->scene_tree->node, target->tree);
			}
			continue;
		}
		if (v->tile.group) {
			bool drop_tile = false;
			for (int i = 0; i < ngroups; i++) {
				if (groups[i] == v->tile.group && conflict[i]) {
					drop_tile = true;
					break;
				}
			}
			if (drop_tile) {
				lumen_ws_untile_to_floating(v);
			}
		}
		v->workspace = target;
		if (view_is_always_on_top(v) && v->scene_tree) {
			wlr_scene_node_set_enabled(&v->scene_tree->node,
				v->mapped && !v->minimized && target == server->workspaces.current);
		} else if (!view_is_always_on_bottom(v) && v->scene_tree) {
			wlr_scene_node_reparent(&v->scene_tree->node, target->tree);
		}
	}

	if (server->workspaces.current == ws) {
		workspaces_switch_to(target, /* update_focus */ true);
	}
	if (server->workspaces.last == ws) {
		server->workspaces.last = target;
	}
	int new_active = lumen_workspace_index(server, server->workspaces.current);
	destroy_workspace(ws);
	g_ws.last_to = new_active;
	lumen_workspaces_publish(server);
	lumen_switcher_publish_windows(server);
	lumen_windows_publish(server);
	lumen_pip_cursor_publish_state(server);
	return true;
}

static void
lumen_ws_move_single(struct view *v, struct workspace *target, bool follow)
{
	v->workspace = target;
	if (view_is_always_on_top(v) && v->scene_tree) {
		bool visible = v->mapped && !v->minimized
			&& (v->visible_on_all_workspaces
				|| target == v->server->workspaces.current
				|| follow);
		wlr_scene_node_set_enabled(&v->scene_tree->node, visible);
	} else if (!view_is_always_on_bottom(v) && v->scene_tree) {
		wlr_scene_node_reparent(&v->scene_tree->node, target->tree);
	}
}

bool
lumen_view_move_to_workspace_safe(struct view *view, struct workspace *target,
		bool follow, bool preserve_tile)
{
	if (!view || !target) {
		return false;
	}
	struct server *server = view->server;
	struct workspace *src = view->workspace;

	if (view->pip.enabled && view->visible_on_all_workspaces && !preserve_tile) {
		/* Explicit user move pins the PiP surface to the destination desk. */
		view->visible_on_all_workspaces = false;
		if (view->ssd) {
			ssd_update_geometry(view->ssd);
		}
	}

	if (!preserve_tile && (view->tile.group || view_is_tiled(view))) {
		/* Automatic split-screen unpairing: untile moved window, keep siblings intact. */
		tile_reset();
		tile_clear_undo(src);
		lumen_ws_untile_to_floating(view);
	}

	lumen_ws_move_single(view, target, follow);
	struct view *child;
	wl_list_for_each(child, &server->views, link) {
		if (child != view && view_get_root(child) == view) {
			lumen_ws_move_single(child, target, follow);
		}
	}

	if (follow) {
		workspaces_switch_to(target, /* update_focus */ false);
		desktop_focus_view(view, /* raise */ true);
	} else if (server->active_view == view && target != server->workspaces.current) {
		desktop_focus_topmost_view(server);
	}

	lumen_workspaces_publish(server);
	lumen_switcher_publish_windows(server);
	lumen_windows_publish(server);
	lumen_pip_cursor_publish_state(server);
	return true;
}

void
lumen_workspace_go(struct server *server, const char *to, bool create)
{
	if (!server || !to || !*to) {
		return;
	}
	struct workspace *cur = server->workspaces.current;
	if (!cur) {
		return;
	}
	if (!strcasecmp(to, "next") || !strcasecmp(to, "right")) {
		struct workspace *target = get_next(cur, &server->workspaces.all, false);
		if (target) {
			workspaces_switch_to(target, true);
		} else if (create && lumen_workspace_count(server) < LUMEN_WORKSPACES_MAX) {
			int count = lumen_workspace_count(server);
			if (count == 1 || lumen_workspace_window_count(server, cur, NULL) > 0) {
				lumen_workspace_create(server, NULL, true);
			}
		}
		return;
	}
	if (!strcasecmp(to, "prev") || !strcasecmp(to, "left")) {
		struct workspace *target = get_prev(cur, &server->workspaces.all, false);
		if (target) {
			workspaces_switch_to(target, true);
		}
		return;
	}
	struct workspace *target = workspaces_find(cur, to, false);
	if (target) {
		workspaces_switch_to(target, true);
	}
}

void
lumen_workspace_send(struct server *server, struct view *view,
		const char *to, bool create, bool follow)
{
	if (!server || !to || !*to) {
		return;
	}
	if (!view) {
		view = server->active_view;
	}
	if (!view) {
		return;
	}
	struct workspace *cur = server->workspaces.current;
	if (!cur) {
		return;
	}
	struct workspace *target = NULL;
	if (!strcasecmp(to, "new")) {
		target = lumen_workspace_create(server, NULL, false);
	} else if (!strcasecmp(to, "next") || !strcasecmp(to, "right")) {
		target = get_next(cur, &server->workspaces.all, false);
		if (!target && create && lumen_workspace_count(server) < LUMEN_WORKSPACES_MAX) {
			target = lumen_workspace_create(server, NULL, false);
		}
	} else if (!strcasecmp(to, "prev") || !strcasecmp(to, "left")) {
		target = get_prev(cur, &server->workspaces.all, false);
	} else {
		target = workspaces_find(cur, to, false);
	}
	if (target) {
		lumen_view_move_to_workspace_safe(view, target, follow, false);
	}
}

static void
lumen_workspace_restore_list(struct server *server, char names[LUMEN_WORKSPACES_MAX][LUMEN_WS_NAME_MAX + 1],
		int count, int active_idx)
{
	if (!server || count < 1) {
		return;
	}
	if (count > LUMEN_WORKSPACES_MAX) {
		count = LUMEN_WORKSPACES_MAX;
	}
	while (lumen_workspace_count(server) < count) {
		if (!lumen_workspace_create(server, names[lumen_workspace_count(server)], false)) {
			break;
		}
	}
	while (lumen_workspace_count(server) > count) {
		struct workspace *tail = wl_container_of(server->workspaces.all.prev, tail, link);
		if (!lumen_workspace_remove(server, tail)) {
			break;
		}
	}
	int i = 0;
	struct workspace *ws;
	wl_list_for_each(ws, &server->workspaces.all, link) {
		if (i < count) {
			lumen_workspace_rename(server, ws, names[i]);
		}
		i++;
	}
	if (active_idx < 0) {
		active_idx = 0;
	}
	if (active_idx >= count) {
		active_idx = count - 1;
	}
	struct workspace *target = lumen_workspace_at(server, active_idx);
	if (target) {
		workspaces_switch_to(target, true);
	}
	lumen_workspaces_publish(server);
	lumen_switcher_publish_windows(server);
}

/* --- Minimal safe JSON line command parser --- */

static const char *
ws_json_find_value(const char *json, const char *key)
{
	if (!json || !key) {
		return NULL;
	}
	size_t klen = strlen(key);
	const char *p = json;
	while (*p) {
		if (*p == '{' || *p == ',' || isspace((unsigned char)*p)) {
			p++;
			continue;
		}
		if (*p == '"') {
			const char *start = p + 1;
			p++;
			while (*p && *p != '"') {
				if (*p == '\\' && p[1]) {
					p += 2;
				} else {
					p++;
				}
			}
			if (*p != '"') {
				return NULL;
			}
			size_t slen = (size_t)(p - start);
			p++;
			while (*p && isspace((unsigned char)*p)) {
				p++;
			}
			if (*p == ':') {
				p++;
				while (*p && isspace((unsigned char)*p)) {
					p++;
				}
				if (slen == klen && !strncmp(start, key, klen)) {
					return p;
				}
			}
			continue;
		}
		p++;
	}
	return NULL;
}

static const char *
ws_json_parse_str_at(const char *p, char *out, size_t out_cap)
{
	if (!p || *p != '"' || out_cap == 0) {
		return NULL;
	}
	p++;
	size_t len = 0;
	while (*p && *p != '"') {
		unsigned char ch = (unsigned char)*p++;
		if (ch == '\\') {
			char esc = *p++;
			if (!esc) {
				return NULL;
			}
			switch (esc) {
			case '"': ch = '"'; break;
			case '\\': ch = '\\'; break;
			case '/': ch = '/'; break;
			case 'b': ch = '\b'; break;
			case 'f': ch = '\f'; break;
			case 'n': ch = '\n'; break;
			case 'r': ch = '\r'; break;
			case 't': ch = '\t'; break;
			case 'u': {
				unsigned cp = 0;
				for (int k = 0; k < 4; k++) {
					char h = *p++;
					cp <<= 4;
					if (h >= '0' && h <= '9') cp |= (unsigned)(h - '0');
					else if (h >= 'a' && h <= 'f') cp |= (unsigned)(10 + h - 'a');
					else if (h >= 'A' && h <= 'F') cp |= (unsigned)(10 + h - 'A');
					else return NULL;
				}
				if (cp < 0x80) {
					if (cp >= 0x20 && len + 1 < out_cap) {
						out[len++] = (char)cp;
					}
				} else if (cp < 0x800 && len + 2 < out_cap) {
					out[len++] = (char)(0xC0 | (cp >> 6));
					out[len++] = (char)(0x80 | (cp & 0x3F));
				} else if (len + 3 < out_cap) {
					out[len++] = (char)(0xE0 | (cp >> 12));
					out[len++] = (char)(0x80 | ((cp >> 6) & 0x3F));
					out[len++] = (char)(0x80 | (cp & 0x3F));
				}
				continue;
			}
			default:
				return NULL;
			}
		}
		if (len + 1 < out_cap) {
			out[len++] = (char)ch;
		}
	}
	if (*p != '"') {
		return NULL;
	}
	out[len] = '\0';
	return p + 1;
}

static bool
ws_json_get_str(const char *json, const char *key, char *out, size_t out_cap)
{
	const char *v = ws_json_find_value(json, key);
	return v && ws_json_parse_str_at(v, out, out_cap) != NULL;
}

static bool
ws_json_get_u64(const char *json, const char *key, uint64_t *out)
{
	const char *v = ws_json_find_value(json, key);
	if (!v || !isdigit((unsigned char)*v)) {
		return false;
	}
	char *end = NULL;
	errno = 0;
	unsigned long long val = strtoull(v, &end, 10);
	if (errno || end == v) {
		return false;
	}
	*out = (uint64_t)val;
	return true;
}

static bool
ws_json_get_int(const char *json, const char *key, int *out)
{
	const char *v = ws_json_find_value(json, key);
	if (!v || (*v != '-' && !isdigit((unsigned char)*v))) {
		return false;
	}
	char *end = NULL;
	errno = 0;
	long val = strtol(v, &end, 10);
	if (errno || end == v || val < INT_MIN || val > INT_MAX) {
		return false;
	}
	*out = (int)val;
	return true;
}

static bool
ws_json_get_bool(const char *json, const char *key, bool fallback)
{
	const char *v = ws_json_find_value(json, key);
	if (!v) {
		return fallback;
	}
	if (!strncmp(v, "true", 4)) {
		return true;
	}
	if (!strncmp(v, "false", 5)) {
		return false;
	}
	return fallback;
}

static int
ws_json_get_names_array(const char *json,
		char out[LUMEN_WORKSPACES_MAX][LUMEN_WS_NAME_MAX + 1])
{
	const char *p = ws_json_find_value(json, "names");
	if (!p || *p != '[') {
		return 0;
	}
	p++;
	int count = 0;
	while (*p && count < LUMEN_WORKSPACES_MAX) {
		while (*p && (isspace((unsigned char)*p) || *p == ',')) {
			p++;
		}
		if (*p == ']') {
			break;
		}
		char raw[LUMEN_WS_NAME_MAX * 2 + 1];
		p = ws_json_parse_str_at(p, raw, sizeof(raw));
		if (!p) {
			return 0;
		}
		if (!lumen_ws_sanitize_name(raw, out[count])) {
			snprintf(out[count], LUMEN_WS_NAME_MAX + 1, "Workspace %d", count + 1);
		}
		count++;
	}
	return count;
}

static struct view *
lumen_ws_find_view(struct server *server, uint64_t view_id)
{
	if (!view_id) {
		return server->active_view;
	}
	struct view *v;
	wl_list_for_each(v, &server->views, link) {
		if (v->lumen_id == view_id && lumen_ws_view_alive(v)) {
			return v;
		}
	}
	return NULL;
}

static struct workspace *
lumen_ws_resolve_target(struct server *server, const char *line)
{
	uint64_t id = 0;
	int index = -1;
	if (ws_json_get_u64(line, "id", &id) && id > 0) {
		return lumen_workspace_by_id(server, (uint32_t)id);
	}
	if (ws_json_get_int(line, "index", &index)) {
		return lumen_workspace_at(server, index);
	}
	return NULL;
}

static void
lumen_ws_handle_cmd(struct server *server, struct lumen_ws_client *client,
		const char *line)
{
	char cmd[64];
	if (!ws_json_get_str(line, "cmd", cmd, sizeof(cmd))) {
		return;
	}
	if (!strcmp(cmd, "state")) {
		struct buf b = BUF_INIT;
		lumen_ws_build_state(server, &b);
		lumen_ws_send_fd(client->fd, b.data, (size_t)b.len);
		buf_reset(&b);
		return;
	}
	if (!strcmp(cmd, "popover")) {
		lumen_workspaces_toggle_popover(server);
		return;
	}
	if (!strcmp(cmd, "create")) {
		char name[LUMEN_WS_NAME_MAX * 2 + 1] = {0};
		ws_json_get_str(line, "name", name, sizeof(name));
		bool sw = ws_json_get_bool(line, "switch", true);
		lumen_workspace_create(server, name, sw);
		return;
	}
	if (!strcmp(cmd, "rename")) {
		struct workspace *ws = lumen_ws_resolve_target(server, line);
		char name[LUMEN_WS_NAME_MAX * 2 + 1] = {0};
		if (ws && ws_json_get_str(line, "name", name, sizeof(name))) {
			lumen_workspace_rename(server, ws, name);
		}
		return;
	}
	if (!strcmp(cmd, "remove")) {
		struct workspace *ws = lumen_ws_resolve_target(server, line);
		if (ws) {
			lumen_workspace_remove(server, ws);
		}
		return;
	}
	if (!strcmp(cmd, "switch")) {
		struct workspace *ws = lumen_ws_resolve_target(server, line);
		if (ws) {
			workspaces_switch_to(ws, true);
			return;
		}
		char to[LUMEN_WS_NAME_MAX * 2 + 1] = {0};
		if (ws_json_get_str(line, "to", to, sizeof(to))) {
			bool create = ws_json_get_bool(line, "create", false);
			lumen_workspace_go(server, to, create);
		}
		return;
	}
	if (!strcmp(cmd, "move_window")) {
		uint64_t view_id = 0;
		ws_json_get_u64(line, "view_id", &view_id);
		struct view *v = lumen_ws_find_view(server, view_id);
		if (!v) {
			return;
		}
		bool follow = ws_json_get_bool(line, "follow", true);
		bool preserve = ws_json_get_bool(line, "preserve_tile", false);
		struct workspace *ws = lumen_ws_resolve_target(server, line);
		if (ws) {
			lumen_view_move_to_workspace_safe(v, ws, follow, preserve);
			return;
		}
		char to[LUMEN_WS_NAME_MAX * 2 + 1] = {0};
		if (ws_json_get_str(line, "to", to, sizeof(to))) {
			bool create = ws_json_get_bool(line, "create", false);
			lumen_workspace_send(server, v, to, create, follow);
		}
		return;
	}
	if (!strcmp(cmd, "pin_window")) {
		uint64_t view_id = 0;
		ws_json_get_u64(line, "view_id", &view_id);
		struct view *v = lumen_ws_find_view(server, view_id);
		if (!v) {
			return;
		}
		bool omni = ws_json_get_bool(line, "omnipresent", false);
		v->visible_on_all_workspaces = omni;
		if (!omni) {
			v->workspace = server->workspaces.current;
		}
		if (view_is_always_on_top(v) && v->scene_tree) {
			wlr_scene_node_set_enabled(&v->scene_tree->node,
				v->mapped && !v->minimized && (omni || v->workspace == server->workspaces.current));
		}
		if (v->ssd) {
			ssd_update_geometry(v->ssd);
		}
		lumen_workspaces_publish(server);
		lumen_switcher_publish_windows(server);
		lumen_pip_cursor_publish_state(server);
		return;
	}
	if (!strcmp(cmd, "restore_workspaces")) {
		char names[LUMEN_WORKSPACES_MAX][LUMEN_WS_NAME_MAX + 1];
		int count = ws_json_get_names_array(line, names);
		int active = 0;
		ws_json_get_int(line, "active", &active);
		if (count > 0) {
			lumen_workspace_restore_list(server, names, count, active);
		}
		return;
	}
}

static int
lumen_ws_client_event(int fd, uint32_t mask, void *data)
{
	struct lumen_ws_client *c = data;
	if (mask & (WL_EVENT_HANGUP | WL_EVENT_ERROR)) {
		lumen_ws_drop_client(c);
		return 0;
	}
	for (;;) {
		if (c->rx_len >= sizeof(c->rx) - 1) {
			c->rx_len = 0;
		}
		ssize_t n = read(fd, c->rx + c->rx_len, sizeof(c->rx) - 1 - c->rx_len);
		if (n < 0) {
			if (errno == EINTR) {
				continue;
			}
			if (errno == EAGAIN || errno == EWOULDBLOCK) {
				break;
			}
			lumen_ws_drop_client(c);
			return 0;
		}
		if (n == 0) {
			lumen_ws_drop_client(c);
			return 0;
		}
		c->rx_len += (size_t)n;
		c->rx[c->rx_len] = '\0';
		char *start = c->rx;
		char *nl;
		while ((nl = strchr(start, '\n')) != NULL) {
			*nl = '\0';
			lumen_ws_handle_cmd(g_ws.server, c, start);
			start = nl + 1;
		}
		size_t rem = (size_t)(c->rx + c->rx_len - start);
		if (rem > 0 && start != c->rx) {
			memmove(c->rx, start, rem);
		}
		c->rx_len = rem;
	}
	return 0;
}

static int
lumen_ws_accept(int fd, uint32_t mask, void *data)
{
	struct server *server = data;
	if (!(mask & WL_EVENT_READABLE)) {
		return 0;
	}
	int cfd = accept(fd, NULL, NULL);
	if (cfd < 0) {
		return 0;
	}
	int slot = -1;
	for (int i = 0; i < LUMEN_WS_MAX_CLIENTS; i++) {
		if (g_ws.clients[i].fd < 0) {
			slot = i;
			break;
		}
	}
	if (slot < 0) {
		close(cfd);
		return 0;
	}
	int flags = fcntl(cfd, F_GETFL, 0);
	if (flags >= 0) {
		fcntl(cfd, F_SETFL, flags | O_NONBLOCK);
	}
	fcntl(cfd, F_SETFD, FD_CLOEXEC);
	struct lumen_ws_client *c = &g_ws.clients[slot];
	c->fd = cfd;
	c->rx_len = 0;
	c->source = wl_event_loop_add_fd(
		server->wl_event_loop, cfd,
		WL_EVENT_READABLE | WL_EVENT_HANGUP | WL_EVENT_ERROR,
		lumen_ws_client_event, c);
	struct buf b = BUF_INIT;
	lumen_ws_build_state(server, &b);
	lumen_ws_send_fd(cfd, b.data, (size_t)b.len);
	buf_reset(&b);
	return 0;
}

void
lumen_workspaces_init(struct server *server)
{
	g_ws.server = server;
	g_ws.listen_fd = -1;
	for (int i = 0; i < LUMEN_WS_MAX_CLIENTS; i++) {
		g_ws.clients[i].fd = -1;
	}
	if (!server || !server->wl_event_loop || !getenv("LUMEN_SESSION")) {
		return;
	}
	const char *runtime = getenv("XDG_RUNTIME_DIR");
	if (!runtime || !*runtime) {
		return;
	}
	int ns = snprintf(g_ws.state_path, sizeof(g_ws.state_path),
		"%s/lumen-workspaces", runtime);
	if (ns <= 0 || (size_t)ns >= sizeof(g_ws.state_path)) {
		g_ws.state_path[0] = '\0';
	}
	int n = snprintf(g_ws.socket_path, sizeof(g_ws.socket_path),
		"%s/lumen-workspaces.sock", runtime);
	if (n <= 0 || (size_t)n >= sizeof(g_ws.socket_path)) {
		g_ws.socket_path[0] = '\0';
		return;
	}
	int fd = socket(AF_UNIX, SOCK_STREAM | SOCK_NONBLOCK | SOCK_CLOEXEC, 0);
	if (fd < 0) {
		return;
	}
	unlink(g_ws.socket_path);
	struct sockaddr_un addr = {0};
	addr.sun_family = AF_UNIX;
	memcpy(addr.sun_path, g_ws.socket_path, (size_t)n + 1);
	if (bind(fd, (struct sockaddr *)&addr, sizeof(addr)) != 0
			|| chmod(g_ws.socket_path, 0600) != 0
			|| listen(fd, 8) != 0) {
		close(fd);
		unlink(g_ws.socket_path);
		g_ws.socket_path[0] = '\0';
		return;
	}
	g_ws.listen_fd = fd;
	g_ws.listen_source = wl_event_loop_add_fd(
		server->wl_event_loop, fd, WL_EVENT_READABLE,
		lumen_ws_accept, server);
	lumen_workspaces_publish(server);
}

void
lumen_workspaces_finish(struct server *server)
{
	(void)server;
	for (int i = 0; i < LUMEN_WS_MAX_CLIENTS; i++) {
		lumen_ws_drop_client(&g_ws.clients[i]);
	}
	if (g_ws.listen_source) {
		wl_event_source_remove(g_ws.listen_source);
		g_ws.listen_source = NULL;
	}
	if (g_ws.listen_fd >= 0) {
		close(g_ws.listen_fd);
		g_ws.listen_fd = -1;
	}
	if (g_ws.socket_path[0]) {
		unlink(g_ws.socket_path);
		g_ws.socket_path[0] = '\0';
	}
	if (g_ws.state_path[0]) {
		unlink(g_ws.state_path);
		g_ws.state_path[0] = '\0';
	}
	free(g_ws.last_json);
	g_ws.last_json = NULL;
	g_ws.server = NULL;
}
