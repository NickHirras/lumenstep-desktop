// SPDX-License-Identifier: GPL-2.0-or-later
#ifndef _GNU_SOURCE
#define _GNU_SOURCE
#endif
#import "VMDisplay.h"
#include <errno.h>
#include <linux/input-event-codes.h>
#include <poll.h>
#include <sys/socket.h>
#include <sys/un.h>
#include <unistd.h>

// Only the private, same-user QEMU socket speaks here. Negotiate raw RGB,
// DesktopSize and QEMU physical keys. Never request clipboard integration,
// a pointer grab, a network endpoint or a remote authentication flow.
enum { VMRaw = 0, VMDesktopSize = -223, VMRichCursor = -239, VMPhysicalKeys = -258 };
enum { VMMaxPixels = 4096 * 4096 };

static uint16_t read16(const uint8_t *p) { return p[0] << 8 | p[1]; }
static uint32_t read32(const uint8_t *p) { return (uint32_t)read16(p) << 16 | read16(p + 2); }

static BOOL receiveBytes(int fd, void *buffer, size_t length) {
    uint8_t *p = buffer;
    while (length) {
        ssize_t n = recv(fd, p, length, 0);
        if (n < 0 && errno == EINTR) continue;
        if (n <= 0) return NO;
        p += n;
        length -= n;
    }
    return YES;
}

static BOOL discardBytes(int fd, uint32_t length) {
    uint8_t bytes[4096];
    if (length > 1024 * 1024) return NO;
    while (length) {
        size_t n = MIN(length, sizeof bytes);
        if (!receiveBytes(fd, bytes, n)) return NO;
        length -= n;
    }
    return YES;
}

// Short protocol requests only. Never block AppKit on a stalled guest. If
// a message could not be written in full, the stream is no longer usable.
static BOOL sendBytes(int fd, const void *bytes, size_t length) {
    ssize_t sent;
    do {
        sent = send(fd, bytes, length, MSG_NOSIGNAL | MSG_DONTWAIT);
    } while (sent < 0 && errno == EINTR);
    if (sent == (ssize_t)length) return YES;
    shutdown(fd, SHUT_RDWR);
    return NO;
}

@interface VMDisplay (Updates)
- (void)acceptFrame:(VMGuestLink *)source;
- (void)lostConnection:(VMGuestLink *)source;
@end

// The reader owns a single bounded staging buffer. It waits for AppKit to
// take the changed rows before requesting another frame. No queued images,
// no cross-thread AppKit drawing, no timer when the guest screen is idle.
@interface VMGuestLink : NSObject {
@public
    VMDisplay *view; // non-owning, accessed on main thread only
    int fd;
    int width, height;
    NSRect dirty;
    uint32_t *pixels;
@private
    BOOL physicalKeys, hasFrame;
    int canceled;
}
- (void)run:(NSString *)path;
- (void)stop;
@end

@implementation VMGuestLink
- (id)init {
    if ((self = [super init])) fd = socket(AF_UNIX, SOCK_STREAM | SOCK_CLOEXEC, 0);
    return self;
}

- (void)dealloc {
    if (fd >= 0) close(fd);
    free(pixels);
    [super dealloc];
}

- (void)stop {
    view = nil;
    __atomic_store_n(&canceled, 1, __ATOMIC_RELEASE);
    if (fd >= 0) shutdown(fd, SHUT_RDWR);
}

- (BOOL)resizeWidth:(int)w height:(int)h {
    if (!w || !h || w > 8192 || h > 8192 || w * h > VMMaxPixels) return NO;
    free(pixels);
    pixels = calloc((size_t)w * h, sizeof *pixels);
    width = w;
    height = h;
    dirty = NSZeroRect;
    return pixels != NULL;
}

- (BOOL)requestFrame:(BOOL)incremental {
    uint8_t request[] = { 3, incremental, 0, 0, 0, 0, width >> 8, width, height >> 8, height };
    return sendBytes(fd, request, sizeof request);
}

