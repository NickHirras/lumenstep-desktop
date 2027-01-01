// SPDX-License-Identifier: GPL-2.0-only
/* Included by xdg.c. An app opens on the display where it was asked for, even
 * when it starts slowly and the pointer has moved to another one by then.
 *
 * The shell tells of a launch before it starts the app, with the activation
 * token that the app gets. Other programs ask for a token themselves. A new
 * window belongs to a launch when its process was started with that token, or,
 * for an app that already runs, when it has the app ID of the launch. */
#include <stdio.h>
#include <string.h>
#include <strings.h>
#include <time.h>
#include <unistd.h>

#define LAUNCHES 16
#define LAUNCH_WAIT_SECONDS 60
/* Some apps show a splash screen or a passing window before their own. */
#define LAUNCH_SETTLE_SECONDS 10
/* A command of the desktop menu runs a script that asks the shell. */
#define LAUNCH_MENU_SECONDS 3

static struct launch {
	char token[128];
	char output[64];
	char apps[192]; /* App IDs with a tab between them. */
	time_t ends;
	bool ours;  /* The shell made the token, and not wlroots. */
	bool shown;
} launches[LAUNCHES]; /* The newest is first. */

static struct {
	char output[64];
	time_t ends;
} launch_menu;

static time_t
launch_now(void)
{
	struct timespec now;
	clock_gettime(CLOCK_MONOTONIC, &now);
	return now.tv_sec;
}

static bool
launch_live(const struct launch *launch)
{
	return launch->token[0] && launch_now() < launch->ends;
}

static struct launch *
launch_find(const char *token)
{
	for (int i = 0; i < LAUNCHES; i++) {
		if (launch_live(&launches[i]) && !strcmp(launches[i].token, token)) {
			return &launches[i];
		}
	}
	return NULL;
}

static void
launch_forget(struct server *server, struct launch *launch)
{
	if (launch->ours) {
		/* wlroots keeps a token that it did not make until it is used. */
		wlr_xdg_activation_token_v1_destroy(
			wlr_xdg_activation_v1_find_token(server->xdg_activation, launch->token));
	}
	memset(launch, 0, sizeof(*launch));
}

static void
launch_add(struct server *server, const char *token, struct output *output,
		const char *apps, bool ours)
{
	if (!output || strlen(token) >= sizeof(launches[0].token)) {
		return;
	}
	for (int i = 0; i < LAUNCHES; i++) {
		if (i == LAUNCHES - 1 || !launch_live(&launches[i])) {
			launch_forget(server, &launches[i]);
		}
	}
	memmove(launches + 1, launches, sizeof(launches) - sizeof(launches[0]));
	struct launch *launch = &launches[0];
	*launch = (struct launch){ .ours = ours };
	snprintf(launch->token, sizeof(launch->token), "%s", token);
	snprintf(launch->output, sizeof(launch->output), "%s", output->wlr_output->name);
	snprintf(launch->apps, sizeof(launch->apps), "%s", apps);
	launch->ends = launch_now() + LAUNCH_WAIT_SECONDS;
}

/* A command of the desktop menu was chosen. The next launch is from there. */
void
lumen_launch_from_menu(struct server *server)
{
	struct output *output = output_nearest_to_cursor(server);
	if (output) {
		snprintf(launch_menu.output, sizeof(launch_menu.output), "%s",
			output->wlr_output->name);
		launch_menu.ends = launch_now() + LAUNCH_MENU_SECONDS;
	}
}

/* The shell's "launch_origin TOKEN OUTPUT APP\tAPP...". An output of "-" means
 * the one of the desktop menu just used, or else the one under the pointer. */
void
lumen_launch_origin(struct server *server, const char *args)
{
	char token[128], name[64];
	int offset = 0;
	if (sscanf(args, "%127s %63s %n", token, name, &offset) != 2 || !offset) {
		return;
	}
	struct launch *known = launch_find(token);
	if (known) {
		/* Another program asked for this token, and the shell opens the app
		 * for it. The token already has the display of that program. */
		snprintf(known->apps, sizeof(known->apps), "%s", args + offset);
		return;
	}
	struct output *output = NULL;
	if (strcmp(name, "-")) {
		output = output_from_name(server, name);
	} else if (launch_now() < launch_menu.ends) {
		output = output_from_name(server, launch_menu.output);
	}
	launch_menu.ends = 0;
	launch_add(server, token, output ? output : output_nearest_to_cursor(server),
		args + offset, true);
	/* A person asked for this app, so it may bring its window to the front. */
	struct wlr_xdg_activation_v1 *activation = server->xdg_activation;
	if (!launch_find(token) || wlr_xdg_activation_v1_find_token(activation, token)) {
		return;
	}
	struct wlr_xdg_activation_token_v1 *made =
		wlr_xdg_activation_v1_add_token(activation, token);
	if (made) {
		made->seat = server->seat.seat;
		wl_signal_emit_mutable(&activation->events.new_token, made);
		made->seat = NULL;
	}
}

