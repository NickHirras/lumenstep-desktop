// SPDX-License-Identifier: GPL-2.0-or-later
#pragma once
#import "LNLibrary.h"
#import "LNArtboard.h"

// Layer identity and ordering belong to the artwork shared by a family of
// linked notes. Each view can choose its own drawing layer.
static inline NSArray *LNLayerList(NSDictionary *note) {
    NSArray *layers=[note objectForKey:@"layers"];
    if ([layers count]) return layers;
    return [NSArray arrayWithObject:[NSDictionary dictionaryWithObjectsAndKeys:
        @"base",@"id",@"Drawing",@"title",nil]];
}
static inline NSString *LNActiveLayer(NSDictionary *note) {
    return [note objectForKey:@"activeLayer"] ?: @"base";
}
static inline NSArray *LNApplyLayers(NSArray *library, NSDictionary *note, NSArray *layers, NSString *active) {
    NSString *root=[note objectForKey:@"source"] ?: LNKey(note);
    NSArray *next=library;
    for (NSDictionary *entry in library) {
        if (![([entry objectForKey:@"source"] ?: LNKey(entry)) isEqual:root]) continue;
        NSString *key=LNKey(entry);
        if (![LNLayerList(entry) isEqual:layers]) next=LNChange(next,key,@"layers",layers);
        NSString *picked=[key isEqual:LNKey(note)] ? active : LNActiveLayer(entry);
        if (!LNWritableLayer(LNFind(layers,picked)) || !LNFind(layers,picked)) {
            for (NSDictionary *layer in [layers reverseObjectEnumerator])
                if (LNWritableLayer(layer)) { picked=LNKey(layer); break; }
        }
        if (![picked isEqual:LNActiveLayer(entry)]) next=LNChange(next,key,@"activeLayer",picked);
    }
    return next;
}
static inline NSArray *LNMoveArtwork(NSArray *library, NSDictionary *note, NSArray *keys, NSString *layer) {
    NSSet *selected=[NSSet setWithArray:keys];
    NSMutableArray *updated=[NSMutableArray array];
    NSDictionary *destination=LNFind(LNLayerList(note),layer);
    if (!destination || !LNWritableLayer(destination)) return library;
    for (NSDictionary *o in [note objectForKey:@"objects"]) {
        if ([selected containsObject:LNKey(o)]) {
            if (LNArtworkLocked(note,o)) return library;
            NSMutableDictionary *copy=[[o mutableCopy] autorelease];
            [copy setObject:layer forKey:@"layer"];
            o=copy;
        }
        [updated addObject:o];
    }
    return LNEdit(library,LNKey(note),updated);
}
