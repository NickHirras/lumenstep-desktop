// SPDX-License-Identifier: GPL-2.0-or-later
#import "LNAssets.h"
#import "LNLibrary.h"
#import "LNPages.h"
#import "LNArtboard.h"

#define CHECK(...) do { if (!(__VA_ARGS__)) { \
    fprintf(stderr,"FAIL line %d: %s\n",__LINE__,#__VA_ARGS__); exit(1); } } while (0)

static id json(NSString *s) {
    id value=[NSJSONSerialization JSONObjectWithData:[s dataUsingEncoding:NSUTF8StringEncoding] options:0 error:NULL];
    CHECK(value);
    return value;
}

static NSArray *items(NSDictionary *note) { return [note objectForKey:@"objects"]; }
static void privateCopy(NSDictionary *note) {
    CHECK(note && ![[note objectForKey:@"shared"] boolValue]);
    CHECK(![note objectForKey:@"source"] && ![note objectForKey:@"capture"]);
    CHECK(![note objectForKey:@"project"] && ![note objectForKey:@"layers"]);
    CHECK(![[note description] containsString:@"PRIVATE"]);
    CHECK([items(note) count]==4);
}

static void independent(NSArray *a, NSArray *b) {
    NSSet *ids=[NSSet setWithArray:[a valueForKey:@"id"]];
    CHECK([b count]==4 && [[NSSet setWithArray:[b valueForKey:@"id"]] count]==4);
    for (NSDictionary *item in b) CHECK(![ids containsObject:LNKey(item)]);
    NSDictionary *left=[b firstObject], *edge=[b objectAtIndex:1], *right=[b objectAtIndex:2];
    CHECK([[edge objectForKey:@"from"] isEqual:LNKey(left)] && [[edge objectForKey:@"to"] isEqual:LNKey(right)]);
    CHECK([[[b lastObject] objectForKey:@"anchor"] isEqual:LNKey(right)]);
    NSArray *path=[left objectForKey:@"groups"];
    CHECK([path count]==2 && [path isEqual:[edge objectForKey:@"groups"]]);
    CHECK([LNOuterGroup(right) isEqual:[path firstObject]]);
    CHECK(![[path firstObject] isEqual:[path lastObject]]);
    for (NSString *group in path) CHECK(![[[a firstObject] objectForKey:@"groups"] containsObject:group]);
}

int main(void) {
    NSAutoreleasePool *pool=[NSAutoreleasePool new];
    CHECK(!LNAssetNameValid(@"   ") && !LNAssetNameValid(@"line\nbreak"));
    CHECK(!LNAssetNameValid([@"x" stringByPaddingToLength:LNAssetNameLimit+1 withString:@"x" startingAtIndex:0]));
    CHECK(LNAssetNameValid(@"项目 ✓"));
    NSMutableDictionary *source=[NSMutableDictionary dictionaryWithDictionary:LNBlank(@"PRIVATE",json(@"[\"PRIVATE\"]"))];
    [source addEntriesFromDictionary:json(@"{\"shared\":true,\"paper\":\"notebook:grid\",\"pages\":3,"
        "\"capture\":{\"uri\":\"file:///PRIVATE\"},\"source\":\"PRIVATE\",\"project\":[{\"path\":\"PRIVATE\"}],"
        "\"layers\":[{\"id\":\"base\"},{\"id\":\"coast\",\"hidden\":true},{\"id\":\"sky\",\"locked\":true}],"
        "\"objects\":[{\"id\":\"a\",\"type\":\"rect\",\"x\":20,\"y\":870,\"w\":40,\"h\":20,\"groups\":[\"g\",\"inner\"],"
        "\"sourceInk\":{\"uri\":\"PRIVATE\"},\"path\":\"PRIVATE\"},"
        "{\"id\":\"b\",\"type\":\"arrow\",\"x\":60,\"y\":880,\"w\":100,\"h\":0,\"from\":\"a\",\"to\":\"c\",\"groups\":[\"g\",\"inner\"]},"
        "{\"id\":\"c\",\"type\":\"ellipse\",\"x\":160,\"y\":870,\"w\":40,\"h\":20,\"groups\":[\"g\"],\"text\":\"End\"},"
        "{\"id\":\"d\",\"type\":\"ink\",\"x\":100,\"y\":884,\"w\":2,\"h\":2,\"width\":2,\"brush\":\"pencil\","
        "\"points\":[[100,884,0.5,12,18],[102,886,0.7]],\"audio\":\"PRIVATE\",\"anchor\":\"c\"},"
        "{\"id\":\"e\",\"type\":\"text\",\"y\":858,\"layer\":\"coast\",\"text\":\"PRIVATE\"},"
        "{\"id\":\"f\",\"type\":\"text\",\"y\":868,\"layer\":\"sky\",\"text\":\"PRIVATE\"},"
        "{\"id\":\"h\",\"type\":\"reference\",\"y\":864,\"target\":\"PRIVATE\"},"
        "{\"id\":\"i\",\"type\":\"image\",\"y\":888,\"locked\":true,\"png\":\"PRIVATE\"},"
        "{\"id\":\"j\",\"type\":\"text\",\"y\":64,\"text\":\"PRIVATE\"}]}")];
    CHECK(!LNSymbolNote(source,nil,@"Empty") && !LNTemplateNote(source,3,@"Empty"));
    CHECK(!LNSymbolNote(source,json(@"[\"e\",\"f\",\"h\",\"i\"]"),@"Hidden"));
    NSDictionary *partial=LNSymbolNote(source,json(@"[\"b\",\"a\"]"),@"Partial");
    CHECK(![[items(partial) lastObject] objectForKey:@"to"]);
    CHECK([[[items(partial) lastObject] objectForKey:@"from"] isEqual:LNKey([items(partial) firstObject])]);
    NSDictionary *symbol=LNSymbolNote(source,json(@"[\"d\",\"b\",\"a\",\"c\",\"e\",\"h\"]"),@"  Flow  ");
    NSDictionary *page=LNTemplateNote(source,2,@"Plan");
    privateCopy(symbol); privateCopy(page);
    independent(items(source),items(symbol)); independent(items(source),items(page));
    CHECK([[symbol objectForKey:@"title"] isEqual:@"Flow"]);
    CHECK([[symbol objectForKey:@"collections"] isEqual:json(@"[\"Symbols\"]")]);
    CHECK([[page objectForKey:@"collections"] isEqual:json(@"[\"Templates\"]")]);
    CHECK(LNValue([items(page) firstObject],@"y")==870-LNPageStride);
    CHECK(LNValue([items(source) firstObject],@"y")==870);
    [source setObject:@"notebook:document" forKey:@"paper"];
    NSDictionary *annotation=LNTemplateNote(source,2,@"Annotations");
    privateCopy(annotation);
    CHECK([[annotation objectForKey:@"paper"] isEqual:@"notebook:plain"]);
    CHECK(!LNNotebookFromTemplate(symbol,@"Wrong kind"));
    NSArray *library=[NSArray arrayWithObjects:symbol,page,nil];
    CHECK(![[LNRead(library,json(@"{\"action\":\"list\",\"agent\":true}")) objectForKey:@"notes"] count]);
    NSString *path=[NSTemporaryDirectory() stringByAppendingPathComponent:LNID()];
    LNWriter *writer=[[LNWriter alloc] initWithPath:path library:[NSArray array] target:nil];
    [writer save:library]; CHECK([writer flush]); [writer release];
    NSArray *loaded=LNLoad(path);
    CHECK([loaded isEqual:library]);
    CHECK([[NSFileManager defaultManager] removeItemAtPath:path error:NULL]);
    symbol=[LNAssetsOfKind(loaded,@"symbol") firstObject];
    page=[LNAssetsOfKind(loaded,@"template") firstObject];
    NSArray *trashed=LNChange(loaded,LNKey(page),@"trash",@"now");
    CHECK(![LNAssetsOfKind(trashed,@"template") count]);
    CHECK(!LNNotebookFromTemplate(LNFind(trashed,LNKey(page)),@"Removed"));
    NSDictionary *book=LNNotebookFromTemplate(page,@"Monday");
    privateCopy(book); independent(items(page),items(book));
    CHECK(![book objectForKey:@"asset"] && ![LNKey(book) isEqual:LNKey(page)]);
    CHECK([[book objectForKey:@"paper"] isEqual:@"notebook:grid"] && LNValue(book,@"pages")==1);
    CHECK([[book objectForKey:@"collections"] isEqual:json(@"[\"Inbox\"]")]);
    NSRect viewport=NSMakeRect(-400,140,200,120);
    NSDictionary *dest=json(@"{\"activeLayer\":\"ink\",\"layers\":[{\"id\":\"ink\"}]}");
    NSArray *copy=LNSymbolPlacement(symbol,dest,viewport,0);
    independent(items(symbol),copy);
    independent(copy,LNSymbolPlacement(symbol,dest,viewport,0));
    for (NSDictionary *obj in copy) CHECK([LNLayerID(obj) isEqual:@"ink"]);
    CHECK(NSEqualPoints(LNCenter(NSUnionRect(LNFrame([copy firstObject]),LNFrame([copy objectAtIndex:2]))),LNCenter(viewport)));
    CHECK([[[[copy lastObject] objectForKey:@"points"] firstObject] isEqual:json(@"[-310,204,0.5,12,18]")]);
    CHECK(!LNSymbolPlacement(symbol,json(@"{\"layers\":[{\"id\":\"base\",\"locked\":true}]}"),viewport,0));
    CHECK(!LNSymbolPlacement(symbol,json(@"{\"layers\":[{\"id\":\"base\",\"opacity\":0}]}"),viewport,0));
    // An asset can be edited like any note. A layer hidden after saving
    // must not reappear in new copies or leave a dangling endpoint.
    NSDictionary *hidden=LNFind(LNChange(loaded,LNKey(symbol),@"layers",
        json(@"[{\"id\":\"base\",\"hidden\":true}]")),LNKey(symbol));
    CHECK(!LNSymbolPlacement(hidden,dest,viewport,0));
    NSArray *corner=LNSymbolPlacement(symbol,book,NSMakeRect(-20,LNPageStride,60,40),2);
    CHECK([corner count]==4);
    for (NSDictionary *item in corner) CHECK(NSContainsRect(LNPageRect(2),LNFrame(item)));
    NSArray *before=[loaded arrayByAddingObject:book];
    NSArray *placed=LNSymbolPlacement(symbol,book,LNPageRect(1),1);
    NSArray *after=LNEdit(before,LNKey(book),[items(book) arrayByAddingObjectsFromArray:placed]);
    CHECK([items(LNFind(after,LNKey(book))) count]==8);
    CHECK([items(LNFind(LNReissue(before,after),LNKey(book))) count]==4);
    CHECK([items(LNFind(after,LNKey(symbol))) isEqual:items(symbol)]);
    puts("Notes assets: private snapshots, object graph, layers, page placement, undo and SQLite reload passed");
    [pool drain];
    return 0;
}
