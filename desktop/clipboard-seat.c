// SPDX-License-Identifier: GPL-2.0-or-later
// One process per shell. Only the inherited control socket can open a picker.
// No public history API, filenames, clipboard polling or synthetic input.
#define _GNU_SOURCE
#include <dirent.h>
#include <errno.h>
#include <fcntl.h>
#include <glib-unix.h>
#include <gio/gio.h>
#include <signal.h>
#include <spawn.h>
#include <stddef.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/inotify.h>
#include <sys/resource.h>
#include <sys/socket.h>
#include <sys/stat.h>
#include <sys/un.h>
#include <sys/wait.h>
#include <unistd.h>
#include "control.h"
#include "../kit/LumenTokens.h"

#define UTF8 "text/plain;charset=utf-8"
#define OWN "application/x-lumen-history"
#define SENSITIVE "application/x-lumen-sensitive"
#define READABLE (G_IO_IN|G_IO_ERR|G_IO_HUP)

// The picker mirrors these row flags.
enum { ROW_PINNED = 1, ROW_SECRET = 2, ROW_SCANNING = 4, ROW_JSON = 8, ROW_SHOWS_SECRET = 16 };
enum { PINS = 8, SECRET_SECONDS = 300, TEXT_IN_IMAGE_BYTES = 4096 };

static struct wl_display *display;
static struct wl_seat *seat;
static struct zwlr_data_control_manager_v1 *manager;
static struct zwlr_data_control_device_v1 *device;
static struct zwlr_data_control_offer_v1 *offer;
static char *mime, *lock_path, *preview_path, *sock_path, *store_dir;
static const char *image_type;
static gboolean images, offers_image, text_only, clear_on_lock, persist, mode_initialized;
static gboolean excluded, own_offer, enabled, locked, initial = TRUE;
static char **picker_argv;
static int control_fd = -1, server_fd = -1;
static int picker = -1, destination = -1;
static pid_t picker_pid;
static guint control_watch, server_watch, orphan_timeout;
static guint picker_watch, target_watch, target_timeout;
static guint reported_count = G_MAXUINT;
static guint64 sequence, chosen, selection_id, published_id, next_blob_id;
static gboolean setting_requested;
static unsigned width, height;
static GQueue entries, pending;
static guint secret_seconds = SECRET_SECONDS;
static gboolean chosen_plain;

static int send_control(const void *buf, size_t len) {
    if (control_fd < 0) return -1;
    return send(control_fd, buf, len, MSG_DONTWAIT | MSG_NOSIGNAL) == (ssize_t)len ? 0 : -1;
}

static void notify_count(gboolean force) {
    if (control_fd < 0) return;
    if (!force && entries.length == reported_count) return;
    reported_count = entries.length;
    char msg[24];
    int len = g_snprintf(msg, sizeof(msg), "count %u", entries.length);
    if (len > 0) send_control(msg, (size_t)len);
}

// UNREAD images are queued for text recognition. FAILED ones wait for the next login.
enum scan { UNREAD, SCANNING, SCANNED, FAILED, SHOWS_SECRET };

struct entry {
    guint64 id;
    guint64 blob_id;
    GBytes *bytes;
    const char *image;
    GBytes *preview;
    gboolean pinned;
    char *masked;       // Set for a recognized secret, which never reaches the disk.
    guint expiry;
    gint64 expires;
    char *text;         // Recognized in an image.
    enum scan scan;
};

static void stop_scan(void);

// Copied text can be a password. A copy that is offered, listed or on its way
// to an app shares these bytes, and whoever lets go of them last wipes them.
struct copied { gsize length; guint8 *data; };

static void wipe_copied(gpointer data) {
    struct copied *c = data;
    explicit_bzero(c->data, c->length);
    g_free(c->data);
    g_free(c);
}

static GBytes *copied_bytes(GByteArray *array) {
    struct copied *c = g_new(struct copied, 1);
    c->length = array->len;
    c->data = g_byte_array_free(array, FALSE);
    return g_bytes_new_with_free_func(c->data, c->length, wipe_copied, c);
}

static void forget(void *item) {
    if (!item) return;
    struct entry *e = item;
    if (e->scan == SCANNING) stop_scan();
    if (e->expiry) g_source_remove(e->expiry);
    g_bytes_unref(e->bytes);
    g_clear_pointer(&e->preview, g_bytes_unref);
    g_free(e->masked);
    g_free(e->text);
    g_free(e);
}

// ---- Unmarked secrets ----
// Recognize credentials by shape alone. No entropy scoring, no lookups and no
// logging. A match returns the only description that may appear in a list.

static gboolean word(char c) { return g_ascii_isalnum(c) || c == '_' || c == '-'; }
#define HIDDEN "••••••••"

struct shape { const char *prefix; guint length; };
static const struct shape shapes[] = {
    {"sk-", 20}, {"sk_live_", 16}, {"rk_live_", 16},
    {"ghp_", 20}, {"gho_", 20}, {"ghu_", 20}, {"ghs_", 20}, {"ghr_", 20}, {"github_pat_", 20},
    {"glpat-", 16}, {"AIza", 30}, {"AKIA", 16}, {"ASIA", 16},
    {"xoxb-", 16}, {"xoxp-", 16}, {"xoxa-", 16}, {"xoxr-", 16}, {"xoxs-", 16},
    {"AGE-SECRET-KEY-1", 40},
};

static char *secret_token(const char *s, const char *end) {
    const char *stop = s;
    while (stop < end && word(*stop)) ++stop;
    for (guint i = 0; i < G_N_ELEMENTS(shapes); ++i) {
        gsize n = strlen(shapes[i].prefix);
        if ((gsize)(stop-s) < n + shapes[i].length || memcmp(s, shapes[i].prefix, n)) continue;
        guint run = 0, longest = 0, digits = 0, lower = 0;
        for (const char *p = s+n; p < stop; ++p) {
            run = g_ascii_isalnum(*p) ? run+1 : 0;
            longest = MAX(longest, run);
            digits += g_ascii_isdigit(*p) != 0;
            lower += g_ascii_islower(*p) != 0;
        }
        // Package names such as sk-learning-rate-schedulers are hyphenated words.
        if (i == 0 && (longest < 12 || (!digits && longest < 20))) continue;
        if (shapes[i].length == 16 && n == 4 && (stop-s != 20 || lower)) continue;  // AWS key IDs
        return g_strdup_printf("%s" HIDDEN "%.4s", shapes[i].prefix, stop-4);
    }
    if (end-s < 3 || memcmp(s, "eyJ", 3)) return NULL;
    // A signed JSON Web Token has three base64url parts.
    const char *p = s;
    for (int part = 0; part < 3; ++part) {
        const char *start = p;
        while (p < end && word(*p)) ++p;
        if (p-start < 8) return NULL;
        if (part < 2 && (p >= end || *p++ != '.')) return NULL;
    }
    return g_strdup_printf("eyJ" HIDDEN "%.4s", p-4);
}

static char *secret_pem(const char *s, const char *end) {
    static const char begin[] = "-----BEGIN ", kind[] = "PRIVATE KEY";
    if ((gsize)(end-s) < sizeof(begin) || memcmp(s, begin, sizeof(begin)-1)) return NULL;
    const char *name = s + sizeof(begin)-1;
    const char *limit = MIN(end, name+64);
    const char *close = memmem(name, limit-name, "-----", 5);
    if (!close || memchr(name, '\n', close-name) || !memmem(name, close-name, kind, sizeof(kind)-1)) return NULL;
    // Quoting the header alone, as in a search command, is not a key.
    limit = MIN(end, close+4096);
    guint run = 0;
    for (const char *p = close+5; p < limit; ++p) {
        run = g_ascii_isalnum(*p) || *p == '+' || *p == '/' ? run+1 : 0;
        if (run >= 16 || (limit-p >= 8 && !memcmp(p, "-----END", 8)))
            return g_strdup_printf("%.*s " HIDDEN, (int)(close-name), name);
    }
    return NULL;
}

static char *secret_url(const char *s, const char *start, const char *end) {
    const char *scheme = s, *at = NULL, *colon = NULL;
    while (scheme > start && (g_ascii_isalnum(scheme[-1]) || strchr("+.-", scheme[-1]))) --scheme;
    if (scheme == s) return NULL;
    const char *user = s+3, *p = user;
    for (; p < end && !g_ascii_isspace(*p) && !strchr("/?#\"'<>`", *p); ++p) {
        if (*p == '@') at = p;
        else if (*p == ':' && !colon) colon = p;
    }
    if (!at || !colon || colon >= at-1 || strchr("$<{*", colon[1])) return NULL;
    return g_strdup_printf("%.*s://" HIDDEN "@%.*s", (int)MIN(16, s-scheme), scheme,
                           (int)MIN(48, p-at-1), at+1);
}

static char *secret_header(const char *s, const char *end) {
    if (end-s < 13 || g_ascii_strncasecmp(s, "authorization", 13)) return NULL;
    const char *p = s+13;
    while (p < end && *p && strchr("\"' \t:=", *p)) ++p;
    if (end-p < 7 || g_ascii_strncasecmp(p, "bearer ", 7)) return NULL;
    for (p += 7; p < end && *p == ' '; ++p) {}
    const char *value = p;
    gboolean mixed = FALSE;
    for (; p < end && (word(*p) || strchr(".~+/=", *p)); ++p)
        mixed |= g_ascii_isdigit(*p) || g_ascii_islower(*p);
    return mixed && p-value >= 8 ? g_strdup("Authorization: Bearer " HIDDEN) : NULL;
}

