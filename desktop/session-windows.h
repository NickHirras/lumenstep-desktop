// SPDX-License-Identifier: GPL-2.0-only
/* Included by labwc's private shell bridge in osd.c. */
#include "common/macros.h"
#include "ssd.h"

/* Stable across layout, mode and scale changes. Keep arbitrary output
 * strings out of the line-oriented command protocol. */
static unsigned
session_output_id(struct output *out)
{
	struct wlr_output *w = out->wlr_output;
	const char *parts[] = { w->name, w->make, w->model, w->serial };
	unsigned hash = 2166136261u;
	for (size_t i = 0; i < sizeof(parts) / sizeof(parts[0]); i++) {
		const unsigned char *p = (const unsigned char *)(parts[i] ? parts[i] : "");
		do {
			hash = (hash ^ *p) * 16777619u;
		} while (*p++);
	}
	return hash;
}

static void
session_append_geometry(struct buf *b, struct view *v)
{
	if (!output_is_usable(v->output)) {
		return;
	}
	struct wlr_box area = output_usable_area_in_layout_coords(v->output);
	struct wlr_box box = v->current;
	if (v->maximized && !wlr_box_empty(&v->natural_geometry)) {
		box = v->natural_geometry;
	}
	buf_add_fmt(b, ",\"pid\":%d,\"placement\":[%u,%d,%d,%d,%d,%d,%d]",
		v->impl->get_pid ? (int)v->impl->get_pid(v) : -1,
		session_output_id(v->output), area.width, area.height,
		box.x - area.x, box.y - area.y, box.width, box.height);
}

static void
session_restore_view(struct view *v, const char *args)
{
	unsigned output_id;
	int width, height, x, y, w, h, maximized, minimized;
	if (!v || v->fullscreen || v != view_get_root(v)
			|| sscanf(args, "%u %d %d %d %d %d %d %d %d", &output_id,
				&width, &height, &x, &y, &w, &h, &maximized, &minimized) != 9
			|| width < 1 || height < 1 || w < 1 || h < 1) {
		return;
	}
	struct output *out = v->output, *candidate;
	bool matched = false;
	wl_list_for_each(candidate, &v->server->outputs, link) {
		if (output_is_usable(candidate) && session_output_id(candidate) == output_id) {
			out = candidate;
			matched = true;
			break;
		}
	}
	if (!output_is_usable(out)) {
		return;
	}
	struct wlr_box area = output_usable_area_in_layout_coords(out);
	if (wlr_box_empty(&area)) {
		return;
	}
	/* If the display disappeared, keep the compositor's initial placement. */
	struct wlr_box box = v->current;
	if (matched) {
		box.x = area.x + (int64_t)MAX(0, MIN(x, width)) * area.width / width;
		box.y = area.y + (int64_t)MAX(0, MIN(y, height)) * area.height / height;
		box.width = (int64_t)MIN(w, width) * area.width / width;
		box.height = (int64_t)MIN(h, height) * area.height / height;
	}
	view_set_untiled(v);
	view_maximize(v, VIEW_AXIS_NONE, false);
	struct border m = ssd_get_margin(v->ssd);
	box.width = MIN(box.width, area.width - m.left - m.right);
	box.height = MIN(box.height, area.height - m.top - m.bottom);
	view_adjust_size(v, &box.width, &box.height);
	/* Even if client minimums exceed the screen, keep the controls reachable. */
	box.x = MAX(area.x + m.left, MIN(box.x, area.x + area.width - box.width - m.right));
	box.y = MAX(area.y + m.top, MIN(box.y, area.y + area.height - box.height - m.bottom));
	view_set_output(v, out);
	if (maximized) {
		v->natural_geometry = box;
		view_maximize(v, VIEW_AXIS_BOTH, false);
	} else {
		view_move_resize(v, box);
	}
	view_minimize(v, minimized != 0);
}
