// SPDX-License-Identifier: LGPL-2.1-or-later
#pragma once
#import "LumenKit.h"

// One model per collection view. Publish immutable, ordered, unique keys.
// Include all filtered results, even when scrolled out of the viewport.
@interface LMSelection : NSObject <NSCopying> {
    NSArray *keys;
    NSMutableSet *selected;
    NSSet *selectionSnapshot;
    NSIndexSet *indexSnapshot;
    NSString *focus, *anchor;
    NSSet *leaving;
}
- (NSArray *)keys;
- (NSSet *)selectedKeys;
- (NSString *)focusedKey;
- (NSString *)anchorKey;
- (NSUInteger)focusIndex;
- (NSIndexSet *)indexes;
// An item that goes away by itself leaves nothing selected in its place, so a
// command never lands on one nobody chose. Focus moves to its neighbor, and
// the arrow keys go on from there.
- (void)publish:(NSArray *)orderedKeys;
// The person asked for these to be deleted or moved away. Say so when the work
// starts: once they are gone, the neighbor is selected, for the next Delete.
// Choosing anything else meanwhile takes this back.
- (void)expectRemoval:(NSArray *)gone;
// For selection-only requests from assistive clients. Preserve focus and anchor.
- (BOOL)replaceSelection:(NSIndexSet *)indexes;
// For restoring a whole view. Focus and anchor follow the first selected item.
- (BOOL)setIndexes:(NSIndexSet *)indexes;
- (BOOL)focusIndex:(NSUInteger)index;
- (BOOL)contextIndex:(NSUInteger)index;
- (BOOL)selectIndex:(NSUInteger)index extend:(BOOL)extend toggle:(BOOL)toggle;
@end

// After removal, follow the next surviving sibling, then the previous one.
// Resolve in the old order so a concurrent sort cannot redirect focus.
static inline NSString *LMCollectionNeighborKey(NSArray *prior, NSUInteger removed, NSSet *survivors)
{
    if (removed >= [prior count]) return nil;
    for (NSUInteger i = removed + 1; i < [prior count]; i++)
        if ([survivors containsObject:[prior objectAtIndex:i]]) return [prior objectAtIndex:i];
    for (NSUInteger i = removed; i > 0; i--)
        if ([survivors containsObject:[prior objectAtIndex:i-1]]) return [prior objectAtIndex:i-1];
    return nil;
}

// Uniform list or grid, flipped coordinates. origin already includes scroll.
// stride includes the gaps. NSNotFound represents background.
typedef struct {
    NSPoint origin;
    NSSize stride, cell;
    NSUInteger columns, count;
} LMCollectionLayout;

NSRect LMCollectionRect(LMCollectionLayout layout, NSUInteger index);
NSUInteger LMCollectionIndexAtPoint(LMCollectionLayout layout, NSPoint point);
NSUInteger LMCollectionMove(LMCollectionLayout layout, NSUInteger index, unichar key);
// Handle only spatial navigation keys. Leave activation and selection policy
// to the caller. With no current focus, enter at the first cell (last for End).
static inline BOOL LMCollectionNavigate(LMCollectionLayout layout, NSUInteger current,
                                        unichar key, NSUInteger *destination)
{
    if (!destination || !layout.count || !layout.columns ||
        (current != NSNotFound && current >= layout.count)) return NO;
    if (key != NSHomeFunctionKey && key != NSEndFunctionKey &&
        (key < NSUpArrowFunctionKey || key > NSRightArrowFunctionKey)) return NO;
    *destination = LMCollectionMove(layout, current, key);
    return YES;
}

void LMCollectionDrawSelection(NSRect rect, BOOL selected, BOOL focused, LMPalette palette);
