// SPDX-License-Identifier: GPL-3.0-or-later
- (BOOL)isScopeFetching {
    if (opening) return YES;
    if (selectedFeedId) return [[store feedWithId:selectedFeedId] isFetching];
    if (folder) {
        for (LRFeed *f in [store feedsInFolder:folder]) if ([f isFetching]) return YES;
        return NO;
    }
    if ([fetcher isBusy]) return YES;
    for (LRFeed *f in [store feeds]) if ([f isFetching]) return YES;
    return NO;
}
- (BOOL)isOverlayOpen { return form != nil || addFeedsView != nil; }
- (BOOL)isAddFeedsOpen { return addFeedsView != nil; }
- (NSInteger)addFeedsSegment { return addFeedsView ? [addFeedsView selectedSegment] : -1; }
- (BOOL)shouldShowEmptyOnboarding {
    return ![[store feeds] count] && !opening && ![store libraryUnreadable] && ![self isScopeFetching];
}
- (BOOL)isShowingEmptyOnboarding {
    return emptyOnboardingView != nil && ![emptyOnboardingView isHidden];
}
- (BOOL)hasNothingYet {
    return [self shouldShowEmptyOnboarding] && ![searchQuery length];
}
- (NSString *)emptyListMessage {
    if (opening) return @"Opening your feeds…";
    if ([self isScopeFetching]) {
        if (canceling) return @"Stopping refresh…";
        if ([searchQuery length]) return @"Searching incoming articles…";
        if (selectedFeedId)
            return [NSString stringWithFormat:@"Loading %@…", [[store feedWithId:selectedFeedId] title] ?: @"feed"];
        if (folder) return [NSString stringWithFormat:@"Updating %@…", folder];
        return @"Updating subscriptions…";
    }
    if (selectedFeedId && [[[store feedWithId:selectedFeedId] lastError] length])
        return @"Couldn’t load feed";
    if ([searchQuery length]) return @"No matching articles · Esc to clear";
    if (![store totalArticleCount] && ![[store feeds] count]) return @"No subscriptions yet";
    if (activeFilter == LRFilterUnread) return @"All caught up";
    if (activeFilter == LRFilterFavorites) return @"No starred articles";
    return @"No articles here";
}
- (void)rememberPosition {
    if (!renderedKey) return;
    LMTextCapture(articleTextView,&anchor);
    [positions setObject:[NSArray arrayWithObjects:[NSValue value:&anchor withObjCType:@encode(LMTextAnchor)],
        [NSValue valueWithRange:[articleTextView selectedRange]],nil] forKey:renderedKey];
}
- (void)render {
    LRArticle *a = [self selectedArticle];
    LRFeed *feed = [store feedWithId:a ? [a feedId] : selectedFeedId];
    NSString *source = [[a contentHTML] length] ? [a contentHTML] : [a summary] ?: @"";
    NSString *headline = [a title];
    NSString *byline = nil;
    if (a) {
        byline = [NSString stringWithFormat:@"%@%@%@   ·   %@   ·   %ld min read",
            [feed title] ?: @"", [[a author] length] ? @"   /   " : @"",[a author] ?: @"",
            lrFullDateString([a publishedAt]),(long)[a readingMinutes]];
    } else if (opening) {
        headline = @"Opening your feeds…";
        byline = @"A large library takes a moment.";
    } else if ([self isScopeFetching]) {
        headline = canceling ? @"Stopping refresh…" :
            (selectedFeedId || folder ? [NSString stringWithFormat:@"Loading %@…", [self scopeTitle]]
                                      : @"Updating subscriptions…");
        byline = @"The articles come as soon as the site answers.";
    } else if (selectedFeedId && [[feed lastError] length]) {
        headline = [NSString stringWithFormat:@"“%@” could not be loaded", [feed title] ?: [feed feedURL]];
        byline = [feed lastError];
    } else if ([searchQuery length]) {
        headline = @"No matching articles";
        byline = @"Press Escape to clear search or try another scope.";
    } else if (![store totalArticleCount] && ![[store feeds] count]) {
        headline = @"Welcome to Reader";
        byline = @"Choose Subscribe and enter the address of a site you like to read. Import Feed List, in the Reader menu, brings in the list of another one (an OPML file).";
    } else if (activeFilter == LRFilterUnread) {
        headline = @"All caught up";
        byline = @"No unread articles in this view.";
    } else if (activeFilter == LRFilterFavorites) {
        headline = @"No starred articles";
        byline = @"Star an article to keep it here.";
    } else {
        headline = @"No articles";
        byline = [store totalArticleCount] ? @"Try another feed or filter." : @"Choose Subscribe and enter the address of a site you like to read.";
    }
    NSArray *revision = [NSArray arrayWithObjects:source, headline ?: @"", byline ?: @"", nil];
    if ([revision isEqual:renderedSource] && ((renderedKey == selectedArticleId) || [renderedKey isEqual:selectedArticleId])) return;
    [self rememberPosition];
    [renderedKey release]; renderedKey = [selectedArticleId copy];
    [renderedSource release]; renderedSource = [revision copy];
    LRReaderPalette palette = [LRHTMLRenderer paletteForTheme:readerTheme];
    NSColor *paper = LMRawColor(palette.paper);
    [articleTextView setBackgroundColor:paper]; [articleScroll setBackgroundColor:paper];
    LMPalette linkPalette = LMPaletteCurrent();
    linkPalette.accentText = palette.link;
    LMConfigureTextViewLinks(articleTextView, linkPalette);
    NSMutableAttributedString *text = [[[NSMutableAttributedString alloc] init] autorelease];
    BOOL calmLoading = !a && [self isScopeFetching];
    [text appendAttributedString:[[[NSAttributedString alloc] initWithString:[headline stringByAppendingString:@"\n"]
        attributes:[NSDictionary dictionaryWithObjectsAndKeys:LMFont(readerFontSize*scale+LMSpace2,YES),NSFontAttributeName,
            LMRawColor(calmLoading ? palette.muted : palette.ink),NSForegroundColorAttributeName,nil]] autorelease]];
    [text appendAttributedString:[[[NSAttributedString alloc] initWithString:[NSString stringWithFormat:@"\n%@\n\n",byline]
        attributes:[NSDictionary dictionaryWithObjectsAndKeys:a ? LMFont(LMTypeCaptionSize*scale,YES) : LMFont(LMTypeBodySize*scale,NO),NSFontAttributeName,
            LMRawColor(a ? palette.link : palette.muted),NSForegroundColorAttributeName,nil]] autorelease]];
    if (a) [text appendAttributedString:[LRHTMLRenderer attributedStringFromHTML:source
        fontSize:readerFontSize*scale useSerif:readerUseSerif theme:readerTheme]];
    [[articleTextView textStorage] setAttributedString:text];
    anchor = (LMTextAnchor){0};
    NSArray *saved = selectedArticleId ? [positions objectForKey:selectedArticleId] : nil;
    [[saved firstObject] getValue:&anchor];
    NSRange selection = saved ? [[saved lastObject] rangeValue] : NSMakeRange(0,0);
    [articleTextView setSelectedRange:NSMaxRange(selection) <= [text length] ? selection : NSMakeRange(0,0)];
    [articleTextView setToolTip:headline];
    [articleScroll resetScroll];
    // Don't recapture the previous document's viewport in layoutAll.
    anchor.restoredY = NSMinY([articleTextView visibleRect]);
    if (!saved) { [articleTextView scrollPoint:NSZeroPoint]; anchor.restoredY = 0; }
}
- (void)restyleReader {
    [renderedSource release]; renderedSource = nil;
    [self render]; [self layoutAll];
}
- (void)publishNavigation {
    NSMutableArray *rows = [NSMutableArray arrayWithObjects:[NSNumber numberWithInt:0],[NSNumber numberWithInt:1],[NSNumber numberWithInt:2],nil];
    for (NSString *name in [store folderNames]) {
        [rows addObject:name]; [rows addObjectsFromArray:[store feedsInFolder:name]];
    }
    NSString *key = selectedFeedId ? [@"feed:" stringByAppendingString:selectedFeedId] :
        folder ? [@"folder:" stringByAppendingString:folder] : [NSString stringWithFormat:@"%d",activeFilter];
    [sidebar publish:rows selected:key];
}
- (void)reload {
    searchDue = NO;
    NSArray *arts = [store articlesForFeedId:selectedFeedId filter:activeFilter searchQuery:searchQuery];
    if (folder) {
        NSSet *feeds = [NSSet setWithArray:[[store feedsInFolder:folder] valueForKey:@"feedId"]];
        arts = [arts filteredArrayUsingPredicate:[NSPredicate predicateWithFormat:@"feedId IN %@",feeds]];
    }
    NSArray *keys = [arts valueForKey:@"rowKey"];
    if (!selectedArticleId || ![keys containsObject:selectedArticleId]) {
        NSString *neighbor = list ? LMCollectionNeighborKey([list lumenAccessibilityItemIDs],[self index],[NSSet setWithArray:keys]) : nil;
        [selectedArticleId release]; selectedArticleId = [(neighbor ?: [keys firstObject]) copy];
    }
    [visibleArticles release]; visibleArticles = [arts copy];
    if (!window) return;
    [self publishNavigation];
    [list publish:arts selected:selectedArticleId];
    [addFeedsView refreshAddedStates];
    [self render]; [self layoutAll];
}
- (NSArray *)visitKey {
    return [NSArray arrayWithObjects:selectedFeedId ?: @"",folder ?: @"",[NSNumber numberWithInt:activeFilter],nil];
}
- (void)saveVisit {
    if ([searchQuery length] || !selectedArticleId) return;
    [visits setObject:[NSArray arrayWithObjects:selectedArticleId,[NSNumber numberWithDouble:(list ? NSMinY([list visibleRect]) : 0.0)],nil]
               forKey:[self visitKey]];
}
- (void)restoreVisit {
    NSArray *visit = [visits objectForKey:[self visitKey]];
    if (visit) { [selectedArticleId release]; selectedArticleId = [[visit firstObject] copy]; }
    [self reload];
    [list scrollPoint:NSMakePoint(0,[[visit lastObject] doubleValue])];
    if (!visit) [list revealSelection];
}
- (void)choose:(id)scope {
    [self saveVisit];
    NSString *fid = [scope isKindOfClass:[LRFeed class]] ? [scope feedId] : nil;
    NSString *name = [scope isKindOfClass:[NSString class]] ? scope : nil;
    [selectedFeedId release]; selectedFeedId = [fid copy];
    [folder release]; folder = [name copy];
    activeFilter = [scope isKindOfClass:[NSNumber class]] ? [scope intValue] : LRFilterAll;
    [searchQuery release]; searchQuery = nil; [searchField setStringValue:@""];
    [self restoreVisit];
}
- (void)setFilter:(LRArticleFilter)filter {
    [filters[filter] acknowledgePress];
    [self saveVisit]; activeFilter = filter; animatingFilter = YES;
    if ([searchQuery length] || !window) [self reload]; else [self restoreVisit];
    animatingFilter = NO;
}
- (void)filterAllAction:(id)sender { [self setFilter:LRFilterAll]; }
- (void)filterUnreadAction:(id)sender { [self setFilter:LRFilterUnread]; }
- (void)filterFavoritesAction:(id)sender { [self setFilter:LRFilterFavorites]; }
- (void)selectArticleAtIndex:(NSUInteger)i {
    if (i >= [visibleArticles count]) return;
    LRArticle *a = [visibleArticles objectAtIndex:i];
    [selectedArticleId release]; selectedArticleId = [[a rowKey] copy];
    // Previewing Unread must not evict the row under keyboard focus.
    if (activeFilter != LRFilterUnread && ![a isRead]) {
        [a setRead:YES]; [self saveLibrarySoon]; if (window) [self publishNavigation];
    }
    if (!window) return;
    [list publish:visibleArticles selected:selectedArticleId];
    [list revealSelection];
    [self render]; [self layoutAll];
}
- (void)selectPreviousArticle:(id)sender {
    if ([self index] > 0) {
        [prev acknowledgePress];
        [self selectArticleAtIndex:[self index]-1];
    }
}
- (void)selectNextArticle:(id)sender {
    if ([self selectedArticle] && [self index] + 1 < [visibleArticles count]) {
        [next acknowledgePress];
        [self selectArticleAtIndex:[self index]+1];
    }
}
- (void)applyFlags:(NSDictionary *)values favorite:(BOOL)star {
    NSMutableDictionary *before = [NSMutableDictionary dictionary];
    for (LRFeed *feed in [store feeds]) for (LRArticle *a in [feed articles]) {
        NSNumber *value = [values objectForKey:[a rowKey]];
        if (!value) continue;
        [before setObject:[NSNumber numberWithBool:star ? [a isFavorite] : [a isRead]] forKey:[a rowKey]];
        if (star) [a setFavorite:[value boolValue]]; else [a setRead:[value boolValue]];
    }
    if (![before count]) return;
    [[history prepareWithInvocationTarget:self] applyFlags:before favorite:star];
    [history setActionName:star ? @"Favorite" : @"Read Status"];
    [self saveLibrarySoon]; [self reload];
}
- (void)toggleFavoriteForArticle:(LRArticle *)a {
    if (!a) return;
    BOOL willStar = ![a isFavorite];
    [self applyFlags:[NSDictionary dictionaryWithObject:[NSNumber numberWithBool:willStar] forKey:[a rowKey]] favorite:YES];
    if (willStar && [[self selectedArticle] isEqual:a]) [favorite pulseStar];
}
- (void)toggleSelectedFavorite:(id)sender {
    LRArticle *a = [self selectedArticle];
    if (!a) return;
    BOOL willStar = ![a isFavorite];
    [favorite acknowledgePress];
    if (willStar) [list pulseStarForKey:[a rowKey]];
    [self toggleFavoriteForArticle:a];
}
- (void)toggleSelectedRead:(id)sender {
    LRArticle *a = [self selectedArticle];
    if (a) {
        [read acknowledgePress];
        [self applyFlags:[NSDictionary dictionaryWithObject:[NSNumber numberWithBool:![a isRead]] forKey:[a rowKey]] favorite:NO];
    }
}
- (void)markAllReadAction:(id)sender {
    [self finishSearch];
    NSMutableDictionary *changes = [NSMutableDictionary dictionary];
    for (LRArticle *a in visibleArticles) if (![a isRead]) [changes setObject:[NSNumber numberWithBool:YES] forKey:[a rowKey]];
    [self applyFlags:changes favorite:NO];
    [self setBanner:[NSString stringWithFormat:@"Marked %lu read",(unsigned long)[changes count]] isError:NO];
}
- (void)undo:(id)sender { [history undo]; }
- (void)redo:(id)sender { [history redo]; }
- (void)setReadingModeEnabled:(BOOL)enabled targetPage:(LMPane)dest animated:(BOOL)animated {
    BOOL changed = (readingMode != enabled);
    readingMode = enabled;
    page = dest;
    [[NSUserDefaults standardUserDefaults] setBool:readingMode forKey:@"ReadingMode"];
    if (changed) {
        [readingTransition setExpanded:readingMode animated:animated && [window isVisible]];
    } else {
        [self layoutAll];
    }
}
- (void)showFolders:(id)sender {
    [self setReadingModeEnabled:NO targetPage:LMNavigation animated:sender != nil];
    [window makeFirstResponder:sidebar]; [sidebar revealSelection];
}
- (void)showList:(id)sender {
    [self setReadingModeEnabled:NO targetPage:LMList animated:sender != nil];
    [window makeFirstResponder:list]; [list revealSelection];
}
- (void)showDetail:(id)sender {
    if (![self selectedArticle]) return;
    page = LMDetail; [self layoutAll]; [window makeFirstResponder:articleTextView];
}
- (NSArray *)navigationListKey {
    return [[self visitKey] arrayByAddingObject:searchQuery ?: @""];
}

