// SPDX-License-Identifier: LGPL-2.1-or-later
// Finding an item by typing: the shared rules, short and long choice lists, and a row list.
// Pictures of the open list go to build/kit/choice-*.png.
#import <LumenStep/LumenSelection.inc>
#import <LumenStep/LumenRowList.inc>
#import <LumenStep/LumenChoice.h>

static NSWindow *window;
static NSTimeInterval now = 100;
static NSMutableArray *said;
static int chosen;

@interface Listener : NSObject
@end
@implementation Listener
- (void)chose:(id)sender { chosen++; }
@end

// The toolkit's own does nothing in a test: this one keeps what a screen reader is given.
void NSAccessibilityPostNotificationWithUserInfo(id element, NSString *name, NSDictionary *info) {
    if ([name isEqual:NSAccessibilityAnnouncementRequestedNotification])
        [said addObject:[info objectForKey:NSAccessibilityAnnouncementKey]];
}

@interface Mirrored : LMChoice
@end
@implementation Mirrored
- (NSUserInterfaceLayoutDirection)userInterfaceLayoutDirection { return NSUserInterfaceLayoutDirectionRightToLeft; }
@end

// Keeps the keys that came past a control.
@interface Host : NSView { @public NSMutableString *passed; }
@end
@implementation Host
- (BOOL)isFlipped { return YES; }
- (void)keyDown:(NSEvent *)event { [passed appendString:[event charactersIgnoringModifiers]]; }
@end

@interface Names : LMRowList { @public NSArray *names; BOOL finds; NSUInteger picked; }
@end
@implementation Names
- (NSString *)findTitleForRow:(NSUInteger)i { return finds && [names objectAtIndex:i] != [NSNull null] ? [names objectAtIndex:i] : nil; }
- (NSString *)lumenAccessibilityLabelAtIndex:(NSUInteger)i { return [names objectAtIndex:i]; }
- (NSRect)rectForRow:(NSUInteger)i { return NSMakeRect(0, i * 30, 200, 30); }
- (BOOL)selectRow:(NSUInteger)i { picked = i; return YES; }
@end

@interface MenuScrollEvent : NSEvent {
@public
    NSPoint location;
    double delta;
    BOOL momentum, wheel;
}
@end

@implementation MenuScrollEvent
- (NSEventType)type { return NSScrollWheel; }
- (NSUInteger)modifierFlags { return 0; }
- (NSPoint)locationInWindow { return location; }
- (NSWindow *)window { return window; }
- (NSInteger)windowNumber { return [window windowNumber]; }
- (CGFloat)deltaY { return wheel ? delta : 0; }
- (BOOL)lumenIsMouseWheel { return wheel; }
- (BOOL)lumenIsMomentum { return momentum; }
- (NSUInteger)lumenScrollSource { return wheel ? 1 : 2; }
- (double)lumenSurfaceDeltaY { return wheel ? 0 : delta; }
@end

@interface ContextSample : NSView
@end
@implementation ContextSample
- (BOOL)acceptsFirstResponder { return YES; }
- (void)choose:(id)sender { chosen++; }
- (NSMenu *)lumenContextMenuForEvent:(NSEvent *)event {
    NSMenu *menu = [[[NSMenu alloc] initWithTitle:@"Sample commands"] autorelease];
    [menu setAutoenablesItems:NO];
    for (NSUInteger i=0; i<40; ++i) {
        NSString *title = [NSString stringWithFormat:@"Sample command %lu",(unsigned long)i+1];
        [[menu addItemWithTitle:title action:@selector(choose:) keyEquivalent:@""] setTarget:self];
    }
    return menu;
}
@end

