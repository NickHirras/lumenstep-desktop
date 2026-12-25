/* SPDX-License-Identifier: GPL-2.0-only */
/* Included in src/view.c after window-spring.h. Implements:
 *   1. Shake-to-Locate Cursor (spatialFast spring, exact hotspot alignment,
 *      smooth return to 1.0x within ~600 ms, strict suppression during button
 *      presses/drags, interactive move/resize, pointer constraints, session lock,
 *      hidden cursor, and Reduce Motion).
 *   2. Magnetic 4-Corner Picture-in-Picture (always-on-top, 16-unit work-area
 *      margin, velocity-projected corner snap on spatialDefault, 28-unit edge
 *      tuck peek handle, click-to-untuck, keyboard corner cycle & tuck, and
 *      layout/output recomputation).
 *
 * When LUMEN_PIP_TEST or LUMEN_SESSION_TEST is set, publishes observable JSON
 * state atomically to $XDG_RUNTIME_DIR/lumen-pip-cursor-state.json. */
#include <cairo.h>
#include <drm_fourcc.h>
#include <fcntl.h>
#include <limits.h>
#include <linux/input-event-codes.h>
#include <stdio.h>
#include <strings.h>
#include <unistd.h>
#include <wlr/interfaces/wlr_buffer.h>
#include <wlr/types/wlr_compositor.h>
#include <wlr/types/wlr_cursor.h>
#include <wlr/types/wlr_xcursor_manager.h>
#include "buffer.h"
#include "input/cursor.h"
#include "window-rules.h"

#define LUMEN_SHAKE_SAMPLES 64
#define LUMEN_SHAKE_WINDOW_NS 450000000LL
#define LUMEN_SHAKE_STROKE_MIN 24.0
#define LUMEN_SHAKE_DIST_MIN 220.0
#define LUMEN_SHAKE_REVERSALS_MIN 3
#define LUMEN_SHAKE_TARGET_SCALE 2.75
#define LUMEN_SHAKE_HOLD_NS 200000000LL
#define LUMEN_SHAKE_DECAY_OMEGA 18.0

#define LUMEN_PIP_MARGIN LMSpace4
#define LUMEN_PIP_PEEK 28
#define LUMEN_PIP_VEL_PROJ 0.14
#define LUMEN_PIP_VEL_WINDOW_NS 80000000LL
#define LUMEN_PIP_VEL_STALE_NS 65000000LL
#define LUMEN_PIP_VEL_MIN_SPAN_NS 8000000LL
#define LUMEN_PIP_VEL_MAX 6000.0
#define LUMEN_PIP_SPRING_VEL_MAX 4000.0

struct lumen_shake_sample {
	int64_t t_ns;
	double dx, dy;
};

enum lumen_shake_cursor_kind {
	LUMEN_SHAKE_CUR_NONE = 0,
	LUMEN_SHAKE_CUR_XCURSOR,
	LUMEN_SHAKE_CUR_SURFACE,
};

static struct lumen_cursor_shake_state {
	struct lumen_shake_sample samples[LUMEN_SHAKE_SAMPLES];
	int head;
	int count;

	bool active;
	bool decaying;
	int64_t hold_until_ns;
	struct lumen_spring scale_spring;
	double current_scale;
	double peak_scale;
	int last_reversals;
	char suppressed_reason[32];

	enum lumen_shake_cursor_kind base_kind;
	char base_name[64];
	struct wlr_surface *base_surface;
	struct wl_listener base_surface_destroy;
	bool base_surface_listening;
	bool base_hidden;

	int base_w, base_h;
	int32_t base_hot_x, base_hot_y;
	int rendered_w, rendered_h;
	int32_t rendered_hot_x, rendered_hot_y;
	int rendered_bscale;
	bool rendered_valid;

	struct server *server;
} g_shake = {
	.current_scale = 1.0,
	.peak_scale = 1.0,
};

static char *g_pip_cursor_last_json;

static bool
lumen_pip_test_enabled(void)
{
	const char *a = getenv("LUMEN_PIP_TEST");
	const char *b = getenv("LUMEN_SESSION_TEST");
	return (a && *a && strcmp(a, "0")) || (b && *b && strcmp(b, "0"));
}

static const char *
lumen_pip_corner_name(enum lumen_pip_corner corner)
{
	switch (corner) {
	case LUMEN_PIP_TOP_LEFT: return "top-left";
	case LUMEN_PIP_TOP_RIGHT: return "top-right";
	case LUMEN_PIP_BOTTOM_LEFT: return "bottom-left";
	case LUMEN_PIP_BOTTOM_RIGHT: return "bottom-right";
	}
	return "bottom-right";
}

static void
lumen_schedule_all_outputs(struct server *server)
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

void
lumen_pip_cursor_publish_state(struct server *server)
{
	if (!server || !lumen_pip_test_enabled()) {
		return;
	}
	const char *run = getenv("XDG_RUNTIME_DIR");
	char target[PATH_MAX];
	if (!run || !*run || snprintf(target, sizeof(target),
			"%s/lumen-pip-cursor-state.json", run) >= (int)sizeof(target)) {
		return;
	}

	char *buf = NULL;
	size_t len = 0, cap = 0;
	bool ok = true;
	char head[512];
	int n = snprintf(head, sizeof(head),
		"{\"reduced_motion\":%s,\"cursor\":{\"active\":%s,\"decaying\":%s,"
		"\"scale\":%.4f,\"peak_scale\":%.4f,\"target_scale\":%.4f,"
		"\"reversals\":%d,\"base_w\":%d,\"base_h\":%d,"
		"\"base_hotspot_x\":%d,\"base_hotspot_y\":%d,"
		"\"width\":%d,\"height\":%d,\"hotspot_x\":%d,\"hotspot_y\":%d,"
		"\"suppressed\":",
		lumen_reduced_motion() ? "true" : "false",
		g_shake.active ? "true" : "false",
		g_shake.decaying ? "true" : "false",
		g_shake.current_scale,
		g_shake.peak_scale,
		g_shake.active ? g_shake.scale_spring.destination : 1.0,
		g_shake.last_reversals,
		g_shake.base_w > 0 ? g_shake.base_w : 24,
		g_shake.base_h > 0 ? g_shake.base_h : 24,
		g_shake.base_hot_x,
		g_shake.base_hot_y,
		g_shake.rendered_valid ? g_shake.rendered_w : (g_shake.base_w > 0 ? g_shake.base_w : 24),
		g_shake.rendered_valid ? g_shake.rendered_h : (g_shake.base_h > 0 ? g_shake.base_h : 24),
		g_shake.rendered_valid ? g_shake.rendered_hot_x : g_shake.base_hot_x,
		g_shake.rendered_valid ? g_shake.rendered_hot_y : g_shake.base_hot_y);
	ok = ok && n > 0 && lumen_buf_add(&buf, &len, &cap, head, (size_t)n)
		&& lumen_buf_json_str(&buf, &len, &cap, g_shake.suppressed_reason)
		&& lumen_buf_add(&buf, &len, &cap, "},\"pip_views\":[", 15);

	bool first = true;
	struct view *v;
	wl_list_for_each(v, &server->views, link) {
		if (!ok || !v->pip.enabled || !v->mapped) {
			continue;
		}
		const char *app_id = view_get_string_prop(v, "app_id");
		const char *title = view_get_string_prop(v, "title");
		const char *edge = v->pip.tucked
			? (v->pip.tuck_side < 0 ? "left" : "right") : "none";
		char item[512];
		int m = snprintf(item, sizeof(item),
			"%s{\"id\":%llu,\"app_id\":",
			first ? "" : ",", (unsigned long long)v->lumen_id);
		first = false;
		ok = ok && m > 0 && lumen_buf_add(&buf, &len, &cap, item, (size_t)m)
			&& lumen_buf_json_str(&buf, &len, &cap, app_id)
			&& lumen_buf_add(&buf, &len, &cap, ",\"title\":", 9)
			&& lumen_buf_json_str(&buf, &len, &cap, title);
		int k = snprintf(item, sizeof(item),
			",\"corner\":\"%s\",\"tucked\":%s,\"tuck_edge\":\"%s\","
			"\"animating\":%s,\"x\":%d,\"y\":%d,\"width\":%d,\"height\":%d,"
			"\"target_x\":%d,\"target_y\":%d,"
			"\"peek_x\":%d,\"peek_y\":%d,\"peek_w\":%d,\"peek_h\":%d,"
			"\"always_on_top\":%s,\"radius\":%d}",
			lumen_pip_corner_name(v->pip.corner),
			v->pip.tucked ? "true" : "false",
			edge,
			v->pip.animating ? "true" : "false",
			v->current.x, v->current.y, v->current.width, v->current.height,
			v->pip.target_x, v->pip.target_y,
			v->pip.peek_box.x, v->pip.peek_box.y,
			v->pip.peek_box.width, v->pip.peek_box.height,
			view_is_always_on_top(v) ? "true" : "false",
			lumen_view_present_radius(v));
		ok = ok && k > 0 && lumen_buf_add(&buf, &len, &cap, item, (size_t)k);
	}
	ok = ok && lumen_buf_add(&buf, &len, &cap, "]}\n", 3);
	if (!ok) {
		free(buf);
		return;
	}
	if (g_pip_cursor_last_json && strcmp(g_pip_cursor_last_json, buf) == 0) {
		free(buf);
		return;
	}
	char tmp[PATH_MAX + 32];
	if (snprintf(tmp, sizeof(tmp), "%s.%ld.tmp", target, (long)getpid()) >= (int)sizeof(tmp)) {
		free(buf);
		return;
	}
	int fd = open(tmp, O_WRONLY | O_CREAT | O_TRUNC, 0600);
	if (fd < 0) {
		free(buf);
		return;
	}
	size_t off = 0;
	while (off < len) {
		ssize_t w = write(fd, buf + off, len - off);
		if (w <= 0) {
			close(fd);
			unlink(tmp);
			free(buf);
			return;
		}
		off += (size_t)w;
	}
	if (close(fd) != 0 || rename(tmp, target) != 0) {
		unlink(tmp);
		free(buf);
		return;
	}
	free(g_pip_cursor_last_json);
	g_pip_cursor_last_json = buf;
}

