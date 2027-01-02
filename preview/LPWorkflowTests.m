// SPDX-License-Identifier: GPL-2.0-or-later
// Native integration probe. The caller gives us a disposable state directory.
#import "LPViews.h"
#import "../kit/LumenNavigation.h"
#import "LPTestFiles.h"
#import "../kit/LumenForm.h"
#import "../kit/LumenScroll.h"
#import "../kit/LumenRecents.h"
#include <assert.h>
#include <sys/stat.h>

@interface NSButton (LPTestAccessibility)
- (BOOL)accessibilityPerformPress;
@end

@interface LMReview (LPTestAccessibility)
- (NSString *)accessibilityLabel;
@end

@interface LPWindowController (LPVersionTestCallbacks)
- (void)versionComparisonCommand:(NSString *)command version:(NSString *)identifier;
@end

@interface NSWindow (LPDocumentMenuTest)
- (NSMenu *)lumenDocumentMenu;
@end

static NSButton *findButtonNamed(NSView *root, NSString *title) {
    if ([root isKindOfClass:[NSButton class]] && [[(NSButton *)root title] isEqual:title])
        return (NSButton *)root;
    for (NSView *sub in [root subviews]) {
        NSButton *found = findButtonNamed(sub, title);
        if (found) return found;
    }
    return nil;
}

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

static BOOL isRecent(NSString *path) {
    for (NSDictionary *item in LMRecentItems())
        if ([[item objectForKey:@"path"] isEqual:path] && [[item objectForKey:@"apps"] objectForKey:@"Preview"])
            return YES;
    return NO;
}

static void waitForText(LPWindowController *owner) {
    NSDate *limit = [NSDate dateWithTimeIntervalSinceNow:20];
    while ([owner isRecognizingText] && [limit timeIntervalSinceNow] > 0)
        [[NSRunLoop currentRunLoop] runUntilDate:[NSDate dateWithTimeIntervalSinceNow:.02]];
    assert(![owner isRecognizingText]);
}
static void settle(double seconds) {
    [[NSRunLoop currentRunLoop] runUntilDate:[NSDate dateWithTimeIntervalSinceNow:seconds]];
}
static void waitForSearch(LPWindowController *owner) {
    for (NSDate *limit = [NSDate dateWithTimeIntervalSinceNow:10]; [owner isSearchingPDF] && [limit timeIntervalSinceNow] > 0;)
        settle(.01);
}
static NSUInteger pageBitmaps(void) {
    NSUInteger count = 0;
    NSString *runtime = [[[NSProcessInfo processInfo] environment] objectForKey:@"XDG_RUNTIME_DIR"];
    for (NSString *name in [[NSFileManager defaultManager] contentsOfDirectoryAtPath:runtime error:NULL])
        if ([name hasPrefix:@"lumen-preview-ocr-"]) count++;
    return count;
}
static void press(NSWindow *win, NSString *key, NSUInteger flags) {
    [win sendEvent:[NSEvent keyEventWithType:NSKeyDown location:NSZeroPoint modifierFlags:flags timestamp:1
        windowNumber:[win windowNumber] context:nil characters:key charactersIgnoringModifiers:key isARepeat:NO keyCode:0]];
}

// Pages: scan, selectable text, blank, vector ink, scan.
static void checkRecognition(LPWindowController *owner, NSString *fixtures) {
    NSWindow *win = [[owner canvasView] window];
    NSString *path = [fixtures stringByAppendingPathComponent:@"scans/Scanned.pdf"];
    assert([owner openDocumentAtPath:path]);
    LPDocument *doc = [owner document];
    LPTextNoticeView *notice = [owner textNotice];
    LPInspectorView *pane = [owner inspector];
    NSRect canvas = [[[owner canvasView] enclosingScrollView] frame];
    NSRect visible = [[owner canvasView] visibleRect];

    // The offer appears over the page and moves nothing.
    settle(.6);
    assert(![notice isHidden] && [[notice message] isEqual:@"Scanned page without selectable text"]);
    assert([[[notice actionButton] title] isEqual:@"Recognize Page Text"] && ![[notice dismissButton] isHidden]);
    assert(NSEqualRects(canvas, [[[owner canvasView] enclosingScrollView] frame]));
    assert(NSEqualRects(visible, [[owner canvasView] visibleRect]));
    assert(NSContainsRect(canvas, [notice frame]));
    [owner scrollToPage:1];
    settle(.8);
    assert([owner currentPage] == 1 && [notice isHidden]);
    [owner scrollToPage:0];
    settle(.6);
    assert(![notice isHidden]);

    // Cancel stops the child, keeps nothing and offers the page again.
    [[notice actionButton] performClick:nil];
    assert([owner isRecognizingText] && [[notice message] isEqual:@"Recognizing text on page 1…"]);
    assert([[[notice actionButton] title] isEqual:@"Cancel"] && [[notice dismissButton] isHidden]);
    settle(.15);
    [[notice actionButton] performClick:nil];
    assert(![owner isRecognizingText] && [doc recognizedTextForPage:0] == nil);
    settle(1);
    assert(pageBitmaps() == 0 && ![notice isHidden]);

    // Ctrl+Shift+T reads the page and opens its text.
    press(win, @"T", NSControlKeyMask|NSShiftKeyMask);
    assert([owner isRecognizingText]);
    waitForText(owner);
    assert([[doc recognizedTextForPage:0] rangeOfString:@"Report 4821"].length);
    assert([owner inspectorVisible] && [pane activeTab] == LPInspectorText);
    NSTextView *text = [pane recognizedTextView];
    assert(![text isHidden] && ![text isEditable] && [text isSelectable]);
    assert([[text string] isEqual:[doc recognizedTextForPage:0]]);
    assert(![doc isDirty] && pageBitmaps() == 0);
    settle(.6);
    assert([notice isHidden]);

    // Copy, from the pane, a selection and the page
    NSPasteboard *board = [NSPasteboard generalPasteboard];
    [findButtonNamed(pane, @"Copy Page Text") performClick:nil];
    assert([[board stringForType:NSStringPboardType] isEqual:[text string]]);
    assert([[owner bannerText] isEqual:@"Copied recognized text"]);
    [win makeFirstResponder:text];
    [text setSelectedRange:NSMakeRange(0, 6)];
    press(win, @"c", NSControlKeyMask);
    assert([[board stringForType:NSStringPboardType] isEqual:@"Harbor"]);
    press(win, @"\t", 0);
    assert([win firstResponder] != text);

    // Find outlines the page. Return never leaves the text pane for the search field.
    [owner applySearchQuery:@"harbor survey" preferringPage:-1];
    waitForSearch(owner);
    assert([[owner searchMatches] count] == 1 && ((LPSearchMatch *)[[owner searchMatches] lastObject])->wholePage);

    // The Editor draft is private and keeps an earlier one.
    NSString *drafts = [[[[NSProcessInfo processInfo] environment] objectForKey:@"XDG_STATE_HOME"]
        stringByAppendingPathComponent:@"lumenstep/preview-ocr"];
    [findButtonNamed(pane, @"Open in Editor") performClick:nil];
    [findButtonNamed(pane, @"Open in Editor") performClick:nil];
    NSArray *names = [[NSFileManager defaultManager] contentsOfDirectoryAtPath:drafts error:NULL];
    assert([names count] == 2);
    struct stat info;
    for (NSString *name in names)
        assert(!stat([[drafts stringByAppendingPathComponent:name] fileSystemRepresentation], &info) && (info.st_mode & 0777) == 0600);

    // The test session runs the real Assistant broker, which keeps the text as an unsent draft.
    [findButtonNamed(pane, @"Ask Assistant…") performClick:nil];
    assert([owner isRecognizingText]);
    waitForText(owner);
    assert(![owner bannerIsError] && [[owner bannerText] isEqual:@"Draft ready in Assistant. Nothing was sent."]);
    assert([[doc recognizedTextForPage:0] length]);

    // The whole document: only pages without text, with measured progress.
    [owner recognizeAllPages:nil];
    assert([owner isRecognizingText] && [[[LMLifetime shared] activities] count] == 1);
    assert([[owner recognitionStatus] hasSuffix:@"of 5 pages"]);
    waitForText(owner);
    waitForIdle();
    assert([[doc recognizedTextForPage:4] rangeOfString:@"Pier seven"].length);
    assert([doc recognizedTextForPage:1] == nil && [doc recognizedTextForPage:2] == nil && [doc recognizedTextForPage:3]);
    assert([[owner bannerText] isEqual:@"Recognized text on 1 page"] && [[owner progressIndicator] isHidden]);

    // Hide Text, then dismiss the offer for this document only.
    [findButtonNamed(pane, @"Hide Text") performClick:nil];
    assert(![owner inspectorVisible]);
    [doc setRecognizedText:nil forPage:0];
    [owner scrollToPage:1];
    settle(.3);
    [owner scrollToPage:0];
    settle(.8);
    assert(![notice isHidden]);
    [[notice dismissButton] performClick:nil];
    settle(.6);
    assert([notice isHidden]);
    [owner scrollToPage:4];
    [owner scrollToPage:0];
    settle(.6);
    assert([notice isHidden]);

    // Closing the tab cancels its work.
    [owner recognizePageText:nil];
    assert([owner isRecognizingText]);
    [owner closeTab:nil];
    assert(![owner isRecognizingText]);
    settle(1);
    assert(pageBitmaps() == 0);
}

