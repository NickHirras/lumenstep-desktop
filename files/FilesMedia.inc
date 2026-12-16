// SPDX-License-Identifier: GPL-2.0-or-later
// GStreamer-backed video/audio playback engine and async Inspector media prober for Lumen Files.

#include <gst/gst.h>
#include <gst/app/gstappsink.h>
#include <gst/video/video.h>
#include <pthread.h>
#include <math.h>
#include <stdint.h>
#include <string.h>
#include <unistd.h>

#include <time.h>

static double lumenMediaMonotonicSeconds(void)
{
    struct timespec ts;
    if (clock_gettime(CLOCK_MONOTONIC, &ts) == 0) {
        return (double)ts.tv_sec + (double)ts.tv_nsec * 1e-9;
    }
    return 0.0;
}

static pthread_mutex_t gLumenGstInitLock = PTHREAD_MUTEX_INITIALIZER;
static BOOL gLumenGstInitialized = NO;
static BOOL gLumenGstAvailable = NO;

static BOOL lumenEnsureGStreamer(void)
{
    pthread_mutex_lock(&gLumenGstInitLock);
    if (!gLumenGstInitialized) {
        gLumenGstInitialized = YES;
        GError *err = NULL;
        gLumenGstAvailable = gst_init_check(NULL, NULL, &err) ? YES : NO;
        if (err) {
            NSLog(@"FilesMedia: gst_init_check failed: %s", err->message);
            g_error_free(err);
        }
    }
    BOOL ok = gLumenGstAvailable;
    pthread_mutex_unlock(&gLumenGstInitLock);
    return ok;
}

static BOOL lumenHasPulseSocket(void)
{
    const char *ps = getenv("PULSE_SERVER");
    if (ps && ps[0]) return YES;
    const char *xdg = getenv("XDG_RUNTIME_DIR");
    if (xdg && xdg[0] == '/') {
        char buf[512];
        snprintf(buf, sizeof(buf), "%s/pulse/native", xdg);
        if (access(buf, R_OK | W_OK) == 0) return YES;
    }
    return NO;
}

static GstElement *lumenProbeAudioSinkElement(const char *factoryName)
{
    GstElement *el = gst_element_factory_make(factoryName, NULL);
    if (!el) return NULL;
    GstStateChangeReturn ret = gst_element_set_state(el, GST_STATE_READY);
    if (ret == GST_STATE_CHANGE_FAILURE) {
        gst_element_set_state(el, GST_STATE_NULL);
        gst_object_unref(el);
        return NULL;
    }
    gst_element_set_state(el, GST_STATE_NULL);
    return el;
}

static GstElement *lumenCreateAudioBin(BOOL withLevel, BOOL *outNullFallback)
{
    if (outNullFallback) *outNullFallback = NO;

    GstElement *sink = NULL;
    const char *forced = getenv("LUMEN_FILES_AUDIO_SINK");
    if (forced && (strcmp(forced, "null") == 0 || strcmp(forced, "fakesink") == 0)) {
        sink = gst_element_factory_make("fakesink", "ql-audio-sink");
        if (sink) g_object_set(sink, "sync", TRUE, NULL);
        if (outNullFallback) *outNullFallback = YES;
    } else if ((getenv("LUMEN_FILES_TEST") || getenv("LUMEN_SESSION_TEST")) && !lumenHasPulseSocket()) {
        sink = gst_element_factory_make("fakesink", "ql-audio-sink");
        if (sink) g_object_set(sink, "sync", TRUE, NULL);
        if (outNullFallback) *outNullFallback = YES;
    } else {
        if (lumenHasPulseSocket()) {
            sink = lumenProbeAudioSinkElement("pulsesink");
        }
        if (!sink) {
            sink = lumenProbeAudioSinkElement("alsasink");
        }
        if (!sink) {
            sink = gst_element_factory_make("fakesink", "ql-audio-sink");
            if (sink) g_object_set(sink, "sync", TRUE, NULL);
            if (outNullFallback) *outNullFallback = YES;
        }
    }
    if (!sink) return NULL;

    GstElement *bin = gst_bin_new("ql-audio-bin");
    GstElement *conv = gst_element_factory_make("audioconvert", NULL);
    GstElement *resamp = gst_element_factory_make("audioresample", NULL);
    GstElement *level = withLevel ? gst_element_factory_make("level", "ql-level") : NULL;
    if (!bin || !conv || !resamp) {
        if (bin) gst_object_unref(bin);
        if (conv) gst_object_unref(conv);
        if (resamp) gst_object_unref(resamp);
        if (level) gst_object_unref(level);
        return sink;
    }

    if (level) {
        g_object_set(level,
                     "interval", (guint64)(50 * GST_MSECOND),
                     "post-messages", TRUE,
                     NULL);
        gst_bin_add_many(GST_BIN(bin), conv, resamp, level, sink, NULL);
        if (!gst_element_link_many(conv, resamp, level, sink, NULL)) {
            gst_object_unref(bin);
            return NULL;
        }
    } else {
        gst_bin_add_many(GST_BIN(bin), conv, resamp, sink, NULL);
        if (!gst_element_link_many(conv, resamp, sink, NULL)) {
            gst_object_unref(bin);
            return NULL;
        }
    }

    GstPad *pad = gst_element_get_static_pad(conv, "sink");
    gst_element_add_pad(bin, gst_ghost_pad_new("sink", pad));
    gst_object_unref(pad);
    return bin;
}

typedef struct {
    pthread_mutex_t lock;
    BOOL active;
    unsigned char *rgb;
    size_t capacity;
    int width;
    int height;
    int nativeWidth;
    int nativeHeight;
    int maxWidth;
    int maxHeight;
    BOOL scaleTargetSet;
    GstElement *scaleCapsFilter;
    uint64_t seq;
    uint64_t framesReceived;
    BOOL dirty;
} LumenMediaFrameBuffer;

