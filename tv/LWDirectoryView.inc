// SPDX-License-Identifier: GPL-2.0-or-later
// Public Channel Directory & Starter Catalog Views for Lumen Watch.

static NSUInteger LWCatalogBadgeIndex(LWCatalogEntry *entry) {
    NSString *key = [entry entryId];
    if (![key length]) key = [entry name] ?: @"";
    const char *utf8 = [key UTF8String];
    if (!utf8) return 0;
    unsigned long long hash = 14695981039346656037ULL;
    for (const unsigned char *p = (const unsigned char *)utf8; *p; p++) {
        hash ^= (unsigned long long)(*p);
        hash *= 1099511628211ULL;
    }
    return (NSUInteger)(hash % 8ULL);
}

static NSString *LWCatalogMonogram(LWCatalogEntry *entry) {
    NSString *ident = [[entry entryId] lowercaseString] ?: @"";
    NSString *title = [[entry name] lowercaseString] ?: @"";

    if ([ident rangeOfString:@"usa"].location != NSNotFound ||
        [ident isEqualToString:@"us"] ||
        [ident hasSuffix:@"-us"] ||
        [title rangeOfString:@"united states"].location != NSNotFound ||
        [title rangeOfString:@"usa"].location != NSNotFound) {
        return @"US";
    }
    if ([ident isEqualToString:@"ca"] || [ident hasSuffix:@"-ca"] ||
        [ident rangeOfString:@"canada"].location != NSNotFound ||
        [title rangeOfString:@"canada"].location != NSNotFound) {
        return @"CA";
    }
    if ([ident isEqualToString:@"uk"] || [ident hasSuffix:@"-uk"] ||
        [ident rangeOfString:@"united-kingdom"].location != NSNotFound ||
        [title rangeOfString:@"united kingdom"].location != NSNotFound ||
        [title rangeOfString:@"uk "].location != NSNotFound ||
        [title isEqualToString:@"uk"]) {
        return @"UK";
    }
    if ([ident rangeOfString:@"global"].location != NSNotFound ||
        [ident rangeOfString:@"intl"].location != NSNotFound ||
        [title rangeOfString:@"global"].location != NSNotFound ||
        [title rangeOfString:@"international"].location != NSNotFound) {
        return @"GL";
    }
    if ([ident rangeOfString:@"science"].location != NSNotFound ||
        [title rangeOfString:@"science"].location != NSNotFound) {
        return @"SC";
    }
    if ([ident rangeOfString:@"news"].location != NSNotFound ||
        [title rangeOfString:@"news"].location != NSNotFound) {
        return @"NW";
    }
    if ([ident rangeOfString:@"doc"].location != NSNotFound ||
        [title rangeOfString:@"documentary"].location != NSNotFound) {
        return @"DC";
    }
    if ([ident rangeOfString:@"weather"].location != NSNotFound ||
        [title rangeOfString:@"weather"].location != NSNotFound) {
        return @"WX";
    }
    if ([ident rangeOfString:@"movie"].location != NSNotFound ||
        [title rangeOfString:@"movie"].location != NSNotFound ||
        [title rangeOfString:@"film"].location != NSNotFound) {
        return @"MV";
    }
    if ([ident rangeOfString:@"music"].location != NSNotFound ||
        [title rangeOfString:@"music"].location != NSNotFound) {
        return @"MU";
    }
    if ([ident rangeOfString:@"classic"].location != NSNotFound ||
        [title rangeOfString:@"classic"].location != NSNotFound) {
        return @"CL";
    }
    if ([ident rangeOfString:@"sport"].location != NSNotFound ||
        [title rangeOfString:@"sport"].location != NSNotFound) {
        return @"SP";
    }
    if ([ident rangeOfString:@"edu"].location != NSNotFound ||
        [title rangeOfString:@"education"].location != NSNotFound) {
        return @"ED";
    }

    NSString *raw = [[entry name] stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    if (![raw length]) return @"TV";
    NSArray *words = [raw componentsSeparatedByCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    NSMutableArray *tokens = [NSMutableArray array];
    NSCharacterSet *alnum = [NSCharacterSet alphanumericCharacterSet];
    for (NSString *w in words) {
        NSMutableString *clean = [NSMutableString string];
        for (NSUInteger i = 0; i < [w length]; i++) {
            unichar c = [w characterAtIndex:i];
            if ([alnum characterIsMember:c]) [clean appendFormat:@"%C", c];
        }
        if ([clean length]) [tokens addObject:clean];
    }
    if ([tokens count] >= 2) {
        NSString *w0 = [tokens objectAtIndex:0];
        NSString *w1 = [tokens objectAtIndex:1];
        return [[NSString stringWithFormat:@"%C%C",
            [w0 characterAtIndex:0], [w1 characterAtIndex:0]] uppercaseString];
    }
    if ([tokens count] == 1) {
        NSString *w0 = [tokens objectAtIndex:0];
        return [[w0 substringToIndex:([w0 length] >= 2 ? 2 : 1)] uppercaseString];
    }
    return @"TV";
}

// =====================================================================
// Shared Flipped Catalog List (used by both Starter View and Directory Sheet)
// =====================================================================

static const CGFloat kLWCatalogSectionHeaderHeight = 28.0;
static const CGFloat kLWCatalogRowHeight = 58.0;

@interface LWCatalogListDocumentView : LMRowList {
@public
    LWWatchController *controller; // non-owning
    NSArray *entries;
    NSUInteger regionalCount;
    NSUInteger topicCount;
    NSUInteger hoverActionRow;
    BOOL useControlSurface;
}
- (void)reloadEntries;
- (void)resizeToWidth:(CGFloat)width minHeight:(CGFloat)minHeight;
- (LWCatalogEntry *)focusedEntry;
@end

@implementation LWCatalogListDocumentView

- (id)initWithFrame:(NSRect)frame {
    if ((self = [super initWithFrame:frame])) {
        entries = [[NSArray alloc] init];
        hoverActionRow = NSNotFound;
        [self setTracksHoveredRow:YES];
    }
    return self;
}

- (void)dealloc {
    [entries release];
    [super dealloc];
}

- (BOOL)becomeFirstResponder {
    if ([rowSelection focusIndex] == NSNotFound && [entries count] > 0) {
        [rowSelection focusIndex:0];
        LMAccessibilityCollectionDidChange(self);
    }
    [self setNeedsDisplay:YES];
    return YES;
}

- (NSString *)accessibilityRole {
    return NSAccessibilityListRole;
}

- (NSString *)accessibilityLabel {
    NSUInteger idx = [rowSelection focusIndex];
    if (idx != NSNotFound && idx < [entries count]) {
        NSString *rowLabel = [self lumenAccessibilityLabelAtIndex:idx];
        if ([rowLabel length]) return rowLabel;
    }
    return @"Public Channel Directory";
}

- (NSString *)lumenAccessibilityLabelAtIndex:(NSUInteger)i {
    if (i >= [entries count]) return nil;
    LWCatalogEntry *entry = [entries objectAtIndex:i];
    LWSource *src = controller ? [controller->library sourceForId:[entry entryId]] : nil;
    NSString *status = @"Not added";
    if (src) {
        if (controller && [controller->fetcher isFetching] && [src channelCount] == 0) {
            status = @"Loading";
        } else {
            status = @"Added";
        }
    }
    return [NSString stringWithFormat:@"%@, %@%@, %@",
        [entry name] ?: @"Channel Pack",
        [entry summary] ?: @"",
        [entry hasProgramGuide] ? @", includes program guide" : @"",
        status];
}

- (LWCatalogEntry *)focusedEntry {
    NSUInteger idx = [rowSelection focusIndex];
    if (idx != NSNotFound && idx < [entries count]) {
        return [entries objectAtIndex:idx];
    }
    return nil;
}

- (void)reloadEntries {
    NSArray *reg = [LWPublicCatalog regionalEntries] ?: [NSArray array];
    NSArray *top = [LWPublicCatalog topicEntries] ?: [NSArray array];
    NSMutableArray *combined = [NSMutableArray arrayWithCapacity:[reg count] + [top count]];
    if ([reg count] == 0 && [top count] == 0) {
        NSArray *all = [LWPublicCatalog allEntries] ?: [NSArray array];
        [combined addObjectsFromArray:all];
        regionalCount = [all count];
        topicCount = 0;
    } else {
        [combined addObjectsFromArray:reg];
        [combined addObjectsFromArray:top];
        regionalCount = [reg count];
        topicCount = [top count];
    }

    [entries release];
    entries = [combined copy];

    NSMutableArray *keys = [NSMutableArray arrayWithCapacity:[entries count]];
    for (LWCatalogEntry *e in entries) {
        [keys addObject:[e entryId] ?: @""];
    }

    NSString *focusedKey = [rowSelection focusedKey];
    NSString *selKey = (focusedKey && [keys containsObject:focusedKey]) ? focusedKey : nil;
    [self publishRows:keys selected:selKey];
    [self setNeedsDisplay:YES];
}

- (void)resizeToWidth:(CGFloat)width minHeight:(CGFloat)minHeight {
    CGFloat totalH = LMSpace2;
    if (regionalCount > 0) totalH += kLWCatalogSectionHeaderHeight;
    if (topicCount > 0) totalH += kLWCatalogSectionHeaderHeight;
    totalH += [entries count] * kLWCatalogRowHeight + LMSpace2;
    [self setFrameSize:NSMakeSize(MAX(100.0, width), MAX(0.0, MAX(minHeight, totalH)))];
}

- (NSRect)rectForRow:(NSUInteger)i {
    if (i >= [entries count]) return NSZeroRect;
    CGFloat y = LMSpace2;
    if (regionalCount > 0) y += kLWCatalogSectionHeaderHeight;
    if (i >= regionalCount && topicCount > 0) y += kLWCatalogSectionHeaderHeight;
    y += i * kLWCatalogRowHeight;
    return NSMakeRect(LMSpace2, y, MAX(1.0, NSWidth([self bounds]) - 2.0 * LMSpace2), kLWCatalogRowHeight);
}

- (NSRect)actionRectForRow:(NSUInteger)i {
    NSRect r = [self rectForRow:i];
    if (NSIsEmptyRect(r)) return NSZeroRect;
    CGFloat w = 88.0;
    CGFloat h = 30.0;
    CGFloat x = MAX(NSMinX(r), NSMaxX(r) - LMSpace3 - w);
    CGFloat y = round(NSMinY(r) + (NSHeight(r) - h) * 0.5);
    return NSMakeRect(x, y, w, h);
}

- (BOOL)selectRow:(NSUInteger)i {
    if (i == NSNotFound) {
        [self publishRows:[rowSelection keys] selected:nil];
        return YES;
    }
    if (i >= [entries count]) return NO;
    LWCatalogEntry *entry = [entries objectAtIndex:i];
    [self publishRows:[rowSelection keys] selected:[entry entryId]];
    NSAccessibilityPostNotification(self, NSAccessibilityValueChangedNotification);
    return YES;
}

- (BOOL)activateRow:(NSUInteger)i {
    if (i >= [entries count]) return NO;
    [self selectRow:i];
    [controller toggleCatalogEntry:[entries objectAtIndex:i]];
    return YES;
}

- (void)updateActionHoverFromEvent:(NSEvent *)event {
    NSPoint pt = [self convertPoint:[event locationInWindow] fromView:nil];
    NSUInteger found = NSNotFound;
    for (NSUInteger i = 0; i < [entries count]; i++) {
        if (NSPointInRect(pt, [self actionRectForRow:i])) {
            found = i;
            break;
        }
    }
    if (found != hoverActionRow) {
        hoverActionRow = found;
        [self setNeedsDisplay:YES];
    }
}

- (void)mouseEntered:(NSEvent *)event {
    [super mouseEntered:event];
    [self updateActionHoverFromEvent:event];
}

- (void)mouseMoved:(NSEvent *)event {
    [super mouseMoved:event];
    [self updateActionHoverFromEvent:event];
}

- (void)mouseExited:(NSEvent *)event {
    [super mouseExited:event];
    if (hoverActionRow != NSNotFound) {
        hoverActionRow = NSNotFound;
        [self setNeedsDisplay:YES];
    }
}

- (void)mouseDown:(NSEvent *)event {
    if (!controller) return;
    NSPoint p = [self convertPoint:[event locationInWindow] fromView:nil];
    for (NSUInteger i = 0; i < [entries count]; i++) {
        NSRect r = [self rectForRow:i];
        if (!NSPointInRect(p, r)) continue;
        [self lumenAccessibilityFocusAtIndex:i];
        [self selectRow:i];
        if (NSPointInRect(p, [self actionRectForRow:i]) || [event clickCount] >= 2) {
            [controller toggleCatalogEntry:[entries objectAtIndex:i]];
        }
        return;
    }
}

- (void)keyDown:(NSEvent *)event {
    NSString *chars = [event charactersIgnoringModifiers];
    NSUInteger mods = [event modifierFlags];
    if (!(mods & (NSCommandKeyMask | NSAlternateKeyMask)) && [chars isEqualToString:@" "]) {
        if (![event isARepeat]) {
            NSUInteger idx = [rowSelection focusIndex];
            if (idx == NSNotFound && [entries count] > 0) {
                idx = 0;
                [self lumenAccessibilityFocusAtIndex:0];
            }
            if (idx != NSNotFound && idx < [entries count]) {
                [self activateRow:idx];
            }
        }
        return;
    }
    [super keyDown:event];
}

- (void)drawCenteredText:(NSString *)text inRect:(NSRect)rect font:(NSFont *)font color:(NSColor *)color {
    if (![text length] || NSIsEmptyRect(rect)) return;
    NSDictionary *attrs = [NSDictionary dictionaryWithObjectsAndKeys:
        font, NSFontAttributeName,
        color, NSForegroundColorAttributeName, nil];
    NSSize sz = [text sizeWithAttributes:attrs];
    NSPoint pt = NSMakePoint(round(NSMidX(rect) - sz.width * 0.5),
                             round(NSMidY(rect) - sz.height * 0.5));
    [text drawAtPoint:pt withAttributes:attrs];
}

- (void)drawRect:(NSRect)dirty {
    LMPalette p = LMPaletteCurrent();
    [LMRawColor(useControlSurface ? p.controlBg : p.canvas) setFill];
    NSRectFill(dirty);

    CGFloat headerX = LMSpace2 + LMSpace3;
    CGFloat headerW = MAX(40.0, NSWidth([self bounds]) - 2.0 * headerX);
    if (regionalCount > 0 && [entries count] > 0) {
        NSRect r0 = [self rectForRow:0];
        LMDrawLabel(@"Regional Lineups",
                    NSMakeRect(headerX, NSMinY(r0) - 22.0, headerW, 18.0),
                    LMFont(LMTypeCaptionSize, YES),
                    LMRawColor(p.mutedStrong));
    }
    if (topicCount > 0 && regionalCount < [entries count]) {
        NSRect rt = [self rectForRow:regionalCount];
        LMDrawLabel(@"Topic Channels",
                    NSMakeRect(headerX, NSMinY(rt) - 22.0, headerW, 18.0),
                    LMFont(LMTypeCaptionSize, YES),
                    LMRawColor(p.mutedStrong));
    }

    for (NSUInteger i = 0; i < [entries count]; i++) {
        NSRect r = [self rectForRow:i];
        if (!NSIntersectsRect(dirty, r)) continue;

        [self drawSelectionForRow:i inRect:NSInsetRect(r, 0.0, 1.0)];

        LWCatalogEntry *entry = [entries objectAtIndex:i];
        LWSource *src = controller ? [controller->library sourceForId:[entry entryId]] : nil;
        BOOL isFetching = (controller && [controller->fetcher isFetching]);
        BOOL isLoading = (src != nil && isFetching && [src channelCount] == 0);
        BOOL isAdded = (src != nil && !isLoading);

        // Leading 30x30 rounded squircle emblem
        NSRect badgeRect = NSMakeRect(NSMinX(r) + LMSpace3,
                                      round(NSMinY(r) + (NSHeight(r) - 30.0) * 0.5),
                                      30.0, 30.0);
        NSBezierPath *badgePath = [NSBezierPath bezierPathWithRoundedRect:badgeRect xRadius:7.0 yRadius:7.0];
        [LMRawColor(LWChannelBadgeHex(LWCatalogBadgeIndex(entry))) setFill];
        [badgePath fill];
        [self drawCenteredText:LWCatalogMonogram(entry)
                        inRect:badgeRect
                          font:LMFont(12.0, YES)
                         color:[NSColor whiteColor]];

        // Trailing 88x30 interactive pill
        NSRect actionRect = [self actionRectForRow:i];
        BOOL hoveringAction = (hoverActionRow == i);
        NSBezierPath *actionPath = [NSBezierPath bezierPathWithRoundedRect:NSInsetRect(actionRect, 0.5, 0.5)
                                                                   xRadius:LMRadiusControl
                                                                   yRadius:LMRadiusControl];
        if (!src) {
            unsigned int bgHex = hoveringAction ? p.accentSoft : p.controlBg;
            [LMRawColor(bgHex) setFill];
            [actionPath fill];
            [LMRawColor(p.accentBorder) setStroke];
            [actionPath setLineWidth:LMStrokeRule];
            [actionPath stroke];
            [self drawCenteredText:@"Add"
                            inRect:actionRect
                              font:LMFont(LMTypeActionSize, YES)
                             color:LMRawColor(p.accentText)];
        } else if (isLoading) {
            [LMRawColor(p.surfaceAltBg) setFill];
            [actionPath fill];
            [LMRawColor(p.border) setStroke];
            [actionPath setLineWidth:LMStrokeRule];
            [actionPath stroke];
            [self drawCenteredText:@"Loading…"
                            inRect:actionRect
                              font:LMFont(LMTypeCaptionSize, YES)
                             color:LMRawColor(p.mutedStrong)];
        } else if (isAdded) {
            if (hoveringAction) {
                [LMRawColor(LMMixHex(p.controlBg, p.ink, LMOpacityHover)) setFill];
                [actionPath fill];
                [LMRawColor(p.outline) setStroke];
                [actionPath setLineWidth:LMStrokeRule];
                [actionPath stroke];
                [self drawCenteredText:@"Remove"
                                inRect:actionRect
                                  font:LMFont(LMTypeActionSize, YES)
                                 color:LMRawColor(p.ink)];
            } else {
                [LMRawColor(p.accentSoft) setFill];
                [actionPath fill];
                [self drawCenteredText:@"Added ✓"
                                inRect:actionRect
                                  font:LMFont(LMTypeActionSize, YES)
                                 color:LMRawColor(p.accentText)];
            }
        }

        // Title + inline + EPG pill + summary
        CGFloat textX = NSMaxX(badgeRect) + LMSpace3;
        CGFloat textRight = NSMinX(actionRect) - LMSpace3;
        CGFloat maxTextW = MAX(20.0, textRight - textX);
        NSString *title = [entry name] ?: @"Channel Pack";
        NSFont *titleFont = LMFont(LMTypeBodySize, YES);
        NSDictionary *titleAttrs = [NSDictionary dictionaryWithObjectsAndKeys:
            titleFont, NSFontAttributeName,
            LMRawColor(p.ink), NSForegroundColorAttributeName, nil];

        if ([entry hasProgramGuide]) {
            NSString *epgText = @"+ EPG";
            NSFont *epgFont = LMFont(LMTypeCaptionSize, YES);
            NSDictionary *epgAttrs = [NSDictionary dictionaryWithObjectsAndKeys:
                epgFont, NSFontAttributeName,
                LMRawColor(p.accentText), NSForegroundColorAttributeName, nil];
            CGFloat pillW = ceil([epgText sizeWithAttributes:epgAttrs].width) + 16.0;
            CGFloat titleBudget = MAX(20.0, maxTextW - pillW - LMSpace2);
            NSString *fittedTitle = LMFit(title, titleBudget, titleAttrs);
            CGFloat titleW = ceil([fittedTitle sizeWithAttributes:titleAttrs].width);
            [fittedTitle drawInRect:NSMakeRect(textX, NSMinY(r) + 9.0, titleBudget, 22.0)
                     withAttributes:titleAttrs];

            NSRect pillR = NSMakeRect(textX + MIN(titleBudget, titleW) + LMSpace2,
                                      NSMinY(r) + 10.0,
                                      pillW, 18.0);
            [LMRawColor(p.accentSoft) setFill];
            [[NSBezierPath bezierPathWithRoundedRect:pillR xRadius:LMRadiusSelection yRadius:LMRadiusSelection] fill];
            [self drawCenteredText:epgText inRect:pillR font:epgFont color:LMRawColor(p.accentText)];
        } else {
            LMDrawLabel(title, NSMakeRect(textX, NSMinY(r) + 9.0, maxTextW, 22.0), titleFont, LMRawColor(p.ink));
        }

        LMDrawLabel([entry summary] ?: @"",
                    NSMakeRect(textX, NSMinY(r) + 33.0, maxTextW, 18.0),
                    LMFont(LMTypeCaptionSize, NO),
                    LMRawColor(p.mutedStrong));
    }
}
@end

// =====================================================================
// Empty-State Starter Catalog View (embedded in liveDetailHost)
// =====================================================================

@interface LWStarterCatalogView : NSView {
@public
    LWWatchController *controller; // non-owning
    LMBarButton *starterBtn;
    LMBarButton *customBtn;
    LMScrollView *scrollView;
    LWCatalogListDocumentView *listView;
    CGFloat headerHeight;
}
- (id)initWithFrame:(NSRect)frame controller:(LWWatchController *)ctrl;
- (void)refreshState;
- (void)refreshTheme;
- (void)layoutSubviews;
@end

@implementation LWStarterCatalogView
- (BOOL)isFlipped { return YES; }

- (id)initWithFrame:(NSRect)frame controller:(LWWatchController *)ctrl {
    if ((self = [super initWithFrame:frame])) {
        controller = ctrl;
        headerHeight = 112.0;

        starterBtn = [[[LMBarButton alloc] initWithFrame:NSZeroRect] autorelease];
        [starterBtn setPrimary:YES];
        [starterBtn setTarget:ctrl];
        [starterBtn setAction:@selector(installRecommendedStarterBundle:)];
        [self addSubview:starterBtn];

        customBtn = [[[LMBarButton alloc] initWithFrame:NSZeroRect] autorelease];
        [customBtn setOutlined:YES];
        [customBtn setTarget:ctrl];
        [customBtn setAction:@selector(showAddSourceSheet:)];
        [self addSubview:customBtn];

        listView = [[[LWCatalogListDocumentView alloc] initWithFrame:NSZeroRect] autorelease];
        listView->controller = ctrl;
        listView->useControlSurface = NO;

        scrollView = [[[LMScrollView alloc] initWithFrame:NSZeroRect] autorelease];
        [scrollView setBorderType:NSNoBorder];
        [scrollView setHasVerticalScroller:YES];
        [scrollView setDrawsBackground:NO];
        [scrollView setDocumentView:listView];
        [self addSubview:scrollView];

        [listView reloadEntries];
        [self refreshTheme];
    }
    return self;
}

- (CGFloat)buttonWidthForTitle:(NSString *)title minWidth:(CGFloat)minW {
    NSDictionary *attrs = [NSDictionary dictionaryWithObjectsAndKeys:
        LMFont(LMTypeActionSize, NO), NSFontAttributeName, nil];
    CGFloat measured = ceil([title sizeWithAttributes:attrs].width) + 24.0;
    return MAX(minW, measured);
}

- (void)refreshTheme {
    LMPalette p = LMPaletteCurrent();
    [starterBtn configure:@"Add recommended starter channel packs"
                    label:@"Add Starter Set (USA + Science + News)"
                 selected:NO
                  palette:p];
    [customBtn configure:@"Add custom M3U or XMLTV source"
                   label:@"Custom M3U / XMLTV…"
                selected:NO
                 palette:p];
    [listView setNeedsDisplay:YES];
    [self setNeedsDisplay:YES];
}

- (void)refreshState {
    [listView setNeedsDisplay:YES];
    [self refreshTheme];
}

- (void)layoutSubviews {
    NSRect b = [self bounds];
    CGFloat w = NSWidth(b);
    CGFloat h = NSHeight(b);
    CGFloat pad = LMSpace4;
    CGFloat availW = MAX(100.0, w - 2.0 * pad);

    CGFloat starterW = MIN(availW, [self buttonWidthForTitle:@"Add Starter Set (USA + Science + News)" minWidth:276.0]);
    CGFloat customW = MIN(availW, [self buttonWidthForTitle:@"Custom M3U / XMLTV…" minWidth:168.0]);

    if (starterW + LMSpace2 + customW <= availW) {
        headerHeight = 112.0;
        [starterBtn setFrame:NSMakeRect(pad, 68.0, starterW, 34.0)];
        [customBtn setFrame:NSMakeRect(pad + starterW + LMSpace2, 68.0, customW, 34.0)];
    } else {
        headerHeight = 154.0;
        [starterBtn setFrame:NSMakeRect(pad, 68.0, starterW, 34.0)];
        [customBtn setFrame:NSMakeRect(pad, 108.0, customW, 34.0)];
    }

    CGFloat scrollY = headerHeight + 1.0;
    CGFloat scrollH = MAX(0.0, h - scrollY);
    [scrollView setFrame:NSMakeRect(0.0, scrollY, MAX(0.0, w), scrollH)];
    NSSize cs = [scrollView contentSize];
    if (cs.width > 0.0) {
        [listView resizeToWidth:cs.width minHeight:cs.height];
    }
    [self setNeedsDisplay:YES];
}

- (void)resizeSubviewsWithOldSize:(NSSize)oldSize {
    (void)oldSize;
    [self layoutSubviews];
}

- (void)drawRect:(NSRect)dirty {
    (void)dirty;
    LMPalette p = LMPaletteCurrent();
    NSRect b = [self bounds];
    [LMRawColor(p.windowBg) setFill];
    NSRectFill(b);

    CGFloat pad = LMSpace4;
    CGFloat textW = MAX(40.0, NSWidth(b) - 2.0 * pad);
    LMDrawLabel(@"Get started with Watch",
                NSMakeRect(pad, 10.0, textW, 24.0),
                LMFont(LMTypeHeadingSize, YES),
                LMRawColor(p.ink));

    NSMutableParagraphStyle *para = [[[NSMutableParagraphStyle alloc] init] autorelease];
    [para setLineBreakMode:NSLineBreakByWordWrapping];
    NSDictionary *subAttrs = [NSDictionary dictionaryWithObjectsAndKeys:
        LMFont(LMTypeLabelSize, NO), NSFontAttributeName,
        LMRawColor(p.mutedStrong), NSForegroundColorAttributeName,
        para, NSParagraphStyleAttributeName, nil];
    NSString *sub = @"Add free-to-air channel packs in one click\u2014no network requests are made until you choose a source\u2014or connect your own M3U playlist and XMLTV guide.";
    [sub drawInRect:NSMakeRect(pad, 34.0, textW, 34.0) withAttributes:subAttrs];

    [LMRawColor(p.border) setFill];
    NSRectFill(NSMakeRect(0.0, headerHeight, NSWidth(b), 1.0));
}
@end

// =====================================================================
// Anytime Header-Attached Public Directory Sheet (Ctrl+Shift+D)
// =====================================================================

@interface LWDirectorySheetView : NSView {
@public
    LWWatchController *controller; // non-owning
    NSView *panel;
    NSTextField *headingLabel;
    NSTextField *subtitleLabel;
    LMScrollView *scrollView;
    LWCatalogListDocumentView *listView;
    LMBarButton *recommendedBtn;
    LMBarButton *doneBtn;
    NSResponder *previousResponder;
}
- (id)initWithFrame:(NSRect)frame controller:(LWWatchController *)ctrl;
- (void)refreshState;
- (void)syncTheme;
- (void)focusList;
@end

@implementation LWDirectorySheetView
- (BOOL)isFlipped { return YES; }

- (id)initWithFrame:(NSRect)frame controller:(LWWatchController *)ctrl {
    if ((self = [super initWithFrame:frame])) {
        controller = ctrl;
        panel = [[[LWFlippedView alloc] initWithFrame:NSZeroRect] autorelease];
        [self addSubview:panel];

        headingLabel = [[[NSTextField alloc] initWithFrame:NSZeroRect] autorelease];
        [headingLabel setEditable:NO];
        [headingLabel setSelectable:NO];
        [headingLabel setBezeled:NO];
        [headingLabel setDrawsBackground:NO];
        [headingLabel setFont:LMFont(LMTypeHeadingSize, YES)];
        [headingLabel setStringValue:@"Public Channel Directory"];
        [panel addSubview:headingLabel];

        subtitleLabel = [[[NSTextField alloc] initWithFrame:NSZeroRect] autorelease];
        [subtitleLabel setEditable:NO];
        [subtitleLabel setSelectable:NO];
        [subtitleLabel setBezeled:NO];
        [subtitleLabel setDrawsBackground:NO];
        [subtitleLabel setFont:LMFont(LMTypeLabelSize, NO)];
        [subtitleLabel setStringValue:@"One-click free-to-air M3U playlists and XMLTV guides."];
        [panel addSubview:subtitleLabel];

        listView = [[[LWCatalogListDocumentView alloc] initWithFrame:NSZeroRect] autorelease];
        listView->controller = ctrl;
        listView->useControlSurface = YES;

        scrollView = [[[LMScrollView alloc] initWithFrame:NSZeroRect] autorelease];
        [scrollView setBorderType:NSNoBorder];
        [scrollView setHasVerticalScroller:YES];
        [scrollView setDrawsBackground:NO];
        [scrollView setDocumentView:listView];
        [panel addSubview:scrollView];

        recommendedBtn = [[[LMBarButton alloc] initWithFrame:NSZeroRect] autorelease];
        [recommendedBtn setOutlined:YES];
        [recommendedBtn setTarget:ctrl];
        [recommendedBtn setAction:@selector(installRecommendedStarterBundle:)];
        [panel addSubview:recommendedBtn];

        doneBtn = [[[LMBarButton alloc] initWithFrame:NSZeroRect] autorelease];
        [doneBtn setPrimary:YES];
        [doneBtn setTarget:ctrl];
        [doneBtn setAction:@selector(dismissDirectorySheet:)];
        [panel addSubview:doneBtn];

        [listView setNextKeyView:recommendedBtn];
        [recommendedBtn setNextKeyView:doneBtn];
        [doneBtn setNextKeyView:listView];

        [listView reloadEntries];
        [self syncTheme];
    }
    return self;
}

- (void)dealloc {
    [previousResponder release];
    [super dealloc];
}

- (void)syncTheme {
    LMPalette p = LMPaletteCurrent();
    [headingLabel setTextColor:LMRawColor(p.ink)];
    [subtitleLabel setTextColor:LMRawColor(p.mutedStrong)];
    [recommendedBtn configure:@"Add recommended starter channel packs"
                        label:@"Add Recommended Set"
                     selected:NO
                      palette:p];
    [doneBtn configure:@"Close directory" label:@"Done" selected:NO palette:p];
    [listView setNeedsDisplay:YES];
    [self setNeedsDisplay:YES];
}

- (void)refreshState {
    [listView setNeedsDisplay:YES];
    [self syncTheme];
}

- (void)focusList {
    [[self window] makeFirstResponder:listView];
}

- (void)layoutSubviews {
    NSRect b = [self bounds];
    CGFloat pw = MIN(560.0, MAX(300.0, NSWidth(b) - 32.0));
    CGFloat ph = MIN(500.0, MAX(280.0, NSHeight(b) - 24.0));
    if (NSWidth(b) > 0.0 && pw > NSWidth(b)) pw = NSWidth(b);
    if (NSHeight(b) > 0.0 && ph > NSHeight(b)) ph = NSHeight(b);
    CGFloat px = round((NSWidth(b) - pw) * 0.5);
    [panel setFrame:NSMakeRect(px, 0.0, MAX(0.0, pw), MAX(0.0, ph))];

    CGFloat pad = 20.0;
    CGFloat fw = MAX(40.0, pw - 2.0 * pad);
    CGFloat topH = 72.0;
    CGFloat footerH = 48.0;

    [headingLabel setFrame:NSMakeRect(pad, 14.0, fw, 24.0)];
    [subtitleLabel setFrame:NSMakeRect(pad, 40.0, fw, 20.0)];

    CGFloat listH = MAX(0.0, ph - topH - footerH - 2.0);
    [scrollView setFrame:NSMakeRect(1.0, topH + 1.0, MAX(0.0, pw - 2.0), listH)];
    NSSize cs = [scrollView contentSize];
    if (cs.width > 0.0) {
        [listView resizeToWidth:cs.width minHeight:cs.height];
    }

    CGFloat footerY = MAX(topH + 1.0, ph - footerH);
    CGFloat btnY = footerY + 8.0;
    CGFloat recW = MIN(MAX(0.0, fw - 96.0), 184.0);
    CGFloat doneW = 88.0;
    [recommendedBtn setFrame:NSMakeRect(pad, btnY, recW, 32.0)];
    [doneBtn setFrame:NSMakeRect(MAX(pad, pw - pad - doneW), btnY, doneW, 32.0)];
}

- (void)resizeSubviewsWithOldSize:(NSSize)oldSize {
    (void)oldSize;
    [self layoutSubviews];
}

- (void)mouseDown:(NSEvent *)event {
    NSPoint pt = [self convertPoint:[event locationInWindow] fromView:nil];
    if (!NSPointInRect(pt, [panel frame])) {
        [controller dismissDirectorySheet:self];
    }
}
- (void)rightMouseDown:(NSEvent *)event { (void)event; }
- (void)otherMouseDown:(NSEvent *)event { (void)event; }
- (void)scrollWheel:(NSEvent *)event { (void)event; }
- (void)mouseMoved:(NSEvent *)event { (void)event; }
- (NSString *)accessibilityRole { return NSAccessibilitySheetRole; }

- (void)drawRect:(NSRect)dirty {
    (void)dirty;
    LMPalette p = LMPaletteCurrent();
    double scrimAlpha = p.dark ? LMOpacityScrimDark : LMOpacityScrimLight;
    [[[NSColor blackColor] colorWithAlphaComponent:scrimAlpha] setFill];
    NSRectFillUsingOperation([self bounds], NSCompositeSourceOver);

    NSRect pr = [panel frame];
    if (NSIsEmptyRect(pr)) return;
    CGFloat r = LMRadiusOverlay;
    NSBezierPath *path = [NSBezierPath bezierPath];
    [path moveToPoint:NSMakePoint(NSMinX(pr), NSMinY(pr))];
    [path lineToPoint:NSMakePoint(NSMaxX(pr), NSMinY(pr))];
    [path lineToPoint:NSMakePoint(NSMaxX(pr), NSMaxY(pr) - r)];
    [path appendBezierPathWithArcWithCenter:NSMakePoint(NSMaxX(pr) - r, NSMaxY(pr) - r)
                                     radius:r startAngle:0.0 endAngle:90.0 clockwise:NO];
    [path lineToPoint:NSMakePoint(NSMinX(pr) + r, NSMaxY(pr))];
    [path appendBezierPathWithArcWithCenter:NSMakePoint(NSMinX(pr) + r, NSMaxY(pr) - r)
                                     radius:r startAngle:90.0 endAngle:180.0 clockwise:NO];
    [path closePath];
    [LMRawColor(p.controlBg) setFill];
    [path fill];

    CGFloat topRuleY = NSMinY(pr) + 72.0;
    CGFloat botRuleY = NSMaxY(pr) - 48.0;
    [LMRawColor(p.border) setFill];
    NSRectFill(NSMakeRect(NSMinX(pr) + 1.0, topRuleY, MAX(0.0, NSWidth(pr) - 2.0), 1.0));
    NSRectFill(NSMakeRect(NSMinX(pr) + 1.0, botRuleY, MAX(0.0, NSWidth(pr) - 2.0), 1.0));

    [LMRawColor(p.border) setStroke];
    [path setLineWidth:1.0];
    [path stroke];
}
@end
