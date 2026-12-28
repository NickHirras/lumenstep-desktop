// SPDX-License-Identifier: GPL-2.0-or-later
// Native Temporary-plane Bluetooth & Network Quick-Controls cards for LumenShell.
#import "../kit/LumenBar.inc"

static void connDrawRoundedStroke(NSRect r, CGFloat radius, CGFloat width, NSColor *color) {
    NSBezierPath *p = [NSBezierPath bezierPathWithRoundedRect:r xRadius:radius yRadius:radius];
    [p setLineWidth:width];
    [color setStroke];
    [p stroke];
}

static void connDrawBtRune(CGFloat cx, CGFloat cy, CGFloat s, NSColor *color) {
    NSBezierPath *p = [NSBezierPath bezierPath];
    [p setLineWidth:MAX(1.2, 1.5 * s)];
    [p setLineCapStyle:NSRoundLineCapStyle];
    [p setLineJoinStyle:NSRoundLineJoinStyle];
    [p moveToPoint:NSMakePoint(cx - 3.6 * s, cy - 3.0 * s)];
    [p lineToPoint:NSMakePoint(cx + 3.6 * s, cy + 3.0 * s)];
    [p lineToPoint:NSMakePoint(cx, cy + 6.0 * s)];
    [p lineToPoint:NSMakePoint(cx, cy - 6.0 * s)];
    [p lineToPoint:NSMakePoint(cx + 3.6 * s, cy - 3.0 * s)];
    [p lineToPoint:NSMakePoint(cx - 3.6 * s, cy + 3.0 * s)];
    [color setStroke];
    [p stroke];
}

static void connDrawBtCategory(NSString *cat, CGFloat cx, CGFloat cy, CGFloat size, NSColor *color) {
    CGFloat s = size / 16.0;
    [NSGraphicsContext saveGraphicsState];
    [color setStroke];
    [color setFill];
    NSBezierPath *p = [NSBezierPath bezierPath];
    [p setLineWidth:MAX(1.2, 1.5 * s)];
    [p setLineCapStyle:NSRoundLineCapStyle];
    [p setLineJoinStyle:NSRoundLineJoinStyle];
    if ([cat isEqual:@"headphones"]) {
        [p appendBezierPathWithArcWithCenter:NSMakePoint(cx, cy - 0.5 * s) radius:5.0 * s startAngle:180 endAngle:360];
        [p stroke];
        [[NSBezierPath bezierPathWithRoundedRect:NSMakeRect(cx - 6.1 * s, cy - 0.5 * s, 2.7 * s, 5.6 * s) xRadius:1.2 * s yRadius:1.2 * s] fill];
        [[NSBezierPath bezierPathWithRoundedRect:NSMakeRect(cx + 3.4 * s, cy - 0.5 * s, 2.7 * s, 5.6 * s) xRadius:1.2 * s yRadius:1.2 * s] fill];
    } else if ([cat isEqual:@"speaker"]) {
        [[NSBezierPath bezierPathWithRoundedRect:NSMakeRect(cx - 4.6 * s, cy - 6.0 * s, 9.2 * s, 12.0 * s) xRadius:1.8 * s yRadius:1.8 * s] stroke];
        [[NSBezierPath bezierPathWithOvalInRect:NSMakeRect(cx - 1.3 * s, cy - 3.8 * s, 2.6 * s, 2.6 * s)] fill];
        [p appendBezierPathWithOvalInRect:NSMakeRect(cx - 2.5 * s, cy - 0.2 * s, 5.0 * s, 5.0 * s)];
        [p stroke];
    } else if ([cat isEqual:@"keyboard"]) {
        [[NSBezierPath bezierPathWithRoundedRect:NSMakeRect(cx - 6.4 * s, cy - 4.0 * s, 12.8 * s, 8.0 * s) xRadius:1.5 * s yRadius:1.5 * s] stroke];
        CGFloat kxs[] = {-3.8, -1.3, 1.3, 3.8};
        for (int i = 0; i < 4; i++)
            [[NSBezierPath bezierPathWithOvalInRect:NSMakeRect(cx + kxs[i] * s - 0.7 * s, cy - 2.0 * s, 1.4 * s, 1.4 * s)] fill];
        [p moveToPoint:NSMakePoint(cx - 3.4 * s, cy + 1.8 * s)];
        [p lineToPoint:NSMakePoint(cx + 3.4 * s, cy + 1.8 * s)];
        [p stroke];
    } else if ([cat isEqual:@"mouse"]) {
        [[NSBezierPath bezierPathWithRoundedRect:NSMakeRect(cx - 3.9 * s, cy - 5.8 * s, 7.8 * s, 11.6 * s) xRadius:3.9 * s yRadius:3.9 * s] stroke];
        [p moveToPoint:NSMakePoint(cx, cy - 3.5 * s)];
        [p lineToPoint:NSMakePoint(cx, cy - 0.8 * s)];
        [p stroke];
    } else if ([cat isEqual:@"phone"]) {
        [[NSBezierPath bezierPathWithRoundedRect:NSMakeRect(cx - 3.7 * s, cy - 6.0 * s, 7.4 * s, 12.0 * s) xRadius:1.4 * s yRadius:1.4 * s] stroke];
        [p moveToPoint:NSMakePoint(cx - 1.2 * s, cy + 3.7 * s)];
        [p lineToPoint:NSMakePoint(cx + 1.2 * s, cy + 3.7 * s)];
        [p stroke];
    } else if ([cat isEqual:@"computer"]) {
        [[NSBezierPath bezierPathWithRoundedRect:NSMakeRect(cx - 5.8 * s, cy - 4.6 * s, 11.6 * s, 7.4 * s) xRadius:1.3 * s yRadius:1.3 * s] stroke];
        [p moveToPoint:NSMakePoint(cx - 6.8 * s, cy + 4.6 * s)];
        [p lineToPoint:NSMakePoint(cx + 6.8 * s, cy + 4.6 * s)];
        [p stroke];
    } else {
        connDrawBtRune(cx, cy, s, color);
    }
    [NSGraphicsContext restoreGraphicsState];
}

static void connDrawWifiSignal(int bars, BOOL secured, CGFloat cx, CGFloat cy, CGFloat size, NSColor *fg, NSColor *muted) {
    CGFloat s = size / 16.0;
    CGFloat dotY = cy + 4.4 * s;
    int activeBars = MAX(0, MIN(4, bars));
    [NSGraphicsContext saveGraphicsState];
    for (int idx = 0; idx < 3; idx++) {
        CGFloat r = (3.6 + idx * 2.8) * s;
        NSBezierPath *arc = [NSBezierPath bezierPath];
        [arc setLineWidth:MAX(1.2, 1.55 * s)];
        [arc setLineCapStyle:NSRoundLineCapStyle];
        // Flipped coordinates: upward arcs sweep 220..320 degrees.
        [arc appendBezierPathWithArcWithCenter:NSMakePoint(cx, dotY) radius:r startAngle:220 endAngle:320];
        [(activeBars >= idx + 2 ? fg : muted) setStroke];
        [arc stroke];
    }
    [(activeBars >= 1 ? fg : muted) setFill];
    [[NSBezierPath bezierPathWithOvalInRect:NSMakeRect(cx - 1.3 * s, dotY - 1.3 * s, 2.6 * s, 2.6 * s)] fill];
    if (secured) {
        CGFloat lx = cx + 5.0 * s, ly = cy + 2.4 * s;
        NSBezierPath *shackle = [NSBezierPath bezierPath];
        [shackle setLineWidth:MAX(1.0, 1.1 * s)];
        [shackle appendBezierPathWithArcWithCenter:NSMakePoint(lx, ly - 1.1 * s) radius:1.5 * s startAngle:180 endAngle:360];
        [fg setStroke];
        [shackle stroke];
        [fg setFill];
        [[NSBezierPath bezierPathWithRoundedRect:NSMakeRect(lx - 2.2 * s, ly - 1.1 * s, 4.4 * s, 3.6 * s) xRadius:0.8 * s yRadius:0.8 * s] fill];
    }
    [NSGraphicsContext restoreGraphicsState];
}

static void connDrawEthernet(CGFloat cx, CGFloat cy, CGFloat size, NSColor *color) {
    CGFloat s = size / 16.0;
    [NSGraphicsContext saveGraphicsState];
    [color setStroke];
    NSBezierPath *p = [NSBezierPath bezierPath];
    [p setLineWidth:MAX(1.2, 1.45 * s)];
    [p setLineCapStyle:NSRoundLineCapStyle];
    [p setLineJoinStyle:NSRoundLineJoinStyle];
    [p appendBezierPathWithRoundedRect:NSMakeRect(cx - 5.8 * s, cy - 4.8 * s, 11.6 * s, 8.6 * s) xRadius:1.6 * s yRadius:1.6 * s];
    CGFloat pins[] = {-2.5, 0.0, 2.5};
    for (int i = 0; i < 3; i++) {
        [p moveToPoint:NSMakePoint(cx + pins[i] * s, cy - 2.4 * s)];
        [p lineToPoint:NSMakePoint(cx + pins[i] * s, cy - 0.5 * s)];
    }
    [p moveToPoint:NSMakePoint(cx - 2.4 * s, cy + 3.8 * s)];
    [p lineToPoint:NSMakePoint(cx - 2.4 * s, cy + 5.6 * s)];
    [p moveToPoint:NSMakePoint(cx + 2.4 * s, cy + 3.8 * s)];
    [p lineToPoint:NSMakePoint(cx + 2.4 * s, cy + 5.6 * s)];
    [p moveToPoint:NSMakePoint(cx - 4.8 * s, cy + 5.6 * s)];
    [p lineToPoint:NSMakePoint(cx + 4.8 * s, cy + 5.6 * s)];
    [p stroke];
    [NSGraphicsContext restoreGraphicsState];
}

static void connDrawVpn(CGFloat cx, CGFloat cy, CGFloat size, NSColor *color) {
    CGFloat s = size / 16.0;
    [NSGraphicsContext saveGraphicsState];
    [color setStroke];
    NSBezierPath *p = [NSBezierPath bezierPath];
    [p setLineWidth:MAX(1.2, 1.45 * s)];
    [p setLineCapStyle:NSRoundLineCapStyle];
    [p setLineJoinStyle:NSRoundLineJoinStyle];
    [p moveToPoint:NSMakePoint(cx, cy - 6.0 * s)];
    [p lineToPoint:NSMakePoint(cx + 5.0 * s, cy - 3.9 * s)];
    [p lineToPoint:NSMakePoint(cx + 4.5 * s, cy + 1.2 * s)];
    [p curveToPoint:NSMakePoint(cx, cy + 6.2 * s) controlPoint1:NSMakePoint(cx + 3.9 * s, cy + 4.0 * s) controlPoint2:NSMakePoint(cx + 1.8 * s, cy + 5.4 * s)];
    [p curveToPoint:NSMakePoint(cx - 4.5 * s, cy + 1.2 * s) controlPoint1:NSMakePoint(cx - 1.8 * s, cy + 5.4 * s) controlPoint2:NSMakePoint(cx - 3.9 * s, cy + 4.0 * s)];
    [p lineToPoint:NSMakePoint(cx - 5.0 * s, cy - 3.9 * s)];
    [p closePath];
    [p stroke];
    NSBezierPath *chk = [NSBezierPath bezierPath];
    [chk setLineWidth:MAX(1.2, 1.45 * s)];
    [chk setLineCapStyle:NSRoundLineCapStyle];
    [chk setLineJoinStyle:NSRoundLineJoinStyle];
    [chk moveToPoint:NSMakePoint(cx - 2.1 * s, cy + 0.1 * s)];
    [chk lineToPoint:NSMakePoint(cx - 0.5 * s, cy + 1.7 * s)];
    [chk lineToPoint:NSMakePoint(cx + 2.4 * s, cy - 1.5 * s)];
    [chk stroke];
    [NSGraphicsContext restoreGraphicsState];
}