static GstPadProbeReturn lumenVideoScaleCapsProbe(GstPad *pad, GstPadProbeInfo *info, gpointer userData)
{
    (void)pad;
    LumenMediaFrameBuffer *fb = (LumenMediaFrameBuffer *)userData;
    GstEvent *ev = GST_PAD_PROBE_INFO_EVENT(info);
    if (!fb || !ev || GST_EVENT_TYPE(ev) != GST_EVENT_CAPS) return GST_PAD_PROBE_OK;

    GstCaps *caps = NULL;
    gst_event_parse_caps(ev, &caps);
    if (!caps) return GST_PAD_PROBE_OK;

    GstVideoInfo vinfo;
    if (!gst_video_info_from_caps(&vinfo, caps)) return GST_PAD_PROBE_OK;
    int w = GST_VIDEO_INFO_WIDTH(&vinfo);
    int h = GST_VIDEO_INFO_HEIGHT(&vinfo);
    if (w <= 0 || h <= 0 || w > 8192 || h > 8192) return GST_PAD_PROBE_OK;

    int maxW = 0, maxH = 0;
    BOOL shouldConfigure = NO;
    GstElement *capsf = NULL;
    pthread_mutex_lock(&fb->lock);
    if (fb->active) {
        if (fb->nativeWidth == 0) {
            fb->nativeWidth = w;
            fb->nativeHeight = h;
        }
        if (!fb->scaleTargetSet && fb->scaleCapsFilter) {
            fb->scaleTargetSet = YES;
            shouldConfigure = YES;
            maxW = fb->maxWidth;
            maxH = fb->maxHeight;
            capsf = (GstElement *)gst_object_ref(fb->scaleCapsFilter);
        }
    }
    pthread_mutex_unlock(&fb->lock);

    if (shouldConfigure && capsf) {
        GstCaps *target = NULL;
        if (maxW > 0 && maxH > 0 && (w > maxW || h > maxH)) {
            double s = fmin((double)maxW / (double)w, (double)maxH / (double)h);
            int tw = (int)lrint((double)w * s);
            int th = (int)lrint((double)h * s);
            if (tw > maxW) tw = maxW;
            if (th > maxH) th = maxH;
            tw = (tw >= 2) ? (tw & ~1) : 2;
            th = (th >= 2) ? (th & ~1) : 2;
            target = gst_caps_new_simple("video/x-raw",
                                         "width", G_TYPE_INT, tw,
                                         "height", G_TYPE_INT, th,
                                         NULL);
        } else {
            target = gst_caps_from_string("video/x-raw");
        }
        if (target) {
            g_object_set(capsf, "caps", target, NULL);
            gst_caps_unref(target);
        }
        gst_object_unref(capsf);
    }
    return GST_PAD_PROBE_OK;
}

static void lumenFrameBufferCaptureSample(LumenMediaFrameBuffer *fb, GstSample *sample)
{
    if (!fb || !sample) return;
    GstCaps *caps = gst_sample_get_caps(sample);
    GstBuffer *buf = gst_sample_get_buffer(sample);
    if (!caps || !buf) return;

    GstVideoInfo vinfo;
    if (!gst_video_info_from_caps(&vinfo, caps)) return;
    int w = GST_VIDEO_INFO_WIDTH(&vinfo);
    int h = GST_VIDEO_INFO_HEIGHT(&vinfo);
    if (w <= 0 || h <= 0 || w > 8192 || h > 8192) return;

    GstVideoFrame vframe;
    if (!gst_video_frame_map(&vframe, &vinfo, buf, GST_MAP_READ)) return;

    const unsigned char *src = (const unsigned char *)GST_VIDEO_FRAME_PLANE_DATA(&vframe, 0);
    int stride = GST_VIDEO_FRAME_COMP_STRIDE(&vframe, 0);
    size_t rowBytes = (size_t)w * 3;
    size_t needed = rowBytes * (size_t)h;

    pthread_mutex_lock(&fb->lock);
    if (fb->active && src && stride >= (int)rowBytes) {
        if (needed > fb->capacity) {
            unsigned char *grown = (unsigned char *)realloc(fb->rgb, needed);
            if (grown) {
                fb->rgb = grown;
                fb->capacity = needed;
            }
        }
        if (fb->rgb && fb->capacity >= needed) {
            if (stride == (int)rowBytes) {
                memcpy(fb->rgb, src, needed);
            } else {
                for (int y = 0; y < h; y++) {
                    memcpy(fb->rgb + (size_t)y * rowBytes, src + (size_t)y * (size_t)stride, rowBytes);
                }
            }
            fb->width = w;
            fb->height = h;
            fb->seq++;
            fb->framesReceived++;
            fb->dirty = YES;
        }
    }
    pthread_mutex_unlock(&fb->lock);
    gst_video_frame_unmap(&vframe);
}

static GstFlowReturn lumenAppSinkNewPreroll(GstAppSink *sink, gpointer userData)
{
    GstSample *sample = gst_app_sink_try_pull_preroll(sink, 0);
    if (sample) {
        lumenFrameBufferCaptureSample((LumenMediaFrameBuffer *)userData, sample);
        gst_sample_unref(sample);
    }
    return GST_FLOW_OK;
}

static GstFlowReturn lumenAppSinkNewSample(GstAppSink *sink, gpointer userData)
{
    GstSample *sample = gst_app_sink_try_pull_sample(sink, 0);
    if (sample) {
        lumenFrameBufferCaptureSample((LumenMediaFrameBuffer *)userData, sample);
        gst_sample_unref(sample);
    }
    return GST_FLOW_OK;
}

