// SPDX-License-Identifier: GPL-2.0-or-later
// Native integration probe. The caller gives us a disposable state directory.
#import "LPViews.h"
#include <assert.h>

@interface NSButton (LPTestAccessibility)
- (BOOL)accessibilityPerformPress;
@end

static NSSearchField *findSearchField(NSView *root) {
    if ([root isKindOfClass:[NSSearchField class]]) return (NSSearchField *)root;
    for (NSView *sub in [root subviews]) {
        NSSearchField *found = findSearchField(sub);
        if (found) return found;
    }
    return nil;
}

static void waitForIdle(void) {
    NSDate *limit = [NSDate dateWithTimeIntervalSinceNow:20];
    while ([[[LMLifetime shared] activities] count] && [limit timeIntervalSinceNow]>0)
        [[NSRunLoop currentRunLoop] runUntilDate:[NSDate dateWithTimeIntervalSinceNow:.02]];
    assert(![[[LMLifetime shared] activities] count]);
}

int main(void) {
    NSAutoreleasePool *pool = [NSAutoreleasePool new];
    [NSApplication sharedApplication];
    LPWindowController *owner = [LPWindowController new];
    [owner startApplication];
    NSString *file = @"/tmp/preview-fixtures/Large.png";
    assert([owner openDocumentAtPath:file]);
    LPDocument *doc = [owner document];
    assert([doc imageWidth]==6000 && [doc imageHeight]==4000);
    LPDocumentCanvasView *canvas = [owner canvasView];
    CGFloat fit = [owner zoomScale];
    assert(fit<.25);
    [owner zoomIn:nil];
    assert(fabs([owner zoomScale]-fit*1.1)<1e-6);
    [owner zoomOut:nil];
    assert(fabs([owner zoomScale]-fit)<1e-6);
    [owner zoomActualSize:nil];
    [canvas scrollPoint:NSMakePoint(300,400)];
    [owner zoomSteps:1 at:NSMakePoint(100,140)];
    NSRect visible = [canvas visibleRect];
    NSRect rect = [canvas rectForPage:0];
    assert(fabs((visible.origin.x+100-rect.origin.x)/1.1-(400-16))<1);
    assert(fabs((visible.origin.y+140-rect.origin.y)/1.1-(540-16))<1);
    [owner setStatusBanner:@"Copied" isError:NO];
    assert(NSEqualRects(visible,[canvas visibleRect]));
    [owner setStatusBanner:nil isError:NO];
    assert(NSEqualRects(visible,[canvas visibleRect]));
    [owner zoomToFit:nil];
    [owner beginAdjustment];
    LPImageAdjustments value = LPDefaultAdjustments();
    for (int i=1;i<=100;i++) {
        value.brightness=i/100.f;
        [owner previewAdjustment:value];
    }
    [owner endAdjustment];
    assert([doc isDirty] && [doc imageAdjustments].brightness==1);
    [owner undoAction:nil];
    assert(![doc canUndo] && ![doc isDirty] && LPAdjustmentsAreIdentity([doc imageAdjustments]));
    [owner redoAction:nil];
    assert([doc imageAdjustments].brightness==1);
    assert(![owner openDocumentAtPath:@"/tmp/preview-fixtures/broken.pdf"]);
    assert([owner document]==doc);
    NSString *out = @"/tmp/preview-fixtures/replace.png";
    NSData *sentinel = [@"previous" dataUsingEncoding:NSUTF8StringEncoding];
    assert([sentinel writeToFile:out atomically:YES]);
    assert([owner startExport:out format:LPExportFormatPNG save:NO]);
    assert(![owner startExport:out format:LPExportFormatPNG save:NO]);
    assert(![owner canLeave]);
    NSString *pending = @"/tmp/preview-fixtures/CoastalStudio.png";
    assert([owner openDocumentAtPath:pending] && [owner document]==doc);
    [[[[LMLifetime shared] activities] firstObject] stop:owner];
    waitForIdle();
    assert([[NSData dataWithContentsOfFile:out] isEqual:sentinel] && [doc isDirty]);
    [[NSRunLoop currentRunLoop] runUntilDate:[NSDate dateWithTimeIntervalSinceNow:.1]];
    assert([[[owner document] filePath] isEqual:pending]);
    [owner closeTab:nil];
    assert([owner document]==doc);
    [owner undoAction:nil];
    assert([owner openDocumentAtPath:@"/tmp/preview-fixtures/LumenFieldManual.pdf"]);
    LPDocument *manual = [owner document];
    [owner cycleTab:NO];
    assert([owner document]==doc && [owner zoomScale]<.25);
    assert([owner openDocumentAtPath:@"/tmp/preview-fixtures/LumenFieldManual.pdf"]);
    assert([owner document]==manual);
    [owner rotateRight:nil];
    NSString *pdf = @"/tmp/preview-fixtures/saved.pdf";
    assert([owner startExport:pdf format:LPExportFormatPDF save:YES]);
    [owner rotateRight:nil];
    waitForIdle();
    assert([[owner document] isDirty]);
    LPDocument *saved = [[LPDocument alloc] initWithFilePath:pdf password:nil error:NULL];
    assert(saved && [saved displaySizeForPage:0].width==792);
    [saved release];
    [owner undoAction:nil];
    assert(![[owner document] isDirty]);

    // --- Expressive Motion, Sub-Bar Disclosures, Marks & Search Progress Checks ---
    BOOL reduced = LMReducedMotion();

    // 1. Markup sub-bar spring disclosure + mid-flight velocity-preserving reversal + viewport anchor
    assert(![owner markupBarVisible] && [owner revealedMarkupBarHeight] == 0);
    [owner zoomFitWidth:nil];
    [canvas scrollPoint:NSMakePoint(0, 120)];
    NSPoint anchoredScroll = [canvas visibleRect].origin;

    [owner toggleMarkupBar:nil];
    assert([owner markupBarVisible]);
    if (reduced) {
        assert([owner revealedMarkupBarHeight] == 48);
        assert(fabs([owner markupDisclosureVelocity]) < 1e-6);
    } else {
        NSDate *midLimit = [NSDate dateWithTimeIntervalSinceNow:0.3];
        while ([owner revealedMarkupBarHeight] < 12 && [midLimit timeIntervalSinceNow] > 0) {
            [[NSRunLoop currentRunLoop] runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.008]];
        }
        CGFloat midH = [owner revealedMarkupBarHeight];
        double velBeforeReverse = [owner markupDisclosureVelocity];
        assert(midH > 0 && midH < 48);
        assert(velBeforeReverse > 0);

        // Reverse mid-flight: position and velocity must be retained without snapping
        [owner toggleMarkupBar:nil];
        assert(![owner markupBarVisible]);
        CGFloat revH = [owner revealedMarkupBarHeight];
        assert(revH >= midH && revH < 48);
        assert(fabs([owner markupDisclosureVelocity]) > 1.0);

        NSDate *settleLimit = [NSDate dateWithTimeIntervalSinceNow:1.0];
        while ([owner revealedMarkupBarHeight] > 0 && [settleLimit timeIntervalSinceNow] > 0) {
            [[NSRunLoop currentRunLoop] runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.01]];
        }
        assert([owner revealedMarkupBarHeight] == 0);

        // Re-open Markup fully and let it settle
        [owner toggleMarkupBar:nil];
        settleLimit = [NSDate dateWithTimeIntervalSinceNow:1.0];
        while (([owner revealedMarkupBarHeight] != 48 || fabs([owner markupDisclosureVelocity]) > 1.0) &&
               [settleLimit timeIntervalSinceNow] > 0) {
            [[NSRunLoop currentRunLoop] runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.01]];
        }
        assert([owner revealedMarkupBarHeight] == 48);
    }
    // Viewport scroll offset stays cleanly anchored across sub-bar disclosures
    assert(fabs([canvas visibleRect].origin.y - anchoredScroll.y) < 1.0);

    // 2. Traveling asymmetric tool selection mark (Select -> Pen -> Highlight reversal)
    assert([owner activeTool] == LPToolSelect);
    NSRect selectMark = [owner currentToolSelectionRect];
    assert(NSWidth(selectMark) >= 32);
    [owner setActiveTool:LPToolFreehand];
    assert([owner activeTool] == LPToolFreehand); // Frame 0 command state update
    if (reduced) {
        NSRect penMark = [owner currentToolSelectionRect];
        assert(NSMinX(penMark) > NSMaxX(selectMark));
    } else {
        [[NSRunLoop currentRunLoop] runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.025]];
        NSRect stretchedMark = [owner currentToolSelectionRect];
        // Advancing edge leads trailing edge, stretching the pill across intermediate tools
        assert(NSWidth(stretchedMark) > NSWidth(selectMark) + 20.0);
        // Mid-flight reversal to Highlight preserves continuity
        [owner setActiveTool:LPToolHighlight];
        assert([owner activeTool] == LPToolHighlight);
        NSRect reversedMark = [owner currentToolSelectionRect];
        assert(fabs(NSMaxX(reversedMark) - NSMaxX(stretchedMark)) < 40.0);
        [[NSRunLoop currentRunLoop] runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.35]];
        NSRect settledHighlight = [owner currentToolSelectionRect];
        assert(NSMinX(settledHighlight) > NSMinX(selectMark) && NSWidth(settledHighlight) < NSWidth(stretchedMark));
    }

    // 3. Direct Markup -> Crop sub-bar exchange
    [owner toggleCropMode:nil];
    assert([owner cropBarVisible] && ![owner markupBarVisible]);
    if (reduced) {
        assert([owner revealedMarkupBarHeight] == 0 && [owner revealedCropBarHeight] == 48);
    } else {
        [[NSRunLoop currentRunLoop] runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.03]];
        assert([owner revealedCropBarHeight] > 0);
        NSDate *cropLimit = [NSDate dateWithTimeIntervalSinceNow:1.0];
        while (([owner revealedCropBarHeight] != 48 || [owner revealedMarkupBarHeight] != 0) &&
               [cropLimit timeIntervalSinceNow] > 0) {
            [[NSRunLoop currentRunLoop] runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.01]];
        }
        assert([owner revealedMarkupBarHeight] == 0 && [owner revealedCropBarHeight] == 48);
    }
    [owner cancelCropAction:nil];
    if (reduced) {
        assert([owner revealedCropBarHeight] == 0);
    } else {
        NSDate *closeCropLimit = [NSDate dateWithTimeIntervalSinceNow:1.0];
        while ([owner revealedCropBarHeight] > 0 && [closeCropLimit timeIntervalSinceNow] > 0) {
            [[NSRunLoop currentRunLoop] runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.01]];
        }
        assert([owner revealedCropBarHeight] == 0);
    }

    // 4. Sidebar LMSegments mode switcher (Pages <-> Outline)
    LMSegments *sideSegs = [owner sidebarModeSegments];
    assert(sideSegs != nil && [sideSegs selectedIndex] == 0);
    [[sideSegs buttonAtIndex:1] accessibilityPerformPress];
    assert([sideSegs selectedIndex] == 1);
    [[sideSegs buttonAtIndex:0] accessibilityPerformPress];
    assert([sideSegs selectedIndex] == 0);

    // 4b. Inline Find sub-bar spring disclosure at compact/medium width (<1030)
    NSWindow *win = [canvas window];
    NSSize origWinSize = [[win contentView] bounds].size;
    [win setContentSize:NSMakeSize(780, 720)];
    assert([owner revealedFindBarHeight] == 0);
    [owner focusSearch:nil];
    if (reduced) {
        assert([owner revealedFindBarHeight] == 48);
    } else {
        NSDate *findLimit = [NSDate dateWithTimeIntervalSinceNow:1.0];
        BOOL sawIntermediate = NO;
        while ([owner revealedFindBarHeight] != 48 && [findLimit timeIntervalSinceNow] > 0) {
            CGFloat fh = [owner revealedFindBarHeight];
            if (fh > 0 && fh < 48) sawIntermediate = YES;
            [[NSRunLoop currentRunLoop] runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.008]];
        }
        assert(sawIntermediate && [owner revealedFindBarHeight] == 48);
    }
    [win setContentSize:origWinSize];

    // 5. Incremental multi-page PDF search indexing & LMProgress (zero premature "No matches" flash)
    [owner setSearchPagesPerSlice:1];
    [owner focusSearch:nil];
    NSSearchField *sf = findSearchField([win contentView]);
    assert(sf != nil);
    [sf setStringValue:@"Calibration"];
    [owner searchSubmitted:sf];
    assert([owner isSearchingPDF]);
    // Page 0 had 0 matches for "Calibration", MUST NOT flash "No matches" while pages 1-2 are in flight!
    assert(![[owner bannerText] isEqual:@"No matches in this PDF"]);
    assert(![[owner progressIndicator] isHidden]);
    assert([[owner progressIndicator] displayedFraction] <= (1.0 / 3.0) + 0.01);
    NSDate *searchLimit = [NSDate dateWithTimeIntervalSinceNow:2.0];
    while ([owner isSearchingPDF] && [searchLimit timeIntervalSinceNow] > 0) {
        [[NSRunLoop currentRunLoop] runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.01]];
    }
    assert(![owner isSearchingPDF]);
    assert([[owner searchMatches] count] >= 1);
    assert([[owner progressIndicator] isHidden]);

    // Search for a truly absent term: must only announce "No matches" after all 3 pages finish
    [sf setStringValue:@"AbsentToken98765"];
    [owner searchSubmitted:sf];
    assert([owner isSearchingPDF]);
    assert(![[owner bannerText] isEqual:@"No matches in this PDF"]);
    searchLimit = [NSDate dateWithTimeIntervalSinceNow:2.0];
    while ([owner isSearchingPDF] && [searchLimit timeIntervalSinceNow] > 0) {
        [[NSRunLoop currentRunLoop] runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.01]];
    }
    assert(![owner isSearchingPDF]);
    assert([[owner bannerText] isEqual:@"No matches in this PDF"]);
    assert([[owner progressIndicator] isHidden]);
    [owner setSearchPagesPerSlice:0];
    [owner setStatusBanner:nil isError:NO];

    // 6. Live appearance refresh notification safety
    [[NSNotificationCenter defaultCenter] postNotificationName:LMAppearanceDidChangeNotification object:nil];

    [owner closeTab:nil];
    assert([owner document]==doc);
    fprintf(stderr,"Preview workflow checks passed (reducedMotion=%d)\n", (int)reduced);
    [owner release];
    [pool drain];
    return 0;
}
