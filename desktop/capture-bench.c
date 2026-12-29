// SPDX-License-Identifier: GPL-2.0-or-later
// Wayland test client for the screen recording bench (desktop/capture-bench-test).
//
// It covers the first output and draws, once per frame callback, its frame
// number as black and white blocks along the top, and a bar that moves by a
// fixed step. A recording of it therefore says which frames it holds, and the
// log says when the compositor presented each of them.
//
// The strip is 35 blocks: white, black, the number in 32 bits (highest first,
// white is one) and one block that makes the count of white data blocks even.
#define _GNU_SOURCE
#include <errno.h>
#include <getopt.h>
#include <poll.h>
#include <signal.h>
#include <stdbool.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/mman.h>
#include <sys/timerfd.h>
#include <time.h>
#include <unistd.h>
#include <wayland-client.h>

#include "presentation-time-client.h"
#include "wlr-layer-shell-unstable-v1-client.h"
#include "wlr-virtual-pointer-unstable-v1-client.h"

#define STRIP_BLOCKS 35
#define BLOCK_MAX 48
#define BAR_WIDTH 8
#define BAR_STEP 13
#define POINTER_STEP 7
#define POINTER_MARGIN 16
#define BUFFERS 4

#define BACKGROUND 0xff202428u
#define WHITE 0xffffffffu
#define BLACK 0xff000000u

static volatile sig_atomic_t stopping;

struct buffer {
    struct wl_buffer *wl;
    uint32_t *pixels;
    bool busy;
    bool drawn;     // holds an earlier frame, so only what moves is redrawn
    bool flash;
    int bar_x;
};

struct row {
    struct row *next;
    uint32_t n;
    int64_t commit_ns;
    int64_t presented_ns;
    uint32_t refresh_ns, flags;
    bool flash, done;
    int ptr_x;
};

static struct {
    struct wl_display *display;
    struct wl_compositor *compositor;
    struct wl_shm *shm;
    struct wl_output *output;
    struct wl_seat *seat;
    struct zwlr_layer_shell_v1 *layer_shell;
    struct wp_presentation *presentation;
    struct zwlr_virtual_pointer_manager_v1 *pointer_manager;
    uint32_t pointer_manager_version;
    struct zwlr_virtual_pointer_v1 *pointer;
    struct wl_surface *surface;
    struct zwlr_layer_surface_v1 *layer;
    struct buffer buffers[BUFFERS];
    int width, height, block;
    int32_t mode_refresh;       // mHz
    clockid_t clock_id;
    bool have_clock, configured, waiting_for_buffer;

    long frames_limit;
    int every;
    long still_from, still_to;
    double flash_period;
    bool use_pointer;
    FILE *log;

    int timer;
    bool timer_armed;
    uint64_t callbacks;         // N': frame callbacks, and timer ticks while still
    uint32_t frames;            // N: frames with content committed
    uint32_t last_bar_x;
    bool last_flash;
    double period_ns;           // measured time between frame callbacks
    int64_t last_callback_ns;
    int64_t last_predicted_ns;
    struct row *first_row, *last_row;
    int outstanding;
} app = { .every = 1, .still_from = -1, .still_to = -1 };

static void die(const char *message) {
    fprintf(stderr, "capture-bench: %s\n", message);
    exit(1);
}

static int64_t monotonic_ns(void) {
    struct timespec ts;
    clock_gettime(CLOCK_MONOTONIC, &ts);
    return (int64_t)ts.tv_sec * 1000000000LL + ts.tv_nsec;
}

static void on_signal(int sig) {
    (void)sig;
    stopping = 1;
}

// Rows are written in the order the frames were committed.
static void write_rows(bool all) {
    while (app.first_row && (app.first_row->done || all)) {
        struct row *row = app.first_row;
        if (app.log) {
            fprintf(app.log, "%u,%lld,", row->n, (long long)row->commit_ns);
            if (row->presented_ns) fprintf(app.log, "%lld", (long long)row->presented_ns);
            fprintf(app.log, ",%u,%u,%d,", row->refresh_ns, row->flags, row->flash ? 1 : 0);
            if (row->ptr_x >= 0) fprintf(app.log, "%d", row->ptr_x);
            fputc('\n', app.log);
        }
        app.first_row = row->next;
        if (!app.first_row) app.last_row = NULL;
        // A row still waiting for feedback stays allocated: its listener holds it.
        if (row->done) free(row);
    }
}