static void
launch_token_created(struct server *server, struct wlr_xdg_activation_token_v1 *token)
{
	const char *name = wlr_xdg_activation_token_v1_get_name(token);
	if (launch_find(name)) {
		return;
	}
	struct output *output = NULL;
	struct wlr_xdg_surface *surface = token->surface
		? wlr_xdg_surface_try_from_wlr_surface(token->surface) : NULL;
	if (surface && surface->role == WLR_XDG_SURFACE_ROLE_TOPLEVEL && surface->data) {
		output = ((struct view *)surface->data)->output;
	}
	launch_add(server, name,
		output_is_usable(output) ? output : output_nearest_to_cursor(server), "", false);
}

/* The environment a process was started with, or NULL. */
static char *
launch_environment(pid_t pid, size_t *length)
{
	char path[64];
	snprintf(path, sizeof(path), "/proc/%d/environ", (int)pid);
	FILE *file = pid > 0 ? fopen(path, "re") : NULL;
	if (!file) {
		return NULL;
	}
	const size_t most = 256 * 1024;
	char *text = malloc(most + 1);
	*length = text ? fread(text, 1, most, file) : 0;
	fclose(file);
	if (text) {
		text[*length] = '\0';
	}
	return text;
}

static bool
launch_in_environment(const struct launch *launch, const char *text, size_t length)
{
	static const char *const names[] = { "XDG_ACTIVATION_TOKEN=", "DESKTOP_STARTUP_ID=" };
	for (const char *at = text; at && at < text + length; at += strlen(at) + 1) {
		for (size_t i = 0; i < ARRAY_SIZE(names); i++) {
			size_t n = strlen(names[i]);
			if (!strncmp(at, names[i], n) && !strcmp(at + n, launch->token)) {
				return true;
			}
		}
	}
	return false;
}

static bool
launch_has_app(const struct launch *launch, const char *app)
{
	size_t length = app ? strlen(app) : 0;
	for (const char *at = launch->apps; length && *at;) {
		size_t n = strcspn(at, "\t");
		if (n == length && !strncasecmp(at, app, n)) {
			return true;
		}
		at += n + (at[n] == '\t');
	}
	return false;
}

static struct launch *
launch_of_view(struct view *view)
{
	bool any = false;
	for (int i = 0; i < LAUNCHES; i++) {
		any |= launch_live(&launches[i]);
	}
	if (!any) {
		return NULL;
	}
	size_t length = 0;
	char *text = launch_environment(view->impl->get_pid ? view->impl->get_pid(view) : -1, &length);
	const char *app = view_get_string_prop(view, "app_id");
	struct launch *found = NULL;
	/* The newest wins, as an app can be asked for again on another display. */
	for (int i = 0; i < LAUNCHES && !found; i++) {
		if (launch_live(&launches[i]) && (launch_has_app(&launches[i], app)
				|| launch_in_environment(&launches[i], text, length))) {
			found = &launches[i];
		}
	}
	free(text);
	return found;
}

/* The display for a window that has not been shown yet. */
struct output *
lumen_launch_output(struct view *view)
{
	struct launch *launch = launch_of_view(view);
	struct output *output = launch ? output_from_name(view->server, launch->output) : NULL;
	return output ? output : output_nearest_to_cursor(view->server);
}

void
lumen_launch_shown(struct view *view)
{
	struct launch *launch = launch_of_view(view);
	if (launch && !launch->shown) {
		launch->shown = true;
		launch->ends = launch_now() + LAUNCH_SETTLE_SECONDS;
	}
}

static void
launch_place(struct view *view, struct launch *launch)
{
	struct output *output = launch ? output_from_name(view->server, launch->output) : NULL;
	if (view->been_mapped || !output || output == view->output) {
		return;
	}
	view_set_output(view, output);
	wlr_fractional_scale_v1_notify_scale(view->surface, output->wlr_output->scale);
}

/* The token of a launch came back with a window. */
static void
launch_activated(struct view *view, const char *token)
{
	struct launch *launch = launch_find(token);
	if (launch && view->been_mapped && !launch->shown) {
		/* The app brought a window that was open. None will follow. */
		launch->ends = 0;
	} else {
		launch_place(view, launch);
	}
}