static void connDrawClover(CGFloat cx, CGFloat cy, CGFloat size, double phase, BOOL reduced, NSColor *color) {
    CGFloat r = size * 0.25;
    CGFloat offset = size * 0.16;
    [NSGraphicsContext saveGraphicsState];
    NSAffineTransform *xf = [NSAffineTransform transform];
    [xf translateXBy:cx yBy:cy];
    if (!reduced) [xf rotateByRadians:phase];
    [xf concat];
    [color setFill];
    for (int i = 0; i < 4; i++) {
        double a = i * (M_PI * 0.5);
        [[NSBezierPath bezierPathWithOvalInRect:NSMakeRect(cos(a) * offset - r, sin(a) * offset - r, r * 2, r * 2)] fill];
    }
    [NSGraphicsContext restoreGraphicsState];
}

static void connDrawSwitch(NSRect r, double pos, BOOL enabled, BOOL focused, const LMPalette *pal, double alpha) {
    double t = lmClamp01(pos);
    CGFloat h = MIN(20.0, NSHeight(r));
    CGFloat w = 36.0;
    NSRect track = NSMakeRect(round(NSMidX(r) - w * 0.5), round(NSMidY(r) - h * 0.5), w, h);
    unsigned int fillHex = LMMixHex(pal->switchOffBg, pal->accentFill, t);
    NSColor *fill = [LMRawColor(fillHex) colorWithAlphaComponent:(enabled ? 1.0 : 0.46) * alpha];
    [fill setFill];
    [[NSBezierPath bezierPathWithRoundedRect:track xRadius:h * 0.5 yRadius:h * 0.5] fill];
    CGFloat thumb = h - 4.0;
    CGFloat tx = NSMinX(track) + 2.0 + (CGFloat)t * (w - thumb - 4.0);
    NSRect knob = NSMakeRect(tx, NSMinY(track) + 2.0, thumb, thumb);
    [[NSColor colorWithCalibratedWhite:1.0 alpha:(enabled ? 0.98 : 0.72) * alpha] setFill];
    [[NSBezierPath bezierPathWithOvalInRect:knob] fill];
    if (focused) {
        connDrawRoundedStroke(NSInsetRect(track, -2.5, -2.5), h * 0.5 + 2.5, 2.0,
                              [LMRawColor(pal->accentBorder) colorWithAlphaComponent:alpha]);
    }
}

static void connDrawTabular(NSString *str, NSRect box, NSFont *font, NSColor *color, BOOL rightAlign) {
    if (![str length]) return;
    NSDictionary *attrs = [NSDictionary dictionaryWithObjectsAndKeys:
        font, NSFontAttributeName, color, NSForegroundColorAttributeName, nil];
    NSString *fit = LMFitTabular(str, NSWidth(box), attrs);
    NSSize sz = LMMeasureTabularString(fit, attrs);
    CGFloat x = rightAlign ? (NSMaxX(box) - sz.width) : NSMinX(box);
    CGFloat y = round(NSMidY(box) - sz.height * 0.5);
    LMDrawTabularString(fit, NSMakePoint(x, y), attrs);
}

// ---------------------------------------------------------------------------
// Native Bluetooth Popover (AppKit shell)
// ---------------------------------------------------------------------------

@interface BluetoothControls : NSObject {
    LayerWindow *window;
    int serial;
}
- (void)receive:(NSDictionary *)message;
- (void)close:(NSString *)action;
- (void)syncOutputs:(NSDictionary *)walls;
@end

@interface BluetoothCard : NSView {
    BluetoothControls *owner;
    NSDictionary *state;
    NSRect card, switchRect, footerRect;
    NSRect rowRects[16], btnRects[16];
    NSString *rowPaths[16];
    BOOL rowConnected[16];
    BOOL rowConnecting[16];
    int rowCount, focusedStop, hoveredStop;
    LMSpring revealSpring, switchSpring;
    double spinPhase;
    NSTimeInterval animRequested;
    BOOL revealReady, switchReady;
}
- (id)initWithBluetoothOwner:(BluetoothControls *)controls;
- (void)update:(NSDictionary *)message;
@end

@implementation BluetoothControls
- (void)close:(NSString *)action {
    if (!window) return;
    sendEvent([NSDictionary dictionaryWithObjectsAndKeys:
        @"bluetoothControls", @"kind",
        action, @"action",
        [NSNumber numberWithInt:serial], @"serial", nil]);
    [window setKeyboardActive:NO];
    [window close];
    [window autorelease];
    window = nil;
}
- (void)syncOutputs:(NSDictionary *)walls {
    if (window && ![walls objectForKey:[window output]]) [self close:@"dismiss"];
}
- (void)receive:(NSDictionary *)message {
    int next = number(message, @"serial");
    if (!number(message, @"present")) { [self close:@"dismiss"]; return; }
    if (window && serial == next) {
        [(BluetoothCard *)[window contentView] update:message];
        return;
    }
    [self close:@"dismiss"];
    serial = next;
    NSString *output = [message objectForKey:@"output"];
    if (![[GSCurrentServer() desktopOutputs] containsObject:output]) return;
    BluetoothCard *view = [[BluetoothCard alloc] initWithBluetoothOwner:self];
    [view update:message];
    window = [[LayerWindow alloc] initOn:output view:view role:@"lumenstep-menu"
        layer:Overlay anchors:AllEdges zone:-1 bottom:0];
    [window setKeyboardActive:YES];
    [window makeKeyWindow];
    [window setAcceptsMouseMovedEvents:YES];
    [window makeFirstResponder:view];
    [view release];
}
@end

