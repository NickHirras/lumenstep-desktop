/* SPDX-License-Identifier: GPL-2.0-only */
/* Included in input/touch.c. Let the client arbitrate its own window edge.
 * Over an exposed background, first distinguish an inward swipe from a tap. */
#include <math.h>
#include "LumenTokens.h"
#include "node.h"
#include "session-lock.h"
#include "view.h"
#include "workspaces.h"

static void handle_touch_down(struct wl_listener *, void *);

static struct {
	struct wlr_touch_down_event down;
	struct wl_listener destroy, target_destroy;
	struct wlr_surface *target;
	enum wl_output_transform transform;
	struct wlr_scene_node *original;
	struct wl_event_source *timer;
	uint64_t view_id;
	double x, y, start_x, distance;
	int side, direction;
	bool dismiss, claimed, replaying;
} edge;

/* wlroots has already rotated the device coordinates. A zero on the
 * digitizer can now be exactly 1, just outside a half-open output. Put
 * the contact in the last pixel, including for the bottom handle. */
static struct wlr_touch_down_event
edge_contact(struct seat *seat, struct wlr_touch_down_event *event)
{
	struct wlr_touch_down_event down = *event;
	if (down.x == 1 || down.y == 1) {
		double left, top, right, bottom;
		wlr_cursor_absolute_to_layout_coords(seat->cursor, &down.touch->base,
			0, 0, &left, &top);
		wlr_cursor_absolute_to_layout_coords(seat->cursor, &down.touch->base,
			1, 1, &right, &bottom);
		if (down.x == 1 && right > left) down.x -= 0.5 / (right - left);
		if (down.y == 1 && bottom > top) down.y -= 0.5 / (bottom - top);
	}
	return down;
}

/* wl_touch.cancel ends all contacts of this client at once. Clear the
 * matching labwc slots too, or the next edge swipe looks multi-finger. */
static void
touch_cancel_client(struct seat *seat, int32_t id)
{
	struct wlr_touch_point *contact = wlr_seat_touch_get_point(seat->seat, id);
	if (!contact || !contact->client || wlr_seat_touch_has_grab(seat->seat)) return;
	struct wlr_seat_client *client = contact->client;
	struct touch_point *point, *tmp;
	wl_list_for_each_safe(point, tmp, &seat->touch_points, link) {
		contact = wlr_seat_touch_get_point(seat->seat, point->touch_id);
		if (!contact || contact->client != client) continue;
		if (seat->pressed.surface == point->surface) seat_reset_pressed(seat);
		wl_list_remove(&point->link);
		zfree(point);
	}
	wlr_seat_touch_notify_cancel(seat->seat, client);
}

static struct wlr_surface *
edge_keyboard(struct output *output)
{
	struct wlr_scene_tree *tree = output->layer_tree[ZWLR_LAYER_SHELL_V1_LAYER_OVERLAY];
	struct wlr_scene_node *node;
	wl_list_for_each(node, &tree->children, link) {
		struct lab_layer_surface *layer = node_layer_surface_from_node(node);
		if (!layer || !node->enabled) continue;
		struct wlr_layer_surface_v1 *ls = layer->scene_layer_surface->layer_surface;
		if (ls->surface->mapped && !strcmp(ls->namespace, "lumenstep-osk")) return ls->surface;
	}
	return NULL;
}

/* Only the main surface of an ordinary window may be behind an edge
 * swipe. A popup, transient dialog, subsurface or shell layer keeps input. */
static bool
edge_toplevel(struct wlr_surface *surface)
{
	struct wlr_xdg_surface *xdg = wlr_xdg_surface_try_from_wlr_surface(surface);
	return xdg && xdg->role == WLR_XDG_SURFACE_ROLE_TOPLEVEL
		&& xdg->toplevel && !xdg->toplevel->parent;
}

/* The invisible resize margin can reach the display edge even when the
 * window itself does not. Leave buttons, dividers and other chrome alone. */
