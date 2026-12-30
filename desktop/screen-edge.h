/* SPDX-License-Identifier: GPL-2.0-only */
/* Included in input/touch.c. Let the client arbitrate its own window edge.
 * Across the wallpaper a swipe can still reach the focused native window. */
#include <math.h>
#include "LumenTokens.h"
#include "node.h"
#include "session-lock.h"
#include "view.h"
#include "workspaces.h"

static void handle_touch_down(struct wl_listener *, void *);

static struct {
	struct wlr_touch_down_event down;
	struct wl_listener destroy;
	struct seat *seat;
	struct wlr_scene_node *original;
	struct wl_event_source *timer;
	uint64_t view_id;
	double x, y, distance;
	int side, direction;
	bool dismiss, claimed, replaying;
} edge;

static bool
edge_keyboard(struct output *output)
{
	struct wlr_scene_tree *tree = output->layer_tree[ZWLR_LAYER_SHELL_V1_LAYER_OVERLAY];
	struct wlr_scene_node *node;
	wl_list_for_each(node, &tree->children, link) {
		struct lab_layer_surface *layer = node_layer_surface_from_node(node);
		if (!layer || !node->enabled) continue;
		struct wlr_layer_surface_v1 *ls = layer->scene_layer_surface->layer_surface;
		if (ls->surface->mapped && !strcmp(ls->namespace, "lumenstep-osk")) return true;
	}
	return false;
}

static struct view *
edge_target(struct seat *seat, bool *both)
{
	struct server *s = seat->server;
	struct view *v = s->active_view;
	if (!lumen_tablet_edges(both) || !v || !v->mapped || v->minimized || !v->surface ||
			!output_is_usable(v->output) || !v->output->scene_output ||
			v->output->wlr_output != lumen_tablet_default_touch_output(s) ||
			seat->seat->keyboard_state.focused_surface != v->surface ||
			s->input_mode != LAB_INPUT_STATE_PASSTHROUGH || s->session_lock_manager->locked ||
			seat->seat->drag || wlr_seat_pointer_has_grab(seat->seat) ||
			wlr_seat_keyboard_has_grab(seat->seat) || lumen_overview_is_open()) return NULL;
	return v;
}

static void
edge_reset(void)
{
	if (edge.timer) wl_event_source_remove(edge.timer);
	if (edge.down.touch) wl_list_remove(&edge.destroy.link);
	edge = (__typeof__(edge)){0};
}

static void
edge_cancel(struct seat *seat)
{
	struct view *v = seat->server->active_view;
	if (edge.claimed && !edge.dismiss && v && v->surface && v->lumen_id == edge.view_id)
		lumen_screen_navigation(v, edge.direction, 3, 0);
	edge_reset();
}

static void
edge_device_gone(struct wl_listener *listener, void *data)
{
	edge_cancel(edge.seat);
}

/* A tap, vertical scroll, hold or second contact belongs to the client.
 * Replay the original down before forwarding the rest of that sequence. */
static int
edge_release(void *data)
{
	struct seat *seat = data;
	struct wlr_touch_down_event down = edge.down;
	bool both;
	struct view *v = edge_target(seat, &both);
	double x, y, sx, sy;
	wlr_cursor_absolute_to_layout_coords(seat->cursor, &down.touch->base, down.x, down.y, &x, &y);
	bool same = v && v->lumen_id == edge.view_id && edge.x == x && edge.y == y &&
		wlr_scene_node_at(&seat->server->scene->tree.node, x, y, &sx, &sy) == edge.original;
	edge_reset();
	if (same) {
		edge.replaying = true;
		handle_touch_down(&seat->touch_down, &down);
		edge.replaying = false;
		wlr_seat_touch_notify_frame(seat->seat);
	}
	return 0;
}

