// SPDX-License-Identifier: GPL-2.0-or-later
// Visual File -> Version History comparison stage for Lumen Preview.

@class LPVersionComparisonView;

@interface LPComparisonCanvasView : NSView {
@public
    LPVersionComparisonView *owner; // unretained
    LPDocument *doc;
    NSString *emptyMessage;
    NSUInteger pageIndex;
    CGFloat zoomScale;
    BOOL isCurrentPane;
}
- (void)updateWithDocument:(LPDocument *)document page:(NSUInteger)page zoom:(CGFloat)scale empty:(NSString *)msg;
- (void)layoutForViewport:(NSSize)size;
@end

@interface LPVersionRow : LMBarButton {
@public
    NSString *dateText;
    NSString *reasonText;
}
@end

@interface LPVersionListContent : NSView {
    LMSpring marker;
    NSTimeInterval requested;
}
- (void)selectRow:(LPVersionRow *)row animated:(BOOL)animated;
@end

@interface LPWindowController (LPVersionCallbacks)
- (NSData *)versionDataForIdentifier:(NSString *)identifier;
- (void)versionComparisonCommand:(NSString *)command version:(NSString *)identifier;
- (void)prepareVersionHistoryForSaveTo:(NSString *)path existingVersion:(NSString *)existingVersion;
- (void)recordSavedVersionAtPath:(NSString *)path;
@end

@implementation LPComparisonCanvasView
- (BOOL)isFlipped { return YES; }

- (void)dealloc {
    [doc release];
    [emptyMessage release];
    [super dealloc];
}

- (void)updateWithDocument:(LPDocument *)document page:(NSUInteger)page zoom:(CGFloat)scale empty:(NSString *)msg {
    if (doc != document) {
        [doc release];
        doc = [document retain];
    }
    pageIndex = page;
    zoomScale = (scale > 0.05 && isfinite(scale)) ? scale : 1.0;
    if (emptyMessage != msg) {
        [emptyMessage release];
        emptyMessage = [msg copy];
    }
    [self setNeedsDisplay:YES];
}

- (NSRect)pageRectInCanvas {
    if (!doc || pageIndex >= [doc pageCount]) return NSZeroRect;
    NSSize ds = [doc displaySizeForPage:pageIndex];
    CGFloat pw = MAX(1.0, round(ds.width * zoomScale));
    CGFloat ph = MAX(1.0, round(ds.height * zoomScale));
    NSRect b = [self bounds];
    CGFloat x = MAX(16.0, floor((NSWidth(b) - pw) * 0.5));
    CGFloat y = MAX(16.0, floor((NSHeight(b) - ph) * 0.5));
    return NSMakeRect(x, y, pw, ph);
}

- (void)layoutForViewport:(NSSize)size {
    CGFloat vw = MAX(1.0, size.width);
    CGFloat vh = MAX(1.0, size.height);
    if (!doc || pageIndex >= [doc pageCount]) {
        [self setFrameSize:NSMakeSize(vw, vh)];
        [self setNeedsDisplay:YES];
        return;
    }
    NSSize ds = [doc displaySizeForPage:pageIndex];
    CGFloat pw = MAX(1.0, round(ds.width * zoomScale)) + 32.0;
    CGFloat ph = MAX(1.0, round(ds.height * zoomScale)) + 32.0;
    [self setFrameSize:NSMakeSize(MAX(vw, pw), MAX(vh, ph))];
    [self setNeedsDisplay:YES];
}

- (void)scrollWheel:(NSEvent *)event {
    if (([event modifierFlags] & (NSControlKeyMask | NSCommandKeyMask)) != 0) {
        [owner adjustZoomSteps:LMZoomSteps(event)];
        return;
    }
    [super scrollWheel:event];
}

- (void)drawRect:(NSRect)dirty {
    LMPalette p = LMPaletteCurrent();
    paint(dirty, p.segmentedBg, 0);
    if (!doc || pageIndex >= [doc pageCount]) {
        NSString *msg = emptyMessage;
        if (![msg length]) {
            if (doc && [doc pageCount] > 0) {
                msg = [NSString stringWithFormat:@"This version has %lu page%@.",
                    (unsigned long)[doc pageCount], [doc pageCount] == 1 ? @"" : @"s"];
            } else {
                msg = isCurrentPane ? @"Current document unavailable." : @"No earlier versions.";
            }
        }
        NSDictionary *attrs = [NSDictionary dictionaryWithObjectsAndKeys:
            LMFont(LMTypeLabelSize, NO), NSFontAttributeName,
            LMRawColor(p.mutedStrong), NSForegroundColorAttributeName, nil];
        NSSize ts = [msg sizeWithAttributes:attrs];
        NSRect vis = [self visibleRect];
        [LMFit(msg, MAX(40.0, NSWidth(vis) - 32.0), attrs)
            drawAtPoint:NSMakePoint(floor(NSMidX(vis) - MIN(ts.width, NSWidth(vis) - 32.0) * 0.5),
                                    floor(NSMidY(vis) - ts.height * 0.5))
         withAttributes:attrs];
        return;
    }
    NSRect pr = [self pageRectInCanvas];
    NSRect shadow = NSOffsetRect(pr, 0, 2);
    paint(shadow, p.dark ? 0x05070a : 0xcbd5e1, 2);
    paint(pr, 0xffffff, 0);
    NSImage *img = [doc renderedPage:pageIndex scale:zoomScale];
    if (img) {
        [img drawInRect:pr fromRect:NSZeroRect operation:NSCompositeSourceOver
               fraction:1.0 respectFlipped:YES hints:nil];
    }
    drawRoundedStroke(pr, 0, p.border, LMStrokeRule);
}
@end

@implementation LPVersionRow
- (void)dealloc {
    [dateText release];
    [reasonText release];
    [super dealloc];
}
- (void)drawRect:(NSRect)dirtyRect {
    [super drawRect:dirtyRect];
    CGFloat x = LMSpace3;
    CGFloat w = MAX(0.0, NSWidth([self bounds]) - 2 * x);
    CGFloat y = floor((NSHeight([self bounds]) - LMTypeLabelHeight - LMTypeCaptionHeight) * 0.5);
    LMLabel(dateText ?: @"", x, y, w, LMTypeLabelSize, marked, palette.ink);
    LMLabel(reasonText ?: @"", x, y + LMTypeLabelHeight, w, LMTypeCaptionSize, NO, palette.mutedStrong);
}
@end

@implementation LPVersionListContent
- (BOOL)isFlipped { return YES; }
- (void)selectRow:(LPVersionRow *)row animated:(BOOL)animated {
    LMPalette p = LMPaletteCurrent();
    for (LPVersionRow *item in [self subviews]) {
        [item configure:[item command] label:@"" selected:(item == row) palette:p];
    }
    if (row) {
        LMSpringTargetSpatial(&marker, NSMinY([row frame]), LMMotionNow(),
                              LMSpringSpatialDefault, 0.25, !animated || LMReducedMotion());
        [row scrollRectToVisible:[row bounds]];
    }
    [self setNeedsDisplay:YES];
}
- (void)drawRect:(NSRect)dirty {
    (void)dirty;
    if (![[self subviews] count]) return;
    if (LMSpringAdvance(&marker, LMMotionNow())) LMRequestFrame(self, &requested);
    CGFloat h = NSHeight([[[self subviews] firstObject] frame]);
    [LMColorAccentText() set];
    NSRectFill(NSMakeRect(0, round(marker.value) + LMSpace2, LMStrokeFocus, MAX(4.0, h - 2 * LMSpace2)));
}
@end