static void feedback_sync_output(void *data, struct wp_presentation_feedback *feedback, struct wl_output *output) {
    (void)data; (void)feedback; (void)output;
}

static void feedback_presented(void *data, struct wp_presentation_feedback *feedback,
                               uint32_t sec_hi, uint32_t sec_lo, uint32_t nsec, uint32_t refresh,
                               uint32_t seq_hi, uint32_t seq_lo, uint32_t flags) {
    (void)seq_hi; (void)seq_lo;
    struct row *row = data;
    row->presented_ns = (int64_t)((((uint64_t)sec_hi << 32) | sec_lo) * 1000000000ULL + nsec);
    row->refresh_ns = refresh;
    row->flags = flags;
    row->done = true;
    app.outstanding--;
    wp_presentation_feedback_destroy(feedback);
    write_rows(false);
}

static void feedback_discarded(void *data, struct wp_presentation_feedback *feedback) {
    struct row *row = data;
    row->done = true;
    app.outstanding--;
    wp_presentation_feedback_destroy(feedback);
    write_rows(false);
}

static const struct wp_presentation_feedback_listener feedback_listener = {
    .sync_output = feedback_sync_output,
    .presented = feedback_presented,
    .discarded = feedback_discarded,
};

static void fill(uint32_t *pixels, int x, int y, int width, int height, uint32_t colour) {
    for (int row = y; row < y + height; row++) {
        uint32_t *line = pixels + (size_t)row * app.width + x;
        for (int col = 0; col < width; col++) line[col] = colour;
    }
}

// The bar stops above the line the pointer travels along.
static int bar_bottom(void) {
    return app.height * 6 / 10;
}

static void draw_strip(uint32_t *pixels, uint32_t n) {
    int parity = __builtin_parity(n);
    for (int i = 0; i < STRIP_BLOCKS; i++) {
        bool white;
        if (i == 0) white = true;
        else if (i == 1) white = false;
        else if (i == STRIP_BLOCKS - 1) white = parity;
        else white = (n >> (31 - (i - 2))) & 1;
        fill(pixels, i * app.block, 0, app.block, app.block, white ? WHITE : BLACK);
    }
}

static void draw(struct buffer *buffer, uint32_t n, int bar_x, bool flash) {
    uint32_t *pixels = buffer->pixels;
    int top = app.block;
    if (!buffer->drawn) {
        fill(pixels, 0, 0, app.width, app.height, BACKGROUND);
        buffer->flash = false;
        buffer->bar_x = -1;
    }
    if (flash) {
        fill(pixels, 0, top, app.width, app.height - top, WHITE);
    } else {
        if (buffer->flash) fill(pixels, 0, top, app.width, app.height - top, BACKGROUND);
        else if (buffer->bar_x >= 0) fill(pixels, buffer->bar_x, top, BAR_WIDTH, bar_bottom() - top, BACKGROUND);
        fill(pixels, bar_x, top, BAR_WIDTH, bar_bottom() - top, WHITE);
    }
    draw_strip(pixels, n);
    buffer->drawn = true;
    buffer->flash = flash;
    buffer->bar_x = flash ? -1 : bar_x;
}

static const struct wl_callback_listener frame_listener;

static void request_callback(void) {
    struct wl_callback *callback = wl_surface_frame(app.surface);
    wl_callback_add_listener(callback, &frame_listener, NULL);
}

