// SPDX-License-Identifier: GPL-2.0-or-later
// Included by StoreViews.m. Catalog identity, presentation and the review
// boundary are separate. Grouping never changes an operation's provider.
static NSArray *appProviders(void) {
    return [NSArray arrayWithObjects:@"snap", @"flatpak", nil];
}
static NSMutableDictionary *appRequest(NSString *provider, NSString *op) {
    return [NSMutableDictionary dictionaryWithObjectsAndKeys:provider, @"provider", op, @"op", nil];
}
// Files, sources and permission changes keep their own exclusive review.
// A queued app always comes from the reviewed request, never the open page.
static StorePackage *sourceChangePackage(NSDictionary *request) {
    NSString *action = [request objectForKey:@"action"];
    if (![action isEqual:@"install"] && ![action isEqual:@"remove"] && ![action isEqual:@"update"]) return nil;
    return [StorePackage edition:[request objectForKey:@"item"] provider:[request objectForKey:@"provider"]];
}
static NSString *pickerKey(LMChoice *sender) {
    return [[[sender selectedItem] representedObject] firstObject];
}
static NSString *appScope(NSDictionary *item) {
    return [[item objectForKey:@"scope"] isEqual:@"user"] ? @"Just you" : @"Everyone";
}
// Stable releases and personal installations take precedence over an
// arbitrary sort by installation ID. An installed copy always comes first.
static BOOL preferEdition(StorePackage *candidate, StorePackage *current, NSString *preferred) {
    if (!current) return YES;
    if ([candidate isInstalled] != [current isInstalled]) return [candidate isInstalled];
    BOOL chosen = [[candidate provider] isEqual:preferred];
    if (chosen != [[current provider] isEqual:preferred]) return chosen;
    NSDictionary *a = [candidate edition], *b = [current edition];
    BOOL stable = [[[a objectForKey:@"channel"] lastPathComponent] isEqual:@"stable"];
    if (stable != [[[b objectForKey:@"channel"] lastPathComponent] isEqual:@"stable"]) return stable;
    BOOL personal = [[a objectForKey:@"scope"] isEqual:@"user"];
    if (personal != [[b objectForKey:@"scope"] isEqual:@"user"]) return personal;
    return [[candidate name] compare:[current name]] == NSOrderedAscending;
}
static NSComparisonResult compareApps(id a, id b, void *context) {
    NSComparisonResult order = [[a displayName] caseInsensitiveCompare:[b displayName]];
    return order ?: [[a name] compare:[b name]];
}

static NSComparisonResult compareEditions(StorePackage *a, StorePackage *b, void *context) {
    if ([a isInstalled] != [b isInstalled]) return [a isInstalled] ? NSOrderedAscending : NSOrderedDescending;
    if ([a installsSnap] != [b installsSnap]) return [a installsSnap] ? NSOrderedDescending : NSOrderedAscending;
    return compareApps(a, b, context);
}

@implementation StoreAppController (AppSources)
- (void)runSource:(NSDictionary *)request slot:(NSString *)slot {
    [[requests objectForKey:slot] stopReading];
    StoreWorker *worker = [[[StoreWorker alloc] initWithOwner:self slot:slot request:request] autorelease];
    if ([slot isEqual:@"review"] || [slot isEqual:@"apply"] || [slot isEqual:@"detail"])
        [worker setQueuePriority:NSOperationQueuePriorityHigh];
    [requests setObject:worker forKey:slot];
    [workers addOperation:worker];
}
- (void)filterSystemPackages {
    [[requests objectForKey:@"matches"] cancel];
    [requests removeObjectForKey:@"matches"];
    replace(&matches, nil); replace(&meantQuery, nil);
    if (![searchQuery length] || !allPackages || activeCategory == StoreCategorySnap ||
        activeCategory == StoreCategoryFlatpak) return;
    StoreMatches *operation = [[[StoreMatches alloc] initWithOwner:self packages:allPackages query:searchQuery] autorelease];
    [operation setQueuePriority:NSOperationQueuePriorityVeryHigh];
    [requests setObject:operation forKey:@"matches"];
    [workers addOperation:operation];
}
- (void)readSources:(BOOL)online {
    for (NSString *provider in appProviders()) {
        [self runSource:appRequest(provider, online ? @"updates" : @"catalog") slot:provider];
    }
    [self runSource:appRequest(@"apt", @"catalog") slot:@"ids"];
}
- (void)reloadApps {
    localReload = YES;
    // A local reload cannot issue an online lookup, including artwork.
    // Older network responses must not restore stale Open or Remove actions.
    for (NSString *key in [NSArray arrayWithObjects:@"detail", @"media", @"icons", @"find.snap", @"find.flatpak", nil]) {
        [[requests objectForKey:key] stopReading];
        [requests removeObjectForKey:key];
        [sourceErrors removeObjectForKey:key];
    }
    for (NSString *provider in appProviders()) {
        NSMutableDictionary *available = [NSMutableDictionary dictionary];
        for (StorePackage *pkg in [[sourceResults objectForKey:provider] allValues])
            if (![pkg isInstalled]) [available setObject:pkg forKey:[pkg name]];
        [sourceResults setObject:available forKey:provider];
    }
    if ([detailPackage edition]) {
        reloadEdition = YES;
        screenshotsFetching = NO;
        replace(&launchCommand, nil);
    }
    [self readSources:NO];
}
- (void)searchProvider:(NSString *)provider {
    NSString *slot = F(@"find.%@", provider);
    [[requests objectForKey:slot] stopReading];
    [requests removeObjectForKey:slot];
    [sourceErrors removeObjectForKey:slot];
    if (activeCategory == StoreCategoryAPT ||
        (activeCategory == StoreCategorySnap && ![provider isEqual:@"snap"]) ||
        (activeCategory == StoreCategoryFlatpak && ![provider isEqual:@"flatpak"])) return;
    if (![searchQuery length] && activeCategory != StoreCategoryDiscover &&
        activeCategory != StoreCategorySnap && activeCategory != StoreCategoryFlatpak) return;
    if (getenv("LUMEN_STORE_OFFLINE") && !strcmp(getenv("LUMEN_STORE_OFFLINE"), "1") &&
        !getenv("LUMEN_STORE_PREVIEW")) return;
    NSMutableDictionary *request = appRequest(provider, @"search");
    [request setObject:searchQuery forKey:@"query"];
    [self runSource:request slot:slot];
}
- (void)searchSources {
    localReload = submitAfterSearch = NO;
    [self filterSystemPackages];
    [sourceResults removeAllObjects];
    replace(&iconBatch, nil);
    for (NSString *provider in appProviders()) [self searchProvider:provider];
}
- (NSString *)sourceHint {
    if ([requests objectForKey:@"matches"]) return @"Searching this computer…";
    if ([requests objectForKey:@"find.snap"] || [requests objectForKey:@"find.flatpak"])
        return @"Looking for more apps…";
    if (![searchQuery length] && activeCategory == StoreCategoryUpdates &&
        ([requests objectForKey:@"snap"] || [requests objectForKey:@"flatpak"])) return @"Checking app sources…";
    NSString *provider = activeCategory == StoreCategorySnap ? @"snap" :
        activeCategory == StoreCategoryFlatpak ? @"flatpak" : nil;
    if (provider) {
        NSString *note = [sourceErrors objectForKey:F(@"find.%@", provider)] ?: [sourceErrors objectForKey:provider];
        if (note) return [self lacksSupport:provider] ? [self supportNote:provider] : note;
        if ([requests objectForKey:provider]) return @"Reading apps…";
        if (activeCategory == StoreCategoryFlatpak && ![remotes count]) return @"Add a source to find more apps";
    } else if ([searchQuery length] || activeCategory == StoreCategoryUpdates) {
        for (NSString *name in appProviders()) {
            NSString *issue = [sourceErrors objectForKey:[searchQuery length] ? F(@"find.%@", name) : name];
            if (issue && [inventory objectForKey:name]) return issue;
        }
    }
    return nil;
}