@implementation LPVersionComparisonView
- (BOOL)isFlipped { return YES; }
- (BOOL)isOpaque { return YES; }
- (NSString *)accessibilityLabel {
    return [NSString stringWithFormat:@"Version History, %@, %@", documentTitle ?: @"", scopeText ?: @""];
}

- (LMBarButton *)makeBarButton:(NSString *)label action:(SEL)act {
    LMBarButton *btn = [[[LMBarButton alloc] initWithFrame:NSZeroRect] autorelease];
    [btn configure:label label:label selected:NO palette:LMPaletteCurrent()];
    [btn setTarget:self];
    [btn setAction:act];
    [self addSubview:btn];
    return btn;
}

- (LMScrollView *)makeScrollPane:(NSView *)docView horizontal:(BOOL)horiz {
    LMScrollView *sv = [[[LMScrollView alloc] initWithFrame:[self bounds]] autorelease];
    [sv setBorderType:NSNoBorder];
    [sv setHasVerticalScroller:YES];
    [sv setHasHorizontalScroller:horiz];
    [sv setAutohidesScrollers:NO];
    [sv setDrawsBackground:YES];
    [sv setDocumentView:docView];
    [self addSubview:sv];
    return sv;
}

- (id)initWithFrame:(NSRect)frame {
    if (!(self = [super initWithFrame:frame])) return nil;
    rtl = LPRTL(self);
    selectedIndex = -1;
    compactSegment = 1;
    comparedZoom = 1.0;
    fitMode = YES;

    doneBtn = [self makeBarButton:@"Done" action:@selector(donePressed:)];
    [doneBtn setOutlined:YES];

    saveCopyBtn = makePillBtn(self, @"Save a Copy…", NSZeroRect, LPBtnSecondary, LPGlyphNone, self, @selector(saveCopyPressed:));
    restoreBtn = makePillBtn(self, @"Restore This Version", NSZeroRect, LPBtnPrimary, LPGlyphNone, self, @selector(restorePressed:));

    modeSegments = [[[LMSegments alloc] initWithFrame:NSZeroRect
        labels:[NSArray arrayWithObjects:@"Current", @"Selected Version", nil]
        target:self action:@selector(modeSegmentChanged:)] autorelease];
    [modeSegments setSelectedIndex:1];
    [self addSubview:modeSegments];

    prevPageBtn = [self makeBarButton:@"Previous page" action:@selector(prevPagePressed:)];
    [prevPageBtn setIcon:LMIconBack];
    [prevPageBtn setTitle:@""];
    nextPageBtn = [self makeBarButton:@"Next page" action:@selector(nextPagePressed:)];
    [nextPageBtn setIcon:LMIconForward];
    [nextPageBtn setTitle:@""];

    zoomOutBtn = [self makeBarButton:@"Zoom out" action:@selector(zoomOutPressed:)];
    [zoomOutBtn setIcon:LMIconMinus];
    [zoomOutBtn setTitle:@""];
    zoomResetBtn = [self makeBarButton:@"100%" action:@selector(zoomResetPressed:)];
    zoomInBtn = [self makeBarButton:@"Zoom in" action:@selector(zoomInPressed:)];
    [zoomInBtn setIcon:LMIconPlus];
    [zoomInBtn setTitle:@""];
    fitBtn = [self makeBarButton:@"Fit" action:@selector(fitPressed:)];

    listContent = [[[LPVersionListContent alloc] initWithFrame:[self bounds]] autorelease];
    listScroll = [self makeScrollPane:listContent horizontal:NO];

    for (int i = 0; i < 2; i++) {
        panes[i] = [[[LPComparisonCanvasView alloc] initWithFrame:[self bounds]] autorelease];
        panes[i]->owner = self;
        panes[i]->isCurrentPane = (i == 0);
        paneScrolls[i] = [self makeScrollPane:panes[i] horizontal:YES];
        [[paneScrolls[i] contentView] setPostsBoundsChangedNotifications:YES];
        [[NSNotificationCenter defaultCenter] addObserver:self
                                                 selector:@selector(paneDidScroll:)
                                                     name:NSViewBoundsDidChangeNotification
                                                   object:[paneScrolls[i] contentView]];
    }
    return self;
}

- (void)dealloc {
    [[NSNotificationCenter defaultCenter] removeObserver:self];
    [documentTitle release];
    [scopeText release];
    [entries release];
    [selectedID release];
    [currentDoc release];
    [historicalDoc release];
    [currentData release];
    [historicalData release];
    [super dealloc];
}

- (BOOL)isCompactLayout { return compactMode; }
- (NSUInteger)versionCount { return [entries count]; }
- (NSArray *)versionEntries { return entries; }
- (NSInteger)selectedVersionIndex { return selectedIndex; }
- (NSInteger)compactSegmentIndex { return compactSegment; }
- (NSUInteger)comparedPage { return comparedPage; }
- (CGFloat)comparedZoomScale { return comparedZoom; }
- (LMSegments *)modeSegments { return modeSegments; }
- (NSString *)selectedVersionID { return selectedID; }
- (NSString *)statusText { return scopeText; }

- (NSUInteger)maxPages {
    NSUInteger a = currentDoc ? [currentDoc pageCount] : 0;
    NSUInteger b = historicalDoc ? [historicalDoc pageCount] : 0;
    return MAX(a, b);
}

- (LPVersionRow *)selectedRowView {
    NSArray *subs = [listContent subviews];
    if (selectedIndex < 0 || (NSUInteger)selectedIndex >= [subs count]) return nil;
    return [subs objectAtIndex:(NSUInteger)selectedIndex];
}

- (void)focusSelection {
    NSView *target = (![listScroll isHidden] ? (NSView *)[self selectedRowView] : nil) ?: (NSView *)doneBtn;
    [[self window] makeFirstResponder:target];
    if ([target isKindOfClass:[LPVersionRow class]]) [target scrollRectToVisible:[target bounds]];
}

- (void)computeSharedZoom {
    if (!fitMode) return;
    CGFloat best = 1.0;
    BOOL found = NO;
    for (int i = 0; i < 2; i++) {
        LPDocument *d = (i == 0) ? currentDoc : historicalDoc;
        if (!d || comparedPage >= [d pageCount]) continue;
        NSSize vp = [paneScrolls[i] contentSize];
        if (vp.width <= 40 || vp.height <= 40) continue;
        NSSize avail = NSMakeSize(MAX(16.0, vp.width - 32.0), MAX(16.0, vp.height - 32.0));
        CGFloat f = LMCanvasFit(avail, [d displaySizeForPage:comparedPage], NO);
        if (f > 0.05 && isfinite(f)) {
            best = found ? MIN(best, f) : f;
            found = YES;
        }
    }
    if (found) comparedZoom = MAX(0.1, MIN(4.0, best));
}

