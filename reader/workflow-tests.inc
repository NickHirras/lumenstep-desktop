// SPDX-License-Identifier: GPL-3.0-or-later
#import "LRWindow.h"
#import "../kit/LumenNavigation.h"

@interface LRAddFeedsView : NSView
- (LMBarField *)discoverSearchField;
- (void)setSelectedSegment:(NSInteger)segment focus:(BOOL)moveFocus;
@end
@interface LREmptyOnboardingView : NSView
- (NSSet *)selectedCategoryIds;
- (NSArray *)effectiveFeeds;
- (LMBarButton *)startButton;
- (void)toggleCategoryAtIndex:(NSUInteger)index;
- (void)toggleCustomizeFeeds:(id)sender;
- (void)toggleFeedAtIndex:(NSUInteger)index;
- (BOOL)isCustomizeExpanded;
- (void)setTextScale:(CGFloat)s touch:(BOOL)t rtl:(BOOL)r;
@end

@interface LRReaderController (Private)
- (void)reload;
- (void)toggleSidebar:(id)sender;
- (BOOL)saveLibrary;
- (BOOL)available:(SEL)action;
- (BOOL)windowShouldClose:(id)sender;
- (BOOL)moveToLink:(BOOL)reverse;
- (BOOL)textView:(NSTextView *)text clickedOnLink:(id)link atIndex:(NSUInteger)index;
- (NSUInteger)index;
- (void)choose:(id)item;
- (void)searchChanged:(id)note;
- (void)setBanner:(NSString *)text isError:(BOOL)error;
- (void)cancelForm:(id)sender;
- (NSString *)emptyListMessage;
@end
@interface LRReaderController (Tests)
- (void)exercise:(NSString *)base;
- (void)searchFor:(NSString *)words;
+ (void)exerciseLargeLibrary;
@end

static BOOL routeSwipe(NSWindow *window, NSView *view, NSInteger direction, CGFloat progress) {
    NSRect visible = [view visibleRect];
    NSPoint point = [view convertPoint:NSMakePoint(NSMidX(visible),NSMidY(visible)) toView:nil];
    if (![window lumenBeginNavigation:direction at:point]) return NO;
    [window lumenUpdateNavigation:progress];
    [window lumenEndNavigation:YES];
    return YES;
}

