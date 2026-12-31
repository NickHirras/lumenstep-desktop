/* SPDX-License-Identifier: GPL-2.0-only */
/* Included in src/view.c. Analytical spring presentation for discrete window
 * maximize, restore, and tiling transitions. Clients receive one target
 * configure while the scene graph animates bounds, radius, and crossfade. */
#include <math.h>
#include <stdlib.h>
#include <strings.h>
#include <time.h>
#include <unistd.h>
#include <wlr/types/wlr_buffer.h>
#include <wlr/types/wlr_xdg_shell.h>
#include "LumenTokens.h"
#include "node.h"
#include "ssd.h"

static bool
lumen_reduced_motion(void)
{
	const char *env = getenv("LUMEN_REDUCED_MOTION");
	if (env && *env && strcmp(env, "0") && strcasecmp(env, "no")
			&& strcasecmp(env, "false")) {
		return true;
	}
	const char *run = getenv("XDG_RUNTIME_DIR");
	if (run && *run) {
		char path[512];
		int n = snprintf(path, sizeof(path), "%s/lumen-reduced-motion", run);
		if (n > 0 && n < (int)sizeof(path) && access(path, F_OK) == 0) {
			return true;
		}
	}
	return false;
}

static int64_t
lumen_now_ns(void)
{
	struct timespec ts = {0};
	clock_gettime(CLOCK_MONOTONIC, &ts);
	return (int64_t)ts.tv_sec * 1000000000LL + ts.tv_nsec;
}

static void
lumen_spring_init(struct lumen_spring *s, double value, double dest,
		double omega, double damping, double quantum, int64_t now_ns)
{
	s->value = value;
	s->velocity = 0.0;
	s->destination = dest;
	s->omega = omega;
	s->damping = damping;
	s->quantum = quantum > 0.0 ? quantum : 0.001;
	s->updated_ns = now_ns;
	s->active = fabs(value - dest) >= s->quantum;
	if (!s->active) {
		s->value = dest;
	}
}

static bool
lumen_spring_step(struct lumen_spring *s, int64_t now_ns)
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

static void
lumen_spring_retarget(struct lumen_spring *s, double dest,
		double omega, double damping, double quantum, int64_t now_ns)
{
	if (s->active) {
		lumen_spring_step(s, now_ns);
	}
	s->destination = dest;
	s->omega = omega;
	s->damping = damping;
	s->quantum = quantum > 0.0 ? quantum : 0.001;
	s->updated_ns = now_ns;
	s->active = fabs(s->value - dest) >= s->quantum
		|| fabs(s->velocity) >= s->quantum * fmax(10.0, omega);
	if (!s->active) {
		s->value = dest;
		s->velocity = 0.0;
	}
}

static bool
lumen_never_input(struct wlr_scene_buffer *buffer, double *sx, double *sy)
{
	(void)buffer;
	(void)sx;
	(void)sy;
	return false;
}

static struct wlr_scene_buffer *
lumen_find_surface_buffer(struct wlr_scene_tree *tree, struct wlr_surface *target,
		int depth, struct wlr_scene_tree **out_tree)
{
	if (!tree || !target || depth > 3) {
		return NULL;
	}
	struct wlr_scene_node *node;
	wl_list_for_each(node, &tree->children, link) {
		if (node->type == WLR_SCENE_NODE_BUFFER) {
			struct wlr_scene_buffer *buf = wlr_scene_buffer_from_node(node);
			struct wlr_scene_surface *surf = wlr_scene_surface_try_from_buffer(buf);
			if (surf && surf->surface == target) {
				if (out_tree) {
					*out_tree = tree;
				}
				return buf;
			}
		} else if (node->type == WLR_SCENE_NODE_TREE) {
			struct wlr_scene_buffer *found = lumen_find_surface_buffer(
				wlr_scene_tree_from_node(node), target, depth + 1, out_tree);
			if (found) {
				return found;
			}
		}
	}
	return NULL;
}

