// SPDX-License-Identifier: GPL-2.0-or-later

@implementation LMMusicController (Books)
- (void)goBooks:(id)sender { [self selectSection:LMViewBooks]; }
- (void)importBook:(NSString *)path {
    [self beginSource:@"book" title:@"Reading chapters…" term:path item:nil];
}
- (void)chooseBookFolder:(BOOL)folder {
    NSOpenPanel *panel=[NSOpenPanel openPanel];
    [panel setTitle:folder?@"Choose a folder for one audiobook":@"Choose an audiobook file"];
    [panel setCanChooseFiles:!folder]; [panel setCanChooseDirectories:folder];
    [panel setAllowsMultipleSelection:NO];
    if ([panel runModal]==NSOKButton) [self importBook:[panel filename]];
}
- (void)addBook:(id)sender { [self chooseBookFolder:NO]; }
- (void)addBookFolder:(id)sender { [self chooseBookFolder:YES]; }
- (void)removeBook:(id)sender {
    if (![self allowed:@selector(removeBook:)]) return;
    [listen->books removeObject:[selectedTrack path]];
    [listen->recent removeObject:[selectedTrack path]];
    [self reloadUI]; [self showToast:@"Removed from shelf · Files, progress and bookmarks kept"];
}
- (void)acceptBook:(LMTrack *)book {
    // Refresh in place, keeping occurrence IDs, progress and notes. A changed
    // edition must never silently replace the audio underneath a playing book.
    for (NSUInteger i=0;i<[playbackQueue count];i++) {
        LMTrack *old=[playbackQueue objectAtIndex:i];
        if (![[old path] isEqual:[book path]]) continue;
        [playbackQueue replaceObjectAtIndex:i withObject:book];
        if (i==queueIndex && ![[old source] isEqual:[book source]])
            [self loadIndex:i context:nil play:NO];
    }
    [self goBooks:nil]; [self revealKey:[book path]];
    if (requestedSeek>=0) {
        double seconds=requestedSeek;
        [self loadIndex:0 context:[NSArray arrayWithObject:book] play:NO];
        [self applyRequestedSeek];
        if ([engine positionSeconds]>=MIN(seconds,[book duration])-1) [engine play];
    }
}
- (double)bookTime:(LMTrack *)book {
    if ([[book path] isEqual:[[engine currentTrack] path]]) return [engine positionSeconds];
    NSNumber *mark=[listen->positions objectForKey:[book path]];
    return mark?MAX(0,[mark doubleValue]):0;
}
- (void)showChapters:(id)sender {
    if (viewingMarks) { [self clearDrilldown]; return; }
    if (openBook) return;
    LMTrack *t=[selectedTrack isBook]?selectedTrack:[engine currentTrack];
    if (![t isBook]) return;
    [t retain];
    if (activeSection!=LMViewBooks) {
        [self goBooks:nil];
        [self revealKey:[t path]];
    }
    [self recordDetailVisit];
    openBook=t;
    [self clearSourceSearch]; [self reloadUI];
    [stageView scrollPoint:NSZeroPoint];
    [self revealKey:[[t chapterAt:[self bookTime:t]] objectForKey:@"id"]];
    [window makeFirstResponder:stageView];
}
- (void)showBookmarks:(id)sender {
    if (viewingMarks) return;
    if (!openBook) [self showChapters:sender];
    if (!openBook) return;
    [self recordDetailVisit];
    viewingMarks=YES;
    [self clearSourceSearch];
    [self reloadUI]; [stageView scrollPoint:NSZeroPoint];
}
- (NSArray *)bookRows {
    NSArray *rows=viewingMarks?[listen->marks objectForKey:[openBook path]]:[[openBook source] objectForKey:@"chapters"];
    NSMutableArray *filtered=[NSMutableArray array];
    for (NSDictionary *row in rows)
        if (![searchQuery length] || [[row objectForKey:@"title"] rangeOfString:searchQuery options:NSCaseInsensitiveSearch].location!=NSNotFound)
            [filtered addObject:row];
    return filtered;
}
- (NSDictionary *)selectedPoint {
    NSString *key=[stageView selected];
    NSUInteger i=key?[visibleIDs indexOfObject:key]:NSNotFound;
    return openBook && i<[stageView->items count]?[stageView->items objectAtIndex:i]:nil;
}
- (void)playPoint:(id)sender {
    NSDictionary *row=[self selectedPoint];
    if (!row) return;
    double time=[[row objectForKey:@"start"] doubleValue];
    if (time>=[openBook duration]) { [self showToast:@"This bookmark is past the end of this edition"]; return; }
    if (![[openBook path] isEqual:[[engine currentTrack] path]])
        [self loadIndex:0 context:[NSArray arrayWithObject:openBook] play:NO];
    if (![[openBook path] isEqual:[[engine currentTrack] path]]) return;
    [error release]; error=nil;
    generation++; [engine seekToSeconds:time];
    if (![engine isPlaying]) [engine play];
    [self updatePlayer];
}
- (void)resumeBook:(id)sender {
    if (![selectedTrack isBook]) return;
    if (![[selectedTrack path] isEqual:[[engine currentTrack] path]])
        [self loadIndex:0 context:[NSArray arrayWithObject:selectedTrack] play:YES];
    else if (![engine isPlaying]) [self togglePlayPause:nil];
}
- (void)addBookmark:(id)sender {
    LMTrack *book=[engine currentTrack];
    if (![book isBook] || newPlaylistBarVisible) return;
    bookmarkTime=[engine positionSeconds]; bookmarkTarget=[[book path] copy];
    NSString *hint=[NSString stringWithFormat:@"Bookmark at %@",LMPlaybackClock(bookmarkTime)];
    [[newPlaylistField cell] setPlaceholderString:hint]; [newPlaylistField setToolTip:hint];
    [newPlaylistField setStringValue:@""];
    [self showNewPlaylistPrompt:nil];
}
- (void)saveBookmark:(NSString *)name {
    NSString *key=[[bookmarkTarget retain] autorelease];
    NSString *uid=newID();
    if (![name length]) name=LMPlaybackClock(bookmarkTime);
    NSDictionary *point=[NSDictionary dictionaryWithObjectsAndKeys:uid,@"id",name,@"title",
        [NSNumber numberWithDouble:bookmarkTime],@"start",nil];
    NSMutableArray *points=[NSMutableArray arrayWithArray:[listen->marks objectForKey:key]?:[NSArray array]];
    [points addObject:point];
    [points sortUsingDescriptors:[NSArray arrayWithObject:[NSSortDescriptor sortDescriptorWithKey:@"start" ascending:YES]]];
    [listen setBookmarks:points forBook:key];
    [self cancelNewPlaylist:nil];
    [self reloadUI];
    if (viewingMarks && [[openBook path] isEqual:key]) [self revealKey:uid];
    [self showToast:[NSString stringWithFormat:@"Bookmark saved at %@",LMPlaybackClock(bookmarkTime)]];
}
- (void)deleteBookmark:(id)sender {
    NSDictionary *row=[self selectedPoint];
    if (!viewingMarks || !row) return;
    NSString *key=[openBook path];
    NSMutableArray *points=[NSMutableArray arrayWithArray:[listen->marks objectForKey:key]];
    [points removeObject:row];
    [listen setBookmarks:points forBook:key];
    [self reloadUI]; [self showToast:@"Bookmark deleted · Ctrl+Z to undo"];
}
- (void)changeBookmarkHistory:(BOOL)redo {
    if (!viewingMarks) return;
    NSString *key=[openBook path];
    NSUndoManager *manager=[listen historyForBook:key];
    if (redo?![manager canRedo]:![manager canUndo]) return;
    NSArray *prior=[[[listen->marks objectForKey:key] retain] autorelease];
    if (redo) [manager redo]; else [manager undo];
    [self reloadUI];
    for (NSDictionary *point in [listen->marks objectForKey:key])
        if (![prior containsObject:point]) [self revealKey:[point objectForKey:@"id"]];
    [self showToast:redo?@"Bookmark change redone":@"Bookmark change undone"];
}
- (void)endChapter:(id)sender {
    LMTrack *book=[engine currentTrack];
    if (![book isBook]) return;
    [sleepUntil release]; sleepUntil=nil;
    double end=[[[book chapterAt:[engine positionSeconds]] objectForKey:@"end"] doubleValue];
    [engine setPauseBoundary:[engine hasPauseBoundary]?0:end];
    [self layoutViews]; [bar refresh];
    [self showToast:[engine hasPauseBoundary]?@"Playback will pause at the end of this chapter":@"Sleep timer canceled"];
}
- (void)bookButtons:(NSString **)names commands:(SEL *)commands {
    if (!openBook) {
        names[0]=@"Add Book…"; commands[0]=@selector(addBook:);
        names[1]=@"Add Folder…"; commands[1]=@selector(addBookFolder:);
        if (!selectedTrack) return;
        names[2]=@"Chapters"; commands[2]=@selector(showChapters:);
        names[3]=@"Play"; commands[3]=@selector(resumeBook:);
        names[4]=@"Bookmarks"; commands[4]=@selector(showBookmarks:);
        names[5]=@"Remove from Shelf"; commands[5]=@selector(removeBook:);
        return;
    }
    names[0]=viewingMarks?@"Play Bookmark":@"Play Chapter"; commands[0]=@selector(playPoint:);
    names[1]=viewingMarks?@"Chapters":@"Bookmarks"; commands[1]=viewingMarks?@selector(showChapters:):@selector(showBookmarks:);
    names[2]=@"Add Bookmark"; commands[2]=@selector(addBookmark:);
    names[3]=viewingMarks?@"Delete":@"Resume"; commands[3]=viewingMarks?@selector(deleteBookmark:):@selector(resumeBook:);
    names[4]=[engine hasPauseBoundary]?@"Cancel Sleep":@"Sleep at Chapter End"; commands[4]=@selector(endChapter:);
    names[5]=[self transcriptCommandFor:actions[5]]; commands[5]=@selector(transcribe:);
}
@end