// NAME=value where the name ends in a credential word. `s` starts the name.
static char *secret_assignment(const char *s, const char *end, gboolean line_start) {
    static const char *const words[] = {"PASSWORD", "PASSWD", "PASSPHRASE", "SECRET", "TOKEN",
        "API_KEY", "APIKEY", "API-KEY", "SECRET_KEY", "ACCESS_KEY", "PRIVATE_KEY"};
    const char *name = s, *p = s;
    gboolean shouting = TRUE, known = FALSE;
    for (; p < end && (word(*p) || *p == '.'); ++p) if (g_ascii_islower(*p)) shouting = FALSE;
    gsize n = p-name;
    for (guint i = 0; i < G_N_ELEMENTS(words) && !known; ++i) {
        gsize size = strlen(words[i]);
        known = n >= size && !g_ascii_strncasecmp(p-size, words[i], size);
    }
    // Lowercase names are also code, so accept them only on a line of their own.
    if (!known || (!shouting && !line_start)) return NULL;
    gboolean spaced = FALSE;
    for (; p < end && (*p == ' ' || *p == '\t'); ++p) spaced = TRUE;
    if (p >= end || *p != '=') return NULL;
    for (++p; p < end && (*p == ' ' || *p == '\t'); ++p) spaced = TRUE;
    char quote = p < end && (*p == '"' || *p == '\'') ? *p++ : 0;
    const char *value = p;
    gboolean digit = FALSE, letter = FALSE, code = FALSE;
    for (; p < end && *p != '\n' && *p != '\r' && (quote ? *p != quote : !g_ascii_isspace(*p)); ++p) {
        digit |= g_ascii_isdigit(*p) != 0;
        letter |= g_ascii_isalpha(*p) != 0;
        code |= *p == '(' || *p == '[' || *p == '=';
    }
    gsize length = p-value;
    if (length < 6 || strchr("$<{*=", *value)) return NULL;
    if (spaced && (!line_start || length < 16 || !digit || !letter || (code && !quote))) return NULL;
    if (!shouting && !quote) {
        if (code || value[length-1] == ',' || value[length-1] == ';') return NULL;
        while (p < end && (*p == ' ' || *p == '\t' || *p == '\r')) ++p;
        if (p < end && *p != '\n' && *p != '#') return NULL;
    }
    return g_strdup_printf("%.*s=" HIDDEN, (int)MIN(48, n), name);
}

static char *secret_label(const char *s, gsize n) {
    const char *end = s+n;
    gboolean line_start = TRUE;     // Only indentation, export or a list dash so far.
    for (const char *p = s; p < end; ++p) {
        char *label = NULL;
        gboolean boundary = p == s || !word(p[-1]);
        if (*p == '-') label = secret_pem(p, end);
        else if (*p == ':' && end-p > 3 && p[1] == '/' && p[2] == '/') label = secret_url(p, s, end);
        else if (boundary && word(*p)) {
            label = secret_token(p, end);
            if (!label) label = secret_header(p, end);
            if (!label && (line_start || strchr(" \t;&?\"'", p[-1])))
                label = secret_assignment(p, end, line_start);
        }
        if (label) {
            // Labels cut names by bytes.
            char *valid = g_utf8_make_valid(label, -1);
            g_free(label);
            return valid;
        }
        if (*p == '\n') line_start = TRUE;
        else if (line_start && boundary && end-p > 7 && !memcmp(p, "export ", 7)) p += 6;
        else if (!g_ascii_isspace(*p) && !(*p == '-' && end-p > 1 && p[1] == ' ')) line_start = FALSE;
    }
    return NULL;
}

// ---- Clean text for Paste Plain ----

static const char *skip_blank(const char *p, const char *end) {
    while (p < end && *p && strchr(" \t\r\n", *p)) ++p;
    return p;
}

static void new_line(GString *out, guint depth) {
    g_string_append_c(out, '\n');
    for (guint i = 0; i < depth; ++i) g_string_append(out, "  ");
}

// Validate one JSON value and copy its tokens unchanged, so key order and
// number precision survive. Returns the end of the value, or NULL.
static const char *format_value(const char *p, const char *end, guint depth, GString *out) {
    p = skip_blank(p, end);
    if (p >= end || depth > 64 || out->len > LMClipboardHistoryEntryBytes) return NULL;
    const char *start = p;
    if (*p == '{' || *p == '[') {
        const char open = *p, close = open == '{' ? '}' : ']';
        g_string_append_c(out, open);
        p = skip_blank(p+1, end);
        if (p < end && *p == close) { g_string_append_c(out, close); return p+1; }
        for (;;) {
            new_line(out, depth+1);
            if (open == '{') {
                p = skip_blank(p, end);
                if (p >= end || *p != '"' || !(p = format_value(p, end, depth+1, out))) return NULL;
                p = skip_blank(p, end);
                if (p >= end || *p++ != ':') return NULL;
                g_string_append(out, ": ");
            }
            if (!(p = format_value(p, end, depth+1, out))) return NULL;
            p = skip_blank(p, end);
            if (p >= end) return NULL;
            if (*p == ',') { g_string_append_c(out, ','); ++p; continue; }
            if (*p != close) return NULL;
            new_line(out, depth);
            g_string_append_c(out, close);
            return p+1;
        }
    }
    if (*p == '"') {
        for (++p; p < end && *p != '"'; ++p) {
            if ((guchar)*p < 0x20) return NULL;
            if (*p != '\\') continue;
            if (++p >= end || !*p || !strchr("\"\\/bfnrtu", *p)) return NULL;
            if (*p != 'u') continue;
            for (int i = 0; i < 4; ++i) if (++p >= end || !g_ascii_isxdigit(*p)) return NULL;
        }
        if (p >= end) return NULL;
        ++p;
    } else if (*p == '-' || g_ascii_isdigit(*p)) {
        if (*p == '-') ++p;
        if (p >= end || !g_ascii_isdigit(*p)) return NULL;
        if (*p == '0') ++p;
        else while (p < end && g_ascii_isdigit(*p)) ++p;
        if (p < end && *p == '.') {
            const char *digits = ++p;
            while (p < end && g_ascii_isdigit(*p)) ++p;
            if (p == digits) return NULL;
        }
        if (p < end && (*p == 'e' || *p == 'E')) {
            if (++p < end && (*p == '+' || *p == '-')) ++p;
            const char *digits = p;
            while (p < end && g_ascii_isdigit(*p)) ++p;
            if (p == digits) return NULL;
        }
    } else {
        static const char *const names[] = {"true", "false", "null"};
        for (int i = 0; i < 3 && p == start; ++i) {
            gsize n = strlen(names[i]);
            if ((gsize)(end-p) >= n && !memcmp(p, names[i], n)) p += n;
        }
        if (p == start) return NULL;
    }
    g_string_append_len(out, start, p-start);
    return p;
}

// Compact JSON only. A document someone already laid out keeps its layout.
static GString *format_json(const char *s, gsize n) {
    const char *end = s+n;
    s = skip_blank(s, end);
    if (s >= end || (*s != '{' && *s != '[') || memchr(s, '\n', end-s)) return NULL;
    GString *out = g_string_new(NULL);
    const char *p = format_value(s, end, 0, out);
    if (p && skip_blank(p, end) == end && out->len <= LMClipboardHistoryEntryBytes) return out;
    g_string_free(out, TRUE);
    return NULL;
}

// Drop terminal escapes and control characters, then blank lines at either end.
static GString *clean(const char *s, gsize n) {
    GString *out = g_string_sized_new(n);
    for (const char *p = s, *end = s+n; p < end; ++p) {
        guchar c = *p;
        if (c == 0x1b) {
            if (++p >= end) break;
            if (*p == '[') {        // CSI: parameters, then one final byte
                do ++p; while (p < end && *p >= 0x20 && *p < 0x40);
                if (p < end && (*p < 0x40 || *p > 0x7e)) --p;
            } else if (strchr("]P^_X", *p)) {  // OSC and strings, up to BEL or ST
                const char *q = p;
                while (++q < end && *q != 7 && *q != 0x1b && *q != '\n') {}
                if (q < end && *q == 0x1b && q+1 < end && q[1] == '\\') ++q;
                else if (q >= end || *q != 7) --q;
                p = q;
            } else if (*p >= 0x20 && *p < 0x30) ++p;     // Character set
        } else if (c == '\r') {
            if (p+1 >= end || p[1] != '\n') g_string_append_c(out, '\n');
        } else if (c == '\n' || c == '\t' || (c >= 0x20 && c != 0x7f)) g_string_append_c(out, c);
    }
    gsize start = 0, stop = out->len;
    while (stop && strchr(" \t\n", out->str[stop-1])) --stop;
    for (gsize i = 0; i < stop && strchr(" \t\n", out->str[i]); ++i)
        if (out->str[i] == '\n') start = i+1;
    g_string_truncate(out, stop);
    g_string_erase(out, 0, start);
    return out;
}

static GBytes *plain(struct entry *e, gboolean *json) {
    gsize n;
    const char *s = g_bytes_get_data(e->bytes, &n);
    GString *text = clean(s, n), *pretty = format_json(text->str, text->len);
    if (json) *json = pretty != NULL;
    if (pretty) { g_string_free(text, TRUE); text = pretty; }
    return g_string_free_to_bytes(text);
}

static char *build_store_dir(void) {
    const char *state = g_getenv("XDG_STATE_HOME");
    if (state && *state == '/')
        return g_build_filename(state, "lumenstep", "clipboard-history", NULL);
    const char *home = g_get_home_dir();
    if (!home || !*home) return NULL;
    return g_build_filename(home, ".local", "state", "lumenstep", "clipboard-history", NULL);
}

static gboolean ensure_store_dir(gboolean create) {
    if (!store_dir) return FALSE;
    if (create && g_mkdir_with_parents(store_dir, 0700) != 0) return FALSE;
    struct stat st;
    if (lstat(store_dir, &st) != 0 || !S_ISDIR(st.st_mode) || st.st_uid != getuid()) return FALSE;
    if (create) {
        if ((st.st_mode & 0077) != 0 && chmod(store_dir, 0700) != 0) return FALSE;
    } else if ((st.st_mode & 0077) != 0) {
        return FALSE;
    }
    return TRUE;
}

