// SPDX-License-Identifier: LGPL-2.1-or-later
#pragma once
#import "LumenCamera.h"
#import "LumenSetup.inc"
#import <GNUstepGUI/GSTheme.h>
#include <errno.h>
#include <fcntl.h>
#include <libv4l2.h>
#include <linux/videodev2.h>
#include <poll.h>
#include <pthread.h>
#include <signal.h>
#include <sys/inotify.h>
#include <sys/ioctl.h>
#include <sys/prctl.h>
#include <sys/stat.h>
#include <unistd.h>

// Fallback capture size when a device reports no discrete framesizes, the cap
// on the live middle square, and the cap on the retained full frame for crop.
enum {
    LMCameraWidth = 640,
    LMCameraHeight = 480,
    LMCameraSideMax = 720,
    LMCameraFullMax = 1600,
    LMCameraCroppedSide = 512
};

// What the camera's thread and the app share. Each holds it until it is done,
// so closing never has to wait for a camera that will not answer.
typedef struct LMCameraFeed {
    pthread_mutex_t lock;
    pthread_cond_t ended;
    pthread_t thread;
    int owners, finished;
    int wake[2];
    volatile sig_atomic_t stop;
    char *device;
    // A stand-in's pictures, read before the thread starts.
    BOOL standIn;
    unsigned char **frames;
    int *frameWidths, *frameHeights, frameCount;
    // The newest picture, side × side RGB, and how many there have been.
    unsigned char *square;
    int side;
    unsigned long serial;
    // The newest full mirrored frame for smart auto-crop and interactive pan/zoom.
    unsigned char *full;
    int fullWidth, fullHeight;
    // For kit/camera-test.m: whether the camera is open now, and the picture
    // the newest square was cut from.
    BOOL holding, keepsSource;
    unsigned char *source;
    int sourceWidth, sourceHeight;
} LMCameraFeed;

// The middle square of a picture, mirrored: what was on the left is on the
// left, as in a mirror. Returns the square's side.
static int LMCameraSquare(const unsigned char *rgb, int width, int height, int stride, unsigned char *out) {
    int least = MIN(width, height), step = (least + LMCameraSideMax - 1) / LMCameraSideMax;
    int side = least / step, left = (width - side * step) / 2, top = (height - side * step) / 2;
    for (int y = 0; y < side; y++) {
        const unsigned char *row = rgb + (size_t)(top + y * step) * stride;
        unsigned char *to = out + (size_t)y * side * 3;
        for (int x = 0; x < side; x++, to += 3) {
            const unsigned char *from = row + (size_t)(left + (side - 1 - x) * step) * 3;
            to[0] = from[0]; to[1] = from[1]; to[2] = from[2];
        }
    }
    return side;
}

// The whole frame, mirrored horizontally and thinned only above LMCameraFullMax.
static void LMCameraMirrorFull(const unsigned char *rgb, int width, int height, int stride,
                               unsigned char *out, int *outW, int *outH) {
    int maxEdge = MAX(width, height);
    int step = (maxEdge + LMCameraFullMax - 1) / LMCameraFullMax;
    int fw = MAX(1, width / step), fh = MAX(1, height / step);
    int left = (width - fw * step) / 2, top = (height - fh * step) / 2;
    for (int y = 0; y < fh; y++) {
        const unsigned char *row = rgb + (size_t)(top + y * step) * stride;
        unsigned char *to = out + (size_t)y * fw * 3;
        for (int x = 0; x < fw; x++, to += 3) {
            const unsigned char *from = row + (size_t)(left + (fw - 1 - x) * step) * 3;
            to[0] = from[0]; to[1] = from[1]; to[2] = from[2];
        }
    }
    *outW = fw;
    *outH = fh;
}

static void LMCameraPublish(LMCameraFeed *feed, const unsigned char *rgb, int width, int height, int stride,
                            unsigned char **spare, unsigned char **fullSpare) {
    if (width < 2 || height < 2) return;
    size_t least = MIN(width, height);
    unsigned char *out = realloc(*spare, least * least * 3);
    if (!out) return;
    int side = LMCameraSquare(rgb, width, height, stride, out);

    int maxEdge = MAX(width, height);
    int fullStep = (maxEdge + LMCameraFullMax - 1) / LMCameraFullMax;
    int fw = MAX(1, width / fullStep), fh = MAX(1, height / fullStep);
    unsigned char *fullOut = realloc(*fullSpare, (size_t)fw * fh * 3);
    if (fullOut) LMCameraMirrorFull(rgb, width, height, stride, fullOut, &fw, &fh);

    pthread_mutex_lock(&feed->lock);
    *spare = feed->square;
    feed->square = out;
    feed->side = side;
    if (fullOut) {
        *fullSpare = feed->full;
        feed->full = fullOut;
        feed->fullWidth = fw;
        feed->fullHeight = fh;
    }
    feed->serial++;
    if (feed->keepsSource) {
        unsigned char *copy = realloc(feed->source, (size_t)width * height * 3);
        if (copy) {
            for (int y = 0; y < height; y++)
                memcpy(copy + (size_t)y * width * 3, rgb + (size_t)y * stride, (size_t)width * 3);
            feed->source = copy;
            feed->sourceWidth = width;
            feed->sourceHeight = height;
        }
    }
    pthread_mutex_unlock(&feed->lock);
}

static void LMCameraRelease(LMCameraFeed *feed) {
    pthread_mutex_lock(&feed->lock);
    int left = --feed->owners;
    pthread_mutex_unlock(&feed->lock);
    if (left) return;
    for (int i = 0; i < feed->frameCount; i++) free(feed->frames[i]);
    free(feed->frames); free(feed->frameWidths); free(feed->frameHeights);
    free(feed->square); free(feed->full); free(feed->source); free(feed->device);
    close(feed->wake[0]); close(feed->wake[1]);
    pthread_mutex_destroy(&feed->lock);
    pthread_cond_destroy(&feed->ended);
    free(feed);
}

// Rest until a picture is ready, the time is up or the camera is closed.
// YES when it is time to stop.
static BOOL LMCameraWait(LMCameraFeed *feed, int fd, int milliseconds) {
    struct pollfd watched[2] = { { feed->wake[0], POLLIN, 0 }, { fd, POLLIN, 0 } };
    if (!feed->stop) poll(watched, fd >= 0 ? 2 : 1, milliseconds);
    return feed->stop != 0;
}

static void LMCameraHolds(LMCameraFeed *feed, BOOL holding) {
    pthread_mutex_lock(&feed->lock);
    feed->holding = holding;
    pthread_mutex_unlock(&feed->lock);
}

// Rank native kernel pixel formats so IR/depth formats are skipped and common
// color sensor formats supported 1:1 by libv4lconvert are preferred.
static int LMCameraFormatRank(uint32_t pixfmt) {
    switch (pixfmt) {
        case V4L2_PIX_FMT_GREY:
#ifdef V4L2_PIX_FMT_Y10
        case V4L2_PIX_FMT_Y10:
#endif
#ifdef V4L2_PIX_FMT_Y12
        case V4L2_PIX_FMT_Y12:
#endif
#ifdef V4L2_PIX_FMT_Y16
        case V4L2_PIX_FMT_Y16:
#endif
#ifdef V4L2_PIX_FMT_Y16_BE
        case V4L2_PIX_FMT_Y16_BE:
#endif
#ifdef V4L2_PIX_FMT_Z16
        case V4L2_PIX_FMT_Z16:
#endif
#ifdef V4L2_PIX_FMT_INZI
        case V4L2_PIX_FMT_INZI:
#endif
#ifdef V4L2_PIX_FMT_CNF4
        case V4L2_PIX_FMT_CNF4:
#endif
            return 0;
        case V4L2_PIX_FMT_YUYV:
        case V4L2_PIX_FMT_MJPEG:
        case V4L2_PIX_FMT_JPEG:
        case V4L2_PIX_FMT_UYVY:
        case V4L2_PIX_FMT_YVYU:
        case V4L2_PIX_FMT_RGB24:
        case V4L2_PIX_FMT_BGR24:
        case V4L2_PIX_FMT_NV12:
        case V4L2_PIX_FMT_NV21:
        case V4L2_PIX_FMT_YUV420:
        case V4L2_PIX_FMT_YVU420:
            return 2;
        default:
            return 1;
    }
}

static int LMCameraSizeScore(int w, int h, int rank) {
    if (w < 160 || h < 120 || w > 4096 || h > 4096 || rank <= 0) return -1;
    BOOL normalAspect = (w * 9 <= h * 20) && (h * 9 <= w * 20);
    int base = 0;
    if (w == 1280 && h == 720) base = 1000;
    else if (w == 960 && h == 540) base = 950;
    else if ((w == 848 || w == 854) && h == 480) base = 900;
    else if (w == 800 && h == 600) base = 850;
    else if (w == 640 && h == 480) base = 800;
    else if (w == 640 && h == 360) base = 750;
    else if (w == 1920 && h == 1080) base = 700;
    else if (w == 1024 && h == 768) base = 680;
    else if (w == 1280 && (h == 800 || h == 960)) base = 660;
    else if (!normalAspect) base = 50;
    else {
        int least = MIN(w, h);
        if (least >= 480 && least <= 720) base = 600 - abs(least - 720) / 2;
        else if (least >= 360 && least <= 1080) base = 450 - abs(least - 720) / 3;
        else base = 200;
    }
    return base + (rank == 2 ? 12 : 0);
}

