// SPDX-License-Identifier: LGPL-2.1-or-later
#pragma once
#import <AppKit/AppKit.h>
#include <math.h>
#import "LumenFling.h"
#import "LumenZoom.h"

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

enum {
    LMScrollTouchVertical = 1 << 0,
    LMScrollTouchHorizontal = 1 << 1,
    LMScrollTouchHoldOnly = 1 << 2,
};

// Custom non-NSScrollView scrollable surfaces and discrete overlays can
// participate in or block synthesized coasting at a window coordinate.
@interface NSView (LMScrollMomentumTarget)
- (BOOL)lumenCanScrollMomentumAtPoint:(NSPoint)windowPoint;
- (BOOL)lumenBlocksScrollMomentum;
// Custom touch scrolling axes: bit 0 is vertical, bit 1 is horizontal.
- (NSUInteger)lumenTouchScrollAxes;
// Point-aware variant for collections. A nonzero result defers the press
// until the finger taps or holds, and anchors scrolling at the start point.
// Use LMScrollTouchHoldOnly when there is no available scroll axis.
- (NSUInteger)lumenTouchScrollAxesAtPoint:(NSPoint)windowPoint;
// Deliver a touchscreen tap on release after ruling out a scroll.
- (BOOL)lumenDefersTouchClick;
@end

// Any window (via Lumen.theme or LMWindow) tracks the active scrollable view.
@interface NSWindow (LMScrollDestination)
- (void)lumenTrackScroll:(NSScrollView *)pane at:(NSPoint)point;
- (void)lumenTrackScrollView:(NSView *)view at:(NSPoint)point;
- (void)lumenForgetScroll:(NSView *)pane;
@end

static inline BOOL LMScrollIsPrecise(NSEvent *event) {
    return [event respondsToSelector:@selector(lumenScrollSource)] && ![event lumenIsMouseWheel];
}

static inline void LMTrackFingerScroll(NSView *view, NSEvent *event) {
    NSWindow *window = [view window];
    if (LMScrollIsPrecise(event) && ![event lumenIsMomentum] &&
        [event lumenScrollSource] == 2 /* finger */ &&
        !([event modifierFlags] & (NSControlKeyMask | NSCommandKeyMask)) &&
        [window respondsToSelector:@selector(lumenTrackScrollView:at:)])
        [window lumenTrackScrollView:view at:[event locationInWindow]];
}

static inline NSPoint LMScrollEventDelta(NSEvent *event, CGFloat textScale, NSSize viewport) {
    CGFloat scale = textScale > 0 ? textScale : 1.0;
    if (![event respondsToSelector:@selector(lumenScrollSource)]) {
        CGFloat sx = viewport.width > 0 ? MIN(LMScrollWheelStep * scale, viewport.width * LMScrollWheelViewportCap) : LMScrollWheelStep * scale;
        CGFloat sy = viewport.height > 0 ? MIN(LMScrollWheelStep * scale, viewport.height * LMScrollWheelViewportCap) : LMScrollWheelStep * scale;
        return NSMakePoint([event deltaX] * sx, [event deltaY] * sy);
    }
    if ([event lumenIsMouseWheel]) {
        CGFloat step = LMScrollWheelStep * scale;
        CGFloat sx = viewport.width > 0 ? MIN(step, viewport.width * LMScrollWheelViewportCap) : step;
        CGFloat sy = viewport.height > 0 ? MIN(step, viewport.height * LMScrollWheelViewportCap) : step;
        return NSMakePoint([event lumenDetentsX] * sx, [event lumenDetentsY] * sy);
    }
    return NSMakePoint([event lumenSurfaceDeltaX], [event lumenSurfaceDeltaY]);
}

