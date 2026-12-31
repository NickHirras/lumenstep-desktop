// SPDX-License-Identifier: GPL-2.0-or-later
// Native LumenKit On-Screen Keyboard (ChromeOS desktop/portrait + Gboard compact
// & floating mini-keyboard, a row of extra keys, glide swipe trail, long-press
// digits/accents, spacebar cursor slide, Emoji picker, and Voice Dictation pill).

@interface NSView (LumenOSKTouch)
- (BOOL)lumenAcceptsMultiTouch;
- (void)lumenTouchDown:(int)touchID point:(NSPoint)pt time:(NSTimeInterval)ts;
- (void)lumenTouchMoved:(int)touchID point:(NSPoint)pt time:(NSTimeInterval)ts;
- (void)lumenTouchUp:(int)touchID point:(NSPoint)pt time:(NSTimeInterval)ts;
- (void)lumenTouchCancelled;
@end

enum { OSKSwipePoints = 96 };

@interface OSKKey : NSObject {
@public
    NSString *keyId;
    NSString *label;
    NSString *altLabel;      // tiny top-right digit/symbol hint
    NSString *emitKey;       // XKB key name or single character
    NSString *modName;       // @"shift", @"caps", @"ctrl", @"alt", @"super", @"fn"
    NSString *kind;          // @"char", @"mod", @"action", @"back", @"space", @"layer", @"hide", @"emoji"
    NSRect rect;
    BOOL accent;
    BOOL active;
    BOOL locked;
    BOOL pressed;
    NSArray *longPressItems;
    LMSpring radiusSpring;
    LMSpring scaleSpring;
    double radiusVal;
    double scaleVal;
}
@end

@implementation OSKKey
- (void)dealloc {
    [keyId release];
    [label release];
    [altLabel release];
    [emitKey release];
    [modName release];
    [kind release];
    [longPressItems release];
    [super dealloc];
}
@end

@interface OSKTouchState : NSObject {
@public
    int touchId;
    OSKKey *downKey;
    NSString *downHitId;     // toolbar/candidate/emoji/tab hit ID
    NSPoint startPt;
    NSPoint lastPt;
    NSTimeInterval startTime;
    BOOL swiping;
    BOOL spaceSliding;
    BOOL wordDeleting;
    BOOL popupActive;
    int popupIndex;
    CGFloat spaceAccum;
    NSMutableArray *swipeSamples; // NSValue(NSPoint)
    NSTimer *longPressTimer;
    NSTimer *repeatTimer;
}
@end

@implementation OSKTouchState
- (id)init {
    if ((self = [super init])) {
        swipeSamples = [NSMutableArray new];
        popupIndex = -1;
    }
    return self;
}
- (void)cancelTimers {
    if (longPressTimer) { [longPressTimer invalidate]; longPressTimer = nil; }
    if (repeatTimer) { [repeatTimer invalidate]; repeatTimer = nil; }
}
- (void)dealloc {
    [self cancelTimers];
    [downKey release];
    [downHitId release];
    [swipeSamples release];
    [super dealloc];
}
@end

static NSArray *oskAltCharsFor(NSString *ch) {
    static NSDictionary *table = nil;
    if (!table) {
        table = [[NSDictionary alloc] initWithObjectsAndKeys:
            [NSArray arrayWithObjects:@"1", nil], @"q",
            [NSArray arrayWithObjects:@"2", nil], @"w",
            [NSArray arrayWithObjects:@"3", @"\u00e8", @"\u00e9", @"\u00ea", @"\u00eb", @"\u0113", nil], @"e",
            [NSArray arrayWithObjects:@"4", nil], @"r",
            [NSArray arrayWithObjects:@"5", nil], @"t",
            [NSArray arrayWithObjects:@"6", @"\u00fd", nil], @"y",
            [NSArray arrayWithObjects:@"7", @"\u00f9", @"\u00fa", @"\u00fb", @"\u00fc", @"\u016b", nil], @"u",
            [NSArray arrayWithObjects:@"8", @"\u00ec", @"\u00ed", @"\u00ee", @"\u00ef", @"\u012b", nil], @"i",
            [NSArray arrayWithObjects:@"9", @"\u00f2", @"\u00f3", @"\u00f4", @"\u00f6", @"\u0153", @"\u00f5", @"\u00f8", nil], @"o",
            [NSArray arrayWithObjects:@"0", nil], @"p",
            [NSArray arrayWithObjects:@"\u00e0", @"\u00e1", @"\u00e2", @"\u00e4", @"\u00e6", @"\u00e3", @"\u00e5", @"\u0101", nil], @"a",
            [NSArray arrayWithObjects:@"\u00df", @"\u015b", @"\u0161", nil], @"s",
            [NSArray arrayWithObjects:@"\u00f1", @"\u0144", nil], @"n",
            [NSArray arrayWithObjects:@"\u00e7", @"\u0107", @"\u010d", nil], @"c",
            [NSArray arrayWithObjects:@"\u2026", @"/", @":", @";", @"!", @"?", nil], @".",
            [NSArray arrayWithObjects:@"-", @"_", nil], @",",
            nil];
    }
    return [table objectForKey:[ch lowercaseString]];
}

static NSString *oskTopHintFor(NSString *ch) {
    static NSDictionary *hints = nil;
    if (!hints) {
        hints = [[NSDictionary alloc] initWithObjectsAndKeys:
            @"1", @"q", @"2", @"w", @"3", @"e", @"4", @"r", @"5", @"t",
            @"6", @"y", @"7", @"u", @"8", @"i", @"9", @"o", @"0", @"p",
            nil];
    }
    return [hints objectForKey:[ch lowercaseString]];
}

static NSArray *oskEmojiCategories(void) {
    static NSArray *cats = nil;
    if (!cats) {
        cats = [[NSArray alloc] initWithObjects:
            [NSDictionary dictionaryWithObjectsAndKeys:
                @"Smileys", @"name",
                [NSArray arrayWithObjects:
                    @"\U0001F600", @"\U0001F603", @"\U0001F604", @"\U0001F601", @"\U0001F606", @"\U0001F605", @"\U0001F602", @"\U0001F923",
                    @"\U0001F60A", @"\U0001F642", @"\U0001F609", @"\U0001F60D", @"\U0001F970", @"\U0001F618", @"\U0001F60E", @"\U0001F914",
                    @"\U0001F928", @"\U0001F610", @"\U0001F644", @"\U0001F62E", @"\U0001F622", @"\U0001F62D", @"\U0001F634", @"\U0001F973",
                    nil], @"items", nil],
            [NSDictionary dictionaryWithObjectsAndKeys:
                @"Hands", @"name",
                [NSArray arrayWithObjects:
                    @"\U0001F44D", @"\U0001F44E", @"\U0001F44C", @"\U0001F90C", @"\u270C\uFE0F", @"\U0001F91E", @"\U0001F44F", @"\U0001F64C",
                    @"\U0001F64F", @"\U0001F44B", @"\U0001F91D", @"\U0001F4AA", @"\u2764\uFE0F", @"\U0001F9E1", @"\U0001F49B", @"\U0001F49A",
                    @"\U0001F499", @"\U0001F49C", @"\U0001F525", @"\u2728", @"\u2B50", @"\U0001F389", @"\U0001F4AF", @"\u2705",
                    nil], @"items", nil],
            [NSDictionary dictionaryWithObjectsAndKeys:
                @"Tech", @"name",
                [NSArray arrayWithObjects:
                    @"\U0001F4BB", @"\U0001F5A5\uFE0F", @"\u2328\uFE0F", @"\U0001F4F1", @"\U0001F50B", @"\U0001F50C", @"\U0001F4C1", @"\U0001F4C4",
                    @"\U0001F4DD", @"\U0001F4CE", @"\U0001F512", @"\U0001F511", @"\U0001F50D", @"\u2699\uFE0F", @"\U0001F6E0\uFE0F", @"\U0001F680",
                    @"\U0001F4A1", @"\U0001F4E7", @"\U0001F4C5", @"\u23F0", @"\U0001F3A7", @"\U0001F3A4", @"\U0001F4F7", @"\U0001F310",
                    nil], @"items", nil],
            [NSDictionary dictionaryWithObjectsAndKeys:
                @"Symbols", @"name",
                [NSArray arrayWithObjects:
                    @"\u2190", @"\u2191", @"\u2192", @"\u2193", @"\u2194", @"\u21A9", @"\u21E7", @"\u2318",
                    @"\u2325", @"\u2303", @"\u232B", @"\u23CE", @"\u2248", @"\u2260", @"\u2264", @"\u2265",
                    @"\u00B1", @"\u00D7", @"\u00F7", @"\u221E", @"\u20AC", @"\u00A3", @"\u00A5", @"\u00A9",
                    nil], @"items", nil],
            nil];
    }
    return cats;
}

static void oskDrawMicIcon(NSRect r, NSColor *color) {
    CGFloat cx = NSMidX(r), cy = NSMidY(r), s = MIN(NSWidth(r), NSHeight(r)) / 20.0;
    [color setStroke];
    NSBezierPath *p = [NSBezierPath bezierPath];
    [p setLineWidth:MAX(1.3, 1.65 * s)];
    [p setLineCapStyle:NSRoundLineCapStyle];
    [p setLineJoinStyle:NSRoundLineJoinStyle];
    [p appendBezierPathWithRoundedRect:NSMakeRect(cx - 2.6 * s, cy - 6.8 * s, 5.2 * s, 8.2 * s)
                               xRadius:2.6 * s yRadius:2.6 * s];
    [p appendBezierPathWithArcWithCenter:NSMakePoint(cx, cy - 0.8 * s) radius:4.9 * s
                              startAngle:15 endAngle:165 clockwise:NO];
    [p moveToPoint:NSMakePoint(cx, cy + 4.1 * s)];
    [p lineToPoint:NSMakePoint(cx, cy + 7.0 * s)];
    [p moveToPoint:NSMakePoint(cx - 3.2 * s, cy + 7.0 * s)];
    [p lineToPoint:NSMakePoint(cx + 3.2 * s, cy + 7.0 * s)];
    [p stroke];
}

static void oskDrawBackspaceIcon(NSRect r, NSColor *color) {
    CGFloat cx = NSMidX(r), cy = NSMidY(r), s = MIN(NSWidth(r), NSHeight(r)) / 20.0;
    [color setStroke];
    NSBezierPath *p = [NSBezierPath bezierPath];
    [p setLineWidth:MAX(1.3, 1.6 * s)];
    [p setLineCapStyle:NSRoundLineCapStyle];
    [p setLineJoinStyle:NSRoundLineJoinStyle];
    [p moveToPoint:NSMakePoint(cx - 8.2 * s, cy)];
    [p lineToPoint:NSMakePoint(cx - 3.6 * s, cy - 5.2 * s)];
    [p lineToPoint:NSMakePoint(cx + 7.5 * s, cy - 5.2 * s)];
    [p lineToPoint:NSMakePoint(cx + 7.5 * s, cy + 5.2 * s)];
    [p lineToPoint:NSMakePoint(cx - 3.6 * s, cy + 5.2 * s)];
    [p closePath];
    [p moveToPoint:NSMakePoint(cx - 0.6 * s, cy - 2.3 * s)];
    [p lineToPoint:NSMakePoint(cx + 4.0 * s, cy + 2.3 * s)];
    [p moveToPoint:NSMakePoint(cx + 4.0 * s, cy - 2.3 * s)];
    [p lineToPoint:NSMakePoint(cx - 0.6 * s, cy + 2.3 * s)];
    [p stroke];
}

static void oskDrawShiftIcon(NSRect r, NSColor *color, int shiftState) {
    CGFloat cx = NSMidX(r), cy = NSMidY(r), s = MIN(NSWidth(r), NSHeight(r)) / 20.0;
    NSBezierPath *p = [NSBezierPath bezierPath];
    [p setLineWidth:MAX(1.3, 1.6 * s)];
    [p setLineJoinStyle:NSRoundLineJoinStyle];
    [p setLineCapStyle:NSRoundLineCapStyle];
    [p moveToPoint:NSMakePoint(cx, cy - 6.8 * s)];
    [p lineToPoint:NSMakePoint(cx + 6.8 * s, cy + 0.5 * s)];
    [p lineToPoint:NSMakePoint(cx + 3.0 * s, cy + 0.5 * s)];
    [p lineToPoint:NSMakePoint(cx + 3.0 * s, cy + 5.4 * s)];
    [p lineToPoint:NSMakePoint(cx - 3.0 * s, cy + 5.4 * s)];
    [p lineToPoint:NSMakePoint(cx - 3.0 * s, cy + 0.5 * s)];
    [p lineToPoint:NSMakePoint(cx - 6.8 * s, cy + 0.5 * s)];
    [p closePath];
    if (shiftState > 0) {
        [color setFill];
        [p fill];
    }
    [color setStroke];
    [p stroke];
    if (shiftState == 2) {
        NSBezierPath *bar = [NSBezierPath bezierPath];
        [bar setLineWidth:MAX(1.5, 1.8 * s)];
        [bar setLineCapStyle:NSRoundLineCapStyle];
        [bar moveToPoint:NSMakePoint(cx - 3.6 * s, cy + 7.6 * s)];
        [bar lineToPoint:NSMakePoint(cx + 3.6 * s, cy + 7.6 * s)];
        [bar stroke];
    }
}

