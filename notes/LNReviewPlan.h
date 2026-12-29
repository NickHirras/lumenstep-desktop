// SPDX-License-Identifier: GPL-2.0-or-later
#pragma once
#import "LNGeometry.h"

// Changes describe full objects. Replacements retain their place in the
// paint order. Every preview starts again from the same untouched revision.
static inline NSArray *LNReviewMerge(NSArray *original, NSArray *changes) {
    NSMutableDictionary *byID=[NSMutableDictionary dictionary];
    for (NSDictionary *change in changes) [byID setObject:change forKey:LNKey(change)];
    NSMutableArray *all=[NSMutableArray arrayWithCapacity:[original count]+[changes count]];
    for (NSDictionary *o in original) {
        [all addObject:[byID objectForKey:LNKey(o)] ?: o];
        [byID removeObjectForKey:LNKey(o)];
    }
    for (NSDictionary *o in changes) if ([byID objectForKey:LNKey(o)]) [all addObject:o];
    return LNReconnectSnapshot(all,NO);
}

// Omitting a proposed node also omits wires which need that node.
// A wire to an existing node still works if its proposed edit was declined.
static inline NSArray *LNReviewSubset(NSArray *original, NSArray *changes, NSSet *indexes) {
    NSMutableSet *available=[NSMutableSet setWithArray:[original valueForKey:@"id"]];
    NSUInteger i=0;
    for (NSDictionary *o in changes)
        if ([indexes containsObject:[NSNumber numberWithUnsignedInteger:i++]]) [available addObject:LNKey(o)];
    NSMutableArray *result=[NSMutableArray array];
    i=0;
    for (NSDictionary *o in changes) {
        if (![indexes containsObject:[NSNumber numberWithUnsignedInteger:i++]]) continue;
        NSString *from=[o objectForKey:@"from"], *to=[o objectForKey:@"to"];
        if ((from && ![available containsObject:from]) || (to && ![available containsObject:to])) continue;
        [result addObject:o];
    }
    return result;
}

static inline NSArray *LNReviewPreview(NSArray *original, NSArray *changes) {
    NSArray *merged=LNReviewMerge(original,changes);
    NSSet *ids=[NSSet setWithArray:[changes valueForKey:@"id"]];
    NSMutableArray *preview=[NSMutableArray array];
    NSUInteger i=0;
    for (NSDictionary *o in merged) {
        if (i>=[original count] || [ids containsObject:LNKey(o)] || o!=[original objectAtIndex:i])
            [preview addObject:o];
        i++;
    }
    return preview;
}
