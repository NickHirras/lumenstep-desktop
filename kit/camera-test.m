// SPDX-License-Identifier: LGPL-2.1-or-later
// The camera class, its view, the setup page body and the photo sheet, with a
// stand-in for the camera. Nothing here opens a real one. The lock screen is a
// stand-in too: the file a locked session keeps, in the test's own folder.
//
//     camera-test --device /dev/videoN [seconds]
//
// is the check by hand on a real camera. It reports numbers only: how many
// pictures arrived, their size, how bright they are, how much one differs
// from the next, and whether the square is the mirrored middle of what the
// camera sent. It shows, keeps and writes no picture.
#import <AppKit/AppKit.h>
#import <LumenStep/LumenPhotoSheet.inc>
#include <dirent.h>

@interface LMCamera (Checks)
- (LMCameraFeed *)feed;
@end
@implementation LMCamera (Checks)
- (LMCameraFeed *)feed { return feed; }
@end
@interface LMCameraView (Checks)
- (LMCamera *)camera;
@end
@implementation LMCameraView (Checks)
- (LMCamera *)camera { return camera; }
@end
@interface LMPhotoSheet (Checks)
- (NSButton *)verb;
- (NSButton *)retake;
- (NSButton *)cancelling;
- (NSString *)said;
@end
@implementation LMPhotoSheet (Checks)
- (NSButton *)verb { return confirmButton; }
- (NSButton *)retake { return retakeButton; }
- (NSButton *)cancelling { return cancelButton; }
- (NSString *)said { return [caption stringValue]; }
@end

@interface Asker : NSObject {
@public
    NSUInteger answers, pauses;
    BOOL confirmed;
    NSString *path;
}
@end
@implementation Asker
- (void)dealloc { [path release]; [super dealloc]; }
- (void)paused:(NSNotification *)note { pauses++; }
- (void)answered:(LMPhotoSheet *)sheet {
    answers++;
    confirmed = [sheet confirmed];
    [path autorelease]; path = [[sheet photoPath] copy];
}
@end

static void spin(NSTimeInterval seconds) {
    [[NSRunLoop currentRunLoop] runMode:NSDefaultRunLoopMode beforeDate:[NSDate dateWithTimeIntervalSinceNow:seconds]];
}
#define UNTIL(condition, seconds) \
    for (NSDate *limit_ = [NSDate dateWithTimeIntervalSinceNow:(seconds)]; !(condition) && [limit_ timeIntervalSinceNow] > 0;) spin(0.02)

// A picture whose every pixel says where it was: red rises across, green
// rises down, and blue tells one picture from the next.
static unsigned char redAt(int x, int width) { return (unsigned char)(x * 255 / (width - 1)); }
static unsigned char greenAt(int y, int height) { return (unsigned char)(y * 255 / (height - 1)); }
static void writePicture(NSString *path, int width, int height, unsigned char blue) {
    NSBitmapImageRep *rep = [[[NSBitmapImageRep alloc] initWithBitmapDataPlanes:NULL pixelsWide:width pixelsHigh:height
        bitsPerSample:8 samplesPerPixel:3 hasAlpha:NO isPlanar:NO colorSpaceName:NSCalibratedRGBColorSpace
        bytesPerRow:width * 3 bitsPerPixel:24] autorelease];
    unsigned char *data = [rep bitmapData];
    for (int y = 0; y < height; y++) {
        unsigned char *to = data + y * [rep bytesPerRow];
        for (int x = 0; x < width; x++, to += 3) { to[0] = redAt(x, width); to[1] = greenAt(y, height); to[2] = blue; }
    }
    BOOL wrote = [[rep representationUsingType:NSPNGFileType properties:[NSDictionary dictionary]] writeToFile:path atomically:YES];
    NSCAssert(wrote, @"the sample picture is written");
}
static NSBitmapImageRep *makeFlatBlobRep(int width, int height) {
    NSBitmapImageRep *rep = [[[NSBitmapImageRep alloc] initWithBitmapDataPlanes:NULL pixelsWide:width pixelsHigh:height
        bitsPerSample:8 samplesPerPixel:3 hasAlpha:NO isPlanar:NO colorSpaceName:NSCalibratedRGBColorSpace
        bytesPerRow:width * 3 bitsPerPixel:24] autorelease];
    unsigned char *data = [rep bitmapData];
    for (int y = 0; y < height; y++) {
        unsigned char *to = data + y * [rep bytesPerRow];
        for (int x = 0; x < width; x++, to += 3) {
            int dx = x - 350, dy = y - 200;
            if (dx * dx + dy * dy <= 90 * 90) { to[0] = 0xf2; to[1] = 0xc9; to[2] = 0xa0; }
            else { to[0] = 0xc0; to[1] = 0xd4; to[2] = 0xec; }
        }
    }
    return rep;
}
static NSBitmapImageRep *makePortraitRep(int width, int height, int cx, int cy, int rx, int ry,
                                         int sr, int sg, int sb) {
    NSBitmapImageRep *rep = [[[NSBitmapImageRep alloc] initWithBitmapDataPlanes:NULL pixelsWide:width pixelsHigh:height
        bitsPerSample:8 samplesPerPixel:3 hasAlpha:NO isPlanar:NO colorSpaceName:NSCalibratedRGBColorSpace
        bytesPerRow:width * 3 bitsPerPixel:24] autorelease];
    unsigned char *data = [rep bitmapData];
    for (int y = 0; y < height; y++) {
        unsigned char *p = data + y * [rep bytesPerRow];
        for (int x = 0; x < width; x++, p += 3) {
            p[0] = (unsigned char)(195 - y * 20 / height);
            p[1] = (unsigned char)(204 - y * 20 / height);
            p[2] = (unsigned char)(216 - y * 15 / height);
            double sdx = (x - cx) / (rx * 2.1), sdy = (y - (cy + ry * 1.95)) / (ry * 1.3);
            if (sdx * sdx + sdy * sdy <= 1.0) { p[0] = 48; p[1] = 60; p[2] = 82; }
            if (abs(x - cx) < rx * 0.42 && y >= cy + ry * 0.7 && y <= cy + ry * 1.35) {
                p[0] = (unsigned char)(sr * 0.85); p[1] = (unsigned char)(sg * 0.85); p[2] = (unsigned char)(sb * 0.85);
            }
            double dx = (x - cx) / (double)rx, dy = (y - cy) / (double)ry;
            double r2 = dx * dx + dy * dy;
            if (r2 <= 1.0) {
                double shade = 1.04 - 0.18 * r2 - 0.05 * dx;
                int pr = (int)(sr * shade), pg = (int)(sg * shade), pb = (int)(sb * shade);
                if (dy < -0.62) { pr = 32; pg = 26; pb = 24; }
                for (int s = -1; s <= 1; s += 2) {
                    double bx = (dx - s * 0.36) / 0.22, by = (dy + 0.23) / 0.055;
                    if (bx * bx + by * by <= 1.0) { pr = (int)(pr * 0.38); pg = (int)(pg * 0.36); pb = (int)(pb * 0.36); }
                    double ex = (dx - s * 0.36) / 0.18, ey = (dy + 0.10) / 0.085;
                    if (ex * ex + ey * ey <= 1.0) {
                        double ix = (dx - s * 0.35) / 0.095, iy = (dy + 0.10) / 0.08;
                        if (ix * ix + iy * iy <= 1.0) { pr = 24; pg = 20; pb = 18; }
                        else { pr = (int)(pr * 0.55 + 95); pg = (int)(pg * 0.55 + 95); pb = (int)(pb * 0.55 + 95); }
                    }
                }
                if (fabs(dx) < 0.13 && fabs(dy - 0.17) < 0.05) {
                    pr = (int)(pr * 0.72); pg = (int)(pg * 0.70); pb = (int)(pb * 0.70);
                }
                double mx = dx / 0.28, my = (dy - 0.42) / 0.085;
                if (mx * mx + my * my <= 1.0) {
                    double line = fabs(dy - 0.42) < 0.022 ? 0.45 : 0.74;
                    pr = (int)MIN(255, pr * line + 18); pg = (int)(pg * line * 0.86); pb = (int)(pb * line * 0.86);
                }
                p[0] = (unsigned char)MAX(0, MIN(255, pr));
                p[1] = (unsigned char)MAX(0, MIN(255, pg));
                p[2] = (unsigned char)MAX(0, MIN(255, pb));
            }
        }
    }
    return rep;
}
static const unsigned char *pixel(NSBitmapImageRep *rep, int x, int y) {
    return [rep bitmapData] + y * [rep bytesPerRow] + x * ([rep bitsPerPixel] / 8);
}
static NSBitmapImageRep *bitmap(NSImage *image) {
    for (NSImageRep *rep in [image representations])
        if ([rep isKindOfClass:[NSBitmapImageRep class]]) return (NSBitmapImageRep *)rep;
    return nil;
}
static BOOL press(LMPhotoSheet *sheet, NSString *key, NSUInteger flags) {
    return [sheet performKeyEquivalent:[NSEvent keyEventWithType:NSKeyDown location:NSZeroPoint
        modifierFlags:flags timestamp:0 windowNumber:[[sheet window] windowNumber] context:nil
        characters:key charactersIgnoringModifiers:key isARepeat:NO keyCode:0]];
}
static int mode(NSString *path) {
    struct stat info;
    return stat([path fileSystemRepresentation], &info) == 0 ? (int)(info.st_mode & 0777) : -1;
}
// How many of this program's open files are the camera.
static int holds(const char *device) {
    int found = 0;
    DIR *open = opendir("/proc/self/fd");
    struct dirent *entry;
    while (open && (entry = readdir(open))) {
        char link[300], target[512];
        snprintf(link, sizeof link, "/proc/self/fd/%s", entry->d_name);
        ssize_t length = readlink(link, target, sizeof target - 1);
        if (length > 0 && (target[length] = 0, strcmp(target, device) == 0)) found++;
    }
    if (open) closedir(open);
    return found;
}

