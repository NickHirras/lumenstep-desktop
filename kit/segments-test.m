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
    assert([group equalWidths]);

    // Proportional widths allocate intrinsic label + icon slots without starving long titles.
    LMSegments *devices = [[LMSegments alloc] initWithFrame:NSMakeRect(0,0,620,38)
        labels:[NSArray arrayWithObjects:@"Keyboard",@"Mouse",@"Touchpad",@"Pointing Stick",@"Dictation",nil]
        target:target action:@selector(select:)];
    [devices setSymbolSize:LMSizeIcon aboveTitle:NO];
    CGFloat equalMin = [devices minimumSingleLineWidth];
    [devices setEqualWidths:NO];
    assert(![devices equalWidths]);
    CGFloat propMin = [devices minimumSingleLineWidth];
    [devices setSegmentPadding:LMSpace2];
    assert([devices minimumSingleLineWidth] < propMin);
    [devices setSegmentPadding:LMSpace3];
    assert([devices minimumSingleLineWidth] == propMin);
    assert(propMin > 0 && propMin < equalMin);
    assert(NSWidth([[devices buttonAtIndex:3] frame]) > NSWidth([[devices buttonAtIndex:1] frame]));
    assert(NSMaxX([[devices buttonAtIndex:4] frame]) == 620);
    CGFloat wBefore = NSWidth([[devices buttonAtIndex:3] frame]);
    [devices setSelectedIndex:3];
    assert(NSWidth([[devices buttonAtIndex:3] frame]) == wBefore);
    [devices setSymbolSize:LMSizeIcon aboveTitle:YES];
    assert([devices minimumSingleLineWidth] < propMin);

    // A choice left out gives its room to the others, which keep their index, and the arrows pass over it.
    [devices setSymbolSize:LMSizeIcon aboveTitle:NO];
    [devices setSelectedIndex:2];
    [devices setSegment:3 hidden:YES];
    assert([devices visibleCount] == 4 && [devices minimumSingleLineWidth] < propMin);
    assert(NSMinX([[devices buttonAtIndex:4] frame]) == NSMaxX([[devices buttonAtIndex:2] frame]));
    assert(NSMaxX([[devices buttonAtIndex:4] frame]) == 620);
    NSString *left = [NSString stringWithFormat:@"%C",(unichar)NSLeftArrowFunctionKey];
    for (NSString *arrow in [NSArray arrayWithObjects:key,left,nil]) {
        [[devices selectedButton] keyDown:[NSEvent keyEventWithType:NSKeyDown location:NSZeroPoint modifierFlags:0
            timestamp:0 windowNumber:[window windowNumber] context:nil characters:arrow charactersIgnoringModifiers:arrow
            isARepeat:NO keyCode:0]];
        assert([devices selectedIndex] == (arrow == key ? 4 : 2));
    }
    [devices setEqualWidths:YES];
    assert(NSWidth([[devices buttonAtIndex:4] frame]) == 155);
    [devices setSegment:3 hidden:NO];
    assert([devices visibleCount] == 5 && NSWidth([[devices buttonAtIndex:3] frame]) == 124);
    [devices release];

    // Page titles remain available to accessibility and tooltips in every layout.
    LMPageTabs *tabs = [[LMPageTabs alloc] initWithTitles:[NSArray arrayWithObjects:@"Pointing Stick",@"Keyboard",@"Touchscreen",nil]
        compactTitles:[NSArray arrayWithObjects:@"Stick",@"Keyboard",@"Touch",nil] target:target action:@selector(select:)];
    [[window contentView] addSubview:tabs];
    [window makeFirstResponder:[tabs selectedButton]];
    [tabs configureForWidth:800 scale:1];
    assert([[[tabs selectedButton] title] isEqual:@"Pointing Stick"]);
    [tabs configureForWidth:220 scale:1];
    assert([[[tabs selectedButton] title] isEqual:@"Stick"]);
    assert([tabs configureForWidth:220 scale:2] == LMSizeTouchTarget);
    assert([tabs isIconOnly] && ![[[tabs selectedButton] title] length]);
    assert([[[tabs selectedButton] toolTip] isEqual:@"Pointing Stick"]);
    [tabs setSelectedIndex:2];
    assert([[tabs selectedTitle] isEqual:@"Touchscreen"] && [window firstResponder]==[tabs selectedButton]);
    [tabs configureForWidth:800 scale:1];
    assert([[[tabs selectedButton] title] isEqual:@"Touchscreen"] && [window firstResponder]==[tabs selectedButton]);
    [tabs release];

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