- (NSArray *)navigationDetailKey {
    LRArticle *article = [self selectedArticle];
    return article ? [[self navigationListKey] arrayByAddingObject:[article rowKey]] : nil;
}

- (id)lumenNavigationIdentity {
    return [NSArray arrayWithObjects:[NSNumber numberWithInteger:page], [NSNumber numberWithBool:readingMode],
        [self navigationDetailKey] ?: [self navigationListKey], nil];
}

- (void)navigateBack:(id)sender {
    if ([self lumenNavigationTitle:LMNavigateBack at:NSZeroPoint])
        [self lumenNavigate:LMNavigateBack at:NSZeroPoint];
    else if (sender == back)
        [self showList:sender];
}

- (NSString *)lumenNavigationTitle:(NSInteger)direction at:(NSPoint)point {
    if ([self isOverlayOpen] || [self shouldShowEmptyOnboarding] || [formTransition isRunning] || [readingTransition isRunning] ||
        [self isTypePopoverOpen] || LMWindowHasActiveSheet(window)) return nil;
    if (direction == -1) {
        if ((readingMode || (page == LMDetail && NSIsEmptyRect(layout.list))) && [self selectedArticle])
            return @"Articles";
        if (page != LMNavigation && !NSIsEmptyRect(layout.list) && NSIsEmptyRect(layout.navigation))
            return @"Folders";
    } else if (direction == 1) {
        if (page == LMNavigation && [navigationListVisit isEqual:[self navigationListKey]]) return @"Articles";
        if (page == LMList && [navigationDetailVisit isEqual:[self navigationDetailKey]]) return @"Article";
    }
    return nil;
}

