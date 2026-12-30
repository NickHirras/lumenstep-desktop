// SPDX-License-Identifier: LGPL-2.1-or-later
#pragma once
#import "LumenTabStrip.h"
#import "LumenBar.inc"
#import "LumenScroll.inc"
#import "LumenLayout.h"

@interface LMTabScrollView (LMFadeInternal)
- (void)advanceScrollSpring;
@end

// Non-interactive gradient overlay so hit testing always falls through to the
// NSClipView (or tab controls), preserving LMWindow touchpad flick momentum.
@interface LMTabFadeOverlay : NSView {
@public
    LMTabScrollView *owner;
    NSColor *surfaceColor;
    BOOL fadeLeading;
    BOOL fadeTrailing;
    BOOL rtl;
}
@end

@implementation LMTabFadeOverlay
- (void)dealloc {
    [surfaceColor release];
    [super dealloc];
}
- (BOOL)isFlipped { return YES; }
- (BOOL)isOpaque { return NO; }
- (NSView *)hitTest:(NSPoint)point {
    (void)point;
    return nil;
}
- (void)drawFadeAtLeft:(BOOL)left inBounds:(NSRect)bounds width:(CGFloat)fw color:(NSColor *)base {
    const NSInteger steps = 12;
    CGFloat startX = left ? 0.0 : (NSWidth(bounds) - fw);
    CGFloat sliceW = fw / (CGFloat)steps;
    CGFloat fadeH = MAX(1.0, NSHeight(bounds) - LMStrokeRule);
    for (NSInteger i = 0; i < steps; i++) {
        CGFloat t = ((CGFloat)i + 0.5) / (CGFloat)steps;
        CGFloat u = left ? (1.0 - t) : t;
        CGFloat alpha = u * u * (3.0 - 2.0 * u);
        if (alpha <= 0.005) continue;
        CGFloat x0 = floor(startX + (CGFloat)i * sliceW);
        CGFloat x1 = ceil(startX + (CGFloat)(i + 1) * sliceW);
        [[base colorWithAlphaComponent:alpha * [base alphaComponent]] setFill];
        NSRectFillUsingOperation(NSMakeRect(x0, 0.0, MAX(1.0, x1 - x0), fadeH),
                                 NSCompositeSourceOver);
    }
}
- (void)drawRect:(NSRect)dirtyRect {
    (void)dirtyRect;
    if (owner) [owner advanceScrollSpring];
    if (!surfaceColor || (!fadeLeading && !fadeTrailing)) return;
    NSRect b = [self bounds];
    CGFloat fw = MIN((CGFloat)LMSizeTabFade, NSWidth(b) * 0.25);
    if (fw < 2.0) return;
    BOOL fadeLeft = rtl ? fadeTrailing : fadeLeading;
    BOOL fadeRight = rtl ? fadeLeading : fadeTrailing;
    if (fadeLeft) [self drawFadeAtLeft:YES inBounds:b width:fw color:surfaceColor];
    if (fadeRight) [self drawFadeAtLeft:NO inBounds:b width:fw color:surfaceColor];
}
@end

@implementation LMTabDocumentView
- (id)initWithFrame:(NSRect)frame {
    if ((self = [super initWithFrame:frame])) {
        activeSlot = -1;
        hoveredSlot = -1;
        dropSlot = -1;
    }
    return self;
}
- (BOOL)isFlipped { return YES; }
- (BOOL)isOpaque { return NO; }
- (void)setDividerSlots:(NSUInteger)count
                 stride:(CGFloat)stride
                    gap:(CGFloat)gap
            activeIndex:(NSInteger)activeIndex
           hoveredIndex:(NSInteger)hoveredIndex
              dropIndex:(NSInteger)dropIndex
                    rtl:(BOOL)rtl
                palette:(LMPalette)colors {
    dividerCount = count;
    dividerStride = stride;
    dividerGap = gap;
    activeSlot = activeIndex;
    hoveredSlot = hoveredIndex;
    dropSlot = dropIndex;
    dividerRTL = rtl;
    dividerPalette = colors;
    [self setNeedsDisplay:YES];
}
- (void)drawRect:(NSRect)dirtyRect {
    (void)dirtyRect;
    if (dividerCount == 0 || dividerStride <= dividerGap) return;
    NSRect b = [self bounds];
    CGFloat tabW = MAX(0.0, dividerStride - dividerGap);
    if (dropSlot >= 0 && (NSUInteger)dropSlot < dividerCount && dropSlot != activeSlot) {
        CGFloat x = (CGFloat)dropSlot * dividerStride;
        NSRect logical = NSMakeRect(x, 0.0, tabW, NSHeight(b));
        NSRect slot = NSInsetRect(LMLogicalRect(b, logical, dividerRTL), LMStrokeFocus, LMStrokeFocus);
        if (!NSIsEmptyRect(slot)) {
            [[LMRawColor(dividerPalette.accentText) colorWithAlphaComponent:LMOpacityHover] setFill];
            [[NSBezierPath bezierPathWithRoundedRect:slot
                                             xRadius:LMRadiusControl
                                             yRadius:LMRadiusControl] fill];
        }
    }
    if (dividerCount < 2) return;
    CGFloat divH = MIN(14.0, MAX(6.0, NSHeight(b) - 2.0 * LMSpace2));
    CGFloat divY = round((NSHeight(b) - divH) * 0.5);
    [[LMRawColor(dividerPalette.border) colorWithAlphaComponent:0.55] setFill];
    for (NSUInteger i = 0; i + 1 < dividerCount; i++) {
        NSInteger idx = (NSInteger)i;
        if (idx == activeSlot || idx + 1 == activeSlot ||
            idx == hoveredSlot || idx + 1 == hoveredSlot ||
            idx == dropSlot || idx + 1 == dropSlot) {
            continue;
        }
        CGFloat center = (CGFloat)i * dividerStride + tabW + dividerGap * 0.5;
        NSRect logical = NSMakeRect(floor(center), divY, LMStrokeRule, divH);
        NSRectFillUsingOperation(LMLogicalRect(b, logical, dividerRTL), NSCompositeSourceOver);
    }
}
@end

