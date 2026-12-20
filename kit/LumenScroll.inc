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
    BOOL tracked = NO;
    if (!LMScrollApplyToScrollView(self, event, scrollTextScale, &remainder, &lastOrigin, &tracked)) {
        [self resetScroll];
        if (![event lumenIsMomentum]) [[self nextResponder] scrollWheel:event];
        return;
    }
    NSWindow *owner = [self window];
    if (tracked) {
        if ([owner respondsToSelector:@selector(lumenTrackScrollView:at:)])
            [owner lumenTrackScrollView:self at:[event locationInWindow]];
        else if ([owner respondsToSelector:@selector(lumenTrackScroll:at:)])
            [owner lumenTrackScroll:self at:[event locationInWindow]];
    }
}
@end