- (void)lumenNavigate:(NSInteger)direction at:(NSPoint)point {
    if (![self lumenNavigationTitle:direction at:point]) return;
    if (direction == -1 && (readingMode || NSIsEmptyRect(layout.list))) {
        [navigationDetailVisit release];
        navigationDetailVisit = [[self navigationDetailKey] copy];
        navigationReadingMode = readingMode;
        LMTextCapture(articleTextView, &anchor);
        navigationArticleAnchor = anchor;
        [self showList:nil];
    } else if (direction == -1) {
        [navigationListVisit release];
        navigationListVisit = [[self navigationListKey] copy];
        [self showFolders:nil];
    } else if (page == LMNavigation) {
        [self showList:nil];
    } else {
        [self setReadingModeEnabled:navigationReadingMode targetPage:LMDetail animated:NO];
        anchor = navigationArticleAnchor;
        LMTextRestore(articleTextView, &anchor);
        [window makeFirstResponder:articleTextView];
    }
}

- (void)toggleReadingMode:(id)sender {
    [focus acknowledgePress];
    if (readingMode) {
        if (LMSidebarPreferences(surface).listHidden && [self selectedArticle]) {
            [self setReadingModeEnabled:NO targetPage:LMDetail animated:YES];
            [window makeFirstResponder:articleTextView];
        } else [self showList:self];
    } else if ([self selectedArticle]) {
        [self setReadingModeEnabled:YES targetPage:LMDetail animated:YES];
        [window makeFirstResponder:articleTextView];
    }
}
- (void)focusSearchField:(id)sender {
    [self showList:nil]; [window makeFirstResponder:searchField]; [searchField selectText:nil];
}
- (void)searchChanged:(NSNotification *)note {
    NSString *query = [searchField stringValue];
    if (![query length]) { [self clearSearch:searchField]; return; }
    [self saveVisit];
    [searchQuery release]; searchQuery = [query copy];
    searchDue = YES;
    [NSObject cancelPreviousPerformRequestsWithTarget:self selector:@selector(searchLargeLibrary) object:nil];
    // Looking through a large library for every letter would hold up the next one.
    if ([store takesLongToRead]) [self performSelector:@selector(searchLargeLibrary) withObject:nil afterDelay:0.25];
    else [self finishSearch];
}
// Soon after opening, most articles still have to be prepared. Do that in short turns.
- (void)searchLargeLibrary {
    if (!searchDue || [self prepareTextFor:0.04]) { [self finishSearch]; return; }
    [self updateStatus];
    [self performSelector:@selector(searchLargeLibrary) withObject:nil afterDelay:0.001];
}
- (void)finishSearch {
    if (!searchDue) return;
    [self reload]; [list revealSelection];
}
- (void)searchSubmitted:(id)sender { [self finishSearch]; [self showList:nil]; }
- (void)clearSearch:(id)sender {
    [searchField setStringValue:@""];
    [searchQuery release]; searchQuery = nil;
    if (sender != searchField) [self showList:nil];
    [self restoreVisit];
}
- (void)styleChanged {
    NSUserDefaults *ud = [NSUserDefaults standardUserDefaults];
    [ud setFloat:readerFontSize forKey:@"ReaderSize"];
    [ud setInteger:readerTheme forKey:@"ReaderPalette"];
    [ud setBool:readerUseSerif forKey:@"Serif"];
    [self restyleReader];
    if ([self isTypePopoverOpen]) [typePopover syncWithController];
}
- (CGFloat)readerZoomScale { return [self selectedArticle] ? readerFontSize / LMTypeBodySize : 0; }
- (void)setReaderZoomScale:(CGFloat)value keeping:(LMTextAnchor)saved persist:(BOOL)persist {
    if (!isfinite(value)) return;
    CGFloat size = LMZoomTextScale(value) * LMTypeBodySize;
    if (persist) [[NSUserDefaults standardUserDefaults] setFloat:size forKey:@"ReaderSize"];
    if (fabs(size - readerFontSize) < .001) return;
    readerFontSize = size;
    [self restyleReader];
    if ([self isTypePopoverOpen]) [typePopover syncWithController];
    anchor = saved;
    LMTextRestore(articleTextView, &anchor);
}
- (void)changeReaderZoom:(CGFloat)value {
    NSRect r = [articleTextView visibleRect];
    LMTextAnchor saved = LMTextAnchorAtPoint(articleTextView, NSMakePoint(NSMidX(r),NSMidY(r)));
    [self setReaderZoomScale:value keeping:saved persist:YES];
    LMAnnounce(articleTextView, LMZoomLabel(readerFontSize / LMTypeBodySize));
}
- (void)increaseFontSize:(id)sender { [self changeReaderZoom:LMZoomBySteps(readerFontSize / LMTypeBodySize,1)]; }
- (void)decreaseFontSize:(id)sender { [self changeReaderZoom:LMZoomBySteps(readerFontSize / LMTypeBodySize,-1)]; }
- (void)resetFontSize:(id)sender { [self changeReaderZoom:1]; }
- (void)toggleSerifFont:(id)sender { readerUseSerif = !readerUseSerif; [self styleChanged]; }
- (void)cycleReaderTheme:(id)sender { readerTheme = (readerTheme+1)%4; [self styleChanged]; }
- (void)setThemeAuto:(id)sender  { (void)sender; readerTheme = LRThemeAuto;  [self styleChanged]; }
- (void)setThemeLight:(id)sender { (void)sender; readerTheme = LRThemeLight; [self styleChanged]; }
- (void)setThemeSepia:(id)sender { (void)sender; readerTheme = LRThemeSepia; [self styleChanged]; }
- (void)setThemeDark:(id)sender  { (void)sender; readerTheme = LRThemeDark;  [self styleChanged]; }