static GstElement *lumenCreateVideoBin(LumenMediaFrameBuffer *fb, int maxW, int maxH, GstAppSink **outAppSink)
{
    if (outAppSink) *outAppSink = NULL;
    GstElement *bin = gst_bin_new("ql-video-bin");
    GstElement *scale = gst_element_factory_make("videoscale", NULL);
    GstElement *scaleCapsf = gst_element_factory_make("capsfilter", NULL);
    GstElement *conv = gst_element_factory_make("videoconvert", NULL);
    GstElement *rgbCapsf = gst_element_factory_make("capsfilter", NULL);
    GstElement *appsink = gst_element_factory_make("appsink", "ql-appsink");
    if (!bin || !scale || !scaleCapsf || !conv || !rgbCapsf || !appsink) {
        if (bin) gst_object_unref(bin);
        if (scale) gst_object_unref(scale);
        if (scaleCapsf) gst_object_unref(scaleCapsf);
        if (conv) gst_object_unref(conv);
        if (rgbCapsf) gst_object_unref(rgbCapsf);
        if (appsink) gst_object_unref(appsink);
        return NULL;
    }

    GstCaps *rawCaps = gst_caps_from_string("video/x-raw");
    g_object_set(scaleCapsf, "caps", rawCaps, NULL);
    gst_caps_unref(rawCaps);

    GstCaps *rgbCaps = gst_caps_from_string("video/x-raw,format=RGB");
    g_object_set(rgbCapsf, "caps", rgbCaps, NULL);
    gst_caps_unref(rgbCaps);

    g_object_set(appsink,
                 "emit-signals", FALSE,
                 "max-buffers", (guint)1,
                 "drop", TRUE,
                 "sync", TRUE,
                 "qos", TRUE,
                 "enable-last-sample", FALSE,
                 NULL);

    if (fb) {
        pthread_mutex_lock(&fb->lock);
        fb->maxWidth = maxW;
        fb->maxHeight = maxH;
        fb->scaleCapsFilter = scaleCapsf;
        pthread_mutex_unlock(&fb->lock);
    }

    GstAppSinkCallbacks cbs;
    memset(&cbs, 0, sizeof(cbs));
    cbs.new_preroll = lumenAppSinkNewPreroll;
    cbs.new_sample = lumenAppSinkNewSample;
    gst_app_sink_set_callbacks(GST_APP_SINK(appsink), &cbs, fb, NULL);

    gst_bin_add_many(GST_BIN(bin), scale, scaleCapsf, conv, rgbCapsf, appsink, NULL);
    if (!gst_element_link_many(scale, scaleCapsf, conv, rgbCapsf, appsink, NULL)) {
        if (fb) {
            pthread_mutex_lock(&fb->lock);
            fb->scaleCapsFilter = NULL;
            pthread_mutex_unlock(&fb->lock);
        }
        gst_object_unref(bin);
        return NULL;
    }

    GstPad *pad = gst_element_get_static_pad(scale, "sink");
    gst_pad_add_probe(pad, GST_PAD_PROBE_TYPE_EVENT_DOWNSTREAM, lumenVideoScaleCapsProbe, fb, NULL);
    gst_element_add_pad(bin, gst_ghost_pad_new("sink", pad));
    gst_object_unref(pad);

    if (outAppSink) {
        *outAppSink = GST_APP_SINK(gst_object_ref(appsink));
    }
    return bin;
}

static NSBitmapImageRep *lumenBitmapRepFromRGBCopy(const unsigned char *rgb, int width, int height)
{
    if (!rgb || width <= 0 || height <= 0) return nil;
    size_t rowBytes = (size_t)width * 3;
    NSBitmapImageRep *rep = [[[NSBitmapImageRep alloc]
        initWithBitmapDataPlanes:NULL
                      pixelsWide:width
                      pixelsHigh:height
                   bitsPerSample:8
                 samplesPerPixel:3
                        hasAlpha:NO
                        isPlanar:NO
                  colorSpaceName:NSCalibratedRGBColorSpace
                     bytesPerRow:(NSInteger)rowBytes
                    bitsPerPixel:24] autorelease];
    if (!rep) return nil;
    unsigned char *dst = [rep bitmapData];
    if (!dst) return nil;
    memcpy(dst, rgb, rowBytes * (size_t)height);
    return rep;
}

static NSImage *lumenImageFromRGBCopy(const unsigned char *rgb, int width, int height)
{
    NSBitmapImageRep *rep = lumenBitmapRepFromRGBCopy(rgb, width, height);
    if (!rep) return nil;
    NSImage *img = [[[NSImage alloc] initWithSize:NSMakeSize(width, height)] autorelease];
    [img setCacheMode:NSImageCacheNever];
    [img addRepresentation:rep];
    return img;
}

static NSData *lumenExtractCoverArtData(const GstTagList *tags)
{
    if (!tags) return nil;
    const gchar *tagNames[] = { GST_TAG_IMAGE, GST_TAG_PREVIEW_IMAGE, NULL };
    for (int t = 0; tagNames[t]; t++) {
        guint count = gst_tag_list_get_tag_size(tags, tagNames[t]);
        for (guint i = 0; i < count; i++) {
            GstSample *sample = NULL;
            if (gst_tag_list_get_sample_index(tags, tagNames[t], i, &sample) && sample) {
                GstBuffer *buf = gst_sample_get_buffer(sample);
                if (buf) {
                    GstMapInfo map;
                    if (gst_buffer_map(buf, &map, GST_MAP_READ)) {
                        NSData *data = (map.size > 0 && map.size < 16 * 1024 * 1024)
                            ? [NSData dataWithBytes:map.data length:map.size] : nil;
                        gst_buffer_unmap(buf, &map);
                        gst_sample_unref(sample);
                        if (data) return data;
                        continue;
                    }
                }
                gst_sample_unref(sample);
            }
        }
    }
    return nil;
}