static void
lumen_scale_tree_buffers(struct wlr_scene_tree *tree, double sx, double sy,
		bool restore, int depth)
{
	if (!tree || depth > 4) {
		return;
	}
	struct wlr_scene_node *node;
	wl_list_for_each(node, &tree->children, link) {
		if (node->type == WLR_SCENE_NODE_BUFFER) {
			struct wlr_scene_buffer *buf = wlr_scene_buffer_from_node(node);
			struct wlr_scene_surface *surf = wlr_scene_surface_try_from_buffer(buf);
			if (!surf || !surf->surface) {
				continue;
			}
			int w = !wlr_box_empty(&surf->clip) ? surf->clip.width
				: surf->surface->current.width;
			int h = !wlr_box_empty(&surf->clip) ? surf->clip.height
				: surf->surface->current.height;
			if (w <= 0 || h <= 0) {
				continue;
			}
			if (restore) {
				wlr_scene_buffer_set_dest_size(buf, w, h);
			} else {
				int dw = MAX(1, (int)lround((double)w * sx));
				int dh = MAX(1, (int)lround((double)h * sy));
				wlr_scene_buffer_set_dest_size(buf, dw, dh);
			}
		} else if (node->type == WLR_SCENE_NODE_TREE) {
			lumen_scale_tree_buffers(wlr_scene_tree_from_node(node),
				sx, sy, restore, depth + 1);
		}
	}
}

static void
lumen_nudge_buffer_damage(struct wlr_scene_buffer *buf)
{
	if (!buf || !buf->node.enabled) {
		return;
	}
	int w = buf->dst_width > 0 ? buf->dst_width : buf->buffer_width;
	int h = buf->dst_height > 0 ? buf->dst_height : buf->buffer_height;
	if (w <= 0 || h <= 0) {
		return;
	}
	int prev_w = buf->dst_width;
	int prev_h = buf->dst_height;
	wlr_scene_buffer_set_dest_size(buf, w, h + 1);
	wlr_scene_buffer_set_dest_size(buf, prev_w > 0 ? prev_w : w, prev_h > 0 ? prev_h : h);
}

static struct wlr_box
lumen_clamp_to_usable(const struct view *view, struct wlr_box box)
{
	if (!view->output || !output_is_usable(view->output)) {
		return box;
	}
	struct wlr_box area = output_usable_area_in_layout_coords(view->output);
	struct border m = ssd_thickness((struct view *)view);
	int min_x = area.x + m.left;
	int min_y = area.y + m.top;
	int max_r = area.x + area.width - m.right;
	int max_b = area.y + area.height - m.bottom;
	if (box.x < min_x) {
		box.width -= min_x - box.x;
		box.x = min_x;
	}
	if (box.y < min_y) {
		box.height -= min_y - box.y;
		box.y = min_y;
	}
	if (box.x + box.width > max_r) {
		box.width = max_r - box.x;
	}
	if (box.y + box.height > max_b) {
		box.height = max_b - box.y;
	}
	box.width = MAX(1, box.width);
	box.height = MAX(1, box.height);
	return box;
}

struct wlr_box
lumen_view_present_box(const struct view *view)
{
	if (!view || !view->anim.active) {
		return view ? view->current : (struct wlr_box){0};
	}
	struct wlr_box box = {
		.x = (int)lround(view->anim.x.value),
		.y = (int)lround(view->anim.y.value),
		.width = MAX(1, (int)lround(view->anim.w.value)),
		.height = MAX(1, (int)lround(view->anim.h.value)),
	};
	if (view->anim.clamp_to_usable) {
		box = lumen_clamp_to_usable(view, box);
	}
	return box;
}

int
lumen_view_present_radius(const struct view *view)
{
	if (!view) {
		return 0;
	}
	if (view->anim.active) {
		return MAX(0, MIN(12, (int)lround(view->anim.radius.value)));
	}
	return (view->maximized == VIEW_AXIS_BOTH || view_is_tiled((struct view *)view)
		|| view->fullscreen) ? 0 : LMRadiusWindow;
}

static void
lumen_drop_armed(struct lumen_view_anim *a)
{
	if (a->armed_buffer) {
		wlr_buffer_unlock(a->armed_buffer);
		a->armed_buffer = NULL;
	}
	a->armed = false;
	a->arm_depth = 0;
}

