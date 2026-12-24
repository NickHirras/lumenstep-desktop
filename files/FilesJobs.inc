// SPDX-License-Identifier: GPL-2.0-or-later
- (void)showActivity:(id)sender { [[FilesActivity shared] show:self]; }

- (void)cancelTransfer:(id)sender
{
    FilesActivity *job = [FilesActivity shared];
    if (job->owner != self || !job->registration) return;
    job->stopping = YES;
    if (job->running) {
        job->running->archiveCancelFlag = 1;
        g_cancellable_cancel(job->running->cancel);
    }
    [job update];
    [[LMReview activeIn:[self window]] cancel:self];
}

- (void)transferWorker:(FilesTransfer *)item
{
    NSAutoreleasePool *pool = [NSAutoreleasePool new];
    NSString *failure = nil;
    @try { failure = [item execute]; }
    @catch (NSException *e) { item->uncertain = YES; failure = @"Operation interrupted. Check both locations."; }
    [self performSelectorOnMainThread:@selector(transferFinished:)
        withObject:failure ?: @"" waitUntilDone:NO];
    [pool drain];
}

- (void)runNextTransfer
{
    FilesActivity *job = [FilesActivity shared];
    if (job->running || job->owner != self) return;
    if (job->stopping) {
        for (FilesTransfer *item in job->pending) item->skipped = YES;
        [job->pending removeAllObjects];
    }
    job->running = [job->pending firstObject];
    [job update];
    if (job->running) {
        [job->pending removeObjectAtIndex:0];
        [NSThread detachNewThreadSelector:@selector(transferWorker:) toTarget:self withObject:job->running];
        return;
    }
    if ([job->inverses count]) {
        NSMutableArray *stack = job->historyDirection < 0 ? redoBatches : undoBatches;
        [stack addObject:[[job->inverses copy] autorelease]];
        if ([stack count] > 50) [stack removeObjectAtIndex:0];
    }
    [job->registration finish];
    job->registration = nil;
    [job update];
    BOOL failed = NO;
    NSString *revealDir = nil;
    for (FilesTransfer *item in job->batch) {
        if (item->reason && !item->skipped) failed = YES;
        if (item->complete && item->navigateToExtractedOnSuccess && [item->target length] && !revealDir) {
            revealDir = [item->target stringByDeletingLastPathComponent];
        }
    }
    [[NSNotificationCenter defaultCenter] postNotificationName:@"FilesMutationFinished" object:self];
    if (revealDir && ![revealDir isEqual:[self currentPath]] && ![LMReview activeIn:[self window]]) {
        [self navigate:revealDir record:YES];
    }
    NSMutableIndexSet *indexes = [NSMutableIndexSet indexSet];
    for (NSString *path in job->created) {
        NSUInteger index = [[collection keys] indexOfObject:path];
        if (index != NSNotFound) [indexes addIndex:index];
    }
    // A completed transfer reveals its results. Assistive selection-only
    // requests use a separate path that leaves keyboard focus unchanged.
    if ([indexes count] && ![LMReview activeIn:[self window]] && [collection setIndexes:indexes]) {
        [self syncSelection];
        [self revealFocus];
    }
    [self showStatus:job->summary];
    if (getenv("LUMEN_FILES_TEST")) NSLog(@"FilesActivity: %@",job->summary);
    if (failed) [job show:self];
}

- (void)resolveCollision:(LMReview *)sheet
{
    FilesActivity *job = [FilesActivity shared];
    FilesTransfer *item = job->running;
    if (!item || job->owner != self) return;
    job->awaitingChoice = NO;
    if ([sheet choseSave]) {
        if (![job->reviewedStamp isEqual:fileStamp(item->target,NO)] ||
            fileStamp(job->alternative,YES)) {
            item->reason = [@"Destination changed. Retry to review again." copy];
        } else {
            [item->target release]; item->target = [job->alternative copy];
            [job->pending insertObject:item atIndex:0];
        }
    } else {
        item->skipped = YES;
        if (![sheet confirmed]) job->stopping = YES;
    }
    job->running = nil;
    [self runNextTransfer];
}