#define LUMEN_VIZ_BARS 16

@interface LumenMediaPlayer : NSObject
{
@public
    GstElement *playbin;
    GstBus *bus;
    GstAppSink *appSink;
    LumenMediaFrameBuffer *frameBuf;

    NSString *filePath;
    BOOL isVideo;
    BOOL playing;
    BOOL ended;
    BOOL hasError;
    BOOL nullAudioFallback;
    NSString *errorMessage;

    double position;
    double duration;
    BOOL durationDirty;
    double lastPosQueryTs;
    double volume;
    BOOL muted;

    int videoWidth;
    int videoHeight;
    uint64_t framesRendered;
    NSBitmapImageRep *currentFrame;
    NSImage *coverArt;

    NSString *tagTitle;
    NSString *tagArtist;
    NSString *tagAlbum;
    NSString *videoCodec;
    NSString *audioCodec;
    unsigned int audioBitrate;

    float levelRms;
    float vizBars[LUMEN_VIZ_BARS];
    float vizPhase;
}
- (BOOL)openFile:(NSString *)path isVideo:(BOOL)videoFlag autoPlay:(BOOL)autoPlay;
- (void)stop;
- (void)play;
- (void)pause;
- (void)togglePlayPause;
- (void)seekToSeconds:(double)seconds accurate:(BOOL)accurate;
- (void)seekByDelta:(double)delta;
- (void)setVolume:(double)vol;
- (void)setMuted:(BOOL)flag;
- (BOOL)poll;
@end

@implementation LumenMediaPlayer

- (id)init
{
    self = [super init];
    if (!self) return nil;
    volume = 0.85;
    muted = NO;
    return self;
}

- (void)dealloc
{
    [self stop];
    [filePath release];
    [errorMessage release];
    [currentFrame release];
    [coverArt release];
    [tagTitle release];
    [tagArtist release];
    [tagAlbum release];
    [videoCodec release];
    [audioCodec release];
    [super dealloc];
}

- (void)clearMetadata
{
    [errorMessage release]; errorMessage = nil;
    [currentFrame release]; currentFrame = nil;
    [coverArt release]; coverArt = nil;
    [tagTitle release]; tagTitle = nil;
    [tagArtist release]; tagArtist = nil;
    [tagAlbum release]; tagAlbum = nil;
    [videoCodec release]; videoCodec = nil;
    [audioCodec release]; audioCodec = nil;
    audioBitrate = 0;
    videoWidth = 0;
    videoHeight = 0;
    framesRendered = 0;
    position = 0.0;
    duration = 0.0;
    durationDirty = YES;
    lastPosQueryTs = 0.0;
    ended = NO;
    hasError = NO;
    levelRms = 0.0f;
    for (int i = 0; i < LUMEN_VIZ_BARS; i++) vizBars[i] = 0.0f;
}

- (void)stop
{
    if (frameBuf) {
        pthread_mutex_lock(&frameBuf->lock);
        frameBuf->active = NO;
        frameBuf->scaleCapsFilter = NULL;
        pthread_mutex_unlock(&frameBuf->lock);
    }
    if (appSink) {
        GstAppSinkCallbacks empty;
        memset(&empty, 0, sizeof(empty));
        gst_app_sink_set_callbacks(appSink, &empty, NULL, NULL);
    }
    if (playbin) {
        gst_element_set_state(playbin, GST_STATE_NULL);
    }
    if (bus) {
        gst_object_unref(bus);
        bus = NULL;
    }
    if (appSink) {
        gst_object_unref(appSink);
        appSink = NULL;
    }
    if (playbin) {
        gst_object_unref(playbin);
        playbin = NULL;
    }
    if (frameBuf) {
        free(frameBuf->rgb);
        pthread_mutex_destroy(&frameBuf->lock);
        free(frameBuf);
        frameBuf = NULL;
    }
    playing = NO;
}