// Query the kernel directly (bypassing libv4l2 emulation) so we always request
// an exact native discrete sensor size. That prevents libv4lconvert from
// anisotropically stretching a 16:9 sensor mode into 640x480 across Retake cycles.
static void LMCameraPickNativeSize(const char *path, int *outW, int *outH) {
    *outW = LMCameraWidth;
    *outH = LMCameraHeight;
    int raw = open(path, O_RDWR | O_NONBLOCK | O_CLOEXEC);
    if (raw < 0) return;
    struct v4l2_capability cap;
    memset(&cap, 0, sizeof cap);
    if (ioctl(raw, VIDIOC_QUERYCAP, &cap) != 0) {
        close(raw);
        return;
    }
    unsigned does = (cap.capabilities & V4L2_CAP_DEVICE_CAPS) ? cap.device_caps : cap.capabilities;
    if (!(does & V4L2_CAP_VIDEO_CAPTURE)) {
        close(raw);
        return;
    }
    int bestScore = -1, bestW = 0, bestH = 0;
    struct v4l2_fmtdesc fmt;
    for (unsigned idx = 0; idx < 64; idx++) {
        memset(&fmt, 0, sizeof fmt);
        fmt.index = idx;
        fmt.type = V4L2_BUF_TYPE_VIDEO_CAPTURE;
        if (ioctl(raw, VIDIOC_ENUM_FMT, &fmt) != 0) break;
#ifdef V4L2_FMT_FLAG_EMULATED
        if (fmt.flags & V4L2_FMT_FLAG_EMULATED) continue;
#endif
        int rank = LMCameraFormatRank(fmt.pixelformat);
        if (rank <= 0) continue;
        struct v4l2_frmsizeenum frm;
        for (unsigned sidx = 0; sidx < 128; sidx++) {
            memset(&frm, 0, sizeof frm);
            frm.index = sidx;
            frm.pixel_format = fmt.pixelformat;
            if (ioctl(raw, VIDIOC_ENUM_FRAMESIZES, &frm) != 0) break;
            if (frm.type == V4L2_FRMSIZE_TYPE_DISCRETE) {
                int w = (int)frm.discrete.width, h = (int)frm.discrete.height;
                int score = LMCameraSizeScore(w, h, rank);
                if (score > bestScore) { bestScore = score; bestW = w; bestH = h; }
            } else if (frm.type == V4L2_FRMSIZE_TYPE_STEPWISE || frm.type == V4L2_FRMSIZE_TYPE_CONTINUOUS) {
                static const int preferred[][2] = {
                    {1280, 720}, {960, 540}, {848, 480}, {800, 600}, {640, 480}, {640, 360}, {1920, 1080}
                };
                int minW = (int)frm.stepwise.min_width, maxW = (int)frm.stepwise.max_width;
                int stepW = MAX(1, (int)frm.stepwise.step_width);
                int minH = (int)frm.stepwise.min_height, maxH = (int)frm.stepwise.max_height;
                int stepH = MAX(1, (int)frm.stepwise.step_height);
                for (size_t c = 0; c < sizeof(preferred) / sizeof(preferred[0]); c++) {
                    int cw = preferred[c][0], ch = preferred[c][1];
                    if (cw >= minW && cw <= maxW && ch >= minH && ch <= maxH
                        && ((cw - minW) % stepW) == 0 && ((ch - minH) % stepH) == 0) {
                        int score = LMCameraSizeScore(cw, ch, rank);
                        if (score > bestScore) { bestScore = score; bestW = cw; bestH = ch; }
                    }
                }
                if (bestScore < 0 && minW >= 160 && minH >= 120) {
                    int score = LMCameraSizeScore(minW, minH, rank);
                    if (score > bestScore) { bestScore = score; bestW = minW; bestH = minH; }
                }
                break;
            }
        }
    }
    if (bestScore > 0 && bestW >= 2 && bestH >= 2) {
        *outW = bestW;
        *outH = bestH;
    } else {
        struct v4l2_format cur;
        memset(&cur, 0, sizeof cur);
        cur.type = V4L2_BUF_TYPE_VIDEO_CAPTURE;
        if (ioctl(raw, VIDIOC_G_FMT, &cur) == 0
            && cur.fmt.pix.width >= 2 && cur.fmt.pix.width <= 8192
            && cur.fmt.pix.height >= 2 && cur.fmt.pix.height <= 8192) {
            *outW = (int)cur.fmt.pix.width;
            *outH = (int)cur.fmt.pix.height;
        }
    }
    close(raw);
}

// Open the camera for whole pictures in RGB. The library converts whatever
// the camera itself sends. A camera another app is using is refused here or
// gives no pictures. Either way nothing is shown, and it is asked again.
static int LMCameraOpen(const char *path, struct v4l2_format *format) {
    struct stat info;
    if (stat(path, &info) != 0 || !S_ISCHR(info.st_mode)) return -1;
    int reqW = LMCameraWidth, reqH = LMCameraHeight;
    LMCameraPickNativeSize(path, &reqW, &reqH);
    // Never handed on to a helper program the app starts.
    int fd = v4l2_open(path, O_RDWR | O_NONBLOCK | O_CLOEXEC, 0);
    if (fd < 0) return -1;
    struct v4l2_capability can;
    memset(&can, 0, sizeof can);
    if (v4l2_ioctl(fd, VIDIOC_QUERYCAP, &can) == 0) {
        unsigned does = can.capabilities & V4L2_CAP_DEVICE_CAPS ? can.device_caps : can.capabilities;
        if (does & V4L2_CAP_VIDEO_CAPTURE) {
            BOOL ok = NO;
            const enum v4l2_field fields[2] = { V4L2_FIELD_NONE, V4L2_FIELD_ANY };
            for (int i = 0; i < 2 && !ok; i++) {
                memset(format, 0, sizeof *format);
                format->type = V4L2_BUF_TYPE_VIDEO_CAPTURE;
                format->fmt.pix.width = (unsigned)reqW;
                format->fmt.pix.height = (unsigned)reqH;
                format->fmt.pix.pixelformat = V4L2_PIX_FMT_RGB24;
                format->fmt.pix.field = fields[i];
                if (v4l2_ioctl(fd, VIDIOC_S_FMT, format) == 0
                    && format->fmt.pix.pixelformat == V4L2_PIX_FMT_RGB24) ok = YES;
            }
            if (ok) {
                struct v4l2_format actual;
                memset(&actual, 0, sizeof actual);
                actual.type = V4L2_BUF_TYPE_VIDEO_CAPTURE;
                if (v4l2_ioctl(fd, VIDIOC_G_FMT, &actual) == 0
                    && actual.fmt.pix.pixelformat == V4L2_PIX_FMT_RGB24
                    && actual.fmt.pix.width >= 2 && actual.fmt.pix.height >= 2) {
                    *format = actual;
                }
                if (format->fmt.pix.width >= 2 && format->fmt.pix.width <= 8192
                    && format->fmt.pix.height >= 2 && format->fmt.pix.height <= 8192) return fd;
            }
        }
    }
    v4l2_close(fd);
    return -1;
}

// Pictures from the camera until it is closed, taken away or goes quiet.
static void LMCameraWatch(LMCameraFeed *feed, unsigned char **spare, unsigned char **fullSpare) {
    struct v4l2_format format;
    int fd = LMCameraOpen(feed->device, &format);
    if (fd < 0) return;
    LMCameraHolds(feed, YES);
    int width = (int)format.fmt.pix.width, height = (int)format.fmt.pix.height;
    int stride = MAX((int)format.fmt.pix.bytesperline, width * 3);
    size_t whole = (size_t)stride * (height - 1) + (size_t)width * 3;
    size_t size = MAX((size_t)format.fmt.pix.sizeimage, (size_t)stride * height);
    unsigned char *buffer = malloc(size);
    BOOL warmed = NO;
    // Ten seconds with nothing and the camera is opened afresh.
    for (int quiet = 0; buffer && !feed->stop && quiet < 100;) {
        ssize_t got = v4l2_read(fd, buffer, size);
        if (got >= (ssize_t)whole) {
            warmed = YES;
            LMCameraPublish(feed, buffer, width, height, stride, spare, fullSpare);
            quiet = 0;
        } else if (got > 0 && !warmed) {
            // Discard an initial partial warmup buffer on open.
            warmed = YES;
            LMCameraWait(feed, fd, 40);
        } else if (got >= 0 || errno == EAGAIN || errno == EINTR) {
            quiet++;
            LMCameraWait(feed, fd, 100);
        } else break;
    }
    free(buffer);
    v4l2_close(fd);
    LMCameraHolds(feed, NO);
}

static void *LMCameraRun(void *context) {
    LMCameraFeed *feed = context;
    // Named, so that a look at the app's threads says whether the camera is open.
    prctl(PR_SET_NAME, "lumen-camera", 0, 0, 0);
    unsigned char *spare = NULL, *fullSpare = NULL;
    if (feed->standIn) {
        // Ten pictures a second, like a camera in a dim room.
        for (int i = 0; !LMCameraWait(feed, -1, 100); i++) {
            if (!feed->frameCount) continue;
            int n = i % feed->frameCount;
            LMCameraPublish(feed, feed->frames[n], feed->frameWidths[n], feed->frameHeights[n],
                feed->frameWidths[n] * 3, &spare, &fullSpare);
        }
    } else {
        // A camera another app is using may be let go of. Keep asking.
        do LMCameraWatch(feed, &spare, &fullSpare); while (!LMCameraWait(feed, -1, 1000));
    }
    free(spare);
    free(fullSpare);
    pthread_mutex_lock(&feed->lock);
    feed->finished = 1;
    pthread_cond_signal(&feed->ended);
    pthread_mutex_unlock(&feed->lock);
    LMCameraRelease(feed);
    return NULL;
}

// A stand-in's pictures as plain RGB, so the thread shows them the way it
// shows a camera's: cut square and mirrored.
static void LMCameraLoadStandIn(LMCameraFeed *feed, NSString *source) {
    NSFileManager *files = [NSFileManager defaultManager];
    BOOL folder = NO;
    if (![files fileExistsAtPath:source isDirectory:&folder]) return;
    NSMutableArray *paths = [NSMutableArray array];
    if (folder) {
        NSArray *names = [[files contentsOfDirectoryAtPath:source error:NULL] sortedArrayUsingSelector:@selector(compare:)];
        for (NSString *name in names) [paths addObject:[source stringByAppendingPathComponent:name]];
    } else [paths addObject:source];
    if (![paths count]) return;
    feed->frames = calloc([paths count], sizeof *feed->frames);
    feed->frameWidths = calloc([paths count], sizeof *feed->frameWidths);
    feed->frameHeights = calloc([paths count], sizeof *feed->frameHeights);
    if (!feed->frames || !feed->frameWidths || !feed->frameHeights) return;
    for (NSString *path in paths) {
        NSBitmapImageRep *rep = (NSBitmapImageRep *)[NSBitmapImageRep imageRepWithContentsOfFile:path];
        if (![rep isKindOfClass:[NSBitmapImageRep class]] || [rep bitsPerSample] != 8 || [rep isPlanar]) continue;
        NSInteger width = [rep pixelsWide], height = [rep pixelsHigh], stride = [rep bytesPerRow];
        NSInteger pixel = [rep bitsPerPixel] / 8, colors = [rep samplesPerPixel] - ([rep hasAlpha] ? 1 : 0);
        const unsigned char *data = [rep bitmapData];
        if (!data || width < 2 || height < 2 || pixel < 1 || (colors != 1 && colors != 3)) continue;
        unsigned char *rgb = malloc((size_t)width * height * 3), *to = rgb;
        if (!rgb) continue;
        for (NSInteger y = 0; y < height; y++) {
            const unsigned char *from = data + y * stride;
            for (NSInteger x = 0; x < width; x++, from += pixel, to += 3) {
                to[0] = from[0];
                to[1] = from[colors == 3 ? 1 : 0];
                to[2] = from[colors == 3 ? 2 : 0];
            }
        }
        feed->frames[feed->frameCount] = rgb;
        feed->frameWidths[feed->frameCount] = (int)width;
        feed->frameHeights[feed->frameCount++] = (int)height;
    }
}

static NSBitmapImageRep *LMCameraRepFromRGB(const unsigned char *rgb, int width, int height) {
    if (!rgb || width < 1 || height < 1) return nil;
    NSBitmapImageRep *rep = [[[NSBitmapImageRep alloc] initWithBitmapDataPlanes:NULL
        pixelsWide:width pixelsHigh:height bitsPerSample:8 samplesPerPixel:3 hasAlpha:NO isPlanar:NO
        colorSpaceName:NSCalibratedRGBColorSpace bytesPerRow:width * 3 bitsPerPixel:24] autorelease];
    unsigned char *to = [rep bitmapData];
    if (!to) return nil;
    NSInteger stride = [rep bytesPerRow];
    for (int y = 0; y < height; y++)
        memcpy(to + y * stride, rgb + (size_t)y * width * 3, (size_t)width * 3);
    return rep;
}

