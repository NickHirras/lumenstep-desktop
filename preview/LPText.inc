// SPDX-License-Identifier: GPL-2.0-or-later
// Text recognition for scanned pages. A child process does the work from its
// own copy of the PDF, so the window stays responsive and the file is only read.

static const NSUInteger kTextSlicePages = 15; // The helper's limit for one request
static NSString *const kAllPagesRead = @"Every page has already been recognized";

static NSString *textHelper(void) {
    const char *override = getenv("LUMEN_PREVIEW_OCR_HELPER");
    NSString *build = [[[NSBundle mainBundle] bundlePath] stringByDeletingLastPathComponent];
    NSArray *candidates = [NSArray arrayWithObjects:
        override ? [NSString stringWithUTF8String:override] : @"",
        @"/usr/lib/lumenstep/desktop/preview_ocr.py", @"/desktop/preview_ocr.py", @"/work/desktop/preview_ocr.py",
        [[build stringByAppendingPathComponent:@"../../desktop/preview_ocr.py"] stringByStandardizingPath], nil];
    for (NSString *path in candidates)
        if ([path length] && [[NSFileManager defaultManager] isReadableFileAtPath:path]) return path;
    return nil;
}

- (LPTextNoticeView *)textNotice { return textNotice; }
- (LPInspectorView *)inspector { return inspectorView; }
- (BOOL)isRecognizingText { return textTask != nil; }
- (BOOL)canRecognizeText {
    return [document kind] == LPDocumentKindPDF && ![document isLocked] && [document pageCount] && !awaitingPassword;
}
- (NSString *)recognitionStatus {
    if (!textTask) return nil;
    if (textStaging) return [NSString stringWithFormat:@"Preparing page %lu for Assistant…", (unsigned long)textPage + 1];
    if (textAllPages) return [NSString stringWithFormat:@"Recognizing text · %lu of %lu pages",
        (unsigned long)textCompleted, (unsigned long)[textDocument pageCount]];
    return [NSString stringWithFormat:@"Recognizing text on page %lu…", (unsigned long)textPage + 1];
}

// --- Notice and Text Pane ---

// The notice floats over the lower edge of the page, so it never moves the document.
- (void)layoutTextNotice {
    if (!window) return;
    BOOL working = textTask && textDocument == document;
    BOOL offer = !textTask && [self canRecognizeText] && activeTab && !activeTab->textNoticeDismissed &&
        noticePage == currentPage && noticeDocument == document &&
        [document isScannedPage:currentPage] && ![document recognizedTextForPage:currentPage];
    BOOL show = (working || offer) && ![canvasScroll isHidden] && ![self cropBarVisible];
    NSRect canvas = [canvasScroll frame];
    CGFloat cw = MIN(520, NSWidth(canvas) - 2 * LMSpace4);
    CGFloat ch = [LPTextNoticeView heightForWidth:cw];
    NSRect frame = NSMakeRect(round(NSMidX(canvas) - cw / 2), NSMaxY(canvas) - ch - LMSpace4, cw, ch);
    if (show) [textNotice showStatus:working ? [self recognitionStatus] : nil spins:working && !textAllPages width:cw];
    if (!noticeReveal || !NSEqualRects(frame, noticeFrame)) {
        [noticeReveal stop];
        [noticeReveal release];
        noticeReveal = [[LMTransition alloc] initWithSpring:LMSpringSpatialDefault];
        [noticeReveal reveal:textNotice frame:frame edge:NSMaxYEdge];
        [noticeReveal seek:noticeShown && show ? 1 : 0];
        noticeFrame = frame;
    }
    if (noticeShown && !show) {
        id focus = [window firstResponder];
        if ([focus isKindOfClass:[NSView class]] && [(NSView *)focus isDescendantOf:textNotice])
            [window makeFirstResponder:canvasView];
    }
    [noticeReveal setExpanded:show animated:!resizingWindow && [window isVisible]];
    // Scrolling must not copy the notice into the page.
    if (noticeShown != show) [[canvasScroll contentView] setCopiesOnScroll:!show];
    noticeShown = show;
}

// Reading a page for the first time can take a moment. Wait until scrolling pauses.
- (void)inspectVisiblePage {
    noticePage = currentPage;
    noticeDocument = document;
    [self layoutTextNotice];
    if (inspectorVisible && [inspectorView activeTab] == LPInspectorText) [self sizeInspector];
}
- (void)visiblePageChanged {
    if (!window || (noticePage == currentPage && noticeDocument == document)) return;
    [NSObject cancelPreviousPerformRequestsWithTarget:self selector:@selector(inspectVisiblePage) object:nil];
    [self performSelector:@selector(inspectVisiblePage) withObject:nil afterDelay:.12
        inModes:[NSArray arrayWithObjects:NSDefaultRunLoopMode, NSEventTrackingRunLoopMode, nil]];
}
- (void)textStateChanged {
    if (!window) return;
    [self inspectVisiblePage];
    [self refreshProgressIndicator];
    [self updateToolbarStates];
    [canvasView setNeedsDisplay:YES];
}

