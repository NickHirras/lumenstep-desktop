// SPDX-License-Identifier: GPL-2.0-or-later
#import "LMDocumentView.h"
#import "../kit/LumenKit.h"
#import "../kit/LumenScroll.h"
#include <poppler.h>
#include <cairo.h>
#include <math.h>

@interface NSObject (LMDocumentController)
- (void)openDocumentLink:(NSString *)url;
- (void)documentRenderFailed;
@end

// Poppler decodes pictures again on each render, even when Cairo clips the
// output to a small tile. Make one page preview for motion, then refine a
// viewport (including a margin for scrolling) in a single pass. Never share
// the page used for selection, links and accessible text with that worker.
enum { PreviewPixels = 6 * 1024 * 1024, DetailPixels = 10 * 1024 * 1024 };

// Leave room for outward pixel rounding and stay within Cairo image limits.
static CGFloat rasterScale(NSSize size, CGFloat requested, int budget) {
    CGFloat limit = MIN(sqrt(budget / ((size.width + 1) * (size.height + 1))),
                        30000 / MAX(size.width, size.height));
    return MIN(requested, limit);
}

@interface LMMailRaster : NSObject {
@public
    LMDocumentView *owner;  // Read and cleared only on the main thread.
    NSData *source;
    BOOL preview;
    NSTimer *delay;  // Owned by the main run loop until it fires or is cancelled.
    gint cancelled;
    CGFloat scale;         // Pixels per PDF point.
    NSRect pixels;         // Integral bounds in the scaled page.
    unsigned char *rgb;
}
- (void)start:(NSTimer *)timer;
- (void)render;
- (void)draw:(NSRect)dirty zoom:(CGFloat)zoom left:(CGFloat)left;
@end

@interface LMDocumentView ()
- (NSRect)linkRect:(NSUInteger)index;
- (void)moveByX:(CGFloat)x y:(CGFloat)y;
- (void)rasterFinished:(LMMailRaster *)raster;
@end

@implementation LMMailRaster
- (void)dealloc {
    [source release];
    free(rgb);
    [super dealloc];
}

- (void)deliver { [owner rasterFinished:self]; }

- (void)start:(NSTimer *)timer {
    delay = nil;
    [NSThread detachNewThreadSelector:@selector(render) toTarget:self withObject:nil];
}

- (void)render {
    NSAutoreleasePool *pool = [NSAutoreleasePool new];
    GBytes *bytes = g_bytes_new_static([source bytes], [source length]);
    PopplerDocument *doc = poppler_document_new_from_bytes(bytes, NULL, NULL);
    g_bytes_unref(bytes);
    PopplerPage *page = doc ? poppler_document_get_page(doc, 0) : NULL;
    int w = NSWidth(pixels), h = NSHeight(pixels);
    if (page && !g_atomic_int_get(&cancelled)) {
        cairo_surface_t *surface = cairo_image_surface_create(CAIRO_FORMAT_RGB24, w, h);
        cairo_t *cr = cairo_create(surface);
        cairo_set_source_rgb(cr, 1, 1, 1);
        cairo_paint(cr);
        cairo_translate(cr, -NSMinX(pixels), -NSMinY(pixels));
        cairo_scale(cr, scale, scale);
        poppler_page_render(page, cr);
        cairo_surface_flush(surface);
        if (!g_atomic_int_get(&cancelled) && !cairo_status(cr) && !cairo_surface_status(surface)) {
            const unsigned char *src = cairo_image_surface_get_data(surface);
            int stride = cairo_image_surface_get_stride(surface);
            unsigned char *dst = rgb = malloc((size_t)w * h * 3);
            for (int y = 0; dst && y < h; y++) {
                // NSDrawBitmap puts its first scanline at the bottom of this flipped view.
                const uint32_t *row = (const uint32_t *)(src + (h - y - 1) * stride);
                for (int x = 0; x < w; x++) {
                    *dst++ = row[x] >> 16;
                    *dst++ = row[x] >> 8;
                    *dst++ = row[x];
                }
            }
        }
        cairo_destroy(cr);
        cairo_surface_destroy(surface);
    }
    if (page) g_object_unref(page);
    if (doc) g_object_unref(doc);
    [source release]; source = nil;
    [self performSelectorOnMainThread:@selector(deliver) withObject:nil waitUntilDone:NO];
    [pool drain];
}

