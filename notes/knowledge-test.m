// SPDX-License-Identifier: GPL-2.0-or-later
#import "LNKnowledge.h"
#import "LNLibrary.h"
#include <assert.h>

static NSDictionary *text(NSString *key, NSString *value) {
    return [NSDictionary dictionaryWithObjectsAndKeys:key,@"id",@"text",@"type",value,@"text",nil];
}
static NSDictionary *card(NSString *key, NSString *target, NSArray *ids) {
    return [NSDictionary dictionaryWithObjectsAndKeys:key,@"id",@"reference",@"type",target,@"target",ids,@"ids",nil];
}
static NSMutableDictionary *page(NSString *key, NSString *title, NSArray *objects) {
    NSMutableDictionary *note = [NSMutableDictionary dictionaryWithDictionary:LNBlank(title,[NSArray array])];
    [note setObject:key forKey:@"id"];
    if (objects) [note setObject:objects forKey:@"objects"];
    return note;
}
static NSArray *rows(NSArray *library, NSString *key, NSString *direction) {
    return [LNConnections(library,key) objectForKey:direction];
}
static NSArray *change(NSArray *before, NSString *key, NSString *name, id value) {
    return LNBindLinks(LNChange(before,key,name,value),before);
}
static NSArray *edit(NSArray *before, NSString *key, NSString *value) {
    return LNBindLinks(LNEdit(before,key,[NSArray arrayWithObject:text(@"line",value)]),before);
}
static NSDictionary *agentRead(NSArray *library, NSString *key) {
    NSDictionary *request = [NSDictionary dictionaryWithObjectsAndKeys:@"read",@"action",key,@"id",
        [NSNumber numberWithBool:YES],@"agent",nil];
    return [LNRead(library,request) objectForKey:@"note"];
}

static void wiki(void) {
    NSString *sample = @"[[  ]] [[  Café ]] [[CAFÉ]] [[unfinished [[Two]] [[A\nB]] [[Three]] [[";
    NSArray *ranges = LNWikiRanges(sample), *labels = LNWikiLabels(sample);
    assert([ranges count]==4 && [[sample substringWithRange:[[ranges firstObject] rangeValue]] isEqual:@"[[  Café ]]"]);
    assert([[sample substringWithRange:[[ranges lastObject] rangeValue]] isEqual:@"[[Three]]"]);
    assert([labels count]==3 && [[labels componentsJoinedByString:@"|"] isEqual:@"Café|Two|Three"]);
    assert(![LNWikiLabels(nil) count]);
    NSDictionary *a = page(@"a",@"Brief",[NSArray arrayWithObject:text(@"line",@"See [[Cafe\u0301]] and [[Plan]].")]);
    NSDictionary *b = page(@"b",@"Café",nil);
    NSDictionary *c = page(@"c",@"Plan",nil), *d = page(@"d",@"PLAN",nil);
    NSArray *library = LNBindLinks([NSArray arrayWithObjects:a,b,c,d,nil],nil);
    NSDictionary *bound = LNFind(library,@"a");
    assert([[bound objectForKey:@"revision"] isEqual:[a objectForKey:@"revision"]]);
    assert([[bound objectForKey:@"objects"] isEqual:[a objectForKey:@"objects"]]);
    assert([LNWikiTarget(bound,@"line",@" [[ CAFÉ ]] ") isEqual:@"b"]);
    assert(!LNWikiTarget(bound,@"line",@"Plan"));
    assert([rows(library,@"a",@"unresolved") isEqual:[NSArray arrayWithObject:@"Plan"]]);
    assert([rows(library,@"a",@"outgoing") count]==1);
    assert([[[rows(library,@"b",@"incoming") firstObject] objectForKey:@"ids"] isEqual:[NSArray arrayWithObject:@"line"]]);

    library = change(library,@"d",@"title",@"Archive");
    library = change(library,@"b",@"title",@"Renamed");
    library = change(library,@"d",@"title",@"Café");
    assert([LNWikiTarget(LNFind(library,@"a"),@"line",@"Plan") isEqual:@"c"]);
    assert(![rows(library,@"a",@"unresolved") count]);
    assert([rows(library,@"a",@"outgoing") count]==2);
    assert(![rows(library,@"d",@"incoming") count]);
    library = edit(library,@"a",@"Revised [[Café]]");
    assert([LNWikiTarget(LNFind(library,@"a"),@"line",@"Café") isEqual:@"b"]);
    assert(![rows(library,@"c",@"incoming") count]);

    // A saved binding survives relaunch and Trash, even if another page
    // claims the old title. Restore makes the same link available again.
    NSData *data = [NSJSONSerialization dataWithJSONObject:library options:0 error:NULL];
    library = LNBindLinks([NSJSONSerialization JSONObjectWithData:data options:0 error:NULL],nil);
    NSArray *trashed = change(library,@"b",@"trash",@"today");
    assert(![rows(trashed,@"a",@"outgoing") count] && ![rows(trashed,@"b",@"incoming") count]);
    assert([rows(trashed,@"a",@"unresolved") isEqual:[NSArray arrayWithObject:@"Café"]]);
    assert([LNWikiTarget(LNFind(trashed,@"a"),@"line",@"Café") isEqual:@"b"]);
    library = LNBindLinks(LNReissue(library,trashed),trashed);
    assert([[[rows(library,@"a",@"outgoing") firstObject] objectForKey:@"title"] isEqual:@"Renamed"]);
    library = change(library,@"a",@"shared",[NSNumber numberWithBool:YES]);
    NSDictionary *result = agentRead(library,@"a");
    assert(result && ![result objectForKey:@"wikiLinks"]);
    assert([[result objectForKey:@"objects"] isEqual:[LNFind(library,@"a") objectForKey:@"objects"]]);
    NSDictionary *stroke = [NSDictionary dictionaryWithObjectsAndKeys:@"ink",@"type",@"stroke",@"id",nil];
    NSArray *draw = LNEdit(library,@"a",[[result objectForKey:@"objects"] arrayByAddingObject:stroke]);
    assert(LNBindLinks(draw,library)==draw);
    library = LNBindLinks(LNKeep(draw,@"a",[NSArray arrayWithObject:@"line"]),draw);
    NSDictionary *child = [library firstObject];
    assert([LNWikiTarget(child,@"line",@"Café") isEqual:@"b"]);
    assert([rows(library,@"b",@"incoming") count]==2);
    assert([[[rows(library,@"a",@"incoming") firstObject] objectForKey:@"id"] isEqual:[child objectForKey:@"id"]]);
    NSDictionary *source = LNFind(rows(library,[child objectForKey:@"id"],@"outgoing"),@"a");
    assert([[source objectForKey:@"ids"] isEqual:[NSArray arrayWithObject:@"line"]]);
    library = edit(library,[child objectForKey:@"id"],@"Remove the link");
    assert(![LNFind(library,@"a") objectForKey:@"wikiLinks"] && ![rows(library,@"b",@"incoming") count]);
    library = edit(library,@"a",@"[[Café]]");
    assert([LNWikiTarget(LNFind(library,@"a"),@"line",@"Café") isEqual:@"d"]);
    library = edit(library,@"a",@"[[New Page]]");
    assert(!LNWikiTarget(LNFind(library,@"a"),@"line",@"New Page"));
    NSArray *added = [library arrayByAddingObject:page(@"new",@"New Page",nil)];
    library = LNBindLinks(added,library);
    assert([LNWikiTarget(LNFind(library,@"a"),@"line",@"New Page") isEqual:@"new"]);
    assert([rows(library,@"new",@"incoming") count]==2);
    assert([LNFind(library,@"a") objectForKey:@"revision"]==[LNFind(added,@"a") objectForKey:@"revision"]);
}