static void commit_content(void) {
    struct buffer *buffer = NULL;
    for (int i = 0; i < BUFFERS; i++) {
        if (!app.buffers[i].busy) {
            buffer = &app.buffers[i];
            break;
        }
    }
    if (!buffer) {
        app.waiting_for_buffer = true;
        return;
    }
    app.waiting_for_buffer = false;

    struct row *row = calloc(1, sizeof(*row));
    if (!row) die("out of memory");
    row->n = app.frames;
    row->ptr_x = -1;

    int64_t now = monotonic_ns();
    if (app.flash_period > 0) {
        // A frame committed on the frame callback is shown at the next refresh.
        int64_t predicted = now + (int64_t)app.period_ns;
        int64_t flash_ns = (int64_t)(app.flash_period * 1e9);
        row->flash = app.last_predicted_ns && predicted / flash_ns > app.last_predicted_ns / flash_ns;
        app.last_predicted_ns = predicted;
    }

    int bar_x = (int)(((uint64_t)app.frames * BAR_STEP) % (app.width - BAR_WIDTH));
    draw(buffer, app.frames, bar_x, row->flash);

    wl_surface_attach(app.surface, buffer->wl, 0, 0);
    // Damage is what differs from the frame now on screen, not from this buffer.
    int top = app.block;
    if (app.frames == 0) {
        wl_surface_damage_buffer(app.surface, 0, 0, app.width, app.height);
    } else {
        wl_surface_damage_buffer(app.surface, 0, 0, STRIP_BLOCKS * app.block, app.block);
        if (row->flash || app.last_flash) {
            wl_surface_damage_buffer(app.surface, 0, top, app.width, app.height - top);
        } else {
            wl_surface_damage_buffer(app.surface, (int)app.last_bar_x, top, BAR_WIDTH, bar_bottom() - top);
            wl_surface_damage_buffer(app.surface, bar_x, top, BAR_WIDTH, bar_bottom() - top);
        }
    }

    if (app.pointer) {
        int travel = app.width - 2 * POINTER_MARGIN;
        row->ptr_x = POINTER_MARGIN + (int)(((uint64_t)app.frames * POINTER_STEP) % travel);
        zwlr_virtual_pointer_v1_motion_absolute(app.pointer, (uint32_t)(now / 1000000), row->ptr_x,
                                                app.height * 7 / 10, app.width, app.height);
        zwlr_virtual_pointer_v1_frame(app.pointer);
    }

    struct wp_presentation_feedback *feedback = wp_presentation_feedback(app.presentation, app.surface);
    wp_presentation_feedback_add_listener(feedback, &feedback_listener, row);
    request_callback();
    row->commit_ns = monotonic_ns();
    wl_surface_commit(app.surface);
    buffer->busy = true;

    if (app.last_row) app.last_row->next = row;
    else app.first_row = row;
    app.last_row = row;
    app.outstanding++;
    app.last_bar_x = row->flash ? 0 : (uint32_t)bar_x;
    app.last_flash = row->flash;
    app.frames++;
}

static void set_timer(bool on) {
    if (on == app.timer_armed) return;
    struct itimerspec spec = {0};
    if (on) {
        spec.it_interval.tv_nsec = (long)app.period_ns;
        spec.it_value = spec.it_interval;
    }
    if (timerfd_settime(app.timer, 0, &spec, NULL) < 0) die("cannot set the timer");
    app.timer_armed = on;
}

// One refresh of the screen, told by a frame callback or, while still, the timer.
static void tick(void) {
    uint64_t index = app.callbacks++;
    if (app.frames_limit && (long)app.frames >= app.frames_limit) return;
    if (app.still_from >= 0 && (long)index >= app.still_from && (long)index < app.still_to) {
        // Nothing is committed, so no callback will come: the timer keeps count.
        set_timer(true);
        app.last_callback_ns = 0;
        return;
    }
    set_timer(false);
    if (app.every > 1 && index % app.every != 0) {
        // Only asks for the next callback. The content does not change.
        request_callback();
        wl_surface_commit(app.surface);
        return;
    }
    commit_content();
}

static void frame_done(void *data, struct wl_callback *callback, uint32_t time) {
    (void)data; (void)time;
    wl_callback_destroy(callback);
    int64_t now = monotonic_ns();
    if (app.last_callback_ns) {
        double interval = (double)(now - app.last_callback_ns);
        if (interval > 4e6 && interval < 50e6) app.period_ns += (interval - app.period_ns) * 0.05;
    }
    app.last_callback_ns = now;
    tick();
}

static const struct wl_callback_listener frame_listener = { .done = frame_done };

static void buffer_release(void *data, struct wl_buffer *wl) {
    (void)wl;
    struct buffer *buffer = data;
    buffer->busy = false;
}

static const struct wl_buffer_listener buffer_listener = { .release = buffer_release };