static inline double lmPortraitSatMean(const double *sat, int stride, int gw, int gh, int x0, int y0, int x1, int y1) {
    if (x0 < 0) x0 = 0;
    if (y0 < 0) y0 = 0;
    if (x1 > gw) x1 = gw;
    if (y1 > gh) y1 = gh;
    if (x1 <= x0 || y1 <= y0) return 0.0;
    double sum = sat[y1 * stride + x1] - sat[y0 * stride + x1] - sat[y1 * stride + x0] + sat[y0 * stride + x0];
    return sum / (double)((x1 - x0) * (y1 - y0));
}

// Fast (< 2 ms) integral-image portrait detector combining YCbCr skin-tone
// likelihood across diverse skin tones with second-difference facial feature
// energy, bilateral eye symmetry, Haar eye-to-cheek/forehead dip, and head
// crown/flank boundary locking. Flat shapes and smooth gradients return NO.
static BOOL LMDetectPortraitCrop(const unsigned char *rgb, int width, int height, int stride, int pixelStep,
                                 int colorChannels, BOOL hasAlpha,
                                 CGFloat *outCX, CGFloat *outCY, CGFloat *outZoom) {
    if (outCX) *outCX = 0.5;
    if (outCY) *outCY = 0.5;
    if (outZoom) *outZoom = 1.0;
    if (!rgb || width < 32 || height < 32 || colorChannels != 3 || pixelStep < 3 || stride < width * pixelStep)
        return NO;

    int least = MIN(width, height);
    double scale = least > 120 ? 120.0 / (double)least : 1.0;
    int gw = MAX(24, MIN(240, (int)llround(width * scale)));
    int gh = MAX(24, MIN(240, (int)llround(height * scale)));
    size_t cells = (size_t)gw * (size_t)gh;
    int satStride = gw + 1;
    size_t satCount = (size_t)(gw + 1) * (size_t)(gh + 1);

    float *lum = malloc(cells * sizeof(float));
    float *skin = malloc(cells * sizeof(float));
    double *satY = calloc(satCount * 4, sizeof(double));
    if (!lum || !skin || !satY) {
        free(lum); free(skin); free(satY);
        return NO;
    }
    double *satY2 = satY + satCount;
    double *satS = satY2 + satCount;
    double *satEh = satS + satCount;

    for (int gy = 0; gy < gh; gy++) {
        int y0 = (int)((int64_t)gy * height / gh);
        int y1 = (int)((int64_t)(gy + 1) * height / gh);
        if (y1 <= y0) y1 = MIN(height, y0 + 1);
        int sy[2] = { y0, (y0 + y1) >> 1 };
        for (int gx = 0; gx < gw; gx++) {
            int x0 = (int)((int64_t)gx * width / gw);
            int x1 = (int)((int64_t)(gx + 1) * width / gw);
            if (x1 <= x0) x1 = MIN(width, x0 + 1);
            int sx[2] = { x0, (x0 + x1) >> 1 };
            float r = 0.0f, g = 0.0f, b = 0.0f;
            for (int iy = 0; iy < 2; iy++) {
                for (int ix = 0; ix < 2; ix++) {
                    const unsigned char *p = rgb + (size_t)sy[iy] * stride + (size_t)sx[ix] * pixelStep;
                    if (hasAlpha && pixelStep >= 4) {
                        float a = p[3] / 255.0f;
                        r += p[0] * a + 245.0f * (1.0f - a);
                        g += p[1] * a + 245.0f * (1.0f - a);
                        b += p[2] * a + 245.0f * (1.0f - a);
                    } else {
                        r += p[0]; g += p[1]; b += p[2];
                    }
                }
            }
            r *= 0.25f; g *= 0.25f; b *= 0.25f;
            float yv = 0.299f * r + 0.587f * g + 0.114f * b;
            float cb = 128.0f - 0.168736f * r - 0.331264f * g + 0.5f * b;
            float cr = 128.0f + 0.5f * r - 0.418688f * g - 0.081312f * b;
            float sk = 0.0f;
            if (yv >= 24.0f && yv <= 246.0f && r > b + 4.0f && g >= b - 12.0f && r >= g - 8.0f) {
                float crLo = yv < 85.0f ? 129.0f : 132.0f, crHi = 180.0f;
                float cbLo = 75.0f, cbHi = yv < 85.0f ? 129.0f : 127.0f;
                if (cr >= crLo && cr <= crHi && cb >= cbLo && cb <= cbHi) {
                    float wCr = cr < crLo + 6.0f ? (cr - crLo) / 6.0f : (cr > crHi - 8.0f ? (crHi - cr) / 8.0f : 1.0f);
                    float wCb = cb < cbLo + 7.0f ? (cb - cbLo) / 7.0f : (cb > cbHi - 6.0f ? (cbHi - cb) / 6.0f : 1.0f);
                    float rg = r > 1.0f ? g / r : 1.0f;
                    float wPaint = rg < 0.40f ? 0.0f : (rg < 0.52f ? (rg - 0.40f) / 0.12f : 1.0f);
                    sk = wCr * wCb * wPaint;
                }
            }
            lum[gy * gw + gx] = yv;
            skin[gy * gw + gx] = sk;
        }
    }

    for (int gy = 0; gy < gh; gy++) {
        double rowY = 0, rowY2 = 0, rowS = 0, rowEh = 0;
        int ym1 = MAX(0, gy - 1), yp1 = MIN(gh - 1, gy + 1);
        int ym2 = MAX(0, gy - 2), yp2 = MIN(gh - 1, gy + 2);
        int ym3 = MAX(0, gy - 3), yp3 = MIN(gh - 1, gy + 3);
        for (int gx = 0; gx < gw; gx++) {
            float yv = lum[gy * gw + gx];
            float eh = 0.0f;
            if (gy > 0 && gy + 1 < gh) {
                float d1 = fabsf(2.0f * yv - lum[ym1 * gw + gx] - lum[yp1 * gw + gx]);
                float d2 = (gy > 1 && gy + 2 < gh) ? fabsf(2.0f * yv - lum[ym2 * gw + gx] - lum[yp2 * gw + gx]) : d1;
                float d3 = (gy > 2 && gy + 3 < gh) ? fabsf(2.0f * yv - lum[ym3 * gw + gx] - lum[yp3 * gw + gx]) : d2;
                eh = (d1 + d2 + d3) / 3.0f;
            }
            rowY += yv;
            rowY2 += (double)yv * (double)yv;
            rowS += skin[gy * gw + gx];
            rowEh += eh;
            int idx = (gy + 1) * satStride + (gx + 1);
            int above = gy * satStride + (gx + 1);
            satY[idx] = satY[above] + rowY;
            satY2[idx] = satY2[above] + rowY2;
            satS[idx] = satS[above] + rowS;
            satEh[idx] = satEh[above] + rowEh;
        }
    }

    int gLeast = MIN(gw, gh);
    int minW = MAX(11, (int)llround(gLeast * 0.11));
    int maxW = MAX(minW + 2, (int)llround(gLeast * 0.65));
    double bestScore = 0.0;
    int bestX = 0, bestY = 0, bestW = 0, bestH = 0;

    for (int hw = minW; hw <= maxW; hw += MAX(1, hw / 12)) {
        int hh = MAX(13, (int)llround(hw * 1.25));
        if (hw >= gw || hh >= gh) break;
        int step = MAX(1, hw / 10);
        int inX = MAX(2, (int)llround(hw * 0.16));
        int inYTop = MAX(2, (int)llround(hh * 0.14));
        int inYBot = MAX(3, (int)llround(hh * 0.86));
        int ey0Off = (int)llround(hh * 0.25), ey1Off = MAX(ey0Off + 2, (int)llround(hh * 0.48));
        int chy0Off = (int)llround(hh * 0.50), chy1Off = MAX(chy0Off + 2, (int)llround(hh * 0.72));
        int fhy0Off = (int)llround(hh * 0.06), fhy1Off = MAX(fhy0Off + 2, (int)llround(hh * 0.24));
        int my0Off = (int)llround(hh * 0.64), my1Off = MAX(my0Off + 2, (int)llround(hh * 0.88));
        int lx0Off = (int)llround(hw * 0.15), lx1Off = MAX(lx0Off + 2, (int)llround(hw * 0.46));
        int rx0Off = (int)llround(hw * 0.54), rx1Off = MAX(rx0Off + 2, (int)llround(hw * 0.85));
        int bx0Off = (int)llround(hw * 0.42), bx1Off = MAX(bx0Off + 2, (int)llround(hw * 0.58));
        int mx0Off = (int)llround(hw * 0.24), mx1Off = MAX(mx0Off + 2, hw - mx0Off);
        int flankW = MAX(2, (int)llround(hw * 0.30));
        int flankGap = MAX(1, (int)llround(hw * 0.04));
        int aboveH = MAX(3, (int)llround(hh * 0.32));

        for (int hy = 0; hy + hh <= gh; hy += step) {
            for (int hx = 0; hx + hw <= gw; hx += step) {
                int cx0 = hx + inX, cx1 = hx + hw - inX;
                int cy0 = hy + inYTop, cy1 = hy + inYBot;
                double sCheekL = lmPortraitSatMean(satS, satStride, gw, gh, hx + lx0Off, hy + chy0Off, hx + lx1Off, hy + chy1Off);
                double sCheekR = lmPortraitSatMean(satS, satStride, gw, gh, hx + rx0Off, hy + chy0Off, hx + rx1Off, hy + chy1Off);
                if (sCheekL < 0.32 || sCheekR < 0.32) continue;
                double sForehead = lmPortraitSatMean(satS, satStride, gw, gh, hx + mx0Off, hy + fhy0Off, hx + mx1Off, hy + fhy1Off);
                double sFaceSkin = 0.38 * sCheekL + 0.38 * sCheekR + 0.24 * sForehead;
                if (sFaceSkin < 0.44) continue;

                if (hy >= 3) {
                    double sAbove = lmPortraitSatMean(satS, satStride, gw, gh, cx0, MAX(0, hy - aboveH), cx1, MAX(1, hy - 1));
                    if (sAbove > sFaceSkin - 0.22 && sAbove > 0.38) continue;
                }

                double meanY = lmPortraitSatMean(satY, satStride, gw, gh, cx0, cy0, cx1, cy1);
                double meanY2 = lmPortraitSatMean(satY2, satStride, gw, gh, cx0, cy0, cx1, cy1);
                double stdY = sqrt(MAX(0.0, meanY2 - meanY * meanY));
                if (stdY < 6.5) continue;

                double ehL = lmPortraitSatMean(satEh, satStride, gw, gh, hx + lx0Off, hy + ey0Off, hx + lx1Off, hy + ey1Off);
                double ehR = lmPortraitSatMean(satEh, satStride, gw, gh, hx + rx0Off, hy + ey0Off, hx + rx1Off, hy + ey1Off);
                if (ehL < 1.35 || ehR < 1.35) continue;

                double yL = lmPortraitSatMean(satY, satStride, gw, gh, hx + lx0Off, hy + ey0Off, hx + lx1Off, hy + ey1Off);
                double yR = lmPortraitSatMean(satY, satStride, gw, gh, hx + rx0Off, hy + ey0Off, hx + rx1Off, hy + ey1Off);
                if (fabs(yL - yR) > 42.0) continue;

                double yCheekL = lmPortraitSatMean(satY, satStride, gw, gh, hx + lx0Off, hy + chy0Off, hx + lx1Off, hy + chy1Off);
                double yCheekR = lmPortraitSatMean(satY, satStride, gw, gh, hx + rx0Off, hy + chy0Off, hx + rx1Off, hy + chy1Off);
                double yForehead = lmPortraitSatMean(satY, satStride, gw, gh, hx + mx0Off, hy + fhy0Off, hx + mx1Off, hy + fhy1Off);
                double yBridge = lmPortraitSatMean(satY, satStride, gw, gh, hx + bx0Off, hy + ey0Off, hx + bx1Off, hy + ey1Off);
                double yEyes = 0.5 * (yL + yR);
                double eyeDipL = MAX(yCheekL - yL, yForehead - yL);
                double eyeDipR = MAX(yCheekR - yR, yForehead - yR);
                double eyeDip = 0.5 * (eyeDipL + eyeDipR);
                if (eyeDipL < 1.5 || eyeDipR < 1.5 || MAX(eyeDip, 0.5 * (yForehead + yBridge) - yEyes) < 3.0) continue;

                double ehMouth = lmPortraitSatMean(satEh, satStride, gw, gh, hx + mx0Off, hy + my0Off, hx + mx1Off, hy + my1Off);
                if (ehMouth < 1.1) continue;

                double sFlankL = hx > flankGap ? lmPortraitSatMean(satS, satStride, gw, gh, hx - flankGap - flankW, cy0, hx - flankGap, cy1) : 0.0;
                double sFlankR = hx + hw + flankGap < gw ? lmPortraitSatMean(satS, satStride, gw, gh, hx + hw + flankGap, cy0, hx + hw + flankGap + flankW, cy1) : 0.0;
                double flankContrast = sFaceSkin - 0.5 * (sFlankL + sFlankR);
                if (flankContrast < 0.22) continue;

                double sAbove = hy >= 3 ? lmPortraitSatMean(satS, satStride, gw, gh, cx0, MAX(0, hy - aboveH), cx1, MAX(1, hy - 1)) : 0.0;
                double topContrast = MAX(0.0, sFaceSkin - sAbove);

                double sym = 1.0 - MIN(0.55, fabs(yL - yR) / 70.0);
                double eyeDetail = MIN(16.0, 0.5 * (ehL + ehR) + MIN(ehL, ehR));
                double mouthDetail = MIN(9.0, ehMouth);
                double dipScore = MIN(26.0, eyeDip);
                double scalePrior = pow((double)hw / (double)gLeast, 0.30);
                double centerBias = 1.0 - 0.15 * fabs(((hx + 0.5 * hw) / gw) - 0.5);
                double score = sFaceSkin * (0.40 + flankContrast + 0.45 * topContrast)
                    * (eyeDetail + 0.85 * dipScore + 0.45 * mouthDetail)
                    * sym * scalePrior * centerBias;

                if (score > bestScore) {
                    bestScore = score;
                    bestX = hx; bestY = hy; bestW = hw; bestH = hh;
                }
            }
        }
    }

    free(lum); free(skin); free(satY);
    if (bestScore < 3.6 || bestW <= 0 || bestH <= 0) return NO;

    double faceCX = ((double)bestX + 0.5 * (double)bestW) / (double)gw;
    double faceCY = ((double)bestY + 0.5 * (double)bestH) / (double)gh;
    double foreheadTopPx = ((double)bestY / (double)gh) * (double)height;
    double faceHPx = ((double)bestH / (double)gh) * (double)height;
    double faceWPx = ((double)bestW / (double)gw) * (double)width;
    double headExtent = MAX(faceHPx, faceWPx * 1.25);
    double desiredSide = MAX(1.0, headExtent * 2.45);
    double rawZoom = (double)least / desiredSide;
    double zoom = rawZoom < 1.0 ? 1.0 : (rawZoom > 2.5 ? 2.5 : rawZoom);
    if (rawZoom >= 1.04 && zoom < 1.28) zoom = 1.28;

    double cropSide = (double)least / zoom;
    double halfX = MIN(0.5, 0.5 * cropSide / (double)width);
    double halfY = MIN(0.5, 0.5 * cropSide / (double)height);
    double targetCY = faceCY + 0.03 * (cropSide / (double)height);
    double maxCropTop = foreheadTopPx - 0.32 * headExtent;
    if (targetCY * (double)height - 0.5 * cropSide > maxCropTop)
        targetCY = (maxCropTop + 0.5 * cropSide) / (double)height;
    double cx = MAX(halfX, MIN(1.0 - halfX, faceCX));
    double cy = MAX(halfY, MIN(1.0 - halfY, targetCY));

    if (outCX) *outCX = (CGFloat)cx;
    if (outCY) *outCY = (CGFloat)cy;
    if (outZoom) *outZoom = (CGFloat)zoom;
    return YES;
}

