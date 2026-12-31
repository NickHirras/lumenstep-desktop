// SPDX-License-Identifier: GPL-2.0-or-later
#import "../kit/LumenBar.inc"

@interface CalendarControls : NSObject {
    LayerWindow *window;
    int serial;
}
- (void)receive:(NSDictionary *)message;
- (void)close:(NSString *)action;
- (void)syncOutputs:(NSDictionary *)walls;
@end

static unsigned calendarHexColor(NSString *hex, unsigned fallback) {
    if (![hex isKindOfClass:[NSString class]] || [hex length] < 6) return fallback;
    NSString *clean = [hex hasPrefix:@"#"] ? [hex substringFromIndex:1] : hex;
    unsigned int value = fallback;
    NSScanner *scanner = [NSScanner scannerWithString:clean];
    return [scanner scanHexInt:&value] ? value : fallback;
}

@interface CalendarCard : NSView <PanelPullContent> {
    CalendarControls *owner;
    NSDictionary *state;
    LMBarButton *prevBtn, *todayBtn, *nextBtn, *focusPrimaryBtn, *focusSecondaryBtn, *openBtn;
    NSRect card, gridRect, dividerRect, focusDividerRect, focusLabelRect, eventRects[4], cellRects[42];
    LMSpring cellWash[42], cellPress[42];
    NSTimer *animTimer;
    int hoveredCell, pressedCell, focusedCell;
}
- (id)initWithCalendarOwner:(CalendarControls *)controls;
- (void)update:(NSDictionary *)message;
- (NSRect)pullFrame;
@end

