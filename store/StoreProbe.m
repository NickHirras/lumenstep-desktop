// SPDX-License-Identifier: GPL-2.0-or-later
// Compiled into the offline probe only. The real backend performs read-only
// simulations. Never invoke the helper, pkexec, or a network service here.
#import "StoreViews.m"
#include <dlfcn.h>
#include <sys/wait.h>

@interface ProbeBackend : StoreAPTBackend {
    BOOL mockPolkitWaiting;
    BOOL mockAuthCanceled;
    // LUMEN_PROBE_LOCK_WAIT: the helper is waiting for another package manager
    // and listening. "late" answers a cancel as a helper that had begun does.
    StoreTransactionPreview *mockWaiting;
    BOOL mockBegun;
}
- (void)emitMockSetup:(StoreTransactionPreview *)tx;
- (void)completeFinish:(StoreTransactionPreview *)tx;
@end
@implementation ProbeBackend
- (BOOL)requiresPolkitAuthorization {
    const char *polkit = getenv("LUMEN_PROBE_POLKIT_WAIT");
    return (polkit && polkit[0] == '1') ? YES : [super requiresPolkitAuthorization];
}
- (BOOL)canCancelPendingAuthorization {
    return mockPolkitWaiting && !mockAuthCanceled;
}
- (BOOL)cancelPendingAuthorization {
    if (!mockPolkitWaiting || mockAuthCanceled) return NO;
    mockAuthCanceled = YES;
    mockPolkitWaiting = NO;
    [NSObject cancelPreviousPerformRequestsWithTarget:self];
    return YES;
}
- (BOOL)didLastTransactionStartHelper {
    const char *polkit = getenv("LUMEN_PROBE_POLKIT_WAIT");
    return (polkit && polkit[0] == '1') ? NO : YES;
}
- (BOOL)didLastTransactionStartCommit {
    const char *polkit = getenv("LUMEN_PROBE_POLKIT_WAIT");
    if (getenv("LUMEN_PROBE_LOCK_WAIT")) return mockBegun;
    return (polkit && polkit[0] == '1') ? NO : YES;
}
- (void)emitMockWaiting:(StoreTransactionPreview *)tx {
    [self performSelector:@selector(deliverTransactionUpdate:) withObject:[NSDictionary dictionaryWithObjectsAndKeys:tx, @"preview",
        [NSNumber numberWithInt:StoreTxPhaseWaitingLock], @"phase", [NSNumber numberWithBool:YES], @"helperStarted",
        [NSNumber numberWithBool:YES], @"listening", @"unattended-upgr (PID 4242)", @"lockHolder", nil]];
}
- (void)completeCanceledWait:(StoreTransactionPreview *)tx {
    [mockWaiting release];
    mockWaiting = nil;
    [delegate backend:self didFinishTransaction:tx status:STORE_CANCELLED
        output:@"Stopped before anything was changed, as asked."];
}
- (BOOL)cancelWaitingHelper {
    if (!mockWaiting) return NO;
    StoreTransactionPreview *tx = [[mockWaiting retain] autorelease];
    if (!strcmp(getenv("LUMEN_PROBE_LOCK_WAIT") ?: "", "late")) {
        // The helper had begun: the run goes on whole and says so.
        mockBegun = YES;
        [mockWaiting release];
        mockWaiting = nil;
        [self performSelector:@selector(emitMockApplyingProgress:) withObject:tx afterDelay:0.3];
        [self performSelector:@selector(complete:) withObject:tx afterDelay:3.0];
    } else [self performSelector:@selector(completeCanceledWait:) withObject:tx afterDelay:0.4];
    return YES;
}
- (BOOL)wasLastTransactionCanceledBeforeAuth {
    return mockAuthCanceled;
}
- (void)emitMockApplyingProgress:(StoreTransactionPreview *)tx {
    if ([self respondsToSelector:@selector(deliverTransactionUpdate:)]) {
        NSMutableDictionary *snap = [NSMutableDictionary dictionaryWithObjectsAndKeys:
            tx, @"preview",
            [NSNumber numberWithInt:StoreTxPhaseApplying], @"phase",
            [NSNumber numberWithBool:YES], @"helperStarted",
            [NSNumber numberWithBool:YES], @"committed",
            [NSNumber numberWithInteger:65], @"completed",
            [NSNumber numberWithInteger:100], @"total",
            [NSString stringWithFormat:@"Unpacking %@ (1.0)", [tx targetName] ?: @"package"], @"step",
            @"Selecting previously unselected package lumen-fieldwork.\n"
            @"Preparing to unpack .../fieldwork.deb ...\n"
            @"Unpacking lumen-fieldwork (1.0) ...", @"liveOutput",
            nil];
        if ([[tx action] isEqual:@"upgrade-all"]) {
            [snap setObject:[NSNumber numberWithInteger:3] forKey:@"unitsDone"];
            [snap setObject:@"lumen-sample-ledger" forKey:@"unit"];
            [snap setObject:@"Configuring lumen-sample-ledger (amd64)" forKey:@"step"];
        }
        [self performSelector:@selector(deliverTransactionUpdate:) withObject:snap];
    }
}
- (void)completeCanceledAuth:(StoreTransactionPreview *)tx {
    [delegate backend:self didFinishTransaction:tx status:126 output:@"Error executing command as another user: Request dismissed"];
}
- (void)complete:(StoreTransactionPreview *)tx {
    NSString *action = [tx action];
    if ([action isEqual:@"install-pkg"] && [[tx targetName] isEqual:@"fwupd"]) {
        const char *enable = getenv("LUMEN_PROBE_ENABLE_FWUPD");
        if (enable && enable[0]) setenv("LUMEN_STORE_FWUPDMGR", enable, 1);
        [delegate backend:self didFinishTransaction:tx status:0 output:@"Fixture installed fwupd."];
        [delegate backend:self didFinishTransaction:tx status:1 output:@"Duplicate completion"];
        return;
    }
    if ([action hasPrefix:@"fwupd-"]) {
        const char *st = getenv("LUMEN_PROBE_FWUPD_STATUS");
        int code = (st && st[0]) ? atoi(st) : 0;
        const char *stateFile = getenv("LUMEN_PROBE_FWUPD_STATE");
        if (code == 0 && stateFile && stateFile[0] && [action isEqual:@"fwupd-update"]) {
            NSString *path = [NSString stringWithUTF8String:stateFile];
            NSString *prev = [NSString stringWithContentsOfFile:path encoding:NSUTF8StringEncoding error:NULL] ?: @"";
            NSString *next = [prev stringByAppendingFormat:@"%@\n", [tx firmwareDeviceId]];
            [next writeToFile:path atomically:YES encoding:NSUTF8StringEncoding error:NULL];
        }
        NSString *out = code == 0
            ? @"Fixture applied reviewed firmware update."
            : @"Fixture firmware write failed before flashing. Device version unchanged.";
        [delegate backend:self didFinishTransaction:tx status:code output:out];
        [delegate backend:self didFinishTransaction:tx status:(code ? 0 : 1) output:@"Duplicate completion"];
        return;
    }
    [delegate backend:self didFinishTransaction:tx status:100 output:@"Fixture interrupted after unpacking. Check installed versions."];
    // A second delivery must not change the recorded result.
    [delegate backend:self didFinishTransaction:tx status:0 output:@"Duplicate completion"];
}
// Finish Installing. What is unfinished is real here, in the container the
// offline test runs in, and so is the plan of a repair. The run is a stand-in:
// it says what the helper would, and then the test's own command changes the
// container (LUMEN_PROBE_FINISH for setting up, LUMEN_PROBE_REPAIR for a
// repair, LUMEN_PROBE_INSTALL for a package file), so that the result is
// read from a real package system.
- (void)emitMockSetup:(StoreTransactionPreview *)tx {
    BOOL repair = [[tx action] isEqual:@"repair"];
    NSString *unit = [[[self unfinishedInstallation] objectForKey:@"setUp"] lastObject] ?: @"lumen-sample-needs";
    [self performSelector:@selector(deliverTransactionUpdate:) withObject:[NSDictionary dictionaryWithObjectsAndKeys:
        tx, @"preview", [NSNumber numberWithInt:StoreTxPhaseApplying], @"phase",
        [NSNumber numberWithBool:YES], @"helperStarted", [NSNumber numberWithBool:YES], @"committed",
        unit, @"unit", [NSString stringWithFormat:@"Setting up %@", unit], @"step",
        [NSString stringWithFormat:repair ? @"Unpacking %@ (1.0) ..." : @"Setting up %@ (1.0) ...", unit], @"liveOutput", nil]];
}
- (void)completeFinish:(StoreTransactionPreview *)tx {
    const char *command = getenv([[tx action] isEqual:@"repair"] ? "LUMEN_PROBE_REPAIR" :
        [[tx action] isEqual:@"install-deb"] ? "LUMEN_PROBE_INSTALL" : "LUMEN_PROBE_FINISH");
    int status = command ? system(command) : 0;
    [delegate backend:self didFinishTransaction:tx status:WIFEXITED(status) ? WEXITSTATUS(status) : 1
        output:@"The stand-in ran the test's command."];
}
- (BOOL)stopSetupStep {
    NSLog(@"mock stop setup step");
    return YES;
}
- (void)executeTransactionAsync:(StoreTransactionPreview *)tx {
    NSLog(@"mock dispatch %@",[tx action]);
    if ([[tx action] isEqual:@"finish"] || [[tx action] isEqual:@"repair"] ||
        ([[tx action] isEqual:@"install-deb"] && getenv("LUMEN_PROBE_INSTALL"))) {
        [self performSelector:@selector(emitMockSetup:) withObject:tx afterDelay:0.15];
        [self performSelector:@selector(completeFinish:) withObject:tx
                   afterDelay:atof(getenv("LUMEN_PROBE_FINISH_AFTER") ?: "1.5")];
        return;
    }
    const char *polkit = getenv("LUMEN_PROBE_POLKIT_WAIT");
    if (polkit && polkit[0] == '1') {
        mockPolkitWaiting = YES;
        mockAuthCanceled = NO;
        return;
    }
    if (getenv("LUMEN_PROBE_LOCK_WAIT")) {
        mockBegun = NO;
        mockWaiting = [tx retain];
        [self performSelector:@selector(emitMockWaiting:) withObject:tx afterDelay:0.15];
        return;
    }
    NSTimeInterval delay = ([[tx action] hasPrefix:@"fwupd-"] ||
        ([[tx action] isEqual:@"install-pkg"] && [[tx targetName] isEqual:@"fwupd"])) ? 0.6 : 3.0;
    if (delay >= 2.0) {
        [self performSelector:@selector(emitMockApplyingProgress:) withObject:tx afterDelay:0.15];
    }
    [self performSelector:@selector(complete:) withObject:tx afterDelay:delay];
}
- (void)checkTransactionAsync:(StoreTransactionPreview *)tx {
    [self performSelector:@selector(startCheck:) withObject:tx afterDelay:1];
}
// A plan that would remove software, which APT's upgrade does not propose
// today. Update All must stop at it and say so.
- (void)deliverRemovingPlan:(id)unused {
    StoreTransactionPreview *preview = [[[StoreTransactionPreview alloc] init] autorelease];
    [preview setAction:@"upgrade-all"];
    [preview setTitle:@"Update System Software"];
    [preview setToRemove:[NSArray arrayWithObject:@"lumen-sample-plugin [1.0]"]];
    [preview setBatch:[NSDictionary dictionaryWithObject:[NSArray arrayWithObject:@"lumen-sample-plugin"] forKey:@"blocked"]];
    [preview setErrorMessage:@"Updating everything at once would remove lumen-sample-plugin. Update System Software never removes software, so nothing was changed. Update apps one at a time to decide."];
    [delegate backend:self didPreparePreview:preview];
}
- (void)previewUpdateAllAsync {
    if (getenv("LUMEN_PROBE_UPDATE_REMOVES")) [self performSelector:@selector(deliverRemovingPlan:) withObject:nil afterDelay:0.2];
    else [super previewUpdateAllAsync];
}
// The probe never goes online and never starts the helper.
- (void)refreshListsAsync:(BOOL)automatic {
    NSLog(@"mock refresh automatic=%d", automatic);
    [delegate backend:self didFinishListRefresh:[NSDictionary dictionaryWithObjectsAndKeys:
        StoreRefreshSkipped, @"outcome", [NSNumber numberWithBool:automatic], @"automatic", nil]];
}
- (void)startCheck:(StoreTransactionPreview *)tx {
    [super checkTransactionAsync:tx];
}
@end

