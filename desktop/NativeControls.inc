// SPDX-License-Identifier: GPL-2.0-or-later
// All views share the drag in compositor coordinates. Only one output holds
// the keyboard grab. A modeset invalidates the snapshot used for hit testing.
static NSRect pickRect(NSDictionary *rect) {
    return NSMakeRect(number(rect, @"x"), number(rect, @"y"),
                      number(rect, @"width"), number(rect, @"height"));
}
@interface CapturePicker : NSObject {
    NSDictionary *state;
    NSMutableDictionary *surfaces;
    NSPoint start, clickedPoint;
    NSRect selection;
    BOOL windowMode, colorMode, sampling, dragging, allowScroll, scrollMode, hasClickedPoint;
    int hover, pressedWindow;
}
- (void)show:(NSDictionary *)message;
- (void)hide;
- (void)cancel;
- (void)syncOutputs:(NSDictionary *)walls;
- (void)pointer:(NSPoint)point type:(NSEventType)type;
- (void)keyDown:(NSEvent *)event;
- (void)drawOn:(NSString *)output frame:(NSRect)frame;
@end

@interface CaptureShade : NSView {
    CapturePicker *picker;
    NSRect frame;
}
- (id)initWithPicker:(CapturePicker *)owner bounds:(NSRect)bounds;
@end

@implementation CaptureShade
- (id)initWithPicker:(CapturePicker *)owner bounds:(NSRect)bounds {
    self = [super initWithFrame:NSMakeRect(0,0,2,2)];
    picker = owner;
    frame = bounds;
    return self;
}
- (BOOL)isFlipped { return YES; }
- (void)pointer:(NSEvent *)event type:(NSEventType)type {
    NSPoint point = [self convertPoint:[event locationInWindow] fromView:nil];
    point.x += frame.origin.x;
    point.y += frame.origin.y;
    [picker pointer:point type:type];
}
- (void)mouseMoved:(NSEvent *)event { [self pointer:event type:NSMouseMoved]; }
- (void)mouseDown:(NSEvent *)event { [self pointer:event type:NSLeftMouseDown]; }
- (void)mouseDragged:(NSEvent *)event { [self pointer:event type:NSLeftMouseDragged]; }
- (void)mouseUp:(NSEvent *)event { [self pointer:event type:NSLeftMouseUp]; }
- (void)keyDown:(NSEvent *)event { [picker keyDown:event]; }
- (void)rightMouseDown:(NSEvent *)event { [picker cancel]; }
- (void)drawRect:(NSRect)dirty {
    [picker drawOn:[(LayerWindow *)[self window] output] frame:frame];
}
@end

static void pickLabel(NSString *text, NSPoint center, NSSize size) {
    NSDictionary *attrs = [NSDictionary dictionaryWithObjectsAndKeys:
        LMFont(13, YES), NSFontAttributeName, [NSColor whiteColor], NSForegroundColorAttributeName, nil];
    text = LMFit(text, size.width-48, attrs);
    CGFloat w = ceil([text sizeWithAttributes:attrs].width)+24;
    NSRect box = NSMakeRect(round(MAX(12,MIN(size.width-w-12,center.x-w/2))),
                           round(MAX(12,MIN(size.height-42,center.y-15))), w, 30);
    NSBezierPath *pill = [NSBezierPath bezierPathWithRoundedRect:box xRadius:15 yRadius:15];
    [[LMRawColor(0x121932) colorWithAlphaComponent:.91] setFill];
    [pill fill];
    [[[NSColor whiteColor] colorWithAlphaComponent:.25] setStroke];
    [pill stroke];
    centered(text, box, 13);
}

@implementation CapturePicker
- (void)hide {
    if (state) [[NSCursor arrowCursor] set];
    for (LayerWindow *window in [surfaces allValues]) {
        [window setKeyboardActive:NO];
        [window close];
    }
    [surfaces autorelease];
    surfaces = nil;
    [state release];
    state = nil;
}
- (void)finish:(BOOL)accept {
    if (!state) return;
    NSMutableDictionary *reply = [NSMutableDictionary dictionaryWithObjectsAndKeys:
        @"controlCapture", @"kind", [state objectForKey:@"serial"], @"serial", nil];
    if (accept && windowMode) {
        [reply setObject:[NSNumber numberWithInt:hover] forKey:@"index"];
        if (allowScroll)
            [reply setObject:[NSNumber numberWithBool:scrollMode] forKey:@"scroll"];
        if (hasClickedPoint)
            [reply setObject:[NSArray arrayWithObjects:
                [NSNumber numberWithInt:(int)llround(clickedPoint.x)],
                [NSNumber numberWithInt:(int)llround(clickedPoint.y)], nil]
                      forKey:@"point"];
    }
    if (accept && !windowMode)
        [reply setObject:[NSArray arrayWithObjects:
            [NSNumber numberWithInt:selection.origin.x], [NSNumber numberWithInt:selection.origin.y],
            [NSNumber numberWithInt:selection.size.width], [NSNumber numberWithInt:selection.size.height], nil]
                  forKey:@"region"];
    if (colorMode && accept) {
        // Keep a transparent input surface until the service reads the pixel.
        // Unmapping now would put the underlying client's cursor on the target.
        sampling = YES;
        [GSCurrentServer() hidecursor];
        for (LayerWindow *window in [surfaces allValues]) [[window contentView] setNeedsDisplay:YES];
    } else [self hide];
    sendEvent(reply);
}
- (void)cancel { [self finish:NO]; }
- (void)syncOutputs:(NSDictionary *)walls {
    // Changed connector sets invalidate the compositor coordinate snapshot.
    if (state && ![[NSSet setWithArray:[surfaces allKeys]] isEqualToSet:[NSSet setWithArray:[walls allKeys]]])
        [self cancel];
}
- (void)show:(NSDictionary *)message {
    [self hide];
    if ([[message objectForKey:@"mode"] isEqual:@"hide"]) return;
    state = [message retain];
    windowMode = [[message objectForKey:@"mode"] isEqual:@"window"];
    allowScroll = windowMode && number(message, @"allowScroll");
    scrollMode = allowScroll && number(message, @"scroll");
    hasClickedPoint = NO;
    sampling = NO;
    colorMode = [[message objectForKey:@"mode"] isEqual:@"color"];
    hover = -1;
    dragging = NO;
    selection = NSZeroRect;
    if (colorMode) {
        NSRect first = pickRect([[state objectForKey:@"outputs"] firstObject]);
        selection = NSMakeRect(floor(NSMidX(first)),floor(NSMidY(first)),1,1);
    }
    surfaces = [NSMutableDictionary new];
    NSArray *names = [GSCurrentServer() desktopOutputs];
    for (NSDictionary *output in [message objectForKey:@"outputs"]) {
        NSString *name = [output objectForKey:@"name"];
        if (![names containsObject:name]) { [self cancel]; return; }
        CaptureShade *view = [[CaptureShade alloc] initWithPicker:self bounds:pickRect(output)];
        LayerWindow *window = [[LayerWindow alloc] initOn:name view:view role:@"lumenstep-capture-overlay"
                                      layer:Overlay anchors:AllEdges zone:-1 bottom:0];
        [view release];
        if (!window) { [self cancel]; return; }
        [window setAcceptsMouseMovedEvents:YES];
        if (![surfaces count]) [window setKeyboardActive:YES];
        [surfaces setObject:window forKey:name];
        [window release];
    }
    if ([surfaces count] != [names count]) [self cancel];
}
- (void)keyDown:(NSEvent *)event {
    NSString *text = [event charactersIgnoringModifiers];
    if (![text length]) return;
    unichar key = [text characterAtIndex:0];
    if (key == 27) { [self cancel]; return; }
    if (!state || dragging || sampling) return;
    if (allowScroll && (key == 's' || key == 'S')) {
        scrollMode = !scrollMode;
        for (LayerWindow *window in [surfaces allValues]) [[window contentView] setNeedsDisplay:YES];
        return;
    }
    if (key == '\r' || key == '\n' || key == NSEnterCharacter) {
        hasClickedPoint = NO;
        if (!NSIsEmptyRect(selection)) [self finish:YES];
        return;
    }
    int dx = (key == NSRightArrowFunctionKey) - (key == NSLeftArrowFunctionKey);
    int dy = (key == NSDownArrowFunctionKey) - (key == NSUpArrowFunctionKey);
    if (!dx && !dy) return;
    if (windowMode) {
        NSArray *windows = [state objectForKey:@"windows"];
        int count = [windows count];
        if (!count) return;
        hover = hover < 0 ? 0 : (hover + count + dx + dy) % count;
        selection = pickRect([windows objectAtIndex:hover]);
    } else {
        NSArray *outputs = [state objectForKey:@"outputs"];
        NSRect rect = selection;
        if (NSIsEmptyRect(rect)) {
            rect = pickRect([outputs firstObject]);
            rect = NSInsetRect(rect,floor(NSWidth(rect)/4),floor(NSHeight(rect)/4));
            rect.size.width = floor(NSWidth(pickRect([outputs firstObject]))/2);
            rect.size.height = floor(NSHeight(pickRect([outputs firstObject]))/2);
        }
        int step = colorMode || ([event modifierFlags] & NSControlKeyMask) ? 1 : 8;
        if (!colorMode && ([event modifierFlags] & NSShiftKeyMask)) {
            rect.size.width = MAX(8,NSWidth(rect)+dx*step);
            rect.size.height = MAX(8,NSHeight(rect)+dy*step);
        } else rect = NSOffsetRect(rect,dx*step,dy*step);
        NSRect bounds = NSZeroRect;
        for (NSDictionary *info in outputs) {
            NSRect output = pickRect(info);
            if (NSIntersectsRect(rect,output)) bounds = NSUnionRect(bounds,output);
        }
        if (NSContainsRect(bounds,rect)) selection = rect;
    }
    for (LayerWindow *window in [surfaces allValues]) [[window contentView] setNeedsDisplay:YES];
}
- (void)pointer:(NSPoint)p type:(NSEventType)type {
    if (!state) return;
    if (colorMode) [GSCurrentServer() hidecursor];
    if (sampling) return;
    if (type == NSLeftMouseDown) {
        dragging = YES;
        start = p;
    }
    if (type == NSMouseMoved && !colorMode)
        [(windowMode ? [NSCursor pointingHandCursor] : [NSCursor crosshairCursor]) set];
    if (!dragging && !windowMode && !colorMode) return;
    NSRect old = selection;
    if (colorMode) {
        selection = NSMakeRect(floor(p.x),floor(p.y),1,1);
    } else if (windowMode) {
        hover = -1;
        selection = NSZeroRect;
        int index = 0;
        for (NSDictionary *window in [state objectForKey:@"windows"]) {
            NSRect rect = pickRect(window);
            if (NSMouseInRect(p, rect, YES)) {
                hover = index;
                selection = rect;
                break;
            }
            index++;
        }
    } else {
        selection = NSMakeRect(round(MIN(start.x,p.x)), round(MIN(start.y,p.y)),
                               fabs(round(start.x)-round(p.x)), fabs(round(start.y)-round(p.y)));
    }
    if (type == NSLeftMouseDown) pressedWindow = hover;
    if (type == NSLeftMouseUp && dragging) {
        dragging = NO;
        if (windowMode ? hover >= 0 && hover == pressedWindow : colorMode || MIN(NSWidth(selection),NSHeight(selection)) >= 8) {
            if (windowMode) {
                clickedPoint = p;
                hasClickedPoint = YES;
            }
            [self finish:YES];
            return;
        }
        if (!windowMode) selection = NSZeroRect;
    }
    if (!NSEqualRects(old, selection))
        for (LayerWindow *window in [surfaces allValues]) [[window contentView] setNeedsDisplay:YES];
}
- (void)drawOn:(NSString *)output frame:(NSRect)frame {
    if (colorMode) {
        NSRectFillUsingOperation(NSMakeRect(0,0,NSWidth(frame),NSHeight(frame)), NSCompositeClear);
        if (sampling) return;
        NSRect pixel = NSOffsetRect(selection, -frame.origin.x, -frame.origin.y);
        [[NSColor blackColor] setStroke];
        [NSBezierPath strokeRect:NSInsetRect(pixel,-6,-6)];
        [[NSColor whiteColor] setStroke];
        [NSBezierPath strokeRect:NSInsetRect(pixel,-5,-5)];
        pickLabel(@"Pick a color  ·  Arrows and Enter  ·  Esc to cancel",
                  NSMakePoint(NSWidth(frame)/2, NSMinY(pixel)<100 ? NSHeight(frame)-54 : 54), frame.size);
        return;
    }
    [[LMRawColor(0x0d1429) colorWithAlphaComponent:.44] setFill];
    NSRectFillUsingOperation(NSMakeRect(0,0,frame.size.width,frame.size.height), NSCompositeCopy);
    if (NSIntersectsRect(selection, frame)) {
        NSRect rect = NSOffsetRect(selection, -frame.origin.x, -frame.origin.y);
        NSRectFillUsingOperation(rect, NSCompositeClear);
        [LMColorAccent() setStroke];
        NSBezierPath *outline = [NSBezierPath bezierPathWithRect:NSInsetRect(rect, 1, 1)];
        [outline setLineWidth:2];
        [outline stroke];
        [[NSColor whiteColor] setStroke];
        [NSBezierPath strokeRect:NSInsetRect(rect, 3, 3)];
        if (!windowMode && MIN(rect.size.height,rect.size.width) >= 24) {
            [[NSColor whiteColor] setFill];
            for (int i=0; i<4; i++)
                [[NSBezierPath bezierPathWithOvalInRect:NSMakeRect(
                    (i%2 ? NSMinX(rect) : NSMaxX(rect))-4, (i<2 ? NSMinY(rect) : NSMaxY(rect))-4,8,8)] fill];
        }
        CGFloat largest = 0;
        NSString *owner = nil;
        for (NSDictionary *info in [state objectForKey:@"outputs"]) {
            NSSize overlap = NSIntersectionRect(selection,pickRect(info)).size;
            if (overlap.width*overlap.height > largest) {
                largest = overlap.width*overlap.height;
                owner = [info objectForKey:@"name"];
            }
        }
        if ([owner isEqual:output]) {
            NSString *text = [NSString stringWithFormat:@"%.0f × %.0f", rect.size.width, rect.size.height];
            if (windowMode && hover >= 0) {
                NSDictionary *item = [[state objectForKey:@"windows"] objectAtIndex:hover];
                text = [NSString stringWithFormat:@"%@  ·  %@", [item objectForKey:@"label"], text];
            }
            pickLabel(text, NSMakePoint(NSMidX(rect), MAX(92, NSMinY(rect)-22)), frame.size);
        }
    }
    NSString *hintText = !windowMode
        ? @"Drag or use arrows  ·  Shift to resize  ·  Enter to accept  ·  Esc to cancel"
        : (allowScroll && scrollMode)
        ? @"Scrolling screenshot: click the pane to scroll  ·  S for still  ·  Esc to cancel"
        : allowScroll
        ? @"Click a window or use arrows and Enter  ·  S for scrolling  ·  Esc to cancel"
        : @"Click a window or use arrows and Enter  ·  Esc to cancel";
    pickLabel(hintText, NSMakePoint(frame.size.width/2,54), frame.size);
}
@end

