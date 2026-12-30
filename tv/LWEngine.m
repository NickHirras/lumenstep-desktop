// SPDX-License-Identifier: GPL-2.0-or-later
// Lumen Watch (IPTV) — GStreamer Live/VOD Stream Engine & Lossless DVR Stream Recorder.

#import "LWEngine.h"
#include "hls/gsthlselements.h"

#include <ctype.h>
#include <errno.h>
#include <fcntl.h>
#include <glib.h>
#include <gst/app/gstappsink.h>
#include <gst/gst.h>
#include <gst/video/video.h>
#include <math.h>
#include <pthread.h>
#include <signal.h>
#include <stdint.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>
#include <sys/statvfs.h>
#include <time.h>
#include <unistd.h>

#define LW_GST_PLAY_FLAG_VIDEO       (1 << 0)
#define LW_GST_PLAY_FLAG_AUDIO       (1 << 1)
#define LW_GST_PLAY_FLAG_TEXT        (1 << 2)
#define LW_GST_PLAY_FLAG_SOFT_VOLUME (1 << 4)

#define LW_VIDEO_MAX_WIDTH  1920
#define LW_VIDEO_MAX_HEIGHT 1080
#define LW_DEFAULT_SUBTITLE_DURATION 4.5

static double lwMonotonicSeconds(void)
{
    struct timespec ts;
    if (clock_gettime(CLOCK_MONOTONIC, &ts) == 0) {
        return (double)ts.tv_sec + (double)ts.tv_nsec * 1e-9;
    }
    return 0.0;
}