// Fall back to exact AppStream IDs where available. The short table covers
// well-known legacy IDs and catalogs missing the optional DEP-11 index.
- (NSString *)family:(StorePackage *)pkg {
    if (![pkg edition]) return [pkg name];
    static NSDictionary *legacy;
    if (!legacy) legacy = [[NSDictionary alloc] initWithObjectsAndKeys:
        @"gimp", @"org.gimp.GIMP", @"blender", @"org.blender.Blender",
        @"inkscape", @"org.inkscape.Inkscape", @"krita", @"org.kde.krita",
        @"vlc", @"org.videolan.VLC", @"firefox", @"org.mozilla.firefox",
        @"chromium-browser", @"org.chromium.Chromium", @"audacity", @"org.audacityteam.Audacity",
        @"obs-studio", @"com.obsproject.Studio", @"thunderbird", @"org.mozilla.Thunderbird",
        @"libreoffice", @"org.libreoffice.LibreOffice", @"kdenlive", @"org.kde.kdenlive", nil];
    NSString *identifier = [pkg packageID];
    if ([[pkg provider] isEqual:@"snap"]) {
        if ([identifier isEqual:@"chromium"]) return @"chromium-browser";
        if ([[legacy allValues] containsObject:identifier]) return identifier;
        identifier = [[pkg edition] objectForKey:@"commonId"];
        if (![identifier length]) return [pkg name];
        if ([identifier hasSuffix:@".desktop"]) identifier = [identifier stringByDeletingPathExtension];
    }
    return [legacy objectForKey:identifier] ?: [appIDs objectForKey:identifier] ?: F(@"app:%@", identifier);
}
- (NSDictionary *)availableApps {
    NSMutableDictionary *apps = [NSMutableDictionary dictionary];
    for (NSString *key in appProviders()) {
        NSDictionary *local = [inventory objectForKey:key], *found = [sourceResults objectForKey:key];
        if (found) [apps addEntriesFromDictionary:found];
        // Installed state and update eligibility always come from the
        // local inventory, even when an online search answers later.
        for (NSString *key in local) {
            StorePackage *pkg = [local objectForKey:key];
            if ([pkg isInstalled] || ![found objectForKey:key]) [apps setObject:pkg forKey:key];
        }
    }
    return apps;
}
- (void)findEditions {
    if (!detailPackage || [detailPackage localDebPath]) return;
    NSString *key = [self family:detailPackage];
    NSMutableArray *options = [NSMutableArray array];
    StorePackage *system = [packagesByName objectForKey:key];
    if (system && ![system installsSnap]) [options addObject:system];
    for (StorePackage *pkg in [[self availableApps] allValues])
        if ([[self family:pkg] isEqual:key] && ![[pkg name] isEqual:[detailPackage name]]) [options addObject:pkg];
    if (![options containsObject:detailPackage]) [options addObject:detailPackage];
    [options sortUsingFunction:compareEditions context:NULL];
    replace(&editions, options);
}
- (void)mergeApps:(NSMutableArray *)rows {
    NSDictionary *apps = [self availableApps];
    NSUInteger installed = appsKnown ? appInstalledCount : installedCount, updates = upgradableCount;
    NSMutableDictionary *groups = [NSMutableDictionary dictionary];
    BOOL searching = [searchQuery length] > 0;
    NSInteger mode = [filter selectedIndex];
    BOOL library = !searching && (activeCategory == StoreCategoryInstalled || activeCategory == StoreCategoryUpdates);
    for (StorePackage *pkg in [apps allValues]) {
        if ([pkg isInstalled]) installed++;
        if ([pkg isUpgradable]) updates++;
        NSString *provider = [pkg provider];
        if (activeCategory == StoreCategoryAPT ||
            (activeCategory == StoreCategorySnap && ![provider isEqual:@"snap"]) ||
            (activeCategory == StoreCategoryFlatpak && ![provider isEqual:@"flatpak"])) continue;
        if (!searching) {
            if (activeCategory == StoreCategoryDiscover) {
                if (![[sourceResults objectForKey:provider] objectForKey:[pkg name]]) continue;
            } else if (activeCategory == StoreCategoryInstalled) {
                if (![pkg isInstalled]) continue;
            } else if (activeCategory == StoreCategoryUpdates) {
                if (![pkg isUpgradable]) continue;
            } else if (activeCategory != StoreCategorySnap && activeCategory != StoreCategoryFlatpak &&
                       [pkg category] != activeCategory) continue;
        } else if (![[sourceResults objectForKey:provider] objectForKey:[pkg name]] &&
                   [[pkg displayName] rangeOfString:searchQuery options:NSCaseInsensitiveSearch].location == NSNotFound &&
                   [[pkg packageID] rangeOfString:searchQuery options:NSCaseInsensitiveSearch].location == NSNotFound) continue;
        if ((mode == 1 && ![pkg isInstalled]) || (mode == 2 && [pkg isInstalled])) continue;
        NSString *family = library ? [pkg name] : [self family:pkg];
        StorePackage *old = [groups objectForKey:family];
        if (preferEdition(pkg, old, preferredSource)) [groups setObject:pkg forKey:family];
    }
    navigation->installed = installed; navigation->updates = updates;
    [navigation setNeedsDisplay:YES];
    if (![groups count]) return;
    if (!library && activeCategory != StoreCategorySnap && activeCategory != StoreCategoryFlatpak) {
        for (NSUInteger i = 0; i < [rows count]; i++) {
            StorePackage *pkg = [rows objectAtIndex:i], *other = [groups objectForKey:[pkg name]];
            if (!other) continue;
            if ([pkg installsSnap] || (![pkg isInstalled] && ([other isInstalled] ||
                [[other provider] isEqual:preferredSource]))) [rows replaceObjectAtIndex:i withObject:other];
            [groups removeObjectForKey:[pkg name]];
        }
    }
    NSArray *extra = [[groups allValues] sortedArrayUsingFunction:compareApps context:NULL];
    NSUInteger position = 0;
    if (searching && [rows count] && [[[[rows firstObject] packageID] lowercaseString] isEqual:searchQuery]) position++;
    if (activeCategory == StoreCategoryDiscover && !searching) position = MIN(2, [rows count]);
    for (StorePackage *pkg in extra) {
        if (searching && ![[[pkg displayName] lowercaseString] hasPrefix:searchQuery] &&
            ![[[pkg packageID] lowercaseString] isEqual:searchQuery]) [rows addObject:pkg];
        else [rows insertObject:pkg atIndex:position++];
        if (!searching && activeCategory == StoreCategoryDiscover && position >= 8) break;
    }
}
- (void)loadIcons {
    NSMutableDictionary *icons = [NSMutableDictionary dictionary];
    for (StorePackage *pkg in results->items) {
        NSString *url = [pkg edition] ? [[pkg edition] objectForKey:@"icon"] : [iconPaths objectForKey:[pkg name]];
        if (localReload && ![url hasPrefix:@"/"]) continue;
        if ([url length] && ![pkg artwork]) [icons setObject:url forKey:[pkg name]];
        if ([icons count] >= 16) break;
    }
    if (![icons count] || [icons isEqual:iconBatch]) return;
    replace(&iconBatch, icons);
    NSMutableDictionary *request = appRequest(@"flatpak", @"icons");
    [request setObject:icons forKey:@"icons"];
    [self runSource:request slot:@"icons"];
}
- (void)readEdition:(StorePackage *)pkg {
    screenshotsFetching = YES;
    [self performSelector:@selector(revealScreenshotProgress:)
               withObject:[NSNumber numberWithInteger:screenshotGeneration] afterDelay:LMTimeActivityDelay / 1000.0];
    NSMutableDictionary *request = appRequest([pkg provider], @"detail");
    [request setObject:[pkg edition] forKey:@"item"];
    [self runSource:request slot:@"detail"];
}
- (void)openEdition:(StorePackage *)pkg {
    [[pkg retain] autorelease];
    [self leaveDetail];
    replace(&detailPackage, pkg);
    replace(&launchCommand, launchArguments(pkg));
    [self findEditions];
    [self readEdition:pkg];
    [self triggerPageSettle]; [self layoutMainWindow];
    [page scrollPoint:NSZeroPoint]; [window makeFirstResponder:page];
}
- (void)chooseEdition:(LMChoice *)sender {
    if (![self canNavigate]) return;
    for (StorePackage *pkg in [[editions retain] autorelease]) {
        if ([[pkg name] isEqual:pickerKey(sender)]) { [self openPackageDetail:pkg]; break; }
    }
}
- (void)revealChannels:(id)sender {
    if (![self canNavigate]) return;
    showChannels = YES; [self updatePage];
    [window makeFirstResponder:page];
}
- (void)chooseChannel:(LMChoice *)sender {
    if (![self canNavigate]) return;
    replace(&selectedChannel, pickerKey(sender));
    [self updatePage];
}
- (BOOL)canChangeSources {
    return [self canNavigate] && !needsReload && ![self hasPackageWork];
}
- (void)showEditions {
    if ([editions count] > 1) {
        NSMutableArray *titles = [NSMutableArray array], *keys = [NSMutableArray array];
        for (StorePackage *pkg in editions) {
            NSString *where = [[pkg provider] isEqual:@"flatpak"] ?
                F(@" · %@ · %@", appScope([pkg edition]), [[pkg edition] objectForKey:@"channel"] ?: @"stable") : @"";
            NSString *label = F(@"%@%@%@%@", [pkg sourceTitle], where, ![pkg installsSnap] && [[pkg version] length] ?
                F(@" · %@", [pkg edition] ? [pkg version] : [StoreValidators plainVersion:[pkg version]]) : @"", [pkg isInstalled] ? @" · Installed" : @"");
            if ([titles containsObject:label]) label = F(@"%@ (%@)", label, [pkg name]);
            [titles addObject:label]; [keys addObject:[pkg name]];
        }
        [page section:@"Get this app from"];
        [page choice:@"edition" names:titles keys:keys current:[detailPackage name]
              selector:@selector(chooseEdition:) enabled:[self canNavigate]];
    }
    NSDictionary *item = [detailPackage edition];
    if (!item) return;
    NSArray *channels = [item objectForKey:@"channels"];
    NSString *channel = selectedChannel ?: [item objectForKey:@"channel"];
    if ([channels count] > 1 && !showChannels) {
        [[page action:@"Change Release…" selector:@selector(revealChannels:) key:@"releases" icon:-1
              primary:NO] setEnabled:[self canNavigate]];
    }
    if ([channels count] > 1 && showChannels) {
        [page section:@"Release channel"];
        [page choice:@"channel" names:channels keys:channels current:channel
              selector:@selector(chooseChannel:) enabled:[self canNavigate]];
        if (![channel hasSuffix:@"stable"])
            [page line:@"preview-warning" text:@"This is a test release. Some features may not work."];
    }
    [page line:@"scope" text:[[item objectForKey:@"scope"] isEqual:@"user"] ?
        @"For your account only" : @"For everyone on this computer"];
    NSDictionary *release = selectedChannel ? [[item objectForKey:@"releases"] objectForKey:selectedChannel] : nil;
    NSString *access = [release objectForKey:@"permissions"] ?: [item objectForKey:@"permissions"];
    if (release) [page line:@"release-version" text:F(@"Selected version · %@", [release objectForKey:@"version"])];
    if ([access length]) {
        [page section:@"Access"];
        [page line:@"permissions" text:access];
    }
    for (NSDictionary *permission in [item objectForKey:@"access"]) {
        NSString *title = [[permission objectForKey:@"connected"] boolValue] ? @"Turn Off" : @"Allow";
        LMBarButton *button = [page action:F(@"%@ %@…", title, [permission objectForKey:@"label"])
            selector:@selector(changePermission:) key:F(@"access.%@", [permission objectForKey:@"id"]) icon:-1 primary:NO];
        [button setTag:[[item objectForKey:@"access"] indexOfObjectIdenticalTo:permission]];
        [button setEnabled:[self canChangeSources]];
    }
}

