// SPDX-License-Identifier: GPL-2.0-or-later
// Run on a disposable display. No guest or installed session is required.
#import "VMDisplay.h"
#import <LumenStep/LumenForm.inc>
#include <assert.h>
#include <poll.h>
#include <sys/socket.h>
#include <sys/un.h>
#include <unistd.h>

@interface VMTestObserver : NSObject <VMDisplayDelegate> {
@public
    BOOL focused;
    int frames, failures;
}
@end
@implementation VMTestObserver
- (void)reviewDone:(LMReview *)sheet { assert(![sheet confirmed]); }
- (void)displayFocusChanged:(VMDisplay *)view { focused = [[view window] firstResponder] == view; }
- (void)display:(VMDisplay *)view status:(NSString *)message {
    if (!message) frames++;
    else if (![message isEqual:@"Connecting…"]) failures++;
}
@end

static void pump(void) {
    [[NSRunLoop currentRunLoop] runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.01]];
}

static void readMessage(int fd, uint8_t *bytes, size_t n) {
    size_t total = 0;
    for (int i = 0; i < 200 && total < n; i++) {
        struct pollfd input = { .fd = fd, .events = POLLIN };
        if (poll(&input, 1, 0) != 1) { pump(); continue; }
        ssize_t result = read(fd, bytes + total, n - total);
        assert(result > 0);
        total += result;
    }
    if (total != n) fprintf(stderr, "Expected %zu RFB bytes, received %zu\n", n, total);
    assert(total == n);
}

static void checkQuiet(int fd, int ticks) {
    struct pollfd input = { .fd = fd, .events = POLLIN };
    for (int i = 0; i < ticks; i++) {
        pump();
        assert(poll(&input, 1, 0) == 0);
    }
}

static void checkKey(int fd, int code, BOOL down) {
    uint8_t bytes[12];
    readMessage(fd, bytes, sizeof bytes);
    assert(bytes[0] == 255 && bytes[3] == down && bytes[11] == code);
}

static void checkPointer(int fd, int buttons, int x, int y) {
    uint8_t bytes[6];
    readMessage(fd, bytes, sizeof bytes);
    assert(bytes[0] == 5 && bytes[1] == buttons && bytes[2] == 0 && bytes[3] == x &&
           bytes[4] == 0 && bytes[5] == y);
}

static int attach(VMDisplay *screen, int server, NSString *path) {
    [screen connectToSocket:path];
    struct pollfd incoming = { .fd = server, .events = POLLIN };
    assert(poll(&incoming, 1, 2000) == 1);
    int peer = accept(server, NULL, NULL);
    assert(peer >= 0);
    return peer;
}

static void sendFirstFrame(int fd) {
    static const uint8_t welcome[] = {
        'R','F','B',' ','0','0','3','.','0','0','8','\n', 1,1, 0,0,0,0,
        0,4,0,2, 32,24,0,1, 0,255,0,255,0,255,16,8,0,0,0,0, 0,0,0,0,
        0,0,0,3, 0,0,0,0,0,4,0,2,255,255,254,254, // QEMU physical keys
        0,0,0,0,0,1,0,2,255,255,255,17, // Rich cursor with a padded one-bit mask
        0,0,0,0,255,255,255,0,128,128,
        0,0,0,0,0,4,0,2,0,0,0,0, // Four by two, red above blue
        255,0,0,0,255,0,0,0,255,0,0,0,255,0,0,0,
        0,0,255,0,0,0,255,0,0,0,255,0,0,0,255,0
    };
    assert(write(fd, welcome, sizeof welcome) == sizeof welcome);
    uint8_t handshake[12+1+1+20+28+10];
    readMessage(fd, handshake, sizeof handshake);
    assert(handshake[13] == 1 && handshake[37] == 6);
    static const uint8_t extensions[] = { 255,255,254,204, 255,255,254,253 };
    assert(!memcmp(handshake + 54, extensions, sizeof extensions));
}

