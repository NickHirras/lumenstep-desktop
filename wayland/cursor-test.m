// SPDX-License-Identifier: GPL-2.0-or-later
// Verify wl_pointer.set_cursor always uses the latest wl_pointer.enter serial
// (never keyboard or button serials), a pointer hidden until it moves stays
// hidden on enter, and mouseLocationOnScreen:window: tracks the live NSWindow frame origin after configure events.
#import <AppKit/AppKit.h>
#import "wayland/WaylandServer.h"
#include <assert.h>
#include <linux/input-event-codes.h>
#include <objc/runtime.h>
#include <sys/socket.h>
#include <unistd.h>
#include <wayland-client-protocol.h>
#include <wayland-cursor.h>
#include <wayland-server-core.h>
#include <wayland-server-protocol.h>

extern const struct wl_seat_listener seat_listener;
extern const struct wl_pointer_listener pointer_listener;
extern const struct wl_keyboard_listener keyboard_listener;

@interface WaylandServer (CursorTestOps)
- (void)setcursor:(void *)cid;
- (void)hidecursor;
- (NSPoint)mouseLocationOnScreen:(int)aScreen window:(int *)win;
@end

static int setCursorCalls;
static uint32_t lastCursorSerial;
static struct wl_resource *lastCursorSurface;
static struct wl_resource *serverSeat;
static struct wl_resource *serverCompositor;
static struct wl_resource *serverShm;

static void noop_destroy(struct wl_client *c, struct wl_resource *r) { wl_resource_destroy(r); }

static void srv_set_cursor(struct wl_client *c, struct wl_resource *r, uint32_t serial,
                           struct wl_resource *surface, int32_t hx, int32_t hy) {
    (void)c; (void)r; (void)hx; (void)hy;
    setCursorCalls++;
    lastCursorSerial = serial;
    lastCursorSurface = surface;
}
static const struct wl_pointer_interface pointerIface = {
    .set_cursor = srv_set_cursor,
    .release = noop_destroy,
};
static const struct wl_keyboard_interface keyboardIface = {
    .release = noop_destroy,
};
static void seat_get_pointer(struct wl_client *c, struct wl_resource *r, uint32_t id) {
    (void)r;
    wl_resource_set_implementation(wl_resource_create(c, &wl_pointer_interface, 5, id),
                                   &pointerIface, NULL, NULL);
}
static void seat_get_keyboard(struct wl_client *c, struct wl_resource *r, uint32_t id) {
    (void)r;
    wl_resource_set_implementation(wl_resource_create(c, &wl_keyboard_interface, 5, id),
                                   &keyboardIface, NULL, NULL);
}
static void seat_get_touch(struct wl_client *c, struct wl_resource *r, uint32_t id) {
    (void)c; (void)r; (void)id;
    assert(0);
}
static const struct wl_seat_interface seatIface = {
    .get_pointer = seat_get_pointer,
    .get_keyboard = seat_get_keyboard,
    .get_touch = seat_get_touch,
    .release = noop_destroy,
};
static void bindSeat(struct wl_client *c, void *d, uint32_t v, uint32_t id) {
    (void)d;
    serverSeat = wl_resource_create(c, &wl_seat_interface, v, id);
    wl_resource_set_implementation(serverSeat, &seatIface, NULL, NULL);
}

