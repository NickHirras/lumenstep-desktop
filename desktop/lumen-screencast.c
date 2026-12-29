// SPDX-License-Identifier: GPL-2.0-or-later
// lumen-screencast --h264: capture an output or region and write H.264.
//
// The compositor copies each frame into a buffer that stays on the GPU. VA-API
// scales it to the stream's size and encodes it there, so no picture crosses the
// CPU. Where that is not possible (no shared GPU buffers, no hardware encoder, a
// virtual machine) the frame arrives in shared memory and libx264 encodes it.
//
// Three ways to write:
//   default           A frame is written when the screen changes, at most --fps
//                     a second, each behind a 20-byte header: "LSC1", flags
//                     (1 = key frame), three zero bytes, the size and the capture
//                     time in microseconds on CLOCK_MONOTONIC, both big-endian.
//                     A still screen costs nothing.
//   --constant-rate   Exactly --fps frames a second as raw Annex B, for a muxer
//                     that counts frames to tell the time.
//   --record          For a file: the screen's own pixels at a constant quality
//                     (--quality) and exactly --fps frames a second, each at
//                     the time the screen showed it, as a NUT stream that a
//                     muxer copies. See "Recording" below.
//
// Lines on standard input: "K" asks for a key frame, "B <bits per second>"
// changes the bitrate. When standard input is a pipe, its end is the end.
// --record reads nothing: a signal ends it, and it then finishes the stream.
#define _GNU_SOURCE
#include <errno.h>
#include <fcntl.h>
#include <limits.h>
#include <poll.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>
#include <time.h>
#include <unistd.h>

#include <drm_fourcc.h>
#include <gbm.h>
#include <xf86drm.h>

#include <libavcodec/avcodec.h>
#include <libavformat/avformat.h>
#include <libavfilter/avfilter.h>
#include <libavfilter/buffersink.h>
#include <libavfilter/buffersrc.h>
#include <libavutil/hwcontext.h>
#include <libavutil/hwcontext_drm.h>
#include <libavutil/opt.h>
#include <libavutil/pixdesc.h>

#include "lumen-screencopy.h"

#define RING 2                       // one buffer being filled, one holding the last frame
#define REFRESH_NS 250000000LL       // a still screen is encoded again this long after it stopped
#define MAX_REFRESHES 2              // ... this many times, so the last picture sharpens
#define MAX_CATCHUP_FRAMES 15
#define MAX_FAILED_FRAMES 20

// --record
#define RECORD_TICKS 1000                    // time base units in one frame's slot
#define RECORD_KEY_FRAMES 300                // a key frame at least this often, to seek to
#define RECORD_HOLD 800                      // thousandths of a slot a frame may be off its slot
#define RECORD_MAX_GAP_SECONDS 10            // a longer stall is left as one long frame
#define RECORD_PIPE_SIZE (1 << 20)           // room for frames while the muxer is busy
#define RECORD_MAX_SIZE 4096                 // what H.264 encoders take
#define RECORD_CRF 22                        // libx264's quality, where --quality does not say
#define RECORD_ICQ 20                        // h264_vaapi's, where the GPU aims at a quality itself
#define RECORD_QP 22                         // ... and where it only takes a fixed quantizer

struct gpu_buffer {
    struct gbm_bo *bo;
    int fd;
    struct wl_buffer *wl;
    AVDRMFrameDescriptor desc;
};

struct cast {
    struct capture_state *st;
    const struct cast_options *o;

    // GPU capture
    dev_t main_device;
    bool have_main_device;
    char render_node[64];
    int drm_fd;
    struct gbm_device *gbm;
    AVBufferRef *drm_device;
    AVBufferRef *drm_frames;
    struct gpu_buffer ring[RING];
    uint32_t ring_format, ring_width, ring_height;
    int ring_next;
    struct wl_buffer *created;
    bool create_done;
    bool gpu;

    // The frame being captured
    struct zwlr_screencopy_frame_v1 *frame;
    bool with_damage;
    bool offered_shm, offered_dmabuf;
    uint32_t shm_format, shm_width, shm_height, shm_stride;
    uint32_t dma_format, dma_width, dma_height;
    bool frame_on_gpu;

    // The last frame, kept to encode again
    bool have_last;
    bool last_on_gpu;
    int last_ring;

    // Scale and encode
    AVFilterGraph *graph;
    AVFilterContext *src, *sink;
    AVCodecContext *enc;
    AVFrame *filtered;
    AVPacket *pkt;
    bool open_gpu, open_flipped;
    int open_width, open_height;
    enum AVPixelFormat open_format;
    const char *encoder_name;
    const char *encoder_way;    // and how it was asked, for the log
    int bitrate;
    bool force_key;
    bool reopen;

    bool stdin_open, stdin_ends;
    char line[64];
    size_t line_len;

    // --record
    unsigned ring_generation;   // counts ring_free, to notice buffers that went away
    int crop_right, crop_bottom;
    AVFrame *newest;            // the screen's newest picture, converted, until it is written
    AVFrame *kept;              // the picture written last, to write again
    bool have_newest, have_kept;
    AVFormatContext *mux;
    bool mux_started;
    const char *mux_encoder;    // the encoder the stream's header describes
    int record_width, record_height;
    int64_t ready_ns;           // when the compositor finished the frame just captured
    int64_t t0_ns;              // that time for the first frame: slot 0
    int64_t epoch_ticks;        // slot 0 on the wall clock, in time base units
    int64_t last_slot;          // the slot written last, or -1
    int64_t next_request;
    bool whole_frame;           // ask for the next frame whether or not the screen changed
    int64_t frames, copies, dropped, late, stalls, encode_ns, slowest_ns;
};

void screencast_default_options(struct cast_options *o) {
    memset(o, 0, sizeof(*o));
    o->max_width = 1920;
    o->max_height = 1080;
    o->bitrate = 4000000;
}

bool screencast_parse_option(struct cast_options *o, int argc, char **argv, int *i) {
    const char *arg = argv[*i];
    const char *value = *i + 1 < argc ? argv[*i + 1] : NULL;
    if (strcmp(arg, "--h264") == 0) {
        o->h264 = true;
    } else if (strcmp(arg, "--pad") == 0) {
        o->pad = true;
    } else if (strcmp(arg, "--constant-rate") == 0) {
        o->constant_rate = true;
    } else if (strcmp(arg, "--software") == 0) {
        o->software = true;
    } else if (strcmp(arg, "--baseline") == 0) {
        o->baseline = true;
    } else if (strcmp(arg, "--record") == 0) {
        o->h264 = o->record = true;
    } else if (strcmp(arg, "--hardware") == 0) {
        o->hardware = true;
    } else if (strcmp(arg, "--quality") == 0 && value && atoi(value) >= 1 && atoi(value) <= 51) {
        o->quality = atoi(value);
        (*i)++;
    } else if (strcmp(arg, "--size") == 0 && value &&
               sscanf(value, "%dx%d", &o->max_width, &o->max_height) == 2 &&
               o->max_width >= 16 && o->max_height >= 16) {
        o->size_set = true;
        (*i)++;
    } else if (strcmp(arg, "--bitrate") == 0 && value && atoi(value) >= 100000) {
        o->bitrate = atoi(value);
        (*i)++;
    } else if (strcmp(arg, "--gop") == 0 && value && atoi(value) >= 0) {
        o->gop = atoi(value);
        (*i)++;
    } else {
        return false;
    }
    return true;
}

