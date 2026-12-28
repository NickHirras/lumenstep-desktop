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

// Built at run time so that no credential-shaped literal sits in the source.
#define X20 "a1B2c3D4e5F6g7H8i9J0"
#define KEY(label) "-----BEGIN " label "-----\n"
static void check_secrets(void) {
    static const char *const secrets[][2] = {
        {"ghp_" X20 X20, "ghp_" HIDDEN "i9J0"},
        {"export GITHUB_TOKEN=gho_" X20 "\n", NULL},
        {"github_pat_" X20 "_" X20, "github_pat_" HIDDEN "i9J0"},
        {"sk-" X20 X20, "sk-" HIDDEN "i9J0"},
        {"sk-ant-api03-" X20 "-" X20 "_AA", NULL},
        {"client = OpenAI(api_key=\"sk-proj-" X20 "\")", NULL},
        {"sk_" "live_" X20, NULL}, {"rk_" "live_" X20, NULL},
        {"glpat-" X20, NULL}, {"AIza" X20 X20, NULL}, {"AK" "IAIOSFODNN7EXAMPLE", NULL},
        {"xoxb-" "123456789012-" X20, NULL}, {"xoxp-" "123456789012-" X20, NULL},
        {"AGE-SECRET-KEY-1QQQQQQQQQQQQQQQQQQQQQQQQQQQQQQQQQQQQQQQQQQQQQQQQQQQQQQQQQQ", NULL},
        {"eyJhbGciOiJIUzI1NiJ9.eyJzdWIiOiIxMjM0In0." X20 X20, "eyJ" HIDDEN "i9J0"},
        {KEY("PRIVATE KEY") X20 X20 "\n-----END PRIVATE KEY-----\n", "PRIVATE KEY " HIDDEN},
        {KEY("OPENSSH PRIVATE KEY") X20 X20 "\n", "OPENSSH PRIVATE KEY " HIDDEN},
        {"{\"private_key\": \"-----BEGIN RSA PRIVATE KEY-----\\n" X20 X20 "\"}", NULL},
        {"curl -H 'Authorization: Bearer " X20 "' https://example.org", "Authorization: Bearer " HIDDEN},
        {"{\"authorization\": \"bearer " X20 "\"}", NULL},
        {"PASSWORD=hunter2", "PASSWORD=" HIDDEN},
        {"# local\nDB_PASSWORD='correct horse battery'\nPORT=8080\n", "DB_PASSWORD=" HIDDEN},
        {"DEBUG=1 API_KEY=0123456789 ./serve", "API_KEY=" HIDDEN},
        {"password=hunter2", NULL}, {"- SECRET=abcdef", NULL}, {"TOKEN=abc123def", NULL},
        {"aws_secret_access_key = " X20 "/" X20, NULL},
        {"https://user:pass@host", "https://" HIDDEN "@host"},
        {"DATABASE=postgres://app:s3cret@db.example.org:5432/app", "postgres://" HIDDEN "@db.example.org:5432"},
    };
    for (guint i = 0; i < G_N_ELEMENTS(secrets); ++i) {
        char *label = secret_label(secrets[i][0], strlen(secrets[i][0]));
        if (!label) g_error("Missed: %s", secrets[i][0]);
        if (secrets[i][1]) g_assert_cmpstr(label, ==, secrets[i][1]);
        g_assert_null(strstr(label, "hunter2"));
        g_free(label);
    }
    static const char *const ordinary[] = {
        "Studio opening at 6 pm", "https://example.org/gallery?token=", "https://example.org:8443/path@2",
        "mailto:maya@example.org", "ssh://maya@example.org/repo", "#156D82", "Sunday brunch",
        "sk-learning-rate-schedulers-2024", "task-force-meeting-notes-for-tuesday", "risk-assessment",
        "grep -r '-----BEGIN PRIVATE KEY-----' .", "Reset your password = easy", "PASSWORD=$DB_PASSWORD",
        "PASSWORD=", "TOKEN=<your token>", "Authorization: Bearer $TOKEN", "Authorization: Bearer YOUR_API_KEY",
        "token = get_token(request)", "    password=request.form['password'],", "MAX_TOKENS=4096000",
        "secret_name = 'orchard'", "ghp_short", "eyJhbGciOiJIUzI1NiJ9", "AKIA is an AWS prefix",
        "3f786850e387550fdab836ed7e6dc881de23001b", "550e8400-e29b-41d4-a716-446655440000",
        "-----BEGIN PUBLIC KEY-----\n" X20 X20 "\n-----END PUBLIC KEY-----",
        "-----BEGIN CERTIFICATE-----\n" X20 X20 "\n-----END CERTIFICATE-----",
    };
    for (guint i = 0; i < G_N_ELEMENTS(ordinary); ++i) {
        char *label = secret_label(ordinary[i], strlen(ordinary[i]));
        if (label) g_error("False match: %s as %s", ordinary[i], label);
    }
    // Every byte of the largest copy, for the costliest repeating patterns.
    static const char *const patterns[] = {"a", "a ", "-----BEGIN ", "eyJaaaaaaaa.", "sk-a-", "://a:", "TOKEN= '", "- "};
    for (guint i = 0; i < G_N_ELEMENTS(patterns); ++i) {
        GString *s = g_string_new(NULL);
        while (s->len < LMClipboardHistoryEntryBytes) g_string_append(s, patterns[i]);
        // The work itself. On a busy computer the clock on the wall also counts waiting for a turn.
        clock_t start = clock();
        g_free(secret_label(s->str, LMClipboardHistoryEntryBytes));
        gint64 took = (gint64)(clock() - start) * G_USEC_PER_SEC / CLOCKS_PER_SEC;
        if (took > 100000) g_error("%s took %d us", patterns[i], (int)took);
        g_string_free(s, TRUE);
    }
}