// One transient media card per seat. The panel itself never takes focus.
@interface NativeControls : NSObject {
    LayerWindow *popup;
    CapturePicker *capture;
    int serial;
}
- (void)receive:(NSDictionary *)message;
- (void)syncOutputs:(NSDictionary *)walls;
- (void)close:(NSString *)action;
@end

#import "../kit/LumenBar.inc"
#import "../kit/LumenTransport.inc"

static void mediaText(NSString *text, NSRect box, CGFloat size, BOOL bold, NSColor *color) {
    NSDictionary *attrs = [NSDictionary dictionaryWithObjectsAndKeys:LMFont(size,bold),
        NSFontAttributeName,color,NSForegroundColorAttributeName,nil];
    NSString *fit = LMFit(text, NSWidth(box), attrs);
    [fit drawAtPoint:NSMakePoint(NSMinX(box),round(NSMidY(box)-[fit sizeWithAttributes:attrs].height/2))
      withAttributes:attrs];
}

static void mediaStroke(NSPoint a, NSPoint b) {
    NSBezierPath *path = [NSBezierPath bezierPath];
    [path moveToPoint:a]; [path lineToPoint:b];
    [path setLineWidth:2]; [path setLineCapStyle:NSRoundLineCapStyle]; [path stroke];
}

static void mediaSymbol(int kind, NSPoint center, BOOL muted, CGFloat scale) {
    [NSGraphicsContext saveGraphicsState];
    NSAffineTransform *transform = [NSAffineTransform transform];
    [transform translateXBy:center.x yBy:center.y]; [transform scaleBy:scale]; [transform concat];
    NSBezierPath *path = [NSBezierPath bezierPath];
    if (kind == 0) {
        NSPoint points[] = {{-10,-4},{-6,-4},{0,-9},{0,9},{-6,4},{-10,4}};
        [path appendBezierPathWithPoints:points count:6]; [path closePath]; [path fill];
        if (!muted) {
            for (int r=5; r<=10; r+=5) {
                NSBezierPath *wave = [NSBezierPath bezierPath];
                [wave appendBezierPathWithArcWithCenter:NSZeroPoint radius:r startAngle:-45 endAngle:45];
                [wave setLineWidth:2]; [wave setLineCapStyle:NSRoundLineCapStyle]; [wave stroke];
            }
        } else {
            mediaStroke(NSMakePoint(4,-3),NSMakePoint(10,3));
            mediaStroke(NSMakePoint(4,3),NSMakePoint(10,-3));
        }
    } else if (kind == 1) {
        [[NSBezierPath bezierPathWithRoundedRect:NSMakeRect(-3,-10,6,13) xRadius:3 yRadius:3] fill];
        [path appendBezierPathWithArcWithCenter:NSMakePoint(0,-1) radius:7 startAngle:0 endAngle:180];
        [path setLineWidth:2]; [path stroke];
        mediaStroke(NSMakePoint(0,6),NSMakePoint(0,10));
        if (muted) mediaStroke(NSMakePoint(-9,9),NSMakePoint(9,-9));
    } else if (kind == 2) {
        [[NSBezierPath bezierPathWithRoundedRect:NSMakeRect(-10,-7,14,14) xRadius:3 yRadius:3] fill];
        NSPoint points[] = {{6,-3},{11,-6},{11,6},{6,3}};
        [path appendBezierPathWithPoints:points count:4]; [path closePath]; [path fill];
    } else if (kind == 4) {
        NSBezierPath *badge = [NSBezierPath bezierPathWithRoundedRect:NSMakeRect(-9.5,-6.5,19,13)
                                                              xRadius:3 yRadius:3];
        [badge setLineWidth:1.75];
        [badge stroke];
        for (int c = 0; c < 2; c++) {
            CGFloat cx = c == 0 ? -3.4 : 3.8;
            NSBezierPath *arc = [NSBezierPath bezierPath];
            [arc appendBezierPathWithArcWithCenter:NSMakePoint(cx, 0)
                                            radius:2.6 startAngle:45 endAngle:315 clockwise:NO];
            [arc setLineWidth:1.65];
            [arc setLineCapStyle:NSRoundLineCapStyle];
            [arc stroke];
        }
    } else {
        for (int i=-1; i<=1; i++) {
            mediaStroke(NSMakePoint(-8,i*6),NSMakePoint(8,i*6));
            [[NSBezierPath bezierPathWithOvalInRect:NSMakeRect(i ? -6 : 1,i*6-2.5,5,5)] fill];
        }
    }
    [NSGraphicsContext restoreGraphicsState];
}

// The layer owns the pointer grab, but the actual controls remain present
// for AppKit focus and the AT-SPI bridge, with the same frames and actions.
enum {
    kMediaRowOutputMute = 0,
    kMediaRowOutputLevel = 1,
    kMediaRowOutputRoute = 2,
    kMediaRowInputMute = 3,
    kMediaRowInputLevel = 4,
    kMediaRowInputRoute = 5,
    kMediaRowWebcamRoute = 6,
    kMediaRowSettings = 7,
    kMediaRowInputTest = 8,
    kMediaRowNowPlaying = 9,
    kMediaRowOutputTest = 10,
    kMediaRowInputAutoLevel = 11,
    kMediaRowCaptions = 12,
    kMediaRowCount = 13,
    kMediaOptionTagBase = 100
};