static void
lumen_destroy_snapshot(struct lumen_view_anim *a)
{
	if (a->snapshot) {
		wlr_scene_node_destroy(&a->snapshot->node);
		a->snapshot = NULL;
	}
}

static inline struct wlr_xdg_surface *
lumen_try_xdg_surface_from_view(struct view *view)
{
	if (!view || view->type != LAB_XDG_SHELL_VIEW || !view->surface) {
		return NULL;
	}
	return wlr_xdg_surface_try_from_wlr_surface(view->surface);
}

static void
lumen_restore_content_scale(struct view *view)
{
	if (!view || !view->content_tree) {
		return;
	}
	struct wlr_scene_tree *surf_tree = NULL;
	lumen_find_surface_buffer(view->content_tree, view->surface, 0, &surf_tree);
	if (surf_tree && view->type == LAB_XDG_SHELL_VIEW) {
		struct wlr_xdg_surface *xdg = lumen_try_xdg_surface_from_view(view);
		if (xdg) {
			struct wlr_box geo = {0};
			wlr_xdg_surface_get_geometry(xdg, &geo);
			wlr_scene_node_set_position(&surf_tree->node, -geo.x, -geo.y);
		}
	}
	lumen_scale_tree_buffers(view->content_tree, 1.0, 1.0, true, 0);
}

static void
lumen_view_anim_apply(struct view *view)
{
	if (!view || !view->anim.active || !view->scene_tree || !view->content_tree) {
		return;
	}
	struct wlr_box box = lumen_view_present_box(view);
	int prev_x = view->scene_tree->node.x;
	int prev_y = view->scene_tree->node.y;
	wlr_scene_node_set_position(&view->scene_tree->node, box.x, box.y);

	struct wlr_box geo = {
		.width = view->current.width,
		.height = view->current.height,
	};
	if (view->type == LAB_XDG_SHELL_VIEW) {
		struct wlr_xdg_surface *xdg = lumen_try_xdg_surface_from_view(view);
		if (xdg) {
			wlr_xdg_surface_get_geometry(xdg, &geo);
		}
	}
	int base_w = geo.width > 0 ? geo.width : MAX(1, view->current.width);
	int base_h = geo.height > 0 ? geo.height : MAX(1, view->current.height);
	double sx = (double)box.width / (double)base_w;
	double sy = (double)box.height / (double)base_h;

	struct wlr_scene_tree *surf_tree = NULL;
	struct wlr_scene_buffer *main_buf = lumen_find_surface_buffer(
		view->content_tree, view->surface, 0, &surf_tree);
	int prev_dst_w = main_buf ? main_buf->dst_width : 0;
	int prev_dst_h = main_buf ? main_buf->dst_height : 0;
	if (surf_tree && view->type == LAB_XDG_SHELL_VIEW) {
		wlr_scene_node_set_position(&surf_tree->node,
			(int)lround((double)-geo.x * sx),
			(int)lround((double)-geo.y * sy));
	}
	lumen_scale_tree_buffers(view->content_tree, sx, sy, false, 0);

	if (view->anim.snapshot) {
		wlr_scene_node_set_position(&view->anim.snapshot->node, 0, 0);
		wlr_scene_buffer_set_dest_size(view->anim.snapshot, box.width, box.height);
		wlr_scene_buffer_set_opacity(view->anim.snapshot,
			(float)fmax(0.0, fmin(1.0, view->anim.fade.value)));
	}

	int r = lumen_view_present_radius(view);
	bool geom_changed = (prev_x != box.x || prev_y != box.y
		|| !main_buf || prev_dst_w != main_buf->dst_width
		|| prev_dst_h != main_buf->dst_height);
	if (r != view->anim.last_radius) {
		view->anim.last_radius = r;
		if (!geom_changed && main_buf) {
			lumen_nudge_buffer_damage(main_buf);
		}
		if (view->anim.snapshot) {
			lumen_nudge_buffer_damage(view->anim.snapshot);
		}
	}

	ssd_update_geometry(view->ssd);
	lumen_unresponsive_update_veil(view);
}