static NSString *copied(void) { return [[NSPasteboard generalPasteboard] stringForType:NSStringPboardType]; }

// A PDF with a page that never ends: the window goes on answering, and nothing
// late lands on another document or another search. It has a run of its own,
// since the page keeps threads busy until the end.
static void checkEndlessPages(LPWindowController *owner) {
    NSString *path = [NSTemporaryDirectory() stringByAppendingPathComponent:@"endless.pdf"];
    assert([endlessPDF() writeToFile:path atomically:YES] && [owner openDocumentAtPath:path]);
    NSWindow *win = [[owner canvasView] window];
    NSSearchField *field = findSearchField([win contentView]);
    LPPagePatience = .8;
    [owner focusSearch:nil];
    [field setStringValue:@"harbor"];
    double start = [NSDate timeIntervalSinceReferenceDate];
    [owner searchSubmitted:field];
    assert([owner isSearchingPDF] && ![[owner searchMatches] count]);
    [field setStringValue:@"nowhere"];
    [owner searchSubmitted:field];      // instead of the first one
    [owner searchTimerTick:nil];
    assert([NSDate timeIntervalSinceReferenceDate] - start < .5);
    waitForSearch(owner);
    assert(![owner isSearchingPDF] && ![[owner searchMatches] count]);
    assert([[owner bannerText] hasPrefix:@"No matches in the pages that could be read"]);
    [field setStringValue:@"harbor"];
    [owner searchSubmitted:field];
    waitForSearch(owner);
    assert([[owner searchMatches] count] == 1 && ((LPSearchMatch *)[[owner searchMatches] lastObject])->pageIndex == 1);
    assert([[owner bannerText] hasPrefix:@"Some pages could not be searched"]);

    [owner scrollToPage:1];
    [owner copyPageTextAction:nil];
    settle(.3);
    assert([copied() hasPrefix:@"Harbor"]);
    press(win, @"\033", 0);
    assert(![[owner searchMatches] count]);

    // Another tab, or Cancel, ends the copy.
    LPPagePatience = 30;
    [owner scrollToPage:0];
    start = [NSDate timeIntervalSinceReferenceDate];
    [owner copyPageTextAction:nil];
    assert([NSDate timeIntervalSinceReferenceDate] - start < .5);
    settle(LMTimeActivityDelay / 1000. + .3);
    assert([[owner bannerText] isEqual:@"Reading page 1\u2026"] && findButtonNamed([win contentView], @"Cancel"));
    [owner dismissBanner:nil];
    settle(.2);
    assert(![owner bannerText] && [copied() hasPrefix:@"Harbor"]);
    [owner closeTab:nil];
    unlink([path fileSystemRepresentation]);
    fprintf(stderr, "Preview went on through a page that never ends\n");
}

static void testPen(LPWindowController *owner) {
    LPDocumentCanvasView *view = [owner canvasView];
    LPDocument *doc = [owner document];
    NSUInteger count = [doc totalAnnotationCount];
    LPAnnotationTool previous = [owner activeTool];
    [owner setActiveTool:LPToolFreehand];
    assert([view lumenAcceptsPen]);
    NSRect page = [view rectForPage:0];
    NSPoint a = [view convertPoint:NSMakePoint(NSMidX(page), NSMidY(page)) toView:nil];
    NSPoint b = NSMakePoint(a.x+40, a.y+20);
    [view lumenPen:@"enter" point:a pressure:0 tilt:NSZeroPoint eraser:NO time:1];
    [view lumenPen:@"down" point:a pressure:.25 tilt:NSZeroPoint eraser:NO time:1.1];
    [view lumenPen:@"move" point:b pressure:.75 tilt:NSZeroPoint eraser:NO time:1.2];
    [view displayIfNeeded];
    assert([doc totalAnnotationCount] == count);
    [view lumenPen:@"up" point:b pressure:0 tilt:NSZeroPoint eraser:NO time:1.3];
    LPAnnotation *ink = [[doc annotationsForPage:0] lastObject];
    assert([doc totalAnnotationCount] == count+1 && [ink->points count] == 2);
    assert([[ink->pressures firstObject] doubleValue] == .25 && [[ink->pressures lastObject] doubleValue] == .75);
    [view lumenPen:@"down" point:a pressure:1 tilt:NSZeroPoint eraser:YES time:2];
    [view lumenPen:@"cancel" point:a pressure:0 tilt:NSZeroPoint eraser:YES time:2.1];
    assert([doc totalAnnotationCount] == count+1);
    [view lumenPen:@"down" point:a pressure:1 tilt:NSZeroPoint eraser:YES time:3];
    [view lumenPen:@"up" point:a pressure:0 tilt:NSZeroPoint eraser:YES time:3.1];
    assert([doc totalAnnotationCount] == count);
    [owner undoAction:nil];
    assert([doc totalAnnotationCount] == count+1);
    [owner undoAction:nil];
    assert([doc totalAnnotationCount] == count);
    [view lumenPen:@"down" point:a pressure:.5 tilt:NSZeroPoint eraser:NO time:4];
    [view lumenPen:@"up" point:a pressure:0 tilt:NSZeroPoint eraser:NO time:4.1];
    [view lumenPen:@"leave" point:a pressure:0 tilt:NSZeroPoint eraser:NO time:4.2];
    ink = [[doc annotationsForPage:0] lastObject];
    assert([ink->points count] == 1 && !NSIsEmptyRect([[ink inkOutline] bounds]));
    [owner undoAction:nil];
    [owner setActiveTool:previous];
    assert([doc totalAnnotationCount] == count && [view lumenAcceptsPen] == (previous == LPToolFreehand));
}