@interface MediaButton : NSButton {
@public
    BOOL over, held;
    LMControlMotion motion;
}
- (BOOL)isDeviceOption;
- (CGFloat)controlRadius;
- (CGFloat)iconCompressionScale;
@end
@implementation MediaButton
- (BOOL)isFlipped { return YES; }
- (BOOL)isDeviceOption { return NO; }
- (BOOL)acceptsFirstResponder { return [self isEnabled]; }
- (BOOL)becomeFirstResponder { [self setNeedsDisplay:YES]; return YES; }
- (BOOL)resignFirstResponder { [self setNeedsDisplay:YES]; return YES; }
- (BOOL)accessibilityPerformPress {
    if (![self isEnabled]) return NO;
    LMControlActivate(&motion, self);
    return [self sendAction:[self action] to:[self target]];
}
- (CGFloat)controlRadius {
    return LMInterpolateRadius(LMRadiusControl, LMRadiusControlPressed,
                               MIN(1.25, MAX(0.0, motion.press.value)));
}
- (CGFloat)iconCompressionScale {
    CGFloat press = LMReducedMotion() ? 0.0 : MAX(0.0, motion.press.value);
    return 1.0 - LMSpringCompression * press;
}
- (void)drawRect:(NSRect)dirty {
    NSRect b = [self bounds];
    BOOL enabled = [self isEnabled];
    BOOL option = [self isDeviceOption];
    LMPalette p = LMPaletteCurrent();
    LMControlUpdate(&motion,self,enabled,over,held,[self state]==NSOnState);
    NSInteger tag = [self tag];
    CGFloat press = MAX(0.0, motion.press.value);
    CGFloat scale = [self iconCompressionScale];
    BOOL focused = [[self window] firstResponder] == self;
    if (!option && (tag == kMediaRowNowPlaying || tag == kMediaRowSettings)) {
        NSRect pill = NSInsetRect(b, 1, 2);
        CGFloat pillR = LMInterpolateRadius(NSHeight(pill) * 0.5, LMRadiusControl, MIN(1.25, press));
        NSBezierPath *pillPath = [NSBezierPath bezierPathWithRoundedRect:pill xRadius:pillR yRadius:pillR];
        BOOL tonal = (tag == kMediaRowNowPlaying);
        [(enabled ? (tonal ? LMColorAccentSoft() : LMRawColor(p.controlBg))
                  : LMRawColor(p.disabledButtonBg)) setFill];
        [pillPath fill];
        if (motion.wash.value > 0.0) {
            [[LMRawColor(p.ink) colorWithAlphaComponent:motion.wash.value] setFill];
            [pillPath fill];
        }
        [LMRawColor(!enabled ? p.disabledButtonBorder : (tonal ? p.accentBorder : p.outline)) setStroke];
        [pillPath setLineWidth:LMStrokeRule];
        [pillPath stroke];
        if (focused) {
            NSBezierPath *ring = [NSBezierPath bezierPathWithRoundedRect:NSInsetRect(b, 1, 1)
                                                                 xRadius:pillR yRadius:pillR];
            [LMColorAccentText() setStroke];
            [ring setLineWidth:LMStrokeFocus];
            [ring stroke];
        }
        NSColor *fg = !enabled ? LMRawColor(p.disabledText) : (tonal ? LMColorAccentText() : LMColorInk());
        NSDictionary *attrs = [NSDictionary dictionaryWithObjectsAndKeys:
            LMFont(LMTypeActionSize, YES), NSFontAttributeName, fg, NSForegroundColorAttributeName, nil];
        CGFloat iconSide = 18.0;
        CGFloat gap = LMSpace2;
        NSString *fit = LMFit([self title] ?: @"", MAX(0.0, NSWidth(pill) - iconSide - gap - LMSpace3), attrs);
        NSSize textSize = [fit sizeWithAttributes:attrs];
        CGFloat totalW = iconSide + gap + textSize.width;
        CGFloat startX = round(NSMidX(pill) - totalW * 0.5);
        if (tonal) {
            CGFloat side = iconSide * scale;
            NSRect iconBox = NSMakeRect(startX + (iconSide - side) * 0.5,
                                        NSMidY(pill) - side * 0.5, side, side);
            LMDrawIcon(LMIconAudio, iconBox, fg, LMViewIsRTL(self));
        } else {
            [fg set];
            mediaSymbol(3, NSMakePoint(startX + iconSide * 0.5, NSMidY(pill)), NO, 0.85 * scale);
        }
        [fit drawAtPoint:NSMakePoint(startX + iconSide + gap, round(NSMidY(pill) - textSize.height * 0.5))
          withAttributes:attrs];
        return;
    }
    if (!option && tag == kMediaRowCaptions) {
        BOOL active = [self state] == NSOnState;
        NSRect rowBox = NSInsetRect(b, 1, 2);
        CGFloat rowR = LMInterpolateRadius(LMRadiusControl, LMRadiusControlPressed, MIN(1.25, press));
        NSBezierPath *rowPath = [NSBezierPath bezierPathWithRoundedRect:rowBox xRadius:rowR yRadius:rowR];
        [(enabled ? (active ? LMColorAccentSoft() : LMRawColor(p.controlBg))
                  : LMRawColor(p.disabledButtonBg)) setFill];
        [rowPath fill];
        if (motion.wash.value > 0.0) {
            [[LMRawColor(p.ink) colorWithAlphaComponent:motion.wash.value] setFill];
            [rowPath fill];
        }
        [LMRawColor(!enabled ? p.disabledButtonBorder : (active ? p.accentBorder : p.outline)) setStroke];
        [rowPath setLineWidth:LMStrokeRule];
        [rowPath stroke];
        if (focused) {
            NSBezierPath *ring = [NSBezierPath bezierPathWithRoundedRect:NSInsetRect(b, 1, 1)
                                                                 xRadius:rowR yRadius:rowR];
            [LMColorAccentText() setStroke];
            [ring setLineWidth:LMStrokeFocus];
            [ring stroke];
        }
        NSColor *fg = !enabled ? LMRawColor(p.disabledText) : (active ? LMColorAccentText() : LMColorInk());
        NSColor *subFg = !enabled ? LMRawColor(p.disabledText) : (active ? LMColorAccentText() : LMColorMuted());
        [fg set];
        mediaSymbol(4, NSMakePoint(NSMinX(rowBox) + 18.0, NSMidY(rowBox)), NO, 0.86 * scale);
        NSString *sub = [self alternateTitle] ?: (active ? @"On" : @"Off");
        NSDictionary *subAttrs = [NSDictionary dictionaryWithObjectsAndKeys:
            LMFont(LMTypeCaptionSize, active), NSFontAttributeName, subFg, NSForegroundColorAttributeName, nil];
        NSSize subSz = [sub sizeWithAttributes:subAttrs];
        CGFloat subX = NSMaxX(rowBox) - LMSpace3 - ceil(subSz.width);
        [sub drawAtPoint:NSMakePoint(subX, round(NSMidY(rowBox) - subSz.height * 0.5))
          withAttributes:subAttrs];
        CGFloat titleX = NSMinX(rowBox) + 34.0;
        CGFloat titleW = MAX(40.0, subX - titleX - LMSpace2);
        mediaText([self title] ?: @"Live Captions", NSMakeRect(titleX, NSMinY(rowBox), titleW, NSHeight(rowBox)),
                  LMTypeActionSize, YES, fg);
        return;
    }
    CGFloat radius = [self controlRadius];
    NSBezierPath *body = [NSBezierPath bezierPathWithRoundedRect:NSInsetRect(b,1,1)
        xRadius:radius yRadius:radius];
    if (!option && (tag == kMediaRowInputTest || tag == kMediaRowOutputTest || tag == kMediaRowInputAutoLevel)) {
        [(enabled ? LMColorAccentSoft() : LMRawColor(p.disabledButtonBg)) setFill];
        [body fill];
        if (motion.wash.value > 0.0) {
            [[LMRawColor(p.ink) colorWithAlphaComponent:motion.wash.value] setFill];
            [body fill];
        }
        [LMRawColor(enabled ? p.accentBorder : p.disabledButtonBorder) setStroke];
        [body setLineWidth:LMStrokeRule];
        [body stroke];
        if (focused) {
            [LMColorAccentText() setStroke];
            [body setLineWidth:LMStrokeFocus];
            [body stroke];
        }
        mediaText([self title], NSInsetRect(b,LMSpace3,0), LMTypeActionSize,YES,
                  enabled ? LMColorAccentText() : LMColorMuted());
        return;
    }
    if (motion.wash.value) {
        [[LMColorAccentText() colorWithAlphaComponent:motion.wash.value] set]; [body fill];
    }
    if (focused) {
        [LMColorAccentText() set]; [body setLineWidth:LMStrokeFocus]; [body stroke];
    }
    if (!option && (tag == kMediaRowOutputMute || tag == kMediaRowInputMute)) {
        BOOL muted = [self state] == NSOnState;
        NSColor *ink = !enabled ? LMColorMuted() : muted ? LMRawColor(p.critical) : LMColorAccentText();
        NSRect chip = NSInsetRect(b, 4, 4);
        CGFloat chipR = LMInterpolateRadius(NSWidth(chip) * 0.5, LMRadiusControlSelected, MIN(1.25, press));
        [[ink colorWithAlphaComponent:LMOpacityPressed] set];
        [[NSBezierPath bezierPathWithRoundedRect:chip xRadius:chipR yRadius:chipR] fill];
        [ink set];
        mediaSymbol((int)tag/3,NSMakePoint(NSMidX(b),NSMidY(b)),muted,scale);
    }
}
@end