/* =========================================================================
 * 1. Shake-to-Locate Cursor
 * ========================================================================= */

static void
lumen_shake_detach_surface(void)
{
	if (g_shake.base_surface_listening) {
		wl_list_remove(&g_shake.base_surface_destroy.link);
		wl_list_init(&g_shake.base_surface_destroy.link);
		g_shake.base_surface_listening = false;
	}
	g_shake.base_surface = NULL;
}

static void
lumen_shake_surface_destroyed(struct wl_listener *listener, void *data)
{
	(void)listener;
	(void)data;
	lumen_shake_detach_surface();
	if (g_shake.base_kind == LUMEN_SHAKE_CUR_SURFACE) {
		g_shake.base_kind = LUMEN_SHAKE_CUR_NONE;
	}
}

static void
lumen_shake_record_xcursor(const char *name)
{
	lumen_shake_detach_surface();
	g_shake.base_kind = LUMEN_SHAKE_CUR_XCURSOR;
	g_shake.base_hidden = false;
	if (name && *name) {
		snprintf(g_shake.base_name, sizeof(g_shake.base_name), "%s", name);
	} else {
		g_shake.base_name[0] = '\0';
	}
}

static const char *
lumen_cursor_shake_suppression(struct seat *seat)
{
	if (!seat || !seat->server) {
		return "none";
	}
	if (lumen_reduced_motion()) {
		return "reduced-motion";
	}
	if (seat->current_constraint != NULL) {
		return "constraint";
	}
	if (seat->server->session_lock_manager
			&& seat->server->session_lock_manager->locked) {
		return "locked";
	}
	if (!seat->cursor_visible || g_shake.base_hidden) {
		return "hidden";
	}
	if (seat->server->input_mode != LAB_INPUT_STATE_PASSTHROUGH) {
		return "interactive";
	}
	if (seat->drag.active) {
		return "drag";
	}
	if (seat->seat->pointer_state.button_count > 0
			|| seat->bound_buttons.size > 0
			|| seat->pressed.surface != NULL
			|| seat->pressed.view != NULL) {
		return "button";
	}
	return NULL;
}

static void
lumen_draw_fallback_arrow(cairo_t *cr, int dst_w, int dst_h)
{
	double sx = (double)dst_w / 24.0;
	double sy = (double)dst_h / 24.0;
	cairo_save(cr);
	cairo_scale(cr, sx, sy);
	cairo_move_to(cr, 2.0, 2.0);
	cairo_line_to(cr, 2.0, 19.0);
	cairo_line_to(cr, 6.8, 14.8);
	cairo_line_to(cr, 10.2, 21.5);
	cairo_line_to(cr, 13.0, 20.1);
	cairo_line_to(cr, 9.7, 13.5);
	cairo_line_to(cr, 15.8, 13.5);
	cairo_close_path(cr);
	cairo_set_source_rgba(cr, 1.0, 1.0, 1.0, 1.0);
	cairo_set_line_width(cr, 2.2);
	cairo_set_line_join(cr, CAIRO_LINE_JOIN_ROUND);
	cairo_stroke_preserve(cr);
	cairo_set_source_rgba(cr, 0.08, 0.10, 0.14, 1.0);
	cairo_fill(cr);
	cairo_restore(cr);
}