static void saveViewPNG(NSView *view, NSString *destPath) {
    [view displayIfNeeded];
    NSRect bounds = [view bounds];
    if (NSIsEmptyRect(bounds)) return;
    NSBitmapImageRep *rep = [view bitmapImageRepForCachingDisplayInRect:bounds];
    if (!rep) return;
    [view cacheDisplayInRect:bounds toBitmapImageRep:rep];
    NSData *png = [rep representationUsingType:NSPNGFileType properties:nil];
    if ([png length]) [png writeToFile:destPath atomically:YES];
}

static NSPoint canvasPoint(LPWindowController *owner, NSPoint source, NSUInteger page) {
    LPDocumentCanvasView *canvas = [owner canvasView];
    LPDocument *doc = [owner document];
    NSPoint display = [doc displayPointFromSourcePoint:source onPage:page];
    NSSize size = [doc displaySizeForPage:page];
    NSRect rect = [canvas rectForPage:page];
    return NSMakePoint(NSMinX(rect)+display.x*NSWidth(rect)/size.width,
                       NSMinY(rect)+display.y*NSHeight(rect)/size.height);
}

static void capturePDFSelection(LPDocumentCanvasView *canvas, NSString *name) {
    NSString *out = [[[NSProcessInfo processInfo] environment] objectForKey:@"LUMEN_PREVIEW_OUT"] ?: @"/out";
    [canvas setNeedsDisplay:YES];
    [[canvas window] displayIfNeeded];
    settle(.15);
    NSTask *capture = [NSTask launchedTaskWithLaunchPath:@"/usr/bin/grim"
        arguments:[NSArray arrayWithObject:[out stringByAppendingPathComponent:name]]];
    for (int i = 0; i < 100 && [capture isRunning]; i++) settle(.05);
    assert(![capture isRunning]);
    assert([capture terminationStatus] == 0);
}

static void checkPDFSelection(LPWindowController *owner) {
    LPDocumentCanvasView *canvas = [owner canvasView];
    LPDocument *doc = [owner document];
    LPPageText *map = nil;
    for (NSDate *limit = [NSDate dateWithTimeIntervalSinceNow:10];
         !(map = [doc pageTextForPage:0 request:YES]) && [limit timeIntervalSinceNow] > 0;)
        settle(.01);
    assert(map && [map->bounds length] == [map->text length]*sizeof(NSRect));
    NSRange phrase = [map->text rangeOfString:@"LumenStep Native Document Preview"];
    assert(phrase.location != NSNotFound);
    const NSRect *boxes = [map->bounds bytes];
    NSRect glyph = boxes[phrase.location+1];
    assert(NSMidX(glyph) > 48 && NSMidX(glyph) < 100 && NSMidY(glyph) > 80 && NSMidY(glyph) < 110);
    NSPoint source = NSMakePoint(NSMidX(glyph), NSMidY(glyph));
    NSPoint point = canvasPoint(owner, source, 0);
    assert([canvas lumenTouchTextAt:point]);
    assert([canvas lumenTouchTextIndex:point] != NSNotFound);
    assert(![canvas lumenTouchTextAt:canvasPoint(owner, NSMakePoint(8, 8), 0)]);
    [canvas lumenTouchTextTap:point count:2];
    NSRange word = [canvas lumenTouchTextRange];
    assert(word.location == phrase.location && word.length == 9);
    press([canvas window], @"c", NSControlKeyMask);
    assert([copied() isEqual:@"LumenStep"]);
    NSUInteger offset = NSNotFound;
    NSString *sample = [canvas lumenTouchTextSample:word.location caret:&offset];
    assert([sample hasPrefix:@"Lumen"] && offset == 0);
    NSRect caret = [canvas lumenTouchTextCaret:word.location];
    assert(NSHeight(caret) >= NSHeight(glyph)*[owner zoomScale] - 1);
    NSUInteger other = [canvas lumenTouchTextIndex:canvasPoint(owner,
        NSMakePoint(NSMaxX(boxes[phrase.location+11])-.1, NSMidY(glyph)), 0)];
    assert(other == phrase.location+12);
    [canvas lumenTouchTextSelect:NSMakeRange(word.location, other-word.location)];
    [canvas copy:nil];
    assert([copied() isEqual:@"LumenStep Na"]);
    if (getenv("LUMEN_PREVIEW_SELECTION_ONLY")) {
        [canvas lumenTouchTextTap:point count:1];
        capturePDFSelection(canvas, @"native-pdf-selection-before.png");
    }
    [canvas lumenTouchTextTap:point count:3];
    assert(NSEqualRanges([canvas lumenTouchTextRange], phrase));
    if (getenv("LUMEN_PREVIEW_SELECTION_ONLY"))
        capturePDFSelection(canvas, @"native-pdf-selection.png");
    [owner zoomIn:nil];
    assert(NSEqualRanges([canvas lumenTouchTextRange], phrase) &&
           [canvas lumenTouchTextAt:canvasPoint(owner, source, 0)]);
    [owner zoomOut:nil];
    [owner rotateRight:nil];
    NSPoint turned = canvasPoint(owner, source, 0);
    assert(!NSEqualPoints(turned, point) && [canvas lumenTouchTextAt:turned]);
    [canvas lumenTouchTextTap:turned count:2];
    assert(NSEqualRanges([canvas lumenTouchTextRange], word));
    [owner undoAction:nil];

    NSUInteger before = [doc totalAnnotationCount];
    [canvas lumenTouchTextSelect:NSMakeRange(NSNotFound, 0)];
    [canvas lumenTouchHighlight:nil];
    assert([doc totalAnnotationCount] == before);
    NSRange second = [map->text rangeOfString:@"Lumen Preview unifies"];
    assert(second.location != NSNotFound);
    NSUInteger start = NSMaxRange(phrase) - 7;
    [canvas lumenTouchTextTap:point count:2];
    [canvas lumenTouchTextSelect:NSMakeRange(start, NSMaxRange(second) - start)];
    [canvas lumenTouchHighlight:nil];
    NSArray *annotations = [doc annotationsForPage:0];
    assert([doc totalAnnotationCount] == before + 2 && [doc isDirty]);
    assert([canvas lumenTouchTextRange].location == NSNotFound);
    LPAnnotation *first = [annotations objectAtIndex:[annotations count]-2];
    LPAnnotation *last = [annotations lastObject];
    assert(first->tool == LPToolHighlight && last->tool == LPToolHighlight);
    assert(NSMinX(first->rect) == NSMinX(boxes[start]) &&
           NSMaxX(last->rect) == NSMaxX(boxes[NSMaxRange(second)-1]));
    assert(NSMaxY(first->rect) < NSMinY(last->rect));
    if (getenv("LUMEN_PREVIEW_SELECTION_ONLY"))
        capturePDFSelection(canvas, @"native-pdf-highlight.png");
    [owner undoAction:nil];
    assert([doc totalAnnotationCount] == before);
    [owner redoAction:nil];
    assert([doc totalAnnotationCount] == before + 2);
    NSString *savedPath = [NSTemporaryDirectory() stringByAppendingPathComponent:
        [NSString stringWithFormat:@"preview-highlight-%@.pdf", [[NSProcessInfo processInfo] globallyUniqueString]]];
    assert([doc saveAsPDFToPath:savedPath error:NULL]);
    LPDocument *saved = [[[LPDocument alloc] initWithFilePath:savedPath password:nil error:NULL] autorelease];
    assert(saved && [saved totalAnnotationCount] == before + 2);
    [[NSFileManager defaultManager] removeItemAtPath:savedPath error:NULL];
    [owner undoAction:nil];
    assert([doc totalAnnotationCount] == before);

    [canvas selectAll:nil];
    assert([canvas lumenTouchTextRange].length == [map->text length]);
    [owner setActiveTool:LPToolHighlight];
    assert(![canvas lumenTouchTextEnabled] && [canvas lumenTouchTextRange].location == NSNotFound);
    [canvas lumenTouchHighlight:nil];
    assert([doc totalAnnotationCount] == before);
    [owner setActiveTool:LPToolSelect];
}

