// SPDX-License-Identifier: LGPL-2.1-or-later
#pragma once
#import "LumenAccessibleCollection.h"
#import "LumenSelection.h"
#import "LumenMotion.h"

// A single-selection, drawn list. Publish the model before notifying clients.
// Section headings are not rows. The owner decides what activation opens.
@interface LMRowList : NSView <LMAccessibleCollection> {
    LMSelection *rowSelection;
    LMSpring markY;
    NSTimeInterval markRequested;
    CGFloat markX, markWidth;
    BOOL markReady;
    BOOL lmTracksHover;
    NSUInteger lmHoverRow;
    LMSpring lmHoverWash;
    NSTimeInterval lmHoverRequested;
    NSTrackingRectTag lmHoverTracking;
}
// A selected key that is no longer among the rows selects nothing, and the
// arrow keys go on from its neighbor. After the person's own delete pass the
// neighbor, from LMCollectionNeighborKey.
- (void)publishRows:(NSArray *)keys selected:(NSString *)key;
- (void)setTracksHoveredRow:(BOOL)flag;
- (BOOL)tracksHoveredRow;
- (void)drawSelectionForRow:(NSUInteger)i inRect:(NSRect)rect;
// Asks for the next frame of the hover or of the selection's mark, which redraws
// the list. A list that is a scene passes the scene to LMRequestFrame instead.
- (void)requestFrame:(NSTimeInterval *)requested;
// The row the keyboard is on, or NSNotFound.
- (NSUInteger)focusedRow;
// Override these five hooks. NSNotFound requests deselection.
- (NSString *)accessibilityLabel;
- (NSString *)lumenAccessibilityLabelAtIndex:(NSUInteger)i;
- (NSRect)rectForRow:(NSUInteger)i;
- (BOOL)selectRow:(NSUInteger)i;
- (BOOL)activateRow:(NSUInteger)i;
@end
