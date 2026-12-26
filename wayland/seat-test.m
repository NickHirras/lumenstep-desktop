// SPDX-License-Identifier: GPL-2.0-or-later
// Exercise the compiled backend's seat listener against a seat in this process.
// A dock, a KVM switch or a Bluetooth keyboard can take the last keyboard away
// and bring it back before an app has read either message.
#import <AppKit/AppKit.h>
#import "wayland/WaylandServer.h"
#include <assert.h>
#include <sys/socket.h>
#include <wayland-server-core.h>

extern const struct wl_seat_listener seat_listener;
extern const struct wl_interface wl_seat_interface, wl_pointer_interface, wl_keyboard_interface;

static struct wl_resource *seat;
static int keyboards, pointers, bound; // bound counts every keyboard ever asked for

// Requests of the core protocol, in order: get_pointer, get_keyboard, get_touch, release.
static void release(struct wl_client *client, struct wl_resource *resource) { wl_resource_destroy(resource); }
static void cursor(struct wl_client *client, struct wl_resource *resource, uint32_t serial,
                   struct wl_resource *surface, int32_t x, int32_t y) {}
static const struct { void (*cursor)(struct wl_client *, struct wl_resource *, uint32_t, struct wl_resource *, int32_t, int32_t);
    void (*release)(struct wl_client *, struct wl_resource *); } pointerCalls = {cursor, release};
static const struct { void (*release)(struct wl_client *, struct wl_resource *); } keyboardCalls = {release};
static void pointerGone(struct wl_resource *resource) { pointers--; }
static void keyboardGone(struct wl_resource *resource) { keyboards--; }
static void getPointer(struct wl_client *client, struct wl_resource *from, uint32_t id) {
    pointers++;
    wl_resource_set_implementation(wl_resource_create(client, &wl_pointer_interface, 5, id),
                                   &pointerCalls, NULL, pointerGone);
}
static void getKeyboard(struct wl_client *client, struct wl_resource *from, uint32_t id) {
    keyboards++; bound++;
    wl_resource_set_implementation(wl_resource_create(client, &wl_keyboard_interface, 5, id),
                                   &keyboardCalls, NULL, keyboardGone);
}
static void getTouch(struct wl_client *client, struct wl_resource *from, uint32_t id) { assert(0); }
static const struct { void (*pointer)(struct wl_client *, struct wl_resource *, uint32_t);
    void (*keyboard)(struct wl_client *, struct wl_resource *, uint32_t);
    void (*touch)(struct wl_client *, struct wl_resource *, uint32_t);
    void (*release)(struct wl_client *, struct wl_resource *); } seatCalls = {getPointer, getKeyboard, getTouch, release};
static void bindSeat(struct wl_client *client, void *data, uint32_t version, uint32_t id) {
    seat = wl_resource_create(client, &wl_seat_interface, version, id);
    wl_resource_set_implementation(seat, &seatCalls, NULL, NULL);
}

static void global(void *data, struct wl_registry *registry, uint32_t id, const char *name, uint32_t version) {
    WaylandConfig *config = data;
    if (strcmp(name, "wl_seat")) return;
    config->seat = wl_registry_bind(registry, id, &wl_seat_interface, 5);
    wl_seat_add_listener(config->seat, &seat_listener, config);
}
static void removed(void *data, struct wl_registry *registry, uint32_t id) {}
static const struct wl_registry_listener registryEvents = {global, removed};

static struct wl_display *server;
static void serve(WaylandConfig *config) {
    wl_display_flush(config->display);
    wl_event_loop_dispatch(wl_display_get_event_loop(server), 0);
    wl_display_flush_clients(server);
}
// Send every state in one batch, so the app finds them all waiting.
static void announce(WaylandConfig *config, const uint32_t *caps, int count) {
    for (int i = 0; i < count; i++) wl_resource_post_event(seat, 0, caps[i]);
    wl_display_flush_clients(server);
    assert(wl_display_dispatch(config->display) >= 0);
    serve(config);
}

int main(void) {
    NSAutoreleasePool *pool = [NSAutoreleasePool new];
    enum { P = WL_SEAT_CAPABILITY_POINTER, K = WL_SEAT_CAPABILITY_KEYBOARD };
    int ends[2];
    assert(!socketpair(AF_UNIX, SOCK_STREAM | SOCK_CLOEXEC, 0, ends));
    server = wl_display_create();
    assert(wl_global_create(server, &wl_seat_interface, 5, NULL, bindSeat));
    assert(wl_client_create(server, ends[0]));
    WaylandConfig config = { .display = wl_display_connect_to_fd(ends[1]), .seat_version = 5 };
    wl_registry_add_listener(wl_display_get_registry(config.display), &registryEvents, &config);
    serve(&config);
    assert(wl_display_dispatch(config.display) >= 0);
    serve(&config);
    assert(seat);

    announce(&config, (uint32_t[]){P | K}, 1);
    assert(config.keyboard && config.pointer.wlpointer && keyboards == 1 && pointers == 1);
    announce(&config, (uint32_t[]){P, P | K}, 2);
    assert(config.keyboard && bound == 2 && keyboards == 1 && pointers == 1);
    // The seat's first keyboard can also leave as its first pointer arrives.
    announce(&config, (uint32_t[]){0}, 1);
    assert(!config.keyboard && !config.pointer.wlpointer && !keyboards && !pointers);
    announce(&config, (uint32_t[]){K, P, P | K}, 3);
    assert(config.keyboard && config.pointer.wlpointer && keyboards == 1 && pointers == 1);
    announce(&config, (uint32_t[]){P | K, K, P | K, P}, 4);
    assert(!config.keyboard && config.pointer.wlpointer && !keyboards && pointers == 1);
    puts("Seat keeps the keyboard and pointer it was last offered");
    [pool release];
    return 0;
}