@interface MediaRoute : MediaButton
@end
@implementation MediaRoute
- (BOOL)accessibilityExpanded { return [self state] == NSOnState; }
- (NSString *)accessibilityLabel {
    return [NSString stringWithFormat:@"%@, %@",[self toolTip],[self title]];
}
- (void)drawRect:(NSRect)dirty {
    // Route headings own the disclosure, separate from the adjacent mute.
    NSRect b = [self bounds];
    [super drawRect:dirty];
    CGFloat scale = [self iconCompressionScale];
    CGFloat x = LMSpace2;
    if ([self tag] == 6) {
        [LMColorMuted() set]; mediaSymbol(2,NSMakePoint(LMSpace6,NSMidY(b)),NO,scale);
        x += LMSizeHeader+LMSpace2;
    }
    CGFloat w = NSWidth(b)-x-LMSpace7;
    mediaText([self toolTip],NSMakeRect(x,4,w,LMTypeCaptionHeight),LMTypeCaptionSize,NO,LMColorMuted());
    mediaText([self title],NSMakeRect(x,20,w,LMTypeBodyHeight),LMTypeBodySize,YES,
              [self isEnabled] ? LMColorInk() : LMColorMuted());
    if ([self isEnabled]) {
        [LMColorAccentText() set];
        CGFloat cx = NSWidth(b) - 16.0, y = NSMidY(b);
        CGFloat d = (3.0 - 6.0 * motion.thumb.value) * scale;
        CGFloat hw = 6.0 * scale;
        mediaStroke(NSMakePoint(cx - hw, y - d), NSMakePoint(cx, y + d));
        mediaStroke(NSMakePoint(cx, y + d), NSMakePoint(cx + hw, y - d));
    }
}
@end

@interface MediaOption : MediaButton {
@public
    NSString *device;
    int optionIndex;
    BOOL separatorAbove;
}
@end
@implementation MediaOption
- (void)dealloc { [device release]; [super dealloc]; }
- (BOOL)isDeviceOption { return YES; }
- (BOOL)accessibilitySelected { return [self state] == NSOnState; }
- (NSString *)accessibilityLabel {
    NSString *t = [self title] ?: @"";
    return [self isEnabled] ? t : [NSString stringWithFormat:@"%@, Unplugged", t];
}
- (void)drawRect:(NSRect)dirty {
    NSRect b = [self bounds];
    BOOL enabled = [self isEnabled];
    BOOL chosen = [self accessibilitySelected];
    LMPalette p = LMPaletteCurrent();
    LMControlUpdate(&motion,self,enabled,over,held,[self state]==NSOnState);
    if (separatorAbove) {
        [[LMColorBorder() colorWithAlphaComponent:0.75] setFill];
        NSRectFill(NSMakeRect(LMSpace3, 0, MAX(0.0, NSWidth(b) - 2 * LMSpace3), LMStrokeRule));
    }
    if (chosen) {
        CGFloat radius = [self controlRadius];
        CGFloat scale = [self iconCompressionScale];
        [LMColorAccentSoft() set];
        [[NSBezierPath bezierPathWithRoundedRect:NSInsetRect(b,1,1)
            xRadius:radius yRadius:radius] fill];
        [NSGraphicsContext saveGraphicsState];
        NSAffineTransform *tx = [NSAffineTransform transform];
        [tx translateXBy:18.0 yBy:17.5];
        [tx scaleBy:scale];
        [tx translateXBy:-18.0 yBy:-17.5];
        [tx concat];
        [LMColorAccentText() set];
        mediaStroke(NSMakePoint(12,18),NSMakePoint(16,22));
        mediaStroke(NSMakePoint(16,22),NSMakePoint(24,13));
        [NSGraphicsContext restoreGraphicsState];
    }
    [super drawRect:dirty];
    CGFloat trailingReserve = LMSpace9;
    if (!enabled) {
        NSString *badge = @"Unplugged";
        NSColor *badgeFg = LMRawColor(p.disabledText);
        NSDictionary *badgeAttrs = [NSDictionary dictionaryWithObjectsAndKeys:
            LMFont(10.5, YES), NSFontAttributeName,
            badgeFg, NSForegroundColorAttributeName, nil];
        NSSize bs = [badge sizeWithAttributes:badgeAttrs];
        CGFloat pillW = ceil(bs.width) + 14.0;
        CGFloat pillH = 19.0;
        NSRect pillRect = NSMakeRect(NSWidth(b) - LMSpace2 - pillW,
                                     round(NSMidY(b) - pillH * 0.5),
                                     pillW, pillH);
        NSBezierPath *pill = [NSBezierPath bezierPathWithRoundedRect:pillRect
                                                             xRadius:pillH * 0.5
                                                             yRadius:pillH * 0.5];
        [[LMRawColor(p.ink) colorWithAlphaComponent:0.045] setFill];
        [pill fill];
        [[LMRawColor(p.outline) colorWithAlphaComponent:0.42] setStroke];
        [pill setLineWidth:LMStrokeRule];
        [pill stroke];
        [badge drawAtPoint:NSMakePoint(round(NSMidX(pillRect) - bs.width * 0.5),
                                       round(NSMidY(pillRect) - bs.height * 0.5))
            withAttributes:badgeAttrs];
        trailingReserve = LMSpace8 + pillW + LMSpace4;
    }
    NSColor *ink = !enabled ? LMRawColor(p.disabledText) : chosen ? LMColorAccentText() : LMColorInk();
    mediaText([self title],NSMakeRect(LMSpace8,0,MAX(0.0,NSWidth(b)-trailingReserve),NSHeight(b)),
              LMTypeLabelSize,chosen,ink);
}
@end

@interface MediaList : NSView
{ int section; }
- (void)setTag:(int)value;
@end
@implementation MediaList
- (void)setTag:(int)value { section = value; }
- (NSInteger)tag { return section; }
- (BOOL)isFlipped { return YES; }
@end

@interface MediaCard : NSView {
    NativeControls *owner;
    NSArray *sections;
    int serial, anchor, picker, first;
    NSControl *rows[kMediaRowCount];
    LMPeakMeter *meter;
    MediaList *list;
    MediaButton *hover, *pressed;
    LMLevelSlider *drag;
    LMSpring reveal[3];
    NSTimer *frame;
    NSRect card;
    CGFloat lines[4], baseHeight;
}
- (void)update:(NSDictionary *)message;
- (id)initWithOwner:(NativeControls *)controller;
@end

@implementation NativeControls
- (void)close:(NSString *)action {
    if (!popup) return;
    sendEvent([NSDictionary dictionaryWithObjectsAndKeys:
        @"mediaControls", @"kind", action, @"action", [NSNumber numberWithInt:serial], @"serial", nil]);
    [popup setKeyboardActive:NO];
    [popup close];
    [popup autorelease];
    popup = nil;
}
- (void)syncOutputs:(NSDictionary *)walls {
    [capture syncOutputs:walls];
    if (popup && ![walls objectForKey:[popup output]]) [self close:@"dismiss"];
}
- (void)receive:(NSDictionary *)message {
    if ([[message objectForKey:@"kind"] isEqual:@"controlCapture"]) {
        [self close:@"dismiss"];
        if (!capture) capture = [CapturePicker new];
        [capture show:message];
        return;
    }
    int next = number(message, @"serial");
    if (next == serial) {
        [(MediaCard *)[popup contentView] update:message];
        return;
    }
    [self close:@"dismiss"];
    serial = next;
    NSString *name = [message objectForKey:@"output"];
    if (![[GSCurrentServer() desktopOutputs] containsObject:name]) return;
    MediaCard *view = [[MediaCard alloc] initWithOwner:self];
    [view update:message];
    popup = [[LayerWindow alloc] initOn:name view:view role:@"lumenstep-menu"
        layer:Overlay anchors:AllEdges zone:-1 bottom:0];
    [popup setTitle:@"Media Controls"];
    [popup setAcceptsMouseMovedEvents:YES];
    [popup setKeyboardActive:YES];
    [popup makeFirstResponder:view];
    [view release];
}
@end

