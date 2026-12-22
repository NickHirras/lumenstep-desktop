// SPDX-License-Identifier: GPL-2.0-or-later
// Minimal Wayland wlr-screencopy frame streamer for LumenStep recordings.
// Supports native cursor toggle (--cursor 0|1), region/window capture, probing,
// zero-drift 128-bit monotonic frame pacing, mid-recording modeset resilience,
// and optional Wayland idle-lock inhibition (--inhibit-idle) for long sessions.
#define _GNU_SOURCE
#include <errno.h>
#include <fcntl.h>
#include <poll.h>
#include <signal.h>
#include <stdbool.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/mman.h>
#include <time.h>
#include <unistd.h>
#include <wayland-client.h>

#include "idle-inhibit-unstable-v1-client.h"
#include "wlr-layer-shell-unstable-v1-client.h"
#include "wlr-screencopy-unstable-v1-client.h"
#include "xdg-output-unstable-v1-client.h"

#define MAX_CATCHUP_FRAMES 15

struct out_info {
    struct wl_list link;
    struct wl_output *wl_output;
    struct zxdg_output_v1 *xdg_output;
    uint32_t name_id;
    char name[128];
    int32_t x, y, width, height;
    int32_t scale;
    bool has_logical;
};

struct capture_state {
    struct wl_display *display;
    struct wl_registry *registry;
    struct wl_compositor *compositor;
    struct wl_shm *shm;
    struct zwlr_screencopy_manager_v1 *screencopy;
    struct zxdg_output_manager_v1 *xdg_output_mgr;
    struct zwlr_layer_shell_v1 *layer_shell;
    struct zwp_idle_inhibit_manager_v1 *idle_inhibit_mgr;
    struct wl_list outputs;

    // Optional 1x1 transparent layer surface holding a Wayland idle inhibitor
    int idle_shm_fd;
    void *idle_shm_data;
    struct wl_shm_pool *idle_pool;
    struct wl_buffer *idle_buffer;
    struct wl_surface *idle_surface;
    struct zwlr_layer_surface_v1 *idle_layer;
    struct zwp_idle_inhibitor_v1 *idle_inhibitor;

    // Reusable SHM frame buffer
    int shm_fd;
    void *shm_data;
    size_t shm_size;
    struct wl_shm_pool *pool;
    struct wl_buffer *buffer;
    uint32_t buf_format, buf_width, buf_height, buf_stride;

    // Contiguous output row/resize staging buffer (allocated only when needed)
    uint8_t *stage_buf;
    size_t stage_size;

    // Per-frame state
    uint32_t frame_format, frame_width, frame_height, frame_stride;
    uint32_t frame_flags;
    bool frame_buffer_ready;
    bool frame_done;
    bool frame_failed;
    bool probe_only;
};

static volatile sig_atomic_t g_stop = 0;

static void on_signal(int sig) {
    (void)sig;
    g_stop = 1;
}

static void xdg_out_pos(void *data, struct zxdg_output_v1 *o, int32_t x, int32_t y) {
    (void)o;
    struct out_info *info = data;
    info->x = x;
    info->y = y;
    info->has_logical = true;
}

static void xdg_out_size(void *data, struct zxdg_output_v1 *o, int32_t w, int32_t h) {
    (void)o;
    struct out_info *info = data;
    info->width = w;
    info->height = h;
    info->has_logical = true;
}

static void xdg_out_done(void *data, struct zxdg_output_v1 *o) {
    (void)data;
    (void)o;
}

static void xdg_out_name(void *data, struct zxdg_output_v1 *o, const char *name) {
    (void)o;
    struct out_info *info = data;
    if (name) {
        snprintf(info->name, sizeof(info->name), "%s", name);
    }
}

static void xdg_out_desc(void *data, struct zxdg_output_v1 *o, const char *desc) {
    (void)data;
    (void)o;
    (void)desc;
}

static const struct zxdg_output_v1_listener xdg_out_listener = {
    .logical_position = xdg_out_pos,
    .logical_size = xdg_out_size,
    .done = xdg_out_done,
    .name = xdg_out_name,
    .description = xdg_out_desc,
};