@implementation CalendarControls
- (void)close:(NSString *)action {
    if (!window) return;
    [(CalendarCard *)[window contentView] performSelector:@selector(stopAnimation)];
    sendEvent([NSDictionary dictionaryWithObjectsAndKeys:
        @"calendarControls", @"kind",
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
        [(CalendarCard *)[window contentView] update:message];
        return;
    }
    [self close:@"dismiss"];
    serial = next;
    NSString *output = [message objectForKey:@"output"];
    if (![[GSCurrentServer() desktopOutputs] containsObject:output]) return;
    CalendarCard *view = [[CalendarCard alloc] initWithCalendarOwner:self];
    [view update:message];
    window = [[LayerWindow alloc] initOn:output view:view role:@"lumenstep-menu"
        layer:Overlay anchors:AllEdges zone:-1 bottom:0];
    [window setKeyboardActive:YES];
    [window makeKeyWindow];
    [window setAcceptsMouseMovedEvents:YES];
    [window makeFirstResponder:view];
    [view release];
}
@end

@implementation CalendarCard
- (BOOL)isFlipped { return YES; }
- (BOOL)acceptsFirstResponder { return YES; }
- (NSString *)accessibilityLabel { return @"Calendar"; }

- (id)initWithCalendarOwner:(CalendarControls *)controls {
    self = [super initWithFrame:NSMakeRect(0, 0, 2, 2)];
    owner = controls;
    hoveredCell = -1;
    pressedCell = -1;
    focusedCell = -1;
    LMPalette pal = LMPaletteCurrent();

    prevBtn = [[[LMBarButton alloc] initWithFrame:NSZeroRect] autorelease];
    [prevBtn setIcon:LMIconBack];
    [prevBtn setOutlined:YES];
    [prevBtn configure:@"Previous month" label:@"" selected:NO palette:pal];

    todayBtn = [[[LMBarButton alloc] initWithFrame:NSZeroRect] autorelease];
    [todayBtn setOutlined:YES];
    [todayBtn configure:@"Jump to today" label:@"Today" selected:NO palette:pal];

    nextBtn = [[[LMBarButton alloc] initWithFrame:NSZeroRect] autorelease];
    [nextBtn setIcon:LMIconForward];
    [nextBtn setOutlined:YES];
    [nextBtn configure:@"Next month" label:@"" selected:NO palette:pal];

    focusPrimaryBtn = [[[LMBarButton alloc] initWithFrame:NSZeroRect] autorelease];
    [focusPrimaryBtn setOutlined:YES];
    [focusPrimaryBtn configure:@"Start 25 minute Focus session" label:@"Focus 25m" selected:NO palette:pal];

    focusSecondaryBtn = [[[LMBarButton alloc] initWithFrame:NSZeroRect] autorelease];
    [focusSecondaryBtn setOutlined:YES];
    [focusSecondaryBtn configure:@"Start 45 minute Focus session" label:@"45m" selected:NO palette:pal];

    openBtn = [[[LMBarButton alloc] initWithFrame:NSZeroRect] autorelease];
    [openBtn setOutlined:YES];
    [openBtn configure:@"Open Calendar" label:@"Open Calendar" selected:NO palette:pal];

    for (LMBarButton *btn in [NSArray arrayWithObjects:prevBtn, todayBtn, nextBtn, focusPrimaryBtn, focusSecondaryBtn, openBtn, nil]) {
        [btn setTarget:self];
        [btn setAction:@selector(buttonPressed:)];
        [self addSubview:btn];
    }
    return self;
}

- (void)stopAnimation {
    [animTimer invalidate];
    [animTimer release];
    animTimer = nil;
}

- (void)scheduleAnimation {
    if (LMReducedMotion()) return;
    if (!animTimer) {
        animTimer = [[NSTimer scheduledTimerWithTimeInterval:1.0 / 60.0
                                                      target:self
                                                    selector:@selector(tickAnimation:)
                                                    userInfo:nil
                                                     repeats:YES] retain];
    }
}

- (void)tickAnimation:(NSTimer *)timer {
    NSTimeInterval now = LMMotionNow();
    BOOL active = NO;
    for (int i = 0; i < 42; i++) {
        active |= LMSpringAdvance(&cellWash[i], now);
        active |= LMSpringAdvance(&cellPress[i], now);
    }
    [self setNeedsDisplay:YES];
    if (!active) [self stopAnimation];
}

- (void)sendAction:(NSString *)action date:(NSString *)iso {
    NSMutableDictionary *msg = [NSMutableDictionary dictionaryWithObjectsAndKeys:
        @"calendarControls", @"kind",
        action, @"action",
        [NSNumber numberWithInt:number(state, @"serial")], @"serial", nil];
    if (iso) [msg setObject:iso forKey:@"date"];
    sendEvent(msg);
}

- (void)buttonPressed:(id)sender {
    NSDictionary *focus = [state objectForKey:@"focus"];
    BOOL focusActive = [focus isKindOfClass:[NSDictionary class]] && number(focus, @"active") != 0;
    if (sender == prevBtn) [self sendAction:@"prevMonth" date:nil];
    else if (sender == todayBtn) [self sendAction:@"today" date:nil];
    else if (sender == nextBtn) [self sendAction:@"nextMonth" date:nil];
    else if (sender == focusPrimaryBtn) [self sendAction:focusActive ? @"focusExtend" : @"focusStart25" date:nil];
    else if (sender == focusSecondaryBtn) [self sendAction:focusActive ? @"focusStop" : @"focusStart45" date:nil];
    else if (sender == openBtn) [owner close:@"openCalendar"];
}

- (void)place {
    CGFloat w = MIN(360, MAX(280, NSWidth([self bounds]) - 2 * LMSpace2));
    if (w <= 0) return;
    CGFloat x = MAX(LMSpace2, NSWidth([self bounds]) - w - LMSpace2);
    CGFloat y = LMSizePanel + LMSpace2;
    CGFloat left = x + LMSpace4;
    CGFloat inner = w - 2 * LMSpace4;
    CGFloat top = y + LMSpace4;

    // Header (fullDate + tzLabel)
    top += LMTypeHeadingHeight + LMTypeLabelHeight + LMSpace2;

    // Month title + navigation buttons
    CGFloat navH = 28;
    CGFloat nextX = left + inner - 28;
    CGFloat todayW = 58;
    CGFloat todayX = nextX - LMSpace1 - todayW;
    CGFloat prevX = todayX - LMSpace1 - 28;
    [prevBtn setFrame:NSMakeRect(prevX, top, 28, navH)];
    [todayBtn setFrame:NSMakeRect(todayX, top, todayW, navH)];
    [nextBtn setFrame:NSMakeRect(nextX, top, 28, navH)];
    top += navH + LMSpace2;

    // Weekday row + 6x7 day grid
    top += 20;
    CGFloat colW = inner / 7.0;
    CGFloat rowH = 34;
    gridRect = NSMakeRect(left, top, inner, rowH * 6);
    for (int i = 0; i < 42; i++) {
        int r = i / 7;
        int c = i % 7;
        CGFloat x0 = left + round(colW * c);
        CGFloat x1 = left + round(colW * (c + 1));
        cellRects[i] = NSMakeRect(x0 + 1, top + r * rowH + 1, MAX(12, x1 - x0 - 2), rowH - 2);
    }
    top += rowH * 6 + LMSpace2;

    dividerRect = NSMakeRect(left, top, inner, LMStrokeRule);
    top += LMStrokeRule + LMSpace3;

    // Selected day heading
    top += 20 + LMSpace1;

    NSArray *events = [state objectForKey:@"events"];
    int count = (int)MIN(4, [events count]);
    if (count == 0) {
        eventRects[0] = NSMakeRect(left, top, inner, 24);
        top += 24 + LMSpace3;
    } else {
        for (int i = 0; i < count; i++) {
            eventRects[i] = NSMakeRect(left, top, inner, 38);
            top += 38 + LMSpace1;
        }
        if (number(state, @"moreCount") > 0) top += 18 + LMSpace1;
        top += LMSpace2;
    }

    focusDividerRect = NSMakeRect(left, top, inner, LMStrokeRule);
    top += LMStrokeRule + LMSpace2;

    NSDictionary *focus = [state objectForKey:@"focus"];
    BOOL focusActive = [focus isKindOfClass:[NSDictionary class]] && number(focus, @"active") != 0;
    CGFloat focusH = 28;
    CGFloat secW = focusActive ? 54 : 52;
    CGFloat priW = focusActive ? 58 : 90;
    CGFloat secX = left + inner - secW;
    CGFloat priX = secX - LMSpace1 - priW;
    [focusPrimaryBtn setFrame:NSMakeRect(priX, top, priW, focusH)];
    [focusSecondaryBtn setFrame:NSMakeRect(secX, top, secW, focusH)];
    focusLabelRect = NSMakeRect(left, top, MAX(40, priX - left - LMSpace2), focusH);
    top += focusH + LMSpace3;

    [openBtn setFrame:NSMakeRect(left, top, inner, LMSizeControl)];
    top += LMSizeControl + LMSpace4;

    card = NSMakeRect(x, y, w, top - y);
}

- (void)resizeSubviewsWithOldSize:(NSSize)size { [self place]; }

- (void)update:(NSDictionary *)message {
    [state release];
    state = [message retain];
    LMPalette pal = LMPaletteCurrent();
    [prevBtn configure:@"Previous month" label:@"" selected:NO palette:pal];
    [todayBtn configure:@"Jump to today" label:@"Today" selected:NO palette:pal];
    [nextBtn configure:@"Next month" label:@"" selected:NO palette:pal];
    NSDictionary *focus = [state objectForKey:@"focus"];
    BOOL focusActive = [focus isKindOfClass:[NSDictionary class]] && number(focus, @"active") != 0;
    if (focusActive) {
        BOOL canExtend = [focus objectForKey:@"canExtend"] ? (number(focus, @"canExtend") != 0) : YES;
        [focusPrimaryBtn setEnabled:canExtend];
        [focusPrimaryBtn configure:@"Extend Focus session by 15 minutes" label:@"+15m" selected:NO palette:pal];
        [focusSecondaryBtn setEnabled:YES];
        [focusSecondaryBtn configure:@"End Focus session" label:@"End" selected:NO palette:pal];
    } else {
        [focusPrimaryBtn setEnabled:YES];
        [focusPrimaryBtn configure:@"Start 25 minute Focus session" label:@"Focus 25m" selected:NO palette:pal];
        [focusSecondaryBtn setEnabled:YES];
        [focusSecondaryBtn configure:@"Start 45 minute Focus session" label:@"45m" selected:NO palette:pal];
    }
    [openBtn configure:@"Open Calendar" label:@"Open Calendar" selected:NO palette:pal];
    hoveredCell = -1;
    pressedCell = -1;
    focusedCell = -1;
    NSArray *cells = [state objectForKey:@"cells"];
    for (int i = 0; i < (int)[cells count] && i < 42; i++) {
        if (number([cells objectAtIndex:i], @"isSelected")) {
            focusedCell = i;
            break;
        }
    }
    [self place];
    [self setNeedsDisplay:YES];
}

- (int)cellAtPoint:(NSPoint)pt {
    if (!NSPointInRect(pt, gridRect)) return -1;
    for (int i = 0; i < 42; i++) {
        if (NSPointInRect(pt, cellRects[i])) return i;
    }
    return -1;
}

- (void)updateCellSpring:(int)idx hover:(BOOL)isHover press:(BOOL)isPress {
    if (idx < 0 || idx >= 42) return;
    NSTimeInterval now = LMMotionNow();
    BOOL reduced = LMReducedMotion();
    double washTarget = isPress ? 0.14 : (isHover ? 0.08 : 0.0);
    double pressTarget = isPress ? 1.0 : 0.0;
    LMSpringTargetSpec(&cellWash[idx], washTarget, now, LMSpringEffectsFast, reduced);
    LMSpringTargetSpec(&cellPress[idx], pressTarget, now, LMSpringSpatialFast, reduced);
    if (!reduced) [self scheduleAnimation];
}

- (BOOL)consumeLayerEvent:(NSEvent *)event {
    NSEventType type = [event type];
    NSPoint pt = [self convertPoint:[event locationInWindow] fromView:nil];

    if (type == NSLeftMouseDown || type == NSRightMouseDown) {
        if (!NSPointInRect(pt, card)) {
            [owner close:@"dismiss"];
            return YES;
        }
        int cell = (type == NSLeftMouseDown) ? [self cellAtPoint:pt] : -1;
        if (cell >= 0) {
            pressedCell = cell;
            [self updateCellSpring:cell hover:YES press:YES];
            [self setNeedsDisplay:YES];
            return YES;
        }
        return NO;
    }
    if (type == NSLeftMouseUp && pressedCell >= 0) {
        int hit = [self cellAtPoint:pt];
        int released = pressedCell;
        pressedCell = -1;
        [self updateCellSpring:released hover:(hit == released) press:NO];
        NSArray *cells = [state objectForKey:@"cells"];
        if (hit == released && released < (int)[cells count]) {
            NSString *iso = [[cells objectAtIndex:released] objectForKey:@"date"];
            [self sendAction:@"selectDay" date:iso];
        }
        [self setNeedsDisplay:YES];
        return YES;
    }
    if (type == NSMouseMoved) {
        int cell = [self cellAtPoint:pt];
        if (cell != hoveredCell) {
            if (hoveredCell >= 0) [self updateCellSpring:hoveredCell hover:NO press:NO];
            hoveredCell = cell;
            if (hoveredCell >= 0) [self updateCellSpring:hoveredCell hover:YES press:(pressedCell == hoveredCell)];
            [self setNeedsDisplay:YES];
        }
        return NO;
    }
    if (type == NSMouseExited && hoveredCell >= 0) {
        [self updateCellSpring:hoveredCell hover:NO press:NO];
        hoveredCell = -1;
        [self setNeedsDisplay:YES];
        return NO;
    }
    if (type == NSKeyDown) {
        NSString *chars = [event charactersIgnoringModifiers];
        if (![chars length]) return NO;
        unichar key = [chars characterAtIndex:0];
        if (key == 27) {
            [owner close:@"dismiss"];
            return YES;
        }
        if (key == NSLeftArrowFunctionKey || key == NSRightArrowFunctionKey ||
            key == NSUpArrowFunctionKey || key == NSDownArrowFunctionKey) {
            NSArray *cells = [state objectForKey:@"cells"];
            if (![cells count]) return YES;
            int idx = focusedCell >= 0 ? focusedCell : 0;
            int delta = (key == NSLeftArrowFunctionKey) ? -1 :
                        (key == NSRightArrowFunctionKey) ? 1 :
                        (key == NSUpArrowFunctionKey) ? -7 : 7;
            int next = idx + delta;
            if (next < 0) {
                [self sendAction:@"prevMonth" date:nil];
                return YES;
            }
            if (next >= (int)[cells count]) {
                [self sendAction:@"nextMonth" date:nil];
                return YES;
            }
            focusedCell = next;
            NSString *iso = [[cells objectAtIndex:next] objectForKey:@"date"];
            [self sendAction:@"selectDay" date:iso];
            return YES;
        }
        if (key == 13 || key == NSEnterCharacter) {
            if (![event isARepeat]) {
                [openBtn acknowledgePress];
                [owner close:@"openCalendar"];
            }
            return YES;
        }
    }
    return NO;
}

- (void)drawRect:(NSRect)dirty {
    NSRectFillUsingOperation(dirty, NSCompositeClear);
    [self drawCard];
}

- (NSRect)pullFrame {
    return NSMakeRect(NSMinX(card), NSMinY(card), NSWidth(card), NSMinY(dividerRect) - NSMinY(card));
}

- (void)drawCard {
    if (NSIsEmptyRect(card)) return;
    LMPalette pal = LMPaletteCurrent();

    NSBezierPath *body = [NSBezierPath bezierPathWithRoundedRect:card
                                                         xRadius:LMRadiusOverlay
                                                         yRadius:LMRadiusOverlay];
    [NSGraphicsContext saveGraphicsState];
    NSShadow *shadow = [[[NSShadow alloc] init] autorelease];
    [shadow setShadowColor:[NSColor colorWithCalibratedWhite:0 alpha:pal.dark ? 0.38 : 0.18]];
    [shadow setShadowOffset:NSMakeSize(0, -4)];
    [shadow setShadowBlurRadius:LMSpace4];
    [shadow set];
    [LMColorSurfaceBg() setFill];
    [body fill];
    [NSGraphicsContext restoreGraphicsState];
    [LMRawColor(pal.border) setStroke];
    [body setLineWidth:LMStrokeRule];
    [body stroke];

    CGFloat left = NSMinX(card) + LMSpace4;
    CGFloat inner = NSWidth(card) - 2 * LMSpace4;
    CGFloat top = NSMinY(card) + LMSpace4;

    // Header date & timezone
    NSString *fullDate = [state objectForKey:@"fullDate"] ?: @"";
    NSString *tzLabel = [state objectForKey:@"tzLabel"] ?: @"";
    NSDictionary *dateAttrs = [NSDictionary dictionaryWithObjectsAndKeys:
        LMFont(LMTypeHeadingSize, YES), NSFontAttributeName,
        LMRawColor(pal.ink), NSForegroundColorAttributeName, nil];
    NSDictionary *tzAttrs = [NSDictionary dictionaryWithObjectsAndKeys:
        LMFont(LMTypeLabelSize, NO), NSFontAttributeName,
        LMRawColor(pal.muted), NSForegroundColorAttributeName, nil];
    [LMFit(fullDate, inner, dateAttrs) drawAtPoint:NSMakePoint(left, top) withAttributes:dateAttrs];
    top += LMTypeHeadingHeight;
    [LMFit(tzLabel, inner, tzAttrs) drawAtPoint:NSMakePoint(left, top) withAttributes:tzAttrs];
    top += LMTypeLabelHeight + LMSpace2;

    // Month heading beside nav buttons
    NSString *monthTitle = [state objectForKey:@"monthTitle"] ?: @"";
    NSDictionary *monthAttrs = [NSDictionary dictionaryWithObjectsAndKeys:
        LMFont(14, YES), NSFontAttributeName,
        LMRawColor(pal.ink), NSForegroundColorAttributeName, nil];
    CGFloat navAvail = MAX(40, NSMinX([prevBtn frame]) - left - LMSpace2);
    NSSize ms = [monthTitle sizeWithAttributes:monthAttrs];
    [LMFit(monthTitle, navAvail, monthAttrs)
        drawAtPoint:NSMakePoint(left, top + round((28 - ms.height) / 2.0))
     withAttributes:monthAttrs];
    top += 28 + LMSpace2;

    // Weekday row
    NSArray *weekdays = [state objectForKey:@"weekdays"];
    NSDictionary *wdAttrs = [NSDictionary dictionaryWithObjectsAndKeys:
        LMFont(11, YES), NSFontAttributeName,
        LMRawColor(pal.muted), NSForegroundColorAttributeName, nil];
    CGFloat colW = inner / 7.0;
    for (int c = 0; c < 7 && c < (int)[weekdays count]; c++) {
        NSString *wd = [weekdays objectAtIndex:c];
        NSSize ws = [wd sizeWithAttributes:wdAttrs];
        CGFloat cx = left + colW * c + (colW - ws.width) / 2.0;
        [wd drawAtPoint:NSMakePoint(round(cx), round(top + (20 - ws.height) / 2.0)) withAttributes:wdAttrs];
    }

    // 42 day cells
    NSArray *cells = [state objectForKey:@"cells"];
    for (int i = 0; i < 42 && i < (int)[cells count]; i++) {
        NSDictionary *cell = [cells objectAtIndex:i];
        NSRect r = cellRects[i];
        BOOL inMonth = number(cell, @"inMonth");
        BOOL isToday = number(cell, @"isToday");
        BOOL isSelected = number(cell, @"isSelected");
        BOOL hasEvents = number(cell, @"hasEvents");
        double press = MAX(0.0, cellPress[i].value);
        double wash = MAX(0.0, cellWash[i].value);
        CGFloat baseRadius = isSelected ? 10.0 : LMRadiusControl;
        CGFloat radius = LMInterpolateRadius(baseRadius, LMRadiusControlPressed, press);
        NSBezierPath *cp = [NSBezierPath bezierPathWithRoundedRect:NSInsetRect(r, 0.5, 0.5)
                                                           xRadius:radius yRadius:radius];
        if (isSelected) {
            [LMRawColor(pal.accentSoft) setFill];
            [cp fill];
            [LMRawColor(pal.accentBorder) setStroke];
            [cp setLineWidth:LMStrokeRule];
            [cp stroke];
        } else if (wash > 0.002) {
            [[LMRawColor(pal.ink) colorWithAlphaComponent:wash] setFill];
            [cp fill];
        }
        if (isToday && !isSelected) {
            [LMRawColor(pal.accentFill) setStroke];
            [cp setLineWidth:LMStrokeRule];
            [cp stroke];
        }
        unsigned inkHex = isSelected ? pal.accentText : (inMonth ? pal.ink : pal.muted);
        NSColor *dayInk = inMonth || isSelected
            ? LMRawColor(inkHex)
            : [LMRawColor(pal.muted) colorWithAlphaComponent:0.62];
        NSDictionary *dayAttrs = [NSDictionary dictionaryWithObjectsAndKeys:
            LMFont(12, isToday || isSelected), NSFontAttributeName,
            dayInk, NSForegroundColorAttributeName, nil];
        NSString *dayStr = [NSString stringWithFormat:@"%d", number(cell, @"day")];
        NSSize ds = [dayStr sizeWithAttributes:dayAttrs];
        [dayStr drawAtPoint:NSMakePoint(round(NSMidX(r) - ds.width / 2.0),
                                        round(NSMinY(r) + 5))
             withAttributes:dayAttrs];
        if (hasEvents) {
            NSColor *dotColor = isSelected ? LMRawColor(pal.accentText) : LMRawColor(pal.accentFill);
            [dotColor setFill];
            [[NSBezierPath bezierPathWithOvalInRect:NSMakeRect(round(NSMidX(r) - 2), NSMaxY(r) - 7, 4, 4)] fill];
        }
    }

    if (!owner) {
        // A detached preview has no window to draw its subviews. Paint the
        // month controls at rest and stop before the private agenda.
        for (LMBarButton *button in [NSArray arrayWithObjects:prevBtn, todayBtn, nextBtn, nil]) {
            [NSGraphicsContext saveGraphicsState];
            NSAffineTransform *offset = [NSAffineTransform transform];
            [offset translateXBy:NSMinX([button frame]) yBy:NSMinY([button frame])];
            [offset concat];
            [button drawRect:[button bounds]];
            [NSGraphicsContext restoreGraphicsState];
        }
        return;
    }

    // Divider
    [LMRawColor(pal.border) setFill];
    NSRectFill(dividerRect);

    // Selected day heading
    CGFloat headingY = NSMaxY(dividerRect) + LMSpace3;
    NSString *heading = [state objectForKey:@"selectedHeading"] ?: @"";
    NSDictionary *headingAttrs = [NSDictionary dictionaryWithObjectsAndKeys:
        LMFont(13, YES), NSFontAttributeName,
        LMRawColor(pal.ink), NSForegroundColorAttributeName, nil];
    [LMFit(heading, inner, headingAttrs) drawAtPoint:NSMakePoint(left, headingY) withAttributes:headingAttrs];

    // Events list or empty state
    NSArray *events = [state objectForKey:@"events"];
    int count = (int)MIN(4, [events count]);
    if (count == 0) {
        NSString *emptyText = [state objectForKey:@"emptyText"] ?: @"No events scheduled";
        [emptyText drawAtPoint:NSMakePoint(left, NSMinY(eventRects[0]) + 2) withAttributes:tzAttrs];
    } else {
        NSDictionary *evTitleAttrs = [NSDictionary dictionaryWithObjectsAndKeys:
            LMFont(13, YES), NSFontAttributeName,
            LMRawColor(pal.ink), NSForegroundColorAttributeName, nil];
        for (int i = 0; i < count; i++) {
            NSDictionary *ev = [events objectAtIndex:i];
            NSRect row = eventRects[i];
            unsigned barHex = calendarHexColor([ev objectForKey:@"color"], pal.accentFill);
            [LMRawColor(barHex) setFill];
            [[NSBezierPath bezierPathWithRoundedRect:NSMakeRect(NSMinX(row), NSMinY(row) + 3, 3, NSHeight(row) - 6)
                                             xRadius:1.5 yRadius:1.5] fill];
            CGFloat textX = NSMinX(row) + 11;
            CGFloat textW = MAX(40, NSWidth(row) - 11);
            NSString *evTitle = [ev objectForKey:@"title"] ?: @"";
            NSString *evTime = [ev objectForKey:@"time"] ?: @"";
            NSString *evLoc = [ev objectForKey:@"location"] ?: @"";
            NSString *meta = [evLoc length] ? [NSString stringWithFormat:@"%@ \u00b7 %@", evTime, evLoc] : evTime;
            [LMFit(evTitle, textW, evTitleAttrs) drawAtPoint:NSMakePoint(textX, NSMinY(row) + 2) withAttributes:evTitleAttrs];
            [LMFit(meta, textW, tzAttrs) drawAtPoint:NSMakePoint(textX, NSMinY(row) + 20) withAttributes:tzAttrs];
        }
        int more = number(state, @"moreCount");
        if (more > 0) {
            NSString *moreStr = [NSString stringWithFormat:@"+%d more in Calendar", more];
            [moreStr drawAtPoint:NSMakePoint(left, NSMaxY(eventRects[count - 1]) + 4) withAttributes:tzAttrs];
        }
    }

    // Focus Session compact row
    [LMRawColor(pal.border) setFill];
    NSRectFill(focusDividerRect);
    NSDictionary *focus = [state objectForKey:@"focus"];
    BOOL focusActive = [focus isKindOfClass:[NSDictionary class]] && number(focus, @"active") != 0;
    NSString *focusLabel = focusActive ? ([focus objectForKey:@"label"] ?: @"Focus") : @"Focus";
    CGFloat focusTextX = NSMinX(focusLabelRect);
    CGFloat focusTextW = NSWidth(focusLabelRect);
    if (focusActive) {
        [LMRawColor(pal.accentFill) setFill];
        [[NSBezierPath bezierPathWithOvalInRect:NSMakeRect(focusTextX, round(NSMidY(focusLabelRect) - 3.5), 7, 7)] fill];
        focusTextX += 12;
        focusTextW = MAX(24, focusTextW - 12);
    }
    NSSize fs = [focusLabel sizeWithAttributes:headingAttrs];
    [LMFit(focusLabel, focusTextW, headingAttrs)
        drawAtPoint:NSMakePoint(focusTextX, round(NSMinY(focusLabelRect) + (NSHeight(focusLabelRect) - fs.height) / 2.0))
     withAttributes:headingAttrs];
}

- (void)dealloc {
    [self stopAnimation];
    [state release];
    [super dealloc];
}
@end

static id<PanelPullContent> calendarPullCard(NSDictionary *message, NSRect *frame) {
    CalendarCard *view = [[[CalendarCard alloc] initWithCalendarOwner:nil] autorelease];
    [view setFrameSize:NSMakeSize(number(message, @"screenWidth"), number(message, @"screenHeight"))];
    [view update:message];
    *frame = [view pullFrame];
    return view;
}
