// SPDX-License-Identifier: GPL-2.0-or-later
#import "LNReferences.h"
#import "LNLibrary.h"
#import "LNGeometry.h"
#include <assert.h>

static NSDictionary *page(NSString *title, NSArray *objects) {
    NSMutableDictionary *note=[NSMutableDictionary dictionaryWithDictionary:LNBlank(title,[NSArray array])];
    [note setObject:objects forKey:@"objects"];
    return note;
}

int main(void) {
    NSAutoreleasePool *pool=[NSAutoreleasePool new];
    NSMutableDictionary *task=[NSMutableDictionary dictionaryWithObjectsAndKeys:
        @"key",@"id",@"check",@"type",@"Private task",@"text",nil];
    LNSetFrame(task,NSMakeRect(100,200,240,30));
    NSArray *keys=[NSArray arrayWithObject:LNKey(task)];
    NSDictionary *source=page(@"Private title",[NSArray arrayWithObject:task]);
    NSDictionary *board=page(@"Weekly plan",[NSArray array]);
    NSDictionary *card=LNReferenceCard(source,keys,board);
    assert(card && ![card objectForKey:@"text"] && ![card objectForKey:@"objects"]);
    assert(!LNReferenceCard(source,keys,source));
    assert(!LNReferenceCard(source,[keys arrayByAddingObject:@"unknown"],board));
    assert(!LNReferencePreview(card,board));
    NSDictionary *view=LNReferencePreview(card,source);
    assert(NSEqualRects([[view objectForKey:@"bounds"] rectValue],LNFrame(task)));
    NSMutableDictionary *changed=[NSMutableDictionary dictionaryWithDictionary:source];
    [changed setObject:@"Renamed" forKey:@"title"];
    NSMutableDictionary *checked=[NSMutableDictionary dictionaryWithDictionary:task];
    [checked setObject:[NSNumber numberWithBool:YES] forKey:@"checked"];
    [changed setObject:[NSArray arrayWithObject:checked] forKey:@"objects"];
    view=LNReferencePreview(card,changed);
    assert([[view objectForKey:@"title"] isEqual:@"Renamed"]);
    assert([[[[view objectForKey:@"objects"] firstObject] objectForKey:@"checked"] boolValue]);
    [changed setObject:[NSArray array] forKey:@"objects"];
    assert(![[LNReferencePreview(card,changed) objectForKey:@"objects"] count]);
    [changed setObject:[NSNumber numberWithBool:YES] forKey:@"trash"];
    assert(!LNReferencePreview(card,changed));
    NSDictionary *dashboard=page(@"Other",[NSArray arrayWithObject:card]);
    assert(!LNReferenceCard(dashboard,[NSArray arrayWithObject:LNKey(card)],source));
    NSDictionary *link=LNReferenceCard(source,[NSArray array],dashboard);
    assert(link && !NSIntersectsRect(LNFrame(link),LNFrame(card)));
    assert(![[LNReferencePreview(link,source) objectForKey:@"objects"] count]);
    NSDictionary *row=page(@"Third",[NSArray arrayWithObjects:card,link,nil]);
    NSDictionary *third=LNReferenceCard(source,keys,row);
    assert(NSMinY(LNFrame(third))>NSMaxY(LNFrame(card)));
    assert(NSMinY(LNFrame(third))>NSMaxY(LNFrame(link)));
    puts("Live excerpts follow identity, resist cycles and pack without overlaps.");
    [pool drain];
    return 0;
}
