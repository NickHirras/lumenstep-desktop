/* SPDX-License-Identifier: GPL-2.0-only */
/* Included at the bottom of src/workspaces.c right after workspaces-ipc.h.
 *
 * Spatial Overview & Multi-Finger Trackpad Gestures for LumenStep:
 *   - Three fingers step between Desktop, windows, Overview and All Apps.
 *   - Spread to show Desktop. Pinch to restore windows there or open All Apps elsewhere.
 *   - 4-finger horizontal swipe tracks workspace scene trees 1:1 with elastic
 *     boundary damping and settles via analytical spatialSlow spring
 *     (omega = 24, zeta = 0.82; 0 ms under Reduce Motion)
 *   - Multi-client UNIX socket ($XDG_RUNTIME_DIR/lumen-overview.sock) and
 *     atomic JSON state file ($XDG_RUNTIME_DIR/lumen-overview-state.json)
 */
#include <math.h>
#include <time.h>
#include <wlr/types/wlr_layer_shell_v1.h>
#include <wlr/types/wlr_output_layout.h>
#include "LumenTokens.h"
#include "osd.h"
#include "node.h"

#define LUMEN_OV_MAX_CLIENTS 8
#define LUMEN_OV_RX_MAX 2048
enum navigation_level { NAV_DESKTOP, NAV_WINDOWS, NAV_OVERVIEW, NAV_APPS };
#define LUMEN_OV_4F_COMMIT_FRAC 0.22
#define LUMEN_OV_4F_BOUNDARY_FRAC 0.18
#define LUMEN_OV_VEL_WINDOW_MS 80.0
#define LUMEN_OV_VEL_SAMPLES 16

enum lumen_gest_mode {
	LUMEN_GEST_IDLE = 0,
	LUMEN_GEST_NAVIGATION,
	LUMEN_GEST_TRACKING_4F,
	LUMEN_GEST_SETTLING_4F,
};

struct lumen_gest_sample {
	double t_ms;
	double dx;
};

struct lumen_ov_client {
	int fd;
	struct wl_event_source *source;
	char rx[LUMEN_OV_RX_MAX];
	size_t rx_len;
};

static struct {
	struct server *server;
	int listen_fd;
	struct wl_event_source *listen_source;
	struct lumen_ov_client clients[LUMEN_OV_MAX_CLIENTS];
	char socket_path[sizeof(((struct sockaddr_un *)0)->sun_path)];
	char state_path[PATH_MAX];
	char *last_json;

	/* Overview state */
	bool open;
	unsigned seq;
	uint64_t prior_view_id;
	int prior_ws_idx;
	char output_name[64];

	/* Show Desktop is temporary and independent of client minimization. */
	bool desktop;
	uint64_t desktop_prior;
	struct lumen_spring desktop_slide;

	/* Gesture state */
	enum lumen_gest_mode mode;
	int fingers;
	double dx_sum;
	double dy_sum;
	bool up, down, reduced;
	double peak;
	enum navigation_level from, to;
	int wheel_dir;
	uint32_t wheel_time;
	bool in_gesture_switch;

	struct workspace *base_ws;
	struct workspace *prev_ws;
	struct workspace *next_ws;
	struct workspace *neighbor_ws;
	struct workspace *commit_ws;
	int dir; /* +1 down or next workspace, -1 up or previous, 0 undecided */
	int out_width;
	int layout_width;
	double visual_offset;

	struct lumen_gest_sample samples[LUMEN_OV_VEL_SAMPLES];
	int sample_head;
	int sample_count;
	double synthetic_t_ms;

	struct lumen_spring spring;
	int64_t settle_start_ns;

	/* Last telemetry for diagnostics & automated tests */
	unsigned gest_seq;
	char last_outcome[32];
	double last_vx;
	double last_frac;
	int last_settle_ms;
	bool last_reduced_motion;
} g_ov = {
	.listen_fd = -1,
};

static inline double
lumen_ov_clamp(double v, double lo, double hi)
{
	return v < lo ? lo : (v > hi ? hi : v);
}

static int64_t
lumen_ov_now_ns(void)
{
	struct timespec ts = {0};
	clock_gettime(CLOCK_MONOTONIC, &ts);
	return (int64_t)ts.tv_sec * 1000000000LL + ts.tv_nsec;
}

static double
lumen_ov_now_ms(void)
{
	return (double)lumen_ov_now_ns() * 1e-6;
}

static void
lumen_ov_spring_init(struct lumen_spring *s, double value, double dest,
		double velocity, double omega, double damping, double quantum, int64_t now_ns)
{
	s->value = value;
	s->velocity = velocity;
	s->destination = dest;
	s->omega = omega;
	s->damping = damping;
	s->quantum = quantum > 0.0 ? quantum : 0.5;
	s->updated_ns = now_ns;
	s->active = fabs(value - dest) >= s->quantum
		|| fabs(velocity) >= s->quantum * fmax(10.0, omega);
	if (!s->active) {
		s->value = dest;
		s->velocity = 0.0;
	}
}

static bool
lumen_ov_spring_step(struct lumen_spring *s, int64_t now_ns)
{
	if (!s->active) {
		s->updated_ns = now_ns;
		return false;
	}
	double dt = (double)(now_ns - s->updated_ns) * 1e-9;
	if (dt < 0.0) {
		dt = 0.0;
	} else if (dt > 0.1) {
		dt = 0.1;
	}
	s->updated_ns = now_ns;
	if (dt == 0.0) {
		return true;
	}

	double w = s->omega;
	double z = s->damping;
	double x0 = s->value - s->destination;
	double v0 = s->velocity;
	double x, v;

	if (z < 1.0 - 1e-6) {
		double wd = w * sqrt(1.0 - z * z);
		double e = exp(-z * w * dt);
		double c = cos(wd * dt);
		double sn = sin(wd * dt);
		double c2 = (v0 + z * w * x0) / wd;
		x = e * (x0 * c + c2 * sn);
		v = e * ((c2 * wd - z * w * x0) * c - (x0 * wd + z * w * c2) * sn);
	} else if (z <= 1.0 + 1e-6) {
		double e = exp(-w * dt);
		double c2 = v0 + w * x0;
		x = e * (x0 + c2 * dt);
		v = e * (v0 - w * c2 * dt);
	} else {
		double root = sqrt(z * z - 1.0);
		double r1 = -w * (z - root);
		double r2 = -w * (z + root);
		double c2 = (v0 - r1 * x0) / (r2 - r1);
		double c1 = x0 - c2;
		double e1 = exp(r1 * dt);
		double e2 = exp(r2 * dt);
		x = c1 * e1 + c2 * e2;
		v = c1 * r1 * e1 + c2 * r2 * e2;
	}

	s->value = s->destination + x;
	s->velocity = v;
	if (fabs(x) < s->quantum && fabs(v) < s->quantum * fmax(10.0, w)) {
		s->value = s->destination;
		s->velocity = 0.0;
		s->active = false;
	}
	return s->active;
}

static bool
lumen_ov_json_get_double(const char *json, const char *key, double *out)
{
	const char *v = ws_json_find_value(json, key);
	if (!v || (*v != '-' && *v != '+' && *v != '.' && !isdigit((unsigned char)*v))) {
		return false;
	}
	char *end = NULL;
	errno = 0;
	double val = strtod(v, &end);
	if (errno || end == v || !isfinite(val)) {
		return false;
	}
	*out = val;
	return true;
}

