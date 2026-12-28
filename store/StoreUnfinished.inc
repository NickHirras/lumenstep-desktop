// SPDX-License-Identifier: GPL-2.0-or-later
// Included by StoreViews.m. An installation that was cut off, by a power cut
// or a crash, and Finish Installing, which puts it right without a terminal:
//
// 1. Set up what was left. It adds and removes nothing, so there is nothing
//    to review and it starts at once (the helper's "finish").
// 2. If that was not enough, the plan APT makes for the rest: packages that
//    are only partly there are installed again, a removal that was cut off
//    is finished, missing packages are added. It can install and remove, so
//    it is reviewed like any change (the helper's "repair").
// 3. If that is not possible either, say what to do next in a person's words.
//
// While something is unfinished no package is installed, updated or removed
// from Store: APT would refuse and name a command to type. See store/README.md.

static NSString *const kUnfinishedDone = @"The installation is finished.";
static NSString *const kUnfinishedHelp =
    @" If that does not help, choose Copy Log in Activity and give it to whoever helps you with this computer.";

// A package as dpkg lists it, "name:arch" or "name-" for one on its way out, by its name alone.
static NSString *unfinishedName(NSString *listed) {
    if ([listed hasSuffix:@"-"]) listed = [listed substringToIndex:[listed length] - 1];
    return [[listed componentsSeparatedByString:@":"] firstObject];
}

// How long a setup step may say nothing before stopping it is offered.
static NSTimeInterval slowStepAfter(void) {
    const char *test = getenv("LUMEN_STORE_TEST") ? getenv("LUMEN_STORE_SLOW_STEP") : NULL;
    return test && atof(test) > 0 ? atof(test) : 120.0;
}

@implementation StoreAppController (Unfinished)

- (BOOL)isFinishing:(StoreTransactionPreview *)preview {
    return [[preview action] isEqual:@"finish"] || [[preview action] isEqual:@"repair"];
}

// Whether setting up is still worth trying: dpkg's note of the run that was
// cut off is there, or packages wait to be set up.
- (BOOL)unfinishedNeedsSetup {
    return [[unfinished objectForKey:@"journal"] boolValue] || [[unfinished objectForKey:@"setUp"] count];
}

// What stands in the way of a change. A package file may still be opened and
// installed once only a repair is left, because that is how a package no
// source has is installed again.
- (BOOL)blockedByUnfinished:(BOOL)localFile {
    return unfinished && (!localFile || [self unfinishedNeedsSetup]);
}

- (BOOL)showsFinishOffer {
    return catalogLoaded && unfinished && !detailPackage && ![searchQuery length] &&
        (activeCategory == StoreCategoryUpdates || activeCategory == StoreCategoryInstalled);
}

- (BOOL)canFinishInstalling {
    return unfinished && catalogLoaded && !loading && !refreshing && !catalogError && !job && [self canNavigate];
}

- (void)reviewRepair {
    if (![self canFinishInstalling]) return;
    [self beginJob:@"Checking what is left to finish…" canStop:YES];
    [backend previewRepairAsync];
}

- (void)finishInstalling:(id)sender {
    if (![self canFinishInstalling]) return;
    if (getenv("LUMEN_STORE_TEST")) NSLog(@"Store: finish asked setup=%d", (int)[self unfinishedNeedsSetup]);
    if (![self unfinishedNeedsSetup]) {
        [self reviewRepair];
        return;
    }
    // Nothing to review: the offer said what will be done, and what is set up
    // was chosen and reviewed when it was installed. The password dialog
    // follows where one is needed, and Cancel stops there.
    StoreTransactionPreview *preview = [[[StoreTransactionPreview alloc] init] autorelease];
    [preview setAction:@"finish"];
    [preview setTitle:@"Finish Installing"];
    [preview setOk:YES];
    [self beginJob:@"Getting ready to finish the installation…" canStop:NO];
    replace(&pending, preview);
    [self backend:backend checked:preview current:YES];
}

