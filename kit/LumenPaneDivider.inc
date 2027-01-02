// SPDX-License-Identifier: LGPL-2.1-or-later
#pragma once
#import "LumenKit.h"
#import "LumenLayout.h"
#import "LumenMotion.h"

// The owner draws the pane rule and owns preferred widths and collapse state.
// Snapshot them on the first call. Every delta is relative to that snapshot.
// Escape and cancelled touches finish at zero, restoring the snapshot.
@protocol LMPaneDividerOwner
- (void)resizePane:(LMPane)pane by:(CGFloat)delta finished:(BOOL)finished;
@end

@interface LMPaneDivider : NSView {
    LMPane pane;
    BOOL rtl, folded, hover, dragging, touch, reversed, moved, cancelling;
    BOOL pen, toggleOnRelease;
    LMSpring gripVisibility;
    NSTimeInterval gripFrame;
    int finger;
    CGFloat startX, startY;
    NSView *previous;
    NSTrackingRectTag tracking;
}
- (void)toggleFold;
- (id)initWithOwner:(id)owner pane:(LMPane)which;
- (void)placeAt:(CGFloat)x inBounds:(NSRect)bounds rtl:(BOOL)rightToLeft visible:(BOOL)visible;
- (void)placeFoldedInBounds:(NSRect)bounds rtl:(BOOL)rightToLeft;
@end