- (void)transferFinished:(NSString *)failure
{
    FilesActivity *job = [FilesActivity shared];
    FilesTransfer *item = job->running;
    if (item->collision && !job->stopping && [[self window] isVisible]) {
        [job->reviewedStamp release]; job->reviewedStamp = [fileStamp(item->target,NO) copy];
        [job->alternative release];
        job->alternative = [uniqueDestinationPath([item->target stringByDeletingLastPathComponent],
            [item->target lastPathComponent]) copy];
        NSString *message = [NSString stringWithFormat:@"Incoming\n%@\n\nAlready here\n%@\n\nKeep Both uses “%@”. Skip leaves this item in place. Cancel stops the remaining items.",
            [item incomingDescription],describeFile(item->target),[job->alternative lastPathComponent]];
        LMReview *sheet = [LMReview presentIn:[self window] header:[self reviewHeaderHeight] title:@"That name is already in use"
            explanation:message confirm:@"Skip" target:self action:@selector(resolveCollision:)];
        if (sheet) {
            job->awaitingChoice = YES;
            [job update];
            [sheet offerSafeDefault:@"Keep Both"];
            // Skip leaves both files as they are.
            [sheet setConstructive:YES];
            [[[self window] contentView] setNeedsDisplay:YES];
            return;
        }
    }
    if ([failure length]) {
        item->reason = [failure copy];
        item->skipped = job->stopping && !item->committed;
    } else {
        item->complete = YES;
        if (!item->committed) item->committed = [fileStamp(item->target,NO) copy];
        FilesTransfer *inverse = [item inverse];
        if (inverse) [job->inverses addObject:inverse];
        if (item->target) [job->created addObject:item->target];
        if (item->operation != FilesCopy && item->operation != FilesCompress && item->operation != FilesExtract) {
            NSUInteger idx = [favoritePaths indexOfObject:item->source];
            if (idx != NSNotFound) {
                if (item->operation == FilesMove) [favoritePaths replaceObjectAtIndex:idx withObject:item->target];
                else [favoritePaths removeObjectAtIndex:idx];
                [self saveFavorites];
            }
        }
        if (getenv("LUMEN_FILES_TEST") && [job->origin isEqual:@"Drop"])
            NSLog(@"FilesDrop: %@ %@ -> %@",item->operation == FilesMove ? @"move" : @"copy",
                [item->source lastPathComponent],[[item->target stringByDeletingLastPathComponent] lastPathComponent]);
    }
    job->running = nil;
    [self runNextTransfer];
}

- (void)showTransferProgress:(LMActivity *)activity
{
    FilesActivity *job = [FilesActivity shared];
    if (activity == job->registration) {
        [self showStatus:job->summary];
        if (![LMReview activeIn:[self window]]) [job show:self];
    }
}

- (void)startBatch:(NSArray *)itemsToRun name:(NSString *)name history:(NSInteger)direction
{
    FilesActivity *job = [FilesActivity shared];
    if (![itemsToRun count] || job->registration) return;
    BOOL retry = itemsToRun == job->batch;
    if (!retry) {
        if (job->summary) [job->recent insertObject:job->summary atIndex:0];
        if ([job->recent count] > 20) [job->recent removeLastObject];
        [job->batch release]; job->batch = [itemsToRun copy];
        [job->origin release]; job->origin = [name copy];
        job->historyDirection = direction;
        if (!direction) [redoBatches removeAllObjects];
    }
    [job->pending release]; job->pending = [NSMutableArray new];
    for (FilesTransfer *item in job->batch) {
        if (retry && ![item canRetry]) continue;
        [item->reason release]; item->reason = nil;
        item->archiveCancelFlag = 0;
        item->subCompleted = 0ULL;
        item->subTotal = 0ULL;
        if (retry && item->protectedSource) item->protectedSource = isProtectedItemPath(item->source);
        g_cancellable_reset(item->cancel);
        [job->pending addObject:item];
    }
    if (![job->pending count]) return;
    [job->inverses release]; job->inverses = [NSMutableArray new];
    [job->created release]; job->created = [NSMutableArray new];
    job->stopping = NO;
    [self retain]; [job->owner release]; job->owner = self;
    job->registration = [LMActivity begin:name owner:self show:@selector(showActivity:) stop:@selector(cancelTransfer:)];
    [self performSelector:@selector(showTransferProgress:) withObject:job->registration afterDelay:LMTimeActivityDelay/1000.];
    [self runNextTransfer];
}

- (void)retryFailed:(id)sender
{
    FilesActivity *job = [FilesActivity shared];
    if (![job canRetry]) return;
    [self startBatch:job->batch name:job->origin history:job->historyDirection];
}

