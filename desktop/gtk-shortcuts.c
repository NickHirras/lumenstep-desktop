// SPDX-License-Identifier: GPL-2.0-or-later
// Give an identified GTK 3 application its own accelerators. GTK still owns
// focus, action lookup, enablement and dispatch. No synthesized keystrokes.
#include <gtk/gtk.h>
#include <json-glib/json-glib.h>

#define CAPABILITY "lumen-shortcuts"
typedef struct {
    GtkApplication *app; // owned by the application via g_object_set_data_full
    GFileMonitor *monitor;
    GHashTable *originals;
    GSimpleAction *capability;
    JsonNode *applied;
    char *path;
} Shortcuts;

static void destroy(gpointer ptr) {
    Shortcuts *s = ptr;
    g_clear_object(&s->monitor);
    g_clear_object(&s->capability);
    g_clear_pointer(&s->applied, json_node_unref);
    g_hash_table_unref(s->originals);
    g_free(s->path);
    g_free(s);
}

static char *label(const char *accel) {
    guint key;
    GdkModifierType mods;
    gtk_accelerator_parse(accel, &key, &mods);
    if (key > 127 || !g_ascii_isalnum(key) || (mods & ~(GDK_CONTROL_MASK|GDK_MOD1_MASK|GDK_SHIFT_MASK)))
        return gtk_accelerator_get_label(key, mods);
    return g_strdup_printf("%s%s%s%c", mods & GDK_CONTROL_MASK ? "Ctrl+" : "",
        mods & GDK_MOD1_MASK ? "Alt+" : "", mods & GDK_SHIFT_MASK ? "Shift+" : "", g_ascii_toupper(key));
}

static void add_labels(GVariantBuilder *dict, const char *action, char **accels) {
    GVariantBuilder keys;
    g_variant_builder_init(&keys, G_VARIANT_TYPE("as"));
    for (int i = 0; accels[i]; i++) {
        g_autofree char *key = label(accels[i]);
        g_variant_builder_add(&keys, "s", key);
    }
    g_variant_builder_add(dict, "{sas}", action, &keys);
}

static void set_keys(Shortcuts *s, const char *name, JsonNode *value) {
    if (!(g_str_has_prefix(name, "app.") || g_str_has_prefix(name, "win.")) ||
        !g_action_name_is_valid(name) || !JSON_NODE_HOLDS_ARRAY(value)) return;
    JsonArray *array = json_node_get_array(value);
    if (json_array_get_length(array) > 2) return;
    g_auto(GStrv) accels = g_new0(char *, 3);
    for (guint i = 0; i < json_array_get_length(array); i++) {
        JsonNode *element = json_array_get_element(array, i);
        if (json_node_get_value_type(element) != G_TYPE_STRING) return;
        const char *key = json_node_get_string(element);
        if (!key || !g_regex_match_simple("^(Ctrl\\+|Alt\\+|Ctrl\\+Alt\\+)(Shift\\+)?[A-Z0-9]$", key, 0, 0)) return;
        accels[i] = g_strdup_printf("%s%s%s%c", strstr(key, "Ctrl+") ? "<Control>" : "",
            strstr(key, "Alt+") ? "<Alt>" : "", strstr(key, "Shift+") ? "<Shift>" : "",
            g_ascii_tolower(key[strlen(key)-1]));
    }
    char **old = gtk_application_get_accels_for_action(s->app, name);
    g_hash_table_insert(s->originals, g_strdup(name), old);
    gtk_application_set_accels_for_action(s->app, name, (const char **)accels);
}

