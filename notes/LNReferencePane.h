// SPDX-License-Identifier: GPL-2.0-or-later
#pragma once
#import "../kit/LumenLayout.h"

@class LNCanvas, LNReferenceCanvas, LMBarButton, LMPaneDivider;

// The host retains the pane until close. The existing workspace stays in
// its host, with its own canvas, responder chain and editing state.
@interface LNReferencePane : NSView {
    id owner;
    NSView *workspace, *nextKey;
    LNCanvas *writer;
    LNReferenceCanvas *reference;
    LMBarButton *toggle, *dismiss, *place, *crop, *previous, *next, *fit;
    LMPaneDivider *divider;
    NSString *title;
    NSRect heading, indicator, originalFrame, originalBounds;
    NSUInteger originalMask;
    BOOL wasPosting, wasHidden, compact, folded, hasImages, resizing;
    LMPanePreferences widths, dragStart;
    CGFloat scale, startWidth, maxWidth;
}
+ (instancetype)showIn:(NSView *)host workspace:(NSView *)workspace source:(NSDictionary *)note owner:(id)owner;
- (void)refreshSource:(NSDictionary *)note;
- (void)toggleDrawer;
- (void)close;
@end
