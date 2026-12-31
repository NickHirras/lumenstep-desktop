// SPDX-License-Identifier: GPL-2.0-or-later
#import <AppKit/AppKit.h>

@class LMMailRaster;

@protocol LMMailReadingZoom <NSObject>
- (BOOL)canZoomMailReader;
- (void)readingZoomChanged:(CGFloat)scale persist:(BOOL)persist;
@end

// Static, single-page output from the Mail layout worker. This view never
// executes document actions or accesses the network.
@interface LMDocumentView : NSView {
    id controller;
    struct _PopplerDocument *document;
    struct _PopplerPage *page;
    struct _cairo_region *highlight;
    LMMailRaster *overview, *detail, *pending;
    BOOL renderFailed;
    NSArray *links;
    NSUInteger focusedLink;
    NSSize paper;
    CGFloat zoom, left, readingScale, pinchScale;
    NSPoint pinchPaper, pinchOffset;
    NSPoint anchor;
    BOOL tracking, dragging;
    NSString *text, *selection;
    NSData *pdfData;
    struct _PopplerRectangle *touchRects;
    NSUInteger *touchOffsets, touchCount;
    BOOL touchLayoutRead;
    NSRange touchRange;
}
- (void)setController:(id)c;
- (NSString *)string;
- (NSData *)loadedPDFData;
- (BOOL)loadPDF:(NSData *)data;
- (void)setReadingScale:(CGFloat)scale;
- (NSPoint)keyboardZoomPoint;
- (void)fitWidth:(CGFloat)width;
- (void)clearDocument;
- (void)discardRasters;
- (void)pageDown:(id)sender;
- (void)copy:(id)sender;
- (void)selectAll:(id)sender;
@end