void
lumen_view_anim_cancel(struct view *view)
{
	if (!view) {
		return;
	}
	struct lumen_view_anim *a = &view->anim;
	lumen_drop_armed(a);
	a->pending_late_start = false;
	a->waiting_commit = false;
	if (!a->active && !a->snapshot) {
		return;
	}
	a->tablet_pull = false;
	a->active = false;
	a->x.active = a->y.active = a->w.active = a->h.active = false;
	a->radius.active = a->fade.active = false;
	lumen_destroy_snapshot(a);
	lumen_restore_content_scale(view);
	if (view->scene_tree) {
		wlr_scene_node_set_position(&view->scene_tree->node,
			view->current.x, view->current.y);
	}
	if (view->content_tree) {
		struct wlr_scene_buffer *main_buf = lumen_find_surface_buffer(
			view->content_tree, view->surface, 0, NULL);
		if (main_buf) {
			lumen_nudge_buffer_damage(main_buf);
		}
	}
	ssd_update_geometry(view->ssd);
	lumen_unresponsive_update_veil(view);
	if (view->output && output_is_usable(view->output)) {
		wlr_output_schedule_frame(view->output->wlr_output);
	}
}

/* Only presentation changes during direct manipulation. The client's frame,
 * tiling, focus and stack stay intact. A cancelled pull returns from its last
 * position using the same springs as restore. Minimize/unmap cancels it. */
void
lumen_tablet_present(struct server *server, struct wlr_output *output, double dx, double up)
{
	bool vertical = up > LMNavigationSlop && up >= fabs(dx) * LMNavigationDominance;
	bool horizontal = fabs(dx) > LMNavigationSlop && fabs(dx) >= fabs(up) * LMNavigationDominance;
	bool reduced = lumen_reduced_motion();
	struct view *view;
	wl_list_for_each(view, &server->views, link) {
		struct lumen_view_anim *a = &view->anim;
		if ((a->active && !a->tablet_pull) || a->armed || a->pending_late_start) continue;
		bool eligible = output && !reduced && view->mapped && !view->minimized &&
			view->output && view->output->wlr_output == output &&
			view->workspace == server->workspaces.current && view->scene_tree &&
			view->scene_tree->node.enabled && view->content_tree && !wlr_box_empty(&view->current);
		if (!eligible || (!vertical && !(horizontal && view == server->active_view))) {
			if (!a->tablet_pull) continue;
			a->tablet_pull = false;
			if (output || reduced || !view->mapped || view->minimized) {
				lumen_view_anim_cancel(view);
			} else {
				int64_t now = lumen_now_ns();
				struct lumen_spring *axes[] = { &a->x, &a->y, &a->w, &a->h, &a->radius };
				for (size_t i = 0; i < sizeof(axes) / sizeof(axes[0]); ++i) {
					struct lumen_spring *s = axes[i];
					lumen_spring_init(s, s->value, s->destination, LMSpringSpatialDefault.omega,
						LMSpringSpatialDefault.damping, 0.5, now);
				}
				if (output_is_usable(view->output)) wlr_output_schedule_frame(view->output->wlr_output);
			}
			continue;
		}
		struct wlr_box box = view->current;
		double radius = (view->maximized == VIEW_AXIS_BOTH || view_is_tiled(view)
			|| view->fullscreen) ? 0 : LMRadiusWindow;
		/* Lift the bottom of the live window with the finger. Limit the
		 * shrink on small windows and slide the front window sideways. */
		double lift = vertical ? up - LMNavigationSlop : 0;
		double scale = 1 - fmin(0.35, lift / box.height);
		double slide = horizontal ? copysign(fmin(fabs(dx) - LMNavigationSlop, box.width * 0.35), dx) : 0;
		a->active = a->tablet_pull = true;
		a->ends = view_get_ssd_mode(view) == LAB_SSD_MODE_FULL ? 1 : 2;
		a->clamp_to_usable = false;
		a->w = (struct lumen_spring){ .value = box.width * scale, .destination = box.width };
		a->h = (struct lumen_spring){ .value = box.height * scale, .destination = box.height };
		a->x = (struct lumen_spring){ .value = box.x + (box.width - a->w.value) / 2 + slide, .destination = box.x };
		a->y = (struct lumen_spring){ .value = box.y, .destination = box.y };
		a->radius = (struct lumen_spring){ .value = radius + (LMRadiusWindow - radius)
			* fmin(1, (lift + fabs(slide)) / LMSizeTouchTarget), .destination = radius };
		lumen_view_anim_apply(view);
	}
}

