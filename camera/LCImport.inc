// SPDX-License-Identifier: GPL-2.0-or-later
// The worker owns the import index until completion. View state and
// annotations stay on the main thread, including after closing Camera.
- (BOOL)sameDestination {
    return [batchDestination isEqual:[importEngine destinationDirectory]] &&
        batchOrganize==[importEngine organizeByDate] && batchSkip==[importEngine skipDuplicates];
}
- (void)updateReport {
    if (!activityWindow) return;
    LMPalette p = LMPaletteCurrent();
    [report setTextColor:LMRawColor(p.ink)];
    [report setBackgroundColor:LMRawColor(p.canvas)];
    NSString *summary = worker ? [status stringValue] : [result summaryMessage] ?: @"No imports yet";
    NSString *details = result && !worker ? [result->details componentsJoinedByString:@"\n\n"] : @"";
    if (!worker && result && (result->failedCount || result->canceledCount) && ![self sameDestination])
        details = [NSString stringWithFormat:@"Restore the original destination and import options to retry.\n\n%@", details];
    [report setString:[NSString stringWithFormat:@"%@\n%@\n\n%@",summary,batchDestination ?: @"",details]];
    LMBarButton *action = (id)[[activityWindow contentView] viewWithTag:101];
    NSString *name = worker ? @"Cancel" : result && [result->failedItems count] ? @"Retry Failed" : @"Resume Canceled";
    [action configure:name label:name selected:NO palette:p];
    [action setEnabled:worker ? [activity canStop] : result && (result->failedCount || result->canceledCount) &&
        [self sameDestination]];
    [action setHidden:!worker && (!result || !(result->failedCount || result->canceledCount))];
}
- (void)reopen:(id)sender { [window makeKeyAndOrderFront:nil]; }
- (void)showActivity:(id)sender {
    if (!activityWindow) {
        activityWindow = [[LMUtilityWindow alloc] initWithContentRect:NSMakeRect(0,0,520,400)
            styleMask:NSTitledWindowMask|NSClosableWindowMask backing:NSBackingStoreBuffered defer:NO];
        [activityWindow setDelegate:self];
        [activityWindow setTitle:@"Camera Activity"]; [activityWindow setReleasedWhenClosed:NO];
        LCPanel *panel = [[[LCPanel alloc] initWithFrame:NSMakeRect(0,0,520,400)] autorelease];
        [activityWindow setContentView:panel];
        [LMHeaderClass() attachTo:panel title:@"Camera Activity"];
        report = [[[NSTextView alloc] initWithFrame:NSMakeRect(0,0,456,280)] autorelease];
        [report setEditable:NO]; [report setVerticallyResizable:YES]; [report setFont:LMFont(14,NO)];
        NSScrollView *scroll = pane(panel,report);
        [scroll setFrame:NSMakeRect(16,56,488,280)]; [scroll setHasVerticalScroller:YES];
        for (int i=0;i<2;i++) {
            LMBarButton *button = [[[LMBarButton alloc] initWithFrame:NSMakeRect(i ? 324 : 16,352,180,32)] autorelease];
            [button setTarget:self]; [button setTag:100+i];
            [button configure:@"Show Camera" label:@"Show Camera" selected:NO palette:LMPaletteCurrent()];
            [button setAction:i ? @selector(recover:) : @selector(reopen:)];
            [panel addSubview:button];
        }
        [activityWindow center];
    }
    [self updateReport];
    [activityWindow makeKeyAndOrderFront:nil];
    NSView *control = [[activityWindow contentView] viewWithTag:101];
    [activityWindow makeFirstResponder:[control isHidden] ? [[activityWindow contentView] viewWithTag:100] : control];
}
- (void)jobAction:(id)sender {
    if (worker) [activity stop:self]; else [self showActivity:self];
}
- (BOOL)windowShouldClose:(id)sender {
    // Keep one control path while the job is active. Closing Activity
    // after Camera returns to the source without canceling the transfer.
    if (sender==activityWindow && worker && ![window isVisible] && !quitting) [self reopen:nil];
    return YES;
}
- (void)windowWillClose:(NSNotification *)note {
    if ([note object]!=window) return;
    [self leaveWebcam];
    if (viewMode==LCModeWebcam) [self setViewMode:LCModeGrid];
    if (worker && !quitting) [self showActivity:nil];
}
- (BOOL)prepareQuit {
    if (!worker) return YES;
    quitting=YES; [activity stop:self];
    return NO;
}
- (void)cancelImport:(id)sender {
    [worker cancel]; [progress setWorking:NO];
    [self setBanner:@"Canceling import…" isError:NO];
    [self updateReport]; [self layoutViews];
}
- (void)importProgress:(NSNumber *)value {
    if (!worker || [worker isCancelled]) return;
    completed=[value unsignedIntegerValue];
    [progress setCompleted:completed total:[batch count] label:@"Import photos"];
    [status setOperation:@"Importing" completed:completed total:[batch count]];
    [self updateReport];
}
- (void)revealProgress:(NSThread *)thread {
    if (worker==thread) [progress setActive:YES];
}
- (void)finished:(LCImportResult *)outcome {
    [worker release]; worker=nil;
    [progress setActive:NO];
    newCopies += outcome->importedCount;
    if (recovering) [outcome retainCompletedFrom:result];
    recovering=NO;
    [result release]; result=[outcome retain];
    for (LCPhotoItem *it in batch) {
        NSString *path = [result->pathsByID objectForKey:[it itemId]];
        if (path) { [it setImported:YES]; [it setImportedPath:path]; }
    }
    [batch release]; batch=nil;
    [self setBanner:[result summaryMessage] isError:[result failedCount]>0];
    if (filterMode==LCFilterNewOnly) viewMode=LCModeGrid;
    for (LCPhotoSource *source in folderSources)
        [importEngine annotateItemsWithImportStatus:[source items]];
    [self publish]; [self updateReport];
    [activity finish]; activity=nil;
    if (quitting) [NSApp terminate:self];
    else if (result->failedCount || result->canceledCount) [self showActivity:nil];
}
- (void)runBatch:(NSArray *)items {
    NSAutoreleasePool *pool = [NSAutoreleasePool new];
    LCImportResult *outcome = [importEngine importItems:items progressTarget:self];
    [self performSelectorOnMainThread:@selector(finished:) withObject:outcome waitUntilDone:NO];
    [pool drain];
}
- (void)startBatch:(NSArray *)items {
    if (worker || ![items count]) return;
    batch=[items copy];
    batchOrganize=[importEngine organizeByDate];
    batchSkip=[importEngine skipDuplicates];
    [batchDestination release]; batchDestination=[[importEngine destinationDirectory] copy];
    worker=[[NSThread alloc] initWithTarget:self selector:@selector(runBatch:) object:batch];
    activity=[LMActivity begin:@"Import photos" owner:self show:@selector(showActivity:) stop:@selector(cancelImport:)];
    [progress setWorking:YES]; [self importProgress:nil]; [self layoutViews];
    [self performSelector:@selector(revealProgress:) withObject:worker afterDelay:.3];
    [worker start];
}
- (void)recover:(id)sender {
    if (worker) { [activity stop:self]; return; }
    if (!result || ![self sameDestination] || !(result->failedCount || result->canceledCount)) return;
    recovering=YES;
    [self startBatch:result->failedCount ? result->failedItems : result->canceledItems];
}
- (BOOL)canImport { return !worker && viewMode!=LCModeWebcam && activeSource!=importedSource; }
- (void)importSelected:(id)sender {
    if ([self canImport]) [self startBatch:[visible objectsAtIndexes:[selection indexes]]];
}
- (void)importAllNew:(id)sender {
    if (![self canImport]) return;
    NSMutableArray *items = [NSMutableArray array];
    for (LCPhotoItem *it in [activeSource items]) if (![it isImported]) [items addObject:it];
    [self startBatch:items];
}
- (void)importFocusedPhoto:(id)sender {
    if ([self canImport] && [self focusedItem]) [self startBatch:[NSArray arrayWithObject:[self focusedItem]]];
}
- (BOOL)validateMenuItem:(NSMenuItem *)sender {
    SEL action=[sender action];
    if (sel_isEqual(action,@selector(importSelected:))) return [self canImport] && [[selection indexes] count];
    if (sel_isEqual(action,@selector(importAllNew:))) return [self canImport];
    if (sel_isEqual(action,@selector(deactivateWebcam:))) return [webcam isActive];
    return YES;
}
