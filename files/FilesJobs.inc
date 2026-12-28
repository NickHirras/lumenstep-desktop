// SPDX-License-Identifier: GPL-2.0-or-later
- (void)showActivity:(id)sender { [[FilesActivity shared] show:self]; }

// The shell and the dock return to the job: to its question while it waits
// for one in this window, otherwise to its progress.
- (void)returnToTransfer:(id)sender
{
    NSWindow *window = [self window];
    if (![FilesActivity shared]->awaitingChoice || ![LMReview activeIn:window]) { [self showActivity:sender]; return; }
    if ([window isMiniaturized]) [window deminiaturize:self];
    [NSApp activateIgnoringOtherApps:YES];
    [window makeKeyAndOrderFront:self];
}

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
    // Stopped while a drive is still being asked whether the names are free:
    // nothing has started, so nothing waits for its answer.
    if (job->looking) {
        [job->look cancel];
        [job->look release]; job->look = nil;
        job->looking = NO;
        [self runNextTransfer];
    }
}

- (void)transferWorker:(FilesTransfer *)item
{
    NSAutoreleasePool *pool = [NSAutoreleasePool new];
    NSString *failure = nil;
    @try { failure = [item run]; }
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
    FilesTransfer *only = [job->batch count] == 1 ? [job->batch firstObject] : nil;
    BOOL wrote = only && only->operation == FilesWriteImage && only->complete;
    BOOL formatted = only && only->operation == FilesFormatDrive && only->complete;
    [self showStatus:wrote ? [NSString stringWithFormat:@"“%@” is ready on “%@”",[only->source lastPathComponent],only->drive->title] :
        formatted ? [NSString stringWithFormat:@"“%@” is ready to use",only->volumeName] : job->summary];
    if (only && only->drive) [self checkDrives:nil];
    if (getenv("LUMEN_FILES_TEST")) NSLog(@"FilesActivity: %@",job->tally);
    if (failed) [job show:self];
}

// Give an item the answer to its name conflict. Keep Both holds only while
// the destination is as the review showed it.
- (void)apply:(FilesChoice)choice to:(FilesTransfer *)item
{
    FilesActivity *job = [FilesActivity shared];
    [job->pending removeObjectIdenticalTo:item];
    if (choice == FilesChoiceSkip) {
        item->skipped = YES;
        [item->reason release]; item->reason = [@"That name is already in use" copy];
    } else if (!item->reviewedStamp || !item->alternative) {
        [item->reason release]; item->reason = [@"That folder changed meanwhile. Try again to see what is there now." copy];
    } else {
        // The worker looks once more before it writes, where a drive that is
        // slow to say so holds nobody up. See -[FilesTransfer run].
        [item->reviewedTarget release]; item->reviewedTarget = item->target;
        item->target = [item->alternative copy];
        item->keepsBoth = YES;
        [job->pending insertObject:item atIndex:0];
    }
}

- (void)endDecision
{
    FilesActivity *job = [FilesActivity shared];
    job->awaitingChoice = NO;
    job->decision = FilesDecisionNone;
    job->decisionWindow = nil;
    [job->conflicts removeAllObjects];
    [job->answers removeAllObjects];
}

- (void)resolveCollision:(LMReview *)sheet
{
    FilesActivity *job = [FilesActivity shared];
    if (!job->awaitingChoice || job->owner != self || job->relocating) return;
    FilesChoice choice = [sheet choseSave] ? job->sheetSafe : [sheet confirmed] ? job->sheetVerb : FilesChoiceNone;
    BOOL canceled = !choice && ![sheet choseAlternative];
    if (job->decision == FilesDecisionRunning) {
        FilesTransfer *item = job->running;
        [self endDecision];
        if (!item) return;
        if (canceled) { item->skipped = YES; job->stopping = YES; }
        else {
            [self apply:choice to:item];
            if ([sheet optionChecked]) job->standingChoice = choice;
        }
        job->running = nil;
        [self runNextTransfer];
        return;
    }
    if (canceled) {
        [self endDecision];
        job->stopping = YES;
        [self runNextTransfer];
        return;
    }
    if (job->decision == FilesDecisionBatch) {
        if ([sheet choseAlternative]) {     // Review Each
            if ([self presentCollisionStep]) return;
        } else {
            for (FilesTransfer *item in [[job->conflicts copy] autorelease]) [self apply:choice to:item];
        }
    } else {
        if ([sheet choseAlternative]) [job->answers removeLastObject];     // Back
        else [job->answers addObject:[NSNumber numberWithInt:choice]];
        if ([job->answers count] < [job->conflicts count] && [self presentCollisionStep]) return;
        // Nothing changes until the last question has its answer.
        for (NSUInteger i = [job->answers count]; i-- > 0;)
            [self apply:[[job->answers objectAtIndex:i] intValue] to:[job->conflicts objectAtIndex:i]];
    }
    [self endDecision];
    [self runNextTransfer];
}

