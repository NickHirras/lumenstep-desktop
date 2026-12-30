// SPDX-License-Identifier: GPL-2.0-or-later
// Exercise the native Mail reader under Xvfb with an in-memory document.
#import "LMDocumentView.h"
#import "../kit/LumenScroll.h"
#include <cairo-pdf.h>
#include <stdio.h>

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

static cairo_status_t append(void *buf, const unsigned char *p, unsigned int n) {
    [(NSMutableData *)buf appendBytes:p length:n];
    return CAIRO_STATUS_SUCCESS;
}

static NSData *newsletter(void) {
    NSMutableData *bytes = [NSMutableData data];
    cairo_surface_t *pdf = cairo_pdf_surface_create_for_stream(append, bytes, 450, 20500);
    cairo_t *cr = cairo_create(pdf);
    cairo_set_font_size(cr, 18);
    cairo_move_to(cr, 20, 34);
    cairo_tag_begin(cr, CAIRO_TAG_LINK, "uri='https://example.invalid/weekly' rect=[20 15 100 24]");
    cairo_show_text(cr, "Newsletter");
    cairo_tag_end(cr, CAIRO_TAG_LINK);
    cairo_move_to(cr, 20, 64);
    cairo_tag_begin(cr, CAIRO_TAG_LINK, "uri='file:///forbidden' rect=[20 45 100 24]");
    cairo_show_text(cr, "Local file");
    cairo_tag_end(cr, CAIRO_TAG_LINK);
    cairo_move_to(cr, 20, 20460);
    cairo_show_text(cr, "Footer");
    cairo_surface_t *inlineImage = cairo_image_surface_create(CAIRO_FORMAT_RGB24, 80, 50);
    cairo_t *image = cairo_create(inlineImage);
    cairo_set_source_rgb(image, .1, .3, .8);
    cairo_paint(image);
    cairo_destroy(image);
    cairo_set_source_surface(cr, inlineImage, 250, 100);
    cairo_paint(cr);
    cairo_surface_destroy(inlineImage);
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
    NSWindow *window = [[NSWindow alloc] initWithContentRect:frame styleMask:NSTitledWindowMask
        backing:NSBackingStoreBuffered defer:NO];
    NSScrollView *scroll = [[[NSScrollView alloc] initWithFrame:frame] autorelease];
    [window setContentView:scroll];
    LMDocumentView *view = [[[LMDocumentView alloc] initWithFrame:frame] autorelease];
    [scroll setDocumentView:view];
    LinkProbe *probe = [[[LinkProbe alloc] init] autorelease];
    [view setController:probe];
    [window makeKeyAndOrderFront:nil];
    CHECK([view loadPDF:newsletter()]);
    [view fitWidth:600];
    [window display];
    CHECK(NSHeight([view frame]) == ceil(20500 * 600.0 / 450));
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
    CHECK(probe->hits == 2);
    [view lumenSetZoom:1 at:NSZeroPoint phase:LMZoomStep];
    CHECK([view lumenTouchTextEnabled]);
    NSPoint word = NSMakePoint(42, 34);
    CHECK([view lumenTouchTextAt:word]);
    CHECK(![view lumenTouchTextAt:NSMakePoint(300, 34)]);
    [view lumenTouchTextTap:word count:2];
    CHECK(probe->hits == 2);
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
    CHECK(probe->hits == 3 && [view lumenTouchTextRange].location == NSNotFound);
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
    CHECK(![view loadPDF:[@"broken replacement" dataUsingEncoding:NSUTF8StringEncoding]]);
    CHECK(NSHeight([view frame]) == 16400);
    [view clearDocument];
    CHECK(NSHeight([view frame]) == 1);
    CHECK([view lumenZoomScale] == 0);
    CHECK(![view lumenTouchTextEnabled] && [view lumenTouchTextRange].location == NSNotFound);
    CHECK(![view loadPDF:[@"invalid data" dataUsingEncoding:NSUTF8StringEncoding]]);
    [window close];
    [pool drain];
    if (!failures) puts("LMDocumentView: all checks passed");
    return failures != 0;
}