static NSArray *words(const char *list) { return [[NSString stringWithUTF8String:list] componentsSeparatedByString:@"|"]; }
static NSEvent *press(unichar c, NSString *text, NSUInteger flags) {
    NSString *bare = text ?: [NSString stringWithCharacters:&c length:1];
    return [NSEvent keyEventWithType:NSKeyDown location:NSZeroPoint modifierFlags:flags timestamp:now
        windowNumber:[window windowNumber] context:nil characters:bare charactersIgnoringModifiers:bare isARepeat:NO keyCode:0];
}
static void key(unichar c) { now += .1; [[window firstResponder] keyDown:press(c, nil, 0)]; }
static void type(NSString *text) {
    for (NSUInteger i = 0; i < [text length]; i++) key([text characterAtIndex:i]);
}
static void rest(void) { now += 2; }
static LMChoiceMenu *list(void) {
    id focus = [window firstResponder];
    NSCAssert([focus isKindOfClass:[LMChoiceMenu class]], @"The list is open");
    return focus;
}
// The highlighted item's spoken name.
static NSString *lit(void) {
    NSUInteger i = [list() lumenAccessibilityFocusIndex];
    return i == NSNotFound ? nil : [list() lumenAccessibilityLabelAtIndex:i];
}
static void at(NSString *name, const char *why) {
    NSCAssert(lit() == name || [lit() isEqual:name], @"%s: at %@, not %@", why, lit(), name);
}
static NSArray *shown(void) {
    NSMutableArray *names = [NSMutableArray array];
    for (NSUInteger i = 0; i < [[list() lumenAccessibilityItemIDs] count]; i++) [names addObject:[list() lumenAccessibilityLabelAtIndex:i]];
    return names;
}
static NSRect whole(void) {
    NSRect all = NSZeroRect;
    for (NSUInteger i = 0; i < [[list() lumenAccessibilityItemIDs] count]; i++)
        all = NSUnionRect(all, [list() lumenAccessibilityFrameAtIndex:i]);
    return all;
}
static NSEvent *mouse(NSEventType kind, NSPoint p) {
    return [NSEvent mouseEventWithType:kind location:[list() convertPoint:p toView:nil] modifierFlags:0 timestamp:now
        windowNumber:[window windowNumber] context:nil eventNumber:1 clickCount:1 pressure:1];
}
static void picture(NSString *name) {
    [window display];
    NSView *root = [window contentView];
    NSBitmapImageRep *rep = [root bitmapImageRepForCachingDisplayInRect:[root bounds]];
    [root cacheDisplayInRect:[root bounds] toBitmapImageRep:rep];
    [[rep representationUsingType:NSPNGFileType properties:[NSDictionary dictionary]]
        writeToFile:[NSString stringWithFormat:@"build/kit/choice-%@.png", name] atomically:YES];
}
static NSEvent *contextMouse(NSEventType kind, NSPoint point) {
    return [NSEvent mouseEventWithType:kind location:point modifierFlags:0 timestamp:now
        windowNumber:[window windowNumber] context:nil eventNumber:1 clickCount:1 pressure:1];
}

static void scrollContext(void) {
    NSView *root = [window contentView];
    ContextSample *sample = [[[ContextSample alloc] initWithFrame:[root bounds]] autorelease];
    [root addSubview:sample];
    [window makeFirstResponder:sample];
    chosen = 0;
    [NSApp sendEvent:contextMouse(NSRightMouseDown,NSMakePoint(40,460))];
    NSView *overlay = [[root subviews] lastObject];
    NSView<LMAccessibleCollection> *pane = [[overlay subviews] lastObject];
    NSCAssert([pane lumenTouchScrollAxes] == 1 && [pane lumenDefersTouchClick], @"An overflowing context pane scrolls");
    NSRect before = [pane lumenAccessibilityFrameAtIndex:5];
    NSPoint point = [pane convertPoint:NSMakePoint(NSMidX(before),NSMidY(before)) toView:nil];
    picture(@"context-before");
    MenuScrollEvent *event = [[[MenuScrollEvent alloc] init] autorelease];
    event->location = point;
    event->delta = -11.5;
    [NSApp sendEvent:event];
    NSCAssert(NSMinY([pane lumenAccessibilityFrameAtIndex:5]) == NSMinY(before)-11.5,
              @"Context rows move with the finger");
    event->momentum = YES;
    event->delta = -32;
    [NSApp sendEvent:event];
    NSCAssert(NSMinY([pane lumenAccessibilityFrameAtIndex:5]) == NSMinY(before)-43.5,
              @"The context pane receives coasting events");
    picture(@"context-after");
    [NSApp sendEvent:contextMouse(NSLeftMouseUp,point)];
    NSCAssert(chosen == 0 && [overlay superview] == root, @"A release alone leaves the menu open");
    [NSApp sendEvent:contextMouse(NSLeftMouseDown,point)];
    event->momentum = NO;
    event->wheel = YES;
    event->delta = 1;
    [NSApp sendEvent:event];
    NSCAssert(NSMinY([pane lumenAccessibilityFrameAtIndex:5]) > NSMinY(before)-43.5, @"The context wheel still scrolls");
    [NSApp sendEvent:contextMouse(NSLeftMouseUp,point)];
    NSCAssert(chosen == 0 && [overlay superview] == root, @"A scroll cancels a pending command");
    [NSApp sendEvent:contextMouse(NSLeftMouseDown,point)];
    [NSApp sendEvent:contextMouse(NSLeftMouseUp,point)];
    NSCAssert(chosen == 1 && ![overlay superview], @"An ordinary click still chooses");
    [sample removeFromSuperview];
}