static NSAttributedString *lrBuildPrintableArticle(LRArticle *a, LRFeed *feed, BOOL serif) {
    LRReaderPalette pal = [LRHTMLRenderer paletteForTheme:LRThemeLight];
    NSMutableAttributedString *doc = [[[NSMutableAttributedString alloc] init] autorelease];
    NSString *headline = [[a title] length] ? [a title] : @"Untitled Article";
    NSString *source = [[a contentHTML] length] ? [a contentHTML] : ([a summary] ?: @"");
    NSString *byline = [NSString stringWithFormat:@"%@%@%@   ·   %@   ·   %ld min read",
        [feed title] ?: @"Feed",
        [[a author] length] ? @"   /   " : @"",
        [a author] ?: @"",
        lrFullDateString([a publishedAt]),
        (long)[a readingMinutes]];

    [doc appendAttributedString:[[[NSAttributedString alloc]
        initWithString:[headline stringByAppendingString:@"\n"]
            attributes:[NSDictionary dictionaryWithObjectsAndKeys:
                LMFont(18.0, YES), NSFontAttributeName,
                LMRawColor(pal.ink), NSForegroundColorAttributeName, nil]] autorelease]];
    [doc appendAttributedString:[[[NSAttributedString alloc]
        initWithString:[NSString stringWithFormat:@"\n%@\n", byline]
            attributes:[NSDictionary dictionaryWithObjectsAndKeys:
                LMFont(10.5, YES), NSFontAttributeName,
                LMRawColor(pal.muted), NSForegroundColorAttributeName, nil]] autorelease]];
    if ([[a link] length] && [LRStore isSafeWebURL:[a link]]) {
        [doc appendAttributedString:[[[NSAttributedString alloc]
            initWithString:[NSString stringWithFormat:@"%@\n", [a link]]
                attributes:[NSDictionary dictionaryWithObjectsAndKeys:
                    LMFont(9.5, NO), NSFontAttributeName,
                    LMRawColor(pal.link), NSForegroundColorAttributeName, nil]] autorelease]];
    }
    [doc appendAttributedString:[[[NSAttributedString alloc]
        initWithString:@"\n"
            attributes:[NSDictionary dictionaryWithObject:LMFont(8.0, NO) forKey:NSFontAttributeName]] autorelease]];
    [doc appendAttributedString:[LRHTMLRenderer attributedStringFromHTML:source
                                                                fontSize:11.5
                                                                useSerif:serif
                                                                   theme:LRThemeLight]];
    return doc;
}

