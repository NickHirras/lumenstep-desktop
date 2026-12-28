// SPDX-License-Identifier: LGPL-2.1-or-later
#pragma once
#import "LumenKit.h"
#import "LumenLayout.h"

// The owner draws the pane rule and owns preferred widths and collapse state.
// Snapshot them on the first call. Every delta is relative to that snapshot.
// Escape and cancelled touches finish at zero, restoring the snapshot.
@protocol LMPaneDividerOwner
- (void)resizePane:(LMPane)pane by:(CGFloat)delta finished:(BOOL)finished;
@end

@interface LMPaneDivider : NSView {
    LMPane pane;
    BOOL rtl, folded, hover, dragging, touch, reversed, moved, cancelling;
    int finger;
    CGFloat startX;
    NSView *previous;
    NSTrackingRectTag tracking;
}
- (void)toggleFold;
- (id)initWithOwner:(id)owner pane:(LMPane)which;
- (void)placeAt:(CGFloat)x inBounds:(NSRect)bounds rtl:(BOOL)rightToLeft visible:(BOOL)visible;
- (void)placeFoldedInBounds:(NSRect)bounds rtl:(BOOL)rightToLeft;
@end

@implementation LMPaneDivider
- (id)initWithOwner:(id)owner pane:(LMPane)which {
    if ((self = [super initWithFrame:NSZeroRect])) {
        pane = which;
        [self setHidden:YES];
        [owner addSubview:self];
    }
    return self;
}
- (void)dealloc {
    [[NSNotificationCenter defaultCenter] removeObserver:self];
    if (tracking) [self removeTrackingRect:tracking];
    [previous release];
    [super dealloc];
}
- (void)placeFrame:(NSRect)frame folded:(BOOL)edge rtl:(BOOL)rightToLeft {
    BOOL hidden = NSIsEmptyRect(frame);
    if ([self isHidden] == hidden && rtl == rightToLeft && folded == edge &&
        (hidden || NSEqualRects(frame, [self frame]))) return;
    rtl = rightToLeft;
    folded = edge;
    hover = NO;
    if (tracking) { [self removeTrackingRect:tracking]; tracking = 0; }
    // Keep the original event target attached through a live collapse.
    // An outward motion can still unfold it before the finger or tip lifts.
    BOOL preserveFocus = dragging && [[self window] firstResponder] == self;
    if (!hidden) [self setFrame:frame];
    [self setHidden:hidden];
    if (hidden && preserveFocus) [[self window] makeFirstResponder:self];
    [[self window] invalidateCursorRectsForView:self];
    [self setNeedsDisplay:YES];
}
- (void)placeAt:(CGFloat)x inBounds:(NSRect)b rtl:(BOOL)rightToLeft visible:(BOOL)visible {
    NSRect strip = NSMakeRect(x - LMSizeDividerHit/2, NSMinY(b), LMSizeDividerHit, NSHeight(b));
    [self placeFrame:visible ? NSIntersectionRect(strip, b) : NSZeroRect folded:NO rtl:rightToLeft];
}
- (void)placeFoldedInBounds:(NSRect)b rtl:(BOOL)rightToLeft {
    CGFloat height = MIN(2*LMSizeTarget, NSHeight(b));
    NSRect tab = NSMakeRect(NSMinX(b), floor(NSMidY(b)-height/2), MIN(LMSpace3,NSWidth(b)), height);
    [self placeFrame:LMLogicalRect(b,tab,rightToLeft) folded:YES rtl:rightToLeft];
}
- (void)resetCursorRects {
    [super resetCursorRects];
    if (tracking) { [self removeTrackingRect:tracking]; tracking = 0; }
    if ([self isHidden] || NSIsEmptyRect([self bounds])) return;
    CGFloat inset = folded ? 0 : MAX(0,(NSWidth([self bounds])-LMSizeDividerHit)/2);
    [self addCursorRect:NSInsetRect([self bounds],inset,0) cursor:[NSCursor resizeLeftRightCursor]];
    tracking = [self addTrackingRect:[self bounds] owner:self userData:NULL assumeInside:hover];
}
- (void)mouseEntered:(NSEvent *)event { hover = YES; [self setNeedsDisplay:YES]; }
- (void)mouseExited:(NSEvent *)event { hover = NO; [self setNeedsDisplay:YES]; }
- (void)drawRect:(NSRect)dirty {
    NSRect b = [self bounds];
    BOOL active = hover || dragging;
    if (folded) {
        // Clip the rounded tab flush against the leading edge.
        NSRect tab = NSInsetRect(b, LMStrokeRule/2., LMStrokeRule/2.);
        if (!rtl) tab.origin.x -= LMRadiusControl;
        tab.size.width += LMRadiusControl;
        NSBezierPath *path = [NSBezierPath bezierPathWithRoundedRect:tab
            xRadius:LMRadiusControl yRadius:LMRadiusControl];
        [(active ? LMColorAccentSoft() : LMColorSidebarBg()) setFill];
        [path fill];
        [(active ? LMColorAccentText() : LMColorBorder()) setStroke];
        [path setLineWidth:LMStrokeRule];
        [path stroke];
    }
    CGFloat width = active || folded ? LMSpace1 : LMStrokeFocus;
    CGFloat height = MIN(NSHeight(b), folded || active ? LMSizeTarget : LMSpace6);
    NSRect grip = NSMakeRect(NSMidX(b)-width/2, floor(NSMidY(b)-height/2), width,height);
    [(active ? LMColorAccentText() : LMColorMuted()) setFill];
    [[NSBezierPath bezierPathWithRoundedRect:grip xRadius:width/2 yRadius:width/2] fill];
}
- (NSString *)accessibilityRole { return NSAccessibilitySplitterRole; }
- (NSString *)accessibilityLabel {
    return pane == LMNavigation ? @"Resize navigation pane" : @"Resize list pane";
}
- (BOOL)acceptsFirstResponder { return dragging; }
- (BOOL)acceptsFirstMouse:(NSEvent *)event { return YES; }
- (id<LMPaneDividerOwner>)resizeOwner { return (id<LMPaneDividerOwner>)[self superview]; }
// Owners with a fold action override this hook. Returning to the press
// location after crossing the threshold is still a drag, never a click.
- (void)toggleFold {
    // A plain edge pull also opens on a tap. A divider with its own button
    // overrides this hook to toggle in either direction.
    if (!folded || [self isHiddenOrHasHiddenAncestor]) return;
    id<LMPaneDividerOwner> owner = [self resizeOwner];
    [owner resizePane:pane by:0 finished:NO];
    [owner resizePane:pane by:LMSizeTouchTarget finished:YES];
}
- (void)sendX:(CGFloat)x finished:(BOOL)finished {
    if (!dragging) return;
    if (fabs(x-startX)>=LMDragThreshold) moved=YES;
    BOOL toggle=finished && !moved && !cancelling;
    if (!moved) x=startX;
    CGFloat delta = reversed ? startX - x : x - startX;
    // A cancelled drag can make the previously focused pane visible again.
    // Restore its geometry before deciding where the keyboard belongs.
    if (finished) dragging = NO;
    if (finished && !delta) [[self resizeOwner] resizePane:pane by:0 finished:YES];
    if (finished) {
        NSWindow *window = [self window];
        [[NSNotificationCenter defaultCenter] removeObserver:self name:NSWindowDidResignKeyNotification object:window];
        [[NSNotificationCenter defaultCenter] removeObserver:self name:NSWindowDidResizeNotification object:window];
        if ([window firstResponder] == self) {
            BOOL visible = [previous window] == window && ![previous isHiddenOrHasHiddenAncestor];
            [window makeFirstResponder:visible ? previous : nil];
        }
        [previous release];
        previous = nil;
        [self setNeedsDisplay:YES];
    }
    if (!finished || delta) [[self resizeOwner] resizePane:pane by:delta finished:finished];
    if (toggle) [self toggleFold];
}
- (void)cancelOperation:(id)sender {
    cancelling=YES; [self sendX:startX finished:YES]; cancelling=NO;
}
- (void)viewWillMoveToWindow:(NSWindow *)window {
    if ([self window] != window) {
        if (tracking) { [self removeTrackingRect:tracking]; tracking = 0; }
        if (dragging) [self cancelOperation:self];
    }
    [super viewWillMoveToWindow:window];
}
- (void)keyDown:(NSEvent *)event {
    if (dragging && [[event charactersIgnoringModifiers] isEqual:@"\033"]) [self cancelOperation:self];
    else [super keyDown:event];
}
- (void)beginAt:(CGFloat)x touch:(BOOL)direct finger:(int)identifier {
    if (dragging || [self isHiddenOrHasHiddenAncestor]) return;
    moved = NO;
    dragging = YES;
    startX = x;
    reversed = rtl;
    touch = direct;
    finger = identifier;
    NSWindow *window = [self window];
    NSResponder *focus = [window firstResponder];
    // Never end an edit or interrupt input method composition to resize.
    if (![focus isKindOfClass:[NSText class]]) {
        if ([focus isKindOfClass:[NSView class]] && focus != self) previous = [(NSView *)focus retain];
        [window makeFirstResponder:self];
    }
    [[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(cancelOperation:)
        name:NSWindowDidResignKeyNotification object:window];
    // A rotation changes the coordinate system under the original press.
    [[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(cancelOperation:)
        name:NSWindowDidResizeNotification object:window];
    [self setNeedsDisplay:YES];
    [self sendX:x finished:NO];
}
- (void)mouseDown:(NSEvent *)event { [self beginAt:[event locationInWindow].x touch:NO finger:0]; }
- (void)mouseDragged:(NSEvent *)event { if (!touch) [self sendX:[event locationInWindow].x finished:NO]; }
- (void)mouseUp:(NSEvent *)event { if (!touch) [self sendX:[event locationInWindow].x finished:YES]; }
- (BOOL)lumenAcceptsMultiTouch { return YES; }
- (void)lumenTouchDown:(int)tid point:(NSPoint)p time:(NSTimeInterval)time {
    [self beginAt:[self convertPoint:p toView:nil].x touch:YES finger:tid];
}
- (void)lumenTouchMoved:(int)tid point:(NSPoint)p time:(NSTimeInterval)time {
    if (touch && finger == tid) [self sendX:[self convertPoint:p toView:nil].x finished:NO];
}
- (void)lumenTouchUp:(int)tid point:(NSPoint)p time:(NSTimeInterval)time {
    if (touch && finger == tid) [self sendX:[self convertPoint:p toView:nil].x finished:YES];
}
- (void)lumenTouchCancelled { if (touch) [self cancelOperation:self]; }
@end
