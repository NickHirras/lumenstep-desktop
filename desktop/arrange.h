// SPDX-License-Identifier: GPL-2.0-only
/* Included in osd.c, next to the private shell connection. Only the
 * compositor chooses targets. Delayed work retains IDs, never views. */
#include <linux/input-event-codes.h>
#include <limits.h>
#include <math.h>
#include "common/mem.h"
#include "input/touch.h"

static unsigned next_group;
static bool tile_rtl;

static struct view *
tile_view(struct server *s, uint64_t id)
{
	struct view *v;
	wl_list_for_each(v, &s->views, link) {
		if (v->lumen_id == id && v->workspace == s->workspaces.current
				&& (v->mapped || v->minimized)) return v;
	}
	return NULL;
}

static bool
eligible(struct view *v)
{
	if (!v || !v->mapped || v->minimized || v->fullscreen || v->unresponsive
			|| v->workspace != v->server->workspaces.current || v != view_get_root(v)
			|| view_contains_window_type(v, NET_WM_WINDOW_TYPE_DIALOG)
			|| view_has_strut_partial(v) || v->visible_on_all_workspaces
			|| window_rules_get_property(v, "fixedPosition") == LAB_PROP_TRUE) return false;
	struct view_size_hints hints = view_get_size_hints(v);
	if (hints.min_width > 0 && hints.min_width == hints.max_width
			&& hints.min_height > 0 && hints.min_height == hints.max_height) return false;
	struct view *child;
	wl_list_for_each(child, &v->server->views, link) {
		if (child != v && child->mapped && !child->minimized
				&& view_get_root(child) == v) return false;
	}
	return true;
}

static bool
same_group(struct view *a, struct view *b)
{
	return a->tile.group && a->tile.group == b->tile.group
		&& a->workspace == b->workspace && a->output == b->output;
}

static bool
visible_tile(struct view *v)
{
	return v && v->tile.group && v->mapped && !v->minimized && !v->fullscreen && !v->maximized;
}

static struct wlr_box
client_box(struct view *v, struct wlr_box box, bool full)
{
	struct view restored = *v;
	restored.maximized = full ? VIEW_AXIS_BOTH : VIEW_AXIS_NONE;
	restored.fullscreen = false;
	struct border m = ssd_thickness(&restored);
	box.x += m.left;
	box.y += m.top;
	box.width -= m.left + m.right;
	box.height -= m.top + m.bottom;
	return box;
}

static const char *
size_error(struct view *v, struct wlr_box box)
{
	struct view_size_hints h = view_get_size_hints(v);
	int w = box.width, height = box.height;
	if (w <= 0 || height <= 0) return "No space";
	view_adjust_size(v, &w, &height);
	if (box.width < h.min_width) return "Needs more width";
	if (box.height < h.min_height) return "Needs more height";
	if (h.max_width > 0 && box.width > h.max_width) return "Too wide";
	if (h.max_height > 0 && box.height > h.max_height) return "Too tall";
	return w == box.width && height == box.height ? NULL : "Incompatible size increment";
}

struct tile_snapshot {
	uint64_t id;
	unsigned output;
	struct tile tile, before_constraint;
	struct wlr_box box, natural, area;
	enum view_axis maximized;
	struct lumen_placement displaced;
};

/* A gesture can affect at most four members, including accepted offers. */
struct transaction {
	int n;
	struct tile_snapshot before[4], after[4];
};
static struct transaction resize;
static struct tile_snapshot moving;

static struct transaction *
workspace_undo(struct server *s)
{
	struct workspace *ws = s->workspaces.current;
	if (!ws->tile_undo) ws->tile_undo = znew(*ws->tile_undo);
	return ws->tile_undo;
}

static bool
occupied(struct view *v, struct output *out, const struct wlr_box *frame,
		const struct transaction *tx)
{
	struct wlr_box area = output_usable_area_in_layout_coords(out);
	struct view *other;
	wl_list_for_each(other, &v->server->views, link) {
		if (other == v || other->output != out || other->workspace != v->workspace
				|| (!other->mapped && !other->minimized)) continue;
		bool skip = false;
		for (int i = 0; tx && i < tx->n; ++i)
			if (tx->before[i].id == other->lumen_id) skip = true;
		if (skip) continue;
		struct wlr_box overlap;
		if (other->tile.group) {
			struct wlr_box taken = tile_box(other->tile, area);
			if (wlr_box_intersection(&overlap, &taken, frame)) return true;
		} else if (view_is_tiled(other) && wlr_box_intersection(&overlap,
				&other->pending, frame)) return true;
	}
	return false;
}

static const char *
check_tile(struct view *v, struct output *out, struct tile t, struct wlr_box *frame)
{
	struct wlr_box area = output_usable_area_in_layout_coords(out);
	*frame = tile_box(t, area);
	if (t.layout == THIRDS && !t.group && area.width < 3 * LMLayoutCompactMin) return "Display too narrow";
	const char *err = size_error(v, client_box(v, *frame, t.layout == FULL));
	if (err || t.layout == FULL) return err;
	return occupied(v,out,frame,NULL) ? "Occupied" : NULL;
}

static struct tile
target_for(struct view *v, struct output *out, int layout, int cell)
{
	struct view *other;
	wl_list_for_each(other, &v->server->views, link) {
		if (other->tile.group && other->output == out && other->workspace == v->workspace
				&& other->tile.layout == layout && (other->mapped || other->minimized)) {
			struct tile t = other->tile;
			t.cell = cell;
			return t;
		}
	}
	return tile_default(layout, cell);
}

static void
assign(struct view *v, struct output *out, struct tile t, struct wlr_box frame)
{
	view_invalidate_last_layout_geometry(v);
	view_set_shade(v, false);
	view_set_untiled(v);
	view_set_output(v, out);
	if (t.layout == FULL) {
		view_maximize(v, VIEW_AXIS_BOTH, false);
		return;
	}
	v->tile = t;
	struct view *other;
	wl_list_for_each(other, &v->server->views, link) {
		struct tile requested = other->tile_before_constraint;
		if (other->output != out || other->workspace != v->workspace
				|| requested.group != t.group) continue;
		if (requested.cell == t.cell) {
			/* A new placement claims this suspended slot. */
			other->tile_before_constraint = (struct tile){0};
		} else {
			requested.cell = t.cell;
			v->tile_before_constraint = requested;
		}
	}
	if (v->impl->notify_tiled) v->impl->notify_tiled(v);
	view_restore_to(v, client_box(v, frame, false));
}

/* Saved labels cannot address running groups. Remap them on the first
 * eligible window and only join matching restored slots on that output. */
static bool
restore_tile(struct view *v, const char *args, struct wlr_box natural)
{
	struct tile t = {0};
	unsigned label;
	if (sscanf(args, "%u %d %d %d %d %d", &label, &t.layout, &t.cell,
			&t.cut[0], &t.cut[1], &t.cut[2]) != 6 || !label || !eligible(v)
			|| t.layout < 0 || t.layout >= FULL || t.cell < 0
			|| t.cell >= layouts[t.layout].count) return false;
	for (int i = 0; i < 3; ++i)
		if (t.cut[i] <= 0 || t.cut[i] >= TILE_UNIT) return false;
	if (t.layout == THIRDS && t.cut[0] >= t.cut[1]) return false;
	struct view *a;
	wl_list_for_each(a, &v->server->views, link) {
		if (a == v || a->restore_group != label || !a->tile.group) continue;
		if (a->workspace != v->workspace || a->output != v->output
				|| a->tile.layout != t.layout || memcmp(a->tile.cut,t.cut,sizeof(t.cut))) return false;
		t.group = a->tile.group;
	}
	struct wlr_box frame;
	if (check_tile(v,v->output,t,&frame)) return false;
	if (!t.group) t.group = ++next_group;
	v->natural_geometry = natural;
	assign(v,v->output,t,frame);
	v->restore_group = label;
	return true;
}

