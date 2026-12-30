// SPDX-License-Identifier: GPL-2.0-or-later
// Headless unit & integration tests for Lumen Preview's PDF/Image/Export engine.
#import "LPModels.h"
#import "LPTestFiles.h"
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

// Files made to crash, fill the memory or never end, and a photo taken with the camera on its side.
static LPDocument *opened(NSData *data, NSString *name, NSString *outDir, NSError **error) {
    NSString *path = [outDir stringByAppendingPathComponent:name];
    [data writeToFile:path atomically:NO];
    LPDocument *doc = [[[LPDocument alloc] initWithFilePath:path password:nil error:error] autorelease];
    unlink([path fileSystemRepresentation]);
    return doc;
}
static double seconds(void) { return [NSDate timeIntervalSinceReferenceDate]; }

static void testHostileFiles(NSString *outDir) {
    NSError *error = nil;
    uint8_t png[33] = "\x89PNG\r\n\x1a\n\0\0\0\rIHDR\0\0\x3e\x80\0\0\x3e\x80\x08\x06";
    CHECK(!opened([NSData dataWithBytes:png length:33], @"large.png", outDir, &error) && [error code] == 303,
          "A picture made to fill the memory is refused by its header");
    uint8_t gif[] = "GIF89a\2\0\2\0\0\0\0,\0\0\0\0\2\0\2\0\0\2\2\204Q\0;";
    CHECK(!opened([NSData dataWithBytes:gif length:sizeof gif - 1], @"colors.gif", outDir, &error) && [error code] == 301,
          "A GIF without colors is damaged, not a crash");

    // Agents and browsers save their screenshots like this. Three by two, red.
    uint8_t webp[] = { 0x52, 0x49, 0x46, 0x46, 0x1c, 0x00, 0x00, 0x00, 0x57, 0x45, 0x42, 0x50, 0x56, 0x50, 0x38, 0x4c, 0x0f, 0x00,
                       0x00, 0x00, 0x2f, 0x02, 0x40, 0x00, 0x00, 0x07, 0x10, 0xfd, 0x8f, 0xfe, 0x07, 0x22, 0xa2, 0xff, 0x01, 0x00 };
    LPDocument *web = opened([NSData dataWithBytes:webp length:sizeof webp], @"screen.webp", outDir, &error);
    NSBitmapImageRep *red = [[[web renderedPage:0 scale:1] representations] lastObject];
    CHECK([LPDocument isSupportedPath:@"/a/Screen.WebP"] && [web imageWidth] == 3 && [web displaySizeForPage:0].height == 2 &&
          [red bitmapData][0] > 240 && [red bitmapData][1] < 16, "A WebP picture opens");

    // The same as twenty thousand frames. Only the first is made.
    NSMutableData *moving = [NSMutableData dataWithBytes:"RIFF\0\0\0\0WEBPVP8X\x0a\0\0\0\x02\0\0\0\x02\0\0\x01\0\0" "ANIM\x06\0\0\0\0\0\0\0\0\0" length:44];
    uint8_t frame[24] = { 'A', 'N', 'M', 'F', 40, 0, 0, 0, 0, 0, 0, 0, 0, 0, 2, 0, 0, 1, 0, 0, 40, 0, 0, 0 };
    for (int i = 0; i < 20000; i++) {
        [moving appendBytes:frame length:24];
        [moving appendBytes:webp + 12 length:24];
    }
    uint32_t body = (uint32_t)[moving length] - 8;
    for (int i = 0; i < 4; i++) ((uint8_t *)[moving mutableBytes])[4 + i] = (uint8_t)(body >> (8 * i));
    double since = seconds();
    LPDocument *still = opened(moving, @"moving.webp", outDir, &error);
    since = seconds() - since;
    red = [[[still renderedPage:0 scale:1] representations] lastObject];
    printf("A moving WebP: %.3f s\n", since);
    CHECK([still imageWidth] == 3 && [red bitmapData][0] > 240 && [red bitmapData][1] < 16, "A WebP that moves opens as its first picture");
    CHECK(since < 0.5, "and the others are left alone");
    [moving setLength:60];
    CHECK(!opened(moving, @"cut.webp", outDir, &error) && [error code] == 301, "One without a whole first picture is damaged");

    // Three by two, held on its side: the first row becomes the right column.
    NSBitmapImageRep *small = [[[NSBitmapImageRep alloc] initWithBitmapDataPlanes:NULL pixelsWide:30 pixelsHigh:20
        bitsPerSample:8 samplesPerPixel:3 hasAlpha:NO isPlanar:NO colorSpaceName:NSCalibratedRGBColorSpace
        bytesPerRow:90 bitsPerPixel:24] autorelease];
    memset([small bitmapData], 0, 1800);
    memset([small bitmapData], 255, 900);
    NSData *jpeg = [small representationUsingType:NSJPEGFileType properties:[NSDictionary dictionary]];
    uint8_t exif[] = "\xff\xe1\0\x22" "Exif\0\0II*\0\x08\0\0\0\1\0\x12\1\3\0\1\0\0\0\6\0\0\0\0\0\0\0";
    NSMutableData *turned = [NSMutableData dataWithData:[jpeg subdataWithRange:NSMakeRange(0, 2)]];
    [turned appendBytes:exif length:36];
    [turned appendData:[jpeg subdataWithRange:NSMakeRange(2, [jpeg length] - 2)]];
    LPDocument *photo = opened(turned, @"turned.jpg", outDir, &error);
    NSSize size = [photo displaySizeForPage:0];
    NSBitmapImageRep *shown = [[[photo renderedPage:0 scale:1] representations] lastObject];
    CHECK(photo && size.width == 20 && size.height == 30 && [photo imageWidth] == 20, "A photo opens the right way up");
    CHECK([shown bitmapData][15 * [shown bytesPerRow] + 18 * 4] > 200 && [shown bitmapData][15 * [shown bytesPerRow] + 4] < 50,
          "and is turned the way the camera says");

    // Chapters that nest without end, and a page that would take years to draw.
    NSMutableArray *deep = [NSMutableArray arrayWithObjects:@"<</Type/Catalog/Pages 2 0 R/Outlines 4 0 R>>",
        @"<</Type/Pages/Kids[3 0 R]/Count 1>>", @"<</Type/Page/Parent 2 0 R/MediaBox[0 0 200 200]>>",
        @"<</Type/Outlines/First 5 0 R/Last 5 0 R/Count 1>>", nil];
    for (int i = 5; i < 20005; i++)
        [deep addObject:[NSString stringWithFormat:@"<</Title(a)/Parent %d 0 R/First %d 0 R/Last %d 0 R/Count 1/Dest[3 0 R/Fit]>>", i - 1, i + 1, i + 1]];
    double start = seconds();
    LPDocument *chapters = opened(pdfOf(deep), @"deep.pdf", outDir, &error);
    CHECK(chapters && [[chapters outlineItems] count] <= 33 && seconds() - start < 2, "Endless chapters end");
    LPDocument *endless = opened(endlessPDF(), @"endless.pdf", outDir, &error);
    [endless setDrawsLater:YES];
    start = seconds();
    CHECK(endless && ![endless renderedPage:0 scale:1] && ![endless thumbnailForPage:0 maxDimension:134] &&
          ![endless isScannedPage:0] && [endless waitForPage:0] > 0 && seconds() - start < .5, "A page that never ends holds nothing up");

    // Its second page can be searched, and is, once the first one is given up.
    start = seconds();
    LPReading *stuck = [endless readPages:NSMakeRange(0, 2) find:@"harbor"];
    CHECK(stuck && ![stuck waitFor:.05] && ![[stuck take:0] count] && [stuck timeOnPage] > 0 &&
          ![[endless textForPage:0] length] && ![[endless textForPage:0] length] && seconds() - start < .5,
          "Searching and reading a page that never ends holds nothing up");
    [stuck stop];
    LPReading *next = [endless readPages:NSMakeRange(1, 1) find:@"harbor"];
    CHECK([next waitFor:10] && [[[next take:0] lastObject] count] == 1 && [next isDone], "and the page behind it is still searched");
    CHECK([[endless textForPage:1] rangeOfString:@"Harbor"].length, "and read");
    LPReading *third = [endless readPages:NSMakeRange(0, 1) find:nil], *fourth = [endless readPages:NSMakeRange(0, 1) find:nil];
    [third stop];
    [fourth stop];
    CHECK(third && fourth && ![endless readPages:NSMakeRange(0, 1) find:nil], "No more than four threads can be stuck");
}

