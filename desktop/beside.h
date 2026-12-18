// SPDX-License-Identifier: GPL-2.0-only
/* Included by labwc's xdg.c. The Wayland object arguments scope both
 * surfaces to the requesting connection, including in nested sessions. */
#include "beside-server.h"
#include "beside-code.c"

static struct view *
beside_view(struct wl_resource *resource)
{
	struct wlr_surface *surface = wlr_surface_from_resource(resource);
	struct wlr_xdg_surface *xdg = wlr_xdg_surface_try_from_wlr_surface(surface);
	if (!xdg || xdg->role != WLR_XDG_SURFACE_ROLE_TOPLEVEL || !xdg->toplevel
			|| xdg->toplevel->parent) {
		return NULL;
	}
	struct view *v = xdg->data;
	return v && v->mapped && !v->minimized && !v->fullscreen
		&& v->workspace == v->server->workspaces.current ? v : NULL;
}

static struct border
beside_margin(struct view *v)
{
	/* Measure the restored frame without changing state during a probe. */
	struct view restored = *v;
	restored.maximized = VIEW_AXIS_NONE;
	return ssd_thickness(&restored);
}

static void
beside_place(struct view *v, struct output *output, struct wlr_box box,
		struct border margin)
{
	box.x += margin.left;
	box.y += margin.top;
	box.width -= margin.left + margin.right;
	box.height -= margin.top + margin.bottom;
	view_invalidate_last_layout_geometry(v);
	view_set_shade(v, false);
	view_set_untiled(v);
	view_set_output(v, output);
	view_restore_to(v, box);
}

static bool
beside_split(struct view *source, struct view *target,
		int sw, int sh, int tw, int th, bool rtl)
{
	struct server *server = source->server;
	struct output *output = source->output;
	if (!output_is_usable(output) || server->session_lock_manager->locked
			|| server->input_mode != LAB_INPUT_STATE_PASSTHROUGH
			|| (server->active_view != source && (!target || server->active_view != target))
			|| sw < 0 || sh < 0 || tw < 0 || th < 0) {
		return false;
	}
	struct view *v;
	wl_list_for_each(v, &server->views, link) {
		if (v != source && v != target && v->mapped && !v->minimized
				&& v->output == output && view_is_tiled(v)
				&& (v->workspace == source->workspace || v->visible_on_all_workspaces)) {
			return false;
		}
	}

	struct wlr_box area = output_usable_area_in_layout_coords(output);
	struct border a = beside_margin(source);
	struct border b = target ? beside_margin(target) : a;
	view_adjust_size(source, &sw, &sh);
	if (target) {
		view_adjust_size(target, &tw, &th);
	} else {
		/* Same fallbacks as view_adjust_size for missing xdg hints. */
		tw = tw ?: view_get_min_width();
		th = th ?: LAB_MIN_VIEW_HEIGHT;
	}
	/* Client minima can span the full protocol integer range. */
	int64_t source_min = (int64_t)sw + a.left + a.right;
	int64_t target_min = (int64_t)tw + b.left + b.right;
	if (source_min + target_min > area.width || (int64_t)sh + a.top + a.bottom > area.height
			|| (int64_t)th + b.top + b.bottom > area.height) {
		return false;
	}
	if (!target) {
		return true;
	}
	struct wlr_box first = area, second = area;
	first.width = MAX(source_min, MIN(area.width / 2, area.width - target_min));
	second.width -= first.width;
	if (rtl) {
		first.x += second.width;
	} else {
		second.x += first.width;
	}
	beside_place(source, output, first, a);
	beside_place(target, output, second, b);
	return true;
}

static void
beside_request(struct wl_client *client, struct wl_resource *resource,
		struct wl_resource *from, struct wl_resource *to,
		int32_t sw, int32_t sh, int32_t tw, int32_t th, uint32_t rtl)
{
	struct view *source = beside_view(from);
	struct view *target = to ? beside_view(to) : NULL;
	bool ok = source && (!to || (target && target != source))
		&& beside_split(source, target, sw, sh, tw, th, rtl);
	lumen_beside_v1_send_result(resource, ok);
}

static void
beside_destroy(struct wl_client *client, struct wl_resource *resource)
{
	wl_resource_destroy(resource);
}

static void
beside_bind(struct wl_client *client, void *data, uint32_t version, uint32_t id)
{
	static const struct lumen_beside_v1_interface impl = {
		.destroy = beside_destroy,
		.split = beside_request,
	};
	struct wl_resource *resource = wl_resource_create(client,
		&lumen_beside_v1_interface, version, id);
	if (!resource) {
		wl_client_post_no_memory(client);
		return;
	}
	wl_resource_set_implementation(resource, &impl, NULL, NULL);
}