BOOL LMDetectPortraitFocus(NSBitmapImageRep *rep, CGFloat *outCenterX, CGFloat *outCenterY, CGFloat *outZoom) {
    if (outCenterX) *outCenterX = 0.5;
    if (outCenterY) *outCenterY = 0.5;
    if (outZoom) *outZoom = 1.0;
    if (![rep isKindOfClass:[NSBitmapImageRep class]] || [rep bitsPerSample] != 8 || [rep isPlanar]) return NO;
    const unsigned char *data = [rep bitmapData];
    int width = (int)[rep pixelsWide], height = (int)[rep pixelsHigh], stride = (int)[rep bytesPerRow];
    int pixelStep = (int)([rep bitsPerPixel] / 8);
    BOOL hasAlpha = [rep hasAlpha];
    int colors = (int)[rep samplesPerPixel] - (hasAlpha ? 1 : 0);
    if (!data || width < 32 || height < 32 || pixelStep < 3 || colors != 3) return NO;
    return LMDetectPortraitCrop(data, width, height, stride, pixelStep, colors, hasAlpha,
                                outCenterX, outCenterY, outZoom);
}

// Convert any NSImage (PNG, JPEG, RGBA, grayscale, or drawn image) into a clean
// 24-bit RGB NSBitmapImageRep capped at LMCameraFullMax on its longer edge.
static NSBitmapImageRep *LMCameraBitmapFromImage(NSImage *image, BOOL mirror) {
    if (!image) return nil;
    NSBitmapImageRep *best = nil;
    NSInteger bestArea = 0;
    for (NSImageRep *candidate in [image representations]) {
        if ([candidate isKindOfClass:[NSBitmapImageRep class]]) {
            NSBitmapImageRep *b = (NSBitmapImageRep *)candidate;
            NSInteger area = [b pixelsWide] * [b pixelsHigh];
            if (area > bestArea) { bestArea = area; best = b; }
        }
    }
    if (best && [best bitsPerSample] == 8 && ![best isPlanar] && [best bitmapData]) {
        int sw = (int)[best pixelsWide], sh = (int)[best pixelsHigh], stride = (int)[best bytesPerRow];
        int pixel = (int)([best bitsPerPixel] / 8);
        BOOL alpha = [best hasAlpha];
        int colors = (int)[best samplesPerPixel] - (alpha ? 1 : 0);
        if (sw >= 2 && sh >= 2 && pixel >= 1 && (colors == 1 || colors == 3)) {
            int maxEdge = MAX(sw, sh);
            double ratio = maxEdge > LMCameraFullMax ? (double)LMCameraFullMax / (double)maxEdge : 1.0;
            int dw = MAX(2, (int)llround(sw * ratio)), dh = MAX(2, (int)llround(sh * ratio));
            NSBitmapImageRep *out = [[[NSBitmapImageRep alloc] initWithBitmapDataPlanes:NULL
                pixelsWide:dw pixelsHigh:dh bitsPerSample:8 samplesPerPixel:3 hasAlpha:NO isPlanar:NO
                colorSpaceName:NSCalibratedRGBColorSpace bytesPerRow:dw * 3 bitsPerPixel:24] autorelease];
            unsigned char *dst = [out bitmapData];
            const unsigned char *src = [best bitmapData];
            if (!dst) return nil;
            NSInteger outStride = [out bytesPerRow];
            for (int y = 0; y < dh; y++) {
                double sy = (y + 0.5) * (double)sh / (double)dh - 0.5;
                int y0 = MAX(0, MIN(sh - 1, (int)floor(sy))), y1 = MIN(sh - 1, y0 + 1);
                double fy = MAX(0.0, MIN(1.0, sy - floor(sy)));
                unsigned char *rowOut = dst + y * outStride;
                for (int x = 0; x < dw; x++, rowOut += 3) {
                    int mx = mirror ? (dw - 1 - x) : x;
                    double sx = (mx + 0.5) * (double)sw / (double)dw - 0.5;
                    int x0 = MAX(0, MIN(sw - 1, (int)floor(sx))), x1 = MIN(sw - 1, x0 + 1);
                    double fx = MAX(0.0, MIN(1.0, sx - floor(sx)));
                    const unsigned char *p00 = src + (size_t)y0 * stride + (size_t)x0 * pixel;
                    const unsigned char *p10 = src + (size_t)y0 * stride + (size_t)x1 * pixel;
                    const unsigned char *p01 = src + (size_t)y1 * stride + (size_t)x0 * pixel;
                    const unsigned char *p11 = src + (size_t)y1 * stride + (size_t)x1 * pixel;
                    for (int c = 0; c < 3; c++) {
                        int ch = colors == 3 ? c : 0;
                        double c00 = p00[ch], c10 = p10[ch], c01 = p01[ch], c11 = p11[ch];
                        if (alpha && pixel > colors) {
                            double a00 = p00[colors] / 255.0, a10 = p10[colors] / 255.0;
                            double a01 = p01[colors] / 255.0, a11 = p11[colors] / 255.0;
                            c00 = c00 * a00 + 255.0 * (1.0 - a00);
                            c10 = c10 * a10 + 255.0 * (1.0 - a10);
                            c01 = c01 * a01 + 255.0 * (1.0 - a01);
                            c11 = c11 * a11 + 255.0 * (1.0 - a11);
                        }
                        double v0 = c00 * (1.0 - fx) + c10 * fx;
                        double v1 = c01 * (1.0 - fx) + c11 * fx;
                        int val = (int)llround(v0 * (1.0 - fy) + v1 * fy);
                        rowOut[c] = (unsigned char)MAX(0, MIN(255, val));
                    }
                }
            }
            return out;
        }
    }
    NSSize sz = [image size];
    if (sz.width < 2 || sz.height < 2) return nil;
    double maxEdge = MAX(sz.width, sz.height);
    double ratio = maxEdge > LMCameraFullMax ? (double)LMCameraFullMax / maxEdge : 1.0;
    int dw = MAX(2, (int)llround(sz.width * ratio)), dh = MAX(2, (int)llround(sz.height * ratio));
    NSBitmapImageRep *rgba = [[[NSBitmapImageRep alloc] initWithBitmapDataPlanes:NULL
        pixelsWide:dw pixelsHigh:dh bitsPerSample:8 samplesPerPixel:4 hasAlpha:YES isPlanar:NO
        colorSpaceName:NSCalibratedRGBColorSpace bytesPerRow:dw * 4 bitsPerPixel:32] autorelease];
    NSGraphicsContext *ctx = rgba ? [NSGraphicsContext graphicsContextWithBitmapImageRep:rgba] : nil;
    if (!ctx || ![rgba bitmapData]) return nil;
    [NSGraphicsContext saveGraphicsState];
    [NSGraphicsContext setCurrentContext:ctx];
    [[NSColor whiteColor] setFill];
    NSRectFill(NSMakeRect(0, 0, dw, dh));
    [image drawInRect:NSMakeRect(0, 0, dw, dh) fromRect:NSZeroRect
        operation:NSCompositeSourceOver fraction:1.0];
    [ctx flushGraphics];
    [NSGraphicsContext restoreGraphicsState];
    NSImage *tmp = [[[NSImage alloc] initWithSize:NSMakeSize(dw, dh)] autorelease];
    [tmp addRepresentation:rgba];
    return LMCameraBitmapFromImage(tmp, mirror);
}

