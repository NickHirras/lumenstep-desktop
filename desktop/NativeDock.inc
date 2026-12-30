// SPDX-License-Identifier: GPL-2.0-or-later
#import "../kit/LumenTypeToFind.h"
// All distances are in logical points. Preserve position and velocity when
// crossing more than one slot or reversing a drag before a frame finishes.
static void drawDockPlayGlyph(CGFloat cx, CGFloat cy, NSColor *color) {
    NSBezierPath *tri = [NSBezierPath bezierPath];
    [tri moveToPoint:NSMakePoint(cx - 2.3, cy + 3.6)];
    [tri lineToPoint:NSMakePoint(cx + 3.4, cy)];
    [tri lineToPoint:NSMakePoint(cx - 2.3, cy - 3.6)];
    [tri closePath];
    [color setFill];
    [tri fill];
}

static void drawDockGearGlyph(CGFloat cx, CGFloat cy, NSColor *color) {
    const double outerR = 4.3, innerR = 3.0, holeR = 1.4;
    const int teeth = 6;
    const double step = (2.0 * M_PI) / teeth;
    NSBezierPath *gear = [NSBezierPath bezierPath];
    [gear setWindingRule:NSEvenOddWindingRule];
    for (int i = 0; i < teeth; i++) {
        double a0 = i * step;
        double fracs[4] = {0.0, 0.22, 0.48, 0.70};
        double rads[4] = {innerR, outerR, outerR, innerR};
        for (int j = 0; j < 4; j++) {
            double ang = M_PI_2 - (a0 + fracs[j] * step);
            NSPoint pt = NSMakePoint(cx + rads[j] * cos(ang), cy + rads[j] * sin(ang));
            if (i == 0 && j == 0) [gear moveToPoint:pt];
            else [gear lineToPoint:pt];
        }
    }
    [gear closePath];
    [gear moveToPoint:NSMakePoint(cx + holeR, cy)];
    [gear appendBezierPathWithOvalInRect:NSMakeRect(cx - holeR, cy - holeR, holeR * 2.0, holeR * 2.0)];
    [color setFill];
    [gear fill];
}

static void drawDockActivityBadge(NSRect iconRect, NSDictionary *item, NSColor *plateBg,
                                  NSColor *inkColor, NSColor *accentColor) {
    NSString *badge = [item objectForKey:@"activityBadge"];
    if (![badge isKindOfClass:[NSString class]] || ![badge length]) return;
    // Dock view is unflipped (y=0 at bottom): lower-leading corner is (minX, minY).
    CGFloat r = (CGFloat)LMSizeDockActivityBadge * 0.5;
    CGFloat cx = NSMinX(iconRect) + 7.0;
    CGFloat cy = NSMinY(iconRect) + 7.0;

    [[plateBg colorWithAlphaComponent:0.96] setFill];
    [[NSBezierPath bezierPathWithOvalInRect:NSMakeRect(cx - (r + 1.2), cy - (r + 1.2),
                                                        (r + 1.2) * 2.0, (r + 1.2) * 2.0)] fill];
    [[plateBg colorWithAlphaComponent:1.0] setFill];
    [[NSBezierPath bezierPathWithOvalInRect:NSMakeRect(cx - r, cy - r, r * 2.0, r * 2.0)] fill];

    id progObj = [item objectForKey:@"activityProgress"];
    if ([progObj isKindOfClass:[NSNumber class]]) {
        double p = MAX(0.0, MIN(1.0, [progObj doubleValue]));
        CGFloat ringR = r - 1.0;
        NSBezierPath *track = [NSBezierPath bezierPathWithOvalInRect:
            NSMakeRect(cx - ringR, cy - ringR, ringR * 2.0, ringR * 2.0)];
        [track setLineWidth:2.0];
        [[inkColor colorWithAlphaComponent:0.22] setStroke];
        [track stroke];
        if (p > 0.005) {
            // Explicit parametric clockwise sweep starting at 12 o'clock (unflipped).
            NSBezierPath *arc = [NSBezierPath bezierPath];
            int segs = MAX(8, (int)ceil(p * 40.0));
            for (int s = 0; s <= segs; s++) {
                double ang = M_PI_2 - ((double)s / (double)segs) * (p * 2.0 * M_PI);
                NSPoint pt = NSMakePoint(cx + ringR * cos(ang), cy + ringR * sin(ang));
                if (s == 0) [arc moveToPoint:pt];
                else [arc lineToPoint:pt];
            }
            [arc setLineWidth:2.0];
            [arc setLineCapStyle:NSRoundLineCapStyle];
            [accentColor setStroke];
            [arc stroke];
        }
    } else {
        CGFloat ringR = r - 0.5;
        NSBezierPath *outline = [NSBezierPath bezierPathWithOvalInRect:
            NSMakeRect(cx - ringR, cy - ringR, ringR * 2.0, ringR * 2.0)];
        [outline setLineWidth:1.0];
        [[inkColor colorWithAlphaComponent:0.30] setStroke];
        [outline stroke];
    }

    if ([badge isEqualToString:@"playback"]) drawDockPlayGlyph(cx, cy, inkColor);
    else drawDockGearGlyph(cx, cy, inkColor);
}

typedef struct {
    CGFloat x, velocity, target;
    LMSpring wash, press, lift, pill;
    BOOL initialized;
} DockMotion;

typedef enum { DockBottom, DockLeft, DockRight } DockEdge;

static DockEdge dockEdge(NSDictionary *state) {
    NSString *position = [state objectForKey:@"position"];
    return [position isEqual:@"left"] ? DockLeft : [position isEqual:@"right"] ? DockRight : DockBottom;
}

static void dockReveal(LayerWindow *window, BOOL reveal) {
    sendEvent([NSDictionary dictionaryWithObjectsAndKeys:@"tabletDockReveal", @"kind",
        [window output], @"output", [NSNumber numberWithBool:reveal], @"reveal", nil]);
}

@interface DockHandle : NSView <LMAccessibleCollection> {
    DockEdge edge;
    NSColor *ink;
    NSColor *fill;
    NSPoint start;
    BOOL tracking;
}
- (id)initWithState:(NSDictionary *)state;
- (void)updateAppearance:(NSDictionary *)state;
- (DockEdge)edge;
@end

@implementation DockHandle
- (id)initWithState:(NSDictionary *)state {
    DockEdge place = dockEdge(state);
    BOOL bottom = place == DockBottom;
    self = [super initWithFrame:NSMakeRect(0, 0, bottom ? LMSizeDockSlot : LMSizeDockChevron,
        bottom ? LMSizeDockChevron : LMSizeDockSlot)];
    if (self) {
        edge = place;
        [self updateAppearance:state];
    }
    return self;
}
- (void)dealloc {
    [ink release];
    [fill release];
    [super dealloc];
}
- (DockEdge)edge { return edge; }
- (void)updateAppearance:(NSDictionary *)state {
    [ink release];
    [fill release];
    ink = [rgba([state objectForKey:@"ink"]) retain];
    fill = [rgba([state objectForKey:@"fill"]) retain];
    [self setNeedsDisplay:YES];
}
- (void)drawRect:(NSRect)dirty {
    NSRect bounds = [self bounds];
    CGFloat width = edge == DockBottom ? LMSizeDockFade : LMSizeDockInset;
    CGFloat height = edge == DockBottom ? LMSizeDockInset : LMSizeDockFade;
    NSRect bar = NSMakeRect(NSMidX(bounds) - width/2, NSMidY(bounds) - height/2, width, height);
    [fill setFill];
    [[NSBezierPath bezierPathWithRoundedRect:NSInsetRect(bar, -1, -1)
        xRadius:LMSizeDockInset/2.0 + 1 yRadius:LMSizeDockInset/2.0 + 1] fill];
    [ink setFill];
    [[NSBezierPath bezierPathWithRoundedRect:bar xRadius:LMSizeDockInset/2.0 yRadius:LMSizeDockInset/2.0] fill];
}
- (void)mouseDown:(NSEvent *)event {
    start = [event locationInWindow];
    tracking = YES;
}
- (void)mouseDragged:(NSEvent *)event {
    if (!tracking) return;
    NSPoint point = [event locationInWindow];
    CGFloat dx = point.x - start.x, dy = point.y - start.y;
    CGFloat inward = edge == DockBottom ? dy : edge == DockLeft ? dx : -dx;
    CGFloat along = edge == DockBottom ? dx : dy;
    if (inward >= LMSizeDockChevron && inward >= fabs(along) * LMNavigationDominance) {
        tracking = NO;
        dockReveal((LayerWindow *)[self window], YES);
    }
}
- (void)mouseUp:(NSEvent *)event {
    if (!tracking) return;
    tracking = NO;
    NSPoint point = [event locationInWindow];
    if (hypot(point.x - start.x, point.y - start.y) <= LMNavigationSlop)
        dockReveal((LayerWindow *)[self window], YES);
}
- (void)lumenAccessibilityPanel {}
- (NSString *)accessibilityLabel { return @"Dock"; }
- (NSArray *)lumenAccessibilityItemIDs { return [NSArray arrayWithObject:@"show-dock"]; }
- (NSString *)lumenAccessibilityLabelAtIndex:(NSUInteger)i { return @"Show Dock"; }
- (NSRect)lumenAccessibilityFrameAtIndex:(NSUInteger)i { return [self bounds]; }
- (NSIndexSet *)lumenAccessibilitySelection { return [NSIndexSet indexSet]; }
- (NSUInteger)lumenAccessibilityFocusIndex { return NSNotFound; }
- (BOOL)lumenAccessibilitySetSelection:(NSIndexSet *)indexes { return ![indexes count]; }
- (BOOL)lumenAccessibilityFocusAtIndex:(NSUInteger)i { return NO; }
- (BOOL)lumenAccessibilityActivateAtIndex:(NSUInteger)i {
    if (i != 0) return NO;
    dockReveal((LayerWindow *)[self window], YES);
    return YES;
}
@end

// Where a menu or stack opens, beside its slot and inside the display. The views are flipped.
// `offset` is the slot's distance from the middle of the display, or from its top for a Dock at a
// side. `bottom` is the distance from the Dock's own edge. `slide` moves the card toward that edge.
static NSRect dockCard(NSDictionary *state, NSSize room, NSSize card, CGFloat top, CGFloat slide) {
    DockEdge edge = dockEdge(state);
    CGFloat offset = number(state, @"offset"), away = number(state, @"bottom") - slide;
    CGFloat x, y;
    if (edge == DockBottom) {
        x = round(round(room.width * 0.5 + offset) - card.width * 0.5);
        y = MAX(top, room.height - away - card.height);
        x = MAX(12.0, MIN(room.width - card.width - 12.0, x));
    } else {
        x = edge == DockLeft ? away : room.width - away - card.width;
        y = MAX(LMSizePanel + 8.0, MIN(room.height - card.height - 12.0, round(offset - card.height * 0.5)));
    }
    return NSMakeRect(x, y, card.width, card.height);
}

// Slots, drags and motion run along the edge the Dock is on. `along` grows from the first pin
// toward the last, left to right or top to bottom, and `across` grows from the edge inward.
// The name of an item of a menu or a list, to find it by typing.
static NSString *itemTitle(id items, NSInteger i) { return [[(NSArray *)items objectAtIndex:i] objectForKey:@"title"]; }
static NSString *itemName(id items, NSInteger i) { return [[(NSArray *)items objectAtIndex:i] objectForKey:@"name"]; }