static void surf_attach(struct wl_client *c, struct wl_resource *r, struct wl_resource *b, int32_t x, int32_t y) {
    (void)c; (void)r; (void)b; (void)x; (void)y;
}
static void surf_damage(struct wl_client *c, struct wl_resource *r, int32_t x, int32_t y, int32_t w, int32_t h) {
    (void)c; (void)r; (void)x; (void)y; (void)w; (void)h;
}
static void surf_frame(struct wl_client *c, struct wl_resource *r, uint32_t cb) { (void)c; (void)r; (void)cb; }
static void surf_opaque(struct wl_client *c, struct wl_resource *r, struct wl_resource *reg) { (void)c; (void)r; (void)reg; }
static void surf_input(struct wl_client *c, struct wl_resource *r, struct wl_resource *reg) { (void)c; (void)r; (void)reg; }
static void surf_commit(struct wl_client *c, struct wl_resource *r) { (void)c; (void)r; }
static void surf_transform(struct wl_client *c, struct wl_resource *r, int32_t t) { (void)c; (void)r; (void)t; }
static void surf_scale(struct wl_client *c, struct wl_resource *r, int32_t s) { (void)c; (void)r; (void)s; }
static const struct wl_surface_interface surfaceIface = {
    .destroy = noop_destroy,
    .attach = surf_attach,
    .damage = surf_damage,
    .frame = surf_frame,
    .set_opaque_region = surf_opaque,
    .set_input_region = surf_input,
    .commit = surf_commit,
    .set_buffer_transform = surf_transform,
    .set_buffer_scale = surf_scale,
};
static void comp_create_surface(struct wl_client *c, struct wl_resource *r, uint32_t id) {
    (void)r;
    wl_resource_set_implementation(wl_resource_create(c, &wl_surface_interface, 3, id),
                                   &surfaceIface, NULL, NULL);
}
static void comp_create_region(struct wl_client *c, struct wl_resource *r, uint32_t id) {
    (void)c; (void)r; (void)id;
    assert(0);
}
static const struct wl_compositor_interface compIface = {
    .create_surface = comp_create_surface,
    .create_region = comp_create_region,
};
static void bindCompositor(struct wl_client *c, void *d, uint32_t v, uint32_t id) {
    (void)d;
    serverCompositor = wl_resource_create(c, &wl_compositor_interface, v < 3 ? v : 3, id);
    wl_resource_set_implementation(serverCompositor, &compIface, NULL, NULL);
}

static const struct wl_buffer_interface bufferIface = { .destroy = noop_destroy };
static void pool_create_buffer(struct wl_client *c, struct wl_resource *r, uint32_t id,
                               int32_t off, int32_t w, int32_t h, int32_t stride, uint32_t fmt) {
    (void)r; (void)off; (void)w; (void)h; (void)stride; (void)fmt;
    wl_resource_set_implementation(wl_resource_create(c, &wl_buffer_interface, 1, id),
                                   &bufferIface, NULL, NULL);
}
static void pool_resize(struct wl_client *c, struct wl_resource *r, int32_t s) { (void)c; (void)r; (void)s; }
static const struct wl_shm_pool_interface poolIface = {
    .create_buffer = pool_create_buffer,
    .destroy = noop_destroy,
    .resize = pool_resize,
};
static void shm_create_pool(struct wl_client *c, struct wl_resource *r, uint32_t id, int32_t fd, int32_t s) {
    (void)r; (void)s;
    close(fd);
    wl_resource_set_implementation(wl_resource_create(c, &wl_shm_pool_interface, 1, id),
                                   &poolIface, NULL, NULL);
}
static const struct wl_shm_interface shmIface = { .create_pool = shm_create_pool };
static void bindShm(struct wl_client *c, void *d, uint32_t v, uint32_t id) {
    (void)d; (void)v;
    serverShm = wl_resource_create(c, &wl_shm_interface, 1, id);
    wl_resource_set_implementation(serverShm, &shmIface, NULL, NULL);
}

static void reg_global(void *data, struct wl_registry *reg, uint32_t id, const char *name, uint32_t version) {
    WaylandConfig *cfg = data;
    if (!strcmp(name, "wl_seat")) {
        cfg->seat = wl_registry_bind(reg, id, &wl_seat_interface, version < 5 ? version : 5);
        wl_seat_add_listener(cfg->seat, &seat_listener, cfg);
    } else if (!strcmp(name, "wl_compositor")) {
        cfg->compositor = wl_registry_bind(reg, id, &wl_compositor_interface, version < 3 ? version : 3);
    } else if (!strcmp(name, "wl_shm")) {
        cfg->shm = wl_registry_bind(reg, id, &wl_shm_interface, 1);
    }
}
static void reg_remove(void *data, struct wl_registry *reg, uint32_t id) { (void)data; (void)reg; (void)id; }
static const struct wl_registry_listener regListener = { reg_global, reg_remove };