static void make_buffers(void) {
    size_t stride = (size_t)app.width * 4, size = stride * app.height;
    int fd = memfd_create("capture-bench", MFD_CLOEXEC);
    if (fd < 0 || ftruncate(fd, (off_t)(size * BUFFERS)) < 0) die("cannot allocate shared memory");
    uint8_t *data = mmap(NULL, size * BUFFERS, PROT_READ | PROT_WRITE, MAP_SHARED, fd, 0);
    if (data == MAP_FAILED) die("cannot map shared memory");
    struct wl_shm_pool *pool = wl_shm_create_pool(app.shm, fd, (int32_t)(size * BUFFERS));
    for (int i = 0; i < BUFFERS; i++) {
        app.buffers[i].pixels = (uint32_t *)(data + size * i);
        app.buffers[i].wl = wl_shm_pool_create_buffer(pool, (int32_t)(size * i), app.width, app.height,
                                                      (int32_t)stride, WL_SHM_FORMAT_XRGB8888);
        wl_buffer_add_listener(app.buffers[i].wl, &buffer_listener, &app.buffers[i]);
    }
    wl_shm_pool_destroy(pool);
    close(fd);
}

static void layer_configure(void *data, struct zwlr_layer_surface_v1 *layer, uint32_t serial,
                            uint32_t width, uint32_t height) {
    (void)data;
    zwlr_layer_surface_v1_ack_configure(layer, serial);
    if (!app.configured) {
        app.width = (int)width;
        app.height = (int)height;
        app.configured = true;
    } else if ((int)width != app.width || (int)height != app.height) {
        die("the output changed size");
    }
}

static void layer_closed(void *data, struct zwlr_layer_surface_v1 *layer) {
    (void)data; (void)layer;
    stopping = 1;
}

static const struct zwlr_layer_surface_v1_listener layer_listener = {
    .configure = layer_configure,
    .closed = layer_closed,
};

static void clock_id(void *data, struct wp_presentation *presentation, uint32_t id) {
    (void)data; (void)presentation;
    app.clock_id = (clockid_t)id;
    app.have_clock = true;
}

static const struct wp_presentation_listener presentation_listener = { .clock_id = clock_id };

static void output_geometry(void *d, struct wl_output *o, int32_t x, int32_t y, int32_t pw, int32_t ph,
                            int32_t subpixel, const char *make, const char *model, int32_t transform) {
    (void)d; (void)o; (void)x; (void)y; (void)pw; (void)ph; (void)subpixel; (void)make; (void)model;
    (void)transform;
}

static void output_mode(void *data, struct wl_output *output, uint32_t flags, int32_t width, int32_t height,
                        int32_t refresh) {
    (void)data; (void)output; (void)width; (void)height;
    if (flags & WL_OUTPUT_MODE_CURRENT) app.mode_refresh = refresh;
}

static void output_done(void *d, struct wl_output *o) { (void)d; (void)o; }
static void output_scale(void *d, struct wl_output *o, int32_t scale) { (void)d; (void)o; (void)scale; }

static const struct wl_output_listener output_listener = {
    .geometry = output_geometry,
    .mode = output_mode,
    .done = output_done,
    .scale = output_scale,
};

static void global_add(void *data, struct wl_registry *registry, uint32_t name, const char *interface,
                       uint32_t version) {
    (void)data;
    if (!strcmp(interface, wl_compositor_interface.name) && version >= 4) {
        app.compositor = wl_registry_bind(registry, name, &wl_compositor_interface, 4);
    } else if (!strcmp(interface, wl_shm_interface.name)) {
        app.shm = wl_registry_bind(registry, name, &wl_shm_interface, 1);
    } else if (!strcmp(interface, wl_output_interface.name) && !app.output) {
        app.output = wl_registry_bind(registry, name, &wl_output_interface, version < 2 ? version : 2);
        wl_output_add_listener(app.output, &output_listener, NULL);
    } else if (!strcmp(interface, wl_seat_interface.name) && !app.seat) {
        app.seat = wl_registry_bind(registry, name, &wl_seat_interface, 1);
    } else if (!strcmp(interface, zwlr_layer_shell_v1_interface.name)) {
        app.layer_shell = wl_registry_bind(registry, name, &zwlr_layer_shell_v1_interface, 1);
    } else if (!strcmp(interface, wp_presentation_interface.name)) {
        app.presentation = wl_registry_bind(registry, name, &wp_presentation_interface, 1);
        wp_presentation_add_listener(app.presentation, &presentation_listener, NULL);
    } else if (!strcmp(interface, zwlr_virtual_pointer_manager_v1_interface.name)) {
        app.pointer_manager_version = version < 2 ? version : 2;
        app.pointer_manager = wl_registry_bind(registry, name, &zwlr_virtual_pointer_manager_v1_interface,
                                               app.pointer_manager_version);
    }
}