static gboolean write_private_file(const char *path, const guint8 *buf, gsize len) {
    char *tmp = g_build_filename(store_dir, ".tmp-XXXXXX", NULL);
    mode_t old_mask = umask(0077);
    int fd = mkostemp(tmp, O_CLOEXEC);
    umask(old_mask);
    if (fd < 0) { g_free(tmp); return FALSE; }
    gsize off = 0;
    while (off < len) {
        ssize_t n = write(fd, buf + off, len - off);
        if (n < 0 && errno == EINTR) continue;
        if (n <= 0) goto fail;
        off += (gsize)n;
    }
    if (fchmod(fd, 0600) != 0 || fsync(fd) != 0) goto fail;
    if (close(fd) != 0) { fd = -1; goto fail; }
    fd = -1;
    if (rename(tmp, path) != 0) goto fail;
    g_free(tmp);
    return TRUE;
fail:
    if (fd >= 0) close(fd);
    unlink(tmp);
    g_free(tmp);
    return FALSE;
}

static guint8 *read_private_file(const char *path, gsize max_size, gsize *out_size) {
    int fd = open(path, O_RDONLY | O_NOFOLLOW | O_CLOEXEC);
    if (fd < 0) return NULL;
    struct stat st;
    if (fstat(fd, &st) != 0 || !S_ISREG(st.st_mode) || st.st_uid != getuid() ||
        (st.st_mode & 0077) != 0 || st.st_size <= 0 || (gsize)st.st_size > max_size) {
        close(fd);
        return NULL;
    }
    gsize total = (gsize)st.st_size;
    guint8 *buf = g_malloc(total);
    gsize off = 0;
    while (off < total) {
        ssize_t n = read(fd, buf + off, total - off);
        if (n < 0 && errno == EINTR) continue;
        if (n <= 0) { g_free(buf); close(fd); return NULL; }
        off += (gsize)n;
    }
    close(fd);
    *out_size = total;
    return buf;
}

static gboolean blob_in_use(guint64 blob_id) {
    for (GList *l = entries.head; l; l = l->next) {
        struct entry *e = l->data;
        if (e->image && e->blob_id == blob_id) return TRUE;
    }
    return FALSE;
}

static void gc_store_dir(gboolean wipe_all) {
    if (!store_dir) return;
    int dfd = open(store_dir, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC);
    if (dfd < 0) return;
    struct stat st;
    if (fstat(dfd, &st) != 0 || !S_ISDIR(st.st_mode) || st.st_uid != getuid()) {
        close(dfd);
        return;
    }
    DIR *dir = fdopendir(dfd);
    if (!dir) { close(dfd); return; }
    struct dirent *de;
    while ((de = readdir(dir))) {
        const char *name = de->d_name;
        if (!strcmp(name, ".") || !strcmp(name, "..")) continue;
        if (wipe_all) {
            if (!strcmp(name, "index.bin") || g_str_has_prefix(name, ".tmp-") ||
                (g_str_has_prefix(name, "img-") && g_str_has_suffix(name, ".bin")))
                unlinkat(dfd, name, 0);
        } else if (g_str_has_prefix(name, ".tmp-")) {
            unlinkat(dfd, name, 0);
        } else if (g_str_has_prefix(name, "img-") && g_str_has_suffix(name, ".bin")) {
            char *end = NULL;
            guint64 bid = g_ascii_strtoull(name + 4, &end, 10);
            if (!bid || !end || strcmp(end, ".bin") != 0 || !blob_in_use(bid))
                unlinkat(dfd, name, 0);
        }
    }
    fsync(dfd);
    closedir(dir);
    if (wipe_all) rmdir(store_dir);
}

static void wipe_store(void) {
    gc_store_dir(TRUE);
}

enum { SAVED_PINNED = 1, SAVED_SCANNED = 2, SAVED_SHOWS_SECRET = 4 };

static void save_store(void) {
    if (!store_dir || !persist || !enabled) return;
    guint saved_entries = 0;
    for (GList *l = entries.head; l; l = l->next) saved_entries += !((struct entry *)l->data)->masked;
    if (!saved_entries) {
        wipe_store();
        return;
    }
    if (!ensure_store_dir(TRUE)) return;
    for (GList *l = entries.head; l; l = l->next) {
        struct entry *e = l->data;
        if (!e->image) continue;
        if (!e->blob_id) e->blob_id = ++next_blob_id;
        char name[48];
        g_snprintf(name, sizeof(name), "img-%" G_GUINT64_FORMAT ".bin", e->blob_id);
        char *path = g_build_filename(store_dir, name, NULL);
        struct stat st;
        gsize len;
        const guint8 *data = g_bytes_get_data(e->bytes, &len);
        gboolean ok = lstat(path, &st) == 0 && S_ISREG(st.st_mode) &&
                      st.st_uid == getuid() && (st.st_mode & 0077) == 0 &&
                      (gsize)st.st_size == len;
        if (!ok) ok = write_private_file(path, data, len);
        g_free(path);
        if (!ok) return;
    }
    GByteArray *buf = g_byte_array_new();
    g_byte_array_append(buf, (const guint8 *)"LUMENCL1", 8);
    guint32 count_le = GUINT32_TO_LE(saved_entries);
    g_byte_array_append(buf, (const guint8 *)&count_le, 4);
    for (GList *l = entries.head; l; l = l->next) {
        struct entry *e = l->data;
        if (e->masked) continue;
        gsize orig_len = g_bytes_get_size(e->bytes);
        gsize data_len;
        const guint8 *data = g_bytes_get_data(e->image ? e->preview : e->bytes, &data_len);
        // Recognized text trails the thumbnail, after the end of its PNG, and
        // the flags use bytes that were zero. Either release reads the other's store.
        gsize text_len = e->text ? strlen(e->text) : 0;
        if (data_len + text_len > 65536) text_len = 0;
        guint8 rec[24] = {0};
        rec[0] = !e->image ? 0 : (!strcmp(e->image, "image/png") ? 1 : 2);
        rec[1] = (e->pinned ? SAVED_PINNED : 0) | (e->scan == SCANNED ? SAVED_SCANNED : 0) |
                 (e->scan == SHOWS_SECRET ? SAVED_SHOWS_SECRET : 0);
        guint16 tlen_le = GUINT16_TO_LE((guint16)text_len);
        memcpy(rec + 2, &tlen_le, 2);
        guint32 dlen_le = GUINT32_TO_LE((guint32)(data_len + text_len));
        guint64 bid_le = GUINT64_TO_LE(e->image ? e->blob_id : 0);
        guint64 olen_le = GUINT64_TO_LE((guint64)orig_len);
        memcpy(rec + 4, &dlen_le, 4);
        memcpy(rec + 8, &bid_le, 8);
        memcpy(rec + 16, &olen_le, 8);
        g_byte_array_append(buf, rec, sizeof(rec));
        g_byte_array_append(buf, data, data_len);
        if (text_len) g_byte_array_append(buf, (const guint8 *)e->text, text_len);
    }
    char *index_path = g_build_filename(store_dir, "index.bin", NULL);
    gboolean saved = write_private_file(index_path, buf->data, buf->len);
    g_free(index_path);
    g_byte_array_unref(buf);
    if (saved) gc_store_dir(FALSE);
}

static gboolean valid_image_bytes(const char *kind, const guint8 *buf, gsize len) {
    static const guint8 png_sig[8] = {0x89, 'P', 'N', 'G', '\r', '\n', 0x1a, '\n'};
    if (!strcmp(kind, "image/png")) return len >= sizeof(png_sig) && !memcmp(buf, png_sig, sizeof(png_sig));
    return len >= 2 && buf[0] == 0xff && buf[1] == 0xd8;
}

// ---- Text in images ----
// One low-priority job at a time, after the image is already in the list.

static GSubprocess *scanner;
static guint64 scanning_blob;
static guint scan_timeout;
static void scan_next(void);

static struct entry *scanning_entry(void) {
    for (GList *l = entries.head; l; l = l->next) {
        struct entry *e = l->data;
        if (e->scan == SCANNING && e->blob_id == scanning_blob) return e;
    }
    return NULL;
}

static void stop_scan(void) {
    if (scan_timeout) g_source_remove(scan_timeout);
    scan_timeout = 0;
    if (!scanner) return;
    g_subprocess_force_exit(scanner);
    g_clear_object(&scanner);
}

static void pause_scan(void) {
    struct entry *e = scanner ? scanning_entry() : NULL;
    if (e) e->scan = UNREAD;
    stop_scan();
}

static gboolean scan_expired(gpointer unused) {
    scan_timeout = 0;
    if (scanner) g_subprocess_force_exit(scanner);     // recognized() reports the failure.
    return G_SOURCE_REMOVE;
}

// Keep lines with words in them. Photos produce stray punctuation.
static char *tidy(const char *s, gsize n) {
    GString *out = g_string_new(NULL);
    gboolean gap = FALSE;
    char *valid = g_utf8_make_valid(s, n), *cursor = valid, *line;
    while ((line = strsep(&cursor, "\n\f"))) {
        guint letters = 0, marks = 0, streak = 0, longest = 0;
        for (char *p = line; *p; p = g_utf8_next_char(p)) {
            gunichar c = g_utf8_get_char(p);
            if (c < 0x20 || c == 0x7f) { *p = ' '; c = ' '; }
            streak = g_unichar_isalnum(c) ? streak+1 : 0;
            longest = MAX(longest, streak);
            if (streak) ++letters;
            else if (c != ' ') ++marks;
        }
        g_strstrip(line);
        if (longest < 2 || letters < marks) { gap = TRUE; continue; }
        if (out->len) g_string_append(out, gap ? "\n\n" : "\n");
        gap = FALSE;
        g_string_append(out, line);
    }
    g_free(valid);
    if (out->len > TEXT_IN_IMAGE_BYTES)
        g_string_truncate(out, g_utf8_find_prev_char(out->str, out->str + TEXT_IN_IMAGE_BYTES + 1) - out->str);
    return g_string_free_and_steal(out);
}

static void recognized(GObject *child, GAsyncResult *result, gpointer unused) {
    GBytes *output = NULL;
    gboolean ok = g_subprocess_communicate_finish(G_SUBPROCESS(child), result, &output, NULL, NULL)
        && g_subprocess_get_successful(G_SUBPROCESS(child)) && output;
    if ((GObject *)scanner == child) {
        struct entry *e = scanning_entry();
        g_clear_object(&scanner);
        stop_scan();
        if (e) {
            e->scan = ok ? SCANNED : FAILED;
            gsize n = 0;
            const char *s = ok ? g_bytes_get_data(output, &n) : NULL;
            char *text = n ? tidy(s, n) : NULL;
            char *secret = text ? secret_label(text, strlen(text)) : NULL;
            // A key in a screenshot must not become searchable or saved as text.
            if (secret) e->scan = SHOWS_SECRET;
            else if (text && *text) e->text = g_steal_pointer(&text);
            g_free(secret);
            g_free(text);
            if (ok) save_store();
        }
        scan_next();
    }
    g_clear_pointer(&output, g_bytes_unref);
}