@implementation BluetoothCard
- (BOOL)isFlipped { return YES; }
- (BOOL)acceptsFirstResponder { return YES; }
- (NSString *)accessibilityLabel { return @"Bluetooth"; }
- (id)initWithBluetoothOwner:(BluetoothControls *)controls {
    self = [super initWithFrame:NSMakeRect(0, 0, 2, 2)];
    owner = controls;
    hoveredStop = -1;
    return self;
}
- (void)dealloc {
    for (int i = 0; i < 16; i++) [rowPaths[i] release];
    [state release];
    [super dealloc];
}
- (void)sendAction:(NSString *)action path:(NSString *)path enabled:(NSNumber *)enabled {
    NSMutableDictionary *msg = [NSMutableDictionary dictionaryWithObjectsAndKeys:
        @"bluetoothControls", @"kind",
        action, @"action",
        [NSNumber numberWithInt:number(state, @"serial")], @"serial", nil];
    if (path) [msg setObject:path forKey:@"path"];
    if (enabled) [msg setObject:enabled forKey:@"enabled"];
    sendEvent(msg);
}
- (void)place {
    for (int i = 0; i < 16; i++) { [rowPaths[i] release]; rowPaths[i] = nil; }
    rowCount = 0;
    CGFloat w = MIN(LMSizePopover, MAX(240, NSWidth([self bounds]) - 24));
    CGFloat anchor = [state objectForKey:@"x"] ? number(state, @"x") : (NSWidth([self bounds]) - w / 2 - 12);
    CGFloat x = MAX(12, MIN(NSWidth([self bounds]) - w - 12, round(anchor - w / 2)));
    BOOL reduced = LMReducedMotion() || number(state, @"reducedMotion");
    CGFloat slide = reduced ? 0.0 : (CGFloat)((1.0 - revealSpring.value) * -8.0);
    CGFloat y = LMSizePanel + 6 + slide;
    CGFloat left = x + 12, inner = w - 24;
    CGFloat top = y + 12;
    switchRect = NSMakeRect(left + inner - 38, top, 38, 24);
    top += 24 + 10 + 1 + 8;

    BOOL powered = number(state, @"powered");
    if (!powered) {
        top += 26;
    } else {
        NSArray *conn = [state objectForKey:@"connected"];
        NSArray *pair = [state objectForKey:@"paired"];
        if ([conn count]) {
            top += 18;
            for (NSDictionary *dev in conn) {
                if (rowCount >= 16) break;
                rowRects[rowCount] = NSMakeRect(left, top, inner, 44);
                btnRects[rowCount] = NSMakeRect(left + inner - 84, top + 8, 80, 28);
                rowPaths[rowCount] = [[dev objectForKey:@"path"] copy];
                rowConnected[rowCount] = YES;
                rowConnecting[rowCount] = number(dev, @"connecting");
                rowCount++;
                top += 48;
            }
            top += 4;
        }
        if ([pair count]) {
            top += 18;
            for (NSDictionary *dev in pair) {
                if (rowCount >= 16) break;
                rowRects[rowCount] = NSMakeRect(left, top, inner, 44);
                btnRects[rowCount] = NSMakeRect(left + inner - 74, top + 8, 70, 28);
                rowPaths[rowCount] = [[dev objectForKey:@"path"] copy];
                rowConnected[rowCount] = NO;
                rowConnecting[rowCount] = number(dev, @"connecting");
                rowCount++;
                top += 48;
            }
            top += 4;
        }
        if (![conn count] && ![pair count]) top += 34;
    }
    if ([[state objectForKey:@"error"] length]) top += 22;
    top += 1 + 8;
    footerRect = NSMakeRect(left, top, inner, 32);
    top += 32 + 12;
    card = NSMakeRect(x, y, w, top - y);
    int totalStops = 1 + rowCount + 1;
    if (focusedStop >= totalStops) focusedStop = totalStops - 1;
    if (focusedStop < 0) focusedStop = 0;
}
- (void)resizeSubviewsWithOldSize:(NSSize)size { [self place]; }
- (void)update:(NSDictionary *)message {
    [state release];
    state = [message retain];
    BOOL reduced = LMReducedMotion() || number(state, @"reducedMotion");
    double now = LMMotionNow();
    if (!revealReady) {
        LMSpringTargetSpatial(&revealSpring, 1.0, now, LMSpringSpatialFast, 0.004, reduced);
        if (!reduced) { revealSpring.value = 0.0; revealSpring.velocity = 0.0; }
        revealReady = YES;
    }
    double swDest = number(state, @"powered") ? 1.0 : 0.0;
    if (!switchReady || switchSpring.destination != swDest || reduced) {
        LMSpringTargetSpatial(&switchSpring, swDest, now, LMSpringSpatialFast, 0.004, !switchReady || reduced);
        switchReady = YES;
    }
    [self place];
    [self setNeedsDisplay:YES];
}
- (void)activateStop:(int)stop {
    if (stop == 0) {
        BOOL next = !number(state, @"powered");
        [self sendAction:@"power" path:nil enabled:[NSNumber numberWithBool:next]];
    } else if (stop <= rowCount) {
        int idx = stop - 1;
        if (rowConnecting[idx]) return;
        [self sendAction:rowConnected[idx] ? @"disconnect" : @"connect" path:rowPaths[idx] enabled:nil];
    } else {
        [owner close:@"openSettings"];
    }
}
- (BOOL)consumeLayerEvent:(NSEvent *)event {
    NSEventType type = [event type];
    NSPoint pt = [self convertPoint:[event locationInWindow] fromView:nil];
    int totalStops = 1 + rowCount + 1;
    if (type == NSLeftMouseDown || type == NSRightMouseDown) {
        if (!NSPointInRect(pt, card)) { [owner close:@"dismiss"]; return YES; }
        if (type == NSRightMouseDown) return YES;
        if (NSPointInRect(pt, switchRect)) { focusedStop = 0; [self activateStop:0]; return YES; }
        for (int i = 0; i < rowCount; i++) {
            if (NSPointInRect(pt, btnRects[i]) || NSPointInRect(pt, rowRects[i])) {
                focusedStop = i + 1;
                [self activateStop:i + 1];
                return YES;
            }
        }
        if (NSPointInRect(pt, footerRect)) { focusedStop = totalStops - 1; [self activateStop:totalStops - 1]; return YES; }
        return YES;
    }
    if (type == NSMouseMoved) {
        int h = -1;
        if (NSPointInRect(pt, switchRect)) h = 0;
        else if (NSPointInRect(pt, footerRect)) h = totalStops - 1;
        else for (int i = 0; i < rowCount; i++)
            if (NSPointInRect(pt, rowRects[i])) { h = i + 1; break; }
        if (h != hoveredStop) { hoveredStop = h; [self setNeedsDisplay:YES]; }
        return YES;
    }
    if (type == NSKeyDown) {
        NSString *raw = [event charactersIgnoringModifiers];
        if (![raw length]) return NO;
        unichar key = [raw characterAtIndex:0];
        if (key == 27) { [owner close:@"dismiss"]; return YES; }
        if (key == NSDownArrowFunctionKey || key == '\t') {
            focusedStop = (focusedStop + 1) % totalStops;
            [self setNeedsDisplay:YES];
            return YES;
        }
        if (key == NSUpArrowFunctionKey || key == NSBackTabCharacter) {
            focusedStop = (focusedStop + totalStops - 1) % totalStops;
            [self setNeedsDisplay:YES];
            return YES;
        }
        if (key == 13 || key == 10 || key == NSEnterCharacter || key == ' ') {
            [self activateStop:focusedStop];
            return YES;
        }
    }
    return NO;
}
- (void)drawDeviceSection:(NSString *)heading devices:(NSArray *)devices startIdx:(int)start top:(CGFloat *)top
                      pal:(const LMPalette *)pal alpha:(double)alpha left:(CGFloat)left inner:(CGFloat)inner reduced:(BOOL)reduced {
    NSColor *ink = [LMRawColor(pal->ink) colorWithAlphaComponent:alpha];
    NSColor *muted = [LMRawColor(pal->muted) colorWithAlphaComponent:alpha];
    NSColor *accentText = [LMRawColor(pal->accentText) colorWithAlphaComponent:alpha];
    NSColor *warn = [LMRawColor(pal->warning) colorWithAlphaComponent:alpha];
    NSColor *hoverFill = [ink colorWithAlphaComponent:(pal->dark ? 0.09 : 0.06) * alpha];
    shellText(heading, NSMakeRect(left, *top, inner, 16), shellFont(11, YES, muted));
    *top += 18;
    for (int i = 0; i < (int)[devices count] && start + i < rowCount; i++) {
        int idx = start + i;
        NSDictionary *dev = [devices objectAtIndex:i];
        NSRect rr = rowRects[idx];
        NSRect br = btnRects[idx];
        if (hoveredStop == idx + 1) {
            [hoverFill setFill];
            [[NSBezierPath bezierPathWithRoundedRect:rr xRadius:8 yRadius:8] fill];
        }
        BOOL conn = number(dev, @"connected");
        BOOL busy = number(dev, @"connecting");
        connDrawBtCategory([dev objectForKey:@"category"] ?: @"bluetooth",
                           NSMinX(rr) + 14, NSMidY(rr), 16.0, conn ? accentText : muted);
        CGFloat rightLimit = NSMinX(br) - 6;
        id batObj = [dev objectForKey:@"battery"];
        if (batObj && batObj != [NSNull null]) {
            int bat = MAX(0, MIN(100, [batObj intValue]));
            NSString *batStr = [NSString stringWithFormat:@"%d%%", bat];
            NSFont *bf = LMFont(11, YES);
            NSDictionary *ba = [NSDictionary dictionaryWithObjectsAndKeys:bf, NSFontAttributeName, nil];
            CGFloat bw = ceil(LMMeasureTabularString(batStr, ba).width) + 12;
            NSRect pr = NSMakeRect(rightLimit - bw, NSMidY(rr) - 9, bw, 18);
            NSColor *pillBg = bat <= 20 ? [warn colorWithAlphaComponent:0.16 * alpha] : [ink colorWithAlphaComponent:(pal->dark ? 0.12 : 0.07) * alpha];
            [pillBg setFill];
            [[NSBezierPath bezierPathWithRoundedRect:pr xRadius:9 yRadius:9] fill];
            connDrawTabular(batStr, NSInsetRect(pr, 6, 0), bf, bat <= 20 ? warn : muted, NO);
            rightLimit -= bw + 6;
        }
        CGFloat tx = NSMinX(rr) + 32;
        CGFloat tw = MAX(30, rightLimit - tx);
        shellText([dev objectForKey:@"name"] ?: @"Device", NSMakeRect(tx, NSMinY(rr) + 5, tw, 18), shellFont(13, YES, ink));
        NSString *sub = busy ? ([[dev objectForKey:@"operation"] isEqual:@"disconnect"] ? @"Disconnecting…" : @"Connecting…") :
            (conn ? @"Connected" : @"Not connected");
        shellText(sub, NSMakeRect(tx, NSMinY(rr) + 23, tw, 15), shellFont(11, NO, (conn || busy) ? accentText : muted));

        if (busy) {
            connDrawClover(NSMidX(br), NSMidY(br), 15.0, spinPhase, reduced, accentText);
        } else {
            NSBezierPath *bp = [NSBezierPath bezierPathWithRoundedRect:NSInsetRect(br, 0.5, 0.5) xRadius:8 yRadius:8];
            NSColor *border = (focusedStop == idx + 1) ? [LMRawColor(pal->accentBorder) colorWithAlphaComponent:alpha] :
                [LMRawColor(pal->border) colorWithAlphaComponent:alpha];
            [border setStroke];
            [bp setLineWidth:(focusedStop == idx + 1) ? 2.0 : 1.0];
            [bp stroke];
            NSString *verb = conn ? @"Disconnect" : @"Connect";
            NSDictionary *vf = shellFont(12, YES, ink);
            NSSize vs = [verb sizeWithAttributes:vf];
            [verb drawAtPoint:NSMakePoint(round(NSMidX(br) - vs.width * 0.5), round(NSMidY(br) - vs.height * 0.5)) withAttributes:vf];
        }
        *top += 48;
    }
    *top += 4;
}
- (void)drawRect:(NSRect)dirty {
    NSRectFillUsingOperation(dirty, NSCompositeClear);
    if (!state) return;
    double now = LMMotionNow();
    BOOL reduced = LMReducedMotion() || number(state, @"reducedMotion");
    BOOL anim = NO;
    if (reduced) {
        revealSpring.value = 1.0; revealSpring.end = 0.0;
        switchSpring.value = number(state, @"powered") ? 1.0 : 0.0; switchSpring.end = 0.0;
    } else {
        anim |= LMSpringAdvance(&revealSpring, now);
        anim |= LMSpringAdvance(&switchSpring, now);
        for (int i = 0; i < rowCount; i++) {
            if (rowConnecting[i]) { spinPhase = fmod(spinPhase + 0.18, M_PI * 2.0); anim = YES; break; }
        }
    }
    if (anim) LMRequestFrame(self, &animRequested);
    [self place];
    double alpha = reduced ? 1.0 : lmClamp01(revealSpring.value);
    LMPalette pal = LMPaletteCurrent();
    int totalStops = 1 + rowCount + 1;

    NSBezierPath *body = [NSBezierPath bezierPathWithRoundedRect:card xRadius:14 yRadius:14];
    [NSGraphicsContext saveGraphicsState];
    NSShadow *shadow = [[[NSShadow alloc] init] autorelease];
    [shadow setShadowColor:[NSColor colorWithCalibratedWhite:0 alpha:(pal.dark ? 0.42 : 0.22) * alpha]];
    [shadow setShadowOffset:NSMakeSize(0, -12)];
    [shadow setShadowBlurRadius:32];
    [shadow set];
    [[LMColorSurfaceBg() colorWithAlphaComponent:alpha] setFill];
    [body fill];
    [NSGraphicsContext restoreGraphicsState];
    [[LMRawColor(pal.border) colorWithAlphaComponent:alpha] setStroke];
    [body setLineWidth:1.0];
    [body stroke];

    NSColor *ink = [LMRawColor(pal.ink) colorWithAlphaComponent:alpha];
    NSColor *muted = [LMRawColor(pal.muted) colorWithAlphaComponent:alpha];
    NSColor *hoverFill = [ink colorWithAlphaComponent:(pal.dark ? 0.09 : 0.06) * alpha];
    CGFloat left = NSMinX(card) + 12, inner = NSWidth(card) - 24, top = NSMinY(card) + 12;

    shellText(@"Bluetooth", NSMakeRect(left, top, inner - 50, 24), shellFont(14, YES, ink));
    connDrawSwitch(switchRect, switchSpring.value, YES, focusedStop == 0, &pal, alpha);
    top += 24 + 10;
    [[LMRawColor(pal.border) colorWithAlphaComponent:alpha] setFill];
    NSRectFill(NSMakeRect(left, top, inner, 1));
    top += 9;

    BOOL powered = number(state, @"powered");
    if (!powered) {
        shellText(@"Bluetooth is turned off.", NSMakeRect(left, top, inner, 22), shellFont(12, NO, muted));
        top += 26;
    } else {
        NSArray *conn = [state objectForKey:@"connected"];
        NSArray *pair = [state objectForKey:@"paired"];
        if ([conn count]) [self drawDeviceSection:@"CONNECTED" devices:conn startIdx:0 top:&top pal:&pal alpha:alpha left:left inner:inner reduced:reduced];
        if ([pair count]) [self drawDeviceSection:@"PAIRED" devices:pair startIdx:(int)[conn count] top:&top pal:&pal alpha:alpha left:left inner:inner reduced:reduced];
        if (![conn count] && ![pair count]) {
            shellText(@"No paired devices. Open Settings to pair a device.", NSMakeRect(left, top, inner, 28), shellFont(12, NO, muted));
            top += 34;
        }
    }
    NSString *err = [state objectForKey:@"error"];
    if ([err length]) {
        shellText(err, NSMakeRect(left, top, inner, 18), shellFont(11, NO, [LMRawColor(pal.critical) colorWithAlphaComponent:alpha]));
        top += 22;
    }
    [[LMRawColor(pal.border) colorWithAlphaComponent:alpha] setFill];
    NSRectFill(NSMakeRect(left, NSMinY(footerRect) - 9, inner, 1));

    NSBezierPath *fp = [NSBezierPath bezierPathWithRoundedRect:NSInsetRect(footerRect, 0.5, 0.5) xRadius:8 yRadius:8];
    if (hoveredStop == totalStops - 1) { [hoverFill setFill]; [fp fill]; }
    [(focusedStop == totalStops - 1 ? [LMRawColor(pal.accentBorder) colorWithAlphaComponent:alpha] : [LMRawColor(pal.border) colorWithAlphaComponent:alpha]) setStroke];
    [fp setLineWidth:(focusedStop == totalStops - 1) ? 2.0 : 1.0];
    [fp stroke];
    NSString *footLbl = @"Bluetooth Settings…";
    NSDictionary *ff = shellFont(13, YES, ink);
    NSSize fs = [footLbl sizeWithAttributes:ff];
    [footLbl drawAtPoint:NSMakePoint(round(NSMidX(footerRect) - fs.width * 0.5), round(NSMidY(footerRect) - fs.height * 0.5)) withAttributes:ff];
}
@end

// ---------------------------------------------------------------------------
// Native Network Popover (AppKit shell)
// ---------------------------------------------------------------------------

@interface NetworkControls : NSObject {
    LayerWindow *window;
    int serial;
}
- (void)receive:(NSDictionary *)message;
- (void)close:(NSString *)action;
- (void)syncOutputs:(NSDictionary *)walls;
@end