// The offer on a package's own page, where Install, Update and Remove are.
// A package file that may be installed is not told that it may not.
- (void)renderFinishOffer:(BOOL)blocked {
    if (!unfinished || applying || !blocked) return;
    [page infoCard:@"unfinished" title:@"An installation didn’t finish"
              body:@"Store can finish it now. Until then no other system software can be installed, updated or removed."
            accent:YES];
    [page beginActions];
    [[page action:@"Finish Installing" selector:@selector(finishInstalling:) key:@"finish"
             icon:LMIconForward primary:YES] setEnabled:[self canFinishInstalling]];
    [page endActions];
}

// What a repair would do, in the three groups a person can weigh.
- (NSString *)repairExplanation:(StoreTransactionPreview *)preview {
    NSMutableArray *again = [NSMutableArray array], *updated = [NSMutableArray array];
    NSMutableArray *added = [NSMutableArray array], *removed = [NSMutableArray array];
    for (NSString *entry in [preview toUpgrade]) {
        NSString *from = batchEntryVersion(entry, '[', ']'), *to = batchEntryVersion(entry, '(', ')');
        if ([from isEqual:to]) [again addObject:F(@"%@   %@", batchEntryName(entry), to)];
        else [updated addObject:F(@"%@   %@ → %@", batchEntryName(entry), from, to)];
    }
    for (NSString *entry in [preview toInstall])
        [added addObject:F(@"%@   %@", batchEntryName(entry), batchEntryVersion(entry, '(', ')'))];
    for (NSString *entry in [preview toRemove])
        [removed addObject:F(@"%@   %@", batchEntryName(entry), batchEntryVersion(entry, '[', ']'))];

    NSMutableString *text = [NSMutableString stringWithString:
        @"Setting up what was left is not enough to finish. To finish, Store would make these changes."];
    NSArray *groups = [NSArray arrayWithObjects:again, updated, added, removed, nil];
    NSArray *titles = [NSArray arrayWithObjects:@"Install again", @"Update", @"Install", @"Remove", nil];
    for (NSUInteger i = 0; i < [groups count]; i++)
        if ([[groups objectAtIndex:i] count]) [text appendFormat:@"\n\n%@\n%@", [titles objectAtIndex:i],
            [[groups objectAtIndex:i] componentsJoinedByString:@"\n"]];
    [text appendString:[removed count] ? @"\n\nNothing else is changed." : @"\n\nNothing is removed."];
    NSString *sizes = batchSizes(preview);
    if ([sizes length]) [text appendFormat:@"\n\n%@", sizes];
    if (getenv("LUMEN_STORE_TEST")) NSLog(@"Store: repair review <%@>",
        [[text componentsSeparatedByString:@"\n"] componentsJoinedByString:@" | "]);
    return text;
}

// The last resort: what could not be finished, and what a person does next.
// Never a command to type. `plan` is the repair that could not be made, if
// one was asked for.
- (void)sayWhatIsLeft:(StoreTransactionPreview *)plan {
    NSMutableArray *partly = [NSMutableArray array], *others = [NSMutableArray array];
    for (NSString *listed in [unfinished objectForKey:@"repair"])
        [[listed hasSuffix:@"-"] ? others : partly addObject:unfinishedName(listed)];
    for (NSString *listed in [unfinished objectForKey:@"setUp"]) [others addObject:unfinishedName(listed)];
    NSString *said = [plan rawOutput] ?: @"";
    NSMutableString *message = [NSMutableString string];
    if ([partly count] && [said rangeOfString:@"can't find an archive"].location != NSNotFound) {
        BOOL one = [partly count] == 1;
        [message appendFormat:@"%@ %@ only partly installed, and none of this computer’s software sources has %@ to install again. If you have the file %@ came from, open it in Store and install it again.",
            namesInWords(partly, 3, @"more"), one ? @"was" : @"were", one ? @"it" : @"them", one ? @"it" : @"they"];
    } else {
        NSArray *names = [others count] ? others : partly;
        [message appendFormat:@"Store could not finish %@. Restart this computer, then choose Finish Installing again.",
            [names count] ? F(@"setting up %@", namesInWords(names, 3, @"more")) : @"the installation"];
    }
    [message appendString:kUnfinishedHelp];
    if ([said length]) replace(&diagnostic, [diagnostic length] ? F(@"%@\n\n%@", diagnostic, said) : said);
    failed = finishLeft = YES;
    needsReload = NO;
    replace(&outcome, message);
    LMAnnounce(status, outcome);
    if (getenv("LUMEN_STORE_TEST")) NSLog(@"Store: unfinished left said=<%@>", message);
    [self performSelector:@selector(showActivity:) withObject:nil afterDelay:0];
    [self layoutMainWindow];
}