- (void)applyHistory:(BOOL)redo
{
    NSMutableArray *stack = redo ? redoBatches : undoBatches;
    if (![stack count] || [FilesActivity shared]->registration) return;
    NSArray *batch = [[[stack lastObject] retain] autorelease];
    [stack removeLastObject];
    [self startBatch:batch name:redo ? @"Redo" : @"Undo" history:redo ? 1 : -1];
}
- (void)undoFiles:(id)sender { [self applyHistory:NO]; }
- (void)redoFiles:(id)sender { [self applyHistory:YES]; }

- (void)transfer:(NSArray *)paths to:(NSString *)folder move:(BOOL)move origin:(NSString *)origin
{
    if ([FilesActivity shared]->registration) { [self showActivity:self]; return; }
    NSMutableArray *batch = [NSMutableArray array];
    BOOL drop = [origin isEqual:@"Drop"];
    for (NSString *source in paths) {
        if (![source isKindOfClass:[NSString class]] || ![source isAbsolutePath]) continue;
        NSString *arcFile = nil, *arcInner = nil;
        if (LMArchiveParseVirtualPath(source, &arcFile, &arcInner)) {
            if (![arcInner length] || !folder) continue;
            NSString *target = [folder stringByAppendingPathComponent:[arcInner lastPathComponent]];
            FilesTransfer *item = [FilesTransfer extractArchive:arcFile entry:arcInner to:target explicitTarget:YES];
            [batch addObject:item];
            continue;
        }
        NSString *parent = [source stringByDeletingLastPathComponent];
        NSString *dest = folder ?: parent;
        NSString *target = [dest stringByAppendingPathComponent:[source lastPathComponent]];
        if (!move && [target isEqual:source]) target = uniqueDestinationPath(dest,[source lastPathComponent]);
        FilesTransfer *item = [FilesTransfer from:source to:target operation:move ? FilesMove : FilesCopy];
        if (move) {
            [item->revision release];
            item->revision = [[(drop ? dragRevisions : clipboardRevisions) objectForKey:source] copy];
        }
        [batch addObject:item];
    }
    if (move && !drop) { [clipboardPaths removeAllObjects]; clipboardIsCut = NO; }
    [self startBatch:batch name:origin history:0];
}

- (void)trashSelected:(id)sender
{
    if ([self inRecents]) return;
    if (isTrashDirectory([self currentPath])) return;
    NSMutableArray *batch = [NSMutableArray array];
    for (FSNode *n in [self selectedNodes])
        [batch addObject:[FilesTransfer from:[n path] to:nil operation:FilesTrash]];
    [self startBatch:batch name:@"Trash" history:0];
}
- (void)restoreSelectedFromTrash:(id)sender
{
    if (!isTrashDirectory([self currentPath])) return;
    NSMutableArray *batch = [NSMutableArray array];
    for (FSNode *n in [self selectedNodes])
        [batch addObject:[FilesTransfer from:[n path] to:originalPath([n path]) operation:FilesRestore]];
    [self startBatch:batch name:@"Restore" history:0];
}
- (void)deleteReviewed:(LMReview *)sheet
{
    if ([sheet confirmed]) [self startBatch:reviewedDeletion name:@"Delete" history:0];
    [reviewedDeletion release]; reviewedDeletion = nil;
}
- (void)reviewDeletion:(NSArray *)nodes
{
    if (![nodes count] || reviewedDeletion || [FilesActivity shared]->registration) return;
    NSMutableArray *batch = [NSMutableArray array];
    for (FSNode *n in nodes) [batch addObject:[FilesTransfer from:[n path] to:nil operation:FilesDelete]];
    reviewedDeletion = [batch copy];
    NSString *title = [nodes count] == 1 ? [NSString stringWithFormat:@"Delete “%@” permanently?",[[nodes firstObject] name]]
        : [NSString stringWithFormat:@"Delete %lu items permanently?",(unsigned long)[nodes count]];
    NSString *message = [NSString stringWithFormat:@"Files and empty folders cannot be recovered. Nonempty folders will be left in place.\n\n%@",
        [[nodes valueForKey:@"path"] componentsJoinedByString:@"\n"]];
    [LMReview presentIn:[self window] header:[self reviewHeaderHeight] title:title explanation:message
        confirm:@"Delete Permanently" target:self action:@selector(deleteReviewed:)];
}
- (void)deleteSelectedPermanently:(id)sender { if (![self inRecents]) [self reviewDeletion:[self selectedNodes]]; }
- (void)emptyTrash:(id)sender
{
    if (isTrashDirectory([self currentPath])) [self reviewDeletion:[self sortedSubnodesOfPath:[self currentPath]]];
}