@implementation LMTabScrollView
// The strip owns horizontal gestures even when all its tabs currently fit.
- (BOOL)lumenAllowsNavigationSwipeAt:(NSPoint)point { return NO; }
- (id)initWithFrame:(NSRect)frame {
    if ((self = [super initWithFrame:frame])) {
        [self setBorderType:NSNoBorder];
        [self setDrawsBackground:NO];
        [self setAutohidesScrollers:NO];
        [self setHasHorizontalScroller:NO];
        [self setHasVerticalScroller:NO];
        LMTabDocumentView *doc = [[[LMTabDocumentView alloc] initWithFrame:NSMakeRect(0, 0, NSWidth(frame), NSHeight(frame))] autorelease];
        [self setDocumentView:doc];
        fadeOverlay = [[LMTabFadeOverlay alloc] initWithFrame:[self bounds]];
        fadeOverlay->owner = self;
        fadeOverlay->surfaceColor = [LMColorHeaderBg() retain];
        [self addSubview:fadeOverlay positioned:NSWindowAbove relativeTo:nil];
    }
    return self;
}
- (void)dealloc {
    fadeOverlay->owner = nil;
    [fadeOverlay release];
    [fadeSurfaceColor release];
    [super dealloc];
}
- (BOOL)isOpaque { return NO; }
- (void)setDocumentView:(NSView *)view {
    [super setDocumentView:view];
    if (fadeOverlay) {
        [fadeOverlay retain];
        [fadeOverlay removeFromSuperview];
        [self addSubview:fadeOverlay positioned:NSWindowAbove relativeTo:nil];
        [fadeOverlay release];
        [self refreshFadeOverlay];
    }
}
- (void)tile {
    if (inTile) return;
    inTile = YES;
    [self setAutohidesScrollers:NO];
    [self setHasHorizontalScroller:NO];
    [self setHasVerticalScroller:NO];
    [super tile];
    NSRect b = [self bounds];
    NSClipView *clip = [self contentView];
    if (clip && !NSEqualRects([clip frame], b)) {
        [clip setFrame:b];
    }
    if (fadeOverlay) {
        if (!NSEqualRects([fadeOverlay frame], b)) {
            [fadeOverlay setFrame:b];
        }
        [self refreshFadeOverlay];
    }
    inTile = NO;
}
- (void)setFrame:(NSRect)frame {
    [super setFrame:frame];
    if (fadeOverlay) {
        NSRect b = [self bounds];
        if (!NSEqualRects([fadeOverlay frame], b)) [fadeOverlay setFrame:b];
        [self clampScrollOffset];
    }
}
- (void)setFrameSize:(NSSize)size {
    [super setFrameSize:size];
    if (fadeOverlay) {
        NSRect b = [self bounds];
        if (!NSEqualRects([fadeOverlay frame], b)) [fadeOverlay setFrame:b];
        [self clampScrollOffset];
    }
}
- (NSView *)hitTest:(NSPoint)point {
    NSView *hit = [super hitTest:point];
    if ([self isOverflowing]) return hit;
    return LMHeaderStripHit(self, hit);
}
- (void)setFadeSurfaceColor:(NSColor *)color {
    if (fadeSurfaceColor == color || [fadeSurfaceColor isEqual:color]) return;
    [fadeSurfaceColor release];
    fadeSurfaceColor = [color retain];
    [fadeOverlay->surfaceColor release];
    fadeOverlay->surfaceColor = [color retain];
    [fadeOverlay setNeedsDisplay:YES];
}
- (NSColor *)fadeSurfaceColor {
    return fadeSurfaceColor;
}
- (void)setRTL:(BOOL)flag {
    if (rtl == flag) return;
    rtl = flag;
    fadeOverlay->rtl = flag;
    if (!userPositioned && rtl) {
        [self setScrollOffset:[self maxScrollOffset] animated:NO];
        userPositioned = NO;
    } else {
        [self refreshFadeOverlay];
    }
}
- (BOOL)isRTL { return rtl; }
- (CGFloat)scrollOffset {
    return NSMinX([[self contentView] bounds]);
}
- (CGFloat)maxScrollOffset {
    NSView *doc = [self documentView];
    if (!doc) return 0.0;
    return MAX(0.0, NSWidth([doc frame]) - NSWidth([[self contentView] bounds]));
}
- (BOOL)isOverflowing {
    return [self maxScrollOffset] > 0.5;
}
- (BOOL)isScrollAnimating {
    return scrollAnimating && scrollSpring.end != 0;
}
- (BOOL)fadeLeadingVisible {
    return fadeOverlay->fadeLeading;
}
- (BOOL)fadeTrailingVisible {
    return fadeOverlay->fadeTrailing;
}
- (void)refreshFadeOverlay {
    CGFloat maxOff = [self maxScrollOffset];
    CGFloat cur = [self scrollOffset];
    BOOL canStart = (maxOff > 0.5) && (cur > 0.5);
    BOOL canEnd = (maxOff > 0.5) && (cur < maxOff - 0.5);
    BOOL lead = rtl ? canEnd : canStart;
    BOOL trail = rtl ? canStart : canEnd;
    if (fadeOverlay->fadeLeading != lead || fadeOverlay->fadeTrailing != trail || fadeOverlay->rtl != rtl) {
        fadeOverlay->fadeLeading = lead;
        fadeOverlay->fadeTrailing = trail;
        fadeOverlay->rtl = rtl;
        [fadeOverlay setNeedsDisplay:YES];
    }
}
- (void)applyRawOffset:(CGFloat)x {
    NSClipView *clip = [self contentView];
    NSRect visible = [clip bounds];
    CGFloat maxOff = [self maxScrollOffset];
    CGFloat clamped = MAX(0.0, MIN(maxOff, x));
    if (fabs(clamped - visible.origin.x) > 0.001) {
        [clip scrollToPoint:NSMakePoint(clamped, visible.origin.y)];
        [self reflectScrolledClipView:clip];
    }
    lastOrigin = [clip bounds].origin;
    remainder = NSMakePoint(clamped - lastOrigin.x, 0.0);
    [self refreshFadeOverlay];
}
- (void)cancelScrollAnimation {
    if (!scrollAnimating && !scrollSpring.end) return;
    scrollAnimating = NO;
    scrollSpring.end = 0;
    scrollSpring.velocity = 0;
    scrollSpring.value = [self scrollOffset];
    scrollSpring.destination = scrollSpring.value;
}
- (void)setScrollOffset:(CGFloat)x animated:(BOOL)animated {
    CGFloat maxOff = [self maxScrollOffset];
    CGFloat target = MAX(0.0, MIN(maxOff, x));
    userPositioned = YES;
    if (!animated || LMReducedMotion() || fabs(target - [self scrollOffset]) < 0.5) {
        scrollAnimating = NO;
        scrollSpring = (LMSpring){.value = target, .destination = target,
                                  .spec = LMSpringSpatialDefault, .quantum = 0.25};
        [self applyRawOffset:target];
        return;
    }
    NSTimeInterval now = LMMotionNow();
    if (!scrollAnimating) {
        scrollSpring.value = [self scrollOffset];
        scrollSpring.velocity = 0.0;
    }
    LMSpringTargetSpatial(&scrollSpring, target, now, LMSpringSpatialDefault, 0.25, NO);
    scrollAnimating = YES;
    LMRequestFrame(fadeOverlay, &scrollRequested);
    [fadeOverlay setNeedsDisplay:YES];
}
- (void)advanceScrollSpring {
    if (!scrollAnimating || !scrollSpring.end) return;
    NSTimeInterval now = LMMotionNow();
    BOOL moving = LMSpringAdvance(&scrollSpring, now);
    CGFloat maxOff = [self maxScrollOffset];
    if (scrollSpring.value < 0.0) {
        scrollSpring.value = 0.0;
        if (scrollSpring.velocity < 0.0) scrollSpring.velocity = 0.0;
    } else if (scrollSpring.value > maxOff) {
        scrollSpring.value = maxOff;
        if (scrollSpring.velocity > 0.0) scrollSpring.velocity = 0.0;
    }
    [self applyRawOffset:scrollSpring.value];
    if (moving) {
        LMRequestFrame(fadeOverlay, &scrollRequested);
    } else {
        scrollAnimating = NO;
        scrollSpring.end = 0;
    }
}
- (void)revealRect:(NSRect)rect animated:(BOOL)animated {
    CGFloat maxOff = [self maxScrollOffset];
    if (maxOff <= 0.5) {
        [self setScrollOffset:0.0 animated:NO];
        return;
    }
    CGFloat viewW = NSWidth([[self contentView] bounds]);
    CGFloat current = (scrollAnimating && scrollSpring.end) ? scrollSpring.destination : [self scrollOffset];
    CGFloat target = current;
    CGFloat pad = MIN((CGFloat)LMSizeTabFade, MAX(0.0, (viewW - NSWidth(rect)) * 0.5));
    if (NSMinX(rect) < target + pad) {
        target = NSMinX(rect) - pad;
    } else if (NSMaxX(rect) > target + viewW - pad) {
        target = NSMaxX(rect) - viewW + pad;
    }
    target = MAX(0.0, MIN(maxOff, target));
    if (fabs(target - current) > 0.5 || (!animated && fabs(target - [self scrollOffset]) > 0.5)) {
        [self setScrollOffset:target animated:animated];
    } else {
        [self refreshFadeOverlay];
    }
}
- (void)clampScrollOffset {
    CGFloat maxOff = [self maxScrollOffset];
    if (!userPositioned && rtl && maxOff > 0.5) {
        [self applyRawOffset:maxOff];
        return;
    }
    if (scrollAnimating && scrollSpring.end) {
        if (scrollSpring.destination > maxOff) scrollSpring.destination = maxOff;
        if (scrollSpring.value > maxOff) [self applyRawOffset:maxOff];
    } else {
        CGFloat cur = [self scrollOffset];
        if (cur > maxOff || cur < 0.0) {
            [self applyRawOffset:cur];
        }
    }
    [self refreshFadeOverlay];
}
- (void)mouseDown:(NSEvent *)event {
    [self cancelScrollAnimation];
    [super mouseDown:event];
}
- (void)scrollWheel:(NSEvent *)event {
    [self cancelScrollAnimation];
    CGFloat maxOff = [self maxScrollOffset];
    if (maxOff <= 0.5) {
        [self resetScroll];
        if (![event respondsToSelector:@selector(lumenIsMomentum)] || ![event lumenIsMomentum]) {
            [[self nextResponder] scrollWheel:event];
        }
        return;
    }

    NSClipView *clip = [self contentView];
    NSRect visible = [clip bounds];
    CGFloat scale = scrollTextScale > 0 ? scrollTextScale : 1.0;
    CGFloat delta = 0.0;
    if (![event respondsToSelector:@selector(lumenScrollSource)]) {
        CGFloat raw = ([event deltaX] != 0.0) ? [event deltaX] : [event deltaY];
        CGFloat step = MIN((CGFloat)LMScrollWheelStep * scale, NSWidth(visible) * (CGFloat)LMScrollWheelViewportCap);
        delta = raw * step;
    } else if ([event lumenIsMouseWheel]) {
        CGFloat dx = [event lumenDetentsX];
        CGFloat dy = [event lumenDetentsY];
        CGFloat raw = (dx != 0.0) ? dx : dy;
        CGFloat step = MIN((CGFloat)LMScrollWheelStep * scale, NSWidth(visible) * (CGFloat)LMScrollWheelViewportCap);
        delta = raw * step;
    } else {
        CGFloat dx = [event lumenSurfaceDeltaX];
        CGFloat dy = [event lumenSurfaceDeltaY];
        delta = (dx != 0.0) ? dx : dy;
    }

    CGFloat nextX = visible.origin.x;
    if (nextX == lastOrigin.x) nextX += remainder.x;
    nextX = MAX(0.0, MIN(maxOff, nextX - delta));
    userPositioned = YES;
    [clip scrollToPoint:NSMakePoint(nextX, visible.origin.y)];
    [self reflectScrolledClipView:clip];
    lastOrigin = [clip bounds].origin;
    remainder = NSMakePoint(nextX - lastOrigin.x, 0.0);
    [self refreshFadeOverlay];

    NSWindow *owner = [self window];
    if ([event respondsToSelector:@selector(lumenScrollSource)] &&
        ![event lumenIsMomentum] && [event lumenScrollSource] == 2 /* finger */ &&
        !([event modifierFlags] & (NSControlKeyMask | NSCommandKeyMask)) &&
        [owner respondsToSelector:@selector(lumenTrackScroll:at:)]) {
        [owner lumenTrackScroll:self at:[event locationInWindow]];
    }
}
- (CGFloat)autoscrollForDragPoint:(NSPoint)ptInScroll elapsed:(NSTimeInterval)dt {
    CGFloat maxOff = [self maxScrollOffset];
    if (dt <= 0.0 || maxOff <= 0.5) return 0.0;
    NSRect b = [self bounds];
    CGFloat edge = (CGFloat)LMDragEdgeWidth;
    CGFloat clampedDt = MIN(dt, 0.05);
    CGFloat speed = 0.0;
    if (ptInScroll.x < edge) {
        CGFloat factor = 1.0 - MAX(0.0, ptInScroll.x) / edge;
        speed = -(CGFloat)LMDragEdgeSpeedMax * factor;
    } else if (ptInScroll.x > NSWidth(b) - edge) {
        CGFloat factor = 1.0 - MAX(0.0, NSWidth(b) - ptInScroll.x) / edge;
        speed = (CGFloat)LMDragEdgeSpeedMax * factor;
    }
    if (fabs(speed) < 0.5) return 0.0;
    [self cancelScrollAnimation];
    userPositioned = YES;
    CGFloat before = [self scrollOffset];
    [self applyRawOffset:before + speed * clampedDt];
    return [self scrollOffset] - before;
}
@end