- (BOOL)openFile:(NSString *)path isVideo:(BOOL)videoFlag autoPlay:(BOOL)autoPlay
{
    [self stop];
    [self clearMetadata];
    [filePath release];
    filePath = [path copy];
    isVideo = videoFlag;

    if (!lumenEnsureGStreamer()) {
        hasError = YES;
        errorMessage = [@"GStreamer media runtime is unavailable." copy];
        return NO;
    }

    const char *cpath = [path fileSystemRepresentation];
    if (!cpath || !cpath[0]) {
        hasError = YES;
        errorMessage = [@"Invalid media path." copy];
        return NO;
    }

    GError *uriErr = NULL;
    gchar *uri = gst_filename_to_uri(cpath, &uriErr);
    if (!uri) {
        hasError = YES;
        errorMessage = [[NSString stringWithFormat:@"Cannot open media URI: %s",
            uriErr ? uriErr->message : "unknown error"] copy];
        if (uriErr) g_error_free(uriErr);
        return NO;
    }

    playbin = gst_element_factory_make("playbin", "lumen-ql-playbin");
    if (!playbin) {
        g_free(uri);
        hasError = YES;
        errorMessage = [@"Install gstreamer1.0-plugins-base to preview media files." copy];
        return NO;
    }

    g_object_set(playbin, "uri", uri, "volume", volume, "mute", muted ? TRUE : FALSE, NULL);
    g_free(uri);

    if (videoFlag) {
        frameBuf = (LumenMediaFrameBuffer *)calloc(1, sizeof(LumenMediaFrameBuffer));
        pthread_mutex_init(&frameBuf->lock, NULL);
        frameBuf->active = YES;
        GstElement *vbin = lumenCreateVideoBin(frameBuf, 1280, 720, &appSink);
        if (!vbin) {
            [self stop];
            hasError = YES;
            errorMessage = [@"Could not initialize video playback pipeline." copy];
            return NO;
        }
        g_object_set(playbin, "video-sink", vbin, NULL);
    } else {
        GstElement *vsink = gst_element_factory_make("fakesink", "ql-audio-vsink");
        if (vsink) {
            g_object_set(vsink, "sync", FALSE, NULL);
            g_object_set(playbin, "video-sink", vsink, NULL);
        }
        // Disable video decoding & built-in vis for audio-only playback.
        gint flags = 0;
        g_object_get(playbin, "flags", &flags, NULL);
        flags &= ~(1 | 8);
        g_object_set(playbin, "flags", flags, NULL);
    }

    GstElement *abin = lumenCreateAudioBin(!videoFlag, &nullAudioFallback);
    if (abin) {
        g_object_set(playbin, "audio-sink", abin, NULL);
    }

    bus = gst_element_get_bus(playbin);
    GstState targetState = autoPlay ? GST_STATE_PLAYING : GST_STATE_PAUSED;
    GstStateChangeReturn ret = gst_element_set_state(playbin, targetState);
    if (ret == GST_STATE_CHANGE_FAILURE) {
        [self stop];
        hasError = YES;
        errorMessage = [@"Unsupported or unreadable media file." copy];
        return NO;
    }
    playing = autoPlay;
    if (getenv("LUMEN_FILES_TEST")) {
        NSLog(@"FilesMedia: open %@ (%@)", [path lastPathComponent], videoFlag ? @"video" : @"audio");
    }
    return YES;
}

- (void)play
{
    if (!playbin || hasError) return;
    if (ended) {
        [self seekToSeconds:0.0 accurate:YES];
    }
    gst_element_set_state(playbin, GST_STATE_PLAYING);
    playing = YES;
    ended = NO;
    if (getenv("LUMEN_FILES_TEST")) {
        NSLog(@"FilesMedia: play %@", [filePath lastPathComponent]);
    }
}

- (void)pause
{
    if (!playbin || hasError) return;
    gst_element_set_state(playbin, GST_STATE_PAUSED);
    playing = NO;
    if (getenv("LUMEN_FILES_TEST")) {
        NSLog(@"FilesMedia: pause %@", [filePath lastPathComponent]);
    }
}

- (void)togglePlayPause
{
    if (playing) [self pause];
    else [self play];
}

- (void)seekToSeconds:(double)seconds accurate:(BOOL)accurate
{
    if (!playbin || hasError) return;
    if (seconds < 0.0) seconds = 0.0;
    if (duration > 0.2 && seconds > duration - 0.05) seconds = duration - 0.05;
    else if (duration > 0.0 && seconds > duration) seconds = duration;
    gint64 targetNs = (gint64)(seconds * (double)GST_SECOND);
    GstSeekFlags flags = (GstSeekFlags)(GST_SEEK_FLAG_FLUSH | (accurate ? GST_SEEK_FLAG_ACCURATE : GST_SEEK_FLAG_KEY_UNIT));
    if (gst_element_seek_simple(playbin, GST_FORMAT_TIME, flags, targetNs)) {
        position = seconds;
        lastPosQueryTs = 0.0;
        ended = NO;
        if (getenv("LUMEN_FILES_TEST")) {
            NSLog(@"FilesMedia: seek %.2f", seconds);
        }
    }
}

- (void)seekByDelta:(double)delta
{
    [self seekToSeconds:position + delta accurate:YES];
}

- (void)setVolume:(double)vol
{
    if (vol < 0.0) vol = 0.0;
    if (vol > 1.0) vol = 1.0;
    volume = vol;
    if (playbin) {
        g_object_set(playbin, "volume", volume, NULL);
    }
}

- (void)setMuted:(BOOL)flag
{
    muted = flag;
    if (playbin) {
        g_object_set(playbin, "mute", muted ? TRUE : FALSE, NULL);
    }
    if (getenv("LUMEN_FILES_TEST")) {
        NSLog(@"FilesMedia: mute %d", muted ? 1 : 0);
    }
}

- (void)updateTags:(const GstTagList *)tags
{
    if (!tags) return;
    gchar *s = NULL;
    if (gst_tag_list_get_string(tags, GST_TAG_TITLE, &s) && s) {
        NSString *val = [NSString stringWithUTF8String:s];
        if ([val length]) { [tagTitle release]; tagTitle = [val copy]; }
        g_free(s); s = NULL;
    }
    if (gst_tag_list_get_string(tags, GST_TAG_ARTIST, &s) && s) {
        NSString *val = [NSString stringWithUTF8String:s];
        if ([val length]) { [tagArtist release]; tagArtist = [val copy]; }
        g_free(s); s = NULL;
    }
    if (gst_tag_list_get_string(tags, GST_TAG_ALBUM, &s) && s) {
        NSString *val = [NSString stringWithUTF8String:s];
        if ([val length]) { [tagAlbum release]; tagAlbum = [val copy]; }
        g_free(s); s = NULL;
    }
    if (gst_tag_list_get_string(tags, GST_TAG_VIDEO_CODEC, &s) && s) {
        NSString *val = [NSString stringWithUTF8String:s];
        if ([val length]) { [videoCodec release]; videoCodec = [val copy]; }
        g_free(s); s = NULL;
    }
    if (gst_tag_list_get_string(tags, GST_TAG_AUDIO_CODEC, &s) && s) {
        NSString *val = [NSString stringWithUTF8String:s];
        if ([val length]) { [audioCodec release]; audioCodec = [val copy]; }
        g_free(s); s = NULL;
    }
    guint br = 0;
    if (gst_tag_list_get_uint(tags, GST_TAG_BITRATE, &br) && br > 0) {
        audioBitrate = br;
    }
    if (!coverArt) {
        NSData *artData = lumenExtractCoverArtData(tags);
        if (artData) {
            NSImage *img = [[NSImage alloc] initWithData:artData];
            if (img && [img size].width > 0 && [img size].height > 0) {
                coverArt = img;
            } else {
                [img release];
            }
        }
    }
}

