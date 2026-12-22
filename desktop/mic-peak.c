// SPDX-License-Identifier: GPL-2.0-or-later
// Short, explicitly requested check of one Pulse source. Only peak magnitudes
// cross the pipe. No default-device fallback, unmute, playback or storage.
#include <pulse/pulseaudio.h>
#include <sys/inotify.h>
#include <sys/prctl.h>
#include <unistd.h>
#include <errno.h>
#include <math.h>
#include <signal.h>
#include <stdbool.h>
#include <stdlib.h>
#include <string.h>

static pa_mainloop_api *loop;
static pa_stream *stream;
static const char *name;
static uint32_t index_id;
static bool started;
static bool monitor_mode;
static bool muted_state;
static bool reported_initial;

static void stop(void) { _exit(1); }

static void submitted(pa_operation *op) {
    if (!op) stop();
    pa_operation_unref(op);
}

static void lock_event(pa_mainloop_api *api, pa_io_event *event, int fd,
                       pa_io_event_flags_t flags, void *data) {
    char buf[4096] __attribute__((aligned(__alignof__(struct inotify_event))));
    ssize_t size = read(fd, buf, sizeof buf);
    if (size <= 0) stop();
    for (ssize_t i = 0; i < size;) {
        struct inotify_event *e = (struct inotify_event *)(buf+i);
        if (!e->len || !strcmp(e->name, "locked")) stop();
        i += sizeof *e + e->len;
    }
}

static void verify(pa_stream *s) {
    const char *device = pa_stream_get_device_name(s);
    if (!device || strcmp(device, name) || pa_stream_get_device_index(s) != index_id) stop();
}

static void peaks(pa_stream *s, size_t length, void *data) {
    (void)length;
    (void)data;
    verify(s);
    float peak = 0;
    bool had_samples = false;
    while (pa_stream_readable_size(s) > 0) {
        const void *samples = NULL;
        size_t bytes = 0;
        if (pa_stream_peek(s, &samples, &bytes) < 0) stop();
        if (!bytes) break;
        const float *values = samples;
        if (values) {
            had_samples = true;
            for (size_t i = 0; i < bytes / sizeof(float); i++) {
                if (isfinite(values[i])) peak = fmaxf(peak, fabsf(values[i]));
            }
        }
        if (pa_stream_drop(s) < 0) stop();
    }
    if (!had_samples) return;
    if (monitor_mode) {
        if (muted_state) return;
        unsigned char level = (unsigned char)roundf(fminf(1.0f, peak) * 254.0f);
        if (write(STDOUT_FILENO, &level, 1) != 1) stop();
        return;
    }
    unsigned char level = (unsigned char)roundf(fminf(1, peak)*255);
    if (write(STDOUT_FILENO, &level, 1) != 1) stop();
}

static void moved(pa_stream *s, void *data) { stop(); }
static void uncorked(pa_stream *s, int ok, void *data) {
    if (!ok) stop();
    verify(s);
}

static void ready(pa_stream *s, void *data) {
    if (!PA_STREAM_IS_GOOD(pa_stream_get_state(s))) stop();
    if (pa_stream_get_state(s) != PA_STREAM_READY) return;
    verify(s);
    submitted(pa_stream_cork(s, 0, uncorked, NULL));
}