static void out_geom(void *data, struct wl_output *o, int32_t x, int32_t y,
                     int32_t pw, int32_t ph, int32_t sub, const char *make,
                     const char *model, int32_t tr) {
    (void)o; (void)pw; (void)ph; (void)sub; (void)make; (void)model; (void)tr;
    struct out_info *info = data;
    if (!info->has_logical) {
        info->x = x;
        info->y = y;
    }
}

static void out_mode(void *data, struct wl_output *o, uint32_t flags,
                     int32_t w, int32_t h, int32_t refresh) {
    (void)o; (void)refresh;
    struct out_info *info = data;
    if ((flags & WL_OUTPUT_MODE_CURRENT) && !info->has_logical) {
        info->width = w;
        info->height = h;
    }
}

static void out_done(void *data, struct wl_output *o) {
    (void)data; (void)o;
}

static void out_scale(void *data, struct wl_output *o, int32_t factor) {
    (void)o;
    struct out_info *info = data;
    info->scale = factor > 0 ? factor : 1;
}

static void out_name(void *data, struct wl_output *o, const char *name) {
    (void)o;
    struct out_info *info = data;
    if (name && !info->name[0]) {
        snprintf(info->name, sizeof(info->name), "%s", name);
    }
}

static void out_desc(void *data, struct wl_output *o, const char *desc) {
    (void)data; (void)o; (void)desc;
}

static const struct wl_output_listener out_listener = {
    .geometry = out_geom,
    .mode = out_mode,
    .done = out_done,
    .scale = out_scale,
    .name = out_name,
    .description = out_desc,
};

static void reg_global(void *data, struct wl_registry *reg, uint32_t id,
                       const char *iface, uint32_t version) {
    struct capture_state *st = data;
    if (strcmp(iface, wl_compositor_interface.name) == 0) {
        uint32_t v = version >= 4 ? 4 : version;
        st->compositor = wl_registry_bind(reg, id, &wl_compositor_interface, v);
    } else if (strcmp(iface, wl_shm_interface.name) == 0) {
        st->shm = wl_registry_bind(reg, id, &wl_shm_interface, 1);
    } else if (strcmp(iface, zwlr_screencopy_manager_v1_interface.name) == 0) {
        uint32_t v = version >= 3 ? 3 : version;
        st->screencopy = wl_registry_bind(reg, id, &zwlr_screencopy_manager_v1_interface, v);
    } else if (strcmp(iface, zxdg_output_manager_v1_interface.name) == 0) {
        uint32_t v = version >= 3 ? 3 : version;
        st->xdg_output_mgr = wl_registry_bind(reg, id, &zxdg_output_manager_v1_interface, v);
    } else if (strcmp(iface, zwlr_layer_shell_v1_interface.name) == 0) {
        uint32_t v = version >= 2 ? 2 : version;
        st->layer_shell = wl_registry_bind(reg, id, &zwlr_layer_shell_v1_interface, v);
    } else if (strcmp(iface, zwp_idle_inhibit_manager_v1_interface.name) == 0) {
        st->idle_inhibit_mgr = wl_registry_bind(reg, id, &zwp_idle_inhibit_manager_v1_interface, 1);
    } else if (strcmp(iface, wl_output_interface.name) == 0) {
        struct out_info *info = calloc(1, sizeof(*info));
        if (!info) return;
        info->name_id = id;
        info->scale = 1;
        uint32_t v = version >= 4 ? 4 : version;
        info->wl_output = wl_registry_bind(reg, id, &wl_output_interface, v);
        wl_output_add_listener(info->wl_output, &out_listener, info);
        wl_list_insert(&st->outputs, &info->link);
    }
}

static void reg_remove(void *data, struct wl_registry *reg, uint32_t id) {
    (void)data; (void)reg; (void)id;
}

static const struct wl_registry_listener reg_listener = {
    .global = reg_global,
    .global_remove = reg_remove,
};