// A repair that cannot be planned or would change nothing.
- (BOOL)explainRepairStop:(StoreTransactionPreview *)preview {
    if (![[preview action] isEqual:@"repair"] || [preview isOk]) return NO;
    [self sayWhatIsLeft:preview];
    return YES;
}

// APT's own way of saying that something is half-way, met in the check of
// another change. Store goes to the repair instead of showing the command.
- (BOOL)offerRepairInstead:(StoreTransactionPreview *)preview {
    if ([preview isOk] || [self isFinishing:preview] || getenv("LUMEN_STORE_PREVIEW") ||
        [[preview rawOutput] rangeOfString:@"--fix-broken install"].location == NSNotFound) return NO;
    if (getenv("LUMEN_STORE_TEST")) NSLog(@"Store: a repair is needed first action=%@", [preview action]);
    replace(&outcome, kUnfinishedOffer);
    [self beginJob:@"Checking what is left to finish…" canStop:YES];
    [backend previewRepairAsync];
    return YES;
}

// ---- While it runs -----------------------------------------------------------

- (NSTimeInterval)setupQuiet {
    return txLastUpdateAt > 0 ? MAX(0.0, LMMotionNow() - txLastUpdateAt) : 0.0;
}

// A setup step that has said nothing for a long time. Only setting up can be
// told to end one step: the helper offers it for nothing else.
- (BOOL)setupStepIsSlow {
    return applying && [[pending action] isEqual:@"finish"] && txCommitted && txPhase == StoreTxPhaseApplying &&
        [txUnit length] && [self setupQuiet] >= slowStepAfter();
}

- (BOOL)canStopSetupStep { return [self setupStepIsSlow] && !stopAsked; }

- (void)stopSetupStep:(id)sender {
    if (![self canStopSetupStep]) return;
    stopAsked = [backend stopSetupStep];
    if (getenv("LUMEN_STORE_TEST")) NSLog(@"Store: stop setup step unit=%@ asked=%d", txUnit, (int)stopAsked);
    if (stopAsked) LMAnnounce(status, F(@"Asked the step that was setting up %@ to stop.", txUnit));
    if (![pageScroll isHidden]) [self updatePage];
    [self updateStatus];
}

- (NSString *)finishHeading {
    NSString *clock = formatElapsedClock(txStartedAt > 0 ? (LMMotionNow() - txStartedAt) : 0);
    if (cancelingAuth || cancelingWait) return F(@"Canceling · %@", clock);
    switch (txPhase) {
        case StoreTxPhaseAuthorizing: return F(@"Waiting for the password · %@", clock);
        case StoreTxPhaseWaitingLock: return F(@"Waiting for another installation to finish · %@", clock);
        case StoreTxPhaseVerifying: return F(@"Getting ready · %@", clock);
        case StoreTxPhaseDownloading:
            return txTotal > 0 ? F(@"Downloading · %ld%%", (long)txCompleted) : F(@"Downloading · %@", clock);
        default:
            return [txUnit length] ? F(@"Setting up %@ · %@", txUnit, clock) : F(@"Finishing the installation · %@", clock);
    }
}

