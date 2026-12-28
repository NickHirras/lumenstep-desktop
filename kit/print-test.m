// SPDX-License-Identifier: LGPL-2.1-or-later
#import <LumenStep/LumenPrint.inc>
#include <assert.h>

@interface PrintProbeDelegate : NSObject <LMPrintSheetDelegate> {
@public
    NSUInteger finishCount;
    LMPrintOutcome lastOutcome;
    NSInteger lastJobID;
    NSString *lastDestination;
    NSString *lastPDFPath;
}
@end

@implementation PrintProbeDelegate
- (void)dealloc {
    [lastDestination release];
    [lastPDFPath release];
    [super dealloc];
}
- (void)printSheetDidFinish:(LMPrintSheet *)sheet
                    outcome:(LMPrintOutcome)outcome
                      jobID:(NSInteger)jobID
                destination:(NSString *)destinationName
                    pdfPath:(NSString *)savedPath {
    (void)sheet;
    finishCount++;
    lastOutcome = outcome;
    lastJobID = jobID;
    [lastDestination release];
    lastDestination = [destinationName copy];
    [lastPDFPath release];
    lastPDFPath = [savedPath copy];
}
@end

static void pumpRunLoopStep(NSTimeInterval seconds) {
    [[NSRunLoop currentRunLoop] runMode:NSDefaultRunLoopMode
                             beforeDate:[NSDate dateWithTimeIntervalSinceNow:seconds]];
}

// Notes where it went away.
@interface ProbeSheet : LMPrintSheet
@end
static int sheetsGone, goneOnWorker;
@implementation ProbeSheet
- (void)dealloc {
    if (![NSThread isMainThread]) goneOnWorker++;
    sheetsGone++;
    [super dealloc];
}
@end

// The thread that looked is slow to end, so what it still holds goes last.
@interface SlowEnd : NSObject
@end
@implementation SlowEnd
+ (void)ending:(NSNotification *)note { (void)note; usleep(30000); }
@end

// Canceling while the printers are still being looked for must not take the
// sheet's views apart on the thread that looks.
static void canceledDuringDiscovery(NSWindow *window, id<LMPrintSource> source) {
    char *fixture = strdup(getenv("LUMEN_PRINT_FIXTURE") ?: "");
    unsetenv("LUMEN_PRINT_FIXTURE");
    [[NSNotificationCenter defaultCenter] addObserver:[SlowEnd class] selector:@selector(ending:)
        name:NSThreadWillExitNotification object:nil];
    enum { Rounds = 10 };
    for (int i = 0; i < Rounds; i++) {
        NSAutoreleasePool *pool = [NSAutoreleasePool new];
        LMPrintSheet *sheet = [ProbeSheet presentIn:window header:LMSizeHeader source:source delegate:nil];
        assert(sheet);
        [sheet cancelOperation:nil];
        [pool drain];
        for (int spin = 0; spin < 200 && sheetsGone <= i; spin++) {
            pool = [NSAutoreleasePool new];
            pumpRunLoopStep(0.01);
            [pool drain];
        }
    }
    [[NSNotificationCenter defaultCenter] removeObserver:[SlowEnd class]];
    setenv("LUMEN_PRINT_FIXTURE", fixture, 1);
    free(fixture);
    printf("%d canceled print sheets gone, %d of them on a worker\n", sheetsGone, goneOnWorker);
    assert(sheetsGone == Rounds && !goneOnWorker);
}

// A window whose place in front the test decides.
@interface FrontWindow : NSWindow { @public BOOL front; }
@end
@implementation FrontWindow
- (BOOL)isKeyWindow { return front; }
- (void)setFront:(BOOL)value {
    front = value;
    [[NSNotificationCenter defaultCenter] postNotificationName:
        value ? NSWindowDidBecomeKeyNotification : NSWindowDidResignKeyNotification object:self];
}
@end

// Seconds until the notice wakes the app again, a very long time when it does not.
static NSTimeInterval idleFor(LMPrintToast *notice) {
    NSTimer *timer = [notice valueForKey:@"holdTimer"];
    return timer ? [[timer fireDate] timeIntervalSinceNow] : 1e9;
}