// Ask where the user is: in this window, or in File Activity when that is the
// window in front. One sheet, and the next step of a review stays put.
- (LMReview *)presentCollision:(NSString *)title message:(NSString *)message
    keepBothFirst:(BOOL)keepBoth labels:(NSArray *)labels kind:(FilesDecision)kind
{
    FilesActivity *job = [FilesActivity shared];
    NSWindow *own = [self window], *window = job->decisionWindow;
    BOOL usable = [own isVisible] || [own isMiniaturized];
    if (!window) window = [job->panel isVisible] && ([job->panel isKeyWindow] || !usable) ? job->panel : own;
    if (window == own && !usable) return nil;
    // The answer that loses least is the filled default. Neither replaces a file.
    LMReview *sheet = [LMReview presentIn:window header:window == own ? [self reviewHeaderHeight] : 0
        title:title explanation:message confirm:[labels objectAtIndex:keepBoth ? 1 : 0]
        target:self action:@selector(resolveCollision:)];
    if (!sheet) return nil;
    job->awaitingChoice = YES;
    job->decision = kind;
    job->decisionWindow = window;
    job->sheetSafe = keepBoth ? FilesChoiceKeepBoth : FilesChoiceSkip;
    job->sheetVerb = keepBoth ? FilesChoiceSkip : FilesChoiceKeepBoth;
    [sheet offerSafeDefault:[labels objectAtIndex:keepBoth ? 0 : 1]];
    [sheet setConstructive:YES];
    if (window == own && [NSApp isActive]) {
        if ([own isMiniaturized]) [own deminiaturize:self];
        [own makeKeyAndOrderFront:self];
    }
    [[window contentView] setNeedsDisplay:YES];
    if (getenv("LUMEN_FILES_TEST")) NSLog(@"FilesConflict: %@",kind == FilesDecisionBatch ? title : @"That name is already in use");
    return sheet;
}

- (BOOL)presentDecision
{
    FilesActivity *job = [FilesActivity shared];
    if (job->decision == FilesDecisionBatch) return [self presentCollisionBatch];
    if (job->decision == FilesDecisionStep) return [self presentCollisionStep];
    return job->running && [self presentCollisionFor:job->running kind:FilesDecisionRunning];
}

// Take the open question to another window without answering it.
- (void)moveDecisionTo:(NSWindow *)window
{
    FilesActivity *job = [FilesActivity shared];
    NSWindow *from = job->decisionWindow;
    if (!job->awaitingChoice || job->owner != self || !window || from == window || ![window isVisible]) return;
    job->relocating = YES;
    [LMReview cancelActiveIn:from];
    job->relocating = NO;
    job->decisionWindow = window;
    if ([self presentDecision]) return;
    job->decisionWindow = from;
    if ([self presentDecision]) return;
    // No window can ask any more. Stop rather than guess.
    [self endDecision];
    job->stopping = YES;
    if (job->running) { job->running->skipped = YES; job->running = nil; }
    [self runNextTransfer];
}