@interface Dock : NSView <LMAccessibleCollection> {
    NSDictionary *state;
    DockEdge edge;
    NSMutableArray *images;
    int prefSize, prefPitch;
    int iconSize, pitch, pinned, scrollEnd, hover, pressed, gapIndex, focus;
    LMTypeToFind finding;
    BOOL overflows;
    CGFloat viewStart, viewEnd, maxScroll, scrollOffset;
    LMSpring scrollSpring;
    BOOL scrollSpringActive;
    int hoverChevron, pressedChevron;
    NSPoint start, dragPoint;
    CGFloat dragScrollAccum;
    BOOL dragging, tileDragging, tabletSwipeTracking;
    DockMotion *motion;
    NSTimer *timer;
    double lastFrame;
    BOOL separated;
    LayerWindow *tip;
    int dropSlot;
    BOOL dropPinZone;
    BOOL dropTrashHighlight;
    BOOL dropPinHighlight;
}
- (id)initWithState:(NSDictionary *)message;
- (void)focusSlot:(int)i;
- (void)continueMotionFrom:(Dock *)other;
- (void)setExternalDropHighlight:(NSString *)target;
- (DockEdge)edge;
- (BOOL)appsOnly;
- (void)hideTip;
- (void)ensureFrameTimer;
- (int)targetAtPoint:(NSPoint)p;
- (void)moveGap:(int)index;
- (void)finishDrag:(int)target;
@end
@implementation Dock
- (DockEdge)edge { return edge; }
- (CGFloat)depth { return prefPitch + 2 * LMSizeDockInset; }
- (CGFloat)barAlong { return edge == DockBottom ? NSWidth([self bounds]) : NSHeight([self bounds]); }
- (CGFloat)along:(NSPoint)p { return edge == DockBottom ? p.x : NSHeight([self bounds]) - p.y; }
- (CGFloat)across:(NSPoint)p {
    return edge == DockBottom ? p.y : edge == DockLeft ? p.x : NSWidth([self bounds]) - p.x;
}
- (BOOL)isScrollableIndex:(int)i { return i >= 1 && i < scrollEnd; }
- (BOOL)canScrollBack { return maxScroll > 0.5 && scrollOffset > 0.5; }
- (BOOL)canScrollForward { return maxScroll > 0.5 && scrollOffset < maxScroll - 0.5; }
- (CGFloat)fadeLength {
    CGFloat len = viewEnd - viewStart;
    return (maxScroll > 0.5 && len > 2.0) ? MIN((CGFloat)LMSizeDockFade, len * 0.25) : 0.0;
}
- (CGFloat)chevronLength {
    CGFloat len = viewEnd - viewStart;
    return (maxScroll > 0.5 && len > 2.0) ? MIN((CGFloat)LMSizeDockChevron, len * 0.22) : 0.0;
}
- (NSRect)viewportRect {
    CGFloat d = [self depth];
    CGFloat len = MAX(0.0, viewEnd - viewStart);
    if (edge == DockBottom) return NSMakeRect(viewStart, 0.0, len, d);
    return NSMakeRect(0.0, NSHeight([self bounds]) - viewEnd, d, len);
}
- (NSRect)chevronRectForDirection:(int)dir {
    if (dir < 0 && ![self canScrollBack]) return NSZeroRect;
    if (dir > 0 && ![self canScrollForward]) return NSZeroRect;
    CGFloat cl = [self chevronLength];
    if (cl < 4.0) return NSZeroRect;
    CGFloat a0 = dir < 0 ? viewStart : (viewEnd - cl);
    CGFloat d = [self depth];
    if (edge == DockBottom) return NSMakeRect(a0, LMSizeDockInset, cl, d - 2.0 * LMSizeDockInset);
    return NSMakeRect(LMSizeDockInset, NSHeight([self bounds]) - a0 - cl, d - 2.0 * LMSizeDockInset, cl);
}
- (int)hitChevronAtPoint:(NSPoint)point {
    if (maxScroll <= 0.5) return 0;
    NSRect back = [self chevronRectForDirection:-1];
    NSRect forward = [self chevronRectForDirection:1];
    if (number(state, @"compact")) {
        CGFloat target = MIN((CGFloat)LMSizeDockSlotMin, (viewEnd - viewStart) / 2);
        if (!NSIsEmptyRect(back)) back.size.width = target;
        if (!NSIsEmptyRect(forward)) {
            forward.origin.x = viewEnd - target;
            forward.size.width = target;
        }
    }
    if (NSPointInRect(point, back)) return -1;
    if (NSPointInRect(point, forward)) return 1;
    return 0;
}
// The square slot that starts at a distance along the edge, centered across the Dock bar.
- (NSRect)slotFrom:(CGFloat)along {
    CGFloat cross = round(([self depth] - pitch) * 0.5);
    if (edge == DockBottom) return NSMakeRect(along, cross, pitch, pitch);
    return NSMakeRect(cross, NSHeight([self bounds]) - along - pitch, pitch, pitch);
}
// Moves along the edge, then inward.
- (NSRect)shift:(NSRect)r along:(CGFloat)along inward:(CGFloat)inward {
    if (edge == DockBottom) return NSOffsetRect(r, along, inward);
    return NSOffsetRect(r, edge == DockLeft ? inward : -inward, -along);
}
- (BOOL)acceptsFirstResponder { return YES; }
- (BOOL)motionsEnabled {
    return number(state, @"animate") && !LMReducedMotion();
}
- (BOOL)lumenCanScrollMomentumAtPoint:(NSPoint)windowPoint {
    if (maxScroll <= 0.5 || dragging || tileDragging) return NO;
    return NSPointInRect([self convertPoint:windowPoint fromView:nil], [self bounds]);
}
- (NSUInteger)lumenTouchScrollAxes {
    if (maxScroll <= 0.5) return 0;
    return edge == DockBottom ? 2 : 1;
}
- (CGFloat)pillTargetAt:(int)i {
    NSDictionary *item = [[state objectForKey:@"tiles"] objectAtIndex:i];
    int count = number(item, @"count");
    if (!count) return 0.0;
    return number(item, @"active") ? (CGFloat)LMSizeDockActiveWidth : (CGFloat)LMSizeDockOpenWidth;
}
- (void)recomputeLayout {
    int count = (int)[images count];
    scrollEnd = count >= 3 ? count - 2 : count;
    int scrollCount = MAX(0, scrollEnd - 1);
    CGFloat barAlong = [self barAlong];
    int minIcon = MIN(prefSize, LMSizeDockIconMin);
    int minPitch = MIN(prefPitch, LMSizeDockSlotMin);
    CGFloat divider = separated ? 12.0 : 0.0;
    CGFloat neededFull = 2.0 * LMSizeDockInset + count * prefPitch + divider;
    CGFloat neededMin = 2.0 * LMSizeDockInset + count * minPitch + divider;

    if (count == 0 || neededFull <= barAlong + 0.5) {
        pitch = prefPitch;
        iconSize = prefSize;
        overflows = NO;
    } else if (neededMin <= barAlong + 0.5) {
        int fitPitch = (int)floor((barAlong - 2.0 * LMSizeDockInset - divider) / (CGFloat)count);
        pitch = MAX(minPitch, MIN(prefPitch, fitPitch));
        if (prefPitch > minPitch) {
            double t = (double)(pitch - minPitch) / (double)(prefPitch - minPitch);
            iconSize = (int)llround((double)minIcon + t * (double)(prefSize - minIcon));
        } else {
            iconSize = minIcon;
        }
        overflows = NO;
    } else {
        pitch = minPitch;
        iconSize = minIcon;
        overflows = YES;
    }

    CGFloat contentLen = scrollCount * pitch + divider;
    CGFloat anchorSep = 8.0;
    if (edge == DockBottom) {
        if (overflows) {
            viewStart = LMSizeDockInset + pitch + anchorSep;
            viewEnd = MAX(viewStart, barAlong - LMSizeDockInset - 2.0 * pitch - anchorSep);
            maxScroll = MAX(0.0, contentLen - (viewEnd - viewStart));
        } else {
            viewStart = LMSizeDockInset + pitch;
            viewEnd = viewStart + contentLen;
            maxScroll = 0.0;
        }
    } else {
        if (overflows) {
            viewStart = LMSizeDockInset;
            viewEnd = MAX(viewStart, barAlong - LMSizeDockInset - 3.0 * pitch - anchorSep);
            maxScroll = MAX(0.0, contentLen - (viewEnd - viewStart));
        } else {
            viewStart = LMSizeDockInset;
            viewEnd = viewStart + contentLen;
            maxScroll = 0.0;
        }
    }
    if (maxScroll <= 0.5) {
        maxScroll = 0.0;
        scrollOffset = 0.0;
        scrollSpringActive = NO;
        hoverChevron = pressedChevron = 0;
    } else {
        scrollOffset = MAX(0.0, MIN(maxScroll, scrollOffset));
        if (scrollSpringActive)
            scrollSpring.destination = MAX(0.0, MIN(maxScroll, scrollSpring.destination));
    }
}
- (void)setFrameSize:(NSSize)newSize {
    [super setFrameSize:newSize];
    [self recomputeLayout];
    [self setNeedsDisplay:YES];
}
- (id)initWithState:(NSDictionary *)message {
    NSArray *tiles = [message objectForKey:@"tiles"];
    int count = [tiles count];
    // The reorderable interval starts after All Apps and ends before transient slots.
    pinned = number(message, @"pinned") + 1;
    separated = number(message, @"separated");
    BOOL compact = number(message, @"compact");
    prefSize = compact ? LMSizeDockIconMin : number(message, @"size");
    prefPitch = compact ? LMSizeDockSlotMin : prefSize + LMSizeDockSlot - LMSizeDockIcon;
    iconSize = prefSize;
    pitch = prefPitch;
    edge = dockEdge(message);
    CGFloat barLen = number(message, @"barLength");
    if (barLen < 1.0) barLen = 2 * LMSizeDockInset + count * prefPitch + (separated ? 12 : 0);
    self = [super initWithFrame:edge == DockBottom ? NSMakeRect(0, 0, barLen, [self depth])
                                                   : NSMakeRect(0, 0, [self depth], barLen)];
    state = [message retain];
    images = [NSMutableArray new];
    for (NSDictionary *tile in tiles) [images addObject:shellImage([tile objectForKey:@"image"])];
    focus = hover = pressed = gapIndex = -1;
    hoverChevron = pressedChevron = 0;
    scrollSpring = (LMSpring){.spec = LMSpringSpatialDefault, .quantum = 0.25};
    [self recomputeLayout];
    // One more than the slots: the last entry moves the divider.
    motion = calloc(count + 1, sizeof(DockMotion));
    for (int i = 0; i < count; i++) {
        CGFloat pillW = [self pillTargetAt:i];
        motion[i].wash = (LMSpring){.spec = LMSpringEffectsFast, .quantum = 0.002};
        motion[i].press = (LMSpring){.spec = LMSpringSpatialFast, .quantum = 0.004};
        motion[i].lift = (LMSpring){.spec = LMSpringSpatialFast, .quantum = 0.004};
        motion[i].pill = (LMSpring){.value = pillW, .destination = pillW,
                                    .spec = LMSpringSpatialFast, .quantum = 0.15};
        motion[i].initialized = YES;
    }
    dropSlot = -1;
    dropPinZone = NO;
    if (![self appsOnly])
        [self registerForDraggedTypes:[NSArray arrayWithObject:NSFilenamesPboardType]];
    return self;
}
- (BOOL)dodge { return number(state, @"dodge") != 0; }
- (BOOL)appsOnly { return number(state, @"appsOnly") != 0; }
- (CGFloat)contentStart:(int)i {
    return (i - 1) * pitch + (separated && i >= pinned ? 12.0 : 0.0);
}
// On-screen along-axis start for pin slot `i` (1..pinned).
- (CGFloat)pinnedStart:(int)i { return viewStart + (i - 1) * pitch - scrollOffset; }
- (CGFloat)slotStart:(int)i {
    int count = (int)[images count];
    CGFloat barAlong = [self barAlong];
    if (i == 0)
        return edge == DockBottom ? LMSizeDockInset : barAlong - LMSizeDockInset - pitch;
    if (i >= scrollEnd) {
        if (edge == DockBottom)
            return barAlong - LMSizeDockInset - (count - i) * pitch;
        if (overflows)
            return barAlong - LMSizeDockInset - (count - i + 1) * pitch;
        CGFloat contentLen = (scrollEnd - 1) * pitch + (separated ? 12.0 : 0.0);
        return LMSizeDockInset + contentLen + (i - scrollEnd) * pitch;
    }
    return viewStart + [self contentStart:i] - scrollOffset;
}
- (BOOL)isPinnableAt:(int)i {
    return i >= pinned && i < scrollEnd &&
        number([[state objectForKey:@"tiles"] objectAtIndex:i], @"pinnable");
}
// A running app without a pin is dragged across the divider to pin it.
- (BOOL)isPinning { return dragging && pressed >= pinned; }
- (NSRect)slot:(int)i { return [self slotFrom:[self slotStart:i]]; }
- (int)hitAtPoint:(NSPoint)point {
    int count = (int)[images count];
    // Fixed anchors are always unclipped and take priority.
    if (count > 0 && NSPointInRect(point, [self slot:0])) return 0;
    for (int i = scrollEnd; i < count; i++)
        if (NSPointInRect(point, [self slot:i])) return i;
    // Active scroll chevrons take priority over partially faded tiles underneath them.
    if ([self hitChevronAtPoint:point] != 0) return -1;
    CGFloat a = [self along:point];
    if (maxScroll > 0.5 && (a < viewStart || a > viewEnd)) return -1;
    for (int i = 1; i < scrollEnd; i++) {
        NSRect r = [self slot:i];
        if (!NSPointInRect(point, r)) continue;
        if (maxScroll > 0.5) {
            CGFloat s0 = [self slotStart:i], s1 = s0 + pitch;
            CGFloat vis = MIN(s1, viewEnd) - MAX(s0, viewStart);
            if (vis < pitch * 0.25) return -1;
        }
        return i;
    }
    return -1;
}
- (int)hit:(NSEvent *)event {
    return [self hitAtPoint:[self convertPoint:[event locationInWindow] fromView:nil]];
}
- (int)offscreenStatusForDirection:(int)dir {
    if (maxScroll <= 0.5) return 0;
    CGFloat cl = [self chevronLength];
    int best = 0;
    NSArray *tiles = [state objectForKey:@"tiles"];
    for (int i = 1; i < scrollEnd; i++) {
        CGFloat mid = [self slotStart:i] + pitch * 0.5;
        BOOL off = dir < 0 ? (mid < viewStart + cl * 0.5) : (mid > viewEnd - cl * 0.5);
        if (!off) continue;
        NSDictionary *item = [tiles objectAtIndex:i];
        NSString *badge = [item objectForKey:@"activityBadge"];
        if (number(item, @"active") || ([badge isKindOfClass:[NSString class]] && [badge length]))
            return 2;
        if (number(item, @"count") > 0) best = 1;
    }
    return best;
}
- (void)setScrollTarget:(CGFloat)target animated:(BOOL)animated {
    if (maxScroll <= 0.5) {
        scrollOffset = 0.0;
        scrollSpringActive = NO;
        return;
    }
    target = MAX(0.0, MIN(maxScroll, target));
    if (fabs(target - scrollOffset) < 0.25 && (!scrollSpringActive || fabs(target - scrollSpring.destination) < 0.25)) {
        scrollOffset = target;
        scrollSpringActive = NO;
        return;
    }
    [self hideTip];
    if (!animated || ![self motionsEnabled]) {
        scrollOffset = target;
        scrollSpringActive = NO;
        [self setNeedsDisplay:YES];
        return;
    }
    NSTimeInterval now = LMMotionNow();
    if (!scrollSpringActive) {
        scrollSpring.value = scrollOffset;
        scrollSpring.velocity = 0.0;
        scrollSpring.destination = scrollOffset;
    }
    LMSpringTargetSpatial(&scrollSpring, target, now, LMSpringSpatialDefault, 0.25, NO);
    scrollSpringActive = YES;
    [self ensureFrameTimer];
    [self setNeedsDisplay:YES];
}
- (void)scrollByPage:(int)dir {
    if (maxScroll <= 0.5 || !dir) return;
    CGFloat viewLen = viewEnd - viewStart;
    CGFloat stepSlots = MAX(1.0, floor((viewLen * 0.75) / (CGFloat)pitch));
    CGFloat page = stepSlots * (CGFloat)pitch;
    CGFloat base = scrollSpringActive ? scrollSpring.destination : scrollOffset;
    [self setScrollTarget:base + dir * page animated:YES];
}
- (void)revealSlot:(int)i animated:(BOOL)animated {
    if (![self isScrollableIndex:i] || maxScroll <= 0.5) return;
    CGFloat c0 = [self contentStart:i], c1 = c0 + pitch;
    CGFloat viewLen = viewEnd - viewStart;
    CGFloat margin = MIN((CGFloat)LMSizeDockFade, MAX(0.0, (viewLen - pitch) * 0.45));
    CGFloat cur = scrollSpringActive ? scrollSpring.destination : scrollOffset;
    CGFloat target = cur;
    if (c0 < cur + margin)
        target = (i == 1) ? 0.0 : MAX(0.0, c0 - margin);
    else if (c1 > cur + viewLen - margin)
        target = (i == scrollEnd - 1) ? maxScroll : MIN(maxScroll, c1 - viewLen + margin);
    if (fabs(target - cur) >= 0.5)
        [self setScrollTarget:target animated:animated];
}
- (BOOL)acceptsFirstMouse:(NSEvent *)event { return YES; }
- (void)hideTip {
    [NSObject cancelPreviousPerformRequestsWithTarget:self selector:@selector(showTip) object:nil];
    [tip close];
    [tip release];
    tip = nil;
}
- (void)showTip {
    if (hover < 0 || ![[self window] isVisible]) return;
    NSDictionary *tile = [[state objectForKey:@"tiles"] objectAtIndex:hover];
    if (edge != DockBottom) {
        // The label sits at the end of its view that is nearer the Dock, 21 points above the view's bottom.
        CGFloat width = 320.0, away = [self depth] + 4.0;
        DockTip *side = [[DockTip alloc] initWithTitle:[tile objectForKey:@"title"]
            center:edge == DockLeft ? 0 : width width:width dark:number(state, @"dark") != 0];
        int top = LMSizePanel + NSHeight([self bounds]) - NSMidY([self slot:hover]) + 21.0 - NSHeight([side frame]);
        tip = [[LayerWindow alloc] initOn:[(LayerWindow *)[self window] output] view:side role:@"lumenstep-tooltip"
            layer:Overlay anchors:TopEdge | (edge == DockLeft ? LeftEdge : RightEdge) zone:-1 bottom:0];
        [tip setTop:top right:edge == DockRight ? away : 0 left:edge == DockLeft ? away : 0];
        [side release];
        return;
    }
    CGFloat dockW = [self bounds].size.width;
    CGFloat pad = 24.0;
    CGFloat tipW = MAX(dockW + 2 * pad, 320.0);
    CGFloat extra = (tipW - dockW) * 0.5;
    DockTip *view = [[DockTip alloc] initWithTitle:[tile objectForKey:@"title"]
        center:NSMidX([self slot:hover]) + extra width:tipW dark:number(state, @"dark") != 0];
    tip = [[LayerWindow alloc] initOn:[(LayerWindow *)[self window] output] view:view
        role:@"lumenstep-tooltip" layer:Overlay anchors:BottomEdge zone:-1 bottom:[self bounds].size.height + 10 + number(state, @"keyboard")];
    [view release];
}
- (void)viewWillMoveToWindow:(NSWindow *)window {
    [self hideTip];
    if (!window) {
        [timer invalidate];
        timer = nil;
        if (tileDragging) {
            tileDragging = NO;
            sendEvent([NSDictionary dictionaryWithObjectsAndKeys:
                @"launcherTileDrag", @"kind", @"dock", @"source", @"cancel", @"phase", nil]);
            [(LayerWindow *)[self window] setKeyboardActive:NO];
        } else if (dragging) {
            [(LayerWindow *)[self window] setKeyboardActive:NO];
        }
    }
    [super viewWillMoveToWindow:window];
}
- (void)ensureFrameTimer {
    if (![self motionsEnabled]) return;
    if (!timer) {
        lastFrame = animationTime();
        timer = [NSTimer scheduledTimerWithTimeInterval:1.0/60 target:self
            selector:@selector(step:) userInfo:nil repeats:YES];
    }
}
- (void)syncSlotSprings:(BOOL)forceInstant {
    BOOL instant = forceInstant || ![self motionsEnabled];
    NSTimeInterval now = LMMotionNow();
    int count = (int)[images count];
    BOOL active = NO;
    for (int i = 0; i < count; i++) {
        DockMotion *m = &motion[i];
        BOOL isPressed = !dragging && pressed == i;
        BOOL isHover = !dragging && hover == i;
        double washDest = isPressed ? 0.16 : (isHover ? 0.09 : 0.0);
        double pressDest = isPressed ? 1.0 : 0.0;
        double liftDest = (!instant && isHover && !isPressed) ? 1.0 : 0.0;
        double pillDest = [self pillTargetAt:i];
        LMSpringTargetSpatial(&m->wash, washDest, now, LMSpringEffectsFast, 0.002, instant);
        LMSpringTargetSpatial(&m->press, pressDest, now, LMSpringSpatialFast, 0.004, instant);
        LMSpringTargetSpatial(&m->lift, liftDest, now, LMSpringSpatialFast, 0.004, instant);
        LMSpringTargetSpatial(&m->pill, pillDest, now, LMSpringSpatialFast, 0.15, instant);
        if (m->wash.end || m->press.end || m->lift.end || m->pill.end) active = YES;
    }
    if (active) [self ensureFrameTimer];
    [self setNeedsDisplay:YES];
}
- (void)updateHoverAtPoint:(NSPoint)point {
    int nextChev = dragging ? 0 : [self hitChevronAtPoint:point];
    int next = (dragging || nextChev != 0) ? -1 : [self hitAtPoint:point];
    BOOL changed = NO;
    if (nextChev != hoverChevron) {
        hoverChevron = nextChev;
        changed = YES;
    }
    if (next != hover) {
        [self hideTip];
        hover = next;
        if (hover >= 0) [self performSelector:@selector(showTip) withObject:nil afterDelay:.45];
        [self syncSlotSprings:NO];
    } else if (changed) {
        [self setNeedsDisplay:YES];
    }
}
- (void)mouseMoved:(NSEvent *)event {
    if (dragging) return;
    [self updateHoverAtPoint:[self convertPoint:[event locationInWindow] fromView:nil]];
}
- (void)mouseExited:(NSEvent *)event {
    [self hideTip];
    BOOL redraw = hoverChevron != 0;
    hoverChevron = 0;
    if (hover != -1) {
        hover = -1;
        [self syncSlotSprings:NO];
    } else if (redraw) {
        [self setNeedsDisplay:YES];
    }
}
- (void)scrollWheel:(NSEvent *)event {
    if (maxScroll <= 0.5 || dragging || tileDragging) return;
    scrollSpringActive = NO;
    CGFloat viewLen = viewEnd - viewStart;
    CGFloat delta = 0.0;
    if (![event respondsToSelector:@selector(lumenScrollSource)]) {
        CGFloat raw = edge == DockBottom
            ? ([event deltaX] != 0.0 ? [event deltaX] : [event deltaY])
            : ([event deltaY] != 0.0 ? [event deltaY] : [event deltaX]);
        CGFloat step = MAX((CGFloat)pitch * 0.75,
                           MIN((CGFloat)LMScrollWheelStep, viewLen * (CGFloat)LMScrollWheelViewportCap));
        delta = raw * step;
    } else if ([event lumenIsMouseWheel]) {
        double dx = [event lumenDetentsX], dy = [event lumenDetentsY];
        double raw = edge == DockBottom ? (dx != 0.0 ? dx : dy) : (dy != 0.0 ? dy : dx);
        CGFloat step = MAX((CGFloat)pitch * 0.75,
                           MIN((CGFloat)LMScrollWheelStep, viewLen * (CGFloat)LMScrollWheelViewportCap));
        delta = (CGFloat)raw * step;
    } else {
        double dx = [event lumenSurfaceDeltaX], dy = [event lumenSurfaceDeltaY];
        delta = (CGFloat)(edge == DockBottom ? (dx != 0.0 ? dx : dy) : (dy != 0.0 ? dy : dx));
    }
    CGFloat next = MAX(0.0, MIN(maxScroll, scrollOffset - delta));
    if (fabs(next - scrollOffset) > 0.01) {
        scrollOffset = next;
        [self hideTip];
        [self updateHoverAtPoint:[self convertPoint:[event locationInWindow] fromView:nil]];
        [self setNeedsDisplay:YES];
    }
    NSWindow *owner = [self window];
    if ([event respondsToSelector:@selector(lumenScrollSource)] &&
        ![event lumenIsMomentum] && [event lumenScrollSource] == 2 /* finger */ &&
        !([event modifierFlags] & (NSControlKeyMask | NSCommandKeyMask)) &&
        [owner respondsToSelector:@selector(lumenTrackScrollView:at:)]) {
        [owner lumenTrackScrollView:self at:[event locationInWindow]];
    }
}
- (NSString *)keyAt:(int)i {
    return [[[state objectForKey:@"tiles"] objectAtIndex:i] objectForKey:@"key"];
}
- (BOOL)isFolderAt:(int)i {
    if (i < 0 || i >= (int)[images count]) return NO;
    NSString *key = [self keyAt:i];
    return [key isKindOfClass:[NSString class]] && [key hasPrefix:@"folder:"];
}
- (BOOL)isPairAt:(int)i {
    if (i < 0 || i >= (int)[images count]) return NO;
    NSString *key = [self keyAt:i];
    return [key isKindOfClass:[NSString class]] && [key hasPrefix:@"pair:"];
}
- (BOOL)isTrashAt:(int)i {
    return i >= 0 && i < (int)[images count] && [[self keyAt:i] isEqual:@":trash"];
}
- (void)setExternalDropHighlight:(NSString *)target {
    BOOL trash = [target isEqual:@"trash"];
    BOOL pin = [target isEqual:@"pin"];
    if (trash != dropTrashHighlight || pin != dropPinHighlight) {
        dropTrashHighlight = trash;
        dropPinHighlight = pin;
        [self setNeedsDisplay:YES];
    }
}
- (BOOL)isTileDraggableAt:(int)i {
    if (i < 1 || i >= scrollEnd) return NO;
    NSString *key = [self keyAt:i];
    if (![key isKindOfClass:[NSString class]]) return NO;
    if ([key isEqual:@":apps"] || [key isEqual:@":trash"] ||
        [key isEqual:@"org.lumenstep.settings.desktop"] ||
        [key hasPrefix:@"folder:"] || [key hasPrefix:@"pair:"]) return NO;
    return YES;
}
- (void)sendTileDrag:(NSString *)phase point:(NSPoint)p {
    LayerWindow *window = (LayerWindow *)[self window];
    NSRect b = [self bounds];
    NSString *key = (pressed >= 0 && pressed < (int)[images count]) ? [self keyAt:pressed] : @"";
    sendEvent([NSDictionary dictionaryWithObjectsAndKeys:
        @"launcherTileDrag", @"kind",
        @"dock", @"source",
        phase, @"phase",
        key, @"key",
        [window output] ?: @"", @"output",
        [NSNumber numberWithDouble:p.x], @"dockX",
        [NSNumber numberWithDouble:p.y], @"dockY",
        [NSNumber numberWithDouble:NSWidth(b)], @"dockWidth",
        [NSNumber numberWithDouble:NSHeight(b)], @"dockHeight", nil]);
}
- (NSArray *)draggedPathsFromInfo:(id<NSDraggingInfo>)sender {
    id raw = [[sender draggingPasteboard] propertyListForType:NSFilenamesPboardType];
    if (![raw isKindOfClass:[NSArray class]]) return nil;
    NSMutableArray *paths = [NSMutableArray array];
    for (id item in raw) {
        if ([item isKindOfClass:[NSString class]] && [(NSString *)item hasPrefix:@"/"]) {
            [paths addObject:item];
        }
    }
    return [paths count] ? paths : nil;
}
- (NSDragOperation)updateDropTarget:(id<NSDraggingInfo>)sender {
    NSArray *paths = [self draggedPathsFromInfo:sender];
    int nextSlot = -1;
    BOOL nextPinZone = NO;
    if (paths) {
        NSPoint p = [self convertPoint:[sender draggingLocation] fromView:nil];
        int hit = [self hitAtPoint:p];
        if (hit >= 0 && ([self isTrashAt:hit] || [self isFolderAt:hit]))
            nextSlot = hit;
        if (nextSlot < 0 && NSPointInRect(p, [self bounds])) {
            CGFloat zoneStart = pinned < scrollEnd ? [self slotStart:pinned] - 12.0
                                                   : [self slotStart:MAX(0, scrollEnd - 1)];
            if ([self along:p] >= zoneStart) {
                NSFileManager *fm = [NSFileManager defaultManager];
                for (NSString *path in paths) {
                    BOOL isDir = NO;
                    if ([fm fileExistsAtPath:path isDirectory:&isDir] && isDir) {
                        nextPinZone = YES;
                        break;
                    }
                }
            }
        }
    }
    if (nextSlot != dropSlot || nextPinZone != dropPinZone) {
        dropSlot = nextSlot;
        dropPinZone = nextPinZone;
        [self setNeedsDisplay:YES];
    }
    if (dropSlot >= 0) return ([sender draggingSourceOperationMask] & NSDragOperationMove) ? NSDragOperationMove : NSDragOperationCopy;
    if (dropPinZone) return NSDragOperationCopy;
    return NSDragOperationNone;
}
- (NSDragOperation)draggingEntered:(id<NSDraggingInfo>)sender { return [self updateDropTarget:sender]; }
- (NSDragOperation)draggingUpdated:(id<NSDraggingInfo>)sender { return [self updateDropTarget:sender]; }
- (void)draggingExited:(id<NSDraggingInfo>)sender {
    if (dropSlot >= 0 || dropPinZone) {
        dropSlot = -1;
        dropPinZone = NO;
        [self setNeedsDisplay:YES];
    }
}
- (BOOL)performDragOperation:(id<NSDraggingInfo>)sender {
    NSArray *paths = [self draggedPathsFromInfo:sender];
    int slot = dropSlot;
    BOOL pinZone = dropPinZone;
    dropSlot = -1;
    dropPinZone = NO;
    [self setNeedsDisplay:YES];
    if (!paths) return NO;
    if (slot >= 0 && slot < (int)[images count] && [self isTrashAt:slot]) {
        sendEvent([NSDictionary dictionaryWithObjectsAndKeys:
            @"launcherTrashFiles", @"kind",
            paths, @"paths", nil]);
        return YES;
    }
    if (slot >= 0 && slot < (int)[images count] && [self isFolderAt:slot]) {
        BOOL move = (([sender draggingSourceOperationMask] & NSDragOperationMove) != 0) &&
                    (([sender draggingSourceOperationMask] & NSDragOperationCopy) == 0);
        sendEvent([NSDictionary dictionaryWithObjectsAndKeys:
            @"launcherDrop", @"kind",
            [self keyAt:slot], @"target",
            paths, @"paths",
            [NSNumber numberWithBool:move], @"move", nil]);
        return YES;
    }
    if (pinZone) {
        sendEvent([NSDictionary dictionaryWithObjectsAndKeys:
            @"launcherPinFolder", @"kind",
            paths, @"paths", nil]);
        return YES;
    }
    return NO;
}
- (void)step:(NSTimer *)sender {
    double now = animationTime();
    double dt = MAX(0.0, now - lastFrame), decay = exp(-32 * dt);
    lastFrame = now;
    BOOL moving = NO;
    if (dragging && maxScroll > 0.5 && pressed >= 1 && pressed < scrollEnd) {
        CGFloat a = [self along:dragPoint], edgeZone = (CGFloat)LMDragEdgeWidth;
        CGFloat speed = 0.0;
        if (a >= viewStart - 8.0 && a < viewStart + edgeZone && [self canScrollBack]) {
            CGFloat factor = 1.0 - MAX(0.0, a - viewStart) / edgeZone;
            speed = -(CGFloat)LMDragEdgeSpeedMax * factor;
        } else if (a > viewEnd - edgeZone && a <= viewEnd + 8.0 && [self canScrollForward]) {
            CGFloat factor = 1.0 - MAX(0.0, viewEnd - a) / edgeZone;
            speed = (CGFloat)LMDragEdgeSpeedMax * factor;
        }
        if (fabs(speed) >= 0.5) {
            CGFloat before = scrollOffset;
            scrollOffset = MAX(0.0, MIN(maxScroll, scrollOffset + speed * MIN(dt, 0.05)));
            CGFloat moved = scrollOffset - before;
            if (fabs(moved) > 0.01) {
                dragScrollAccum += moved;
                CGFloat home = [self slotStart:pressed];
                CGFloat last = pressed < pinned ? [self pinnedStart:pinned - 1] - home : 0;
                motion[pressed].x = MIN(last, MAX([self pinnedStart:1] - home,
                    [self along:dragPoint] - [self along:start] + dragScrollAccum));
                int target = [self targetAtPoint:dragPoint];
                if (target != gapIndex) [self moveGap:target];
                moving = YES;
            }
        }
    }
    for (int i=1; i<=(int)[images count]; i++) {
        if (dragging && i == pressed) continue;
        DockMotion *m = &motion[i];
        double x = m->x - m->target;
        double delta = (m->velocity + 32 * x) * dt;
        m->x = m->target + (x + delta) * decay;
        m->velocity = (m->velocity - 32 * delta) * decay;
        if (fabs(m->x - m->target) < .2 && fabs(m->velocity) < 6) {
            m->x = m->target;
            m->velocity = 0;
        } else moving = YES;
    }
    NSTimeInterval springNow = LMMotionNow();
    if (scrollSpringActive) {
        BOOL active = LMSpringAdvance(&scrollSpring, springNow);
        scrollOffset = MAX(0.0, MIN(maxScroll, scrollSpring.value));
        if (active) moving = YES;
        else scrollSpringActive = NO;
    }
    int count = (int)[images count];
    for (int i = 0; i < count; i++) {
        DockMotion *m = &motion[i];
        if (LMSpringAdvance(&m->wash, springNow)) moving = YES;
        if (LMSpringAdvance(&m->press, springNow)) moving = YES;
        if (LMSpringAdvance(&m->lift, springNow)) moving = YES;
        if (LMSpringAdvance(&m->pill, springNow)) moving = YES;
        if (m->wash.value < 0.0) m->wash.value = 0.0;
    }
    [self setNeedsDisplay:YES];
    if (!moving) {
        [timer invalidate];
        timer = nil;
    }
}
- (void)animate {
    if (![self motionsEnabled]) {
        for (int i=1; i<=(int)[images count]; i++) {
            if (!dragging || i != pressed) {
                motion[i].x = motion[i].target;
                motion[i].velocity = 0;
            }
        }
        [self syncSlotSprings:YES];
    } else {
        [self ensureFrameTimer];
    }
}
- (void)continueMotionFrom:(Dock *)other {
    int count = (int)[images count];
    int otherCount = (int)[other->images count];
    if (maxScroll > 0.5) {
        scrollOffset = MAX(0.0, MIN(maxScroll, other->scrollOffset));
        if (other->scrollSpringActive && [self motionsEnabled]) {
            scrollSpring = other->scrollSpring;
            scrollSpring.value = scrollOffset;
            scrollSpring.destination = MAX(0.0, MIN(maxScroll, scrollSpring.destination));
            scrollSpringActive = YES;
            [self ensureFrameTimer];
        }
    }
    if (other->focus >= 0 && other->focus < otherCount) {
        focus = 0;
        for (int i=0; i<count; ++i)
            if ([[other keyAt:other->focus] isEqual:[self keyAt:i]]) focus = i;
    }
    if (!other->dragging && other->hover >= 0 && other->hover < otherCount) {
        for (int i=0; i<count; ++i) {
            if ([[other keyAt:other->hover] isEqual:[self keyAt:i]]) {
                hover = i;
                break;
            }
        }
    }
    NSTimeInterval now = LMMotionNow();
    for (int j = 0; j < otherCount; j++) {
        LMSpringAdvance(&other->motion[j].wash, now);
        LMSpringAdvance(&other->motion[j].press, now);
        LMSpringAdvance(&other->motion[j].lift, now);
        LMSpringAdvance(&other->motion[j].pill, now);
    }
    BOOL canAnimate = [self motionsEnabled];
    BOOL sameTiles = count == otherCount && other->pitch == pitch;
    BOOL samePins = other->pinned == pinned && other->pitch == pitch;
    NSArray *tiles = [state objectForKey:@"tiles"];
    NSArray *otherTiles = [other->state objectForKey:@"tiles"];
    int revealActive = -1, revealNew = -1, revealActivity = -1;
    for (int i = 0; i < count; i++) {
        NSDictionary *item = [tiles objectAtIndex:i];
        BOOL matched = NO;
        BOOL wasActive = NO, hadActivity = NO;
        for (int j = 0; j < otherCount; j++) {
            if ([[self keyAt:i] isEqual:[other keyAt:j]]) {
                motion[i].wash = other->motion[j].wash;
                motion[i].press = other->motion[j].press;
                motion[i].lift = other->motion[j].lift;
                motion[i].pill = other->motion[j].pill;
                NSDictionary *prev = [otherTiles objectAtIndex:j];
                wasActive = number(prev, @"active") != 0;
                NSString *prevBadge = [prev objectForKey:@"activityBadge"];
                hadActivity = [prevBadge isKindOfClass:[NSString class]] && [prevBadge length] > 0;
                matched = YES;
                break;
            }
        }
        if (!matched) sameTiles = NO;
        if (!matched && canAnimate) {
            motion[i].pill.value = 0.0;
            motion[i].pill.destination = 0.0;
        }
        if ([self isScrollableIndex:i]) {
            BOOL isActive = number(item, @"active") != 0;
            NSString *badge = [item objectForKey:@"activityBadge"];
            BOOL hasActivity = [badge isKindOfClass:[NSString class]] && [badge length] > 0;
            if (isActive && !wasActive) revealActive = i;
            else if (!matched) revealNew = i;
            else if (hasActivity && !hadActivity) revealActivity = i;
        }
    }
    // Pinning and unpinning a running app moves the same tiles across the divider.
    int last = sameTiles ? scrollEnd : samePins ? pinned : 0;
    for (int i=1; i<last; i++) {
        for (int j=1; j<last; j++) {
            if ([[self keyAt:i] isEqual:[other keyAt:j]]) {
                motion[i].x = other->motion[j].x + [other slotStart:j] - [self slotStart:i];
                motion[i].velocity = other->motion[j].velocity;
                if (motion[i].x || motion[i].velocity) [self animate];
                break;
            }
        }
    }
    if (sameTiles && separated && other->separated) {
        motion[count].x = other->motion[count].x + (other->pinned - pinned) * pitch;
        motion[count].velocity = other->motion[count].velocity;
        if (motion[count].x || motion[count].velocity) [self animate];
    }
    int reveal = revealActive >= 0 ? revealActive : (revealNew >= 0 ? revealNew : revealActivity);
    if (reveal >= 0) [self revealSlot:reveal animated:canAnimate];
    else if (focus >= 0) [self revealSlot:focus animated:NO];
    [self syncSlotSprings:!canAnimate];
}
- (void)mouseDown:(NSEvent *)event {
    [self hideTip];
    NSPoint p = [self convertPoint:[event locationInWindow] fromView:nil];
    pressedChevron = [self hitChevronAtPoint:p];
    start = [event locationInWindow];
    tabletSwipeTracking = number(state, @"handle");
    if (pressedChevron != 0) {
        pressed = -1;
        [self setNeedsDisplay:YES];
        return;
    }
    pressed = [self hitAtPoint:p];
    dragPoint = start;
    dragScrollAccum = 0.0;
    [self syncSlotSprings:NO];
}
- (void)focusSlot:(int)i {
    if (i >= (int)[images count]) return;
    focus = i;
    if (i >= 0) [self revealSlot:i animated:YES];
    [(LayerWindow *)[self window] setKeyboardActive:i >= 0];
    [self setNeedsDisplay:YES];
    LMAccessibilityCollectionDidChange(self);
}
- (void)releaseFocus {
    if (focus >= 0) [self focusSlot:-1];
}
- (void)invoke:(int)i context:(BOOL)context {
    if (i < 0 || dragging) return;
    [self hideTip];
    if (focus >= 0) [self focusSlot:-1];
    LayerWindow *window = (LayerWindow *)[self window];
    NSRect slot = [self slot:i];
    // See dockCard. Only a Dock at the bottom has a margin under it.
    CGFloat offset = edge == DockBottom ? NSMidX(slot) - NSMidX([self bounds])
                                        : LMSizePanel + NSHeight([self bounds]) - NSMidY(slot);
    if (number(state, @"handle") && !context)
        dockReveal(window, NO);
    sendEvent([NSDictionary dictionaryWithObjectsAndKeys:context && i ? @"launcherContext" : @"activate", @"kind",
        [self keyAt:i], @"key", [window output], @"output",
        [state objectForKey:@"position"] ?: @"bottom", @"position",
        [NSNumber numberWithDouble:offset], @"offset",
        [NSNumber numberWithDouble:[self depth] + 8 + (edge == DockBottom ? LMSizeDockMargin + number(state, @"keyboard") : 0)], @"bottom", nil]);
}
- (void)rightMouseDown:(NSEvent *)event { [self invoke:[self hit:event] context:YES]; }
- (int)pinTarget:(NSPoint)p {
    CGFloat along = [self along:p], across = [self across:p];
    if (across < 0 || across > [self depth] || along < 0) return -1;
    CGFloat center = [self slotStart:pressed] + pitch * 0.5 + along - [self along:start] + dragScrollAccum;
    // Pin once the icon reaches the divider. Let go of the gap a little later than it opened.
    if (center > [self pinnedStart:pinned] + pitch * (gapIndex < 0 ? .35 : .5)) return -1;
    CGFloat slot = (center - [self pinnedStart:0]) / pitch - .5;
    if (gapIndex >= 0 && fabs(slot-gapIndex) < .55) return gapIndex;
    return MIN(pinned, MAX(1, (int)round(slot)));
}
- (int)targetAtPoint:(NSPoint)p {
    if ([self isPinning]) return [self pinTarget:p];
    int lastIdx = (int)[images count] - 1;
    if (lastIdx >= 0 && [self isTrashAt:lastIdx] && NSPointInRect(p, [self slot:lastIdx])) return lastIdx;
    CGFloat along = [self along:p], across = [self across:p];
    CGFloat minAlong = maxScroll > 0.5 ? viewStart - 1.0 : [self slotStart:1] - 1.0;
    CGFloat maxAlong = maxScroll > 0.5 ? viewEnd + 1.0 : [self slotStart:pinned - 1] + pitch + 1.0;
    if (across < 0 || across > [self depth] || along < minAlong || along > maxAlong) return -1;
    CGFloat slot = pressed + (along - [self along:start] + dragScrollAccum) / pitch;
    // A small dead band at the midpoint prevents chatter on touchpads.
    if (gapIndex >= 0 && fabs(slot-gapIndex) < .55) return gapIndex;
    return MIN(pinned-1, MAX(1, (int)round(slot)));
}
- (int)target:(NSEvent *)event {
    return [self targetAtPoint:[event locationInWindow]];
}
- (void)moveGap:(int)index {
    gapIndex = index;
    int to = index < 0 ? pressed : index;
    for (int i = 1; i < scrollEnd; i++) {
        int shift = (to <= i && i < pressed) - (pressed < i && i < pinned && i <= to);
        motion[i].target = pitch * shift;
    }
    motion[[images count]].target = pressed >= pinned && index >= 0 ? pitch : 0;
    [self animate];
}
- (void)mouseDragged:(NSEvent *)event {
    NSPoint p = [event locationInWindow];
    if (tabletSwipeTracking && !tileDragging) {
        CGFloat outward = [self across:start] - [self across:p];
        CGFloat along = fabs([self along:p] - [self along:start]);
        if (outward >= LMSizeDockChevron && outward >= along * LMNavigationDominance) {
            tabletSwipeTracking = NO;
            if (dragging) [self finishDrag:-1];
            pressed = -1;
            pressedChevron = 0;
            [self syncSlotSprings:NO];
            dockReveal((LayerWindow *)[self window], NO);
            return;
        }
    }
    if (pressedChevron != 0 || pressed < 1 || pressed >= scrollEnd) return;
    dragPoint = p;
    BOOL movable = pressed < pinned || [self isPinnableAt:pressed];
    if (tileDragging) {
        int last = (int)[images count] - 1;
        if (!movable || !NSPointInRect(p, [self bounds]) ||
            ([self isTrashAt:last] && [self along:p] >= [self slotStart:last])) {
            [self sendTileDrag:@"move" point:p];
            return;
        }
        // Back over the dock, the same drag finds a place among the pins again.
        [self sendTileDrag:@"cancel" point:p];
        tileDragging = NO;
        dragging = YES;
    }
    if ([self isTileDraggableAt:pressed] && [self across:p] > [self depth] + 14.0 &&
        hypot(p.x - start.x, p.y - start.y) >= 8.0) {
        if (dragging) {
            dragging = NO;
            [self moveGap:-1];
        }
        tileDragging = YES;
        focus = hover = -1;
        [(LayerWindow *)[self window] setKeyboardActive:YES];
        [self sendTileDrag:@"move" point:p];
        [self syncSlotSprings:NO];
        return;
    }
    if (!movable) return;
    if (!dragging) {
        if (hypot(p.x-start.x, p.y-start.y) < 5) return;
        dragging = YES;
        scrollSpringActive = NO;
        focus = hover = -1;
        [(LayerWindow *)[self window] setKeyboardActive:YES];
        [self syncSlotSprings:NO];
    }
    // A pin stays among the pins. An app without one only goes back, toward them.
    CGFloat home = [self slotStart:pressed];
    CGFloat last = pressed < pinned ? [self pinnedStart:pinned-1] - home : 0;
    motion[pressed].x = MIN(last, MAX([self pinnedStart:1] - home,
        [self along:p] - [self along:start] + dragScrollAccum));
    motion[pressed].velocity = 0;
    int target = [self targetAtPoint:p];
    if (target != gapIndex) [self moveGap:target];
    if (maxScroll > 0.5) [self ensureFrameTimer];
    [self setNeedsDisplay:YES];
}
- (void)finishDrag:(int)target {
    BOOL pinning = [self isPinning];
    BOOL droppedOnTrash = (target >= 0 && [self isTrashAt:target]);
    dragging = NO;
    dragScrollAccum = 0.0;
    [(LayerWindow *)[self window] setKeyboardActive:NO];
    [self moveGap:droppedOnTrash ? -1 : target];
    if (droppedOnTrash && pressed >= 1 && pressed < pinned) {
        sendEvent([NSDictionary dictionaryWithObjectsAndKeys:
            @"launcherUnpinItem", @"kind",
            [self keyAt:pressed], @"key", nil]);
    } else if (pinning && target >= 0) {
        motion[pressed].target = [self pinnedStart:target] - [self slotStart:pressed];
        // No target puts it after the last pin.
        sendEvent([NSDictionary dictionaryWithObjectsAndKeys:@"launcherPinAt", @"kind",
            [self keyAt:pressed], @"key", target < pinned ? [self keyAt:target] : @"", @"target", nil]);
    } else if (target >= 0 && target != pressed) {
        motion[pressed].target = (target-pressed)*pitch;
        sendEvent([NSDictionary dictionaryWithObjectsAndKeys:@"reorder", @"kind",
            [self keyAt:pressed], @"key", [self keyAt:target], @"target", nil]);
    }
    gapIndex = pressed = -1;
    [self syncSlotSprings:NO];
}
- (void)keyDown:(NSEvent *)event {
    NSString *s = [event charactersIgnoringModifiers];
    if (![s length]) return;
    unichar key = [s characterAtIndex:0];
    if (tileDragging) {
        if (key == 27) {
            tileDragging = NO;
            [self sendTileDrag:@"cancel" point:NSZeroPoint];
            [(LayerWindow *)[self window] setKeyboardActive:NO];
            gapIndex = pressed = -1;
            [self syncSlotSprings:NO];
        }
        return;
    }
    if (dragging) { if (key == 27) [self finishDrag:-1]; return; }
    if (focus < 0) return;
    int n = [images count];
    BOOL used;
    NSArray *tiles = [state objectForKey:@"tiles"];
    int found = LMTypeToFindKey(&finding, event, focus, MIN(n, (int)[tiles count]), itemTitle, tiles, &used);
    if (used) { if (found != focus) [self focusSlot:found]; return; }
    LMTypeToFindReset(&finding);
    // At a side All Apps is the lowest slot, so the first one is the first pin.
    int first = edge == DockBottom ? 0 : 1;
    unichar back = edge == DockBottom ? NSLeftArrowFunctionKey : NSUpArrowFunctionKey;
    unichar forward = edge == DockBottom ? NSRightArrowFunctionKey : NSDownArrowFunctionKey;
    unichar inward = edge == DockBottom ? NSUpArrowFunctionKey
        : edge == DockLeft ? NSRightArrowFunctionKey : NSLeftArrowFunctionKey;
    if (key == 27) {
        [self focusSlot:-1];
        if (number(state, @"handle")) dockReveal((LayerWindow *)[self window], NO);
    }
    else if (key == NSHomeFunctionKey) [self focusSlot:first];
    else if (key == NSEndFunctionKey) [self focusSlot:(first+n-1)%n];
    else if (key == NSPageUpFunctionKey || key == NSPageDownFunctionKey) {
        if (scrollEnd > 1) {
            int step = MAX(1, (int)floor((viewEnd - viewStart) / (CGFloat)pitch) - 1);
            int cur = [self isScrollableIndex:focus] ? focus : (key == NSPageUpFunctionKey ? scrollEnd - 1 : 1);
            int next = MAX(1, MIN(scrollEnd - 1, cur + (key == NSPageUpFunctionKey ? -step : step)));
            [self focusSlot:next];
        }
    }
    else if (key == back || key == forward)
        [self focusSlot:(focus+n+(key == back ? -1 : 1))%n];
    else if (key == inward || (key == NSF10FunctionKey && ([event modifierFlags]&NSShiftKeyMask)))
        [self invoke:focus context:YES];
    else if (key == NSCarriageReturnCharacter || key == NSEnterCharacter || key == ' ') {
        if ([self motionsEnabled] && focus >= 0 && focus < n) {
            motion[focus].press.value = 1.0;
            motion[focus].press.velocity = 0.0;
            motion[focus].wash.value = 0.16;
            motion[focus].wash.velocity = 0.0;
        }
        [self invoke:focus context:NO];
        [self syncSlotSprings:NO];
    }
}
- (void)mouseUp:(NSEvent *)event {
    tabletSwipeTracking = NO;
    if (pressedChevron != 0) {
        int dir = pressedChevron;
        pressedChevron = 0;
        NSPoint p = [self convertPoint:[event locationInWindow] fromView:nil];
        if ([self hitChevronAtPoint:p] == dir) [self scrollByPage:dir];
        [self updateHoverAtPoint:p];
        [self setNeedsDisplay:YES];
        return;
    }
    if (tileDragging) {
        NSPoint p = [event locationInWindow];
        tileDragging = NO;
        [self sendTileDrag:@"drop" point:p];
        [(LayerWindow *)[self window] setKeyboardActive:NO];
        gapIndex = pressed = -1;
        [self syncSlotSprings:NO];
        return;
    }
    BOOL dropped = dragging;
    if (dragging) [self finishDrag:[self target:event]];
    else if (pressed >= 0 && pressed == [self hit:event]) [self invoke:pressed context:NO];
    pressed = -1;
    // The tiles are still moving after a drop. The next movement finds the one under the pointer.
    hover = dropped ? -1 : [self hit:event];
    [self syncSlotSprings:NO];
}
- (void)lumenAccessibilityPanel {}
- (NSString *)accessibilityLabel { return @"Dock"; }
- (NSArray *)lumenAccessibilityItemIDs { return [[state objectForKey:@"tiles"] valueForKey:@"key"]; }
- (NSString *)lumenAccessibilityLabelAtIndex:(NSUInteger)i {
    NSDictionary *item = [[state objectForKey:@"tiles"] objectAtIndex:i];
    NSString *explicit = [item objectForKey:@"accessibleLabel"];
    if ([explicit isKindOfClass:[NSString class]] && [explicit length]) return explicit;
    int count = number(item, @"count");
    NSString *actLabel = [item objectForKey:@"activityLabel"];
    return [NSString stringWithFormat:@"%@%@%@%@", [item objectForKey:@"title"],
        count ? [NSString stringWithFormat:@", %d window%@", count, count == 1 ? @"" : @"s"] : @"",
        number(item, @"active") ? @", active" : @"",
        ([actLabel isKindOfClass:[NSString class]] && [actLabel length])
            ? [NSString stringWithFormat:@", %@", actLabel] : @""];
}
- (NSRect)lumenAccessibilityFrameAtIndex:(NSUInteger)i { return [self slot:i]; }
- (NSIndexSet *)lumenAccessibilitySelection {
    return focus < 0 ? [NSIndexSet indexSet] : [NSIndexSet indexSetWithIndex:focus];
}
- (NSUInteger)lumenAccessibilityFocusIndex { return focus < 0 ? NSNotFound : focus; }
- (BOOL)lumenAccessibilityAllowsMultipleSelection { return NO; }
- (BOOL)lumenAccessibilitySetSelection:(NSIndexSet *)indexes {
    if (![indexes count]) { [self focusSlot:-1]; return YES; }
    return [indexes count] == 1 && [self lumenAccessibilityFocusAtIndex:[indexes firstIndex]];
}
- (BOOL)lumenAccessibilityFocusAtIndex:(NSUInteger)i {
    if (i >= [images count]) return NO;
    [self focusSlot:i];
    return YES;
}
- (BOOL)lumenAccessibilityActivateAtIndex:(NSUInteger)i {
    if (i >= [images count]) return NO;
    [self invoke:i context:NO];
    return YES;
}
- (void)drawHairlineAtAlong:(CGFloat)along {
    CGFloat d = [self depth];
    CGFloat pad = MAX(12.0, floor((d - iconSize) * 0.5));
    [[rgba([state objectForKey:@"ink"]) colorWithAlphaComponent:.24] setStroke];
    if (edge == DockBottom)
        [NSBezierPath strokeLineFromPoint:NSMakePoint(along, pad) toPoint:NSMakePoint(along, d - pad)];
    else {
        CGFloat y = NSHeight([self bounds]) - along;
        [NSBezierPath strokeLineFromPoint:NSMakePoint(pad, y) toPoint:NSMakePoint(d - pad, y)];
    }
}
- (void)drawTileAtIndex:(int)i dark:(BOOL)dark canAnimate:(BOOL)canAnimate {
    DockMotion *m = &motion[i];
    NSRect slot = [self shift:[self slot:i] along:round(m->x) inward:0];
    if (dropSlot == i || (dropTrashHighlight && [self isTrashAt:i])) {
        [[rgba([state objectForKey:@"accent"]) colorWithAlphaComponent:0.22] setFill];
        NSBezierPath *dropPath = [NSBezierPath bezierPathWithRoundedRect:NSInsetRect(slot, 1, 1) xRadius:13 yRadius:13];
        [dropPath fill];
        [dropPath setLineWidth:2.0];
        [rgba([state objectForKey:@"accent"]) setStroke];
        [dropPath stroke];
    }
    CGFloat pressVal = MAX(0.0, m->press.value);
    CGFloat slotRadius = LMInterpolateRadius(12.0, 8.0, MIN(1.25, pressVal));
    if (dragging && i == pressed) {
        slot = NSInsetRect([self shift:slot along:0 inward:5], -2, -2);
        [[NSColor colorWithCalibratedWhite:0 alpha:.23] setFill];
        [[NSBezierPath bezierPathWithRoundedRect:NSInsetRect(slot, 5, 5) xRadius:14 yRadius:14] fill];
    } else if (m->wash.value > 0.002) {
        [[rgba([state objectForKey:@"ink"]) colorWithAlphaComponent:MIN(0.32, m->wash.value)] setFill];
        [[NSBezierPath bezierPathWithRoundedRect:slot xRadius:slotRadius yRadius:slotRadius] fill];
    }
    if (focus == i) {
        NSBezierPath *ring = [NSBezierPath bezierPathWithRoundedRect:NSInsetRect(slot, 1, 1)
                                                             xRadius:slotRadius yRadius:slotRadius];
        [ring setLineWidth:2];
        [rgba([state objectForKey:@"accent"]) setStroke];
        [ring stroke];
    }
    CGFloat baseInset = (pitch - iconSize) * 0.5 + (i == 0 ? MAX(2.0, round(iconSize * 0.1)) : 0.0);
    NSRect iconRect = NSInsetRect(slot, baseInset, baseInset);
    CGFloat lift = 0.0;
    if (!dragging && canAnimate) {
        CGFloat scale = 1.0 - LMSpringCompression * m->press.value;
        CGFloat iconW = NSWidth(iconRect) * scale;
        CGFloat iconH = NSHeight(iconRect) * scale;
        lift = 2.0 * MAX(0.0, m->lift.value) * (1.0 - MIN(1.0, pressVal));
        iconRect = [self shift:NSMakeRect(NSMidX(slot) - iconW * 0.5, NSMidY(slot) - iconH * 0.5, iconW, iconH)
                         along:0 inward:lift];
    }
    [[images objectAtIndex:i] drawInRect:iconRect fromRect:NSZeroRect
                               operation:NSCompositeSourceOver fraction:1];
    NSDictionary *item = [[state objectForKey:@"tiles"] objectAtIndex:i];
    int count = number(item, @"count");
    CGFloat pillW = MAX(0.0, m->pill.value);
    if (pillW >= 0.75) {
        BOOL active = count > 0 && number(item, @"active");
        CGFloat drawW = MAX((CGFloat)LMSizeDockLineHeight, pillW);
        CGFloat pillR = LMSizeDockLineHeight * 0.5;
        // Keep the running mark flush along the display-facing edge even when icons scale down.
        NSRect pillRect = edge == DockBottom
            ? NSMakeRect(NSMidX(slot) - drawW * 0.5, LMSizeDockInset + 2.0, drawW, LMSizeDockLineHeight)
            : NSMakeRect(edge == DockLeft ? LMSizeDockInset + 2.0 : [self depth] - LMSizeDockInset - 2.0 - LMSizeDockLineHeight,
                         NSMidY(slot) - drawW * 0.5, LMSizeDockLineHeight, drawW);
        NSColor *pillColor = rgba([state objectForKey:active ? @"accent" : @"ink"]);
        if (!count)
            pillColor = [pillColor colorWithAlphaComponent:MIN(1.0, pillW / (CGFloat)LMSizeDockOpenWidth)];
        [pillColor setFill];
        [[NSBezierPath bezierPathWithRoundedRect:pillRect xRadius:pillR yRadius:pillR] fill];
    }
    if (count > 1) {
        NSString *label = count > 99 ? @"99+" : [NSString stringWithFormat:@"%d", count];
        NSDictionary *font = shellFont(count > 99 ? 10 : 11, YES,
            dark ? LMRawColor(0x0b101d) : [NSColor whiteColor]);
        CGFloat textW = ceil([label sizeWithAttributes:font].width);
        CGFloat badgeH = 18.0;
        CGFloat badgeW = MAX(badgeH, textW + 10.0);
        // The number keeps clear of the mark at the right edge.
        NSRect badge = [self shift:NSMakeRect(edge == DockRight ? NSMinX(slot) + 3.0 : NSMaxX(slot) - badgeW - 3.0,
                                              NSMaxY(slot) - badgeH - 2.0, badgeW, badgeH)
                             along:0 inward:round(lift * 0.5)];
        NSBezierPath *halo = [NSBezierPath bezierPathWithRoundedRect:NSInsetRect(badge, -1.25, -1.25)
                                                             xRadius:(badgeH + 2.5) * 0.5
                                                             yRadius:(badgeH + 2.5) * 0.5];
        [[rgba([state objectForKey:@"fill"]) colorWithAlphaComponent:0.94] setFill];
        [halo fill];
        NSBezierPath *pillBadge = [NSBezierPath bezierPathWithRoundedRect:badge
                                                                  xRadius:badgeH * 0.5
                                                                  yRadius:badgeH * 0.5];
        [rgba([state objectForKey:@"ink"]) setFill];
        [pillBadge fill];
        NSRect labelBox = badge;
        labelBox.origin.x += floor((badgeW - [label sizeWithAttributes:font].width) * 0.5);
        shellText(label, labelBox, font);
    }
    NSArray *cardBgValues = [state objectForKey:@"cardBg"] ?: [state objectForKey:@"fill"];
    drawDockActivityBadge(iconRect, item, rgba(cardBgValues),
        rgba([state objectForKey:@"ink"]), rgba([state objectForKey:@"accent"]));
}
- (void)drawFadeEdge:(int)dir {
    CGFloat fl = [self fadeLength];
    if (fl < 2.0) return;
    NSColor *base = rgba([state objectForKey:@"fill"]);
    int totalPx = (int)ceil(fl);
    CGFloat a0 = floor(dir < 0 ? viewStart : (viewEnd - (CGFloat)totalPx));
    CGFloat d = [self depth];
    // Non-overlapping 1-point slices: solid in the outer third so icons vanish cleanly
    // before the chevron, then smoothstep fade over the inner two-thirds.
    for (int px = 0; px < totalPx; px++) {
        CGFloat t = ((CGFloat)px + 0.5) / (CGFloat)totalPx;
        CGFloat u = dir < 0 ? (1.0 - t) : t;
        CGFloat ramp = MIN(1.0, u / 0.68);
        CGFloat alpha = ramp * ramp * (3.0 - 2.0 * ramp);
        if (alpha <= 0.004) continue;
        CGFloat p0 = a0 + (CGFloat)px;
        [[base colorWithAlphaComponent:alpha] setFill];
        NSRect slice = edge == DockBottom
            ? NSMakeRect(p0, 2.0, 1.0, d - 4.0)
            : NSMakeRect(edge == DockRight ? 1.0 : 0.0, NSHeight([self bounds]) - p0 - 1.0, d - 1.0, 1.0);
        NSRectFillUsingOperation(slice, NSCompositeSourceAtop);
    }
}
- (void)drawChevron:(int)dir dark:(BOOL)dark {
    NSRect hitRect = [self chevronRectForDirection:dir];
    if (NSIsEmptyRect(hitRect)) return;
    BOOL isHover = (hoverChevron == dir);
    BOOL isPressed = (pressedChevron == dir);
    NSColor *ink = rgba([state objectForKey:@"ink"]);
    NSRect pill = edge == DockBottom
        ? NSMakeRect(floor(NSMidX(hitRect) - 10.0), floor(NSMidY(hitRect) - 14.0), 20.0, 28.0)
        : NSMakeRect(floor(NSMidX(hitRect) - 14.0), floor(NSMidY(hitRect) - 10.0), 28.0, 20.0);
    CGFloat fillAlpha = isPressed ? 0.22 : (isHover ? 0.14 : (dark ? 0.08 : 0.06));
    [[ink colorWithAlphaComponent:fillAlpha] setFill];
    [[NSBezierPath bezierPathWithRoundedRect:pill xRadius:8.0 yRadius:8.0] fill];

    CGFloat cx = NSMidX(pill), cy = NSMidY(pill);
    NSBezierPath *glyph = [NSBezierPath bezierPath];
    if (edge == DockBottom) {
        CGFloat apex = dir < 0 ? -2.2 : 2.2;
        [glyph moveToPoint:NSMakePoint(cx - apex, cy + 4.0)];
        [glyph lineToPoint:NSMakePoint(cx + apex, cy)];
        [glyph lineToPoint:NSMakePoint(cx - apex, cy - 4.0)];
    } else {
        // Unflipped: y grows upward, so back (up) points +y and forward (down) points -y.
        CGFloat apex = dir < 0 ? 2.2 : -2.2;
        [glyph moveToPoint:NSMakePoint(cx - 4.0, cy - apex)];
        [glyph lineToPoint:NSMakePoint(cx, cy + apex)];
        [glyph lineToPoint:NSMakePoint(cx + 4.0, cy - apex)];
    }
    [glyph setLineWidth:1.75];
    [glyph setLineCapStyle:NSRoundLineCapStyle];
    [glyph setLineJoinStyle:NSRoundLineJoinStyle];
    [[ink colorWithAlphaComponent:isHover || isPressed ? 0.96 : 0.62] setStroke];
    [glyph stroke];

    int offStatus = [self offscreenStatusForDirection:dir];
    if (offStatus > 0) {
        CGFloat dotR = offStatus == 2 ? 2.5 : 2.0;
        CGFloat dx = edge == DockBottom ? cx
            : (edge == DockLeft ? LMSizeDockInset + 3.0 : [self depth] - LMSizeDockInset - 3.0);
        CGFloat dy = edge == DockBottom ? LMSizeDockInset + 3.0 : cy;
        NSColor *dotColor = offStatus == 2
            ? rgba([state objectForKey:@"accent"])
            : [ink colorWithAlphaComponent:0.65];
        [dotColor setFill];
        [[NSBezierPath bezierPathWithOvalInRect:NSMakeRect(dx - dotR, dy - dotR, dotR * 2.0, dotR * 2.0)] fill];
    }
}
- (void)drawRect:(NSRect)rect {
    NSRectFillUsingOperation(rect, NSCompositeClear);
    BOOL dark = number(state, @"dark") != 0;
    BOOL canAnimate = [self motionsEnabled];
    int count = (int)[images count];
    [rgba([state objectForKey:@"fill"]) setFill];
    if (edge == DockBottom) {
        NSRect plateRect = NSInsetRect([self bounds], .5, .5);
        NSBezierPath *plate = [NSBezierPath bezierPathWithRoundedRect:plateRect
                                                              xRadius:LMRadiusDock yRadius:LMRadiusDock];
        [plate fill];
        [NSGraphicsContext saveGraphicsState];
        [plate addClip];
        [[NSColor colorWithCalibratedWhite:1.0 alpha:dark ? 0.10 : 0.42] setStroke];
        [NSBezierPath strokeLineFromPoint:NSMakePoint(NSMinX(plateRect) + LMRadiusDock * 0.5, NSMaxY(plateRect) - 1.0)
                                  toPoint:NSMakePoint(NSMaxX(plateRect) - LMRadiusDock * 0.5, NSMaxY(plateRect) - 1.0)];
        [NSGraphicsContext restoreGraphicsState];
        [rgba([state objectForKey:@"border"]) setStroke];
        [plate stroke];
    } else {
        // Flush with the panel, the display's edge and its bottom. Only the side toward the windows has a rim.
        NSRectFill([self bounds]);
        [rgba([state objectForKey:@"border"]) setFill];
        NSRectFillUsingOperation(NSMakeRect(edge == DockLeft ? NSWidth([self bounds]) - 1 : 0, 0,
                                            1, NSHeight([self bounds])), NSCompositeSourceOver);
    }

    // Fixed anchor hairlines when the middle strip scrolls.
    if (overflows) {
        if (edge == DockBottom) [self drawHairlineAtAlong:viewStart - 4.5];
        [self drawHairlineAtAlong:viewEnd + 4.5];
    }

    // Fixed anchors: All Apps, System Settings, Trash.
    if (count > 0) [self drawTileAtIndex:0 dark:dark canAnimate:canAnimate];
    for (int i = scrollEnd; i < count; i++)
        [self drawTileAtIndex:i dark:dark canAnimate:canAnimate];

    // Middle scrollable strip, clipped strictly to the viewport when scrolling.
    [NSGraphicsContext saveGraphicsState];
    if (maxScroll > 0.5) [NSBezierPath clipRect:[self viewportRect]];
    if (separated) {
        CGFloat along = [self slotStart:pinned] - 6.5 + round(motion[count].x);
        [self drawHairlineAtAlong:along];
    }
    if (dragging && gapIndex >= 0) {
        [[rgba([state objectForKey:@"ink"]) colorWithAlphaComponent:.12] setFill];
        NSRect gap = [self isPinning] ? [self slotFrom:[self pinnedStart:gapIndex]] : [self slot:gapIndex];
        [[NSBezierPath bezierPathWithRoundedRect:gap xRadius:13 yRadius:13] fill];
    }
    for (int i = 1; i < scrollEnd; i++) {
        if (dragging && i == pressed) continue;
        if (maxScroll > 0.5) {
            CGFloat s0 = [self slotStart:i] + round(motion[i].x);
            if (s0 + pitch < viewStart - 2.0 || s0 > viewEnd + 2.0) continue;
        }
        [self drawTileAtIndex:i dark:dark canAnimate:canAnimate];
    }
    [NSGraphicsContext restoreGraphicsState];

    if (maxScroll > 0.5) {
        if ([self canScrollBack]) {
            [self drawFadeEdge:-1];
            [self drawChevron:-1 dark:dark];
        }
        if ([self canScrollForward]) {
            [self drawFadeEdge:1];
            [self drawChevron:1 dark:dark];
        }
    }

    // Actively dragged tile glides above the viewport clip so it can reach Trash.
    if (dragging && pressed >= 1 && pressed < scrollEnd)
        [self drawTileAtIndex:pressed dark:dark canAnimate:canAnimate];

    if (dropPinZone || dropPinHighlight) {
        int lastIdx = MAX(0, count - 1);
        NSRect before = [self slot:lastIdx];
        CGFloat d = [self depth];
        NSRect pinHint = edge == DockBottom
            ? NSMakeRect(NSMinX(before) - 5.0, LMSizeDockInset + 4.0, 3.0, d - 2.0 * (LMSizeDockInset + 4.0))
            : NSMakeRect(LMSizeDockInset + 4.0, NSMaxY(before) + 2.0, d - 2.0 * (LMSizeDockInset + 4.0), 3.0);
        [rgba([state objectForKey:@"accent"]) setFill];
        [[NSBezierPath bezierPathWithRoundedRect:pinHint xRadius:1.5 yRadius:1.5] fill];
    }
}
- (void)dealloc {
    [timer invalidate];
    free(motion);
    LMTypeToFindReset(&finding);
    [state release];
    [self hideTip];
    [images release];
    [super dealloc];
}
@end