static void scan_next(void) {
    if (scanner || locked || !enabled || !preview_path) return;
    for (GList *l = entries.head; l; l = l->next) {
        struct entry *e = l->data;
        if (!e->image || e->scan != UNREAD) continue;
        scanner = g_subprocess_new(G_SUBPROCESS_FLAGS_STDIN_PIPE | G_SUBPROCESS_FLAGS_STDOUT_PIPE |
            G_SUBPROCESS_FLAGS_STDERR_SILENCE, NULL, preview_path, e->image, "text", NULL);
        e->scan = scanner ? SCANNING : FAILED;
        if (!scanner) continue;
        scanning_blob = e->blob_id;
        scan_timeout = g_timeout_add(4500, scan_expired, NULL);
        g_subprocess_communicate_async(scanner, e->bytes, NULL, recognized, NULL);
        return;
    }
}

static void load_store(void) {
    if (!store_dir || !persist || !enabled) return;
    if (!ensure_store_dir(FALSE)) return;
    char *index_path = g_build_filename(store_dir, "index.bin", NULL);
    gsize size = 0;
    guint8 *raw = read_private_file(index_path, 2 * 1024 * 1024, &size);
    g_free(index_path);
    if (!raw) return;
    if (size < 12 || memcmp(raw, "LUMENCL1", 8) != 0) {
        g_free(raw);
        return;
    }
    guint32 count_le;
    memcpy(&count_le, raw + 8, 4);
    guint32 count = GUINT32_FROM_LE(count_le);
    if (count > LMClipboardHistoryEntries) {
        g_free(raw);
        return;
    }
    GPtrArray *loaded = g_ptr_array_new_with_free_func(forget);
    gsize pos = 12, image_total = 0;
    guint pins = 0;
    gboolean dirty = FALSE;
    for (guint32 i = 0; i < count; ++i) {
        if (pos + 24 > size) { dirty = TRUE; break; }
        guint8 kind = raw[pos], flags = raw[pos + 1];
        guint16 tlen_le;
        memcpy(&tlen_le, raw + pos + 2, 2);
        gsize text_len = GUINT16_FROM_LE(tlen_le);
        guint32 dlen_le;
        guint64 bid_le, olen_le;
        memcpy(&dlen_le, raw + pos + 4, 4);
        memcpy(&bid_le, raw + pos + 8, 8);
        memcpy(&olen_le, raw + pos + 16, 8);
        guint32 data_len = GUINT32_FROM_LE(dlen_le);
        guint64 blob_id = GUINT64_FROM_LE(bid_le);
        guint64 orig_len = GUINT64_FROM_LE(olen_le);
        pos += 24;
        if (pos + data_len > size) { dirty = TRUE; break; }
        const guint8 *payload = raw + pos;
        pos += data_len;
        if (kind == 0) {
            if (!data_len || data_len > LMClipboardHistoryEntryBytes || orig_len != data_len ||
                !g_utf8_validate((const char *)payload, data_len, NULL)) {
                dirty = TRUE;
                continue;
            }
            // Scrub secrets that an earlier release saved.
            char *masked = secret_label((const char *)payload, data_len);
            if (masked) {
                g_free(masked);
                dirty = TRUE;
                continue;
            }
            struct entry *e = g_new0(struct entry, 1);
            e->bytes = g_bytes_new(payload, data_len);
            e->pinned = (flags & SAVED_PINNED) && pins++ < PINS;
            g_ptr_array_add(loaded, e);
        } else if (kind == 1 || kind == 2) {
            const char *mime_kind = kind == 1 ? "image/png" : "image/jpeg";
            if (!images || !blob_id || !orig_len || orig_len > LMClipboardImageBytes ||
                data_len <= 16 || data_len > 65536 || text_len > TEXT_IN_IMAGE_BYTES ||
                text_len + 16 >= data_len ||
                !g_utf8_validate((const char *)payload + data_len - text_len, text_len, NULL)) {
                dirty = TRUE;
                continue;
            }
            uint32_t dims[2];
            memcpy(dims, payload, sizeof(dims));
            static const guint8 png_sig[8] = {0x89, 'P', 'N', 'G', '\r', '\n', 0x1a, '\n'};
            if (!dims[0] || !dims[1] || dims[0] > LMClipboardImageEdge || dims[1] > LMClipboardImageEdge ||
                (guint64)dims[0] * dims[1] > LMClipboardImagePixels ||
                memcmp(payload + 8, png_sig, sizeof(png_sig)) != 0) {
                dirty = TRUE;
                continue;
            }
            if (image_total + orig_len > LMClipboardHistoryImageBytes) {
                dirty = TRUE;
                continue;
            }
            char name[48];
            g_snprintf(name, sizeof(name), "img-%" G_GUINT64_FORMAT ".bin", blob_id);
            char *blob_path = g_build_filename(store_dir, name, NULL);
            gsize blob_len = 0;
            guint8 *blob = read_private_file(blob_path, LMClipboardImageBytes, &blob_len);
            g_free(blob_path);
            if (!blob || blob_len != orig_len || !valid_image_bytes(mime_kind, blob, blob_len)) {
                g_free(blob);
                dirty = TRUE;
                continue;
            }
            image_total += blob_len;
            if (blob_id > next_blob_id) next_blob_id = blob_id;
            struct entry *e = g_new0(struct entry, 1);
            e->blob_id = blob_id;
            e->image = mime_kind;
            e->bytes = g_bytes_new_take(blob, blob_len);
            e->preview = g_bytes_new(payload, data_len - text_len);
            if (text_len) e->text = g_strndup((const char *)payload + data_len - text_len, text_len);
            if (flags & SAVED_SHOWS_SECRET) e->scan = SHOWS_SECRET;
            else if (flags & SAVED_SCANNED) e->scan = SCANNED;
            e->pinned = (flags & SAVED_PINNED) && pins++ < PINS;
            g_ptr_array_add(loaded, e);
        } else {
            dirty = TRUE;
        }
    }
    if (pos != size) dirty = TRUE;
    g_free(raw);
    for (gint i = (gint)loaded->len - 1; i >= 0; --i) {
        struct entry *e = g_ptr_array_index(loaded, i);
        e->id = ++sequence;
        g_queue_push_head(&entries, e);
    }
    g_ptr_array_set_free_func(loaded, NULL);
    g_ptr_array_free(loaded, TRUE);
    if (dirty) save_store();
    else gc_store_dir(FALSE);
    scan_next();
}

static gboolean secret_expired(gpointer data) {
    ((struct entry *)data)->expiry = 0;
    g_queue_remove(&entries, data);
    forget(data);
    notify_count(FALSE);
    return G_SOURCE_REMOVE;
}

static void keep_briefly(struct entry *e) {
    if (e->expiry) g_source_remove(e->expiry);
    e->expiry = g_timeout_add(secret_seconds * 1000, secret_expired, e);
    e->expires = g_get_monotonic_time() + secret_seconds * G_USEC_PER_SEC;
}

static void forget_secrets(void) {
    for (GList *l = entries.head, *next; l; l = next) {
        next = l->next;
        if (!((struct entry *)l->data)->masked) continue;
        forget(l->data);
        g_queue_delete_link(&entries, l);
    }
    notify_count(FALSE);
}

// Pins stay inside both limits, so they displace older copies and never grow the list.
static void evict(void) {
    gsize total = 0;
    for (GList *l = entries.head; l; l = l->next) {
        struct entry *e = l->data;
        if (e->image && e->pinned) total += g_bytes_get_size(e->bytes);
    }
    // Evict old images before unrelated text if only the byte budget is full.
    for (GList *l = entries.head, *next; l; l = next) {
        next = l->next;
        struct entry *old = l->data;
        if (!old->image || old->pinned) continue;
        total += g_bytes_get_size(old->bytes);
        if (total > LMClipboardHistoryImageBytes) {
            g_queue_delete_link(&entries, l);
            forget(old);
        }
    }
    for (GList *l = entries.tail, *next; l && entries.length > LMClipboardHistoryEntries; l = next) {
        next = l->prev;
        struct entry *old = l->data;
        if (old->pinned) continue;
        g_queue_delete_link(&entries, l);
        forget(old);
    }
}

static void remember(GBytes *bytes, guint64 id, const char *image, GBytes *preview) {
    gsize n;
    const char *s = g_bytes_get_data(bytes, &n);
    if (!n || (image ? !images || !preview : !g_utf8_validate(s, n, NULL))) return;
    for (GList *l = entries.head; l; l = l->next) {
        struct entry *e = l->data;
        if (image == e->image && g_bytes_equal(bytes, e->bytes)) {
            e->id = id;
            if (e->masked) keep_briefly(e);
            g_queue_unlink(&entries, l);
            g_queue_push_head_link(&entries, l);
            save_store();
            return;
        }
    }
    struct entry *e = g_new0(struct entry, 1);
    e->id = id;
    e->blob_id = image ? ++next_blob_id : 0;
    e->bytes = g_bytes_ref(bytes);
    e->image = image;
    e->preview = preview ? g_bytes_ref(preview) : NULL;
    if (!image && (e->masked = secret_label(s, n))) keep_briefly(e);
    g_queue_push_head(&entries, e);
    evict();
    notify_count(FALSE);
    save_store();
    scan_next();
}

// A full set of pinned images still leaves room to remember the next one.
static gboolean toggle_pin(struct entry *e) {
    if (e->masked) return FALSE;
    if (!e->pinned) {
        guint pins = 0;
        gsize total = e->image ? g_bytes_get_size(e->bytes) : 0;
        for (GList *l = entries.head; l; l = l->next) {
            struct entry *other = l->data;
            if (!other->pinned) continue;
            ++pins;
            if (other->image) total += g_bytes_get_size(other->bytes);
        }
        if (pins >= PINS || (e->image && total > LMClipboardHistoryImageBytes - LMClipboardImageBytes))
            return FALSE;
    }
    e->pinned = !e->pinned;
    save_store();
    return TRUE;
}

