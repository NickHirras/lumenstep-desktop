// SPDX-License-Identifier: GPL-2.0-or-later
#pragma once
#import <Foundation/Foundation.h>
#include <math.h>

static inline NSString *LNKey(NSDictionary *o) { return [o objectForKey:@"id"]; }
static inline NSString *LNKind(NSDictionary *o) { return [o objectForKey:@"type"]; }
static inline CGFloat LNValue(NSDictionary *o, NSString *key) {
    NSNumber *value = [o objectForKey:key];
    return value ? [value doubleValue] : 0;
}
static inline NSPoint LNOffset(NSPoint p, CGFloat x, CGFloat y) { return NSMakePoint(p.x+x, p.y+y); }
static inline NSPoint LNCenter(NSRect rect) { return NSMakePoint(NSMidX(rect), NSMidY(rect)); }
static inline NSRect LNBox(NSPoint a, NSPoint b) {
    return NSMakeRect(MIN(a.x,b.x), MIN(a.y,b.y), MAX(.1, fabs(a.x-b.x)), MAX(.1, fabs(a.y-b.y)));
}
static inline NSPoint LNStart(NSDictionary *o) { return NSMakePoint(LNValue(o,@"x"), LNValue(o,@"y")); }
static inline NSPoint LNEnd(NSDictionary *o) { return LNOffset(LNStart(o), LNValue(o,@"w"), LNValue(o,@"h")); }
static inline NSRect LNFrame(NSDictionary *o) { return LNBox(LNStart(o), LNEnd(o)); }
static inline void LNSetFrame(NSMutableDictionary *o, NSRect r) {
    [o setObject:[NSNumber numberWithDouble:r.origin.x] forKey:@"x"];
    [o setObject:[NSNumber numberWithDouble:r.origin.y] forKey:@"y"];
    [o setObject:[NSNumber numberWithDouble:r.size.width] forKey:@"w"];
    [o setObject:[NSNumber numberWithDouble:r.size.height] forKey:@"h"];
}
static inline BOOL LNShape(NSDictionary *o) {
    return [LNKind(o) isEqual:@"rect"] || [LNKind(o) isEqual:@"ellipse"];
}

// Intersect the ray from the shape center with its actual boundary.
static inline NSPoint LNAnchor(NSDictionary *shape, NSPoint other) {
    NSRect rect = LNFrame(shape);
    NSPoint center = LNCenter(rect);
    CGFloat x = other.x-center.x, y = other.y-center.y;
    CGFloat dx = 2*x/NSWidth(rect), dy = 2*y/NSHeight(rect);
    CGFloat d = [LNKind(shape) isEqual:@"ellipse"] ? hypot(dx,dy) : MAX(fabs(dx),fabs(dy));
    return d > 1 ? LNOffset(center, x/d, y/d) : center;
}

static inline NSDictionary *LNAttach(NSDictionary *arrow, NSDictionary *from, NSDictionary *to) {
    NSPoint a = from ? LNCenter(LNFrame(from)) : LNStart(arrow);
    NSPoint b = to ? LNCenter(LNFrame(to)) : LNEnd(arrow);
    NSPoint first = from ? LNAnchor(from,b) : a, last = to ? LNAnchor(to,a) : b;
    NSMutableDictionary *o = [NSMutableDictionary dictionaryWithDictionary:arrow];
    if (from) [o setObject:LNKey(from) forKey:@"from"]; else [o removeObjectForKey:@"from"];
    if (to) [o setObject:LNKey(to) forKey:@"to"]; else [o removeObjectForKey:@"to"];
    LNSetFrame(o, NSMakeRect(first.x, first.y, last.x-first.x, last.y-first.y));
    return o;
}

// Reconnect the full note after applying any linked edits. A referenced
// shape missing from that complete snapshot has been removed. Keep the last
// known location of its endpoint, and release the binding. Previews of
// incomplete selections have no authority to break a binding.
static inline NSArray *LNReconnectSnapshot(NSArray *list, BOOL complete) {
    BOOL linked = NO;
    for (NSDictionary *o in list) {
        if ([o objectForKey:@"from"] || [o objectForKey:@"to"]) { linked = YES; break; }
    }
    if (!linked) return list;
    NSMutableDictionary *shapes = [NSMutableDictionary dictionary];
    for (NSDictionary *o in list) if (LNShape(o)) [shapes setObject:o forKey:LNKey(o)];
    NSMutableArray *result = [NSMutableArray arrayWithCapacity:[list count]];
    for (NSDictionary *o in list) {
        NSString *from = [o objectForKey:@"from"], *to = [o objectForKey:@"to"];
        if ([LNKind(o) isEqual:@"arrow"] && (from || to)) {
            NSDictionary *a = from ? [shapes objectForKey:from] : nil;
            NSDictionary *b = to ? [shapes objectForKey:to] : nil;
            if (complete || ((!from || a) && (!to || b))) {
                NSDictionary *next = LNAttach(o,a,b);
                if (![next isEqual:o]) o = next;
            }
        }
        [result addObject:o];
    }
    return result;
}

static inline NSArray *LNReconnect(NSArray *objects) {
    return LNReconnectSnapshot(objects,YES);
}