static void
lumen_ov_schedule_outputs(struct server *server)
{
	if (!server) {
		return;
	}
	struct output *out;
	wl_list_for_each(out, &server->outputs, link) {
		if (output_is_usable(out)) {
			wlr_output_schedule_frame(out->wlr_output);
		}
	}
}

static struct output *
lumen_ov_active_output(struct server *server)
{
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
	return out;
}

static void
lumen_ov_send_fd(int fd, const char *data, size_t len)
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
lumen_ov_drop_client(struct lumen_ov_client *c)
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
lumen_ov_broadcast(const char *data, size_t len)
{
	for (int i = 0; i < LUMEN_OV_MAX_CLIENTS; i++) {
		if (g_ov.clients[i].fd >= 0) {
			lumen_ov_send_fd(g_ov.clients[i].fd, data, len);
		}
	}
}

static const char *
lumen_gest_mode_name(enum lumen_gest_mode mode)
{
	switch (mode) {
	case LUMEN_GEST_NAVIGATION: return g_ov.fingers == 4 ? "pinch" : "tracking_3f";
	case LUMEN_GEST_TRACKING_4F: return "tracking_4f";
	case LUMEN_GEST_SETTLING_4F: return "settling_4f";
	default: return "idle";
	}
}

static void
lumen_ov_build_overview_json(struct server *server, struct buf *b, const char *type)
{
	bool reduced = lumen_ws_reduced_motion();
	int active_ws = server ? lumen_workspace_index(server, server->workspaces.current) : 0;
	uint64_t active_id = (server && server->active_view) ? server->active_view->lumen_id : 0;
	buf_add_fmt(b,
		"{\"type\":\"%s\",\"open\":%s,\"seq\":%u,\"output\":",
		type, g_ov.open ? "true" : "false", g_ov.seq);
	lumen_ws_buf_json_str(b, g_ov.output_name);
	buf_add_fmt(b, ",\"desktop\":%s", g_ov.desktop ? "true" : "false");
	buf_add_fmt(b,
		",\"active_workspace\":%d,\"prior_workspace\":%d,\"prior_view_id\":%llu,"
		"\"active_view_id\":%llu,\"reduced_motion\":%s}\n",
		active_ws, g_ov.prior_ws_idx,
		(unsigned long long)g_ov.prior_view_id,
		(unsigned long long)active_id,
		reduced ? "true" : "false");
}

static void
lumen_ov_build_gesture_json(struct server *server, struct buf *b)
{
	int active_ws = server ? lumen_workspace_index(server, server->workspaces.current) : 0;
	bool reduced = lumen_ws_reduced_motion();
	buf_add_fmt(b,
		"{\"type\":\"gesture\",\"mode\":\"%s\",\"fingers\":%d,\"dir\":%d,"
		"\"dx\":%.2f,\"dy\":%.2f,\"offset\":%.2f,\"out_width\":%d,"
		"\"active_workspace\":%d,\"animating\":%s,\"reduced_motion\":%s,"
		"\"seq\":%u,\"outcome\":",
		lumen_gest_mode_name(g_ov.mode), g_ov.fingers, g_ov.dir,
		g_ov.dx_sum, g_ov.dy_sum, g_ov.visual_offset, g_ov.out_width,
		active_ws, g_ov.mode == LUMEN_GEST_SETTLING_4F ? "true" : "false",
		reduced ? "true" : "false", g_ov.gest_seq);
	lumen_ws_buf_json_str(b, g_ov.last_outcome);
	buf_add_fmt(b,
		",\"last_vx\":%.2f,\"last_frac\":%.4f,\"settle_ms\":%d,"
		"\"last_reduced_motion\":%s}\n",
		g_ov.last_vx, g_ov.last_frac, g_ov.last_settle_ms,
		g_ov.last_reduced_motion ? "true" : "false");
}

static void
lumen_ov_write_state_file(struct server *server)
{
	if (!g_ov.state_path[0] || !server) {
		return;
	}
	struct buf ov = BUF_INIT;
	struct buf ge = BUF_INIT;
	struct buf full = BUF_INIT;
	lumen_ov_build_overview_json(server, &ov, "overview");
	lumen_ov_build_gesture_json(server, &ge);
	if (ov.len > 0 && ov.data[ov.len - 1] == '\n') {
		ov.data[--ov.len] = '\0';
	}
	if (ge.len > 0 && ge.data[ge.len - 1] == '\n') {
		ge.data[--ge.len] = '\0';
	}
	buf_add(&full, "{\"overview\":");
	buf_add(&full, ov.data ? ov.data : "{}");
	buf_add(&full, ",\"gesture\":");
	buf_add(&full, ge.data ? ge.data : "{}");
	buf_add(&full, "}\n");

	if (!g_ov.last_json || strcmp(g_ov.last_json, full.data) != 0) {
		char tmp[PATH_MAX + 32];
		if (snprintf(tmp, sizeof(tmp), "%s.%ld.tmp", g_ov.state_path, (long)getpid())
				< (int)sizeof(tmp)) {
			int fd = open(tmp, O_WRONLY | O_CREAT | O_TRUNC, 0600);
			if (fd >= 0) {
				size_t off = 0;
				bool ok = true;
				while (off < (size_t)full.len) {
					ssize_t w = write(fd, full.data + off, (size_t)full.len - off);
					if (w <= 0) {
						if (w < 0 && errno == EINTR) {
							continue;
						}
						ok = false;
						break;
					}
					off += (size_t)w;
				}
				if (close(fd) != 0 || !ok || rename(tmp, g_ov.state_path) != 0) {
					unlink(tmp);
				}
			}
		}
		char *copy = malloc((size_t)full.len + 1);
		if (copy) {
			memcpy(copy, full.data, (size_t)full.len + 1);
			free(g_ov.last_json);
			g_ov.last_json = copy;
		}
	}
	buf_reset(&ov);
	buf_reset(&ge);
	buf_reset(&full);
}

static void
lumen_ov_publish_overview(struct server *server)
{
	if (!server || !getenv("LUMEN_SESSION")) {
		return;
	}
	struct buf b = BUF_INIT;
	lumen_ov_build_overview_json(server, &b, "overview");
	lumen_ov_broadcast(b.data, (size_t)b.len);
	buf_reset(&b);
	lumen_ov_write_state_file(server);
}

static void
lumen_ov_publish_gesture(struct server *server)
{
	if (!server || !getenv("LUMEN_SESSION")) {
		return;
	}
	struct buf b = BUF_INIT;
	lumen_ov_build_gesture_json(server, &b);
	lumen_ov_broadcast(b.data, (size_t)b.len);
	buf_reset(&b);
	lumen_ov_write_state_file(server);
}

static void
lumen_ov_clear_overview_layer_focus(struct server *server)
{
	if (!server) {
		return;
	}
	struct wlr_layer_surface_v1 *layer = server->seat.focused_layer;
	if (layer && layer->namespace && !strcmp(layer->namespace, "lumenstep-overview")) {
		server->seat.focused_layer = NULL;
	}
}

