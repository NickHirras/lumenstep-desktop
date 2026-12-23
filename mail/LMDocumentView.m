// SPDX-License-Identifier: GPL-2.0-or-later
#import "LMDocumentView.h"
#import "../kit/LumenKit.h"
#include <poppler.h>
#include <cairo.h>
#include <math.h>

@interface NSObject (LMDocumentController)
- (void)openDocumentLink:(NSString *)url;
@end

// Render in strips so a long newsletter never needs a full-height bitmap.
// Poppler's link rectangles use PDF bottom-left coordinates; text selections
// and drawing both use a top-left origin.
enum { TileHeight = 384 };

@implementation LMDocumentView
- (NSString *)accessibilityLabel { return [self string]; }
- (id)initWithFrame:(NSRect)frame {
    if (!(self = [super initWithFrame:frame])) return nil;
    tiles = [[NSCache alloc] init];
    [tiles setTotalCostLimit:24 * 1024 * 1024];
    [tiles setCountLimit:10];
    return self;
}

- (void)setController:(id)c { controller = c; }
- (NSData *)loadedPDFData { return pdfData; }
- (BOOL)isFlipped { return YES; }
- (BOOL)isOpaque { return YES; }
- (BOOL)acceptsFirstResponder { return YES; }

- (void)resetSelection {
    [selection release]; selection = nil;
    if (highlight) cairo_region_destroy(highlight);
    highlight = NULL;
}

- (void)discardPage {
    [self resetSelection];
    tracking = dragging = NO;
    [text release]; text = nil;
    [pdfData release]; pdfData = nil;
    focusedLink = NSNotFound;
    [links release]; links = nil;
    [tiles removeAllObjects];
    if (page) g_object_unref(page);
    if (document) g_object_unref(document);
    page = NULL;
    document = NULL;
    zoom = left = 0;
}

- (void)clearDocument {
    [self discardPage];
    [self setFrameSize:NSMakeSize(NSWidth([self frame]), 1)];
    [[self window] invalidateCursorRectsForView:self];
    [self setNeedsDisplay:YES];
}

- (void)dealloc {
    [self discardPage];
    [tiles release];
    [super dealloc];
}

- (BOOL)loadPDF:(NSData *)data {
    // Keep the readable first layout if a later image update is invalid.
    if (![data length] || [data length] > 32 * 1024 * 1024) return NO;
    GBytes *bytes = g_bytes_new([data bytes], [data length]);
    PopplerDocument *next = poppler_document_new_from_bytes(bytes, NULL, NULL);
    g_bytes_unref(bytes);
    PopplerPage *first = next && poppler_document_get_n_pages(next) == 1 ? poppler_document_get_page(next, 0) : NULL;
    double w = 0, h = 0;
    if (first) poppler_page_get_size(first, &w, &h);
    if (!(w >= 1 && w <= 4096 && h >= 1 && h <= 24000)) {
        if (first) g_object_unref(first);
        if (next) g_object_unref(next);
        return NO;
    }
    [self discardPage];
    pdfData = [data copy];
    document = next;
    page = first;
    paper = NSMakeSize(w, h);
    NSMutableArray *actions = [NSMutableArray array];
    GList *mappings = poppler_page_get_link_mapping(page);
    for (GList *p = mappings; p && [actions count] < 2048; p = p->next) {
        PopplerLinkMapping *m = p->data;
        if (!m->action || m->action->type != POPPLER_ACTION_URI || !m->action->uri.uri) continue;
        NSString *url = [NSString stringWithUTF8String:m->action->uri.uri];
        if (![url length] || [url length] > 4096 ||
            !([url hasPrefix:@"https://"] || [url hasPrefix:@"http://"]) ||
            [url rangeOfString:@"\\"].location != NSNotFound ||
            [url rangeOfCharacterFromSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]].location != NSNotFound ||
            [url rangeOfCharacterFromSet:[NSCharacterSet controlCharacterSet]].location != NSNotFound) continue;
        NSURL *destination = [NSURL URLWithString:url];
        if (![[destination host] length] || [destination user] || [destination password]) continue;
        PopplerRectangle r = m->area;
        NSRect rect = NSMakeRect(r.x1, h-r.y2, r.x2-r.x1, r.y2-r.y1);
        if (!NSIntersectsRect(rect, NSMakeRect(0, 0, w, h))) continue;
        [actions addObject:[NSArray arrayWithObjects:[NSValue valueWithRect:rect], url, nil]];
    }
    poppler_page_free_link_mapping(mappings);
    links = [actions copy];
    [self fitWidth:MAX(1, NSWidth([self frame]))];
    return YES;
}