// Bilinearly resample a square crop from a 24-bit RGB source bitmap.
static NSBitmapImageRep *LMCameraRenderCrop(NSBitmapImageRep *source, CGFloat centerX, CGFloat centerY,
                                            CGFloat zoom, BOOL forceCroppedSide) {
    if (!source || ![source bitmapData]) return nil;
    int sw = (int)[source pixelsWide], sh = (int)[source pixelsHigh], stride = (int)[source bytesPerRow];
    int pixel = (int)([source bitsPerPixel] / 8);
    if (sw < 2 || sh < 2 || pixel < 3) return nil;
    int least = MIN(sw, sh);
    double z = zoom < 1.0 ? 1.0 : (zoom > 3.0 ? 3.0 : (double)zoom);
    BOOL defaultFrame = !forceCroppedSide && fabs(z - 1.0) < 0.001
        && fabs(centerX - 0.5) < 0.001 && fabs(centerY - 0.5) < 0.001;
    int step = (least + LMCameraSideMax - 1) / LMCameraSideMax;
    int outSide = defaultFrame ? MAX(2, least / step) : LMCameraCroppedSide;

    double cropSide = (double)least / z;
    double halfX = MIN(0.5, 0.5 * cropSide / (double)sw);
    double halfY = MIN(0.5, 0.5 * cropSide / (double)sh);
    double cx = MAX(halfX, MIN(1.0 - halfX, (double)centerX));
    double cy = MAX(halfY, MIN(1.0 - halfY, (double)centerY));
    double left = cx * (double)sw - 0.5 * cropSide;
    double top = cy * (double)sh - 0.5 * cropSide;

    NSBitmapImageRep *out = [[[NSBitmapImageRep alloc] initWithBitmapDataPlanes:NULL
        pixelsWide:outSide pixelsHigh:outSide bitsPerSample:8 samplesPerPixel:3 hasAlpha:NO isPlanar:NO
        colorSpaceName:NSCalibratedRGBColorSpace bytesPerRow:outSide * 3 bitsPerPixel:24] autorelease];
    unsigned char *dst = [out bitmapData];
    const unsigned char *src = [source bitmapData];
    if (!dst) return nil;
    NSInteger outStride = [out bytesPerRow];
    for (int y = 0; y < outSide; y++) {
        double sy = top + ((double)y + 0.5) * cropSide / (double)outSide - 0.5;
        int y0 = MAX(0, MIN(sh - 1, (int)floor(sy))), y1 = MIN(sh - 1, y0 + 1);
        double fy = MAX(0.0, MIN(1.0, sy - floor(sy)));
        unsigned char *rowOut = dst + y * outStride;
        for (int x = 0; x < outSide; x++, rowOut += 3) {
            double sx = left + ((double)x + 0.5) * cropSide / (double)outSide - 0.5;
            int x0 = MAX(0, MIN(sw - 1, (int)floor(sx))), x1 = MIN(sw - 1, x0 + 1);
            double fx = MAX(0.0, MIN(1.0, sx - floor(sx)));
            const unsigned char *p00 = src + (size_t)y0 * stride + (size_t)x0 * pixel;
            const unsigned char *p10 = src + (size_t)y0 * stride + (size_t)x1 * pixel;
            const unsigned char *p01 = src + (size_t)y1 * stride + (size_t)x0 * pixel;
            const unsigned char *p11 = src + (size_t)y1 * stride + (size_t)x1 * pixel;
            for (int c = 0; c < 3; c++) {
                double v0 = p00[c] * (1.0 - fx) + p10[c] * fx;
                double v1 = p01[c] * (1.0 - fx) + p11[c] * fx;
                int val = (int)llround(v0 * (1.0 - fy) + v1 * fy);
                rowOut[c] = (unsigned char)MAX(0, MIN(255, val));
            }
        }
    }
    return out;
}

@implementation LMCamera
- (id)initWithDevice:(NSString *)path {
    if ((self = [super init])) device = [path copy];
    return self;
}
- (void)dealloc {
    [self close];
    [device release];
    [super dealloc];
}
- (BOOL)isOpen { return feed != NULL; }
- (void)open {
    if (feed) return;
    LMCameraFeed *fresh = calloc(1, sizeof *fresh);
    if (!fresh) return;
    if (pipe(fresh->wake) != 0) { free(fresh); return; }
    for (int i = 0; i < 2; i++) {
        fcntl(fresh->wake[i], F_SETFD, FD_CLOEXEC);
        fcntl(fresh->wake[i], F_SETFL, O_NONBLOCK);
    }
    pthread_mutex_init(&fresh->lock, NULL);
    pthread_cond_init(&fresh->ended, NULL);
    NSString *path = device;
    const char *named = getenv("LUMEN_CAMERA_SOURCE");
    if (named && *named) {
        struct stat info;
        if (stat(named, &info) == 0 && S_ISCHR(info.st_mode)) path = [NSString stringWithUTF8String:named];
        else {
            fresh->standIn = YES;
            LMCameraLoadStandIn(fresh, [NSString stringWithUTF8String:named]);
        }
    }
    fresh->device = strdup([path length] ? [path fileSystemRepresentation] : "");
    fresh->owners = 2;
    if (!fresh->device || pthread_create(&fresh->thread, NULL, LMCameraRun, fresh) != 0) {
        fresh->owners = 1;
        LMCameraRelease(fresh);
        return;
    }
    feed = fresh;
    seen = 0;
}
- (void)close {
    if (!feed) return;
    LMCameraFeed *old = feed;
    feed = NULL;
    old->stop = 1;
    if (write(old->wake[1], "", 1) < 0) {}   // The thread also looks every tenth of a second.
    // Letting go takes the camera a moment. One that will not answer is left
    // to finish by itself, so the way out of the page always works.
    struct timespec limit;
    clock_gettime(CLOCK_REALTIME, &limit);
    limit.tv_sec += 2;
    pthread_mutex_lock(&old->lock);
    while (!old->finished && pthread_cond_timedwait(&old->ended, &old->lock, &limit) == 0) {}
    BOOL done = old->finished;
    pthread_mutex_unlock(&old->lock);
    if (done) pthread_join(old->thread, NULL);
    else pthread_detach(old->thread);
    LMCameraRelease(old);
}
- (NSBitmapImageRep *)nextPicture {
    return [self capturePicture:NULL];
}
- (NSBitmapImageRep *)capturePicture:(NSBitmapImageRep **)outFull {
    if (outFull) *outFull = nil;
    if (!feed) return nil;
    NSBitmapImageRep *rep = nil;
    pthread_mutex_lock(&feed->lock);
    if (feed->serial != seen && feed->square && feed->side > 0) {
        rep = LMCameraRepFromRGB(feed->square, feed->side, feed->side);
        if (rep) seen = feed->serial;
    }
    if (outFull && feed->full && feed->fullWidth > 0 && feed->fullHeight > 0) {
        *outFull = LMCameraRepFromRGB(feed->full, feed->fullWidth, feed->fullHeight);
    }
    pthread_mutex_unlock(&feed->lock);
    return rep;
}
@end

enum {
    LMCameraPillNone = 0,
    LMCameraPillMinus = 1,
    LMCameraPillPlus = 2,
    LMCameraPillMode = 3
};

NSString * const LMCameraDidPauseNotification = @"LMCameraDidPauseNotification";

// LumenStep's theme: when a key or the pointer was last used in a window, on
// LMMotionNow's clock, and 0 for a window nobody has used. See lmNoteInput in
// theme/Lumen.m.
@interface NSObject (LumenInput)
- (NSTimeInterval)lumenInputTimeInWindow:(NSWindow *)window;
// For what acts without a key or the pointer, as the accessibility bridge does.
- (void)lumenNoteInputInWindow:(NSWindow *)window;
@end

// How long a camera stays on in a window nobody uses, in seconds.
static NSTimeInterval LMCameraUnused(void) {
    const char *sooner = getenv("LUMEN_CAMERA_UNUSED");
    long asked = sooner ? atol(sooner) : 0;
    return (asked > 0 && asked < LMTimeCameraUnused ? asked : LMTimeCameraUnused) / 1000.0;
}
// From the Wayland backend, about a window that no screen shows any more.
static NSString * const LMCameraWindowLeftScreens = @"LumenWindowDidLeaveScreens";
static NSString * const LMCameraSessionDidLock = @"LMCameraSessionDidLock";

// The session marks a locked screen with a file named "locked" in its runtime
// folder: login/lock makes it before the lock screen is up and removes it at
// unlock. Going idle, sleep and a lock asked of logind all lock that way. The
// folder is watched, never polled. A session with no such folder has no lock
// screen either, and the rules about the window still hold there.
@interface LMCameraLockWatch : NSObject <RunLoopEvents>
+ (void)begin;
+ (BOOL)locked;
@end

static int LMCameraLockFD = -1;

@implementation LMCameraLockWatch
+ (NSString *)folder {
    const char *run = getenv("LUMEN_RUN");
    if (!run || *run != '/') run = getenv("XDG_RUNTIME_DIR");
    return run && *run == '/' ? [[NSFileManager defaultManager] stringWithFileSystemRepresentation:run length:strlen(run)] : nil;
}
+ (BOOL)locked {
    NSString *folder = [self folder];
    return folder && !access([[folder stringByAppendingPathComponent:@"locked"] fileSystemRepresentation], F_OK);
}
+ (void)begin {
    static LMCameraLockWatch *watch;
    if (watch) return;
    watch = [self new];
    NSString *folder = [self folder];
    if (!folder) return;
    int fd = inotify_init1(IN_NONBLOCK | IN_CLOEXEC);
    if (fd < 0) return;
    if (inotify_add_watch(fd, [folder fileSystemRepresentation], IN_CREATE | IN_MOVED_TO) < 0) {
        close(fd);
        return;
    }
    LMCameraLockFD = fd;
    // A sheet or a menu being tracked must not keep a camera open on a locked screen.
    for (NSString *mode in [NSArray arrayWithObjects:NSDefaultRunLoopMode, NSModalPanelRunLoopMode,
             NSEventTrackingRunLoopMode, nil])
        [[NSRunLoop mainRunLoop] addEvent:(void *)(intptr_t)fd type:ET_RDESC watcher:watch forMode:mode];
}
- (void)receivedEvent:(void *)data type:(RunLoopEventType)type extra:(void *)extra forMode:(NSString *)mode {
    // Names are at most NAME_MAX long, so this holds several events and always one.
    char buffer[4096] __attribute__((aligned(__alignof__(struct inotify_event))));
    BOOL locked = NO;
    ssize_t count;
    while ((count = read(LMCameraLockFD, buffer, sizeof buffer)) > 0) {
        for (char *at = buffer; at < buffer + count;) {
            const struct inotify_event *event = (const struct inotify_event *)at;
            // Too many to keep is told without a name: look instead.
            if (event->mask & IN_Q_OVERFLOW) locked = locked || [LMCameraLockWatch locked];
            else if (event->len && !strcmp(event->name, "locked")) locked = YES;
            at += sizeof *event + event->len;
        }
    }
    if (locked) [[NSNotificationCenter defaultCenter] postNotificationName:LMCameraSessionDidLock object:nil];
}
@end

