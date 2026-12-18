// SPDX-License-Identifier: LGPL-2.1-or-later
#pragma once
#import "LumenTableColumns.h"

@implementation LMTableColumns
- (id)initWithKeys:(NSArray *)all defaults:(NSArray *)initial saved:(NSDictionary *)saved
{
    if (!(self = [super init])) return nil;
    NSParameterAssert([all count] && [[NSSet setWithArray:all] count] == [all count]);
    keys = [all copy];
    visible = [[NSMutableArray alloc] initWithObjects:[keys firstObject],nil];
    widths = [NSMutableDictionary new];
    if (![saved isKindOfClass:[NSDictionary class]]) saved = nil;
    NSArray *order = [saved objectForKey:@"order"];
    if (![order isKindOfClass:[NSArray class]] || ![order containsObject:[keys firstObject]]) order = initial;
    for (id key in order)
        if ([keys containsObject:key] && ![visible containsObject:key]) [visible addObject:key];
    NSDictionary *sizes = [saved objectForKey:@"widths"];
    if ([sizes isKindOfClass:[NSDictionary class]]) for (NSString *key in keys) {
        id n = [sizes objectForKey:key];
        if ([n isKindOfClass:[NSNumber class]]) [self setWidth:[n doubleValue] forKey:key];
    }
    return self;
}
- (void)dealloc { [keys release]; [visible release]; [widths release]; [layoutWidths release]; [super dealloc]; }
- (NSArray *)visibleKeys { return [[visible copy] autorelease]; }
- (NSDictionary *)snapshot
{
    return [NSDictionary dictionaryWithObjectsAndKeys:[self visibleKeys],@"order",
        [NSDictionary dictionaryWithDictionary:widths],@"widths",nil];
}
- (void)toggle:(NSString *)key
{
    if (![keys containsObject:key] || [key isEqual:[keys firstObject]]) return;
    if ([visible containsObject:key]) [visible removeObject:key];
    else [visible addObject:key];
}
- (void)move:(NSString *)key by:(NSInteger)distance
{
    NSInteger i = [visible indexOfObject:key];
    if (i == NSNotFound || i <= 0 || distance < 1-i || distance >= (NSInteger)[visible count]-i) return;
    id held = [[visible objectAtIndex:i] retain];
    [visible removeObjectAtIndex:i];
    [visible insertObject:held atIndex:i+distance];
    [held release];
}
- (void)setWidth:(CGFloat)width forKey:(NSString *)key
{
    if (![keys containsObject:key] || !isfinite(width)) return;
    if (width <= 0) [widths removeObjectForKey:key];
    else [widths setObject:[NSNumber numberWithDouble:MIN(1024,MAX(2*LMSizeTarget,round(width)))] forKey:key];
}
- (CGFloat)widthForKey:(NSString *)key fallback:(CGFloat)width
{
    NSNumber *n = [widths objectForKey:key];
    return n ? [n doubleValue] : width;
}
- (void)layoutWidth:(CGFloat)width preferred:(NSDictionary *)preferred minimumPinned:(CGFloat)minimum
{
    viewport = MAX(0,width);
    NSDictionary *old = layoutWidths;
    layoutWidths = [preferred copy];
    [old release];
    CGFloat total = 0;
    for (NSUInteger i=1; i<[visible count]; i++) total += [self columnWidth:[visible objectAtIndex:i]];
    CGFloat desired = [self widthForKey:[keys firstObject] fallback:viewport-total];
    CGFloat maxPinned = total ? MAX(viewport/2,viewport-5*LMSizeTarget) : viewport;
    pinned = total ? MIN(maxPinned,MAX(minimum,desired)) : viewport;
    limit = MAX(0,total+pinned-viewport);
    [self scrollBy:0];
}
- (CGFloat)pinnedWidth { return pinned; }
- (CGFloat)offset { return offset; }
- (CGFloat)limit { return limit; }
- (void)scrollBy:(CGFloat)delta { offset = MIN(limit,MAX(0,offset+delta)); }
- (CGFloat)columnWidth:(NSString *)key
{
    return [key isEqual:[keys firstObject]] ? pinned :
        MAX(2*LMSizeTarget,[self widthForKey:key fallback:[[layoutWidths objectForKey:key] doubleValue]]);
}
- (CGFloat)originForKey:(NSString *)key
{
    if ([key isEqual:[keys firstObject]]) return 0;
    CGFloat x = pinned-offset;
    for (NSUInteger i=1; i<[visible count]; i++) {
        NSString *other = [visible objectAtIndex:i];
        if ([other isEqual:key]) break;
        x += [self columnWidth:other];
    }
    return x;
}
- (void)reveal:(NSString *)key
{
    if (![visible containsObject:key] || [key isEqual:[keys firstObject]]) return;
    CGFloat x = [self originForKey:key];
    if (x < pinned || [self columnWidth:key] >= viewport-pinned) [self scrollBy:x-pinned];
    else [self scrollBy:MAX(0,x+[self columnWidth:key]-viewport)];
}
@end
