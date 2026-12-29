// SPDX-License-Identifier: GPL-2.0-or-later
// LPWindowController owns the file review, the current revision and the
// worker's lifetime. The worker receives no views or mutable editor objects.
- (NSString *)stateDirectory {
    NSString *root = [[[NSProcessInfo processInfo] environment] objectForKey:@"XDG_STATE_HOME"];
    if (![root isAbsolutePath]) root = [NSHomeDirectory() stringByAppendingPathComponent:@".local/state"];
    return [root stringByAppendingPathComponent:@"lumenstep/preview"];
}

- (NSDictionary *)sessionSnapshot {
    NSMutableArray *paths = [NSMutableArray array];
    NSUInteger active = 0;
    for (LPPreviewTab *tab in tabs) {
        if ([tab->doc isEncrypted]) continue;
        NSString *path = [tab->doc filePath];
        if (![path isAbsolutePath]) continue;
        if (tab == activeTab) active = [paths count];
        [paths addObject:path];
    }
    for (NSString *path in sessionAwaited) if (![paths containsObject:path]) [paths addObject:path];
    if (![paths count]) return [NSDictionary dictionary];
    return [NSDictionary dictionaryWithObjectsAndKeys:
        @"1", @"format",
        paths, @"tabs",
        [NSNumber numberWithUnsignedInteger:active], @"active", nil];
}

- (void)enqueueSession {
    if (!sessionCheckpoint || restoringSession) return;
    [sessionCheckpoint enqueue:[self sessionSnapshot]];
}

- (BOOL)flushSession {
    if (!sessionCheckpoint) return YES;
    return [sessionCheckpoint flush:[self sessionSnapshot]];
}

- (void)restoreSession {
    NSDictionary *saved = [sessionCheckpoint restore];
    if (![saved isKindOfClass:[NSDictionary class]] ||
        ![[saved objectForKey:@"format"] isEqual:@"1"] ||
        ![[saved objectForKey:@"tabs"] isKindOfClass:[NSArray class]])
        return;
    NSArray *paths = [saved objectForKey:@"tabs"];
    NSUInteger targetIndex = [[saved objectForKey:@"active"] unsignedIntegerValue];
    LPPreviewTab *targetTab = nil;
    NSFileManager *fm = [NSFileManager defaultManager];
    restoringSession = YES;
    NSUInteger i = 0;
    for (id entry in paths) {
        if ([entry isKindOfClass:[NSString class]] && [entry isAbsolutePath] && [[LMDisk shared] mayAnswerLate:entry]) {
            // On a drive, a disc, a share or an account, which may take seconds or never
            // answer: not asked from here. It is read now that the window can say so.
            if (!sessionAwaited) sessionAwaited = [NSMutableArray new];
            [sessionAwaited addObject:entry];
            [self openChosen:entry recordRecent:NO];
        } else if ([entry isKindOfClass:[NSString class]] && [entry isAbsolutePath] &&
            [fm fileExistsAtPath:entry]) {
            if ([self openDocumentAtPath:entry] && i == targetIndex)
                targetTab = activeTab;
        }
        i++;
    }
    restoringSession = NO;
    if (targetTab && targetTab != activeTab) [self activateTab:targetTab];
    if ([tabs count] || [sessionAwaited count]) [self enqueueSession];
    else [sessionCheckpoint clear];
}

- (void)checkpointFinished:(NSNotification *)note {
    if ([note object]==checkpoint && [checkpoint failed])
        [self setStatusBanner:@"Your changes could not be kept. Save a copy before closing." isError:YES];
}

- (void)detachDraft {
    if (draftLock>=0) close(draftLock);
    draftLock = -1;
    [checkpoint release];
    checkpoint = nil;
    queuedRevision = 0;
}

- (void)detachAllDrafts {
    [self detachDraft];
    for (LPPreviewTab *tab in tabs) {
        if (tab->lock >= 0) { close(tab->lock); tab->lock = -1; }
        [tab->writer release];
        tab->writer = nil;
    }
}