@interface ProbeController : StoreAppController
@end
@implementation ProbeController
- (StoreAPTBackend *)newBackend { return [[ProbeBackend alloc] initWithDelegate:self]; }
- (void)applicationDidFinishLaunching:(NSNotification *)note { [self startApplication]; }
- (NSApplicationTerminateReply)applicationShouldTerminate:(NSApplication *)app { return [self requestQuit]; }
- (void)backend:(StoreAPTBackend *)b didLoadCatalog:(NSDictionary *)catalog {
    [super backend:b didLoadCatalog:catalog];
    NSDictionary *packages = [catalog objectForKey:@"byName"];
    if (getenv("LUMEN_STORE_NAVIGATION_TEST")) {
        NSCAssert([searchField currentEditor] && [window firstResponder] == [searchField currentEditor],
                  @"Discover keeps search ready for typing when the catalog arrives");
        [window makeKeyAndOrderFront:nil];
        [self selectCategory:StoreCategoryDiscover];
        [navigationBack removeAllObjects]; [navigationForward removeAllObjects];
        StorePackage *candidate = nil;
        for (StorePackage *item in [packages allValues])
            if (![item edition] && [[item name] length]) { candidate = item; break; }
        NSCAssert(candidate, @"A package is available for browsing");
        [self openPackageDetail:candidate];
        NSCAssert(detailPackage == candidate && [self navigationAvailable:-1], @"Package detail has a Back destination");
        NSTextField *title = [[page valueForKey:@"controls"] objectForKey:@"title"];
        NSCAssert(title && ![title isEditable] && [title isSelectable], @"Selectable package title");
        NSPoint start = [title convertPoint:NSMakePoint(NSMidX([title bounds]), NSMidY([title bounds])) toView:nil];
        NSCAssert([window lumenBeginNavigation:-1 at:start], @"Swipe back on the package title");
        [window lumenUpdateNavigation:1];
        [window lumenEndNavigation:YES];
        NSCAssert(!detailPackage && [self navigationAvailable:1], @"Back leaves detail with Forward available");
        NSRect visible = [results visibleRect];
        start = [results convertPoint:NSMakePoint(NSMidX(visible), NSMidY(visible)) toView:nil];
        NSCAssert([window lumenBeginNavigation:1 at:start], @"Swipe forward over the catalog");
        [window lumenUpdateNavigation:1];
        [window lumenEndNavigation:YES];
        NSCAssert(detailPackage == candidate, @"Forward reopens the same package");
        [self lumenNavigate:-1 at:NSMakePoint(-1,-1)];
        [navigationBack removeAllObjects]; [navigationForward removeAllObjects];
        NSCAssert(![self navigationAvailable:-1] && ![self navigationAvailable:1], @"Root has no invented history");
        NSDictionary *priorInventory = [[[inventory objectForKey:@"flatpak"] retain] autorelease];
        StorePackage *edition = [StorePackage edition:[NSDictionary dictionaryWithObjectsAndKeys:
            @"org.example.Nav", @"id", @"org.example.Nav", @"name", @"Navigation fixture", @"title", nil] provider:@"flatpak"];
        [inventory setObject:[NSDictionary dictionaryWithObject:edition forKey:[edition name]] forKey:@"flatpak"];
        [self openPackageDetail:edition];
        [self lumenNavigate:-1 at:NSMakePoint(-1,-1)];
        NSCAssert([self navigationAvailable:1], @"Provider package has a Forward destination");
        [self lumenNavigate:1 at:NSMakePoint(-1,-1)];
        NSCAssert([[detailPackage name] isEqual:[edition name]], @"Forward restores provider package");
        [self lumenNavigate:-1 at:NSMakePoint(-1,-1)];
        if (priorInventory) [inventory setObject:priorInventory forKey:@"flatpak"];
        else [inventory removeObjectForKey:@"flatpak"];
        [navigationBack removeAllObjects]; [navigationForward removeAllObjects];
        [self selectCategory:StoreCategoryInstalled];
        NSCAssert([self navigationAvailable:-1], @"Category has a Back destination");
        [self lumenNavigate:-1 at:NSMakePoint(-1,-1)];
        NSCAssert(activeCategory == StoreCategoryDiscover && [self navigationAvailable:1], @"Back preserves Forward");
        [self lumenNavigate:1 at:NSMakePoint(-1,-1)];
        NSCAssert(activeCategory == StoreCategoryInstalled, @"Forward restores category");
        [searchField setStringValue:@"fixture"]; [self applySearchNow];
        NSCAssert([searchQuery isEqual:@"fixture"], @"Search committed");
        [self lumenNavigate:-1 at:NSMakePoint(-1,-1)];
        NSCAssert(![searchQuery length] && [self navigationAvailable:1], @"Back restores the unsearched category");
        [self lumenNavigate:1 at:NSMakePoint(-1,-1)];
        NSCAssert([searchQuery isEqual:@"fixture"], @"Forward restores search");
        [searchField setStringValue:[candidate name]]; [self applySearchNow];
        NSDate *deadline = [NSDate dateWithTimeIntervalSinceNow:10];
        while ([requests objectForKey:@"matches"] && [deadline timeIntervalSinceNow] > 0)
            [[NSRunLoop currentRunLoop] runUntilDate:[NSDate dateWithTimeIntervalSinceNow:.02]];
        NSCAssert(![requests objectForKey:@"matches"] && results->grid.count, @"Search returns fixture package");
        NSCAssert([results selectRow:0], @"Search result selected");
        NSString *priorSelection = [[[results selected] copy] autorelease];
        [self openPackageDetail:candidate];
        [self lumenNavigate:-1 at:NSMakePoint(-1,-1)];
        deadline = [NSDate dateWithTimeIntervalSinceNow:10];
        while (navigationPending && [deadline timeIntervalSinceNow] > 0)
            [[NSRunLoop currentRunLoop] runUntilDate:[NSDate dateWithTimeIntervalSinceNow:.02]];
        NSCAssert(!navigationPending && [[results selected] isEqual:priorSelection], @"Returning to search restores the selected result after asynchronous loading");
        [self lumenNavigate:-1 at:NSMakePoint(-1,-1)];
        [self selectCategory:StoreCategoryUpdates];
        NSCAssert(![self navigationAvailable:1], @"A new visit drops Forward");
        editingRepo = YES;
        NSCAssert(![self navigationAvailable:-1], @"Repository editor cannot be replayed");
        editingRepo = NO;
        [LMReview presentIn:window header:0 title:@"Review" explanation:@"A test question" confirm:@"Continue" target:nil action:NULL];
        NSCAssert(![self navigationAvailable:-1], @"A review blocks navigation");
        [LMReview cancelActiveIn:window];
        [self selectCategory:StoreCategoryDiscover];
        [navigationBack removeAllObjects]; [navigationForward removeAllObjects];
        NSLog(@"Store navigation regression passed");
        exit(0);
    }
    for (NSString *name in [NSArray arrayWithObjects:@"firefox", @"chromium-browser", @"thunderbird", nil]) {
        StorePackage *app = [packages objectForKey:name];
        if (app && [[app version] rangeOfString:@"1snap1"].length)
            NSCAssert([app installsSnap], @"Ubuntu app installer requires snapd and names its destination");
    }
    NSCAssert(![[packages objectForKey:@"firefox-locale-af"] installsSnap] &&
              ![[packages objectForKey:@"gnome-software-plugin-snap"] installsSnap],
              @"A translation or a tool that supports Snap is not the app installer");
    NSCAssert(fcntl(0, F_GETFD) >= 0 && fcntl(1, F_GETFD) >= 0 && fcntl(2, F_GETFD) >= 0,
              @"Standard descriptors 0..2 guaranteed open before GNUstep thread pipe");

    // A picture from outside is measured before it is decoded.
    NSBitmapImageRep *drawn = [[[NSBitmapImageRep alloc] initWithBitmapDataPlanes:NULL pixelsWide:40 pixelsHigh:30
        bitsPerSample:8 samplesPerPixel:3 hasAlpha:NO isPlanar:NO colorSpaceName:NSDeviceRGBColorSpace
        bytesPerRow:0 bitsPerPixel:0] autorelease];
    NSMutableData *png = [[[drawn representationUsingType:NSPNGFileType properties:nil] mutableCopy] autorelease];
    NSData *jpeg = [drawn representationUsingType:NSJPEGFileType properties:nil];
    NSCAssert(StoreBoundedImage(png) && StoreBoundedImage(jpeg), @"Ordinary pictures are shown");
    [png replaceBytesInRange:NSMakeRange(16, 8) withBytes:"\x00\x00\xff\xff\x00\x00\xff\xff"];
    NSCAssert(!StoreBoundedImage(png) && !StoreBoundedImage([NSData dataWithBytes:"\xff\xd8\xff" length:3]) &&
              !StoreBoundedImage([@"<svg width='9' height='9'/>" dataUsingEncoding:NSUTF8StringEncoding]) &&
              !StoreBoundedImage(nil), @"A huge, cut-off or unknown picture is not decoded");

    // Each action reaches the helper under one class, and so under one polkit action.
    NSCAssert([[StoreAPTBackend helperClassForAction:@"refresh"] isEqual:@"catalog"] &&
              [[StoreAPTBackend helperClassForAction:@"install-pkg"] isEqual:@"packages"] &&
              [[StoreAPTBackend helperClassForAction:@"remove-pkg"] isEqual:@"packages"] &&
              [[StoreAPTBackend helperClassForAction:@"upgrade-pkg"] isEqual:@"packages"] &&
              [[StoreAPTBackend helperClassForAction:@"upgrade-all"] isEqual:@"packages"] &&
              [[StoreAPTBackend helperClassForAction:@"finish"] isEqual:@"packages"] &&
              [[StoreAPTBackend helperClassForAction:@"repair"] isEqual:@"packages"] &&
              [[StoreAPTBackend helperClassForAction:@"fwupd-update-all"] isEqual:@"firmware"] &&
              [[StoreAPTBackend helperClassForAction:@"install-deb"] isEqual:@"sources"] &&
              [[StoreAPTBackend helperClassForAction:@"add-repo"] isEqual:@"sources"] &&
              [[StoreAPTBackend helperClassForAction:@"remove-repo"] isEqual:@"sources"] &&
              ![StoreAPTBackend helperClassForAction:@"check-policy"], @"Helper classes");
    // What a refresh amounted to is read from APT's own words.
    NSString *unresolved = @"Ign:1 http://deb.debian.org/debian trixie InRelease\n"
        @"Err:1 http://deb.debian.org/debian trixie InRelease\n  Temporary failure resolving 'deb.debian.org'\n"
        @"E: Failed to fetch http://deb.debian.org/debian/dists/trixie/InRelease  Temporary failure resolving 'deb.debian.org'\n"
        @"E: Some index files failed to download. They have been ignored, or old ones used instead.\n";
    NSString *oneReached = [@"Hit:2 https://security.debian.org trixie-security InRelease\n" stringByAppendingString:unresolved];
    NSString *unsignedSource = @"Get:1 file:/srv/archive trixie InRelease\nIgn:1 file:/srv/archive trixie InRelease\n"
        @"E: The repository 'file:/srv/archive trixie Release' is not signed.\n";
    // A folder on this computer answers without a network, and says nothing about one.
    NSString *folderReached = [@"Get:2 file:/srv/archive trixie InRelease\n" stringByAppendingString:unresolved];
    NSCAssert([[StoreAPTBackend refreshOutcomeForStatus:100 helperStarted:YES output:folderReached] isEqual:StoreRefreshOffline],
              @"A folder is not the internet");
    NSCAssert([[StoreAPTBackend refreshOutcomeForStatus:0 helperStarted:YES output:unresolved] isEqual:StoreRefreshOK] &&
              [[StoreAPTBackend refreshOutcomeForStatus:126 helperStarted:NO output:@""] isEqual:StoreRefreshDenied] &&
              [[StoreAPTBackend refreshOutcomeForStatus:100 helperStarted:YES output:unresolved] isEqual:StoreRefreshOffline] &&
              [[StoreAPTBackend refreshOutcomeForStatus:100 helperStarted:YES output:oneReached] isEqual:StoreRefreshPartial] &&
              [[StoreAPTBackend refreshOutcomeForStatus:100 helperStarted:YES output:unsignedSource] isEqual:StoreRefreshFailed] &&
              [[StoreAPTBackend refreshOutcomeForStatus:100 helperStarted:YES output:
                  [oneReached stringByAppendingString:unsignedSource]] isEqual:StoreRefreshFailed] &&
              [[StoreAPTBackend refreshOutcomeForStatus:100 helperStarted:YES output:
                  @"E: Could not get lock /var/lib/apt/lists/lock. It is held by process 41 (apt-get)\n"] isEqual:StoreRefreshBusy] &&
              [[StoreAPTBackend refreshOutcomeForStatus:100 helperStarted:YES output:@""] isEqual:StoreRefreshFailed],
              @"Refresh outcomes");
    // The probe runs as root in its container. The preview has no way to the
    // helper at all, and sudo is only ever asked without a prompt (-n) and
    // without counting a password typed earlier (-k).
    NSArray *refresh = [NSArray arrayWithObjects:@"catalog", @"refresh", nil];
    NSCAssert([b authorizationRoute] == StoreAuthRouteRoot &&
              ![b helperCommand:refresh route:StoreAuthRoutePreview] &&
              ![b helperCommand:refresh route:StoreAuthRouteUnknown] &&
              [[[b helperCommand:refresh route:StoreAuthRouteRoot] componentsJoinedByString:@" "]
                  isEqual:@"/usr/libexec/lumen-store-helper catalog refresh"] &&
              [[[b helperCommand:refresh route:StoreAuthRouteSudo] componentsJoinedByString:@" "]
                  isEqual:@"/usr/bin/sudo -k -n -- /usr/libexec/lumen-store-helper catalog refresh"],
              @"Routes to the helper");

    // Verify telemetry parser handles stages, lock contention, APT Status-Fd and fwupd progress.
    NSMutableDictionary *tState = [NSMutableDictionary dictionary];
    NSCAssert([StoreAPTBackend parseTelemetryLine:@"@@LUMEN_STORE:STAGE:verifying\n" intoState:tState], @"Stage marker hidden");
    NSCAssert([[tState objectForKey:@"phase"] intValue] == StoreTxPhaseVerifying &&
              [[tState objectForKey:@"helperStarted"] boolValue], @"Verifying state");
    NSCAssert([StoreAPTBackend parseTelemetryLine:@"@@LUMEN_STORE:LOCK:4242:apt-get\n" intoState:tState], @"Lock marker hidden");
    NSCAssert([[tState objectForKey:@"phase"] intValue] == StoreTxPhaseWaitingLock &&
              [[tState objectForKey:@"lockHolder"] isEqual:@"apt-get (PID 4242)"], @"Lock holder parsed");
    NSCAssert([StoreAPTBackend parseTelemetryLine:@"@@LUMEN_STORE:APT_STATUS:dlstatus:1:42.4:Retrieving file 3 of 8\n" intoState:tState],
              @"APT dlstatus hidden");
    NSCAssert([[tState objectForKey:@"phase"] intValue] == StoreTxPhaseDownloading &&
              [[tState objectForKey:@"completed"] integerValue] == 42 &&
              [[tState objectForKey:@"total"] integerValue] == 100 &&
              [[tState objectForKey:@"step"] isEqual:@"Retrieving file 3 of 8"], @"Download telemetry");
    NSCAssert([StoreAPTBackend parseTelemetryLine:@"@@LUMEN_STORE:APT_STATUS:pmstatus:gjs:87.6:Configuring gjs (1.90.1-1)\n" intoState:tState],
              @"APT pmstatus hidden");
    NSCAssert([[tState objectForKey:@"phase"] intValue] == StoreTxPhaseApplying &&
              [[tState objectForKey:@"completed"] integerValue] == 88 &&
              [[tState objectForKey:@"step"] isEqual:@"Configuring gjs (1.90.1-1)"], @"Apply telemetry");
    // One "Installed" per package is what "3 of 12 finished" counts.
    NSCAssert([[tState objectForKey:@"unit"] isEqual:@"gjs"] && ![tState objectForKey:@"unitsDone"], @"Package under way");
    [StoreAPTBackend parseTelemetryLine:@"@@LUMEN_STORE:APT_STATUS:pmstatus:gjs:90.0:Installed gjs (amd64)\n" intoState:tState];
    [StoreAPTBackend parseTelemetryLine:@"@@LUMEN_STORE:APT_STATUS:pmstatus:dpkg-exec:90.0:Running dpkg\n" intoState:tState];
    [StoreAPTBackend parseTelemetryLine:@"@@LUMEN_STORE:APT_STATUS:pmstatus:mutter:95.0:Installed mutter (amd64)\n" intoState:tState];
    NSCAssert([[tState objectForKey:@"unitsDone"] integerValue] == 2 && [[tState objectForKey:@"unit"] isEqual:@"dpkg-exec"],
              @"Packages finished");
    // A helper that listens can be cancelled until it says it has begun.
    NSMutableDictionary *wState = [NSMutableDictionary dictionary];
    NSCAssert([StoreAPTBackend parseTelemetryLine:@"@@LUMEN_STORE:CANCEL:listening\n" intoState:wState] &&
              [[wState objectForKey:@"listening"] boolValue], @"Cancel line announced");
    [StoreAPTBackend parseTelemetryLine:@"@@LUMEN_STORE:LOCK:4242:unattended-upgr\n" intoState:wState];
    NSCAssert([[wState objectForKey:@"listening"] boolValue] && ![[wState objectForKey:@"committed"] boolValue],
              @"Listening while it waits");
    [StoreAPTBackend parseTelemetryLine:@"@@LUMEN_STORE:STAGE:committing\n" intoState:wState];
    NSCAssert(![wState objectForKey:@"listening"] && [[wState objectForKey:@"committed"] boolValue],
              @"No cancel once it has begun");
    // A plan of any length is named by 64 characters.
    char planDigest[65];
    store_plan_digest("Inst a (1)\nNotice\nConf a (1)", 28, planDigest);
    NSCAssert(!strcmp(planDigest, "0c2d93f55cbbac0bfd00b45ad8a509aa0959a54fb1c0ce2fd26d250068e1a220"), @"Plan digest");
    NSCAssert(![StoreAPTBackend parseTelemetryLine:@"Waiting for cache lock: Could not get lock /var/lib/dpkg/lock-frontend. It is held by process 9102 (apt-get)\n"
                                         intoState:tState], @"Human lock line kept in log");
    NSCAssert([[tState objectForKey:@"phase"] intValue] == StoreTxPhaseWaitingLock &&
              [[tState objectForKey:@"lockHolder"] rangeOfString:@"9102"].location != NSNotFound, @"Human lock parsed");

    NSCAssert([[navigation lumenAccessibilityItemIDs] count]==categoryCount,@"Navigation snapshot");
    NSCAssert([[navigation lumenAccessibilityLabelAtIndex:1] hasPrefix:@"Installed"],@"Installed name");
    NSCAssert([[navigation lumenAccessibilityLabelAtIndex:3] hasPrefix:@"Devices"],@"Device updates name");
    NSCAssert(LMHeaderLeadingInset() == 48 && (LMHeaderControlsInset() + LMSizeDragMin) == 164, @"48-unit header reservations");
    NSCAssert([back isOutlined] && [reload isOutlined] && [activityButton isOutlined] &&
              [cancel isOutlined] && ![cancel isDestructive], @"Cancel stops a check and is never red");
    // The walk through Discover, unless Store was opened on a package's own page.
    if (activeCategory==StoreCategoryDiscover && !detailPackage) {
        NSCAssert([results lumenAccessibilityFocusAtIndex:2],@"Third package accessible");
        NSCAssert([results selectRow:2],@"Third package selectable");
        NSString *key = [results selected];
        [window setContentSize:NSMakeSize(320,600)];
        [self appearanceChanged:nil];
        NSCAssert([[results selected] isEqual:key],@"Compact selection");
        [window setContentSize:NSMakeSize(1100,760)];
        NSCAssert([[results selected] isEqual:key],@"Expanded selection");

        // Verify live currentEditor sync across GSThemeDidActivateNotification Light <-> Dark switch.
        [searchField selectText:nil];
        NSText *editor = [searchField currentEditor];
        NSCAssert(editor != nil, @"Active LMBarField editor");
        const char *rtDir = getenv("XDG_RUNTIME_DIR");
        if (rtDir && !strcmp(rtDir, "/tmp")) {
            NSString *apFile = @"/tmp/lumen-appearance";
            NSString *prevAp = [NSString stringWithContentsOfFile:apFile encoding:NSUTF8StringEncoding error:NULL];
            [@"dark 4263EB 1\n" writeToFile:apFile atomically:YES encoding:NSUTF8StringEncoding error:NULL];
            [[NSNotificationCenter defaultCenter] postNotificationName:GSThemeDidActivateNotification object:nil];
            NSCAssert(LMIsDark() && [[editor textColor] isEqual:[searchField textColor]], @"Live dark editor sync");
            if (prevAp) [prevAp writeToFile:apFile atomically:YES encoding:NSUTF8StringEncoding error:NULL];
            else [[NSFileManager defaultManager] removeItemAtPath:apFile error:NULL];
            [[NSNotificationCenter defaultCenter] postNotificationName:GSThemeDidActivateNotification object:nil];
            NSCAssert(!LMIsDark() && [[editor textColor] isEqual:[searchField textColor]], @"Live light editor sync");
        }
        [window makeFirstResponder:results];

        // Verify 0 ms instant settle with zero overshoot under LMReducedMotion().
        NSUserDefaults *ud = [NSUserDefaults standardUserDefaults];
        [ud setBool:YES forKey:@"LumenReducedMotion"];
        NSCAssert(LMReducedMotion(), @"Reduced motion active");
        [self triggerPageSettle];
        NSCAssert(![pageTransition isRunning] && pageProgress == 1.0, @"0 ms transition settle");
        [filter setSelectedIndex:1];
        [filter displayIfNeeded];
        NSCAssert(![filter isMarkAnimating], @"0 ms segment mark settle");
        [filter setSelectedIndex:0];
        [filter displayIfNeeded];
        NSCAssert(![filter isMarkAnimating], @"0 ms segment mark return");
        [ud removeObjectForKey:@"LumenReducedMotion"];

        // Verify Debian Screenshots loading state uses inline LMLoadingIndicator rather than a wide LMProgress bar.
        if ([featuredPackages count]) {
            StorePackage *samplePkg = [featuredPackages firstObject];
            [self openPackageDetail:samplePkg];
            screenshotsFetching = YES;
            screenshotProgressVisible = YES;
            [self updatePage];
            BOOL foundLoader = NO, foundInlineBar = NO;
            for (NSView *sub in [page subviews]) {
                if ([sub isKindOfClass:[LMLoadingIndicator class]] && ![sub isHidden]) foundLoader = YES;
                if ([sub isKindOfClass:[LMProgress class]] && ![sub isHidden]) foundInlineBar = YES;
            }
            NSCAssert(foundLoader && !foundInlineBar, @"Debian Screenshots loading uses inline LMLoadingIndicator");

            // Verify StoreShotButton behind LMReview stays unhovered and never paints over the sheet card.
            NSImage *redImg = [[[NSImage alloc] initWithSize:NSMakeSize(240, 150)] autorelease];
            [redImg lockFocus];
            [[NSColor colorWithCalibratedRed:1.0 green:0.0 blue:0.0 alpha:1.0] setFill];
            NSRectFill(NSMakeRect(0, 0, 240, 150));
            [redImg unlockFocus];
            NSMutableArray *fakeShots = [NSMutableArray array];
            for (int si = 0; si < 3; si++) {
                StoreScreenshot *ss = [[[StoreScreenshot alloc] init] autorelease];
                [ss setSmallImage:redImg];
                [fakeShots addObject:ss];
            }
            NSArray *prevShots = detailScreenshots;
            detailScreenshots = [fakeShots retain];
            screenshotsFetching = NO;
            screenshotProgressVisible = NO;
            [self updatePage];
            [window displayIfNeeded];
            StoreShotButton *coveredShot = nil;
            NSRect wb = [[window contentView] bounds];
            NSRect cardZone = NSMakeRect(floor((NSWidth(wb) - 420.0) * 0.5) + 40.0, 90.0, 340.0, 180.0);
            for (NSView *sub in [page subviews]) {
                if (![sub isKindOfClass:[StoreShotButton class]] || [sub isHidden]) continue;
                NSRect shotInWin = [[window contentView] convertRect:[sub bounds] fromView:sub];
                if (NSIntersectsRect(shotInWin, cardZone)) { coveredShot = (StoreShotButton *)sub; break; }
            }
            if (!coveredShot) {
                for (NSView *sub in [page subviews]) {
                    if ([sub isKindOfClass:[StoreShotButton class]] && ![sub isHidden]) {
                        [page scrollPoint:NSMakePoint(0, MAX(0, NSMinY([sub frame]) - 120.0))];
                        [window displayIfNeeded];
                        coveredShot = (StoreShotButton *)sub;
                        break;
                    }
                }
            }
            NSCAssert(coveredShot != nil, @"StoreShotButton present for occlusion regression test");
            LMReview *occSheet = [LMReview presentIn:window header:LMHeaderClass() ? LMSizeHeader : 0
                title:@"Install test" explanation:@"Confirm screenshot stays behind modal."
                confirm:@"Install" target:self action:@selector(reviewed:)];
            [occSheet setTextScale:scale touch:touch rightToLeft:rtl];
            [self layoutMainWindow];
            [window displayIfNeeded];
            NSRect shotWin = [[window contentView] convertRect:[coveredShot bounds] fromView:coveredShot];
            NSRect overlap = NSIntersectionRect(shotWin, cardZone);
            if (NSIsEmptyRect(overlap)) overlap = shotWin;
            NSPoint sweepPt = NSMakePoint(NSMidX(overlap), NSMidY(overlap));
            [window sendEvent:[NSEvent mouseEventWithType:NSMouseMoved location:sweepPt
                modifierFlags:0 timestamp:[[NSProcessInfo processInfo] systemUptime]
                windowNumber:[window windowNumber] context:nil eventNumber:99 clickCount:0 pressure:0]];
            [coveredShot setNeedsDisplay:YES];
            [window displayIfNeeded];
            [coveredShot display];
            NSCAssert(![coveredShot isHovered], @"Covered StoreShotButton must stay unhovered behind LMReview");
            NSPoint samplePt = [[window contentView] convertPoint:sweepPt fromView:nil];
            NSView *hitView = [[window contentView] hitTest:samplePt];
            NSCAssert(hitView != nil && [hitView isDescendantOf:occSheet], @"Pointer over overlap hits LMReview");
            if (NSIntersectsRect(shotWin, cardZone)) {
                [[window contentView] lockFocus];
                NSBitmapImageRep *rep = [[NSBitmapImageRep alloc] initWithFocusedViewRect:
                    NSMakeRect(floor(samplePt.x) - 1, floor(samplePt.y) - 1, 3, 3)];
                [[window contentView] unlockFocus];
                NSUInteger px[4] = {0, 0, 0, 0};
                [rep getPixel:px atX:1 y:1];
                [rep release];
                NSCAssert(!(px[0] > 200 && px[1] < 80 && px[2] < 80),
                          @"Red StoreShotButton bled through LMReview card (rgb=%lu,%lu,%lu)",
                          (unsigned long)px[0], (unsigned long)px[1], (unsigned long)px[2]);
            }
            [LMReview cancelActiveIn:window];
            [detailScreenshots release];
            detailScreenshots = prevShots;
            [page scrollPoint:NSZeroPoint];
            [self navigateBack:nil];
        }

        // Verify Firmware device check wait also uses inline LMLoadingIndicator rather than LMProgress.
        BOOL prevFwLoaded = firmwareLoaded, prevFwLoading = firmwareLoading, prevFwProg = firmwareProgressVisible;
        [self selectCategory:StoreCategoryFirmware];
        firmwareLoaded = NO;
        firmwareLoading = YES;
        firmwareProgressVisible = YES;
        [self updatePage];
        BOOL foundFwLoader = NO, foundFwInlineBar = NO;
        for (NSView *sub in [page subviews]) {
            if ([sub isKindOfClass:[LMLoadingIndicator class]] && ![sub isHidden]) foundFwLoader = YES;
            if ([sub isKindOfClass:[LMProgress class]] && ![sub isHidden]) foundFwInlineBar = YES;
        }
        NSCAssert(foundFwLoader && !foundFwInlineBar, @"Firmware device check uses inline LMLoadingIndicator");
        firmwareLoaded = prevFwLoaded;
        firmwareLoading = prevFwLoading;
        firmwareProgressVisible = prevFwProg;
        [self selectCategory:StoreCategoryDiscover];
    }
    // Update All is there to be reached by Tab whenever it is shown, and it is
    // shown only where there is more than one update to install.
    NSCAssert(([updateAllButton isHidden] || [self showsUpdateAllButton]) &&
              ([heading isHidden] || [updateAllButton isHidden] == ![self showsUpdateAllButton]) &&
              [self showsUpdateAllButton] == (activeCategory == StoreCategoryUpdates && batchCount > 1 && ![searchQuery length] &&
                                              ![self showsFinishOffer]),
              @"Update All is absent unless it has work");
    // Finish Installing has that place while an installation is unfinished,
    // and is reached by Tab in the same way.
    NSCAssert(([finishButton isHidden] || [self showsFinishOffer]) &&
              ([heading isHidden] || [finishButton isHidden] == ![self showsFinishOffer]) &&
              (!unfinished || ![self canUpdateAll]), @"Finish Installing is offered while an installation is unfinished");
    if (![finishButton isHidden])
        NSCAssert([[finishButton previousKeyView] nextKeyView] == finishButton && [finishButton nextKeyView] &&
                  [finishButton acceptsFirstResponder] && [finishButton isEnabled] == [self canFinishInstalling],
                  @"Finish Installing by Tab");
    if (![updateAllButton isHidden]) {
        // Whatever is shown before it at this size and text scale leads to it.
        NSCAssert([[updateAllButton previousKeyView] nextKeyView] == updateAllButton && [updateAllButton nextKeyView] &&
                  [updateAllButton acceptsFirstResponder] && [updateAllButton isEnabled] == [self canUpdateAll],
                  @"Update All by Tab");
    }
    NSLog(@"probe ready recovery=%d",needsReload);
}
- (void)beginJob:(NSString *)title canStop:(BOOL)canStop {
    [super beginJob:title canStop:canStop];
    NSCAssert([[[LMLifetime shared] activities] count]==1 && [job canStop]==canStop,@"Activity registration");
    NSLog(@"probe activity %@ canStop=%d",title,canStop);
}
- (void)cancelJob:(LMActivity *)sender {
    [super cancelJob:sender];
    if (cancelingAuth && [backend isKindOfClass:[ProbeBackend class]]) {
        [(ProbeBackend *)backend performSelector:@selector(completeCanceledAuth:) withObject:pending afterDelay:0.05];
    }
}
- (void)finishJob {
    BOOL stopped = canceling || cancelingAuth || cancelingWait;
    [super finishJob];
    NSCAssert(![[[LMLifetime shared] activities] count],@"Activity retired");
    if (stopped) NSLog(@"probe canceled");
}
- (void)recordFailure:(NSString *)message details:(NSString *)details {
    [super recordFailure:message details:details];
    NSLog(@"probe failure %@",message);
}
@end