static void
lumen_gest_reset_trees(struct server *server)
{
	if (g_ov.base_ws && g_ov.base_ws->tree) {
		wlr_scene_node_set_position(&g_ov.base_ws->tree->node, 0, 0);
		wlr_scene_node_set_enabled(&g_ov.base_ws->tree->node,
			server && g_ov.base_ws == server->workspaces.current);
	}
	if (g_ov.neighbor_ws && g_ov.neighbor_ws->tree) {
		wlr_scene_node_set_position(&g_ov.neighbor_ws->tree->node, 0, 0);
		wlr_scene_node_set_enabled(&g_ov.neighbor_ws->tree->node,
			server && g_ov.neighbor_ws == server->workspaces.current);
	}
	if (server) {
		struct workspace *ws;
		wl_list_for_each(ws, &server->workspaces.all, link) {
			if (ws->tree) {
				wlr_scene_node_set_position(&ws->tree->node, 0, 0);
				wlr_scene_node_set_enabled(&ws->tree->node,
					ws == server->workspaces.current);
			}
		}
	}
}

static void
lumen_gest_clear_refs(void)
{
	g_ov.mode = LUMEN_GEST_IDLE;
	g_ov.fingers = 0;
	g_ov.dx_sum = 0.0;
	g_ov.dy_sum = 0.0;
	g_ov.peak = 0;
	g_ov.base_ws = NULL;
	g_ov.prev_ws = NULL;
	g_ov.next_ws = NULL;
	g_ov.neighbor_ws = NULL;
	g_ov.commit_ws = NULL;
	g_ov.dir = 0;
	g_ov.visual_offset = 0.0;
	g_ov.spring.active = false;
}

static void navigation_end(struct server *server, bool cancelled);

static void
lumen_gest_cancel(struct server *server)
{
	if (g_ov.mode == LUMEN_GEST_NAVIGATION) navigation_end(server, true);
	if (g_ov.mode == LUMEN_GEST_TRACKING_4F || g_ov.mode == LUMEN_GEST_SETTLING_4F) {
		lumen_gest_reset_trees(server);
		lumen_gest_clear_refs();
		lumen_ov_schedule_outputs(server);
		lumen_ov_publish_gesture(server);
	}
}

static void
lumen_ov_record_sample(double t_ms, double dx)
{
	g_ov.samples[g_ov.sample_head].t_ms = t_ms;
	g_ov.samples[g_ov.sample_head].dx = dx;
	g_ov.sample_head = (g_ov.sample_head + 1) % LUMEN_OV_VEL_SAMPLES;
	if (g_ov.sample_count < LUMEN_OV_VEL_SAMPLES) {
		g_ov.sample_count++;
	}
}

static double
lumen_ov_compute_velocity(void)
{
	if (g_ov.sample_count < 2) {
		return 0.0;
	}
	int newest_idx = (g_ov.sample_head - 1 + LUMEN_OV_VEL_SAMPLES) % LUMEN_OV_VEL_SAMPLES;
	struct lumen_gest_sample newest = g_ov.samples[newest_idx];
	struct lumen_gest_sample oldest = newest;
	for (int i = 1; i < g_ov.sample_count; i++) {
		int idx = (g_ov.sample_head - 1 - i + LUMEN_OV_VEL_SAMPLES) % LUMEN_OV_VEL_SAMPLES;
		struct lumen_gest_sample s = g_ov.samples[idx];
		if (newest.t_ms - s.t_ms > LUMEN_OV_VEL_WINDOW_MS) {
			break;
		}
		oldest = s;
	}
	double dt_ms = newest.t_ms - oldest.t_ms;
	if (dt_ms <= 0.5) {
		/* Fallback to last pair if timestamps were very close */
		int prev_idx = (g_ov.sample_head - 2 + LUMEN_OV_VEL_SAMPLES) % LUMEN_OV_VEL_SAMPLES;
		oldest = g_ov.samples[prev_idx];
		dt_ms = newest.t_ms - oldest.t_ms;
	}
	if (dt_ms <= 0.5) {
		return 0.0;
	}
	return (newest.dx - oldest.dx) / (dt_ms * 1e-3);
}

bool
lumen_overview_is_open(void)
{
	return g_ov.open;
}

static void
lumen_ov_close_internal(struct server *server, bool restore_focus)
{
	if (!server || !g_ov.open) {
		return;
	}
	g_ov.open = false;
	g_ov.seq++;
	lumen_ov_clear_overview_layer_focus(server);
	lumen_ov_publish_overview(server);
	if (restore_focus) {
		struct view *prior = g_ov.prior_view_id
			? lumen_ws_find_view(server, g_ov.prior_view_id) : NULL;
		if (prior && prior->mapped && !prior->minimized
				&& (prior->workspace == server->workspaces.current
					|| prior->visible_on_all_workspaces)) {
			desktop_focus_view(prior, /* raise */ false);
		} else {
			desktop_focus_topmost_view(server);
		}
		desktop_update_top_layer_visibility(server);
	}
}

/* Moving the three view roots together keeps client state, stacking, tiles
 * and minimized windows untouched. Only the compositor changes visibility. */
static void
desktop_position(struct server *server, double fraction)
{
	struct wlr_box layout = {0};
	wlr_output_layout_get_box(server->output_layout, NULL, &layout);
	int y = lround(layout.height * lumen_ov_clamp(fraction, 0, 1));
	struct wlr_scene_tree *trees[] = {server->view_tree, server->view_tree_always_on_top,
		server->view_tree_always_on_bottom};
	for (size_t i = 0; i < 3; i++) {
		wlr_scene_node_set_position(&trees[i]->node, 0, y);
		wlr_scene_node_set_enabled(&trees[i]->node, fraction < 1);
	}
	g_ov.desktop_slide.value = fraction;
}

bool
lumen_desktop_visible(void)
{
	return g_ov.desktop;
}

static void
desktop_settle(struct server *server)
{
	double target = g_ov.desktop ? 1 : 0;
	struct lumen_spring *s = &g_ov.desktop_slide;
	lumen_ov_spring_init(s, lumen_ws_reduced_motion() ? target : s->value, target, 0,
		LMSpringSpatialDefault.omega, LMSpringSpatialDefault.damping, 0.001, lumen_ov_now_ns());
	if (s->active) lumen_ov_schedule_outputs(server);
	else desktop_position(server, target);
}

bool
lumen_desktop_restore(struct server *server, bool focus)
{
	if (!g_ov.desktop) return false;
	g_ov.desktop = false;
	desktop_settle(server);
	if (focus) {
		struct view *prior = lumen_ws_find_view(server, g_ov.desktop_prior);
		if (prior && prior->mapped && !prior->minimized &&
				(prior->workspace == server->workspaces.current || prior->visible_on_all_workspaces)) {
			desktop_focus_view(prior, false);
		} else {
			desktop_focus_topmost_view(server);
		}
	}
	desktop_update_top_layer_visibility(server);
	lumen_ov_publish_overview(server);
	return true;
}

static bool
navigation_allowed(struct server *server)
{
	return server && getenv("LUMEN_SESSION") && server->input_mode == LAB_INPUT_STATE_PASSTHROUGH
		&& !(server->session_lock_manager && server->session_lock_manager->locked)
		&& !seat_keyboard_shortcuts_inhibited(server);
}

