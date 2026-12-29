// SPDX-License-Identifier: GPL-2.0-or-later
// Inline smart search token bar and contextual filter popover for Mail.
// Included once by mail/LumenMail.m after LMPill and before LMMailController.

@class LMMailController;

static NSString *LMSearchKindDisplay(NSDictionary *tok) {
    NSString *kind = [LMailString([tok objectForKey:@"kind"]) lowercaseString];
    if ([kind isEqual:@"date"]) {
        NSString *mode = [LMailString([tok objectForKey:@"mode"]) lowercaseString];
        if ([mode isEqual:@"after"]) return @"After";
        if ([mode isEqual:@"before"]) return @"Before";
        if ([mode isEqual:@"range"]) return @"Date";
        return @"On";
    }
    if ([kind isEqual:@"from"]) return @"From";
    if ([kind isEqual:@"to"]) return @"To";
    if ([kind isEqual:@"subject"]) return @"Subject";
    if ([kind isEqual:@"text"]) return @"Text";
    return [kind capitalizedString];
}

static NSString *LMSearchTokenText(NSDictionary *tok, BOOL *outIsFlag) {
    NSString *kind = [LMailString([tok objectForKey:@"kind"]) lowercaseString];
    NSString *val = LMailString([tok objectForKey:@"value"]);
    if ([kind isEqual:@"is"]) {
        if (outIsFlag) *outIsFlag = YES;
        return [val capitalizedString];
    }
    if ([kind isEqual:@"has"] && [[val lowercaseString] isEqual:@"attachment"]) {
        if (outIsFlag) *outIsFlag = YES;
        return @"Attachment";
    }
    if (outIsFlag) *outIsFlag = NO;
    return val;
}

static BOOL LMSearchTokenCanCycle(NSDictionary *tok) {
    NSString *kind = [LMailString([tok objectForKey:@"kind"]) lowercaseString];
    if ([kind isEqual:@"from"] || [kind isEqual:@"subject"] || [kind isEqual:@"to"]) return YES;
    if ([kind isEqual:@"date"] && LMailBool([tok objectForKey:@"singleDay"])) return YES;
    return NO;
}

static NSDictionary *LMSearchCycleToken(NSDictionary *tok) {
    NSMutableDictionary *next = [NSMutableDictionary dictionaryWithDictionary:tok];
    NSString *kind = [LMailString([tok objectForKey:@"kind"]) lowercaseString];
    if ([kind isEqual:@"date"] && LMailBool([tok objectForKey:@"singleDay"])) {
        NSString *mode = [LMailString([tok objectForKey:@"mode"]) lowercaseString];
        NSString *nextMode = [mode isEqual:@"on"] ? @"after" : ([mode isEqual:@"after"] ? @"before" : @"on");
        [next setObject:nextMode forKey:@"mode"];
        NSString *label = LMailString([tok objectForKey:@"value"]);
        NSString *detail = [nextMode isEqual:@"after"] ? [NSString stringWithFormat:@"On or after %@", label] :
                           ([nextMode isEqual:@"before"] ? [NSString stringWithFormat:@"Before %@", label] : @"Sent on this day");
        [next setObject:detail forKey:@"detail"];
        return next;
    }
    if ([kind isEqual:@"from"]) [next setObject:@"subject" forKey:@"kind"];
    else if ([kind isEqual:@"subject"]) [next setObject:@"to" forKey:@"kind"];
    else if ([kind isEqual:@"to"]) [next setObject:@"from" forKey:@"kind"];
    return next;
}

// ============================================================================
// LMSearchTokenBar: wrap-flowing pill chips below the search field
// ============================================================================

@interface LMSearchTokenBar : NSView {
    LMMailController *controller;
    NSMutableArray *tokens;
    BOOL showAllMailScope;
    NSMutableArray *chipRects;
    NSMutableArray *prefixRects;
    NSMutableArray *removeRects;
    NSRect scopeRect;
    NSRect scopeRemoveRect;
    NSInteger hoverRemove; // -2 = scope, -1 = none, >=0 = token index
}
- (id)initWithController:(LMMailController *)owner;
- (void)setTokens:(NSArray *)list allMailScope:(BOOL)allMail;
- (CGFloat)heightForWidth:(CGFloat)width;
@end

@implementation LMSearchTokenBar

- (id)initWithController:(LMMailController *)owner {
    if (!(self = [super initWithFrame:NSZeroRect])) return nil;
    controller = owner;
    tokens = [[NSMutableArray alloc] init];
    chipRects = [[NSMutableArray alloc] init];
    prefixRects = [[NSMutableArray alloc] init];
    removeRects = [[NSMutableArray alloc] init];
    hoverRemove = -1;
    return self;
}

- (void)dealloc {
    [tokens release];
    [chipRects release];
    [prefixRects release];
    [removeRects release];
    [super dealloc];
}

- (BOOL)isFlipped { return YES; }
- (NSString *)accessibilityRole { return NSAccessibilityGroupRole; }
- (NSString *)accessibilityLabel { return @"Active search filters"; }

- (void)setTokens:(NSArray *)list allMailScope:(BOOL)allMail {
    [tokens setArray:list ?: [NSArray array]];
    showAllMailScope = allMail;
    [self setNeedsDisplay:YES];
}