// --- Buffers that stay on the GPU ---

static void feedback_done(void *data, struct zwp_linux_dmabuf_feedback_v1 *fb) {
    (void)data; (void)fb;
}

static void feedback_format_table(void *data, struct zwp_linux_dmabuf_feedback_v1 *fb,
                                  int32_t fd, uint32_t size) {
    (void)data; (void)fb; (void)size;
    close(fd);
}

static void feedback_main_device(void *data, struct zwp_linux_dmabuf_feedback_v1 *fb,
                                 struct wl_array *device) {
    (void)fb;
    struct cast *c = data;
    if (device->size == sizeof(dev_t)) {
        memcpy(&c->main_device, device->data, sizeof(dev_t));
        c->have_main_device = true;
    }
}

static void feedback_tranche_done(void *data, struct zwp_linux_dmabuf_feedback_v1 *fb) {
    (void)data; (void)fb;
}

static void feedback_tranche_device(void *data, struct zwp_linux_dmabuf_feedback_v1 *fb,
                                    struct wl_array *device) {
    (void)data; (void)fb; (void)device;
}

static void feedback_tranche_formats(void *data, struct zwp_linux_dmabuf_feedback_v1 *fb,
                                     struct wl_array *indices) {
    (void)data; (void)fb; (void)indices;
}

static void feedback_tranche_flags(void *data, struct zwp_linux_dmabuf_feedback_v1 *fb,
                                   uint32_t flags) {
    (void)data; (void)fb; (void)flags;
}

static const struct zwp_linux_dmabuf_feedback_v1_listener feedback_listener = {
    .done = feedback_done,
    .format_table = feedback_format_table,
    .main_device = feedback_main_device,
    .tranche_done = feedback_tranche_done,
    .tranche_target_device = feedback_tranche_device,
    .tranche_formats = feedback_tranche_formats,
    .tranche_flags = feedback_tranche_flags,
};

static void gpu_close(struct cast *c);

// The compositor's own GPU is the one whose buffers it can fill without a copy.
static bool gpu_open(struct cast *c) {
    struct capture_state *st = c->st;
    if (c->o->software || !st->linux_dmabuf) return false;

    struct zwp_linux_dmabuf_feedback_v1 *fb =
        zwp_linux_dmabuf_v1_get_default_feedback(st->linux_dmabuf);
    zwp_linux_dmabuf_feedback_v1_add_listener(fb, &feedback_listener, c);
    wl_display_roundtrip(st->display);
    zwp_linux_dmabuf_feedback_v1_destroy(fb);
    if (!c->have_main_device) return false;

    drmDevice *device = NULL;
    if (drmGetDeviceFromDevId(c->main_device, 0, &device) != 0) return false;
    bool found = (device->available_nodes & (1 << DRM_NODE_RENDER)) != 0;
    if (found) {
        snprintf(c->render_node, sizeof(c->render_node), "%s", device->nodes[DRM_NODE_RENDER]);
    }
    drmFreeDevice(&device);
    if (!found) return false;

    c->drm_fd = open(c->render_node, O_RDWR | O_CLOEXEC);
    if (c->drm_fd < 0) return false;
    c->gbm = gbm_create_device(c->drm_fd);
    if (!c->gbm ||
        av_hwdevice_ctx_create(&c->drm_device, AV_HWDEVICE_TYPE_DRM, c->render_node, NULL, 0) < 0) {
        gpu_close(c);
        return false;
    }
    return true;
}

static void ring_free(struct cast *c) {
    for (int i = 0; i < RING; i++) {
        struct gpu_buffer *b = &c->ring[i];
        if (b->wl) wl_buffer_destroy(b->wl);
        if (b->fd >= 0) close(b->fd);
        if (b->bo) gbm_bo_destroy(b->bo);
        memset(b, 0, sizeof(*b));
        b->fd = -1;
    }
    av_buffer_unref(&c->drm_frames);
    c->ring_format = c->ring_width = c->ring_height = 0;
    c->ring_generation++;
    if (c->last_on_gpu) c->have_last = false;
}

static void gpu_close(struct cast *c) {
    ring_free(c);
    av_buffer_unref(&c->drm_device);
    if (c->gbm) gbm_device_destroy(c->gbm);
    c->gbm = NULL;
    if (c->drm_fd >= 0) close(c->drm_fd);
    c->drm_fd = -1;
    c->gpu = false;
}

static enum AVPixelFormat drm_pixel_format(uint32_t fourcc) {
    switch (fourcc) {
        case DRM_FORMAT_XRGB8888:
        case DRM_FORMAT_ARGB8888:
            return AV_PIX_FMT_BGR0;
        case DRM_FORMAT_XBGR8888:
        case DRM_FORMAT_ABGR8888:
            return AV_PIX_FMT_RGB0;
        default:
            return AV_PIX_FMT_NONE;
    }
}

static void params_created(void *data, struct zwp_linux_buffer_params_v1 *params,
                           struct wl_buffer *buffer) {
    (void)params;
    struct cast *c = data;
    c->created = buffer;
    c->create_done = true;
}

static void params_failed(void *data, struct zwp_linux_buffer_params_v1 *params) {
    (void)params;
    struct cast *c = data;
    c->created = NULL;
    c->create_done = true;
}

static const struct zwp_linux_buffer_params_v1_listener params_listener = {
    .created = params_created,
    .failed = params_failed,
};

static bool ring_ensure(struct cast *c, uint32_t fourcc, uint32_t width, uint32_t height) {
    if (c->ring_format == fourcc && c->ring_width == width && c->ring_height == height) {
        return true;
    }
    ring_free(c);
    enum AVPixelFormat sw_format = drm_pixel_format(fourcc);
    if (sw_format == AV_PIX_FMT_NONE) return false;

    for (int i = 0; i < RING; i++) {
        struct gpu_buffer *b = &c->ring[i];
        b->bo = gbm_bo_create(c->gbm, width, height, fourcc,
                              GBM_BO_USE_RENDERING | GBM_BO_USE_LINEAR);
        if (!b->bo) goto fail;
        b->fd = gbm_bo_get_fd(b->bo);
        if (b->fd < 0) goto fail;
        uint32_t stride = gbm_bo_get_stride(b->bo);
        uint64_t modifier = gbm_bo_get_modifier(b->bo);

        struct zwp_linux_buffer_params_v1 *params =
            zwp_linux_dmabuf_v1_create_params(c->st->linux_dmabuf);
        zwp_linux_buffer_params_v1_add_listener(params, &params_listener, c);
        zwp_linux_buffer_params_v1_add(params, b->fd, 0, 0, stride,
                                       (uint32_t)(modifier >> 32), (uint32_t)modifier);
        c->create_done = false;
        zwp_linux_buffer_params_v1_create(params, (int32_t)width, (int32_t)height, fourcc, 0);
        while (!c->create_done) {
            if (wl_display_dispatch(c->st->display) < 0) break;
        }
        zwp_linux_buffer_params_v1_destroy(params);
        if (!c->create_done || !c->created) goto fail;
        b->wl = c->created;

        off_t size = lseek(b->fd, 0, SEEK_END);
        b->desc.nb_objects = 1;
        b->desc.objects[0].fd = b->fd;
        b->desc.objects[0].size = size > 0 ? (size_t)size : (size_t)stride * height;
        b->desc.objects[0].format_modifier = modifier;
        b->desc.nb_layers = 1;
        b->desc.layers[0].format = fourcc;
        b->desc.layers[0].nb_planes = 1;
        b->desc.layers[0].planes[0].object_index = 0;
        b->desc.layers[0].planes[0].offset = 0;
        b->desc.layers[0].planes[0].pitch = stride;
    }

    c->drm_frames = av_hwframe_ctx_alloc(c->drm_device);
    if (!c->drm_frames) goto fail;
    AVHWFramesContext *frames = (AVHWFramesContext *)c->drm_frames->data;
    frames->format = AV_PIX_FMT_DRM_PRIME;
    frames->sw_format = sw_format;
    frames->width = (int)width;
    frames->height = (int)height;
    if (av_hwframe_ctx_init(c->drm_frames) < 0) goto fail;

    c->ring_format = fourcc;
    c->ring_width = width;
    c->ring_height = height;
    c->ring_next = 0;
    return true;

fail:
    ring_free(c);
    return false;
}