static void appearance(NSString *mode) {
    NSString *path = [[[[NSProcessInfo processInfo] environment] objectForKey:@"XDG_RUNTIME_DIR"]
        stringByAppendingPathComponent:@"lumen-appearance"];
    [[mode stringByAppendingString:@" 1766D8 0\n"] writeToFile:path atomically:YES encoding:NSUTF8StringEncoding error:NULL];
    LMAppearanceRefresh();
    NSCAssert(LMPaletteCurrent().dark == [mode isEqual:@"dark"], @"It is %@", mode);
}
static LMChoice *control(Class kind, NSRect frame, NSArray *titles) {
    LMChoice *choice = [[[kind alloc] initWithFrame:frame pullsDown:NO] autorelease];
    [[choice menu] setAutoenablesItems:NO];
    [choice addItemsWithTitles:titles];
    [choice setToolTip:@"Language"];
    [[window contentView] addSubview:choice];
    return choice;
}

static void rules(void) {
    NSCAssert([LMFindFold(@"ÅLAND Straße Łódź Øslo") isEqual:@"aland strasse lodz oslo"], @"Fold: %@", LMFindFold(@"ÅLAND Straße Łódź Øslo"));
    NSCAssert(LMFindRankOf(@"greek", @"gre") == LMFindStart && LMFindRankOf(@"chinese (simplified)", @"sim") == LMFindWord &&
        LMFindRankOf(@"norwegian", @"way") == LMFindNone && LMFindRankOf(@"norwegian", @"weg") == LMFindInside &&
        LMFindRankOf(@"norwegian", @"") == LMFindNone, @"Ranks");
    NSCAssert(!LMFindText(press('s', nil, NSCommandKeyMask)) && !LMFindText(press(NSUpArrowFunctionKey, nil, 0)) &&
        !LMFindText(press('\t', nil, 0)) && !LMFindText(press(127, nil, 0)) && [LMFindText(press(0xe9, nil, 0)) isEqual:@"é"], @"What is text");
}

static void shortList(Listener *listener) {
    Host *root = (Host *)[window contentView];
    LMChoice *choice = control([LMChoice class], NSMakeRect(20, 20, 200, 32),
        words("Danish|English|Georgian|German|Greek|New Greek|New Zealand|Newari|Élan|Swedish"));
    [choice setTarget:listener]; [choice setAction:@selector(chose:)];
    [[choice itemAtIndex:2] setEnabled:NO];
    [window makeFirstResponder:choice];

    // The closed control: Escape and commands go on, a letter opens and counts.
    key(27);
    [choice keyDown:press('s', nil, NSCommandKeyMask)];
    NSCAssert(![choice accessibilityExpanded] && [root->passed isEqual:@"\033s"], @"Keys that are not the list's went on: %@", root->passed);
    type(@"gre");
    NSCAssert(![list() isSearchable], @"A short list has no field");
    at(@"Greek", "Three letters typed on the closed control");
    key('\r');
    NSCAssert([[choice titleOfSelectedItem] isEqual:@"Greek"] && chosen == 1 && [window firstResponder] == choice, @"Return takes it");

    rest(); key(' ');
    at(@"Greek", "Space opens at the chosen one");
    type(@"g"); at(@"German", "One letter goes on from the highlight, past the end and an unavailable item");
    type(@"g"); at(@"Greek", "The same letter goes on to the next");
    type(@"g"); at(@"German", "and around");
    rest(); type(@"new"); at(@"New Greek", "Letters add up");
    type(@" z"); at(@"New Zealand", "Space goes on with the name");
    key(127); at(@"New Zealand", "Backspace takes a letter back and stays where that still leads");
    type(@"g"); at(@"New Greek", "so the next letter counts from there");
    type(@"qq"); at(@"New Greek", "Letters that lead nowhere leave the highlight");
    rest(); type(@"SW"); at(@"Swedish", "Capitals are the same letters");
    rest(); type(@"ela"); at(@"Élan", "and so are accents");
    rest(); type(@"zea"); at(@"New Zealand", "A later word, when no name begins so");
    rest(); type(@"geo"); at(@"German", "An unavailable item is passed over");
    rest(); key(' '); key(127); at(@"German", "Space and Backspace do nothing by themselves");
    NSCAssert([choice accessibilityExpanded], @"and the list stays");
    NSCAssert([list() lumenTextInputPurpose] == -1, @"A short list asks for no keyboard");
    key(27);
    NSCAssert([[choice titleOfSelectedItem] isEqual:@"Greek"] && chosen == 1, @"Escape changes nothing");
    [choice removeFromSuperview];
}

