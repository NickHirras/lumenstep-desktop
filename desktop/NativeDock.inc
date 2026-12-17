// SPDX-License-Identifier: GPL-2.0-or-later
// All distances are in logical points. Preserve position and velocity when
// crossing more than one slot or reversing a drag before a frame finishes.
typedef struct {
    CGFloat x, velocity, target;
} DockMotion;

static double dockTime(void) {
    struct timespec now;
    clock_gettime(CLOCK_MONOTONIC, &now);
    return now.tv_sec + now.tv_nsec * 1e-9;
}

@interface Dock : NSView {
    NSDictionary *state;
    NSMutableArray *images;
    int size, pinned, hover, pressed, gapIndex;
    NSPoint start;
    BOOL dragging;
    DockMotion *motion;
    NSTimer *timer;
    double lastFrame;
    BOOL separated;
    LayerWindow *tip;
}
- (id)initWithState:(NSDictionary *)message width:(CGFloat)width;
@end
@implementation Dock
- (id)initWithState:(NSDictionary *)message width:(CGFloat)width {
    NSArray *tiles = [message objectForKey:@"tiles"];
    int count = [tiles count];
    // Slots 0 and pinned-1 are fixed All Apps and System Settings.
    pinned = number(message, @"pinned") + 2;
    separated = count > pinned;
    int gap = separated ? 13 : 0;
    size = MIN(number(message, @"size"), MAX(16, (int)(width-40-gap)/MAX(1,count)-14));
    self = [super initWithFrame:NSMakeRect(0,0,16+count*(size+14)+gap,size+26)];
    state = [message retain];
    images = [NSMutableArray new];
    for (NSDictionary *tile in tiles) {
        NSData *data = [[NSData alloc] initWithBase64EncodedString:[tile objectForKey:@"image"] options:0];
        NSImage *icon = [[NSImage alloc] initWithData:data];
        [images addObject:icon];
        [icon release];
        [data release];
    }
    hover = pressed = gapIndex = -1;
    motion = calloc(count, sizeof(DockMotion));
    return self;
}
- (BOOL)dodge { return number(state, @"dodge") != 0; }
- (NSRect)slot:(int)i {
    return NSMakeRect(9+i*(size+14)+(i>=pinned ? 13 : 0), 5, size+12, size+16);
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
        role:@"lumenstep-tooltip" layer:Overlay anchors:BottomEdge zone:-1 bottom:[self bounds].size.height+21];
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
    double now = dockTime();
    double dt = now - lastFrame, decay = exp(-32 * dt);
    lastFrame = now;
    BOOL moving = NO;
    for (int i=1; i<pinned-1; i++) {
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
        for (int i=1; i<pinned-1; i++)
            if (!dragging || i != pressed) motion[i].x = motion[i].target;
        [self setNeedsDisplay:YES];
    } else if (!timer) {
        lastFrame = dockTime();
        timer = [NSTimer scheduledTimerWithTimeInterval:1.0/60 target:self
            selector:@selector(step:) userInfo:nil repeats:YES];
    }
}
- (void)continueMotionFrom:(Dock *)other {
    if (other->pinned != pinned || other->size != size) return;
    for (int i=1; i<pinned-1; i++) {
        for (int j=1; j<pinned-1; j++) {
            if ([[self keyAt:i] isEqual:[other keyAt:j]]) {
                motion[i].x = other->motion[j].x + (j-i)*(size+14);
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
}
- (void)rightMouseDown:(NSEvent *)event {
    [self hideTip];
    int i = [self hit:event];
    if (i <= 0 || dragging) return;
    LayerWindow *window = (LayerWindow *)[self window];
    sendEvent([NSDictionary dictionaryWithObjectsAndKeys:@"launcherContext", @"kind",
        [self keyAt:i], @"key", [window output], @"output",
        [NSNumber numberWithDouble:NSMidX([self slot:i])-NSMidX([self bounds])], @"offset",
        [NSNumber numberWithDouble:NSHeight([self bounds])+20], @"bottom", nil]);
}
- (int)target:(NSEvent *)event {
    NSPoint p = [event locationInWindow];
    if (p.y < 0 || p.y > NSHeight([self bounds]) ||
        p.x < NSMinX([self slot:1])-1 || p.x > NSMaxX([self slot:pinned-2])+1) return -1;
    CGFloat slot = pressed + (p.x-start.x)/(size+14);
    // A small dead band at the midpoint prevents chatter on touchpads.
    if (gapIndex >= 0 && fabs(slot-gapIndex) < .55) return gapIndex;
    return MIN(pinned-2, MAX(1, (int)round(slot)));
}
- (void)moveGap:(int)index {
    gapIndex = index;
    int to = index < 0 ? pressed : index;
    for (int i=1; i<pinned-1; i++) {
        int shift = (to <= i && i < pressed) - (pressed < i && i <= to);
        motion[i].target = (size+14) * shift;
    }
    [self animate];
}
- (void)mouseDragged:(NSEvent *)event {
    if (pressed < 1 || pressed >= pinned-1) return;
    NSPoint p = [event locationInWindow];
    if (!dragging) {
        if (hypot(p.x-start.x, p.y-start.y) < 5) return;
        dragging = YES;
        hover = -1;
        [(LayerWindow *)[self window] setKeyboardActive:YES];
    }
    motion[pressed].x = MIN((pinned-2-pressed)*(size+14), MAX((1-pressed)*(size+14), p.x-start.x));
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
        motion[pressed].target = (target-pressed)*(size+14);
        sendEvent([NSDictionary dictionaryWithObjectsAndKeys:@"reorder", @"kind",
            [self keyAt:pressed], @"key", [self keyAt:target], @"target", nil]);
    }
    gapIndex = pressed = -1;
}
- (void)keyDown:(NSEvent *)event {
    if (dragging && [[event characters] isEqual:@"\033"]) [self finishDrag:-1];
}
- (void)mouseUp:(NSEvent *)event {
    if (dragging) {
        [self finishDrag:[self target:event]];
    } else if (pressed >= 0 && pressed == [self hit:event]) {
        sendEvent([NSDictionary dictionaryWithObjectsAndKeys:@"activate", @"kind",
                   [self keyAt:pressed], @"key", [(LayerWindow *)[self window] output], @"output", nil]);
    }
    pressed = -1;
}
- (void)drawRect:(NSRect)rect {
    NSRectFillUsingOperation(rect, NSCompositeClear);
    NSBezierPath *plate = [NSBezierPath bezierPathWithRoundedRect:NSInsetRect([self bounds],.5,.5)
                                                          xRadius:23 yRadius:23];
    [rgba([state objectForKey:@"fill"]) setFill];
    [plate fill];
    [rgba([state objectForKey:@"border"]) setStroke];
    [plate stroke];
    if (separated) {
        CGFloat x = NSMinX([self slot:pinned])-7.5;
        [NSBezierPath strokeLineFromPoint:NSMakePoint(x,16) toPoint:NSMakePoint(x,size+10)];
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
        } else if (i == hover) {
            [[NSColor colorWithCalibratedWhite:1 alpha:number(state, @"dark") ? .16 : .19] setFill];
            [[NSBezierPath bezierPathWithRoundedRect:slot xRadius:15 yRadius:15] fill];
        }
        CGFloat inset = (i == 0 || i == pinned-1) ? round(size*.09) : 0;
        [[images objectAtIndex:i] drawInRect:NSInsetRect(slot,6+inset,8+inset) fromRect:NSZeroRect
                                   operation:NSCompositeSourceOver fraction:1];
        if (number([[state objectForKey:@"tiles"] objectAtIndex:i], @"running")) {
            NSRect dot = NSMakeRect(NSMidX(slot)-3,NSMinY(slot),6,6);
            [[NSColor colorWithCalibratedWhite:0 alpha:.28] setFill];
            [[NSBezierPath bezierPathWithOvalInRect:dot] fill];
            [[NSColor whiteColor] setFill];
            [[NSBezierPath bezierPathWithOvalInRect:NSInsetRect(dot,.6,.6)] fill];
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