- (NSString *)finishSummary {
    NSString *title = cancelTooLate ? F(@"Finish Installing · %@", kCancelTooLate) : @"Finish Installing";
    NSString *clock = formatElapsedClock(txStartedAt > 0 ? (LMMotionNow() - txStartedAt) : 0);
    if (cancelingAuth || cancelingWait) return F(@"%@ · Canceling…", title);
    switch (txPhase) {
        case StoreTxPhaseAuthorizing:
            return F(@"%@ · Waiting for the administrator’s password… (%@)", title, clock);
        case StoreTxPhaseWaitingLock:
            return F(@"%@ · Waiting for another installation to finish… (%@)", title, clock);
        case StoreTxPhaseVerifying:
            return F(@"%@ · Getting ready…", title);
        case StoreTxPhaseDownloading:
            return txTotal > 0 ? F(@"%@ · Downloading %ld%%", title, (long)txCompleted) : F(@"%@ · Downloading…", title);
        default:
            if (stopAsked) return F(@"%@ · Stopping the step that was setting up %@…", title, txUnit);
            if ([self setupStepIsSlow])
                return F(@"%@ · Setting up %@ is taking long. Open Activity if it does not end.", title, txUnit);
            return [txUnit length] ? F(@"%@ · Setting up %@…", title, txUnit) : F(@"%@ · Finishing…", title);
    }
}

- (NSString *)finishGuidance {
    if (cancelingAuth || cancelingWait) return @"Stopping before anything is changed.";
    BOOL repair = [[pending action] isEqual:@"repair"];
    switch (txPhase) {
        case StoreTxPhaseAuthorizing:
            return @"Type an administrator’s password in the dialog. Nothing has been changed yet, and Cancel stops here.";
        case StoreTxPhaseWaitingLock:
            return [self lockWaitGuidance:@"Store goes on"];
        case StoreTxPhaseVerifying:
            return repair ? @"Making sure the changes are still exactly the ones you reviewed."
                          : @"Looking at what was left half-way.";
        case StoreTxPhaseDownloading:
            return @"Downloading from this computer’s software sources. You can keep working.";
        default:
            if (stopAsked)
                return F(@"The step that was setting up %@ was asked to stop, and is ended after ten seconds if it has not. %@ stays as it was, and Store goes on with the rest.",
                         txUnit, txUnit);
            if ([self setupStepIsSlow])
                return F(@"Setting up %@ has said nothing for %@. Some software takes minutes to set up, so waiting is usually right. If it does not end, Stop Setting Up %@ ends this one step: %@ stays as it was, and the rest is still set up.",
                         txUnit, formatElapsedClock([self setupQuiet]), txUnit, txUnit);
            return F(@"%@You can keep working. Leave the computer on until this finishes. Closing this window does not stop it.",
                     [self cancelTooLateNote]);
    }
}

- (NSString *)finishStages {
    BOOL repair = [[pending action] isEqual:@"repair"];
    BOOL begun = txPhase >= StoreTxPhaseDownloading;
    NSString *first = txPhase == StoreTxPhaseAuthorizing ? @"●  1. An administrator’s password"
                                                         : @"✓  1. Allowed to change this computer";
    NSString *second = txPhase == StoreTxPhaseWaitingLock
        ? F(@"●  2. Waiting for another installation to finish (%@)", [txLockHolder length] ? txLockHolder : @"another program")
        : F(@"%@  2. %@", begun ? @"✓" : txPhase == StoreTxPhaseVerifying ? @"●" : @"○",
            repair ? @"The changes are still the ones you reviewed" : @"Nothing else is installing software");
    NSString *third = F(@"%@  3. %@", begun ? @"●" : @"○",
        repair ? @"Install and remove what you reviewed" : @"Set up what was left half-way");
    return F(@"%@\n%@\n%@", first, second, third);
}

// ---- When it ends ------------------------------------------------------------

// The run is over. What is said waits for the catalog to be read again: the
// sentence and the offer come from the same look at the computer.
- (void)finishedFinishing:(StoreTransactionPreview *)preview status:(int)code output:(NSString *)output {
    BOOL commitStarted = [backend didLastTransactionStartCommit];
    replace(&diagnostic, output);
    finishWasRepair = [[preview action] isEqual:@"repair"];
    replace(&pending, nil);
    stopAsked = NO;
    if (!commitStarted) {
        // The helper stopped before anything was changed.
        [self saveCheckpointForPreview:nil issue:nil];
        needsReload = NO;
        failed = code != STORE_STALE;
        replace(&outcome, code == STORE_STALE
            ? @"What is left to finish changed while Store was getting ready, so nothing was changed. Choose Finish Installing to look again."
            : F(@"Finish Installing stopped before anything was changed.%@", kActivityHasReason));
        [self finishJob];
        LMAnnounce(status, outcome);
        if (failed) [self showActivity:nil];
        [self refreshCatalog:nil];
        return;
    }
    finishSettling = YES;
    finishStatus = code;
    failed = NO;
    replace(&outcome, @"Checking what was finished…");
    [self finishJob];
    [self refreshCatalog:nil];
}