- (void)handleLevelStructure:(const GstStructure *)st
{
    const GValue *rmsVal = gst_structure_get_value(st, "rms");
    if (!rmsVal) return;
    double dbSum = 0.0;
    int count = 0;
    G_GNUC_BEGIN_IGNORE_DEPRECATIONS
    if (strcmp(G_VALUE_TYPE_NAME(rmsVal), "GValueArray") == 0) {
        GValueArray *arr = (GValueArray *)g_value_get_boxed(rmsVal);
        if (arr) {
            for (guint i = 0; i < arr->n_values; i++) {
                GValue *v = g_value_array_get_nth(arr, i);
                if (v && G_VALUE_HOLDS_DOUBLE(v)) {
                    double db = g_value_get_double(v);
                    if (isfinite(db)) { dbSum += db; count++; }
                }
            }
        }
    } else if (GST_VALUE_HOLDS_LIST(rmsVal)) {
    G_GNUC_END_IGNORE_DEPRECATIONS
        guint n = gst_value_list_get_size(rmsVal);
        for (guint i = 0; i < n; i++) {
            const GValue *v = gst_value_list_get_value(rmsVal, i);
            if (v && G_VALUE_HOLDS_DOUBLE(v)) {
                double db = g_value_get_double(v);
                if (isfinite(db)) { dbSum += db; count++; }
            }
        }
    }
    if (count > 0) {
        double avgDb = dbSum / (double)count;
        // Map -54 dB .. -2 dB -> 0.0 .. 1.0
        double norm = (avgDb + 54.0) / 52.0;
        if (norm < 0.0) norm = 0.0;
        if (norm > 1.0) norm = 1.0;
        levelRms = (float)(levelRms * 0.45 + norm * 0.55);
    }
}

- (BOOL)poll
{
    if (!playbin || !bus) return NO;
    BOOL changed = NO;

    GstMessage *msg = NULL;
    int msgBudget = 64;
    while (msgBudget-- > 0 && (msg = gst_bus_pop(bus)) != NULL) {
        switch (GST_MESSAGE_TYPE(msg)) {
            case GST_MESSAGE_ERROR: {
                GError *err = NULL;
                gchar *dbg = NULL;
                gst_message_parse_error(msg, &err, &dbg);
                hasError = YES;
                playing = NO;
                [errorMessage release];
                errorMessage = [[NSString stringWithFormat:@"%s",
                    (err && err->message) ? err->message : "Unable to play this media file."] copy];
                if (getenv("LUMEN_FILES_TEST")) {
                    NSLog(@"FilesMedia: error %@", errorMessage);
                }
                if (err) g_error_free(err);
                g_free(dbg);
                gst_element_set_state(playbin, GST_STATE_NULL);
                changed = YES;
                break;
            }
            case GST_MESSAGE_EOS: {
                playing = NO;
                ended = YES;
                if (duration > 0.0) position = duration;
                gst_element_set_state(playbin, GST_STATE_PAUSED);
                if (getenv("LUMEN_FILES_TEST")) {
                    NSLog(@"FilesMedia: eos %@", [filePath lastPathComponent]);
                }
                changed = YES;
                break;
            }
            case GST_MESSAGE_TAG: {
                GstTagList *tags = NULL;
                gst_message_parse_tag(msg, &tags);
                if (tags) {
                    [self updateTags:tags];
                    gst_tag_list_unref(tags);
                    changed = YES;
                }
                break;
            }
            case GST_MESSAGE_ELEMENT: {
                const GstStructure *st = gst_message_get_structure(msg);
                if (st && gst_structure_has_name(st, "level")) {
                    [self handleLevelStructure:st];
                    changed = YES;
                }
                break;
            }
            case GST_MESSAGE_DURATION_CHANGED:
            case GST_MESSAGE_ASYNC_DONE:
                durationDirty = YES;
                lastPosQueryTs = 0.0;
                changed = YES;
                break;
            case GST_MESSAGE_STATE_CHANGED:
                changed = YES;
                break;
            default:
                break;
        }
        gst_message_unref(msg);
    }

    if (!hasError && playbin) {
        double now = lumenMediaMonotonicSeconds();
        if (duration <= 0.0 || durationDirty) {
            gint64 durNs = GST_CLOCK_TIME_NONE;
            if (gst_element_query_duration(playbin, GST_FORMAT_TIME, &durNs) && durNs > 0) {
                double d = (double)durNs / (double)GST_SECOND;
                durationDirty = NO;
                if (fabs(d - duration) > 0.02) {
                    duration = d;
                    changed = YES;
                }
            }
        }
        if (!ended && (lastPosQueryTs == 0.0 || (now - lastPosQueryTs) >= 0.10)) {
            lastPosQueryTs = now;
            gint64 posNs = GST_CLOCK_TIME_NONE;
            if (gst_element_query_position(playbin, GST_FORMAT_TIME, &posNs) && posNs >= 0) {
                double p = (double)posNs / (double)GST_SECOND;
                if (duration > 0.0 && p > duration) p = duration;
                if (fabs(p - position) > 0.02) {
                    position = p;
                    changed = YES;
                }
            }
        }
    }

    if (frameBuf) {
        NSBitmapImageRep *rep = nil;
        int w = 0, h = 0, natW = 0, natH = 0;
        uint64_t total = 0;
        pthread_mutex_lock(&frameBuf->lock);
        if (frameBuf->dirty && frameBuf->rgb && frameBuf->width > 0 && frameBuf->height > 0) {
            w = frameBuf->width;
            h = frameBuf->height;
            natW = frameBuf->nativeWidth > 0 ? frameBuf->nativeWidth : w;
            natH = frameBuf->nativeHeight > 0 ? frameBuf->nativeHeight : h;
            total = frameBuf->framesReceived;
            rep = lumenBitmapRepFromRGBCopy(frameBuf->rgb, w, h);
            frameBuf->dirty = NO;
        }
        pthread_mutex_unlock(&frameBuf->lock);

        if (rep) {
            if (framesRendered == 0 && getenv("LUMEN_FILES_TEST")) {
                NSLog(@"FilesMedia: first-frame decoded=%dx%d native=%dx%d", w, h, natW, natH);
            }
            [currentFrame release];
            currentFrame = [rep retain];
            videoWidth = natW;
            videoHeight = natH;
            framesRendered = total;
            changed = YES;
        }
    }

    // Smooth visualizer bar animation for audio playback
    if (!isVideo) {
        if (playing && !hasError) {
            vizPhase += 0.24f;
            float base = muted ? 0.06f : (levelRms > 0.04f ? levelRms : 0.22f);
            for (int i = 0; i < LUMEN_VIZ_BARS; i++) {
                float env = 0.55f + 0.45f * sinf((float)i / (float)(LUMEN_VIZ_BARS - 1) * (float)M_PI);
                float wave = 0.55f + 0.45f * sinf(vizPhase * (1.0f + (i % 4) * 0.27f) + (float)i * 0.72f);
                float target = fminf(1.0f, fmaxf(0.08f, base * env * (0.45f + 0.85f * wave)));
                vizBars[i] = vizBars[i] * 0.55f + target * 0.45f;
            }
            changed = YES;
        } else {
            BOOL anyActive = NO;
            for (int i = 0; i < LUMEN_VIZ_BARS; i++) {
                if (vizBars[i] > 0.04f) {
                    vizBars[i] *= 0.80f;
                    anyActive = YES;
                } else {
                    vizBars[i] = 0.04f;
                }
            }
            if (anyActive) changed = YES;
        }
    }

    return changed;
}