- (void)updatePanesAndControls {
    LMPalette p = LMPaletteCurrent();
    NSUInteger maxP = [self maxPages];
    if (maxP > 0 && comparedPage >= maxP) comparedPage = maxP - 1;
    [self computeSharedZoom];

    [panes[0] updateWithDocument:currentDoc page:comparedPage zoom:comparedZoom empty:nil];
    NSString *histEmpty = ![entries count]
        ? @"No earlier versions."
        : (!historicalAvailable ? @"This version is no longer available." : nil);
    [panes[1] updateWithDocument:historicalAvailable ? historicalDoc : nil
                            page:comparedPage zoom:comparedZoom empty:histEmpty];

    for (int i = 0; i < 2; i++) {
        [panes[i] layoutForViewport:[paneScrolls[i] contentSize]];
    }

    BOOL showPageNav = (maxP > 1);
    [prevPageBtn setHidden:!showPageNav];
    [nextPageBtn setHidden:!showPageNav];
    [prevPageBtn setEnabled:showPageNav && comparedPage > 0];
    [nextPageBtn setEnabled:showPageNav && comparedPage + 1 < maxP];

    [zoomResetBtn configure:@"Reset zoom to 100%"
                      label:[NSString stringWithFormat:@"%d%%", (int)llround(comparedZoom * 100.0)]
                   selected:NO palette:p];
    [fitBtn configure:@"Fit to pane" label:@"Fit" selected:fitMode palette:p];

    [saveCopyBtn setEnabled:historicalAvailable && [historicalData length] > 0];
    [restoreBtn setEnabled:historicalAvailable && [historicalData length] > 0 && !identical];

    [modeSegments setHidden:!compactMode];
    [modeSegments setSelectedIndex:compactSegment];
    [paneScrolls[0] setHidden:compactMode && compactSegment != 0];
    [paneScrolls[1] setHidden:compactMode && compactSegment != 1];
    [self setNeedsDisplay:YES];
}

- (void)selectVersionAtIndex:(NSInteger)idx {
    if (![entries count]) {
        selectedIndex = -1;
        [selectedID release]; selectedID = nil;
        [historicalDoc release]; historicalDoc = nil;
        [historicalData release]; historicalData = nil;
        historicalAvailable = NO;
        identical = NO;
        [self updatePanesAndControls];
        return;
    }
    if (idx < 0) idx = 0;
    if ((NSUInteger)idx >= [entries count]) idx = (NSInteger)[entries count] - 1;
    selectedIndex = idx;
    NSDictionary *entry = [entries objectAtIndex:(NSUInteger)selectedIndex];
    [selectedID release];
    selectedID = [[entry objectForKey:@"id"] copy];
    NSData *bytes = [controller versionDataForIdentifier:selectedID];
    [historicalData release];
    historicalData = [bytes retain];
    [historicalDoc release];
    historicalDoc = nil;
    historicalAvailable = NO;
    identical = NO;
    if ([bytes length]) {
        LPDocument *decoded = [LPDocument documentWithData:bytes fileName:[currentDoc fileName] error:NULL];
        if (decoded) {
            [decoded setDrawsLater:NO];
            historicalDoc = [decoded retain];
            historicalAvailable = YES;
            identical = (currentData && [currentData isEqualToData:bytes]);
        }
    }
    [listContent selectRow:[self selectedRowView] animated:YES];
    if (compactMode) compactSegment = 1;
    [self updatePanesAndControls];
}

- (void)configureTitle:(NSString *)title
            currentDoc:(LPDocument *)curDoc
           currentData:(NSData *)curBytes
              versions:(NSArray *)rows
                  page:(NSUInteger)initialPage
            controller:(LPWindowController *)ctrl {
    controller = ctrl;
    rtl = LPRTL(self);
    [documentTitle release]; documentTitle = [(title ?: @"Document") copy];
    [currentDoc release]; currentDoc = [curDoc retain];
    [currentDoc setDrawsLater:NO];
    [currentData release]; currentData = [curBytes retain];
    [entries release]; entries = [rows copy];
    comparedPage = initialPage;
    fitMode = YES;

    while ([[listContent subviews] count]) [[[listContent subviews] lastObject] removeFromSuperview];
    NSInteger keepIndex = 0;
    for (NSUInteger i = 0; i < [entries count]; i++) {
        NSDictionary *entry = [entries objectAtIndex:i];
        if (selectedID && [selectedID isEqual:[entry objectForKey:@"id"]]) keepIndex = (NSInteger)i;
        LPVersionRow *row = [[[LPVersionRow alloc] initWithFrame:NSZeroRect] autorelease];
        row->dateText = [LMFormatDateTime([entry objectForKey:@"date"], nil, LMDateFigures | LMDateSeconds) copy];
        row->reasonText = [[entry objectForKey:@"reason"] copy];
        NSString *spoken = [NSString stringWithFormat:@"%@, %@, %lu of %lu",
            row->dateText ?: @"", row->reasonText ?: @"", (unsigned long)(i + 1), (unsigned long)[entries count]];
        [row configure:spoken label:@"" selected:NO palette:LMPaletteCurrent()];
        [row setTag:(NSInteger)i];
        [row setTarget:self];
        [row setAction:@selector(rowPressed:)];
        [listContent addSubview:row];
    }

    NSString *oldest = [entries count] ? LMFormatDateFigures([[entries lastObject] objectForKey:@"date"], nil) : nil;
    NSString *latest = [entries count] ? LMFormatDateFigures([[entries firstObject] objectForKey:@"date"], nil) : nil;
    [scopeText release];
    if ([entries count]) {
        scopeText = [[NSString alloc] initWithFormat:@"%@%@", oldest ?: @"",
            (latest && ![latest isEqual:oldest]) ? [@"–" stringByAppendingString:latest] : @""];
    } else {
        scopeText = [@"No earlier versions" copy];
    }

    compactSegment = [entries count] ? 1 : 0;
    [self refreshAppearance];
    [self resizeSubviewsWithOldSize:[self bounds].size];
    [self selectVersionAtIndex:keepIndex];
}

- (void)setStatus:(NSString *)message {
    [scopeText release];
    scopeText = [(message ?: @"") copy];
    [self setNeedsDisplay:YES];
    if ([scopeText length]) {
        NSAccessibilityPostNotificationWithUserInfo(self, NSAccessibilityAnnouncementRequestedNotification,
            [NSDictionary dictionaryWithObject:scopeText forKey:NSAccessibilityAnnouncementKey]);
    }
}

- (void)refreshAppearance {
    LMPalette p = LMPaletteCurrent();
    [listScroll setBackgroundColor:LMRawColor(p.sidebarBg)];
    [[listScroll contentView] setBackgroundColor:LMRawColor(p.sidebarBg)];
    for (int i = 0; i < 2; i++) {
        [paneScrolls[i] setBackgroundColor:LMRawColor(p.segmentedBg)];
        [[paneScrolls[i] contentView] setBackgroundColor:LMRawColor(p.segmentedBg)];
        [panes[i] setNeedsDisplay:YES];
    }
    [doneBtn configure:@"Done" label:@"Done" selected:NO palette:p];
    [listContent selectRow:[self selectedRowView] animated:NO];
    [self setNeedsDisplay:YES];
}

