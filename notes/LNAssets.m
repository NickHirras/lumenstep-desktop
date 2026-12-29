// SPDX-License-Identifier: GPL-2.0-or-later
#import "LNAssets.h"
#import "LNLibrary.h"
#import "LNArrange.h"
#import "LNLayerModel.h"
#import "LNPages.h"

static NSString *trim(NSString *name) {
    return [name stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
}

BOOL LNAssetNameValid(NSString *name) {
    return [name isKindOfClass:[NSString class]] && [trim(name) length] && [name length]<=LNAssetNameLimit &&
        [name rangeOfCharacterFromSet:[NSCharacterSet controlCharacterSet]].location==NSNotFound;
}

static BOOL isAsset(NSDictionary *note, NSString *kind) {
    return ![note objectForKey:@"trash"] && [[note objectForKey:@"asset"] isEqual:kind];
}

NSArray *LNAssetsOfKind(NSArray *library, NSString *kind) {
    NSMutableArray *assets=[NSMutableArray array];
    for (NSDictionary *note in library) if (isAsset(note,kind)) [assets addObject:note];
    return assets;
}

// A crossing stroke belongs to one page, by its center. Never cut samples
// apart or collect work from other pages, locked originals or live cards.
static NSArray *artwork(NSDictionary *note, NSArray *selection, NSUInteger page) {
    NSSet *keys=selection ? [NSSet setWithArray:selection] : nil;
    NSMutableArray *items=[NSMutableArray array];
    for (NSDictionary *item in LNVisibleArtwork(note)) {
        if (keys && ![keys containsObject:LNKey(item)]) continue;
        if (page && !NSPointInRect(LNCenter(LNFrame(item)),LNPageRect(page))) continue;
        if (LNArtworkLocked(note,item)) continue;
        NSString *type=LNKind(item);
        if (LNShape(item) || LNConnector(item) || [type isEqual:@"ink"] ||
            [type isEqual:@"image"] || [type isEqual:@"text"] || [type isEqual:@"check"])
            [items addObject:item];
    }
    return items;
}

static NSRect envelope(NSArray *items) {
    NSRect box=NSZeroRect;
    for (NSDictionary *item in items) box=NSUnionRect(box,LNFrame(item));
    return box;
}

// Copy only what the canvas draws. No capture, path, grant, hidden source
// ink, recognition, recording or reference metadata crosses this boundary.
// Repeat the projection on use because a saved asset is itself editable.
static NSArray *copies(NSArray *items, NSPoint shift, NSString *layer) {
    NSMutableDictionary *ids=[NSMutableDictionary dictionary], *groups=[NSMutableDictionary dictionary];
    for (NSDictionary *item in items) [ids setObject:LNID() forKey:LNKey(item)];
    NSArray *fields=[@"type x y w h color width" componentsSeparatedByString:@" "];
    NSArray *ink=[@"points brush marker smoothing nibAngle" componentsSeparatedByString:@" "];
    NSArray *image=[@"png pixelWidth pixelHeight" componentsSeparatedByString:@" "];
    NSArray *labels=[@"text checked route track" componentsSeparatedByString:@" "];
    NSArray *links=[@"from to anchor" componentsSeparatedByString:@" "];
    NSMutableArray *result=[NSMutableArray arrayWithCapacity:[items count]];
    for (NSDictionary *item in items) {
        NSMutableDictionary *copy=[NSMutableDictionary dictionaryWithObject:[ids objectForKey:LNKey(item)] forKey:@"id"];
        if (layer && ![layer isEqual:@"base"]) [copy setObject:layer forKey:@"layer"];
        NSArray *extra=[LNKind(item) isEqual:@"ink"] ? ink : [LNKind(item) isEqual:@"image"] ? image : labels;
        for (NSString *key in fields) if ([item objectForKey:key]) [copy setObject:[item objectForKey:key] forKey:key];
        for (NSString *key in extra) if ([item objectForKey:key]) [copy setObject:[item objectForKey:key] forKey:key];
        for (NSString *key in links) {
            NSString *old=[item objectForKey:key];
            if (old && [ids objectForKey:old]) [copy setObject:[ids objectForKey:old] forKey:key];
        }
        if (LNOuterGroup(item)) [copy setObject:LNRemappedGroups(item,groups) forKey:@"groups"];
        [result addObject:LNTransformItem(copy,NSZeroPoint,shift,NSMakeSize(1,1))];
    }
    return result;
}

NSDictionary *LNSymbolNote(NSDictionary *source, NSArray *selection, NSString *name) {
    if (![selection count] || !LNAssetNameValid(name)) return nil;
    NSArray *items=artwork(source,selection,0);
    if (![items count]) return nil;
    NSRect box=envelope(items);
    NSPoint shift=NSMakePoint(LNPageMargin-NSMinX(box),LNPageMargin-NSMinY(box));
    NSMutableDictionary *note=[NSMutableDictionary dictionaryWithDictionary:
        LNBlank(trim(name),[NSArray arrayWithObject:@"Symbols"])];
    [note setObject:@"symbol" forKey:@"asset"];
    [note setObject:copies(items,shift,nil) forKey:@"objects"];
    return note;
}

static NSDictionary *notebook(NSDictionary *source, NSUInteger page, NSString *name, BOOL save) {
    NSString *paper=[source objectForKey:@"paper"];
    if (!page || !LNNotebook(paper) || !LNAssetNameValid(name)) return nil;
    NSArray *items=artwork(source,nil,page);
    if (![items count]) return nil;
    NSMutableDictionary *note=[NSMutableDictionary dictionaryWithDictionary:
        LNBlank(trim(name),[NSArray arrayWithObject:save ? @"Templates" : @"Inbox"])];
    if (save) [note setObject:@"template" forKey:@"asset"];
    [note setObject:[paper isEqual:@"notebook:document"] ? @"notebook:plain" : paper forKey:@"paper"];
    [note setObject:[NSNumber numberWithInt:1] forKey:@"pages"];
    [note setObject:copies(items,NSMakePoint(0,-NSMinY(LNPageRect(page))),nil) forKey:@"objects"];
    return note;
}

NSDictionary *LNTemplateNote(NSDictionary *source, NSUInteger page, NSString *name) {
    return notebook(source,page,name,YES);
}

NSDictionary *LNNotebookFromTemplate(NSDictionary *stationery, NSString *name) {
    return isAsset(stationery,@"template") ? notebook(stationery,1,name,NO) : nil;
}

NSArray *LNSymbolPlacement(NSDictionary *symbol, NSDictionary *destination, NSRect viewport, NSUInteger page) {
    if (!isAsset(symbol,@"symbol") || !destination || NSIsEmptyRect(viewport)) return nil;
    NSString *layer=LNActiveLayer(destination);
    if (!LNWritableLayer(LNLayerForID(destination,layer))) return nil;
    NSArray *items=artwork(symbol,nil,0);
    if (![items count]) return nil;
    NSRect box=envelope(items);
    NSPoint center=LNCenter(viewport);
    if (page) {
        NSRect sheet=LNPageRect(page);
        if (!NSIntersectsRect(viewport,sheet)) return nil;
        center=LNCenter(NSIntersectionRect(viewport,sheet));
        CGFloat dx=MIN(NSWidth(box),NSWidth(sheet))/2, dy=MIN(NSHeight(box),NSHeight(sheet))/2;
        center.x=MIN(NSMaxX(sheet)-dx,MAX(NSMinX(sheet)+dx,center.x));
        center.y=MIN(NSMaxY(sheet)-dy,MAX(NSMinY(sheet)+dy,center.y));
    }
    return copies(items,LNOffset(center,-NSMidX(box),-NSMidY(box)),layer);
}