- (void)printSelectedArticle:(id)sender {
    (void)sender;
    LRArticle *a = [self selectedArticle];
    if (!a || [self isOverlayOpen] || [LMReview activeIn:window] || [LMPrintSheet activeIn:window]) return;
    if ([self isTypePopoverOpen]) [self dismissTypePopover:NO];
    LRFeed *feed = [store feedWithId:[a feedId]];
    NSString *headline = [[a title] length] ? [a title] : @"Article";
    NSAttributedString *serifDoc = lrBuildPrintableArticle(a, feed, YES);
    NSAttributedString *sansDoc = lrBuildPrintableArticle(a, feed, NO);
    LMTextPrintSource *src = [LMTextPrintSource sourceWithTitle:headline
                                                 attributedText:serifDoc
                                                       subtitle:([feed title] ?: @"Reader")];
    [src setAlternateAttributedText:sansDoc
                        optionLabel:@"Typography"
                       primaryTitle:@"Editorial Serif"
                     alternateTitle:@"Sans-Serif"
                       defaultIndex:(readerUseSerif ? 0 : 1)];
    LMPrintSheet *ps = [LMPrintSheet presentIn:window
                                        header:(LMHeaderClass() ? LMSizeHeader : 0)
                                        source:src
                                      delegate:nil];
    if (ps) [ps setTextScale:scale touch:touch rightToLeft:rtl];
}