static void oskDrawEmojiIcon(NSRect r, NSColor *color) {
    CGFloat cx = NSMidX(r), cy = NSMidY(r), s = MIN(NSWidth(r), NSHeight(r)) / 20.0;
    [color setStroke];
    [color setFill];
    NSBezierPath *p = [NSBezierPath bezierPath];
    [p setLineWidth:MAX(1.25, 1.55 * s)];
    [p appendBezierPathWithOvalInRect:NSMakeRect(cx - 7.0 * s, cy - 7.0 * s, 14.0 * s, 14.0 * s)];
    [p stroke];
    [[NSBezierPath bezierPathWithOvalInRect:NSMakeRect(cx - 3.2 * s, cy - 2.9 * s, 1.9 * s, 1.9 * s)] fill];
    [[NSBezierPath bezierPathWithOvalInRect:NSMakeRect(cx + 1.3 * s, cy - 2.9 * s, 1.9 * s, 1.9 * s)] fill];
    NSBezierPath *smile = [NSBezierPath bezierPath];
    [smile setLineWidth:MAX(1.2, 1.45 * s)];
    [smile setLineCapStyle:NSRoundLineCapStyle];
    [smile appendBezierPathWithArcWithCenter:NSMakePoint(cx, cy + 0.5 * s) radius:4.0 * s
                                  startAngle:20 endAngle:160 clockwise:NO];
    [smile stroke];
}

static void oskDrawClipboardIcon(NSRect r, NSColor *color) {
    CGFloat cx = NSMidX(r), cy = NSMidY(r), s = MIN(NSWidth(r), NSHeight(r)) / 20.0;
    [color setStroke];
    NSBezierPath *p = [NSBezierPath bezierPath];
    [p setLineWidth:MAX(1.25, 1.55 * s)];
    [p appendBezierPathWithRoundedRect:NSMakeRect(cx - 5.5 * s, cy - 5.8 * s, 11.0 * s, 13.0 * s)
                               xRadius:1.8 * s yRadius:1.8 * s];
    [p moveToPoint:NSMakePoint(cx - 2.8 * s, cy - 0.6 * s)];
    [p lineToPoint:NSMakePoint(cx + 2.8 * s, cy - 0.6 * s)];
    [p moveToPoint:NSMakePoint(cx - 2.8 * s, cy + 2.9 * s)];
    [p lineToPoint:NSMakePoint(cx + 1.6 * s, cy + 2.9 * s)];
    [p stroke];
    [color setFill];
    [[NSBezierPath bezierPathWithRoundedRect:NSMakeRect(cx - 2.9 * s, cy - 7.3 * s, 5.8 * s, 2.8 * s)
                                     xRadius:1.2 * s yRadius:1.2 * s] fill];
}

static void oskDrawFloatIcon(NSRect r, NSColor *color, BOOL floating) {
    CGFloat cx = NSMidX(r), cy = NSMidY(r), s = MIN(NSWidth(r), NSHeight(r)) / 20.0;
    [color setStroke];
    NSBezierPath *outer = [NSBezierPath bezierPathWithRoundedRect:
        NSMakeRect(cx - 7.2 * s, cy - 5.6 * s, 14.4 * s, 11.2 * s) xRadius:1.8 * s yRadius:1.8 * s];
    [outer setLineWidth:MAX(1.25, 1.5 * s)];
    [outer stroke];
    [color setFill];
    NSRect inner = floating
        ? NSMakeRect(cx - 5.2 * s, cy + 1.0 * s, 10.4 * s, 3.0 * s)
        : NSMakeRect(cx + 0.5 * s, cy - 0.5 * s, 5.0 * s, 4.0 * s);
    [[NSBezierPath bezierPathWithRoundedRect:inner xRadius:1.0 * s yRadius:1.0 * s] fill];
}

static void oskDrawReturnIcon(NSRect r, NSColor *color) {
    CGFloat cx = NSMidX(r), cy = NSMidY(r), s = MIN(NSWidth(r), NSHeight(r)) / 20.0;
    [color setStroke];
    NSBezierPath *p = [NSBezierPath bezierPath];
    [p setLineWidth:MAX(1.4, 1.7 * s)];
    [p setLineCapStyle:NSRoundLineCapStyle];
    [p setLineJoinStyle:NSRoundLineJoinStyle];
    [p moveToPoint:NSMakePoint(cx + 6.5 * s, cy - 4.0 * s)];
    [p lineToPoint:NSMakePoint(cx + 6.5 * s, cy + 1.8 * s)];
    [p lineToPoint:NSMakePoint(cx - 6.0 * s, cy + 1.8 * s)];
    [p moveToPoint:NSMakePoint(cx - 2.6 * s, cy - 1.6 * s)];
    [p lineToPoint:NSMakePoint(cx - 6.2 * s, cy + 1.8 * s)];
    [p lineToPoint:NSMakePoint(cx - 2.6 * s, cy + 5.2 * s)];
    [p stroke];
}

@class OSKController;

@interface OSKView : NSView <LMAccessibleCollection> {
    OSKController *owner;
    NSDictionary *state;
    NSMutableArray *keys;
    NSMutableArray *toolbarHits; // dicts: id, label, rect, icon/text, active
    NSMutableDictionary *touches; // NSNumber(touchId) -> OSKTouchState
    NSMutableArray *trailSamples; // NSValue(NSPoint) for fading swipe ribbon
    NSString *layerPage; // @"alpha", @"sym1", @"sym2", @"emoji"
    int emojiCategory;
    BOOL floating;
    BOOL choosingKeyboard;
    BOOL compact;
    BOOL showModRow;
    BOOL fnActive;
    int shiftState;
    BOOL capsLock;
    int ctrlState;
    int altState;
    int superState;
    NSRect gridRect;
    NSDictionary *sentGeometry; // letter -> center last given to the word engine
    NSRect dragHandleRect;
    NSTimeInterval lastModTapTime;
    NSString *lastModTapName;
    BOOL draggingFloat;
    int floatDragTouchId;
    NSPoint floatDragStart;
    NSPoint floatOrigin;
    NSTimeInterval animRequested;
    NSTimeInterval lastTrailTime;
    NSUInteger a11yFocusIndex;
    CGFloat lastLayoutHeight;
}
- (id)initWithKeyboardController:(OSKController *)controller;
- (void)updateState:(NSDictionary *)msg;
- (void)rebuildKeys;
- (void)animateKey:(OSKKey *)key pressed:(BOOL)pressed;
- (void)sendGeometry:(NSString *)layoutCode;
- (CGFloat)preferredHeightForWidth:(CGFloat)width;
- (BOOL)isFloating;
@end

@interface OSKController : NSObject {
    LayerWindow *win;
    OSKView *view;
    NSSize room;
    NSString *activeOutput;
    BOOL floating;
    NSPoint position;
    int tabletClearance;
}
- (void)receive:(NSDictionary *)message room:(NSSize)size;
- (void)updateRoom:(NSSize)size onOutput:(NSString *)name;
- (void)close;
- (NSPoint)floatingOrigin;
- (void)placeFloatingAt:(NSPoint)origin commit:(BOOL)commit;
- (void)applyLayoutSize;
- (void)setTabletClearance:(int)clearance onOutput:(NSString *)name;
@end

static BOOL oskModeIs(NSDictionary *state, NSString *mode) {
    return [[state objectForKey:@"keyboardMode"] isEqual:mode];
}

static const int OSKPointerID = -1; // Wayland touch slots are nonnegative.

@implementation OSKView
- (id)initWithKeyboardController:(OSKController *)controller {
    if ((self = [super initWithFrame:NSMakeRect(0, 0, 960, 260)])) {
        owner = controller;
        keys = [NSMutableArray new];
        toolbarHits = [NSMutableArray new];
        touches = [NSMutableDictionary new];
        trailSamples = [NSMutableArray new];
        layerPage = @"alpha";
        floatDragTouchId = -1;
        a11yFocusIndex = NSNotFound;
    }
    return self;
}
- (void)dealloc {
    for (OSKTouchState *ts in [touches allValues]) [ts cancelTimers];
    [touches release];
    [keys release];
    [toolbarHits release];
    [trailSamples release];
    [sentGeometry release];
    [state release];
    [lastModTapName release];
    [super dealloc];
}
// The finger that is down never comes up in a window that has closed. Its
// timers keep this view alive, so a held Backspace would go on deleting.
- (void)cancelTouches {
    for (OSKTouchState *ts in [touches allValues]) {
        [ts cancelTimers];
        if (ts->downKey) [self animateKey:ts->downKey pressed:NO];
    }
    [touches removeAllObjects];
    draggingFloat = NO;
    floatDragTouchId = -1;
}
- (BOOL)isFlipped { return YES; }
- (BOOL)acceptsFirstResponder { return NO; }
- (BOOL)lumenAcceptsMultiTouch { return YES; }
- (BOOL)isFloating { return floating; }

- (BOOL)showsPasswordDigits {
    return number(state, @"passwordDigits") && [layerPage isEqual:@"alpha"] &&
        (oskModeIs(state, @"standard") || oskModeIs(state, @"full"));
}

- (CGFloat)preferredHeightForWidth:(CGFloat)width {
    BOOL isCompact = floating || width < 680.0;
    CGFloat keyH = isCompact ? LMSizeOskKeyCompact : LMSizeOskKeyHeight;
    CGFloat gap = LMSizeOskGap;
    CGFloat h = 4.0 + LMSizeOskToolbar + gap;
    if ([layerPage isEqual:@"emoji"]) {
        h += 38.0 + 3.0 * (keyH + gap) + (keyH - 4.0) + 12.0;
        if (floating) h += 20.0;
        return h;
    }
    if (showModRow) h += LMSizeOskModRow + gap;
    if (oskModeIs(state, @"full") || [self showsPasswordDigits]) h += keyH + gap;
    h += 4.0 * keyH + 3.0 * gap + 12.0; // bottom breathing room
    if (floating) h += 20.0; // drag handle footer
    return h;
}

- (void)updateState:(NSDictionary *)msg {
    BOOL prevMod = showModRow;
    BOOL prevFloat = floating;
    CGFloat prevH = [self preferredHeightForWidth:NSWidth([self bounds])];
    if (![[msg objectForKey:@"keyboardMode"] isEqual:[state objectForKey:@"keyboardMode"]] ||
        number(msg, @"focusGeneration") != number(state, @"focusGeneration") ||
        number(msg, @"sensitive") != number(state, @"sensitive")) {
        [self cancelTouches];
        layerPage = oskModeIs(msg, @"symbols") ? @"sym1" : @"alpha";
        choosingKeyboard = NO;
        [lastModTapName release];
        lastModTapName = nil;
    }
    [state release];
    state = [msg retain];
    floating = number(msg, @"floating") != 0;
    showModRow = number(msg, @"showModifiers") != 0;
    shiftState = number(msg, @"shift");
    capsLock = number(msg, @"caps") != 0;
    ctrlState = number(msg, @"ctrl");
    altState = number(msg, @"alt");
    superState = number(msg, @"super");
    fnActive = number(msg, @"fn") != 0;
    [self rebuildKeys];
    CGFloat newH = [self preferredHeightForWidth:NSWidth([self bounds])];
    if (prevMod != showModRow || prevFloat != floating || fabs(newH - prevH) > 0.5) {
        [owner applyLayoutSize];
    }
    [self setNeedsDisplay:YES];
    LMAccessibilityCollectionDidChange(self);
}

- (void)resizeSubviewsWithOldSize:(NSSize)oldSize {
    (void)oldSize;
    [self rebuildKeys];
}

