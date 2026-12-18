// SPDX-License-Identifier: GPL-3.0-or-later
- (BOOL)saveLibrary {
    saveFailed = ![store saveToDisk:NULL];
    [self updateStatus];
    return !saveFailed;
}
- (void)updateStatus {
    if (!status) return;
    LRFeed *failure = nil;
    for (LRFeed *feed in [store feeds]) if ([[feed lastError] length]) {
        failure = feed;
        if ([[feed feedId] isEqual:selectedFeedId]) break;
    }
    BOOL busy = [fetcher isBusy], error = saveFailed || failure || bannerIsError || [store libraryUnreadable];
    NSString *message = bannerText, *action = nil;
    SEL selector = @selector(retry:);
    if ([store libraryUnreadable]) message = @"Library unreadable. Original preserved. Check Library.plist and reopen.";
    else if (saveFailed) { message = @"Changes not saved. Check available space and permissions."; action = @"Retry"; }
    else if (busy) {
        message = canceling ? @"Canceling refresh…" : [NSString stringWithFormat:@"Refreshing feeds   ·   %lu of %lu updated",
            (unsigned long)completed,(unsigned long)started];
        action = canceling ? nil : @"Cancel"; selector = @selector(cancelRefresh:);
    } else if (failure) {
        message = [NSString stringWithFormat:@"%@   ·   %@",[failure title],[failure lastError]];
        action = [fetcher isOfflineMode] ? nil : @"Retry";
    } else if (bannerIsError) { action = @"Dismiss"; selector = @selector(dismissBanner:); }
    if (!message) message = [NSString stringWithFormat:@"%@   ·   %lu downloaded article%@%@",
        [self scopeTitle],(unsigned long)[visibleArticles count],[visibleArticles count]==1 ? @"" : @"s",
        [fetcher isOfflineMode] ? @"   ·   Offline" : @""];
    [status setTextColor:error ? LMRawColor(LMPaletteCurrent().critical) : LMRawColor(LMPaletteCurrent().mutedStrong)];
    NSDictionary *attributes = [NSDictionary dictionaryWithObject:[status font] forKey:NSFontAttributeName];
    NSRect bounds = [surface bounds], button = [statusAction frame];
    CGFloat width = NSWidth(bounds)-2*LMSpace4-(action ? NSWidth(button) : 0);
    CGFloat height = LMTypeCaptionHeight*scale;
    [status setFrame:LMLogicalRect(bounds,NSMakeRect(LMSpace4,NSMidY(button)-height/2,width,height),rtl)];
    CGFloat available = MAX(0,NSWidth([status frame])-LMSpace2);
    NSString *shortText = message;
    if (!error && !busy && !bannerText && [message sizeWithAttributes:attributes].width > available)
        shortText = [NSString stringWithFormat:@"%lu articles",(unsigned long)[visibleArticles count]];
    [status setStringValue:LMFit(shortText,available,attributes)];
    if (![[status toolTip] isEqual:message]) {
        [status setToolTip:message];
        if (error || bannerText) LMAnnounce(status,message);
    }
    [statusAction setHidden:form || !action];
    if (action) {
        [statusAction configure:action label:action selected:YES palette:LMPaletteCurrent()];
        [statusAction setAction:selector];
    }
    [progress setActive:busy && !form];
    if (busy) {
        [progress setCompleted:completed total:started label:@"Refreshing feeds"];
        [progress setWorking:!canceling];
    }
    [refresh setEnabled:!busy];
}
- (void)setBanner:(NSString *)text isError:(BOOL)error {
    if (bannerIsError && !error && text) return;
    [NSObject cancelPreviousPerformRequestsWithTarget:self selector:@selector(dismissBanner:) object:nil];
    [bannerText release]; bannerText = [text copy]; bannerIsError = error;
    [self updateStatus];
    if (text && !error) [self performSelector:@selector(dismissBanner:) withObject:nil afterDelay:LMTimeToast/1000.];
}
- (void)dismissBanner:(id)sender { [self setBanner:nil isError:NO]; }
- (void)startFetchForFeed:(LRFeed *)feed {
    if (!feed || [feed isFetching] || [feed isDemoOnly] || canceling || [fetcher isOfflineMode]) return;
    if (!activity) {
        started = completed = 0;
        activity = [LMActivity begin:@"Refresh feeds" owner:self show:@selector(reopen:) stop:@selector(cancelRefresh:)];
    }
    started++;
    [feed setFetching:YES];
    [fetcher fetchFeed:feed];
    [sidebar setNeedsDisplay:YES]; [self updateStatus];
}
- (void)refreshAllFeeds:(id)sender {
    for (LRFeed *feed in [store feeds]) [self startFetchForFeed:feed];
    if (![fetcher isBusy]) [self setBanner:[fetcher isOfflineMode] ? @"Offline · Showing downloaded articles" :
        @"Subscribe to an RSS or Atom feed to get updates" isError:NO];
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
            }
        } else [feed setLastError:[result errorMessage] ?: @"Refresh failed"];
        [self saveLibrary]; [self reload];
    }
    if (![fetcher isBusy]) {
        [activity finish]; activity = nil;
        [self setBanner:canceling ? @"Refresh canceled" :
            [NSString stringWithFormat:@"%lu of %lu feeds updated",(unsigned long)completed,(unsigned long)started] isError:NO];
        canceling = NO;
        if (quitting) [NSApp replyToApplicationShouldTerminate:YES];
    }
    [sidebar setNeedsDisplay:YES]; [self updateStatus];
}
- (BOOL)windowShouldClose:(id)sender {
    LMReview *review = [LMReview activeIn:window];
    if (review) { [review cancel:nil]; return NO; }
    if (form) { [self cancelForm:nil]; return NO; }
    if (saveFailed && ![self saveLibrary]) return NO;
    [[NSUserDefaults standardUserDefaults] setObject:[window utilityGeometry] forKey:@"ReaderWindow"];
    [self cancelRefresh:nil];
    return YES;
}
- (NSApplicationTerminateReply)prepareToQuit {
    if (!window) return NSTerminateNow;
    if (![self windowShouldClose:window]) return NSTerminateCancel;
    quitting = [fetcher isBusy];
    return quitting ? NSTerminateLater : NSTerminateNow;
}

