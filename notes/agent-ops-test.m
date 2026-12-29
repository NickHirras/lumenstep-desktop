// SPDX-License-Identifier: GPL-2.0-or-later
// Exercise the native request boundary and review plan without a display,
// desktop services, file access or a live library.
#import "LNAgent.h"
#import "LNLibrary.h"
#import "LNExport.h"
#import "LNReviewPlan.h"
#include <arpa/inet.h>
#include <assert.h>

static id json(NSString *text) {
    id value=[NSJSONSerialization JSONObjectWithData:[text dataUsingEncoding:NSUTF8StringEncoding]
        options:NSJSONReadingMutableContainers error:NULL];
    assert(value);
    return value;
}

static NSMutableDictionary *sample(void) {
    return json(@"{\"id\":\"page\",\"revision\":\"v1\",\"shared\":true,\"title\":\"Plan\",\"collections\":[],"
        "\"capture\":{\"uri\":\"file:///private\",\"revision\":\"0123456789abcdef0123456789abcdef01234567\"},"
        "\"objects\":[{\"type\":\"rect\",\"id\":\"a\",\"x\":0,\"y\":0,\"w\":100,\"h\":80,\"text\":\"Start\","
        "\"sourceInk\":[\"private\"],\"futureMeta\":\"private\"},"
        "{\"type\":\"diamond\",\"id\":\"b\",\"x\":250,\"y\":0,\"w\":100,\"h\":80,\"text\":\"Ready?\"},"
        "{\"type\":\"arrow\",\"id\":\"ab\",\"x\":100,\"y\":40,\"w\":150,\"h\":0,\"from\":\"a\",\"to\":\"b\"},"
        "{\"type\":\"check\",\"id\":\"c\",\"x\":0,\"y\":180,\"w\":90,\"h\":24,\"text\":\"Send\",\"checked\":false},"
        "{\"type\":\"image\",\"id\":\"photo\",\"png\":\"private\",\"text\":\"private\",\"attribution\":\"private\"},"
        "{\"type\":\"ink\",\"id\":\"ink\",\"points\":[\"private\"]},"
        "{\"type\":\"reference\",\"id\":\"card\",\"target\":\"private\"},"
        "{\"type\":\"text\",\"id\":\"page1\",\"locked\":true,\"text\":\"Source\"}]}");
}

