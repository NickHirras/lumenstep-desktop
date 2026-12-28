// SPDX-License-Identifier: GPL-2.0-or-later
// Strictly opt-in V4L2 webcam capture controller.
// Hardware devices are NEVER probed or opened until the user explicitly activates webcam mode.

#import "LCWebcam.h"
#include <ctype.h>
#include <errno.h>
#include <fcntl.h>
#include <libv4l2.h>
#include <linux/videodev2.h>
#include <stdlib.h>
#include <string.h>
#include <sys/ioctl.h>
#include <unistd.h>

@implementation LCWebcamController

- (id)init {
    self = [super init];
    if (!self) return nil;
    active = NO;
    deviceFd = -1;
    statusMessage = [@"Webcam off" copy];
    return self;
}

- (void)dealloc {
    [self deactivate];
    [devicePath release];
    [deviceName release];
    [statusMessage release];
    [super dealloc];
}

- (BOOL)isActive { return active; }
- (NSString *)devicePath { return devicePath; }
- (NSString *)deviceName { return deviceName; }
- (NSString *)statusMessage { return statusMessage; }

- (void)setStatus:(NSString *)msg {
    [statusMessage release];
    statusMessage = [msg copy];
}

static NSString *preferredWebcamPath(void) {
    const char *xdg = getenv("XDG_CONFIG_HOME");
    NSString *configPath = nil;
    if (xdg && xdg[0] == '/') {
        configPath = [[NSString stringWithUTF8String:xdg] stringByAppendingPathComponent:@"lumenstep-media.json"];
    } else {
        configPath = [NSHomeDirectory() stringByAppendingPathComponent:@".config/lumenstep-media.json"];
    }
    NSData *data = [NSData dataWithContentsOfFile:configPath];
    if (!data) return nil;
    id parsed = [NSJSONSerialization JSONObjectWithData:data options:0 error:NULL];
    if (![parsed isKindOfClass:[NSDictionary class]]) return nil;
    id webcam = [(NSDictionary *)parsed objectForKey:@"webcam"];
    if ([webcam isKindOfClass:[NSString class]] && [(NSString *)webcam hasPrefix:@"/dev/video"]) {
        return (NSString *)webcam;
    }
    return nil;
}

static BOOL containsIRWord(NSString *text) {
    if (![text length]) return NO;
    const char *s = [text UTF8String];
    if (!s) return NO;
    for (const char *p = s; *p; p++) {
        BOOL boundaryBefore = (p == s) || !isalnum((unsigned char)p[-1]);
        if (!boundaryBefore) continue;
        if (strncasecmp(p, "infrared", 8) == 0 && !isalnum((unsigned char)p[8])) return YES;
        if (strncasecmp(p, "ir", 2) == 0 && !isalnum((unsigned char)p[2])) return YES;
    }
    return NO;
}