static void refresh(Shortcuts *s) {
    const char *id = g_application_get_application_id(G_APPLICATION(s->app));
    g_autoptr(JsonParser) parser = json_parser_new();
    if (!json_parser_load_from_file(parser, s->path, NULL)) return;
    JsonNode *root = json_parser_get_root(parser);
    if (!root || !JSON_NODE_HOLDS_OBJECT(root)) return;
    JsonNode *apps = json_object_get_member(json_node_get_object(root), "applications");
    JsonNode *overrides = apps && JSON_NODE_HOLDS_OBJECT(apps) ?
        json_object_get_member(json_node_get_object(apps), id) : NULL;
    if (overrides && !JSON_NODE_HOLDS_OBJECT(overrides)) return;
    // Other applications and unrelated input changes replace the same file.
    if (s->capability && ((!overrides && !s->applied) ||
            (overrides && s->applied && json_node_equal(overrides, s->applied)))) return;
    g_clear_pointer(&s->applied, json_node_unref);
    if (overrides) s->applied = json_node_copy(overrides);
    GHashTableIter it;
    gpointer name, keys;
    g_hash_table_iter_init(&it, s->originals);
    while (g_hash_table_iter_next(&it, &name, &keys))
        gtk_application_set_accels_for_action(s->app, name, keys);
    g_hash_table_remove_all(s->originals);

    GVariantBuilder defaults, current, reserved;
    g_variant_builder_init(&defaults, G_VARIANT_TYPE("a{sas}"));
    g_variant_builder_init(&current, G_VARIANT_TYPE("a{sas}"));
    g_variant_builder_init(&reserved, G_VARIANT_TYPE("as"));
    g_auto(GStrv) names = gtk_application_list_action_descriptions(s->app);
    for (int i = 0; names[i]; i++) {
        g_auto(GStrv) bindings = gtk_application_get_accels_for_action(s->app, names[i]);
        if (!bindings || !bindings[0]) continue;
        if (g_action_name_is_valid(names[i])) {
            add_labels(&defaults, names[i], bindings);
        } else {
            // A detailed action can contain private data such as a document
            // URI. Only its keys belong in the conflict check.
            for (int j = 0; bindings[j]; j++) {
                g_autofree char *key = label(bindings[j]);
                g_variant_builder_add(&reserved, "s", key);
            }
        }
    }
    g_variant_builder_add(&defaults, "{sas}", "@reserved", &reserved);
    if (overrides) {
        JsonObject *dict = json_node_get_object(overrides);
        g_autoptr(GList) members = json_object_get_members(dict);
        for (GList *l = members; l; l = l->next)
            set_keys(s, l->data, json_object_get_member(dict, l->data));
    }
    g_hash_table_iter_init(&it, s->originals);
    while (g_hash_table_iter_next(&it, &name, NULL)) {
        g_auto(GStrv) bindings = gtk_application_get_accels_for_action(s->app, name);
        add_labels(&current, name, bindings);
    }
    GVariant *state = g_variant_new("(sa{sas}a{sas})", id, &defaults, &current);
    if (s->capability) {
        g_simple_action_set_state(s->capability, state);
    } else {
        s->capability = g_simple_action_new_stateful(CAPABILITY, NULL, state);
        g_simple_action_set_enabled(s->capability, FALSE);
        g_action_map_add_action(G_ACTION_MAP(s->app), G_ACTION(s->capability));
    }
}

static void changed(GFileMonitor *monitor, GFile *file, GFile *other, GFileMonitorEvent event, Shortcuts *s) {
    if (event == G_FILE_MONITOR_EVENT_CREATED || event == G_FILE_MONITOR_EVENT_CHANGES_DONE_HINT ||
        event == G_FILE_MONITOR_EVENT_RENAMED) refresh(s);
}

static gboolean mapped(GSignalInvocationHint *hint, guint n, const GValue *args, gpointer unused) {
    GtkWidget *widget = g_value_get_object(args);
    if (!GTK_IS_APPLICATION_WINDOW(widget)) return TRUE;
    GtkApplication *app = gtk_window_get_application(GTK_WINDOW(widget));
    if (!app || !g_application_get_application_id(G_APPLICATION(app)) ||
        !g_application_get_is_registered(G_APPLICATION(app)) ||
        g_action_group_has_action(G_ACTION_GROUP(app), CAPABILITY) ||
        g_object_get_data(G_OBJECT(app), CAPABILITY)) return TRUE;
    Shortcuts *s = g_new0(Shortcuts, 1);
    s->app = app;
    s->originals = g_hash_table_new_full(g_str_hash, g_str_equal, g_free, (GDestroyNotify)g_strfreev);
    s->path = g_build_filename(g_getenv("LUMEN_RUN"), "input-config", "shortcuts.json", NULL);
    g_autoptr(GFile) file = g_file_new_for_path(s->path);
    s->monitor = g_file_monitor_file(file, G_FILE_MONITOR_NONE, NULL, NULL);
    if (!s->monitor) { destroy(s); return TRUE; }
    g_object_set_data_full(G_OBJECT(app), CAPABILITY, s, destroy);
    g_signal_connect(s->monitor, "changed", G_CALLBACK(changed), s);
    refresh(s);
    return FALSE; // The first application window installed the per-process bridge.
}

G_MODULE_EXPORT void gtk_module_init(gint *argc, gchar ***argv) {
    if (!g_getenv("LUMEN_RUN")) return;
    gpointer klass = g_type_class_ref(GTK_TYPE_WIDGET);
    g_signal_add_emission_hook(g_signal_lookup("map", GTK_TYPE_WIDGET), 0, mapped, NULL, NULL);
    g_type_class_unref(klass);
}
