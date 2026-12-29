// SPDX-License-Identifier: GPL-2.0-or-later
#pragma once
#import <AppKit/AppKit.h>

@class LNCanvas, LMFloatingBar, LMBarButton;

// Temporarily replace the editing host with a read-only, independently
// fitted snapshot. The host keeps its own layout, viewport and selection.
@interface LNPresentation : NSView {
    NSView *editorHost;
    NSResponder *returnFocus;
    LNCanvas *canvas;
    LMFloatingBar *controls;
    LMBarButton *back, *forward, *exitButton;
    NSArray *sections, *book;
    NSString *paper;
    NSUInteger current, total;
    NSRect counter;
}
+ (void)presentNote:(NSDictionary *)note inView:(NSView *)host page:(NSUInteger)page;
+ (LNPresentation *)activeInView:(NSView *)host;
- (NSUInteger)currentSlide;
- (NSUInteger)slideCount;
- (void)close;
@end