- (BOOL)openSocket:(NSString *)path {
    const char *name = [path fileSystemRepresentation];
    struct sockaddr_un address = { .sun_family = AF_UNIX };
    if (fd < 0 || !name || name[0] != '/' || strlen(name) >= sizeof address.sun_path) return NO;
    strcpy(address.sun_path, name);
    struct timeval timeout = { .tv_sec = 5 };
    setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &timeout, sizeof timeout);
    setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &timeout, sizeof timeout);
    if (connect(fd, (struct sockaddr *)&address, sizeof address) ||
        __atomic_load_n(&canceled, __ATOMIC_ACQUIRE)) return NO;
    struct ucred peer;
    socklen_t size = sizeof peer;
    if (getsockopt(fd, SOL_SOCKET, SO_PEERCRED, &peer, &size) || peer.uid != geteuid()) return NO;

    uint8_t bytes[256], shared = 1;
    if (!receiveBytes(fd, bytes, 12) || memcmp(bytes, "RFB 003.008\n", 12) ||
        !sendBytes(fd, bytes, 12)) return NO;
    uint8_t count, none = 1;
    if (!receiveBytes(fd, &count, 1) || !count || !receiveBytes(fd, bytes, count) ||
        !memchr(bytes, none, count) || !sendBytes(fd, &none, 1) ||
        !receiveBytes(fd, bytes, 4) || read32(bytes) ||
        !sendBytes(fd, &shared, 1) || !receiveBytes(fd, bytes, 24) ||
        ![self resizeWidth:read16(bytes) height:read16(bytes + 2)] ||
        !discardBytes(fd, read32(bytes + 20))) return NO;

    // RGBX in memory on both supported architectures. QEMU acknowledges
    // its extended key format in a separate pseudo-rectangle.
    static const uint8_t setup[] = {
        0, 0, 0, 0, 32, 24, 0, 1, 0, 255, 0, 255, 0, 255, 0, 8, 16, 0, 0, 0,
        2, 0, 0, 4, // SetEncodings
        0, 0, 0, 0, 255, 255, 255, 33, 255, 255, 254, 254, // Raw, DesktopSize, physical keys
        255, 255, 255, 17 // RichCursor
    };
    return sendBytes(fd, setup, sizeof setup) && [self requestFrame:NO];
}

- (void)publish { [view acceptFrame:self]; }
- (void)finished { [view lostConnection:self]; }

- (BOOL)receiveUpdate {
    // Static guest screens can be idle indefinitely. Once a message has
    // started, keep the socket timeout for truncated messages.
    if (hasFrame) {
        struct pollfd incoming = { .fd = fd, .events = POLLIN };
        int result;
        do { result = poll(&incoming, 1, -1); } while (result < 0 && errno == EINTR);
        if (result < 1) return NO;
    }
    uint8_t bytes[12];
    if (!receiveBytes(fd, bytes, 1)) return NO;
    if (bytes[0] == 2) return YES; // Guest bell
    if (bytes[0] == 3) // Legacy clipboard text. Discard without decoding.
        return receiveBytes(fd, bytes, 7) && discardBytes(fd, read32(bytes + 3));
    if (bytes[0] || !receiveBytes(fd, bytes, 3)) return NO;
    int count = read16(bytes + 1);
    if (count > 4096) return NO;
    int remaining = VMMaxPixels;
    BOOL resized = NO;
    dirty = NSZeroRect;
    for (int i = 0; i < count; i++) {
        if (!receiveBytes(fd, bytes, sizeof bytes)) return NO;
        int x = read16(bytes), y = read16(bytes + 2);
        int w = read16(bytes + 4), h = read16(bytes + 6);
        int32_t encoding = (int32_t)read32(bytes + 8);
        if (encoding == VMPhysicalKeys) { physicalKeys = YES; continue; }
        if (encoding == VMRichCursor) {
            // Leave the host pointer visible and responsive. Never let the
            // guest replace it with a misleading or invisible cursor.
            if (w > 512 || h > 512 || w * h > remaining) return NO;
            remaining -= w * h;
            if (!discardBytes(fd, w * h * 4) || !discardBytes(fd, ((w + 7) / 8) * h)) return NO;
            continue;
        }
        if (encoding == VMDesktopSize) {
            if (resized || ![self resizeWidth:w height:h]) return NO;
            resized = YES;
            continue;
        }
        if (encoding != VMRaw || !w || !h || x + w > width || y + h > height ||
            w * h > remaining) return NO;
        remaining -= w * h;
        int stride = w == width ? w * h : w;
        for (int offset = 0; offset < w * h; offset += stride) {
            uint32_t *dest = pixels + (y + offset / w) * width + x;
            if (!receiveBytes(fd, dest, stride * sizeof *dest)) return NO;
            for (int j = 0; j < stride; j++) dest[j] |= 0xff000000;
        }
        dirty = NSUnionRect(dirty, NSMakeRect(x, y, w, h));
    }
    if (!NSIsEmptyRect(dirty)) {
        if (!physicalKeys) return NO;
        hasFrame = YES;
        [self performSelectorOnMainThread:@selector(publish) withObject:nil waitUntilDone:YES];
    }
    return [self requestFrame:!resized];
}

