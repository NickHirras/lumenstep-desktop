// SPDX-License-Identifier: GPL-2.0-or-later
// Included by StoreViews.m. Update All: every update under one review, one
// authorization and one run, with the result checked against what is really
// installed afterwards. It never removes software. An update that would is
// left in the list for a review of its own. See store/README.md.

// "A, B and C", or "A, B, C and 4 more" past the limit.
static NSString *namesInWords(NSArray *names, NSUInteger limit, NSString *more) {
    NSUInteger count = [names count];
    if (!count) return @"";
    if (count == 1) return [names firstObject];
    if (count <= limit) {
        NSArray *head = [names subarrayWithRange:NSMakeRange(0, count - 1)];
        return F(@"%@ and %@", [head componentsJoinedByString:@", "], [names lastObject]);
    }
    NSArray *head = [names subarrayWithRange:NSMakeRange(0, limit)];
    return F(@"%@ and %@ %@", [head componentsJoinedByString:@", "], N(count - limit), more);
}

// "name [old] (new source [arch])" as APT writes an Inst record.
static NSString *batchEntryName(NSString *entry) {
    return [[entry componentsSeparatedByString:@" "] firstObject] ?: @"";
}
static NSString *batchEntryVersion(NSString *entry, unichar open, unichar close) {
    NSRange from = [entry rangeOfString:[NSString stringWithCharacters:&open length:1]];
    if (from.location == NSNotFound) return @"";
    NSString *rest = [entry substringFromIndex:NSMaxRange(from)];
    NSUInteger end = [rest rangeOfCharacterFromSet:[NSCharacterSet characterSetWithCharactersInString:
        [NSString stringWithFormat:@" %C", close]]].location;
    return end == NSNotFound ? rest : [rest substringToIndex:end];
}

// "Need to get 4,096 kB of archives." and "After this operation, 12.3 MB of
// additional disk space will be used." in a person's words.
static NSString *batchSizes(StoreTransactionPreview *preview) {
    NSMutableArray *parts = [NSMutableArray array];
    NSString *download = [preview downloadSummary], *disk = [preview diskSummary];
    NSRange get = [download rangeOfString:@"Need to get "], of = [download rangeOfString:@" of archives"];
    if (get.location == 0 && of.location != NSNotFound) {
        NSString *amount = [download substringWithRange:NSMakeRange(NSMaxRange(get), of.location - NSMaxRange(get))];
        // "0 B/1,520 B" when some of it is here already.
        amount = [[amount componentsSeparatedByString:@"/"] firstObject];
        [parts addObject:F(@"Download: %@.", amount)];
    }
    NSRange after = [disk rangeOfString:@"After this operation, "];
    if (after.location == 0) {
        NSString *rest = [disk substringFromIndex:NSMaxRange(after)];
        NSRange used = [rest rangeOfString:@" of additional disk space will be used"];
        NSRange freed = [rest rangeOfString:@" disk space will be freed"];
        if (used.location != NSNotFound) [parts addObject:F(@"Uses %@ more disk space.", [rest substringToIndex:used.location])];
        else if (freed.location != NSNotFound) [parts addObject:F(@"Frees %@ of disk space.", [rest substringToIndex:freed.location])];
    }
    return [parts componentsJoinedByString:@" "];
}

static BOOL batchHasPrefix(NSArray *entries, NSString *prefix) {
    for (NSString *entry in entries) if ([entry hasPrefix:prefix]) return YES;
    return NO;
}

// Debian leaves this file when something installed starts working only after
// a restart. The shell's own Updates notice watches it and offers Restart.
static BOOL restartIsWaiting(void) {
    return [[NSFileManager defaultManager] fileExistsAtPath:@"/run/reboot-required"];
}

@implementation StoreAppController (UpdateAll)

- (BOOL)isUpdateAll:(StoreTransactionPreview *)preview { return [[preview action] isEqual:@"upgrade-all"]; }

// One update is opened and reviewed as itself, as one firmware update is.
// While an installation is unfinished, Finish Installing has this place:
// nothing can be updated before it.
- (BOOL)showsUpdateAllButton {
    return catalogLoaded && batchCount > 1 && activeCategory == StoreCategoryUpdates && ![searchQuery length] &&
        ![self showsFinishOffer];
}

- (BOOL)canUpdateAll { return batchCount > 1 && !unfinished && [self canPlan]; }