static enum navigation_level
navigation_level(struct server *server)
{
	struct wlr_layer_surface_v1 *layer = server->seat.focused_layer;
	if (layer && layer->namespace && !strcmp(layer->namespace, "lumenstep-launcher")) {
		return NAV_APPS;
	}
	if (g_ov.open) return NAV_OVERVIEW;
	return g_ov.desktop ? NAV_DESKTOP : NAV_WINDOWS;
}

static bool
navigation_ready(double distance, double velocity)
{
	return distance >= g_ov.peak - LMNavigationSlop
		&& distance > fabs(g_ov.dx_sum) * LMNavigationPadDominance
		&& (distance + 1e-6 >= LMSizeDragMin
			|| (distance >= LMNavigationPadFlickMin && velocity >= LMNavigationPadFlickSpeed));
}

static void
navigation_message(struct server *server, const char *action, int level, double distance)
{
	struct output *out = lumen_ov_active_output(server);
	struct buf b = BUF_INIT;
	buf_add_fmt(&b, "{\"type\":\"navigation\",\"action\":\"%s\",\"level\":%d,\"distance\":%.2f,\"output\":",
		action, level, distance);
	lumen_ws_buf_json_str(&b, out && out->wlr_output ? out->wlr_output->name : "");
	bool armed = navigation_ready(distance, 0);
	buf_add_fmt(&b, ",\"armed\":%s,\"down\":%s}\n", armed ? "true" : "false",
		g_ov.dir > 0 ? "true" : "false");
	lumen_ov_broadcast(b.data, b.len);
	buf_reset(&b);
}

static void
navigate(struct server *server, enum navigation_level target)
{
	if (!navigation_allowed(server)) return;
	enum navigation_level from = navigation_level(server);
	if (from == target) return;
	lumen_gest_cancel(server);
	if (from == NAV_APPS) navigation_message(server, "hide", target, 0);
	if (g_ov.open) lumen_ov_close_internal(server, true);
	if (target != NAV_DESKTOP) lumen_desktop_restore(server, true);
	switch (target) {
	case NAV_DESKTOP:
		if (g_ov.desktop) break;
		g_ov.desktop_prior = server->active_view ? server->active_view->lumen_id : 0;
		g_ov.desktop = true;
		seat_focus_surface(&server->seat, NULL);
		desktop_settle(server);
		desktop_update_top_layer_visibility(server);
		lumen_ov_publish_overview(server);
		break;
	case NAV_OVERVIEW:
		lumen_overview_set_open(server, true);
		break;
	case NAV_APPS:
		navigation_message(server, "show", target, 0);
		break;
	case NAV_WINDOWS:
		break;
	}
}

void
lumen_desktop_toggle(struct server *server)
{
	navigate(server, g_ov.desktop ? NAV_WINDOWS : NAV_DESKTOP);
}

bool
lumen_navigation_wheel(struct server *server, double delta, uint32_t time)
{
	if (!navigation_allowed(server) || !delta) return false;
	int direction = delta > 0 ? 1 : -1;
	/* A high resolution wheel may send many events for one detent. */
	bool repeat = direction == g_ov.wheel_dir && time - g_ov.wheel_time < LMNavigationWheelBurstMs;
	g_ov.wheel_time = time;
	g_ov.wheel_dir = direction;
	if (!repeat) {
		enum navigation_level level = navigation_level(server);
		if (delta > 0) navigate(server, level == NAV_APPS ? NAV_WINDOWS : NAV_DESKTOP);
		else navigate(server, level == NAV_DESKTOP ? NAV_WINDOWS : NAV_APPS);
	}
	return true;
}

/* Snapshot preferences at begin, never on the per-frame input path. */
static void
navigation_settings(char *data, size_t size)
{
	const char *runtime = getenv("XDG_RUNTIME_DIR");
	char path[PATH_MAX];
	data[0] = 0;
	if (!runtime || snprintf(path, sizeof(path), "%s/lumen-touch-settings.json", runtime) >= (int)sizeof(path)) return;
	FILE *file = fopen(path, "r");
	if (file) {
		data[fread(data, 1, size - 1, file)] = 0;
		fclose(file);
	}
}

static bool
navigation_begin(struct seat *seat, uint32_t time, bool pinch, const char *prefs)
{
	struct server *server = seat->server;
	bool up = ws_json_get_bool(prefs, pinch ? "pad.pinchApps" : "pad.swipeUp", true);
	bool down = ws_json_get_bool(prefs, pinch ? "pad.spreadDesktop" : "pad.swipeDown", true);
	if (!up && !down) return false;
	lumen_gest_cancel(server);
	g_ov.mode = LUMEN_GEST_NAVIGATION;
	g_ov.fingers = pinch ? 4 : 3;
	g_ov.from = g_ov.to = navigation_level(server);
	g_ov.reduced = lumen_ws_reduced_motion();
	g_ov.up = up;
	g_ov.down = down;
	g_ov.sample_count = g_ov.sample_head = 0;
	lumen_ov_record_sample(time, 0);
	g_ov.gest_seq++;
	lumen_ov_publish_gesture(server);
	return true;
}

/* Both overlay views are anchored to all four edges. Resolve the live node
 * again each time, since Escape or an output change can destroy it mid-pull. */
static void
navigation_shift_overlay(struct server *server, double distance)
{
	if (g_ov.from != NAV_APPS && g_ov.from != NAV_OVERVIEW) return;
	const char *role = g_ov.from == NAV_APPS ? "lumenstep-launcher" : "lumenstep-overview";
	struct output *out;
	wl_list_for_each(out, &server->outputs, link) {
		if (!output_is_usable(out)) continue;
		struct wlr_scene_tree *tree = out->layer_tree[ZWLR_LAYER_SHELL_V1_LAYER_OVERLAY];
		struct wlr_scene_node *node;
		wl_list_for_each(node, &tree->children, link) {
			struct lab_layer_surface *layer = node_layer_surface_from_node(node);
			if (!layer) continue;
			struct wlr_layer_surface_v1 *ls = layer->scene_layer_surface->layer_surface;
			if (ls->namespace && !strcmp(ls->namespace, role) && ls->surface->mapped) {
				int shift = lround(g_ov.dir * fmin(distance, LMNavigationDistance));
				wlr_scene_node_set_position(node, 0, shift);
			}
		}
	}
}

static void
navigation_preview(struct server *server, double distance)
{
	if (g_ov.to == g_ov.from) return;
	navigation_message(server, "track", g_ov.to, distance);
	if (g_ov.reduced) return;
	navigation_shift_overlay(server, distance);
	if (g_ov.to == NAV_DESKTOP || g_ov.from == NAV_DESKTOP) {
		double progress = fmin(distance / LMNavigationDistance, 1);
		g_ov.desktop_slide.active = false;
		desktop_position(server, g_ov.from == NAV_DESKTOP ? 1 - progress : progress);
	} else if (g_ov.from == NAV_WINDOWS) {
		struct output *out = lumen_ov_active_output(server);
		if (out) lumen_tablet_present(server, out->wlr_output, 0, distance * 2);
	}
}

