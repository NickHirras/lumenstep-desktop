// SPDX-License-Identifier: GPL-2.0-or-later
// Included in wlr_seat.c for the single-seat nested LumenStep compositor.
#include <limits.h>
#include <stdio.h>
#include <unistd.h>
#include <wlr/types/wlr_xdg_shell.h>
#include <wlr/xwayland.h>
#include "appmenu-server.h"
#include "gtk-server.h"
#include "appmenu-code.c"
#include "gtk-code.c"

struct lumen_menu {
	struct wl_list link;
	struct wl_listener destroy;
	struct wlr_surface *surface;
	char *fields[6]; // kind, bus, menubar, application menu, app and window actions
};

static struct {
	struct wlr_seat *seat;
	char snapshot[PATH_MAX];
	struct wl_listener focus, destroy;
	struct wl_list menus;
	struct wl_global *kde, *gtk;
} lumen;

static void lumen_field(FILE *file, const char *value) {
	if (value) fputs(value, file);
	fputc(0, file);
}

// Publish a complete snapshot, including focus changes to clients without menus.
// The private runtime directory belongs to this disposable session.
static void lumen_publish(void) {
	if (!lumen.seat) return;
	struct wlr_surface *surface = lumen.seat->keyboard_state.focused_surface;
	if (surface) surface = wlr_surface_get_root_surface(surface);
	if (surface && wlr_xdg_popup_try_from_wlr_surface(surface)) return;
	char tmp[PATH_MAX + 8];
	snprintf(tmp, sizeof(tmp), "%s.XXXXXX", lumen.snapshot);
	int fd = mkstemp(tmp);
	if (fd < 0) return;
	FILE *file = fdopen(fd, "w");
	if (!file) {
		close(fd);
		unlink(tmp);
		return;
	}
	if (surface && wlr_xwayland_surface_try_from_wlr_surface(surface)) {
		lumen_field(file, "x11");
	} else if (surface) {
		struct wlr_xdg_toplevel *top = wlr_xdg_toplevel_try_from_wlr_surface(surface);
		if (top) {
			pid_t pid;
			wl_client_get_credentials(wl_resource_get_client(surface->resource), &pid, NULL, NULL);
			fprintf(file, "wl-%d-%u%c", pid, wl_resource_get_id(surface->resource), 0);
			lumen_field(file, top->app_id);
			struct lumen_menu *menu;
			wl_list_for_each(menu, &lumen.menus, link) {
				if (menu->surface != surface || !menu->fields[0]) continue;
				for (size_t i = 0; i < 6; i++) lumen_field(file, menu->fields[i]);
				break;
			}
		}
	}
	int failed = ferror(file);
	if (fclose(file) || failed || rename(tmp, lumen.snapshot)) unlink(tmp);
}

static void lumen_focus(struct wl_listener *listener, void *data) {
	lumen_publish();
}

static void lumen_detach(struct wl_listener *listener, void *data) {
	struct lumen_menu *menu = wl_container_of(listener, menu, destroy);
	wl_list_remove(&menu->destroy.link);
	wl_list_remove(&menu->link);
	menu->surface = NULL;
}

static void lumen_free(struct wl_resource *resource) {
	struct lumen_menu *menu = wl_resource_get_user_data(resource);
	if (menu->surface) {
		bool active = lumen.seat && lumen.seat->keyboard_state.focused_surface == menu->surface;
		lumen_detach(&menu->destroy, NULL);
		if (active) lumen_publish();
	}
	for (size_t i = 0; i < 6; i++) free(menu->fields[i]);
	free(menu);
}

static void lumen_set(struct wl_resource *resource, const char **fields) {
	struct lumen_menu *menu = wl_resource_get_user_data(resource);
	if (!menu->surface) return;
	for (size_t i = 0; i < 6; i++) {
		free(menu->fields[i]);
		menu->fields[i] = fields[i] ? strdup(fields[i]) : NULL;
	}
	wl_list_remove(&menu->link);
	wl_list_insert(&lumen.menus, &menu->link);
	if (lumen.seat && lumen.seat->keyboard_state.focused_surface == menu->surface)
		lumen_publish();
}

static void lumen_address(struct wl_client *client, struct wl_resource *res,
		const char *bus, const char *path) {
	lumen_set(res, (const char *[6]){"DBusMenu", bus, path});
}