// Bound concurrent reads and commit in offer order, even with slow senders.
// EOF alone completes a transfer. Never keep a prefix of an oversized copy.
struct transfer {
    int fd;
    guint watch, timeout;
    guint64 id;
    GByteArray *data;
    const char *image;
    GBytes *bytes, *preview;
    GSubprocess *decoder;
    gboolean done;
};

static void stop_read(struct transfer *t) {
    if (t->watch) g_source_remove(t->watch);
    if (t->timeout) g_source_remove(t->timeout);
    if (t->fd >= 0) close(t->fd);
    t->watch = t->timeout = 0;
    t->fd = -1;
}

static void complete(struct transfer *t, gboolean success) {
    stop_read(t);
    if (t->decoder) {
        g_subprocess_force_exit(t->decoder);
        g_clear_object(&t->decoder);
    }
    if (t->data) {
        if (success) t->bytes = copied_bytes(t->data);
        else g_byte_array_unref(t->data);
        t->data = NULL;
    }
    if (!success) {
        g_clear_pointer(&t->bytes, g_bytes_unref);
        g_clear_pointer(&t->preview, g_bytes_unref);
    }
    t->done = TRUE;
    while ((t = g_queue_peek_head(&pending)) && t->done) {
        if (t->bytes && enabled && !locked) remember(t->bytes, t->id, t->image, t->preview);
        g_clear_pointer(&t->bytes, g_bytes_unref);
        g_clear_pointer(&t->preview, g_bytes_unref);
        g_free(g_queue_pop_head(&pending));
    }
}

static void clear_memory(void) {
    while (pending.head) complete(pending.head->data, FALSE);
    g_queue_clear_full(&entries, forget);
    notify_count(FALSE);
}

static void purge(void) {
    clear_memory();
    wipe_store();
}

static gboolean expire(gpointer data) {
    complete(data, FALSE);
    return G_SOURCE_REMOVE;
}

// A late reply from a purged or expired decoder cannot resurrect an entry.
static void decoded(GObject *child, GAsyncResult *result, gpointer unused) {
    GBytes *preview = NULL;
    gboolean ok = g_subprocess_communicate_finish(G_SUBPROCESS(child), result, &preview, NULL, NULL)
        && g_subprocess_get_successful(G_SUBPROCESS(child)) && preview
        && g_bytes_get_size(preview) > 8 && g_bytes_get_size(preview) <= 65536;
    for (GList *l = pending.head; l; l = l->next) {
        struct transfer *t = l->data;
        if ((GObject *)t->decoder != child) continue;
        g_clear_object(&t->decoder);
        if (ok) t->preview = g_bytes_ref(preview);
        complete(t, ok);
        break;
    }
    g_clear_pointer(&preview, g_bytes_unref);
}

static void decode(struct transfer *t) {
    stop_read(t);
    t->bytes = g_byte_array_free_to_bytes(t->data);
    t->data = NULL;
    t->decoder = g_subprocess_new(G_SUBPROCESS_FLAGS_STDIN_PIPE | G_SUBPROCESS_FLAGS_STDOUT_PIPE |
        G_SUBPROCESS_FLAGS_STDERR_SILENCE, NULL, preview_path, t->image, NULL);
    if (!t->decoder) { complete(t, FALSE); return; }
    t->timeout = g_timeout_add(4500, expire, t);
    g_subprocess_communicate_async(t->decoder, t->bytes, NULL, decoded, NULL);
}

static gboolean read_offer(int fd, GIOCondition flags, gpointer data) {
    struct transfer *t = data;
    guint8 buffer[8192];
    gsize limit = t->image ? LMClipboardImageBytes : LMClipboardHistoryEntryBytes;
    // Give lock and preference events a chance to run during large copies.
    for (unsigned i = 0; i < 32; ++i) {
        ssize_t n = read(fd, buffer, sizeof(buffer));
        if (n < 0 && (errno == EAGAIN || errno == EINTR)) return G_SOURCE_CONTINUE;
        if (n <= 0 || t->data->len + n > limit) {
            if (!n && t->image && t->data->len) decode(t);
            else complete(t, n == 0);
            return G_SOURCE_REMOVE;
        }
        g_byte_array_append(t->data, buffer, n);
    }
    return G_SOURCE_CONTINUE;
}

static void offered(void *ctx, struct zwlr_data_control_offer_v1 *item, const char *type) {
    char *lower = g_ascii_strdown(type, -1);
    if (!strcmp(lower, OWN)) own_offer = TRUE;
    const char *blocked[] = { OWN, "sensitive", "password", "private", "secret", "concealed",
        "transient", "exclude", "no-history", "nohistory", "no-store", "ignore",
        "text/uri-list", "copied-files", "file-list", "x-kde-cutselection", NULL };
    for (int i = 0; blocked[i]; ++i)
        if (strstr(lower, blocked[i])) excluded = TRUE;
    if (g_str_has_prefix(lower, "image/")) {
        offers_image = TRUE;
        if (!strcmp(lower, "image/png") || (!image_type && !strcmp(lower, "image/jpeg"))) {
            image_type = !strcmp(lower, "image/png") ? "image/png" : "image/jpeg";
            g_free(mime);
            mime = g_strdup(type);
        }
    } else if (!image_type && (!strcmp(lower, UTF8) || !strcmp(lower, "text/plain; charset=utf-8") ||
        (!mime && (!strcmp(lower, "text/plain") || !strcmp(lower, "utf8_string"))))) {
        g_free(mime);
        mime = g_strdup(type);
    }
    g_free(lower);
}

static void created(void *ctx, struct zwlr_data_control_device_v1 *dev,
                    struct zwlr_data_control_offer_v1 *item) {
    static const struct zwlr_data_control_offer_v1_listener events = {offered};
    g_clear_pointer(&mime, g_free);
    image_type = NULL;
    offers_image = own_offer = excluded = FALSE;
    zwlr_data_control_offer_v1_add_listener(item, &events, NULL);
}

static void selected(void *ctx, struct zwlr_data_control_device_v1 *dev,
                     struct zwlr_data_control_offer_v1 *item) {
    if (offer) zwlr_data_control_offer_v1_destroy(offer);
    offer = item;
    selection_id = item && own_offer ? published_id : 0;
    if (!item || initial || !enabled || locked || excluded || !mime ||
        g_file_test(lock_path, G_FILE_TEST_EXISTS)) return;
    if (offers_image) {
        if (!images || !image_type) return;  // Never collect fallback text.
        unsigned count = 0;
        for (GList *l = pending.head; l; l = l->next)
            if (((struct transfer *)l->data)->image) ++count;
        if (count >= LMClipboardImageTransfers) return;
    }
    int pipefd[2];
    if (pipe2(pipefd, O_CLOEXEC)) return;
    if (pending.length >= LMClipboardHistoryEntries) complete(pending.head->data, FALSE);
    struct transfer *t = g_new0(struct transfer, 1);
    selection_id = t->id = ++sequence;
    t->image = image_type;
    t->fd = pipefd[0];
    t->data = g_byte_array_new();
    g_queue_push_tail(&pending, t);
    fcntl(t->fd, F_SETFL, O_NONBLOCK);
    t->watch = g_unix_fd_add(t->fd, READABLE, read_offer, t);
    t->timeout = g_timeout_add(t->image ? 5000 : 1500, expire, t);
    zwlr_data_control_offer_v1_receive(item, mime, pipefd[1]);
    close(pipefd[1]);
}

static void dismiss(void);
static void end_stage(void);
static void cleanup_and_exit(int code) {
    dismiss();
    end_stage();
    clear_memory();
    if (!persist) wipe_store();
    if (server_fd >= 0) close(server_fd);
    if (sock_path) unlink(sock_path);
    _exit(code);
}

static void finished(void *ctx, struct zwlr_data_control_device_v1 *dev) { cleanup_and_exit(1); }
static void global(void *ctx, struct wl_registry *registry, uint32_t name,
                   const char *interface, uint32_t version) {
    if (!seat && !strcmp(interface, "wl_seat"))
        seat = wl_registry_bind(registry, name, &wl_seat_interface, 1);
    // v1 observes only the explicit clipboard. No PRIMARY or drag objects.
    if (!manager && !strcmp(interface, zwlr_data_control_manager_v1_interface.name))
        manager = wl_registry_bind(registry, name, &zwlr_data_control_manager_v1_interface, 1);
}
static void removed(void *ctx, struct wl_registry *registry, uint32_t name) {}

static gboolean dispatch(int fd, GIOCondition flags, gpointer data) {
    if ((flags & (G_IO_ERR | G_IO_HUP)) || wl_display_dispatch(display) < 0 || wl_display_flush(display) < 0)
        cleanup_and_exit(1);
    return G_SOURCE_CONTINUE;
}

// Copy publishes an independent selection. Clearing the list doesn't revoke it.
struct writer { int fd; guint watch, timeout; GBytes *bytes; gsize offset; };
static unsigned writers;
static gboolean close_writer(gpointer data) {
    struct writer *w = data;
    g_source_remove(w->watch);
    g_source_remove(w->timeout);
    close(w->fd);
    g_bytes_unref(w->bytes);
    g_free(w);
    --writers;
    return G_SOURCE_REMOVE;
}

static gboolean write_ready(int fd, GIOCondition flags, gpointer data) {
    struct writer *w = data;
    gsize len;
    const char *buf = g_bytes_get_data(w->bytes, &len);
    ssize_t n = write(fd, buf + w->offset, len - w->offset);
    if (n < 0 && (errno == EAGAIN || errno == EINTR)) return G_SOURCE_CONTINUE;
    if (n <= 0 || (w->offset += n) == len) return close_writer(w);
    return G_SOURCE_CONTINUE;
}