- (OSKKey *)makeKeyId:(NSString *)kid label:(NSString *)lbl alt:(NSString *)alt
                 emit:(NSString *)emit mod:(NSString *)mod kind:(NSString *)kind
                 rect:(NSRect)r accent:(BOOL)acc active:(BOOL)act locked:(BOOL)lck {
    OSKKey *k = [[OSKKey new] autorelease];
    k->keyId = [kid copy];
    k->label = [lbl copy];
    k->altLabel = [alt copy];
    k->emitKey = [emit copy];
    k->modName = [mod copy];
    k->kind = [kind copy];
    k->rect = r;
    k->accent = acc;
    k->active = act;
    k->locked = lck;
    if ([kind isEqual:@"char"] && [emit length] == 1) {
        k->longPressItems = [oskAltCharsFor(emit) retain];
    }
    k->radiusVal = (act || lck) ? LMRadiusKeyPressed : LMRadiusKey;
    k->scaleVal = 1.0;
    k->radiusSpring = (LMSpring){.value = k->radiusVal, .destination = k->radiusVal};
    k->scaleSpring = (LMSpring){.value = 1.0, .destination = 1.0};
    return k;
}

- (void)addToolbarId:(NSString *)tid label:(NSString *)lbl rect:(NSRect)r active:(BOOL)act {
    [toolbarHits addObject:[NSDictionary dictionaryWithObjectsAndKeys:
        tid, @"id", lbl, @"label", [NSValue valueWithRect:r], @"rect",
        [NSNumber numberWithBool:act], @"active", nil]];
}