- (BOOL)needsSourceSetup {
    if ([searchQuery length] || detailPackage || (activeCategory != StoreCategoryFlatpak && activeCategory != StoreCategorySnap))
        return NO;
    NSString *provider = activeCategory == StoreCategoryFlatpak ? @"flatpak" : @"snap";
    if ([requests objectForKey:provider] || [requests objectForKey:F(@"find.%@", provider)] ||
        [[inventory objectForKey:provider] count] || [[sourceResults objectForKey:provider] count]) return NO;
    return (activeCategory == StoreCategoryFlatpak && ![remotes count]) || [sourceErrors objectForKey:provider] != nil;
}
- (void)showSourceSetup {
    BOOL flat = activeCategory == StoreCategoryFlatpak;
    NSString *provider = flat ? @"flatpak" : @"snap";
    BOOL missing = [self lacksSupport:provider];
    [page line:@"title" text:flat ? @"Flatpak apps" : @"Snap Store"];
    [page line:@"meta" text:missing ? [self supportNote:provider] : [sourceErrors objectForKey:provider] ?: [sourceErrors objectForKey:F(@"find.%@", provider)] ?:
        @"Flathub is a collection of apps for Linux. Add it for your account to see its apps here and in search."];
    [page beginActions];
    if (missing) {
        LMBarButton *button = [page action:flat ? @"Set Up Flatpak…" : @"Set Up Snap Store…"
            selector:@selector(installSupport:) key:@"setup" icon:LMIconDown primary:YES];
        [button setTag:flat]; [button setEnabled:[self canPlan]];
    } else if (flat && ![remotes count]) {
        [[page action:@"Add Flathub…" selector:@selector(addFlathub:) key:@"setup-flathub"
            icon:LMIconPlus primary:YES] setEnabled:[self canChangeSources]];
        [[page action:@"Open a File…" selector:@selector(openLocal:) key:@"setup-file"
            icon:LMIconFolder primary:NO] setEnabled:[self canChangeSources]];
    } else {
        [[page action:@"Try Again" selector:@selector(retrySource:) key:@"retry" icon:LMIconRefresh primary:YES]
            setEnabled:[self canNavigate]];
    }
    [page endActions];
    if (failed && [outcome length]) [page line:@"setup-error" text:outcome];
    [self renderLiveTransactionOnPage];
}
- (void)retrySource:(id)sender {
    if (![self canNavigate]) return;
    [self readSources:NO]; [self searchSources]; [self layoutMainWindow];
}
- (void)choosePreference:(LMChoice *)sender {
    if (![self canNavigate]) return;
    replace(&preferredSource, pickerKey(sender));
    [[NSUserDefaults standardUserDefaults] setObject:preferredSource forKey:@"StorePreferredSource"];
}
- (void)installSupport:(LMBarButton *)sender {
    NSString *name = [sender tag] ? @"flatpak" : @"snapd";
    if (![self canPlan]) return;
    [self beginJob:@"Checking what’s needed…" canStop:YES];
    [backend previewPackageActionAsync:@"install-pkg" packageName:name];
}
// One broken source leaves the others working. It is named wherever Store reads
// them, and App Sources says what to do about it, above everything else there.
- (StoreRepository *)sourceWithProblem:(NSDictionary *)problem {
    for (StoreRepository *repo in repositories)
        if ([repo isAtPlace:[problem objectForKey:@"place"]]) return repo;
    return nil;  // A file that APT cannot read is on no list.
}
- (BOOL)hasSourceProblem:(StoreRepository *)repo {
    for (NSDictionary *problem in sourceProblems)
        if ([repo isAtPlace:[problem objectForKey:@"place"]]) return YES;
    return NO;
}
- (NSString *)nameOfSourceProblem:(NSDictionary *)problem {
    return [[self sourceWithProblem:problem] displayName] ?: [problem objectForKey:@"name"];
}