static void checkPackagePresentation(void) {
    StorePackage *pkg = [[[StorePackage alloc] init] autorelease];
    [pkg setName:@"keepassxc"];
    [pkg setSummary:@"Cross Platform Password Manager (transitional package)"];
    [pkg setInstalledSizeKB:58];
    NSCAssert(![pkg installsSnap] && [[pkg cardSummary] isEqual:@"Cross Platform Password Manager"] &&
              [[pkg cardState] isEqual:[pkg categoryTitle]], @"Keep a system transition distinct from Snap");
    [pkg setSummary:@"office productivity suite (metapackage)"];
    NSCAssert([[pkg cardSummary] isEqual:@"office productivity suite"] &&
              [[pkg cardState] isEqual:[pkg categoryTitle]], @"A metapackage's size omits the apps");
    [pkg setName:@"paint"];
    [pkg setRequiresSnapd:YES];
    [pkg setSummary:@"Snap support for Paint"];
    NSCAssert(![pkg installsSnap] && [[pkg cardState] hasSuffix:@"58 KB"], @"Small size and snapd are insufficient");
    [pkg setSummary:@"Transitional package - paint -> paint snap"];
    NSCAssert([pkg installsSnap] && [[pkg cardState] hasPrefix:@"From the Snap Store"] &&
              [[pkg provider] isEqual:@"apt"], @"Show the destination without redirecting a system transaction");
    [pkg setRequiresSnapd:NO];
    NSCAssert(![pkg installsSnap], @"Do not infer a direct install from a related package's summary");
    [pkg setSummary:@"Installs Paint snap and provides some system integration"];
    [pkg setRequiresSnapd:YES];
    [pkg setInstalled:YES];
    [pkg setInstalledVersion:@"1"];
    NSCAssert([[pkg cardState] isEqual:@"From the Snap Store · Installed"], @"Keep installed state visible");
    StorePackage *direct = [StorePackage edition:[NSDictionary dictionaryWithObjectsAndKeys:
        @"paint", @"name", @"paint", @"id", nil] provider:@"snap"];
    [direct setInstalled:YES];
    NSCAssert(compareEditions(direct, pkg, NULL) == NSOrderedAscending, @"Prefer the direct installed Snap");
}