- (CGFloat)layoutForWidth:(CGFloat)width {
    [chipRects removeAllObjects];
    [prefixRects removeAllObjects];
    [removeRects removeAllObjects];
    scopeRect = NSZeroRect;
    scopeRemoveRect = NSZeroRect;
    if (![tokens count] && !showAllMailScope) return 0;

    CGFloat scale = MailScale();
    CGFloat chipH = round(24.0 * scale);
    CGFloat gap = 5.0;
    CGFloat padX = 14.0;
    CGFloat maxX = MAX(padX + 80.0, width - 15.0);
    CGFloat x = padX, y = 2.0;
    CGFloat fontSize = 11.5 * scale;
    CGFloat closeW = round(18.0 * scale);

    NSDictionary *boldAttrs = [NSDictionary dictionaryWithObject:LMFont(fontSize, YES) forKey:NSFontAttributeName];
    NSDictionary *normAttrs = [NSDictionary dictionaryWithObject:LMFont(fontSize, NO) forKey:NSFontAttributeName];

    if (showAllMailScope) {
        NSString *label = @"All Mail";
        CGFloat tw = ceil([label sizeWithAttributes:boldAttrs].width);
        CGFloat cw = MIN(maxX - padX, 8.0 + tw + 4.0 + closeW + 3.0);
        scopeRect = NSMakeRect(x, y, cw, chipH);
        scopeRemoveRect = NSMakeRect(NSMaxX(scopeRect) - closeW - 2.0, y, closeW + 2.0, chipH);
        x += cw + gap;
    }

    for (NSDictionary *tok in tokens) {
        BOOL isFlag = NO;
        NSString *valText = LMSearchTokenText(tok, &isFlag);
        NSString *prefix = isFlag ? @"" : [NSString stringWithFormat:@"%@:", LMSearchKindDisplay(tok)];
        CGFloat pw = [prefix length] ? ceil([prefix sizeWithAttributes:boldAttrs].width) + 3.0 : 0.0;
        CGFloat maxValW = MAX(32.0, (maxX - padX) - (8.0 + pw + 4.0 + closeW + 3.0));
        NSString *fitVal = LMFit(valText, maxValW, normAttrs);
        CGFloat vw = ceil([fitVal sizeWithAttributes:normAttrs].width);
        CGFloat cw = MIN(maxX - padX, 8.0 + pw + vw + 4.0 + closeW + 3.0);
        if (x > padX && x + cw > maxX) {
            x = padX;
            y += chipH + gap;
        }
        NSRect cr = NSMakeRect(x, y, cw, chipH);
        NSRect pr = [prefix length] ? NSMakeRect(x, y, 8.0 + pw, chipH) : NSZeroRect;
        NSRect rr = NSMakeRect(NSMaxX(cr) - closeW - 2.0, y, closeW + 2.0, chipH);
        [chipRects addObject:[NSValue valueWithRect:cr]];
        [prefixRects addObject:[NSValue valueWithRect:pr]];
        [removeRects addObject:[NSValue valueWithRect:rr]];
        x += cw + gap;
    }
    return y + chipH + 4.0;
}

- (CGFloat)heightForWidth:(CGFloat)width {
    return [self layoutForWidth:width];
}

- (void)drawCloseIn:(NSRect)rr color:(NSColor *)col hovered:(BOOL)hovered {
    CGFloat cx = NSMidX(rr) - 1.0, cy = NSMidY(rr);
    if (hovered) {
        [[col colorWithAlphaComponent:0.16] setFill];
        [[NSBezierPath bezierPathWithOvalInRect:NSMakeRect(cx - 7.5, cy - 7.5, 15.0, 15.0)] fill];
    }
    NSBezierPath *xPath = [NSBezierPath bezierPath];
    [xPath setLineWidth:1.4];
    [xPath setLineCapStyle:NSRoundLineCapStyle];
    [xPath moveToPoint:NSMakePoint(cx - 3.0, cy - 3.0)];
    [xPath lineToPoint:NSMakePoint(cx + 3.0, cy + 3.0)];
    [xPath moveToPoint:NSMakePoint(cx + 3.0, cy - 3.0)];
    [xPath lineToPoint:NSMakePoint(cx - 3.0, cy + 3.0)];
    [col setStroke];
    [xPath stroke];
}