static void
navigation_end(struct server *server, bool cancelled)
{
	enum navigation_level target = g_ov.to;
	double distance = g_ov.dir * g_ov.dy_sum;
	double velocity = g_ov.dir * lumen_ov_compute_velocity();
	bool commit = !cancelled && target != g_ov.from && navigation_allowed(server)
		&& navigation_level(server) == g_ov.from
		&& navigation_ready(distance, velocity);
	if (target != g_ov.from) {
		navigation_message(server, "end", target, 0);
		if (!g_ov.reduced) navigation_shift_overlay(server, 0);
		if (g_ov.from == NAV_WINDOWS && target != NAV_DESKTOP) lumen_tablet_present(server, NULL, 0, 0);
		if (!commit && (target == NAV_DESKTOP || g_ov.from == NAV_DESKTOP)) desktop_settle(server);
	}
	static const char *outcomes[] = {"desktop", "windows", "overview", "apps"};
	snprintf(g_ov.last_outcome, sizeof(g_ov.last_outcome), "%s", commit ? outcomes[target] : "cancelled");
	lumen_gest_clear_refs();
	if (commit) navigate(server, target);
	lumen_ov_publish_gesture(server);
}

bool
lumen_pinch_begin(struct seat *seat, uint32_t time, uint32_t fingers)
{
	if (fingers != 4 || !navigation_allowed(seat->server)) return false;
	char prefs[1024];
	navigation_settings(prefs, sizeof(prefs));
	return navigation_begin(seat, time, true, prefs);
}

bool
lumen_pinch_update(struct seat *seat, uint32_t time, double scale)
{
	if (g_ov.mode != LUMEN_GEST_NAVIGATION || g_ov.fingers != 4) return false;
	/* libinput reports absolute scale. A 20% change is one commit distance. */
	double travel = (scale - 1) * LMSizeDragMin / LMNavigationPadPinchChange;
	return lumen_gesture_swipe_update(seat, time, 4, 0, travel - g_ov.dy_sum);
}

bool
lumen_pinch_end(struct seat *seat, uint32_t time, bool cancelled)
{
	if (g_ov.mode != LUMEN_GEST_NAVIGATION || g_ov.fingers != 4) return false;
	return lumen_gesture_swipe_end(seat, time, cancelled);
}

void
lumen_overview_set_open(struct server *server, bool open)
{
	if (!server || !getenv("LUMEN_SESSION")) {
		return;
	}
	if (open) {
		if (server->session_lock_manager && server->session_lock_manager->locked) {
			return;
		}
		if (server->input_mode == LAB_INPUT_STATE_WINDOW_SWITCHER) {
			osd_finish(server);
		} else if (server->input_mode != LAB_INPUT_STATE_PASSTHROUGH) {
			return;
		}
		lumen_gest_cancel(server);
		lumen_desktop_restore(server, true);
		tile_reset();
		overlay_hide(&server->seat);

		g_ov.prior_view_id = server->active_view ? server->active_view->lumen_id : 0;
		g_ov.prior_ws_idx = lumen_workspace_index(server, server->workspaces.current);
		struct output *out = lumen_ov_active_output(server);
		const char *name = (out && out->wlr_output && out->wlr_output->name)
			? out->wlr_output->name : "";
		snprintf(g_ov.output_name, sizeof(g_ov.output_name), "%s", name);
		g_ov.open = true;
		g_ov.seq++;
		lumen_switcher_publish_windows(server);
		lumen_workspaces_publish(server);
		lumen_ov_publish_overview(server);
	} else {
		lumen_ov_close_internal(server, true);
	}
}

void
lumen_overview_toggle(struct server *server)
{
	lumen_overview_set_open(server, !g_ov.open);
}

void
lumen_overview_on_lock(struct server *server)
{
	lumen_desktop_restore(server, false);
	lumen_gest_cancel(server);
	if (g_ov.open) {
		lumen_ov_close_internal(server, false);
	}
}

void
lumen_overview_on_workspace_switch(struct server *server)
{
	lumen_desktop_restore(server, false);
	if (!g_ov.in_gesture_switch) {
		lumen_gest_cancel(server);
	}
	if (server) {
		lumen_ov_write_state_file(server);
	}
}

void
lumen_overview_on_workspace_destroy(struct server *server, struct workspace *ws)
{
	if (!ws) {
		return;
	}
	if (g_ov.base_ws == ws || g_ov.prev_ws == ws || g_ov.next_ws == ws
			|| g_ov.neighbor_ws == ws || g_ov.commit_ws == ws) {
		lumen_gest_reset_trees(server);
		lumen_gest_clear_refs();
		lumen_ov_schedule_outputs(server);
		lumen_ov_publish_gesture(server);
	}
}

static void
lumen_ov_activate_view(struct server *server, uint64_t view_id)
{
	struct view *v = view_id ? lumen_ws_find_view(server, view_id) : NULL;
	g_ov.open = false;
	g_ov.seq++;
	lumen_ov_clear_overview_layer_focus(server);
	lumen_ov_publish_overview(server);
	if (v) {
		if (v->workspace && v->workspace != server->workspaces.current
				&& !v->visible_on_all_workspaces) {
			workspaces_switch_to(v->workspace, /* update_focus */ false);
		}
		if (v->minimized) {
			view_minimize(v, false);
		}
		tile_focus(v);
	} else {
		desktop_focus_topmost_view(server);
	}
	desktop_update_top_layer_visibility(server);
	lumen_switcher_publish_windows(server);
	lumen_workspaces_publish(server);
}

bool
lumen_gesture_swipe_begin(struct seat *seat, uint32_t time_msec, uint32_t fingers)
{
	if (!seat || !seat->server || !getenv("LUMEN_SESSION")) {
		return false;
	}
	struct server *server = seat->server;
	if (fingers != 3 && fingers != 4) {
		return false;
	}
	if (!navigation_allowed(server)) return false;
	char prefs[1024];
	navigation_settings(prefs, sizeof(prefs));
	if (fingers == 3) return navigation_begin(seat, time_msec, false, prefs);
	if (!ws_json_get_bool(prefs, "pad.workspaces", true)) return false;

	/* 4-finger horizontal workspace swipe */
	lumen_gest_cancel(server);
	if (g_ov.open) {
		lumen_ov_close_internal(server, true);
	}
	struct workspace *cur = server->workspaces.current;
	if (!cur) {
		return false;
	}
	struct output *out = lumen_ov_active_output(server);
	int out_w = 1280;
	int layout_w = 1280;
	if (out && out->wlr_output && server->output_layout) {
		struct wlr_box obox = {0};
		struct wlr_box lbox = {0};
		wlr_output_layout_get_box(server->output_layout, out->wlr_output, &obox);
		wlr_output_layout_get_box(server->output_layout, NULL, &lbox);
		if (obox.width > 0) {
			out_w = obox.width;
		}
		layout_w = lbox.width > 0 ? lbox.width : out_w;
	}
	g_ov.mode = LUMEN_GEST_TRACKING_4F;
	g_ov.fingers = 4;
	g_ov.dx_sum = 0.0;
	g_ov.dy_sum = 0.0;
	g_ov.base_ws = cur;
	g_ov.prev_ws = get_prev(cur, &server->workspaces.all, false);
	g_ov.next_ws = get_next(cur, &server->workspaces.all, false);
	g_ov.neighbor_ws = NULL;
	g_ov.commit_ws = NULL;
	g_ov.dir = 0;
	g_ov.out_width = out_w;
	g_ov.layout_width = layout_w;
	g_ov.visual_offset = 0.0;
	g_ov.sample_head = 0;
	g_ov.sample_count = 0;
	g_ov.synthetic_t_ms = time_msec > 0 ? (double)time_msec : lumen_ov_now_ms();
	lumen_ov_record_sample(g_ov.synthetic_t_ms, 0.0);
	g_ov.gest_seq++;
	lumen_ov_publish_gesture(server);
	return true;
}

