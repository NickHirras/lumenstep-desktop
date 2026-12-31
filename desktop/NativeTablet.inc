// SPDX-License-Identifier: GPL-2.0-or-later
#include "NativeTabletGesture.h"

enum { TabletHandleHeight = LMSizeDockChevron };

@interface TabletHandle : NSView <LMAccessibleCollection> {
    NSMutableSet *contacts;
    TabletSwipe swipe;
    BOOL trackingTouch, trackingPointer;
}
@end

@implementation TabletHandle
- (id)init {
    self = [super initWithFrame:NSMakeRect(0, 0, 2 * LMSizeTouchTarget, TabletHandleHeight)];
    if (self) contacts = [NSMutableSet new];
    return self;
}
- (void)dealloc {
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
- (BOOL)lumenAcceptsMultiTouch { return YES; }
- (void)lumenTouchDown:(int)touchID point:(NSPoint)point time:(NSTimeInterval)time {
    trackingPointer = NO;
    trackingTouch = [contacts count] == 0;
    [contacts addObject:[NSNumber numberWithInt:touchID]];
    if (trackingTouch) tabletSwipeBegin(&swipe, point.x, point.y);
}
- (void)lumenTouchMoved:(int)touchID point:(NSPoint)point time:(NSTimeInterval)time {
    // Measure elapsed time locally so a still finger needs no motion
    // samples and a device timestamp rollover cannot shorten the pause.
    if (trackingTouch)
        tabletSwipeMove(&swipe, point.x, point.y, animationTime(), LMNavigationSlop,
                        LMSizeTouchTarget, LMNavigationDominance);
}
- (void)lumenTouchUp:(int)touchID point:(NSPoint)point time:(NSTimeInterval)time {
    [contacts removeObject:[NSNumber numberWithInt:touchID]];
    if (!trackingTouch) return;
    trackingTouch = NO;
    [self activate:tabletSwipeEnd(&swipe, point.x, point.y, animationTime(), LMNavigationSlop,
                                  LMSizeTouchTarget, LMNavigationDominance)];
}
- (void)lumenTouchCancelled {
    [contacts removeAllObjects];
    trackingTouch = NO;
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
