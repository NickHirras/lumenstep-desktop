// SPDX-License-Identifier: GPL-2.0-or-later
// All distances are in logical points. Preserve position and velocity when
// crossing more than one slot or reversing a drag before a frame finishes.
typedef struct {
    CGFloat x, velocity, target;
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
@end
@implementation Dock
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
    DockTip *view = [[DockTip alloc] initWithTitle:[tile objectForKey:@"title"]
        center:NSMidX([self slot:hover]) width:[self bounds].size.width];
    tip = [[LayerWindow alloc] initOn:[(LayerWindow *)[self window] output] view:view
        role:@"lumenstep-tooltip" layer:Overlay anchors:BottomEdge zone:-1 bottom:[self bounds].size.height+16];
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
- (void)mouseMoved:(NSEvent *)event {
    if (dragging) return;
    int next = [self hit:event];
    if (next != hover) {
        [self hideTip];
        hover = next;
        if (hover >= 0) [self performSelector:@selector(showTip) withObject:nil afterDelay:.45];
        [self setNeedsDisplay:YES];
    }
}
- (void)mouseExited:(NSEvent *)event {
    [self hideTip];
    hover = -1;
    [self setNeedsDisplay:YES];
}
- (NSString *)keyAt:(int)i {
    return [[[state objectForKey:@"tiles"] objectAtIndex:i] objectForKey:@"key"];
}
- (void)step:(NSTimer *)sender {
    double now = animationTime();
    double dt = now - lastFrame, decay = exp(-32 * dt);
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
    [self setNeedsDisplay:YES];
    if (!moving) {
        [timer invalidate];
        timer = nil;
    }
}
- (void)animate {
    if (!number(state, @"animate")) {
        for (int i=1; i<pinned; i++)
            if (!dragging || i != pressed) motion[i].x = motion[i].target;
        [self setNeedsDisplay:YES];
    } else if (!timer) {
        lastFrame = animationTime();
        timer = [NSTimer scheduledTimerWithTimeInterval:1.0/60 target:self
            selector:@selector(step:) userInfo:nil repeats:YES];
    }
}
- (void)continueMotionFrom:(Dock *)other {
    if (other->focus >= 0) {
        focus = 0;
        for (int i=0; i<[images count]; ++i)
            if ([[other keyAt:other->focus] isEqual:[self keyAt:i]]) focus = i;
    }
    if (other->pinned != pinned || other->size != size) return;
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
- (void)mouseDown:(NSEvent *)event {
    [self hideTip];
    pressed = [self hit:event];
    start = [event locationInWindow];
    [self setNeedsDisplay:YES];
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
    else if (key == NSCarriageReturnCharacter || key == NSEnterCharacter || key == ' ')
        [self invoke:focus context:NO];
}
- (void)mouseUp:(NSEvent *)event {
    if (dragging) [self finishDrag:[self target:event]];
    else if (pressed >= 0 && pressed == [self hit:event]) [self invoke:pressed context:NO];
    pressed = -1;
    [self setNeedsDisplay:YES];
}
- (NSString *)accessibilityLabel { return @"Dock"; }
- (NSArray *)lumenAccessibilityItemIDs { return [[state objectForKey:@"tiles"] valueForKey:@"key"]; }
- (NSString *)lumenAccessibilityLabelAtIndex:(NSUInteger)i {
    NSDictionary *item = [[state objectForKey:@"tiles"] objectAtIndex:i];
    int count = number(item, @"count");
    return [NSString stringWithFormat:@"%@%@%@", [item objectForKey:@"title"],
        count ? [NSString stringWithFormat:@", %d window%@", count, count == 1 ? @"" : @"s"] : @"",
        number(item, @"active") ? @", active" : @""];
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
    NSBezierPath *plate = [NSBezierPath bezierPathWithRoundedRect:NSInsetRect([self bounds],.5,.5)
                                                          xRadius:LMRadiusDock yRadius:LMRadiusDock];
    [rgba([state objectForKey:@"fill"]) setFill];
    [plate fill];
    [rgba([state objectForKey:@"border"]) setStroke];
    [plate stroke];
    if (separated) {
        CGFloat x = NSMinX([self slot:pinned])-6.5;
        [[rgba([state objectForKey:@"ink"]) colorWithAlphaComponent:.24] setStroke];
        [NSBezierPath strokeLineFromPoint:NSMakePoint(x,16) toPoint:NSMakePoint(x,size+8)];
    }
    if (dragging && gapIndex >= 0) {
        [[NSColor colorWithCalibratedWhite:1 alpha:.16] setFill];
        [[NSBezierPath bezierPathWithRoundedRect:[self slot:gapIndex] xRadius:15 yRadius:15] fill];
    }
    for (int k=0; k<(int)[images count]+dragging; k++) {
        if (dragging && k == pressed) continue;
        int i = k == [images count] ? pressed : k;
        NSRect slot = NSOffsetRect([self slot:i], round(motion[i].x), 0);
        if (dragging && i == pressed) {
            slot = NSInsetRect(NSOffsetRect(slot,0,5),-2,-2);
            [[NSColor colorWithCalibratedWhite:0 alpha:.23] setFill];
            [[NSBezierPath bezierPathWithRoundedRect:NSInsetRect(slot,5,5) xRadius:15 yRadius:15] fill];
        } else if (i == hover || i == pressed) {
            [[rgba([state objectForKey:@"ink"]) colorWithAlphaComponent:i == pressed ? .16 : .09] setFill];
            [[NSBezierPath bezierPathWithRoundedRect:slot xRadius:12 yRadius:12] fill];
        }
        if (focus == i) {
            NSBezierPath *ring = [NSBezierPath bezierPathWithRoundedRect:NSInsetRect(slot,1,1) xRadius:12 yRadius:12];
            [ring setLineWidth:2];
            [rgba([state objectForKey:@"accent"]) setStroke];
            [ring stroke];
        }
        NSString *key = [self keyAt:i];
        CGFloat inset = (i == 0 || i == [images count]-1 || [key isEqual:@":more"]) ? 12 : 8;
        if (!dragging && i == pressed && number(state, @"animate")) inset += round(size*.03);
        [[images objectAtIndex:i] drawInRect:NSInsetRect(slot,inset,inset) fromRect:NSZeroRect
                                   operation:NSCompositeSourceOver fraction:1];
        NSDictionary *item = [[state objectForKey:@"tiles"] objectAtIndex:i];
        int count = number(item, @"count");
        if (count) {
            BOOL active = number(item, @"active");
            CGFloat width = active ? LMSizeDockActiveWidth : LMSizeDockOpenWidth;
            [rgba([state objectForKey:active ? @"accent" : @"ink"]) setFill];
            NSRectFill(NSMakeRect(NSMidX(slot)-width/2,NSMinY(slot)+2,width,LMSizeDockLineHeight));
        }
        if (count > 1) {
            NSRect badge = NSMakeRect(NSMaxX(slot)-20, NSMaxY(slot)-19, 18,18);
            [rgba([state objectForKey:@"ink"]) setFill];
            [[NSBezierPath bezierPathWithOvalInRect:badge] fill];
            NSString *label = count > 99 ? @"99+" : [NSString stringWithFormat:@"%d", count];
            NSDictionary *font = shellFont(count > 99 ? 8 : 11, YES,
                number(state, @"dark") ? [NSColor blackColor] : [NSColor whiteColor]);
            badge.origin.x += floor((18-[label sizeWithAttributes:font].width)/2);
            shellText(label, badge, font);
        }
    }
}
- (void)dealloc {
    free(motion);
    [state release];
    [self hideTip];
    [images release];
    [super dealloc];
}
@end