bool
lumen_gesture_swipe_update(struct seat *seat, uint32_t time_msec,
		uint32_t fingers, double dx, double dy)
{
	if (!seat || !seat->server) {
		return false;
	}
	struct server *server = seat->server;
	if (g_ov.mode == LUMEN_GEST_NAVIGATION) {
		if (fingers != (uint32_t)g_ov.fingers) return false;
		g_ov.dx_sum += dx;
		g_ov.dy_sum += dy;
		lumen_ov_record_sample(time_msec, g_ov.dy_sum);
		if (!g_ov.dir && fabs(g_ov.dy_sum) > LMNavigationSlop
				&& fabs(g_ov.dy_sum) > fabs(g_ov.dx_sum) * LMNavigationPadDominance) {
			g_ov.dir = g_ov.dy_sum > 0 ? 1 : -1;
			if (g_ov.dir > 0 && g_ov.down && g_ov.from > NAV_DESKTOP)
				g_ov.to = g_ov.fingers == 4 ? NAV_DESKTOP : g_ov.from - 1;
			if (g_ov.dir < 0 && g_ov.up && g_ov.from < NAV_APPS)
				g_ov.to = g_ov.fingers == 4 && g_ov.from != NAV_DESKTOP
					? NAV_APPS : g_ov.from + 1;
		}
		double distance = fmax(0, g_ov.dir * g_ov.dy_sum);
		g_ov.peak = fmax(g_ov.peak, distance);
		/* The preview already carries each movement. Write diagnostics
		 * once at release instead of replacing a file for every sample. */
		navigation_preview(server, distance);
		return true;
	}

	if (g_ov.mode != LUMEN_GEST_TRACKING_4F || !g_ov.base_ws) {
		return false;
	}
	(void)fingers;
	g_ov.dx_sum += dx;
	g_ov.dy_sum += dy;
	double t_ms = time_msec > 0 ? (double)time_msec : lumen_ov_now_ms();
	lumen_ov_record_sample(t_ms, g_ov.dx_sum);

	int dir = g_ov.dx_sum < 0.0 ? 1 : (g_ov.dx_sum > 0.0 ? -1 : 0);
	struct workspace *cand = dir > 0 ? g_ov.next_ws : (dir < 0 ? g_ov.prev_ws : NULL);
	g_ov.dir = dir;

	if (lumen_ws_reduced_motion()) {
		g_ov.visual_offset = 0.0;
		if (g_ov.neighbor_ws && g_ov.neighbor_ws->tree) {
			wlr_scene_node_set_position(&g_ov.neighbor_ws->tree->node, 0, 0);
			wlr_scene_node_set_enabled(&g_ov.neighbor_ws->tree->node, false);
		}
		g_ov.neighbor_ws = NULL;
		if (g_ov.base_ws->tree) {
			wlr_scene_node_set_position(&g_ov.base_ws->tree->node, 0, 0);
		}
	} else if (cand != NULL) {
		double lw = (double)g_ov.layout_width;
		g_ov.visual_offset = lumen_ov_clamp(g_ov.dx_sum, -lw, lw);
		if (g_ov.neighbor_ws && g_ov.neighbor_ws != cand && g_ov.neighbor_ws->tree) {
			wlr_scene_node_set_position(&g_ov.neighbor_ws->tree->node, 0, 0);
			wlr_scene_node_set_enabled(&g_ov.neighbor_ws->tree->node, false);
		}
		g_ov.neighbor_ws = cand;
		if (cand->tree) {
			wlr_scene_node_set_enabled(&cand->tree->node, true);
			wlr_scene_node_set_position(&cand->tree->node,
				(int)lround(g_ov.visual_offset + (double)dir * lw), 0);
		}
		if (g_ov.base_ws->tree) {
			wlr_scene_node_set_position(&g_ov.base_ws->tree->node,
				(int)lround(g_ov.visual_offset), 0);
		}
		lumen_ov_schedule_outputs(server);
	} else {
		/* Elastic rubber-band boundary damping */
		double limit = (double)g_ov.out_width * LUMEN_OV_4F_BOUNDARY_FRAC;
		double mag = fabs(g_ov.dx_sum);
		double sign = g_ov.dx_sum < 0.0 ? -1.0 : (g_ov.dx_sum > 0.0 ? 1.0 : 0.0);
		g_ov.visual_offset = sign * (limit * mag) / (limit + mag + 1e-6);
		if (g_ov.neighbor_ws && g_ov.neighbor_ws->tree) {
			wlr_scene_node_set_position(&g_ov.neighbor_ws->tree->node, 0, 0);
			wlr_scene_node_set_enabled(&g_ov.neighbor_ws->tree->node, false);
		}
		g_ov.neighbor_ws = NULL;
		if (g_ov.base_ws->tree) {
			wlr_scene_node_set_position(&g_ov.base_ws->tree->node,
				(int)lround(g_ov.visual_offset), 0);
		}
		lumen_ov_schedule_outputs(server);
	}

	lumen_ov_publish_gesture(server);
	return true;
}

static void
lumen_gest_finish_4f(struct server *server, struct workspace *commit_ws, int settle_ms)
{
	lumen_gest_reset_trees(server);
	lumen_gest_clear_refs();
	g_ov.last_settle_ms = settle_ms;
	if (commit_ws && server && commit_ws != server->workspaces.current) {
		g_ov.in_gesture_switch = true;
		workspaces_switch_to(commit_ws, /* update_focus */ true);
		g_ov.in_gesture_switch = false;
	}
	lumen_ov_schedule_outputs(server);
	lumen_ov_publish_gesture(server);
}