static struct tile
requested_tile(struct view *v)
{
	return v->tile_before_constraint.group ? v->tile_before_constraint : v->tile;
}

static struct wlr_box
reflow_client_box(struct view *v, int layout, struct wlr_box frame)
{
	struct wlr_box box = client_box(v, frame, false);
	if (layout == PAIR || layout == WIDE || layout == NARROW) {
		int min_height = view_get_size_hints(v).min_height;
		if (box.height < min_height) {
			struct wlr_box output;
			wlr_output_layout_get_box(v->server->output_layout, v->output->wlr_output, &output);
			/* Keep the shared edge when a bottom reservation is all that
			 * stands between this tile and its minimum height. */
			int height = output.y + output.height - frame.y - (frame.height - box.height);
			if (min_height <= height) box.height = min_height;
		}
	}
	return box;
}

/* A pair has one shared line. Try the closest legal line to the requested
 * one, checking both clients including decorations and resize increments. */
static void
fit_pair(struct view *v, struct view *peer, struct wlr_box area,
		struct tile *tile, struct tile other)
{
	bool stacked = tile->layout == STACK;
	int axis = stacked ? 2 : 0;
	int length = stacked ? area.height : area.width;
	int preferred = tile_line(length, tile->cut[axis]);
	int min[2];
	struct view *members[] = {v, peer};
	for (int i = 0; i < 2; ++i) {
		struct wlr_box box = reflow_client_box(members[i], tile->layout, area);
		int w = stacked ? box.width : 0;
		int h = stacked ? 0 : box.height;
		view_adjust_size(members[i], &w, &h);
		struct view_size_hints hints = view_get_size_hints(members[i]);
		if (stacked ? (w != box.width || (hints.max_width && w > hints.max_width))
			    : (h != box.height || (hints.max_height && h > hints.max_height))) return;
		int cell = i == 0 ? tile->cell : other.cell;
		min[cell] = stacked ? h + area.height - box.height : w + area.width - box.width;
	}
	int lo = MAX(1, min[0]), hi = MIN(length - 1, length - min[1]);
	struct tile a = *tile;
	for (int distance = 0, start = MAX(lo, MIN(hi, preferred));
			lo <= hi && (start - distance >= lo || start + distance <= hi); ++distance) {
		int positions[] = {start - distance, start + distance};
		for (int i = 0; i < (distance ? 2 : 1); ++i) {
			int pos = positions[i];
			if (pos < lo || pos > hi) continue;
			a.cut[axis] = other.cut[axis] = pos == preferred ? tile->cut[axis]
				: (int64_t)pos * TILE_UNIT / length;
			struct wlr_box first = tile_box(a, area), second = tile_box(other, area);
			if (size_error(v, reflow_client_box(v, a.layout, first))
					|| size_error(peer, reflow_client_box(peer, other.layout, second))) continue;
			struct transaction group = {.n = 2, .before = {{.id = v->lumen_id}, {.id = peer->lumen_id}}};
			if (!occupied(v, v->output, &first, &group)
					&& !occupied(peer, peer->output, &second, &group)) *tile = a;
			return;
		}
	}
}

/* Reapply the requested cuts. A temporary constraint can change the visible
 * split or float a member without overwriting the user's arrangement. */
bool
tile_apply(struct view *v)
{
	struct wlr_box area = output_usable_area_in_layout_coords(v->output);
	if (wlr_box_empty(&area)) return false;
	struct tile requested = requested_tile(v), target = requested;
	struct transaction group = {0};
	if (layouts[target.layout].count == 2) {
		struct view *peer;
		wl_list_for_each(peer, &v->server->views, link) {
			if (peer->output != v->output || peer->workspace != v->workspace
					|| (!peer->mapped && !peer->minimized)) continue;
			struct tile other = requested_tile(peer);
			if (other.group != target.group || other.layout != target.layout || other.cell == target.cell) continue;
			group.before[group.n++].id = peer->lumen_id;
			fit_pair(v, peer, area, &target, other);
			break;
		}
	}
	struct wlr_box frame = tile_box(target, area);
	struct wlr_box box = reflow_client_box(v, target.layout, frame);
	bool fits = !size_error(v, box) && !occupied(v, v->output, &frame, &group);
	bool was_tiled = v->tile.group != 0;
	v->tile = fits ? target : (struct tile){0};
	v->tile_before_constraint = fits && !memcmp(target.cut, requested.cut, sizeof(target.cut))
		? (struct tile){0} : requested;
	if (fits != was_tiled && v->impl->notify_tiled) v->impl->notify_tiled(v);
	if (!fits) {
		/* Keep the window at its slot where possible. A height minimum
		 * alone should never move a side-by-side window over its peer. */
		struct view_size_hints hints = view_get_size_hints(v);
		if (hints.max_width > 0) box.width = MIN(box.width, hints.max_width);
		if (hints.max_height > 0) box.height = MIN(box.height, hints.max_height);
		box.x -= area.x;
		box.y -= area.y;
		struct lumen_placement p = {0, area.width, area.height, box};
		box = session_fit(v, area, &p);
	}
	if (!wlr_box_equal(&box, &v->pending)) view_move_resize(v, box);
	return fits;
}

static struct tile_snapshot
snapshot(struct view *v)
{
	return (struct tile_snapshot){v->lumen_id, session_output_id(v->output),
		v->tile, v->tile_before_constraint, v->pending, v->natural_geometry,
		output_usable_area_in_layout_coords(v->output),
		v->maximized, v->displaced};
}

static void
restore_snapshot(struct server *s, struct tile_snapshot p)
{
	struct view *v = tile_view(s, p.id);
	struct output *out = session_find_output(s, p.output);
	if (!v || !out) return;
	view_set_untiled(v);
	view_set_output(v, out);
	v->natural_geometry = p.natural;
	v->displaced = p.displaced;
	v->tile = p.tile;
	v->tile_before_constraint = p.before_constraint;
	if (v->impl->notify_tiled) v->impl->notify_tiled(v);
	struct wlr_box area = output_usable_area_in_layout_coords(out);
	if (p.maximized) view_maximize(v, p.maximized, false);
	else if (requested_tile(v).group && !wlr_box_equal(&p.area, &area)) {
		view_restore_to(v, v->pending);
		tile_apply(v);
	} else view_restore_to(v, p.box);
}

static void
remember(struct transaction *tx, struct view *v)
{
	if (tx->n >= 4) return;
	tx->before[tx->n++] = moving.id == v->lumen_id ? moving : snapshot(v);
	if (view_is_floating(v) && moving.id != v->lumen_id) view_store_natural_geometry(v);
}

static void
seal(struct transaction *tx, struct server *s)
{
	for (int i = 0; i < tx->n; ++i) {
		struct view *v = tile_view(s, tx->before[i].id);
		if (!v || !output_is_usable(v->output)) {
			tx->n = 0;
			return;
		}
		tx->after[i] = snapshot(v);
	}
}

