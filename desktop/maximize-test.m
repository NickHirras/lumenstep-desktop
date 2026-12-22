// SPDX-License-Identifier: GPL-2.0-or-later
// Clicks the real header in a live compositor, at the scale the script sets.
#import "LumenKit.h"
#import "LumenUtility.inc"

@interface Surface : NSView
@end
@implementation Surface
- (BOOL)isFlipped { return YES; }
@end

@interface Probe : NSObject {
    LMWindow *window;
    NSButton *size;
    NSSize normal, full;
    int step;
}
@end

@implementation Probe
- (void)check:(BOOL)maximized size:(NSSize)expected {
    NSString *title = maximized ? @"Restore" : @"Maximize";
    NSDictionary *saved = [window utilityGeometry];
    NSSize now = [window frame].size;
    printf("step %d: %s, %.0fx%.0f, saved %s\n", step, [[size title] UTF8String], now.width, now.height,
        [[[saved description] stringByReplacingOccurrencesOfString:@"\n" withString:@""] UTF8String]);
    fflush(stdout);
    if (![[size title] isEqual:title] || ![[size toolTip] isEqual:title]) exit(2);
    if ([[saved objectForKey:@"maximized"] boolValue] != maximized) exit(3);
    if (expected.width && !NSEqualSizes(now, expected)) exit(4);
    if (maximized && step == 1 && [[saved objectForKey:@"width"] doubleValue] != normal.width) exit(5);
}
- (void)advance {
    switch (step) {
        case 0:
            normal = [window frame].size;
            [self check:NO size:NSZeroSize];
            [size performClick:nil];
            break;
        case 1:
            [self check:YES size:NSZeroSize];
            full = [window frame].size;
            if (full.width <= normal.width || full.height <= normal.height) exit(6);
            system("grim /out/maximized-$SCALE.png");
            [size performClick:nil];
            break;
        case 2:
            [self check:NO size:normal];
            system("grim /out/restored-$SCALE.png");
            // Fill the work area without maximizing. The next change has no resize.
            [window setFrame:NSMakeRect(0, 0, full.width, full.height) display:YES];
            break;
        case 3:
            [self check:NO size:full];
            [size performClick:nil];
            break;
        case 4:
            [self check:YES size:full];
            [size performClick:nil];
            break;
        case 5:
            [self check:NO size:full];
            exit(0);
    }
    step++;
    [self performSelector:_cmd withObject:nil afterDelay:.8];
}
- (void)applicationDidFinishLaunching:(NSNotification *)note {
    window = [[LMWindow alloc] initWithContentRect:NSMakeRect(0, 0, 640, 400)
        styleMask:NSTitledWindowMask|NSClosableWindowMask|NSMiniaturizableWindowMask|NSResizableWindowMask
        backing:NSBackingStoreBuffered defer:NO];
    Surface *view = [[[Surface alloc] initWithFrame:NSMakeRect(0, 0, 640, 400)] autorelease];
    [window setContentView:view];
    [window setTitle:@"Maximize probe"];
    [window restoreUtilityGeometry:nil];
    [LMHeaderClass() attachTo:view title:@"Probe"];
    for (NSView *part in [[[view subviews] objectAtIndex:0] subviews])
        if ([part isKindOfClass:[NSButton class]] && [[(NSButton *)part title] isEqual:@"Maximize"])
            size = (NSButton *)part;
    if (!size) exit(7);
    [window makeKeyAndOrderFront:nil];
    [self performSelector:@selector(advance) withObject:nil afterDelay:1];
}
@end

int main(void) {
    NSAutoreleasePool *pool = [NSAutoreleasePool new];
    [[NSApplication sharedApplication] setDelegate:[Probe new]];
    [NSApp run];
    [pool drain];
    return 0;
}
