// SPDX-License-Identifier: GPL-2.0-or-later
#include "NativeTabletGesture.h"

enum { TabletHandleHeight = LMSizeDockChevron };

// A passive layer leaves the handle's tiny input region and the work area
// unchanged. It tracks local coordinates even if the app list arrives late.
@interface TabletPull : NSView {
    TabletAction action;
    CGFloat dx, dy;
    BOOL armed, apps;
    NSArray *icons;
}
+ (LayerWindow *)newOn:(NSString *)output bottom:(CGFloat)margin;
- (void)track:(TabletAction)value dx:(CGFloat)x dy:(CGFloat)y armed:(BOOL)ready;
- (void)load:(NSDictionary *)message;
@end

@implementation TabletPull
+ (LayerWindow *)newOn:(NSString *)output bottom:(CGFloat)margin {
    TabletPull *view = [[self alloc] initWithFrame:
        NSMakeRect(0, 0, LMSizeTouchTarget*4 + 2*LMNavigationDistance, LMSizeTouchTarget*6)];
    LayerWindow *window = [[LayerWindow alloc] initOn:output view:view role:@"lumenstep-tablet-pull"
        layer:Overlay anchors:BottomEdge zone:-1 bottom:margin];
    [view release];
    return window;
}
- (void)dealloc { [icons release]; [super dealloc]; }
- (void)load:(NSDictionary *)message {
    apps = number(message, @"apps");
    NSMutableArray *images = [NSMutableArray array];
    for (NSDictionary *row in [message objectForKey:@"rows"])
        [images addObject:shellImage([row objectForKey:@"image"])];
    [icons release];
    icons = [images copy];
    LMRedrawAtFrame(self);
}
- (void)track:(TabletAction)value dx:(CGFloat)x dy:(CGFloat)y armed:(BOOL)ready {
    action = value;
    dx = x;
    dy = y;
    armed = ready;
    LMRedrawAtFrame(self);
}
- (void)drawRect:(NSRect)dirty {
    NSRectFillUsingOperation(dirty, NSCompositeClear);
    if (!action) return;
    BOOL horizontal = action == TabletPrevious || action == TabletNext;
    BOOL grid = apps && action == TabletHome;
    NSString *title = action == TabletWindows ? @"Restore Windows" : action == TabletOverview ? @"Overview" :
        action == TabletPrevious ? @"Previous Window" : action == TabletNext ? @"Next Window" :
        grid ? @"All Apps" : @"Show Desktop";
    LMIcon glyph = action == TabletOverview || action == TabletWindows ? LMIconColumns :
        horizontal ? (dx > 0 ? LMIconForward : LMIconBack) : grid ? LMIconGrid : LMIconHome;
    NSRect bounds = [self bounds];
    CGFloat h = LMSizeTouchTarget, w = h * 4;
    BOOL reduced = LMReducedMotion();
    CGFloat slide = !reduced && horizontal ? MAX(-LMNavigationDistance, MIN(dx, LMNavigationDistance)) : 0;
    CGFloat rise = reduced || horizontal ? h : MAX(0, MIN(dy, NSHeight(bounds)-h-LMSpace2));
    NSRect card = NSMakeRect(round(NSMidX(bounds)+slide-w/2), round(rise+LMSpace2), w, h);
    LMPalette palette = LMPaletteCurrent();
    NSColor *ink = LMRawColor(armed ? palette.onAccent : palette.ink);
    NSBezierPath *pill = [NSBezierPath bezierPathWithRoundedRect:NSInsetRect(card,1,1) xRadius:h/2 yRadius:h/2];
    [LMRawColor(armed ? palette.accentFill : palette.controlBg) setFill];
    [pill fill];
    [LMRawColor(palette.accentBorder) setStroke];
    [pill stroke];
    NSDictionary *font = [NSDictionary dictionaryWithObjectsAndKeys:
        LMFont(LMTypeLabelSize, YES), NSFontAttributeName, ink, NSForegroundColorAttributeName, nil];
    CGFloat content = LMSizeIcon + LMSpace2 + [title sizeWithAttributes:font].width;
    CGFloat x = NSMinX(card) + MAX(LMSpace3, round((w-content)/2));
    LMDrawIcon(glyph, NSMakeRect(x, NSMidY(card)-LMSizeIcon/2, LMSizeIcon, LMSizeIcon), ink, NO);
    x += LMSizeIcon + LMSpace2;
    shellText(title, NSMakeRect(x, NSMinY(card), NSMaxX(card)-x-LMSpace3, h), font);
    if (grid && [icons count] && !reduced) {
        CGFloat width = [icons count] * LMSizeDockSlot;
        NSRect tray = NSMakeRect(NSMidX(bounds)-width/2, NSMinY(card)-LMSizeDockSlot-LMSpace2,
                                 width, LMSizeDockSlot);
        [LMRawColor(palette.controlBg) setFill];
        [[NSBezierPath bezierPathWithRoundedRect:tray xRadius:LMRadiusOverlay yRadius:LMRadiusOverlay] fill];
        for (NSImage *image in icons) {
            [image drawInRect:NSMakeRect(NSMinX(tray)+LMSpace2, NSMinY(tray)+LMSpace2,
                LMSizeDockIcon, LMSizeDockIcon) fromRect:NSZeroRect operation:NSCompositeSourceOver fraction:1];
            tray.origin.x += LMSizeDockSlot;
        }
    }
}
@end