static void checkUpdateRequest(int fd, BOOL incremental, int w, int h) {
    uint8_t bytes[10], expected[] = { 3,incremental,0,0,0,0,w >> 8,w,h >> 8,h };
    readMessage(fd, bytes, sizeof bytes);
    assert(!memcmp(bytes, expected, sizeof bytes));
}

static void sendExtendedSize(int fd, int reason, int result, int w, int h) {
    uint8_t change[] = {
        0,0,0,1, 0,reason,0,result,w >> 8,w,h >> 8,h,255,255,254,204,
        1,0,0,0, 0,0,0,0,0,0,0,0,w >> 8,w,h >> 8,h,0,0,0,0
    };
    assert(write(fd, change, sizeof change) == sizeof change);
}

static void checkResizeRequest(int fd, int w, int h) {
    uint8_t bytes[24], expected[] = {
        251,0,w >> 8,w,h >> 8,h,1,0,
        0,0,0,0,0,0,0,0,w >> 8,w,h >> 8,h,0,0,0,0
    };
    readMessage(fd, bytes, sizeof bytes);
    assert(!memcmp(bytes, expected, sizeof bytes));
}

static void sendAudioAck(int fd) {
    static const uint8_t ack[] = { 0,0,0,1, 0,0,0,0,0,4,0,2,255,255,254,253 };
    assert(write(fd, ack, sizeof ack) == sizeof ack);
}

static void checkAudioStart(int fd) {
    static const uint8_t start[] = { 255,1,0,2,3,2,0,0,187,128, 255,1,0,0 };
    uint8_t bytes[sizeof start];
    readMessage(fd, bytes, sizeof bytes);
    assert(!memcmp(bytes, start, sizeof bytes));
}

static void testExtensions(VMDisplay *screen, int server, NSString *path) {
    int fd = attach(screen, server, path);
    sendFirstFrame(fd);
    checkUpdateRequest(fd, YES, 4, 2);

    // Geometry and sound preferences can change before either extension
    // has been acknowledged. No optional messages go to an older server.
    [screen setAutomaticResize:YES];
    [screen setSoundEnabled:YES];
    [screen setFrameSize:NSMakeSize(600, 360)];
    checkQuiet(fd, 25);
    sendAudioAck(fd);
    checkAudioStart(fd);
    sendExtendedSize(fd, 0, 0, 4, 2);
    pump();
    [screen setFrameSize:NSMakeSize(640, 400)];
    [screen setFrameSize:NSMakeSize(760, 500)];
    checkResizeRequest(fd, 760, 500);

    // Keep one request outstanding. QEMU forwarding it does not resize
    // the visible frame. Only a real framebuffer change has that effect.
    [screen setFrameSize:NSMakeSize(810, 530)];
    [screen setFrameSize:NSMakeSize(880, 560)];
    checkQuiet(fd, 25);
    sendExtendedSize(fd, 1, 4, 4, 2);
    checkResizeRequest(fd, 880, 560);
    assert([[screen snapshot] pixelsWide] == 4);
    sendExtendedSize(fd, 1, 3, 4, 2);
    [screen setFrameSize:NSMakeSize(960, 600)];
    checkQuiet(fd, 25);
    assert([screen isConnected]);

    // Audio framing is separate from rectangles and keeps video alive
    // through sound start, mute, pending data and unmute.
    static const uint8_t samples[] = {
        255,1,0,1, 255,1,0,2, 0,0,0,4, 12,0,13,0,
    };
    assert(write(fd, samples, sizeof samples) == sizeof samples);
    [screen setSoundEnabled:NO];
    uint8_t stop[4];
    readMessage(fd, stop, sizeof stop);
    assert(!memcmp(stop, (uint8_t[]){ 255,1,0,1 }, sizeof stop));
    static const uint8_t end[] = { 255,1,0,0 };
    assert(write(fd, samples, sizeof samples) == sizeof samples);
    assert(write(fd, end, sizeof end) == sizeof end);
    [screen setSoundEnabled:YES];
    checkAudioStart(fd);
    sendExtendedSize(fd, 0, 0, 2, 1);
    checkUpdateRequest(fd, NO, 2, 1);
    sendExtendedSize(fd, 0, 0, 2, 1);
    checkQuiet(fd, 6);
    // QEMU pads the final Raw block even after announcing the true width.
    static const uint8_t adopted[16 + 16 * 4] = {
        0,0,0,1, 0,0,0,0,0,16,0,1,0,0,0,0, 0,255,0,0,0,255,0,0
    };
    assert(write(fd, adopted, sizeof adopted) == sizeof adopted);
    checkUpdateRequest(fd, YES, 2, 1);
    NSBitmapImageRep *image = [screen snapshot];
    assert([image pixelsWide] == 2);
    NSUInteger pixel[4];
    [image getPixel:pixel atX:1 y:0];
    assert(!pixel[0] && pixel[1] == 255 && !pixel[2]);
    [screen setAutomaticResize:NO];
    [screen setFrameSize:NSMakeSize(7680, 4320)];
    checkQuiet(fd, 25);
    [screen setAutomaticResize:YES];
    checkResizeRequest(fd, 3840, 2160);

    // A preview is passive even if the same view had both preferences on.
    [screen setPreviewOnly:YES];
    readMessage(fd, stop, sizeof stop);
    assert(!memcmp(stop, (uint8_t[]){ 255,1,0,1 }, sizeof stop));
    int preview = attach(screen, server, path);
    close(fd);
    sendFirstFrame(preview);
    checkQuiet(preview, 30);
    assert([screen isConnected] && ![screen acceptsFirstResponder]);
    checkUpdateRequest(preview, YES, 4, 2);
    sendAudioAck(preview);
    sendExtendedSize(preview, 0, 0, 4, 2);
    [screen sendF11];
    checkQuiet(preview, 25);
    [screen disconnect];
    assert(![screen snapshot]);
    close(preview);
}