static void check_plain(void) {
    static const char *const cases[][2] = {
        {"\n  \n  indented\n\nkept\n \n", "  indented\n\nkept"},
        {"\x1b[1;31merror\x1b[0m: \x1b[38;5;12mfile\x1b[K\r\nnext\r\n", "error: file\nnext"},
        {"\x1b]8;;https://example.org\x1b\\link\x1b]8;;\x1b\\ \x1b]0;title\x07" "end\x1b(B", "link end"},
        {"{\"b\":1.50,\"a\":[1,2,{}],\"s\":\"\\u00e9 \\\"q\\\"\",\"n\":null}",
         "{\n  \"b\": 1.50,\n  \"a\": [\n    1,\n    2,\n    {}\n  ],\n  \"s\": \"\\u00e9 \\\"q\\\"\",\n  \"n\": null\n}"},
        {"{\"big\":12345678901234567890123}\n", "{\n  \"big\": 12345678901234567890123\n}"},
        {"{\"a\":1,}", "{\"a\":1,}"}, {"[1 2]", "[1 2]"}, {"[01]", "[01]"}, {"{a:1}", "{a:1}"},
        {"[1] note", "[1] note"}, {"{\n\"laid\": \"out\"}", "{\n\"laid\": \"out\"}"},
        {"\x1b[0m\n \n", ""}, {"cut\x1b", "cut"}, {"cut\x1b[1;", "cut"}, {"cut\x1b]0;x", "cut"},
    };
    for (guint i = 0; i < G_N_ELEMENTS(cases); ++i) {
        struct entry e = {.bytes = g_bytes_new_static(cases[i][0], strlen(cases[i][0]))};
        GBytes *text = plain(&e, NULL), *expected = g_bytes_new_static(cases[i][1], strlen(cases[i][1]));
        if (!g_bytes_equal(text, expected))
            g_error("Case %u gave “%.*s”", i, (int)g_bytes_get_size(text), (char *)g_bytes_get_data(text, NULL));
        g_bytes_unref(text);
        g_bytes_unref(expected);
        g_bytes_unref(e.bytes);
    }
    // Deep or expanding input stays bounded and is then left alone.
    char *deep = g_strnfill(LMClipboardHistoryEntryBytes, '[');
    g_assert_null(format_json(deep, LMClipboardHistoryEntryBytes));
    g_free(deep);
}

static void add(const char *text) {
    GBytes *bytes = g_bytes_new(text, strlen(text));
    remember(bytes, ++sequence, NULL, NULL);
    g_bytes_unref(bytes);
}
static struct entry *find(const char *text) {
    for (GList *l = entries.head; l; l = l->next) {
        struct entry *e = l->data;
        gsize n;
        const char *s = g_bytes_get_data(e->bytes, &n);
        if (n == strlen(text) && !memcmp(s, text, n)) return e;
    }
    return NULL;
}
static gboolean on_disk(const char *text) {
    char *path = g_build_filename(store_dir, "index.bin", NULL), *raw = NULL;
    gsize n = 0;
    gboolean found = g_file_get_contents(path, &raw, &n, NULL) && memmem(raw, n, text, strlen(text));
    g_free(path);
    g_free(raw);
    return found;
}
static void reload(void) { clear_memory(); sequence = next_blob_id = 0; load_store(); }
static gboolean wake(gpointer data) { return G_SOURCE_CONTINUE; }
static void run_until_scanned(void) {
    guint tick = g_timeout_add(20, wake, NULL);
    gint64 end = g_get_monotonic_time() + 20*G_USEC_PER_SEC;
    for (gboolean busy = TRUE; busy; ) {
        g_assert_cmpint(g_get_monotonic_time(), <, end);
        g_main_context_iteration(NULL, TRUE);
        busy = scanner != NULL;
        for (GList *l = entries.head; l; l = l->next)
            if (((struct entry *)l->data)->image && ((struct entry *)l->data)->scan <= SCANNING) busy = TRUE;
    }
    g_source_remove(tick);
}