@interface TabletHandle : NSView <LMAccessibleCollection> {
    NSMutableSet *contacts;
    TabletSwipe swipe;
    LayerWindow *preview;
    CGFloat lastY;
    int serial;
    BOOL trackingTouch, trackingPointer;
}
- (void)endPull;
- (void)receivePull:(NSDictionary *)message;
@end

@implementation TabletHandle
- (id)init {
    self = [super initWithFrame:NSMakeRect(0, 0, 2 * LMSizeTouchTarget, TabletHandleHeight)];
    if (self) contacts = [NSMutableSet new];
    return self;
}
- (void)dealloc {
    [self endPull];
    [contacts release];
    [super dealloc];
}
- (void)drawRect:(NSRect)dirty {
    NSRect bounds = [self bounds];
    CGFloat height = LMSizeDockInset, width = LMSizeTouchTarget;
    NSRect pill = NSMakeRect(NSMidX(bounds) - width / 2, NSMidY(bounds) - height / 2, width, height);
    [[NSColor blackColor] setFill];
    [[NSBezierPath bezierPathWithRoundedRect:NSInsetRect(pill, -1, -1)
                                    xRadius:height / 2 + 1 yRadius:height / 2 + 1] fill];
    [[NSColor whiteColor] setFill];
    [[NSBezierPath bezierPathWithRoundedRect:pill xRadius:height / 2 yRadius:height / 2] fill];
}
- (void)activate:(TabletAction)action {
    NSString *output = [(LayerWindow *)[self window] output];
    if (!output || action == TabletNone) return;
    NSString *names[] = {@"", @"previous", @"next", @"home", @"overview"};
    sendEvent([NSDictionary dictionaryWithObjectsAndKeys:@"tabletGesture", @"kind",
        output, @"output", names[action], @"action", nil]);
}
- (void)endPull {
    [NSObject cancelPreviousPerformRequestsWithTarget:self selector:@selector(held) object:nil];
    [preview close];
    [preview release];
    preview = nil;
}
- (void)held {
    if (!trackingTouch || !swipe.resting || !preview) return;
    double remaining = swipe.restTime + LMNavigationOverviewHoldMs/1000 - animationTime();
    if (remaining > 0) {
        [self performSelector:@selector(held) withObject:nil afterDelay:remaining];
        return;
    }
    [(TabletPull *)[preview contentView] track:TabletOverview dx:0 dy:lastY armed:YES];
}
- (void)receivePull:(NSDictionary *)message {
    if (number(message, @"serial") == serial && [[message objectForKey:@"output"] isEqual:[preview output]])
        [(TabletPull *)[preview contentView] load:message];
}
- (void)trackPull:(NSPoint)point {
    double now = animationTime();
    TabletAction action = tabletSwipeUpdate(&swipe, point.x, point.y, now, LMNavigationSlop,
                                            LMSizeTouchTarget, LMNavigationDominance);
    if (!swipe.moved) return;
    if (!preview) {
        NSString *output = [(LayerWindow *)[self window] output];
        if (!output) return;
        preview = [TabletPull newOn:output bottom:TabletHandleHeight];
        if (!preview) return;
        sendEvent([NSDictionary dictionaryWithObjectsAndKeys:@"tabletGesture", @"kind", @"preview", @"action",
            output, @"output", [NSNumber numberWithInt:++serial], @"serial", nil]);
    }
    CGFloat x = point.x - swipe.x;
    lastY = point.y - swipe.y;
    BOOL ready = action != TabletNone;
    if (!ready && !swipe.cancelled) {
        if (fabs(x) > LMNavigationSlop && fabs(x) >= fabs(lastY)*LMNavigationDominance)
            action = x > 0 ? TabletPrevious : TabletNext;
        else if (lastY > LMNavigationSlop && lastY >= fabs(x)*LMNavigationDominance)
            action = TabletHome;
    }
    [(TabletPull *)[preview contentView] track:action dx:x dy:lastY armed:ready];
    [NSObject cancelPreviousPerformRequestsWithTarget:self selector:@selector(held) object:nil];
    if (action == TabletHome && swipe.resting) [self held];
}
- (BOOL)lumenAcceptsMultiTouch { return YES; }
- (void)lumenTouchDown:(int)touchID point:(NSPoint)point time:(NSTimeInterval)time {
    trackingPointer = NO;
    trackingTouch = [contacts count] == 0;
    [contacts addObject:[NSNumber numberWithInt:touchID]];
    if (trackingTouch) tabletSwipeBegin(&swipe, point.x, point.y);
    else [self endPull];
}
- (void)lumenTouchMoved:(int)touchID point:(NSPoint)point time:(NSTimeInterval)time {
    // Measure elapsed time locally so a still finger needs no motion
    // samples and a device timestamp rollover cannot shorten the pause.
    if (trackingTouch) [self trackPull:point];
}
- (void)lumenTouchUp:(int)touchID point:(NSPoint)point time:(NSTimeInterval)time {
    [contacts removeObject:[NSNumber numberWithInt:touchID]];
    if (!trackingTouch) return;
    trackingTouch = NO;
    [self endPull];
    [self activate:tabletSwipeUpdate(&swipe, point.x, point.y, animationTime(), LMNavigationSlop,
                                  LMSizeTouchTarget, LMNavigationDominance)];
}
- (void)lumenTouchCancelled {
    [contacts removeAllObjects];
    trackingTouch = NO;
    [self endPull];
}
- (void)mouseDown:(NSEvent *)event {
    if ([contacts count]) return;
    NSPoint point = [event locationInWindow];
    trackingPointer = YES;
    tabletSwipeBegin(&swipe, point.x, point.y);
}
- (void)mouseDragged:(NSEvent *)event {
    if (!trackingPointer) return;
    NSPoint point = [event locationInWindow];
    if (hypot(point.x - swipe.x, point.y - swipe.y) > LMNavigationSlop) swipe.moved = true;
}
- (void)mouseUp:(NSEvent *)event {
    if (!trackingPointer) return;
    trackingPointer = NO;
    NSPoint point = [event locationInWindow];
    if (!swipe.moved && NSPointInRect(point, [self bounds]) &&
        hypot(point.x - swipe.x, point.y - swipe.y) <= LMNavigationSlop)
        [self activate:TabletOverview];
}
- (void)lumenAccessibilityPanel {}
- (NSString *)accessibilityLabel { return @"Tablet navigation"; }
- (NSArray *)lumenAccessibilityItemIDs { return [NSArray arrayWithObject:@"show-overview"]; }
- (NSString *)lumenAccessibilityLabelAtIndex:(NSUInteger)i { return @"Show Overview"; }
- (NSRect)lumenAccessibilityFrameAtIndex:(NSUInteger)i { return [self bounds]; }
- (NSIndexSet *)lumenAccessibilitySelection { return [NSIndexSet indexSet]; }
- (NSUInteger)lumenAccessibilityFocusIndex { return NSNotFound; }
- (BOOL)lumenAccessibilitySetSelection:(NSIndexSet *)indexes { return ![indexes count]; }
- (BOOL)lumenAccessibilityFocusAtIndex:(NSUInteger)i { return NO; }
- (BOOL)lumenAccessibilityActivateAtIndex:(NSUInteger)i {
    if (i != 0) return NO;
    [self activate:TabletOverview];
    return YES;
}
@end
