// SPDX-License-Identifier: LGPL-2.1-or-later
#import <LumenStep/LumenExpression.inc>
#import <LumenStep/LumenDocument.inc>
#import <LumenStep/LumenBeside.inc>
#import <LumenStep/LumenBar.inc>
#import <LumenStep/LumenFloating.inc>
#import <LumenStep/LumenCheckpoint.inc>
#import <LumenStep/LumenClipboard.h>
#import <LumenStep/LumenForm.inc>
#import <LumenStep/LumenReader.inc>
#import <LumenStep/LumenNavigation.h>
#import <LumenStep/LumenUtility.inc>
#import <LumenStep/LumenTransition.inc>
#import <LumenStep/LumenIcons.h>
#import <LumenStep/LumenAccessibleCollection.h>
#include <assert.h>

@interface LMRTLProbeView : NSView { @public BOOL atRoot; }
@end
@implementation LMRTLProbeView
- (NSUserInterfaceLayoutDirection)userInterfaceLayoutDirection {
    return NSUserInterfaceLayoutDirectionRightToLeft;
}
- (NSString *)lumenNavigationTitle:(NSInteger)direction at:(NSPoint)point {
    return direction == LMNavigateBack && !atRoot ? @"Collection" : nil;
}
- (void)lumenNavigate:(NSInteger)direction at:(NSPoint)point {
    assert(direction == LMNavigateBack);
    atRoot = YES;
}
@end

static void icons(void) {
    NSRect square = NSMakeRect(12, 7, LMSizeIcon, LMSizeIcon);
    for (LMIcon icon = LMIconBack; icon <= LMIconArrowForward; icon++) {
        NSBezierPath *path = LMIconPath(icon, square, NO);
        assert([path elementCount] && NSContainsRect(square, NSInsetRect([path bounds],
            -LMStrokeIcon/2, -LMStrokeIcon/2)));
        assert([path lineWidth] == LMStrokeIcon);
        assert([path lineCapStyle] == NSRoundLineCapStyle);
        assert([path lineJoinStyle] == NSRoundLineJoinStyle);
    }
    NSPoint left[3], right[3];
    for (NSUInteger i=0; i<3; i++) {
        [LMIconPath(LMIconBack, square, YES) elementAtIndex:i associatedPoints:left];
        [LMIconPath(LMIconForward, square, NO) elementAtIndex:i associatedPoints:right];
        assert(NSEqualPoints(left[0],right[0]));
    }
    assert(NSEqualRects([LMIconPath(LMIconAudio, square, YES) bounds],
                        [LMIconPath(LMIconAudio, square, NO) bounds]));
    NSBezierPath *large = LMIconPath(LMIconFolder, NSMakeRect(5,10,60,40), NO);
    assert([large lineWidth] == 2*LMStrokeIcon && NSMidX([large bounds]) == 35);
    assert([LMIconPath(LMIconFolder, NSZeroRect, NO) isEmpty]);
}

// Use the backend's event contract on the test display. Deliberately give
// AppKit's legacy deltas and the wheel companion unrelated values.
@interface LegacyScroll : NSEvent @end
@implementation LegacyScroll
- (BOOL)lumenIsMouseWheel { return YES; }
@end
@interface TestScroll : NSEvent {
@public
    double x, y;
    BOOL wheel, momentum;
}
@end
@implementation TestScroll
- (BOOL)lumenIsMouseWheel { return wheel; }
- (BOOL)lumenIsMomentum { return momentum; }
- (NSUInteger)lumenScrollSource { return wheel ? 1 : 2; }
- (double)lumenDetentsX { return x; }
- (double)lumenDetentsY { return y; }
- (double)lumenSurfaceDeltaX { return wheel ? 15 : x; }
- (double)lumenSurfaceDeltaY { return wheel ? 15 : y; }
@end

static TestScroll *scrollEvent(NSView *pane, BOOL wheel, double x, double y, NSUInteger flags) {
    NSPoint point = NSMakePoint(NSMidX([pane bounds]), NSMidY([pane bounds]));
    TestScroll *event = (TestScroll *)[TestScroll mouseEventWithType:NSScrollWheel
        location:[pane convertPoint:point toView:nil] modifierFlags:flags timestamp:1
        windowNumber:[[pane window] windowNumber] context:nil eventNumber:1 clickCount:1
        pressure:1 buttonNumber:0 deltaX:0 deltaY:-1 deltaZ:0];
    event->wheel = wheel;
    event->x = x; event->y = y;
    assert(fabs(LMZoomSteps(event) - (wheel ? y : y/100.)) < 1e-6);
    return event;
}

static void checkpoints(void) {
    NSString *path = [NSTemporaryDirectory() stringByAppendingPathComponent:
        [[NSProcessInfo processInfo] globallyUniqueString]];
    LMCheckpoint *store = [[LMCheckpoint alloc] initWithPath:path byteLimit:512];
    NSDictionary *last = [NSDictionary dictionaryWithObject:@"finished" forKey:@"draft"];
    for (int i = 0; i < 30; i++)
        [store enqueue:[NSDictionary dictionaryWithObject:[NSNumber numberWithInt:i] forKey:@"draft"]];
    assert([store flush:last]);
    assert([[store restore] isEqual:last]);
    NSData *data = [NSData dataWithContentsOfFile:path];
    id value = [NSPropertyListSerialization propertyListWithData:data options:0 format:NULL error:NULL];
    assert([last isEqual:value]);
    NSString *large = [@"x" stringByPaddingToLength:600 withString:@"y" startingAtIndex:0];
    [store enqueue:[NSDictionary dictionaryWithObject:large forKey:@"draft"]];
    NSDate *limit = [NSDate dateWithTimeIntervalSinceNow:2];
    while (![store failed] && [limit timeIntervalSinceNow] > 0)
        [[NSRunLoop currentRunLoop] runUntilDate:[NSDate dateWithTimeIntervalSinceNow:.01]];
    assert([store failed] && [[NSData dataWithContentsOfFile:path] isEqual:data]);
    assert([[store restore] isEqual:last]);
    [store enqueue:last];
    while ([store failed] && [limit timeIntervalSinceNow] > 0)
        [[NSRunLoop currentRunLoop] runUntilDate:[NSDate dateWithTimeIntervalSinceNow:.01]];
    assert(![store failed]);
    assert([store clear] && ![store restore]);
    [store release];
    [[NSFileManager defaultManager] removeItemAtPath:path error:NULL];
}

@interface CustomCoastView : NSView {
@public
    CGFloat scrolledY, zoom;
    NSPoint anchor;
    BOOL allowCoast;
}
@end
@implementation CustomCoastView
- (CGFloat)lumenZoomScale { return zoom; }
- (void)lumenSetZoom:(CGFloat)scale at:(NSPoint)point phase:(NSInteger)phase {
    assert(phase == LMZoomStep);
    zoom = scale;
    anchor = point;
}
- (BOOL)isFlipped { return YES; }
- (BOOL)lumenCanScrollMomentumAtPoint:(NSPoint)windowPoint {
    (void)windowPoint;
    return allowCoast;
}
- (void)scrollWheel:(NSEvent *)event {
    NSPoint d = LMScrollEventDelta(event, 1.0, [self bounds].size);
    scrolledY -= d.y;
    if ([event respondsToSelector:@selector(lumenScrollSource)] &&
        ![event lumenIsMomentum] && [event lumenScrollSource] == 2 && allowCoast)
        [[self window] lumenTrackScrollView:self at:[event locationInWindow]];
}
@end