static void lumen_properties(struct wl_client *client, struct wl_resource *res,
		const char *id, const char *menu, const char *bar, const char *window,
		const char *app, const char *bus) {
	lumen_set(res, (const char *[6]){"GMenu", bus, bar, menu, app, window});
}

static void lumen_release(struct wl_client *client, struct wl_resource *res) {
	wl_resource_destroy(res);
}

// GTK shell v1 has additional advisory requests. Labwc handles window policy.
static void lumen_modal(struct wl_client *c, struct wl_resource *r) {}
static void lumen_present(struct wl_client *c, struct wl_resource *r, uint32_t t) {}
static void lumen_startup(struct wl_client *c, struct wl_resource *r, const char *id) {}
static void lumen_bell(struct wl_client *c, struct wl_resource *r, struct wl_resource *s) {}

static void lumen_create(struct wl_client *client, struct wl_resource *manager,
		uint32_t id, struct wl_resource *surface) {
	static const struct org_kde_kwin_appmenu_interface kde_impl = {
		.set_address = lumen_address, .release = lumen_release,
	};
	static const struct gtk_surface1_interface gtk_impl = {
		.set_dbus_properties = lumen_properties, .set_modal = lumen_modal,
		.unset_modal = lumen_modal, .present = lumen_present,
	};
	bool kde = wl_resource_get_user_data(manager) == &lumen.kde;
	struct lumen_menu *menu = calloc(1, sizeof(*menu));
	if (!menu) return wl_client_post_no_memory(client);
	struct wl_resource *res = wl_resource_create(client,
		kde ? &org_kde_kwin_appmenu_interface : &gtk_surface1_interface,
		wl_resource_get_version(manager), id);
	if (!res) {
		free(menu);
		return wl_client_post_no_memory(client);
	}
	menu->surface = wlr_surface_from_resource(surface);
	menu->destroy.notify = lumen_detach;
	wl_signal_add(&menu->surface->events.destroy, &menu->destroy);
	wl_list_insert(&lumen.menus, &menu->link);
	wl_resource_set_implementation(res, kde ? (const void *)&kde_impl : (const void *)&gtk_impl,
		menu, lumen_free);
}

static void lumen_bind(struct wl_client *client, void *data, uint32_t version, uint32_t id) {
	static const struct org_kde_kwin_appmenu_manager_interface kde_impl = {
		.create = lumen_create, .release = lumen_release,
	};
	static const struct gtk_shell1_interface gtk_impl = {
		.get_gtk_surface = lumen_create, .set_startup_id = lumen_startup, .system_bell = lumen_bell,
	};
	bool kde = data == &lumen.kde;
	struct wl_resource *res = wl_resource_create(client,
		kde ? &org_kde_kwin_appmenu_manager_interface : &gtk_shell1_interface, version, id);
	if (!res) return wl_client_post_no_memory(client);
	wl_resource_set_implementation(res, kde ? (const void *)&kde_impl : (const void *)&gtk_impl,
		data, NULL);
	if (!kde) gtk_shell1_send_capabilities(res, GTK_SHELL1_CAPABILITY_GLOBAL_MENU_BAR);
}

static void lumen_finish(struct wl_listener *listener, void *data) {
	wl_list_remove(&lumen.focus.link);
	wl_list_remove(&lumen.destroy.link);
	if (lumen.kde) wl_global_destroy(lumen.kde);
	if (lumen.gtk) wl_global_destroy(lumen.gtk);
	lumen.seat = NULL;
	unlink(lumen.snapshot);
}

static void lumen_init(struct wlr_seat *seat, struct wl_display *display) {
	if (lumen.seat || !getenv("LUMEN_SESSION")) return;
	const char *runtime = getenv("XDG_RUNTIME_DIR");
	if (!runtime || snprintf(lumen.snapshot, PATH_MAX, "%s/lumen-active", runtime) >= PATH_MAX)
		return;
	lumen.seat = seat;
	wl_list_init(&lumen.menus);
	lumen.focus.notify = lumen_focus;
	lumen.destroy.notify = lumen_finish;
	wl_signal_add(&seat->keyboard_state.events.focus_change, &lumen.focus);
	wl_signal_add(&seat->events.destroy, &lumen.destroy);
	lumen.kde = wl_global_create(display, &org_kde_kwin_appmenu_manager_interface, 2, &lumen.kde, lumen_bind);
	lumen.gtk = wl_global_create(display, &gtk_shell1_interface, 1, &lumen.gtk, lumen_bind);
}
