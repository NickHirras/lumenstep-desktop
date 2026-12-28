// SPDX-License-Identifier: GPL-2.0-or-later
// Included by StoreViews.m. The package lists on this computer: whether there
// are any, how old they are, and the download that brings them up to date.
// Reload rereads the lists already here. Check for Updates goes online for new
// ones. Neither installs anything, and neither is a reviewed transaction.

// Lists older than this are refreshed when Store opens. Debian's own daily job
// usually gets there first.
static const NSTimeInterval kListsStaleAfter = 24 * 3600;
// After an attempt, leave the network alone for this long unless asked.
static const NSTimeInterval kListsRetryAfter = 3600;

static NSString *refreshStatePath(void) {
    NSString *state = [[[NSProcessInfo processInfo] environment] objectForKey:@"XDG_STATE_HOME"];
    if (![state isAbsolutePath]) state = [NSHomeDirectory() stringByAppendingPathComponent:@".local/state"];
    return [state stringByAppendingPathComponent:@"lumenstep/store/refresh.plist"];
}

static NSDate *refreshStamp(NSString *key) {
    NSDictionary *saved = [NSDictionary dictionaryWithContentsOfFile:refreshStatePath()];
    NSDate *date = [saved isKindOfClass:[NSDictionary class]] ? [saved objectForKey:key] : nil;
    return [date isKindOfClass:[NSDate class]] ? date : nil;
}

static void setRefreshStamp(NSString *key) {
    NSString *path = refreshStatePath();
    NSMutableDictionary *saved = [NSMutableDictionary dictionary];
    for (NSString *each in [NSArray arrayWithObjects:@"attempt", @"success", nil])
        if (refreshStamp(each)) [saved setObject:refreshStamp(each) forKey:each];
    [saved setObject:[NSDate date] forKey:key];
    [[NSFileManager defaultManager] createDirectoryAtPath:[path stringByDeletingLastPathComponent]
        withIntermediateDirectories:YES
        attributes:[NSDictionary dictionaryWithObject:[NSNumber numberWithInt:0700] forKey:NSFilePosixPermissions]
        error:NULL];
    [saved writeToFile:path atomically:YES];
}

static NSString *ageText(NSDate *date) {
    NSTimeInterval age = MAX(0, -[date timeIntervalSinceNow]);
    if (age < 3600) return @"less than an hour ago";
    if (age < 86400) return (long)(age / 3600) == 1 ? @"an hour ago" : F(@"%ld hours ago", (long)(age / 3600));
    return (long)(age / 86400) == 1 ? @"yesterday" : F(@"%ld days ago", (long)(age / 86400));
}

@implementation StoreAppController (CatalogRefresh)

// With no lists the only packages Store knows are the installed ones.
- (BOOL)catalogMissing { return catalogLoaded && !listCount; }

- (BOOL)canCheckForUpdates {
    return !refreshing && !loading && !needsReload && !job && [self canNavigate] && !getenv("LUMEN_STORE_PREVIEW");
}

- (BOOL)showsCheckButton {
    // The preview has nothing to download.
    if ([searchQuery length] || !catalogLoaded || activeCategory == StoreCategoryInstalled ||
        getenv("LUMEN_STORE_PREVIEW")) return NO;
    return activeCategory == StoreCategoryUpdates || [self catalogMissing];
}

- (NSString *)missingCatalogHeading {
    if (![self catalogMissing] || (activeCategory == StoreCategoryInstalled && ![searchQuery length])) return nil;
    return refreshing ? @"Getting the list of apps…" : @"Store doesn’t have its list of apps yet";
}

- (NSString *)missingCatalogDetail {
    if (refreshing) return @"Meanwhile, Installed shows what is on this computer.";
    if (getenv("LUMEN_STORE_PREVIEW")) return @"This preview has no list of available software.";
    if ([refreshOutcome isEqual:StoreRefreshOffline])
        return @"This computer is offline. Connect, then Check for Updates.";
    if ([refreshOutcome isEqual:StoreRefreshBusy])
        return @"Another program is updating the lists. Reload in a moment.";
    if ([refreshOutcome isEqual:StoreRefreshFailed] || [refreshOutcome isEqual:StoreRefreshPartial])
        return @"Store could not reach its app sources. Activity has the details.";
    if ([refreshOutcome isEqual:StoreRefreshOK])
        return @"None of your app sources has a list. Look in App Sources.";
    return @"Choose Check for Updates to get it.";
}