- (void)rebuildKeys {
    [keys removeAllObjects];
    [toolbarHits removeAllObjects];
    NSRect b = [self bounds];
    CGFloat w = NSWidth(b);
    if (w < 200) return;

    compact = floating || w < 680.0;
    CGFloat maxInner = compact ? w - 16.0 : MIN(w - 20.0, 1180.0);
    CGFloat x0 = floor((w - maxInner) * 0.5);
    CGFloat gap = LMSizeOskGap;
    CGFloat y = 4.0;

    // 1. Toolbar (42 logical units)
    CGFloat tbH = LMSizeOskToolbar - 6.0;
    CGFloat btnW = compact ? 34.0 : 38.0;
    CGFloat lx = x0;
    [self addToolbarId:@"tb:mods" label:@"Extra keys"
                  rect:NSMakeRect(lx, y, btnW, tbH) active:showModRow];
    lx += btnW + 4.0;
    [self addToolbarId:@"tb:emoji" label:[layerPage isEqual:@"emoji"] ? @"Letters" : @"Emoji and symbols"
                  rect:NSMakeRect(lx, y, btnW, tbH) active:[layerPage isEqual:@"emoji"]];
    lx += btnW + 4.0;
    BOOL privateField = number(state, @"sensitive") != 0;
    if (!privateField) {
        [self addToolbarId:@"tb:clipboard" label:@"Clipboard"
                      rect:NSMakeRect(lx, y, btnW, tbH) active:NO];
    }
    lx += btnW + 4.0;
    [self addToolbarId:@"tb:keyboard" label:@"Keyboard layout"
                  rect:NSMakeRect(lx, y, btnW, tbH) active:choosingKeyboard];
    lx += btnW + 8.0;

    CGFloat rx = x0 + maxInner;
    rx -= btnW;
    [self addToolbarId:@"tb:float" label:floating ? @"Dock keyboard" : @"Float keyboard"
                  rect:NSMakeRect(rx, y, btnW, tbH) active:floating];
    rx -= 4.0;
    if (number(state, @"layoutCount") > 1) {
        rx -= btnW;
        [self addToolbarId:@"tb:layout" label:@"Switch layout"
                      rect:NSMakeRect(rx, y, btnW, tbH) active:NO];
        rx -= 4.0;
    }
    rx -= btnW;
    if (!privateField) {
        [self addToolbarId:@"tb:mic" label:@"Voice dictation"
                      rect:NSMakeRect(rx, y, btnW, tbH) active:(number(state, @"dictationActive") != 0)];
    }
    rx -= 8.0;

    // Center 3-slot candidate bar (or Dictation green privacy pill)
    CGFloat cw = MAX(0.0, rx - lx);
    if (cw > 90.0 && !choosingKeyboard && ![layerPage isEqual:@"emoji"]) {
        BOOL dictActive = number(state, @"dictationActive") != 0;
        if (!dictActive && number(state, @"predictionsEnabled")) {
            NSArray *cands = [state objectForKey:@"candidates"];
            CGFloat slotW = floor(cw / 3.0);
            for (int i = 0; i < 3; i++) {
                NSString *word = (i < (int)[cands count]) ? [cands objectAtIndex:i] : @"";
                if (![word length]) continue;
                [self addToolbarId:[NSString stringWithFormat:@"cand:%d", i]
                             label:word
                              rect:NSMakeRect(lx + i * slotW, y, slotW, tbH)
                            active:(i == 1)];
            }
        }
    }
    y += LMSizeOskToolbar + gap;

    if (choosingKeyboard) {
        NSArray *choices = [NSArray arrayWithObjects:@"automatic", @"standard", @"numbers", @"phone", @"calculator", @"full", @"symbols", nil];
        NSArray *labels = [NSArray arrayWithObjects:@"Automatic", @"Standard", @"Numbers", @"Phone", @"Calculator", @"Full", @"Symbols", nil];
        NSString *choice = [state objectForKey:@"keyboardChoice"];
        BOOL pinned = number(state, @"keyboardPinned") != 0;
        CGFloat width = (maxInner - gap) / 2.0;
        CGFloat height = compact ? LMSizeOskKeyCompact : LMSizeOskKeyHeight;
        for (NSUInteger i = 0; i < [choices count]; i++) {
            NSString *mode = [choices objectAtIndex:i];
            [keys addObject:[self makeKeyId:[@"choice:" stringByAppendingString:mode]
                                      label:[labels objectAtIndex:i] alt:nil emit:mode mod:nil kind:@"choice"
                                       rect:NSMakeRect(x0 + (i % 2) * (width + gap),
                                                       y + (i / 2) * (height + gap), width, height)
                                     accent:NO active:[choice isEqual:mode] locked:NO]];
        }
        if (!privateField && (pinned || (choice && ![choice isEqual:@"automatic"]))) {
            [keys addObject:[self makeKeyId:@"choice:pin" label:pinned ? @"Unpin layout" : @"Pin layout"
                                        alt:nil emit:@"pin" mod:nil kind:@"choice"
                                       rect:NSMakeRect(x0 + width + gap, y + 3 * (height + gap), width, height)
                                     accent:NO active:pinned locked:NO]];
        }
        gridRect = NSZeroRect;
        dragHandleRect = floating ? NSMakeRect(x0, NSHeight(b) - 20.0, maxInner, 20.0) : NSZeroRect;
        return;
    }

    // 2. Emoji & Symbols view
    if ([layerPage isEqual:@"emoji"]) {
        NSArray *cats = oskEmojiCategories();
        CGFloat tabW = floor((maxInner - 64.0) / MAX(1, (int)[cats count]));
        for (int i = 0; i < (int)[cats count]; i++) {
            NSString *cname = [[cats objectAtIndex:i] objectForKey:@"name"];
            [self addToolbarId:[NSString stringWithFormat:@"ecat:%d", i] label:cname
                          rect:NSMakeRect(x0 + i * tabW, y, tabW - 4.0, 32.0)
                        active:(i == emojiCategory)];
        }
        [keys addObject:[self makeKeyId:@"k:abc" label:@"ABC" alt:nil emit:@"__alpha" mod:nil
                                   kind:@"layer" rect:NSMakeRect(x0 + maxInner - 58.0, y, 58.0, 32.0)
                                 accent:NO active:NO locked:NO]];
        y += 38.0;
        NSArray *items = [[cats objectAtIndex:emojiCategory % [cats count]] objectForKey:@"items"];
        int cols = 8;
        int rows = 3;
        CGFloat cellW = floor((maxInner - (cols - 1) * gap) / cols);
        CGFloat cellH = compact ? LMSizeOskKeyCompact : LMSizeOskKeyHeight;
        for (int i = 0; i < (int)[items count] && i < cols * rows; i++) {
            int r = i / cols, c = i % cols;
            NSString *em = [items objectAtIndex:i];
            NSRect kr = NSMakeRect(x0 + c * (cellW + gap), y + r * (cellH + gap), cellW, cellH);
            [keys addObject:[self makeKeyId:[NSString stringWithFormat:@"em:%d", i]
                                      label:em alt:nil emit:em mod:nil kind:@"emoji"
                                       rect:kr accent:NO active:NO locked:NO]];
        }
        y += rows * (cellH + gap);
        [keys addObject:[self makeKeyId:@"k:back" label:@"" alt:nil emit:@"BackSpace" mod:nil
                                   kind:@"back" rect:NSMakeRect(x0 + maxInner - 92.0, y, 92.0, cellH - 4.0)
                                 accent:NO active:NO locked:NO]];
        [keys addObject:[self makeKeyId:@"k:hide" label:@"" alt:nil emit:@"__hide" mod:nil
                                   kind:@"hide" rect:NSMakeRect(x0, y, 72.0, cellH - 4.0)
                                 accent:NO active:NO locked:NO]];
        gridRect = NSZeroRect;
        dragHandleRect = floating ? NSMakeRect(x0, NSHeight(b) - 20.0, maxInner, 20.0) : NSZeroRect;
        return;
    }

    // 3. Optional Linux Modifier & Navigation Row (38 logical units)
    if (showModRow) {
        NSArray *specs;
        if (fnActive) {
            specs = [NSArray arrayWithObjects:
                @"Esc|Escape", @"F1|F1", @"F2|F2", @"F3|F3", @"F4|F4", @"F5|F5", @"F6|F6",
                @"F7|F7", @"F8|F8", @"F9|F9", @"F10|F10", @"F11|F11", @"F12|F12",
                @"Del|Delete", @"Home|Home", @"End|End", @"PgU|Page_Up", @"PgD|Page_Down", nil];
        } else {
            specs = compact
                ? [NSArray arrayWithObjects:
                    @"Esc|Escape", @"Tab|Tab", @"Ctrl|@ctrl", @"Alt|@alt", @"Super|@super",
                    @"Caps|@caps", @"Fn|@fn", @"\u2190|Left", @"\u2193|Down", @"\u2191|Up", @"\u2192|Right", nil]
                : [NSArray arrayWithObjects:
                    @"Esc|Escape", @"Tab|Tab", @"Ctrl|@ctrl", @"Alt|@alt", @"Super|@super",
                    @"Caps|@caps", @"Fn|@fn", @"~|~", @"|||", @"-|-",
                    @"\u2190|Left", @"\u2193|Down", @"\u2191|Up", @"\u2192|Right", nil];
        }
        int n = (int)[specs count];
        CGFloat mw = (maxInner - (n - 1) * 4.0) / n;
        CGFloat mh = LMSizeOskModRow - 4.0;
        for (int i = 0; i < n; i++) {
            NSString *raw = [specs objectAtIndex:i];
            NSString *lbl, *tok;
            if ([raw isEqual:@"|||"]) {
                lbl = @"|";
                tok = @"|";
            } else {
                NSRange sep = [raw rangeOfString:@"|"];
                lbl = [raw substringToIndex:sep.location];
                tok = [raw substringFromIndex:sep.location + 1];
            }
            NSString *mod = [tok hasPrefix:@"@"] ? [tok substringFromIndex:1] : nil;
            BOOL act = NO, lck = NO;
            if ([mod isEqual:@"ctrl"]) { act = ctrlState == 1; lck = ctrlState == 2; }
            else if ([mod isEqual:@"alt"]) { act = altState == 1; lck = altState == 2; }
            else if ([mod isEqual:@"super"]) { act = superState == 1; lck = superState == 2; }
            else if ([mod isEqual:@"caps"]) { lck = capsLock; }
            else if ([mod isEqual:@"fn"]) { act = fnActive; }
            NSRect kr = NSMakeRect(floor(x0 + i * (mw + 4.0)), y, floor(mw), mh);
            [keys addObject:[self makeKeyId:[NSString stringWithFormat:@"mod:%@", lbl]
                                      label:lbl alt:nil emit:mod ? @"" : tok mod:mod
                                       kind:mod ? @"mod" : @"char"
                                       rect:kr accent:NO active:act locked:lck]];
        }
        y += LMSizeOskModRow + gap;
    }

    // 4. Main 4-row grid
    CGFloat keyH = compact ? LMSizeOskKeyCompact : LMSizeOskKeyHeight;
    BOOL digits = oskModeIs(state, @"digits");
    BOOL numbers = oskModeIs(state, @"numbers");
    BOOL phone = oskModeIs(state, @"phone");
    BOOL calculator = oskModeIs(state, @"calculator");
    BOOL full = oskModeIs(state, @"full");
    BOOL email = oskModeIs(state, @"email");
    BOOL url = oskModeIs(state, @"url");
    if ([layerPage isEqual:@"alpha"] && (digits || numbers || phone || calculator)) {
        NSArray *rows;
        if (phone) {
            rows = [NSArray arrayWithObjects:@"1 2 3 +", @"4 5 6 BackSpace",
                     @"7 8 9 Return", @"* 0 # __hide", nil];
        } else if (calculator) {
            rows = [NSArray arrayWithObjects:@"7 8 9 / BackSpace", @"4 5 6 * (",
                     @"1 2 3 - )", @". 0 Return + __hide", nil];
        } else if (numbers) {
            rows = [NSArray arrayWithObjects:@"7 8 9 BackSpace", @"4 5 6 -",
                     @"1 2 3 +", @". 0 Return __hide", nil];
        } else {
            rows = [NSArray arrayWithObjects:@"1 2 3 BackSpace", @"4 5 6 ",
                     @"7 8 9 Return", @" 0  __hide", nil];
        }
        const CGFloat width = MIN(maxInner, 8.0 * keyH);
        const CGFloat left = x0 + (maxInner - width) * 0.5;
        NSUInteger columns = calculator ? 5 : 4;
        CGFloat cell = (width - (columns - 1) * gap) / columns;
        for (NSUInteger row = 0; row < [rows count]; row++) {
            NSArray *items = [[rows objectAtIndex:row] componentsSeparatedByString:@" "];
            for (NSUInteger col = 0; col < columns; col++) {
                NSString *emit = [items objectAtIndex:col];
                if (![emit length]) continue;
                BOOL enter = [emit isEqual:@"Return"];
                BOOL hide = [emit isEqual:@"__hide"];
                BOOL back = [emit isEqual:@"BackSpace"];
                NSString *kind = enter ? @"action" : hide ? @"hide" : back ? @"back" : @"literal";
                NSString *label = enter ? (calculator ? @"=" : [state objectForKey:@"actionLabel"])
                                        : hide || back ? @"" : emit;
                [keys addObject:[self makeKeyId:[@"pad:" stringByAppendingString:emit]
                                          label:label alt:nil emit:emit mod:nil kind:kind
                                           rect:NSMakeRect(left + col * (cell + gap), y, cell, keyH)
                                         accent:enter active:NO locked:NO]];
            }
            y += keyH + gap;
        }
        gridRect = NSZeroRect;
        dragHandleRect = floating ? NSMakeRect(x0, NSHeight(b) - 20.0, maxInner, 20.0) : NSZeroRect;
        return;
    }
    BOOL passwordDigits = [self showsPasswordDigits];
    if (full || passwordDigits) {
        NSString *row = shiftState > 0 && !passwordDigits ? @"!@#$%^&*()" : @"1234567890";
        const CGFloat cell = (maxInner - 9.0 * gap) / 10.0;
        for (NSUInteger i = 0; i < [row length]; i++) {
            NSString *ch = [row substringWithRange:NSMakeRange(i, 1)];
            [keys addObject:[self makeKeyId:[NSString stringWithFormat:@"digit:%lu", (unsigned long)i]
                                      label:ch alt:nil emit:ch mod:nil kind:@"literal"
                                       rect:NSMakeRect(x0 + i * (cell + gap), y, cell, keyH)
                                     accent:NO active:NO locked:NO]];
        }
        y += keyH + gap;
    }
    NSString *layoutCode = [state objectForKey:@"layout"] ?: @"us";
    BOOL upper = (shiftState > 0) ^ capsLock;
    NSString *r1, *r2, *r3;
    if ([layerPage isEqual:@"sym1"]) {
        r1 = @"1234567890";
        r2 = @"@#$%&-+()";
        r3 = @"*\"':;!?";
    } else if ([layerPage isEqual:@"sym2"]) {
        r1 = @"~`|•√π÷×§Δ";
        r2 = @"£€¥¢^°={}";
        r3 = @"\\©®™✓[]";
    } else if ([layoutCode isEqual:@"de"]) {
        r1 = @"qwertzuiop"; r2 = @"asdfghjkl"; r3 = @"yxcvbnm";
    } else if ([layoutCode isEqual:@"fr"]) {
        r1 = @"azertyuiop"; r2 = @"qsdfghjkl"; r3 = @"mwxcvbn";
    } else {
        r1 = @"qwertyuiop"; r2 = @"asdfghjkl"; r3 = @"zxcvbnm";
    }
    BOOL isAlpha = [layerPage isEqual:@"alpha"];
    NSString *leftPunctuation = isAlpha && email ? @"@" : isAlpha && url ? @"/" : @",";
    NSString *alternate = isAlpha && email ? @"_" : isAlpha && url ? @":" : @"@";
    NSString *slash = isAlpha && email ? @"-" : @"/";
    CGFloat alphaTop = y;
    CGFloat alphaBottom = y + 3.0 * keyH + 2.0 * gap;
    gridRect = isAlpha ? NSMakeRect(x0, alphaTop, maxInner, alphaBottom - alphaTop) : NSZeroRect;

    if (!compact) {
        // 11-column ChromeOS Desktop / Tablet Portrait layout (matching references 4429.jpg & 4431.jpg)
        CGFloat kw = (maxInner - 10.0 * gap) / 11.2;
        gridRect.size.width = isAlpha ? 10.0 * (kw + gap) : 0; // Letters only, without Backspace
        // Row 1: 10 chars + Backspace (1.2u)
        CGFloat rx1 = x0;
        for (NSUInteger i = 0; i < [r1 length]; i++) {
            NSString *ch = [r1 substringWithRange:NSMakeRange(i, 1)];
            NSString *disp = (isAlpha && upper) ? [ch uppercaseString] : ch;
            NSString *hint = isAlpha && !passwordDigits ? oskTopHintFor(ch) : nil;
            [keys addObject:[self makeKeyId:[NSString stringWithFormat:@"c1:%lu", (unsigned long)i]
                                      label:disp alt:hint emit:ch mod:nil kind:@"char"
                                       rect:NSMakeRect(rx1, y, kw, keyH)
                                     accent:NO active:NO locked:NO]];
            rx1 += kw + gap;
        }
        [keys addObject:[self makeKeyId:@"k:back" label:@"" alt:nil emit:@"BackSpace" mod:nil
                                   kind:@"back" rect:NSMakeRect(rx1, y, x0 + maxInner - rx1, keyH)
                                 accent:NO active:NO locked:NO]];
        y += keyH + gap;

        // Row 2: 0.45u lead + 9 chars + Enter accent (1.75u)
        CGFloat rx2 = x0 + kw * 0.45;
        for (NSUInteger i = 0; i < [r2 length]; i++) {
            NSString *ch = [r2 substringWithRange:NSMakeRange(i, 1)];
            NSString *disp = (isAlpha && upper) ? [ch uppercaseString] : ch;
            [keys addObject:[self makeKeyId:[NSString stringWithFormat:@"c2:%lu", (unsigned long)i]
                                      label:disp alt:nil emit:ch mod:nil kind:@"char"
                                       rect:NSMakeRect(rx2, y, kw, keyH)
                                     accent:NO active:NO locked:NO]];
            rx2 += kw + gap;
        }
        NSString *actLbl = [state objectForKey:@"actionLabel"] ?: @"";
        [keys addObject:[self makeKeyId:@"k:enter" label:actLbl alt:nil emit:@"Return" mod:nil
                                   kind:@"action" rect:NSMakeRect(rx2, y, x0 + maxInner - rx2, keyH)
                                 accent:YES active:NO locked:NO]];
        y += keyH + gap;

        // Row 3: Shift (1.2u) + 7 chars + ! ? (or sym extras) + Shift (1.2u)
        CGFloat shW = kw * 1.15;
        [keys addObject:[self makeKeyId:@"k:shiftL" label:isAlpha ? @"" : ([layerPage isEqual:@"sym1"] ? @"=\\<" : @"?123")
                                    alt:nil emit:isAlpha ? @"" : ([layerPage isEqual:@"sym1"] ? @"__sym2" : @"__sym1")
                                    mod:isAlpha ? @"shift" : nil
                                   kind:isAlpha ? @"mod" : @"layer"
                                   rect:NSMakeRect(x0, y, shW, keyH)
                                 accent:NO active:(isAlpha && shiftState == 1) locked:(isAlpha && shiftState == 2)]];
        CGFloat rx3 = x0 + shW + gap;
        NSString *extra3 = isAlpha ? @"!?" : ([layerPage isEqual:@"sym1"] ? @"<>\\" : @"\"'");
        NSString *r3Full = [r3 stringByAppendingString:extra3];
        for (NSUInteger i = 0; i < [r3Full length]; i++) {
            NSString *ch = [r3Full substringWithRange:NSMakeRange(i, 1)];
            NSString *disp = (isAlpha && upper) ? [ch uppercaseString] : ch;
            [keys addObject:[self makeKeyId:[NSString stringWithFormat:@"c3:%lu", (unsigned long)i]
                                      label:disp alt:nil emit:ch mod:nil kind:@"char"
                                       rect:NSMakeRect(rx3, y, kw, keyH)
                                     accent:NO active:NO locked:NO]];
            rx3 += kw + gap;
        }
        [keys addObject:[self makeKeyId:@"k:shiftR" label:isAlpha ? @"" : ([layerPage isEqual:@"sym1"] ? @"=\\<" : @"?123")
                                    alt:nil emit:isAlpha ? @"" : ([layerPage isEqual:@"sym1"] ? @"__sym2" : @"__sym1")
                                    mod:isAlpha ? @"shift" : nil
                                   kind:isAlpha ? @"mod" : @"layer"
                                   rect:NSMakeRect(rx3, y, x0 + maxInner - rx3, keyH)
                                 accent:NO active:(isAlpha && shiftState == 1) locked:(isAlpha && shiftState == 2)]];
        y += keyH + gap;

        // Row 4: ?123 | @ | / | Space | , | . | Hide Keyboard
        CGFloat rx4 = x0;
        CGFloat lyrW = kw * 1.15;
        [keys addObject:[self makeKeyId:@"k:layer" label:isAlpha ? @"?123" : @"ABC" alt:nil
                                   emit:isAlpha ? @"__sym1" : @"__alpha" mod:nil
                                   kind:@"layer" rect:NSMakeRect(rx4, y, lyrW, keyH)
                                 accent:NO active:NO locked:NO]];
        rx4 += lyrW + gap;
        [keys addObject:[self makeKeyId:@"k:at" label:alternate alt:nil emit:alternate mod:nil
                                   kind:@"char" rect:NSMakeRect(rx4, y, kw * 0.88, keyH)
                                 accent:NO active:NO locked:NO]];
        rx4 += kw * 0.88 + gap;
        [keys addObject:[self makeKeyId:@"k:slash" label:slash alt:nil emit:slash mod:nil
                                   kind:@"char" rect:NSMakeRect(rx4, y, kw * 0.88, keyH)
                                 accent:NO active:NO locked:NO]];
        rx4 += kw * 0.88 + gap;
        CGFloat hideW = kw * 1.15;
        CGFloat tailW = kw * 0.88 * 2.0 + hideW + gap * 3.0;
        CGFloat spW = (x0 + maxInner) - rx4 - tailW;
        NSString *spLabel = [state objectForKey:@"layoutLabel"] ?: @"English (US)";
        [keys addObject:[self makeKeyId:@"k:space" label:spLabel alt:nil emit:@"space" mod:nil
                                   kind:@"space" rect:NSMakeRect(rx4, y, spW, keyH)
                                 accent:NO active:NO locked:NO]];
        rx4 += spW + gap;
        [keys addObject:[self makeKeyId:@"k:comma" label:leftPunctuation alt:nil emit:leftPunctuation mod:nil
                                   kind:@"char" rect:NSMakeRect(rx4, y, kw * 0.88, keyH)
                                 accent:NO active:NO locked:NO]];
        rx4 += kw * 0.88 + gap;
        [keys addObject:[self makeKeyId:@"k:dot" label:@"." alt:nil emit:@"." mod:nil
                                   kind:@"char" rect:NSMakeRect(rx4, y, kw * 0.88, keyH)
                                 accent:NO active:NO locked:NO]];
        rx4 += kw * 0.88 + gap;
        [keys addObject:[self makeKeyId:@"k:hide" label:@"" alt:nil emit:@"__hide" mod:nil
                                   kind:@"hide" rect:NSMakeRect(rx4, y, x0 + maxInner - rx4, keyH)
                                 accent:NO active:NO locked:NO]];
    } else {
        // 10-column Pixel Gboard compact & floating layout (matching reference 4435.png)
        CGFloat kw = (maxInner - 9.0 * gap) / 10.0;
        CGFloat rx1 = x0;
        for (NSUInteger i = 0; i < [r1 length]; i++) {
            NSString *ch = [r1 substringWithRange:NSMakeRange(i, 1)];
            NSString *disp = (isAlpha && upper) ? [ch uppercaseString] : ch;
            NSString *hint = isAlpha && !passwordDigits ? oskTopHintFor(ch) : nil;
            [keys addObject:[self makeKeyId:[NSString stringWithFormat:@"c1:%lu", (unsigned long)i]
                                      label:disp alt:hint emit:ch mod:nil kind:@"char"
                                       rect:NSMakeRect(rx1, y, kw, keyH)
                                     accent:NO active:NO locked:NO]];
            rx1 += kw + gap;
        }
        y += keyH + gap;

        CGFloat r2W = [r2 length] * kw + ([r2 length] - 1) * gap;
        CGFloat rx2 = floor(x0 + (maxInner - r2W) * 0.5);
        for (NSUInteger i = 0; i < [r2 length]; i++) {
            NSString *ch = [r2 substringWithRange:NSMakeRange(i, 1)];
            NSString *disp = (isAlpha && upper) ? [ch uppercaseString] : ch;
            [keys addObject:[self makeKeyId:[NSString stringWithFormat:@"c2:%lu", (unsigned long)i]
                                      label:disp alt:nil emit:ch mod:nil kind:@"char"
                                       rect:NSMakeRect(rx2, y, kw, keyH)
                                     accent:NO active:NO locked:NO]];
            rx2 += kw + gap;
        }
        y += keyH + gap;

        CGFloat shW = kw * 1.42;
        [keys addObject:[self makeKeyId:@"k:shiftL" label:isAlpha ? @"" : ([layerPage isEqual:@"sym1"] ? @"=\\<" : @"?123")
                                    alt:nil emit:isAlpha ? @"" : ([layerPage isEqual:@"sym1"] ? @"__sym2" : @"__sym1")
                                    mod:isAlpha ? @"shift" : nil
                                   kind:isAlpha ? @"mod" : @"layer"
                                   rect:NSMakeRect(x0, y, shW, keyH)
                                 accent:NO active:(isAlpha && shiftState == 1) locked:(isAlpha && shiftState == 2)]];
        CGFloat rx3 = x0 + shW + gap;
        CGFloat bkW = shW;
        CGFloat midW = maxInner - shW - bkW - 2.0 * gap;
        CGFloat c3W = (midW - ([r3 length] - 1) * gap) / MAX(1, (int)[r3 length]);
        for (NSUInteger i = 0; i < [r3 length]; i++) {
            NSString *ch = [r3 substringWithRange:NSMakeRange(i, 1)];
            NSString *disp = (isAlpha && upper) ? [ch uppercaseString] : ch;
            [keys addObject:[self makeKeyId:[NSString stringWithFormat:@"c3:%lu", (unsigned long)i]
                                      label:disp alt:nil emit:ch mod:nil kind:@"char"
                                       rect:NSMakeRect(rx3, y, c3W, keyH)
                                     accent:NO active:NO locked:NO]];
            rx3 += c3W + gap;
        }
        [keys addObject:[self makeKeyId:@"k:back" label:@"" alt:nil emit:@"BackSpace" mod:nil
                                   kind:@"back" rect:NSMakeRect(x0 + maxInner - bkW, y, bkW, keyH)
                                 accent:NO active:NO locked:NO]];
        y += keyH + gap;

        // Compact row 4: ?123 | , | Space | . | Hide | Enter
        CGFloat rx4 = x0;
        CGFloat lyrW = kw * 1.45;
        [keys addObject:[self makeKeyId:@"k:layer" label:isAlpha ? @"?123" : @"ABC" alt:nil
                                   emit:isAlpha ? @"__sym1" : @"__alpha" mod:nil
                                   kind:@"layer" rect:NSMakeRect(rx4, y, lyrW, keyH)
                                 accent:NO active:NO locked:NO]];
        rx4 += lyrW + gap;
        [keys addObject:[self makeKeyId:@"k:comma" label:leftPunctuation alt:nil emit:leftPunctuation mod:nil
                                   kind:@"char" rect:NSMakeRect(rx4, y, kw * 0.92, keyH)
                                 accent:NO active:NO locked:NO]];
        rx4 += kw * 0.92 + gap;
        CGFloat dotW = kw * 0.92;
        CGFloat hideW = kw * 0.95;
        CGFloat entW = kw * 1.45;
        CGFloat spW = (x0 + maxInner) - rx4 - dotW - hideW - entW - 3.0 * gap;
        [keys addObject:[self makeKeyId:@"k:space" label:[state objectForKey:@"layoutLabel"] ?: @"Space"
                                    alt:nil emit:@"space" mod:nil kind:@"space"
                                   rect:NSMakeRect(rx4, y, spW, keyH)
                                 accent:NO active:NO locked:NO]];
        rx4 += spW + gap;
        [keys addObject:[self makeKeyId:@"k:dot" label:@"." alt:nil emit:@"." mod:nil
                                   kind:@"char" rect:NSMakeRect(rx4, y, dotW, keyH)
                                 accent:NO active:NO locked:NO]];
        rx4 += dotW + gap;
        [keys addObject:[self makeKeyId:@"k:hide" label:@"" alt:nil emit:@"__hide" mod:nil
                                   kind:@"hide" rect:NSMakeRect(rx4, y, hideW, keyH)
                                 accent:NO active:NO locked:NO]];
        rx4 += hideW + gap;
        [keys addObject:[self makeKeyId:@"k:enter" label:@"" alt:nil emit:@"Return" mod:nil
                                   kind:@"action" rect:NSMakeRect(rx4, y, x0 + maxInner - rx4, keyH)
                                 accent:YES active:NO locked:NO]];
    }
    dragHandleRect = floating ? NSMakeRect(x0, NSHeight(b) - 20.0, maxInner, 20.0) : NSZeroRect;
    if (isAlpha && number(state, @"swipeEnabled")) [self sendGeometry:layoutCode];
}

