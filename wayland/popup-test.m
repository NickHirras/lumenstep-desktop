// SPDX-License-Identifier: GPL-2.0-or-later
// A menu window is shown and hidden many times, and the compositor may take it
// away while it is up. Run the backend against a stand-in compositor and count
// what it still holds.
#import <AppKit/AppKit.h>
// Newer than the backend's own client header, and guarded, so it goes first.
#include "xdg-shell-server.h"
#import "wayland/WaylandServer.h"
#include <assert.h>
#include <objc/runtime.h>
#include <pthread.h>
#include <sys/socket.h>
#include <unistd.h>

@interface WaylandServer (PopupTest)
- (void)createPopupShell:(struct window *)child withParentShell:(struct window *)parent;
- (void)destroyWindowShell:(struct window *)window;
- (BOOL)windowSurfaceHasRole:(struct window *)window;
@end

static WaylandServer *testServer;
GSDisplayServer *GSCurrentServer(void) { return testServer; }
NSWindow *GSWindowWithNumber(NSInteger num) { (void)num; return nil; }

// The compositor, on a thread of its own so that a roundtrip gets its answer.
static pthread_mutex_t lock = PTHREAD_MUTEX_INITIALIZER;
static struct wl_display *server;
static struct wl_resource *popup;
static int surfaces, popups;
static BOOL ended;

static void gone(struct wl_client *c, struct wl_resource *r) { (void)c; wl_resource_destroy(r); }
static void surfaceGone(struct wl_resource *r) { (void)r; surfaces--; }
static void popupGone(struct wl_resource *r) { popups--; if (popup == r) popup = NULL; }
static void commit(struct wl_client *c, struct wl_resource *r) { (void)c; (void)r; }
static const struct wl_surface_interface surfaceCalls = { .destroy = gone, .commit = commit };
static void makeSurface(struct wl_client *c, struct wl_resource *r, uint32_t id) {
    (void)r;
    struct wl_resource *made = wl_resource_create(c, &wl_surface_interface, 1, id);
    wl_resource_set_implementation(made, &surfaceCalls, NULL, surfaceGone);
    surfaces++;
}
static const struct wl_compositor_interface compositorCalls = { .create_surface = makeSurface };

static void positionSize(struct wl_client *c, struct wl_resource *r, int32_t a, int32_t b) { (void)c; (void)r; (void)a; (void)b; }
static void positionRect(struct wl_client *c, struct wl_resource *r, int32_t x, int32_t y, int32_t w, int32_t h) {
    (void)c; (void)r; (void)x; (void)y; (void)w; (void)h;
}
static void positionEdge(struct wl_client *c, struct wl_resource *r, uint32_t e) { (void)c; (void)r; (void)e; }
static const struct xdg_positioner_interface positionerCalls = {
    .destroy = gone, .set_size = positionSize, .set_anchor_rect = positionRect, .set_anchor = positionEdge,
    .set_gravity = positionEdge, .set_constraint_adjustment = positionEdge, .set_offset = positionSize,
};
static const struct xdg_popup_interface popupCalls = { .destroy = gone };
static void makePopup(struct wl_client *c, struct wl_resource *r, uint32_t id, struct wl_resource *p, struct wl_resource *at) {
    (void)r; (void)p; (void)at;
    popup = wl_resource_create(c, &xdg_popup_interface, 1, id);
    wl_resource_set_implementation(popup, &popupCalls, NULL, popupGone);
    popups++;
}
static const struct xdg_surface_interface shellCalls = {
    .destroy = gone, .get_popup = makePopup, .set_window_geometry = positionRect, .ack_configure = positionEdge,
};
static void makePositioner(struct wl_client *c, struct wl_resource *r, uint32_t id) {
    (void)r;
    wl_resource_set_implementation(wl_resource_create(c, &xdg_positioner_interface, 1, id), &positionerCalls, NULL, NULL);
}
static void makeShell(struct wl_client *c, struct wl_resource *r, uint32_t id, struct wl_resource *s) {
    (void)r; (void)s;
    wl_resource_set_implementation(wl_resource_create(c, &xdg_surface_interface, 1, id), &shellCalls, NULL, NULL);
}
static const struct xdg_wm_base_interface baseCalls = {
    .destroy = gone, .create_positioner = makePositioner, .get_xdg_surface = makeShell,
};
static void bindCompositor(struct wl_client *c, void *d, uint32_t v, uint32_t id) {
    (void)d;
    wl_resource_set_implementation(wl_resource_create(c, &wl_compositor_interface, v, id), &compositorCalls, NULL, NULL);
}
static void bindBase(struct wl_client *c, void *d, uint32_t v, uint32_t id) {
    (void)d;
    wl_resource_set_implementation(wl_resource_create(c, &xdg_wm_base_interface, v, id), &baseCalls, NULL, NULL);
}
static void *compose(void *unused) {
    (void)unused;
    while (!ended) {
        pthread_mutex_lock(&lock);
        wl_event_loop_dispatch(wl_display_get_event_loop(server), 0);
        wl_display_flush_clients(server);
        pthread_mutex_unlock(&lock);
        usleep(200);
    }
    return NULL;
}