@interface NetworkCard : NSView <NSTextFieldDelegate> {
    NetworkControls *owner;
    NSDictionary *state;
    NSRect card, wifiSwitchRect, footerRect, promptBoxRect, promptCancelRect, promptJoinRect;
    NSRect hotspotRowRect, hotspotBtnRect;
    NSRect netRects[6], vpnSwitchRects[8];
    NSString *netSsids[6], *netBssids[6], *vpnUuids[8], *hotspotDeviceId;
    BOOL netSaved[6], netConnected[6], vpnActive[8], hasHotspot, hotspotConnected, hotspotConnecting;
    NSString *netModes[6];
    int netCount, vpnCount, focusedStop, hoveredStop;
    BOOL prompting;
    NSString *promptSsid, *promptBssid;
    NSSecureTextField *pwField;
    LMSpring revealSpring, wifiSpring, vpnSprings[8];
    double spinPhase;
    NSTimeInterval animRequested;
    BOOL revealReady, wifiReady, vpnReady[8];
}
- (id)initWithNetworkOwner:(NetworkControls *)controls;
- (void)update:(NSDictionary *)message;
@end

@implementation NetworkControls
- (void)close:(NSString *)action {
    if (!window) return;
    sendEvent([NSDictionary dictionaryWithObjectsAndKeys:
        @"networkControls", @"kind",
        action, @"action",
        [NSNumber numberWithInt:serial], @"serial", nil]);
    [window setKeyboardActive:NO];
    [window close];
    [window autorelease];
    window = nil;
}
- (void)syncOutputs:(NSDictionary *)walls {
    if (window && ![walls objectForKey:[window output]]) [self close:@"dismiss"];
}
- (void)receive:(NSDictionary *)message {
    int next = number(message, @"serial");
    if (!number(message, @"present")) { [self close:@"dismiss"]; return; }
    if (window && serial == next) {
        [(NetworkCard *)[window contentView] update:message];
        return;
    }
    [self close:@"dismiss"];
    serial = next;
    NSString *output = [message objectForKey:@"output"];
    if (![[GSCurrentServer() desktopOutputs] containsObject:output]) return;
    NetworkCard *view = [[NetworkCard alloc] initWithNetworkOwner:self];
    [view update:message];
    window = [[LayerWindow alloc] initOn:output view:view role:@"lumenstep-menu"
        layer:Overlay anchors:AllEdges zone:-1 bottom:0];
    [window setKeyboardActive:YES];
    [window makeKeyWindow];
    [window setAcceptsMouseMovedEvents:YES];
    [window makeFirstResponder:view];
    [view release];
}
@end