bool
lumen_gesture_swipe_end(struct seat *seat, uint32_t time_msec, bool cancelled)
{
	if (!seat || !seat->server) {
		return false;
	}
	struct server *server = seat->server;
	if (g_ov.mode == LUMEN_GEST_NAVIGATION) {
		lumen_ov_record_sample(time_msec, g_ov.dy_sum);
		navigation_end(server, cancelled);
		return true;
	}

	if (g_ov.mode != LUMEN_GEST_TRACKING_4F || !g_ov.base_ws) {
		return false;
	}
	(void)time_msec;
	double vx = lumen_ov_compute_velocity();
	int dir = g_ov.dx_sum < 0.0 ? 1 : (g_ov.dx_sum > 0.0 ? -1 : 0);
	struct workspace *target_ws = dir > 0 ? g_ov.next_ws : (dir < 0 ? g_ov.prev_ws : NULL);
	double out_w = g_ov.out_width > 0 ? (double)g_ov.out_width : 1280.0;
	double lw = g_ov.layout_width > 0 ? (double)g_ov.layout_width : out_w;
	double frac = fabs(g_ov.dx_sum) / out_w;
	double aligned_vx = dir > 0 ? -vx : (dir < 0 ? vx : 0.0);

	bool should_commit = !cancelled && target_ws != NULL
		&& (frac >= LUMEN_OV_4F_COMMIT_FRAC
			|| (aligned_vx >= LMNavigationPadFlickSpeed
				&& fabs(g_ov.dx_sum) >= LMNavigationPadFlickMin));
	bool reduced = lumen_ws_reduced_motion();

	snprintf(g_ov.last_outcome, sizeof(g_ov.last_outcome), "%s",
		should_commit ? "commit" : "rebound");
	g_ov.last_vx = vx;
	g_ov.last_frac = frac;
	g_ov.last_reduced_motion = reduced;

	if (reduced) {
		lumen_gest_finish_4f(server, should_commit ? target_ws : NULL, 0);
		return true;
	}

	double dest = should_commit ? (-(double)dir * lw) : 0.0;
	int64_t now_ns = lumen_ov_now_ns();
	g_ov.commit_ws = should_commit ? target_ws : NULL;
	g_ov.settle_start_ns = now_ns;
	if (should_commit && target_ws && target_ws->tree) {
		if (g_ov.neighbor_ws && g_ov.neighbor_ws != target_ws && g_ov.neighbor_ws->tree) {
			wlr_scene_node_set_position(&g_ov.neighbor_ws->tree->node, 0, 0);
			wlr_scene_node_set_enabled(&g_ov.neighbor_ws->tree->node, false);
		}
		g_ov.neighbor_ws = target_ws;
		wlr_scene_node_set_enabled(&target_ws->tree->node, true);
	}

	lumen_ov_spring_init(&g_ov.spring, g_ov.visual_offset, dest,
		lumen_ov_clamp(vx, -4000.0, 4000.0),
		LMSpringSpatialSlow.omega, LMSpringSpatialSlow.damping,
		0.5, now_ns);
	if (!g_ov.spring.active) {
		lumen_gest_finish_4f(server, g_ov.commit_ws, 0);
		return true;
	}
	g_ov.mode = LUMEN_GEST_SETTLING_4F;
	g_ov.last_settle_ms = 0;
	lumen_ov_schedule_outputs(server);
	lumen_ov_publish_gesture(server);
	return true;
}

void
lumen_gesture_tick(struct output *output)
{
	if (!output || !output->server) return;
	if (g_ov.desktop_slide.active) {
		bool moving = lumen_ov_spring_step(&g_ov.desktop_slide, lumen_ov_now_ns());
		desktop_position(output->server, g_ov.desktop_slide.value);
		if (moving) wlr_output_schedule_frame(output->wlr_output);
	}
	if (g_ov.mode != LUMEN_GEST_SETTLING_4F) {
		return;
	}
	struct server *server = output->server;
	if (lumen_ws_reduced_motion()) {
		lumen_gest_finish_4f(server, g_ov.commit_ws, 0);
		return;
	}
	int64_t now_ns = lumen_ov_now_ns();
	bool moving = lumen_ov_spring_step(&g_ov.spring, now_ns);
	g_ov.visual_offset = g_ov.spring.value;

	double lw = (double)(g_ov.layout_width > 0 ? g_ov.layout_width : 1280);
	if (g_ov.base_ws && g_ov.base_ws->tree) {
		wlr_scene_node_set_position(&g_ov.base_ws->tree->node,
			(int)lround(g_ov.visual_offset), 0);
	}
	if (g_ov.neighbor_ws && g_ov.neighbor_ws->tree) {
		wlr_scene_node_set_enabled(&g_ov.neighbor_ws->tree->node, true);
		wlr_scene_node_set_position(&g_ov.neighbor_ws->tree->node,
			(int)lround(g_ov.visual_offset + (double)g_ov.dir * lw), 0);
	}
	if (!moving) {
		int ms = (int)((now_ns - g_ov.settle_start_ns) / 1000000LL);
		lumen_gest_finish_4f(server, g_ov.commit_ws, ms < 1 ? 1 : ms);
		return;
	}
	wlr_output_schedule_frame(output->wlr_output);
}

/* --- Multi-client UNIX socket command handler --- */

static void
lumen_ov_handle_cmd(struct server *server, struct lumen_ov_client *client,
		const char *line)
{
	char cmd[64];
	if (!ws_json_get_str(line, "cmd", cmd, sizeof(cmd))) {
		return;
	}
	if (!strcmp(cmd, "state")) {
		struct buf b = BUF_INIT;
		lumen_ov_build_overview_json(server, &b, "overview");
		lumen_ov_send_fd(client->fd, b.data, (size_t)b.len);
		buf_reset(&b);
		lumen_ov_build_gesture_json(server, &b);
		lumen_ov_send_fd(client->fd, b.data, (size_t)b.len);
		buf_reset(&b);
		return;
	}
	if (!strcmp(cmd, "desktop")) {
		lumen_desktop_toggle(server);
		return;
	}
	if (!strcmp(cmd, "toggle")) {
		lumen_overview_toggle(server);
		return;
	}
	if (!strcmp(cmd, "open")) {
		lumen_overview_set_open(server, true);
		return;
	}
	if (!strcmp(cmd, "close")) {
		bool restore = ws_json_get_bool(line, "restore_focus", true);
		lumen_ov_close_internal(server, restore);
		return;
	}
	if (!strcmp(cmd, "activate")) {
		uint64_t view_id = 0;
		ws_json_get_u64(line, "view_id", &view_id);
		lumen_ov_activate_view(server, view_id);
		return;
	}
	if (!strcmp(cmd, "close_view")) {
		/* Explicitly close a single highlighted view; never close_all. */
		uint64_t view_id = 0;
		if (ws_json_get_u64(line, "view_id", &view_id) && view_id > 0) {
			struct view *v = lumen_ws_find_view(server, view_id);
			if (v) {
				view_close(v);
			}
		}
		return;
	}
	if (!strcmp(cmd, "move_view")) {
		uint64_t view_id = 0;
		if (!ws_json_get_u64(line, "view_id", &view_id) || !view_id) {
			return;
		}
		struct view *v = lumen_ws_find_view(server, view_id);
		if (!v) {
			return;
		}
		bool follow = ws_json_get_bool(line, "follow", false);
		bool create = ws_json_get_bool(line, "create", false);
		struct workspace *target = NULL;
		if (create) {
			target = lumen_workspace_create(server, NULL, false);
		} else {
			int ws_idx = -1;
			if (ws_json_get_int(line, "workspace", &ws_idx)) {
				target = lumen_workspace_at(server, ws_idx);
			} else if (ws_json_get_int(line, "index", &ws_idx)) {
				target = lumen_workspace_at(server, ws_idx);
			}
		}
		if (target) {
			lumen_view_move_to_workspace_safe(v, target, follow, false);
			lumen_ov_write_state_file(server);
		}
		return;
	}
	if (!strcmp(cmd, "switch_workspace")) {
		int ws_idx = -1;
		if (ws_json_get_int(line, "index", &ws_idx)) {
			struct workspace *ws = lumen_workspace_at(server, ws_idx);
			if (ws) {
				workspaces_switch_to(ws, !g_ov.open);
			}
		}
		return;
	}
	if (!strcmp(cmd, "create_workspace")) {
		bool sw = ws_json_get_bool(line, "switch", true);
		struct workspace *ws = lumen_workspace_create(server, NULL, false);
		if (ws && sw) {
			workspaces_switch_to(ws, !g_ov.open);
		}
		return;
	}
	if (!strcmp(cmd, "gesture")) {
		if (!getenv("LUMEN_SESSION_TEST") && !getenv("LUMEN_OVERVIEW_TEST")) {
			return;
		}
		char ev[32];
		if (!ws_json_get_str(line, "event", ev, sizeof(ev))) {
			return;
		}
		int fingers = 4;
		ws_json_get_int(line, "fingers", &fingers);
		uint64_t t_ms = 0;
		ws_json_get_u64(line, "time_msec", &t_ms);
		if (!strcmp(ev, "pinch_begin")) {
			lumen_pinch_begin(&server->seat, t_ms, fingers);
		} else if (!strcmp(ev, "pinch_update")) {
			double scale = 1;
			lumen_ov_json_get_double(line, "scale", &scale);
			lumen_pinch_update(&server->seat, t_ms, scale);
		} else if (!strcmp(ev, "pinch_end")) {
			lumen_pinch_end(&server->seat, t_ms, ws_json_get_bool(line, "cancelled", false));
		} else if (!strcmp(ev, "swipe_begin")) {
			lumen_gesture_swipe_begin(&server->seat, (uint32_t)t_ms, (uint32_t)fingers);
		} else if (!strcmp(ev, "swipe_update")) {
			double dx = 0.0, dy = 0.0;
			lumen_ov_json_get_double(line, "dx", &dx);
			lumen_ov_json_get_double(line, "dy", &dy);
			lumen_gesture_swipe_update(&server->seat, (uint32_t)t_ms, (uint32_t)fingers, dx, dy);
		} else if (!strcmp(ev, "swipe_end")) {
			bool cancelled = ws_json_get_bool(line, "cancelled", false);
			lumen_gesture_swipe_end(&server->seat, (uint32_t)t_ms, cancelled);
		}
		return;
	}
}