static void scrolling(void) {
    // Closed-form Android/Chromium spline and flywheel invariants.
    double d1000 = LMScrollFlingDistance(1000.0);
    double d2000 = LMScrollFlingDistance(2000.0);
    double t2000 = LMScrollFlingDuration(2000.0);
    assert(fabs(d1000 - 283.037053) < 1e-3 && fabs(d2000 - 943.000501) < 1e-3);
    assert(d2000 / d1000 > 3.3 && d2000 / d1000 < 3.4);
    assert(LMScrollFlingDistance(50.0) == 0.0 && LMScrollFlingDuration(50.0) == 0.0);
    double prevS = 0.0, s = 0.0, v = 0.0;
    LMScrollFlingEvaluate(-d2000, t2000, 0, NULL, &v);
    assert(fabs(v + 2000.0) < 1e-6);
    LMScrollFlingEvaluate(d2000, t2000, 0, NULL, &v);
    assert(fabs(v - 2000.0) < 1e-6);
    double previousSpeed = v;
    for (int i = 1; i <= 20; i++) {
        int running = LMScrollFlingEvaluate(d2000, t2000, t2000 * i / 20.0, &s, &v);
        assert(s > prevS && (i < 20 ? running == 1 && v > 0.0 : running == 0 && v == 0.0));
        assert(v < previousSpeed);
        previousSpeed = v;
        prevS = s;
    }
    assert(fabs(prevS - d2000) < 1e-9);
    assert(LMScrollFlingBoost(2000.0, 1200.0) == 3200.0);
    assert(LMScrollFlingBoost(8000.0, 8000.0) == LMScrollBoostMax);
    assert(LMScrollFlingBoost(-1500.0, 1200.0) == -1500.0);
    assert(LMScrollFlingBoost(1500.0, 100.0) == 1500.0);

    NSRect bounds = NSMakeRect(0,0,320,300);
    LMUtilityWindow *owner = [[LMUtilityWindow alloc] initWithContentRect:bounds
        styleMask:NSTitledWindowMask backing:NSBackingStoreBuffered defer:NO];
    [owner setReleasedWhenClosed:NO];
    [owner setContentMinSize:NSMakeSize(160,160)];
    [owner restoreUtilityGeometry:[NSDictionary dictionaryWithObjectsAndKeys:
        [NSNumber numberWithInt:42], @"width", [NSNumber numberWithInt:240], @"height", nil]];
    NSDictionary *geometry = [owner utilityGeometry];
    assert([[geometry objectForKey:@"width"] intValue] == 160 && [[geometry objectForKey:@"height"] intValue] == 240);
    [owner restoreUtilityGeometry:(id)@"invalid"];
    assert([[owner utilityGeometry] isEqual:geometry]);
    [owner setContentSize:bounds.size];
    LMScrollView *pane = [[[LMScrollView alloc] initWithFrame:bounds] autorelease];
    [owner setContentView:pane];
    [pane setHasVerticalScroller:YES];
    [pane setHasHorizontalScroller:YES];
    NSRect large = NSMakeRect(0,0,1500,2400);
    [pane setDocumentView:[[[LMFormPage alloc] initWithFrame:large] autorelease]];
    [owner makeKeyAndOrderFront:nil];
    NSClipView *clip = [pane contentView];
    NSResponder *focus = [owner firstResponder];
    assert(![owner lumenAcceptsScrollMomentum]);
    for (int i=0; i<4; i++) [owner sendEvent:scrollEvent(pane, YES, 0, -.25, 0)];
    assert(NSMinY([clip bounds]) == 72 && ![owner lumenAcceptsScrollMomentum]);
    [owner sendEvent:scrollEvent(pane, YES, 0, -4, 0)];
    assert(NSMinY([clip bounds]) == 360);
    [owner sendEvent:scrollEvent(pane, YES, 0, -1, NSShiftKeyMask)];
    assert(NSMinX([clip bounds]) == 72 && NSMinY([clip bounds]) == 360);
    [pane setScrollTextScale:2];
    [owner sendEvent:scrollEvent(pane, YES, 0, 1, 0)];
    assert(NSMinY([clip bounds]) == 216);
    for (int i=0; i<8; i++) [owner sendEvent:scrollEvent(pane, NO, -.125, -.25, 0)];
    assert(NSMinX([clip bounds]) == 73 && NSMinY([clip bounds]) == 218);
    assert([owner lumenAcceptsScrollMomentum]);
    TestScroll *coast = scrollEvent(pane, NO, 0, -10, 0);
    coast->momentum = YES;
    [owner sendEvent:coast];
    assert(NSMinY([clip bounds]) == 228 && [owner firstResponder] == focus);

    NSView *cover = [[[NSView alloc] initWithFrame:[pane bounds]] autorelease];
    [pane addSubview:cover];
    assert(![owner lumenAcceptsScrollMomentum]);
    [cover removeFromSuperview];
    NSScrollView *foreign = [[[NSScrollView alloc] initWithFrame:[clip bounds]] autorelease];
    [[pane documentView] addSubview:foreign];
    assert(![owner lumenAcceptsScrollMomentum]);
    [owner sendEvent:coast];
    [foreign removeFromSuperview];
    assert(NSMinY([clip bounds]) == 228 && ![owner lumenAcceptsScrollMomentum]);
    [owner sendEvent:scrollEvent(pane, NO, 0, -2, 0)];
    assert([owner lumenAcceptsScrollMomentum]);
    [pane setDocumentView:[[[LMFormPage alloc] initWithFrame:large] autorelease]];
    [owner sendEvent:coast];
    assert(![owner lumenAcceptsScrollMomentum] && NSMinY([clip bounds]) == 0);
    [owner setContentSize:NSMakeSize(320,96)];
    [owner sendEvent:scrollEvent(pane, YES, 0, -1, 0)];
    assert(fabs(NSMinY([clip bounds]) - NSHeight([clip bounds]) * .75) < 1);
    [owner sendEvent:scrollEvent(pane, NO, 0, 500, 0)];
    [owner sendEvent:scrollEvent(pane, NO, 0, -1, 0)];
    assert(NSMinY([clip bounds]) == 1);
    [[NSUserDefaults standardUserDefaults] setBool:YES forKey:@"LumenReducedMotion"];
    [owner sendEvent:coast];
    [owner sendEvent:scrollEvent(pane, NO, 0, -5, 0)];
    assert(![owner lumenAcceptsScrollMomentum] && NSMinY([clip bounds]) == 6);
    [[NSUserDefaults standardUserDefaults] removeObjectForKey:@"LumenReducedMotion"];
    for (Class backend in [NSArray arrayWithObjects:[NSEvent class], [LegacyScroll class], nil]) {
        CGFloat origin = NSMinY([clip bounds]);
        [owner sendEvent:[backend mouseEventWithType:NSScrollWheel location:NSMakePoint(80,40)
            modifierFlags:0 timestamp:1 windowNumber:[owner windowNumber] context:nil eventNumber:1
            clickCount:1 pressure:1 buttonNumber:0 deltaX:0 deltaY:-1 deltaZ:0]];
        assert(![owner lumenAcceptsScrollMomentum] && NSMinY([clip bounds]) > origin);
    }
    [owner close];
    [owner release];

    // Universal NSWindow + plain NSScrollView + custom scrollable view routing via Lumen.theme.
    NSWindow *plainWin = [[NSWindow alloc] initWithContentRect:bounds
        styleMask:NSTitledWindowMask backing:NSBackingStoreBuffered defer:NO];
    [plainWin setReleasedWhenClosed:NO];
    NSScrollView *plainScroll = [[[NSScrollView alloc] initWithFrame:bounds] autorelease];
    [plainScroll setHasVerticalScroller:YES];
    [plainScroll setDocumentView:[[[LMFormPage alloc] initWithFrame:large] autorelease]];
    [plainWin setContentView:plainScroll];
    [plainWin orderFront:nil];  // Unfocused / inactive window still scrolls & coasts under pointer!
    NSClipView *plainClip = [plainScroll contentView];
    assert(![(id)plainWin lumenAcceptsScrollMomentum]);
    [NSApp sendEvent:scrollEvent(plainScroll, YES, 0, -1, 0)];
    assert(NSMinY([plainClip bounds]) == 72 && ![(id)plainWin lumenAcceptsScrollMomentum]);
    [NSApp sendEvent:scrollEvent(plainScroll, NO, 0, -15, 0)];
    assert(NSMinY([plainClip bounds]) == 87 && [(id)plainWin lumenAcceptsScrollMomentum]);
    TestScroll *plainCoast = scrollEvent(plainScroll, NO, 0, -25, 0);
    plainCoast->momentum = YES;
    [NSApp sendEvent:plainCoast];
    assert(NSMinY([plainClip bounds]) == 112);
    // Replacing documentView invalidates active momentum on plain NSScrollView too.
    [plainScroll setDocumentView:[[[LMFormPage alloc] initWithFrame:large] autorelease]];
    assert(![(id)plainWin lumenAcceptsScrollMomentum]);
    [NSApp sendEvent:plainCoast];
    assert(NSMinY([plainClip bounds]) == 0);

    // Custom non-NSScrollView scrollable canvas in a plain NSWindow.
    CustomCoastView *canvas = [[[CustomCoastView alloc] initWithFrame:bounds] autorelease];
    canvas->allowCoast = YES;
    [plainWin setContentView:canvas];
    [NSApp sendEvent:scrollEvent(canvas, NO, 0, -12, 0)];
    assert(canvas->scrolledY == 12 && [(id)plainWin lumenAcceptsScrollMomentum]);
    TestScroll *canvasCoast = scrollEvent(canvas, NO, 0, -30, 0);
    canvasCoast->momentum = YES;
    [NSApp sendEvent:canvasCoast];
    assert(canvas->scrolledY == 42);
    canvas->allowCoast = NO;
    assert(![(id)plainWin lumenAcceptsScrollMomentum]);
    [NSApp sendEvent:canvasCoast];
    assert(canvas->scrolledY == 42);
    // The theme reaches the deepest opted-in ancestor exactly once, even
    // when a child draws the content. Nothing scrolls or changes focus.
    canvas->zoom = 1;
    NSView *child = [[[NSView alloc] initWithFrame:NSMakeRect(32,50,80,60)] autorelease];
    [canvas addSubview:child];
    NSResponder *before = [plainWin firstResponder];
    for (int i = 0; i < 4; i++)
        [NSApp sendEvent:scrollEvent(child, YES, 0, .25, NSCommandKeyMask)];
    assert(fabs(canvas->zoom - 1.1) < 1e-6 && canvas->scrolledY == 42);
    assert(NSEqualPoints(canvas->anchor, NSMakePoint(72,80)) && [plainWin firstResponder] == before);
    [NSApp sendEvent:scrollEvent(child, NO, 0, -100, NSControlKeyMask)];
    assert(fabs(canvas->zoom - 1) < 1e-6 && canvas->scrolledY == 42);
    assert(!LMRouteZoomWheel(plainWin,scrollEvent(child, YES, 0, 1, 0)));
    canvas->zoom = 0;
    assert(!LMRouteZoomWheel(plainWin,scrollEvent(child, YES, 0, 1, NSCommandKeyMask)));
    assert(LMZoomTextScale(.1) == .5 && LMZoomTextScale(12) == 4 && LMZoomTextScale(NAN) == 1);
    assert([LMZoomLabel(1.4641) isEqual:@"146%"]);
    struct { NSString *key; NSUInteger flags; NSInteger action; } shortcuts[] = {
        {@"+", NSControlKeyMask | NSShiftKeyMask, 1}, {@"=", NSCommandKeyMask, 1},
        {@"-", NSControlKeyMask, -1}, {@"0", NSControlKeyMask, 0}, {@"9", NSControlKeyMask, 9},
        {@"+", 0, LMZoomNoKey}, {@"0", NSControlKeyMask | NSAlternateKeyMask, LMZoomNoKey},
        {@"-", NSControlKeyMask | NSShiftKeyMask, LMZoomNoKey}
    };
    for (NSUInteger i = 0; i < sizeof shortcuts / sizeof *shortcuts; i++) {
        NSEvent *key = [NSEvent keyEventWithType:NSKeyDown location:NSZeroPoint modifierFlags:shortcuts[i].flags
            timestamp:0 windowNumber:[plainWin windowNumber] context:nil characters:shortcuts[i].key
            charactersIgnoringModifiers:shortcuts[i].key isARepeat:NO keyCode:0];
        assert(LMZoomKey(key) == shortcuts[i].action);
    }
    [plainWin close];
    [plainWin release];
}

static LMLayout columns(CGFloat width, LMColumnOptions options) {
    return LMColumns(NSMakeRect(10, 20, width, 400), options);
}

