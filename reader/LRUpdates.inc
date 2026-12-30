// SPDX-License-Identifier: GPL-3.0-or-later
- (BOOL)saveLibrary {
    if (opening) return NO;
    // A write that is under way holds an older library. It must not land on this one.
    [saveLock lock];
    saveCount++;
    saveFailed = ![store saveToDisk:NULL];
    [saveLock unlock];
    saveSoon = NO;
    [self updateStatus];
    return !saveFailed;
}
// For what happens often: reading along, and hundreds of feeds that come in.
// A large library takes too long to write for the main thread.
- (void)saveLibrarySoon {
    if (saveSoon || [store libraryUnreadable]) return;
    saveSoon = YES;
    [self performSelector:@selector(writeLibrary) withObject:nil afterDelay:0.4];
}
- (void)writeLibrary {
    if (!saveSoon) return;
    if (saveRunning) { [self performSelector:@selector(writeLibrary) withObject:nil afterDelay:0.4]; return; }
    saveSoon = NO;
    saveRunning = YES;
    [NSThread detachNewThreadSelector:@selector(writeSnapshot:) toTarget:self withObject:
        [NSArray arrayWithObjects:[store snapshot], [store storagePath], [NSNumber numberWithUnsignedInteger:saveCount], nil]];
}
- (void)writeSnapshot:(NSArray *)request {
    NSAutoreleasePool *pool = [NSAutoreleasePool new];
    [saveLock lock];
    BOOL old = [[request lastObject] unsignedIntegerValue] != saveCount;
    BOOL ok = old || [LRStore writeSnapshot:[request firstObject] toPath:[request objectAtIndex:1]];
    [saveLock unlock];
    [self performSelectorOnMainThread:@selector(wroteLibrary:)
        withObject:[NSArray arrayWithObjects:[NSNumber numberWithBool:ok], [NSNumber numberWithBool:old], nil] waitUntilDone:NO];
    [pool drain];
}
- (void)wroteLibrary:(NSArray *)result {
    saveRunning = NO;
    if ([[result lastObject] boolValue]) return;
    BOOL failed = ![[result firstObject] boolValue];
    if (failed == saveFailed) return;
    saveFailed = failed;
    [self updateStatus];
}
// Searching reads the text of every article. Prepare it while nothing else happens.
- (BOOL)prepareTextFor:(NSTimeInterval)seconds {
    NSTimeInterval until = [NSDate timeIntervalSinceReferenceDate] + seconds;
    for (LRFeed *feed in [store feeds])
        for (LRArticle *article in [feed articles]) {
            if ([article hasPlainText]) continue;
            [article plainText];
            if ([NSDate timeIntervalSinceReferenceDate] >= until) return NO;
        }
    return YES;
}
- (void)prepareText {
    if (![self prepareTextFor:0.008]) [self performSelector:@selector(prepareText) withObject:nil afterDelay:0.05];
}
- (void)updateStatus {
    if (!status) return;
    LRFeed *failure = nil;
    for (LRFeed *feed in [store feeds]) if ([[feed lastError] length]) {
        failure = feed;
        if ([[feed feedId] isEqual:selectedFeedId]) break;
    }
    BOOL busy = [fetcher isBusy], error = saveFailed || failure || bannerIsError || (!opening && [store libraryUnreadable]);
    NSString *message = bannerText, *action = nil;
    SEL selector = @selector(retry:);
    if (opening) message = @"Opening your feeds…";
    else if ([store libraryUnreadable]) message = @"Your feeds could not be read, so Reader leaves them as they are. Restore the file “Library.plist” from a backup, then open Reader again.";
    else if (saveFailed) { message = @"Your changes could not be saved. Check that there is space left, then try again."; action = @"Retry"; }
    else if (busy) {
        if (canceling) message = @"Canceling refresh…";
        else if (started <= 1 && completed == 0 && selectedFeedId)
            message = [NSString stringWithFormat:@"Refreshing %@…", [self scopeTitle]];
        else
            message = [NSString stringWithFormat:@"Refreshing feeds   ·   %lu of %lu updated",
                (unsigned long)completed,(unsigned long)started];
        action = canceling ? nil : @"Cancel"; selector = @selector(cancelRefresh:);
    } else if (failure) {
        message = [NSString stringWithFormat:@"%@   ·   %@",[failure title],[failure lastError]];
        action = [fetcher isOfflineMode] ? nil : @"Retry";
    } else if (bannerIsError) { action = @"Dismiss"; selector = @selector(dismissBanner:); }
    if (!message && searchDue) message = @"Searching…";
    if (!message) message = [NSString stringWithFormat:@"%@   ·   %lu downloaded article%@%@",
        [self scopeTitle],(unsigned long)[visibleArticles count],[visibleArticles count]==1 ? @"" : @"s",
        [fetcher isOfflineMode] ? @"   ·   Offline" : @""];
    [status setTextColor:error ? LMRawColor(LMPaletteCurrent().critical) : LMRawColor(LMPaletteCurrent().mutedStrong)];
    NSDictionary *attributes = [NSDictionary dictionaryWithObject:[status font] forKey:NSFontAttributeName];
    NSRect bounds = [surface bounds], button = [statusAction frame];
    CGFloat width = NSWidth(bounds)-2*LMSpace4-(action ? NSWidth(button) : 0);
    CGFloat height = LMTypeCaptionHeight*scale;
    NSUInteger denom = (started <= 1 && completed == 0) ? 0 : started;
    BOOL singleBusy = busy && ![self isOverlayOpen] && denom == 0;
    BOOL multiBusy = busy && ![self isOverlayOpen] && denom > 0;
    [feedLoader setActive:singleBusy];
    if (singleBusy) {
        [feedLoader setLabel:@"Refreshing feed"];
        [feedLoader setWorking:!canceling];
    }
    CGFloat side = singleBusy ? round(18 * scale) : 0;
    if (singleBusy) {
        [feedLoader setFrame:LMLogicalRect(bounds,
            NSMakeRect(LMSpace4, round(NSMidY(button) - side / 2.0), side, side), rtl)];
    }
    CGFloat lead = singleBusy ? (side + LMSpace2) : 0;
    [status setFrame:LMLogicalRect(bounds,
        NSMakeRect(LMSpace4 + lead, NSMidY(button) - height / 2, MAX(0, width - lead), height), rtl)];
    CGFloat available = MAX(0,NSWidth([status frame])-LMSpace2);
    NSString *shortText = message;
    if (!error && !busy && !bannerText && [message sizeWithAttributes:attributes].width > available)
        shortText = [NSString stringWithFormat:@"%lu articles",(unsigned long)[visibleArticles count]];
    [status setStringValue:LMFit(shortText,available,attributes)];
    if (![[status toolTip] isEqual:message]) {
        [status setToolTip:message];
        if (error || bannerText) LMAnnounce(status,message);
    }
    [statusAction setHidden:[self isOverlayOpen] || !action];
    if (action) {
        [statusAction configure:action label:action selected:YES palette:LMPaletteCurrent()];
        [statusAction setAction:selector];
    }
    [progress setActive:multiBusy];
    if (multiBusy) {
        [progress setCompleted:completed total:denom label:@"Refreshing feeds"];
        [progress setWorking:!canceling];
    }
    [refresh setEnabled:!busy && !opening];
}
- (void)setBanner:(NSString *)text isError:(BOOL)error {
    if (bannerIsError && !error && text) return;
    [NSObject cancelPreviousPerformRequestsWithTarget:self selector:@selector(dismissBanner:) object:nil];
    [bannerText release]; bannerText = [text copy]; bannerIsError = error;
    [self updateStatus];
    if (text && !error) [self performSelector:@selector(dismissBanner:) withObject:nil afterDelay:LMTimeToast/1000.];
}
- (void)dismissBanner:(id)sender { [self setBanner:nil isError:NO]; }
// Many feeds come in one after another. Redraw the list once for all of them.
- (void)reloadSoon {
    if (reloadDue) return;
    reloadDue = YES;
    [self performSelector:@selector(reloadNow) withObject:nil afterDelay:[[store feeds] count] > 20 ? 0.25 : 0];
}
- (void)reloadNow { reloadDue = NO; [self reload]; }
- (void)startFetchForFeed:(LRFeed *)feed {
    if (!feed || [feed isFetching] || [feed isDemoOnly] || canceling || [fetcher isOfflineMode]) return;
    if (!activity) {
        started = completed = 0;
        activity = [LMActivity begin:@"Refresh feeds" owner:self show:@selector(reopen:) stop:@selector(cancelRefresh:)];
    }
    started++;
    [feed setFetching:YES];
    [fetcher fetchFeed:feed];
    [sidebar setNeedsDisplay:YES];
    [list setNeedsDisplay:YES];
    if (![visibleArticles count]) [self render];
    [self updateStatus];
}
- (void)refreshAllFeeds:(id)sender {
    [refresh acknowledgePress];
    for (LRFeed *feed in [store feeds]) [self startFetchForFeed:feed];
    if (![fetcher isBusy]) [self setBanner:[fetcher isOfflineMode] ? @"Offline · Showing downloaded articles" :
        @"Subscribe to a site to get its articles" isError:NO];
}
- (void)refreshSelectedFeed:(id)sender {
    LRFeed *feed = [store feedWithId:selectedFeedId];
    if ([feed isDemoOnly]) [self setBanner:@"This sample feed is available offline" isError:NO];
    else [self startFetchForFeed:feed];
}
- (void)cancelRefresh:(id)sender {
    if (![fetcher isBusy]) return;
    canceling = YES;
    [fetcher cancelAll];
    [list setNeedsDisplay:YES];
    if (![visibleArticles count]) [self render];
    [self updateStatus];
}
- (void)retry:(id)sender {
    if (saveFailed) { [self saveLibrary]; return; }
    for (LRFeed *feed in [store feeds]) if ([[feed lastError] length]) [self startFetchForFeed:feed];
}
- (void)feedFetcherDidFinish:(LRFetchResult *)result {
    LRFeed *feed = [store feedWithId:[result feedId]];
    [[result source] setFetching:NO];
    if (feed && feed == [result source] && [[feed feedURL] isEqual:[result feedURL]] && ![result isCanceled]) {
        if ([result isSuccess]) {
            completed++;
            [feed setLastError:nil]; [feed setLastFetchedAt:[NSDate date]];
            if (![result isNotModified] || [result etag]) [feed setEtag:[result etag]];
            if (![result isNotModified] || [result lastModified]) [feed setLastModified:[result lastModified]];
            LRParsedFeed *parsed = [result parsedFeed];
            if (parsed) {
                if ([[parsed title] length] && ![feed hasCustomTitle]) [feed setTitle:[parsed title]];
                if ([[parsed subtitle] length]) [feed setSubtitle:[parsed subtitle]];
                if ([[parsed siteURL] length]) [feed setSiteURL:[parsed siteURL]];
                [feed mergeArticles:[parsed articles]];
                if ([result foundURL] && ![store feedWithURL:[result foundURL]]) [feed setFeedURL:[result foundURL]];
                [NSObject cancelPreviousPerformRequestsWithTarget:self selector:@selector(prepareText) object:nil];
                [self performSelector:@selector(prepareText) withObject:nil afterDelay:1];
            }
        } else [feed setLastError:[result errorMessage] ?: @"The feed could not be loaded. Try again later."];
        [self saveLibrarySoon]; [self reloadSoon];
    }
    if (![fetcher isBusy]) {
        [activity finish]; activity = nil;
        [self setBanner:canceling ? @"Refresh canceled" :
            [NSString stringWithFormat:@"%lu of %lu feeds updated",(unsigned long)completed,(unsigned long)started] isError:NO];
        canceling = NO;
        if (![visibleArticles count]) [self render];
        if (quitting) [NSApp replyToApplicationShouldTerminate:YES];
    }
    [sidebar setNeedsDisplay:YES];
    [list setNeedsDisplay:YES];
    [self updateStatus];
}
- (BOOL)windowShouldClose:(id)sender {
    if ([LMPrintSheet cancelActiveIn:window]) return NO;
    LMReview *review = [LMReview activeIn:window];
    if (review) { [review cancel:nil]; return NO; }
    if ([self isTypePopoverOpen]) [self dismissTypePopover:NO];
    if ([self isOverlayOpen]) { [self cancelForm:nil]; return NO; }
    if ((saveFailed || saveSoon || saveRunning) && ![self saveLibrary]) return NO;
    [[NSUserDefaults standardUserDefaults] setObject:[window utilityGeometry] forKey:@"ReaderWindow"];
    [discoveryService cancel];
    [self cancelRefresh:nil];
    [self endSummary];
    return YES;
}
- (NSApplicationTerminateReply)prepareToQuit {
    if (!window) return NSTerminateNow;
    if (![self windowShouldClose:window]) return NSTerminateCancel;
    quitting = [fetcher isBusy];
    return quitting ? NSTerminateLater : NSTerminateNow;
}

