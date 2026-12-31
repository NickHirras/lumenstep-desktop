/* SPDX-License-Identifier: GPL-2.0-only */
/* Included in input/touch.c. The shell is the sole recognizer. Track the
 * handle's contact here so the live windows move in the same compositor
 * frame, without sending every motion through the shell service. */
static struct {
	struct server *server;
	struct wlr_layer_surface_v1 *layer;
	struct wl_listener unmap, destroy;
	double x, y;
	int32_t id;
} pull;

static void
pull_end(void)
{
	if (!pull.layer) return;
	wl_list_remove(&pull.unmap.link);
	wl_list_remove(&pull.destroy.link);
	lumen_tablet_present(pull.server, NULL, 0, 0);
	pull.layer = NULL;
}

static void
pull_gone(struct wl_listener *listener, void *data)
{
	pull_end();
}

static void
pull_begin(struct seat *seat, struct wlr_layer_surface_v1 *layer,
		struct wlr_touch_down_event *event, double x, double y)
{
	if (!layer || !layer->namespace || strcmp(layer->namespace, "lumenstep-tablet-navigation")
			|| wl_list_length(&seat->touch_points) != 1) return;
	pull.server = seat->server;
	pull.layer = layer;
	pull.id = event->touch_id;
	pull.x = x;
	pull.y = y;
	pull.unmap.notify = pull_gone;
	pull.destroy.notify = pull_gone;
	wl_signal_add(&layer->surface->events.unmap, &pull.unmap);
	wl_signal_add(&event->touch->base.events.destroy, &pull.destroy);
}

static void
pull_motion(struct seat *seat, int32_t id, double x, double y)
{
	if (!pull.layer || pull.id != id) return;
	if (seat->server->session_lock_manager->locked || !pull.layer->output ||
			seat->server->input_mode != LAB_INPUT_STATE_PASSTHROUGH ||
			lumen_overview_is_open()) {
		pull_end();
		return;
	}
	lumen_tablet_present(seat->server, pull.layer->output, x - pull.x, pull.y - y);
}