- (void)drawRect:(NSRect)dirty {
    NSRect b = [self bounds];
    [self layoutForWidth:NSWidth(b)];
    if (![tokens count] && !showAllMailScope) return;

    BOOL rtl = MailRTL(self);
    CGFloat scale = MailScale();
    CGFloat fontSize = 11.5 * scale;
    NSDictionary *boldAttrs = [NSDictionary dictionaryWithObject:LMFont(fontSize, YES) forKey:NSFontAttributeName];
    NSDictionary *normAttrs = [NSDictionary dictionaryWithObject:LMFont(fontSize, NO) forKey:NSFontAttributeName];
    LMPalette p = LMPaletteCurrent();

    if (showAllMailScope && !NSIsEmptyRect(scopeRect)) {
        NSRect r = LMLogicalRect(b, scopeRect, rtl);
        NSRect rr = LMLogicalRect(b, scopeRemoveRect, rtl);
        CGFloat rad = NSHeight(r) / 2.0;
        NSColor *bg = LMRawColor(LMMapFillHexForPalette(kBlueSoft, r, &p));
        NSColor *rim = LMRawColor(LMMapFillHexForPalette(kBlueBorder, r, &p));
        NSColor *fg = LMRawColor(p.accentText);
        [bg setFill];
        [[NSBezierPath bezierPathWithRoundedRect:r xRadius:rad yRadius:rad] fill];
        [rim setStroke];
        NSBezierPath *border = [NSBezierPath bezierPathWithRoundedRect:NSInsetRect(r, 0.5, 0.5) xRadius:rad - 0.5 yRadius:rad - 0.5];
        [border setLineWidth:1.0];
        [border stroke];
        NSString *label = @"All Mail";
        NSSize ts = [label sizeWithAttributes:boldAttrs];
        CGFloat tx = rtl ? (NSMaxX(r) - 8.0 - ts.width) : (NSMinX(r) + 8.0);
        LMDrawLabel(label, NSMakeRect(tx, floor(NSMidY(r) - ts.height / 2.0), ts.width + 2.0, ts.height),
                    LMFont(fontSize, YES), fg);
        [self drawCloseIn:rr color:fg hovered:(hoverRemove == -2)];
    }

    for (NSUInteger i = 0; i < [tokens count]; i++) {
        NSDictionary *tok = [tokens objectAtIndex:i];
        BOOL isDate = [[LMailString([tok objectForKey:@"kind"]) lowercaseString] isEqual:@"date"];
        BOOL isFlag = NO;
        NSString *valText = LMSearchTokenText(tok, &isFlag);
        NSString *prefix = isFlag ? @"" : [NSString stringWithFormat:@"%@:", LMSearchKindDisplay(tok)];

        NSRect cr = LMLogicalRect(b, [[chipRects objectAtIndex:i] rectValue], rtl);
        NSRect rr = LMLogicalRect(b, [[removeRects objectAtIndex:i] rectValue], rtl);
        CGFloat rad = NSHeight(cr) / 2.0;

        NSColor *bg = isDate ? [LMRawColor(p.success) colorWithAlphaComponent:p.dark ? 0.18 : 0.12]
                             : LMRawColor(LMMapFillHexForPalette(kBlueSoft, cr, &p));
        NSColor *rim = isDate ? [LMRawColor(p.success) colorWithAlphaComponent:p.dark ? 0.44 : 0.36]
                              : LMRawColor(LMMapFillHexForPalette(kBlueBorder, cr, &p));
        NSColor *prefixCol = isDate ? LMRawColor(p.success) : LMRawColor(p.accentText);
        NSColor *inkCol = LMRawColor(p.ink);

        [bg setFill];
        [[NSBezierPath bezierPathWithRoundedRect:cr xRadius:rad yRadius:rad] fill];
        [rim setStroke];
        NSBezierPath *border = [NSBezierPath bezierPathWithRoundedRect:NSInsetRect(cr, 0.5, 0.5) xRadius:rad - 0.5 yRadius:rad - 0.5];
        [border setLineWidth:1.0];
        [border stroke];

        CGFloat closeW = NSWidth(rr);
        CGFloat tx = rtl ? (NSMaxX(cr) - 8.0) : (NSMinX(cr) + 8.0);
        if ([prefix length]) {
            NSSize ps = [prefix sizeWithAttributes:boldAttrs];
            CGFloat px = rtl ? (tx - ps.width) : tx;
            LMDrawLabel(prefix, NSMakeRect(px, floor(NSMidY(cr) - ps.height / 2.0), ps.width + 2.0, ps.height),
                        LMFont(fontSize, YES), prefixCol);
            tx = rtl ? (px - 3.0) : (tx + ps.width + 3.0);
        }
        CGFloat maxValW = MAX(20.0, NSWidth(cr) - 8.0 - closeW - 4.0 - ([prefix length] ? ceil([prefix sizeWithAttributes:boldAttrs].width) + 3.0 : 0.0));
        NSString *fitVal = LMFit(valText, maxValW, normAttrs);
        NSSize vs = [fitVal sizeWithAttributes:normAttrs];
        CGFloat vx = rtl ? (tx - vs.width) : tx;
        LMDrawLabel(fitVal, NSMakeRect(vx, floor(NSMidY(cr) - vs.height / 2.0), vs.width + 2.0, vs.height),
                    LMFont(fontSize, NO), inkCol);
        [self drawCloseIn:rr color:prefixCol hovered:(hoverRemove == (NSInteger)i)];
    }
}

- (void)mouseDown:(NSEvent *)event {
    NSRect b = [self bounds];
    BOOL rtl = MailRTL(self);
    NSPoint pt = [self convertPoint:[event locationInWindow] fromView:nil];
    if (showAllMailScope && NSPointInRect(pt, LMLogicalRect(b, scopeRemoveRect, rtl))) {
        [controller searchClearScope];
        return;
    }
    for (NSUInteger i = 0; i < [tokens count]; i++) {
        NSRect rr = LMLogicalRect(b, [[removeRects objectAtIndex:i] rectValue], rtl);
        if (NSPointInRect(pt, rr)) {
            [controller searchRemoveTokenAtIndex:[NSNumber numberWithUnsignedInteger:i]];
            return;
        }
        NSRect pr = LMLogicalRect(b, [[prefixRects objectAtIndex:i] rectValue], rtl);
        if (!NSIsEmptyRect(pr) && NSPointInRect(pt, pr) && LMSearchTokenCanCycle([tokens objectAtIndex:i])) {
            [controller searchCycleTokenAtIndex:[NSNumber numberWithUnsignedInteger:i]];
            return;
        }
    }
}

