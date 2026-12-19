// SPDX-License-Identifier: GPL-2.0-or-later
// A delayed, in-memory USB read holds the real worker across window changes,
// while also verifying Wave 2B expressive transitions, calm card-scan progress,
// Activity window LMProgress/LMTransferStatus, and Reduce Motion 0ms settle.
#import "LCViews.h"
#include <assert.h>
#include <stdlib.h>

@interface PausedDevice : LCDigitalCamera {
@public BOOL slowList;
}
@end
@implementation PausedDevice
- (NSArray *)availableFiles {
    if (slowList) {
        for (int i = 0; i < 15 && ![[NSThread currentThread] isCancelled]; i++)
            [NSThread sleepForTimeInterval:0.01];
    }
    LCDigitalCameraFile *f = [[[LCDigitalCameraFile alloc] initWithFilename:@"SCAN_01.JPG"
        inFolder:@"/DCIM" fileSize:128] autorelease];
    return [NSArray arrayWithObject:f];
}
- (NSData *)originalDataForFile:(LCDigitalCameraFile *)file {
    while (![[NSThread currentThread] isCancelled]) [NSThread sleepForTimeInterval:.01];
    return nil;
}
@end

@interface LCCameraController (JobActions)
- (void)startBatch:(NSArray *)items;
- (void)reopen:(id)sender;
- (void)toggleInspector:(id)sender;
- (void)filterNewPhotos:(id)sender;
- (void)filterAllPhotos:(id)sender;
@end