- (OSKKey *)keyAtPoint:(NSPoint)pt {
    for (OSKKey *k in keys) {
        if (NSPointInRect(pt, NSInsetRect(k->rect, -2.5, -2.5))) return k;
    }
    return nil;
}

- (NSDictionary *)toolbarAtPoint:(NSPoint)pt {
    for (NSDictionary *item in toolbarHits) {
        if (NSPointInRect(pt, [[item objectForKey:@"rect"] rectValue])) return item;
    }
    return nil;
}

- (void)animateKey:(OSKKey *)k pressed:(BOOL)down {
    if (!k) return;
    k->pressed = down;
    NSTimeInterval now = LMMotionNow();
    double targetR = (down || k->active || k->locked) ? LMRadiusKeyPressed : LMRadiusKey;
    double targetS = down ? (1.0 - LMSpringCompression) : 1.0;
    BOOL instant = LMReducedMotion();
    LMSpringTargetSpatial(&k->radiusSpring, targetR, now, LMSpringSpatialFast, 0.05, instant);
    LMSpringTargetSpatial(&k->scaleSpring, targetS, now, LMSpringSpatialFast, 0.002, instant);
    k->radiusVal = k->radiusSpring.value;
    k->scaleVal = k->scaleSpring.value;
    if (!instant) LMRequestFrame(self, &animRequested);
    [self setNeedsDisplayInRect:NSInsetRect(k->rect, -8.0, -8.0)];
}

- (NSPoint)normalizeToGrid:(NSPoint)pt {
    if (NSIsEmptyRect(gridRect)) return NSMakePoint(0.5, 0.5);
    double nx = (pt.x - NSMinX(gridRect)) / MAX(1.0, NSWidth(gridRect));
    double ny = (pt.y - NSMinY(gridRect)) / MAX(1.0, NSHeight(gridRect));
    return NSMakePoint(MAX(0.0, MIN(1.0, nx)), MAX(0.0, MIN(1.0, ny)));
}

// The word engine measures a glide against the keys as they are drawn here.
- (void)sendGeometry:(NSString *)layoutCode {
    NSMutableDictionary *centers = [NSMutableDictionary dictionary];
    for (OSKKey *k in keys) {
        if (![k->kind isEqual:@"char"] || [k->emitKey length] != 1 || [k->emitKey characterAtIndex:0] > 127 || !isalpha([k->emitKey characterAtIndex:0])) continue;
        NSPoint c = [self normalizeToGrid:NSMakePoint(NSMidX(k->rect), NSMidY(k->rect))];
        [centers setObject:[NSArray arrayWithObjects:[NSNumber numberWithDouble:c.x],
            [NSNumber numberWithDouble:c.y], nil] forKey:k->emitKey];
    }
    NSDictionary *event = [NSDictionary dictionaryWithObjectsAndKeys:
        @"oskGeometry", @"kind", layoutCode, @"layout", centers, @"keys", nil];
    if ([event isEqual:sentGeometry]) return;
    [sentGeometry release];
    sentGeometry = [event retain];
    sendEvent(event);
}

- (int)heldModMaskExcluding:(OSKTouchState *)exclude {
    int mask = 0;
    for (OSKTouchState *ts in [touches allValues]) {
        if (ts == exclude || !ts->downKey || !ts->downKey->modName) continue;
        NSString *m = ts->downKey->modName;
        if ([m isEqual:@"shift"]) mask |= 1;
        else if ([m isEqual:@"caps"]) mask |= 2;
        else if ([m isEqual:@"ctrl"]) mask |= 4;
        else if ([m isEqual:@"alt"]) mask |= 8;
        else if ([m isEqual:@"super"]) mask |= 64;
    }
    return mask;
}

- (void)longPressFired:(NSTimer *)timer {
    OSKTouchState *ts = [timer userInfo];
    ts->longPressTimer = nil;
    if (!ts->downKey) return;
    if ([ts->downKey->kind isEqual:@"back"]) {
        sendEvent([NSDictionary dictionaryWithObjectsAndKeys:
            @"oskKey", @"kind", @"BackSpace", @"key",
            [state objectForKey:@"focusGeneration"], @"focusGeneration", nil]);
        ts->repeatTimer = [NSTimer scheduledTimerWithTimeInterval:0.045
            target:self selector:@selector(repeatBackFired:) userInfo:ts repeats:YES];
        return;
    }
    if ([ts->downKey->longPressItems count] > 0 && !ts->swiping) {
        ts->popupActive = YES;
        ts->popupIndex = 0;
        [self setNeedsDisplay:YES];
    }
}

- (void)repeatBackFired:(NSTimer *)timer {
    (void)timer;
    sendEvent([NSDictionary dictionaryWithObjectsAndKeys:
        @"oskKey", @"kind", @"BackSpace", @"key",
        [state objectForKey:@"focusGeneration"], @"focusGeneration", nil]);
}

- (void)handleToolbarHit:(NSString *)hid {
    if ([hid isEqual:@"tb:keyboard"]) {
        choosingKeyboard = !choosingKeyboard;
        [self rebuildKeys];
        [self setNeedsDisplay:YES];
        LMAccessibilityCollectionDidChange(self);
    } else if ([hid isEqual:@"tb:mods"]) {
        sendEvent([NSDictionary dictionaryWithObject:@"oskToggleModifiers" forKey:@"kind"]);
    } else if ([hid isEqual:@"tb:emoji"]) {
        choosingKeyboard = NO;
        layerPage = [layerPage isEqual:@"emoji"] ? @"alpha" : @"emoji";
        [self rebuildKeys];
        [owner applyLayoutSize];
        [self setNeedsDisplay:YES];
    } else if ([hid isEqual:@"tb:clipboard"]) {
        sendEvent([NSDictionary dictionaryWithObject:@"oskClipboard" forKey:@"kind"]);
    } else if ([hid isEqual:@"tb:mic"]) {
        sendEvent([NSDictionary dictionaryWithObject:@"oskDictation" forKey:@"kind"]);
    } else if ([hid isEqual:@"tb:layout"]) {
        sendEvent([NSDictionary dictionaryWithObject:@"oskCycleLayout" forKey:@"kind"]);
    } else if ([hid isEqual:@"tb:float"]) {
        sendEvent([NSDictionary dictionaryWithObjectsAndKeys:
            @"oskSetFloat", @"kind",
            [NSNumber numberWithBool:!floating], @"floating", nil]);
    } else if ([hid hasPrefix:@"cand:"]) {
        int idx = [[hid substringFromIndex:5] intValue];
        sendEvent([NSDictionary dictionaryWithObjectsAndKeys:
            @"oskCandidate", @"kind", [NSNumber numberWithInt:idx], @"index", nil]);
    } else if ([hid hasPrefix:@"ecat:"]) {
        emojiCategory = [[hid substringFromIndex:5] intValue];
        [self rebuildKeys];
        [self setNeedsDisplay:YES];
    }
}