- (NSString *)sourceProblemNote {
    NSMutableArray *names = [NSMutableArray array];
    for (NSDictionary *problem in sourceProblems) {
        NSString *name = [self nameOfSourceProblem:problem];
        if (![names containsObject:name]) [names addObject:name];
    }
    if (![names count]) return nil;
    return F(@"Not working: %@. App Sources says what to do.", [names componentsJoinedByString:@", "]);
}

// One message for everything that did not answer, however many sources that is,
// and one each for what is wrong with a source itself. The text and the button
// stay where they are while Store tries again.
- (void)showSourceProblems {
    NSMutableArray *silent = [NSMutableArray array];
    BOOL removable = NO;
    NSUInteger shown = 0;
    for (NSDictionary *problem in sourceProblems) {
        StoreRepository *repo = [self sourceWithProblem:problem];
        if ([problem objectForKey:@"unreachable"]) {
            NSString *name = [self nameOfSourceProblem:problem];
            if (![silent containsObject:name]) [silent addObject:name];
            removable |= [repo isManagedByStore];
            continue;
        }
        [page line:F(@"problem.%lu", (unsigned long)shown++) text:F(@"Not working: %@. %@ %@",
            [self nameOfSourceProblem:problem], [problem objectForKey:@"reason"],
            [repo isManagedByStore] ? @"If trying again doesn’t help, remove it below."
                                    : @"If trying again doesn’t help, ask whoever set up this computer.")];
    }
    NSString *message = nil;
    // Being offline is no fault, and does not look like one.
    if (webSilent) message = @"Store can’t reach the internet. Your apps still work. Check your connection, then try again.";
    else if ([silent count]) message = F(@"Store couldn’t reach %@. If trying again doesn’t help, %@", namesInWords(silent, 4, @"more"),
        removable && [silent count] == 1 ? @"remove it below." : @"wait a while. The fault may be at their end.");
    if (message) [page line:webSilent ? @"offline" : @"problem.network" text:message];
    if (!message && !shown) return;
    [[page action:@"Try Again" selector:@selector(checkForUpdates:) key:@"retry-sources" icon:LMIconRefresh primary:NO]
        setEnabled:[self canCheckForUpdates]];
    static NSUInteger said;
    NSUInteger messages = shown + (message != nil);
    if (getenv("LUMEN_STORE_TEST") && messages != said) NSLog(@"Store: source-messages=%lu", (unsigned long)messages);
    said = messages;
}