// The notice after printing waits for the person: its time stands still while
// its window is behind another one or the pointer rests on it, and it wakes
// the app only when its time is up.
static void noticeStandsStill(void) {
    FrontWindow *window = [[FrontWindow alloc] initWithContentRect:NSMakeRect(40, 40, 480, 320)
        styleMask:NSTitledWindowMask backing:NSBackingStoreBuffered defer:NO];
    [window setReleasedWhenClosed:NO];
    [window orderFront:nil];
    LMPrintToast *notice = [[LMPrintToast showInWindow:window message:@"Sent to Office Laser" actionTitle:nil
        target:nil action:NULL] retain];
    assert([notice superview]);
    [notice setValue:[NSNumber numberWithDouble:0.6] forKey:@"remainingSeconds"];
    for (int spin = 0; spin < 200; spin++) pumpRunLoopStep(0.01);
    assert([notice superview]);
    assert(![notice valueForKey:@"animTimer"] && idleFor(notice) > 60);

    [window setFront:YES];
    assert(idleFor(notice) > 0.3 && idleFor(notice) < 0.7);
    pumpRunLoopStep(0.2);
    [notice mouseEntered:nil];
    assert(idleFor(notice) > 60);
    [NSThread sleepForTimeInterval:0.7];
    pumpRunLoopStep(0.05);
    assert([notice superview]);

    NSDate *start = [NSDate date];
    [notice mouseExited:nil];
    while ([notice superview] && -[start timeIntervalSinceNow] < 5) pumpRunLoopStep(0.01);
    assert(![notice superview] && -[start timeIntervalSinceNow] < 2);
    [notice release];
    [window close];
    [window release];
}