- (void)attachDraft {
    if ([document isEncrypted]) return;
    NSString *dir = [self stateDirectory];
    NSString *path = [dir stringByAppendingPathComponent:[document draftName]];
    NSDictionary *attrs = [NSDictionary dictionaryWithObject:[NSNumber numberWithInt:0700] forKey:NSFilePosixPermissions];
    if ([[NSFileManager defaultManager] createDirectoryAtPath:dir withIntermediateDirectories:YES attributes:attrs error:NULL])
        draftLock = open([[path stringByAppendingString:@".lock"] fileSystemRepresentation],
            O_CREAT|O_CLOEXEC|O_NOFOLLOW|O_RDWR,0600);
    if (draftLock<0 || flock(draftLock,LOCK_EX|LOCK_NB)) {
        [self detachDraft];
        [self setStatusBanner:@"Draft storage is busy or unavailable. Save a copy to keep changes." isError:YES];
        return;
    }
    NSData *data = [NSData dataWithContentsOfFile:path];
    if (data) {
        id draft = [NSPropertyListSerialization propertyListWithData:data options:0 format:NULL error:NULL];
        if ([draft isKindOfClass:[NSDictionary class]] && ![draft count]) {
            // A saved or discarded draft is an empty checkpoint.
        } else if ([document restoreDraft:draft]) {
            [self setStatusBanner:@"Recovered edits from the last draft." isError:NO];
        } else {
            [self setStatusBanner:@"The draft or original changed. Older draft preserved separately." isError:YES];
            return;
        }
    }
    checkpoint = [[LMCheckpoint alloc] initWithPath:path byteLimit:16*1024*1024];
    queuedRevision = [document revision];
}

- (void)queueDraft {
    if (!checkpoint || trackingAdjustment || queuedRevision==[document revision]) return;
    queuedRevision = [document revision];
    [checkpoint enqueue:[document draft]];
}

- (void)windowDidBecomeKey:(NSNotification *)note {
    (void)note;
    if (tabStrip && ![tabStrip isHidden]) {
        [tabStrip syncFadeSurfaceForSeparateRow:(tabRowHeight > 0 || !LMHeaderClass())
                                      keyWindow:YES
                                        palette:LMPaletteCurrent()];
    }
}

- (void)windowDidResignKey:(NSNotification *)note {
    if (tabStrip && ![tabStrip isHidden]) {
        [tabStrip syncFadeSurfaceForSeparateRow:(tabRowHeight > 0 || !LMHeaderClass())
                                      keyWindow:NO
                                        palette:LMPaletteCurrent()];
    }
    if (checkpoint && [document isDirty] && !trackingAdjustment && ![checkpoint flush:[document draft]])
        [self setStatusBanner:@"Your changes could not be kept. Save a copy before closing." isError:YES];
    if ([tabs count]) [self flushSession];
}

- (BOOL)flushWorkspace:(NSString **)errorOut {
    BOOL hasDirty = NO;
    BOOL ok = YES;
    for (LPPreviewTab *tab in tabs) {
        LMCheckpoint *store = (tab == activeTab) ? checkpoint : tab->writer;
        if ([tab->doc isDirty]) {
            if ([tab->doc isEncrypted]) continue;
            hasDirty = YES;
            if (!store || ![store flush:[tab->doc draft]]) {
                ok = NO;
                if (errorOut && !*errorOut)
                    *errorOut = [NSString stringWithFormat:
                        @"Preview could not keep your changes to “%@”.", [tab->doc fileName]];
            } else if (tab == activeTab) {
                queuedRevision = [document revision];
            }
        } else if (store) {
            [store clear];
        }
    }
    if (![self flushSession] && hasDirty) {
        ok = NO;
        if (errorOut && !*errorOut)
            *errorOut = @"Preview could not remember your open documents.";
    }
    return ok || !hasDirty;
}

- (void)checkpointFailureDecision:(LMReview *)sheet {
    BOOL shouldTerminate = discardTerminates;
    discardTerminates = NO;
    if (![sheet confirmed]) return;
    discardRecovery = YES;
    if (shouldTerminate) [NSApp terminate:self];
    else [window performClose:nil];
}

