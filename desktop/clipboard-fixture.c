// SPDX-License-Identifier: GPL-2.0-or-later
// A standalone provider for mixed offers that wl-copy cannot express.
// If anyone reads this offer it will leave a marker in the test runtime.
#define main seat_main
#include "clipboard-seat.c"
#undef main

static void requested(void *ctx, struct zwlr_data_control_source_v1 *source,
                      const char *type, int fd) {
    g_file_set_contents("/tmp/requested", "", 0, NULL);
    close(fd);
}
static void replaced(void *ctx, struct zwlr_data_control_source_v1 *source) { _exit(0); }

int main(int argc, char **argv) {
    if (argc < 2) return 1;
    if (!strcmp(argv[1], "--limits")) {
        images = TRUE;
        GBytes *note = g_bytes_new_static("note", 4);
        remember(note, 1, NULL, NULL);
        for (int i = 2; i <= 5; ++i) {
            guint8 *p = g_malloc0(LMClipboardImageBytes);
            p[0] = i;
            GBytes *blob = g_bytes_new_take(p, LMClipboardImageBytes);
            remember(blob, i, "image/png", note);
            g_bytes_unref(blob);
        }
        g_assert_cmpuint(entries.length, ==, 4);
        g_assert_cmpuint(((struct entry *)g_queue_peek_tail(&entries))->id, ==, 1);
        g_assert_cmpuint(((struct entry *)g_queue_peek_nth(&entries, 2))->id, ==, 3);
        g_bytes_unref(note);
        purge();
        return 0;
    }
    display = wl_display_connect(NULL);
    if (!display) return 1;
    static const struct wl_registry_listener registry_events = {global, removed};
    struct wl_registry *registry = wl_display_get_registry(display);
    wl_registry_add_listener(registry, &registry_events, NULL);
    if (wl_display_roundtrip(display) < 0 || !manager || !seat) return 1;
    device = zwlr_data_control_manager_v1_get_data_device(manager, seat);
    static const struct zwlr_data_control_source_v1_listener events = {requested, replaced};
    struct zwlr_data_control_source_v1 *source = zwlr_data_control_manager_v1_create_data_source(manager);
    zwlr_data_control_source_v1_add_listener(source, &events, NULL);
    zwlr_data_control_source_v1_offer(source, UTF8);
    for (int i = 1; i < argc; ++i) zwlr_data_control_source_v1_offer(source, argv[i]);
    zwlr_data_control_device_v1_set_selection(device, source);
    if (wl_display_roundtrip(display) < 0) return 1;
    if (write(1, "!", 1) != 1) return 1;
    while (wl_display_dispatch(display) >= 0) {}
    return 1;
}
