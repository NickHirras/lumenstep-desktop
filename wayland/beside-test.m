// SPDX-License-Identifier: GPL-2.0-or-later
#import <AppKit/AppKit.h>
#import "LumenBeside.inc"

static NSWindow *document(NSString *title, int minimum, NSColor *color)
{
    NSWindow *window = [[NSWindow alloc] initWithContentRect:NSMakeRect(0, 0, 800, 440)
        styleMask:NSTitledWindowMask | NSResizableWindowMask
        backing:NSBackingStoreBuffered defer:NO];
    [window setMinSize:NSMakeSize(minimum, 240)];
    [window setTitle:title];
    [window setBackgroundColor:color];
    [window makeKeyAndOrderFront:nil];
    return window;
}

@interface Probe : NSObject {
    NSWindow *source, *neighbor;
}
@end

@implementation Probe
- (void)applicationDidFinishLaunching:(NSNotification *)note
{
    if (getenv("TILED")) neighbor = document(@"Neighbor", 320, [NSColor grayColor]);
    source = document(getenv("MAXIMIZED") ? @"Maximized" : @"Source", atoi(getenv("SOURCE_MIN")), [NSColor lightGrayColor]);
    [self performSelector:@selector(compare) withObject:nil afterDelay:0.3];
}

- (void)compare
{
    if (getenv("MAXIMIZED") && NSWidth([source frame]) != 1400) exit(3);
    if (neighbor && NSWidth([neighbor frame]) != 700) exit(4);
    int minimum = atoi(getenv("TARGET_MIN"));
    if (LMCanOpenBeside(source, NSMakeSize(320, 1000)) ||
        LMCanOpenBeside(source, NSMakeSize(1500, 240)) ||
        LMPlaceBeside(source, source, NO)) exit(2);
    BOOL available = LMCanOpenBeside(source, NSMakeSize(minimum, 240));
    BOOL placed = NO;
    if (available) {
        NSWindow *target = document(@"Target", getenv("GROW") ? 1200 : minimum, [NSColor whiteColor]);
        placed = LMPlaceBeside(source, target, getenv("RTL") != NULL);
        if (!placed) [target orderOut:nil];
    }
    if (neighbor && NSWidth([neighbor frame]) != 700) exit(5);
    printf("%d %d\n", available, placed);
    fflush(stdout);
    [NSApp performSelector:@selector(terminate:) withObject:nil afterDelay:1];
}
@end

int main(void)
{
    NSAutoreleasePool *pool = [NSAutoreleasePool new];
    NSApplication *app = [NSApplication sharedApplication];
    [app setDelegate:[Probe new]];
    [app run];
    [pool drain];
    return 0;
}