static NSArray *languages(void) {
    return words("All Languages|Albanian|Arabic|Armenian|Basque|Bengali|Bulgarian|Catalan|Chinese (Simplified)|Chinese (Traditional)|"
        "Croatian|Czech|Danish|Dutch|English|Estonian|Finnish|French|Galician|Georgian|German|Greek|Hebrew|Hindi|Hungarian|Icelandic|"
        "Irish|Italian|Japanese|Norwegian Bokmål|Norwegian Nynorsk|Portuguese|Scottish Gaelic|Serbian|Slovak|Slovenian|Somali|Spanish|Swahili|Swedish");
}
static LMChoice *longControl(Class kind, NSRect frame, Listener *listener) {
    LMChoice *choice = control(kind, frame, languages());
    for (NSInteger i = 1; i < [choice numberOfItems]; i++)
        [[choice itemAtIndex:i] setRepresentedObject:[NSString stringWithFormat:@"%ld", (long)(i * 7 % 60 + 1)]];
    [choice setShowsNotes:YES];
    [choice setTarget:listener]; [choice setAction:@selector(chose:)];
    [choice selectItemWithTitle:@"Greek"];
    [window makeFirstResponder:choice];
    return choice;
}

static void scrollList(Listener *listener) {
    LMChoice *choice = longControl([LMChoice class], NSMakeRect(20, 20, 240, 32), listener);
    chosen = 0;
    key(' ');
    LMChoiceMenu *open = list();
    NSUInteger selected = [open lumenAccessibilityFocusIndex];
    NSRect before = [open lumenAccessibilityFrameAtIndex:selected];
    NSPoint point = NSMakePoint(NSMidX(before),NSMidY(before));
    MenuScrollEvent *event = [[[MenuScrollEvent alloc] init] autorelease];
    event->location = [open convertPoint:point toView:nil];
    NSCAssert([open lumenTouchScrollAxes] == 1 && [open lumenDefersTouchClick], @"The backend defers taps on the scrolling menu");
    picture(@"scroll-before");
    event->delta = -3.5;
    [open scrollWheel:event];
    NSCAssert(NSMinY([open lumenAccessibilityFrameAtIndex:selected]) == NSMinY(before)-3.5,
              @"Even a small finger movement scrolls in surface units");
    NSCAssert(LMValidateScrollMomentumTarget(window,open,event->location), @"The open menu owns momentum");
    event->momentum = YES;
    event->delta = -44;
    [open scrollWheel:event];
    NSCAssert(NSMinY([open lumenAccessibilityFrameAtIndex:selected]) == NSMinY(before)-47.5 &&
              chosen == 0 && [choice accessibilityExpanded], @"Momentum moves the menu without choosing");
    picture(@"scroll-after");
    event->momentum = NO;
    event->wheel = YES;
    event->delta = 1;
    [open scrollWheel:event];
    NSCAssert(NSMinY([open lumenAccessibilityFrameAtIndex:selected]) > NSMinY(before)-47.5, @"The wheel still moves one row");
    key(NSEndFunctionKey);
    key('\r');
    NSCAssert(chosen == 1 && [[choice titleOfSelectedItem] isEqual:@"Swedish"], @"End and Return still choose the last row");
    [choice removeFromSuperview];
}