- (void)fitWidth:(CGFloat)width {
    if (!page || !isfinite(width) || width < 1) return;
    CGFloat w = floor(MIN(width, MIN(900, 1.75 * paper.width)));
    CGFloat scale = w / paper.width;
    CGFloat offset = floor((width - w) / 2);
    NSSize size = NSMakeSize(width, ceil(scale * paper.height));
    if (zoom == scale && left == offset && NSEqualSizes([self frame].size, size)) return;
    if (zoom != scale) [tiles removeAllObjects];
    zoom = scale;
    left = offset;
    [self setFrameSize:size];
    [[self window] invalidateCursorRectsForView:self];
    [self setNeedsDisplay:YES];
}

- (NSImage *)tileAt:(NSInteger)y {
    NSInteger density = [[self window] backingScaleFactor] > 1 ? 2 : 1;
    NSNumber *key = [NSNumber numberWithInteger:2 * y + density];
    NSImage *img = [tiles objectForKey:key];
    if (img) return img;
    NSSize size = NSMakeSize(round(paper.width * zoom), MIN(TileHeight, NSHeight([self bounds]) - y));
    int w = size.width * density, h = size.height * density;
    if (w <= 0 || h <= 0) return nil;
    cairo_surface_t *surface = cairo_image_surface_create(CAIRO_FORMAT_RGB24, w, h);
    cairo_t *cr = cairo_create(surface);
    cairo_set_source_rgb(cr, 1, 1, 1);
    cairo_paint(cr);
    cairo_scale(cr, density, density);
    cairo_translate(cr, 0, -y);
    cairo_scale(cr, zoom, zoom);
    poppler_page_render(page, cr);
    BOOL ok = cairo_status(cr) == CAIRO_STATUS_SUCCESS;
    cairo_destroy(cr);
    cairo_surface_flush(surface);
    if (ok && cairo_surface_status(surface) == CAIRO_STATUS_SUCCESS) {
        NSBitmapImageRep *rep = [[[NSBitmapImageRep alloc] initWithBitmapDataPlanes:NULL
            pixelsWide:w pixelsHigh:h bitsPerSample:8 samplesPerPixel:3 hasAlpha:NO
            isPlanar:NO colorSpaceName:NSCalibratedRGBColorSpace bytesPerRow:3*w bitsPerPixel:24] autorelease];
        unsigned char *dst = [rep bitmapData];
        const unsigned char *src = cairo_image_surface_get_data(surface);
        int stride = cairo_image_surface_get_stride(surface);
        if (dst && src) {
            for (int j=0; j<h; j++) {
                const uint32_t *row = (const uint32_t *)(src + j*stride);
                for (int x=0; x<w; x++) {
                    *dst++ = row[x] >> 16;
                    *dst++ = row[x] >> 8;
                    *dst++ = row[x];
                }
            }
            img = [[[NSImage alloc] initWithSize:size] autorelease];
            [rep setSize:size];
            [img addRepresentation:rep];
            [tiles setObject:img forKey:key cost:w*h*4];
        }
    }
    cairo_surface_destroy(surface);
    return img;
}