static bool
edge_down(struct seat *seat, struct wlr_touch_down_event *event)
{
	if (edge.replaying) return false;
	if (edge.down.touch) {
		if (edge.claimed) edge_cancel(seat);
		else edge_release(seat);
		return false;
	}
	bool both;
	if (!wl_list_empty(&seat->touch_points)) return false;
	struct view *v = edge_target(seat, &both);
	if (!v) return false;
	double x, y, sx, sy;
	wlr_cursor_absolute_to_layout_coords(seat->cursor, &event->touch->base,
		event->x, event->y, &x, &y);
	struct wlr_scene_output *out = v->output->scene_output;
	int width, height;
	wlr_output_effective_resolution(out->output, &width, &height);
	if (x < out->x || x >= out->x + width || y < out->y + LMSizePanel ||
			y >= out->y + height - LMNavigationEdge) return false;
	int side = x - out->x < LMNavigationEdge ? -1 :
		out->x + width - x <= LMNavigationEdge ? 1 : 0;
	if (!side) return false;
	struct wlr_scene_node *node = wlr_scene_node_at(&seat->server->scene->tree.node, x, y, &sx, &sy);
	struct wlr_surface *hit = lab_wlr_surface_from_node(node);
	if (hit && hit != v->surface) {
		struct wlr_layer_surface_v1 *layer = wlr_layer_surface_v1_try_from_wlr_surface(hit);
		if (!layer || strcmp(layer->namespace, "lumenstep-background")) return false;
	}
	if (!hit && node) return false; /* decoration, divider or compositor UI */
	int direction = both ? -1 : side;
	bool dismiss = direction == -1 && edge_keyboard(v->output);
	if (!dismiss && ((hit == v->surface && direction == side) ||
			!lumen_screen_navigation(v, 0, 0, 0))) return false;
	edge.timer = wl_event_loop_add_timer(wl_display_get_event_loop(seat->server->wl_display),
		edge_release, seat);
	if (!edge.timer) return false;
	wl_event_source_timer_update(edge.timer, 160);
	edge.down = *event;
	edge.original = node;
	edge.seat = seat;
	edge.destroy.notify = edge_device_gone;
	wl_signal_add(&event->touch->base.events.destroy, &edge.destroy);
	edge.x = x;
	edge.y = y;
	edge.view_id = v->lumen_id;
	edge.side = side;
	edge.direction = direction;
	edge.dismiss = dismiss;
	return true;
}

static bool
edge_motion(struct seat *seat, struct wlr_touch_motion_event *event)
{
	if (edge.down.touch != event->touch || edge.down.touch_id != event->touch_id) return false;
	bool both;
	struct view *v = edge_target(seat, &both);
	if (!v || v->lumen_id != edge.view_id) {
		edge_cancel(seat);
		return true;
	}
	double x, y;
	wlr_cursor_absolute_to_layout_coords(seat->cursor, &event->touch->base,
		event->x, event->y, &x, &y);
	double dx = (edge.x - x) * edge.side, dy = fabs(y - edge.y);
	if (!edge.claimed) {
		if (fmax(fabs(dx), dy) < LMNavigationSlop) return true;
		if (dx < LMNavigationDominance * dy) {
			edge_release(seat);
			return false;
		}
		wl_event_source_remove(edge.timer);
		edge.timer = NULL;
		edge.claimed = true;
		cursor_set_visible(seat, false);
		if (!edge.dismiss) lumen_screen_navigation(v, edge.direction, 0, 0);
	}
	edge.distance = fmax(0, dx);
	if (!edge.dismiss) lumen_screen_navigation(v, edge.direction, 1, edge.distance);
	return true;
}

static bool
edge_up(struct seat *seat, struct wlr_touch_up_event *event)
{
	if (edge.down.touch != event->touch || edge.down.touch_id != event->touch_id) return false;
	if (!edge.claimed) {
		edge_release(seat);
		return false;
	}
	bool both;
	struct view *v = edge_target(seat, &both);
	if (!v || v->lumen_id != edge.view_id || edge.distance < LMNavigationDistance ||
			edge.dismiss != (edge.direction == -1 && edge_keyboard(v->output))) {
		edge_cancel(seat);
		return true;
	}
	if (edge.dismiss) lumen_tablet_dismiss_keyboard(seat->server);
	else lumen_screen_navigation(v, edge.direction, 2, edge.distance);
	edge_reset();
	return true;
}
