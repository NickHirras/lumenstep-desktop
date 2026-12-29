// SPDX-License-Identifier: GPL-2.0-or-later
#import "LNReferences.h"
#import "LNNotebook.h"
#import "LNPages.h"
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
    NSDictionary *sheet=[NSDictionary dictionaryWithObject:@"Original" forKey:@"text"];
    NSDictionary *input=[NSDictionary dictionaryWithObjectsAndKeys:@"Survey",@"title",@"text",@"kind",
        [NSDictionary dictionary],@"capture",[NSArray arrayWithObjects:sheet,sheet,nil],@"pages",nil];
    NSDictionary *book=LNDocumentNote(input);
    NSString *key=LNKey(book);
    NSArray *pages=[book objectForKey:@"objects"];
    assert([pages count]==2 && ![[book objectForKey:@"shared"] boolValue]);
    assert(NSEqualRects(LNFrame([pages lastObject]),LNPageContentRect(2)));
    NSArray *books=[NSArray arrayWithObject:book];
    assert(LNEdit(books,key,[NSArray array])==books);
    books=LNEdit(books,key,[NSArray arrayWithObject:task]);
    NSArray *stack=[LNFind(books,key) objectForKey:@"objects"];
    assert([stack count]==3 && [[stack lastObject] isEqual:task]);
    assert([[stack firstObject] isEqual:[pages firstObject]]);
    books=LNToggleBookmark(LNToggleBookmark(books,key,3),key,1);
    assert(LNNextBookmark(LNFind(books,key),1)==3 && LNNextBookmark(LNFind(books,key),3)==1);
    books=LNToggleBookmark(books,key,1);
    assert(LNNextBookmark(LNFind(books,key),3)==3);
    NSRect crop=NSMakeRect(50,60,100,200);
    NSDictionary *region=LNRegionCard(book,crop,board);
    assert([[region objectForKey:@"ids"] count]==1);
    assert(NSEqualRects([[LNReferencePreview(region,book) objectForKey:@"bounds"] rectValue],crop));
    assert(!LNRegionCard(book,NSMakeRect(-100,-100,10,10),board));
    puts("Document underlays, page bookmarks and attributed region crops passed.");
    [pool drain];
    return 0;
}