- (NSRect)linkRect:(NSUInteger)index {
    NSRect r = [[[links objectAtIndex:index] objectAtIndex:0] rectValue];
    return NSMakeRect(left+r.origin.x*zoom,r.origin.y*zoom,r.size.width*zoom,r.size.height*zoom);
}
- (BOOL)becomeFirstResponder { [self setNeedsDisplay:YES]; return YES; }
- (BOOL)resignFirstResponder { [self setNeedsDisplay:YES]; return YES; }

- (void)drawRect:(NSRect)dirty {
    [[NSColor whiteColor] setFill];
    NSRectFill(dirty);
    if (!page) return;
    NSRect visible = NSIntersectionRect([self visibleRect], dirty);
    if (NSIsEmptyRect(visible)) return;
    NSInteger first = floor(NSMinY(visible) / TileHeight) * TileHeight;
    for (NSInteger y=first; y < NSMaxY(visible); y+=TileHeight) {
        NSImage *image = [self tileAt:y];
        NSSize size = [image size];
        [image drawInRect:NSMakeRect(left, y, size.width, size.height) fromRect:NSZeroRect
                operation:NSCompositeCopy fraction:1 respectFlipped:YES hints:nil];
    }
    if (focusedLink < [links count] && [[self window] firstResponder] == self) {
        [LMColorAccentText() setStroke];
        NSBezierPath *ring = [NSBezierPath bezierPathWithRect:NSInsetRect([self linkRect:focusedLink],-3,-3)];
        [ring setLineWidth:LMStrokeFocus];
        [ring stroke];
    }
    if (highlight) {
        [[LMColorAccent() colorWithAlphaComponent:.3] setFill];
        int count = cairo_region_num_rectangles(highlight);
        for (int i=0; i<count; i++) {
            cairo_rectangle_int_t r;
            cairo_region_get_rectangle(highlight, i, &r);
            NSRect rect = NSMakeRect(left + r.x*zoom, r.y*zoom, r.width*zoom, r.height*zoom);
            if (NSIntersectsRect(visible, rect)) NSRectFillUsingOperation(rect, NSCompositeSourceOver);
        }
    }
}

- (void)resetCursorRects {
    NSRect visible = [self visibleRect];
    for (NSArray *link in links) {
        NSRect r = [[link objectAtIndex:0] rectValue];
        r = NSIntersectionRect(NSMakeRect(left + r.origin.x*zoom, r.origin.y*zoom,
                                          r.size.width*zoom, r.size.height*zoom), visible);
        if (!NSIsEmptyRect(r)) [self addCursorRect:r cursor:[NSCursor pointingHandCursor]];
    }
}

- (NSPoint)paperPoint:(NSEvent *)event {
    NSPoint p = [self convertPoint:[event locationInWindow] fromView:nil];
    return NSMakePoint((p.x-left)/zoom, p.y/zoom);
}

- (void)selectTo:(NSPoint)p style:(PopplerSelectionStyle)style {
    [self resetSelection];
    PopplerRectangle range = {anchor.x, anchor.y, p.x, p.y};
    highlight = poppler_page_get_selected_region(page, 1, style, &range);
    char *s = poppler_page_get_selected_text(page, style, &range);
    if (s) selection = [[NSString alloc] initWithUTF8String:s];
    g_free(s);
    [self setNeedsDisplay:YES];
}

- (void)mouseDown:(NSEvent *)event {
    if (!page) return;
    [[self window] makeFirstResponder:self];
    focusedLink = NSNotFound;
    anchor = [self paperPoint:event];
    tracking = YES;
    dragging = [event clickCount] > 1;
    if (dragging) {
        [self selectTo:anchor style:[event clickCount] == 2 ? POPPLER_SELECTION_WORD : POPPLER_SELECTION_LINE];
    } else {
        [self resetSelection];
        [self setNeedsDisplay:YES];
    }
}

- (void)mouseDragged:(NSEvent *)event {
    if (!tracking) return;
    [self autoscroll:event];
    NSPoint p = [self paperPoint:event];
    if (!dragging && hypot(p.x-anchor.x, p.y-anchor.y) * zoom < 3) return;
    dragging = YES;
    [self selectTo:p style:POPPLER_SELECTION_GLYPH];
}

