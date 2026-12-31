/* SPDX-License-Identifier: GPL-2.0-only */
/* Included by view.c. Only the outgoing frame is frozen. The new desktop,
 * focus, input and accessibility keep running normally beneath the reveal.
 * Use the output renderer throughout (GLES/Vulkan or Pixman), with no readback
 * and no scene nodes that could accept input or occlude frame callbacks. */
#include <wlr/render/pass.h>
#include <wlr/render/wlr_texture.h>
#include <wlr/util/region.h>
#include <wlr/util/transform.h>
#include "LumenMotion.h"

enum folio_effect {
	FOLIO_LIGHT, FOLIO_DISSOLVE, FOLIO_CURTAIN, FOLIO_DRIFT, FOLIO_IRIS, FOLIO_HORIZON
};

struct folio_frame {
	struct wlr_buffer *buffer;
	struct wlr_texture *texture;
	struct wl_event_source *deadline;
	int64_t start;
	bool waiting;
	enum folio_effect effect;
	double x, y;
};

void
folio_finish(struct output *output)
{
	struct folio_frame *frame = output->folio;
	if (!frame) return;
	output->folio = NULL;
	if (frame->deadline) wl_event_source_remove(frame->deadline);
	if (frame->texture) wlr_texture_destroy(frame->texture);
	if (frame->buffer) wlr_buffer_unlock(frame->buffer);
	free(frame);
}

/* The second pass changes the whole output, including areas where no
 * client has submitted damage. Repaint them on the final frame too. */
void
folio_schedule_frame(struct output *output)
{
	struct wlr_scene_output *scene = output->scene_output;
	struct wlr_output *out = output->wlr_output;
	if (!output->folio || output->folio->waiting || !scene) return;
	wlr_damage_ring_add_whole(&scene->damage_ring);
	pixman_region32_union_rect(&scene->pending_commit_damage,
		&scene->pending_commit_damage, 0, 0, out->width, out->height);
	wlr_output_schedule_frame(out);
}

static int
folio_expire(void *data)
{
	struct output *output = data;
	if (!output->folio) return 0;
	output->folio->waiting = false;
	folio_schedule_frame(output);
	folio_finish(output);
	return 0;
}

/* Give clients one window-focus interval to receive the appearance change
 * and commit their updated surfaces. During this interval paint only on
 * client damage. One timer starts all motion, then bounds snapshot lifetime
 * even if this output stops receiving frame callbacks. */
static int
folio_deadline(void *data)
{
	struct output *output = data;
	struct folio_frame *frame = output->folio;
	if (frame->waiting) {
		frame->waiting = false;
		double elapsed = (lumen_now_ns() - frame->start) / 1e6;
		int left = ceil(LMMotionWallpaperReveal.milliseconds - elapsed);
		if (left > 0 && wl_event_source_timer_update(frame->deadline, left) == 0) {
			folio_schedule_frame(output);
			return 0;
		}
	}
	return folio_expire(output);
}

void
folio_cancel(struct server *server)
{
	struct output *output;
	wl_list_for_each(output, &server->outputs, link) {
		if (output->folio) folio_expire(output);
	}
}

/* Only draw into a compositor buffer, never a direct-scanout client
 * buffer. Defer software cursors until after the reveal pass so they
 * track the pointer and never leave an imprint on the captured image. */
static bool
folio_scene(struct output *output, struct wlr_output_state *state)
{
	struct wlr_output *out = output->wlr_output;
	struct wl_list cursors;
	wl_list_init(&cursors);
	wl_list_insert_list(&cursors, &out->cursors);
	wl_list_init(&out->cursors);
	wlr_output_lock_attach_render(out, true);
	bool ok = wlr_scene_output_build_state(output->scene_output, state, NULL);
	wlr_output_lock_attach_render(out, false);
	wl_list_insert_list(&out->cursors, &cursors);
	return ok;
}

/* In display coordinates so the horizon and the opening of the iris are
 * correct on rotated and scaled outputs too. */
static void
folio_iris(pixman_region32_t *clip, double x, double y, int w, int h, double t)
{
	double radius = t * hypot(fmax(x, w - x), fmax(y, h - y));
	pixman_box32_t *rows = calloc(h, sizeof(*rows));
	if (!rows) return;
	int n = 0;
	for (int i = 0; i < h; ++i) {
		double dy = i + .5 - y;
		if (fabs(dy) >= radius) continue;
		double dx = sqrt(radius * radius - dy * dy);
		int left = round(fmax(0, x - dx)), right = round(fmin(w, x + dx));
		if (left < right) rows[n++] = (pixman_box32_t){left, i, right, i + 1};
	}
	pixman_region32_t opening;
	pixman_region32_init_rects(&opening, rows, n);
	pixman_region32_subtract(clip, clip, &opening);
	pixman_region32_fini(&opening);
	free(rows);
}

