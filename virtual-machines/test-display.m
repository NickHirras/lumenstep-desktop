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
    assert(total == n);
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
    uint8_t handshake[12+1+1+20+20+10+10];
    readMessage(fd, handshake, sizeof handshake);
    assert(handshake[13] == 1 && [screen isConnected] && observer->frames == 1 && !observer->failures);
    assert([window makeFirstResponder:screen] && observer->focused);
    [screen display];
    [screen lockFocus];
    NSBitmapImageRep *shot = [[NSBitmapImageRep alloc] initWithFocusedViewRect:bounds];
    [screen unlockFocus];
    NSUInteger pixel[4];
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
    uint8_t request[10];
    readMessage(fd, request, sizeof request);
    assert(request[0] == 3 && request[1] == 0 && request[7] == 2 && request[9] == 4);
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
    [screen setDelegate:nil];
    [observer release];
    [screen release];
    [window close];
    close(fd);
    close(server);
    unlink(address.sun_path);
    rmdir(scratch);
    [pool drain];
    puts("Virtual Machines display passed");
    return 0;
}
