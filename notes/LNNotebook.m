// SPDX-License-Identifier: GPL-2.0-or-later
#import "LNNotebook.h"
#import "LNPages.h"
#import "LNLibrary.h"
#import "LNReferences.h"
#import "../kit/LumenFormats.h"

NSDictionary *LNDocumentNote(NSDictionary *imported) {
    NSArray *pages=[imported objectForKey:@"pages"];
    if (![pages count]) return nil;
    NSMutableDictionary *note=[NSMutableDictionary dictionaryWithDictionary:
        LNBlank([imported objectForKey:@"title"],[NSArray arrayWithObject:@"Inbox"])];
    [note setObject:@"notebook:document" forKey:@"paper"];
    [note setObject:[imported objectForKey:@"kind"] forKey:@"document"];
    [note setObject:[imported objectForKey:@"capture"] forKey:@"capture"];
    [note setObject:[NSNumber numberWithUnsignedInteger:[pages count]] forKey:@"pages"];
    NSMutableArray *objects=[NSMutableArray array];
    for (NSDictionary *page in pages) {
        NSUInteger number=[objects count]+1;
        NSString *png=[page objectForKey:@"png"];
        NSMutableDictionary *item=[NSMutableDictionary dictionaryWithObjectsAndKeys:
            LNID(),@"id",[NSNumber numberWithBool:YES],@"locked",
            [NSNumber numberWithUnsignedInteger:number],@"page",png ? @"image" : @"text",@"type",nil];
        NSRect frame=LNPageContentRect(number);
        if (png) {
            CGFloat w=LNValue(page,@"w"), h=LNValue(page,@"h");
            if (!(w>0 && h>0)) return nil;
            CGFloat scale=MIN(NSWidth(frame)/w,NSHeight(frame)/h);
            frame=NSMakeRect(NSMidX(frame)-w*scale/2,NSMidY(frame)-h*scale/2,w*scale,h*scale);
            [item setObject:png forKey:@"png"];
            if ([page objectForKey:@"pixelWidth"] && [page objectForKey:@"pixelHeight"]) {
                [item setObject:[page objectForKey:@"pixelWidth"] forKey:@"pixelWidth"];
                [item setObject:[page objectForKey:@"pixelHeight"] forKey:@"pixelHeight"];
            }
        } else [item setObject:[page objectForKey:@"text"] ?: @"" forKey:@"text"];
        LNSetFrame(item,frame);
        [objects addObject:item];
    }
    [note setObject:objects forKey:@"objects"];
    return note;
}

NSArray *LNToggleBookmark(NSArray *library, NSString *key, NSUInteger page) {
    NSDictionary *note=LNFind(library,key);
    if (!page || !LNNotebook([note objectForKey:@"paper"])) return library;
    NSMutableArray *marks=[NSMutableArray arrayWithArray:[note objectForKey:@"bookmarks"] ?: [NSArray array]];
    NSNumber *number=[NSNumber numberWithUnsignedInteger:page];
    if ([marks containsObject:number]) [marks removeObject:number];
    else {
        [marks addObject:number];
        [marks sortUsingSelector:@selector(compare:)];
        // A bookmarked page survives erasing its last mark.
        if ([[note objectForKey:@"pages"] unsignedIntegerValue]<page)
            library=LNChange(library,key,@"pages",number);
    }
    return LNChange(library,key,@"bookmarks",marks);
}
NSUInteger LNNextBookmark(NSDictionary *note, NSUInteger page) {
    NSArray *marks=[note objectForKey:@"bookmarks"];
    for (NSNumber *mark in marks) if ([mark unsignedIntegerValue]>page) return [mark unsignedIntegerValue];
    return [[marks firstObject] unsignedIntegerValue];
}

NSDictionary *LNRegionCard(NSDictionary *source, NSRect crop, NSDictionary *destination) {
    if (NSIsEmptyRect(crop)) return nil;
    NSMutableArray *keys=[NSMutableArray array];
    for (NSDictionary *o in [source objectForKey:@"objects"])
        if (![LNKind(o) isEqual:@"reference"] && NSIntersectsRect(crop,LNFrame(o))) [keys addObject:LNKey(o)];
    if (![keys count]) return nil;
    NSMutableDictionary *card=[[LNReferenceCard(source,keys,destination) mutableCopy] autorelease];
    if (!card) return nil;
    [card setObject:NSStringFromRect(crop) forKey:@"crop"];
    NSRect frame=LNFrame(card);
    frame.size.height=LMSizeTouchTarget+LMSpace6+
        MIN(NSWidth(frame),MAX(2*LMSizeTouchTarget,NSHeight(crop)*MIN(1,NSWidth(frame)/NSWidth(crop))));
    LNSetFrame(card,frame);
    return card;
}

// A label records a measurement at the time of the command. Only measure a
// straight segment contained by one picture, never infer a real-world scale.
NSArray *LNMeasureLine(NSArray *library, NSString *key, NSArray *ids) {
    NSArray *objects=[LNFind(library,key) objectForKey:@"objects"];
    if ([ids count]!=1) return library;
    NSDictionary *line=LNFind(objects,[ids firstObject]);
    if (![LNKind(line) isEqual:@"line"] || [[line objectForKey:@"text"] length]) return library;
    NSPoint a=LNStart(line), b=LNEnd(line);
    for (NSDictionary *photo in objects) {
        NSRect frame=LNFrame(photo);
        CGFloat width=LNValue(photo,@"pixelWidth"), height=LNValue(photo,@"pixelHeight");
        if (!(width>0 && height>0) || NSIsEmptyRect(frame) ||
            !NSPointInRect(a,frame) || !NSPointInRect(b,frame)) continue;
        CGFloat px=hypot((b.x-a.x)*width/NSWidth(frame),(b.y-a.y)*height/NSHeight(frame));
        if (!isfinite(px) || px<.5) return library;
        NSMutableDictionary *label=[[line mutableCopy] autorelease];
        [label setObject:[LMFormatInteger(lround(px)) stringByAppendingString:@" px"] forKey:@"text"];
        NSMutableArray *next=[[objects mutableCopy] autorelease];
        [next replaceObjectAtIndex:[objects indexOfObjectIdenticalTo:line] withObject:label];
        return LNEdit(library,key,next);
    }
    return library;
}