// --- Scale and encode ---

static bool write_packet(struct cast *c);

// Take what the encoder has ready. With `all`, take what it still holds back too.
static bool take_packets(struct cast *c, bool all) {
    if (!c->enc) return true;
    if (all && avcodec_send_frame(c->enc, NULL) < 0) return true;
    while (avcodec_receive_packet(c->enc, c->pkt) >= 0) {
        bool ok = write_packet(c);
        av_packet_unref(c->pkt);
        if (!ok) return false;
    }
    return true;
}

static void pipeline_close(struct cast *c) {
    // A recording keeps every frame: the encoder is emptied before it goes.
    if (c->o->record && c->mux_started) take_packets(c, true);
    if (c->o->record) {
        // The pictures belong to the filter that made them.
        av_frame_unref(c->newest);
        av_frame_unref(c->kept);
        c->have_newest = c->have_kept = false;
    }
    avcodec_free_context(&c->enc);
    avfilter_graph_free(&c->graph);
    c->src = c->sink = NULL;
}

static int even(double value) {
    int n = (int)(value + 0.5);
    n &= ~1;
    return n < 16 ? 16 : n;
}

// Open `codec` for what the filters give. `fixed` asks a GPU for one quantizer
// for every part of every frame of a recording.
static bool encoder_open(struct cast *c, const AVCodec *codec, bool gpu, bool fixed, AVRational time_base) {
    const struct cast_options *o = c->o;
    AVDictionary *opts = NULL;
    avcodec_free_context(&c->enc);
    c->enc = avcodec_alloc_context3(codec);
    if (!c->enc) return false;
    c->enc->width = av_buffersink_get_w(c->sink);
    c->enc->height = av_buffersink_get_h(c->sink);
    c->enc->pix_fmt = av_buffersink_get_format(c->sink);
    c->enc->time_base = time_base;
    c->enc->framerate = (AVRational){o->fps, 1};
    // B-frames wait for the frame after them, which a cast cannot afford. A
    // file keeps each encoder's own: they take a third off scrolling text and
    // more off moving pictures.
    if (!o->record) c->enc->max_b_frames = 0;
    c->enc->color_range = AVCOL_RANGE_MPEG;
    c->enc->colorspace = AVCOL_SPC_BT709;
    c->enc->color_primaries = AVCOL_PRI_BT709;
    c->enc->color_trc = AVCOL_TRC_BT709;
    if (o->record) {
        // One quality for the whole file, and its headers once, at the front.
        // On a screen that holds still the key frames are nearly all there is
        // to the file, so they are far apart: seeking decodes at most this many.
        c->enc->gop_size = RECORD_KEY_FRAMES;
        c->enc->flags |= AV_CODEC_FLAG_GLOBAL_HEADER;
    } else {
        c->enc->bit_rate = c->bitrate;
        c->enc->rc_max_rate = (int64_t)c->bitrate * 3 / 2;
        c->enc->rc_buffer_size = c->bitrate;
        c->enc->gop_size = o->gop > 0 ? o->gop : INT_MAX;
    }
    if (gpu) {
        AVBufferRef *frames = av_buffersink_get_hw_frames_ctx(c->sink);
        if (!frames) return false;
        c->enc->hw_frames_ctx = av_buffer_ref(frames);
        if (o->record && fixed) {
            av_dict_set(&opts, "rc_mode", "CQP", 0);
            av_dict_set_int(&opts, "qp", o->quality ? o->quality : RECORD_QP, 0);
        } else if (o->record) {
            av_dict_set(&opts, "rc_mode", "ICQ", 0);
            c->enc->global_quality = o->quality ? o->quality : RECORD_ICQ;
        } else {
            av_dict_set(&opts, "rc_mode", "VBR", 0);
        }
        av_dict_set(&opts, "async_depth", "1", 0);   // a frame leaves as soon as it is encoded
        av_dict_set(&opts, "profile", o->baseline ? "constrained_baseline" : "high", 0);
    } else if (o->record) {
        // No "zerolatency" here: a file can wait a few frames, and looking
        // ahead is what lets x264 spend its bits where the screen holds still.
        c->enc->thread_count = 4;
        av_dict_set(&opts, "preset", "veryfast", 0);
        av_dict_set_int(&opts, "crf", o->quality ? o->quality : RECORD_CRF, 0);
        av_dict_set(&opts, "profile", "high", 0);
        av_dict_set(&opts, "forced-idr", "1", 0);
    } else {
        c->enc->thread_count = 4;
        av_dict_set(&opts, "preset", "ultrafast", 0);
        av_dict_set(&opts, "tune", "zerolatency", 0);
        av_dict_set(&opts, "profile", "baseline", 0);
        av_dict_set(&opts, "forced-idr", "1", 0);
    }
    int rc = avcodec_open2(c->enc, codec, &opts);
    av_dict_free(&opts);
    if (rc < 0) avcodec_free_context(&c->enc);
    return rc >= 0;
}