static void idle_layer_configure(void *data, struct zwlr_layer_surface_v1 *surface,
                                 uint32_t serial, uint32_t width, uint32_t height) {
    (void)width;
    (void)height;
    struct capture_state *st = data;
    zwlr_layer_surface_v1_ack_configure(surface, serial);
    if (st->idle_surface && st->idle_buffer) {
        wl_surface_attach(st->idle_surface, st->idle_buffer, 0, 0);
        wl_surface_damage(st->idle_surface, 0, 0, 1, 1);
        wl_surface_commit(st->idle_surface);
    }
}

static void idle_layer_closed(void *data, struct zwlr_layer_surface_v1 *surface) {
    (void)data;
    (void)surface;
}

static const struct zwlr_layer_surface_v1_listener idle_layer_listener = {
    .configure = idle_layer_configure,
    .closed = idle_layer_closed,
};

static void free_idle_inhibitor(struct capture_state *st) {
    if (st->idle_inhibitor) {
        zwp_idle_inhibitor_v1_destroy(st->idle_inhibitor);
        st->idle_inhibitor = NULL;
    }
    if (st->idle_layer) {
        zwlr_layer_surface_v1_destroy(st->idle_layer);
        st->idle_layer = NULL;
    }
    if (st->idle_surface) {
        wl_surface_destroy(st->idle_surface);
        st->idle_surface = NULL;
    }
    if (st->idle_buffer) {
        wl_buffer_destroy(st->idle_buffer);
        st->idle_buffer = NULL;
    }
    if (st->idle_pool) {
        wl_shm_pool_destroy(st->idle_pool);
        st->idle_pool = NULL;
    }
    if (st->idle_shm_data && st->idle_shm_data != MAP_FAILED) {
        munmap(st->idle_shm_data, 4);
        st->idle_shm_data = NULL;
    }
    if (st->idle_shm_fd >= 0) {
        close(st->idle_shm_fd);
        st->idle_shm_fd = -1;
    }
}

static void setup_idle_inhibitor(struct capture_state *st, struct wl_output *output) {
    if (!st->compositor || !st->shm || !st->layer_shell || !st->idle_inhibit_mgr) {
        return;
    }
    int fd = memfd_create("lumen-screencopy-idle", MFD_CLOEXEC);
    if (fd < 0) return;
    if (ftruncate(fd, 4) < 0) {
        close(fd);
        return;
    }
    void *data = mmap(NULL, 4, PROT_READ | PROT_WRITE, MAP_SHARED, fd, 0);
    if (data == MAP_FAILED) {
        close(fd);
        return;
    }
    memset(data, 0, 4); // 1x1 fully transparent ARGB8888 pixel (alpha = 0)
    st->idle_shm_fd = fd;
    st->idle_shm_data = data;
    st->idle_pool = wl_shm_create_pool(st->shm, fd, 4);
    if (!st->idle_pool) {
        free_idle_inhibitor(st);
        return;
    }
    st->idle_buffer = wl_shm_pool_create_buffer(st->idle_pool, 0, 1, 1, 4, WL_SHM_FORMAT_ARGB8888);
    st->idle_surface = wl_compositor_create_surface(st->compositor);
    if (!st->idle_buffer || !st->idle_surface) {
        free_idle_inhibitor(st);
        return;
    }
    struct wl_region *empty = wl_compositor_create_region(st->compositor);
    if (empty) {
        wl_surface_set_input_region(st->idle_surface, empty);
        wl_region_destroy(empty);
    }
    st->idle_layer = zwlr_layer_shell_v1_get_layer_surface(
        st->layer_shell, st->idle_surface, output,
        ZWLR_LAYER_SHELL_V1_LAYER_TOP, "lumenstep-recording-idle");
    if (!st->idle_layer) {
        free_idle_inhibitor(st);
        return;
    }
    zwlr_layer_surface_v1_set_size(st->idle_layer, 1, 1);
    zwlr_layer_surface_v1_set_anchor(
        st->idle_layer,
        ZWLR_LAYER_SURFACE_V1_ANCHOR_TOP | ZWLR_LAYER_SURFACE_V1_ANCHOR_LEFT);
    zwlr_layer_surface_v1_set_exclusive_zone(st->idle_layer, -1);
    zwlr_layer_surface_v1_set_keyboard_interactivity(
        st->idle_layer, ZWLR_LAYER_SURFACE_V1_KEYBOARD_INTERACTIVITY_NONE);
    zwlr_layer_surface_v1_add_listener(st->idle_layer, &idle_layer_listener, st);
    wl_surface_commit(st->idle_surface);
    wl_display_roundtrip(st->display);
    st->idle_inhibitor = zwp_idle_inhibit_manager_v1_create_inhibitor(
        st->idle_inhibit_mgr, st->idle_surface);
    wl_display_flush(st->display);
}

