// SPDX-License-Identifier: GPL-2.0-or-later
#import "LNConversion.h"
#import "LNLibrary.h"
#import "LNPages.h"
#import "LNArrange.h"
#include <assert.h>

static NSMutableDictionary *sketch(void) {
    NSString *json = @"[{\"id\":\"left\",\"type\":\"ink\",\"x\":0,\"y\":0,\"w\":100,\"h\":60,"
        "\"points\":[[0,0,0.4],[100,0],[100,60],[0,60],[0,0]]},"
        "{\"id\":\"wire\",\"type\":\"ink\",\"x\":104,\"y\":19,\"w\":100,\"h\":22,"
        "\"points\":[[104,30],[204,30],[183,41],[204,30],[185,19]]},"
        "{\"id\":\"right\",\"type\":\"ink\",\"x\":210,\"y\":0,\"w\":100,\"h\":60,"
        "\"points\":[[210,30],[260,0],[310,30],[260,60],[210,30]]},"
        "{\"id\":\"highlighter\",\"type\":\"ink\",\"marker\":true},"
        "{\"id\":\"other\",\"type\":\"text\",\"x\":0,\"y\":90,\"w\":400,\"h\":80,\"text\":\"Unselected\"}]";
    NSMutableDictionary *note = [NSMutableDictionary dictionaryWithDictionary:LNBlank(@"Test",[NSArray array])];
    [note setObject:[NSJSONSerialization JSONObjectWithData:[json dataUsingEncoding:NSUTF8StringEncoding]
        options:0 error:NULL] forKey:@"objects"];
    NSDictionary *entry = [NSDictionary dictionaryWithObjectsAndKeys:@"Private correction",@"text",
        [NSArray arrayWithObject:@"left"],@"ids",nil];
    [note setObject:[NSArray arrayWithObject:entry] forKey:@"handwriting"];
    return note;
}

static NSArray *convert(NSDictionary *note, NSString *kind, NSString *text) {
    NSString *error = nil;
    NSArray *ids = [NSArray arrayWithObjects:@"right",@"left",@"wire",nil];
    NSArray *out = LNConvertInk(note,ids,kind,text,&error);
    assert(!error && [out count] && [LNConversionHint(kind) length]);
    assert([NSJSONSerialization isValidJSONObject:out]);
    assert([[NSSet setWithArray:[out valueForKey:@"id"]] count]==[out count]);
    for (NSDictionary *o in out) {
        assert(![ids containsObject:LNKey(o)] && ![o objectForKey:@"points"] && ![o objectForKey:@"sourceInk"]);
        for (NSDictionary *old in [note objectForKey:@"objects"]) assert(!NSIntersectsRect(LNFrame(old),LNFrame(o)));
    }
    assert(![[out description] containsString:@"Private correction"] && ![[out description] containsString:@"Unselected"]);
    return out;
}

static void writing(void) {
    NSDictionary *note = sketch();
    NSArray *objects = [note objectForKey:@"objects"];
    NSArray *text = convert(note,@"text",@"Edited\nwords");
    assert([text count]==1 && [[[text firstObject] objectForKey:@"text"] isEqual:@"Edited\nwords"]);
    NSArray *math = convert(note,@"math",@"x^12 + a_1 * pi <= sqrt(9) +/- y^-3\nspin != z^1.5");
    assert([[[math firstObject] objectForKey:@"text"] isEqual:@"x¹² + a₁ × π ≤ √(9) ± y⁻³\nspin ≠ z^1.5"]);
    NSArray *checks = convert(note,@"checklist",@"- [x] Reserve\r\n[ ] Pack\n\n• Call\n☑ Walk");
    assert([checks count]==4);
    for (NSUInteger i=0; i<[checks count]; ++i) {
        NSDictionary *item = [checks objectAtIndex:i];
        assert([LNKind(item) isEqual:@"check"] && [[item objectForKey:@"checked"] boolValue]==(i==0 || i==3));
        if (i) assert(NSMaxY(LNFrame([checks objectAtIndex:i-1]))<NSMinY(LNFrame(item)));
    }
    assert([[[checks firstObject] objectForKey:@"text"] isEqual:@"Reserve"]);
    NSArray *before = [NSArray arrayWithObject:note];
    NSArray *after = LNEdit(before,LNKey(note),[objects arrayByAddingObjectsFromArray:checks]);
    assert([[[after firstObject] objectForKey:@"objects"] count]==[objects count]+4);
    assert([[[after firstObject] objectForKey:@"handwriting"] isEqual:[note objectForKey:@"handwriting"]]);
    assert([[[LNReissue(before,after) firstObject] objectForKey:@"objects"] isEqual:objects]);
    assert([[note objectForKey:@"objects"] isEqual:[sketch() objectForKey:@"objects"]]);
}