static void global_remove(void *data, struct wl_registry *registry, uint32_t name) {
    (void)data; (void)registry; (void)name;
}

static const struct wl_registry_listener registry_listener = { .global = global_add, .global_remove = global_remove };

static void parse_options(int argc, char **argv) {
    static const struct option options[] = {
        {"log", required_argument, 0, 'l'},
        {"frames", required_argument, 0, 'f'},
        {"every", required_argument, 0, 'e'},
        {"still", required_argument, 0, 's'},
        {"flash-period", required_argument, 0, 'p'},
        {"pointer", no_argument, 0, 'm'},
        {0, 0, 0, 0},
    };
    int option;
    const char *log_path = NULL;
    while ((option = getopt_long(argc, argv, "", options, NULL)) != -1) {
        switch (option) {
        case 'l': log_path = optarg; break;
        case 'f': app.frames_limit = atol(optarg); break;
        case 'e': app.every = atoi(optarg); break;
        case 's':
            if (sscanf(optarg, "%ld:%ld", &app.still_from, &app.still_to) != 2 || app.still_from < 1 ||
                app.still_to <= app.still_from)
                die("--still wants FROM:TO with 1 <= FROM < TO");
            break;
        case 'p': app.flash_period = atof(optarg); break;
        case 'm': app.use_pointer = true; break;
        default:
            die("usage: capture-bench --log FILE [--frames COUNT] [--every K] [--still FROM:TO] "
                "[--flash-period SECONDS] [--pointer]");
        }
    }
    if (!log_path || app.every < 1 || app.flash_period < 0) die("--log FILE is needed and values must be positive");
    app.log = fopen(log_path, "w");
    if (!app.log) die("cannot open the log");
    setvbuf(app.log, NULL, _IOLBF, 0);
}