void
lumen_view_anim_arm(struct view *view)
{
	if (!view) {
		return;
	}
	struct lumen_view_anim *a = &view->anim;
	if (a->tablet_pull) lumen_view_anim_cancel(view);
	if (a->armed) {
		++a->arm_depth;
		return;
	}
	/* This change replaces one still waiting for the client's own size.
	 * Give up its picture: the client never gets a buffer held here back,
	 * and one that draws with a fixed set of buffers then stops drawing. */
	lumen_drop_armed(a);
	a->pending_late_start = false;
	if (!getenv("LUMEN_SESSION") || !view->mapped || !view->been_mapped
			|| view->minimized || view->fullscreen
			|| !view->scene_tree || !view->content_tree
			|| !output_is_usable(view->output)
			|| wlr_box_empty(&view->current)
			|| lumen_reduced_motion()) {
		return;
	}
	if (view->server->grabbed_view == view && !view->server->lumen_finishing_grab) {
		return;
	}

	a->armed_box = lumen_view_present_box(view);
	a->armed_radius = a->active ? a->radius.value
		: ((view->maximized == VIEW_AXIS_BOTH || view_is_tiled(view))
			? 0.0 : (double)LMRadiusWindow);
	a->armed_src_box = (struct wlr_fbox){0};

	struct wlr_scene_buffer *main_buf = lumen_find_surface_buffer(
		view->content_tree, view->surface, 0, NULL);
	if (main_buf && main_buf->buffer) {
		a->armed_buffer = wlr_buffer_lock(main_buf->buffer);
		if (view->type == LAB_XDG_SHELL_VIEW) {
			struct wlr_xdg_surface *xdg = lumen_try_xdg_surface_from_view(view);
			struct wlr_box geo = {0};
			if (xdg) {
				wlr_xdg_surface_get_geometry(xdg, &geo);
				if (geo.width > 0 && geo.height > 0 && main_buf->buffer_width > 0
						&& view->surface->current.width > 0) {
					double bscale_x = (double)main_buf->buffer_width
						/ (double)view->surface->current.width;
					double bscale_y = (double)main_buf->buffer_height
						/ (double)view->surface->current.height;
					a->armed_src_box = (struct wlr_fbox){
						.x = geo.x * bscale_x,
						.y = geo.y * bscale_y,
						.width = geo.width * bscale_x,
						.height = geo.height * bscale_y,
					};
				}
			}
		} else {
			a->armed_src_box = (struct wlr_fbox){
				.x = 0, .y = 0,
				.width = main_buf->buffer_width,
				.height = main_buf->buffer_height,
			};
		}
	}
	a->armed = true;
	a->arm_depth = 1;
}

