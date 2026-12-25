// SPDX-License-Identifier: GPL-2.0-or-later
// Headless unit & integration tests for Lumen Preview's PDF/Image/Export engine.
#import "LPModels.h"
#import "LPViews.h"
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>
#include <math.h>
#include <sys/stat.h>

static int gPassed = 0;
static int gFailed = 0;

#define CHECK(cond, msg) do { \
    if (cond) { \
        gPassed++; \
    } else { \
        gFailed++; \
        fprintf(stderr, "FAIL [%s:%d]: %s\n", __FILE__, __LINE__, (msg)); \
    } \
} while (0)

static NSMenuItem *menuItem(SEL action) {
    return [[[NSMenuItem alloc] initWithTitle:@"" action:action keyEquivalent:@""] autorelease];
}

// `scans` is written by desktop/test_preview_ocr.py: scan, text, blank, vector ink, scan.
static void testRecognition(NSString *scans, NSString *textPath, NSString *imagePath, NSString *outDir) {
    NSString *path = [scans stringByAppendingPathComponent:@"Scanned.pdf"];
    NSString *lockedPath = [scans stringByAppendingPathComponent:@"Locked.pdf"];
    NSError *err = nil;
    LPDocument *doc = [[[LPDocument alloc] initWithFilePath:path password:nil error:&err] autorelease];
    CHECK([doc pageCount] == 5, "Load scanned PDF fixture");
    BOOL scanned[] = {YES, NO, NO, YES, YES}, text[] = {NO, YES, NO, NO, NO};
    for (NSUInteger pass = 0; pass < 2; pass++)
        for (NSUInteger i = 0; i < 5; i++) {
            CHECK([doc isScannedPage:i] == scanned[i], "isScannedPage tells scans and ink from text and blank pages");
            CHECK([doc hasEmbeddedTextOnPage:i] == text[i], "hasEmbeddedTextOnPage finds only the text page");
        }
    CHECK(![doc isScannedPage:5] && ![doc hasEmbeddedTextOnPage:5], "A page outside the PDF is neither");
    LPDocument *typed = [[[LPDocument alloc] initWithFilePath:textPath password:nil error:&err] autorelease];
    CHECK(![typed isScannedPage:0] && [typed hasEmbeddedTextOnPage:0], "A page with text is not scanned");
    LPDocument *image = [[[LPDocument alloc] initWithFilePath:imagePath password:nil error:&err] autorelease];
    CHECK(![image isScannedPage:0] && ![image hasEmbeddedTextOnPage:0], "An image is never a scanned page");

    CHECK([[doc searchText:@"harbor"] count] == 0 && [doc recognizedTextForPage:0] == nil, "Nothing is recognized yet");
    [doc setRecognizedText:@"Harbor survey" forPage:0];
    CHECK([[doc recognizedTextForPage:0] isEqual:@"Harbor survey"], "Recognized text is cached for its page");
    NSArray *found = [doc searchText:@"HARBOR"];
    LPSearchMatch *match = [found lastObject];
    CHECK([found count] == 1 && match->pageIndex == 0 && match->wholePage && match->rect.size.height > 700,
          "Search finds recognized text once per page");
    CHECK([[doc readableTextForPage:0] isEqual:@"Harbor survey"] &&
          [[doc readableTextForPage:1] rangeOfString:@"Typed appendix"].length, "Selectable text comes first");
    CHECK(![doc isDirty] && ![doc canUndo] && ![doc sourceHasChanged], "Recognized text is not an edit");
    [doc setRecognizedText:nil forPage:0];
    CHECK([[doc searchText:@"harbor"] count] == 0, "Forgetting a page also removes it from search");

    LPDocument *locked = [LPDocument lockedPDFDocumentWithFilePath:lockedPath];
    [locked setRecognizedText:@"secret" forPage:0];
    CHECK(![locked isScannedPage:0] && ![locked hasEmbeddedTextOnPage:0] && ![locked recognizedTextForPage:0],
          "A locked PDF is never read");
    LPDocument *unlocked = [[[LPDocument alloc] initWithFilePath:lockedPath password:@"open sesame" error:&err] autorelease];
    CHECK([unlocked isScannedPage:0], "A PDF unlocked with its password is read");

    // Drafts for Editor
    setenv("XDG_STATE_HOME", [[outDir stringByAppendingPathComponent:@"ocr-state"] fileSystemRepresentation], 1);
    [[NSFileManager defaultManager] removeItemAtPath:[outDir stringByAppendingPathComponent:@"ocr-state"] error:NULL];
    NSString *first = LPWriteRecognizedTextDraft(@"Scanned.pdf", 5, @"Pier seven", NULL);
    NSString *second = LPWriteRecognizedTextDraft(@"Scanned.pdf", 5, @"Again", NULL);
    struct stat file = {0}, folder = {0};
    CHECK([first length] && !stat([first fileSystemRepresentation], &file) && (file.st_mode & 07777) == 0600 &&
          !stat([[first stringByDeletingLastPathComponent] fileSystemRepresentation], &folder) &&
          (folder.st_mode & 07777) == 0700, "Editor drafts are private");
    CHECK([[NSString stringWithContentsOfFile:first encoding:NSUTF8StringEncoding error:NULL]
           isEqual:@"# Scanned.pdf — Page 5\n\nPier seven"], "The draft names its document and page");
    CHECK([second length] && ![second isEqual:first], "A second draft never replaces the first");
    unlink([second fileSystemRepresentation]);
    symlink("/tmp/lp-draft-victim", [second fileSystemRepresentation]);
    NSString *third = LPWriteRecognizedTextDraft(@"Scanned.pdf", 5, @"Again", NULL);
    CHECK([third length] && ![third isEqual:second] && access("/tmp/lp-draft-victim", F_OK), "A link is never followed");
    CHECK([LPWriteRecognizedTextDraft([[@"" stringByPaddingToLength:240 withString:@"é" startingAtIndex:0]
        stringByAppendingPathExtension:@"pdf"], 1, @"x", NULL) length], "A very long name still gets a draft");
    [[NSFileManager defaultManager] removeItemAtPath:[outDir stringByAppendingPathComponent:@"ocr-state"] error:NULL];

    // Menu commands and the MCP bridge, without a window
    LPWindowController *owner = [[[LPWindowController alloc] init] autorelease];
    NSMenuItem *page = menuItem(@selector(recognizePageText:)), *all = menuItem(@selector(recognizeAllPages:));
    CHECK(![owner validateMenuItem:page] && ![owner validateMenuItem:all], "Recognition is off without a document");
    [owner openDocumentAtPath:imagePath allowPasswordPrompt:NO];
    CHECK(![owner validateMenuItem:page] && ![owner validateMenuItem:all], "Recognition is off for an image");
    [owner openDocumentAtPath:lockedPath allowPasswordPrompt:NO];
    CHECK([[owner document] isLocked] && ![owner validateMenuItem:page] && ![owner validateMenuItem:all],
          "Recognition is off for a locked PDF");
    for (NSString *op in [NSArray arrayWithObjects:@"ocr_page", @"recognize_text", nil]) {
        NSDictionary *refused = [owner lumenMCPPerform:op arguments:nil];
        CHECK(![[refused objectForKey:@"ok"] boolValue] && [[refused objectForKey:@"locked"] boolValue] &&
              [[refused objectForKey:@"error"] isEqual:@"PDF is password-locked."] && ![owner isRecognizingText],
              "MCP refuses to recognize a locked PDF");
    }
    NSDictionary *context = [owner lumenMCPContext];
    CHECK([[context objectForKey:@"locked"] boolValue] && [context objectForKey:@"current_page_scanned"] &&
          ![[context objectForKey:@"current_page_scanned"] boolValue] && ![context objectForKey:@"page_text_excerpt"],
          "A locked PDF reports nothing about its pages");

    [owner openDocumentAtPath:path allowPasswordPrompt:NO];
    CHECK([owner validateMenuItem:page] && [owner validateMenuItem:all], "Recognition is on for an unlocked PDF");
    context = [owner lumenMCPContext];
    CHECK([[context objectForKey:@"current_page_scanned"] boolValue] &&
          ![[context objectForKey:@"current_page_has_ocr"] boolValue], "Context offers recognition for a scanned page");
    NSDictionary *result = nil;
    for (int tries = 0; tries < 10; tries++) { // A busy computer can need more than one three-second call.
        result = [owner lumenMCPPerform:@"ocr_page" arguments:nil];
        if (![[result objectForKey:@"pending"] boolValue]) break;
    }
    CHECK([[result objectForKey:@"ok"] boolValue] && [[result objectForKey:@"scanned"] boolValue] &&
          [[result objectForKey:@"page"] intValue] == 1 && [[result objectForKey:@"path"] isEqual:path] &&
          [[result objectForKey:@"text"] hasPrefix:@"Harbor survey"], "MCP ocr_page reads the current page");
    CHECK(![owner isRecognizingText] && [[[owner document] recognizedTextForPage:0] hasPrefix:@"Harbor survey"],
          "MCP keeps the recognized text");
    [[owner document] setRecognizedText:@"Harbor survey, kept" forPage:0];
    result = [owner lumenMCPPerform:@"recognize_text" arguments:
        [NSDictionary dictionaryWithObject:[NSNumber numberWithInt:1] forKey:@"page"]];
    CHECK([[result objectForKey:@"text"] isEqual:@"Harbor survey, kept"], "A recognized page is not read twice");
    context = [owner lumenMCPContext];
    CHECK([[context objectForKey:@"current_page_has_ocr"] boolValue] &&
          [[context objectForKey:@"page_text_excerpt"] isEqual:@"Harbor survey, kept"], "Context includes recognized text");
    result = [owner lumenMCPPerform:@"search_pdf" arguments:[NSDictionary dictionaryWithObject:@"survey" forKey:@"query"]];
    CHECK([[result objectForKey:@"total_matches"] intValue] == 1, "MCP search finds recognized text");
    result = [owner lumenMCPPerform:@"ocr_page" arguments:
        [NSDictionary dictionaryWithObject:[NSNumber numberWithInt:9] forKey:@"page"]];
    CHECK(![[result objectForKey:@"ok"] boolValue] && [[result objectForKey:@"error"] isEqual:@"This PDF has 5 pages."],
          "MCP names the page range");
}

