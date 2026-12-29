// SPDX-License-Identifier: GPL-2.0-or-later
// Shared between lumen-screencopy (raw frames for the recorder) and
// lumen-screencast (the same program plus an H.264 mode for casting).
#ifndef LUMEN_SCREENCOPY_H
#define LUMEN_SCREENCOPY_H

#include <signal.h>
#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>
#include <wayland-client.h>

#include "idle-inhibit-unstable-v1-client.h"
#include "wlr-layer-shell-unstable-v1-client.h"
#include "wlr-screencopy-unstable-v1-client.h"
#include "xdg-output-unstable-v1-client.h"
#ifdef LUMEN_SCREENCAST
#include "linux-dmabuf-v1-client.h"
#endif

struct out_info {
    struct wl_list link;
    struct wl_output *wl_output;
    struct zxdg_output_v1 *xdg_output;
    uint32_t name_id;
    char name[128];
    int32_t x, y, width, height;
    int32_t scale;
    int32_t refresh_mhz;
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
#ifdef LUMEN_SCREENCAST
    struct zwp_linux_dmabuf_v1 *linux_dmabuf;
#endif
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

extern volatile sig_atomic_t g_stop;

void setup_idle_inhibitor(struct capture_state *st, struct wl_output *output);
void free_idle_inhibitor(struct capture_state *st);
bool ensure_shm_buffer(struct capture_state *st, uint32_t fmt,
                       uint32_t w, uint32_t h, uint32_t stride);
void free_shm_buffer(struct capture_state *st);
const char *ffmpeg_pixfmt(uint32_t fmt);
bool write_all(int fd, const uint8_t *buf, size_t len);
int64_t monotonic_ns(void);

#ifdef LUMEN_SCREENCAST
// --h264: what lumen-screencast adds. The capture target comes from the shared
// options (--output, --region, --cursor, --fps, --probe).
struct cast_options {
    bool h264;
    int max_width, max_height;   // --size WxH: the picture is fitted inside, never enlarged
    bool pad;                    // --pad: fill the box exactly, with black bars
    int bitrate;                 // --bitrate, bits per second
    int gop;                     // --gop, frames between key frames; 0 = only when asked
    bool constant_rate;          // --constant-rate: exactly --fps frames a second, as raw Annex B
    bool software;               // --software: skip the GPU path
    bool baseline;               // --baseline: Constrained Baseline, for receivers that take no other
    bool record;                 // --record: a file's worth of quality, as a NUT stream (see lumen-screencast.c)
    int quality;                 // --quality: x264's CRF, or what the GPU takes for one, for --record: lower is finer
    bool hardware;               // --hardware: fail where --record would fall back to software
    bool size_set;
    int fps;
    int refresh_mhz;             // the display's own rate, 0 if it did not say
    int overlay_cursor;
    bool probe_only;
    struct wl_output *output;
    bool has_region;
    int x, y, width, height;
};

#define SCREENCAST_USAGE \
    " [--h264 [--size WxH] [--pad] [--bitrate BPS] [--gop N] [--constant-rate] [--baseline] [--software]" \
    " [--record [--quality N] [--hardware]]]"

void screencast_default_options(struct cast_options *o);
bool screencast_parse_option(struct cast_options *o, int argc, char **argv, int *i);
int run_screencast(struct capture_state *st, const struct cast_options *o);
#endif

#endif