- (void)presentOverlayView:(NSView *)overlay firstResponder:(NSView *)focusView {
    [self dismissTypePopover:NO];
    [departingOverlay removeFromSuperview];
    [departingOverlay release];
    departingOverlay = nil;
    [formHost addSubview:overlay];
    [formHost setHidden:NO];
    [formHost setAcceptingInput:YES];
    [formTransition setExpanded:YES animated:[window isVisible]];
    [self layoutAll];
    if (focusView) [window makeFirstResponder:focusView];
}

- (LMForm *)makeSubscribeAddressForm {
    LMForm *nextForm = [[[LMForm alloc] initWithFrame:[surface bounds] title:@"Subscribe to a site" action:@"Subscribe"
        resultExample:@"Enter a web address, for example example.org." delegate:self] autorelease];
    [nextForm addField:@"url" label:@"Site or feed address" required:YES value:@""
        help:@"The address of a site or of its feed, for example example.org" remedy:@"Enter a web address, for example example.org."];
    [nextForm addField:@"title" label:@"Custom title" required:NO value:@"" help:@"Leave blank to use the feed title." remedy:@"Check the value and try again."];
    [nextForm addField:@"folder" label:@"Folder" required:NO value:folder ?: [[store feedWithId:selectedFeedId] folderName] ?: @"Subscriptions"
        help:@"Enter an existing or new folder name." remedy:@"Check the value and try again."];
    [nextForm addAction:@"Cancel" target:self selector:@selector(cancelForm:)];
    return nextForm;
}