static void layouts(void) {
    NSRect bounds = NSMakeRect(10,20,320,400), item = NSMakeRect(23,40,80,30);
    NSRect mirrored = LMLogicalRect(bounds,item,YES);
    assert(NSMinX(mirrored) == 237 && NSEqualRects(LMLogicalRect(bounds,mirrored,YES),item)
              && NSEqualRects(LMLogicalRect(bounds,item,NO),item));

    LMColumnOptions mail = {.hasNavigation=YES, .hasList=YES, .page=LMDetail};
    LMLayout l = columns(944, mail);
    assert(NSWidth(l.navigation) == 224 && NSWidth(l.list) == 320 && NSWidth(l.detail) == 400);
    l = columns(930, mail);
    assert(NSWidth(l.navigation) == 210 && NSWidth(l.list) == 320);
    l = columns(872, mail);
    assert(NSWidth(l.navigation) == 192 && NSWidth(l.list) == 280);
    assert(NSIsEmptyRect(columns(871, mail).navigation));
    assert(NSWidth(columns(680, mail).list) == 280);
    assert(NSWidth(columns(679, mail).detail) == 679);
    mail.page = LMList;
    assert(NSWidth(columns(320, mail).list) == 320);
    mail.page = LMNavigation;
    assert(NSWidth(columns(320, mail).navigation) == 320);
    mail.navigationWidth = 999; mail.listWidth = 1;
    l = columns(1200, mail);
    assert(NSWidth(l.navigation) == 320 && NSWidth(l.list) == 280);
    mail.listMin = 500;
    assert(NSIsEmptyRect(columns(1091, mail).navigation));
    assert(NSWidth(columns(1092, mail).list) == 500);

    LMColumnOptions files = {.hasNavigation=YES, .page=LMDetail};
    assert(NSWidth(columns(592, files).navigation) == 192);
    assert(NSWidth(columns(591, files).detail) == 591);
    LMColumnOptions book = {.hasNavigation=YES,.hasList=YES,.page=LMDetail};
    NSRect wide=NSMakeRect(10,20,1260,800), tall=NSMakeRect(10,20,900,1440);
    LMPanePreferences prefs={.navigationWidth=245,.listWidth=375};
    assert(NSEqualRects(LMAdaptiveColumns(tall,book,prefs,YES).detail,tall));
    assert(NSWidth(LMAdaptiveColumns(tall,book,prefs,NO).navigation)==192);
    book.page=LMList;
    assert(NSEqualRects(LMAdaptiveColumns(tall,book,prefs,YES).list,tall));
    assert(NSWidth(LMAdaptiveColumns(wide,book,prefs,YES).navigation)==245);
    prefs=LMResizePane(prefs,LMNavigation,245,-180,192,320);
    assert(prefs.navigationHidden && prefs.navigationWidth==245);
    assert(NSWidth(LMAdaptiveColumns(wide,book,prefs,YES).list)==375);
    assert(NSEqualRects(LMAdaptiveColumns(wide,files,prefs,NO).detail,wide));
    prefs=LMResizePane(prefs,LMNavigation,0,60,192,320);
    assert(!prefs.navigationHidden && prefs.navigationWidth==245);
    prefs=LMResizePane(prefs,LMList,375,-300,280,480);
    assert(NSEqualRects(LMAdaptiveColumns(wide,book,prefs,YES).detail,wide));
    assert(NSEqualRects(LMAdaptiveColumns(tall,book,prefs,YES).list,tall));
    prefs=LMResizePane(prefs,LMList,0,380,280,480);
    book.rtl=YES;
    l=LMAdaptiveColumns(wide,book,prefs,YES);
    assert(NSWidth(l.list)==380 && NSMinX(l.detail)==NSMinX(wide));
    LMColumnOptions doc = {.inspector=YES, .page=LMDetail};
    assert(columns(559, doc).inspectorMode == LMInspectorPage);
    assert(NSIsEmptyRect(columns(559, doc).detail));
    assert(columns(560, doc).inspectorMode == LMInspectorOverlay);
    assert(NSWidth(columns(679, doc).detail) == 679);
    assert(columns(680, doc).inspectorMode == LMInspectorDocked);
    assert(NSWidth(columns(680, doc).detail) == 400);
    mail.inspector = YES;
    for (int w=320; w<=1700; w++) {
        mail.rtl = NO;
        l = columns(w, mail);
        mail.rtl = YES;
        LMLayout r = columns(w, mail);
        assert(NSWidth(l.navigation) + NSWidth(l.list) + NSWidth(l.detail) +
            (l.inspectorMode == LMInspectorOverlay ? 0 : NSWidth(l.inspector)) == w);
        NSRect left[] = {l.navigation, l.list, l.detail, l.inspector};
        NSRect right[] = {r.navigation, r.list, r.detail, r.inspector};
        for (int i=0; i<4; i++) {
            assert(NSWidth(left[i]) == NSWidth(right[i]));
            if (NSIsEmptyRect(left[i])) continue;
            assert(NSMinX(left[i]) + NSMaxX(right[i]) == w+20);
            assert(NSMinX(left[i]) >= 10 && NSMaxX(left[i]) <= 10+w);
        }
    }
}

@interface Contact : NSObject <LMFormDelegate> {
@public
    NSInteger submissions, cancellations;
}
@end
@implementation Contact
- (void)reviewEnded:(LMReview *)review { if (![review confirmed]) cancellations++; }
- (BOOL)form:(LMForm *)form acceptsValue:(NSString *)value forKey:(NSString *)key {
    return ![key isEqual:@"email"] || [value containsString:@"@"];
}
- (void)submitForm:(LMForm *)form {
    submissions++;
    [form submit:nil]; // reentrant callback must not submit twice
}
@end

static NSInteger liveForms;
@interface TestForm : LMForm
@end
@implementation TestForm
- (void)dealloc { liveForms--; [super dealloc]; }
@end

static void forms(void) {
    Contact *contact = [Contact new];
    NSRect bounds = NSMakeRect(0,0,320,320);
    NSWindow *owner = [[NSWindow alloc] initWithContentRect:bounds
        styleMask:NSTitledWindowMask backing:NSBackingStoreBuffered defer:NO];
    LMForm *form = [[LMForm alloc] initWithFrame:bounds title:@"New contact"
        action:@"Add" resultExample:@"Contact added" delegate:contact];
    [owner setContentView:form];
    NSTextField *name = [form addField:@"name" label:@"Name" required:YES value:@"  "
        help:@"Full name" remedy:@"Enter a first or last name."];
    NSTextField *email = [form addField:@"email" label:@"Email address" required:NO value:@"bad"
        help:@"Optional" remedy:@"Include the @ sign between the name and domain."];
    assert([name nextKeyView] == email && [[email nextKeyView] nextKeyView] == name);
    assert([[(LMFormInput *)name accessibilityLabel] isEqual:@"Name (required)"]);
    assert([(LMFormInput *)name accessibilityTitleUIElement]);
    assert(![form hasHorizontalScroller]);
    [form setTextScale:2 touch:YES];
    assert(NSHeight([name frame]) >= 44 && [form hasVerticalScroller]);
    [form scrollWheel:scrollEvent(form, YES, 0, -.25, 0)];
    assert(NSMinY([[form contentView] bounds]) == 36);
    NSRect original = [email frame], button = [[email nextKeyView] frame];
    [form submit:nil];
    assert(!contact->submissions && [name currentEditor]);
    assert([[(LMFormInput *)email accessibilityHelp] containsString:@"@"]);
    assert(NSEqualRects(button, [[email nextKeyView] frame]));
    [owner makeFirstResponder:nil];
    [name setStringValue:@"Mae"];
    [form submit:nil];
    assert(!contact->submissions && [email currentEditor]);
    assert(NSEqualRects(original, [email frame]));
    [owner makeFirstResponder:nil];
    [email setStringValue:@""];
    [form submit:nil];
    assert(contact->submissions == 1);
    assert([[(LMFormInput *)email accessibilityHelp] isEqual:@"Optional"]);
    [form setTextScale:1 touch:NO];
    assert([[form stringForKey:@"name"] isEqual:@"Mae"]);
    [owner setContentSize:NSMakeSize(1200,600)];
    assert(NSWidth([name frame]) == LMLayoutSettingsFormMax);
    assert(NSMidX([name frame]) == 600);
    [owner setContentSize:NSMakeSize(700,600)];
    assert(NSWidth([name frame]) == 700 - 2 * LMLayoutPageInset);
    [owner makeFirstResponder:name];
    LMReview *review = [LMReview presentIn:owner header:0 title:@"Stop importing?"
        explanation:@"Saved contacts stay on disk." confirm:@"Stop" target:contact action:@selector(reviewEnded:)];
    assert(review && ![review confirmed]);
    assert(![LMReview presentIn:owner header:0 title:@"Duplicate" explanation:@"" confirm:@"Stop"
        target:contact action:@selector(reviewEnded:)]);
    [review cancel:nil];
    [review cancel:nil];
    assert(contact->cancellations == 1 && [name currentEditor]);
    NSTextField *secret=[form addSecureField:@"secret" label:@"Password" help:@"" remedy:@"Enter password."];
    assert([[secret cell] isKindOfClass:[NSSecureTextFieldCell class]]);
    assert(![[form stringForKey:@"secret"] length]);
    [secret setStringValue:@"  spaces  "];
    assert([[form stringForKey:@"secret"] isEqual:@"  spaces  "]);
    [form release]; [owner release];

    for (int i=0; i<32; i++) {
        NSAutoreleasePool *pool = [NSAutoreleasePool new];
        TestForm *temporary = [[TestForm alloc] initWithFrame:bounds title:@"Contact"
            action:@"Add" resultExample:@"" delegate:contact];
        liveForms++;
        [temporary addField:@"name" label:@"Name" required:YES value:@"" help:@"" remedy:@"Enter a name."];
        [temporary release];
        [pool drain];
    }
    assert(!liveForms);
    [contact release];
}

static NSEvent *navigationKey(NSWindow *window, unichar key, NSUInteger flags) {
    NSString *chars = [NSString stringWithCharacters:&key length:1];
    return [NSEvent keyEventWithType:NSKeyDown location:NSZeroPoint modifierFlags:flags
        timestamp:0 windowNumber:[window windowNumber] context:nil characters:chars
        charactersIgnoringModifiers:chars isARepeat:NO keyCode:0];
}