static bool
can_undo(struct server *s)
{
	struct transaction *undo = workspace_undo(s);
	for (int i = 0; i < undo->n; ++i) {
		struct tile_snapshot p = undo->before[i], q = undo->after[i];
		struct view *v = tile_view(s, p.id);
		struct output *out = session_find_output(s, p.output);
		if (!eligible(v) || !out || !output_is_usable(v->output)
				|| session_output_id(v->output) != q.output || v->maximized != q.maximized
				|| !wlr_box_equal(&v->pending, &q.box)
				|| memcmp(&v->tile, &q.tile, sizeof(q.tile))
				|| memcmp(&v->tile_before_constraint, &q.before_constraint, sizeof(q.before_constraint))
				|| size_error(v, p.box)) return false;
		struct wlr_box area = output_usable_area_in_layout_coords(out);
		if (!wlr_box_equal(&area, &p.area)) return false;
		if (p.tile.group) {
			struct wlr_box frame = tile_box(p.tile,area);
			if (occupied(v,out,&frame,undo)) return false;
		}
	}
	return undo->n > 0;
}

bool
tile_beside(struct view *a, struct view *b, int split, bool rtl)
{
	if (!eligible(a) || !eligible(b)) return false;
	struct wlr_box area = output_usable_area_in_layout_coords(a->output);
	struct tile t = tile_default(PAIR, rtl);
	t.cut[0] = ((int64_t)(rtl ? area.width - split : split) * TILE_UNIT) / area.width;
	struct tile u = t;
	u.cell ^= 1;
	struct wlr_box first = tile_box(t, area), second = tile_box(u, area);
	if (size_error(a, client_box(a, first, false)) || size_error(b, client_box(b, second, false)))
		return false;
	struct transaction *undo = workspace_undo(a->server);
	tile_reset();
	undo->n = 0;
	remember(undo, a);
	remember(undo, b);
	t.group = u.group = ++next_group;
	assign(a, a->output, t, first);
	assign(b, a->output, u, second);
	seal(undo, a->server);
	return true;
}

enum tile_mode { OFF, PALETTE, DRAG, OFFER, DIVIDER, POINTER_RESIZE, TOUCH_RESIZE };
struct choice {
	struct tile tile;
	struct wlr_box hit, frame;
	const char *error;
	uint64_t candidate;
};
static struct arrangement {
	enum tile_mode mode;
	uint64_t owner;
	unsigned output;
	int count, index, axes, page_size, columns;
	bool entered;
	struct choice choices[64];
	struct wlr_box panel;
} ui;
static struct wl_event_source *delay;
static uint64_t hold_id;
static int anchor_x, anchor_y;
static unsigned generation;
static int edge_target;
static unsigned edge_output;
static bool palette_entered;

struct divider_target {
	int axes;
	uint64_t first, second;
	struct tile tile;
	int second_cell;
	struct wlr_box area;
};

static struct {
	struct divider_target target;
	struct wlr_touch *device;
	uint32_t time;
	double x, y;
} divider_tap;
static struct {
	struct divider_target target;
	struct wlr_touch *device;
	uint64_t owner;
	uint32_t time;
	double x, y;
	bool moved, repeat;
} divider_touch;


static void
close_overlay(bool committed)
{
	if (delay) {
		wl_event_source_remove(delay);
		delay = NULL;
	}
	if (ui.mode) {
		const char *msg = committed ? "{\"type\":\"arrange\",\"commit\":true}\n"
			: "{\"type\":\"arrange\"}\n";
		lumen_switcher_send_raw(msg, strlen(msg));
	}
	ui = (struct arrangement){.index = -1};
	hold_id = 0;
}

static void
dismiss(void)
{
	close_overlay(false);
}

void
tile_reset(void)
{
	dismiss();
	moving.id = 0;
	resize.n = 0;
	divider_tap.target.first = divider_touch.owner = 0;
	edge_target = -1;
	palette_entered = false;
}

void
tile_focus_changed(struct view *v)
{
	if (ui.mode == OFFER && (!v || ui.owner != v->lumen_id)) dismiss();
}

void
tile_destroy(struct view *v)
{
	if (ui.owner == v->lumen_id || moving.id == v->lumen_id || hold_id == v->lumen_id)
		tile_reset();
	for (int i = 0; i < ui.count; ++i)
		if (ui.choices[i].candidate == v->lumen_id) dismiss();
}

static void
add_box(struct buf *b, struct wlr_box box, struct wlr_box origin)
{
	buf_add_fmt(b, "[%d,%d,%d,%d]", box.x - origin.x, box.y - origin.y, box.width, box.height);
}

static void
page_offer(void)
{
	int first = MAX(0,ui.index) / ui.page_size * ui.page_size;
	int size = LMSizeTouchTarget + 2 * LMSpace3;
	for (int i = 0; i < ui.count; ++i) {
		int j = i-first;
		ui.choices[i].hit = j < 0 || j >= ui.page_size ? (struct wlr_box){0} :
			(struct wlr_box){ui.panel.x + (ui.panel.width-ui.columns*size)/2 + j%ui.columns*size,
				ui.panel.y + LMSpace3 + j/ui.columns*size, size-LMSpace1, size-LMSpace1};
	}
}

static void
present(struct server *s, const char *status)
{
	if (ui.mode == OFFER) page_offer();
	struct output *out = session_find_output(s, ui.output);
	if (!out || s->session_lock_manager->locked) {
		dismiss();
		return;
	}
	struct wlr_box origin;
	wlr_output_layout_get_box(s->output_layout, out->wlr_output, &origin);
	struct buf b = BUF_INIT;
	buf_add_fmt(&b, "{\"type\":\"arrange\",\"generation\":%u,\"selected\":%d,\"offer\":%d,\"output\":",
		++generation, ui.index, ui.mode == OFFER);
	lumen_buf_add_json_str(&b, out->wlr_output->name);
	buf_add_fmt(&b, ",\"keyboard\":%d,\"status\":", ui.mode == PALETTE || ui.mode == DIVIDER
		|| (ui.mode == OFFER && ui.entered));
	lumen_buf_add_json_str(&b, status ?: "");
	buf_add(&b, ",\"panel\":");
	add_box(&b, ui.panel, origin);
	buf_add(&b, ",\"choices\":[");
	for (int i = 0; i < ui.count; ++i) {
		struct choice c = ui.choices[i];
		if (i) buf_add_char(&b, ',');
		buf_add(&b, "{\"hit\":");
		add_box(&b, c.hit, origin);
		buf_add(&b, ",\"frame\":");
		add_box(&b, c.frame, origin);
		buf_add(&b, ",\"error\":");
		struct view *v = tile_view(s, ui.owner);
		if (v && c.error && (!strcmp(c.error, "Needs more width") || !strcmp(c.error, "Needs more height"))) {
			struct view_size_hints hints = view_get_size_hints(v);
			bool width = !strcmp(c.error, "Needs more width");
			buf_add_fmt(&b, "\"Window needs %d units of %s\"", width ? hints.min_width : hints.min_height,
				width ? "width" : "height");
		} else {
			lumen_buf_add_json_str(&b, c.error ?: "");
		}
		struct view *candidate = tile_view(s, c.candidate);
		if (candidate) {
			buf_add(&b, ",\"app\":");
			lumen_buf_add_json_str(&b, view_get_string_prop(candidate, "app_id"));
			buf_add(&b, ",\"name\":");
			lumen_buf_add_json_str(&b, view_get_string_prop(candidate, "title"));
		} else {
			const struct tile_layout_spec *spec = &layouts[c.tile.layout];
			buf_add_fmt(&b, ",\"name\":\"%s, %s\"", spec->name, spec->cells[c.tile.cell].position);
		}
		buf_add_char(&b, '}');
	}
	buf_add_fmt(&b, "],\"radius\":%d,\"spring\":%g,\"settle\":%g,\"popover\":%g,\"dismiss\":%g,"
		"\"reorder\":%g,\"wash\":[%g,%g]}\n", LMRadiusOverlay, LMSpringFrequency, LMSpringSettleMs,
		LMMotionPopover.milliseconds, LMMotionDismiss.milliseconds, LMMotionReorder.milliseconds,
		LMAccentSelectionLight, LMAccentSelectionDark);
	lumen_switcher_send_raw(b.data, b.len);
	buf_reset(&b);
}