static void
lumen_begin_springs(struct view *view, struct wlr_box target, double target_r,
		int64_t now_ns)
{
	struct lumen_view_anim *a = &view->anim;
	bool was_active = a->active;
	double sw = LMSpringSpatialSlow.omega;
	double sd = LMSpringSpatialSlow.damping;
	double ew = LMSpringEffectsDefault.omega;
	double ed = LMSpringEffectsDefault.damping;

	if (was_active) {
		lumen_spring_retarget(&a->x, target.x, sw, sd, 0.5, now_ns);
		lumen_spring_retarget(&a->y, target.y, sw, sd, 0.5, now_ns);
		lumen_spring_retarget(&a->w, target.width, sw, sd, 0.5, now_ns);
		lumen_spring_retarget(&a->h, target.height, sw, sd, 0.5, now_ns);
		lumen_spring_retarget(&a->radius, target_r, sw, sd, 0.25, now_ns);
	} else {
		lumen_spring_init(&a->x, a->armed_box.x, target.x, sw, sd, 0.5, now_ns);
		lumen_spring_init(&a->y, a->armed_box.y, target.y, sw, sd, 0.5, now_ns);
		lumen_spring_init(&a->w, a->armed_box.width, target.width, sw, sd, 0.5, now_ns);
		lumen_spring_init(&a->h, a->armed_box.height, target.height, sw, sd, 0.5, now_ns);
		lumen_spring_init(&a->radius, a->armed_radius, target_r, sw, sd, 0.25, now_ns);
		a->last_radius = (int)lround(a->armed_radius);
	}

	lumen_destroy_snapshot(a);
	if (a->armed_buffer) {
		a->snapshot = wlr_scene_buffer_create(view->scene_tree, a->armed_buffer);
		wlr_buffer_unlock(a->armed_buffer);
		a->armed_buffer = NULL;
		if (a->snapshot) {
			a->snapshot->point_accepts_input = lumen_never_input;
			if (!wlr_fbox_empty(&a->armed_src_box)) {
				wlr_scene_buffer_set_source_box(a->snapshot, &a->armed_src_box);
			}
			wlr_scene_node_place_above(&a->snapshot->node, &view->content_tree->node);
		}
	}

	bool same_size = (view->current.width == view->pending.width
		&& view->current.height == view->pending.height);
	a->waiting_commit = (a->snapshot != NULL && !same_size);
	if (a->snapshot) {
		lumen_spring_init(&a->fade, 1.0, a->waiting_commit ? 1.0 : 0.0,
			ew, ed, 0.008, now_ns);
	} else {
		a->fade.value = 0.0;
		a->fade.velocity = 0.0;
		a->fade.destination = 0.0;
		a->fade.active = false;
	}

	a->active = true;
	lumen_view_anim_apply(view);
	if (view->output && output_is_usable(view->output)) {
		wlr_output_schedule_frame(view->output->wlr_output);
	}
}

void
lumen_view_anim_start(struct view *view)
{
	if (!view) {
		return;
	}
	struct lumen_view_anim *a = &view->anim;
	if (!a->armed) {
		return;
	}
	if (--a->arm_depth > 0) {
		return;
	}
	a->armed = false;

	if (lumen_reduced_motion() || view->fullscreen || view->minimized
			|| !view->mapped || !view->scene_tree || !view->content_tree
			|| !output_is_usable(view->output)) {
		lumen_drop_armed(a);
		lumen_view_anim_cancel(view);
		return;
	}

	double target_r = (view->maximized == VIEW_AXIS_BOTH || view_is_tiled(view)
		|| view->fullscreen) ? 0.0 : (double)LMRadiusWindow;
	a->ends = (view_get_ssd_mode(view) == LAB_SSD_MODE_FULL) ? 1 : 2;
	a->clamp_to_usable = (view->maximized == VIEW_AXIS_BOTH || view_is_tiled(view));

	if (wlr_box_empty(&view->pending)) {
		/* Initially-maximized XDG view unmaximizing with 0x0 natural size.
		 * Keep the snapshot until handle_commit resolves the real frame. */
		a->pending_late_start = true;
		return;
	}

	if (!a->active && wlr_box_equal(&view->pending, &a->armed_box)
			&& fabs(target_r - a->armed_radius) < 0.5) {
		lumen_drop_armed(a);
		return;
	}

	a->pending_late_start = false;
	lumen_begin_springs(view, view->pending, target_r, lumen_now_ns());
}