- (void)sizeInspector {
    CGFloat width = [inspectorScroll contentSize].width;
    [inspectorView setFrameSize:NSMakeSize(width,
        MAX(NSHeight([inspectorScroll frame]), [inspectorView contentHeightForWidth:width]))];
    [inspectorView layoutControls];
    [inspectorView setNeedsDisplay:YES];
}

- (void)showRecognizedText:(id)sender {
    [inspectorView setActiveTab:LPInspectorText];
    if (!inspectorVisible) [self toggleInspector:nil];
    else [self sizeInspector];
    [inspectorView scrollPoint:NSZeroPoint];
}
- (void)hideRecognizedText:(id)sender {
    if (inspectorVisible) [self toggleInspector:nil];
}
- (void)dismissTextNotice:(id)sender {
    if (activeTab) activeTab->textNoticeDismissed = YES;
    [self layoutTextNotice];
}

// --- Child Process ---

// Hold each task until it has ended, or a canceled child is never reaped.
- (void)textTaskEnded:(NSNotification *)note {
    [[NSNotificationCenter defaultCenter] removeObserver:self name:NSTaskDidTerminateNotification object:[note object]];
    [textTasks removeObject:[note object]];
}
- (void)releaseTextTask {
    NSNotificationCenter *center = [NSNotificationCenter defaultCenter];
    if (textOutput) [center removeObserver:self name:nil object:textOutput];
    if (textErrors) [center removeObserver:self name:nil object:textErrors];
    [textOutput release]; textOutput = nil;
    [textErrors release]; textErrors = nil;
    [textTask release]; textTask = nil;
}
- (void)endTextJob {
    [self releaseTextTask];
    [[textActivity retain] autorelease];
    [textActivity finish];
    textActivity = nil;
    [textDocument autorelease]; textDocument = nil;
    textAllPages = textStaging = textReveals = NO;
}
- (void)stopTextJob {
    if (!textTask) return;
    if ([textTask isRunning]) [textTask terminate]; // The helper stops Tesseract and removes its page image.
    [self endTextJob];
}
- (void)stopTextJobFor:(LPDocument *)doc {
    if (!textTask || textDocument != doc) return;
    [self stopTextJob];
    [self textStateChanged];
}
- (void)cancelTextAction:(id)sender {
    if (!textTask) return;
    BOOL staging = textStaging;
    [self stopTextJob];
    [self textStateChanged];
    [self setStatusBanner:staging ? @"Canceled. Nothing was sent to Assistant." : @"Text recognition canceled" isError:NO];
}

- (BOOL)launchTextTask:(NSArray *)options input:(NSString *)input {
    NSString *helper = textHelper();
    if (!helper) return NO;
    NSPipe *output = [NSPipe pipe], *errors = textAllPages ? [NSPipe pipe] : nil, *entry = input ? [NSPipe pipe] : nil;
    textTask = [NSTask new];
    [textTask setLaunchPath:@"/usr/bin/python3"];
    [textTask setArguments:[[NSArray arrayWithObjects:@"-B", helper, nil] arrayByAddingObjectsFromArray:options]];
    [textTask setStandardInput:entry ? (id)entry : (id)[NSFileHandle fileHandleWithNullDevice]];
    [textTask setStandardOutput:output];
    [textTask setStandardError:errors ? (id)errors : (id)[NSFileHandle fileHandleWithNullDevice]];
    textOutput = [[output fileHandleForReading] retain];
    textErrors = [[errors fileHandleForReading] retain];
    NSNotificationCenter *center = [NSNotificationCenter defaultCenter];
    [center addObserver:self selector:@selector(textTaskFinished:)
                   name:NSFileHandleReadToEndOfFileCompletionNotification object:textOutput];
    [center addObserver:self selector:@selector(textTaskEnded:) name:NSTaskDidTerminateNotification object:textTask];
    if (!textTasks) textTasks = [NSMutableArray new];
    @try {
        // A page's text and any password fit in the pipe's buffer, so this never waits for the child.
        [[entry fileHandleForWriting] writeData:[input dataUsingEncoding:NSUTF8StringEncoding]];
        [textTask launch];
        [[entry fileHandleForWriting] closeFile];
        [textTasks addObject:textTask];
        [textOutput readToEndOfFileInBackgroundAndNotify];
        if (textErrors) {
            [center addObserver:self selector:@selector(textTaskProgressed:)
                           name:NSFileHandleReadCompletionNotification object:textErrors];
            [textErrors readInBackgroundAndNotify];
        }
    } @catch (NSException *exception) {
        [center removeObserver:self name:NSTaskDidTerminateNotification object:textTask];
        [self releaseTextTask];
        return NO;
    }
    return YES;
}