static void readers(void) {
    NSRect bounds = NSMakeRect(0,0,872,380);
    NSWindow *owner = [[NSWindow alloc] initWithContentRect:bounds
        styleMask:NSTitledWindowMask backing:NSBackingStoreBuffered defer:NO];
    LMReader *view = [[LMReader alloc] initWithFrame:bounds title:@"Notes"
        readingSample:@"A quiet morning in the garden."];
    [owner setContentView:view];
    [owner makeKeyAndOrderFront:nil];
    NSMutableString *body = [NSMutableString string];
    for (int i=0; i<60; i++)
        [body appendFormat:@"Entry %d. The light on the water changes as the sun climbs over the hill.\n\n", i];
    LMArticle *a = [LMArticle articleWithKey:@"a" title:@"Map" body:@"North"];
    LMArticle *b = [LMArticle articleWithKey:@"b" title:@"Map" body:@"South"];
    LMArticle *c = [LMArticle articleWithKey:@"c" title:@"Lake" body:body];
    [view setArticles:[NSArray arrayWithObjects:a,b,c,nil]];
    assert([view selectKey:@"c"] && ![view selectKey:@"unknown"]);
    NSTableView *list = [view listView];
    NSTextView *text = [view textView];
    NSScrollView *sidebar = [list enclosingScrollView];
    assert([list selectedRow] == 2 && [[text string] isEqual:body]);
    assert([[(LMReaderList *)list accessibilityLabel] isEqual:@"Notes"]);
    assert([[(LMReaderText *)text accessibilityLabel] isEqual:@"Lake"]);
    [view showReader:nil];
    [text setSelectedRange:NSMakeRange(523, 7)];
    assert([sidebar isKindOfClass:[LMScrollView class]]);
    [owner sendEvent:scrollEvent([text enclosingScrollView], YES, 0, -1, 0)];
    assert(NSMinY([text visibleRect]) == 72 && [owner firstResponder] == text);
    [text setTextContainerInset:NSMakeSize(10,18)];
    LMTextAnchor inset = {0};
    [text scrollPoint:NSMakePoint(0, 7)];
    LMTextCapture(text, &inset);
    [text setTextContainerInset:NSMakeSize(10,28)];
    LMTextRestore(text, &inset);
    assert(fabs(NSMinY([text visibleRect])-17) <= 1);
    [text scrollPoint:NSMakePoint(0, 331)];
    LMTextAnchor point = LMTextAnchorAtPoint(text, NSMakePoint(40,431));
    assert(point.character > inset.character && point.offset < -60);
    NSScrollView *pane = [text enclosingScrollView];
    NSRect beforeClip = [pane frame];
    [pane setFrameOrigin:NSMakePoint(NSMaxX([[pane superview] bounds])+1,0)];
    LMTextAnchor clipped = {0};
    LMTextCapture(text,&clipped);
    assert(clipped.character > 0 && clipped.restoredY == point.restoredY);
    [pane setFrame:beforeClip];
    [text setTextContainerInset:NSMakeSize(10,48)];
    LMTextRestore(text, &point);
    assert(fabs(NSMinY([text visibleRect])-351) <= 1);
    [text setTextContainerInset:NSMakeSize(10,28)];
    LMTextRestore(text, &point);
    CGFloat original = NSMinY([text visibleRect]);
    assert(original > 300);
    for (int width=872; width>=320; width-=8) {
        [owner setContentSize:NSMakeSize(width,380)];
        assert([sidebar isHidden] == (width < 680));
        assert([owner firstResponder] == text);
    }
    [[NSNotificationCenter defaultCenter] postNotificationName:LMAppearanceDidChangeNotification object:nil];
    [view setArticles:[NSArray arrayWithObjects:c,b,a,nil]];
    assert([list selectedRow] == 0 && [[view selectedKey] isEqual:@"c"]);
    assert(NSEqualRanges([text selectedRange], NSMakeRange(523, 7)));
    NSMutableArray *visits = [NSMutableArray array];
    for (int i=0; i<70; i++) LMNavigationPush(visits, [NSNumber numberWithInt:i]);
    LMNavigationPush(visits, [NSNumber numberWithInt:69]);
    assert([visits count] == 64 && [LMNavigationPop(visits) intValue] == 69);
    NSPoint center = [view convertPoint:NSMakePoint(152,150) toView:nil];
    // A reserved scroll bar (as in Preview) doesn't mean the page can pan.
    NSScrollView *viewport = [[[NSScrollView alloc] initWithFrame:NSMakeRect(20,30,240,220)] autorelease];
    [viewport setHasHorizontalScroller:YES];
    NSView *paper = [[[NSView alloc] initWithFrame:[viewport bounds]] autorelease];
    [viewport setDocumentView:paper];
    [view addSubview:viewport];
    [paper setFrameSize:[viewport contentSize]];
    assert([owner lumenBeginNavigation:-1 at:center]);
    [owner lumenEndNavigation:NO];
    [paper setFrameSize:NSMakeSize(500,200)];
    assert(![owner lumenBeginNavigation:-1 at:center]);
    [viewport removeFromSuperview];
    assert(![owner lumenNavigationButton:1 at:center]);
    assert([owner lumenBeginNavigation:-1 at:center]);
    [owner lumenUpdateNavigation:1];
    assert([sidebar isHidden]);
    [owner lumenEndNavigation:NO];
    assert([sidebar isHidden]);
    assert([owner lumenBeginNavigation:-1 at:center]);
    [owner lumenUpdateNavigation:1];
    [owner lumenEndNavigation:YES];
    assert([owner firstResponder] == list && ![sidebar isHidden]);
    assert(![owner lumenNavigationButton:-1 at:center]);
    assert([owner lumenNavigationButton:1 at:center]);
    assert([owner firstResponder] == text && [sidebar isHidden]);
    assert(!LMNavigationKey(navigationKey(owner,NSLeftArrowFunctionKey,NSAlternateKeyMask|NSShiftKeyMask)));
    [NSApp sendEvent:navigationKey(owner,NSLeftArrowFunctionKey,NSAlternateKeyMask)];
    assert([owner firstResponder] == list && ![sidebar isHidden]);
    [NSApp sendEvent:navigationKey(owner,NSRightArrowFunctionKey,NSAlternateKeyMask)];
    assert([owner firstResponder] == text && [sidebar isHidden]);
    [view showList:nil];
    assert([owner firstResponder] == list && ![sidebar isHidden]);
    [view showReader:nil];
    [owner setContentSize:bounds.size];
    assert(fabs(NSMinY([text visibleRect]) - original) <= 1);
    assert(NSEqualRanges([text selectedRange], NSMakeRange(523, 7)));
    [owner setContentSize:NSMakeSize(1600,380)];
    NSRect prose = [[text enclosingScrollView] frame];
    assert(NSWidth(prose) == LMReadingWidth(1200, [text font], @"A quiet morning in the garden."));
    assert(fabs(NSMidX(prose) - (1600 + LMLayoutListInitial)/2) < 1);
    [owner setContentSize:NSMakeSize(320,380)];
    // A reused view may still offer the same Back title after switching items.
    assert([owner lumenBeginNavigation:-1 at:center]);
    [owner lumenUpdateNavigation:1];
    assert([view selectKey:@"b"]);
    [owner lumenEndNavigation:YES];
    assert([sidebar isHidden] && [[view selectedKey] isEqual:@"b"]);
    assert([view selectKey:@"c"]);
    [owner setContentSize:bounds.size];
    [view setTextScale:2 rightToLeft:YES];
    assert(NSMinX([sidebar frame]) > NSMinX([[text enclosingScrollView] frame]));
    assert([[view selectedKey] isEqual:@"c"] && [list rowHeight] >= LMSizeTouchTarget);
    [view setArticles:[NSArray arrayWithObjects:b,a,nil]];
    assert([[view selectedKey] isEqual:@"b"] && [[text string] isEqual:@"South"]);
    NSMutableArray *many = [NSMutableArray array];
    for (int i=0; i<50; i++) [many addObject:[LMArticle articleWithKey:[NSString stringWithFormat:@"%d", i] title:@"Lake" body:body]];
    [view setArticles:many];
    [list scrollPoint:NSZeroPoint];
    [owner sendEvent:scrollEvent(sidebar, YES, 0, -1, 0)];
    assert(NSMinY([[sidebar contentView] bounds]) == 144 && [owner firstResponder] == text);
    [view setArticles:[NSArray array]];
    assert(![view selectedKey] && ![[text string] isEqual:body]);
    [view showReader:nil];
    assert([owner firstResponder] == list);
    [owner orderOut:nil];
    [view release]; [owner release];
}

@interface Worker : NSObject {
@public
    NSInteger stops, returns;
}
@end
@implementation Worker
- (void)cancel:(id)sender { stops++; }
- (void)reopen:(id)sender { returns++; }
@end

static void lifetime(void) {
    LMLifetime *session = [LMLifetime shared];
    assert(![session hasWorkOrWindows]);
    NSWindow *hidden = [[NSWindow alloc] initWithContentRect:NSMakeRect(0,0,100,100)
        styleMask:NSTitledWindowMask backing:NSBackingStoreBuffered defer:YES];
    assert(![session hasWorkOrWindows]);
    NSWindow *first = [[LMUtilityWindow alloc] initWithContentRect:NSMakeRect(0,0,320,320)
        styleMask:NSTitledWindowMask|NSClosableWindowMask|NSMiniaturizableWindowMask
        backing:NSBackingStoreBuffered defer:NO];
    [first setReleasedWhenClosed:NO];
    [first makeKeyAndOrderFront:nil];
    [first miniaturize:nil];
    NSWindow *second = [[LMUtilityWindow alloc] initWithContentRect:NSMakeRect(0,0,320,320)
        styleMask:NSTitledWindowMask|NSClosableWindowMask backing:NSBackingStoreBuffered defer:NO];
    [second setReleasedWhenClosed:NO];
    [second makeKeyAndOrderFront:nil];
    [second performClose:nil];
    [second release];
    assert([session hasWorkOrWindows]);
    [first close];
    assert(![session hasWorkOrWindows]);
    // Starting work in the same event turn cancels the pending exit.
    Worker *worker = [Worker new];
    LMActivity *a = [LMActivity begin:@"Build A" owner:worker show:@selector(reopen:) stop:@selector(cancel:)];
    LMActivity *b = [LMActivity begin:@"Build B" owner:worker show:@selector(reopen:) stop:@selector(cancel:)];
    [[NSRunLoop currentRunLoop] runUntilDate:[NSDate dateWithTimeIntervalSinceNow:.03]];
    assert([[session activities] count] == 2 && ![[a identifier] isEqual:[b identifier]]);
    [a stop:nil]; [a stop:nil];
    assert(worker->stops == 1 && ![a canStop]);
    [a stopFailed]; [a stop:nil];
    assert(worker->stops == 2);
    [a finish]; [a finish]; [a showActivity:nil]; [a stop:nil];
    [b showActivity:nil];
    assert(worker->returns == 1 && worker->stops == 2 && [session hasWorkOrWindows]);
    [b finish];
    [first makeKeyAndOrderFront:nil];
    [[NSRunLoop currentRunLoop] runUntilDate:[NSDate dateWithTimeIntervalSinceNow:.03]];
    assert([session hasWorkOrWindows] && ![[session activities] count]);
    [first close];
    assert(![session hasWorkOrWindows]);
    [worker release]; [first release]; [hidden release];
}

