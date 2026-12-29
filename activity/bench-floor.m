// SPDX-License-Identifier: GPL-2.0-or-later
// A window with the kit's header and nothing in it, started as Activity
// Monitor is. activity/bench measures it beside the monitor: no app that
// wears the theme can cost less, so what the monitor costs above this is its
// own. It also stands in front of the monitor to cover it.
#import "../kit/LumenKit.h"
#import "../kit/LumenUtility.inc"

@interface LAFloor : NSView
@end
@implementation LAFloor
- (BOOL)isFlipped { return YES; }
- (BOOL)isOpaque { return YES; }
- (void)drawRect:(NSRect)dirty {
    [LMRawColor(LMPaletteCurrent().canvas) setFill];
    NSRectFill(dirty);
}
@end

@interface LAFloorDelegate : NSObject
@end
@implementation LAFloorDelegate
- (void)applicationDidFinishLaunching:(NSNotification *)note {
    [[LMLifetime shared] handleTerminationOnMainThread];
    NSRect bounds = NSMakeRect(0,0,1180,740);
    LMUtilityWindow *window = [[LMUtilityWindow alloc] initWithContentRect:bounds styleMask:NSTitledWindowMask |
        NSClosableWindowMask | NSMiniaturizableWindowMask | NSResizableWindowMask
        backing:NSBackingStoreBuffered defer:NO];
    [window setTitle:@"Empty Window"];
    LAFloor *view = [[[LAFloor alloc] initWithFrame:bounds] autorelease];
    [view setAutoresizingMask:NSViewWidthSizable | NSViewHeightSizable];
    [window setContentView:view];
    [LMHeaderClass() attachTo:view title:@"Empty Window"];
    [window makeKeyAndOrderFront:nil];
}
@end

int main(void) {
    NSAutoreleasePool *pool = [NSAutoreleasePool new];
    setenv("LUMEN_APP_ID","org.lumenstep.activity.floor",0);
    [[NSUserDefaults standardUserDefaults] registerDefaults:
        [NSDictionary dictionaryWithObject:@"YES" forKey:@"GSSuppressAppIcon"]];
    [NSApplication sharedApplication];
    [NSApp setDelegate:[LAFloorDelegate new]];
    [NSApp run];
    [pool drain];
    return 0;
}