static void
lumen_cursor_shake_apply(struct seat *seat, double scale)
{
	if (!seat || !seat->server || !seat->cursor || !seat->cursor_visible) {
		return;
	}
	scale = fmax(1.0, fmin(3.0, scale));
	int bscale = (int)ceilf(fmaxf(1.0f, output_max_scale(seat->server)));

	int src_base_w = 24, src_base_h = 24;
	int32_t src_base_hot_x = 2, src_base_hot_y = 2;
	double hot_fx = 2.0 / 24.0, hot_fy = 2.0 / 24.0;

	struct wlr_buffer *client_src = NULL;
	void *client_data = NULL;
	uint32_t client_fmt = 0;
	size_t client_stride = 0;
	int client_w = 0, client_h = 0;
	struct wlr_xcursor_image *xc_img = NULL;

	if (g_shake.base_kind == LUMEN_SHAKE_CUR_SURFACE
			&& g_shake.base_surface
			&& g_shake.base_surface->buffer
			&& g_shake.base_surface->buffer->source
			&& g_shake.base_surface->current.width > 0
			&& g_shake.base_surface->current.height > 0) {
		struct wlr_buffer *cand = g_shake.base_surface->buffer->source;
		if (wlr_buffer_begin_data_ptr_access(cand, WLR_BUFFER_DATA_PTR_ACCESS_READ,
				&client_data, &client_fmt, &client_stride)) {
			if ((client_fmt == DRM_FORMAT_ARGB8888 || client_fmt == DRM_FORMAT_XRGB8888)
					&& cand->width > 0 && cand->height > 0) {
				client_src = cand;
				client_w = cand->width;
				client_h = cand->height;
				src_base_w = g_shake.base_surface->current.width;
				src_base_h = g_shake.base_surface->current.height;
				src_base_hot_x = MAX(0, MIN(src_base_w - 1, g_shake.base_hot_x));
				src_base_hot_y = MAX(0, MIN(src_base_h - 1, g_shake.base_hot_y));
				hot_fx = (double)src_base_hot_x / (double)src_base_w;
				hot_fy = (double)src_base_hot_y / (double)src_base_h;
			} else {
				wlr_buffer_end_data_ptr_access(cand);
			}
		}
	}

	if (!client_src && seat->xcursor_manager) {
		const char *try_names[3] = {
			(g_shake.base_kind == LUMEN_SHAKE_CUR_XCURSOR && g_shake.base_name[0])
				? g_shake.base_name : "default",
			"default",
			"left_ptr",
		};
		float xscale = fminf(4.0f, fmaxf(1.0f, ceilf((float)bscale * (float)scale)));
		wlr_xcursor_manager_load(seat->xcursor_manager, 1.0f);
		wlr_xcursor_manager_load(seat->xcursor_manager, xscale);
		for (int i = 0; i < 3; ++i) {
			struct wlr_xcursor *xc1 = wlr_xcursor_manager_get_xcursor(
				seat->xcursor_manager, try_names[i], 1.0f);
			struct wlr_xcursor *xchi = wlr_xcursor_manager_get_xcursor(
				seat->xcursor_manager, try_names[i], xscale);
			if (xc1 && xc1->image_count > 0 && xc1->images[0]
					&& xc1->images[0]->width > 0 && xc1->images[0]->height > 0) {
				src_base_w = (int)xc1->images[0]->width;
				src_base_h = (int)xc1->images[0]->height;
				src_base_hot_x = (int32_t)xc1->images[0]->hotspot_x;
				src_base_hot_y = (int32_t)xc1->images[0]->hotspot_y;
				hot_fx = (double)src_base_hot_x / (double)src_base_w;
				hot_fy = (double)src_base_hot_y / (double)src_base_h;
				if (xchi && xchi->image_count > 0 && xchi->images[0]
						&& xchi->images[0]->width > 0 && xchi->images[0]->height > 0) {
					xc_img = xchi->images[0];
				} else {
					xc_img = xc1->images[0];
				}
				break;
			}
		}
	}

	int dst_w = MAX(1, (int)lround((double)src_base_w * scale));
	int dst_h = MAX(1, (int)lround((double)src_base_h * scale));
	int32_t hot_x = (int32_t)lround((double)dst_w * hot_fx);
	int32_t hot_y = (int32_t)lround((double)dst_h * hot_fy);
	hot_x = MAX(0, MIN(dst_w - 1, hot_x));
	hot_y = MAX(0, MIN(dst_h - 1, hot_y));

	g_shake.base_w = src_base_w;
	g_shake.base_h = src_base_h;
	g_shake.base_hot_x = src_base_hot_x;
	g_shake.base_hot_y = src_base_hot_y;

	if (g_shake.rendered_valid && g_shake.rendered_w == dst_w
			&& g_shake.rendered_h == dst_h
			&& g_shake.rendered_hot_x == hot_x
			&& g_shake.rendered_hot_y == hot_y
			&& g_shake.rendered_bscale == bscale) {
		if (client_src) {
			wlr_buffer_end_data_ptr_access(client_src);
		}
		return;
	}

	struct lab_data_buffer *buf = buffer_create_cairo(
		(uint32_t)dst_w, (uint32_t)dst_h, (float)bscale);
	if (!buf) {
		if (client_src) {
			wlr_buffer_end_data_ptr_access(client_src);
		}
		return;
	}

	cairo_t *cr = cairo_create(buf->surface);
	cairo_set_operator(cr, CAIRO_OPERATOR_SOURCE);
	cairo_set_source_rgba(cr, 0.0, 0.0, 0.0, 0.0);
	cairo_paint(cr);
	cairo_set_operator(cr, CAIRO_OPERATOR_OVER);

	if (client_src) {
		cairo_format_t cf = (client_fmt == DRM_FORMAT_ARGB8888)
			? CAIRO_FORMAT_ARGB32 : CAIRO_FORMAT_RGB24;
		cairo_surface_t *src = cairo_image_surface_create_for_data(
			client_data, cf, client_w, client_h, (int)client_stride);
		if (src && cairo_surface_status(src) == CAIRO_STATUS_SUCCESS) {
			cairo_scale(cr, (double)dst_w / (double)client_w,
				(double)dst_h / (double)client_h);
			cairo_set_source_surface(cr, src, 0.0, 0.0);
			cairo_pattern_set_filter(cairo_get_source(cr), CAIRO_FILTER_BILINEAR);
			cairo_paint(cr);
		} else {
			lumen_draw_fallback_arrow(cr, dst_w, dst_h);
		}
		if (src) {
			cairo_surface_destroy(src);
		}
		wlr_buffer_end_data_ptr_access(client_src);
	} else if (xc_img && xc_img->buffer) {
		cairo_surface_t *src = cairo_image_surface_create_for_data(
			xc_img->buffer, CAIRO_FORMAT_ARGB32,
			(int)xc_img->width, (int)xc_img->height, (int)(xc_img->width * 4));
		if (src && cairo_surface_status(src) == CAIRO_STATUS_SUCCESS) {
			cairo_scale(cr, (double)dst_w / (double)xc_img->width,
				(double)dst_h / (double)xc_img->height);
			cairo_set_source_surface(cr, src, 0.0, 0.0);
			cairo_pattern_set_filter(cairo_get_source(cr), CAIRO_FILTER_BILINEAR);
			cairo_paint(cr);
		} else {
			lumen_draw_fallback_arrow(cr, dst_w, dst_h);
		}
		if (src) {
			cairo_surface_destroy(src);
		}
	} else {
		lumen_draw_fallback_arrow(cr, dst_w, dst_h);
	}

	cairo_destroy(cr);
	cairo_surface_flush(buf->surface);

	wlr_cursor_set_buffer(seat->cursor, &buf->base, hot_x, hot_y, (float)bscale);
	wlr_buffer_drop(&buf->base);

	g_shake.rendered_w = dst_w;
	g_shake.rendered_h = dst_h;
	g_shake.rendered_hot_x = hot_x;
	g_shake.rendered_hot_y = hot_y;
	g_shake.rendered_bscale = bscale;
	g_shake.rendered_valid = true;
}

static void
lumen_cursor_shake_restore(struct seat *seat, bool restore_image)
{
	g_shake.active = false;
	g_shake.decaying = false;
	g_shake.current_scale = 1.0;
	g_shake.scale_spring.active = false;
	g_shake.scale_spring.value = 1.0;
	g_shake.scale_spring.velocity = 0.0;
	g_shake.scale_spring.destination = 1.0;
	g_shake.rendered_valid = false;
	g_shake.rendered_w = 0;
	g_shake.rendered_h = 0;

	if (!restore_image || !seat || !seat->cursor || !seat->cursor_visible
			|| g_shake.base_hidden) {
		return;
	}
	if (g_shake.base_kind == LUMEN_SHAKE_CUR_SURFACE && g_shake.base_surface) {
		wlr_cursor_set_surface(seat->cursor, g_shake.base_surface,
			g_shake.base_hot_x, g_shake.base_hot_y);
	} else if (g_shake.base_kind == LUMEN_SHAKE_CUR_XCURSOR && g_shake.base_name[0]) {
		wlr_cursor_set_xcursor(seat->cursor, seat->xcursor_manager,
			g_shake.base_name);
	} else {
		cursor_update_image(seat);
	}
}