- (void)mouseMoved:(NSEvent *)event {
    NSRect b = [self bounds];
    BOOL rtl = MailRTL(self);
    NSPoint pt = [self convertPoint:[event locationInWindow] fromView:nil];
    NSInteger next = -1;
    if (showAllMailScope && NSPointInRect(pt, LMLogicalRect(b, scopeRemoveRect, rtl))) next = -2;
    else {
        for (NSUInteger i = 0; i < [removeRects count]; i++) {
            if (NSPointInRect(pt, LMLogicalRect(b, [[removeRects objectAtIndex:i] rectValue], rtl))) {
                next = (NSInteger)i;
                break;
            }
        }
    }
    if (next != hoverRemove) {
        hoverRemove = next;
        [self setNeedsDisplay:YES];
    }
}

@end

// ============================================================================
// LMSearchPopover: inline scope, quick filters, date drawer, and suggestions
// ============================================================================

@interface LMSearchPopover : NSView <NSTextFieldDelegate> {
    LMMailController *controller;
    BOOL canSwitchScope;
    BOOL allMailSelected;
    NSString *originFolderName;
    BOOL allowAttachment;
    BOOL unreadOn, starredOn, attachmentOn, dateOn;
    BOOL dateDrawerOpen;
    NSString *dateError;

    NSMutableArray *suggestions;
    NSMutableArray *suggestionRects;
    NSInteger highlightedIndex;
    NSInteger hoverIndex;

    LMSegments *scopeSegments;
    NSMutableArray *quickButtons;
    NSMutableArray *dateButtons;
    NSTextField *customDateField;
    LMPill *customDateApply;

    CGFloat scopeLabelY, sectionLabelY, quickStartY, dateStartY, customY, suggStartY;
    NSString *sectionTitle, *sectionHint;
}
- (id)initWithController:(LMMailController *)owner;
- (void)configureScopeAvailable:(BOOL)available originName:(NSString *)origin allMail:(BOOL)isAll
                allowAttachment:(BOOL)canAtt unread:(BOOL)unread starred:(BOOL)starred
                     attachment:(BOOL)att dateActive:(BOOL)hasDate suggestions:(NSArray *)sugList;
- (BOOL)hasSuggestions;
- (NSInteger)highlightedIndex;
- (void)setHighlightedIndex:(NSInteger)idx;
- (NSDictionary *)highlightedSuggestion;
- (void)moveHighlightBy:(NSInteger)delta;
- (BOOL)isDateDrawerOpen;
- (void)closeDateDrawer;
- (NSTextField *)customDateField;
- (CGFloat)heightForWidth:(CGFloat)width;
- (void)layoutContent;
- (void)restyle;
@end

static NSArray *LMSearchDatePresetSpecs(void) {
    return [NSArray arrayWithObjects:
        [NSArray arrayWithObjects:@"Today", @"today", nil],
        [NSArray arrayWithObjects:@"Yesterday", @"yesterday", nil],
        [NSArray arrayWithObjects:@"Last 7 days", @"last 7 days", nil],
        [NSArray arrayWithObjects:@"Last 30 days", @"last 30 days", nil],
        [NSArray arrayWithObjects:@"This month", @"this month", nil],
        [NSArray arrayWithObjects:@"Last month", @"last month", nil],
        [NSArray arrayWithObjects:@"This year", @"this year", nil],
        nil];
}

@implementation LMSearchPopover

- (id)initWithController:(LMMailController *)owner {
    if (!(self = [super initWithFrame:NSZeroRect])) return nil;
    controller = owner;
    suggestions = [[NSMutableArray alloc] init];
    suggestionRects = [[NSMutableArray alloc] init];
    quickButtons = [[NSMutableArray alloc] init];
    dateButtons = [[NSMutableArray alloc] init];
    highlightedIndex = -1;
    hoverIndex = -1;
    originFolderName = [@"Inbox" copy];

    scopeSegments = [[[LMSegments alloc] initWithFrame:NSMakeRect(0, 0, 240, 30)
        labels:[NSArray arrayWithObjects:@"Inbox", @"All Mail", nil]
        target:self action:@selector(scopeChanged:)] autorelease];
    [scopeSegments setSegmentFont:LMFont(12.0, NO)];
    [self addSubview:scopeSegments];

    NSArray *quickDefs = [NSArray arrayWithObjects:
        [NSArray arrayWithObjects:@"From…", @"from:", nil],
        [NSArray arrayWithObjects:@"Subject…", @"subject:", nil],
        [NSArray arrayWithObjects:@"Date…", @"date", nil],
        [NSArray arrayWithObjects:@"Unread", @"unread", nil],
        [NSArray arrayWithObjects:@"Starred", @"starred", nil],
        [NSArray arrayWithObjects:@"Attachment", @"attachment", nil],
        nil];
    for (NSUInteger i = 0; i < [quickDefs count]; i++) {
        NSArray *def = [quickDefs objectAtIndex:i];
        LMPill *b = [[[LMPill alloc] initWithTitle:[def objectAtIndex:0] style:LMPillSecondary glyph:LMGNone
                                            target:self action:@selector(quickClicked:)] autorelease];
        [b setTag:(NSInteger)i];
        [quickButtons addObject:b];
        [self addSubview:b];
    }

    NSArray *dateDefs = LMSearchDatePresetSpecs();
    for (NSUInteger i = 0; i < [dateDefs count]; i++) {
        NSArray *def = [dateDefs objectAtIndex:i];
        LMPill *b = [[[LMPill alloc] initWithTitle:[def objectAtIndex:0] style:LMPillSecondary glyph:LMGNone
                                            target:self action:@selector(datePresetClicked:)] autorelease];
        [b setTag:(NSInteger)i];
        [dateButtons addObject:b];
        [self addSubview:b];
    }

    customDateField = [[[NSTextField alloc] initWithFrame:NSZeroRect] autorelease];
    [customDateField setFont:LMFont(12.0, NO)];
    [[customDateField cell] setPlaceholderString:@"3/19/2026 or Nov 2026"];
    [customDateField setDelegate:self];
    [self addSubview:customDateField];

    customDateApply = [[[LMPill alloc] initWithTitle:@"Apply" style:LMPillPrimary glyph:LMGNone
                                              target:self action:@selector(applyCustomDate:)] autorelease];
    [self addSubview:customDateApply];

    [self restyle];
    return self;
}

