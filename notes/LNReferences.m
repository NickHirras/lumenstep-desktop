// SPDX-License-Identifier: GPL-2.0-or-later
#import "LNReferences.h"
#import "LNLibrary.h"
#import "LNArtboard.h"

static NSRect extent(NSArray *objects) {
    NSRect frame=NSZeroRect;
    for (NSDictionary *item in objects) frame=NSUnionRect(frame,LNFrame(item));
    return frame;
}

NSDictionary *LNReferencePreview(NSDictionary *card, NSDictionary *source) {
    if (!source || [source objectForKey:@"trash"] || ![LNKey(source) isEqual:[card objectForKey:@"target"]]) return nil;
    NSArray *keys=[card objectForKey:@"ids"];
    if (![keys isKindOfClass:[NSArray class]]) return nil;
    NSSet *wanted=[NSSet setWithArray:keys];
    NSMutableArray *visible=[NSMutableArray array];
    for (NSDictionary *item in LNVisibleArtwork(source)) {
        if (![wanted count]) break;
        // Never expand another card. Cycles are safe, even in linked notes.
        if ([wanted containsObject:LNKey(item)] && ![LNKind(item) isEqual:@"reference"]) [visible addObject:item];
    }
    NSRect bounds=extent(visible);
    NSString *crop=[card objectForKey:@"crop"];
    if ([crop isKindOfClass:[NSString class]] && [visible count]) {
        NSRect region=NSRectFromString(crop);
        if (NSIsEmptyRect(region) || !isfinite(NSMidX(region)) || !isfinite(NSMidY(region))) return nil;
        bounds=region;
    }
    return [NSDictionary dictionaryWithObjectsAndKeys:[source objectForKey:@"title"],@"title",
        visible,@"objects",[NSValue valueWithRect:bounds],@"bounds",[source objectForKey:@"layers"],@"layers",nil];
}

NSDictionary *LNReferenceCard(NSDictionary *source, NSArray *ids, NSDictionary *destination) {
    if (!source || !destination || [destination objectForKey:@"trash"] ||
        [LNKey(source) isEqual:LNKey(destination)] || ![ids isKindOfClass:[NSArray class]]) return nil;
    NSMutableDictionary *card=[NSMutableDictionary dictionaryWithObjectsAndKeys:LNID(),@"id",
        @"reference",@"type",LNKey(source),@"target",[NSArray arrayWithArray:ids],@"ids",nil];
    NSDictionary *preview=LNReferencePreview(card,source);
    if (!preview || [[preview objectForKey:@"objects"] count]!=[ids count]) return nil;
    CGFloat width=LMLayoutNavigationMax, height=LMSizeTouchTarget+LMSpace6;
    if ([ids count]) {
        NSRect box=[[preview objectForKey:@"bounds"] rectValue];
        height+=MIN(width,MAX(2*LMSizeTouchTarget,ceil(NSHeight(box)*MIN(1,width/MAX(1,NSWidth(box))))));
    }
    // Pack cards on a loose two-column grid below existing artwork.
    CGFloat gap=LMSpace6;
    NSRect base=NSZeroRect;
    NSArray *items=[destination objectForKey:@"objects"];
    for (NSDictionary *item in items)
        if (![LNKind(item) isEqual:@"reference"]) base=NSUnionRect(base,LNFrame(item));
    CGFloat x=NSIsEmptyRect(base) ? gap : NSMinX(base), y=NSMaxY(base)+gap;
    NSRect frame=NSMakeRect(x,y,width,height);
    for (;;) {
        NSRect second=NSOffsetRect(frame,width+gap,0);
        CGFloat below=y;
        BOOL empty=YES, freeRight=YES;
        for (NSDictionary *item in items) {
            if (![LNKind(item) isEqual:@"reference"]) continue;
            NSRect other=NSInsetRect(LNFrame(item),-gap/2,-gap/2);
            BOOL a=NSIntersectsRect(other,frame), b=NSIntersectsRect(other,second);
            if (a) empty=NO;
            if (b) freeRight=NO;
            if (a || b) below=MAX(below,NSMaxY(other)+gap/2);
        }
        if (empty) break;
        if (freeRight) { frame=second; break; }
        if (!(below>y)) return nil;
        y=below; frame.origin.y=y;
    }
    LNSetFrame(card,frame);
    return card;
}