static NSString *lwTrimmedString(NSString *s)
{
    if (!s) return nil;
    NSString *t = [s stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    return ([t length] > 0) ? t : nil;
}

static NSString *lwHumanReadableLanguage(NSString *lang)
{
    NSString *trimmed = lwTrimmedString(lang);
    if (!trimmed) return nil;

    NSString *lower = [[trimmed lowercaseString] stringByReplacingOccurrencesOfString:@"_" withString:@"-"];
    NSRange dash = [lower rangeOfString:@"-"];
    NSString *primary = (dash.location != NSNotFound) ? [lower substringToIndex:dash.location] : lower;

    if ([primary isEqualToString:@"und"] || [primary isEqualToString:@"unknown"]) {
        return nil;
    }
    if ([primary isEqualToString:@"en"] || [primary isEqualToString:@"eng"]) return @"English";
    if ([primary isEqualToString:@"es"] || [primary isEqualToString:@"spa"]) return @"Spanish";
    if ([primary isEqualToString:@"fr"] || [primary isEqualToString:@"fre"] || [primary isEqualToString:@"fra"]) return @"French";
    if ([primary isEqualToString:@"de"] || [primary isEqualToString:@"ger"] || [primary isEqualToString:@"deu"]) return @"German";
    if ([primary isEqualToString:@"it"] || [primary isEqualToString:@"ita"]) return @"Italian";
    if ([primary isEqualToString:@"pt"] || [primary isEqualToString:@"por"]) return @"Portuguese";
    if ([primary isEqualToString:@"ru"] || [primary isEqualToString:@"rus"]) return @"Russian";
    if ([primary isEqualToString:@"ja"] || [primary isEqualToString:@"jpn"]) return @"Japanese";
    if ([primary isEqualToString:@"ko"] || [primary isEqualToString:@"kor"]) return @"Korean";
    if ([primary isEqualToString:@"zh"] || [primary isEqualToString:@"chi"] || [primary isEqualToString:@"zho"]) return @"Chinese";
    if ([primary isEqualToString:@"ar"] || [primary isEqualToString:@"ara"]) return @"Arabic";
    if ([primary isEqualToString:@"hi"] || [primary isEqualToString:@"hin"]) return @"Hindi";
    if ([primary isEqualToString:@"nl"] || [primary isEqualToString:@"dut"] || [primary isEqualToString:@"nld"]) return @"Dutch";
    if ([primary isEqualToString:@"sv"] || [primary isEqualToString:@"swe"]) return @"Swedish";
    if ([primary isEqualToString:@"no"] || [primary isEqualToString:@"nor"] || [primary isEqualToString:@"nob"] || [primary isEqualToString:@"nno"]) return @"Norwegian";
    if ([primary isEqualToString:@"da"] || [primary isEqualToString:@"dan"]) return @"Danish";
    if ([primary isEqualToString:@"fi"] || [primary isEqualToString:@"fin"]) return @"Finnish";
    if ([primary isEqualToString:@"pl"] || [primary isEqualToString:@"pol"]) return @"Polish";
    if ([primary isEqualToString:@"tr"] || [primary isEqualToString:@"tur"]) return @"Turkish";
    if ([primary isEqualToString:@"uk"] || [primary isEqualToString:@"ukr"]) return @"Ukrainian";
    if ([primary isEqualToString:@"el"] || [primary isEqualToString:@"gre"] || [primary isEqualToString:@"ell"]) return @"Greek";
    if ([primary isEqualToString:@"cs"] || [primary isEqualToString:@"cze"] || [primary isEqualToString:@"ces"]) return @"Czech";
    if ([primary isEqualToString:@"he"] || [primary isEqualToString:@"heb"]) return @"Hebrew";
    if ([primary isEqualToString:@"th"] || [primary isEqualToString:@"tha"]) return @"Thai";
    if ([primary isEqualToString:@"vi"] || [primary isEqualToString:@"vie"]) return @"Vietnamese";
    if ([primary isEqualToString:@"id"] || [primary isEqualToString:@"ind"]) return @"Indonesian";
    if ([primary isEqualToString:@"ro"] || [primary isEqualToString:@"rum"] || [primary isEqualToString:@"ron"]) return @"Romanian";
    if ([primary isEqualToString:@"hu"] || [primary isEqualToString:@"hun"]) return @"Hungarian";

    return [trimmed uppercaseString];
}

static BOOL lwStringEqualsOrNil(NSString *a, NSString *b)
{
    if (a == b) return YES;
    if (!a || !b) return NO;
    return [a isEqualToString:b];
}

static NSString *lwRedactURLQueryParams(NSString *input)
{
    if (!input || [input length] == 0) return input;
    NSMutableString *out = [NSMutableString stringWithCapacity:[input length]];
    NSUInteger len = [input length];
    NSUInteger idx = 0;
    NSArray *schemes = [NSArray arrayWithObjects:@"http://", @"https://", @"rtsp://", @"rtsps://", @"rtp://", @"udp://", nil];
    NSCharacterSet *delimSet = [NSCharacterSet characterSetWithCharactersInString:@" \t\r\n\"'<>()[]{}"];

    while (idx < len) {
        NSRange earliest = NSMakeRange(NSNotFound, 0);
        NSUInteger schemeLen = 0;
        for (NSUInteger s = 0; s < [schemes count]; s++) {
            NSString *sch = [schemes objectAtIndex:s];
            NSRange r = [input rangeOfString:sch
                                     options:NSCaseInsensitiveSearch
                                       range:NSMakeRange(idx, len - idx)];
            if (r.location != NSNotFound && (earliest.location == NSNotFound || r.location < earliest.location)) {
                earliest = r;
                schemeLen = [sch length];
            }
        }
        if (earliest.location == NSNotFound) {
            [out appendString:[input substringFromIndex:idx]];
            break;
        }
        if (earliest.location > idx) {
            [out appendString:[input substringWithRange:NSMakeRange(idx, earliest.location - idx)]];
        }
        NSUInteger urlStart = earliest.location;
        NSRange endDelim = [input rangeOfCharacterFromSet:delimSet
                                                  options:0
                                                    range:NSMakeRange(urlStart, len - urlStart)];
        NSUInteger urlEnd = (endDelim.location != NSNotFound) ? endDelim.location : len;
        NSString *urlStr = [input substringWithRange:NSMakeRange(urlStart, urlEnd - urlStart)];

        // Redact embedded user:pass@ credentials if present before first '/'.
        NSRange afterScheme = NSMakeRange(schemeLen, [urlStr length] - schemeLen);
        NSRange firstSlash = [urlStr rangeOfString:@"/" options:0 range:afterScheme];
        NSUInteger authEnd = (firstSlash.location != NSNotFound) ? firstSlash.location : [urlStr length];
        NSRange atRange = [urlStr rangeOfString:@"@" options:0 range:NSMakeRange(schemeLen, authEnd - schemeLen)];
        if (atRange.location != NSNotFound) {
            NSString *prefix = [urlStr substringToIndex:schemeLen];
            NSString *suffix = [urlStr substringFromIndex:atRange.location + 1];
            urlStr = [NSString stringWithFormat:@"%@[redacted]@%@", prefix, suffix];
        }

        // Redact query string (?...) while keeping scheme/host/path visible for diagnostics.
        NSRange qRange = [urlStr rangeOfString:@"?"];
        if (qRange.location != NSNotFound) {
            urlStr = [[urlStr substringToIndex:qRange.location] stringByAppendingString:@"?[redacted]"];
        }
        [out appendString:urlStr];
        idx = urlEnd;
    }
    return out;
}

NSString *LWRedactStreamURL(NSString *input)
{
    return lwRedactURLQueryParams(input);
}

#include "LWProblem.inc"

// ---- LWTrackInfo ----

@implementation LWTrackInfo

+ (LWTrackInfo *)trackWithIndex:(NSInteger)idx
                       language:(NSString *)lang
                          title:(NSString *)ttl
                          codec:(NSString *)cdc
{
    LWTrackInfo *info = [[[LWTrackInfo alloc] init] autorelease];
    if (info) {
        info->index = idx;
        info->language = [lwTrimmedString(lang) copy];
        info->title = [lwTrimmedString(ttl) copy];
        info->codec = [lwTrimmedString(cdc) copy];
    }
    return info;
}

- (void)dealloc
{
    [language release];
    [title release];
    [codec release];
    [super dealloc];
}

- (NSInteger)index
{
    return index;
}

- (NSString *)language
{
    return language;
}

- (NSString *)title
{
    return title;
}

- (NSString *)codec
{
    return codec;
}

- (NSString *)displayLabel
{
    NSString *langLabel = lwHumanReadableLanguage(language);
    NSMutableString *label = [NSMutableString string];

    if (title && [title length] > 0) {
        [label appendString:title];
        if (langLabel && [title rangeOfString:langLabel options:NSCaseInsensitiveSearch].location == NSNotFound) {
            [label appendFormat:@" (%@)", langLabel];
        }
    } else if (langLabel && [langLabel length] > 0) {
        [label appendString:langLabel];
    } else {
        [label appendFormat:@"Track %ld", (long)(index + 1)];
    }

    if (codec && [codec length] > 0) {
        [label appendFormat:@" · %@", codec];
    }
    return label;
}

@end

// ---- GStreamer Helpers & Buffers ----

static pthread_mutex_t gLWTvGstInitLock = PTHREAD_MUTEX_INITIALIZER;
static BOOL gLWTvGstInitialized = NO;
static BOOL gLWTvGstAvailable = NO;

static BOOL lwEnsureGStreamer(void)
{
    pthread_mutex_lock(&gLWTvGstInitLock);
    if (!gLWTvGstInitialized) {
        gLWTvGstInitialized = YES;
        GError *err = NULL;
        gLWTvGstAvailable = gst_init_check(NULL, NULL, &err) ? YES : NO;
        if (err) {
            NSLog(@"LWStreamEngine: gst_init_check failed: %s", err->message);
            g_error_free(err);
        }
        if (gLWTvGstAvailable && !lw_hls_demux_register()) {
            NSLog(@"Watch: playing HLS with the installed demuxer");
        }
    }
    BOOL ok = gLWTvGstAvailable;
    pthread_mutex_unlock(&gLWTvGstInitLock);
    return ok;
}

static BOOL lwHasPulseSocket(void)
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

static pthread_mutex_t gLWAudioFactoryLock = PTHREAD_MUTEX_INITIALIZER;
static char gLWCachedAudioFactory[64] = "";
static char gLWCachedForcedAudioEnv[64] = "\x01";
static BOOL gLWCachedPulsePresent = NO;

static BOOL lwProbeAudioFactoryOnce(const char *factoryName)
{
    GstElement *el = gst_element_factory_make(factoryName, NULL);
    if (!el) return NO;
    GstStateChangeReturn ret = gst_element_set_state(el, GST_STATE_READY);
    gst_element_set_state(el, GST_STATE_NULL);
    gst_object_unref(el);
    return (ret != GST_STATE_CHANGE_FAILURE) ? YES : NO;
}

static const char *lwResolveAudioSinkFactory(BOOL *outSyncFake)
{
    if (outSyncFake) *outSyncFake = NO;
    const char *forced = getenv("LUMEN_TV_AUDIO_SINK");
    const char *forcedSafe = forced ? forced : "";
    BOOL hasPulse = lwHasPulseSocket();

    if (forced && (strcmp(forced, "null") == 0 || strcmp(forced, "fakesink") == 0)) {
        if (outSyncFake) *outSyncFake = YES;
        return "fakesink";
    }
    if (!forcedSafe[0] && (getenv("LUMEN_TV_TEST") || getenv("LUMEN_SESSION_TEST")) && !hasPulse) {
        if (outSyncFake) *outSyncFake = YES;
        return "fakesink";
    }

    pthread_mutex_lock(&gLWAudioFactoryLock);
    if (!gLWCachedAudioFactory[0] ||
        strcmp(gLWCachedForcedAudioEnv, forcedSafe) != 0 ||
        gLWCachedPulsePresent != hasPulse) {
        snprintf(gLWCachedForcedAudioEnv, sizeof(gLWCachedForcedAudioEnv), "%s", forcedSafe);
        gLWCachedPulsePresent = hasPulse;
        const char *chosen = "fakesink";
        if (forcedSafe[0]) {
            if (lwProbeAudioFactoryOnce(forcedSafe)) {
                chosen = forcedSafe;
            }
        } else {
            if (hasPulse && lwProbeAudioFactoryOnce("pulsesink")) {
                chosen = "pulsesink";
            } else if (lwProbeAudioFactoryOnce("alsasink")) {
                chosen = "alsasink";
            }
        }
        snprintf(gLWCachedAudioFactory, sizeof(gLWCachedAudioFactory), "%s", chosen);
    }
    const char *res = gLWCachedAudioFactory;
    pthread_mutex_unlock(&gLWAudioFactoryLock);

    if (strcmp(res, "fakesink") == 0 && outSyncFake) {
        *outSyncFake = YES;
    }
    return res;
}

static GstElement *lwCreateAudioBin(GstElement **outAudioGate, GstElement **outAudioSink)
{
    if (outAudioGate) *outAudioGate = NULL;
    if (outAudioSink) *outAudioSink = NULL;

    BOOL syncFake = NO;
    const char *factoryName = lwResolveAudioSinkFactory(&syncFake);
    GstElement *sink = gst_element_factory_make(factoryName, "lw-audio-sink");
    if (!sink && strcmp(factoryName, "fakesink") != 0) {
        sink = gst_element_factory_make("fakesink", "lw-audio-sink");
        syncFake = YES;
    }
    if (!sink) return NULL;
    if (syncFake) {
        g_object_set(sink, "sync", TRUE, NULL);
    }

    GstElement *bin = gst_bin_new("lw-audio-bin");
    GstElement *conv = gst_element_factory_make("audioconvert", NULL);
    GstElement *resamp = gst_element_factory_make("audioresample", NULL);
    GstElement *gate = gst_element_factory_make("volume", "lw-audio-gate");
    if (!bin || !conv || !resamp) {
        if (bin) gst_object_unref(bin);
        if (conv) gst_object_unref(conv);
        if (resamp) gst_object_unref(resamp);
        if (gate) gst_object_unref(gate);
        if (outAudioSink) *outAudioSink = GST_ELEMENT(gst_object_ref(sink));
        return sink;
    }

    BOOL linked = NO;
    if (gate) {
        gst_bin_add_many(GST_BIN(bin), conv, resamp, gate, sink, NULL);
        linked = gst_element_link_many(conv, resamp, gate, sink, NULL) ? YES : NO;
    } else {
        gst_bin_add_many(GST_BIN(bin), conv, resamp, sink, NULL);
        linked = gst_element_link_many(conv, resamp, sink, NULL) ? YES : NO;
    }
    if (!linked) {
        gst_object_unref(bin);
        return NULL;
    }

    GstPad *pad = gst_element_get_static_pad(conv, "sink");
    gst_element_add_pad(bin, gst_ghost_pad_new("sink", pad));
    gst_object_unref(pad);

    if (outAudioGate && gate) {
        *outAudioGate = GST_ELEMENT(gst_object_ref(gate));
    }
    if (outAudioSink) {
        *outAudioSink = GST_ELEMENT(gst_object_ref(sink));
    }
    return bin;
}

typedef struct {
    pthread_mutex_t lock;
    BOOL active;
    unsigned char *rgb; // rows of blue, green, red and a byte that is not read
    size_t capacity;
    int width;
    int height;
    int nativeWidth;
    int nativeHeight;
    int maxWidth;
    int maxHeight;
    int lastProbeW;
    int lastProbeH;
    GstElement *scaleCapsFilter;
    uint64_t seq;
    uint64_t framesReceived;
    BOOL dirty;
} LWFrameBuffer;

typedef struct {
    pthread_mutex_t lock;
    BOOL active;
    char *text;
    double ptsSeconds;
    double durationSeconds;
    double arrivedMonotonic;
    BOOL hasCue;
    BOOL dirty;
    uint64_t seq;
} LWTextBuffer;

typedef struct {
    volatile gint refCount;
    volatile gint detached;
    volatile gint mediaCount;  // buffers of picture and sound that have arrived
    volatile gint videoHidden;
    GstClockTime hiddenFrameAt; // streaming thread only
    gint seenMediaCount;       // main thread only
    GstElement *playbin;
    GstElement *topSource;
    pthread_mutex_t sourceLock;
    GstElement *audioGate;
    GstElement *audioSink;
    GstBus *bus;
    GstAppSink *videoAppSink;
    GstAppSink *textAppSink;
    GstPad *videoScaleSinkPad;
    gulong videoScaleProbeId;
    LWFrameBuffer frameBuf;
    LWTextBuffer textBuf;
    char *userAgentCStr;
    char *referrerCStr;
    char *redactedURICStr;
    BOOL targetPlaying;
    BOOL bufferingPaused;
    BOOL ended;
    BOOL durationDirty;
    BOOL seekingDirty;
    BOOL tracksDirty;
    double lastPosQueryTs;
    double lastPollMonotonic;
    double lastTrackCheckTs;
} LWEngineInternalState;

static LWEngineInternalState *lwEngineStateRef(LWEngineInternalState *st)
{
    if (st) {
        g_atomic_int_inc(&st->refCount);
    }
    return st;
}

static void lwEngineStateUnref(LWEngineInternalState *st)
{
    if (!st) return;
    if (!g_atomic_int_dec_and_test(&st->refCount)) return;

    if (st->bus) {
        gst_object_unref(st->bus);
        st->bus = NULL;
    }
    if (st->videoScaleSinkPad) {
        gst_object_unref(st->videoScaleSinkPad);
        st->videoScaleSinkPad = NULL;
    }
    if (st->videoAppSink) {
        gst_object_unref(st->videoAppSink);
        st->videoAppSink = NULL;
    }
    if (st->textAppSink) {
        gst_object_unref(st->textAppSink);
        st->textAppSink = NULL;
    }
    if (st->audioGate) {
        gst_object_unref(st->audioGate);
        st->audioGate = NULL;
    }
    if (st->audioSink) {
        gst_object_unref(st->audioSink);
        st->audioSink = NULL;
    }
    if (st->topSource) {
        gst_object_unref(st->topSource);
        st->topSource = NULL;
    }
    if (st->playbin) {
        gst_object_unref(st->playbin);
        st->playbin = NULL;
    }

    pthread_mutex_destroy(&st->sourceLock);

    free(st->frameBuf.rgb);
    st->frameBuf.rgb = NULL;
    pthread_mutex_destroy(&st->frameBuf.lock);

    free(st->textBuf.text);
    st->textBuf.text = NULL;
    pthread_mutex_destroy(&st->textBuf.lock);

    free(st->userAgentCStr);
    free(st->referrerCStr);
    free(st->redactedURICStr);
    free(st);
}

static void lwEngineStateDestroyNotify(gpointer data)
{
    lwEngineStateUnref((LWEngineInternalState *)data);
}

static void lwEngineStateClosureNotify(gpointer data, GClosure *closure)
{
    (void)closure;
    lwEngineStateUnref((LWEngineInternalState *)data);
}

static GstPadProbeReturn lwAudioArrivedProbe(GstPad *pad, GstPadProbeInfo *info, gpointer userData)
{
    (void)pad;
    (void)info;
    g_atomic_int_inc(&((LWEngineInternalState *)userData)->mediaCount);
    return GST_PAD_PROBE_OK;
}

static GstPadProbeReturn lwVideoScaleCapsProbe(GstPad *pad, GstPadProbeInfo *info, gpointer userData)
{
    (void)pad;
    LWEngineInternalState *st = (LWEngineInternalState *)userData;
    if (!st || g_atomic_int_get(&st->detached)) return GST_PAD_PROBE_OK;
    LWFrameBuffer *fb = &st->frameBuf;
    if (GST_PAD_PROBE_INFO_TYPE(info) & GST_PAD_PROBE_TYPE_BUFFER) {
        g_atomic_int_inc(&st->mediaCount);
        if (!g_atomic_int_get(&st->videoHidden)) return GST_PAD_PROBE_OK;
        // Scaling and converting a picture nobody sees is most of the cost of playing in the background. The one
        // that passes for each second of the video still waits for its turn, which keeps the decoder in step.
        GstBuffer *buffer = GST_PAD_PROBE_INFO_BUFFER(info);
        GstClockTime at = buffer ? GST_BUFFER_PTS(buffer) : GST_CLOCK_TIME_NONE;
        GstClockTime last = st->hiddenFrameAt;
        if (GST_CLOCK_TIME_IS_VALID(at) && GST_CLOCK_TIME_IS_VALID(last) && at >= last && at - last < GST_SECOND) {
            return GST_PAD_PROBE_DROP;
        }
        st->hiddenFrameAt = at;
        return GST_PAD_PROBE_OK;
    }
    GstEvent *ev = GST_PAD_PROBE_INFO_EVENT(info);
    // A seek needs its first picture at once, or the pipeline waits for it.
    if (ev && (GST_EVENT_TYPE(ev) == GST_EVENT_SEGMENT || GST_EVENT_TYPE(ev) == GST_EVENT_FLUSH_STOP)) st->hiddenFrameAt = GST_CLOCK_TIME_NONE;
    if (!ev || GST_EVENT_TYPE(ev) != GST_EVENT_CAPS) return GST_PAD_PROBE_OK;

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
    if (fb->active && !g_atomic_int_get(&st->detached)) {
        fb->nativeWidth = w;
        fb->nativeHeight = h;
        if ((w != fb->lastProbeW || h != fb->lastProbeH) && fb->scaleCapsFilter) {
            fb->lastProbeW = w;
            fb->lastProbeH = h;
            shouldConfigure = YES;
            maxW = fb->maxWidth;
            maxH = fb->maxHeight;
            capsf = (GstElement *)gst_object_ref(fb->scaleCapsFilter);
        }
    }
    pthread_mutex_unlock(&fb->lock);

    if (shouldConfigure && capsf) {
        if (!g_atomic_int_get(&st->detached)) {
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
        }
        gst_object_unref(capsf);
    }
    return GST_PAD_PROBE_OK;
}

static void lwFrameBufferCaptureSample(LWFrameBuffer *fb, GstSample *sample)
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
    size_t rowBytes = (size_t)w * 4;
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

static GstFlowReturn lwVideoSinkNewPreroll(GstAppSink *sink, gpointer userData)
{
    LWEngineInternalState *st = (LWEngineInternalState *)userData;
    if (!st || g_atomic_int_get(&st->detached)) return GST_FLOW_FLUSHING;
    GstSample *sample = gst_app_sink_try_pull_preroll(sink, 0);
    if (sample) {
        if (!g_atomic_int_get(&st->detached)) {
            lwFrameBufferCaptureSample(&st->frameBuf, sample);
        }
        gst_sample_unref(sample);
    }
    return g_atomic_int_get(&st->detached) ? GST_FLOW_FLUSHING : GST_FLOW_OK;
}

static GstFlowReturn lwVideoSinkNewSample(GstAppSink *sink, gpointer userData)
{
    LWEngineInternalState *st = (LWEngineInternalState *)userData;
    if (!st || g_atomic_int_get(&st->detached)) return GST_FLOW_FLUSHING;
    GstSample *sample = gst_app_sink_try_pull_sample(sink, 0);
    if (sample) {
        if (!g_atomic_int_get(&st->detached)) {
            lwFrameBufferCaptureSample(&st->frameBuf, sample);
        }
        gst_sample_unref(sample);
    }
    return g_atomic_int_get(&st->detached) ? GST_FLOW_FLUSHING : GST_FLOW_OK;
}

static GstElement *lwCreateVideoBin(LWEngineInternalState *st, int maxW, int maxH, GstAppSink **outAppSink)
{
    if (outAppSink) *outAppSink = NULL;
    LWFrameBuffer *fb = st ? &st->frameBuf : NULL;
    GstElement *bin = gst_bin_new("lw-video-bin");
    GstElement *scale = gst_element_factory_make("videoscale", NULL);
    GstElement *scaleCapsf = gst_element_factory_make("capsfilter", NULL);
    GstElement *conv = gst_element_factory_make("videoconvert", NULL);
    GstElement *rgbCapsf = gst_element_factory_make("capsfilter", NULL);
    GstElement *appsink = gst_element_factory_make("appsink", "lw-video-appsink");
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
    if (g_object_class_find_property(G_OBJECT_GET_CLASS(scaleCapsf), "caps-change-mode")) {
        // Delayed caps-change-mode (1) avoids mid-buffer GST_FLOW_NOT_NEGOTIATED
        // or upstream reconfigure contention during adaptive HLS resolution switches.
        g_object_set(scaleCapsf, "caps-change-mode", (gint)1, NULL);
    }

    // The compositor takes these bytes as they are: see kit/LumenPicture.h.
    GstCaps *rgbCaps = gst_caps_from_string("video/x-raw,format=BGRx");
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
    cbs.new_preroll = lwVideoSinkNewPreroll;
    cbs.new_sample = lwVideoSinkNewSample;
    gst_app_sink_set_callbacks(GST_APP_SINK(appsink), &cbs, lwEngineStateRef(st), lwEngineStateDestroyNotify);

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
    if (st) {
        st->videoScaleSinkPad = GST_PAD(gst_object_ref(pad));
        st->videoScaleProbeId = gst_pad_add_probe(pad,
                                                  GST_PAD_PROBE_TYPE_EVENT_DOWNSTREAM |
                                                  GST_PAD_PROBE_TYPE_EVENT_FLUSH |
                                                  GST_PAD_PROBE_TYPE_BUFFER,
                                                  lwVideoScaleCapsProbe,
                                                  lwEngineStateRef(st),
                                                  lwEngineStateDestroyNotify);
    }
    gst_element_add_pad(bin, gst_ghost_pad_new("sink", pad));
    gst_object_unref(pad);

    if (outAppSink) {
        *outAppSink = GST_APP_SINK(gst_object_ref(appsink));
    }
    return bin;
}

static char *lwStripSubtitleMarkup(const char *data, size_t len)
{
    if (!data || len == 0) return NULL;
    char *out = (char *)malloc(len + 1);
    if (!out) return NULL;

    size_t i = 0;
    size_t o = 0;
    while (i < len) {
        unsigned char c = (unsigned char)data[i];
        if (c == '\0') {
            i++;
            continue;
        }
        // Strip ASS override blocks like {\an8} or {\i1}
        if (c == '{' && i + 1 < len && data[i + 1] == '\\') {
            size_t close = i + 2;
            while (close < len && data[close] != '}') {
                close++;
            }
            if (close < len) {
                i = close + 1;
                continue;
            }
        }
        // Handle ASS line breaks \N, \n, and hard space \h
        if (c == '\\' && i + 1 < len) {
            char nxt = data[i + 1];
            if (nxt == 'N' || nxt == 'n') {
                out[o++] = '\n';
                i += 2;
                continue;
            }
            if (nxt == 'h') {
                out[o++] = ' ';
                i += 2;
                continue;
            }
        }
        // Strip HTML / XML tags like <i>, </i>, <font ...>, converting <br> to newline
        if (c == '<' && i + 1 < len) {
            char nxt = data[i + 1];
            if (nxt == '/' || isalpha((unsigned char)nxt) || nxt == '!') {
                size_t close = i + 1;
                while (close < len && data[close] != '>') {
                    close++;
                }
                if (close < len) {
                    size_t tagLen = close - (i + 1);
                    if ((tagLen >= 2 && strncasecmp(data + i + 1, "br", 2) == 0 &&
                         (tagLen == 2 || data[i + 3] == ' ' || data[i + 3] == '/'))) {
                        out[o++] = '\n';
                    }
                    i = close + 1;
                    continue;
                }
            }
        }
        // Decode common HTML entities
        if (c == '&') {
            size_t rem = len - i;
            if (rem >= 5 && strncasecmp(data + i, "&amp;", 5) == 0) {
                out[o++] = '&'; i += 5; continue;
            }
            if (rem >= 4 && strncasecmp(data + i, "&lt;", 4) == 0) {
                out[o++] = '<'; i += 4; continue;
            }
            if (rem >= 4 && strncasecmp(data + i, "&gt;", 4) == 0) {
                out[o++] = '>'; i += 4; continue;
            }
            if (rem >= 6 && strncasecmp(data + i, "&quot;", 6) == 0) {
                out[o++] = '"'; i += 6; continue;
            }
            if (rem >= 6 && strncasecmp(data + i, "&apos;", 6) == 0) {
                out[o++] = '\''; i += 6; continue;
            }
            if (rem >= 5 && strncmp(data + i, "&#39;", 5) == 0) {
                out[o++] = '\''; i += 5; continue;
            }
            if (rem >= 6 && strncasecmp(data + i, "&nbsp;", 6) == 0) {
                out[o++] = ' '; i += 6; continue;
            }
        }
        if (c == '\r') {
            i++;
            continue;
        }
        out[o++] = (char)c;
        i++;
    }
    out[o] = '\0';

    // Trim leading/trailing whitespace
    size_t start = 0;
    while (start < o && (out[start] == ' ' || out[start] == '\t' || out[start] == '\n')) {
        start++;
    }
    size_t end = o;
    while (end > start && (out[end - 1] == ' ' || out[end - 1] == '\t' || out[end - 1] == '\n')) {
        end--;
    }
    if (start >= end) {
        free(out);
        return NULL;
    }
    if (start > 0) {
        memmove(out, out + start, end - start);
    }
    out[end - start] = '\0';
    return out;
}

static void lwTextBufferCaptureSample(LWTextBuffer *tb, GstSample *sample)
{
    if (!tb || !sample) return;
    GstBuffer *buf = gst_sample_get_buffer(sample);
    if (!buf) return;

    GstMapInfo map;
    if (!gst_buffer_map(buf, &map, GST_MAP_READ)) return;

    char *cleaned = NULL;
    if (map.data && map.size > 0 && map.size < 65536) {
        cleaned = lwStripSubtitleMarkup((const char *)map.data, map.size);
    }
    GstClockTime pts = GST_BUFFER_PTS(buf);
    GstClockTime dur = GST_BUFFER_DURATION(buf);
    gst_buffer_unmap(buf, &map);

    double ptsSec = (pts != GST_CLOCK_TIME_NONE) ? ((double)pts / (double)GST_SECOND) : -1.0;
    double durSec = (dur != GST_CLOCK_TIME_NONE && dur > 0)
        ? ((double)dur / (double)GST_SECOND)
        : LW_DEFAULT_SUBTITLE_DURATION;
    if (durSec < 0.25) durSec = 0.25;
    if (durSec > 60.0) durSec = 60.0;
    double now = lwMonotonicSeconds();

    pthread_mutex_lock(&tb->lock);
    if (tb->active) {
        free(tb->text);
        tb->text = cleaned;
        cleaned = NULL;
        tb->ptsSeconds = ptsSec;
        tb->durationSeconds = durSec;
        tb->arrivedMonotonic = now;
        tb->hasCue = (tb->text != NULL && tb->text[0] != '\0') ? YES : NO;
        tb->dirty = YES;
        tb->seq++;
    }
    pthread_mutex_unlock(&tb->lock);
    free(cleaned);
}

static GstFlowReturn lwTextSinkNewPreroll(GstAppSink *sink, gpointer userData)
{
    LWEngineInternalState *st = (LWEngineInternalState *)userData;
    if (!st || g_atomic_int_get(&st->detached)) return GST_FLOW_FLUSHING;
    GstSample *sample = gst_app_sink_try_pull_preroll(sink, 0);
    if (sample) {
        if (!g_atomic_int_get(&st->detached)) {
            lwTextBufferCaptureSample(&st->textBuf, sample);
        }
        gst_sample_unref(sample);
    }
    return g_atomic_int_get(&st->detached) ? GST_FLOW_FLUSHING : GST_FLOW_OK;
}

static GstFlowReturn lwTextSinkNewSample(GstAppSink *sink, gpointer userData)
{
    LWEngineInternalState *st = (LWEngineInternalState *)userData;
    if (!st || g_atomic_int_get(&st->detached)) return GST_FLOW_FLUSHING;
    GstSample *sample = gst_app_sink_try_pull_sample(sink, 0);
    if (sample) {
        if (!g_atomic_int_get(&st->detached)) {
            lwTextBufferCaptureSample(&st->textBuf, sample);
        }
        gst_sample_unref(sample);
    }
    return g_atomic_int_get(&st->detached) ? GST_FLOW_FLUSHING : GST_FLOW_OK;
}

static GstAppSink *lwCreateTextAppSink(LWEngineInternalState *st)
{
    GstElement *appsink = gst_element_factory_make("appsink", "lw-text-appsink");
    if (!appsink) return NULL;

    // Accept both text/x-raw,format=utf8 and text/x-raw,format=pango-markup
    // (matroskademux emits S_TEXT/UTF8 as pango-markup; lwStripSubtitleMarkup cleans tags).
    GstCaps *caps = gst_caps_from_string("text/x-raw");
    g_object_set(appsink,
                 "caps", caps,
                 "emit-signals", FALSE,
                 "max-buffers", (guint)4,
                 "drop", TRUE,
                 "sync", TRUE,
                 "enable-last-sample", FALSE,
                 NULL);
    if (caps) gst_caps_unref(caps);

    GstAppSinkCallbacks cbs;
    memset(&cbs, 0, sizeof(cbs));
    cbs.new_preroll = lwTextSinkNewPreroll;
    cbs.new_sample = lwTextSinkNewSample;
    gst_app_sink_set_callbacks(GST_APP_SINK(appsink), &cbs, lwEngineStateRef(st), lwEngineStateDestroyNotify);
    return GST_APP_SINK(appsink);
}

static void lwClearTextBuffer(LWTextBuffer *tb)
{
    if (!tb) return;
    pthread_mutex_lock(&tb->lock);
    free(tb->text);
    tb->text = NULL;
    tb->ptsSeconds = -1.0;
    tb->durationSeconds = 0.0;
    tb->arrivedMonotonic = 0.0;
    tb->hasCue = NO;
    tb->dirty = NO;
    pthread_mutex_unlock(&tb->lock);
}

static NSBitmapImageRep *lwBitmapRepFromFrame(const unsigned char *frame, int width, int height)
{
    if (!frame || width <= 0 || height <= 0) return nil;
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
    size_t count = (size_t)width * (size_t)height;
    for (size_t i = 0; i < count; i++, frame += 4, dst += 3) {
        dst[0] = frame[2];
        dst[1] = frame[1];
        dst[2] = frame[0];
    }
    return rep;
}

static void lwConfigureAddedElement(LWEngineInternalState *st, GstElement *element, BOOL forceNetworkSource)
{
    if (!element || !st || g_atomic_int_get(&st->detached)) return;

    GObjectClass *klass = G_OBJECT_GET_CLASS(element);
    if (!klass) return;

    GstElementFactory *factory = gst_element_get_factory(element);
    const gchar *klassMeta = factory
        ? gst_element_factory_get_metadata(factory, GST_ELEMENT_METADATA_KLASS)
        : NULL;
    BOOL isNetSource = forceNetworkSource || (klassMeta != NULL && strstr(klassMeta, "Source/Network") != NULL);
    BOOL isVideoDecoder = (klassMeta != NULL && strstr(klassMeta, "Decoder/Video") != NULL);

    if (isVideoDecoder) {
        GParamSpec *threadsSpec = g_object_class_find_property(klass, "max-threads");
        if (threadsSpec && (threadsSpec->flags & G_PARAM_WRITABLE) &&
            G_PARAM_SPEC_VALUE_TYPE(threadsSpec) == G_TYPE_INT) {
            g_object_set(element, "max-threads", (gint)4, NULL);
        }
        return;
    }

    if (!isNetSource) return;

    if (st->userAgentCStr && st->userAgentCStr[0]) {
        GParamSpec *uaSpec = g_object_class_find_property(klass, "user-agent");
        if (uaSpec && (uaSpec->flags & G_PARAM_WRITABLE) &&
            G_PARAM_SPEC_VALUE_TYPE(uaSpec) == G_TYPE_STRING) {
            g_object_set(element, "user-agent", st->userAgentCStr, NULL);
        }
    }

    if (st->referrerCStr && st->referrerCStr[0]) {
        GParamSpec *hdrSpec = g_object_class_find_property(klass, "extra-headers");
        if (hdrSpec && (hdrSpec->flags & G_PARAM_WRITABLE) &&
            g_type_is_a(G_PARAM_SPEC_VALUE_TYPE(hdrSpec), GST_TYPE_STRUCTURE)) {
            GstStructure *hdrs = gst_structure_new("extra-headers",
                                                   "Referer", G_TYPE_STRING, st->referrerCStr,
                                                   NULL);
            if (hdrs) {
                g_object_set(element, "extra-headers", hdrs, NULL);
                gst_structure_free(hdrs);
            }
        }
    }

    // Apply bounded network timeouts and retries across all HTTP/RTSP source elements
    // (including hlsdemux / dashdemux internal segment fetchers and curlhttpsrc whose
    // default timeout=0 and retries=-1 would otherwise block indefinitely).
    GParamSpec *timeoutSpec = g_object_class_find_property(klass, "timeout");
    if (timeoutSpec && (timeoutSpec->flags & G_PARAM_WRITABLE)) {
        GType t = G_PARAM_SPEC_VALUE_TYPE(timeoutSpec);
        if (t == G_TYPE_UINT) {
            g_object_set(element, "timeout", (guint)8, NULL);
        } else if (t == G_TYPE_INT) {
            g_object_set(element, "timeout", (gint)8, NULL);
        }
    }

    GParamSpec *retriesSpec = g_object_class_find_property(klass, "retries");
    if (retriesSpec && (retriesSpec->flags & G_PARAM_WRITABLE) &&
        G_PARAM_SPEC_VALUE_TYPE(retriesSpec) == G_TYPE_INT) {
        g_object_set(element, "retries", (gint)1, NULL);
    }

    GParamSpec *maxConnTimeSpec = g_object_class_find_property(klass, "max-connection-time");
    if (maxConnTimeSpec && (maxConnTimeSpec->flags & G_PARAM_WRITABLE) &&
        G_PARAM_SPEC_VALUE_TYPE(maxConnTimeSpec) == G_TYPE_UINT) {
        g_object_set(element, "max-connection-time", (guint)10, NULL);
    }

    GParamSpec *tcpTimeoutSpec = g_object_class_find_property(klass, "tcp-timeout");
    if (tcpTimeoutSpec && (tcpTimeoutSpec->flags & G_PARAM_WRITABLE) &&
        G_PARAM_SPEC_VALUE_TYPE(tcpTimeoutSpec) == G_TYPE_UINT64) {
        g_object_set(element, "tcp-timeout", (guint64)8000000ULL, NULL);
    }

    GParamSpec *rtspRetrySpec = g_object_class_find_property(klass, "retry");
    if (rtspRetrySpec && (rtspRetrySpec->flags & G_PARAM_WRITABLE) &&
        G_PARAM_SPEC_VALUE_TYPE(rtspRetrySpec) == G_TYPE_UINT) {
        g_object_set(element, "retry", (guint)2, NULL);
    }
}

static void lwPlaybinSourceSetup(GstElement *playbin, GstElement *source, gpointer userData)
{
    (void)playbin;
    LWEngineInternalState *st = (LWEngineInternalState *)userData;
    if (st && source) {
        BOOL alreadyDetached = (g_atomic_int_get(&st->detached) != 0);
        pthread_mutex_lock(&st->sourceLock);
        if (st->topSource) {
            gst_object_unref(st->topSource);
        }
        st->topSource = GST_ELEMENT(gst_object_ref(source));
        pthread_mutex_unlock(&st->sourceLock);
        if (alreadyDetached) {
            gst_element_set_locked_state(source, TRUE);
            return;
        }
    }
    lwConfigureAddedElement(st, source, YES);
}

static void lwPlaybinDeepElementAdded(GstBin *playbin, GstBin *subBin, GstElement *element, gpointer userData)
{
    (void)playbin;
    (void)subBin;
    lwConfigureAddedElement((LWEngineInternalState *)userData, element, NO);
}

// ---- Bounded Background Pipeline Teardown Pool & Watchdog ----

#define LW_BASE_TEARDOWN_WORKERS       1
#define LW_SLOW_TEARDOWN_WORKERS       4
#define LW_MAX_TOTAL_TEARDOWN_THREADS  8
#define LW_MAX_QUEUED_TEARDOWNS        8
#define LW_SLOW_WORKER_SPAWN_SEC       0.05
#define LW_WORKER_IDLE_EXIT_SEC        1.0
#define LW_DEFAULT_STALL_WARN_SEC      3.0

typedef struct LWTeardownNode {
    LWEngineInternalState *st;
    struct LWTeardownNode *next;
} LWTeardownNode;

typedef struct {
    BOOL inUse;
    BOOL markedStuck;
    double startedMonotonic;
    LWEngineInternalState *current;
} LWTeardownSlot;

static pthread_mutex_t gLWTeardownMutex = PTHREAD_MUTEX_INITIALIZER;
static pthread_cond_t gLWTeardownCond;
static pthread_cond_t gLWTeardownDoneCond;
static pthread_once_t gLWTeardownCondOnce = PTHREAD_ONCE_INIT;

static LWTeardownNode *gLWTeardownHead = NULL;
static LWTeardownNode *gLWTeardownTail = NULL;
static int gLWQueuedTeardowns = 0;
static int gLWActiveWorkers = 0;
static int gLWBusyWorkers = 0;
static int gLWStuckWorkers = 0;
static BOOL gLWMonitorActive = NO;
static LWTeardownSlot gLWTeardownSlots[LW_MAX_TOTAL_TEARDOWN_THREADS];
static char *gLWLastStalledWarningCStr = NULL;

static void lwInitTeardownCondsOnce(void)
{
    pthread_condattr_t attr;
    pthread_condattr_init(&attr);
    pthread_condattr_setclock(&attr, CLOCK_MONOTONIC);
    pthread_cond_init(&gLWTeardownCond, &attr);
    pthread_cond_init(&gLWTeardownDoneCond, &attr);
    pthread_condattr_destroy(&attr);
}

static void lwMonotonicDeadline(double deltaSec, struct timespec *outTs)
{
    struct timespec now;
    clock_gettime(CLOCK_MONOTONIC, &now);
    if (deltaSec < 0.0) deltaSec = 0.0;
    time_t whole = (time_t)floor(deltaSec);
    long nsec = (long)((deltaSec - (double)whole) * 1e9);
    outTs->tv_sec = now.tv_sec + whole;
    outTs->tv_nsec = now.tv_nsec + nsec;
    if (outTs->tv_nsec >= 1000000000L) {
        outTs->tv_sec += 1;
        outTs->tv_nsec -= 1000000000L;
    }
}

static double lwTeardownStallThresholdSeconds(void)
{
    const char *env = getenv("LUMEN_TV_TEARDOWN_STALL_SEC");
    if (env && env[0]) {
        double v = strtod(env, NULL);
        if (isfinite(v) && v >= 0.05 && v <= 60.0) {
            return v;
        }
    }
    return LW_DEFAULT_STALL_WARN_SEC;
}

static void lwSpawnDetachedPthread(void *(*entry)(void *), void *arg, BOOL *spawnedOut)
{
    if (spawnedOut) *spawnedOut = NO;
    pthread_attr_t attr;
    pthread_attr_init(&attr);
    pthread_attr_setdetachstate(&attr, PTHREAD_CREATE_DETACHED);
    pthread_attr_setstacksize(&attr, 1024 * 1024);
    pthread_t tid;
    int rc = pthread_create(&tid, &attr, entry, arg);
    pthread_attr_destroy(&attr);
    if (rc == 0 && spawnedOut) {
        *spawnedOut = YES;
    }
}

static void *lwTeardownWorkerMain(void *arg);
static void *lwTeardownMonitorMain(void *arg);

static void lwMaybeSpawnWorkerLocked(void)
{
    int healthyWorkers = gLWActiveWorkers - gLWStuckWorkers;
    int idleHealthy = healthyWorkers - (gLWBusyWorkers - gLWStuckWorkers);
    if (gLWQueuedTeardowns <= 0) return;
    if (idleHealthy > 0) return;
    if (gLWActiveWorkers >= LW_MAX_TOTAL_TEARDOWN_THREADS) return;

    int targetHealthy = LW_BASE_TEARDOWN_WORKERS;
    if (healthyWorkers >= LW_BASE_TEARDOWN_WORKERS) {
        double now = lwMonotonicSeconds();
        BOOL allSlow = YES;
        for (int i = 0; i < LW_MAX_TOTAL_TEARDOWN_THREADS; i++) {
            LWTeardownSlot *slot = &gLWTeardownSlots[i];
            if (!slot->inUse || slot->markedStuck) continue;
            if (!slot->current || (now - slot->startedMonotonic) < LW_SLOW_WORKER_SPAWN_SEC) {
                allSlow = NO;
                break;
            }
        }
        if (allSlow) {
            targetHealthy = LW_SLOW_TEARDOWN_WORKERS;
        }
    }
    if (healthyWorkers >= targetHealthy) return;

    int slotIdx = -1;
    for (int i = 0; i < LW_MAX_TOTAL_TEARDOWN_THREADS; i++) {
        if (!gLWTeardownSlots[i].inUse) {
            slotIdx = i;
            break;
        }
    }
    if (slotIdx < 0) return;

    gLWTeardownSlots[slotIdx].inUse = YES;
    gLWTeardownSlots[slotIdx].markedStuck = NO;
    gLWTeardownSlots[slotIdx].startedMonotonic = 0.0;
    gLWTeardownSlots[slotIdx].current = NULL;
    gLWActiveWorkers++;

    BOOL ok = NO;
    lwSpawnDetachedPthread(lwTeardownWorkerMain, (void *)(intptr_t)slotIdx, &ok);
    if (!ok) {
        gLWTeardownSlots[slotIdx].inUse = NO;
        gLWActiveWorkers--;
    }
}

static void lwMaybeStartMonitorLocked(void)
{
    if (gLWMonitorActive) return;
    if (gLWBusyWorkers <= 0 && gLWQueuedTeardowns <= 0) return;
    gLWMonitorActive = YES;
    BOOL ok = NO;
    lwSpawnDetachedPthread(lwTeardownMonitorMain, NULL, &ok);
    if (!ok) {
        gLWMonitorActive = NO;
    }
}

static void lwInspectStalledTeardownsLocked(double now)
{
    double thresh = lwTeardownStallThresholdSeconds();
    BOOL newlyStuck = NO;

    for (int i = 0; i < LW_MAX_TOTAL_TEARDOWN_THREADS; i++) {
        LWTeardownSlot *slot = &gLWTeardownSlots[i];
        if (!slot->inUse || !slot->current || slot->markedStuck) continue;
        double elapsed = now - slot->startedMonotonic;
        if (elapsed >= thresh) {
            slot->markedStuck = YES;
            gLWStuckWorkers++;
            newlyStuck = YES;

            const char *uri = (slot->current->redactedURICStr && slot->current->redactedURICStr[0])
                ? slot->current->redactedURICStr
                : "<stream>";
            char msg[1024];
            snprintf(msg, sizeof(msg),
                     "LWStreamEngine: background pipeline teardown stalled after %.1fs for %s (stuck=%d, queued=%d)",
                     elapsed, uri, gLWStuckWorkers, gLWQueuedTeardowns);
            free(gLWLastStalledWarningCStr);
            gLWLastStalledWarningCStr = strdup(msg);
            fprintf(stderr, "%s\n", msg);
        }
    }

    if (gLWQueuedTeardowns > 0) {
        lwMaybeSpawnWorkerLocked();
        if (newlyStuck) {
            pthread_cond_broadcast(&gLWTeardownCond);
        } else {
            pthread_cond_signal(&gLWTeardownCond);
        }
    }
}

static void lwMuteElementIfSupported(GstElement *el)
{
    if (!el) return;
    GObjectClass *klass = G_OBJECT_GET_CLASS(el);
    if (!klass) return;
    GParamSpec *muteSpec = g_object_class_find_property(klass, "mute");
    if (muteSpec && (muteSpec->flags & G_PARAM_WRITABLE) &&
        G_PARAM_SPEC_VALUE_TYPE(muteSpec) == G_TYPE_BOOLEAN) {
        g_object_set(el, "mute", TRUE, NULL);
    }
    GParamSpec *volSpec = g_object_class_find_property(klass, "volume");
    if (volSpec && (volSpec->flags & G_PARAM_WRITABLE) &&
        G_PARAM_SPEC_VALUE_TYPE(volSpec) == G_TYPE_DOUBLE) {
        g_object_set(el, "volume", (gdouble)0.0, NULL);
    }
}

static void lwDeactivateAdaptiveDemuxSinks(GstBin *bin)
{
    if (!bin) return;
    GstIterator *it = gst_bin_iterate_recurse(bin);
    if (!it) return;
    GPtrArray *demuxers = g_ptr_array_new_with_free_func((GDestroyNotify)gst_object_unref);
    GValue item = G_VALUE_INIT;
    BOOL done = NO;
    while (!done) {
        switch (gst_iterator_next(it, &item)) {
            case GST_ITERATOR_OK: {
                GstElement *child = GST_ELEMENT(g_value_get_object(&item));
                if (child) {
                    GstElementFactory *factory = gst_element_get_factory(child);
                    const gchar *klassMeta = factory
                        ? gst_element_factory_get_metadata(factory, GST_ELEMENT_METADATA_KLASS)
                        : NULL;
                    if (klassMeta && strstr(klassMeta, "Demuxer/Adaptive") != NULL) {
                        g_ptr_array_add(demuxers, gst_object_ref(child));
                    }
                }
                g_value_reset(&item);
                break;
            }
            case GST_ITERATOR_RESYNC:
                gst_iterator_resync(it);
                break;
            case GST_ITERATOR_ERROR:
            case GST_ITERATOR_DONE:
            default:
                done = YES;
                break;
        }
    }
    g_value_unset(&item);
    gst_iterator_free(it);

    // GStreamer 1.26 GstAdaptiveDemux (hlsdemux) calls gst_adaptive_demux_reset()
    // before parent_class->change_state(PAUSED_TO_READY) deactivates its sink pad,
    // allowing an in-flight manifest EOS event to restart updates_task after reset.
    // Deactivating the sink pad first synchronizes with GST_PAD_STREAM_LOCK and
    // prevents any late EOS from entering hlsdemux during teardown.
    for (guint i = 0; i < demuxers->len; i++) {
        GstElement *demux = (GstElement *)g_ptr_array_index(demuxers, i);
        GstPad *sinkPad = gst_element_get_static_pad(demux, "sink");
        if (sinkPad) {
            gst_pad_set_active(sinkPad, FALSE);
            gst_object_unref(sinkPad);
        }
    }
    g_ptr_array_free(demuxers, TRUE);
}

static void lwEnsureAllChildrenNull(GstBin *bin)
{
    if (!bin) return;
    for (int pass = 0; pass < 2; pass++) {
        GstIterator *it = gst_bin_iterate_recurse(bin);
        if (!it) break;
        GPtrArray *stragglers = g_ptr_array_new_with_free_func((GDestroyNotify)gst_object_unref);
        GValue item = G_VALUE_INIT;
        BOOL done = NO;
        while (!done) {
            switch (gst_iterator_next(it, &item)) {
                case GST_ITERATOR_OK: {
                    GstElement *child = GST_ELEMENT(g_value_get_object(&item));
                    if (child && (GST_STATE(child) != GST_STATE_NULL ||
                                  GST_STATE_PENDING(child) != GST_STATE_VOID_PENDING)) {
                        g_ptr_array_add(stragglers, gst_object_ref(child));
                    }
                    g_value_reset(&item);
                    break;
                }
                case GST_ITERATOR_RESYNC:
                    gst_iterator_resync(it);
                    break;
                case GST_ITERATOR_ERROR:
                case GST_ITERATOR_DONE:
                default:
                    done = YES;
                    break;
            }
        }
        g_value_unset(&item);
        gst_iterator_free(it);

        if (stragglers->len == 0) {
            g_ptr_array_free(stragglers, TRUE);
            break;
        }
        for (guint i = 0; i < stragglers->len; i++) {
            GstElement *el = (GstElement *)g_ptr_array_index(stragglers, i);
            gst_element_set_state(el, GST_STATE_NULL);
        }
        g_ptr_array_free(stragglers, TRUE);
        gst_element_set_state(GST_ELEMENT(bin), GST_STATE_NULL);
    }
}

static void lwPerformBlockingTeardown(LWEngineInternalState *st)
{
    if (!st) return;

    if (st->audioSink) {
        lwMuteElementIfSupported(st->audioSink);
    }
    if (st->playbin) {
        lwMuteElementIfSupported(st->playbin);
    }

    if (st->videoScaleSinkPad && st->videoScaleProbeId != 0) {
        gulong pid = st->videoScaleProbeId;
        st->videoScaleProbeId = 0;
        gst_pad_remove_probe(st->videoScaleSinkPad, pid);
    }
    if (st->videoAppSink) {
        GstAppSinkCallbacks empty;
        memset(&empty, 0, sizeof(empty));
        gst_app_sink_set_callbacks(st->videoAppSink, &empty, NULL, NULL);
    }
    if (st->textAppSink) {
        GstAppSinkCallbacks empty;
        memset(&empty, 0, sizeof(empty));
        gst_app_sink_set_callbacks(st->textAppSink, &empty, NULL, NULL);
    }
    if (st->playbin) {
        g_signal_handlers_disconnect_by_data(st->playbin, st);

        // Stop the upstream URI source first so souphttpsrc/filesrc halts its
        // streaming task before decodebin tears down dynamic adaptive demuxers
        // (preventing GStreamer 1.26 GstAdaptiveDemux / hlsdemux from plugging
        // and starting updates_task mid-PAUSED_TO_READY teardown).
        GstElement *src = NULL;
        pthread_mutex_lock(&st->sourceLock);
        src = st->topSource;
        st->topSource = NULL;
        pthread_mutex_unlock(&st->sourceLock);
        if (src) {
            gst_element_set_locked_state(src, TRUE);
            gst_element_set_state(src, GST_STATE_NULL);
            gst_element_set_locked_state(src, FALSE);
            gst_object_unref(src);
        }

        lwDeactivateAdaptiveDemuxSinks(GST_BIN(st->playbin));
        gst_element_set_state(st->playbin, GST_STATE_NULL);
        lwEnsureAllChildrenNull(GST_BIN(st->playbin));
    }

    if (st->bus) {
        gst_bus_set_flushing(st->bus, TRUE);
        GstMessage *msg = NULL;
        while ((msg = gst_bus_pop(st->bus)) != NULL) {
            gst_message_unref(msg);
        }
        gst_object_unref(st->bus);
        st->bus = NULL;
    }
    if (st->videoScaleSinkPad) {
        gst_object_unref(st->videoScaleSinkPad);
        st->videoScaleSinkPad = NULL;
    }
    if (st->videoAppSink) {
        gst_object_unref(st->videoAppSink);
        st->videoAppSink = NULL;
    }
    if (st->textAppSink) {
        gst_object_unref(st->textAppSink);
        st->textAppSink = NULL;
    }
    if (st->audioGate) {
        gst_object_unref(st->audioGate);
        st->audioGate = NULL;
    }
    if (st->audioSink) {
        gst_object_unref(st->audioSink);
        st->audioSink = NULL;
    }
    if (st->playbin) {
        gst_object_unref(st->playbin);
        st->playbin = NULL;
    }

    lwEngineStateUnref(st);
}

static void *lwTeardownWorkerMain(void *arg)
{
    int slotIdx = (int)(intptr_t)arg;
    pthread_once(&gLWTeardownCondOnce, lwInitTeardownCondsOnce);

    pthread_mutex_lock(&gLWTeardownMutex);
    for (;;) {
        if (!gLWTeardownHead) {
            struct timespec ts;
            lwMonotonicDeadline(LW_WORKER_IDLE_EXIT_SEC, &ts);
            int rc = pthread_cond_timedwait(&gLWTeardownCond, &gLWTeardownMutex, &ts);
            if (!gLWTeardownHead && rc == ETIMEDOUT) {
                break;
            }
            continue;
        }

        LWTeardownNode *node = gLWTeardownHead;
        gLWTeardownHead = node->next;
        if (!gLWTeardownHead) {
            gLWTeardownTail = NULL;
        }
        gLWQueuedTeardowns--;

        LWEngineInternalState *st = node->st;
        free(node);

        gLWBusyWorkers++;
        gLWTeardownSlots[slotIdx].current = st;
        gLWTeardownSlots[slotIdx].startedMonotonic = lwMonotonicSeconds();
        gLWTeardownSlots[slotIdx].markedStuck = NO;
        lwMaybeStartMonitorLocked();
        pthread_mutex_unlock(&gLWTeardownMutex);

        lwPerformBlockingTeardown(st);

        pthread_mutex_lock(&gLWTeardownMutex);
        if (gLWTeardownSlots[slotIdx].markedStuck) {
            gLWTeardownSlots[slotIdx].markedStuck = NO;
            if (gLWStuckWorkers > 0) gLWStuckWorkers--;
        }
        gLWTeardownSlots[slotIdx].current = NULL;
        gLWTeardownSlots[slotIdx].startedMonotonic = 0.0;
        if (gLWBusyWorkers > 0) gLWBusyWorkers--;
        pthread_cond_broadcast(&gLWTeardownDoneCond);
    }

    gLWTeardownSlots[slotIdx].inUse = NO;
    gLWTeardownSlots[slotIdx].current = NULL;
    gLWTeardownSlots[slotIdx].markedStuck = NO;
    if (gLWActiveWorkers > 0) gLWActiveWorkers--;
    pthread_cond_broadcast(&gLWTeardownDoneCond);
    pthread_mutex_unlock(&gLWTeardownMutex);
    return NULL;
}

static void *lwTeardownMonitorMain(void *arg)
{
    (void)arg;
    pthread_once(&gLWTeardownCondOnce, lwInitTeardownCondsOnce);

    pthread_mutex_lock(&gLWTeardownMutex);
    while (gLWBusyWorkers > 0 || gLWQueuedTeardowns > 0) {
        struct timespec ts;
        lwMonotonicDeadline(0.10, &ts);
        pthread_cond_timedwait(&gLWTeardownDoneCond, &gLWTeardownMutex, &ts);
        lwInspectStalledTeardownsLocked(lwMonotonicSeconds());
    }
    gLWMonitorActive = NO;
    pthread_mutex_unlock(&gLWTeardownMutex);
    return NULL;
}

static void lwEnqueueBackgroundTeardown(LWEngineInternalState *st)
{
    if (!st) return;
    pthread_once(&gLWTeardownCondOnce, lwInitTeardownCondsOnce);

    LWTeardownNode *node = (LWTeardownNode *)calloc(1, sizeof(LWTeardownNode));
    if (!node) {
        // Fallback only on OOM
        lwPerformBlockingTeardown(st);
        return;
    }
    node->st = st;

    pthread_mutex_lock(&gLWTeardownMutex);
    lwInspectStalledTeardownsLocked(lwMonotonicSeconds());
    if (gLWTeardownTail) {
        gLWTeardownTail->next = node;
    } else {
        gLWTeardownHead = node;
    }
    gLWTeardownTail = node;
    gLWQueuedTeardowns++;

    lwMaybeSpawnWorkerLocked();
    lwMaybeStartMonitorLocked();
    pthread_cond_signal(&gLWTeardownCond);
    pthread_mutex_unlock(&gLWTeardownMutex);
}

static void lwQueryTeardownStats(int *outQueued, int *outBusy, int *outStuck, int *outActive)
{
    pthread_once(&gLWTeardownCondOnce, lwInitTeardownCondsOnce);
    pthread_mutex_lock(&gLWTeardownMutex);
    lwInspectStalledTeardownsLocked(lwMonotonicSeconds());
    if (outQueued) *outQueued = gLWQueuedTeardowns;
    if (outBusy) *outBusy = gLWBusyWorkers;
    if (outStuck) *outStuck = gLWStuckWorkers;
    if (outActive) *outActive = gLWActiveWorkers;
    pthread_mutex_unlock(&gLWTeardownMutex);
}

// ---- Test Hook for Deterministic Wedged Stream-Lock Reproduction ----

static pthread_mutex_t gLWTestWedgeMutex = PTHREAD_MUTEX_INITIALIZER;
static pthread_cond_t gLWTestWedgeCond = PTHREAD_COND_INITIALIZER;
static pthread_cond_t gLWTestWedgeReadyCond = PTHREAD_COND_INITIALIZER;
static BOOL gLWTestWedgeReleaseFlag = NO;
static int gLWTestWedgeActiveHolders = 0;

typedef struct {
    GstPad *pad;
    BOOL locked;
} LWWedgeArg;

static void *lwTestWedgeHolderMain(void *arg)
{
    LWWedgeArg *wa = (LWWedgeArg *)arg;
    GstPad *pad = wa->pad;

    GST_PAD_STREAM_LOCK(pad);

    pthread_mutex_lock(&gLWTestWedgeMutex);
    wa->locked = YES;
    gLWTestWedgeActiveHolders++;
    pthread_cond_broadcast(&gLWTestWedgeReadyCond);
    while (!gLWTestWedgeReleaseFlag) {
        pthread_cond_wait(&gLWTestWedgeCond, &gLWTestWedgeMutex);
    }
    gLWTestWedgeActiveHolders--;
    pthread_cond_broadcast(&gLWTestWedgeReadyCond);
    pthread_mutex_unlock(&gLWTestWedgeMutex);

    GST_PAD_STREAM_UNLOCK(pad);
    gst_object_unref(pad);
    return NULL;
}

static NSString *lwTagString(const GstTagList *tags, const gchar *tagName)
{
    if (!tags || !tagName) return nil;
    gchar *val = NULL;
    if (gst_tag_list_get_string(tags, tagName, &val) && val) {
        NSString *str = lwTrimmedString([NSString stringWithUTF8String:val]);
        g_free(val);
        return str;
    }
    return nil;
}

static BOOL lwTrackArraysEqual(NSArray *a, NSArray *b)
{
    if ([a count] != [b count]) return NO;
    NSUInteger n = [a count];
    for (NSUInteger i = 0; i < n; i++) {
        LWTrackInfo *ta = [a objectAtIndex:i];
        LWTrackInfo *tb = [b objectAtIndex:i];
        if ([ta index] != [tb index]) return NO;
        if (!lwStringEqualsOrNil([ta language], [tb language])) return NO;
        if (!lwStringEqualsOrNil([ta title], [tb title])) return NO;
        if (!lwStringEqualsOrNil([ta codec], [tb codec])) return NO;
    }
    return YES;
}

// ---- LWStreamEngine ----

@interface LWStreamEngine ()
- (void)forgetFrame;
- (void)teardownPipeline;
- (BOOL)openNormalizedURI:(NSString *)normalizedURI autoPlay:(BOOL)autoPlay;
- (void)lostWith:(LWProblem)what detail:(NSString *)detail;
@end

// A channel that drops is opened again after 1, 2, 4 and 8 seconds. After that the person decides.
#define LW_MAX_RECONNECTS 4
#define LW_PLAYS_WELL_SECONDS 15.0
static double gLWStallSeconds = 12.0;
static double gLWConnectSeconds = 25.0;
static double gLWRetrySeconds = 1.0;

NSString * const LWEngineWillBeginNotification = @"LWEngineWillBegin";

@implementation LWStreamEngine

+ (void)setStallSeconds:(double)stall connectSeconds:(double)connect retrySeconds:(double)retry
{
    gLWStallSeconds = stall;
    gLWConnectSeconds = connect;
    gLWRetrySeconds = retry;
}

+ (BOOL)isGStreamerAvailable
{
    return lwEnsureGStreamer();
}

+ (NSUInteger)pendingTeardownCount
{
    int queued = 0, busy = 0;
    lwQueryTeardownStats(&queued, &busy, NULL, NULL);
    int total = queued + busy;
    return (total > 0) ? (NSUInteger)total : 0;
}

+ (NSUInteger)stuckTeardownCount
{
    int stuck = 0;
    lwQueryTeardownStats(NULL, NULL, &stuck, NULL);
    return (stuck > 0) ? (NSUInteger)stuck : 0;
}

+ (NSUInteger)activeTeardownWorkerCount
{
    int active = 0;
    lwQueryTeardownStats(NULL, NULL, NULL, &active);
    return (active > 0) ? (NSUInteger)active : 0;
}

+ (NSString *)lastStalledTeardownWarning
{
    pthread_once(&gLWTeardownCondOnce, lwInitTeardownCondsOnce);
    NSString *res = nil;
    pthread_mutex_lock(&gLWTeardownMutex);
    lwInspectStalledTeardownsLocked(lwMonotonicSeconds());
    if (gLWLastStalledWarningCStr && gLWLastStalledWarningCStr[0]) {
        res = [NSString stringWithUTF8String:gLWLastStalledWarningCStr];
    }
    pthread_mutex_unlock(&gLWTeardownMutex);
    return res;
}

+ (void)clearLastStalledTeardownWarning
{
    pthread_once(&gLWTeardownCondOnce, lwInitTeardownCondsOnce);
    pthread_mutex_lock(&gLWTeardownMutex);
    free(gLWLastStalledWarningCStr);
    gLWLastStalledWarningCStr = NULL;
    pthread_mutex_unlock(&gLWTeardownMutex);
}

+ (BOOL)waitForPendingTeardownsWithTimeout:(double)timeoutSeconds
{
    pthread_once(&gLWTeardownCondOnce, lwInitTeardownCondsOnce);
    struct timespec deadline;
    lwMonotonicDeadline(timeoutSeconds, &deadline);

    pthread_mutex_lock(&gLWTeardownMutex);
    while (gLWQueuedTeardowns > 0 || gLWBusyWorkers > 0) {
        int rc = pthread_cond_timedwait(&gLWTeardownDoneCond, &gLWTeardownMutex, &deadline);
        if (rc == ETIMEDOUT) {
            break;
        }
    }
    BOOL allDone = (gLWQueuedTeardowns == 0 && gLWBusyWorkers == 0);
    pthread_mutex_unlock(&gLWTeardownMutex);
    return allDone;
}

- (BOOL)simulateWedgedPipelineTeardownForTesting
{
    LWEngineInternalState *st = (LWEngineInternalState *)internalState;
    if (!st || !st->videoScaleSinkPad) return NO;

    LWWedgeArg wa;
    wa.pad = GST_PAD(gst_object_ref(st->videoScaleSinkPad));
    wa.locked = NO;

    pthread_mutex_lock(&gLWTestWedgeMutex);
    gLWTestWedgeReleaseFlag = NO;
    pthread_mutex_unlock(&gLWTestWedgeMutex);

    BOOL spawned = NO;
    lwSpawnDetachedPthread(lwTestWedgeHolderMain, &wa, &spawned);
    if (!spawned) {
        gst_object_unref(wa.pad);
        return NO;
    }

    pthread_mutex_lock(&gLWTestWedgeMutex);
    while (!wa.locked) {
        pthread_cond_wait(&gLWTestWedgeReadyCond, &gLWTestWedgeMutex);
    }
    pthread_mutex_unlock(&gLWTestWedgeMutex);
    return YES;
}

+ (void)releaseSimulatedWedgedTeardownsForTesting
{
    pthread_mutex_lock(&gLWTestWedgeMutex);
    gLWTestWedgeReleaseFlag = YES;
    pthread_cond_broadcast(&gLWTestWedgeCond);
    while (gLWTestWedgeActiveHolders > 0) {
        pthread_cond_wait(&gLWTestWedgeReadyCond, &gLWTestWedgeMutex);
    }
    pthread_mutex_unlock(&gLWTestWedgeMutex);
}

- (id)init
{
    self = [super init];
    if (!self) return nil;
    state = LWPlayerStopped;
    volume = 1.0;
    muted = NO;
    audioTracks = [[NSMutableArray alloc] init];
    subtitleTracks = [[NSMutableArray alloc] init];
    currentAudioTrack = 0;
    currentSubtitleTrack = -1;
    wantedAudioTrack = wantedSubtitleTrack = -1;
    return self;
}

- (void)failWith:(LWProblem)what detail:(NSString *)detail
{
    [self teardownPipeline];
    NSLog(@"Watch: %@ does not play: %@", lwRedactURLQueryParams(currentURI) ?: @"<stream>",
          detail ? lwRedactURLQueryParams(detail) : @"no detail");
    state = LWPlayerError;
    problem = what;
    waiting = NO;
    reopenOnPlay = NO;
    reconnectAt = 0.0;
    [self forgetFrame];
    [errorMessage release];
    errorMessage = [LWProblemAdvice(what, liveStream) copy];
}

// A live channel that was playing is opened again by itself. Everything else is the person's to decide.
- (void)lostWith:(LWProblem)what detail:(NSString *)detail
{
    LWEngineInternalState *st = (LWEngineInternalState *)internalState;
    if (!liveStream || !hasPlayed || !lwIsNetworkURI(currentURI) || reconnects >= LW_MAX_RECONNECTS ||
        what == LWProblemProtected || what == LWProblemWatch) {
        [self failWith:what detail:detail];
        return;
    }
    BOOL wanted = st ? st->targetPlaying : YES;
    if (wantedAudioTrack < 0) wantedAudioTrack = currentAudioTrack;
    if (wantedSubtitleTrack < 0) wantedSubtitleTrack = currentSubtitleTrack;
    [self teardownPipeline];
    waiting = NO;
    [currentSubtitleText release]; currentSubtitleText = nil;
    if (!wanted) {
        state = LWPlayerPaused;
        reopenOnPlay = YES;
        return;
    }
    NSLog(@"Watch: opening %@ again: %@", lwRedactURLQueryParams(currentURI) ?: @"<stream>",
          detail ? lwRedactURLQueryParams(detail) : @"it stopped");
    reconnectAt = lwMonotonicSeconds() + gLWRetrySeconds * (double)(1 << reconnects);
    reconnects++;
    state = LWPlayerConnecting;
}

- (void)reopen
{
    reconnectAt = 0.0;
    reopenOnPlay = NO;
    seekable = NO;
    durationSeconds = 0.0;
    positionSeconds = 0.0;
    [self openNormalizedURI:currentURI autoPlay:YES];
}

- (void)cancelDeferredOpen
{
    hasDeferredOpen = NO;
    if (deferredOpenTimer) {
        [deferredOpenTimer invalidate];
        [deferredOpenTimer release];
        deferredOpenTimer = nil;
    }
    [deferredURI release];
    deferredURI = nil;
    [deferredUserAgent release];
    deferredUserAgent = nil;
    [deferredReferrer release];
    deferredReferrer = nil;
}

- (void)teardownPipeline
{
    LWEngineInternalState *st = (LWEngineInternalState *)internalState;
    if (!st) return;
    internalState = NULL;

    // 1. Mark detached atomically so streaming-thread probes/callbacks abort immediately.
    g_atomic_int_set(&st->detached, 1);

    // 2. Silence audio output immediately using our leaf volume gate (zero playsink/IPC locks)
    //    and drop any unread bus messages on this pipeline.
    if (st->audioGate) {
        g_object_set(st->audioGate, "mute", TRUE, "volume", (gdouble)0.0, NULL);
    }
    if (st->bus) {
        gst_bus_set_flushing(st->bus, TRUE);
    }

    // 3. Deactivate and release RGB/subtitle buffers immediately under leaf mutexes
    //    so even a stalled teardown holds zero megabytes of video frames.
    pthread_mutex_lock(&st->frameBuf.lock);
    st->frameBuf.active = NO;
    st->frameBuf.dirty = NO;
    st->frameBuf.scaleCapsFilter = NULL;
    free(st->frameBuf.rgb);
    st->frameBuf.rgb = NULL;
    st->frameBuf.capacity = 0;
    pthread_mutex_unlock(&st->frameBuf.lock);

    pthread_mutex_lock(&st->textBuf.lock);
    st->textBuf.active = NO;
    st->textBuf.dirty = NO;
    st->textBuf.hasCue = NO;
    free(st->textBuf.text);
    st->textBuf.text = NULL;
    pthread_mutex_unlock(&st->textBuf.lock);

    // 4. Transfer `internalState`'s +1 strong ref to the bounded background teardown pool.
    lwEnqueueBackgroundTeardown(st);
}

// The picture is no longer the film's. Its memory stays for the next one.
- (void)forgetFrame
{
    [currentFrame release];
    currentFrame = nil;
    frameWidth = frameHeight = 0;
}

- (void)resetMediaState
{
    [self forgetFrame];
    [currentSubtitleText release]; currentSubtitleText = nil;
    [errorMessage release]; errorMessage = nil;
    [videoCodec release]; videoCodec = nil;
    [audioCodec release]; audioCodec = nil;
    [audioTracks removeAllObjects];
    [subtitleTracks removeAllObjects];
    seekable = NO;
    positionSeconds = 0.0;
    durationSeconds = 0.0;
    videoWidth = 0;
    videoHeight = 0;
    framesRendered = 0;
    currentAudioTrack = 0;
    currentSubtitleTrack = -1;
    problem = LWProblemNone;
    hasPlayed = waiting = reopenOnPlay = NO;
    reconnects = 0;
    reconnectAt = 0.0;
    wantedAudioTrack = wantedSubtitleTrack = -1;
}

- (void)dealloc
{
    [self stop];
    [currentURI release];
    [userAgent release];
    [httpReferrer release];
    [currentFrame release];
    free(framePixels);
    [currentSubtitleText release];
    [errorMessage release];
    [videoCodec release];
    [audioCodec release];
    [audioTracks release];
    [subtitleTracks release];
    [super dealloc];
}

- (NSString *)normalizedURIStringFor:(NSString *)uriOrPath problem:(LWProblem *)problemOut
{
    NSString *trimmed = lwTrimmedString(uriOrPath);
    if (!trimmed) {
        *problemOut = LWProblemNotThere;
        return nil;
    }
    if (lwIsNetworkURI(trimmed) || [[trimmed lowercaseString] hasPrefix:@"file://"]) return trimmed;
    if (![trimmed isAbsolutePath] && [trimmed rangeOfString:@"://"].location != NSNotFound) {
        *problemOut = LWProblemFormat;
        return nil;
    }

    NSString *absPath = trimmed;
    if (![absPath isAbsolutePath]) {
        absPath = [[[NSFileManager defaultManager] currentDirectoryPath] stringByAppendingPathComponent:trimmed];
    }
    const char *cpath = [absPath fileSystemRepresentation];
    gchar *guri = (cpath && cpath[0]) ? gst_filename_to_uri(cpath, NULL) : NULL;
    if (!guri) {
        *problemOut = LWProblemMissingFile;
        return nil;
    }
    NSString *res = [NSString stringWithUTF8String:guri];
    g_free(guri);
    return res;
}

- (void)applyPlaybinFlags:(GstElement *)playbin
{
    if (!playbin) return;
    // Keep TEXT enabled into our lightweight appsink so turning on subtitles
    // mid-cue immediately displays an already-active subtitle cue; rendering
    // remains gated on currentSubtitleTrack >= 0.
    gint flags = LW_GST_PLAY_FLAG_VIDEO | LW_GST_PLAY_FLAG_AUDIO | LW_GST_PLAY_FLAG_TEXT | LW_GST_PLAY_FLAG_SOFT_VOLUME;
    g_object_set(playbin, "flags", flags, NULL);
}

- (BOOL)refreshTracksFromPlaybin:(GstElement *)playbin
{
    if (!playbin) return NO;
    BOOL changed = NO;

    gint nAudio = 0;
    gint nText = 0;
    gint curAudio = -1;
    g_object_get(playbin,
                 "n-audio", &nAudio,
                 "n-text", &nText,
                 "current-audio", &curAudio,
                 NULL);

    NSMutableArray *newAudio = [NSMutableArray arrayWithCapacity:(nAudio > 0 ? (NSUInteger)nAudio : 0)];
    for (gint i = 0; i < nAudio; i++) {
        GstTagList *tags = NULL;
        g_signal_emit_by_name(playbin, "get-audio-tags", i, &tags);
        NSString *lang = lwTagString(tags, GST_TAG_LANGUAGE_CODE);
        NSString *ttl = lwTagString(tags, GST_TAG_TITLE);
        NSString *cdc = lwTagString(tags, GST_TAG_AUDIO_CODEC);
        if (tags) gst_tag_list_unref(tags);
        [newAudio addObject:[LWTrackInfo trackWithIndex:i language:lang title:ttl codec:cdc]];
        if (i == curAudio && cdc && (!audioCodec || [audioCodec length] == 0)) {
            [audioCodec release];
            audioCodec = [cdc copy];
            changed = YES;
        }
    }
    if (!lwTrackArraysEqual(audioTracks, newAudio)) {
        [audioTracks setArray:newAudio];
        changed = YES;
    }
    if (nAudio > 0 && curAudio >= 0 && curAudio < nAudio && curAudio != currentAudioTrack) {
        currentAudioTrack = curAudio;
        changed = YES;
    }

    NSMutableArray *newSubs = [NSMutableArray arrayWithCapacity:(nText > 0 ? (NSUInteger)nText : 0)];
    for (gint i = 0; i < nText; i++) {
        GstTagList *tags = NULL;
        g_signal_emit_by_name(playbin, "get-text-tags", i, &tags);
        NSString *lang = lwTagString(tags, GST_TAG_LANGUAGE_CODE);
        NSString *ttl = lwTagString(tags, GST_TAG_TITLE);
        NSString *cdc = lwTagString(tags, GST_TAG_SUBTITLE_CODEC);
        if (tags) gst_tag_list_unref(tags);
        [newSubs addObject:[LWTrackInfo trackWithIndex:i language:lang title:ttl codec:cdc]];
    }
    if (!lwTrackArraysEqual(subtitleTracks, newSubs)) {
        [subtitleTracks setArray:newSubs];
        changed = YES;
    }
    // Keep currentSubtitleTrack = -1 (Off) unless explicitly selected via -selectSubtitleTrack:
    if (currentSubtitleTrack >= (NSInteger)nText && nText > 0) {
        currentSubtitleTrack = -1;
        [self applyPlaybinFlags:playbin];
        changed = YES;
    }

    // A reconnection goes back to the sound and the captions the person had chosen.
    if (wantedAudioTrack >= 0 && nAudio > 0) {
        if (wantedAudioTrack < nAudio && wantedAudioTrack != currentAudioTrack) [self selectAudioTrack:wantedAudioTrack];
        wantedAudioTrack = -1;
    }
    if (wantedSubtitleTrack >= 0 && nText > 0) {
        if (wantedSubtitleTrack < nText) [self selectSubtitleTrack:wantedSubtitleTrack];
        wantedSubtitleTrack = -1;
    }

    return changed;
}

- (BOOL)startPipelineWithNormalizedURI:(NSString *)normalizedURI
                              autoPlay:(BOOL)autoPlay
{
    GstElement *playbin = gst_element_factory_make("playbin", "lw-tv-playbin");
    if (!playbin) {
        [self failWith:LWProblemWatch detail:@"no playbin: gstreamer1.0-plugins-base is missing"];
        return NO;
    }

    LWEngineInternalState *st = (LWEngineInternalState *)calloc(1, sizeof(LWEngineInternalState));
    if (!st) {
        gst_object_unref(playbin);
        [self failWith:LWProblemWatch detail:@"out of memory"];
        return NO;
    }

    st->refCount = 1;
    st->detached = 0;
    pthread_mutex_init(&st->sourceLock, NULL);
    pthread_mutex_init(&st->frameBuf.lock, NULL);
    st->frameBuf.active = YES;
    pthread_mutex_init(&st->textBuf.lock, NULL);
    st->textBuf.active = YES;
    st->textBuf.ptsSeconds = -1.0;

    st->playbin = playbin;
    st->targetPlaying = autoPlay;
    st->durationDirty = YES;
    st->seekingDirty = YES;
    st->tracksDirty = YES;
    st->videoHidden = videoHidden;
    st->hiddenFrameAt = GST_CLOCK_TIME_NONE;
    st->lastPollMonotonic = lastProgress = lwMonotonicSeconds();
    playingSince = 0.0;
    waiting = NO;
    if (userAgent) st->userAgentCStr = strdup([userAgent UTF8String]);
    if (httpReferrer) st->referrerCStr = strdup([httpReferrer UTF8String]);
    NSString *redacted = lwRedactURLQueryParams(normalizedURI);
    if (redacted) st->redactedURICStr = strdup([redacted UTF8String]);

    GstElement *vbin = lwCreateVideoBin(st, LW_VIDEO_MAX_WIDTH, LW_VIDEO_MAX_HEIGHT, &st->videoAppSink);
    if (!vbin) {
        internalState = st;
        [self failWith:LWProblemWatch detail:@"could not make the video sink"];
        return NO;
    }
    g_object_set(playbin, "video-sink", vbin, NULL);

    GstElement *abin = lwCreateAudioBin(&st->audioGate, &st->audioSink);
    if (abin) {
        GstPad *pad = gst_element_get_static_pad(abin, "sink");
        if (pad) {
            gst_pad_add_probe(pad, GST_PAD_PROBE_TYPE_BUFFER, lwAudioArrivedProbe,
                              lwEngineStateRef(st), lwEngineStateDestroyNotify);
            gst_object_unref(pad);
        }
        g_object_set(playbin, "audio-sink", abin, NULL);
    }

    GstAppSink *tsink = lwCreateTextAppSink(st);
    if (tsink) {
        g_object_set(playbin, "text-sink", tsink, NULL);
        st->textAppSink = GST_APP_SINK(gst_object_ref(tsink));
    }

    [self applyPlaybinFlags:playbin];
    g_object_set(playbin,
                 "uri", [normalizedURI UTF8String],
                 "volume", volume,
                 "mute", muted ? TRUE : FALSE,
                 NULL);

    g_signal_connect_data(playbin, "source-setup",
                          G_CALLBACK(lwPlaybinSourceSetup),
                          lwEngineStateRef(st), lwEngineStateClosureNotify, 0);
    g_signal_connect_data(playbin, "deep-element-added",
                          G_CALLBACK(lwPlaybinDeepElementAdded),
                          lwEngineStateRef(st), lwEngineStateClosureNotify, 0);

    st->bus = gst_element_get_bus(playbin);
    internalState = st;
    state = autoPlay ? LWPlayerConnecting : LWPlayerPaused;

    GstState targetState = autoPlay ? GST_STATE_PLAYING : GST_STATE_PAUSED;
    GstStateChangeReturn ret = gst_element_set_state(playbin, targetState);
    if (ret == GST_STATE_CHANGE_FAILURE) {
        LWProblem what = lwIsNetworkURI(normalizedURI) ? LWProblemNotThere : LWProblemDamaged;
        NSString *detail = nil;
        GstMessage *msg = st->bus ? gst_bus_pop_filtered(st->bus, GST_MESSAGE_ERROR) : NULL;
        if (msg) {
            GError *err = NULL;
            gchar *dbg = NULL;
            gst_message_parse_error(msg, &err, &dbg);
            what = lwProblemForMessage(msg, err, dbg, lwIsNetworkURI(normalizedURI));
            if (err && err->message) detail = [NSString stringWithUTF8String:err->message];
            if (err) g_error_free(err);
            g_free(dbg);
            gst_message_unref(msg);
        }
        [self lostWith:what detail:detail];
        return state != LWPlayerError;
    }

    return YES;
}

- (void)tryMaterializeDeferredOpen
{
    if (!hasDeferredOpen || !deferredURI) return;

    int queued = 0, busy = 0, stuck = 0, active = 0;
    lwQueryTeardownStats(&queued, &busy, &stuck, &active);

    if (stuck >= LW_MAX_TOTAL_TEARDOWN_THREADS && queued >= LW_MAX_QUEUED_TEARDOWNS) {
        [self cancelDeferredOpen];
        [self failWith:LWProblemWatch detail:@"every teardown worker is stuck"];
        return;
    }

    if (queued >= LW_MAX_QUEUED_TEARDOWNS) {
        return;
    }

    NSString *normURI = [deferredURI retain];
    BOOL autoPlay = deferredAutoPlay;
    [self cancelDeferredOpen];
    [self startPipelineWithNormalizedURI:normURI autoPlay:autoPlay];
    [normURI release];
}

- (void)deferredOpenTimerFired:(NSTimer *)timer
{
    (void)timer;
    [self tryMaterializeDeferredOpen];
    if (!hasDeferredOpen && deferredOpenTimer) {
        [deferredOpenTimer invalidate];
        [deferredOpenTimer release];
        deferredOpenTimer = nil;
    }
}

- (BOOL)openURI:(NSString *)uriOrPath
      userAgent:(NSString *)ua
       referrer:(NSString *)ref
         isLive:(BOOL)isLive
       autoPlay:(BOOL)autoPlay
{
    [self cancelDeferredOpen];
    [self teardownPipeline];
    [self resetMediaState];

    [currentURI release];
    currentURI = [lwTrimmedString(uriOrPath) copy];
    [userAgent release];
    userAgent = [lwTrimmedString(ua) copy];
    [httpReferrer release];
    httpReferrer = [lwTrimmedString(ref) copy];
    liveStream = isLive;

    if (!lwEnsureGStreamer()) {
        [self failWith:LWProblemWatch detail:@"GStreamer did not start"];
        return NO;
    }

    LWProblem unusable = LWProblemNone;
    NSString *normalizedURI = [self normalizedURIStringFor:uriOrPath problem:&unusable];
    if (!normalizedURI) {
        [self failWith:unusable detail:@"not an address Watch can open"];
        return NO;
    }
    return [self openNormalizedURI:normalizedURI autoPlay:autoPlay];
}

- (BOOL)openNormalizedURI:(NSString *)normalizedURI autoPlay:(BOOL)autoPlay
{
    [[NSNotificationCenter defaultCenter] postNotificationName:LWEngineWillBeginNotification object:self];
    int queued = 0, busy = 0, stuck = 0, active = 0;
    lwQueryTeardownStats(&queued, &busy, &stuck, &active);

    if (stuck >= LW_MAX_TOTAL_TEARDOWN_THREADS) {
        [self failWith:LWProblemWatch detail:@"every teardown worker is stuck"];
        return NO;
    }

    // Bound pending teardowns: if the background queue is temporarily full during an
    // uncoalesced rapid switch burst, record only the latest URI and materialize it
    // as soon as a slot frees without piling up intermediate pipelines.
    if (queued >= LW_MAX_QUEUED_TEARDOWNS) {
        deferredURI = [normalizedURI copy];
        deferredUserAgent = [userAgent copy];
        deferredReferrer = [httpReferrer copy];
        deferredIsLive = liveStream;
        deferredAutoPlay = autoPlay;
        hasDeferredOpen = YES;
        state = autoPlay ? LWPlayerConnecting : LWPlayerPaused;
        deferredOpenTimer = [[NSTimer timerWithTimeInterval:0.012
                                                     target:self
                                                   selector:@selector(deferredOpenTimerFired:)
                                                   userInfo:nil
                                                    repeats:YES] retain];
        [[NSRunLoop currentRunLoop] addTimer:deferredOpenTimer forMode:NSDefaultRunLoopMode];
        [[NSRunLoop currentRunLoop] addTimer:deferredOpenTimer forMode:NSRunLoopCommonModes];
        return YES;
    }

    return [self startPipelineWithNormalizedURI:normalizedURI autoPlay:autoPlay];
}

- (void)play
{
    [[NSNotificationCenter defaultCenter] postNotificationName:LWEngineWillBeginNotification object:self];
    if (hasDeferredOpen) {
        deferredAutoPlay = YES;
        state = LWPlayerConnecting;
        [self tryMaterializeDeferredOpen];
        return;
    }

    if (reopenOnPlay) {
        [self reopen];
        return;
    }

    LWEngineInternalState *st = (LWEngineInternalState *)internalState;
    if (!st || !st->playbin || state == LWPlayerError) return;

    lastProgress = lwMonotonicSeconds();
    st->targetPlaying = YES;
    st->bufferingPaused = NO;
    if (st->ended && !liveStream && seekable) {
        [self seekToSeconds:0.0];
        st->ended = NO;
    }

    GstStateChangeReturn ret = gst_element_set_state(st->playbin, GST_STATE_PLAYING);
    if (ret == GST_STATE_CHANGE_FAILURE) {
        [self lostWith:(lwIsNetworkURI(currentURI) ? LWProblemNotThere : LWProblemDamaged) detail:@"it would not start"];
        return;
    }
    if (ret == GST_STATE_CHANGE_SUCCESS || state == LWPlayerPaused) {
        state = LWPlayerPlaying;
    }
}

- (void)pause
{
    if (hasDeferredOpen) {
        deferredAutoPlay = NO;
        state = LWPlayerPaused;
        return;
    }
    if (reconnectAt > 0.0) {
        reconnectAt = 0.0;
        reopenOnPlay = YES;
        state = LWPlayerPaused;
        return;
    }

    LWEngineInternalState *st = (LWEngineInternalState *)internalState;
    if (!st || !st->playbin || state == LWPlayerError) return;

    st->targetPlaying = NO;
    st->bufferingPaused = NO;
    waiting = NO;
    gst_element_set_state(st->playbin, GST_STATE_PAUSED);
    state = LWPlayerPaused;
}

- (void)togglePlayPause
{
    LWEngineInternalState *st = (LWEngineInternalState *)internalState;
    if (state == LWPlayerPlaying ||
        (state == LWPlayerConnecting && ((st && st->targetPlaying) || (hasDeferredOpen && deferredAutoPlay) || reconnectAt > 0.0))) {
        [self pause];
    } else {
        [self play];
    }
}

- (void)stop
{
    [self cancelDeferredOpen];
    [self teardownPipeline];
    [self resetMediaState];
    state = LWPlayerStopped;
}

- (BOOL)seekToSeconds:(double)seconds accurate:(BOOL)accurate
{
    if (!isfinite(seconds)) return NO;
    LWEngineInternalState *st = (LWEngineInternalState *)internalState;
    if (!st || !st->playbin || state == LWPlayerError || state == LWPlayerStopped) return NO;

    if (seconds < 0.0) seconds = 0.0;
    if (durationSeconds > 0.2 && seconds > durationSeconds - 0.05) {
        seconds = durationSeconds - 0.05;
    } else if (durationSeconds > 0.0 && seconds > durationSeconds) {
        seconds = durationSeconds;
    }

    gint64 targetNs = (gint64)(seconds * (double)GST_SECOND);
    GstSeekFlags flags = GST_SEEK_FLAG_FLUSH | (accurate ? GST_SEEK_FLAG_ACCURATE : GST_SEEK_FLAG_KEY_UNIT);
    if (gst_element_seek_simple(st->playbin, GST_FORMAT_TIME, flags, targetNs)) {
        positionSeconds = seconds;
        st->lastPosQueryTs = 0.0;
        st->ended = NO;
        lwClearTextBuffer(&st->textBuf);
        if (currentSubtitleText) {
            [currentSubtitleText release];
            currentSubtitleText = nil;
        }
        return YES;
    }
    return NO;
}

- (BOOL)seekToSeconds:(double)seconds
{
    return [self seekToSeconds:seconds accurate:NO];
}

- (BOOL)seekAccuratelyToSeconds:(double)seconds
{
    return [self seekToSeconds:seconds accurate:YES];
}

- (BOOL)seekByDelta:(double)deltaSeconds
{
    return [self seekToSeconds:(positionSeconds + deltaSeconds)];
}

- (void)setVolume:(double)vol
{
    if (vol < 0.0) vol = 0.0;
    if (vol > 1.0) vol = 1.0;
    volume = vol;
    LWEngineInternalState *st = (LWEngineInternalState *)internalState;
    if (st && st->playbin) {
        g_object_set(st->playbin, "volume", volume, NULL);
    }
}

- (double)volume
{
    return volume;
}

- (void)setMuted:(BOOL)flag
{
    muted = flag;
    LWEngineInternalState *st = (LWEngineInternalState *)internalState;
    if (st && st->playbin) {
        g_object_set(st->playbin, "mute", muted ? TRUE : FALSE, NULL);
    }
}

- (BOOL)isMuted
{
    return muted;
}

- (NSArray *)audioTracks
{
    return [NSArray arrayWithArray:audioTracks];
}

- (NSInteger)currentAudioTrack
{
    return currentAudioTrack;
}

- (void)selectAudioTrack:(NSInteger)trackIndex
{
    if (trackIndex < 0) return;
    currentAudioTrack = trackIndex;
    LWEngineInternalState *st = (LWEngineInternalState *)internalState;
    if (st && st->playbin) {
        g_object_set(st->playbin, "current-audio", (gint)trackIndex, NULL);
        st->tracksDirty = YES;
    }
}

- (NSArray *)subtitleTracks
{
    return [NSArray arrayWithArray:subtitleTracks];
}

- (NSInteger)currentSubtitleTrack
{
    return currentSubtitleTrack;
}

- (void)selectSubtitleTrack:(NSInteger)trackIndex
{
    if (trackIndex < 0) {
        currentSubtitleTrack = -1;
    } else {
        currentSubtitleTrack = trackIndex;
    }

    if (currentSubtitleText) {
        [currentSubtitleText release];
        currentSubtitleText = nil;
    }

    LWEngineInternalState *st = (LWEngineInternalState *)internalState;
    if (st && st->playbin) {
        [self applyPlaybinFlags:st->playbin];
        if (currentSubtitleTrack >= 0) {
            gint activeText = -1;
            g_object_get(st->playbin, "current-text", &activeText, NULL);
            if (activeText != (gint)currentSubtitleTrack) {
                lwClearTextBuffer(&st->textBuf);
                g_object_set(st->playbin, "current-text", (gint)currentSubtitleTrack, NULL);
                if (seekable && !liveStream && (state == LWPlayerPlaying || state == LWPlayerPaused)) {
                    [self seekToSeconds:positionSeconds];
                }
            } else {
                pthread_mutex_lock(&st->textBuf.lock);
                if (st->textBuf.hasCue) {
                    st->textBuf.dirty = YES;
                }
                pthread_mutex_unlock(&st->textBuf.lock);
            }
        }
    }
}

- (BOOL)poll
{
    return [self pollEvents] != LWEnginePollNone;
}

- (LWEnginePollFlags)pollEvents
{
    if (hasDeferredOpen) {
        [self tryMaterializeDeferredOpen];
    }
    double now = lwMonotonicSeconds();
    if (reconnectAt > 0.0) {
        if (now < reconnectAt) return LWEnginePollNone;
        [self reopen];
        return LWEnginePollState;
    }
    LWEngineInternalState *st = (LWEngineInternalState *)internalState;
    if (!st || !st->playbin || !st->bus) return LWEnginePollNone;

    LWEnginePollFlags flags = LWEnginePollNone;
    double dt = (st->lastPollMonotonic > 0.0) ? (now - st->lastPollMonotonic) : 0.0;
    if (dt < 0.0) dt = 0.0;
    st->lastPollMonotonic = now;

    gint arrived = g_atomic_int_get(&st->mediaCount);
    if (arrived != st->seenMediaCount || dt > 2.0) {
        // After a long gap, such as sleep, everything gets a fresh chance to arrive.
        st->seenMediaCount = arrived;
        lastProgress = now;
        if (state == LWPlayerPlaying && arrived > 0) {
            hasPlayed = YES;
            if (playingSince <= 0.0) playingSince = now;
            if (now - playingSince >= LW_PLAYS_WELL_SECONDS) reconnects = 0;
        }
    }

    GstMessage *msg = NULL;
    int msgBudget = 128;
    while (msgBudget-- > 0 && (msg = gst_bus_pop(st->bus)) != NULL) {
        switch (GST_MESSAGE_TYPE(msg)) {
            case GST_MESSAGE_ERROR: {
                GError *err = NULL;
                gchar *dbg = NULL;
                gst_message_parse_error(msg, &err, &dbg);
                NSString *detail = (err && err->message) ? [NSString stringWithUTF8String:err->message] : nil;
                LWProblem what = lwProblemForMessage(msg, err, dbg, lwIsNetworkURI(currentURI));
                if (what == LWProblemOffline && lwIsLoopbackURI(currentURI)) what = LWProblemNotThere;
                if (err) g_error_free(err);
                g_free(dbg);
                gst_message_unref(msg);
                [self lostWith:what detail:detail];
                return LWEnginePollState;
            }
            case GST_MESSAGE_EOS: {
                if (liveStream && durationSeconds <= 0.0 && lwIsNetworkURI(currentURI)) {
                    // A broadcast has no end: the other side hung up.
                    gst_message_unref(msg);
                    [self lostWith:LWProblemNotThere detail:@"the channel ended"];
                    return LWEnginePollState;
                }
                st->ended = YES;
                st->targetPlaying = NO;
                st->bufferingPaused = NO;
                if (!liveStream && durationSeconds > 0.0) {
                    positionSeconds = durationSeconds;
                }
                gst_element_set_state(st->playbin, GST_STATE_PAUSED);
                if (state != LWPlayerPaused) {
                    state = LWPlayerPaused;
                    flags |= LWEnginePollState;
                }
                break;
            }
            case GST_MESSAGE_STATE_CHANGED: {
                if (GST_MESSAGE_SRC(msg) == GST_OBJECT(st->playbin)) {
                    GstState oldS = GST_STATE_VOID_PENDING;
                    GstState newS = GST_STATE_VOID_PENDING;
                    GstState pendS = GST_STATE_VOID_PENDING;
                    gst_message_parse_state_changed(msg, &oldS, &newS, &pendS);
                    (void)oldS;
                    if (newS == GST_STATE_PLAYING) {
                        if (!st->bufferingPaused && state != LWPlayerPlaying) {
                            state = LWPlayerPlaying;
                            flags |= LWEnginePollState;
                        }
                        st->seekingDirty = YES;
                        st->tracksDirty = YES;
                    } else if (newS == GST_STATE_PAUSED && pendS == GST_STATE_VOID_PENDING) {
                        if (!st->bufferingPaused && !st->targetPlaying && state != LWPlayerPaused) {
                            state = LWPlayerPaused;
                            flags |= LWEnginePollState;
                        }
                        st->seekingDirty = YES;
                        st->tracksDirty = YES;
                    }
                }
                break;
            }
            case GST_MESSAGE_BUFFERING: {
                gint percent = 100;
                gst_message_parse_buffering(msg, &percent);
                lastProgress = now;
                GstBufferingMode mode = GST_BUFFERING_STREAM;
                gst_message_parse_buffering_stats(msg, &mode, NULL, NULL, NULL);
                if (!liveStream && mode != GST_BUFFERING_LIVE) {
                    if (percent < 100) {
                        if (st->targetPlaying && !st->bufferingPaused) {
                            st->bufferingPaused = YES;
                            gst_element_set_state(st->playbin, GST_STATE_PAUSED);
                        }
                    } else {
                        if (st->bufferingPaused) {
                            st->bufferingPaused = NO;
                            if (st->targetPlaying) {
                                gst_element_set_state(st->playbin, GST_STATE_PLAYING);
                            }
                        }
                    }
                }
                break;
            }
            case GST_MESSAGE_TAG: {
                GstTagList *tags = NULL;
                gst_message_parse_tag(msg, &tags);
                if (tags) {
                    NSString *vc = lwTagString(tags, GST_TAG_VIDEO_CODEC);
                    if (vc && !lwStringEqualsOrNil(vc, videoCodec)) {
                        [videoCodec release];
                        videoCodec = [vc copy];
                        flags |= LWEnginePollState;
                    }
                    NSString *ac = lwTagString(tags, GST_TAG_AUDIO_CODEC);
                    if (ac && !lwStringEqualsOrNil(ac, audioCodec)) {
                        [audioCodec release];
                        audioCodec = [ac copy];
                        flags |= LWEnginePollState;
                    }
                    gst_tag_list_unref(tags);
                    st->tracksDirty = YES;
                }
                break;
            }
            case GST_MESSAGE_DURATION_CHANGED:
                st->durationDirty = YES;
                st->seekingDirty = YES;
                break;
            case GST_MESSAGE_STREAM_START:
            case GST_MESSAGE_ASYNC_DONE:
                st->durationDirty = YES;
                st->seekingDirty = YES;
                st->tracksDirty = YES;
                st->lastPosQueryTs = 0.0;
                break;
            default:
                break;
        }
        if (msg) gst_message_unref(msg);
    }

    if (st->targetPlaying && !st->ended && lwIsNetworkURI(currentURI)) {
        double idle = now - lastProgress;
        if (idle > (hasPlayed ? gLWStallSeconds : gLWConnectSeconds)) {
            [self lostWith:LWProblemSlow detail:[NSString stringWithFormat:@"nothing arrived for %.0f seconds", idle]];
            return LWEnginePollState;
        }
        BOOL late = (state == LWPlayerPlaying && idle > MIN(2.5, gLWStallSeconds * 0.5));
        if (late != waiting) {
            waiting = late;
            flags |= LWEnginePollState;
        }
    }

    if (st->seekingDirty && (state == LWPlayerPlaying || state == LWPlayerPaused)) {
        GstQuery *sq = gst_query_new_seeking(GST_FORMAT_TIME);
        if (sq) {
            if (gst_element_query(st->playbin, sq)) {
                gboolean isSeekable = FALSE;
                gst_query_parse_seeking(sq, NULL, &isSeekable, NULL, NULL);
                BOOL nextSeekable = isSeekable ? YES : NO;
                if (nextSeekable != seekable) {
                    seekable = nextSeekable;
                    flags |= LWEnginePollState;
                }
                st->seekingDirty = NO;
            }
            gst_query_unref(sq);
        }
    }

    if (st->tracksDirty || (now - st->lastTrackCheckTs) >= 1.0) {
        st->tracksDirty = NO;
        st->lastTrackCheckTs = now;
        if ([self refreshTracksFromPlaybin:st->playbin]) {
            flags |= LWEnginePollState;
        }
    }

    // Take the newest picture. The decoder's thread gets the old one's memory to fill next.
    {
        int w = 0, h = 0, natW = 0, natH = 0;
        uint64_t total = 0;

        pthread_mutex_lock(&st->frameBuf.lock);
        if (st->frameBuf.dirty && st->frameBuf.rgb && st->frameBuf.width > 0 && st->frameBuf.height > 0) {
            w = st->frameBuf.width;
            h = st->frameBuf.height;
            natW = (st->frameBuf.nativeWidth > 0) ? st->frameBuf.nativeWidth : w;
            natH = (st->frameBuf.nativeHeight > 0) ? st->frameBuf.nativeHeight : h;
            total = st->frameBuf.framesReceived;
            unsigned char *taken = st->frameBuf.rgb;
            size_t capacity = st->frameBuf.capacity;
            st->frameBuf.rgb = framePixels;
            st->frameBuf.capacity = frameCapacity;
            framePixels = taken;
            frameCapacity = capacity;
            st->frameBuf.dirty = NO;
        }
        pthread_mutex_unlock(&st->frameBuf.lock);

        if (w > 0) {
            [currentFrame release];
            currentFrame = nil;
            frameWidth = w;
            frameHeight = h;
            frameSerial++;
            if (natW != videoWidth || natH != videoHeight) {
                videoWidth = natW;
                videoHeight = natH;
                flags |= LWEnginePollState;
            }
            framesRendered = total;
            flags |= LWEnginePollFrame;
        }
    }

    // Drain subtitle cue buffer & handle expiry (keep textBuf tracking while hidden)
    {
        NSString *nextSub = nil;
        BOOL subUpdate = NO;

        pthread_mutex_lock(&st->textBuf.lock);
        if (st->textBuf.hasCue) {
            if (state == LWPlayerPaused) {
                st->textBuf.arrivedMonotonic += dt;
            } else if ((now - st->textBuf.arrivedMonotonic) >= st->textBuf.durationSeconds) {
                free(st->textBuf.text);
                st->textBuf.text = NULL;
                st->textBuf.hasCue = NO;
                st->textBuf.dirty = YES;
            }
        }
        if (currentSubtitleTrack >= 0) {
            if (st->textBuf.dirty) {
                st->textBuf.dirty = NO;
                subUpdate = YES;
                if (st->textBuf.hasCue && st->textBuf.text && st->textBuf.text[0]) {
                    nextSub = [NSString stringWithUTF8String:st->textBuf.text];
                }
            }
        }
        pthread_mutex_unlock(&st->textBuf.lock);

        if (currentSubtitleTrack < 0) {
            if (currentSubtitleText != nil) {
                [currentSubtitleText release];
                currentSubtitleText = nil;
                flags |= LWEnginePollFrame | LWEnginePollCaption;
            }
        } else if (subUpdate && !lwStringEqualsOrNil(nextSub, currentSubtitleText)) {
            [currentSubtitleText release];
            currentSubtitleText = [nextSub copy];
            flags |= LWEnginePollFrame | LWEnginePollCaption;
        }
    }

    // Throttled position & duration query (~6 Hz)
    if (st->lastPosQueryTs == 0.0 || (now - st->lastPosQueryTs) >= 0.16) {
        st->lastPosQueryTs = now;

        if (st->durationDirty || (!liveStream && durationSeconds <= 0.0)) {
            gint64 durNs = GST_CLOCK_TIME_NONE;
            if (gst_element_query_duration(st->playbin, GST_FORMAT_TIME, &durNs) &&
                durNs > 0 && (GstClockTime)durNs != GST_CLOCK_TIME_NONE) {
                double d = (double)durNs / (double)GST_SECOND;
                st->durationDirty = NO;
                long long oldSec = (long long)floor(durationSeconds);
                long long newSec = (long long)floor(d);
                BOOL wasUnset = (durationSeconds <= 0.0 && d > 0.0);
                durationSeconds = d;
                if (wasUnset) {
                    flags |= (LWEnginePollState | LWEnginePollPosition);
                } else if (oldSec != newSec) {
                    flags |= LWEnginePollPosition;
                }
            }
        }

        if (!st->ended) {
            gint64 posNs = GST_CLOCK_TIME_NONE;
            if (gst_element_query_position(st->playbin, GST_FORMAT_TIME, &posNs) &&
                posNs >= 0 && (GstClockTime)posNs != GST_CLOCK_TIME_NONE) {
                double p = (double)posNs / (double)GST_SECOND;
                if (durationSeconds > 0.0 && p > durationSeconds) {
                    p = durationSeconds;
                }
                long long oldSec = (long long)floor(positionSeconds);
                long long newSec = (long long)floor(p);
                positionSeconds = p;
                if (oldSec != newSec) {
                    flags |= LWEnginePollPosition;
                }
            }
        }
    }

    return flags;
}

- (NSString *)currentURI { return currentURI; }
- (LWPlayerState)state { return state; }
- (BOOL)isPlaying { return state == LWPlayerPlaying; }
- (BOOL)isPaused { return state == LWPlayerPaused; }
- (BOOL)isConnecting { return state == LWPlayerConnecting; }
- (BOOL)isLiveStream { return liveStream; }
- (BOOL)isSeekable { return seekable; }
- (double)positionSeconds { return positionSeconds; }
- (double)durationSeconds { return durationSeconds; }
- (int)videoWidth { return videoWidth; }
- (int)videoHeight { return videoHeight; }
- (unsigned long long)framesRendered { return framesRendered; }
- (NSBitmapImageRep *)currentFrame
{
    if (!currentFrame && frameWidth > 0) currentFrame = [lwBitmapRepFromFrame(framePixels, frameWidth, frameHeight) retain];
    return currentFrame;
}
- (const unsigned char *)framePixels { return frameWidth > 0 ? framePixels : NULL; }
- (int)frameWidth { return frameWidth; }
- (int)frameHeight { return frameHeight; }
- (unsigned long long)frameSerial { return frameSerial; }
- (NSString *)currentSubtitleText { return currentSubtitleText; }
- (LWProblem)problem { return problem; }
- (NSString *)errorMessage { return errorMessage; }
- (BOOL)isReconnecting { return state == LWPlayerConnecting && reconnects > 0; }
- (BOOL)isWaiting { return waiting; }
- (void)setVideoHidden:(BOOL)hidden
{
    if (hidden == videoHidden) return;
    videoHidden = hidden;
    LWEngineInternalState *st = (LWEngineInternalState *)internalState;
    if (st) g_atomic_int_set(&st->videoHidden, hidden ? 1 : 0);
}
- (NSString *)videoCodec { return videoCodec; }
- (NSString *)audioCodec { return audioCodec; }

@end

// ---- LWStreamRecorder ----

static unsigned long gLWRecorderSeq = 1;

static NSString *lwSanitizeFilenameComponent(NSString *raw)
{
    NSString *trimmed = lwTrimmedString(raw);
    if (!trimmed) return @"Channel";

    const char *utf8 = [trimmed UTF8String];
    if (!utf8 || !utf8[0]) return @"Channel";

    NSMutableString *out = [NSMutableString stringWithCapacity:48];
    BOOL lastSep = NO;
    for (size_t i = 0; utf8[i] != '\0' && [out length] < 48; i++) {
        unsigned char c = (unsigned char)utf8[i];
        if (isalnum(c)) {
            [out appendFormat:@"%c", (char)c];
            lastSep = NO;
        } else if (c == ' ' || c == '-' || c == '_') {
            if (!lastSep && [out length] > 0) {
                [out appendString:@"-"];
                lastSep = YES;
            }
        }
    }
    while ([out hasSuffix:@"-"]) {
        [out deleteCharactersInRange:NSMakeRange([out length] - 1, 1)];
    }
    return ([out length] > 0) ? (NSString *)out : @"Channel";
}

static unsigned long long lwStatFileBytes(NSString *path)
{
    if (!path) return 0;
    const char *cpath = [path fileSystemRepresentation];
    if (!cpath || !cpath[0]) return 0;
    struct stat st;
    if (stat(cpath, &st) == 0 && st.st_size > 0) {
        return (unsigned long long)st.st_size;
    }
    return 0;
}

#define LW_STDERR_KEPT 4096

@implementation LWStreamRecorder

- (id)init
{
    if ((self = [super init])) {
        minimumFreeBytes = 256ULL * 1024ULL * 1024ULL;
        stderrTail = [[NSMutableData alloc] init];
    }
    return self;
}

- (void)setMinimumFreeBytes:(unsigned long long)bytes { minimumFreeBytes = bytes; }

- (BOOL)hasRoomIn:(NSString *)directory
{
    struct statvfs fs;
    if (statvfs([directory fileSystemRepresentation], &fs) != 0) return YES;
    return (unsigned long long)fs.f_bavail * (unsigned long long)fs.f_frsize >= minimumFreeBytes;
}

// ffmpeg writes a line for every bad packet. Left unread, the pipe fills and ffmpeg waits there for good.
- (void)drainErrors
{
    int fd = stderrPipe ? [[stderrPipe fileHandleForReading] fileDescriptor] : -1;
    if (fd < 0) return;
    char buf[4096];
    ssize_t got;
    for (int i = 0; i < 64 && (got = read(fd, buf, sizeof(buf))) > 0; i++) {
        [stderrTail appendBytes:buf length:(NSUInteger)got];
        if ([stderrTail length] > LW_STDERR_KEPT) {
            [stderrTail replaceBytesInRange:NSMakeRange(0, [stderrTail length] - LW_STDERR_KEPT) withBytes:NULL length:0];
        }
    }
}

- (void)endTask
{
    if (recordTask && [recordTask isRunning]) {
        [recordTask interrupt];
        for (int i = 0; i < 40 && [recordTask isRunning]; i++) {
            usleep(20000);
        }
        if ([recordTask isRunning]) {
            [recordTask terminate];
            for (int i = 0; i < 25 && [recordTask isRunning]; i++) {
                usleep(20000);
            }
        }
        if ([recordTask isRunning]) {
            kill((pid_t)[recordTask processIdentifier], SIGKILL);
        }
        [recordTask waitUntilExit];
    }
}

- (void)letGoOfTask
{
    [recordTask release];
    recordTask = nil;
    [[stderrPipe fileHandleForReading] closeFile];
    [stderrPipe release];
    stderrPipe = nil;
}

// What is already on the disk plays, however the recording ended.
- (void)settleWithReason:(NSString *)reason
{
    [self drainErrors];
    unsigned long long sz = lwStatFileBytes([activeRecording filePath]);
    NSString *said = [[[NSString alloc] initWithData:stderrTail encoding:NSISOLatin1StringEncoding] autorelease];
    if (reason || !sz) {
        if ([said length]) NSLog(@"Watch: recording ended: %@", lwRedactURLQueryParams(lwTrimmedString(said)));
        [activeRecording setErrorMessage:[reason length] ? reason : lwRecordingProblem(said)];
    }
    [activeRecording setByteSize:sz];
    [activeRecording setEndedAt:[[NSDate date] timeIntervalSince1970]];
    double elapsed = lwMonotonicSeconds() - startMonotonic;
    if (elapsed > [activeRecording durationSeconds]) [activeRecording setDurationSeconds:elapsed];
    [activeRecording setStatus:sz > 0 ? LWRecordingCompleted : LWRecordingFailed];
    [self letGoOfTask];
}

- (void)dealloc
{
    if (activeRecording) {
        [self stopRecordingCanceled:YES];
    }
    [stderrTail release];
    [recordTask release];
    [stderrPipe release];
    [activeRecording release];
    [super dealloc];
}

- (BOOL)isRecording
{
    return (activeRecording != nil && [activeRecording status] == LWRecordingActive);
}

- (LWRecording *)activeRecording
{
    return activeRecording;
}

- (LWRecording *)startRecordingChannel:(LWChannel *)channel
                          programTitle:(NSString *)programTitle
                             streamURI:(NSString *)uriOrPath
                             userAgent:(NSString *)ua
                              referrer:(NSString *)ref
                       outputDirectory:(NSString *)outputDir
                                 error:(NSString **)errorOut
{
    if ([self isRecording]) {
        if (errorOut) *errorOut = @"Watch is already recording. Stop that recording first.";
        return nil;
    }

    NSString *ffmpegPath = @"/usr/bin/ffmpeg";
    NSFileManager *fm = [NSFileManager defaultManager];
    if (![fm isExecutableFileAtPath:ffmpegPath]) {
        NSLog(@"Watch: %@ is missing, so nothing can be recorded", ffmpegPath);
        if (errorOut) *errorOut = @"Recording isn’t available on this computer. Reinstall Watch from the Store.";
        return nil;
    }

    NSString *streamTrimmed = lwTrimmedString(uriOrPath);
    if (!streamTrimmed) {
        if (errorOut) *errorOut = @"This channel can’t be recorded.";
        return nil;
    }

    NSString *dirTrimmed = lwTrimmedString(outputDir);
    if (!dirTrimmed) {
        if (errorOut) *errorOut = @"Watch doesn’t know where to save recordings.";
        return nil;
    }

    NSDictionary *dirAttrs = [NSDictionary dictionaryWithObject:[NSNumber numberWithUnsignedLong:0700]
                                                         forKey:NSFilePosixPermissions];
    NSError *dirErr = nil;
    if (![fm createDirectoryAtPath:dirTrimmed withIntermediateDirectories:YES attributes:dirAttrs error:&dirErr]) {
        NSLog(@"Watch: could not make %@: %@", dirTrimmed, [dirErr localizedDescription]);
        if (errorOut) *errorOut = @"Watch can’t save in the Recordings folder.";
        return nil;
    }
    if (![self hasRoomIn:dirTrimmed]) {
        if (errorOut) *errorOut = @"This computer is almost out of room. Free up some space, then record.";
        return nil;
    }

    NSString *rawLabel = lwTrimmedString([channel name]);
    if (!rawLabel) rawLabel = lwTrimmedString(programTitle);
    NSString *safeName = lwSanitizeFilenameComponent(rawLabel);

    time_t nowSec = time(NULL);
    struct tm tmLocal;
    localtime_r(&nowSec, &tmLocal);
    char tsBuf[32];
    strftime(tsBuf, sizeof(tsBuf), "%Y%m%d-%H%M%S", &tmLocal);

    NSString *destPath = [dirTrimmed stringByAppendingPathComponent:
        [NSString stringWithFormat:@"%@-%s.ts", safeName, tsBuf]];
    for (int suffix = 2; [fm fileExistsAtPath:destPath] && suffix < 1000; suffix++) {
        destPath = [dirTrimmed stringByAppendingPathComponent:
            [NSString stringWithFormat:@"%@-%s-%d.ts", safeName, tsBuf, suffix]];
    }

    NSString *lowerURI = [streamTrimmed lowercaseString];
    BOOL isHTTP = ([lowerURI hasPrefix:@"http://"] || [lowerURI hasPrefix:@"https://"]);
    BOOL isRemoteNonHTTP = ([lowerURI hasPrefix:@"rtsp://"] || [lowerURI hasPrefix:@"rtsps://"] ||
                            [lowerURI hasPrefix:@"rtp://"] || [lowerURI hasPrefix:@"udp://"]);
    BOOL isFileURI = [lowerURI hasPrefix:@"file://"];
    BOOL isLocalFile = isFileURI || [streamTrimmed isAbsolutePath];
    if (!isHTTP && !isRemoteNonHTTP && !isLocalFile) {
        // ffmpeg would read "concat:", "subfile:" and many more. A channel has no use for them.
        if (errorOut) *errorOut = @"This channel can’t be recorded.";
        return nil;
    }

    NSString *inputArg = streamTrimmed;
    if (isFileURI) {
        gchar *localPath = g_filename_from_uri([streamTrimmed UTF8String], NULL, NULL);
        if (localPath) {
            inputArg = [NSString stringWithUTF8String:localPath];
            g_free(localPath);
        }
    }
    if (isLocalFile && [inputArg isAbsolutePath]) inputArg = [@"file:" stringByAppendingString:inputArg];

    NSMutableArray *args = [NSMutableArray arrayWithObjects:
        @"-nostdin",
        @"-hide_banner",
        @"-loglevel", @"error",
        @"-y",
        nil];

    if (isHTTP) {
        NSString *uaTrim = lwTrimmedString(ua);
        if (uaTrim) {
            [args addObject:@"-user_agent"];
            [args addObject:uaTrim];
        }
        NSString *refTrim = lwTrimmedString(ref);
        if (refTrim) {
            [args addObject:@"-headers"];
            [args addObject:[NSString stringWithFormat:@"Referer: %@\r\n", refTrim]];
        }
        // A short break in the network leaves a short gap, not the end of the recording.
        [args addObjectsFromArray:[NSArray arrayWithObjects:
            @"-reconnect", @"1", @"-reconnect_streamed", @"1", @"-reconnect_on_network_error", @"1",
            @"-reconnect_delay_max", @"8", @"-rw_timeout", @"15000000", nil]];
    }

    if (isLocalFile && getenv("LUMEN_TV_FAST_RECORD") == NULL) {
        [args addObject:@"-re"];
    }

    NSString *lowerInput = [inputArg lowercaseString];
    NSRange qMark = [lowerInput rangeOfString:@"?"];
    NSString *pathPart = (qMark.location != NSNotFound) ? [lowerInput substringToIndex:qMark.location] : lowerInput;
    if ([pathPart hasSuffix:@".m3u8"]) {
        [args addObject:@"-allowed_extensions"];
        [args addObject:@"ALL"];
    }

    [args addObject:@"-i"];
    [args addObject:inputArg];
    [args addObject:@"-map"];
    [args addObject:@"0:v?"];
    [args addObject:@"-map"];
    [args addObject:@"0:a?"];
    [args addObject:@"-c"];
    [args addObject:@"copy"];
    [args addObject:@"-f"];
    [args addObject:@"mpegts"];
    [args addObject:destPath];

    NSTimeInterval nowEpoch = [[NSDate date] timeIntervalSince1970];
    LWRecording *rec = [[[LWRecording alloc] init] autorelease];
    [rec setRecordingId:[NSString stringWithFormat:@"rec-%llu-%lu",
        (unsigned long long)(nowEpoch * 1000.0), gLWRecorderSeq++]];
    [rec setChannelId:([channel channelId] ? [channel channelId] : @"")];
    [rec setChannelName:(rawLabel ? rawLabel : @"Channel")];
    [rec setProgramTitle:lwTrimmedString(programTitle)];
    [rec setFilePath:destPath];
    [rec setStartedAt:nowEpoch];
    [rec setEndedAt:0.0];
    [rec setDurationSeconds:0.0];
    [rec setByteSize:0];
    [rec setStatus:LWRecordingActive];

    NSPipe *errPipe = [[NSPipe alloc] init];
    NSTask *task = [[NSTask alloc] init];
    // If Watch dies, the recording ends too, as if stopped, instead of filling the disk with nobody to stop it.
    NSString *setpriv = @"/usr/bin/setpriv";
    if ([fm isExecutableFileAtPath:setpriv]) {
        [args insertObject:ffmpegPath atIndex:0];
        [args insertObject:@"--" atIndex:0];
        [args insertObject:@"INT" atIndex:0];
        [args insertObject:@"--pdeathsig" atIndex:0];
        ffmpegPath = setpriv;
    }
    [task setLaunchPath:ffmpegPath];
    [task setArguments:args];
    [task setStandardInput:[NSFileHandle fileHandleWithNullDevice]];
    [task setStandardOutput:[NSFileHandle fileHandleWithNullDevice]];
    [task setStandardError:errPipe];

    BOOL launched = NO;
    @try {
        [task launch];
        launched = YES;
    } @catch (NSException *ex) {
        NSLog(@"Watch: could not start the recorder: %@", [ex reason]);
    }

    if (!launched) {
        [task release];
        [errPipe release];
        if (errorOut) *errorOut = @"The recording could not start. Try again.";
        return nil;
    }
    // Reading what it says must never wait.
    int errFd = [[errPipe fileHandleForReading] fileDescriptor];
    fcntl(errFd, F_SETFL, fcntl(errFd, F_GETFL) | O_NONBLOCK);
    [stderrTail setLength:0];
    lastSpaceCheck = lwMonotonicSeconds();

    [recordTask release];
    recordTask = task;
    [stderrPipe release];
    stderrPipe = errPipe;
    [activeRecording release];
    activeRecording = [rec retain];
    startMonotonic = lwMonotonicSeconds();

    return [[activeRecording retain] autorelease];
}

- (BOOL)poll
{
    if (!activeRecording || [activeRecording status] != LWRecordingActive) return NO;

    BOOL updated = NO;
    unsigned long long sz = lwStatFileBytes([activeRecording filePath]);
    if (sz != [activeRecording byteSize]) {
        [activeRecording setByteSize:sz];
        updated = YES;
    }

    double elapsed = lwMonotonicSeconds() - startMonotonic;
    if (elapsed < 0.0) elapsed = 0.0;
    if (floor(elapsed) != floor([activeRecording durationSeconds]) ||
        fabs(elapsed - [activeRecording durationSeconds]) >= 0.25) {
        [activeRecording setDurationSeconds:elapsed];
        updated = YES;
    }

    [self drainErrors];
    if (recordTask && ![recordTask isRunning]) {
        [recordTask waitUntilExit];
        BOOL failed = ([recordTask terminationStatus] != 0);
        [self drainErrors];
        NSString *said = [[[NSString alloc] initWithData:stderrTail encoding:NSISOLatin1StringEncoding] autorelease];
        [self settleWithReason:failed ? lwRecordingProblem(said) : nil];
        updated = YES;
    } else if (lwMonotonicSeconds() - lastSpaceCheck >= 2.0) {
        lastSpaceCheck = lwMonotonicSeconds();
        if (![self hasRoomIn:[[activeRecording filePath] stringByDeletingLastPathComponent]]) {
            [self endTask];
            [self settleWithReason:@"This computer was almost out of room."];
            updated = YES;
        }
    }

    return updated;
}

- (LWRecording *)stopRecordingCanceled:(BOOL)canceled
{
    if (!activeRecording) return nil;
    if ([activeRecording status] == LWRecordingActive) {
        [self endTask];
        BOOL empty = lwStatFileBytes([activeRecording filePath]) == 0;
        [self settleWithReason:empty ? @"The channel hadn’t sent anything yet." : nil];
        if (canceled) [activeRecording setStatus:LWRecordingCanceled];
    }

    LWRecording *finalized = [[activeRecording retain] autorelease];
    [activeRecording release];
    activeRecording = nil;
    return finalized;
}

@end