static int
hit_at(struct server *s)
{
	struct wlr_cursor *p = s->seat.cursor;
	for (int i = 0; i < ui.count; ++i)
		if (wlr_box_contains_point(&ui.choices[i].hit, p->x, p->y)) return i;
	return -1;
}

static void
palette(struct view *v, struct output *out, enum tile_mode mode)
{
	if (!v || !output_is_usable(out) || lumen_switcher.client_fd < 0) return;
	ui = (struct arrangement){.owner = v->lumen_id, .output = session_output_id(out),
		.mode = mode, .index = -1};
	struct wlr_box area = output_usable_area_in_layout_coords(out);
	bool allowed = eligible(v);
	int unit = LMSizeTouchTarget + LMSpace1, gap = LMSpace3, pad = LMSpace3;
	if (area.width < 2 * (3*unit + gap) || area.height < 3*(2*unit + gap) + 2*pad + LMSizeTarget)
		unit = LMSizeTarget + LMSpace1;
	int height = unit * 2, x = pad, y = pad, width = 0;
	for (int l = 0; allowed && l < LAYOUTS; ++l) {
		int w = (l == THIRDS || l == NARROW || l == WIDE ? 3 : 2) * unit;
		int start = ui.count;
		bool any = false;
		for (int j = 0; j < layouts[l].count; ++j) {
			int cell = tile_order(l, j, tile_rtl);
			struct choice *c = &ui.choices[ui.count++];
			c->tile = target_for(v, out, l, cell);
			c->error = check_tile(v, out, c->tile, &c->frame);
			if (!c->error) {
				any = true;
				if (ui.index < 0 || (v->tile.group && v->tile.layout == l && v->tile.cell == cell)
						|| (v->maximized && l == FULL)) ui.index = ui.count - 1;
			}
		}
		if (!any) {
			ui.count = start;
			continue;
		}
		if (x > pad && x + w + pad > area.width) {
			x = pad;
			y += height + gap;
		}
		for (int j = start; j < ui.count; ++j) {
			struct choice *c = &ui.choices[j];
			c->hit = tile_box(tile_default(l, c->tile.cell), (struct wlr_box){x,y,w,height});
			c->hit.width -= LMSpace1;
			c->hit.height -= LMSpace1;
		}
		width = MAX(width, x + w + pad - LMSpace1);
		x += w + gap;
	}
	if (!ui.count) width = MIN(360, area.width);
	if (tile_rtl) {
		/* Mirror the order of layouts, keeping every cell physical. */
		for (int i = 0; i < ui.count; ) {
			int first = i, left = width, right = 0;
			while (i < ui.count && ui.choices[i].tile.layout == ui.choices[first].tile.layout) {
				struct wlr_box hit = ui.choices[i++].hit;
				left = MIN(left,hit.x);
				right = MAX(right,hit.x+hit.width);
			}
			for (int j = first; j < i; ++j) ui.choices[j].hit.x += width-left-right;
		}
	}
	int h = y + (ui.count ? height : 0) + pad + LMSizeTarget;
	int left = hold_id ? anchor_x - 2 * pad : area.x + (area.width - width) / 2;
	int top = hold_id ? anchor_y + LMSizeTarget : area.y + pad;
	ui.panel = (struct wlr_box){MAX(area.x, MIN(left, area.x + area.width - width)),
		MAX(area.y, MIN(top, area.y + area.height - h)), width, h};
	for (int i = 0; i < ui.count; ++i) {
		ui.choices[i].hit.x += ui.panel.x;
		ui.choices[i].hit.y += ui.panel.y;
	}
	if (mode != PALETTE) ui.index = -1;
	present(v->server, ui.count ? NULL : "No layout fits this window");
}

static bool
candidate_for(struct view *v, struct view *owner)
{
	return v != owner && v->output == owner->output && view_is_floating(v)
		&& !v->shaded && eligible(v);
}

static void
offer(struct view *owner)
{
	if (!visible_tile(owner) || lumen_switcher.client_fd < 0) return;
	struct server *s = owner->server;
	struct tile t = owner->tile;
	for (int j = 0; j < layouts[t.layout].count; ++j) {
		t.cell = tile_order(t.layout, j, tile_rtl);
		if (t.cell == owner->tile.cell) continue;
		struct view *v;
		struct wlr_box box;
		wl_list_for_each(v, &s->views, link) {
			if (!candidate_for(v, owner) || check_tile(v, owner->output, t, &box)) continue;
			ui.choices[ui.count++] = (struct choice){.tile = t, .frame = box, .candidate = v->lumen_id};
			if (ui.count == 64) break;
		}
		if (!ui.count) continue;
		ui.owner = owner->lumen_id;
		ui.output = session_output_id(owner->output);
		ui.mode = OFFER;
		int pad = LMSpace3, size = LMSizeTouchTarget + 2 * pad;
		int cols = MAX(1, MIN(ui.count, (box.width - 2 * pad) / size));
		int w = MIN(box.width, MAX(224, cols * size + 2 * pad));
		int rows = MIN((ui.count+cols-1)/cols, (box.height-2*pad-LMSizeTarget)/size);
		if (rows < 1 || box.width < size) {
			dismiss();
			return;
		}
		ui.columns = cols;
		ui.page_size = rows*cols;
		int h = rows*size + LMSizeTarget + 2*pad;
		ui.panel = (struct wlr_box){box.x + (box.width-w)/2, box.y + (box.height-h)/2, w,h};
		present(s, NULL);
		return;
	}
}

static bool
commit(struct server *s, struct choice c)
{
	struct view *owner = tile_view(s, ui.owner);
	struct output *out = session_find_output(s, ui.output);
	struct view *v = c.candidate ? tile_view(s, c.candidate) : owner;
	struct wlr_box frame;
	if (!eligible(v) || !out || c.error || !owner || s->session_lock_manager->locked
			|| (c.candidate && (!candidate_for(v, owner) || !visible_tile(owner)
				|| owner->tile.group != c.tile.group))
			|| check_tile(v, out, c.tile, &frame) || !wlr_box_equal(&frame, &c.frame)) return false;
	struct transaction *undo = workspace_undo(s);
	if (!c.candidate && visible_tile(v) && c.tile.group == v->tile.group
			&& c.tile.cell == v->tile.cell && c.tile.layout == v->tile.layout) {
		dismiss();
		return true;
	}
	if (!c.candidate) undo->n = 0;
	remember(undo, v);
	if (!c.tile.group) c.tile.group = ++next_group;
	close_overlay(true);
	assign(v, out, c.tile, frame);
	seal(undo, s);
	desktop_focus_view(v, true);
	offer(v);
	return true;
}

static void
select_choice(struct server *s, int index)
{
	if (index < 0 || index >= ui.count || ui.choices[index].error) return;
	if (!commit(s, ui.choices[index])) {
		ui.index = -1;
		present(s, "Window or layout changed");
	}
}