- (void)syncScrollFrom:(LMScrollView *)source {
    if (syncingScroll || compactMode) return;
    LMScrollView *other = (source == paneScrolls[0]) ? paneScrolls[1] : paneScrolls[0];
    if ([other isHidden]) return;
    NSRect sv = [[source contentView] bounds];
    NSRect sd = [[source documentView] frame];
    NSRect ov = [[other contentView] bounds];
    NSRect od = [[other documentView] frame];
    CGFloat sMaxX = MAX(0.0, NSWidth(sd) - NSWidth(sv));
    CGFloat sMaxY = MAX(0.0, NSHeight(sd) - NSHeight(sv));
    CGFloat oMaxX = MAX(0.0, NSWidth(od) - NSWidth(ov));
    CGFloat oMaxY = MAX(0.0, NSHeight(od) - NSHeight(ov));
    CGFloat fx = sMaxX > 0.5 ? (sv.origin.x / sMaxX) : 0.0;
    CGFloat fy = sMaxY > 0.5 ? (sv.origin.y / sMaxY) : 0.0;
    NSPoint target = NSMakePoint(round(fx * oMaxX), round(fy * oMaxY));
    if (fabs(target.x - ov.origin.x) < 0.5 && fabs(target.y - ov.origin.y) < 0.5) return;
    syncingScroll = YES;
    [[other contentView] scrollToPoint:target];
    [other reflectScrolledClipView:[other contentView]];
    syncingScroll = NO;
}

- (void)paneDidScroll:(NSNotification *)note {
    NSClipView *clip = [note object];
    if (clip == [paneScrolls[0] contentView]) [self syncScrollFrom:paneScrolls[0]];
    else if (clip == [paneScrolls[1] contentView]) [self syncScrollFrom:paneScrolls[1]];
}

- (void)adjustZoomSteps:(CGFloat)steps {
    fitMode = NO;
    comparedZoom = MAX(0.1, MIN(4.0, LMZoomBySteps(comparedZoom, steps)));
    [self updatePanesAndControls];
}

- (void)rowPressed:(LPVersionRow *)sender { [self selectVersionAtIndex:[sender tag]]; }
- (void)donePressed:(id)sender { (void)sender; [controller versionComparisonCommand:@"Done" version:selectedID]; }
- (void)saveCopyPressed:(id)sender { (void)sender; [controller versionComparisonCommand:@"Save a Copy…" version:selectedID]; }
- (void)restorePressed:(id)sender { (void)sender; [controller versionComparisonCommand:@"Restore This Version" version:selectedID]; }
- (void)modeSegmentChanged:(LMSegments *)sender { [self selectCompactSegment:[sender selectedIndex]]; }
- (void)selectCompactSegment:(NSInteger)seg {
    compactSegment = (seg == 0) ? 0 : 1;
    [self updatePanesAndControls];
}
- (void)prevPagePressed:(id)sender {
    (void)sender;
    if (comparedPage > 0) {
        comparedPage--;
        [self updatePanesAndControls];
    }
}
- (void)nextPagePressed:(id)sender {
    (void)sender;
    NSUInteger maxP = [self maxPages];
    if (comparedPage + 1 < maxP) {
        comparedPage++;
        [self updatePanesAndControls];
    }
}
- (void)zoomInPressed:(id)sender { (void)sender; [self adjustZoomSteps:1.0]; }
- (void)zoomOutPressed:(id)sender { (void)sender; [self adjustZoomSteps:-1.0]; }
- (void)zoomResetPressed:(id)sender { (void)sender; fitMode = NO; comparedZoom = 1.0; [self updatePanesAndControls]; }
- (void)fitPressed:(id)sender { (void)sender; fitMode = YES; [self updatePanesAndControls]; }

- (BOOL)handleKey:(NSEvent *)event {
    NSString *key = [event charactersIgnoringModifiers];
    if (![key length]) return NO;
    NSString *low = [key lowercaseString];
    unichar ch = [key characterAtIndex:0];
    NSUInteger flags = [event modifierFlags];
    BOOL control = (flags & (NSControlKeyMask | NSCommandKeyMask)) != 0;
    if (ch == 27) {
        if (![event isARepeat]) [self donePressed:nil];
        return YES;
    }
    if (control) {
        if ([low isEqual:@"="] || [low isEqual:@"+"]) { [self zoomInPressed:nil]; return YES; }
        if ([low isEqual:@"-"]) { [self zoomOutPressed:nil]; return YES; }
        if ([low isEqual:@"0"]) { [self zoomResetPressed:nil]; return YES; }
        if ([low isEqual:@"9"]) { [self fitPressed:nil]; return YES; }
        if ([low isEqual:@"["]) { [self prevPagePressed:nil]; return YES; }
        if ([low isEqual:@"]"]) { [self nextPagePressed:nil]; return YES; }
        return NO;
    }
    if (ch == 9 || ch == 25 || ch == NSF6FunctionKey) {
        NSMutableArray *stops = [NSMutableArray array];
        LPVersionRow *selRow = [self selectedRowView];
        if (selRow && ![listScroll isHidden]) [stops addObject:selRow];
        if (![modeSegments isHidden]) {
            NSButton *seg = [modeSegments selectedButton];
            if (seg) [stops addObject:seg];
        }
        for (NSView *v in [NSArray arrayWithObjects:prevPageBtn, nextPageBtn, zoomOutBtn, zoomResetBtn, zoomInBtn, fitBtn,
                                                     saveCopyBtn, restoreBtn, doneBtn, nil]) {
            if (v && ![v isHiddenOrHasHiddenAncestor] && [v acceptsFirstResponder] &&
                (![v isKindOfClass:[NSControl class]] || [(NSControl *)v isEnabled])) {
                [stops addObject:v];
            }
        }
        if (![stops count]) return NO;
        id cur = [[self window] firstResponder];
        NSUInteger idx = [stops indexOfObjectIdenticalTo:cur];
        BOOL back = (ch == 25) || ((flags & NSShiftKeyMask) != 0);
        NSUInteger next = (idx == NSNotFound) ? 0 : (idx + [stops count] + (back ? -1 : 1)) % [stops count];
        [[self window] makeFirstResponder:[stops objectAtIndex:next]];
        return YES;
    }
    if (ch == NSPageUpFunctionKey) { [self prevPagePressed:nil]; return YES; }
    if (ch == NSPageDownFunctionKey) { [self nextPagePressed:nil]; return YES; }
    if (compactMode && (ch == NSLeftArrowFunctionKey || ch == NSRightArrowFunctionKey)) {
        [self selectCompactSegment:(ch == NSRightArrowFunctionKey) ? (rtl ? 0 : 1) : (rtl ? 1 : 0)];
        return YES;
    }
    if (![entries count]) return NO;
    NSInteger next = selectedIndex;
    if (ch == NSUpArrowFunctionKey) next--;
    else if (ch == NSDownArrowFunctionKey) next++;
    else if (ch == NSHomeFunctionKey) next = 0;
    else if (ch == NSEndFunctionKey) next = (NSInteger)[entries count] - 1;
    else return NO;
    if (next >= 0 && next < (NSInteger)[entries count] && next != selectedIndex) {
        [self selectVersionAtIndex:next];
        [self focusSelection];
    }
    return YES;
}

