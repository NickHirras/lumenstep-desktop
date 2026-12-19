// SPDX-License-Identifier: GPL-2.0-or-later
// Included only in the session’s pinned wlroots scene implementation.
#include <wlr/types/wlr_xdg_shell.h>
// Both private compositors export these hooks. Keep stock labwc usable.
extern bool lumen_tiled_surface(struct wlr_surface *) __attribute__((weak));
extern bool lumen_unified_header(struct wlr_surface *) __attribute__((weak));
extern int lumen_anim_corners(struct wlr_scene_node *, int *radius) __attribute__((weak));

// Labwc supplies the rounded title bar for ordinary decorated clients.
// Unified AppKit windows draw into the top corners themselves.
static int lumen_corners(struct wlr_scene_node *node, int width, int height) {
	if (node->type != WLR_SCENE_NODE_BUFFER || width < 48 || height < 48) {
		return 0;
	}
	struct wlr_scene_surface *surface = wlr_scene_surface_try_from_buffer(
		wlr_scene_buffer_from_node(node));
	struct wlr_xwayland_surface *x = surface ?
		wlr_xwayland_surface_try_from_wlr_surface(surface->surface) : NULL;
	if (!x) {
		struct wlr_xdg_toplevel *top = surface ?
			wlr_xdg_toplevel_try_from_wlr_surface(surface->surface) : NULL;
		if (!top || top->current.maximized || top->current.tiled || top->current.fullscreen) {
			return 0;
		}
		return lumen_unified_header && lumen_unified_header(surface->surface) ? 2 : 1;
	}
	if (x->override_redirect || x->fullscreen ||
			(lumen_tiled_surface && lumen_tiled_surface(surface->surface)) ||
			(x->maximized_vert && x->maximized_horz)) {
		return 0;
	}
	return x->role && !strcmp(x->role, "lumen-unified") ? 2 : 1;
}

// Clip with the state latched by the last buffer commit, unless a compositor
// transition is animating the window's corners between 0 and 12 logical pixels.
static int lumen_effective_corners(struct wlr_scene_node *node, int width, int height,
		int *out_radius) {
	if (node->type != WLR_SCENE_NODE_BUFFER || width < 48 || height < 48) {
		*out_radius = 0;
		return 0;
	}
	if (lumen_anim_corners) {
		int anim_r = 12;
		int anim_ends = lumen_anim_corners(node, &anim_r);
		if (anim_ends >= 0) {
			if (anim_r > 12) {
				anim_r = 12;
			}
			if (anim_ends == 0 || anim_r <= 0) {
				*out_radius = 0;
				return 0;
			}
			*out_radius = anim_r;
			return anim_ends;
		}
	}
	struct wlr_scene_buffer *buf = wlr_scene_buffer_from_node(node);
	if (!buf->lumen_ends) {
		*out_radius = 0;
		return 0;
	}
	*out_radius = buf->lumen_radius ? buf->lumen_radius : 12;
	return buf->lumen_ends;
}

struct lumen_arc_row {
	int start;
	int alpha[4];
};

// Coverage of a 12px quarter circle, in eighths. Each row records the
// first non-transparent pixel and the coverage of the transition pixels.
// The remaining pixels are opaque. Reflect the rows for the other corners.
static const struct lumen_arc_row arc12[12] = {
	{7, {1, 4, 6, 7}},
	{5, {1, 5}},
	{4, {3}},
	{3, {4}},
	{2, {3}},
	{1, {1}},
	{1, {5}},
	{0, {1}},
	{0, {4}},
	{0, {6}},
	{0, {7}},
	{0, {0}},
};

static struct lumen_arc_row lumen_arc_table[13][12];
static bool lumen_arc_ready;

