// SPDX-License-Identifier: LGPL-2.1-or-later
#import <LumenStep/LumenSegments.inc>
#include <assert.h>
@interface Target : NSObject { @public int commits; }
@end
@implementation Target
- (void)select:(id)sender { commits++; }
@end
int main(void) {
    NSAutoreleasePool *pool = [NSAutoreleasePool new];
    [NSApplication sharedApplication];
    Target *target = [Target new];
    NSWindow *window = [[NSWindow alloc] initWithContentRect:NSMakeRect(0,0,320,64)
        styleMask:NSTitledWindowMask backing:NSBackingStoreBuffered defer:NO];
    LMSegments *group = [[LMSegments alloc] initWithFrame:NSMakeRect(0,0,300,40)
        labels:[NSArray arrayWithObjects:@"Day",@"Week",@"Month",nil] target:target action:@selector(select:)];
    [[window contentView] addSubview:group];
    [window makeFirstResponder:[group selectedButton]];
    [group setSelectedIndex:2];
    assert(!target->commits && [window firstResponder]==[group buttonAtIndex:2]);
    NSString *key = [NSString stringWithFormat:@"%C",(unichar)NSRightArrowFunctionKey];
    [[group selectedButton] keyDown:[NSEvent keyEventWithType:NSKeyDown location:NSZeroPoint modifierFlags:0
        timestamp:0 windowNumber:[window windowNumber] context:nil characters:key charactersIgnoringModifiers:key
        isARepeat:NO keyCode:0]];
    assert(target->commits==1 && [group selectedIndex]==0);
    LMSegmentButton *item = (LMSegmentButton *)[group buttonAtIndex:1];
    [item accessibilityPerformPress];
    [item accessibilityPerformPress];
    assert(target->commits==2 && [item accessibilitySelected] && [window firstResponder]==item);
    [group setFrameSize:NSMakeSize(319,40)];
    assert(NSMaxX([[group buttonAtIndex:2] frame])==319);

    // Animated LMBarButton symbols: stateful popup-open springs, momentary pulses, and LMReducedMotion 0 ms settle.
    LMPalette pal = LMPaletteCurrent();
    LMBarButton *sliders = [[LMBarButton alloc] initWithFrame:NSMakeRect(0,0,32,32)];
    [sliders setIcon:LMIconSliders];
    [sliders setOutlined:YES];
    [sliders configure:@"Page Controls" label:@"" selected:NO palette:pal];
    [[window contentView] addSubview:sliders];
    [sliders display];
    assert(fabs([sliders symbolProgress]) < 1e-6);
    [sliders lumenMenuSetOpen:YES];
    assert([sliders isMenuOpen]);
    [sliders display];
    assert([sliders symbolProgress] >= 0.0 && [sliders symbolProgress] < 1.0);
    [sliders lumenMenuSetOpen:NO];
    assert(![sliders isMenuOpen]);

    LMBarButton *more = [[LMBarButton alloc] initWithFrame:NSMakeRect(36,0,32,32)];
    [more setIcon:LMIconEllipsis];
    [more configure:@"More" label:@"" selected:NO palette:pal];
    [[window contentView] addSubview:more];
    [more display];
    // Regression: a press tracked in NSEventTrackingRunLoopMode that opens a
    // menu on mouseUp and returns immediately to NSDefaultRunLoopMode (before
    // the frame LMRequestFrame has pending there, with zero subsequent mouse
    // motion) must still advance its symbol spring in NSDefaultRunLoopMode.
    [window orderFront:nil];
    NSDate *warm = [NSDate dateWithTimeIntervalSinceNow:0.04];
    while ([warm timeIntervalSinceNow] > 0)
        [NSApp nextEventMatchingMask:NSAnyEventMask untilDate:warm inMode:NSDefaultRunLoopMode dequeue:YES];
    [more acknowledgePress];
    NSTimer *trackingPaint = [NSTimer timerWithTimeInterval:0 target:more
        selector:@selector(display) userInfo:nil repeats:NO];
    [[NSRunLoop currentRunLoop] addTimer:trackingPaint forMode:NSEventTrackingRunLoopMode];
    [[NSRunLoop currentRunLoop] runMode:NSEventTrackingRunLoopMode
                             beforeDate:[NSDate dateWithTimeIntervalSinceNow:0.005]];
    [more lumenMenuSetOpen:YES];
    [window displayIfNeeded];
    assert([more symbolProgress] < 0.2);
    NSDate *deadline = [NSDate dateWithTimeIntervalSinceNow:0.22];
    while ([deadline timeIntervalSinceNow] > 0)
        [NSApp nextEventMatchingMask:NSAnyEventMask untilDate:deadline inMode:NSDefaultRunLoopMode dequeue:YES];
    assert([more symbolProgress] > 0.9);

    LMBarButton *copyBtn = [[LMBarButton alloc] initWithFrame:NSMakeRect(72,0,32,32)];
    [copyBtn setIcon:LMIconCopy];
    [copyBtn configure:@"Copy" label:@"" selected:NO palette:pal];
    [[window contentView] addSubview:copyBtn];
    [copyBtn display];
    [copyBtn pulseSymbol];
    [copyBtn display];

    LMBarButton *reloadBtn = [[LMBarButton alloc] initWithFrame:NSMakeRect(108,0,32,32)];
    [reloadBtn setIcon:LMIconRefresh];
    [reloadBtn configure:@"Reload" label:@"" selected:NO palette:pal];
    [[window contentView] addSubview:reloadBtn];
    [reloadBtn display];
    [reloadBtn acknowledgePress];
    assert([reloadBtn symbolPulseProgress] > 0.0);

    [[NSUserDefaults standardUserDefaults] setBool:YES forKey:@"LumenReducedMotion"];
    [sliders lumenMenuSetOpen:YES];
    [sliders display];
    assert(fabs([sliders symbolProgress] - 1.0) < 1e-6);
    [sliders lumenMenuSetOpen:NO];
    [sliders display];
    assert(fabs([sliders symbolProgress]) < 1e-6);
    [copyBtn pulseSymbol];
    assert(fabs([copyBtn symbolPulseProgress] - 1.0) < 1e-6);
    [[NSUserDefaults standardUserDefaults] removeObjectForKey:@"LumenReducedMotion"];

    [sliders release]; [more release]; [copyBtn release]; [reloadBtn release];
    [group release]; [target release]; [window close]; [pool drain];
    return 0;
}