// Words for what went wrong, and an app told from a part.
static void checkWords(void) {
    NSCAssert([[StoreValidators plainReason:@"E: Write error - write (28: No space left on device)"] hasPrefix:@"There isn’t enough free space"],
              @"A full disk is said as one");
    NSCAssert([[StoreValidators plainReason:@"W: x\nE: Failed to fetch http://a.invalid  Temporary failure resolving 'a.invalid'"]
              rangeOfString:@"internet connection"].location != NSNotFound, @"No network is said as that");
    // A source by the name a person can use, and the ones that do not work, from what APT prints.
    NSString *sources[][5] = {
        // address, suites, key, name, what it brings
        { @"http://archive.ubuntu.com/ubuntu/", @"resolute resolute-updates resolute-backports", nil,
          @"Ubuntu", @"Apps and system software, recommended updates and newer versions of some apps." },
        { @"http://security.ubuntu.com/ubuntu/", @"resolute-security", nil,
          @"Ubuntu security updates", @"Fixes that keep this computer safe." },
        { @"https://mirror.example.org/ubuntu", @"resolute-updates", @"/usr/share/keyrings/ubuntu-archive-keyring.gpg",
          @"Ubuntu recommended updates", @"Recommended updates." },
        // Not Ubuntu's, whatever it calls its suites.
        { @"https://ubuntu.com.example.org/ubuntu", @"resolute-security", @"/etc/apt/keyrings/other.gpg", @"ubuntu.com.example.org", nil },
        { @"https://ppa.launchpadcontent.net/obsproject/obs-studio/ubuntu", @"resolute", nil, @"obs-studio by obsproject", nil },
        { @"file:/srv/archive", @"stable", nil, @"A folder on this computer", nil },
    };
    for (size_t i = 0; i < sizeof(sources) / sizeof(*sources); i++) {
        StoreRepository *repo = [[[StoreRepository alloc] init] autorelease];
        [repo setUris:sources[i][0]];
        [repo setSuites:sources[i][1]];
        [repo setSignedBy:sources[i][2]];
        NSCAssert([[repo displayName] isEqual:sources[i][3]] && (sources[i][4] ? [[repo purpose] isEqual:sources[i][4]] : ![repo purpose]),
                  @"%@: %@ %@", sources[i][0], [repo displayName], [repo purpose]);
    }
    NSArray *problems = [StoreValidators sourceProblems:
        @"Hit:1 http://archive.ubuntu.com/ubuntu resolute InRelease\n"
        @"Err:2 https://gone.example.org/apt stable InRelease\n  Temporary failure resolving 'gone.example.org'\n"
        @"W: https://old.example.org/dists/x/InRelease: Key is stored in legacy trusted.gpg keyring\n"
        @"E: Failed to fetch https://gone.example.org/apt/dists/stable/InRelease  Temporary failure resolving 'gone.example.org'\n"
        @"E: The repository 'file:/srv/archive trixie Release' is not signed.\n"
        @"E: Malformed entry 1 in list file /etc/apt/sources.list.d/odd.list (Suite)\n"
        @"E: Some index files failed to download. They have been ignored, or old ones used instead.\n"];
    // Outside the macro, which would split these at their commas.
    NSArray *places = [NSArray arrayWithObjects:@"gone.example.org/apt", @"/srv/archive", @"/etc/apt/sources.list.d/odd.list", nil];
    NSArray *names = [NSArray arrayWithObjects:@"gone.example.org", @"archive", @"odd.list", nil];
    NSCAssert([[problems valueForKey:@"place"] isEqual:places] && [[problems valueForKey:@"name"] isEqual:names] &&
              [[[problems objectAtIndex:0] objectForKey:@"reason"] isEqual:@"It couldn’t be reached."] &&
              [[problems objectAtIndex:0] objectForKey:@"unreachable"] && ![[problems objectAtIndex:1] objectForKey:@"unreachable"] &&
              ![[problems objectAtIndex:2] objectForKey:@"unreachable"] &&
              [[[problems objectAtIndex:1] objectForKey:@"reason"] hasPrefix:@"It couldn’t prove who it is"] &&
              [[[problems objectAtIndex:2] objectForKey:@"reason"] hasPrefix:@"Its settings make no sense"],
              @"Broken sources: %@", problems);
    struct { NSString *full, *plain; } versions[] = {
        { @"3.2.2-1ubuntu0.26.04.1", @"3.2.2" }, { @"1:2.3+dfsg-4", @"2.3" }, { @"4:25.8.1", @"25.8.1" },
        { @"2.0~rc1-1", @"2.0~rc1" }, { @"1.0", @"1.0" }, { @"-", @"-" }, { @"", @"" },
    };
    for (size_t i = 0; i < sizeof(versions) / sizeof(*versions); i++)
        NSCAssert([[StoreValidators plainVersion:versions[i].full] isEqual:versions[i].plain], @"Version %@", versions[i].full);
    // A person who has never seen these names types them as they sound.
    NSMutableArray *shelf = [NSMutableArray array];
    struct { NSString *name, *summary; BOOL part; } things[] = {
        { @"gnome-calendar", @"Calendar application for GNOME", NO }, { @"shotwell", @"digital photo organizer", NO },
        { @"gthumb", @"image viewer and photo editor", NO }, { @"libreoffice", @"office productivity suite", NO },
        { @"libphone0", @"phone library", YES }, { @"gimp", @"GNU Image Manipulation Program", NO },
    };
    for (size_t i = 0; i < sizeof(things) / sizeof(*things); i++) {
        StorePackage *thing = [[[StorePackage alloc] init] autorelease];
        [thing setName:things[i].name]; [thing setSummary:things[i].summary]; [thing setComponent:things[i].part];
        [shelf addObject:thing];
    }
    struct { NSString *typed, *first, *meant; } tries[] = {
        { @"photo", @"shotwell", nil }, { @"phoot", @"shotwell", @"photo" }, { @"calender", @"gnome-calendar", @"calendar" },
        { @"libre ofice", @"libreoffice", @"libre office" }, { @"libreofice", @"libreoffice", @"libreoffice" },
        { @"editor photos", @"gthumb", nil }, { @"gmip", @"gimp", @"gimp" }, { @"gimpp", @"gimp", @"gimp" },
        { @"spotify", nil, nil }, { @"xyz", nil, nil }, { @"photo spotify", nil, nil },
    };
    for (size_t i = 0; i < sizeof(tries) / sizeof(*tries); i++) {
        NSString *meant = nil;
        NSArray *rows = [StoreValidators packages:shelf matching:tries[i].typed meant:&meant during:nil];
        NSString *first = [[rows firstObject] name];
        NSCAssert((first == tries[i].first || [first isEqual:tries[i].first]) && (meant == tries[i].meant || [meant isEqual:tries[i].meant]),
                  @"Searching for %@ found %@ as %@", tries[i].typed, first, meant);
    }
    StoreRepository *flat = [[[StoreRepository alloc] init] autorelease];
    [flat setUris:@"https://gone.example.org/apt/"];
    NSCAssert([flat isAtPlace:@"gone.example.org/apt"] && ![flat isAtPlace:@"gone.example.org"] && ![flat isAtPlace:@"/srv/archive"],
              @"A problem belongs to one source, not to all of its host");
    NSCAssert(![StoreValidators plainReason:@"E: Something new"] && ![StoreValidators plainReason:nil], @"No guess about what is not known");
    StorePackage *pkg = [[[StorePackage alloc] init] autorelease];
    [pkg setName:@"libpaint1"];
    [pkg setComponent:YES];
    NSCAssert([[pkg cardState] isEqual:@"System component"], @"A part says that it is one");
    [pkg setInstalled:YES];
    NSCAssert([[pkg cardState] isEqual:@"System component · Installed"], @"An installed part too");
    [pkg adoptAppName:@"Paint"];
    [pkg adoptAppName:@"Other"];
    NSCAssert([[pkg displayName] isEqual:@"Paint"], @"The first name is kept");
    NSCAssert([[StoreValidators nameForCategory:StoreCategoryFirmware] isEqual:@"Firmware"], @"-View and the bridge keep their names");
}