- (void)presentCheckpointFailure:(NSString *)reason terminating:(BOOL)terminate {
    discardTerminates = terminate;
    NSString *detail = [NSString stringWithFormat:
        @"%@ Cancel to keep working and save a copy, or close and lose the changes you have not saved.",
        [reason length] ? reason : @"Preview could not keep your unsaved changes."];
    if (![LMReview presentCheckpointFailureIn:window header:LMHeaderClass() ? LMSizeHeader : 0
                                  explanation:detail target:self
                                       action:@selector(checkpointFailureDecision:)])
        discardTerminates = NO;
}

- (BOOL)requestCloseAll:(BOOL)all {
    if (operation) { [window makeKeyAndOrderFront:nil]; return NO; }
    if ([LMPrintSheet cancelActiveIn:window]) return NO;
    if ([LMReview cancelActiveIn:window]) return NO;
    NSMutableArray *names = [NSMutableArray array];
    for (LPPreviewTab *tab in tabs) {
        if (tab!=activeTab && !all) continue;
        if ([tab->doc isDirty]) [names addObject:[tab->doc fileName]];
        else {
            LMCheckpoint *store = tab==activeTab ? checkpoint : tab->writer;
            if (store && ![store flush:[NSDictionary dictionary]]) {
                [self setStatusBanner:@"Your changes could not be kept. Save a copy before closing." isError:YES];
                return NO;
            }
        }
    }
    if (![names count]) return YES;
    closeAll = all;
    NSString *title = [names count]>1 ? [NSString stringWithFormat:@"Save changes to %lu documents?",(unsigned long)[names count]]
        : [NSString stringWithFormat:@"Save changes to “%@”?",[names firstObject]];
    NSString *detail = [names count]==1 ? @"Save a copy to keep your edits. Discard Changes removes them and leaves the original as it is." :
        [NSString stringWithFormat:@"Discard Changes removes your unsaved edits to %@. The originals stay as they are.",
            [names componentsJoinedByString:@", "]];
    LMReview *review = [LMReview presentIn:window header:LMHeaderClass()?LMSizeHeader:0 title:title explanation:detail
        confirm:@"Discard Changes" target:self action:@selector(closeDecision:)];
    [review offerSave:[names count]>1 ? @"Save All…" : @"Save As…"];
    return NO;
}

- (BOOL)windowShouldClose:(id)sender {
    if ([LMPrintSheet cancelActiveIn:window]) return NO;
    if ([LMReview cancelActiveIn:window]) return NO;
    if (operation) { [window makeKeyAndOrderFront:nil]; return NO; }
    if (discardRecovery) return YES;
    NSString *error = nil;
    if (![self flushWorkspace:&error]) {
        [self presentCheckpointFailure:error terminating:NO];
        return NO;
    }
    return YES;
}

- (BOOL)canLeave {
    if (discardRecovery || windowClosed) return YES;
    if (operation) { [window makeKeyAndOrderFront:nil]; return NO; }
    if ([LMReview activeIn:window] || [LMPrintSheet activeIn:window]) { [window makeKeyAndOrderFront:nil]; return NO; }
    NSString *error = nil;
    if (![self flushWorkspace:&error]) {
        [self presentCheckpointFailure:error terminating:YES];
        return NO;
    }
    return YES;
}

- (BOOL)lumenPrepareSessionExit {
    if (windowClosed) return YES;
    if (operation || [LMReview activeIn:window] || [LMPrintSheet activeIn:window]) return NO;
    NSString *error = nil;
    if (![self flushWorkspace:&error]) {
        if ([error length]) [self setStatusBanner:error isError:YES];
        return NO;
    }
    return YES;
}