- (void)updateAll:(id)sender {
    if (![self canUpdateAll]) return;
    if (activeCategory != StoreCategoryUpdates || detailPackage || [searchQuery length]) {
        if ([searchQuery length]) [self clearSearch:nil];
        [self selectCategory:StoreCategoryUpdates];
    }
    batchExpanded = NO;
    if (getenv("LUMEN_STORE_TEST")) NSLog(@"Store: update-all asked");
    [self beginJob:@"Checking the updates…" canStop:YES];
    [backend previewUpdateAllAsync];
}

// What the review says, for a person and not for an administrator: how many,
// the apps they know first, the rest counted, what else comes with them, that
// nothing is removed, and what finishing will take.
- (NSString *)updateAllExplanation:(StoreTransactionPreview *)preview {
    NSDictionary *info = [preview batch];
    NSArray *apps = [info objectForKey:@"apps"], *kept = [info objectForKey:@"keptNames"];
    NSUInteger updates = [[preview toUpgrade] count], added = [[preview toInstall] count];
    NSUInteger known = MIN(updates, [[info objectForKey:@"appPackages"] unsignedIntegerValue]);
    NSUInteger behind = updates - known;
    NSMutableString *text = [NSMutableString string];

    [text appendString:updates == 1 ? @"1 update is ready for this computer."
        : F(@"%@ updates are ready for this computer.", N(updates))];
    if ([apps count]) {
        [text appendFormat:@"\n\n%@", namesInWords(apps, 4, @"more apps")];
        if (behind) [text appendFormat:@", and %@ system %@ that %@ behind them.", N(behind),
            behind == 1 ? @"component" : @"components", behind == 1 ? @"works" : @"work"];
        else [text appendString:@"."];
    } else {
        [text appendString:updates == 1 ? @"\n\nIt is a system component that works behind your apps."
            : @"\n\nThey are system components that work behind your apps."];
    }

    [text appendString:@"\n"];
    if (added) [text appendFormat:@"\n%@ new %@ that the updates need %@ installed with them.", N(added),
        added == 1 ? @"component" : @"components", added == 1 ? @"is" : @"are"];
    [text appendString:@"\nNothing is removed."];
    if ([kept count]) {
        BOOL one = [kept count] == 1;
        [text appendFormat:@"\n%@ %@ not included, because installing %@ would remove other software. Open %@ in Updates to review it by itself.",
            namesInWords(kept, 3, @"more"), one ? @"is" : @"are", one ? @"it" : @"them", one ? @"it" : @"each"];
    }

    // What finishing will take. The restart itself is offered by the shell's
    // Updates notice afterwards, never by Store.
    BOOL kernel = batchHasPrefix([preview toUpgrade], @"linux-image-") || batchHasPrefix([preview toInstall], @"linux-image-");
    BOOL desktop = batchHasPrefix([preview toUpgrade], @"lumenstep-");
    if (kernel) [text appendString:@"\n\nThis includes the core of the system. Restart afterwards to start using it. Nothing restarts by itself."];
    else if (restartIsWaiting()) [text appendString:@"\n\nA restart is already waiting to finish earlier updates. Nothing restarts by itself."];
    if (desktop) [text appendFormat:@"\n\nLumenStep itself is updated. %@",
        kernel ? @"The restart finishes that too." : @"Log out and back in afterwards to finish."];

    NSString *sizes = batchSizes(preview);
    if ([sizes length]) [text appendFormat:@"\n\n%@", sizes];
    if (getenv("LUMEN_STORE_TEST")) NSLog(@"Store: update-all review <%@>",
        [[text componentsSeparatedByString:@"\n"] componentsJoinedByString:@" | "]);
    return text;
}

// Every package and its versions, for the person who asks to see them all.
- (NSString *)updateAllDocument:(StoreTransactionPreview *)preview {
    NSMutableString *text = [NSMutableString stringWithString:@"Updates"];
    for (NSString *entry in [preview toUpgrade])
        [text appendFormat:@"\n%@   %@ → %@", batchEntryName(entry),
            batchEntryVersion(entry, '[', ']'), batchEntryVersion(entry, '(', ')')];
    if ([[preview toInstall] count]) {
        [text appendString:@"\n\nNew, needed by the updates"];
        for (NSString *entry in [preview toInstall])
            [text appendFormat:@"\n%@   %@", batchEntryName(entry), batchEntryVersion(entry, '(', ')')];
    }
    return text;
}

