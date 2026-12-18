// SPDX-License-Identifier: LGPL-2.1-or-later
#pragma once
#import "LumenKit.h"

// The first key is the pinned identity column. All geometry is relative to
// the table origin. The host owns persistence, labels and cell values.
@interface LMTableColumns : NSObject {
    NSArray *keys;
    NSMutableArray *visible;
    NSMutableDictionary *widths;
    NSDictionary *layoutWidths;
    CGFloat viewport, pinned, offset, limit;
}
- (id)initWithKeys:(NSArray *)all defaults:(NSArray *)initial saved:(NSDictionary *)saved;
- (NSDictionary *)snapshot;
- (NSArray *)visibleKeys;
- (void)toggle:(NSString *)key;
- (void)move:(NSString *)key by:(NSInteger)distance;
- (void)setWidth:(CGFloat)width forKey:(NSString *)key;
- (CGFloat)widthForKey:(NSString *)key fallback:(CGFloat)width;
- (void)layoutWidth:(CGFloat)width preferred:(NSDictionary *)preferred minimumPinned:(CGFloat)minimum;
- (CGFloat)pinnedWidth;
- (CGFloat)columnWidth:(NSString *)key;
- (CGFloat)offset;
- (CGFloat)limit;
- (void)scrollBy:(CGFloat)delta;
- (CGFloat)originForKey:(NSString *)key;
- (void)reveal:(NSString *)key;
@end