static LMTabScrollView *lmEnclosingTabScrollView(NSView *view) {
    for (NSView *cur = [view superview]; cur != nil; cur = [cur superview]) {
        if ([cur isKindOfClass:[LMTabScrollView class]]) {
            return (LMTabScrollView *)cur;
        }
    }
    return nil;
}

static void lmRevealControlInTabScroll(NSView *view) {
    LMTabScrollView *scroll = lmEnclosingTabScrollView(view);
    NSView *doc = scroll ? [scroll documentView] : nil;
    if (scroll && doc && [view isDescendantOf:doc]) {
        NSRect inDoc = [view convertRect:[view bounds] toView:doc];
        [scroll revealRect:inDoc animated:([[view window] isVisible] && !LMReducedMotion())];
    }
}

static BOOL lmTabTextStartsRTL(NSString *s) {
    NSUInteger n = [s length];
    for (NSUInteger i = 0; i < n; i++) {
        unichar c = [s characterAtIndex:i];
        if ((c >= 'A' && c <= 'Z') || (c >= 'a' && c <= 'z') || (c >= '0' && c <= '9')) return NO;
        if ((c >= 0x0590 && c <= 0x08FF) || (c >= 0xFB1D && c <= 0xFDFF) || (c >= 0xFE70 && c <= 0xFEFF))
            return YES;
    }
    return NO;
}