// ---------------------------------------------------------------------------
// AppKit Dock Context Menu (grouped Quick Actions + Recent Files)
// ---------------------------------------------------------------------------

static NSString *dockMenuGroupOf(NSString *key) {
    if ([key hasPrefix:@"window:"]) return @"window";
    if ([key hasPrefix:@"action:"]) return @"action";
    if ([key hasPrefix:@"recent:"] || [key isEqual:@"recent-clear"]) return @"recent";
    if ([key hasPrefix:@"tile-"]) return @"tile";
    if ([key hasPrefix:@"pair-"]) return @"pair";
    if ([key hasPrefix:@"stack-"]) return @"stack";
    return @"app";
}

static LMIcon dockIconForKind(NSString *kind) {
    if ([kind isEqual:@"folder"]) return LMIconFolder;
    if ([kind isEqual:@"image"]) return LMIconImage;
    if ([kind isEqual:@"audio"]) return LMIconAudio;
    if ([kind isEqual:@"video"]) return LMIconVideo;
    if ([kind isEqual:@"archive"]) return LMIconArchive;
    if ([kind isEqual:@"package"]) return LMIconPackage;
    return LMIconDocument;
}

static LMIcon dockIconForPath(NSString *path) {
    NSString *ext = [[path pathExtension] lowercaseString];
    if ([ext isEqual:@"png"] || [ext isEqual:@"jpg"] || [ext isEqual:@"jpeg"] ||
        [ext isEqual:@"webp"] || [ext isEqual:@"gif"] || [ext isEqual:@"svg"]) return LMIconImage;
    if ([ext isEqual:@"mp3"] || [ext isEqual:@"wav"] || [ext isEqual:@"flac"] ||
        [ext isEqual:@"m4a"] || [ext isEqual:@"ogg"] || [ext isEqual:@"opus"]) return LMIconAudio;
    if ([ext isEqual:@"mp4"] || [ext isEqual:@"mkv"] || [ext isEqual:@"webm"] ||
        [ext isEqual:@"mov"] || [ext isEqual:@"avi"]) return LMIconVideo;
    if (LMArchiveIsFilename(path)) return LMIconArchive;
    if ([ext isEqual:@"deb"] || [ext isEqual:@"rpm"]) return LMIconPackage;
    return LMIconDocument;
}