static void reviewGeometry(void) {
    NSUserDefaults *defaults = [NSUserDefaults standardUserDefaults];
    [defaults setBool:YES forKey:@"LumenReducedMotion"];
    assert(LMReducedMotion());
    NSWindow *owner = [[NSWindow alloc] initWithContentRect:NSMakeRect(0,0,680,410)
        styleMask:NSTitledWindowMask backing:NSBackingStoreBuffered defer:NO];
    [owner setReleasedWhenClosed:NO];
    [owner makeKeyAndOrderFront:nil];
    Contact *contact = [Contact new];
    NSString *text = [@"Pending job\n" stringByPaddingToLength:800
        withString:@"Saved contacts stay on disk.\n" startingAtIndex:0];
    LMReview *sheet = [LMReview presentIn:owner header:LMSizeHeader title:@"Stop importing contacts?"
        explanation:text confirm:@"Stop and Quit" target:contact action:@selector(reviewEnded:)];
    NSButton *cancel = (NSButton *)[owner firstResponder], *verb = (NSButton *)[cancel nextKeyView];
    NSView *surface = [cancel superview];
    assert(NSMinY([surface frame]) == 0 && NSWidth([surface frame]) == LMSizeSheet);
    assert(NSMidX([surface frame]) == 340);
    assert(NSMaxY([sheet frame]) == 410 - LMSizeHeader);
    assert(NSMaxY([surface frame]) == NSHeight([sheet bounds]) - LMSpace4);
    // The loss is the one filled button, red, at the trailing edge. Cancel
    // beside it is plain and still the button Return presses.
    assert([verb lmButtonRole] == LMButtonRoleDestructiveConfirm);
    assert([cancel lmButtonRole] == LMButtonRoleSecondary && [owner defaultButtonCell] == [cancel cell]);
    assert(NSMinX([verb frame]) == NSMaxX([cancel frame]) + LMSpace2);
    assert(NSMaxX([verb frame]) == NSWidth([surface frame]) - LMPageInset(680));
    [sheet setConstructive:YES];
    assert([verb lmButtonRole] == LMButtonRolePrimary && [cancel lmButtonRole] == LMButtonRoleSecondary);
    [sheet setConstructive:NO];
    [sheet setTextScale:1 touch:YES rightToLeft:YES];
    assert(NSMaxX([verb frame]) == NSMinX([cancel frame]) - LMSpace2);
    assert(NSMinX([verb frame]) == LMPageInset(680));
    assert(NSHeight([cancel frame]) >= LMSizeTouchTarget);
    [owner setContentSize:NSMakeSize(320,410)];
    [sheet setTextScale:2 touch:YES rightToLeft:NO];
    assert(NSWidth([surface frame]) == 320 - 2 * LMSpace4);
    assert(NSWidth([verb frame]) == NSWidth([cancel frame]));
    assert(NSMaxY([cancel frame]) < NSMinY([verb frame]));
    assert([owner firstResponder] == cancel);
    [owner setContentSize:NSMakeSize(320,220)];
    assert([cancel enclosingScrollView] && [owner firstResponder] == cancel);
    assert(!NSIsEmptyRect([cancel visibleRect]));
    NSScrollView *body = [cancel enclosingScrollView];
    CGFloat y = NSMinY([[body contentView] bounds]);
    [body scrollWheel:scrollEvent(body, NO, 0, 12, 0)];
    assert(NSMinY([[body contentView] bounds]) == y - 12 && [owner firstResponder] == cancel);
    [owner setContentSize:NSMakeSize(680,410)];
    assert([cancel superview] == surface && [owner firstResponder] == cancel);
    [sheet cancel:nil];
    assert(![sheet superview] && contact->cancellations == 1);
    [defaults removeObjectForKey:@"LumenReducedMotion"];
    sheet = [LMReview presentIn:owner header:0 title:@"Stop importing?"
        explanation:text confirm:@"Stop" target:contact action:@selector(reviewEnded:)];
    [sheet offerSave:@"Save All"];
    cancel = (NSButton *)[owner firstResponder];
    NSButton *save = (NSButton *)[cancel nextKeyView];
    assert([[save title] isEqual:@"Save All"]);
    assert(!NSIntersectsRect([cancel frame],[save frame]));
    // Beside a safe primary the loss is red ink, alone at the leading edge.
    verb = (NSButton *)[save nextKeyView];
    assert([save lmButtonRole] == LMButtonRolePrimary && [cancel lmButtonRole] == LMButtonRoleSecondary);
    assert([verb lmButtonRole] == LMButtonRoleDestructiveAlternative && [owner defaultButtonCell] == [cancel cell]);
    assert(NSMinX([verb frame]) < NSMinX([cancel frame]) && NSMinX([save frame]) == NSMaxX([cancel frame]) + LMSpace2);
    assert(NSMinX([save frame]) - NSMaxX([verb frame]) > NSWidth([cancel frame]));
    [owner setContentSize:NSMakeSize(320,310)];
    [sheet setTextScale:2 touch:YES rightToLeft:YES];
    assert([cancel superview] == [save superview] && !NSIntersectsRect([cancel frame],[save frame]));
    [save sendAction:[save action] to:[save target]];
    assert([sheet choseSave] && ![sheet confirmed] && contact->cancellations == 2);
    for (int escape = 0; escape < 2; escape++) {
        sheet = [LMReview presentIn:owner header:0 title:@"Name already in use" explanation:text
            confirm:@"Skip" target:contact action:@selector(reviewEnded:)];
        [sheet offerSafeDefault:@"Keep Both"];
        [sheet setConstructive:YES];
        [sheet setTextScale:2 touch:YES rightToLeft:YES];
        NSButton *primary = (NSButton *)[owner firstResponder];
        assert([[primary title] isEqual:@"Keep Both"] && [owner defaultButtonCell] == [primary cell]);
        // Skipping loses nothing, so the sheet has no red.
        assert([primary lmButtonRole] == LMButtonRolePrimary);
        assert([[primary nextKeyView] lmButtonRole] == LMButtonRoleSecondary);
        assert(!NSIsEmptyRect([primary visibleRect]));
        NSString *key = escape ? @"\033" : @"\r";
        NSEvent *event = [NSEvent keyEventWithType:NSKeyDown location:NSZeroPoint modifierFlags:0
            timestamp:0 windowNumber:[owner windowNumber] context:nil characters:key
            charactersIgnoringModifiers:key isARepeat:NO keyCode:0];
        assert([sheet performKeyEquivalent:event]);
        assert([sheet choseSave] == !escape && ![sheet confirmed]);
        assert(![LMReview activeIn:owner] && ![sheet performKeyEquivalent:event]);
    }
    // A fourth answer that loses nothing follows the verb, and an option
    // under the explanation joins the key loop last.
    sheet = [LMReview presentIn:owner header:0 title:@"3 of 9 names are already in use" explanation:@"Nothing is replaced."
        confirm:@"Skip These" target:contact action:@selector(reviewEnded:)];
    [sheet offerSafeDefault:@"Keep Both"];
    [sheet setConstructive:YES];
    [sheet offerAlternative:@"Review Each"];
    [sheet offerOption:@"Do the same for the others"];
    [sheet setTextScale:1 touch:NO rightToLeft:NO];
    NSButton *keep = (NSButton *)[owner firstResponder];
    NSButton *skip = nil, *each = nil, *stop = nil, *option = nil;
    for (NSButton *button in [[keep superview] subviews]) {
        if (![button isKindOfClass:[NSButton class]]) continue;
        if ([[button title] isEqual:@"Skip These"]) skip = button;
        if ([[button title] isEqual:@"Review Each"]) each = button;
        if ([[button title] isEqual:@"Cancel"]) stop = button;
    }
    assert([[keep title] isEqual:@"Keep Both"] && skip && each && stop && ![sheet optionChecked]);
    assert([(id)each lmButtonRole] == LMButtonRoleSecondary && [(id)keep lmButtonRole] == LMButtonRolePrimary);
    // In a narrow window the four stack in reading order, the default last.
    assert(NSWidth([each frame]) == NSWidth([keep frame]) && NSMinY([skip frame]) < NSMinY([each frame]));
    assert(NSMinY([each frame]) < NSMinY([stop frame]) && NSMinY([stop frame]) < NSMinY([keep frame]));
    for (NSString *step in [NSArray arrayWithObjects:@"Skip These",@"Review Each",@"Do the same for the others",nil]) {
        NSEvent *tab = [NSEvent keyEventWithType:NSKeyDown location:NSZeroPoint modifierFlags:0
            timestamp:0 windowNumber:[owner windowNumber] context:nil characters:@"\t"
            charactersIgnoringModifiers:@"\t" isARepeat:NO keyCode:0];
        assert([sheet performKeyEquivalent:tab]);
        assert([[(NSButton *)[owner firstResponder] title] isEqual:step]);
    }
    option = (NSButton *)[owner firstResponder];
    [option setState:NSOnState];
    assert([sheet optionChecked] && NSMaxY([option frame]) <= NSHeight([[option superview] frame]));
    // With room, the answers share a row: the extra one beside the verb at
    // the leading edge, or on a row of its own above when four do not fit.
    [owner setContentSize:NSMakeSize(680,410)];
    assert(NSMinY([skip frame]) == NSMinY([keep frame]) && NSMinY([stop frame]) == NSMinY([keep frame]));
    assert(NSMaxX([skip frame]) < NSMinX([stop frame]) && NSMaxX([stop frame]) < NSMinX([keep frame]));
    assert(NSMinY([each frame]) == NSMinY([skip frame]) ? NSMinX([each frame]) > NSMaxX([skip frame]) && NSMaxX([each frame]) < NSMinX([stop frame])
        : NSMinY([each frame]) < NSMinY([skip frame]) && NSMinX([each frame]) == NSMinX([skip frame]));
    [each sendAction:[each action] to:[each target]];
    assert([sheet choseAlternative] && ![sheet choseSave] && ![sheet confirmed] && ![LMReview activeIn:owner]);
    sheet = [LMReview presentIn:owner header:0 title:@"Update preview" explanation:text
        confirm:nil target:contact action:@selector(reviewEnded:)];
    [sheet offerSafeDefault:@"Apply"];
    [sheet setTextScale:2 touch:YES rightToLeft:YES];
    NSButton *done = (NSButton *)[owner firstResponder];
    assert([[done title] isEqual:@"Done"] && [owner defaultButtonCell] == [done cell]);
    assert([done lmButtonRole] == LMButtonRolePrimary);
    assert(!NSIsEmptyRect([done visibleRect]));
    [done performClick:nil];
    assert(![sheet confirmed] && ![sheet choseSave] && ![LMReview activeIn:owner]);
    sheet = [LMReview presentCheckpointFailureIn:owner header:LMSizeHeader
        explanation:nil target:contact action:@selector(reviewEnded:)];
    assert([[sheet accessibilityLabel] isEqual:@"Close without saving?"]);
    assert([LMReview cancelActiveIn:owner] && ![LMReview cancelActiveIn:owner]);
    assert(![LMReview activeIn:owner] && contact->cancellations == 7);
    sheet = [LMReview presentIn:owner header:0 title:@"Close?" explanation:text
        confirm:@"Discard" target:contact action:@selector(reviewEnded:)];
    NSView *spotPane = [[[NSView alloc] initWithFrame:NSMakeRect(0, 0, 120, 120)] autorelease];
    [[owner contentView] addSubview:spotPane positioned:NSWindowBelow relativeTo:sheet];
    [sheet setHighlightView:spotPane];
    assert([sheet highlightView] == spotPane);
    [owner display];
    [owner close];
    assert(![sheet superview] && ![sheet highlightView] && contact->cancellations == 8);
    [owner release];
    [contact release];
}