static bool pipeline_open(struct cast *c, bool gpu, bool flipped, int width, int height,
                          enum AVPixelFormat format) {
    const struct cast_options *o = c->o;
    pipeline_close(c);

    const char *encoder_name = gpu ? "h264_vaapi" : "libx264";
    if (c->mux_started && strcmp(encoder_name, c->mux_encoder) != 0) {
        // The file's header already says which encoder's stream follows.
        return false;
    }

    double fit_w = (double)o->max_width / width;
    double fit_h = (double)o->max_height / height;
    double fit = fit_w < fit_h ? fit_w : fit_h;
    if (fit > 1.0) fit = 1.0;
    int out_w = even(width * fit);
    int out_h = even(height * fit);
    if (out_w > o->max_width) out_w = o->max_width & ~1;
    if (out_h > o->max_height) out_h = o->max_height & ~1;
    int crop_w = width, crop_h = height;
    if (o->record) {
        // A recording shows the screen's own pixels. H.264 wants even sizes, so
        // an odd last column or row is left out: scaling by one pixel would
        // resample every letter on the screen.
        if (fit >= 1.0) {
            out_w = width & ~1;
            out_h = height & ~1;
        }
        if (c->record_width) {      // the display changed: the file keeps its size
            out_w = c->record_width;
            out_h = c->record_height;
        }
        if ((width & ~1) == out_w && (height & ~1) == out_h) {
            crop_w = out_w;
            crop_h = out_h;
        }
        if (out_w < 16 || out_h < 16) return false;
    }
    c->crop_right = width - crop_w;
    c->crop_bottom = height - crop_h;

    char desc[512];
    char pad[128] = "";
    if (gpu && o->record) {
        // The frame's crop is honoured by VA-API's scaler, which here only
        // converts the colours.
        snprintf(desc, sizeof(desc),
                 "hwmap=mode=direct:derive_device=vaapi,"
                 "scale_vaapi=w=%d:h=%d:format=nv12:"
                 "out_color_matrix=bt709:out_range=limited",
                 out_w, out_h);
    } else if (gpu) {
        if (o->pad) {
            snprintf(pad, sizeof(pad), ",pad_vaapi=w=%d:h=%d:x=(ow-iw)/2:y=(oh-ih)/2",
                     o->max_width & ~1, o->max_height & ~1);
        }
        snprintf(desc, sizeof(desc),
                 "hwmap=mode=direct:derive_device=vaapi,"
                 "scale_vaapi=w=%d:h=%d:format=nv12:mode=fast:"
                 "out_color_matrix=bt709:out_range=limited%s",
                 out_w, out_h, pad);
    } else if (o->record) {
        char crop[64] = "";
        if (c->crop_right || c->crop_bottom) {
            snprintf(crop, sizeof(crop), "crop=%d:%d:0:0,", crop_w, crop_h);
        }
        snprintf(desc, sizeof(desc),
                 "%s%sscale=%d:%d:out_color_matrix=bt709:out_range=limited,format=yuv420p",
                 flipped ? "vflip," : "", crop, out_w, out_h);
    } else {
        if (o->pad) {
            snprintf(pad, sizeof(pad), ",pad=%d:%d:(ow-iw)/2:(oh-ih)/2",
                     o->max_width & ~1, o->max_height & ~1);
        }
        snprintf(desc, sizeof(desc),
                 "%sscale=%d:%d:flags=fast_bilinear:out_color_matrix=bt709:out_range=limited%s,"
                 "format=yuv420p",
                 flipped ? "vflip," : "", out_w, out_h, pad);
    }

    // A recording's time is counted in frame slots, so its frames fall on the
    // steps of a constant frame rate. Casting keeps microseconds.
    AVRational time_base = o->record ? (AVRational){1, o->fps * RECORD_TICKS}
                                     : (AVRational){1, 1000000};

    AVFilterInOut *inputs = NULL, *outputs = NULL;
    AVBufferSrcParameters *par = NULL;
    c->graph = avfilter_graph_alloc();
    if (!c->graph) goto fail;
    c->src = avfilter_graph_alloc_filter(c->graph, avfilter_get_by_name("buffer"), "in");
    par = av_buffersrc_parameters_alloc();
    if (!c->src || !par) goto fail;
    par->format = gpu ? AV_PIX_FMT_DRM_PRIME : format;
    par->width = width;
    par->height = height;
    par->time_base = time_base;
    par->hw_frames_ctx = gpu ? c->drm_frames : NULL;
    if (av_buffersrc_parameters_set(c->src, par) < 0 || avfilter_init_str(c->src, NULL) < 0) {
        goto fail;
    }
    if (avfilter_graph_create_filter(&c->sink, avfilter_get_by_name("buffersink"), "out",
                                     NULL, NULL, c->graph) < 0) {
        goto fail;
    }
    outputs = avfilter_inout_alloc();
    inputs = avfilter_inout_alloc();
    if (!outputs || !inputs) goto fail;
    outputs->name = av_strdup("in");
    outputs->filter_ctx = c->src;
    inputs->name = av_strdup("out");
    inputs->filter_ctx = c->sink;
    if (avfilter_graph_parse_ptr(c->graph, desc, &inputs, &outputs, NULL) < 0 ||
        avfilter_graph_config(c->graph, NULL) < 0) {
        goto fail;
    }

    c->encoder_name = encoder_name;
    const AVCodec *codec = avcodec_find_encoder_by_name(c->encoder_name);
    if (!codec) goto fail;
    // Intel's full driver can aim at a quality itself (ICQ), which gives
    // scrolling text the picture of a fixed quantizer in fewer bytes. Its
    // driver built from free parts and other cards only take the quantizer.
    bool aims = gpu && o->record && encoder_open(c, codec, gpu, false, time_base);
    if (!aims && !encoder_open(c, codec, gpu, true, time_base)) goto fail;
    c->encoder_way = !gpu || !o->record ? c->encoder_name
                     : aims ? "h264_vaapi (quality)" : "h264_vaapi (quantizer)";

    avfilter_inout_free(&inputs);
    avfilter_inout_free(&outputs);
    av_free(par);
    c->open_gpu = gpu;
    c->open_flipped = flipped;
    c->open_width = width;
    c->open_height = height;
    c->open_format = format;
    c->reopen = false;
    c->force_key = false;   // a new encoder starts with a key frame
    if (o->record && !c->record_width) {
        c->record_width = c->enc->width;
        c->record_height = c->enc->height;
    }
    return true;

fail:
    avfilter_inout_free(&inputs);
    avfilter_inout_free(&outputs);
    av_free(par);
    pipeline_close(c);
    return false;
}

// The recording's stream: NUT on standard output, which carries each frame's
// time and the encoder's headers to the program that writes the file.
static bool mux_start(struct cast *c) {
    if (avformat_alloc_output_context2(&c->mux, NULL, "nut", NULL) < 0 || !c->mux) return false;
    AVStream *stream = avformat_new_stream(c->mux, NULL);
    if (!stream || avcodec_parameters_from_context(stream->codecpar, c->enc) < 0) return false;
    stream->time_base = c->enc->time_base;
    stream->avg_frame_rate = c->enc->framerate;
    if (avio_open(&c->mux->pb, "pipe:1", AVIO_FLAG_WRITE) < 0) return false;
    c->mux->flush_packets = 1;      // each frame leaves when it is written
    if (avformat_write_header(c->mux, NULL) < 0) return false;
    c->mux_started = true;
    c->mux_encoder = c->encoder_name;
    return true;
}

static bool write_packet(struct cast *c) {
    if (c->o->record) {
        if (!c->mux_started && !mux_start(c)) return false;
        c->pkt->stream_index = 0;
        av_packet_rescale_ts(c->pkt, c->enc->time_base, c->mux->streams[0]->time_base);
        return av_write_frame(c->mux, c->pkt) >= 0 && c->mux->pb->error >= 0;
    }
    if (!c->o->constant_rate) {
        int64_t time_us = c->pkt->pts;
        uint8_t header[20] = {'L', 'S', 'C', '1', (c->pkt->flags & AV_PKT_FLAG_KEY) ? 1 : 0};
        uint32_t size = (uint32_t)c->pkt->size;
        for (int i = 0; i < 4; i++) header[8 + i] = (uint8_t)(size >> (24 - 8 * i));
        for (int i = 0; i < 8; i++) header[12 + i] = (uint8_t)((uint64_t)time_us >> (56 - 8 * i));
        if (!write_all(STDOUT_FILENO, header, sizeof(header))) return false;
    }
    return write_all(STDOUT_FILENO, c->pkt->data, (size_t)c->pkt->size);
}

static void release_nothing(void *opaque, uint8_t *data) {
    (void)opaque; (void)data;
}

enum { READER_GONE = -2, ENCODE_FAILED = -1, ENCODED = 0 };

