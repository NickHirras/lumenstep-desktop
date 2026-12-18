// SPDX-License-Identifier: GPL-2.0-or-later
// A window that reports the scroll events AppKit delivers from a real compositor.
#import <AppKit/AppKit.h>

@interface NSEvent (LumenScroll)
- (BOOL)lumenIsMouseWheel;
- (NSUInteger)lumenScrollSource;
- (double)lumenDetentsY;
@end

@interface Probe : NSView
@end

@implementation Probe
- (void)scrollWheel:(NSEvent *)event {
    printf("scroll dx=%g dy=%g wheel=%d source=%lu detents=%g\n", [event deltaX], [event deltaY],
           [event lumenIsMouseWheel], (unsigned long)[event lumenScrollSource], [event lumenDetentsY]);
    fflush(stdout);
}
@end

@interface Launch : NSObject
@end

@implementation Launch
- (void)applicationDidFinishLaunching:(NSNotification *)note {
    puts("ready");
    fflush(stdout);
}
@end

int main(void) {
    NSAutoreleasePool *pool = [NSAutoreleasePool new];
    NSApplication *app = [NSApplication sharedApplication];
    [app setDelegate:[Launch new]];
    NSWindow *window = [[NSWindow alloc] initWithContentRect:NSMakeRect(0, 0, 1200, 700)
                                                   styleMask:NSTitledWindowMask backing:NSBackingStoreBuffered defer:NO];
    [window setContentView:[[[Probe alloc] initWithFrame:NSMakeRect(0, 0, 1200, 700)] autorelease]];
    [window makeKeyAndOrderFront:nil];
    [app run];
    [pool drain];
    return 0;
}