- (BOOL)lacksSupport:(NSString *)provider {
    return [appProviders() containsObject:provider] && [sourceErrors objectForKey:provider] &&
        ![[packagesByName objectForKey:[provider isEqual:@"flatpak"] ? @"flatpak" : @"snapd"] isInstalled];
}
- (NSString *)supportNote:(NSString *)provider {
    return F(@"%@ isn’t set up on this computer yet. It is one more place to get apps from.",
        [provider isEqual:@"flatpak"] ? @"Flatpak" : @"The Snap Store");
}
// What is said under a source's name in App Sources.
- (NSString *)stateOf:(NSString *)provider otherwise:(NSString *)about {
    if ([self lacksSupport:provider]) return [self supportNote:provider];
    // The page says once that nothing can be reached.
    return (webSilent ? nil : [sourceErrors objectForKey:provider]) ?: about;
}
// What a source still needs before it works, beside what is said about it.
- (void)offerSetupOf:(NSString *)provider {
    BOOL flat = [provider isEqual:@"flatpak"];
    if (![self lacksSupport:provider]) return;
    LMBarButton *button = [page action:flat ? @"Set Up Flatpak…" : @"Set Up Snap Store…"
        selector:@selector(installSupport:) key:F(@"setup.%@", provider) icon:LMIconDown primary:NO];
    [button setEnabled:[self canPlan]]; [button setTag:flat];
}