static void
folio_draw(struct output *output, struct wlr_render_pass *pass, double t)
{
	struct folio_frame *frame = output->folio;
	struct wlr_output *out = output->wlr_output;
	enum wl_output_transform inverse = wlr_output_transform_invert(out->transform);
	int w, h;
	wlr_output_transformed_resolution(out, &w, &h);
	struct wlr_box dest = {0, 0, w, h};
	pixman_region32_t clip;
	pixman_region32_init_rect(&clip, 0, 0, w, h);
	float alpha = 1;
	int edge = round(t * w);
	switch (frame->effect) {
	case FOLIO_LIGHT:
	case FOLIO_CURTAIN:
		pixman_region32_intersect_rect(&clip, &clip, edge, 0, w - edge, h);
		break;
	case FOLIO_HORIZON:
		pixman_region32_intersect_rect(&clip, &clip, 0, 0, w, round((1 - t) * h));
		break;
	case FOLIO_IRIS:
		folio_iris(&clip, frame->x, frame->y, w, h, t);
		break;
	case FOLIO_DRIFT:
		dest.x = -round(t * .035 * w);
		alpha = 1 - t;
		break;
	case FOLIO_DISSOLVE:
		alpha = 1 - t;
		break;
	}
	wlr_region_transform(&clip, &clip, inverse, w, h);
	wlr_box_transform(&dest, &dest, inverse, w, h);
	wlr_render_pass_add_texture(pass, &(struct wlr_render_texture_options){
		.texture = frame->texture, .clip = &clip, .dst_box = dest, .alpha = &alpha
	});
	pixman_region32_fini(&clip);

	if (frame->effect == FOLIO_LIGHT) {
		/* A narrow luminous leading edge with a longer warm afterglow. */
		int step = fmax(1, round(w / 300.0));
		for (int i = -30; i <= 8; ++i) {
			float a = .65 * 4 * t * (1 - t) * exp(i < 0 ? i / 8.0 : -i / 2.0);
			struct wlr_box bar = {edge + i * step, 0, step, h};
			wlr_box_transform(&bar, &bar, inverse, w, h);
			wlr_render_pass_add_rect(pass, &(struct wlr_render_rect_options){
				.box = bar, .color = {a, .91 * a, .69 * a, a}
			});
		}
	}
}

static bool
folio_render(struct output *output, struct wlr_output_state *state, bool capture)
{
	struct folio_frame *frame = output->folio;
	if (!frame) {
		return capture ? folio_scene(output, state)
			: wlr_scene_output_build_state(output->scene_output, state, NULL);
	}
	double elapsed = (lumen_now_ns() - frame->start) /
		(LMMotionWallpaperReveal.milliseconds * 1e6);
	if (elapsed >= 1 || lumen_reduced_motion() ||
			output->server->session_lock_manager->locked) {
		/* A preference change during the lead-in may arrive on only
		 * partial client damage. Invalidate the entire outgoing picture. */
		folio_expire(output);
		return capture ? folio_scene(output, state)
			: wlr_scene_output_build_state(output->scene_output, state, NULL);
	}
	if (!folio_scene(output, state)) return false;
	if (!state->buffer) return true;

	struct wlr_output *out = output->wlr_output;
	struct wlr_render_pass *pass = wlr_renderer_begin_buffer_pass(
		out->renderer, state->buffer, NULL);
	if (!pass) {
		folio_expire(output);
		return true;
	}
	folio_draw(output, pass, LMMotionProgress(LMMotionWallpaperReveal, elapsed));
	if (!capture) {
		wlr_output_add_software_cursors_to_render_pass(out, pass, NULL);
	}
	if (!wlr_render_pass_submit(pass)) {
		folio_expire(output);
		return false;
	}
	return true;
}

bool
folio_build_frame(struct output *output, struct wlr_output_state *state)
{
	return folio_render(output, state, false);
}

void
folio_reveal(struct server *server, const char *args)
{
	static const char *names[] = {
		"light", "dissolve", "curtain", "drift", "iris", "horizon"
	};
	char name[16];
	int offset = 0;
	if (sscanf(args, "%15s %n", name, &offset) != 1) return;
	if (strcmp(name, "off") == 0) {
		folio_cancel(server);
		return;
	}
	size_t effect = 0;
	while (effect < ARRAY_SIZE(names) && strcmp(names[effect], name)) ++effect;
	if (effect == ARRAY_SIZE(names) || server->session_lock_manager->locked ||
			lumen_reduced_motion()) return;

	double x = server->seat.cursor->x, y = server->seat.cursor->y;
	int px, py;
	if (sscanf(args + offset, "local %8d %8d", &px, &py) == 2) {
		if (server->active_view) {
			x = (double)server->active_view->current.x + px;
			y = (double)server->active_view->current.y + py;
		}
	} else if (sscanf(args + offset, "%8d %8d", &px, &py) == 2) {
		x = px;
		y = py;
	}
	struct output *output;
	int64_t start = lumen_now_ns() + LMMotionWindowFocus.milliseconds * 1e6;
	wl_list_for_each(output, &server->outputs, link) {
		if (!output_is_usable(output) || !output->scene_output) continue;
		struct wlr_output *out = output->wlr_output;
		struct folio_frame *frame = calloc(1, sizeof(*frame));
		if (!frame) continue;
		/* A second switch starts at the current presentation, including
		 * any partially revealed windows. Keep at most one frame afterward. */
		struct wlr_output_state state;
		wlr_output_state_init(&state);
		wlr_damage_ring_add_whole(&output->scene_output->damage_ring);
		bool ok = folio_render(output, &state, true);
		folio_finish(output);
		output->folio = frame;
		folio_schedule_frame(output);
		if (ok && state.buffer) {
			frame->texture = wlr_texture_from_buffer(out->renderer, state.buffer);
			frame->buffer = wlr_buffer_lock(state.buffer);
		}
		wlr_output_state_finish(&state);
		frame->waiting = true;
		frame->start = start;
		frame->effect = effect;
		frame->x = (x - output->scene_output->x) * out->scale;
		frame->y = (y - output->scene_output->y) * out->scale;
		frame->deadline = wl_event_loop_add_timer(server->wl_event_loop, folio_deadline, output);
		int lead = fmax(1, ceil((start - lumen_now_ns()) / 1e6));
		if (!frame->texture || !frame->deadline ||
				wl_event_source_timer_update(frame->deadline, lead) < 0) {
			folio_finish(output);
		}
	}
}