@interface DockContextMenu : NSObject {
    LayerWindow *window;
}
- (void)close;
- (void)receive:(NSDictionary *)message;
- (void)syncOutputs:(NSDictionary *)walls;
@end

@interface DockContextMenuView : NSView <LMAccessibleCollection> {
    DockContextMenu *owner;
    NSDictionary *state;
    NSMutableArray *entries; // dicts: {kind: row|sep|hdr, rowIndex, key, title, y, h}
    int selected, hoverIdx;
    LMTypeToFind finding;
    CGFloat cardHeight;
}
- (id)initWithMenuOwner:(DockContextMenu *)menu;
- (void)update:(NSDictionary *)message;
@end

@implementation DockContextMenuView
- (BOOL)isFlipped { return YES; }
- (BOOL)acceptsFirstResponder { return YES; }
- (id)initWithMenuOwner:(DockContextMenu *)menu {
    self = [super initWithFrame:NSMakeRect(0, 0, 2, 2)];
    owner = menu;
    entries = [NSMutableArray new];
    selected = 0;
    hoverIdx = -1;
    return self;
}
- (NSArray *)selectableEntries {
    NSMutableArray *out = [NSMutableArray array];
    for (NSDictionary *e in entries) {
        if ([[e objectForKey:@"kind"] isEqual:@"row"]) [out addObject:e];
    }
    return out;
}
- (void)rebuildEntries {
    [entries removeAllObjects];
    NSArray *rows = [state objectForKey:@"rows"];
    NSString *prevGrp = nil;
    CGFloat y = 6.0;
    for (NSUInteger i = 0; i < [rows count]; i++) {
        NSDictionary *row = [rows objectAtIndex:i];
        NSString *key = [row objectForKey:@"key"] ?: @"";
        NSString *grp = dockMenuGroupOf(key);
        if (prevGrp && ![grp isEqual:prevGrp]) {
            [entries addObject:[NSDictionary dictionaryWithObjectsAndKeys:
                @"sep", @"kind", [NSNumber numberWithDouble:y], @"y", [NSNumber numberWithDouble:9.0], @"h", nil]];
            y += 9.0;
        }
        if ([grp isEqual:@"recent"] && ![prevGrp isEqual:@"recent"]) {
            [entries addObject:[NSDictionary dictionaryWithObjectsAndKeys:
                @"hdr", @"kind", @"Recent Files", @"title",
                [NSNumber numberWithDouble:y], @"y", [NSNumber numberWithDouble:22.0], @"h", nil]];
            y += 22.0;
        }
        if ([grp isEqual:@"tile"] && ![prevGrp isEqual:@"tile"]) {
            [entries addObject:[NSDictionary dictionaryWithObjectsAndKeys:
                @"hdr", @"kind", @"Tile Window", @"title",
                [NSNumber numberWithDouble:y], @"y", [NSNumber numberWithDouble:22.0], @"h", nil]];
            y += 22.0;
        }
        [entries addObject:[NSDictionary dictionaryWithObjectsAndKeys:
            @"row", @"kind",
            [NSNumber numberWithUnsignedInteger:i], @"rowIndex",
            key, @"key",
            [row objectForKey:@"title"] ?: @"", @"title",
            [NSNumber numberWithDouble:y], @"y",
            [NSNumber numberWithDouble:36.0], @"h", nil]];
        y += 36.0;
        prevGrp = grp;
    }
    cardHeight = y + 6.0;
}
- (NSRect)cardRect {
    NSRect bounds = [self bounds];
    CGFloat w = MIN(360.0, MAX(200.0, NSWidth(bounds) - 24.0));
    CGFloat taken = dockEdge(state) == DockBottom ? number(state, @"bottom") : LMSizePanel;
    CGFloat h = MIN(cardHeight, MAX(48.0, NSHeight(bounds) - taken - 24.0));
    return dockCard(state, bounds.size, NSMakeSize(w, h), 14.0, 0.0);
}
- (NSRect)rectForEntry:(NSDictionary *)entry {
    NSRect card = [self cardRect];
    return NSMakeRect(NSMinX(card) + 6.0, NSMinY(card) + [[entry objectForKey:@"y"] doubleValue],
                      NSWidth(card) - 12.0, [[entry objectForKey:@"h"] doubleValue]);
}
- (void)update:(NSDictionary *)message {
    NSString *prevKey = nil;
    NSArray *oldSel = [self selectableEntries];
    if (selected >= 0 && selected < (int)[oldSel count]) {
        prevKey = [[[[oldSel objectAtIndex:selected] objectForKey:@"key"] retain] autorelease];
    }
    [state release];
    state = [message retain];
    [self rebuildEntries];
    NSArray *sel = [self selectableEntries];
    selected = 0;
    if (prevKey) {
        for (NSUInteger i = 0; i < [sel count]; i++) {
            if ([[[sel objectAtIndex:i] objectForKey:@"key"] isEqual:prevKey]) {
                selected = (int)i;
                break;
            }
        }
    }
    hoverIdx = -1;
    [self setNeedsDisplay:YES];
    LMAccessibilityCollectionDidChange(self);
}
- (void)dismiss {
    sendEvent([NSDictionary dictionaryWithObject:@"launcherClosed" forKey:@"kind"]);
    [owner close];
}
- (void)activateSelected {
    NSArray *sel = [self selectableEntries];
    if (selected < 0 || selected >= (int)[sel count]) return;
    NSDictionary *entry = [sel objectAtIndex:selected];
    sendEvent([NSDictionary dictionaryWithObjectsAndKeys:
        @"launcherAction", @"kind",
        [state objectForKey:@"generation"], @"generation",
        [entry objectForKey:@"rowIndex"], @"index", nil]);
    [owner close];
}
- (void)keyDown:(NSEvent *)event {
    NSString *s = [event charactersIgnoringModifiers];
    if (![s length]) return;
    unichar key = [s characterAtIndex:0];
    NSArray *sel = [self selectableEntries];
    int n = (int)[sel count];
    BOOL used;
    int found = LMTypeToFindKey(&finding, event, selected, n, itemTitle, sel, &used);
    if (used) {
        if (found != selected) { selected = found; [self setNeedsDisplay:YES]; LMAccessibilityCollectionDidChange(self); }
        return;
    }
    LMTypeToFindReset(&finding);
    if (key == 27) [self dismiss];
    else if (key == NSCarriageReturnCharacter || key == NSEnterCharacter || key == ' ') [self activateSelected];
    else if (key == NSDownArrowFunctionKey && n > 0) { selected = (selected + 1) % n; [self setNeedsDisplay:YES]; LMAccessibilityCollectionDidChange(self); }
    else if (key == NSUpArrowFunctionKey && n > 0) { selected = (selected + n - 1) % n; [self setNeedsDisplay:YES]; LMAccessibilityCollectionDidChange(self); }
    else if (key == NSHomeFunctionKey && n > 0) { selected = 0; [self setNeedsDisplay:YES]; LMAccessibilityCollectionDidChange(self); }
    else if (key == NSEndFunctionKey && n > 0) { selected = n - 1; [self setNeedsDisplay:YES]; LMAccessibilityCollectionDidChange(self); }
}
- (int)hitSelectable:(NSPoint)p {
    NSArray *sel = [self selectableEntries];
    for (int i = 0; i < (int)[sel count]; i++) {
        if (NSPointInRect(p, [self rectForEntry:[sel objectAtIndex:i]])) return i;
    }
    return -1;
}
- (void)mouseMoved:(NSEvent *)event {
    NSPoint p = [self convertPoint:[event locationInWindow] fromView:nil];
    int next = [self hitSelectable:p];
    if (next != hoverIdx) {
        hoverIdx = next;
        if (next >= 0) { selected = next; LMAccessibilityCollectionDidChange(self); }
        [self setNeedsDisplay:YES];
    }
}
- (void)mouseExited:(NSEvent *)event {
    if (hoverIdx != -1) { hoverIdx = -1; [self setNeedsDisplay:YES]; }
}
- (void)rightMouseDown:(NSEvent *)event { [self dismiss]; }
- (void)mouseDown:(NSEvent *)event {
    NSPoint p = [self convertPoint:[event locationInWindow] fromView:nil];
    if (!NSPointInRect(p, [self cardRect])) { [self dismiss]; return; }
    int hit = [self hitSelectable:p];
    if (hit >= 0) { selected = hit; [self activateSelected]; }
}
- (void)drawRect:(NSRect)dirty {
    NSRectFillUsingOperation(dirty, NSCompositeClear);
    if (!state) return;
    LMPalette pal = LMPaletteCurrent();
    NSColor *ink = LMColorInk();
    NSColor *muted = LMColorMuted();
    NSColor *accent = LMColorAccentText();
    NSRect card = [self cardRect];
    NSBezierPath *plate = [NSBezierPath bezierPathWithRoundedRect:card xRadius:LMRadiusOverlay yRadius:LMRadiusOverlay];
    [NSGraphicsContext saveGraphicsState];
    NSShadow *shadow = [[[NSShadow alloc] init] autorelease];
    [shadow setShadowColor:[NSColor colorWithCalibratedWhite:0 alpha:pal.dark ? 0.44 : 0.20]];
    [shadow setShadowOffset:NSMakeSize(0, -4)];
    [shadow setShadowBlurRadius:16];
    [shadow set];
    [LMColorSurfaceBg() setFill];
    [plate fill];
    [NSGraphicsContext restoreGraphicsState];
    [LMColorBorder() setStroke];
    [plate setLineWidth:LMStrokeRule];
    [plate stroke];

    int selIdx = 0;
    for (NSDictionary *entry in entries) {
        NSString *kind = [entry objectForKey:@"kind"];
        NSRect r = [self rectForEntry:entry];
        if ([kind isEqual:@"sep"]) {
            [LMColorBorder() setFill];
            NSRectFill(NSMakeRect(NSMinX(r) + 6, round(NSMidY(r)), NSWidth(r) - 12, 1));
            continue;
        }
        if ([kind isEqual:@"hdr"]) {
            shellText([entry objectForKey:@"title"], NSInsetRect(r, 10, 0), shellFont(11, YES, muted));
            continue;
        }
        BOOL isSel = (selIdx == selected);
        BOOL isHov = (selIdx == hoverIdx);
        NSBezierPath *rowPath = [NSBezierPath bezierPathWithRoundedRect:r xRadius:LMRadiusControl yRadius:LMRadiusControl];
        if (isSel) {
            [LMColorAccentSoft() setFill];
            [rowPath fill];
        } else if (isHov) {
            [[ink colorWithAlphaComponent:LMOpacityHover] setFill];
            [rowPath fill];
        }
        NSString *key = [entry objectForKey:@"key"] ?: @"";
        NSString *title = [entry objectForKey:@"title"] ?: @"";
        CGFloat textLead = 10.0;
        if ([key hasPrefix:@"recent:"]) {
            NSString *path = [key substringFromIndex:[@"recent:" length]];
            LMDrawIcon(dockIconForPath(path), NSMakeRect(NSMinX(r) + 10, round(NSMidY(r) - 8), 16, 16),
                       isSel ? accent : muted, NO);
            textLead = 32.0;
        }
        shellText(title, NSMakeRect(NSMinX(r) + textLead, NSMinY(r), MAX(12, NSWidth(r) - textLead - 10), NSHeight(r)),
                  shellFont(14, isSel, isSel ? accent : ink));
        selIdx++;
    }
}
- (NSString *)accessibilityLabel { return @"Dock menu"; }
- (BOOL)lumenAccessibilityAllowsMultipleSelection { return NO; }
- (NSArray *)lumenAccessibilityItemIDs {
    NSMutableArray *ids = [NSMutableArray array];
    for (NSDictionary *e in [self selectableEntries]) [ids addObject:[e objectForKey:@"key"]];
    return ids;
}
- (NSString *)lumenAccessibilityLabelAtIndex:(NSUInteger)i {
    return [[[self selectableEntries] objectAtIndex:i] objectForKey:@"title"];
}
- (NSRect)lumenAccessibilityFrameAtIndex:(NSUInteger)i {
    return [self rectForEntry:[[self selectableEntries] objectAtIndex:i]];
}
- (NSIndexSet *)lumenAccessibilitySelection {
    return [[self selectableEntries] count] ? [NSIndexSet indexSetWithIndex:selected] : [NSIndexSet indexSet];
}
- (NSUInteger)lumenAccessibilityFocusIndex {
    return [[self selectableEntries] count] ? selected : NSNotFound;
}
- (BOOL)lumenAccessibilitySetSelection:(NSIndexSet *)indexes {
    return [indexes count] == 1 && [self lumenAccessibilityFocusAtIndex:[indexes firstIndex]];
}
- (BOOL)lumenAccessibilityFocusAtIndex:(NSUInteger)i {
    if (i >= [[self selectableEntries] count]) return NO;
    selected = (int)i;
    [self setNeedsDisplay:YES];
    LMAccessibilityCollectionDidChange(self);
    return YES;
}
- (BOOL)lumenAccessibilityActivateAtIndex:(NSUInteger)i {
    if (![self lumenAccessibilityFocusAtIndex:i]) return NO;
    [self activateSelected];
    return YES;
}
- (void)dealloc {
    LMTypeToFindReset(&finding);
    [state release];
    [entries release];
    [super dealloc];
}
@end