static NSEvent *physKey(NSWindow *window, NSEventType t, int code, NSUInteger flags) {
    return [NSEvent keyEventWithType:t location:NSZeroPoint modifierFlags:flags
        timestamp:0 windowNumber:[window windowNumber] context:nil
        characters:@"" charactersIgnoringModifiers:@"" isARepeat:NO keyCode:code+8];
}

int main(void) {
    NSAutoreleasePool *pool = [NSAutoreleasePool new];
    [NSApplication sharedApplication];
    [NSApp finishLaunching];
    char scratch[] = "/tmp/lumen-test-display.XXXXXX";
    assert(mkdtemp(scratch));
    int server = socket(AF_UNIX, SOCK_STREAM, 0);
    struct sockaddr_un address = { .sun_family = AF_UNIX };
    snprintf(address.sun_path, sizeof address.sun_path, "%s/screen", scratch);
    NSString *path = [NSString stringWithUTF8String:address.sun_path];
    assert(!bind(server, (struct sockaddr *)&address, sizeof address) && !listen(server, 2));

    NSRect bounds = NSMakeRect(0, 0, 400, 400);
    NSWindow *window = [[NSWindow alloc] initWithContentRect:bounds styleMask:NSTitledWindowMask
        backing:NSBackingStoreBuffered defer:NO];
    VMDisplay *screen = [[VMDisplay alloc] initWithFrame:bounds];
    VMTestObserver *observer = [VMTestObserver new];
    [screen setDelegate:observer];
    NSView *root = [window contentView];
    [root addSubview:screen];
    [window makeKeyAndOrderFront:nil];

    // Abandon an incomplete handshake. Late resolution must never replace
    // the new screen or post a spurious connection failure.
    int stale = attach(screen, server, path);
    int fd = attach(screen, server, path);
    close(stale);
    sendFirstFrame(fd);
    checkUpdateRequest(fd, YES, 4, 2);
    assert([screen isConnected] && observer->frames == 1 && !observer->failures);
    sendAudioAck(fd);
    sendExtendedSize(fd, 0, 0, 4, 2);
    checkQuiet(fd, 25);
    assert([window makeFirstResponder:screen] && observer->focused);
    [screen display];
    [screen lockFocus];
    NSBitmapImageRep *shot = [[NSBitmapImageRep alloc] initWithFocusedViewRect:bounds];
    [screen unlockFocus];
    NSUInteger pixel[4];
    NSBitmapImageRep *snapshot = [screen snapshot];
    assert([snapshot pixelsWide] == 4 && [snapshot pixelsHigh] == 2);
    [snapshot getPixel:pixel atX:0 y:0]; assert(pixel[0] == 255 && !pixel[2]);
    [snapshot getPixel:pixel atX:0 y:1]; assert(pixel[2] == 255 && !pixel[0]);
    [shot getPixel:pixel atX:200 y:30];  assert(!pixel[0] && !pixel[2]); // letterbox
    [shot getPixel:pixel atX:200 y:150]; assert(pixel[0] > 200 && pixel[2] < 40);
    [shot getPixel:pixel atX:200 y:250]; assert(pixel[2] > 200 && pixel[0] < 40);
    [shot release];

    // AltGr arrives as a standalone physical key, including its release.
    for (int i = 0; i < 2; i++) {
        NSEvent *altGr = [NSEvent keyEventWithType:i ? NSKeyUp : NSKeyDown location:NSZeroPoint
            modifierFlags:0 timestamp:0 windowNumber:[window windowNumber] context:nil
            characters:@"" charactersIgnoringModifiers:@"" isARepeat:NO keyCode:100+8];
        assert([screen handleKeyEvent:altGr]);
        checkKey(fd, 0xb8, !i);
    }
    // Super and Alt+Tab reach the guest directly without releasing input.
    for (int i = 0; i < 2; i++) {
        NSEvent *superKey = [NSEvent keyEventWithType:i ? NSKeyUp : NSKeyDown location:NSZeroPoint
            modifierFlags:0 timestamp:0 windowNumber:[window windowNumber] context:nil
            characters:@"" charactersIgnoringModifiers:@"" isARepeat:NO keyCode:125+8];
        assert([screen handleKeyEvent:superKey]);
        checkKey(fd, 0xdb, !i);
    }
    assert(observer->focused);

    // Left Ctrl+Alt+G and Left Ctrl+Alt+T pass through without releasing input.
    assert([screen handleKeyEvent:physKey(window, NSKeyDown, 29, 0)]); checkKey(fd, 29, YES);
    assert([screen handleKeyEvent:physKey(window, NSKeyDown, 56, NSCommandKeyMask)]); checkKey(fd, 56, YES);
    assert([screen handleKeyEvent:physKey(window, NSKeyDown, 34, NSCommandKeyMask | NSAlternateKeyMask)]); checkKey(fd, 34, YES);
    assert([screen handleKeyEvent:physKey(window, NSKeyUp, 34, NSCommandKeyMask | NSAlternateKeyMask)]); checkKey(fd, 34, NO);
    assert([screen handleKeyEvent:physKey(window, NSKeyUp, 56, NSCommandKeyMask)]); checkKey(fd, 56, NO);
    assert([screen handleKeyEvent:physKey(window, NSKeyUp, 29, 0)]); checkKey(fd, 29, NO);
    pump();
    assert(observer->focused);

    // Left Ctrl + Right Alt (AltGr) never releases input.
    assert([screen handleKeyEvent:physKey(window, NSKeyDown, 29, 0)]); checkKey(fd, 29, YES);
    assert([screen handleKeyEvent:physKey(window, NSKeyDown, 100, NSCommandKeyMask)]); checkKey(fd, 0xb8, YES);
    assert([screen handleKeyEvent:physKey(window, NSKeyUp, 100, NSCommandKeyMask)]); checkKey(fd, 0xb8, NO);
    assert([screen handleKeyEvent:physKey(window, NSKeyUp, 29, 0)]); checkKey(fd, 29, NO);
    pump();
    assert(observer->focused);

    // Left Ctrl+Alt + pointer click passes through without releasing input.
    assert([screen handleKeyEvent:physKey(window, NSKeyDown, 29, 0)]); checkKey(fd, 29, YES);
    assert([screen handleKeyEvent:physKey(window, NSKeyDown, 56, NSCommandKeyMask)]); checkKey(fd, 56, YES);
    [screen mouseDown:[NSEvent mouseEventWithType:NSLeftMouseDown location:NSMakePoint(310, 270)
        modifierFlags:NSCommandKeyMask | NSAlternateKeyMask timestamp:0 windowNumber:[window windowNumber]
        context:nil eventNumber:10 clickCount:1 pressure:1]];
    checkPointer(fd, 1, 3, 0);
    [screen mouseUp:[NSEvent mouseEventWithType:NSLeftMouseUp location:NSMakePoint(310, 270)
        modifierFlags:NSCommandKeyMask | NSAlternateKeyMask timestamp:0 windowNumber:[window windowNumber]
        context:nil eventNumber:11 clickCount:1 pressure:0]];
    checkPointer(fd, 0, 3, 0);
    assert([screen handleKeyEvent:physKey(window, NSKeyUp, 56, NSCommandKeyMask)]); checkKey(fd, 56, NO);
    assert([screen handleKeyEvent:physKey(window, NSKeyUp, 29, 0)]); checkKey(fd, 29, NO);
    pump();
    assert(observer->focused);

    // Tapping Left Ctrl + Left Alt alone releases input on release (either order).
    assert([screen handleKeyEvent:physKey(window, NSKeyDown, 29, 0)]); checkKey(fd, 29, YES);
    assert([screen handleKeyEvent:physKey(window, NSKeyDown, 56, NSCommandKeyMask)]); checkKey(fd, 56, YES);
    assert([screen handleKeyEvent:physKey(window, NSKeyUp, 56, NSCommandKeyMask)]); checkKey(fd, 56, NO);
    assert(observer->focused);
    assert([screen handleKeyEvent:physKey(window, NSKeyUp, 29, 0)]); checkKey(fd, 29, NO);
    pump();
    assert(!observer->focused);

    assert([window makeFirstResponder:screen] && observer->focused);
    assert([screen handleKeyEvent:physKey(window, NSKeyDown, 56, 0)]); checkKey(fd, 56, YES);
    assert([screen handleKeyEvent:physKey(window, NSKeyDown, 29, NSAlternateKeyMask)]); checkKey(fd, 29, YES);
    assert([screen handleKeyEvent:physKey(window, NSKeyUp, 29, NSAlternateKeyMask)]); checkKey(fd, 29, NO);
    assert([screen handleKeyEvent:physKey(window, NSKeyUp, 56, 0)]); checkKey(fd, 56, NO);
    pump();
    assert(!observer->focused);

    assert([window makeFirstResponder:screen] && observer->focused);
    NSEvent *key = [NSEvent keyEventWithType:NSKeyDown location:NSZeroPoint modifierFlags:NSCommandKeyMask
        timestamp:0 windowNumber:[window windowNumber] context:nil characters:@"w"
        charactersIgnoringModifiers:@"w" isARepeat:NO keyCode:17+8];
    assert([screen handleKeyEvent:key]);
    checkKey(fd, 29, YES);
    checkKey(fd, 17, YES);
    [screen mouseDown:[NSEvent mouseEventWithType:NSLeftMouseDown location:NSMakePoint(310, 270)
        modifierFlags:NSCommandKeyMask timestamp:0 windowNumber:[window windowNumber]
        context:nil eventNumber:1 clickCount:1 pressure:1]];
    checkPointer(fd, 1, 3, 0);
    [[NSNotificationCenter defaultCenter] postNotificationName:NSWindowDidResignKeyNotification object:window];
    pump();
    assert(!observer->focused && ![screen handleKeyEvent:key]);
    checkKey(fd, 17, NO);
    checkKey(fd, 29, NO);
    checkPointer(fd, 0, 3, 0);

    [screen sendF11];
    checkKey(fd, 87, YES);
    checkKey(fd, 87, NO);
    [screen sendEscape];
    checkKey(fd, 1, YES);
    checkKey(fd, 1, NO);
    [screen sendCtrlAltDelete];
    checkKey(fd, 29, YES);
    checkKey(fd, 56, YES);
    checkKey(fd, 0xd3, YES);
    checkKey(fd, 0xd3, NO);
    checkKey(fd, 56, NO);
    checkKey(fd, 29, NO);

    // Keep the owner's review above a live framebuffer update.
    LMReview *review = [LMReview presentIn:window header:0 title:@"Force off?"
        explanation:@"Unsaved work will be lost." confirm:@"Force Off"
        target:observer action:@selector(reviewDone:)];
    assert(review);
    [window displayIfNeeded];

    // Switch to portrait and verify that only pixels inside it accept input.
    static const uint8_t resize[] = {
        0,0,0,2, 0,0,0,0,0,2,0,4,255,255,255,33,
        0,0,0,0,0,2,0,4,0,0,0,0,
        0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0
    };
    assert(write(fd, resize, sizeof resize) == sizeof resize);
    checkUpdateRequest(fd, NO, 2, 4);
    [snapshot getPixel:pixel atX:3 y:0]; assert(pixel[0] == 255 && !pixel[2]);
    [window displayIfNeeded];
    [root lockFocus];
    shot = [[NSBitmapImageRep alloc] initWithFocusedViewRect:bounds];
    [root unlockFocus];
    [shot getPixel:pixel atX:200 y:30]; // Sheet over an all-black guest
    assert(pixel[0] || pixel[1] || pixel[2]);
    [shot release];
    assert([LMReview cancelActiveIn:window]);
    [screen mouseDown:[NSEvent mouseEventWithType:NSLeftMouseDown location:NSMakePoint(50, 200)
        modifierFlags:0 timestamp:0 windowNumber:[window windowNumber] context:nil eventNumber:2 clickCount:1 pressure:1]];
    assert(!observer->focused);
    [screen rightMouseDown:[NSEvent mouseEventWithType:NSRightMouseDown location:NSMakePoint(230, 60)
        modifierFlags:0 timestamp:0 windowNumber:[window windowNumber] context:nil eventNumber:3 clickCount:1 pressure:1]];
    assert(observer->focused);
    checkPointer(fd, 4, 1, 3);
    [screen scrollWheel:[NSEvent mouseEventWithType:NSScrollWheel location:NSMakePoint(230, 60)
        modifierFlags:0 timestamp:0 windowNumber:[window windowNumber] context:nil eventNumber:4
        clickCount:0 pressure:0 buttonNumber:0 deltaX:0 deltaY:-1 deltaZ:0]];
    checkPointer(fd, 4 | 16, 1, 3);
    checkPointer(fd, 4, 1, 3);
    [screen setInputEnabled:NO];
    checkPointer(fd, 0, 1, 3);
    assert(![screen acceptsFirstResponder] && ![screen handleKeyEvent:key]);
    [screen setInputEnabled:YES];
    assert([screen acceptsFirstResponder]);

    // A rectangle extending past the edge must fail before reading pixels.
    static const uint8_t invalid[] = { 0,0,0,1, 0,1,0,0,0,2,0,4,0,0,0,0 };
    assert(write(fd, invalid, sizeof invalid) == sizeof invalid);
    for (int i = 0; i < 200 && [screen isConnected]; i++) pump();
    assert(![screen isConnected] && observer->failures == 1);
    close(fd);
    testExtensions(screen, server, path);
    assert(observer->failures == 1);
    [screen setDelegate:nil];
    [observer release];
    [screen release];
    [window close];
    close(server);
    unlink(address.sun_path);
    rmdir(scratch);
    [pool drain];
    puts("Virtual Machines display passed");
    return 0;
}