@implementation MediaCard
- (BOOL)acceptsFirstResponder { return YES; }
- (id)initWithOwner:(NativeControls *)controller {
    self = [super initWithFrame:NSMakeRect(0,0,2,2)];
    owner = controller;
    picker = -1;
    for (int i=0; i<kMediaRowCount; i++) {
        Class cls = i==kMediaRowOutputLevel || i==kMediaRowInputLevel ? [LMLevelSlider class] :
            i==kMediaRowOutputRoute || i==kMediaRowInputRoute || i==kMediaRowWebcamRoute ? [MediaRoute class] : [MediaButton class];
        NSControl *row = [[cls alloc] initWithFrame:NSMakeRect(0,0,LMSizePopover,LMSizeRow)];
        [row setTarget:self]; [row setAction:@selector(activate:)]; [row setTag:i];
        [self addSubview:row]; rows[i] = row; [row release];
    }
    [(LMLevelSlider *)rows[kMediaRowInputLevel] setMaximumLevel:150];
    [(NSButton *)rows[kMediaRowNowPlaying] setTitle:@"Now Playing"];
    [(NSButton *)rows[kMediaRowSettings] setTitle:@"Settings…"];
    [(NSButton *)rows[kMediaRowInputAutoLevel] setTitle:@"Auto-level"];
    [(NSButton *)rows[kMediaRowCaptions] setTitle:@"Live Captions"];
    [(NSButton *)rows[kMediaRowCaptions] setAlternateTitle:@"Off · Super+Shift+C"];
    [rows[kMediaRowOutputTest] setHidden:YES];
    [rows[kMediaRowInputTest] setHidden:YES];
    [rows[kMediaRowInputAutoLevel] setHidden:YES];
    meter = [[LMPeakMeter alloc] initWithFrame:NSZeroRect];
    [meter setToolTip:@"Microphone signal"];
    [meter setHidden:YES];
    [self addSubview:meter]; [meter release];
    list = [[MediaList alloc] initWithFrame:NSZeroRect];
    [self addSubview:list]; [list release];
    return self;
}
- (BOOL)isFlipped { return YES; }
- (BOOL)acceptsFirstMouse:(NSEvent *)event { return YES; }
- (NSDictionary *)section:(int)i { return [sections objectAtIndex:i]; }
- (NSArray *)devices { return [[self section:picker] objectForKey:@"devices"]; }
- (int)capacity {
    CGFloat space = NSHeight([self bounds])-LMSizePanel-2*LMSpace2-baseHeight;
    return MAX(1,MIN(7,(int)(space/LMSizeRow)));
}
- (void)arrange {
    CGFloat width = MIN(LMSizeToast,NSWidth([self bounds])-LMSpace4);
    if (width < 1) return;
    CGFloat left = round(MAX(LMSpace2,MIN(anchor-width/2,NSWidth([self bounds])-width-LMSpace2)));
    BOOL compact = NSHeight([self bounds]) < LMSizeSheet+4*LMSizeRow;
    CGFloat gap = compact ? LMSpace1 : LMSpace2;
    CGFloat x = left+LMSpace3, y = LMSizePanel+LMSpace2+(compact ? LMSpace1 : LMSpace3), w = width-2*LMSpace3;
    CGFloat expansion = 0;
    BOOL moving = NO;
    for (int i=0; i<3; i++) {
        if (i < 2) {
            [rows[3*i] setFrame:NSMakeRect(x,y,LMSizeHeader,LMSizeHeader)];
            [rows[3*i+2] setFrame:NSMakeRect(x+LMSizeHeader+LMSpace2,y,w-LMSizeHeader-LMSpace2,LMSizeHeader)];
            y += LMSizeHeader+(compact ? 0 : LMSpace1);
            CGFloat railHeight = compact ? LMSizeTarget : LMSizeRow;
            [rows[3*i+1] setFrame:NSMakeRect(x,y,w,railHeight)];
            y += railHeight;
            if (i == 0 && ![rows[kMediaRowOutputTest] isHidden]) {
                [rows[kMediaRowOutputTest] setFrame:NSMakeRect(x,y,w,LMSizeTarget)];
                y += LMSizeTarget;
            } else if (i == 1 && ![rows[kMediaRowInputTest] isHidden]) {
                if (![meter isHidden]) {
                    NSString *stopTitle = [rows[kMediaRowInputTest] title] ?: @"";
                    NSDictionary *stopAttrs = [NSDictionary dictionaryWithObject:LMFont(LMTypeActionSize, YES)
                                                                          forKey:NSFontAttributeName];
                    CGFloat neededWidth = ceil([stopTitle sizeWithAttributes:stopAttrs].width) + 2*LMSpace3 + LMSpace1;
                    CGFloat testWidth = MIN(floor(w * 0.52), MAX(LMSizeHeader*2+LMSpace5, neededWidth));
                    [rows[kMediaRowInputTest] setFrame:NSMakeRect(x,y,testWidth,LMSizeTarget)];
                    [meter setFrame:NSMakeRect(x+testWidth+LMSpace2,y,w-testWidth-LMSpace4,LMSizeTarget)];
                } else if (![rows[kMediaRowInputAutoLevel] isHidden]) {
                    CGFloat leftW = floor((w - LMSpace2) * 0.56);
                    [rows[kMediaRowInputTest] setFrame:NSMakeRect(x,y,leftW,LMSizeTarget)];
                    [rows[kMediaRowInputAutoLevel] setFrame:NSMakeRect(x+leftW+LMSpace2,y,w-leftW-LMSpace2,LMSizeTarget)];
                } else {
                    [rows[kMediaRowInputTest] setFrame:NSMakeRect(x,y,w,LMSizeTarget)];
                }
                y += LMSizeTarget;
            }
        } else {
            [rows[6] setFrame:NSMakeRect(x,y,w,LMSizeHeader)];
            y += LMSizeHeader;
        }
        moving |= LMSpringAdvance(&reveal[i], LMMotionNow());
        CGFloat h = MAX(0.0, round(reveal[i].value));
        if (i == picker || (picker < 0 && [list tag] == i)) {
            [list setFrame:NSMakeRect(x,y,w,h)];
            BOOL overflow = [[list subviews] count]>[self capacity];
            int index = 0;
            for (MediaOption *option in [list subviews]) {
                int offset = index++ - first;
                [option setFrame:NSMakeRect(0,offset*LMSizeRow,w-(overflow ? LMSpace2 : 0),LMSizeRow)];
                [option setHidden:offset<0 || offset*LMSizeRow>=h];
            }
        }
        expansion += h;
        y += h+gap;
        lines[i] = y;
        y += gap;
    }
    [rows[kMediaRowCaptions] setFrame:NSMakeRect(x,y,w,LMSizeRow)];
    y += LMSizeRow+gap;
    lines[3] = y;
    y += gap;
    CGFloat footW = floor((w - LMSpace2) / 2.0);
    [rows[9] setFrame:NSMakeRect(x,y,footW,LMSizeRow)];
    [rows[7] setFrame:NSMakeRect(x+w-footW,y,footW,LMSizeRow)];
    NSRect oldCard = card;
    CGFloat top = LMSizePanel+LMSpace2;
    card = NSMakeRect(left,top,width,y+LMSizeRow+gap-top);
    baseHeight = NSHeight(card)-expansion;
    [self setNeedsDisplayInRect:NSInsetRect(NSUnionRect(oldCard,card),-LMSpace6,-LMSpace6)];
    if (moving && !frame)
        frame = [NSTimer scheduledTimerWithTimeInterval:1./60 target:self selector:@selector(advance:)
                                               userInfo:nil repeats:NO];
}
- (void)advance:(NSTimer *)timer { frame = nil; if ([[self window] isVisible]) [self arrange]; }
- (void)resizeSubviewsWithOldSize:(NSSize)old {
    [self arrange];
    if (picker>=0) {
        int limit = [self capacity];
        first = MIN(first,MAX(0,(int)[[self devices] count]-limit));
        LMSpringTargetSpatial(&reveal[picker],MIN(limit,(int)[[self devices] count])*LMSizeRow,
                              LMMotionNow(),LMSpringSpatialDefault,0.25,YES);
        [self arrange];
    }
}
- (void)drawRect:(NSRect)rect {
    NSRectFillUsingOperation(rect, NSCompositeClear);
    if (NSIsEmptyRect(card)) return;
    NSBezierPath *body = [NSBezierPath bezierPathWithRoundedRect:card xRadius:LMRadiusOverlay yRadius:LMRadiusOverlay];
    [NSGraphicsContext saveGraphicsState];
    NSShadow *shadow = [[[NSShadow alloc] init] autorelease];
    [shadow setShadowColor:[NSColor colorWithCalibratedWhite:0 alpha:.22]];
    [shadow setShadowOffset:NSMakeSize(0,-3)]; [shadow setShadowBlurRadius:LMSpace3]; [shadow set];
    [LMColorSurfaceBg() set]; [body fill];
    [NSGraphicsContext restoreGraphicsState];
    if (picker >= 0 && [[self devices] count]>[self capacity]) {
        NSRect box = [list frame];
        CGFloat unit = NSHeight(box)/[[self devices] count];
        [LMColorMuted() set];
        NSRectFill(NSMakeRect(NSMaxX(box)-LMSpace1,NSMinY(box)+unit*first,3,unit*[self capacity]));
    }
    [LMColorBorder() set]; [body stroke];
    for (int i=0; i<4; i++)
        NSRectFill(NSMakeRect(NSMinX(card)+LMSpace4,lines[i],NSWidth(card)-2*LMSpace4,LMStrokeRule));
}
- (void)send:(NSString *)action section:(int)i device:(NSString *)device value:(NSNumber *)value {
    sendEvent([NSDictionary dictionaryWithObjectsAndKeys:
        @"mediaControls", @"kind", action, @"action", [NSNumber numberWithInt:serial], @"serial",
        [[self section:i] objectForKey:@"key"], @"key", device, @"device", value, @"value", nil]);
}
- (void)clearPointer {
    if (pressed) { pressed->held = NO; [pressed setNeedsDisplay:YES]; pressed = nil; }
    if (hover) { hover->over = NO; [hover setNeedsDisplay:YES]; hover = nil; }
}
- (void)showPicker:(int)index focusing:(NSString *)key {
    [self clearPointer];
    if (picker >= 0) {
        [[self window] makeFirstResponder:rows[MIN(picker*3+2,6)]];
        [(NSButton *)rows[MIN(picker*3+2,6)] setState:NSOffState];
    }
    picker = index;
    int count = 0;
    MediaOption *focus = nil;
    if (index >= 0) {
        [list setTag:index];
        [(NSButton *)rows[MIN(index*3+2,6)] setState:NSOnState];
        while ([[list subviews] count]) [[[list subviews] lastObject] removeFromSuperview];
        NSString *selected = [[self section:index] objectForKey:@"selected"];
        BOOL sawAvailable = NO, markedSeparator = NO;
        for (NSDictionary *d in [self devices]) {
            MediaOption *option = [[MediaOption alloc] initWithFrame:NSMakeRect(0,0,LMSizePopover,LMSizeRow)];
            option->device = [[d objectForKey:@"id"] copy];
            option->optionIndex = count;
            [option setTag:kMediaOptionTagBase+count++];
            [option setState:[option->device isEqual:selected] ? NSOnState : NSOffState];
            BOOL avail = number(d,@"available");
            [option setEnabled:avail];
            if (avail) sawAvailable = YES;
            else if (sawAvailable && !markedSeparator) {
                option->separatorAbove = YES;
                markedSeparator = YES;
            }
            [option setTitle:[d objectForKey:@"label"]];
            [option setTarget:self]; [option setAction:@selector(activate:)];
            if (avail && (!focus || [option->device isEqual:key ?: selected])) focus = option;
            [list addSubview:option]; [option release];
        }
        first = focus ? MAX(0,focus->optionIndex+1-[self capacity]) : 0;
    }
    for (int i=0; i<3; i++)
        LMSpringTargetSpatial(&reveal[i], i==index ? MIN([self capacity],count)*LMSizeRow : 0,
                              LMMotionNow(), LMSpringSpatialDefault, 0.25, LMReducedMotion());
    [self arrange];
    if (focus) [[self window] makeFirstResponder:focus];
}
- (void)update:(NSDictionary *)message {
    if ([message objectForKey:@"peak"]) {
        if (![meter isHidden]) [meter observePeak:number(message,@"peak")/255. at:LMMotionNow()];
        return;
    }
    serial = number(message,@"serial");
    anchor = number(message,@"x");
    NSArray *next = [message objectForKey:@"sections"];
    BOOL rebuild = picker >= 0 && (![[self devices] isEqual:[[next objectAtIndex:picker] objectForKey:@"devices"]] ||
        ![[[self section:picker] objectForKey:@"selected"] isEqual:[[next objectAtIndex:picker] objectForKey:@"selected"]]);
    if (pressed && ![sections isEqual:next]) [self clearPointer];
    [sections release]; sections = [next retain];
    for (int i=0; i<3; i++) {
        NSDictionary *group = [self section:i];
        NSString *title = [group objectForKey:@"title"], *key = [group objectForKey:@"selected"];
        BOOL enabled = [key length] && number(group,@"available"), muted = number(group,@"mute");
        MediaRoute *route = (MediaRoute *)rows[MIN(i*3+2,6)];
        [route setTitle:[group objectForKey:@"label"]];
        [route setEnabled:[[group objectForKey:@"devices"] count] > 0];
        NSString *error = [group objectForKey:@"error"];
        NSString *status = [error length] ? error : !number(group,@"available") ? @"Offline" : muted ? @"Muted" : nil;
        [route setToolTip:status ? [NSString stringWithFormat:@"%@ · %@",title,status] : title];
        if (i == 2) continue;
        if (i == 0) {
            BOOL testing = number(group,@"testing");
            NSString *stage = [group objectForKey:@"testStage"];
            NSString *runLabel = [stage length] ? [NSString stringWithFormat:@"Stop test · %@", stage] : @"Stop test";
            [rows[kMediaRowOutputTest] setHidden:!number(group,@"canTest")];
            [rows[kMediaRowOutputTest] setToolTip:testing ? @"Speaker test playing" : @"Plays a musical voiceover tour across each speaker channel."];
            [rows[kMediaRowOutputTest] setEnabled:testing || (enabled && !muted)];
            [(NSButton *)rows[kMediaRowOutputTest] setTitle:testing ? runLabel : @"Test speakers"];
        } else if (i == 1) {
            BOOL testing = number(group,@"testing");
            BOOL autoLeveling = testing && number(group,@"autoLeveling");
            BOOL canTest = number(group,@"canTest");
            [rows[kMediaRowInputTest] setHidden:!canTest];
            [rows[kMediaRowInputTest] setToolTip:autoLeveling ? @"Speak normally to calibrate microphone input gain" :
                (testing ? @"Microphone test running" : @"Measures signal for up to 9 seconds. Nothing is saved, played, or adjusted.")];
            [rows[kMediaRowInputTest] setEnabled:testing || (enabled && !muted)];
            [(NSButton *)rows[kMediaRowInputTest] setTitle:autoLeveling ? @"Stop · Speak…" :
                (testing ? @"Stop test" : @"Test microphone")];
            [rows[kMediaRowInputAutoLevel] setHidden:!canTest || testing];
            [rows[kMediaRowInputAutoLevel] setToolTip:@"Speak normally to calibrate microphone input gain automatically."];
            [rows[kMediaRowInputAutoLevel] setEnabled:enabled && !muted];
            [(NSButton *)rows[kMediaRowInputAutoLevel] setTitle:@"Auto-level"];
            if (!testing) [meter reset];
            [meter setHidden:!testing];
        }
        NSButton *mute = (NSButton *)rows[i*3];
        [mute setTitle:[NSString stringWithFormat:@"%@ %@",muted ? @"Unmute" : @"Mute",[title lowercaseString]]];
        [mute setEnabled:enabled]; [mute setState:muted ? NSOnState : NSOffState];
        LMLevelSlider *level = (LMLevelSlider *)rows[i*3+1];
        [level setToolTip:i ? @"Input gain" : @"Output volume"];
        NSArray *identity = [NSArray arrayWithObjects:key,[group objectForKey:@"instance"],nil];
        [level displayLevel:number(group,@"volume") muted:muted identity:enabled ? identity : nil];
        if (drag == level && ![level isEditingLevel]) drag = nil;
    }
    NSDictionary *capInfo = [message objectForKey:@"captions"];
    BOOL capOn = [capInfo isKindOfClass:[NSDictionary class]] && number(capInfo, @"enabled") != 0;
    NSString *capSub = [capInfo isKindOfClass:[NSDictionary class]]
        ? ([capInfo objectForKey:@"subtitle"] ?: (capOn ? @"On" : @"Off"))
        : @"Off · Super+Shift+C";
    NSButton *capBtn = (NSButton *)rows[kMediaRowCaptions];
    [capBtn setState:capOn ? NSOnState : NSOffState];
    [capBtn setAlternateTitle:capSub];
    [capBtn setToolTip:[NSString stringWithFormat:@"Live Captions, %@", capSub]];
    [capBtn setNeedsDisplay:YES];
    if (rebuild) {
        id target = [[self window] firstResponder];
        NSString *key = [target isKindOfClass:[MediaOption class]] ? ((MediaOption *)target)->device : nil;
        [self showPicker:[[self devices] count] ? picker : -1 focusing:[[key copy] autorelease]];
    }
    [self arrange];
}
- (void)activate:(NSControl *)sender {
    if (![sender isEnabled] ||
        ((sender==rows[kMediaRowInputTest] || sender==rows[kMediaRowOutputTest] ||
          sender==rows[kMediaRowInputAutoLevel]) && [sender isHidden])) return;
    int tag = [sender tag], i = tag/3;
    if (sender == rows[kMediaRowNowPlaying]) [owner close:@"playing"];
    else if (sender == rows[kMediaRowCaptions]) {
        sendEvent([NSDictionary dictionaryWithObjectsAndKeys:
            @"mediaControls", @"kind", @"toggleCaptions", @"action",
            [NSNumber numberWithInt:serial], @"serial", nil]);
    }
    else if (sender == rows[kMediaRowOutputTest]) {
        NSDictionary *sink = [self section:0];
        [self send:number(sink,@"testing") ? @"stopTest" : @"test" section:0
            device:[sink objectForKey:@"selected"] value:[sink objectForKey:@"instance"]];
    } else if (sender == rows[kMediaRowInputTest]) {
        NSDictionary *source = [self section:1];
        [self send:number(source,@"testing") ? @"stopTest" : @"test" section:1
            device:[source objectForKey:@"selected"] value:[source objectForKey:@"instance"]];
    } else if (sender == rows[kMediaRowInputAutoLevel]) {
        NSDictionary *source = [self section:1];
        if (!number(source,@"testing"))
            [self send:@"autoLevel" section:1
                device:[source objectForKey:@"selected"] value:[source objectForKey:@"instance"]];
    } else if ([sender isKindOfClass:[MediaOption class]]) {
        if (picker < 0 || [sender superview]!=list) return;
        [self send:@"device" section:picker device:((MediaOption *)sender)->device value:nil];
        [self showPicker:-1 focusing:nil];
    } else if (sender == rows[kMediaRowSettings]) [owner close:@"settings"];
    else if (tag == kMediaRowOutputRoute || tag == kMediaRowInputRoute || tag == kMediaRowWebcamRoute)
        [self showPicker:picker==i ? -1 : i focusing:nil];
    else {
        NSDictionary *group = [self section:i];
        NSString *key = [group objectForKey:@"selected"];
        if (tag%3 == 1)
            [self send:@"volume" section:i device:key value:[NSNumber numberWithInt:[sender intValue]]];
        else {
            NSButton *button = (NSButton *)sender;
            [button setState:![button state]];
            [self send:@"mute" section:i device:key value:[NSNumber numberWithBool:[button state]]];
        }
    }
}
- (NSControl *)hit:(NSEvent *)event {
    NSPoint p = [self convertPoint:[event locationInWindow] fromView:nil];
    if (picker>=0 && NSPointInRect(p,[list frame])) {
        NSPoint point = [list convertPoint:p fromView:self];
        for (NSControl *option in [list subviews])
            if ([option isEnabled] && ![option isHidden] && NSPointInRect(point,[option frame])) return option;
    }
    for (int i=0; i<kMediaRowCount; i++)
        if (![rows[i] isHidden] && [rows[i] isEnabled] && NSPointInRect(p,[rows[i] frame])) return rows[i];
    return nil;
}
- (void)mouseDown:(NSEvent *)event {
    if (!NSPointInRect([self convertPoint:[event locationInWindow] fromView:nil],card)) {
        [owner close:@"dismiss"]; return;
    }
    NSControl *row = [self hit:event];
    if (!row) return;
    [[self window] makeFirstResponder:row];
    if ([row isKindOfClass:[LMLevelSlider class]]) {
        drag = (LMLevelSlider *)row; [drag mouseDown:event];
    } else {
        pressed = (MediaButton *)row; pressed->held = YES; [pressed setNeedsDisplay:YES];
    }
}
- (void)mouseDragged:(NSEvent *)event { [drag mouseDragged:event]; }
- (void)mouseUp:(NSEvent *)event {
    [drag mouseUp:event]; drag = nil;
    MediaButton *button = pressed;
    [self clearPointer];
    if (button && button == [self hit:event]) [self activate:button];
}
- (void)mouseMoved:(NSEvent *)event {
    NSControl *hit = [self hit:event];
    MediaButton *button = [hit isKindOfClass:[MediaButton class]] ? (MediaButton *)hit : nil;
    if (button == hover) return;
    if (hover) { hover->over = NO; [hover setNeedsDisplay:YES]; }
    hover = button;
    if (hover) { hover->over = YES; [hover setNeedsDisplay:YES]; }
}
- (void)rightMouseDown:(NSEvent *)event { [owner close:@"dismiss"]; }
- (void)scrollWheel:(NSEvent *)event {
    if (![event deltaY] || drag) return;
    NSControl *row = [self hit:event];
    if ([row isKindOfClass:[LMLevelSlider class]]) [row scrollWheel:event];
    else if (picker>=0) {
        first = MAX(0,MIN((int)[[self devices] count]-[self capacity], first+([event deltaY]>0 ? -1 : 1)));
        [self clearPointer]; [self arrange];
        id target = [[self window] firstResponder];
        if ([target isKindOfClass:[MediaOption class]] && [target isHidden])
            [[self window] makeFirstResponder:rows[MIN(6,picker*3+2)]];
    }
}
- (void)keyDown:(NSEvent *)event {
    NSString *keys = [event charactersIgnoringModifiers];
    if (![keys length]) return;
    unichar c = [keys characterAtIndex:0];
    id target = [[self window] firstResponder];
    BOOL level = [target isKindOfClass:[LMLevelSlider class]];
    if (c == 27) {
        if (level && [target isEditingLevel]) { [target cancelLevel]; drag = nil; }
        else if (picker>=0) [self showPicker:-1 focusing:nil];
        else if ([sections count] > 1 && number([self section:1], @"autoLeveling")) {
            NSDictionary *source = [self section:1];
            [self send:@"cancelAutoLevel" section:1 device:[source objectForKey:@"selected"] value:nil];
        } else [owner close:@"dismiss"];
    } else if (!drag) {
        if (c=='\t' || c==NSBackTabCharacter || c==NSDownArrowFunctionKey || c==NSUpArrowFunctionKey) {
            int dir = c==NSUpArrowFunctionKey || c==NSBackTabCharacter ||
                (c=='\t' && ([event modifierFlags]&NSShiftKeyMask)) ? -1 : 1;
            NSArray *options = [list subviews];
            int order[] = {
                kMediaRowOutputMute, kMediaRowOutputLevel, kMediaRowOutputTest, kMediaRowOutputRoute,
                kMediaRowInputMute, kMediaRowInputLevel, kMediaRowInputTest, kMediaRowInputAutoLevel, kMediaRowInputRoute,
                kMediaRowWebcamRoute, kMediaRowCaptions, kMediaRowNowPlaying, kMediaRowSettings
            };
            int count = picker<0 ? kMediaRowCount : (int)[options count];
            int index = -1;
            if (picker<0) {
                for (int j=0; j<count; j++) if (rows[order[j]]==target) index = j;
            } else if ([target isKindOfClass:[MediaOption class]]) index = ((MediaOption *)target)->optionIndex;
            if (index<0 || index>=count) index = dir<0 ? 0 : -1;
            for (int attempt=0; attempt<count; attempt++) {
                index = (index+dir+count)%count;
                NSControl *row = picker<0 ? rows[order[index]] : [options objectAtIndex:index];
                if (![row isEnabled] || (picker<0 && [row isHidden])) continue;
                if (picker>=0) { first = MAX(index+1-[self capacity],MIN(first,index)); [self arrange]; }
                [[self window] makeFirstResponder:row]; break;
            }
        } else if (level) {
            // Unhandled slider keys bubble back to this card. Forward only
            // numeric edits and use the slider's navigation API for the rest.
            if ((c>='0' && c<='9') || c==NSDeleteCharacter || c==NSBackspaceCharacter ||
                c=='\r' || c=='\n') [target keyDown:event];
            else [(LMLevelSlider *)target adjustForKey:c];
        } else if ((c=='\r' || c=='\n' || c==' ') && [target isKindOfClass:[MediaButton class]] &&
                 ![event isARepeat]) {
            LMControlActivate(&((MediaButton *)target)->motion, target);
            [self activate:target];
        }
    }
}
- (void)dealloc { [frame invalidate]; [sections release]; [super dealloc]; }
@end