static void known(void *data, struct wl_registry *reg, uint32_t id, const char *name, uint32_t version) {
    (void)version;
    WaylandConfig *config = data;
    if (!strcmp(name, "wl_compositor")) config->compositor = wl_registry_bind(reg, id, &wl_compositor_interface, 1);
    if (!strcmp(name, "xdg_wm_base")) config->wm_base = wl_registry_bind(reg, id, &xdg_wm_base_interface, 1);
}
static void lost(void *data, struct wl_registry *reg, uint32_t id) { (void)data; (void)reg; (void)id; }
static const struct wl_registry_listener registry = { known, lost };

int main(void) {
    NSAutoreleasePool *pool = [NSAutoreleasePool new];
    int ends[2];
    assert(!socketpair(AF_UNIX, SOCK_STREAM | SOCK_CLOEXEC, 0, ends));
    server = wl_display_create();
    assert(wl_global_create(server, &wl_compositor_interface, 1, NULL, bindCompositor));
    assert(wl_global_create(server, &xdg_wm_base_interface, 1, NULL, bindBase));
    assert(wl_client_create(server, ends[0]));
    pthread_t thread;
    assert(!pthread_create(&thread, NULL, compose, NULL));

    static WaylandConfig config;
    config.display = wl_display_connect_to_fd(ends[1]);
    wl_list_init(&config.output_list);
    wl_list_init(&config.window_list);
    testServer = [WaylandServer alloc];
    Ivar iv = class_getInstanceVariable([WaylandServer class], "wlconfig");
    *(WaylandConfig **)((char *)testServer + ivar_getOffset(iv)) = &config;
    wl_registry_add_listener(wl_display_get_registry(config.display), &registry, &config);
    wl_display_roundtrip(config.display);
    assert(config.compositor && config.wm_base);

    // The parent only has to look like a window that is up.
    struct window parent = { .wlconfig = &config, .instance = testServer, .window_id = 1, .width = 400, .height = 300 };
    parent.toplevel = (struct xdg_toplevel *)&parent;
    struct window menu = { .wlconfig = &config, .instance = testServer, .window_id = 2, .width = 120, .height = 90 };

    for (int i = 0; i < 50; i++) {
        [testServer createPopupShell:&menu withParentShell:&parent];
        assert(menu.popup);
        [testServer destroyWindowShell:&menu];
    }
    wl_display_roundtrip(config.display);
    printf("after 50 openings the compositor holds %d surfaces\n", surfaces);
    assert(surfaces == 1 && popups == 0);

    // The parent closes: the compositor says the menu is done. Afterwards the
    // app orders the menu out, and later opens it again.
    [testServer createPopupShell:&menu withParentShell:&parent];
    config.pointer.focus = config.keyboard_focus = &menu;
    pthread_mutex_lock(&lock);
    assert(popup);
    xdg_popup_send_popup_done(popup);
    pthread_mutex_unlock(&lock);
    wl_display_roundtrip(config.display);
    wl_display_roundtrip(config.display);
    assert(!menu.popup && !menu.surface && ![testServer windowSurfaceHasRole:&menu]);
    assert(!config.pointer.focus && !config.keyboard_focus);
    [testServer destroyWindowShell:&menu];
    wl_display_roundtrip(config.display);
    assert(surfaces == 0 && popups == 0);
    [testServer createPopupShell:&menu withParentShell:&parent];
    assert(menu.popup && !menu.terminated);
    [testServer destroyWindowShell:&menu];
    assert(wl_display_roundtrip(config.display) >= 0 && !wl_display_get_error(config.display));

    ended = YES;
    pthread_join(thread, NULL);
    [pool drain];
    puts("Wayland menus let go of their surfaces and survive being dismissed");
    return 0;
}