void LMDrawTabLabel(NSString *rawTitle, NSRect textRect, CGFloat restingWidth,
                    NSDictionary *attrs, NSColor *inkColor, BOOL rtl) {
    CGFloat boxW = NSWidth(textRect);
    if (![rawTitle length] || boxW < 1.0 || NSHeight(textRect) < 1.0) return;

    CGFloat fitW = MAX(0.0, boxW - 1.0);
    NSSize rawSz = [rawTitle sizeWithAttributes:attrs];
    if (rawSz.width <= fitW) {
        CGFloat tx = rtl ? MAX(NSMinX(textRect), NSMaxX(textRect) - rawSz.width) : NSMinX(textRect);
        [rawTitle drawAtPoint:NSMakePoint(round(tx), round(NSMidY(textRect) - rawSz.height * 0.5 - 0.5))
               withAttributes:attrs];
        return;
    }

    NSString *structured = LMTabLabelFitStructured(rawTitle, fitW, restingWidth, attrs);
    if (structured) {
        NSSize sz = [structured sizeWithAttributes:attrs];
        CGFloat tx = rtl ? MAX(NSMinX(textRect), NSMaxX(textRect) - sz.width) : NSMinX(textRect);
        [structured drawAtPoint:NSMakePoint(round(tx), round(NSMidY(textRect) - sz.height * 0.5 - 0.5))
                 withAttributes:attrs];
        return;
    }

    NSString *clean = LMTabLabelSanitize(rawTitle, NULL);
    if (![clean length]) return;
    NSUInteger cut = 0, cleanLen = [clean length];
    while (cut < cleanLen) {
        NSUInteger next = NSMaxRange([clean rangeOfComposedCharacterSequenceAtIndex:cut]);
        cut = next;
        if ([[clean substringToIndex:cut] sizeWithAttributes:attrs].width >= boxW + 16.0) break;
    }
    NSString *prefix = [clean substringToIndex:cut];
    NSSize sz = [prefix sizeWithAttributes:attrs];
    CGFloat ty = round(NSMidY(textRect) - sz.height * 0.5 - 0.5);
    BOOL textRTL = rtl && lmTabTextStartsRTL(prefix);
    CGFloat tx = textRTL ? round(NSMaxX(textRect) - sz.width) : round(NSMinX(textRect));
    CGFloat xMin = floor(NSMinX(textRect));
    CGFloat xMax = floor(NSMaxX(textRect));
    CGFloat spanW = xMax - xMin;
    if (spanW < 1.0) return;

    // Even if stripping a trailing "…" made clean slightly narrower than boxW,
    // rawTitle overflowed so we still fade the trailing edge to signal continuation.
    BOOL overflowsBox = (sz.width > fitW) || [rawTitle hasSuffix:@"…"];
    if (!overflowsBox) {
        CGFloat fitTx = rtl ? MAX(NSMinX(textRect), NSMaxX(textRect) - sz.width) : NSMinX(textRect);
        [prefix drawAtPoint:NSMakePoint(round(fitTx), ty) withAttributes:attrs];
        return;
    }

    CGFloat fadeW = MIN((CGFloat)LMSpace3, floor(spanW * 0.36));
    if (fadeW < 3.0) {
        [NSGraphicsContext saveGraphicsState];
        [NSBezierPath clipRect:textRect];
        [prefix drawAtPoint:NSMakePoint(tx, ty) withAttributes:attrs];
        [NSGraphicsContext restoreGraphicsState];
        return;
    }

    const NSInteger steps = 6;
    CGFloat baseAlpha = inkColor ? [inkColor alphaComponent] : 1.0;
    NSColor *baseInk = inkColor ?: [NSColor blackColor];
    NSMutableDictionary *sliceAttrs = [[attrs mutableCopy] autorelease];

    if (!textRTL) {
        CGFloat fadeStart = MAX(xMin, xMax - fadeW);
        if (fadeStart > xMin) {
            [NSGraphicsContext saveGraphicsState];
            [NSBezierPath clipRect:NSMakeRect(xMin, NSMinY(textRect), fadeStart - xMin, NSHeight(textRect))];
            [prefix drawAtPoint:NSMakePoint(tx, ty) withAttributes:attrs];
            [NSGraphicsContext restoreGraphicsState];
        }
        CGFloat fadeSpan = xMax - fadeStart;
        for (NSInteger i = 0; i < steps; i++) {
            CGFloat sx0 = round(fadeStart + (fadeSpan * (CGFloat)i) / (CGFloat)steps);
            CGFloat sx1 = round(fadeStart + (fadeSpan * (CGFloat)(i + 1)) / (CGFloat)steps);
            if (sx1 <= sx0) continue;
            CGFloat u = 1.0 - (((CGFloat)i + 0.5) / (CGFloat)steps);
            CGFloat alpha = u * u * (3.0 - 2.0 * u);
            [sliceAttrs setObject:[baseInk colorWithAlphaComponent:baseAlpha * alpha]
                           forKey:NSForegroundColorAttributeName];
            [NSGraphicsContext saveGraphicsState];
            [NSBezierPath clipRect:NSMakeRect(sx0, NSMinY(textRect), sx1 - sx0, NSHeight(textRect))];
            [prefix drawAtPoint:NSMakePoint(tx, ty) withAttributes:sliceAttrs];
            [NSGraphicsContext restoreGraphicsState];
        }
    } else {
        CGFloat fadeEnd = MIN(xMax, xMin + fadeW);
        if (xMax > fadeEnd) {
            [NSGraphicsContext saveGraphicsState];
            [NSBezierPath clipRect:NSMakeRect(fadeEnd, NSMinY(textRect), xMax - fadeEnd, NSHeight(textRect))];
            [prefix drawAtPoint:NSMakePoint(tx, ty) withAttributes:attrs];
            [NSGraphicsContext restoreGraphicsState];
        }
        CGFloat fadeSpan = fadeEnd - xMin;
        for (NSInteger i = 0; i < steps; i++) {
            CGFloat sx0 = round(xMin + (fadeSpan * (CGFloat)i) / (CGFloat)steps);
            CGFloat sx1 = round(xMin + (fadeSpan * (CGFloat)(i + 1)) / (CGFloat)steps);
            if (sx1 <= sx0) continue;
            CGFloat u = ((CGFloat)i + 0.5) / (CGFloat)steps;
            CGFloat alpha = u * u * (3.0 - 2.0 * u);
            [sliceAttrs setObject:[baseInk colorWithAlphaComponent:baseAlpha * alpha]
                           forKey:NSForegroundColorAttributeName];
            [NSGraphicsContext saveGraphicsState];
            [NSBezierPath clipRect:NSMakeRect(sx0, NSMinY(textRect), sx1 - sx0, NSHeight(textRect))];
            [prefix drawAtPoint:NSMakePoint(tx, ty) withAttributes:sliceAttrs];
            [NSGraphicsContext restoreGraphicsState];
        }
    }
}