static struct divider_target
shared_divider(struct view *owner, double px, double py, int band)
{
	struct wlr_box area = output_usable_area_in_layout_coords(owner->output);
	struct divider_target target = {.area = area};
	struct view *a, *b;
	double nearest = 0;
	bool found = false;
	wl_list_for_each(a, &owner->server->views, link) {
		if (!same_group(a, owner) || !visible_tile(a)) continue;
		struct wlr_box x = tile_box(a->tile, area);
		struct tile_cell c = layouts[a->tile.layout].cells[a->tile.cell];
		wl_list_for_each(b, &owner->server->views, link) {
			if (a == b || !same_group(a,b) || !visible_tile(b)) continue;
			struct wlr_box y = tile_box(b->tile, area);
			int l = MAX(x.x,y.x), r = MIN(x.x+x.width,y.x+y.width);
			int t = MAX(x.y,y.y), d = MIN(x.y+x.height,y.y+y.height);
			if (band && (px < l-band || px >= r+band || py < t-band || py >= d+band)) continue;
			int axis;
			if (x.x+x.width == y.x && d > t) axis = c.r-1;
			else if (x.y+x.height == y.y && r > l) axis = 2;
			else continue;
			target.axes |= 1 << axis;
			if (band != LMSizeTouchTarget / 2) continue;
			/* Choose the nearest shared segment. A tie can resize, but
			 * cannot designate a single pair to exchange. */
			double dx = px - MAX(l, MIN(r, px));
			double dy = py - MAX(t, MIN(d, py));
			double distance = dx*dx + dy*dy;
			if (!found || distance < nearest) {
				target.first = a->lumen_id;
				target.second = b->lumen_id;
				target.tile = a->tile;
				target.second_cell = b->tile.cell;
				nearest = distance;
				found = true;
			} else if (distance == nearest) {
				target.first = 0;
			}
		}
	}
	return target;
}

static int
shared_axes(struct view *owner, bool at_pointer)
{
	struct wlr_cursor *p = owner->server->seat.cursor;
	return shared_divider(owner, p->x, p->y, at_pointer ? LMSizeDividerHit / 2 : 0).axes;
}

static void
show_divider(struct view *v)
{
	struct wlr_box area = output_usable_area_in_layout_coords(v->output);
	int axis = ui.axes & 1 ? 0 : ui.axes & 2 ? 1 : 2;
	int len = axis == 2 ? area.height : area.width;
	int pos = tile_line(len, v->tile.cut[axis]);
	ui.choices[0].frame = area;
	if (axis == 2) {
		ui.choices[0].frame.y += pos - LMSizeDividerHit/2;
		ui.choices[0].frame.height = LMSizeDividerHit;
	} else {
		ui.choices[0].frame.x += pos - LMSizeDividerHit/2;
		ui.choices[0].frame.width = LMSizeDividerHit;
	}
	ui.count = 1;
	ui.index = 0;
	char status[96];
	snprintf(status, sizeof(status), "%s divider · %d / %d", axis == 2 ? "Horizontal" : "Vertical", pos, len-pos);
	ui.panel = (struct wlr_box){area.x + (area.width-288)/2, area.y + LMSpace3, 288, LMSizeTouchTarget};
	present(v->server, status);
}

static void
start_resize(struct view *v, int axes, enum tile_mode mode)
{
	resize.n = 0;
	struct view *a;
	wl_list_for_each(a, &v->server->views, link) {
		if (!same_group(a, v)) continue;
		if (!eligible(a)) return;
		lumen_view_anim_cancel(a);
		remember(&resize, a);
	}
	ui = (struct arrangement){.mode = mode, .axes = axes,
		.owner = v->lumen_id, .output = session_output_id(v->output)};
	if (mode == DIVIDER) show_divider(v);
}

static void
adjust(struct view *v, int axis, int pos)
{
	struct wlr_box area = output_usable_area_in_layout_coords(v->output);
	int len = axis == 2 ? area.height : area.width;
	if (len < 2) return;
	int old = tile_line(len, v->tile.cut[axis]);
	pos = MAX(1, MIN(len - 1, pos));
	/* Search back toward the last valid line for incompatible increments. */
	for (; pos != old; pos += pos < old ? 1 : -1) {
		int cut = (int64_t)pos * TILE_UNIT / len;
		bool fits = true;
		for (int i = 0; i < resize.n; ++i) {
			struct view *a = tile_view(v->server, resize.before[i].id);
			if (!eligible(a) || !same_group(a,v) || !visible_tile(a)) return;
			struct tile t = a->tile;
			t.cut[axis] = cut;
			struct wlr_box frame = tile_box(t, area);
			if (size_error(a, reflow_client_box(a, t.layout, frame))
					|| occupied(a,v->output,&frame,&resize)) {
				fits = false;
				break;
			}
		}
		if (!fits) continue;
		for (int i = 0; i < resize.n; ++i) {
			struct view *a = tile_view(v->server, resize.before[i].id);
			a->tile.cut[axis] = cut;
			if (a->tile_before_constraint.group) a->tile_before_constraint.cut[axis] = cut;
			view_invalidate_last_layout_geometry(a);
			view_move_resize(a, reflow_client_box(a, a->tile.layout, tile_box(a->tile, area)));
		}
		break;
	}
}

static void
finish_resize(struct server *s, bool cancel)
{
	if (cancel) {
		for (int i = 0; i < resize.n; ++i) restore_snapshot(s, resize.before[i]);
	} else {
		struct transaction *undo = workspace_undo(s);
		*undo = resize;
		seal(undo, s);
	}
	resize.n = 0;
	dismiss();
}

static bool
same_divider(struct divider_target a, struct divider_target b)
{
	return a.first && a.first == b.first && a.second == b.second
		&& a.second_cell == b.second_cell
		&& !memcmp(&a.tile, &b.tile, sizeof(a.tile))
		&& wlr_box_equal(&a.area, &b.area);
}

static bool
touch_divider_allowed(struct server *s)
{
	return getenv("LUMEN_SESSION") && s->input_mode == LAB_INPUT_STATE_PASSTHROUGH
		&& !s->session_lock_manager->locked && !s->seat.drag.active
		&& !s->seat.pressed.surface && !s->seat.pressed.view;
}

static struct divider_target
touch_divider_at(struct server *s, double x, double y, struct view **owner)
{
	double sx, sy;
	struct wlr_scene_node *node = wlr_scene_node_at(&s->scene->tree.node, x, y, &sx, &sy);
	/* Follow the topmost scene item, stopping at panels, popups, and controls. */
	for (; node; node = node->parent ? &node->parent->node : NULL) {
		struct node_descriptor *desc = node->data;
		if (!desc || desc->type == LAB_NODE_DESC_NODE || desc->type == LAB_NODE_DESC_TREE
				|| desc->type == LAB_NODE_DESC_SCALED_SCENE_BUFFER) continue;
		if (desc->type != LAB_NODE_DESC_VIEW) break;
		struct view *v = desc->data;
		if (visible_tile(v) && eligible(v) && output_is_usable(v->output)) {
			*owner = v;
			return shared_divider(v, x, y, LMSizeTouchTarget / 2);
		}
		break;
	}
	return (struct divider_target){0};
}

static void
swap_divider_pair(struct server *s, struct divider_target target)
{
	struct view *a = tile_view(s, target.first);
	struct view *b = tile_view(s, target.second);
	if (!visible_tile(a) || !visible_tile(b) || !eligible(a) || !eligible(b)) return;
	struct tile first = a->tile, second = b->tile;
	first.cell = b->tile.cell;
	second.cell = a->tile.cell;
	struct wlr_box first_box = reflow_client_box(a, first.layout, tile_box(first, target.area));
	struct wlr_box second_box = reflow_client_box(b, second.layout, tile_box(second, target.area));
	if (size_error(a, first_box) || size_error(b, second_box)) return;
	struct transaction tx = {0};
	remember(&tx, a);
	remember(&tx, b);
	struct wlr_box first_frame = tile_box(first, target.area);
	struct wlr_box second_frame = tile_box(second, target.area);
	if (occupied(a, a->output, &first_frame, &tx) || occupied(b, b->output, &second_frame, &tx)) return;
	lumen_view_anim_cancel(a);
	lumen_view_anim_cancel(b);
	a->tile = first;
	b->tile = second;
	if (a->tile_before_constraint.group) a->tile_before_constraint.cell = first.cell;
	if (b->tile_before_constraint.group) b->tile_before_constraint.cell = second.cell;
	view_invalidate_last_layout_geometry(a);
	view_invalidate_last_layout_geometry(b);
	view_move_resize(a, first_box);
	view_move_resize(b, second_box);
	seal(&tx, s);
	*workspace_undo(s) = tx;
}

