// SPDX-License-Identifier: GPL-2.0-or-later
// One process per shell. Only the inherited control socket can open a picker.
// No public history API, filenames, clipboard polling or synthetic input.
#define _GNU_SOURCE
#include <errno.h>
#include <fcntl.h>
#include <glib-unix.h>
#include <signal.h>
#include <spawn.h>
#include <stddef.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/inotify.h>
#include <sys/resource.h>
#include <sys/socket.h>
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
static char *mime, *lock_path;
static gboolean excluded, own_offer, enabled, locked, initial = TRUE;
static char **picker_argv;
static int picker = -1, destination = -1;
static pid_t picker_pid;
static guint picker_watch, target_watch, target_timeout;
static guint64 sequence, chosen, selection_id, published_id;
static gboolean setting_requested;
static unsigned width, height;
static GQueue entries, pending;

struct entry {
    guint64 id;
    GBytes *bytes;
};

static void forget(void *item) {
    struct entry *e = item;
    g_bytes_unref(e->bytes);
    g_free(e);
}

static void remember(GBytes *bytes, guint64 id) {
    gsize n;
    const char *s = g_bytes_get_data(bytes, &n);
    if (!n || !g_utf8_validate(s, n, NULL)) return;
    for (GList *l = entries.head; l; l = l->next) {
        struct entry *e = l->data;
        if (g_bytes_equal(bytes, e->bytes)) {
            e->id = id;
            g_queue_unlink(&entries, l);
            g_queue_push_head_link(&entries, l);
            return;
        }
    }
    struct entry *e = g_new(struct entry, 1);
    *e = (struct entry){ id, g_bytes_ref(bytes) };
    g_queue_push_head(&entries, e);
    if (entries.length > LMClipboardHistoryEntries) forget(g_queue_pop_tail(&entries));
}

// Bound concurrent reads and commit in offer order, even with slow senders.
// EOF alone completes a transfer. Never keep a prefix of an oversized copy.
struct transfer {
    int fd;
    guint watch, timeout;
    guint64 id;
    GByteArray *data;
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
    if (!success) g_byte_array_set_size(t->data, 0);
    t->done = TRUE;
    while ((t = g_queue_peek_head(&pending)) && t->done) {
        GBytes *bytes = g_byte_array_free_to_bytes(t->data);
        if (enabled && !locked) remember(bytes, t->id);
        g_bytes_unref(bytes);
        g_free(g_queue_pop_head(&pending));
    }
}

static void purge(void) {
    while (pending.head) complete(pending.head->data, FALSE);
    g_queue_clear_full(&entries, forget);
}

static gboolean expire(gpointer data) {
    complete(data, FALSE);
    return G_SOURCE_REMOVE;
}

static gboolean read_offer(int fd, GIOCondition flags, gpointer data) {
    struct transfer *t = data;
    guint8 buffer[8192];
    for (;;) {
        ssize_t n = read(fd, buffer, sizeof(buffer));
        if (n < 0 && (errno == EAGAIN || errno == EINTR)) return G_SOURCE_CONTINUE;
        if (n <= 0 || t->data->len + n > LMClipboardHistoryEntryBytes) {
            complete(t, n == 0);
            return G_SOURCE_REMOVE;
        }
        g_byte_array_append(t->data, buffer, n);
    }
}

static void offered(void *ctx, struct zwlr_data_control_offer_v1 *item, const char *type) {
    char *lower = g_ascii_strdown(type, -1);
    if (!strcmp(lower, OWN)) own_offer = TRUE;
    const char *blocked[] = { OWN, "sensitive", "password", "private", "secret", "concealed",
        "transient", "exclude", "no-history", "nohistory", "no-store", "ignore",
        "text/uri-list", "image/", "copied-files", "file-list", "x-kde-cutselection", NULL };
    for (int i = 0; blocked[i]; ++i)
        if (strstr(lower, blocked[i])) excluded = TRUE;
    if (!strcmp(lower, UTF8) || !strcmp(lower, "text/plain; charset=utf-8") ||
        (!mime && (!strcmp(lower, "text/plain") || !strcmp(lower, "utf8_string")))) {
        g_free(mime);
        mime = g_strdup(type);
    }
    g_free(lower);
}