- (void)resizeSubviewsWithOldSize:(NSSize)oldSize {
    (void)oldSize;
    if (!doneBtn || !saveCopyBtn || !restoreBtn) return;
    CGFloat w = NSWidth([self bounds]);
    CGFloat h = NSHeight([self bounds]);
    if (w <= 0 || h <= 0) return;

    compactMode = (w < 680.0);
    CGFloat topH = LMSizeHeader;
    CGFloat bottomH = LMSizeHeader;
    CGFloat bodyTop = topH;
    CGFloat bodyBottom = MAX(bodyTop, h - bottomH);
    CGFloat bodyH = MAX(0.0, bodyBottom - bodyTop);

    // Top bar: Done at trailing edge
    CGFloat doneW = 64.0;
    [doneBtn setFrame:LMLogicalRect([self bounds], NSMakeRect(w - 8.0 - doneW, 8.0, doneW, 32.0), rtl)];

    // Bottom bar: Save a Copy… + Restore This Version (exact fit at 320px: 8+112+8+184+8=320)
    CGFloat restoreW = 184.0;
    CGFloat copyW = 112.0;
    CGFloat restoreX = w - 8.0 - restoreW;
    CGFloat copyX = restoreX - 8.0 - copyW;
    [saveCopyBtn setFrame:LMLogicalRect([self bounds], NSMakeRect(copyX, bodyBottom + 8.0, copyW, 32.0), rtl)];
    [restoreBtn setFrame:LMLogicalRect([self bounds], NSMakeRect(restoreX, bodyBottom + 8.0, restoreW, 32.0), rtl)];

    // Version list placement
    BOOL sideList = (!compactMode && w >= 880.0 && [entries count] > 0);
    CGFloat rowH = LMTypeLabelHeight + LMTypeCaptionHeight + 2 * LMSpace2;
    NSRect workArea = NSMakeRect(0, bodyTop, w, bodyH);
    listPanelRect = NSZeroRect;
    if ([entries count] == 0) {
        [listScroll setHidden:YES];
    } else if (sideList) {
        CGFloat lw = 252.0;
        listPanelRect = LMLogicalRect([self bounds], NSMakeRect(0, bodyTop, lw, bodyH), rtl);
        [listScroll setHidden:NO];
        [listScroll setFrame:NSMakeRect(NSMinX(listPanelRect), NSMinY(listPanelRect) + 32.0,
                                        NSWidth(listPanelRect) - LMStrokeRule, MAX(0.0, NSHeight(listPanelRect) - 32.0))];
        workArea = LMLogicalRect([self bounds], NSMakeRect(lw, bodyTop, w - lw, bodyH), rtl);
    } else {
        NSUInteger visibleRows = MIN([entries count], (NSUInteger)2);
        CGFloat lh = MIN(visibleRows * rowH, MAX(rowH, floor(bodyH * 0.30)));
        listPanelRect = NSMakeRect(0, bodyTop, w, lh);
        [listScroll setHidden:NO];
        [listScroll setFrame:listPanelRect];
        workArea = NSMakeRect(0, bodyTop + lh, w, MAX(0.0, bodyH - lh));
    }
    if (![listScroll isHidden]) {
        CGFloat extent = MAX(NSHeight([listScroll bounds]), rowH * [entries count]);
        CGFloat lw = MAX(1.0, [listScroll contentSize].width);
        [listContent setFrameSize:NSMakeSize(lw, extent)];
        for (LPVersionRow *row in [listContent subviews]) {
            [row setFrame:NSMakeRect(LMSpace2, [row tag] * rowH, MAX(1.0, lw - 2 * LMSpace2), rowH)];
        }
        [listContent selectRow:[self selectedRowView] animated:NO];
    }

    CGFloat wy = NSMinY(workArea);
    if (compactMode) {
        CGFloat segH = 40.0;
        [modeSegments setFrame:NSMakeRect(NSMinX(workArea) + 8.0, wy + 4.0, MAX(1.0, NSWidth(workArea) - 16.0), 32.0)];
        wy += segH;
    }

    // Synchronized page & zoom strip
    CGFloat barH = 40.0;
    syncBarRect = NSMakeRect(NSMinX(workArea), wy, NSWidth(workArea), barH);
    NSRect sbLocal = syncBarRect;
    CGFloat barY = wy + 4.0;
    CGFloat barW = NSWidth(workArea);
    [prevPageBtn setFrame:LMLogicalRect(sbLocal, NSMakeRect(NSMinX(workArea) + 8.0, barY, 32.0, 32.0), rtl)];
    [nextPageBtn setFrame:LMLogicalRect(sbLocal, NSMakeRect(NSMinX(workArea) + 82.0, barY, 32.0, 32.0), rtl)];
    CGFloat fitW = 44.0, zoomBtnW = 32.0, resetW = 52.0;
    CGFloat rightEdge = NSMinX(workArea) + barW - 8.0;
    [fitBtn setFrame:LMLogicalRect(sbLocal, NSMakeRect(rightEdge - fitW, barY, fitW, 32.0), rtl)];
    CGFloat zx = rightEdge - fitW - 4.0 - zoomBtnW;
    [zoomInBtn setFrame:LMLogicalRect(sbLocal, NSMakeRect(zx, barY, zoomBtnW, 32.0), rtl)];
    zx -= 4.0 + resetW;
    [zoomResetBtn setFrame:LMLogicalRect(sbLocal, NSMakeRect(zx, barY, resetW, 32.0), rtl)];
    zx -= 4.0 + zoomBtnW;
    [zoomOutBtn setFrame:LMLogicalRect(sbLocal, NSMakeRect(zx, barY, zoomBtnW, 32.0), rtl)];
    wy += barH;

    // Document panes
    CGFloat paneTop = wy;
    CGFloat paneH = MAX(0.0, bodyBottom - paneTop);
    if (compactMode) {
        paneHeaderRects[0] = NSZeroRect;
        paneHeaderRects[1] = NSZeroRect;
        NSRect pr = NSMakeRect(NSMinX(workArea), paneTop, NSWidth(workArea), paneH);
        [paneScrolls[0] setFrame:pr];
        [paneScrolls[1] setFrame:pr];
    } else {
        CGFloat hdrH = 26.0;
        CGFloat pw = floor((NSWidth(workArea) - LMStrokeRule) * 0.5);
        CGFloat pw2 = MAX(0.0, NSWidth(workArea) - LMStrokeRule - pw);
        NSRect leftHdr = NSMakeRect(NSMinX(workArea), paneTop, pw, hdrH);
        NSRect rightHdr = NSMakeRect(NSMinX(workArea) + pw + LMStrokeRule, paneTop, pw2, hdrH);
        NSRect leftPane = NSMakeRect(NSMinX(workArea), paneTop + hdrH, pw, MAX(0.0, paneH - hdrH));
        NSRect rightPane = NSMakeRect(NSMinX(workArea) + pw + LMStrokeRule, paneTop + hdrH, pw2, MAX(0.0, paneH - hdrH));
        paneHeaderRects[rtl ? 1 : 0] = leftHdr;
        paneHeaderRects[rtl ? 0 : 1] = rightHdr;
        [paneScrolls[rtl ? 1 : 0] setFrame:leftPane];
        [paneScrolls[rtl ? 0 : 1] setFrame:rightPane];
    }
    [self updatePanesAndControls];
}

