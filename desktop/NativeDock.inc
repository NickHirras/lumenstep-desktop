// SPDX-License-Identifier: GPL-2.0-or-later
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

@interface Dock : NSView <LMAccessibleCollection> {
    NSDictionary *state;
    NSMutableArray *images;
    int size, pitch, pinned, hover, pressed, gapIndex, focus;
    NSPoint start;
    BOOL dragging;
    DockMotion *motion;
    NSTimer *timer;
    double lastFrame;
    BOOL separated;
    LayerWindow *tip;
}
- (id)initWithState:(NSDictionary *)message;
- (void)focusSlot:(int)i;
- (void)continueMotionFrom:(Dock *)other;
@end
@implementation Dock
- (BOOL)motionsEnabled {
    return number(state, @"animate") && !LMReducedMotion();
}
- (CGFloat)pillTargetAt:(int)i {
    NSDictionary *item = [[state objectForKey:@"tiles"] objectAtIndex:i];
    int count = number(item, @"count");
    if (!count) return 0.0;
    return number(item, @"active") ? (CGFloat)LMSizeDockActiveWidth : (CGFloat)LMSizeDockOpenWidth;
}
- (id)initWithState:(NSDictionary *)message {
    NSArray *tiles = [message objectForKey:@"tiles"];
    int count = [tiles count];
    // The reorderable interval starts after All Apps and ends before transient slots.
    pinned = number(message, @"pinned") + 1;
    separated = number(message, @"separated");
    size = number(message, @"size");
    pitch = size + LMSizeDockSlot - LMSizeDockIcon;
    self = [super initWithFrame:NSMakeRect(0,0,2*LMSizeDockInset+count*pitch+(separated?12:0),
                                           pitch+2*LMSizeDockInset)];
    state = [message retain];
    images = [NSMutableArray new];
    for (NSDictionary *tile in tiles) {
        NSData *data = [[NSData alloc] initWithBase64EncodedString:[tile objectForKey:@"image"] options:0];
        NSImage *icon = [[NSImage alloc] initWithData:data];
        [images addObject:icon];
        [icon release];
        [data release];
    }
    focus = hover = pressed = gapIndex = -1;
    motion = calloc(count, sizeof(DockMotion));
    for (int i = 0; i < count; i++) {
        CGFloat pillW = [self pillTargetAt:i];
        motion[i].wash = (LMSpring){.spec = LMSpringEffectsFast, .quantum = 0.002};
        motion[i].press = (LMSpring){.spec = LMSpringSpatialFast, .quantum = 0.004};
        motion[i].lift = (LMSpring){.spec = LMSpringSpatialFast, .quantum = 0.004};
        motion[i].pill = (LMSpring){.value = pillW, .destination = pillW,
                                    .spec = LMSpringSpatialFast, .quantum = 0.15};
        motion[i].initialized = YES;
    }
    return self;
}
- (BOOL)dodge { return number(state, @"dodge") != 0; }
- (NSRect)slot:(int)i {
    return NSMakeRect(LMSizeDockInset+i*pitch+(separated && i>=pinned ? 12 : 0), LMSizeDockInset, pitch, pitch);
}
- (int)hit:(NSEvent *)event {
    NSPoint point = [self convertPoint:[event locationInWindow] fromView:nil];
    for (int i=0; i<[images count]; i++)
        if (NSPointInRect(point, [self slot:i])) return i;
    return -1;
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
    CGFloat dockW = [self bounds].size.width;
    CGFloat pad = 24.0;
    CGFloat tipW = MAX(dockW + 2 * pad, 320.0);
    CGFloat extra = (tipW - dockW) * 0.5;
    DockTip *view = [[DockTip alloc] initWithTitle:[tile objectForKey:@"title"]
        center:NSMidX([self slot:hover]) + extra width:tipW dark:number(state, @"dark") != 0];
    tip = [[LayerWindow alloc] initOn:[(LayerWindow *)[self window] output] view:view
        role:@"lumenstep-tooltip" layer:Overlay anchors:BottomEdge zone:-1 bottom:[self bounds].size.height+10];
    [view release];
}
- (void)viewWillMoveToWindow:(NSWindow *)window {
    [self hideTip];
    if (!window) {
        [timer invalidate];
        timer = nil;
        if (dragging) [(LayerWindow *)[self window] setKeyboardActive:NO];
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
- (void)mouseMoved:(NSEvent *)event {
    if (dragging) return;
    int next = [self hit:event];
    if (next != hover) {
        [self hideTip];
        hover = next;
        if (hover >= 0) [self performSelector:@selector(showTip) withObject:nil afterDelay:.45];
        [self syncSlotSprings:NO];
    }
}
- (void)mouseExited:(NSEvent *)event {
    [self hideTip];
    if (hover != -1) {
        hover = -1;
        [self syncSlotSprings:NO];
    }
}
- (NSString *)keyAt:(int)i {
    return [[[state objectForKey:@"tiles"] objectAtIndex:i] objectForKey:@"key"];
}
- (void)step:(NSTimer *)sender {
    double now = animationTime();
    double dt = MAX(0.0, now - lastFrame), decay = exp(-32 * dt);
    lastFrame = now;
    BOOL moving = NO;
    for (int i=1; i<pinned; i++) {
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
        for (int i=1; i<pinned; i++) {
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
    for (int i = 0; i < count; i++) {
        BOOL matched = NO;
        for (int j = 0; j < otherCount; j++) {
            if ([[self keyAt:i] isEqual:[other keyAt:j]]) {
                motion[i].wash = other->motion[j].wash;
                motion[i].press = other->motion[j].press;
                motion[i].lift = other->motion[j].lift;
                motion[i].pill = other->motion[j].pill;
                matched = YES;
                break;
            }
        }
        if (!matched && canAnimate) {
            motion[i].pill.value = 0.0;
            motion[i].pill.destination = 0.0;
        }
    }
    if (other->pinned == pinned && other->size == size) {
        for (int i=1; i<pinned; i++) {
            for (int j=1; j<pinned; j++) {
                if ([[self keyAt:i] isEqual:[other keyAt:j]]) {
                    motion[i].x = other->motion[j].x + (j-i)*pitch;
                    motion[i].velocity = other->motion[j].velocity;
                    if (motion[i].x || motion[i].velocity) [self animate];
                    break;
                }
            }
        }
    }
    [self syncSlotSprings:!canAnimate];
}
- (void)mouseDown:(NSEvent *)event {
    [self hideTip];
    pressed = [self hit:event];
    start = [event locationInWindow];
    [self syncSlotSprings:NO];
}
- (void)focusSlot:(int)i {
    if (i >= (int)[images count]) return;
    focus = i;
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
    sendEvent([NSDictionary dictionaryWithObjectsAndKeys:context && i ? @"launcherContext" : @"activate", @"kind",
        [self keyAt:i], @"key", [window output], @"output",
        [NSNumber numberWithDouble:NSMidX([self slot:i])-NSMidX([self bounds])], @"offset",
        [NSNumber numberWithDouble:NSHeight([self bounds])+16], @"bottom", nil]);
}
- (void)rightMouseDown:(NSEvent *)event { [self invoke:[self hit:event] context:YES]; }
- (int)target:(NSEvent *)event {
    NSPoint p = [event locationInWindow];
    if (p.y < 0 || p.y > NSHeight([self bounds]) ||
        p.x < NSMinX([self slot:1])-1 || p.x > NSMaxX([self slot:pinned-1])+1) return -1;
    CGFloat slot = pressed + (p.x-start.x)/pitch;
    // A small dead band at the midpoint prevents chatter on touchpads.
    if (gapIndex >= 0 && fabs(slot-gapIndex) < .55) return gapIndex;
    return MIN(pinned-1, MAX(1, (int)round(slot)));
}
- (void)moveGap:(int)index {
    gapIndex = index;
    int to = index < 0 ? pressed : index;
    for (int i=1; i<pinned; i++) {
        int shift = (to <= i && i < pressed) - (pressed < i && i <= to);
        motion[i].target = pitch * shift;
    }
    [self animate];
}
- (void)mouseDragged:(NSEvent *)event {
    if (pressed < 1 || pressed >= pinned) return;
    NSPoint p = [event locationInWindow];
    if (!dragging) {
        if (hypot(p.x-start.x, p.y-start.y) < 5) return;
        dragging = YES;
        focus = hover = -1;
        [(LayerWindow *)[self window] setKeyboardActive:YES];
        [self syncSlotSprings:NO];
    }
    motion[pressed].x = MIN((pinned-1-pressed)*pitch, MAX((1-pressed)*pitch, p.x-start.x));
    motion[pressed].velocity = 0;
    int target = [self target:event];
    if (target != gapIndex) [self moveGap:target];
    [self setNeedsDisplay:YES];
}
- (void)finishDrag:(int)target {
    dragging = NO;
    [(LayerWindow *)[self window] setKeyboardActive:NO];
    [self moveGap:target];
    if (target >= 0 && target != pressed) {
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
    if (dragging) { if (key == 27) [self finishDrag:-1]; return; }
    if (focus < 0) return;
    int n = [images count];
    if (key == 27) [self focusSlot:-1];
    else if (key == NSHomeFunctionKey) [self focusSlot:0];
    else if (key == NSEndFunctionKey) [self focusSlot:n-1];
    else if (key == NSLeftArrowFunctionKey || key == NSRightArrowFunctionKey)
        [self focusSlot:(focus+n+(key == NSLeftArrowFunctionKey ? -1 : 1))%n];
    else if (key == NSUpArrowFunctionKey || (key == NSF10FunctionKey && ([event modifierFlags]&NSShiftKeyMask)))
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
    if (dragging) [self finishDrag:[self target:event]];
    else if (pressed >= 0 && pressed == [self hit:event]) [self invoke:pressed context:NO];
    pressed = -1;
    hover = [self hit:event];
    [self syncSlotSprings:NO];
}
- (void)lumenAccessibilityPanel {}
- (NSString *)accessibilityLabel { return @"Dock"; }
- (NSArray *)lumenAccessibilityItemIDs { return [[state objectForKey:@"tiles"] valueForKey:@"key"]; }
- (NSString *)lumenAccessibilityLabelAtIndex:(NSUInteger)i {
    NSDictionary *item = [[state objectForKey:@"tiles"] objectAtIndex:i];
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
- (void)drawRect:(NSRect)rect {
    NSRectFillUsingOperation(rect, NSCompositeClear);
    BOOL dark = number(state, @"dark") != 0;
    BOOL canAnimate = [self motionsEnabled];
    NSRect plateRect = NSInsetRect([self bounds], .5, .5);
    NSBezierPath *plate = [NSBezierPath bezierPathWithRoundedRect:plateRect
                                                          xRadius:LMRadiusDock yRadius:LMRadiusDock];
    [rgba([state objectForKey:@"fill"]) setFill];
    [plate fill];
    [NSGraphicsContext saveGraphicsState];
    [plate addClip];
    [[NSColor colorWithCalibratedWhite:1.0 alpha:dark ? 0.10 : 0.42] setStroke];
    [NSBezierPath strokeLineFromPoint:NSMakePoint(NSMinX(plateRect) + LMRadiusDock * 0.5, NSMaxY(plateRect) - 1.0)
                              toPoint:NSMakePoint(NSMaxX(plateRect) - LMRadiusDock * 0.5, NSMaxY(plateRect) - 1.0)];
    [NSGraphicsContext restoreGraphicsState];
    [rgba([state objectForKey:@"border"]) setStroke];
    [plate stroke];
    if (separated) {
        CGFloat x = NSMinX([self slot:pinned])-6.5;
        [[rgba([state objectForKey:@"ink"]) colorWithAlphaComponent:.24] setStroke];
        [NSBezierPath strokeLineFromPoint:NSMakePoint(x,16) toPoint:NSMakePoint(x,size+8)];
    }
    if (dragging && gapIndex >= 0) {
        [[NSColor colorWithCalibratedWhite:1 alpha:.16] setFill];
        [[NSBezierPath bezierPathWithRoundedRect:[self slot:gapIndex] xRadius:13 yRadius:13] fill];
    }
    for (int k=0; k<(int)[images count]+dragging; k++) {
        if (dragging && k == pressed) continue;
        int i = k == [images count] ? pressed : k;
        DockMotion *m = &motion[i];
        NSRect slot = NSOffsetRect([self slot:i], round(m->x), 0);
        CGFloat pressVal = MAX(0.0, m->press.value);
        CGFloat slotRadius = LMInterpolateRadius(12.0, 8.0, MIN(1.25, pressVal));
        if (dragging && i == pressed) {
            slot = NSInsetRect(NSOffsetRect(slot,0,5),-2,-2);
            [[NSColor colorWithCalibratedWhite:0 alpha:.23] setFill];
            [[NSBezierPath bezierPathWithRoundedRect:NSInsetRect(slot,5,5) xRadius:14 yRadius:14] fill];
        } else if (m->wash.value > 0.002) {
            [[rgba([state objectForKey:@"ink"]) colorWithAlphaComponent:MIN(0.32, m->wash.value)] setFill];
            [[NSBezierPath bezierPathWithRoundedRect:slot xRadius:slotRadius yRadius:slotRadius] fill];
        }
        if (focus == i) {
            NSBezierPath *ring = [NSBezierPath bezierPathWithRoundedRect:NSInsetRect(slot,1,1)
                                                                 xRadius:slotRadius yRadius:slotRadius];
            [ring setLineWidth:2];
            [rgba([state objectForKey:@"accent"]) setStroke];
            [ring stroke];
        }
        NSString *key = [self keyAt:i];
        CGFloat baseInset = (i == 0 || i == [images count]-1 || [key isEqual:@":more"]) ? 12 : 8;
        NSRect iconRect = NSInsetRect(slot, baseInset, baseInset);
        CGFloat liftY = 0.0;
        if (!dragging && canAnimate) {
            CGFloat scale = 1.0 - LMSpringCompression * m->press.value;
            CGFloat iconW = NSWidth(iconRect) * scale;
            CGFloat iconH = NSHeight(iconRect) * scale;
            liftY = 2.0 * MAX(0.0, m->lift.value) * (1.0 - MIN(1.0, pressVal));
            iconRect = NSMakeRect(NSMidX(slot) - iconW * 0.5,
                                  NSMidY(slot) - iconH * 0.5 + liftY,
                                  iconW, iconH);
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
            NSRect pillRect = NSMakeRect(NSMidX(slot) - drawW * 0.5, NSMinY(slot) + 2.0,
                                         drawW, LMSizeDockLineHeight);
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
            NSRect badge = NSMakeRect(NSMaxX(slot) - badgeW - 3.0,
                                      NSMaxY(slot) - badgeH - 2.0 + round(liftY * 0.5),
                                      badgeW, badgeH);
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
}
- (void)dealloc {
    [timer invalidate];
    free(motion);
    [state release];
    [self hideTip];
    [images release];
    [super dealloc];
}
@end