static void created(void *ctx, struct zwlr_data_control_device_v1 *dev,
                    struct zwlr_data_control_offer_v1 *item) {
    static const struct zwlr_data_control_offer_v1_listener events = {offered};
    g_clear_pointer(&mime, g_free);
    own_offer = excluded = FALSE;
    zwlr_data_control_offer_v1_add_listener(item, &events, NULL);
}

static void selected(void *ctx, struct zwlr_data_control_device_v1 *dev,
                     struct zwlr_data_control_offer_v1 *item) {
    if (offer) zwlr_data_control_offer_v1_destroy(offer);
    offer = item;
    selection_id = item && own_offer ? published_id : 0;
    if (!item || initial || !enabled || locked || excluded || !mime ||
        g_file_test(lock_path, G_FILE_TEST_EXISTS)) return;
    int pipefd[2];
    if (pipe2(pipefd, O_CLOEXEC)) return;
    if (pending.length >= LMClipboardHistoryEntries) complete(pending.head->data, FALSE);
    struct transfer *t = g_new0(struct transfer, 1);
    selection_id = t->id = ++sequence;
    t->fd = pipefd[0];
    t->data = g_byte_array_new();
    g_queue_push_tail(&pending, t);
    fcntl(t->fd, F_SETFL, O_NONBLOCK);
    t->watch = g_unix_fd_add(t->fd, READABLE, read_offer, t);
    t->timeout = g_timeout_add(1500, expire, t);
    zwlr_data_control_offer_v1_receive(item, mime, pipefd[1]);
    close(pipefd[1]);
}

static void finished(void *ctx, struct zwlr_data_control_device_v1 *dev) { _exit(1); }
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
    if (wl_display_dispatch(display) < 0 || wl_display_flush(display) < 0) _exit(1);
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

static void send_text(void *ctx, struct zwlr_data_control_source_v1 *source,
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
    w->timeout = g_timeout_add(1500, close_writer, w);
}

static void cancelled(void *ctx, struct zwlr_data_control_source_v1 *source) {
    g_bytes_unref(ctx);
    zwlr_data_control_source_v1_destroy(source);
}

