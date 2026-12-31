// SPDX-License-Identifier: GPL-2.0-only
/* Included by labwc's private shell bridge in osd.c. */
#include <stdbool.h>
#include <stddef.h>
#include <string.h>
#include <strings.h>
#ifndef LUMEN_SESSION_OUTPUT_ID_TEST_ONLY
#include "common/macros.h"
#include "LumenTokens.h"
#include "ssd.h"
#endif

static bool
session_is_internal_name(const char *name)
{
	if (!name) {
		return false;
	}
	return !strncasecmp(name, "eDP-", 4) || !strcasecmp(name, "eDP")
		|| !strncasecmp(name, "LVDS-", 5) || !strcasecmp(name, "LVDS")
		|| !strncasecmp(name, "DSI-", 4) || !strcasecmp(name, "DSI");
}

static bool
session_same_edid(const struct wlr_output *a, const struct wlr_output *b)
{
	const char *amk = a->make ? a->make : "", *bmk = b->make ? b->make : "";
	const char *amd = a->model ? a->model : "", *bmd = b->model ? b->model : "";
	const char *asr = a->serial ? a->serial : "", *bsr = b->serial ? b->serial : "";
	return session_is_internal_name(a->name) == session_is_internal_name(b->name)
		&& !strcmp(amk, bmk) && !strcmp(amd, bmd) && !strcmp(asr, bsr);
}

/* Stable across layout, mode, scale and DP-MST dock connector changes when
 * EDID uniquely identifies the display. Falls back to connector name for
 * virtual/headless outputs or twin monitors sharing identical EDID fields. */
static unsigned
session_output_id(struct output *out)
{
	struct wlr_output *w = out->wlr_output;
	const char *make = w->make ? w->make : "";
	const char *model = w->model ? w->model : "";
	const char *serial = w->serial ? w->serial : "";
	bool unique_edid = *make || *model || *serial;
	if (unique_edid && out->server) {
		struct output *other;
		wl_list_for_each(other, &out->server->outputs, link) {
			if (other != out && session_same_edid(w, other->wlr_output)) {
				unique_edid = false;
				break;
			}
		}
	}
	const char *first = unique_edid
		? (session_is_internal_name(w->name) ? "internal" : "external")
		: (w->name ? w->name : "");
	const char *parts[] = { first, make, model, serial };
	unsigned hash = 2166136261u;
	for (size_t i = 0; i < sizeof(parts) / sizeof(parts[0]); i++) {
		const unsigned char *p = (const unsigned char *)parts[i];
		do {
			hash = (hash ^ *p) * 16777619u;
		} while (*p++);
	}
	return hash;
}

#ifndef LUMEN_SESSION_OUTPUT_ID_TEST_ONLY
static void
session_append_geometry(struct buf *b, struct view *v)
{
	buf_add_fmt(b, ",\"pid\":%d", v->impl->get_pid ? (int)v->impl->get_pid(v) : -1);
	struct lumen_placement *p = &v->displaced;
	if (p->width) {
		buf_add_fmt(b, ",\"return_placement\":[%u,%d,%d,%d,%d,%d,%d]",
			p->output_id, p->width, p->height, p->box.x, p->box.y,
			p->box.width, p->box.height);
	}
	if (!output_is_usable(v->output)) {
		return;
	}
	struct wlr_box area = output_usable_area_in_layout_coords(v->output);
	struct wlr_box box = v->current;
	if (v->tile.group || (p->width && v->displaced_tile.group)) {
		struct tile t = p->width && v->displaced_tile.group ? v->displaced_tile : v->tile;
		buf_add_fmt(b, ",\"tile\":[%u,%d,%d,%d,%d,%d],\"client\":[%d,%d,%d,%d]",
			t.group,t.layout,t.cell,t.cut[0],t.cut[1],t.cut[2],
			box.x-area.x, box.y-area.y, box.width, box.height);
	}
	if (!view_is_floating(v) && !wlr_box_empty(&v->natural_geometry)) {
		box = v->natural_geometry;
	}
	buf_add_fmt(b, ",\"placement\":[%u,%d,%d,%d,%d,%d,%d]",
		session_output_id(v->output), area.width, area.height,
		box.x - area.x, box.y - area.y, box.width, box.height);
}

static struct output *
session_find_output(struct server *server, unsigned id)
{
	struct output *out;
	wl_list_for_each(out, &server->outputs, link) {
		if (output_is_usable(out) && session_output_id(out) == id) {
			return out;
		}
	}
	return NULL;
}