// Give the encoder the picture in c->filtered and write what comes out.
static int send_filtered(struct cast *c) {
    c->filtered->pict_type = c->force_key ? AV_PICTURE_TYPE_I : AV_PICTURE_TYPE_NONE;
    c->force_key = false;
    int rc = avcodec_send_frame(c->enc, c->filtered);
    av_frame_unref(c->filtered);
    if (rc < 0) {
        c->reopen = true;
        return ENCODE_FAILED;
    }
    return take_packets(c, false) ? ENCODED : READER_GONE;
}

// Encode the frame in ring buffer `ring` (GPU) or in the shared-memory buffer.
// `pts` is in the encoder's time base.
static int encode(struct cast *c, bool gpu, int ring, uint32_t frame_flags, int64_t pts) {
    struct capture_state *st = c->st;
    int width = gpu ? (int)c->ring_width : (int)st->buf_width;
    int height = gpu ? (int)c->ring_height : (int)st->buf_height;
    enum AVPixelFormat format = AV_PIX_FMT_NONE;
    bool flipped = false;
    if (gpu) {
        format = drm_pixel_format(c->ring_format);
    } else {
        const char *name = ffmpeg_pixfmt(st->buf_format);
        format = name ? av_get_pix_fmt(name) : AV_PIX_FMT_NONE;
        flipped = (frame_flags & ZWLR_SCREENCOPY_FRAME_V1_FLAGS_Y_INVERT) != 0;
    }
    if (format == AV_PIX_FMT_NONE) return ENCODE_FAILED;

    if (!c->enc || c->reopen || c->open_gpu != gpu || c->open_flipped != flipped ||
        c->open_width != width || c->open_height != height || c->open_format != format) {
        if (!pipeline_open(c, gpu, flipped, width, height, format)) return ENCODE_FAILED;
    }

    AVFrame *frame = av_frame_alloc();
    if (!frame) return ENCODE_FAILED;
    frame->width = width;
    frame->height = height;
    frame->pts = pts;
    if (gpu) {
        frame->format = AV_PIX_FMT_DRM_PRIME;
        frame->data[0] = (uint8_t *)&c->ring[ring].desc;
        frame->buf[0] = av_buffer_create(frame->data[0], sizeof(AVDRMFrameDescriptor),
                                         release_nothing, NULL, AV_BUFFER_FLAG_READONLY);
        frame->hw_frames_ctx = av_buffer_ref(c->drm_frames);
        frame->crop_right = (size_t)c->crop_right;
        frame->crop_bottom = (size_t)c->crop_bottom;
    } else {
        frame->format = format;
        frame->data[0] = st->shm_data;
        frame->linesize[0] = (int)st->buf_stride;
        frame->buf[0] = av_buffer_create(frame->data[0], st->shm_size,
                                         release_nothing, NULL, AV_BUFFER_FLAG_READONLY);
    }
    int rc = frame->buf[0] ? av_buffersrc_add_frame(c->src, frame) : -1;
    av_frame_free(&frame);
    if (rc < 0) {
        c->reopen = true;
        return ENCODE_FAILED;
    }

    while (av_buffersink_get_frame(c->sink, c->filtered) >= 0) {
        if (c->o->record) {
            // The recording's clock writes it: see "Recording". A picture that
            // was still waiting has been overtaken.
            if (c->have_newest) c->dropped++;
            av_frame_unref(c->newest);
            av_frame_move_ref(c->newest, c->filtered);
            c->have_newest = true;
            continue;
        }
        rc = send_filtered(c);
        if (rc != ENCODED) return rc;
    }
    return ENCODED;
}

static int encode_last(struct cast *c, int64_t time_ns) {
    return encode(c, c->last_on_gpu, c->last_ring, c->st->frame_flags, time_ns / 1000);
}

// --- Capturing ---

static void start_copy(struct cast *c, struct zwlr_screencopy_frame_v1 *frame) {
    struct capture_state *st = c->st;
    struct wl_buffer *buffer = NULL;
    if (c->gpu && c->offered_dmabuf &&
        ring_ensure(c, c->dma_format, c->dma_width, c->dma_height)) {
        buffer = c->ring[c->ring_next].wl;
        c->frame_on_gpu = true;
    } else if (c->offered_shm &&
               ensure_shm_buffer(st, c->shm_format, c->shm_width, c->shm_height, c->shm_stride)) {
        buffer = st->buffer;
        c->frame_on_gpu = false;
    }
    if (!buffer) {
        st->frame_failed = true;
        st->frame_done = true;
        return;
    }
    if (c->with_damage) {
        zwlr_screencopy_frame_v1_copy_with_damage(frame, buffer);
    } else {
        zwlr_screencopy_frame_v1_copy(frame, buffer);
    }
}

static void cast_frame_buffer(void *data, struct zwlr_screencopy_frame_v1 *frame,
                              uint32_t format, uint32_t width, uint32_t height, uint32_t stride) {
    struct cast *c = data;
    c->offered_shm = true;
    c->shm_format = format;
    c->shm_width = width;
    c->shm_height = height;
    c->shm_stride = stride;
    if (wl_proxy_get_version((struct wl_proxy *)frame) < 3) start_copy(c, frame);
}

static void cast_frame_linux_dmabuf(void *data, struct zwlr_screencopy_frame_v1 *frame,
                                    uint32_t format, uint32_t width, uint32_t height) {
    (void)frame;
    struct cast *c = data;
    c->offered_dmabuf = true;
    c->dma_format = format;
    c->dma_width = width;
    c->dma_height = height;
}

static void cast_frame_buffer_done(void *data, struct zwlr_screencopy_frame_v1 *frame) {
    start_copy(data, frame);
}

static void cast_frame_flags(void *data, struct zwlr_screencopy_frame_v1 *frame, uint32_t flags) {
    (void)frame;
    struct cast *c = data;
    c->st->frame_flags = flags;
}

static void cast_frame_ready(void *data, struct zwlr_screencopy_frame_v1 *frame,
                             uint32_t tv_sec_hi, uint32_t tv_sec_lo, uint32_t tv_nsec) {
    (void)frame;
    struct cast *c = data;
    c->ready_ns = (int64_t)(((uint64_t)tv_sec_hi << 32) | tv_sec_lo) * 1000000000LL + tv_nsec;
    c->st->frame_done = true;
}

static void cast_frame_failed(void *data, struct zwlr_screencopy_frame_v1 *frame) {
    (void)frame;
    struct cast *c = data;
    c->st->frame_failed = true;
    c->st->frame_done = true;
}

static void cast_frame_damage(void *data, struct zwlr_screencopy_frame_v1 *frame,
                              uint32_t x, uint32_t y, uint32_t w, uint32_t h) {
    (void)data; (void)frame; (void)x; (void)y; (void)w; (void)h;
}

static const struct zwlr_screencopy_frame_v1_listener cast_frame_listener = {
    .buffer = cast_frame_buffer,
    .flags = cast_frame_flags,
    .ready = cast_frame_ready,
    .failed = cast_frame_failed,
    .damage = cast_frame_damage,
    .linux_dmabuf = cast_frame_linux_dmabuf,
    .buffer_done = cast_frame_buffer_done,
};