// The check by hand. Numbers only.
static int checkDevice(const char *device, double seconds) {
    unsetenv("LUMEN_CAMERA_SOURCE");
    LMCamera *camera = [[[LMCamera alloc] initWithDevice:[NSString stringWithUTF8String:device]] autorelease];
    [camera open];
    [camera feed]->keepsSource = YES;
    NSTimeInterval began = LMMotionNow(), first = 0;
    unsigned char *before = NULL;
    int pictures = 0, side = 0, held = 0;
    double brightness = 0, change = 0, darkest = 255, brightest = 0;
    while (LMMotionNow() - began < seconds) {
        NSAutoreleasePool *pool = [NSAutoreleasePool new];
        NSBitmapImageRep *rep = [camera nextPicture];
        if (rep) {
            if (!pictures) first = LMMotionNow() - began;
            side = (int)[rep pixelsWide];
            size_t count = (size_t)side * side * 3;
            unsigned char *now = malloc(count);
            double sum = 0, moved = 0;
            for (int y = 0; y < side; y++) memcpy(now + (size_t)y * side * 3, pixel(rep, 0, y), (size_t)side * 3);
            for (size_t i = 0; i < count; i++) {
                sum += now[i];
                if (before) moved += abs((int)now[i] - (int)before[i]);
            }
            double mean = sum / count;
            brightness += mean;
            darkest = MIN(darkest, mean);
            brightest = MAX(brightest, mean);
            if (before) change += moved / count;
            free(before);
            before = now;
            pictures++;
            held = MAX(held, holds(device));
        }
        [pool drain];
        usleep(10000);
    }
    free(before);
    // The newest square against the picture it was cut from.
    LMCameraFeed *feed = [camera feed];
    long wrong = -1;
    int width = 0, height = 0;
    pthread_mutex_lock(&feed->lock);
    BOOL holding = feed->holding;
    if (feed->source && feed->square) {
        width = feed->sourceWidth; height = feed->sourceHeight;
        int least = MIN(width, height), step = (least + LMCameraSideMax - 1) / LMCameraSideMax, cut = least / step;
        int left = (width - cut * step) / 2, top = (height - cut * step) / 2;
        wrong = cut == feed->side ? 0 : 1;
        for (int y = 0; !wrong && y < cut; y++)
            for (int x = 0; x < cut; x++)
                if (memcmp(feed->square + ((size_t)y * cut + x) * 3,
                        feed->source + ((size_t)(top + y * step) * width + left + (cut - 1 - x) * step) * 3, 3)) wrong++;
    }
    pthread_mutex_unlock(&feed->lock);
    NSTimeInterval closing = LMMotionNow();
    [camera close];
    closing = LMMotionNow() - closing;
    printf("pictures %d in %.1f s, the first after %.2f s\n", pictures, seconds, first);
    printf("camera sent %d x %d, shown as a square of %d\n", width, height, side);
    printf("brightness 0-255: mean %.1f, darkest picture %.1f, brightest %.1f\n",
        pictures ? brightness / pictures : 0, pictures ? darkest : 0, brightest);
    printf("change from one picture to the next, 0-255: %.2f\n", pictures > 1 ? change / (pictures - 1) : 0);
    printf("pixels of the square that are not the mirrored middle: %ld\n", wrong);
    printf("open while showing: %s (%d of this program's files), closed in %.0f ms, still open after: %d\n",
        holding ? "yes" : "no", held, closing * 1000, holds(device));
    BOOL good = pictures > 5 && side >= 240 && pictures && brightness / pictures > 8 && change > 0 && wrong == 0
        && holding && held == 1 && holds(device) == 0;
    printf(good ? "The camera check passed\n" : "The camera check FAILED\n");
    return good ? 0 : 1;
}