bool
lumen_cursor_shake_active(void)
{
	return g_shake.active;
}

void
lumen_cursor_shake_cancel(struct seat *seat, bool restore_image)
{
	if (!g_shake.active) {
		return;
	}
	struct server *server = seat ? seat->server : g_shake.server;
	lumen_cursor_shake_restore(seat, restore_image);
	lumen_pip_cursor_publish_state(server);
}

void
lumen_cursor_shake_on_server_cursor(struct seat *seat, const char *name)
{
	g_shake.server = seat ? seat->server : g_shake.server;
	lumen_shake_record_xcursor(name);
	if (g_shake.active) {
		g_shake.rendered_valid = false;
		lumen_cursor_shake_apply(seat, g_shake.current_scale);
	}
}

bool
lumen_cursor_shake_on_shape(struct seat *seat, const char *shape_name)
{
	g_shake.server = seat ? seat->server : g_shake.server;
	lumen_shake_record_xcursor(shape_name);
	if (g_shake.active) {
		g_shake.rendered_valid = false;
		lumen_cursor_shake_apply(seat, g_shake.current_scale);
		return true;
	}
	return false;
}

bool
lumen_cursor_shake_on_surface(struct seat *seat, struct wlr_surface *surface,
		int32_t hot_x, int32_t hot_y)
{
	g_shake.server = seat ? seat->server : g_shake.server;
	lumen_shake_detach_surface();
	if (!surface) {
		g_shake.base_kind = LUMEN_SHAKE_CUR_NONE;
		g_shake.base_hidden = true;
		if (g_shake.active) {
			lumen_cursor_shake_restore(seat, false);
			lumen_pip_cursor_publish_state(seat->server);
		}
		return false;
	}
	g_shake.base_kind = LUMEN_SHAKE_CUR_SURFACE;
	g_shake.base_hidden = false;
	g_shake.base_surface = surface;
	g_shake.base_hot_x = hot_x;
	g_shake.base_hot_y = hot_y;
	g_shake.base_surface_destroy.notify = lumen_shake_surface_destroyed;
	wl_signal_add(&surface->events.destroy, &g_shake.base_surface_destroy);
	g_shake.base_surface_listening = true;
	if (g_shake.active) {
		g_shake.rendered_valid = false;
		lumen_cursor_shake_apply(seat, g_shake.current_scale);
		return true;
	}
	return false;
}

void
lumen_cursor_shake_finish(void)
{
	lumen_shake_detach_surface();
	g_shake.active = false;
	g_shake.decaying = false;
	g_shake.server = NULL;
}

static void
lumen_shake_analyze(int64_t now_ns, int *out_reversals, double *out_dist)
{
	int64_t cutoff = now_ns - LUMEN_SHAKE_WINDOW_NS;
	double total_dist = 0.0;
	double sum_ax = 0.0, sum_ay = 0.0;

	int start = (g_shake.head - g_shake.count + LUMEN_SHAKE_SAMPLES)
		% LUMEN_SHAKE_SAMPLES;
	for (int i = 0; i < g_shake.count; ++i) {
		struct lumen_shake_sample s = g_shake.samples[(start + i) % LUMEN_SHAKE_SAMPLES];
		if (s.t_ns < cutoff) {
			continue;
		}
		total_dist += hypot(s.dx, s.dy);
		sum_ax += fabs(s.dx);
		sum_ay += fabs(s.dy);
	}

	bool use_x = (sum_ax >= sum_ay);
	int dir = 0;
	double seg = 0.0;
	int reversals = 0;
	for (int i = 0; i < g_shake.count; ++i) {
		struct lumen_shake_sample s = g_shake.samples[(start + i) % LUMEN_SHAKE_SAMPLES];
		if (s.t_ns < cutoff) {
			continue;
		}
		double d = use_x ? s.dx : s.dy;
		if (d == 0.0) {
			continue;
		}
		if (dir == 0) {
			seg += d;
			if (fabs(seg) >= LUMEN_SHAKE_STROKE_MIN) {
				dir = seg > 0.0 ? 1 : -1;
				seg = 0.0;
			}
		} else if ((dir > 0 && d < 0.0) || (dir < 0 && d > 0.0)) {
			seg += d;
			if (fabs(seg) >= LUMEN_SHAKE_STROKE_MIN) {
				++reversals;
				dir = -dir;
				seg = 0.0;
			}
		} else {
			/* Same direction continues the stroke; reset opposite accumulator. */
			seg = 0.0;
		}
	}
	*out_reversals = reversals;
	*out_dist = total_dist;
}

void
lumen_cursor_shake_motion(struct seat *seat, double dx, double dy)
{
	if (!seat || !seat->server || (dx == 0.0 && dy == 0.0)) {
		return;
	}
	g_shake.server = seat->server;
	int64_t now_ns = lumen_now_ns();

	g_shake.samples[g_shake.head] = (struct lumen_shake_sample){
		.t_ns = now_ns, .dx = dx, .dy = dy,
	};
	g_shake.head = (g_shake.head + 1) % LUMEN_SHAKE_SAMPLES;
	if (g_shake.count < LUMEN_SHAKE_SAMPLES) {
		++g_shake.count;
	}

	int reversals = 0;
	double total_dist = 0.0;
	lumen_shake_analyze(now_ns, &reversals, &total_dist);
	bool triggered = (reversals >= LUMEN_SHAKE_REVERSALS_MIN
		&& total_dist >= LUMEN_SHAKE_DIST_MIN);

	const char *sup = lumen_cursor_shake_suppression(seat);
	if (sup) {
		if (triggered) {
			snprintf(g_shake.suppressed_reason,
				sizeof(g_shake.suppressed_reason), "%s", sup);
			g_shake.last_reversals = reversals;
			lumen_pip_cursor_publish_state(seat->server);
		}
		if (g_shake.active) {
			lumen_cursor_shake_restore(seat, true);
			lumen_pip_cursor_publish_state(seat->server);
		}
		return;
	}

	if (!triggered) {
		return;
	}

	g_shake.suppressed_reason[0] = '\0';
	g_shake.last_reversals = reversals;
	g_shake.hold_until_ns = now_ns + LUMEN_SHAKE_HOLD_NS;
	if (!g_shake.active) {
		g_shake.active = true;
		g_shake.decaying = false;
		g_shake.peak_scale = 1.0;
		g_shake.current_scale = 1.0;
		lumen_spring_init(&g_shake.scale_spring, 1.0, LUMEN_SHAKE_TARGET_SCALE,
			LMSpringSpatialFast.omega, LMSpringSpatialFast.damping, 0.005, now_ns);
	} else if (g_shake.decaying) {
		g_shake.decaying = false;
		lumen_spring_retarget(&g_shake.scale_spring, LUMEN_SHAKE_TARGET_SCALE,
			LMSpringSpatialFast.omega, LMSpringSpatialFast.damping, 0.005, now_ns);
	}
	lumen_schedule_all_outputs(seat->server);
	lumen_pip_cursor_publish_state(seat->server);
}