- (void)mouseUp:(NSEvent *)event {
    if (!tracking) return;
    tracking = NO;
    if (dragging) return;
    NSPoint p = [self paperPoint:event];
    for (NSArray *link in links) {
        NSRect r = [[link objectAtIndex:0] rectValue];
        if (NSPointInRect(anchor, r) && NSPointInRect(p, r)) {
            focusedLink = [links indexOfObjectIdenticalTo:link];
            [controller openDocumentLink:[link objectAtIndex:1]];
            return;
        }
    }
}

// Opt in to the Lumen theme's read-only Copy / Select All menu.
- (BOOL)lumenSelectableDocument { return page != NULL; }
- (BOOL)isEditable { return NO; }
- (BOOL)isSelectable { return YES; }
- (NSRange)selectedRange { return NSMakeRange(0, [selection length]); }
- (NSString *)string {
    if (!text && page) {
        char *s = poppler_page_get_text(page);
        if (s) text = [[NSString alloc] initWithUTF8String:s];
        g_free(s);
    }
    return text ?: @"";
}
- (void)copy:(id)sender {
    if (![selection length]) return;
    NSPasteboard *board = [NSPasteboard generalPasteboard];
    [board declareTypes:[NSArray arrayWithObject:NSStringPboardType] owner:nil];
    [board setString:selection forType:NSStringPboardType];
}
- (void)selectAll:(id)sender {
    if (!page) return;
    [self resetSelection];
    PopplerRectangle range = {0, 0, paper.width, paper.height};
    highlight = poppler_page_get_selected_region(page, 1, POPPLER_SELECTION_GLYPH, &range);
    selection = [[self string] copy];
    [self setNeedsDisplay:YES];
}

- (void)moveBy:(CGFloat)amount {
    NSScrollView *scroll = [self enclosingScrollView];
    NSClipView *clip = [scroll contentView];
    NSPoint point = [clip bounds].origin;
    point.y += amount;
    [clip scrollToPoint:[clip constrainScrollPoint:point]];
    [scroll reflectScrolledClipView:clip];
}
- (void)pageDown:(id)sender { [self moveBy:NSHeight([self visibleRect]) * .9]; }
- (void)keyDown:(NSEvent *)event {
    NSString *key = [event charactersIgnoringModifiers];
    unichar c = [key length] == 1 ? [key characterAtIndex:0] : 0;
    if ([event modifierFlags] & (NSCommandKeyMask | NSControlKeyMask)) {
        if (c == 'c') { [self copy:nil]; return; }
        if (c == 'a') { [self selectAll:nil]; return; }
    } else {
        if ((c == '\t' || c == NSBackTabCharacter) && [links count]) {
            BOOL back = c == NSBackTabCharacter || ([event modifierFlags] & NSShiftKeyMask);
            NSUInteger count = [links count];
            if (focusedLink >= count) focusedLink = back ? count-1 : 0;
            else focusedLink = (focusedLink + (back ? count-1 : 1)) % count;
            [self scrollRectToVisible:NSInsetRect([self linkRect:focusedLink],-6,-6)];
            [self setNeedsDisplay:YES];
            return;
        }
        if (c == '\r' && focusedLink < [links count]) {
            if (![event isARepeat]) [controller openDocumentLink:[[links objectAtIndex:focusedLink] objectAtIndex:1]];
            return;
        }
        switch (c) {
            case ' ': case NSPageDownFunctionKey: [self pageDown:nil]; return;
            case NSPageUpFunctionKey: [self moveBy:-NSHeight([self visibleRect]) * .9]; return;
            case NSHomeFunctionKey: [self moveBy:-NSHeight([self bounds])]; return;
            case NSEndFunctionKey: [self moveBy:NSHeight([self bounds])]; return;
        }
    }
    [[self window] keyDown:event];
}
@end