static void send_copy(void *ctx, struct zwlr_data_control_source_v1 *source,
                      const char *type, int fd) {
    if (writers >= 8 || !strcmp(type, OWN) || !strcmp(type, SENSITIVE) || fcntl(fd, F_SETFL, O_NONBLOCK)) {
        close(fd);
        return;
    }
    struct writer *w = g_new0(struct writer, 1);
    ++writers;
    w->fd = fd;
    w->bytes = g_bytes_ref(ctx);
    w->watch = g_unix_fd_add(fd, G_IO_OUT|G_IO_HUP|G_IO_ERR, write_ready, w);
    w->timeout = g_timeout_add(g_str_has_prefix(type, "image/") ? 5000 : 1500, close_writer, w);
}

static void cancelled(void *ctx, struct zwlr_data_control_source_v1 *source) {
    g_bytes_unref(ctx);
    zwlr_data_control_source_v1_destroy(source);
}

static void publish(struct entry *e, GBytes *bytes, const char *image) {
    static const struct zwlr_data_control_source_v1_listener events = {send_copy, cancelled};
    struct zwlr_data_control_source_v1 *source = zwlr_data_control_manager_v1_create_data_source(manager);
    zwlr_data_control_source_v1_add_listener(source, &events, g_bytes_ref(bytes));
    published_id = e->id;
    if (image) zwlr_data_control_source_v1_offer(source, image);
    else {
        zwlr_data_control_source_v1_offer(source, UTF8);
        zwlr_data_control_source_v1_offer(source, "text/plain");
    }
    if (e->masked) zwlr_data_control_source_v1_offer(source, SENSITIVE);
    zwlr_data_control_source_v1_offer(source, OWN);
    zwlr_data_control_device_v1_set_selection(device, source);
    if (wl_display_flush(display) < 0) cleanup_and_exit(1);
}

// ---- Ask Assistant ----
// Leave one unsent attachment with the session's Assistant broker over its
// private socket. The broker writes its state before it reads, so keep
// draining until it closes the connection.

struct stage {
    int fd;
    guint in, out, timeout;
    GString *line;
    gsize offset;
    char *folder, *path;
    GSubprocess *converter;
    gboolean sent;
};
static struct stage *stage;

static void end_stage(void) {
    struct stage *t = g_steal_pointer(&stage);
    if (!t) return;
    if (t->in) g_source_remove(t->in);
    if (t->out) g_source_remove(t->out);
    if (t->timeout) g_source_remove(t->timeout);
    close(t->fd);
    if (t->converter) {
        g_subprocess_force_exit(t->converter);
        g_object_unref(t->converter);
    }
    if (!t->sent && t->path) unlink(t->path);
    if (!t->sent && t->folder) rmdir(t->folder);
    if (t->line) g_string_free(t->line, TRUE);
    g_free(t->folder);
    g_free(t->path);
    g_free(t);
}

static gboolean stage_expired(gpointer unused) {
    stage->timeout = 0;
    end_stage();
    return G_SOURCE_REMOVE;
}

static gboolean stage_read(int fd, GIOCondition flags, gpointer unused) {
    char buffer[16384];
    ssize_t n = read(fd, buffer, sizeof(buffer));
    if (n > 0 || (n < 0 && (errno == EAGAIN || errno == EINTR))) return G_SOURCE_CONTINUE;
    stage->in = 0;
    end_stage();
    return G_SOURCE_REMOVE;
}

static gboolean stage_write(int fd, GIOCondition flags, gpointer unused) {
    ssize_t n = send(fd, stage->line->str + stage->offset, stage->line->len - stage->offset, MSG_NOSIGNAL);
    if (n < 0 && (errno == EAGAIN || errno == EINTR)) return G_SOURCE_CONTINUE;
    if (n > 0 && (stage->offset += n) < stage->line->len) return G_SOURCE_CONTINUE;
    stage->out = 0;
    if (n <= 0) { end_stage(); return G_SOURCE_REMOVE; }
    stage->sent = TRUE;
    shutdown(fd, SHUT_WR);
    return G_SOURCE_REMOVE;
}

static void append_json(GString *out, const char *s, gsize n) {
    g_string_append_c(out, '"');
    for (const char *end = s+n; s < end; ++s) {
        if (*s == '"' || *s == '\\') g_string_append_c(out, '\\');
        if ((guchar)*s < 0x20) g_string_append_printf(out, "\\u%04x", *s);
        else g_string_append_c(out, *s);
    }
    g_string_append_c(out, '"');
}

static char *stage_token(void) {
    return g_strdup_printf("%08x%08x", g_random_int(), g_random_int());
}

// `fields` is trusted JSON that ends before the text value.
static void stage_send(const char *fields, const char *text, gsize n) {
    stage->line = g_string_new("{\"op\":\"stage_attachment\",\"prompt\":null,\"new_thread\":true,"
                               "\"auto_send\":false,\"attachment\":{");
    g_string_append_printf(stage->line, "%s,\"text\":", fields);
    append_json(stage->line, text, n);
    g_string_append(stage->line, "}}\n");
    stage->out = g_unix_fd_add(stage->fd, G_IO_OUT|G_IO_HUP|G_IO_ERR, stage_write, NULL);
}

// The broker removes discarded drafts from these folders only.
static gboolean stage_image(GBytes *output, const char *token, uint32_t *size) {
    gsize n;
    const guint8 *data = g_bytes_get_data(output, &n);
    if (n <= 8) return FALSE;
    memcpy(size, data, 8);
    const char *runtime = g_getenv("LUMEN_RUN") ?: g_get_user_runtime_dir();
    char *root = g_getenv("LUMEN_PERSONAL")
        ? g_build_filename(g_get_home_dir(), "LumenStep", "Assistant", NULL)
        : g_build_filename(runtime, "lumen-assistant-preview", NULL);
    char *name = g_strdup_printf("clipboard-%s", token), *file = g_strdup_printf("inspect-%s.png", token);
    char *folder = g_build_filename(root, name, NULL);
    // Assistant shares the folder with the conversation, so it holds nothing else.
    gboolean ok = !g_mkdir_with_parents(root, 0700) && !mkdir(folder, 0700);
    if (ok) {
        stage->folder = g_strdup(folder);
        stage->path = g_build_filename(folder, file, NULL);
        int fd = open(stage->path, O_WRONLY|O_CREAT|O_EXCL|O_NOFOLLOW|O_CLOEXEC, 0600);
        gsize offset = 8;
        ssize_t wrote;
        while (fd >= 0 && offset < n && (wrote = write(fd, data+offset, n-offset)) > 0) offset += wrote;
        ok = fd >= 0 && offset == n;
        if (fd >= 0 && close(fd)) ok = FALSE;
    }
    g_free(root); g_free(name); g_free(file); g_free(folder);
    return ok;
}

static void converted(GObject *child, GAsyncResult *result, gpointer text) {
    GBytes *output = NULL;
    gboolean ok = g_subprocess_communicate_finish(G_SUBPROCESS(child), result, &output, NULL, NULL)
        && g_subprocess_get_successful(G_SUBPROCESS(child)) && output;
    if (stage && (GObject *)stage->converter == child) {
        g_clear_object(&stage->converter);
        char *token = stage_token();
        uint32_t size[2];
        if (ok && stage_image(output, token, size)) {
            GString *fields = g_string_new(NULL);
            g_string_append_printf(fields, "\"id\":\"att-%s\",\"kind\":\"image\",\"format\":\"PNG\","
                "\"title\":\"Clipboard Image (%u×%u)\",\"label\":\"Clipboard Image (%u×%u) · PNG\","
                "\"width\":%u,\"height\":%u,\"size_bytes\":%" G_GSIZE_FORMAT ",\"image_path\":",
                token, size[0], size[1], size[0], size[1], size[0], size[1], g_bytes_get_size(output)-8);
            append_json(fields, stage->path, strlen(stage->path));
            stage_send(fields->str, text ?: "", text ? strlen(text) : 0);
            g_string_free(fields, TRUE);
        } else end_stage();
        g_free(token);
    }
    g_free(text);
    g_clear_pointer(&output, g_bytes_unref);
}

static gboolean stage_entry(struct entry *e) {
    const char *override = g_getenv("LUMEN_ASSISTANT_SOCKET"), *runtime = g_getenv("LUMEN_RUN");
    char *path = override && *override ? g_strdup(override) :
        g_build_filename(runtime ?: g_get_user_runtime_dir(), "lumen-assistant.sock", NULL);
    struct sockaddr_un addr = {.sun_family = AF_UNIX};
    struct ucred peer;
    socklen_t size = sizeof(peer);
    int fd = -1;
    if (g_strlcpy(addr.sun_path, path, sizeof(addr.sun_path)) < sizeof(addr.sun_path))
        fd = socket(AF_UNIX, SOCK_STREAM|SOCK_CLOEXEC|SOCK_NONBLOCK, 0);
    g_free(path);
    if (fd < 0) return FALSE;
    if (connect(fd, (void *)&addr, sizeof(addr)) ||
        getsockopt(fd, SOL_SOCKET, SO_PEERCRED, &peer, &size) || peer.uid != getuid()) {
        close(fd);
        return FALSE;
    }
    end_stage();
    stage = g_new0(struct stage, 1);
    stage->fd = fd;
    stage->in = g_unix_fd_add(fd, READABLE, stage_read, NULL);
    stage->timeout = g_timeout_add(9000, stage_expired, NULL);
    if (e->image) {
        // Assistant gets the pixels. Location and camera metadata stay behind.
        stage->converter = g_subprocess_new(G_SUBPROCESS_FLAGS_STDIN_PIPE | G_SUBPROCESS_FLAGS_STDOUT_PIPE |
            G_SUBPROCESS_FLAGS_STDERR_SILENCE, NULL, preview_path, e->image, "stage", NULL);
        if (!stage->converter) { end_stage(); return FALSE; }
        g_subprocess_communicate_async(stage->converter, e->bytes, NULL, converted, g_strdup(e->text));
    } else {
        gsize n;
        const char *s = g_bytes_get_data(e->bytes, &n);
        char *token = stage_token();
        char *fields = g_strdup_printf("\"id\":\"att-%s\",\"kind\":\"context\",\"title\":\"Clipboard Snippet\"", token);
        stage_send(fields, s, n);
        g_free(fields);
        g_free(token);
    }
    return TRUE;
}

