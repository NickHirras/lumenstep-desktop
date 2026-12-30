// SPDX-License-Identifier: LGPL-2.1-or-later
#pragma once
#import "LumenAccessibleCollection.h"
#import "LumenSelection.h"
#import "LumenMotion.h"
#import "LumenTypeToFind.h"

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
    LMTypeToFind lmFind;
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
// The name that typing goes to a row by. nil for every row, as it is unless overridden, leaves letters to the
// window: to its commands, or to a search field that takes them.
- (NSString *)findTitleForRow:(NSUInteger)i;
// YES when the key was typing. keyDown: asks this. A list that keeps Space for a command asks it first.
- (BOOL)findByTyping:(NSEvent *)event;
// Goes to the row that was found: focuses and selects it, as an arrow key does. Override it where an arrow key only
// moves the focus.
- (void)goToFoundRow:(NSUInteger)i;
// Override these five hooks. NSNotFound requests deselection.
- (NSString *)accessibilityLabel;
- (NSString *)lumenAccessibilityLabelAtIndex:(NSUInteger)i;
- (NSRect)rectForRow:(NSUInteger)i;
- (BOOL)selectRow:(NSUInteger)i;
- (BOOL)activateRow:(NSUInteger)i;
@end