@end

// --- Background Inspector Media Prober ---

@interface LumenMediaProbeResult : NSObject
{
@public
    NSUInteger generation;
    NSString *path;
    BOOL isVideo;
    double duration;
    int width;
    int height;
    NSString *title;
    NSString *artist;
    NSString *album;
    NSData *posterRGB;
    int posterWidth;
    int posterHeight;
    NSData *coverArtData;
}
@end

@implementation LumenMediaProbeResult
- (void)dealloc
{
    [path release];
    [title release];
    [artist release];
    [album release];
    [posterRGB release];
    [coverArtData release];
    [super dealloc];
}
@end

@interface NSObject (LumenMediaProbeTarget)
- (void)applyMediaProbeResult:(LumenMediaProbeResult *)res;
@end

@interface LumenMediaProbeJob : NSObject
{
@public
    NSString *path;
    BOOL isVideo;
    NSUInteger generation;
    id target;
}
- (void)runProbe:(id)unused;
- (void)deliverOnMainThread:(LumenMediaProbeResult *)res;
@end

@implementation LumenMediaProbeJob
- (void)dealloc
{
    [path release];
    [target release];
    [super dealloc];
}

- (void)deliverOnMainThread:(LumenMediaProbeResult *)res
{
    if (res && target) {
        [target applyMediaProbeResult:res];
    }
    [target release];
    target = nil;
}

