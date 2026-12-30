// SPDX-License-Identifier: GPL-2.0-or-later
// Search pages come from the same ranked catalogue and Pins store as GTK.
// The shell sends the key of every match, and titles and icons only around the
// part in sight, even for very large installed catalogues.
//
// A query can also bring full-width rows: a direct answer above the tiles, then
// Recall and Ask Assistant below them. Every item, in sight or not, has one index
// in that order. The selection is such an index and scrolling never changes it.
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
    NSArray *rows;              // The loaded apps, from start on.
    NSMutableArray *icons;
    NSRange asked;
    CGFloat scroll, knobGrab;
    int selected, start, group, sequence;
    int hoverRow, pressedRow, tilePressIndex, gridColumn;
    BOOL hoverPin, pressedPin, hoverCategory, pressedCategory, tileDragging;
    BOOL pointing, knobDragging;
    NSPoint dragStart, dragCurrent;
    int pendingAction;
    LMControlMotion pinMotion, categoryMotion;
    LMSpring tilePress;
    NSTimeInterval frameRequest;
}
- (id)initForLauncher:(NativeLauncher *)launcher;
- (void)update:(NSDictionary *)message;
- (void)load:(NSDictionary *)message;
- (void)request;
- (BOOL)waitingForRows;
- (void)updateHoverAtPoint:(NSPoint)p;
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
- (id)initForLauncher:(NativeLauncher *)launcher {
    self = [super initWithFrame:NSMakeRect(0,0,2,2)];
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
    return MAX(2, MIN(5, ((int)NSWidth([self bounds])-64)/124));
}
- (int)total { return [[state objectForKey:@"keys"] count]; }
- (int)lines { return ([self total]+[self columns]-1)/[self columns]; }
- (NSArray *)extras { return [state objectForKey:@"extras"]; }
- (int)tileLines { return MAX(1, MIN(4, ((int)NSHeight([self bounds])-180)/TilePitch)); }
// Keep one height for every query so the card never moves while typing. Only an
// output too short for one line of tiles and the rows makes it grow.
- (int)contentHeight {
    int height = TilePitch*[self tileLines], count = [[self extras] count];
    if (!count) return height;
    int needed = ExtraRowPitch*count + ([self total] ? TilePitch : 0);
    return MAX(height, MIN(needed, (int)NSHeight([self bounds])-152));
}
- (int)extraCount {
    int room = [self contentHeight] - ([self total] ? TilePitch : 0);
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
// Lines of tiles that have room at once.
- (int)capacity {
    return MAX(1, ([self contentHeight]-ExtraRowPitch*[self extraCount])/TilePitch);
}
- (int)itemCount { return [self total]+[self extraCount]; }
- (BOOL)isApp:(int)i {
    int tile = i-[self answerCount];
    return tile >= 0 && tile < [self total];
}
// Nil for an app that is out of sight and not loaded.
- (NSDictionary *)item:(int)i {
    if (![self isApp:i]) return [self extra:i < [self answerCount] ? i : i-[self total]];
    int loaded = i-[self answerCount]-start;
    return loaded >= 0 && loaded < (int)[rows count] ? [rows objectAtIndex:loaded] : nil;
}
- (NSImage *)icon:(int)i {
    int loaded = i-[self answerCount]-start;
    return loaded >= 0 && loaded < (int)[icons count] ? [icons objectAtIndex:loaded] : nil;
}
- (NSString *)keyAt:(int)i {
    if (!state || i < 0 || i >= [self itemCount]) return nil;
    NSString *key = [self isApp:i] ? [[state objectForKey:@"keys"] objectAtIndex:i-[self answerCount]]
                                   : [[self item:i] objectForKey:@"key"];
    return [[key retain] autorelease];
}
- (int)indexOfKey:(NSString *)key {
    if (!key) return -1;
    NSUInteger tile = [[state objectForKey:@"keys"] indexOfObject:key];
    if (tile != NSNotFound) return [self answerCount]+tile;
    for (int i = 0; i < [self itemCount]; i++)
        if (![self isApp:i] && [[self keyAt:i] isEqual:key]) return i;
    return -1;
}
- (BOOL)isFixed:(int)i { return [[self keyAt:i] isEqual:[state objectForKey:@"fixed"]]; }
- (BOOL)isPinned:(int)i { return [[state objectForKey:@"pins"] containsObject:[self keyAt:i]]; }
- (NSRect)card {
    NSRect bounds = [self bounds];
    CGFloat w = MIN(32+[self columns]*128, NSWidth(bounds)-32), h = 120+[self contentHeight];
    return NSMakeRect(round(NSMidX(bounds)-w/2), round(NSMidY(bounds)-h/2), w, h);
}
// The part of the card that scrolls.
- (NSRect)viewport {
    NSRect r = [self card];
    return NSMakeRect(NSMinX(r), NSMinY(r)+68+[self answerCount]*ExtraRowPitch, NSWidth(r),
                      MIN([self lines], [self capacity])*TilePitch);
}
- (CGFloat)maxScroll { return MAX(0, [self lines]-[self capacity])*TilePitch; }
- (CGFloat)offset { return MAX(0, MIN(scroll, [self maxScroll])); }
- (NSRect)row:(int)i {
    NSRect r = [self card], view = [self viewport];
    int n = [self columns], answers = [self answerCount], tile = i-answers;
    if ([self isApp:i]) {
        // Whole pixels keep icons and names sharp while they move.
        CGFloat scale = MAX(1, [(LayerWindow *)[self window] bufferScale]);
        CGFloat y = NSMinY(view)+(tile/n)*TilePitch-round([self offset]*scale)/scale;
        CGFloat width = (NSWidth(r)-28)/n;
        return NSMakeRect(round(NSMinX(r)+16+(tile%n)*width), y, floor(width)-4, TilePitch-4);
    }
    CGFloat y = i < answers ? NSMinY(r)+68+i*ExtraRowPitch : NSMaxY(view)+(tile-[self total])*ExtraRowPitch;
    return NSMakeRect(NSMinX(r)+16, y, NSWidth(r)-32, ExtraRowPitch-3);
}
// Tiles on the lines in sight, also those cut by an edge.
- (NSRange)tilesInSight {
    CGFloat top = [self offset]/TilePitch, bottom = top+NSHeight([self viewport])/TilePitch;
    int n = [self columns], first = (int)floor(top+.001)*n;
    return NSMakeRange(first, MAX(0, MIN([self total], (int)ceil(bottom-.001)*n)-first));
}
// The items to draw, press and read out.
- (NSIndexSet *)shown {
    int answers = [self answerCount];
    NSRange tiles = NSIntersectionRange([self tilesInSight], NSMakeRange(start, [rows count]));
    NSMutableIndexSet *shown = [NSMutableIndexSet indexSetWithIndexesInRange:NSMakeRange(0, answers)];
    if (tiles.length) [shown addIndexesInRange:NSMakeRange(answers+tiles.location, tiles.length)];
    [shown addIndexesInRange:NSMakeRange(answers+[self total], [self extraCount]-answers)];
    return shown;
}
- (int)rowAt:(NSPoint)p {
    NSIndexSet *shown = [self shown];
    BOOL inView = NSPointInRect(p, [self viewport]);
    for (NSUInteger i = [shown firstIndex]; i != NSNotFound; i = [shown indexGreaterThanIndex:i])
        if ((inView || ![self isApp:i]) && NSPointInRect(p, [self row:i])) return i;
    return -1;
}
// Ask for the apps around the ones in sight before they are needed. A typed
// query fills the card by itself, and the next key replaces it.
- (void)loadRows {
    if (!state || [self waitingForRows]) return;
    int n = [self columns], total = [self total];
    NSRange sight = [self tilesInSight];
    int first = sight.location, last = NSMaxRange(sight);
    int ahead = [query length] && [self offset] <= 0 ? 0 : 2*n;
    if (MAX(0, first-ahead) >= (int)asked.location && MIN(total, last+ahead) <= (int)NSMaxRange(asked)) return;
    first = MAX(0, first-4*n);
    asked = NSMakeRange(first, MIN(total, last+4*n)-first);
    sendEvent([NSDictionary dictionaryWithObjectsAndKeys:@"launcherRows", @"kind",
        [NSNumber numberWithInt:sequence], @"sequence", [NSNumber numberWithInt:first], @"start",
        [NSNumber numberWithInt:asked.length], @"count", nil]);
}
- (void)scrollTo:(CGFloat)target {
    CGFloat before = [self offset];
    scroll = target;
    scroll = [self offset];
    if (scroll == before) return;
    [self loadRows];
    [self setNeedsDisplayInRect:[self viewport]];
    LMAccessibilityCollectionDidChange(self);
}
- (BOOL)selectionInSight {
    if (![self isApp:selected]) return YES;
    NSRect row = [self row:selected], view = [self viewport];
    return NSMinY(row) >= NSMinY(view)-1 && NSMaxY(row) <= NSMaxY(view)+1;
}
- (void)revealSelection {
    if ([self selectionInSight]) return;
    CGFloat top = (selected-[self answerCount])/[self columns]*TilePitch;
    [self scrollTo:top < [self offset] ? top : top+TilePitch-NSHeight([self viewport])];
    hoverRow = -1;
}
- (void)setFrameSize:(NSSize)size {
    BOOL inSight = [self selectionInSight];
    [super setFrameSize:size];
    if (inSight) [self revealSelection];
    [self loadRows];
}
- (int)footer {
    if ([self isApp:selected]) return FooterPin;
    return [self total] ? FooterNone : FooterShowAll;
}
- (NSRect)pinRect {
    NSRect card = [self card];
    if ([self footer] == FooterNone) return NSZeroRect;
    if (![self itemCount]) return NSMakeRect(NSMidX(card)-80,NSMidY(card)+6,160,36);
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
    return NSMakeRect(NSMinX(card)+16, NSMinY(card)+16, NSWidth(card)-32, 42);
}
- (void)lumenCommit:(NSString *)text preedit:(NSString *)marked {
    [preedit release];
    preedit = [marked copy];
    if (appendSearchText(query, text, 255)) [self request];
    [self setNeedsDisplay:YES];
}
- (void)resetSearch {
    [query setString:@""];
    group = 0;
    [self request];
}
- (void)request {
    selected = pendingAction = 0;
    sendEvent([NSDictionary dictionaryWithObjectsAndKeys:@"launcherQuery", @"kind", query, @"query",
        [NSNumber numberWithInt:++sequence], @"sequence", [NSNumber numberWithInt:group], @"group", nil]);
    LMAccessibilityCollectionDidChange(self);
    [self setNeedsDisplay:YES];
}
- (void)dismiss {
    sendEvent([NSDictionary dictionaryWithObject:@"launcherClosed" forKey:@"kind"]);
    [owner close];
}
- (BOOL)waitingForRows {
    return number(state, @"sequence") != sequence;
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
    if (![self itemCount] && !pin) { [self resetSearch]; return; }
    NSString *key = [self keyAt:selected];
    if (!key) return;
    if ([self isApp:selected]) {
        if (pin && [self isFixed:selected]) return;
        sendEvent([NSDictionary dictionaryWithObjectsAndKeys:pin ? @"launcherPin" : @"launcherOpen", @"kind",
            key, @"key", nil]);
    } else {
        if (pin) return;
        sendEvent([NSDictionary dictionaryWithObjectsAndKeys:@"launcherExtra", @"kind",
            key, @"key", nil]);
        NSString *value = [[[[self item:selected] objectForKey:@"value"] retain] autorelease];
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
- (void)setRows:(NSDictionary *)message {
    [rows release];
    rows = [[message objectForKey:@"rows"] retain];
    start = number(message, @"start");
    asked = NSMakeRange(start, [rows count]);
    [icons removeAllObjects];
    for (NSDictionary *row in rows) [icons addObject:shellImage([row objectForKey:@"image"])];
}
- (void)load:(NSDictionary *)message {
    if (!state || number(message, @"sequence") != sequence) return;
    [self setRows:message];
    [self loadRows];
    [self setNeedsDisplayInRect:[self viewport]];
    LMAccessibilityCollectionDidChange(self);
}
- (void)update:(NSDictionary *)message {
    if (number(message, @"sequence") != sequence) return;
    // Late Recall rows and pin changes answer the query already on screen. They
    // never take the highlight, or a press that is under way.
    BOOL sameQuery = state && ![self waitingForRows];
    BOOL inSight = !sameQuery || [self selectionInSight];
    NSString *identity = sameQuery ? [self keyAt:selected] : nil;
    NSString *hovered = [self keyAt:hoverRow], *pressed = [self keyAt:pressedRow];
    [state release];
    state = [message retain];
    [self setRows:message];
    group = number(state, @"group");
    if (!sameQuery) {
        scroll = 0;
        if ([[self window] respondsToSelector:@selector(lumenForgetScroll:)]) [[self window] lumenForgetScroll:self];
    }
    int kept = [self indexOfKey:identity];
    selected = MAX(0, MIN([self itemCount]-1, kept >= 0 ? kept : selected));
    if (![[self keyAt:hoverRow] isEqual:hovered]) hoverRow = -1;
    pressedRow = [self indexOfKey:pressed];
    // The new rows can leave fewer lines for tiles. Scroll the selected one back
    // in, unless the person had scrolled away from it.
    if (inSight) [self revealSelection];
    [self loadRows];
    [self setNeedsDisplay:YES];
    LMAccessibilityCollectionDidChange(self);
    if (pendingAction) {
        BOOL pin = pendingAction == 2;
        pendingAction = 0;
        [self activate:pin];
    }
}
// Tiles keep their grid movement. Past their first or last line, and inside the
// full-width rows, every direction is a step through the list.
- (void)move:(int)direction {
    int total = [self total], n = [self columns];
    int answers = [self answerCount], count = [self itemCount];
    int step = direction > 0 ? 1 : -1;
    if (!count) return;
    if ([self isApp:selected]) {
        int index = selected-answers, target = index+direction;
        if (target < 0 && index < n && answers) {
            selected = answers-1;
        } else if (target >= total && index/n == (total-1)/n && answers+total < count) {
            gridColumn = index%n;
            selected = answers+total;
        } else selected = answers+MAX(0, MIN(total-1, target));
    } else if (step < 0 && selected == answers+total && total && direction != -1) {
        selected = answers+MIN(total-1, (total-1)/n*n+MIN(gridColumn, n-1));
    } else selected = MAX(0, MIN(count-1, selected+step));
    [self revealSelection];
    LMAccessibilityCollectionDidChange(self);
    [self setNeedsDisplay:YES];
}
- (void)openMenu {
    sendEvent([NSDictionary dictionaryWithObjectsAndKeys:
        @"launcherContext", @"kind",
        [self keyAt:selected], @"key",
        [(LayerWindow *)[self window] output] ?: @"", @"output",
        [NSNumber numberWithDouble:0], @"offset",
        [NSNumber numberWithDouble:80], @"bottom", nil]);
}
- (void)category:(int)direction {
    int n = [[state objectForKey:@"groups"] count];
    if (n < 2) return;
    group = (group+direction+n)%n;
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
        if (!([event modifierFlags] & NSShiftKeyMask) || ![self ask]) [self activate:NO];
    }
    else if (key == NSTabCharacter) {
        if (!([event modifierFlags]&NSShiftKeyMask) && [self keyAt:selected] && ![self isApp:selected]) {
            NSString *fill = [[self item:selected] objectForKey:@"fillQuery"];
            if ([fill isKindOfClass:[NSString class]] && [fill length]) {
                [query setString:fill];
                [self request];
                return;
            }
        }
        [self move:([event modifierFlags]&NSShiftKeyMask) ? -1 : 1];
    }
    else if (key == NSDownArrowFunctionKey) [self move:[self columns]];
    else if (key == NSUpArrowFunctionKey) [self move:-[self columns]];
    else if (key == NSF10FunctionKey && ([event modifierFlags]&NSShiftKeyMask)) {
        if ([self waitingForRows] || ![self isApp:selected]) return;
        [self openMenu];
    }
    else if (([event modifierFlags]&NSAlternateKeyMask) && (key == NSLeftArrowFunctionKey || key == NSRightArrowFunctionKey)) {
        if ([self waitingForRows] || ![self isApp:selected]) return;
        if (![self isFixed:selected]) {
            sendEvent([NSDictionary dictionaryWithObjectsAndKeys:
                @"launcherTileOpen", @"kind",
                [self keyAt:selected], @"key",
                [NSNumber numberWithInt:0], @"layout",
                [NSNumber numberWithInt:key == NSLeftArrowFunctionKey ? 0 : 1], @"cell",
                [(LayerWindow *)[self window] output] ?: @"", @"output", nil]);
            [owner close];
        }
    }
    else if (key == NSPageUpFunctionKey || key == NSPageDownFunctionKey)
        [self move:[self columns]*(key == NSPageDownFunctionKey ? [self capacity] : -[self capacity])];
    else if (ctrl && (key == NSLeftArrowFunctionKey || key == NSRightArrowFunctionKey)) {
        int direction = key == NSRightArrowFunctionKey ? 1 : -1;
        if ([event modifierFlags] & NSShiftKeyMask) {
            if (![self waitingForRows] && [self isApp:selected]) {
                sendEvent([NSDictionary dictionaryWithObjectsAndKeys:@"launcherMove", @"kind",
                    [self keyAt:selected], @"key", [NSNumber numberWithInt:direction], @"direction", nil]);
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
        [self request];
    }
}
- (NSRect)scrollerTrack {
    NSRect view = [self viewport];
    return NSMakeRect(NSMaxX(view)-9, NSMinY(view), 4, NSHeight(view)-8);
}
- (NSRect)scrollerKnob {
    if ([self maxScroll] <= 0) return NSZeroRect;
    NSRect knob = [self scrollerTrack];
    CGFloat room = NSHeight(knob);
    knob.size.height = MAX(24, round(room*[self capacity]/[self lines]));
    knob.origin.y += round((room-NSHeight(knob))*[self offset]/[self maxScroll]);
    return knob;
}
- (void)dragKnobTo:(CGFloat)y {
    NSRect track = [self scrollerTrack];
    CGFloat room = NSHeight(track)-NSHeight([self scrollerKnob]);
    [self scrollTo:(y-knobGrab-NSMinY(track))/MAX(1, room)*[self maxScroll]];
}
// Whole lines of tiles fit the card at rest, so nothing else shows that there are more.
- (void)drawScroller {
    LMPalette pal = LMPaletteCurrent();
    [LMRawColor(knobDragging ? pal.scrollerKnobActive : pal.scrollerKnob) setFill];
    [[NSBezierPath bezierPathWithRoundedRect:[self scrollerKnob] xRadius:2 yRadius:2] fill];
}
- (BOOL)lumenCanScrollMomentumAtPoint:(NSPoint)windowPoint {
    return !tileDragging && [self maxScroll] > 0;
}
- (NSUInteger)lumenTouchScrollAxes { return [self maxScroll] > 0 ? 1 : 0; }
// The apps move and the selection stays on its app. Nothing else on this layer
// scrolls, so the pointer can be anywhere on it.
- (void)scrollWheel:(NSEvent *)event {
    if (tileDragging || knobDragging || [self maxScroll] <= 0) return;
    [self scrollTo:[self offset]-LMScrollEventDelta(event, 1, [self viewport].size).y];
    // A finger on a touchscreen scrolls too, and points at nothing.
    if (pointing) [self updateHoverAtPoint:[self convertPoint:[event locationInWindow] fromView:nil]];
    NSWindow *layer = [self window];
    if ([event respondsToSelector:@selector(lumenScrollSource)] &&
        ![event lumenIsMomentum] && [event lumenScrollSource] == 2 /* finger */ &&
        !([event modifierFlags] & (NSControlKeyMask|NSCommandKeyMask)) &&
        [layer respondsToSelector:@selector(lumenTrackScrollView:at:)])
        [layer lumenTrackScrollView:self at:[event locationInWindow]];
}
- (void)updateHoverAtPoint:(NSPoint)p {
    BOOL nextPin = NSPointInRect(p, [self pinRect]);
    BOOL nextCat = [[state objectForKey:@"groups"] count] > 1 && NSPointInRect(p, [self categoryRect]);
    int nextRow = [self rowAt:p];
    if (nextRow != hoverRow || nextPin != hoverPin || nextCat != hoverCategory) {
        BOOL tilesOnly = nextPin == hoverPin && nextCat == hoverCategory &&
            (nextRow < 0 || [self isApp:nextRow]) && (hoverRow < 0 || [self isApp:hoverRow]);
        hoverRow = nextRow;
        hoverPin = nextPin;
        hoverCategory = nextCat;
        [self setNeedsDisplayInRect:tilesOnly ? [self viewport] : [self bounds]];
    }
}
- (void)mouseMoved:(NSEvent *)event {
    pointing = YES;
    [self updateHoverAtPoint:[self convertPoint:[event locationInWindow] fromView:nil]];
}
- (void)mouseExited:(NSEvent *)event {
    pointing = NO;
    if (hoverRow != -1 || hoverPin || hoverCategory) {
        hoverRow = -1;
        hoverPin = hoverCategory = NO;
        [self setNeedsDisplay:YES];
    }
}
- (void)rightMouseDown:(NSEvent *)event {
    int i = [self rowAt:[self convertPoint:[event locationInWindow] fromView:nil]];
    if (i < 0) { [self dismiss]; return; }
    selected = i;
    LMAccessibilityCollectionDidChange(self);
    [self setNeedsDisplay:YES];
    if ([self isApp:i]) [self openMenu];
}
- (void)mouseDown:(NSEvent *)event {
    NSPoint p = [self convertPoint:[event locationInWindow] fromView:nil];
    NSRect card = [self card];
    if (!NSPointInRect(p, card)) { [self dismiss]; return; }
    [self updateHoverAtPoint:p];
    dragStart = dragCurrent = p;
    tileDragging = NO;
    pressedPin = pressedCategory = NO;
    if (NSPointInRect(p, [self pinRect])) {
        pressedPin = YES;
        [self setPressedTile:-1];
        return;
    }
    if (NSPointInRect(p, [self categoryRect]) ||
        (p.y < NSMinY(card)+68 && p.x > NSMaxX(card)-160)) {
        pressedCategory = YES;
        [self setPressedTile:-1];
        return;
    }
    NSRect knob = [self scrollerKnob], view = [self viewport];
    if (!NSIsEmptyRect(knob) && NSPointInRect(p, view) && p.x >= NSMinX(knob)-5) {
        knobDragging = YES;
        knobGrab = p.y >= NSMinY(knob) && p.y <= NSMaxY(knob) ? p.y-NSMinY(knob) : NSHeight(knob)/2;
        [self setPressedTile:-1];
        [self dragKnobTo:p.y];
        return;
    }
    int i = [self rowAt:p];
    if (i >= 0) {
        selected = i;
        LMAccessibilityCollectionDidChange(self);
    }
    [self setPressedTile:i];
}
- (void)mouseDragged:(NSEvent *)event {
    NSPoint p = [self convertPoint:[event locationInWindow] fromView:nil];
    if (knobDragging) { [self dragKnobTo:p.y]; return; }
    if (pressedRow >= 0 && [self isApp:pressedRow]) {
        if (![self isFixed:pressedRow]) {
            if (!tileDragging && hypot(p.x - dragStart.x, p.y - dragStart.y) >= 8.0 && !NSPointInRect(p, [self card])) {
                tileDragging = YES;
            }
            if (tileDragging) {
                dragCurrent = p;
                sendEvent([NSDictionary dictionaryWithObjectsAndKeys:
                    @"launcherTileDrag", @"kind",
                    @"launcher", @"source",
                    @"move", @"phase",
                    [self keyAt:pressedRow], @"key",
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
    if (knobDragging) {
        knobDragging = NO;
        [self setNeedsDisplay:YES];
        return;
    }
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
    if (wasPin && NSPointInRect(p, [self pinRect])) {
        if ([self footer] == FooterPin) [self activate:YES];
        else [self resetSearch];
        return;
    }
    if (wasCat && (NSPointInRect(p, [self categoryRect]) ||
                   (NSPointInRect(p, card) && p.y < NSMinY(card)+68 && p.x > NSMaxX(card)-160))) {
        [self category:1];
        return;
    }
    if (wasRow >= 0 && [self rowAt:p] == wasRow) {
        if (![self isApp:wasRow]) {
            NSDictionary *extra = [self item:wasRow];
            NSString *fill = [extra objectForKey:@"fillQuery"];
            NSRect rr = [self row:wasRow];
            if ([fill isKindOfClass:[NSString class]] && [fill length] && p.x >= NSMaxX(rr) - 42.0) {
                [query setString:fill];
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
        [[self icon:pressedRow] drawInRect:iconBox
            fromRect:NSZeroRect operation:NSCompositeSourceOver fraction:0.92 respectFlipped:YES hints:nil];
        return;
    }
    LMPalette pal = LMPaletteCurrent();
    NSColor *ink = LMColorInk();
    NSColor *muted = LMColorMuted();
    NSColor *accent = LMColorAccentText();
    NSRect card = [self card];
    [[LMRawColor(0x09132b) colorWithAlphaComponent:pal.dark ? .46 : .34] setFill];
    NSRectFillUsingOperation([self bounds], NSCompositeSourceOver);
    CGFloat radius = LMRadiusDock;
    NSBezierPath *plate = [NSBezierPath bezierPathWithRoundedRect:card xRadius:radius yRadius:radius];
    [NSGraphicsContext saveGraphicsState];
    NSShadow *shadow = [[[NSShadow alloc] init] autorelease];
    [shadow setShadowColor:[NSColor colorWithCalibratedWhite:0 alpha:pal.dark ? 0.42 : 0.22]];
    [shadow setShadowOffset:NSMakeSize(0, -4)];
    [shadow setShadowBlurRadius:16];
    // A frame of scrolling draws only the tiles. The blur it cannot reach is the costly part.
    if (!NSContainsRect(NSInsetRect(card, 0, radius), dirty)) [shadow set];
    [LMColorWindowBg() setFill];
    [plate fill];
    [NSGraphicsContext restoreGraphicsState];
    [LMColorBorder() setStroke];
    [plate setLineWidth:LMStrokeRule];
    [plate stroke];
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

    int footer = [self footer], count = [self itemCount];
    NSDictionary *current = [self isApp:selected] || !count ? nil : [self item:selected];
    if (![self total]) {
        // An answer needs no apology. Otherwise say so where the last result ends.
        NSRect last = count ? [self row:count-1] : NSMakeRect(NSMinX(card)+16, NSMidY(card)-24, NSWidth(card)-32, 0);
        if (![self answerCount] && NSMaxY(card)-52-NSMaxY(last) >= 32)
            shellText(@"No matching apps", NSMakeRect(NSMinX(last)+44, NSMaxY(last)+8, NSWidth(last)-60, 24),
                      shellFont(LMTypeLabelSize, NO, muted));
    }
    BOOL pinFixed = footer == FooterPin && [self isFixed:selected];
    LMControlUpdate(&pinMotion, self, footer && !pinFixed, hoverPin, pressedPin && !pinFixed, NO);
    if (footer) {
        NSRect button = [self pinRect];
        NSString *label = footer == FooterShowAll ? @"Show all apps" : pinFixed ? @"On Dock" :
            [self isPinned:selected] ? @"Unpin from Dock" : @"Pin to Dock";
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
    NSString *enter = !current ? @"Enter  Open" :
        [[current objectForKey:@"kind"] isEqual:@"assistant"] ? @"Enter  Ask" : [current objectForKey:@"hint"];
    NSString *hint = NSWidth(card) <= 520 ? enter : footer == FooterPin
        ? @"Arrows  Select     Enter  Open     Ctrl+P  Pin     Esc  Close"
        : [NSString stringWithFormat:@"Arrows  Select     %@     Esc  Close", enter];
    shellText(hint,NSMakeRect(NSMinX(card)+16,NSMaxY(card)-46,NSWidth(card)-190,32),shellFont(12,NO,muted));
    if (LMSpringAdvance(&tilePress, LMMotionNow())) LMRequestFrame(self, &frameRequest);
    NSIndexSet *shown = [self shown];
    for (NSUInteger next = [shown firstIndex]; next != NSNotFound; next = [shown indexGreaterThanIndex:next]) {
        int i = next;
        NSRect r = [self row:i];
        [NSGraphicsContext saveGraphicsState];
        if ([self isApp:i]) [NSBezierPath clipRect:[self viewport]];
        BOOL isSelected = (selected == i);
        BOOL isHovered = (hoverRow == i);
        BOOL isPressed = (pressedRow == i);
        CGFloat rowPress = (isPressed && LMReducedMotion())
            ? 1.0 : (tilePressIndex == i ? MAX(0.0, tilePress.value) : 0.0);
        CGFloat tileR = LMInterpolateRadius(LMRadiusControlSelected, LMRadiusControl, MIN(1.25, rowPress));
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
        if (isSelected) {
            NSBezierPath *ring = [NSBezierPath bezierPathWithRoundedRect:NSInsetRect(r,1,1)
                                                                 xRadius:tileR yRadius:tileR];
            [ring setLineWidth:LMStrokeFocus];
            [accent setStroke];
            [ring stroke];
        }
        NSString *title = [[self item:i] objectForKey:@"title"];
        if (![self isApp:i]) {
            [self drawExtra:[self item:i] in:r prominent:isSelected || isHovered];
        } else {
            CGFloat iconScale = 1.0 - (LMReducedMotion() ? 0.0 : LMSpringCompression * rowPress);
            CGFloat side = 44.0 * iconScale;
            NSRect iconBox = NSMakeRect(round(NSMidX(r) - side * 0.5),
                                        NSMinY(r) + 14.0 + (44.0 - side) * 0.5,
                                        side, side);
            [[self icon:i] drawInRect:iconBox
                fromRect:NSZeroRect operation:NSCompositeSourceOver fraction:1 respectFlipped:YES hints:nil];
            NSDictionary *font = shellFont(14,NO,ink);
            NSString *name = LMFit(title,NSWidth(r)-8,font);
            shellText(name,NSMakeRect(round(NSMidX(r)-[name sizeWithAttributes:font].width/2),
                      NSMinY(r)+61,NSWidth(r)-6,24),font);
        }
        [NSGraphicsContext restoreGraphicsState];
    }
    if ([self maxScroll] > 0) [self drawScroller];
}
- (NSString *)accessibilityLabel { return @"All Apps"; }
- (NSString *)accessibilityHelp {
    if ([self waitingForRows]) return @"Searching…";
    int count = [self total];
    for (NSDictionary *extra in [self extras]) count += ![[extra objectForKey:@"kind"] isEqual:@"assistant"];
    NSString *results = count == 1 ? @"1 result" : [NSString stringWithFormat:@"%d results", count];
    return [NSString stringWithFormat:@"%@, %@", [query length] ? (NSString *)query : @"Search apps", results];
}
- (BOOL)lumenAccessibilityIsGrid { return YES; }
- (BOOL)lumenAccessibilityAllowsMultipleSelection { return NO; }
// Assistive technology reads the items in sight, counted from the first of them.
- (int)itemAtPosition:(NSUInteger)position {
    NSIndexSet *shown = [self shown];
    NSUInteger i = [shown firstIndex];
    while (position-- && i != NSNotFound) i = [shown indexGreaterThanIndex:i];
    return i == NSNotFound ? -1 : (int)i;
}
- (NSArray *)lumenAccessibilityItemIDs {
    if ([self waitingForRows]) return [NSArray array];
    NSMutableArray *ids = [NSMutableArray array];
    NSIndexSet *shown = [self shown];
    for (NSUInteger i = [shown firstIndex]; i != NSNotFound; i = [shown indexGreaterThanIndex:i])
        [ids addObject:[self keyAt:i]];
    return ids;
}
- (NSString *)lumenAccessibilityLabelAtIndex:(NSUInteger)i {
    NSDictionary *item = [self item:[self itemAtPosition:i]];
    NSString *title = [item objectForKey:@"title"], *detail = [item objectForKey:@"detail"];
    return [detail length] ? [NSString stringWithFormat:@"%@, %@", title, detail] : title;
}
- (NSRect)lumenAccessibilityFrameAtIndex:(NSUInteger)i {
    int item = [self itemAtPosition:i];
    NSRect row = [self row:item];
    return [self isApp:item] ? NSIntersectionRect(row, [self viewport]) : row;
}
- (NSIndexSet *)lumenAccessibilitySelection {
    NSUInteger i = [self lumenAccessibilityFocusIndex];
    return i == NSNotFound ? [NSIndexSet indexSet] : [NSIndexSet indexSetWithIndex:i];
}
- (NSUInteger)lumenAccessibilityFocusIndex {
    NSIndexSet *shown = [self shown];
    if ([self waitingForRows] || ![shown containsIndex:selected]) return NSNotFound;
    return [shown countOfIndexesInRange:NSMakeRange(0, selected)];
}
- (BOOL)lumenAccessibilitySetSelection:(NSIndexSet *)indexes {
    return [indexes count] == 1 && [self lumenAccessibilityFocusAtIndex:[indexes firstIndex]];
}
- (BOOL)lumenAccessibilityFocusAtIndex:(NSUInteger)i {
    if (i >= [[self shown] count] || [self waitingForRows]) return NO;
    selected = [self itemAtPosition:i];
    [self revealSelection];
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
    [rows release];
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
    if ([kind isEqual:@"launcherHide"]) { [self close]; return; }
    // A result already in flight when Escape was pressed must not reopen search.
    if (!number(message, @"show") && !window) return;
    if ([kind isEqual:@"launcherRows"]) { [(LauncherView *)[window contentView] load:message]; return; }
    if (number(message, @"show")) {
        [self close];
        id output = [message objectForKey:@"output"];
        LauncherView *view = [[LauncherView alloc] initForLauncher:self];
        window = [[LayerWindow alloc] initOn:output == [NSNull null] ? nil : output view:view
            role:@"lumenstep-launcher"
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