- (void)presentAddFeedsOnSegment:(NSInteger)segment {
    if (opening || [store libraryUnreadable]) return;
    if (addFeedsView) {
        [addFeedsView setSelectedSegment:segment focus:YES];
        return;
    }
    if (form) return;
    [editingFeedId release];
    editingFeedId = nil;
    LMForm *addrForm = [self makeSubscribeAddressForm];
    addFeedsView = [[LRAddFeedsView alloc] initWithOwner:self addressForm:addrForm initialSegment:segment];
    [addFeedsView setTextScale:scale touch:touch rtl:rtl];
    form = addrForm;
    NSView *focusView = (segment == 1)
        ? (NSView *)[addrForm fieldForKey:@"url"]
        : (NSView *)[addFeedsView discoverSearchField];
    [self presentOverlayView:addFeedsView firstResponder:focusView];
}

- (void)showDiscoverPanel:(id)sender {
    (void)sender;
    if ([self isOverlayOpen] && !addFeedsView) return;
    [subscribe acknowledgePress];
    [self presentAddFeedsOnSegment:0];
}

- (void)showSubscribePanel:(id)sender {
    (void)sender;
    if ([self isOverlayOpen] && !addFeedsView) return;
    [self presentAddFeedsOnSegment:1];
}

- (void)showFeedSettingsPanel:(id)sender {
    LRFeed *feed = [store feedWithId:selectedFeedId];
    if (!feed || [self isOverlayOpen] || [store libraryUnreadable]) return;
    [editingFeedId release];
    editingFeedId = [selectedFeedId copy];
    LMForm *nextForm = [[[LMForm alloc] initWithFrame:[surface bounds] title:@"Feed settings" action:@"Save"
        resultExample:@"Enter a web address, for example example.org." delegate:self] autorelease];
    [nextForm addField:@"url" label:@"Feed address" required:YES value:[feed feedURL] ?: @""
        help:@"The address of the site or of its feed." remedy:@"Enter a web address, for example example.org."];
    NSTextField *titleField = [nextForm addField:@"title" label:@"Custom title" required:NO
        value:[feed hasCustomTitle] ? ([feed title] ?: @"") : @""
        help:@"Leave blank to use the publisher's feed title." remedy:@"Check the value and try again."];
    [nextForm addField:@"folder" label:@"Folder" required:NO value:[feed folderName] ?: @"Subscriptions"
        help:@"Enter an existing or new folder name." remedy:@"Check the value and try again."];
    [nextForm addAction:@"Cancel" target:self selector:@selector(cancelForm:)];
    form = nextForm;
    [nextForm setTextScale:scale touch:touch];
    [self presentOverlayView:nextForm firstResponder:titleField];
}