bool
tile_touch_down(struct server *s, struct wlr_touch *device, double x, double y, uint32_t time)
{
	struct view *owner = NULL;
	struct divider_target target = {0};
	if (touch_divider_allowed(s) && !ui.mode && !hold_id) {
		target = touch_divider_at(s, x, y, &owner);
	}
	double dx = x - divider_tap.x, dy = y - divider_tap.y;
	int band = LMSizeTouchTarget / 2;
	bool repeat = same_divider(target, divider_tap.target) && device == divider_tap.device
		&& time - divider_tap.time <= (uint32_t)rc.doubleclick_time && dx*dx + dy*dy <= band*band;
	divider_tap.target.first = 0;
	if (!target.axes) return false;
	divider_touch = (__typeof__(divider_touch)){
		.target = target, .device = device, .owner = owner->lumen_id,
		.x = x, .y = y, .time = time, .repeat = repeat,
	};
	return true;
}

void
tile_touch_motion(struct server *s, double x, double y)
{
	if (!divider_touch.owner || !touch_divider_allowed(s)) return;
	struct view *owner = tile_view(s, divider_touch.owner);
	if (!visible_tile(owner) || !output_is_usable(owner->output)) return;
	struct wlr_box area = output_usable_area_in_layout_coords(owner->output);
	if (!wlr_box_equal(&area, &divider_touch.target.area)) return;
	double dx = x - divider_touch.x, dy = y - divider_touch.y;
	if (!divider_touch.moved && dx*dx + dy*dy > LMNavigationSlop*LMNavigationSlop) {
		divider_touch.moved = true;
		struct view *hit_owner = NULL;
		struct divider_target hit = touch_divider_at(s, divider_touch.x, divider_touch.y, &hit_owner);
		if (!ui.mode && hit_owner == owner && hit.axes == divider_touch.target.axes
				&& (!hit.first ? !divider_touch.target.first : same_divider(hit, divider_touch.target))) {
			start_resize(owner, hit.axes, TOUCH_RESIZE);
		}
	}
	if (ui.mode != TOUCH_RESIZE) return;
	/* Offset from the original cut so a finger off-center doesn't jump it. */
	for (int i = 0; i < resize.n; ++i) {
		const struct tile_snapshot *p = &resize.before[i];
		if (p->id != owner->lumen_id) continue;
		for (int axis = 0; axis < 3; ++axis) {
			if (!(ui.axes & (1 << axis))) continue;
			int start = tile_line(axis == 2 ? area.height : area.width, p->tile.cut[axis]);
			adjust(owner, axis, start + lround(axis == 2 ? dy : dx));
		}
		break;
	}
}

void
tile_touch_end(struct server *s, uint32_t time, bool cancel)
{
	if (cancel) divider_tap.target.first = 0;
	if (!divider_touch.owner) return;
	divider_touch.owner = 0;
	cancel = cancel || !touch_divider_allowed(s);
	if (ui.mode == TOUCH_RESIZE) {
		struct view *owner = tile_view(s, ui.owner);
		if (!visible_tile(owner)) {
			resize.n = 0;
			dismiss();
			return;
		}
		for (int i = 0; i < resize.n; ++i) {
			if (resize.before[i].id == owner->lumen_id
					&& memcmp(resize.before[i].tile.cut, owner->tile.cut, sizeof(owner->tile.cut))) {
				finish_resize(s, cancel);
				return;
			}
		}
		resize.n = 0;
		dismiss();
		return;
	}
	if (cancel || ui.mode || divider_touch.moved || time - divider_touch.time > (uint32_t)rc.doubleclick_time) return;
	struct view *owner = NULL;
	struct divider_target target = touch_divider_at(s, divider_touch.x, divider_touch.y, &owner);
	if (!same_divider(target, divider_touch.target)) return;
	if (divider_touch.repeat) {
		swap_divider_pair(s, target);
	} else {
		divider_tap.target = target;
		divider_tap.device = divider_touch.device;
		divider_tap.time = time;
		divider_tap.x = divider_touch.x;
		divider_tap.y = divider_touch.y;
	}
}

void
tile_action(struct view *v, int action)
{
	struct server *s = v->server;
	if (!getenv("LUMEN_SESSION") || s->session_lock_manager->locked || !output_is_usable(v->output)) return;
	struct transaction *undo = workspace_undo(s);
	bool toggle = ui.mode == PALETTE;
	dismiss();
	if (action == 0 && !toggle) palette(v, v->output, PALETTE);
	if (action == 1 && visible_tile(v)) {
		int axes = shared_axes(v, false);
		if (axes) start_resize(v, axes & -axes, DIVIDER);
	}
	if (action == 2 && visible_tile(v)) {
		undo->n = 0;
		view_invalidate_last_layout_geometry(v);
		view_set_untiled(v);
		view_apply_natural_geometry(v);
	}
	if (action == 3 && can_undo(s)) {
		for (int i = 0; i < undo->n; ++i) restore_snapshot(s, undo->before[i]);
		undo->n = 0;
	}
}

static void
navigate(struct server *s, int dx, int dy, int tab)
{
	int best = -1, score = INT_MAX;
	if (!ui.count) return;
	if (ui.index < 0 || tab || ui.mode == OFFER) {
		int step = tab ?: (dx ?: dy * (ui.mode == OFFER ? ui.columns : 1));
		for (int j = 1; j <= ui.count; ++j) {
			int i = ui.index < 0 ? (step < 0 ? ui.count-j : j-1)
				: (ui.index + (j*step)%ui.count + ui.count)%ui.count;
			if (ui.choices[i].error) continue;
			if (ui.index >= 0 && ui.mode != OFFER &&
					ui.choices[i].tile.layout == ui.choices[ui.index].tile.layout) continue;
			best = i;
			break;
		}
	} else {
		struct choice from = ui.choices[ui.index];
		for (int i = 0; i < ui.count; ++i) {
			struct choice c = ui.choices[i];
			if (c.error || c.tile.layout != from.tile.layout) continue;
			int x = 2*(c.hit.x-from.hit.x) + c.hit.width-from.hit.width;
			int y = 2*(c.hit.y-from.hit.y) + c.hit.height-from.hit.height;
			if (x*dx + y*dy <= 0 || abs(x*dy-y*dx) > x*dx+y*dy) continue;
			if (x*x+y*y < score) {
				score = x*x+y*y;
				best = i;
			}
		}
	}
	if (best >= 0) {
		ui.index = best;
		present(s, NULL);
	}
}

/* A keyboard SnapToEdge uses the same groups, constraints and undo as
 * the palette, regardless of which key the person chose for it. */
