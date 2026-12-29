// SPDX-License-Identifier: LGPL-2.1-or-later
#pragma once
#import <AppKit/NSView.h>
#import <AppKit/NSWindow.h>
#import <AppKit/NSScroller.h>
#import <AppKit/NSSlider.h>
#include <math.h>

// A view opts in by implementing both methods. Points are local to that
// view. Pinch updates are absolute, never multiply a previous update again.
enum { LMZoomBegin, LMZoomChange, LMZoomEnd, LMZoomCancel, LMZoomStep };
@interface NSView (LMContentZoom)
- (CGFloat)lumenZoomScale;
- (BOOL)lumenCanZoomAtPoint:(NSPoint)localPoint; // Optional for a view drawing several regions.
- (void)lumenPanZoomBy:(NSPoint)translation; // Optional cumulative movement, y positive down.
- (void)lumenSetZoom:(CGFloat)scale at:(NSPoint)point phase:(NSInteger)phase;
@end

// Use the same hit test for the theme's wheel and both native pinch sources.
// An unavailable inner view must never fall through to a different document.
static inline NSView *LMZoomTarget(NSWindow *window, NSPoint point) {
    if ([window respondsToSelector:@selector(attachedSheet)] && [window attachedSheet]) return nil;
    NSView *root = [window contentView];
    if (![root isKindOfClass:[NSView class]]) return nil;
    NSPoint hit = [root superview] ? [[root superview] convertPoint:point fromView:nil] : point;
    NSView *v = [root hitTest:hit];
    for (; v; v = [v superview]) {
        if ([v isKindOfClass:[NSScroller class]] || [v isKindOfClass:[NSSlider class]]) return nil;
        if (![v respondsToSelector:@selector(lumenZoomScale)] ||
            ![v respondsToSelector:@selector(lumenSetZoom:at:phase:)]) continue;
        CGFloat scale = [v lumenZoomScale];
        if (!(scale > 0) || !isfinite(scale)) return nil;
        if ([v respondsToSelector:@selector(lumenCanZoomAtPoint:)] &&
            ![v lumenCanZoomAtPoint:[v convertPoint:point fromView:nil]]) return nil;
        return v;
    }
    return nil;
}