#ifndef LM_PANE_DIVIDER_EXTERNAL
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
    CGFloat height = MIN(LMSizeTouchTarget, NSHeight(b));
    NSRect tab = NSMakeRect(NSMinX(b), floor(NSMidY(b)-height/2), MIN(LMSizeDividerHit,NSWidth(b)), height);
    [self placeFrame:LMLogicalRect(b,tab,rightToLeft) folded:YES rtl:rightToLeft];
}
- (void)resetCursorRects {
    [super resetCursorRects];
    if (tracking) { [self removeTrackingRect:tracking]; tracking = 0; }
    if ([self isHidden] || NSIsEmptyRect([self bounds])) return;
    [self addCursorRect:[self bounds] cursor:[NSCursor resizeLeftRightCursor]];
    tracking = [self addTrackingRect:[self bounds] owner:self userData:NULL assumeInside:hover];
}
- (void)mouseEntered:(NSEvent *)event { hover = YES; [self setNeedsDisplay:YES]; }
- (void)mouseExited:(NSEvent *)event { hover = NO; [self setNeedsDisplay:YES]; }
- (void)drawRect:(NSRect)dirty {
    NSRect b = [self bounds];
    NSTimeInterval now = LMMotionNow();
    BOOL active = hover || dragging;
    if (gripVisibility.destination != active || (gripVisibility.end && LMReducedMotion()))
        LMSpringTargetSpec(&gripVisibility, active, now, LMSpringEffectsFast, LMReducedMotion());
    if (LMSpringAdvance(&gripVisibility, now)) LMRequestFrame(self, &gripFrame);
    CGFloat amount = MIN(1,MAX(0,gripVisibility.value));
    if (!folded && !amount) return;
    CGFloat width = LMSpace1;
    CGFloat height = MIN(NSHeight(b), LMSizeTarget);
    NSRect grip = NSMakeRect(NSMidX(b)-width/2, floor(NSMidY(b)-height/2), width,height);
    NSColor *ink = folded ? [LMColorMuted() blendedColorWithFraction:amount ofColor:LMColorAccentText()]
                          : [LMColorAccentText() colorWithAlphaComponent:amount];
    [ink setFill];
    [[NSBezierPath bezierPathWithRoundedRect:grip xRadius:width/2 yRadius:width/2] fill];
}
- (NSString *)accessibilityRole { return NSAccessibilitySplitterRole; }
- (NSString *)accessibilityLabel {
    if (folded) return pane == LMNavigation ? @"Show navigation pane" : @"Show list pane";
    return pane == LMNavigation ? @"Resize navigation pane" : @"Resize list pane";
}
- (NSString *)accessibilityHelp {
    return folded ? @"Press or drag to reopen." : @"Drag to resize. Double-click to collapse.";
}
- (BOOL)accessibilityPerformPress {
    if (dragging || [self isHiddenOrHasHiddenAncestor]) return NO;
    [self toggleFold];
    return YES;
}
- (BOOL)acceptsFirstResponder { return dragging; }
- (BOOL)acceptsFirstMouse:(NSEvent *)event { return YES; }
- (id<LMPaneDividerOwner>)resizeOwner { return (id<LMPaneDividerOwner>)[self superview]; }
// Direct clients already own their pane limits and saved widths. Send them
// the equivalent of pulling to the edge, or pulling a folded grip back out.
- (void)toggleFold {
    if ([self isHiddenOrHasHiddenAncestor]) return;
    id<LMPaneDividerOwner> owner = [self resizeOwner];
    CGFloat delta = folded ? LMSizeTouchTarget : -NSWidth([[[self window] contentView] bounds]);
    [owner resizePane:pane by:0 finished:NO];
    [owner resizePane:pane by:delta finished:YES];
}
- (void)sendX:(CGFloat)x finished:(BOOL)finished {
    if (!dragging) return;
    if (fabs(x-startX)>=LMDragThreshold) moved=YES;
    BOOL toggle=finished && toggleOnRelease && !moved && !cancelling;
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
    toggleOnRelease = folded;
    pen = NO;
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
// Use window coordinates throughout a drag. The divider's frame moves
// under the pointer and can even reach the opposite edge of a folded pane.
- (void)sendPoint:(NSPoint)point finished:(BOOL)finished {
    if (fabs(point.y-startY)>=LMDragThreshold) toggleOnRelease=NO;
    [self sendX:point.x finished:finished];
}
- (void)mouseDown:(NSEvent *)event {
    if (dragging) return;
    NSPoint p=[event locationInWindow];
    [self beginAt:p.x touch:NO finger:0];
    startY=p.y;
    if ([event clickCount]==2) toggleOnRelease=YES;
}
- (void)mouseDragged:(NSEvent *)event {
    if (!touch && !pen) [self sendPoint:[event locationInWindow] finished:NO];
}
- (void)mouseUp:(NSEvent *)event {
    if (!touch && !pen) [self sendPoint:[event locationInWindow] finished:YES];
}
- (BOOL)lumenAcceptsMultiTouch { return YES; }
- (void)lumenTouchDown:(int)tid point:(NSPoint)p time:(NSTimeInterval)time {
    if (dragging) return;
    NSPoint point=[self convertPoint:p toView:nil];
    [self beginAt:point.x touch:YES finger:tid];
    startY=point.y;
}
- (void)lumenTouchMoved:(int)tid point:(NSPoint)p time:(NSTimeInterval)time {
    if (touch && finger == tid) [self sendPoint:[self convertPoint:p toView:nil] finished:NO];
}
- (void)lumenTouchUp:(int)tid point:(NSPoint)p time:(NSTimeInterval)time {
    if (touch && finger == tid) [self sendPoint:[self convertPoint:p toView:nil] finished:YES];
}
- (void)lumenTouchCancelled { if (touch) [self cancelOperation:self]; }
// A tablet leaving proximity during a drag cancels the resize. Emulated
// mouse-up outside the window would otherwise commit an accidental fold.
- (BOOL)lumenAcceptsPen { return YES; }
- (void)lumenPen:(NSString *)phase point:(NSPoint)p pressure:(CGFloat)pressure
            tilt:(NSPoint)tilt eraser:(BOOL)eraser time:(NSTimeInterval)time {
    if ([phase isEqual:@"leave"] || [phase isEqual:@"cancel"]) {
        if (pen && dragging) [self cancelOperation:self];
        hover=NO;
        [self setNeedsDisplay:YES];
    } else if ([phase isEqual:@"enter"] || [phase isEqual:@"hover"]) {
        if (!hover) { hover=YES; [self setNeedsDisplay:YES]; }
    } else if ([phase isEqual:@"down"] && !dragging) {
        [self beginAt:p.x touch:NO finger:0];
        startY=p.y;
        pen=YES;
    } else if (pen && dragging) {
        [self sendPoint:p finished:[phase isEqual:@"up"]];
    }
}
@end
#endif

// A workspace owns its slide as a non-interactive subview. The spring measures
// exposed leading space, not a saved width. A list can take navigation with it.
@interface LMPaneSlide : NSView {
@public
    id owner;
    SEL arrange;
    NSRect area;
    LMColumnOptions options;
    LMPanePreferences last;
    LMSpring extent;
    NSTimer *clock;
    BOOL ready, trackingPane, closing, cancelled, settling, pulling;
    LMLayout open;
    LMPane which;
    CGFloat exposure, pastEdge;
}
- (void)stop;
- (void)play;
@end

#ifndef LM_PANE_DIVIDER_EXTERNAL
@implementation LMPaneSlide
- (void)stop {
    [clock invalidate]; clock=nil;
}
- (void)viewWillMoveToWindow:(NSWindow *)window {
    if (window!=[self window]) { [self stop]; ready=NO; trackingPane=NO; }
    [super viewWillMoveToWindow:window];
}
- (void)step:(NSTimer *)timer {
    clock=nil;
    if (![self window] || ![[self window] isVisible] || [self isHiddenOrHasHiddenAncestor]) {
        [self stop]; ready=NO;
        return;
    }
    // A mode change can bypass pane layout altogether. Only layout can
    // request another frame, so a retired workspace cannot keep ticking.
    [owner performSelector:arrange];
}
- (void)play {
    if (clock) return;
    clock=[NSTimer scheduledTimerWithTimeInterval:1.0/60 target:self selector:@selector(step:) userInfo:nil repeats:NO];
}
@end
#endif

static inline LMPaneSlide *LMSlideFor(NSView *host) {
    for (NSView *child in [host subviews])
        if ([child isKindOfClass:[LMPaneSlide class]]) return (LMPaneSlide *)child;
    LMPaneSlide *slide=[[[LMPaneSlide alloc] initWithFrame:NSZeroRect] autorelease];
    [host addSubview:slide];
    return slide;
}

static inline LMPanePreferences LMTrackPane(NSView *host,id owner,SEL arrange,LMPanePreferences original,
        LMPane pane,CGFloat startWidth,CGFloat delta,CGFloat minimum,CGFloat maximum,BOOL finished) {
    LMPaneSlide *s=LMSlideFor(host);
    s->owner=owner; s->arrange=arrange;
    BOOL nav=pane==LMNavigation;
    CGFloat wanted=startWidth+delta;
    if (!s->trackingPane) s->closing=startWidth==0;
    CGFloat threshold=startWidth ? minimum*LMLayoutPaneFoldPercent/100.0 : LMSizeTouchTarget;
    if (wanted<threshold) s->closing=YES;
    else if (wanted>=threshold+(startWidth ? LMDragThreshold : 0)) s->closing=NO;
    s->settling=finished && delta && wanted<minimum;
    s->trackingPane=!finished;
    s->cancelled=finished && !delta;
    s->which=pane;
    s->pulling=startWidth==0;
    s->exposure=LMPaneExposure(wanted,minimum);
    s->pastEdge=nav ? 0 : MAX(0,-wanted);
    if (!delta) return original;
    if (finished && s->closing) {
        if (nav) original.navigationHidden=YES; else original.listHidden=YES;
        return original;
    }
    // A released edge pull returns to the previous width, including a tap.
    if (finished && !startWidth && wanted<minimum) return LMResizePane(original,pane,0,delta,minimum,maximum);
    CGFloat width=MAX(minimum,MIN(maximum,round(wanted)));
    if (nav) { original.navigationHidden=NO; original.navigationWidth=width; }
    else { original.listHidden=NO; original.listWidth=width; }
    return original;
}

static inline CGFloat LMLeadingExtent(LMLayout layout) {
    return NSWidth(layout.navigation)+NSWidth(layout.list);
}

static inline LMLayout LMAnimatedColumns(NSView *host,id owner,SEL arrange,NSRect bounds,
        LMColumnOptions o,LMPanePreferences prefs,BOOL portrait) {
    LMLayout target=LMAdaptiveColumns(bounds,o,prefs,portrait);
    LMPaneSlide *s=LMSlideFor(host);
    BOOL same=s->ready && s->owner==owner && NSEqualRects(s->area,bounds) &&
        o.hasNavigation==s->options.hasNavigation && o.hasList==s->options.hasList &&
        o.rtl==s->options.rtl && o.inspector==s->options.inspector &&
        o.detailMin==s->options.detailMin && o.navigationMin==s->options.navigationMin && o.listMin==s->options.listMin;
    BOOL fold=s->last.navigationHidden!=prefs.navigationHidden || s->last.listHidden!=prefs.listHidden;
    BOOL snap=!same || s->cancelled || NSIsEmptyRect(target.detail) || LMSinglePage(bounds,o,portrait);
    s->cancelled=NO;
    s->area=bounds; s->options=o; s->owner=owner; s->arrange=arrange; s->last=prefs; s->ready=YES;
    CGFloat end=LMLeadingExtent(target);
    BOOL tracking=s->trackingPane && !snap;
    if (tracking) {
        CGFloat width=NSWidth(s->which==LMNavigation ? target.navigation : target.list);
        // A pull from a folded edge reveals the whole stack continuously.
        if (s->pulling && s->which==LMList) width=end;
        // Once the list is entirely concealed, keep sliding its parent
        // until the divider reaches the window edge.
        end=MAX(0,end-round(width*(1-s->exposure)+s->pastEdge));
    }
    BOOL animate=!snap && !tracking && (fold || s->settling || s->clock || s->extent.end) &&
        [[host window] isVisible] && !LMReducedMotion();
    s->settling=NO;
    CGFloat prior=s->extent.value;
    NSTimeInterval now=LMMotionNow();
    LMSpringTargetSpatial(&s->extent,end,now,LMSpringSpatialDefault,0.25,!animate);
    // Stop at the edge. Overshoot would briefly hide part of the next pane.
    if (s->extent.end && (prior-end)*(s->extent.value-end)<=0)
        LMSpringTargetSpatial(&s->extent,end,now,LMSpringSpatialDefault,0.25,YES);
    if (s->extent.end) [s play]; else [s stop];
    CGFloat visible=MAX(0,round(s->extent.value));
    // Keep the last open frames during a fold, including the minimum-width
    // frames from a drag. Rebuilding them from saved widths would reflow text.
    if (visible<=LMLeadingExtent(target)) s->open=target;
    if (visible==LMLeadingExtent(target)) return target;
    LMLayout open=s->open;
    CGFloat shift=MAX(0,LMLeadingExtent(open)-visible);
    CGFloat dx=o.rtl ? shift : -shift;
    if (!NSIsEmptyRect(open.navigation)) open.navigation.origin.x+=dx;
    if (!NSIsEmptyRect(open.list)) open.list.origin.x+=dx;
    if (!o.rtl) open.detail.origin.x-=shift;
    open.detail.size.width+=shift;
    return open;
}

// Utility panes and tab rails own their toggle animations and compact modes.
// Only take over their exposed width for a direct drag and its release.
static inline CGFloat LMDraggedExtent(NSView *host, NSRect area, CGFloat openWidth,
                                       CGFloat target, BOOL enabled) {
    LMPaneSlide *s=LMSlideFor(host);
    BOOL same=NSEqualRects(s->area,area);
    s->area=area;
    if (!enabled) s->trackingPane=NO;
    BOOL animate=enabled && same && !s->trackingPane && !s->cancelled &&
        (s->settling || s->extent.end) && [[host window] isVisible] && !LMReducedMotion();
    if (s->trackingPane) target=round(openWidth*s->exposure);
    s->settling=s->cancelled=NO;
    LMSpringTargetSpatial(&s->extent,target,LMMotionNow(),LMSpringSpatialDefault,0.25,!animate);
    if (s->extent.end) [s play]; else [s stop];
    return MIN(openWidth,MAX(0,round(s->extent.value)));
}