static void reads(void) {
    NSMutableDictionary *note=sample();
    NSDictionary *selection=json(@"{\"action\":\"selection\",\"agent\":true}");
    NSDictionary *render=json(@"{\"action\":\"render\",\"id\":\"page\",\"revision\":\"v1\"}");
    NSArray *ids=json(@"[\"ab\",\"a\"]");
    NSArray *selected=[LNAgentRequest(selection,note,ids) objectForKey:@"objects"];
    assert([selected count]==2 && [LNKey([selected firstObject]) isEqual:@"a"]);
    assert([[[selected lastObject] objectForKey:@"from"] isEqual:@"a"] && ![[selected lastObject] objectForKey:@"to"]);
    assert([[LNAgentRequest(render,note,ids) objectForKey:@"objects"] isEqual:selected]);
    NSData *png=LNRegionPNG(selected);
    assert([png length]>32 && [png length]<=1024*1024 && !memcmp([png bytes],"\211PNG\r\n\032\n",8));
    // An overlapping but unselected shape must not affect a single pixel.
    NSMutableDictionary *hidden=(NSMutableDictionary *)LNFind([note objectForKey:@"objects"],@"b");
    [hidden setObject:[NSNumber numberWithInt:0] forKey:@"x"];
    [hidden setObject:@"Hidden message" forKey:@"text"];
    assert([png isEqual:LNRegionPNG([LNAgentRequest(render,note,ids) objectForKey:@"objects"])]);
    NSMutableDictionary *wide=[NSMutableDictionary dictionaryWithDictionary:[selected firstObject]];
    [wide setObject:[NSNumber numberWithInt:100000] forKey:@"w"];
    NSData *scaled=LNRegionPNG([NSArray arrayWithObject:wide]);
    uint32_t size[2];
    assert([scaled length]>32);
    memcpy(size,(const uint8_t *)[scaled bytes]+16,sizeof(size));
    assert(ntohl(size[0])==1536 && ntohl(size[1])>0 && ntohl(size[1])<=1536);
    for (NSString *key in json(@"[\"photo\",\"ink\",\"card\",\"page1\"]")) {
        NSArray *mixed=[ids arrayByAddingObject:key];
        assert([LNAgentRequest(render,note,mixed) objectForKey:@"error"]);
        NSDictionary *reply=LNAgentRequest(selection,note,mixed);
        assert([[reply objectForKey:@"objects"] count]==3 && ![[reply description] containsString:@"private"]);
        assert(!LNRegionPNG([reply objectForKey:@"objects"]));
    }
    assert([LNAgentRequest(selection,note,nil) objectForKey:@"error"]);
    assert([LNAgentRequest(selection,note,json(@"[\"missing\"]")) objectForKey:@"error"]);
    assert([LNAgentRequest(json(@"{\"action\":\"selection\",\"ids\":[\"b\"]}"),note,ids) objectForKey:@"error"]);
    NSDictionary *read=json(@"{\"action\":\"read\",\"agent\":true,\"id\":\"page\"}");
    assert(![[LNRead([NSArray arrayWithObject:note],read) description] containsString:@"private"]);
    NSDictionary *search=json(@"{\"action\":\"search\",\"agent\":true,\"query\":\"private\"}");
    assert(![[LNRead([NSArray arrayWithObject:note],search) objectForKey:@"notes"] count]);
    NSDictionary *inspect=json(@"{\"action\":\"inspect\",\"id\":\"page\"}");
    NSDictionary *diagram=LNAgentRequest(inspect,note,nil);
    assert([[diagram objectForKey:@"nodes"] count]==2 && [[diagram objectForKey:@"edges"] count]==1);
    assert([[[[diagram objectForKey:@"edges"] firstObject] objectForKey:@"to"] isEqual:@"b"]);
    assert(![[diagram description] containsString:@"private"]);
    NSMutableDictionary *compare=json(@"{\"action\":\"compare\",\"id\":\"page\","
        "\"source_revision\":\"0123456789ABCDEF0123456789ABCDEF01234567\"}");
    NSDictionary *result=LNAgentRequest(compare,note,nil);
    assert([[result objectForKey:@"matches"] boolValue] && [result count]==4);
    [compare setObject:@"aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa" forKey:@"source_revision"];
    assert([[LNAgentRequest(compare,note,nil) objectForKey:@"matches"] isEqual:[NSNumber numberWithBool:NO]]);
    [compare setObject:@"file:///private" forKey:@"source_revision"];
    assert([LNAgentRequest(compare,note,nil) objectForKey:@"error"]);
    [note setObject:@"v2" forKey:@"revision"];
    assert([LNAgentRequest(render,note,ids) objectForKey:@"error"]);
    [note setObject:[NSNumber numberWithBool:YES] forKey:@"trash"];
    assert([LNAgentRequest(selection,note,ids) objectForKey:@"error"]);
    [note removeObjectForKey:@"trash"];
    [note setObject:[NSNumber numberWithBool:NO] forKey:@"shared"];
    assert([LNAgentRequest(selection,note,ids) objectForKey:@"error"]);
    assert([LNAgentRequest(inspect,note,nil) objectForKey:@"error"]);
}