@interface LMCameraView (LMWords)
- (BOOL)lmHasWords;
@end
@interface LMSetupPhoto (LMWords)
- (void)lmCameraChanged;
@end

@implementation LMCameraView
- (id)initWithFrame:(NSRect)frame {
    if (!(self = [super initWithFrame:frame])) return nil;
    cropCenterX = 0.5;
    cropCenterY = 0.5;
    cropZoom = 1.0;
    autoCenterX = 0.5;
    autoCenterY = 0.5;
    autoZoom = 1.0;
    NSNotificationCenter *center = [NSNotificationCenter defaultCenter];
    [center addObserver:self selector:@selector(lmRepaint:) name:LMAppearanceDidChangeNotification object:nil];
    [center addObserver:self selector:@selector(lmLeave:) name:NSApplicationWillTerminateNotification object:nil];
    [center addObserver:self selector:@selector(lmAway:) name:NSApplicationDidHideNotification object:nil];
    [center addObserver:self selector:@selector(lmAway:) name:LMCameraSessionDidLock object:nil];
    return self;
}
- (void)dealloc {
    [[NSNotificationCenter defaultCenter] removeObserver:self];
    [self stop];
    [picture release];
    [sourceRep release];
    [viewName release]; [starting release]; [live release]; [silent release]; [still release]; [paused release];
    [super dealloc];
}
- (BOOL)isFlipped { return YES; }
- (LMCameraState)state { return state; }
- (void)setInteractiveCrop:(BOOL)enabled {
    if (interactiveCrop == enabled) return;
    interactiveCrop = enabled;
    [self setNeedsDisplay:YES];
}
- (BOOL)interactiveCrop { return interactiveCrop; }
- (BOOL)hasSmartCrop { return hasAutoCrop; }
- (CGFloat)cropZoom { return cropZoom; }
- (NSPoint)cropCenter { return NSMakePoint(cropCenterX, cropCenterY); }

- (void)lmClampCrop {
    if (cropZoom < 1.0) cropZoom = 1.0;
    if (cropZoom > 3.0) cropZoom = 3.0;
    if (!sourceRep) {
        cropCenterX = 0.5;
        cropCenterY = 0.5;
        return;
    }
    CGFloat sw = MAX(1.0, (CGFloat)[sourceRep pixelsWide]);
    CGFloat sh = MAX(1.0, (CGFloat)[sourceRep pixelsHigh]);
    CGFloat least = MIN(sw, sh);
    CGFloat cropSide = least / cropZoom;
    CGFloat halfX = MIN(0.5, 0.5 * cropSide / sw);
    CGFloat halfY = MIN(0.5, 0.5 * cropSide / sh);
    if (cropCenterX < halfX) cropCenterX = halfX;
    if (cropCenterX > 1.0 - halfX) cropCenterX = 1.0 - halfX;
    if (cropCenterY < halfY) cropCenterY = halfY;
    if (cropCenterY > 1.0 - halfY) cropCenterY = 1.0 - halfY;
}
- (void)lmRebuildCropIfNeeded {
    if (!cropDirty || !sourceRep) return;
    NSBitmapImageRep *cropped = LMCameraRenderCrop(sourceRep, cropCenterX, cropCenterY, cropZoom, fileSource);
    if (cropped) {
        NSImage *image = [[NSImage alloc] initWithSize:NSMakeSize([cropped pixelsWide], [cropped pixelsHigh])];
        [image setCacheMode:NSImageCacheNever];
        [image addRepresentation:cropped];
        [picture release];
        picture = image;
    }
    cropDirty = NO;
}
- (NSImage *)photo {
    if (state != LMCameraStill) return nil;
    [self lmRebuildCropIfNeeded];
    return [[picture retain] autorelease];
}
- (NSImage *)croppedPhoto {
    return [self photo];
}
- (void)setCropCenter:(NSPoint)center zoom:(CGFloat)zoom {
    if (state != LMCameraStill || !sourceRep) return;
    CGFloat prevX = cropCenterX, prevY = cropCenterY, prevZ = cropZoom;
    cropCenterX = center.x;
    cropCenterY = center.y;
    cropZoom = zoom;
    [self lmClampCrop];
    if (fabs(cropCenterX - prevX) > 1e-5 || fabs(cropCenterY - prevY) > 1e-5 || fabs(cropZoom - prevZ) > 1e-5) {
        cropDirty = YES;
        [self setNeedsDisplay:YES];
    }
}
- (void)zoomBy:(CGFloat)delta {
    [self setCropCenter:NSMakePoint(cropCenterX, cropCenterY) zoom:cropZoom + delta];
}
- (void)panByX:(CGFloat)dx Y:(CGFloat)dy {
    if (state != LMCameraStill || !sourceRep) return;
    CGFloat sw = MAX(1.0, (CGFloat)[sourceRep pixelsWide]);
    CGFloat sh = MAX(1.0, (CGFloat)[sourceRep pixelsHigh]);
    CGFloat cropSide = MIN(sw, sh) / MAX(1.0, cropZoom);
    [self setCropCenter:NSMakePoint(cropCenterX + dx * (cropSide / sw),
                                    cropCenterY + dy * (cropSide / sh)) zoom:cropZoom];
}
- (void)applySmartCrop {
    if (state != LMCameraStill || !sourceRep || !hasAutoCrop) return;
    [self setCropCenter:NSMakePoint(autoCenterX, autoCenterY) zoom:autoZoom];
}
- (void)resetCrop {
    if (state != LMCameraStill || !sourceRep) return;
    [self setCropCenter:NSMakePoint(0.5, 0.5) zoom:1.0];
}
- (BOOL)lmIsAtSmartCrop {
    if (!hasAutoCrop) return NO;
    return fabs(cropZoom - autoZoom) < 0.025
        && fabs(cropCenterX - autoCenterX) < 0.02
        && fabs(cropCenterY - autoCenterY) < 0.02;
}
- (BOOL)lmIsAtDefaultCrop {
    return fabs(cropZoom - 1.0) < 0.01
        && fabs(cropCenterX - 0.5) < 0.01
        && fabs(cropCenterY - 0.5) < 0.01;
}