@implementation DockContextMenu
- (void)close {
    [window close];
    [window autorelease];
    window = nil;
}
- (void)syncOutputs:(NSDictionary *)walls {
    if (window && [window output] && ![walls objectForKey:[window output]]) {
        [self close];
        sendEvent([NSDictionary dictionaryWithObject:@"launcherClosed" forKey:@"kind"]);
    }
}
- (void)receive:(NSDictionary *)message {
    if (!number(message, @"show") && !window) return;
    if (number(message, @"show")) {
        [self close];
        id output = [message objectForKey:@"output"];
        DockContextMenuView *view = [[DockContextMenuView alloc] initWithMenuOwner:self];
        window = [[LayerWindow alloc] initOn:output == [NSNull null] ? nil : output view:view
            role:@"lumenstep-dock-menu" layer:Overlay anchors:AllEdges zone:-1 bottom:0];
        [view release];
        if (!window) {
            sendEvent([NSDictionary dictionaryWithObject:@"launcherClosed" forKey:@"kind"]);
            return;
        }
        [window setAcceptsMouseMovedEvents:YES];
        [window setKeyboardActive:YES];
    }
    [(DockContextMenuView *)[window contentView] update:message];
}
@end

// ---------------------------------------------------------------------------
// AppKit Temporary-plane Folder Stack Popover (+ Quick Look card & drag-out)
// ---------------------------------------------------------------------------