- (void)commitKey:(OSKKey *)k touch:(OSKTouchState *)ts {
    if (!k) return;
    if ([k->kind isEqual:@"choice"]) {
        BOOL pin = [k->emitKey isEqual:@"pin"];
        sendEvent([NSDictionary dictionaryWithObjectsAndKeys:
            pin ? @"oskPinKeyboard" : @"oskChooseKeyboard", @"kind", k->emitKey, @"choice",
            [state objectForKey:@"focusGeneration"], @"focusGeneration", nil]);
        choosingKeyboard = NO;
        layerPage = [k->emitKey isEqual:@"symbols"] ? @"sym1" : @"alpha";
        [self rebuildKeys];
        [owner applyLayoutSize];
        [self setNeedsDisplay:YES];
        LMAccessibilityCollectionDidChange(self);
        return;
    }
    if ([k->kind isEqual:@"hide"]) {
        sendEvent([NSDictionary dictionaryWithObject:@"oskHide" forKey:@"kind"]);
        return;
    }
    if ([k->kind isEqual:@"layer"]) {
        if ([k->emitKey isEqual:@"__sym1"]) layerPage = @"sym1";
        else if ([k->emitKey isEqual:@"__sym2"]) layerPage = @"sym2";
        else layerPage = @"alpha";
        [self rebuildKeys];
        [owner applyLayoutSize];
        [self setNeedsDisplay:YES];
        return;
    }
    if ([k->kind isEqual:@"mod"]) {
        NSTimeInterval now = LMMotionNow();
        BOOL dbl = lastModTapName && [lastModTapName isEqual:k->modName] && (now - lastModTapTime) < 0.35;
        [lastModTapName release];
        lastModTapName = [k->modName copy];
        lastModTapTime = now;
        sendEvent([NSDictionary dictionaryWithObjectsAndKeys:
            @"oskMod", @"kind", k->modName, @"mod",
            [NSNumber numberWithBool:dbl], @"double", nil]);
        return;
    }
    if ([k->kind isEqual:@"emoji"]) {
        sendEvent([NSDictionary dictionaryWithObjectsAndKeys:
            @"oskText", @"kind", k->emitKey, @"text", nil]);
        return;
    }
    NSPoint norm = [self normalizeToGrid:NSMakePoint(NSMidX(k->rect), NSMidY(k->rect))];
    sendEvent([NSDictionary dictionaryWithObjectsAndKeys:
        @"oskKey", @"kind",
        k->emitKey, @"key",
        [state objectForKey:@"focusGeneration"], @"focusGeneration",
        [NSNumber numberWithInt:[self heldModMaskExcluding:ts]], @"mods",
        [NSNumber numberWithDouble:norm.x], @"nx",
        [NSNumber numberWithDouble:norm.y], @"ny",
        nil]);
}

- (void)lumenTouchDown:(int)touchID point:(NSPoint)pt time:(NSTimeInterval)tsTime {
    // Handle floating drag footer first
    if (floating && !NSIsEmptyRect(dragHandleRect) && NSPointInRect(pt, dragHandleRect)) {
        if (draggingFloat) return;
        floatOrigin = [owner floatingOrigin];
        draggingFloat = YES;
        floatDragTouchId = touchID;
        floatDragStart = pt;
        return;
    }

    OSKTouchState *ts = [[OSKTouchState new] autorelease];
    ts->touchId = touchID;
    ts->startPt = ts->lastPt = pt;
    ts->startTime = tsTime;
    [touches setObject:ts forKey:[NSNumber numberWithInt:touchID]];

    NSDictionary *tb = [self toolbarAtPoint:pt];
    if (tb) {
        ts->downHitId = [[tb objectForKey:@"id"] copy];
        return;
    }

    OSKKey *k = [self keyAtPoint:pt];
    if (!k) return;
    ts->downKey = [k retain];
    [self animateKey:k pressed:YES];

    if ([k->kind isEqual:@"back"]) {
        ts->longPressTimer = [NSTimer scheduledTimerWithTimeInterval:0.38
            target:self selector:@selector(longPressFired:) userInfo:ts repeats:NO];
    } else if ([k->kind isEqual:@"char"] && [k->longPressItems count] > 0) {
        ts->longPressTimer = [NSTimer scheduledTimerWithTimeInterval:0.28
            target:self selector:@selector(longPressFired:) userInfo:ts repeats:NO];
    }
}

- (void)lumenTouchMoved:(int)touchID point:(NSPoint)pt time:(NSTimeInterval)tsTime {
    (void)tsTime;
    if (draggingFloat && touchID == floatDragTouchId) {
        // Touch coordinates stay relative to the surface at touch-down. A pointer
        // reports its location relative to the moving surface instead.
        NSPoint base = touchID == OSKPointerID ? [owner floatingOrigin] : floatOrigin;
        [owner placeFloatingAt:NSMakePoint(base.x + pt.x - floatDragStart.x,
                                           base.y + pt.y - floatDragStart.y) commit:NO];
        return;
    }
    OSKTouchState *ts = [touches objectForKey:[NSNumber numberWithInt:touchID]];
    if (!ts || !ts->downKey) return;
    OSKKey *k = ts->downKey;
    CGFloat dx = pt.x - ts->startPt.x;
    CGFloat dy = pt.y - ts->startPt.y;
    CGFloat dist = hypot(dx, dy);

    if (ts->popupActive && [k->longPressItems count] > 0) {
        CGFloat step = 36.0;
        int idx = (int)floor((pt.x - NSMinX(k->rect)) / step);
        idx = MAX(0, MIN((int)[k->longPressItems count] - 1, idx));
        ts->popupIndex = idx;
        [self setNeedsDisplay:YES];
        return;
    }

    if ([k->kind isEqual:@"space"] && fabs(dx) > 10.0) {
        ts->spaceSliding = YES;
        ts->spaceAccum += pt.x - ts->lastPt.x;
        int steps = (int)(ts->spaceAccum / 14.0);
        if (steps != 0) {
            ts->spaceAccum -= steps * 14.0;
            sendEvent([NSDictionary dictionaryWithObjectsAndKeys:
                @"oskCursorMove", @"kind", [NSNumber numberWithInt:steps], @"delta", nil]);
        }
        ts->lastPt = pt;
        return;
    }

    if ([k->kind isEqual:@"back"] && dx < -36.0 && !ts->wordDeleting) {
        ts->wordDeleting = YES;
        [ts cancelTimers];
        sendEvent([NSDictionary dictionaryWithObject:@"oskWordDelete" forKey:@"kind"]);
        return;
    }

    // Flick-up shortcut for top-row digits (`q` -> `1`, etc.)
    if ([k->kind isEqual:@"char"] && !ts->swiping && k->altLabel && dy < -26.0 && fabs(dx) < 22.0) {
        [ts cancelTimers];
        ts->popupActive = YES;
        ts->popupIndex = 0;
        [self setNeedsDisplay:YES];
        return;
    }

    // Glide / swipe typing across letter keys
    if (
        [layerPage isEqual:@"alpha"]
        && number(state, @"swipeEnabled")
        && [k->kind isEqual:@"char"]
        && [k->emitKey length] == 1
        && isalpha([k->emitKey characterAtIndex:0])
        && !ts->popupActive
        && (ts->swiping || dist > 22.0)
    ) {
        if (!ts->swiping) {
            ts->swiping = YES;
            [ts cancelTimers];
            [ts->swipeSamples addObject:[NSValue valueWithPoint:[self normalizeToGrid:ts->startPt]]];
            [trailSamples removeAllObjects];
            [trailSamples addObject:[NSValue valueWithPoint:ts->startPt]];
        }
        if (hypot(pt.x - ts->lastPt.x, pt.y - ts->lastPt.y) >= 4.0) {
            [ts->swipeSamples addObject:[NSValue valueWithPoint:[self normalizeToGrid:pt]]];
            [trailSamples addObject:[NSValue valueWithPoint:pt]];
            if ([trailSamples count] > 28) [trailSamples removeObjectAtIndex:0];
            lastTrailTime = LMMotionNow();
            if (!LMReducedMotion()) LMRequestFrame(self, &animRequested);
            [self setNeedsDisplay:YES];
            ts->lastPt = pt; // A slow finger adds up to the next sample
        }
    }
}

- (void)lumenTouchUp:(int)touchID point:(NSPoint)pt time:(NSTimeInterval)tsTime {
    (void)tsTime;
    if (draggingFloat && touchID == floatDragTouchId) {
        draggingFloat = NO;
        floatDragTouchId = -1;
        [owner placeFloatingAt:[owner floatingOrigin] commit:YES];
        return;
    }
    NSNumber *tkey = [NSNumber numberWithInt:touchID];
    OSKTouchState *ts = [[touches objectForKey:tkey] retain];
    if (!ts) return;
    [touches removeObjectForKey:tkey];
    [ts cancelTimers];

    if (ts->downHitId) {
        NSDictionary *tb = [self toolbarAtPoint:pt];
        if (tb && [[tb objectForKey:@"id"] isEqual:ts->downHitId]) {
            [self handleToolbarHit:ts->downHitId];
        }
        [ts release];
        return;
    }

    OSKKey *k = ts->downKey;
    [self animateKey:k pressed:NO];

    if (ts->swiping) {
        [ts->swipeSamples addObject:[NSValue valueWithPoint:[self normalizeToGrid:pt]]];
        // The shell drops a view whose event is too long. Thin a long
        // glide evenly: the decoder resamples the path to far fewer points.
        NSUInteger total = [ts->swipeSamples count], sent = MIN(total, (NSUInteger)OSKSwipePoints);
        NSMutableArray *pts = [NSMutableArray arrayWithCapacity:sent];
        for (NSUInteger i = 0; i < sent; i++) {
            NSPoint p = [[ts->swipeSamples objectAtIndex:i * (total - 1) / (sent - 1)] pointValue];
            [pts addObject:[NSArray arrayWithObjects:
                [NSNumber numberWithDouble:p.x], [NSNumber numberWithDouble:p.y], nil]];
        }
        lastTrailTime = LMMotionNow();
        if (!LMReducedMotion()) LMRequestFrame(self, &animRequested);
        sendEvent([NSDictionary dictionaryWithObjectsAndKeys:
            @"oskSwipe", @"kind", pts, @"points",
            [state objectForKey:@"focusGeneration"], @"focusGeneration", nil]);
        [ts release];
        return;
    }

    if (ts->popupActive && [k->longPressItems count] > 0 && ts->popupIndex >= 0) {
        NSString *chosen = [k->longPressItems objectAtIndex:MIN(ts->popupIndex, (int)[k->longPressItems count] - 1)];
        sendEvent([NSDictionary dictionaryWithObjectsAndKeys:
            @"oskText", @"kind", chosen, @"text", nil]);
        [self setNeedsDisplay:YES];
        [ts release];
        return;
    }

    if (!ts->spaceSliding && !ts->wordDeleting && k) {
        // Ignore release only if a multi-touch modifier key was held merely as chord anchor.
        BOOL isModHeldForChord = [k->kind isEqual:@"mod"] && (LMMotionNow() - ts->startTime > 0.35);
        if (!isModHeldForChord) {
            [self commitKey:k touch:ts];
        }
    }
    [ts release];
}

- (void)lumenTouchCancelled {
    for (OSKTouchState *ts in [touches allValues]) {
        [ts cancelTimers];
        if (ts->downKey) [self animateKey:ts->downKey pressed:NO];
    }
    [touches removeAllObjects];
    [trailSamples removeAllObjects];
    draggingFloat = NO;
    floatDragTouchId = -1;
    [self setNeedsDisplay:YES];
}

// Allow pointer testing / mouse clicks to drive the same touch path seamlessly.
- (void)mouseDown:(NSEvent *)event {
    NSPoint pt = [self convertPoint:[event locationInWindow] fromView:nil];
    [self lumenTouchDown:OSKPointerID point:pt time:[event timestamp]];
}
- (void)mouseDragged:(NSEvent *)event {
    NSPoint pt = [self convertPoint:[event locationInWindow] fromView:nil];
    [self lumenTouchMoved:OSKPointerID point:pt time:[event timestamp]];
}
- (void)mouseUp:(NSEvent *)event {
    NSPoint pt = [self convertPoint:[event locationInWindow] fromView:nil];
    [self lumenTouchUp:OSKPointerID point:pt time:[event timestamp]];
}