static void
lumen_cursor_shake_tick(struct output *output)
{
	if (!g_shake.active || !output || !output->server) {
		return;
	}
	struct seat *seat = &output->server->seat;
	const char *sup = lumen_cursor_shake_suppression(seat);
	if (sup) {
		snprintf(g_shake.suppressed_reason, sizeof(g_shake.suppressed_reason), "%s", sup);
		lumen_cursor_shake_restore(seat, true);
		lumen_pip_cursor_publish_state(output->server);
		return;
	}

	int64_t now_ns = lumen_now_ns();
	if (!g_shake.decaying && now_ns >= g_shake.hold_until_ns) {
		g_shake.decaying = true;
		lumen_spring_retarget(&g_shake.scale_spring, 1.0,
			LUMEN_SHAKE_DECAY_OMEGA, 1.0, 0.01, now_ns);
	}

	bool moving = lumen_spring_step(&g_shake.scale_spring, now_ns);
	double next_scale = fmax(1.0, fmin(3.0, g_shake.scale_spring.value));
	g_shake.current_scale = next_scale;
	if (next_scale > g_shake.peak_scale) {
		g_shake.peak_scale = next_scale;
	}

	if (g_shake.decaying && (!moving || next_scale <= 1.015)) {
		lumen_cursor_shake_restore(seat, true);
		lumen_pip_cursor_publish_state(output->server);
		return;
	}

	lumen_cursor_shake_apply(seat, next_scale);
	wlr_output_schedule_frame(output->wlr_output);
	lumen_pip_cursor_publish_state(output->server);
}

/* =========================================================================
 * 2. Magnetic 4-Corner Picture-in-Picture
 * ========================================================================= */

static void
lumen_pip_view_size(struct view *view, int *out_w, int *out_h)
{
	int w = view->pending.width > 0 ? view->pending.width : view->current.width;
	int h = view->pending.height > 0 ? view->pending.height : view->current.height;
	*out_w = w;
	*out_h = h;
}

static struct output *
lumen_pip_output(struct view *view)
{
	if (view->output && output_is_usable(view->output)) {
		return view->output;
	}
	struct output *out = output_nearest_to_cursor(view->server);
	if (out && output_is_usable(out)) {
		return out;
	}
	wl_list_for_each(out, &view->server->outputs, link) {
		if (output_is_usable(out)) {
			return out;
		}
	}
	return NULL;
}

static void
lumen_pip_corner_pos(struct view *view, struct output *out,
		enum lumen_pip_corner corner, int *out_x, int *out_y)
{
	struct wlr_box area = output_usable_area_in_layout_coords(out);
	struct border m = ssd_thickness(view);
	int w = 0, h = 0;
	lumen_pip_view_size(view, &w, &h);
	int left_x = area.x + LUMEN_PIP_MARGIN + m.left;
	int right_x = MAX(left_x, area.x + area.width - LUMEN_PIP_MARGIN - m.right - w);
	int top_y = area.y + LUMEN_PIP_MARGIN + m.top;
	int bottom_y = MAX(top_y, area.y + area.height - LUMEN_PIP_MARGIN - m.bottom - h);

	*out_x = (corner == LUMEN_PIP_TOP_LEFT || corner == LUMEN_PIP_BOTTOM_LEFT)
		? left_x : right_x;
	*out_y = (corner == LUMEN_PIP_TOP_LEFT || corner == LUMEN_PIP_TOP_RIGHT)
		? top_y : bottom_y;
}

static void
lumen_pip_tuck_pos(struct view *view, struct output *out, int side,
		enum lumen_pip_corner corner, int *out_x, int *out_y)
{
	struct wlr_box area = output_usable_area_in_layout_coords(out);
	struct border m = ssd_thickness(view);
	int w = 0, h = 0;
	lumen_pip_view_size(view, &w, &h);
	int top_y = area.y + LUMEN_PIP_MARGIN + m.top;
	int bottom_y = MAX(top_y, area.y + area.height - LUMEN_PIP_MARGIN - m.bottom - h);

	*out_x = (side < 0)
		? (area.x + LUMEN_PIP_PEEK - w - m.right)
		: (area.x + area.width - LUMEN_PIP_PEEK + m.left);
	*out_y = (corner == LUMEN_PIP_TOP_LEFT || corner == LUMEN_PIP_TOP_RIGHT)
		? top_y : bottom_y;
}

static void
lumen_pip_destroy_peek(struct view *view)
{
	if (!view) {
		return;
	}
	if (view->pip.peek_handle) {
		wlr_scene_node_destroy(&view->pip.peek_handle->node);
		view->pip.peek_handle = NULL;
	}
	view->pip.peek_box = (struct wlr_box){0};
}

