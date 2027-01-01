// SPDX-License-Identifier: GPL-2.0-or-later
// Unified Quick Settings popover with main controls, customizable "Edit tiles"
// view, and in-popover navigation into function-specific sub-areas.

static void qsDrawEditTilesIcon(CGFloat cx, CGFloat cy, CGFloat size, NSColor *color) {
    CGFloat s = size / 18.0;
    [NSGraphicsContext saveGraphicsState];
    [color setStroke];
    [color setFill];
    NSBezierPath *tl = [NSBezierPath bezierPathWithRoundedRect:
        NSMakeRect(cx - 6.8 * s, cy - 6.2 * s, 6.2 * s, 5.2 * s) xRadius:1.2 * s yRadius:1.2 * s];
    [tl fill];
    NSBezierPath *tr = [NSBezierPath bezierPathWithRoundedRect:
        NSMakeRect(cx + 0.8 * s, cy - 6.2 * s, 6.0 * s, 5.2 * s) xRadius:1.2 * s yRadius:1.2 * s];
    [tr fill];
    NSBezierPath *bl = [NSBezierPath bezierPathWithRoundedRect:
        NSMakeRect(cx - 6.8 * s, cy + 0.8 * s, 6.2 * s, 5.2 * s) xRadius:1.2 * s yRadius:1.2 * s];
    [bl fill];
    // Small pencil at bottom-right
    NSBezierPath *pen = [NSBezierPath bezierPath];
    [pen moveToPoint:NSMakePoint(cx + 1.0 * s, cy + 6.0 * s)];
    [pen lineToPoint:NSMakePoint(cx + 1.4 * s, cy + 3.6 * s)];
    [pen lineToPoint:NSMakePoint(cx + 5.2 * s, cy - 0.1 * s)];
    [pen lineToPoint:NSMakePoint(cx + 7.1 * s, cy + 1.8 * s)];
    [pen lineToPoint:NSMakePoint(cx + 3.3 * s, cy + 5.5 * s)];
    [pen closePath];
    [pen fill];
    [NSGraphicsContext restoreGraphicsState];
}

static void qsDrawGearIcon(CGFloat cx, CGFloat cy, CGFloat size, NSColor *color) {
    double outerR = size * 0.46, innerR = size * 0.34, holeR = size * 0.16;
    const int teeth = 8;
    const double step = (2.0 * M_PI) / teeth;
    NSBezierPath *gear = [NSBezierPath bezierPath];
    [gear setWindingRule:NSEvenOddWindingRule];
    for (int i = 0; i < teeth; ++i) {
        double a0 = i * step;
        double fracs[4] = {0.0, 0.24, 0.50, 0.72};
        double rads[4] = {innerR, outerR, outerR, innerR};
        for (int j = 0; j < 4; ++j) {
            double ang = a0 + fracs[j] * step - M_PI_2;
            NSPoint pt = NSMakePoint(cx + rads[j] * cos(ang), cy + rads[j] * sin(ang));
            if (i == 0 && j == 0) [gear moveToPoint:pt];
            else [gear lineToPoint:pt];
        }
    }
    [gear closePath];
    [gear appendBezierPathWithOvalInRect:NSMakeRect(cx - holeR, cy - holeR, holeR * 2.0, holeR * 2.0)];
    [color setFill];
    [gear fill];
}

static void qsDrawPowerIcon(CGFloat cx, CGFloat cy, CGFloat size, NSColor *color) {
    CGFloat r = size * 0.38;
    NSBezierPath *arc = [NSBezierPath bezierPath];
    [arc setLineWidth:MAX(1.4, size * 0.12)];
    [arc setLineCapStyle:NSRoundLineCapStyle];
    [arc appendBezierPathWithArcWithCenter:NSMakePoint(cx, cy + 0.5)
                                    radius:r startAngle:-52 endAngle:232 clockwise:NO];
    [color setStroke];
    [arc stroke];
    NSBezierPath *stem = [NSBezierPath bezierPath];
    [stem setLineWidth:MAX(1.4, size * 0.12)];
    [stem setLineCapStyle:NSRoundLineCapStyle];
    [stem moveToPoint:NSMakePoint(cx, cy - r * 1.15)];
    [stem lineToPoint:NSMakePoint(cx, cy - r * 0.05)];
    [stem stroke];
}

static void qsDrawSunIcon(CGFloat cx, CGFloat cy, CGFloat size, NSColor *color) {
    CGFloat s = size / 18.0;
    [color setStroke];
    [color setFill];
    [[NSBezierPath bezierPathWithOvalInRect:NSMakeRect(cx - 3.3 * s, cy - 3.3 * s, 6.6 * s, 6.6 * s)] fill];
    NSBezierPath *rays = [NSBezierPath bezierPath];
    [rays setLineWidth:MAX(1.2, 1.5 * s)];
    [rays setLineCapStyle:NSRoundLineCapStyle];
    for (int i = 0; i < 8; ++i) {
        double a = i * (M_PI * 0.25);
        [rays moveToPoint:NSMakePoint(cx + 5.1 * s * cos(a), cy + 5.1 * s * sin(a))];
        [rays lineToPoint:NSMakePoint(cx + 7.2 * s * cos(a), cy + 7.2 * s * sin(a))];
    }
    [rays stroke];
}

static void qsDrawThemeSplitIcon(CGFloat cx, CGFloat cy, CGFloat size, NSColor *color) {
    CGFloat r = size * 0.39;
    NSBezierPath *ring = [NSBezierPath bezierPathWithOvalInRect:NSMakeRect(cx - r, cy - r, r * 2.0, r * 2.0)];
    [ring setLineWidth:MAX(1.3, size * 0.095)];
    [color setStroke];
    [ring stroke];
    NSBezierPath *half = [NSBezierPath bezierPath];
    [half appendBezierPathWithArcWithCenter:NSMakePoint(cx, cy) radius:r - 0.5 startAngle:90 endAngle:270 clockwise:NO];
    [half closePath];
    [color setFill];
    [half fill];
}

static void qsDrawModesIcon(CGFloat cx, CGFloat cy, CGFloat size, NSColor *color) {
    CGFloat r = size * 0.40;
    NSBezierPath *outer = [NSBezierPath bezierPathWithOvalInRect:NSMakeRect(cx - r, cy - r, r * 2.0, r * 2.0)];
    [outer setLineWidth:MAX(1.4, size * 0.11)];
    [color setStroke];
    [outer stroke];
    NSBezierPath *bar = [NSBezierPath bezierPath];
    [bar setLineWidth:MAX(1.4, size * 0.11)];
    [bar setLineCapStyle:NSRoundLineCapStyle];
    [bar moveToPoint:NSMakePoint(cx - r * 0.46, cy)];
    [bar lineToPoint:NSMakePoint(cx + r * 0.46, cy)];
    [bar stroke];
}

static void qsDrawCaptureIcon(CGFloat cx, CGFloat cy, CGFloat size, NSColor *color) {
    CGFloat r = size * 0.24;
    [color setFill];
    [[NSBezierPath bezierPathWithOvalInRect:NSMakeRect(cx - r, cy - r, r * 2.0, r * 2.0)] fill];
    NSBezierPath *p = [NSBezierPath bezierPath];
    [p setLineWidth:MAX(1.25, size * 0.09)];
    [p setLineCapStyle:NSRoundLineCapStyle];
    CGFloat d = size * 0.40, k = size * 0.18;
    [p moveToPoint:NSMakePoint(cx - d, cy - k)]; [p lineToPoint:NSMakePoint(cx - d, cy - d)]; [p lineToPoint:NSMakePoint(cx - k, cy - d)];
    [p moveToPoint:NSMakePoint(cx + k, cy - d)]; [p lineToPoint:NSMakePoint(cx + d, cy - d)]; [p lineToPoint:NSMakePoint(cx + d, cy - k)];
    [p moveToPoint:NSMakePoint(cx + d, cy + k)]; [p lineToPoint:NSMakePoint(cx + d, cy + d)]; [p lineToPoint:NSMakePoint(cx + k, cy + d)];
    [p moveToPoint:NSMakePoint(cx - k, cy + d)]; [p lineToPoint:NSMakePoint(cx - d, cy + d)]; [p lineToPoint:NSMakePoint(cx - d, cy + k)];
    [color setStroke];
    [p stroke];
}

static void qsDrawShareIcon(CGFloat cx, CGFloat cy, CGFloat size, NSColor *color) {
    CGFloat r = size * 0.36;
    NSBezierPath *p = [NSBezierPath bezierPath];
    [p setLineWidth:MAX(1.3, size * 0.095)];
    [p setLineCapStyle:NSRoundLineCapStyle];
    [p setLineJoinStyle:NSRoundLineJoinStyle];
    [p appendBezierPathWithArcWithCenter:NSMakePoint(cx, cy) radius:r startAngle:205 endAngle:335 clockwise:NO];
    [p moveToPoint:NSMakePoint(cx + r * 0.85, cy - r * 0.42)];
    [p lineToPoint:NSMakePoint(cx + r * 0.42, cy - r * 0.42)];
    [p moveToPoint:NSMakePoint(cx + r * 0.85, cy - r * 0.42)];
    [p lineToPoint:NSMakePoint(cx + r * 0.85, cy - r * 0.82)];
    [p moveToPoint:NSMakePoint(cx - r * 0.85, cy + r * 0.42)];
    [p lineToPoint:NSMakePoint(cx - r * 0.42, cy + r * 0.42)];
    [p moveToPoint:NSMakePoint(cx - r * 0.85, cy + r * 0.42)];
    [p lineToPoint:NSMakePoint(cx - r * 0.85, cy + r * 0.82)];
    [color setStroke];
    [p stroke];
    NSBezierPath *bot = [NSBezierPath bezierPath];
    [bot setLineWidth:MAX(1.3, size * 0.095)];
    [bot setLineCapStyle:NSRoundLineCapStyle];
    [bot appendBezierPathWithArcWithCenter:NSMakePoint(cx, cy) radius:r startAngle:25 endAngle:155 clockwise:NO];
    [bot stroke];
}

// A cup of coffee: the battery stays with Battery Saver.
static void qsDrawAwakeIcon(CGFloat cx, CGFloat cy, CGFloat size, NSColor *color) {
    CGFloat s = size / 18.0;
    NSBezierPath *cup = [NSBezierPath bezierPath];
    [cup moveToPoint:NSMakePoint(cx - 6.5 * s, cy - 1.0 * s)];
    [cup lineToPoint:NSMakePoint(cx + 3.5 * s, cy - 1.0 * s)];
    [cup lineToPoint:NSMakePoint(cx + 3.5 * s, cy + 3.5 * s)];
    [cup curveToPoint:NSMakePoint(cx + 0.5 * s, cy + 7.0 * s)
        controlPoint1:NSMakePoint(cx + 3.5 * s, cy + 5.8 * s) controlPoint2:NSMakePoint(cx + 2.3 * s, cy + 7.0 * s)];
    [cup lineToPoint:NSMakePoint(cx - 3.5 * s, cy + 7.0 * s)];
    [cup curveToPoint:NSMakePoint(cx - 6.5 * s, cy + 3.5 * s)
        controlPoint1:NSMakePoint(cx - 5.3 * s, cy + 7.0 * s) controlPoint2:NSMakePoint(cx - 6.5 * s, cy + 5.8 * s)];
    [cup closePath];
    [color setFill];
    [cup fill];
    NSBezierPath *lines = [NSBezierPath bezierPath];
    [lines setLineWidth:MAX(1.25, 1.5 * s)];
    [lines setLineCapStyle:NSRoundLineCapStyle];
    [lines moveToPoint:NSMakePoint(cx + 3.5 * s, cy + 0.2 * s)];
    [lines curveToPoint:NSMakePoint(cx + 3.5 * s, cy + 4.6 * s)
          controlPoint1:NSMakePoint(cx + 8.0 * s, cy - 0.2 * s) controlPoint2:NSMakePoint(cx + 8.0 * s, cy + 5.0 * s)];
    for (int i = 0; i < 2; ++i) {
        CGFloat x = cx + (i ? 0.7 : -3.7) * s;
        [lines moveToPoint:NSMakePoint(x, cy - 3.6 * s)];
        [lines lineToPoint:NSMakePoint(x, cy - 6.6 * s)];
    }
    [color setStroke];
    [lines stroke];
}

static void qsDrawTileIcon(NSString *icon, CGFloat cx, CGFloat cy, CGFloat size, BOOL active, NSColor *color) {
    NSRect box = NSMakeRect(cx - size * 0.5, cy - size * 0.5, size, size);
    if ([icon isEqual:@"wifi"]) {
        connDrawWifiSignal(active ? 4 : 1, NO, cx, cy, size * 0.92, color, [color colorWithAlphaComponent:0.32]);
    } else if ([icon isEqual:@"bluetooth"]) {
        drawBluetoothRune(cx, cy, size / 16.0, color);
    } else if ([icon isEqual:@"cast"]) {
        connDrawCastGlyph(cx, cy, size, color);
    } else if ([icon isEqual:@"capture"]) {
        qsDrawCaptureIcon(cx, cy, size, color);
    } else if ([icon isEqual:@"modes"]) {
        qsDrawModesIcon(cx, cy, size, color);
    } else if ([icon isEqual:@"share"]) {
        qsDrawShareIcon(cx, cy, size, color);
    } else if ([icon isEqual:@"mic"]) {
        drawPrivacyMicIcon(cx, cy, size * 0.88, !active, color);
    } else if ([icon isEqual:@"camera"]) {
        drawPrivacyCameraIcon(cx, cy, size * 0.88, color);
    } else if ([icon isEqual:@"theme"]) {
        qsDrawThemeSplitIcon(cx, cy, size, color);
    } else if ([icon isEqual:@"keyboard"]) {
        LMDrawIcon(LMIconKeyboard, box, color, NO);
    } else if ([icon isEqual:@"stylus"]) {
        drawDeviceIcon(@"stylus", cx, cy, size * 0.94, color);
    } else if ([icon isEqual:@"airplane"]) {
        drawStatusAirplaneIcon(cx, cy, size * 0.95, color);
    } else if ([icon isEqual:@"hotspot"]) {
        drawDeviceIcon(@"phone", cx, cy, size * 0.92, color);
    } else if ([icon isEqual:@"vpn"]) {
        connDrawVpn(cx, cy, size * 0.92, color);
    } else if ([icon isEqual:@"battery_saver"]) {
        drawStatusBatteryGlyph(NSMakeRect(cx - 9.0, cy - 5.0, 18.0, 10.0),
                               active ? 80 : 45, NO, YES, NO, NO, color, YES);
    } else if ([icon isEqual:@"awake"]) {
        qsDrawAwakeIcon(cx, cy, size, color);
    } else if ([icon isEqual:@"captions"]) {
        [color setStroke];
        mediaSymbol(4, NSMakePoint(cx, cy), NO, size / 22.0);
    } else if ([icon isEqual:@"clipboard"]) {
        LMDrawIcon(LMIconCopy, box, color, NO);
    } else if ([icon isEqual:@"motion"]) {
        LMDrawIcon(LMIconRefresh, box, color, NO);
    } else if ([icon isEqual:@"tint"]) {
        LMDrawIcon(LMIconStar, box, color, NO);
    } else if ([icon isEqual:@"display"]) {
        LMDrawIcon(LMIconComputer, box, color, NO);
    } else if ([icon isEqual:@"rotate"]) {
        LMDrawIcon(LMIconRefresh, box, color, NO);
    } else if ([icon isEqual:@"brightness"]) {
        qsDrawSunIcon(cx, cy, size * 0.95, color);
    } else if ([icon isEqual:@"shield"]) {
        connDrawVpn(cx, cy, size * 0.92, color);
    } else {
        LMDrawIcon(LMIconSliders, box, color, NO);
    }
}

static void qsDrawWrappedCenterText(NSString *text, NSRect box, NSDictionary *attrs) {
    if (![text length] || NSWidth(box) <= 2) return;
    NSMutableParagraphStyle *ps = [[[NSMutableParagraphStyle alloc] init] autorelease];
    [ps setAlignment:NSCenterTextAlignment];
    [ps setLineBreakMode:NSLineBreakByWordWrapping];
    NSMutableDictionary *copy = [NSMutableDictionary dictionaryWithDictionary:attrs];
    [copy setObject:ps forKey:NSParagraphStyleAttributeName];
    [text drawInRect:box withAttributes:copy];
}

// ---------------------------------------------------------------------------
// Quick Settings Controls & View
// ---------------------------------------------------------------------------

@interface QuickSettingsControls : NSObject {
    LayerWindow *window;
    int serial;
}
- (void)receive:(NSDictionary *)message;
- (void)close:(NSString *)action;
- (void)syncOutputs:(NSDictionary *)walls;
@end

@class QuickLevel;
@protocol QuickLevelOwner <NSObject>
- (void)level:(QuickLevel *)level changedTo:(int)value;
- (void)levelSettled;
@end

// A drawn slider's level, and the device it was set for.
@interface QuickLevel : NSObject <LiveLevelOwner> {
@public
    LiveLevel *live;
    NSString *key, *device;
    id<QuickLevelOwner> card;   // not retained
}
- (id)initWithKey:(NSString *)name card:(id<QuickLevelOwner>)view;
- (int)shown:(int)report device:(NSString *)source;
@end

@implementation QuickLevel
- (id)initWithKey:(NSString *)name card:(id<QuickLevelOwner>)view {
    if ((self = [super init])) {
        key = [name copy]; card = view;
        live = [[LiveLevel alloc] initWithLevelOwner:self];
    }
    return self;
}
- (int)shown:(int)report device:(NSString *)source {
    if (device != source && ![device isEqual:source]) {
        [live forget];
        [device release]; device = [source copy];
    }
    return [live shown:report];
}
- (void)writeLevel:(int)value { [card level:self changedTo:value]; }
- (void)levelSettled:(int)value { [card levelSettled]; }
- (void)dealloc { [live stop]; [live release]; [key release]; [device release]; [super dealloc]; }
@end

static NSString *quickSettingsTitle(NSString *view) {
    NSString *title = @"Quick Settings";
    if ([view isEqual:@"edit"]) title = @"Edit tiles";
    else if ([view isEqual:@"network"]) title = @"Network";
    else if ([view isEqual:@"bluetooth"]) title = @"Bluetooth";
    else if ([view isEqual:@"sound"]) title = @"Sound & Media";
    else if ([view isEqual:@"cast"]) title = @"Cast";
    else if ([view isEqual:@"power"]) title = @"Power";
    else if ([view isEqual:@"modes"]) title = @"Modes";
    else if ([view isEqual:@"continuity"]) title = @"Phone";
    else if ([view isEqual:@"privacy"]) title = @"Privacy & Camera";
    else if ([view isEqual:@"keyboard"]) title = @"Keyboard";
    else if ([view isEqual:@"stylus"]) title = @"Stylus";
    else if ([view isEqual:@"session"]) title = @"Power & Session";
    return title;
}

@interface QuickSettingsCard : NSView <PanelPullContent, LMAccessibleCollection, NSTextFieldDelegate, QuickLevelOwner> {
    QuickSettingsControls *owner;
    NSDictionary *state;
    NSString *currentView;
    NSRect card, contentClip, headerRect;
    CGFloat scrollY, maxScrollY;
    NSMutableArray *hits; // array of dicts: id, label, rect, action, kind, payload, disabled, selected, role, section
    NSString *hoverId, *pressedId, *focusId, *rootOpenerId, *pendingOpenerId;
    // Drag reorder in Edit tiles
    NSString *dragTileId, *dragOverId;
    NSPoint dragStart, dragPoint;
    BOOL draggingTile;
    // Slider drag state
    NSString *dragSliderKey; // @"brightness", @"volume", @"inputVolume"
    NSRect dragSliderRect;
    NSDictionary *levels;   // one QuickLevel for each of those keys
    // Sound sub-area route pickers
    BOOL outPickerOpen, inPickerOpen, camPickerOpen;
    // Network WPA password prompt
    BOOL promptingWifi;
    NSString *promptSsid, *promptBssid;
    NSSecureTextField *pwField;
    // Animation
    LMSpring revealSpring, viewSpring;
    NSTimeInterval animRequested;
    BOOL revealReady, viewReady;
    CGFloat pullHeight;
    BOOL keyboardFocusVisible;
}
- (id)initWithQuickSettingsOwner:(QuickSettingsControls *)controls;
- (void)update:(NSDictionary *)message;
- (void)readLevels;
- (void)ensureHitVisible:(NSDictionary *)hit;
@end