@interface DockStackController : NSObject {
    LayerWindow *window;
    int serial;
}
- (void)close:(BOOL)notify;
- (void)receive:(NSDictionary *)message;
- (void)syncOutputs:(NSDictionary *)walls;
@end

@interface DockStackView : NSView <LMAccessibleCollection> {
    DockStackController *owner;
    NSDictionary *state;
    NSImage *qlImage;
    LMSpring entrance;
    NSTimer *animTimer;
    int selected, hoverRow, pressedRow;
    LMTypeToFind finding;
    NSPoint dragStart;
    BOOL draggingItem;
}
- (id)initWithStackOwner:(DockStackController *)controller;
- (void)update:(NSDictionary *)message;
- (void)stopAnimation;
@end

@implementation DockStackView
- (BOOL)isFlipped { return YES; }
- (BOOL)acceptsFirstResponder { return YES; }
- (id)initWithStackOwner:(DockStackController *)controller {
    self = [super initWithFrame:NSMakeRect(0, 0, 2, 2)];
    owner = controller;
    selected = 0;
    hoverRow = pressedRow = -1;
    entrance = (LMSpring){.value = 0.0, .destination = 0.0, .spec = LMSpringSpatialDefault, .quantum = 0.01};
    return self;
}
- (BOOL)isReduced {
    return LMReducedMotion() || number(state, @"reducedMotion") != 0;
}
- (void)stopAnimation {
    [animTimer invalidate];
    [animTimer release];
    animTimer = nil;
}
- (void)startEntrance {
    NSTimeInterval now = LMMotionNow();
    BOOL instant = [self isReduced];
    entrance.value = instant ? 1.0 : 0.0;
    entrance.velocity = 0.0;
    LMSpringTargetSpatial(&entrance, 1.0, now, LMSpringSpatialDefault, 0.01, instant);
    if (!instant && !animTimer) {
        animTimer = [[NSTimer scheduledTimerWithTimeInterval:1.0/60.0 target:self
            selector:@selector(tickEntrance:) userInfo:nil repeats:YES] retain];
    }
}
- (void)tickEntrance:(NSTimer *)sender {
    BOOL moving = LMSpringAdvance(&entrance, LMMotionNow());
    [self setNeedsDisplay:YES];
    if (!moving) [self stopAnimation];
}
- (NSArray *)items {
    NSArray *arr = [state objectForKey:@"items"];
    return [arr isKindOfClass:[NSArray class]] ? arr : [NSArray array];
}
- (NSDictionary *)quickLook {
    id ql = [state objectForKey:@"quickLook"];
    return [ql isKindOfClass:[NSDictionary class]] ? ql : nil;
}
- (NSRect)cardRect {
    NSRect bounds = [self bounds];
    CGFloat w = MIN((CGFloat)LMSizePopover, MAX(220.0, NSWidth(bounds) - 24.0));
    int count = (int)[[self items] count];
    CGFloat bodyH = count > 0 ? MIN(count * 42.0, 420.0) : 56.0;
    CGFloat h = 58.0 + bodyH + 46.0;
    CGFloat slide = [self isReduced] ? 0.0 : round((1.0 - entrance.value) * 14.0);
    return dockCard(state, bounds.size, NSMakeSize(w, h), 16.0, slide);
}
- (NSRect)qlCardRect {
    if (![self quickLook]) return NSZeroRect;
    NSRect bounds = [self bounds];
    NSRect main = [self cardRect];
    CGFloat w = NSWidth(main);
    CGFloat h = qlImage ? 290.0 : 240.0;
    CGFloat x = NSMaxX(main) + 10.0;
    if (x + w > NSWidth(bounds) - 12.0) x = NSMinX(main) - w - 10.0;
    if (x < 12.0) x = MAX(12.0, NSWidth(bounds) - w - 12.0);
    // Level with the end of the stack that is nearer its slot: the bottom above a Dock, the top beside one.
    CGFloat y = dockEdge(state) == DockBottom ? MAX(16.0, NSMaxY(main) - h)
                                              : MIN(NSMinY(main), NSHeight(bounds) - h - 12.0);
    return NSMakeRect(x, y, w, h);
}
- (NSRect)sortRecentRect {
    NSRect c = [self cardRect];
    return NSMakeRect(NSMaxX(c) - 122.0, NSMinY(c) + 12.0, 56.0, 26.0);
}
- (NSRect)sortNameRect {
    NSRect c = [self cardRect];
    return NSMakeRect(NSMaxX(c) - 62.0, NSMinY(c) + 12.0, 50.0, 26.0);
}
- (NSRect)openFilesRect {
    NSRect c = [self cardRect];
    return NSMakeRect(NSMaxX(c) - 116.0, NSMaxY(c) - 38.0, 104.0, 28.0);
}
- (NSRect)rowRect:(int)i {
    NSRect c = [self cardRect];
    return NSMakeRect(NSMinX(c) + 8.0, NSMinY(c) + 56.0 + i * 42.0, NSWidth(c) - 16.0, 40.0);
}
- (NSRect)qlCloseRect {
    NSRect q = [self qlCardRect];
    return NSMakeRect(NSMinX(q) + 12.0, NSMaxY(q) - 38.0, 72.0, 28.0);
}
- (NSRect)qlOpenRect {
    NSRect q = [self qlCardRect];
    return NSMakeRect(NSMaxX(q) - 84.0, NSMaxY(q) - 38.0, 72.0, 28.0);
}
- (void)sendStackAction:(NSString *)action extra:(NSDictionary *)extra {
    NSMutableDictionary *msg = [NSMutableDictionary dictionaryWithObjectsAndKeys:
        @"launcherStack", @"kind",
        action, @"action",
        [NSNumber numberWithInt:number(state, @"serial")], @"serial", nil];
    if (extra) [msg addEntriesFromDictionary:extra];
    sendEvent(msg);
}
- (void)update:(NSDictionary *)message {
    BOOL first = (state == nil);
    [state release];
    state = [message retain];
    selected = number(state, @"selectedIndex");
    [qlImage release];
    qlImage = nil;
    NSDictionary *ql = [self quickLook];
    NSString *b64 = ql ? [ql objectForKey:@"image_png_b64"] : nil;
    if ([b64 isKindOfClass:[NSString class]] && [b64 length]) {
        NSData *data = [[NSData alloc] initWithBase64EncodedString:b64 options:0];
        qlImage = [LMPhotoMake(data, 1024, NULL) retain];
        [data release];
    }
    if (first) [self startEntrance];
    [self setNeedsDisplay:YES];
    LMAccessibilityCollectionDidChange(self);
}
- (void)openSelected {
    NSArray *items = [self items];
    if (selected >= 0 && selected < (int)[items count]) {
        NSString *path = [[items objectAtIndex:selected] objectForKey:@"path"];
        [self sendStackAction:@"openItem" extra:[NSDictionary dictionaryWithObject:path forKey:@"path"]];
        [owner close:NO];
    }
}
- (void)moveTo:(int)i {
    selected = i;
    [self sendStackAction:@"select" extra:[NSDictionary dictionaryWithObject:[NSNumber numberWithInt:i] forKey:@"index"]];
    [self setNeedsDisplay:YES];
    LMAccessibilityCollectionDidChange(self);
}
- (void)keyDown:(NSEvent *)event {
    NSString *s = [event charactersIgnoringModifiers];
    if (![s length]) return;
    unichar key = [s characterAtIndex:0];
    NSArray *items = [self items];
    int n = (int)[items count];
    BOOL used;
    int found = LMTypeToFindKey(&finding, event, selected, n, itemName, items, &used);
    if (used) { if (found != selected) [self moveTo:found]; return; }
    LMTypeToFindReset(&finding);
    if (key == 27) {
        if ([self quickLook]) {
            [self sendStackAction:@"quickLook" extra:[NSDictionary dictionaryWithObject:[NSNumber numberWithBool:NO] forKey:@"open"]];
        } else {
            [owner close:YES];
        }
    } else if (key == ' ') {
        if (n > 0 && selected >= 0) {
            [self sendStackAction:@"quickLook" extra:[NSDictionary dictionaryWithObject:[NSNumber numberWithInt:selected] forKey:@"index"]];
        }
    } else if (key == NSCarriageReturnCharacter || key == NSEnterCharacter) {
        [self openSelected];
    } else if (n > 0) {
        if (key == NSDownArrowFunctionKey) [self moveTo:MIN(n - 1, selected + 1)];
        else if (key == NSUpArrowFunctionKey) [self moveTo:MAX(0, selected - 1)];
        else if (key == NSHomeFunctionKey) [self moveTo:0];
        else if (key == NSEndFunctionKey) [self moveTo:n - 1];
    }
}
- (void)mouseMoved:(NSEvent *)event {
    NSPoint p = [self convertPoint:[event locationInWindow] fromView:nil];
    int next = -1;
    int n = (int)[[self items] count];
    for (int i = 0; i < n; i++) {
        if (NSPointInRect(p, [self rowRect:i])) { next = i; break; }
    }
    if (next != hoverRow) {
        hoverRow = next;
        [self setNeedsDisplay:YES];
    }
}
- (void)mouseExited:(NSEvent *)event {
    if (hoverRow != -1) { hoverRow = -1; [self setNeedsDisplay:YES]; }
}
- (void)rightMouseDown:(NSEvent *)event { [owner close:YES]; }
- (void)mouseDown:(NSEvent *)event {
    NSPoint p = [self convertPoint:[event locationInWindow] fromView:nil];
    NSRect main = [self cardRect];
    NSRect qlRect = [self qlCardRect];
    if (!NSPointInRect(p, main) && (![self quickLook] || !NSPointInRect(p, qlRect))) {
        [owner close:YES];
        return;
    }
    dragStart = p;
    draggingItem = NO;
    pressedRow = -1;
    if (NSPointInRect(p, [self sortRecentRect])) {
        [self sendStackAction:@"sort" extra:[NSDictionary dictionaryWithObject:@"recent" forKey:@"mode"]];
        return;
    }
    if (NSPointInRect(p, [self sortNameRect])) {
        [self sendStackAction:@"sort" extra:[NSDictionary dictionaryWithObject:@"name" forKey:@"mode"]];
        return;
    }
    if (NSPointInRect(p, [self openFilesRect])) {
        [self sendStackAction:@"openInFiles" extra:nil];
        [owner close:NO];
        return;
    }
    if ([self quickLook]) {
        if (NSPointInRect(p, [self qlCloseRect])) {
            [self sendStackAction:@"quickLook" extra:[NSDictionary dictionaryWithObject:[NSNumber numberWithBool:NO] forKey:@"open"]];
            return;
        }
        if (NSPointInRect(p, [self qlOpenRect])) {
            [self openSelected];
            return;
        }
    }
    int n = (int)[[self items] count];
    for (int i = 0; i < n; i++) {
        if (NSPointInRect(p, [self rowRect:i])) {
            selected = pressedRow = i;
            [self setNeedsDisplay:YES];
            return;
        }
    }
}
- (void)mouseDragged:(NSEvent *)event {
    if (pressedRow < 0 || draggingItem) return;
    NSPoint p = [self convertPoint:[event locationInWindow] fromView:nil];
    if (hypot(p.x - dragStart.x, p.y - dragStart.y) < LMDragThreshold) return;
    NSArray *items = [self items];
    if (pressedRow >= (int)[items count]) return;
    draggingItem = YES;
    NSString *path = [[items objectAtIndex:pressedRow] objectForKey:@"path"];
    NSPasteboard *pb = [NSPasteboard pasteboardWithName:NSDragPboard];
    [pb declareTypes:[NSArray arrayWithObject:NSFilenamesPboardType] owner:nil];
    [pb setPropertyList:[NSArray arrayWithObject:path] forType:NSFilenamesPboardType];
    NSImage *dragIcon = [[[NSImage alloc] initWithSize:NSMakeSize(28, 28)] autorelease];
    [dragIcon lockFocus];
    LMDrawIcon(dockIconForKind([[items objectAtIndex:pressedRow] objectForKey:@"kind"]),
               NSMakeRect(2, 2, 24, 24), LMColorAccentText(), NO);
    [dragIcon unlockFocus];
    [self dragImage:dragIcon at:p offset:NSZeroSize event:event pasteboard:pb source:self slideBack:YES];
    pressedRow = -1;
}
- (void)mouseUp:(NSEvent *)event {
    if (draggingItem) { draggingItem = NO; pressedRow = -1; return; }
    NSPoint p = [self convertPoint:[event locationInWindow] fromView:nil];
    if (pressedRow >= 0 && pressedRow < (int)[[self items] count] && NSPointInRect(p, [self rowRect:pressedRow])) {
        selected = pressedRow;
        [self openSelected];
    }
    pressedRow = -1;
}
- (void)drawRect:(NSRect)dirty {
    NSRectFillUsingOperation(dirty, NSCompositeClear);
    if (!state) return;
    BOOL dark = number(state, @"dark") != 0;
    NSColor *bg = rgba([state objectForKey:@"bg"]);
    NSColor *cardBg = rgba([state objectForKey:@"cardBg"]);
    NSColor *border = rgba([state objectForKey:@"border"]);
    NSColor *ink = rgba([state objectForKey:@"ink"]);
    NSColor *muted = rgba([state objectForKey:@"muted"]);
    NSColor *accent = rgba([state objectForKey:@"accent"]);
    NSColor *accentFg = rgba([state objectForKey:@"accentFg"]);
    CGFloat alpha = MAX(0.0, MIN(1.0, [self isReduced] ? 1.0 : entrance.value));
    NSRect card = [self cardRect];

    [NSGraphicsContext saveGraphicsState];
    NSShadow *shadow = [[[NSShadow alloc] init] autorelease];
    [shadow setShadowColor:[NSColor colorWithCalibratedWhite:0 alpha:(dark ? 0.44 : 0.18) * alpha]];
    [shadow setShadowOffset:NSMakeSize(0, -6)];
    [shadow setShadowBlurRadius:18];
    [shadow set];
    NSBezierPath *plate = [NSBezierPath bezierPathWithRoundedRect:card xRadius:LMRadiusOverlay yRadius:LMRadiusOverlay];
    [[bg colorWithAlphaComponent:alpha] setFill];
    [plate fill];
    [NSGraphicsContext restoreGraphicsState];
    [[border colorWithAlphaComponent:alpha] setStroke];
    [plate setLineWidth:LMStrokeRule];
    [plate stroke];

    // Header: title + count + Recent/Name sort toggle.
    NSString *title = [state objectForKey:@"title"] ?: @"Folder";
    int total = number(state, @"totalCount");
    NSArray *items = [self items];
    NSString *subtitle = !number(state, @"exists") ? @"Unavailable" :
        (number(state, @"reading") ? @"" : total == 0 ? @"Empty" : [NSString stringWithFormat:@"%d item%@", total, total == 1 ? @"" : @"s"]);
    shellText(title, NSMakeRect(NSMinX(card) + 12, NSMinY(card) + 8, NSWidth(card) - 144, 20),
              shellFont(14, YES, [ink colorWithAlphaComponent:alpha]));
    shellText(subtitle, NSMakeRect(NSMinX(card) + 12, NSMinY(card) + 27, NSWidth(card) - 144, 16),
              shellFont(12, NO, [muted colorWithAlphaComponent:alpha]));

    NSString *sortMode = [state objectForKey:@"sortMode"] ?: @"recent";
    BOOL isRecent = [sortMode isEqual:@"recent"];
    NSRect rBtn = [self sortRecentRect], nBtn = [self sortNameRect];
    for (int s = 0; s < 2; s++) {
        NSRect br = s == 0 ? rBtn : nBtn;
        BOOL active = s == 0 ? isRecent : !isRecent;
        NSString *lbl = s == 0 ? @"Recent" : @"Name";
        NSBezierPath *bp = [NSBezierPath bezierPathWithRoundedRect:br xRadius:7 yRadius:7];
        if (active) {
            [[accent colorWithAlphaComponent:0.16 * alpha] setFill];
            [bp fill];
            [[accent colorWithAlphaComponent:0.35 * alpha] setStroke];
            [bp setLineWidth:1];
            [bp stroke];
        }
        NSDictionary *f = shellFont(12, active, [(active ? ink : muted) colorWithAlphaComponent:alpha]);
        CGFloat tw = [lbl sizeWithAttributes:f].width;
        shellText(lbl, NSMakeRect(round(NSMidX(br) - tw * 0.5), NSMinY(br), tw + 4, NSHeight(br)), f);
    }

    [[border colorWithAlphaComponent:alpha] setFill];
    NSRectFill(NSMakeRect(NSMinX(card) + 10, NSMinY(card) + 49, NSWidth(card) - 20, 1));

    // Items list or empty message.
    if (![items count]) {
        NSString *msg = number(state, @"reading") ? @"Reading folder…" : number(state, @"exists") ? @"This folder is empty" : @"Folder is unavailable";
        NSDictionary *f = shellFont(13, NO, [muted colorWithAlphaComponent:alpha]);
        CGFloat tw = [msg sizeWithAttributes:f].width;
        shellText(msg, NSMakeRect(round(NSMidX(card) - tw * 0.5), NSMinY(card) + 64, tw + 4, 28), f);
    } else {
        for (int i = 0; i < (int)[items count]; i++) {
            NSDictionary *entry = [items objectAtIndex:i];
            NSRect r = [self rowRect:i];
            BOOL isSel = (i == selected);
            BOOL isHov = (i == hoverRow);
            NSBezierPath *rp = [NSBezierPath bezierPathWithRoundedRect:r xRadius:8 yRadius:8];
            if (isSel) {
                [[accent colorWithAlphaComponent:(dark ? 0.22 : 0.14) * alpha] setFill];
                [rp fill];
                [[accent colorWithAlphaComponent:alpha] setFill];
                NSRectFill(NSMakeRect(NSMinX(r) + 2, NSMinY(r) + 8, 2, NSHeight(r) - 16));
            } else if (isHov) {
                [[ink colorWithAlphaComponent:LMOpacityHover * alpha] setFill];
                [rp fill];
            }
            LMDrawIcon(dockIconForKind([entry objectForKey:@"kind"]),
                       NSMakeRect(NSMinX(r) + 10, round(NSMidY(r) - 9), 18, 18),
                       [(isSel ? accent : muted) colorWithAlphaComponent:alpha], NO);
            shellText([entry objectForKey:@"name"] ?: @"",
                      NSMakeRect(NSMinX(r) + 36, NSMinY(r) + 4, NSWidth(r) - 44, 18),
                      shellFont(13, isSel, [ink colorWithAlphaComponent:alpha]));
            shellText([entry objectForKey:@"meta"] ?: @"",
                      NSMakeRect(NSMinX(r) + 36, NSMinY(r) + 21, NSWidth(r) - 44, 15),
                      shellFont(11, NO, [muted colorWithAlphaComponent:alpha]));
        }
    }

    // Footer separator + Open in Files button.
    [[border colorWithAlphaComponent:alpha] setFill];
    NSRectFill(NSMakeRect(NSMinX(card) + 10, NSMaxY(card) - 46, NSWidth(card) - 20, 1));
    shellText(@"Space · Quick Look", NSMakeRect(NSMinX(card) + 12, NSMaxY(card) - 38, NSWidth(card) - 134, 28),
              shellFont(12, NO, [muted colorWithAlphaComponent:alpha]));
    NSRect ob = [self openFilesRect];
    NSBezierPath *obp = [NSBezierPath bezierPathWithRoundedRect:ob xRadius:8 yRadius:8];
    [[cardBg colorWithAlphaComponent:alpha] setFill];
    [obp fill];
    [[border colorWithAlphaComponent:alpha] setStroke];
    [obp setLineWidth:1];
    [obp stroke];
    NSDictionary *of = shellFont(12, YES, [ink colorWithAlphaComponent:alpha]);
    NSString *oLbl = @"Open in Files";
    CGFloat ow = [oLbl sizeWithAttributes:of].width;
    shellText(oLbl, NSMakeRect(round(NSMidX(ob) - ow * 0.5), NSMinY(ob), ow + 4, NSHeight(ob)), of);

    // Sibling Quick Look Preview Card.
    NSDictionary *ql = [self quickLook];
    if (ql) {
        NSRect q = [self qlCardRect];
        [NSGraphicsContext saveGraphicsState];
        NSShadow *qs = [[[NSShadow alloc] init] autorelease];
        [qs setShadowColor:[NSColor colorWithCalibratedWhite:0 alpha:(dark ? 0.44 : 0.18) * alpha]];
        [qs setShadowOffset:NSMakeSize(0, -6)];
        [qs setShadowBlurRadius:18];
        [qs set];
        NSBezierPath *qp = [NSBezierPath bezierPathWithRoundedRect:q xRadius:LMRadiusOverlay yRadius:LMRadiusOverlay];
        [[bg colorWithAlphaComponent:alpha] setFill];
        [qp fill];
        [NSGraphicsContext restoreGraphicsState];
        [[border colorWithAlphaComponent:alpha] setStroke];
        [qp setLineWidth:LMStrokeRule];
        [qp stroke];

        shellText([ql objectForKey:@"name"] ?: @"", NSMakeRect(NSMinX(q) + 12, NSMinY(q) + 10, NSWidth(q) - 24, 20),
                  shellFont(14, YES, [ink colorWithAlphaComponent:alpha]));
        shellText([ql objectForKey:@"subtitle"] ?: @"", NSMakeRect(NSMinX(q) + 12, NSMinY(q) + 29, NSWidth(q) - 24, 16),
                  shellFont(12, NO, [muted colorWithAlphaComponent:alpha]));

        NSRect body = NSMakeRect(NSMinX(q) + 12, NSMinY(q) + 52, NSWidth(q) - 24, NSHeight(q) - 98);
        NSBezierPath *bp = [NSBezierPath bezierPathWithRoundedRect:body xRadius:8 yRadius:8];
        [[cardBg colorWithAlphaComponent:alpha] setFill];
        [bp fill];
        [[border colorWithAlphaComponent:alpha] setStroke];
        [bp setLineWidth:1];
        [bp stroke];

        if (qlImage) {
            NSSize isz = [qlImage size];
            CGFloat sc = MIN((NSWidth(body) - 12) / MAX(1.0, isz.width), (NSHeight(body) - 12) / MAX(1.0, isz.height));
            CGFloat dw = isz.width * sc, dh = isz.height * sc;
            [qlImage drawInRect:NSMakeRect(round(NSMidX(body) - dw * 0.5), round(NSMidY(body) - dh * 0.5), dw, dh)
                fromRect:NSZeroRect operation:NSCompositeSourceOver fraction:alpha respectFlipped:YES hints:nil];
        } else {
            NSArray *lines = [ql objectForKey:@"lines"];
            NSDictionary *lf = shellFont(11, NO, [ink colorWithAlphaComponent:alpha]);
            CGFloat ly = NSMinY(body) + 8;
            for (NSString *line in lines) {
                if (ly + 14 > NSMaxY(body) - 4) break;
                shellText(line, NSMakeRect(NSMinX(body) + 8, ly, NSWidth(body) - 16, 14), lf);
                ly += 14.0;
            }
        }

        NSRect cb = [self qlCloseRect], opb = [self qlOpenRect];
        NSBezierPath *cbp = [NSBezierPath bezierPathWithRoundedRect:cb xRadius:8 yRadius:8];
        [[cardBg colorWithAlphaComponent:alpha] setFill];
        [cbp fill];
        [[border colorWithAlphaComponent:alpha] setStroke];
        [cbp stroke];
        NSDictionary *cf = shellFont(12, YES, [ink colorWithAlphaComponent:alpha]);
        NSString *cLbl = @"Close";
        CGFloat cw = [cLbl sizeWithAttributes:cf].width;
        shellText(cLbl, NSMakeRect(round(NSMidX(cb) - cw * 0.5), NSMinY(cb), cw + 4, NSHeight(cb)), cf);

        NSBezierPath *opbp = [NSBezierPath bezierPathWithRoundedRect:opb xRadius:8 yRadius:8];
        [[accent colorWithAlphaComponent:alpha] setFill];
        [opbp fill];
        NSDictionary *opf = shellFont(12, YES, [accentFg colorWithAlphaComponent:alpha]);
        NSString *opLbl = @"Open";
        CGFloat opw = [opLbl sizeWithAttributes:opf].width;
        shellText(opLbl, NSMakeRect(round(NSMidX(opb) - opw * 0.5), NSMinY(opb), opw + 4, NSHeight(opb)), opf);
    }
}
- (NSString *)accessibilityLabel {
    NSString *explicit = [state objectForKey:@"accessibleLabel"];
    return ([explicit isKindOfClass:[NSString class]] && [explicit length]) ? explicit : @"Folder stack";
}
- (BOOL)lumenAccessibilityAllowsMultipleSelection { return NO; }
- (NSArray *)lumenAccessibilityItemIDs {
    NSMutableArray *ids = [NSMutableArray array];
    for (NSDictionary *e in [self items]) [ids addObject:[e objectForKey:@"path"]];
    return ids;
}
- (NSString *)lumenAccessibilityLabelAtIndex:(NSUInteger)i {
    return [[[self items] objectAtIndex:i] objectForKey:@"accessible"];
}
- (NSRect)lumenAccessibilityFrameAtIndex:(NSUInteger)i { return [self rowRect:(int)i]; }
- (NSIndexSet *)lumenAccessibilitySelection {
    return ([[self items] count] && selected >= 0) ? [NSIndexSet indexSetWithIndex:selected] : [NSIndexSet indexSet];
}
- (NSUInteger)lumenAccessibilityFocusIndex {
    return ([[self items] count] && selected >= 0) ? selected : NSNotFound;
}
- (BOOL)lumenAccessibilitySetSelection:(NSIndexSet *)indexes {
    return [indexes count] == 1 && [self lumenAccessibilityFocusAtIndex:[indexes firstIndex]];
}
- (BOOL)lumenAccessibilityFocusAtIndex:(NSUInteger)i {
    if (i >= [[self items] count]) return NO;
    selected = (int)i;
    [self setNeedsDisplay:YES];
    LMAccessibilityCollectionDidChange(self);
    return YES;
}
- (BOOL)lumenAccessibilityActivateAtIndex:(NSUInteger)i {
    if (![self lumenAccessibilityFocusAtIndex:i]) return NO;
    [self openSelected];
    return YES;
}
- (void)dealloc {
    [self stopAnimation];
    LMTypeToFindReset(&finding);
    [qlImage release];
    [state release];
    [super dealloc];
}
@end