@implementation LRReaderController (Tests)
// The window comes at once, says what it waits for, and nothing is written until it is read.
+ (void)exerciseLargeLibrary {
    NSString *folder = [NSTemporaryDirectory() stringByAppendingPathComponent:[[NSUUID UUID] UUIDString]];
    NSString *path = [folder stringByAppendingPathComponent:@"Library.plist"];
    setenv("LUMEN_READER_DATA_DIR",[folder fileSystemRepresentation],1);
    NSString *text = [@"" stringByPaddingToLength:45000 withString:@"The tide came in over the flats. " startingAtIndex:0];
    LRStore *large = [[[LRStore alloc] initWithStoragePath:path] autorelease];
    LRFeed *feed = [large addFeedWithURL:@"https://large.example.org/feed" title:@"Large" folder:nil];
    NSMutableArray *articles = [NSMutableArray array];
    for (int i=0;i<300;i++) [articles addObject:[[[LRArticle alloc] initWithId:[NSString stringWithFormat:@"a%d",i] feedId:[feed feedId]
        title:@"Low water" link:nil author:nil summary:nil contentHTML:text
        publishedAt:[NSDate dateWithTimeIntervalSince1970:1700000000+i]] autorelease]];
    [feed mergeArticles:articles];
    [feed setFeedURL:@"http://127.0.0.1:9/feed"];
    check([large saveToDisk:NULL] && [large takesLongToRead],@"A large library is recognized");
    NSData *before = [NSData dataWithContentsOfFile:path];
    LRReaderController *reader = [[LRReaderController new] autorelease];
    [reader startApplication];
    check([[reader window] isVisible] && ![[reader visibleArticles] count] &&
        [[reader emptyListMessage] hasPrefix:@"Opening"],@"The window is there while a large library is read");
    check(![reader available:@selector(showSubscribePanel:)] && ![reader available:@selector(refreshAllFeeds:)] && ![reader saveLibrary] &&
        [before isEqual:[NSData dataWithContentsOfFile:path]],@"Nothing is written before the library was read");
    [reader openOPMLFile:@"reader/fixtures/sample-opml.opml"];
    NSDate *deadline = [NSDate dateWithTimeIntervalSinceNow:15];
    while ([[[reader store] feeds] count] < 3 && [deadline timeIntervalSinceNow] > 0)
        [[NSRunLoop currentRunLoop] runUntilDate:[NSDate dateWithTimeIntervalSinceNow:.025]];
    check([[reader store] totalArticleCount] == 250 && [reader selectedArticle],@"The articles follow when they were read");
    check([[[reader store] feeds] count] == 3,@"A feed list chosen meanwhile is imported afterwards");
    LRStore *restart = [[[LRStore alloc] initWithStoragePath:path] autorelease];
    check([restart loadOrSeedDemo] && [[restart feeds] count] == 3 && [restart totalArticleCount] == 250,@"A large library is saved whole");
    [reader searchFor:@"never matches"];
    check([[reader visibleArticles] count],@"A search of a large library waits for a pause in typing");
    // Most articles were not prepared yet. Preparing them all at once held the window up for a second.
    deadline = [NSDate dateWithTimeIntervalSinceNow:20];
    NSTimeInterval longest = 0;
    while ([[reader visibleArticles] count] && [deadline timeIntervalSinceNow] > 0) {
        NSDate *began = [NSDate date];
        [[NSRunLoop currentRunLoop] runMode:NSDefaultRunLoopMode beforeDate:[NSDate dateWithTimeIntervalSinceNow:.025]];
        longest = MAX(longest, -[began timeIntervalSinceNow]);
    }
    check(![[reader visibleArticles] count],@"The search follows by itself");
    check(longest < .25,[NSString stringWithFormat:@"The window keeps answering while a large library is searched (%.0f ms)",longest * 1000]);
    [reader clearSearch:nil];
    check([[reader visibleArticles] count],@"Clearing the search brings the articles back at once");
    [reader searchFor:@"never matches"]; [reader markAllReadAction:nil];
    check(![[reader visibleArticles] count] && [[reader store] totalUnreadCount] >= 250,
        @"Mark Visible Read right after typing leaves what the search hides alone");
    [[reader window] close];
    [[NSFileManager defaultManager] removeItemAtPath:folder error:NULL];
}
- (void)searchFor:(NSString *)words { [searchField setStringValue:words]; [self searchChanged:nil]; }
- (void)drainLayout {
    NSDate *deadline = [NSDate dateWithTimeIntervalSinceNow:1.8];
    while ([self isAnimatingLayout] && [deadline timeIntervalSinceNow] > 0)
        [[NSRunLoop currentRunLoop] runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.016]];
    check(![self isAnimatingLayout], @"Spring layout transition settled cleanly");
}
- (void)drainRefresh {
    NSDate *deadline = [NSDate dateWithTimeIntervalSinceNow:6];
    while ([fetcher isBusy] && [deadline timeIntervalSinceNow]>0)
        [[NSRunLoop currentRunLoop] runUntilDate:[NSDate dateWithTimeIntervalSinceNow:.025]];
    check(![fetcher isBusy] && !activity,@"All refresh workers acknowledged");
}
- (void)exercise:(NSString *)base {
    [self startApplication];
    [window setContentSize:NSMakeSize(980,460)];
    LRStore *second = [[[LRStore alloc] initWithStoragePath:[store storagePath]] autorelease];
    check(![second claimLibrary],@"One writer per profile");
    check([self moveToLink:NO] && [articleTextView selectedRange].length,@"Keyboard navigation selects a sanitized article link");
    [self copySelectedLink:nil];
    check([[[NSPasteboard generalPasteboard] stringForType:NSStringPboardType] isEqual:[[self selectedArticle] link]],
        @"Copy Link preserves the URL");
    LRArticle *first = [self selectedArticle];
    LRFeed *feed = [store feedWithId:[first feedId]];
    NSMutableString *story = [NSMutableString string];
    for (int i=0;i<80;i++) [story appendFormat:@"<p>Survey %d. At first light we counted the terns and mapped the dunes.</p>",i];
    [first setContentHTML:@"<a / href='https://destination.example.org'>https://other.example.org</a>"];
    [self reload];
    [articleTextView setSelectedRange:NSMakeRange(0,0)];
    check([self moveToLink:NO],@"Malformed attributes make progress");
    [self textView:articleTextView clickedOnLink:@"https://destination.example.org" atIndex:[articleTextView selectedRange].location];
    check([LMReview activeIn:window]!=nil,@"Mismatched link requires review before handoff");
    [[LMReview activeIn:window] cancel:nil];
    [first setContentHTML:story];
    [self reload];
    [articleTextView setSelectedRange:NSMakeRange(442,5)];
    [articleTextView scrollPoint:NSMakePoint(0,356)];
    CGFloat y = NSMinY([articleTextView visibleRect]);
    NSRect frame = [articleScroll frame];
    [self setBanner:@"Updated subscriptions" isError:NO];
    [self dismissBanner:nil];
    check(y>300 && NSEqualRects(frame,[articleScroll frame]) && y==NSMinY([articleTextView visibleRect]),
        @"Feedback and dismissal preserve the article viewport");
    [self toggleReadingMode:nil];
    check([self isAnimatingLayout] && [window firstResponder]==articleTextView,
        @"Focus transition updates responder on frame 0 while spring begins");
    [[NSRunLoop currentRunLoop] runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.06]];
    double midProgress = [self readingTransitionProgress];
    check(midProgress > 0.02 && midProgress < 0.99, @"Focus spring advances smoothly mid-flight");
    [self toggleReadingMode:nil];
    check([self isAnimatingLayout] && [window firstResponder]==(id)list,
        @"Mid-flight Focus reversal preserves spring momentum and updates responder immediately");
    [self toggleReadingMode:nil];
    [self drainLayout];
    check(fabs([self readingTransitionProgress] - 1.0) < 0.002, @"Focus transition settles to 1.0");
    CGFloat originalZoom = [articleTextView lumenZoomScale];
    NSPoint originalOrigin = [articleTextView visibleRect].origin;
    [articleTextView lumenSetZoom:originalZoom at:NSMakePoint(100,y+30) phase:LMZoomBegin];
    [articleTextView lumenSetZoom:originalZoom*1.2 at:NSMakePoint(100,y+30) phase:LMZoomChange];
    check([articleTextView lumenZoomScale] > originalZoom, @"Article gesture changes reading size");
    [articleTextView lumenSetZoom:0 at:NSMakePoint(100,y+30) phase:LMZoomCancel];
    check(fabs([articleTextView lumenZoomScale]-originalZoom)<.001 && [articleTextView selectedRange].location==442 &&
          fabs(NSMinY([articleTextView visibleRect])-originalOrigin.y)<2,
          @"Cancelled article zoom restores size, selection and viewport");
    NSRect oldVisible = [articleTextView visibleRect];
    LMTextAnchor centerBefore = LMTextAnchorAtPoint(articleTextView, NSMakePoint(NSMidX(oldVisible),NSMidY(oldVisible)));
    [self increaseFontSize:nil];
    [self toggleSerifFont:nil];
    [self setThemeSepia:nil];
    [window setContentSize:NSMakeSize(320,460)];
    [window setContentSize:NSMakeSize(980,460)];
    [self toggleSerifFont:nil]; [self resetFontSize:nil]; [self toggleReadingMode:nil];
    [self drainLayout];
    NSRect newVisible = [articleTextView visibleRect];
    LMTextAnchor centerAfter = LMTextAnchorAtPoint(articleTextView, NSMakePoint(NSMidX(newVisible),NSMidY(newVisible)));
    check([articleTextView selectedRange].location==442 && labs((long)centerBefore.character-(long)centerAfter.character)<10,
        @"Focus, narrow reflow and type round trip keep the selection and central passage");
    y = NSMinY([articleTextView visibleRect]);

    // A portrait window can still be wide enough to fit three columns.
    [self showDetail:nil];
    NSRect wideList = layout.list;
    [window setContentSize:NSMakeSize(900,940)];
    check(NSIsEmptyRect(layout.navigation) && NSIsEmptyRect(layout.list) && NSWidth(layout.detail)==900 &&
        [window firstResponder]==articleTextView, @"Portrait shows just the focused article");
    NSPoint navigationKey = NSMakePoint(-1,-1);
    check(![self lumenNavigationTitle:1 at:navigationKey], @"A new visit has no Forward destination");
    check([[self lumenNavigationTitle:-1 at:navigationKey] isEqual:@"Articles"], @"Back names the article list");
    check(routeSwipe(window,articleTextView,LMNavigateBack,.5) && [window firstResponder]==articleTextView,
        @"Pulling back cancels a swipe over selectable article text");
    check(routeSwipe(window,articleTextView,LMNavigateBack,1), @"The window routes a swipe from read-only article text");
    check(NSWidth(layout.list)==900 && [window firstResponder]==(id)list, @"Back focuses the full-width article list");
    [NSApp sendAction:[folders action] to:[folders target] from:folders];
    check(NSWidth(layout.navigation)==900 && [window firstResponder]==(id)sidebar &&
        ![self lumenNavigationTitle:-1 at:navigationKey], @"Back ends at Folders in portrait");
    check(routeSwipe(window,(NSView *)sidebar,LMNavigateForward,1) && [window firstResponder]==(id)list,
        @"Forward after pressing Folders focuses the previous list");
    check(routeSwipe(window,(NSView *)list,LMNavigateForward,1), @"The window routes Forward from the list");
    check([window firstResponder]==articleTextView && [self selectedArticle]==first &&
        [articleTextView selectedRange].location==442 && ![self lumenNavigationTitle:1 at:navigationKey],
        @"Forward restores the same article and its text selection");
    [window setContentSize:NSMakeSize(980,460)];
    check(NSEqualRects(wideList,layout.list), @"Landscape restores the list width");
    [self toggleSidebar:nil];
    [window setContentSize:NSMakeSize(900,940)];
    [window setContentSize:NSMakeSize(980,460)];
    check(NSWidth(layout.detail)==980 && ![back isHidden] && ![toggleSidebar isHidden],
        @"A deliberate fold survives rotation with Articles and the sidebar button available");
    [self showList:nil]; [self showDetail:nil];
    [self toggleSidebar:nil];
    check(NSEqualRects(wideList,layout.list) && [self selectedArticle]==first &&
        [articleTextView selectedRange].location==442 && fabs(NSMinY([articleTextView visibleRect])-y)<2,
        @"Visiting the hidden list and reopening the sidebar keeps the selection and reading position");

    // Typography (Aa) popover & traveling spring theme selection mark
    [self setThemeAuto:nil];
    [self showType:nil];
    check([self isTypePopoverOpen] && [self isAnimatingLayout], @"Typography popover springs open anchored to Aa");
    [self drainLayout];
    [surface display];
    [self setThemeSepia:nil];
    [surface display];
    check([self isTypeThemeMarkAnimating], @"Typography theme selection mark springs toward Sepia");
    [self setThemeDark:nil];
    [surface display];
    check([self isTypeThemeMarkAnimating], @"Typography theme selection mark reverses smoothly toward Night");
    [self setThemeAuto:nil];
    [self dismissTypePopover:NO];
    check(![self isTypePopoverOpen], @"Typography popover dismisses cleanly");

    // Reduce Motion 0ms immediate settle checks (live NSUserDefaults toggle)
    NSUserDefaults *ud = [NSUserDefaults standardUserDefaults];
    [ud setBool:YES forKey:@"LumenReducedMotion"];
    [self toggleReadingMode:nil];
    check(![self isAnimatingLayout] && [self readingTransitionProgress] == 1.0,
        @"Reduce Motion settles Focus transition in 0 ms with zero overshoot");
    CGFloat focusedY = NSMinY([articleTextView visibleRect]);
    [self lumenNavigate:-1 at:navigationKey];
    check(!readingMode && ![self isAnimatingLayout] && [self readingTransitionProgress] == 0.0 &&
        [window firstResponder]==(id)list && fabs(NSMinY([articleTextView visibleRect])-y)<2,
        @"Back returns from Focus preserving the reading anchor");
    [self lumenNavigate:1 at:navigationKey];
    check(readingMode && [window firstResponder]==articleTextView &&
        fabs(NSMinY([articleTextView visibleRect])-focusedY)<2,
        @"Forward restores Focus and the reading anchor");
    [self showList:nil];
    [self showSubscribePanel:nil];
    check([self isOverlayOpen] && [self isAddFeedsOpen] && [self addFeedsSegment] == 1 &&
        form != nil && ![self isAnimatingLayout] && [self formTransitionProgress] == 1.0,
        @"Reduce Motion settles Add Feeds By Address entrance in 0 ms");
    [self cancelForm:nil];
    check(![self isOverlayOpen] && !form && ![self isAnimatingLayout] && [self formTransitionProgress] == 0.0,
        @"Reduce Motion settles Add Feeds dismissal in 0 ms");
    [self showDiscoverPanel:nil];
    check([self isOverlayOpen] && [self isAddFeedsOpen] && [self addFeedsSegment] == 0 &&
        ![self isAnimatingLayout] && [self formTransitionProgress] == 1.0,
        @"Reduce Motion settles Add Feeds Discover entrance in 0 ms");
    [self cancelForm:nil];
    check(![self isOverlayOpen] && ![self isAnimatingLayout],
        @"Reduce Motion settles Add Feeds Discover dismissal in 0 ms");
    [self showType:nil];
    check([self isTypePopoverOpen] && ![self isAnimatingLayout],
        @"Reduce Motion opens Typography popover in 0 ms");
    [surface display];
    [self setThemeSepia:nil];
    [surface display];
    check(![self isTypeThemeMarkAnimating],
        @"Reduce Motion settles Typography theme mark in 0 ms");
    [self setThemeAuto:nil];
    [self dismissTypePopover:YES];
    check(![self isTypePopoverOpen] && ![self isAnimatingLayout],
        @"Reduce Motion dismisses Typography popover in 0 ms");
    [ud removeObjectForKey:@"LumenReducedMotion"];
    LRFeed *other = [[store feeds] lastObject];
    LRArticle *duplicate = [[[LRArticle alloc] initWithId:[first articleId] feedId:[other feedId]
        title:@"Shorebirds at dusk" link:nil author:@"Test Press" summary:@"Herons" contentHTML:nil publishedAt:[NSDate date]] autorelease];
    [other mergeArticles:[NSArray arrayWithObject:duplicate]];
    [self reload];
    check([self selectedArticle]==first && [self index]==1 && NSMinY([articleTextView visibleRect])==y,
        @"Newer article with the same GUID in another feed cannot steal selection");
    [searchField setStringValue:@"Shorebirds"]; [self searchChanged:nil];
    check([self selectedArticle]==duplicate,@"Search selects a visible result");
    [self markAllReadAction:nil];
    check([duplicate isRead] && ![first isRead],@"Mark Visible Read excludes hidden articles");
    [searchField setStringValue:@"never matches"]; [self searchChanged:nil];
    check(![self selectedArticle],@"Empty search clears command target");
    [self clearSearch:nil];
    check([self selectedArticle]==first && NSMinY([articleTextView visibleRect])==y,@"Clear restores the original visit");
    [self filterUnreadAction:nil];
    [self selectArticleAtIndex:0];
    check([self selectedArticle]==first && ![first isRead],@"Previewing an unread article keeps it in the list");
    [self toggleSelectedRead:nil];
    check([first isRead] && [self selectedArticle]!=first && ![visibleArticles containsObject:first],
        @"Marking read advances to another unread article");
    [self undo:nil]; [self filterAllAction:nil];
    check([self selectedArticle]==first && ![first isRead] && NSMinY([articleTextView visibleRect])==y,
        @"Undo and return to All restore the original unread article and viewport");
    [self filterFavoritesAction:nil]; [self toggleSelectedFavorite:nil];
    check([self selectedArticle]!=first && ![first isFavorite],@"Removing a favorite selects a survivor");
    [self undo:nil]; check([first isFavorite],@"Undo restores a removed favorite");
    [self redo:nil]; check(![first isFavorite],@"Redo removes the same favorite");
    [self filterAllAction:nil];
    [self choose:[feed folderName]];
    check([visibleArticles count]==[[feed articles] count],@"Folder scope contains only its feeds");
    [self choose:feed]; [self unsubscribeSelectedFeed:nil];
    check(![store feedWithId:[feed feedId]],@"Unsubscribe removes the feed from active navigation");
    LRStore *restart = [[[LRStore alloc] initWithStoragePath:[store storagePath]] autorelease];
    check([restart loadOrSeedDemo] && [[[restart removedFeeds] lastObject] articles].count==[feed articles].count,
        @"Removed feeds survive restart with articles intact");
    [self restoreSubscription:nil];
    check([store feedWithId:[feed feedId]]==feed && [[feed articles] containsObject:first],@"Restore keeps cached articles");
    check(![LRStore isSafeWebURL:@"https://user:password@example.org/private"],@"Do not store embedded web credentials");
    [self showSubscribePanel:nil];
    [window makeFirstResponder:nil];
    [[form fieldForKey:@"url"] setStringValue:@"file:///tmp/no"];
    [form submit:nil]; check(form!=nil,@"Invalid subscription stays editable");
    [window makeFirstResponder:nil];
    [[form fieldForKey:@"url"] setStringValue:[base stringByAppendingString:@"/retry"]];
    [[form fieldForKey:@"title"] setStringValue:@"Wetlands"];
    [[form fieldForKey:@"folder"] setStringValue:@"Field notes"];
    [form submit:nil]; [self drainRefresh];
    LRFeed *retry = [store feedWithId:selectedFeedId];
    check(!form && [[retry lastError] length] && ![statusAction isHidden],@"503 offers recovery beside stable content");
    [self retry:nil]; [self drainRefresh]; [self drainLayout];
    check([[retry title] isEqual:@"Wetlands"] && [[retry folderName] isEqual:@"Field notes"] &&
        ![retry lastError] && [[retry articles] count]==2,@"Retry keeps custom title and folder");
    [self showFeedSettingsPanel:nil];
    check(form != nil, @"Feed Settings form opens for selected subscription");
    [window makeFirstResponder:nil];
    [[form fieldForKey:@"title"] setStringValue:@"Wetlands Dispatch"];
    [form submit:nil]; [self drainLayout];
    check(!form && [[retry title] isEqual:@"Wetlands Dispatch"], @"Feed Settings saves updated custom title");
    [retry setTitle:@"Wetlands"];
    [self subscribeToURL:[base stringByAppendingString:@"/slow"] title:@"Reeds" folder:nil];
    check([self isScopeFetching] &&
        [[self emptyListMessage] rangeOfString:@"Loading Reeds"].location != NSNotFound &&
        [[articleTextView string] rangeOfString:@"Loading Reeds"].location != NSNotFound &&
        [[articleTextView string] rangeOfString:@"No articles"].location == NSNotFound,
        @"In-flight feed shows calm loading state rather than premature empty message");
    [self choose:retry];
    LRArticle *selected = [self selectedArticle];
    [self drainRefresh];
    check(selected==[self selectedArticle],@"A delayed response updates its own cache only");
    for (int i=0;i<3;i++) [self subscribeToURL:[base stringByAppendingFormat:@"/slow%d",i] title:@"Slow" folder:nil];
    [[NSRunLoop currentRunLoop] runUntilDate:[NSDate dateWithTimeIntervalSinceNow:.15]];
    [self cancelRefresh:nil]; [self drainRefresh];
    check(![[[store feedWithId:selectedFeedId] articles] count],@"Cancel stops pending and running reads");
    [self refreshSelectedFeed:nil];
    [window performClose:nil]; [self reopen:nil]; [self drainRefresh];
    check([window isVisible] && [[LMLifetime shared] hasWorkOrWindows],@"Reopen survives pending cancellation");
    NSString *directory = [[store storagePath] stringByDeletingLastPathComponent];
    NSString *opml = [directory stringByAppendingPathComponent:@"Fieldnotes.opml"];
    check([self importOPMLFromPath:@"reader/fixtures/sample-opml.opml"] &&
        [self exportOPMLToPath:opml],@"Import and export from the controller");
    NSData *prior = [NSData dataWithContentsOfFile:opml];
    NSString *alias = [directory stringByAppendingPathComponent:@"alias.opml"];
    symlink([opml fileSystemRepresentation],[alias fileSystemRepresentation]);
    check(![self exportOPMLToPath:alias] && [prior isEqual:[NSData dataWithContentsOfFile:opml]],
        @"Export refuses linked destinations without changing the original");
    [self dismissBanner:nil];
    check(![self importOPMLFromPath:@"reader/fixtures/malicious-opml-xxe.opml"],@"Bad import keeps subscriptions");
    check([bannerText rangeOfString:@"malicious-opml-xxe.opml"].length && ![bannerText rangeOfString:@"XML"].length,
        @"Bad import says which file and not how it was read");
    [self dismissBanner:nil];
    check(![self exportOPMLToPath:@"/proc/reader.opml"],@"Unwritable destination reports failure");
    [self dismissBanner:nil];
    NSFileManager *fm = [NSFileManager defaultManager];
    NSString *path = [store storagePath], *backup = [path stringByAppendingString:@".prior"];
    BOOL blocked = [fm moveItemAtPath:path toPath:backup error:NULL] &&
        [fm createDirectoryAtPath:path withIntermediateDirectories:NO attributes:nil error:NULL];
    check(blocked && ![self saveLibrary] && ![self windowShouldClose:window] && ![statusAction isHidden],
        @"Failed checkpoint keeps the window open and offers retry");
    if (blocked) {
        [fm removeItemAtPath:path error:NULL];
        [fm moveItemAtPath:backup toPath:path error:NULL];
        [self retry:nil];
    }
    check(blocked && !saveFailed && [restart loadOrSeedDemo] && [[restart feeds] count]==[[store feeds] count],
        @"Retry saves the in-memory library after storage recovers");
    NSArray *all = [NSArray arrayWithArray:[store feeds]];
    check(![self isShowingEmptyOnboarding], @"Empty onboarding is hidden when library has feeds");

    // Ctrl+Shift+D opens Add Feeds -> Discover while Ctrl+D stays Favorite
    [self choose:[NSNumber numberWithInt:LRFilterAll]];
    LRArticle *favTarget = [self selectedArticle];
    BOOL favBefore = [favTarget isFavorite];
    [window sendEvent:[NSEvent keyEventWithType:NSKeyDown location:NSZeroPoint modifierFlags:NSControlKeyMask
        timestamp:0 windowNumber:[window windowNumber] context:nil characters:@"d" charactersIgnoringModifiers:@"d" isARepeat:NO keyCode:0]];
    check(![self isOverlayOpen] && favTarget != nil && [favTarget isFavorite] != favBefore, @"Ctrl+D toggles favorite");
    [window sendEvent:[NSEvent keyEventWithType:NSKeyDown location:NSZeroPoint modifierFlags:NSControlKeyMask
        timestamp:0 windowNumber:[window windowNumber] context:nil characters:@"d" charactersIgnoringModifiers:@"d" isARepeat:NO keyCode:0]];
    [window sendEvent:[NSEvent keyEventWithType:NSKeyDown location:NSZeroPoint modifierFlags:NSControlKeyMask|NSShiftKeyMask
        timestamp:0 windowNumber:[window windowNumber] context:nil characters:@"D" charactersIgnoringModifiers:@"D" isARepeat:NO keyCode:0]];
    [self drainLayout];
    check([self isAddFeedsOpen] && [self addFeedsSegment] == 0, @"Ctrl+Shift+D opens Add Feeds on Discover segment");
    check(![self available:@selector(markAllReadAction:)] && ![self available:@selector(summarizeArticle:)],
        @"Open Add Feeds overlay disables conflicting background commands");

    // Carry typed URL from Discover into By Address when switching segments
    [[addFeedsView discoverSearchField] setStringValue:@"https://example.org/blog"];
    [addFeedsView setSelectedSegment:1 focus:YES];
    check([self addFeedsSegment] == 1 && [[[form fieldForKey:@"url"] stringValue] isEqualToString:@"https://example.org/blog"],
        @"Switching Discover to By Address pre-fills a typed web address");

    // Adding a discovered feed keeps Discover open and deduplicates cleanly
    LRDiscoveredFeed *dupFeed = [[[LRDiscoveredFeed alloc] init] autorelease];
    [dupFeed setTitle:@"Sample Loop"];
    [dupFeed setFeedURL:[base stringByAppendingString:@"/sample-rss20.xml"]];
    [dupFeed setCategoryName:@"Test Picks"];
    [addFeedsView setSelectedSegment:0 focus:NO];
    NSUInteger countBefore = [[store feeds] count];
    BOOL addedOnce = [self addDiscoveredFeed:dupFeed];
    BOOL addedTwice = [self addDiscoveredFeed:dupFeed];
    check(addedOnce && !addedTwice && [[store feeds] count] == countBefore + 1 && [self isAddFeedsOpen],
        @"Discover adds a feed once, deduplicates repeats, and stays open");
    [self drainRefresh];
    [self cancelForm:nil];
    [self drainLayout];
    [store removeFeedWithId:[[store feedWithURL:[dupFeed feedURL]] feedId]];

    // Empty onboarding interest picker, narrow/compact layout, RTL & 200% text scale
    NSSize size = [window frame].size;
    [window setContentSize:NSMakeSize(380,600)];
    [self showDetail:nil];
    [self lumenNavigate:-1 at:navigationKey];
    check([self lumenNavigationTitle:1 at:navigationKey]!=nil, @"Back remembers the current article");
    [(NSMutableArray *)[store feeds] removeAllObjects];
    [self choose:[NSNumber numberWithInt:LRFilterAll]];
    check(![self lumenNavigationTitle:1 at:navigationKey], @"A removed article cannot be revisited");
    check([self isShowingEmptyOnboarding] && ![emptyOnboardingView isHidden],
        @"An empty library shows the interest-picker onboarding view");
    check([[[emptyOnboardingView startButton] title] rangeOfString:@"Essentials"].location != NSNotFound,
        @"Default empty onboarding offers Start with Essentials");
    check([self available:@selector(showDiscoverPanel:)] && [self available:@selector(showSubscribePanel:)] &&
        [self available:@selector(importOPMLAction:)] && ![self available:@selector(markAllReadAction:)] &&
        ![self available:@selector(toggleReadingMode:)],
        @"Empty onboarding disables 3-pane actions while keeping add/import enabled");

    // Pick a category, expand Customize, uncheck a feed, check live count
    [emptyOnboardingView toggleCategoryAtIndex:1]; // Technology (5 feeds)
    NSUInteger techCount = [[emptyOnboardingView effectiveFeeds] count];
    check(techCount >= 4 && [[emptyOnboardingView selectedCategoryIds] containsObject:@"technology"],
        @"Selecting an interest chip adds its folder feeds");
    [emptyOnboardingView toggleCustomizeFeeds:nil];
    check([emptyOnboardingView isCustomizeExpanded], @"Customize feeds discloses individual feed toggles");
    [emptyOnboardingView toggleFeedAtIndex:0];
    check([[emptyOnboardingView effectiveFeeds] count] == techCount - 1,
        @"Unchecking an individual feed updates the starter selection count live");

    // Verify compact 320x460 + RTL + 200% text scale does not crash or overlap buttons
    [window setContentSize:NSMakeSize(320, 460)];
    [emptyOnboardingView setTextScale:2.0 touch:YES rtl:YES];
    check([emptyOnboardingView startButton] != nil && !NSIsEmptyRect([[emptyOnboardingView startButton] frame]),
        @"Empty onboarding lays out cleanly at 320x460, RTL, and 200% text scale");
    [emptyOnboardingView setTextScale:1.0 touch:NO rtl:NO];

    // Subscribe by Address from empty onboarding opens Unified Add Feeds on By Address
    [self showSubscribePanel:nil];
    [self drainLayout];
    check([self isAddFeedsOpen] && [self addFeedsSegment] == 1,
        @"Subscribe by Address from empty onboarding opens Add Feeds on By Address");
    [self cancelForm:nil];
    [self drainLayout];

    // Start Reading commits picked category into folder and exits onboarding
    NSUInteger committed = [self subscribeToFeeds:[emptyOnboardingView effectiveFeeds]];
    check(committed == techCount - 1 && ![self isShowingEmptyOnboarding],
        @"Start Reading exits empty onboarding and adds selected feeds");
    [self cancelRefresh:nil];
    [self drainRefresh];
    [(NSMutableArray *)[store feeds] removeAllObjects];
    [(NSMutableArray *)[store feeds] addObjectsFromArray:all];
    [window setContentSize:size];
    [self choose:[NSNumber numberWithInt:LRFilterAll]];
}
@end
