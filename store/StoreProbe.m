// SPDX-License-Identifier: GPL-2.0-or-later
// Compiled into the offline probe only. The real backend performs read-only
// simulations. Never invoke the helper, pkexec, or a network service here.
#import "StoreViews.m"

@interface ProbeBackend : StoreAPTBackend
@end
@implementation ProbeBackend
- (void)complete:(StoreTransactionPreview *)tx {
    [delegate backend:self didFinishTransaction:tx status:100 output:@"Fixture interrupted after unpacking. Check installed versions."];
    // A second delivery must not change the recorded result.
    [delegate backend:self didFinishTransaction:tx status:0 output:@"Duplicate completion"];
}
- (void)executeTransactionAsync:(StoreTransactionPreview *)tx {
    NSLog(@"mock dispatch %@",[tx action]);
    [self performSelector:@selector(complete:) withObject:tx afterDelay:3];
}
- (void)checkTransactionAsync:(StoreTransactionPreview *)tx {
    [self performSelector:@selector(startCheck:) withObject:tx afterDelay:1];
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
    NSCAssert([[navigation lumenAccessibilityItemIDs] count]==categoryCount,@"Navigation snapshot");
    NSCAssert([[navigation lumenAccessibilityLabelAtIndex:1] hasPrefix:@"Installed"],@"Installed name");
    NSCAssert(LMHeaderLeadingInset() == 48 && (LMHeaderControlsInset() + LMSizeDragMin) == 164, @"48-unit header reservations");
    NSCAssert([back isOutlined] && [reload isOutlined] && [activityButton isOutlined] &&
              [cancel isOutlined] && [cancel isDestructive], @"Expressive LMBarButton roles");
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
    }
    NSLog(@"probe ready recovery=%d",needsReload);
}
- (void)beginJob:(NSString *)title canStop:(BOOL)canStop {
    [super beginJob:title canStop:canStop];
    NSCAssert([[[LMLifetime shared] activities] count]==1 && [job canStop]==canStop,@"Activity registration");
    NSLog(@"probe activity %@ canStop=%d",title,canStop);
}
- (void)finishJob {
    BOOL stopped = canceling;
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
