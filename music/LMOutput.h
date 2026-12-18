// SPDX-License-Identifier: GPL-2.0-or-later
// Accessed only under the engine lock. No blocking server calls.
#pragma once
#include <pulse/pulseaudio.h>

typedef struct {
    pa_mainloop *loop;
    pa_context *context;
    pa_stream *stream;
    pa_sample_spec format;
    char sink[512], port[512], label[256];
    uint32_t index;
    BOOL failed, resolving, draining, drained;
    double deadline;
} LMOutput;

static void closeOutput(LMOutput *o, BOOL forget) {
    if (o->stream) {
        pa_stream_disconnect(o->stream);
        pa_stream_unref(o->stream);
        o->stream = NULL;
    }
    if (o->context) {
        pa_context_disconnect(o->context);
        pa_context_unref(o->context);
        o->context = NULL;
    }
    if (o->loop) pa_mainloop_free(o->loop);
    o->loop = NULL;
    o->failed = o->resolving = o->draining = o->drained = NO;
    if (forget) o->sink[0] = 0;
}

static void sinkInfo(pa_context *context, const pa_sink_info *info, int end, void *data) {
    LMOutput *o = data;
    if (end || !info) {
        if (end < 0 || !o->stream) o->failed = YES;
        return;
    }
    const char *port = info->active_port ? info->active_port->name : "";
    if ((info->active_port && info->active_port->available == PA_PORT_AVAILABLE_NO) ||
        (o->sink[0] && (strcmp(o->sink,info->name) || info->index != o->index ||
                        strcmp(o->port,port)))) {
        o->failed = YES;
        return;
    }
    if (o->stream || o->failed) return;
    o->index = info->index;
    snprintf(o->sink,sizeof(o->sink),"%s",info->name);
    snprintf(o->port,sizeof(o->port),"%s",port);
    snprintf(o->label,sizeof(o->label),"%s",info->active_port ?
             info->active_port->description : info->description);
    pa_proplist *props = pa_proplist_new();
    pa_proplist_sets(props,"node.dont-reconnect","true");
    pa_proplist_sets(props,"node.dont-move","true");
    o->stream = pa_stream_new_with_proplist(context,"Listen",&o->format,NULL,props);
    pa_proplist_free(props);
    pa_buffer_attr buffer = {UINT32_MAX,pa_usec_to_bytes(80000,&o->format),
                             UINT32_MAX,UINT32_MAX,UINT32_MAX};
    // Ask the server to prohibit migration BEFORE writing any samples.
    if (!o->stream || pa_stream_connect_playback(o->stream,o->sink,&buffer,
            PA_STREAM_DONT_MOVE | PA_STREAM_ADJUST_LATENCY,NULL,NULL) < 0) o->failed = YES;
}

static void watchSink(pa_context *context, pa_subscription_event_type_t event,
                      uint32_t index, void *data) {
    LMOutput *o = data;
    if (!o->sink[0] || index != o->index) return;
    if ((event & PA_SUBSCRIPTION_EVENT_TYPE_MASK) == PA_SUBSCRIPTION_EVENT_REMOVE) {
        o->failed = YES;
        return;
    }
    pa_operation *op = pa_context_get_sink_info_by_index(context,index,sinkInfo,o);
    if (op) pa_operation_unref(op);
    else o->failed = YES;
}

static void outputDrained(pa_stream *stream, int ok, void *data) {
    LMOutput *o = data;
    o->drained = YES;
    if (!ok) o->failed = YES;
}

static double outputClock(void) {
    struct timespec ts;
    clock_gettime(CLOCK_MONOTONIC,&ts);
    return ts.tv_sec + ts.tv_nsec/1e9;
}

// Keep the original physical route across automatic advances. A new explicit
// Play after Pause or a disconnect resolves the then-current default again.
static int writableFrames(LMOutput *o, int rate, int channels) {
    if (!o->loop) {
        if (channels > PA_CHANNELS_MAX) return -1;
        o->format = (pa_sample_spec){ PA_SAMPLE_S16NE, rate, channels };
        o->loop = pa_mainloop_new();
        if (!o->loop) return -1;
        o->context = pa_context_new(pa_mainloop_get_api(o->loop),"Lumen Listen");
        if (!o->context || pa_context_connect(o->context,NULL,PA_CONTEXT_NOAUTOSPAWN,NULL)<0) return -1;
        o->deadline = outputClock()+5;
    }
    for (int i=0; i<32; ++i) {
        int n = pa_mainloop_iterate(o->loop,0,NULL);
        if (n<0 || o->failed) return -1;
        if (!n) break;
    }
    pa_context_state_t state = pa_context_get_state(o->context);
    if (!PA_CONTEXT_IS_GOOD(state)) return -1;
    if (state == PA_CONTEXT_READY && !o->resolving) {
        o->resolving = YES;
        pa_context_set_subscribe_callback(o->context,watchSink,o);
        pa_operation *op = pa_context_subscribe(o->context,PA_SUBSCRIPTION_MASK_SINK,NULL,NULL);
        if (!op) return -1;
        pa_operation_unref(op);
        op = pa_context_get_sink_info_by_name(o->context,o->sink[0]?o->sink:NULL,sinkInfo,o);
        if (!op) return -1;
        pa_operation_unref(op);
    }
    if (o->stream && !PA_STREAM_IS_GOOD(pa_stream_get_state(o->stream))) return -1;
    if (o->stream && pa_stream_get_state(o->stream)==PA_STREAM_READY) {
        if (pa_stream_get_device_index(o->stream)!=o->index ||
            strcmp(pa_stream_get_device_name(o->stream),o->sink)) return -1;
        size_t bytes = pa_stream_writable_size(o->stream);
        if (bytes==(size_t)-1) return -1;
        if (bytes && !o->draining) {
            o->deadline = outputClock()+5;
            return bytes/pa_frame_size(&o->format);
        }
    }
    return outputClock()>o->deadline ? -1 : 0;
}
