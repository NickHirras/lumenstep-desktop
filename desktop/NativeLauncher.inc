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
    NSMutableArray *icons;
    int selected, start, group, sequence;
    BOOL context;
    int pendingAction;
}
- (id)initForLauncher:(NativeLauncher *)launcher menu:(BOOL)menu;
- (void)update:(NSDictionary *)message;
- (void)request;
@end

@implementation LauncherView
- (id)initForLauncher:(NativeLauncher *)launcher menu:(BOOL)menu {
    self = [super initWithFrame:NSMakeRect(0,0,2,2)];
    context = menu;
    owner = launcher;
    query = [NSMutableString new];
    icons = [NSMutableArray new];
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
        x = MIN(NSWidth(bounds)-w-10, MAX(10, x+number(state, @"offset")));
        y = MAX(6, NSHeight(bounds)-number(state, @"bottom")-h);
        if ([state objectForKey:@"owner"]) {
            x = MAX(8, MIN(number(state, @"x"), NSWidth(bounds)-w-8));
            y = MAX(8, MIN(number(state, @"y"), NSHeight(bounds)-h-8));
        }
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
- (void)resetSearch {
    [query setString:@""];
    group = selected = start = pendingAction = 0;
    [self request];
}
- (void)request {
    sendEvent([NSDictionary dictionaryWithObjectsAndKeys:@"launcherQuery", @"kind", query, @"query",
        [NSNumber numberWithInt:++sequence], @"sequence", [NSNumber numberWithInt:group], @"group", [NSNumber numberWithInt:start], @"start", nil]);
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
    selected = MAX(0, MIN([self visibleCount]-1, selected));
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
    if (key == 27) [self dismiss];
    else if (key == NSCarriageReturnCharacter || key == NSEnterCharacter) [self activate:NO];
    else if (key == NSTabCharacter) [self move:([event modifierFlags]&NSShiftKeyMask) ? -1 : 1];
    else if (key == NSDownArrowFunctionKey) [self move:[self columns]];
    else if (key == NSUpArrowFunctionKey) [self move:-[self columns]];
    else if (context) return;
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
        } else [self category:direction];
    }
    else if (key == NSLeftArrowFunctionKey || key == NSRightArrowFunctionKey)
        [self move:key == NSLeftArrowFunctionKey ? -1 : 1];
    else if (ctrl && [[s lowercaseString] isEqual:@"p"]) [self activate:YES];
    else {
        if (key == NSDeleteCharacter || key == NSBackspaceCharacter) {
            if (![query length]) return;
            [query deleteCharactersInRange:[query rangeOfComposedCharacterSequenceAtIndex:[query length]-1]];
        } else if (ctrl && [[s lowercaseString] isEqual:@"u"]) {
            [query setString:@""];
        } else if (!ctrl && key >= 32 && key < 0xf700 && [query length] < 255) {
            [query appendString:[event characters]];
        } else return;
        selected = start = pendingAction = 0;
        [self request];
    }
}
- (void)scrollWheel:(NSEvent *)event {
    if ([event deltaY]) [self move:[event deltaY] < 0 ? [self columns] : -[self columns]];
}
- (void)mouseMoved:(NSEvent *)event {
    NSPoint p = [self convertPoint:[event locationInWindow] fromView:nil];
    for (int i=0; i<[self visibleCount]; i++) {
        if (NSPointInRect(p, [self row:i]) && selected != i) {
            selected = i;
            [self setNeedsDisplay:YES];
            break;
        }
    }
}
- (void)rightMouseDown:(NSEvent *)event { [self dismiss]; }
- (void)mouseDown:(NSEvent *)event {
    NSPoint p = [self convertPoint:[event locationInWindow] fromView:nil];
    NSRect card = [self card];
    if (!NSPointInRect(p, card)) { [self dismiss]; return; }
    if (!context && NSPointInRect(p, [self pinRect])) {
        if ([self visibleCount]) [self activate:YES]; else [self resetSearch];
        return;
    }
    if (!context && p.y < NSMinY(card)+68 && p.x > NSMaxX(card)-160) {
        [self category:1];
        return;
    }
    for (int i=0; i<[self visibleCount]; i++) {
        NSRect row = [self row:i];
        if (NSPointInRect(p, row)) {
            selected = i;
            [self activate:NO];
            return;
        }
    }
}
- (void)drawRect:(NSRect)dirty {
    NSRectFillUsingOperation(dirty, NSCompositeClear);
    if (!state) return;
    NSColor *ink = LMColorInk();
    NSColor *muted = LMColorMuted();
    NSColor *accent = LMColorAccentText();
    NSRect card = [self card];
    if (!context) {
        [[LMRawColor(0x09132b) colorWithAlphaComponent:.36] setFill];
        NSRectFillUsingOperation([self bounds], NSCompositeSourceOver);
    }
    CGFloat radius = LMRadiusOverlay;
    NSBezierPath *plate = [NSBezierPath bezierPathWithRoundedRect:card xRadius:radius yRadius:radius];
    [LMColorWindowBg() setFill];
    [plate fill];
    [LMColorBorder() setStroke];
    [plate stroke];
    if (!context) {
        NSRect field = NSMakeRect(NSMinX(card)+16,NSMinY(card)+16,NSWidth(card)-32,42);
        shellRound(field, LMColorSurfaceBg());
        shellText([query length] ? [query stringByAppendingString:@"│"] : @"Search apps",
                  NSMakeRect(NSMinX(field)+13,NSMinY(field),NSWidth(field)-166,42),
                  shellFont(17, NO, [query length] ? ink : muted));
        NSString *category = [[state objectForKey:@"groups"] objectAtIndex:group];
        shellText([category stringByAppendingString:[[state objectForKey:@"groups"] count]>1 ? @"  ›" : @""],
                  NSMakeRect(NSMaxX(field)-134,NSMinY(field),125,42),shellFont(13,YES,accent));
        NSRect button = [self pinRect];
        NSString *label = @"Show all apps";
        if ([self visibleCount]) {
            NSDictionary *row = [self item:selected];
            label = number(row, @"fixed") ? @"On Dock" :
                number(row, @"pinned") ? @"Remove from Dock" : @"Pin to Dock";
        } else {
            shellText(@"No matching apps", NSMakeRect(NSMidX(card)-70,NSMidY(card)-35,160,32),shellFont(16,NO,muted));
        }
        shellRound(button, LMColorAccentSoft());
        NSDictionary *font = shellFont(13,YES,accent);
        button.origin.x += round((NSWidth(button)-[label sizeWithAttributes:font].width)/2);
        shellText(label,button,font);
        NSString *hint = NSWidth(card) > 520 ? @"Arrows  Select     Enter  Open     Ctrl+P  Pin     Esc  Close" : @"Enter  Open";
        shellText(hint,NSMakeRect(NSMinX(card)+16,NSMaxY(card)-46,NSWidth(card)-190,32),shellFont(12,NO,muted));
    }
    for (int i=0; i<[self visibleCount]; i++) {
        NSRect r = [self row:i];
        if (selected == i) {
            shellRound(r, LMColorAccentSoft());
            if (!context) {
                NSBezierPath *ring = [NSBezierPath bezierPathWithRoundedRect:NSInsetRect(r,1,1) xRadius:8 yRadius:8];
                [ring setLineWidth:2];
                [accent setStroke];
                [ring stroke];
            }
        }
        NSString *title = [[self item:i] objectForKey:@"title"];
        if (context) {
            shellText(title,NSInsetRect(r,10,0),shellFont(14,NO,ink));
        } else {
            [(NSImage *)[icons objectAtIndex:i] drawInRect:NSMakeRect(round(NSMidX(r))-22,NSMinY(r)+14,44,44)
                fromRect:NSZeroRect operation:NSCompositeSourceOver fraction:1 respectFlipped:YES hints:nil];
            NSDictionary *font = shellFont(14,NO,ink);
            NSString *name = LMFit(title,NSWidth(r)-8,font);
            shellText(name,NSMakeRect(round(NSMidX(r)-[name sizeWithAttributes:font].width/2),
                      NSMinY(r)+61,NSWidth(r)-6,24),font);
        }
    }
}
- (NSString *)accessibilityLabel { return context ? @"Dock menu" : @"All Apps"; }
- (BOOL)lumenAccessibilityIsGrid { return !context; }
- (BOOL)lumenAccessibilityAllowsMultipleSelection { return NO; }
- (NSArray *)lumenAccessibilityItemIDs {
    NSMutableArray *ids = [NSMutableArray array];
    for (int i=0; i<[self visibleCount]; ++i) [ids addObject:[[self item:i] objectForKey:@"key"]];
    return ids;
}
- (NSString *)lumenAccessibilityLabelAtIndex:(NSUInteger)i { return [[self item:i] objectForKey:@"title"]; }
- (NSRect)lumenAccessibilityFrameAtIndex:(NSUInteger)i { return [self row:i]; }
- (NSIndexSet *)lumenAccessibilitySelection {
    return [self visibleCount] ? [NSIndexSet indexSetWithIndex:selected] : [NSIndexSet indexSet];
}
- (NSUInteger)lumenAccessibilityFocusIndex { return [self visibleCount] ? selected : NSNotFound; }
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
            role:menu ? ([message objectForKey:@"owner"] ? @"lumenstep-title-menu" : @"lumenstep-dock-menu") : @"lumenstep-launcher"
            layer:Overlay anchors:AllEdges zone:-1 bottom:0];
        [window setAcceptsMouseMovedEvents:YES];
        [window setKeyboardActive:YES];
        [view release];
    }
    [(LauncherView *)[window contentView] update:message];
}
@end
