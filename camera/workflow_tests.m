// SPDX-License-Identifier: GPL-2.0-or-later
// A delayed, in-memory USB read holds the real worker across window changes.
#import "LCViews.h"
#include <assert.h>

@interface PausedDevice : LCDigitalCamera
@end
@implementation PausedDevice
- (NSData *)originalDataForFile:(LCDigitalCameraFile *)file {
    while (![[NSThread currentThread] isCancelled]) [NSThread sleepForTimeInterval:.01];
    return nil;
}
@end

@interface LCCameraController (JobActions)
- (void)startBatch:(NSArray *)items;
- (void)reopen:(id)sender;
@end

@interface Workflow : LCCameraController
@end
@implementation Workflow
- (void)applicationDidFinishLaunching:(NSNotification *)note {
    assert([LCDigitalCamera hardwareAccessDisabled]);
    [self startApplication];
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