static void longList(Listener *listener) {
    LMChoice *choice = longControl([LMChoice class], NSMakeRect(20, 20, 240, 32), listener);
    [[choice itemWithTitle:@"Slovak"] setEnabled:NO];
    chosen = 0;
    rest(); key(' ');
    LMChoiceMenu *open = list();
    NSCAssert([open isSearchable] && [[open accessibilityLabel] isEqual:@"Language, type to search"], @"A long list has a field and says so");
    at(@"Greek, 28", "It opens at the chosen one");
    NSUInteger resting = [open lumenAccessibilityFocusIndex];
    NSRect box = whole(), greek = [open lumenAccessibilityFrameAtIndex:resting];
    picture(@"long");
    [said removeAllObjects];
    type(@"s");
    NSArray *s = shown();
    NSCAssert([s count] == 9 && [[s objectAtIndex:0] hasPrefix:@"Chinese (Simplified)"], @"What begins with S, in the list's order: %@", s);
    at([open lumenAccessibilityLabelAtIndex:1], "The highlight goes to a name that begins so before one with a later word");
    NSCAssert([[said lastObject] isEqual:@"9 matches"], @"Said: %@", said);
    NSCAssert(NSMinX(whole()) == NSMinX(box) && NSMinY(whole()) == NSMinY(box) && NSWidth(whole()) == NSWidth(box), @"The rows stay where they were");
    type(@"lo");
    NSCAssert([shown() count] == 2 && [lit() hasPrefix:@"Slovenian"], @"An unavailable match is shown and not highlighted: %@", shown());
    NSCAssert([[open accessibilityLabel] isEqual:@"Language, search: slo, 2 matches"], @"Name: %@", [open accessibilityLabel]);
    picture(@"filtered");
    key(NSUpArrowFunctionKey); NSCAssert([lit() hasPrefix:@"Slovenian"], @"The arrows pass it over");
    key(127); key(127);
    NSCAssert([[open query] isEqual:@"s"] && [shown() count] == 9, @"Backspace widens the search");
    // A search has no time limit.
    rest(); type(@"ca");
    NSCAssert([[open query] isEqual:@"sca"] && [[said lastObject] isEqual:@"No matches"] && ![shown() count], @"A pause does not end a search");
    NSCAssert(!lit() && [open lumenAccessibilityFocusIndex] == NSNotFound && ![[open lumenAccessibilitySelection] count], @"Nothing is highlighted");
    picture(@"none");
    key('\r'); key(NSDownArrowFunctionKey); key(NSPageDownFunctionKey);
    [open scrollWheel:[NSEvent mouseEventWithType:NSScrollWheel location:NSZeroPoint modifierFlags:0 timestamp:0 windowNumber:0 context:nil eventNumber:0 clickCount:0 pressure:0]];
    NSCAssert([choice accessibilityExpanded] && !chosen, @"and Return takes nothing");
    key(27);
    NSCAssert([choice accessibilityExpanded] && ![[open query] length] && [open lumenAccessibilityFocusIndex] == resting &&
        NSEqualRects(greek, [open lumenAccessibilityFrameAtIndex:resting]), @"Escape first gives the whole list back as it was");
    NSCAssert([[said lastObject] isEqual:@"All 40 shown"], @"Said: %@", said);
    key(' ');
    NSCAssert(![[open query] length], @"A search does not begin with a space");
    type(@"norwegian b");
    NSCAssert([[open query] isEqual:@"norwegian b"] && [shown() count] == 1, @"Space is part of a name");
    key(27); type(@"weg");
    NSCAssert([shown() count] == 2, @"Letters inside a word, when no word begins so");
    key(27); type(@"gre");
    NSCAssert([open lumenAccessibilityMenuItemAtIndex:0] == [choice selectedItem] && [[open lumenAccessibilityMenuItemAtIndex:0] state] == NSOnState,
        @"The check mark stays on the chosen one");
    key(27); type(@"swe"); key('\r');
    NSCAssert([[choice titleOfSelectedItem] isEqual:@"Swedish"] && chosen == 1 && [window firstResponder] == choice, @"Return takes the filtered item");

    // From the closed control, all of it at once.
    [choice selectItemWithTitle:@"Greek"];
    type(@"fre"); open = list();
    NSCAssert([[open query] isEqual:@"fre"] && [lit() hasPrefix:@"French"], @"Letters on the closed control are the search");
    // The pointer: the row under it, the space below, the field and its clear button.
    NSRect row = [open lumenAccessibilityFrameAtIndex:0];
    [open mouseDown:mouse(NSLeftMouseDown, NSMakePoint(NSMidX(row), NSMaxY(row) + 60))];
    NSCAssert([choice accessibilityExpanded], @"The empty part of the list is still the list");
    [open lumenInsertCommittedText:@"n"];
    NSCAssert([[open query] isEqual:@"fren"], @"An input method writes in the search");
    [open mouseDown:mouse(NSLeftMouseDown, NSMakePoint(NSMaxX(row) - 14, NSMinY(row) - 20))];
    NSCAssert(![[open query] length] && [choice accessibilityExpanded] && [open lumenTextInputPurpose] == 0, @"The button clears, and the field asks for a keyboard");
    type(@"span"); row = [open lumenAccessibilityFrameAtIndex:0];
    [open mouseMoved:mouse(NSMouseMoved, NSMakePoint(NSMidX(row), NSMidY(row)))];
    [open mouseDown:mouse(NSLeftMouseDown, NSMakePoint(NSMidX(row), NSMidY(row)))];
    NSCAssert([[choice titleOfSelectedItem] isEqual:@"Spanish"] && chosen == 2, @"A click takes the filtered item");

    // Assistive technology.
    rest(); type(@"ger"); open = list();
    NSCAssert([open lumenAccessibilityActivateAtIndex:0] && [[choice titleOfSelectedItem] isEqual:@"German"], @"Activate a filtered item");

    // The app fills the control again while someone searches.
    type(@"s"); open = list();
    [choice removeAllItems];
    [choice addItemsWithTitles:words("All Languages|Spanish|Swedish")];
    [window display];
    NSCAssert([shown() count] == 2 && [[lit() substringToIndex:7] isEqual:@"Spanish"], @"New items, same search: %@", shown());
    key(27); key(27);

    // The window shrinks for the on-screen keyboard after a touch on the field, and the list stays with its search.
    [choice removeFromSuperview];
    choice = longControl([LMChoice class], NSMakeRect(20, 20, 240, 32), listener);
    [choice mouseDown:nil]; open = list();
    row = whole();
    [open mouseDown:mouse(NSLeftMouseDown, NSMakePoint(NSMidX(row), NSMinY(row) - 20))];
    type(@"s");
    NSSize size = [[window contentView] bounds].size;
    [window setContentSize:NSMakeSize(size.width, 300)];
    [[NSRunLoop currentRunLoop] runUntilDate:[NSDate dateWithTimeIntervalSinceNow:.05]];
    NSCAssert([choice accessibilityExpanded] && [[open query] isEqual:@"s"] && NSMaxY(whole()) <= 300, @"Stays, and fits");
    [open finish:NO];
    [choice mouseDown:nil];
    [window setContentSize:size];
    NSCAssert(![choice accessibilityExpanded], @"Without the field, a resize closes it as before");
    [choice removeFromSuperview];
}

