// SPDX-License-Identifier: LGPL-2.1-or-later
#import <LumenStep/LumenTabStrip.inc>
#import <LumenStep/LumenUtility.inc>
#include <assert.h>
#include <math.h>

@interface TSWheelEvent : NSEvent {
@public
    BOOL wheel;
    BOOL momentum;
    NSUInteger source;
    double dx, dy;
}
@end

@implementation TSWheelEvent
- (NSEventType)type { return NSScrollWheel; }
- (NSUInteger)modifierFlags { return 0; }
- (NSPoint)locationInWindow { return NSMakePoint(120, 20); }
- (CGFloat)deltaX { return (CGFloat)dx; }
- (CGFloat)deltaY { return (CGFloat)dy; }
- (BOOL)lumenIsMouseWheel { return wheel; }
- (BOOL)lumenIsMomentum { return momentum; }
- (NSUInteger)lumenScrollSource { return source; }
- (double)lumenDetentsX { return wheel ? dx : 0.0; }
- (double)lumenDetentsY { return wheel ? dy : 0.0; }
- (double)lumenSurfaceDeltaX { return wheel ? 0.0 : dx; }
- (double)lumenSurfaceDeltaY { return wheel ? 0.0 : dy; }
@end

static TSWheelEvent *makeScroll(BOOL wheel, double dx, double dy, BOOL momentum) {
    TSWheelEvent *ev = [[[TSWheelEvent alloc] init] autorelease];
    ev->wheel = wheel;
    ev->source = wheel ? 1 : 2;
    ev->dx = dx;
    ev->dy = dy;
    ev->momentum = momentum;
    return ev;
}

@interface TSCloseTarget : NSObject {
@public
    NSInteger clicks;
}
- (void)handleClose:(id)sender;
@end

@implementation TSCloseTarget
- (void)handleClose:(id)sender { (void)sender; clicks++; }
@end

@interface TSMiddleEvent : NSEvent
@end

@implementation TSMiddleEvent
- (NSEventType)type { return NSOtherMouseDown; }
- (NSInteger)buttonNumber { return 2; }
@end

static void pumpMs(int ms) {
    NSDate *until = [NSDate dateWithTimeIntervalSinceNow:ms / 1000.0];
    while ([until timeIntervalSinceNow] > 0) {
        NSAutoreleasePool *p = [[NSAutoreleasePool alloc] init];
        [[NSRunLoop currentRunLoop] runMode:NSDefaultRunLoopMode
                                 beforeDate:[NSDate dateWithTimeIntervalSinceNow:0.01]];
        [p release];
    }
}