int main(int argc, char **argv) {
    parse_options(argc, argv);

    struct sigaction action = { .sa_handler = on_signal };
    sigaction(SIGINT, &action, NULL);
    sigaction(SIGTERM, &action, NULL);

    app.display = wl_display_connect(NULL);
    if (!app.display) die("cannot connect to the Wayland display");
    struct wl_registry *registry = wl_display_get_registry(app.display);
    wl_registry_add_listener(registry, &registry_listener, NULL);
    wl_display_roundtrip(app.display);
    wl_display_roundtrip(app.display);
    if (!app.compositor || !app.shm || !app.output || !app.layer_shell) die("the compositor lacks layer-shell");
    if (!app.presentation || !app.have_clock) die("the compositor lacks wp_presentation");
    if (app.clock_id != CLOCK_MONOTONIC) die("wp_presentation does not report CLOCK_MONOTONIC");

    app.surface = wl_compositor_create_surface(app.compositor);
    app.layer = zwlr_layer_shell_v1_get_layer_surface(app.layer_shell, app.surface, app.output,
                                                      ZWLR_LAYER_SHELL_V1_LAYER_OVERLAY, "lumenstep-capture-bench");
    zwlr_layer_surface_v1_set_size(app.layer, 0, 0);
    zwlr_layer_surface_v1_set_anchor(app.layer, ZWLR_LAYER_SURFACE_V1_ANCHOR_TOP |
                                     ZWLR_LAYER_SURFACE_V1_ANCHOR_BOTTOM | ZWLR_LAYER_SURFACE_V1_ANCHOR_LEFT |
                                     ZWLR_LAYER_SURFACE_V1_ANCHOR_RIGHT);
    zwlr_layer_surface_v1_set_exclusive_zone(app.layer, -1);
    zwlr_layer_surface_v1_set_keyboard_interactivity(app.layer,
                                                     ZWLR_LAYER_SURFACE_V1_KEYBOARD_INTERACTIVITY_NONE);
    zwlr_layer_surface_v1_add_listener(app.layer, &layer_listener, NULL);
    // Clicks and the pointer pass through.
    struct wl_region *empty = wl_compositor_create_region(app.compositor);
    wl_surface_set_input_region(app.surface, empty);
    wl_region_destroy(empty);
    wl_surface_commit(app.surface);
    while (!app.configured && wl_display_dispatch(app.display) >= 0) {
    }
    if (!app.configured) die("the surface was never configured");

    app.block = app.width / STRIP_BLOCKS < BLOCK_MAX ? app.width / STRIP_BLOCKS : BLOCK_MAX;
    if (app.block < 8 || app.height < 4 * BLOCK_MAX) die("the output is too small");
    fprintf(app.log, "# surface=%dx%d block=%d strip_blocks=%d pointer_step=%d every=%d\n", app.width, app.height,
            app.block, STRIP_BLOCKS, POINTER_STEP, app.every);
    fprintf(app.log, "n,commit_ns,presented_ns,refresh_ns,flags,flash,ptr_x\n");

    struct wl_region *opaque = wl_compositor_create_region(app.compositor);
    wl_region_add(opaque, 0, 0, app.width, app.height);
    wl_surface_set_opaque_region(app.surface, opaque);
    wl_region_destroy(opaque);
    make_buffers();

    if (app.use_pointer) {
        if (!app.pointer_manager) die("the compositor lacks wlr-virtual-pointer");
        app.pointer = app.pointer_manager_version >= 2
            ? zwlr_virtual_pointer_manager_v1_create_virtual_pointer_with_output(app.pointer_manager, app.seat,
                                                                                 app.output)
            : zwlr_virtual_pointer_manager_v1_create_virtual_pointer(app.pointer_manager, app.seat);
    }

    app.period_ns = app.mode_refresh > 0 ? 1e12 / app.mode_refresh : 1e9 / 60;
    app.timer = timerfd_create(CLOCK_MONOTONIC, TFD_CLOEXEC | TFD_NONBLOCK);
    if (app.timer < 0) die("cannot create a timer");
    tick();

    struct pollfd fds[2] = {
        { .fd = wl_display_get_fd(app.display), .events = POLLIN },
        { .fd = app.timer, .events = POLLIN },
    };
    int64_t finished_ns = 0;
    while (!stopping) {
        if (app.frames_limit && (long)app.frames >= app.frames_limit) {
            if (!finished_ns) finished_ns = monotonic_ns();
            if (!app.outstanding || monotonic_ns() - finished_ns > 1000000000LL) break;
        }
        while (wl_display_prepare_read(app.display) != 0) wl_display_dispatch_pending(app.display);
        if (app.waiting_for_buffer) {
            wl_display_cancel_read(app.display);
            commit_content();
            if (app.waiting_for_buffer && wl_display_dispatch(app.display) < 0) break;
            continue;
        }
        wl_display_flush(app.display);
        if (poll(fds, 2, 1000) < 0) {
            wl_display_cancel_read(app.display);
            if (errno == EINTR) continue;
            die("poll failed");
        }
        if (fds[0].revents & POLLIN) {
            if (wl_display_read_events(app.display) < 0) break;
        } else {
            wl_display_cancel_read(app.display);
        }
        if (fds[0].revents & (POLLERR | POLLHUP)) break;
        if (wl_display_dispatch_pending(app.display) < 0) break;
        uint64_t expired;
        if (app.timer_armed && read(app.timer, &expired, sizeof(expired)) == sizeof(expired)) {
            while (expired-- && app.timer_armed) tick();
        }
    }

    // Take the feedback already on its way before writing what is left.
    wl_display_roundtrip(app.display);
    write_rows(true);
    fclose(app.log);
    fprintf(stderr, "capture-bench: %u frames, %llu callbacks, %.3f ms between callbacks\n", app.frames,
            (unsigned long long)app.callbacks, app.period_ns / 1e6);
    wl_display_disconnect(app.display);
    return 0;
}