bool
tile_snap(struct view *v, enum view_edge edge)
{
	struct server *s = v->server;
	if (!getenv("LUMEN_SESSION") || s->input_mode != LAB_INPUT_STATE_PASSTHROUGH
			|| !output_is_usable(v->output) || edge == VIEW_EDGE_CENTER) return false;
	dismiss();
	ui.owner = v->lumen_id;
	ui.output = session_output_id(v->output);
	int layout = edge == VIEW_EDGE_LEFT || edge == VIEW_EDGE_RIGHT ? PAIR : STACK;
	int cell = edge == VIEW_EDGE_RIGHT || edge == VIEW_EDGE_DOWN;
	struct choice c = {.tile = target_for(v, v->output, layout, cell)};
	c.error = check_tile(v, v->output, c.tile, &c.frame);
	if (!commit(s, c)) dismiss();
	return true;
}

bool
tile_key(struct server *s, uint32_t sym, uint32_t mods)
{
	if (!getenv("LUMEN_SESSION")) return false;
	if (s->input_mode == LAB_INPUT_STATE_MOVE && sym == XKB_KEY_Escape && moving.id) {
		struct view *v = s->grabbed_view;
		interactive_cancel(v);
		restore_snapshot(s, moving);
		tile_reset();
		return true;
	}
	if (s->input_mode != LAB_INPUT_STATE_PASSTHROUGH) return false;
	int dx = (sym == XKB_KEY_Right) - (sym == XKB_KEY_Left);
	int dy = (sym == XKB_KEY_Down) - (sym == XKB_KEY_Up);
	int tab = (sym == XKB_KEY_Tab || sym == XKB_KEY_ISO_Left_Tab)
		? (mods & WLR_MODIFIER_SHIFT ? -1 : 1) : 0;
	bool enter = sym == XKB_KEY_Return || sym == XKB_KEY_KP_Enter;
	if ((ui.mode == POINTER_RESIZE || ui.mode == TOUCH_RESIZE) && sym != XKB_KEY_Escape) return false;
	if (!ui.mode && !hold_id) return false;
	struct view *owner = tile_view(s, ui.owner);
	if (sym == XKB_KEY_Escape) {
		if (ui.mode == DIVIDER || ui.mode == POINTER_RESIZE || ui.mode == TOUCH_RESIZE) finish_resize(s, true);
		divider_touch.owner = 0;
		dismiss();
		return true;
	}
	if (ui.mode == DIVIDER && visible_tile(owner) && !(mods & ~WLR_MODIFIER_SHIFT)) {
		int axes = shared_axes(owner, false);
		if (tab && axes) {
			do {
				ui.axes = tab > 0 ? (ui.axes == 4 ? 1 : ui.axes*2) : (ui.axes == 1 ? 4 : ui.axes/2);
			} while (!(axes & ui.axes));
		} else if (enter) {
			finish_resize(s, false);
			return true;
		} else if (dx || dy) {
			int axis = ui.axes == 1 ? 0 : ui.axes == 2 ? 1 : 2;
			struct wlr_box a = output_usable_area_in_layout_coords(owner->output);
			adjust(owner, axis, tile_line(axis == 2 ? a.height : a.width, owner->tile.cut[axis])
				+ (axis == 2 ? dy : dx)*(mods & WLR_MODIFIER_SHIFT ? 1 : LMSizeDividerHit));
		}
		show_divider(owner);
		return true;
	}
	if (!(mods & ~WLR_MODIFIER_SHIFT) && (ui.mode == PALETTE || (ui.mode == OFFER && (tab || ui.entered)))) {
		if (tab || dx || dy) {
			ui.entered = true;
			navigate(s, dx, dy, tab);
			return true;
		}
		if (enter) {
			select_choice(s,ui.index);
			return true;
		}
	}
	dismiss();
	return false;
}

static void
arm(struct view *v, struct output *out, int layout, int cell)
{
	ui = (struct arrangement){.mode = DRAG, .owner = v->lumen_id, .output = session_output_id(out),
		.count = 1, .index = 0};
	struct choice *c = ui.choices;
	c->tile = target_for(v,out,layout,cell);
	c->error = check_tile(v,out,c->tile,&c->frame);
	present(v->server,NULL);
}

static int
delayed(void *data)
{
	struct server *s = data;
	wl_event_source_remove(delay);
	delay = NULL;
	if (hold_id) {
		struct view *v = tile_view(s,hold_id);
		if (!s->session_lock_manager->locked && s->input_mode == LAB_INPUT_STATE_PASSTHROUGH
				&& eligible(v)) palette(v,v->output,PALETTE);
		hold_id = 0;
	} else if (!s->session_lock_manager->locked && moving.id && s->input_mode == LAB_INPUT_STATE_MOVE) {
		struct view *v = s->grabbed_view;
		struct output *out = output_nearest_to_cursor(s);
		if (v && output_is_usable(out) && session_output_id(out) == (unsigned)edge_output) {
			if (edge_target/4 == FULL) {
				palette(v,out,DRAG);
				/* Maximize stays armed until the first palette entry. */
				for (int i = 0; i < ui.count; ++i)
					if (ui.choices[i].tile.layout == FULL) ui.index = i;
				present(s,NULL);
			} else arm(v,out,edge_target/4,edge_target%4);
		}
	}
	return 0;
}

static void
schedule(struct server *s, int ms)
{
	delay = wl_event_loop_add_timer(s->wl_event_loop, delayed, s);
	if (delay) wl_event_source_timer_update(delay, ms);
}

void
tile_begin_move(struct view *v)
{
	tile_reset();
	if (getenv("LUMEN_SESSION") && output_is_usable(v->output)) moving = snapshot(v);
}

bool
tile_move(struct view *v)
{
	if (!moving.id) return false;
	struct server *s = v->server;
	struct output *out = output_nearest_to_cursor(s);
	if (!output_is_usable(out) || !eligible(v)) {
		dismiss();
		return true;
	}
	struct wlr_cursor *p = s->seat.cursor;
	struct wlr_box b;
	wlr_output_layout_get_box(s->output_layout,out->wlr_output,&b);
	int x = p->x, y = p->y, l = x-b.x, r = b.width-l-1, t = y-b.y, d = b.height-t-1;
	int side = MIN(l,r), end = MIN(t,d), target = -1;
	bool corner = side < LMSizeTileCorner && end < LMSizeTileCorner;
	if (corner) target = 4*QUARTERS + (r<l) + 2*(d<t);
	else if (side < LMSizeTileEdge) target = 4*PAIR + (r<l);
	else if (end < LMSizeTileEdge) target = t<d ? 4*FULL : 4*STACK+1;
	unsigned id = session_output_id(out);
	if (id == edge_output && ui.panel.width && ui.mode == DRAG) {
		bool inside = wlr_box_contains_point(&ui.panel,x,y);
		if (inside || (!palette_entered && y <= ui.panel.y && !corner)) {
			palette_entered |= inside;
			int i = inside ? hit_at(s) : ui.index;
			if (i != ui.index) {
				ui.index = i;
				present(s,NULL);
			}
			return true;
		}
	}
	if (target == edge_target && id == edge_output && !palette_entered) return true;
	dismiss();
	palette_entered = false;
	edge_target = target;
	edge_output = id;
	if (target < 0) return true;
	bool seam = ((corner || side < LMSizeTileEdge) && wlr_output_layout_output_at(
		s->output_layout, l<r ? b.x-1 : b.x+b.width,y))
		|| ((corner || end < LMSizeTileEdge) && wlr_output_layout_output_at(
			s->output_layout,x,t<d ? b.y-1 : b.y+b.height));
	if (!seam) arm(v,out,target/4,target%4);
	if (seam || target == 4*FULL) schedule(s,seam ? LMTimeTileSeam : LMTimeTileTop);
	return true;
}