// The selected subscription, or the one the selected article came from.
- (LRFeed *)desktopFeed {
    return [store feedWithId:selectedFeedId ?: [[self selectedArticle] feedId]];
}
- (void)keepOnDesktop:(id)sender {
    (void)sender;
    LRFeed *feed = [self desktopFeed];
    if (!feed) return;
    [LMSend widget:LMWidgetPinRequest(@"feed", [NSDictionary dictionaryWithObjectsAndKeys:
        [feed title] ?: @"", @"title", [feed feedId] ?: @"", @"feed_id",
        [feed feedURL] ?: @"", @"feed_url", [store storagePath] ?: @"", @"store_path",
        [NSNumber numberWithUnsignedInteger:[feed unreadCount]], @"unread_count",
        [[[feed articles] firstObject] title] ?: @"", @"latest_title", nil])
             target:self then:@selector(keptOnDesktop:)];
}
- (void)keptOnDesktop:(LMSend *)sent {
    int result = [sent widgetResult];
    [self setBanner:LMWidgetSendMessage(result) isError:result == LMWidgetSendFailed];
}
// --- Summary ---
- (NSArray *)articleKey {
    return selectedArticleId ? [[self visitKey] arrayByAddingObject:selectedArticleId] : nil;
}
// The reading theme covers the desktop's, so the card takes its colors from the paper.
- (LMPalette)summaryPalette {
    if (readerTheme == LRThemeAuto) return LMPaletteCurrent();
    LRReaderPalette paper = [LRHTMLRenderer paletteForTheme:readerTheme];
    LMAppearance appearance = LMAppearanceCurrent();
    appearance.dark = readerTheme == LRThemeDark;
    LMPalette p = LMPaletteForAppearance(appearance);
    p.canvas = paper.paper;
    p.controlBg = LMMixHex(paper.paper,paper.codeBg,.5);
    p.ink = paper.ink;
    p.muted = p.mutedStrong = paper.muted;
    p.outline = LMMixHex(paper.hair,paper.muted,.45);
    p.accentText = paper.link;
    return p;
}
- (void)summarizeArticle:(id)sender {
    LRArticle *a = [self selectedArticle];
    if (!a || [self isOverlayOpen] || ![summaryCard isAvailable]) return;
    [summarize acknowledgePress];
    if ([self isTypePopoverOpen]) [self dismissTypePopover:NO];
    NSString *text = [a plainText];
    // The helper reads less than this. It is a bound on what crosses the pipe.
    BOOL clipped = [text length] > 80000;
    if (clipped) text = [text substringToIndex:[text rangeOfComposedCharacterSequenceAtIndex:80000].location];
    [summaryKey release]; summaryKey = [[self articleKey] copy];
    if (NSIsEmptyRect(layout.detail)) { page = LMDetail; [self layoutAll]; }
    [summaryCard summarize:[NSDictionary dictionaryWithObjectsAndKeys:@"article",@"kind",
        [a title] ?: @"",@"title", [a author] ?: @"",@"author", lrFullDateString([a publishedAt]) ?: @"",@"date",
        text,@"body", [NSNumber numberWithBool:clipped],@"truncated", nil]];
}
- (void)endSummary {
    [summaryKey release]; summaryKey = nil;
    [summaryCard clear];
}
- (void)summaryCardDidChange:(LMSummaryCard *)card { [self layoutAll]; }
- (NSView *)summaryCardReturnView:(LMSummaryCard *)card { return articleTextView; }
- (BOOL)available:(SEL)action {
    if ([self isOverlayOpen] || [LMReview activeIn:window] || [LMPrintSheet activeIn:window]) return NO;
    if (([store libraryUnreadable] || opening) && (sel_isEqual(action,@selector(showDiscoverPanel:)) ||
        sel_isEqual(action,@selector(showSubscribePanel:)))) return NO;
    if ([store libraryUnreadable] && (sel_isEqual(action,@selector(importOPMLAction:)) ||
        sel_isEqual(action,@selector(importLegacyGrrAction:)) ||
        sel_isEqual(action,@selector(exportOPMLAction:)))) return NO;
    if ([self shouldShowEmptyOnboarding] && (sel_isEqual(action,@selector(markAllReadAction:)) ||
        sel_isEqual(action,@selector(toggleReadingMode:)) || sel_isEqual(action,@selector(refreshSelectedFeed:)) ||
        sel_isEqual(action,@selector(refreshAllFeeds:)) || sel_isEqual(action,@selector(focusSearchField:)))) return NO;
    if (sel_isEqual(action,@selector(retry:))) {
        if (saveFailed) return YES;
        if ([fetcher isOfflineMode] || [fetcher isBusy]) return NO;
        for (LRFeed *feed in [store feeds]) if ([[feed lastError] length]) return YES;
        return NO;
    }
    LRArticle *a = [self selectedArticle];
    if (sel_isEqual(action,@selector(selectNextArticle:))) return a && [self index]+1<[visibleArticles count];
    if (sel_isEqual(action,@selector(selectPreviousArticle:))) return a && [self index]>0;
    if (sel_isEqual(action,@selector(toggleSelectedRead:)) || sel_isEqual(action,@selector(toggleSelectedFavorite:)) ||
        sel_isEqual(action,@selector(printSelectedArticle:))) return a!=nil;
    if (sel_isEqual(action,@selector(summarizeArticle:))) return a && [summaryCard isAvailable];
    if (sel_isEqual(action,@selector(toggleReadingMode:))) return readingMode || a;
    if (sel_isEqual(action,@selector(openSelectedLink:)) || sel_isEqual(action,@selector(copySelectedLink:)))
        return [LRStore isSafeWebURL:[a link]];
    if (sel_isEqual(action,@selector(markAllReadAction:))) {
        for (LRArticle *item in visibleArticles) if (![item isRead]) return YES;
        return NO;
    }
    if (sel_isEqual(action,@selector(refreshSelectedFeed:))) return selectedFeedId && ![fetcher isBusy];
    if (sel_isEqual(action,@selector(refreshAllFeeds:))) return ![fetcher isBusy] && !opening;
    if (sel_isEqual(action,@selector(cancelRefresh:))) return [fetcher isBusy] && !canceling;
    if (sel_isEqual(action,@selector(unsubscribeSelectedFeed:)) ||
        sel_isEqual(action,@selector(showFeedSettingsPanel:)))
        return selectedFeedId != nil && ![store libraryUnreadable];
    if (sel_isEqual(action,@selector(keepOnDesktop:))) return [self desktopFeed] != nil;
    if (sel_isEqual(action,@selector(restoreSubscription:))) return [[store removedFeeds] count]>0;
    if (sel_isEqual(action,@selector(undo:))) return ![searchField currentEditor] && [history canUndo];
    if (sel_isEqual(action,@selector(redo:))) return ![searchField currentEditor] && [history canRedo];
    if (sel_isEqual(action,@selector(clearSearch:))) return [searchQuery length]>0;
    return YES;
}
- (BOOL)validateMenuItem:(id<NSMenuItem>)item {
    SEL action = [item action];
    if (sel_isEqual(action,@selector(toggleReadingMode:))) [item setState:readingMode ? NSOnState : NSOffState];
    if (sel_isEqual(action,@selector(toggleSerifFont:))) [item setState:readerUseSerif ? NSOnState : NSOffState];
    return [self available:action];
}
- (void)showMore:(LMBarButton *)sender {
    NSMenu *menu = [[[NSMenu alloc] initWithTitle:@"Reader"] autorelease];
    for (NSMenuItem *section in [[NSApp mainMenu] itemArray]) {
        NSMenu *group = [[[NSMenu alloc] initWithTitle:[section title]] autorelease];
        for (NSMenuItem *item in [[section submenu] itemArray]) {
            if ([item target] == self) [group addItem:[[item copy] autorelease]];
        }
        if ([group numberOfItems]) [[menu addItemWithTitle:[section title] action:NULL keyEquivalent:@""] setSubmenu:group];
    }
    [sender showMenu:menu];
}
- (void)dismissTypePopover:(BOOL)animated {
    if (!typePopover) return;
    LRTypePopover *pop = [[typePopover retain] autorelease];
    typePopover = nil;
    [pop dismissAnimated:animated restoreFocus:NO];
    [self layoutAll];
}
- (void)showType:(id)sender {
    [type acknowledgePress];
    if ([self isTypePopoverOpen]) {
        LRTypePopover *pop = [[typePopover retain] autorelease];
        typePopover = nil;
        [pop dismissAnimated:YES restoreFocus:YES];
        [self layoutAll];
        return;
    }
    if (typePopover) {
        [typePopover removeFromSuperview];
        [typePopover release];
        typePopover = nil;
    }
    typePopover = [[LRTypePopover alloc] initWithOwner:self];
    [surface addSubview:typePopover];
    [typePopover presentAnimated:[window isVisible]];
    [self layoutAll];
}
- (BOOL)moveToLink:(BOOL)reverse {
    NSRange selected = [articleTextView selectedRange];
    NSTextStorage *text = [articleTextView textStorage];
    NSUInteger pos = reverse ? selected.location : NSMaxRange(selected);
    while (reverse ? pos > 0 : pos < [text length]) {
        NSRange span;
        NSURL *url = [text attribute:NSLinkAttributeName atIndex:reverse ? pos-1 : pos effectiveRange:&span];
        if (url) {
            [articleTextView setSelectedRange:span];
            [articleTextView scrollRangeToVisible:span];
            LMAnnounce(articleTextView,[url absoluteString]);
            return YES;
        }
        pos = reverse ? span.location : NSMaxRange(span);
    }
    return NO;
}
- (BOOL)handleKey:(NSEvent *)event {
    LMPrintSheet *printSheet = [LMPrintSheet activeIn:window];
    if (printSheet) {
        if (([event modifierFlags] & (NSCommandKeyMask|NSControlKeyMask)) &&
            [[[event charactersIgnoringModifiers] lowercaseString] isEqual:@"w"]) {
            [printSheet cancel:self];
            return YES;
        }
        return [printSheet performKeyEquivalent:event];
    }
    LMReview *review = [LMReview activeIn:window];
    if (review) return [review performKeyEquivalent:event];
    NSString *key = [[event charactersIgnoringModifiers] lowercaseString];
    NSUInteger flags = [event modifierFlags];
    BOOL shift = (flags & NSShiftKeyMask) != 0;
    BOOL command = (flags & (NSCommandKeyMask|NSControlKeyMask)) != 0;
    id responder = [window firstResponder];
    if ([key isEqual:@"\033"]) {
        if ([self isTypePopoverOpen]) {
            LRTypePopover *pop = [[typePopover retain] autorelease];
            typePopover = nil;
            [pop dismissAnimated:YES restoreFocus:YES];
            [self layoutAll];
        } else if ([self isOverlayOpen]) [self cancelForm:nil];
        else if ([summaryCard isShown] && ![summaryCard isHidden] && ![searchField currentEditor]) [self endSummary];
        else if ([self shouldShowEmptyOnboarding]) return NO;
        else if (readingMode || responder==articleTextView || [listScroll isHiddenOrHasHiddenAncestor]) [self showList:self];
        else if ([searchField currentEditor] || [searchQuery length]) [self clearSearch:nil];
        else return NO;
        return YES;
    }
    if (flags & NSAlternateKeyMask) return NO;
    if (command && [key isEqual:@"w"]) { [window performClose:self]; return YES; }
    if (command && [key isEqual:@"q"]) { [NSApp terminate:self]; return YES; }
    if ([self isOverlayOpen]) {
        if (addFeedsView && command && [key isEqual:@"d"] && shift) { [addFeedsView setSelectedSegment:0 focus:YES]; return YES; }
        if (addFeedsView && command && [key isEqual:@"n"] && !shift) { [addFeedsView setSelectedSegment:1 focus:YES]; return YES; }
        return NO;
    }
    if ([self isTypePopoverOpen] && !command && [key length] == 1 && [key characterAtIndex:0] != NSF6FunctionKey)
        return NO;
    if (command && [key isEqual:@"f"]) { [self focusSearchField:nil]; return YES; }
    if ([key length] != 1) return NO;
    unichar c = [key characterAtIndex:0];
    if ([searchField currentEditor] && c != NSF6FunctionKey) return NO;
    if (!command && [self shouldShowEmptyOnboarding]) return NO;
    if (responder == articleTextView && !command) {
        if ((c == '\t' || c == NSBackTabCharacter) && [self moveToLink:shift || c == NSBackTabCharacter]) return YES;
        if (c == '\r' || c == '\n') {
            NSUInteger index = [articleTextView selectedRange].location;
            if (index >= [[articleTextView string] length]) return NO;
            id link = [[articleTextView textStorage] attribute:NSLinkAttributeName atIndex:index effectiveRange:NULL];
            if (link) return [self textView:articleTextView clickedOnLink:link atIndex:index];
        }
    }
    if (c == NSF6FunctionKey) {
        if (readingMode) [self showList:nil];
        else if (responder==sidebar) { if (shift) [self showDetail:nil]; else [self showList:nil]; }
        else if (responder==articleTextView) { if (shift) [self showList:nil]; else [self showFolders:nil]; }
        else if (shift || ![self selectedArticle]) [self showFolders:nil];
        else [self showDetail:nil];
        return YES;
    }
    if (c == NSF10FunctionKey) { [self showMore:more]; return YES; }
    SEL action = NULL;
    if (command) switch (c) {
        case 'r': action = shift ? @selector(toggleReadingMode:) : @selector(refreshAllFeeds:); break;
        case 'n': action = @selector(showSubscribePanel:); break;
        case 'u': action = @selector(toggleSelectedRead:); break;
        case 'd': action = shift ? @selector(showDiscoverPanel:) : @selector(toggleSelectedFavorite:); break;
        case 'o': action = @selector(openSelectedLink:); break;
        case 'p': if (!shift) action = @selector(printSelectedArticle:); break;
        case 't': if (shift) action = @selector(showType:); break;
        case 'l': if (shift) action = @selector(copySelectedLink:); break;
        case 's': if (shift) action = @selector(summarizeArticle:); break;
        case 'a': if (shift) action = @selector(markAllReadAction:); break;
        case 'i': action = @selector(importOPMLAction:); break;
        case 'e': action = @selector(exportOPMLAction:); break;
        case 'z': action = shift ? @selector(redo:) : @selector(undo:); break;
        case '1': action = @selector(filterAllAction:); break;
        case '2': action = @selector(filterUnreadAction:); break;
        case '3': action = @selector(filterFavoritesAction:); break;
        case '[': action = @selector(selectPreviousArticle:); break;
        case ']': action = @selector(selectNextArticle:); break;
        case '=': case '+': action = @selector(increaseFontSize:); break;
        case '-': action = @selector(decreaseFontSize:); break;
        case '0': action = @selector(resetFontSize:); break;
    }
    else switch (c) {
        case '/': action = @selector(focusSearchField:); break;
        case 'j': action = @selector(selectNextArticle:); break;
        case 'k': action = @selector(selectPreviousArticle:); break;
        case 'f': action = @selector(toggleSelectedFavorite:); break;
        case 'm': action = @selector(toggleSelectedRead:); break;
        case 'r': action = @selector(toggleReadingMode:); break;
        case 't': action = @selector(showType:); break;
    }
    if (!action) return NO;
    if ([self available:action] && (![event isARepeat] || c=='j' || c=='k')) [self performSelector:action withObject:nil];
    return YES;
}
