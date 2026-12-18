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
    NSPoint start;
    NSRect selection;
    BOOL windowMode, dragging;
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
    if (accept && windowMode)
        [reply setObject:[NSNumber numberWithInt:hover] forKey:@"index"];
    if (accept && !windowMode)
        [reply setObject:[NSArray arrayWithObjects:
            [NSNumber numberWithInt:selection.origin.x], [NSNumber numberWithInt:selection.origin.y],
            [NSNumber numberWithInt:selection.size.width], [NSNumber numberWithInt:selection.size.height], nil]
                  forKey:@"region"];
    [self hide];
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
    hover = -1;
    dragging = NO;
    selection = NSZeroRect;
    surfaces = [NSMutableDictionary new];
    NSArray *names = [GSCurrentServer() desktopOutputs];
    for (NSDictionary *output in [message objectForKey:@"outputs"]) {
        NSString *name = [output objectForKey:@"name"];
        if (![names containsObject:name]) { [self cancel]; return; }
        CaptureShade *view = [[CaptureShade alloc] initWithPicker:self bounds:pickRect(output)];
        LayerWindow *window = [[LayerWindow alloc] initOn:name view:view role:@"lumenstep-capture-overlay"
                                      layer:Overlay anchors:AllEdges zone:-1 bottom:0];
        [window setAcceptsMouseMovedEvents:YES];
        if (![surfaces count]) [window setKeyboardActive:YES];
        [surfaces setObject:window forKey:name];
        [window release];
        [view release];
    }
    if ([surfaces count] != [names count]) [self cancel];
}
- (void)keyDown:(NSEvent *)event {
    NSString *text = [event charactersIgnoringModifiers];
    if (![text length]) return;
    unichar key = [text characterAtIndex:0];
    if (key == 27) { [self cancel]; return; }
    if (!state || dragging) return;
    if (key == '\r' || key == '\n' || key == NSEnterCharacter) {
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
        int step = [event modifierFlags] & NSControlKeyMask ? 1 : 8;
        if ([event modifierFlags] & NSShiftKeyMask) {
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
    if (type == NSLeftMouseDown) {
        dragging = YES;
        start = p;
    }
    if (type == NSMouseMoved)
        [(windowMode ? [NSCursor pointingHandCursor] : [NSCursor crosshairCursor]) set];
    if (!dragging && !windowMode) return;
    NSRect old = selection;
    if (windowMode) {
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
        if (windowMode ? hover >= 0 && hover == pressedWindow : MIN(NSWidth(selection),NSHeight(selection)) >= 8) {
            [self finish:YES];
            return;
        }
        if (!windowMode) selection = NSZeroRect;
    }
    if (!NSEqualRects(old, selection))
        for (LayerWindow *window in [surfaces allValues]) [[window contentView] setNeedsDisplay:YES];
}
- (void)drawOn:(NSString *)output frame:(NSRect)frame {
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
    pickLabel(windowMode ? @"Click a window or use arrows and Enter  ·  Esc to cancel"
                         : @"Drag or use arrows  ·  Shift to resize  ·  Enter to accept  ·  Esc to cancel",
              NSMakePoint(frame.size.width/2,54), frame.size);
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

@interface MediaCard : NSView {
    NativeControls *owner;
    NSArray *sections;
    int serial, anchor, focus, hover, picker, first, drag;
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
    [popup setAcceptsMouseMovedEvents:YES];
    [popup setKeyboardActive:YES];
    [view release];
}
@end

@implementation MediaCard
- (id)initWithOwner:(NativeControls *)controller {
    self = [super initWithFrame:NSMakeRect(0, 0, 2, 2)];
    owner = controller;
    picker = hover = drag = focus = -1;
    return self;
}
- (BOOL)isFlipped { return YES; }
- (BOOL)acceptsFirstMouse:(NSEvent *)event { return YES; }
- (NSDictionary *)section:(int)i { return [sections objectAtIndex:i]; }
- (NSArray *)devices { return [[self section:picker] objectForKey:@"devices"]; }
- (int)rowCount { return picker < 0 ? 8 : 1+(int)[[self devices] count]; }
- (void)update:(NSDictionary *)message {
    serial = number(message, @"serial");
    anchor = number(message, @"x");
    NSArray *updates = [message objectForKey:@"sections"];
    NSMutableArray *next = [NSMutableArray array];
    for (NSDictionary *section in updates) [next addObject:[[section mutableCopy] autorelease]];
    // Ignore intermediate server levels while the thumb is held. A change
    // of default device, on the other hand, cancels the drag immediately.
    if (drag >= 0) {
        NSDictionary *old = [self section:drag/3];
        NSMutableDictionary *fresh = [next objectAtIndex:drag/3];
        if ([[old objectForKey:@"selected"] isEqual:[fresh objectForKey:@"selected"]])
            [fresh setObject:[old objectForKey:@"volume"] forKey:@"volume"];
        else drag = -1;
    }
    if (picker >= 0 && ![[self devices] isEqual:[[next objectAtIndex:picker] objectForKey:@"devices"]])
        picker = first = focus = hover = -1;
    [sections release];
    sections = [next retain];
    [self setNeedsDisplay:YES];
}
- (NSRect)card {
    CGFloat width = MIN(346, [self bounds].size.width-16);
    CGFloat x = MAX(8, MIN(anchor-width/2, [self bounds].size.width-width-8));
    return NSMakeRect(round(x), 43, width, 326);
}
// The first two sections have a mute button, a volume track and a device
// chooser each. Both hit testing and keyboard navigation use the same order.
- (NSRect)row:(int)i {
    NSRect r = NSInsetRect([self card], 14, 0);
    CGFloat x = r.origin.x, y = r.origin.y+10, w = r.size.width;
    if (picker >= 0) {
        if (i == 0) return NSMakeRect(x, y, w, 30);
        if (i <= first || i > first+8) return NSZeroRect;
        return NSMakeRect(x, y+36+(i-1-first)*33, w, 32);
    }
    y += (i/3)*99;
    if (i == 7) return NSMakeRect(x, y+73, w, 34);
    if (i == 6 || i%3 == 2) return NSMakeRect(x, y+(i == 6 ? 26 : 56), w, 30);
    if (i%3 == 1) return NSMakeRect(x, y+26, w-44, 28);
    return NSMakeRect(x+w-76, y, 76, 26);
}
- (BOOL)enabled:(int)i {
    if (picker >= 0 || i == 7) return YES;
    NSDictionary *group = [self section:i/3];
    if (i == 6 || i%3 == 2) return [[group objectForKey:@"devices"] count] > 0;
    return [[group objectForKey:@"selected"] length] > 0;
}
- (int)hit:(NSPoint)p {
    for (int i=0; i<[self rowCount]; i++)
        if (NSPointInRect(p, [self row:i]) && [self enabled:i]) return i;
    return -1;
}
- (void)drawRect:(NSRect)rect {
    NSRectFillUsingOperation(rect, NSCompositeClear);
    NSRect card = [self card];
    if (NSIsEmptyRect(card)) return;
    NSBezierPath *body = [NSBezierPath bezierPathWithRoundedRect:card xRadius:18 yRadius:18];
    [NSGraphicsContext saveGraphicsState];
    NSShadow *shadow = [[[NSShadow alloc] init] autorelease];
    [shadow setShadowColor:[NSColor colorWithCalibratedWhite:0 alpha:.24]];
    [shadow setShadowOffset:NSMakeSize(0,-3)];
    [shadow setShadowBlurRadius:9];
    [shadow set];
    [LMColorSurfaceBg() setFill];
    [body fill];
    [NSGraphicsContext restoreGraphicsState];
    [LMColorBorder() setStroke];
    [body stroke];
    CGFloat x = card.origin.x+16, y = card.origin.y+14, w = card.size.width-32;
    if (picker < 0) {
        for (int j=0; j<3; j++) {
            LMLabel([[self section:j] objectForKey:@"title"], x, y+j*99, w-88, 15, YES, 0x192237);
            CGFloat line = y+j*99+(j == 2 ? 61 : 89);
            LMLine(x, line, x+w, line, 0xe1e6ed, 1);
        }
    }
    for (int i=0; i<[self rowCount]; i++) {
        NSRect box = [self row:i];
        if (NSIsEmptyRect(box)) continue;
        BOOL enabled = [self enabled:i], active = i == focus || i == hover;
        NSBezierPath *shape = [NSBezierPath bezierPathWithRoundedRect:box xRadius:9 yRadius:9];
        if (active) {
            [LMColorAccentSoft() setFill];
            [shape fill];
            if (i == focus) {
                [LMColorAccentText() setStroke];
                [shape stroke];
            }
        }
        x = box.origin.x+9;
        y = NSMidY(box)-10;
        w = box.size.width-18;
        if (picker >= 0) {
            NSDictionary *group = [self section:picker];
            if (i == 0) {
                NSString *title = [NSString stringWithFormat:@"‹   %@ devices", [group objectForKey:@"title"]];
                LMLabel(title, x, y, w, 14, YES, 0x1766d8);
            } else {
                NSDictionary *dev = [[self devices] objectAtIndex:i-1];
                BOOL selected = [[dev objectForKey:@"id"] isEqual:[group objectForKey:@"selected"]];
                LMLabel([dev objectForKey:@"label"], x, y, w-24, 14, selected, 0x192237);
                if (selected) LMLabel(@"✓", x+w-17, y, 18, 15, YES, 0x1766d8);
            }
        } else if (i == 7) {
            LMLabel(@"Sound & Media settings…", x, y, w, 14, YES, 0x1766d8);
        } else {
            NSDictionary *group = [self section:i/3];
            BOOL muted = number(group, @"mute");
            if (i == 6 || i%3 == 2) {
                [LMColorBorder() setStroke];
                if (!active) [shape stroke];
                LMLabel([group objectForKey:@"label"], x, y+1, w-20, 13, NO, enabled ? 0x192237 : 0x626c80);
                if (enabled) LMLabel(@"›", x+w-10, y-4, 18, 19, NO, 0x626c80);
            } else if (i%3 == 1) {
                int value = number(group, @"volume");
                CGFloat length = box.size.width-16;
                LMFill(NSMakeRect(x-1, y+7, length, 6), 0xe1e6ed, 3);
                if (enabled) {
                    CGFloat pos = round(length*value/100.);
                    NSRect fill = NSMakeRect(x-1, y+7, pos, 6);
                    [(muted ? LMColorMuted() : LMColorAccent()) setFill];
                    [[NSBezierPath bezierPathWithRoundedRect:fill xRadius:3 yRadius:3] fill];
                    [[NSBezierPath bezierPathWithOvalInRect:NSMakeRect(x-8+pos, y+3, 14, 14)] fill];
                    LMLabel([NSString stringWithFormat:@"%d%%", value], NSMaxX(box)+4, y+1, 44, 13, NO, 0x192237);
                }
            } else {
                LMLabel(muted ? @"Unmute" : @"Mute", x, y+1, w, 13, YES, enabled ? 0x1766d8 : 0x626c80);
            }
        }
    }
}
- (void)send:(NSString *)action section:(int)i device:(NSString *)device value:(NSNumber *)value {
    sendEvent([NSDictionary dictionaryWithObjectsAndKeys:
        @"mediaControls", @"kind", action, @"action", [NSNumber numberWithInt:serial], @"serial",
        [[self section:i] objectForKey:@"key"], @"key", device, @"device", value, @"value", nil]);
}
- (void)setLevel:(int)value row:(int)i commit:(BOOL)commit {
    NSMutableDictionary *group = [sections objectAtIndex:i/3];
    NSNumber *level = [NSNumber numberWithInt:MAX(0, MIN(100, value))];
    [group setObject:level forKey:@"volume"];
    [self setNeedsDisplay:YES];
    if (commit) [self send:@"volume" section:i/3 device:[group objectForKey:@"selected"] value:level];
}
- (void)moveThumb:(NSPoint)p commit:(BOOL)commit {
    NSRect box = [self row:drag];
    [self setLevel:round(100*(p.x-box.origin.x-8)/(box.size.width-16)) row:drag commit:commit];
}
- (void)activate:(int)i {
    if (i < 0 || ![self enabled:i]) return;
    if (picker >= 0) {
        if (i > 0) {
            NSString *device = [[[self devices] objectAtIndex:i-1] objectForKey:@"id"];
            [self send:@"device" section:picker device:device value:nil];
        }
        focus = MIN(6,picker*3+2);
        picker = -1;
    } else if (i == 7) {
        [owner close:@"settings"];
        return;
    } else if (i == 6 || i%3 == 2) {
        picker = i/3;
        focus = 1;
        for (NSDictionary *device in [self devices]) {
            if ([[device objectForKey:@"id"] isEqual:[[self section:picker] objectForKey:@"selected"]]) break;
            focus++;
        }
        if (focus >= [self rowCount]) focus = 1;
        first = MAX(0, focus-8);
    } else if (i%3 == 0) {
        NSMutableDictionary *group = [sections objectAtIndex:i/3];
        NSNumber *muted = [NSNumber numberWithBool:!number(group, @"mute")];
        [group setObject:muted forKey:@"mute"];
        [self send:@"mute" section:i/3 device:[group objectForKey:@"selected"] value:muted];
    }
    hover = -1;
    [self setNeedsDisplay:YES];
}
- (void)mouseDown:(NSEvent *)event {
    NSPoint p = [self convertPoint:[event locationInWindow] fromView:nil];
    if (!NSPointInRect(p, [self card])) {
        [owner close:@"dismiss"];
        return;
    }
    focus = [self hit:p];
    if (picker < 0 && (focus == 1 || focus == 4)) {
        drag = focus;
        [self moveThumb:p commit:NO];
    } else [self activate:focus];
}
- (void)rightMouseDown:(NSEvent *)event { [owner close:@"dismiss"]; }
- (void)mouseDragged:(NSEvent *)event {
    if (drag >= 0) [self moveThumb:[self convertPoint:[event locationInWindow] fromView:nil] commit:NO];
}
- (void)mouseUp:(NSEvent *)event {
    if (drag >= 0) [self moveThumb:[self convertPoint:[event locationInWindow] fromView:nil] commit:YES];
    drag = -1;
}
- (void)mouseMoved:(NSEvent *)event {
    int i = [self hit:[self convertPoint:[event locationInWindow] fromView:nil]];
    if (i != hover) {
        hover = i;
        [self setNeedsDisplay:YES];
    }
}
- (void)scrollWheel:(NSEvent *)event {
    if (![event deltaY] || drag >= 0) return;
    int direction = [event deltaY] > 0 ? 1 : -1;
    if (picker >= 0) {
        first = MAX(0, MIN(first-direction, [self rowCount]-9));
        hover = focus = -1;
        [self setNeedsDisplay:YES];
    } else {
        int i = [self hit:[self convertPoint:[event locationInWindow] fromView:nil]];
        if (i == 1 || i == 4)
            [self setLevel:number([self section:i/3], @"volume")+5*direction row:i commit:YES];
    }
}
- (void)keyDown:(NSEvent *)event {
    NSString *keys = [event charactersIgnoringModifiers];
    if (![keys length]) return;
    unichar c = [keys characterAtIndex:0];
    if (c == 27) {
        if (picker >= 0) [self activate:0];
        else [owner close:@"dismiss"];
    } else if (drag < 0) {
        if (c == '\t' || c == NSBackTabCharacter || c == NSDownArrowFunctionKey || c == NSUpArrowFunctionKey) {
            int dir = (c == NSUpArrowFunctionKey || c == NSBackTabCharacter ||
                       (c == '\t' && ([event modifierFlags] & NSShiftKeyMask))) ? -1 : 1;
            if (focus < 0 && dir < 0) focus = 0;
            do { focus = (focus+dir+[self rowCount])%[self rowCount]; } while (![self enabled:focus]);
            if (picker >= 0 && focus > 0) first = MAX(focus-8, MIN(first, focus-1));
            hover = -1;
            [self setNeedsDisplay:YES];
        } else if (c == '\r' || c == '\n' || c == ' ') {
            [self activate:focus];
        } else if (picker < 0 && (focus == 1 || focus == 4) && [self enabled:focus] &&
                   (c == NSLeftArrowFunctionKey || c == NSRightArrowFunctionKey)) {
            int level = number([self section:focus/3], @"volume");
            [self setLevel:level+(c == NSLeftArrowFunctionKey ? -5 : 5) row:focus commit:YES];
        }
    }
}
- (void)dealloc {
    [sections release];
    [super dealloc];
}
@end