- (void)reviewRepairAfterSetup {
    if (unfinished && [self canFinishInstalling]) [self reviewRepair];
}

// Called with a fresh catalog, which says what is unfinished now. Returns NO
// when there is nothing of Finish Installing to settle.
- (BOOL)settleFinishing {
    NSString *recorded = [recoveryRecord objectForKey:@"action"];
    BOOL own = [recorded isEqual:@"finish"] || [recorded isEqual:@"repair"];
    if (!finishSettling) {
        // Found at startup. Store was closed, or the power went, while a
        // change ran: Finish Installing itself, which is safe to offer again,
        // or another one, whose question "how did this end?" is answered by
        // what is left half-way.
        if (!recoveryRecord || !needsReload || !(own || unfinished)) return NO;
        needsReload = failed = NO;
        [self saveCheckpointForPreview:nil issue:nil];
        replace(&outcome, unfinished ? kUnfinishedOffer : kUnfinishedDone);
        if (getenv("LUMEN_STORE_TEST")) NSLog(@"Store: found at startup unfinished=%d recorded=%@", unfinished != nil, recorded);
        return YES;
    }
    finishSettling = NO;
    needsReload = NO;
    [self saveCheckpointForPreview:nil issue:nil];
    if (getenv("LUMEN_STORE_TEST")) NSLog(@"Store: finish settled whole=%d status=%d repair=%d",
        unfinished == nil, finishStatus, (int)finishWasRepair);
    if (!unfinished) {
        failed = NO;
        replace(&outcome, finishStatus ? F(@"%@ The installer reported a problem at the end.%@", kUnfinishedDone, kActivityHasDetails)
                                       : kUnfinishedDone);
        LMAnnounce(status, outcome);
    } else if (finishWasRepair) {
        [self sayWhatIsLeft:nil];
    } else {
        // Setting up was not enough. The plan for the rest is made now and
        // shown for review, or it is said why there is none.
        failed = NO;
        replace(&outcome, @"Checking what is left to finish…");
        [self performSelector:@selector(reviewRepairAfterSetup) withObject:nil afterDelay:0];
    }
    return YES;
}

// Called with every catalog, after anything else was settled: the offer is
// said while something is unfinished, and taken back when nothing is.
- (void)noteUnfinished {
    BOOL first = !unfinishedLooked;
    unfinishedLooked = YES;
    if (!unfinished) {
        // Whatever was said about it is over, also if something else finished it.
        if (finishLeft) failed = NO;
        if (finishLeft || [outcome isEqual:kUnfinishedOffer]) replace(&outcome, nil);
        finishLeft = NO;
        if (getenv("LUMEN_STORE_TEST")) NSLog(@"Store: unfinished none");
        return;
    }
    if (getenv("LUMEN_STORE_TEST")) NSLog(@"Store: unfinished journal=%d set-up=%@ repair=%@",
        [[unfinished objectForKey:@"journal"] intValue],
        [[unfinished objectForKey:@"setUp"] componentsJoinedByString:@","],
        [[unfinished objectForKey:@"repair"] componentsJoinedByString:@","]);
    if (!failed && !job && ![outcome hasPrefix:@"Checking what is left"]) replace(&outcome, kUnfinishedOffer);
    // At launch the offer is where a person lands, unless Store was opened for something else.
    if (first && activeCategory == StoreCategoryDiscover && !detailPackage && ![searchQuery length] &&
        ![startupPackage length] && [self canNavigate]) [self selectCategory:StoreCategoryUpdates];
}

@end