static void publish(GBytes *bytes) {
    static const struct zwlr_data_control_source_v1_listener events = {send_text, cancelled};
    struct zwlr_data_control_source_v1 *source = zwlr_data_control_manager_v1_create_data_source(manager);
    zwlr_data_control_source_v1_add_listener(source, &events, g_bytes_ref(bytes));
    zwlr_data_control_source_v1_offer(source, UTF8);
    zwlr_data_control_source_v1_offer(source, "text/plain");
    zwlr_data_control_source_v1_offer(source, OWN);
    zwlr_data_control_device_v1_set_selection(device, source);
    if (wl_display_flush(display) < 0) _exit(1);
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
            send(0, "paste", 5, MSG_DONTWAIT) < 0) drop_target();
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
        uint32_t state[] = {!device ? 'X' : !enabled ? '0' : destination >= 0 ? 'P' : 'C', width, height};
        if (send(fd, state, sizeof(state), MSG_DONTWAIT) < 0) dismiss();
    } else if (*cmd == '1' || *cmd == '0') {
        if (!device || send(0, cmd, 1, MSG_DONTWAIT) != 1) reply('X');
        else setting_requested = TRUE;
    } else if (!enabled) {
        reply('0');
    } else if (*cmd == 'L') {
        struct entry *e = g_queue_peek_nth(&entries, key);
        if (!e) reply('.');
        else {
            gsize n;
            void *s = (void *)g_bytes_get_data(e->bytes, &n);
            struct iovec vec[] = {{&e->id, sizeof(e->id)}, {s, n}};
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
        reply('K');
    } else {
        for (GList *l = entries.head; l; l = l->next) {
            struct entry *e = l->data;
            if (e->id != key) continue;
            if (*cmd == 'D') {
                forget(e);
                g_queue_delete_link(&entries, l);
            } else if (*cmd == 'C') {
                published_id = e->id;
                publish(e->bytes);
            } else if (*cmd == 'P' && destination >= 0) {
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
    if (device && wl_display_roundtrip(display) < 0) _exit(1);
}

static gboolean command(int fd, GIOCondition flags, gpointer data) {
    char cmd[32] = {0};
    if (recv(fd, cmd, sizeof(cmd)-1, 0) <= 0) { dismiss(); _exit(0); }
    if (*cmd == 'Y' || *cmd == 'N') {
        if (chosen && *cmd == 'Y' && !locked && !g_file_test(lock_path, G_FILE_TEST_EXISTS)) {
            for (GList *l = entries.head; l; l = l->next) {
                struct entry *e = l->data;
                if (e->id == chosen) {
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
        if (*cmd == '1' && !enabled) drain_seat();
        enabled = *cmd == '1' && device;
        if (!enabled) { purge(); drop_target(); }
        if (picker >= 0) {
            if (setting_requested) {
                setting_requested = FALSE;
                reply(*cmd == '!' ? '!' : 'K');
            } else dismiss();
        }
    }
    return G_SOURCE_CONTINUE;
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
            break;
        }
    }
}

static gboolean privacy(int fd, GIOCondition flags, gpointer data) {
    char buf[8192] __attribute__((aligned(__alignof__(struct inotify_event))));
    ssize_t size = read(fd, buf, sizeof(buf));
    if (size <= 0) _exit(1);
    for (char *p = buf; p < buf+size;) {
        struct inotify_event *event = (void *)p;
        p += sizeof(*event) + event->len;
        if (event->mask & IN_IGNORED) _exit(1);
        if ((event->mask & IN_CREATE) && !strcmp(event->name, "clipboard-private"))
            forget_selection();
        if (!(event->mask & IN_Q_OVERFLOW) && (!event->len || strcmp(event->name, "locked"))) continue;
        locked = TRUE;
        dismiss();
        purge();
        drain_seat();
        locked = g_file_test(lock_path, G_FILE_TEST_EXISTS);
    }
    return G_SOURCE_CONTINUE;
}

int main(int argc, char **argv) {
    if (argc < 2) return 1;
    picker_argv = argv+1;
    setrlimit(RLIMIT_CORE, &(struct rlimit){0, 0});
    signal(SIGPIPE, SIG_IGN);
    const char *runtime = g_getenv("LUMEN_RUN");
    if (!runtime) runtime = g_get_user_runtime_dir();
    lock_path = g_build_filename(runtime, "locked", NULL);
    int monitor = inotify_init1(IN_CLOEXEC);
    if (monitor < 0 || inotify_add_watch(monitor, runtime, IN_CREATE|IN_DELETE|IN_MOVED_FROM|IN_MOVED_TO) < 0)
        return 1;
    locked = g_file_test(lock_path, G_FILE_TEST_EXISTS);
    g_unix_fd_add_full(G_PRIORITY_HIGH, monitor, READABLE, privacy, NULL, NULL);
    g_unix_fd_add(0, READABLE, command, NULL);
    display = wl_display_connect(NULL);
    if (!display) return 1;
    static const struct wl_registry_listener registry_events = {global, removed};
    struct wl_registry *registry = wl_display_get_registry(display);
    wl_registry_add_listener(registry, &registry_events, NULL);
    if (wl_display_roundtrip(display) < 0) return 1;
    wl_registry_destroy(registry);
    if (seat && manager) {
        static const struct zwlr_data_control_device_v1_listener events = {
            .data_offer = created, .selection = selected, .finished = finished
        };
        device = zwlr_data_control_manager_v1_get_data_device(manager, seat);
        zwlr_data_control_device_v1_add_listener(device, &events, NULL);
        drain_seat();
        initial = FALSE;
        send(0, "ready", 5, MSG_DONTWAIT);
    }
    g_unix_fd_add(wl_display_get_fd(display), READABLE, dispatch, NULL);
    g_main_loop_run(g_main_loop_new(NULL, FALSE));
    return 0;
}