static inline BOOL LMScrollApplyToScrollView(NSScrollView *sc, NSEvent *event, CGFloat textScale,
                                             NSPoint *remainder, NSPoint *lastOrigin, BOOL *outTracked) {
    if (outTracked) *outTracked = NO;
    NSClipView *clip = [sc contentView];
    NSView *docView = [sc documentView];
    if (!clip || !docView) return NO;
    NSRect visible = [clip bounds], document = [docView frame];
    BOOL horizontal = NSWidth(document) > NSWidth(visible);
    BOOL vertical = NSHeight(document) > NSHeight(visible);
    if (!horizontal && !vertical) return NO;

    CGFloat dx, dy;
    if ([event lumenIsMouseWheel]) {
        CGFloat step = LMScrollWheelStep * (textScale > 0 ? textScale : 1.0);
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

    NSPoint point = visible.origin;
    if (horizontal) {
        if (remainder && lastOrigin && point.x == lastOrigin->x) point.x += remainder->x;
        point.x = MIN(NSMaxX(document) - NSWidth(visible), MAX(NSMinX(document), point.x - dx));
    }
    if (vertical) {
        if (remainder && lastOrigin && point.y == lastOrigin->y) point.y += remainder->y;
        point.y = MIN(NSMaxY(document) - NSHeight(visible),
            MAX(NSMinY(document), point.y + ([clip isFlipped] ? -dy : dy)));
    }
    [clip scrollToPoint:point];
    [sc reflectScrolledClipView:clip];
    NSPoint after = [clip bounds].origin;
    if (lastOrigin) *lastOrigin = after;
    if (remainder) *remainder = NSMakePoint(point.x - after.x, point.y - after.y);

    if (![event lumenIsMomentum] && [event lumenScrollSource] == 2 /* finger */ &&
        !([event modifierFlags] & (NSControlKeyMask | NSCommandKeyMask))) {
        if (outTracked) *outTracked = YES;
    }
    return YES;
}

static inline BOOL LMValidateScrollMomentumTarget(NSWindow *window, NSView *target, NSPoint windowPoint) {
    if (!window || !target || [target window] != window || [target isHiddenOrHasHiddenAncestor]) return NO;
    if ([window attachedSheet]) return NO;
    NSView *root = [window contentView];
    if (!root) return NO;
    NSView *frameView = [root superview];
    NSPoint pt = frameView ? [frameView convertPoint:windowPoint fromView:nil] : windowPoint;
    NSView *hit = [root hitTest:pt];
    BOOL isScrollView = [target isKindOfClass:[NSScrollView class]];
    for (NSView *v = hit; v; v = [v superview]) {
        if (([v respondsToSelector:@selector(lumenBlocksScrollMomentum)] && [v lumenBlocksScrollMomentum]) ||
            [v isKindOfClass:[NSSlider class]] || [v isKindOfClass:[NSStepper class]] ||
            [v isKindOfClass:[NSPopUpButton class]] || [v isKindOfClass:[NSComboBox class]])
            return NO;
        if (!isScrollView && v == target)
            return ![target respondsToSelector:@selector(lumenCanScrollMomentumAtPoint:)] ||
                   [target lumenCanScrollMomentumAtPoint:windowPoint];
        if ([v isKindOfClass:[NSClipView class]])
            return isScrollView && [v superview] == target;
        if ([v isKindOfClass:[NSScrollView class]])
            return NO;
    }
    return NO;
}

// A positive step enlarges the content. Consume one axis representation only.
static inline CGFloat LMZoomSteps(NSEvent *event) {
    if (![event respondsToSelector:@selector(lumenScrollSource)])
        return ([event deltaY] > 0) - ([event deltaY] < 0);
    if ([event lumenIsMomentum]) return 0;
    return [event lumenIsMouseWheel] ? [event lumenDetentsY] : [event lumenSurfaceDeltaY]/LMZoomScrollUnits;
}

static inline CGFloat LMZoomBySteps(CGFloat scale, CGFloat steps) {
    return scale * pow(LMZoomStepFactor, steps);
}

static inline CGFloat LMZoomTextScale(CGFloat scale) {
    return isfinite(scale) ? MAX(LMZoomTextMin, MIN(LMZoomTextMax, scale)) : 1;
}

static inline NSString *LMZoomLabel(CGFloat scale) {
    return [NSString stringWithFormat:@"%.0f%%", round(scale * 100)];
}

enum { LMZoomNoKey = -2 };
static inline NSInteger LMZoomKey(NSEvent *event) {
    NSUInteger flags = [event modifierFlags];
    if (!(flags & (NSCommandKeyMask | NSControlKeyMask)) || (flags & NSAlternateKeyMask))
        return LMZoomNoKey;
    NSString *key = [event charactersIgnoringModifiers];
    if ([key isEqual:@"+"] || [key isEqual:@"="]) return 1;
    if (flags & NSShiftKeyMask) return LMZoomNoKey;
    if ([key isEqual:@"-"]) return -1;
    if ([key isEqual:@"0"]) return 0;
    if ([key isEqual:@"9"]) return 9;
    return LMZoomNoKey;
}

static inline BOOL LMRouteZoomWheel(NSWindow *window, NSEvent *event) {
    if (!([event modifierFlags] & (NSCommandKeyMask | NSControlKeyMask)) ||
        ([event modifierFlags] & NSAlternateKeyMask)) return NO;
    NSPoint point = [event locationInWindow];
    NSView *view = LMZoomTarget(window, point);
    if (!view) return NO;
    CGFloat steps = LMZoomSteps(event);
    if (steps && isfinite(steps))
        [view lumenSetZoom:LMZoomBySteps([view lumenZoomScale],steps)
                        at:[view convertPoint:point fromView:nil] phase:LMZoomStep];
    return YES;
}

static inline CGFloat LMCanvasFit(NSSize viewport, NSSize content, BOOL widthOnly) {
    if (viewport.width <= 0 || viewport.height <= 0 || content.width <= 0 || content.height <= 0) return 0;
    CGFloat fit = viewport.width / content.width;
    if (!widthOnly) fit = MIN(fit, viewport.height / content.height);
    return MIN(LMZoomMax, fit);
}

// The page can move as well as scale (centering, gutters, earlier pages).
static inline NSPoint LMZoomOrigin(NSPoint origin, NSPoint pointer, NSPoint oldPage,
                                   NSPoint newPage, CGFloat ratio) {
    return NSMakePoint(newPage.x + (origin.x + pointer.x - oldPage.x)*ratio - pointer.x,
                       newPage.y + (origin.y + pointer.y - oldPage.y)*ratio - pointer.y);
}

// Keep the first visible character through a series of reflows. AppKit's
// layout manager uses text-container coordinates, including neither inset.
typedef struct {
    NSUInteger character;
    CGFloat offset, restoredY;
} LMTextAnchor;

// A parent can clip the old pane completely during a compact resize.
// Its clip view still knows where the reader was before the new layout.
static inline CGFloat LMTextViewportTop(NSTextView *text) {
    NSScrollView *pane = [text enclosingScrollView];
    if ([pane documentView] == text) {
        // A stock editor can be inset inside its clip view. Use the same
        // document coordinates as scrollPoint: when restoring the anchor.
        NSClipView *clip = [pane contentView];
        return [text convertPoint:[clip bounds].origin fromView:clip].y;
    }
    return NSMinY([text visibleRect]);
}

// For zoom, keep the line through a point in text-view coordinates at
// its current displacement from the viewport. Use a fresh anchor per zoom.
static inline LMTextAnchor LMTextAnchorAtPoint(NSTextView *text, NSPoint point) {
    CGFloat y = LMTextViewportTop(text);
    LMTextAnchor anchor = {.restoredY=y};
    if (![[text string] length] || [text isHiddenOrHasHiddenAncestor]) return anchor;
    NSLayoutManager *layout = [text layoutManager];
    NSPoint origin = [text textContainerOrigin];
    point.x = MAX(0, point.x - origin.x);
    point.y = MAX(0, point.y - origin.y);
    NSUInteger glyph = [layout glyphIndexForPoint:point inTextContainer:[text textContainer]];
    if (glyph >= [layout numberOfGlyphs]) return anchor;
    anchor.character = [layout characterIndexForGlyphAtIndex:glyph];
    anchor.offset = y - origin.y - NSMinY([layout lineFragmentRectForGlyphAtIndex:glyph effectiveRange:NULL]);
    return anchor;
}

static inline void LMTextCapture(NSTextView *text, LMTextAnchor *anchor) {
    CGFloat y = LMTextViewportTop(text);
    if (y == anchor->restoredY || [text isHiddenOrHasHiddenAncestor]) return;
    *anchor = y <= 0 ? (LMTextAnchor){0} : LMTextAnchorAtPoint(text, NSMakePoint(0,y));
}

static inline void LMTextRestore(NSTextView *text, LMTextAnchor *anchor) {
    NSLayoutManager *layout = [text layoutManager];
    [layout ensureLayoutForTextContainer:[text textContainer]];
    CGFloat y = 0;
    if ((anchor->character || anchor->offset || anchor->restoredY) &&
        anchor->character < [[text string] length]) {
        NSRange glyphs = [layout glyphRangeForCharacterRange:NSMakeRange(anchor->character,1) actualCharacterRange:NULL];
        if (glyphs.length && glyphs.location < [layout numberOfGlyphs])
            y = [text textContainerOrigin].y + anchor->offset +
                NSMinY([layout lineFragmentRectForGlyphAtIndex:glyphs.location effectiveRange:NULL]);
    }
    [text scrollPoint:NSMakePoint(0,y)];
    anchor->restoredY = LMTextViewportTop(text);
}