int main(int argc, const char **argv) {
    (void)argc; (void)argv;
    NSAutoreleasePool *pool = [[NSAutoreleasePool alloc] init];
    [NSApplication sharedApplication];

    // 1. Paper presets & locale resolution
    NSUInteger paperCount = 0;
    const LMPaperSpec *papers = LMPaperPresets(&paperCount);
    assert(paperCount == 6 && papers != NULL);
    setenv("LC_PAPER", "de_DE.UTF-8", 1);
    unsetenv("LUMEN_DEFAULT_PAPER");
    assert([LMDefaultPaperID() isEqualToString:@"a4"]);
    // Chile prints on Letter too. Its name does not say so; the table of formats does.
    setenv("LC_PAPER", "es_CL.UTF-8", 1);
    assert([LMDefaultPaperID() isEqualToString:@"letter"]);
    setenv("LC_PAPER", "en_GB.UTF-8", 1);
    assert([LMDefaultPaperID() isEqualToString:@"a4"]);
    setenv("LC_PAPER", "en_US.UTF-8", 1);
    assert([LMDefaultPaperID() isEqualToString:@"letter"]);
    NSSize portrait = LMPaperSizeForID(@"letter", NO);
    NSSize landscape = LMPaperSizeForID(@"letter", YES);
    assert(fabs(portrait.width - 612.0) < 0.1 && fabs(portrait.height - 792.0) < 0.1);
    assert(fabs(landscape.width - 792.0) < 0.1 && fabs(landscape.height - 612.0) < 0.1);

    // 2. Page range parser & remedies
    NSArray *pages = nil;
    NSString *err = nil;
    assert(LMParsePageRange(@"1–3, 2, 5", 6, &pages, &err));
    assert(err == nil && [pages count] == 4);
    assert([[pages objectAtIndex:0] unsignedIntegerValue] == 1);
    assert([[pages objectAtIndex:2] unsignedIntegerValue] == 3);
    assert([[pages objectAtIndex:3] unsignedIntegerValue] == 5);

    assert(!LMParsePageRange(@"", 6, &pages, &err) && [err length] > 0);
    assert(!LMParsePageRange(@"0", 6, &pages, &err) && [err length] > 0);
    assert(!LMParsePageRange(@"7", 6, &pages, &err) && [err rangeOfString:@"7"].location != NSNotFound);
    assert(!LMParsePageRange(@"4-2", 6, &pages, &err) && [err rangeOfString:@"4"].location != NSNotFound);
    assert(!LMParsePageRange(@"abc", 6, &pages, &err) && [err length] > 0);

    // 3. Physical sheet counts (duplex + copies + PDF)
    assert(LMPrintPhysicalSheets(5, LMPrintDuplexNone, 2, NO) == 10);
    assert(LMPrintPhysicalSheets(5, LMPrintDuplexLongEdge, 2, NO) == 6);
    assert(LMPrintPhysicalSheets(6, LMPrintDuplexShortEdge, 1, NO) == 3);
    assert(LMPrintPhysicalSheets(5, LMPrintDuplexLongEdge, 3, YES) == 5);

    // 4. Fixture destination discovery & IPP reason translation
    NSString *workDir = [NSTemporaryDirectory() stringByAppendingPathComponent:
        [NSString stringWithFormat:@"lumen-print-test-%d", (int)getpid()]];
    NSString *spoolDir = [workDir stringByAppendingPathComponent:@"spool"];
    [[NSFileManager defaultManager] createDirectoryAtPath:spoolDir
                              withIntermediateDirectories:YES
                                               attributes:nil
                                                    error:NULL];
    NSString *fixturePath = [workDir stringByAppendingPathComponent:@"fixture.json"];
    NSDictionary *fixture = [NSDictionary dictionaryWithObjectsAndKeys:
        spoolDir, @"spoolDir",
        @"Office_Laser", @"default",
        [NSNumber numberWithBool:YES], @"lostAckOnce",
        [NSArray arrayWithObjects:
            [NSDictionary dictionaryWithObjectsAndKeys:
                @"Office_Laser", @"id",
                @"Office Laser", @"name",
                [NSNumber numberWithInt:3], @"stateNumber",
                @"none", @"reasons",
                @"2nd Floor", @"location",
                [NSNumber numberWithBool:YES], @"duplex",
                [NSNumber numberWithBool:YES], @"color",
                nil],
            [NSDictionary dictionaryWithObjectsAndKeys:
                @"Studio_Inkjet", @"id",
                @"Studio Inkjet", @"name",
                [NSNumber numberWithInt:4], @"stateNumber",
                @"media-empty-error,marker-supply-low-warning", @"reasons",
                [NSNumber numberWithBool:YES], @"duplex",
                [NSNumber numberWithBool:YES], @"color",
                nil],
            [NSDictionary dictionaryWithObjectsAndKeys:
                @"Label_Printer", @"id",
                @"Label Printer", @"name",
                [NSNumber numberWithInt:5], @"stateNumber",
                @"paused", @"reasons",
                [NSNumber numberWithBool:NO], @"duplex",
                [NSNumber numberWithBool:NO], @"color",
                nil],
            nil], @"printers",
        nil];
    [[NSJSONSerialization dataWithJSONObject:fixture options:0 error:NULL] writeToFile:fixturePath atomically:YES];
    setenv("LUMEN_PRINT_FIXTURE", [fixturePath UTF8String], 1);

    NSString *defID = nil, *note = nil;
    NSArray *dests = LMPrintDiscoverDestinations(&defID, &note);
    assert([dests count] == 4);
    assert([defID isEqualToString:@"Office_Laser"]);
    LMPrintDestination *inkjet = [dests objectAtIndex:1];
    assert([[inkjet statusText] isEqualToString:@"Out of paper"]);
    assert([inkjet severity] == 2);
    LMPrintDestination *labelP = [dests objectAtIndex:2];
    assert([[labelP statusText] isEqualToString:@"Paused"]);
    assert(![labelP supportsDuplex] && ![labelP supportsColor]);
    assert([[dests objectAtIndex:3] isPDF]);

    // 5. Multi-page text pagination & vector PDF rendering
    NSMutableString *longDoc = [NSMutableString string];
    for (int i = 1; i <= 160; i++) {
        [longDoc appendFormat:@"Line %03d: LumenStep native printing keeps vector typography crisp across pages.\n", i];
    }
    LMTextPrintSource *textSrc = [LMTextPrintSource sourceWithTitle:@"Field Report.txt"
                                                          plainText:longDoc
                                                               font:LMFont(12.0, NO)
                                                  lineNumbersOption:YES
                                                 defaultLineNumbers:YES];
    LMPrintSettings *s = [[[LMPrintSettings alloc] init] autorelease];
    NSUInteger portraitPages = [textSrc printPageCountForSettings:s];
    assert(portraitPages >= 3);
    [s setLandscape:YES];
    NSUInteger landscapePages = [textSrc printPageCountForSettings:s];
    assert(landscapePages >= 3 && landscapePages != portraitPages);

    NSString *pdfErr = nil;
    NSData *vecPDF = LMRenderPrintPDFData(textSrc,
        [NSArray arrayWithObjects:[NSNumber numberWithInt:1], [NSNumber numberWithInt:2], nil],
        s, &pdfErr);
    assert(pdfErr == nil && [vecPDF length] > 500 && memcmp([vecPDF bytes], "%PDF-", 5) == 0);

    // Image print source (Color + Monochrome)
    NSBitmapImageRep *imgRep = [[[NSBitmapImageRep alloc]
        initWithBitmapDataPlanes:NULL
                      pixelsWide:80
                      pixelsHigh:60
                   bitsPerSample:8
                 samplesPerPixel:4
                        hasAlpha:YES
                        isPlanar:NO
                  colorSpaceName:NSCalibratedRGBColorSpace
                     bytesPerRow:80 * 4
                    bitsPerPixel:32] autorelease];
    memset([imgRep bitmapData], 0xCC, 80 * 60 * 4);
    LMImagePrintSource *imgSrc = [LMImagePrintSource sourceWithTitle:@"Sample.png"
                                                              bitmap:imgRep
                                                           pointSize:NSMakeSize(240, 180)];
    [s setMonochrome:YES];
    NSData *imgPDF = LMRenderPrintPDFData(imgSrc, [NSArray arrayWithObject:[NSNumber numberWithInt:1]], s, &pdfErr);
    assert(pdfErr == nil && [imgPDF length] > 200 && memcmp([imgPDF bytes], "%PDF-", 5) == 0);

    // 6. Owner-bound LMPrintSheet UI, single-sheet guard, reflow, Save as PDF,
    //    lost-acknowledgement Check Queue, and explicit Print Again!
    setenv("LUMEN_REDUCED_MOTION", "YES", 1);
    NSWindow *win = [[[NSWindow alloc] initWithContentRect:NSMakeRect(0, 0, 860, 620)
                                                 styleMask:NSTitledWindowMask | NSClosableWindowMask | NSResizableWindowMask
                                                   backing:NSBackingStoreBuffered
                                                     defer:NO] autorelease];
    PrintProbeDelegate *del = [[[PrintProbeDelegate alloc] init] autorelease];
    LMPrintSheet *sheet = [LMPrintSheet presentIn:win header:LMSizeHeader source:textSrc delegate:del];
    assert(sheet != nil && [LMPrintSheet activeIn:win] == sheet);
    // Single blocking surface per owner: duplicate print sheet or LMReview cannot stack.
    assert([LMPrintSheet presentIn:win header:LMSizeHeader source:textSrc delegate:del] == nil);
    assert([LMReview presentIn:win header:LMSizeHeader title:@"Conflict"
                   explanation:@"Must not stack" confirm:@"OK" target:nil action:NULL] == nil);

    // Default printer selected; test summary, range validation, layout & compact/200%/RTL reflow.
    assert([[[sheet settings] destinationID] isEqualToString:@"Office_Laser"]);
    assert([[sheet summaryString] rangeOfString:@"sheets"].location != NSNotFound);

    [[sheet settings] setPageMode:LMPrintPagesRange];
    [[sheet settings] setRangeString:@"999"];
    [sheet setTextScale:1.0 touch:NO rightToLeft:NO];
    // Re-trigger control validation via range setting
    [sheet performSelector:@selector(recomputePaginationAndControls)];
    assert([[sheet resolvedPages] count] == 0);

    [[sheet settings] setRangeString:@"1–2, 3"];
    [[sheet settings] setCopies:2];
    [[sheet settings] setDuplex:LMPrintDuplexLongEdge];
    [sheet performSelector:@selector(recomputePaginationAndControls)];
    assert([[sheet resolvedPages] count] == 3);
    assert([[sheet summaryString] hasPrefix:@"4 sheets"]);

    // Reflow across compact 320, 200% text, and RTL without losing state
    [win setContentSize:NSMakeSize(320, 480)];
    [sheet setTextScale:2.0 touch:YES rightToLeft:YES];
    [sheet display];
    [win setContentSize:NSMakeSize(860, 620)];
    [sheet setTextScale:1.0 touch:NO rightToLeft:NO];
    [sheet display];
    assert([[sheet resolvedPages] count] == 3 && [[sheet settings] copies] == 2);

    // Save as PDF atomic write + symlink overwrite protection
    NSString *savedPDF = [workDir stringByAppendingPathComponent:@"saved.pdf"];
    NSString *symPDF = [workDir stringByAppendingPathComponent:@"link.pdf"];
    [@"target" writeToFile:[workDir stringByAppendingPathComponent:@"real.txt"]
                atomically:YES encoding:NSUTF8StringEncoding error:NULL];
    assert(symlink("real.txt", [symPDF fileSystemRepresentation]) == 0);
    assert(![sheet savePDFToPath:symPDF error:&err] && [err length] > 0);
    assert([sheet savePDFToPath:savedPDF error:&err] && err == nil);
    NSData *diskPDF = [NSData dataWithContentsOfFile:savedPDF];
    assert([diskPDF length] > 500 && memcmp([diskPDF bytes], "%PDF-", 5) == 0);

    // First spool attempt hits lostAckOnce -> transitions to Check Queue without closing!
    [sheet submitPrint:nil];
    for (int spin = 0; spin < 400 && ![sheet isUncertainAcknowledgement]; spin++) {
        pumpRunLoopStep(0.01);
    }
    assert([sheet isUncertainAcknowledgement]);
    assert(del->finishCount == 0);
    assert(![[NSFileManager defaultManager] fileExistsAtPath:[spoolDir stringByAppendingPathComponent:@"job-41.pdf"]]);

    // Invoking primary action in uncertain state runs Check Queue (System Settings -> Printers) and submits nothing!
    [sheet submitPrint:nil];
    assert(del->finishCount == 1 && del->lastOutcome == LMPrintOutcomeUncertain);
    assert([[NSFileManager defaultManager] fileExistsAtPath:
        [spoolDir stringByAppendingPathComponent:@"opened-printers-settings.txt"]]);

    // Reopening submits nothing automatically; explicit submission now queues cleanly (job 42).
    LMPrintSheet *sheet2 = [LMPrintSheet presentIn:win header:LMSizeHeader source:textSrc delegate:del];
    assert(sheet2 != nil && del->finishCount == 1);
    [[sheet2 settings] setCopies:2];
    [[sheet2 settings] setDuplex:LMPrintDuplexLongEdge];
    [[sheet2 settings] setMonochrome:YES];
    [sheet2 submitPrint:nil];
    for (int spin = 0; spin < 400 && del->finishCount < 2; spin++) {
        pumpRunLoopStep(0.01);
    }
    assert(del->lastOutcome == LMPrintOutcomeQueued && del->lastJobID == 42);
    NSData *metaData = [NSData dataWithContentsOfFile:[spoolDir stringByAppendingPathComponent:@"job-42.json"]];
    NSDictionary *meta = [NSJSONSerialization JSONObjectWithData:metaData options:0 error:NULL];
    assert([[meta objectForKey:@"printer"] isEqualToString:@"Office_Laser"]);
    assert([[meta objectForKey:@"copies"] integerValue] == 2);
    assert([[meta objectForKey:@"sides"] isEqualToString:@"two-sided-long-edge"]);
    assert([[meta objectForKey:@"colorMode"] isEqualToString:@"monochrome"]);
    assert([[NSFileManager defaultManager] fileExistsAtPath:[spoolDir stringByAppendingPathComponent:@"job-42.pdf"]]);

    canceledDuringDiscovery(win, textSrc);
    noticeStandsStill();

    [[NSFileManager defaultManager] removeItemAtPath:workDir error:NULL];
    [pool drain];
    return 0;
}