static void assertNoClippingInBar(NSView *view, CGFloat maxWidth) {
    for (NSView *sub in [view subviews]) {
        if ([sub isHidden]) continue;
        if ([sub isKindOfClass:[NSButton class]] || [sub isKindOfClass:[LMSegments class]]) {
            NSRect f = [sub frame];
            assert(NSMinX(f) >= -0.5 && NSMaxX(f) <= maxWidth + 0.5);
        }
    }
}

static void checkVersionHistory(LPWindowController *owner, NSString *fixtures, NSString *manualPath, BOOL reduced) {
    NSFileManager *fm = [NSFileManager defaultManager];
    NSDictionary *priv = [NSDictionary dictionaryWithObject:[NSNumber numberWithInt:0700]
                                                   forKey:NSFilePosixPermissions];
    NSString *vhRoot = [fixtures stringByAppendingPathComponent:@"vh-test"];
    [fm removeItemAtPath:vhRoot error:NULL];
    NSString *srcHome = [vhRoot stringByAppendingPathComponent:@"home"];
    NSString *histDir = [srcHome stringByAppendingPathComponent:@".history"];
    NSString *docsDir = [srcHome stringByAppendingPathComponent:@"Documents"];
    NSString *verDir = [vhRoot stringByAppendingPathComponent:@"versions"];
    NSString *revealLog = [vhRoot stringByAppendingPathComponent:@"revealed.txt"];
    NSString *savedV1 = [vhRoot stringByAppendingPathComponent:@"saved-v1.pdf"];
    NSString *copyOut = [vhRoot stringByAppendingPathComponent:@"exported-copy.pdf"];
    assert([fm createDirectoryAtPath:docsDir withIntermediateDirectories:YES attributes:priv error:NULL]);
    assert([fm createDirectoryAtPath:histDir withIntermediateDirectories:YES attributes:priv error:NULL]);
    assert([fm createDirectoryAtPath:verDir withIntermediateDirectories:YES attributes:priv error:NULL]);

    NSString *docPath = [docsDir stringByAppendingPathComponent:@"VersionManual.pdf"];
    assert([fm copyItemAtPath:manualPath toPath:docPath error:NULL]);
    NSData *origBytes = [NSData dataWithContentsOfFile:docPath];
    assert([origBytes length] > 0);

    setenv("LUMEN_PREVIEW_VERSIONS_DIR", [verDir fileSystemRepresentation], 1);
    setenv("LUMEN_HISTORY_DIR", [histDir fileSystemRepresentation], 1);
    setenv("LUMEN_HISTORY_SOURCE", [srcHome fileSystemRepresentation], 1);
    setenv("LUMEN_TEST_REVEAL_FILE", [revealLog fileSystemRepresentation], 1);
    setenv("LUMEN_PREVIEW_HISTORY_COPY_PATH", [copyOut fileSystemRepresentation], 1);

    LPDocument *previousDoc = [owner document];
    NSWindow *win = [[owner canvasView] window];
    NSSize origSize = [[win contentView] bounds].size;
    assert([owner openDocumentAtPath:docPath]);
    LPDocument *vhDoc = [owner document];
    assert(vhDoc && vhDoc != previousDoc && [vhDoc pageCount] == 3);

    // Header document title menu exposes Version History…, Save a Copy… and Reveal in Files.
    NSMenu *docMenu = [win lumenDocumentMenu];
    NSMenuItem *vhMenu = [docMenu itemWithTitle:@"Version History…"];
    NSMenuItem *copyMenu = [docMenu itemWithTitle:@"Save a Copy…"];
    NSMenuItem *revealMenu = [docMenu itemWithTitle:@"Reveal in Files"];
    assert(vhMenu && [vhMenu isEnabled]);
    assert(copyMenu && [copyMenu isEnabled]);
    assert(revealMenu && [revealMenu isEnabled]);
    [[revealMenu target] performSelector:[revealMenu action] withObject:revealMenu];
    assert([[NSString stringWithContentsOfFile:revealLog encoding:NSUTF8StringEncoding error:NULL]
            isEqual:[docPath stringByStandardizingPath]]);

    // Mutate (rotate + highlight annotation), then save a copy to preserve origBytes as "Before Save".
    NSUInteger baseAnnots = [vhDoc totalAnnotationCount];
    [owner rotateRight:nil];
    LPAnnotation *hl = [LPAnnotation annotationWithTool:LPToolHighlight page:0];
    hl->rect = NSMakeRect(60, 100, 220, 32);
    hl->colorHex = 0xf59e0b;
    assert([vhDoc addAnnotation:hl]);
    assert([vhDoc totalAnnotationCount] == baseAnnots + 1);
    assert([owner startExport:savedV1 format:LPExportFormatPDF save:YES]);
    waitForIdle();
    NSData *v1Bytes = [NSData dataWithContentsOfFile:savedV1];
    assert([v1Bytes length] > 0 && ![v1Bytes isEqual:origBytes]);

    // Rotate again so Current (180°) differs from both Assistant (90°) and Before Save (0°).
    [owner rotateRight:nil];
    assert([vhDoc stateForPage:0]->rotationDegrees == 180);

    // Seed two .history snapshots: an Assistant milestone and a later identical hourly snapshot.
    settle(0.05);
    NSTimeInterval now = [[NSDate date] timeIntervalSince1970];
    NSArray *snaps = [NSArray arrayWithObjects:
        [NSDictionary dictionaryWithObjectsAndKeys:
            @"20261229-120000-assistant", @"id",
            [NSNumber numberWithDouble:now + 0.02], @"ts",
            @"assistant", @"kind", nil],
        [NSDictionary dictionaryWithObjectsAndKeys:
            @"20261229-130000-hourly", @"id",
            [NSNumber numberWithDouble:now + 0.04], @"ts",
            @"hourly", @"kind",
            @"Saved automatically", @"label", nil],
        nil];
    for (NSDictionary *info in snaps) {
        NSString *sid = [info objectForKey:@"id"];
        NSString *sroot = [histDir stringByAppendingPathComponent:sid];
        NSString *sfile = [sroot stringByAppendingPathComponent:@"files/Documents/VersionManual.pdf"];
        assert([fm createDirectoryAtPath:[sfile stringByDeletingLastPathComponent]
             withIntermediateDirectories:YES attributes:priv error:NULL]);
        assert([v1Bytes writeToFile:sfile atomically:YES]);
        NSMutableDictionary *meta = [NSMutableDictionary dictionaryWithObjectsAndKeys:
            sid, @"id",
            [info objectForKey:@"ts"], @"timestamp",
            [info objectForKey:@"kind"], @"kind",
            @"local", @"source", nil];
        if ([info objectForKey:@"label"]) [meta setObject:[info objectForKey:@"label"] forKey:@"label"];
        NSData *json = [NSJSONSerialization dataWithJSONObject:meta options:0 error:NULL];
        NSString *mpath = [sroot stringByAppendingPathComponent:@"meta.json"];
        assert([json writeToFile:mpath atomically:YES]);
        assert(!chmod([mpath fileSystemRepresentation], 0600));
    }
    settle(0.10);

    // Open Version History with Ctrl+Alt+H.
    press(win, @"h", NSControlKeyMask | NSAlternateKeyMask);
    assert([owner isShowingVersionHistory]);
    LPVersionComparisonView *comp = [owner versionComparisonView];
    assert(comp != nil);
    assert([comp versionCount] == 2); // Duplicate hourly snapshot was collapsed.
    NSArray *rows = [comp versionEntries];
    assert([[[rows objectAtIndex:0] objectForKey:@"id"] isEqual:@"history:20261229-120000-assistant"]);
    assert([[[rows objectAtIndex:0] objectForKey:@"reason"] isEqual:@"File History · Before Assistant edit"]);
    assert([[[rows objectAtIndex:1] objectForKey:@"reason"] isEqual:@"Before Save"]);

    // Wide layout (>= 680): side-by-side panes, synchronized page & zoom.
    [win setContentSize:NSMakeSize(1180, 720)];
    assert(![comp isCompactLayout]);
    assert([[comp modeSegments] isHidden]);
    CGFloat fitZoom = [comp comparedZoomScale];
    assert(fitZoom > 0.1);
    [comp nextPagePressed:nil];
    assert([comp comparedPage] == 1);
    [comp zoomInPressed:nil];
    assert([comp comparedZoomScale] > fitZoom);
    [comp prevPagePressed:nil];
    [comp fitPressed:nil];
    assert([comp comparedPage] == 0);
    if (!reduced && [fm fileExistsAtPath:@"/work/build/preview"]) {
        saveViewPNG(comp, @"/work/build/preview/version-history-wide.png");
    }

    // Compact layout (< 680): labeled segmented toggle and zero clipping at 320px.
    [win setContentSize:NSMakeSize(320, 560)];
    assert([comp isCompactLayout]);
    assert(![[comp modeSegments] isHidden]);
    assert([comp compactSegmentIndex] == 1);
    assertNoClippingInBar(comp, 320.0);
    [comp selectCompactSegment:0];
    assert([comp compactSegmentIndex] == 0);
    [comp selectCompactSegment:1];
    assert([comp compactSegmentIndex] == 1);
    if (!reduced && [fm fileExistsAtPath:@"/work/build/preview"]) {
        saveViewPNG(comp, @"/work/build/preview/version-history-compact.png");
    }
    [win setContentSize:origSize];

    // Save a Copy… writes the selected historical version without altering the original file.
    [owner versionComparisonCommand:@"Save a Copy…" version:[comp selectedVersionID]];
    assert([[NSData dataWithContentsOfFile:copyOut] isEqual:v1Bytes]);
    assert([[NSData dataWithContentsOfFile:docPath] isEqual:origBytes]);

    // Escape closes Version History while leaving current edits untouched.
    press(win, @"\033", 0);
    assert(![owner isShowingVersionHistory]);
    assert([vhDoc stateForPage:0]->rotationDegrees == 180);
    assert([vhDoc totalAnnotationCount] == baseAnnots + 1);
    assert([[NSData dataWithContentsOfFile:docPath] isEqual:origBytes]);

    // Reopen, select "Before Save" (0°, unannotated), Restore -> captures Before Restore, Undo restores 180° + highlight.
    press(win, @"h", NSControlKeyMask | NSAlternateKeyMask);
    comp = [owner versionComparisonView];
    [comp selectVersionAtIndex:1];
    NSString *beforeSaveID = [comp selectedVersionID];
    [owner versionComparisonCommand:@"Restore This Version" version:beforeSaveID];
    assert(![owner isShowingVersionHistory]);
    assert([vhDoc isDirty]);
    assert([vhDoc stateForPage:0]->rotationDegrees == 0);
    assert([vhDoc totalAnnotationCount] == baseAnnots);
    assert([[NSData dataWithContentsOfFile:docPath] isEqual:origBytes]);

    // Verify "Before Restore" milestone was recorded in the timeline.
    press(win, @"h", NSControlKeyMask | NSAlternateKeyMask);
    comp = [owner versionComparisonView];
    assert([comp versionCount] == 3);
    assert([[[[comp versionEntries] objectAtIndex:0] objectForKey:@"reason"] isEqual:@"Before Restore"]);
    press(win, @"\033", 0);

    // One Ctrl+Z Undo restores 180° rotation and highlight annotation; Redo reapplies restore.
    [owner undoAction:nil];
    assert([vhDoc stateForPage:0]->rotationDegrees == 180);
    assert([vhDoc totalAnnotationCount] == baseAnnots + 1);
    [owner redoAction:nil];
    assert([vhDoc stateForPage:0]->rotationDegrees == 0);
    assert([vhDoc totalAnnotationCount] == baseAnnots);

    // Close the temporary VersionManual.pdf tab cleanly via Discard Changes.
    [owner closeTab:nil];
    LMReview *review = [LMReview activeIn:win];
    assert(review != nil);
    NSButton *discard = findButtonNamed(review, @"Discard Changes");
    assert(discard != nil);
    [discard performClick:nil];
    assert([owner document] == previousDoc);

    unsetenv("LUMEN_PREVIEW_HISTORY_COPY_PATH");
    unsetenv("LUMEN_TEST_REVEAL_FILE");
    unsetenv("LUMEN_HISTORY_SOURCE");
    unsetenv("LUMEN_HISTORY_DIR");
    unsetenv("LUMEN_PREVIEW_VERSIONS_DIR");
    [fm removeItemAtPath:vhRoot error:NULL];
}

