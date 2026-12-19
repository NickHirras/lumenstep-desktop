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
    for (NSInteger i = 0; i < steps; i++) {
        CGFloat t = ((CGFloat)i + 0.5) / (CGFloat)steps;
        CGFloat u = left ? (1.0 - t) : t;
        CGFloat alpha = u * u * (3.0 - 2.0 * u);
        if (alpha <= 0.005) continue;
        CGFloat x0 = floor(startX + (CGFloat)i * sliceW);
        CGFloat x1 = ceil(startX + (CGFloat)(i + 1) * sliceW);
        [[base colorWithAlphaComponent:alpha * [base alphaComponent]] setFill];
        NSRectFillUsingOperation(NSMakeRect(x0, 0.0, MAX(1.0, x1 - x0), NSHeight(bounds)),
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

@implementation LMTabOverflowButton
- (NSUInteger)tabCount { return tabCount; }
- (BOOL)isOverflowing { return overflowing; }
- (CGFloat)preferredWidthForScale:(CGFloat)scale {
    CGFloat s = MAX(1.0, MIN(2.0, scale > 0 ? scale : 1.0));
    CGFloat side = MAX((CGFloat)LMSizeTarget, ceil(LMTypeActionHeight * s) + (CGFloat)LMSpace2);
    if (!overflowing) return side;
    NSString *countStr = [NSString stringWithFormat:@"%lu", (unsigned long)tabCount];
    NSDictionary *attrs = [NSDictionary dictionaryWithObject:LMFont(LMTypeCaptionSize * s, YES)
                                                      forKey:NSFontAttributeName];
    CGFloat textW = ceil([countStr sizeWithAttributes:attrs].width);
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
    unsigned ink = !enabled ? palette.disabledText : (marked ? palette.accentText : palette.ink);
    NSString *countStr = [NSString stringWithFormat:@"%lu", (unsigned long)tabCount];
    NSFont *font = LMFont(LMTypeCaptionSize * textScale, YES);
    NSDictionary *attrs = [NSDictionary dictionaryWithObjectsAndKeys:
        font, NSFontAttributeName, LMRawColor(ink), NSForegroundColorAttributeName, nil];
    NSSize textSize = [countStr sizeWithAttributes:attrs];
    CGFloat chevronSide = round(12.0 * textScale);
    CGFloat gap = 2.0;
    CGFloat totalW = textSize.width + gap + chevronSide;
    CGFloat startX = round(NSMidX(box) - totalW * 0.5);
    NSRect textRect = LMLogicalRect(box,
        NSMakeRect(startX, round(NSMidY(box) - textSize.height * 0.5), textSize.width, textSize.height), rtl);
    [countStr drawAtPoint:textRect.origin withAttributes:attrs];
    CGFloat drawSide = chevronSide * iconScale;
    NSRect chevronSlot = LMLogicalRect(box,
        NSMakeRect(startX + textSize.width + gap, round(NSMidY(box) - chevronSide * 0.5), chevronSide, chevronSide), rtl);
    NSRect iconBox = NSMakeRect(NSMidX(chevronSlot) - drawSide * 0.5,
                                NSMidY(chevronSlot) - drawSide * 0.5,
                                drawSide, drawSide);
    LMDrawIcon(LMIconChevronDown, iconBox, LMRawColor(ink), rtl);
}
@end
