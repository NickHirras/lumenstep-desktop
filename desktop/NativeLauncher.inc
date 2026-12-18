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

@interface LauncherView : NSView {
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
- (int)capacity {
    if (context) return [[state objectForKey:@"rows"] count];
    return MAX(1, MIN(10, (int)(NSHeight([self bounds])-160)/50));
}
- (int)visibleCount {
    return MIN([self capacity], (int)[[state objectForKey:@"rows"] count]);
}
- (NSRect)card {
    NSRect bounds = [self bounds];
    CGFloat w = MIN(context ? 262 : 558, NSWidth(bounds)-32);
    CGFloat h = context ? 12+31*[self capacity] : 114+50*[self capacity];
    CGFloat x = round(NSMidX(bounds)-w/2);
    CGFloat y = round(NSMidY(bounds)-h/2);
    if (context) {
        x = MIN(NSWidth(bounds)-w-10, MAX(10, x+number(state, @"offset")));
        y = MAX(6, NSHeight(bounds)-number(state, @"bottom")-h);
    }
    return NSMakeRect(x,y,w,h);
}
- (NSRect)row:(int)i {
    NSRect r = [self card];
    int h = context ? 31 : 50, pad = context ? 6 : 14;
    return NSMakeRect(r.origin.x+pad, r.origin.y+(context ? 6 : 70)+i*h, r.size.width-2*pad, h);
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
    if (selected < 0 || selected >= [self visibleCount]) return;
    if (context) {
        sendEvent([NSDictionary dictionaryWithObjectsAndKeys:@"launcherAction", @"kind",
            [state objectForKey:@"generation"], @"generation", [NSNumber numberWithInt:selected], @"index", nil]);
    } else {
        NSDictionary *row = [[state objectForKey:@"rows"] objectAtIndex:selected];
        if (pin && number(row, @"fixed")) return;
        sendEvent([NSDictionary dictionaryWithObjectsAndKeys:pin ? @"launcherPin" : @"launcherOpen", @"kind",
            [row objectForKey:@"key"], @"key", nil]);
    }
    if (!pin) [owner close];
}
- (void)update:(NSDictionary *)message {
    if (!context && number(message, @"sequence") != sequence) return;
    [state release];
    state = [message retain];
    start = number(state, @"start");
    group = number(state, @"group");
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
    if (pendingAction) {
        BOOL pin = pendingAction == 2;
        pendingAction = 0;
        [self activate:pin];
    }
}
- (void)move:(int)direction {
    if (context) {
        selected = (selected+direction+[self visibleCount])%[self visibleCount];
    } else {
        int index = MAX(0, MIN(number(state, @"total")-1, start+selected+direction));
        int next = MIN(index, MAX(start, index-[self capacity]+1));
        selected = index-next;
        if (start != next) {
            start = next;
            [self request];
        }
    }
    [self setNeedsDisplay:YES];
}
- (void)category:(int)direction {
    int n = [[state objectForKey:@"groups"] count];
    if (n < 2) return;
    group = (group+direction+n)%n;
    selected = start = 0;
    [self request];
}
- (void)keyDown:(NSEvent *)event {
    NSString *s = [event charactersIgnoringModifiers];
    if (![s length]) return;
    unichar key = [s characterAtIndex:0];
    BOOL ctrl = [event modifierFlags] & (NSControlKeyMask|NSCommandKeyMask) ? YES : NO;
    if (key == 27) [self dismiss];
    else if (key == NSCarriageReturnCharacter || key == NSEnterCharacter) [self activate:NO];
    else if (key == NSDownArrowFunctionKey || key == NSTabCharacter) [self move:1];
    else if (key == NSUpArrowFunctionKey) [self move:-1];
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
        selected = start = 0;
        [self request];
    }
}
- (void)scrollWheel:(NSEvent *)event {
    if ([event deltaY]) [self move:[event deltaY] < 0 ? 1 : -1];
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
    if (!context && p.y < NSMinY(card)+68 && p.x > NSMaxX(card)-160) {
        [self category:1];
        return;
    }
    for (int i=0; i<[self visibleCount]; i++) {
        NSRect row = [self row:i];
        if (NSPointInRect(p, row)) {
            selected = i;
            [self activate:!context && p.x > NSMaxX(row)-134];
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
    CGFloat radius = context ? 12 : 20;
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
        if (![self visibleCount]) shellText(@"No matching apps", NSInsetRect(card,32,40),shellFont(16,NO,muted));
        NSString *hint = [NSString stringWithFormat:@"↑ ↓  Select     Enter  Open     Ctrl + P  Pin / unpin     Esc  Close       %d / %d",
            [self visibleCount] ? start+selected+1 : 0,number(state, @"total")];
        shellText(hint,NSMakeRect(NSMinX(card)+24,NSMaxY(card)-39,NSWidth(card)-40,32),shellFont(12,NO,muted));
    }
    for (int i=0; i<[self visibleCount]; i++) {
        NSRect r = [self row:i];
        if (selected == i) shellRound(r, LMColorAccentSoft());
        id item = [[state objectForKey:@"rows"] objectAtIndex:i];
        if (context) {
            shellText(item,NSInsetRect(r,10,0),shellFont(14,NO,ink));
        } else {
            [(NSImage *)[icons objectAtIndex:i] drawInRect:NSMakeRect(NSMinX(r)+11,NSMinY(r)+8,34,34)
                fromRect:NSZeroRect operation:NSCompositeSourceOver fraction:1 respectFlipped:YES hints:nil];
            shellText([item objectForKey:@"title"],NSMakeRect(NSMinX(r)+56,NSMinY(r),NSWidth(r)-196,50),
                      shellFont(15,NO,ink));
            NSString *label = number(item, @"fixed") ? @"On Dock" :
                (number(item, @"pinned") ? @"Remove from Dock" : @"Pin to Dock");
            shellText(label,NSMakeRect(NSMaxX(r)-126,NSMinY(r),124,50),shellFont(12,YES,accent));
        }
    }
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
    if (!menu && !number(message, @"show") && !window) return;
    if (menu || number(message, @"show")) {
        [self close];
        id output = [message objectForKey:@"output"];
        LauncherView *view = [[LauncherView alloc] initForLauncher:self menu:menu];
        window = [[LayerWindow alloc] initOn:output == [NSNull null] ? nil : output view:view
            role:menu ? @"lumenstep-dock-menu" : @"lumenstep-launcher"
            layer:Overlay anchors:AllEdges zone:-1 bottom:0];
        [window setAcceptsMouseMovedEvents:YES];
        [window setKeyboardActive:YES];
        [view release];
    }
    [(LauncherView *)[window contentView] update:message];
}
@end