// Give AppKit only the rows and columns being exposed. In particular, a
// pinch must never convert or scale an entire newsletter on each frame.
- (void)draw:(NSRect)dirty zoom:(CGFloat)zoom left:(CGFloat)left {
    CGFloat ratio = scale / zoom;
    NSRect sample = NSMakeRect((NSMinX(dirty) - left) * ratio, NSMinY(dirty) * ratio,
                               NSWidth(dirty) * ratio, NSHeight(dirty) * ratio);
    // Include neighbouring samples for interpolation at a dirty edge.
    if (ratio != floor(ratio)) sample = NSInsetRect(sample, -1, -1);
    sample = NSIntersectionRect(NSIntegralRect(sample), pixels);
    if (NSIsEmptyRect(sample)) return;
    NSRect dst = NSMakeRect(left + NSMinX(sample) / ratio, NSMinY(sample) / ratio,
                            NSWidth(sample) / ratio, NSHeight(sample) / ratio);
    NSInteger stride = 3 * NSWidth(pixels);
    NSInteger offset = (NSMaxY(pixels) - NSMaxY(sample)) * stride + 3 * (NSMinX(sample) - NSMinX(pixels));
    const unsigned char *planes[5] = {rgb + offset};
    NSDrawBitmap(dst, NSWidth(sample), NSHeight(sample), 8, 3, 24, stride, NO, NO,
                 NSCalibratedRGBColorSpace, planes);
}
@end

@implementation LMDocumentView
- (NSString *)accessibilityLabel { return [self string]; }
- (id)initWithFrame:(NSRect)frame {
    if (!(self = [super initWithFrame:frame])) return nil;
    readingScale = 1;
    return self;
}

- (void)setController:(id)c { controller = c; }
- (NSData *)loadedPDFData { return pdfData; }
- (BOOL)isFlipped { return YES; }
- (BOOL)isOpaque { return YES; }
- (BOOL)acceptsFirstResponder { return YES; }

- (void)resetSelection {
    touchRange = NSMakeRange(NSNotFound, 0);
    [selection release]; selection = nil;
    if (highlight) cairo_region_destroy(highlight);
    highlight = NULL;
}

- (void)discardPage {
    [self resetSelection];
    tracking = dragging = NO;
    g_clear_pointer(&touchRects, g_free);
    g_clear_pointer(&touchOffsets, g_free);
    touchCount = 0;
    touchLayoutRead = NO;
    [text release]; text = nil;
    [pdfData release]; pdfData = nil;
    focusedLink = NSNotFound;
    [links release]; links = nil;
    [self discardRasters];
    if (pinchScale) readingScale = pinchScale;
    pinchScale = 0;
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
    if (pending) pending->owner = nil;
    [pending release];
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
    NSScrollView *scroll = [self enclosingScrollView];
    [self fitWidth:MAX(1, scroll ? [scroll contentSize].width : NSWidth([self frame]))];
    return YES;
}

- (void)fitWidth:(CGFloat)width {
    if (!page || !isfinite(width) || width < 1) return;
    CGFloat baseline = floor(MIN(width, MIN(900, 1.75 * paper.width)));
    CGFloat w = MAX(1, round(baseline * readingScale));
    CGFloat scale = w / paper.width;
    CGFloat offset = MAX(0, floor((width - w) / 2));
    NSSize size = NSMakeSize(MAX(width, w), ceil(scale * paper.height));
    NSScrollView *scroll = [self enclosingScrollView];
    BOOL pans = w > width;
    if ([scroll hasHorizontalScroller] != pans) [scroll setHasHorizontalScroller:pans];
    if (zoom == scale && left == offset && NSEqualSizes([self frame].size, size)) return;
    zoom = scale;
    left = offset;
    [self setFrameSize:size];
    [[self window] invalidateCursorRectsForView:self];
    [self setNeedsDisplay:YES];
}

- (void)setReadingScale:(CGFloat)scale {
    readingScale = LMZoomTextScale(scale);
    pinchScale = 0;
}

- (CGFloat)lumenZoomScale {
    if (!page || ([controller respondsToSelector:@selector(canZoomMailReader)] &&
                  ![(id<LMMailReadingZoom>)controller canZoomMailReader])) return 0;
    return readingScale;
}

