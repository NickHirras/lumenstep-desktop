// SPDX-License-Identifier: GPL-2.0-or-later
#import <AppKit/AppKit.h>

// Static, single-page output from the Mail layout worker. This view never
// executes document actions or accesses the network.
@interface LMDocumentView : NSView {
    id controller;
    struct _PopplerDocument *document;
    struct _PopplerPage *page;
    struct _cairo_region *highlight;
    NSCache *tiles;
    NSArray *links;
    NSUInteger focusedLink;
    NSSize paper;
    CGFloat zoom, left;
    NSPoint anchor;
    BOOL tracking, dragging;
    NSString *text, *selection;
    NSData *pdfData;
}
- (void)setController:(id)c;
- (NSString *)string;
- (NSData *)loadedPDFData;
- (BOOL)loadPDF:(NSData *)data;
- (void)fitWidth:(CGFloat)width;
- (void)clearDocument;
- (void)pageDown:(id)sender;
- (void)copy:(id)sender;
- (void)selectAll:(id)sender;
@end