- (void)lmRepaint:(NSNotification *)note { [self setNeedsDisplay:YES]; }
- (void)lmLeave:(NSNotification *)note { [self stop]; }
// A view that is not in a window shows nothing, so its camera is closed.
- (void)viewWillMoveToWindow:(NSWindow *)next {
    NSNotificationCenter *center = [NSNotificationCenter defaultCenter];
    NSArray *away = [NSArray arrayWithObjects:NSWindowDidMiniaturizeNotification, LMCameraWindowLeftScreens, nil];
    if ([self window]) {
        [center removeObserver:self name:NSWindowWillCloseNotification object:[self window]];
        for (NSString *name in away) [center removeObserver:self name:name object:[self window]];
    }
    if (next) {
        [center addObserver:self selector:@selector(lmLeave:) name:NSWindowWillCloseNotification object:next];
        for (NSString *name in away) [center addObserver:self selector:@selector(lmAway:) name:name object:next];
    } else [self stop];
    [super viewWillMoveToWindow:next];
}
- (void)setPausedSentence:(NSString *)sentence {
    [paused autorelease]; paused = [sentence copy];
    [self setNeedsDisplay:YES];
}
- (void)setName:(NSString *)name starting:(NSString *)first live:(NSString *)second
         silent:(NSString *)third still:(NSString *)fourth {
    [viewName autorelease]; viewName = [name copy];
    [starting autorelease]; starting = [first copy];
    [live autorelease]; live = [second copy];
    [silent autorelease]; silent = [third copy];
    [still autorelease]; still = [fourth copy];
    [self setNeedsDisplay:YES];
}
- (NSString *)lmSentence {
    return state == LMCameraStarting ? starting : state == LMCameraLive ? live
        : state == LMCameraSilent ? silent : state == LMCameraStill ? still
        : state == LMCameraPaused ? paused : nil;
}
// What a person has to read, where the picture would be.
- (BOOL)lmHasWords { return (state == LMCameraSilent || state == LMCameraPaused) && [[self lmSentence] length]; }
- (void)lmEnter:(LMCameraState)next {
    if (state == next) return;
    state = next;
    if ([[self superview] respondsToSelector:@selector(lmCameraChanged)]) [(LMSetupPhoto *)[self superview] lmCameraChanged];
    LMSetupAnnounce(self, [self lmSentence]);
    [self setNeedsDisplay:YES];
    // A camera's picture is not an input event. Tell assistive technology the words changed.
    [[self window] update];
}
- (void)lmShow:(NSBitmapImageRep *)rep {
    NSImage *image = [[NSImage alloc] initWithSize:NSMakeSize([rep pixelsWide], [rep pixelsHigh])];
    [image setCacheMode:NSImageCacheNever];
    [image addRepresentation:rep];
    [picture release];
    picture = image;
    [self setNeedsDisplay:YES];
}
- (void)lmClose {
    [clock invalidate];
    clock = nil;
    [camera close];
    [camera release];
    camera = nil;
}
- (void)lmForgetPicture {
    [picture release];
    picture = nil;
    [sourceRep release];
    sourceRep = nil;
    hasAutoCrop = NO;
    cropDirty = NO;
    draggingCrop = NO;
    pressedControl = 0;
}
- (void)stop {
    [self lmClose];
    if (state == LMCameraStill) return;
    [self lmForgetPicture];
    [self lmEnter:LMCameraOff];
}
// Nobody can see the picture any more: the camera closes, and stays closed
// until the person asks for it again. A photo is not a camera, and stays.
- (void)lmAway:(NSNotification *)note {
    if (!camera) return;
    [self lmClose];
    [self lmForgetPicture];
    [self lmEnter:LMCameraPaused];
    [[NSNotificationCenter defaultCenter] postNotificationName:LMCameraDidPauseNotification object:self];
    // What the app changed in answer, such as a button's words, followed no input event either.
    [[self window] update];
}
- (void)startWithDevice:(NSString *)path {
    [self lmClose];
    [self lmForgetPicture];
    fileSource = NO;
    cropCenterX = 0.5;
    cropCenterY = 0.5;
    cropZoom = 1.0;
    [LMCameraLockWatch begin];
    // Asked for where nobody could see it, the camera stays closed.
    if ([[self window] isMiniaturized] || [LMCameraLockWatch locked]) {
        [self lmEnter:LMCameraPaused];
        return;
    }
    camera = [[LMCamera alloc] initWithDevice:path];
    [camera open];
    since = used = LMMotionNow();
    unused = LMCameraUnused();
    drawn = cost = 0;
    waiting = NO;
    clock = [NSTimer scheduledTimerWithTimeInterval:LMTimeCameraFrame / 1000.0 target:self
        selector:@selector(lmTick:) userInfo:nil repeats:YES];
    [[NSRunLoop currentRunLoop] addTimer:clock forMode:NSEventTrackingRunLoopMode];
    [[NSRunLoop currentRunLoop] addTimer:clock forMode:NSModalPanelRunLoopMode];
    state = LMCameraOff;
    [self lmEnter:LMCameraStarting];
}
- (void)lmTick:(NSTimer *)timer {
    NSTimeInterval now = LMMotionNow();
    NSBitmapImageRep *rep = [camera nextPicture];
    if (rep) {
        since = now;
        // One picture is drawn before the next is shown, and drawing gets a
        // third of the time at most. A slow renderer shows fewer pictures
        // instead of falling behind. A view nobody can see is not waited for.
        if ((!waiting || now - drawn > 0.5) && now - drawn >= 2 * cost) {
            waiting = YES;
            [self lmShow:rep];
            [self lmEnter:LMCameraLive];
        }
    } else if (now - since > LMTimeCameraSilent / 1000.0 && state != LMCameraSilent) {
        [picture release];
        picture = nil;
        [self lmEnter:LMCameraSilent];
    }
    // Left on in a window nobody uses, the camera goes off as it does when nobody can see it.
    id theme = [GSTheme theme];
    if ([theme respondsToSelector:@selector(lumenInputTimeInWindow:)])
        used = MAX(used, [theme lumenInputTimeInWindow:[self window]]);
    if (now - used > unused) [self lmAway:nil];
}
- (NSImage *)takePhoto {
    if (state != LMCameraLive || !picture) return nil;
    NSBitmapImageRep *full = nil;
    NSBitmapImageRep *newest = [camera capturePicture:&full];
    if (newest) [self lmShow:newest];
    [self lmClose];
    if (!full) full = LMCameraBitmapFromImage(picture, NO);
    [sourceRep release];
    sourceRep = [full retain];
    fileSource = NO;
    draggingCrop = NO;
    pressedControl = 0;
    hasAutoCrop = sourceRep ? LMDetectPortraitFocus(sourceRep, &autoCenterX, &autoCenterY, &autoZoom) : NO;
    if (hasAutoCrop) {
        cropCenterX = autoCenterX;
        cropCenterY = autoCenterY;
        cropZoom = autoZoom;
        [self lmClampCrop];
        cropDirty = YES;
        [self lmRebuildCropIfNeeded];
    } else {
        cropCenterX = 0.5;
        cropCenterY = 0.5;
        cropZoom = 1.0;
        cropDirty = NO;
    }
    [self lmEnter:LMCameraStill];
    return [[picture retain] autorelease];
}
- (void)showPhoto:(NSImage *)photo {
    [self lmClose];
    [photo retain];
    [picture release];
    picture = photo;
    [sourceRep release];
    sourceRep = photo ? [LMCameraBitmapFromImage(photo, NO) retain] : nil;
    fileSource = NO;
    hasAutoCrop = NO;
    autoCenterX = 0.5;
    autoCenterY = 0.5;
    autoZoom = 1.0;
    cropCenterX = 0.5;
    cropCenterY = 0.5;
    cropZoom = 1.0;
    cropDirty = NO;
    draggingCrop = NO;
    pressedControl = 0;
    state = photo ? LMCameraStill : LMCameraOff;
    [self setNeedsDisplay:YES];
}
- (void)showEditableImage:(NSImage *)image mirrored:(BOOL)mirrored autoCrop:(BOOL)autoCrop {
    [self lmClose];
    NSBitmapImageRep *full = image ? LMCameraBitmapFromImage(image, mirrored) : nil;
    [sourceRep release];
    sourceRep = [full retain];
    [picture release];
    picture = nil;
    fileSource = YES;
    draggingCrop = NO;
    pressedControl = 0;
    if (!sourceRep) {
        hasAutoCrop = NO;
        cropCenterX = 0.5;
        cropCenterY = 0.5;
        cropZoom = 1.0;
        cropDirty = NO;
        state = LMCameraOff;
        [self setNeedsDisplay:YES];
        return;
    }
    hasAutoCrop = LMDetectPortraitFocus(sourceRep, &autoCenterX, &autoCenterY, &autoZoom);
    if (autoCrop && hasAutoCrop) {
        cropCenterX = autoCenterX;
        cropCenterY = autoCenterY;
        cropZoom = autoZoom;
    } else {
        cropCenterX = 0.5;
        cropCenterY = 0.5;
        cropZoom = 1.0;
    }
    [self lmClampCrop];
    cropDirty = YES;
    [self lmRebuildCropIfNeeded];
    state = LMCameraStill;
    [self setNeedsDisplay:YES];
}

- (NSRect)lmFaceRect {
    NSRect b = [self bounds];
    CGFloat side = MIN(NSWidth(b), NSHeight(b));
    return NSMakeRect(round(NSMidX(b) - side / 2.0), round(NSMidY(b) - side / 2.0), side, side);
}

- (void)lmCropBarInFace:(NSRect)face pill:(NSRect *)outPill minus:(NSRect *)outMinus
                  label:(NSRect *)outLabel plus:(NSRect *)outPlus mode:(NSRect *)outMode {
    CGFloat side = NSWidth(face);
    BOOL compact = side < 220;
    CGFloat pillH = compact ? 22 : 28;
    CGFloat margin = compact ? 10 : 14;
    CGFloat btnW = compact ? 22 : 28;
    CGFloat lblW = compact ? 30 : 38;
    CGFloat modeW = compact ? 38 : 48;
    CGFloat pillW = btnW + lblW + btnW + 1 + modeW;
    NSRect pill = NSMakeRect(round(NSMidX(face) - pillW / 2.0),
                             round(NSMaxY(face) - margin - pillH),
                             pillW, pillH);
    if (outPill) *outPill = pill;
    if (outMinus) *outMinus = NSMakeRect(NSMinX(pill), NSMinY(pill), btnW, pillH);
    if (outLabel) *outLabel = NSMakeRect(NSMinX(pill) + btnW, NSMinY(pill), lblW, pillH);
    if (outPlus) *outPlus = NSMakeRect(NSMinX(pill) + btnW + lblW, NSMinY(pill), btnW, pillH);
    if (outMode) *outMode = NSMakeRect(NSMinX(pill) + btnW + lblW + btnW + 1, NSMinY(pill), modeW, pillH);
}

- (int)lmPillControlAtPoint:(NSPoint)pt face:(NSRect)face {
    NSRect pill, minusR, plusR, modeR;
    [self lmCropBarInFace:face pill:&pill minus:&minusR label:NULL plus:&plusR mode:&modeR];
    if (!NSPointInRect(pt, pill)) return LMCameraPillNone;
    if (NSPointInRect(pt, minusR)) return LMCameraPillMinus;
    if (NSPointInRect(pt, plusR)) return LMCameraPillPlus;
    if (NSPointInRect(pt, modeR)) return LMCameraPillMode;
    return -1;
}

- (void)mouseDown:(NSEvent *)event {
    if (state != LMCameraStill || !interactiveCrop || !sourceRep) {
        [super mouseDown:event];
        return;
    }
    NSRect face = [self lmFaceRect];
    NSPoint pt = [self convertPoint:[event locationInWindow] fromView:nil];
    int hit = [self lmPillControlAtPoint:pt face:face];
    if (hit != LMCameraPillNone) {
        pressedControl = hit > 0 ? hit : 0;
        draggingCrop = NO;
        [self setNeedsDisplay:YES];
        return;
    }
    if (NSPointInRect(pt, face)) {
        pressedControl = 0;
        draggingCrop = YES;
        dragStartPoint = pt;
        dragStartCX = cropCenterX;
        dragStartCY = cropCenterY;
    }
}
- (void)mouseDragged:(NSEvent *)event {
    if (!draggingCrop || state != LMCameraStill || !interactiveCrop || !sourceRep) return;
    NSRect face = [self lmFaceRect];
    CGFloat side = MAX(1.0, NSWidth(face));
    NSPoint pt = [self convertPoint:[event locationInWindow] fromView:nil];
    CGFloat dx = (pt.x - dragStartPoint.x) / side;
    CGFloat dy = (pt.y - dragStartPoint.y) / side;
    CGFloat sw = MAX(1.0, (CGFloat)[sourceRep pixelsWide]);
    CGFloat sh = MAX(1.0, (CGFloat)[sourceRep pixelsHigh]);
    CGFloat cropSide = MIN(sw, sh) / MAX(1.0, cropZoom);
    [self setCropCenter:NSMakePoint(dragStartCX - dx * (cropSide / sw),
                                    dragStartCY - dy * (cropSide / sh)) zoom:cropZoom];
}
- (void)mouseUp:(NSEvent *)event {
    if (pressedControl > 0) {
        int active = pressedControl;
        pressedControl = 0;
        NSRect face = [self lmFaceRect];
        NSPoint pt = [self convertPoint:[event locationInWindow] fromView:nil];
        if ([self lmPillControlAtPoint:pt face:face] == active) {
            if (active == LMCameraPillMinus) [self zoomBy:-0.25];
            else if (active == LMCameraPillPlus) [self zoomBy:0.25];
            else if (active == LMCameraPillMode) {
                if (hasAutoCrop && ![self lmIsAtSmartCrop]) [self applySmartCrop];
                else [self resetCrop];
            }
        }
        [self setNeedsDisplay:YES];
    }
    draggingCrop = NO;
}
- (void)scrollWheel:(NSEvent *)event {
    if (state != LMCameraStill || !interactiveCrop || !sourceRep) {
        [super scrollWheel:event];
        return;
    }
    CGFloat dy = [event deltaY];
    if (fabs(dy) < 1e-4) return;
    CGFloat step = (dy > 0 ? 0.12 : -0.12) * MIN(3.0, MAX(1.0, fabs(dy)));
    [self zoomBy:step];
}

- (void)lmDrawCenteredText:(NSString *)text inRect:(NSRect)box font:(NSFont *)font alpha:(CGFloat)alpha {
    NSMutableParagraphStyle *centered = [[NSMutableParagraphStyle new] autorelease];
    [centered setAlignment:NSCenterTextAlignment];
    NSDictionary *attrs = [NSDictionary dictionaryWithObjectsAndKeys:
        font, NSFontAttributeName,
        [NSColor colorWithCalibratedWhite:1.0 alpha:alpha], NSForegroundColorAttributeName,
        centered, NSParagraphStyleAttributeName, nil];
    NSSize sz = [text sizeWithAttributes:attrs];
    NSRect line = NSMakeRect(NSMinX(box), round(NSMidY(box) - sz.height / 2.0), NSWidth(box), ceil(sz.height));
    [text drawInRect:line withAttributes:attrs];
}

