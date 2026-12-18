// SPDX-License-Identifier: GPL-3.0-or-later
#import "LRWindow.h"

@interface LRReaderController (Private)
- (void)reload;
- (BOOL)saveLibrary;
- (BOOL)windowShouldClose:(id)sender;
- (BOOL)moveToLink:(BOOL)reverse;
- (BOOL)textView:(NSTextView *)text clickedOnLink:(id)link atIndex:(NSUInteger)index;
- (NSUInteger)index;
- (void)choose:(id)item;
- (void)searchChanged:(id)note;
- (void)setBanner:(NSString *)text isError:(BOOL)error;
@end
@interface LRReaderController (Tests)
- (void)exercise:(NSString *)base;
@end

@implementation LRReaderController (Tests)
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
    [self increaseFontSize:nil];
    [self toggleSerifFont:nil];
    [self setThemeSepia:nil];
    [window setContentSize:NSMakeSize(320,460)];
    [window setContentSize:NSMakeSize(980,460)];
    [self toggleSerifFont:nil]; [self resetFontSize:nil]; [self toggleReadingMode:nil];
    check(fabs(NSMinY([articleTextView visibleRect])-y)<2 && [articleTextView selectedRange].location==442,
        @"Focus, narrow reflow and type round trip keep the selection and anchor");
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
    [self retry:nil]; [self drainRefresh];
    check([[retry title] isEqual:@"Wetlands"] && [[retry folderName] isEqual:@"Field notes"] &&
        ![retry lastError] && [[retry articles] count]==2,@"Retry keeps custom title and folder");
    [self subscribeToURL:[base stringByAppendingString:@"/slow"] title:@"Reeds" folder:nil];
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
}
@end
