// SPDX-License-Identifier: GPL-2.0-or-later
#pragma once
#import "LNGeometry.h"

// Old notes have a single implicit layer. Imported source pages stay under
// every layer and keep their own visibility and read-only semantics.
static inline NSString *LNLayerID(NSDictionary *item) {
    return [item objectForKey:@"layer"] ?: @"base";
}

static inline NSDictionary *LNLayerForID(NSDictionary *note, NSString *key) {
    for (NSDictionary *layer in [note objectForKey:@"layers"])
        if ([LNKey(layer) isEqual:key]) return layer;
    return nil;
}

static inline CGFloat LNLayerOpacity(NSDictionary *layer) {
    if ([[layer objectForKey:@"hidden"] boolValue]) return 0;
    NSNumber *value = [layer objectForKey:@"opacity"];
    return value ? MIN(1,MAX(0,[value doubleValue])) : 1;
}

static inline BOOL LNWritableLayer(NSDictionary *layer) {
    return ![[layer objectForKey:@"locked"] boolValue] && LNLayerOpacity(layer)>0;
}

static inline CGFloat LNArtworkOpacity(NSDictionary *note, NSDictionary *item) {
    if ([[item objectForKey:@"locked"] boolValue]) return 1;
    return LNLayerOpacity(LNLayerForID(note,LNLayerID(item)));
}

static inline BOOL LNArtworkLocked(NSDictionary *note, NSDictionary *item) {
    if ([[item objectForKey:@"locked"] boolValue]) return YES;
    return !LNWritableLayer(LNLayerForID(note,LNLayerID(item)));
}

// Preserve z order inside each layer. Keep items visible when a partial
// excerpt lacks layer metadata. Insert a live preview at its final depth.
static inline NSArray *LNArtworkStack(NSDictionary *note, NSUInteger *insertion) {
    NSArray *all = [note objectForKey:@"objects"], *layers = [note objectForKey:@"layers"];
    if (insertion) *insertion = [all count];
    if (![layers count]) return all ?: [NSArray array];
    NSMutableDictionary *buckets = [NSMutableDictionary dictionary];
    for (NSDictionary *layer in layers)
        [buckets setObject:[NSMutableArray array] forKey:LNKey(layer)];
    NSMutableArray *result = [NSMutableArray arrayWithCapacity:[all count]];
    for (NSDictionary *item in all) {
        NSMutableArray *bucket = [[item objectForKey:@"locked"] boolValue] ? nil :
            [buckets objectForKey:LNLayerID(item)];
        [(bucket ?: result) addObject:item];
    }
    for (NSDictionary *layer in layers) {
        if (LNLayerOpacity(layer)>0) [result addObjectsFromArray:[buckets objectForKey:LNKey(layer)]];
        if (insertion && [LNKey(layer) isEqual:[note objectForKey:@"activeLayer"]]) *insertion = [result count];
    }
    return result;
}

static inline NSArray *LNVisibleArtwork(NSDictionary *note) {
    return LNArtworkStack(note,NULL);
}

enum { LNGroupLimit = 64 };

static inline NSString *LNOuterGroup(NSDictionary *item) {
    return [[item objectForKey:@"groups"] firstObject];
}

// Share one mapping across all parts of a paste, symbol or template.
static inline NSArray *LNRemappedGroups(NSDictionary *item, NSMutableDictionary *remap) {
    NSMutableArray *path = [NSMutableArray array];
    for (NSString *key in [item objectForKey:@"groups"]) {
        if (![remap objectForKey:key]) [remap setObject:[[NSUUID UUID] UUIDString] forKey:key];
        [path addObject:[remap objectForKey:key]];
    }
    return path;
}