@implementation DockStackController
- (void)close:(BOOL)notify {
    if (!window) return;
    [(DockStackView *)[window contentView] stopAnimation];
    if (notify) {
        sendEvent([NSDictionary dictionaryWithObjectsAndKeys:
            @"launcherStack", @"kind",
            @"close", @"action",
            [NSNumber numberWithInt:serial], @"serial", nil]);
    }
    [window setKeyboardActive:NO];
    [window close];
    [window autorelease];
    window = nil;
}
- (void)syncOutputs:(NSDictionary *)walls {
    if (window && [window output] && ![walls objectForKey:[window output]]) [self close:YES];
}
- (void)receive:(NSDictionary *)message {
    if (!number(message, @"present")) { [self close:NO]; return; }
    int nextSerial = number(message, @"serial");
    if (window && serial == nextSerial) {
        [(DockStackView *)[window contentView] update:message];
        return;
    }
    [self close:NO];
    serial = nextSerial;
    id output = [message objectForKey:@"output"];
    DockStackView *view = [[DockStackView alloc] initWithStackOwner:self];
    [view update:message];
    window = [[LayerWindow alloc] initOn:output == [NSNull null] ? nil : output view:view
        role:@"lumenstep-dock-menu" layer:Overlay anchors:AllEdges zone:-1 bottom:0];
    [view release];
    if (!window) {
        sendEvent([NSDictionary dictionaryWithObjectsAndKeys:
            @"launcherStack", @"kind", @"close", @"action",
            [NSNumber numberWithInt:serial], @"serial", nil]);
        return;
    }
    [window setAcceptsMouseMovedEvents:YES];
    [window setKeyboardActive:YES];
    [window makeKeyWindow];
    [window makeFirstResponder:view];
}
@end

