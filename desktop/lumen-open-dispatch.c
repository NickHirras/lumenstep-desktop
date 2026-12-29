// SPDX-License-Identifier: GPL-2.0-or-later
/* Fast pre-GUI forwarder for single-instance LumenStep applications.
 * Exits 0 when a running instance on the session bus accepted the request,
 * or 1 when the caller should fall through to cold-starting the executable. */
#define _GNU_SOURCE
#include <ctype.h>
#include <gio/gio.h>
#include <stdbool.h>
#include <stdlib.h>
#include <string.h>

static bool has_uri_scheme(const char *s) {
    if (!s || !isalpha((unsigned char)s[0])) return false;
    for (const char *p = s + 1; *p; p++) {
        if (*p == ':') return p[1] != '\0';
        if (!isalnum((unsigned char)*p) && *p != '+' && *p != '-' && *p != '.')
            return false;
    }
    return false;
}

static bool is_cold_only_flag(const char *arg) {
    static const char * const flags[] = {
        "--expressive-check", "-Inspector", "-Markup", "-Search",
        "-Package", "-View", NULL
    };
    for (int i = 0; flags[i]; i++) {
        if (!strcmp(arg, flags[i])) return true;
    }
    return false;
}

static bool is_target_pair_flag(const char *arg) {
    static const char * const flags[] = {
        "-GSFilePath", "-NSOpen", "-Document", "-LocalDeb",
        "-InstallFont", "-ImportOPML", "-SubscribeURL", NULL
    };
    for (int i = 0; flags[i]; i++) {
        if (!strcmp(arg, flags[i])) return true;
    }
    return false;
}

static bool is_ignored_pair_flag(const char *arg) {
    if (!strncmp(arg, "-GS", 3) || !strncmp(arg, "-NS", 3) || !strncmp(arg, "-Lumen", 6))
        return true;
    static const char * const flags[] = {
        "-Display", "-Auto", "-Delay", "-LibraryPath", "-StartView",
        "-ReaderSize", "-ReaderPalette", "-Theme", "-Serif", "-ReadingMode",
        "-no_desktop", "-hidedock", "-xbundle", "-uses_recycler", "-usefiend",
        "-tshelf", "-uses_inspector", "-NoWarnOnQuit",
        "-GSMetadataIndexingEnabled", "-GSFileBrowserHideDotFiles",
        "-LOCALMAILDIR", "-ACCOUNTS", "-FOLDERS_TO_OPEN", "-SHOWNHEADERS",
        "-SORTINGORDER", "-SORTINGSTATE", "-SHOWNTABLECOLUMNS",
        "-MailWindowColumnWidth", "-PreferredViewStyle", "-DrawerPosition",
        "-OPEN_MAILBOXMANAGER_ON_STARTUP", "-MAILHEADERCELL_COLOR",
        "-MAILBOXMANAGER_OUTLINE_COLOR", "-MAILWINDOW_TABLE_COLOR",
        "-MESSAGE_LIST_FONT_NAME", "-MESSAGE_LIST_FONT_SIZE",
        "-MESSAGE_FONT_NAME", "-MESSAGE_FONT_SIZE",
        "-PLAIN_TEXT_MESSAGE_FONT_SIZE", NULL
    };
    for (int i = 0; flags[i]; i++) {
        if (!strcmp(arg, flags[i])) return true;
    }
    return false;
}

static gchar *normalize_target_uri(const char *raw, const char *base_dir) {
    if (!raw || !*raw) return NULL;
    if (has_uri_scheme(raw)) return g_strdup(raw);
    gchar *canon = g_canonicalize_filename(raw, base_dir);
    if (!canon) return NULL;
    gchar *uri = g_filename_to_uri(canon, NULL, NULL);
    g_free(canon);
    return uri;
}

static gchar *object_path_for_app(const char *app_id) {
    GString *s = g_string_new("/");
    for (const char *p = app_id; *p; p++) {
        if (*p == '.') g_string_append_c(s, '/');
        else if (*p == '-') g_string_append_c(s, '_');
        else g_string_append_c(s, *p);
    }
    return g_string_free(s, FALSE);
}