- (void)drawRect:(NSRect)dirty {
    LMPalette p = LMPaletteCurrent();
    NSRect face = [self lmFaceRect];
    CGFloat side = NSWidth(face);
    // The shape a picture has beside a name at sign-in, so what is cut off here is cut off there.
    CGFloat radius = round(side * 0.3);
    if (state == LMCameraStill) [self lmRebuildCropIfNeeded];
    [NSGraphicsContext saveGraphicsState];
    [[NSBezierPath bezierPathWithRoundedRect:face xRadius:radius yRadius:radius] addClip];
    if (picture) {
        NSTimeInterval began = LMMotionNow();
        [[NSGraphicsContext currentContext] setImageInterpolation:state == LMCameraStill
            ? NSImageInterpolationHigh : NSImageInterpolationLow];
        [picture drawInRect:face fromRect:NSZeroRect operation:NSCompositeSourceOver fraction:1.0
             respectFlipped:YES hints:nil];
        if (state == LMCameraLive) {
            drawn = LMMotionNow();
            cost = cost > 0 ? 0.7 * cost + 0.3 * (drawn - began) : drawn - began;
            waiting = NO;
        } else if (state == LMCameraStill && interactiveCrop && sourceRep) {
            NSRect pill, minusR, labelR, plusR, modeR;
            [self lmCropBarInFace:face pill:&pill minus:&minusR label:&labelR plus:&plusR mode:&modeR];
            CGFloat pillRadius = NSHeight(pill) / 2.0;
            NSBezierPath *capsule = [NSBezierPath bezierPathWithRoundedRect:pill xRadius:pillRadius yRadius:pillRadius];
            [[NSColor colorWithCalibratedRed:0.09 green:0.11 blue:0.15 alpha:0.74] setFill];
            [capsule fill];
            if (pressedControl > 0) {
                NSRect hitR = pressedControl == LMCameraPillMinus ? minusR
                    : pressedControl == LMCameraPillPlus ? plusR : modeR;
                [NSGraphicsContext saveGraphicsState];
                [capsule addClip];
                [[NSColor colorWithCalibratedWhite:1.0 alpha:0.16] setFill];
                NSRectFillUsingOperation(hitR, NSCompositeSourceOver);
                [NSGraphicsContext restoreGraphicsState];
            }
            [[NSColor colorWithCalibratedWhite:1.0 alpha:0.20] setFill];
            NSRectFillUsingOperation(NSMakeRect(NSMaxX(plusR), NSMinY(pill) + 5, 1, NSHeight(pill) - 10),
                                     NSCompositeSourceOver);
            [[NSColor colorWithCalibratedWhite:1.0 alpha:0.22] setStroke];
            [capsule setLineWidth:1.0];
            [capsule stroke];

            BOOL compact = side < 220;
            CGFloat ptSize = compact ? 10.5 : (CGFloat)LMTypeCaptionSize;
            NSFont *btnFont = LMFont(ptSize, YES);
            NSFont *valFont = LMFont(ptSize, NO);
            BOOL canOut = cropZoom > 1.005;
            BOOL canIn = cropZoom < 2.995;
            BOOL offerAuto = hasAutoCrop && ![self lmIsAtSmartCrop];
            BOOL canMode = offerAuto || ![self lmIsAtDefaultCrop];
            NSString *zoomText = [NSString stringWithFormat:@"%.1f\xc3\x97", (double)cropZoom];
            [self lmDrawCenteredText:@"\xe2\x88\x92" inRect:minusR font:btnFont alpha:canOut ? 0.96 : 0.40];
            [self lmDrawCenteredText:zoomText inRect:labelR font:valFont alpha:0.88];
            [self lmDrawCenteredText:@"+" inRect:plusR font:btnFont alpha:canIn ? 0.96 : 0.40];
            [self lmDrawCenteredText:offerAuto ? @"Auto" : @"Reset" inRect:modeR font:btnFont alpha:canMode ? 0.96 : 0.42];
        }
    } else {
        // A quiet plate, so the picture's place shows before the picture does.
        [LMRawColor(p.surfaceAltBg) setFill];
        NSRectFill(face);
        NSString *sentence = [self lmSentence];
        if ([sentence length]) {
            NSMutableParagraphStyle *centered = [[NSMutableParagraphStyle new] autorelease];
            [centered setAlignment:NSCenterTextAlignment];
            NSMutableDictionary *attributes = [NSMutableDictionary dictionaryWithObjectsAndKeys:
                LMSetupFont(side < 240 ? LMTypeLabelSize : LMTypeBodySize, NO), NSFontAttributeName,
                // What is waited for is quiet. What needs the person is not.
                LMRawColor(state == LMCameraStarting ? p.muted : p.ink), NSForegroundColorAttributeName,
                centered, NSParagraphStyleAttributeName, nil];
            // Inside the corners, where a square of words still fits.
            NSRect room = NSInsetRect(face, round(side * 0.14), round(side * 0.14));
            CGFloat height;
            // Large text gives way before a word is cut off.
            for (CGFloat size = [[attributes objectForKey:NSFontAttributeName] pointSize]; ; size--) {
                [attributes setObject:LMFont(size, NO) forKey:NSFontAttributeName];
                height = ceil(NSHeight([sentence boundingRectWithSize:NSMakeSize(NSWidth(room), CGFLOAT_MAX)
                    options:NSStringDrawingUsesLineFragmentOrigin attributes:attributes]));
                if (height <= NSHeight(room) || size <= LMTypeCaptionSize) break;
            }
            room = NSMakeRect(NSMinX(room), round(NSMidY(room) - MIN(height, NSHeight(room)) / 2.0),
                NSWidth(room), MIN(height, NSHeight(room)));
            [sentence drawWithRect:room options:NSStringDrawingUsesLineFragmentOrigin attributes:attributes];
        }
    }
    [NSGraphicsContext restoreGraphicsState];
    // A hairline keeps a picture the color of the page from losing its edge.
    NSBezierPath *edge = [NSBezierPath bezierPathWithRoundedRect:NSInsetRect(face, LMStrokeRule / 2.0, LMStrokeRule / 2.0)
        xRadius:radius yRadius:radius];
    [[LMRawColor(p.ink) colorWithAlphaComponent:0.12] setStroke];
    [edge setLineWidth:LMStrokeRule];
    [edge stroke];
}
- (NSString *)accessibilityRole { return NSAccessibilityImageRole; }
- (NSString *)accessibilityLabel { return viewName; }
- (NSString *)accessibilityHelp { return [self lmSentence]; }
@end

static NSString *LMCameraFolder;
static NSUInteger LMCameraSaved;

void LMCameraForgetPhotos(void) {
    if (!LMCameraFolder) return;
    [[NSFileManager defaultManager] removeItemAtPath:LMCameraFolder error:NULL];
    [LMCameraFolder release];
    LMCameraFolder = nil;
}

NSString *LMCameraSavePhoto(NSImage *photo) {
    NSBitmapImageRep *rep = nil;
    for (NSImageRep *candidate in [photo representations])
        if ([candidate isKindOfClass:[NSBitmapImageRep class]]) rep = (NSBitmapImageRep *)candidate;
    NSData *png = [rep representationUsingType:NSPNGFileType properties:[NSDictionary dictionary]];
    if (![png length]) return nil;
    NSFileManager *files = [NSFileManager defaultManager];
    if (!LMCameraFolder) {
        // The session's own folder is in memory and gone at sign-out.
        const char *runtime = getenv("XDG_RUNTIME_DIR");
        NSString *base = runtime && *runtime == '/' ? [NSString stringWithUTF8String:runtime] : NSTemporaryDirectory();
        char *made = strdup([[base stringByAppendingPathComponent:@"lumenstep-photo-XXXXXX"] fileSystemRepresentation]);
        // Made for this account alone, whatever the app's own rules for new files.
        if (made && mkdtemp(made)) LMCameraFolder = [[files stringWithFileSystemRepresentation:made length:strlen(made)] retain];
        free(made);
        if (!LMCameraFolder) return nil;
    }
    // A new name each time, so nothing that has read the last photo mistakes this one for it.
    for (NSString *old in [files contentsOfDirectoryAtPath:LMCameraFolder error:NULL])
        [files removeItemAtPath:[LMCameraFolder stringByAppendingPathComponent:old] error:NULL];
    NSString *path = [LMCameraFolder stringByAppendingPathComponent:
        [NSString stringWithFormat:@"photo-%lu.png", (unsigned long)++LMCameraSaved]];
    int fd = open([path fileSystemRepresentation], O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC, 0600);
    if (fd < 0) return nil;
    const unsigned char *bytes = [png bytes];
    size_t left = [png length];
    while (left > 0) {
        ssize_t wrote = write(fd, bytes, left);
        if (wrote < 0 && errno == EINTR) continue;
        if (wrote <= 0) break;
        bytes += wrote;
        left -= wrote;
    }
    if (close(fd) != 0 || left > 0) {
        [files removeItemAtPath:path error:NULL];
        return nil;
    }
    return path;
}

@implementation LMSetupPhoto
- (id)initWithFrame:(NSRect)frame {
    if (!(self = [super initWithFrame:frame])) return nil;
    camera = [[[LMCameraView alloc] initWithFrame:NSZeroRect] autorelease];
    [self addSubview:camera];
    caption = [self label:@"" font:LMSetupFont(LMTypeLabelSize, NO) role:LMSetupRoleMuted];
    [caption setAlignment:NSCenterTextAlignment];
    return self;
}
- (LMCameraView *)cameraView { return camera; }
- (BOOL)acceptsFirstResponder { return NO; }
- (void)setCaption:(NSString *)text attention:(BOOL)attention {
    BOOL changed = ![[caption stringValue] isEqual:text ?: @""];
    [caption setStringValue:text ?: @""];
    [self setRole:attention ? LMSetupRoleAttention : LMSetupRoleMuted forLabel:caption];
    if (changed) {
        [self arrange];
        [self fitPage];
        LMSetupAnnounce(caption, text);
    }
}
- (void)lmCameraChanged {
    [self arrange];
    [self fitPage];
}
- (CGFloat)lmCaptionHeightForWidth:(CGFloat)width {
    return MAX(2 * LMSetupLine(LMTypeLabelHeight), LMSetupTextHeight([caption stringValue], [caption font], width));
}
- (CGFloat)lumenSetupLeastHeightForWidth:(CGFloat)width {
    // Words where the picture would be need the whole frame.
    return MIN(width, [camera lmHasWords] ? LMSizeCameraPreview : LMSizeCameraPreview / 2.0) + LMSpace2 + [self lmCaptionHeightForWidth:width];
}
// The picture at its full size and the line under it. Asked of the page, so
// that in one column the symbol gives way before the picture gets smaller.
- (CGFloat)lumenSetupNeededHeightForWidth:(CGFloat)width {
    return MIN(width, LMSizeCameraPreview) + LMSpace2 + [self lmCaptionHeightForWidth:width];
}
- (void)arrange {
    NSRect b = [self bounds];
    CGFloat captionHeight = [self lmCaptionHeightForWidth:NSWidth(b)];
    // The picture is as large as the page allows. The line's room is always kept.
    CGFloat side = floor(MAX(1, MIN(MIN(NSWidth(b), LMSizeCameraPreview), NSHeight(b) - LMSpace2 - captionHeight)));
    [camera setFrame:NSMakeRect(floor((NSWidth(b) - side) / 2.0), 0, side, side)];
    [caption setFrame:NSMakeRect(0, side + LMSpace2, NSWidth(b), captionHeight)];
}
@end