- (NSPoint)keyboardZoomPoint {
    NSRect visible = [self visibleRect];
    if (focusedLink < [links count]) {
        NSRect link = NSIntersectionRect([self linkRect:focusedLink], visible);
        if (!NSIsEmptyRect(link)) return NSMakePoint(NSMidX(link), NSMidY(link));
    }
    return NSMakePoint(NSMidX(visible), NSMidY(visible));
}

- (void)placePaperPoint:(NSPoint)point atOffset:(NSPoint)offset {
    NSScrollView *scroll = [self enclosingScrollView];
    NSClipView *clip = [scroll contentView];
    NSPoint target = NSMakePoint(left + point.x * zoom - offset.x, point.y * zoom - offset.y);
    [clip scrollToPoint:[clip constrainScrollPoint:target]];
    [scroll reflectScrolledClipView:clip];
}

- (void)lumenPanZoomBy:(NSPoint)translation {
    if (!pinchScale) return;
    [self placePaperPoint:pinchPaper atOffset:NSMakePoint(pinchOffset.x + translation.x,
                                                       pinchOffset.y + translation.y)];
}

- (void)lumenSetZoom:(CGFloat)scale at:(NSPoint)point phase:(NSInteger)phase {
    NSScrollView *scroll = [self enclosingScrollView];
    if (!page || !scroll || zoom <= 0) return;
    if (![self lumenZoomScale]) {
        if (phase == LMZoomBegin || phase == LMZoomStep) return;
        phase = LMZoomCancel;
    }
    NSClipView *clip = [scroll contentView];
    NSPoint origin = [clip bounds].origin;
    NSPoint offset = NSMakePoint(point.x - origin.x, point.y - origin.y);
    NSPoint paperPoint = NSMakePoint((point.x - left) / zoom, point.y / zoom);
    if (phase == LMZoomBegin) {
        pinchScale = readingScale;
        pinchPaper = paperPoint;
        pinchOffset = offset;
        if ([scroll respondsToSelector:@selector(resetScroll)]) [(LMScrollView *)scroll resetScroll];
        return;
    }
    if (phase == LMZoomEnd || phase == LMZoomCancel || phase == LMZoomChange) {
        if (!pinchScale) return;
        paperPoint = pinchPaper;
        offset = pinchOffset;
        if (phase == LMZoomCancel) scale = pinchScale;
        if (phase != LMZoomChange) pinchScale = 0;
    }
    scale = LMZoomTextScale(scale);
    if (readingScale != scale) {
        if ([scroll respondsToSelector:@selector(resetScroll)]) [(LMScrollView *)scroll resetScroll];
        readingScale = scale;
        CGFloat width = MAX(1, [scroll contentSize].width);
        [self fitWidth:width];
        if (width != [scroll contentSize].width)
            [self fitWidth:MAX(1, [scroll contentSize].width)];
        [self placePaperPoint:paperPoint atOffset:offset];
        [[self window] invalidateCursorRectsForView:self];
    } else if (phase == LMZoomCancel) {
        [self placePaperPoint:paperPoint atOffset:offset];
    }
    if (phase == LMZoomEnd || phase == LMZoomCancel) [self setNeedsDisplay:YES];
    if ([controller respondsToSelector:@selector(readingZoomChanged:persist:)])
        [(id<LMMailReadingZoom>)controller readingZoomChanged:readingScale
            persist:phase == LMZoomEnd || phase == LMZoomStep];
}

- (void)cancelRaster {
    if (pending && pending->delay) {
        [pending->delay invalidate];
        [pending release]; pending = nil;
    }
    // An active Poppler call cannot be interrupted. Keep its slot occupied
    // until it returns, even across rapid changes of message.
    if (pending) g_atomic_int_set(&pending->cancelled, 1);
}

- (void)discardRasters {
    [self cancelRaster];
    [overview release]; overview = nil;
    [detail release]; detail = nil;
    renderFailed = NO;
}

- (void)rasterFinished:(LMMailRaster *)raster {
    // A progressive replacement, another message or a closed reader may
    // have retired this request while Poppler was inside its one render.
    if (!g_atomic_int_get(&raster->cancelled)) {
        if (!raster->rgb) renderFailed = YES;
        else if (raster->preview) overview = [raster retain];
        else {
            [detail release];
            detail = [raster retain];
        }
    }
    [pending release]; pending = nil;
    // The next draw consults the *current* viewport. No queue of obsolete
    // scroll positions, magnifications or messages can accumulate.
    if (renderFailed && !overview && [controller respondsToSelector:@selector(documentRenderFailed)])
        [controller documentRenderFailed];
    else if (page) [self setNeedsDisplay:YES];
}

