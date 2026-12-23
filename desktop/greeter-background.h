/* SPDX-License-Identifier: GPL-2.0-only */
/* Included by labwc's output.c. The login compositor owns Dusk from the
 * initial modeset until the greeter exits. No second wallpaper client. */
#include <math.h>
#include <wlr/render/pass.h>
#include <wlr/render/wlr_texture.h>

static struct wlr_fbox
greeter_crop(struct wlr_buffer *image, int width, int height)
{
	double scale = fmax((double)width / image->width, (double)height / image->height);
	double w = width / scale, h = height / scale;
	return (struct wlr_fbox) {
		.x = (image->width - w) / 2, .y = (image->height - h) / 2,
		.width = w, .height = h,
	};
}

/* wlroots otherwise attaches an empty buffer when enabling the output.
 * Prepare a separate state so a rendering failure leaves labwc's normal
 * mode selection and commit untouched. */
static bool
greeter_first_frame(struct output *output)
{
	struct wlr_buffer *image = output->server->greeter_image;
	/* A virtual output or a failed mode test can leave a NULL mode. */
	if (!image || !output->pending.mode) {
		return false;
	}
	struct wlr_texture *texture = wlr_texture_from_buffer(output->server->renderer, image);
	if (!texture) {
		return false;
	}
	bool committed = false;
	struct wlr_output_state state;
	wlr_output_state_init(&state);
	if (wlr_output_state_copy(&state, &output->pending)) {
		struct wlr_render_pass *pass = wlr_output_begin_render_pass(
			output->wlr_output, &state, NULL, NULL);
		if (pass) {
			int w = state.buffer->width, h = state.buffer->height;
			wlr_render_pass_add_texture(pass, &(struct wlr_render_texture_options) {
				.texture = texture,
				.src_box = greeter_crop(image, w, h),
				.dst_box = { .width = w, .height = h },
				.blend_mode = WLR_RENDER_BLEND_MODE_NONE,
			});
			if (wlr_render_pass_submit(pass)) {
				committed = wlr_output_commit_state(output->wlr_output, &state);
			}
		}
	}
	wlr_output_state_finish(&state);
	wlr_texture_destroy(texture);
	if (committed) {
		wlr_output_state_finish(&output->pending);
		wlr_output_state_init(&output->pending);
	}
	return committed;
}

static void
greeter_layout(struct output *output)
{
	struct server *server = output->server;
	if (!server->greeter_image) {
		return;
	}
	struct wlr_box box;
	wlr_output_layout_get_box(server->output_layout, output->wlr_output, &box);
	if (wlr_box_empty(&box)) {
		if (output->greeter_bg) {
			wlr_scene_node_destroy(&output->greeter_bg->node);
			output->greeter_bg = NULL;
		}
		return;
	}
	if (!output->greeter_bg) {
		output->greeter_bg = wlr_scene_buffer_create(
			&server->scene->tree, server->greeter_image);
		if (!output->greeter_bg) {
			return;
		}
		wlr_scene_node_lower_to_bottom(&output->greeter_bg->node);
	}
	struct wlr_fbox crop = greeter_crop(server->greeter_image, box.width, box.height);
	wlr_scene_buffer_set_source_box(output->greeter_bg, &crop);
	wlr_scene_buffer_set_dest_size(output->greeter_bg, box.width, box.height);
	wlr_scene_node_set_position(&output->greeter_bg->node, box.x, box.y);
}