static void grid(void) {
    NSMutableDictionary *note = sketch();
    NSArray *cells = convert(note,@"table",@"| Name | Count |\n| Apples | 3 |\n| Pears |  |");
    assert([cells count]==6 && ![[cells lastObject] objectForKey:@"text"]);
    for (NSUInteger i=0; i<6; ++i) {
        NSDictionary *cell = [cells objectAtIndex:i];
        assert([LNKind(cell) isEqual:@"rect"] && LNStart(cell).x==LNStart([cells objectAtIndex:i%2]).x);
        if (i>=2) assert(LNEnd([cells objectAtIndex:i-2]).y==LNStart(cell).y);
        if (i%2) assert(LNEnd([cells objectAtIndex:i-1]).x==LNStart(cell).x);
    }
    [note setObject:@"notebook:plain" forKey:@"paper"];
    for (NSDictionary *item in convert(note,@"table",@"A,B,C,D\n1,2,3,4"))
        assert(NSContainsRect(LNPageContentRect(LNPageAtY(LNStart(item).y)),LNFrame(item)));
    assert([convert(note,@"table",@"A\tB\n1\t2") count]==4);
    NSArray *spaced=convert(note,@"table",@"  Owner    Status\n  Sam Lee       Ready");
    assert([spaced count]==4 && [[spaced valueForKey:@"text"] containsObject:@"Sam Lee"]);
    NSArray *blank = convert(note,@"table",@"A\tB\n1\t");
    assert([blank count]==4 && ![[blank lastObject] objectForKey:@"text"]);
}

static void diagrams(void) {
    NSDictionary *note = sketch();
    NSArray *objects = convert(note,@"diagram",@"Left\nRight");
    NSDictionary *left = [objects firstObject], *right = [objects objectAtIndex:1], *wire = [objects lastObject];
    assert([objects count]==3 && [LNKind(left) isEqual:@"rect"] && [LNKind(right) isEqual:@"diamond"]);
    assert([[left objectForKey:@"text"] isEqual:@"Left"] && [LNKind(wire) isEqual:@"arrow"]);
    assert([[wire objectForKey:@"from"] isEqual:LNKey(left)] && [[wire objectForKey:@"to"] isEqual:LNKey(right)]);
    assert(fabs(LNEnd(wire).x-LNStart(right).x)<.001);
    NSMutableArray *moved = [NSMutableArray arrayWithArray:objects];
    [moved replaceObjectAtIndex:1 withObject:LNTransformItem(right,NSZeroPoint,NSMakePoint(50,0),NSMakeSize(1,1))];
    assert(fabs(LNEnd([LNReconnect(moved) lastObject]).x-LNEnd(wire).x-50)<.001);
    NSArray *plain = convert(note,@"diagram",@"");
    assert([plain count]==3 && ![[plain firstObject] objectForKey:@"text"]);
    NSArray *longLabels = convert(note,@"diagram",@"Start planning\nReady to send?");
    assert(NSWidth(LNFrame([longLabels firstObject]))>NSWidth(LNFrame([plain firstObject])));
    assert([LNReconnect(longLabels) isEqual:longLabels]);
    NSArray *branch = convert(note,@"diagram",@"Write -> Ready? → Send\nReady? -> Write");
    assert([branch count]==6 && [LNReconnect(branch) isEqual:branch]);
    assert([LNKind([branch objectAtIndex:1]) isEqual:@"diamond"]);
}

static void rejected(void) {
    NSDictionary *note = sketch();
    NSArray *ids = [NSArray arrayWithObject:@"left"];
    NSString *error = nil;
    assert(!LNConvertInk(note,ids,@"table",@"A|B\n1",&error) && [error length]);
    assert(!LNConvertInk(note,ids,@"checklist",@"[x]",&error) && [error length]);
    assert(!LNConvertInk(note,ids,@"diagram",@"A → ",&error) && [error length]);
    assert(!LNConvertInk(note,ids,@"diagram",@"A → A",&error) && [error length]);
    assert(!LNConvertInk(note,ids,@"diagram",@"A\nB",&error) && [error length]);
    assert(!LNConvertInk(note,ids,@"text",@"  \n ",&error) && [error length]);
    assert(!LNConvertInk(note,ids,@"unknown",@"text",NULL));
    assert(!LNConvertInk(note,nil,@"text",@"New",&error) && [error length]);
    NSString *large = [@"x" stringByPaddingToLength:4097 withString:@"x" startingAtIndex:0];
    assert(!LNConvertInk(note,ids,@"math",large,&error) && [error length]);
    assert(!LNConvertInk(note,ids,@"table",[@"A|" stringByAppendingString:[large substringToIndex:81]],&error));
    for (NSString *key in [NSArray arrayWithObjects:@"stale",@"highlighter",@"other",nil])
        assert(!LNConvertInk(note,[ids arrayByAddingObject:key],@"text",@"New",&error) && [error length]);
}

int main(void) {
    NSAutoreleasePool *pool = [NSAutoreleasePool new];
    writing();
    grid();
    diagrams();
    rejected();
    [pool drain];
    puts("Notes ink conversion tests passed");
    return 0;
}