- (void)requestRaster:(NSRect)rect scale:(CGFloat)scale preview:(BOOL)preview {
    if (renderFailed || NSIsEmptyRect(rect)) return;
    if (pending) {
        if (!pending->delay || (pending->scale == scale && NSEqualRects(rect, pending->pixels))) return;
        [self cancelRaster];
    }
    pending = [LMMailRaster new];
    pending->owner = self;
    pending->source = [pdfData retain];
    pending->pixels = rect;
    pending->scale = scale;
    pending->preview = preview;
    if (preview) [pending start:nil];
    else {
        // Coalesce wheel, pan and resize updates for one scroll sample.
        // The preview, hit testing and selection still move on every frame.
        pending->delay = [NSTimer scheduledTimerWithTimeInterval:LMScrollSampleMs / 1000.
            target:pending selector:@selector(start:) userInfo:nil repeats:NO];
    }
}

- (void)drawPage:(NSRect)dirty {
    CGFloat density = MAX(1, [[self window] backingScaleFactor]);
    CGFloat scale = zoom * density;
    if (!overview) {
        scale = rasterScale(paper, scale, PreviewPixels);
        [self requestRaster:NSMakeRect(0, 0, ceil(paper.width * scale), ceil(paper.height * scale))
                      scale:scale preview:YES];
        return;
    }
    NSRect visible = NSIntersectionRect(NSOffsetRect([self visibleRect], -left, 0),
        NSMakeRect(0, 0, round(paper.width * zoom), NSHeight([self bounds])));
    if (NSIsEmptyRect(visible)) return;
    // Cap pathological window/backing sizes before adding overscan.
    density = rasterScale(visible.size, density, DetailPixels);
    scale = zoom * density;
    NSRect viewport = NSIntegralRect(NSMakeRect(NSMinX(visible) * density, NSMinY(visible) * density,
                                               NSWidth(visible) * density, NSHeight(visible) * density));
    BOOL covered = detail && detail->scale == scale && NSContainsRect(detail->pixels, viewport);
    LMMailRaster *best = covered ? detail : overview;
    [best draw:dirty zoom:zoom left:left];
    if (covered || overview->scale == scale || pinchScale || renderFailed) {
        [self cancelRaster];
        return;
    }
    if (pending && !pending->delay) {
        if (pending->scale != scale || !NSContainsRect(pending->pixels, viewport)) [self cancelRaster];
        return;
    }
    CGFloat margin = MIN(.5, (rasterScale(viewport.size, 2, DetailPixels) - 1) / 2);
    margin = MAX(0, margin);
    NSRect area = NSInsetRect(viewport, -floor(margin * NSWidth(viewport)), -floor(margin * NSHeight(viewport)));
    NSRect bounds = NSMakeRect(0, 0, ceil(round(paper.width * zoom) * density), ceil(NSHeight([self bounds]) * density));
    [self requestRaster:NSIntersectionRect(area, bounds) scale:scale preview:NO];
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
    NSRect onPage = NSIntersectionRect(visible, NSMakeRect(left, 0, round(paper.width * zoom), NSHeight([self bounds])));
    if (!NSIsEmptyRect(onPage)) [self drawPage:onPage];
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

- (void)openLinkFrom:(NSPoint)start to:(NSPoint)end {
    for (NSUInteger i = 0; i < [links count]; i++) {
        NSRect rect = [self linkRect:i];
        if (NSPointInRect(start, rect) && NSPointInRect(end, rect)) {
            focusedLink = i;
            [controller openDocumentLink:[[links objectAtIndex:i] objectAtIndex:1]];
            return;
        }
    }
}

- (void)mouseUp:(NSEvent *)event {
    if (!tracking) return;
    tracking = NO;
    if (dragging) return;
    NSPoint start = NSMakePoint(left + anchor.x * zoom, anchor.y * zoom);
    [self openLinkFrom:start to:[self convertPoint:[event locationInWindow] fromView:nil]];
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
// Poppler supplies one rectangle per Unicode scalar. Keep the corresponding
// UTF-16 offsets for NSString selection, including the exclusive end.
- (BOOL)lumenTouchTextEnabled {
    if (!page) return NO;
    if (!touchLayoutRead) {
        touchLayoutRead = YES;
        guint count = 0;
        if (!poppler_page_get_text_layout(page, &touchRects, &count) || !count) return NO;
        const char *utf8 = [[self string] UTF8String];
        if (!utf8) return NO;
        touchOffsets = g_new(NSUInteger, (NSUInteger)count + 1);
        NSUInteger offset = 0, i = 0;
        for (; i < count && *utf8; i++, utf8 = g_utf8_next_char(utf8)) {
            touchOffsets[i] = offset;
            offset += g_utf8_get_char(utf8) > 0xffff ? 2 : 1;
        }
        if (i != count || *utf8) return NO;
        touchOffsets[count] = offset;
        touchCount = count;
    }
    return touchCount > 0;
}

- (NSRect)touchRect:(NSUInteger)i {
    PopplerRectangle r = touchRects[i];
    return NSMakeRect(left + r.x1 * zoom, r.y1 * zoom, (r.x2 - r.x1) * zoom, (r.y2 - r.y1) * zoom);
}

- (NSUInteger)touchGlyphAt:(NSPoint)p nearest:(BOOL)nearest {
    if (![self lumenTouchTextEnabled]) return NSNotFound;
    NSUInteger best = NSNotFound;
    CGFloat bestY = INFINITY, bestX = INFINITY;
    for (NSUInteger i = 0; i < touchCount; i++) {
        NSRect rect = [self touchRect:i];
        if (NSIsEmptyRect(rect)) continue;
        if (NSPointInRect(p, rect)) return i;
        if (!nearest) continue;
        CGFloat dy = MAX(0, MAX(NSMinY(rect) - p.y, p.y - NSMaxY(rect)));
        CGFloat dx = MAX(0, MAX(NSMinX(rect) - p.x, p.x - NSMaxX(rect)));
        if (dy < bestY || (dy == bestY && dx < bestX)) {
            best = i;
            bestY = dy;
            bestX = dx;
        }
    }
    return best;
}

- (BOOL)lumenTouchTextAt:(NSPoint)p {
    return [self touchGlyphAt:p nearest:NO] != NSNotFound;
}

- (NSRange)lumenTouchTextRange {
    return [selection length] ? touchRange : NSMakeRange(NSNotFound, 0);
}

- (NSUInteger)lumenTouchTextIndex:(NSPoint)p {
    NSUInteger i = [self touchGlyphAt:p nearest:YES];
    if (i == NSNotFound) return NSNotFound;
    NSUInteger index = touchOffsets[i];
    NSRange cluster = [[self string] rangeOfComposedCharacterSequenceAtIndex:index];
    return p.x < NSMidX([self touchRect:i]) ? cluster.location : NSMaxRange(cluster);
}

- (NSRect)lumenTouchTextCaret:(NSUInteger)index {
    if (![self lumenTouchTextEnabled] || index > touchOffsets[touchCount]) return NSZeroRect;
    // Prefer the start of the next glyph, except at a line break or the end.
    for (NSUInteger i = 0; i < touchCount; i++) {
        NSRect rect = [self touchRect:i];
        if (NSIsEmptyRect(rect) || index < touchOffsets[i] || index > touchOffsets[i + 1]) continue;
        if (index == touchOffsets[i + 1] && i + 1 < touchCount && !NSIsEmptyRect([self touchRect:i + 1]))
            continue;
        rect.origin.x = index == touchOffsets[i + 1] ? NSMaxX(rect) : NSMinX(rect);
        rect.size.width = 1;
        return rect;
    }
    return NSZeroRect;
}

- (void)lumenTouchTextSelect:(NSRange)range {
    [self resetSelection];
    [self setNeedsDisplay:YES];
    if (![self lumenTouchTextEnabled] || range.location >= touchOffsets[touchCount] || !range.length) return;
    NSString *string = [self string];
    range.length = MIN(range.length, [string length] - range.location);
    touchRange = [string rangeOfComposedCharacterSequencesForRange:range];
    selection = [[string substringWithRange:touchRange] retain];
    highlight = cairo_region_create();
    for (NSUInteger i = 0; i < touchCount && touchOffsets[i] < NSMaxRange(touchRange); i++) {
        if (touchOffsets[i] < touchRange.location) continue;
        PopplerRectangle r = touchRects[i];
        if (r.x2 <= r.x1 || r.y2 <= r.y1) continue;
        cairo_rectangle_int_t box = {floor(r.x1), floor(r.y1), ceil(r.x2) - floor(r.x1), ceil(r.y2) - floor(r.y1)};
        cairo_region_union_rectangle(highlight, &box);
    }
    focusedLink = NSNotFound;
    [[self window] makeFirstResponder:self];
}

- (void)lumenTouchTextTap:(NSPoint)p count:(NSInteger)count {
    if (!page) return;
    if (count == 1) {
        [[self window] makeFirstResponder:self];
        focusedLink = NSNotFound;
        [self resetSelection];
        [self setNeedsDisplay:YES];
        [self openLinkFrom:p to:p];
        return;
    }

    NSUInteger glyph = [self touchGlyphAt:p nearest:NO];
    if (glyph == NSNotFound) return;
    NSString *string = [self string];
    NSUInteger index = touchOffsets[glyph];
    NSRange range = [string paragraphRangeForRange:NSMakeRange(index, 0)];
    NSCharacterSet *breaks = [NSCharacterSet whitespaceAndNewlineCharacterSet];
    if (count == 2) {
        NSUInteger start = index, end = touchOffsets[glyph + 1];
        if (![breaks characterIsMember:[string characterAtIndex:index]]) {
            while (start > range.location && ![breaks characterIsMember:[string characterAtIndex:start - 1]]) start--;
            while (end < NSMaxRange(range) && ![breaks characterIsMember:[string characterAtIndex:end]]) end++;
        }
        range = NSMakeRange(start, end - start);
    }
    while (range.length && [[NSCharacterSet newlineCharacterSet]
                            characterIsMember:[string characterAtIndex:NSMaxRange(range) - 1]])
        range.length--;
    [self lumenTouchTextSelect:range];
}

- (NSString *)lumenTouchTextSample:(NSUInteger)index caret:(NSUInteger *)offset {
    if (offset) *offset = 0;
    if (![self lumenTouchTextEnabled] || index > touchOffsets[touchCount]) return @"";
    NSString *string = [self string];
    NSRange line = [string lineRangeForRange:NSMakeRange(MIN(index, [string length] - 1), 0)];
    NSUInteger start = MAX(line.location, index > 8 ? index - 8 : 0);
    NSUInteger end = MIN(NSMaxRange(line), index + 8);
    while (end > start && [[NSCharacterSet newlineCharacterSet] characterIsMember:[string characterAtIndex:end - 1]])
        end--;
    NSRange sample = [string rangeOfComposedCharacterSequencesForRange:NSMakeRange(start, end - start)];
    if (offset) *offset = MIN(index - sample.location, sample.length);
    return [string substringWithRange:sample];
}

- (void)lumenTouchTextScroll:(NSInteger)direction {
    [self moveByX:0 y:direction * LMScrollWheelStep];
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
    touchRange = NSMakeRange(0, [selection length]);
    [self setNeedsDisplay:YES];
}

- (void)moveByX:(CGFloat)x y:(CGFloat)y {
    NSScrollView *scroll = [self enclosingScrollView];
    NSClipView *clip = [scroll contentView];
    NSPoint point = [clip bounds].origin;
    point.x += x;
    point.y += y;
    [clip scrollToPoint:[clip constrainScrollPoint:point]];
    [scroll reflectScrolledClipView:clip];
}
- (void)pageDown:(id)sender { [self moveByX:0 y:NSHeight([self visibleRect]) * .9]; }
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
            case NSPageUpFunctionKey: [self moveByX:0 y:-NSHeight([self visibleRect]) * .9]; return;
            case NSHomeFunctionKey: [self moveByX:0 y:-NSHeight([self bounds])]; return;
            case NSEndFunctionKey: [self moveByX:0 y:NSHeight([self bounds])]; return;
            case NSLeftArrowFunctionKey: case NSRightArrowFunctionKey:
                [self moveByX:(c == NSLeftArrowFunctionKey ? -1 : 1) * LMScrollWheelStep y:0];
                return;
        }
    }
    [[self window] keyDown:event];
}
@end