@implementation LMTabItemButton
- (id)initWithFrame:(NSRect)frame {
    if ((self = [super initWithFrame:frame])) {
        itemScale = 1.0;
        reservesCloseSlot = YES;
        [self setDrawsSelectedBackground:NO];
    }
    return self;
}
- (void)dealloc {
    if ([closeControl isKindOfClass:[LMTabCloseButton class]] &&
        [(LMTabCloseButton *)closeControl ownerTab] == self) {
        [(LMTabCloseButton *)closeControl setOwnerTab:nil];
    }
    closeControl = nil;
    [super dealloc];
}
- (void)lumenClearTabCloseReference:(id)sender {
    if (closeControl == sender) closeControl = nil;
}
- (void)setDragDelegate:(id<LMTabStripDragDelegate>)delegate { dragDelegate = delegate; }
- (id<LMTabStripDragDelegate>)dragDelegate { return dragDelegate; }
- (void)setCloseControl:(LMBarButton *)control {
    if (closeControl == control) return;
    if ([closeControl isKindOfClass:[LMTabCloseButton class]] &&
        [(LMTabCloseButton *)closeControl ownerTab] == self) {
        [(LMTabCloseButton *)closeControl setOwnerTab:nil];
    }
    closeControl = control;
    if ([control isKindOfClass:[LMTabCloseButton class]]) {
        [(LMTabCloseButton *)control setOwnerTab:self];
    }
}
- (LMBarButton *)closeControl { return closeControl; }
- (BOOL)lumenIsTabSlotHovered {
    return hover || dragging;
}
- (BOOL)isCombinedSlotHovered {
    BOOL closeHover = [closeControl isKindOfClass:[LMTabCloseButton class]] &&
                      [(LMTabCloseButton *)closeControl isCloseHovered];
    return hover || dragging || closeHover;
}
- (void)lumenTabCloseStateDidChange {
    [self setNeedsDisplay:YES];
    if ([dragDelegate respondsToSelector:@selector(tabStripButton:hovered:)]) {
        [dragDelegate tabStripButton:self hovered:[self isCombinedSlotHovered]];
    }
}
- (void)setReservesCloseSlot:(BOOL)flag {
    if (reservesCloseSlot == flag) return;
    reservesCloseSlot = flag;
    [self setNeedsDisplay:YES];
}
- (BOOL)reservesCloseSlot { return reservesCloseSlot; }
- (void)setTextScale:(CGFloat)scale {
    CGFloat clamped = MAX(1.0, MIN(2.0, scale > 0 ? scale : 1.0));
    if (fabs(itemScale - clamped) < 0.001) return;
    itemScale = clamped;
    [self setNeedsDisplay:YES];
}
- (CGFloat)textScale { return itemScale; }
- (void)setPointerDown:(BOOL)down dragging:(BOOL)isDragging {
    if (pointerDown == down && dragging == isDragging) return;
    pointerDown = down;
    dragging = isDragging;
    if (closeControl) [closeControl setNeedsDisplay:YES];
    [self setNeedsDisplay:YES];
}
- (void)setDetaching:(BOOL)flag {
    if (detaching == flag) return;
    detaching = flag;
    [self setNeedsDisplay:YES];
}
- (BOOL)isDetaching { return detaching; }
- (BOOL)isMotionActive {
    return motion.press.end != 0 || motion.wash.end != 0 || motion.thumb.end != 0;
}
- (BOOL)cancelActiveDrag {
    if (!trackingDrag) return NO;
    cancelRequested = YES;
    detaching = NO;
    [self setPointerDown:NO dragging:NO];
    if (dragDelegate) [dragDelegate tabStripPreviewDropIndex:-1 forButton:self];
    return YES;
}
- (BOOL)becomeFirstResponder {
    BOOL ok = [super becomeFirstResponder];
    if (ok) {
        lmRevealControlInTabScroll(self);
        if (closeControl) [closeControl setNeedsDisplay:YES];
    }
    return ok;
}
- (BOOL)resignFirstResponder {
    BOOL ok = [super resignFirstResponder];
    if (closeControl) [closeControl setNeedsDisplay:YES];
    return ok;
}
- (void)mouseEntered:(NSEvent *)event {
    [super mouseEntered:event];
    if (closeControl) [closeControl setNeedsDisplay:YES];
    if ([dragDelegate respondsToSelector:@selector(tabStripButton:hovered:)]) {
        [dragDelegate tabStripButton:self hovered:[self isCombinedSlotHovered]];
    }
}
- (void)mouseExited:(NSEvent *)event {
    [super mouseExited:event];
    if (closeControl) [closeControl setNeedsDisplay:YES];
    if ([dragDelegate respondsToSelector:@selector(tabStripButton:hovered:)]) {
        [dragDelegate tabStripButton:self hovered:[self isCombinedSlotHovered]];
    }
}
- (NSMenu *)lumenContextMenuForEvent:(NSEvent *)event {
    NSMenu *m = [self menuForEvent:event];
    return m ?: [super lumenContextMenuForEvent:event];
}
- (void)otherMouseDown:(NSEvent *)event {
    if ([event buttonNumber] == 2 && [self isEnabled] &&
        closeControl && ![closeControl isHidden] && [closeControl isEnabled]) {
        [closeControl sendAction:[closeControl action] to:[closeControl target]];
        return;
    }
    [super otherMouseDown:event];
}
- (void)mouseDown:(NSEvent *)event {
    if (![self isEnabled]) return;
    if (!dragDelegate || ![self window]) {
        [super mouseDown:event];
        return;
    }
    if ([dragDelegate respondsToSelector:@selector(tabStripCanInteractWithButton:)] &&
        ![dragDelegate tabStripCanInteractWithButton:self]) {
        return;
    }

    LMTabScrollView *scroll = [dragDelegate tabStripScrollViewForButton:self];
    NSView *docView = scroll ? [scroll documentView] : [self superview];
    NSView *stripView = scroll ? ([scroll superview] ?: scroll) : [self superview];
    [scroll cancelScrollAnimation];

    NSPoint startWin = [event locationInWindow];
    NSPoint startInStrip = stripView ? [stripView convertPoint:startWin fromView:nil] : startWin;
    BOOL canReorder = ![dragDelegate respondsToSelector:@selector(tabStripCanReorderButton:)] ||
                      [dragDelegate tabStripCanReorderButton:self];
    BOOL canDetach = [dragDelegate respondsToSelector:@selector(tabStripCanDetachButton:)] &&
                     [dragDelegate tabStripCanDetachButton:self] &&
                     [dragDelegate respondsToSelector:@selector(tabStripDetachButton:)];

    trackingDrag = YES;
    cancelRequested = NO;
    [self setPointerDown:YES dragging:NO];
    [self setDetaching:NO];
    [[self window] displayIfNeeded];

    BOOL draggingNow = NO;
    BOOL detachingNow = NO;
    BOOL canceled = NO;
    NSInteger dropSlot = -1;
    NSTimeInterval lastTick = LMMotionNow();

    while (trackingDrag) {
        if (cancelRequested) {
            canceled = YES;
            break;
        }
        BOOL animating = !LMReducedMotion() && ([self isMotionActive] || (scroll && [scroll isScrollAnimating]));
        BOOL edgeScroll = draggingNow && !detachingNow && scroll && [scroll isOverflowing];
        NSDate *limit = (animating || edgeScroll)
            ? [NSDate dateWithTimeIntervalSinceNow:1.0 / 60.0]
            : [NSDate distantFuture];
        NSEvent *next = [[self window] nextEventMatchingMask:(NSLeftMouseDraggedMask | NSLeftMouseUpMask | NSKeyDownMask)
                                                   untilDate:limit
                                                      inMode:NSEventTrackingRunLoopMode
                                                     dequeue:YES];
        NSTimeInterval now = LMMotionNow();
        NSTimeInterval dt = now - lastTick;
        lastTick = now;

        if (!next) {
            if (edgeScroll && scroll && docView) {
                NSPoint curWin = [[self window] mouseLocationOutsideOfEventStream];
                NSPoint ptInScroll = [scroll convertPoint:curWin fromView:nil];
                if (fabs([scroll autoscrollForDragPoint:ptInScroll elapsed:dt]) > 0.1) {
                    NSPoint ptInDoc = [docView convertPoint:curWin fromView:nil];
                    dropSlot = LMTabSlotAtPoint([docView bounds], ptInDoc,
                                                [dragDelegate tabStripStrideForButton:self],
                                                [dragDelegate tabStripCountForButton:self],
                                                [scroll isRTL]);
                    [dragDelegate tabStripPreviewDropIndex:dropSlot forButton:self];
                }
            }
            if (animating) {
                [self setNeedsDisplay:YES];
                [[self window] displayIfNeeded];
            }
            continue;
        }
        if ([next type] == NSKeyDown) {
            if ([[next charactersIgnoringModifiers] isEqual:@"\033"]) {
                canceled = YES;
                detachingNow = NO;
                dropSlot = -1;
                [self setDetaching:NO];
                [dragDelegate tabStripPreviewDropIndex:-1 forButton:self];
                break;
            }
            continue;
        }
        NSPoint curWin = [next locationInWindow];
        NSPoint ptInStrip = stripView ? [stripView convertPoint:curWin fromView:nil] : curWin;
        CGFloat dist = hypot(curWin.x - startWin.x, curWin.y - startWin.y);
        if ((canReorder || canDetach) && (draggingNow || dist >= LMDragThreshold)) {
            draggingNow = YES;
            [self setPointerDown:YES dragging:YES];
            detachingNow = canDetach && (fabs(ptInStrip.y - startInStrip.y) > LMSizeHeader);
            [self setDetaching:detachingNow];
            if (detachingNow || !canReorder) {
                dropSlot = -1;
                [dragDelegate tabStripPreviewDropIndex:-1 forButton:self];
            } else if (docView) {
                if (scroll) {
                    NSPoint ptInScroll = [scroll convertPoint:curWin fromView:nil];
                    [scroll autoscrollForDragPoint:ptInScroll elapsed:dt];
                }
                BOOL inBand = !stripView || NSPointInRect(ptInStrip, NSInsetRect([stripView bounds], 0, -LMSizeHeader));
                NSPoint ptInDoc = [docView convertPoint:curWin fromView:nil];
                dropSlot = inBand
                    ? LMTabSlotAtPoint([docView bounds], ptInDoc,
                                       [dragDelegate tabStripStrideForButton:self],
                                       [dragDelegate tabStripCountForButton:self],
                                       scroll ? [scroll isRTL] : LMViewIsRTL(self))
                    : -1;
                [dragDelegate tabStripPreviewDropIndex:dropSlot forButton:self];
            }
        }
        if ([next type] == NSLeftMouseUp) {
            trackingDrag = NO;
            [self setPointerDown:NO dragging:NO];
            [self setDetaching:NO];
            [dragDelegate tabStripPreviewDropIndex:-1 forButton:self];
            if (canceled || cancelRequested) {
                break;
            }
            if (!draggingNow) {
                NSPoint ptLocal = [self convertPoint:curWin fromView:nil];
                if (NSPointInRect(ptLocal, [self bounds])) {
                    LMControlActivate(&motion, self);
                    [self sendAction:[self action] to:[self target]];
                }
            } else if (detachingNow && [dragDelegate respondsToSelector:@selector(tabStripDetachButton:)]) {
                [dragDelegate tabStripDetachButton:self];
            } else if (canReorder && dropSlot >= 0) {
                [dragDelegate tabStripMoveButton:self toIndex:(NSUInteger)dropSlot];
            }
            break;
        }
    }
    trackingDrag = NO;
    cancelRequested = NO;
    [self setPointerDown:NO dragging:NO];
    [self setDetaching:NO];
}
- (CGFloat)leadingSlotWidthForScale:(CGFloat)scale {
    CGFloat s = scale > 0 ? scale : 1.0;
    if (barIcon >= 0 && dirty) return round(34.0 * s);
    if (barIcon >= 0) return round(28.0 * s);
    if (dirty) return round((CGFloat)LMSpace5 * s);
    return round((CGFloat)LMSpace3 * s);
}
- (void)drawLeadingInRect:(NSRect)slot
                  palette:(LMPalette)colors
                    scale:(CGFloat)scale
                    press:(CGFloat)press
                      rtl:(BOOL)rtl {
    CGFloat s = scale > 0 ? scale : 1.0;
    unsigned inkHex = ![self isEnabled] ? colors.disabledText : (marked ? colors.accentText : colors.mutedStrong);
    if (barIcon >= 0) {
        CGFloat iconScale = 1.0 - (LMReducedMotion() ? 0.0 : LMSpringCompression * press);
        CGFloat side = round(15.0 * s) * iconScale;
        CGFloat pad = round(9.0 * s);
        CGFloat cx = rtl ? (NSMaxX(slot) - pad - side * 0.5) : (NSMinX(slot) + pad + side * 0.5);
        NSRect iconBox = NSMakeRect(cx - side * 0.5, NSMidY(slot) - side * 0.5, side, side);
        LMDrawIcon((LMIcon)barIcon, iconBox, LMRawColor(inkHex), rtl);
        if (dirty) {
            CGFloat dot = round(6.0 * s);
            CGFloat dx = rtl ? (NSMinX(slot) + round(2.0 * s)) : (NSMaxX(slot) - dot - round(3.0 * s));
            [LMRawColor(colors.accentText) setFill];
            [[NSBezierPath bezierPathWithOvalInRect:NSMakeRect(dx, round(NSMidY(slot) - dot * 0.5), dot, dot)] fill];
        }
    } else if (dirty) {
        CGFloat dot = round(6.0 * s);
        CGFloat cx = rtl ? (NSMaxX(slot) - round((CGFloat)LMSpace2 * s) - dot) : (NSMinX(slot) + round((CGFloat)LMSpace2 * s));
        [LMRawColor(colors.accentText) setFill];
        [[NSBezierPath bezierPathWithOvalInRect:NSMakeRect(cx, round(NSMidY(slot) - dot * 0.5), dot, dot)] fill];
    }
}
- (void)drawRect:(NSRect)dirtyRect {
    (void)dirtyRect;
    NSRect box = [self bounds];
    CGFloat s = itemScale > 0 ? itemScale : 1.0;
    if (detaching) {
        NSRect pill = NSInsetRect(box, 1.0, 2.0);
        NSBezierPath *path = [NSBezierPath bezierPathWithRoundedRect:pill
                                                             xRadius:LMRadiusControlSelected
                                                             yRadius:LMRadiusControlSelected];
        [LMRawColor(palette.accentSoft) setFill];
        [path fill];
        [LMRawColor(palette.accentBorder) setStroke];
        [path setLineWidth:LMStrokeRule];
        [path stroke];
        NSDictionary *attrs = [NSDictionary dictionaryWithObjectsAndKeys:
            LMFont([[self font] pointSize], YES), NSFontAttributeName,
            LMRawColor(palette.accentText), NSForegroundColorAttributeName, nil];
        NSString *label = LMFit(@"New Window", MAX(0.0, NSWidth(pill) - LMSpace2), attrs);
        NSSize sz = [label sizeWithAttributes:attrs];
        [label drawAtPoint:NSMakePoint(round(NSMidX(pill) - sz.width * 0.5),
                                       round(NSMidY(pill) - sz.height * 0.5))
            withAttributes:attrs];
        return;
    }

    BOOL enabled = [self isEnabled];
    BOOL rtl = LMViewIsRTL(self);
    BOOL down = held || pointerDown || [[self cell] isHighlighted];
    BOOL slotHover = [self isCombinedSlotHovered];
    LMControlUpdate(&motion, self, enabled, slotHover, down, marked);

    NSRect face = NSInsetRect(box, 1.0, 2.0);
    CGFloat press = MAX(0.0, motion.press.value);
    CGFloat baseRadius = marked ? LMRadiusControlSelected : LMRadiusControl;
    CGFloat activeRadius = marked ? LMRadiusControl : LMRadiusControlPressed;
    CGFloat radius = LMInterpolateRadius(baseRadius, activeRadius, press);
    NSBezierPath *facePath = [NSBezierPath bezierPathWithRoundedRect:face xRadius:radius yRadius:radius];
    if (dragging || (!marked && motion.wash.value > 0.0) || (marked && down && motion.wash.value > 0.0)) {
        CGFloat wash = dragging ? MAX(motion.wash.value, LMOpacityHover * 1.5) : motion.wash.value;
        if (wash > 0.0) {
            [[LMRawColor(palette.ink) colorWithAlphaComponent:wash] setFill];
            [facePath fill];
        }
    }
    if ([[self window] isKeyWindow] && [[self window] firstResponder] == self) {
        [LMRawColor(palette.accentText) setStroke];
        [facePath setLineWidth:LMStrokeFocus];
        [facePath stroke];
    }

    CGFloat leadSlot = [self leadingSlotWidthForScale:s];
    CGFloat trailPad = round((CGFloat)LMSpace3 * s);
    BOOL hasClose = reservesCloseSlot && closeControl && ![closeControl isHidden];
    CGFloat fullCloseReserve = hasClose ? (MAX((CGFloat)LMSizeTarget, round(30.0 * s)) + 2.0) : trailPad;
    CGFloat reveal = !hasClose ? 0.0
        : ([closeControl isKindOfClass:[LMTabCloseButton class]]
            ? [(LMTabCloseButton *)closeControl closeRevealProgress]
            : 1.0);
    CGFloat closeReserve = LMInterpolateRadius(trailPad, fullCloseReserve, reveal);
    CGFloat restingReserve = (marked && hasClose) ? fullCloseReserve : trailPad;
    CGFloat restingWidth = MAX(0.0, NSWidth(box) - leadSlot - restingReserve - 1.0);
    NSRect leadRect = LMLogicalRect(box, NSMakeRect(0.0, 0.0, leadSlot, NSHeight(box)), rtl);
    [self drawLeadingInRect:leadRect palette:palette scale:s press:press rtl:rtl];

    unsigned inkHex = !enabled ? palette.disabledText : (marked ? palette.accentText : palette.mutedStrong);
    NSRect textRect = LMLogicalRect(box,
        NSMakeRect(leadSlot, 0.0, MAX(0.0, NSWidth(box) - leadSlot - closeReserve), NSHeight(box)), rtl);
    int weight = marked ? LMTypeSemiBoldWeight
        : (enabled && (slotHover || down) ? LMTypeMediumWeight : LMTypeRegularWeight);
    NSFont *font = LMFontWeight([[self font] pointSize], weight);
    NSColor *inkColor = LMRawColor(inkHex);
    NSDictionary *attrs = [NSDictionary dictionaryWithObjectsAndKeys:
        font, NSFontAttributeName,
        inkColor, NSForegroundColorAttributeName, nil];
    NSString *title = [self title] ?: @"";
    LMDrawTabLabel(title, textRect, restingWidth, attrs, inkColor, rtl);
}
@end