- (void)run:(NSString *)path {
    NSAutoreleasePool *pool = [NSAutoreleasePool new];
    if ([self openSocket:path]) {
        while (!__atomic_load_n(&canceled, __ATOMIC_ACQUIRE)) {
            NSAutoreleasePool *iteration = [NSAutoreleasePool new];
            BOOL ok = [self receiveUpdate];
            [iteration drain];
            if (!ok) break;
        }
    }
    [self performSelectorOnMainThread:@selector(finished) withObject:nil waitUntilDone:NO];
    [pool drain];
}
@end

// Wayland sends the evdev code plus the XKB offset. QEMU's RFB extension
// takes XT scancodes with bit 7 representing the E0 prefix. Passing physical
// keys leaves the guest in control of its keyboard layout and key repeat.
static uint8_t guestKey(unsigned code) {
    if (code <= KEY_F12) return code;
    switch (code) {
        case KEY_KPENTER: return 0x9c;
        case KEY_RIGHTCTRL: return 0x9d;
        case KEY_KPSLASH: return 0xb5;
        case KEY_SYSRQ: return 0xb7;
        case KEY_RIGHTALT: return 0xb8;
        case KEY_HOME: return 0xc7;
        case KEY_UP: return 0xc8;
        case KEY_PAGEUP: return 0xc9;
        case KEY_LEFT: return 0xcb;
        case KEY_RIGHT: return 0xcd;
        case KEY_END: return 0xcf;
        case KEY_DOWN: return 0xd0;
        case KEY_PAGEDOWN: return 0xd1;
        case KEY_INSERT: return 0xd2;
        case KEY_DELETE: return 0xd3;
        case KEY_LEFTMETA: return 0xdb;
        case KEY_RIGHTMETA: return 0xdc;
        case KEY_COMPOSE: return 0xdd;
        default: return 0;
    }
}

@implementation VMDisplay
- (void)setDelegate:(id)owner { delegate = owner; }
- (BOOL)isOpaque { return YES; }
- (BOOL)isConnected { return bitmap != nil; }
- (void)setInputEnabled:(BOOL)enabled {
    if (!enabled && !inputDisabled) [self releaseInput];
    inputDisabled = !enabled;
}
- (BOOL)acceptsFirstResponder { return !inputDisabled && [self isConnected]; }
- (BOOL)lumenWantsPhysicalKeys { return [self acceptsFirstResponder]; }
- (void)reportFocus { [delegate displayFocusChanged:self]; }
- (BOOL)becomeFirstResponder {
    [NSObject cancelPreviousPerformRequestsWithTarget:self selector:@selector(reportFocus) object:nil];
    [self reportFocus];
    return YES;
}

- (NSString *)accessibilityLabel { return @"Virtual machine screen"; }
- (NSString *)accessibilityRole { return NSAccessibilityImageRole; }
- (NSString *)accessibilityHelp { return @"Press to use the keyboard here. Ctrl+Alt+G returns to LumenStep."; }
- (BOOL)accessibilityPerformPress { return [self acceptsFirstResponder] && [[self window] makeFirstResponder:self]; }

- (void)windowLostFocus:(NSNotification *)note { [self releaseInput]; }

- (void)viewWillMoveToWindow:(NSWindow *)window {
    NSNotificationCenter *center = [NSNotificationCenter defaultCenter];
    [center removeObserver:self name:NSWindowDidResignKeyNotification object:[self window]];
    if ([self window] != window) [self releaseInput];
    if (window) {
        [center addObserver:self selector:@selector(windowLostFocus:)
                       name:NSWindowDidResignKeyNotification object:window];
        [window setAcceptsMouseMovedEvents:YES];
    }
    [super viewWillMoveToWindow:window];
}

- (void)dealloc {
    [[NSNotificationCenter defaultCenter] removeObserver:self];
    delegate = nil;
    [self disconnect];
    [super dealloc];
}

- (void)disconnect {
    [self releaseInput];
    [link stop];
    [link release]; link = nil;
    [bitmap release]; bitmap = nil;
    [self setNeedsDisplay:YES];
}

