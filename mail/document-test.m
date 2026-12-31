// SPDX-License-Identifier: GPL-2.0-or-later
// Exercise the native Mail reader under Xvfb with an in-memory document.
#import "LMDocumentView.h"
#import "../kit/LumenScroll.h"
#include <cairo-pdf.h>
#include <stdio.h>

@interface LMDocumentView (DocumentAccessibility)
- (NSString *)accessibilityLabel;
@end

@interface LMDocumentView (TouchTest)
- (BOOL)lumenTouchTextEnabled;
- (BOOL)lumenTouchTextAt:(NSPoint)point;
- (NSRange)lumenTouchTextRange;
- (NSRect)lumenTouchTextCaret:(NSUInteger)index;
- (NSUInteger)lumenTouchTextIndex:(NSPoint)point;
- (void)lumenTouchTextSelect:(NSRange)range;
- (void)lumenTouchTextTap:(NSPoint)point count:(NSInteger)count;
- (NSString *)lumenTouchTextSample:(NSUInteger)index caret:(NSUInteger *)offset;
- (void)lumenTouchTextScroll:(NSInteger)direction;
@end

static int failures;
#define CHECK(...) do { if (!(__VA_ARGS__)) { fprintf(stderr, "FAIL line %d: %s\n", __LINE__, #__VA_ARGS__); failures++; } } while (0)

@interface ReaderWindow : NSWindow {
@public
    CGFloat density;
}
@end
@implementation ReaderWindow
- (CGFloat)backingScaleFactor { return density ?: 1; }
@end

// Drain actual worker deliveries, including the delayed full-resolution pass.
@interface ReaderProbe : LMDocumentView
- (BOOL)settle;
- (BOOL)hasRaster;
- (BOOL)hasRequest;
@end
@implementation ReaderProbe
- (BOOL)settle {
    NSDate *limit = [NSDate dateWithTimeIntervalSinceNow:5];
    do {
        [[self window] displayIfNeeded];
        if (!pending) return !renderFailed;
        [[NSRunLoop currentRunLoop] runUntilDate:[NSDate dateWithTimeIntervalSinceNow:.01]];
    } while ([limit timeIntervalSinceNow] > 0);
    return NO;
}
- (BOOL)hasRaster { return overview || detail; }
- (BOOL)hasRequest { return pending != nil; }
@end

static void checkPicture(ReaderProbe *view, BOOL orange) {
    CHECK([view settle]);
    CHECK([view hasRaster]);
    NSRect rect = NSMakeRect(0, 0, 600, 400);
    NSBitmapImageRep *rep = [view bitmapImageRepForCachingDisplayInRect:rect];
    [view cacheDisplayInRect:rect toBitmapImageRep:rep];
    NSColor *ink = [[rep colorAtX:380 y:160] colorUsingColorSpaceName:NSDeviceRGBColorSpace];
    if (orange) CHECK([ink redComponent] > .8 && [ink blueComponent] < .2);
    else CHECK([ink redComponent] < .2 && [ink blueComponent] > .7);
}

static cairo_status_t append(void *buf, const unsigned char *p, unsigned int n) {
    [(NSMutableData *)buf appendBytes:p length:n];
    return CAIRO_STATUS_SUCCESS;
}

static cairo_surface_t *localImage(double red, double green, double blue) {
    cairo_surface_t *image = cairo_image_surface_create(CAIRO_FORMAT_RGB24, 80, 50);
    cairo_t *cr = cairo_create(image);
    cairo_set_source_rgb(cr, red, green, blue);
    cairo_paint(cr);
    cairo_destroy(cr);
    return image;
}