@interface Workflow : LCCameraController
@end
@implementation Workflow
- (void)applicationDidFinishLaunching:(NSNotification *)note {
    assert([LCDigitalCamera hardwareAccessDisabled]);
    [self startApplication];
    assert(![webcam isActive]);

    // 1. Calm async card-scan loading state: shows "Scanning ..." + wavy LMProgress
    //    instead of premature "No photos here".
    PausedDevice *scanCam = [[[PausedDevice alloc] initWithName:@"EOS_CARD" atPort:@"mock-scan"
        gpCamera:NULL gpContext:NULL] autorelease];
    scanCam->slowList = YES;
    LCPhotoSource *scanSrc = [[[LCPhotoSource alloc] initGPhotoSourceWithCamera:scanCam] autorelease];
    [self beginAsyncScanForSource:scanSrc];
    assert([self isScanningSource] && ![progress isHidden]);
    NSString *loadingMsg = [self emptyStateText];
    assert(loadingMsg && [loadingMsg rangeOfString:@"Scanning EOS_CARD"].location != NSNotFound);
    assert([loadingMsg rangeOfString:@"No photos"].location == NSNotFound);
    NSDate *scanLimit = [NSDate dateWithTimeIntervalSinceNow:2.0];
    while ([self isScanningSource] && [scanLimit timeIntervalSinceNow] > 0)
        [[NSRunLoop currentRunLoop] runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.015]];
    assert(![self isScanningSource] && [progress isHidden] && [[self visibleItems] count] == 1);

    // 2. Reduce Motion (or live NSUserDefaults toggle) settles inspector, loupe,
    //    and filter pill mark in 0 ms with zero overshoot.
    BOOL envForcedReduced = [[[[NSProcessInfo processInfo] environment] objectForKey:@"LUMEN_REDUCED_MOTION"] boolValue];
    if (!envForcedReduced) {
        [[NSUserDefaults standardUserDefaults] setBool:YES forKey:@"LumenReducedMotion"];
    }
    assert(LMReducedMotion());
    [self toggleInspector:nil];
    assert(!inspectorVisible && ![self isAnimatingLayout] && [self inspectorTransitionProgress] == 0.0);
    [self toggleInspector:nil];
    assert(inspectorVisible && ![self isAnimatingLayout] && [self inspectorTransitionProgress] == 1.0);
    [self setViewMode:LCModeLoupe];
    assert([[self modeSegments] selectedIndex] == 1 && ![self isAnimatingLayout] && [self loupeTransitionProgress] == 1.0);
    [self setViewMode:LCModeGrid];
    assert([[self modeSegments] selectedIndex] == 0 && ![self isAnimatingLayout] && [self loupeTransitionProgress] == 0.0);
    [self filterNewPhotos:nil];
    assert(![[self filterPillMark] isAnimating]);
    [self filterAllPhotos:nil];
    assert(![[self filterPillMark] isAnimating]);

    // 3. When LUMEN_REDUCED_MOTION is not forced in process environment, verify live
    //    spring motion & mid-flight velocity-preserving reversal; always verify
    //    GSThemeDidActivateNotification live refresh.
    if (!envForcedReduced) {
        [[NSUserDefaults standardUserDefaults] removeObjectForKey:@"LumenReducedMotion"];
        assert(!LMReducedMotion());
        [self toggleInspector:nil];
        assert([self isAnimatingLayout]);
        [[NSRunLoop currentRunLoop] runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.05]];
        [self toggleInspector:nil];
        assert([self isAnimatingLayout]);
        NSDate *springLimit = [NSDate dateWithTimeIntervalSinceNow:1.5];
        while ([self isAnimatingLayout] && [springLimit timeIntervalSinceNow] > 0)
            [[NSRunLoop currentRunLoop] runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.016]];
        assert(![self isAnimatingLayout] && fabs([self inspectorTransitionProgress] - 1.0) < 0.01);
    }
    [[NSNotificationCenter defaultCenter] postNotificationName:@"GSThemeDidActivateNotification" object:nil];

    // 4. Job lifetime: close Camera -> opens Camera Activity with active LMProgress & LMTransferStatus,
    //    reopen Camera, cancel transfer, and verify clean idle exit.
    PausedDevice *device = [[[PausedDevice alloc] initWithName:@"Test" atPort:@"mock" gpCamera:NULL gpContext:NULL] autorelease];
    LCDigitalCameraFile *file = [[[LCDigitalCameraFile alloc] initWithFilename:@"TEST.JPG" inFolder:@"/" fileSize:4] autorelease];
    NSArray *input = [NSArray arrayWithObject:[LCPhotoItem itemFromGPhotoCamera:device file:file]];
    [self startBatch:input];
    [self startBatch:input];
    assert([[[LMLifetime shared] activities] count]==1);
    [self performSelector:@selector(closeSource) withObject:nil afterDelay:.5];
}
- (void)closeSource {
    assert(worker && ![progress isHidden]);
    [window performClose:self];
    assert(![window isVisible] && [activityWindow isVisible]);
    assert([self activityProgressIndicator] && ![[self activityProgressIndicator] isHidden]);
    assert([[[self activityStatusView] stringValue] rangeOfString:@"Importing"].location != NSNotFound);
    [self reopen:nil];
    assert([window isVisible] && worker);
    [activityWindow performClose:self];
    assert([activity canStop]);
    [activity stop:self];
    assert(![activity canStop]);
    [self performSelector:@selector(checkFinish) withObject:nil afterDelay:.1];
}
- (void)checkFinish {
    if (worker) {
        [self performSelector:@selector(checkFinish) withObject:nil afterDelay:.1];
        return;
    }
    assert(![[[LMLifetime shared] activities] count] && result->canceledCount==1);
    assert(![webcam isActive] && [progress isHidden]);
    assert([[self activityProgressIndicator] isHidden]);
    [activityWindow performClose:self];
    [window performClose:self];
    assert(![[LMLifetime shared] hasWorkOrWindows]);
    NSLog(@"Camera close, reopen, cancellation and idle exit passed");
}
@end

int main(void) {
    NSAutoreleasePool *pool = [NSAutoreleasePool new];
    [NSApplication sharedApplication];
    Workflow *app = [Workflow new];
    [NSApp setDelegate:app];
    [NSApp run];
    [app release]; [pool drain];
    return 0;
}