- (void)connectToSocket:(NSString *)path {
    [self disconnect];
    link = [VMGuestLink new];
    link->view = self;
    [NSThread detachNewThreadSelector:@selector(run:) toTarget:link withObject:path];
    [delegate display:self status:@"Connecting…"];
}

- (void)lostConnection:(VMGuestLink *)source {
    if (source != link) return;
    [self disconnect];
    [delegate display:self status:@"The display disconnected. Reopen the screen to reconnect."];
}

- (NSRect)screenRect {
    if (!bitmap) return NSZeroRect;
    NSRect bounds = [self bounds];
    CGFloat w = [bitmap pixelsWide], h = [bitmap pixelsHigh];
    CGFloat scale = MIN(NSWidth(bounds) / w, NSHeight(bounds) / h);
    w = round(w * scale);
    h = round(h * scale);
    return NSMakeRect(floor(NSMidX(bounds) - w / 2), floor(NSMidY(bounds) - h / 2), w, h);
}

- (void)acceptFrame:(VMGuestLink *)source {
    if (source != link) return;
    int w = source->width, h = source->height;
    BOOL first = !bitmap;
    BOOL resize = first || [bitmap pixelsWide] != w || [bitmap pixelsHigh] != h;
    NSRect change = source->dirty;
    if (resize) {
        [bitmap release];
        bitmap = [[NSBitmapImageRep alloc] initWithBitmapDataPlanes:NULL
            pixelsWide:w pixelsHigh:h bitsPerSample:8 samplesPerPixel:4 hasAlpha:YES
            isPlanar:NO colorSpaceName:NSDeviceRGBColorSpace bytesPerRow:w * 4 bitsPerPixel:32];
        change = NSMakeRect(0, 0, w, h);
    }
    uint32_t *dest = (uint32_t *)[bitmap bitmapData];
    if (!dest) { [self lostConnection:source]; return; }
    int x = NSMinX(change);
    for (int y = NSMinY(change); y < NSMaxY(change); y++) {
        int i = y * w + x;
        memcpy(dest + i, source->pixels + i, NSWidth(change) * 4);
    }
    if (resize) [self setNeedsDisplay:YES];
    else {
        NSRect rect = [self screenRect];
        CGFloat sx = NSWidth(rect) / w, sy = NSHeight(rect) / h;
        NSRect target = NSMakeRect(NSMinX(rect) + x * sx, NSMaxY(rect) - NSMaxY(change) * sy,
                                    NSWidth(change) * sx, NSHeight(change) * sy);
        [self setNeedsDisplayInRect:NSIntegralRect(NSInsetRect(target, -1, -1))];
    }
    if (first) [delegate display:self status:nil];
}

- (void)drawRect:(NSRect)dirty {
    [[NSColor blackColor] setFill];
    NSRectFill(dirty);
    NSRect rect = [self screenRect];
    if (!NSIsEmptyRect(rect)) [bitmap drawInRect:rect];
}

- (void)key:(uint8_t)code down:(BOOL)down {
    if (!code || !bitmap || (inputDisabled && down) || held[code] == down) return;
    held[code] = down;
    uint8_t message[] = { 255, 0, 0, down, 0, 0, 0, 0, 0, 0, 0, code };
    sendBytes(link->fd, message, sizeof message);
}

- (void)syncModifiers:(NSUInteger)flags {
    // A modifier can already be down when a click enters the guest.
    // Never add its left counterpart when the right one was delivered.
    if (!held[KEY_RIGHTSHIFT]) [self key:KEY_LEFTSHIFT down:(flags & NSShiftKeyMask) != 0];
    if (!held[guestKey(KEY_RIGHTCTRL)])
        [self key:KEY_LEFTCTRL down:(flags & (NSCommandKeyMask | NSControlKeyMask)) != 0];
    if (!held[guestKey(KEY_RIGHTALT)]) [self key:KEY_LEFTALT down:(flags & NSAlternateKeyMask) != 0];
}

- (BOOL)handleKeyEvent:(NSEvent *)event {
    NSEventType type = [event type];
    if (![self acceptsFirstResponder] || [[self window] firstResponder] != self ||
        (type != NSKeyDown && type != NSKeyUp && type != NSFlagsChanged)) return NO;
    if (type == NSFlagsChanged) {
        [self syncModifiers:[event modifierFlags]];
        return YES;
    }
    if ([event isARepeat]) return YES;
    unsigned code = [event keyCode] - 8;
    // Wayland reports an individual modifier before the aggregate changes.
    if (code != KEY_LEFTSHIFT && code != KEY_RIGHTSHIFT && code != KEY_LEFTCTRL &&
        code != KEY_RIGHTCTRL && code != KEY_LEFTALT && code != KEY_RIGHTALT)
        [self syncModifiers:[event modifierFlags]];
    [self key:guestKey(code) down:type == NSKeyDown];
    return YES;
}