@implementation LMTabCloseButton
- (id)initWithFrame:(NSRect)frame {
    if ((self = [super initWithFrame:frame])) {
        closeScale = 1.0;
        [self setIcon:LMIconClose];
    }
    return self;
}
- (void)dealloc {
    if (ownerTab && [ownerTab respondsToSelector:@selector(lumenClearTabCloseReference:)]) {
        [ownerTab lumenClearTabCloseReference:self];
    }
    ownerTab = nil;
    [super dealloc];
}
- (void)setOwnerTab:(LMBarButton *)tabButton {
    ownerTab = tabButton;
}
- (LMBarButton *)ownerTab {
    return ownerTab;
}
- (BOOL)isCloseHovered {
    return hover || held || [[self cell] isHighlighted];
}
- (BOOL)isCloseInteractive {
    if ([self isHidden] || ![self isEnabled]) return NO;
    if (tabActive || [self isCloseHovered]) return YES;
    if (ownerTab && [ownerTab respondsToSelector:@selector(lumenIsTabSlotHovered)] &&
        [ownerTab lumenIsTabSlotHovered]) {
        return YES;
    }
    NSWindow *win = [self window];
    if (win && [win isKeyWindow]) {
        NSResponder *fr = [win firstResponder];
        if (fr == self || (ownerTab && fr == ownerTab)) return YES;
    }
    return NO;
}
- (void)syncCloseReveal {
    CGFloat target = [self isCloseInteractive] ? 1.0 : 0.0;
    NSTimeInterval now = LMMotionNow();
    BOOL snap = !revealInitialized || LMReducedMotion() || ![[self window] isVisible];
    if (!revealInitialized || fabs(revealSpring.destination - target) > 0.001 || snap) {
        LMSpringTargetSpec(&revealSpring, target, now, LMSpringEffectsFast, snap);
        revealInitialized = YES;
    }
    if (LMSpringAdvance(&revealSpring, now)) {
        LMRequestFrame(self, &revealRequested);
        if (ownerTab) [ownerTab setNeedsDisplay:YES];
    }
}
- (CGFloat)closeRevealProgress {
    [self syncCloseReveal];
    return (CGFloat)lmClamp01(revealSpring.value);
}
- (NSView *)hitTest:(NSPoint)point {
    CGFloat progress = revealInitialized ? (CGFloat)lmClamp01(revealSpring.value) : 0.0;
    if (![self isCloseInteractive] && progress < 0.35) {
        return nil;
    }
    return [super hitTest:point];
}
- (BOOL)becomeFirstResponder {
    BOOL ok = [super becomeFirstResponder];
    if (ok) {
        lmRevealControlInTabScroll(self);
        if (ownerTab) [ownerTab setNeedsDisplay:YES];
    }
    return ok;
}
- (BOOL)resignFirstResponder {
    BOOL ok = [super resignFirstResponder];
    if (ownerTab) [ownerTab setNeedsDisplay:YES];
    return ok;
}
- (void)mouseEntered:(NSEvent *)event {
    [super mouseEntered:event];
    if (ownerTab && [ownerTab respondsToSelector:@selector(lumenTabCloseStateDidChange)]) {
        [ownerTab lumenTabCloseStateDidChange];
    } else if (ownerTab) {
        [ownerTab setNeedsDisplay:YES];
    }
}
- (void)mouseExited:(NSEvent *)event {
    [super mouseExited:event];
    if (ownerTab && [ownerTab respondsToSelector:@selector(lumenTabCloseStateDidChange)]) {
        [ownerTab lumenTabCloseStateDidChange];
    } else if (ownerTab) {
        [ownerTab setNeedsDisplay:YES];
    }
}
- (void)setTabActive:(BOOL)active {
    if (tabActive == active) return;
    tabActive = active;
    if (![[self window] isVisible] || LMReducedMotion() || !revealInitialized) {
        CGFloat v = [self isCloseInteractive] ? 1.0 : 0.0;
        revealSpring = (LMSpring){.value = v, .destination = v, .spec = LMSpringEffectsFast};
        revealInitialized = YES;
    }
    if (ownerTab) [ownerTab setNeedsDisplay:YES];
    [self setNeedsDisplay:YES];
}
- (BOOL)isTabActive { return tabActive; }
- (void)setTextScale:(CGFloat)scale {
    CGFloat clamped = MAX(1.0, MIN(2.0, scale > 0 ? scale : 1.0));
    if (fabs(closeScale - clamped) < 0.001) return;
    closeScale = clamped;
    [self setNeedsDisplay:YES];
}
- (void)otherMouseDown:(NSEvent *)event {
    if ([event buttonNumber] == 2 && [self isEnabled]) {
        [self sendAction:[self action] to:[self target]];
        return;
    }
    [super otherMouseDown:event];
}
- (void)drawRect:(NSRect)dirtyRect {
    (void)dirtyRect;
    NSRect box = [self bounds];
    BOOL enabled = [self isEnabled];
    LMControlUpdate(&motion, self, enabled, hover, held || [[self cell] isHighlighted], NO);
    CGFloat reveal = [self closeRevealProgress];
    if (reveal <= 0.005) return;
    CGFloat s = closeScale > 0 ? closeScale : 1.0;
    CGFloat press = MAX(0.0, motion.press.value);
    CGFloat badgeSide = MIN(MIN(NSWidth(box), NSHeight(box)) - 2.0, round(20.0 * s));
    if (badgeSide < 8.0) return;
    NSRect badge = NSMakeRect(round(NSMidX(box) - badgeSide * 0.5),
                              round(NSMidY(box) - badgeSide * 0.5),
                              badgeSide, badgeSide);
    CGFloat hoverT = enabled ? MAX(0.0, MIN(1.0, motion.wash.value / MAX(0.01, LMOpacityHover))) : 0.0;
    if (motion.wash.value > 0.005 && enabled) {
        NSBezierPath *pill = [NSBezierPath bezierPathWithRoundedRect:badge
                                                             xRadius:badgeSide * 0.5
                                                             yRadius:badgeSide * 0.5];
        [[LMRawColor(palette.critical) colorWithAlphaComponent:MIN(0.24, motion.wash.value * 1.45) * reveal] setFill];
        [pill fill];
    }
    if ([[self window] isKeyWindow] && [[self window] firstResponder] == self) {
        NSBezierPath *ring = [NSBezierPath bezierPathWithRoundedRect:badge
                                                             xRadius:badgeSide * 0.5
                                                             yRadius:badgeSide * 0.5];
        [[LMRawColor(palette.accentText) colorWithAlphaComponent:reveal] setStroke];
        [ring setLineWidth:LMStrokeFocus];
        [ring stroke];
    }
    NSColor *glyphColor;
    if (!enabled) {
        glyphColor = [LMRawColor(palette.disabledText) colorWithAlphaComponent:reveal];
    } else if (hoverT > 0.02) {
        glyphColor = [LMRawColor(LMMixHex(tabActive ? palette.accentText : palette.ink,
                                          palette.critical, hoverT))
                      colorWithAlphaComponent:(0.85 + 0.15 * hoverT) * reveal];
    } else if (tabActive) {
        glyphColor = [LMRawColor(palette.accentText) colorWithAlphaComponent:0.80 * reveal];
    } else {
        glyphColor = [LMRawColor(palette.mutedStrong) colorWithAlphaComponent:0.72 * reveal];
    }
    CGFloat iconScale = 1.0 - (LMReducedMotion() ? 0.0 : LMSpringCompression * press);
    CGFloat glyphSide = round(13.5 * s) * iconScale;
    NSRect iconBox = NSMakeRect(NSMidX(badge) - glyphSide * 0.5,
                                NSMidY(badge) - glyphSide * 0.5,
                                glyphSide, glyphSide);
    LMDrawIcon(LMIconClose, iconBox, glyphColor, LMViewIsRTL(self));
}
@end