// A plan that cannot be offered. A removal is where Update All stops and says
// so in the window. Nothing to do is said in the footer and is no failure.
- (BOOL)explainUpdateAllStop:(StoreTransactionPreview *)preview {
    if (![self isUpdateAll:preview] || [preview isOk]) return NO;
    NSArray *blocked = [[preview batch] objectForKey:@"blocked"];
    if ([blocked count]) {
        failed = NO;
        replace(&outcome, @"Update System Software stopped: it would have removed software. Nothing was changed.");
        LMReview *sheet = [LMReview presentIn:window header:LMHeaderClass() ? LMSizeHeader : 0
            title:@"Update System Software would remove software" explanation:[preview errorMessage]
            confirm:nil target:self action:@selector(reviewed:)];
        [sheet setTextScale:scale touch:touch rightToLeft:rtl];
        if (sheet) [self layoutMainWindow];
        if (getenv("LUMEN_STORE_TEST")) NSLog(@"Store: update-all stopped removals=%lu", (unsigned long)[blocked count]);
        [self updateStatus];
        return YES;
    }
    // APT's own errors go to Activity like any other failed check.
    if ([[preview rawOutput] rangeOfString:@"\nE: "].location != NSNotFound || [[preview rawOutput] hasPrefix:@"E: "]) return NO;
    if ([[preview toUpgrade] count] || [[preview toInstall] count]) return NO;
    failed = NO;
    replace(&outcome, [preview errorMessage]);
    LMAnnounce(status, outcome);
    [self refreshCatalog:nil];
    return YES;
}

// What the run should leave installed: "name version" per update, kept in the
// recovery record so the result can be checked even if Store was closed. A
// new package an update needs is not counted: it arrives with that update.
- (NSString *)updateAllTargets:(StoreTransactionPreview *)preview {
    NSMutableString *targets = [NSMutableString string];
    for (NSString *entry in [preview toUpgrade])
        [targets appendFormat:@"%@ %@\n", batchEntryName(entry), batchEntryVersion(entry, '(', ')')];
    return targets;
}

- (NSString *)updateAllHeading {
    NSString *clock = formatElapsedClock(txStartedAt > 0 ? (LMMotionNow() - txStartedAt) : 0);
    if (cancelingAuth || cancelingWait) return F(@"Canceling · %@", clock);
    switch (txPhase) {
        case StoreTxPhaseAuthorizing: return F(@"Waiting for the password · %@", clock);
        case StoreTxPhaseWaitingLock: return F(@"Waiting for another update to finish · %@", clock);
        case StoreTxPhaseVerifying: return F(@"Checking the updates once more · %@", clock);
        case StoreTxPhaseDownloading:
            return txTotal > 0 ? F(@"Downloading updates · %ld%%", (long)txCompleted) : F(@"Downloading updates · %@", clock);
        default:
            return txTotal > 0 ? F(@"Installing updates · %ld%%", (long)txCompleted) : F(@"Installing updates · %@", clock);
    }
}

- (NSString *)updateAllSummary {
    NSString *title = cancelTooLate ? F(@"Update System Software · %@", kCancelTooLate) : @"Update System Software";
    NSInteger total = [[pending toUpgrade] count] + [[pending toInstall] count];
    NSString *clock = formatElapsedClock(txStartedAt > 0 ? (LMMotionNow() - txStartedAt) : 0);
    if (cancelingAuth || cancelingWait) return F(@"%@ · Canceling…", title);
    switch (txPhase) {
        case StoreTxPhaseAuthorizing:
            return F(@"%@ · Waiting for the administrator’s password… (%@)", title, clock);
        case StoreTxPhaseWaitingLock:
            return F(@"%@ · Waiting for another update to finish… (%@)", title, clock);
        case StoreTxPhaseVerifying:
            return F(@"%@ · Checking the updates once more…", title);
        case StoreTxPhaseDownloading:
            return txTotal > 0 ? F(@"%@ · Downloading %ld%%", title, (long)txCompleted) : F(@"%@ · Downloading…", title);
        default: {
            NSMutableString *line = [NSMutableString stringWithFormat:@"%@ · Installing", title];
            if (txTotal > 0) [line appendFormat:@" %ld%%", (long)txCompleted];
            if (total > 0) [line appendFormat:@" · %@ of %@ finished", N(MIN(txUnitsDone, total)), N(total)];
            if ([txUnit length]) [line appendFormat:@" · now %@", txUnit];
            return line;
        }
    }
}

- (NSString *)updateAllGuidance {
    if (cancelingAuth || cancelingWait) return @"Stopping before anything is changed.";
    switch (txPhase) {
        case StoreTxPhaseAuthorizing:
            return @"Type an administrator’s password in the dialog. Nothing has been changed yet, and Cancel stops here.";
        case StoreTxPhaseWaitingLock:
            return [self lockWaitGuidance:@"Update System Software starts"];
        case StoreTxPhaseVerifying:
            return @"Making sure the updates are still exactly the ones you reviewed.";
        case StoreTxPhaseDownloading:
            return @"Downloading from this computer’s software sources. You can keep working.";
        default:
            return F(@"%@You can keep working. Leave the computer on until this finishes. Closing this window does not stop it.",
                     [self cancelTooLateNote]);
    }
}