static void layoutTransitions(void) {
    for (int w=320; w<=2400; w++) {
        NSRect bounds = NSMakeRect(12,48,w,760);
        LMUtilityLayout split = LMUtilitySplit(bounds,480,YES,1);
        LMUtilityLayout mirrored = LMUtilitySplitForSize(bounds,960,YES,1,640,2,YES);
        assert(NSMaxX(mirrored.work) == NSMaxX(bounds) && NSMaxX(mirrored.pane) == NSMinX(mirrored.work));
        assert(w < 1200 ? NSEqualRects(mirrored.work,bounds) : NSMinX(mirrored.pane)==NSMinX(bounds));
        assert(LMUtilityCanDock(w) == (w>=600));
        assert(split.compact == (w<760));
        assert(NSMaxX(split.work)==NSMinX(split.pane) && NSWidth(split.work)>=320);
        assert(NSWidth(split.pane)>=280 && NSWidth(split.pane)<=360);
        assert(w<600 ? NSEqualRects(split.work,bounds) : NSMaxX(split.pane)==NSMaxX(bounds));
        LMUtilityLayout hidden = LMUtilitySplit(bounds,480,NO,0);
        assert(hidden.compact == (w<480) && NSEqualRects(hidden.work,bounds));
    }
    NSRect odd = NSMakeRect(12,20,617,311);
    NSRect a = LMGridCell(odd,4,5,18,8), b = LMGridCell(odd,4,5,19,8);
    assert(NSMaxX(a)+8 == NSMinX(b) && NSMaxX(b)==NSMaxX(odd) && NSMaxY(b)==NSMaxY(odd));
    assert(NSIsEmptyRect(LMGridCell(odd,4,5,20,8)));
    LMTransition *group = [LMTransition new];
    LMRevealView *bank = [[[LMRevealView alloc] initWithFrame:NSZeroRect] autorelease];
    NSButton *button = [[[NSButton alloc] initWithFrame:NSMakeRect(0,0,100,40)] autorelease];
    [bank addSubview:button];
    NSView *work = [[[NSView alloc] initWithFrame:NSZeroRect] autorelease];
    NSRect closed = NSMakeRect(0,0,300,40), open = NSMakeRect(100,0,200,40);
    LMSelectionMark *indicator = [[[LMSelectionMark alloc] initWithFrame:NSZeroRect] autorelease];
    [group move:indicator from:NSMakeRect(0,0,100,32) to:NSMakeRect(100,0,100,32)];
    [group move:work from:closed to:open];
    [group reveal:bank frame:NSMakeRect(0,0,100,40) edge:NSMinXEdge];
    [group setExpanded:NO animated:YES];
    assert([bank isHidden] && NSEqualRects([work frame],closed) && ![group isRunning]);
    [group setExpanded:YES animated:YES];
    [[NSRunLoop currentRunLoop] runUntilDate:[NSDate dateWithTimeIntervalSinceNow:.45]];
    assert(![group isRunning] && NSMinX([indicator frame]) == 100);
    [group seek:.5];
    NSRect mid = [work frame], mark = [indicator frame];
    assert(NSWidth(mark)>100 && NSMaxX(mark)<=200);
    LMTransition *pages = [LMTransition new];
    LMRevealView *one = [[[LMRevealView alloc] initWithFrame:NSZeroRect] autorelease];
    LMRevealView *two = [[[LMRevealView alloc] initWithFrame:NSZeroRect] autorelease];
    [pages exchange:one with:two frame:NSMakeRect(4,0,321,40)];
    [pages seek:0];
    assert([two isHidden] && ![one isHidden]);
    for (int t=5;t<100;t+=5) {
        [pages seek:t/100.];
        assert(NSMaxX([two frame])==NSMinX([one frame]));
        assert(NSMinX([two frame])==4 && NSMaxX([one frame])==325);
    }
    [pages seek:1];
    assert([one isHidden] && ![two isHidden]);
    [pages release];
    assert(NSMinX(mid)==50 && NSMaxX(mid)==300 && NSMaxX([bank frame])==50);
    assert(NSMinX([bank bounds])==50 && NSWidth([button frame])==100 && ![bank isHidden]);
    [group setExpanded:NO animated:YES];
    assert([group isRunning] && NSEqualRects(mid,[work frame]));
    assert(NSEqualRects(mark,[indicator frame]));
    assert(![bank hitTest:NSMakePoint(25,20)]);
    [group setExpanded:YES animated:YES];
    assert([group isRunning] && NSEqualRects(mid,[work frame]));
    [[NSRunLoop currentRunLoop] runUntilDate:[NSDate dateWithTimeIntervalSinceNow:.45]];
    assert(![group isRunning] && NSEqualRects([work frame],open));
    assert(NSMinX([bank bounds])==0 && ![bank isHidden]);
    assert(NSMinX([indicator frame])==100 && NSWidth([indicator frame])==100);
    NSUserDefaults *prefs = [NSUserDefaults standardUserDefaults];
    [prefs setBool:YES forKey:@"LumenReducedMotion"];
    [group setExpanded:NO animated:YES];
    assert(![group isRunning] && [bank isHidden] && NSEqualRects([work frame],closed));
    assert(NSMinX([indicator frame])==0 && NSWidth([indicator frame])==100);
    LMSegmentMark segment = {0};
    NSRect strip = NSMakeRect(100,0,96,32), target = NSMakeRect(132,2,28,28);
    assert(NSEqualRects(LMSegmentMarkRect(&segment,work,strip,target),target));
    target.origin.x += 32;
    assert(NSEqualRects(LMSegmentMarkRect(&segment,work,strip,target),target));
    assert(!segment.spring.left.end && !segment.spring.right.end);
    LMValueMotion result = {0};
    LMValueChanged(&result,work);
    assert(LMValueOffset(&result,work)==0);
    [prefs removeObjectForKey:@"LumenReducedMotion"];
    [group release];
}

static void motionTests(void) {
    // Analytical integration must give the same position at any refresh
    // rate, and a second command must inherit both position and velocity.
    LMMarkSpring mark={0}, single={0};
    LMMarkTarget(&mark,YES,0,NO);
    LMMarkTarget(&single,YES,0,NO);
    for (int frame=1; frame<=6; frame++) LMMarkAdvance(&mark,frame/120.);
    LMMarkAdvance(&single,.05);
    assert(fabs(mark.left.value-single.left.value)<1e-9 && fabs(mark.right.value-single.right.value)<1e-9);
    assert(mark.left.value>.44 && mark.left.value<.45 && mark.right.value>.74 && mark.right.value<.76);
    LMMarkTarget(&mark,NO,.05,NO);
    assert(fabs(mark.left.velocity-single.left.velocity)<1e-9 && fabs(mark.right.velocity-single.right.velocity)<1e-9);
    assert(LMMarkAdvance(&mark,.15) && mark.left.value<mark.right.value);
    assert(!LMMarkAdvance(&mark,.42) && !mark.left.value && !mark.right.value);
    LMMarkEdges(&mark,40,120,1,YES);
    LMMarkEdges(&mark,210,320,1,NO);
    assert(LMMarkAdvance(&mark,1.05));
    assert(mark.left.value > 40 && mark.right.value-mark.left.value > 110);
    double speed = mark.left.velocity;
    LMMarkEdges(&mark,8,96,1.05,NO);
    assert(mark.left.velocity == speed && !mark.forward);
    assert(!LMMarkAdvance(&mark,1.4) && mark.left.value == 8 && mark.right.value == 96);
    LMSpring stepped = {0}, jump = {0};
    LMSpringTarget(&stepped, 1, 0, NO);
    LMSpringTarget(&jump, 1, 0, NO);
    for (int i=1; i<=6; i++) assert(LMSpringAdvance(&stepped, i/120.));
    assert(LMSpringAdvance(&jump, .05));
    assert(fabs(stepped.value-jump.value)<1e-9 && stepped.value>.56 && stepped.value<.58);
    LMSpringTarget(&stepped, 0, .05, NO);
    assert(fabs(stepped.velocity-jump.velocity)<1e-9 && fabs(stepped.value-jump.value)<1e-9);
    assert(LMSpringAdvance(&stepped, .14) && stepped.value>0 && stepped.value<jump.value);
    assert(!LMSpringAdvance(&stepped, .24) && !stepped.value && !stepped.velocity);
    LMSpringTarget(&stepped, 1, .3, YES);
    assert(stepped.value==1 && !stepped.end && !stepped.velocity);
    LMSpring expressive = {0};
    LMSpringTargetSpec(&expressive, 1, 0, LMSpringSpatialFast, NO);
    assert(LMSpringAdvance(&expressive, .125) && expressive.value > 1.0);
    double midVel = expressive.velocity;
    LMSpringTargetSpec(&expressive, 0, .125, LMSpringSpatialFast, NO);
    assert(expressive.velocity == midVel);
    assert(!LMSpringAdvance(&expressive, .8) && expressive.value == 0 && !expressive.velocity);
    LMSpringTargetSpec(&expressive, 1, 1.0, LMSpringSpatialFast, YES);
    assert(expressive.value == 1 && !expressive.end && !expressive.velocity);
    assert(LMInterpolateRadius(LMRadiusControl, LMRadiusControlPressed, 1.0) == 5 &&
           LMInterpolateRadius(LMRadiusControlSelected, LMRadiusControl, 0.5) == 10 &&
           LMInterpolateRadius(LMRadiusKey, LMRadiusKeyPressed, 0.5) == 13);
    LMSpring px = {0};
    LMSpringTargetSpatial(&px, 240, 0, LMSpringSpatialDefault, 0.25, NO);
    assert(LMSpringAdvance(&px, 0.05) && px.value > 0 && px.value < 240);
    assert(!LMSpringAdvance(&px, 0.32) && px.value == 240 && !px.end && !px.velocity);
    assert(LMMotionProgress(LMMotionSheet, 0) == 0);
    assert(LMMotionProgress(LMMotionSheet, .5) > .96);
    assert(LMMotionProgress(LMMotionRelease, .5) > 1);
    assert(LMMotionProgress(LMMotionDismiss, 1) == 1);
    LMMotion move = {0};
    LMMotionStart(&move, 1, LMMotionSheet, NO);
    move.began -= .03;
    assert(LMMotionTick(&move) && move.value > 0 && move.value < 1);
    double visible = move.value;
    LMMotionStart(&move, 0, LMMotionDismiss, NO);
    assert(move.start == visible && move.value == visible);
    move.began -= 1;
    assert(!LMMotionTick(&move) && move.value == 0);
    LMMotionStart(&move, 1, LMMotionSheet, YES);
    assert(!LMMotionTick(&move) && move.value == 1);
}