@implementation LMTabOverflowButton
- (NSUInteger)tabCount { return tabCount; }
- (BOOL)isOverflowing { return overflowing; }
- (CGFloat)preferredWidthForScale:(CGFloat)scale {
    CGFloat s = MAX(1.0, MIN(2.0, scale > 0 ? scale : 1.0));
    CGFloat side = MAX((CGFloat)LMSizeTarget, ceil(LMTypeActionHeight * s) + (CGFloat)LMSpace2);
    if (!overflowing) return side;
    NSString *countStr = [NSString stringWithFormat:@"%lu", (unsigned long)tabCount];
    NSDictionary *attrs = [NSDictionary dictionaryWithObject:LMFontWeight(LMTypeCaptionSize * s, LMTypeSemiBoldWeight)
                                                      forKey:NSFontAttributeName];
    CGFloat textW = ceil(LMMeasureTabularString(countStr, attrs).width);
    CGFloat chevronW = round(12.0 * s);
    return MAX(side, textW + chevronW + LMSpace1 + 2.0 * LMSpace2);
}
- (void)configureTabCount:(NSUInteger)count
              overflowing:(BOOL)isOverflowing
                   active:(BOOL)active
                  palette:(LMPalette)colors
                textScale:(CGFloat)scale {
    tabCount = count;
    overflowing = isOverflowing;
    textScale = MAX(1.0, MIN(2.0, scale > 0 ? scale : 1.0));
    [self setOutlined:overflowing];
    [self setTonal:!overflowing];
    [self setIcon:overflowing ? -1 : LMIconChevronDown];
    NSString *name = overflowing
        ? [NSString stringWithFormat:@"All Tabs (%lu)", (unsigned long)count]
        : @"All Tabs";
    [self configure:name label:@"" selected:active palette:colors];
    [self setNeedsDisplay:YES];
}
- (void)drawRect:(NSRect)dirtyRect {
    [super drawRect:dirtyRect];
    if (!overflowing) return;
    NSRect box = [self bounds];
    BOOL enabled = [self isEnabled];
    BOOL rtl = LMViewIsRTL(self);
    CGFloat press = MAX(0.0, motion.press.value);
    CGFloat iconScale = 1.0 - (LMReducedMotion() ? 0.0 : LMSpringCompression * press);
    BOOL activeState = marked || menuOpen;
    unsigned ink = !enabled ? palette.disabledText : (activeState ? palette.accentText : palette.ink);
    NSString *countStr = [NSString stringWithFormat:@"%lu", (unsigned long)tabCount];
    NSFont *font = LMFontWeight(LMTypeCaptionSize * textScale, LMTypeSemiBoldWeight);
    NSDictionary *attrs = [NSDictionary dictionaryWithObjectsAndKeys:
        font, NSFontAttributeName, LMRawColor(ink), NSForegroundColorAttributeName, nil];
    NSSize textSize = LMMeasureTabularString(countStr, attrs);
    CGFloat chevronSide = round(12.0 * textScale);
    CGFloat gap = 2.0;
    CGFloat totalW = textSize.width + gap + chevronSide;
    CGFloat startX = round(NSMidX(box) - totalW * 0.5);
    NSRect textRect = LMLogicalRect(box,
        NSMakeRect(startX, round(NSMidY(box) - textSize.height * 0.5), textSize.width, textSize.height), rtl);
    LMDrawTabularString(countStr, textRect.origin, attrs);
    CGFloat drawSide = chevronSide * iconScale;
    NSRect chevronSlot = LMLogicalRect(box,
        NSMakeRect(startX + textSize.width + gap, round(NSMidY(box) - chevronSide * 0.5), chevronSide, chevronSide), rtl);
    NSRect iconBox = NSMakeRect(NSMidX(chevronSlot) - drawSide * 0.5,
                                NSMidY(chevronSlot) - drawSide * 0.5,
                                drawSide, drawSide);
    LMDrawAnimatedIcon(LMIconChevronDown, iconBox, LMRawColor(ink), rtl, [self symbolProgress], 0.0);
}
@end