// With a window, a page is drawn on a thread of its own and shown when it is there.
static void testDrawingLater(NSString *pdfPath, NSString *imagePath) {
    LPDocument *direct = [[[LPDocument alloc] initWithFilePath:pdfPath password:nil error:NULL] autorelease];
    LPDocument *later = [[LPDocument alloc] initWithFilePath:pdfPath password:nil error:NULL];
    [later setDrawsLater:YES];
    for (NSUInteger page = 0; page < [direct pageCount]; page++) {
        double end = seconds() + 10;
        NSImage *image = nil;
        while (!(image = [later renderedPage:page scale:1]) && seconds() < end)
            [[NSRunLoop currentRunLoop] runUntilDate:[NSDate dateWithTimeIntervalSinceNow:.01]];
        CHECK([[image TIFFRepresentation] isEqual:[[direct renderedPage:page scale:1] TIFFRepresentation]], "A page drawn later is the same page");
        CHECK([later isScannedPage:page] == [direct isScannedPage:page], "and is known to be a scan or not");
    }
    CHECK(![later pageTextForPage:0 request:NO] && ![later pageTextForPage:0 request:YES],
          "Text layout is only returned after the render worker answers");
    LPPageText *map = nil;
    for (double deadline = seconds()+10; !(map = [later pageTextForPage:0 request:NO]) && seconds() < deadline;)
        [[NSRunLoop currentRunLoop] runUntilDate:[NSDate dateWithTimeIntervalSinceNow:.01]];
    CHECK(map && [map->text rangeOfString:@"LumenStep"].location != NSNotFound &&
          [map->bounds length] == [map->text length]*sizeof(NSRect), "One text rectangle per UTF-16 offset");
    [later rotatePage:0 byDegrees:90];
    CHECK([later pageTextForPage:0 request:NO] == map, "Turning a page reuses its source text layout");
    NSImage *turned = [later renderedPage:0 scale:1];
    CHECK(!turned || [turned size].width == [later displaySizeForPage:0].width, "A turned page is never shown as it was");
    [later renderedPage:1 scale:3];
    [later release];    // while it draws
    LPDocument *photo = [[[LPDocument alloc] initWithFilePath:imagePath password:nil error:NULL] autorelease];
    [photo setDrawsLater:YES];
    LPImageAdjustments gray = [photo imageAdjustments];
    gray.grayscale = YES;
    [photo renderedPage:0 scale:1];
    [photo setImageAdjustments:gray recordUndo:NO];
    BOOL colored = YES;
    for (double end = seconds() + 10; colored && seconds() < end;) {
        NSBitmapImageRep *rep = [[[photo renderedPage:0 scale:1] representations] lastObject];
        const uint8_t *px = [rep bitmapData] + [rep bytesPerRow] * ([rep pixelsHigh] / 2);
        colored = !rep;
        for (NSInteger x = 0; rep && x < [rep pixelsWide]; x++, px += 4) colored |= abs(px[0] - px[2]) > 2;
        [[NSRunLoop currentRunLoop] runUntilDate:[NSDate dateWithTimeIntervalSinceNow:.01]];
    }
    CHECK(!colored, "A change made while drawing is drawn too");
}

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
    char *place = getenv("LC_ALL") ? strdup(getenv("LC_ALL")) : NULL;
    setenv("LC_ALL", "en_US.UTF-8", 1);
    CHECK([[pdf sizeText:p0] isEqual:@"8.5 × 11.0 in"], "A page is measured in inches where paper is Letter");
    setenv("LC_ALL", "en_GB.UTF-8", 1);
    CHECK([[pdf sizeText:p0] isEqual:@"21.6 × 27.9 cm"], "A page is measured in centimeters where paper is A4");
    if (place) setenv("LC_ALL", place, 1); else unsetenv("LC_ALL");
    free(place);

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

    // Previous releases stored bare points. Verify an old mark beside a new
    // pressure stroke, both in vector export and after reopening a draft.
    LPAnnotation *legacy = [LPAnnotation annotationWithTool:LPToolFreehand page:0];
    [legacy->points addObject:[NSValue valueWithPoint:NSMakePoint(80, 160)]];
    [legacy->points addObject:[NSValue valueWithPoint:NSMakePoint(160, 160)]];
    [pdf addAnnotation:legacy];
    LPAnnotation *ink = [LPAnnotation annotationWithTool:LPToolFreehand page:0];
    ink->strokeWidth = 18;
    ink->colorHex = 0xff0000;
    [ink addInkPoint:NSMakePoint(80, 315) pressure:0.05];
    [ink addInkPoint:NSMakePoint(420, 315) pressure:1];
    [pdf addAnnotation:ink];
    CHECK([ink inkTouches:NSMakePoint(180, 315)] && ![ink inkTouches:NSMakePoint(180, 255)],
          "Eraser follows an ink segment between distant samples");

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
    NSBitmapImageRep *paper = [NSBitmapImageRep imageRepWithContentsOfFile:pdfPagePng];
    NSColor *thin = [[paper colorAtX:120 y:562] colorUsingColorSpaceName:NSCalibratedRGBColorSpace];
    NSColor *thick = [[paper colorAtX:720 y:562] colorUsingColorSpaceName:NSCalibratedRGBColorSpace];
    CHECK(thin && thick && [thin greenComponent] > 0.5 && [thick redComponent] > 0.8
          && [thick greenComponent] < 0.2, "Exported ink spans more pixels at high pressure");
    CHECK([[pdf outlineItems] count]==3, "Three navigable outline entries");
    LPDocument *recovered = [[LPDocument alloc] initWithFilePath:pdfPath password:nil error:&err];
    CHECK([recovered restoreDraft:[pdf draft]], "Restore PDF edits");
    CHECK([recovered totalAnnotationCount]==[pdf totalAnnotationCount] &&
          NSEqualSizes([recovered displaySizeForPage:0],[pdf displaySizeForPage:0]), "Draft restores marks and geometry");
    NSArray *marks = [recovered annotationsForPage:0];
    LPAnnotation *newMark = [marks lastObject], *oldMark = [marks objectAtIndex:[marks count]-2];
    CHECK([newMark->pressures isEqual:ink->pressures] && [newMark->points isEqual:ink->points]
          && !oldMark->pressures && [oldMark->points isEqual:legacy->points],
          "Restore pressure samples while preserving old constant-width annotations");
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
    testHostileFiles(outDir);
    testDrawingLater(pdfPath, pngPath);

    fprintf(stderr, "Engine test summary: %d passed, %d failed\n", gPassed, gFailed);
    [pool drain];
    return gFailed == 0 ? 0 : 1;
}