int main(void) {
    NSAutoreleasePool *pool = [NSAutoreleasePool new];
    [NSApplication sharedApplication];
    LPWindowController *owner = [LPWindowController new];
    [owner startApplication];
    NSButton *openButton = [owner valueForKey:@"openBtn"];
    if (![owner document]) assert([[openButton window] firstResponder] == openButton);
    if (getenv("LUMEN_PREVIEW_ENDLESS")) {
        checkEndlessPages(owner);
        return 0;
    }
    NSString *home = [[[NSProcessInfo processInfo] environment] objectForKey:@"HOME"];
    NSString *fixtures = [home stringByAppendingPathComponent:@"preview-fixtures"];
    NSString *file = [fixtures stringByAppendingPathComponent:@"Large.png"];
    NSString *manualPath = [fixtures stringByAppendingPathComponent:@"LumenFieldManual.pdf"];
    if (getenv("LUMEN_PREVIEW_SELECTION_ONLY")) {
        assert([owner openDocumentAtPath:manualPath]);
        checkPDFSelection(owner);
        LPDocumentCanvasView *canvas = [owner canvasView];
        [canvas lumenTouchTextTap:canvasPoint(owner, NSMakePoint(60, 130), 0) count:1];
        assert([owner currentPage] == 2 && [canvas lumenTouchTextRange].location == NSNotFound);
        fprintf(stderr, "Preview PDF selection checks passed\n");
        [owner release];
        [pool drain];
        return 0;
    }
    assert([owner openDocumentAtPath:file]);
    assert(isRecent(file));
    LPDocument *doc = [owner document];
    assert([doc imageWidth]==6000 && [doc imageHeight]==4000);
    LPDocumentCanvasView *canvas = [owner canvasView];
    assert([[canvas window] firstResponder] == canvas);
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
    visible = [canvas visibleRect];
    fit = [canvas lumenZoomScale];
    NSPoint pointer = NSMakePoint(visible.origin.x+100,visible.origin.y+140);
    [canvas lumenSetZoom:fit at:pointer phase:LMZoomBegin];
    [canvas lumenSetZoom:fit*1.25 at:pointer phase:LMZoomChange];
    assert(fabs([canvas lumenZoomScale]-fit*1.25)<1e-6);
    [canvas lumenPanZoomBy:NSMakePoint(8,7)];
    [canvas lumenSetZoom:fit at:pointer phase:LMZoomCancel];
    assert(fabs([canvas lumenZoomScale]-fit)<1e-6 && NSEqualRects(visible,[canvas visibleRect]));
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
    NSString *broken = [fixtures stringByAppendingPathComponent:@"broken.pdf"];
    assert([@"Broken PDF" writeToFile:broken atomically:YES encoding:NSUTF8StringEncoding error:NULL]);
    assert(![owner openDocumentAtPath:broken] && !isRecent(broken));
    assert([owner document]==doc);
    // A picture that Assistant names and that has become a link to where keys are kept is refused, and so is one in a
    // folder that has. A person's own way to it stays open.
    NSString *keys = [home stringByAppendingPathComponent:@".ssh"], *card = [keys stringByAppendingPathComponent:@"card.png"];
    NSString *swapped = [fixtures stringByAppendingPathComponent:@"swapped.png"], *folder = [fixtures stringByAppendingPathComponent:@"shots"];
    NSFileManager *manager = [NSFileManager defaultManager];
    for (NSString *path in [NSArray arrayWithObjects:keys, swapped, folder, nil]) [manager removeItemAtPath:path error:NULL];
    [manager createDirectoryAtPath:keys withIntermediateDirectories:YES attributes:nil error:NULL];
    assert([manager copyItemAtPath:[fixtures stringByAppendingPathComponent:@"CoastalStudio.png"] toPath:card error:NULL]);
    assert([manager createSymbolicLinkAtPath:swapped withDestinationPath:card error:NULL]);
    assert([manager createSymbolicLinkAtPath:folder withDestinationPath:keys error:NULL]);
    for (NSString *path in [NSArray arrayWithObjects:swapped, [folder stringByAppendingPathComponent:@"card.png"], nil]) {
        [owner openURLs:[NSArray arrayWithObject:[[NSURL fileURLWithPath:path] absoluteString]] recordRecent:YES guarded:YES];
        waitForIdle();
        settle(.3);
        assert([owner document]==doc && !isRecent(path) && [owner bannerIsError]);
        assert([[owner bannerText] hasSuffix:@"is kept with sign-ins and keys, so it is not opened from here."]);
    }
    [owner openURLs:[NSArray arrayWithObject:[[NSURL fileURLWithPath:swapped] absoluteString]] recordRecent:NO guarded:NO];
    waitForIdle();
    settle(.3);
    assert([owner document]!=doc && [[owner document] imageWidth] > 0);
    [owner closeTab:nil];
    settle(.2);
    assert([owner document]==doc);
    assert(![owner openDocumentAtPath:broken]);
    // What happened and what to do are told apart, and a long name gives way in the middle.
    NSDictionary *look = [NSDictionary dictionaryWithObject:LMFont(18, YES) forKey:NSFontAttributeName];
    NSString *advice = nil;
    assert([owner bannerIsError] && [LPTroubleHeading([owner bannerText], 400, look, &advice)
        isEqual:@"“broken.pdf” could not be opened"] && [advice hasPrefix:@"The PDF is damaged"]);
    assert([LPTroubleHeading(@"“a. b.pdf” could not be opened. It is damaged. Try again.", 400, look, &advice)
        isEqual:@"“a. b.pdf” could not be opened"] && [advice isEqual:@"It is damaged. Try again."]);
    NSString *longName = [@"" stringByPaddingToLength:200 withString:@"Harbor 🛶 " startingAtIndex:0];
    NSString *heading = LPTroubleHeading([NSString stringWithFormat:@"“%@.pdf” could not be opened. Try again.", longName], 400, look, &advice);
    assert([heading hasPrefix:@"“Harbor"] && [heading hasSuffix:@".pdf” could not be opened"] && [heading UTF8String] &&
        [heading sizeWithAttributes:look].width <= 400);
    NSString *out = [fixtures stringByAppendingPathComponent:@"replace.png"];
    NSData *sentinel = [@"previous" dataUsingEncoding:NSUTF8StringEncoding];
    assert([sentinel writeToFile:out atomically:YES]);
    assert([owner startExport:out format:LPExportFormatPNG save:NO]);
    assert(![owner startExport:out format:LPExportFormatPNG save:NO]);
    assert(![owner canLeave]);
    assert(![owner lumenPrepareSessionExit]);
    NSString *pending = [fixtures stringByAppendingPathComponent:@"CoastalStudio.png"];
    assert(!isRecent(pending));
    assert([owner openDocumentAtPath:pending] && [owner document]==doc);
    assert(!isRecent(pending));
    [[[[LMLifetime shared] activities] firstObject] stop:owner];
    waitForIdle();
    assert([[NSData dataWithContentsOfFile:out] isEqual:sentinel] && [doc isDirty] && !isRecent(out));
    [[NSRunLoop currentRunLoop] runUntilDate:[NSDate dateWithTimeIntervalSinceNow:.1]];
    assert([[[owner document] filePath] isEqual:pending]);
    assert(isRecent(pending));
    [owner closeTab:nil];
    assert([owner document]==doc);
    [owner undoAction:nil];
    NSDictionary *automation = [owner lumenMCPPerform:@"open_page" arguments:
        [NSDictionary dictionaryWithObject:manualPath forKey:@"path"]];
    assert([[automation objectForKey:@"ok"] boolValue] && !isRecent(manualPath));
    LPDocument *manual = [owner document];
    [owner cycleTab:NO];
    assert([owner document]==doc && [owner zoomScale]<.25);
    assert([owner openDocumentAtPath:manualPath] && isRecent(manualPath));
    assert([owner document]==manual);
    NSPoint keyboard = NSMakePoint(-1,-1);
    [owner scrollToPage:0];
    checkPDFSelection(owner);
    [owner nextPage:nil];
    assert(![owner lumenNavigationTitle:-1 at:keyboard]);
    NSWindow *jumpWindow = [[owner canvasView] window];
    [jumpWindow makeFirstResponder:[owner canvasView]];
    press(jumpWindow, [NSString stringWithFormat:@"%C", (unichar)NSLeftArrowFunctionKey], NSAlternateKeyMask);
    assert([owner currentPage] == 1);
    [owner scrollToPage:0];
    NSUInteger linkedPage = [manual internalLinkPageAtDisplayPoint:NSMakePoint(60,130) onPage:0];
    assert(linkedPage == 2);
    [canvas lumenTouchTextTap:canvasPoint(owner, NSMakePoint(60, 130), 0) count:1];
    assert([owner currentPage] == linkedPage);
    assert([[owner lumenNavigationTitle:-1 at:keyboard] isEqual:@"Page 1"]);
    [owner cycleTab:NO];
    assert(![owner lumenNavigationTitle:-1 at:keyboard]);
    [owner cycleTab:YES];
    assert([owner document] == manual && [owner currentPage] == linkedPage);
    [owner zoomToFit:nil];
    NSRect pageArea = [canvas visibleRect];
    NSPoint onPage = [canvas convertPoint:NSMakePoint(NSMidX(pageArea), NSMidY(pageArea)) toView:nil];
    assert([[canvas enclosingScrollView] hasHorizontalScroller]);
    assert([jumpWindow lumenBeginNavigation:LMNavigateBack at:onPage]);
    [jumpWindow lumenUpdateNavigation:1];
    [jumpWindow lumenEndNavigation:YES];
    assert([owner currentPage] == 0 && [[owner lumenNavigationTitle:1 at:keyboard] isEqual:@"Page 3"]);
    [owner zoomSteps:16 at:onPage];
    assert(NSWidth([canvas bounds]) > NSWidth([canvas visibleRect]));
    assert(![jumpWindow lumenBeginNavigation:LMNavigateForward at:onPage]);
    [owner zoomToFit:nil];
    assert([jumpWindow lumenBeginNavigation:LMNavigateForward at:onPage]);
    [jumpWindow lumenUpdateNavigation:1];
    [jumpWindow lumenEndNavigation:YES];
    assert([owner currentPage] == linkedPage);
    [owner lumenNavigate:-1 at:keyboard];
    [owner jumpToPage:1];
    assert(![owner lumenNavigationTitle:1 at:keyboard]);
    [owner scrollToPage:0];
    [owner rotateRight:nil];
    NSString *pdf = [fixtures stringByAppendingPathComponent:@"saved.pdf"];
    assert([owner startExport:pdf format:LPExportFormatPDF save:YES]);
    [owner rotateRight:nil];
    waitForIdle();
    assert([[owner document] isDirty] && isRecent(pdf));
    LPDocument *saved = [[LPDocument alloc] initWithFilePath:pdf password:nil error:NULL];
    assert(saved && [saved displaySizeForPage:0].width==792);
    [saved release];
    [owner undoAction:nil];
    assert(![[owner document] isDirty]);
    NSString *printCopy = [fixtures stringByAppendingPathComponent:@"printed.pdf"];
    setenv("LUMEN_PREVIEW_SESSION", "1", 1);
    setenv("LUMEN_PRINT_SAVE_PDF_PATH", [printCopy fileSystemRepresentation], 1);
    [owner printDocumentAction:nil];
    NSWindow *printWindow = [[owner canvasView] window];
    NSButton *savePDF = findButtonNamed([LMPrintSheet activeIn:printWindow], @"Save PDF…");
    assert(savePDF && [savePDF isEnabled]);
    [savePDF performClick:nil];
    assert(isRecent(printCopy));
    [[NSRunLoop currentRunLoop] runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.35]];
    unsetenv("LUMEN_PRINT_SAVE_PDF_PATH");
    unsetenv("LUMEN_PREVIEW_SESSION");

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

    testPen(owner);
    // 3. Direct Markup -> Crop sub-bar exchange
    [owner toggleCropMode:nil];
    assert([owner cropBarVisible] && ![owner markupBarVisible]);
    if (reduced) {
        assert([owner revealedMarkupBarHeight] == 0 && [owner revealedCropBarHeight] == 48);
    } else {
        // One slow frame can use up a fixed wait, so poll for the first movement.
        NSDate *revealLimit = [NSDate dateWithTimeIntervalSinceNow:0.25];
        do [[NSRunLoop currentRunLoop] runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.03]];
        while ([owner revealedCropBarHeight] <= 0 && [revealLimit timeIntervalSinceNow] > 0);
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

    // Automatic folds and temporary navigation must leave the wide preference intact.
    NSWindow *win = [canvas window];
    NSSize origWinSize = [[win contentView] bounds].size;
    [win setContentSize:NSMakeSize(1180, 720)];
    [owner resetSidebar:nil];
    assert([owner sidebarVisible] && [owner sidebarWidth] == LMLayoutNavigationInitial);
    [owner resizePane:LMNavigation by:-180 finished:NO];
    assert([owner sidebarVisible] && [owner sidebarWidth] > 0 && [owner sidebarWidth] < LMLayoutNavigationMin);
    [owner resizePane:LMNavigation by:40 finished:NO];
    assert([owner sidebarWidth] == LMLayoutNavigationInitial+40);
    [owner resizePane:LMNavigation by:0 finished:YES];
    assert([owner sidebarWidth] == LMLayoutNavigationInitial);
    [owner resizePane:LMNavigation by:40 finished:YES];
    [win setContentSize:NSMakeSize(760, 920)];
    assert(![owner sidebarVisible]);
    [owner toggleSidebar:nil];
    assert([owner sidebarVisible]);
    [owner sidebarPageChosen];
    assert(![owner sidebarVisible]);
    [win setContentSize:NSMakeSize(1180, 720)];
    assert([owner sidebarWidth] == LMLayoutNavigationInitial+40);
    [owner toggleSidebar:nil];
    [win setContentSize:NSMakeSize(360, 620)];
    [owner toggleSidebar:nil];
    assert([owner sidebarWidth] == NSWidth([[win contentView] bounds]));
    [owner lumenNavigate:-1 at:keyboard];
    assert(![owner sidebarVisible]);
    [owner toggleInspector:nil];
    assert([owner inspectorVisible] && [[owner lumenNavigationTitle:-1 at:keyboard] isEqual:@"Back"]);
    [owner lumenNavigate:-1 at:keyboard];
    assert(![owner inspectorVisible]);
    [win setContentSize:NSMakeSize(1180, 720)];
    assert(![owner sidebarVisible]);
    [owner resetSidebar:nil];

    // 4b. Inline Find sub-bar spring disclosure at compact/medium width (<1030)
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
    [owner scrollToPage:0];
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
    NSUInteger matchPage = [owner currentPage];
    assert(matchPage > 0 && [[owner lumenNavigationTitle:-1 at:keyboard] isEqual:@"Page 1"]);
    [owner lumenNavigate:-1 at:keyboard];
    assert([owner currentPage] == 0);
    [owner lumenNavigate:1 at:keyboard];
    assert([owner currentPage] == matchPage);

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
    checkRecognition(owner, fixtures);
    assert([owner document]==doc);
    checkVersionHistory(owner, fixtures, manualPath, reduced);
    assert([owner document]==doc);

    // 7. Frictionless window close, explicit Ctrl+W tab close review, session exit & checkpoint failure
    assert([owner openDocumentAtPath:pending]);
    assert([[[owner document] filePath] isEqual:pending]);
    [owner cycleTab:NO];
    assert([owner document]==doc);
    [owner rotateRight:nil];
    assert([doc isDirty] && [doc displaySizeForPage:0].width == 4000);

    // Explicit tab close (Ctrl+W) on a dirty tab MUST present the single-tab review sheet
    [owner closeTab:nil];
    assert([LMReview activeIn:win] != nil);
    assert(![owner lumenPrepareSessionExit]);
    // windowShouldClose: while a review sheet is open cancels the sheet and keeps the window open
    assert(![owner windowShouldClose:win]);
    assert([LMReview activeIn:win] == nil);

    // Desktop session exit flushes dirty drafts silently without opening a modal
    assert([owner lumenPrepareSessionExit]);
    assert([LMReview activeIn:win] == nil);

    // Unwritable state directory: checkpoint failure blocks window close / quit with "Close without saving?"
    NSString *stateRoot = [[[NSProcessInfo processInfo] environment] objectForKey:@"XDG_STATE_HOME"];
    NSString *stateDir = [stateRoot stringByAppendingPathComponent:@"lumenstep/preview"];
    assert(chmod([stateDir fileSystemRepresentation], 0500) == 0);
    assert(![owner lumenPrepareSessionExit]);
    assert([LMReview activeIn:win] == nil);
    assert(![owner windowShouldClose:win]);
    LMReview *failSheet = [LMReview activeIn:win];
    assert(failSheet != nil && [[failSheet accessibilityLabel] isEqual:@"Close without saving?"]);
    // Cancel via windowShouldClose: keeps Preview open
    assert(![owner windowShouldClose:win]);
    assert([LMReview activeIn:win] == nil);
    // Quit path also surfaces checkpoint failure sheet
    assert(![owner canLeave]);
    failSheet = [LMReview activeIn:win];
    assert(failSheet != nil && [[failSheet accessibilityLabel] isEqual:@"Close without saving?"]);
    assert([LMReview cancelActiveIn:win]);
    assert(chmod([stateDir fileSystemRepresentation], 0700) == 0);

    // Scrollable LumenTabStrip overflow (12+ tabs), All Tabs count pill, wheel scroll & background close
    NSMutableArray *extraFiles = [NSMutableArray array];
    for (int i = 0; i < 11; i++) {
        NSString *copyPath = [fixtures stringByAppendingPathComponent:
            [NSString stringWithFormat:@"OverflowTab-%02d.png", i + 1]];
        [[NSFileManager defaultManager] removeItemAtPath:copyPath error:NULL];
        assert([[NSFileManager defaultManager] copyItemAtPath:pending toPath:copyPath error:NULL]);
        [extraFiles addObject:copyPath];
        assert([owner openDocumentAtPath:copyPath]);
    }
    assert([[owner tabScrollView] isOverflowing]);
    assert([[owner allTabsButton] isOverflowing] && [[owner allTabsButton] tabCount] == 13);
    [[owner tabScrollView] setScrollOffset:0.0 animated:NO];
    assert(![[owner tabScrollView] fadeLeadingVisible] && [[owner tabScrollView] fadeTrailingVisible]);
    NSEvent *wheelEv = [NSEvent mouseEventWithType:NSScrollWheel location:NSMakePoint(180, 20)
        modifierFlags:0 timestamp:1 windowNumber:[win windowNumber] context:nil eventNumber:1
        clickCount:1 pressure:1 buttonNumber:0 deltaX:0 deltaY:-2 deltaZ:0];
    [[owner tabScrollView] scrollWheel:wheelEv];
    assert([[owner tabScrollView] scrollOffset] > 20.0);
    [owner moveTabLeft:nil];
    [owner moveTabRight:nil];
    // Return to primary dirty document and close the 11 extra tabs cleanly
    assert([owner openDocumentAtPath:file]);
    for (NSString *copyPath in extraFiles) {
        assert([owner openDocumentAtPath:copyPath]);
        [owner closeTab:nil];
        [[NSFileManager defaultManager] removeItemAtPath:copyPath error:NULL];
    }
    assert([owner openDocumentAtPath:file]);
    assert(![[owner tabScrollView] isOverflowing] && ![[owner allTabsButton] isOverflowing]);

    // Silent window close with dirty edits flushes drafts + session.plist and returns YES with zero prompt
    assert([owner windowShouldClose:win]);
    assert([LMReview activeIn:win] == nil);
    [win close];
    [owner release];
    owner = nil;

    // Reopen with NO file arguments: restores both tabs, active dirty tab and its rotation draft
    assert(LMRecentForget([NSArray arrayWithObjects:file, pending, nil]));
    LPWindowController *restored = [LPWindowController new];
    [restored startApplication];
    assert(!isRecent(file) && !isRecent(pending));
    NSWindow *rwin = [[restored canvasView] window];
    assert([[[restored document] filePath] isEqual:file]);
    assert([[restored document] isDirty]);
    assert([[restored document] displaySizeForPage:0].width == 4000);
    // Second tab was also restored
    [restored cycleTab:NO];
    assert([[[restored document] filePath] isEqual:pending]);
    assert(![[restored document] isDirty]);
    // Explicitly closing the clean tab updates session.plist so it does not resurrect
    [restored closeTab:nil];
    assert([[[restored document] filePath] isEqual:file]);
    NSString *sessionPath = [stateDir stringByAppendingPathComponent:@"session.plist"];
    NSDictionary *sess = [NSPropertyListSerialization propertyListWithData:
        [NSData dataWithContentsOfFile:sessionPath] options:0 format:NULL error:NULL];
    assert([sess isKindOfClass:[NSDictionary class]] && [[sess objectForKey:@"tabs"] count] == 1);
    assert([[[sess objectForKey:@"tabs"] firstObject] isEqual:file]);

    // Verify clicking "Close Without Saving" on checkpoint failure allows closing
    assert(chmod([stateDir fileSystemRepresentation], 0500) == 0);
    assert(![restored windowShouldClose:rwin]);
    failSheet = [LMReview activeIn:rwin];
    assert(failSheet != nil && [[failSheet accessibilityLabel] isEqual:@"Close without saving?"]);
    NSButton *closeAnyway = findButtonNamed(failSheet, @"Close Without Saving");
    assert(closeAnyway != nil);
    [closeAnyway performClick:nil];
    assert(![rwin isVisible] && [restored canLeave]);
    assert(chmod([stateDir fileSystemRepresentation], 0700) == 0);

    fprintf(stderr,"Preview workflow checks passed (reducedMotion=%d)\n", (int)reduced);
    [restored release];
    [pool drain];
    return 0;
}