- (void)continueClosing {
    if (closeAll) [window performClose:nil];
    else [self closeTab:nil];
}
- (void)saveNextTab {
    for (LPPreviewTab *tab in tabs) {
        if ((!closeAll && tab!=activeTab) || ![tab->doc isDirty]) continue;
        [self activateTab:tab];
        closing = YES;
        [self saveCopyAction:nil];
        if (!operation) closing = NO;
        return;
    }
    [self continueClosing];
}
- (void)closeDecision:(LMReview *)sheet {
    if ([sheet choseSave]) { [self saveNextTab]; return; }
    if (![sheet confirmed]) return;
    for (LPPreviewTab *tab in tabs) {
        if ((!closeAll && tab!=activeTab) || ![tab->doc isDirty]) continue;
        LMCheckpoint *store = tab==activeTab ? checkpoint : tab->writer;
        if (store && ![store flush:[NSDictionary dictionary]]) {
            [self activateTab:tab];
            [self setStatusBanner:@"The unsaved changes could not be removed. Try again." isError:YES];
            return;
        }
        [tab->doc markSaved:[tab->doc revision]];
    }
    [self continueClosing];
}

- (void)beginAdjustment {
    trackingAdjustment = YES;
    originalAdjustment = [document imageAdjustments];
}
- (void)previewAdjustment:(LPImageAdjustments)value {
    [document setImageAdjustments:value recordUndo:!trackingAdjustment];
    if (trackingAdjustment) [canvasView setNeedsDisplay:YES];
    else [self refreshDocumentViews];
}
- (void)endAdjustment {
    LPImageAdjustments value = [document imageAdjustments];
    [document setImageAdjustments:originalAdjustment recordUndo:NO];
    [document setImageAdjustments:value recordUndo:YES];
    [document refreshDirtyState];
    trackingAdjustment = NO;
    [self refreshDocumentViews];
}

- (void)showActivity:(id)sender { [window makeKeyAndOrderFront:nil]; }
- (void)stopActivity:(id)sender {
    [operation cancel];
    [bannerDismissBtn setEnabled:NO];
    [progress setWorking:NO];
    [self setStatusBanner:@"Canceling export…" isError:NO];
}
- (NSString *)exportProgressLabel {
    if (copyingImage) return @"Copying image";
    if (exportTotalPages > 1) return saving ? @"Saving PDF" : @"Exporting PDF";
    return saving ? @"Saving a copy" : @"Exporting a copy";
}
- (void)showProgress {
    if (!operation) return;
    exportProgressVisible = YES;
    [progress setCompleted:exportCompletedPages total:exportTotalPages label:[self exportProgressLabel]];
    [progress setActive:YES];
    [progress setWorking:![operation isCancelled]];
}
- (void)exportProgressUpdated:(NSDictionary *)info {
    if (!operation || [info objectForKey:@"operation"] != operation || [operation isCancelled]) return;
    exportCompletedPages = [[info objectForKey:@"completed"] unsignedIntegerValue];
    exportTotalPages = [[info objectForKey:@"total"] unsignedIntegerValue];
    if (exportProgressVisible) {
        [progress setCompleted:exportCompletedPages total:exportTotalPages label:[self exportProgressLabel]];
        [progress setWorking:YES];
        [progress setActive:YES];
        if (exportTotalPages > 1) {
            NSString *msg = [NSString stringWithFormat:@"%@ · %lu of %lu pages…",
                [self exportProgressLabel],
                (unsigned long)exportCompletedPages,
                (unsigned long)exportTotalPages];
            [bannerText release];
            bannerText = [msg copy];
            bannerIsError = NO;
            [surface setNeedsDisplay:YES];
        }
    }
}

static void LPExportProgressTrampoline(NSUInteger completed, NSUInteger total, void *ctx) {
    NSDictionary *bag = (NSDictionary *)ctx;
    if (!bag) return;
    LPWindowController *ctrl = [bag objectForKey:@"controller"];
    NSOperation *op = [bag objectForKey:@"operation"];
    if (!ctrl || !op || [op isCancelled]) return;
    NSDictionary *info = [NSDictionary dictionaryWithObjectsAndKeys:
        op, @"operation",
        [NSNumber numberWithUnsignedInteger:completed], @"completed",
        [NSNumber numberWithUnsignedInteger:total], @"total", nil];
    [ctrl performSelectorOnMainThread:@selector(exportProgressUpdated:) withObject:info waitUntilDone:NO];
}