static BOOL isEligibleWebcamDevice(NSString *devPath) {
    NSString *node = [devPath lastPathComponent];
    if (![node hasPrefix:@"video"]) return NO;
    NSString *sysDir = [@"/sys/class/video4linux" stringByAppendingPathComponent:node];
    BOOL isDir = NO;
    if (![[NSFileManager defaultManager] fileExistsAtPath:sysDir isDirectory:&isDir] || !isDir) {
        return YES;
    }
    NSString *idxText = [[NSString stringWithContentsOfFile:[sysDir stringByAppendingPathComponent:@"index"]
                                                   encoding:NSUTF8StringEncoding error:NULL]
        stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    if ([idxText length] && [idxText integerValue] != 0) return NO;

    NSString *ifaceText = [NSString stringWithContentsOfFile:
        [[sysDir stringByAppendingPathComponent:@"device"] stringByAppendingPathComponent:@"interface"]
        encoding:NSUTF8StringEncoding error:NULL];
    if (containsIRWord(ifaceText)) return NO;

    NSString *nameText = [NSString stringWithContentsOfFile:[sysDir stringByAppendingPathComponent:@"name"]
                                                   encoding:NSUTF8StringEncoding error:NULL];
    if (containsIRWord(nameText)) return NO;
    return YES;
}

- (BOOL)activateWithUserConsentError:(NSString **)errorOut {
    if (active && deviceFd >= 0) return YES;

    const char *noHw = getenv("LUMEN_CAMERA_NO_HARDWARE");
    if (noHw && noHw[0] && strcmp(noHw, "0") != 0) {
        NSString *msg = @"Webcam unavailable in this session.";
        [self setStatus:msg];
        if (errorOut) *errorOut = msg;
        return NO;
    }

    NSMutableArray *candidates = [NSMutableArray array];
    NSString *preferred = preferredWebcamPath();
    if (preferred && isEligibleWebcamDevice(preferred)) [candidates addObject:preferred];
    for (int idx = 0; idx < 16; idx++) {
        NSString *path = [NSString stringWithFormat:@"/dev/video%d", idx];
        if (![candidates containsObject:path] && isEligibleWebcamDevice(path)) {
            [candidates addObject:path];
        }
    }

    BOOL busy = NO;
    for (NSString *candidate in candidates) {
        const char *pathBuf = [candidate fileSystemRepresentation];
        if (!pathBuf || access(pathBuf, R_OK | W_OK) != 0) continue;

        int fd = v4l2_open(pathBuf, O_RDWR | O_NONBLOCK, 0);
        if (fd < 0) {
            if (errno == EBUSY) busy = YES;
            continue;
        }

        struct v4l2_capability cap;
        memset(&cap, 0, sizeof(cap));
        if (v4l2_ioctl(fd, VIDIOC_QUERYCAP, &cap) != 0 ||
            !(cap.capabilities & V4L2_CAP_VIDEO_CAPTURE)) {
            v4l2_close(fd);
            continue;
        }

        struct v4l2_format fmt;
        memset(&fmt, 0, sizeof(fmt));
        fmt.type = V4L2_BUF_TYPE_VIDEO_CAPTURE;
        fmt.fmt.pix.width = 640;
        fmt.fmt.pix.height = 480;
        fmt.fmt.pix.pixelformat = V4L2_PIX_FMT_RGB24;
        fmt.fmt.pix.field = V4L2_FIELD_INTERLACED;
        if (v4l2_ioctl(fd, VIDIOC_S_FMT, &fmt) != 0) {
            if (errno == EBUSY) busy = YES;
            v4l2_close(fd);
            continue;
        }

        deviceFd = fd;
        frameWidth = (NSInteger)fmt.fmt.pix.width;
        frameHeight = (NSInteger)fmt.fmt.pix.height;
        [devicePath release];
        devicePath = [candidate copy];
        [deviceName release];
        deviceName = [[NSString stringWithUTF8String:(const char *)cap.card] copy];
        active = YES;
        NSLog(@"LumenCamera: webcam %@ at %@, %ldx%ld", deviceName, devicePath, (long)frameWidth, (long)frameHeight);
        [self setStatus:@"Webcam on"];
        return YES;
    }

    NSString *msg = busy ? @"Another app is using the webcam. Close it, then try again."
                         : @"No webcam found. Plug one in, then try again.";
    [self setStatus:msg];
    if (errorOut) *errorOut = msg;
    return NO;
}

- (void)deactivate {
    if (deviceFd >= 0) {
        v4l2_close(deviceFd);
        deviceFd = -1;
    }
    active = NO;
    [self setStatus:@"Webcam off"];
}

- (NSImage *)captureFrameImageAndSaveJPEGTo:(NSString *)jpegPath error:(NSString **)errorOut {
    if (!active || deviceFd < 0 || frameWidth <= 0 || frameHeight <= 0) {
        if (errorOut) *errorOut = @"The webcam is off. Press Enable Webcam first.";
        return nil;
    }
    size_t expected = (size_t)(frameWidth * frameHeight * 3);
    unsigned char *rgb = (unsigned char *)malloc(expected);
    if (!rgb) {
        if (errorOut) *errorOut = @"Not enough memory. Close some apps, then try again.";
        return nil;
    }
    ssize_t got = -1;
    for (int tries = 0; tries < 10; tries++) {
        got = v4l2_read(deviceFd, rgb, expected);
        if (got > 0) break;
        if (errno != EAGAIN) break;
        usleep(30000);
    }
    if (got != (ssize_t)expected) {
        NSLog(@"LumenCamera: webcam read returned %ld: %s", (long)got, got < 0 ? strerror(errno) : "short frame");
        free(rgb);
        // Unplugged or stuck: let go, so Enable Webcam can open it afresh.
        [self deactivate];
        if (errorOut) *errorOut = @"The webcam stopped. Plug it in, then press Enable Webcam.";
        return nil;
    }

    NSBitmapImageRep *rep = [[[NSBitmapImageRep alloc]
        initWithBitmapDataPlanes:&rgb
                      pixelsWide:frameWidth
                      pixelsHigh:frameHeight
                   bitsPerSample:8
                 samplesPerPixel:3
                        hasAlpha:NO
                        isPlanar:NO
                  colorSpaceName:NSCalibratedRGBColorSpace
                     bytesPerRow:frameWidth * 3
                    bitsPerPixel:24] autorelease];
    // Copy into an owned bitmap rep before freeing rgb
    NSData *tiffData = [rep TIFFRepresentation];
    free(rgb);
    if (!tiffData) {
        if (errorOut) *errorOut = @"The photo wasn’t saved. Press Take Photo to try again.";
        return nil;
    }
    NSBitmapImageRep *ownedRep = [NSBitmapImageRep imageRepWithData:tiffData];
    if ([jpegPath length]) {
        NSDictionary *props = [NSDictionary dictionaryWithObject:[NSNumber numberWithFloat:0.92f]
                                                          forKey:NSImageCompressionFactor];
        NSData *jpg = [ownedRep representationUsingType:NSJPEGFileType properties:props];
        if (![jpg writeToFile:jpegPath atomically:YES]) {
            NSLog(@"LumenCamera: cannot write %@", jpegPath);
            if (errorOut) *errorOut = @"Not saved. Free some space or choose another folder.";
            return nil;
        }
    }
    NSImage *img = [[[NSImage alloc] initWithData:tiffData] autorelease];
    return img;
}

@end