@interface ReviewProbe : NSObject <LMFormDelegate> {
    NSWindow *owner;
    LMForm *form;
    NSTextField *name;
    int replies;
}
- (void)run;
@end

@implementation ReviewProbe
- (void)submitForm:(LMForm *)sender { assert(0 && "owner form submitted behind sheet"); }
- (BOOL)windowShouldClose:(id)sender {
    return ![LMReview cancelActiveIn:owner];
}
- (void)show {
    if (replies >= 5) {
        LMReview *collision = [LMReview presentIn:owner header:LMSizeHeader title:@"A contact already exists"
            explanation:@"Keep both contacts in Personal or skip the incoming contact."
            confirm:@"Skip" target:self action:@selector(ended:)];
        [collision offerSafeDefault:@"Keep Both"];
        NSButton *primary = (NSButton *)[owner firstResponder];
        assert([[primary title] isEqual:@"Keep Both"] && [owner defaultButtonCell] == [primary cell]);
        return;
    }
    LMReview *sheet = [LMReview presentIn:owner header:LMSizeHeader title:@"Stop importing contacts?"
        explanation:@"The remaining contacts will be skipped. Contacts already imported will stay in Personal."
        confirm:@"Stop Import" target:self action:@selector(ended:)];
    assert(sheet && sheet == [LMReview activeIn:owner]);
    if (replies == 1) [sheet setTextScale:2 touch:YES rightToLeft:NO];
    assert([[sheet accessibilityRole] isEqual:NSAccessibilitySheetRole]);
    assert([[sheet accessibilityLabel] isEqual:@"Stop importing contacts?"]);
    NSButton *cancel = (NSButton *)[owner firstResponder];
    assert([owner defaultButtonCell] == [cancel cell]);
    assert(![[[form primaryButton] keyEquivalent] length]);
    assert([[cancel title] isEqual:@"Cancel"] && [[cancel keyEquivalent] isEqual:@"\r"]);
    assert([[cancel nextKeyView] nextKeyView] == cancel);
}
- (void)checkExit:(LMReview *)sheet {
    assert(![sheet superview]);
    exit(0);
}
- (void)ended:(LMReview *)sheet {
    assert(![LMReview activeIn:owner]);
    assert([owner defaultButtonCell] == [[form primaryButton] cell]);
    assert([[[form primaryButton] keyEquivalent] isEqual:@"\r"]);
    assert([name currentEditor] && NSEqualRanges([[name currentEditor] selectedRange], NSMakeRange(2, 3)));
    replies++;
    assert([sheet confirmed] == (replies == 4 || replies == 5));
    assert([sheet choseSave] == (replies == 6));
    if (replies == 7) {
        [self performSelector:@selector(checkExit:) withObject:sheet afterDelay:.3];
        return;
    }
    [self show]; // Interrupt the departing sheet in its completion callback.
}
- (void)run {
    NSRect bounds = NSMakeRect(0,0,660,420);
    owner = [[LMUtilityWindow alloc] initWithContentRect:bounds
        styleMask:NSTitledWindowMask|NSClosableWindowMask|NSResizableWindowMask
        backing:NSBackingStoreBuffered defer:NO];
    [owner setTitle:@"Review probe"];
    [owner setDelegate:self];
    form = [[LMForm alloc] initWithFrame:bounds title:@"Import contacts"
        action:@"Import" resultExample:@"" delegate:self];
    [owner setContentView:form];
    name = [form addField:@"name" label:@"Import into" required:YES value:@"Personal"
        help:@"Choose a contact list." remedy:@"Enter a name."];
    [owner setDefaultButtonCell:[[form primaryButton] cell]];
    [owner makeKeyAndOrderFront:nil];
    [owner makeFirstResponder:name];
    [[name currentEditor] setSelectedRange:NSMakeRange(2, 3)];
    [self show];
    [NSApp run];
}
@end

@interface ExpressionProbe : NSObject <LMExpressionCommands> {
    LMExpressionView *view;
    NSUInteger edits, commands;
    BOOL interactive;
}
@end

@implementation ExpressionProbe
- (BOOL)expressionView:(LMExpressionView *)sender replaceRange:(NSRange)range withString:(NSString *)text {
    edits++;
    if ([text isEqual:@"?"]) return NO;
    [sender setExpression:[[sender string] stringByReplacingCharactersInRange:range withString:text]
                selection:NSMakeRange(range.location+[text length],0)];
    return YES;
}
- (BOOL)canUndo { return edits > 0; }
- (BOOL)canRedo { return NO; }
- (void)undo:(id)sender { commands++; }
- (void)redo:(id)sender { assert(0); }
- (void)copy:(id)sender {
    if (interactive) {
        assert(NSEqualRanges([view selectedRange], NSMakeRange(1,9)));
        assert([view selectionAffinity] == NSSelectionAffinityUpstream);
        exit(0);
    }
    commands++;
}
- (void)cut:(id)sender { commands++; }
- (void)paste:(id)sender { commands++; }
- (void)keyDown:(NSEvent *)event { commands++; }
- (void)press:(unichar)c shift:(BOOL)shift {
    NSString *key = [NSString stringWithCharacters:&c length:1];
    [view keyDown:[NSEvent keyEventWithType:NSKeyDown location:NSZeroPoint
        modifierFlags:shift ? NSShiftKeyMask : 0 timestamp:1 windowNumber:[[view window] windowNumber]
        context:nil characters:key charactersIgnoringModifiers:key isARepeat:NO keyCode:0]];
}
- (void)run {
    interactive = getenv("LM_EXPRESSION_PROBE") != NULL;
    NSRect bounds = NSMakeRect(0,0,500,320);
    NSWindow *window = [[NSWindow alloc] initWithContentRect:bounds styleMask:NSTitledWindowMask
        backing:NSBackingStoreBuffered defer:NO];
    [window setReleasedWhenClosed:NO];
    [window setTitle:@"Expression probe"];
    [window setBackgroundColor:[NSColor whiteColor]];
    NSScrollView *pane = [[[NSScrollView alloc] initWithFrame:NSMakeRect(0,240,500,80)] autorelease];
    [pane setDrawsBackground:NO];
    [[window contentView] addSubview:pane];
    view = [[[LMExpressionView alloc] initWithFrame:[[pane contentView] bounds]] autorelease];
    [pane setDocumentView:view];
    [view setCommandTarget:self];
    [view setAlignment:NSRightTextAlignment];
    [view setExpressionFont:[NSFont userFixedPitchFontOfSize:24] color:[NSColor blackColor]];
    [view setExpression:@"(24+(3×4))" selection:NSMakeRange(10,0)];
    [view setErrorRange:NSMakeRange(5,5)];
    [window makeKeyAndOrderFront:nil];
    [window makeFirstResponder:view];
    if (interactive) [NSApp run];
    [pane setFrameSize:NSMakeSize(320,80)];
    assert([[view accessibilityLabel] length] && [view isEditable]);
    assert(NSEqualRanges(LMExpressionPair([view string],10), NSMakeRange(0,10)));
    assert(NSEqualRanges(LMExpressionPair([view string],5), NSMakeRange(4,5)));
    [self press:NSLeftArrowFunctionKey shift:YES];
    [self press:NSHomeFunctionKey shift:YES];
    assert(NSEqualRanges([view selectedRange], NSMakeRange(0,10)));
    [view setExpression:[view string] selection:[view selectedRange]];
    [self press:NSRightArrowFunctionKey shift:YES];
    assert(NSEqualRanges([view selectedRange], NSMakeRange(1,9)));
    [self press:NSLeftArrowFunctionKey shift:NO];
    assert(NSEqualRanges([view selectedRange], NSMakeRange(1,0)));
    [self press:NSRightArrowFunctionKey shift:YES];
    [self press:'7' shift:NO];
    assert([[view string] isEqual:@"(74+(3×4))"] && edits == 1);
    [self press:NSDeleteCharacter shift:NO];
    assert([[view string] isEqual:@"(4+(3×4))"] && edits == 2);
    [self press:NSDeleteFunctionKey shift:NO];
    assert([[view string] isEqual:@"(+(3×4))"] && edits == 3);
    [view insertText:@"?"];
    assert([[view string] isEqual:@"(+(3×4))"] && edits == 4);
    [view insertText:@"2\n4"];
    assert(edits == 4);
    unichar keys[] = { '=', '\r', '\n', NSEnterCharacter, 27, NSTabCharacter, NSBackTabCharacter,
        NSF6FunctionKey, NSUpArrowFunctionKey, NSDownArrowFunctionKey };
    for (NSUInteger i=0; i<sizeof(keys)/sizeof(*keys); i++) [self press:keys[i] shift:NO];
    assert(commands == sizeof(keys)/sizeof(*keys));
    commands = 0;
    NSMenu *menu = [view lumenTextMenuForEvent:nil];
    [menu update];
    assert([[menu itemAtIndex:0] isEnabled] && ![[menu itemAtIndex:1] isEnabled]);
    [menu performActionForItemAtIndex:0];
    assert(commands == 1 && ![[menu itemAtIndex:3] isEnabled]);
    [menu performActionForItemAtIndex:7];
    [menu update];
    assert([view selectedRange].length == [[view string] length]);
    assert([[menu itemAtIndex:3] isEnabled] && [[menu itemAtIndex:4] isEnabled]);
    [menu performActionForItemAtIndex:4];
    [menu performActionForItemAtIndex:3];
    [view paste:nil];
    assert(commands == 4);
    NSString *longValue = [@"1" stringByPaddingToLength:96 withString:@"23456" startingAtIndex:0];
    [view setExpression:longValue selection:NSMakeRange(96,0)];
    assert(NSMinX([view visibleRect]) > 0);
    [self press:NSHomeFunctionKey shift:NO];
    assert(NSMinX([view visibleRect]) < 8);
    [self press:NSEndFunctionKey shift:NO];
    assert(NSMinX([view visibleRect]) > 0);
    [pane setFrameSize:NSMakeSize(500,80)];
    [view setExpressionFont:[NSFont systemFontOfSize:32] color:[NSColor blackColor]];
    NSRect end = [view expressionRect:NSMakeRange(96,0)];
    assert(NSMinY(end) == NSMinY([view expressionRect:NSMakeRange(0,1)]));
    assert(NSMinX(end) < NSMaxX([view visibleRect]));
    [view setExpression:@"" selection:NSMakeRange(0,0)];
    assert(NSMinX([view expressionRect:NSMakeRange(0,0)]) > 480);
    [pane setFrameSize:NSMakeSize(320,50)];
    [view insertText:@"12+3"];
    assert(NSMinX([view expressionRect:NSMakeRange(0,1)]) > 200);
    assert(NSWidth([view frame]) == [pane contentSize].width);
    [view setCommandTarget:nil];
    [window close];
    [window release];
}
@end