void
lumen_view_anim_on_moved(struct view *view)
{
	if (!view) {
		return;
	}
	struct lumen_view_anim *a = &view->anim;
	if (a->tablet_pull) lumen_view_anim_cancel(view);
	if (a->pending_late_start && !wlr_box_empty(&view->current)) {
		a->pending_late_start = false;
		double target_r = (view->maximized == VIEW_AXIS_BOTH || view_is_tiled(view)
			|| view->fullscreen) ? 0.0 : (double)LMRadiusWindow;
		a->clamp_to_usable = (view->maximized == VIEW_AXIS_BOTH || view_is_tiled(view));
		lumen_begin_springs(view, view->current, target_r, lumen_now_ns());
		return;
	}
	if (!a->active) {
		return;
	}
	if (a->waiting_commit && view->current.width == view->pending.width
			&& view->current.height == view->pending.height) {
		a->waiting_commit = false;
		int64_t now_ns = lumen_now_ns();
		lumen_spring_retarget(&a->fade, 0.0,
			LMSpringEffectsDefault.omega, LMSpringEffectsDefault.damping,
			0.008, now_ns);
	}
	if (view->pending_configure_serial == 0 && !wlr_box_empty(&view->current)
			&& ((int)lround(a->x.destination) != view->current.x
				|| (int)lround(a->y.destination) != view->current.y
				|| (int)lround(a->w.destination) != view->current.width
				|| (int)lround(a->h.destination) != view->current.height)) {
		int64_t now_ns = lumen_now_ns();
		double sw = LMSpringSpatialSlow.omega;
		double sd = LMSpringSpatialSlow.damping;
		lumen_spring_retarget(&a->x, view->current.x, sw, sd, 0.5, now_ns);
		lumen_spring_retarget(&a->y, view->current.y, sw, sd, 0.5, now_ns);
		lumen_spring_retarget(&a->w, view->current.width, sw, sd, 0.5, now_ns);
		lumen_spring_retarget(&a->h, view->current.height, sw, sd, 0.5, now_ns);
	}
	lumen_view_anim_apply(view);
}

void
lumen_views_anim_tick(struct output *output)
{
	if (!output || !output->server) {
		return;
	}
	int64_t now_ns = lumen_now_ns();
	bool reduced = lumen_reduced_motion();
	struct view *view;
	wl_list_for_each(view, &output->server->views, link) {
		struct lumen_view_anim *a = &view->anim;
		if (!a->active) {
			continue;
		}
		if (reduced) {
			lumen_view_anim_cancel(view);
			continue;
		}
		if (a->tablet_pull) {
			/* A surface commit can replace the destination size. Restore
			 * presentation on that frame, without requesting another. */
			if (view->output == output) lumen_view_anim_apply(view);
			continue;
		}
		if (a->waiting_commit && view->pending_configure_serial == 0) {
			a->waiting_commit = false;
			lumen_spring_retarget(&a->fade, 0.0,
				LMSpringEffectsDefault.omega, LMSpringEffectsDefault.damping,
				0.008, now_ns);
		}
		bool moving = false;
		moving |= lumen_spring_step(&a->x, now_ns);
		moving |= lumen_spring_step(&a->y, now_ns);
		moving |= lumen_spring_step(&a->w, now_ns);
		moving |= lumen_spring_step(&a->h, now_ns);
		moving |= lumen_spring_step(&a->radius, now_ns);
		moving |= lumen_spring_step(&a->fade, now_ns);

		if (a->snapshot && !a->waiting_commit && !a->fade.active
				&& a->fade.value <= 0.01) {
			lumen_destroy_snapshot(a);
		}
		if (!moving && !a->waiting_commit) {
			lumen_view_anim_cancel(view);
		} else {
			lumen_view_anim_apply(view);
			if (view->output == output || output_is_usable(output)) {
				wlr_output_schedule_frame(output->wlr_output);
			}
		}
	}
}

int lumen_anim_corners(struct wlr_scene_node *node, int *radius);

int
lumen_anim_corners(struct wlr_scene_node *node, int *radius)
{
	if (!node || !radius) {
		return -1;
	}
	struct view *view = NULL;
	struct wlr_scene_tree *t = node->parent;
	for (int i = 0; i < 4 && t; ++i, t = t->node.parent) {
		struct node_descriptor *desc = t->node.data;
		if (desc && desc->type == LAB_NODE_DESC_VIEW) {
			view = desc->data;
			break;
		}
	}
	if (!view || !view->anim.active) {
		return -1;
	}
	if (!view->anim.snapshot || node != &view->anim.snapshot->node) {
		if (node->type != WLR_SCENE_NODE_BUFFER) {
			return -1;
		}
		struct wlr_scene_surface *surf = wlr_scene_surface_try_from_buffer(
			wlr_scene_buffer_from_node(node));
		if (!surf || surf->surface != view->surface) {
			return -1;
		}
	}
	int r = lumen_view_present_radius(view);
	*radius = r;
	return r > 0 ? view->anim.ends : 0;
}