- (void)sendPointer:(uint8_t)mask {
    if (!bitmap) return;
    uint8_t message[] = { 5, mask, pointerX >> 8, pointerX, pointerY >> 8, pointerY };
    sendBytes(link->fd, message, sizeof message);
}

- (void)clearInput {
    for (int i = 1; i < 256; i++) if (held[i]) [self key:i down:NO];
    if (buttons) [self sendPointer:0];
    buttons = 0;
    wheel = 0;
}

- (BOOL)resignFirstResponder {
    [self clearInput];
    // GNUstep updates firstResponder just after this callback returns.
    [self performSelector:@selector(reportFocus) withObject:nil afterDelay:0];
    return YES;
}

- (void)releaseInput {
    [self clearInput];
    if ([[self window] firstResponder] == self) [[self window] makeFirstResponder:nil];
}

- (void)sendCtrlAltDelete {
    [self clearInput];
    [self key:KEY_LEFTCTRL down:YES];
    [self key:KEY_LEFTALT down:YES];
    [self key:guestKey(KEY_DELETE) down:YES];
    [self key:guestKey(KEY_DELETE) down:NO];
    [self key:KEY_LEFTALT down:NO];
    [self key:KEY_LEFTCTRL down:NO];
}

- (void)sendEscape {
    [self clearInput];
    [self key:KEY_ESC down:YES];
    [self key:KEY_ESC down:NO];
}

- (void)sendF11 {
    [self clearInput];
    [self key:KEY_F11 down:YES];
    [self key:KEY_F11 down:NO];
}

- (void)pointerEvent:(NSEvent *)event press:(uint8_t)press release:(uint8_t)release {
    if (![self acceptsFirstResponder]) return;
    NSPoint p = [self convertPoint:[event locationInWindow] fromView:nil];
    NSRect rect = [self screenRect];
    if (NSIsEmptyRect(rect)) return;
    if (!buttons && !NSPointInRect(p, rect)) {
        if (press) [self releaseInput];
        return;
    }
    NSWindow *window = [self window];
    if (press && [window firstResponder] != self) [window makeFirstResponder:self];
    if ([window firstResponder] != self) return;
    int w = [bitmap pixelsWide], h = [bitmap pixelsHigh];
    pointerX = MIN(w - 1, MAX(0, (int)((p.x - NSMinX(rect)) * w / NSWidth(rect))));
    pointerY = MIN(h - 1, MAX(0, (int)((NSMaxY(rect) - p.y) * h / NSHeight(rect))));
    [self syncModifiers:[event modifierFlags]];
    buttons = (buttons | press) & ~release;
    if ([event type] == NSScrollWheel) {
        wheel += MAX(-12, MIN(12, [event deltaY]));
        while (fabs(wheel) >= 1) {
            [self sendPointer:buttons | (wheel > 0 ? 8 : 16)];
            [self sendPointer:buttons];
            wheel += wheel > 0 ? -1 : 1;
        }
    } else [self sendPointer:buttons];
}

- (void)mouseMoved:(NSEvent *)e { [self pointerEvent:e press:0 release:0]; }
- (void)mouseDragged:(NSEvent *)e { [self mouseMoved:e]; }
- (void)rightMouseDragged:(NSEvent *)e { [self mouseMoved:e]; }
- (void)otherMouseDragged:(NSEvent *)e { [self mouseMoved:e]; }
- (void)mouseDown:(NSEvent *)e { [self pointerEvent:e press:1 release:0]; }
- (void)mouseUp:(NSEvent *)e { [self pointerEvent:e press:0 release:1]; }
- (void)rightMouseDown:(NSEvent *)e { [self pointerEvent:e press:4 release:0]; }
- (void)rightMouseUp:(NSEvent *)e { [self pointerEvent:e press:0 release:4]; }
- (void)otherMouseDown:(NSEvent *)e { [self pointerEvent:e press:2 release:0]; }
- (void)otherMouseUp:(NSEvent *)e { [self pointerEvent:e press:0 release:2]; }
- (void)scrollWheel:(NSEvent *)e { [self mouseMoved:e]; }
@end