static void references(void) {
    NSArray *ids = [NSArray arrayWithObjects:@"two",@"deleted",@"one",nil];
    NSDictionary *a = page(@"a",@"Draft",[NSArray arrayWithObjects:card(@"first",@"b",ids),
        card(@"second",@"c",[NSArray array]),text(@"third",@"[[Review]] [[Review]]"),nil]);
    NSDictionary *b = page(@"b",@"Review",[NSArray arrayWithObjects:text(@"one",@"Yes"),text(@"two",@"No"),nil]);
    NSDictionary *c = page(@"c",@"Checklist",nil);
    NSArray *library = LNBindLinks([NSArray arrayWithObjects:a,b,c,nil],nil);
    NSArray *out = rows(library,@"a",@"outgoing"), *in = rows(library,@"b",@"incoming");
    assert([out count]==2 && [in count]==1);
    assert([[LNFind(out,@"c") objectForKey:@"kind"] isEqual:@"reference"]);
    assert([[LNFind(out,@"b") objectForKey:@"kind"] isEqual:@"excerpt"]);
    assert([[[LNFind(out,@"b") objectForKey:@"ids"] componentsJoinedByString:@","] isEqual:@"one,two"]);
    assert([[[LNFind(in,@"a") objectForKey:@"ids"] componentsJoinedByString:@","] isEqual:@"first,third"]);
    library = change(library,@"a",@"shared",[NSNumber numberWithBool:YES]);
    NSArray *objects = [agentRead(library,@"a") objectForKey:@"objects"];
    assert([objects count]==3 && !agentRead(library,@"b"));
    for (NSDictionary *item in objects) assert(![item objectForKey:@"target"] && ![item objectForKey:@"ids"]);
    library = change(library,@"a",@"trash",@"yesterday");
    assert(![rows(library,@"b",@"incoming") count] && ![rows(library,@"c",@"incoming") count]);
}

static void related(void) {
    NSDictionary *a = page(@"a",@"River route",[NSArray arrayWithObject:text(@"line",@"#Outdoors [[Camp]] salmon")]);
    NSMutableDictionary *b = page(@"b",@"Equipment",nil);
    [b setObject:[NSArray arrayWithObject:@"outdoors"] forKey:@"tags"];
    NSDictionary *c = page(@"c",@"Fish",[NSArray arrayWithObject:text(@"catch",@"Salmon")]);
    NSDictionary *d = page(@"d",@"Camp",[NSArray arrayWithObject:text(@"gear",@"#outdoors")]);
    NSDictionary *e = page(@"e",@"Unrelated",nil);
    NSArray *library = LNBindLinks([NSArray arrayWithObjects:a,b,c,d,e,nil],nil);
    NSArray *suggestions = rows(library,@"a",@"related");
    assert([suggestions count]==2 && [[[suggestions firstObject] objectForKey:@"id"] isEqual:@"b"]);
    assert([[[suggestions firstObject] objectForKey:@"reason"] containsString:@"#outdoors"]);
    assert([[[suggestions lastObject] objectForKey:@"reason"] containsString:@"salmon"]);
    assert(![rows(change(library,@"b",@"trash",@"today"),@"b",@"related") count]);
    NSArray *ink = [NSArray arrayWithObject:[NSDictionary dictionaryWithObject:@"salmon" forKey:@"text"]];
    library = change(library,@"e",@"handwriting",ink);
    assert(LNFind(rows(library,@"a",@"related"),@"e"));
}

int main(void) {
    NSAutoreleasePool *pool = [NSAutoreleasePool new];
    wiki(); references(); related();
    puts("Notes wiki links, backlinks, live excerpts and local suggestions passed");
    [pool drain];
    return 0;
}