- (void)dealloc {
    [originFolderName release];
    [dateError release];
    [suggestions release];
    [suggestionRects release];
    [quickButtons release];
    [dateButtons release];
    [sectionTitle release];
    [sectionHint release];
    [super dealloc];
}

- (BOOL)isFlipped { return YES; }
- (NSString *)accessibilityRole { return NSAccessibilityGroupRole; }
- (NSString *)accessibilityLabel { return @"Search filters"; }
- (BOOL)lumenBlocksScrollMomentum { return YES; }
- (BOOL)hasSuggestions { return [suggestions count] > 0; }
- (NSInteger)highlightedIndex { return highlightedIndex; }
- (BOOL)isDateDrawerOpen { return dateDrawerOpen; }
- (NSTextField *)customDateField { return customDateField; }

- (void)setHighlightedIndex:(NSInteger)idx {
    if (idx < 0 || idx >= (NSInteger)[suggestions count]) highlightedIndex = -1;
    else highlightedIndex = idx;
    [self setNeedsDisplay:YES];
}

- (NSDictionary *)highlightedSuggestion {
    if (highlightedIndex < 0 || highlightedIndex >= (NSInteger)[suggestions count]) return nil;
    return [suggestions objectAtIndex:(NSUInteger)highlightedIndex];
}

- (void)moveHighlightBy:(NSInteger)delta {
    NSInteger count = (NSInteger)[suggestions count];
    if (count <= 0) { highlightedIndex = -1; return; }
    if (highlightedIndex < 0) highlightedIndex = delta > 0 ? 0 : count - 1;
    else highlightedIndex = (highlightedIndex + delta + count) % count;
    [self setNeedsDisplay:YES];
}

- (void)closeDateDrawer {
    dateDrawerOpen = NO;
    [dateError release]; dateError = nil;
    [self layoutContent];
    [controller layoutAll];
}

- (void)restyle {
    LMPalette p = LMPaletteCurrent();
    [customDateField setDrawsBackground:YES];
    [customDateField setBackgroundColor:LMRawColor(p.controlBg)];
    [customDateField setTextColor:LMRawColor(p.ink)];
    LMSyncTextFieldEditor(customDateField);
    [self setNeedsDisplay:YES];
}

- (void)configureScopeAvailable:(BOOL)available originName:(NSString *)origin allMail:(BOOL)isAll
                allowAttachment:(BOOL)canAtt unread:(BOOL)unread starred:(BOOL)starred
                     attachment:(BOOL)att dateActive:(BOOL)hasDate suggestions:(NSArray *)sugList {
    canSwitchScope = available;
    allMailSelected = isAll;
    NSString *nextOrigin = [origin length] ? origin : @"Inbox";
    if (![originFolderName isEqual:nextOrigin]) {
        [originFolderName release];
        originFolderName = [nextOrigin copy];
        [[scopeSegments buttonAtIndex:0] setTitle:originFolderName];
        [scopeSegments setNeedsDisplay:YES];
    }
    allowAttachment = canAtt;
    unreadOn = unread;
    starredOn = starred;
    attachmentOn = att;
    dateOn = hasDate;
    [suggestions setArray:sugList ?: [NSArray array]];
    if ([suggestions count] > 0) dateDrawerOpen = NO;
    if (highlightedIndex >= (NSInteger)[suggestions count]) highlightedIndex = -1;
    hoverIndex = -1;
    [self layoutContent];
}

