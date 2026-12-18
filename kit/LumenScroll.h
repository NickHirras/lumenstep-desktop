// SPDX-License-Identifier: LGPL-2.1-or-later
#pragma once
#import <AppKit/AppKit.h>
#include <math.h>

// Import LumenScroll.inc once, in the same implementation file as any
// LumenForm.inc, LumenReader.inc or LumenViewport.h used by the app.
@interface LMScrollView : NSScrollView {
    CGFloat scrollTextScale;
    NSPoint remainder, lastOrigin;
}
- (void)setScrollTextScale:(CGFloat)scale;
- (void)resetScroll;
@end

// Optional Wayland event extension. Ordinary NSEvents stay with AppKit.
@interface NSEvent (LMScrollInput)
- (BOOL)lumenIsMouseWheel;
- (BOOL)lumenIsMomentum;
- (NSUInteger)lumenScrollSource;
- (double)lumenDetentsX;
- (double)lumenDetentsY;
- (double)lumenSurfaceDeltaX;
- (double)lumenSurfaceDeltaY;
@end

// Only a window which can filter synthesized events may opt in.
@interface NSWindow (LMScrollDestination)
- (void)lumenTrackScroll:(NSScrollView *)pane at:(NSPoint)point;
- (void)lumenForgetScroll:(NSScrollView *)pane;
@end

// A positive step enlarges the content. Consume one axis representation only.
static inline CGFloat LMZoomSteps(NSEvent *event) {
    if (![event respondsToSelector:@selector(lumenScrollSource)])
        return ([event deltaY] > 0) - ([event deltaY] < 0);
    if ([event lumenIsMomentum]) return 0;
    return [event lumenIsMouseWheel] ? [event lumenDetentsY] : [event lumenSurfaceDeltaY]/100.;
}

static inline CGFloat LMZoomBySteps(CGFloat scale, CGFloat steps) {
    return scale * pow(1.1, steps);
}

static inline CGFloat LMCanvasFit(NSSize viewport, NSSize content, BOOL widthOnly) {
    if (viewport.width <= 0 || viewport.height <= 0 || content.width <= 0 || content.height <= 0) return 0;
    CGFloat fit = viewport.width / content.width;
    if (!widthOnly) fit = MIN(fit, viewport.height / content.height);
    return MIN(8., fit);
}

// The page can move as well as scale (centering, gutters, earlier pages).
static inline NSPoint LMZoomOrigin(NSPoint origin, NSPoint pointer, NSPoint oldPage,
                                   NSPoint newPage, CGFloat ratio) {
    return NSMakePoint(newPage.x + (origin.x + pointer.x - oldPage.x)*ratio - pointer.x,
                       newPage.y + (origin.y + pointer.y - oldPage.y)*ratio - pointer.y);
}