// One conflict: the item the worker stopped at, the only one found before
// the job started, or the next of several reviewed one at a time. What it
// says of the two was read when the conflict was found, off the main thread.
- (BOOL)presentCollisionFor:(FilesTransfer *)item kind:(FilesDecision)kind
{
    FilesActivity *job = [FilesActivity shared];
    BOOL same = item->same;
    BOOL before = kind == FilesDecisionStep;
    NSUInteger step = [job->answers count], steps = [job->conflicts count];
    NSMutableString *message = [NSMutableString string];
    if (before && steps > 1) [message appendFormat:@"Item %lu of %lu\n\n",(unsigned long)step + 1,(unsigned long)steps];
    NSString *mine = [item->newer length] ? [NSString stringWithFormat:@"You are adding the %@ one",item->newer] : @"You are adding";
    [message appendFormat:@"%@\n%@\n\nAlready there\n%@\n\n",mine,item->incoming,item->inTheWay];
    NSString *other = [item->alternative lastPathComponent];
    if (same) [message appendFormat:@"Both have the same size and date. Skip leaves the one already there as it is. Keep Both adds yours as “%@”.",other];
    else [message appendFormat:@"Keep Both adds yours as “%@”. Skip leaves it out. Nothing is replaced.",other];
    [message appendString:before ? @" Cancel leaves everything as it is." : @" Cancel stops the remaining items."];
    LMReview *sheet = [self presentCollision:[NSString stringWithFormat:@"“%@” is already in “%@”",
        [item->target lastPathComponent],LMWaitNameOf([item->target stringByDeletingLastPathComponent])] message:message keepBothFirst:!same
        labels:[NSArray arrayWithObjects:@"Keep Both",@"Skip",nil] kind:kind];
    if (!sheet) return NO;
    if (before && step) [sheet offerAlternative:@"Back"];
    if (!before) [sheet offerOption:@"Do the same for other name conflicts in this job"];
    [job update];
    return YES;
}

- (BOOL)presentCollisionStep
{
    FilesActivity *job = [FilesActivity shared];
    job->decision = FilesDecisionStep;
    return [self presentCollisionFor:[job->conflicts objectAtIndex:[job->answers count]] kind:FilesDecisionStep];
}

// Which names are already in use, and what a review would say of each: read
// on a reader thread before anything is copied, so a drive that answers late
// leaves the window free and the job in the path bar, where Stop is.
static id filesCollisionsWork(NSString *path, id context, LMDiskAsk *ask)
{
    (void)path;
    NSMutableArray *found = [NSMutableArray array];
    for (FilesTransfer *item in context) {
        if ([ask isCancelled]) return nil;
        [found addObject:[item collisionFacts] ?: (id)[NSNull null]];
    }
    return found;
}

- (void)collisionsLooked:(LMDiskAsk *)ask
{
    FilesActivity *job = [FilesActivity shared];
    if (job->owner != self || !job->looking || (job->look && job->look != ask)) return;
    [job->look release]; job->look = nil;
    job->looking = NO;
    NSArray *asked = ask->context, *found = [ask answer];
    for (NSUInteger i = 0; i < [asked count] && i < [found count]; i++) {
        id facts = [found objectAtIndex:i];
        [(FilesTransfer *)[asked objectAtIndex:i] takeCollisionFacts:facts == [NSNull null] ? nil : facts];
    }
    if (job->stopping || ![self reviewExpectedCollisions]) [self runNextTransfer];
}

// Ask once about every name found in use before anything is copied.
- (BOOL)reviewExpectedCollisions
{
    FilesActivity *job = [FilesActivity shared];
    [self endDecision];
    job->standingChoice = FilesChoiceNone;
    for (FilesTransfer *item in job->pending)
        if (item->expected) [job->conflicts addObject:item];
    if (![job->conflicts count]) return NO;
    if ([job->conflicts count] == 1 ? [self presentCollisionStep] : [self presentCollisionBatch]) return YES;
    [self endDecision];
    return NO;
}

- (BOOL)presentCollisionBatch
{
    FilesActivity *job = [FilesActivity shared];
    NSUInteger count = [job->conflicts count], total = [job->pending count];
    NSUInteger same = 0, shown = 0;
    NSString *folder = nil;
    BOOL oneFolder = YES;
    NSMutableString *names = [NSMutableString string];
    for (FilesTransfer *item in job->conflicts) {
        BOOL match = item->same;
        if (match) same++;
        NSString *parent = [item->target stringByDeletingLastPathComponent];
        if (folder && ![folder isEqual:parent]) oneFolder = NO;
        folder = parent;
        if (shown++ < 6) [names appendFormat:@"%@%@\n",[item->target lastPathComponent],match ? @"   ·   same size and date" : @""];
    }
    if (count > 6) [names appendFormat:@"and %lu more\n",(unsigned long)count - 6];
    BOOL allSame = same == count;
    NSString *title = count == total ? [NSString stringWithFormat:@"%lu names are already in use",(unsigned long)count]
        : [NSString stringWithFormat:@"%lu of %lu names are already in use",(unsigned long)count,(unsigned long)total];
    NSMutableString *message = [NSMutableString string];
    if (oneFolder) [message appendFormat:@"Already in “%@”\n",[self favoriteName:folder]];
    else [message appendString:@"Already in their destinations\n"];
    [message appendFormat:@"%@\n",names];
    if (allSame) [message appendString:@"Each has the same size and date as the item already here. "];
    [message appendString:@"Keep Both adds each one under a new name. "];
    if (count == total) [message appendString:@"Skip These leaves them all out. "];
    else [message appendFormat:@"Skip These leaves them out and continues with the other %lu. ",(unsigned long)(total - count)];
    [message appendString:@"Review Each asks about them one at a time. Nothing is replaced."];
    LMReview *sheet = [self presentCollision:title message:message keepBothFirst:!allSame
        labels:[NSArray arrayWithObjects:@"Keep Both",@"Skip These",nil] kind:FilesDecisionBatch];
    if (!sheet) return NO;
    [sheet offerAlternative:@"Review Each"];
    [job update];
    return YES;
}