/* Appends "key":"value". JSON keeps UTF-8 as it is, unlike g_strescape. */
static void json_add_string(GString *json, const char *key, const char *value) {
    if (!value || !*value) return;
    gchar *text = g_utf8_make_valid(value, -1);
    if (json->len > 1) g_string_append_c(json, ',');
    g_string_append_printf(json, "\"%s\":\"", key);
    for (const unsigned char *p = (const unsigned char *)text; *p; p++) {
        if (*p == '"' || *p == '\\') g_string_append_printf(json, "\\%c", *p);
        else if (*p < 0x20) g_string_append_printf(json, "\\u%04x", *p);
        else g_string_append_c(json, (gchar)*p);
    }
    g_string_append_c(json, '"');
    g_free(text);
}

/* Applications answer {"ok":true,...}. A quote inside a value is escaped,
 * so only the real key can match. */
static bool reply_is_ok(const char *json) {
    const char *p = json ? strstr(json, "\"ok\"") : NULL;
    if (!p) return false;
    for (p += 4; *p == ' ' || *p == ':'; p++) { }
    return !strncmp(p, "true", 4) || *p == '1';
}

/* Closes and frees the JSON object, then runs one org.lumenstep.MCP operation. */
static bool perform(GDBusConnection *bus, const char *app_id, const char *path,
                    const char *operation, GString *json) {
    g_string_append_c(json, '}');
    GVariant *reply = g_dbus_connection_call_sync(
        bus, app_id, path, "org.lumenstep.MCP", "Perform",
        g_variant_new("(ss)", operation, json->str),
        G_VARIANT_TYPE("(s)"), G_DBUS_CALL_FLAGS_NO_AUTO_START, 4000, NULL, NULL);
    g_string_free(json, TRUE);
    if (!reply) return false;
    const gchar *text = NULL;
    g_variant_get(reply, "(&s)", &text);
    bool ok = reply_is_ok(text);
    g_variant_unref(reply);
    return ok;
}

/* Flags that name one record: -SelectEvent <uid or words> and friends.
 * A searchable record may also be found by words from its title. */
static const struct { const char *flag, *app, *operation, *key; bool searchable; } record_flags[] = {
    {"-SelectArticle", "org.lumenstep.reader", "open_article", "article_id", true},
    {"-SelectEvent", "org.lumenstep.calendar", "open_event", "event_id", true},
    {"-SelectContact", "org.lumenstep.contacts", "open_contact", "contact_id", true},
    {"-SelectMessage", "org.lumenstep.mail", "open_message", "message_id", true},
    {"-Define", "org.lumenstep.dictionary", "open_word", "word", false},
    {"-SelectFamily", "org.lumenstep.fonts", "open_specimen", "family", false},
};