@implementation QuickSettingsControls
- (void)close:(NSString *)action {
    if (!window) return;
    sendEvent([NSDictionary dictionaryWithObjectsAndKeys:
        @"quickSettingsControls", @"kind",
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
        [(QuickSettingsCard *)[window contentView] update:message];
        return;
    }
    [self close:@"dismiss"];
    serial = next;
    NSString *output = [message objectForKey:@"output"];
    if (![[GSCurrentServer() desktopOutputs] containsObject:output]) return;
    QuickSettingsCard *view = [[QuickSettingsCard alloc] initWithQuickSettingsOwner:self];
    [view update:message];
    window = [[LayerWindow alloc] initOn:output view:view role:@"lumenstep-menu"
        layer:Overlay anchors:AllEdges zone:-1 bottom:0];
    [window setTitle:@"Quick Settings"];
    [window setKeyboardActive:YES];
    [window makeKeyWindow];
    [window setAcceptsMouseMovedEvents:YES];
    [window makeFirstResponder:view];
    [view release];
}
@end

@implementation QuickSettingsCard
- (BOOL)isFlipped { return YES; }
- (BOOL)acceptsFirstResponder { return YES; }
- (BOOL)acceptsFirstMouse:(NSEvent *)event { return YES; }
- (NSString *)accessibilityLabel { return @"Quick Settings"; }

- (id)initWithQuickSettingsOwner:(QuickSettingsControls *)controls {
    self = [super initWithFrame:NSMakeRect(0, 0, 2, 2)];
    owner = controls;
    hits = [NSMutableArray new];
    currentView = [@"main" copy];
    NSMutableDictionary *made = [NSMutableDictionary dictionary];
    for (NSString *key in [NSArray arrayWithObjects:@"brightness", @"volume", @"inputVolume", nil])
        [made setObject:[[[QuickLevel alloc] initWithKey:key card:self] autorelease] forKey:key];
    levels = [made copy];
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
    [promptSsid release];
    [promptBssid release];
    [dragTileId release];
    [dragOverId release];
    [dragSliderKey release];
    for (QuickLevel *level in [levels allValues]) level->card = nil;
    [levels release];
    [hoverId release];
    [pressedId release];
    [focusId release];
    [rootOpenerId release];
    [pendingOpenerId release];
    [currentView release];
    [hits release];
    [state release];
    [super dealloc];
}

- (void)clearWifiPrompt {
    promptingWifi = NO;
    [promptSsid release]; promptSsid = nil;
    [promptBssid release]; promptBssid = nil;
    [pwField setStringValue:@""];
    [pwField setHidden:YES];
    if ([self window]) [[self window] makeFirstResponder:self];
}

- (void)sendMsg:(NSDictionary *)extra {
    NSMutableDictionary *msg = [NSMutableDictionary dictionaryWithObjectsAndKeys:
        @"quickSettingsControls", @"kind",
        [NSNumber numberWithInt:number(state, @"serial")], @"serial", nil];
    [msg addEntriesFromDictionary:extra];
    sendEvent(msg);
}

- (void)addHitId:(NSString *)hitId label:(NSString *)label rect:(NSRect)r
          action:(NSString *)action kind:(NSString *)kind payload:(NSDictionary *)payload
        disabled:(BOOL)disabled selected:(BOOL)selected inScroll:(BOOL)inScroll {
    NSMutableDictionary *entry = [NSMutableDictionary dictionaryWithObjectsAndKeys:
        hitId ?: @"", @"id",
        label ?: @"", @"label",
        [NSValue valueWithRect:r], @"rect",
        action ?: @"", @"action",
        kind ?: @"button", @"kind",
        [NSNumber numberWithBool:disabled], @"disabled",
        [NSNumber numberWithBool:selected], @"selected",
        [NSNumber numberWithBool:inScroll], @"inScroll", nil];
    if (payload) [entry setObject:payload forKey:@"payload"];
    [hits addObject:entry];
}

- (NSDictionary *)hitForId:(NSString *)hid {
    if (!hid) return nil;
    for (NSDictionary *h in hits) {
        if ([[h objectForKey:@"id"] isEqual:hid]) return h;
    }
    return nil;
}

- (NSDictionary *)hitAtPoint:(NSPoint)pt includingDisabled:(BOOL)includeDisabled {
    for (NSDictionary *h in [hits reverseObjectEnumerator]) {
        if (!includeDisabled && number(h, @"disabled")) continue;
        NSRect r = [[h objectForKey:@"rect"] rectValue];
        if (number(h, @"inScroll") && !NSPointInRect(pt, contentClip)) continue;
        if (NSPointInRect(pt, r)) return h;
    }
    return nil;
}

- (NSDictionary *)hitAtPoint:(NSPoint)pt {
    return [self hitAtPoint:pt includingDisabled:NO];
}

// ------------------------------------------------------------------
// Layout & Hit map builder (single source of truth for draw, hit & AT-SPI)
// ------------------------------------------------------------------

- (void)rebuildLayout {
    [hits removeAllObjects];
    if (!state) return;

    NSString *view = [state objectForKey:@"view"] ?: @"main";
    CGFloat maxCardW = MAX(260.0, NSWidth([self bounds]) - 16.0);
    CGFloat w = MIN((CGFloat)LMSizeQuickSettings, maxCardW);
    CGFloat anchor = [state objectForKey:@"x"] ? number(state, @"x") : (NSWidth([self bounds]) - w * 0.5 - 12.0);
    CGFloat x = MAX(8.0, MIN(NSWidth([self bounds]) - w - 8.0, round(anchor - w * 0.5)));
    BOOL reduced = LMReducedMotion() || number(state, @"reducedMotion");
    CGFloat slide = (reduced || pullHeight > 0) ? 0.0 : (CGFloat)((1.0 - revealSpring.value) * -8.0);
    CGFloat y = LMSizePanel + 6.0 + slide;
    CGFloat pad = 14.0;
    CGFloat left = x + pad;
    CGFloat inner = w - pad * 2.0;
    CGFloat maxCardH = MAX(260.0, NSHeight([self bounds]) - LMSizePanel - 20.0);

    CGFloat headerH = 0.0;
    CGFloat footerH = 0.0;
    CGFloat bodyContentH = 0.0;
    NSRect pwRect = NSZeroRect;

    if ([view isEqual:@"main"]) {
        // Header: [Edit tiles] [Settings] [Battery chip?] ... [Power v]
        headerH = 40.0;
        CGFloat hy = y + pad;
        [self addHitId:@"btn:edit" label:@"Edit tiles" rect:NSMakeRect(left, hy, 34.0, 32.0)
                action:@"setView" kind:@"iconButton"
               payload:[NSDictionary dictionaryWithObject:@"edit" forKey:@"view"]
              disabled:NO selected:NO inScroll:NO];
        [self addHitId:@"btn:settings" label:@"System Settings" rect:NSMakeRect(left + 42.0, hy, 34.0, 32.0)
                action:@"openSettings" kind:@"iconButton" payload:nil
              disabled:NO selected:NO inScroll:NO];
        NSDictionary *bat = [state objectForKey:@"batteryChip"];
        if ([bat isKindOfClass:[NSDictionary class]] && number(bat, @"visible")) {
            NSString *bt = [bat objectForKey:@"text"] ?: @"";
            CGFloat bw = MAX(58.0, ceil(LMMeasureTabularString(bt, shellFont(11.5, YES, LMColorInk())).width) + 34.0);
            [self addHitId:@"btn:battery" label:[bat objectForKey:@"label"] ?: @"Power"
                      rect:NSMakeRect(left + 84.0, hy, bw, 32.0)
                    action:@"setView" kind:@"batteryChip"
                   payload:[NSDictionary dictionaryWithObject:@"power" forKey:@"view"]
                  disabled:NO selected:NO inScroll:NO];
        }
        [self addHitId:@"btn:session" label:@"Power and session options"
                  rect:NSMakeRect(left + inner - 52.0, hy, 52.0, 32.0)
                action:@"setView" kind:@"powerButton"
               payload:[NSDictionary dictionaryWithObject:@"session" forKey:@"view"]
              disabled:NO selected:NO inScroll:NO];

        // Scrollable content: Brightness row, Volume row, 2-col tile grid
        CGFloat cy = 0.0;
        NSDictionary *bright = [state objectForKey:@"brightness"];
        if ([bright isKindOfClass:[NSDictionary class]] && number(bright, @"present")) {
            cy += 48.0; // brightness row + gap
        }
        cy += 50.0; // volume row + gap
        NSArray *tiles = [state objectForKey:@"tiles"];
        int tCount = (int)[tiles count];
        int rows = (tCount + 1) / 2;
        if (rows > 0) {
            cy += rows * (CGFloat)LMSizeQuickTileHeight + (rows - 1) * 8.0;
        }
        bodyContentH = cy + 2.0;

        CGFloat availBody = MAX(80.0, maxCardH - pad * 2.0 - headerH);
        CGFloat bodyH = MIN(bodyContentH, availBody);
        maxScrollY = MAX(0.0, bodyContentH - bodyH);
        scrollY = MAX(0.0, MIN(scrollY, maxScrollY));
        contentClip = NSMakeRect(left - 2.0, y + pad + headerH, inner + 10.0, bodyH);
        headerRect = NSMakeRect(left, y + pad, inner, headerH);
        card = NSMakeRect(x, y, w, pad * 2.0 + headerH + bodyH);

        CGFloat by = NSMinY(contentClip) - scrollY;
        if ([bright isKindOfClass:[NSDictionary class]] && number(bright, @"present")) {
            BOOL bEdit = number(bright, @"editable");
            CGFloat slW = inner - 46.0;
            [self addHitId:@"slider:brightness" label:@"Display brightness"
                      rect:NSMakeRect(left, by, slW, 38.0)
                    action:@"brightness" kind:@"slider"
                   payload:bright disabled:!bEdit selected:NO inScroll:YES];
            [self addHitId:@"btn:darkQuick" label:@"Dark theme"
                      rect:NSMakeRect(left + inner - 38.0, by, 38.0, 38.0)
                    action:@"toggleDark" kind:@"circleToggle"
                   payload:[NSDictionary dictionaryWithObject:[NSNumber numberWithBool:number(state, @"dark")] forKey:@"active"]
                  disabled:NO selected:number(state, @"dark") != 0 inScroll:YES];
            by += 48.0;
        }
        NSDictionary *vol = [state objectForKey:@"volume"];
        BOOL vEdit = [vol isKindOfClass:[NSDictionary class]] && number(vol, @"editable");
        CGFloat vSlW = inner - 46.0;
        [self addHitId:@"btn:volMute" label:([vol isKindOfClass:[NSDictionary class]] && number(vol, @"muted")) ? @"Unmute output" : @"Mute output"
                  rect:NSMakeRect(left, by, 38.0, 38.0)
                action:@"mute" kind:@"sliderMute"
               payload:vol disabled:!vEdit selected:([vol isKindOfClass:[NSDictionary class]] && number(vol, @"muted")) inScroll:YES];
        [self addHitId:@"slider:volume" label:@"Output volume"
                  rect:NSMakeRect(left + 38.0, by, vSlW - 38.0, 38.0)
                action:@"volume" kind:@"slider"
               payload:vol disabled:!vEdit selected:NO inScroll:YES];
        [self addHitId:@"btn:soundSub" label:@"Audio settings and output devices"
                  rect:NSMakeRect(left + inner - 38.0, by, 38.0, 38.0)
                action:@"setView" kind:@"circleButton"
               payload:[NSDictionary dictionaryWithObject:@"sound" forKey:@"view"]
              disabled:NO selected:NO inScroll:YES];
        by += 50.0;

        CGFloat colGap = 8.0;
        CGFloat colW = floor((inner - colGap) * 0.5);
        CGFloat th = (CGFloat)LMSizeQuickTileHeight;
        for (int i = 0; i < tCount; ++i) {
            NSDictionary *t = [tiles objectAtIndex:i];
            NSString *tid = [t objectForKey:@"id"] ?: @"";
            CGFloat tx = left + (i % 2) * (colW + colGap);
            CGFloat ty = by + (i / 2) * (th + 8.0);
            NSRect tr = NSMakeRect(tx, ty, colW, th);
            BOOL en = number(t, @"enabled");
            BOOL act = number(t, @"active");
            BOOL isSplit = number(t, @"split");
            if (isSplit) {
                NSRect togR = NSMakeRect(tx, ty, 46.0, th);
                NSRect bodyR = NSMakeRect(tx + 46.0, ty, colW - 46.0, th);
                [self addHitId:[NSString stringWithFormat:@"tileTog:%@", tid]
                         label:[NSString stringWithFormat:@"Toggle %@", [t objectForKey:@"title"] ?: @""]
                          rect:togR action:@"toggleTile" kind:@"tileToggle" payload:t
                      disabled:!en selected:act inScroll:YES];
                [self addHitId:[NSString stringWithFormat:@"tile:%@", tid]
                         label:[t objectForKey:@"accessibleLabel"] ?: [t objectForKey:@"title"] ?: @""
                          rect:bodyR action:@"activateTile" kind:@"tileBody" payload:t
                      disabled:!en selected:act inScroll:YES];
            } else {
                [self addHitId:[NSString stringWithFormat:@"tile:%@", tid]
                         label:[t objectForKey:@"accessibleLabel"] ?: [t objectForKey:@"title"] ?: @""
                          rect:tr action:number(t, @"canToggle") ? @"toggleTile" : @"activateTile"
                          kind:@"tileFull" payload:t
                      disabled:!en selected:act inScroll:YES];
            }
        }
        return;
    }

    if ([view isEqual:@"edit"]) {
        headerH = 42.0;
        CGFloat hy = y + pad;
        [self addHitId:@"btn:back" label:@"Back to Quick Settings" rect:NSMakeRect(left, hy, 32.0, 32.0)
                action:@"back" kind:@"backButton" payload:nil disabled:NO selected:NO inScroll:NO];
        BOOL canReset = !number(state, @"isDefaultTiles");
        NSString *selId = [state objectForKey:@"selectedEditTile"] ?: @"";
        BOOL canRemove = [selId length] > 0 && number(state, @"canRemoveTile");
        CGFloat remW = 72.0;
        NSRect remR = NSMakeRect(left + inner - remW, hy + 1.0, remW, 30.0);
        [self addHitId:@"btn:reset" label:@"Reset tiles to default"
                  rect:NSMakeRect(NSMinX(remR) - 38.0, hy, 32.0, 32.0)
                action:@"resetTiles" kind:@"iconButton" payload:nil
              disabled:!canReset selected:NO inScroll:NO];
        [self addHitId:@"btn:remove" label:@"Remove selected tile"
                  rect:remR action:@"removeTile" kind:@"pillPrimary"
               payload:[NSDictionary dictionaryWithObject:selId forKey:@"id"]
              disabled:!canRemove selected:NO inScroll:NO];

        NSArray *tiles = [state objectForKey:@"tiles"];
        int tCount = (int)[tiles count];
        int rows = MAX(1, (tCount + 1) / 2);
        CGFloat boxPad = 8.0;
        CGFloat editTileH = 46.0;
        CGFloat activeBoxH = boxPad * 2.0 + rows * editTileH + (rows - 1) * 7.0;
        CGFloat cy = activeBoxH + 14.0;

        NSArray *catalog = [state objectForKey:@"catalog"];
        for (NSDictionary *cat in catalog) {
            NSArray *cTiles = [cat objectForKey:@"tiles"];
            int cRows = ((int)[cTiles count] + 3) / 4;
            cy += 28.0 + cRows * 74.0 + 10.0;
        }
        bodyContentH = cy + 4.0;
        CGFloat availBody = MAX(120.0, maxCardH - pad * 2.0 - headerH);
        CGFloat bodyH = MIN(bodyContentH, availBody);
        maxScrollY = MAX(0.0, bodyContentH - bodyH);
        scrollY = MAX(0.0, MIN(scrollY, maxScrollY));
        contentClip = NSMakeRect(left - 2.0, y + pad + headerH, inner + 10.0, bodyH);
        headerRect = NSMakeRect(left, y + pad, inner, headerH);
        card = NSMakeRect(x, y, w, pad * 2.0 + headerH + bodyH);

        CGFloat by = NSMinY(contentClip) - scrollY;
        CGFloat colGap = 7.0;
        CGFloat colW = floor((inner - boxPad * 2.0 - colGap) * 0.5);
        for (int i = 0; i < tCount; ++i) {
            NSDictionary *t = [tiles objectAtIndex:i];
            NSString *tid = [t objectForKey:@"id"] ?: @"";
            CGFloat tx = left + boxPad + (i % 2) * (colW + colGap);
            CGFloat ty = by + boxPad + (i / 2) * (editTileH + 7.0);
            BOOL sel = [selId isEqual:tid];
            [self addHitId:[NSString stringWithFormat:@"editTile:%@", tid]
                     label:[NSString stringWithFormat:@"%@, active tile. Drag or use Shift+Arrow to reorder", [t objectForKey:@"title"] ?: @""]
                      rect:NSMakeRect(tx, ty, colW, editTileH)
                    action:@"selectEditTile" kind:@"editTile" payload:t
                  disabled:NO selected:sel inScroll:YES];
        }
        by += activeBoxH + 14.0;

        CGFloat catGap = 8.0;
        CGFloat catCellW = floor((inner - catGap * 3.0) / 4.0);
        for (NSDictionary *cat in catalog) {
            by += 28.0;
            NSArray *cTiles = [cat objectForKey:@"tiles"];
            int count = (int)[cTiles count];
            for (int i = 0; i < count; ++i) {
                NSDictionary *ct = [cTiles objectAtIndex:i];
                NSString *tid = [ct objectForKey:@"id"] ?: @"";
                BOOL added = number(ct, @"added");
                CGFloat cx0 = left + (i % 4) * (catCellW + catGap);
                CGFloat cy0 = by + (i / 4) * 74.0;
                [self addHitId:[NSString stringWithFormat:@"catTile:%@", tid]
                         label:added ? [NSString stringWithFormat:@"%@, already added", [ct objectForKey:@"title"] ?: @""]
                                     : [NSString stringWithFormat:@"Add %@", [ct objectForKey:@"title"] ?: @""]
                          rect:NSMakeRect(cx0, cy0, catCellW, 70.0)
                        action:@"addTile" kind:@"catalogTile" payload:ct
                      disabled:added selected:added inScroll:YES];
            }
            int cRows = (count + 3) / 4;
            by += cRows * 74.0 + 10.0;
        }
        return;
    }

    // Sub-area views share a consistent header [<- Title ... optional switch] + scrollable body + footer Settings button
    headerH = 42.0;
    footerH = [view isEqual:@"session"] ? 0.0 : 42.0;
    CGFloat hy = y + pad;
    [self addHitId:@"btn:back" label:@"Back to Quick Settings" rect:NSMakeRect(left, hy, 32.0, 32.0)
            action:@"back" kind:@"backButton" payload:nil disabled:NO selected:NO inScroll:NO];

    NSDictionary *sub = [state objectForKey:@"subarea"];
    if (![sub isKindOfClass:[NSDictionary class]]) sub = [NSDictionary dictionary];

    // Header master switch for Wi-Fi / Bluetooth / DND
    if ([view isEqual:@"network"] && number(sub, @"wifiHardware")) {
        BOOL wOn = number(sub, @"wireless");
        [self addHitId:@"sub:wifiSwitch" label:@"Wi-Fi"
                  rect:NSMakeRect(left + inner - 38.0, hy + 4.0, 38.0, 24.0)
                action:@"networkAction" kind:@"switch"
               payload:[NSDictionary dictionaryWithObjectsAndKeys:@"wifiPower", @"sub",
                        [NSNumber numberWithBool:!wOn], @"enabled", nil]
              disabled:!number(sub, @"wifiAllowed") selected:wOn inScroll:NO];
    } else if ([view isEqual:@"bluetooth"] && number(sub, @"present")) {
        BOOL bOn = number(sub, @"powered");
        [self addHitId:@"sub:btSwitch" label:@"Bluetooth"
                  rect:NSMakeRect(left + inner - 38.0, hy + 4.0, 38.0, 24.0)
                action:@"bluetoothAction" kind:@"switch"
               payload:[NSDictionary dictionaryWithObjectsAndKeys:@"power", @"sub",
                        [NSNumber numberWithBool:!bOn], @"enabled", nil]
              disabled:NO selected:bOn inScroll:NO];
    } else if ([view isEqual:@"modes"]) {
        BOOL dndOn = number(sub, @"dnd");
        [self addHitId:@"sub:dndSwitch" label:@"Do Not Disturb"
                  rect:NSMakeRect(left + inner - 38.0, hy + 4.0, 38.0, 24.0)
                action:@"modesAction" kind:@"switch"
               payload:[NSDictionary dictionaryWithObjectsAndKeys:@"dnd", @"sub",
                        [NSNumber numberWithBool:!dndOn], @"value", nil]
              disabled:NO selected:dndOn inScroll:NO];
    }

    // Measure sub-area body height
    CGFloat cy = 0.0;
    if ([view isEqual:@"network"]) {
        cy += 38.0; // connection summary line
        if (number(sub, @"wifiHardware") && number(sub, @"wireless")) {
            cy += 22.0;
            NSArray *nets = [sub objectForKey:@"networks"];
            cy += [nets count] ? ([nets count] * 42.0) : 26.0;
            if (promptingWifi) cy += 98.0;
            cy += 8.0;
        }
        NSDictionary *hs = [sub objectForKey:@"phoneHotspot"];
        if ([hs isKindOfClass:[NSDictionary class]] && number(hs, @"available")) {
            cy += 22.0 + 48.0;
        }
        NSArray *vpns = [sub objectForKey:@"vpns"];
        if ([vpns count]) cy += 22.0 + [vpns count] * 42.0;
        if ([[sub objectForKey:@"error"] length]) cy += 22.0;
    } else if ([view isEqual:@"bluetooth"]) {
        if (!number(sub, @"powered")) {
            cy += 34.0;
        } else {
            NSArray *conn = [sub objectForKey:@"connected"];
            NSArray *pair = [sub objectForKey:@"paired"];
            if ([conn count]) cy += 20.0 + [conn count] * 46.0 + 6.0;
            if ([pair count]) cy += 20.0 + [pair count] * 46.0 + 6.0;
            if (![conn count] && ![pair count]) cy += 36.0;
        }
        if ([[sub objectForKey:@"error"] length]) cy += 22.0;
    } else if ([view isEqual:@"sound"]) {
        NSArray *secs = [sub objectForKey:@"sections"];
        for (int si = 0; si < 2 && si < (int)[secs count]; ++si) {
            NSDictionary *g = [secs objectAtIndex:si];
            cy += 44.0 + 40.0; // mute+route + slider
            BOOL open = si == 0 ? outPickerOpen : inPickerOpen;
            if (open) cy += [[g objectForKey:@"devices"] count] * 34.0 + 6.0;
            cy += 10.0;
        }
        cy += 42.0 + 38.0; // live captions + now playing
    } else if ([view isEqual:@"cast"]) {
        cy += 38.0; // Screen/Window/Audio segments
        cy += 36.0; // Computer audio switch
        NSDictionary *sess = [sub objectForKey:@"session"];
        NSString *sst = [sess isKindOfClass:[NSDictionary class]] ? ([sess objectForKey:@"state"] ?: @"idle") : @"idle";
        if ([sst isEqual:@"connecting"] || [sst isEqual:@"pairing"] || [sst isEqual:@"casting"]) cy += 52.0;
        NSArray *devs = [sub objectForKey:@"devices"];
        cy += 22.0 + ([devs count] ? [devs count] * 46.0 : 32.0);
        NSString *words = castWords(sub);
        if ([words length]) cy += castWordsHeight(words, inner) + LMSpace2;
    } else if ([view isEqual:@"power"]) {
        cy += 58.0; // source + summary + bar
        cy += 22.0 + 38.0; // stay awake label + segments
        if (number(sub, @"sessionEditable") && ![[sub objectForKey:@"stayAwakeMode"] isEqual:@"off"])
            cy += 38.0; // duration segments
        NSArray *profs = [sub objectForKey:@"profiles"];
        if ([profs isKindOfClass:[NSArray class]] && [profs count] >= 2)
            cy += 22.0 + 38.0;
        else if (number(sub, @"hasBattery"))
            cy += 40.0;
        if ([[sub objectForKey:@"stayAwakeDetail"] length]) cy += 20.0;
        NSArray *periphs = [sub objectForKey:@"peripherals"];
        if ([periphs isKindOfClass:[NSArray class]] && [periphs count])
            cy += 10.0 + 20.0 + [periphs count] * 44.0;
    } else if ([view isEqual:@"stylus"]) {
        cy += number(sub, @"hasBattery") ? 58.0 : 44.0; // stylus name + battery/status + bar
        cy += 22.0 + 38.0 + 10.0; // TOOLS heading + New Note / Capture pills
        cy += 22.0 + 38.0; // TIP FEEL heading + Soft/Normal/Firm segments
        cy += 42.0; // Ignore touch while using pen switch
    } else if ([view isEqual:@"modes"]) {
        cy += 26.0 + 38.0 + 14.0; // Quiet status + timed pills
        NSDictionary *focus = [sub objectForKey:@"focus"];
        BOOL fAct = [focus isKindOfClass:[NSDictionary class]] && number(focus, @"active");
        cy += 24.0 + (fAct ? 44.0 : 38.0);
        if (number(sub, @"sharingPrivacy")) cy += 36.0;
    } else if ([view isEqual:@"continuity"]) {
        NSArray *pDevs = [sub objectForKey:@"pairedDevices"];
        cy += 22.0 + ([pDevs count] ? [pDevs count] * 44.0 : 30.0);
    } else if ([view isEqual:@"privacy"]) {
        if (number(sub, @"screenSharing")) cy += 44.0;
        NSArray *aApps = [sub objectForKey:@"activeApps"];
        NSArray *rApps = [sub objectForKey:@"recentApps"];
        if ([aApps count]) cy += 20.0 + [aApps count] * 30.0 + 6.0;
        if ([rApps count]) cy += 20.0 + [rApps count] * 32.0 + 6.0;
        if (![aApps count] && ![rApps count]) cy += 30.0;
        cy += 42.0; // mic mute button
        if (number(sub, @"canStopSharing")) cy += 40.0;
        NSDictionary *cam = [sub objectForKey:@"webcam"];
        if ([cam isKindOfClass:[NSDictionary class]] && [[cam objectForKey:@"devices"] count]) {
            cy += 24.0 + 36.0;
            if (camPickerOpen) cy += [[cam objectForKey:@"devices"] count] * 34.0;
        }
    } else if ([view isEqual:@"keyboard"]) {
        cy += 48.0 + 48.0; // layout summary + dictation row
        if (number(sub, @"oskAvailable")) cy += 44.0 + 44.0 + 44.0; // OSK + mod row + float
    } else if ([view isEqual:@"session"]) {
        if (number(sub, @"canLock")) cy += 44.0;
        if (number(sub, @"installed")) cy += 44.0; // Suspend
        cy += 44.0; // Log out / End nested
        if (number(sub, @"installed")) cy += 44.0 + 44.0; // Restart + Shut down
        cy += 44.0; // Power & Battery
    }

    bodyContentH = cy + 6.0;
    CGFloat availBody = MAX(90.0, maxCardH - pad * 2.0 - headerH - footerH);
    CGFloat bodyH = MIN(bodyContentH, availBody);
    maxScrollY = MAX(0.0, bodyContentH - bodyH);
    scrollY = MAX(0.0, MIN(scrollY, maxScrollY));
    contentClip = NSMakeRect(left - 2.0, y + pad + headerH, inner + 10.0, bodyH);
    headerRect = NSMakeRect(left, y + pad, inner, headerH);
    card = NSMakeRect(x, y, w, pad * 2.0 + headerH + bodyH + footerH);

    // Populate sub-area interactive hit targets
    CGFloat by = NSMinY(contentClip) - scrollY;
    if ([view isEqual:@"network"]) {
        by += 38.0;
        if (number(sub, @"wifiHardware") && number(sub, @"wireless")) {
            by += 22.0;
            NSArray *nets = [sub objectForKey:@"networks"];
            for (int i = 0; i < (int)[nets count]; ++i) {
                NSDictionary *n = [nets objectAtIndex:i];
                [self addHitId:[NSString stringWithFormat:@"wifi:%d", i]
                         label:[n objectForKey:@"ssid"] ?: @"Network"
                          rect:NSMakeRect(left, by, inner, 38.0)
                        action:@"netSelectWifi" kind:@"row" payload:n
                      disabled:number(n, @"connected") != 0 selected:number(n, @"connected") != 0 inScroll:YES];
                by += 42.0;
            }
            if (![nets count]) by += 26.0;
            if (promptingWifi) {
                NSRect fieldR = NSMakeRect(left + 8.0, by + 26.0, inner - 16.0, 28.0);
                if (NSIntersectsRect(fieldR, contentClip)) pwRect = fieldR;
                [self addHitId:@"wifi:cancel" label:@"Cancel password"
                          rect:NSMakeRect(left + inner - 156.0, by + 60.0, 68.0, 26.0)
                        action:@"netCancelPrompt" kind:@"pillSecondary" payload:nil
                      disabled:NO selected:NO inScroll:YES];
                [self addHitId:@"wifi:join" label:@"Connect"
                          rect:NSMakeRect(left + inner - 82.0, by + 60.0, 74.0, 26.0)
                        action:@"netSubmitPrompt" kind:@"pillPrimary" payload:nil
                      disabled:NO selected:NO inScroll:YES];
                by += 98.0;
            }
            by += 8.0;
        }
        NSDictionary *hs = [sub objectForKey:@"phoneHotspot"];
        if ([hs isKindOfClass:[NSDictionary class]] && number(hs, @"available")) {
            by += 22.0;
            BOOL hsConn = number(hs, @"connected");
            [self addHitId:@"net:hotspot" label:hsConn ? @"Disconnect Phone Hotspot" : @"Connect Phone Hotspot"
                      rect:NSMakeRect(left, by, inner, 44.0)
                    action:@"networkAction" kind:@"row"
                   payload:[NSDictionary dictionaryWithObjectsAndKeys:
                            @"toggleHotspot", @"sub",
                            [hs objectForKey:@"deviceId"] ?: @"", @"deviceId",
                            [NSNumber numberWithBool:!hsConn], @"connect", nil]
                  disabled:number(hs, @"connecting") != 0 selected:hsConn inScroll:YES];
            by += 48.0;
        }
        NSArray *vpns = [sub objectForKey:@"vpns"];
        if ([vpns count]) {
            by += 22.0;
            for (int i = 0; i < (int)[vpns count]; ++i) {
                NSDictionary *v = [vpns objectAtIndex:i];
                BOOL vOn = number(v, @"active");
                [self addHitId:[NSString stringWithFormat:@"vpn:%d", i]
                         label:[v objectForKey:@"name"] ?: @"VPN"
                          rect:NSMakeRect(left, by, inner, 38.0)
                        action:@"networkAction" kind:@"switchRow"
                       payload:[NSDictionary dictionaryWithObjectsAndKeys:
                                @"toggleVpn", @"sub",
                                [v objectForKey:@"uuid"] ?: @"", @"uuid",
                                [NSNumber numberWithBool:!vOn], @"active", nil]
                      disabled:NO selected:vOn inScroll:YES];
                by += 42.0;
            }
        }
    } else if ([view isEqual:@"bluetooth"] && number(sub, @"powered")) {
        NSArray *conn = [sub objectForKey:@"connected"];
        NSArray *pair = [sub objectForKey:@"paired"];
        if ([conn count]) {
            by += 20.0;
            for (int i = 0; i < (int)[conn count]; ++i) {
                NSDictionary *d = [conn objectAtIndex:i];
                [self addHitId:[NSString stringWithFormat:@"btConn:%d", i]
                         label:[NSString stringWithFormat:@"Disconnect %@", [d objectForKey:@"name"] ?: @"Device"]
                          rect:NSMakeRect(left, by, inner, 42.0)
                        action:@"bluetoothAction" kind:@"row"
                       payload:[NSDictionary dictionaryWithObjectsAndKeys:
                                @"disconnect", @"sub",
                                [d objectForKey:@"path"] ?: @"", @"path", nil]
                      disabled:number(d, @"connecting") != 0 selected:YES inScroll:YES];
                by += 46.0;
            }
            by += 6.0;
        }
        if ([pair count]) {
            by += 20.0;
            for (int i = 0; i < (int)[pair count]; ++i) {
                NSDictionary *d = [pair objectAtIndex:i];
                [self addHitId:[NSString stringWithFormat:@"btPair:%d", i]
                         label:[NSString stringWithFormat:@"Connect %@", [d objectForKey:@"name"] ?: @"Device"]
                          rect:NSMakeRect(left, by, inner, 42.0)
                        action:@"bluetoothAction" kind:@"row"
                       payload:[NSDictionary dictionaryWithObjectsAndKeys:
                                @"connect", @"sub",
                                [d objectForKey:@"path"] ?: @"", @"path", nil]
                      disabled:number(d, @"connecting") != 0 selected:NO inScroll:YES];
                by += 46.0;
            }
        }
    } else if ([view isEqual:@"sound"]) {
        NSArray *secs = [sub objectForKey:@"sections"];
        for (int si = 0; si < 2 && si < (int)[secs count]; ++si) {
            NSDictionary *g = [secs objectAtIndex:si];
            NSString *gk = [g objectForKey:@"key"] ?: (si == 0 ? @"sink" : @"source");
            NSString *selId = [g objectForKey:@"selected"] ?: @"";
            BOOL avail = [selId length] > 0 && number(g, @"available");
            BOOL muted = number(g, @"mute");
            [self addHitId:[NSString stringWithFormat:@"sndMute:%d", si]
                     label:[NSString stringWithFormat:@"%@ %@", muted ? @"Unmute" : @"Mute", [g objectForKey:@"title"] ?: @""]
                      rect:NSMakeRect(left, by, 38.0, 38.0)
                    action:@"mute" kind:@"circleToggle"
                   payload:[NSDictionary dictionaryWithObjectsAndKeys:
                            gk, @"mediaKind", selId, @"device",
                            [NSNumber numberWithBool:!muted], @"value", nil]
                  disabled:!avail selected:muted inScroll:YES];
            [self addHitId:[NSString stringWithFormat:@"sndRoute:%d", si]
                     label:[NSString stringWithFormat:@"Choose %@ device", [g objectForKey:@"title"] ?: @""]
                      rect:NSMakeRect(left + 44.0, by, inner - 44.0, 38.0)
                    action:@"soundTogglePicker" kind:@"row"
                   payload:[NSDictionary dictionaryWithObject:[NSNumber numberWithInt:si] forKey:@"section"]
                  disabled:[[g objectForKey:@"devices"] count] == 0
                  selected:(si == 0 ? outPickerOpen : inPickerOpen) inScroll:YES];
            by += 44.0;
            [self addHitId:(si == 0 ? @"slider:volume" : @"slider:inputVolume")
                     label:(si == 0 ? @"Output volume" : @"Input gain")
                      rect:NSMakeRect(left, by, inner, 34.0)
                    action:@"volume" kind:@"slider"
                   payload:[NSDictionary dictionaryWithObjectsAndKeys:
                            gk, @"mediaKind", selId, @"device",
                            [NSNumber numberWithInt:number(g, @"volume")], @"value",
                            [NSNumber numberWithBool:muted], @"muted",
                            [NSNumber numberWithInt:si == 0 ? 100 : 150], @"max", nil]
                  disabled:!avail selected:NO inScroll:YES];
            by += 40.0;
            BOOL open = si == 0 ? outPickerOpen : inPickerOpen;
            if (open) {
                NSArray *devs = [g objectForKey:@"devices"];
                for (int di = 0; di < (int)[devs count]; ++di) {
                    NSDictionary *d = [devs objectAtIndex:di];
                    NSString *did = [d objectForKey:@"id"] ?: @"";
                    BOOL chosen = [did isEqual:selId];
                    BOOL dAvail = number(d, @"available");
                    [self addHitId:[NSString stringWithFormat:@"sndDev:%d:%d", si, di]
                             label:[d objectForKey:@"label"] ?: @"Device"
                              rect:NSMakeRect(left + 8.0, by, inner - 16.0, 32.0)
                            action:@"mediaDevice" kind:@"deviceOption"
                           payload:[NSDictionary dictionaryWithObjectsAndKeys:
                                    gk, @"mediaKind", did, @"device",
                                    [NSNumber numberWithBool:chosen], @"chosen",
                                    [NSNumber numberWithBool:dAvail], @"available", nil]
                          disabled:!dAvail selected:chosen inScroll:YES];
                    by += 34.0;
                }
                by += 6.0;
            }
            by += 10.0;
        }
        NSDictionary *cap = [sub objectForKey:@"captions"];
        BOOL capOn = [cap isKindOfClass:[NSDictionary class]] && number(cap, @"enabled");
        [self addHitId:@"snd:captions" label:@"Live Captions"
                  rect:NSMakeRect(left, by, inner, 36.0)
                action:@"toggleCaptions" kind:@"switchRow" payload:cap
              disabled:NO selected:capOn inScroll:YES];
        by += 42.0;
        [self addHitId:@"snd:nowPlaying" label:@"Now Playing"
                  rect:NSMakeRect(left, by, inner, 32.0)
                action:@"nowPlaying" kind:@"pillSecondary" payload:nil
              disabled:NO selected:NO inScroll:YES];
    } else if ([view isEqual:@"cast"]) {
        CGFloat segW = floor((inner - 4.0) / 3.0);
        NSString *curMode = [sub objectForKey:@"sourceMode"] ?: @"screen";
        NSString *cModes[3] = { @"screen", @"window", @"audio" };
        NSString *cLabels[3] = { @"Screen", @"Window", @"Audio" };
        for (int i = 0; i < 3; ++i) {
            [self addHitId:[NSString stringWithFormat:@"castMode:%d", i] label:cLabels[i]
                      rect:NSMakeRect(left + i * (segW + 2.0), by, segW, 30.0)
                    action:@"castAction" kind:@"segment"
                   payload:[NSDictionary dictionaryWithObjectsAndKeys:
                            @"setMode", @"sub", cModes[i], @"mode", nil]
                  disabled:NO selected:[curMode isEqual:cModes[i]] inScroll:YES];
        }
        by += 38.0;
        BOOL incAud = number(sub, @"includeAudio");
        [self addHitId:@"cast:audio" label:@"Computer audio"
                  rect:NSMakeRect(left, by, inner, 30.0)
                action:@"castAction" kind:@"switchRow"
               payload:[NSDictionary dictionaryWithObjectsAndKeys:
                        @"toggleAudio", @"sub", [NSNumber numberWithBool:!incAud], @"enabled", nil]
              disabled:NO selected:incAud inScroll:YES];
        by += 36.0;
        NSDictionary *sess = [sub objectForKey:@"session"];
        NSString *sst = [sess isKindOfClass:[NSDictionary class]] ? ([sess objectForKey:@"state"] ?: @"idle") : @"idle";
        if ([sst isEqual:@"connecting"] || [sst isEqual:@"pairing"] || [sst isEqual:@"casting"]) {
            [self addHitId:@"cast:stopActive" label:[sst isEqual:@"casting"] ? @"Stop casting" : @"Cancel"
                      rect:NSMakeRect(left + inner - 62.0, by + 8.0, 56.0, 28.0)
                    action:@"castAction" kind:@"pillSecondary"
                   payload:[NSDictionary dictionaryWithObject:@"stop" forKey:@"sub"]
                  disabled:NO selected:NO inScroll:YES];
            by += 52.0;
        }
        by += 22.0;
        NSArray *devs = [sub objectForKey:@"devices"];
        for (int i = 0; i < (int)[devs count]; ++i) {
            NSDictionary *d = [devs objectAtIndex:i];
            BOOL isAct = number(d, @"active");
            BOOL online = number(d, @"online");
            [self addHitId:[NSString stringWithFormat:@"castDev:%d", i]
                     label:[d objectForKey:@"name"] ?: @"Receiver"
                      rect:NSMakeRect(left, by, inner, 42.0)
                    action:@"castAction" kind:@"row"
                   payload:[NSDictionary dictionaryWithObjectsAndKeys:
                            isAct ? @"stop" : @"cast", @"sub",
                            [d objectForKey:@"id"] ?: @"", @"targetId", nil]
                  disabled:!online && !isAct selected:isAct inScroll:YES];
            by += 46.0;
        }
    } else if ([view isEqual:@"power"]) {
        by += 58.0 + 22.0;
        NSString *sMode = [sub objectForKey:@"stayAwakeMode"] ?: @"off";
        BOOL sEdit = number(sub, @"sessionEditable");
        CGFloat sw = floor((inner - 4.0) / 3.0);
        NSString *smKeys[3] = { @"off", @"awake", @"unlocked" };
        NSString *smLabels[3] = { @"Off", @"Awake", @"Unlocked" };
        for (int i = 0; i < 3; ++i) {
            [self addHitId:[NSString stringWithFormat:@"pwrStay:%d", i] label:smLabels[i]
                      rect:NSMakeRect(left + i * (sw + 2.0), by, sw, 30.0)
                    action:@"powerAction" kind:@"segment"
                   payload:[NSDictionary dictionaryWithObjectsAndKeys:
                            @"stayAwake", @"sub", smKeys[i], @"mode",
                            [sub objectForKey:@"stayAwakeDuration"] ?: @"1h", @"duration", nil]
                  disabled:!sEdit selected:[sMode isEqual:smKeys[i]] inScroll:YES];
        }
        by += 38.0;
        if (sEdit && ![sMode isEqual:@"off"]) {
            NSString *dur = [sub objectForKey:@"stayAwakeDuration"] ?: @"1h";
            NSString *dKeys[5] = { @"30m", @"1h", @"2h", @"agents", @"indefinite" };
            CGFloat dw = floor((inner - 8.0) / 5.0);
            for (int i = 0; i < 5; ++i) {
                [self addHitId:[NSString stringWithFormat:@"pwrDur:%d", i] label:[stayAwakeDurationNames() objectAtIndex:i]
                          rect:NSMakeRect(left + i * (dw + 2.0), by, dw, 28.0)
                        action:@"powerAction" kind:@"segment"
                       payload:[NSDictionary dictionaryWithObjectsAndKeys:
                                @"stayAwake", @"sub", sMode, @"mode", dKeys[i], @"duration", nil]
                      disabled:NO selected:[dur isEqual:dKeys[i]] inScroll:YES];
            }
            by += 38.0;
        }
        NSArray *profs = [sub objectForKey:@"profiles"];
        NSArray *pLabels = [sub objectForKey:@"profileLabels"];
        if ([profs isKindOfClass:[NSArray class]] && [profs count] >= 2 && [pLabels count] == [profs count]) {
            by += 22.0;
            int pc = (int)[profs count];
            CGFloat pw = floor((inner - (pc - 1) * 2.0) / pc);
            NSString *activeP = [sub objectForKey:@"profile"] ?: @"";
            for (int i = 0; i < pc; ++i) {
                NSString *pk = [profs objectAtIndex:i];
                [self addHitId:[NSString stringWithFormat:@"pwrProf:%d", i] label:[pLabels objectAtIndex:i]
                          rect:NSMakeRect(left + i * (pw + 2.0), by, pw, 30.0)
                        action:@"powerAction" kind:@"segment"
                       payload:[NSDictionary dictionaryWithObjectsAndKeys:
                                @"profile", @"sub", pk, @"profile", nil]
                      disabled:!number(sub, @"profileEditable") selected:[activeP isEqual:pk] inScroll:YES];
            }
            by += 38.0;
        } else if (number(sub, @"hasBattery")) {
            BOOL bs = number(sub, @"saverActive") || number(sub, @"manualSaver");
            [self addHitId:@"pwr:saver" label:@"Battery Saver"
                      rect:NSMakeRect(left, by, inner, 34.0)
                    action:@"powerAction" kind:@"switchRow"
                   payload:[NSDictionary dictionaryWithObjectsAndKeys:
                            @"batterySaver", @"sub", [NSNumber numberWithBool:!bs], @"enabled", nil]
                  disabled:!sEdit selected:bs inScroll:YES];
            by += 40.0;
        }
        if ([[sub objectForKey:@"stayAwakeDetail"] length]) by += 20.0;
        NSArray *periphs = [sub objectForKey:@"peripherals"];
        if ([periphs isKindOfClass:[NSArray class]] && [periphs count]) {
            by += 10.0 + 20.0;
            for (int i = 0; i < (int)[periphs count]; ++i) {
                NSDictionary *pd = [periphs objectAtIndex:i];
                NSString *pPage = [pd objectForKey:@"opens"] ?: @"bluetooth";
                [self addHitId:[NSString stringWithFormat:@"pwrDev:%d", i]
                         label:[pd objectForKey:@"spoken"] ?: [pd objectForKey:@"name"] ?: @"Device"
                          rect:NSMakeRect(left, by, inner, 40.0)
                        action:@"openSettings" kind:@"row"
                       payload:[NSDictionary dictionaryWithObject:pPage forKey:@"page"]
                      disabled:NO selected:NO inScroll:YES];
                by += 44.0;
            }
        }
    } else if ([view isEqual:@"stylus"]) {
        by += number(sub, @"hasBattery") ? 58.0 : 44.0;
        by += 22.0;
        CGFloat bw = floor((inner - 8.0) * 0.5);
        [self addHitId:@"stylus:newNote" label:@"New Note"
                  rect:NSMakeRect(left, by, bw, 34.0)
                action:@"stylusAction" kind:@"pillSecondary"
               payload:[NSDictionary dictionaryWithObject:@"newNote" forKey:@"sub"]
              disabled:NO selected:NO inScroll:YES];
        [self addHitId:@"stylus:capture" label:@"Capture Screen"
                  rect:NSMakeRect(left + bw + 8.0, by, bw, 34.0)
                action:@"stylusAction" kind:@"pillSecondary"
               payload:[NSDictionary dictionaryWithObject:@"capture" forKey:@"sub"]
              disabled:NO selected:NO inScroll:YES];
        by += 38.0 + 10.0 + 22.0;
        BOOL canEdit = number(sub, @"canEdit");
        int pIdx = number(sub, @"pressureIndex");
        NSArray *pLbls = [sub objectForKey:@"pressureLabels"];
        if (![pLbls isKindOfClass:[NSArray class]] || [pLbls count] < 3)
            pLbls = [NSArray arrayWithObjects:@"Soft", @"Normal", @"Firm", nil];
        CGFloat tw = floor((inner - 4.0) / 3.0);
        for (int i = 0; i < 3; ++i) {
            [self addHitId:[NSString stringWithFormat:@"stylusTip:%d", i]
                     label:[NSString stringWithFormat:@"Tip feel: %@", [pLbls objectAtIndex:i]]
                      rect:NSMakeRect(left + i * (tw + 2.0), by, tw, 30.0)
                    action:@"stylusAction" kind:@"segment"
                   payload:[NSDictionary dictionaryWithObjectsAndKeys:
                            @"pressure", @"sub", [NSNumber numberWithInt:i], @"value", nil]
                  disabled:!canEdit selected:(pIdx == i) inScroll:YES];
        }
        by += 38.0;
        BOOL palm = [sub objectForKey:@"palmRejection"] ? number(sub, @"palmRejection") != 0 : YES;
        [self addHitId:@"stylus:palm" label:@"Ignore touch while using pen"
                  rect:NSMakeRect(left, by, inner, 38.0)
                action:@"stylusAction" kind:@"switchRow"
               payload:[NSDictionary dictionaryWithObjectsAndKeys:
                        @"palmRejection", @"sub", [NSNumber numberWithBool:!palm], @"enabled", nil]
              disabled:!canEdit selected:palm inScroll:YES];
    } else if ([view isEqual:@"modes"]) {
        by += 26.0;
        CGFloat qw = floor((inner - 12.0) / 3.0);
        int qSecs[3] = { 1800, 3600, 7200 };
        NSString *qLbls[3] = { @"Quiet 30m", @"Quiet 1h", @"Quiet 2h" };
        for (int i = 0; i < 3; ++i) {
            [self addHitId:[NSString stringWithFormat:@"modeQuiet:%d", i] label:qLbls[i]
                      rect:NSMakeRect(left + i * (qw + 6.0), by, qw, 32.0)
                    action:@"modesAction" kind:@"pillSecondary"
                   payload:[NSDictionary dictionaryWithObjectsAndKeys:
                            @"quietFor", @"sub", [NSNumber numberWithInt:qSecs[i]], @"seconds", nil]
                  disabled:number(sub, @"dndIndefinite") != 0 selected:NO inScroll:YES];
        }
        by += 38.0 + 14.0 + 24.0;
        NSDictionary *focus = [sub objectForKey:@"focus"];
        BOOL fAct = [focus isKindOfClass:[NSDictionary class]] && number(focus, @"active");
        if (fAct) {
            CGFloat bw = floor((inner - 8.0) * 0.5);
            [self addHitId:@"mode:focusExt" label:@"Add 15 minutes"
                      rect:NSMakeRect(left, by + 6.0, bw, 32.0)
                    action:@"modesAction" kind:@"pillSecondary"
                   payload:[NSDictionary dictionaryWithObject:@"focusExtend" forKey:@"sub"]
                  disabled:NO selected:NO inScroll:YES];
            [self addHitId:@"mode:focusStop" label:@"End Focus"
                      rect:NSMakeRect(left + bw + 8.0, by + 6.0, bw, 32.0)
                    action:@"modesAction" kind:@"pillPrimary"
                   payload:[NSDictionary dictionaryWithObject:@"focusStop" forKey:@"sub"]
                  disabled:NO selected:NO inScroll:YES];
        } else {
            CGFloat bw = floor((inner - 8.0) * 0.5);
            [self addHitId:@"mode:focus25" label:@"Focus 25m"
                      rect:NSMakeRect(left, by, bw, 32.0)
                    action:@"modesAction" kind:@"pillSecondary"
                   payload:[NSDictionary dictionaryWithObjectsAndKeys:
                            @"focusStart", @"sub", [NSNumber numberWithInt:25], @"minutes", nil]
                  disabled:NO selected:NO inScroll:YES];
            [self addHitId:@"mode:focus45" label:@"Focus 45m"
                      rect:NSMakeRect(left + bw + 8.0, by, bw, 32.0)
                    action:@"modesAction" kind:@"pillSecondary"
                   payload:[NSDictionary dictionaryWithObjectsAndKeys:
                            @"focusStart", @"sub", [NSNumber numberWithInt:45], @"minutes", nil]
                  disabled:NO selected:NO inScroll:YES];
        }
    } else if ([view isEqual:@"privacy"]) {
        if (number(sub, @"screenSharing")) by += 44.0;
        NSArray *aApps = [sub objectForKey:@"activeApps"];
        NSArray *rApps = [sub objectForKey:@"recentApps"];
        if ([aApps count]) by += 20.0 + [aApps count] * 30.0 + 6.0;
        if ([rApps count]) by += 20.0 + [rApps count] * 32.0 + 6.0;
        if (![aApps count] && ![rApps count]) by += 30.0;
        BOOL muted = number(sub, @"micMuted");
        [self addHitId:@"priv:mic" label:muted ? @"Unmute Microphone" : @"Mute Microphone"
                  rect:NSMakeRect(left, by, inner, 34.0)
                action:@"privacyAction" kind:@"pillSecondary"
               payload:[NSDictionary dictionaryWithObject:@"toggleMicMute" forKey:@"sub"]
              disabled:NO selected:muted inScroll:YES];
        by += 42.0;
        if (number(sub, @"canStopSharing")) {
            [self addHitId:@"priv:stop" label:@"Stop Sharing"
                      rect:NSMakeRect(left, by, inner, 34.0)
                    action:@"privacyAction" kind:@"pillPrimary"
                   payload:[NSDictionary dictionaryWithObject:@"stopSharing" forKey:@"sub"]
                  disabled:NO selected:NO inScroll:YES];
            by += 40.0;
        }
        NSDictionary *cam = [sub objectForKey:@"webcam"];
        if ([cam isKindOfClass:[NSDictionary class]] && [[cam objectForKey:@"devices"] count]) {
            by += 24.0;
            [self addHitId:@"priv:camRoute" label:@"Choose webcam"
                      rect:NSMakeRect(left, by, inner, 32.0)
                    action:@"privacyToggleCam" kind:@"row" payload:cam
                  disabled:NO selected:camPickerOpen inScroll:YES];
            by += 36.0;
            if (camPickerOpen) {
                NSArray *devs = [cam objectForKey:@"devices"];
                NSString *selCam = [cam objectForKey:@"selected"] ?: @"";
                for (int i = 0; i < (int)[devs count]; ++i) {
                    NSDictionary *d = [devs objectAtIndex:i];
                    NSString *did = [d objectForKey:@"id"] ?: @"";
                    [self addHitId:[NSString stringWithFormat:@"privCam:%d", i]
                             label:[d objectForKey:@"label"] ?: @"Camera"
                              rect:NSMakeRect(left + 8.0, by, inner - 16.0, 32.0)
                            action:@"mediaDevice" kind:@"deviceOption"
                           payload:[NSDictionary dictionaryWithObjectsAndKeys:
                                    @"webcam", @"mediaKind", did, @"device",
                                    [NSNumber numberWithBool:[did isEqual:selCam]], @"chosen",
                                    [NSNumber numberWithBool:number(d, @"available")], @"available", nil]
                          disabled:!number(d, @"available") selected:[did isEqual:selCam] inScroll:YES];
                    by += 34.0;
                }
            }
        }
    } else if ([view isEqual:@"keyboard"]) {
        by += 48.0;
        BOOL dicEn = number(sub, @"dictationEnabled");
        [self addHitId:@"kb:dictation" label:@"Voice Dictation"
                  rect:NSMakeRect(left, by, inner, 42.0)
                action:@"keyboardAction" kind:@"switchRow"
               payload:[NSDictionary dictionaryWithObject:@"toggleDictation" forKey:@"sub"]
              disabled:NO selected:dicEn && [[sub objectForKey:@"dictationState"] isEqual:@"listening"] inScroll:YES];
        by += 48.0;
        if (number(sub, @"oskAvailable")) {
            [self addHitId:@"kb:osk" label:@"Show On-Screen Keyboard"
                      rect:NSMakeRect(left, by, inner, 42.0)
                    action:@"keyboardAction" kind:@"switchRow"
                   payload:[NSDictionary dictionaryWithObject:@"toggleOsk" forKey:@"sub"]
                  disabled:NO selected:number(sub, @"oskVisible") != 0 inScroll:YES];
            by += 44.0;
            [self addHitId:@"kb:mods" label:@"Extra keys"
                      rect:NSMakeRect(left, by, inner, 42.0)
                    action:@"keyboardAction" kind:@"switchRow"
                   payload:[NSDictionary dictionaryWithObject:@"toggleModifiers" forKey:@"sub"]
                  disabled:NO selected:number(sub, @"oskModifiers") != 0 inScroll:YES];
            by += 44.0;
            [self addHitId:@"kb:float" label:@"Floating keyboard"
                      rect:NSMakeRect(left, by, inner, 42.0)
                    action:@"keyboardAction" kind:@"switchRow"
                   payload:[NSDictionary dictionaryWithObject:@"toggleFloating" forKey:@"sub"]
                  disabled:NO selected:number(sub, @"oskFloating") != 0 inScroll:YES];
        }
    } else if ([view isEqual:@"session"]) {
        if (number(sub, @"canLock")) {
            [self addHitId:@"sess:lock" label:@"Lock Screen" rect:NSMakeRect(left, by, inner, 38.0)
                    action:@"sessionAction" kind:@"row"
                   payload:[NSDictionary dictionaryWithObject:@"lock" forKey:@"target"]
                  disabled:NO selected:NO inScroll:YES];
            by += 44.0;
        }
        if (number(sub, @"installed")) {
            [self addHitId:@"sess:suspend" label:@"Suspend" rect:NSMakeRect(left, by, inner, 38.0)
                    action:@"sessionAction" kind:@"row"
                   payload:[NSDictionary dictionaryWithObject:@"suspend" forKey:@"target"]
                  disabled:!number(sub, @"canSuspend") selected:NO inScroll:YES];
            by += 44.0;
        }
        [self addHitId:@"sess:logout" label:[sub objectForKey:@"logoutLabel"] ?: @"Log Out…"
                  rect:NSMakeRect(left, by, inner, 38.0)
                action:@"sessionAction" kind:@"row"
               payload:[NSDictionary dictionaryWithObject:@"logout" forKey:@"target"]
              disabled:!number(sub, @"canLogout") selected:NO inScroll:YES];
        by += 44.0;
        if (number(sub, @"installed")) {
            [self addHitId:@"sess:restart" label:@"Restart…" rect:NSMakeRect(left, by, inner, 38.0)
                    action:@"sessionAction" kind:@"row"
                   payload:[NSDictionary dictionaryWithObject:@"restart" forKey:@"target"]
                  disabled:!number(sub, @"canRestart") selected:NO inScroll:YES];
            by += 44.0;
            [self addHitId:@"sess:shutdown" label:@"Shut Down…" rect:NSMakeRect(left, by, inner, 38.0)
                    action:@"sessionAction" kind:@"row"
                   payload:[NSDictionary dictionaryWithObject:@"shutdown" forKey:@"target"]
                  disabled:!number(sub, @"canShutdown") selected:NO inScroll:YES];
            by += 44.0;
        }
        [self addHitId:@"sess:power" label:@"Power & Battery Settings…" rect:NSMakeRect(left, by, inner, 38.0)
                  action:@"sessionAction" kind:@"row"
                 payload:[NSDictionary dictionaryWithObject:@"powerSettings" forKey:@"target"]
                disabled:NO selected:NO inScroll:YES];
    }

    if (footerH > 0) {
        NSString *fLbl = @"Settings…";
        id fPage = @"";
        if ([view isEqual:@"network"]) { fLbl = @"Network Settings…"; fPage = @"network"; }
        else if ([view isEqual:@"bluetooth"]) { fLbl = @"Bluetooth Settings…"; fPage = @"bluetooth"; }
        else if ([view isEqual:@"sound"]) { fLbl = @"Sound Settings…"; fPage = @"sound"; }
        else if ([view isEqual:@"cast"]) { fLbl = @"Casting Settings…"; fPage = @"casting"; }
        else if ([view isEqual:@"power"]) { fLbl = @"Power Settings…"; fPage = @"power"; }
        else if ([view isEqual:@"modes"]) { fLbl = @"Notification Settings…"; fPage = @"notifications"; }
        else if ([view isEqual:@"continuity"]) { fLbl = @"Continuity Settings…"; fPage = @"continuity"; }
        else if ([view isEqual:@"privacy"]) { fLbl = @"Sound & Media Settings…"; fPage = @"sound"; }
        else if ([view isEqual:@"keyboard"]) { fLbl = @"Keyboard Settings…"; fPage = @"keyboard"; }
        else if ([view isEqual:@"stylus"]) { fLbl = @"Stylus Settings…"; fPage = @"stylus"; }
        [self addHitId:@"btn:subFooter" label:fLbl
                  rect:NSMakeRect(left, NSMaxY(card) - pad - 34.0, inner, 34.0)
                action:@"openSettings" kind:@"pillSecondary"
               payload:[NSDictionary dictionaryWithObject:fPage forKey:@"page"]
              disabled:NO selected:NO inScroll:NO];
    }

    // This runs on every draw. Hiding a field that is being edited takes the
    // keyboard away from it, so touch the field only when something changed.
    BOOL pwHidden = NSIsEmptyRect(pwRect);
    if (!pwHidden && !NSEqualRects([pwField frame], pwRect)) [pwField setFrame:pwRect];
    if ([pwField isHidden] != pwHidden) [pwField setHidden:pwHidden];
}

- (void)resizeSubviewsWithOldSize:(NSSize)size {
    [self rebuildLayout];
    [self setNeedsDisplay:YES];
}

- (void)update:(NSDictionary *)message {
    NSString *nextView = [message objectForKey:@"view"] ?: @"main";
    BOOL viewChanged = ![nextView isEqual:currentView];
    if (viewChanged) {
        if ([currentView isEqual:@"main"] && pendingOpenerId) {
            [rootOpenerId release];
            rootOpenerId = [pendingOpenerId copy];
        }
        [currentView release];
        currentView = [nextView copy];
        scrollY = 0.0;
        outPickerOpen = NO;
        inPickerOpen = NO;
        camPickerOpen = NO;
        [self clearWifiPrompt];
        [dragTileId release]; dragTileId = nil;
        [dragOverId release]; dragOverId = nil;
        draggingTile = NO;
        BOOL reduced = LMReducedMotion() || number(message, @"reducedMotion");
        keyboardFocusVisible = NO;
        if (!reduced) { viewSpring.value = 0.0; viewSpring.velocity = 0.0; viewSpring.end = 0.0; }
        LMSpringTargetSpatial(&viewSpring, 1.0, LMMotionNow(), LMSpringSpatialFast, 0.004, reduced);
        viewReady = YES;
    }
    [pendingOpenerId release]; pendingOpenerId = nil;
    [state release];
    state = [message retain];
    [self readLevels];
    BOOL reduced = LMReducedMotion() || number(state, @"reducedMotion");
    if (!revealReady) {
        pullHeight = number(state, @"pullHeight");
        keyboardFocusVisible = NO;
        if (!reduced) { revealSpring.value = 0.0; revealSpring.velocity = 0.0; revealSpring.end = 0.0; }
        LMSpringTargetSpatial(&revealSpring, 1.0, LMMotionNow(), LMSpringSpatialDefault, 0.004, reduced);
        revealReady = YES;
    }
    if (!viewReady) {
        viewSpring.value = 1.0;
        viewReady = YES;
    }
    [self rebuildLayout];
    if (viewChanged && [nextView isEqual:@"main"] && rootOpenerId) {
        NSDictionary *opener = [self hitForId:rootOpenerId];
        if (opener && !number(opener, @"disabled")) {
            [focusId release];
            focusId = [rootOpenerId copy];
            keyboardFocusVisible = YES;
            [self ensureHitVisible:opener];
        }
    }
    if (!focusId || ![self hitForId:focusId] || number([self hitForId:focusId], @"disabled")) {
        for (NSDictionary *h in hits) {
            if (!number(h, @"disabled")) {
                [focusId release];
                focusId = [[h objectForKey:@"id"] copy];
                break;
            }
        }
    }
    if (!reduced && (revealSpring.end || viewSpring.end)) {
        LMRequestFrame(self, &animRequested);
    }
    [self setNeedsDisplay:YES];
    LMAccessibilityCollectionDidChange(self);
}

// ------------------------------------------------------------------
// Actions & Events
// ------------------------------------------------------------------

- (NSRect)lumenNavigationBounds {
    return [self convertRect:card toView:nil];
}

- (BOOL)lumenAllowsNavigationSwipeAt:(NSPoint)point {
    NSPoint local = [self convertPoint:point fromView:nil];
    if (!NSPointInRect(local, card) || promptingWifi || dragSliderKey || dragTileId) return NO;
    // A slider keeps its space while its device is missing or reconnecting.
    NSString *kind = [[self hitAtPoint:local includingDisabled:YES] objectForKey:@"kind"];
    return ![kind isEqual:@"slider"] && ![kind isEqual:@"editTile"] && ![kind isEqual:@"catalogTile"];
}

- (id)lumenNavigationIdentity { return currentView; }
- (NSString *)lumenNavigationTitle:(NSInteger)direction at:(NSPoint)point {
    if (!currentView || promptingWifi || dragSliderKey || dragTileId) return nil;
    BOOL keyboard = NSEqualPoints(point, NSMakePoint(-1, -1));
    if (!keyboard && !NSPointInRect(point, [self lumenNavigationBounds])) return nil;
    if (direction == -1 && ![currentView isEqual:@"main"]) return @"Quick Settings";
    NSString *forward = [state objectForKey:@"forwardView"];
    if (direction == 1 && [currentView isEqual:@"main"] && [forward length])
        return quickSettingsTitle(forward);
    return nil;
}

- (void)lumenNavigate:(NSInteger)direction at:(NSPoint)point {
    if (![self lumenNavigationTitle:direction at:point]) return;
    [self sendMsg:[NSDictionary dictionaryWithObject:(direction == -1 ? @"back" : @"forward")
                                              forKey:@"action"]];
}

- (void)submitWifiPrompt {
    NSString *pw = [pwField stringValue] ?: @"";
    NSString *ssid = [[promptSsid copy] autorelease];
    NSString *bssid = [[promptBssid copy] autorelease];
    [self clearWifiPrompt];
    [self sendMsg:[NSDictionary dictionaryWithObjectsAndKeys:
        @"networkAction", @"action", @"connectWifi", @"sub",
        ssid ?: @"", @"ssid", bssid ?: @"", @"bssid", pw, @"password", nil]];
    [self rebuildLayout];
    [self setNeedsDisplay:YES];
}

- (void)performHit:(NSDictionary *)hit {
    if (!hit || number(hit, @"disabled")) return;
    NSString *act = [hit objectForKey:@"action"];
    NSDictionary *pl = [hit objectForKey:@"payload"];
    if ([currentView isEqual:@"main"] &&
        ([act isEqual:@"setView"] || [act isEqual:@"activateTile"] || [act isEqual:@"toggleTile"])) {
        [pendingOpenerId release];
        pendingOpenerId = [[hit objectForKey:@"id"] copy];
    }

    if ([act isEqual:@"soundTogglePicker"]) {
        int sec = number(pl, @"section");
        if (sec == 0) outPickerOpen = !outPickerOpen;
        else inPickerOpen = !inPickerOpen;
        [self rebuildLayout];
        [self setNeedsDisplay:YES];
        LMAccessibilityCollectionDidChange(self);
        return;
    }
    if ([act isEqual:@"privacyToggleCam"]) {
        camPickerOpen = !camPickerOpen;
        [self rebuildLayout];
        [self setNeedsDisplay:YES];
        LMAccessibilityCollectionDidChange(self);
        return;
    }
    if ([act isEqual:@"netSelectWifi"]) {
        if (number(pl, @"connected")) return;
        NSString *mode = [pl objectForKey:@"joinMode"] ?: @"open";
        if (number(pl, @"saved") || [mode isEqual:@"open"]) {
            [self sendMsg:[NSDictionary dictionaryWithObjectsAndKeys:
                @"networkAction", @"action", @"connectWifi", @"sub",
                [pl objectForKey:@"ssid"] ?: @"", @"ssid",
                [pl objectForKey:@"bssid"] ?: @"", @"bssid", nil]];
        } else if ([mode isEqual:@"password"]) {
            promptingWifi = YES;
            [pwField setStringValue:@""];
            [promptSsid release]; promptSsid = [[pl objectForKey:@"ssid"] copy];
            [promptBssid release]; promptBssid = [[pl objectForKey:@"bssid"] copy];
            [self rebuildLayout];
            [self ensureHitVisible:[self hitForId:@"wifi:join"]];
            [[self window] makeFirstResponder:pwField];
            [self setNeedsDisplay:YES];
        } else {
            [self sendMsg:[NSDictionary dictionaryWithObjectsAndKeys:
                @"openSettings", @"action", @"network", @"page", nil]];
        }
        return;
    }
    if ([act isEqual:@"netCancelPrompt"]) {
        [self clearWifiPrompt];
        [self rebuildLayout];
        [self setNeedsDisplay:YES];
        return;
    }
    if ([act isEqual:@"netSubmitPrompt"]) {
        [self submitWifiPrompt];
        return;
    }
    if ([act isEqual:@"toggleTile"] || [act isEqual:@"activateTile"] ||
        [act isEqual:@"addTile"] || [act isEqual:@"removeTile"]) {
        [self sendMsg:[NSDictionary dictionaryWithObjectsAndKeys:
            act, @"action", [pl objectForKey:@"id"] ?: @"", @"id", nil]];
        return;
    }
    if ([act isEqual:@"selectEditTile"]) {
        NSString *tid = [pl objectForKey:@"id"] ?: @"";
        NSString *cur = [state objectForKey:@"selectedEditTile"] ?: @"";
        [self sendMsg:[NSDictionary dictionaryWithObjectsAndKeys:
            @"selectEditTile", @"action", [cur isEqual:tid] ? @"" : tid, @"id", nil]];
        return;
    }
    if ([act isEqual:@"setView"]) {
        [self sendMsg:[NSDictionary dictionaryWithObjectsAndKeys:
            @"setView", @"action", [pl objectForKey:@"view"] ?: @"main", @"view", nil]];
        return;
    }
    if ([act isEqual:@"openSettings"]) {
        [self sendMsg:[NSDictionary dictionaryWithObjectsAndKeys:
            @"openSettings", @"action", [pl objectForKey:@"page"] ?: @"", @"page", nil]];
        return;
    }
    if ([act isEqual:@"mute"]) {
        NSString *mk = [pl objectForKey:@"mediaKind"] ?: @"sink";
        NSString *dev = [pl objectForKey:@"device"] ?: @"";
        BOOL want = [[hit objectForKey:@"kind"] isEqual:@"sliderMute"]
            ? !number(pl, @"muted")
            : ([pl objectForKey:@"value"] ? number(pl, @"value") != 0 : !number(pl, @"muted"));
        [self sendMsg:[NSDictionary dictionaryWithObjectsAndKeys:
            @"mute", @"action", mk, @"mediaKind", dev, @"device",
            [NSNumber numberWithBool:want], @"value", nil]];
        return;
    }
    if ([act isEqual:@"mediaDevice"]) {
        [self sendMsg:[NSDictionary dictionaryWithObjectsAndKeys:
            @"mediaDevice", @"action",
            [pl objectForKey:@"mediaKind"] ?: @"sink", @"mediaKind",
            [pl objectForKey:@"device"] ?: @"", @"device", nil]];
        outPickerOpen = NO;
        inPickerOpen = NO;
        camPickerOpen = NO;
        [self rebuildLayout];
        [self setNeedsDisplay:YES];
        return;
    }
    if ([act isEqual:@"back"] || [act isEqual:@"resetTiles"] || [act isEqual:@"toggleDark"] ||
        [act isEqual:@"toggleCaptions"] || [act isEqual:@"nowPlaying"]) {
        [self sendMsg:[NSDictionary dictionaryWithObject:act forKey:@"action"]];
        return;
    }
    if ([act isEqual:@"sessionAction"] || [act isEqual:@"modesAction"] ||
        [act isEqual:@"privacyAction"] ||
        [act isEqual:@"keyboardAction"] || [act isEqual:@"stylusAction"] ||
        [act isEqual:@"networkAction"] ||
        [act isEqual:@"bluetoothAction"] || [act isEqual:@"castAction"] ||
        [act isEqual:@"powerAction"]) {
        NSMutableDictionary *msg = [NSMutableDictionary dictionaryWithDictionary:pl ?: [NSDictionary dictionary]];
        [msg setObject:act forKey:@"action"];
        [self sendMsg:msg];
        return;
    }
}

- (int)sliderValueAtX:(CGFloat)px rect:(NSRect)r min:(int)minV max:(int)maxV {
    double frac = (px - NSMinX(r)) / MAX(1.0, NSWidth(r));
    int val = (int)llround(minV + lmClamp01(frac) * (maxV - minV));
    if (maxV > 100 && abs(val - 100) <= 2) val = 100;
    return MAX(minV, MIN(maxV, val));
}

- (int)level:(NSString *)key { return [((QuickLevel *)[levels objectForKey:key])->live value]; }
- (int)maximumOf:(NSString *)key { return [key isEqual:@"inputVolume"] ? 150 : 100; }
- (int)minimumOf:(NSString *)key { return [key isEqual:@"brightness"] ? 1 : 0; }
- (void)dragSliderTo:(CGFloat)x {
    [((QuickLevel *)[levels objectForKey:dragSliderKey])->live hold:
        [self sliderValueAtX:x rect:dragSliderRect min:[self minimumOf:dragSliderKey] max:[self maximumOf:dragSliderKey]]];
    [self setNeedsDisplay:YES];
}
- (void)stepSlider:(NSDictionary *)hit by:(int)step {
    NSString *key = [[hit objectForKey:@"id"] substringFromIndex:[@"slider:" length]];
    if (dragSliderKey || number(hit, @"disabled")) return;
    int next = MAX([self minimumOf:key], MIN([self maximumOf:key], [self level:key] + step));
    [((QuickLevel *)[levels objectForKey:key])->live set:next];
    [self setNeedsDisplay:YES];
}
// Every slider the card can draw, compared with what the service now says.
- (void)readLevels {
    NSDictionary *bright = [state objectForKey:@"brightness"], *vol = [state objectForKey:@"volume"];
    if ([bright isKindOfClass:[NSDictionary class]])
        [[levels objectForKey:@"brightness"] shown:number(bright, @"value") device:[bright objectForKey:@"device"]];
    if ([vol isKindOfClass:[NSDictionary class]])
        [[levels objectForKey:@"volume"] shown:number(vol, @"value") device:[vol objectForKey:@"device"]];
    NSDictionary *sub = [state objectForKey:@"subarea"];
    if (![currentView isEqual:@"sound"] || ![sub isKindOfClass:[NSDictionary class]]) return;
    for (NSDictionary *group in [sub objectForKey:@"sections"]) {
        NSString *kind = [group objectForKey:@"key"];
        NSString *key = [kind isEqual:@"sink"] ? @"volume" : [kind isEqual:@"source"] ? @"inputVolume" : nil;
        if (key) [[levels objectForKey:key] shown:number(group, @"volume") device:[group objectForKey:@"selected"]];
    }
}
- (void)levelSettled { [self setNeedsDisplay:YES]; }
- (void)level:(QuickLevel *)level changedTo:(int)val {
    NSString *key = level->key, *dev = level->device;
    if ([key isEqual:@"brightness"]) {
        [self sendMsg:[NSDictionary dictionaryWithObjectsAndKeys:
            @"brightness", @"action", dev ?: @"", @"device",
            [NSNumber numberWithInt:MAX(1, MIN(100, val))], @"value", nil]];
    } else if ([key isEqual:@"volume"]) {
        [self sendMsg:[NSDictionary dictionaryWithObjectsAndKeys:
            @"volume", @"action", @"sink", @"mediaKind", dev ?: @"", @"device",
            [NSNumber numberWithInt:MAX(0, MIN(100, val))], @"value", nil]];
    } else if ([key isEqual:@"inputVolume"]) {
        [self sendMsg:[NSDictionary dictionaryWithObjectsAndKeys:
            @"volume", @"action", @"source", @"mediaKind", dev ?: @"", @"device",
            [NSNumber numberWithInt:MAX(0, MIN(150, val))], @"value", nil]];
    }
}

- (void)ensureHitVisible:(NSDictionary *)hit {
    if (!hit || !number(hit, @"inScroll") || maxScrollY <= 0) return;
    NSRect r = [[hit objectForKey:@"rect"] rectValue];
    if (NSMinY(r) < NSMinY(contentClip)) {
        scrollY = MAX(0.0, scrollY - (NSMinY(contentClip) - NSMinY(r) + 6.0));
        [self rebuildLayout];
    } else if (NSMaxY(r) > NSMaxY(contentClip)) {
        scrollY = MIN(maxScrollY, scrollY + (NSMaxY(r) - NSMaxY(contentClip) + 6.0));
        [self rebuildLayout];
    }
}

- (BOOL)consumeLayerEvent:(NSEvent *)event {
    NSEventType type = [event type];
    NSPoint pt = [self convertPoint:[event locationInWindow] fromView:nil];

    if (type == NSLeftMouseDown || type == NSRightMouseDown) {
        keyboardFocusVisible = NO;
        if (!NSPointInRect(pt, card)) {
            [self clearWifiPrompt];
            [owner close:@"dismiss"];
            return YES;
        }
        if (type == NSRightMouseDown) return YES;
        if (promptingWifi && NSPointInRect(pt, [pwField frame])) return NO;
        NSDictionary *hit = [self hitAtPoint:pt];
        if (!hit) return YES;
        NSString *hid = [hit objectForKey:@"id"];
        [focusId release]; focusId = [hid copy];
        [pressedId release]; pressedId = [hid copy];
        NSString *kind = [hit objectForKey:@"kind"];
        if ([kind isEqual:@"slider"]) {
            NSString *sKey = [hid substringFromIndex:[@"slider:" length]];
            [dragSliderKey release]; dragSliderKey = [sKey copy];
            dragSliderRect = [[hit objectForKey:@"rect"] rectValue];
            [self dragSliderTo:pt.x];
            return YES;
        }
        if ([currentView isEqual:@"edit"] && [kind isEqual:@"editTile"]) {
            [dragTileId release]; dragTileId = [[[hit objectForKey:@"payload"] objectForKey:@"id"] copy];
            [dragOverId release]; dragOverId = nil;
            dragStart = dragPoint = pt;
            draggingTile = NO;
        }
        [self setNeedsDisplay:YES];
        return YES;
    }

    if (type == NSLeftMouseDragged) {
        if (dragSliderKey) {
            [self dragSliderTo:pt.x];
            return YES;
        }
        if (dragTileId) {
            dragPoint = pt;
            double dist = hypot(pt.x - dragStart.x, pt.y - dragStart.y);
            if (dist >= (double)LMDragThreshold) draggingTile = YES;
            if (draggingTile) {
                NSString *over = nil;
                for (NSDictionary *h in hits) {
                    if (![[h objectForKey:@"kind"] isEqual:@"editTile"]) continue;
                    if (NSPointInRect(pt, [[h objectForKey:@"rect"] rectValue])) {
                        over = [[h objectForKey:@"payload"] objectForKey:@"id"];
                        break;
                    }
                }
                if (over != dragOverId && ![over isEqual:dragOverId]) {
                    [dragOverId release];
                    dragOverId = [over copy];
                }
                [self setNeedsDisplay:YES];
            }
            return YES;
        }
        return YES;
    }

    if (type == NSLeftMouseUp) {
        if (dragSliderKey) {
            [((QuickLevel *)[levels objectForKey:dragSliderKey])->live letGo];
            [dragSliderKey release]; dragSliderKey = nil;
            [pressedId release]; pressedId = nil;
            [self setNeedsDisplay:YES];
            return YES;
        }
        if (dragTileId && draggingTile) {
            NSString *fromId = [[dragTileId copy] autorelease];
            NSString *toId = [[dragOverId copy] autorelease];
            [dragTileId release]; dragTileId = nil;
            [dragOverId release]; dragOverId = nil;
            draggingTile = NO;
            [pressedId release]; pressedId = nil;
            if (toId && ![toId isEqual:fromId]) {
                [self sendMsg:[NSDictionary dictionaryWithObjectsAndKeys:
                    @"reorderTile", @"action", fromId, @"fromId", toId, @"toId", nil]];
            }
            [self setNeedsDisplay:YES];
            return YES;
        }
        [dragTileId release]; dragTileId = nil;
        [dragOverId release]; dragOverId = nil;
        draggingTile = NO;
        NSString *was = [[pressedId copy] autorelease];
        [pressedId release]; pressedId = nil;
        NSDictionary *hit = [self hitAtPoint:pt];
        if (was && hit && [[hit objectForKey:@"id"] isEqual:was]) {
            [self performHit:hit];
        }
        [self setNeedsDisplay:YES];
        return YES;
    }

    if (type == NSMouseMoved) {
        NSDictionary *hit = [self hitAtPoint:pt];
        NSString *next = [hit objectForKey:@"id"];
        if (next != hoverId && ![next isEqual:hoverId]) {
            [hoverId release];
            hoverId = [next copy];
            [self setNeedsDisplay:YES];
        }
        return YES;
    }

    if (type == NSScrollWheel) {
        NSDictionary *hit = [self hitAtPoint:pt];
        if (hit && [[hit objectForKey:@"kind"] isEqual:@"slider"]) {
            if ([event deltaY]) [self stepSlider:hit by:[event deltaY] > 0 ? 5 : -5];
            return YES;
        }
        if (maxScrollY > 0 && NSPointInRect(pt, card)) {
            scrollY = MAX(0.0, MIN(maxScrollY, scrollY + ([event deltaY] > 0 ? -42.0 : 42.0)));
            [self rebuildLayout];
            [self setNeedsDisplay:YES];
            return YES;
        }
        return YES;
    }

    if (type == NSKeyDown) {
        NSString *raw = [event charactersIgnoringModifiers];
        if (![raw length]) return NO;
        unichar key = [raw characterAtIndex:0];
        BOOL shift = ([event modifierFlags] & NSShiftKeyMask) != 0;

        if (promptingWifi && [[self window] firstResponder] == [pwField currentEditor]) {
            if (key == 27) {
                [self clearWifiPrompt];
                [self rebuildLayout];
                [self setNeedsDisplay:YES];
                return YES;
            }
            if (key == 13 || key == 10 || key == NSEnterCharacter) {
                [self submitWifiPrompt];
                return YES;
            }
            return NO;
        }

        // The application routes Alt+Arrow before the layer window dispatches.
        // At an end of history, keep these keys out of the card's arrow controls.
        NSUInteger mods = [event modifierFlags] & (NSAlternateKeyMask | NSShiftKeyMask |
                                                   NSControlKeyMask | NSCommandKeyMask);
        if (mods == NSAlternateKeyMask &&
            (key == NSLeftArrowFunctionKey || key == NSRightArrowFunctionKey)) return YES;

        if (key == 27) {
            if (promptingWifi) { [self clearWifiPrompt]; [self rebuildLayout]; [self setNeedsDisplay:YES]; return YES; }
            if (![currentView isEqual:@"main"]) {
                [self sendMsg:[NSDictionary dictionaryWithObject:@"back" forKey:@"action"]];
                return YES;
            }
            [owner close:@"dismiss"];
            return YES;
        }

        if ([currentView isEqual:@"edit"] && (key == NSDeleteFunctionKey || key == 0x7f || key == NSBackspaceCharacter)) {
            NSString *selId = [state objectForKey:@"selectedEditTile"] ?: @"";
            if ([selId length] && number(state, @"canRemoveTile")) {
                [self sendMsg:[NSDictionary dictionaryWithObjectsAndKeys:
                    @"removeTile", @"action", selId, @"id", nil]];
            }
            return YES;
        }

        if ([currentView isEqual:@"edit"] && shift &&
            (key == NSLeftArrowFunctionKey || key == NSRightArrowFunctionKey ||
             key == NSUpArrowFunctionKey || key == NSDownArrowFunctionKey)) {
            NSString *selId = [state objectForKey:@"selectedEditTile"] ?: @"";
            if ([selId length]) {
                int delta = (key == NSLeftArrowFunctionKey) ? -1 :
                    (key == NSRightArrowFunctionKey ? 1 : (key == NSUpArrowFunctionKey ? -2 : 2));
                [self sendMsg:[NSDictionary dictionaryWithObjectsAndKeys:
                    @"moveTile", @"action", selId, @"id",
                    [NSNumber numberWithInt:delta], @"delta", nil]];
                return YES;
            }
        }

        NSDictionary *curHit = [self hitForId:focusId];
        if (curHit && [[curHit objectForKey:@"kind"] isEqual:@"slider"] &&
            (key == NSLeftArrowFunctionKey || key == NSRightArrowFunctionKey)) {
            [self stepSlider:curHit by:key == NSRightArrowFunctionKey ? 1 : -1];
            return YES;
        }

        if (key == '\t' || key == NSBackTabCharacter ||
            key == NSDownArrowFunctionKey || key == NSUpArrowFunctionKey ||
            key == NSRightArrowFunctionKey || key == NSLeftArrowFunctionKey) {
            NSMutableArray *enabled = [NSMutableArray array];
            int curIdx = -1;
            for (NSDictionary *h in hits) {
                if (number(h, @"disabled")) continue;
                if ([[h objectForKey:@"id"] isEqual:focusId]) curIdx = (int)[enabled count];
                [enabled addObject:h];
            }
            if (![enabled count]) return YES;
            int step = (key == NSBackTabCharacter || key == NSUpArrowFunctionKey ||
                        key == NSLeftArrowFunctionKey || (key == '\t' && shift)) ? -1 : 1;
            int nextIdx = (curIdx < 0) ? 0 : (curIdx + step + (int)[enabled count]) % (int)[enabled count];
            NSDictionary *target = [enabled objectAtIndex:nextIdx];
            [focusId release];
            focusId = [[target objectForKey:@"id"] copy];
            keyboardFocusVisible = YES;
            [self ensureHitVisible:target];
            [self setNeedsDisplay:YES];
            LMAccessibilityCollectionDidChange(self);
            return YES;
        }

        if ((key == 13 || key == 10 || key == NSEnterCharacter || key == ' ') && ![event isARepeat]) {
            if (curHit) [self performHit:curHit];
            return YES;
        }
    }
    return NO;
}

// ------------------------------------------------------------------
// LMAccessibleCollection (AT-SPI bridge)
// ------------------------------------------------------------------

- (NSArray *)lumenAccessibilityItemIDs {
    NSMutableArray *ids = [NSMutableArray arrayWithCapacity:[hits count]];
    for (NSDictionary *h in hits) [ids addObject:[h objectForKey:@"id"]];
    return ids;
}
- (NSString *)lumenAccessibilityLabelAtIndex:(NSUInteger)index {
    return index < [hits count] ? [[hits objectAtIndex:index] objectForKey:@"label"] : @"";
}
- (NSRect)lumenAccessibilityFrameAtIndex:(NSUInteger)index {
    if (index >= [hits count]) return NSZeroRect;
    NSDictionary *h = [hits objectAtIndex:index];
    NSRect r = [[h objectForKey:@"rect"] rectValue];
    return number(h, @"inScroll") ? NSIntersectionRect(r, contentClip) : r;
}
- (NSIndexSet *)lumenAccessibilitySelection {
    NSMutableIndexSet *set = [NSMutableIndexSet indexSet];
    for (NSUInteger i = 0; i < [hits count]; ++i) {
        if (number([hits objectAtIndex:i], @"selected")) [set addIndex:i];
    }
    return set;
}
- (NSUInteger)lumenAccessibilityFocusIndex {
    if (!focusId) return NSNotFound;
    for (NSUInteger i = 0; i < [hits count]; ++i) {
        if ([[[hits objectAtIndex:i] objectForKey:@"id"] isEqual:focusId]) return i;
    }
    return NSNotFound;
}
- (BOOL)lumenAccessibilitySetSelection:(NSIndexSet *)indexes { return NO; }
- (BOOL)lumenAccessibilityFocusAtIndex:(NSUInteger)index {
    if (index >= [hits count] || number([hits objectAtIndex:index], @"disabled")) return NO;
    NSDictionary *h = [hits objectAtIndex:index];
    [focusId release];
    focusId = [[h objectForKey:@"id"] copy];
    keyboardFocusVisible = YES;
    [self ensureHitVisible:h];
    [self setNeedsDisplay:YES];
    return YES;
}
- (BOOL)lumenAccessibilityActivateAtIndex:(NSUInteger)index {
    if (index >= [hits count] || number([hits objectAtIndex:index], @"disabled")) return NO;
    [self performHit:[hits objectAtIndex:index]];
    return YES;
}

// ------------------------------------------------------------------
// Drawing helpers
// ------------------------------------------------------------------

- (void)drawFocusRing:(NSRect)r radius:(CGFloat)rad pal:(const LMPalette *)pal alpha:(double)alpha {
    if (!keyboardFocusVisible) return;
    connDrawRoundedStroke(NSInsetRect(r, -1.0, -1.0), rad + 1.0, 2.0,
                          [LMRawColor(pal->accentFocus) colorWithAlphaComponent:alpha]);
}

- (void)drawPillSlider:(NSRect)track value:(int)val min:(int)minV max:(int)maxV
                  icon:(NSString *)icon muted:(BOOL)muted focused:(BOOL)focused
              dragging:(BOOL)dragging fullRect:(NSRect)fullRect
                   pal:(const LMPalette *)pal alpha:(double)alpha {
    double frac = (double)(MAX(minV, MIN(maxV, val)) - minV) / (double)MAX(1, maxV - minV);
    CGFloat h = NSHeight(fullRect);
    CGFloat rad = h * 0.5;
    NSColor *ink = [LMRawColor(pal->ink) colorWithAlphaComponent:alpha];
    NSColor *onAcc = [LMRawColor(pal->onAccent) colorWithAlphaComponent:alpha];
    NSColor *accentFill = [LMRawColor(pal->accentFill) colorWithAlphaComponent:alpha];
    NSColor *trackFill = [LMRawColor(pal->fieldBg) colorWithAlphaComponent:alpha];
    NSColor *trackRim = [LMRawColor(pal->buttonBorder) colorWithAlphaComponent:alpha];

    // Background recessed track
    NSBezierPath *bg = [NSBezierPath bezierPathWithRoundedRect:fullRect xRadius:rad yRadius:rad];
    [trackFill setFill];
    [bg fill];
    [trackRim setStroke];
    [bg setLineWidth:1.0];
    [bg stroke];

    // Filled bar + vertical thumb pill + gap (Googlebook style)
    CGFloat fillMin = dragging ? h : 28.0;
    CGFloat maxSpan = MAX(0.0, NSWidth(fullRect) - 4.0);
    CGFloat fillW = frac <= 0.001 ? 0.0 : MAX(fillMin, round(maxSpan * frac));
    if (muted) fillW = 0.0;
    if (fillW > 0.0) {
        CGFloat thumbX = MIN(NSMaxX(fullRect) - 10.0, NSMinX(fullRect) + fillW);
        CGFloat barW = MAX(16.0, thumbX - NSMinX(fullRect) - 5.0);
        NSRect barRect = NSMakeRect(NSMinX(fullRect), NSMinY(fullRect), barW, h);
        [accentFill setFill];
        [[NSBezierPath bezierPathWithRoundedRect:barRect xRadius:rad yRadius:rad] fill];

        // Vertical pill handle right after the gap
        CGFloat handleX = NSMaxX(barRect) + 3.0;
        if (handleX + 3.5 <= NSMaxX(fullRect) - 4.0) {
            NSRect handle = NSMakeRect(handleX, NSMinY(fullRect) + 5.0, 3.5, h - 10.0);
            [accentFill setFill];
            [[NSBezierPath bezierPathWithRoundedRect:handle xRadius:1.75 yRadius:1.75] fill];
        }
    }

    // 100% unity mark for 0-150% input gain slider
    if (maxV > 100) {
        CGFloat ux = NSMinX(fullRect) + round(NSWidth(fullRect) * (100.0 / (double)maxV));
        [[ink colorWithAlphaComponent:0.42 * alpha] setFill];
        NSRectFill(NSMakeRect(ux, NSMinY(fullRect) + 6.0, 1.5, h - 12.0));
    }

    // Leading glyph
    BOOL iconOnAccent = fillW > 30.0 && !muted;
    NSColor *glyphColor = iconOnAccent ? onAcc : ink;
    CGFloat gx = NSMinX(fullRect) + 19.0;
    CGFloat gy = NSMidY(fullRect);
    if ([icon isEqual:@"sun"]) qsDrawSunIcon(gx, gy, 16.0, glyphColor);
    else if ([icon isEqual:@"speaker"]) drawStatusSpeakerIcon(gx, gy, 16.0, val, muted, glyphColor);
    else if ([icon isEqual:@"mic"]) drawPrivacyMicIcon(gx, gy, 14.0, muted, glyphColor);

    // Tabular percentage readout at trailing end
    NSString *pct = muted ? @"Muted" : [NSString stringWithFormat:@"%d%%", val];
    NSDictionary *pAttrs = shellFont(11.5, YES, (fillW > NSWidth(fullRect) - 42.0 && !muted) ? onAcc : [ink colorWithAlphaComponent:0.86]);
    NSSize ps = LMMeasureTabularString(pct, pAttrs);
    LMDrawTabularString(pct, NSMakePoint(round(NSMaxX(fullRect) - ps.width - 13.0), round(gy - ps.height * 0.5)), pAttrs);

    if (focused) [self drawFocusRing:fullRect radius:rad pal:pal alpha:alpha];
}

- (NSRect)cardFrame { return card; }
- (void)drawRect:(NSRect)dirty {
    NSRectFillUsingOperation(dirty, NSCompositeClear);
    [self drawCard];
}
- (void)drawCard {
    if (!state) return;

    NSTimeInterval now = LMMotionNow();
    BOOL reduced = LMReducedMotion() || number(state, @"reducedMotion");
    BOOL anim = NO;
    if (reduced) {
        revealSpring.value = 1.0; revealSpring.end = 0.0;
        viewSpring.value = 1.0; viewSpring.end = 0.0;
    } else {
        anim |= LMSpringAdvance(&revealSpring, now);
        anim |= LMSpringAdvance(&viewSpring, now);
    }
    if (anim) LMRequestFrame(self, &animRequested);

    [self rebuildLayout];
    double alpha = reduced ? 1.0 : lmClamp01(revealSpring.value);
    if (pullHeight > 0 && alpha < 1.0) {
        // Continue from the part already revealed, without replaying the
        // tap entrance or fading the visible controls back to transparent.
        CGFloat top = NSMinY(card) + pullHeight + (NSHeight(card) - pullHeight) * alpha;
        NSRectClip(NSMakeRect(0, 0, NSWidth([self bounds]), top));
        alpha = 1.0;
    }
    double vAlpha = reduced ? alpha : (alpha * lmClamp01(0.35 + 0.65 * viewSpring.value));
    LMPalette pal = LMPaletteCurrent();
    BOOL rtl = [self userInterfaceLayoutDirection] == NSUserInterfaceLayoutDirectionRightToLeft;

    // Card surface on Temporary elevation plane
    NSBezierPath *body = [NSBezierPath bezierPathWithRoundedRect:card xRadius:LMRadiusOverlay yRadius:LMRadiusOverlay];
    [NSGraphicsContext saveGraphicsState];
    NSShadow *shadow = [[[NSShadow alloc] init] autorelease];
    [shadow setShadowColor:[NSColor colorWithCalibratedWhite:0 alpha:(pal.dark ? 0.44 : 0.22) * alpha]];
    [shadow setShadowOffset:NSMakeSize(0, -12)];
    [shadow setShadowBlurRadius:32];
    [shadow set];
    [[LMColorSurfaceBg() colorWithAlphaComponent:alpha] setFill];
    [body fill];
    [NSGraphicsContext restoreGraphicsState];
    [[LMRawColor(pal.border) colorWithAlphaComponent:alpha] setStroke];
    [body setLineWidth:1.0];
    [body stroke];

    NSColor *ink = [LMRawColor(pal.ink) colorWithAlphaComponent:vAlpha];
    NSColor *muted = [LMRawColor(pal.muted) colorWithAlphaComponent:vAlpha];
    NSColor *accentFill = [LMRawColor(pal.accentFill) colorWithAlphaComponent:vAlpha];
    NSColor *accentSoft = [LMRawColor(pal.accentSoft) colorWithAlphaComponent:vAlpha];
    NSColor *accentBorder = [LMRawColor(pal.accentBorder) colorWithAlphaComponent:vAlpha];
    NSColor *accentText = [LMRawColor(pal.accentText) colorWithAlphaComponent:vAlpha];
    NSColor *onAccent = [LMRawColor(pal.onAccent) colorWithAlphaComponent:vAlpha];
    NSColor *btnBg = [LMRawColor(pal.buttonBg) colorWithAlphaComponent:vAlpha];
    NSColor *btnRim = [LMRawColor(pal.buttonBorder) colorWithAlphaComponent:vAlpha];
    NSColor *hoverWash = [ink colorWithAlphaComponent:(pal.dark ? 0.10 : 0.06) * vAlpha];
    NSColor *pressWash = [ink colorWithAlphaComponent:(pal.dark ? 0.16 : 0.11) * vAlpha];
    NSString *view = [state objectForKey:@"view"] ?: @"main";

    // ---------------- Header ----------------
    if ([view isEqual:@"main"]) {
        NSDictionary *editHit = [self hitForId:@"btn:edit"];
        if (editHit) {
            NSRect r = [[editHit objectForKey:@"rect"] rectValue];
            NSBezierPath *p = [NSBezierPath bezierPathWithRoundedRect:r xRadius:16 yRadius:16];
            [btnBg setFill]; [p fill];
            if ([hoverId isEqual:@"btn:edit"]) { [hoverWash setFill]; [p fill]; }
            if ([pressedId isEqual:@"btn:edit"]) { [pressWash setFill]; [p fill]; }
            [btnRim setStroke]; [p setLineWidth:1.0]; [p stroke];
            qsDrawEditTilesIcon(NSMidX(r), NSMidY(r), 15.0, ink);
            if ([focusId isEqual:@"btn:edit"]) [self drawFocusRing:r radius:16 pal:&pal alpha:vAlpha];
        }
        NSDictionary *setHit = [self hitForId:@"btn:settings"];
        if (setHit) {
            NSRect r = [[setHit objectForKey:@"rect"] rectValue];
            NSBezierPath *p = [NSBezierPath bezierPathWithRoundedRect:r xRadius:16 yRadius:16];
            [btnBg setFill]; [p fill];
            if ([hoverId isEqual:@"btn:settings"]) { [hoverWash setFill]; [p fill]; }
            if ([pressedId isEqual:@"btn:settings"]) { [pressWash setFill]; [p fill]; }
            [btnRim setStroke]; [p setLineWidth:1.0]; [p stroke];
            qsDrawGearIcon(NSMidX(r), NSMidY(r), 17.0, ink);
            if ([focusId isEqual:@"btn:settings"]) [self drawFocusRing:r radius:16 pal:&pal alpha:vAlpha];
        }
        NSDictionary *batHit = [self hitForId:@"btn:battery"];
        if (batHit) {
            NSDictionary *bat = [state objectForKey:@"batteryChip"];
            NSRect r = [[batHit objectForKey:@"rect"] rectValue];
            NSBezierPath *p = [NSBezierPath bezierPathWithRoundedRect:r xRadius:16 yRadius:16];
            [btnBg setFill]; [p fill];
            if ([hoverId isEqual:@"btn:battery"]) { [hoverWash setFill]; [p fill]; }
            [btnRim setStroke]; [p setLineWidth:1.0]; [p stroke];
            NSColor *chipInk = ink;
            NSString *category = [bat objectForKey:@"category"];
            if (category) {     // The lowest device, on a computer with no battery of its own.
                NSString *tone = [bat objectForKey:@"tone"];
                if ([tone isEqual:@"low"] || [tone isEqual:@"critical"])
                    chipInk = [LMRawColor([tone isEqual:@"critical"] ? pal.critical : pal.warning)
                               colorWithAlphaComponent:vAlpha];
                drawDeviceIcon(category, NSMinX(r) + 18.0, NSMidY(r), 15.0, chipInk);
            } else {
                drawStatusBatteryGlyph(NSMakeRect(NSMinX(r) + 9.0, NSMidY(r) - 5.0, 18.0, 10.0),
                                       number(bat, @"percent"), number(bat, @"charging"),
                                       number(bat, @"saver"), NO, NO, ink, pal.dark);
            }
            NSString *bt = [bat objectForKey:@"text"] ?: @"";
            NSDictionary *bf = shellFont(11.5, YES, chipInk);
            NSSize bs = LMMeasureTabularString(bt, bf);
            LMDrawTabularString(bt, NSMakePoint(NSMinX(r) + 30.0, round(NSMidY(r) - bs.height * 0.5)), bf);
            if ([focusId isEqual:@"btn:battery"]) [self drawFocusRing:r radius:16 pal:&pal alpha:vAlpha];
        }
        NSDictionary *sesHit = [self hitForId:@"btn:session"];
        if (sesHit) {
            NSRect r = [[sesHit objectForKey:@"rect"] rectValue];
            NSBezierPath *p = [NSBezierPath bezierPathWithRoundedRect:r xRadius:16 yRadius:16];
            [btnBg setFill]; [p fill];
            if ([hoverId isEqual:@"btn:session"]) { [hoverWash setFill]; [p fill]; }
            if ([pressedId isEqual:@"btn:session"]) { [pressWash setFill]; [p fill]; }
            [btnRim setStroke]; [p setLineWidth:1.0]; [p stroke];
            qsDrawPowerIcon(NSMinX(r) + 18.0, NSMidY(r), 14.5, ink);
            LMDrawIcon(LMIconChevronDown, NSMakeRect(NSMinX(r) + 30.0, NSMidY(r) - 6.0, 12.0, 12.0), muted, NO);
            if ([focusId isEqual:@"btn:session"]) [self drawFocusRing:r radius:16 pal:&pal alpha:vAlpha];
        }
    } else {
        // Back arrow + Title
        NSDictionary *backHit = [self hitForId:@"btn:back"];
        if (backHit) {
            NSRect r = [[backHit objectForKey:@"rect"] rectValue];
            NSBezierPath *p = [NSBezierPath bezierPathWithRoundedRect:r xRadius:16 yRadius:16];
            if ([hoverId isEqual:@"btn:back"]) { [hoverWash setFill]; [p fill]; }
            if ([pressedId isEqual:@"btn:back"]) { [pressWash setFill]; [p fill]; }
            LMDrawIcon(LMIconBack, NSMakeRect(NSMidX(r) - 8.5, NSMidY(r) - 8.5, 17.0, 17.0), ink, NO);
            if ([focusId isEqual:@"btn:back"]) [self drawFocusRing:r radius:16 pal:&pal alpha:vAlpha];
        }
        NSString *title = quickSettingsTitle(view);
        shellText(title, NSMakeRect(NSMinX(headerRect) + 40.0, NSMinY(headerRect) + 4.0,
                                    NSWidth(headerRect) - 160.0, 24.0), shellFont(14, YES, ink));

        if ([view isEqual:@"edit"]) {
            NSDictionary *rst = [self hitForId:@"btn:reset"];
            if (rst) {
                NSRect r = [[rst objectForKey:@"rect"] rectValue];
                BOOL dis = number(rst, @"disabled");
                NSBezierPath *p = [NSBezierPath bezierPathWithRoundedRect:r xRadius:16 yRadius:16];
                [btnBg setFill]; [p fill];
                if (!dis && [hoverId isEqual:@"btn:reset"]) { [hoverWash setFill]; [p fill]; }
                [btnRim setStroke]; [p setLineWidth:1.0]; [p stroke];
                LMDrawIcon(LMIconUndo, NSMakeRect(NSMidX(r) - 7.5, NSMidY(r) - 7.5, 15.0, 15.0),
                           dis ? [ink colorWithAlphaComponent:0.38 * vAlpha] : ink, NO);
                if ([focusId isEqual:@"btn:reset"]) [self drawFocusRing:r radius:16 pal:&pal alpha:vAlpha];
            }
            NSDictionary *rem = [self hitForId:@"btn:remove"];
            if (rem) {
                NSRect r = [[rem objectForKey:@"rect"] rectValue];
                BOOL dis = number(rem, @"disabled");
                NSBezierPath *p = [NSBezierPath bezierPathWithRoundedRect:r xRadius:15 yRadius:15];
                [(dis ? btnBg : accentFill) setFill];
                [p fill];
                if (dis) { [btnRim setStroke]; [p setLineWidth:1.0]; [p stroke]; }
                NSString *lbl = @"Remove";
                NSDictionary *lf = shellFont(12, YES, dis ? [ink colorWithAlphaComponent:0.42 * vAlpha] : onAccent);
                NSSize ls = [lbl sizeWithAttributes:lf];
                [lbl drawAtPoint:NSMakePoint(round(NSMidX(r) - ls.width * 0.5), round(NSMidY(r) - ls.height * 0.5)) withAttributes:lf];
                if ([focusId isEqual:@"btn:remove"]) [self drawFocusRing:r radius:15 pal:&pal alpha:vAlpha];
            }
        } else {
            for (NSString *swId in [NSArray arrayWithObjects:@"sub:wifiSwitch", @"sub:btSwitch", @"sub:dndSwitch", nil]) {
                NSDictionary *swHit = [self hitForId:swId];
                if (!swHit) continue;
                connDrawSwitch([[swHit objectForKey:@"rect"] rectValue],
                               number(swHit, @"selected") ? 1.0 : 0.0,
                               !number(swHit, @"disabled"),
                               [focusId isEqual:swId], &pal, vAlpha);
            }
        }
    }

    // ---------------- Scrollable Body ----------------
    [NSGraphicsContext saveGraphicsState];
    NSRectClip(contentClip);
    CGFloat left = NSMinX(card) + 14.0;
    CGFloat inner = NSWidth(card) - 28.0;
    CGFloat by = NSMinY(contentClip) - scrollY;

    if ([view isEqual:@"main"]) {
        NSDictionary *bright = [state objectForKey:@"brightness"];
        if ([bright isKindOfClass:[NSDictionary class]] && number(bright, @"present")) {
            NSRect fullR = NSMakeRect(left, by, inner - 46.0, 38.0);
            int val = [self level:@"brightness"];
            [self drawPillSlider:fullR value:val min:1 max:100 icon:@"sun" muted:NO
                         focused:[focusId isEqual:@"slider:brightness"]
                        dragging:[dragSliderKey isEqual:@"brightness"]
                        fullRect:fullR pal:&pal alpha:vAlpha];
            NSDictionary *dk = [self hitForId:@"btn:darkQuick"];
            if (dk) {
                NSRect r = [[dk objectForKey:@"rect"] rectValue];
                BOOL on = number(state, @"dark");
                NSBezierPath *p = [NSBezierPath bezierPathWithRoundedRect:r xRadius:19 yRadius:19];
                [(on ? accentFill : btnBg) setFill]; [p fill];
                if ([hoverId isEqual:@"btn:darkQuick"]) { [hoverWash setFill]; [p fill]; }
                if (!on) { [btnRim setStroke]; [p setLineWidth:1.0]; [p stroke]; }
                drawStatusMoonIcon(NSMidX(r), NSMidY(r), 16.0, on ? onAccent : ink);
                if ([focusId isEqual:@"btn:darkQuick"]) [self drawFocusRing:r radius:19 pal:&pal alpha:vAlpha];
            }
            by += 48.0;
        }
        NSDictionary *vol = [state objectForKey:@"volume"];
        NSRect vFull = NSMakeRect(left, by, inner - 46.0, 38.0);
        int vVal = [self level:@"volume"];
        BOOL vMuted = [vol isKindOfClass:[NSDictionary class]] && number(vol, @"muted");
        [self drawPillSlider:vFull value:vVal min:0 max:100 icon:@"speaker" muted:vMuted
                     focused:([focusId isEqual:@"slider:volume"] || [focusId isEqual:@"btn:volMute"])
                    dragging:[dragSliderKey isEqual:@"volume"]
                    fullRect:vFull pal:&pal alpha:vAlpha];
        NSDictionary *snd = [self hitForId:@"btn:soundSub"];
        if (snd) {
            NSRect r = [[snd objectForKey:@"rect"] rectValue];
            NSBezierPath *p = [NSBezierPath bezierPathWithRoundedRect:r xRadius:19 yRadius:19];
            [btnBg setFill]; [p fill];
            if ([hoverId isEqual:@"btn:soundSub"]) { [hoverWash setFill]; [p fill]; }
            [btnRim setStroke]; [p setLineWidth:1.0]; [p stroke];
            LMDrawIcon(LMIconSliders, NSMakeRect(NSMidX(r) - 8.5, NSMidY(r) - 8.5, 17.0, 17.0), ink, NO);
            if ([focusId isEqual:@"btn:soundSub"]) [self drawFocusRing:r radius:19 pal:&pal alpha:vAlpha];
        }
        by += 50.0;

        NSArray *tiles = [state objectForKey:@"tiles"];
        CGFloat colGap = 8.0, colW = floor((inner - colGap) * 0.5), th = (CGFloat)LMSizeQuickTileHeight;
        for (int i = 0; i < (int)[tiles count]; ++i) {
            NSDictionary *t = [tiles objectAtIndex:i];
            NSString *tid = [t objectForKey:@"id"] ?: @"";
            NSString *bodyHid = [NSString stringWithFormat:@"tile:%@", tid];
            NSString *togHid = [NSString stringWithFormat:@"tileTog:%@", tid];
            BOOL isSplit = number(t, @"split");
            BOOL act = number(t, @"active");
            BOOL en = number(t, @"enabled");
            BOOL isPrs = [pressedId isEqual:bodyHid] || [pressedId isEqual:togHid];
            BOOL isHovBody = [hoverId isEqual:bodyHid];
            BOOL isHovTog = [hoverId isEqual:togHid];
            BOOL isFoc = [focusId isEqual:bodyHid] || [focusId isEqual:togHid];

            NSRect tr = NSMakeRect(left + (i % 2) * (colW + colGap), by + (i / 2) * (th + 8.0), colW, th);
            CGFloat rad = isPrs ? 11.0 : (act && !isSplit ? 12.0 : 16.0);
            NSBezierPath *tp = [NSBezierPath bezierPathWithRoundedRect:tr xRadius:rad yRadius:rad];
            NSColor *bgColor = (act && !isSplit) ? accentSoft : btnBg;
            NSColor *rimColor = (act && !isSplit) ? accentBorder : btnRim;
            [bgColor setFill]; [tp fill];
            if (isHovBody) { [hoverWash setFill]; [tp fill]; }
            if (isPrs) { [pressWash setFill]; [tp fill]; }
            [rimColor setStroke]; [tp setLineWidth:act && !isSplit ? 1.2 : 1.0]; [tp stroke];

            // Leading icon well
            NSRect wellR = NSMakeRect(NSMinX(tr) + 8.0, NSMidY(tr) - 18.0, 36.0, 36.0);
            CGFloat wellRRad = act ? 11.0 : 18.0;
            NSBezierPath *wp = [NSBezierPath bezierPathWithRoundedRect:wellR xRadius:wellRRad yRadius:wellRRad];
            if (act) [accentFill setFill];
            else [[ink colorWithAlphaComponent:(pal.dark ? 0.12 : 0.08) * vAlpha] setFill];
            [wp fill];
            if (isHovTog) { [hoverWash setFill]; [wp fill]; }
            NSColor *iconInk = !en ? [ink colorWithAlphaComponent:0.42 * vAlpha] : (act ? onAccent : ink);
            qsDrawTileIcon([t objectForKey:@"icon"] ?: @"", NSMidX(wellR), NSMidY(wellR), isPrs ? 16.0 : 17.5, act, iconInk);

            if (isSplit) {
                [[LMRawColor(pal.border) colorWithAlphaComponent:0.75 * vAlpha] setFill];
                NSRectFill(NSMakeRect(NSMinX(tr) + 49.0, NSMidY(tr) - 13.0, 1.0, 26.0));
            }

            CGFloat textX = isSplit ? (NSMinX(tr) + 56.0) : (NSMinX(tr) + 51.0);
            CGFloat chevReserve = number(t, @"hasSubArea") ? 14.0 : 6.0;
            CGFloat textW = MAX(24.0, NSMaxX(tr) - textX - chevReserve);
            NSString *title = [t objectForKey:@"title"] ?: @"";
            NSString *sub = [t objectForKey:@"subtitle"] ?: @"";
            NSColor *tColor = !en ? [ink colorWithAlphaComponent:0.46 * vAlpha] : ink;
            NSColor *sColor = !en ? [muted colorWithAlphaComponent:0.46 * vAlpha] : (act ? accentText : muted);
            if ([sub length]) {
                shellText(title, NSMakeRect(textX, NSMinY(tr) + 9.0, textW, 18.0), shellFont(12.5, YES, tColor));
                shellText(sub, NSMakeRect(textX, NSMinY(tr) + 27.0, textW, 16.0), shellFont(10.5, NO, sColor));
            } else {
                shellText(title, NSMakeRect(textX, NSMinY(tr), textW, th), shellFont(12.5, YES, tColor));
            }
            if (number(t, @"hasSubArea")) {
                LMDrawIcon(LMIconChevron, NSMakeRect(NSMaxX(tr) - 15.0, NSMidY(tr) - 5.5, 11.0, 11.0),
                           [muted colorWithAlphaComponent:0.78 * vAlpha], NO);
            }
            if (isFoc) [self drawFocusRing:tr radius:rad pal:&pal alpha:vAlpha];
        }
    } else if ([view isEqual:@"edit"]) {
        NSArray *tiles = [state objectForKey:@"tiles"];
        int tCount = (int)[tiles count];
        int rows = MAX(1, (tCount + 1) / 2);
        CGFloat boxPad = 8.0, editTileH = 46.0, colGap = 7.0;
        CGFloat activeBoxH = boxPad * 2.0 + rows * editTileH + (rows - 1) * 7.0;
        NSRect boxR = NSMakeRect(left, by, inner, activeBoxH);
        connDrawRoundedStroke(boxR, 16.0, 1.25, [LMRawColor(pal.outline) colorWithAlphaComponent:0.65 * vAlpha]);

        NSString *selId = [state objectForKey:@"selectedEditTile"] ?: @"";
        CGFloat colW = floor((inner - boxPad * 2.0 - colGap) * 0.5);
        for (int i = 0; i < tCount; ++i) {
            NSDictionary *t = [tiles objectAtIndex:i];
            NSString *tid = [t objectForKey:@"id"] ?: @"";
            NSString *hid = [NSString stringWithFormat:@"editTile:%@", tid];
            BOOL sel = [selId isEqual:tid];
            BOOL isDragSrc = draggingTile && [dragTileId isEqual:tid];
            BOOL isDragTarget = draggingTile && [dragOverId isEqual:tid] && ![dragTileId isEqual:tid];
            NSRect tr = NSMakeRect(left + boxPad + (i % 2) * (colW + colGap),
                                   by + boxPad + (i / 2) * (editTileH + 7.0), colW, editTileH);
            NSBezierPath *tp = [NSBezierPath bezierPathWithRoundedRect:tr xRadius:16.0 yRadius:16.0];
            NSColor *fill = isDragSrc ? [btnBg colorWithAlphaComponent:0.45 * vAlpha] : (sel ? accentSoft : btnBg);
            [fill setFill]; [tp fill];
            if ([hoverId isEqual:hid] && !draggingTile) { [hoverWash setFill]; [tp fill]; }
            NSColor *rim = (sel || isDragTarget) ? [LMRawColor(pal.accentFocus) colorWithAlphaComponent:vAlpha] : btnRim;
            [rim setStroke]; [tp setLineWidth:(sel || isDragTarget) ? 2.0 : 1.0]; [tp stroke];

            NSRect iconBg = NSMakeRect(NSMinX(tr) + 8.0, NSMidY(tr) - 14.0, 28.0, 28.0);
            [[ink colorWithAlphaComponent:(pal.dark ? 0.12 : 0.08) * vAlpha] setFill];
            [[NSBezierPath bezierPathWithOvalInRect:iconBg] fill];
            qsDrawTileIcon([t objectForKey:@"icon"] ?: @"", NSMidX(iconBg), NSMidY(iconBg), 15.0, number(t, @"active"), ink);
            shellText([t objectForKey:@"title"] ?: @"",
                      NSMakeRect(NSMinX(tr) + 42.0, NSMinY(tr), colW - 48.0, editTileH),
                      shellFont(12, YES, ink));
            if ([focusId isEqual:hid] && !sel) [self drawFocusRing:tr radius:16.0 pal:&pal alpha:vAlpha];
        }
        by += activeBoxH + 14.0;

        CGFloat catGap = 8.0, catCellW = floor((inner - catGap * 3.0) / 4.0);
        for (NSDictionary *cat in [state objectForKey:@"catalog"]) {
            [[LMRawColor(pal.border) colorWithAlphaComponent:0.55 * vAlpha] setFill];
            NSRectFill(NSMakeRect(left, by + 2.0, inner, 1.0));
            qsDrawTileIcon([cat objectForKey:@"icon"] ?: @"", left + 10.0, by + 16.0, 14.0, YES, ink);
            shellText([cat objectForKey:@"title"] ?: @"", NSMakeRect(left + 26.0, by + 6.0, inner - 30.0, 20.0),
                      shellFont(13, YES, ink));
            by += 28.0;
            NSArray *cTiles = [cat objectForKey:@"tiles"];
            int count = (int)[cTiles count];
            for (int i = 0; i < count; ++i) {
                NSDictionary *ct = [cTiles objectAtIndex:i];
                NSString *tid = [ct objectForKey:@"id"] ?: @"";
                NSString *hid = [NSString stringWithFormat:@"catTile:%@", tid];
                BOOL added = number(ct, @"added");
                CGFloat cx0 = left + (i % 4) * (catCellW + catGap);
                CGFloat cy0 = by + (i / 4) * 74.0;
                NSRect pillR = NSMakeRect(cx0 + floor((catCellW - 56.0) * 0.5), cy0 + 4.0, 56.0, 38.0);
                NSBezierPath *cp = [NSBezierPath bezierPathWithRoundedRect:pillR xRadius:16.0 yRadius:16.0];
                [(added ? [btnBg colorWithAlphaComponent:0.35 * vAlpha] : btnBg) setFill];
                [cp fill];
                if (!added && [hoverId isEqual:hid]) { [hoverWash setFill]; [cp fill]; }
                [(added ? [btnRim colorWithAlphaComponent:0.35 * vAlpha] : btnRim) setStroke];
                [cp setLineWidth:1.0]; [cp stroke];
                qsDrawTileIcon([ct objectForKey:@"icon"] ?: @"", NSMidX(pillR), NSMidY(pillR), 16.0, !added,
                               added ? [ink colorWithAlphaComponent:0.34 * vAlpha] : ink);
                if (!added) {
                    NSRect plusR = NSMakeRect(NSMaxX(pillR) - 11.0, NSMinY(pillR) - 4.0, 17.0, 17.0);
                    [accentFill setFill];
                    [[NSBezierPath bezierPathWithOvalInRect:plusR] fill];
                    LMDrawIcon(LMIconPlus, NSInsetRect(plusR, 3.0, 3.0), onAccent, NO);
                }
                qsDrawWrappedCenterText([ct objectForKey:@"title"] ?: @"",
                                        NSMakeRect(cx0, cy0 + 45.0, catCellW, 28.0),
                                        shellFont(10.5, NO, added ? [muted colorWithAlphaComponent:0.45 * vAlpha] : ink));
                if ([focusId isEqual:hid] && !added) [self drawFocusRing:pillR radius:16.0 pal:&pal alpha:vAlpha];
            }
            int cRows = (count + 3) / 4;
            by += cRows * 74.0 + 10.0;
        }
    } else {
        // Sub-areas
        NSDictionary *sub = [state objectForKey:@"subarea"];
        if (![sub isKindOfClass:[NSDictionary class]]) sub = [NSDictionary dictionary];
        if ([view isEqual:@"network"]) {
            BOOL wired = [[sub objectForKey:@"deviceType"] isEqual:@"ethernet"];
            BOOL active = [[sub objectForKey:@"device"] length] > 0;
            if (wired) connDrawEthernet(left + 12.0, by + 16.0, 16.0, active ? accentText : muted);
            else connDrawWifiSignal(active ? 4 : 0, NO, left + 12.0, by + 16.0, 16.0, active ? accentText : muted, [muted colorWithAlphaComponent:0.35 * vAlpha]);
            shellText([sub objectForKey:@"connection"] ?: @"Not connected", NSMakeRect(left + 30.0, by, inner - 34.0, 18.0), shellFont(13, YES, ink));
            NSString *cLbl = [sub objectForKey:@"connectivityLabel"] ?: @"";
            NSString *ip = [sub objectForKey:@"ip"] ?: @"";
            NSString *sline = ([cLbl length] && [ip length]) ? [NSString stringWithFormat:@"%@ · %@", cLbl, ip] : ([cLbl length] ? cLbl : ([ip length] ? ip : @"Offline"));
            connDrawTabular(sline, NSMakeRect(left + 30.0, by + 18.0, inner - 34.0, 16.0), LMFont(11, NO), muted, NO);
            by += 38.0;
            if (number(sub, @"wifiHardware") && number(sub, @"wireless")) {
                shellText(@"WI-FI NETWORKS", NSMakeRect(left, by + 2.0, inner, 16.0), shellFont(10.5, YES, muted));
                by += 22.0;
                NSArray *nets = [sub objectForKey:@"networks"];
                for (int i = 0; i < (int)[nets count]; ++i) {
                    NSDictionary *n = [nets objectAtIndex:i];
                    NSString *hid = [NSString stringWithFormat:@"wifi:%d", i];
                    NSRect rr = NSMakeRect(left, by, inner, 38.0);
                    BOOL conn = number(n, @"connected");
                    NSBezierPath *rp = [NSBezierPath bezierPathWithRoundedRect:rr xRadius:10 yRadius:10];
                    if (conn) { [accentSoft setFill]; [rp fill]; }
                    else if ([hoverId isEqual:hid]) { [hoverWash setFill]; [rp fill]; }
                    connDrawWifiSignal(number(n, @"bars"), number(n, @"secured"), NSMinX(rr) + 14.0, NSMidY(rr), 15.0,
                                       conn ? accentText : ink, [muted colorWithAlphaComponent:0.35 * vAlpha]);
                    shellText([n objectForKey:@"ssid"] ?: @"", NSMakeRect(NSMinX(rr) + 32.0, NSMinY(rr) + 3.0, inner - 62.0, 17.0), shellFont(12.5, YES, ink));
                    shellText(conn ? @"Connected" : (number(n, @"saved") ? @"Saved" : ([n objectForKey:@"security"] ?: @"Open")),
                              NSMakeRect(NSMinX(rr) + 32.0, NSMinY(rr) + 20.0, inner - 62.0, 15.0), shellFont(10.5, NO, conn ? accentText : muted));
                    if (conn) LMDrawIcon(LMIconCheck, NSMakeRect(NSMaxX(rr) - 24.0, NSMidY(rr) - 7.0, 14.0, 14.0), accentText, NO);
                    if ([focusId isEqual:hid]) [self drawFocusRing:rr radius:10 pal:&pal alpha:vAlpha];
                    by += 42.0;
                }
                if (![nets count]) {
                    shellText(@"No Wi-Fi networks found.", NSMakeRect(left, by, inner, 20.0), shellFont(12, NO, muted));
                    by += 26.0;
                }
                if (promptingWifi) {
                    NSRect boxR = NSMakeRect(left, by + 2.0, inner, 90.0);
                    [btnBg setFill];
                    [[NSBezierPath bezierPathWithRoundedRect:boxR xRadius:10 yRadius:10] fill];
                    shellText([NSString stringWithFormat:@"Password for “%@”", promptSsid ?: @""],
                              NSMakeRect(left + 10.0, by + 6.0, inner - 20.0, 16.0), shellFont(11, NO, muted));
                    NSDictionary *can = [self hitForId:@"wifi:cancel"];
                    if (can) {
                        NSRect r = [[can objectForKey:@"rect"] rectValue];
                        connDrawRoundedStroke(r, 13, 1.0, btnRim);
                        NSString *lbl = @"Cancel";
                        NSDictionary *lf = shellFont(11.5, YES, ink);
                        NSSize ls = [lbl sizeWithAttributes:lf];
                        [lbl drawAtPoint:NSMakePoint(round(NSMidX(r) - ls.width * 0.5), round(NSMidY(r) - ls.height * 0.5)) withAttributes:lf];
                    }
                    NSDictionary *jn = [self hitForId:@"wifi:join"];
                    if (jn) {
                        NSRect r = [[jn objectForKey:@"rect"] rectValue];
                        [accentFill setFill];
                        [[NSBezierPath bezierPathWithRoundedRect:r xRadius:13 yRadius:13] fill];
                        NSString *lbl = @"Connect";
                        NSDictionary *lf = shellFont(11.5, YES, onAccent);
                        NSSize ls = [lbl sizeWithAttributes:lf];
                        [lbl drawAtPoint:NSMakePoint(round(NSMidX(r) - ls.width * 0.5), round(NSMidY(r) - ls.height * 0.5)) withAttributes:lf];
                    }
                    by += 98.0;
                }
                by += 8.0;
            }
            NSDictionary *hs = [sub objectForKey:@"phoneHotspot"];
            if ([hs isKindOfClass:[NSDictionary class]] && number(hs, @"available")) {
                shellText(@"PHONE HOTSPOT", NSMakeRect(left, by + 2.0, inner, 16.0), shellFont(10.5, YES, muted));
                by += 22.0;
                NSRect rr = NSMakeRect(left, by, inner, 44.0);
                BOOL hsConn = number(hs, @"connected");
                NSBezierPath *rp = [NSBezierPath bezierPathWithRoundedRect:rr xRadius:10 yRadius:10];
                [(hsConn ? accentSoft : btnBg) setFill]; [rp fill];
                drawDeviceIcon(@"phone", NSMinX(rr) + 16.0, NSMidY(rr), 15.0, hsConn ? accentText : muted);
                shellText([hs objectForKey:@"name"] ?: @"Phone", NSMakeRect(NSMinX(rr) + 34.0, NSMinY(rr) + 5.0, inner - 118.0, 17.0), shellFont(12.5, YES, ink));
                shellText(hsConn ? @"Connected" : @"Available", NSMakeRect(NSMinX(rr) + 34.0, NSMinY(rr) + 22.0, inner - 118.0, 15.0), shellFont(10.5, NO, hsConn ? accentText : muted));
                shellText(hsConn ? @"Disconnect" : @"Connect", NSMakeRect(NSMaxX(rr) - 76.0, NSMinY(rr), 68.0, 44.0), shellFont(11.5, YES, accentText));
                if ([focusId isEqual:@"net:hotspot"]) [self drawFocusRing:rr radius:10 pal:&pal alpha:vAlpha];
                by += 48.0;
            }
            NSArray *vpns = [sub objectForKey:@"vpns"];
            if ([vpns count]) {
                shellText(@"VPN", NSMakeRect(left, by + 2.0, inner, 16.0), shellFont(10.5, YES, muted));
                by += 22.0;
                for (int i = 0; i < (int)[vpns count]; ++i) {
                    NSDictionary *v = [vpns objectAtIndex:i];
                    BOOL vOn = number(v, @"active");
                    NSString *hid = [NSString stringWithFormat:@"vpn:%d", i];
                    NSRect rr = NSMakeRect(left, by, inner, 38.0);
                    connDrawVpn(NSMinX(rr) + 14.0, NSMidY(rr), 15.0, vOn ? accentText : muted);
                    shellText([v objectForKey:@"name"] ?: @"VPN", NSMakeRect(NSMinX(rr) + 32.0, NSMinY(rr) + 4.0, inner - 78.0, 17.0), shellFont(12.5, YES, ink));
                    shellText(vOn ? @"Connected" : @"Off", NSMakeRect(NSMinX(rr) + 32.0, NSMinY(rr) + 20.0, inner - 78.0, 15.0), shellFont(10.5, NO, vOn ? accentText : muted));
                    connDrawSwitch(NSMakeRect(NSMaxX(rr) - 38.0, NSMidY(rr) - 10.0, 38.0, 20.0), vOn ? 1.0 : 0.0, YES, [focusId isEqual:hid], &pal, vAlpha);
                    by += 42.0;
                }
            }
            if ([[sub objectForKey:@"error"] length]) {
                shellText([sub objectForKey:@"error"], NSMakeRect(left, by, inner, 18.0), shellFont(11, NO, [LMRawColor(pal.critical) colorWithAlphaComponent:vAlpha]));
            }
        } else if ([view isEqual:@"bluetooth"]) {
            if (!number(sub, @"powered")) {
                shellText(@"Bluetooth is turned off.", NSMakeRect(left, by + 6.0, inner, 22.0), shellFont(12, NO, muted));
            } else {
                NSArray *conn = [sub objectForKey:@"connected"];
                NSArray *pair = [sub objectForKey:@"paired"];
                NSArray *secs = [NSArray arrayWithObjects:
                    [NSDictionary dictionaryWithObjectsAndKeys:@"CONNECTED", @"h", conn ?: [NSArray array], @"list", @"btConn", @"pfx", [NSNumber numberWithBool:YES], @"conn", nil],
                    [NSDictionary dictionaryWithObjectsAndKeys:@"PAIRED", @"h", pair ?: [NSArray array], @"list", @"btPair", @"pfx", [NSNumber numberWithBool:NO], @"conn", nil], nil];
                for (NSDictionary *sec in secs) {
                    NSArray *list = [sec objectForKey:@"list"];
                    if (![list count]) continue;
                    BOOL isConn = number(sec, @"conn");
                    shellText([sec objectForKey:@"h"], NSMakeRect(left, by, inner, 16.0), shellFont(10.5, YES, muted));
                    by += 20.0;
                    for (int i = 0; i < (int)[list count]; ++i) {
                        NSDictionary *d = [list objectAtIndex:i];
                        NSString *hid = [NSString stringWithFormat:@"%@:%d", [sec objectForKey:@"pfx"], i];
                        NSRect rr = NSMakeRect(left, by, inner, 42.0);
                        NSBezierPath *rp = [NSBezierPath bezierPathWithRoundedRect:rr xRadius:10 yRadius:10];
                        if (isConn) { [accentSoft setFill]; [rp fill]; }
                        else if ([hoverId isEqual:hid]) { [hoverWash setFill]; [rp fill]; }
                        drawDeviceIcon([d objectForKey:@"category"] ?: @"bluetooth", NSMinX(rr) + 15.0, NSMidY(rr), 16.0, isConn ? accentText : muted);
                        id bat = [d objectForKey:@"battery"];
                        NSString *subLbl = isConn ? @"Connected" : @"Not connected";
                        NSString *figure = [d objectForKey:@"batteryFigure"];
                        if (!figure && bat && bat != [NSNull null]) figure = [NSString stringWithFormat:@"%d%%", [bat intValue]];
                        if (figure) subLbl = [NSString stringWithFormat:@"%@ · %@", subLbl, figure];
                        if (number(d, @"batteryCharging")) subLbl = [subLbl stringByAppendingString:@" · Charging"];
                        shellText([d objectForKey:@"name"] ?: @"Device", NSMakeRect(NSMinX(rr) + 34.0, NSMinY(rr) + 4.0, inner - 116.0, 17.0), shellFont(12.5, YES, ink));
                        shellText(subLbl, NSMakeRect(NSMinX(rr) + 34.0, NSMinY(rr) + 21.0, inner - 116.0, 15.0), shellFont(10.5, NO, isConn ? accentText : muted));
                        NSString *verb = isConn ? @"Disconnect" : @"Connect";
                        shellText(verb, NSMakeRect(NSMaxX(rr) - 76.0, NSMinY(rr), 68.0, 42.0), shellFont(11.5, YES, accentText));
                        if ([focusId isEqual:hid]) [self drawFocusRing:rr radius:10 pal:&pal alpha:vAlpha];
                        by += 46.0;
                    }
                    by += 6.0;
                }
                if (![conn count] && ![pair count]) {
                    shellText(@"No paired devices.", NSMakeRect(left, by + 6.0, inner, 22.0), shellFont(12, NO, muted));
                }
            }
        } else if ([view isEqual:@"sound"]) {
            NSArray *secs = [sub objectForKey:@"sections"];
            for (int si = 0; si < 2 && si < (int)[secs count]; ++si) {
                NSDictionary *g = [secs objectAtIndex:si];
                BOOL muted = number(g, @"mute");
                NSRect mR = NSMakeRect(left, by, 38.0, 38.0);
                [(muted ? accentSoft : btnBg) setFill];
                [[NSBezierPath bezierPathWithRoundedRect:mR xRadius:19 yRadius:19] fill];
                if (si == 0) drawStatusSpeakerIcon(NSMidX(mR), NSMidY(mR), 16.0, number(g, @"volume"), muted, muted ? [LMRawColor(pal.critical) colorWithAlphaComponent:vAlpha] : ink);
                else drawPrivacyMicIcon(NSMidX(mR), NSMidY(mR), 14.0, muted, muted ? [LMRawColor(pal.critical) colorWithAlphaComponent:vAlpha] : ink);
                NSString *rHid = [NSString stringWithFormat:@"sndRoute:%d", si];
                NSRect rBox = NSMakeRect(left + 44.0, by, inner - 44.0, 38.0);
                NSBezierPath *rbp = [NSBezierPath bezierPathWithRoundedRect:rBox xRadius:10 yRadius:10];
                [btnBg setFill]; [rbp fill];
                if ([hoverId isEqual:rHid]) { [hoverWash setFill]; [rbp fill]; }
                shellText([g objectForKey:@"title"] ?: @"", NSMakeRect(NSMinX(rBox) + 10.0, NSMinY(rBox) + 3.0, NSWidth(rBox) - 34.0, 14.0), shellFont(10.5, NO, muted ? [LMRawColor(pal.critical) colorWithAlphaComponent:vAlpha] : [LMRawColor(pal.muted) colorWithAlphaComponent:vAlpha]));
                shellText([g objectForKey:@"label"] ?: @"", NSMakeRect(NSMinX(rBox) + 10.0, NSMinY(rBox) + 17.0, NSWidth(rBox) - 34.0, 17.0), shellFont(12.5, YES, ink));
                LMDrawIcon(LMIconChevronDown, NSMakeRect(NSMaxX(rBox) - 22.0, NSMidY(rBox) - 6.0, 12.0, 12.0), [LMRawColor(pal.muted) colorWithAlphaComponent:vAlpha], NO);
                if ([focusId isEqual:rHid]) [self drawFocusRing:rBox radius:10 pal:&pal alpha:vAlpha];
                by += 44.0;
                NSString *sKey = si == 0 ? @"volume" : @"inputVolume";
                int val = [self level:sKey];
                NSRect sBox = NSMakeRect(left, by, inner, 34.0);
                [self drawPillSlider:sBox value:val min:0 max:si == 0 ? 100 : 150
                                icon:si == 0 ? @"speaker" : @"mic" muted:muted
                             focused:[focusId isEqual:(si == 0 ? @"slider:volume" : @"slider:inputVolume")]
                            dragging:[dragSliderKey isEqual:sKey]
                            fullRect:sBox pal:&pal alpha:vAlpha];
                by += 40.0;
                BOOL open = si == 0 ? outPickerOpen : inPickerOpen;
                if (open) {
                    NSArray *devs = [g objectForKey:@"devices"];
                    for (int di = 0; di < (int)[devs count]; ++di) {
                        NSDictionary *d = [devs objectAtIndex:di];
                        NSString *did = [d objectForKey:@"id"] ?: @"";
                        BOOL chosen = [did isEqual:[g objectForKey:@"selected"]];
                        BOOL dAvail = number(d, @"available");
                        NSRect dr = NSMakeRect(left + 8.0, by, inner - 16.0, 32.0);
                        if (chosen) { [accentSoft setFill]; [[NSBezierPath bezierPathWithRoundedRect:dr xRadius:8 yRadius:8] fill]; }
                        if (chosen) LMDrawIcon(LMIconCheck, NSMakeRect(NSMinX(dr) + 8.0, NSMidY(dr) - 6.5, 13.0, 13.0), accentText, NO);
                        shellText([d objectForKey:@"label"] ?: @"", NSMakeRect(NSMinX(dr) + 26.0, NSMinY(dr), NSWidth(dr) - (dAvail ? 34.0 : 94.0), 32.0),
                                  shellFont(12, chosen, dAvail ? (chosen ? accentText : ink) : [ink colorWithAlphaComponent:0.46 * vAlpha]));
                        if (!dAvail) shellText(@"Unplugged", NSMakeRect(NSMaxX(dr) - 66.0, NSMinY(dr), 60.0, 32.0), shellFont(10, YES, [LMRawColor(pal.muted) colorWithAlphaComponent:0.75 * vAlpha]));
                        by += 34.0;
                    }
                    by += 6.0;
                }
                by += 10.0;
            }
            NSDictionary *cap = [sub objectForKey:@"captions"];
            BOOL capOn = [cap isKindOfClass:[NSDictionary class]] && number(cap, @"enabled");
            NSRect capR = NSMakeRect(left, by, inner, 36.0);
            shellText(@"Live Captions", NSMakeRect(left + 8.0, by, inner - 60.0, 36.0), shellFont(12.5, YES, ink));
            connDrawSwitch(NSMakeRect(NSMaxX(capR) - 38.0, NSMidY(capR) - 10.0, 38.0, 20.0), capOn ? 1.0 : 0.0, YES, [focusId isEqual:@"snd:captions"], &pal, vAlpha);
            by += 42.0;
            NSRect npR = NSMakeRect(left, by, inner, 32.0);
            [btnBg setFill]; [[NSBezierPath bezierPathWithRoundedRect:npR xRadius:16 yRadius:16] fill];
            connDrawRoundedStroke(npR, 16, 1.0, btnRim);
            NSString *npLbl = @"Now Playing";
            NSDictionary *nf = shellFont(12, YES, ink);
            NSSize ns = [npLbl sizeWithAttributes:nf];
            [npLbl drawAtPoint:NSMakePoint(round(NSMidX(npR) - ns.width * 0.5), round(NSMidY(npR) - ns.height * 0.5)) withAttributes:nf];
            if ([focusId isEqual:@"snd:nowPlaying"]) [self drawFocusRing:npR radius:16 pal:&pal alpha:vAlpha];
        } else if ([view isEqual:@"cast"]) {
            CGFloat segW = floor((inner - 4.0) / 3.0);
            NSString *curMode = [sub objectForKey:@"sourceMode"] ?: @"screen";
            NSString *cModes[3] = { @"screen", @"window", @"audio" };
            NSString *cLabels[3] = { @"Screen", @"Window", @"Audio" };
            [[LMRawColor(pal.segmentedBg) colorWithAlphaComponent:vAlpha] setFill];
            [[NSBezierPath bezierPathWithRoundedRect:NSMakeRect(left, by, inner, 30.0) xRadius:8 yRadius:8] fill];
            for (int i = 0; i < 3; ++i) {
                NSRect sr = NSMakeRect(left + i * (segW + 2.0), by, segW, 30.0);
                BOOL sel = [curMode isEqual:cModes[i]];
                if (sel) {
                    [[LMRawColor(pal.segmentedSelectedBg) colorWithAlphaComponent:vAlpha] setFill];
                    [[NSBezierPath bezierPathWithRoundedRect:NSInsetRect(sr, 2, 2) xRadius:6 yRadius:6] fill];
                }
                NSDictionary *sf = shellFont(12, sel, sel ? ink : muted);
                NSSize ss = [cLabels[i] sizeWithAttributes:sf];
                [cLabels[i] drawAtPoint:NSMakePoint(round(NSMidX(sr) - ss.width * 0.5), round(NSMidY(sr) - ss.height * 0.5)) withAttributes:sf];
            }
            by += 38.0;
            BOOL incAud = number(sub, @"includeAudio");
            shellText(@"Computer audio", NSMakeRect(left + 4.0, by, inner - 48.0, 30.0), shellFont(12.5, NO, ink));
            connDrawSwitch(NSMakeRect(left + inner - 38.0, by + 5.0, 38.0, 20.0), incAud ? 1.0 : 0.0, YES, [focusId isEqual:@"cast:audio"], &pal, vAlpha);
            by += 36.0;
            NSDictionary *sess = [sub objectForKey:@"session"];
            NSString *sst = [sess isKindOfClass:[NSDictionary class]] ? ([sess objectForKey:@"state"] ?: @"idle") : @"idle";
            if ([sst isEqual:@"connecting"] || [sst isEqual:@"pairing"] || [sst isEqual:@"casting"]) {
                NSRect box = NSMakeRect(left, by, inner, 44.0);
                [accentSoft setFill]; [[NSBezierPath bezierPathWithRoundedRect:box xRadius:10 yRadius:10] fill];
                shellText([sess objectForKey:@"targetName"] ?: @"TV", NSMakeRect(left + 10.0, by + 5.0, inner - 84.0, 17.0), shellFont(12.5, YES, ink));
                shellText([sess objectForKey:@"status"] ?: @"Casting", NSMakeRect(left + 10.0, by + 22.0, inner - 84.0, 15.0), shellFont(10.5, NO, accentText));
                NSRect stopR = NSMakeRect(left + inner - 62.0, by + 8.0, 56.0, 28.0);
                connDrawRoundedStroke(stopR, 14, 1.0, btnRim);
                NSString *stLbl = castStopTitle(sst);
                NSDictionary *stf = shellFont(11.5, YES, ink);
                NSSize sts = [stLbl sizeWithAttributes:stf];
                [stLbl drawAtPoint:NSMakePoint(round(NSMidX(stopR) - sts.width * 0.5), round(NSMidY(stopR) - sts.height * 0.5)) withAttributes:stf];
                by += 52.0;
            }
            shellText(@"DEVICES", NSMakeRect(left, by, inner, 16.0), shellFont(10.5, YES, muted));
            by += 22.0;
            NSArray *devs = [sub objectForKey:@"devices"];
            for (int i = 0; i < (int)[devs count]; ++i) {
                NSDictionary *d = [devs objectAtIndex:i];
                BOOL isAct = number(d, @"active");
                BOOL online = number(d, @"online");
                NSRect rr = NSMakeRect(left, by, inner, 42.0);
                [btnBg setFill]; [[NSBezierPath bezierPathWithRoundedRect:rr xRadius:10 yRadius:10] fill];
                connDrawCastGlyph(NSMinX(rr) + 16.0, NSMidY(rr), 15.0, isAct ? accentText : muted);
                shellText([d objectForKey:@"name"] ?: @"Receiver", NSMakeRect(NSMinX(rr) + 34.0, NSMinY(rr) + 4.0, inner - 96.0, 17.0), shellFont(12.5, YES, online ? ink : muted));
                shellText(castDeviceWords(d, devs), NSMakeRect(NSMinX(rr) + 34.0, NSMinY(rr) + 21.0, inner - 96.0, 15.0), shellFont(10.5, NO, muted));
                shellText(isAct ? castStopTitle(sst) : @"Cast", NSMakeRect(NSMaxX(rr) - 48.0, NSMinY(rr), 40.0, 42.0), shellFont(11.5, YES, online || isAct ? accentText : muted));
                by += 46.0;
            }
            if (![devs count]) {
                shellText(number(sub, @"enabled") ? @"No receivers found nearby." : @"Casting is unavailable in Preview.",
                          NSMakeRect(left, by + 4.0, inner, 20.0), shellFont(12, NO, muted));
                by += 32.0;
            }
            castDrawWords(castWords(sub), left, by, inner, [[sub objectForKey:@"error"] length] ? [LMRawColor(pal.critical) colorWithAlphaComponent:vAlpha] : ink);
        } else if ([view isEqual:@"power"]) {
            shellText([sub objectForKey:@"source"] ?: @"Power", NSMakeRect(left, by, inner, 18.0), shellFont(12, NO, muted));
            shellText([sub objectForKey:@"summary"] ?: @"", NSMakeRect(left, by + 18.0, inner, 24.0), shellFont(16, YES, ink));
            if (number(sub, @"hasBattery")) {
                int pct = MAX(0, MIN(100, number(sub, @"capacity")));
                LMDrawFadedMeter(NSMakeRect(left, by + 46.0, inner, LMSizeMeterTrack), pct,
                                 LMMeterToneForBattery(pct, number(sub, @"charging"), NO), rtl, vAlpha);
            }
            by += 58.0;
            shellText(@"STAY AWAKE", NSMakeRect(left, by, inner, 16.0), shellFont(10.5, YES, muted));
            by += 22.0;
            NSString *sMode = [sub objectForKey:@"stayAwakeMode"] ?: @"off";
            CGFloat sw = floor((inner - 4.0) / 3.0);
            NSString *smKeys[3] = { @"off", @"awake", @"unlocked" };
            NSString *smLabels[3] = { @"Off", @"Awake", @"Unlocked" };
            [[LMRawColor(pal.segmentedBg) colorWithAlphaComponent:vAlpha] setFill];
            [[NSBezierPath bezierPathWithRoundedRect:NSMakeRect(left, by, inner, 30.0) xRadius:8 yRadius:8] fill];
            for (int i = 0; i < 3; ++i) {
                NSRect sr = NSMakeRect(left + i * (sw + 2.0), by, sw, 30.0);
                BOOL sel = [sMode isEqual:smKeys[i]];
                if (sel) {
                    [[LMRawColor(pal.segmentedSelectedBg) colorWithAlphaComponent:vAlpha] setFill];
                    [[NSBezierPath bezierPathWithRoundedRect:NSInsetRect(sr, 2, 2) xRadius:6 yRadius:6] fill];
                }
                NSDictionary *sf = shellFont(11.5, sel, sel ? ink : muted);
                NSSize ss = [smLabels[i] sizeWithAttributes:sf];
                [smLabels[i] drawAtPoint:NSMakePoint(round(NSMidX(sr) - ss.width * 0.5), round(NSMidY(sr) - ss.height * 0.5)) withAttributes:sf];
            }
            by += 38.0;
            if (number(sub, @"sessionEditable") && ![sMode isEqual:@"off"]) {
                NSString *dur = [sub objectForKey:@"stayAwakeDuration"] ?: @"1h";
                NSString *dKeys[5] = { @"30m", @"1h", @"2h", @"agents", @"indefinite" };
                NSArray *dLabels = stayAwakeDurationTitles();
                CGFloat dw = floor((inner - 8.0) / 5.0);
                for (int i = 0; i < 5; ++i) {
                    NSRect sr = NSMakeRect(left + i * (dw + 2.0), by, dw, 28.0);
                    BOOL sel = [dur isEqual:dKeys[i]];
                    [(sel ? accentSoft : btnBg) setFill];
                    [[NSBezierPath bezierPathWithRoundedRect:sr xRadius:8 yRadius:8] fill];
                    NSDictionary *sf = shellFont(11, sel, sel ? accentText : ink);
                    NSSize ss = [[dLabels objectAtIndex:i] sizeWithAttributes:sf];
                    [[dLabels objectAtIndex:i] drawAtPoint:NSMakePoint(round(NSMidX(sr) - ss.width * 0.5), round(NSMidY(sr) - ss.height * 0.5)) withAttributes:sf];
                }
                by += 38.0;
            }
            NSArray *profs = [sub objectForKey:@"profiles"];
            NSArray *pLabels = [sub objectForKey:@"profileLabels"];
            if ([profs isKindOfClass:[NSArray class]] && [profs count] >= 2 && [pLabels count] == [profs count]) {
                shellText(@"POWER MODE", NSMakeRect(left, by, inner, 16.0), shellFont(10.5, YES, muted));
                by += 22.0;
                int pc = (int)[profs count];
                CGFloat pw = floor((inner - (pc - 1) * 2.0) / pc);
                NSString *activeP = [sub objectForKey:@"profile"] ?: @"";
                [[LMRawColor(pal.segmentedBg) colorWithAlphaComponent:vAlpha] setFill];
                [[NSBezierPath bezierPathWithRoundedRect:NSMakeRect(left, by, inner, 30.0) xRadius:8 yRadius:8] fill];
                for (int i = 0; i < pc; ++i) {
                    NSRect sr = NSMakeRect(left + i * (pw + 2.0), by, pw, 30.0);
                    BOOL sel = [activeP isEqual:[profs objectAtIndex:i]];
                    if (sel) {
                        [[LMRawColor(pal.segmentedSelectedBg) colorWithAlphaComponent:vAlpha] setFill];
                        [[NSBezierPath bezierPathWithRoundedRect:NSInsetRect(sr, 2, 2) xRadius:6 yRadius:6] fill];
                    }
                    NSString *plbl = [pLabels objectAtIndex:i];
                    NSDictionary *sf = shellFont(11.5, sel, sel ? ink : muted);
                    NSSize ss = [plbl sizeWithAttributes:sf];
                    [plbl drawAtPoint:NSMakePoint(round(NSMidX(sr) - ss.width * 0.5), round(NSMidY(sr) - ss.height * 0.5)) withAttributes:sf];
                }
                by += 38.0;
            } else if (number(sub, @"hasBattery")) {
                BOOL bs = number(sub, @"saverActive") || number(sub, @"manualSaver");
                shellText(@"Battery Saver", NSMakeRect(left + 4.0, by, inner - 50.0, 34.0), shellFont(12.5, YES, ink));
                connDrawSwitch(NSMakeRect(left + inner - 38.0, by + 7.0, 38.0, 20.0), bs ? 1.0 : 0.0, number(sub, @"sessionEditable"), [focusId isEqual:@"pwr:saver"], &pal, vAlpha);
                by += 40.0;
            }
            if ([[sub objectForKey:@"stayAwakeDetail"] length]) {
                shellText([sub objectForKey:@"stayAwakeDetail"], NSMakeRect(left, by, inner, 18.0), shellFont(11, NO, muted));
                by += 20.0;
            }
            NSArray *periphs = [sub objectForKey:@"peripherals"];
            if ([periphs isKindOfClass:[NSArray class]] && [periphs count]) {
                by += 10.0;
                shellText(@"DEVICE BATTERIES", NSMakeRect(left, by, inner, 16.0), shellFont(10.5, YES, muted));
                by += 20.0;
                // One column of figures, so that the meters and figures of the list line up.
                CGFloat figureW = ceil(LMMeasureTabularString(@"100%", shellFont(11.5, YES, ink)).width);
                for (NSDictionary *pd in periphs)
                    figureW = MAX(figureW, ceil(LMMeasureTabularString([pd objectForKey:@"figure"] ?: @"",
                                                                       shellFont(11.5, YES, ink)).width));
                for (int i = 0; i < (int)[periphs count]; ++i) {
                    NSDictionary *pd = [periphs objectAtIndex:i];
                    NSString *hid = [NSString stringWithFormat:@"pwrDev:%d", i];
                    NSRect rr = NSMakeRect(left, by, inner, 40.0);
                    NSBezierPath *rp = [NSBezierPath bezierPathWithRoundedRect:rr xRadius:10 yRadius:10];
                    [btnBg setFill]; [rp fill];
                    if ([hoverId isEqual:hid]) { [hoverWash setFill]; [rp fill]; }
                    NSColor *figureInk = ink;
                    if (number(pd, @"low") && !number(pd, @"held"))
                        figureInk = [LMRawColor(number(pd, @"critical") ? pal.critical : pal.warning)
                                     colorWithAlphaComponent:vAlpha];
                    drawDeviceIcon([pd objectForKey:@"category"] ?: @"bluetooth",
                                   NSMinX(rr) + 15.0, NSMidY(rr), 16.0, accentText);
                    CGFloat figureX = NSMaxX(rr) - 10.0 - figureW;
                    CGFloat meterX = figureX - 8.0 - 64.0;
                    CGFloat textW = meterX - 8.0 - (NSMinX(rr) + 34.0);
                    NSString *words = [pd objectForKey:@"words"];
                    shellText([pd objectForKey:@"name"] ?: @"Device",
                              NSMakeRect(NSMinX(rr) + 34.0, NSMinY(rr) + ([words length] ? 4.0 : 12.0), textW, 16.0),
                              shellFont(12.5, YES, ink));
                    shellText(words, NSMakeRect(NSMinX(rr) + 34.0, NSMinY(rr) + 20.0, textW, 15.0),
                              shellFont(10.5, NO, muted));
                    LMMeterTone tone;
                    if (LMMeterToneNamed([pd objectForKey:@"tone"], &tone))
                        LMDrawFadedMeter(NSMakeRect(meterX, round(NSMidY(rr) - LMSizeMeterTrack * 0.5), 64.0, LMSizeMeterTrack),
                                         number(pd, @"capacity"), tone, rtl, vAlpha);
                    NSString *figure = [pd objectForKey:@"figure"] ?: @"";
                    NSDictionary *pf = shellFont(11.5, YES, figureInk);
                    NSSize ps = LMMeasureTabularString(figure, pf);
                    LMDrawTabularString(figure, NSMakePoint(round(NSMaxX(rr) - 10.0 - ps.width),
                                                            round(NSMidY(rr) - ps.height * 0.5)), pf);
                    if ([focusId isEqual:hid]) [self drawFocusRing:rr radius:10 pal:&pal alpha:vAlpha];
                    by += 44.0;
                }
            }
        } else if ([view isEqual:@"stylus"]) {
            BOOL hasBat = number(sub, @"hasBattery");
            BOOL sLow = number(sub, @"low") && !number(sub, @"held");
            NSColor *warnInk = [LMRawColor(number(sub, @"critical") ? pal.critical : pal.warning) colorWithAlphaComponent:vAlpha];
            drawDeviceIcon(@"stylus", left + 10.0, by + 18.0, 18.0, sLow ? warnInk : accentText);
            shellText([sub objectForKey:@"name"] ?: @"Stylus",
                      NSMakeRect(left + 28.0, by, inner - 32.0, 18.0), shellFont(13, YES, ink));
            shellText([sub objectForKey:@"status"] ?: @"Ready",
                      NSMakeRect(left + 28.0, by + 18.0, inner - 32.0, 18.0),
                      shellFont(11.5, hasBat, sLow ? warnInk : (hasBat ? ink : muted)));
            LMMeterTone tone;
            if (hasBat && LMMeterToneNamed([sub objectForKey:@"tone"], &tone))
                LMDrawFadedMeter(NSMakeRect(left, by + 44.0, inner, LMSizeMeterTrack),
                                 number(sub, @"capacity"), tone, rtl, vAlpha);
            by += hasBat ? 58.0 : 44.0;
            shellText(@"PEN TOOLS", NSMakeRect(left, by, inner, 16.0), shellFont(10.5, YES, muted));
            by += 22.0;
            NSString *toolIds[2] = { @"stylus:newNote", @"stylus:capture" };
            NSString *toolLbls[2] = { @"New Note", @"Capture Screen" };
            for (int i = 0; i < 2; ++i) {
                NSDictionary *th = [self hitForId:toolIds[i]];
                if (!th) continue;
                NSRect r = [[th objectForKey:@"rect"] rectValue];
                NSBezierPath *p = [NSBezierPath bezierPathWithRoundedRect:r xRadius:17 yRadius:17];
                [btnBg setFill]; [p fill];
                if ([hoverId isEqual:toolIds[i]]) { [hoverWash setFill]; [p fill]; }
                if ([pressedId isEqual:toolIds[i]]) { [pressWash setFill]; [p fill]; }
                [btnRim setStroke]; [p setLineWidth:1.0]; [p stroke];
                if (i == 0) drawDeviceIcon(@"stylus", NSMinX(r) + 18.0, NSMidY(r), 14.0, ink);
                else qsDrawCaptureIcon(NSMinX(r) + 18.0, NSMidY(r), 14.5, ink);
                NSDictionary *tf = shellFont(11.5, YES, ink);
                NSSize ts = [toolLbls[i] sizeWithAttributes:tf];
                [toolLbls[i] drawAtPoint:NSMakePoint(round(NSMinX(r) + 31.0), round(NSMidY(r) - ts.height * 0.5)) withAttributes:tf];
                if ([focusId isEqual:toolIds[i]]) [self drawFocusRing:r radius:17 pal:&pal alpha:vAlpha];
            }
            by += 38.0 + 10.0;
            shellText(@"TIP FEEL", NSMakeRect(left, by, inner, 16.0), shellFont(10.5, YES, muted));
            by += 22.0;
            int pIdx = number(sub, @"pressureIndex");
            NSArray *pLbls = [sub objectForKey:@"pressureLabels"];
            if (![pLbls isKindOfClass:[NSArray class]] || [pLbls count] < 3)
                pLbls = [NSArray arrayWithObjects:@"Soft", @"Normal", @"Firm", nil];
            CGFloat tw = floor((inner - 4.0) / 3.0);
            [[LMRawColor(pal.segmentedBg) colorWithAlphaComponent:vAlpha] setFill];
            [[NSBezierPath bezierPathWithRoundedRect:NSMakeRect(left, by, inner, 30.0) xRadius:8 yRadius:8] fill];
            for (int i = 0; i < 3; ++i) {
                NSRect sr = NSMakeRect(left + i * (tw + 2.0), by, tw, 30.0);
                BOOL sel = (pIdx == i);
                if (sel) {
                    [[LMRawColor(pal.segmentedSelectedBg) colorWithAlphaComponent:vAlpha] setFill];
                    [[NSBezierPath bezierPathWithRoundedRect:NSInsetRect(sr, 2, 2) xRadius:6 yRadius:6] fill];
                }
                NSString *lbl = [pLbls objectAtIndex:i];
                NSDictionary *sf = shellFont(11.5, sel, sel ? ink : muted);
                NSSize ss = [lbl sizeWithAttributes:sf];
                [lbl drawAtPoint:NSMakePoint(round(NSMidX(sr) - ss.width * 0.5), round(NSMidY(sr) - ss.height * 0.5)) withAttributes:sf];
                NSString *shid = [NSString stringWithFormat:@"stylusTip:%d", i];
                if ([focusId isEqual:shid]) [self drawFocusRing:sr radius:8 pal:&pal alpha:vAlpha];
            }
            by += 38.0;
            BOOL palm = [sub objectForKey:@"palmRejection"] ? number(sub, @"palmRejection") != 0 : YES;
            shellText(@"Ignore touch while using pen", NSMakeRect(left + 4.0, by, inner - 50.0, 38.0),
                      shellFont(12.5, YES, number(sub, @"canEdit") ? ink : muted));
            connDrawSwitch(NSMakeRect(left + inner - 38.0, by + 9.0, 38.0, 20.0),
                           palm ? 1.0 : 0.0, number(sub, @"canEdit") != 0,
                           [focusId isEqual:@"stylus:palm"], &pal, vAlpha);
        } else if ([view isEqual:@"modes"]) {
            shellText([NSString stringWithFormat:@"QUIET · %@", [[sub objectForKey:@"dndLabel"] uppercaseString] ?: @"OFF"],
                      NSMakeRect(left, by, inner, 16.0), shellFont(10.5, YES, muted));
            by += 26.0;
            CGFloat qw = floor((inner - 12.0) / 3.0);
            NSString *qLbls[3] = { @"Quiet 30m", @"Quiet 1h", @"Quiet 2h" };
            for (int i = 0; i < 3; ++i) {
                NSRect r = NSMakeRect(left + i * (qw + 6.0), by, qw, 32.0);
                [btnBg setFill]; [[NSBezierPath bezierPathWithRoundedRect:r xRadius:16 yRadius:16] fill];
                connDrawRoundedStroke(r, 16, 1.0, btnRim);
                NSDictionary *qf = shellFont(11.5, YES, ink);
                NSSize qs = [qLbls[i] sizeWithAttributes:qf];
                [qLbls[i] drawAtPoint:NSMakePoint(round(NSMidX(r) - qs.width * 0.5), round(NSMidY(r) - qs.height * 0.5)) withAttributes:qf];
                if ([focusId isEqual:[NSString stringWithFormat:@"modeQuiet:%d", i]]) [self drawFocusRing:r radius:16 pal:&pal alpha:vAlpha];
            }
            by += 38.0 + 14.0;
            shellText(@"FOCUS SESSION", NSMakeRect(left, by, inner, 16.0), shellFont(10.5, YES, muted));
            by += 24.0;
            NSDictionary *focus = [sub objectForKey:@"focus"];
            BOOL fAct = [focus isKindOfClass:[NSDictionary class]] && number(focus, @"active");
            CGFloat bw = floor((inner - 8.0) * 0.5);
            if (fAct) {
                NSRect r1 = NSMakeRect(left, by + 6.0, bw, 32.0);
                NSRect r2 = NSMakeRect(left + bw + 8.0, by + 6.0, bw, 32.0);
                [btnBg setFill]; [[NSBezierPath bezierPathWithRoundedRect:r1 xRadius:16 yRadius:16] fill];
                connDrawRoundedStroke(r1, 16, 1.0, btnRim);
                [accentFill setFill]; [[NSBezierPath bezierPathWithRoundedRect:r2 xRadius:16 yRadius:16] fill];
                NSString *extLbl = @"+15m";
                NSDictionary *ef1 = shellFont(12, YES, ink);
                NSSize es1 = [extLbl sizeWithAttributes:ef1];
                [extLbl drawAtPoint:NSMakePoint(round(NSMidX(r1) - es1.width * 0.5), round(NSMidY(r1) - es1.height * 0.5)) withAttributes:ef1];
                NSString *endLbl = @"End Focus";
                NSDictionary *ef2 = shellFont(12, YES, onAccent);
                NSSize es2 = [endLbl sizeWithAttributes:ef2];
                [endLbl drawAtPoint:NSMakePoint(round(NSMidX(r2) - es2.width * 0.5), round(NSMidY(r2) - es2.height * 0.5)) withAttributes:ef2];
            } else {
                NSString *fLbls[2] = { @"Focus 25m", @"Focus 45m" };
                for (int i = 0; i < 2; ++i) {
                    NSRect r = NSMakeRect(left + i * (bw + 8.0), by, bw, 32.0);
                    [btnBg setFill]; [[NSBezierPath bezierPathWithRoundedRect:r xRadius:16 yRadius:16] fill];
                    connDrawRoundedStroke(r, 16, 1.0, btnRim);
                    NSDictionary *ff = shellFont(12, YES, ink);
                    NSSize fs = [fLbls[i] sizeWithAttributes:ff];
                    [fLbls[i] drawAtPoint:NSMakePoint(round(NSMidX(r) - fs.width * 0.5), round(NSMidY(r) - fs.height * 0.5)) withAttributes:ff];
                }
            }
        } else if ([view isEqual:@"continuity"]) {
            shellText(@"PAIRED PHONES", NSMakeRect(left, by, inner, 16.0), shellFont(10.5, YES, muted));
            by += 22.0;
            NSArray *pDevs = [sub objectForKey:@"pairedDevices"];
            for (NSDictionary *d in pDevs) {
                NSRect rr = NSMakeRect(left, by, inner, 40.0);
                [btnBg setFill]; [[NSBezierPath bezierPathWithRoundedRect:rr xRadius:10 yRadius:10] fill];
                drawDeviceIcon(@"phone", NSMinX(rr) + 16.0, NSMidY(rr), 15.0, accentText);
                shellText([d objectForKey:@"name"] ?: @"Device", NSMakeRect(NSMinX(rr) + 34.0, NSMinY(rr) + 4.0, inner - 50.0, 17.0), shellFont(12.5, YES, ink));
                shellText(number(d, @"online") ? @"Nearby" : @"Away", NSMakeRect(NSMinX(rr) + 34.0, NSMinY(rr) + 21.0, inner - 50.0, 14.0), shellFont(10.5, NO, muted));
                by += 44.0;
            }
            if (![pDevs count]) shellText(number(sub, @"enabled") ? @"No phone is paired yet." : @"Continuity is off.", NSMakeRect(left, by, inner, 24.0), shellFont(12, NO, muted));
        } else if ([view isEqual:@"privacy"]) {
            if (number(sub, @"screenSharing")) {
                NSRect bn = NSMakeRect(left, by, inner, 38.0);
                [accentSoft setFill]; [[NSBezierPath bezierPathWithRoundedRect:bn xRadius:8 yRadius:8] fill];
                shellText([[sub objectForKey:@"privateContent"] isEqual:@"shown"]
                          ? @"Private content is shown while sharing." : @"Do Not Disturb active while sharing.",
                          NSMakeRect(left + 10.0, by, inner - 20.0, 38.0), shellFont(11.5, YES, ink));
                by += 44.0;
            }
            NSArray *aApps = [sub objectForKey:@"activeApps"];
            if ([aApps count]) {
                shellText(@"ACTIVE NOW", NSMakeRect(left, by, inner, 16.0), shellFont(10.5, YES, muted));
                by += 20.0;
                for (NSDictionary *a in aApps) {
                    shellText([a objectForKey:@"appName"] ?: @"App", NSMakeRect(left + 6.0, by, inner - 12.0, 26.0), shellFont(12.5, YES, ink));
                    by += 30.0;
                }
                by += 6.0;
            }
            NSArray *rApps = [sub objectForKey:@"recentApps"];
            if ([rApps count]) {
                shellText(@"RECENTLY USED", NSMakeRect(left, by, inner, 16.0), shellFont(10.5, YES, muted));
                by += 20.0;
                for (NSDictionary *a in rApps) {
                    shellText([a objectForKey:@"appName"] ?: @"App", NSMakeRect(left + 6.0, by, inner - 12.0, 28.0), shellFont(12, NO, muted));
                    by += 32.0;
                }
                by += 6.0;
            }
            if (![aApps count] && ![rApps count]) {
                shellText(@"No apps are using your mic, camera, or screen.", NSMakeRect(left, by, inner, 26.0), shellFont(12, NO, muted));
                by += 30.0;
            }
            NSDictionary *mHit = [self hitForId:@"priv:mic"];
            if (mHit) {
                NSRect r = [[mHit objectForKey:@"rect"] rectValue];
                [btnBg setFill]; [[NSBezierPath bezierPathWithRoundedRect:r xRadius:17 yRadius:17] fill];
                connDrawRoundedStroke(r, 17, 1.0, btnRim);
                NSString *lbl = [mHit objectForKey:@"label"];
                NSDictionary *lf = shellFont(12, YES, ink);
                NSSize ls = [lbl sizeWithAttributes:lf];
                [lbl drawAtPoint:NSMakePoint(round(NSMidX(r) - ls.width * 0.5), round(NSMidY(r) - ls.height * 0.5)) withAttributes:lf];
                by += 42.0;
            }
            NSDictionary *stHit = [self hitForId:@"priv:stop"];
            if (stHit) {
                NSRect r = [[stHit objectForKey:@"rect"] rectValue];
                [accentFill setFill]; [[NSBezierPath bezierPathWithRoundedRect:r xRadius:17 yRadius:17] fill];
                NSString *lbl = @"Stop Sharing";
                NSDictionary *lf = shellFont(12, YES, onAccent);
                NSSize ls = [lbl sizeWithAttributes:lf];
                [lbl drawAtPoint:NSMakePoint(round(NSMidX(r) - ls.width * 0.5), round(NSMidY(r) - ls.height * 0.5)) withAttributes:lf];
                by += 40.0;
            }
            NSDictionary *cam = [sub objectForKey:@"webcam"];
            if ([cam isKindOfClass:[NSDictionary class]] && [[cam objectForKey:@"devices"] count]) {
                shellText(@"WEBCAM", NSMakeRect(left, by + 2.0, inner, 16.0), shellFont(10.5, YES, muted));
                by += 24.0;
                NSRect cr = NSMakeRect(left, by, inner, 32.0);
                [btnBg setFill]; [[NSBezierPath bezierPathWithRoundedRect:cr xRadius:10 yRadius:10] fill];
                shellText([cam objectForKey:@"label"] ?: @"Camera", NSMakeRect(left + 10.0, by, inner - 32.0, 32.0), shellFont(12, YES, ink));
                LMDrawIcon(LMIconChevronDown, NSMakeRect(NSMaxX(cr) - 22.0, NSMidY(cr) - 6.0, 12.0, 12.0), muted, NO);
                by += 36.0;
                if (camPickerOpen) {
                    NSString *selCam = [cam objectForKey:@"selected"] ?: @"";
                    for (NSDictionary *d in [cam objectForKey:@"devices"]) {
                        BOOL chosen = [[d objectForKey:@"id"] isEqual:selCam];
                        NSRect dr = NSMakeRect(left + 8.0, by, inner - 16.0, 32.0);
                        if (chosen) { [accentSoft setFill]; [[NSBezierPath bezierPathWithRoundedRect:dr xRadius:8 yRadius:8] fill]; }
                        shellText([d objectForKey:@"label"] ?: @"", NSMakeRect(NSMinX(dr) + 22.0, NSMinY(dr), NSWidth(dr) - 28.0, 32.0), shellFont(12, chosen, chosen ? accentText : ink));
                        by += 34.0;
                    }
                }
            }
        } else if ([view isEqual:@"keyboard"]) {
            shellText(@"INPUT LAYOUT", NSMakeRect(left, by, inner, 16.0), shellFont(10.5, YES, muted));
            shellText([sub objectForKey:@"layouts"] ?: @"System default", NSMakeRect(left, by + 18.0, inner, 22.0), shellFont(13.5, YES, ink));
            by += 48.0;
            BOOL dicOn = number(sub, @"dictationEnabled") && [[sub objectForKey:@"dictationState"] isEqual:@"listening"];
            shellText(@"Voice Dictation", NSMakeRect(left, by + 4.0, inner - 52.0, 18.0), shellFont(12.5, YES, ink));
            NSString *combos=[sub objectForKey:@"dictationShortcut"];
            NSString *ready=[combos length] ? [@"Ready · " stringByAppendingString:combos] : @"Ready";
            shellText(number(sub, @"dictationEnabled") ? (dicOn ? @"Listening" : ready) : @"Off · Turn on in Settings",
                      NSMakeRect(left, by + 22.0, inner - 52.0, 16.0), shellFont(11, NO, muted));
            connDrawSwitch(NSMakeRect(left + inner - 38.0, by + 11.0, 38.0, 20.0), dicOn ? 1.0 : 0.0, YES, [focusId isEqual:@"kb:dictation"], &pal, vAlpha);
            by += 48.0;
            if (number(sub, @"oskAvailable")) {
                BOOL oskOn = number(sub, @"oskVisible") != 0;
                NSString *opens = [sub objectForKey:@"oskOpens"];
                shellText(@"Show On-Screen Keyboard", NSMakeRect(left, by + 4.0, inner - 52.0, 18.0), shellFont(12.5, YES, ink));
                shellText(oskOn || ![opens isKindOfClass:[NSString class]] || ![opens length] ? (oskOn ? @"Shown" : @"Hidden") : opens,
                          NSMakeRect(left, by + 22.0, inner - 52.0, 16.0), shellFont(11, NO, muted));
                connDrawSwitch(NSMakeRect(left + inner - 38.0, by + 11.0, 38.0, 20.0), oskOn ? 1.0 : 0.0, YES, [focusId isEqual:@"kb:osk"], &pal, vAlpha);
                by += 44.0;
                BOOL modsOn = number(sub, @"oskModifiers") != 0;
                shellText(@"Extra keys", NSMakeRect(left, by + 4.0, inner - 52.0, 18.0), shellFont(12.5, YES, ink));
                shellText(@"Super, Ctrl, Alt, Esc, and arrows",
                          NSMakeRect(left, by + 22.0, inner - 52.0, 16.0), shellFont(11, NO, muted));
                connDrawSwitch(NSMakeRect(left + inner - 38.0, by + 11.0, 38.0, 20.0), modsOn ? 1.0 : 0.0, YES, [focusId isEqual:@"kb:mods"], &pal, vAlpha);
                by += 44.0;
                BOOL fltOn = number(sub, @"oskFloating") != 0;
                shellText(@"Floating keyboard", NSMakeRect(left, by + 4.0, inner - 52.0, 18.0), shellFont(12.5, YES, ink));
                shellText(fltOn ? @"Compact movable window" : @"Docked at bottom edge",
                          NSMakeRect(left, by + 22.0, inner - 52.0, 16.0), shellFont(11, NO, muted));
                connDrawSwitch(NSMakeRect(left + inner - 38.0, by + 11.0, 38.0, 20.0), fltOn ? 1.0 : 0.0, YES, [focusId isEqual:@"kb:float"], &pal, vAlpha);
            }
        } else if ([view isEqual:@"session"]) {
            NSArray *sIds = [NSArray arrayWithObjects:@"sess:lock", @"sess:suspend", @"sess:logout", @"sess:restart", @"sess:shutdown", @"sess:power", nil];
            for (NSString *sid in sIds) {
                NSDictionary *h = [self hitForId:sid];
                if (!h) continue;
                NSRect r = [[h objectForKey:@"rect"] rectValue];
                BOOL dis = number(h, @"disabled");
                NSBezierPath *rp = [NSBezierPath bezierPathWithRoundedRect:r xRadius:12 yRadius:12];
                [btnBg setFill]; [rp fill];
                if (!dis && [hoverId isEqual:sid]) { [hoverWash setFill]; [rp fill]; }
                [btnRim setStroke]; [rp setLineWidth:1.0]; [rp stroke];
                NSColor *fg = dis ? [ink colorWithAlphaComponent:0.42 * vAlpha] : ink;
                if ([sid isEqual:@"sess:lock"]) LMDrawIcon(LMIconLock, NSMakeRect(NSMinX(r) + 12.0, NSMidY(r) - 7.5, 15.0, 15.0), fg, NO);
                else if ([sid isEqual:@"sess:power"]) qsDrawGearIcon(NSMinX(r) + 19.5, NSMidY(r), 15.0, fg);
                else qsDrawPowerIcon(NSMinX(r) + 19.5, NSMidY(r), 14.5, fg);
                shellText([h objectForKey:@"label"], NSMakeRect(NSMinX(r) + 38.0, NSMinY(r), NSWidth(r) - 48.0, NSHeight(r)), shellFont(12.5, YES, fg));
                if ([focusId isEqual:sid]) [self drawFocusRing:r radius:12 pal:&pal alpha:vAlpha];
            }
        }
    }

    // Subtle scroll indicator when scrollable
    if (maxScrollY > 0.5) {
        CGFloat trackH = NSHeight(contentClip);
        CGFloat thumbH = MAX(24.0, trackH * (trackH / (trackH + maxScrollY)));
        CGFloat thumbY = NSMinY(contentClip) + (trackH - thumbH) * (scrollY / maxScrollY);
        [[ink colorWithAlphaComponent:0.24 * vAlpha] setFill];
        [[NSBezierPath bezierPathWithRoundedRect:NSMakeRect(left + inner + 4.5, thumbY, 3.0, thumbH)
                                         xRadius:1.5 yRadius:1.5] fill];
    }
    [NSGraphicsContext restoreGraphicsState];

    // ---------------- Footer Settings button ----------------
    NSDictionary *foot = [self hitForId:@"btn:subFooter"];
    if (foot) {
        NSRect r = [[foot objectForKey:@"rect"] rectValue];
        [[LMRawColor(pal.border) colorWithAlphaComponent:0.65 * vAlpha] setFill];
        NSRectFill(NSMakeRect(NSMinX(r), NSMinY(r) - 6.0, NSWidth(r), 1.0));
        NSBezierPath *fp = [NSBezierPath bezierPathWithRoundedRect:r xRadius:17 yRadius:17];
        [btnBg setFill]; [fp fill];
        if ([hoverId isEqual:@"btn:subFooter"]) { [hoverWash setFill]; [fp fill]; }
        [btnRim setStroke]; [fp setLineWidth:1.0]; [fp stroke];
        NSString *lbl = [foot objectForKey:@"label"];
        NSDictionary *ff = shellFont(12.5, YES, ink);
        NSSize fs = [lbl sizeWithAttributes:ff];
        [lbl drawAtPoint:NSMakePoint(round(NSMidX(r) - fs.width * 0.5), round(NSMidY(r) - fs.height * 0.5)) withAttributes:ff];
        if ([focusId isEqual:@"btn:subFooter"]) [self drawFocusRing:r radius:17 pal:&pal alpha:vAlpha];
    }
}
@end

// Kept detached, so the preview has no actionable accessibility nodes or
// responder chain. Its controls are drawn at rest while the finger moves.
static id<PanelPullContent> quickPullCard(NSDictionary *message, NSRect *frame) {
    QuickSettingsCard *view = [[[QuickSettingsCard alloc] initWithQuickSettingsOwner:nil] autorelease];
    [view setFrameSize:NSMakeSize(number(message, @"screenWidth"), number(message, @"screenHeight"))];
    [view update:message];
    *frame = [view cardFrame];
    return view;
}