static void free_shm_buffer(struct capture_state *st) {
    if (st->buffer) { wl_buffer_destroy(st->buffer); st->buffer = NULL; }
    if (st->pool) { wl_shm_pool_destroy(st->pool); st->pool = NULL; }
    if (st->shm_data && st->shm_data != MAP_FAILED) {
        munmap(st->shm_data, st->shm_size);
        st->shm_data = NULL;
    }
    if (st->shm_fd >= 0) { close(st->shm_fd); st->shm_fd = -1; }
    st->shm_size = 0;
    st->buf_width = st->buf_height = st->buf_stride = st->buf_format = 0;
}

static bool ensure_shm_buffer(struct capture_state *st, uint32_t fmt,
                              uint32_t w, uint32_t h, uint32_t stride) {
    if (st->buffer && st->buf_format == fmt && st->buf_width == w &&
        st->buf_height == h && st->buf_stride == stride) {
        return true;
    }
    free_shm_buffer(st);
    size_t size = (size_t)stride * (size_t)h;
    if (size == 0) return false;
    int fd = memfd_create("lumen-screencopy", MFD_CLOEXEC);
    if (fd < 0) return false;
    if (ftruncate(fd, (off_t)size) < 0) {
        close(fd);
        return false;
    }
    void *data = mmap(NULL, size, PROT_READ | PROT_WRITE, MAP_SHARED, fd, 0);
    if (data == MAP_FAILED) {
        close(fd);
        return false;
    }
    struct wl_shm_pool *pool = wl_shm_create_pool(st->shm, fd, (int32_t)size);
    if (!pool) {
        munmap(data, size);
        close(fd);
        return false;
    }
    struct wl_buffer *buf = wl_shm_pool_create_buffer(pool, 0, (int32_t)w, (int32_t)h,
                                                      (int32_t)stride, fmt);
    if (!buf) {
        wl_shm_pool_destroy(pool);
        munmap(data, size);
        close(fd);
        return false;
    }
    st->shm_fd = fd;
    st->shm_data = data;
    st->shm_size = size;
    st->pool = pool;
    st->buffer = buf;
    st->buf_format = fmt;
    st->buf_width = w;
    st->buf_height = h;
    st->buf_stride = stride;
    return true;
}

static bool ensure_stage_buffer(struct capture_state *st, size_t needed) {
    if (st->stage_buf && st->stage_size >= needed) {
        return true;
    }
    uint8_t *next = realloc(st->stage_buf, needed);
    if (!next) return false;
    st->stage_buf = next;
    st->stage_size = needed;
    return true;
}

static const char *ffmpeg_pixfmt(uint32_t fmt) {
    switch (fmt) {
        case WL_SHM_FORMAT_ARGB8888:
        case WL_SHM_FORMAT_XRGB8888:
            return "bgr0";
        case WL_SHM_FORMAT_ABGR8888:
        case WL_SHM_FORMAT_XBGR8888:
            return "rgb0";
        case WL_SHM_FORMAT_RGBA8888:
        case WL_SHM_FORMAT_RGBX8888:
            return "abgr";
        case WL_SHM_FORMAT_BGRA8888:
        case WL_SHM_FORMAT_BGRX8888:
            return "argb";
        default:
            return NULL;
    }
}