// A closed control that is mirrored is the other one's mirror image: its arrows are in their badge and not on the title.
static NSBitmapImageRep *closed(Class kind, NSString *title) {
    LMChoice *choice = control(kind, NSMakeRect(20, 20, 120, 32), [NSArray arrayWithObject:title]);
    [window display];
    NSBitmapImageRep *rep = [choice bitmapImageRepForCachingDisplayInRect:[choice bounds]];
    [choice cacheDisplayInRect:[choice bounds] toBitmapImageRep:rep];
    picture([[kind description] stringByAppendingString:[title isEqual:@" "] ? @"-arrows" : @"-closed"]);
    [choice removeFromSuperview];
    return rep;
}
static CGFloat gray(NSBitmapImageRep *rep, NSInteger x, NSInteger y) {
    return [[[rep colorAtX:x y:y] colorUsingColorSpaceName:NSCalibratedWhiteColorSpace] whiteComponent];
}
static void mirroredArrows(void) {
    closed([LMChoice class], @"Greek"); closed([Mirrored class], @"Greek");
    NSBitmapImageRep *plain = closed([LMChoice class], @" "), *mirrored = closed([Mirrored class], @" ");
    NSInteger wide = [plain pixelsWide], high = [plain pixelsHigh], ink = 0;
    CGFloat paper = gray(plain, wide - 9, high / 2);
    for (NSInteger x = 0; x < wide; x++) for (NSInteger y = 4; y < high - 4; y++) {
        CGFloat one = gray(plain, x, y), other = gray(mirrored, wide - 1 - x, y);
        if (x > wide - 24 && x < wide - 6 && fabs(one - paper) > .3) ink++;
        NSCAssert(fabs(one - other) < .25, @"Mirrored at %ld, %ld: %.2f and %.2f", (long)x, (long)y, one, other);
    }
    NSCAssert(ink > 8, @"The arrows are drawn: %ld", (long)ink);
}