static void drop_target(void) {
    chosen = 0;
    chosen_plain = FALSE;
    if (target_watch) g_source_remove(target_watch);
    if (target_timeout) g_source_remove(target_timeout);
    if (destination >= 0) close(destination);
    target_watch = target_timeout = 0;
    destination = -1;
}

static void close_picker(void) {
    if (picker_watch) g_source_remove(picker_watch);
    if (picker >= 0) close(picker);
    if (picker_pid) kill(picker_pid, SIGKILL);
    setting_requested = FALSE;
    picker_pid = picker_watch = 0;
    picker = -1;
}

static void dismiss(void) {
    drop_target();
    close_picker();
}

static void reaped(GPid pid, int status, gpointer data) {
    if (pid == picker_pid) {
        picker_pid = 0;
        close_picker();
        // At this point the picker cannot receive another activation. Ask
        // the shell to validate the original view before releasing any text.
        if (!chosen || !WIFEXITED(status) || WEXITSTATUS(status) ||
            send_control("paste", 5) < 0) drop_target();
    }
}

static void reply(char code) {
    if (picker >= 0 && send(picker, &code, 1, MSG_DONTWAIT) != 1) dismiss();
}

// Mirrored by the picker. The thumbnail or text follows, then text in the image.
struct row { uint64_t id, format, bytes; uint32_t flags, seconds, text, unused; };

static void reply_text(char code, const void *s, gsize n) {
    struct iovec vec[] = {{&code, 1}, {(void *)s, n}};
    struct msghdr msg = {.msg_iov = vec, .msg_iovlen = 2};
    if (picker >= 0 && sendmsg(picker, &msg, MSG_DONTWAIT) < 0) dismiss();
}

static gboolean picker_request(int fd, GIOCondition flags, gpointer data) {
    char cmd[32] = {0};
    if (recv(fd, cmd, sizeof(cmd)-1, 0) <= 0) {
        picker_watch = 0; // reaped() owns cleanup and any pending insertion
        return G_SOURCE_REMOVE;
    }
    if (locked || g_file_test(lock_path, G_FILE_TEST_EXISTS)) {
        dismiss();
        return G_SOURCE_REMOVE;
    }
    guint64 key = g_ascii_strtoull(cmd + 1, NULL, 10);
    if (*cmd == '?') {
        uint32_t state[] = {!device ? 'X' : !enabled ? (text_only ? 'T' : '0') : destination >= 0 ? 'P' : 'C',
                            width, height, (clear_on_lock ? 1u : 0u) | (persist ? 2u : 0u)};
        if (send(fd, state, sizeof(state), MSG_DONTWAIT) < 0) dismiss();
    } else if (*cmd == '1' || *cmd == '0') {
        if (!device || send_control(cmd, 1) < 0) reply('X');
        else setting_requested = TRUE;
    } else if (!enabled) {
        reply('0');
    } else if (*cmd == 'L') {
        struct entry *e = g_queue_peek_nth(&entries, key);
        if (!e) reply('.');
        else {
            // Only a masked label or the bounded preview (dimensions, thumbnail
            // and recognized text) reaches the list.
            gsize n;
            void *s = (void *)g_bytes_get_data(e->preview ?: e->bytes, &n);
            if (e->masked) { s = e->masked; n = strlen(e->masked); }
            gboolean json = FALSE;
            if (!e->image) g_bytes_unref(plain(e, &json));
            guint flags = (e->pinned ? ROW_PINNED : 0) | (e->masked ? ROW_SECRET : 0) | (json ? ROW_JSON : 0) |
                (e->image && e->scan <= SCANNING ? ROW_SCANNING : 0) |
                (e->scan == SHOWS_SECRET ? ROW_SHOWS_SECRET : 0);
            gint64 left = e->masked ? MAX(1, (e->expires - g_get_monotonic_time() + 999999) / G_USEC_PER_SEC) : 0;
            struct row header = {e->id, !e->image ? 0 : !strcmp(e->image, "image/png") ? 1 : 2,
                                 g_bytes_get_size(e->bytes), flags, left, e->text ? strlen(e->text) : 0, 0};
            struct iovec vec[] = {{&header, sizeof(header)}, {s, n}, {e->text, header.text}};
            struct msghdr msg = {.msg_iov = vec, .msg_iovlen = 3};
            if (sendmsg(fd, &msg, MSG_DONTWAIT) < 0) dismiss();
        }
    } else if (*cmd == 'A') {
        // Keep copies made while the picker was open out of the deletion. Pins
        // stay until nothing else is left to clear.
        gboolean pins_only = TRUE;
        for (GList *l = entries.head; l; l = l->next)
            if (!((struct entry *)l->data)->pinned) pins_only = FALSE;
        for (GList *l = entries.head, *next; l; l = next) {
            next = l->next;
            struct entry *e = l->data;
            if (e->id > key || (e->pinned && !pins_only)) continue;
            g_queue_delete_link(&entries, l);
            forget(e);
        }
        notify_count(FALSE);
        save_store();
        reply('K');
    } else {
        for (GList *l = entries.head; l; l = l->next) {
            struct entry *e = l->data;
            if (e->id != key) continue;
            if (*cmd == 'D') {
                g_queue_delete_link(&entries, l);
                forget(e);
                notify_count(FALSE);
                save_store();
            } else if (*cmd == 'C') {
                publish(e, e->bytes, e->image);
            } else if (*cmd == 'E' && e->text) {
                GBytes *text = g_bytes_new(e->text, strlen(e->text));
                publish(e, text, NULL);
                g_bytes_unref(text);
            } else if (*cmd == 'T' && e->image) {
                if (e->scan <= SCANNING) reply('W');
                else if (e->scan == SHOWS_SECRET) reply('H');
                else reply_text('K', e->text, e->text ? strlen(e->text) : 0);
                return G_SOURCE_CONTINUE;
            } else if (*cmd == 'R' && e->masked) {
                gsize n;
                const void *s = g_bytes_get_data(e->bytes, &n);
                reply_text('K', s, n);
                return G_SOURCE_CONTINUE;
            } else if (*cmd == 'B') {
                if (!toggle_pin(e)) { reply('F'); return G_SOURCE_CONTINUE; }
            } else if (*cmd == 'G') {
                // Never one click from a credential to a chat, whatever the picker shows.
                if (e->masked || e->scan == SHOWS_SECRET) break;
                if (!stage_entry(e)) { reply('U'); return G_SOURCE_CONTINUE; }
            } else if ((*cmd == 'N' || *cmd == 'M') && !e->image) {
                GBytes *text = plain(e, NULL);
                gboolean empty = !g_bytes_get_size(text);
                if (!empty && *cmd == 'M') publish(e, text, NULL);
                g_bytes_unref(text);
                if (empty) { reply('B'); return G_SOURCE_CONTINUE; }
                if (*cmd == 'N') {
                    if (destination < 0) break;
                    chosen = key;
                    chosen_plain = TRUE;
                    reply('K');
                    picker_watch = 0;
                    return G_SOURCE_REMOVE;
                }
            } else if (*cmd == 'P' && !e->image && destination >= 0) {
                chosen = key;
                chosen_plain = FALSE;
                reply('K');
                picker_watch = 0;
                return G_SOURCE_REMOVE;
            } else break;
            reply('K');
            return G_SOURCE_CONTINUE;
        }
        reply('S');
    }
    return G_SOURCE_CONTINUE;
}

static void launch(void) {
    int pair[2];
    if (socketpair(AF_UNIX, SOCK_SEQPACKET|SOCK_CLOEXEC, 0, pair)) { drop_target(); return; }
    posix_spawn_file_actions_t actions;
    posix_spawn_file_actions_init(&actions);
    posix_spawn_file_actions_adddup2(&actions, pair[1], STDIN_FILENO);
    int result = posix_spawn(&picker_pid, picker_argv[0], &actions, NULL, picker_argv, environ);
    posix_spawn_file_actions_destroy(&actions);
    close(pair[1]);
    if (result) { picker_pid = 0; close(pair[0]); drop_target(); return; }
    picker = pair[0];
    picker_watch = g_unix_fd_add(picker, READABLE, picker_request, NULL);
    g_child_watch_add(picker_pid, reaped, NULL);
}

static gboolean fallback(gpointer data) {
    drop_target();
    launch();
    return G_SOURCE_REMOVE;
}

static gboolean captured(int fd, GIOCondition flags, gpointer data) {
    char answer;
    if (recv(fd, &answer, 1, MSG_DONTWAIT) != 1) return fallback(NULL);
    if (answer == 'X') { drop_target(); return G_SOURCE_REMOVE; }
    if (answer != 'P') return fallback(NULL);
    g_source_remove(target_timeout);
    target_timeout = target_watch = 0;
    launch();
    return G_SOURCE_REMOVE;
}

// The shell supplies the compositor's focused pid, never an app name or
// window title. Peers check credentials in both directions before use.
static void open_picker(int pid) {
    if (picker >= 0 || destination >= 0) { dismiss(); return; }
    if (pid <= 1) { launch(); return; }
    struct sockaddr_un addr = {.sun_family = AF_UNIX};
    int len = g_snprintf(addr.sun_path + 1, sizeof(addr.sun_path)-1, "lumen-paste-%d", pid);
    destination = socket(AF_UNIX, SOCK_SEQPACKET|SOCK_CLOEXEC|SOCK_NONBLOCK, 0);
    struct ucred peer;
    socklen_t size = sizeof(peer);
    if (destination < 0 || connect(destination, (void *)&addr, offsetof(struct sockaddr_un, sun_path)+1+len)
        || getsockopt(destination, SOL_SOCKET, SO_PEERCRED, &peer, &size)
        || peer.pid != pid || peer.uid != getuid()) {
        fallback(NULL);
        return;
    }
    target_watch = g_unix_fd_add(destination, READABLE, captured, NULL);
    target_timeout = g_timeout_add(250, fallback, NULL);
}