static void frame_buffer(void *data, struct zwlr_screencopy_frame_v1 *frame,
                         uint32_t format, uint32_t width, uint32_t height, uint32_t stride) {
    struct capture_state *st = data;
    st->frame_format = format;
    st->frame_width = width;
    st->frame_height = height;
    st->frame_stride = stride;
    st->frame_buffer_ready = true;
    if (st->probe_only) {
        st->frame_done = true;
        return;
    }
    if (!ensure_shm_buffer(st, format, width, height, stride)) {
        st->frame_failed = true;
        st->frame_done = true;
        return;
    }
    zwlr_screencopy_frame_v1_copy(frame, st->buffer);
}

static void frame_flags(void *data, struct zwlr_screencopy_frame_v1 *frame, uint32_t flags) {
    (void)frame;
    struct capture_state *st = data;
    st->frame_flags = flags;
}

static void frame_ready(void *data, struct zwlr_screencopy_frame_v1 *frame,
                        uint32_t tv_sec_hi, uint32_t tv_sec_lo, uint32_t tv_nsec) {
    (void)frame; (void)tv_sec_hi; (void)tv_sec_lo; (void)tv_nsec;
    struct capture_state *st = data;
    st->frame_done = true;
}

static void frame_failed(void *data, struct zwlr_screencopy_frame_v1 *frame) {
    (void)frame;
    struct capture_state *st = data;
    st->frame_failed = true;
    st->frame_done = true;
}

static void frame_damage(void *data, struct zwlr_screencopy_frame_v1 *frame,
                         uint32_t x, uint32_t y, uint32_t w, uint32_t h) {
    (void)data; (void)frame; (void)x; (void)y; (void)w; (void)h;
}

static void frame_linux_dmabuf(void *data, struct zwlr_screencopy_frame_v1 *frame,
                               uint32_t fmt, uint32_t w, uint32_t h) {
    (void)data; (void)frame; (void)fmt; (void)w; (void)h;
}

static void frame_buffer_done(void *data, struct zwlr_screencopy_frame_v1 *frame) {
    (void)data; (void)frame;
}

static const struct zwlr_screencopy_frame_v1_listener frame_listener = {
    .buffer = frame_buffer,
    .flags = frame_flags,
    .ready = frame_ready,
    .failed = frame_failed,
    .damage = frame_damage,
    .linux_dmabuf = frame_linux_dmabuf,
    .buffer_done = frame_buffer_done,
};

static bool write_all(int fd, const uint8_t *buf, size_t len) {
    size_t off = 0;
    while (off < len) {
        ssize_t n = write(fd, buf + off, len - off);
        if (n < 0) {
            if (errno == EINTR) {
                if (g_stop) return false;
                continue;
            }
            return false;
        }
        if (n == 0) return false;
        off += (size_t)n;
    }
    return true;
}

static bool pipe_ready_for_write(int fd) {
    struct pollfd pfd = { .fd = fd, .events = POLLOUT, .revents = 0 };
    int r = poll(&pfd, 1, 0);
    return r > 0 && (pfd.revents & POLLOUT) != 0 && (pfd.revents & (POLLERR | POLLHUP)) == 0;
}