static void changes(void) {
    NSMutableDictionary *note=sample();
    NSArray *old=[note objectForKey:@"objects"];
    NSMutableDictionary *patch=json(@"{\"action\":\"patch\",\"id\":\"page\",\"revision\":\"v1\","
        "\"updates\":[{\"id\":\"a\",\"text\":\"Begin\",\"x\":50},{\"id\":\"c\",\"checked\":true}],"
        "\"objects\":[{\"type\":\"arrow\",\"from\":\"a\",\"to\":\"d\",\"x\":0,\"y\":0,\"w\":0,\"h\":0},"
        "{\"type\":\"rect\",\"key\":\"d\",\"text\":\"Try again\",\"x\":50,\"y\":300,\"w\":100,\"h\":80}]}");
    NSDictionary *result=LNAgentRequest(patch,note,nil);
    NSArray *added=[result objectForKey:@"additions"], *edits=[result objectForKey:@"replacements"];
    assert([added count]==2 && [edits count]==2 && [note isEqual:sample()]);
    assert([[LNFind(edits,@"a") objectForKey:@"text"] isEqual:@"Begin"] && [LNFind(edits,@"a") objectForKey:@"sourceInk"]);
    assert([[LNFind(edits,@"c") objectForKey:@"checked"] boolValue]);
    assert([[[added firstObject] objectForKey:@"to"] isEqual:LNKey([added lastObject])]);
    assert(LNStart([added firstObject]).x==100 && LNStart([added firstObject]).y==80);
    NSArray *all=[edits arrayByAddingObjectsFromArray:added];
    NSArray *omitNode=LNReviewSubset(old,all,[NSSet setWithArray:json(@"[0,1,2]")]);
    assert([omitNode isEqual:edits]);
    NSArray *omitEdit=LNReviewSubset(old,all,[NSSet setWithArray:json(@"[2,3]")]);
    assert([omitEdit isEqual:added]);
    NSArray *merged=LNReviewMerge(old,all);
    assert([merged count]==[old count]+2 && LNStart(LNFind(merged,@"ab")).x==150);
    assert([LNReviewPreview(old,all) count]==5 && [note isEqual:sample()]);
    [patch setObject:@"old" forKey:@"revision"];
    assert([LNAgentRequest(patch,note,nil) objectForKey:@"error"]);
    [patch setObject:@"v1" forKey:@"revision"];
    NSMutableDictionary *wire=[[patch objectForKey:@"objects"] firstObject];
    for (NSString *key in json(@"[\"missing\",\"photo\",\"d\",\"ink\"]")) {
        [wire setObject:key forKey:@"from"];
        assert([LNAgentRequest(patch,note,nil) objectForKey:@"error"]);
    }
    [patch removeObjectForKey:@"objects"];
    for (id bad in json(@"[null,{},[],[null],[{\"id\":\"a\"}],[{\"id\":\"a\",\"x\":true}],"
        "[{\"id\":\"a\",\"text\":\"Other\"},{\"id\":\"a\",\"x\":50}],[{\"id\":\"a\",\"uri\":\"file:///x\"}],"
        "[{\"id\":\"missing\",\"text\":\"x\"}],[{\"id\":\"page1\",\"text\":\"x\"}],[{\"id\":\"ink\",\"text\":\"x\"}],"
        "[{\"id\":\"c\",\"checked\":1}],[{\"id\":\"a\",\"checked\":true}],[{\"id\":\"ab\",\"x\":0}]]")) {
        [patch setObject:bad forKey:@"updates"];
        assert([LNAgentRequest(patch,note,nil) objectForKey:@"error"]);
    }
    assert([note isEqual:sample()]);
}

static void drafts(void) {
    NSDictionary *note=sample();
    NSDictionary *wireframe=json(@"{\"action\":\"wireframe\",\"title\":\"Login\",\"controls\":["
        "{\"kind\":\"heading\",\"label\":\"Welcome\"},{\"kind\":\"field\",\"label\":\"Name\"},"
        "{\"kind\":\"check\",\"label\":\"Remember\"},{\"kind\":\"button\",\"label\":\"Sign In\"}]}");
    NSArray *parts=[LNAgentRequest(wireframe,nil,nil) objectForKey:@"additions"];
    assert([parts count]==5 && [LNKind([parts objectAtIndex:3]) isEqual:@"check"]);
    for (NSDictionary *o in parts) assert(NSContainsRect(LNFrame([parts firstObject]),LNFrame(o)));
    NSMutableDictionary *table=json(@"{\"action\":\"table\",\"title\":\"Trip\",\"columns\":[\"Day\",\"Place\"],"
        "\"rows\":[[\"Monday\",\"Lake\"],[\"Tuesday\",\"Park\"]]}");
    NSArray *cells=[LNAgentRequest(table,nil,nil) objectForKey:@"additions"];
    assert([cells count]==6 && [[NSSet setWithArray:[cells valueForKey:@"id"]] count]==6);
    assert([[[cells lastObject] objectForKey:@"text"] isEqual:@"Park"]);
    for (id row in json(@"[[],null,[[]],[[\"Monday\"]],[[\"Tuesday\",\"\"]],[[\"Tuesday\",null]]]")) {
        [table setObject:row forKey:@"rows"];
        assert([LNAgentRequest(table,nil,nil) objectForKey:@"error"]);
    }
    NSDictionary *comment=json(@"{\"action\":\"annotate\",\"id\":\"page\",\"revision\":\"v1\","
        "\"annotations\":[{\"target\":\"page1\",\"text\":\"Double check totals\"}]}");
    NSDictionary *item=[[LNAgentRequest(comment,note,nil) objectForKey:@"additions"] firstObject];
    assert([LNKind(item) isEqual:@"text"] && [[item objectForKey:@"anchor"] isEqual:@"page1"]);
    NSMutableDictionary *review=json(@"{\"action\":\"review\",\"id\":\"page\",\"revision\":\"v1\","
        "\"findings\":[{\"target\":\"a\",\"text\":\"Missing branch\",\"action\":\"Add retry path\"}]}");
    item=[[LNAgentRequest(review,note,nil) objectForKey:@"additions"] firstObject];
    assert([LNKind(item) isEqual:@"check"] && [[item objectForKey:@"anchor"] isEqual:@"a"]);
    assert([[item objectForKey:@"text"] containsString:@"Add retry path"]);
    NSMutableDictionary *finding=[[review objectForKey:@"findings"] firstObject];
    [finding setObject:@"other" forKey:@"target"];
    assert([LNAgentRequest(review,note,nil) objectForKey:@"error"]);
    [finding setObject:@"a" forKey:@"target"];
    [finding removeObjectForKey:@"action"];
    assert([LNAgentRequest(review,note,nil) objectForKey:@"error"]);
    assert([note isEqual:sample()]);
}