static void
lumen_pip_sync_peek(struct view *view)
{
	if (!view || !view->pip.enabled || !view->pip.tucked || !view->mapped
			|| !view->scene_tree) {
		lumen_pip_destroy_peek(view);
		return;
	}
	struct output *out = lumen_pip_output(view);
	if (!out) {
		lumen_pip_destroy_peek(view);
		return;
	}
	int w = 0, h = 0;
	lumen_pip_view_size(view, &w, &h);
	if (w <= 0 || h <= 0) {
		lumen_pip_destroy_peek(view);
		return;
	}

	struct wlr_box area = output_usable_area_in_layout_coords(out);
	struct border m = ssd_thickness(view);
	int vis_h = MAX(48, h + m.top + m.bottom);
	int side = view->pip.tuck_side < 0 ? -1 : 1;
	bool dark = rc.theme_name && !strcasecmp(rc.theme_name, "LumenStep-Dark");

	if (view->pip.peek_handle) {
		wlr_scene_node_destroy(&view->pip.peek_handle->node);
		view->pip.peek_handle = NULL;
	}

	struct lab_data_buffer *buf = buffer_create_cairo(
		(uint32_t)LUMEN_PIP_PEEK, (uint32_t)vis_h, 2.0f);
	if (!buf) {
		return;
	}
	cairo_t *cr = cairo_create(buf->surface);
	cairo_set_operator(cr, CAIRO_OPERATOR_SOURCE);
	cairo_set_source_rgba(cr, 0.0, 0.0, 0.0, 0.0);
	cairo_paint(cr);
	cairo_set_operator(cr, CAIRO_OPERATOR_OVER);

	double r = (double)LMRadiusWindow;
	double pw = (double)LUMEN_PIP_PEEK;
	double ph = (double)vis_h;
	double q = 1.5707963267948966;

	cairo_new_path(cr);
	if (side < 0) {
		/* Flush on left output edge, rounded on inner right corners. */
		cairo_move_to(cr, 0.0, 0.5);
		cairo_line_to(cr, pw - r, 0.5);
		cairo_arc(cr, pw - r, r + 0.5, r - 0.5, -q, 0.0);
		cairo_line_to(cr, pw - 0.5, ph - r - 0.5);
		cairo_arc(cr, pw - r, ph - r - 0.5, r - 0.5, 0.0, q);
		cairo_line_to(cr, 0.0, ph - 0.5);
		cairo_close_path(cr);
	} else {
		/* Flush on right output edge, rounded on inner left corners. */
		cairo_move_to(cr, pw, 0.5);
		cairo_line_to(cr, r, 0.5);
		cairo_arc_negative(cr, r, r + 0.5, r - 0.5, -q, 2.0 * q);
		cairo_line_to(cr, 0.5, ph - r - 0.5);
		cairo_arc_negative(cr, r, ph - r - 0.5, r - 0.5, 2.0 * q, q);
		cairo_line_to(cr, pw, ph - 0.5);
		cairo_close_path(cr);
	}

	if (dark) {
		cairo_set_source_rgba(cr, 0x24 / 255.0, 0x29 / 255.0, 0x35 / 255.0, 0.96);
	} else {
		cairo_set_source_rgba(cr, 0xf6 / 255.0, 0xf8 / 255.0, 0xfc / 255.0, 0.96);
	}
	cairo_fill_preserve(cr);
	if (dark) {
		cairo_set_source_rgba(cr, 0x37 / 255.0, 0x3f / 255.0, 0x52 / 255.0, 1.0);
	} else {
		cairo_set_source_rgba(cr, 0xcb / 255.0, 0xd2 / 255.0, 0xe0 / 255.0, 1.0);
	}
	cairo_set_line_width(cr, 1.0);
	cairo_stroke(cr);

	/* Vertical accent grip pill above/below chevron */
	double cy = ph * 0.5;
	double grip_x = side < 0 ? 7.0 : pw - 7.0;
	if (dark) {
		cairo_set_source_rgba(cr, 0xb5 / 255.0, 0xc5 / 255.0, 1.0, 0.72);
	} else {
		cairo_set_source_rgba(cr, 0x28 / 255.0, 0x47 / 255.0, 0xc7 / 255.0, 0.72);
	}
	cairo_set_line_width(cr, 2.5);
	cairo_set_line_cap(cr, CAIRO_LINE_CAP_ROUND);
	cairo_move_to(cr, grip_x, cy - 22.0);
	cairo_line_to(cr, grip_x, cy + 22.0);
	cairo_stroke(cr);

	/* Directional chevron pointing inward toward the work area */
	double chev_x = side < 0 ? 17.5 : 10.5;
	double dir = side < 0 ? 1.0 : -1.0;
	if (dark) {
		cairo_set_source_rgba(cr, 0xe8 / 255.0, 0xed / 255.0, 0xf6 / 255.0, 1.0);
	} else {
		cairo_set_source_rgba(cr, 0x20 / 255.0, 0x2b / 255.0, 0x43 / 255.0, 1.0);
	}
	cairo_set_line_width(cr, 1.75);
	cairo_set_line_join(cr, CAIRO_LINE_JOIN_ROUND);
	cairo_move_to(cr, chev_x - 3.0 * dir, cy - 6.0);
	cairo_line_to(cr, chev_x + 3.0 * dir, cy);
	cairo_line_to(cr, chev_x - 3.0 * dir, cy + 6.0);
	cairo_stroke(cr);

	cairo_destroy(cr);
	cairo_surface_flush(buf->surface);

	view->pip.peek_handle = wlr_scene_buffer_create(view->scene_tree, &buf->base);
	wlr_buffer_drop(&buf->base);
	if (view->pip.peek_handle) {
		view->pip.peek_handle->point_accepts_input = lumen_never_input;
		wlr_scene_buffer_set_dest_size(view->pip.peek_handle, LUMEN_PIP_PEEK, vis_h);
		int lx = side < 0 ? (w + m.right - LUMEN_PIP_PEEK) : (-m.left);
		wlr_scene_node_set_position(&view->pip.peek_handle->node, lx, -m.top);
		wlr_scene_node_raise_to_top(&view->pip.peek_handle->node);
	}
	view->pip.peek_box = (struct wlr_box){
		.x = side < 0 ? area.x : (area.x + area.width - LUMEN_PIP_PEEK),
		.y = view->pip.target_y - m.top,
		.width = LUMEN_PIP_PEEK,
		.height = vis_h,
	};
	view->pip.peek_dark = dark;
}

static void
lumen_pip_start_motion(struct view *view, int tx, int ty, double vx, double vy)
{
	view->pip.target_x = tx;
	view->pip.target_y = ty;

	int start_x = view->current.x;
	int start_y = view->current.y;
	if (lumen_reduced_motion() || (start_x == tx && start_y == ty)) {
		view->pip.animating = false;
		view->pip.sx.active = false;
		view->pip.sy.active = false;
		view_move(view, tx, ty);
		lumen_pip_sync_peek(view);
		lumen_pip_cursor_publish_state(view->server);
		return;
	}

	int64_t now_ns = lumen_now_ns();
	double svx = fmax(-LUMEN_PIP_SPRING_VEL_MAX, fmin(LUMEN_PIP_SPRING_VEL_MAX, vx));
	double svy = fmax(-LUMEN_PIP_SPRING_VEL_MAX, fmin(LUMEN_PIP_SPRING_VEL_MAX, vy));
	lumen_spring_init(&view->pip.sx, start_x, tx,
		LMSpringSpatialDefault.omega, LMSpringSpatialDefault.damping, 0.5, now_ns);
	lumen_spring_init(&view->pip.sy, start_y, ty,
		LMSpringSpatialDefault.omega, LMSpringSpatialDefault.damping, 0.5, now_ns);
	view->pip.sx.velocity = svx;
	view->pip.sy.velocity = svy;
	view->pip.animating = true;
	lumen_pip_sync_peek(view);
	lumen_schedule_all_outputs(view->server);
	lumen_pip_cursor_publish_state(view->server);
}

static enum lumen_pip_corner
lumen_pip_pick_initial_corner(struct view *view, struct output *out)
{
	static const enum lumen_pip_corner order[4] = {
		LUMEN_PIP_BOTTOM_RIGHT,
		LUMEN_PIP_TOP_RIGHT,
		LUMEN_PIP_BOTTOM_LEFT,
		LUMEN_PIP_TOP_LEFT,
	};
	for (int i = 0; i < 4; ++i) {
		bool taken = false;
		struct view *other;
		wl_list_for_each(other, &view->server->views, link) {
			if (other == view || !other->pip.enabled || !other->mapped
					|| other->pip.tucked || other->output != out) {
				continue;
			}
			if (other->pip.corner == order[i]) {
				taken = true;
				break;
			}
		}
		if (!taken) {
			return order[i];
		}
	}
	return LUMEN_PIP_BOTTOM_RIGHT;
}

static void
lumen_pip_place_immediate(struct view *view, struct output *out)
{
	int tx = 0, ty = 0;
	if (view->pip.tucked) {
		lumen_pip_tuck_pos(view, out, view->pip.tuck_side, view->pip.corner, &tx, &ty);
	} else {
		lumen_pip_corner_pos(view, out, view->pip.corner, &tx, &ty);
	}
	view->pip.animating = false;
	view->pip.target_x = tx;
	view->pip.target_y = ty;
	int w = 0, h = 0;
	lumen_pip_view_size(view, &w, &h);
	if (w > 0 && h > 0) {
		view->pip.placed = true;
		view->pip.last_w = w;
		view->pip.last_h = h;
	}
	if (view->current.width <= 0 || view->current.height <= 0) {
		view->current.x = tx;
		view->current.y = ty;
	}
	view_move(view, tx, ty);
	lumen_pip_sync_peek(view);
	lumen_pip_cursor_publish_state(view->server);
}