- (BOOL)form:(LMForm *)sender acceptsValue:(NSString *)value forKey:(NSString *)key {
    return ![key isEqual:@"url"] || [LRStore webURLFromTyped:value];
}
- (void)cancelForm:(id)sender {
    (void)sender;
    [discoveryService cancel];
    [window makeFirstResponder:nil];
    [departingOverlay removeFromSuperview];
    [departingOverlay release];
    departingOverlay = nil;
    NSView *closing = [(NSView *)addFeedsView ?: (NSView *)form retain];
    [addFeedsView autorelease];
    addFeedsView = nil;
    form = nil;
    [editingFeedId release];
    editingFeedId = nil;
    [formHost setAcceptingInput:NO];
    if (!LMReducedMotion() && [window isVisible] && formProgress > 0.001 && closing) {
        departingOverlay = closing;
        [formTransition setExpanded:NO animated:YES];
    } else {
        [closing removeFromSuperview];
        [closing release];
        [formTransition seek:0.0];
        [formHost setHidden:YES];
    }
    [self layoutAll];
    if ([self shouldShowEmptyOnboarding]) {
        [emptyOnboardingView focusPrimaryControl];
    } else {
        [window makeFirstResponder:page==LMDetail ? (NSView *)articleTextView : page==LMNavigation ? (NSView *)sidebar : (NSView *)list];
    }
}