// ---------------------------------------------------------------------------
// AppKit Tile Pair Rename Dialog
// ---------------------------------------------------------------------------

@interface PairRenameController : NSObject {
    LayerWindow *window;
}
- (void)close;
- (void)receive:(NSDictionary *)message;
- (void)syncOutputs:(NSDictionary *)walls;
@end

@interface PairRenameView : NSView {
    PairRenameController *owner;
    NSDictionary *state;
    NSMutableString *draft;
    int hoverBtn;
}
- (id)initWithOwner:(PairRenameController *)controller;
- (void)update:(NSDictionary *)message;
@end

@implementation PairRenameView
- (BOOL)isFlipped { return YES; }
- (BOOL)acceptsFirstResponder { return YES; }
- (id)initWithOwner:(PairRenameController *)controller {
    self = [super initWithFrame:NSMakeRect(0, 0, 2, 2)];
    owner = controller;
    draft = [NSMutableString new];
    hoverBtn = -1;
    return self;
}
- (void)update:(NSDictionary *)message {
    [state release];
    state = [message retain];
    [draft setString:[message objectForKey:@"name"] ?: @""];
    [self setNeedsDisplay:YES];
}
- (NSRect)cardRect {
    NSRect b = [self bounds];
    CGFloat w = MIN(360.0, MAX(240.0, NSWidth(b) - 32.0));
    CGFloat h = 150.0;
    return NSMakeRect(round((NSWidth(b) - w) * 0.5), round((NSHeight(b) - h) * 0.5), w, h);
}
- (NSRect)cancelRect {
    NSRect c = [self cardRect];
    return NSMakeRect(NSMaxX(c) - 178.0, NSMaxY(c) - 48.0, 78.0, 32.0);
}
- (NSRect)saveRect {
    NSRect c = [self cardRect];
    return NSMakeRect(NSMaxX(c) - 92.0, NSMaxY(c) - 48.0, 74.0, 32.0);
}
- (void)save {
    NSString *trimmed = [draft stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    if ([trimmed length]) {
        sendEvent([NSDictionary dictionaryWithObjectsAndKeys:
            @"launcherPairRename", @"kind",
            @"save", @"action",
            [state objectForKey:@"pairId"] ?: @"", @"pairId",
            trimmed, @"name", nil]);
    }
    [owner close];
}
- (void)cancel {
    [owner close];
}
- (void)keyDown:(NSEvent *)event {
    NSString *s = [event charactersIgnoringModifiers];
    if (![s length]) return;
    unichar key = [s characterAtIndex:0];
    BOOL ctrl = ([event modifierFlags] & (NSControlKeyMask | NSCommandKeyMask)) != 0;
    if (key == 27) {
        [self cancel];
    } else if (key == NSCarriageReturnCharacter || key == NSEnterCharacter) {
        [self save];
    } else if (key == NSDeleteCharacter || key == NSBackspaceCharacter) {
        if ([draft length]) {
            [draft deleteCharactersInRange:[draft rangeOfComposedCharacterSequenceAtIndex:[draft length] - 1]];
            [self setNeedsDisplay:YES];
        }
    } else if (ctrl && [[s lowercaseString] isEqual:@"u"]) {
        [draft setString:@""];
        [self setNeedsDisplay:YES];
    } else if (!ctrl && key >= 32 && key < 0xf700 && key != 0x7f && [draft length] < 80) {
        NSString *ch = [event characters];
        if ([ch length]) {
            [draft appendString:ch];
            [self setNeedsDisplay:YES];
        }
    }
}
- (void)mouseMoved:(NSEvent *)event {
    NSPoint p = [self convertPoint:[event locationInWindow] fromView:nil];
    int next = NSPointInRect(p, [self saveRect]) ? 1 : (NSPointInRect(p, [self cancelRect]) ? 0 : -1);
    if (next != hoverBtn) { hoverBtn = next; [self setNeedsDisplay:YES]; }
}
- (void)mouseDown:(NSEvent *)event {
    NSPoint p = [self convertPoint:[event locationInWindow] fromView:nil];
    if (NSPointInRect(p, [self saveRect])) { [self save]; return; }
    if (NSPointInRect(p, [self cancelRect]) || !NSPointInRect(p, [self cardRect])) { [self cancel]; return; }
}
- (void)drawRect:(NSRect)dirty {
    NSRectFillUsingOperation(dirty, NSCompositeClear);
    if (!state) return;
    BOOL dark = number(state, @"dark") != 0;
    [[LMRawColor(0x09132b) colorWithAlphaComponent:dark ? 0.44 : 0.28] setFill];
    NSRectFillUsingOperation([self bounds], NSCompositeSourceOver);
    NSRect c = [self cardRect];
    NSColor *bg = rgba([state objectForKey:@"bg"]);
    NSColor *cardBg = rgba([state objectForKey:@"cardBg"]);
    NSColor *border = rgba([state objectForKey:@"border"]);
    NSColor *ink = rgba([state objectForKey:@"ink"]);
    NSColor *accent = rgba([state objectForKey:@"accent"]);
    NSColor *accentFg = rgba([state objectForKey:@"accentFg"]);
    NSBezierPath *plate = [NSBezierPath bezierPathWithRoundedRect:c xRadius:LMRadiusOverlay yRadius:LMRadiusOverlay];
    [bg setFill];
    [plate fill];
    [border setStroke];
    [plate setLineWidth:LMStrokeRule];
    [plate stroke];
    shellText(@"Rename Tile Pair", NSMakeRect(NSMinX(c) + 18, NSMinY(c) + 16, NSWidth(c) - 36, 22), shellFont(15, YES, ink));
    NSRect field = NSMakeRect(NSMinX(c) + 18, NSMinY(c) + 50, NSWidth(c) - 36, 36);
    NSBezierPath *fp = [NSBezierPath bezierPathWithRoundedRect:field xRadius:8 yRadius:8];
    [cardBg setFill];
    [fp fill];
    [accent setStroke];
    [fp setLineWidth:1.4];
    [fp stroke];
    shellText([draft stringByAppendingString:@"|"], NSMakeRect(NSMinX(field) + 10, NSMinY(field), NSWidth(field) - 20, NSHeight(field)), shellFont(13.5, NO, ink));
    NSRect cb = [self cancelRect], sb = [self saveRect];
    NSBezierPath *cp = [NSBezierPath bezierPathWithRoundedRect:cb xRadius:8 yRadius:8];
    [(hoverBtn == 0 ? [ink colorWithAlphaComponent:0.12] : cardBg) setFill];
    [cp fill];
    [border setStroke];
    [cp stroke];
    NSDictionary *cf = shellFont(13, YES, ink);
    shellText(@"Cancel", NSMakeRect(round(NSMidX(cb) - [@"Cancel" sizeWithAttributes:cf].width * 0.5), NSMinY(cb), 60, NSHeight(cb)), cf);
    NSBezierPath *sp = [NSBezierPath bezierPathWithRoundedRect:sb xRadius:8 yRadius:8];
    [accent setFill];
    [sp fill];
    NSDictionary *sf = shellFont(13, YES, accentFg);
    shellText(@"Save", NSMakeRect(round(NSMidX(sb) - [@"Save" sizeWithAttributes:sf].width * 0.5), NSMinY(sb), 50, NSHeight(sb)), sf);
}
- (void)dealloc {
    [draft release];
    [state release];
    [super dealloc];
}
@end

@implementation PairRenameController
- (void)close {
    if (!window) return;
    [window setKeyboardActive:NO];
    [window close];
    [window autorelease];
    window = nil;
}
- (void)syncOutputs:(NSDictionary *)walls {
    if (window && [window output] && ![walls objectForKey:[window output]]) [self close];
}
- (void)receive:(NSDictionary *)message {
    if (!number(message, @"show")) { [self close]; return; }
    [self close];
    id output = [message objectForKey:@"output"];
    PairRenameView *view = [[PairRenameView alloc] initWithOwner:self];
    [view update:message];
    window = [[LayerWindow alloc] initOn:output == [NSNull null] ? nil : output view:view
        role:@"lumenstep-pair-rename" layer:Overlay anchors:AllEdges zone:-1 bottom:0];
    [view release];
    if (!window) return;
    [window setAcceptsMouseMovedEvents:YES];
    [window setKeyboardActive:YES];
    [window makeKeyWindow];
    [window makeFirstResponder:view];
}
@end