// Ask for the next frame. With `wait_for_change` the compositor answers when
// the screen next changes, so a still screen asks nothing of it.
static bool request_frame(struct cast *c, bool wait_for_change) {
    struct capture_state *st = c->st;
    const struct cast_options *o = c->o;
    st->frame_done = false;
    st->frame_failed = false;
    st->frame_flags = 0;
    c->offered_shm = c->offered_dmabuf = false;
    c->with_damage = wait_for_change &&
        wl_proxy_get_version((struct wl_proxy *)st->screencopy) >= 2;
    c->frame = o->has_region
        ? zwlr_screencopy_manager_v1_capture_output_region(
              st->screencopy, o->overlay_cursor, o->output, o->x, o->y, o->width, o->height)
        : zwlr_screencopy_manager_v1_capture_output(st->screencopy, o->overlay_cursor, o->output);
    if (!c->frame) return false;
    zwlr_screencopy_frame_v1_add_listener(c->frame, &cast_frame_listener, c);
    return true;
}

// Take the captured frame and encode it.
static int finish_frame(struct cast *c, int64_t time_ns) {
    struct capture_state *st = c->st;
    zwlr_screencopy_frame_v1_destroy(c->frame);
    c->frame = NULL;
    if (st->frame_failed) return ENCODE_FAILED;
    int ring = c->ring_next;
    int rc = encode(c, c->frame_on_gpu, ring, st->frame_flags, time_ns / 1000);
    if (rc == ENCODE_FAILED && c->frame_on_gpu) {
        // The GPU path is there but does not work here (no encoder on this GPU,
        // or it will not take the buffer). Use shared memory from now on.
        fprintf(stderr, "lumen-screencast: GPU encoding unavailable, using software\n");
        gpu_close(c);
    }
    if (rc != ENCODED) return rc;
    c->have_last = true;
    c->last_on_gpu = c->frame_on_gpu;
    c->last_ring = ring;
    if (c->frame_on_gpu) c->ring_next = (ring + 1) % RING;
    return ENCODED;
}

static void read_commands(struct cast *c) {
    char buf[64];
    ssize_t n = read(STDIN_FILENO, buf, sizeof(buf));
    if (n < 0 && (errno == EINTR || errno == EAGAIN)) return;
    if (n <= 0) {
        c->stdin_open = false;
        if (c->stdin_ends) g_stop = 1;
        return;
    }
    for (ssize_t i = 0; i < n; i++) {
        if (buf[i] != '\n') {
            if (c->line_len + 1 < sizeof(c->line)) c->line[c->line_len++] = buf[i];
            continue;
        }
        c->line[c->line_len] = '\0';
        c->line_len = 0;
        if (c->line[0] == 'K') {
            c->force_key = true;
        } else if (c->line[0] == 'B') {
            int bitrate = atoi(c->line + 1);
            if (bitrate >= 100000 && bitrate != c->bitrate) {
                c->bitrate = bitrate;
                c->reopen = true;
            }
        }
    }
}

// Wait for the compositor or a command, for at most `timeout_ns`.
static bool pump(struct cast *c, int64_t timeout_ns) {
    struct wl_display *display = c->st->display;
    while (wl_display_prepare_read(display) != 0) {
        if (wl_display_dispatch_pending(display) < 0) return false;
    }
    wl_display_flush(display);
    struct pollfd fds[2] = {
        { .fd = wl_display_get_fd(display), .events = POLLIN },
        { .fd = c->stdin_open ? STDIN_FILENO : -1, .events = POLLIN },
    };
    int timeout_ms = timeout_ns <= 0 ? 0 : (int)((timeout_ns + 999999) / 1000000);
    int ready = poll(fds, 2, timeout_ms);
    if (ready > 0 && (fds[0].revents & POLLIN)) {
        if (wl_display_read_events(display) < 0) return false;
    } else {
        wl_display_cancel_read(display);
        if (ready > 0 && (fds[0].revents & (POLLERR | POLLHUP))) return false;
    }
    if (wl_display_dispatch_pending(display) < 0) return false;
    if (ready > 0 && fds[1].revents) read_commands(c);
    return true;
}

static int64_t earliest(int64_t a, int64_t b) {
    return a < b ? a : b;
}

// Frames when the screen changes.
static int run_on_change(struct cast *c) {
    struct capture_state *st = c->st;
    int64_t interval = 1000000000LL / c->o->fps;
    int64_t next_request = monotonic_ns();
    int64_t last_written = 0;
    int refreshes = 0;
    int failures = 0;
    bool first = true;

    while (!g_stop) {
        int64_t now = monotonic_ns();
        if (!c->frame && now >= next_request) {
            if (!request_frame(c, !first)) return 1;
            next_request = now + interval;
        }
        int64_t wait = c->frame ? 1000000000LL : next_request - now;
        if (c->have_last) {
            if (c->force_key) wait = 0;
            else if (refreshes < MAX_REFRESHES) wait = earliest(wait, last_written + REFRESH_NS - now);
        }
        if (!pump(c, wait)) return 1;
        now = monotonic_ns();

        if (c->frame && st->frame_done) {
            int rc = finish_frame(c, now);
            if (rc == READER_GONE) return 0;
            if (rc == ENCODE_FAILED) {
                if (++failures > MAX_FAILED_FRAMES) {
                    fprintf(stderr, "lumen-screencast: frame capture failed\n");
                    return 1;
                }
                first = true;
                next_request = now + 50000000LL;
                continue;
            }
            failures = 0;
            first = false;
            last_written = now;
            refreshes = 0;
            if (next_request < now) next_request = now;
            continue;
        }
        if (c->have_last &&
            (c->force_key || (refreshes < MAX_REFRESHES && now - last_written >= REFRESH_NS))) {
            if (!c->force_key) refreshes++;
            if (encode_last(c, now) == READER_GONE) return 0;
            last_written = now;
        }
    }
    return 0;
}

// Exactly --fps frames a second: a frame the compositor was late with, or the
// encoder was slow on, is made up with a copy of the last one.
static int run_constant_rate(struct cast *c) {
    struct capture_state *st = c->st;
    int64_t interval = 1000000000LL / c->o->fps;
    int64_t start = monotonic_ns();
    int64_t written = 0;
    int failures = 0;

    while (!g_stop) {
        if (!request_frame(c, false)) return 1;
        while (!st->frame_done && !g_stop) {
            if (!pump(c, 1000000000LL)) return 1;
        }
        if (g_stop) break;
        int rc = finish_frame(c, start + written * interval);
        if (rc == READER_GONE) return 0;
        if (rc == ENCODE_FAILED) {
            if (++failures > MAX_FAILED_FRAMES) {
                fprintf(stderr, "lumen-screencast: frame capture failed\n");
                return 1;
            }
            if (!pump(c, 50000000LL)) return 1;
            continue;
        }
        failures = 0;
        written++;

        int64_t now = monotonic_ns();
        for (int extra = 0; extra < MAX_CATCHUP_FRAMES && now >= start + (written + 1) * interval;
             extra++) {
            if (encode_last(c, start + written * interval) == READER_GONE) return 0;
            written++;
            now = monotonic_ns();
        }
        if (now - (start + written * interval) > 1000000000LL) {
            start = now - written * interval;   // stalled for over a second: start counting again
        }
        while (!g_stop && (now = monotonic_ns()) < start + written * interval) {
            if (!pump(c, start + written * interval - now)) return 1;
        }
    }
    return 0;
}