static bool
edge_resize_margin(struct wlr_scene_node *node)
{
	for (struct wlr_scene_tree *tree = node->parent; tree; tree = tree->node.parent) {
		struct node_descriptor *desc = tree->node.data;
		if (!desc) continue;
		if (desc->type != LAB_NODE_DESC_VIEW) return false;
		struct view *view = desc->data;
		return view->surface && edge_toplevel(view->surface) &&
			ssd_resize_edges(ssd_get_part_type(view->ssd, node, NULL));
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
	if (edge.target) wl_list_remove(&edge.target_destroy.link);
	edge = (__typeof__(edge)){0};
}

static void
edge_send(unsigned phase, unsigned distance)
{
	lumen_screen_navigation(edge.target, edge.dismiss ? edge.side : edge.direction, phase, distance);
}

static void
edge_cancel(void)
{
	if (edge.claimed) edge_send(3, 0);
	edge_reset();
}

static void
edge_device_gone(struct wl_listener *listener, void *data)
{
	edge_cancel();
}

static void
edge_target_gone(struct wl_listener *listener, void *data)
{
	edge_reset();
}

static bool
edge_current(struct seat *seat)
{
	bool both;
	struct view *v = edge_target(seat, &both);
	if (!v || v->lumen_id != edge.view_id || (both ? -1 : edge.side) != edge.direction ||
			v->output->wlr_output->transform != edge.transform) return false;
	struct wlr_surface *keyboard = edge.direction == -1 ? edge_keyboard(v->output) : NULL;
	return edge.target == (keyboard ? keyboard : v->surface);
}

/* A tap, vertical scroll, hold or second contact belongs to the client.
 * Replay the original down before forwarding the rest of that sequence. */
static int
edge_release(void *data)
{
	struct seat *seat = data;
	struct wlr_touch_down_event down = edge.down;
	double x, y, sx, sy;
	wlr_cursor_absolute_to_layout_coords(seat->cursor, &down.touch->base, down.x, down.y, &x, &y);
	bool same = edge_current(seat) && edge.x == x && edge.y == y &&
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
edge_down(struct seat *seat, struct wlr_touch_down_event *event,
		const struct wlr_touch_down_event *raw)
{
	if (edge.replaying) return false;
	if (edge.down.touch) {
		if (edge.claimed) edge_cancel();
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
			y >= out->y + height - LMSizeDockChevron) return false;
	int side = x - out->x <= LMNavigationEdge ? -1 :
		out->x + width - x <= LMNavigationEdge ? 1 : 0;
	if (!side) return false;
	struct wlr_scene_node *node = wlr_scene_node_at(&seat->server->scene->tree.node, x, y, &sx, &sy);
	struct wlr_surface *hit = lab_wlr_surface_from_node(node);
	if (hit && hit != v->surface) {
		struct wlr_layer_surface_v1 *layer = wlr_layer_surface_v1_try_from_wlr_surface(hit);
		if (layer) {
			if (strcmp(layer->namespace, "lumenstep-background")) return false;
		} else if (!edge_toplevel(hit) || !edge_toplevel(v->surface) ||
				!lumen_screen_navigation(v->surface, 0, 0, 0)) {
			return false;
		}
	}
	if (!hit && node && (!edge_toplevel(v->surface) || !edge_resize_margin(node))) return false;
	int direction = both ? -1 : side;
	struct wlr_surface *keyboard = direction == -1 ? edge_keyboard(v->output) : NULL;
	if (!keyboard && ((hit == v->surface && direction == side) ||
			!lumen_screen_navigation(v->surface, 0, 0, 0))) return false;
	edge.timer = wl_event_loop_add_timer(wl_display_get_event_loop(seat->server->wl_display),
		edge_release, seat);
	if (!edge.timer) return false;
	/* Keep the background from taking focus while the finger settles.
	 * Over live controls, forward a resting press promptly for long holds. */
	wl_event_source_timer_update(edge.timer, hit == v->surface ? 160 : LMNavigationStartMs);
	edge.down = *event;
	edge.original = node;
	edge.destroy.notify = edge_device_gone;
	wl_signal_add(&event->touch->base.events.destroy, &edge.destroy);
	edge.x = x;
	/* Clamp the hit test only. At a transformed zero, the full 96 units
	 * from the right edge must count just as they do on the left. */
	edge.start_x = raw->x == 1 ? out->x + width : x;
	edge.y = y;
	edge.view_id = v->lumen_id;
	edge.side = side;
	edge.direction = direction;
	edge.dismiss = keyboard != NULL;
	edge.transform = out->output->transform;
	edge.target = keyboard ? keyboard : v->surface;
	edge.target_destroy.notify = edge_target_gone;
	wl_signal_add(&edge.target->events.destroy, &edge.target_destroy);
	return true;
}

static bool
edge_motion(struct seat *seat, struct wlr_touch_motion_event *event)
{
	if (edge.down.touch != event->touch || edge.down.touch_id != event->touch_id) return false;
	if (!edge_current(seat)) {
		edge_cancel();
		return true;
	}
	double x, y;
	wlr_cursor_absolute_to_layout_coords(seat->cursor, &event->touch->base,
		event->x, event->y, &x, &y);
	/* Match wl_touch precision. Rotating 1 - x back to layout coordinates
	 * can leave an exact threshold a few floating-point bits short. */
	double dx = wl_fixed_to_double(wl_fixed_from_double((edge.start_x - x) * edge.side));
	double dy = wl_fixed_to_double(wl_fixed_from_double(fabs(y - edge.y)));
	if (!edge.claimed) {
		if (fmax(fabs(dx), dy) < LMNavigationSlop) return true;
		if (dx < LMNavigationDominance * dy) {
			/* The first inward sample can cross the slop while the
			 * sideways drift is still within it. Wait for a clear
			 * direction before raising the window under the finger.
			 * The original timer still bounds a resting press. */
			if (dx >= LMNavigationSlop && dy <= LMNavigationSlop) return true;
			edge_release(seat);
			return false;
		}
		wl_event_source_remove(edge.timer);
		edge.timer = NULL;
		edge.claimed = true;
		cursor_set_visible(seat, false);
		edge_send(0, 0);
	}
	edge.distance = fmax(0, dx);
	edge_send(1, edge.distance);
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
	if (!edge_current(seat) || edge.distance < LMNavigationDistance) {
		edge_cancel();
		return true;
	}
	if (edge.dismiss) {
		edge_cancel();
		lumen_tablet_dismiss_keyboard(seat->server);
	} else {
		edge_send(2, edge.distance);
		edge_reset();
	}
	return true;
}