static void check_history(const char *helper) {
    char tpl[] = "/tmp/lumen-clip-smart-XXXXXX", note[32];
    g_assert_nonnull(mkdtemp(tpl));
    store_dir = g_build_filename(tpl, "clipboard-history", NULL);
    enabled = persist = images = TRUE;

    // Secrets stay out of the store, refuse pins and expire. A new copy starts over.
    const char *secret = "ghp_" X20 X20;
    add(secret);
    g_assert_false(g_file_test(store_dir, G_FILE_TEST_EXISTS));
    add("ordinary");
    struct entry *e = find(secret);
    g_assert_nonnull(e->masked);
    g_assert_false(toggle_pin(e));
    g_assert_true(on_disk("ordinary"));
    g_assert_false(on_disk("ghp_"));
    // One saved by an earlier release is scrubbed as it loads.
    char *masked = g_steal_pointer(&e->masked);
    save_store();
    g_assert_true(on_disk("ghp_"));
    e->masked = masked;
    reload();
    g_assert_null(find(secret));
    g_assert_false(on_disk("ghp_"));
    // The seat decides, whatever a picker sends. Rows carry a label, never the bytes.
    add(secret);
    int pair[2];
    g_assert_cmpint(socketpair(AF_UNIX, SOCK_SEQPACKET|SOCK_CLOEXEC, 0, pair), ==, 0);
    picker = pair[0];
    lock_path = "/nonexistent";
    static const char requests[] = {'G', 'B', 'E', 'T', 'P', 'L'};
    for (guint i = 0; i < sizeof(requests); ++i) {
        char *row = g_malloc(70000);
        guint64 id = requests[i] == 'L' ? 0 : find(secret)->id;
        int n = g_snprintf(row, 32, "%c%" G_GUINT64_FORMAT, requests[i], id);
        g_assert_cmpint(send(pair[1], row, n, 0), ==, n);
        picker_request(pair[0], G_IO_IN, NULL);
        n = recv(pair[1], row, 70000, MSG_DONTWAIT);
        if (requests[i] != 'L') g_assert_true(n == 1 && (*row == 'S' || *row == 'F'));
        else {
            g_assert_cmpuint(((struct row *)row)->flags, ==, ROW_SECRET);
            g_assert_cmpuint(((struct row *)row)->seconds, ==, SECRET_SECONDS);
            g_assert_null(memmem(row, n, secret, 8));
        }
        g_free(row);
    }
    g_assert_null(stage);
    close(pair[0]);
    close(pair[1]);
    picker = -1;
    lock_path = NULL;
    secret_seconds = 1;
    add(secret);
    while (find(secret)) g_main_context_iteration(NULL, TRUE);
    g_assert_nonnull(find("ordinary"));
    secret_seconds = SECRET_SECONDS;
    add(secret);
    forget_secrets();
    g_assert_cmpuint(entries.length, ==, 1);

    // Eight pins outlast any number of copies, a restart and a duplicate copy.
    for (int i = 0; i < 9; ++i) {
        g_snprintf(note, sizeof(note), "pinned %d", i);
        add(note);
        g_assert_true(toggle_pin(find(note)) == (i < 8));
    }
    for (int i = 0; i < 40; ++i) {
        g_snprintf(note, sizeof(note), "later %d", i);
        add(note);
    }
    g_assert_cmpuint(entries.length, ==, 20);
    reload();
    g_assert_cmpuint(entries.length, ==, 20);
    g_assert_true(find("pinned 0")->pinned && find("pinned 7")->pinned);
    g_assert_null(find("pinned 8"));
    g_assert_false(find("later 39")->pinned);
    g_assert_null(find("later 27"));
    add("pinned 0");
    g_assert_true(find("pinned 0")->pinned);
    g_assert_true(toggle_pin(find("pinned 0")));
    g_assert_true(toggle_pin(find("later 39")));
    purge();

    // Pinned images leave room for the next copy.
    GBytes *thumb = g_bytes_new_static("thumb", 5);
    for (int i = 1; i <= 5; ++i) {
        guint8 *p = g_malloc0(LMClipboardImageBytes);
        p[0] = i;
        GBytes *blob = g_bytes_new_take(p, LMClipboardImageBytes);
        persist = FALSE;
        remember(blob, ++sequence, "image/png", thumb);
        g_bytes_unref(blob);
        if (i <= 3) g_assert_true(toggle_pin(g_queue_peek_head(&entries)) == (i <= 2));
    }
    g_assert_cmpuint(entries.length, ==, 3);
    g_assert_cmpuint(((struct entry *)g_queue_peek_head(&entries))->id, ==, sequence);
    g_bytes_unref(thumb);
    purge();
    persist = TRUE;

    // Text in an image arrives later, is capped and tidied, and shares its image's life.
    static const guint8 dot[] = {0x89,'P','N','G','\r','\n',0x1a,'\n',0,0,0,13,'I','H','D','R',0,0,0,1,0,0,0,1,8,0,0,0,0,
        0x3a,0x7e,0x9b,0x55,0,0,0,10,'I','D','A','T',0x78,0x9c,0x63,0x60,0,0,0,2,0,1,0x48,0xaf,0xa4,0x71,
        0,0,0,0,'I','E','N','D',0xae,0x42,0x60,0x82};
    guint8 size[] = {1,0,0,0, 1,0,0,0};
    GByteArray *raw = g_byte_array_new();
    g_byte_array_append(raw, size, sizeof(size));
    g_byte_array_append(raw, dot, sizeof(dot));
    GBytes *image = g_bytes_new_static(dot, sizeof(dot)), *preview = g_byte_array_free_to_bytes(raw);
    preview_path = (char *)helper;
    g_setenv("LUMEN_CLIPBOARD_OCR_FIXTURE", "| .\n  Gate B42 boards 18:35 \n~ ' -\nSeat 14C\f", TRUE);
    remember(image, ++sequence, "image/png", preview);
    e = g_queue_peek_head(&entries);
    g_assert_true(e->image && !e->text && e->scan == SCANNING);
    run_until_scanned();
    g_assert_cmpstr(e->text, ==, "Gate B42 boards 18:35\n\nSeat 14C");
    g_assert_true(on_disk("Gate B42"));
    reload();
    e = g_queue_peek_head(&entries);
    g_assert_cmpstr(e->text, ==, "Gate B42 boards 18:35\n\nSeat 14C");
    g_assert_true(g_bytes_equal(e->preview, preview) && e->scan == SCANNED && !scanner);
    images = FALSE;
    reload();
    g_assert_cmpuint(entries.length, ==, 0);
    g_assert_false(on_disk("Gate B42"));
    images = TRUE;

    GString *lots = g_string_new(NULL);
    while (lots->len < 3*TEXT_IN_IMAGE_BYTES) g_string_append(lots, "Größe ");
    g_setenv("LUMEN_CLIPBOARD_OCR_FIXTURE", lots->str, TRUE);
    g_string_free(lots, TRUE);
    remember(image, ++sequence, "image/png", preview);
    // A lock interrupts recognition and unlocking resumes it.
    pause_scan();
    e = g_queue_peek_head(&entries);
    g_assert_true(!scanner && e->scan == UNREAD);
    scan_next();
    run_until_scanned();
    g_assert_cmpuint(strlen(e->text), <=, TEXT_IN_IMAGE_BYTES);
    g_assert_cmpuint(strlen(e->text), >, TEXT_IN_IMAGE_BYTES-16);
    g_assert_true(g_utf8_validate(e->text, -1, NULL));
    purge();

    g_setenv("LUMEN_CLIPBOARD_OCR_FIXTURE", secret, TRUE);
    remember(image, ++sequence, "image/png", preview);
    run_until_scanned();
    e = g_queue_peek_head(&entries);
    g_assert_true(!e->text && e->scan == SHOWS_SECRET);
    g_assert_false(on_disk("ghp_"));
    reload();
    g_assert_cmpint(((struct entry *)g_queue_peek_head(&entries))->scan, ==, SHOWS_SECRET);
    g_unsetenv("LUMEN_CLIPBOARD_OCR_FIXTURE");
    purge();
    g_assert_false(g_file_test(store_dir, G_FILE_TEST_EXISTS));
    g_bytes_unref(image);
    g_bytes_unref(preview);
    preview_path = NULL;
    g_clear_pointer(&store_dir, g_free);
    rmdir(tpl);
}

int main(int argc, char **argv) {
    if (argc < 2) return 1;
    if (argc == 3 && !strcmp(argv[1], "--smart")) {
        check_secrets();
        check_plain();
        check_history(argv[2]);
        return 0;
    }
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