static void testDocumentViews(void) {
    LMDocumentViewState *v = [[LMDocumentViewState new] autorelease];
    [v placeInWindow:@"left" index:2 selected:YES geometry:nil];
    v->selection = NSMakeRange(20,4);
    v->base = 10;
    v->anchored = YES;
    v->viewportAnchor = 15;
    v->viewportInset = 3;
    [v applyEdit:NSMakeRange(5,2) replacementLength:4];
    assert(v->base == 12 && v->viewportAnchor == 17 && v->selection.location == 22);
    [v applyEdit:NSMakeRange(22,0) replacementLength:1];
    [v applyEdit:NSMakeRange(27,0) replacementLength:1];
    assert(NSEqualRanges(v->selection,NSMakeRange(23,4)));
    LMDocumentViewState *copy = [[LMDocumentViewState new] autorelease];
    [copy restoreViewState:[v viewState] length:26];
    assert(copy->selection.length == 3 && [copy->viewID isEqual:v->viewID]);
    assert(copy->viewportInset == 3 && copy->selectedInWindow && copy->tabIndex == 2);
    [copy applyEdit:NSMakeRange(1,25) replacementLength:2];
    assert(NSEqualRanges(copy->selection,NSMakeRange(3,0)));
    assert(!LMCanOpenBeside(nil,NSZeroSize));
    LMDisclosure *disclosure = [[LMDisclosure alloc] initWithLayoutDelegate:nil];
    [disclosure setHeight:0 animated:NO];
    [disclosure setHeight:44 animated:YES];
    assert([disclosure isRunning]);
    [disclosure setHeight:88 animated:YES];
    assert([disclosure isRunning]);
    [disclosure setHeight:0 animated:NO];
    assert(![disclosure isRunning] && [disclosure height] == 0 && [disclosure velocity] == 0);
    [disclosure invalidate];
    [disclosure release];

    LMBarButton *btn = [[[LMBarButton alloc] initWithFrame:NSMakeRect(0, 0, 96, 32)] autorelease];
    assert([btn icon] == -1 && [btn drawsSelectedBackground] && ![btn isOutlined] && ![btn isDestructive]);
    [btn setIcon:LMIconChevronDown];
    [btn setOutlined:YES];
    [btn setDestructive:YES];
    [btn setDrawsSelectedBackground:NO];
    [btn acknowledgePress];
    assert([btn icon] == LMIconChevronDown && ![btn drawsSelectedBackground] && [btn isOutlined] && [btn isDestructive]);
    LMDrawStar(NSMakeRect(0, 0, 16, 16), YES, LMPaletteCurrent(), LMPaletteCurrent().controlBg);
    LMDrawLabel(@"Direct", NSMakeRect(0, 0, 60, 20), LMFont(LMTypeBodySize, NO), LMRawColor(LMPaletteCurrent().ink));
    LMSpring nudge = {0};
    LMSpringImpulse(&nudge, 140.0, LMMotionNow(), YES);
    assert(nudge.value == 0 && nudge.end == 0);
    LMSpringImpulse(&nudge, 140.0, LMMotionNow(), NO);
    assert(nudge.end > 0 && nudge.velocity == 140.0);

    LMPillMark *pill = [[[LMPillMark alloc] initWithFrame:NSMakeRect(0, 0, 240, 36)] autorelease];
    [pill selectRect:NSMakeRect(8, 2, 64, 32) palette:LMPaletteCurrent() animated:NO];
    assert(![pill isAnimating]);
    [pill selectRect:NSMakeRect(96, 2, 84, 32) palette:LMPaletteCurrent() animated:YES];
    assert([pill hitTest:NSMakePoint(110, 12)] == nil);

    LMVerticalPillMark *vpill = [[[LMVerticalPillMark alloc] initWithFrame:NSMakeRect(0, 0, 200, 300)] autorelease];
    [vpill selectVerticalRect:NSMakeRect(8, 12, 184, 32) palette:LMPaletteCurrent() animated:NO];
    assert(![vpill isAnimating]);
    [vpill syncHorizontalSpan:NSMakeRect(8, 12, 120, 32) palette:LMPaletteCurrent()];
    assert(![vpill isAnimating]);
    [vpill selectVerticalRect:NSMakeRect(8, 92, 120, 32) palette:LMPaletteCurrent() animated:YES];
    assert([vpill hitTest:NSMakePoint(40, 100)] == nil);

    LMRTLProbeView *rtlRoot = [[[LMRTLProbeView alloc] initWithFrame:NSMakeRect(0, 0, 100, 100)] autorelease];
    NSView *rtlChild = [[[NSView alloc] initWithFrame:NSMakeRect(0, 0, 40, 40)] autorelease];
    [rtlRoot addSubview:rtlChild];
    assert(LMViewIsRTL(rtlChild));
    NSWindow *mirrored = [[NSWindow alloc] initWithContentRect:[rtlRoot bounds]
        styleMask:NSBorderlessWindowMask backing:NSBackingStoreBuffered defer:NO];
    [mirrored setContentView:rtlRoot];
    NSPoint right = NSMakePoint(96,50);
    assert(![mirrored lumenNavigationEdgeAt:NSMakePoint(4,50)]);
    assert([mirrored lumenNavigationEdgeAt:right] == 1);
    assert([mirrored lumenNavigationEdgeAt:NSMakePoint(64,50)] == 1);
    assert(![mirrored lumenNavigationEdgeAt:NSMakePoint(50,50)]);
    assert([mirrored lumenBeginKeyboardDismissalFromRight:YES]);
    [mirrored lumenUpdateNavigation:1];
    [mirrored lumenEndNavigation:YES];
    assert(!rtlRoot->atRoot);
    assert([mirrored lumenBeginNavigation:1 at:right]);
    [mirrored lumenUpdateNavigation:1];
    [mirrored lumenEndNavigation:YES];
    assert(rtlRoot->atRoot && ![mirrored lumenNavigationEdgeAt:right]);
    rtlRoot->atRoot = NO;
    assert([mirrored lumenNavigationButton:LMNavigateBack at:right] && rtlRoot->atRoot);
    [mirrored release];

    LMBarField *barField = [[[LMBarField alloc] initWithFrame:NSMakeRect(0, 0, 120, 28)] autorelease];
    [barField setTextColor:LMRawColor(LMPaletteCurrent().ink)];
    [barField setBackgroundColor:LMRawColor(LMPaletteCurrent().controlBg)];
    LMSyncTextFieldEditor(barField);

    NSTextView *linkView = [[[NSTextView alloc] initWithFrame:NSMakeRect(0, 0, 120, 40)] autorelease];
    LMConfigureTextViewLinks(linkView, LMPaletteCurrent());
    assert([[linkView linkTextAttributes] objectForKey:NSForegroundColorAttributeName] != nil);
}

int main(void) {
    NSAutoreleasePool *pool = [NSAutoreleasePool new];
    [NSApplication sharedApplication];
    NSSize pixels = NSMakeSize(6000,4000);
    assert(LMCanvasFit(NSMakeSize(900,600),pixels,NO)==.15);
    CGFloat fit = LMCanvasFit(NSMakeSize(600,400),pixels,NO);
    assert(fit==.1 && fabs(LMZoomBySteps(fit,1)-.11)<1e-6);
    assert(!LMCanvasFit(NSZeroSize,pixels,NO));
    NSPoint z = LMZoomOrigin(NSMakePoint(300,500), NSMakePoint(100,50),
                             NSMakePoint(0,450),NSMakePoint(0,510),1.1);
    assert(fabs(z.x-340)<1e-6 && fabs(z.y-570)<1e-6);
    icons();
    testDocumentViews();
    if (getenv("LM_REVIEW_PROBE")) [[ReviewProbe new] run];
    [[[ExpressionProbe new] autorelease] run];
    motionTests();
    layoutTransitions();
    layouts();
    checkpoints();
    scrolling();
    forms();
    reviewGeometry();
    readers();
    lifetime();
    [pool drain];
    puts("LumenKit expression, layout, scrolling, reader, form, focus and lifetime checks passed");
    return 0;
}
