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
    if ([pane documentView] == text) return NSMinY([[pane contentView] bounds]);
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
