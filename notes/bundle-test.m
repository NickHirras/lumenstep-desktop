// SPDX-License-Identifier: GPL-2.0-or-later
#import "LNBundle.h"
#import "LNLibrary.h"
#import "LNKnowledge.h"
#import "LNGeometry.h"
#import "LNExport.h"
#define CHECK(test) do { if (!(test)) { fprintf(stderr,"bundle-test:%d %s\n",__LINE__,#test); exit(1); } } while (0)

static NSMutableDictionary *item(NSString *kind, NSString *key) {
    NSMutableDictionary *o=[NSMutableDictionary dictionaryWithObjectsAndKeys:key,@"id",kind,@"type",nil];
    LNSetFrame(o,NSMakeRect(10,10,90,70));
    return o;
}

static NSData *json(id value) { return [NSJSONSerialization dataWithJSONObject:value options:0 error:NULL]; }

int main(void) {
    NSAutoreleasePool *pool=[NSAutoreleasePool new];
    NSArray *folders=[NSArray arrayWithObject:@"Private staging"];
    NSMutableDictionary *a=[NSMutableDictionary dictionaryWithDictionary:LNBlank(@"Flight plan",folders)];
    NSMutableDictionary *b=[NSMutableDictionary dictionaryWithDictionary:LNBlank(@"Drawing",folders)];
    NSMutableDictionary *layer=[NSMutableDictionary dictionaryWithObjectsAndKeys:@"sketch",@"id",@"Draft",@"title",
        [NSNumber numberWithDouble:.4],@"opacity",[NSNumber numberWithBool:YES],@"hidden",
        [NSNumber numberWithBool:YES],@"locked",nil];
    [a setObject:[NSArray arrayWithObjects:[NSDictionary dictionaryWithObjectsAndKeys:
        @"base",@"id",@"Drawing",@"title",nil],layer,nil] forKey:@"layers"];
    [a setObject:@"sketch" forKey:@"activeLayer"];
    [a setObject:@"notebook:document" forKey:@"paper"];
    [a setObject:@"pdf" forKey:@"document"];
    [a setObject:[NSNumber numberWithInt:2] forKey:@"pages"];
    [a setObject:[NSArray arrayWithObject:[NSNumber numberWithInt:2]] forKey:@"bookmarks"];
    [a setObject:[NSNumber numberWithBool:YES] forKey:@"shared"];
    for (NSString *s in [@"capture project recording history handwriting" componentsSeparatedByString:@" "])
        [a setObject:@"/home/private-do-not-copy" forKey:s];
    NSMutableDictionary *shape=item(@"rect",@"first"), *arrow=item(@"arrow",@"second");
    [shape setObject:@"sketch" forKey:@"layer"];
    NSArray *path=[NSArray arrayWithObjects:@"outer",@"inner",nil];
    [shape setObject:path forKey:@"groups"];
    [arrow setObject:path forKey:@"groups"];
    [arrow setObject:LNKey(shape) forKey:@"from"];
    [arrow setObject:@"elbow" forKey:@"route"];
    NSMutableDictionary *stroke=item(@"ink",@"stroke");
    [stroke setObject:@"pencil" forKey:@"brush"];
    [stroke setObject:[NSJSONSerialization JSONObjectWithData:[@"[[2,3,0.5,12,-7],[12,18,1,1,1]]"
        dataUsingEncoding:NSUTF8StringEncoding] options:0 error:NULL] forKey:@"points"];
    [stroke setObject:@"private-do-not-copy" forKey:@"audio"];
    NSMutableDictionary *text=item(@"text",@"label");
    [text setObject:@"[[Drawing]] and [[Local only]]" forKey:@"text"];
    [text setObject:LNKey(stroke) forKey:@"anchor"];
    [text setObject:@"private-do-not-copy" forKey:@"sourceInk"];
    NSMutableDictionary *image=item(@"image",@"picture");
    NSDictionary *picture=[NSDictionary dictionaryWithObject:[NSArray arrayWithObject:shape] forKey:@"objects"];
    NSMutableData *png=[NSMutableData dataWithData:LNExport(picture,@"png",NULL)];
    CHECK([png length]);
    [png appendData:[@"private-do-not-copy" dataUsingEncoding:NSUTF8StringEncoding]];
    [image setObject:[png base64EncodedStringWithOptions:0] forKey:@"png"];
    [image setObject:[NSNumber numberWithInt:1] forKey:@"page"];
    [image setObject:[NSNumber numberWithBool:YES] forKey:@"locked"];
    [a setObject:[NSArray arrayWithObjects:image,shape,arrow,stroke,text,nil] forKey:@"objects"];
    NSMutableDictionary *card=item(@"reference",@"card");
    [card setObject:LNKey(a) forKey:@"target"];
    [card setObject:[NSArray arrayWithObject:LNKey(stroke)] forKey:@"ids"];
    [card setObject:NSStringFromRect(NSMakeRect(4,1,30,40)) forKey:@"crop"];
    [b setObject:[NSArray arrayWithObject:card] forKey:@"objects"];
    NSArray *notes=LNBindLinks([NSArray arrayWithObjects:a,b,nil],nil);
    NSDictionary *snapshot=[NSDictionary dictionaryWithObjectsAndKeys:notes,@"notes",@"Plans",@"collection",nil];
    NSData *data=LNBundleExport(snapshot,NULL);
    CHECK([data length]);
    NSString *utf8=[[[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding] autorelease];
    CHECK(![utf8 containsString:@"private-do-not-copy"] && ![utf8 containsString:LNKey(a)] &&
        ![utf8 containsString:@"Private staging"] && ![utf8 containsString:@"shared"] &&
        ![utf8 containsString:[image objectForKey:@"png"]]);
    NSArray *copies=LNBundleCopies(data), *again=LNBundleCopies(data);
    CHECK([copies count]==2 && [again count]==2);
    NSDictionary *first=[copies firstObject], *second=[copies lastObject];
    CHECK(![LNKey(first) isEqual:LNKey([again firstObject])] && ![LNKey(first) isEqual:LNKey(a)]);
    CHECK(![[first objectForKey:@"shared"] boolValue] && ![first objectForKey:@"project"]);
    CHECK([[first objectForKey:@"collections"] containsObject:@"Inbox"]);
    CHECK([[first objectForKey:@"collections"] containsObject:@"Plans"]);
    CHECK([[first objectForKey:@"bookmarks"] isEqual:[a objectForKey:@"bookmarks"]]);
    CHECK([[first objectForKey:@"activeLayer"] isEqual:LNKey([[first objectForKey:@"layers"] lastObject])]);
    NSArray *objects=[first objectForKey:@"objects"];
    CHECK([objects count]==5 && [[[objects firstObject] objectForKey:@"locked"] boolValue]);
    NSDictionary *rect=[objects objectAtIndex:1], *edge=[objects objectAtIndex:2], *ink=[objects objectAtIndex:3];
    CHECK([[rect objectForKey:@"layer"] isEqual:[first objectForKey:@"activeLayer"]]);
    CHECK([[rect objectForKey:@"groups"] isEqual:[edge objectForKey:@"groups"]] && ![[rect objectForKey:@"groups"] isEqual:path]);
    CHECK([[edge objectForKey:@"from"] isEqual:LNKey(rect)]);
    CHECK([[ink objectForKey:@"points"] isEqual:[stroke objectForKey:@"points"]]);
    CHECK([[[objects lastObject] objectForKey:@"anchor"] isEqual:LNKey(ink)]);
    NSDictionary *link=[[second objectForKey:@"objects"] firstObject];
    CHECK([[link objectForKey:@"target"] isEqual:LNKey(first)]);
    CHECK([[[link objectForKey:@"ids"] firstObject] isEqual:LNKey(ink)]);
    NSDictionary *local=LNBlank(@"Local only",folders);
    first=[LNBindLinks([copies arrayByAddingObject:local],nil) firstObject];
    CHECK([LNWikiTarget(first,LNKey([objects lastObject]),@"Drawing") isEqual:LNKey(second)]);
    CHECK(![LNWikiTarget(first,LNKey([objects lastObject]),@"Local only") isEqual:LNKey(local)]);
    NSArray *linked=LNKeep(notes,LNKey(a),[NSArray arrayWithObject:LNKey(shape)]);
    NSArray *restored=LNBundleCopies(LNBundleExport([NSDictionary dictionaryWithObject:linked forKey:@"notes"],NULL));
    CHECK([restored count]==3);
    NSDictionary *subset=[restored firstObject], *original=[restored objectAtIndex:1];
    CHECK([[subset objectForKey:@"source"] isEqual:LNKey(original)]);
    CHECK([[subset objectForKey:@"layers"] isEqual:[original objectForKey:@"layers"]]);
    CHECK([[subset objectForKey:@"objects"] firstObject]==[[original objectForKey:@"objects"] objectAtIndex:1]);
    NSDictionary *single=[NSDictionary dictionaryWithObject:[NSArray arrayWithObject:b] forKey:@"notes"];
    NSDictionary *isolated=[LNBundleCopies(LNBundleExport(single,NULL)) firstObject];
    CHECK([LNKind([[isolated objectForKey:@"objects"] firstObject]) isEqual:@"text"]);

    NSMutableDictionary *wire=[NSJSONSerialization JSONObjectWithData:data options:NSJSONReadingMutableContainers error:NULL];
    NSMutableDictionary *record=[[wire objectForKey:@"notes"] firstObject];
    [record setObject:[NSNumber numberWithBool:YES] forKey:@"shared"];
    [record setObject:@"file:///home/private" forKey:@"project"];
    NSDictionary *private=[[LNBundleCopies(json(wire)) firstObject] retain];
    CHECK(private && ![private objectForKey:@"project"] && ![[private objectForKey:@"shared"] boolValue]);
    [private release];
    NSMutableArray *art=[record objectForKey:@"objects"];
    [art addObject:[art firstObject]];
    CHECK(!LNBundleCopies(json(wire)));
    [art removeLastObject];
    [[art firstObject] setObject:@"iVBORw0KGgo=" forKey:@"png"];
    CHECK(!LNBundleCopies(json(wire)));
    [record setObject:[NSArray array] forKey:@"objects"];
    [wire setObject:[NSNumber numberWithInt:2] forKey:@"version"];
    CHECK(!LNBundleCopies(json(wire)));
    CHECK(!LNBundleCopies([data subdataWithRange:NSMakeRange(0,[data length]/2)]));
    CHECK(!LNBundleCopies([@"{\"x\":[[[[[[[[[[[[[[[[]]]]]]]]]]]]]]]]}" dataUsingEncoding:NSUTF8StringEncoding]));
    CHECK(!LNBundleCopies([NSMutableData dataWithLength:LNBundleBytes+1]));

    for (NSString *file in [NSArray arrayWithObjects:
            @"notes/samples/cedar-street-kitchen.lumenbook",
            @"notes/samples/trailmap-app-studio.lumenbook",nil]) {
        NSData *raw=[NSData dataWithContentsOfFile:file];
        CHECK([raw length]>0);
        NSArray *sample=LNBundleCopies(raw);
        CHECK([sample count]==3);
        for (NSDictionary *page in sample) {
            CHECK(![[page objectForKey:@"shared"] boolValue]);
            CHECK([LNExport(page,@"png",NULL) length]>0);
        }
    }
    puts("Editable notebooks: private round trips, identity, links, artwork, samples and malformed input OK");
    [pool drain]; return 0;
}