- (void)openQueuedDocument:(NSDictionary *)request {
    // Asked for while an export held the window. One that may ask for a
    // password is a person's own, and is read without holding the window.
    if ([[request objectForKey:@"prompt"] boolValue])
        [self openChosen:[request objectForKey:@"path"] recordRecent:[[request objectForKey:@"recent"] boolValue]
                 guarded:[[request objectForKey:@"guarded"] boolValue]];
    else
        [self openDocumentAtPath:[request objectForKey:@"path"] allowPasswordPrompt:NO
                    recordRecent:[[request objectForKey:@"recent"] boolValue]];
}

- (void)exportFinished:(NSDictionary *)result {
    [NSObject cancelPreviousPerformRequestsWithTarget:self selector:@selector(showProgress) object:nil];
    BOOL canceled = [operation isCancelled];
    [operation release];
    operation = nil;
    exportCompletedPages = 0;
    exportTotalPages = 0;
    exportProgressVisible = NO;
    [activity finish];
    activity = nil;
    [self refreshProgressIndicator];
    [bannerDismissBtn setEnabled:YES];
    [bannerDismissBtn setTitle:@"Dismiss"];
    [exportBtn setEnabled:YES];
    [copyImageBtn setEnabled:YES];
    for (NSDictionary *request in pendingOpen)
        [self performSelector:@selector(openQueuedDocument:) withObject:request afterDelay:0];
    BOOL closeAfterSave = closing && ![pendingOpen count];
    [pendingOpen removeAllObjects];
    closing = NO;
    if (![[result objectForKey:@"ok"] boolValue]) {
        [self setStatusBanner:canceled ? @"Export canceled. Nothing was changed." : [result objectForKey:@"message"]
                     isError:!canceled];
        return;
    }
    NSString *path = [result objectForKey:@"path"];
    if (path) LMRecentRecord(path, @"Preview");
    if (copyingImage && [[GSTheme theme] respondsToSelector:@selector(lumenShowCopyCue:anchor:)]) {
        NSView *source = [copyImageBtn isHidden] ? (NSView *)canvasView : (NSView *)copyImageBtn;
        [[GSTheme theme] lumenShowCopyCue:source anchor:[source visibleRect]];
    }
    if (saving) {
        [document markSaved:[[result objectForKey:@"revision"] unsignedIntegerValue]];
        if (checkpoint && ![checkpoint flush:[document draft]]) {
            [self setStatusBanner:@"The copy is saved, but Preview will offer the same changes again next time." isError:YES];
            return;
        }
    }
    [self updateToolbarStates];
    [self setStatusBanner:[result objectForKey:@"message"] isError:NO];
    if (closeAfterSave && ![document isDirty]) [self saveNextTab];
}

