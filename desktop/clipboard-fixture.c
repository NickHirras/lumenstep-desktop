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

        // Exercise private persistence round-trip, GC, permissions and corruption rejection.
        char tpl[] = "/tmp/lumen-clip-store-XXXXXX";
        g_assert_nonnull(mkdtemp(tpl));
        store_dir = g_build_filename(tpl, "clipboard-history", NULL);
        enabled = TRUE;
        persist = TRUE;
        images = TRUE;
        sequence = 0;
        next_blob_id = 0;

        static const guint8 png_blob[] = {0x89,'P','N','G','\r','\n',0x1a,'\n',0,0,0,1};
        static const guint8 png_prev[] = {16,0,0,0, 16,0,0,0, 0x89,'P','N','G','\r','\n',0x1a,'\n', 0};
        GBytes *t1 = g_bytes_new_static("first line", 10);
        GBytes *t2 = g_bytes_new_static("second line", 11);
        GBytes *img = g_bytes_new_static(png_blob, sizeof(png_blob));
        GBytes *prv = g_bytes_new_static(png_prev, sizeof(png_prev));
        remember(t1, ++sequence, NULL, NULL);
        remember(img, ++sequence, "image/png", prv);
        remember(t2, ++sequence, NULL, NULL);
        // Re-copying t1 promotes it to the top and saves new order.
        remember(t1, ++sequence, NULL, NULL);

        // Create a stale temp file and unreferenced blob; reload should GC both.
        char *stale_tmp = g_build_filename(store_dir, ".tmp-stale", NULL);
        char *stale_img = g_build_filename(store_dir, "img-999.bin", NULL);
        g_assert_true(g_file_set_contents(stale_tmp, "x", 1, NULL));
        g_assert_true(g_file_set_contents(stale_img, "y", 1, NULL));

        struct stat st;
        g_assert_cmpint(lstat(store_dir, &st), ==, 0);
        g_assert_cmpuint(st.st_mode & 0777, ==, 0700);
        char *idx = g_build_filename(store_dir, "index.bin", NULL);
        g_assert_cmpint(lstat(idx, &st), ==, 0);
        g_assert_cmpuint(st.st_mode & 0777, ==, 0600);

        // Simulate restart: clear RAM only, reset counters, and load from disk.
        clear_memory();
        sequence = 0;
        next_blob_id = 0;
        load_store();
        g_assert_cmpuint(entries.length, ==, 3);
        g_assert_false(g_file_test(stale_tmp, G_FILE_TEST_EXISTS));
        g_assert_false(g_file_test(stale_img, G_FILE_TEST_EXISTS));
        struct entry *e0 = g_queue_peek_nth(&entries, 0);
        struct entry *e1 = g_queue_peek_nth(&entries, 1);
        struct entry *e2 = g_queue_peek_nth(&entries, 2);
        g_assert_true(g_bytes_equal(e0->bytes, t1));
        g_assert_true(g_bytes_equal(e1->bytes, t2));
        g_assert_true(g_bytes_equal(e2->bytes, img));
        g_assert_true(g_bytes_equal(e2->preview, prv));
        g_assert_cmpuint(e0->id, >, e1->id);
        g_assert_cmpuint(e1->id, >, e2->id);

        // Reload with images disabled filters out saved images and GCs their blob.
        clear_memory();
        images = FALSE;
        load_store();
        g_assert_cmpuint(entries.length, ==, 2);
        char *img1 = g_build_filename(store_dir, "img-1.bin", NULL);
        g_assert_false(g_file_test(img1, G_FILE_TEST_EXISTS));
        g_free(img1);

        // Reject world-readable index.bin on load.
        clear_memory();
        g_assert_cmpint(chmod(idx, 0644), ==, 0);
        load_store();
        g_assert_cmpuint(entries.length, ==, 0);

        // Wipe removes everything cleanly.
        g_assert_cmpint(chmod(idx, 0600), ==, 0);
        wipe_store();
        g_assert_false(g_file_test(idx, G_FILE_TEST_EXISTS));
        g_assert_false(g_file_test(store_dir, G_FILE_TEST_EXISTS));

        g_free(idx);
        g_free(stale_tmp);
        g_free(stale_img);
        g_free(store_dir);
        store_dir = NULL;
        rmdir(tpl);
        g_bytes_unref(t1);
        g_bytes_unref(t2);
        g_bytes_unref(img);
        g_bytes_unref(prv);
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