int main(int argc, const char *argv[]) {
    NSAutoreleasePool *pool = [[NSAutoreleasePool alloc] init];

    if (argc < 5) {
        fprintf(stderr, "Usage: lp-tests <fixture.pdf> <fixture.png> <out-dir> <scans-dir>\n");
        [pool drain];
        return 2;
    }

    NSString *pdfPath = [NSString stringWithUTF8String:argv[1]];
    NSString *pngPath = [NSString stringWithUTF8String:argv[2]];
    NSString *outDir  = [NSString stringWithUTF8String:argv[3]];
    NSString *scans   = [NSString stringWithUTF8String:argv[4]];

    fprintf(stderr, "=== Lumen Preview Engine Tests ===\n");

    // 1. Error handling on missing / corrupt files
    NSError *err = nil;
    LPDocument *missing = [[LPDocument alloc] initWithFilePath:@"/nonexistent/missing.pdf" password:nil error:&err];
    CHECK(missing == nil && err != nil, "Missing file should fail cleanly with error");

    NSString *corruptPath = [outDir stringByAppendingPathComponent:@"corrupt.pdf"];
    [@"NOT A REAL PDF FILE" writeToFile:corruptPath atomically:YES encoding:NSUTF8StringEncoding error:NULL];
    err = nil;
    LPDocument *corrupt = [[LPDocument alloc] initWithFilePath:corruptPath password:nil error:&err];
    CHECK(corrupt == nil && err != nil, "Corrupt PDF should fail cleanly with error");

    // 2. Real multi-page PDF loading, metadata, search, text extraction
    err = nil;
    LPDocument *pdf = [[LPDocument alloc] initWithFilePath:pdfPath password:nil error:&err];
    CHECK(pdf != nil && err == nil, "Load multi-page PDF fixture");
    CHECK([pdf kind] == LPDocumentKindPDF, "Document kind is PDF");
    CHECK([pdf pageCount] == 3, "PDF has 3 pages");
    CHECK([[pdf metaTitle] isEqualToString:@"LumenStep Field Manual"], "PDF title metadata matches");
    CHECK([[pdf metaAuthor] isEqualToString:@"LumenStep Engineering"], "PDF author metadata matches");
    CHECK([[pdf metaPDFVersion] hasPrefix:@"PDF"], "PDF version string present");

    NSSize p0 = [pdf sourceSizeForPage:0];
    CHECK(fabs(p0.width - 612.0) < 1.0 && fabs(p0.height - 792.0) < 1.0, "Page 0 is US Letter 612x792 pt");

    NSString *page0Text = [pdf textForPage:0];
    CHECK([page0Text rangeOfString:@"LumenStep"].location != NSNotFound, "Page 0 text extraction finds LumenStep");

    NSArray *matches = [pdf searchText:@"LumenStep"];
    CHECK([matches count] >= 2, "PDF text search finds multiple matches across document");

    // 3. Real rendering & thumbnails
    NSImage *rendered = [pdf renderedPage:0 scale:1.0];
    CHECK(rendered != nil && [rendered size].width > 500 && [rendered size].height > 700, "Render PDF page 0 at 1x");
    NSImage *thumb = [pdf thumbnailForPage:1 maxDimension:140.0];
    CHECK(thumb != nil && [thumb size].height <= 141.0 && [thumb size].width > 40.0, "Render PDF page 1 thumbnail");

    // 4. Rotation & coordinate round-trip
    [pdf rotatePage:0 byDegrees:90];
    NSSize rotSize = [pdf displaySizeForPage:0];
    CHECK(fabs(rotSize.width - 792.0) < 1.0 && fabs(rotSize.height - 612.0) < 1.0, "90-degree rotation swaps display width/height");

    NSPoint origPt = NSMakePoint(120.0, 240.0);
    NSPoint dispPt = [pdf displayPointFromSourcePoint:origPt onPage:0];
    NSPoint backPt = [pdf sourcePointFromDisplayPoint:dispPt onPage:0];
    CHECK(fabs(backPt.x - origPt.x) < 0.01 && fabs(backPt.y - origPt.y) < 0.01, "Rotated point transform round-trips accurately");

    CHECK([pdf undo] == YES, "Undo reverts rotation");
    NSSize unrotSize = [pdf displaySizeForPage:0];
    CHECK(fabs(unrotSize.width - 612.0) < 1.0, "Display width restored after undo");

    // 5. Native Poppler annotation save (unmodified geometry + Highlight & Note)
    LPAnnotation *hl = [LPAnnotation annotationWithTool:LPToolHighlight page:0];
    hl->rect = NSMakeRect(72, 100, 240, 24);
    hl->colorHex = 0xf59e0b;
    LPAnnotation *addedHl = [pdf addAnnotation:hl];
    CHECK(addedHl != nil && addedHl->uid > 0, "Add highlight annotation");

    LPAnnotation *note = [LPAnnotation annotationWithTool:LPToolNote page:0];
    note->rect = NSMakeRect(340, 140, 160, 44);
    note->colorHex = 0x2563eb;
    [note->text release]; note->text = [@"Verify export" copy];
    LPAnnotation *addedNote = [pdf addAnnotation:note];
    CHECK(addedNote != nil && [pdf totalAnnotationCount] >= 2, "Add sticky note annotation");

    NSString *nativeSavedPDF = [outDir stringByAppendingPathComponent:@"saved-native.pdf"];
    err = nil;
    CHECK([pdf saveAsPDFToPath:nativeSavedPDF error:&err] && err == nil, "Save PDF natively with Poppler annotations");

    // Reload native saved PDF and verify annotations survived round-trip!
    err = nil;
    LPDocument *reloadedNative = [[LPDocument alloc] initWithFilePath:nativeSavedPDF password:nil error:&err];
    CHECK(reloadedNative != nil && [reloadedNative pageCount] == 3, "Reload native saved PDF");
    CHECK([reloadedNative totalAnnotationCount] >= 2, "Native saved PDF preserved annotations on reload");
    [reloadedNative release];

    // 6. Crop + rotation + arrow + freehand -> Cairo vector PDF export & PNG export
    [pdf rotatePage:1 byDegrees:90];
    [pdf applyCropDisplayRect:NSMakeRect(40, 40, 400, 300) onPage:0];
    NSSize croppedSize = [pdf displaySizeForPage:0];
    CHECK(fabs(croppedSize.width - 400.0) < 1.0 && fabs(croppedSize.height - 300.0) < 1.0, "Crop updates display dimensions");

    LPAnnotation *arrow = [LPAnnotation annotationWithTool:LPToolArrow page:0];
    arrow->startPoint = NSMakePoint(80, 80);
    arrow->endPoint = NSMakePoint(220, 160);
    arrow->colorHex = 0xef4444;
    [pdf addAnnotation:arrow];

    NSString *cairoSavedPDF = [outDir stringByAppendingPathComponent:@"saved-cropped-rotated.pdf"];
    err = nil;
    CHECK([pdf saveAsPDFToPath:cairoSavedPDF error:&err] && err == nil, "Export cropped+rotated+annotated PDF via Cairo");

    LPDocument *reloadedCairo = [[LPDocument alloc] initWithFilePath:cairoSavedPDF password:nil error:&err];
    CHECK(reloadedCairo != nil && [reloadedCairo pageCount] == 3, "Reload Cairo exported PDF");
    NSSize expP0 = [reloadedCairo sourceSizeForPage:0];
    NSSize expP1 = [reloadedCairo sourceSizeForPage:1];
    CHECK(fabs(expP0.width - 400.0) < 2.0 && fabs(expP0.height - 300.0) < 2.0, "Exported PDF page 0 has cropped dimensions");
    CHECK(fabs(expP1.width - 792.0) < 2.0 && fabs(expP1.height - 612.0) < 2.0, "Exported PDF page 1 has rotated dimensions");
    [reloadedCairo release];

    NSString *pdfPagePng = [outDir stringByAppendingPathComponent:@"pdf-page0.png"];
    err = nil;
    CHECK([pdf exportPage:0 toImagePath:pdfPagePng format:LPExportFormatPNG quality:0.9f error:&err], "Export PDF page 0 to PNG");
    CHECK([[pdf outlineItems] count]==3, "Three navigable outline entries");
    LPDocument *recovered = [[LPDocument alloc] initWithFilePath:pdfPath password:nil error:&err];
    CHECK([recovered restoreDraft:[pdf draft]], "Restore PDF edits");
    CHECK([recovered totalAnnotationCount]==[pdf totalAnnotationCount] &&
          NSEqualSizes([recovered displaySizeForPage:0],[pdf displaySizeForPage:0]), "Draft restores marks and geometry");
    [recovered release];
    [pdf release];

    // 7. Image loading, PRICE-inspired adjustments, crop, flip, rotate, multi-format export
    err = nil;
    LPDocument *imgDoc = [[LPDocument alloc] initWithFilePath:pngPath password:nil error:&err];
    CHECK(imgDoc != nil && err == nil, "Load PNG fixture");
    CHECK([imgDoc kind] == LPDocumentKindImage && [imgDoc pageCount] == 1, "Document kind is Image");
    NSInteger origW = [imgDoc imageWidth], origH = [imgDoc imageHeight];
    CHECK(origW == 640 && origH == 420, "PNG fixture is 640x420");

    // Apply PRICE adjustments (grayscale + brightness + contrast)
    LPImageAdjustments adj = LPDefaultAdjustments();
    adj.brightness = 0.25f;
    adj.contrast = 0.20f;
    adj.grayscale = YES;
    [imgDoc setImageAdjustments:adj recordUndo:YES];

    NSImage *adjImg = [imgDoc renderedPage:0 scale:1.0];
    CHECK(adjImg != nil, "Render adjusted image");
    NSBitmapImageRep *adjRep = [NSBitmapImageRep imageRepWithData:[adjImg TIFFRepresentation]];
    NSColor *sampleCol = adjRep ? [[adjRep colorAtX:80 y:80] colorUsingColorSpaceName:NSCalibratedRGBColorSpace] : nil;
    CHECK(sampleCol != nil && fabs([sampleCol redComponent] - [sampleCol greenComponent]) < 0.02
          && fabs([sampleCol greenComponent] - [sampleCol blueComponent]) < 0.02,
          "Grayscale PRICE adjustment produces neutral RGB pixels");

    // Flip, rotate, crop, annotate, export to PNG/JPEG/TIFF/PDF
    [imgDoc flipPageHorizontal:0];
    [imgDoc rotatePage:0 byDegrees:90];
    CHECK([imgDoc imageWidth] == 420 && [imgDoc imageHeight] == 640, "Rotated image is 420x640");
    [imgDoc applyCropDisplayRect:NSMakeRect(20, 20, 320, 480) onPage:0];
    CHECK([imgDoc imageWidth] == 320 && [imgDoc imageHeight] == 480, "Cropped image is 320x480");

    LPAnnotation *rectA = [LPAnnotation annotationWithTool:LPToolRectangle page:0];
    rectA->rect = NSMakeRect(60, 60, 120, 90);
    rectA->colorHex = 0x16a34a;
    [imgDoc addAnnotation:rectA];

    NSString *outPng  = [outDir stringByAppendingPathComponent:@"img-export.png"];
    NSString *outJpg  = [outDir stringByAppendingPathComponent:@"img-export.jpg"];
    NSString *outTiff = [outDir stringByAppendingPathComponent:@"img-export.tiff"];
    NSString *outPdf  = [outDir stringByAppendingPathComponent:@"img-export.pdf"];

    CHECK([imgDoc exportToPath:outPng  format:LPExportFormatPNG  currentPage:0 quality:0.92f error:&err], "Export image to PNG");
    CHECK([imgDoc exportToPath:outJpg  format:LPExportFormatJPEG currentPage:0 quality:0.90f error:&err], "Export image to JPEG");
    CHECK([imgDoc exportToPath:outTiff format:LPExportFormatTIFF currentPage:0 quality:0.92f error:&err], "Export image to TIFF");
    CHECK([imgDoc exportToPath:outPdf  format:LPExportFormatPDF  currentPage:0 quality:0.92f error:&err], "Export image to PDF");

    // Reload exported PNG & verify exact cropped+rotated dimensions
    LPDocument *reloadedPng = [[LPDocument alloc] initWithFilePath:outPng password:nil error:&err];
    CHECK(reloadedPng != nil && [reloadedPng imageWidth] == 320 && [reloadedPng imageHeight] == 480,
          "Reloaded exported PNG matches 320x480");
    [reloadedPng release];

    // 8. Safe atomic output validation (symlink refusal, directory refusal, missing parent)
    NSString *victim = [outDir stringByAppendingPathComponent:@"victim.txt"];
    [@"ORIGINAL-DATA" writeToFile:victim atomically:YES encoding:NSUTF8StringEncoding error:NULL];
    NSString *symlinkDest = [outDir stringByAppendingPathComponent:@"evil-link.png"];
    unlink([symlinkDest fileSystemRepresentation]);
    symlink([victim fileSystemRepresentation], [symlinkDest fileSystemRepresentation]);

    err = nil;
    BOOL symRes = [imgDoc exportToPath:symlinkDest format:LPExportFormatPNG currentPage:0 quality:0.9f error:&err];
    CHECK(symRes == NO && err != nil, "Safe export MUST refuse overwriting a symbolic link");
    NSString *victimContent = [NSString stringWithContentsOfFile:victim encoding:NSUTF8StringEncoding error:NULL];
    CHECK([victimContent isEqualToString:@"ORIGINAL-DATA"], "Symlink target remained completely untouched");

    err = nil;
    CHECK(LPValidateSafeOutputPath(outDir, &err) == NO, "Safe path check rejects directory target");
    err = nil;
    CHECK(LPValidateSafeOutputPath(@"/nonexistent-dir-xyz/file.pdf", &err) == NO, "Safe path check rejects missing parent");
    LPDocument *restored = [[LPDocument alloc] initWithFilePath:pngPath password:nil error:&err];
    CHECK([restored restoreDraft:[imgDoc draft]] && [restored imageWidth]==320 &&
          [restored imageHeight]==480 && [restored isDirty], "Recover image without flattening edits");
    [restored release];
    NSOperation *token = [NSOperation new];
    CHECK(![[imgDoc exportSnapshot] writeCopy:pngPath format:LPExportFormatPNG page:0
        operation:token expected:LPFileVersion(pngPath) error:&err], "Never replace the editable source");
    CHECK(![[imgDoc exportSnapshot] writeCopy:victim format:LPExportFormatPNG page:0
        operation:token expected:@"missing" error:&err], "Reject destination created after review");
    CHECK([[NSString stringWithContentsOfFile:victim encoding:NSUTF8StringEncoding error:NULL]
        isEqual:@"ORIGINAL-DATA"], "Changed target remains intact");
    [token release];
    for (int i=0;i<50;i++) [imgDoc rotatePage:0 byDegrees:90];
    while ([imgDoc undo]) {}
    CHECK([imgDoc isDirty], "History eviction does not imply saved");
    [imgDoc rotatePage:0 byDegrees:90];
    CHECK(![imgDoc canRedo], "New edit invalidates redo");
    [imgDoc release];

    // 9. CLI Launch Flags (-Page, -Find) & Desktop MCP (`org.lumenstep.MCP`) JSON Handlers + Locked PDF Privacy
    {
        LPWindowController *mcpCtrl = [[[LPWindowController alloc] init] autorelease];
        [mcpCtrl parseLaunchArgumentsFromArray:[NSArray arrayWithObjects:
            @"LumenPreview", @"-GSBackend", @"libgnustep-wayland",
            @"-Page", @"3", @"-Find", @"Calibration", pdfPath, nil]];
        CHECK([[mcpCtrl startupDocumentPath] isEqualToString:[pdfPath stringByStandardizingPath]],
              "-Page/-Find CLI parser resolves target PDF path");
        CHECK([mcpCtrl startupPage] == 3, "-Page CLI flag parses 1-based page number");
        CHECK([[mcpCtrl startupSearchQuery] isEqualToString:@"Calibration"],
              "-Find CLI flag sets startup PDF search highlight query");

        // Open multi-page PDF + PNG in headless controller and exercise GetContext & Perform
        CHECK([mcpCtrl openDocumentAtPath:pdfPath allowPasswordPrompt:NO], "MCP controller opens PDF fixture");
        CHECK([mcpCtrl openDocumentAtPath:pngPath allowPasswordPrompt:NO], "MCP controller opens second image tab");

        NSDictionary *openPageRes = [mcpCtrl lumenMCPPerform:@"open_page"
            arguments:[NSDictionary dictionaryWithObjectsAndKeys:
                pdfPath, @"path",
                [NSNumber numberWithInt:3], @"page",
                @"LumenStep", @"find",
                nil]];
        CHECK([[openPageRes objectForKey:@"ok"] boolValue] == YES, "MCP open_page succeeds");
        CHECK([[openPageRes objectForKey:@"page"] unsignedIntegerValue] == 3,
              "MCP open_page lands on cited 1-based page 3 even when find term also appears on page 1");
        CHECK([[openPageRes objectForKey:@"match_count"] unsignedIntegerValue] >= 2,
              "MCP open_page populates PDF search highlight matches");

        NSDictionary *ctx = [mcpCtrl lumenMCPContext];
        NSData *ctxJSON = [NSJSONSerialization dataWithJSONObject:ctx options:0 error:NULL];
        CHECK(ctxJSON != nil && [ctxJSON length] > 0, "Preview lumenMCPContext serializes to valid JSON");
        CHECK([[ctx objectForKey:@"tab_count"] unsignedIntegerValue] == 2, "Preview MCP context reports 2 open tabs");
        CHECK([[ctx objectForKey:@"kind"] isEqualToString:@"pdf"], "Active MCP document kind is pdf");
        CHECK([[ctx objectForKey:@"current_page"] unsignedIntegerValue] == 3, "Active MCP page is 1-based page 3");
        CHECK([[ctx objectForKey:@"locked"] boolValue] == NO, "Unlocked PDF reports locked=false");
        NSString *excerpt = [ctx objectForKey:@"page_text_excerpt"];
        CHECK([excerpt isKindOfClass:[NSString class]] && [excerpt length] > 0 &&
              [[excerpt dataUsingEncoding:NSUTF8StringEncoding] length] <= 4096,
              "Unlocked PDF context includes <= 4 KiB active page plain-text excerpt");

        NSDictionary *searchRes = [mcpCtrl lumenMCPPerform:@"search_pdf"
            arguments:[NSDictionary dictionaryWithObjectsAndKeys:
                @"LumenStep", @"query",
                [NSNumber numberWithInt:10], @"max_results",
                nil]];
        CHECK([[searchRes objectForKey:@"ok"] boolValue] == YES &&
              [[searchRes objectForKey:@"matches"] count] >= 2,
              "MCP search_pdf returns matching 1-based pages and snippets");
        NSDictionary *firstHit = [[searchRes objectForKey:@"matches"] objectAtIndex:0];
        CHECK([[firstHit objectForKey:@"page"] unsignedIntegerValue] >= 1 &&
              [[firstHit objectForKey:@"snippet"] length] > 0,
              "MCP search_pdf match includes 1-based page number and snippet");

        // Privacy invariant: locked / awaiting-password PDF tab MUST omit page text and mark locked=true
        LPDocument *lockedDoc = [LPDocument lockedPDFDocumentWithFilePath:@"/tmp/locked-confidential.pdf"];
        CHECK([lockedDoc isLocked] && [lockedDoc isEncrypted], "Locked PDF placeholder marks locked & encrypted");
        CHECK([mcpCtrl attachDocumentTab:lockedDoc], "Attach locked PDF tab");
        NSDictionary *lockedCtx = [mcpCtrl lumenMCPContext];
        CHECK([[lockedCtx objectForKey:@"locked"] boolValue] == YES,
              "Locked PDF tab marks locked=true in GetContext");
        CHECK([lockedCtx objectForKey:@"page_text_excerpt"] == nil,
              "Locked PDF tab omits page_text_excerpt in GetContext");
        NSDictionary *lockedSearch = [mcpCtrl lumenMCPPerform:@"search_pdf"
            arguments:[NSDictionary dictionaryWithObject:@"LumenStep" forKey:@"query"]];
        CHECK([[lockedSearch objectForKey:@"ok"] boolValue] == NO &&
              [[lockedSearch objectForKey:@"locked"] boolValue] == YES,
              "MCP search_pdf refuses searching a password-locked PDF tab");
    }

    testRecognition(scans, pdfPath, pngPath, outDir);

    fprintf(stderr, "Engine test summary: %d passed, %d failed\n", gPassed, gFailed);
    [pool drain];
    return gFailed == 0 ? 0 : 1;
}