- (void)drawRect:(NSRect)dirty {
    (void)dirty;
    LMPalette p = LMPaletteCurrent();
    NSRect box = [self bounds];
    CGFloat w = NSWidth(box), h = NSHeight(box);
    paint(box, p.windowBg, 0);

    // Top bar title and subtitle
    CGFloat titleX = rtl ? NSMaxX([doneBtn frame]) + LMSpace2 : LMSpace4;
    CGFloat titleW = MAX(20.0, w - LMSpace4 - NSWidth([doneBtn frame]) - LMSpace4);
    NSString *heading = (w < 540.0)
        ? @"Version History"
        : [NSString stringWithFormat:@"Version History · %@", documentTitle ?: @""];
    LMLabel(heading, titleX, LMSpace1, titleW, LMTypeHeadingSize, YES, p.ink);
    LMLabel(scopeText ?: @"", titleX, LMSpace1 + LMTypeHeadingHeight, titleW, LMTypeCaptionSize, NO, p.mutedStrong);

    // Side list background + header
    if (!NSIsEmptyRect(listPanelRect) && NSHeight(listPanelRect) > 0 && ![listScroll isHidden]) {
        paint(listPanelRect, p.sidebarBg, 0);
        if (w >= 880.0 && !compactMode) {
            NSString *countStr = [entries count] == 1 ? @"1 version" :
                [NSString stringWithFormat:@"%lu versions", (unsigned long)[entries count]];
            LMLabel(countStr, NSMinX(listPanelRect) + LMSpace3, NSMinY(listPanelRect) + 8.0,
                    MAX(10.0, NSWidth(listPanelRect) - 2 * LMSpace3), LMTypeLabelSize, YES, p.mutedStrong);
            CGFloat rx = rtl ? NSMinX(listPanelRect) : NSMaxX(listPanelRect) - LMStrokeRule;
            paint(NSMakeRect(rx, NSMinY(listPanelRect), LMStrokeRule, NSHeight(listPanelRect)), p.border, 0);
        } else {
            paint(NSMakeRect(0, NSMaxY(listPanelRect) - LMStrokeRule, w, LMStrokeRule), p.border, 0);
        }
    }

    // Sync bar page indicator
    if (!NSIsEmptyRect(syncBarRect)) {
        paint(syncBarRect, p.headerBg, 0);
        NSUInteger maxP = [self maxPages];
        if (maxP > 1) {
            NSString *pageText = [NSString stringWithFormat:@"%lu/%lu",
                (unsigned long)(comparedPage + 1), (unsigned long)maxP];
            NSRect pRect = LMLogicalRect(syncBarRect, NSMakeRect(NSMinX(syncBarRect) + 40.0, NSMinY(syncBarRect) + 11.0, 42.0, 18.0), rtl);
            NSDictionary *attrs = [NSDictionary dictionaryWithObjectsAndKeys:
                LMFont(LMTypeCaptionSize, YES), NSFontAttributeName,
                LMRawColor(p.ink), NSForegroundColorAttributeName, nil];
            NSSize ts = [pageText sizeWithAttributes:attrs];
            [pageText drawAtPoint:NSMakePoint(floor(NSMidX(pRect) - ts.width * 0.5), floor(NSMidY(pRect) - ts.height * 0.5))
                   withAttributes:attrs];
        }
        paint(NSMakeRect(NSMinX(syncBarRect), NSMaxY(syncBarRect) - LMStrokeRule, NSWidth(syncBarRect), LMStrokeRule), p.border, 0);
    }

    // Side-by-side pane headers & divider
    if (!compactMode) {
        for (int i = 0; i < 2; i++) {
            NSRect hr = paneHeaderRects[i];
            if (NSIsEmptyRect(hr)) continue;
            paint(hr, p.controlBg, 0);
            NSString *label = @"Current";
            if (i == 1) {
                if (selectedIndex >= 0 && (NSUInteger)selectedIndex < [entries count]) {
                    NSDictionary *entry = [entries objectAtIndex:(NSUInteger)selectedIndex];
                    NSString *when = LMFormatDateTime([entry objectForKey:@"date"], nil, LMDateFigures);
                    label = identical
                        ? [NSString stringWithFormat:@"Selected Version · Same (%@)", when]
                        : [NSString stringWithFormat:@"Selected Version · %@", when];
                } else {
                    label = @"Selected Version";
                }
            }
            LMLabel(label, NSMinX(hr) + LMSpace3, NSMinY(hr) + 5.0,
                    MAX(10.0, NSWidth(hr) - 2 * LMSpace3), LMTypeActionSize, YES, p.ink);
            paint(NSMakeRect(NSMinX(hr), NSMaxY(hr) - LMStrokeRule, NSWidth(hr), LMStrokeRule), p.border, 0);
        }
        CGFloat divX = NSMaxX(paneHeaderRects[rtl ? 1 : 0]);
        paint(NSMakeRect(divX, NSMinY(paneHeaderRects[0]), LMStrokeRule,
                         MAX(0.0, h - LMSizeHeader - NSMinY(paneHeaderRects[0]))), p.border, 0);
    }

    paint(NSMakeRect(0, LMSizeHeader - LMStrokeRule, w, LMStrokeRule), p.border, 0);
    paint(NSMakeRect(0, h - LMSizeHeader, w, LMStrokeRule), p.border, 0);
}
@end

typedef BOOL (*LPStartOutputIMP)(id, SEL, NSString *, LPExportFormat, BOOL, BOOL);
typedef void (*LPExportFinishedIMP)(id, SEL, NSDictionary *);
static LPStartOutputIMP lpOrigStartOutput = NULL;
static LPExportFinishedIMP lpOrigExportFinished = NULL;

@implementation LPWindowController (LPVersions)

static BOOL LPWrappedStartOutput(LPWindowController *self, SEL _cmd,
                                 NSString *path, LPExportFormat format, BOOL save, BOOL copy) {
    if (save && !copy && !self->operation && self->document && [path length]) {
        NSString *existing = LPFileVersion(path);
        BOOL openConflict = NO;
        if (existing && ![existing isEqual:@"missing"]) {
            for (LPPreviewTab *t in self->tabs) {
                if ([existing isEqual:LPFileVersion([t->doc filePath])]) {
                    openConflict = YES;
                    break;
                }
            }
        }
        if (!openConflict && existing && LPValidateSafeOutputPath(path, NULL)) {
            [self prepareVersionHistoryForSaveTo:path existingVersion:existing];
        }
    }
    return lpOrigStartOutput(self, _cmd, path, format, save, copy);
}