void
lumen_pip_set_enabled(struct view *view, bool enabled)
{
	if (!view) {
		return;
	}
	if (!enabled) {
		view->pip.enabled = false;
		view->pip.animating = false;
		view->pip.tucked = false;
		view->pip.tuck_side = 0;
		view->pip.placed = false;
		lumen_pip_destroy_peek(view);
		lumen_pip_cursor_publish_state(view->server);
		return;
	}

	bool was_enabled = view->pip.enabled;
	view->pip.enabled = true;
	view_set_shade(view, false);
	if (view->maximized != VIEW_AXIS_NONE) {
		view_maximize(view, VIEW_AXIS_NONE, false);
	}
	if (view_is_tiled(view)) {
		view_set_untiled(view);
	}
	if (!view_is_always_on_top(view)) {
		view_toggle_always_on_top(view);
	}
	if (view->ssd_enabled && !view->ssd_titlebar_hidden) {
		view_set_ssd_mode(view, LAB_SSD_MODE_BORDER);
	}
	if (!was_enabled) {
		struct output *out = lumen_pip_output(view);
		if (out) {
			view_set_output(view, out);
			view->pip.corner = lumen_pip_pick_initial_corner(view, out);
			view->pip.tucked = false;
			view->pip.tuck_side = 0;
			lumen_pip_place_immediate(view, out);
		}
	}
	lumen_pip_cursor_publish_state(view->server);
}

void
lumen_pip_check_title(struct view *view)
{
	if (!view || view->pip.enabled || !view->mapped) {
		return;
	}
	const char *title = view_get_string_prop(view, "title");
	if (!title || !*title) {
		return;
	}
	if (!strcmp(title, "Watch — Picture in Picture")
			|| !strcmp(title, "Picture-in-Picture")
			|| !strcmp(title, "Picture in picture")) {
		lumen_pip_set_enabled(view, true);
	}
}

void
lumen_pip_on_grab(struct view *view)
{
	if (!view || !view->pip.enabled) {
		return;
	}
	view->pip.animating = false;
	view->pip.sx.active = false;
	view->pip.sy.active = false;
	view->pip.tucked = false;
	view->pip.tuck_side = 0;
	lumen_pip_destroy_peek(view);
	view->pip.vel_head = 0;
	view->pip.vel_count = 0;
	int64_t now_ns = lumen_now_ns();
	view->pip.vel_samples[0] = (struct lumen_pip_sample){
		.t_ns = now_ns, .x = view->current.x, .y = view->current.y,
	};
	view->pip.vel_head = 1;
	view->pip.vel_count = 1;
}

void
lumen_pip_on_move(struct view *view)
{
	if (!view || !view->pip.enabled) {
		return;
	}
	int64_t now_ns = lumen_now_ns();
	view->pip.vel_samples[view->pip.vel_head] = (struct lumen_pip_sample){
		.t_ns = now_ns, .x = view->current.x, .y = view->current.y,
	};
	view->pip.vel_head = (view->pip.vel_head + 1) % 16;
	if (view->pip.vel_count < 16) {
		++view->pip.vel_count;
	}
}

static void
lumen_pip_velocity(struct view *view, double *out_vx, double *out_vy)
{
	*out_vx = 0.0;
	*out_vy = 0.0;
	if (view->pip.vel_count < 2) {
		return;
	}
	int64_t now_ns = lumen_now_ns();
	int newest_idx = (view->pip.vel_head - 1 + 16) % 16;
	struct lumen_pip_sample newest = view->pip.vel_samples[newest_idx];
	if (now_ns - newest.t_ns > LUMEN_PIP_VEL_STALE_NS) {
		return;
	}
	int64_t cutoff = newest.t_ns - LUMEN_PIP_VEL_WINDOW_NS;
	int start = (view->pip.vel_head - view->pip.vel_count + 16) % 16;
	struct lumen_pip_sample oldest = newest;
	for (int i = 0; i < view->pip.vel_count; ++i) {
		struct lumen_pip_sample s = view->pip.vel_samples[(start + i) % 16];
		if (s.t_ns >= cutoff) {
			oldest = s;
			break;
		}
	}
	int64_t span_ns = newest.t_ns - oldest.t_ns;
	if (span_ns < LUMEN_PIP_VEL_MIN_SPAN_NS) {
		return;
	}
	double dt = (double)span_ns * 1e-9;
	double vx = (double)(newest.x - oldest.x) / dt;
	double vy = (double)(newest.y - oldest.y) / dt;
	*out_vx = fmax(-LUMEN_PIP_VEL_MAX, fmin(LUMEN_PIP_VEL_MAX, vx));
	*out_vy = fmax(-LUMEN_PIP_VEL_MAX, fmin(LUMEN_PIP_VEL_MAX, vy));
}

void
lumen_pip_on_drop(struct view *view)
{
	if (!view || !view->pip.enabled) {
		return;
	}
	struct output *out = output_nearest_to_cursor(view->server);
	if (!output_is_usable(out)) {
		out = lumen_pip_output(view);
	}
	if (!out) {
		return;
	}
	view_set_output(view, out);

	struct wlr_box area = output_usable_area_in_layout_coords(out);
	int w = 0, h = 0;
	lumen_pip_view_size(view, &w, &h);
	if (w <= 0 || h <= 0) {
		return;
	}
	double vx = 0.0, vy = 0.0;
	lumen_pip_velocity(view, &vx, &vy);

	double cx = (double)view->current.x + (double)w * 0.5;
	double cy = (double)view->current.y + (double)h * 0.5;
	double pcx = cx + LUMEN_PIP_VEL_PROJ * vx;
	double pcy = cy + LUMEN_PIP_VEL_PROJ * vy;

	bool has_left = (output_get_adjacent(out, VIEW_EDGE_LEFT, false) != NULL);
	bool has_right = (output_get_adjacent(out, VIEW_EDGE_RIGHT, false) != NULL);

	bool tuck_left = !has_left
		&& ((double)view->current.x < (double)area.x - (double)w * 0.30
			|| ((double)view->current.x + LUMEN_PIP_VEL_PROJ * vx
				< (double)area.x - (double)w * 0.45 && vx < -600.0));
	bool tuck_right = !has_right
		&& ((double)(view->current.x + w) > (double)(area.x + area.width) + (double)w * 0.30
			|| ((double)(view->current.x + w) + LUMEN_PIP_VEL_PROJ * vx
				> (double)(area.x + area.width) + (double)w * 0.45 && vx > 600.0));

	if (tuck_left || tuck_right) {
		int side = tuck_left ? -1 : 1;
		bool top = pcy < (double)area.y + (double)area.height * 0.5;
		enum lumen_pip_corner corner = top
			? (side < 0 ? LUMEN_PIP_TOP_LEFT : LUMEN_PIP_TOP_RIGHT)
			: (side < 0 ? LUMEN_PIP_BOTTOM_LEFT : LUMEN_PIP_BOTTOM_RIGHT);
		view->pip.tucked = true;
		view->pip.tuck_side = side;
		view->pip.corner = corner;
		int tx = 0, ty = 0;
		lumen_pip_tuck_pos(view, out, side, corner, &tx, &ty);
		lumen_pip_start_motion(view, tx, ty, vx, vy);
		return;
	}

	enum lumen_pip_corner best = LUMEN_PIP_BOTTOM_RIGHT;
	double best_d2 = 1e30;
	for (int i = 0; i < 4; ++i) {
		int tx = 0, ty = 0;
		lumen_pip_corner_pos(view, out, (enum lumen_pip_corner)i, &tx, &ty);
		double dx = pcx - ((double)tx + (double)w * 0.5);
		double dy = pcy - ((double)ty + (double)h * 0.5);
		double d2 = dx * dx + dy * dy;
		if (d2 < best_d2) {
			best_d2 = d2;
			best = (enum lumen_pip_corner)i;
		}
	}
	view->pip.tucked = false;
	view->pip.tuck_side = 0;
	view->pip.corner = best;
	int tx = 0, ty = 0;
	lumen_pip_corner_pos(view, out, best, &tx, &ty);
	lumen_pip_start_motion(view, tx, ty, vx, vy);
}

