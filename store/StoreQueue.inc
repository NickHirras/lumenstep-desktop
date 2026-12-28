// SPDX-License-Identifier: GPL-2.0-or-later
// Included by StoreViews.m. Only confirmed catalog changes enter this FIFO.
// Reads (including the next review) never share a slot with a submitted write.
// Keep approvals in memory only. A restart must never replay a transaction.
@implementation StoreAppController (Queue)

- (BOOL)hasPackageWork { return [runningChanges count] != 0; }

static NSDictionary *changeForPackage(NSArray *changes, StorePackage *pkg) {
    for (NSDictionary *change in changes)
        if ([[[change objectForKey:@"package"] name] isEqual:[pkg name]]) return change;
    return nil;
}

- (NSDictionary *)runningChangeFor:(StorePackage *)pkg { return changeForPackage(runningChanges, pkg); }

- (NSString *)queuedLabelFor:(StorePackage *)pkg {
    NSDictionary *active = [self runningChangeFor:pkg];
    if (active) return [active objectForKey:@"doing"];
    return changeForPackage(waitingChanges, pkg) ? @"Queued" : nil;
}

- (BOOL)canQueuePackage:(StorePackage *)pkg {
    if (!pkg || ![self canNavigate] || needsReload || [self queuedLabelFor:pkg]) return NO;
    return [pkg edition] || (catalogLoaded && !loading && !refreshing && !catalogError && !unfinished);
}

- (BOOL)isCatalogChange:(StoreTransactionPreview *)preview {
    return [[preview action] hasSuffix:@"-pkg"] && [[preview targetName] isEqual:[detailPackage name]]
        && ![detailPackage edition] && !localPreview;
}

- (BOOL)canReviewPreview:(StoreTransactionPreview *)preview {
    if ([self isCatalogChange:preview]) return [self canQueuePackage:detailPackage];
    return [[preview action] hasPrefix:@"fwupd-"] ? [self canPlanFirmware] : [self canPlan];
}

- (void)beginPackageReview:(StorePackage *)pkg {
    [sourceErrors removeObjectForKey:F(@"review.%@", [pkg name])];
    replace(&planningPackage, pkg);
    cancelPlanning = NO;
    [self layoutMainWindow];
    LMAnnounce(status, F(@"Checking changes for %@…", [pkg displayName]));
}

- (void)endPackageReview {
    replace(&planningPackage, nil);
    cancelPlanning = NO;
    [self layoutMainWindow];
    if (queueRefresh) [self performSelector:@selector(refreshAfterQueue) withObject:nil afterDelay:0];
}

- (void)cancelPackageReview:(id)sender {
    if (!planningPackage) return;
    if ([requests objectForKey:@"review"]) [self cancelSourceReview];
    else cancelPlanning = YES; // APT will acknowledge by returning its read-only plan.
}

- (void)refreshAfterQueue {
    if (!queueRefresh || job || loading || refreshing || ![self canNavigate]) return;
    queueRefresh = NO;
    backgroundReload = YES;
    [self refreshCatalog:nil];
}

// A stable identifier on every button protects a later item from an old click
// when the first item finishes while Activity is tracking the pointer.
- (void)showQueuedActions:(StorePackage *)pkg {
    NSDictionary *waiting = changeForPackage(waitingChanges, pkg);
    if (!waiting) return;
    NSNumber *key = [waiting objectForKey:@"id"];
    [[page action:@"Cancel Queued Change" selector:@selector(cancelQueuedChange:)
             key:F(@"cancel.%@", key) icon:LMIconClose primary:NO] setTag:[key integerValue]];
}

- (void)renderWaitingChanges {
    if ([runningChanges count] > 1) {
        NSMutableArray *names = [NSMutableArray array];
        for (NSDictionary *item in runningChanges) [names addObject:[item objectForKey:@"title"]];
        [activityPage line:@"batch" text:[names componentsJoinedByString:@"\n"]];
    }
    if (![waitingChanges count]) return;
    [activityPage section:F(@"Queued · %@", N([waitingChanges count]))];
    for (NSDictionary *item in waitingChanges) {
        NSNumber *key = [item objectForKey:@"id"];
        StorePackage *pkg = [item objectForKey:@"package"];
        NSString *title = [item objectForKey:@"title"];
        NSDictionary *cancelSpec = [NSDictionary dictionaryWithObjectsAndKeys:@"Cancel", @"title",
            F(@"Cancel queued change · %@", title), @"name", @"cancelQueuedChange:", @"action", nil];
        [activityPage appCard:F(@"waiting.%@", key) icon:nil badge:pkg title:title
            body:[pkg sourceTitle] note:nil buttons:[NSArray arrayWithObject:cancelSpec] tag:[key integerValue]];
    }
}