- (BOOL)launchRecognition {
    NSString *password = [textDocument password];
    NSMutableArray *options = [NSMutableArray arrayWithObjects:@"--ocr-json",
        [[textDocument filePath] stringByResolvingSymlinksInPath],
        @"--start-page", [NSString stringWithFormat:@"%lu", (unsigned long)textPage + 1],
        @"--end-page", [NSString stringWithFormat:@"%lu", (unsigned long)textLastPage + 1], nil];
    if (textAllPages) [options addObject:@"--only-empty-pages"];
    if ([password length]) [options addObject:@"--password-stdin"];
    return [self launchTextTask:options input:[password length] ? password : nil];
}

// Moves to the next run of unread pages. Returns NO at the end of the document.
- (BOOL)selectNextTextSlice {
    NSUInteger total = [textDocument pageCount];
    while (textPage < total && [textDocument recognizedTextForPage:textPage]) textPage++;
    if (textPage >= total) return NO;
    textLastPage = textPage;
    while (textLastPage + 1 < total && textLastPage + 1 - textPage < kTextSlicePages &&
           ![textDocument recognizedTextForPage:textLastPage + 1]) textLastPage++;
    textCompleted = textPage;
    return YES;
}

// Returns why recognition could not start, or nil.
- (NSString *)startRecognizingPage:(NSUInteger)page allPages:(BOOL)all reveal:(BOOL)reveal {
    if (![self canRecognizeText]) return @"Open an unlocked PDF to recognize its text.";
    if (textTask) return @"Preview is already recognizing text. Wait for it to finish.";
    if ([document sourceHasChanged]) return @"This PDF changed on disk. Close and open it again first.";
    textDocument = [document retain];
    textAllPages = all;
    textReveals = reveal;
    textFoundPages = 0;
    textStartedAt = LMMotionNow();
    textPage = textLastPage = all ? 0 : page;
    if (all && ![self selectNextTextSlice]) {
        [self endTextJob];
        return kAllPagesRead;
    }
    if (![self launchRecognition]) {
        [self endTextJob];
        return @"Text recognition is not available. Install the LumenStep desktop package again.";
    }
    if (all) {
        textActivity = [LMActivity begin:@"Recognizing text" owner:self show:@selector(showActivity:)
                                    stop:@selector(cancelTextAction:)];
        [textActivity setProgressCompleted:(NSInteger)textCompleted total:(NSInteger)[document pageCount]];
        [self performSelector:@selector(refreshProgressIndicator) withObject:nil afterDelay:LMTimeActivityDelay / 1000. + .02];
    }
    [self textStateChanged];
    return nil;
}

- (void)recognizePageText:(id)sender {
    NSString *problem = [self startRecognizingPage:currentPage allPages:NO reveal:YES];
    if (problem) [self setStatusBanner:problem isError:YES];
}
- (void)recognizeAllPages:(id)sender {
    NSString *problem = [self startRecognizingPage:0 allPages:YES reveal:YES];
    if (problem) [self setStatusBanner:problem isError:problem != kAllPagesRead];
}