static const uint8_t *prepare_frame_bytes(struct capture_state *st,
                                          uint32_t out_w, uint32_t out_h,
                                          size_t *out_bytes) {
    const uint8_t *base = (const uint8_t *)st->shm_data;
    bool y_invert = (st->frame_flags & ZWLR_SCREENCOPY_FRAME_V1_FLAGS_Y_INVERT) != 0;
    size_t dst_row_bytes = (size_t)out_w * 4;
    size_t total_bytes = dst_row_bytes * (size_t)out_h;
    *out_bytes = total_bytes;

    if (st->frame_width == out_w && st->frame_height == out_h) {
        if (!y_invert && st->frame_stride == dst_row_bytes) {
            return base;
        }
        if (!ensure_stage_buffer(st, total_bytes)) return NULL;
        for (uint32_t row = 0; row < out_h; row++) {
            uint32_t src_row = y_invert ? (out_h - 1 - row) : row;
            memcpy(st->stage_buf + (size_t)row * dst_row_bytes,
                   base + (size_t)src_row * st->frame_stride,
                   dst_row_bytes);
        }
        return st->stage_buf;
    }

    // Output modeset / scale change mid-recording: scale cleanly into the locked
    // rawvideo dimensions so FFmpeg never receives misaligned raw bytes.
    if (!ensure_stage_buffer(st, total_bytes)) return NULL;
    uint32_t src_w = st->frame_width ? st->frame_width : 1;
    uint32_t src_h = st->frame_height ? st->frame_height : 1;
    for (uint32_t dy = 0; dy < out_h; dy++) {
        uint32_t sy = (uint32_t)(((uint64_t)dy * src_h) / out_h);
        if (sy >= src_h) sy = src_h - 1;
        uint32_t eff_sy = y_invert ? (src_h - 1 - sy) : sy;
        const uint32_t *src_line = (const uint32_t *)(base + (size_t)eff_sy * st->frame_stride);
        uint32_t *dst_line = (uint32_t *)(st->stage_buf + (size_t)dy * dst_row_bytes);
        for (uint32_t dx = 0; dx < out_w; dx++) {
            uint32_t sx = (uint32_t)(((uint64_t)dx * src_w) / out_w);
            if (sx >= src_w) sx = src_w - 1;
            dst_line[dx] = src_line[sx];
        }
    }
    return st->stage_buf;
}

static struct out_info *pick_output(struct capture_state *st, const char *wanted,
                                    bool has_region, int rx, int ry, int rw, int rh) {
    struct out_info *info;
    struct out_info *first = NULL;
    int cx = rx + rw / 2;
    int cy = ry + rh / 2;
    wl_list_for_each(info, &st->outputs, link) {
        if (!first) first = info;
        if (wanted && wanted[0] && strcmp(info->name, wanted) == 0) {
            return info;
        }
    }
    if (wanted && wanted[0]) return NULL; // Never substitute a disconnected display.
    if (has_region) {
        wl_list_for_each(info, &st->outputs, link) {
            if (cx >= info->x && cx < info->x + info->width &&
                cy >= info->y && cy < info->y + info->height) {
                return info;
            }
        }
    }
    return first;
}

static int64_t monotonic_ns(void) {
    struct timespec ts;
    clock_gettime(CLOCK_MONOTONIC, &ts);
    return (int64_t)ts.tv_sec * 1000000000LL + ts.tv_nsec;
}

static int64_t frame_deadline_ns(int64_t start_ns, uint64_t frame_idx, int fps) {
    __int128 offset = ((__int128)frame_idx * 1000000000LL) / (__int128)fps;
    return start_ns + (int64_t)offset;
}