// LMAccessibleCollection conformance (AT-SPI discovery for every key & button).
- (NSString *)accessibilityLabel { return @"On-Screen Keyboard"; }
- (NSArray *)lumenAccessibilityItemIDs {
    NSMutableArray *ids = [NSMutableArray arrayWithCapacity:[toolbarHits count] + [keys count]];
    for (NSDictionary *tb in toolbarHits) [ids addObject:[tb objectForKey:@"id"]];
    for (OSKKey *k in keys) [ids addObject:k->keyId];
    return ids;
}
- (NSString *)lumenAccessibilityLabelAtIndex:(NSUInteger)index {
    NSUInteger tbCount = [toolbarHits count];
    if (index < tbCount) return [[toolbarHits objectAtIndex:index] objectForKey:@"label"] ?: @"";
    NSUInteger ki = index - tbCount;
    if (ki >= [keys count]) return @"";
    OSKKey *k = [keys objectAtIndex:ki];
    if ([k->kind isEqual:@"choice"] && k->active && ![k->emitKey isEqual:@"pin"])
        return [k->label stringByAppendingString:@", selected"];
    if ([k->label length]) return k->label;
    if ([k->kind isEqual:@"back"]) return @"Backspace";
    if ([k->kind isEqual:@"hide"]) return @"Hide keyboard";
    if ([k->modName isEqual:@"shift"]) return @"Shift";
    if ([k->kind isEqual:@"action"]) return @"Enter";
    return k->emitKey ?: @"";
}
- (NSRect)lumenAccessibilityFrameAtIndex:(NSUInteger)index {
    NSUInteger tbCount = [toolbarHits count];
    if (index < tbCount) return [[[toolbarHits objectAtIndex:index] objectForKey:@"rect"] rectValue];
    NSUInteger ki = index - tbCount;
    if (ki >= [keys count]) return NSZeroRect;
    return ((OSKKey *)[keys objectAtIndex:ki])->rect;
}
- (NSIndexSet *)lumenAccessibilitySelection { return [NSIndexSet indexSet]; }
- (NSUInteger)lumenAccessibilityFocusIndex { return a11yFocusIndex; }
- (BOOL)lumenAccessibilitySetSelection:(NSIndexSet *)indexes { (void)indexes; return NO; }
- (BOOL)lumenAccessibilityFocusAtIndex:(NSUInteger)index {
    if (index >= [toolbarHits count] + [keys count]) return NO;
    a11yFocusIndex = index;
    LMAccessibilityCollectionDidChange(self);
    return YES;
}
- (BOOL)lumenAccessibilityActivateAtIndex:(NSUInteger)index {
    NSUInteger tbCount = [toolbarHits count];
    if (index < tbCount) {
        [self handleToolbarHit:[[toolbarHits objectAtIndex:index] objectForKey:@"id"]];
        return YES;
    }
    NSUInteger ki = index - tbCount;
    if (ki >= [keys count]) return NO;
    [self commitKey:[keys objectAtIndex:ki] touch:nil];
    return YES;
}

- (void)drawRect:(NSRect)dirty {
    (void)dirty;
    NSTimeInterval now = LMMotionNow();
    BOOL moving = NO;
    for (OSKKey *k in keys) {
        moving |= LMSpringAdvance(&k->radiusSpring, now);
        moving |= LMSpringAdvance(&k->scaleSpring, now);
        k->radiusVal = k->radiusSpring.value;
        k->scaleVal = k->scaleSpring.value;
    }
    if ([trailSamples count] > 0) {
        if (LMReducedMotion() || now - lastTrailTime > 0.50) [trailSamples removeAllObjects];
        else moving = YES;
    }
    if (moving && !LMReducedMotion()) LMRequestFrame(self, &animRequested);

    LMPalette p = LMPaletteCurrent();
    NSRect b = [self bounds];

    // Background surface
    if (floating) {
        NSBezierPath *card = [NSBezierPath bezierPathWithRoundedRect:NSInsetRect(b, 0.5, 0.5)
                                                             xRadius:LMRadiusDock yRadius:LMRadiusDock];
        [LMRawColor(p.headerBg) setFill];
        [card fill];
        [LMRawColor(p.borderStrong) setStroke];
        [card setLineWidth:LMStrokeRule];
        [card stroke];
    } else {
        [LMRawColor(p.headerBg) setFill];
        NSRectFill(b);
        [LMRawColor(p.border) setFill];
        NSRectFill(NSMakeRect(0, 0, NSWidth(b), LMStrokeRule));
    }

    // 1. Toolbar buttons & candidate strip
    BOOL dictActive = number(state, @"dictationActive") != 0;
    for (NSDictionary *tb in toolbarHits) {
        NSString *tid = [tb objectForKey:@"id"];
        NSRect r = [[tb objectForKey:@"rect"] rectValue];
        BOOL act = number(tb, @"active") != 0;
        if ([tid hasPrefix:@"cand:"]) {
            NSString *word = [tb objectForKey:@"label"];
            if (act) {
                [LMRawColor(p.accentSoft) setFill];
                [[NSBezierPath bezierPathWithRoundedRect:NSInsetRect(r, 2.0, 2.0) xRadius:8.0 yRadius:8.0] fill];
            }
            NSFont *f = LMFontWeight(LMTypeLabelSize, act ? LMTypeActionWeight : LMTypeLabelWeight);
            NSDictionary *attrs = [NSDictionary dictionaryWithObjectsAndKeys:
                f, NSFontAttributeName,
                LMRawColor(act ? p.accentText : p.ink), NSForegroundColorAttributeName, nil];
            NSSize ts = [word sizeWithAttributes:attrs];
            [word drawAtPoint:NSMakePoint(NSMidX(r) - ts.width * 0.5, NSMidY(r) - ts.height * 0.5)
               withAttributes:attrs];
            continue;
        }
        if ([tid hasPrefix:@"ecat:"]) {
            NSString *lbl = [tb objectForKey:@"label"];
            NSBezierPath *pill = [NSBezierPath bezierPathWithRoundedRect:r xRadius:8.0 yRadius:8.0];
            [LMRawColor(act ? p.accentSoft : p.surfaceAltBg) setFill];
            [pill fill];
            NSFont *f = LMFontWeight(LMTypeCaptionSize, act ? LMTypeActionWeight : LMTypeLabelWeight);
            NSDictionary *attrs = [NSDictionary dictionaryWithObjectsAndKeys:
                f, NSFontAttributeName,
                LMRawColor(act ? p.accentText : p.muted), NSForegroundColorAttributeName, nil];
            NSSize ts = [lbl sizeWithAttributes:attrs];
            [lbl drawAtPoint:NSMakePoint(NSMidX(r) - ts.width * 0.5, NSMidY(r) - ts.height * 0.5)
              withAttributes:attrs];
            continue;
        }
        if (act) {
            NSColor *bg = [tid isEqual:@"tb:mic"] ? LMRawColor(p.success) : LMRawColor(p.accentSoft);
            [bg setFill];
            [[NSBezierPath bezierPathWithRoundedRect:r xRadius:9.0 yRadius:9.0] fill];
        }
        NSColor *fg = act
            ? ([tid isEqual:@"tb:mic"] ? [NSColor whiteColor] : LMRawColor(p.accentText))
            : LMRawColor(p.mutedStrong);
        NSRect iconR = NSInsetRect(r, 8.0, 8.0);
        if ([tid isEqual:@"tb:mods"]) {
            NSFont *f = LMFontWeight(12.0, LMTypeActionWeight);
            NSDictionary *attrs = [NSDictionary dictionaryWithObjectsAndKeys:
                f, NSFontAttributeName, fg, NSForegroundColorAttributeName, nil];
            NSString *txt = @">_";
            NSSize ts = [txt sizeWithAttributes:attrs];
            [txt drawAtPoint:NSMakePoint(NSMidX(r) - ts.width * 0.5, NSMidY(r) - ts.height * 0.5) withAttributes:attrs];
        } else if ([tid isEqual:@"tb:emoji"]) {
            oskDrawEmojiIcon(iconR, fg);
        } else if ([tid isEqual:@"tb:clipboard"]) {
            oskDrawClipboardIcon(iconR, fg);
        } else if ([tid isEqual:@"tb:mic"]) {
            oskDrawMicIcon(iconR, fg);
        } else if ([tid isEqual:@"tb:keyboard"]) {
            LMDrawIcon(LMIconKeyboard, iconR, fg, NO);
        } else if ([tid isEqual:@"tb:layout"]) {
            LMDrawIcon(LMIconGlobe, iconR, fg, NO);
        } else if ([tid isEqual:@"tb:float"]) {
            oskDrawFloatIcon(iconR, fg, floating);
        }
    }

    // Green Voice Dictation Privacy Pill replacing the center candidate strip
    if (dictActive) {
        NSString *msg = [state objectForKey:@"dictationLabel"] ?: @"Listening…";
        NSFont *f = LMFontWeight(LMTypeLabelSize, LMTypeActionWeight);
        NSDictionary *attrs = [NSDictionary dictionaryWithObjectsAndKeys:
            f, NSFontAttributeName, [NSColor whiteColor], NSForegroundColorAttributeName, nil];
        NSSize ts = [msg sizeWithAttributes:attrs];
        CGFloat pw = MIN(NSWidth(b) - 280.0, ts.width + 28.0);
        NSRect pr = NSMakeRect(NSMidX(b) - pw * 0.5, 6.0, pw, LMSizeOskToolbar - 10.0);
        [LMRawColor(p.success) setFill];
        [[NSBezierPath bezierPathWithRoundedRect:pr xRadius:NSHeight(pr) * 0.5 yRadius:NSHeight(pr) * 0.5] fill];
        [msg drawAtPoint:NSMakePoint(NSMidX(pr) - ts.width * 0.5, NSMidY(pr) - ts.height * 0.5) withAttributes:attrs];
    }

    // 2. Keys
    for (OSKKey *k in keys) {
        NSRect r = k->rect;
        if (k->scaleVal != 1.0) {
            CGFloat dw = NSWidth(r) * (1.0 - k->scaleVal) * 0.5;
            CGFloat dh = NSHeight(r) * (1.0 - k->scaleVal) * 0.5;
            r = NSInsetRect(r, dw, dh);
        }
        BOOL isUtility = [k->kind isEqual:@"mod"] || [k->kind isEqual:@"back"] || [k->kind isEqual:@"layer"] || [k->kind isEqual:@"hide"];
        unsigned bgHex = k->accent ? p.accentFill
            : (k->locked ? p.accentFill
            : (k->active ? p.accentSoft
            : (k->pressed ? LMMixHex(p.controlBg, p.ink, p.dark ? 0.14 : 0.08)
            : (isUtility ? p.surfaceAltBg : p.controlBg))));
        unsigned borderHex = k->accent ? p.accentFill
            : (k->locked ? p.accentFill
            : (k->active ? p.accentBorder : p.border));
        NSColor *fg = (k->accent || k->locked)
            ? LMRawColor(p.onAccent)
            : (k->active ? LMRawColor(p.accentText) : LMRawColor(p.ink));

        NSBezierPath *cap = [NSBezierPath bezierPathWithRoundedRect:r xRadius:k->radiusVal yRadius:k->radiusVal];
        [LMRawColor(bgHex) setFill];
        [cap fill];
        [LMRawColor(borderHex) setStroke];
        [cap setLineWidth:LMStrokeRule];
        [cap stroke];

        if ([k->kind isEqual:@"choice"] && k->active && ![k->emitKey isEqual:@"pin"]) {
            LMDrawIcon(LMIconCheck, NSMakeRect(NSMinX(r) + 12, NSMidY(r) - 7, 14, 14), fg, NO);
        }
        if ([k->kind isEqual:@"back"]) {
            oskDrawBackspaceIcon(NSMakeRect(NSMidX(r) - 10, NSMidY(r) - 10, 20, 20), fg);
        } else if ([k->modName isEqual:@"shift"]) {
            oskDrawShiftIcon(NSMakeRect(NSMidX(r) - 10, NSMidY(r) - 10, 20, 20), fg, shiftState);
        } else if ([k->kind isEqual:@"hide"]) {
            LMDrawIcon(LMIconKeyboard, NSMakeRect(NSMidX(r) - 12, NSMidY(r) - 9, 18, 18), fg, NO);
            LMDrawIcon(LMIconChevronDown, NSMakeRect(NSMidX(r) + 6, NSMidY(r) - 5, 10, 10), fg, NO);
        } else if ([k->kind isEqual:@"action"]) {
            if ([k->label length]) {
                NSFont *f = LMFontWeight(LMTypeLabelSize, LMTypeActionWeight);
                NSDictionary *attrs = [NSDictionary dictionaryWithObjectsAndKeys:
                    f, NSFontAttributeName, fg, NSForegroundColorAttributeName, nil];
                NSSize ts = [k->label sizeWithAttributes:attrs];
                if ([k->label isEqual:@"Enter"]) {
                    oskDrawReturnIcon(NSMakeRect(NSMidX(r) - 10, NSMidY(r) - 10, 20, 20), fg);
                } else {
                    [k->label drawAtPoint:NSMakePoint(NSMidX(r) - ts.width * 0.5, NSMidY(r) - ts.height * 0.5) withAttributes:attrs];
                }
            } else {
                oskDrawReturnIcon(NSMakeRect(NSMidX(r) - 10, NSMidY(r) - 10, 20, 20), fg);
            }
        } else if ([k->modName isEqual:@"super"]) {
            LMDrawIcon(LMIconStar, NSMakeRect(NSMidX(r) - 19, NSMidY(r) - 7, 13, 13), fg, NO);
            NSFont *f = LMFontWeight(11.0, LMTypeActionWeight);
            NSDictionary *attrs = [NSDictionary dictionaryWithObjectsAndKeys:
                f, NSFontAttributeName, fg, NSForegroundColorAttributeName, nil];
            [@"Super" drawAtPoint:NSMakePoint(NSMidX(r) - 4, NSMidY(r) - 7) withAttributes:attrs];
        } else if ([k->kind isEqual:@"space"]) {
            NSFont *f = LMFontWeight(LMTypeCaptionSize, LMTypeLabelWeight);
            NSDictionary *attrs = [NSDictionary dictionaryWithObjectsAndKeys:
                f, NSFontAttributeName, LMRawColor(p.muted), NSForegroundColorAttributeName, nil];
            NSSize ts = [k->label sizeWithAttributes:attrs];
            [k->label drawAtPoint:NSMakePoint(NSMidX(r) - ts.width * 0.5, NSMidY(r) - ts.height * 0.5) withAttributes:attrs];
        } else if ([k->kind isEqual:@"emoji"]) {
            NSFont *f = LMFont(22.0, NO);
            NSDictionary *attrs = [NSDictionary dictionaryWithObjectsAndKeys:
                f, NSFontAttributeName, fg, NSForegroundColorAttributeName, nil];
            NSSize ts = [k->label sizeWithAttributes:attrs];
            [k->label drawAtPoint:NSMakePoint(NSMidX(r) - ts.width * 0.5, NSMidY(r) - ts.height * 0.5) withAttributes:attrs];
        } else {
            CGFloat ptSz = (([k->kind isEqual:@"char"] || [k->kind isEqual:@"literal"]) && [k->label length] == 1) ? 18.0 : (isUtility ? 12.0 : 13.0);
            NSFont *f = LMFontWeight(ptSz, ([k->kind isEqual:@"mod"] ? LMTypeActionWeight : LMTypeMediumWeight));
            NSDictionary *attrs = [NSDictionary dictionaryWithObjectsAndKeys:
                f, NSFontAttributeName, fg, NSForegroundColorAttributeName, nil];
            NSSize ts = [k->label sizeWithAttributes:attrs];
            [k->label drawAtPoint:NSMakePoint(NSMidX(r) - ts.width * 0.5, NSMidY(r) - ts.height * 0.5) withAttributes:attrs];
        }

        if (k->altLabel) {
            NSFont *hf = LMFontWeight(10.0, LMTypeActionWeight);
            NSDictionary *hattrs = [NSDictionary dictionaryWithObjectsAndKeys:
                hf, NSFontAttributeName, LMRawColor(p.muted), NSForegroundColorAttributeName, nil];
            NSSize hs = [k->altLabel sizeWithAttributes:hattrs];
            [k->altLabel drawAtPoint:NSMakePoint(NSMaxX(r) - hs.width - 5.0, NSMinY(r) + 2.0) withAttributes:hattrs];
        }
    }

    // 3. Tapered glide/swipe ribbon trail
    if ([trailSamples count] >= 2) {
        NSColor *acc = LMRawColor(p.accentFill);
        NSUInteger cnt = [trailSamples count];
        for (NSUInteger i = 1; i < cnt; i++) {
            double t = (double)i / (double)(cnt - 1);
            NSPoint p0 = [[trailSamples objectAtIndex:i - 1] pointValue];
            NSPoint p1 = [[trailSamples objectAtIndex:i] pointValue];
            NSBezierPath *seg = [NSBezierPath bezierPath];
            [seg setLineCapStyle:NSRoundLineCapStyle];
            [seg setLineWidth:LMReducedMotion() ? 3.5 : (2.0 + t * 7.0)];
            [seg moveToPoint:p0];
            [seg lineToPoint:p1];
            [[acc colorWithAlphaComponent:LMReducedMotion() ? 0.55 : (0.18 + t * 0.65)] setStroke];
            [seg stroke];
        }
    }

    // 4. Long-press / flick-up popup strip
    for (OSKTouchState *ts in [touches allValues]) {
        if (!ts->popupActive || !ts->downKey || ![ts->downKey->longPressItems count]) continue;
        NSArray *alts = ts->downKey->longPressItems;
        CGFloat itemW = 36.0, itemH = 38.0;
        CGFloat popW = [alts count] * itemW + 8.0;
        CGFloat popX = MAX(4.0, MIN(NSWidth(b) - popW - 4.0, NSMinX(ts->downKey->rect) - 4.0));
        CGFloat popY = MAX(2.0, NSMinY(ts->downKey->rect) - itemH - 6.0);
        NSRect pr = NSMakeRect(popX, popY, popW, itemH);
        NSBezierPath *pop = [NSBezierPath bezierPathWithRoundedRect:pr xRadius:10.0 yRadius:10.0];
        [LMRawColor(p.headerBg) setFill];
        [pop fill];
        [LMRawColor(p.borderStrong) setStroke];
        [pop setLineWidth:1.2];
        [pop stroke];
        for (int i = 0; i < (int)[alts count]; i++) {
            NSRect ir = NSMakeRect(popX + 4.0 + i * itemW, popY + 3.0, itemW, itemH - 6.0);
            BOOL sel = (i == ts->popupIndex);
            if (sel) {
                [LMRawColor(p.accentFill) setFill];
                [[NSBezierPath bezierPathWithRoundedRect:ir xRadius:7.0 yRadius:7.0] fill];
            }
            NSString *ch = [alts objectAtIndex:i];
            NSFont *f = LMFontWeight(17.0, LMTypeActionWeight);
            NSDictionary *attrs = [NSDictionary dictionaryWithObjectsAndKeys:
                f, NSFontAttributeName,
                sel ? LMRawColor(p.onAccent) : LMRawColor(p.ink),
                NSForegroundColorAttributeName, nil];
            NSSize tsSz = [ch sizeWithAttributes:attrs];
            [ch drawAtPoint:NSMakePoint(NSMidX(ir) - tsSz.width * 0.5, NSMidY(ir) - tsSz.height * 0.5) withAttributes:attrs];
        }
    }

    // 5. Floating drag-handle footer pill
    if (floating && !NSIsEmptyRect(dragHandleRect)) {
        NSRect pill = NSMakeRect(NSMidX(b) - 22.0, NSHeight(b) - 12.0, 44.0, 4.0);
        [LMRawColor(p.borderStrong) setFill];
        [[NSBezierPath bezierPathWithRoundedRect:pill xRadius:2.0 yRadius:2.0] fill];
    }
}
@end