// --- Recording ---
//
// A recording is watched later, at leisure, by someone reading the text on the
// screen, and it is cut, joined and uploaded by programs that count frames to
// tell the time. So it differs from a cast in what it holds to:
//
//   Rate.  The file has exactly --fps frames a second: time is cut into slots,
//          and every slot gets one frame. A slot in which the screen did not
//          change gets the picture before it again, which the compositor is
//          not asked for and which costs the encoder next to nothing.
//   Time.  A frame belongs to the slot of the moment the compositor finished it
//          (the screencopy "ready" time), not of the moment this program woke
//          up or got round to it. Slot 0 is placed on the wall clock, which is
//          the clock the sound is stamped with: the muxer lines the two up
//          (ffmpeg -isync).
//   Hold.  A display rarely runs at exactly --fps. Its frames keep to
//          consecutive slots while they are within most of a slot of them. So
//          the drift shows as one frame held twice, or one left out, each time
//          a whole slot has built up, and never as a run of them while the two
//          clocks pass each other.
//   Pace.  The compositor answers a request with the display's next frame
//          that changes something. So the request for the next frame is sent
//          just after the display frame before the one wanted, counted from
//          when this frame was finished: the one nearest to the next slot.
//          A 60 Hz display recorded at 30 gives every other frame it shows,
//          and at 60 every one, with the request sent before this frame is
//          encoded so that the encoder's time never costs a frame.
//   Stall. When this program or the whole computer stood still, the time it
//          was away is filled with the last picture, so that the file still
//          has its frames a second and what counts them still tells the time.
//          Only a stall of more than ten seconds is left as one long frame:
//          thousands of copies written at once would hold up what comes next.
//   End.   A signal ends it. The slots up to that moment are written, then
//          what the encoder still holds, then the stream's end.

static int64_t realtime_ns(void) {
    struct timespec ts;
    clock_gettime(CLOCK_REALTIME, &ts);
    return (int64_t)ts.tv_sec * 1000000000LL + ts.tv_nsec;
}

// The slot nearest to `time_ns`.
static int64_t slot_at(const struct cast *c, int64_t time_ns) {
    int64_t since = time_ns - c->t0_ns;
    if (since < 0) return 0;
    return (since * c->o->fps + 500000000LL) / 1000000000LL;
}

// When `slot` begins, on CLOCK_MONOTONIC.
static int64_t slot_time(const struct cast *c, int64_t slot) {
    return c->t0_ns + slot * 1000000000LL / c->o->fps;
}

// Until when a frame may still come that belongs in `slot`.
static int64_t slot_closes(const struct cast *c, int64_t slot) {
    return slot_time(c, slot) + 1000000000LL / c->o->fps * RECORD_HOLD / 1000;
}

// Write `slot`: the newest picture if it has not been written, or the last one again.
static int record_write(struct cast *c, int64_t slot, bool newest) {
    int64_t began = monotonic_ns();
    if (newest) {
        av_frame_unref(c->kept);
        av_frame_move_ref(c->kept, c->newest);
        c->have_newest = false;
        c->have_kept = true;
    }
    if (av_frame_ref(c->filtered, c->kept) < 0) return ENCODE_FAILED;
    c->filtered->pts = c->epoch_ticks + slot * RECORD_TICKS;
    int rc = send_filtered(c);
    if (rc != ENCODED) return rc;
    c->last_slot = slot;
    if (newest) {
        int64_t took = monotonic_ns() - began;
        c->frames++;
        c->encode_ns += took;
        if (took > c->slowest_ns) c->slowest_ns = took;
    } else {
        c->copies++;
    }
    return ENCODED;
}

// The slot of a frame finished at `when`: the next one while it is within
// most of a slot of it, and the nearest otherwise.
static int64_t record_slot(const struct cast *c, int64_t when) {
    if (c->last_slot < 0) return 0;
    int64_t next = c->last_slot + 1;
    int64_t at = (when - c->t0_ns) * c->o->fps / 1000000;   // thousandths of a slot
    return at > next * 1000 - RECORD_HOLD && at < next * 1000 + RECORD_HOLD ? next : slot_at(c, when);
}

// When to ask for the frame after the one finished at `when`, which goes in `slot`.
static int64_t record_next_request(const struct cast *c, int64_t when, int64_t slot, int64_t now) {
    if (c->o->refresh_mhz <= 0) {       // a display that does not say how fast it is
        return slot_time(c, slot) + 1000000000LL / c->o->fps * 6 / 10;
    }
    int64_t period = 1000000000000LL / c->o->refresh_mhz;
    int64_t frames = (slot_time(c, slot + 1) - when + period / 2) / period;
    return frames <= 1 ? now : when + (frames - 1) * period + period / 4;
}

// Write the picture that has just come in its slot.
static int record_place(struct cast *c, int64_t when) {
    int64_t next = c->last_slot + 1;
    int64_t slot = record_slot(c, when);
    // Its slot is written already: it waits for the next one to close, and is
    // left out if another frame comes first. That is a display faster than --fps.
    if (slot < next) return ENCODED;
    if (slot > next &&
        (slot - next > (int64_t)c->o->fps * RECORD_MAX_GAP_SECONDS || !c->have_kept)) {
        c->stalls++;        // nothing to fill the time with, or too much of it
        next = slot;
    }
    for (; next < slot; next++) {
        int rc = record_write(c, next, false);
        if (rc != ENCODED) return rc;
    }
    return record_write(c, slot, true);
}

// Take the captured frame, ask for the next one, and convert this one.
static int record_frame(struct cast *c, int64_t now) {
    struct capture_state *st = c->st;
    zwlr_screencopy_frame_v1_destroy(c->frame);
    c->frame = NULL;
    if (st->frame_failed) return ENCODE_FAILED;

    bool on_gpu = c->frame_on_gpu;
    int ring = c->ring_next;
    uint32_t frame_flags = st->frame_flags;

    // wlroots stamps "ready" with CLOCK_MONOTONIC. A compositor whose stamp is
    // on some other clock gets this program's own.
    int64_t when = c->ready_ns;
    if (when > now || now - when > 500000000LL) when = now;

    if (c->last_slot < 0) {
        // Slot 0 is this moment, here and on the wall clock.
        c->t0_ns = when;
        __int128 wall = (__int128)(realtime_ns() - (monotonic_ns() - when));
        c->epoch_ticks = (int64_t)(wall * c->o->fps * RECORD_TICKS / 1000000000LL);
    }
    int64_t slot = record_slot(c, when);
    if (slot <= c->last_slot) slot = c->last_slot + 1;
    c->whole_frame = false;
    c->next_request = record_next_request(c, when, slot, now);
    if (on_gpu) {
        // The other buffer of the ring is free while this one is converted.
        unsigned generation = c->ring_generation;
        c->ring_next = (ring + 1) % RING;
        if (now >= c->next_request) {
            if (!request_frame(c, true)) return ENCODE_FAILED;
            if (wl_display_roundtrip(st->display) < 0) return READER_GONE;
            wl_display_flush(st->display);
            // The display changed size and the ring was made again: this
            // frame's buffer is gone, and the next frame says what is there.
            if (generation != c->ring_generation) return ENCODED;
        }
    }

    int64_t began = monotonic_ns();
    int rc = encode(c, on_gpu, ring, frame_flags, 0);
    if (rc == ENCODE_FAILED && on_gpu && !c->mux_started && !c->o->hardware) {
        // Nothing is written yet, so the recording can still be made in software.
        fprintf(stderr, "lumen-screencast: GPU encoding unavailable, using software\n");
        if (c->frame) {
            zwlr_screencopy_frame_v1_destroy(c->frame);
            c->frame = NULL;
        }
        gpu_close(c);
    }
    if (rc != ENCODED) return rc;
    int64_t converted = monotonic_ns() - began;
    int64_t frames = c->frames;
    rc = record_place(c, when);
    if (c->frames > frames) {       // the time a frame takes counts its conversion too
        c->encode_ns += converted;
        if (converted > c->slowest_ns) c->slowest_ns = converted;
    }
    return rc;
}