int main(int argc, char **argv) {
    int overlay_cursor = 1;
    int fps = 30;
    bool probe_only = false;
    bool inhibit_idle = false;
    bool has_region = false;
    int rx = 0, ry = 0, rw = 0, rh = 0;
    const char *wanted_output = NULL;

    for (int i = 1; i < argc; i++) {
        if (strcmp(argv[i], "--cursor") == 0 && i + 1 < argc) {
            overlay_cursor = atoi(argv[++i]) ? 1 : 0;
        } else if (strcmp(argv[i], "--fps") == 0 && i + 1 < argc) {
            fps = atoi(argv[++i]);
            if (fps < 1) fps = 1;
            if (fps > 60) fps = 60;
        } else if (strcmp(argv[i], "--output") == 0 && i + 1 < argc) {
            wanted_output = argv[++i];
        } else if (strcmp(argv[i], "--region") == 0 && i + 1 < argc) {
            if (sscanf(argv[++i], "%d,%d,%d,%d", &rx, &ry, &rw, &rh) == 4 && rw > 0 && rh > 0) {
                has_region = true;
            } else {
                fprintf(stderr, "Invalid --region (expected x,y,w,h)\n");
                return 2;
            }
        } else if (strcmp(argv[i], "--probe") == 0) {
            probe_only = true;
        } else if (strcmp(argv[i], "--inhibit-idle") == 0) {
            inhibit_idle = true;
        } else {
            fprintf(stderr,
                    "Usage: %s [--cursor 0|1] [--fps N] [--output NAME] [--region x,y,w,h] [--inhibit-idle] [--probe]\n",
                    argv[0]);
            return 2;
        }
    }

    signal(SIGPIPE, SIG_IGN);
    struct sigaction sa;
    memset(&sa, 0, sizeof(sa));
    sa.sa_handler = on_signal;
    sigaction(SIGINT, &sa, NULL);
    sigaction(SIGTERM, &sa, NULL);

    struct capture_state st;
    memset(&st, 0, sizeof(st));
    st.shm_fd = -1;
    st.idle_shm_fd = -1;
    st.probe_only = probe_only;
    wl_list_init(&st.outputs);

    st.display = wl_display_connect(NULL);
    if (!st.display) {
        fprintf(stderr, "lumen-screencopy: could not connect to Wayland display\n");
        return 1;
    }
    st.registry = wl_display_get_registry(st.display);
    wl_registry_add_listener(st.registry, &reg_listener, &st);
    wl_display_roundtrip(st.display);

    if (st.xdg_output_mgr) {
        struct out_info *info;
        wl_list_for_each(info, &st.outputs, link) {
            info->xdg_output = zxdg_output_manager_v1_get_xdg_output(st.xdg_output_mgr, info->wl_output);
            zxdg_output_v1_add_listener(info->xdg_output, &xdg_out_listener, info);
        }
    }
    wl_display_roundtrip(st.display);

    if (!st.shm || !st.screencopy) {
        fprintf(stderr, "lumen-screencopy: compositor missing wl_shm or wlr_screencopy\n");
        return 1;
    }

    struct out_info *target = pick_output(&st, wanted_output, has_region, rx, ry, rw, rh);
    if (!target) {
        fprintf(stderr, "lumen-screencopy: no Wayland output found\n");
        return 1;
    }

    int local_x = 0, local_y = 0, local_w = target->width, local_h = target->height;
    if (has_region) {
        int x1 = rx - target->x;
        int y1 = ry - target->y;
        int x2 = x1 + rw;
        int y2 = y1 + rh;
        if (x1 < 0) x1 = 0;
        if (y1 < 0) y1 = 0;
        if (target->width > 0 && x2 > target->width) x2 = target->width;
        if (target->height > 0 && y2 > target->height) y2 = target->height;
        local_x = x1;
        local_y = y1;
        local_w = x2 - x1;
        local_h = y2 - y1;
        if (local_w < 2 || local_h < 2) {
            fprintf(stderr, "lumen-screencopy: region outside target output\n");
            return 1;
        }
    }

    if (inhibit_idle && !probe_only) {
        setup_idle_inhibitor(&st, target->wl_output);
    }

    int64_t start_ns = 0;
    uint64_t emitted_frames = 0;
    uint32_t locked_w = 0, locked_h = 0;
    const char *locked_pixfmt = NULL;
    int rc = 0;

    while (!g_stop) {
        st.frame_buffer_ready = false;
        st.frame_done = false;
        st.frame_failed = false;
        st.frame_flags = 0;

        struct zwlr_screencopy_frame_v1 *frame = has_region
            ? zwlr_screencopy_manager_v1_capture_output_region(
                  st.screencopy, overlay_cursor, target->wl_output,
                  local_x, local_y, local_w, local_h)
            : zwlr_screencopy_manager_v1_capture_output(
                  st.screencopy, overlay_cursor, target->wl_output);
        if (!frame) {
            fprintf(stderr, "lumen-screencopy: failed to request frame\n");
            rc = 1;
            break;
        }
        zwlr_screencopy_frame_v1_add_listener(frame, &frame_listener, &st);

        while (!st.frame_done && !g_stop) {
            if (wl_display_dispatch(st.display) < 0) {
                st.frame_failed = true;
                break;
            }
        }
        zwlr_screencopy_frame_v1_destroy(frame);

        if (g_stop) break;
        if (st.frame_failed || !st.frame_buffer_ready) {
            fprintf(stderr, "lumen-screencopy: frame capture failed\n");
            rc = 1;
            break;
        }

        const char *pixfmt = ffmpeg_pixfmt(st.frame_format);
        if (!pixfmt) {
            fprintf(stderr, "lumen-screencopy: unsupported wl_shm format 0x%x\n", st.frame_format);
            rc = 1;
            break;
        }

        if (probe_only) {
            printf("%u %u %s\n", st.frame_width, st.frame_height, pixfmt);
            fflush(stdout);
            break;
        }

        if (locked_w == 0) {
            locked_w = st.frame_width;
            locked_h = st.frame_height;
            locked_pixfmt = pixfmt;
            start_ns = monotonic_ns();
        } else if (strcmp(pixfmt, locked_pixfmt) != 0) {
            fprintf(stderr, "lumen-screencopy: pixel format changed mid-recording (%s -> %s)\n",
                    locked_pixfmt, pixfmt);
            rc = 1;
            break;
        }

        size_t frame_bytes = 0;
        const uint8_t *out_ptr = prepare_frame_bytes(&st, locked_w, locked_h, &frame_bytes);
        if (!out_ptr) {
            fprintf(stderr, "lumen-screencopy: out of memory preparing frame\n");
            rc = 1;
            break;
        }

        if (!write_all(STDOUT_FILENO, out_ptr, frame_bytes)) {
            break;
        }
        emitted_frames++;

        // Keep video stream locked to monotonic wall-clock elapsed time over multi-hour
        // sessions. If the compositor dropped frame slots while FFmpeg is ready to read,
        // emit bounded duplicate frames so A/V sync never drifts across compile spikes.
        int64_t now = monotonic_ns();
        int catchup = 0;
        while (!g_stop && catchup < MAX_CATCHUP_FRAMES &&
               now >= frame_deadline_ns(start_ns, emitted_frames + 1, fps)) {
            if (!pipe_ready_for_write(STDOUT_FILENO)) {
                break;
            }
            if (!write_all(STDOUT_FILENO, out_ptr, frame_bytes)) {
                g_stop = 1;
                break;
            }
            emitted_frames++;
            catchup++;
            now = monotonic_ns();
        }
        if (g_stop) break;

        int64_t next_deadline = frame_deadline_ns(start_ns, emitted_frames, fps);
        if (now - next_deadline > 1000000000LL) {
            // Downstream encoder itself stalled > 1s; rebase smoothly without flooding pipe.
            start_ns = now - (int64_t)(((__int128)emitted_frames * 1000000000LL) / (__int128)fps);
            next_deadline = now;
        }

        while (!g_stop && next_deadline > now) {
            int64_t wait_ns = next_deadline - now;
            struct timespec req = {
                .tv_sec = wait_ns / 1000000000LL,
                .tv_nsec = wait_ns % 1000000000LL,
            };
            if (nanosleep(&req, NULL) == 0) break;
            if (errno != EINTR) break;
            now = monotonic_ns();
        }
    }

    free(st.stage_buf);
    free_idle_inhibitor(&st);
    free_shm_buffer(&st);
    struct out_info *it, *tmp;
    wl_list_for_each_safe(it, tmp, &st.outputs, link) {
        wl_list_remove(&it->link);
        if (it->xdg_output) zxdg_output_v1_destroy(it->xdg_output);
        if (it->wl_output) wl_output_destroy(it->wl_output);
        free(it);
    }
    if (st.idle_inhibit_mgr) zwp_idle_inhibit_manager_v1_destroy(st.idle_inhibit_mgr);
    if (st.layer_shell) zwlr_layer_shell_v1_destroy(st.layer_shell);
    if (st.xdg_output_mgr) zxdg_output_manager_v1_destroy(st.xdg_output_mgr);
    if (st.screencopy) zwlr_screencopy_manager_v1_destroy(st.screencopy);
    if (st.shm) wl_shm_destroy(st.shm);
    if (st.compositor) wl_compositor_destroy(st.compositor);
    if (st.registry) wl_registry_destroy(st.registry);
    wl_display_disconnect(st.display);
    return rc;
}