// Floating On-Device Live Captions strip above the Dock (OVERLAY layer, radius 12).
static NSBezierPath *captionsBox(NSRect r, CGFloat rad, NSColor *fill) {
    NSBezierPath *p = [NSBezierPath bezierPathWithRoundedRect:r xRadius:rad yRadius:rad];
    if (fill) { [fill setFill]; [p fill]; }
    return p;
}

enum {
    kCaptionBtnNone = -1,
    kCaptionBtnSource = 0,
    kCaptionBtnScale = 1,
    kCaptionBtnCopy = 2,
    kCaptionBtnEditor = 3,
    kCaptionBtnClose = 4
};

@interface CaptionsBarView : NSView {
    NSDictionary *state;
    int serial;
    int hoverBtn;
    int pressedBtn;
}
- (void)update:(NSDictionary *)message;
@end

@implementation CaptionsBarView
- (BOOL)isFlipped { return YES; }
- (BOOL)acceptsFirstMouse:(NSEvent *)event { return YES; }
- (id)initWithFrame:(NSRect)frame {
    self = [super initWithFrame:frame];
    hoverBtn = pressedBtn = kCaptionBtnNone;
    return self;
}
- (void)update:(NSDictionary *)message {
    [state release];
    state = [message retain];
    serial = number(message, @"serial");
    [self setNeedsDisplay:YES];
}
- (NSRect)stripFrame {
    CGFloat bw = number(state, @"bodyWidth") ?: 640;
    CGFloat bh = number(state, @"bodyHeight") ?: 98;
    bw = MIN(bw, MAX(280.0, NSWidth([self bounds]) - 24.0));
    return NSMakeRect(round((NSWidth([self bounds]) - bw) * 0.5), 8.0, bw, bh);
}
- (NSRect)rectForButton:(int)btn {
    NSRect pf = [self stripFrame];
    CGFloat btnY = NSMinY(pf) + 8.0, btnH = 26.0, gap = 6.0;
    CGFloat closeW = 28.0, editorW = 58.0, copyW = 56.0, scaleW = 38.0;
    BOOL isSystem = ![[state objectForKey:@"source"] isEqual:@"microphone"];
    CGFloat sourceW = isSystem ? 104.0 : 62.0;
    CGFloat closeX = NSMaxX(pf) - 10.0 - closeW;
    CGFloat editorX = closeX - 10.0 - editorW;
    CGFloat copyX = editorX - gap - copyW;
    CGFloat scaleX = copyX - gap - scaleW;
    CGFloat sourceX = scaleX - gap - sourceW;
    switch (btn) {
        case kCaptionBtnSource: return NSMakeRect(sourceX, btnY, sourceW, btnH);
        case kCaptionBtnScale:  return NSMakeRect(scaleX, btnY, scaleW, btnH);
        case kCaptionBtnCopy:   return NSMakeRect(copyX, btnY, copyW, btnH);
        case kCaptionBtnEditor: return NSMakeRect(editorX, btnY, editorW, btnH);
        case kCaptionBtnClose:  return NSMakeRect(closeX, btnY, closeW, btnH);
        default: return NSZeroRect;
    }
}
- (BOOL)buttonEnabled:(int)btn {
    if (btn == kCaptionBtnCopy || btn == kCaptionBtnEditor)
        return number(state, @"hasTranscript") != 0;
    return btn >= kCaptionBtnSource && btn <= kCaptionBtnClose;
}
- (int)hitButton:(NSEvent *)event {
    NSPoint p = [self convertPoint:[event locationInWindow] fromView:nil];
    for (int b = kCaptionBtnSource; b <= kCaptionBtnClose; b++) {
        if ([self buttonEnabled:b] && NSPointInRect(p, [self rectForButton:b]))
            return b;
    }
    return kCaptionBtnNone;
}
- (void)respond:(NSString *)action {
    sendEvent([NSDictionary dictionaryWithObjectsAndKeys:
        @"captionsBar", @"kind",
        [NSNumber numberWithInt:serial], @"serial",
        action, @"action", nil]);
}
- (void)mouseMoved:(NSEvent *)event {
    int nxt = [self hitButton:event];
    if (nxt != hoverBtn) { hoverBtn = nxt; [self setNeedsDisplay:YES]; }
}
- (void)mouseExited:(NSEvent *)event {
    if (hoverBtn != kCaptionBtnNone) { hoverBtn = kCaptionBtnNone; [self setNeedsDisplay:YES]; }
}
- (void)mouseDown:(NSEvent *)event {
    pressedBtn = [self hitButton:event];
    [self setNeedsDisplay:YES];
}
- (void)mouseUp:(NSEvent *)event {
    int target = [self hitButton:event];
    int was = pressedBtn;
    pressedBtn = kCaptionBtnNone;
    [self setNeedsDisplay:YES];
    if (target != kCaptionBtnNone && target == was) {
        static NSString *const actions[] = { @"source", @"fontScale", @"copy", @"editor", @"close" };
        [self respond:actions[target]];
    }
}
- (void)keyDown:(NSEvent *)event {
    NSString *chars = [event charactersIgnoringModifiers];
    if ([chars length] && [chars characterAtIndex:0] == 27)
        [self respond:@"close"];
}
- (NSString *)accessibilityLabel {
    return [state objectForKey:@"accessibleLabel"] ?: @"Live Captions";
}
- (void)drawRect:(NSRect)dirty {
    NSRectFillUsingOperation(dirty, NSCompositeClear);
    if (!state) return;
    NSRect pf = [self stripFrame];
    CGFloat radius = number(state, @"radius") ?: 12.0;
    BOOL dark = number(state, @"dark") != 0;
    BOOL reduced = number(state, @"reducedMotion") != 0;
    NSString *mode = [state objectForKey:@"state"] ?: @"listening";
    BOOL isWarn = [mode isEqual:@"muted"] || [mode isEqual:@"unavailable"];
    BOOL isMic = [[state objectForKey:@"source"] isEqual:@"microphone"];

    if (!reduced) {
        for (int i = 6; i > 0; i--) {
            NSRect sh = NSMakeRect(NSMinX(pf) - i * 0.85, NSMinY(pf) + i * 1.15,
                                   NSWidth(pf) + i * 1.7, NSHeight(pf) + i * 0.9);
            captionsBox(sh, radius + i * 0.65,
                        [LMRawColor(0x08142a) colorWithAlphaComponent:(dark ? 0.046 : 0.026) * (7 - i) / 6.0]);
        }
    }

    NSColor *surface = rgba([state objectForKey:@"surface"]);
    NSColor *border = rgba([state objectForKey:@"border"]);
    NSColor *ink = rgba([state objectForKey:@"ink"]);
    NSColor *muted = rgba([state objectForKey:@"muted"]);
    NSColor *accent = rgba([state objectForKey:@"accent"]);
    NSColor *accentText = [state objectForKey:@"accentText"] ? rgba([state objectForKey:@"accentText"]) : accent;
    NSColor *success = [state objectForKey:@"success"] ? rgba([state objectForKey:@"success"]) : LMRawColor(dark ? 0x73dead : 0x126944);
    NSColor *warning = [state objectForKey:@"warning"] ? rgba([state objectForKey:@"warning"]) : LMRawColor(dark ? 0xffcb80 : 0x854600);
    NSColor *stateCol = isWarn ? warning : (isMic ? success : accent);

    NSBezierPath *body = captionsBox(NSInsetRect(pf, 0.5, 0.5), radius, surface);
    [border setStroke];
    [body setLineWidth:1.0];
    [body stroke];

    // 5-bar live level well
    NSRect well = NSMakeRect(NSMinX(pf) + 12.0, NSMinY(pf) + 9.0, 34.0, 24.0);
    captionsBox(well, 7.0, [stateCol colorWithAlphaComponent:dark ? 0.16 : 0.12]);
    NSArray *levels = [state objectForKey:@"levels"];
    CGFloat barW = 2.8, barGap = 2.7;
    int barCount = 5;
    CGFloat bx0 = NSMinX(well) + (NSWidth(well) - (barCount * barW + (barCount - 1) * barGap)) * 0.5;
    for (int i = 0; i < barCount; i++) {
        double amp = (levels && i < (int)[levels count]) ? [[levels objectAtIndex:i] doubleValue] : 0.16;
        amp = MAX(0.16, MIN(1.0, amp));
        CGFloat bh = MAX(3.5, amp * 15.0);
        CGFloat by = NSMinY(well) + (NSHeight(well) - bh) * 0.5;
        captionsBox(NSMakeRect(bx0 + i * (barW + barGap), by, barW, bh), barW * 0.5,
                    [stateCol colorWithAlphaComponent:[mode isEqual:@"listening"] ? 0.94 : 0.58]);
    }

    NSString *family = [state objectForKey:@"font"] ?: @"Inter";
    NSFont *titleFont = [NSFont fontWithName:family size:12.5] ?: LMFont(12.5, YES);
    titleFont = [[NSFontManager sharedFontManager] convertFont:titleFont toHaveTrait:NSBoldFontMask];
    NSFont *btnFont = [NSFont fontWithName:family size:11.5] ?: LMFont(11.5, YES);
    btnFont = [[NSFontManager sharedFontManager] convertFont:btnFont toHaveTrait:NSBoldFontMask];
    NSFont *closeFont = [NSFont fontWithName:family size:14.0] ?: LMFont(14.0, YES);
    closeFont = [[NSFontManager sharedFontManager] convertFont:closeFont toHaveTrait:NSBoldFontMask];

    CGFloat capPt = [[state objectForKey:@"captionFontSize"] doubleValue];
    if (capPt < 10.0) capPt = 14.0;
    NSFont *capFont = [NSFont fontWithName:family size:capPt] ?: LMFont(capPt, NO);

    NSRect srcRect = [self rectForButton:kCaptionBtnSource];
    CGFloat headerMidY = NSMinY(pf) + 21.0;
    CGFloat titleMaxW = MAX(60.0, NSMinX(srcRect) - (NSMaxX(well) + 14.0));
    NSDictionary *tAttrs = [NSDictionary dictionaryWithObjectsAndKeys:
        titleFont, NSFontAttributeName, ink, NSForegroundColorAttributeName, nil];
    NSString *fitTitle = LMFit([state objectForKey:@"title"] ?: @"Live Captions", titleMaxW, tAttrs);
    NSSize tSz = [fitTitle sizeWithAttributes:tAttrs];
    [fitTitle drawAtPoint:NSMakePoint(NSMaxX(well) + 10.0, round(headerMidY - tSz.height * 0.5))
           withAttributes:tAttrs];

    // Action buttons: Source, Aa, Copy, Editor, Close
    // GCC 14 on arm64 crashes parsing Objective-C messages at the start of a C initializer.
    NSString *sourceLabel = [state objectForKey:@"sourceLabel"] ?: @"System Audio";
    NSString *copyLabel = [state objectForKey:@"copyLabel"] ?: @"Copy";
    NSString *labels[5] = { sourceLabel, @"Aa", copyLabel, @"Editor", @"\u00d7" };
    BOOL isLarge = [[state objectForKey:@"fontScale"] isEqual:@"large"];
    BOOL copiedActive = number(state, @"copiedActive") != 0;
    for (int b = kCaptionBtnSource; b <= kCaptionBtnClose; b++) {
        NSRect br = [self rectForButton:b];
        BOOL en = [self buttonEnabled:b];
        BOOL toggled = (b == kCaptionBtnSource && isMic) ||
                       (b == kCaptionBtnScale && isLarge) ||
                       (b == kCaptionBtnCopy && copiedActive);
        BOOL hov = en && (hoverBtn == b);
        BOOL prs = en && (pressedBtn == b);
        CGFloat brRad = (b == kCaptionBtnClose) ? NSHeight(br) * 0.5 : 8.0;
        NSColor *bFill = nil;
        NSColor *bStroke = nil;
        if (b == kCaptionBtnClose && (hov || prs)) {
            bFill = [LMRawColor(0xd12e47) colorWithAlphaComponent:prs ? 0.20 : 0.13];
            bStroke = [LMRawColor(0xd12e47) colorWithAlphaComponent:0.45];
        } else if (toggled) {
            bFill = [accent colorWithAlphaComponent:prs ? 0.24 : (dark ? 0.19 : 0.13)];
            bStroke = [accentText colorWithAlphaComponent:0.65];
        } else {
            CGFloat wash = !en ? 0.03 : (prs ? 0.16 : (hov ? 0.10 : (dark ? 0.07 : 0.045)));
            bFill = [ink colorWithAlphaComponent:wash];
            bStroke = [border colorWithAlphaComponent:en ? 0.72 : 0.35];
        }
        NSBezierPath *bp = captionsBox(br, brRad, bFill);
        [bStroke setStroke];
        [bp setLineWidth:1.0];
        [bp stroke];

        NSColor *fg = !en ? [muted colorWithAlphaComponent:0.46] : (toggled ? accentText : ink);
        NSDictionary *bAttrs = [NSDictionary dictionaryWithObjectsAndKeys:
            (b == kCaptionBtnClose ? closeFont : btnFont), NSFontAttributeName,
            fg, NSForegroundColorAttributeName, nil];
        NSSize bSz = [labels[b] sizeWithAttributes:bAttrs];
        [labels[b] drawAtPoint:NSMakePoint(round(NSMidX(br) - bSz.width * 0.5),
                                           round(NSMidY(br) - bSz.height * 0.5))
                withAttributes:bAttrs];
    }

    // Hairline rule
    CGFloat divY = NSMinY(pf) + 40.5;
    [[ink colorWithAlphaComponent:0.10] setFill];
    NSRectFill(NSMakeRect(NSMinX(pf) + 12.0, divY, NSWidth(pf) - 24.0, 1.0));

    // Up to 2 crisp wrapped lines of live captions
    NSArray *lines = [state objectForKey:@"lines"];
    CGFloat lineH = isLarge ? 25.0 : 21.0;
    CGFloat textX = NSMinX(pf) + 14.0;
    CGFloat textW = NSWidth(pf) - 28.0;
    CGFloat firstMidY = divY + 15.0 + (isLarge ? 2.0 : 1.0);
    if ([lines isKindOfClass:[NSArray class]] && [lines count] > 0) {
        NSDictionary *cAttrs = [NSDictionary dictionaryWithObjectsAndKeys:
            capFont, NSFontAttributeName, ink, NSForegroundColorAttributeName, nil];
        int limit = MIN(2, (int)[lines count]);
        for (int i = 0; i < limit; i++) {
            NSString *ln = [lines objectAtIndex:i];
            if (![ln isKindOfClass:[NSString class]]) continue;
            NSString *fitLn = LMFit(ln, textW, cAttrs);
            NSSize lSz = LMMeasureTabularString(fitLn, cAttrs);
            LMDrawTabularString(fitLn, NSMakePoint(textX, round(firstMidY + i * lineH - lSz.height * 0.5)), cAttrs);
        }
    } else {
        NSString *ph = [state objectForKey:@"placeholder"] ?: @"Listening to system audio…";
        NSColor *phCol = isWarn ? warning : muted;
        NSDictionary *pAttrs = [NSDictionary dictionaryWithObjectsAndKeys:
            capFont, NSFontAttributeName, phCol, NSForegroundColorAttributeName, nil];
        NSString *fitPh = LMFit(ph, textW, pAttrs);
        NSSize pSz = [fitPh sizeWithAttributes:pAttrs];
        [fitPh drawAtPoint:NSMakePoint(textX, round(firstMidY + lineH * 0.42 - pSz.height * 0.5))
            withAttributes:pAttrs];
    }
}
- (void)dealloc {
    [state release];
    [super dealloc];
}
@end

