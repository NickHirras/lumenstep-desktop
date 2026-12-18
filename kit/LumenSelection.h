// SPDX-License-Identifier: LGPL-2.1-or-later
#pragma once
#import "LumenKit.h"

// One model per collection view. Publish immutable, ordered, unique keys.
// Only visible items belong to this snapshot, including offscreen rows.
@interface LMSelection : NSObject <NSCopying> {
    NSArray *keys;
    NSMutableSet *selected;
    NSString *focus, *anchor;
}
- (NSArray *)keys;
- (NSSet *)selectedKeys;
- (NSString *)focusedKey;
- (NSString *)anchorKey;
- (NSUInteger)focusIndex;
- (NSIndexSet *)indexes;
- (void)publish:(NSArray *)orderedKeys;
- (BOOL)setIndexes:(NSIndexSet *)indexes;
- (BOOL)focusIndex:(NSUInteger)index;
- (BOOL)contextIndex:(NSUInteger)index;
- (BOOL)selectIndex:(NSUInteger)index extend:(BOOL)extend toggle:(BOOL)toggle;
@end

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
void LMCollectionDrawSelection(NSRect rect, BOOL selected, BOOL focused, LMPalette palette);