- (void)writeExport:(NSDictionary *)job {
    NSAutoreleasePool *pool = [NSAutoreleasePool new];
    NSString *dest = [job objectForKey:@"path"];
    NSError *error = nil;
    BOOL ok = NO, unsure = NO;
    BOOL copy = [[job objectForKey:@"clipboard"] boolValue];
    char folder[] = "/tmp/lumen-preview-XXXXXX";
    BOOL temporary = copy && mkdtemp(folder);
    if (temporary)
        dest = [[NSString stringWithUTF8String:folder] stringByAppendingPathComponent:@"Edited.png"];
    @try {
        NSDictionary *progressBag = [NSDictionary dictionaryWithObjectsAndKeys:
            self, @"controller", [job objectForKey:@"operation"], @"operation", nil];
        ok = (!copy || temporary) && [[job objectForKey:@"snapshot"] writeCopy:dest format:[[job objectForKey:@"format"] integerValue]
            page:[[job objectForKey:@"page"] unsignedIntegerValue] operation:[job objectForKey:@"operation"]
            expected:[job objectForKey:@"expected"] progress:LPExportProgressTrampoline context:progressBag error:&error];
        if (ok && copy) {
            // Publish a complete PNG, never the source or the draft. wl-copy
            // takes the bytes before returning, so no named file needs to stay.
            NSFileHandle *png = [NSFileHandle fileHandleForReadingAtPath:dest];
            ok = NO;
            if (png && ![[job objectForKey:@"operation"] isCancelled]) {
                NSTask *task = [[[NSTask alloc] init] autorelease];
                [task setLaunchPath:@"/usr/bin/wl-copy"];
                [task setArguments:[NSArray arrayWithObjects:@"--type", @"image/png", nil]];
                [task setStandardInput:png];
                [task setStandardOutput:[NSFileHandle fileHandleWithNullDevice]];
                [task setStandardError:[NSFileHandle fileHandleWithNullDevice]];
                [task launch];
                unsure = !LMTaskEnded(task);
                ok = !unsure && [task terminationStatus] == 0;
            }
        }
    } @catch (NSException *exception) { ok = NO; }
    @finally {
        if (temporary)
            [[NSFileManager defaultManager] removeItemAtPath:[NSString stringWithUTF8String:folder] error:NULL];
    }
    NSString *message = ok ? [NSString stringWithFormat:@"Saved %@",[dest lastPathComponent]] :
        ([error localizedDescription] ?: @"The copy could not be saved. Choose another folder.");
    if (copy) message = ok ? @"Image copied with edits." :
        unsure ? @"Couldn’t confirm that the image was copied. Paste it to check." : @"Could not copy the image. Save a PNG copy instead.";
    NSDictionary *result = [NSDictionary dictionaryWithObjectsAndKeys:[NSNumber numberWithBool:ok],@"ok",
        message,@"message",[job objectForKey:@"revision"],@"revision",!copy && ok ? dest : nil,@"path",nil];
    [self performSelectorOnMainThread:@selector(exportFinished:) withObject:result waitUntilDone:NO];
    [pool drain];
}

- (BOOL)startExport:(NSString *)path format:(LPExportFormat)format save:(BOOL)save {
    return [self startOutput:path format:format save:save clipboard:NO];
}

- (BOOL)startOutput:(NSString *)path format:(LPExportFormat)format save:(BOOL)save clipboard:(BOOL)copy {
    if (operation || !document || (!copy && ![path length])) return NO;
    if (copy) path = @"";
    NSError *error = nil;
    NSString *version = copy ? @"missing" : LPFileVersion(path);
    for (LPPreviewTab *tab in tabs) {
        if (![version isEqual:@"missing"] && [version isEqual:LPFileVersion([tab->doc filePath])]) {
            [self setStatusBanner:@"That file is open in Preview. Choose a different name." isError:YES];
            return NO;
        }
    }
    if (!version || (!copy && !LPValidateSafeOutputPath(path,&error))) {
        [self setStatusBanner:[error localizedDescription] ?: @"That folder can’t be reached. Choose another one." isError:YES];
        return NO;
    }
    copyingImage = copy;
    [copyImageBtn setEnabled:NO];
    saving = save;
    exportCompletedPages = 0;
    exportTotalPages = (!copy && format == LPExportFormatPDF && [document pageCount] > 1) ? [document pageCount] : 0;
    exportProgressVisible = NO;
    operation = [NSOperation new];
    activity = [LMActivity begin:copy ? @"Copying image" : @"Exporting a copy" owner:self show:@selector(showActivity:) stop:@selector(stopActivity:)];
    [exportBtn setEnabled:NO];
    [bannerDismissBtn setTitle:@"Cancel"];
    [self setStatusBanner:copy ? @"Copying image…" : @"Exporting a copy…" isError:NO];
    [self performSelector:@selector(showProgress) withObject:nil afterDelay:LMTimeActivityDelay/1000.];
    NSDictionary *job = [NSDictionary dictionaryWithObjectsAndKeys:
        [NSNumber numberWithBool:copy],@"clipboard",[document exportSnapshot],@"snapshot",path,@"path",version,@"expected",operation,@"operation",
        [NSNumber numberWithInteger:format],@"format",[NSNumber numberWithUnsignedInteger:currentPage],@"page",
        [NSNumber numberWithUnsignedInteger:[document revision]],@"revision",nil];
    [NSThread detachNewThreadSelector:@selector(writeExport:) toTarget:self withObject:job];
    return YES;
}