@implementation NetworkCard
- (BOOL)isFlipped { return YES; }
- (BOOL)acceptsFirstResponder { return YES; }
- (NSString *)accessibilityLabel { return @"Network"; }
- (id)initWithNetworkOwner:(NetworkControls *)controls {
    self = [super initWithFrame:NSMakeRect(0, 0, 2, 2)];
    owner = controls;
    hoveredStop = -1;
    pwField = [[NSSecureTextField alloc] initWithFrame:NSZeroRect];
    [[pwField cell] setPlaceholderString:@"Wi-Fi password"];
    [pwField setDelegate:self];
    [pwField setHidden:YES];
    [self addSubview:pwField];
    return self;
}
- (void)dealloc {
    [pwField setStringValue:@""];
    [pwField release];
    for (int i = 0; i < 6; i++) { [netSsids[i] release]; [netBssids[i] release]; [netModes[i] release]; }
    for (int i = 0; i < 8; i++) [vpnUuids[i] release];
    [hotspotDeviceId release];
    [promptSsid release]; [promptBssid release];
    [state release];
    [super dealloc];
}
- (void)clearPrompt {
    prompting = NO;
    [promptSsid release]; promptSsid = nil;
    [promptBssid release]; promptBssid = nil;
    [pwField setStringValue:@""];
    [pwField setHidden:YES];
    [[self window] makeFirstResponder:self];
}
- (void)place {
    for (int i = 0; i < 6; i++) { [netSsids[i] release]; netSsids[i] = nil; [netBssids[i] release]; netBssids[i] = nil; [netModes[i] release]; netModes[i] = nil; }
    for (int i = 0; i < 8; i++) { [vpnUuids[i] release]; vpnUuids[i] = nil; }
    [hotspotDeviceId release]; hotspotDeviceId = nil;
    hasHotspot = NO; hotspotConnected = NO; hotspotConnecting = NO;
    hotspotRowRect = NSZeroRect; hotspotBtnRect = NSZeroRect;
    netCount = 0; vpnCount = 0;

    CGFloat w = MIN(LMSizePopover, MAX(240, NSWidth([self bounds]) - 24));
    CGFloat anchor = [state objectForKey:@"x"] ? number(state, @"x") : (NSWidth([self bounds]) - w / 2 - 12);
    CGFloat x = MAX(12, MIN(NSWidth([self bounds]) - w - 12, round(anchor - w / 2)));
    BOOL reduced = LMReducedMotion() || number(state, @"reducedMotion");
    CGFloat slide = reduced ? 0.0 : (CGFloat)((1.0 - revealSpring.value) * -8.0);
    CGFloat y = LMSizePanel + 6 + slide;
    CGFloat left = x + 12, inner = w - 24, top = y + 12;

    BOOL wifiHw = number(state, @"wifiHardware");
    BOOL wifiOn = number(state, @"wireless");
    wifiSwitchRect = wifiHw ? NSMakeRect(left + inner - 38, top + 6, 38, 24) : NSZeroRect;
    top += 38 + 10;

    if (wifiHw && wifiOn) {
        top += 1 + 8 + 18;
        NSArray *nets = [state objectForKey:@"networks"];
        if ([nets count]) {
            for (NSDictionary *entry in nets) {
                if (netCount >= 6) break;
                netRects[netCount] = NSMakeRect(left, top, inner, 38);
                netSsids[netCount] = [[entry objectForKey:@"ssid"] copy];
                netBssids[netCount] = [[entry objectForKey:@"bssid"] copy];
                netModes[netCount] = [[entry objectForKey:@"joinMode"] copy];
                netSaved[netCount] = number(entry, @"saved");
                netConnected[netCount] = number(entry, @"connected");
                netCount++;
                top += 40;
            }
        } else {
            top += 24;
        }
        if (prompting) {
            promptBoxRect = NSMakeRect(left, top + 4, inner, 94);
            [pwField setFrame:NSMakeRect(left + 8, top + 28, inner - 16, 28)];
            promptJoinRect = NSMakeRect(left + inner - 84, top + 62, 76, 26);
            promptCancelRect = NSMakeRect(NSMinX(promptJoinRect) - 74, top + 62, 68, 26);
            [pwField setHidden:NO];
            top += 102;
        } else {
            promptBoxRect = NSZeroRect;
            [pwField setHidden:YES];
        }
        top += 6;
    } else {
        [pwField setHidden:YES];
    }

    NSDictionary *hs = [state objectForKey:@"phoneHotspot"];
    if ([hs isKindOfClass:[NSDictionary class]] && number(hs, @"available")) {
        hasHotspot = YES;
        hotspotConnected = number(hs, @"connected");
        hotspotConnecting = number(hs, @"connecting");
        hotspotDeviceId = [[hs objectForKey:@"deviceId"] copy];
        top += 1 + 8 + 18;
        hotspotRowRect = NSMakeRect(left, top, inner, 44);
        CGFloat bw = hotspotConnected ? 84.0 : 114.0;
        hotspotBtnRect = NSMakeRect(left + inner - bw - 2, top + 8, bw, 28);
        top += 48;
    }

    NSArray *vpns = [state objectForKey:@"vpns"];
    if ([vpns count]) {
        top += 1 + 8 + 18;
        for (NSDictionary *v in vpns) {
            if (vpnCount >= 8) break;
            vpnSwitchRects[vpnCount] = NSMakeRect(left + inner - 38, top + 8, 38, 24);
            vpnUuids[vpnCount] = [[v objectForKey:@"uuid"] copy];
            vpnActive[vpnCount] = number(v, @"active");
            vpnCount++;
            top += 42;
        }
        top += 4;
    }
    if ([[state objectForKey:@"error"] length]) top += 22;
    top += 1 + 8;
    footerRect = NSMakeRect(left, top, inner, 32);
    top += 32 + 12;
    card = NSMakeRect(x, y, w, top - y);
    int totalStops = (wifiHw ? 1 : 0) + netCount + (hasHotspot ? 1 : 0) + vpnCount + 1;
    if (focusedStop >= totalStops) focusedStop = totalStops - 1;
    if (focusedStop < 0) focusedStop = 0;
}
- (void)resizeSubviewsWithOldSize:(NSSize)size { [self place]; }
- (void)update:(NSDictionary *)message {
    [state release];
    state = [message retain];
    BOOL reduced = LMReducedMotion() || number(state, @"reducedMotion");
    double now = LMMotionNow();
    if (!revealReady) {
        LMSpringTargetSpatial(&revealSpring, 1.0, now, LMSpringSpatialFast, 0.004, reduced);
        if (!reduced) { revealSpring.value = 0.0; revealSpring.velocity = 0.0; }
        revealReady = YES;
    }
    double wDest = number(state, @"wireless") ? 1.0 : 0.0;
    if (!wifiReady || wifiSpring.destination != wDest || reduced) {
        LMSpringTargetSpatial(&wifiSpring, wDest, now, LMSpringSpatialFast, 0.004, !wifiReady || reduced);
        wifiReady = YES;
    }
    NSArray *vpns = [state objectForKey:@"vpns"];
    for (int i = 0; i < (int)[vpns count] && i < 8; i++) {
        double vd = number([vpns objectAtIndex:i], @"active") ? 1.0 : 0.0;
        if (!vpnReady[i] || vpnSprings[i].destination != vd || reduced) {
            LMSpringTargetSpatial(&vpnSprings[i], vd, now, LMSpringSpatialFast, 0.004, !vpnReady[i] || reduced);
            vpnReady[i] = YES;
        }
    }
    [self place];
    [self setNeedsDisplay:YES];
}
- (void)submitPrompt {
    NSString *pw = [pwField stringValue] ?: @"";
    [pwField setStringValue:@""];
    NSString *ssid = [[promptSsid copy] autorelease];
    NSString *bssid = [[promptBssid copy] autorelease];
    [self clearPrompt];
    sendEvent([NSDictionary dictionaryWithObjectsAndKeys:
        @"networkControls", @"kind", @"connectWifi", @"action",
        [NSNumber numberWithInt:number(state, @"serial")], @"serial",
        ssid ?: @"", @"ssid", bssid ?: @"", @"bssid", pw, @"password", nil]);
    [self place];
    [self setNeedsDisplay:YES];
}
- (void)activateStop:(int)stop {
    BOOL wifiHw = number(state, @"wifiHardware");
    int idx = stop;
    if (wifiHw) {
        if (idx == 0) {
            sendEvent([NSDictionary dictionaryWithObjectsAndKeys:
                @"networkControls", @"kind", @"wifiPower", @"action",
                [NSNumber numberWithInt:number(state, @"serial")], @"serial",
                [NSNumber numberWithBool:!number(state, @"wireless")], @"enabled", nil]);
            return;
        }
        idx--;
    }
    if (idx < netCount) {
        if (netConnected[idx]) return;
        if (netSaved[idx] || [netModes[idx] isEqual:@"open"]) {
            sendEvent([NSDictionary dictionaryWithObjectsAndKeys:
                @"networkControls", @"kind", @"connectWifi", @"action",
                [NSNumber numberWithInt:number(state, @"serial")], @"serial",
                netSsids[idx] ?: @"", @"ssid", netBssids[idx] ?: @"", @"bssid", nil]);
        } else if ([netModes[idx] isEqual:@"password"]) {
            prompting = YES;
            [promptSsid release]; promptSsid = [netSsids[idx] copy];
            [promptBssid release]; promptBssid = [netBssids[idx] copy];
            [self place];
            [[self window] makeFirstResponder:pwField];
            [self setNeedsDisplay:YES];
        } else {
            [owner close:@"openSettings"];
        }
        return;
    }
    idx -= netCount;
    if (hasHotspot) {
        if (idx == 0) {
            if (!hotspotConnecting) {
                sendEvent([NSDictionary dictionaryWithObjectsAndKeys:
                    @"networkControls", @"kind", @"toggleHotspot", @"action",
                    [NSNumber numberWithInt:number(state, @"serial")], @"serial",
                    hotspotDeviceId ?: @"", @"deviceId",
                    [NSNumber numberWithBool:!hotspotConnected], @"connect", nil]);
            }
            return;
        }
        idx--;
    }
    if (idx < vpnCount) {
        sendEvent([NSDictionary dictionaryWithObjectsAndKeys:
            @"networkControls", @"kind", @"toggleVpn", @"action",
            [NSNumber numberWithInt:number(state, @"serial")], @"serial",
            vpnUuids[idx] ?: @"", @"uuid",
            [NSNumber numberWithBool:!vpnActive[idx]], @"active", nil]);
        return;
    }
    [owner close:@"openSettings"];
}
- (BOOL)consumeLayerEvent:(NSEvent *)event {
    NSEventType type = [event type];
    NSPoint pt = [self convertPoint:[event locationInWindow] fromView:nil];
    BOOL wifiHw = number(state, @"wifiHardware");
    int hsCount = hasHotspot ? 1 : 0;
    int totalStops = (wifiHw ? 1 : 0) + netCount + hsCount + vpnCount + 1;
    if (type == NSLeftMouseDown || type == NSRightMouseDown) {
        if (!NSPointInRect(pt, card)) { [self clearPrompt]; [owner close:@"dismiss"]; return YES; }
        if (type == NSRightMouseDown) return YES;
        if (prompting) {
            if (NSPointInRect(pt, promptCancelRect)) { [self clearPrompt]; [self place]; [self setNeedsDisplay:YES]; return YES; }
            if (NSPointInRect(pt, promptJoinRect)) { [self submitPrompt]; return YES; }
            if (NSPointInRect(pt, [pwField frame])) return NO;
        }
        if (wifiHw && NSPointInRect(pt, wifiSwitchRect)) { focusedStop = 0; [self activateStop:0]; return YES; }
        int base = wifiHw ? 1 : 0;
        for (int i = 0; i < netCount; i++) {
            if (NSPointInRect(pt, netRects[i])) { focusedStop = base + i; [self activateStop:focusedStop]; return YES; }
        }
        if (hasHotspot && (NSPointInRect(pt, hotspotBtnRect) || NSPointInRect(pt, hotspotRowRect))) {
            focusedStop = base + netCount;
            [self activateStop:focusedStop];
            return YES;
        }
        for (int i = 0; i < vpnCount; i++) {
            NSRect rowHit = NSMakeRect(NSMinX(card) + 12, NSMinY(vpnSwitchRects[i]) - 6, NSWidth(card) - 24, 36);
            if (NSPointInRect(pt, rowHit)) { focusedStop = base + netCount + hsCount + i; [self activateStop:focusedStop]; return YES; }
        }
        if (NSPointInRect(pt, footerRect)) { focusedStop = totalStops - 1; [self activateStop:focusedStop]; return YES; }
        return YES;
    }
    if (type == NSMouseMoved) {
        int h = -1, base = wifiHw ? 1 : 0;
        if (wifiHw && NSPointInRect(pt, wifiSwitchRect)) h = 0;
        else if (NSPointInRect(pt, footerRect)) h = totalStops - 1;
        else if (hasHotspot && NSPointInRect(pt, hotspotRowRect)) h = base + netCount;
        else {
            for (int i = 0; i < netCount; i++)
                if (NSPointInRect(pt, netRects[i])) { h = base + i; break; }
        }
        if (h != hoveredStop) { hoveredStop = h; [self setNeedsDisplay:YES]; }
        return YES;
    }
    if (type == NSKeyDown) {
        NSString *raw = [event charactersIgnoringModifiers];
        if (![raw length]) return NO;
        unichar key = [raw characterAtIndex:0];
        if (key == 27) {
            if (prompting) { [self clearPrompt]; [self place]; [self setNeedsDisplay:YES]; return YES; }
            [owner close:@"dismiss"];
            return YES;
        }
        if (prompting && [[self window] firstResponder] == [pwField currentEditor]) {
            if (key == 13 || key == 10 || key == NSEnterCharacter) { [self submitPrompt]; return YES; }
            return NO;
        }
        if (key == NSDownArrowFunctionKey || key == '\t') {
            focusedStop = (focusedStop + 1) % totalStops;
            [self setNeedsDisplay:YES];
            return YES;
        }
        if (key == NSUpArrowFunctionKey || key == NSBackTabCharacter) {
            focusedStop = (focusedStop + totalStops - 1) % totalStops;
            [self setNeedsDisplay:YES];
            return YES;
        }
        if (key == 13 || key == 10 || key == NSEnterCharacter || key == ' ') {
            [self activateStop:focusedStop];
            return YES;
        }
    }
    return NO;
}
- (void)drawRect:(NSRect)dirty {
    NSRectFillUsingOperation(dirty, NSCompositeClear);
    if (!state) return;
    double now = LMMotionNow();
    BOOL reduced = LMReducedMotion() || number(state, @"reducedMotion");
    BOOL anim = NO;
    if (reduced) {
        revealSpring.value = 1.0; revealSpring.end = 0.0;
        wifiSpring.value = number(state, @"wireless") ? 1.0 : 0.0; wifiSpring.end = 0.0;
        for (int i = 0; i < vpnCount; i++) { vpnSprings[i].value = vpnActive[i] ? 1.0 : 0.0; vpnSprings[i].end = 0.0; }
    } else {
        anim |= LMSpringAdvance(&revealSpring, now);
        anim |= LMSpringAdvance(&wifiSpring, now);
        for (int i = 0; i < vpnCount; i++) anim |= LMSpringAdvance(&vpnSprings[i], now);
        if (hotspotConnecting) { spinPhase = fmod(spinPhase + 0.18, M_PI * 2.0); anim = YES; }
    }
    if (anim) LMRequestFrame(self, &animRequested);
    [self place];
    double alpha = reduced ? 1.0 : lmClamp01(revealSpring.value);
    LMPalette pal = LMPaletteCurrent();
    BOOL wifiHw = number(state, @"wifiHardware");
    BOOL wifiOn = number(state, @"wireless");
    int base = wifiHw ? 1 : 0;
    int hsCount = hasHotspot ? 1 : 0;
    int totalStops = base + netCount + hsCount + vpnCount + 1;

    NSBezierPath *body = [NSBezierPath bezierPathWithRoundedRect:card xRadius:14 yRadius:14];
    [NSGraphicsContext saveGraphicsState];
    NSShadow *shadow = [[[NSShadow alloc] init] autorelease];
    [shadow setShadowColor:[NSColor colorWithCalibratedWhite:0 alpha:(pal.dark ? 0.42 : 0.22) * alpha]];
    [shadow setShadowOffset:NSMakeSize(0, -12)];
    [shadow setShadowBlurRadius:32];
    [shadow set];
    [[LMColorSurfaceBg() colorWithAlphaComponent:alpha] setFill];
    [body fill];
    [NSGraphicsContext restoreGraphicsState];
    [[LMRawColor(pal.border) colorWithAlphaComponent:alpha] setStroke];
    [body setLineWidth:1.0];
    [body stroke];

    NSColor *ink = [LMRawColor(pal.ink) colorWithAlphaComponent:alpha];
    NSColor *muted = [LMRawColor(pal.muted) colorWithAlphaComponent:alpha];
    NSColor *dim = [muted colorWithAlphaComponent:0.35 * alpha];
    NSColor *accentText = [LMRawColor(pal.accentText) colorWithAlphaComponent:alpha];
    NSColor *hoverFill = [ink colorWithAlphaComponent:(pal.dark ? 0.09 : 0.06) * alpha];
    CGFloat left = NSMinX(card) + 12, inner = NSWidth(card) - 24, top = NSMinY(card) + 12;

    BOOL wired = [[state objectForKey:@"deviceType"] isEqual:@"ethernet"];
    BOOL active = [[state objectForKey:@"device"] length] > 0;
    if (wired) connDrawEthernet(left + 14, top + 19, 18.0, active ? accentText : muted);
    else connDrawWifiSignal(active ? 4 : 0, NO, left + 14, top + 19, 18.0, active ? accentText : muted, dim);

    CGFloat titleW = inner - 36 - (wifiHw ? 44 : 0);
    shellText([state objectForKey:@"connection"] ?: @"Not connected", NSMakeRect(left + 32, top, titleW, 20), shellFont(14, YES, ink));
    NSString *cLbl = [state objectForKey:@"connectivityLabel"] ?: @"";
    NSString *ip = [state objectForKey:@"ip"] ?: @"";
    NSString *sub = ([cLbl length] && [ip length]) ? [NSString stringWithFormat:@"%@ · %@", cLbl, ip] :
        ([cLbl length] ? cLbl : ([ip length] ? ip : (active ? @"Connected" : @"No active connection")));
    connDrawTabular(sub, NSMakeRect(left + 32, top + 20, titleW, 18), LMFont(11.5, NO), muted, NO);
    if (wifiHw) connDrawSwitch(wifiSwitchRect, wifiSpring.value, number(state, @"wifiAllowed"), focusedStop == 0, &pal, alpha);
    top += 38 + 10;

    if (wifiHw && wifiOn) {
        [[LMRawColor(pal.border) colorWithAlphaComponent:alpha] setFill];
        NSRectFill(NSMakeRect(left, top, inner, 1));
        top += 9;
        shellText(@"WI-FI NETWORKS", NSMakeRect(left, top, inner, 16), shellFont(11, YES, muted));
        top += 18;
        NSArray *nets = [state objectForKey:@"networks"];
        if (netCount) {
            for (int i = 0; i < netCount; i++) {
                NSDictionary *entry = [nets objectAtIndex:i];
                NSRect rr = netRects[i];
                BOOL conn = netConnected[i];
                if (hoveredStop == base + i) {
                    [hoverFill setFill];
                    [[NSBezierPath bezierPathWithRoundedRect:rr xRadius:8 yRadius:8] fill];
                }
                if (focusedStop == base + i) {
                    connDrawRoundedStroke(NSInsetRect(rr, 0.5, 0.5), 8, 2.0, [LMRawColor(pal.accentBorder) colorWithAlphaComponent:alpha]);
                }
                connDrawWifiSignal(number(entry, @"bars"), number(entry, @"secured"),
                                   NSMinX(rr) + 13, NSMidY(rr), 15.0, conn ? accentText : ink, dim);
                shellText(netSsids[i] ?: @"", NSMakeRect(NSMinX(rr) + 30, NSMinY(rr) + 3, inner - 64, 17), shellFont(13, YES, ink));
                NSString *stTxt = conn ? @"Connected" : (netSaved[i] ? @"Saved" : ([entry objectForKey:@"security"] ?: @"Open"));
                shellText(stTxt, NSMakeRect(NSMinX(rr) + 30, NSMinY(rr) + 20, inner - 64, 15), shellFont(11, NO, conn ? accentText : muted));
                if (conn) {
                    NSRect chk = NSMakeRect(NSMaxX(rr) - 26, NSMidY(rr) - 9, 20, 18);
                    [[LMRawColor(pal.accentSoft) colorWithAlphaComponent:alpha] setFill];
                    [[NSBezierPath bezierPathWithRoundedRect:chk xRadius:6 yRadius:6] fill];
                    shellText(@"✓", NSMakeRect(NSMinX(chk) + 5, NSMinY(chk), 14, 18), shellFont(11, YES, accentText));
                }
                top += 40;
            }
        } else {
            shellText(number(state, @"busy") ? @"Looking for networks…" : @"No Wi-Fi networks found.",
                      NSMakeRect(left, top, inner, 20), shellFont(12, NO, muted));
            top += 24;
        }
        if (prompting && !NSIsEmptyRect(promptBoxRect)) {
            [hoverFill setFill];
            [[NSBezierPath bezierPathWithRoundedRect:promptBoxRect xRadius:8 yRadius:8] fill];
            shellText([NSString stringWithFormat:@"Password for “%@”", promptSsid ?: @""],
                      NSMakeRect(NSMinX(promptBoxRect) + 8, NSMinY(promptBoxRect) + 5, NSWidth(promptBoxRect) - 16, 16),
                      shellFont(11, NO, muted));
            connDrawRoundedStroke(promptCancelRect, 6, 1.0, [LMRawColor(pal.border) colorWithAlphaComponent:alpha]);
            shellText(@"Cancel", NSMakeRect(NSMinX(promptCancelRect) + 14, NSMinY(promptCancelRect), NSWidth(promptCancelRect) - 16, NSHeight(promptCancelRect)), shellFont(11.5, YES, ink));
            [[LMRawColor(pal.accentFill) colorWithAlphaComponent:alpha] setFill];
            [[NSBezierPath bezierPathWithRoundedRect:promptJoinRect xRadius:6 yRadius:6] fill];
            shellText(@"Connect", NSMakeRect(NSMinX(promptJoinRect) + 14, NSMinY(promptJoinRect), NSWidth(promptJoinRect) - 16, NSHeight(promptJoinRect)), shellFont(11.5, YES, [NSColor whiteColor]));
            top += 102;
        }
        top += 6;
    }

    if (hasHotspot) {
        NSDictionary *hs = [state objectForKey:@"phoneHotspot"];
        [[LMRawColor(pal.border) colorWithAlphaComponent:alpha] setFill];
        NSRectFill(NSMakeRect(left, top, inner, 1));
        top += 9;
        shellText(@"PHONE HOTSPOT", NSMakeRect(left, top, inner, 16), shellFont(11, YES, muted));
        top += 18;
        NSRect rr = hotspotRowRect;
        NSRect br = hotspotBtnRect;
        int hsStop = base + netCount;
        if (hoveredStop == hsStop) {
            [hoverFill setFill];
            [[NSBezierPath bezierPathWithRoundedRect:rr xRadius:8 yRadius:8] fill];
        }
        connDrawBtCategory(@"phone", NSMinX(rr) + 13, NSMidY(rr), 15.0, hotspotConnected ? accentText : muted);
        CGFloat textW = MAX(32, NSMinX(br) - (NSMinX(rr) + 30) - 8);
        shellText([hs objectForKey:@"name"] ?: @"Phone", NSMakeRect(NSMinX(rr) + 30, NSMinY(rr) + 4, textW, 17), shellFont(13, YES, ink));
        id batObj = [hs objectForKey:@"battery"];
        NSMutableArray *parts = [NSMutableArray array];
        if (batObj && batObj != [NSNull null]) [parts addObject:[NSString stringWithFormat:@"%d%%", MAX(0, MIN(100, [batObj intValue]))]];
        NSString *nt = [hs objectForKey:@"networkType"];
        if ([nt isKindOfClass:[NSString class]] && [nt length]) [parts addObject:nt];
        if (hotspotConnected) [parts addObject:@"Connected"];
        NSString *subTxt = [parts count] ? [parts componentsJoinedByString:@" · "] : (hotspotConnected ? @"Connected" : @"Available");
        connDrawTabular(subTxt, NSMakeRect(NSMinX(rr) + 30, NSMinY(rr) + 22, textW, 16), LMFont(11, NO), hotspotConnected ? accentText : muted, NO);

        if (hotspotConnecting) {
            connDrawClover(NSMidX(br), NSMidY(br), 15.0, spinPhase, reduced, accentText);
        } else {
            NSBezierPath *bp = [NSBezierPath bezierPathWithRoundedRect:NSInsetRect(br, 0.5, 0.5) xRadius:8 yRadius:8];
            if (!hotspotConnected) {
                [[LMRawColor(pal.accentFill) colorWithAlphaComponent:alpha] setFill];
                [bp fill];
            }
            NSColor *bStroke = (focusedStop == hsStop) ? [LMRawColor(pal.accentBorder) colorWithAlphaComponent:alpha]
                : (hotspotConnected ? [LMRawColor(pal.border) colorWithAlphaComponent:alpha] : [LMRawColor(pal.accentFill) colorWithAlphaComponent:alpha]);
            [bStroke setStroke];
            [bp setLineWidth:(focusedStop == hsStop) ? 2.0 : 1.0];
            [bp stroke];
            NSString *verb = hotspotConnected ? @"Disconnect" : @"Connect Hotspot";
            NSColor *vColor = hotspotConnected ? ink : [[NSColor whiteColor] colorWithAlphaComponent:alpha];
            NSDictionary *vf = shellFont(11.5, YES, vColor);
            NSSize vs = [verb sizeWithAttributes:vf];
            [verb drawAtPoint:NSMakePoint(round(NSMidX(br) - vs.width * 0.5), round(NSMidY(br) - vs.height * 0.5)) withAttributes:vf];
        }
        top += 48;
    }

    NSArray *vpns = [state objectForKey:@"vpns"];
    if (vpnCount) {
        [[LMRawColor(pal.border) colorWithAlphaComponent:alpha] setFill];
        NSRectFill(NSMakeRect(left, top, inner, 1));
        top += 9;
        shellText(@"VPN", NSMakeRect(left, top, inner, 16), shellFont(11, YES, muted));
        top += 18;
        for (int i = 0; i < vpnCount; i++) {
            NSDictionary *v = [vpns objectAtIndex:i];
            BOOL on = vpnActive[i];
            connDrawVpn(left + 13, top + 20, 15.0, on ? accentText : muted);
            shellText([v objectForKey:@"name"] ?: @"VPN", NSMakeRect(left + 30, top + 4, inner - 76, 17), shellFont(13, YES, ink));
            NSString *vt = [NSString stringWithFormat:@"%@ · %@", [v objectForKey:@"type"] ?: @"VPN", on ? @"Connected" : @"Off"];
            shellText(vt, NSMakeRect(left + 30, top + 21, inner - 76, 15), shellFont(11, NO, on ? accentText : muted));
            connDrawSwitch(vpnSwitchRects[i], vpnSprings[i].value, YES, focusedStop == base + netCount + hsCount + i, &pal, alpha);
            top += 42;
        }
        top += 4;
    }

    NSString *err = [state objectForKey:@"error"];
    if ([err length]) {
        shellText(err, NSMakeRect(left, top, inner, 18), shellFont(11, NO, [LMRawColor(pal.critical) colorWithAlphaComponent:alpha]));
    }
    [[LMRawColor(pal.border) colorWithAlphaComponent:alpha] setFill];
    NSRectFill(NSMakeRect(left, NSMinY(footerRect) - 9, inner, 1));

    NSBezierPath *fp = [NSBezierPath bezierPathWithRoundedRect:NSInsetRect(footerRect, 0.5, 0.5) xRadius:8 yRadius:8];
    if (hoveredStop == totalStops - 1) { [hoverFill setFill]; [fp fill]; }
    [(focusedStop == totalStops - 1 ? [LMRawColor(pal.accentBorder) colorWithAlphaComponent:alpha] : [LMRawColor(pal.border) colorWithAlphaComponent:alpha]) setStroke];
    [fp setLineWidth:(focusedStop == totalStops - 1) ? 2.0 : 1.0];
    [fp stroke];
    NSString *footLbl = @"Network Settings…";
    NSDictionary *ff = shellFont(13, YES, ink);
    NSSize fs = [footLbl sizeWithAttributes:ff];
    [footLbl drawAtPoint:NSMakePoint(round(NSMidX(footerRect) - fs.width * 0.5), round(NSMidY(footerRect) - fs.height * 0.5)) withAttributes:ff];
}
@end

