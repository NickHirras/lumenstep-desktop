// SPDX-License-Identifier: LGPL-2.1-or-later
#pragma once
#import "LumenCamera.h"
#import "LumenSetup.inc"
#include <errno.h>
#include <fcntl.h>
#include <libv4l2.h>
#include <linux/videodev2.h>
#include <poll.h>
#include <pthread.h>
#include <signal.h>
#include <sys/prctl.h>
#include <sys/stat.h>
#include <unistd.h>

// The picture asked of the camera. One that cannot give it gives its nearest,
// and a larger picture is thinned until its square is this size at most.
enum { LMCameraWidth = 640, LMCameraHeight = 480, LMCameraSideMax = 720 };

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

static void LMCameraPublish(LMCameraFeed *feed, const unsigned char *rgb, int width, int height, int stride,
                            unsigned char **spare) {
    if (width < 2 || height < 2) return;
    size_t least = MIN(width, height);
    unsigned char *out = realloc(*spare, least * least * 3);
    if (!out) return;
    int side = LMCameraSquare(rgb, width, height, stride, out);
    pthread_mutex_lock(&feed->lock);
    *spare = feed->square;
    feed->square = out;
    feed->side = side;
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
    free(feed->square); free(feed->source); free(feed->device);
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

// Open the camera for whole pictures in RGB. The library converts whatever
// the camera itself sends. A camera another app is using is refused here or
// gives no pictures. Either way nothing is shown, and it is asked again.
static int LMCameraOpen(const char *path, struct v4l2_format *format) {
    struct stat info;
    if (stat(path, &info) != 0 || !S_ISCHR(info.st_mode)) return -1;
    // Never handed on to a helper program the app starts.
    int fd = v4l2_open(path, O_RDWR | O_NONBLOCK | O_CLOEXEC, 0);
    if (fd < 0) return -1;
    struct v4l2_capability can;
    memset(&can, 0, sizeof can);
    if (v4l2_ioctl(fd, VIDIOC_QUERYCAP, &can) == 0) {
        unsigned does = can.capabilities & V4L2_CAP_DEVICE_CAPS ? can.device_caps : can.capabilities;
        memset(format, 0, sizeof *format);
        format->type = V4L2_BUF_TYPE_VIDEO_CAPTURE;
        format->fmt.pix.width = LMCameraWidth;
        format->fmt.pix.height = LMCameraHeight;
        format->fmt.pix.pixelformat = V4L2_PIX_FMT_RGB24;
        format->fmt.pix.field = V4L2_FIELD_ANY;
        if ((does & V4L2_CAP_VIDEO_CAPTURE) && v4l2_ioctl(fd, VIDIOC_S_FMT, format) == 0
            && format->fmt.pix.pixelformat == V4L2_PIX_FMT_RGB24
            && format->fmt.pix.width >= 2 && format->fmt.pix.width <= 8192
            && format->fmt.pix.height >= 2 && format->fmt.pix.height <= 8192) return fd;
    }
    v4l2_close(fd);
    return -1;
}

// Pictures from the camera until it is closed, taken away or goes quiet.
static void LMCameraWatch(LMCameraFeed *feed, unsigned char **spare) {
    struct v4l2_format format;
    int fd = LMCameraOpen(feed->device, &format);
    if (fd < 0) return;
    LMCameraHolds(feed, YES);
    int width = format.fmt.pix.width, height = format.fmt.pix.height;
    int stride = MAX((int)format.fmt.pix.bytesperline, width * 3);
    size_t whole = (size_t)stride * (height - 1) + (size_t)width * 3;
    size_t size = MAX((size_t)format.fmt.pix.sizeimage, (size_t)stride * height);
    unsigned char *buffer = malloc(size);
    // Ten seconds with nothing and the camera is opened afresh.
    for (int quiet = 0; buffer && !feed->stop && quiet < 100;) {
        ssize_t got = v4l2_read(fd, buffer, size);
        if (got >= (ssize_t)whole) {
            LMCameraPublish(feed, buffer, width, height, stride, spare);
            quiet = 0;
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
    unsigned char *spare = NULL;
    if (feed->standIn) {
        // Ten pictures a second, like a camera in a dim room.
        for (int i = 0; !LMCameraWait(feed, -1, 100); i++) {
            if (!feed->frameCount) continue;
            int n = i % feed->frameCount;
            LMCameraPublish(feed, feed->frames[n], feed->frameWidths[n], feed->frameHeights[n],
                feed->frameWidths[n] * 3, &spare);
        }
    } else {
        // A camera another app is using may be let go of. Keep asking.
        do LMCameraWatch(feed, &spare); while (!LMCameraWait(feed, -1, 1000));
    }
    free(spare);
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
    if (!feed) return nil;
    NSBitmapImageRep *rep = nil;
    pthread_mutex_lock(&feed->lock);
    if (feed->serial != seen && feed->square && feed->side > 0) {
        int side = feed->side;
        rep = [[[NSBitmapImageRep alloc] initWithBitmapDataPlanes:NULL pixelsWide:side pixelsHigh:side
            bitsPerSample:8 samplesPerPixel:3 hasAlpha:NO isPlanar:NO colorSpaceName:NSCalibratedRGBColorSpace
            bytesPerRow:side * 3 bitsPerPixel:24] autorelease];
        unsigned char *to = [rep bitmapData];
        NSInteger stride = [rep bytesPerRow];
        for (int y = 0; to && y < side; y++)
            memcpy(to + y * stride, feed->square + (size_t)y * side * 3, (size_t)side * 3);
        if (!to) rep = nil;
        seen = feed->serial;
    }
    pthread_mutex_unlock(&feed->lock);
    return rep;
}
@end

@implementation LMCameraView
- (id)initWithFrame:(NSRect)frame {
    if (!(self = [super initWithFrame:frame])) return nil;
    NSNotificationCenter *center = [NSNotificationCenter defaultCenter];
    [center addObserver:self selector:@selector(lmRepaint:) name:LMAppearanceDidChangeNotification object:nil];
    [center addObserver:self selector:@selector(lmLeave:) name:NSApplicationWillTerminateNotification object:nil];
    return self;
}
- (void)dealloc {
    [[NSNotificationCenter defaultCenter] removeObserver:self];
    [self stop];
    [picture release];
    [viewName release]; [starting release]; [live release]; [silent release]; [still release];
    [super dealloc];
}
- (BOOL)isFlipped { return YES; }
- (LMCameraState)state { return state; }
- (NSImage *)photo { return state == LMCameraStill ? picture : nil; }
- (void)lmRepaint:(NSNotification *)note { [self setNeedsDisplay:YES]; }
- (void)lmLeave:(NSNotification *)note { [self stop]; }
// A view that is not in a window shows nothing, so its camera is closed.
- (void)viewWillMoveToWindow:(NSWindow *)next {
    NSNotificationCenter *center = [NSNotificationCenter defaultCenter];
    if ([self window]) [center removeObserver:self name:NSWindowWillCloseNotification object:[self window]];
    if (next) [center addObserver:self selector:@selector(lmLeave:) name:NSWindowWillCloseNotification object:next];
    else [self stop];
    [super viewWillMoveToWindow:next];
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
        : state == LMCameraSilent ? silent : state == LMCameraStill ? still : nil;
}
- (void)lmEnter:(LMCameraState)next {
    if (state == next) return;
    state = next;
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
- (void)stop {
    [self lmClose];
    if (state == LMCameraStill) return;
    [picture release];
    picture = nil;
    [self lmEnter:LMCameraOff];
}
- (void)startWithDevice:(NSString *)path {
    [self lmClose];
    [picture release];
    picture = nil;
    camera = [[LMCamera alloc] initWithDevice:path];
    [camera open];
    since = LMMotionNow();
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
}
- (NSImage *)takePhoto {
    if (state != LMCameraLive || !picture) return nil;
    NSBitmapImageRep *newest = [camera nextPicture];
    if (newest) [self lmShow:newest];
    [self lmClose];
    [self lmEnter:LMCameraStill];
    return picture;
}
- (void)showPhoto:(NSImage *)photo {
    [self lmClose];
    [photo retain];
    [picture release];
    picture = photo;
    state = photo ? LMCameraStill : LMCameraOff;
    [self setNeedsDisplay:YES];
}
- (void)drawRect:(NSRect)dirty {
    LMPalette p = LMPaletteCurrent();
    NSRect b = [self bounds];
    CGFloat side = MIN(NSWidth(b), NSHeight(b));
    NSRect face = NSMakeRect(round(NSMidX(b) - side / 2.0), round(NSMidY(b) - side / 2.0), side, side);
    // The shape a picture has beside a name at sign-in, so what is cut off here is cut off there.
    CGFloat radius = round(side * 0.3);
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
        }
    } else {
        // A quiet plate, so the picture's place shows before the picture does.
        [LMRawColor(p.surfaceAltBg) setFill];
        NSRectFill(face);
        NSString *sentence = [self lmSentence];
        if ([sentence length]) {
            NSMutableParagraphStyle *centered = [[NSMutableParagraphStyle new] autorelease];
            [centered setAlignment:NSCenterTextAlignment];
            NSDictionary *attributes = [NSDictionary dictionaryWithObjectsAndKeys:
                LMFont(side < 240 ? LMTypeLabelSize : LMTypeBodySize, NO), NSFontAttributeName,
                LMRawColor(state == LMCameraSilent ? p.ink : p.muted), NSForegroundColorAttributeName,
                centered, NSParagraphStyleAttributeName, nil];
            // Inside the corners, where a square of words still fits.
            NSRect room = NSInsetRect(face, round(side * 0.14), round(side * 0.14));
            CGFloat height = ceil(NSHeight([sentence boundingRectWithSize:NSMakeSize(NSWidth(room), CGFLOAT_MAX)
                options:NSStringDrawingUsesLineFragmentOrigin attributes:attributes]));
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
    caption = [self label:@"" font:LMFont(LMTypeLabelSize, NO) role:LMSetupRoleMuted];
    [caption setAlignment:NSCenterTextAlignment];
    return self;
}
- (LMCameraView *)cameraView { return camera; }
- (BOOL)acceptsFirstResponder { return NO; }
- (void)setCaption:(NSString *)text attention:(BOOL)attention {
    BOOL changed = ![[caption stringValue] isEqual:text ?: @""];
    [caption setStringValue:text ?: @""];
    [self setRole:attention ? LMSetupRoleAttention : LMSetupRoleMuted forLabel:caption];
    if (changed) LMSetupAnnounce(caption, text);
}
// The picture at its full size and the line under it. Asked of the page, so
// that in one column the symbol gives way before the picture gets smaller.
- (CGFloat)lumenSetupNeededHeightForWidth:(CGFloat)width {
    return MIN(width, LMSizeCameraPreview) + LMSpace2 + 2 * LMTypeLabelHeight;
}
- (void)arrange {
    NSRect b = [self bounds];
    CGFloat captionHeight = 2 * LMTypeLabelHeight;
    // The picture is as large as the page allows. The line's room is always kept.
    CGFloat side = floor(MAX(1, MIN(MIN(NSWidth(b), LMSizeCameraPreview), NSHeight(b) - LMSpace2 - captionHeight)));
    [camera setFrame:NSMakeRect(floor((NSWidth(b) - side) / 2.0), 0, side, side)];
    [caption setFrame:NSMakeRect(0, side + LMSpace2, NSWidth(b), captionHeight)];
}
@end