// The line under a list's heading, when the lists themselves are the news.
- (NSString *)listsHint {
    if (!catalogLoaded || loading) return nil;
    BOOL searching = [searchQuery length] > 0;
    if (activeCategory == StoreCategorySnap || activeCategory == StoreCategoryFlatpak) return nil;
    if (refreshing) return listCount ? @"Checking for updates…" : @"Getting the list of apps…";
    if ([self catalogMissing]) {
        if (activeCategory == StoreCategoryInstalled && !searching) return nil;
        if ([[inventory objectForKey:@"flatpak"] count] || [[sourceResults objectForKey:@"snap"] count])
            return @"Some apps are missing. Choose Check for Updates to get the full list.";
        return results->grid.count ? @"Only what is installed is listed until Store has its list of apps."
                                   : @"Store doesn’t have its list of apps yet";
    }
    if (searching || activeCategory != StoreCategoryUpdates) return nil;
    NSString *count = !navigation->updates ? @"No listed updates" :
        F(@"%@ %@", N(navigation->updates), navigation->updates == 1 ? @"update" : @"updates");
    if (!listsRefreshed) return count;
    return F(@"%@ · %@ %@", count, [refreshOutcome isEqual:StoreRefreshOffline] ?
        @"Offline, software lists from" : @"Software lists from", ageText(listsRefreshed));
}

// The first line of a review: who the change is for and what will be asked.
- (NSString *)authorizationScopeFor:(NSString *)action {
    // Catalog previews already checked sudo on the simulation worker.
    switch ([action hasSuffix:@"-pkg"] ? [backend authorizationRoute] : [backend reviewAuthorizationRoute]) {
        case StoreAuthRoutePreview: return @"Preview only. Nothing will be changed.";
        case StoreAuthRouteRoot: return @"For everyone on this computer.";
        case StoreAuthRouteSudo:
            return @"For everyone on this computer. Your account can make this change without a password.";
        default: break;
    }
    // polkit keeps an administrator's answer for five minutes, and only for
    // software from the sources this computer already trusts.
    return [[StoreAPTBackend helperClassForAction:action] isEqual:@"sources"]
        ? @"For everyone on this computer. This change always needs an administrator’s password."
        : @"For everyone on this computer. You may need an administrator’s password.";
}

- (NSString *)idleStatus {
    switch ([backend authorizationRouteIfKnown]) {
        case StoreAuthRoutePreview: return @"Preview only. Nothing will be changed.";
        case StoreAuthRouteRoot: return @"You decide before anything is changed";
        case StoreAuthRouteSudo: return @"You decide before anything is changed";
        case StoreAuthRoutePolkit: return @"You decide before anything is changed";
        default: return @"You decide before anything is changed";
    }
}

- (NSString *)authorizationRouteName {
    switch ([backend authorizationRouteIfKnown]) {
        case StoreAuthRoutePreview: return @"preview";
        case StoreAuthRouteRoot: return @"root";
        case StoreAuthRouteSudo: return @"sudo";
        case StoreAuthRoutePolkit: return @"polkit";
        default: return @"unknown";
    }
}

- (void)revealRefreshProgress {
    if (!refreshing) return;
    refreshProgressVisible = YES;
    [self updateStatus];
}

- (void)startListRefresh:(BOOL)automatic {
    refreshing = YES;
    refreshProgressVisible = NO;
    refreshPercent = 0;
    replace(&refreshOutcome, nil);
    setRefreshStamp(@"attempt");
    [self performSelector:@selector(revealRefreshProgress) withObject:nil afterDelay:LMTimeActivityDelay / 1000.0];
    if (getenv("LUMEN_STORE_TEST")) NSLog(@"Store: list-refresh started automatic=%d lists=%lu",
        automatic, (unsigned long)listCount);
    [results setNeedsDisplay:YES];
    [self layoutMainWindow];
    [backend refreshListsAsync:automatic];
}

- (void)checkForUpdates:(id)sender {
    if (![self canCheckForUpdates]) return;
    [self readSources:YES];
    [self startListRefresh:NO];
}

// Called after each catalog load. Store goes online by itself at most once
// per run, and only when the lists are missing or old.
- (void)considerListRefresh {
    NSDictionary *lists = [backend listState];
    listCount = [[lists objectForKey:@"count"] unsignedIntegerValue];
    NSDate *seen = [lists objectForKey:@"refreshed"], *own = refreshStamp(@"success");
    if (listCount && own && (!seen || [own compare:seen] == NSOrderedDescending)) seen = own;
    replace(&listsRefreshed, seen);
    if (refreshConsidered || refreshing) return;
    // Wait for a quiet moment: nothing under review and nothing to recover.
    if (job || [LMReview activeIn:window] || needsReload || failed || catalogError) return;
    refreshConsidered = YES;
    if (getenv("LUMEN_STORE_PREVIEW")) return;
    if (listCount && listsRefreshed && -[listsRefreshed timeIntervalSinceNow] < kListsStaleAfter) return;
    NSDate *attempt = refreshStamp(@"attempt");
    if (listCount && attempt && fabs([attempt timeIntervalSinceNow]) < kListsRetryAfter) return;
    [self startListRefresh:YES];
}