static void drain_seat(void) {
    // Drop offers queued before consent or while the lock was held.
    if (device && wl_display_roundtrip(display) < 0) cleanup_and_exit(1);
}

static gboolean orphan_expired(gpointer unused) {
    orphan_timeout = 0;
    cleanup_and_exit(0);
    return G_SOURCE_REMOVE;
}

static void drop_control(void) {
    control_watch = 0;
    if (control_fd >= 0) close(control_fd);
    control_fd = -1;
    dismiss();
    if (server_fd < 0) cleanup_and_exit(0);
    if (!orphan_timeout) orphan_timeout = g_timeout_add_seconds(15, orphan_expired, NULL);
}

static gboolean command(int fd, GIOCondition flags, gpointer data) {
    char cmd[32] = {0};
    if (recv(fd, cmd, sizeof(cmd)-1, 0) <= 0) {
        drop_control();
        return G_SOURCE_REMOVE;
    }
    if (*cmd == 'Q') cleanup_and_exit(0);
    if (*cmd == 'Y' || *cmd == 'N') {
        if (chosen && *cmd == 'Y' && !locked && !g_file_test(lock_path, G_FILE_TEST_EXISTS)) {
            for (GList *l = entries.head; l; l = l->next) {
                struct entry *e = l->data;
                if (!e->image && e->id == chosen) {
                    gsize n;
                    GBytes *text = chosen_plain ? plain(e, NULL) : g_bytes_ref(e->bytes);
                    const char *s = g_bytes_get_data(text, &n);
                    send(destination, s, n, MSG_DONTWAIT);
                    g_bytes_unref(text);
                    break;
                }
            }
        }
        drop_target();
    } else if (*cmd == 'O') {
        int pid;
        if (!locked && !g_file_test(lock_path, G_FILE_TEST_EXISTS) &&
            sscanf(cmd+1, "%d %u %u", &pid, &width, &height) == 3) open_picker(pid);
    } else {
        gboolean was_enabled = enabled;
        gboolean was_persist = persist;
        clear_on_lock = cmd[1] == 'L';
        persist = cmd[2] == 'P';
        text_only = *cmd == 'T' || *cmd == '1';
        gboolean include = *cmd == '2' && device;
        if ((*cmd == '1' && !enabled) || (include && !images)) drain_seat();
        enabled = (*cmd == '1' || include) && device;
        gboolean lock_active = locked || g_file_test(lock_path, G_FILE_TEST_EXISTS);
        if (!enabled || (clear_on_lock && lock_active)) {
            purge();
            drop_target();
        } else if (!mode_initialized && persist) {
            images = include;
            load_store();
            notify_count(TRUE);
        } else {
            if (was_enabled && images && !include) {
                images = FALSE;
                for (GList *l = pending.head; l; ) {
                    struct transfer *t = l->data;
                    if (!t->image) { l = l->next; continue; }
                    t->image = NULL;
                    complete(t, FALSE);
                    l = pending.head;
                }
                for (GList *l = entries.head, *next; l; l = next) {
                    next = l->next;
                    struct entry *e = l->data;
                    if (e->image) { g_queue_delete_link(&entries, l); forget(e); }
                }
                notify_count(FALSE);
                save_store();
            }
            if (was_persist && !persist) wipe_store();
            else if (!was_persist && persist && entries.length) save_store();
        }
        images = include;
        mode_initialized = TRUE;
        if (picker >= 0) {
            if (setting_requested) {
                setting_requested = FALSE;
                reply(*cmd == '!' ? '!' : 'K');
            } else dismiss();
        }
    }
    return G_SOURCE_CONTINUE;
}

static gboolean accept_control(int listener, GIOCondition flags, gpointer unused) {
    int client = accept4(listener, NULL, NULL, SOCK_NONBLOCK | SOCK_CLOEXEC);
    if (client < 0) return G_SOURCE_CONTINUE;
    struct ucred peer;
    socklen_t size = sizeof(peer);
    if (getsockopt(client, SOL_SOCKET, SO_PEERCRED, &peer, &size) || peer.uid != getuid()) {
        close(client);
        return G_SOURCE_CONTINUE;
    }
    if (orphan_timeout) { g_source_remove(orphan_timeout); orphan_timeout = 0; }
    if (control_watch) { g_source_remove(control_watch); control_watch = 0; }
    if (control_fd >= 0) close(control_fd);
    dismiss();
    control_fd = client;
    control_watch = g_unix_fd_add(control_fd, READABLE, command, NULL);
    if (device) send_control("ready", 5);
    notify_count(TRUE);
    return G_SOURCE_CONTINUE;
}

static gboolean on_terminate(gpointer unused) {
    cleanup_and_exit(0);
    return G_SOURCE_REMOVE;
}

static void forget_selection(void) {
    if (!selection_id) return;
    for (GList *l = pending.head; l; l = l->next) {
        struct transfer *t = l->data;
        if (t->id == selection_id) { complete(t, FALSE); break; }
    }
    for (GList *l = entries.head; l; l = l->next) {
        struct entry *e = l->data;
        if (e->id == selection_id) {
            dismiss();
            g_queue_delete_link(&entries, l);
            forget(e);
            notify_count(FALSE);
            save_store();
            break;
        }
    }
}

static gboolean privacy(int fd, GIOCondition flags, gpointer data) {
    char buf[8192] __attribute__((aligned(__alignof__(struct inotify_event))));
    ssize_t size = read(fd, buf, sizeof(buf));
    if (size <= 0) cleanup_and_exit(1);
    for (char *p = buf; p < buf+size;) {
        struct inotify_event *event = (void *)p;
        p += sizeof(*event) + event->len;
        if (event->mask & IN_IGNORED) cleanup_and_exit(1);
        if ((event->mask & IN_CREATE) && !strcmp(event->name, "clipboard-private"))
            forget_selection();
        if (!(event->mask & IN_Q_OVERFLOW) && (!event->len || strcmp(event->name, "locked"))) continue;
        locked = TRUE;
        while (pending.head) complete(pending.head->data, FALSE);
        dismiss();
        end_stage();
        pause_scan();
        if (clear_on_lock) purge();
        else forget_secrets();
        drain_seat();
        locked = g_file_test(lock_path, G_FILE_TEST_EXISTS);
        scan_next();
    }
    return G_SOURCE_CONTINUE;
}

int main(int argc, char **argv) {
    if (argc < 2) return 1;
    // The shell's socket arrives as standard input. Keep that number taken when the socket
    // closes for a shell restart: a pipe that got it instead never reached the image helper.
    control_fd = fcntl(STDIN_FILENO, F_DUPFD_CLOEXEC, STDERR_FILENO+1);
    int null = open("/dev/null", O_RDWR);
    if (control_fd < 0 || null < 0 || dup2(null, STDIN_FILENO) < 0) return 1;
    if (null > STDERR_FILENO) close(null);
    picker_argv = argv+1;
    char *dir = g_path_get_dirname(argv[0]);
    preview_path = g_build_filename(dir, "clipboard-preview", NULL);
    g_free(dir);
    // Tests shorten the wait. Nothing can extend it.
    const char *seconds = g_getenv("LUMEN_CLIPBOARD_SECRET_SECONDS");
    if (seconds) secret_seconds = CLAMP(atoi(seconds), 1, SECRET_SECONDS);
    setrlimit(RLIMIT_CORE, &(struct rlimit){0, 0});
    signal(SIGPIPE, SIG_IGN);
    g_unix_signal_add(SIGTERM, on_terminate, NULL);
    g_unix_signal_add(SIGINT, on_terminate, NULL);
    const char *runtime = g_getenv("LUMEN_RUN");
    if (!runtime) runtime = g_get_user_runtime_dir();
    store_dir = build_store_dir();
    lock_path = g_build_filename(runtime, "locked", NULL);
    int monitor = inotify_init1(IN_CLOEXEC);
    if (monitor < 0 || inotify_add_watch(monitor, runtime, IN_CREATE|IN_DELETE|IN_MOVED_FROM|IN_MOVED_TO) < 0)
        return 1;
    locked = g_file_test(lock_path, G_FILE_TEST_EXISTS);
    g_unix_fd_add_full(G_PRIORITY_HIGH, monitor, READABLE, privacy, NULL, NULL);
    sock_path = g_build_filename(runtime, "lumenstep-clipboard.sock", NULL);
    struct sockaddr_un addr = {.sun_family = AF_UNIX};
    if (strlen(sock_path) < sizeof(addr.sun_path)) {
        unlink(sock_path);
        int listener = socket(AF_UNIX, SOCK_SEQPACKET | SOCK_NONBLOCK | SOCK_CLOEXEC, 0);
        if (listener >= 0) {
            memcpy(addr.sun_path, sock_path, strlen(sock_path) + 1);
            mode_t old_mask = umask(0077);
            int bound = bind(listener, (struct sockaddr *)&addr, sizeof(addr));
            umask(old_mask);
            if (!bound && !listen(listener, 2)) {
                server_fd = listener;
                server_watch = g_unix_fd_add(server_fd, G_IO_IN, accept_control, NULL);
            } else {
                close(listener);
            }
        }
    }
    control_watch = g_unix_fd_add(control_fd, READABLE, command, NULL);
    display = wl_display_connect(NULL);
    if (!display) cleanup_and_exit(1);
    static const struct wl_registry_listener registry_events = {global, removed};
    struct wl_registry *registry = wl_display_get_registry(display);
    wl_registry_add_listener(registry, &registry_events, NULL);
    if (wl_display_roundtrip(display) < 0) cleanup_and_exit(1);
    wl_registry_destroy(registry);
    if (seat && manager) {
        static const struct zwlr_data_control_device_v1_listener events = {
            .data_offer = created, .selection = selected, .finished = finished
        };
        device = zwlr_data_control_manager_v1_get_data_device(manager, seat);
        zwlr_data_control_device_v1_add_listener(device, &events, NULL);
        drain_seat();
        initial = FALSE;
        send_control("ready", 5);
        notify_count(TRUE);
    }
    g_unix_fd_add(wl_display_get_fd(display), READABLE, dispatch, NULL);
    g_main_loop_run(g_main_loop_new(NULL, FALSE));
    return 0;
}