- (void)showSourceSettings {
    BOOL enabled = [self canChangeSources];
    [page section:@"Preferred source"];
    [page choice:@"preference" names:[NSArray arrayWithObjects:@"Automatic", @"System software", @"Snap Store", @"Flatpak", nil]
        keys:[NSArray arrayWithObjects:@"auto", @"apt", @"snap", @"flatpak", nil] current:preferredSource
        selector:@selector(choosePreference:) enabled:enabled];
    [page line:@"preference-note" text:@"When more than one source has an app, Store shows this one first, unless you already have the app. Changing it never replaces your apps."];
    [page section:@"Snap Store"];
    [page line:@"snap-status" text:[self stateOf:@"snap" otherwise:@"Apps from here usually update by themselves."]];
    [self offerSetupOf:@"snap"];
    [page section:@"Flatpak"];
    BOOL flathub = NO;
    for (NSDictionary *source in remotes) {
        if ([[source objectForKey:@"title"] isEqual:@"Flathub"]) flathub = YES;
        [page line:F(@"remote.%@", [source objectForKey:@"id"]) text:F(@"%@ · %@%@\n%@",
            [source objectForKey:@"title"], appScope(source),
            [source objectForKey:@"enabled"] && ![[source objectForKey:@"enabled"] boolValue] ? @" · Off" : @"",
            [source objectForKey:@"url"])];
        LMBarButton *button = [page action:@"Remove Source…" selector:@selector(deleteRemote:)
            key:F(@"forget.%@", [source objectForKey:@"id"]) icon:LMIconTrash primary:NO];
        [button setTag:[remotes indexOfObjectIdenticalTo:source]]; [button setEnabled:enabled];
    }
    [page line:@"flatpak-status" text:[self stateOf:@"flatpak" otherwise:
        @"Flathub has thousands of apps for Linux. You can also open a .flatpakrepo file from a source you trust."]];
    [page beginActions];
    if (!flathub) [[page action:@"Add Flathub…" selector:@selector(addFlathub:) key:@"add-flathub"
        icon:LMIconPlus primary:NO] setEnabled:enabled];
    [[page action:@"Open a File…" selector:@selector(openLocal:) key:@"file-source" icon:LMIconFolder primary:NO]
        setEnabled:enabled];
    [page endActions];
    [self offerSetupOf:@"flatpak"];
}
- (void)reviewSource:(NSMutableDictionary *)request {
    [request setObject:[request objectForKey:@"op"] forKey:@"action"];
    [request setObject:@"review" forKey:@"op"];
    StorePackage *pkg = sourceChangePackage(request);
    if (pkg) {
        if (![self canQueuePackage:pkg]) return;
        [self beginPackageReview:pkg];
    } else {
        if (![self canChangeSources]) return;
        [self beginJob:@"Checking what will change…" canStop:YES];
    }
    [self runSource:request slot:@"review"];
}
- (void)addFlathub:(id)sender {
    [self reviewSource:appRequest(@"flatpak", @"add")];
}
- (void)deleteRemote:(LMBarButton *)sender {
    if ((NSUInteger)[sender tag] >= [remotes count]) return;
    NSMutableDictionary *request = appRequest(@"flatpak", @"delete");
    [request setObject:[remotes objectAtIndex:[sender tag]] forKey:@"item"];
    [self reviewSource:request];
}
- (void)inspectFlatpak:(NSString *)path {
    NSMutableDictionary *request = appRequest(@"flatpak", @"file");
    [request setObject:path forKey:@"path"];
    [self reviewSource:request];
}
- (void)changePermission:(LMBarButton *)sender {
    NSArray *access = [[detailPackage edition] objectForKey:@"access"];
    if ((NSUInteger)[sender tag] >= [access count]) return;
    NSDictionary *entry = [access objectAtIndex:[sender tag]];
    NSMutableDictionary *request = appRequest(@"snap", [[entry objectForKey:@"connected"] boolValue] ? @"disconnect" : @"connect");
    [request setObject:[entry objectForKey:@"id"] forKey:@"permission"];
    [request setObject:[detailPackage edition] forKey:@"item"];
    [self reviewSource:request];
}
- (void)requestChange:(NSString *)action {
    NSMutableDictionary *request = appRequest([detailPackage provider], action);
    [request setObject:[detailPackage edition] forKey:@"item"];
    if (selectedChannel) [request setObject:selectedChannel forKey:@"channel"];
    [self reviewSource:request];
}
- (void)cancelSourceReview {
    [[requests objectForKey:@"review"] stopReading];
    [requests removeObjectForKey:@"review"];
    if (planningPackage) { [self endPackageReview]; return; }
    replace(&outcome, @"Canceled. Nothing changed.");
    [self finishJob];
}
- (void)startSourceChange:(NSDictionary *)apply {
    NSString *action = [apply objectForKey:@"action"];
    NSString *app = [sourceChangePackage(apply) displayName];
    NSString *title = [action isEqual:@"install"] ? F(@"Installing %@…", app) :
        [action isEqual:@"update"] ? F(@"Updating %@…", app) :
        [action isEqual:@"remove"] ? F(@"Removing %@…", app) :
        [action isEqual:@"delete"] ? @"Removing the source…" :
        [action isEqual:@"add"] ? @"Adding the source…" : @"Applying changes…";
    failed = NO;
    applying = sourceApplying = YES;
    replace(&sourceProgress, @"Checking once more…");
    [self beginJob:title canStop:NO];
    [self runSource:apply slot:@"apply"];
}
- (void)sourceReviewed:(LMReview *)sheet {
    if ([sheet confirmed] && sourceReview && !getenv("LUMEN_STORE_PREVIEW")) {
        StorePackage *pkg = sourceChangePackage(sourceReview);
        if (pkg) [self enqueueSourceChange:sourceReview package:pkg];
        else if ([self canChangeSources]) [self startSourceChange:sourceReview];
    }
    replace(&sourceReview, nil);
    [self refreshAfterQueue];
    [self layoutMainWindow];
    if (![sheet confirmed] && detailPackage) [window makeFirstResponder:page];
}
- (void)presentSourceReview:(NSDictionary *)plan request:(NSDictionary *)request {
    NSMutableDictionary *apply = [NSMutableDictionary dictionaryWithDictionary:request];
    [apply setObject:plan forKey:@"plan"];
    [apply setObject:@"apply" forKey:@"op"];
    NSString *confirm = [plan objectForKey:@"confirm"];
    LMReview *sheet = [LMReview presentIn:window header:LMHeaderClass() ? LMSizeHeader : 0
        title:[plan objectForKey:@"title"] explanation:[plan objectForKey:@"body"]
        confirm:getenv("LUMEN_STORE_PREVIEW") ? nil : confirm target:self action:@selector(sourceReviewed:)];
    if (sheet) {
        replace(&sourceReview, [NSDictionary dictionaryWithDictionary:apply]);
        [sheet offerDetails:[plan objectForKey:@"details"]];
        [sheet setConstructive:![confirm hasPrefix:@"Remove"]];
        [sheet setTextScale:scale touch:touch rightToLeft:rtl];
        [self layoutMainWindow];
    }
}
- (void)workerReply:(NSDictionary *)reply {
    NSString *slot = [reply objectForKey:@"slot"];
    if ([requests objectForKey:slot] != [reply objectForKey:@"worker"]) return;
    NSDictionary *request = [reply objectForKey:@"request"], *response = [reply objectForKey:@"response"];
    NSDictionary *apps = [reply objectForKey:@"apps"];
    NSString *op = [request objectForKey:@"op"], *provider = [request objectForKey:@"provider"];
    NSString *error = [response objectForKey:@"error"], *message = [response objectForKey:@"message"];
    if ([response objectForKey:@"progress"]) {
        if (sourceApplying && [slot isEqual:@"apply"]) {
            replace(&sourceProgress, [response objectForKey:@"progress"]);
            double fraction = [[response objectForKey:@"fraction"] doubleValue];
            txTotal = fraction < 0 ? 0 : 100;
            txCompleted = fraction < 0 ? 0 : round(fraction * 100);
            [job setProgressCompleted:txCompleted total:txTotal];
            [self updateStatus];
        }
        return;
    }
    [requests removeObjectForKey:slot];
    if (getenv("LUMEN_STORE_TEST")) NSLog(@"Store: source=%@ items=%lu error=%d", slot, (unsigned long)[apps count], !!error);
    if ([slot isEqual:@"review"]) {
        StorePackage *pkg = sourceChangePackage(request);
        if (pkg) [self endPackageReview];
        else [self finishJob];
        if (error || ![response objectForKey:@"plan"]) {
            NSString *reason = error ?: @"Couldn’t check this change. Please try again.";
            if (pkg && [self hasPackageWork]) {
                // Leave the submitted job's outcome and diagnostics alone.
                [sourceErrors setObject:reason forKey:F(@"review.%@", [pkg name])];
                [self updatePage];
                LMAnnounce(status, reason);
            } else {
                if ([request objectForKey:@"item"]) replace(&issueEdition, [detailPackage name]);
                [self recordFailure:reason details:nil];
            }
        } else if ([window isVisible]) [self presentSourceReview:[response objectForKey:@"plan"] request:request];
        return;
    }
    if ([slot isEqual:@"apply"]) {
        StorePackage *pkg = sourceChangePackage(request);
        sourceApplying = NO;
        // An abandoned worker may have submitted the change already. Check
        // inventory before letting any further approval reach the service.
        BOOL missingReply = !error && ![message length];
        if (missingReply) error = @"Couldn’t confirm the change. Reload to check what’s installed.";
        if (pkg && (missingReply || [[response objectForKey:@"uncertain"] boolValue])) needsReload = YES;
        failed = error != nil;
        if (failed && [request objectForKey:@"item"]) replace(&issueEdition, [pkg name] ?: [detailPackage name]);
        replace(&diagnostic, nil); replace(&outcome, error ?: message);
        replace(&sourceProgress, nil);
        [self finishJob];
        LMAnnounce(status, outcome);
        // Only this source changed. Don't resubmit the person's search to
        // other services or discard their saved update lists and selection.
        [self runSource:appRequest(provider, @"catalog") slot:provider];
        NSString *action = [request objectForKey:@"action"];
        if ([action isEqual:@"remove"]) {
            // A search started before removal may still report it installed.
            // Keep all other results in place while replacing that lookup.
            NSDictionary *found = [sourceResults objectForKey:provider];
            if ([[found objectForKey:[pkg name]] isInstalled]) {
                NSMutableDictionary *remaining = [[found mutableCopy] autorelease];
                [remaining removeObjectForKey:[pkg name]];
                [sourceResults setObject:remaining forKey:provider];
                [self searchProvider:provider];
            } else if ([requests objectForKey:F(@"find.%@", provider)]) [self searchProvider:provider];
        } else if ([action isEqual:@"add"] || [action isEqual:@"delete"] || [action isEqual:@"file"]) {
            [sourceResults removeObjectForKey:provider];
            [self searchProvider:provider];
        }
        if (pkg) {
            // Refresh in place. Opening the edition anew would steal focus,
            // scroll to the top and replace a different app's detail request.
            if ([[pkg name] isEqual:[detailPackage name]]) [self readEdition:detailPackage];
            [self queueChangeFinished:!failed];
        } else if ([detailPackage edition]) [self openEdition:detailPackage];
        return;
    }
    if ([slot isEqual:@"detail"]) {
        StorePackage *updated = [apps objectForKey:[detailPackage name]];
        replace(&screenshotStatus, error ?: message);
        if (updated) {
            [updated setArtwork:[detailPackage artwork]];
            replace(&detailPackage, updated);
            replace(&launchCommand, launchArguments(updated));
            [self findEditions];
        }
        NSDictionary *item = [detailPackage edition];
        if ([[item objectForKey:@"screenshots"] count] || [[item objectForKey:@"icon"] length]) {
            NSMutableDictionary *media = appRequest(provider, @"media");
            [media setObject:item forKey:@"item"];
            [self runSource:media slot:@"media"];
        } else screenshotsFetching = NO;
        [self updatePage];
        return;
    }
    if ([slot isEqual:@"media"]) {
        screenshotsFetching = NO;
        if ([[response objectForKey:@"icon"] length]) [detailPackage setArtwork:storeImage([response objectForKey:@"icon"])];
        NSMutableArray *gallery = [NSMutableArray array];
        for (NSString *bytes in [response objectForKey:@"images"]) {
            NSImage *image = storeImage(bytes);
            if (!image) continue;
            StoreScreenshot *shot = [[[StoreScreenshot alloc] init] autorelease];
            [shot setSmallImage:image]; [shot setFullImage:image];
            [gallery addObject:shot];
        }
        replace(&detailScreenshots, gallery);
        [self updatePage]; return;
    }
    if ([slot isEqual:@"icons"]) {
        NSDictionary *byName = [self availableApps];
        for (NSString *key in [response objectForKey:@"icons"]) {
            StorePackage *pkg = [byName objectForKey:key] ?: [packagesByName objectForKey:key];
            NSString *url = [pkg edition] ? [[pkg edition] objectForKey:@"icon"] : [iconPaths objectForKey:key];
            if ([url isEqual:[[request objectForKey:@"icons"] objectForKey:key]])
                [pkg setArtwork:storeImage([[response objectForKey:@"icons"] objectForKey:key])];
        }
        [results setNeedsDisplay:YES]; [page setNeedsDisplay:YES]; return;
    }
    if ([slot isEqual:@"matches"]) {
        replace(&matches, [reply objectForKey:@"rows"]);
        replace(&meantQuery, [reply objectForKey:@"meant"]);
    }
    else if ([slot isEqual:@"ids"]) {
        replace(&appIDs, [response objectForKey:@"ids"]);
        replace(&appNames, [response objectForKey:@"names"]);
        [self markApps];
        // An app may now be found by the name it gives itself.
        [self filterSystemPackages];
        replace(&iconPaths, [response objectForKey:@"paths"]);
    }
    else {
        if (error || [message length]) [sourceErrors setObject:error ?: message forKey:slot];
        else [sourceErrors removeObjectForKey:slot];
        if ([response objectForKey:@"remotes"]) replace(&remotes, [response objectForKey:@"remotes"]);
        if (apps) {
            if ([op isEqual:@"search"]) [sourceResults setObject:apps forKey:provider];
            else {
                [inventory setObject:apps forKey:provider];
                if ([[detailPackage provider] isEqual:provider] &&
                    ![requests objectForKey:@"detail"] && [self canNavigate]) {
                    StorePackage *local = [apps objectForKey:[detailPackage name]];
                    if ([detailPackage isInstalled] && ![local isInstalled]) {
                        if (reloadEdition) [self navigateBack:nil];
                        else [self readEdition:detailPackage];
                    } else if (local && ([detailPackage isInstalled] != [local isInstalled] ||
                             [detailPackage isUpgradable] != [local isUpgradable] ||
                             ![[detailPackage installedVersion] isEqual:[local installedVersion]] ||
                             reloadEdition)) {
                        [local setArtwork:[detailPackage artwork]];
                        replace(&detailPackage, local);
                        replace(&launchCommand, launchArguments(local));
                    }
                    reloadEdition = NO;
                }
            }
        }
        if ([[response objectForKey:@"interrupted"] boolValue])
            replace(&outcome, @"A change was interrupted. Check Installed before trying again.");
    }
    [self findEditions];
    [self publishResults:[results selected]];
    if (submitAfterSearch && ([slot isEqual:@"matches"] || [slot hasPrefix:@"find."]) &&
        ![requests objectForKey:@"matches"] && (results->grid.count ||
        (![requests objectForKey:@"find.snap"] && ![requests objectForKey:@"find.flatpak"]))) {
        submitAfterSearch = NO;
        if (results->grid.count && [self canNavigate] && !detailPackage && !searchTimer) [results activateRow:0];
    }
}
@end