// Sharing a page never publishes hidden layers. A visible, locked layer
// can still be read, but a patch must not edit it.
static void layerAccess(void) {
    NSMutableDictionary *note=sample();
    [note setObject:json(@"[{\"id\":\"base\",\"locked\":true},{\"id\":\"draft\",\"hidden\":true}]") forKey:@"layers"];
    NSArray *objects=[note objectForKey:@"objects"];
    [(NSMutableDictionary *)LNFind(objects,@"b") setObject:@"draft" forKey:@"layer"];
    NSArray *library=[NSArray arrayWithObject:note];
    NSDictionary *request=json(@"{\"action\":\"read\",\"id\":\"page\",\"agent\":true}");
    NSArray *public=[[[LNRead(library,request) objectForKey:@"note"] objectForKey:@"objects"] copy];
    assert(!LNFind(public,@"b") && ![LNFind(public,@"ab") objectForKey:@"to"] && LNFind(public,@"a"));
    [public release];
    request=json(@"{\"action\":\"search\",\"query\":\"Ready?\",\"agent\":true}");
    assert(![[LNRead(library,request) objectForKey:@"notes"] count]);
    request=json(@"{\"action\":\"inspect\",\"id\":\"page\"}");
    assert(!LNFind([LNAgentRequest(request,note,nil) objectForKey:@"nodes"],@"b"));
    request=json(@"{\"action\":\"patch\",\"id\":\"page\",\"revision\":\"v1\",\"updates\":[{\"id\":\"a\",\"text\":\"Change\"}]}");
    assert([LNAgentRequest(request,note,nil) objectForKey:@"error"]);
    request=json(@"{\"action\":\"render\",\"id\":\"page\",\"revision\":\"v1\"}");
    assert([LNAgentRequest(request,note,[NSArray arrayWithObject:@"b"]) objectForKey:@"error"]);
    request=json(@"{\"action\":\"annotate\",\"id\":\"page\",\"revision\":\"v1\",\"annotations\":[{\"target\":\"b\",\"text\":\"Review\"}]}");
    assert([LNAgentRequest(request,note,nil) objectForKey:@"error"]);
}

int main(void) {
    NSAutoreleasePool *pool=[NSAutoreleasePool new];
    assert(!LNAgentAction((id)[NSNull null]) && !LNAgentAction(@"read") && LNAgentAction(@"patch"));
    for (id bad in json(@"[null,[],{}, {\"action\":1}, {\"action\":\"inspect\",\"id\":\"page\",\"agent\":1},"
        "{\"action\":\"inspect\",\"id\":\"page\",\"uri\":\"file:///private\"}]"))
        assert([LNAgentRequest(bad,sample(),nil) objectForKey:@"error"]);
    layerAccess();
    reads();
    changes();
    drafts();
    [pool drain];
    puts("Notes selection privacy, source comparison, graph patch review, wireframes, tables and annotations passed.");
    return 0;
}