- (BOOL)addDiscoveredFeed:(LRDiscoveredFeed *)df {
    if (!df) return NO;
    return [self subscribeToFeeds:[NSArray arrayWithObject:df]] > 0;
}

- (NSUInteger)subscribeToFeeds:(NSArray *)discoveredFeeds {
    if ([store libraryUnreadable] || ![discoveredFeeds count]) return 0;
    BOOL wasEmpty = ![[store feeds] count];
    NSMutableArray *added = [NSMutableArray array];
    for (LRDiscoveredFeed *df in discoveredFeeds) {
        NSString *url = [df feedURL];
        if (![LRStore isSafeWebURL:url] || [store feedWithURL:url]) continue;
        NSString *folderName = [[df categoryName] length] ? [df categoryName] : @"Subscriptions";
        LRFeed *feed = [store addFeedWithURL:url title:[df title] folder:folderName];
        if (feed) {
            if ([[df siteURL] length]) [feed setSiteURL:[df siteURL]];
            if ([[df subtitle] length]) [feed setSubtitle:[df subtitle]];
            [added addObject:feed];
        }
    }
    if (![added count]) {
        [addFeedsView refreshAddedStates];
        return 0;
    }
    [self saveLibrary];
    if (wasEmpty) {
        [self choose:[added firstObject]];
        if (![self isOverlayOpen]) [self showList:nil];
    } else {
        [self reload];
    }
    [addFeedsView refreshAddedStates];
    for (LRFeed *feed in added) [self startFetchForFeed:feed];
    if ([added count] == 1) {
        [self setBanner:[NSString stringWithFormat:@"Added “%@”", [[added firstObject] title] ?: @"feed"] isError:NO];
    } else {
        [self setBanner:[NSString stringWithFormat:@"Added %lu feeds", (unsigned long)[added count]] isError:NO];
    }
    return [added count];
}

- (void)runOnlineDiscoveryForQuery:(NSString *)query {
    if (!addFeedsView) return;
    [addFeedsView setSearching:YES];
    [discoveryService searchOnlineForQuery:query offlineMode:[fetcher isOfflineMode]];
}

- (void)cancelDiscoverySearch {
    [discoveryService cancel];
}