// The list fits in the window from every edge, in both directions of reading and at 200% text.
static void edges(Listener *listener) {
    NSSize area = [[window contentView] bounds].size;
    for (int scale=1; scale<=2; scale++) {
        LMChoice *actions=control(scale==1 ? [LMChoice class] : [Mirrored class],
            NSMakeRect(area.width-44,20,32,32),[NSArray arrayWithObjects:@"Share…",@"Move to Trash",nil]);
        [actions setFont:LMFont(LMTypeLabelSize*scale,NO)];
        [actions accessibilityPerformPress];
        NSRect rows=whole();
        CGFloat title=ceil([LMFont(13*scale,YES) widthOfString:@"Move to Trash"]);
        NSCAssert(NSWidth(rows)+8>=title+43*scale+2 && NSContainsRect([list() bounds],rows),
            @"The widest command fits at the window edge");
        [list() finish:NO];
        [actions removeFromSuperview];
    }
    struct { NSString *name; Class kind; NSRect frame; CGFloat text; } all[] = {
        {@"bottom", [LMChoice class], NSMakeRect(area.width - 110, area.height - 40, 100, 32), 14},
        {@"mirrored", [Mirrored class], NSMakeRect(area.width - 110, 20, 100, 32), 14},
        {@"large", [LMChoice class], NSMakeRect(20, 20, 420, 56), 28},
        {@"large-bottom", [Mirrored class], NSMakeRect(20, area.height - 64, 420, 56), 28},
    };
    for (size_t i = 0; i < sizeof(all) / sizeof(all[0]); i++) {
        LMChoice *choice = longControl(all[i].kind, all[i].frame, listener);
        [choice setFont:LMFont(all[i].text, NO)];
        rest(); key(' ');
        NSRect before = whole();
        NSCAssert([list() isSearchable] && NSContainsRect(NSInsetRect([list() bounds], 4, 4), before), @"%@ fits", all[i].name);
        NSCAssert(NSHeight([list() lumenAccessibilityFrameAtIndex:[list() lumenAccessibilityFocusIndex]]) == (all[i].text > 20 ? 62 : 31), @"%@ row", all[i].name);
        type(@"nor");
        NSCAssert(NSMinY(whole()) == NSMinY(before) && NSMinX(whole()) == NSMinX(before), @"%@ stays in place", all[i].name);
        picture(all[i].name);
        [list() finish:NO];
        [choice removeFromSuperview];
    }
    // No room for a field: the rows keep it, and typing still finds.
    [window setContentSize:NSMakeSize(area.width, 150)];
    LMChoice *choice = longControl([LMChoice class], NSMakeRect(20, 10, 240, 32), listener);
    rest(); key(' '); type(@"swe");
    NSCAssert(![list() isSearchable] && [lit() hasPrefix:@"Swedish"], @"In a very low window letters add up");
    [list() finish:NO];
    [choice removeFromSuperview];
    [window setContentSize:area];
}