@interface CaptionsBarController : NSObject {
    LayerWindow *window;
    int serial;
    int bottomMargin;
    NSSize configuredSize;
}
- (void)receive:(NSDictionary *)message;
- (void)hide;
- (void)syncOutputs:(NSDictionary *)walls;
@end

@implementation CaptionsBarController
- (void)hide {
    if (!window) return;
    [window setKeyboardActive:NO];
    [window close];
    [window autorelease];
    window = nil;
}
- (void)syncOutputs:(NSDictionary *)walls {
    if (window && ![walls objectForKey:[window output]]) [self hide];
}
- (void)receive:(NSDictionary *)message {
    if (!number(message, @"present")) {
        [self hide];
        return;
    }
    int nextSerial = number(message, @"serial");
    NSString *output = [message objectForKey:@"output"];
    NSArray *live = [GSCurrentServer() desktopOutputs];
    if (![live count]) return;
    if (!output || ![live containsObject:output]) output = [live firstObject];
    NSSize size = NSMakeSize(MAX(320, number(message, @"width") ?: 664),
                             MAX(90, number(message, @"height") ?: 118));
    int margin = MAX(24, number(message, @"bottomMargin") ?: 92);
    if (window && [output isEqual:[window output]] &&
        NSEqualSizes(configuredSize, size) && bottomMargin == margin) {
        serial = nextSerial;
        [(CaptionsBarView *)[window contentView] update:message];
        return;
    }
    [self hide];
    serial = nextSerial;
    configuredSize = size;
    bottomMargin = margin;
    CaptionsBarView *view = [[CaptionsBarView alloc] initWithFrame:NSMakeRect(0, 0, size.width, size.height)];
    [view update:message];
    window = [[LayerWindow alloc] initOn:output view:view role:@"lumenstep-captions"
        layer:Overlay anchors:BottomEdge zone:-1 bottom:margin];
    if (window) {
        [window setAcceptsMouseMovedEvents:YES];
        [window setTop:-1 left:0 keyboardOnDemand:NO];
    }
    [view release];
}
- (void)dealloc {
    [self hide];
    [super dealloc];
}
@end
