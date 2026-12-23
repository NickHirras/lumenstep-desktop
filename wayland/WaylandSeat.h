// SPDX-License-Identifier: LGPL-2.1-or-later
// Select the same Wayland seat for input, drag and the pasteboard. A login
// seat name (XDG_SEAT) need not match the compositor's wl_seat name.
#pragma once
#include <wayland-client.h>
#include <stdlib.h>
#include <string.h>

struct seat_probe {
    struct wl_list link;
    struct wl_seat *seat;
    uint32_t id;
    const char *wanted;
    int matches;
};

static void probe_caps(void *data, struct wl_seat *seat, uint32_t caps) {}
static void probe_name(void *data, struct wl_seat *seat, const char *name) {
    struct seat_probe *probe = data;
    probe->matches = !strcmp(name, probe->wanted);
}
static const struct wl_seat_listener probe_events = {probe_caps, probe_name};

static void probe_global(void *data, struct wl_registry *registry, uint32_t id,
                         const char *interface, uint32_t version) {
    struct seat_probe *head = data;
    if (strcmp(interface, "wl_seat") || version < WL_SEAT_NAME_SINCE_VERSION) return;
    struct seat_probe *probe = calloc(1, sizeof(*probe));
    if (!probe) return;
    probe->id = id;
    probe->wanted = head->wanted;
    probe->seat = wl_registry_bind(registry, id, &wl_seat_interface, WL_SEAT_NAME_SINCE_VERSION);
    wl_seat_add_listener(probe->seat, &probe_events, probe);
    wl_list_insert(head->link.prev, &probe->link);
}
static void probe_removed(void *data, struct wl_registry *registry, uint32_t id) {
    struct seat_probe *head = data, *probe;
    wl_list_for_each(probe, &head->link, link)
        if (probe->id == id) probe->id = 0;
}

// Zero means use the first seat. Never silently substitute another seat
// when a specific name was requested.
static uint32_t preferredSeat(struct wl_display *display) {
    struct seat_probe head = {.wanted = getenv("LUMEN_WAYLAND_SEAT")};
    if (!head.wanted || !*head.wanted) return 0;
    wl_list_init(&head.link);
    static const struct wl_registry_listener events = {probe_global, probe_removed};
    struct wl_registry *registry = wl_display_get_registry(display);
    wl_registry_add_listener(registry, &events, &head);
    wl_display_roundtrip(display);
    wl_display_roundtrip(display);
    wl_registry_destroy(registry);
    uint32_t result = UINT32_MAX;
    struct seat_probe *probe, *next;
    wl_list_for_each_safe(probe, next, &head.link, link) {
        if (probe->matches && probe->id) result = probe->id;
        wl_seat_destroy(probe->seat);
        wl_list_remove(&probe->link);
        free(probe);
    }
    return result;
}