static int
lumen_ov_client_event(int fd, uint32_t mask, void *data)
{
	struct lumen_ov_client *c = data;
	bool hangup = (mask & (WL_EVENT_HANGUP | WL_EVENT_ERROR)) != 0;
	if (mask & WL_EVENT_READABLE) {
		for (;;) {
			if (c->rx_len >= sizeof(c->rx) - 1) {
				c->rx_len = 0;
			}
			ssize_t n = read(fd, c->rx + c->rx_len, sizeof(c->rx) - 1 - c->rx_len);
			if (n < 0) {
				if (errno == EINTR) {
					continue;
				}
				if (errno == EAGAIN) {
					break;
				}
				lumen_ov_drop_client(c);
				return 0;
			}
			if (n == 0) {
				lumen_ov_drop_client(c);
				return 0;
			}
			c->rx_len += (size_t)n;
			c->rx[c->rx_len] = '\0';
			char *start = c->rx;
			char *nl;
			while ((nl = strchr(start, '\n')) != NULL) {
				*nl = '\0';
				lumen_ov_handle_cmd(g_ov.server, c, start);
				start = nl + 1;
			}
			size_t rem = (size_t)(c->rx + c->rx_len - start);
			if (rem > 0 && start != c->rx) {
				memmove(c->rx, start, rem);
			}
			c->rx_len = rem;
		}
	}
	if (hangup) {
		lumen_ov_drop_client(c);
	}
	return 0;
}

static int
lumen_ov_accept(int fd, uint32_t mask, void *data)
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
	for (int i = 0; i < LUMEN_OV_MAX_CLIENTS; i++) {
		if (g_ov.clients[i].fd < 0) {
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
	struct lumen_ov_client *c = &g_ov.clients[slot];
	c->fd = cfd;
	c->rx_len = 0;
	c->source = wl_event_loop_add_fd(
		server->wl_event_loop, cfd,
		WL_EVENT_READABLE | WL_EVENT_HANGUP | WL_EVENT_ERROR,
		lumen_ov_client_event, c);
	struct buf b = BUF_INIT;
	lumen_ov_build_overview_json(server, &b, "overview");
	lumen_ov_send_fd(cfd, b.data, (size_t)b.len);
	buf_reset(&b);
	lumen_ov_build_gesture_json(server, &b);
	lumen_ov_send_fd(cfd, b.data, (size_t)b.len);
	buf_reset(&b);
	return 0;
}

void
lumen_overview_init(struct server *server)
{
	g_ov.server = server;
	g_ov.listen_fd = -1;
	g_ov.open = false;
	g_ov.mode = LUMEN_GEST_IDLE;
	snprintf(g_ov.last_outcome, sizeof(g_ov.last_outcome), "%s", "idle");
	for (int i = 0; i < LUMEN_OV_MAX_CLIENTS; i++) {
		g_ov.clients[i].fd = -1;
	}
	if (!server || !server->wl_event_loop || !getenv("LUMEN_SESSION")) {
		return;
	}
	const char *runtime = getenv("XDG_RUNTIME_DIR");
	if (!runtime || !*runtime) {
		return;
	}
	int ns = snprintf(g_ov.state_path, sizeof(g_ov.state_path),
		"%s/lumen-overview-state.json", runtime);
	if (ns <= 0 || (size_t)ns >= sizeof(g_ov.state_path)) {
		g_ov.state_path[0] = '\0';
	}
	int n = snprintf(g_ov.socket_path, sizeof(g_ov.socket_path),
		"%s/lumen-overview.sock", runtime);
	if (n <= 0 || (size_t)n >= sizeof(g_ov.socket_path)) {
		g_ov.socket_path[0] = '\0';
		return;
	}
	int fd = socket(AF_UNIX, SOCK_STREAM | SOCK_NONBLOCK | SOCK_CLOEXEC, 0);
	if (fd < 0) {
		return;
	}
	unlink(g_ov.socket_path);
	struct sockaddr_un addr = {0};
	addr.sun_family = AF_UNIX;
	memcpy(addr.sun_path, g_ov.socket_path, (size_t)n + 1);
	if (bind(fd, (struct sockaddr *)&addr, sizeof(addr)) != 0
			|| chmod(g_ov.socket_path, 0600) != 0
			|| listen(fd, 8) != 0) {
		close(fd);
		unlink(g_ov.socket_path);
		g_ov.socket_path[0] = '\0';
		return;
	}
	g_ov.listen_fd = fd;
	g_ov.listen_source = wl_event_loop_add_fd(
		server->wl_event_loop, fd, WL_EVENT_READABLE,
		lumen_ov_accept, server);
	lumen_ov_write_state_file(server);
}

void
lumen_overview_finish(struct server *server)
{
	(void)server;
	for (int i = 0; i < LUMEN_OV_MAX_CLIENTS; i++) {
		lumen_ov_drop_client(&g_ov.clients[i]);
	}
	if (g_ov.listen_source) {
		wl_event_source_remove(g_ov.listen_source);
		g_ov.listen_source = NULL;
	}
	if (g_ov.listen_fd >= 0) {
		close(g_ov.listen_fd);
		g_ov.listen_fd = -1;
	}
	if (g_ov.socket_path[0]) {
		unlink(g_ov.socket_path);
		g_ov.socket_path[0] = '\0';
	}
	if (g_ov.state_path[0]) {
		unlink(g_ov.state_path);
		g_ov.state_path[0] = '\0';
	}
	free(g_ov.last_json);
	g_ov.last_json = NULL;
	lumen_gest_clear_refs();
	g_ov.server = NULL;
}
