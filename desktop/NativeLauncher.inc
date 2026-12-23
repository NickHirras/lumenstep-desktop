// SPDX-License-Identifier: GPL-2.0-or-later
// Search pages come from the same ranked catalogue and Pins store as GTK.
// Render only the visible results, even for very large installed catalogues.
@interface NativeLauncher : NSObject {
    LayerWindow *window;
}
- (void)close;
- (void)receive:(NSDictionary *)message;
- (void)syncOutputs:(NSDictionary *)walls;
@end

@interface LauncherView : NSView <LMAccessibleCollection> {
    NativeLauncher *owner;
    NSDictionary *state;
    NSMutableString *query;
    NSString *preedit;
    NSMutableArray *icons;
    int selected, start, group, sequence;
    int hoverRow, pressedRow, tilePressIndex;
    BOOL context, hoverPin, pressedPin, hoverCategory, pressedCategory, tileDragging;
    NSPoint dragStart, dragCurrent;
    int pendingAction;
    LMControlMotion pinMotion, categoryMotion;
    LMSpring tilePress;
    NSTimeInterval frameRequest;
}
- (id)initForLauncher:(NativeLauncher *)launcher menu:(BOOL)menu;
- (void)update:(NSDictionary *)message;
- (void)request;
@end

@implementation LauncherView
- (BOOL)acceptsFirstResponder { return YES; }
- (id)initForLauncher:(NativeLauncher *)launcher menu:(BOOL)menu {
    self = [super initWithFrame:NSMakeRect(0,0,2,2)];
    context = menu;
    owner = launcher;
    query = [NSMutableString new];
    icons = [NSMutableArray new];
    hoverRow = pressedRow = tilePressIndex = -1;
    tilePress.spec = LMSpringSpatialFast;
    tilePress.quantum = 0.004;
    return self;
}
- (BOOL)isFlipped { return YES; }
- (int)columns {
    return context ? 1 : MAX(2, MIN(5, ((int)NSWidth([self bounds])-64)/124));
}
- (int)capacity {
    if (context) return MAX(1, MIN((int)[[state objectForKey:@"rows"] count],
        ((int)NSHeight([self bounds])-number(state, @"bottom")-32)/36));
    return [self columns]*MAX(1, MIN(4, ((int)NSHeight([self bounds])-180)/100));
}
- (int)visibleCount {
    return MIN([self capacity], (int)[[state objectForKey:@"rows"] count]-(context ? start : 0));
}
- (NSDictionary *)item:(int)i {
    return [[state objectForKey:@"rows"] objectAtIndex:i+(context ? start : 0)];
}
- (NSRect)card {
    NSRect bounds = [self bounds];
    CGFloat w = MIN(context ? 360 : 32+[self columns]*128, NSWidth(bounds)-32);
    CGFloat h = context ? 12+36*[self capacity] : 120+100*([self capacity]/[self columns]);
    CGFloat x = round(NSMidX(bounds)-w/2);
    CGFloat y = round(NSMidY(bounds)-h/2);
    if (context) {
        x = MIN(NSWidth(bounds)-w-16, MAX(16, x+number(state, @"offset")));
        y = MAX(14, NSHeight(bounds)-number(state, @"bottom")-h);
    }
    return NSMakeRect(x,y,w,h);
}
- (NSRect)row:(int)i {
    NSRect r = [self card];
    if (context) return NSMakeRect(r.origin.x+6, r.origin.y+6+i*36, r.size.width-12, 36);
    int n = [self columns];
    CGFloat width = (NSWidth(r)-28)/n;
    return NSMakeRect(round(NSMinX(r)+16+(i%n)*width),NSMinY(r)+68+(i/n)*100,floor(width)-4,96);
}
- (NSRect)pinRect {
    NSRect card = [self card];
    if (![self visibleCount]) return NSMakeRect(NSMidX(card)-80,NSMidY(card)+6,160,36);
    return NSMakeRect(NSMaxX(card)-166,NSMaxY(card)-46,150,32);
}
- (NSRect)categoryRect {
    NSRect card = [self card];
    NSRect field = NSMakeRect(NSMinX(card)+16, NSMinY(card)+16, NSWidth(card)-32, 42);
    return NSMakeRect(NSMaxX(field)-142, NSMinY(field)+5, 137, 32);
}
- (void)setPressedTile:(int)index {
    pressedRow = index;
    if (index >= 0) tilePressIndex = index;
    LMSpringTargetSpatial(&tilePress, index >= 0 ? 1.0 : 0.0, LMMotionNow(),
                          LMSpringSpatialFast, 0.004, LMReducedMotion());
    [self setNeedsDisplay:YES];
}
- (NSRect)lumenSearchRect {
    NSRect card = [self card];
    return context ? NSZeroRect : NSMakeRect(NSMinX(card)+16, NSMinY(card)+16, NSWidth(card)-32, 42);
}
- (void)lumenCommit:(NSString *)text preedit:(NSString *)marked {
    [preedit release];
    preedit = [marked copy];
    if (appendSearchText(query, text, 255)) {
        selected = start = pendingAction = 0;
        [self request];
    }
    [self setNeedsDisplay:YES];
}
- (void)resetSearch {
    [query setString:@""];
    group = selected = start = pendingAction = 0;
    [self request];
}
- (void)request {
    sendEvent([NSDictionary dictionaryWithObjectsAndKeys:@"launcherQuery", @"kind", query, @"query",
        [NSNumber numberWithInt:++sequence], @"sequence", [NSNumber numberWithInt:group], @"group", [NSNumber numberWithInt:start], @"start", nil]);
    LMAccessibilityCollectionDidChange(self);
    [self setNeedsDisplay:YES];
}
- (void)dismiss {
    sendEvent([NSDictionary dictionaryWithObject:@"launcherClosed" forKey:@"kind"]);
    [owner close];
}
- (BOOL)waitingForRows {
    return !context && number(state, @"sequence") != sequence;
}
- (void)activate:(BOOL)pin {
    if ([self waitingForRows]) {
        pendingAction = pin ? 2 : 1;
        return;
    }
    if (!context && ![self visibleCount] && !pin) { [self resetSearch]; return; }
    if (selected < 0 || selected >= [self visibleCount]) return;
    if (context) {
        sendEvent([NSDictionary dictionaryWithObjectsAndKeys:@"launcherAction", @"kind",
            [state objectForKey:@"generation"], @"generation", [NSNumber numberWithInt:start+selected], @"index", nil]);
    } else {
        NSDictionary *row = [[state objectForKey:@"rows"] objectAtIndex:selected];
        if (pin && number(row, @"fixed")) return;
        sendEvent([NSDictionary dictionaryWithObjectsAndKeys:pin ? @"launcherPin" : @"launcherOpen", @"kind",
            [row objectForKey:@"key"], @"key", nil]);
    }
    if (!pin) [owner close];
}
- (void)update:(NSDictionary *)message {
    if (context != [[message objectForKey:@"kind"] isEqual:@"launcherMenu"]) return;
    if (!context && number(message, @"sequence") != sequence) return;
    NSString *identity = nil;
    if (context && state && selected < [self visibleCount])
        identity = [[[[self item:selected] objectForKey:@"key"] retain] autorelease];
    [state release];
    state = [message retain];
    start = number(state, @"start");
    group = number(state, @"group");
    if (identity) {
        NSUInteger index = [[[state objectForKey:@"rows"] valueForKey:@"key"] indexOfObject:identity];
        if (index != NSNotFound) {
            start = MAX(0, (int)index-selected);
            selected = index-start;
        }
    }
    int vis = [self visibleCount];
    selected = MAX(0, MIN(vis-1, selected));
    if (hoverRow >= vis) hoverRow = -1;
    if (pressedRow >= vis) pressedRow = -1;
    [icons removeAllObjects];
    if (!context) {
        for (NSDictionary *row in [state objectForKey:@"rows"]) {
            NSData *data = [[NSData alloc] initWithBase64EncodedString:[row objectForKey:@"image"] options:0];
            NSImage *image = [[NSImage alloc] initWithData:data];
            [icons addObject:image];
            [image release];
            [data release];
        }
    }
    [self setNeedsDisplay:YES];
    LMAccessibilityCollectionDidChange(self);
    if (pendingAction) {
        BOOL pin = pendingAction == 2;
        pendingAction = 0;
        [self activate:pin];
    }
}
- (void)move:(int)direction {
    int total = context ? [[state objectForKey:@"rows"] count] : number(state, @"total");
    if (!total) return;
    int index = start+selected+direction;
    index = context ? (index+total)%total : MAX(0, MIN(total-1, index));
    int next = start, n = [self columns];
    if (index < start) next = index/n*n;
    if (index >= start+[self capacity]) next = index/n*n-[self capacity]+n;
    selected = index-next;
    if (next != start) {
        start = next;
        if (!context) [self request];
    }
    LMAccessibilityCollectionDidChange(self);
    [self setNeedsDisplay:YES];
}
- (void)category:(int)direction {
    int n = [[state objectForKey:@"groups"] count];
    if (n < 2) return;
    group = (group+direction+n)%n;
    selected = start = pendingAction = 0;
    [self request];
}
- (void)keyDown:(NSEvent *)event {
    NSString *s = [event charactersIgnoringModifiers];
    if (![s length]) return;
    unichar key = [s characterAtIndex:0];
    BOOL ctrl = [event modifierFlags] & (NSControlKeyMask|NSCommandKeyMask) ? YES : NO;
    if (key == 27) {
        if (tileDragging) {
            tileDragging = NO;
            pressedRow = -1;
            sendEvent([NSDictionary dictionaryWithObjectsAndKeys:
                @"launcherTileDrag", @"kind",
                @"launcher", @"source",
                @"cancel", @"phase", nil]);
            [self setNeedsDisplay:YES];
            return;
        }
        [self dismiss];
    }
    else if (key == NSCarriageReturnCharacter || key == NSEnterCharacter) [self activate:NO];
    else if (key == NSTabCharacter) [self move:([event modifierFlags]&NSShiftKeyMask) ? -1 : 1];
    else if (key == NSDownArrowFunctionKey) [self move:[self columns]];
    else if (key == NSUpArrowFunctionKey) [self move:-[self columns]];
    else if (context) return;
    else if (key == NSF10FunctionKey && ([event modifierFlags]&NSShiftKeyMask) && ![self waitingForRows] && selected < [self visibleCount]) {
        NSDictionary *item = [[state objectForKey:@"rows"] objectAtIndex:selected];
        sendEvent([NSDictionary dictionaryWithObjectsAndKeys:
            @"launcherContext", @"kind",
            [item objectForKey:@"key"], @"key",
            [(LayerWindow *)[self window] output] ?: @"", @"output",
            [NSNumber numberWithDouble:0], @"offset",
            [NSNumber numberWithDouble:80], @"bottom", nil]);
    }
    else if (([event modifierFlags]&NSAlternateKeyMask) && (key == NSLeftArrowFunctionKey || key == NSRightArrowFunctionKey) && ![self waitingForRows] && selected < [self visibleCount]) {
        NSDictionary *item = [[state objectForKey:@"rows"] objectAtIndex:selected];
        if (!number(item, @"fixed")) {
            sendEvent([NSDictionary dictionaryWithObjectsAndKeys:
                @"launcherTileOpen", @"kind",
                [item objectForKey:@"key"], @"key",
                [NSNumber numberWithInt:0], @"layout",
                [NSNumber numberWithInt:key == NSLeftArrowFunctionKey ? 0 : 1], @"cell",
                [(LayerWindow *)[self window] output] ?: @"", @"output", nil]);
            [owner close];
        }
    }
    else if (key == NSPageUpFunctionKey || key == NSPageDownFunctionKey)
        [self move:key == NSPageDownFunctionKey ? [self capacity] : -[self capacity]];
    else if (ctrl && (key == NSLeftArrowFunctionKey || key == NSRightArrowFunctionKey)) {
        int direction = key == NSRightArrowFunctionKey ? 1 : -1;
        if ([event modifierFlags] & NSShiftKeyMask) {
            if (![self waitingForRows] && selected < [self visibleCount]) {
                NSDictionary *item = [[state objectForKey:@"rows"] objectAtIndex:selected];
                sendEvent([NSDictionary dictionaryWithObjectsAndKeys:@"launcherMove", @"kind",
                    [item objectForKey:@"key"], @"key", [NSNumber numberWithInt:direction], @"direction", nil]);
            }
        } else {
            LMControlActivate(&categoryMotion, self);
            [self category:direction];
        }
    }
    else if (key == NSLeftArrowFunctionKey || key == NSRightArrowFunctionKey)
        [self move:key == NSLeftArrowFunctionKey ? -1 : 1];
    else if (ctrl && [[s lowercaseString] isEqual:@"p"]) {
        LMControlActivate(&pinMotion, self);
        [self activate:YES];
    } else {
        if (key == NSDeleteCharacter || key == NSBackspaceCharacter) {
            if (![query length]) return;
            [query deleteCharactersInRange:[query rangeOfComposedCharacterSequenceAtIndex:[query length]-1]];
        } else if (ctrl && [[s lowercaseString] isEqual:@"u"]) {
            [query setString:@""];
        } else if (!ctrl && key >= 32 && key < 0xf700) {
            if (!appendSearchText(query, [event characters], 255)) return;
        } else return;
        selected = start = pendingAction = 0;
        [self request];
    }
}
- (void)scrollWheel:(NSEvent *)event {
    if ([event deltaY]) [self move:[event deltaY] < 0 ? [self columns] : -[self columns]];
}
- (void)updateHoverAtPoint:(NSPoint)p {
    BOOL nextPin = !context && NSPointInRect(p, [self pinRect]);
    BOOL nextCat = !context && [[state objectForKey:@"groups"] count] > 1 && NSPointInRect(p, [self categoryRect]);
    int nextRow = -1;
    for (int i = 0; i < [self visibleCount]; i++) {
        if (NSPointInRect(p, [self row:i])) {
            nextRow = i;
            break;
        }
    }
    if (context && nextRow >= 0 && selected != nextRow) {
        selected = nextRow;
        LMAccessibilityCollectionDidChange(self);
    }
    if (nextRow != hoverRow || nextPin != hoverPin || nextCat != hoverCategory) {
        hoverRow = nextRow;
        hoverPin = nextPin;
        hoverCategory = nextCat;
        [self setNeedsDisplay:YES];
    }
}
- (void)mouseMoved:(NSEvent *)event {
    [self updateHoverAtPoint:[self convertPoint:[event locationInWindow] fromView:nil]];
}
- (void)mouseExited:(NSEvent *)event {
    if (hoverRow != -1 || hoverPin || hoverCategory) {
        hoverRow = -1;
        hoverPin = hoverCategory = NO;
        [self setNeedsDisplay:YES];
    }
}
- (void)rightMouseDown:(NSEvent *)event {
    if (!context) {
        NSPoint p = [self convertPoint:[event locationInWindow] fromView:nil];
        for (int i = 0; i < [self visibleCount]; i++) {
            if (NSPointInRect(p, [self row:i])) {
                selected = i;
                NSDictionary *item = [self item:i];
                sendEvent([NSDictionary dictionaryWithObjectsAndKeys:
                    @"launcherContext", @"kind",
                    [item objectForKey:@"key"], @"key",
                    [(LayerWindow *)[self window] output] ?: @"", @"output",
                    [NSNumber numberWithDouble:0], @"offset",
                    [NSNumber numberWithDouble:80], @"bottom", nil]);
                return;
            }
        }
    }
    [self dismiss];
}
- (void)mouseDown:(NSEvent *)event {
    NSPoint p = [self convertPoint:[event locationInWindow] fromView:nil];
    NSRect card = [self card];
    if (!NSPointInRect(p, card)) { [self dismiss]; return; }
    [self updateHoverAtPoint:p];
    dragStart = dragCurrent = p;
    tileDragging = NO;
    pressedPin = pressedCategory = NO;
    if (!context && NSPointInRect(p, [self pinRect])) {
        pressedPin = YES;
        [self setPressedTile:-1];
        return;
    }
    if (!context && (NSPointInRect(p, [self categoryRect]) ||
                     (p.y < NSMinY(card)+68 && p.x > NSMaxX(card)-160))) {
        pressedCategory = YES;
        [self setPressedTile:-1];
        return;
    }
    for (int i=0; i<[self visibleCount]; i++) {
        if (NSPointInRect(p, [self row:i])) {
            selected = i;
            LMAccessibilityCollectionDidChange(self);
            [self setPressedTile:i];
            return;
        }
    }
    [self setPressedTile:-1];
}
- (void)mouseDragged:(NSEvent *)event {
    NSPoint p = [self convertPoint:[event locationInWindow] fromView:nil];
    if (!context && pressedRow >= 0 && pressedRow < [self visibleCount]) {
        NSDictionary *item = [self item:pressedRow];
        if (!number(item, @"fixed")) {
            if (!tileDragging && hypot(p.x - dragStart.x, p.y - dragStart.y) >= 8.0 && !NSPointInRect(p, [self card])) {
                tileDragging = YES;
            }
            if (tileDragging) {
                dragCurrent = p;
                sendEvent([NSDictionary dictionaryWithObjectsAndKeys:
                    @"launcherTileDrag", @"kind",
                    @"launcher", @"source",
                    @"move", @"phase",
                    [item objectForKey:@"key"], @"key",
                    [(LayerWindow *)[self window] output] ?: @"", @"output",
                    [NSNumber numberWithDouble:p.x], @"x",
                    [NSNumber numberWithDouble:p.y], @"y", nil]);
                [self setNeedsDisplay:YES];
                return;
            }
        }
    }
    [self updateHoverAtPoint:p];
}
- (void)mouseUp:(NSEvent *)event {
    NSPoint p = [self convertPoint:[event locationInWindow] fromView:nil];
    if (tileDragging) {
        NSString *dragKey = (pressedRow >= 0 && pressedRow < [self visibleCount])
            ? [[self item:pressedRow] objectForKey:@"key"] : @"";
        tileDragging = NO;
        pressedRow = -1;
        sendEvent([NSDictionary dictionaryWithObjectsAndKeys:
            @"launcherTileDrag", @"kind",
            @"launcher", @"source",
            @"drop", @"phase",
            dragKey, @"key",
            [(LayerWindow *)[self window] output] ?: @"", @"output",
            [NSNumber numberWithDouble:p.x], @"x",
            [NSNumber numberWithDouble:p.y], @"y", nil]);
        [owner close];
        return;
    }
    NSRect card = [self card];
    BOOL wasPin = pressedPin, wasCat = pressedCategory;
    int wasRow = pressedRow;
    pressedPin = pressedCategory = NO;
    [self setPressedTile:-1];
    [self updateHoverAtPoint:p];
    if (wasPin && !context && NSPointInRect(p, [self pinRect])) {
        if ([self visibleCount]) [self activate:YES];
        else [self resetSearch];
        return;
    }
    if (wasCat && !context && (NSPointInRect(p, [self categoryRect]) ||
                               (NSPointInRect(p, card) && p.y < NSMinY(card)+68 && p.x > NSMaxX(card)-160))) {
        [self category:1];
        return;
    }
    if (wasRow >= 0 && wasRow < [self visibleCount] && NSPointInRect(p, [self row:wasRow])) {
        selected = wasRow;
        [self activate:NO];
    }
}
- (void)drawRect:(NSRect)dirty {
    NSRectFillUsingOperation(dirty, NSCompositeClear);
    if (!state) return;
    if (tileDragging && pressedRow >= 0 && pressedRow < (int)[icons count]) {
        NSRect iconBox = NSMakeRect(round(dragCurrent.x - 24.0), round(dragCurrent.y - 24.0), 48.0, 48.0);
        [(NSImage *)[icons objectAtIndex:pressedRow] drawInRect:iconBox
            fromRect:NSZeroRect operation:NSCompositeSourceOver fraction:0.92 respectFlipped:YES hints:nil];
        return;
    }
    LMPalette pal = LMPaletteCurrent();
    NSColor *ink = LMColorInk();
    NSColor *muted = LMColorMuted();
    NSColor *accent = LMColorAccentText();
    NSRect card = [self card];
    if (!context) {
        [[LMRawColor(0x09132b) colorWithAlphaComponent:pal.dark ? .46 : .34] setFill];
        NSRectFillUsingOperation([self bounds], NSCompositeSourceOver);
    }
    CGFloat radius = context ? LMRadiusOverlay : LMRadiusDock;
    NSBezierPath *plate = [NSBezierPath bezierPathWithRoundedRect:card xRadius:radius yRadius:radius];
    [NSGraphicsContext saveGraphicsState];
    NSShadow *shadow = [[[NSShadow alloc] init] autorelease];
    [shadow setShadowColor:[NSColor colorWithCalibratedWhite:0 alpha:pal.dark ? 0.42 : 0.22]];
    [shadow setShadowOffset:NSMakeSize(0, -4)];
    [shadow setShadowBlurRadius:16];
    [shadow set];
    [(context ? LMColorSurfaceBg() : LMColorWindowBg()) setFill];
    [plate fill];
    [NSGraphicsContext restoreGraphicsState];
    [LMColorBorder() setStroke];
    [plate setLineWidth:LMStrokeRule];
    [plate stroke];
    if (!context) {
        NSRect field = [self lumenSearchRect];
        BOOL hasQuery = [query length] || [preedit length];
        NSBezierPath *fieldPath = [NSBezierPath bezierPathWithRoundedRect:field
                                                                  xRadius:LMRadiusControlSelected
                                                                  yRadius:LMRadiusControlSelected];
        [LMColorSurfaceBg() setFill];
        [fieldPath fill];
        [LMRawColor(hasQuery ? pal.accentBorder : pal.outline) setStroke];
        [fieldPath setLineWidth:LMStrokeRule];
        [fieldPath stroke];
        NSRect searchIcon = NSMakeRect(NSMinX(field)+13, round(NSMidY(field)-9), 18, 18);
        LMDrawIcon(LMIconSearch, searchIcon, hasQuery ? accent : muted, LMViewIsRTL(self));
        NSRect textBox = NSMakeRect(NSMinX(field)+39,NSMinY(field),NSWidth(field)-188,42);
        if (hasQuery) drawSearchText(query, preedit, textBox, shellFont(16, NO, ink));
        else shellText(@"Search apps", textBox, shellFont(16, NO, muted));

        BOOL hasCats = [[state objectForKey:@"groups"] count] > 1;
        NSRect catBox = [self categoryRect];
        LMControlUpdate(&categoryMotion, self, hasCats, hoverCategory, pressedCategory, NO);
        CGFloat catPress = (pressedCategory && LMReducedMotion())
            ? 1.0 : MIN(1.25, MAX(0.0, categoryMotion.press.value));
        CGFloat catR = LMInterpolateRadius(LMRadiusControl, LMRadiusControlPressed, catPress);
        if (categoryMotion.wash.value > 0.0 || (pressedCategory && hasCats)) {
            CGFloat wash = pressedCategory && LMReducedMotion() ? LMOpacityPressed : categoryMotion.wash.value;
            [[ink colorWithAlphaComponent:wash] setFill];
            [[NSBezierPath bezierPathWithRoundedRect:catBox xRadius:catR yRadius:catR] fill];
        }
        NSString *category = [[state objectForKey:@"groups"] objectAtIndex:group];
        NSString *catLabel = [category stringByAppendingString:hasCats ? @"  ›" : @""];
        NSDictionary *catFont = shellFont(13, YES, accent);
        CGFloat catW = ceil([catLabel sizeWithAttributes:catFont].width);
        shellText(catLabel,
                  NSMakeRect(MAX(NSMinX(catBox)+8, NSMaxX(catBox)-catW-10),
                             NSMinY(catBox), NSWidth(catBox)-12, NSHeight(catBox)),
                  catFont);

        NSRect button = [self pinRect];
        NSString *label = @"Show all apps";
        BOOL pinFixed = NO;
        if ([self visibleCount]) {
            NSDictionary *row = [self item:selected];
            pinFixed = number(row, @"fixed") != 0;
            label = pinFixed ? @"On Dock" :
                number(row, @"pinned") ? @"Remove from Dock" : @"Pin to Dock";
        } else {
            shellText(@"No matching apps", NSMakeRect(NSMidX(card)-70,NSMidY(card)-35,160,32),shellFont(16,NO,muted));
        }
        LMControlUpdate(&pinMotion, self, !pinFixed, hoverPin, pressedPin && !pinFixed, NO);
        CGFloat pinPress = (!pinFixed && pressedPin && LMReducedMotion())
            ? 1.0 : MIN(1.25, MAX(0.0, pinMotion.press.value));
        CGFloat pinR = LMInterpolateRadius(NSHeight(button) * 0.5, LMRadiusControl, pinPress);
        NSBezierPath *pinPath = [NSBezierPath bezierPathWithRoundedRect:button xRadius:pinR yRadius:pinR];
        [(pinFixed ? LMRawColor(pal.disabledButtonBg) : LMColorAccentSoft()) setFill];
        [pinPath fill];
        CGFloat pinWash = (!pinFixed && pressedPin && LMReducedMotion()) ? LMOpacityPressed : pinMotion.wash.value;
        if (pinWash > 0.0) {
            [[ink colorWithAlphaComponent:pinWash] setFill];
            [pinPath fill];
        }
        [LMRawColor(pinFixed ? pal.disabledButtonBorder : pal.accentBorder) setStroke];
        [pinPath setLineWidth:LMStrokeRule];
        [pinPath stroke];
        NSDictionary *font = shellFont(13, YES, pinFixed ? LMRawColor(pal.disabledText) : accent);
        NSRect pinText = button;
        pinText.origin.x += round((NSWidth(button)-[label sizeWithAttributes:font].width)/2);
        shellText(label, pinText, font);
        NSString *hint = NSWidth(card) > 520 ? @"Arrows  Select     Enter  Open     Ctrl+P  Pin     Esc  Close" : @"Enter  Open";
        shellText(hint,NSMakeRect(NSMinX(card)+16,NSMaxY(card)-46,NSWidth(card)-190,32),shellFont(12,NO,muted));
    }
    if (LMSpringAdvance(&tilePress, LMMotionNow())) LMRequestFrame(self, &frameRequest);
    for (int i=0; i<[self visibleCount]; i++) {
        NSRect r = [self row:i];
        BOOL isSelected = (selected == i);
        BOOL isHovered = (hoverRow == i);
        BOOL isPressed = (pressedRow == i);
        CGFloat rowPress = (isPressed && LMReducedMotion())
            ? 1.0 : (tilePressIndex == i ? MAX(0.0, tilePress.value) : 0.0);
        CGFloat baseR = context ? LMRadiusControl : LMRadiusControlSelected;
        CGFloat activeR = context ? LMRadiusControlPressed : LMRadiusControl;
        CGFloat tileR = LMInterpolateRadius(baseR, activeR, MIN(1.25, rowPress));
        NSBezierPath *tilePath = [NSBezierPath bezierPathWithRoundedRect:r xRadius:tileR yRadius:tileR];
        if (isSelected) {
            [LMColorAccentSoft() setFill];
            [tilePath fill];
        } else if (isHovered) {
            [[ink colorWithAlphaComponent:LMOpacityHover] setFill];
            [tilePath fill];
        }
        if (isPressed || rowPress > 0.01) {
            [[ink colorWithAlphaComponent:LMOpacityPressed * MIN(1.0, isPressed ? 1.0 : rowPress)] setFill];
            [tilePath fill];
        }
        if (isSelected && !context) {
            NSBezierPath *ring = [NSBezierPath bezierPathWithRoundedRect:NSInsetRect(r,1,1)
                                                                 xRadius:tileR yRadius:tileR];
            [ring setLineWidth:LMStrokeFocus];
            [accent setStroke];
            [ring stroke];
        }
        NSString *title = [[self item:i] objectForKey:@"title"];
        if (context) {
            shellText(title,NSInsetRect(r,10,0),shellFont(14,isSelected,isSelected ? accent : ink));
        } else {
            CGFloat iconScale = 1.0 - (LMReducedMotion() ? 0.0 : LMSpringCompression * rowPress);
            CGFloat side = 44.0 * iconScale;
            NSRect iconBox = NSMakeRect(round(NSMidX(r) - side * 0.5),
                                        NSMinY(r) + 14.0 + (44.0 - side) * 0.5,
                                        side, side);
            [(NSImage *)[icons objectAtIndex:i] drawInRect:iconBox
                fromRect:NSZeroRect operation:NSCompositeSourceOver fraction:1 respectFlipped:YES hints:nil];
            NSDictionary *font = shellFont(14,NO,ink);
            NSString *name = LMFit(title,NSWidth(r)-8,font);
            shellText(name,NSMakeRect(round(NSMidX(r)-[name sizeWithAttributes:font].width/2),
                      NSMinY(r)+61,NSWidth(r)-6,24),font);
        }
    }
}
- (NSString *)accessibilityLabel { return context ? @"Dock menu" : @"All Apps"; }
- (NSString *)accessibilityHelp {
    if (context) return nil;
    if ([self waitingForRows]) return @"Searching…";
    int count = number(state, @"total");
    NSString *results = count == 1 ? @"1 result" : [NSString stringWithFormat:@"%d results", count];
    return [NSString stringWithFormat:@"%@, %@", [query length] ? (NSString *)query : @"Search apps", results];
}
- (BOOL)lumenAccessibilityIsGrid { return !context; }
- (BOOL)lumenAccessibilityAllowsMultipleSelection { return NO; }
- (NSArray *)lumenAccessibilityItemIDs {
    if ([self waitingForRows]) return [NSArray array];
    NSMutableArray *ids = [NSMutableArray array];
    for (int i=0; i<[self visibleCount]; ++i) [ids addObject:[[self item:i] objectForKey:@"key"]];
    return ids;
}
- (NSString *)lumenAccessibilityLabelAtIndex:(NSUInteger)i { return [[self item:i] objectForKey:@"title"]; }
- (NSRect)lumenAccessibilityFrameAtIndex:(NSUInteger)i { return [self row:i]; }
- (NSIndexSet *)lumenAccessibilitySelection {
    return ![self waitingForRows] && [self visibleCount] ? [NSIndexSet indexSetWithIndex:selected] : [NSIndexSet indexSet];
}
- (NSUInteger)lumenAccessibilityFocusIndex { return ![self waitingForRows] && [self visibleCount] ? selected : NSNotFound; }
- (BOOL)lumenAccessibilitySetSelection:(NSIndexSet *)indexes {
    return [indexes count] == 1 && [self lumenAccessibilityFocusAtIndex:[indexes firstIndex]];
}
- (BOOL)lumenAccessibilityFocusAtIndex:(NSUInteger)i {
    if (i >= [self visibleCount] || [self waitingForRows]) return NO;
    selected = i;
    [self setNeedsDisplay:YES];
    LMAccessibilityCollectionDidChange(self);
    return YES;
}
- (BOOL)lumenAccessibilityActivateAtIndex:(NSUInteger)i {
    if (![self lumenAccessibilityFocusAtIndex:i]) return NO;
    [self activate:NO];
    return YES;
}
- (void)dealloc {
    [state release];
    [icons release];
    [query release];
    [preedit release];
    [super dealloc];
}
@end

@implementation NativeLauncher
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
    NSString *kind = [message objectForKey:@"kind"];
    BOOL menu = [kind isEqual:@"launcherMenu"];
    if ([kind isEqual:@"launcherHide"]) { [self close]; return; }
    // A result already in flight when Escape was pressed must not reopen search.
    if (!number(message, @"show") && !window) return;
    if (number(message, @"show")) {
        [self close];
        id output = [message objectForKey:@"output"];
        LauncherView *view = [[LauncherView alloc] initForLauncher:self menu:menu];
        window = [[LayerWindow alloc] initOn:output == [NSNull null] ? nil : output view:view
            role:menu ? @"lumenstep-dock-menu" : @"lumenstep-launcher"
            layer:Overlay anchors:AllEdges zone:-1 bottom:0];
        [view release];
        if (!window) {
            sendEvent([NSDictionary dictionaryWithObject:@"launcherClosed" forKey:@"kind"]);
            return;
        }
        [window setAcceptsMouseMovedEvents:YES];
        [window setKeyboardActive:YES];
    }
    [(LauncherView *)[window contentView] update:message];
}
@end