static void record_finish(struct cast *c) {
    // The last picture stayed on the screen until now.
    int64_t last = c->last_slot < 0 ? -1 : slot_at(c, monotonic_ns());
    if (last - c->last_slot > (int64_t)c->o->fps * RECORD_MAX_GAP_SECONDS) last = c->last_slot + 1;
    while (c->last_slot < last && (c->have_newest || c->have_kept)) {
        if (record_write(c, c->last_slot + 1, c->have_newest) != ENCODED) break;
    }
    take_packets(c, true);
    if (c->mux_started) av_write_trailer(c->mux);
    fprintf(stderr,
            "lumen-screencast: recorded %lld frames and %lld copies with %s at %d a second "
            "(display %.3f Hz), %.1f ms a frame, %.1f ms at most, "
            "%lld left out, %lld late, %lld stalls\n",
            (long long)c->frames, (long long)c->copies,
            c->encoder_way ? c->encoder_way : "no encoder", c->o->fps,
            c->o->refresh_mhz / 1000.0,
            c->frames ? c->encode_ns / 1e6 / c->frames : 0.0, c->slowest_ns / 1e6,
            (long long)c->dropped, (long long)c->late, (long long)c->stalls);
}

static int run_record(struct cast *c) {
    struct capture_state *st = c->st;
    const struct cast_options *o = c->o;
    int failures = 0;
    int rc = 0;
    c->last_slot = -1;
    fcntl(STDOUT_FILENO, F_SETPIPE_SZ, RECORD_PIPE_SIZE);   // not a pipe, or not allowed: as it was

    while (!g_stop) {
        int64_t now = monotonic_ns();
        if (!c->frame && now >= c->next_request) {
            if (!request_frame(c, c->last_slot >= 0 && !c->whole_frame)) return 1;
        }
        bool have_picture = c->have_newest || c->have_kept;
        if (have_picture &&
            slot_at(c, now) - c->last_slot > (int64_t)o->fps * RECORD_MAX_GAP_SECONDS) {
            // See "Stall": too long to fill.
            c->last_slot = slot_at(c, now) - 2;
            c->stalls++;
        }
        int64_t closes = slot_closes(c, c->last_slot + 1);
        int64_t wait = c->frame ? 1000000000LL : c->next_request - now;
        if (have_picture) wait = earliest(wait, closes - now);
        if (!pump(c, wait)) {
            rc = 1;
            break;
        }
        now = monotonic_ns();

        int done = ENCODED;
        if (c->frame && st->frame_done) {
            done = record_frame(c, now);
        } else if (have_picture && now >= closes) {
            // No frame came for this slot. A picture that found its own slot
            // taken is written here, and otherwise the last one again.
            if (c->have_newest) c->late++;
            done = record_write(c, c->last_slot + 1, c->have_newest);
        } else {
            continue;
        }
        if (done == READER_GONE) return 0;
        if (done == ENCODE_FAILED) {
            if (++failures > MAX_FAILED_FRAMES) {
                fprintf(stderr, "lumen-screencast: frame capture failed\n");
                rc = 1;
                break;
            }
            // Start again from a whole frame, whether or not the screen changes.
            if (c->frame) zwlr_screencopy_frame_v1_destroy(c->frame);
            c->frame = NULL;
            c->whole_frame = true;
            c->next_request = now + 50000000LL;
            if (!pump(c, 50000000LL)) {
                rc = 1;
                break;
            }
            continue;
        }
        failures = 0;
    }
    record_finish(c);
    return rc;
}

static int probe(struct cast *c) {
    struct capture_state *st = c->st;
    for (int attempt = 0; attempt < 2; attempt++) {
        if (!request_frame(c, false)) return 1;
        while (!st->frame_done && !g_stop) {
            if (wl_display_dispatch(st->display) < 0) return 1;
        }
        if (g_stop) return 1;
        zwlr_screencopy_frame_v1_destroy(c->frame);
        c->frame = NULL;
        if (st->frame_failed) return 1;
        bool gpu = c->frame_on_gpu;
        int width = gpu ? (int)c->ring_width : (int)st->buf_width;
        int height = gpu ? (int)c->ring_height : (int)st->buf_height;
        const char *name = gpu ? NULL : ffmpeg_pixfmt(st->buf_format);
        enum AVPixelFormat format = gpu ? drm_pixel_format(c->ring_format)
                                        : (name ? av_get_pix_fmt(name) : AV_PIX_FMT_NONE);
        bool flipped = !gpu && (st->frame_flags & ZWLR_SCREENCOPY_FRAME_V1_FLAGS_Y_INVERT) != 0;
        if (format != AV_PIX_FMT_NONE && pipeline_open(c, gpu, flipped, width, height, format)) {
            printf("%d %d %s %s\n", c->enc->width, c->enc->height, c->encoder_name,
                   gpu ? c->render_node : "-");
            fflush(stdout);
            return 0;
        }
        if (!gpu || (c->o->record && c->o->hardware)) return 1;
        gpu_close(c);   // try once more in shared memory
    }
    return 1;
}

int run_screencast(struct capture_state *st, const struct cast_options *given) {
    struct cast_options options = *given;
    const struct cast_options *o = &options;
    if (o->record && !o->size_set) {
        options.max_width = options.max_height = RECORD_MAX_SIZE;
    }

    struct cast c;
    memset(&c, 0, sizeof(c));
    c.st = st;
    c.o = o;
    c.drm_fd = -1;
    c.bitrate = o->bitrate;
    for (int i = 0; i < RING; i++) c.ring[i].fd = -1;

    av_log_set_level(AV_LOG_ERROR);
    c.filtered = av_frame_alloc();
    c.newest = av_frame_alloc();
    c.kept = av_frame_alloc();
    c.pkt = av_packet_alloc();
    if (!c.filtered || !c.newest || !c.kept || !c.pkt) return 1;
    c.gpu = gpu_open(&c);
    if (o->record && o->hardware && !c.gpu) {
        fprintf(stderr, "lumen-screencast: no GPU to encode on\n");
        return 1;
    }

    struct stat in;
    c.stdin_open = !o->probe_only && !o->record && fstat(STDIN_FILENO, &in) == 0;
    c.stdin_ends = c.stdin_open && S_ISFIFO(in.st_mode);
    if (c.stdin_open) {
        int flags = fcntl(STDIN_FILENO, F_GETFL);
        if (flags >= 0) fcntl(STDIN_FILENO, F_SETFL, flags | O_NONBLOCK);
    }

    int rc = o->probe_only ? probe(&c)
           : o->record ? run_record(&c)
           : o->constant_rate ? run_constant_rate(&c)
           : run_on_change(&c);

    if (c.frame) zwlr_screencopy_frame_v1_destroy(c.frame);
    pipeline_close(&c);
    if (c.mux) {
        if (c.mux->pb) avio_closep(&c.mux->pb);
        avformat_free_context(c.mux);
    }
    gpu_close(&c);
    av_frame_free(&c.filtered);
    av_frame_free(&c.newest);
    av_frame_free(&c.kept);
    av_packet_free(&c.pkt);
    return rc;
}
