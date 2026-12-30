// SPDX-License-Identifier: GPL-2.0-or-later
// A delayed, in-memory USB read holds the real worker across window changes,
// while also verifying Wave 2B expressive transitions, calm card-scan progress,
// Activity window LMProgress/LMTransferStatus, and Reduce Motion 0ms settle.
#import "LCViews.h"
#import "../kit/LumenScroll.h"
#import "../kit/LumenNavigation.h"
#include <assert.h>
#include <stdlib.h>
#include <string.h>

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
- (NSString *)lumenNavigationTitle:(NSInteger)direction at:(NSPoint)point;
- (void)lumenNavigate:(NSInteger)direction at:(NSPoint)point;
- (void)startBatch:(NSArray *)items;
- (void)reopen:(id)sender;
- (void)toggleInspector:(id)sender;
- (void)filterNewPhotos:(id)sender;
- (void)filterAllPhotos:(id)sender;
- (void)protectSources;
@end

@interface Workflow : LCCameraController
- (void)checkPhotoText;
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

    [self checkPhotoText];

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
    NSPoint keyboard = NSMakePoint(-1,-1);
    NSString *viewedPhoto = [[[self focusedItem] itemId] copy];
    assert([[self lumenNavigationTitle:-1 at:keyboard] isEqual:@"Gallery"]);
    [self lumenNavigate:-1 at:keyboard];
    assert([self viewMode] == LCModeGrid);
    assert(![self lumenNavigationTitle:-1 at:keyboard]);
    assert([[self lumenNavigationTitle:1 at:keyboard] isEqual:@"Photo"]);
    [self lumenNavigate:1 at:keyboard];
    assert([self viewMode] == LCModeLoupe && [[[self focusedItem] itemId] isEqual:viewedPhoto]);
    assert(![self lumenNavigationTitle:1 at:keyboard]);
    [viewedPhoto release];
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
// Text recognition, Assistant context and one-photo requests, with a private helper and photos.
static void drain(NSTimeInterval limit, BOOL (*busy)(LCCameraController *), LCCameraController *app) {
    NSDate *end = [NSDate dateWithTimeIntervalSinceNow:limit];
    while (busy(app) && [end timeIntervalSinceNow]>0)
        [[NSRunLoop currentRunLoop] runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.01]];
    assert(!busy(app));
}
static BOOL scanningNow(LCCameraController *app) { return [app isScanningSource]; }
static BOOL readingNow(LCCameraController *app) { return ((Workflow *)app)->textTask!=nil; }
static BOOL childrenLeft(LCCameraController *app) { return [((Workflow *)app)->textTasks count]>0; }
- (NSDictionary *)perform:(NSString *)operation key:(NSString *)key value:(NSString *)value {
    return [self lumenMCPPerform:operation arguments:key ? [NSDictionary dictionaryWithObject:value forKey:key] : nil];
}
- (void)checkPhotoText {
    NSFileManager *files = [NSFileManager defaultManager];
    LCPhotoSource *before = [[activeSource retain] autorelease];
    NSString *root = [NSTemporaryDirectory() stringByAppendingPathComponent:[[NSUUID UUID] UUIDString]];
    [files createDirectoryAtPath:root withIntermediateDirectories:YES attributes:nil error:NULL];
    NSBitmapImageRep *pixels = [[[NSBitmapImageRep alloc] initWithBitmapDataPlanes:NULL pixelsWide:8 pixelsHigh:8
        bitsPerSample:8 samplesPerPixel:3 hasAlpha:NO isPlanar:NO colorSpaceName:NSDeviceRGBColorSpace
        bytesPerRow:0 bitsPerPixel:0] autorelease];
    NSString *first = [root stringByAppendingPathComponent:@"board.png"], *second = [root stringByAppendingPathComponent:@"menu.png"];
    memset([pixels bitmapData],255,[pixels bytesPerRow]*8);
    [[pixels representationUsingType:NSPNGFileType properties:nil] writeToFile:first atomically:YES];
    memset([pixels bitmapData],90,[pixels bytesPerRow]*8);
    [[pixels representationUsingType:NSPNGFileType properties:nil] writeToFile:second atomically:YES];
    NSString *helper = [root stringByAppendingPathComponent:@"helper.py"];
    [@"import json,sys,time\nif 'menu' in sys.argv[2]: time.sleep(30)\n"
     "print(json.dumps(dict(ok=True,text='Agenda',codes=[],staged='assistant' in sys.argv[1])))\n"
        writeToFile:helper atomically:YES encoding:NSUTF8StringEncoding error:NULL];
    setenv("LUMEN_CAMERA_MCP_HELPER",[helper fileSystemRepresentation],1);

    // Opening a file scans its folder, then shows it.
    NSDictionary *reply = [self perform:@"open_photo" key:@"path" value:first];
    assert([[reply objectForKey:@"ok"] boolValue] && [[reply objectForKey:@"opening"] boolValue]);
    assert(![[[self perform:@"open_photo" key:@"name" value:@"menu"] objectForKey:@"ok"] boolValue]);
    drain(3,scanningNow,self);
    assert(viewMode==LCModeLoupe && [[[self focusedItem] sourcePath] isEqual:first]);
    // A swipe begun on one photo must not navigate a different photo if the
    // selection changes before release, even though both say “Gallery”.
    NSRect area = [surface bounds];
    BOOL began = NO;
    for (CGFloat y = 10; y < NSHeight(area) && !began; y += 20)
        for (CGFloat x = 10; x < NSWidth(area) && !began; x += 20) {
            NSPoint p = [surface convertPoint:NSMakePoint(x,y) toView:nil];
            began = [window lumenBeginNavigation:LMNavigateBack at:p];
        }
    assert(began);
    [window lumenUpdateNavigation:1];
    NSUInteger originalFocus = [selection focusIndex];
    [selection focusIndex:originalFocus == 0 ? 1 : 0];
    assert(![[[self focusedItem] sourcePath] isEqual:first]);
    [window lumenEndNavigation:YES];
    assert(viewMode==LCModeLoupe);
    [selection focusIndex:originalFocus];
    NSDictionary *context = [self lumenMCPContext], *photo = [context objectForKey:@"focused_photo"];
    assert([[context objectForKey:@"view_mode"] isEqual:@"loupe"] && [[context objectForKey:@"photo_count"] intValue]==2 &&
        [[context objectForKey:@"selected_count"] intValue]==1);
    assert([[photo objectForKey:@"path"] isEqual:first] && [[photo objectForKey:@"width"] intValue]==8 && ![photo objectForKey:@"extracted_text"]);

    NSView *photoView = (NSView *)loupe;
    CGFloat fit = [photoView lumenZoomScale];
    NSPoint center = NSMakePoint(NSMidX([photoView bounds]),NSMidY([photoView bounds]));
    assert(fit > 0);
    [photoView lumenSetZoom:fit at:center phase:LMZoomBegin];
    [photoView lumenSetZoom:fit*.85 at:center phase:LMZoomChange];
    [photoView lumenSetZoom:fit*.75 at:center phase:LMZoomChange];
    assert(fabs([photoView lumenZoomScale]-fit*.75) < 1e-6);
    [photoView lumenPanZoomBy:NSMakePoint(12,18)];
    [photoView lumenSetZoom:fit at:center phase:LMZoomCancel];
    assert(fabs([photoView lumenZoomScale]-fit) < 1e-6);

    // Recognition stays off the main thread, then reaches the Inspector and context.
    [self extractText:nil];
    assert(textTask && ![self focusedText]);
    drain(5,readingNow,self);
    assert([[[self focusedText] text] isEqual:@"Agenda"] && [[photoText string] isEqual:@"Agenda"] && ![photoText isHidden]);
    assert([self isInspectorVisible] && [[status stringValue] isEqual:@"Found text in board.png"]);
    assert([[[[self lumenMCPContext] objectForKey:@"focused_photo"] objectForKey:@"extracted_text"] isEqual:@"Agenda"]);
    [self askAssistant:nil];
    drain(5,readingNow,self);
    assert([[status stringValue] rangeOfString:@"Nothing was sent"].length);

    // Text belongs to its own photo. A second request cancels a slow read.
    assert([[[self perform:@"open_photo" key:@"query" value:@"MENU png"] objectForKey:@"name"] isEqual:@"menu.png"]);
    assert(![self focusedText] && [photoText isHidden]);
    [self extractText:nil];
    assert(textTask && [textTasks count]);
    [self extractText:nil];
    assert(!textTask && [[status stringValue] rangeOfString:@"canceled"].length);
    drain(3,childrenLeft,self);

    // Requests are checked, and nothing reaches the webcam.
    assert([[[self perform:@"open_photo" key:@"name" value:@"nowhere"] objectForKey:@"not_found"] boolValue]);
    NSString *alias = [root stringByAppendingPathComponent:@"alias.png"];
    [files createSymbolicLinkAtPath:alias withDestinationPath:first error:NULL];
    for (NSString *path in [NSArray arrayWithObjects:alias,helper,root,@"relative.png",nil])
        assert(![[[self perform:@"open_photo" key:@"path" value:path] objectForKey:@"ok"] boolValue]);
    assert([[[self perform:@"set_view_mode" key:@"mode" value:@"grid"] objectForKey:@"view_mode"] isEqual:@"grid"]);
    NSString *refused = @"Webcam hardware cannot be controlled via MCP.";
    for (NSArray *request in [NSArray arrayWithObjects:
            [NSArray arrayWithObjects:@"set_view_mode",@"mode",@"webcam",nil],
            [NSArray arrayWithObjects:@"set_view_mode",@"mode",@" WebCam ",nil],
            [NSArray arrayWithObjects:@"enable_webcam",@"mode",@"grid",nil],
            [NSArray arrayWithObjects:@"capture_still",@"mode",@"grid",nil],
            [NSArray arrayWithObjects:@"open_photo",@"path",@"/dev/video0",nil],
            [NSArray arrayWithObjects:@"open_photo",@"webcam",@"on",nil],nil]) {
        reply = [self perform:[request objectAtIndex:0] key:[request objectAtIndex:1] value:[request objectAtIndex:2]];
        assert([[reply objectForKey:@"error"] isEqual:refused] && ![[reply objectForKey:@"ok"] boolValue]);
        assert(viewMode==LCModeGrid && ![webcam isActive]);
    }
    [self selectWebcamView:nil];
    context = [self lumenMCPContext];
    assert([[context objectForKey:@"view_mode"] isEqual:@"webcam"] && ![context objectForKey:@"focused_photo"]);
    [self extractText:nil];
    assert(!textTask);

    // The lock covers both directions.
    NSString *run = [root stringByAppendingPathComponent:@"run"], *lock = [run stringByAppendingPathComponent:@"locked"];
    const char *old = getenv("LUMEN_RUN");
    NSString *previous = old ? [NSString stringWithUTF8String:old] : nil;
    [files createDirectoryAtPath:run withIntermediateDirectories:YES attributes:nil error:NULL];
    [files createFileAtPath:lock contents:[NSData data] attributes:nil];
    setenv("LUMEN_RUN",[run fileSystemRepresentation],1);
    assert([[[self lumenMCPContext] objectForKey:@"error"] isEqual:@"Session is locked."] && ![[self lumenMCPContext] objectForKey:@"view_mode"]);
    assert([[[self perform:@"set_view_mode" key:@"mode" value:@"grid"] objectForKey:@"error"] isEqual:@"Session is locked."]);
    if (previous) setenv("LUMEN_RUN",[previous UTF8String],1); else unsetenv("LUMEN_RUN");

    // Viewing a folder that holds the import destination keeps imports from other sources working.
    [importEngine setDestinationDirectory:[root stringByAppendingPathComponent:@"Imports"]];
    [self protectSources];
    assert([importEngine canWriteTo:[importEngine destinationDirectory]]);
    [importEngine setDestinationDirectory:NSTemporaryDirectory()];
    [self protectSources];
    assert(![importEngine canWriteTo:first]);

    unsetenv("LUMEN_CAMERA_MCP_HELPER");
    [self selectSource:before];
    [files removeItemAtPath:root error:NULL];
    NSLog(@"Camera photo text and Assistant requests passed");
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
