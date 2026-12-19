// SPDX-License-Identifier: LGPL-2.1-or-later
#pragma once
#import "LumenScroll.h"
#import "LumenTokens.h"

@implementation LMScrollView
- (void)setScrollTextScale:(CGFloat)scale {
    scrollTextScale = scale > 0 ? scale : 1;
}
- (void)resetScroll {
    remainder = NSZeroPoint;
    NSWindow *owner = [self window];
    if ([owner respondsToSelector:@selector(lumenForgetScroll:)]) [owner lumenForgetScroll:self];
}
- (void)viewWillMoveToWindow:(NSWindow *)owner {
    [self resetScroll];
    [super viewWillMoveToWindow:owner];
}
- (void)setDocumentView:(NSView *)view {
    [self resetScroll];
    [super setDocumentView:view];
}
- (void)scrollWheel:(NSEvent *)event {
    // Older Lumen backends expose lumenIsMouseWheel alone. Their events
    // still carry valid AppKit line deltas but no normalized axes.
    if (![event respondsToSelector:@selector(lumenScrollSource)]) {
        [self resetScroll];
        [super scrollWheel:event];
        return;
    }
    NSClipView *clip = [self contentView];
    NSRect visible = [clip bounds], document = [[self documentView] frame];
    BOOL horizontal = NSWidth(document) > NSWidth(visible);
    BOOL vertical = NSHeight(document) > NSHeight(visible);
    if (!horizontal && !vertical) {
        [self resetScroll];
        if (![event lumenIsMomentum]) [[self nextResponder] scrollWheel:event];
        return;
    }

    CGFloat dx, dy;
    if ([event lumenIsMouseWheel]) {
        CGFloat step = LMScrollWheelStep * (scrollTextScale > 0 ? scrollTextScale : 1);
        dx = [event lumenDetentsX];
        dy = [event lumenDetentsY];
        if (horizontal && !dx && ([event modifierFlags] & NSShiftKeyMask)) {
            dx = dy;
            dy = 0;
        }
        dx *= MIN(step, NSWidth(visible) * LMScrollWheelViewportCap);
        dy *= MIN(step, NSHeight(visible) * LMScrollWheelViewportCap);
    } else {
        dx = [event lumenSurfaceDeltaX];
        dy = [event lumenSurfaceDeltaY];
    }

    // A clip view may align its origin to device pixels. Carry only the
    // unpainted fraction, never overscroll or a previous keyboard/drag offset.
    NSPoint point = visible.origin;
    if (horizontal) {
        if (point.x == lastOrigin.x) point.x += remainder.x;
        point.x = MIN(NSMaxX(document) - NSWidth(visible), MAX(NSMinX(document), point.x - dx));
    }
    if (vertical) {
        if (point.y == lastOrigin.y) point.y += remainder.y;
        point.y = MIN(NSMaxY(document) - NSHeight(visible),
            MAX(NSMinY(document), point.y + ([clip isFlipped] ? -dy : dy)));
    }
    [clip scrollToPoint:point];
    [self reflectScrolledClipView:clip];
    lastOrigin = [clip bounds].origin;
    remainder = NSMakePoint(point.x - lastOrigin.x, point.y - lastOrigin.y);

    NSWindow *owner = [self window];
    if (![event lumenIsMomentum] && [event lumenScrollSource] == 2 /* finger */ &&
        !([event modifierFlags] & (NSControlKeyMask | NSCommandKeyMask)) &&
        [owner respondsToSelector:@selector(lumenTrackScroll:at:)])
        [owner lumenTrackScroll:self at:[event locationInWindow]];
}
@end