- (CGFloat)computeLayoutForWidth:(CGFloat)width apply:(BOOL)apply {
    CGFloat scale = MailScale();
    BOOL rtl = MailRTL(self);
    CGFloat pad = 10.0;
    CGFloat innerW = MAX(180.0, width - pad * 2.0);
    CGFloat y = pad;

    if (canSwitchScope) {
        scopeLabelY = y;
        y += round(17.0 * scale);
        CGFloat segH = round(30.0 * scale);
        if (apply) {
            [scopeSegments setSegmentFont:LMFont(12.0 * scale, NO)];
            [scopeSegments setSelectedIndex:allMailSelected ? 1 : 0];
            [scopeSegments setFrame:NSMakeRect(pad, y, innerW, segH)];
            [scopeSegments setHidden:NO];
        }
        y += segH + 10.0;
    } else if (apply) {
        [scopeSegments setHidden:YES];
    }

    sectionLabelY = y;
    [sectionTitle release];
    [sectionHint release];
    if ([suggestions count] > 0) {
        sectionTitle = [@"SMART FILTERS" retain];
        sectionHint = [@"Arrows + Enter" retain];
        y += round(18.0 * scale);
        suggStartY = y;
        if (apply) [suggestionRects removeAllObjects];
        CGFloat rowH = round(30.0 * scale);
        for (NSUInteger i = 0; i < [suggestions count]; i++) {
            NSRect r = NSMakeRect(pad, y, innerW, rowH);
            if (apply) [suggestionRects addObject:[NSValue valueWithRect:r]];
            y += rowH + 2.0;
        }
        y += pad - 2.0;
        if (apply) {
            for (LMPill *b in quickButtons) [b setHidden:YES];
            for (LMPill *b in dateButtons) [b setHidden:YES];
            [customDateField setHidden:YES];
            [customDateApply setHidden:YES];
        }
        return y;
    }

    sectionTitle = [@"QUICK FILTERS" retain];
    sectionHint = [@"or type dates, from:, subject:" retain];
    y += round(19.0 * scale);
    quickStartY = y;
    CGFloat pillH = round(26.0 * scale);
    CGFloat gap = 6.0;
    CGFloat px = pad;
    for (NSUInteger i = 0; i < [quickButtons count]; i++) {
        LMPill *b = [quickButtons objectAtIndex:i];
        BOOL hidden = (i == 5 && !allowAttachment);
        if (hidden) {
            if (apply) [b setHidden:YES];
            continue;
        }
        NSString *title = [b title];
        CGFloat bw = ceil(LMTextWidth(title, 11.5 * scale, NO)) + 20.0;
        if (px > pad && px + bw > width - pad) {
            px = pad;
            y += pillH + gap;
        }
        if (apply) {
            BOOL active = (i == 2 && (dateDrawerOpen || dateOn)) ||
                          (i == 3 && unreadOn) ||
                          (i == 4 && starredOn) ||
                          (i == 5 && attachmentOn);
            [b setStyle:active ? LMPillActive : LMPillSecondary];
            [b setFrame:LMLogicalRect(NSMakeRect(0, 0, width, 10), NSMakeRect(px, y, bw, pillH), rtl)];
            [b setHidden:NO];
        }
        px += bw + gap;
    }
    y += pillH;

    if (dateDrawerOpen) {
        y += 9.0;
        dateStartY = y;
        y += 8.0;
        px = pad;
        for (NSUInteger i = 0; i < [dateButtons count]; i++) {
            LMPill *b = [dateButtons objectAtIndex:i];
            CGFloat bw = ceil(LMTextWidth([b title], 11.5 * scale, NO)) + 18.0;
            if (px > pad && px + bw > width - pad) {
                px = pad;
                y += pillH + gap;
            }
            if (apply) {
                [b setFrame:LMLogicalRect(NSMakeRect(0, 0, width, 10), NSMakeRect(px, y, bw, pillH), rtl)];
                [b setHidden:NO];
            }
            px += bw + gap;
        }
        y += pillH + 10.0;
        customY = y + round(16.0 * scale);
        CGFloat fieldH = round(28.0 * scale);
        CGFloat applyW = 64.0;
        if (apply) {
            [customDateField setFont:LMFont(12.0 * scale, NO)];
            [customDateField setFrame:LMLogicalRect(NSMakeRect(0, 0, width, 10), NSMakeRect(pad, customY, MAX(80.0, innerW - applyW - 6.0), fieldH), rtl)];
            [customDateField setHidden:NO];
            [customDateApply setFrame:LMLogicalRect(NSMakeRect(0, 0, width, 10), NSMakeRect(width - pad - applyW, customY, applyW, fieldH), rtl)];
            [customDateApply setHidden:NO];
        }
        y = customY + fieldH;
        if ([dateError length]) y += round(17.0 * scale);
    } else if (apply) {
        for (LMPill *b in dateButtons) [b setHidden:YES];
        [customDateField setHidden:YES];
        [customDateApply setHidden:YES];
    }

    return y + pad;
}

- (CGFloat)heightForWidth:(CGFloat)width {
    return [self computeLayoutForWidth:width apply:NO];
}

- (void)layoutContent {
    [self computeLayoutForWidth:NSWidth([self bounds]) apply:YES];
    [self setNeedsDisplay:YES];
}