// ---------------------------------------------------------------------------
// Native Casting Popover (Google Cast, AirPlay 2 & Miracast)
// ---------------------------------------------------------------------------

static void connDrawCastGlyph(CGFloat cx, CGFloat cy, CGFloat size, NSColor *color) {
    NSRect box = NSMakeRect(cx - size * 0.5, cy - size * 0.5, size, size);
    LMDrawIcon(LMIconCast, box, color, NO);
}

@interface CastControls : NSObject {
    LayerWindow *window;
    int serial;
}
- (void)receive:(NSDictionary *)message;
- (void)close:(NSString *)action;
- (void)syncOutputs:(NSDictionary *)walls;
@end

@interface CastCard : NSView {
    CastControls *owner;
    NSDictionary *state;
    NSRect card, segRects[3], pickerRect, audioSwitchRect, footerRect;
    NSRect activePauseRect, activeStopRect;
    NSRect rowRects[12], btnRects[12];
    NSString *rowIds[12];
    BOOL rowActive[12];
    BOOL rowOnline[12];
    BOOL hasPicker, hasActiveSession, activeCanPause;
    int rowCount, focusedStop, hoveredStop;
    LMSpring revealSpring, audioSpring;
    NSTimeInterval animRequested;
    BOOL revealReady, audioReady;
}
- (id)initWithCastOwner:(CastControls *)controls;
- (void)update:(NSDictionary *)message;
@end

@implementation CastControls
- (void)close:(NSString *)action {
    if (!window) return;
    sendEvent([NSDictionary dictionaryWithObjectsAndKeys:
        @"castingControls", @"kind",
        action, @"action",
        [NSNumber numberWithInt:serial], @"serial", nil]);
    [window setKeyboardActive:NO];
    [window close];
    [window autorelease];
    window = nil;
}
- (void)syncOutputs:(NSDictionary *)walls {
    if (window && ![walls objectForKey:[window output]]) [self close:@"dismiss"];
}
- (void)receive:(NSDictionary *)message {
    int next = number(message, @"serial");
    if (!number(message, @"present")) { [self close:@"dismiss"]; return; }
    if (window && serial == next) {
        [(CastCard *)[window contentView] update:message];
        return;
    }
    [self close:@"dismiss"];
    serial = next;
    NSString *output = [message objectForKey:@"output"];
    if (![[GSCurrentServer() desktopOutputs] containsObject:output]) return;
    CastCard *view = [[CastCard alloc] initWithCastOwner:self];
    [view update:message];
    window = [[LayerWindow alloc] initOn:output view:view role:@"lumenstep-menu"
        layer:Overlay anchors:AllEdges zone:-1 bottom:0];
    [window setKeyboardActive:YES];
    [window makeKeyWindow];
    [window setAcceptsMouseMovedEvents:YES];
    [window makeFirstResponder:view];
    [view release];
}
@end

// What is said about a device says what to do about it, so it wraps and is never cut short.
static CGFloat castWordsHeight(NSString *words, CGFloat width) {
    return ceil(NSHeight([words boundingRectWithSize:NSMakeSize(width, CGFLOAT_MAX)
        options:NSStringDrawingUsesLineFragmentOrigin
        attributes:shellFont(LMTypeCaptionSize, NO, [NSColor blackColor])]));
}
// What a cast in progress asks for on the other device, or why the last one failed.
static NSString *castWords(NSDictionary *cast) {
    NSString *error = [cast objectForKey:@"error"];
    id sess = [cast objectForKey:@"session"];
    if ([error length]) return error;
    return [sess isKindOfClass:[NSDictionary class]] ? ([sess objectForKey:@"hint"] ?: @"") : @"";
}
static NSString *castStopTitle(NSString *sessionState) { return [sessionState isEqual:@"casting"] ? @"Stop" : @"Cancel"; }
static void castDrawWords(NSString *words, CGFloat x, CGFloat y, CGFloat width, NSColor *ink) {
    if ([words length]) [words drawWithRect:NSMakeRect(x, y, width, castWordsHeight(words, width))
        options:NSStringDrawingUsesLineFragmentOrigin attributes:shellFont(LMTypeCaptionSize, NO, ink)];
}