int main(int argc, char **argv) {
    const char *no_fwd = getenv("LUMEN_NO_FORWARD");
    if (no_fwd && *no_fwd) return 1;
    if (argc < 2 || !argv[1][0] || !strchr(argv[1], '.') || !g_dbus_is_name(argv[1]))
        return 1;

    const char *app_id = argv[1];
    const char *action = NULL;
    const char *mcp_page = NULL;
    const char *mcp_find = NULL;
    const char *record = NULL;
    const char *record_date = NULL;
    const char *sample_text = NULL;
    const char *sample_size = NULL;
    const char *kind_type = NULL, *kind_name = NULL, *kind_file = NULL;
    size_t record_kind = 0;
    bool literal = false;
    bool no_recent = false;
    bool guarded = false;            /* an agent named it: the app keeps out of where keys are */
    const char *line = NULL;

    const char *caller_pwd = getenv("LUMEN_CALLER_PWD");
    gchar *cwd = (caller_pwd && caller_pwd[0] == '/') ? g_strdup(caller_pwd) : g_get_current_dir();

    GPtrArray *uris = g_ptr_array_new_with_free_func(g_free);
    for (int i = 2; i < argc; i++) {
        const char *arg = argv[i];
        if (!literal) {
            if (!strcmp(arg, "--")) {
                literal = true;
                continue;
            }
            if (!strcmp(arg, "--select") || !strcmp(arg, "--reveal")) {
                action = "select";
                continue;
            }
            if (!strcmp(arg, "--properties")) {
                action = "properties";
                continue;
            }
            if (!strcmp(arg, "-Page") && i + 1 < argc) {
                mcp_page = argv[++i];
                continue;
            }
            if (!strcmp(arg, "-Find") && i + 1 < argc) {
                mcp_find = argv[++i];
                continue;
            }
            if (!strcmp(arg, "-LumenNoRecent") && i + 1 < argc) {
                no_recent = !g_ascii_strcasecmp(argv[++i], "YES");
                continue;
            }
            if (!strcmp(arg, "-LumenGuarded") && i + 1 < argc) {
                guarded = !g_ascii_strcasecmp(argv[++i], "YES");
                continue;
            }
            if (!strcmp(arg, "-LumenLine") && i + 1 < argc) {
                line = argv[++i];
                continue;
            }
            if (!strcmp(arg, "-SelectDate") && i + 1 < argc) {
                record_date = argv[++i];
                continue;
            }
            if (!strcmp(arg, "-SampleText") && i + 1 < argc) {
                sample_text = argv[++i];
                continue;
            }
            if (!strcmp(arg, "-SpecimenSize") && i + 1 < argc) {
                sample_size = argv[++i];
                continue;
            }
            /* The shared opener asks the Store for apps that open one kind of file. */
            if (!strcmp(arg, "-OpensKind") && i + 1 < argc) {
                kind_type = argv[++i];
                continue;
            }
            if (!strcmp(arg, "-KindName") && i + 1 < argc) {
                kind_name = argv[++i];
                continue;
            }
            if (!strcmp(arg, "-ForFile") && i + 1 < argc) {
                kind_file = argv[++i];
                continue;
            }
            size_t kind = 0;
            while (kind < G_N_ELEMENTS(record_flags) && strcmp(arg, record_flags[kind].flag)) kind++;
            if (kind < G_N_ELEMENTS(record_flags) && i + 1 < argc) {
                record_kind = kind;
                record = argv[++i];
                continue;
            }
            if (is_cold_only_flag(arg)) {
                g_ptr_array_free(uris, TRUE);
                g_free(cwd);
                return 1;
            }
            if (is_target_pair_flag(arg)) {
                if (i + 1 < argc) {
                    gchar *u = normalize_target_uri(argv[++i], cwd);
                    if (u) g_ptr_array_add(uris, u);
                }
                continue;
            }
            if (is_ignored_pair_flag(arg)) {
                if (i + 1 < argc) i++;
                continue;
            }
            if (arg[0] == '-' && arg[1] != '\0') {
                continue;
            }
        }
        gchar *u = normalize_target_uri(arg, cwd);
        if (u) g_ptr_array_add(uris, u);
    }
    g_free(cwd);

    GDBusConnection *bus = g_bus_get_sync(G_BUS_TYPE_SESSION, NULL, NULL);
    if (!bus) {
        g_ptr_array_free(uris, TRUE);
        return 1;
    }

    GVariant *has_owner_reply = g_dbus_connection_call_sync(
        bus, "org.freedesktop.DBus", "/org/freedesktop/DBus",
        "org.freedesktop.DBus", "NameHasOwner",
        g_variant_new("(s)", app_id), G_VARIANT_TYPE("(b)"),
        G_DBUS_CALL_FLAGS_NONE, 1000, NULL, NULL);
    gboolean has_owner = FALSE;
    if (has_owner_reply) {
        g_variant_get(has_owner_reply, "(b)", &has_owner);
        g_variant_unref(has_owner_reply);
    }
    if (!has_owner) {
        g_object_unref(bus);
        g_ptr_array_free(uris, TRUE);
        return 1;
    }

    GVariantBuilder pdata;
    g_variant_builder_init(&pdata, G_VARIANT_TYPE("a{sv}"));
    const char *token = getenv("XDG_ACTIVATION_TOKEN");
    if (token && *token) {
        g_variant_builder_add(&pdata, "{sv}", "activation-token", g_variant_new_string(token));
    }
    const char *startup_id = getenv("DESKTOP_STARTUP_ID");
    if (startup_id && *startup_id) {
        g_variant_builder_add(&pdata, "{sv}", "desktop-startup-id", g_variant_new_string(startup_id));
    }
    if (no_recent) {
        g_variant_builder_add(&pdata, "{sv}", "lumen-no-recent", g_variant_new_string("yes"));
    }
    if (guarded) g_variant_builder_add(&pdata, "{sv}", "lumen-guarded", g_variant_new_string("yes"));
    if (line && *line) g_variant_builder_add(&pdata, "{sv}", "lumen-line", g_variant_new_string(line));

    gchar *obj_path = object_path_for_app(app_id);

    if ((mcp_page || mcp_find) && !strcmp(app_id, "org.lumenstep.preview")) {
        long parsed_page = mcp_page ? strtol(mcp_page, NULL, 10) : 0;
        gchar *first_path = NULL;
        if (uris->len > 0) {
            first_path = g_filename_from_uri((const gchar *)uris->pdata[0], NULL, NULL);
        }
        GString *json = g_string_new("{");
        json_add_string(json, "path", first_path);
        if (parsed_page > 0)
            g_string_append_printf(json, "%s\"page\":%ld", json->len > 1 ? "," : "", parsed_page);
        json_add_string(json, "find", mcp_find);
        /* Page links from the UI use the same endpoint as automated navigation. */
        if (!no_recent)
            g_string_append_printf(json, "%s\"user_open\":true", json->len > 1 ? "," : "");
        g_free(first_path);
        if (perform(bus, app_id, obj_path, "open_page", json)) {
            g_variant_builder_clear(&pdata);
            g_free(obj_path);
            g_object_unref(bus);
            g_ptr_array_free(uris, TRUE);
            return 0;
        }
    }

    /* A busy Store keeps its page. The request below still raises its window. */
    if (kind_type && !strcmp(app_id, "org.lumenstep.store")) {
        GString *json = g_string_new("{");
        json_add_string(json, "type", kind_type);
        json_add_string(json, "name", kind_name);
        json_add_string(json, "file", kind_file);
        perform(bus, app_id, obj_path, "open_kind", json);
    }

    /* Select the record first. The ordinary request below then raises the
     * window with the launcher's activation token, also when nothing matched. */
    if (record && *record && !strcmp(app_id, record_flags[record_kind].app)) {
        GString *json = g_string_new("{");
        json_add_string(json, record_flags[record_kind].key, record);
        if (record_flags[record_kind].searchable) {
            json_add_string(json, "query", record);
            json_add_string(json, "date", record_date);
        }
        json_add_string(json, "sample_text", sample_text);
        json_add_string(json, "size", sample_size);
        perform(bus, app_id, obj_path, record_flags[record_kind].operation, json);
    }

    GVariant *params = NULL;
    const char *method = NULL;

    if (action) {
        method = "ActivateAction";
        g_ptr_array_add(uris, NULL);
        GVariant *strv = g_variant_new_strv((const gchar * const *)uris->pdata, uris->len - 1);
        GVariantBuilder av;
        g_variant_builder_init(&av, G_VARIANT_TYPE("av"));
        g_variant_builder_add(&av, "v", strv);
        params = g_variant_new("(sava{sv})", action, &av, &pdata);
    } else if (uris->len > 0) {
        method = "Open";
        g_ptr_array_add(uris, NULL);
        GVariant *strv = g_variant_new_strv((const gchar * const *)uris->pdata, uris->len - 1);
        params = g_variant_new("(@asa{sv})", strv, &pdata);
    } else {
        method = "Activate";
        params = g_variant_new("(a{sv})", &pdata);
    }

    GVariant *reply = g_dbus_connection_call_sync(
        bus, app_id, obj_path, "org.freedesktop.Application",
        method, params, NULL, G_DBUS_CALL_FLAGS_NO_AUTO_START, 2500, NULL, NULL);

    g_free(obj_path);
    g_object_unref(bus);
    g_ptr_array_free(uris, TRUE);

    if (!reply) return 1;
    g_variant_unref(reply);
    return 0;
}