static NSData *newsletterWithImage(cairo_surface_t *inlineImage, const char *headline) {
    NSMutableData *bytes = [NSMutableData data];
    cairo_surface_t *pdf = cairo_pdf_surface_create_for_stream(append, bytes, 450, 20500);
    cairo_t *cr = cairo_create(pdf);
    cairo_set_font_size(cr, 18);
    cairo_move_to(cr, 20, 34);
    cairo_tag_begin(cr, CAIRO_TAG_LINK, "uri='https://example.invalid/weekly' rect=[20 15 100 24]");
    cairo_show_text(cr, headline);
    cairo_tag_end(cr, CAIRO_TAG_LINK);
    cairo_move_to(cr, 20, 64);
    cairo_tag_begin(cr, CAIRO_TAG_LINK, "uri='file:///forbidden' rect=[20 45 100 24]");
    cairo_show_text(cr, "Local file");
    cairo_tag_end(cr, CAIRO_TAG_LINK);
    cairo_move_to(cr, 20, 20460);
    cairo_show_text(cr, "Footer");
    cairo_set_source_surface(cr, inlineImage, 250, 100);
    cairo_paint(cr);
    cairo_destroy(cr);
    cairo_surface_destroy(pdf);
    return bytes;
}

@interface LinkProbe : NSObject {
@public
    int hits;
}
@end
@implementation LinkProbe
- (void)openDocumentLink:(NSString *)url {
    CHECK([url isEqual:@"https://example.invalid/weekly"]);
    hits++;
}
@end

static NSEvent *mouse(NSView *view, NSEventType type, CGFloat x, CGFloat y) {
    NSPoint p = [view convertPoint:NSMakePoint(x,y) toView:nil];
    return [NSEvent mouseEventWithType:type location:p modifierFlags:0 timestamp:1
                windowNumber:[[view window] windowNumber] context:nil eventNumber:1 clickCount:1 pressure:1];
}