static void threshold(void) {
    NSMutableArray *some = [NSMutableArray array];
    for (int i = 0; i < LMLayoutChoiceSearch; i++) [some addObject:[NSString stringWithFormat:@"Item %d", i]];
    LMChoice *choice = control([LMChoice class], NSMakeRect(20, 20, 200, 32), some);
    [choice mouseDown:nil]; NSCAssert(![list() isSearchable], @"%d items: no field", LMLayoutChoiceSearch);
    [list() finish:NO];
    [choice addItemWithTitle:@"One more"];
    [choice mouseDown:nil]; NSCAssert([list() isSearchable], @"One more: a field");
    [list() finish:NO];
    [choice removeFromSuperview];
}

static void rowList(void) {
    Host *root = (Host *)[window contentView];
    Names *rows = [[[Names alloc] initWithFrame:NSMakeRect(0, 0, 200, 300)] autorelease];
    rows->names = words("Avery Morgan|Maya Lin|Morgan Lee|Mary Ann Fox");
    [root addSubview:rows];
    [rows publishRows:words("a|b|c|d") selected:@"a"];
    [window makeFirstResponder:rows];
    [root->passed setString:@""];
    type(@"mo ");
    NSCAssert([root->passed isEqual:@"mo "] && !rows->picked, @"A list that names nothing leaves the letters alone");
    rows->finds = YES;
    [root->passed setString:@""];
    rest(); type(@"/"); type(@"mor"); NSCAssert(rows->picked == 2 && [rows focusedRow] == 2, @"A name before a later word");
    rest(); type(@"mary a"); NSCAssert(rows->picked == 3, @"With a space");
    rest(); type(@" "); NSCAssert([root->passed isEqual:@"/ "], @"Its commands stay: %@", root->passed);
    // Rows that can't be chosen, also the first one, are passed over. One that has the focus only is still found.
    [rows removeFromSuperview];
    rows = [[[Names alloc] initWithFrame:NSMakeRect(0, 0, 200, 300)] autorelease];
    rows->names = [NSArray arrayWithObjects:[NSNull null], @"Beta", [NSNull null], @"Alpha", nil];
    rows->finds = YES;
    [root addSubview:rows];
    [rows publishRows:words("a|b|c|d") selected:nil];
    [rows lumenAccessibilityFocusAtIndex:0];
    rest(); type(@"alp"); NSCAssert(rows->picked == 3, @"Past a heading");
    [rows lumenAccessibilityFocusAtIndex:1]; rows->picked = 0;
    rest(); type(@"z"); NSCAssert(!rows->picked && [rows focusedRow] == 1, @"No match chooses nothing");
    rest(); type(@"b"); NSCAssert(rows->picked == 1, @"The row with the focus");
    [rows removeFromSuperview];
}

int main(void) {
    NSAutoreleasePool *pool = [NSAutoreleasePool new];
    [NSApplication sharedApplication];
    said = [NSMutableArray new];
    Listener *listener = [Listener new];
    window = [[NSWindow alloc] initWithContentRect:NSMakeRect(0, 0, 560, 560) styleMask:NSTitledWindowMask
        backing:NSBackingStoreBuffered defer:NO];
    [window setReleasedWhenClosed:NO];
    Host *root = [[[Host alloc] initWithFrame:NSMakeRect(0, 0, 560, 560)] autorelease];
    root->passed = [NSMutableString new];
    [window setContentView:root];
    [window orderFront:nil];
    rules();
    shortList(listener);
    threshold();
    mirroredArrows();
    rowList();
    scrollList(listener);
    scrollContext();
    longList(listener);
    edges(listener);
    // Nothing in the list moves by itself, so Reduce Motion changes nothing. The same in the dark.
    [[NSUserDefaults standardUserDefaults] setBool:YES forKey:@"LumenReducedMotion"];
    appearance(@"dark");
    LMChoice *choice = longControl([LMChoice class], NSMakeRect(20, 20, 240, 32), listener);
    rest(); key(' '); picture(@"long-dark"); type(@"s"); picture(@"filtered-dark");
    NSCAssert([shown() count] == 9, @"The same with Reduce Motion");
    key('\r');
    [choice removeFromSuperview];
    [[NSUserDefaults standardUserDefaults] removeObjectForKey:@"LumenReducedMotion"];
    appearance(@"light");
    [window close];
    [pool drain];
    puts("LumenKit type to find passed: letters, long lists, pointer, names, edges and row lists");
    return 0;
}
