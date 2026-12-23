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
    LMConfigureTextViewLinks(report, p);
    NSScrollView *repScroll = [report enclosingScrollView];
    if (repScroll) {
        [repScroll setBackgroundColor:LMRawColor(p.canvas)];
        [[repScroll contentView] setBackgroundColor:LMRawColor(p.canvas)];
    }
    NSString *summary = worker ? ([status stringValue] ?: @"Importing photos…") :
        (scanning ? ([status stringValue] ?: @"Scanning source…") : ([result summaryMessage] ?: @"No imports yet"));
    BOOL hasErr = !worker && !scanning && result && [result failedCount] > 0;
    [activityStatus setMessage:summary error:hasErr];
    if (worker) {
        [activityProgress setCompleted:completed total:[batch count] label:@"Import photos"];
        [activityProgress setWorking:![worker isCancelled]];
        [activityProgress setActive:YES];
    } else if (scanning) {
        [activityProgress setCompleted:scanDone total:scanTotal label:@"Scanning photos"];
        [activityProgress setWorking:![scanWorker isCancelled]];
        [activityProgress setActive:YES];
    } else {
        [activityProgress setWorking:NO];
        [activityProgress setActive:NO];
    }
    NSString *details = result && !worker ? [result->details componentsJoinedByString:@"\n\n"] : @"";
    if (!worker && result && (result->failedCount || result->canceledCount) && ![self sameDestination])
        details = [NSString stringWithFormat:@"Restore the original destination and import options to retry.\n\n%@", details];
    [report setString:[NSString stringWithFormat:@"%@\n%@\n\n%@",summary,batchDestination ?: [importEngine destinationDirectory] ?: @"",details]];

    LMBarButton *reopenBtn = (id)[[activityWindow contentView] viewWithTag:100];
    [reopenBtn configure:@"Show Camera" label:@"Show Camera" selected:NO palette:p];
    [reopenBtn setIcon:LMIconImage];
    [reopenBtn setOutlined:YES];

    LMBarButton *action = (id)[[activityWindow contentView] viewWithTag:101];
    NSString *name = worker ? @"Cancel" : result && [result->failedItems count] ? @"Retry Failed" : @"Resume Canceled";
    [action configure:name label:name selected:NO palette:p];
    if (worker) {
        [action setPrimary:NO];
        [action setOutlined:YES];
        [action setIcon:LMIconClose];
    } else {
        [action setPrimary:YES];
        [action setOutlined:NO];
        [action setIcon:LMIconDown];
    }
    [action setEnabled:worker ? [activity canStop] : result && (result->failedCount || result->canceledCount) &&
        [self sameDestination]];
    [action setHidden:!worker && (!result || !(result->failedCount || result->canceledCount))];
    [[activityWindow contentView] setNeedsDisplay:YES];
}
- (void)reopen:(id)sender { [window makeKeyAndOrderFront:nil]; }
- (void)showActivity:(id)sender {
    if (!activityWindow) {
        activityWindow = [[LMUtilityWindow alloc] initWithContentRect:NSMakeRect(0,0,520,420)
            styleMask:NSTitledWindowMask|NSClosableWindowMask backing:NSBackingStoreBuffered defer:NO];
        [activityWindow setDelegate:self];
        [activityWindow setTitle:@"Camera Activity"]; [activityWindow setReleasedWhenClosed:NO];
        LCPanel *panel = [[[LCPanel alloc] initWithFrame:NSMakeRect(0,0,520,420)] autorelease];
        panel->isActivityPanel = YES;
        [activityWindow setContentView:panel];
        [LMHeaderClass() attachTo:panel title:@"Camera Activity"];
        activityStatus = [[[LMTransferStatus alloc] initWithFrame:NSMakeRect(16,58,488,22)] autorelease];
        [panel addSubview:activityStatus];
        activityProgress = [[[LMProgress alloc] initWithFrame:NSMakeRect(16,82,488,LMSizeProgressHeight)] autorelease];
        [activityProgress setWavy:YES];
        [activityProgress setActive:NO];
        [panel addSubview:activityProgress];
        report = [[[NSTextView alloc] initWithFrame:NSMakeRect(0,0,456,260)] autorelease];
        [report setEditable:NO]; [report setVerticallyResizable:YES]; [report setFont:LMFont(14,NO)];
        NSScrollView *scroll = pane(panel,report);
        [scroll setFrame:NSMakeRect(16,102,488,260)]; [scroll setHasVerticalScroller:YES];
        for (int i=0;i<2;i++) {
            LMBarButton *button = [[[LMBarButton alloc] initWithFrame:NSMakeRect(i ? 332 : 16,380,172,32)] autorelease];
            [button setTarget:self]; [button setTag:100+i];
            [button configure:@"Show Camera" label:@"Show Camera" selected:NO palette:LMPaletteCurrent()];
            [button setOutlined:YES];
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
    if (worker) [activity stop:self];
    else if (scanning && scanWorker) [self cancelScan:self];
    else [self showActivity:self];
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
    [self cancelTextJob];
    if (viewMode==LCModeWebcam) [self setViewMode:LCModeGrid];
    if (worker && !quitting) [self showActivity:nil];
}
- (BOOL)prepareQuit {
    if (scanWorker) [scanWorker cancel];
    if (!worker) return YES;
    quitting=YES; [activity stop:self];
    return NO;
}
- (void)cancelScan:(id)sender {
    if (!scanning || !scanWorker) return;
    [scanWorker cancel];
    [progress setWorking:NO];
    [activityProgress setWorking:NO];
    [self setBanner:@"Canceling scan…" isError:NO];
    [self updateReport];
    [self layoutViews];
}
- (void)scanProgress:(NSArray *)info {
    if (!scanning) return;
    scanDone = [[info objectAtIndex:0] unsignedIntegerValue];
    scanTotal = [[info objectAtIndex:1] unsignedIntegerValue];
    if ([info count] > 2) {
        NSString *lbl = [info objectAtIndex:2];
        if (![lbl isEqual:scanningLabel]) {
            [scanningLabel release];
            scanningLabel = [lbl copy];
        }
    }
    [progress setCompleted:scanDone total:scanTotal label:@"Scanning photos"];
    [progress setWorking:![scanWorker isCancelled]];
    if (scanTotal > 0) {
        [status setOperation:[NSString stringWithFormat:@"Scanning %@", scanningLabel ?: @"source"]
                   completed:scanDone total:scanTotal];
    } else {
        [status setMessage:[NSString stringWithFormat:@"Scanning %@…", scanningLabel ?: @"source"] error:NO];
    }
    [self updateReport];
}
- (void)runSourceScan:(LCPhotoSource *)source {
    NSAutoreleasePool *pool = [NSAutoreleasePool new];
    [importEngine refreshImportedIndex];
    [source reloadItemsWithProgressTarget:self];
    if (![[NSThread currentThread] isCancelled]) {
        [importEngine annotateItemsWithImportStatus:[source items]];
    }
    [self performSelectorOnMainThread:@selector(finishedSourceScan:) withObject:source waitUntilDone:NO];
    [pool drain];
}
- (void)finishedSourceScan:(LCPhotoSource *)source {
    BOOL wasCanceled = [scanWorker isCancelled];
    [scanWorker release]; scanWorker = nil;
    scanning = NO;
    scanDone = scanTotal = 0;
    [scanningLabel release]; scanningLabel = nil;
    [progress setWorking:NO];
    [progress setActive:NO];
    if (wasCanceled) {
        [self setBanner:@"Scan canceled" isError:NO];
    } else if (source == activeSource) {
        BOOL missing = [source kind]==LCSourceKindFolder && ![[NSFileManager defaultManager] fileExistsAtPath:[source rootPath]];
        [self setBanner:missing ? @"Source disconnected. Reconnect and rescan." : @"" isError:missing];
    }
    [self publish];
    [self updateReport];
    NSString *wanted = [pendingPhotoPath autorelease];
    pendingPhotoPath = nil;
    if (wanted && !wasCanceled) {
        if (![self showPhotoAtPath:wanted name:nil query:nil])
            [self setBanner:[NSString stringWithFormat:@"%@ is no longer in this folder",[wanted lastPathComponent]] isError:YES];
        return;
    }
    if ([window isKeyWindow] && !locationsPage && !infoPage && viewMode != LCModeWebcam) {
        NSView *target = [visible count] ? (NSView *)photos : [buttons objectForKey:@"emptyAction:"];
        if (target) [window makeFirstResponder:target];
    }
}
- (void)beginAsyncScanForSource:(LCPhotoSource *)source {
    if (worker || scanning || !source) return;
    scanning = YES;
    scanDone = scanTotal = 0;
    [scanningLabel release];
    scanningLabel = [[source name] copy];
    if (source != activeSource) {
        [self leaveWebcam];
        filterMode = LCFilterAll;
        [source retain]; [activeSource release]; activeSource = source;
        viewMode = LCModeGrid;
    }
    [progress setWavy:YES];
    [progress setCompleted:0 total:0 label:@"Scanning photos"];
    [progress setWorking:YES];
    [progress setActive:YES];
    [status setMessage:[NSString stringWithFormat:@"Scanning %@…", scanningLabel ?: @"source"] error:NO];
    [self publish];
    [self updateReport];
    scanWorker = [[NSThread alloc] initWithTarget:self selector:@selector(runSourceScan:) object:source];
    [scanWorker start];
}
- (void)cancelImport:(id)sender {
    [worker cancel]; [progress setWorking:NO]; [activityProgress setWorking:NO];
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
    [progress setWorking:NO];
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
    if (worker || scanning || ![items count]) return;
    batch=[items copy];
    batchOrganize=[importEngine organizeByDate];
    batchSkip=[importEngine skipDuplicates];
    [batchDestination release]; batchDestination=[[importEngine destinationDirectory] copy];
    completed = 0;
    worker=[[NSThread alloc] initWithTarget:self selector:@selector(runBatch:) object:batch];
    activity=[LMActivity begin:@"Import photos" owner:self show:@selector(showActivity:) stop:@selector(cancelImport:)];
    [progress setWavy:YES];
    [progress setWorking:YES];
    [self importProgress:[NSNumber numberWithUnsignedInteger:0]];
    [self layoutViews];
    [self performSelector:@selector(revealProgress:) withObject:worker afterDelay:LMTimeActivityDelay/1000.0];
    [worker start];
}
- (void)recover:(id)sender {
    if (worker) { [activity stop:self]; return; }
    if (!result || ![self sameDestination] || !(result->failedCount || result->canceledCount)) return;
    recovering=YES;
    [self startBatch:result->failedCount ? result->failedItems : result->canceledItems];
}
- (BOOL)canImport { return !worker && !scanning && viewMode!=LCModeWebcam && activeSource!=importedSource; }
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
    if (sel_isEqual(action,@selector(openFolderPanel:)) ||
        sel_isEqual(action,@selector(chooseDestinationPanel:)) ||
        sel_isEqual(action,@selector(rescanSources:)) ||
        sel_isEqual(action,@selector(selectImportedLibrary:))) return !worker && !scanning;
    if (sel_isEqual(action,@selector(toggleInspector:))) {
        [sender setState:[self isInspectorVisible] ? NSOnState : NSOffState];
        return viewMode != LCModeWebcam && [self focusedItem] != nil;
    }
    if (sel_isEqual(action,@selector(extractText:)) || sel_isEqual(action,@selector(askAssistant:)))
        return [self canReadText];
    if (sel_isEqual(action,@selector(selectWebcamView:))) {
        [sender setState:viewMode == LCModeWebcam ? NSOnState : NSOffState];
        return !worker && !scanning;
    }
    if (sel_isEqual(action,@selector(zoomIn:)) || sel_isEqual(action,@selector(zoomOut:)) ||
        sel_isEqual(action,@selector(actual:)) || sel_isEqual(action,@selector(fit:))) {
        return viewMode == LCModeLoupe && [self focusedItem] != nil;
    }
    if (sel_isEqual(action,@selector(previousPhoto:)))
        return viewMode != LCModeWebcam && [selection focusIndex] > 0 && [selection focusIndex] != NSNotFound;
    if (sel_isEqual(action,@selector(nextPhoto:)))
        return viewMode != LCModeWebcam && [selection focusIndex] + 1 < [visible count];
    if (sel_isEqual(action,@selector(deactivateWebcam:))) return [webcam isActive];
    return YES;
}