static void checkEditionOrder(void) {
    NSMutableDictionary *item = [NSMutableDictionary dictionaryWithObjectsAndKeys:
        @"default:paint", @"id", @"org.example.Paint", @"name", @"system", @"scope", @"stable", @"channel", nil];
    StorePackage *system = [StorePackage edition:item provider:@"flatpak"];
    [item setObject:@"user:paint" forKey:@"id"];
    [item setObject:@"user" forKey:@"scope"];
    StorePackage *personal = [StorePackage edition:item provider:@"flatpak"];
    [item setObject:@"beta" forKey:@"channel"];
    StorePackage *beta = [StorePackage edition:item provider:@"flatpak"];
    [item setObject:@"latest/stable" forKey:@"channel"];
    [item setObject:@"system" forKey:@"scope"];
    StorePackage *snap = [StorePackage edition:item provider:@"snap"];
    NSCAssert(preferEdition(personal, system, nil) && !preferEdition(system, personal, nil),
              @"Offer an available personal copy before the same system release");
    NSCAssert(preferEdition(system, beta, nil), @"Avoid suggesting a preview over a stable release");
    NSCAssert(preferEdition(snap, personal, @"snap"), @"Honor the preferred source when both are available");
    [personal setInstalled:YES];
    NSCAssert(!preferEdition(snap, personal, @"snap"), @"Keep the installed edition first");
}