int main(int argc, const char *argv[]) {
    setenv("LUMEN_REDUCED_MOTION", "YES", 1);
    NSAutoreleasePool *pool = [NSAutoreleasePool new];
    for (int i = 1; i + 1 < argc; i++)
        if (!strcmp(argv[i], "--device"))
            return checkDevice(argv[i + 1], i + 2 < argc && atof(argv[i + 2]) > 0 ? atof(argv[i + 2]) : 3);
    [NSApplication sharedApplication];

    // The middle square, mirrored. A row may be longer than its pixels.
    enum { W = 8, H = 6, STRIDE = W * 3 + 5 };
    unsigned char small[STRIDE * H], cut[H * H * 3];
    memset(small, 99, sizeof small);
    for (int y = 0; y < H; y++)
        for (int x = 0; x < W; x++) { small[y * STRIDE + x * 3] = x; small[y * STRIDE + x * 3 + 1] = y; small[y * STRIDE + x * 3 + 2] = 7; }
    NSCAssert(LMCameraSquare(small, W, H, STRIDE, cut) == H, @"the square is as tall as the picture");
    for (int y = 0; y < H; y++)
        for (int x = 0; x < H; x++)
            NSCAssert(cut[(y * H + x) * 3] == 1 + (H - 1 - x) && cut[(y * H + x) * 3 + 1] == y && cut[(y * H + x) * 3 + 2] == 7,
                @"each pixel comes from the middle, mirrored");
    // A tall picture loses its top and bottom instead.
    unsigned char tall[4 * 3 * 3], across[3 * 3 * 3];
    for (int i = 0; i < 4 * 3; i++) { tall[i * 3] = i % 3; tall[i * 3 + 1] = i / 3; tall[i * 3 + 2] = 0; }
    NSCAssert(LMCameraSquare(tall, 3, 4, 9, across) == 3 && across[0] == 2 && across[1] == 0 && across[8 * 3 + 1] == 2,
        @"a tall picture keeps its width");
    // A large picture is thinned, still from the middle.
    int wide = 1600, high = 1200;
    unsigned char *large = malloc((size_t)wide * high * 3), *thinned = malloc((size_t)high * high * 3);
    for (int y = 0; y < high; y++)
        for (int x = 0; x < wide; x++) {
            unsigned char *to = large + ((size_t)y * wide + x) * 3;
            to[0] = x & 255; to[1] = y & 255; to[2] = (x >> 8) | ((y >> 8) << 4);
        }
    int side = LMCameraSquare(large, wide, high, wide * 3, thinned);
    NSCAssert(side == 600, @"1200 rows become 600");
    for (int y = 0; y < side; y += 37)
        for (int x = 0; x < side; x += 41) {
            int fromX = 200 + (side - 1 - x) * 2, fromY = y * 2;
            const unsigned char *got = thinned + ((size_t)y * side + x) * 3;
            NSCAssert(got[0] == (fromX & 255) && got[1] == (fromY & 255) && got[2] == ((fromX >> 8) | ((fromY >> 8) << 4)),
                @"a thinned pixel is the one it stands for");
        }
    free(large); free(thinned);

    // Smart portrait detector: flat skin-colored circles and smooth gradients are rejected;
    // portraits with genuine facial structure are framed across light and deep skin tones.
    NSBitmapImageRep *flatBlob = makeFlatBlobRep(640, 480);
    CGFloat detCX = 0, detCY = 0, detZ = 0;
    NSCAssert(!LMDetectPortraitFocus(flatBlob, &detCX, &detCY, &detZ)
        && detCX == 0.5 && detCY == 0.5 && detZ == 1.0,
        @"a flat skin-colored circle without facial features is not mistaken for a face");
    NSBitmapImageRep *portraitLeft = makePortraitRep(1280, 720, 420, 310, 66, 84, 236, 194, 168);
    NSCAssert(LMDetectPortraitFocus(portraitLeft, &detCX, &detCY, &detZ)
        && fabs(detCX - 420.0 / 1280.0) < 0.04 && detZ > 1.25 && detZ <= 2.5,
        @"an off-center widescreen portrait is centered and zoomed to head-and-shoulders");
    NSBitmapImageRep *portraitDeep = makePortraitRep(1280, 720, 860, 310, 66, 84, 94, 62, 45);
    NSCAssert(LMDetectPortraitFocus(portraitDeep, &detCX, &detCY, &detZ)
        && fabs(detCX - 860.0 / 1280.0) < 0.04 && detZ > 1.25 && detZ <= 2.5,
        @"deep brown skin tones are detected and centered accurately");

    // A stand-in camera: two pictures in turn, 640 × 480.
    NSFileManager *files = [NSFileManager defaultManager];
    char made[] = "/tmp/lumen-camera-test-XXXXXX";
    NSCAssert(mkdtemp(made), @"a folder for the test");
    NSString *folder = [NSString stringWithUTF8String:made], *pictures = [folder stringByAppendingPathComponent:@"pictures"];
    [files createDirectoryAtPath:pictures withIntermediateDirectories:YES attributes:nil error:NULL];
    writePicture([pictures stringByAppendingPathComponent:@"1.png"], 640, 480, 10);
    writePicture([pictures stringByAppendingPathComponent:@"2.png"], 640, 480, 200);
    setenv("XDG_RUNTIME_DIR", made, 1);
    unsetenv("LUMEN_RUN");
    setenv("LUMEN_CAMERA_SOURCE", [pictures fileSystemRepresentation], 1);
    LMCamera *camera = [[[LMCamera alloc] initWithDevice:@"/dev/video-none"] autorelease];
    NSCAssert(![camera isOpen] && ![camera nextPicture], @"a camera starts closed");
    [camera open];
    NSBitmapImageRep *rep = nil;
    UNTIL((rep = [camera nextPicture]), 3);
    NSCAssert([LMDetectPortraitFocus(rep, &detCX, &detCY, &detZ) ? @"face" : @"plain" isEqual:@"plain"]
        && detZ == 1.0, @"a linear gradient is not mistaken for a face");
    NSCAssert([camera isOpen] && rep && [rep pixelsWide] == 480 && [rep pixelsHigh] == 480, @"a square as tall as the picture");
    NSCAssert(pixel(rep, 0, 0)[0] == redAt(559, 640) && pixel(rep, 479, 0)[0] == redAt(80, 640)
        && pixel(rep, 0, 0)[1] == 0 && pixel(rep, 0, 479)[1] == 255, @"the middle of the picture, mirrored");
    NSCAssert(![camera nextPicture], @"the same picture is given once");
    BOOL first = NO, second = NO;
    for (NSDate *limit = [NSDate dateWithTimeIntervalSinceNow:3]; !(first && second) && [limit timeIntervalSinceNow] > 0; spin(0.02)) {
        if (!(rep = [camera nextPicture])) continue;
        if (pixel(rep, 5, 5)[2] == 10) first = YES;
        if (pixel(rep, 5, 5)[2] == 200) second = YES;
    }
    NSCAssert(first && second, @"the picture keeps changing");
    [camera close];
    [camera close];
    NSCAssert(![camera isOpen] && ![camera nextPicture], @"closed, and closing twice is safe");

    // A camera that is not there is asked again every second. Closing does not wait for that.
    unsetenv("LUMEN_CAMERA_SOURCE");
    LMCamera *absent = [[[LMCamera alloc] initWithDevice:[folder stringByAppendingPathComponent:@"video9"]] autorelease];
    [absent open];
    spin(0.3);
    NSTimeInterval began = LMMotionNow();
    NSCAssert([absent isOpen] && ![absent nextPicture], @"no camera, no picture");
    [absent close];
    NSCAssert(LMMotionNow() - began < 0.5, @"closing is prompt");
    setenv("LUMEN_CAMERA_SOURCE", [pictures fileSystemRepresentation], 1);

    // The view: starting, live, then the photo, with the camera closed.
    NSWindow *window = [[NSWindow alloc] initWithContentRect:NSMakeRect(0, 0, 520, 640)
        styleMask:NSTitledWindowMask | NSClosableWindowMask | NSMiniaturizableWindowMask | NSResizableWindowMask
        backing:NSBackingStoreBuffered defer:NO];
    [window setReleasedWhenClosed:NO];
    [window makeKeyAndOrderFront:nil];
    NSView *holder = [[[NSView alloc] initWithFrame:NSMakeRect(0, 0, 520, 640)] autorelease];
    [[window contentView] addSubview:holder];
    LMCameraView *view = [[[LMCameraView alloc] initWithFrame:NSMakeRect(20, 20, 320, 320)] autorelease];
    [view setName:@"Camera" starting:@"Starting the camera…" live:@"The camera is on." silent:@"No picture is arriving."
            still:@"Your photo."];
    [holder addSubview:view];
    NSCAssert([view state] == LMCameraOff && ![view takePhoto] && ![view photo], @"nothing before it starts");
    [view startWithDevice:@"/dev/video-none"];
    NSCAssert([view state] == LMCameraStarting && [[view accessibilityHelp] isEqual:@"Starting the camera…"]
        && [[view accessibilityLabel] isEqual:@"Camera"] && ![view takePhoto], @"starting says so, and there is nothing to take yet");
    [window display];
    UNTIL([view state] == LMCameraLive, 3);
    NSCAssert([view state] == LMCameraLive && [[view camera] isOpen] && [[view accessibilityHelp] isEqual:@"The camera is on."],
        @"the live picture");
    [window display];
    NSBitmapImageRep *drawn = [view bitmapImageRepForCachingDisplayInRect:[view bounds]];
    [view cacheDisplayInRect:[view bounds] toBitmapImageRep:drawn];
    const unsigned char *middle = pixel(drawn, (int)[drawn pixelsWide] / 2, (int)[drawn pixelsHigh] / 2);
    NSCAssert(abs(middle[0] - 127) < 12 && abs(middle[1] - 127) < 12, @"the picture is what is drawn");
    NSImage *photo = [view takePhoto];
    NSCAssert(photo && [view state] == LMCameraStill && [view photo] == photo && ![view camera]
        && [bitmap(photo) pixelsWide] == 480, @"the photo is the picture on show, and the camera is closed");
    NSCAssert([view takePhoto] == nil, @"a photo is taken once");
    [window display];

    // The photo, saved for this account alone. One is kept.
    NSString *saved = LMCameraSavePhoto(photo);
    NSCAssert(saved && [saved hasPrefix:folder] && mode(saved) == 0600 && mode([saved stringByDeletingLastPathComponent]) == 0700,
        @"a private file in the session's folder");
    NSBitmapImageRep *read = (NSBitmapImageRep *)[NSBitmapImageRep imageRepWithContentsOfFile:saved];
    NSCAssert([read pixelsWide] == 480 && [read pixelsHigh] == 480 && pixel(read, 0, 0)[0] == redAt(559, 640)
        && pixel(read, 479, 479)[0] == redAt(80, 640) && pixel(read, 479, 479)[1] == 255, @"saved mirrored, as it was seen");
    NSString *again = LMCameraSavePhoto(photo);
    NSCAssert(again && ![again isEqual:saved] && ![files fileExistsAtPath:saved] && [files fileExistsAtPath:again],
        @"a second photo replaces the first under a new name");
    NSCAssert(!LMCameraSavePhoto(nil), @"nothing to save, nothing saved");
    LMCameraForgetPhotos();
    NSCAssert(![files fileExistsAtPath:[again stringByDeletingLastPathComponent]], @"forgotten");

    // Taking again, and every way of leaving closes the camera.
    [view startWithDevice:@"/dev/video-none"];
    UNTIL([view state] == LMCameraLive, 3);
    NSCAssert([view state] == LMCameraLive && ![view photo], @"live again");
    [holder removeFromSuperview];
    NSCAssert([view state] == LMCameraOff && ![view camera], @"a view taken out of its window closes the camera");
    [[window contentView] addSubview:holder];
    [view startWithDevice:@"/dev/video-none"];
    UNTIL([view state] == LMCameraLive, 3);
    [window close];
    NSCAssert([view state] == LMCameraOff && ![view camera], @"closing the window closes the camera");
    [window makeKeyAndOrderFront:nil];
    [view startWithDevice:@"/dev/video-none"];
    UNTIL([view state] == LMCameraLive, 3);
    [[NSNotificationCenter defaultCenter] postNotificationName:NSApplicationWillTerminateNotification object:NSApp];
    NSCAssert([view state] == LMCameraOff && ![view camera], @"quitting closes the camera");
    [view showPhoto:photo];
    NSCAssert([view state] == LMCameraStill && [view photo] == photo, @"a photo taken earlier can be shown again");
    [view stop];
    NSCAssert([view state] == LMCameraStill, @"stopping leaves a photo on show");

    // A camera that gives no picture: its own sentence, nothing to take, and a prompt way out.
    setenv("LUMEN_CAMERA_SOURCE", "/nonexistent/camera", 1);
    [view startWithDevice:@"/dev/video-none"];
    spin(1.0);
    NSCAssert([view state] == LMCameraStarting, @"a slow start is not yet a problem");
    UNTIL([view state] == LMCameraSilent, LMTimeCameraSilent / 1000.0 + 1);
    NSCAssert([view state] == LMCameraSilent && [[view accessibilityHelp] isEqual:@"No picture is arriving."]
        && ![view takePhoto] && [[view camera] isOpen], @"no picture is its own state, and the camera keeps being asked");
    [window display];
    began = LMMotionNow();
    [view stop];
    NSCAssert([view state] == LMCameraOff && LMMotionNow() - began < 0.5, @"the way out is prompt");
    setenv("LUMEN_CAMERA_SOURCE", [pictures fileSystemRepresentation], 1);

    // A camera is never open while nobody can see its picture. A minimized
    // window closes it, and only being asked opens it again.
    Asker *watcher = [[Asker new] autorelease];
    NSNotificationCenter *center = [NSNotificationCenter defaultCenter];
    [center addObserver:watcher selector:@selector(paused:) name:LMCameraDidPauseNotification object:view];
    [view setPausedSentence:@"The camera is off."];
    [view startWithDevice:@"/dev/video-none"];
    UNTIL([view state] == LMCameraLive, 3);
    [window miniaturize:nil];
    NSCAssert([window isMiniaturized] && [view state] == LMCameraPaused && ![view camera] && ![view photo] && ![view takePhoto]
        && [[view accessibilityHelp] isEqual:@"The camera is off."] && watcher->pauses == 1,
        @"minimizing closes the camera, and the view says it is off");
    [view startWithDevice:@"/dev/video-none"];
    NSCAssert([view state] == LMCameraPaused && ![view camera] && watcher->pauses == 1,
        @"asked for in a minimized window, the camera stays closed");
    [window deminiaturize:nil];
    spin(0.4);
    NSCAssert(![window isMiniaturized] && [view state] == LMCameraPaused && ![view camera],
        @"the window coming back does not open the camera");
    [window display];
    drawn = [view bitmapImageRepForCachingDisplayInRect:[view bounds]];
    [view cacheDisplayInRect:[view bounds] toBitmapImageRep:drawn];
    middle = pixel(drawn, (int)[drawn pixelsWide] / 2, 12);
    NSCAssert(abs(middle[0] - middle[1]) < 60, @"no picture is left on show, only its place");
    [view startWithDevice:@"/dev/video-none"];
    UNTIL([view state] == LMCameraLive, 3);
    NSCAssert([view state] == LMCameraLive && [[view camera] isOpen], @"asking again opens it");

    // The screen locking closes it: the session's own mark, watched for and never polled.
    NSString *mark = [folder stringByAppendingPathComponent:@"locked"];
    [@"" writeToFile:[folder stringByAppendingPathComponent:@"sharing"] atomically:NO encoding:NSUTF8StringEncoding error:NULL];
    spin(0.4);
    NSCAssert([view state] == LMCameraLive, @"another of the session's marks is not a lock");
    [@"" writeToFile:mark atomically:NO encoding:NSUTF8StringEncoding error:NULL];
    began = LMMotionNow();
    UNTIL([view state] == LMCameraPaused, 3);
    NSCAssert([view state] == LMCameraPaused && ![view camera] && watcher->pauses == 2 && LMMotionNow() - began < 0.5,
        @"locking closes the camera at once");
    [view startWithDevice:@"/dev/video-none"];
    NSCAssert([view state] == LMCameraPaused && ![view camera], @"asked for on a locked screen, the camera stays closed");
    [files removeItemAtPath:mark error:NULL];
    spin(0.4);
    NSCAssert([view state] == LMCameraPaused && ![view camera], @"unlocking does not open the camera");
    [view startWithDevice:@"/dev/video-none"];
    UNTIL([view state] == LMCameraLive, 3);
    NSCAssert([view state] == LMCameraLive, @"asking again opens it");

    // The compositor showing the window on no screen, and the app being hidden, are the same case.
    [center postNotificationName:@"LumenWindowDidLeaveScreens" object:[[NSWindow new] autorelease]];
    NSCAssert([view state] == LMCameraLive, @"another window leaving the screen is not this one");
    [center postNotificationName:@"LumenWindowDidLeaveScreens" object:window];
    NSCAssert([view state] == LMCameraPaused && ![view camera] && watcher->pauses == 3, @"a window on no screen closes the camera");
    [view startWithDevice:@"/dev/video-none"];
    UNTIL([view state] == LMCameraLive, 3);
    [center postNotificationName:NSApplicationDidHideNotification object:NSApp];
    NSCAssert([view state] == LMCameraPaused && ![view camera] && watcher->pauses == 4, @"hiding the app closes the camera");

    // A photo is not a camera: it stays through all of it.
    [view startWithDevice:@"/dev/video-none"];
    UNTIL([view state] == LMCameraLive, 3);
    photo = [view takePhoto];
    [@"" writeToFile:mark atomically:NO encoding:NSUTF8StringEncoding error:NULL];
    spin(0.4);
    [center postNotificationName:@"LumenWindowDidLeaveScreens" object:window];
    NSCAssert(photo && [view state] == LMCameraStill && [view photo] == photo && watcher->pauses == 4, @"a photo stays on show");
    [files removeItemAtPath:mark error:NULL];

    // A camera is not left on. In a window nobody uses it turns itself off the same way, after
    // three minutes. A test may ask for that sooner, and nothing makes it later.
    NSCAssert(LMTimeCameraUnused == 180000, @"three minutes");
    setenv("LUMEN_CAMERA_UNUSED", "999999999", 1);
    NSCAssert(LMCameraUnused() == LMTimeCameraUnused / 1000.0, @"a camera cannot be made to stay on for longer");
    setenv("LUMEN_CAMERA_UNUSED", "1200", 1);
    NSCAssert(LMCameraUnused() == 1.2, @"a test need not wait three minutes");
    NSEvent *typed = [NSEvent keyEventWithType:NSKeyDown location:NSZeroPoint modifierFlags:0 timestamp:0
        windowNumber:[window windowNumber] context:nil characters:@"x" charactersIgnoringModifiers:@"x" isARepeat:NO keyCode:0];
    NSEvent *moved = [NSEvent mouseEventWithType:NSMouseMoved location:NSMakePoint(4, 4) modifierFlags:0 timestamp:0
        windowNumber:[window windowNumber] context:nil eventNumber:0 clickCount:0 pressure:0];
    id theme = [GSTheme theme];
    NSCAssert([theme respondsToSelector:@selector(lumenInputTimeInWindow:)]
        && [theme respondsToSelector:@selector(lumenNoteInputInWindow:)], @"the theme knows when a window was last used");
    [view startWithDevice:@"/dev/video-none"];
    UNTIL([view state] == LMCameraLive, 3);
    // A key, the pointer and what assistive technology is asked to do each start the count again.
    for (int i = 0; i < 9; i++) {
        spin(0.2);
        if (i % 3 == 0) [NSApp sendEvent:typed];
        else if (i % 3 == 1) [NSApp sendEvent:moved];
        else [theme lumenNoteInputInWindow:window];
    }
    NSCAssert([view state] == LMCameraLive && [[view camera] isOpen] && watcher->pauses == 4, @"a window in use keeps its camera on");
    // Another window being used is not this one.
    NSWindow *another = [[[NSWindow alloc] initWithContentRect:NSMakeRect(0, 0, 80, 80) styleMask:NSTitledWindowMask
        backing:NSBackingStoreBuffered defer:NO] autorelease];
    began = LMMotionNow();
    while ([view state] == LMCameraLive && LMMotionNow() - began < 3) {
        spin(0.1);
        [theme lumenNoteInputInWindow:another];
    }
    NSCAssert([view state] == LMCameraPaused && ![view camera] && ![view photo] && watcher->pauses == 5
        && LMMotionNow() - began > 1.0 && LMMotionNow() - began < 2.0
        && [[view accessibilityHelp] isEqual:@"The camera is off."], @"left alone, the camera turns off and the view says so");
    // Turning it on starts the count again, and a photo is not a camera: nothing counts while one is shown.
    spin(1.3);
    [view startWithDevice:@"/dev/video-none"];
    UNTIL([view state] == LMCameraLive, 3);
    spin(0.6);
    NSCAssert([view state] == LMCameraLive, @"the count starts when the camera is turned on");
    photo = [view takePhoto];
    spin(1.6);
    NSCAssert(photo && [view state] == LMCameraStill && [view photo] == photo && watcher->pauses == 5, @"a photo is never taken away");
    // A camera that is on with no picture arriving turns off the same way.
    setenv("LUMEN_CAMERA_SOURCE", "/nonexistent/camera", 1);
    [view startWithDevice:@"/dev/video-none"];
    UNTIL([view state] == LMCameraPaused, 3);
    NSCAssert([view state] == LMCameraPaused && ![view camera] && watcher->pauses == 6, @"with no picture too");
    setenv("LUMEN_CAMERA_SOURCE", [pictures fileSystemRepresentation], 1);
    unsetenv("LUMEN_CAMERA_UNUSED");
    [center removeObserver:watcher];
    [view stop];

    // The page body keeps the picture square, in the middle, with room for a line under it.
    LMSetupPhoto *body = [[[LMSetupPhoto alloc] initWithFrame:NSMakeRect(0, 0, 560, 440)] autorelease];
    [body arrange];
    NSRect square = [[body cameraView] frame];
    NSCAssert(NSWidth(square) == LMSizeCameraPreview && NSHeight(square) == LMSizeCameraPreview
        && NSMidX(square) == 280 && NSMinY(square) == 0, @"as large as the token allows on a wide page");
    [body setFrame:NSMakeRect(0, 0, 288, 250)];
    NSRect narrow = [[body cameraView] frame];
    [body setCaption:@"The photo couldn't be saved." attention:YES];
    NSCAssert(NSWidth(narrow) == NSHeight(narrow) && NSWidth(narrow) <= 250 - 2 * LMTypeLabelHeight && NSMinX(narrow) >= 0
        && NSMaxX(narrow) <= 288 && NSEqualRects(narrow, [[body cameraView] frame]) && ![body acceptsFirstResponder],
        @"smaller on a short page, and a caption moves nothing");

    // The sheet: Return takes the photo, then uses it.
    Asker *asker = [[Asker new] autorelease];
    LMPhotoSheet *sheet = [LMPhotoSheet presentPhotoIn:window header:0 device:@"/dev/video-none" title:@"Take a Photo"
        explanation:@"It's shown next to your name on the sign-in screen." take:@"Take Photo" use:@"Use Photo"
        retake:@"Retake" unsaved:@"The photo couldn't be saved." target:asker action:@selector(answered:)];
    NSCAssert(sheet && [LMReview activeIn:window] == sheet, @"the sheet is the window's one decision");
    [[sheet cameraView] setName:@"Camera" starting:@"Starting the camera…" live:@"The camera is on."
        silent:@"No picture is arriving." still:@"Your photo."];
    NSCAssert([[sheet cameraView] state] == LMCameraOff, @"the camera waits to be started");
    [sheet start];
    NSCAssert([window firstResponder] == [sheet verb] && [[[sheet verb] title] isEqual:@"Take Photo"]
        && [[sheet retake] isHidden], @"the verb has the keyboard, and there is nothing to retake yet");
    NSCAssert(NSWidth([[sheet cameraView] frame]) == LMSizeCameraPreview, @"the picture at full size in a tall window");
    NSCAssert(press(sheet, @"\r", 0) && [LMReview activeIn:window] == sheet && [[sheet cameraView] state] == LMCameraStarting,
        @"Return before a picture arrives does nothing");
    UNTIL([[sheet cameraView] state] == LMCameraLive, 3);
    press(sheet, @"\t", 0);
    NSCAssert([window firstResponder] == [sheet cancelling], @"Tab reaches Cancel");
    press(sheet, @"\t", 0);
    NSCAssert([window firstResponder] == [sheet verb], @"and comes back to the verb: two stops while the picture is live");
    NSCAssert(press(sheet, @"\r", 0) && [[sheet cameraView] state] == LMCameraStill && ![[sheet cameraView] camera]
        && [[[sheet verb] title] isEqual:@"Use Photo"] && ![[sheet retake] isHidden] && !asker->answers,
        @"Return takes the photo: the camera closes and the verb becomes Use Photo");
    NSCAssert(NSMinX([[sheet retake] frame]) < NSMinX([[sheet cancelling] frame])
        && NSMaxX([[sheet cancelling] frame]) < NSMinX([[sheet verb] frame]), @"Retake leads, then Cancel, then the verb");
    press(sheet, @"\t", 0);
    NSCAssert([window firstResponder] == [sheet retake], @"Tab reaches Retake first, in reading order");
    NSCAssert(press(sheet, @"\r", 0) && [[sheet cameraView] state] == LMCameraStarting && [[sheet retake] isHidden]
        && [window firstResponder] == [sheet verb] && [[[sheet verb] title] isEqual:@"Take Photo"],
        @"Retake opens the camera again and gives the keyboard back to the verb");
    UNTIL([[sheet cameraView] state] == LMCameraLive, 3);
    NSCAssert(press(sheet, @"\033", 0) && asker->answers == 1 && !asker->confirmed && !asker->path
        && ![[sheet cameraView] camera] && ![LMReview activeIn:window], @"Escape cancels and closes the camera");

    sheet = [LMPhotoSheet presentPhotoIn:window header:0 device:@"/dev/video-none" title:@"Take a Photo"
        explanation:nil take:@"Take Photo" use:@"Use Photo" retake:@"Retake" unsaved:@"The photo couldn't be saved."
        target:asker action:@selector(answered:)];
    [sheet start];
    UNTIL([[sheet cameraView] state] == LMCameraLive, 3);
    [[sheet verb] performClick:nil];
    NSCAssert([[sheet cameraView] state] == LMCameraStill && asker->answers == 1, @"a click takes the photo too");
    // Interactive zoom and reset by keyboard keep Tab stops unchanged and restore 1.0x when reset.
    NSCAssert(fabs([[sheet cameraView] cropZoom] - 1.0) < 0.001, @"starts at 1.0x on non-face stand-in");
    NSCAssert(press(sheet, @"+", 0) && [[sheet cameraView] cropZoom] > 1.15, @"+ zooms in");
    unichar leftArrow = NSLeftArrowFunctionKey;
    NSString *leftKey = [NSString stringWithCharacters:&leftArrow length:1];
    CGFloat beforePanX = [[sheet cameraView] cropCenter].x;
    NSCAssert(press(sheet, leftKey, NSFunctionKeyMask) && [[sheet cameraView] cropCenter].x < beforePanX,
        @"Left arrow pans the zoomed crop");
    NSCAssert(press(sheet, @"0", 0) && fabs([[sheet cameraView] cropZoom] - 1.0) < 0.001
        && fabs([[sheet cameraView] cropCenter].x - 0.5) < 0.001, @"0 resets to 1.0x center");
    // A photo that cannot be written says so and stays.
    setenv("XDG_RUNTIME_DIR", "/nonexistent/runtime", 1);
    NSString *elsewhere = NSTemporaryDirectory();
    if (![files isWritableFileAtPath:elsewhere]) {
        press(sheet, @"\r", 0);
        NSCAssert([[sheet said] isEqual:@"The photo couldn't be saved."] && asker->answers == 1, @"an unsaved photo keeps the sheet");
    }
    setenv("XDG_RUNTIME_DIR", made, 1);
    NSCAssert(press(sheet, @"\r", 0) && asker->answers == 2 && asker->confirmed && [files fileExistsAtPath:asker->path]
        && mode(asker->path) == 0600, @"Return uses the photo: the owner is told once, with the file");
    read = (NSBitmapImageRep *)[NSBitmapImageRep imageRepWithContentsOfFile:asker->path];
    NSCAssert([read pixelsWide] == 480 && pixel(read, 0, 0)[0] == redAt(559, 640), @"the file is the photo");

    // Chosen file crop sheet (+presentCropIn:...): smart auto-frames detected portrait, allows pan/zoom/reset, and saves 512x512 PNG.
    NSImage *chosenPortrait = [[[NSImage alloc] initWithSize:NSMakeSize(1280, 720)] autorelease];
    [chosenPortrait addRepresentation:portraitLeft];
    LMPhotoSheet *cropSheet = [LMPhotoSheet presentCropIn:window header:0 image:chosenPortrait
        title:@"Adjust Picture" explanation:@"Drag to reposition or zoom to frame your picture."
        use:@"Use Picture" target:asker action:@selector(answered:)];
    NSCAssert(cropSheet && [LMReview activeIn:window] == cropSheet, @"crop sheet is presented");
    LMCameraView *cropView = [cropSheet cameraView];
    NSCAssert([cropView state] == LMCameraStill && [cropView hasSmartCrop]
        && [cropView cropZoom] > 1.25
        && fabs([cropView cropCenter].x - 420.0 / 1280.0) < 0.04,
        @"chosen portrait automatically centers and zooms on the face");
    NSCAssert(![cropSheet retake], @"a chosen file has no Retake button");
    press(cropSheet, @"\t", 0);
    NSCAssert([window firstResponder] == [cropSheet cancelling], @"Tab reaches Cancel");
    press(cropSheet, @"\t", 0);
    NSCAssert([window firstResponder] == [cropSheet verb], @"and returns directly to Use Picture");
    // Reset to 1.0x, then re-apply smart Auto crop with 'a', click the pill controls (+, -, Reset/Auto), drag to pan, and confirm.
    NSCAssert(press(cropSheet, @"0", 0) && fabs([cropView cropZoom] - 1.0) < 0.001, @"0 resets chosen crop");
    NSCAssert(press(cropSheet, @"a", 0) && [cropView cropZoom] > 1.25, @"a re-applies smart portrait crop");
    [window display];
    CGFloat smartZoom = [cropView cropZoom];
    CGFloat pillY = NSHeight([cropView bounds]) - 14 - 14;
    CGFloat pillLeft = round(NSMidX([cropView bounds]) - (28 + 38 + 28 + 1 + 48) / 2.0);
    NSPoint modePt = [cropView convertPoint:NSMakePoint(pillLeft + 28 + 38 + 28 + 1 + 24, pillY) toView:nil];
    [cropView mouseDown:[NSEvent mouseEventWithType:NSLeftMouseDown location:modePt modifierFlags:0 timestamp:0
        windowNumber:[window windowNumber] context:nil eventNumber:10 clickCount:1 pressure:1.0]];
    [cropView mouseUp:[NSEvent mouseEventWithType:NSLeftMouseUp location:modePt modifierFlags:0 timestamp:0
        windowNumber:[window windowNumber] context:nil eventNumber:11 clickCount:1 pressure:0.0]];
    NSCAssert(fabs([cropView cropZoom] - 1.0) < 0.001, @"clicking Reset on pill returns to 1.0x");
    [cropView mouseDown:[NSEvent mouseEventWithType:NSLeftMouseDown location:modePt modifierFlags:0 timestamp:0
        windowNumber:[window windowNumber] context:nil eventNumber:12 clickCount:1 pressure:1.0]];
    [cropView mouseUp:[NSEvent mouseEventWithType:NSLeftMouseUp location:modePt modifierFlags:0 timestamp:0
        windowNumber:[window windowNumber] context:nil eventNumber:13 clickCount:1 pressure:0.0]];
    NSCAssert(fabs([cropView cropZoom] - smartZoom) < 0.01, @"clicking Auto on pill restores smart portrait crop");
    NSPoint plusPt = [cropView convertPoint:NSMakePoint(pillLeft + 28 + 38 + 14, pillY) toView:nil];
    [cropView mouseDown:[NSEvent mouseEventWithType:NSLeftMouseDown location:plusPt modifierFlags:0 timestamp:0
        windowNumber:[window windowNumber] context:nil eventNumber:14 clickCount:1 pressure:1.0]];
    [cropView mouseUp:[NSEvent mouseEventWithType:NSLeftMouseUp location:plusPt modifierFlags:0 timestamp:0
        windowNumber:[window windowNumber] context:nil eventNumber:15 clickCount:1 pressure:0.0]];
    NSCAssert([cropView cropZoom] > smartZoom + 0.2, @"clicking + on pill zooms in");
    NSPoint minusPt = [cropView convertPoint:NSMakePoint(pillLeft + 14, pillY) toView:nil];
    [cropView mouseDown:[NSEvent mouseEventWithType:NSLeftMouseDown location:minusPt modifierFlags:0 timestamp:0
        windowNumber:[window windowNumber] context:nil eventNumber:16 clickCount:1 pressure:1.0]];
    [cropView mouseUp:[NSEvent mouseEventWithType:NSLeftMouseUp location:minusPt modifierFlags:0 timestamp:0
        windowNumber:[window windowNumber] context:nil eventNumber:17 clickCount:1 pressure:0.0]];
    NSCAssert(fabs([cropView cropZoom] - smartZoom) < 0.01, @"clicking - on pill zooms out");
    NSPoint viewMid = [cropView convertPoint:NSMakePoint(NSMidX([cropView bounds]), NSMidY([cropView bounds])) toView:nil];
    NSPoint dragged = [cropView convertPoint:NSMakePoint(NSMidX([cropView bounds]) + 40, NSMidY([cropView bounds]) + 20) toView:nil];
    CGFloat preDragX = [cropView cropCenter].x;
    [cropView mouseDown:[NSEvent mouseEventWithType:NSLeftMouseDown location:viewMid modifierFlags:0 timestamp:0
        windowNumber:[window windowNumber] context:nil eventNumber:1 clickCount:1 pressure:1.0]];
    [cropView mouseDragged:[NSEvent mouseEventWithType:NSLeftMouseDragged location:dragged modifierFlags:0 timestamp:0
        windowNumber:[window windowNumber] context:nil eventNumber:2 clickCount:1 pressure:1.0]];
    [cropView mouseUp:[NSEvent mouseEventWithType:NSLeftMouseUp location:dragged modifierFlags:0 timestamp:0
        windowNumber:[window windowNumber] context:nil eventNumber:3 clickCount:1 pressure:0.0]];
    NSCAssert([cropView cropCenter].x < preDragX, @"dragging right shifts crop window left to follow pointer");
    [window display];
    // Reduced-motion visual stillness: two consecutive renders of LMCameraStill with crop pill match pixel-for-pixel.
    NSBitmapImageRep *stillA = [cropView bitmapImageRepForCachingDisplayInRect:[cropView bounds]];
    NSBitmapImageRep *stillB = [cropView bitmapImageRepForCachingDisplayInRect:[cropView bounds]];
    [cropView cacheDisplayInRect:[cropView bounds] toBitmapImageRep:stillA];
    spin(0.05);
    [cropView cacheDisplayInRect:[cropView bounds] toBitmapImageRep:stillB];
    NSCAssert([stillA bytesPerRow] == [stillB bytesPerRow]
        && memcmp([stillA bitmapData], [stillB bitmapData], (size_t)[stillA bytesPerRow] * [stillA pixelsHigh]) == 0,
        @"still crop view has zero animated pixel movement");
    NSCAssert(press(cropSheet, @"\r", 0) && asker->answers == 3 && asker->confirmed
        && [files fileExistsAtPath:asker->path] && mode(asker->path) == 0600, @"Use Picture writes private cropped PNG");
    NSBitmapImageRep *croppedSaved = (NSBitmapImageRep *)[NSBitmapImageRep imageRepWithContentsOfFile:asker->path];
    NSCAssert([croppedSaved pixelsWide] == 512 && [croppedSaved pixelsHigh] == 512, @"cropped file is 512x512");

    // Live 1280x720 portrait stand-in camera: takePhoto captures full mirrored frame and smart-crops onto the mirrored face.
    NSString *portraitCamPath = [folder stringByAppendingPathComponent:@"portrait-cam.png"];
    [[portraitLeft representationUsingType:NSPNGFileType properties:[NSDictionary dictionary]]
        writeToFile:portraitCamPath atomically:YES];
    setenv("LUMEN_CAMERA_SOURCE", [portraitCamPath fileSystemRepresentation], 1);
    LMPhotoSheet *portraitSheet = [LMPhotoSheet presentPhotoIn:window header:0 device:@"/dev/video-none"
        title:@"Take a Photo" explanation:nil take:@"Take Photo" use:@"Use Photo" retake:@"Retake"
        unsaved:@"The photo couldn't be saved." target:asker action:@selector(answered:)];
    [portraitSheet start];
    UNTIL([[portraitSheet cameraView] state] == LMCameraLive, 3);
    NSCAssert(press(portraitSheet, @"\r", 0) && [[portraitSheet cameraView] state] == LMCameraStill,
        @"Return captures live portrait");
    // Source face at x=420/1280 mirrors to (1280 - 420)/1280 = 860/1280 = 0.672 in the full mirrored frame!
    NSCAssert([[portraitSheet cameraView] hasSmartCrop]
        && [[portraitSheet cameraView] cropZoom] > 1.25
        && fabs([[portraitSheet cameraView] cropCenter].x - (1280.0 - 420.0) / 1280.0) < 0.05,
        @"live widescreen webcam photo auto-centers on the off-center mirrored face");
    press(portraitSheet, @"\033", 0);
    setenv("LUMEN_CAMERA_SOURCE", [pictures fileSystemRepresentation], 1);

    // The sheet stays when the camera closes by itself, and its verb turns the camera on.
    sheet = [LMPhotoSheet presentPhotoIn:window header:0 device:@"/dev/video-none" title:@"Take a Photo"
        explanation:nil take:@"Take Photo" use:@"Use Photo" retake:@"Retake" unsaved:@"The photo couldn't be saved."
        target:asker action:@selector(answered:)];
    [sheet setPausedSentence:@"The camera is off." turnOn:@"Turn On Camera"];
    [sheet start];
    UNTIL([[sheet cameraView] state] == LMCameraLive, 3);
    NSUInteger before = asker->answers;
    [center postNotificationName:@"LumenWindowDidLeaveScreens" object:window];
    NSCAssert([[sheet cameraView] state] == LMCameraPaused && ![[sheet cameraView] camera] && [LMReview activeIn:window] == sheet
        && [[[sheet verb] title] isEqual:@"Turn On Camera"] && [[sheet retake] isHidden] && [window firstResponder] == [sheet verb]
        && [[[sheet cameraView] accessibilityHelp] isEqual:@"The camera is off."] && asker->answers == before,
        @"the sheet stays, says the camera is off and offers to turn it on");
    press(sheet, @"\t", 0);
    press(sheet, @"\t", 0);
    NSCAssert([window firstResponder] == [sheet verb], @"still two stops");
    NSCAssert(press(sheet, @"\r", 0) && [[sheet cameraView] state] == LMCameraStarting && [[[sheet verb] title] isEqual:@"Take Photo"]
        && asker->answers == before, @"Return turns the camera on, and the verb takes the photo again");
    UNTIL([[sheet cameraView] state] == LMCameraLive, 3);
    [@"" writeToFile:mark atomically:NO encoding:NSUTF8StringEncoding error:NULL];
    UNTIL([[sheet cameraView] state] == LMCameraPaused, 3);
    NSCAssert([[sheet cameraView] state] == LMCameraPaused && [[[sheet verb] title] isEqual:@"Turn On Camera"],
        @"a locked screen closes the sheet's camera too");
    [files removeItemAtPath:mark error:NULL];
    spin(0.3);
    NSCAssert([[sheet cameraView] state] == LMCameraPaused, @"and unlocking leaves it closed");
    [[sheet verb] performClick:nil];
    UNTIL([[sheet cameraView] state] == LMCameraLive, 3);
    NSCAssert(press(sheet, @"\r", 0) && [[sheet cameraView] state] == LMCameraStill && [[[sheet verb] title] isEqual:@"Use Photo"],
        @"a click turns it on as well, and the photo is taken as before");
    // Left on, the sheet's camera turns off the same way, and the same verb turns it on.
    setenv("LUMEN_CAMERA_UNUSED", "1200", 1);
    [[sheet retake] performClick:nil];
    UNTIL([[sheet cameraView] state] == LMCameraLive, 3);
    before = asker->answers;
    UNTIL([[sheet cameraView] state] == LMCameraPaused, 3);
    NSCAssert([[sheet cameraView] state] == LMCameraPaused && [LMReview activeIn:window] == sheet
        && [[[sheet verb] title] isEqual:@"Turn On Camera"] && [[sheet retake] isHidden] && asker->answers == before,
        @"a sheet left alone says the camera is off and offers to turn it on");
    unsetenv("LUMEN_CAMERA_UNUSED");
    NSCAssert(press(sheet, @"\r", 0) && [[sheet cameraView] state] == LMCameraStarting && [[[sheet verb] title] isEqual:@"Take Photo"],
        @"and Return turns it on");
    press(sheet, @"\033", 0);
    asker->answers = 2; // Keep subsequent answer counter expectations aligned.

    // The owner closing takes the sheet and the camera with it.
    sheet = [LMPhotoSheet presentPhotoIn:window header:0 device:@"/dev/video-none" title:@"Take a Photo"
        explanation:nil take:@"Take Photo" use:@"Use Photo" retake:@"Retake" unsaved:@"The photo couldn't be saved."
        target:asker action:@selector(answered:)];
    [sheet start];
    UNTIL([[sheet cameraView] state] == LMCameraLive, 3);
    LMCameraView *watched = [[[sheet cameraView] retain] autorelease];
    [window close];
    NSCAssert(asker->answers == 3 && !asker->confirmed && ![watched camera] && [watched state] == LMCameraOff,
        @"closing the window cancels, with the camera closed");

    // A short window keeps the picture no smaller than its minimum and scrolls.
    [window setContentSize:NSMakeSize(320, 300)];
    [window makeKeyAndOrderFront:nil];
    sheet = [LMPhotoSheet presentPhotoIn:window header:0 device:@"/dev/video-none" title:@"Take a Photo"
        explanation:@"It's shown next to your name on the sign-in screen." take:@"Take Photo" use:@"Use Photo"
        retake:@"Retake" unsaved:@"The photo couldn't be saved." target:asker action:@selector(answered:)];
    [sheet start];
    NSCAssert(NSWidth([[sheet cameraView] frame]) >= LMPhotoSheetSideMin && NSWidth([[sheet cameraView] frame]) < LMSizeCameraPreview
        && NSMaxX([[sheet cameraView] frame]) <= 320, @"a smaller picture in a small window");
    UNTIL([[sheet cameraView] state] == LMCameraLive, 3);
    press(sheet, @"\r", 0);
    NSCAssert([[sheet cameraView] state] == LMCameraStill && [[sheet retake] superview] == [[sheet cancelling] superview],
        @"Retake joins the other actions wherever they are");
    [window display];
    press(sheet, @"\033", 0);
    NSCAssert(asker->answers == 4 && !asker->confirmed, @"cancelled");

    LMCameraForgetPhotos();
    [files removeItemAtPath:folder error:NULL];
    [window release];
    [pool drain];
    printf("LumenKit camera square, mirror, stand-in, view states, closing when unseen or left on, photo file, page body, "
        "smart portrait crop and photo sheet passed\n");
    return 0;
}