// The run is over. Nothing is said about what was installed until the
// catalog has been read again: the list and the sentence come from the same
// look at the computer.
- (void)finishUpdateAll:(StoreTransactionPreview *)preview status:(int)code output:(NSString *)output {
    BOOL commitStarted = [backend didLastTransactionStartCommit];
    replace(&diagnostic, output);
    replace(&pending, nil);
    if (!commitStarted) {
        // The helper stopped before APT was told to change anything.
        [self saveCheckpointForPreview:nil issue:nil];
        needsReload = NO;
        failed = code != STORE_STALE;
        replace(&outcome, code == STORE_STALE
            ? @"The updates changed while Store was getting ready, so nothing was installed. Choose Update System Software to review the new list."
            : F(@"Update System Software stopped before anything was changed.%@", kActivityHasReason));
        [self finishJob];
        LMAnnounce(status, outcome);
        if (failed) [self showActivity:nil];
        [self refreshCatalog:nil];
        return;
    }
    batchSettling = YES;
    batchStatus = code;
    failed = NO;
    replace(&outcome, @"Checking what was updated…");
    [self finishJob];
    [self refreshCatalog:nil];
}

// Called with a fresh catalog. Says which updates are really installed, by
// name where some are not, and clears the record. Returns NO when there is no
// Update All to settle.
- (BOOL)settleUpdateAll {
    if (![[recoveryRecord objectForKey:@"action"] isEqual:@"upgrade-all"]) { batchSettling = NO; return NO; }
    if (!batchSettling && !needsReload) return NO;
    BOOL interrupted = !batchSettling;   // found at startup: Store was closed during the run
    int code = interrupted ? 0 : batchStatus;
    batchSettling = NO;

    NSMutableArray *missing = [NSMutableArray array];
    NSUInteger total = 0, done = 0;
    BOOL desktop = NO;
    for (NSString *line in [[recoveryRecord objectForKey:@"targets"] componentsSeparatedByString:@"\n"]) {
        NSArray *pair = [line componentsSeparatedByString:@" "];
        if ([pair count] != 2) continue;
        total++;
        StorePackage *pkg = [packagesByName objectForKey:[pair firstObject]];
        if ([pkg isInstalled] && [[pkg installedVersion] isEqual:[pair lastObject]]) {
            done++;
            desktop |= [[pair firstObject] hasPrefix:@"lumenstep-"];
        } else [missing addObject:[StoreAPTBackend appNameForPackage:[pair firstObject] architecture:[pkg architecture]]
            ?: [pair firstObject]];
    }

    NSMutableString *message = [NSMutableString string];
    if (interrupted) [message appendString:@"Store was closed while Update System Software was running. "];
    if (![missing count]) {
        [message appendString:total == 1 ? @"The update was installed." : F(@"All %@ updates were installed.", N(total))];
        if (code) [message appendFormat:@" The installer reported a problem at the end.%@", kActivityHasDetails];
    } else {
        if (!done) [message appendString:total == 1 ? @"The update was not installed."
            : F(@"None of the %@ updates were installed.", N(total))];
        else [message appendFormat:@"%@ of %@ updates %@ installed. %@ %@ not.", N(done), N(total),
            done == 1 ? @"was" : @"were", namesInWords(missing, 4, @"more"), [missing count] == 1 ? @"was" : @"were"];
        [message appendString:interrupted ? @" If another update is still running, choose Reload in a moment."
            : kActivityHasReason];
    }
    // The shell's Updates notice offers the restart or the new login. Store only says it is wanted.
    if (done && restartIsWaiting()) [message appendString:@" Restart this computer when it suits you to finish."];
    else if (done && desktop) [message appendString:@" Log out and back in when it suits you to finish updating LumenStep."];

    failed = batchUnfinished = code != 0 || [missing count] > 0;
    needsReload = NO;
    if (![self saveCheckpointForPreview:nil issue:nil]) {
        [message appendString:@" Recovery status could not be saved."];
        failed = YES;
    }
    replace(&outcome, message);
    LMAnnounce(status, message);
    if (getenv("LUMEN_STORE_TEST")) NSLog(@"Store: update-all settled done=%lu total=%lu status=%d interrupted=%d said=<%@>",
        (unsigned long)done, (unsigned long)total, code, interrupted, message);
    if (failed && !interrupted) [self performSelector:@selector(showActivity:) withObject:nil afterDelay:0];
    return YES;
}

@end