static struct wlr_box
session_fit(struct view *v, struct wlr_box area, const struct lumen_placement *p)
{
	/* On a temporary display, keep the compositor's initial placement. */
	struct wlr_box box = v->current;
	if (p) {
		box.x = area.x + (int64_t)MAX(0, MIN(p->box.x, p->width)) * area.width / p->width;
		box.y = area.y + (int64_t)MAX(0, MIN(p->box.y, p->height)) * area.height / p->height;
		box.width = (int64_t)MIN(p->box.width, p->width) * area.width / p->width;
		box.height = (int64_t)MIN(p->box.height, p->height) * area.height / p->height;
	}
	struct border m = ssd_get_margin(v->ssd);
	box.width = MIN(box.width, area.width - m.left - m.right);
	box.height = MIN(box.height, area.height - m.top - m.bottom);
	view_adjust_size(v, &box.width, &box.height);
	/* Even if client minimums exceed the screen, keep the controls reachable. */
	box.x = MAX(area.x + m.left, MIN(box.x, area.x + area.width - box.width - m.right));
	box.y = MAX(area.y + m.top, MIN(box.y, area.y + area.height - box.height - m.bottom));
	return box;
}

void
lumen_output_leaving(struct output *out)
{
	if (!out->scene_output || lumen_switcher.listen_fd < 0) {
		return;
	}
	struct wlr_box area = output_usable_area_in_layout_coords(out);
	if (wlr_box_empty(&area)) {
		return;
	}
	struct view *v;
	wl_list_for_each(v, &out->server->views, link) {
		if (v->output != out || v->displaced.width || v != view_get_root(v)
				|| (!v->mapped && !v->minimized) || wlr_box_empty(&v->pending)) {
			continue;
		}
		struct wlr_box box = v->pending;
		if ((!view_is_floating(v) || v->tile_before_constraint.group)
				&& !wlr_box_empty(&v->natural_geometry)) {
			box = v->natural_geometry;
		}
		box.x -= area.x;
		box.y -= area.y;
		v->displaced_tile = v->tile_before_constraint.group ? v->tile_before_constraint : v->tile;
		v->displaced = (struct lumen_placement){
			session_output_id(out), area.width, area.height, box
		};
	}
}

/* Wait for the shell's panels and the new usable area to settle. Keep no
 * references to outputs or windows across disconnects. */
static struct wl_event_source *return_timer;

static int
session_return_windows(void *data)
{
	struct server *server = data;
	struct view *v;
	wl_list_for_each(v, &server->views, link) {
		struct lumen_placement *p = &v->displaced;
		if (!p->width) {
			continue;
		}
		struct output *out = session_find_output(server, p->output_id);
		if (out) {
			struct wlr_box area = output_usable_area_in_layout_coords(out);
			if (!wlr_box_empty(&area)) {
				lumen_return_view(v, out, session_fit(v, area, p));
			}
		}
	}
	return 0;
}

void
lumen_schedule_return(struct server *server)
{
	if (lumen_switcher.listen_fd < 0) {
		return;
	}
	if (!return_timer) {
		return_timer = wl_event_loop_add_timer(server->wl_event_loop,
			session_return_windows, server);
	}
	if (return_timer) {
		wl_event_source_timer_update(return_timer, 400);
	}
}

static bool restore_tile(struct view *v, const char *args, struct wlr_box natural);

static void
session_restore_view(struct view *v, const char *args)
{
	struct lumen_placement p;
	int maximized, minimized, offset = 0;
	if (!v || v->fullscreen || v != view_get_root(v)
			|| sscanf(args, "%u %d %d %d %d %d %d %d %d%n", &p.output_id,
				&p.width, &p.height, &p.box.x, &p.box.y, &p.box.width,
				&p.box.height, &maximized, &minimized, &offset) != 9
			|| p.width < 1 || p.height < 1 || wlr_box_empty(&p.box)) {
		return;
	}
	struct output *target = session_find_output(v->server, p.output_id);
	struct output *out = target ? target : v->output;
	if (!output_is_usable(out)) {
		return;
	}
	struct wlr_box area = output_usable_area_in_layout_coords(out);
	if (wlr_box_empty(&area)) {
		return;
	}
	view_invalidate_last_layout_geometry(v);
	view_set_untiled(v);
	view_maximize(v, VIEW_AXIS_NONE, false);
	struct wlr_box box = session_fit(v, area, target ? &p : NULL);
	view_set_output(v, out);
	bool summon = !maximized && !minimized && !strcmp(args + offset, " summon");
	bool tiled = !summon && offset && restore_tile(v, args+offset, box);
	if (maximized) {
		v->natural_geometry = box;
		view_maximize(v, VIEW_AXIS_BOTH, false);
	} else if (!tiled) {
		view_move_resize(v, box);
	}
	view_minimize(v, minimized != 0);
	if (summon) {
		/* Slide the presentation into place. The real view is ready for
		 * input immediately. The shared springs honor reduced motion. */
		lumen_view_anim_arm(v);
		if (v->anim.armed) {
			v->anim.armed_box = box;
			v->anim.armed_box.y -= LMSizeHeader;
			lumen_view_anim_start(v);
		}
	}
	if (!target) {
		v->displaced_tile = v->tile;
		v->displaced = p;
	}
}
#endif /* !LUMEN_SESSION_OUTPUT_ID_TEST_ONLY */
