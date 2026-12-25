// SPDX-License-Identifier: GPL-2.0-or-later
// Compiled into the offline probe only. The real backend performs read-only
// simulations. Never invoke the helper, pkexec, or a network service here.
#import "StoreViews.m"

@interface ProbeBackend : StoreAPTBackend {
    BOOL mockPolkitWaiting;
    BOOL mockAuthCanceled;
}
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
    return (polkit && polkit[0] == '1') ? NO : YES;
}
- (BOOL)wasLastTransactionCanceledBeforeAuth {
    return mockAuthCanceled;
}
- (void)emitMockApplyingProgress:(StoreTransactionPreview *)tx {
    if ([self respondsToSelector:@selector(deliverTransactionUpdate:)]) {
        NSDictionary *snap = [NSDictionary dictionaryWithObjectsAndKeys:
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
- (void)executeTransactionAsync:(StoreTransactionPreview *)tx {
    NSLog(@"mock dispatch %@",[tx action]);
    const char *polkit = getenv("LUMEN_PROBE_POLKIT_WAIT");
    if (polkit && polkit[0] == '1') {
        mockPolkitWaiting = YES;
        mockAuthCanceled = NO;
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
    NSCAssert(fcntl(0, F_GETFD) >= 0 && fcntl(1, F_GETFD) >= 0 && fcntl(2, F_GETFD) >= 0,
              @"Standard descriptors 0..2 guaranteed open before GNUstep thread pipe");

    // Each action reaches the helper under one class, and so under one polkit action.
    NSCAssert([[StoreAPTBackend helperClassForAction:@"refresh"] isEqual:@"catalog"] &&
              [[StoreAPTBackend helperClassForAction:@"install-pkg"] isEqual:@"packages"] &&
              [[StoreAPTBackend helperClassForAction:@"remove-pkg"] isEqual:@"packages"] &&
              [[StoreAPTBackend helperClassForAction:@"upgrade-pkg"] isEqual:@"packages"] &&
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
    NSCAssert(![StoreAPTBackend parseTelemetryLine:@"Waiting for cache lock: Could not get lock /var/lib/dpkg/lock-frontend. It is held by process 9102 (apt-get)\n"
                                         intoState:tState], @"Human lock line kept in log");
    NSCAssert([[tState objectForKey:@"phase"] intValue] == StoreTxPhaseWaitingLock &&
              [[tState objectForKey:@"lockHolder"] rangeOfString:@"9102"].location != NSNotFound, @"Human lock parsed");

    NSCAssert([[navigation lumenAccessibilityItemIDs] count]==categoryCount,@"Navigation snapshot");
    NSCAssert([[navigation lumenAccessibilityLabelAtIndex:1] hasPrefix:@"Installed"],@"Installed name");
    NSCAssert([[navigation lumenAccessibilityLabelAtIndex:3] hasPrefix:@"Firmware"],@"Firmware name");
    NSCAssert(LMHeaderLeadingInset() == 48 && (LMHeaderControlsInset() + LMSizeDragMin) == 164, @"48-unit header reservations");
    NSCAssert([back isOutlined] && [reload isOutlined] && [activityButton isOutlined] &&
              [cancel isOutlined] && ![cancel isDestructive], @"Cancel stops a check and is never red");
    if (activeCategory==StoreCategoryDiscover) {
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
    BOOL stopped = canceling || cancelingAuth;
    [super finishJob];
    NSCAssert(![[[LMLifetime shared] activities] count],@"Activity retired");
    if (stopped) NSLog(@"probe canceled");
}
- (void)recordFailure:(NSString *)message details:(NSString *)details {
    [super recordFailure:message details:details];
    NSLog(@"probe failure %@",message);
}
@end

int main(void) {
    NSAutoreleasePool *pool = [NSAutoreleasePool new];
    [NSApplication sharedApplication];
    ProbeController *probe = [ProbeController new];
    [NSApp setDelegate:probe];
    [NSApp run];
    [probe release];
    [pool drain];
    return 0;
}
