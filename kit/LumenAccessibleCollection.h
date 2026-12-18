// SPDX-License-Identifier: LGPL-2.1-or-later
#pragma once
#import <AppKit/AppKit.h>

// Virtual rows precede real accessible subviews. Answer every query from
// the same published model snapshot on the main thread. IDs are private,
// immutable strings, unique across contexts and stable through reflow.
@protocol LMAccessibleCollection <NSObject>
- (NSString *)accessibilityLabel;
- (NSArray *)lumenAccessibilityItemIDs;
- (NSString *)lumenAccessibilityLabelAtIndex:(NSUInteger)index;
// Local coordinates. Return NSZeroRect when the item is offscreen.
- (NSRect)lumenAccessibilityFrameAtIndex:(NSUInteger)index;
- (NSIndexSet *)lumenAccessibilitySelection;
- (NSUInteger)lumenAccessibilityFocusIndex; // NSNotFound if absent
// Replace the selection, including clearing it. Reject stale indexes.
- (BOOL)lumenAccessibilitySetSelection:(NSIndexSet *)indexes;
// Reveal the item and acquire keyboard focus without changing selection.
- (BOOL)lumenAccessibilityFocusAtIndex:(NSUInteger)index;
// Activate only this item, subject to the same validation as Return.
- (BOOL)lumenAccessibilityActivateAtIndex:(NSUInteger)index;
@optional
- (BOOL)lumenAccessibilityIsGrid; // default NO
- (BOOL)lumenAccessibilityAllowsMultipleSelection; // default YES
@end

static NSString *const LMAccessibilityCollectionChangedNotification = @"LumenAccessibilityCollectionChanged";

// Call once after a coherent model, focus, selection or viewport change.
static inline void LMAccessibilityCollectionDidChange(NSView<LMAccessibleCollection> *view) {
    [[NSNotificationCenter defaultCenter]
        postNotificationName:LMAccessibilityCollectionChangedNotification object:view];
}
