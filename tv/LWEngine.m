// SPDX-License-Identifier: GPL-2.0-or-later
// Lumen Watch (IPTV) — GStreamer Live/VOD Stream Engine & Lossless DVR Stream Recorder.

#import "LWEngine.h"

#include <ctype.h>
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

static GstElement *lwProbeAudioSinkElement(const char *factoryName)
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

static GstElement *lwCreateAudioBin(void)
{
    GstElement *sink = NULL;
    const char *forced = getenv("LUMEN_TV_AUDIO_SINK");
    if (forced && (strcmp(forced, "null") == 0 || strcmp(forced, "fakesink") == 0)) {
        sink = gst_element_factory_make("fakesink", "lw-audio-sink");
        if (sink) g_object_set(sink, "sync", TRUE, NULL);
    } else if (forced && forced[0]) {
        sink = lwProbeAudioSinkElement(forced);
        if (!sink) {
            sink = gst_element_factory_make("fakesink", "lw-audio-sink");
            if (sink) g_object_set(sink, "sync", TRUE, NULL);
        }
    } else if ((getenv("LUMEN_TV_TEST") || getenv("LUMEN_SESSION_TEST")) && !lwHasPulseSocket()) {
        sink = gst_element_factory_make("fakesink", "lw-audio-sink");
        if (sink) g_object_set(sink, "sync", TRUE, NULL);
    } else {
        if (lwHasPulseSocket()) {
            sink = lwProbeAudioSinkElement("pulsesink");
        }
        if (!sink) {
            sink = lwProbeAudioSinkElement("alsasink");
        }
        if (!sink) {
            sink = gst_element_factory_make("fakesink", "lw-audio-sink");
            if (sink) g_object_set(sink, "sync", TRUE, NULL);
        }
    }
    if (!sink) return NULL;

    GstElement *bin = gst_bin_new("lw-audio-bin");
    GstElement *conv = gst_element_factory_make("audioconvert", NULL);
    GstElement *resamp = gst_element_factory_make("audioresample", NULL);
    if (!bin || !conv || !resamp) {
        if (bin) gst_object_unref(bin);
        if (conv) gst_object_unref(conv);
        if (resamp) gst_object_unref(resamp);
        return sink;
    }

    gst_bin_add_many(GST_BIN(bin), conv, resamp, sink, NULL);
    if (!gst_element_link_many(conv, resamp, sink, NULL)) {
        gst_object_unref(bin);
        return NULL;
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
    GstElement *playbin;
    GstBus *bus;
    GstAppSink *videoAppSink;
    GstAppSink *textAppSink;
    LWFrameBuffer frameBuf;
    LWTextBuffer textBuf;
    char *userAgentCStr;
    char *referrerCStr;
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

static GstPadProbeReturn lwVideoScaleCapsProbe(GstPad *pad, GstPadProbeInfo *info, gpointer userData)
{
    (void)pad;
    LWFrameBuffer *fb = (LWFrameBuffer *)userData;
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

static GstFlowReturn lwVideoSinkNewPreroll(GstAppSink *sink, gpointer userData)
{
    GstSample *sample = gst_app_sink_try_pull_preroll(sink, 0);
    if (sample) {
        lwFrameBufferCaptureSample((LWFrameBuffer *)userData, sample);
        gst_sample_unref(sample);
    }
    return GST_FLOW_OK;
}

static GstFlowReturn lwVideoSinkNewSample(GstAppSink *sink, gpointer userData)
{
    GstSample *sample = gst_app_sink_try_pull_sample(sink, 0);
    if (sample) {
        lwFrameBufferCaptureSample((LWFrameBuffer *)userData, sample);
        gst_sample_unref(sample);
    }
    return GST_FLOW_OK;
}

static GstElement *lwCreateVideoBin(LWFrameBuffer *fb, int maxW, int maxH, GstAppSink **outAppSink)
{
    if (outAppSink) *outAppSink = NULL;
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
    cbs.new_preroll = lwVideoSinkNewPreroll;
    cbs.new_sample = lwVideoSinkNewSample;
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
    gst_pad_add_probe(pad, GST_PAD_PROBE_TYPE_EVENT_DOWNSTREAM, lwVideoScaleCapsProbe, fb, NULL);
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
    GstSample *sample = gst_app_sink_try_pull_preroll(sink, 0);
    if (sample) {
        lwTextBufferCaptureSample((LWTextBuffer *)userData, sample);
        gst_sample_unref(sample);
    }
    return GST_FLOW_OK;
}

static GstFlowReturn lwTextSinkNewSample(GstAppSink *sink, gpointer userData)
{
    GstSample *sample = gst_app_sink_try_pull_sample(sink, 0);
    if (sample) {
        lwTextBufferCaptureSample((LWTextBuffer *)userData, sample);
        gst_sample_unref(sample);
    }
    return GST_FLOW_OK;
}

static GstAppSink *lwCreateTextAppSink(LWTextBuffer *tb)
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
    gst_app_sink_set_callbacks(GST_APP_SINK(appsink), &cbs, tb, NULL);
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

static NSBitmapImageRep *lwBitmapRepFromRGBCopy(const unsigned char *rgb, int width, int height)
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

static void lwPlaybinSourceSetup(GstElement *playbin, GstElement *source, gpointer userData)
{
    (void)playbin;
    LWEngineInternalState *st = (LWEngineInternalState *)userData;
    if (!source || !st) return;

    GObjectClass *klass = G_OBJECT_GET_CLASS(source);
    if (!klass) return;

    if (st->userAgentCStr && st->userAgentCStr[0]) {
        GParamSpec *uaSpec = g_object_class_find_property(klass, "user-agent");
        if (uaSpec && (uaSpec->flags & G_PARAM_WRITABLE) &&
            G_PARAM_SPEC_VALUE_TYPE(uaSpec) == G_TYPE_STRING) {
            g_object_set(source, "user-agent", st->userAgentCStr, NULL);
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
                g_object_set(source, "extra-headers", hdrs, NULL);
                gst_structure_free(hdrs);
            }
        }
    }

    GParamSpec *timeoutSpec = g_object_class_find_property(klass, "timeout");
    if (timeoutSpec && (timeoutSpec->flags & G_PARAM_WRITABLE)) {
        GType t = G_PARAM_SPEC_VALUE_TYPE(timeoutSpec);
        if (t == G_TYPE_UINT) {
            g_object_set(source, "timeout", (guint)15, NULL);
        } else if (t == G_TYPE_INT) {
            g_object_set(source, "timeout", (gint)15, NULL);
        }
    }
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

@implementation LWStreamEngine

+ (BOOL)isGStreamerAvailable
{
    return lwEnsureGStreamer();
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
    return self;
}

- (void)teardownPipeline
{
    LWEngineInternalState *st = (LWEngineInternalState *)internalState;
    if (!st) return;
    internalState = NULL;

    pthread_mutex_lock(&st->frameBuf.lock);
    st->frameBuf.active = NO;
    st->frameBuf.scaleCapsFilter = NULL;
    pthread_mutex_unlock(&st->frameBuf.lock);

    pthread_mutex_lock(&st->textBuf.lock);
    st->textBuf.active = NO;
    pthread_mutex_unlock(&st->textBuf.lock);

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
        gst_element_set_state(st->playbin, GST_STATE_NULL);
    }

    if (st->bus) {
        GstMessage *msg = NULL;
        while ((msg = gst_bus_pop(st->bus)) != NULL) {
            gst_message_unref(msg);
        }
        gst_object_unref(st->bus);
        st->bus = NULL;
    }
    if (st->videoAppSink) {
        gst_object_unref(st->videoAppSink);
        st->videoAppSink = NULL;
    }
    if (st->textAppSink) {
        gst_object_unref(st->textAppSink);
        st->textAppSink = NULL;
    }
    if (st->playbin) {
        gst_object_unref(st->playbin);
        st->playbin = NULL;
    }

    free(st->frameBuf.rgb);
    st->frameBuf.rgb = NULL;
    pthread_mutex_destroy(&st->frameBuf.lock);

    free(st->textBuf.text);
    st->textBuf.text = NULL;
    pthread_mutex_destroy(&st->textBuf.lock);

    free(st->userAgentCStr);
    free(st->referrerCStr);
    free(st);
}

- (void)resetMediaState
{
    [currentFrame release]; currentFrame = nil;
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
}

- (void)dealloc
{
    [self stop];
    [currentURI release];
    [userAgent release];
    [httpReferrer release];
    [currentFrame release];
    [currentSubtitleText release];
    [errorMessage release];
    [videoCodec release];
    [audioCodec release];
    [audioTracks release];
    [subtitleTracks release];
    [super dealloc];
}

- (NSString *)normalizedURIStringFor:(NSString *)uriOrPath error:(NSString **)errorOut
{
    NSString *trimmed = lwTrimmedString(uriOrPath);
    if (!trimmed) {
        if (errorOut) *errorOut = @"No stream URL or media path specified.";
        return nil;
    }

    NSString *lower = [trimmed lowercaseString];
    if ([lower hasPrefix:@"http://"] || [lower hasPrefix:@"https://"] ||
        [lower hasPrefix:@"rtsp://"] || [lower hasPrefix:@"rtsps://"] ||
        [lower hasPrefix:@"rtp://"] || [lower hasPrefix:@"udp://"] ||
        [lower hasPrefix:@"file://"]) {
        return trimmed;
    }

    NSString *absPath = trimmed;
    if (![absPath isAbsolutePath]) {
        absPath = [[[NSFileManager defaultManager] currentDirectoryPath] stringByAppendingPathComponent:trimmed];
    }
    const char *cpath = [absPath fileSystemRepresentation];
    if (!cpath || !cpath[0]) {
        if (errorOut) *errorOut = @"Invalid media path.";
        return nil;
    }

    GError *uriErr = NULL;
    gchar *guri = gst_filename_to_uri(cpath, &uriErr);
    if (!guri) {
        if (errorOut) {
            *errorOut = [NSString stringWithFormat:@"Cannot resolve media path: %s",
                (uriErr && uriErr->message) ? uriErr->message : "invalid path"];
        }
        if (uriErr) g_error_free(uriErr);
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

    return changed;
}

- (BOOL)openURI:(NSString *)uriOrPath
      userAgent:(NSString *)ua
       referrer:(NSString *)ref
         isLive:(BOOL)isLive
       autoPlay:(BOOL)autoPlay
{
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
        state = LWPlayerError;
        errorMessage = [@"GStreamer playback runtime is unavailable." copy];
        return NO;
    }

    NSString *normErr = nil;
    NSString *normalizedURI = [self normalizedURIStringFor:uriOrPath error:&normErr];
    if (!normalizedURI) {
        state = LWPlayerError;
        errorMessage = [(normErr ? normErr : @"Invalid stream address.") copy];
        return NO;
    }

    GstElement *playbin = gst_element_factory_make("playbin", "lw-tv-playbin");
    if (!playbin) {
        state = LWPlayerError;
        errorMessage = [@"Install gstreamer1.0-plugins-base to play streams." copy];
        return NO;
    }

    LWEngineInternalState *st = (LWEngineInternalState *)calloc(1, sizeof(LWEngineInternalState));
    if (!st) {
        gst_object_unref(playbin);
        state = LWPlayerError;
        errorMessage = [@"Out of memory initializing stream engine." copy];
        return NO;
    }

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
    st->lastPollMonotonic = lwMonotonicSeconds();
    if (userAgent) st->userAgentCStr = strdup([userAgent UTF8String]);
    if (httpReferrer) st->referrerCStr = strdup([httpReferrer UTF8String]);

    GstElement *vbin = lwCreateVideoBin(&st->frameBuf, LW_VIDEO_MAX_WIDTH, LW_VIDEO_MAX_HEIGHT, &st->videoAppSink);
    if (!vbin) {
        internalState = st;
        [self teardownPipeline];
        state = LWPlayerError;
        errorMessage = [@"Could not initialize video decoder sink." copy];
        return NO;
    }
    g_object_set(playbin, "video-sink", vbin, NULL);

    GstElement *abin = lwCreateAudioBin();
    if (abin) {
        g_object_set(playbin, "audio-sink", abin, NULL);
    }

    GstAppSink *tsink = lwCreateTextAppSink(&st->textBuf);
    if (tsink) {
        st->textAppSink = GST_APP_SINK(gst_object_ref(tsink));
        g_object_set(playbin, "text-sink", tsink, NULL);
    }

    [self applyPlaybinFlags:playbin];
    g_object_set(playbin,
                 "uri", [normalizedURI UTF8String],
                 "volume", volume,
                 "mute", muted ? TRUE : FALSE,
                 NULL);

    g_signal_connect(playbin, "source-setup", G_CALLBACK(lwPlaybinSourceSetup), st);

    st->bus = gst_element_get_bus(playbin);
    internalState = st;
    state = LWPlayerConnecting;

    GstState targetState = autoPlay ? GST_STATE_PLAYING : GST_STATE_PAUSED;
    GstStateChangeReturn ret = gst_element_set_state(playbin, targetState);
    if (ret == GST_STATE_CHANGE_FAILURE) {
        NSString *busErrMsg = nil;
        if (st->bus) {
            GstMessage *msg = NULL;
            while ((msg = gst_bus_pop_filtered(st->bus, GST_MESSAGE_ERROR)) != NULL) {
                GError *err = NULL;
                gchar *dbg = NULL;
                gst_message_parse_error(msg, &err, &dbg);
                if (!busErrMsg && err && err->message) {
                    busErrMsg = lwRedactURLQueryParams([NSString stringWithUTF8String:err->message]);
                }
                if (err) g_error_free(err);
                g_free(dbg);
                gst_message_unref(msg);
            }
        }
        [self teardownPipeline];
        state = LWPlayerError;
        errorMessage = [(busErrMsg ? busErrMsg : @"Unable to open stream or media file.") copy];
        return NO;
    }

    return YES;
}

- (void)play
{
    LWEngineInternalState *st = (LWEngineInternalState *)internalState;
    if (!st || !st->playbin || state == LWPlayerError) return;

    st->targetPlaying = YES;
    st->bufferingPaused = NO;
    if (st->ended && !liveStream && seekable) {
        [self seekToSeconds:0.0];
        st->ended = NO;
    }

    GstStateChangeReturn ret = gst_element_set_state(st->playbin, GST_STATE_PLAYING);
    if (ret == GST_STATE_CHANGE_FAILURE) {
        [self teardownPipeline];
        state = LWPlayerError;
        [errorMessage release];
        errorMessage = [@"Unable to start stream playback." copy];
        return;
    }
    if (ret == GST_STATE_CHANGE_SUCCESS || state == LWPlayerPaused) {
        state = LWPlayerPlaying;
    }
}

- (void)pause
{
    LWEngineInternalState *st = (LWEngineInternalState *)internalState;
    if (!st || !st->playbin || state == LWPlayerError) return;

    st->targetPlaying = NO;
    st->bufferingPaused = NO;
    gst_element_set_state(st->playbin, GST_STATE_PAUSED);
    state = LWPlayerPaused;
}

- (void)togglePlayPause
{
    LWEngineInternalState *st = (LWEngineInternalState *)internalState;
    if (state == LWPlayerPlaying || (state == LWPlayerConnecting && st && st->targetPlaying)) {
        [self pause];
    } else {
        [self play];
    }
}

- (void)stop
{
    [self teardownPipeline];
    [self resetMediaState];
    state = LWPlayerStopped;
}

- (BOOL)seekToSeconds:(double)seconds
{
    LWEngineInternalState *st = (LWEngineInternalState *)internalState;
    if (!st || !st->playbin || state == LWPlayerError || state == LWPlayerStopped) return NO;

    if (seconds < 0.0) seconds = 0.0;
    if (durationSeconds > 0.2 && seconds > durationSeconds - 0.05) {
        seconds = durationSeconds - 0.05;
    } else if (durationSeconds > 0.0 && seconds > durationSeconds) {
        seconds = durationSeconds;
    }

    gint64 targetNs = (gint64)(seconds * (double)GST_SECOND);
    GstSeekFlags flags = (GstSeekFlags)(GST_SEEK_FLAG_FLUSH | GST_SEEK_FLAG_KEY_UNIT);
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
    LWEngineInternalState *st = (LWEngineInternalState *)internalState;
    if (!st || !st->playbin || !st->bus) return LWEnginePollNone;

    LWEnginePollFlags flags = LWEnginePollNone;
    double now = lwMonotonicSeconds();
    double dt = (st->lastPollMonotonic > 0.0) ? (now - st->lastPollMonotonic) : 0.0;
    if (dt < 0.0) dt = 0.0;
    st->lastPollMonotonic = now;

    GstMessage *msg = NULL;
    int msgBudget = 128;
    while (msgBudget-- > 0 && (msg = gst_bus_pop(st->bus)) != NULL) {
        switch (GST_MESSAGE_TYPE(msg)) {
            case GST_MESSAGE_ERROR: {
                GError *err = NULL;
                gchar *dbg = NULL;
                gst_message_parse_error(msg, &err, &dbg);
                NSString *raw = (err && err->message)
                    ? [NSString stringWithUTF8String:err->message]
                    : @"Unable to play stream.";
                NSString *redacted = lwRedactURLQueryParams(raw);
                if (err) g_error_free(err);
                g_free(dbg);
                gst_message_unref(msg);
                msg = NULL;

                [self teardownPipeline];
                st = NULL;
                state = LWPlayerError;
                [errorMessage release];
                errorMessage = [redacted copy];
                return LWEnginePollState;
            }
            case GST_MESSAGE_EOS: {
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

    // Drain video RGB frame buffer
    {
        NSBitmapImageRep *rep = nil;
        int w = 0, h = 0, natW = 0, natH = 0;
        uint64_t total = 0;

        pthread_mutex_lock(&st->frameBuf.lock);
        if (st->frameBuf.dirty && st->frameBuf.rgb && st->frameBuf.width > 0 && st->frameBuf.height > 0) {
            w = st->frameBuf.width;
            h = st->frameBuf.height;
            natW = (st->frameBuf.nativeWidth > 0) ? st->frameBuf.nativeWidth : w;
            natH = (st->frameBuf.nativeHeight > 0) ? st->frameBuf.nativeHeight : h;
            total = st->frameBuf.framesReceived;
            rep = lwBitmapRepFromRGBCopy(st->frameBuf.rgb, w, h);
            st->frameBuf.dirty = NO;
        }
        pthread_mutex_unlock(&st->frameBuf.lock);

        if (rep) {
            [currentFrame release];
            currentFrame = [rep retain];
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
                flags |= LWEnginePollFrame;
            }
        } else if (subUpdate && !lwStringEqualsOrNil(nextSub, currentSubtitleText)) {
            [currentSubtitleText release];
            currentSubtitleText = [nextSub copy];
            flags |= LWEnginePollFrame;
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
- (NSBitmapImageRep *)currentFrame { return currentFrame; }
- (NSString *)currentSubtitleText { return currentSubtitleText; }
- (NSString *)errorMessage { return errorMessage; }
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

static NSString *lwReadPipeTailRedacted(NSPipe *pipe)
{
    if (!pipe) return nil;
    NSFileHandle *fh = [pipe fileHandleForReading];
    if (!fh) return nil;
    NSData *data = nil;
    @try {
        data = [fh readDataToEndOfFile];
    } @catch (NSException *ex) {
        (void)ex;
        data = nil;
    }
    if (!data || [data length] == 0) return nil;
    NSString *raw = [[[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding] autorelease];
    if (!raw) {
        raw = [[[NSString alloc] initWithData:data encoding:NSISOLatin1StringEncoding] autorelease];
    }
    NSString *trimmed = lwTrimmedString(raw);
    if (!trimmed) return nil;
    return lwRedactURLQueryParams(trimmed);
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

@implementation LWStreamRecorder

- (void)dealloc
{
    if (activeRecording) {
        [self stopRecordingCanceled:YES];
    }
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
        if (errorOut) *errorOut = @"A recording is already active.";
        return nil;
    }

    NSString *ffmpegPath = @"/usr/bin/ffmpeg";
    NSFileManager *fm = [NSFileManager defaultManager];
    if (![fm isExecutableFileAtPath:ffmpegPath]) {
        if (errorOut) *errorOut = @"ffmpeg is required at /usr/bin/ffmpeg to record streams.";
        return nil;
    }

    NSString *streamTrimmed = lwTrimmedString(uriOrPath);
    if (!streamTrimmed) {
        if (errorOut) *errorOut = @"No stream URI provided for recording.";
        return nil;
    }

    NSString *dirTrimmed = lwTrimmedString(outputDir);
    if (!dirTrimmed) {
        if (errorOut) *errorOut = @"No recording output directory specified.";
        return nil;
    }

    NSDictionary *dirAttrs = [NSDictionary dictionaryWithObject:[NSNumber numberWithUnsignedLong:0700]
                                                         forKey:NSFilePosixPermissions];
    NSError *dirErr = nil;
    if (![fm createDirectoryAtPath:dirTrimmed withIntermediateDirectories:YES attributes:dirAttrs error:&dirErr]) {
        if (errorOut) {
            *errorOut = dirErr ? [dirErr localizedDescription] : @"Could not create recordings directory.";
        }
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
    BOOL isLocalFile = isFileURI || (!isHTTP && !isRemoteNonHTTP);

    NSString *inputArg = streamTrimmed;
    if (isFileURI) {
        gchar *localPath = g_filename_from_uri([streamTrimmed UTF8String], NULL, NULL);
        if (localPath) {
            inputArg = [NSString stringWithUTF8String:localPath];
            g_free(localPath);
        }
    }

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
    [task setLaunchPath:ffmpegPath];
    [task setArguments:args];
    [task setStandardInput:[NSFileHandle fileHandleWithNullDevice]];
    [task setStandardOutput:[NSFileHandle fileHandleWithNullDevice]];
    [task setStandardError:errPipe];

    BOOL launched = NO;
    NSString *launchErr = nil;
    @try {
        [task launch];
        launched = YES;
    } @catch (NSException *ex) {
        launchErr = [NSString stringWithFormat:@"Could not start ffmpeg recorder: %@", [ex reason]];
    }

    if (!launched) {
        [task release];
        [errPipe release];
        if (errorOut) *errorOut = launchErr ? launchErr : @"Failed to launch ffmpeg.";
        return nil;
    }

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

    if (recordTask && ![recordTask isRunning]) {
        [recordTask waitUntilExit];
        int termStatus = [recordTask terminationStatus];
        sz = lwStatFileBytes([activeRecording filePath]);
        [activeRecording setByteSize:sz];
        [activeRecording setEndedAt:[[NSDate date] timeIntervalSince1970]];
        double finalElapsed = lwMonotonicSeconds() - startMonotonic;
        if (finalElapsed > [activeRecording durationSeconds]) {
            [activeRecording setDurationSeconds:finalElapsed];
        }

        if (termStatus == 0 && sz > 0) {
            [activeRecording setStatus:LWRecordingCompleted];
        } else {
            NSString *errText = lwReadPipeTailRedacted(stderrPipe);
            [activeRecording setStatus:LWRecordingFailed];
            [activeRecording setErrorMessage:(errText ? errText : @"Recording stream ended unexpectedly.")];
        }

        [recordTask release];
        recordTask = nil;
        [stderrPipe release];
        stderrPipe = nil;
        updated = YES;
    }

    return updated;
}

- (LWRecording *)stopRecordingCanceled:(BOOL)canceled
{
    if (!activeRecording) return nil;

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

    unsigned long long sz = lwStatFileBytes([activeRecording filePath]);
    [activeRecording setByteSize:sz];
    [activeRecording setEndedAt:[[NSDate date] timeIntervalSince1970]];
    double elapsed = lwMonotonicSeconds() - startMonotonic;
    if (elapsed > [activeRecording durationSeconds]) {
        [activeRecording setDurationSeconds:elapsed];
    }

    if (canceled) {
        [activeRecording setStatus:LWRecordingCanceled];
    } else if (sz > 0) {
        [activeRecording setStatus:LWRecordingCompleted];
    } else {
        NSString *errText = lwReadPipeTailRedacted(stderrPipe);
        [activeRecording setStatus:LWRecordingFailed];
        [activeRecording setErrorMessage:(errText ? errText : @"Recording produced no media data.")];
    }

    [recordTask release];
    recordTask = nil;
    [stderrPipe release];
    stderrPipe = nil;

    LWRecording *finalized = [[activeRecording retain] autorelease];
    [activeRecording release];
    activeRecording = nil;
    return finalized;
}

@end