@implementation OSKController
- (void)dealloc {
    [self close];
    [activeOutput release];
    [super dealloc];
}
- (void)reportDockedDepth:(int)depth {
    if (![activeOutput length]) return;
    if (depth) depth += tabletClearance;
    sendEvent([NSDictionary dictionaryWithObjectsAndKeys:@"launcherDockKeyboard", @"kind",
        activeOutput, @"output", [NSNumber numberWithInt:depth], @"depth", nil]);
}
- (void)close {
    [view cancelTouches];
    if (win) {
        if (!floating) [self reportDockedDepth:0];
        [win close];
        [win release];
        win = nil;
    }
    [view release];
    view = nil;
}
- (void)updateRoom:(NSSize)size onOutput:(NSString *)name {
    if (!win || !floating || ![name isEqual:activeOutput] || NSEqualSizes(size, room)) return;
    room = size;
    [self applyLayoutSize];
}
- (void)setTabletClearance:(int)clearance onOutput:(NSString *)name {
    if (tabletClearance == clearance && (!win || [activeOutput isEqual:name])) return;
    tabletClearance = clearance;
    if (win && !floating) {
        BOOL same = [activeOutput isEqual:name];
        [GSCurrentServer() setDesktopMarginTop:0 right:0
            bottom:same ? clearance : 0 left:0 zone:-2 forWindow:[win windowNumber]];
        if (same || !clearance) [self reportDockedDepth:(int)ceil(NSHeight([win frame]))];
    }
}
- (CGFloat)floatingWidth {
    return room.width > 2 * LMSpace2 ? MIN(LMSizeOskFloatWidth, room.width - 2 * LMSpace2)
                                     : LMSizeOskFloatWidth;
}
- (void)applyLayoutSize {
    if (!win || !view) return;
    CGFloat w = floating ? [self floatingWidth] : NSWidth([win frame]);
    CGFloat h = [view preferredHeightForWidth:w];
    if (fabs(NSHeight([win frame]) - h) > 0.5 || (floating && fabs(NSWidth([win frame]) - w) > 0.5)) {
        OSKView *retainedView = [view retain];
        [view cancelTouches];
        [win close];
        [win release];
        win = nil;
        [retainedView setFrame:NSMakeRect(0, 0, w, h)];
        [retainedView rebuildKeys];
        unsigned anchors = floating ? (1 | 4) : (2 | 4 | 8);
        int zone = floating ? 0 : (int)ceil(h);
        win = [[LayerWindow alloc] initOn:([activeOutput length] ? activeOutput : nil)
                                     view:retainedView
                                     role:@"lumenstep-osk"
                                    layer:Overlay
                                  anchors:anchors
                                     zone:zone
                                   bottom:floating ? 0 : tabletClearance];
        if (!floating) [self reportDockedDepth:win ? zone : 0];
        if (!win) {
            [retainedView release];
            [view release];
            view = nil;
            return;
        }
        [win setKeyboardActive:NO];
        if (floating) {
            [self placeFloatingAt:position commit:NO];
        }
        [retainedView release];
        return;
    }
    if (floating) [self placeFloatingAt:position commit:NO];
}
- (NSPoint)floatingOrigin { return position; }
- (void)placeFloatingAt:(NSPoint)origin commit:(BOOL)commit {
    if (!win || !floating) return;
    // The layer has no exclusive zone. Its margins start inside the panel
    // and any fixed Dock, in logical points on this output.
    NSSize size = [win frame].size;
    CGFloat right = MAX(0, room.width - size.width - LMSpace2);
    CGFloat bottom = MAX(0, room.height - size.height - LMSpace2);
    position.x = MIN(right, MAX(LMSpace2, round(origin.x)));
    position.y = MIN(bottom, MAX(LMSpace2, round(origin.y)));
    [win setTop:position.y right:0 left:position.x];
    if (commit) {
        sendEvent([NSDictionary dictionaryWithObjectsAndKeys:
            @"oskSetFloat", @"kind",
            [NSNumber numberWithBool:YES], @"floating",
            [NSNumber numberWithInt:position.x], @"x",
            [NSNumber numberWithInt:position.y], @"y", nil]);
    }
}
- (void)receive:(NSDictionary *)message room:(NSSize)size {
    BOOL present = number(message, @"present") != 0;
    if (!present) {
        [self close];
        return;
    }
    NSString *outName = [message objectForKey:@"output"] ?: @"";
    BOOL wantFloat = number(message, @"floating") != 0;
    if (!win || ![outName isEqual:activeOutput] || wantFloat != floating) {
        [self close];
        [activeOutput release];
        activeOutput = [outName copy];
        room = size;
        floating = wantFloat;
        position = NSMakePoint(number(message, @"floatX"), number(message, @"floatY"));
        view = [[OSKView alloc] initWithKeyboardController:self];
        [view updateState:message];
        CGFloat w = floating ? [self floatingWidth] : 960.0;
        CGFloat h = [view preferredHeightForWidth:w];
        [view setFrame:NSMakeRect(0, 0, w, h)];
        unsigned anchors = floating ? (1 | 4) : (2 | 4 | 8); // Top|Left or Bottom|Left|Right
        int zone = floating ? 0 : (int)ceil(h);
        win = [[LayerWindow alloc] initOn:([outName length] ? outName : nil)
                                     view:view
                                     role:@"lumenstep-osk"
                                    layer:Overlay
                                  anchors:anchors
                                     zone:zone
                                   bottom:floating ? 0 : tabletClearance];
        if (!floating) [self reportDockedDepth:win ? zone : 0];
        if (!win) {
            [view release];
            view = nil;
            return;
        }
        [win setKeyboardActive:NO];
        if (floating) {
            [self placeFloatingAt:position commit:NO];
        }
        return;
    }
    [self updateRoom:size onOutput:outName];
    [view updateState:message];
}
@end