- (void)showSubscribePanel:(id)sender {
    if (form || [store libraryUnreadable]) return;
    form = [[[LMForm alloc] initWithFrame:[surface bounds] title:@"Subscribe to a feed" action:@"Subscribe"
        resultExample:@"Enter an HTTP or HTTPS feed address." delegate:self] autorelease];
    [surface addSubview:form];
    NSTextField *url = [form addField:@"url" label:@"Feed address" required:YES value:@""
        help:@"RSS or Atom, for example https://example.org/feed.xml" remedy:@"Enter an HTTP or HTTPS feed address."];
    [form addField:@"title" label:@"Custom title" required:NO value:@"" help:@"Leave blank to use the feed title." remedy:@"Check the value and try again."];
    [form addField:@"folder" label:@"Folder" required:NO value:folder ?: [[store feedWithId:selectedFeedId] folderName] ?: @"Subscriptions"
        help:@"Enter an existing or new folder name." remedy:@"Check the value and try again."];
    [form addAction:@"Cancel" target:self selector:@selector(cancelForm:)];
    [form setTextScale:scale touch:touch];
    [self layoutAll]; [window makeFirstResponder:url];
}
- (BOOL)form:(LMForm *)sender acceptsValue:(NSString *)value forKey:(NSString *)key {
    return ![key isEqual:@"url"] || [LRStore isSafeWebURL:value];
}
- (void)cancelForm:(id)sender {
    [window makeFirstResponder:nil];
    [[form retain] autorelease]; [form removeFromSuperview]; form = nil;
    [self layoutAll];
    [window makeFirstResponder:page==LMDetail ? (NSView *)articleTextView : page==LMNavigation ? sidebar : list];
}
- (void)submitForm:(LMForm *)sender {
    NSString *url = [sender stringForKey:@"url"];
    if (![LRStore isSafeWebURL:url]) return;
    NSString *title = [sender stringForKey:@"title"], *name = [sender stringForKey:@"folder"];
    [self cancelForm:nil];
    [self subscribeToURL:url title:title folder:name];
}
- (BOOL)subscribeToURL:(NSString *)url title:(NSString *)title folder:(NSString *)name {
    LRFeed *feed = [store addFeedWithURL:url title:title folder:name];
    if (!feed) { [self setBanner:@"Enter an HTTP or HTTPS address" isError:YES]; return NO; }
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
        pendingLink = [url copy];
        LMReview *sheet = [LMReview presentIn:window header:LMSizeHeader title:@"Open external link?"
            explanation:url confirm:@"Open" target:self action:@selector(reviewLink:)];
        [sheet setTextScale:scale touch:touch rightToLeft:rtl];
    } else [self launchURL:url];
    return YES;
}
