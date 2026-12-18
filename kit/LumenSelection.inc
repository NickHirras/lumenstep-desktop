// SPDX-License-Identifier: LGPL-2.1-or-later
#import "LumenSelection.h"

@implementation LMSelection
- (id)init
{
    if ((self = [super init])) selected = [NSMutableSet new];
    return self;
}
- (void)dealloc
{
    [keys release]; [selected release]; [focus release]; [anchor release];
    [super dealloc];
}
- (id)copyWithZone:(NSZone *)zone
{
    LMSelection *snapshot = [[LMSelection allocWithZone:zone] init];
    snapshot->keys = [keys copy];
    [snapshot->selected setSet:selected];
    snapshot->focus = [focus copy];
    snapshot->anchor = [anchor copy];
    return snapshot;
}
- (NSArray *)keys { return keys; }
- (NSSet *)selectedKeys { return selected; }
- (NSString *)focusedKey { return focus; }
- (NSString *)anchorKey { return anchor; }
- (NSUInteger)focusIndex { return focus ? [keys indexOfObject:focus] : NSNotFound; }
- (NSIndexSet *)indexes
{
    NSMutableIndexSet *result = [NSMutableIndexSet indexSet];
    NSUInteger i = 0;
    for (NSString *key in keys) {
        if ([selected containsObject:key]) [result addIndex:i];
        i++;
    }
    return result;
}
- (void)publish:(NSArray *)orderedKeys
{
    NSSet *present = [NSSet setWithArray:orderedKeys];
    BOOL lostSelection = [selected count] > 0;
    [selected intersectSet:present];
    if (focus && ![present containsObject:focus]) {
        // Find a surviving neighbor in the previous order. Never silently
        // select a new arrival occupying the old row.
        NSUInteger old = [self focusIndex];
        NSString *neighbor = nil;
        for (NSUInteger i = old; i < [keys count]; i++)
            if ([present containsObject:[keys objectAtIndex:i]]) { neighbor = [keys objectAtIndex:i]; break; }
        for (NSUInteger i = old; !neighbor && i > 0; i--)
            if ([present containsObject:[keys objectAtIndex:i-1]]) neighbor = [keys objectAtIndex:i-1];
        [focus release]; focus = [neighbor copy];
        if (focus && lostSelection && ![selected count]) [selected addObject:focus];
    }
    if (anchor && ![present containsObject:anchor]) {
        [anchor release]; anchor = [focus copy];
    }
    NSArray *next = [orderedKeys copy];
    [keys release]; keys = next;
}
- (BOOL)focusIndex:(NSUInteger)index
{
    if (index >= [keys count]) return NO;
    [focus release]; focus = [[keys objectAtIndex:index] copy];
    return YES;
}
- (BOOL)setIndexes:(NSIndexSet *)indexes
{
    if ([indexes count] && [indexes lastIndex] >= [keys count]) return NO;
    [selected removeAllObjects];
    for (NSUInteger i = [indexes firstIndex]; i != NSNotFound; i = [indexes indexGreaterThanIndex:i])
        [selected addObject:[keys objectAtIndex:i]];
    if ([indexes count]) [self focusIndex:[indexes firstIndex]];
    else { [focus release]; focus = nil; }
    [anchor release]; anchor = [focus copy];
    return YES;
}
- (BOOL)selectIndex:(NSUInteger)index extend:(BOOL)extend toggle:(BOOL)toggle
{
    if (index >= [keys count]) return NO;
    if (extend && !anchor) anchor = [focus copy];
    [self focusIndex:index];
    if (!extend || !anchor) { [anchor release]; anchor = [focus copy]; }
    if (extend) {
        NSUInteger start = [keys indexOfObject:anchor];
        [selected removeAllObjects];
        for (NSUInteger i = MIN(start,index); i <= MAX(start,index); i++)
            [selected addObject:[keys objectAtIndex:i]];
    } else if (toggle && [selected containsObject:focus]) {
        [selected removeObject:focus];
    } else {
        if (!toggle) [selected removeAllObjects];
        [selected addObject:focus];
    }
    return YES;
}
- (BOOL)contextIndex:(NSUInteger)index
{
    if (index == NSNotFound) return [self setIndexes:[NSIndexSet indexSet]];
    if (index >= [keys count]) return NO;
    if ([selected containsObject:[keys objectAtIndex:index]]) return [self focusIndex:index];
    return [self selectIndex:index extend:NO toggle:NO];
}
@end

NSRect LMCollectionRect(LMCollectionLayout l, NSUInteger index)
{
    if (!l.columns || index >= l.count) return NSZeroRect;
    return NSMakeRect(l.origin.x + index % l.columns * l.stride.width,
                      l.origin.y + index / l.columns * l.stride.height,
                      l.cell.width, l.cell.height);
}

NSUInteger LMCollectionIndexAtPoint(LMCollectionLayout l, NSPoint point)
{
    if (point.x < l.origin.x || point.y < l.origin.y || !l.columns ||
        l.stride.width <= 0 || l.stride.height <= 0) return NSNotFound;
    NSUInteger col = floor((point.x - l.origin.x) / l.stride.width);
    NSUInteger row = floor((point.y - l.origin.y) / l.stride.height);
    NSUInteger i = row * l.columns + col;
    return col < l.columns && NSPointInRect(point, LMCollectionRect(l,i)) ? i : NSNotFound;
}

NSUInteger LMCollectionMove(LMCollectionLayout l, NSUInteger index, unichar key)
{
    if (!l.count || !l.columns) return NSNotFound;
    if (key == NSEndFunctionKey) return l.count - 1;
    if (key == NSHomeFunctionKey || index >= l.count) return 0;
    switch (key) {
        case NSLeftArrowFunctionKey: return index % l.columns ? index - 1 : index;
        case NSRightArrowFunctionKey: return (index + 1) % l.columns && index + 1 < l.count ? index + 1 : index;
        case NSUpArrowFunctionKey: return index >= l.columns ? index - l.columns : index;
        case NSDownArrowFunctionKey:
            if ((index / l.columns + 1) * l.columns < l.count) return MIN(index + l.columns, l.count - 1);
    }
    return index;
}

void LMCollectionDrawSelection(NSRect rect, BOOL selected, BOOL focused, LMPalette p)
{
    if (!selected && !focused) return;
    NSBezierPath *shape = [NSBezierPath bezierPathWithRoundedRect:NSInsetRect(rect,1,1)
        xRadius:LMRadiusSelection yRadius:LMRadiusSelection];
    if (selected) { [LMRawColor(p.accentSoft) setFill]; [shape fill]; }
    if (focused) {
        [LMRawColor(p.accentFocus) setStroke];
        [shape setLineWidth:LMStrokeFocus]; [shape stroke];
    }
}
