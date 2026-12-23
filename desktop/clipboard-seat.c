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
#define READABLE (G_IO_IN|G_IO_ERR|G_IO_HUP)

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
static int control_fd = STDIN_FILENO, server_fd = -1;
static int picker = -1, destination = -1;
static pid_t picker_pid;
static guint control_watch, server_watch, orphan_timeout;
static guint picker_watch, target_watch, target_timeout;
static guint reported_count = G_MAXUINT;
static guint64 sequence, chosen, selection_id, published_id, next_blob_id;
static gboolean setting_requested;
static unsigned width, height;
static GQueue entries, pending;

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

struct entry {
    guint64 id;
    guint64 blob_id;
    GBytes *bytes;
    const char *image;
    GBytes *preview;
};

static void forget(void *item) {
    if (!item) return;
    struct entry *e = item;
    g_bytes_unref(e->bytes);
    g_clear_pointer(&e->preview, g_bytes_unref);
    g_free(e);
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

static void save_store(void) {
    if (!store_dir || !persist || !enabled) return;
    if (!entries.length) {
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
    guint32 count_le = GUINT32_TO_LE(entries.length);
    g_byte_array_append(buf, (const guint8 *)&count_le, 4);
    for (GList *l = entries.head; l; l = l->next) {
        struct entry *e = l->data;
        gsize orig_len = g_bytes_get_size(e->bytes);
        gsize data_len;
        const guint8 *data = g_bytes_get_data(e->image ? e->preview : e->bytes, &data_len);
        guint8 rec[24] = {0};
        rec[0] = !e->image ? 0 : (!strcmp(e->image, "image/png") ? 1 : 2);
        guint32 dlen_le = GUINT32_TO_LE((guint32)data_len);
        guint64 bid_le = GUINT64_TO_LE(e->image ? e->blob_id : 0);
        guint64 olen_le = GUINT64_TO_LE((guint64)orig_len);
        memcpy(rec + 4, &dlen_le, 4);
        memcpy(rec + 8, &bid_le, 8);
        memcpy(rec + 16, &olen_le, 8);
        g_byte_array_append(buf, rec, sizeof(rec));
        g_byte_array_append(buf, data, data_len);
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
    gboolean dirty = FALSE;
    for (guint32 i = 0; i < count; ++i) {
        if (pos + 24 > size) { dirty = TRUE; break; }
        guint8 kind = raw[pos];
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
            struct entry *e = g_new0(struct entry, 1);
            e->bytes = g_bytes_new(payload, data_len);
            g_ptr_array_add(loaded, e);
        } else if (kind == 1 || kind == 2) {
            const char *mime_kind = kind == 1 ? "image/png" : "image/jpeg";
            if (!images || !blob_id || !orig_len || orig_len > LMClipboardImageBytes ||
                data_len <= 16 || data_len > 65536) {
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
            e->preview = g_bytes_new(payload, data_len);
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
}

static void remember(GBytes *bytes, guint64 id, const char *image, GBytes *preview) {
    gsize n;
    const char *s = g_bytes_get_data(bytes, &n);
    if (!n || (image ? !images || !preview : !g_utf8_validate(s, n, NULL))) return;
    for (GList *l = entries.head; l; l = l->next) {
        struct entry *e = l->data;
        if (image == e->image && g_bytes_equal(bytes, e->bytes)) {
            e->id = id;
            g_queue_unlink(&entries, l);
            g_queue_push_head_link(&entries, l);
            save_store();
            return;
        }
    }
    struct entry *e = g_new(struct entry, 1);
    *e = (struct entry){ id, image ? ++next_blob_id : 0, g_bytes_ref(bytes), image, preview ? g_bytes_ref(preview) : NULL };
    g_queue_push_head(&entries, e);
    // Evict old images before unrelated text if only the byte budget is full.
    gsize total = 0;
    for (GList *l = entries.head, *next; l; l = next) {
        next = l->next;
        struct entry *old = l->data;
        if (!old->image) continue;
        total += g_bytes_get_size(old->bytes);
        if (total > LMClipboardHistoryImageBytes) {
            forget(old);
            g_queue_delete_link(&entries, l);
        }
    }
    if (entries.length > LMClipboardHistoryEntries) forget(g_queue_pop_tail(&entries));
    notify_count(FALSE);
    save_store();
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
        if (success) t->bytes = g_byte_array_free_to_bytes(t->data);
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
static void cleanup_and_exit(int code) {
    dismiss();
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
    if (writers >= 8 || (!strcmp(type, OWN)) || fcntl(fd, F_SETFL, O_NONBLOCK)) {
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

static void publish(struct entry *e) {
    static const struct zwlr_data_control_source_v1_listener events = {send_copy, cancelled};
    struct zwlr_data_control_source_v1 *source = zwlr_data_control_manager_v1_create_data_source(manager);
    zwlr_data_control_source_v1_add_listener(source, &events, g_bytes_ref(e->bytes));
    if (e->image) zwlr_data_control_source_v1_offer(source, e->image);
    else {
        zwlr_data_control_source_v1_offer(source, UTF8);
        zwlr_data_control_source_v1_offer(source, "text/plain");
    }
    zwlr_data_control_source_v1_offer(source, OWN);
    zwlr_data_control_device_v1_set_selection(device, source);
    if (wl_display_flush(display) < 0) cleanup_and_exit(1);
}

static void drop_target(void) {
    chosen = 0;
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
            gsize n;
            // Only the bounded preview (dimensions and thumbnail) reaches the UI.
            void *s = (void *)g_bytes_get_data(e->preview ?: e->bytes, &n);
            uint64_t header[] = {e->id, !e->image ? 0 : !strcmp(e->image, "image/png") ? 1 : 2,
                                 g_bytes_get_size(e->bytes)};
            struct iovec vec[] = {{header, sizeof(header)}, {s, n}};
            struct msghdr msg = {.msg_iov = vec, .msg_iovlen = 2};
            if (sendmsg(fd, &msg, MSG_DONTWAIT) < 0) dismiss();
        }
    } else if (*cmd == 'A') {
        // Keep copies made while the picker was open out of the deletion.
        for (GList *l = entries.head, *next; l; l = next) {
            next = l->next;
            struct entry *e = l->data;
            if (e->id <= key) { forget(e); g_queue_delete_link(&entries, l); }
        }
        notify_count(FALSE);
        save_store();
        reply('K');
    } else {
        for (GList *l = entries.head; l; l = l->next) {
            struct entry *e = l->data;
            if (e->id != key) continue;
            if (*cmd == 'D') {
                forget(e);
                g_queue_delete_link(&entries, l);
                notify_count(FALSE);
                save_store();
            } else if (*cmd == 'C') {
                published_id = e->id;
                publish(e);
            } else if (*cmd == 'P' && !e->image && destination >= 0) {
                chosen = key;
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
                    const char *s = g_bytes_get_data(e->bytes, &n);
                    send(destination, s, n, MSG_DONTWAIT);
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
                    if (e->image) { forget(e); g_queue_delete_link(&entries, l); }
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
        if (clear_on_lock) purge();
        drain_seat();
        locked = g_file_test(lock_path, G_FILE_TEST_EXISTS);
    }
    return G_SOURCE_CONTINUE;
}

int main(int argc, char **argv) {
    if (argc < 2) return 1;
    picker_argv = argv+1;
    char *dir = g_path_get_dirname(argv[0]);
    preview_path = g_build_filename(dir, "clipboard-preview", NULL);
    g_free(dir);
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
