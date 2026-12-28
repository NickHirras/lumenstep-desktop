// SPDX-License-Identifier: GPL-2.0-or-later
// Search pages come from the same ranked catalogue and Pins store as GTK.
// Render only the visible results, even for very large installed catalogues.
//
// A query can also bring full-width rows: a direct answer above the tiles, then
// Recall and Ask Assistant below them. Visible items share one index in that order.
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
    int hoverRow, pressedRow, tilePressIndex, gridColumn;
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
- (void)selectApp:(int)index;
@end

enum { ExtraRowPitch = 44, TilePitch = 100 };
enum { FooterNone, FooterPin, FooterShowAll };

static BOOL launcherIsAnswer(NSDictionary *extra) {
    NSString *kind = [extra objectForKey:@"kind"];
    return [kind isEqual:@"calc"] || [kind isEqual:@"define"];
}
static LMIcon launcherIcon(NSString *name) {
    if ([name isEqual:@"copy"]) return LMIconCopy;
    if ([name isEqual:@"audio"]) return LMIconAudio;
    if ([name isEqual:@"list"]) return LMIconList;
    if ([name isEqual:@"clock"]) return LMIconClock;
    if ([name isEqual:@"person"]) return LMIconPerson;
    if ([name isEqual:@"star"]) return LMIconStar;
    if ([name isEqual:@"globe"]) return LMIconGlobe;
    if ([name isEqual:@"sliders"]) return LMIconSliders;
    if ([name isEqual:@"folder"]) return LMIconFolder;
    if ([name isEqual:@"arrow-up-left"]) return LMIconArrowUpLeft;
    return LMIconDocument;
}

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
- (NSArray *)extras { return context ? nil : [state objectForKey:@"extras"]; }
- (int)tileLines { return MAX(1, MIN(4, ((int)NSHeight([self bounds])-180)/TilePitch)); }
// Keep one height for every query so the card never moves while typing. Only an
// output too short for one line of tiles and the rows makes it grow.
- (int)contentHeight {
    int height = TilePitch*[self tileLines], count = [[self extras] count];
    if (!count) return height;
    int needed = ExtraRowPitch*count + ([[state objectForKey:@"rows"] count] ? TilePitch : 0);
    return MAX(height, MIN(needed, (int)NSHeight([self bounds])-152));
}
- (int)extraCount {
    int room = [self contentHeight] - ([[state objectForKey:@"rows"] count] ? TilePitch : 0);
    return MIN((int)[[self extras] count], MAX(0, room/ExtraRowPitch));
}
- (int)answerCount {
    int count = 0;
    for (NSDictionary *extra in [self extras]) count += launcherIsAnswer(extra);
    return MIN(count, [self extraCount]);
}
- (NSDictionary *)extra:(int)i {
    NSArray *extras = [self extras];
    // Without room for every row, leave out Recall before Ask Assistant.
    if (i == [self extraCount]-1 && i >= [self answerCount]) return [extras lastObject];
    return [extras objectAtIndex:i];
}
- (int)capacity {
    if (context) return MAX(1, MIN((int)[[state objectForKey:@"rows"] count],
        ((int)NSHeight([self bounds])-number(state, @"bottom")-32)/36));
    return [self columns]*MAX(1, ([self contentHeight]-ExtraRowPitch*[self extraCount])/TilePitch);
}
- (int)tileCount {
    return MIN([self capacity], (int)[[state objectForKey:@"rows"] count]-(context ? start : 0));
}
- (int)visibleCount { return [self tileCount]+[self extraCount]; }
- (BOOL)isApp:(int)i {
    int tile = i-[self answerCount];
    return !context && tile >= 0 && tile < [self tileCount];
}
- (NSDictionary *)item:(int)i {
    if (context) return [[state objectForKey:@"rows"] objectAtIndex:i+start];
    if ([self isApp:i]) return [[state objectForKey:@"rows"] objectAtIndex:i-[self answerCount]];
    return [self extra:i < [self answerCount] ? i : i-[self tileCount]];
}
- (int)indexOfKey:(NSString *)key {
    if (key) for (int i = 0; i < [self visibleCount]; i++)
        if ([[[self item:i] objectForKey:@"key"] isEqual:key]) return i;
    return -1;
}
- (NSString *)keyAt:(int)i {
    return state && i >= 0 && i < [self visibleCount]
        ? [[[[self item:i] objectForKey:@"key"] retain] autorelease] : nil;
}
- (NSRect)card {
    NSRect bounds = [self bounds];
    CGFloat w = MIN(context ? 360 : 32+[self columns]*128, NSWidth(bounds)-32);
    CGFloat h = context ? 12+36*[self capacity] : 120+[self contentHeight];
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
    int n = [self columns], answers = [self answerCount], tiles = [self tileCount];
    CGFloat top = NSMinY(r)+68, grid = top+answers*ExtraRowPitch;
    if ([self isApp:i]) {
        int tile = i-answers;
        CGFloat width = (NSWidth(r)-28)/n;
        return NSMakeRect(round(NSMinX(r)+16+(tile%n)*width),grid+(tile/n)*TilePitch,floor(width)-4,TilePitch-4);
    }
    CGFloat y = i < answers ? top+i*ExtraRowPitch
        : grid+(tiles+n-1)/n*TilePitch+(i-answers-tiles)*ExtraRowPitch;
    return NSMakeRect(NSMinX(r)+16, y, NSWidth(r)-32, ExtraRowPitch-3);
}
- (int)footer {
    if (context) return FooterNone;
    if ([self isApp:selected]) return FooterPin;
    return [[state objectForKey:@"rows"] count] ? FooterNone : FooterShowAll;
}
- (NSRect)pinRect {
    NSRect card = [self card];
    if ([self footer] == FooterNone) return NSZeroRect;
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
// Hand the query to Assistant as a draft, whatever is selected.
- (BOOL)ask {
    if (![[query stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]] length]) return NO;
    sendEvent([NSDictionary dictionaryWithObjectsAndKeys:@"launcherAsk", @"kind",
        [NSString stringWithString:query], @"query", nil]);
    [owner close];
    return YES;
}
- (void)activate:(BOOL)pin {
    if ([self waitingForRows]) {
        pendingAction = pin ? 2 : 1;
        return;
    }
    if (!context && ![self visibleCount] && !pin) { [self resetSearch]; return; }
    if (selected < 0 || selected >= [self visibleCount]) return;
    NSDictionary *row = [self item:selected];
    if (context) {
        sendEvent([NSDictionary dictionaryWithObjectsAndKeys:@"launcherAction", @"kind",
            [state objectForKey:@"generation"], @"generation", [NSNumber numberWithInt:start+selected], @"index", nil]);
    } else if ([self isApp:selected]) {
        if (pin && number(row, @"fixed")) return;
        sendEvent([NSDictionary dictionaryWithObjectsAndKeys:pin ? @"launcherPin" : @"launcherOpen", @"kind",
            [row objectForKey:@"key"], @"key", nil]);
    } else {
        if (pin) return;
        sendEvent([NSDictionary dictionaryWithObjectsAndKeys:@"launcherExtra", @"kind",
            [row objectForKey:@"key"], @"key", nil]);
        NSString *value = [[[row objectForKey:@"value"] retain] autorelease];
        [owner close];
        if (value) {
            NSPasteboard *board = [NSPasteboard generalPasteboard];
            [board declareTypes:[NSArray arrayWithObject:NSStringPboardType] owner:nil];
            [board setString:value forType:NSStringPboardType];
        }
        return;
    }
    if (!pin) [owner close];
}
- (void)update:(NSDictionary *)message {
    if (context != [[message objectForKey:@"kind"] isEqual:@"launcherMenu"]) return;
    if (!context && number(message, @"sequence") != sequence) return;
    // Late Recall rows and pin changes answer the query already on screen. They
    // never take the highlight, or a press that is under way.
    BOOL sameQuery = context || (state && number(state, @"sequence") == sequence);
    NSString *identity = sameQuery ? [self keyAt:selected] : nil;
    NSString *hovered = [self keyAt:hoverRow], *pressed = [self keyAt:pressedRow];
    [state release];
    state = [message retain];
    start = number(state, @"start");
    group = number(state, @"group");
    int moved = -1;
    if (identity) {
        NSUInteger index = [[[state objectForKey:@"rows"] valueForKey:@"key"] indexOfObject:identity];
        int shown = context ? -1 : [self indexOfKey:identity];
        if (shown >= 0) selected = shown;
        else if (index != NSNotFound && context) {
            start = MAX(0, (int)index-selected);
            selected = index-start;
        } else if (index != NSNotFound) moved = start+(int)index;
    }
    int vis = [self visibleCount];
    selected = MAX(0, MIN(vis-1, selected));
    if (![[self keyAt:hoverRow] isEqual:hovered]) hoverRow = -1;
    pressedRow = [self indexOfKey:pressed];
    [icons removeAllObjects];
    if (!context) {
        for (NSDictionary *row in [state objectForKey:@"rows"])
            [icons addObject:shellImage([row objectForKey:@"image"])];
    }
    // The new rows can leave fewer lines for tiles. Scroll the selected one back in.
    if (moved >= 0) [self selectApp:moved];
    [self setNeedsDisplay:YES];
    LMAccessibilityCollectionDidChange(self);
    if (pendingAction) {
        BOOL pin = pendingAction == 2;
        pendingAction = 0;
        [self activate:pin];
    }
}
- (void)selectApp:(int)index {
    int next = start, n = [self columns];
    if (index < start) next = index/n*n;
    if (index >= start+[self capacity]) next = index/n*n-[self capacity]+n;
    selected = [self answerCount]+index-next;
    if (next != start) {
        start = next;
        [self request];
    }
}
- (void)moveInMenu:(int)direction {
    int total = [[state objectForKey:@"rows"] count];
    if (!total) return;
    int index = (start+selected+direction+total)%total;
    if (index < start) start = index;
    if (index >= start+[self capacity]) start = index-[self capacity]+1;
    selected = index-start;
}
// Tiles keep their grid movement. Past their first or last line, and inside the
// full-width rows, every direction is a step through the list.
- (void)moveInSearch:(int)direction {
    int total = number(state, @"total"), n = [self columns];
    int answers = [self answerCount], tiles = [self tileCount], count = [self visibleCount];
    int step = direction > 0 ? 1 : -1;
    if (!count) return;
    if ([self isApp:selected]) {
        int index = start+selected-answers, target = index+direction;
        if (target < 0 && index < n && answers) {
            selected = answers-1;
        } else if (target >= total && index/n == (total-1)/n && answers+tiles < count) {
            gridColumn = index%n;
            selected = answers+tiles;
        } else [self selectApp:MAX(0, MIN(total-1, target))];
    } else if (step > 0 && selected == answers-1 && tiles) {
        [self selectApp:start];
    } else if (step < 0 && selected == answers+tiles && tiles) {
        int line = (total-1)/n*n;
        [self selectApp:direction == -1 ? total-1 : MIN(total-1, line+MIN(gridColumn, n-1))];
    } else selected = MAX(0, MIN(count-1, selected+step));
}
- (void)move:(int)direction {
    if (context) [self moveInMenu:direction];
    else [self moveInSearch:direction];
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
    else if (key == NSCarriageReturnCharacter || key == NSEnterCharacter) {
        if (context || !([event modifierFlags] & NSShiftKeyMask) || ![self ask]) [self activate:NO];
    }
    else if (key == NSTabCharacter) {
        if (!context && !([event modifierFlags]&NSShiftKeyMask) && selected >= 0 && selected < [self visibleCount] && ![self isApp:selected]) {
            NSString *fill = [[self item:selected] objectForKey:@"fillQuery"];
            if ([fill isKindOfClass:[NSString class]] && [fill length]) {
                [query setString:fill];
                selected = start = pendingAction = 0;
                [self request];
                return;
            }
        }
        [self move:([event modifierFlags]&NSShiftKeyMask) ? -1 : 1];
    }
    else if (key == NSDownArrowFunctionKey) [self move:[self columns]];
    else if (key == NSUpArrowFunctionKey) [self move:-[self columns]];
    else if (context) return;
    else if (key == NSF10FunctionKey && ([event modifierFlags]&NSShiftKeyMask)) {
        if ([self waitingForRows] || ![self isApp:selected]) return;
        NSDictionary *item = [self item:selected];
        sendEvent([NSDictionary dictionaryWithObjectsAndKeys:
            @"launcherContext", @"kind",
            [item objectForKey:@"key"], @"key",
            [(LayerWindow *)[self window] output] ?: @"", @"output",
            [NSNumber numberWithDouble:0], @"offset",
            [NSNumber numberWithDouble:80], @"bottom", nil]);
    }
    else if (([event modifierFlags]&NSAlternateKeyMask) && (key == NSLeftArrowFunctionKey || key == NSRightArrowFunctionKey)) {
        if ([self waitingForRows] || ![self isApp:selected]) return;
        NSDictionary *item = [self item:selected];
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
            if (![self waitingForRows] && [self isApp:selected]) {
                NSDictionary *item = [self item:selected];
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
        if (![self waitingForRows] && ![self isApp:selected]) return;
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
// Whole lines of tiles fit the card, so nothing else shows that there are more.
- (void)drawScrollerIn:(NSRect)card {
    int columns = [self columns], total = number(state, @"total");
    int lines = (total+columns-1)/columns, shown = [self capacity]/columns;
    if (lines <= shown) return;
    NSRect track = NSMakeRect(NSMaxX(card)-9, NSMinY(card)+68+ExtraRowPitch*[self answerCount],
                              4, TilePitch*shown-8);
    CGFloat length = MAX(24, NSHeight(track)*shown/lines);
    int first = MIN(start/columns, lines-shown);
    track.origin.y += round((NSHeight(track)-length)*first/(lines-shown));
    track.size.height = length;
    [[LMRawColor(LMPaletteCurrent().scrollerKnob) colorWithAlphaComponent:1] setFill];
    [[NSBezierPath bezierPathWithRoundedRect:track xRadius:2 yRadius:2] fill];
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
                LMAccessibilityCollectionDidChange(self);
                [self setNeedsDisplay:YES];
                if (![self isApp:i]) return;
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
    if (pressedRow >= 0 && [self isApp:pressedRow]) {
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
        NSString *dragKey = [self keyAt:pressedRow] ?: @"";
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
        if ([self footer] == FooterPin) [self activate:YES];
        else [self resetSearch];
        return;
    }
    if (wasCat && !context && (NSPointInRect(p, [self categoryRect]) ||
                               (NSPointInRect(p, card) && p.y < NSMinY(card)+68 && p.x > NSMaxX(card)-160))) {
        [self category:1];
        return;
    }
    if (wasRow >= 0 && wasRow < [self visibleCount] && NSPointInRect(p, [self row:wasRow])) {
        if (!context && ![self isApp:wasRow]) {
            NSDictionary *extra = [self item:wasRow];
            NSString *fill = [extra objectForKey:@"fillQuery"];
            NSRect rr = [self row:wasRow];
            if ([fill isKindOfClass:[NSString class]] && [fill length] && p.x >= NSMaxX(rr) - 42.0) {
                [query setString:fill];
                selected = start = pendingAction = 0;
                [self request];
                return;
            }
        }
        selected = wasRow;
        [self activate:NO];
    }
}
- (void)drawExtra:(NSDictionary *)extra in:(NSRect)r prominent:(BOOL)prominent {
    NSColor *ink = LMColorInk(), *muted = LMColorMuted(), *accent = LMColorAccentText();
    BOOL calc = [[extra objectForKey:@"kind"] isEqual:@"calc"];
    BOOL quiet = [[extra objectForKey:@"kind"] isEqual:@"assistant"];
    LMDrawIcon(launcherIcon([extra objectForKey:@"icon"]), NSMakeRect(NSMinX(r)+13, round(NSMidY(r)-9), 18, 18),
               prominent || launcherIsAnswer(extra) ? accent : muted, LMViewIsRTL(self));
    CGFloat right = NSMaxX(r)-12;
    NSString *fillQuery = [extra objectForKey:@"fillQuery"];
    BOOL hasFill = [fillQuery isKindOfClass:[NSString class]] && [fillQuery length];
    if (hasFill) {
        NSRect fillBtn = NSMakeRect(right - 28, round(NSMidY(r) - 14), 28, 28);
        if (prominent) {
            [[ink colorWithAlphaComponent:LMOpacityHover] setFill];
            [[NSBezierPath bezierPathWithRoundedRect:fillBtn xRadius:LMRadiusControl yRadius:LMRadiusControl] fill];
        }
        LMDrawIcon(LMIconArrowUpLeft, NSMakeRect(NSMinX(fillBtn)+6, NSMinY(fillBtn)+6, 16, 16),
                   prominent ? accent : muted, LMViewIsRTL(self));
        right = NSMinX(fillBtn) - 8;
    } else if (prominent || calc || quiet) {
        NSString *hint = [extra objectForKey:@"hint"];
        NSDictionary *font = shellFont(LMTypeCaptionSize, NO, muted);
        CGFloat width = ceil([hint sizeWithAttributes:font].width);
        NSRect pill = NSMakeRect(right-width-16, round(NSMidY(r)-11), width+16, 22);
        [[ink colorWithAlphaComponent:LMOpacityHover] setFill];
        [[NSBezierPath bezierPathWithRoundedRect:pill xRadius:LMRadiusControl yRadius:LMRadiusControl] fill];
        shellText(hint, NSMakeRect(NSMinX(pill)+8, NSMinY(pill), width+1, NSHeight(pill)), font);
        right = NSMinX(pill)-12;
    }
    NSString *title = [extra objectForKey:@"title"], *detail = [extra objectForKey:@"detail"];
    NSRect line = NSMakeRect(NSMinX(r)+44, NSMinY(r), MAX(0, right-NSMinX(r)-44), NSHeight(r));
    if ([detail length]) {
        shellText(detail, NSMakeRect(NSMinX(line), NSMinY(r)+22, NSWidth(line), 16),
                  shellFont(LMTypeCaptionSize, NO, muted));
        line.origin.y += 3;
        line.size.height = 20;
    }
    NSDictionary *font = shellFont(calc ? LMTypeBodySize : LMTypeLabelSize, calc, quiet && !prominent ? muted : ink);
    if (!calc) { shellText(title, line, font); return; }
    LMDrawTabularString(LMFitTabular(title, NSWidth(line), font), NSMakePoint(round(NSMinX(line)),
        round(NSMidY(line)-[title sizeWithAttributes:font].height/2)), font);
}
- (void)drawRect:(NSRect)dirty {
    NSRectFillUsingOperation(dirty, NSCompositeClear);
    if (!state) return;
    if (tileDragging && [self isApp:pressedRow]) {
        NSRect iconBox = NSMakeRect(round(dragCurrent.x - 24.0), round(dragCurrent.y - 24.0), 48.0, 48.0);
        [(NSImage *)[icons objectAtIndex:pressedRow-[self answerCount]] drawInRect:iconBox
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
        else shellText(@"Search apps, files, settings, web and more…", textBox, shellFont(16, NO, muted));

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

        int footer = [self footer], vis = [self visibleCount];
        NSDictionary *current = selected >= 0 && selected < vis ? [self item:selected] : nil;
        if (![[state objectForKey:@"rows"] count]) {
            // An answer needs no apology. Otherwise say so where the last result ends.
            NSRect last = vis ? [self row:vis-1] : NSMakeRect(NSMinX(card)+16, NSMidY(card)-24, NSWidth(card)-32, 0);
            if (![self answerCount] && NSMaxY(card)-52-NSMaxY(last) >= 32)
                shellText(@"No matching apps", NSMakeRect(NSMinX(last)+44, NSMaxY(last)+8, NSWidth(last)-60, 24),
                          shellFont(LMTypeLabelSize, NO, muted));
        }
        BOOL pinFixed = footer == FooterPin && number(current, @"fixed");
        LMControlUpdate(&pinMotion, self, footer && !pinFixed, hoverPin, pressedPin && !pinFixed, NO);
        if (footer) {
            NSRect button = [self pinRect];
            NSString *label = footer == FooterShowAll ? @"Show all apps" : pinFixed ? @"On Dock" :
                number(current, @"pinned") ? @"Unpin from Dock" : @"Pin to Dock";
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
        }
        NSString *enter = !current || [self isApp:selected] ? @"Enter  Open" :
            [[current objectForKey:@"kind"] isEqual:@"assistant"] ? @"Enter  Ask" : [current objectForKey:@"hint"];
        NSString *hint = NSWidth(card) <= 520 ? enter : footer == FooterPin
            ? @"Arrows  Select     Enter  Open     Ctrl+P  Pin     Esc  Close"
            : [NSString stringWithFormat:@"Arrows  Select     %@     Esc  Close", enter];
        shellText(hint,NSMakeRect(NSMinX(card)+16,NSMaxY(card)-46,NSWidth(card)-190,32),shellFont(12,NO,muted));
    }
    if (!context) [self drawScrollerIn:card];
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
        if (!context && ![self isApp:i]) {
            [self drawExtra:[self item:i] in:r prominent:isSelected || isHovered];
        } else if (context) {
            shellText(title,NSInsetRect(r,10,0),shellFont(14,isSelected,isSelected ? accent : ink));
        } else {
            CGFloat iconScale = 1.0 - (LMReducedMotion() ? 0.0 : LMSpringCompression * rowPress);
            CGFloat side = 44.0 * iconScale;
            NSRect iconBox = NSMakeRect(round(NSMidX(r) - side * 0.5),
                                        NSMinY(r) + 14.0 + (44.0 - side) * 0.5,
                                        side, side);
            [(NSImage *)[icons objectAtIndex:i-[self answerCount]] drawInRect:iconBox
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
    for (NSDictionary *extra in [self extras]) count += ![[extra objectForKey:@"kind"] isEqual:@"assistant"];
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
- (NSString *)lumenAccessibilityLabelAtIndex:(NSUInteger)i {
    NSDictionary *item = [self item:i];
    NSString *title = [item objectForKey:@"title"], *detail = [item objectForKey:@"detail"];
    return [detail length] ? [NSString stringWithFormat:@"%@, %@", title, detail] : title;
}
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