static void source(pa_context *c, const pa_source_info *info, int end, void *data) {
    if (end > 0) return;
    if (!info || info->monitor_of_sink != PA_INVALID_INDEX ||
        info->index != index_id || strcmp(info->name, name)) stop();
    if (!monitor_mode) {
        if (info->mute) stop();
    } else if (info->mute) {
        if (!muted_state || !reported_initial) {
            muted_state = true;
            reported_initial = true;
            unsigned char muted_marker = 0xFF;
            if (write(STDOUT_FILENO, &muted_marker, 1) != 1) stop();
        }
    } else if (muted_state || !reported_initial) {
        muted_state = false;
        reported_initial = true;
        unsigned char unmuted_marker = 0x00;
        if (write(STDOUT_FILENO, &unmuted_marker, 1) != 1) stop();
    }
    if (stream) return;
    pa_sample_spec spec = { PA_SAMPLE_FLOAT32NE, 30, 1 };
    pa_buffer_attr attr = { sizeof(float) * 4, UINT32_MAX, UINT32_MAX, UINT32_MAX, sizeof(float) };
    stream = pa_stream_new(c, "Test Microphone", &spec, NULL);
    if (!stream) stop();
    pa_stream_set_state_callback(stream, ready, NULL);
    pa_stream_set_read_callback(stream, peaks, NULL);
    pa_stream_set_moved_callback(stream, moved, NULL);
    if (pa_stream_connect_record(stream, name, &attr, PA_STREAM_DONT_MOVE |
            PA_STREAM_START_CORKED | PA_STREAM_PEAK_DETECT | PA_STREAM_ADJUST_LATENCY) < 0) stop();
}

static void server(pa_context *c, const pa_server_info *info, void *data) {
    if (!monitor_mode && (!info || !info->default_source_name || strcmp(info->default_source_name, name))) stop();
    submitted(pa_context_get_source_info_by_index(c, index_id, source, NULL));
}

static void changed(pa_context *c, pa_subscription_event_type_t type, uint32_t id, void *data) {
    int facility = type & PA_SUBSCRIPTION_EVENT_FACILITY_MASK;
    if (facility == PA_SUBSCRIPTION_EVENT_SOURCE && id == index_id) {
        if ((type & PA_SUBSCRIPTION_EVENT_TYPE_MASK) == PA_SUBSCRIPTION_EVENT_REMOVE) stop();
        if (started) submitted(pa_context_get_source_info_by_index(c, id, source, NULL));
    } else if (facility == PA_SUBSCRIPTION_EVENT_SERVER && started)
        submitted(pa_context_get_server_info(c, server, NULL));
}

static void subscribed(pa_context *c, int ok, void *data) {
    if (!ok) stop();
    started = true;
    submitted(pa_context_get_server_info(c, server, NULL));
}

static void connected(pa_context *c, void *data) {
    if (!PA_CONTEXT_IS_GOOD(pa_context_get_state(c))) stop();
    if (pa_context_get_state(c) != PA_CONTEXT_READY) return;
    if (pa_context_get_server_protocol_version(c) < 13 || pa_context_is_local(c) != 1) stop();
    pa_context_set_subscribe_callback(c, changed, NULL);
    submitted(pa_context_subscribe(c, PA_SUBSCRIPTION_MASK_SERVER |
                                   PA_SUBSCRIPTION_MASK_SOURCE, subscribed, NULL));
}

int main(int argc, char **argv) {
    monitor_mode = (argc == 5 && strcmp(argv[4], "--monitor") == 0);
    if ((argc != 4 && !monitor_mode) || prctl(PR_SET_PDEATHSIG, SIGKILL) || getppid() == 1) return 1;
    if (!monitor_mode) alarm(10);
    name = argv[1];
    char *end;
    unsigned long id = strtoul(argv[2], &end, 10);
    if (*end || id >= PA_INVALID_INDEX || !*name || *name == '@') return 1;
    index_id = id;
    int fd = inotify_init1(IN_CLOEXEC | IN_NONBLOCK);
    if (fd < 0 || inotify_add_watch(fd, argv[3], IN_CREATE | IN_MOVED_TO |
            IN_DELETE_SELF | IN_MOVE_SELF) < 0 || chdir(argv[3]) ||
            access("locked", F_OK) == 0 || errno != ENOENT) return 1;
    pa_mainloop *mainloop = pa_mainloop_new();
    loop = pa_mainloop_get_api(mainloop);
    if (!loop->io_new(loop, fd, PA_IO_EVENT_INPUT, lock_event, NULL)) return 1;
    pa_context *context = pa_context_new(loop, "LumenStep Microphone Test");
    pa_context_set_state_callback(context, connected, NULL);
    if (pa_context_connect(context, NULL, PA_CONTEXT_NOAUTOSPAWN, NULL) < 0) return 1;
    pa_mainloop_run(mainloop, NULL);
    return 1;
}