static struct view *
lumen_pip_find_target(struct server *server, struct view *hint)
{
	if (hint && hint->pip.enabled && hint->mapped) {
		return hint;
	}
	struct view *v;
	wl_list_for_each(v, &server->views, link) {
		if (v->pip.enabled && v->mapped) {
			return v;
		}
	}
	return NULL;
}

void
lumen_pip_cycle_corner(struct server *server, struct view *hint)
{
	struct view *v = lumen_pip_find_target(server, hint);
	if (!v) {
		return;
	}
	struct output *out = lumen_pip_output(v);
	if (!out) {
		return;
	}
	static const enum lumen_pip_corner next_cw[4] = {
		[LUMEN_PIP_TOP_LEFT] = LUMEN_PIP_TOP_RIGHT,
		[LUMEN_PIP_TOP_RIGHT] = LUMEN_PIP_BOTTOM_RIGHT,
		[LUMEN_PIP_BOTTOM_RIGHT] = LUMEN_PIP_BOTTOM_LEFT,
		[LUMEN_PIP_BOTTOM_LEFT] = LUMEN_PIP_TOP_LEFT,
	};
	v->pip.tucked = false;
	v->pip.tuck_side = 0;
	v->pip.corner = next_cw[v->pip.corner & 3];
	int tx = 0, ty = 0;
	lumen_pip_corner_pos(v, out, v->pip.corner, &tx, &ty);
	lumen_pip_start_motion(v, tx, ty, 0.0, 0.0);
}

void
lumen_pip_toggle_tuck(struct server *server, struct view *hint)
{
	struct view *v = lumen_pip_find_target(server, hint);
	if (!v) {
		return;
	}
	struct output *out = lumen_pip_output(v);
	if (!out) {
		return;
	}
	int tx = 0, ty = 0;
	if (v->pip.tucked) {
		v->pip.tucked = false;
		v->pip.tuck_side = 0;
		lumen_pip_corner_pos(v, out, v->pip.corner, &tx, &ty);
	} else {
		int side = (v->pip.corner == LUMEN_PIP_TOP_LEFT
			|| v->pip.corner == LUMEN_PIP_BOTTOM_LEFT) ? -1 : 1;
		v->pip.tucked = true;
		v->pip.tuck_side = side;
		lumen_pip_tuck_pos(v, out, side, v->pip.corner, &tx, &ty);
	}
	lumen_pip_start_motion(v, tx, ty, 0.0, 0.0);
}

bool
lumen_pip_handle_button_press(struct seat *seat, uint32_t button)
{
	if (!seat || !seat->server || button != BTN_LEFT
			|| seat->server->input_mode != LAB_INPUT_STATE_PASSTHROUGH) {
		return false;
	}
	double cx = seat->cursor->x;
	double cy = seat->cursor->y;
	struct view *v;
	wl_list_for_each(v, &seat->server->views, link) {
		if (!v->pip.enabled || !v->pip.tucked || !v->mapped) {
			continue;
		}
		bool hit = (!wlr_box_empty(&v->pip.peek_box)
			&& wlr_box_contains_point(&v->pip.peek_box, cx, cy));
		if (!hit && v->output && output_is_usable(v->output)) {
			struct wlr_box area = output_usable_area_in_layout_coords(v->output);
			struct wlr_box inter;
			if (wlr_box_intersection(&inter, &v->current, &area)
					&& wlr_box_contains_point(&inter, cx, cy)) {
				hit = true;
			}
		}
		if (hit) {
			lumen_pip_toggle_tuck(seat->server, v);
			desktop_focus_view(v, true);
			return true;
		}
	}
	return false;
}

void
lumen_pip_on_moved(struct view *view)
{
	if (!view || !view->pip.enabled || !view->mapped) {
		return;
	}
	if (view->server->grabbed_view == view || view->pip.animating) {
		return;
	}
	int w = view->current.width;
	int h = view->current.height;
	if (w <= 0 || h <= 0) {
		return;
	}
	if (!view->pip.placed || w != view->pip.last_w || h != view->pip.last_h) {
		struct output *out = lumen_pip_output(view);
		if (out) {
			view_set_output(view, out);
			lumen_pip_place_immediate(view, out);
		}
		return;
	}
	lumen_pip_cursor_publish_state(view->server);
}

void
lumen_pip_on_resize_finish(struct view *view)
{
	if (!view || !view->pip.enabled) {
		return;
	}
	struct output *out = lumen_pip_output(view);
	if (!out) {
		return;
	}
	int tx = 0, ty = 0;
	if (view->pip.tucked) {
		lumen_pip_tuck_pos(view, out, view->pip.tuck_side, view->pip.corner, &tx, &ty);
	} else {
		lumen_pip_corner_pos(view, out, view->pip.corner, &tx, &ty);
	}
	lumen_pip_start_motion(view, tx, ty, 0.0, 0.0);
}

void
lumen_pip_on_layout_change(struct view *view)
{
	if (!view || !view->pip.enabled) {
		return;
	}
	struct output *out = lumen_pip_output(view);
	if (!out) {
		view->server->lumen_arrange_on_wake = true;
		return;
	}
	view_set_output(view, out);
	lumen_pip_place_immediate(view, out);
}

void
lumen_pip_on_unmap(struct view *view)
{
	if (!view) {
		return;
	}
	view->pip.animating = false;
	lumen_pip_destroy_peek(view);
	if (view->pip.enabled) {
		lumen_pip_cursor_publish_state(view->server);
	}
}

void
lumen_pip_on_destroy(struct view *view)
{
	if (!view) {
		return;
	}
	view->pip.animating = false;
	lumen_pip_destroy_peek(view);
	view->pip.enabled = false;
	if (view->server) {
		lumen_pip_cursor_publish_state(view->server);
	}
}

static void
lumen_pip_tick(struct output *output)
{
	if (!output || !output->server) {
		return;
	}
	int64_t now_ns = lumen_now_ns();
	bool reduced = lumen_reduced_motion();
	bool dark = rc.theme_name && !strcasecmp(rc.theme_name, "LumenStep-Dark");
	bool changed = false;
	struct view *v;
	wl_list_for_each(v, &output->server->views, link) {
		if (!v->pip.enabled) {
			continue;
		}
		if (v->pip.tucked && v->mapped && v->pip.peek_dark != dark) {
			lumen_pip_sync_peek(v);
		}
		if (!v->pip.animating) {
			continue;
		}
		if (reduced) {
			v->pip.animating = false;
			view_move(v, v->pip.target_x, v->pip.target_y);
			lumen_pip_sync_peek(v);
			changed = true;
			continue;
		}
		bool moving = false;
		moving |= lumen_spring_step(&v->pip.sx, now_ns);
		moving |= lumen_spring_step(&v->pip.sy, now_ns);
		int nx = (int)lround(v->pip.sx.value);
		int ny = (int)lround(v->pip.sy.value);
		view_move(v, nx, ny);
		if (!moving) {
			v->pip.animating = false;
			view_move(v, v->pip.target_x, v->pip.target_y);
			lumen_pip_sync_peek(v);
		} else {
			wlr_output_schedule_frame(output->wlr_output);
		}
		changed = true;
	}
	if (changed) {
		lumen_pip_cursor_publish_state(output->server);
	}
}

void
lumen_pip_cursor_tick(struct output *output)
{
	lumen_cursor_shake_tick(output);
	lumen_pip_tick(output);
}