- (void)drawRect:(NSRect)dirty {
    NSRect b = [self bounds];
    BOOL rtl = MailRTL(self);
    CGFloat scale = MailScale();
    LMPalette p = LMPaletteCurrent();

    // Shadowed raised popover card
    LMFill(b, kHairStrong, LMRadiusOverlay);
    LMFill(NSInsetRect(b, 1, 1), kWhite, LMRadiusOverlay - 1);

    CGFloat pad = 10.0;
    CGFloat innerW = NSWidth(b) - pad * 2.0;
    NSFont *capFont = LMFont(10.5 * scale, YES);
    NSFont *hintFont = LMFont(10.5 * scale, NO);
    NSColor *mutedCol = LMRawColor(p.muted);

    if (canSwitchScope) {
        NSRect lr = LMLogicalRect(b, NSMakeRect(pad + 2, scopeLabelY, innerW - 4, round(15 * scale)), rtl);
        LMDrawLabel(@"SEARCH IN", lr, capFont, mutedCol);
        NSString *escHint = @"Esc closes · Enter searches";
        CGFloat hw = ceil([escHint sizeWithAttributes:[NSDictionary dictionaryWithObject:hintFont forKey:NSFontAttributeName]].width);
        NSRect hr = LMLogicalRect(b, NSMakeRect(NSWidth(b) - pad - hw - 2, scopeLabelY, hw + 2, round(15 * scale)), rtl);
        if (innerW > hw + 100) LMDrawLabel(escHint, hr, hintFont, mutedCol);
    }

    if ([sectionTitle length]) {
        NSRect lr = LMLogicalRect(b, NSMakeRect(pad + 2, sectionLabelY, innerW - 4, round(15 * scale)), rtl);
        LMDrawLabel(sectionTitle, lr, capFont, mutedCol);
        if ([sectionHint length]) {
            CGFloat hw = ceil([sectionHint sizeWithAttributes:[NSDictionary dictionaryWithObject:hintFont forKey:NSFontAttributeName]].width);
            NSRect hr = LMLogicalRect(b, NSMakeRect(NSWidth(b) - pad - hw - 2, sectionLabelY, hw + 2, round(15 * scale)), rtl);
            if (innerW > hw + 105) LMDrawLabel(sectionHint, hr, hintFont, mutedCol);
        }
    }

    if ([suggestions count] > 0) {
        NSDictionary *badgeAttrs = [NSDictionary dictionaryWithObject:LMFont(10.5 * scale, YES) forKey:NSFontAttributeName];
        NSDictionary *textAttrs = [NSDictionary dictionaryWithObject:LMFont(12.0 * scale, YES) forKey:NSFontAttributeName];
        NSDictionary *subAttrs = [NSDictionary dictionaryWithObject:LMFont(11.0 * scale, NO) forKey:NSFontAttributeName];

        for (NSUInteger i = 0; i < [suggestions count] && i < [suggestionRects count]; i++) {
            NSDictionary *sug = [suggestions objectAtIndex:i];
            NSRect r = LMLogicalRect(b, [[suggestionRects objectAtIndex:i] rectValue], rtl);
            if ((NSInteger)i == highlightedIndex || (NSInteger)i == hoverIndex) {
                NSColor *sel = [LMRawColor(p.accentText) colorWithAlphaComponent:p.dark ? 0.18 : 0.12];
                [sel setFill];
                [[NSBezierPath bezierPathWithRoundedRect:r xRadius:8.0 yRadius:8.0] fill];
            }
            NSString *badge = LMailString([sug objectForKey:@"badge"]);
            BOOL isDate = LMailBool([sug objectForKey:@"isDate"]);
            NSString *title = LMailString([sug objectForKey:@"label"]);
            NSString *sub = LMailString([sug objectForKey:@"sub"]);

            CGFloat badgeW = ceil([badge sizeWithAttributes:badgeAttrs].width) + 12.0;
            CGFloat badgeH = round(18.0 * scale);
            NSRect br = NSMakeRect(rtl ? (NSMaxX(r) - 7.0 - badgeW) : (NSMinX(r) + 7.0),
                                   floor(NSMidY(r) - badgeH / 2.0), badgeW, badgeH);
            NSColor *bBg = isDate ? [LMRawColor(p.success) colorWithAlphaComponent:p.dark ? 0.20 : 0.13]
                                  : [LMRawColor(p.accentText) colorWithAlphaComponent:p.dark ? 0.18 : 0.11];
            NSColor *bFg = isDate ? LMRawColor(p.success) : LMRawColor(p.accentText);
            [bBg setFill];
            [[NSBezierPath bezierPathWithRoundedRect:br xRadius:5.0 yRadius:5.0] fill];
            NSSize bts = [badge sizeWithAttributes:badgeAttrs];
            LMDrawLabel(badge, NSMakeRect(floor(NSMidX(br) - bts.width / 2.0), floor(NSMidY(br) - bts.height / 2.0), bts.width + 2.0, bts.height),
                        LMFont(10.5 * scale, YES), bFg);

            CGFloat avail = MAX(40.0, NSWidth(r) - badgeW - 28.0);
            CGFloat fullTitleW = ceil([title sizeWithAttributes:textAttrs].width) + 2.0;
            CGFloat fullSubW = [sub length] ? ceil([sub sizeWithAttributes:subAttrs].width) + 2.0 : 0.0;
            CGFloat subW = 0.0;
            if (fullSubW > 0) {
                if (fullTitleW + 10.0 + fullSubW <= avail) subW = fullSubW;
                else subW = MIN(fullSubW, MAX(avail - MIN(fullTitleW, avail * 0.48) - 10.0, avail * 0.36));
            }
            CGFloat titleMax = MAX(32.0, avail - subW - (subW > 0 ? 10.0 : 0.0));
            NSString *fitTitle = LMFit(title, titleMax, textAttrs);
            NSSize tts = [fitTitle sizeWithAttributes:textAttrs];
            CGFloat tx = rtl ? (NSMinX(br) - 8.0 - tts.width) : (NSMaxX(br) + 8.0);
            LMDrawLabel(fitTitle, NSMakeRect(tx, floor(NSMidY(r) - tts.height / 2.0), tts.width + 2.0, tts.height),
                        LMFont(12.0 * scale, YES), LMRawColor(p.ink));

            if (subW > 8.0) {
                NSString *fitSub = LMFit(sub, subW, subAttrs);
                NSSize sts = [fitSub sizeWithAttributes:subAttrs];
                CGFloat sx = rtl ? (NSMinX(r) + 8.0) : (NSMaxX(r) - 8.0 - sts.width);
                LMDrawLabel(fitSub, NSMakeRect(sx, floor(NSMidY(r) - sts.height / 2.0), sts.width + 2.0, sts.height),
                            LMFont(11.0 * scale, NO), mutedCol);
            }
        }
        return;
    }

    if (dateDrawerOpen) {
        LMLine(pad, dateStartY, NSWidth(b) - pad, dateStartY, kHair, 1.0);
        CGFloat capY = customY - round(15.0 * scale);
        NSRect cr = LMLogicalRect(b, NSMakeRect(pad + 2, capY, innerW - 4, round(14 * scale)), rtl);
        LMDrawLabel(@"SPECIFIC DATE (E.G. 3/19/2026 OR NOV 2026)", cr, LMFont(9.5 * scale, YES), mutedCol);
        if ([dateError length]) {
            CGFloat errY = customY + round(28.0 * scale) + 3.0;
            NSRect er = LMLogicalRect(b, NSMakeRect(pad + 2, errY, innerW - 4, round(15 * scale)), rtl);
            LMDrawLabel(dateError, er, hintFont, LMRawColor(p.critical));
        }
    }
}