- (void)textTaskProgressed:(NSNotification *)note {
    if ([note object] != textErrors) return;
    NSData *data = [[note userInfo] objectForKey:NSFileHandleNotificationDataItem];
    if (![data length]) return;
    NSString *lines = [[[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding] autorelease];
    NSRange last = [lines rangeOfString:@"progress " options:NSBackwardsSearch];
    if (last.length) {
        NSUInteger done = (NSUInteger)[[lines substringFromIndex:NSMaxRange(last)] integerValue];
        textCompleted = MAX(textCompleted, MIN(textPage + done, textLastPage + 1));
        [textActivity setProgressCompleted:(NSInteger)textCompleted total:(NSInteger)[textDocument pageCount]];
        [self refreshProgressIndicator];
        [self layoutTextNotice];
    }
    [textErrors readInBackgroundAndNotify];
}

// Adds a page found by the current search without moving the reader.
- (void)addSearchMatchesOnPage:(NSUInteger)page {
    if (searchingPDF || ![searchQuery length]) return;
    NSUInteger at = 0;
    for (LPSearchMatch *match in mutableSearchMatches) {
        if (match->pageIndex == page) return;
        if (match->pageIndex < page) at++;
    }
    NSArray *found = [document searchText:searchQuery onPage:page];
    if (![found count]) return;
    [mutableSearchMatches replaceObjectsInRange:NSMakeRange(at, 0) withObjectsFromArray:found];
    [searchMatches release];
    searchMatches = [[NSArray alloc] initWithArray:mutableSearchMatches];
    if (currentMatchIndex >= (NSInteger)at) currentMatchIndex += [found count];
    else if (currentMatchIndex < 0) currentMatchIndex = 0;
}

- (void)textTaskFinished:(NSNotification *)note {
    if (!textTask || [note object] != textOutput) return;
    NSData *data = [[note userInfo] objectForKey:NSFileHandleNotificationDataItem];
    NSDictionary *found = [data length] ? [NSJSONSerialization JSONObjectWithData:data options:0 error:NULL] : nil;
    if (![found isKindOfClass:[NSDictionary class]]) found = nil;
    if (![[found objectForKey:@"ok"] boolValue]) {
        NSString *reason = [found objectForKey:@"error"];
        BOOL staging = textStaging;
        [self endTextJob];
        [self textStateChanged];
        [self setStatusBanner:[reason isKindOfClass:[NSString class]] ? reason : staging
            ? @"Assistant could not receive the text. Try again." : @"Text recognition stopped. Try again." isError:YES];
        return;
    }
    if (textStaging) {
        [self endTextJob];
        [self textStateChanged];
        [self setStatusBanner:@"Draft ready in Assistant. Nothing was sent." isError:NO];
        return;
    }

    NSArray *rows = [found objectForKey:@"pages"];
    if (![rows isKindOfClass:[NSArray class]]) rows = nil;
    // The last page of a full reply may be cut short. Read it again on its own.
    if (textAllPages && [[found objectForKey:@"truncated"] boolValue] && [rows count] > 1)
        rows = [rows subarrayWithRange:NSMakeRange(0, [rows count] - 1)];
    LPDocument *source = textDocument;
    NSUInteger next = textPage;
    for (NSDictionary *row in rows) {
        NSUInteger page = [[row objectForKey:@"page"] unsignedIntegerValue] - 1;
        NSString *text = [row objectForKey:@"text"];
        if (page < textPage || page > textLastPage || ![text isKindOfClass:[NSString class]]) continue;
        next = page + 1;
        if (textAllPages && ![[row objectForKey:@"ocr"] boolValue]) continue;
        [source setRecognizedText:text forPage:page];
        if ([text length]) textFoundPages++;
        if (source == document) [self addSearchMatchesOnPage:page];
    }
    [self releaseTextTask];
    if (textAllPages && next > textPage) {
        textPage = next;
        if ([self selectNextTextSlice]) {
            if ([self launchRecognition]) { [self textStateChanged]; return; }
            [self endTextJob];
            [self textStateChanged];
            [self setStatusBanner:@"Text recognition stopped. Choose Recognize All Pages to continue." isError:YES];
            return;
        }
    }
    NSString *outcome;
    if (textAllPages) outcome = !textFoundPages ? @"No more text was found on scanned pages" : textFoundPages == 1
        ? @"Recognized text on 1 page" : [NSString stringWithFormat:@"Recognized text on %lu pages", (unsigned long)textFoundPages];
    else outcome = [NSString stringWithFormat:textFoundPages ? @"Recognized text on page %lu" : @"No text was found on page %lu",
        (unsigned long)textPage + 1];
    // Do not pull someone away from another page or tab they opened meanwhile.
    BOOL reveal = textReveals && source == document && (textAllPages || textPage == currentPage) &&
        [[document recognizedTextForPage:currentPage] length];
    [self endTextJob];
    [self textStateChanged];
    if (window && reveal) [self showRecognizedText:nil];
    [self setStatusBanner:outcome isError:NO];
}

// --- Using Recognized Text ---

- (void)copyRecognizedText:(id)sender {
    NSView *source = [sender isKindOfClass:[NSView class]] ? sender : canvasView;
    BOOL ok = LMCopyPlainText([document recognizedTextForPage:currentPage], source, [source visibleRect]);
    [self setStatusBanner:ok ? @"Copied recognized text" : @"Could not copy the text. Try again." isError:!ok];
}

- (void)openRecognizedTextInEditor:(id)sender {
    NSString *text = [document recognizedTextForPage:currentPage], *reason = nil;
    if (![text length]) return;
    NSString *draft = LPWriteRecognizedTextDraft([document fileName], currentPage + 1, text, &reason);
    if (!draft) { [self setStatusBanner:reason isError:YES]; return; }
    for (NSString *editor in [NSArray arrayWithObjects:@"/usr/bin/lumen-editor",
            @"/usr/lib/lumenstep/work/editor/start-installed", @"/work/editor/start", nil]) {
        if (![[NSFileManager defaultManager] isExecutableFileAtPath:editor]) continue;
        @try {
            [NSTask launchedTaskWithLaunchPath:editor arguments:[NSArray arrayWithObject:draft]];
            [self setStatusBanner:[NSString stringWithFormat:@"Opened %@ in Editor", [draft lastPathComponent]] isError:NO];
            return;
        } @catch (NSException *exception) { (void)exception; }
    }
    [self setStatusBanner:[NSString stringWithFormat:@"Editor is not available. Saved %@",
        [draft stringByAbbreviatingWithTildeInPath]] isError:YES];
}

- (void)askAssistantAboutText:(id)sender {
    NSString *text = [document recognizedTextForPage:currentPage];
    if (![text length] || ![self canRecognizeText]) return;
    if (textTask) { [self setStatusBanner:@"Wait for text recognition to finish first." isError:NO]; return; }
    textDocument = [document retain];
    textStaging = YES;
    textPage = currentPage;
    if (![self launchTextTask:[NSArray arrayWithObjects:@"--ask-assistant",
            [[document filePath] stringByResolvingSymlinksInPath],
            @"--page", [NSString stringWithFormat:@"%lu", (unsigned long)currentPage + 1],
            @"--text-file", @"-", nil] input:text]) {
        [self endTextJob];
        [self setStatusBanner:@"Assistant is not available. Install the LumenStep desktop package again." isError:YES];
    }
    [self textStateChanged];
}

// --- Desktop MCP ---

static NSDictionary *textFailure(NSString *reason, NSString *flag) {
    NSMutableDictionary *result = [NSMutableDictionary dictionaryWithObjectsAndKeys:
        [NSNumber numberWithBool:NO], @"ok", reason, @"error", nil];
    if (flag) [result setObject:[NSNumber numberWithBool:YES] forKey:flag];
    return result;
}

// The caller gives up after three seconds. A slower page keeps going, and the
// next request for it returns the finished text.
- (NSDictionary *)performTextRecognition:(NSDictionary *)args {
    if (awaitingPassword || [document isLocked]) return textFailure(@"PDF is password-locked.", @"locked");
    if (![self canRecognizeText]) return textFailure(@"No PDF document is currently active in Preview.", nil);
    LPDocument *source = [[document retain] autorelease];
    id asked = [args objectForKey:@"page"];
    NSInteger number = [asked respondsToSelector:@selector(integerValue)] ? [asked integerValue] : (NSInteger)currentPage + 1;
    if (number < 1 || (NSUInteger)number > [source pageCount])
        return textFailure([NSString stringWithFormat:@"This PDF has %lu pages.", (unsigned long)[source pageCount]], nil);
    NSUInteger page = (NSUInteger)number - 1;
    if (![source recognizedTextForPage:page]) {
        BOOL underway = textTask && !textStaging && !textAllPages && textDocument == source && textPage == page;
        NSString *problem = underway ? nil : [self startRecognizingPage:page allPages:NO reveal:NO];
        if (problem) return textFailure(problem, textTask ? @"pending" : nil);
        NSDate *limit = [NSDate dateWithTimeIntervalSinceNow:2];
        [[LMLifetime shared] beginCommand];
        while (textTask && textDocument == source && ![source recognizedTextForPage:page] && [limit timeIntervalSinceNow] > 0)
            [[NSRunLoop currentRunLoop] runMode:NSDefaultRunLoopMode beforeDate:
                [limit earlierDate:[NSDate dateWithTimeIntervalSinceNow:.05]]];
        [[LMLifetime shared] endCommand];
    }
    NSString *text = [source recognizedTextForPage:page];
    if (!text) return textTask ? textFailure([NSString stringWithFormat:
            @"Still recognizing text on page %lu. Ask again in a few seconds.", (unsigned long)page + 1], @"pending")
        : textFailure([bannerText length] && bannerIsError ? bannerText : @"Text recognition stopped. Try again.", nil);
    return [NSDictionary dictionaryWithObjectsAndKeys:
        [NSNumber numberWithBool:YES], @"ok",
        [source filePath], @"path",
        [NSNumber numberWithUnsignedInteger:page + 1], @"page",
        [NSNumber numberWithBool:[source isScannedPage:page]], @"scanned",
        text, @"text", nil];
}