static const struct lumen_arc_row *lumen_arc_rows(int radius) {
	if (!lumen_arc_ready) {
		for (int i = 0; i < 12; ++i) {
			lumen_arc_table[12][i] = arc12[i];
		}
		for (int r = 1; r <= 11; ++r) {
			double rr = (double)r * (double)r;
			for (int i = 0; i < r; ++i) {
				int start = 0;
				int k = 0;
				bool seen = false;
				for (int x = 0; x < r; ++x) {
					int hits = 0;
					for (int v = 0; v < 8; ++v) {
						double dy = (double)r - ((double)i + ((double)v + 0.5) / 8.0);
						for (int u = 0; u < 8; ++u) {
							double dx = (double)r - ((double)x + ((double)u + 0.5) / 8.0);
							if (dx * dx + dy * dy <= rr) {
								++hits;
							}
						}
					}
					int cov = (hits + 4) / 8;
					if (cov > 8) {
						cov = 8;
					}
					if (cov == 0 && !seen) {
						++start;
					} else if (cov == 8) {
						break;
					} else if (cov > 0) {
						seen = true;
						if (k < 4) {
							lumen_arc_table[r][i].alpha[k++] = cov;
						}
					}
				}
				lumen_arc_table[r][i].start = start;
			}
		}
		lumen_arc_ready = true;
	}
	if (radius < 1) {
		return NULL;
	}
	if (radius > 12) {
		radius = 12;
	}
	return lumen_arc_table[radius];
}

static void lumen_clip(pixman_region32_t *region, const struct wlr_box *box,
		int ends, int radius, bool opaque) {
	if (!ends || radius <= 0) {
		return;
	}
	const struct lumen_arc_row *rows = lumen_arc_rows(radius);
	if (!rows) {
		return;
	}
	pixman_region32_t cut;
	pixman_region32_init(&cut);
	for (int i = 0; i < radius; ++i) {
		int inset = rows[i].start;
		// Keep the layers below every partially covered pixel visible.
		for (int k = 0; opaque && k < 4 && rows[i].alpha[k]; ++k) {
			++inset;
		}
		for (int end = 0; inset && end < ends; ++end) {
			int y = box->y + (end ? i : box->height - 1 - i);
			pixman_region32_union_rect(&cut, &cut, box->x, y, inset, 1);
			pixman_region32_union_rect(&cut, &cut, box->x + box->width - inset, y, inset, 1);
		}
	}
	pixman_region32_subtract(region, region, &cut);
	pixman_region32_fini(&cut);
}

// Batch edge pixels of equal coverage, respecting damage and occlusion.
// The nested output is unrotated at 1x. Other modes keep region clipping.
static void lumen_edges(struct wlr_render_pass *pass, struct wlr_render_texture_options opts,
		pixman_region32_t *region, int ends, int radius) {
	if (!ends || radius <= 0) {
		return;
	}
	const struct lumen_arc_row *rows = lumen_arc_rows(radius);
	if (!rows) {
		return;
	}
	struct wlr_box box = opts.dst_box;
	pixman_region32_t edge[8];
	for (int i = 1; i < 8; ++i) {
		pixman_region32_init(&edge[i]);
	}
	for (int end = 0; end < ends; ++end) {
		for (int i = 0; i < radius; ++i) {
			int y = box.y + (end ? i : box.height - 1 - i);
			for (int k = 0; k < 4 && rows[i].alpha[k]; ++k) {
				int x = rows[i].start + k;
				pixman_region32_t *r = &edge[rows[i].alpha[k]];
				pixman_region32_union_rect(r, r, box.x + x, y, 1, 1);
				pixman_region32_union_rect(r, r, box.x + box.width - x - 1, y, 1, 1);
			}
		}
	}
	float opacity = *opts.alpha;
	opts.blend_mode = WLR_RENDER_BLEND_MODE_PREMULTIPLIED;
	for (int i = 1; i < 8; ++i) {
		pixman_region32_intersect(&edge[i], &edge[i], region);
		if (pixman_region32_not_empty(&edge[i])) {
			float alpha = opacity * i / 8.f;
			opts.alpha = &alpha;
			opts.clip = &edge[i];
			wlr_render_pass_add_texture(pass, &opts);
			pixman_region32_subtract(region, region, &edge[i]);
		}
		pixman_region32_fini(&edge[i]);
	}
}