- (void)scopeChanged:(LMSegments *)sender {
    [controller searchSetScopeAll:[NSNumber numberWithBool:[sender selectedIndex] == 1]];
}

- (void)quickClicked:(LMPill *)sender {
    NSInteger tag = [sender tag];
    if (tag == 0) [controller searchInsertPrefix:@"from:"];
    else if (tag == 1) [controller searchInsertPrefix:@"subject:"];
    else if (tag == 2) {
        dateDrawerOpen = !dateDrawerOpen;
        [dateError release]; dateError = nil;
        [self layoutContent];
        [controller layoutAll];
    } else if (tag == 3) {
        [controller searchToggleFlag:[NSArray arrayWithObjects:@"is", @"unread", nil]];
    } else if (tag == 4) {
        [controller searchToggleFlag:[NSArray arrayWithObjects:@"is", @"starred", nil]];
    } else if (tag == 5) {
        [controller searchToggleFlag:[NSArray arrayWithObjects:@"has", @"attachment", nil]];
    }
}

- (void)datePresetClicked:(LMPill *)sender {
    NSArray *defs = LMSearchDatePresetSpecs();
    NSInteger tag = [sender tag];
    if (tag < 0 || tag >= (NSInteger)[defs count]) return;
    NSString *phrase = [[defs objectAtIndex:(NSUInteger)tag] objectAtIndex:1];
    NSDictionary *tok = LMailParseDatePhrase(phrase, [NSDate date]);
    if (tok) {
        dateDrawerOpen = NO;
        [dateError release]; dateError = nil;
        [controller searchApplyDateToken:tok];
    }
}

- (void)applyCustomDate:(id)sender {
    NSString *raw = [customDateField stringValue];
    NSDictionary *tok = LMailParseDatePhrase(raw, [NSDate date]);
    if (!tok) {
        [dateError release];
        dateError = [@"Try 3/19/2026, Nov 2026, or last month." retain];
        [self layoutContent];
        [controller layoutAll];
        return;
    }
    [customDateField setStringValue:@""];
    dateDrawerOpen = NO;
    [dateError release]; dateError = nil;
    [controller searchApplyDateToken:tok];
}

- (void)controlTextDidChange:(NSNotification *)n {
    if ([n object] == customDateField && [dateError length]) {
        [dateError release]; dateError = nil;
        [self layoutContent];
        [controller layoutAll];
    }
}

- (BOOL)control:(NSControl *)control textView:(NSTextView *)tv doCommandBySelector:(SEL)command {
    if (control == customDateField && sel_isEqual(command, @selector(insertNewline:))) {
        [self applyCustomDate:nil];
        return YES;
    }
    if (control == customDateField && sel_isEqual(command, @selector(cancelOperation:))) {
        [self closeDateDrawer];
        [controller focusSearch:nil];
        return YES;
    }
    return NO;
}

- (void)mouseDown:(NSEvent *)event {
    if (![suggestions count]) return;
    NSRect b = [self bounds];
    BOOL rtl = MailRTL(self);
    NSPoint pt = [self convertPoint:[event locationInWindow] fromView:nil];
    for (NSUInteger i = 0; i < [suggestionRects count] && i < [suggestions count]; i++) {
        NSRect r = LMLogicalRect(b, [[suggestionRects objectAtIndex:i] rectValue], rtl);
        if (NSPointInRect(pt, r)) {
            [controller searchApplySuggestion:[suggestions objectAtIndex:i]];
            return;
        }
    }
}

- (void)mouseMoved:(NSEvent *)event {
    if (![suggestions count]) return;
    NSRect b = [self bounds];
    BOOL rtl = MailRTL(self);
    NSPoint pt = [self convertPoint:[event locationInWindow] fromView:nil];
    NSInteger next = -1;
    for (NSUInteger i = 0; i < [suggestionRects count]; i++) {
        if (NSPointInRect(pt, LMLogicalRect(b, [[suggestionRects objectAtIndex:i] rectValue], rtl))) {
            next = (NSInteger)i;
            break;
        }
    }
    if (next != hoverIndex) {
        hoverIndex = next;
        [self setNeedsDisplay:YES];
    }
}

- (void)scrollWheel:(NSEvent *)event { (void)event; }
- (void)rightMouseDown:(NSEvent *)event { (void)event; }
- (void)otherMouseDown:(NSEvent *)event { (void)event; }

@end