- (void)runProbe:(id)unused
{
    (void)unused;
    NSAutoreleasePool *pool = [[NSAutoreleasePool alloc] init];
    LumenMediaProbeResult *res = nil;
    const char *cpath = [path fileSystemRepresentation];

    if (lumenEnsureGStreamer() && cpath && cpath[0]) {
        gchar *uri = gst_filename_to_uri(cpath, NULL);
        if (uri) {
            GstElement *pb = gst_element_factory_make("playbin", "lumen-probe-playbin");
            if (pb) {
                g_object_set(pb, "uri", uri, NULL);
                GstElement *asink = gst_element_factory_make("fakesink", NULL);
                if (asink) {
                    g_object_set(asink, "sync", FALSE, NULL);
                    g_object_set(pb, "audio-sink", asink, NULL);
                }

                LumenMediaFrameBuffer *fb = NULL;
                GstAppSink *probeAppSink = NULL;
                if (isVideo) {
                    fb = (LumenMediaFrameBuffer *)calloc(1, sizeof(LumenMediaFrameBuffer));
                    pthread_mutex_init(&fb->lock, NULL);
                    fb->active = YES;
                    GstElement *vbin = lumenCreateVideoBin(fb, 480, 360, &probeAppSink);
                    if (vbin) {
                        g_object_set(probeAppSink, "sync", FALSE, NULL);
                        g_object_set(pb, "video-sink", vbin, NULL);
                    }
                } else {
                    GstElement *vsink = gst_element_factory_make("fakesink", NULL);
                    if (vsink) {
                        g_object_set(vsink, "sync", FALSE, NULL);
                        g_object_set(pb, "video-sink", vsink, NULL);
                    }
                    gint flags = 0;
                    g_object_get(pb, "flags", &flags, NULL);
                    flags &= ~(1 | 8);
                    g_object_set(pb, "flags", flags, NULL);
                }

                GstBus *b = gst_element_get_bus(pb);
                gst_element_set_state(pb, GST_STATE_PAUSED);

                res = [[[LumenMediaProbeResult alloc] init] autorelease];
                res->generation = generation;
                res->path = [path copy];
                res->isVideo = isVideo;

                // Wait up to 1.5s for preroll + tags
                GstClockTime deadline = gst_util_get_timestamp() + (GstClockTime)(1500 * GST_MSECOND);
                BOOL gotAsyncDone = NO;
                while (gst_util_get_timestamp() < deadline) {
                    GstClockTime rem = deadline - gst_util_get_timestamp();
                    GstMessage *m = gst_bus_timed_pop(b, MIN(rem, (GstClockTime)(100 * GST_MSECOND)));
                    if (!m) {
                        if (gotAsyncDone) break;
                        continue;
                    }
                    if (GST_MESSAGE_TYPE(m) == GST_MESSAGE_TAG) {
                        GstTagList *tags = NULL;
                        gst_message_parse_tag(m, &tags);
                        if (tags) {
                            gchar *s = NULL;
                            if (!res->title && gst_tag_list_get_string(tags, GST_TAG_TITLE, &s) && s) {
                                res->title = [[NSString stringWithUTF8String:s] copy];
                                g_free(s); s = NULL;
                            }
                            if (!res->artist && gst_tag_list_get_string(tags, GST_TAG_ARTIST, &s) && s) {
                                res->artist = [[NSString stringWithUTF8String:s] copy];
                                g_free(s); s = NULL;
                            }
                            if (!res->album && gst_tag_list_get_string(tags, GST_TAG_ALBUM, &s) && s) {
                                res->album = [[NSString stringWithUTF8String:s] copy];
                                g_free(s); s = NULL;
                            }
                            if (!res->coverArtData) {
                                NSData *art = lumenExtractCoverArtData(tags);
                                if (art) res->coverArtData = [art retain];
                            }
                            gst_tag_list_unref(tags);
                        }
                    } else if (GST_MESSAGE_TYPE(m) == GST_MESSAGE_ASYNC_DONE) {
                        gotAsyncDone = YES;
                        gst_message_unref(m);
                        // Drain any immediately queued tag messages
                        GstMessage *tm = NULL;
                        while ((tm = gst_bus_pop(b)) != NULL) {
                            if (GST_MESSAGE_TYPE(tm) == GST_MESSAGE_TAG) {
                                GstTagList *tags = NULL;
                                gst_message_parse_tag(tm, &tags);
                                if (tags) {
                                    gchar *s = NULL;
                                    if (!res->title && gst_tag_list_get_string(tags, GST_TAG_TITLE, &s) && s) {
                                        res->title = [[NSString stringWithUTF8String:s] copy];
                                        g_free(s); s = NULL;
                                    }
                                    if (!res->artist && gst_tag_list_get_string(tags, GST_TAG_ARTIST, &s) && s) {
                                        res->artist = [[NSString stringWithUTF8String:s] copy];
                                        g_free(s); s = NULL;
                                    }
                                    if (!res->coverArtData) {
                                        NSData *art = lumenExtractCoverArtData(tags);
                                        if (art) res->coverArtData = [art retain];
                                    }
                                    gst_tag_list_unref(tags);
                                }
                            }
                            gst_message_unref(tm);
                        }
                        break;
                    } else if (GST_MESSAGE_TYPE(m) == GST_MESSAGE_ERROR) {
                        gst_message_unref(m);
                        break;
                    }
                    gst_message_unref(m);
                }

                gint64 durNs = GST_CLOCK_TIME_NONE;
                if (gst_element_query_duration(pb, GST_FORMAT_TIME, &durNs) && durNs > 0) {
                    res->duration = (double)durNs / (double)GST_SECOND;
                }

                if (fb) {
                    pthread_mutex_lock(&fb->lock);
                    fb->active = NO;
                    fb->scaleCapsFilter = NULL;
                    if (fb->rgb && fb->width > 0 && fb->height > 0) {
                        res->width = fb->nativeWidth > 0 ? fb->nativeWidth : fb->width;
                        res->height = fb->nativeHeight > 0 ? fb->nativeHeight : fb->height;
                        res->posterWidth = fb->width;
                        res->posterHeight = fb->height;
                        res->posterRGB = [[NSData alloc] initWithBytes:fb->rgb
                                                                length:(size_t)fb->width * (size_t)fb->height * 3];
                    }
                    pthread_mutex_unlock(&fb->lock);
                }

                if (probeAppSink) {
                    GstAppSinkCallbacks empty;
                    memset(&empty, 0, sizeof(empty));
                    gst_app_sink_set_callbacks(probeAppSink, &empty, NULL, NULL);
                }
                gst_element_set_state(pb, GST_STATE_NULL);
                gst_object_unref(b);
                if (probeAppSink) gst_object_unref(probeAppSink);
                gst_object_unref(pb);
                if (fb) {
                    free(fb->rgb);
                    pthread_mutex_destroy(&fb->lock);
                    free(fb);
                }
            }
            g_free(uri);
        }
    }

    // Always hop back to the main thread to deliver the result and release the UI target.
    [self performSelectorOnMainThread:@selector(deliverOnMainThread:)
                           withObject:res
                        waitUntilDone:NO];
    [pool drain];
}
@end

static void lumenStartMediaProbeAsync(NSString *path, BOOL isVideo, NSUInteger generation, id target)
{
    if (![path length] || !target) return;
    LumenMediaProbeJob *job = [[[LumenMediaProbeJob alloc] init] autorelease];
    if (!job) return;
    job->path = [path copy];
    job->isVideo = isVideo;
    job->generation = generation;
    job->target = [target retain];
    [NSThread detachNewThreadSelector:@selector(runProbe:) toTarget:job withObject:nil];
}