// A busy computer may let a quick program end before NSTask has written down
// that it runs. Holding the launch back brings that about every time.
static volatile int slowLaunches;
pid_t fork(void) {
    static pid_t (*real)(void);
    if (!real) real = (pid_t (*)(void))dlsym(RTLD_NEXT, "fork");
    pid_t pid = real();
    if (pid > 0 && ![NSThread isMainThread] && slowLaunches > 0) {
        slowLaunches--;
        // The end of the program cuts a single sleep short.
        for (int i = 0; i < 60; i++) usleep(5000);
    }
    return pid;
}

@interface StoreTaskResult : NSObject
+ (StoreTaskResult *)runExecutable:(NSString *)path arguments:(NSArray *)args;
- (int)status;
- (NSString *)stdoutString;
@end

@interface QuickWorker : StoreWorker
- (id)initWithOwner:(id)target slot:(NSString *)key script:(NSString *)path;
@end
@implementation QuickWorker
- (id)initWithOwner:(id)target slot:(NSString *)key script:(NSString *)path {
    if ((self = [super initWithOwner:target slot:key request:[NSDictionary dictionary]])) {
        [script release]; script = [path copy];
    }
    return self;
}
@end

@interface QuickPrograms : NSObject { @public volatile BOOL done; NSString *said; int status; NSDictionary *reply; }
@end
@implementation QuickPrograms
- (void)read {
    NSAutoreleasePool *pool = [NSAutoreleasePool new];
    StoreTaskResult *result = [StoreTaskResult runExecutable:@"/bin/echo" arguments:[NSArray arrayWithObject:@"ready"]];
    status = [result status]; said = [[result stdoutString] copy];
    done = YES;
    [pool drain];
}
- (void)workerReply:(NSDictionary *)answer { reply = [answer retain]; done = YES; }
- (void)waitFor:(NSString *)what {
    NSDate *limit = [NSDate dateWithTimeIntervalSinceNow:20];
    while (!done && [limit timeIntervalSinceNow] > 0)
        [[NSRunLoop currentRunLoop] runMode:NSDefaultRunLoopMode beforeDate:[NSDate dateWithTimeIntervalSinceNow:.02]];
    NSCAssert(done, @"Store waits forever for %@", what);
    done = NO;
}
@end