- (void)renderChangeQueue {
    if (![changeResults count]) return;
    [activityPage section:@"Recent changes"];
    [activityPage line:@"results" text:[changeResults componentsJoinedByString:@"\n"]];
}

- (void)recordChange:(NSDictionary *)item result:(NSString *)result {
    if (!changeResults) changeResults = [NSMutableArray new];
    [changeResults insertObject:F(@"%@ · %@", [item objectForKey:@"title"], result) atIndex:0];
    if ([changeResults count] > 50) [changeResults removeLastObject];
}

- (void)cancelQueuedChange:(id)sender {
    for (NSDictionary *item in waitingChanges) {
        if ([[item objectForKey:@"id"] integerValue] != [sender tag]) continue;
        NSString *name = [[[[item objectForKey:@"package"] name] retain] autorelease];
        [self recordChange:item result:@"Canceled"];
        queueCanceled++;
        LMAnnounce(status, F(@"%@ canceled.", [item objectForKey:@"title"]));
        [waitingChanges removeObjectIdenticalTo:item];
        if (getenv("LUMEN_STORE_TEST")) NSLog(@"Store: queue-canceled target=%@ waiting=%lu", name,
            (unsigned long)[waitingChanges count]);
        [results setNeedsDisplay:YES];
        [self layoutMainWindow];
        return;
    }
}

- (void)checkNextChange:(StoreTransactionPreview *)preview {
    replace(&pending, preview);
    if (getenv("LUMEN_STORE_TEST")) NSLog(@"Store: queue-dispatch target=%@ count=%lu",
        [preview targetName], (unsigned long)[runningChanges count]);
    [backend checkTransactionAsync:preview];
}

- (void)backend:(StoreAPTBackend *)b combinedPackagePreview:(StoreTransactionPreview *)preview {
    if (!combiningChanges || !job) return;
    combiningChanges = NO;
    if ([self discardCanceled]) return;
    if (!preview) {
        // No safe union. Put the tail back in its original position, ahead of
        // anything approved while the simulation was running.
        NSRange tail = NSMakeRange(1, [runningChanges count] - 1);
        [waitingChanges insertObjects:[runningChanges subarrayWithRange:tail]
            atIndexes:[NSIndexSet indexSetWithIndexesInRange:NSMakeRange(0, tail.length)]];
        replace(&runningChanges, [NSArray arrayWithObject:[runningChanges firstObject]]);
        preview = [[runningChanges firstObject] objectForKey:@"preview"];
        [self layoutMainWindow];
    }
    [self checkNextChange:preview];
}

- (void)dispatchChanges {
    if (job || [self hasPackageWork] || ![waitingChanges count]) return;
    NSDictionary *first = [waitingChanges firstObject];
    StoreTransactionPreview *preview = [first objectForKey:@"preview"];
    NSMutableArray *plans = [NSMutableArray array];
    if (preview) {
        for (NSDictionary *item in waitingChanges) {
            StoreTransactionPreview *one = [item objectForKey:@"preview"];
            if (![[one action] isEqual:[preview action]] || [plans count] == STORE_BATCH_LIMIT) break;
            [plans addObject:one];
        }
    }
    NSRange range = NSMakeRange(0, MAX(1, [plans count]));
    replace(&runningChanges, [waitingChanges subarrayWithRange:range]);
    [waitingChanges removeObjectsInRange:range];
    [results setNeedsDisplay:YES];
    failed = NO;
    if (!preview) {
        [self startSourceChange:[first objectForKey:@"apply"]];
        return;
    }
    [self beginJob:[plans count] > 1 ? F(@"Checking %@ changes…", N([plans count])) :
        F(@"Checking %@…", [[first objectForKey:@"package"] displayName]) canStop:YES];
    if ([plans count] > 1) {
        combiningChanges = YES;
        [backend combinePackagePreviewsAsync:plans];
    } else [self checkNextChange:preview];
}