int main(void) {
    NSAutoreleasePool *pool = [[NSAutoreleasePool alloc] init];
    [NSApplication sharedApplication];
    NSRect frame = NSMakeRect(0, 0, 600, 430);
    ReaderWindow *window = [[ReaderWindow alloc] initWithContentRect:frame styleMask:NSTitledWindowMask
        backing:NSBackingStoreBuffered defer:NO];
    NSScrollView *scroll = [[[NSScrollView alloc] initWithFrame:frame] autorelease];
    [window setContentView:scroll];
    ReaderProbe *view = [[[ReaderProbe alloc] initWithFrame:frame] autorelease];
    [scroll setDocumentView:view];
    LinkProbe *probe = [[[LinkProbe alloc] init] autorelease];
    [view setController:probe];
    [window makeKeyAndOrderFront:nil];
    cairo_surface_t *blueImage = localImage(.1, .3, .8);
    NSData *blueNewsletter = newsletterWithImage(blueImage, "Newsletter");
    cairo_surface_destroy(blueImage);
    CHECK([view loadPDF:blueNewsletter]);
    [view fitWidth:600];
    [window display];
    CHECK(NSHeight([view frame]) == ceil(20500 * 600.0 / 450));
    checkPicture(view, NO);
    CHECK([view accessibilityLabel] && [[view accessibilityLabel] rangeOfString:@"Newsletter"].location != NSNotFound);
    [view mouseDown:mouse(view, NSLeftMouseDown, 42, 34)];
    CHECK(!probe->hits);
    [view mouseUp:mouse(view, NSLeftMouseUp, 42, 34)];
    CHECK(probe->hits == 1);
    [view mouseDown:mouse(view, NSLeftMouseDown, 42, 72)];
    [view mouseUp:mouse(view, NSLeftMouseUp, 42, 72)];
    CHECK(probe->hits == 1);
    [view mouseDown:mouse(view, NSLeftMouseDown, 27, 34)];
    [view mouseDragged:mouse(view, NSLeftMouseDragged, 153, 34)];
    [view mouseUp:mouse(view, NSLeftMouseUp, 153, 34)];
    CHECK(probe->hits == 1);
    [window makeFirstResponder:view];
    [view keyDown:[NSEvent keyEventWithType:NSKeyDown location:NSZeroPoint modifierFlags:0
        timestamp:1 windowNumber:[window windowNumber] context:nil characters:@"\t"
        charactersIgnoringModifiers:@"\t" isARepeat:NO keyCode:48]];
    [view keyDown:[NSEvent keyEventWithType:NSKeyDown location:NSZeroPoint modifierFlags:0
        timestamp:1 windowNumber:[window windowNumber] context:nil characters:@"\r"
        charactersIgnoringModifiers:@"\r" isARepeat:NO keyCode:36]];
    CHECK(probe->hits == 2);
    [view copy:nil];
    NSPasteboard *board = [NSPasteboard generalPasteboard];
    CHECK([[board stringForType:NSStringPboardType] hasPrefix:@"Newsletter"]);
    NSData *original = [view loadedPDFData];
    NSClipView *clip = [scroll contentView];
    [clip scrollToPoint:NSMakePoint(0, 180)];
    NSPoint cursor = NSMakePoint(150, 280);
    [view lumenSetZoom:1 at:cursor phase:LMZoomBegin];
    [view lumenSetZoom:2 at:cursor phase:LMZoomChange];
    CHECK([view lumenZoomScale] == 2);
    CHECK(NSWidth([view frame]) == 1200 && [scroll hasHorizontalScroller]);
    NSPoint magnified = [clip bounds].origin;
    CHECK(fabs(magnified.x - 150) < 1 && fabs(magnified.y - 460) < 1);
    [view lumenPanZoomBy:NSMakePoint(10, 20)];
    [view lumenPanZoomBy:NSMakePoint(30, 50)];
    CHECK(fabs(NSMinX([clip bounds]) - 120) < 1 && fabs(NSMinY([clip bounds]) - 410) < 1);
    [window display];
    CHECK([view hasRaster] && ![view hasRequest]);
    [view copy:nil];
    CHECK([[board stringForType:NSStringPboardType] hasPrefix:@"Newsletter"]);
    [view lumenSetZoom:1 at:NSZeroPoint phase:LMZoomCancel];
    CHECK([view lumenZoomScale] == 1 && ![scroll hasHorizontalScroller]);
    CHECK(fabs(NSMinY([clip bounds]) - 180) < 1);
    [view lumenSetZoom:1 at:cursor phase:LMZoomBegin];
    [view lumenPanZoomBy:NSMakePoint(0, 50)];
    CHECK(fabs(NSMinY([clip bounds]) - 130) < 1);
    [view lumenSetZoom:1 at:cursor phase:LMZoomCancel];
    CHECK(fabs(NSMinY([clip bounds]) - 180) < 1);
    CHECK([view loadedPDFData] == original);
    [clip scrollToPoint:NSZeroPoint];
    [view lumenSetZoom:2 at:NSZeroPoint phase:LMZoomStep];
    [view mouseDown:mouse(view, NSLeftMouseDown, 84, 68)];
    [view mouseUp:mouse(view, NSLeftMouseUp, 84, 68)];
    CHECK(probe->hits == 3);
    [view lumenSetZoom:1 at:NSZeroPoint phase:LMZoomStep];
    CHECK([view lumenTouchTextEnabled]);
    NSPoint word = NSMakePoint(42, 34);
    CHECK([view lumenTouchTextAt:word]);
    CHECK(![view lumenTouchTextAt:NSMakePoint(300, 34)]);
    [view lumenTouchTextTap:word count:2];
    CHECK(probe->hits == 3);
    NSRange selected = [view lumenTouchTextRange];
    CHECK(NSEqualRanges(selected, NSMakeRange(0, 10)));
    [view copy:nil];
    CHECK([[board stringForType:NSStringPboardType] isEqual:@"Newsletter"]);
    NSRect start = [view lumenTouchTextCaret:0];
    NSRect end = [view lumenTouchTextCaret:10];
    CHECK(NSHeight(start) > 10 && NSMinX(end) > NSMinX(start));
    CHECK([view lumenTouchTextIndex:NSMakePoint(NSMinX(end) + 1, NSMidY(end))] == 10);
    NSUInteger caret = NSNotFound;
    CHECK([[view lumenTouchTextSample:5 caret:&caret] isEqual:@"Newsletter"] && caret == 5);
    [view lumenTouchTextSelect:NSMakeRange(2, 4)];
    [view copy:nil];
    CHECK([[board stringForType:NSStringPboardType] isEqual:@"wsle"]);
    [view lumenTouchTextTap:NSMakePoint(42, 72) count:3];
    [view copy:nil];
    CHECK([[board stringForType:NSStringPboardType] isEqual:@"Local file"]);
    [view lumenTouchTextTap:word count:1];
    CHECK(probe->hits == 4 && [view lumenTouchTextRange].location == NSNotFound);
    [view lumenTouchTextScroll:1];
    CHECK(NSMinY([view visibleRect]) > 0);
    [view lumenTouchTextScroll:-1];
    CHECK(NSMinY([view visibleRect]) == 0);
    [view selectAll:nil];
    [view copy:nil];
    CHECK([[board stringForType:NSStringPboardType] rangeOfString:@"Footer"].location != NSNotFound);
    [view pageDown:nil];
    CHECK(NSMinY([view visibleRect]) > 100);
    [view scrollRectToVisible:NSMakeRect(0, NSHeight([view frame])-5, 30, 5)];
    [window display];
    CHECK(NSMaxY([view visibleRect]) >= NSHeight([view frame])-1);
    [view fitWidth:360];
    CHECK(NSHeight([view frame]) == 16400);
    [view lumenSetZoom:2 at:NSMakePoint(120, 110) phase:LMZoomStep];
    CHECK([view lumenZoomScale] == 2 && NSHeight([view frame]) == ceil(20500 * 600.0 * 2 / 450));
    CHECK(![view loadPDF:[@"broken replacement" dataUsingEncoding:NSUTF8StringEncoding]]);
    CHECK(NSHeight([view frame]) == ceil(20500 * 600.0 * 2 / 450));
    CHECK([view loadedPDFData] == original);
    [clip scrollToPoint:NSZeroPoint];
    CHECK([[view string] rangeOfString:@"Newsletter"].location != NSNotFound);
    cairo_surface_t *orangeImage = localImage(.9, .35, .05);
    NSData *orangeNewsletter = newsletterWithImage(orangeImage, "Replacement issue");
    cairo_surface_destroy(orangeImage);
    [view lumenSetZoom:2 at:cursor phase:LMZoomBegin];
    [view lumenSetZoom:3 at:cursor phase:LMZoomChange];
    [window display];
    CHECK([view loadPDF:orangeNewsletter]);
    [view lumenSetZoom:4 at:cursor phase:LMZoomEnd];  // Must not finish on new content.
    CHECK([view lumenZoomScale] == 2);
    CHECK([[view string] rangeOfString:@"Replacement issue"].location != NSNotFound);
    // Retire an in-flight preview before the main loop can deliver it.
    [view lumenSetZoom:1 at:NSZeroPoint phase:LMZoomStep];
    [clip scrollToPoint:NSZeroPoint];
    CHECK([view loadPDF:blueNewsletter]);
    [window display];
    CHECK([view hasRequest]);
    CHECK([view loadPDF:orangeNewsletter]);
    CHECK(![view hasRaster]);
    checkPicture(view, YES);
    // Keep the same paper point across a change of backing scale. A late
    // full-resolution answer for the previous screen must not be reused.
    window->density = 2;
    [window display];
    CHECK([view hasRequest]);
    checkPicture(view, YES);
    window->density = 1;
    [window display];
    CHECK([view hasRequest]);
    [view discardRasters];
    CHECK(![view hasRaster]);
    [window display];
    CHECK([view hasRequest]);
    [view clearDocument];
    CHECK([view settle] && ![view hasRaster]);
    CHECK(NSHeight([view frame]) == 1);
    CHECK([view lumenZoomScale] == 0);
    CHECK([[view string] length] == 0 && [view loadedPDFData] == nil);
    CHECK(![view lumenTouchTextEnabled] && [view lumenTouchTextRange].location == NSNotFound);
    CHECK(![view loadPDF:[@"invalid data" dataUsingEncoding:NSUTF8StringEncoding]]);
    // Closing and releasing the view before delivery must not retain the
    // window or send a callback to a dead owner.
    NSAutoreleasePool *turn = [NSAutoreleasePool new];
    ReaderProbe *closing = [[ReaderProbe alloc] initWithFrame:frame];
    [scroll setDocumentView:closing];
    CHECK([closing loadPDF:orangeNewsletter]);
    [window display];
    CHECK([closing hasRequest]);
    [scroll setDocumentView:view];
    [closing release];
    [turn drain];
    [window close];
    [[NSRunLoop currentRunLoop] runUntilDate:[NSDate dateWithTimeIntervalSinceNow:.15]];
    [pool drain];
    if (!failures) puts("LMDocumentView: all checks passed");
    return failures != 0;
}
