// SPDX-License-Identifier: GPL-2.0-or-later
// Headless unit & integration tests for Lumen Preview's PDF/Image/Export engine.
#import "LPModels.h"
#import "LPViews.h"
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>
#include <math.h>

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

int main(int argc, const char *argv[]) {
    NSAutoreleasePool *pool = [[NSAutoreleasePool alloc] init];

    if (argc < 4) {
        fprintf(stderr, "Usage: lp-tests <fixture.pdf> <fixture.png> <out-dir>\n");
        [pool drain];
        return 2;
    }

    NSString *pdfPath = [NSString stringWithUTF8String:argv[1]];
    NSString *pngPath = [NSString stringWithUTF8String:argv[2]];
    NSString *outDir  = [NSString stringWithUTF8String:argv[3]];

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

    fprintf(stderr, "Engine test summary: %d passed, %d failed\n", gPassed, gFailed);
    [pool drain];
    return gFailed == 0 ? 0 : 1;
}