bool
tile_drop(struct view *v)
{
	if (!moving.id) return false;
	struct server *s = v->server;
	if (ui.mode == DRAG) {
		if (ui.index < 0 || !commit(s,ui.choices[ui.index])) {
			s->lumen_finishing_grab = false;
			restore_snapshot(s,moving);
			dismiss();
		}
	} else {
		dismiss();
		/* Preserve the user's free position but keep a reachable header. */
		if (view_is_floating(v) && output_is_usable(v->output)) {
			struct wlr_box area = output_usable_area_in_layout_coords(v->output);
			struct border m = ssd_thickness(v);
			int y = MAX(area.y + m.top, MIN(v->pending.y, area.y + area.height - LMSizeTarget));
			if (y != v->pending.y) view_move(v,v->pending.x,y);
		}
	}
	moving.id = 0;
	return true;
}

bool
tile_pointer(struct server *s, struct view *v, bool maximize, int button)
{
	if (s->input_mode != LAB_INPUT_STATE_PASSTHROUGH || !getenv("LUMEN_SESSION")
			|| s->session_lock_manager->locked || s->seat.drag.active) return false;
	if (button > 0) tile_touch_end(s, 0, true);
	if (ui.mode == TOUCH_RESIZE) return false;
	struct wlr_cursor *p = s->seat.cursor;
	int x = p->x, y = p->y;
	if (ui.mode == POINTER_RESIZE) {
		struct view *owner = tile_view(s,ui.owner);
		if (button < 0 || !visible_tile(owner)) finish_resize(s,false);
		else {
			struct wlr_box a = output_usable_area_in_layout_coords(owner->output);
			for (int i = 0; i < 3; ++i)
				if (ui.axes & (1<<i)) adjust(owner,i,i == 2 ? y-a.y : x-a.x);
		}
		return true;
	}
	if (v && view_get_ssd_mode(v) == LAB_SSD_MODE_BORDER) {
		int trail = tile_rtl ? x-v->current.x : v->current.x + v->current.width - 1 - x;
		maximize = trail >= LMSizeHeaderInset+LMSizeTarget+LMSpace3
			&& trail < LMSizeHeaderInset+2*LMSizeTarget+LMSpace3
			&& y >= v->current.y + (v->maximized == VIEW_AXIS_BOTH ? 0 : (LMSizeHeader-LMSizeTarget)/2)
			&& y < v->current.y + (LMSizeHeader+LMSizeTarget)/2;
	}
	/* The compositor owns the press. Only a short release over the same
	 * control toggles the window. Expiry and cancellation disarm the click. */
	if (hold_id) {
		bool same = maximize && v && v->lumen_id == hold_id;
		if (!same || button) {
			dismiss();
			if (button == -BTN_LEFT) {
				if (same) view_toggle_maximize(v, VIEW_AXIS_BOTH);
				return true;
			}
		}
	}
	if (button < 0) return false;
	if (ui.mode) {
		int i = hit_at(s);
		bool inside = wlr_box_contains_point(&ui.panel,x,y);
		if (button) {
			if (inside && ui.mode != DIVIDER) {
				if (button == BTN_LEFT) select_choice(s,i);
				return true;
			}
			if (ui.mode == DIVIDER) finish_resize(s,false);
			dismiss();
		} else {
			if (inside && ui.mode != DIVIDER && i != ui.index) {
				ui.index = i;
				present(s,NULL);
			}
			return inside;
		}
	}
	if (s->seat.pressed.surface || s->seat.pressed.view) return false;
	if ((button == BTN_RIGHT || button == BTN_LEFT) && maximize && v
			&& lumen_switcher.client_fd >= 0 && output_is_usable(v->output)) {
		if (button == BTN_LEFT && !eligible(v)) return false;
		desktop_focus_view(v, true);
		if (button == BTN_RIGHT) {
			palette(v, v->output, PALETTE);
		} else {
			anchor_x = x;
			anchor_y = y;
			hold_id = v->lumen_id;
			schedule(s,LMTimeTileHold);
		}
		return true;
	}
	if (visible_tile(v) && output_is_usable(v->output)) {
		int axes = shared_axes(v,true);
		if (axes && (!button || button == BTN_LEFT)) {
			cursor_set(&s->seat, axes & 4 ? (axes & 3 ? LAB_CURSOR_RESIZE_SE : LAB_CURSOR_RESIZE_S)
				: LAB_CURSOR_RESIZE_E);
			if (button) start_resize(v,axes,POINTER_RESIZE);
			return true;
		}
	}
	return false;
}


static void
cycle_views(struct server *s, struct wl_array *views)
{
	view_array_append(s,views,rc.window_switcher.criteria);
	struct view **items = views->data;
	size_t n = 0;
	for (size_t i = 0; i < wl_array_len(views); ++i) {
		struct view *v = items[i];
		if (member_group && (!visible_tile(v) || v->tile.group != member_group)) continue;
		bool skip = false;
		for (size_t j = 0; !member_group && j < n; ++j) {
			if (visible_tile(v) && visible_tile(items[j]) && same_group(v,items[j])) skip = true;
		}
		if (!skip) items[n++] = v;
	}
	views->size = n*sizeof(*items);
}

static bool
group_entry(struct view *v)
{
	if (member_group || !visible_tile(v)) return false;
	struct view *a;
	wl_list_for_each(a, &v->server->views, link)
		if (a != v && same_group(a,v) && visible_tile(a)) return true;
	return false;
}

static void
append_group(struct buf *b, struct view *v)
{
	if (!group_entry(v)) return;
	buf_add(b,",\"group\":[");
	struct view *a;
	int i = 0;
	wl_list_for_each(a, &v->server->views, link) {
		if (!same_group(a,v) || !visible_tile(a)) continue;
		if (i++) buf_add_char(b,',');
		buf_add(b,"{\"app\":");
		lumen_buf_add_json_str(b,view_get_string_prop(a,"app_id"));
		buf_add(b,",\"cell\":");
		add_box(b,tile_box(a->tile,(struct wlr_box){0,0,1000,1000}), (struct wlr_box){0});
		buf_add_char(b,'}');
	}
	buf_add_char(b,']');
}

bool
tile_member_key(struct server *s, uint32_t sym)
{
	struct view *v = s->osd_state.cycle_view;
	if (sym == XKB_KEY_Down && group_entry(v)) member_group = v->tile.group;
	else if (sym == XKB_KEY_Up && member_group) {
		member_group = 0;
		struct view *a;
		wl_list_for_each(a, &s->views, link) {
			if (visible_tile(a) && v && same_group(a,v)) {
				s->osd_state.cycle_view = a;
				break;
			}
		}
	} else return false;
	osd_update(s);
	return true;
}

void
tile_focus(struct view *v)
{
	if (!v) return;
	struct view *a, *next;
	if (visible_tile(v)) {
		struct view *members[4];
		int n = 0;
		wl_list_for_each_safe(a,next,&v->server->views,link)
			if (a != v && same_group(a,v) && visible_tile(a) && n < 4) members[n++] = a;
		while (n) view_move_to_front(members[--n]);
	}
	desktop_focus_view(v,true);
}

bool
tile_available(struct view *v, const char *label)
{
	if (!strcmp(label,"Undo Arrangement")) return can_undo(v->server);
	if (!strcmp(label,"Untile")) return visible_tile(v) && eligible(v);
	if (!strcmp(label,"Resize Divider")) return visible_tile(v) && shared_axes(v,false);
	if (strcmp(label,"Arrange Windows…")) return true;
	if (!eligible(v) || !output_is_usable(v->output)) return false;
	struct wlr_box frame;
	for (int l = 0; l < LAYOUTS; ++l)
		for (int i = 0; i < layouts[l].count; ++i)
			if (!check_tile(v,v->output,target_for(v,v->output,l,i),&frame)) return true;
	return false;
}