static void checkQuickPrograms(void) {
    QuickPrograms *quick = [QuickPrograms new];
    slowLaunches = 2;
    [NSThread detachNewThreadSelector:@selector(read) toTarget:quick withObject:nil];
    [quick waitFor:@"a program that ended at once"];
    NSCAssert(!slowLaunches && quick->status == 0 && [quick->said isEqual:@"ready\n"],
              @"A quick program: %d, %@", quick->status, quick->said);
    // The run loop collects a source's program too. What it answered stays.
    NSString *script = [NSTemporaryDirectory() stringByAppendingPathComponent:@"quick-source.py"];
    [@"import os,sys\nsys.stdin.read()\nprint('{\"fine\":1}',flush=True)\n"
        writeToFile:script atomically:YES encoding:NSUTF8StringEncoding error:NULL];
    NSOperationQueue *queue = [NSOperationQueue new];
    for (int i = 0; i < 40; i++) {
        StoreWorker *worker = [[QuickWorker alloc] initWithOwner:quick slot:@"quick" script:script];
        [queue addOperation:worker]; [worker release];
        [quick waitFor:@"a source"];
        NSCAssert([[quick->reply objectForKey:@"response"] objectForKey:@"fine"], @"Source %d was not heard: %@", i, quick->reply);
        [quick->reply release]; quick->reply = nil;
    }
    [queue release]; [quick->said release]; [quick release];
}

int main(void) {
    NSAutoreleasePool *pool = [NSAutoreleasePool new];
    [NSApplication sharedApplication];
    checkPackagePresentation();
    checkWords();
    checkEditionOrder();
    checkQuickPrograms();
    ProbeController *probe = [ProbeController new];
    [NSApp setDelegate:probe];
    [NSApp run];
    [probe release];
    [pool drain];
    return 0;
}