static void LPWrappedExportFinished(LPWindowController *self, SEL _cmd, NSDictionary *result) {
    BOOL wasSave = self->saving;
    BOOL ok = [[result objectForKey:@"ok"] boolValue];
    NSString *path = [result objectForKey:@"path"];
    lpOrigExportFinished(self, _cmd, result);
    if (wasSave && ok && [path isAbsolutePath]) {
        [self recordSavedVersionAtPath:path];
    }
}

- (void)installVersionSaveHooks {
    static BOOL installed = NO;
    if (installed) return;
    installed = YES;
    Class cls = [LPWindowController class];
    Method startM = class_getInstanceMethod(cls, @selector(startOutput:format:save:clipboard:));
    if (startM) {
        lpOrigStartOutput = (LPStartOutputIMP)method_getImplementation(startM);
        method_setImplementation(startM, (IMP)LPWrappedStartOutput);
    }
    Method finishM = class_getInstanceMethod(cls, @selector(exportFinished:));
    if (finishM) {
        lpOrigExportFinished = (LPExportFinishedIMP)method_getImplementation(finishM);
        method_setImplementation(finishM, (IMP)LPWrappedExportFinished);
    }
}

- (LMVersions *)versionsStore {
    const char *override = getenv("LUMEN_PREVIEW_VERSIONS_DIR");
    NSString *target = (override && override[0] == '/')
        ? [NSString stringWithUTF8String:override]
        : [[self stateDirectory] stringByAppendingPathComponent:@"versions"];
    if (!versionsStore || ![versionsStorePath isEqual:target]) {
        [versionsStore release];
        [versionsStorePath release];
        versionsStorePath = [target copy];
        versionsStore = [[LMVersions alloc] initAt:versionsStorePath];
    }
    return versionsStore;
}

- (NSString *)versionKeyForDocument:(LPDocument *)doc {
    if (!doc || [doc isEncrypted] || [doc isLocked]) return nil;
    NSString *path = [[doc filePath] stringByStandardizingPath];
    if (![path isAbsolutePath]) return nil;
    NSString *stamp = LPFileVersion(path) ?: @"unknown";
    return [[self versionsStore] keyForPath:path fingerprint:stamp error:NULL];
}

- (BOOL)isShowingVersionHistory { return versionComparison != nil; }
- (LPVersionComparisonView *)versionComparisonView { return versionComparison; }

- (void)prepareVersionHistoryForSaveTo:(NSString *)path existingVersion:(NSString *)existingVersion {
    if (!document || [document isEncrypted] || [document isLocked]) return;
    LMVersions *store = [self versionsStore];
    NSString *docPath = [[document filePath] stringByStandardizingPath];
    if ([docPath isAbsolutePath] && ([document isDirty] || [document lastSavedMilestoneData])) {
        NSData *prior = [document lastSavedMilestoneData] ?: [document originalFileData];
        NSString *key = [self versionKeyForDocument:document];
        if (key && [prior length]) {
            NSDictionary *payload = [NSDictionary dictionaryWithObject:prior forKey:@"data"];
            if ([store preserve:payload forKey:key reason:@"Before Save" automatic:NO error:NULL]) {
                NSString *stamp = LPFileVersion(docPath);
                if (stamp && ![stamp isEqual:@"missing"])
                    [store bindKey:key toPath:docPath fingerprint:stamp error:NULL];
            }
        }
    }
    NSString *destPath = [path stringByStandardizingPath];
    if ([destPath isAbsolutePath] && ![destPath isEqual:docPath] &&
        existingVersion && ![existingVersion isEqual:@"missing"]) {
        NSData *existingBytes = [NSData dataWithContentsOfFile:destPath];
        NSString *destKey = [store keyForPath:destPath fingerprint:existingVersion error:NULL];
        if (destKey && [existingBytes length]) {
            [store preserve:[NSDictionary dictionaryWithObject:existingBytes forKey:@"data"]
                     forKey:destKey reason:@"Before Save" automatic:NO error:NULL];
        }
    }
}

- (void)recordSavedVersionAtPath:(NSString *)path {
    if (!document || [document isEncrypted] || [document isLocked] || ![path isAbsolutePath]) return;
    NSString *stdPath = [path stringByStandardizingPath];
    NSData *savedBytes = [NSData dataWithContentsOfFile:stdPath];
    if ([savedBytes length]) [document setLastSavedMilestoneData:savedBytes];
    NSString *stamp = LPFileVersion(stdPath);
    if (stamp && ![stamp isEqual:@"missing"]) {
        NSString *key = [[self versionsStore] keyForPath:stdPath fingerprint:stamp error:NULL];
        if (key) [[self versionsStore] bindKey:key toPath:stdPath fingerprint:stamp error:NULL];
    }
}

- (NSData *)versionDataForIdentifier:(NSString *)identifier {
    if (!document || ![identifier length]) return nil;
    NSString *path = [[document filePath] stringByStandardizingPath];
    NSString *key = [self versionKeyForDocument:document];
    return [[self versionsStore] dataFor:key version:identifier filePath:path error:NULL];
}

- (void)setRegularViewsHiddenForHistory:(BOOL)hidden {
    NSView *views[] = {
        openBtn, sidebarBtn, zoomGroup, fitBtn, rotLeftBtn, rotRightBtn, cropBtn, markupBtn,
        copyImageBtn, searchField, searchPrevBtn, searchNextBtn, inspectorBtn, exportBtn, moreBtn,
        findBarView, markupBarView, cropBarView, sideModeSegments, sidebarScroll, sidebarDivider,
        canvasScroll, inspectorScroll, backBtn, textNotice, prevPageBtn, nextPageBtn,
        bannerDismissBtn, progress, openLoader, welcomeOpenBtn
    };
    for (size_t i = 0; i < sizeof(views) / sizeof(views[0]); i++) {
        if (views[i]) [views[i] setHidden:hidden];
    }
}

- (void)showVersionHistory:(id)sender {
    (void)sender;
    if (versionComparison) { [self endVersionHistory:nil]; return; }
    if (!document || [document isLocked] || [document isEncrypted] || operation ||
        [LMReview activeIn:window] || [LMPrintSheet activeIn:window]) return;

    [self cancelPDFSearch];
    [self cancelCopy];
    [canvasView cancelInk];

    NSString *path = [[document filePath] stringByStandardizingPath];
    NSString *key = [self versionKeyForDocument:document];
    NSString *err = nil;
    NSArray *rows = [[self versionsStore] versionsFor:key filePath:path error:&err];
    if (!rows) {
        [self setStatusBanner:err ?: @"Version history is unavailable right now." isError:YES];
        return;
    }

    NSData *curBytes = [document serializedDocumentData:NULL];
    LPDocument *curSnap = [document exportSnapshot];
    [curSnap ensurePopplerLoaded];

    [versionReturnFocus release];
    versionReturnFocus = [[window firstResponder] retain];
    versionComparedRevision = [document revision];

    CGFloat top = LMHeaderClass() ? LMSizeHeader : 0;
    NSRect b = [surface bounds];
    NSRect frame = NSMakeRect(0, top, NSWidth(b), MAX(1.0, NSHeight(b) - top));
    versionComparison = [[LPVersionComparisonView alloc] initWithFrame:frame];
    [versionComparison setAutoresizingMask:NSViewWidthSizable | NSViewHeightSizable];
    LMLayoutHeaderStrip(surface, tabStrip, NO, 0, 0, 0);
    [self setRegularViewsHiddenForHistory:YES];
    [surface addSubview:versionComparison];
    NSString *title = activeTab ? [self titleForTab:activeTab] : [document fileName];
    [versionComparison configureTitle:title currentDoc:curSnap currentData:curBytes
                                 versions:rows page:currentPage controller:self];
    [versionComparison focusSelection];
}

