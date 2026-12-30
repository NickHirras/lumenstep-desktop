// SPDX-License-Identifier: GPL-3.0-or-later
// Lumen Reader — First-Run Interest Onboarding & Unified "Add Feeds" Views (Option C)

static NSString *lrFormatSubscribers(NSInteger count) {
    if (count >= 1000000) {
        double m = count / 1000000.0;
        return [NSString stringWithFormat:(fabs(m - round(m)) < 0.05 ? @"%.0fM subscribers" : @"%.1fM subscribers"), m];
    }
    if (count >= 1000) {
        double k = count / 1000.0;
        return [NSString stringWithFormat:(fabs(k - round(k)) < 0.05 ? @"%.0fk subscribers" : @"%.1fk subscribers"), k];
    }
    if (count > 0) return [NSString stringWithFormat:@"%ld subscribers", (long)count];
    return nil;
}

static NSString *lrMonogramForTitle(NSString *title) {
    NSString *raw = [title stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    if (![raw length]) return @"FD";
    NSArray *words = [raw componentsSeparatedByCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    NSMutableArray *clean = [NSMutableArray array];
    NSCharacterSet *alnum = [NSCharacterSet alphanumericCharacterSet];
    for (NSString *w in words) {
        NSMutableString *s = [NSMutableString string];
        for (NSUInteger i = 0; i < [w length]; i++) {
            unichar c = [w characterAtIndex:i];
            if ([alnum characterIsMember:c]) [s appendFormat:@"%C", c];
        }
        if ([s length]) [clean addObject:s];
    }
    if ([clean count] >= 2) {
        return [[NSString stringWithFormat:@"%C%C",
            [[clean objectAtIndex:0] characterAtIndex:0],
            [[clean objectAtIndex:1] characterAtIndex:0]] uppercaseString];
    }
    if ([clean count] == 1) {
        NSString *w0 = [clean objectAtIndex:0];
        return [[w0 substringToIndex:([w0 length] >= 2 ? 2 : 1)] uppercaseString];
    }
    return @"FD";
}

static NSDictionary *lrWrappedAttrs(CGFloat size, NSInteger weight, unsigned color, NSTextAlignment align) {
    NSMutableParagraphStyle *ps = [[[NSMutableParagraphStyle alloc] init] autorelease];
    [ps setAlignment:align];
    [ps setLineBreakMode:NSLineBreakByWordWrapping];
    return [NSDictionary dictionaryWithObjectsAndKeys:
        LMFontWeight(size, weight), NSFontAttributeName,
        LMRawColor(color), NSForegroundColorAttributeName,
        ps, NSParagraphStyleAttributeName,
        nil];
}

static CGFloat lrMeasureButtonWidth(NSString *title, CGFloat scale, CGFloat minW) {
    CGFloat w = ceil(LMStableTextWidth(title ?: @"", LMTypeActionSize * scale, LMTypeSemiBoldWeight)) + 2.0 * LMSizeButtonPad;
    return MAX(minW, w);
}

// ============================================================================
// LRDiscoveryListView — Keyboard- & AT-SPI-accessible scrollable feed results
// ============================================================================

@interface LRDiscoveryListView : LMRowList {
    LRReaderController *owner; // non-owning
    NSArray *items;
    CGFloat scale, rowHeight, target;
    BOOL rtl;
    NSString *emptyMessage;
}
- (id)initWithOwner:(LRReaderController *)controller;
- (void)publish:(NSArray *)feeds emptyMessage:(NSString *)msg;
- (void)resizeForWidth:(CGFloat)width scale:(CGFloat)factor rtl:(BOOL)mirror target:(CGFloat)minimum;
- (NSArray *)items;
- (NSRect)addButtonRectForRow:(NSRect)row;
@end

@implementation LRDiscoveryListView
- (id)initWithOwner:(LRReaderController *)controller {
    if ((self = [super initWithFrame:NSMakeRect(0, 0, 300, 200)])) {
        owner = controller;
        scale = 1.0;
        target = LMSizeTarget;
        rowHeight = 60.0;
    }
    return self;
}
- (void)dealloc {
    [items release];
    [emptyMessage release];
    [super dealloc];
}
- (NSUserInterfaceLayoutDirection)userInterfaceLayoutDirection {
    return rtl ? NSUserInterfaceLayoutDirectionRightToLeft : NSUserInterfaceLayoutDirectionLeftToRight;
}
- (NSString *)accessibilityLabel { return @"Suggested Feeds"; }
- (NSArray *)items { return items; }

- (NSRect)rectForRow:(NSUInteger)i {
    return NSMakeRect(LMSpace2, LMSpace2 + i * rowHeight, MAX(0, NSWidth([self bounds]) - 2 * LMSpace2), rowHeight);
}

- (void)resizeForWidth:(CGFloat)width scale:(CGFloat)factor rtl:(BOOL)mirror target:(CGFloat)minimum {
    scale = factor > 0 ? factor : 1.0;
    rtl = mirror;
    target = minimum > 0 ? minimum : LMSizeTarget;
    rowHeight = MAX(target + LMSpace6, ceil((LMTypeLabelHeight + LMTypeCaptionHeight) * scale) + LMSpace6);
    CGFloat minH = [[self enclosingScrollView] contentSize].height;
    [self setFrameSize:NSMakeSize(MAX(1, width), MAX(minH, [items count] * rowHeight + 2 * LMSpace2))];
    [self setNeedsDisplay:YES];
}

- (void)publish:(NSArray *)feeds emptyMessage:(NSString *)msg {
    [items release];
    items = [feeds copy] ?: [[NSArray alloc] init];
    [emptyMessage release];
    emptyMessage = [msg copy];
    NSMutableArray *keys = [NSMutableArray arrayWithCapacity:[items count]];
    for (LRDiscoveredFeed *df in items) [keys addObject:[df feedURL] ?: [df title] ?: @""];
    [self publishRows:keys selected:[keys firstObject]];
    NSSize cs = [[self enclosingScrollView] contentSize];
    [self resizeForWidth:cs.width > 0 ? cs.width : NSWidth([self bounds]) scale:scale rtl:rtl target:target];
}

- (NSString *)findTitleForRow:(NSUInteger)i { return i < [items count] ? [(LRDiscoveredFeed *)[items objectAtIndex:i] title] : nil; }
- (NSString *)lumenAccessibilityLabelAtIndex:(NSUInteger)i {
    if (i >= [items count]) return nil;
    LRDiscoveredFeed *df = [items objectAtIndex:i];
    BOOL added = [[owner store] feedWithURL:[df feedURL]] != nil;
    return [NSString stringWithFormat:@"%@, %@, %@, %@",
        [df title] ?: @"",
        [df source] ?: @"",
        [df subtitle] ?: @"",
        added ? @"Added" : @"Add"];
}

- (BOOL)selectRow:(NSUInteger)i {
    return i < [items count];
}

- (BOOL)activateRow:(NSUInteger)i {
    if (i >= [items count]) return NO;
    LRDiscoveredFeed *df = [items objectAtIndex:i];
    if (![[owner store] feedWithURL:[df feedURL]]) {
        [owner addDiscoveredFeed:df];
        [self setNeedsDisplay:YES];
    }
    return YES;
}

- (void)keyDown:(NSEvent *)event {
    if ([self findByTyping:event]) return;
    NSString *s = [event charactersIgnoringModifiers];
    if ([s isEqualToString:@" "] || [s isEqualToString:@"\r"] || [s isEqualToString:@"\n"]) {
        NSUInteger i = [rowSelection focusIndex];
        if (i < [items count]) {
            [self activateRow:i];
            return;
        }
    }
    [super keyDown:event];
}

- (NSRect)addButtonRectForRow:(NSRect)row {
    CGFloat bw = MAX(72.0 * scale, ceil(LMStableTextWidth(@"Added", LMTypeActionSize * scale, LMTypeSemiBoldWeight)) + 2.0 * LMSpace4);
    bw = MIN(bw, MAX(60.0, NSWidth(row) * 0.35));
    CGFloat bh = MIN(target, MAX(28.0, NSHeight(row) - LMSpace3));
    return LMLogicalRect(row, NSMakeRect(NSMaxX(row) - bw - LMSpace3, round(NSMidY(row) - bh / 2.0), bw, bh), rtl);
}

- (NSUInteger)indexAt:(NSPoint)point {
    if (point.y < LMSpace2) return NSNotFound;
    NSUInteger i = (NSUInteger)floor((point.y - LMSpace2) / rowHeight);
    return (i < [items count] && NSPointInRect(point, [self rectForRow:i])) ? i : NSNotFound;
}

- (void)mouseDown:(NSEvent *)event {
    NSPoint p = [self convertPoint:[event locationInWindow] fromView:nil];
    NSUInteger i = [self indexAt:p];
    if (i == NSNotFound) return;
    [[self window] makeFirstResponder:self];
    [rowSelection focusIndex:i];
    NSRect row = [self rectForRow:i];
    if (NSPointInRect(p, [self addButtonRectForRow:row]) || [event clickCount] >= 2) {
        [self activateRow:i];
    } else {
        [self setNeedsDisplay:YES];
    }
}

- (void)drawRect:(NSRect)dirty {
    LMPalette p = LMPaletteCurrent();
    [LMRawColor(p.canvas) setFill];
    NSRectFill(dirty);

    if (![items count]) {
        NSString *msg = [emptyMessage length] ? emptyMessage : @"No feeds found.";
        NSRect msgBox = NSInsetRect(NSMakeRect(0, LMSpace5, NSWidth([self bounds]), 64.0 * scale), LMSpace5, 0);
        labelAligned(msg, msgBox, LMTypeLabelSize * scale, NO, p.mutedStrong, NSCenterTextAlignment);
        return;
    }

    NSUInteger firstRow = (NSUInteger)floor(MAX(0, NSMinY(dirty) - LMSpace2) / rowHeight);
    NSUInteger selIdx = [[rowSelection indexes] firstIndex];
    if (selIdx != NSNotFound && selIdx < firstRow && selIdx < [items count]) {
        [self drawSelectionForRow:selIdx inRect:[self rectForRow:selIdx]];
    }

    for (NSUInteger i = firstRow; i < [items count]; i++) {
        NSRect row = [self rectForRow:i];
        if (NSMinY(row) > NSMaxY(dirty)) {
            if (selIdx != NSNotFound && selIdx >= i && selIdx < [items count]) {
                [self drawSelectionForRow:selIdx inRect:[self rectForRow:selIdx]];
            }
            break;
        }
        [self drawSelectionForRow:i inRect:row];

        LRDiscoveredFeed *df = [items objectAtIndex:i];
        BOOL added = [[owner store] feedWithURL:[df feedURL]] != nil;
        NSRect btnRect = [self addButtonRectForRow:row];

        // Subtle inset divider between rows
        if (i + 1 < [items count]) {
            [LMRawColor(p.border) setFill];
            NSRectFill(NSMakeRect(NSMinX(row) + LMSpace3, NSMaxY(row) - 1, MAX(0, NSWidth(row) - 2 * LMSpace3), 1));
        }

        // Colored monogram badge
        CGFloat badgeSide = round(28.0 * MIN(1.3, scale));
        NSRect badge = LMLogicalRect(row, NSMakeRect(NSMinX(row) + LMSpace3, round(NSMidY(row) - badgeSide / 2.0), badgeSide, badgeSide), rtl);
        unsigned bg = LMAccentForWhiteText([LRStore accentColorForSeed:[df feedURL] ?: [df title] ?: @"feed"]);
        NSBezierPath *bp = [NSBezierPath bezierPathWithRoundedRect:badge xRadius:LMRadiusControl yRadius:LMRadiusControl];
        [LMRawColor(bg) setFill];
        [bp fill];
        NSString *mono = [[df source] isEqualToString:@"Feedle"] ? @"#" : lrMonogramForTitle([df title]);
        labelAligned(mono, badge, 10.5 * MIN(1.3, scale), YES, LMPaletteLightCanvas, NSCenterTextAlignment);

        // Source pill
        NSString *srcLabel = [df source] ?: @"Feed";
        NSDictionary *srcAttrs = [NSDictionary dictionaryWithObject:LMFont(LMTypeCaptionSize * MIN(1.2, scale), YES) forKey:NSFontAttributeName];
        CGFloat srcW = ceil([srcLabel sizeWithAttributes:srcAttrs].width) + LMSpace3;
        CGFloat leadX = NSMinX(row) + LMSpace3 + badgeSide + LMSpace3;
        CGFloat rightSpace = NSWidth(btnRect) + LMSpace4;
        CGFloat textW = MAX(40.0, NSWidth(row) - (leadX - NSMinX(row)) - rightSpace - LMSpace2);
        CGFloat showSrc = (textW > srcW + 110.0) ? srcW : 0.0;
        if (showSrc > 0.0) {
            CGFloat srcH = ceil(LMTypeCaptionHeight * MIN(1.2, scale)) + 2.0;
            NSRect srcRect = LMLogicalRect(row, NSMakeRect(NSMaxX(row) - rightSpace - srcW, round(NSMidY(row) - srcH / 2.0), srcW, srcH), rtl);
            [LMRawColor(p.windowBg) setFill];
            [[NSBezierPath bezierPathWithRoundedRect:srcRect xRadius:srcH / 2.0 yRadius:srcH / 2.0] fill];
            labelAligned(srcLabel, srcRect, LMTypeCaptionSize * MIN(1.2, scale), YES, p.mutedStrong, NSCenterTextAlignment);
            textW -= (srcW + LMSpace2);
        }

        // Title and 1-line description/subscribers
        CGFloat titleH = ceil(LMTypeLabelHeight * scale);
        CGFloat subH = ceil(LMTypeCaptionHeight * scale);
        CGFloat totalTextH = titleH + 2.0 + subH;
        CGFloat ty = round(NSMidY(row) - totalTextH / 2.0);
        NSRect titleBox = LMLogicalRect(row, NSMakeRect(leadX, ty, textW, titleH), rtl);
        NSRect subBox = LMLogicalRect(row, NSMakeRect(leadX, ty + titleH + 2.0, textW, subH), rtl);

        label([df title] ?: [df feedURL], titleBox, LMTypeLabelSize * scale, YES, p.ink, rtl);

        NSString *subText = [df subtitle] ?: @"";
        NSString *subsFmt = lrFormatSubscribers([df subscribers]);
        if (subsFmt) {
            subText = [subText length] ? [NSString stringWithFormat:@"%@  ·  %@", subsFmt, subText] : subsFmt;
        } else if (![subText length] && [[df categoryName] length]) {
            subText = [df categoryName];
        }
        label(subText, subBox, LMTypeCaptionSize * scale, NO, p.mutedStrong, rtl);

        // Trailing Add / Added pill button
        NSRect face = NSInsetRect(btnRect, 0.5, 0.5);
        CGFloat rad = added ? MIN((CGFloat)LMRadiusControlSelected, NSHeight(face) / 2.0) : MIN((CGFloat)LMRadiusButton, NSHeight(face) / 2.0);
        NSBezierPath *pill = [NSBezierPath bezierPathWithRoundedRect:face xRadius:rad yRadius:rad];
        [LMRawColor(added ? p.accentSoft : p.buttonBg) setFill];
        [pill fill];
        [LMRawColor(added ? p.accentBorder : (p.buttonBorder ?: p.outline)) setStroke];
        [pill setLineWidth:LMStrokeRule];
        [pill stroke];
        labelAligned(added ? @"✓ Added" : @"+ Add", face, LMTypeActionSize * MIN(1.25, scale), YES,
                     added ? p.accentText : p.ink, NSCenterTextAlignment);
    }
}
@end

// ============================================================================
// LREmptyOnboardingView — First-Run "What do you like to read?" Interest Picker
// ============================================================================

@interface LREmptyOnboardingView : NSView {
    LRReaderController *owner; // non-owning
    LMScrollView *scrollView;
    NSView *docView;
    NSMutableArray *categoryButtons;
    NSMutableArray *feedToggleButtons;
    NSMutableSet *selectedCategoryIds;
    NSMutableSet *excludedFeedURLs;
    LMBarButton *customizeButton;
    LMBarButton *addressButton;
    LMBarButton *importButton;
    LMBarButton *startButton;
    BOOL customizeExpanded;
    CGFloat scale;
    BOOL touch, rtl;
    NSRect headlineRect, subtitleRect, plateRect, plateTitleRect;
    NSString *plateSummary;
}
- (id)initWithOwner:(LRReaderController *)controller;
- (void)setTextScale:(CGFloat)s touch:(BOOL)t rtl:(BOOL)r;
- (void)refreshAppearanceAndLayout;
- (void)focusPrimaryControl;
- (NSSet *)selectedCategoryIds;
- (NSArray *)effectiveFeeds;
- (NSArray *)activePoolFeeds;
- (LMBarButton *)startButton;
- (LMBarButton *)addressButton;
- (LMBarButton *)importButton;
- (void)toggleCategoryAtIndex:(NSUInteger)index;
- (void)toggleCustomizeFeeds:(id)sender;
- (void)toggleFeedAtIndex:(NSUInteger)index;
- (BOOL)isCustomizeExpanded;
@end

@interface LREmptyOnboardingDocView : NSView {
@public
    LREmptyOnboardingView *host; // non-owning
}
@end

@interface LREmptyOnboardingView (Drawing)
- (void)drawDocumentRect:(NSRect)dirty inView:(NSView *)v;
@end

@implementation LREmptyOnboardingDocView
- (BOOL)isFlipped { return YES; }
- (void)drawRect:(NSRect)dirty {
    [host drawDocumentRect:dirty inView:self];
}
@end

@implementation LREmptyOnboardingView
- (BOOL)isFlipped { return YES; }

- (id)initWithOwner:(LRReaderController *)controller {
    if ((self = [super initWithFrame:NSZeroRect])) {
        owner = controller;
        scale = 1.0;
        selectedCategoryIds = [[NSMutableSet alloc] init];
        excludedFeedURLs = [[NSMutableSet alloc] init];
        categoryButtons = [[NSMutableArray alloc] init];
        feedToggleButtons = [[NSMutableArray alloc] init];

        scrollView = [[[LMScrollView alloc] initWithFrame:NSZeroRect] autorelease];
        [scrollView setBorderType:NSNoBorder];
        [scrollView setHasVerticalScroller:YES];
        [scrollView setDrawsBackground:NO];

        LREmptyOnboardingDocView *dv = [[[LREmptyOnboardingDocView alloc] initWithFrame:NSMakeRect(0, 0, 600, 500)] autorelease];
        dv->host = self;
        docView = dv;
        [scrollView setDocumentView:docView];
        [self addSubview:scrollView];

        NSArray *cats = [[LRStarterCatalog sharedCatalog] categories];
        for (NSUInteger i = 0; i < [cats count]; i++) {
            LRDiscoveryCategory *cat = [cats objectAtIndex:i];
            LMBarButton *chip = [[[LMBarButton alloc] initWithFrame:NSZeroRect] autorelease];
            [chip setTag:(NSInteger)i];
            [chip setOutlined:YES];
            [chip setTarget:self];
            [chip setAction:@selector(categoryButtonClicked:)];
            [chip setToolTip:[cat summary] ?: [cat name]];
            [docView addSubview:chip];
            [categoryButtons addObject:chip];
        }

        customizeButton = [[[LMBarButton alloc] initWithFrame:NSZeroRect] autorelease];
        [customizeButton setOutlined:YES];
        [customizeButton setTarget:self];
        [customizeButton setAction:@selector(toggleCustomizeFeeds:)];
        [docView addSubview:customizeButton];

        addressButton = [[[LMBarButton alloc] initWithFrame:NSZeroRect] autorelease];
        [addressButton setOutlined:YES];
        [addressButton setTarget:owner];
        [addressButton setAction:@selector(showSubscribePanel:)];
        [docView addSubview:addressButton];

        importButton = [[[LMBarButton alloc] initWithFrame:NSZeroRect] autorelease];
        [importButton setOutlined:YES];
        [importButton setTarget:owner];
        [importButton setAction:@selector(importOPMLAction:)];
        [docView addSubview:importButton];

        startButton = [[[LMBarButton alloc] initWithFrame:NSZeroRect] autorelease];
        [startButton setPrimary:YES];
        [startButton setTarget:self];
        [startButton setAction:@selector(commitStarterSelection:)];
        [docView addSubview:startButton];

        [self refreshAppearanceAndLayout];
    }
    return self;
}

- (void)dealloc {
    [categoryButtons release];
    [feedToggleButtons release];
    [selectedCategoryIds release];
    [excludedFeedURLs release];
    [plateSummary release];
    [super dealloc];
}

- (NSSet *)selectedCategoryIds { return [[selectedCategoryIds copy] autorelease]; }
- (LMBarButton *)startButton { return startButton; }
- (LMBarButton *)addressButton { return addressButton; }
- (LMBarButton *)importButton { return importButton; }
- (BOOL)isCustomizeExpanded { return customizeExpanded; }

- (NSArray *)activePoolFeeds {
    LRStarterCatalog *cat = [LRStarterCatalog sharedCatalog];
    if (![selectedCategoryIds count]) return [cat essentialFeeds];
    NSMutableArray *pool = [NSMutableArray array];
    NSMutableSet *seen = [NSMutableSet set];
    for (LRDiscoveryCategory *c in [cat categories]) {
        if (![selectedCategoryIds containsObject:[c categoryId]]) continue;
        for (LRDiscoveredFeed *df in [c feeds]) {
            if (![seen containsObject:[df feedURL]]) {
                [seen addObject:[df feedURL]];
                [pool addObject:df];
            }
        }
    }
    return pool;
}

- (NSArray *)effectiveFeeds {
    NSMutableArray *out = [NSMutableArray array];
    for (LRDiscoveredFeed *df in [self activePoolFeeds]) {
        if (![excludedFeedURLs containsObject:[df feedURL]]) [out addObject:df];
    }
    return out;
}

- (void)rebuildFeedToggleButtons {
    for (NSView *v in feedToggleButtons) [v removeFromSuperview];
    [feedToggleButtons removeAllObjects];
    if (!customizeExpanded) return;
    NSArray *pool = [self activePoolFeeds];
    for (NSUInteger i = 0; i < [pool count]; i++) {
        LRDiscoveredFeed *df = [pool objectAtIndex:i];
        LMBarButton *btn = [[[LMBarButton alloc] initWithFrame:NSZeroRect] autorelease];
        [btn setTag:(NSInteger)i];
        [btn setOutlined:YES];
        [btn setTarget:self];
        [btn setAction:@selector(feedToggleClicked:)];
        [btn setToolTip:[df subtitle] ?: [df feedURL]];
        [docView addSubview:btn];
        [feedToggleButtons addObject:btn];
    }
}

- (void)categoryButtonClicked:(id)sender {
    [self toggleCategoryAtIndex:(NSUInteger)[sender tag]];
}

- (void)toggleCategoryAtIndex:(NSUInteger)index {
    NSArray *cats = [[LRStarterCatalog sharedCatalog] categories];
    if (index >= [cats count]) return;
    NSString *cid = [[cats objectAtIndex:index] categoryId];
    if ([selectedCategoryIds containsObject:cid]) [selectedCategoryIds removeObject:cid];
    else [selectedCategoryIds addObject:cid];
    if (customizeExpanded) [self rebuildFeedToggleButtons];
    [self refreshAppearanceAndLayout];
}

- (void)toggleCustomizeFeeds:(id)sender {
    (void)sender;
    customizeExpanded = !customizeExpanded;
    [self rebuildFeedToggleButtons];
    [self refreshAppearanceAndLayout];
}

- (void)feedToggleClicked:(id)sender {
    [self toggleFeedAtIndex:(NSUInteger)[sender tag]];
}

- (void)toggleFeedAtIndex:(NSUInteger)index {
    NSArray *pool = [self activePoolFeeds];
    if (index >= [pool count]) return;
    NSString *url = [[pool objectAtIndex:index] feedURL];
    if ([excludedFeedURLs containsObject:url]) [excludedFeedURLs removeObject:url];
    else [excludedFeedURLs addObject:url];
    [self refreshAppearanceAndLayout];
}

- (void)commitStarterSelection:(id)sender {
    (void)sender;
    NSArray *chosen = [self effectiveFeeds];
    if (![chosen count]) return;
    [owner subscribeToFeeds:chosen];
}

- (void)setTextScale:(CGFloat)s touch:(BOOL)t rtl:(BOOL)r {
    scale = MAX(1.0, MIN(2.0, s));
    touch = t;
    rtl = r;
    [scrollView setScrollTextScale:scale];
    [self refreshAppearanceAndLayout];
}

- (void)focusPrimaryControl {
    if ([categoryButtons count]) [[self window] makeFirstResponder:[categoryButtons objectAtIndex:0]];
    else [[self window] makeFirstResponder:startButton];
}

- (void)setFrame:(NSRect)frameRect {
    [super setFrame:frameRect];
    [self refreshAppearanceAndLayout];
}

- (void)refreshAppearanceAndLayout {
    NSRect b = [self bounds];
    [scrollView setFrame:b];
    CGFloat viewW = MAX(120.0, [scrollView contentSize].width > 0 ? [scrollView contentSize].width : NSWidth(b));
    CGFloat viewH = MAX(120.0, [scrollView contentSize].height > 0 ? [scrollView contentSize].height : NSHeight(b));
    CGFloat inset = LMPageInset(viewW);
    CGFloat colW = MIN(660.0, MAX(120.0, viewW - 2.0 * inset));
    CGFloat colX = round((viewW - colW) / 2.0);
    CGFloat btnH = MAX(touch ? LMSizeTouchTarget : LMSizeTarget, ceil(LMTypeActionHeight * scale) + LMSpace3);
    LMPalette p = LMPaletteCurrent();

    NSString *title = @"What do you like to read?";
    NSString *subtitle = @"Pick a few interests to start with popular feeds organized into folders. Nothing connects until you start.";
    CGFloat titleH = ceil(NSHeight([title boundingRectWithSize:NSMakeSize(colW, 400.0)
        options:NSStringDrawingUsesLineFragmentOrigin
        attributes:lrWrappedAttrs(LMTypeTitleSize * scale, 600, p.ink, NSCenterTextAlignment)])) + 4.0;
    CGFloat subH = ceil(NSHeight([subtitle boundingRectWithSize:NSMakeSize(colW, 400.0)
        options:NSStringDrawingUsesLineFragmentOrigin
        attributes:lrWrappedAttrs(LMTypeLabelSize * scale, 400, p.mutedStrong, NSCenterTextAlignment)])) + 4.0;

    CGFloat y = viewH > 560.0 ? LMSpace8 : LMSpace5;
    headlineRect = NSMakeRect(colX, y, colW, titleH);
    y += titleH + LMSpace2;
    subtitleRect = NSMakeRect(colX, y, colW, subH);
    y += subH + LMSpace5;

    // Flow-wrap category chips, centered per row
    NSArray *cats = [[LRStarterCatalog sharedCatalog] categories];
    CGFloat gap = LMSpace2;
    NSMutableArray *rowItems = [NSMutableArray array];
    NSMutableArray *rowWidths = [NSMutableArray array];
    CGFloat rowSum = 0.0;
    for (NSUInteger i = 0; i < [categoryButtons count]; i++) {
        LMBarButton *chip = [categoryButtons objectAtIndex:i];
        LRDiscoveryCategory *cat = [cats objectAtIndex:i];
        BOOL picked = [selectedCategoryIds containsObject:[cat categoryId]];
        NSString *labelText = picked ? [NSString stringWithFormat:@"✓ %@", [cat name]] : [cat name];
        [chip setFont:LMFont(LMTypeActionSize * scale, NO)];
        [chip configure:[cat name] label:labelText selected:picked palette:p];
        CGFloat cw = MIN(colW, lrMeasureButtonWidth(labelText, scale, 72.0));
        if ([rowItems count] && rowSum + gap + cw > colW) {
            CGFloat rx = colX + round((colW - rowSum) / 2.0);
            for (NSUInteger j = 0; j < [rowItems count]; j++) {
                CGFloat iw = [[rowWidths objectAtIndex:j] doubleValue];
                [[rowItems objectAtIndex:j] setFrame:NSMakeRect(rx, y, iw, btnH)];
                rx += iw + gap;
            }
            y += btnH + gap;
            [rowItems removeAllObjects];
            [rowWidths removeAllObjects];
            rowSum = 0.0;
        }
        [rowItems addObject:chip];
        [rowWidths addObject:[NSNumber numberWithDouble:cw]];
        rowSum += (rowSum > 0.0 ? gap : 0.0) + cw;
    }
    if ([rowItems count]) {
        CGFloat rx = colX + round((colW - rowSum) / 2.0);
        for (NSUInteger j = 0; j < [rowItems count]; j++) {
            CGFloat iw = [[rowWidths objectAtIndex:j] doubleValue];
            [[rowItems objectAtIndex:j] setFrame:NSMakeRect(rx, y, iw, btnH)];
            rx += iw + gap;
        }
        y += btnH;
    }

    y += LMSpace5;

    // Preview plate summarizing what will be added + Customize disclosure
    NSArray *pool = [self activePoolFeeds];
    NSArray *effective = [self effectiveFeeds];
    NSMutableSet *folders = [NSMutableSet set];
    for (LRDiscoveredFeed *df in effective) [folders addObject:[df categoryName] ?: @"Subscriptions"];

    [plateSummary release];
    if (![selectedCategoryIds count]) {
        plateSummary = [[NSString stringWithFormat:@"Essentials starter pack · %lu feed%@ across %lu folder%@",
            (unsigned long)[effective count], [effective count] == 1 ? @"" : @"s",
            (unsigned long)[folders count], [folders count] == 1 ? @"" : @"s"] copy];
    } else {
        plateSummary = [[NSString stringWithFormat:@"%lu folder%@ · %lu feed%@ selected",
            (unsigned long)[folders count], [folders count] == 1 ? @"" : @"s",
            (unsigned long)[effective count], [effective count] == 1 ? @"" : @"s"] copy];
    }

    NSString *custLabel = customizeExpanded ? @"Hide feeds" : @"Customize feeds";
    [customizeButton setFont:LMFont(LMTypeActionSize * scale, NO)];
    [customizeButton configure:custLabel label:custLabel selected:customizeExpanded palette:p];
    CGFloat custW = MIN(colW - 2 * LMSpace3, lrMeasureButtonWidth(custLabel, scale, 108.0));

    CGFloat platePad = LMSpace3;
    CGFloat innerW = MAX(80.0, colW - 2.0 * platePad);
    CGFloat sumH = ceil(LMTypeLabelHeight * scale);
    CGFloat plateY = y;
    CGFloat py = plateY + platePad;

    BOOL stackPlateHeader = (innerW < custW + 220.0);
    if (stackPlateHeader) {
        CGFloat wrappedH = ceil(NSHeight([plateSummary boundingRectWithSize:NSMakeSize(innerW, 120.0)
            options:NSStringDrawingUsesLineFragmentOrigin
            attributes:lrWrappedAttrs(LMTypeLabelSize * scale, 500, p.ink, rtl ? NSRightTextAlignment : NSLeftTextAlignment)])) + 2.0;
        plateTitleRect = NSMakeRect(colX + platePad, py, innerW, wrappedH);
        py += wrappedH + LMSpace2;
        [customizeButton setFrame:LMLogicalRect(NSMakeRect(colX + platePad, py, innerW, btnH),
                                                NSMakeRect(colX + platePad, py, custW, btnH), rtl)];
        py += btnH;
    } else {
        CGFloat headRowH = MAX(btnH, sumH);
        plateTitleRect = LMLogicalRect(NSMakeRect(colX + platePad, py, innerW, headRowH),
            NSMakeRect(colX + platePad, py + round((headRowH - sumH) / 2.0), innerW - custW - LMSpace2, sumH), rtl);
        [customizeButton setFrame:LMLogicalRect(NSMakeRect(colX + platePad, py, innerW, headRowH),
            NSMakeRect(colX + colW - platePad - custW, py + round((headRowH - btnH) / 2.0), custW, btnH), rtl)];
        py += headRowH;
    }

    if (customizeExpanded && [feedToggleButtons count]) {
        py += LMSpace3;
        CGFloat fx = colX + platePad;
        CGFloat fMaxX = colX + colW - platePad;
        CGFloat chipH = MAX(28.0, btnH - 4.0);
        for (NSUInteger i = 0; i < [feedToggleButtons count] && i < [pool count]; i++) {
            LMBarButton *fb = [feedToggleButtons objectAtIndex:i];
            LRDiscoveredFeed *df = [pool objectAtIndex:i];
            BOOL checked = ![excludedFeedURLs containsObject:[df feedURL]];
            NSString *ftext = checked
                ? [NSString stringWithFormat:@"✓ %@", [df title]]
                : [df title];
            [fb setFont:LMFont(LMTypeCaptionSize * scale, NO)];
            [fb configure:[df title] label:ftext selected:checked palette:p];
            CGFloat fw = MIN(innerW, ceil(LMStableTextWidth(ftext, LMTypeCaptionSize * scale, LMTypeSemiBoldWeight)) + 2.0 * LMSpace3);
            if (fx > colX + platePad && fx + fw > fMaxX) {
                fx = colX + platePad;
                py += chipH + LMSpace2;
            }
            [fb setFrame:NSMakeRect(fx, py, fw, chipH)];
            fx += fw + LMSpace2;
        }
        py += chipH;
    }
    py += platePad;
    plateRect = NSMakeRect(colX, plateY, colW, py - plateY);
    y = py + LMSpace5;

    // Action buttons (2 secondary outlined + 1 trailing primary)
    NSString *addrLabel = @"Subscribe by Address…";
    NSString *impLabel = @"Import Feed List…";
    NSString *startLabel = nil;
    if (![selectedCategoryIds count] && ![excludedFeedURLs count]) {
        startLabel = [NSString stringWithFormat:@"Start with Essentials (%lu feeds)", (unsigned long)[effective count]];
    } else if ([effective count] == 0) {
        startLabel = @"Select at least 1 feed";
    } else {
        startLabel = [NSString stringWithFormat:@"Start Reading (%lu feed%@)",
            (unsigned long)[effective count], [effective count] == 1 ? @"" : @"s"];
    }
    [addressButton setFont:LMFont(LMTypeActionSize * scale, NO)];
    [importButton setFont:LMFont(LMTypeActionSize * scale, NO)];
    [startButton setFont:LMFont(LMTypeActionSize * scale, YES)];
    [addressButton configure:addrLabel label:addrLabel selected:NO palette:p];
    [importButton configure:impLabel label:impLabel selected:NO palette:p];
    [startButton configure:startLabel label:startLabel selected:NO palette:p];
    [startButton setEnabled:[effective count] > 0];

    CGFloat wAddr = lrMeasureButtonWidth(addrLabel, scale, 120.0);
    CGFloat wImp = lrMeasureButtonWidth(impLabel, scale, 120.0);
    CGFloat wStart = lrMeasureButtonWidth(startLabel, scale, 160.0);
    CGFloat totalBtnW = wAddr + wImp + wStart + 2.0 * gap;
    if (totalBtnW <= colW) {
        CGFloat bx = colX + round((colW - totalBtnW) / 2.0);
        NSRect r0 = NSMakeRect(bx, y, wAddr, btnH);
        NSRect r1 = NSMakeRect(bx + wAddr + gap, y, wImp, btnH);
        NSRect r2 = NSMakeRect(bx + wAddr + wImp + 2.0 * gap, y, wStart, btnH);
        NSRect rowBox = NSMakeRect(colX, y, colW, btnH);
        [addressButton setFrame:LMLogicalRect(rowBox, r0, rtl)];
        [importButton setFrame:LMLogicalRect(rowBox, r1, rtl)];
        [startButton setFrame:LMLogicalRect(rowBox, r2, rtl)];
        y += btnH;
    } else {
        CGFloat stackW = MIN(colW, MAX(wStart, 260.0 * scale));
        CGFloat sx = colX + round((colW - stackW) / 2.0);
        [startButton setFrame:NSMakeRect(sx, y, stackW, btnH)]; y += btnH + gap;
        [addressButton setFrame:NSMakeRect(sx, y, stackW, btnH)]; y += btnH + gap;
        [importButton setFrame:NSMakeRect(sx, y, stackW, btnH)]; y += btnH;
    }
    y += LMSpace7;

    [docView setFrameSize:NSMakeSize(viewW, MAX(viewH, y))];
    [docView setNeedsDisplay:YES];
}

- (void)drawDocumentRect:(NSRect)dirty inView:(NSView *)v {
    (void)v;
    LMPalette p = LMPaletteCurrent();
    [LMRawColor(p.windowBg) setFill];
    NSRectFill(dirty);

    [@"What do you like to read?" drawInRect:headlineRect
        withAttributes:lrWrappedAttrs(LMTypeTitleSize * scale, 600, p.ink, NSCenterTextAlignment)];
    [@"Pick a few interests to start with popular feeds organized into folders. Nothing connects until you start."
        drawInRect:subtitleRect
        withAttributes:lrWrappedAttrs(LMTypeLabelSize * scale, 400, p.mutedStrong, NSCenterTextAlignment)];

    if (!NSIsEmptyRect(plateRect)) {
        NSBezierPath *plate = [NSBezierPath bezierPathWithRoundedRect:NSInsetRect(plateRect, 0.5, 0.5)
                                                              xRadius:LMRadiusPlate yRadius:LMRadiusPlate];
        [LMRawColor(p.controlBg) setFill];
        [plate fill];
        [LMRawColor(p.border) setStroke];
        [plate setLineWidth:LMStrokeRule];
        [plate stroke];
        if ([plateSummary length]) {
            [plateSummary drawInRect:plateTitleRect
                      withAttributes:lrWrappedAttrs(LMTypeLabelSize * scale, 500, p.ink,
                                                    rtl ? NSRightTextAlignment : NSLeftTextAlignment)];
        }
    }
}
@end

// ============================================================================
// LRAddFeedsView — Unified Option C Overlay ("Discover" | "By Address")
// ============================================================================

@interface LRAddFeedsView : NSView {
    LRReaderController *owner; // non-owning
    NSTextField *headingLabel;
    LMSegments *segmentControl;
    LMBarButton *doneButton;
    NSView *discoverContainer;
    LMBarField *discoverSearch;
    LMBarButton *searchButton;
    LMLoadingIndicator *loadingIndicator;
    NSTextField *statusLabel;
    NSMutableArray *categoryChips;
    LMBarButton *addAllButton;
    LMScrollView *resultsScroll;
    LRDiscoveryListView *resultsList;
    LMForm *addressForm;
    NSString *activeCategoryId;
    NSString *lastSearchQuery;
    NSString *statusNote;
    BOOL statusIsError;
    BOOL searching;
    CGFloat scale, headerH;
    BOOL touch, rtl;
}
- (id)initWithOwner:(LRReaderController *)controller
        addressForm:(LMForm *)form
     initialSegment:(NSInteger)segment;
- (LMForm *)addressForm;
- (NSInteger)selectedSegment;
- (void)setSelectedSegment:(NSInteger)segment focus:(BOOL)moveFocus;
- (LMBarField *)discoverSearchField;
- (LMSegments *)segmentControl;
- (LRDiscoveryListView *)resultsList;
- (void)setTextScale:(CGFloat)s touch:(BOOL)t rtl:(BOOL)r;
- (void)layoutSubviews;
- (void)reloadLocalBrowse;
- (void)refreshAddedStates;
- (void)applySearchToken:(NSUInteger)token
                   query:(NSString *)query
                 results:(NSArray *)results
              statusNote:(NSString *)note
                 isError:(BOOL)isError;
- (void)setSearching:(BOOL)flag;
@end

@interface LRAddFeedsContainer : NSView
@end
@implementation LRAddFeedsContainer
- (BOOL)isFlipped { return YES; }
@end

@implementation LRAddFeedsView
- (BOOL)isFlipped { return YES; }

- (id)initWithOwner:(LRReaderController *)controller
        addressForm:(LMForm *)form
     initialSegment:(NSInteger)segment {
    if ((self = [super initWithFrame:NSZeroRect])) {
        owner = controller;
        scale = 1.0;
        headerH = 56.0;
        activeCategoryId = [@"essentials" copy];
        categoryChips = [[NSMutableArray alloc] init];

        headingLabel = [[[NSTextField alloc] initWithFrame:NSZeroRect] autorelease];
        [headingLabel setEditable:NO];
        [headingLabel setSelectable:NO];
        [headingLabel setBezeled:NO];
        [headingLabel setDrawsBackground:NO];
        [headingLabel setStringValue:@"Add Feeds"];
        [self addSubview:headingLabel];

        segmentControl = [[[LMSegments alloc] initWithFrame:NSZeroRect
            labels:[NSArray arrayWithObjects:@"Discover", @"By Address", nil]
            target:self action:@selector(segmentChanged:)] autorelease];
        [segmentControl setEqualWidths:NO];
        [self addSubview:segmentControl];

        doneButton = [[[LMBarButton alloc] initWithFrame:NSZeroRect] autorelease];
        [doneButton setOutlined:YES];
        [doneButton setTarget:owner];
        [doneButton setAction:@selector(cancelForm:)];
        [self addSubview:doneButton];

        discoverContainer = [[[LRAddFeedsContainer alloc] initWithFrame:NSZeroRect] autorelease];
        [self addSubview:discoverContainer];

        discoverSearch = [[[LMBarField alloc] initWithFrame:NSZeroRect] autorelease];
        [discoverSearch setSearchMode:YES];
        [discoverSearch setShowsClearButton:YES];
        [discoverSearch setTarget:self];
        [discoverSearch setAction:@selector(runOnlineSearch:)];
        [discoverContainer addSubview:discoverSearch];

        searchButton = [[[LMBarButton alloc] initWithFrame:NSZeroRect] autorelease];
        [searchButton setTonal:YES];
        [searchButton setTarget:self];
        [searchButton setAction:@selector(runOnlineSearch:)];
        [discoverContainer addSubview:searchButton];

        loadingIndicator = [[[LMLoadingIndicator alloc] initWithFrame:NSMakeRect(0, 0, 18, 18)] autorelease];
        [loadingIndicator setActive:NO];
        [discoverContainer addSubview:loadingIndicator];

        statusLabel = [[[NSTextField alloc] initWithFrame:NSZeroRect] autorelease];
        [statusLabel setEditable:NO];
        [statusLabel setSelectable:NO];
        [statusLabel setBezeled:NO];
        [statusLabel setDrawsBackground:NO];
        [[statusLabel cell] setWraps:NO];
        [[statusLabel cell] setLineBreakMode:NSLineBreakByTruncatingTail];
        [discoverContainer addSubview:statusLabel];

        // Category chips: "Essentials" + all curated categories
        LMBarButton *ess = [[[LMBarButton alloc] initWithFrame:NSZeroRect] autorelease];
        [ess setTag:-1];
        [ess setOutlined:YES];
        [ess setTarget:self];
        [ess setAction:@selector(categoryChipClicked:)];
        [discoverContainer addSubview:ess];
        [categoryChips addObject:ess];

        NSArray *cats = [[LRStarterCatalog sharedCatalog] categories];
        for (NSUInteger i = 0; i < [cats count]; i++) {
            LMBarButton *chip = [[[LMBarButton alloc] initWithFrame:NSZeroRect] autorelease];
            [chip setTag:(NSInteger)i];
            [chip setOutlined:YES];
            [chip setTarget:self];
            [chip setAction:@selector(categoryChipClicked:)];
            [discoverContainer addSubview:chip];
            [categoryChips addObject:chip];
        }

        addAllButton = [[[LMBarButton alloc] initWithFrame:NSZeroRect] autorelease];
        [addAllButton setOutlined:YES];
        [addAllButton setTarget:self];
        [addAllButton setAction:@selector(addAllInCategory:)];
        [discoverContainer addSubview:addAllButton];

        resultsList = [[[LRDiscoveryListView alloc] initWithOwner:owner] autorelease];
        resultsScroll = [[[LMScrollView alloc] initWithFrame:NSZeroRect] autorelease];
        [resultsScroll setBorderType:NSNoBorder];
        [resultsScroll setHasVerticalScroller:YES];
        [resultsScroll setDrawsBackground:NO];
        [resultsScroll setDocumentView:resultsList];
        [discoverContainer addSubview:resultsScroll];

        addressForm = [form retain];
        [self addSubview:addressForm];

        [[NSNotificationCenter defaultCenter] addObserver:self
                                                 selector:@selector(discoverTextChanged:)
                                                     name:NSControlTextDidChangeNotification
                                                   object:discoverSearch];

        [self reloadLocalBrowse];
        [self setSelectedSegment:segment focus:NO];
        [self layoutSubviews];
    }
    return self;
}

- (void)dealloc {
    [[NSNotificationCenter defaultCenter] removeObserver:self];
    [addressForm release];
    [categoryChips release];
    [activeCategoryId release];
    [lastSearchQuery release];
    [statusNote release];
    [super dealloc];
}

- (LMForm *)addressForm { return addressForm; }
- (NSInteger)selectedSegment { return [segmentControl selectedIndex]; }
- (LMBarField *)discoverSearchField { return discoverSearch; }
- (LMSegments *)segmentControl { return segmentControl; }
- (LRDiscoveryListView *)resultsList { return resultsList; }

- (void)setSelectedSegment:(NSInteger)segment focus:(BOOL)moveFocus {
    NSInteger targetSeg = segment == 1 ? 1 : 0;
    NSInteger prevSeg = [segmentControl selectedIndex];
    if (targetSeg == 1 && prevSeg == 0) {
        NSString *typed = [[discoverSearch stringValue] stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
        NSTextField *urlField = [addressForm fieldForKey:@"url"];
        if (urlField && ![[urlField stringValue] length] && [LRStore webURLFromTyped:typed]) {
            [urlField setStringValue:typed];
        }
    }
    [segmentControl setSelectedIndex:targetSeg];
    BOOL isDiscover = (targetSeg == 0);
    id responder = [[self window] firstResponder];
    if ([responder isKindOfClass:[NSView class]] &&
        ([(NSView *)responder isDescendantOf:discoverContainer] ||
         [(NSView *)responder isDescendantOf:addressForm])) {
        [[self window] makeFirstResponder:nil];
    }
    [discoverContainer setHidden:!isDiscover];
    [addressForm setHidden:isDiscover];
    [self layoutSubviews];
    if (moveFocus) {
        [[self window] makeFirstResponder:isDiscover ? (NSView *)discoverSearch : (NSView *)[addressForm fieldForKey:@"url"]];
    }
}

- (void)segmentChanged:(id)sender {
    [self setSelectedSegment:[(LMSegments *)sender selectedIndex] focus:YES];
}

- (void)setTextScale:(CGFloat)s touch:(BOOL)t rtl:(BOOL)r {
    scale = MAX(1.0, MIN(2.0, s));
    touch = t;
    rtl = r;
    [addressForm setTextScale:scale touch:touch];
    [resultsScroll setScrollTextScale:scale];
    [self layoutSubviews];
}

- (void)setSearching:(BOOL)flag {
    searching = flag;
    [loadingIndicator setActive:flag];
    [loadingIndicator setWorkingDelayed:flag];
    if (flag) {
        [statusNote release];
        statusNote = [@"Searching online directory…" copy];
        statusIsError = NO;
    }
    [self layoutSubviews];
}

- (void)reloadLocalBrowse {
    NSString *q = [[discoverSearch stringValue] stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    [lastSearchQuery release];
    lastSearchQuery = [q copy];
    if ([q length]) {
        NSArray *hits = [[LRStarterCatalog sharedCatalog] searchLocalFeeds:q];
        [statusNote release];
        statusNote = [[NSString stringWithFormat:@"%lu built-in match%@. Press Return to search Feedly & Feedle.",
                       (unsigned long)[hits count], [hits count] == 1 ? @"" : @"es"] copy];
        statusIsError = NO;
        [resultsList publish:hits emptyMessage:@"No built-in matches. Press Return to search online."];
    } else {
        NSArray *feeds = [[LRStarterCatalog sharedCatalog] feedsForCategoryId:activeCategoryId];
        [statusNote release];
        statusNote = [@"Browse popular picks by topic, or press Return to search Feedly & Feedle." copy];
        statusIsError = NO;
        [resultsList publish:feeds emptyMessage:@"No curated feeds in this topic."];
    }
    [self layoutSubviews];
}

- (void)discoverTextChanged:(NSNotification *)note {
    (void)note;
    if (searching) {
        [owner cancelDiscoverySearch];
        searching = NO;
        [loadingIndicator setActive:NO];
    }
    [self reloadLocalBrowse];
}

- (void)runOnlineSearch:(id)sender {
    (void)sender;
    NSString *q = [[discoverSearch stringValue] stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    if (![q length]) {
        [self reloadLocalBrowse];
        return;
    }
    [owner runOnlineDiscoveryForQuery:q];
}

- (void)categoryChipClicked:(id)sender {
    NSInteger tag = [sender tag];
    [activeCategoryId release];
    if (tag < 0) {
        activeCategoryId = [@"essentials" copy];
    } else {
        NSArray *cats = [[LRStarterCatalog sharedCatalog] categories];
        if (tag >= 0 && (NSUInteger)tag < [cats count]) {
            activeCategoryId = [[[cats objectAtIndex:(NSUInteger)tag] categoryId] copy];
        } else {
            activeCategoryId = [@"essentials" copy];
        }
    }
    [discoverSearch setStringValue:@""];
    if (searching) {
        [owner cancelDiscoverySearch];
        searching = NO;
        [loadingIndicator setActive:NO];
    }
    [self reloadLocalBrowse];
}

- (void)addAllInCategory:(id)sender {
    (void)sender;
    NSArray *feeds = [[LRStarterCatalog sharedCatalog] feedsForCategoryId:activeCategoryId];
    NSMutableArray *unadded = [NSMutableArray array];
    for (LRDiscoveredFeed *df in feeds) {
        if (![[owner store] feedWithURL:[df feedURL]]) [unadded addObject:df];
    }
    if ([unadded count]) {
        [owner subscribeToFeeds:unadded];
        [self refreshAddedStates];
    }
}

- (void)refreshAddedStates {
    [resultsList setNeedsDisplay:YES];
    [self layoutSubviews];
}

- (void)applySearchToken:(NSUInteger)token
                   query:(NSString *)query
                 results:(NSArray *)results
              statusNote:(NSString *)note
                 isError:(BOOL)isError {
    (void)token;
    (void)query;
    searching = NO;
    [loadingIndicator setActive:NO];
    [statusNote release];
    statusNote = [note copy];
    statusIsError = isError;
    [resultsList publish:results emptyMessage:note ?: @"No feeds found."];
    [self layoutSubviews];
}

- (void)setFrame:(NSRect)frameRect {
    [super setFrame:frameRect];
    [self layoutSubviews];
}

- (void)layoutSubviews {
    NSRect b = [self bounds];
    CGFloat w = NSWidth(b), h = NSHeight(b);
    if (w < 10 || h < 10) return;

    LMPalette p = LMPaletteCurrent();
    CGFloat pad = LMPageInset(w);
    CGFloat btnH = MAX(touch ? LMSizeTouchTarget : LMSizeTarget, ceil(LMTypeActionHeight * scale) + LMSpace3);

    [headingLabel setFont:LMFontWeight(LMTypeHeadingSize * scale, 600)];
    [headingLabel setTextColor:LMRawColor(p.ink)];
    [headingLabel setAlignment:rtl ? NSRightTextAlignment : NSLeftTextAlignment];
    [doneButton setFont:LMFont(LMTypeActionSize * scale, NO)];
    [doneButton configure:@"Done" label:@"Done" selected:NO palette:p];
    [segmentControl setSegmentFont:LMFont(LMTypeActionSize * scale, NO)];

    CGFloat headW = ceil(LMStableTextWidth(@"Add Feeds", LMTypeHeadingSize * scale, 600)) + LMSpace2;
    CGFloat doneW = lrMeasureButtonWidth(@"Done", scale, 76.0);
    CGFloat segW = MAX(180.0 * scale, [segmentControl minimumSingleLineWidth]);
    CGFloat availW = MAX(100.0, w - 2.0 * pad);
    BOOL singleRow = (w >= 540.0 * scale) && (availW >= headW + segW + doneW + 2.0 * LMSpace3);

    if (singleRow) {
        headerH = btnH + 2.0 * LMSpace3;
        CGFloat cy = round((headerH - btnH) / 2.0);
        CGFloat hh = ceil(LMTypeHeadingHeight * scale);
        [headingLabel setFrame:LMLogicalRect(b, NSMakeRect(pad, round((headerH - hh) / 2.0), headW, hh), rtl)];
        [segmentControl setFrame:NSMakeRect(round((w - segW) / 2.0), cy, segW, btnH)];
        [doneButton setFrame:LMLogicalRect(b, NSMakeRect(w - pad - doneW, cy, doneW, btnH), rtl)];
    } else {
        CGFloat row1H = btnH + 2.0 * LMSpace2;
        CGFloat hh = ceil(LMTypeHeadingHeight * scale);
        [headingLabel setFrame:LMLogicalRect(b, NSMakeRect(pad, round((row1H - hh) / 2.0), MAX(40.0, availW - doneW - LMSpace2), hh), rtl)];
        [doneButton setFrame:LMLogicalRect(b, NSMakeRect(w - pad - doneW, LMSpace2, doneW, btnH), rtl)];
        CGFloat useSegW = MIN(availW, MAX(segW, 240.0 * scale));
        [segmentControl setFrame:NSMakeRect(round((w - useSegW) / 2.0), row1H, useSegW, btnH)];
        headerH = row1H + btnH + LMSpace3;
    }

    NSRect body = NSMakeRect(0, headerH, w, MAX(1, h - headerH));
    [discoverContainer setFrame:body];
    [addressForm setFrame:body];

    // Discover body layout
    CGFloat dw = NSWidth(body), dh = NSHeight(body);
    CGFloat colW = MIN(760.0, MAX(120.0, dw - 2.0 * pad));
    CGFloat colX = round((dw - colW) / 2.0);
    CGFloat y = LMSpace4;

    [discoverSearch setFont:LMFont(LMTypeLabelSize * scale, NO)];
    [discoverSearch setTextColor:LMRawColor(p.ink)];
    NSString *ph = @"Search feeds, topics, or paste a site address…";
    [[discoverSearch cell] setPlaceholderString:ph];
    [discoverSearch setToolTip:ph];

    [searchButton setFont:LMFont(LMTypeActionSize * scale, NO)];
    [searchButton configure:@"Search" label:@"Search" selected:NO palette:p];
    CGFloat sBtnW = lrMeasureButtonWidth(@"Search", scale, 80.0);
    CGFloat fieldW = MAX(80.0, colW - sBtnW - LMSpace2);
    NSRect searchRow = NSMakeRect(colX, y, colW, btnH);
    [discoverSearch setFrame:LMLogicalRect(searchRow, NSMakeRect(colX, y, fieldW, btnH), rtl)];
    [searchButton setFrame:LMLogicalRect(searchRow, NSMakeRect(colX + fieldW + LMSpace2, y, sBtnW, btnH), rtl)];
    y += btnH + LMSpace2;

    // Inline status / loading row
    CGFloat statusH = MAX(ceil(LMTypeCaptionHeight * scale) + 2.0, searching ? round(18.0 * scale) : 0.0);
    CGFloat spinSide = searching ? round(18.0 * scale) : 0.0;
    if (searching) {
        [loadingIndicator setFrame:LMLogicalRect(NSMakeRect(colX, y, colW, statusH),
            NSMakeRect(colX, y + round((statusH - spinSide) / 2.0), spinSide, spinSide), rtl)];
    }
    CGFloat statusLead = searching ? (spinSide + LMSpace2) : 0.0;
    [statusLabel setFont:LMFont(LMTypeCaptionSize * scale, NO)];
    [statusLabel setTextColor:LMRawColor(statusIsError ? p.critical : p.mutedStrong)];
    [statusLabel setAlignment:rtl ? NSRightTextAlignment : NSLeftTextAlignment];
    [statusLabel setStringValue:statusNote ?: @""];
    [statusLabel setToolTip:statusNote ?: @""];
    [statusLabel setFrame:LMLogicalRect(NSMakeRect(colX, y, colW, statusH),
        NSMakeRect(colX + statusLead, y, MAX(40.0, colW - statusLead), statusH), rtl)];
    y += statusH + LMSpace3;

    // Category chips (shown when browsing without an active query)
    NSString *trimmed = [[discoverSearch stringValue] stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    BOOL showChips = ![trimmed length];
    for (LMBarButton *chip in categoryChips) [chip setHidden:!showChips];

    if (showChips) {
        NSArray *cats = [[LRStarterCatalog sharedCatalog] categories];
        NSArray *catFeeds = [[LRStarterCatalog sharedCatalog] feedsForCategoryId:activeCategoryId];
        NSUInteger unaddedCount = 0;
        for (LRDiscoveredFeed *df in catFeeds) {
            if (![[owner store] feedWithURL:[df feedURL]]) unaddedCount++;
        }
        NSString *addAllTitle = [NSString stringWithFormat:@"Add All (%lu)", (unsigned long)unaddedCount];
        [addAllButton setHidden:(unaddedCount == 0)];
        [addAllButton setFont:LMFont(LMTypeCaptionSize * scale, NO)];
        [addAllButton configure:addAllTitle label:addAllTitle selected:NO palette:p];
        CGFloat addAllW = unaddedCount ? lrMeasureButtonWidth(addAllTitle, scale, 96.0) : 0.0;

        CGFloat cx = colX;
        CGFloat maxCX = colX + colW - (unaddedCount ? (addAllW + LMSpace2) : 0.0);
        if (maxCX < colX + 120.0) maxCX = colX + colW;
        CGFloat chipH = MAX(28.0, btnH - 4.0);
        CGFloat rowStartY = y;
        for (NSUInteger i = 0; i < [categoryChips count]; i++) {
            LMBarButton *chip = [categoryChips objectAtIndex:i];
            NSString *cname = (i == 0) ? @"Essentials" : [[cats objectAtIndex:i - 1] name];
            NSString *cid = (i == 0) ? @"essentials" : [[cats objectAtIndex:i - 1] categoryId];
            BOOL sel = [activeCategoryId isEqualToString:cid];
            [chip setFont:LMFont(LMTypeCaptionSize * scale, NO)];
            [chip configure:cname label:cname selected:sel palette:p];
            CGFloat cw = MIN(colW, ceil(LMStableTextWidth(cname, LMTypeCaptionSize * scale, LMTypeSemiBoldWeight)) + 2.0 * LMSpace3);
            if (cx > colX && cx + cw > maxCX) {
                cx = colX;
                y += chipH + LMSpace2;
                maxCX = colX + colW;
            }
            [chip setFrame:LMLogicalRect(NSMakeRect(colX, y, colW, chipH), NSMakeRect(cx, y, cw, chipH), rtl)];
            cx += cw + LMSpace2;
        }
        if (unaddedCount > 0) {
            if (colW >= addAllW + 140.0) {
                [addAllButton setFrame:LMLogicalRect(NSMakeRect(colX, rowStartY, colW, chipH),
                    NSMakeRect(colX + colW - addAllW, rowStartY, addAllW, chipH), rtl)];
            } else {
                y += chipH + LMSpace2;
                [addAllButton setFrame:LMLogicalRect(NSMakeRect(colX, y, colW, chipH),
                    NSMakeRect(colX, y, addAllW, chipH), rtl)];
            }
        }
        y += chipH + LMSpace3;
    } else {
        [addAllButton setHidden:YES];
    }

    // Results plate / scroll view
    CGFloat listH = MAX(60.0, dh - y - LMSpace4);
    [resultsScroll setFrame:NSMakeRect(colX, y, colW, listH)];
    NSSize cs = [resultsScroll contentSize];
    [resultsList resizeForWidth:cs.width > 0 ? cs.width : colW scale:scale rtl:rtl target:btnH];
    [self setNeedsDisplay:YES];
}

- (void)drawRect:(NSRect)dirty {
    LMPalette p = LMPaletteCurrent();
    [LMRawColor(p.canvas) setFill];
    NSRectFill(dirty);
    [LMRawColor(p.border) setFill];
    NSRectFill(NSMakeRect(0, headerH - 1, NSWidth([self bounds]), 1));

    if (![discoverContainer isHidden]) {
        NSRect sr = [resultsScroll frame];
        sr.origin.y += headerH;
        NSRect borderRect = NSInsetRect(sr, -1, -1);
        NSBezierPath *plate = [NSBezierPath bezierPathWithRoundedRect:borderRect xRadius:LMRadiusPlate yRadius:LMRadiusPlate];
        [LMRawColor(p.border) setStroke];
        [plate setLineWidth:LMStrokeRule];
        [plate stroke];
    }
}
@end