- (void)enqueuePackage:(StorePackage *)pkg preview:(StoreTransactionPreview *)preview source:(NSDictionary *)apply {
    if (getenv("LUMEN_STORE_PREVIEW") || ![self canQueuePackage:pkg]) return;
    if (!waitingChanges) waitingChanges = [NSMutableArray new];
    if (!job) queueCompleted = queueFailed = queueCanceled = 0;
    NSString *action = preview ? [preview action] : [apply objectForKey:@"action"];
    BOOL remove = [action hasPrefix:@"remove"], install = [action hasPrefix:@"install"];
    NSString *verb = remove ? @"Remove" : install ? @"Install" : @"Update";
    NSString *doing = remove ? @"Removing" : install ? @"Installing" : @"Updating";
    NSDictionary *change = [NSDictionary dictionaryWithObjectsAndKeys:
        [NSNumber numberWithUnsignedInteger:++nextChangeID], @"id", pkg, @"package",
        F(@"%@ %@", verb, [pkg displayName]), @"title", doing, @"doing",
        preview ?: (id)[[apply copy] autorelease], preview ? @"preview" : @"apply", nil];
    [waitingChanges addObject:change];
    if (getenv("LUMEN_STORE_TEST")) NSLog(@"Store: queue-added target=%@ waiting=%lu", [pkg name],
        (unsigned long)[waitingChanges count]);
    if (!job) [self dispatchChanges];
    else {
        [results setNeedsDisplay:YES];
        [self layoutMainWindow];
        LMAnnounce(status, F(@"%@ queued.", [change objectForKey:@"title"]));
    }
}

- (void)enqueuePackagePreview:(StoreTransactionPreview *)preview {
    [self enqueuePackage:detailPackage preview:preview source:nil];
}

- (void)enqueueSourceChange:(NSDictionary *)apply package:(StorePackage *)pkg {
    [self enqueuePackage:pkg preview:nil source:apply];
}

- (void)skipWaitingChanges {
    for (NSDictionary *item in waitingChanges) [self recordChange:item result:@"Skipped · Check Installed first."];
    [waitingChanges removeAllObjects];
}

- (void)finishChanges:(BOOL)success canceled:(BOOL)canceled {
    if (![self hasPackageWork]) return;
    for (NSDictionary *item in runningChanges) {
        if (success) {
            queueCompleted++;
            // Don't offer Install a second time while later jobs are running.
            // The catalog reconciles these targets and dependencies at the end.
            StoreTransactionPreview *preview = [item objectForKey:@"preview"];
            if (preview) {
                StorePackage *pkg = [packagesByName objectForKey:[preview targetName]];
                BOOL installed = ![[preview action] isEqual:@"remove-pkg"];
                [pkg setInstalled:installed];
                [pkg setUpgradable:NO];
                [pkg setInstalledVersion:installed ? [pkg version] : nil];
                if (pkg == detailPackage) replace(&launchCommand, launchArguments(pkg));
            }
        } else if (canceled) queueCanceled++;
        else queueFailed++;
        [self recordChange:item result:success ? @"Completed" : canceled ? @"Canceled" :
            outcome ?: @"Check Installed before trying again."];
    }
    replace(&runningChanges, nil);
    [results setNeedsDisplay:YES];
    // Never overwrite an uncertain transaction's recovery record.
    if (needsReload) [self skipWaitingChanges];
    if (getenv("LUMEN_STORE_TEST")) NSLog(@"Store: queue-finished success=%d waiting=%lu", success,
        (unsigned long)[waitingChanges count]);
    if ([waitingChanges count]) [self dispatchChanges];
    else {
        if (!failed && !needsReload && (success || canceled) && queueCompleted + queueFailed + queueCanceled > 1) {
            NSMutableArray *counts = [NSMutableArray arrayWithObject:F(@"%@ completed", N(queueCompleted))];
            if (queueFailed) [counts addObject:F(@"%@ failed", N(queueFailed))];
            if (queueCanceled) [counts addObject:F(@"%@ canceled", N(queueCanceled))];
            replace(&outcome, [counts componentsJoinedByString:@" · "]);
            LMAnnounce(status, outcome);
        }
        [self layoutMainWindow];
        [self refreshAfterQueue];
    }
}
- (void)queueChangeFinished:(BOOL)success { [self finishChanges:success canceled:NO]; }
- (void)queueChangeCanceled { [self finishChanges:NO canceled:YES]; }
@end