- (void)endVersionHistory:(id)sender {
    (void)sender;
    if (!versionComparison) return;
    [window makeFirstResponder:nil];
    [versionComparison removeFromSuperview];
    [versionComparison autorelease];
    versionComparison = nil;
    [self layoutMainWindow];
    [self refreshDocumentViews];
    if (!versionReturnFocus ||
        ([versionReturnFocus isKindOfClass:[NSView class]] && [(NSView *)versionReturnFocus isHiddenOrHasHiddenAncestor]) ||
        ![window makeFirstResponder:versionReturnFocus]) {
        [window makeFirstResponder:canvasView];
    }
    [versionReturnFocus release];
    versionReturnFocus = nil;
}

- (void)versionComparisonCommand:(NSString *)command version:(NSString *)identifier {
    if (!versionComparison || [LMReview activeIn:window] || [LMPrintSheet activeIn:window]) return;
    if ([command isEqual:@"Done"]) {
        [self endVersionHistory:nil];
        return;
    }
    NSData *bytes = [self versionDataForIdentifier:identifier];
    if (![bytes length]) {
        [versionComparison setStatus:@"That version is no longer available."];
        return;
    }
    if ([command isEqual:@"Save a Copy…"]) {
        NSString *ext = [[document fileName] pathExtension];
        if (![ext length]) ext = ([document kind] == LPDocumentKindPDF) ? @"pdf" : @"png";
        const char *testCopy = getenv("LUMEN_PREVIEW_HISTORY_COPY_PATH");
        NSString *dest = nil;
        if (testCopy && testCopy[0]) {
            dest = [NSString stringWithUTF8String:testCopy];
        } else {
            NSSavePanel *panel = [NSSavePanel savePanel];
            [panel setTitle:@"Save Version Copy"];
            [panel setRequiredFileType:ext];
            NSString *base = [[document fileName] stringByDeletingPathExtension];
            NSString *suggested = [NSString stringWithFormat:@"%@-version.%@", base, ext];
            NSString *dir = [[document filePath] stringByDeletingLastPathComponent];
            if ([panel runModalForDirectory:dir file:suggested] != NSOKButton) return;
            dest = [panel filename];
        }
        NSError *writeErr = nil;
        if (LPWriteDataAtomically(bytes, dest, &writeErr)) {
            LMRecentRecord(dest, @"Preview");
            [versionComparison setStatus:@"Copy saved"];
        } else {
            [versionComparison setStatus:[writeErr localizedDescription] ?: @"Could not save a copy."];
        }
        return;
    }
    if (![command isEqual:@"Restore This Version"]) return;
    if ([document revision] != versionComparedRevision) {
        [self endVersionHistory:nil];
        [self showVersionHistory:nil];
        [versionComparison setStatus:@"Current document changed. Review before restoring."];
        return;
    }
    NSError *docErr = nil;
    LPDocument *historical = [LPDocument documentWithData:bytes fileName:[document fileName] error:&docErr];
    if (!historical) {
        [versionComparison setStatus:[docErr localizedDescription] ?: @"Could not open that version."];
        return;
    }
    NSError *serErr = nil;
    NSData *workingBytes = [document serializedDocumentData:&serErr];
    if (![workingBytes length]) {
        [versionComparison setStatus:@"Could not preserve the current copy before restoring."];
        return;
    }
    NSString *key = [self versionKeyForDocument:document];
    NSString *presErr = nil;
    if (!key || ![[self versionsStore] preserve:[NSDictionary dictionaryWithObject:workingBytes forKey:@"data"]
                                          forKey:key reason:@"Before Restore" automatic:NO error:&presErr]) {
        [versionComparison setStatus:presErr ?: @"Could not preserve the current copy before restoring."];
        return;
    }
    if (![document replaceContentsWithDocument:historical currentPage:currentPage]) {
        [versionComparison setStatus:@"Could not restore this version."];
        return;
    }
    if (currentPage >= [document pageCount])
        currentPage = [document pageCount] > 0 ? [document pageCount] - 1 : 0;
    [self endVersionHistory:nil];
    [self scrollToPage:currentPage];
    [self queueDraft];
    [self setStatusBanner:@"Restored version. Save a copy to keep it, or press Ctrl+Z to undo." isError:NO];
}

- (void)revealInFilesAction:(id)sender {
    (void)sender;
    if (!document || operation) return;
    NSString *path = [document filePath];
    if (![path isAbsolutePath]) return;
    if (![[NSFileManager defaultManager] fileExistsAtPath:path]) {
        [self setStatusBanner:@"That file is no longer in its folder." isError:YES];
        return;
    }
    const char *recordPath = getenv("LUMEN_TEST_REVEAL_FILE");
    if (recordPath && recordPath[0]) {
        [path writeToFile:[NSString stringWithUTF8String:recordPath]
               atomically:YES encoding:NSUTF8StringEncoding error:NULL];
        return;
    }
    NSString *uri = [[[NSURL fileURLWithPath:path] absoluteString]
        stringByReplacingOccurrencesOfString:@"'" withString:@"%27"];
    NSTask *task = [[[NSTask alloc] init] autorelease];
    [task setLaunchPath:@"/usr/bin/gdbus"];
    [task setArguments:[NSArray arrayWithObjects:
        @"call", @"--session",
        @"--dest", @"org.freedesktop.FileManager1",
        @"--object-path", @"/org/freedesktop/FileManager1",
        @"--method", @"org.freedesktop.FileManager1.ShowItems",
        [NSString stringWithFormat:@"['%@']", uri], @"", nil]];
    [task setStandardOutput:[NSFileHandle fileHandleWithNullDevice]];
    [task setStandardError:[NSFileHandle fileHandleWithNullDevice]];
    @try {
        [task launch];
    } @catch (NSException *exception) {
        (void)exception;
        NSTask *fallback = [[[NSTask alloc] init] autorelease];
        [fallback setLaunchPath:@"/usr/bin/xdg-open"];
        [fallback setArguments:[NSArray arrayWithObject:[path stringByDeletingLastPathComponent]]];
        [fallback setStandardOutput:[NSFileHandle fileHandleWithNullDevice]];
        [fallback setStandardError:[NSFileHandle fileHandleWithNullDevice]];
        @try { [fallback launch]; } @catch (NSException *ignored) { (void)ignored; }
    }
}

@end