int main(void) {
    NSAutoreleasePool *pool = [NSAutoreleasePool new];
    [NSApplication sharedApplication];

    // 1. LMFitTabLabel structured suffix preservation, prose sanitization & composed-character safety
    NSDictionary *attrs = [NSDictionary dictionaryWithObject:LMFont(LMTypeLabelSize, NO)
                                                      forKey:NSFontAttributeName];
    NSString *sample = @"7  nick@z16: ~/Work/terminal";
    NSString *fitted = LMFitTabLabel(sample, 108.0, attrs);
    assert([fitted hasPrefix:@"7"]);
    assert([fitted hasSuffix:@"terminal"]);
    assert([fitted containsString:@"…"]);
    assert([fitted sizeWithAttributes:attrs].width <= 108.5);
    assert([LMFitTabLabel(@"short", 108.0, attrs) isEqual:@"short"]);
    NSString *composed = @"1  e\u0301tude/lumenstep-desktop";
    NSString *fitComposed = LMFitTabLabel(composed, 110.0, attrs);
    assert([fitComposed containsString:@"…"]);
    assert([fitComposed sizeWithAttributes:attrs].width <= 110.5);
    NSString *fit10 = LMFitTabLabel(@"10 bash — /home/nick", 56.0, attrs);
    NSString *fit11 = LMFitTabLabel(@"11 bash — /home/nick", 56.0, attrs);
    assert([fit10 hasPrefix:@"10 "] && [fit11 hasPrefix:@"11 "]);
    assert(![fit10 isEqual:fit11]);
    assert([fit10 sizeWithAttributes:attrs].width <= 56.5);
    assert([fit11 sizeWithAttributes:attrs].width <= 56.5);

    // Terminal remote/container path titles preserve the full host prefix instead of "2 z16… · project"
    NSString *fitRemote = LMFitTabLabel(@"2 z16 · /home/nick/project", 145.0, attrs);
    assert([fitRemote hasPrefix:@"2 z16 · "] && [fitRemote hasSuffix:@"project"]);
    assert([fitRemote containsString:@"…"] && [fitRemote sizeWithAttributes:attrs].width <= 145.5);

    // Pre-truncated scratch prose never double-ellipsizes ("By…o…") and keeps leading words
    NSString *scratch = @"By default Linux doesn't record continuo…";
    NSString *fitScratch = LMFitTabLabel(scratch, 88.0, attrs);
    assert([fitScratch hasPrefix:@"By default"]);
    NSArray *ellParts = [fitScratch componentsSeparatedByString:@"…"];
    assert([ellParts count] <= 2);
    assert(LMTabLabelFitStructured(scratch, 88.0, 112.0, attrs) == nil);

    // Plain words without extensions truncate from the front rather than "Br…ers"
    CGFloat browsersW = [@"Browsers" sizeWithAttributes:attrs].width;
    NSString *fitWord = LMFitTabLabel(@"Browsers", browsersW - 8.0, attrs);
    assert([fitWord hasPrefix:@"Brow"] && [fitWord hasSuffix:@"…"] && ![fitWord hasSuffix:@"ers"]);
    assert(LMTabLabelFitStructured(@"Browsers and collectors", 88.0, 112.0, attrs) == nil);

    // Explicit " · <context>" disambiguators stay preserved with front-heavy stems
    NSString *fitDisambig = LMFitTabLabel(@"Architecture-Overview-2026 · 3", 96.0, attrs);
    assert([fitDisambig hasPrefix:@"Archit"] && [fitDisambig hasSuffix:@" · 3"]);

    // File extensions stay preserved when >= 5 stem chars fit, but fall back cleanly when tiny
    NSString *fitExt = LMFitTabLabel(@"Historical-Logging-Guide.md", 104.0, attrs);
    assert([fitExt hasPrefix:@"Histo"] && [fitExt hasSuffix:@".md"]);
    assert(LMTabLabelFitStructured(@"Trackers.md", 44.0, 44.0, attrs) == nil);
    // Hover-narrowing a filename that fit at rest uses soft-fade instead of reflowing to middle "…"
    CGFloat fullMdW = [@"Recording-Notes.md" sizeWithAttributes:attrs].width;
    assert(LMTabLabelFitStructured(@"Recording-Notes.md", fullMdW - 14.0, fullMdW + 4.0, attrs) == nil);

    // 2. LMTabStripHeaderMinimum hysteresis & LMTabStripMeasure shrinking
    CGFloat minIntegrated = LMTabStripHeaderMinimum(4, 160, 1.0, NO);
    CGFloat minSeparate = LMTabStripHeaderMinimum(4, 160, 1.0, YES);
    assert(minIntegrated == 4 * LMSizeTabHeaderMin + 160);
    assert(minSeparate == minIntegrated + LMSpace2);

    LMTabStripMetrics twoTabs = LMTabStripMeasure(700, 2, 1.0);
    assert(!twoTabs.overflows && twoTabs.tabWidth == LMSizeTabMax);
    assert(fabs(twoTabs.viewportWidth - twoTabs.contentWidth) < 0.5);

    LMTabStripMetrics fourTabs = LMTabStripMeasure(700, 4, 1.0);
    assert(!fourTabs.overflows && fourTabs.tabWidth >= LMSizeTabMin && fourTabs.tabWidth < LMSizeTabMax);

    LMTabStripMetrics twelveTabs = LMTabStripMeasure(700, 12, 1.0);
    assert(twelveTabs.overflows && twelveTabs.tabWidth == LMSizeTabMin);
    assert(fabs(twelveTabs.viewportWidth - 700.0) < 0.5);
    assert(twelveTabs.contentWidth > twelveTabs.viewportWidth);

    LMTabStripMetrics compact = LMTabStripMeasure(80, 4, 2.0);
    assert(compact.overflows && compact.tabWidth == 2 * LMSizeTarget);

    // 3. LMTabScrollView horizontal scrolling, momentum compatibility, fade, reveal & autoscroll
    LMUtilityWindow *win = [[LMUtilityWindow alloc] initWithContentRect:NSMakeRect(0, 0, 320, 80)
        styleMask:NSTitledWindowMask backing:NSBackingStoreBuffered defer:NO];
    [win setReleasedWhenClosed:NO];
    LMTabScrollView *scroll = [[[LMTabScrollView alloc] initWithFrame:NSMakeRect(0, 0, 320, 40)] autorelease];
    [[win contentView] addSubview:scroll];
    assert(![scroll lumenAllowsNavigationSwipeAt:NSZeroPoint]);
    NSView *doc = [scroll documentView];
    [doc setFrame:NSMakeRect(0, 0, 1200, 40)];
    [scroll refreshFadeOverlay];
    [win makeKeyAndOrderFront:nil];

    assert([scroll isOverflowing]);
    assert(![scroll fadeLeadingVisible] && [scroll fadeTrailingVisible]);

    // Vertical mouse wheel routes horizontally
    [scroll scrollWheel:makeScroll(YES, 0.0, -1.0, NO)];
    assert(fabs([scroll scrollOffset] - LMScrollWheelStep) < 1.0);
    assert([scroll fadeLeadingVisible] && [scroll fadeTrailingVisible]);

    // Horizontal wheel routes horizontally with fractional accumulation
    [scroll scrollWheel:makeScroll(YES, -0.5, 0.0, NO)];
    assert(fabs([scroll scrollOffset] - (LMScrollWheelStep * 1.5)) < 1.0);

    // Touchpad delta tracks momentum through non-interactive fade overlay
    [scroll scrollWheel:makeScroll(NO, -40.0, 0.0, NO)];
    assert([win lumenAcceptsScrollMomentum]);
    CGFloat beforeCoast = [scroll scrollOffset];
    [win sendEvent:makeScroll(NO, -16.0, 0.0, YES)];
    assert(fabs([scroll scrollOffset] - (beforeCoast + 16.0)) < 1.0);

    // Legacy NSEvent wheel fallback
    NSEvent *legacy = [NSEvent mouseEventWithType:NSScrollWheel location:NSMakePoint(100, 20)
        modifierFlags:0 timestamp:1 windowNumber:[win windowNumber] context:nil eventNumber:1
        clickCount:1 pressure:1 buttonNumber:0 deltaX:0 deltaY:-1 deltaZ:0];
    CGFloat beforeLegacy = [scroll scrollOffset];
    [scroll scrollWheel:legacy];
    assert(fabs([scroll scrollOffset] - (beforeLegacy + LMScrollWheelStep)) < 1.0);

    // Programmatic spring reveal & cancellation + Reduce Motion 0 ms settle
    [scroll setScrollOffset:0.0 animated:NO];
    [scroll revealRect:NSMakeRect(1080, 0, 120, 40) animated:YES];
    assert([scroll isScrollAnimating]);
    pumpMs(40);
    assert([scroll scrollOffset] > 0.0);
    [scroll scrollWheel:makeScroll(YES, 1.0, 0.0, NO)];
    assert(![scroll isScrollAnimating]);

    [[NSUserDefaults standardUserDefaults] setBool:YES forKey:@"LumenReducedMotion"];
    [scroll revealRect:NSMakeRect(1080, 0, 120, 40) animated:YES];
    assert(![scroll isScrollAnimating] && fabs([scroll scrollOffset] - [scroll maxScrollOffset]) < 1.0);
    assert([scroll fadeLeadingVisible] && ![scroll fadeTrailingVisible]);
    [[NSUserDefaults standardUserDefaults] removeObjectForKey:@"LumenReducedMotion"];

    // Drag edge autoscroll
    [scroll setScrollOffset:200.0 animated:NO];
    CGFloat movedRight = [scroll autoscrollForDragPoint:NSMakePoint(318.0, 20.0) elapsed:0.02];
    assert(movedRight > 0.0 && movedRight <= LMDragEdgeSpeedMax * 0.02 + 0.5);
    CGFloat movedLeft = [scroll autoscrollForDragPoint:NSMakePoint(2.0, 20.0) elapsed:0.02];
    assert(movedLeft < 0.0);
    CGFloat movedCenter = [scroll autoscrollForDragPoint:NSMakePoint(160.0, 20.0) elapsed:0.02];
    assert(movedCenter == 0.0);

    // Clamp scroll offset when document shrinks
    [scroll setScrollOffset:[scroll maxScrollOffset] animated:NO];
    [doc setFrame:NSMakeRect(0, 0, 280, 40)];
    [scroll clampScrollOffset];
    assert([scroll scrollOffset] == 0.0 && ![scroll isOverflowing]);
    assert(![scroll fadeLeadingVisible] && ![scroll fadeTrailingVisible]);

    // RTL initial alignment places rightmost edge in view
    LMTabScrollView *rtlScroll = [[[LMTabScrollView alloc] initWithFrame:NSMakeRect(0, 0, 320, 40)] autorelease];
    [[rtlScroll documentView] setFrame:NSMakeRect(0, 0, 1000, 40)];
    [rtlScroll setRTL:YES];
    [rtlScroll clampScrollOffset];
    assert(fabs([rtlScroll scrollOffset] - [rtlScroll maxScrollOffset]) < 1.0);
    assert(![rtlScroll fadeLeadingVisible] && [rtlScroll fadeTrailingVisible]);

    // 4. LMTabOverflowButton compact vs overflowing badge & tonal/outlined states
    LMTabOverflowButton *overflow = [[[LMTabOverflowButton alloc] initWithFrame:NSMakeRect(0, 0, 32, 32)] autorelease];
    [overflow configureTabCount:4 overflowing:NO active:NO palette:LMPaletteCurrent() textScale:1.0];
    CGFloat compactW = [overflow preferredWidthForScale:1.0];
    assert(compactW == LMSizeTarget && ![[overflow command] containsString:@"("]);
    assert([overflow isTonal] && ![overflow isOutlined]);
    [overflow configureTabCount:14 overflowing:YES active:NO palette:LMPaletteCurrent() textScale:1.0];
    CGFloat badgeW = [overflow preferredWidthForScale:1.0];
    assert([overflow isOverflowing] && [overflow tabCount] == 14 && badgeW > compactW);
    assert(![overflow isTonal] && [overflow isOutlined]);
    assert([[overflow command] containsString:@"14"]);

    // 5. LMBarButton tonal state and LMTabCloseButton active/scale/press/middle-click
    LMBarButton *tonal = [[[LMBarButton alloc] initWithFrame:NSMakeRect(0, 0, 32, 32)] autorelease];
    assert(![tonal isTonal]);
    [tonal setTonal:YES];
    assert([tonal isTonal]);

    TSCloseTarget *closeTarget = [[[TSCloseTarget alloc] init] autorelease];
    LMTabCloseButton *closeBtn = [[[LMTabCloseButton alloc] initWithFrame:NSMakeRect(0, 0, 32, 32)] autorelease];
    [closeBtn setTarget:closeTarget];
    [closeBtn setAction:@selector(handleClose:)];
    [closeBtn setTabActive:YES];
    assert([closeBtn isTabActive]);
    [closeBtn setTextScale:1.5];
    [closeBtn display];
    [closeBtn setTabActive:NO];
    assert(![closeBtn isTabActive]);
    assert([closeBtn accessibilityPerformPress] && closeTarget->clicks == 1);
    TSMiddleEvent *midEv = [[[TSMiddleEvent alloc] init] autorelease];
    [closeBtn otherMouseDown:midEv];
    assert(closeTarget->clicks == 2);

    // 6. LMTabItemButton middle-click close forwarding, detach pill & focus auto-reveal
    assert(LMTabSlotAtPoint(NSMakeRect(0, 0, 448, 36), NSMakePoint(120, 18), 112.0, 4, NO) == 1);
    assert(LMTabSlotAtPoint(NSMakeRect(0, 0, 448, 36), NSMakePoint(120, 18), 112.0, 4, YES) == 2);
    assert(LMTabSlotAtPoint(NSMakeRect(0, 0, 448, 36), NSMakePoint(500, 18), 112.0, 4, NO) == -1);

    [doc setFrame:NSMakeRect(0, 0, 1200, 40)];
    [scroll setScrollOffset:0.0 animated:NO];
    LMTabItemButton *tabItem = [[[LMTabItemButton alloc] initWithFrame:NSMakeRect(960, 4, 120, 32)] autorelease];
    [tabItem setCloseControl:closeBtn];
    [tabItem setTabDirty:YES];
    [tabItem configure:@"NorthShore-Report-2026.pdf" label:@"NorthShore-Report-2026.pdf"
              selected:YES palette:LMPaletteCurrent()];
    [doc addSubview:tabItem];
    [doc addSubview:closeBtn];
    [closeBtn setFrame:NSMakeRect(1048, 4, 32, 32)];
    [tabItem display];
    [tabItem setDetaching:YES];
    assert([tabItem isDetaching]);
    [tabItem display];
    [tabItem setDetaching:NO];
    [tabItem otherMouseDown:midEv];
    assert(closeTarget->clicks == 3);

    [[NSUserDefaults standardUserDefaults] setBool:YES forKey:@"LumenReducedMotion"];
    assert([win makeFirstResponder:tabItem]);
    assert([scroll scrollOffset] > 500.0);
    [scroll setScrollOffset:0.0 animated:NO];
    assert([win makeFirstResponder:closeBtn]);
    assert([scroll scrollOffset] > 500.0);

    // Inactive unhovered/unfocused tabs hide Close hit-testing & glyph until hovered or focused
    [win makeFirstResponder:nil];
    [tabItem configure:@"By default Linux doesn't record continuo…"
                 label:@"By default Linux doesn't record continuo…"
              selected:NO palette:LMPaletteCurrent()];
    [closeBtn setTabActive:NO];
    assert(![closeBtn isCloseInteractive] && [closeBtn closeRevealProgress] == 0.0);
    assert([closeBtn hitTest:NSMakePoint(1060, 18)] == nil);
    assert([doc hitTest:NSMakePoint(1060, 18)] == tabItem);
    [tabItem display];
    [closeBtn display];

    NSEvent *enterEv = [NSEvent enterExitEventWithType:NSMouseEntered location:NSMakePoint(1000, 18)
        modifierFlags:0 timestamp:2 windowNumber:[win windowNumber] context:nil eventNumber:2
        trackingNumber:1 userData:NULL];
    [tabItem mouseEntered:enterEv];
    assert([closeBtn isCloseInteractive] && [closeBtn closeRevealProgress] == 1.0);
    assert([closeBtn hitTest:NSMakePoint(1060, 18)] == closeBtn);
    [tabItem display];
    [closeBtn display];

    NSEvent *exitEv = [NSEvent enterExitEventWithType:NSMouseExited location:NSMakePoint(100, 18)
        modifierFlags:0 timestamp:3 windowNumber:[win windowNumber] context:nil eventNumber:3
        trackingNumber:1 userData:NULL];
    [tabItem mouseExited:exitEv];
    assert(![closeBtn isCloseInteractive] && [closeBtn closeRevealProgress] == 0.0);

    [closeBtn setTabActive:YES];
    assert([closeBtn isCloseInteractive] && [closeBtn closeRevealProgress] == 1.0);
    assert([closeBtn hitTest:NSMakePoint(1060, 18)] == closeBtn);
    [[NSUserDefaults standardUserDefaults] removeObjectForKey:@"LumenReducedMotion"];

    [win close];
    [win release];
    [pool drain];
    puts("LumenTabStrip tests passed");
    return 0;
}
