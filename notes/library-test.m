// SPDX-License-Identifier: GPL-2.0-or-later
// No app, login, or real library. Exercise the native store under a fresh private directory.
#import "LNLibrary.h"
#include <math.h>
#include <sqlite3.h>
#include <sys/stat.h>
#include <unistd.h>

#define CHECK(...) do { if (!(__VA_ARGS__)) { \
    fprintf(stderr, "FAIL line %d: %s\n", __LINE__, #__VA_ARGS__); exit(1); } } while (0)

static id json(NSString *s) {
    id result = [NSJSONSerialization JSONObjectWithData:[s dataUsingEncoding:NSUTF8StringEncoding]
        options:0 error:NULL];
    CHECK(result);
    return result;
}

static NSArray *objects(NSArray *library, NSString *key) {
    return [LNFind(library,key) objectForKey:@"objects"];
}

static NSString *revision(NSArray *library, NSString *key) {
    return [LNFind(library,key) objectForKey:@"revision"];
}

static NSArray *links(void) {
    NSDictionary *note = LNBlank(@"Sketch", [NSArray arrayWithObject:@"Design"]);
    NSString *source = [note objectForKey:@"id"];
    NSArray *book = LNChange([NSArray arrayWithObject:note],source,@"paper",@"dots");
    NSArray *items = json(@"[{\"id\":\"a\",\"type\":\"check\",\"text\":\"Walk the pier\",\"checked\":false},"
        "{\"id\":\"b\",\"type\":\"text\",\"text\":\"private idea\"},"
        "{\"id\":\"c\",\"type\":\"ink\",\"sourceInk\":{\"points\":[[14,12]]},\"sourceFrame\":\"private\",\"points\":[[14,12,0.4],[15,14,0.6]]},"
        "{\"id\":\"d\",\"type\":\"image\",\"png\":\"opaque\"}]");
    book = LNEdit(book,source,items);
    CHECK(LNEdit(book,source,items) == book);
    CHECK(LNKeep(book,source,[NSArray arrayWithObject:@"unknown"]) == book);
    NSArray *kept = LNKeep(book,source,json(@"[\"d\",\"c\",\"a\",\"c\"]"));
    NSDictionary *first = [kept firstObject];
    NSString *link = [first objectForKey:@"id"];
    CHECK([kept count]==2 && [book count]==1);
    CHECK(![link isEqual:source] && [[first objectForKey:@"source"] isEqual:source]);
    CHECK([[first objectForKey:@"paper"] isEqual:@"dots"]);
    CHECK([[first objectForKey:@"collections"] isEqual:[note objectForKey:@"collections"]]);
    CHECK([[objects(kept,link) valueForKey:@"id"] isEqual:json(@"[\"a\",\"c\",\"d\"]")]);
    kept = LNChange(kept,link,@"shared",[NSNumber numberWithBool:YES]);
    NSArray *nested = LNKeep(kept,link,[NSArray arrayWithObject:@"a"]);
    NSString *other = [[nested firstObject] objectForKey:@"id"];
    CHECK([[[nested firstObject] objectForKey:@"source"] isEqual:source]);
    CHECK(![[[nested firstObject] objectForKey:@"shared"] boolValue]);

    // An edit shared by three views reaches each once. A new object in the
    // innermost view joins the original without expanding any other link.
    NSArray *replacement = json(@"[{\"id\":\"a\",\"type\":\"check\",\"text\":\"Walk the pier\",\"checked\":true},"
        "{\"id\":\"e\",\"type\":\"text\",\"text\":\"Tide table\"}]");
    NSArray *edited = LNEdit(nested,other,replacement);
    for (NSString *key in [NSArray arrayWithObjects:source,link,other,nil]) {
        CHECK(![revision(edited,key) isEqual:revision(nested,key)]);
        CHECK([[objects(edited,key) firstObject] isEqual:[replacement firstObject]]);
        CHECK(![[[objects(nested,key) firstObject] objectForKey:@"checked"] boolValue]);
    }
    CHECK([objects(edited,source) count]==5 && [objects(edited,link) count]==3);
    CHECK([[objects(edited,source) lastObject] isEqual:[replacement lastObject]]);
    NSMutableArray *shorter = [NSMutableArray arrayWithArray:objects(edited,source)];
    [shorter removeObjectAtIndex:1];  // only the original has this item
    NSArray *trimmed = LNEdit(edited,source,shorter);
    CHECK([revision(edited,link) isEqual:revision(trimmed,link)]);
    [shorter removeObjectAtIndex:0];  // all three views have this item
    NSArray *erased = LNEdit(trimmed,source,shorter);
    CHECK([objects(erased,link) count]==2 && [objects(erased,other) count]==1);
    NSArray *undo = LNReissue(edited,erased);
    for (NSString *key in [NSArray arrayWithObjects:source,link,other,nil]) {
        CHECK([objects(undo,key) isEqual:objects(edited,key)]);
        CHECK(![revision(undo,key) isEqual:revision(edited,key)]);
    }
    return undo;
}

// A linked shape can move without the connector being visible in that view.
// A separate link containing only the connector must still get the new endpoints.
static void connectors(void) {
    NSDictionary *note = LNBlank(@"Flow",[NSArray array]);
    NSString *root = [note objectForKey:@"id"];
    NSArray *page = json(@"[{\"id\":\"a\",\"type\":\"rect\",\"x\":0,\"y\":0,\"w\":20,\"h\":20},"
        "{\"id\":\"b\",\"type\":\"ellipse\",\"x\":100,\"y\":0,\"w\":20,\"h\":20},"
        "{\"id\":\"c\",\"type\":\"arrow\",\"from\":\"a\",\"to\":\"b\",\"x\":20,\"y\":10,\"w\":80,\"h\":0}]");
    NSArray *book = LNEdit([NSArray arrayWithObject:note],root,page);
    book = LNKeep(book,root,[NSArray arrayWithObject:@"a"]);
    NSString *shape = [[book firstObject] objectForKey:@"id"];
    book = LNKeep(book,root,[NSArray arrayWithObject:@"c"]);
    NSString *connector = [[book firstObject] objectForKey:@"id"];
    NSMutableDictionary *moved = [NSMutableDictionary dictionaryWithDictionary:[page firstObject]];
    [moved setObject:[NSNumber numberWithInt:30] forKey:@"x"];
    NSArray *edited = LNEdit(book,shape,[NSArray arrayWithObject:moved]);
    NSDictionary *arrow = [objects(edited,connector) firstObject];
    CHECK([arrow isEqual:[objects(edited,root) lastObject]]);
    CHECK(![revision(edited,connector) isEqual:revision(book,connector)]);
    CHECK([[arrow objectForKey:@"x"] intValue]==50 && [[arrow objectForKey:@"w"] intValue]==50);
    NSArray *erased = LNEdit(edited,shape,[NSArray array]);
    arrow = [objects(erased,connector) firstObject];
    CHECK(![arrow objectForKey:@"from"] && [[arrow objectForKey:@"to"] isEqual:@"b"]);
    CHECK([[arrow objectForKey:@"x"] intValue]==50);
}

static void sharing(NSArray *book) {
    NSString *source = [[book lastObject] objectForKey:@"id"];
    NSString *link = [[book objectAtIndex:1] objectForKey:@"id"];
    NSDictionary *list = json(@"{\"action\":\"list\",\"agent\":true}");
    CHECK([[LNRead(book,json(@"{\"action\":\"list\",\"agent\":false}")) objectForKey:@"notes"] count]==3);
    NSArray *rows = [LNRead(book,list) objectForKey:@"notes"];
    CHECK([rows count]==1 && [[[rows firstObject] objectForKey:@"id"] isEqual:link]);
    CHECK(![[rows firstObject] objectForKey:@"objects"]);
    NSMutableDictionary *read = [NSMutableDictionary dictionaryWithDictionary:json(@"{\"action\":\"read\",\"agent\":true}")];
    [read setObject:source forKey:@"id"];
    CHECK([LNRead(book,read) objectForKey:@"error"]);
    [read setObject:link forKey:@"id"];
    NSDictionary *note = [LNRead(book,read) objectForKey:@"note"];
    NSArray *content = [note objectForKey:@"objects"];
    CHECK([content count]==3 && [[note objectForKey:@"revision"] isEqual:revision(book,link)]);
    CHECK(![[content objectAtIndex:1] objectForKey:@"sourceInk"] && ![[content objectAtIndex:1] objectForKey:@"sourceFrame"]);
    CHECK(![[content objectAtIndex:1] objectForKey:@"points"] && ![[content lastObject] objectForKey:@"png"]);
    CHECK([[objects(book,link) objectAtIndex:1] objectForKey:@"points"] && [[objects(book,link) lastObject] objectForKey:@"png"]);
    NSMutableDictionary *search = [NSMutableDictionary dictionaryWithDictionary:json(@"{\"action\":\"search\",\"agent\":true}")];
    for (NSString *term in [NSArray arrayWithObjects:@"WALK",@"Design",@"Linked selection",nil]) {
        [search setObject:term forKey:@"query"];
        CHECK([[LNRead(book,search) objectForKey:@"notes"] isEqual:rows]);
    }
    [search setObject:@"private idea" forKey:@"query"];
    CHECK([[LNRead(book,search) objectForKey:@"notes"] count]==0);
    [search setObject:@" \n" forKey:@"query"];
    CHECK([LNRead(book,search) objectForKey:@"error"]);
    NSArray *revoked = LNChange(book,link,@"shared",[NSNumber numberWithBool:NO]);
    CHECK([LNRead(revoked,read) objectForKey:@"error"]);
    CHECK([LNRead(LNReissue(book,revoked),read) objectForKey:@"error"]);
    CHECK([LNRead(LNReissue(revoked,book),read) objectForKey:@"note"]);
    NSArray *trashed = LNChange(book,link,@"trash",[NSNumber numberWithBool:YES]);
    CHECK([LNRead(trashed,read) objectForKey:@"error"]);
    CHECK([LNRead(LNReissue(book,trashed),read) objectForKey:@"error"]);
    CHECK([[LNRead(trashed,list) objectForKey:@"notes"] count]==0);
}

static NSArray *propose(NSArray *rows) {
    return LNAdditions([NSDictionary dictionaryWithObjectsAndKeys:@"propose",@"action",rows,@"objects",nil]);
}

static void proposals(void) {
    NSDictionary *shape = json(@"{\"type\":\"check\",\"x\":-8,\"y\":24,\"w\":121,\"h\":32,\"text\":\"Set sail\",\"checked\":true}");
    NSMutableArray *rows = [NSMutableArray array];
    for (unsigned i=0; i<64; i++) [rows addObject:shape];
    NSArray *accepted = propose(rows);
    CHECK([accepted count]==64 && [[NSSet setWithArray:[accepted valueForKey:@"id"]] count]==64);
    CHECK(![shape objectForKey:@"id"]);
    [rows addObject:shape];
    CHECK(!propose(rows) && !propose([NSArray array]) && !propose(nil));
    for (NSDictionary *bad in json(@"[{\"type\":\"script\"},{\"type\":\"rect\"},{\"type\":\"text\"},{\"id\":\"spoof\"},{\"path\":\"somewhere\"},"
            "{\"text\":false},{\"y\":null},{\"x\":100001},{\"w\":\"40\"},{\"checked\":\"yes\"},"
            "{\"x\":true},{\"checked\":2}]")) {
        NSMutableDictionary *row = [NSMutableDictionary dictionaryWithDictionary:shape];
        [row addEntriesFromDictionary:bad];
        CHECK(!propose([NSArray arrayWithObjects:shape,row,nil]));
    }
    NSMutableDictionary *row = [NSMutableDictionary dictionaryWithDictionary:shape];
    [row setObject:[@"a" stringByPaddingToLength:4097 withString:@"a" startingAtIndex:0] forKey:@"text"];
    CHECK(!propose([NSArray arrayWithObject:row]));
    [row setObject:@"Dawn" forKey:@"text"];
    [row setObject:[NSNumber numberWithDouble:NAN] forKey:@"x"];
    CHECK(!propose([NSArray arrayWithObject:row]));
    [row removeObjectForKey:@"x"];
    CHECK(!propose([NSArray arrayWithObject:row]));
    CHECK(!LNAdditions(json(@"{\"action\":\"draft\",\"title\":\" \",\"text\":\"idea\"}")));
    CHECK([LNAdditions(json(@"{\"action\":\"draft\",\"title\":\"Sketch\",\"text\":\"idea\"}")) count]==1);
}

static void sql(NSString *path, const char *statement) {
    sqlite3 *db=NULL;
    CHECK(sqlite3_open_v2([path fileSystemRepresentation],&db,SQLITE_OPEN_READWRITE,NULL)==SQLITE_OK);
    CHECK(sqlite3_exec(db,statement,NULL,NULL,NULL)==SQLITE_OK);
    CHECK(sqlite3_close(db)==SQLITE_OK);
}

static void storage(NSString *folder, NSArray *book) {
    NSString *path = [folder stringByAppendingPathComponent:@"notes/library.sqlite3"];
    NSArray *empty = LNLoad(path);
    CHECK(empty && ![empty count]);
    LNWriter *writer = [[LNWriter alloc] initWithPath:path library:[NSArray array] target:nil];
    [writer save:book];
    CHECK([writer flush]);
    struct stat st;
    CHECK(!stat([[path stringByDeletingLastPathComponent] fileSystemRepresentation], &st) && !(st.st_mode&077));
    CHECK(!stat([path fileSystemRepresentation], &st) && !(st.st_mode&077));
    NSArray *saved = LNLoad(path);
    CHECK([saved isEqual:book]);
    NSString *source = [[saved lastObject] objectForKey:@"id"];
    NSString *link = [[saved objectAtIndex:1] objectForKey:@"id"];
    CHECK([objects(saved,source) firstObject]==[objects(saved,link) firstObject]);
    LNWriter *stale = [[LNWriter alloc] initWithPath:path library:saved target:nil];
    NSArray *next = book;
    for (int i=0; i<30; i++) {
        next = LNChange(next,source,@"title",[NSString stringWithFormat:@"Review %d",i]);
        [writer save:next];
    }
    CHECK([writer flush] && [LNLoad(path) isEqual:next]);
    [stale save:LNChange(saved,source,@"title",@"Stale session")];
    CHECK(![stale flush] && [LNLoad(path) isEqual:next]);
    [stale release];

    // Fail the manifest after a linked object has been deleted. Both tables
    // must roll back. A retry can then use the original revision.
    sql(path,"CREATE TRIGGER fail BEFORE INSERT ON library BEGIN SELECT RAISE(ABORT,'test'); END;");
    NSArray *newBook = LNEdit(next,link,[NSArray array]);
    CHECK([objects(newBook,source) count]==2 && ![objects(newBook,link) count]);
    [writer save:newBook];
    CHECK(![writer flush] && [LNLoad(path) isEqual:next]);
    sql(path,"DROP TRIGGER fail;");
    [writer save:newBook];
    CHECK([writer flush] && [LNLoad(path) isEqual:newBook]);
    [writer release];

    NSString *alias = [folder stringByAppendingPathComponent:@"link.sqlite3"];
    CHECK(!symlink([path fileSystemRepresentation],[alias fileSystemRepresentation]));
    CHECK(!LNLoad(alias));
    LNWriter *redirected = [[LNWriter alloc] initWithPath:alias library:newBook target:nil];
    [redirected save:LNChange(newBook,source,@"title",@"Must not follow a link")];
    CHECK(![redirected flush] && [LNLoad(path) isEqual:newBook]);
    [redirected release];
    sql(path,"DELETE FROM objects;");
    CHECK(!LNLoad(path));
    sql(path,"UPDATE library SET data='[{\"id\":\"test\",\"objects\":[]}]';");
    CHECK(!LNLoad(path));
}

int main(void) {
    NSAutoreleasePool *pool = [NSAutoreleasePool new];
    umask(0077);
    char temp[]="/tmp/lumen-library-XXXXXX";
    CHECK(mkdtemp(temp));
    NSString *folder = [NSString stringWithUTF8String:temp];
    NSArray *book = links();
    connectors();
    sharing(book);
    storage(folder,book);
    proposals();
    CHECK([[NSFileManager defaultManager] removeItemAtPath:folder error:NULL]);
    [pool drain];
    puts("Notes library: linked edits, revisions, permissions, drafts, transaction recovery and conflicts passed.");
    return 0;
}