@implementation CastCard
- (BOOL)isFlipped { return YES; }
- (BOOL)acceptsFirstResponder { return YES; }
- (NSString *)accessibilityLabel { return @"Cast"; }
- (id)initWithCastOwner:(CastControls *)controls {
    self = [super initWithFrame:NSMakeRect(0, 0, 2, 2)];
    owner = controls;
    hoveredStop = -1;
    return self;
}
- (void)dealloc {
    for (int i = 0; i < 12; i++) [rowIds[i] release];
    [state release];
    [super dealloc];
}
- (void)sendMsg:(NSDictionary *)extra {
    NSMutableDictionary *msg = [NSMutableDictionary dictionaryWithObjectsAndKeys:
        @"castingControls", @"kind",
        [NSNumber numberWithInt:number(state, @"serial")], @"serial", nil];
    [msg addEntriesFromDictionary:extra];
    sendEvent(msg);
}
- (int)totalStops {
    return 3 + (hasPicker ? 1 : 0) + 1 + (hasActiveSession ? (activeCanPause ? 2 : 1) : 0) + rowCount + 1;
}
- (void)place {
    for (int i = 0; i < 12; i++) { [rowIds[i] release]; rowIds[i] = nil; }
    rowCount = 0;
    CGFloat w = MIN(LMSizePopover, MAX(240, NSWidth([self bounds]) - 24));
    CGFloat anchor = [state objectForKey:@"x"] ? number(state, @"x") : (NSWidth([self bounds]) - w / 2 - 12);
    CGFloat x = MAX(12, MIN(NSWidth([self bounds]) - w - 12, round(anchor - w / 2)));
    BOOL reduced = LMReducedMotion() || number(state, @"reducedMotion");
    CGFloat slide = reduced ? 0.0 : (CGFloat)((1.0 - revealSpring.value) * -8.0);
    CGFloat y = LMSizePanel + 6 + slide;
    CGFloat left = x + 12, inner = w - 24, top = y + 12;

    top += 24 + 10; // Header
    CGFloat segW = floor((inner - 4) / 3.0);
    for (int i = 0; i < 3; i++) {
        segRects[i] = NSMakeRect(left + i * (segW + 2), top, segW, 30);
    }
    top += 30 + 10;

    NSString *mode = [state objectForKey:@"sourceMode"] ?: @"screen";
    NSArray *outputs = [state objectForKey:@"outputs"];
    hasPicker = [mode isEqual:@"window"] || ([mode isEqual:@"screen"] && [outputs count] > 1);
    pickerRect = hasPicker ? NSMakeRect(left, top, inner, 30) : NSZeroRect;
    if (hasPicker) top += 30 + 8;

    audioSwitchRect = NSMakeRect(left + inner - 38, top, 38, 24);
    top += 24 + 10 + 1 + 8;

    NSDictionary *sess = [state objectForKey:@"session"];
    NSString *sessState = [sess isKindOfClass:[NSDictionary class]] ? ([sess objectForKey:@"state"] ?: @"idle") : @"idle";
    hasActiveSession = [sessState isEqual:@"connecting"] || [sessState isEqual:@"pairing"] || [sessState isEqual:@"casting"];
    activeCanPause = hasActiveSession && [[sess objectForKey:@"sourceMode"] isEqual:@"media"];
    activePauseRect = NSZeroRect;
    activeStopRect = NSZeroRect;
    if (hasActiveSession) {
        if (activeCanPause) {
            activeStopRect = NSMakeRect(left + inner - 56, top + 8, 52, 28);
            activePauseRect = NSMakeRect(NSMinX(activeStopRect) - 58, top + 8, 52, 28);
        } else {
            activeStopRect = NSMakeRect(left + inner - 58, top + 8, 54, 28);
        }
        top += 48 + 8;
    }

    top += 18; // DEVICES heading
    NSArray *devs = [state objectForKey:@"devices"];
    for (NSDictionary *dev in devs) {
        if (rowCount >= 12) break;
        rowRects[rowCount] = NSMakeRect(left, top, inner, 44);
        btnRects[rowCount] = NSMakeRect(left + inner - 64, top + 8, 60, 28);
        rowIds[rowCount] = [[dev objectForKey:@"id"] copy];
        rowActive[rowCount] = number(dev, @"active") != 0;
        rowOnline[rowCount] = number(dev, @"online") != 0;
        rowCount++;
        top += 48;
    }
    if (!rowCount) top += 32;
    NSString *words = castWords(state);
    if ([words length]) top += castWordsHeight(words, inner) + LMSpace2;
    top += 1 + 8;
    footerRect = NSMakeRect(left, top, inner, 32);
    top += 32 + 12;
    card = NSMakeRect(x, y, w, top - y);
    int total = [self totalStops];
    if (focusedStop >= total) focusedStop = total - 1;
    if (focusedStop < 0) focusedStop = 0;
}
- (void)resizeSubviewsWithOldSize:(NSSize)size { [self place]; }
- (void)update:(NSDictionary *)message {
    [state release];
    state = [message retain];
    BOOL reduced = LMReducedMotion() || number(state, @"reducedMotion");
    double now = LMMotionNow();
    if (!revealReady) {
        LMSpringTargetSpatial(&revealSpring, 1.0, now, LMSpringSpatialFast, 0.004, reduced);
        if (!reduced) { revealSpring.value = 0.0; revealSpring.velocity = 0.0; }
        revealReady = YES;
    }
    double aDest = number(state, @"includeAudio") ? 1.0 : 0.0;
    if (!audioReady || audioSpring.destination != aDest || reduced) {
        LMSpringTargetSpatial(&audioSpring, aDest, now, LMSpringSpatialFast, 0.004, !audioReady || reduced);
        audioReady = YES;
    }
    [self place];
    [self setNeedsDisplay:YES];
}
- (void)activateStop:(int)stop {
    int cur = 0;
    if (stop < 3) {
        static NSString *const modes[] = { @"screen", @"window", @"audio" };
        [self sendMsg:[NSDictionary dictionaryWithObjectsAndKeys:@"setMode", @"action", modes[stop], @"mode", nil]];
        return;
    }
    cur = 3;
    if (hasPicker) {
        if (stop == cur) {
            NSString *mode = [state objectForKey:@"sourceMode"] ?: @"screen";
            [self sendMsg:[NSDictionary dictionaryWithObject:[mode isEqual:@"window"] ? @"pickWindow" : @"cycleOutput" forKey:@"action"]];
            return;
        }
        cur++;
    }
    if (stop == cur) {
        BOOL next = !number(state, @"includeAudio");
        [self sendMsg:[NSDictionary dictionaryWithObjectsAndKeys:
            @"toggleAudio", @"action", [NSNumber numberWithBool:next], @"enabled", nil]];
        return;
    }
    cur++;
    if (hasActiveSession) {
        if (activeCanPause) {
            if (stop == cur) { [self sendMsg:[NSDictionary dictionaryWithObject:@"mediaPlayPause" forKey:@"action"]]; return; }
            cur++;
        }
        if (stop == cur) { [self sendMsg:[NSDictionary dictionaryWithObject:@"stop" forKey:@"action"]]; return; }
        cur++;
    }
    if (stop < cur + rowCount) {
        int idx = stop - cur;
        if (rowActive[idx]) [self sendMsg:[NSDictionary dictionaryWithObject:@"stop" forKey:@"action"]];
        else if (rowOnline[idx] && rowIds[idx]) {
            [self sendMsg:[NSDictionary dictionaryWithObjectsAndKeys:@"cast", @"action", rowIds[idx], @"targetId", nil]];
        }
        return;
    }
    [owner close:@"openSettings"];
}
- (int)hitStop:(NSPoint)pt {
    int cur = 0;
    for (int i = 0; i < 3; i++) if (NSPointInRect(pt, segRects[i])) return i;
    cur = 3;
    if (hasPicker) { if (NSPointInRect(pt, pickerRect)) return cur; cur++; }
    if (NSPointInRect(pt, audioSwitchRect)) return cur;
    cur++;
    if (hasActiveSession) {
        if (activeCanPause) { if (NSPointInRect(pt, activePauseRect)) return cur; cur++; }
        if (NSPointInRect(pt, activeStopRect)) return cur;
        cur++;
    }
    for (int i = 0; i < rowCount; i++) {
        if (NSPointInRect(pt, btnRects[i]) || NSPointInRect(pt, rowRects[i])) return cur + i;
    }
    cur += rowCount;
    if (NSPointInRect(pt, footerRect)) return cur;
    return -1;
}
- (BOOL)consumeLayerEvent:(NSEvent *)event {
    NSEventType type = [event type];
    NSPoint pt = [self convertPoint:[event locationInWindow] fromView:nil];
    int total = [self totalStops];
    if (type == NSLeftMouseDown || type == NSRightMouseDown) {
        if (!NSPointInRect(pt, card)) { [owner close:@"dismiss"]; return YES; }
        if (type == NSRightMouseDown) return YES;
        int hit = [self hitStop:pt];
        if (hit >= 0) { focusedStop = hit; [self activateStop:hit]; }
        return YES;
    }
    if (type == NSMouseMoved) {
        int h = [self hitStop:pt];
        if (h != hoveredStop) { hoveredStop = h; [self setNeedsDisplay:YES]; }
        return YES;
    }
    if (type == NSKeyDown) {
        NSString *raw = [event charactersIgnoringModifiers];
        if (![raw length]) return NO;
        unichar key = [raw characterAtIndex:0];
        if (key == 27) { [owner close:@"dismiss"]; return YES; }
        if (key == NSDownArrowFunctionKey || key == '\t') {
            focusedStop = (focusedStop + 1) % total;
            [self setNeedsDisplay:YES]; return YES;
        }
        if (key == NSUpArrowFunctionKey || key == NSBackTabCharacter) {
            focusedStop = (focusedStop + total - 1) % total;
            [self setNeedsDisplay:YES]; return YES;
        }
        if ((key == '\r' || key == '\n' || key == ' ') && ![event isARepeat]) {
            [self activateStop:focusedStop]; return YES;
        }
    }
    return NO;
}
- (void)drawRect:(NSRect)dirty {
    if (!state) return;
    double now = LMMotionNow();
    BOOL reduced = LMReducedMotion() || number(state, @"reducedMotion");
    BOOL anim = NO;
    if (reduced) {
        revealSpring.value = 1.0; revealSpring.end = 0.0;
        audioSpring.value = number(state, @"includeAudio") ? 1.0 : 0.0; audioSpring.end = 0.0;
    } else {
        anim |= LMSpringAdvance(&revealSpring, now);
        anim |= LMSpringAdvance(&audioSpring, now);
    }
    if (anim) LMRequestFrame(self, &animRequested);
    [self place];

    double alpha = reduced ? 1.0 : lmClamp01(revealSpring.value);
    LMPalette pal = LMPaletteCurrent();
    NSBezierPath *body = [NSBezierPath bezierPathWithRoundedRect:card xRadius:14 yRadius:14];
    [NSGraphicsContext saveGraphicsState];
    NSShadow *shadow = [[[NSShadow alloc] init] autorelease];
    [shadow setShadowColor:[NSColor colorWithCalibratedWhite:0 alpha:(pal.dark ? 0.42 : 0.22) * alpha]];
    [shadow setShadowOffset:NSMakeSize(0, -12)];
    [shadow setShadowBlurRadius:32];
    [shadow set];
    [[LMColorSurfaceBg() colorWithAlphaComponent:alpha] setFill];
    [body fill];
    [NSGraphicsContext restoreGraphicsState];
    [[LMRawColor(pal.border) colorWithAlphaComponent:alpha] setStroke];
    [body setLineWidth:1.0];
    [body stroke];

    NSColor *ink = [LMRawColor(pal.ink) colorWithAlphaComponent:alpha];
    NSColor *muted = [LMRawColor(pal.muted) colorWithAlphaComponent:alpha];
    NSColor *accentText = [LMRawColor(pal.accentText) colorWithAlphaComponent:alpha];
    NSColor *hoverFill = [ink colorWithAlphaComponent:(pal.dark ? 0.09 : 0.06) * alpha];
    CGFloat left = NSMinX(card) + 12, inner = NSWidth(card) - 24, top = NSMinY(card) + 12;

    connDrawCastGlyph(left + 10, top + 12, 18.0, hasActiveSession ? accentText : ink);
    shellText(@"Cast", NSMakeRect(left + 26, top + 1, inner - 110, 22), shellFont(14, YES, ink));
    if (number(state, @"scanning")) {
        shellText(@"Searching…", NSMakeRect(left + inner - 80, top + 3, 80, 18), shellFont(11.5, NO, muted));
    }
    top += 34;

    NSString *mode = [state objectForKey:@"sourceMode"] ?: @"screen";
    NSString *segLabels[3] = { @"Screen", @"Window", @"Audio" };
    NSString *segModes[3] = { @"screen", @"window", @"audio" };
    NSRect track = NSMakeRect(left, top, inner, 30);
    [[LMRawColor(pal.segmentedBg) colorWithAlphaComponent:alpha] setFill];
    [[NSBezierPath bezierPathWithRoundedRect:track xRadius:8 yRadius:8] fill];
    for (int i = 0; i < 3; i++) {
        NSRect sr = segRects[i];
        BOOL sel = [mode isEqual:segModes[i]];
        if (sel) {
            [[LMRawColor(pal.segmentedSelectedBg) colorWithAlphaComponent:alpha] setFill];
            [[NSBezierPath bezierPathWithRoundedRect:NSInsetRect(sr, 2, 2) xRadius:6 yRadius:6] fill];
        } else if (hoveredStop == i) {
            [hoverFill setFill];
            [[NSBezierPath bezierPathWithRoundedRect:NSInsetRect(sr, 2, 2) xRadius:6 yRadius:6] fill];
        }
        if (focusedStop == i) {
            connDrawRoundedStroke(NSInsetRect(sr, 1, 1), 7, 2.0, [LMRawColor(pal.accentBorder) colorWithAlphaComponent:alpha]);
        }
        NSDictionary *sf = shellFont(12, sel, sel ? ink : muted);
        NSSize ss = [segLabels[i] sizeWithAttributes:sf];
        [segLabels[i] drawAtPoint:NSMakePoint(round(NSMidX(sr) - ss.width * 0.5), round(NSMidY(sr) - ss.height * 0.5)) withAttributes:sf];
    }
    top += 40;

    int stopIdx = 3;
    if (hasPicker) {
        NSBezierPath *pp = [NSBezierPath bezierPathWithRoundedRect:NSInsetRect(pickerRect, 0.5, 0.5) xRadius:8 yRadius:8];
        if (hoveredStop == stopIdx) { [hoverFill setFill]; [pp fill]; }
        [(focusedStop == stopIdx ? [LMRawColor(pal.accentBorder) colorWithAlphaComponent:alpha] : [LMRawColor(pal.border) colorWithAlphaComponent:alpha]) setStroke];
        [pp setLineWidth:(focusedStop == stopIdx) ? 2.0 : 1.0];
        [pp stroke];
        NSString *plbl = [mode isEqual:@"window"]
            ? ([[state objectForKey:@"windowLabel"] length] ? [state objectForKey:@"windowLabel"] : @"Choose Window…")
            : ([state objectForKey:@"selectedOutput"] ?: @"Display");
        shellText(plbl, NSMakeRect(NSMinX(pickerRect) + 10, NSMinY(pickerRect) + 5, NSWidth(pickerRect) - 20, 20), shellFont(12, NO, ink));
        top += 38;
        stopIdx++;
    }

    shellText(@"Computer audio", NSMakeRect(left, top + 2, inner - 48, 20), shellFont(12.5, NO, ink));
    connDrawSwitch(audioSwitchRect, audioSpring.value, YES, focusedStop == stopIdx, &pal, alpha);
    stopIdx++;
    top += 34;
    [[LMRawColor(pal.border) colorWithAlphaComponent:alpha] setFill];
    NSRectFill(NSMakeRect(left, top, inner, 1));
    top += 9;

    if (hasActiveSession) {
        NSDictionary *sess = [state objectForKey:@"session"];
        NSRect box = NSMakeRect(left, top, inner, 44);
        [[LMRawColor(pal.accentSoft) colorWithAlphaComponent:alpha] setFill];
        [[NSBezierPath bezierPathWithRoundedRect:box xRadius:10 yRadius:10] fill];
        NSString *tName = [sess objectForKey:@"targetName"] ?: @"TV";
        NSString *sState = [sess objectForKey:@"state"] ?: @"casting";
        NSString *sub = [sState isEqual:@"casting"]
            ? ([sess objectForKey:@"protocolLabel"] ?: @"Casting")
            : ([sess objectForKey:@"status"] ?: @"Connecting…");
        CGFloat textMax = (activeCanPause ? NSMinX(activePauseRect) : NSMinX(activeStopRect)) - left - 16;
        shellText(tName, NSMakeRect(left + 10, top + 5, MAX(40, textMax), 17), shellFont(12.5, YES, ink));
        shellText(sub, NSMakeRect(left + 10, top + 22, MAX(40, textMax), 15), shellFont(11, NO, accentText));

        if (activeCanPause) {
            NSBezierPath *pb = [NSBezierPath bezierPathWithRoundedRect:NSInsetRect(activePauseRect, 0.5, 0.5) xRadius:7 yRadius:7];
            [(focusedStop == stopIdx ? [LMRawColor(pal.accentBorder) colorWithAlphaComponent:alpha] : [LMRawColor(pal.border) colorWithAlphaComponent:alpha]) setStroke];
            [pb setLineWidth:(focusedStop == stopIdx) ? 2.0 : 1.0];
            [pb stroke];
            NSString *pTxt = number(sess, @"paused") ? @"Play" : @"Pause";
            NSDictionary *pf = shellFont(11, YES, ink);
            NSSize ps = [pTxt sizeWithAttributes:pf];
            [pTxt drawAtPoint:NSMakePoint(round(NSMidX(activePauseRect) - ps.width * 0.5), round(NSMidY(activePauseRect) - ps.height * 0.5)) withAttributes:pf];
            stopIdx++;
        }
        NSBezierPath *sb = [NSBezierPath bezierPathWithRoundedRect:NSInsetRect(activeStopRect, 0.5, 0.5) xRadius:7 yRadius:7];
        [[LMColorSurfaceBg() colorWithAlphaComponent:alpha] setFill];
        [sb fill];
        [(focusedStop == stopIdx ? [LMRawColor(pal.accentBorder) colorWithAlphaComponent:alpha] : [LMRawColor(pal.border) colorWithAlphaComponent:alpha]) setStroke];
        [sb setLineWidth:(focusedStop == stopIdx) ? 2.0 : 1.0];
        [sb stroke];
        NSDictionary *stf = shellFont(11, YES, ink);
        NSString *stopTitle = castStopTitle(sState);
        NSSize sts = [stopTitle sizeWithAttributes:stf];
        [stopTitle drawAtPoint:NSMakePoint(round(NSMidX(activeStopRect) - sts.width * 0.5), round(NSMidY(activeStopRect) - sts.height * 0.5)) withAttributes:stf];
        stopIdx++;
        top += 56;
    }

    shellText(@"DEVICES", NSMakeRect(left, top, inner, 16), shellFont(11, YES, muted));
    top += 18;
    NSArray *devs = [state objectForKey:@"devices"];
    if (rowCount) {
        for (int i = 0; i < rowCount; i++) {
            NSDictionary *d = [devs objectAtIndex:i];
            NSRect rr = rowRects[i];
            NSRect br = btnRects[i];
            BOOL isAct = rowActive[i];
            BOOL online = rowOnline[i];
            if (hoveredStop == stopIdx + i) {
                [hoverFill setFill];
                [[NSBezierPath bezierPathWithRoundedRect:rr xRadius:8 yRadius:8] fill];
            }
            NSString *cat = [d objectForKey:@"category"] ?: @"tv";
            connDrawBtCategory([cat isEqual:@"speaker"] ? @"speaker" : @"computer",
                               NSMinX(rr) + 12, NSMidY(rr), 15.0, isAct ? accentText : muted);
            CGFloat textW = MAX(40, NSMinX(br) - (NSMinX(rr) + 30) - 6);
            shellText([d objectForKey:@"name"] ?: @"TV", NSMakeRect(NSMinX(rr) + 30, NSMinY(rr) + 4, textW, 17), shellFont(12.5, YES, online ? ink : muted));
            NSString *proto = [d objectForKey:@"protocolLabel"] ?: @"Cast";
            NSString *sub = online ? proto : [NSString stringWithFormat:@"%@ · Offline", proto];
            shellText(sub, NSMakeRect(NSMinX(rr) + 30, NSMinY(rr) + 21, textW, 15), shellFont(11, NO, isAct ? accentText : muted));

            NSBezierPath *bp = [NSBezierPath bezierPathWithRoundedRect:NSInsetRect(br, 0.5, 0.5) xRadius:7 yRadius:7];
            if (!isAct && online) {
                [[LMRawColor(pal.accentFill) colorWithAlphaComponent:alpha] setFill];
                [bp fill];
            }
            [(focusedStop == stopIdx + i ? [LMRawColor(pal.accentBorder) colorWithAlphaComponent:alpha] :
              (!isAct && online ? [LMRawColor(pal.accentFill) colorWithAlphaComponent:alpha] : [LMRawColor(pal.border) colorWithAlphaComponent:alpha])) setStroke];
            [bp setLineWidth:(focusedStop == stopIdx + i) ? 2.0 : 1.0];
            [bp stroke];
            NSString *verb = isAct ? castStopTitle([[state objectForKey:@"session"] objectForKey:@"state"]) : @"Cast";
            NSColor *vc = (!isAct && online) ? [[NSColor whiteColor] colorWithAlphaComponent:alpha] : (online ? ink : muted);
            NSDictionary *vf = shellFont(11.5, YES, vc);
            NSSize vs = [verb sizeWithAttributes:vf];
            [verb drawAtPoint:NSMakePoint(round(NSMidX(br) - vs.width * 0.5), round(NSMidY(br) - vs.height * 0.5)) withAttributes:vf];
            top += 48;
        }
        stopIdx += rowCount;
    } else {
        NSString *empty = number(state, @"enabled")
            ? (number(state, @"scanning") ? @"Looking for TVs and speakers…" : @"No TVs or speakers found nearby.")
            : @"Casting is unavailable in Preview.";
        shellText(empty, NSMakeRect(left, top + 4, inner, 20), shellFont(12, NO, muted));
        top += 32;
    }

    castDrawWords(castWords(state), left, top, inner, [[state objectForKey:@"error"] length] ? [LMRawColor(pal.critical) colorWithAlphaComponent:alpha] : ink);
    [[LMRawColor(pal.border) colorWithAlphaComponent:alpha] setFill];
    NSRectFill(NSMakeRect(left, NSMinY(footerRect) - 9, inner, 1));

    NSBezierPath *fp = [NSBezierPath bezierPathWithRoundedRect:NSInsetRect(footerRect, 0.5, 0.5) xRadius:8 yRadius:8];
    if (hoveredStop == stopIdx) { [hoverFill setFill]; [fp fill]; }
    [(focusedStop == stopIdx ? [LMRawColor(pal.accentBorder) colorWithAlphaComponent:alpha] : [LMRawColor(pal.border) colorWithAlphaComponent:alpha]) setStroke];
    [fp setLineWidth:(focusedStop == stopIdx) ? 2.0 : 1.0];
    [fp stroke];
    NSString *footLbl = @"Casting Settings…";
    NSDictionary *ff = shellFont(13, YES, ink);
    NSSize fs = [footLbl sizeWithAttributes:ff];
    [footLbl drawAtPoint:NSMakePoint(round(NSMidX(footerRect) - fs.width * 0.5), round(NSMidY(footerRect) - fs.height * 0.5)) withAttributes:ff];
}
@end