- (void)transferFinished:(NSString *)failure
{
    FilesActivity *job = [FilesActivity shared];
    FilesTransfer *item = job->running;
    if (item->collision && !job->stopping) {
        // An earlier answer can cover every later conflict of the job.
        if (job->standingChoice) {
            [self apply:job->standingChoice to:item];
            job->running = nil;
            [self runNextTransfer];
            return;
        }
        if ([self presentCollisionFor:item kind:FilesDecisionRunning]) return;
    }
    if (item->stale) {
        // Keep Both no longer held. The item is as it was before the review.
        item->stale = NO;
        [item->target release]; item->target = item->reviewedTarget; item->reviewedTarget = nil;
    }
    if ([failure length]) {
        item->reason = [failure copy];
        // A drive that was being written is left half done. That is no skip.
        BOOL halfWritten = filesErasesDrive(item->operation) && item->diskStage != FilesDiskPreparing;
        item->skipped = job->stopping && !item->committed && !halfWritten;
    } else {
        item->complete = YES;
        if (item->undo) [job->inverses addObject:item->undo];
        if (item->target) [job->created addObject:item->target];
        if (item->operation == FilesMove || item->operation == FilesTrash ||
            item->operation == FilesRestore || item->operation == FilesDelete) {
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
    // Progress stays in this window's path bar. Activity opens on request.
    if (activity == job->registration) [self showStatus:job->summary];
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
    NSMutableArray *leaving = [NSMutableArray array];
    for (FilesTransfer *item in job->batch) {
        if (retry && ![item canRetry]) continue;
        if (item->operation == FilesTrash || item->operation == FilesDelete || item->operation == FilesMove ||
            item->operation == FilesRestore) [leaving addObject:item->source];
        [item->reason release]; item->reason = nil;
        [item->undo release]; item->undo = nil;
        item->expected = NO;
        item->archiveCancelFlag = 0;
        item->subCompleted = 0ULL;
        item->subTotal = 0ULL;
        if (retry && item->protectedSource) item->protectedSource = isProtectedItemPath(item->source);
        g_cancellable_reset(item->cancel);
        [job->pending addObject:item];
    }
    if (![job->pending count]) return;
    [collection expectRemoval:leaving];
    [job->inverses release]; job->inverses = [NSMutableArray new];
    [job->created release]; job->created = [NSMutableArray new];
    job->stopping = NO;
    [self retain]; [job->owner release]; job->owner = self;
    job->registration = [LMActivity begin:name owner:self show:@selector(returnToTransfer:) stop:@selector(cancelTransfer:)];
    [self performSelector:@selector(showTransferProgress:) withObject:job->registration afterDelay:LMTimeActivityDelay/1000.];
    FilesTransfer *first = [job->pending objectAtIndex:0];
    job->looking = YES;
    LMDiskAsk *ask = [[LMDisk shared] carryOut:filesCollisionsWork path:first->target ?: first->source
        context:[[job->pending copy] autorelease] target:self then:@selector(collisionsLooked:)];
    // Still out: the disk is late, and the answer finds its job by this.
    if (job->looking) { [job->look release]; job->look = [ask retain]; [job update]; }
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

// Copy, move and drop. What the plan needs from the disk (each source as it
// is now, the folder it goes to, a free name) is read on a reader thread, so
// a slow drive never holds the window while a paste is prepared.
static id filesPlanWork(NSString *folder, id context, LMDiskAsk *ask)
{
    (void)ask;
    BOOL move = [[context objectForKey:@"move"] boolValue];
    NSMutableArray *found = [NSMutableArray array];
    for (NSString *source in [context objectForKey:@"paths"]) {
        if (LMArchiveIsVirtualPath(source)) { [found addObject:[NSDictionary dictionaryWithObject:source forKey:@"source"]]; continue; }
        NSString *parent = [source stringByDeletingLastPathComponent];
        NSString *dest = [folder length] ? folder : parent;
        NSString *target = [dest stringByAppendingPathComponent:[source lastPathComponent]];
        if (!move && [target isEqual:source]) target = uniqueDestinationPath(dest,[source lastPathComponent]);
        [found addObject:[NSDictionary dictionaryWithObjectsAndKeys:source,@"source",target,@"target",
            [NSNumber numberWithBool:![target isEqual:source] && fileStamp(target,YES) != nil],@"collides",
            fileStamp(dest,YES) ?: (id)[NSNull null],@"destinationID",
            // Last, so a missing source ends the list of keys and values.
            fileStamp(source,NO),@"revision",nil]];
    }
    return found;
}

- (void)transfer:(NSArray *)paths to:(NSString *)folder move:(BOOL)move origin:(NSString *)origin
{
    if ([FilesActivity shared]->registration) { [self showActivity:self]; return; }
    BOOL drop = [origin isEqual:@"Drop"];
    NSMutableArray *sources = [NSMutableArray array];
    for (NSString *source in paths)
        if ([source isKindOfClass:[NSString class]] && [source isAbsolutePath]) [sources addObject:source];
    NSDictionary *plan = [NSDictionary dictionaryWithObjectsAndKeys:sources,@"paths",
        [NSNumber numberWithBool:move],@"move",origin,@"origin",
        [[(drop ? dragRevisions : clipboardRevisions) copy] autorelease] ?: [NSDictionary dictionary],@"revisions",nil];
    if (move && !drop) { [clipboardPaths removeAllObjects]; clipboardIsCut = NO; }
    planning++;
    [[LMDisk shared] carryOut:filesPlanWork path:folder ?: @"" context:plan target:self then:@selector(transferPlanned:)];
    // Still out: the disk is late. Say that the paste was heard.
    if (planning) [self showStatus:@"Preparing…"];
}

- (void)transferPlanned:(LMDiskAsk *)ask
{
    if (planning) planning--;
    NSDictionary *plan = ask->context;
    NSString *folder = [[ask path] length] ? [ask path] : nil;
    BOOL move = [[plan objectForKey:@"move"] boolValue];
    if ([FilesActivity shared]->registration) { [self showActivity:self]; return; }
    NSMutableArray *batch = [NSMutableArray array];
    for (NSDictionary *found in [ask answer]) {
        NSString *source = [found objectForKey:@"source"], *target = [found objectForKey:@"target"];
        NSString *arcFile = nil, *arcInner = nil;
        if (LMArchiveParseVirtualPath(source, &arcFile, &arcInner)) {
            if (![arcInner length] || !folder) continue;
            [batch addObject:[FilesTransfer extractArchive:arcFile entry:arcInner
                to:[folder stringByAppendingPathComponent:[arcInner lastPathComponent]] explicitTarget:YES]];
            continue;
        }
        id destinationID = [found objectForKey:@"destinationID"];
        FilesTransfer *item = [FilesTransfer from:source to:target operation:move ? FilesMove : FilesCopy
            revision:[found objectForKey:@"revision"] destinationID:destinationID == [NSNull null] ? nil : destinationID];
        item->collides = [[found objectForKey:@"collides"] boolValue];
        NSDictionary *cut = [plan objectForKey:@"revisions"];
        if (move && [cut objectForKey:FilesStampsArrived]) {
            [item->revision release];
            item->revision = [[cut objectForKey:source] copy];
        }
        [batch addObject:item];
    }
    if ([statusMessage isEqual:@"Preparing…"]) [self showStatus:nil];
    [self startBatch:batch name:[plan objectForKey:@"origin"] history:0];
}

- (void)trashSelected:(id)sender
{
    if ([self inRecents]) return;
    if (isTrashDirectory([self currentPath])) return;
    [self trashPaths:[[self selectedNodes] valueForKey:@"path"]];
}

// Each item is trashed as it is now. What it is now is read on a reader
// thread, so a slow drive never holds the window over Delete.
- (void)trashPaths:(NSArray *)paths
{
    if (![paths count]) return;
    planning++;
    [[LMDisk shared] carryOut:filesStampsWork path:[paths objectAtIndex:0]
        context:[NSArray arrayWithObject:paths] target:self then:@selector(trashStamped:)];
    if (planning) [self showStatus:@"Preparing…"];
}

- (void)trashStamped:(LMDiskAsk *)ask
{
    if (planning) planning--;
    NSMutableArray *batch = [NSMutableArray array];
    for (NSString *path in [ask->context objectAtIndex:0])
        [batch addObject:[FilesTransfer from:path to:nil operation:FilesTrash
            revision:[[ask answer] objectForKey:path] destinationID:nil]];
    if ([statusMessage isEqual:@"Preparing…"]) [self showStatus:nil];
    [self startBatch:batch name:@"Trash" history:0];
}
// Restore, Delete Permanently, Compress, Extract and an image of a drive are
// made of what the disk says now: where a trashed item came from, whether it
// is a virtual machine, how each source stands, a name that is free. All of
// it is read on a reader thread, and the window says Preparing… meanwhile
// when the drive is late.
static id filesMakeWork(NSString *path, id context, LMDiskAsk *ask)
{
    (void)path;
    NSString *make = [context objectForKey:@"make"], *folder = [context objectForKey:@"folder"];
    NSString *name = [context objectForKey:@"name"];
    NSArray *paths = [context objectForKey:@"paths"];
    NSMutableArray *batch = [NSMutableArray array];
    if ([make isEqual:@"restore"] || [make isEqual:@"delete"]) {
        BOOL restore = [make isEqual:@"restore"];
        for (NSString *entry in paths) {
            if ([ask isCancelled]) return nil;
            [batch addObject:[FilesTransfer from:entry to:restore ? originalPath(entry) : nil
                operation:restore ? FilesRestore : FilesDelete]];
        }
    } else if ([make isEqual:@"compress"]) {
        NSString *archive = [[context objectForKey:@"free"] boolValue] ? uniqueDestinationPath(folder,name)
            : [folder stringByAppendingPathComponent:name];
        [batch addObject:[FilesTransfer compressSources:paths toArchive:archive
            format:(LMArchiveFormat)[[context objectForKey:@"format"] intValue]]];
    } else if ([make isEqual:@"extract"]) {
        if ([[context objectForKey:@"newFolder"] boolValue] && mkdir([folder fileSystemRepresentation],0777) && errno != EEXIST) {
            { int code = errno; [ask fail:code reason:filesTrouble(code, NO, [folder lastPathComponent], LMWaitNameOf([folder stringByDeletingLastPathComponent]))]; }
            return nil;
        }
        NSString *archive = [context objectForKey:@"archive"];
        // One archive on its own says at once when it is damaged or locked.
        if (!archive && [[context objectForKey:@"check"] boolValue]) {
            NSString *why = nil;
            if (!LMFSArchive([paths firstObject],&why,NULL)) {
                [ask fail:EIO reason:why ?: @"This archive is damaged or cannot be read."];
                return nil;
            }
        }
        for (NSString *each in paths) {
            if ([ask isCancelled]) return nil;
            if (!archive) [batch addObject:[FilesTransfer extractArchive:each entry:nil to:folder explicitTarget:NO]];
            else if ([[each lastPathComponent] length])
                [batch addObject:[FilesTransfer extractArchive:archive entry:each
                    to:[folder stringByAppendingPathComponent:[each lastPathComponent]] explicitTarget:YES]];
        }
    } else if ([make isEqual:@"image"]) {
        [batch addObject:[FilesTransfer imageOfDrive:[context objectForKey:@"drive"] to:[folder stringByAppendingPathComponent:name]]];
    }
    return batch;
}

// `what` names the job ("make", "title") and what it is made of. `path` is
// the place whose answer everything waits for.
- (void)make:(NSDictionary *)what at:(NSString *)path
{
    planning++;
    [[LMDisk shared] carryOut:filesMakeWork path:path ?: @"" context:what target:self then:@selector(batchMade:)];
    if (planning) [self showStatus:@"Preparing…"];
}

- (void)batchMade:(LMDiskAsk *)ask
{
    if (planning) planning--;
    if ([statusMessage isEqual:@"Preparing…"]) [self showStatus:nil];
    NSDictionary *what = ask->context;
    NSArray *batch = [ask answer];
    if (![batch count]) {
        if ([[ask failure] length]) [self showStatus:[ask failure]];
        return;
    }
    if ([FilesActivity shared]->registration) { [self showActivity:self]; return; }
    if ([[what objectForKey:@"make"] isEqual:@"delete"]) {
        [self reviewDeletionOf:batch named:[what objectForKey:@"names"]];
        return;
    }
    if ([[what objectForKey:@"reveal"] boolValue])
        for (FilesTransfer *item in batch) item->navigateToExtractedOnSuccess = YES;
    if (getenv("LUMEN_FILES_TEST") && [what objectForKey:@"log"])
        NSLog(@"FilesArchive: %@%@",[what objectForKey:@"log"],[[what objectForKey:@"make"] isEqual:@"compress"] ?
            [@" target=" stringByAppendingString:((FilesTransfer *)[batch objectAtIndex:0])->target] : @"");
    [self startBatch:batch name:[what objectForKey:@"title"] history:0];
}

- (void)restoreSelectedFromTrash:(id)sender
{
    if (!isTrashDirectory([self currentPath])) return;
    NSArray *paths = [[self selectedNodes] valueForKey:@"path"];
    if (![paths count]) return;
    [self make:[NSDictionary dictionaryWithObjectsAndKeys:@"restore",@"make",@"Restore",@"title",paths,@"paths",nil]
        at:[paths objectAtIndex:0]];
}
- (void)deleteReviewed:(LMReview *)sheet
{
    if ([sheet confirmed]) [self startBatch:reviewedDeletion name:@"Delete" history:0];
    [reviewedDeletion release]; reviewedDeletion = nil;
}
// What is about to be lost is read first: a trashed virtual machine takes its
// disks with it, and the review has to say so.
- (void)reviewDeletion:(NSArray *)nodes
{
    if (![nodes count] || reviewedDeletion || planning || [FilesActivity shared]->registration) return;
    NSArray *paths = [nodes valueForKey:@"path"];
    [self make:[NSDictionary dictionaryWithObjectsAndKeys:@"delete",@"make",paths,@"paths",
        [nodes valueForKey:@"name"],@"names",nil] at:[paths objectAtIndex:0]];
}
- (void)reviewDeletionOf:(NSArray *)batch named:(NSArray *)names
{
    if (reviewedDeletion || LMWindowHasActiveSheet([self window])) return;
    NSUInteger machines = 0, hidden = 0, holding = 0, count = [batch count];
    unsigned long long inside = 0;
    for (FilesTransfer *item in batch) {
        if (item->machineFiles) machines++;
        inside += item->heldItems;
        if (item->heldItems) holding++;
        if (!showHidden && [[item->source lastPathComponent] hasPrefix:@"."]) hidden++;
    }
    NSString *title = count == 1 ? [NSString stringWithFormat:@"Delete “%@” permanently?",[names objectAtIndex:0]]
        : [NSString stringWithFormat:@"Delete %lu items permanently?",(unsigned long)count];
    NSMutableString *message = [NSMutableString string];
    if (machines == 1) [message appendString:@"This deletes the virtual machine, everything on its disk and all its restore points."];
    else if (machines) [message appendFormat:@"This deletes %lu virtual machines, everything on their disks and all their restore points.",(unsigned long)machines];
    // What is in the folders goes too, so it is counted here.
    if (inside) [message appendFormat:@"%@%@ %llu %@ inside.",machines ? @" " : @"",
        count == 1 ? @"This folder has" : holding == 1 ? @"One folder has" : @"The folders have",inside,inside == 1 ? @"item" : @"items"];
    if (hidden) [message appendFormat:@"%@%@",[message length] ? @" " : @"",
        count == 1 ? @"This is a hidden item." : hidden == count ? @"All of them are hidden." : hidden == 1 ? @"One of them is hidden."
            : [NSString stringWithFormat:@"%lu of them are hidden.",(unsigned long)hidden]];
    [message appendFormat:@"%@You can’t undo this.",[message length] ? @" " : @""];
    if (machines) [message appendString:machines == 1 ? @" Your original image will stay where it is."
        : @" Your original images will stay where they are."];
    if (count > 1) {
        NSUInteger shown = MIN((NSUInteger)8,count);
        [message appendFormat:@"\n\n%@",[[names subarrayWithRange:NSMakeRange(0,shown)] componentsJoinedByString:@"\n"]];
        if (count > shown) [message appendFormat:@"\nand %lu more",(unsigned long)(count - shown)];
    }
    if (![LMReview presentIn:[self window] header:[self reviewHeaderHeight] title:title explanation:message
        confirm:@"Delete Permanently" target:self action:@selector(deleteReviewed:)]) return;
    reviewedDeletion = [batch copy];
    if (getenv("LUMEN_FILES_TEST")) NSLog(@"FilesReview: %@",title);
}
- (void)deleteSelectedPermanently:(id)sender { if (![self inRecents]) [self reviewDeletion:[self selectedNodes]]; }
- (void)emptyTrash:(id)sender
{
    if (isTrashDirectory([self currentPath])) [self reviewDeletion:[self everythingInTrash:[self currentPath]]];
}
- (BOOL)trashHoldsAnything:(NSString *)trash { return [[LMFSNode nodesInFolder:resolveBrowsePath(trash)] count] > 0; }
// The items that are shown, then the hidden ones and the links.
- (NSArray *)everythingInTrash:(NSString *)trash
{
    NSMutableArray *all = [NSMutableArray arrayWithArray:[self sortedSubnodesOfPath:trash]];
    NSSet *shown = [NSSet setWithArray:[all valueForKey:@"path"]];
    for (FSNode *node in [LMFSNode nodesInFolder:resolveBrowsePath(trash)])
        if (![shown containsObject:[node path]]) [all addObject:node];
    return all;
}

- (void)showUnreadable:(id)sender
{
    NSString *folder = resolveBrowsePath([self currentPath]);
    NSArray *names = [LMFSNode unreadableInFolder:folder];
    NSUInteger count = [names count];
    if (!count || [self inRecents] || LMWindowHasActiveSheet([self window])) return;
    NSString *title = count == 1 ? @"Show 1 item with an unreadable name?"
        : [NSString stringWithFormat:@"Show %lu items with unreadable names?", (unsigned long)count];
    NSString *what = [NSString stringWithFormat:count == 1
        ? @"Another system wrote its name in a way that apps here can’t read. Files will rename it to “%@”. What is in it stays the same."
        : @"Another system wrote their names in a way that apps here can’t read. Files will rename them, one of them to “%@”. What is in them stays the same.",
        [names objectAtIndex:0]];
    [unreadableFolder release];
    unreadableFolder = [folder copy];
    [[LMReview presentIn:[self window] header:[self reviewHeaderHeight] title:title explanation:what
        confirm:count == 1 ? @"Rename and Show" : @"Rename and Show All" target:self action:@selector(unreadableReviewed:)]
        setConstructive:YES];
}
- (void)unreadableReviewed:(LMReview *)sheet
{
    if ([sheet confirmed] && unreadableFolder)
        [[LMDisk shared] carryOut:filesReadableWork path:unreadableFolder context:nil target:self then:@selector(unreadableRenamed:)];
    [unreadableFolder release];
    unreadableFolder = nil;
}
- (void)unreadableRenamed:(LMDiskAsk *)ask
{
    NSArray *renamed = [[ask answer] objectAtIndex:0];
    int refused = [ask failureCode] ?: [[[ask answer] objectAtIndex:1] intValue];
    [[LMDisk shared] outdate:[ask path]];
    [[NSNotificationCenter defaultCenter] postNotificationName:@"FilesMutationFinished" object:self];
    if ([renamed count] && resolveBrowsePath([self currentPath]) && [resolveBrowsePath([self currentPath]) isEqual:[ask path]])
        [self revealWhenListed:[[ask path] stringByAppendingPathComponent:[renamed objectAtIndex:0]]];
    [self showStatus:refused ? filesTrouble(refused, NO, nil, LMWaitNameOf([ask path]))
        : [renamed count] == 1 ? [NSString stringWithFormat:@"Renamed to “%@”", [renamed objectAtIndex:0]]
        : [NSString stringWithFormat:@"%lu items renamed", (unsigned long)[renamed count]]];
    if (getenv("LUMEN_FILES_TEST")) NSLog(@"FilesReadable: %@", [renamed componentsJoinedByString:@", "]);
}