- (void)discoveryService:(LRDiscoveryService *)service
         didFinishSearch:(NSUInteger)token
                   query:(NSString *)query
                 results:(NSArray *)results
              statusNote:(NSString *)note
                 isError:(BOOL)isError {
    (void)service;
    [addFeedsView applySearchToken:token query:query results:results statusNote:note isError:isError];
}
- (void)submitForm:(LMForm *)sender {
    NSString *url = [LRStore webURLFromTyped:[sender stringForKey:@"url"]];
    if (!url) return;
    NSString *title = [sender stringForKey:@"title"], *name = [sender stringForKey:@"folder"];
    NSString *editId = editingFeedId ? [[editingFeedId retain] autorelease] : nil;
    [self cancelForm:nil];
    if (editId) {
        LRFeed *feed = [store feedWithId:editId];
        if (!feed) return;
        BOOL urlChanged = ![[feed feedURL] isEqual:url];
        if (urlChanged) {
            [fetcher cancelFeed:feed];
            [feed setFeedURL:url];
            [feed setEtag:nil];
            [feed setLastModified:nil];
            [feed setLastError:nil];
        }
        NSString *trimmedTitle = [title stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
        if ([trimmedTitle length]) {
            [feed setTitle:trimmedTitle];
            [feed setCustomTitle:YES];
        } else {
            [feed setCustomTitle:NO];
        }
        NSString *trimmedFolder = [name stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
        [feed setFolderName:[trimmedFolder length] ? trimmedFolder : @"Subscriptions"];
        [self saveLibrary];
        [self reload];
        if (urlChanged) [self startFetchForFeed:feed];
        else [self setBanner:@"Saved feed settings" isError:NO];
        return;
    }
    [self subscribeToURL:url title:title folder:name];
}
- (BOOL)subscribeToURL:(NSString *)url title:(NSString *)title folder:(NSString *)name {
    LRFeed *feed = [store addFeedWithURL:url title:title folder:name];
    if (!feed) { [self setBanner:@"Enter a web address, for example example.org" isError:YES]; return NO; }
    if ([title length]) [feed setCustomTitle:YES];
    BOOL saved = [self saveLibrary];
    [self choose:feed]; [self showList:nil]; [sidebar revealSelection];
    [self startFetchForFeed:feed];
    return saved;
}
- (void)unsubscribeSelectedFeed:(id)sender {
    LRFeed *feed = [store feedWithId:selectedFeedId];
    if (!feed) return;
    [fetcher cancelFeed:feed];
    if ([store removeFeedWithId:selectedFeedId]) {
        [self saveLibrary]; [self choose:[NSNumber numberWithInt:0]];
        [self setBanner:@"Unsubscribed · Restore from the Reader menu" isError:NO];
    }
}
- (void)restoreSubscription:(id)sender {
    LRFeed *feed = [[store removedFeeds] lastObject];
    if (feed && [store restoreFeed:feed]) { [self saveLibrary]; [self choose:feed]; [self showList:nil]; }
}
- (void)copyURL:(NSString *)url {
    NSPasteboard *pb = [NSPasteboard generalPasteboard];
    [pb declareTypes:[NSArray arrayWithObject:NSStringPboardType] owner:nil];
    BOOL ok = [pb setString:url forType:NSStringPboardType];
    [self setBanner:ok ? @"Link copied" : @"Could not copy link" isError:!ok];
}
- (void)copySelectedLink:(id)sender {
    NSString *link = [[self selectedArticle] link];
    if ([LRStore isSafeWebURL:link]) [self copyURL:link];
}
- (void)launchURL:(NSString *)url {
    if (![LRHTMLRenderer isSafeLinkURL:url]) return;
    NSString *opener = @"/usr/lib/lumenstep/bin/xdg-open";
    if (![[NSFileManager defaultManager] isExecutableFileAtPath:opener]) opener = @"/usr/bin/xdg-open";
    @try { [NSTask launchedTaskWithLaunchPath:opener arguments:[NSArray arrayWithObject:url]]; }
    @catch (NSException *exception) { [self copyURL:url]; }
}
- (void)openSelectedLink:(id)sender { [self launchURL:[[self selectedArticle] link]]; }
- (void)reviewLink:(LMReview *)review {
    if ([review confirmed]) [self launchURL:pendingLink];
    [pendingLink release]; pendingLink = nil;
}
- (BOOL)textView:(NSTextView *)text clickedOnLink:(id)link atIndex:(NSUInteger)index {
    NSString *url = [link description];
    if (![LRHTMLRenderer isSafeLinkURL:url] || pendingLink || index >= [[text string] length]) return YES;
    NSRange range;
    [[text textStorage] attribute:NSLinkAttributeName atIndex:index effectiveRange:&range];
    NSString *name = [[text string] substringWithRange:range];
    if (![LRStore isSafeWebURL:url] || (![name isEqual:url] && [name rangeOfString:@"."].length)) {
        if ([self isTypePopoverOpen]) [self dismissTypePopover:NO];
        pendingLink = [url copy];
        LMReview *sheet = [LMReview presentIn:window header:LMSizeHeader title:@"Open external link?"
            explanation:url confirm:@"Open" target:self action:@selector(reviewLink:)];
        [sheet setConstructive:YES];
        [sheet setTextScale:scale touch:touch rightToLeft:rtl];
    } else [self launchURL:url];
    return YES;
}