- (void)backend:(StoreAPTBackend *)b didUpdateListRefresh:(NSDictionary *)info {
    if (!refreshing) return;
    NSInteger total = [[info objectForKey:@"total"] integerValue];
    refreshPercent = total > 0 ? [[info objectForKey:@"completed"] integerValue] * 100 / total : 0;
    [self updateStatus];
}

- (void)reloadAfterRefresh {
    if (loading) return;
    if ([self canNavigate]) [self refreshCatalog:nil];
    else [self performSelector:_cmd withObject:nil afterDelay:1.0];
}

- (void)backend:(StoreAPTBackend *)b didFinishListRefresh:(NSDictionary *)result {
    if (!refreshing) return;
    refreshing = refreshProgressVisible = NO;
    refreshPercent = 0;
    [NSObject cancelPreviousPerformRequestsWithTarget:self selector:@selector(revealRefreshProgress) object:nil];
    NSString *kind = [result objectForKey:@"outcome"];
    BOOL automatic = [[result objectForKey:@"automatic"] boolValue];
    replace(&refreshOutcome, kind);
    NSString *output = [result objectForKey:@"output"];
    if ([kind isEqual:StoreRefreshOK] || [kind isEqual:StoreRefreshPartial] || [kind isEqual:StoreRefreshFailed])
        replace(&sourceProblems, [StoreValidators sourceProblems:output]);
    if ([kind isEqual:StoreRefreshOffline]) {
        // Offline says nothing about any one source, and takes back what was
        // said about those that did not answer before.
        webSilent = YES;
        replace(&sourceProblems, [sourceProblems filteredArrayUsingPredicate:
            [NSPredicate predicateWithFormat:@"unreachable == nil"]]);
    } else if ([kind isEqual:StoreRefreshOK] || [kind isEqual:StoreRefreshPartial] || [kind isEqual:StoreRefreshFailed])
        webSilent = NO;
    if (getenv("LUMEN_STORE_TEST") && [sourceProblems count]) NSLog(@"Store: broken-sources %@", [self sourceProblemNote]);

    NSString *message = nil;
    BOOL problem = NO;
    if ([kind isEqual:StoreRefreshOK]) {
        setRefreshStamp(@"success");
        if (!automatic) message = @"Checked for updates just now.";
    } else if ([kind isEqual:StoreRefreshOffline]) {
        message = listCount && listsRefreshed
            ? F(@"Offline. Showing the software lists from %@.", ageText(listsRefreshed))
            : @"Offline. Connect, then choose Check for Updates to get the list of apps.";
    } else if ([kind isEqual:StoreRefreshBusy]) {
        message = @"Another program is updating the software lists. Choose Reload when it has finished.";
    } else if ([kind isEqual:StoreRefreshDenied]) {
        if (!automatic) message = @"Checking for updates was not authorized. Nothing was changed.";
    } else if ([kind isEqual:StoreRefreshPartial]) {
        problem = YES;
        message = withNote([self sourceProblemNote] ?: @"Some app sources couldn’t be reached.",
            @"The others are up to date. Nothing was installed.");
    } else if ([kind isEqual:StoreRefreshFailed]) {
        problem = YES;
        message = withNote(@"Store couldn’t read its app sources. Nothing was installed or changed.", [self sourceProblemNote]);
    }
    // A transaction waiting to be reconciled keeps the footer and Activity.
    // What Store did by itself replaces an earlier result only to report a problem.
    if (message && !needsReload && (!automatic || problem || !outcome)) {
        failed = problem;
        replace(&outcome, message);
        if (problem) replace(&diagnostic, [result objectForKey:@"output"]);
        LMAnnounce(status, message);
    }
    if (getenv("LUMEN_STORE_TEST")) NSLog(@"Store: list-refresh outcome=%@ automatic=%d status=%d",
        kind, automatic, [[result objectForKey:@"status"] intValue]);
    BOOL changed = [kind isEqual:StoreRefreshOK] || [kind isEqual:StoreRefreshPartial] ||
        [kind isEqual:StoreRefreshFailed] ||
        // A source on this computer may have had news.
        ([kind isEqual:StoreRefreshOffline] && [output rangeOfString:@"Get:"].location != NSNotFound);
    if (changed) [self reloadAfterRefresh];
    [results setNeedsDisplay:YES];
    [self layoutMainWindow];
}

@end