@interface FakeNSWindow : NSObject {
    NSRect _frame;
}
- (NSRect)frame;
- (void)setFrame:(NSRect)frame;
@end
@implementation FakeNSWindow
- (NSRect)frame { return _frame; }
- (void)setFrame:(NSRect)frame { _frame = frame; }
@end

static FakeNSWindow *fakeWin;
static WaylandServer *testServer;

@interface CursorTestServer : WaylandServer
@end
@implementation CursorTestServer
- (void)initializeMouseIfRequired {}
- (void)postEvent:(NSEvent *)event atStart:(BOOL)flag { (void)event; (void)flag; }
@end

GSDisplayServer *GSCurrentServer(void) { return testServer; }
NSWindow *GSWindowWithNumber(NSInteger num) { return num == 7 ? (NSWindow *)fakeWin : nil; }

static struct wl_display *server;
static void serve(WaylandConfig *cfg) {
    wl_display_flush(cfg->display);
    wl_event_loop_dispatch(wl_display_get_event_loop(server), 0);
    wl_display_flush_clients(server);
}

int main(void) {
    NSAutoreleasePool *pool = [NSAutoreleasePool new];
    int ends[2];
    assert(!socketpair(AF_UNIX, SOCK_STREAM | SOCK_CLOEXEC, 0, ends));
    server = wl_display_create();
    assert(wl_global_create(server, &wl_seat_interface, 5, NULL, bindSeat));
    assert(wl_global_create(server, &wl_compositor_interface, 3, NULL, bindCompositor));
    assert(wl_global_create(server, &wl_shm_interface, 1, NULL, bindShm));
    assert(wl_client_create(server, ends[0]));

    WaylandConfig cfg = { .display = wl_display_connect_to_fd(ends[1]), .seat_version = 5 };
    wl_list_init(&cfg.output_list);
    struct output out = { .server_output_id = 0, .width = 1600, .height = 1000 };
    wl_list_insert(&cfg.output_list, &out.link);

    testServer = [CursorTestServer alloc];
    Ivar iv = class_getInstanceVariable([WaylandServer class], "wlconfig");
    assert(iv);
    *(WaylandConfig **)((char *)testServer + ivar_getOffset(iv)) = &cfg;

    wl_registry_add_listener(wl_display_get_registry(cfg.display), &regListener, &cfg);
    serve(&cfg);
    assert(wl_display_dispatch(cfg.display) >= 0);
    serve(&cfg);
    assert(serverSeat && cfg.compositor && cfg.shm);

    wl_resource_post_event(serverSeat, 0, WL_SEAT_CAPABILITY_POINTER | WL_SEAT_CAPABILITY_KEYBOARD);
    wl_display_flush_clients(server);
    assert(wl_display_dispatch(cfg.display) >= 0);
    serve(&cfg);
    assert(cfg.pointer.wlpointer && cfg.keyboard);

    cfg.cursor_surface = wl_compositor_create_surface(cfg.compositor);
    struct wl_surface *winSurface = wl_compositor_create_surface(cfg.compositor);
    struct window win = { .wlconfig = &cfg, .window_id = 7, .pos_x = 320, .pos_y = 165, .width = 960, .height = 670, .surface = winSurface, .output = &out };
    wl_surface_set_user_data(winSurface, &win);

    char tmpTemplate[] = "/tmp/cursor-test-XXXXXX";
    int shmfd = mkstemp(tmpTemplate);
    assert(shmfd >= 0);
    unlink(tmpTemplate);
    assert(ftruncate(shmfd, 4) == 0);
    struct wl_shm_pool *shmPool = wl_shm_create_pool(cfg.shm, shmfd, 4);
    struct wl_buffer *buf = wl_shm_pool_create_buffer(shmPool, 0, 1, 1, 4, WL_SHM_FORMAT_ARGB8888);
    close(shmfd);
    struct wl_cursor_image img = { .width = 1, .height = 1, .hotspot_x = 11, .hotspot_y = 12 };
    struct wl_cursor wlcur = { .image_count = 1, .name = "xterm" };
    struct cursor cur = { .cursor = &wlcur, .image = &img, .buffer = buf };

    // Before pointer enter, setcursor:/hidecursor must not send wl_pointer.set_cursor.
    [testServer setcursor:&cur];
    [testServer hidecursor];
    serve(&cfg);
    assert(setCursorCalls == 0);

    // Enter with serial 42; then overwrite event_serial via keyboard (99) and pointer button (100, 101).
    pointer_listener.enter(&cfg, cfg.pointer.wlpointer, 42, winSurface,
                           wl_fixed_from_int(120), wl_fixed_from_int(80));
    serve(&cfg);
    assert(setCursorCalls == 1 && lastCursorSerial == 42 && lastCursorSurface != NULL);

    keyboard_listener.key(&cfg, cfg.keyboard, 99, 10, KEY_A, WL_KEYBOARD_KEY_STATE_PRESSED);
    pointer_listener.button(&cfg, cfg.pointer.wlpointer, 100, 11, BTN_LEFT, WL_POINTER_BUTTON_STATE_PRESSED);
    pointer_listener.button(&cfg, cfg.pointer.wlpointer, 101, 12, BTN_LEFT, WL_POINTER_BUTTON_STATE_RELEASED);
    assert(cfg.event_serial == 101 && cfg.pointer.enter_serial == 42);

    [testServer setcursor:&cur];
    serve(&cfg);
    assert(setCursorCalls == 2 && lastCursorSerial == 42 && lastCursorSurface != NULL);

    [testServer hidecursor];
    serve(&cfg);
    assert(setCursorCalls == 3 && lastCursorSerial == 42 && lastCursorSurface == NULL);

    // A pointer hidden until it moves stays hidden when a surface above it goes away.
    for (int hidden = 1; hidden >= 0; hidden--) {
        uint32_t serial = 102 + 2 * (1 - hidden);
        [NSCursor setHiddenUntilMouseMoves:hidden];
        pointer_listener.leave(&cfg, cfg.pointer.wlpointer, serial, winSurface);
        pointer_listener.enter(&cfg, cfg.pointer.wlpointer, serial + 1, winSurface,
                               wl_fixed_from_int(120), wl_fixed_from_int(80));
        serve(&cfg);
        assert(lastCursorSerial == serial + 1 && (lastCursorSurface == NULL) == hidden);
    }

    // Configure resets NSWindow->_frame.origin to (0, 0) while struct window retains stale pos_x/pos_y.
    fakeWin = [FakeNSWindow new];
    fakeWin.frame = NSMakeRect(0, 0, 960, 670);
    int winID = -1;
    NSPoint loc = [testServer mouseLocationOnScreen:0 window:&winID];
    assert(winID == 7 && loc.x == 120.0 && loc.y == 670.0 - 80.0);

    // After pointer leave, enter_serial clears and mouseLocationOnScreen: returns (-1, -1).
    pointer_listener.leave(&cfg, cfg.pointer.wlpointer, 200, winSurface);
    assert(cfg.pointer.focus == NULL && cfg.pointer.enter_serial == 0);
    winID = 99;
    loc = [testServer mouseLocationOnScreen:0 window:&winID];
    assert(winID == 0 && loc.x == -1.0 && loc.y == -1.0);
    setCursorCalls = 0;
    [testServer setcursor:&cur];
    [testServer hidecursor];
    serve(&cfg);
    assert(setCursorCalls == 0);

    [fakeWin release];
    [pool drain];
    puts("Wayland cursor enter serial and window-relative mouse location passed");
    return 0;
}
