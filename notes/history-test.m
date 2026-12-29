// SPDX-License-Identifier: GPL-2.0-or-later
#import "LNHistory.h"
#import "LNLibrary.h"
#include <sys/stat.h>
#include <unistd.h>

#define CHECK(...) do { if (!(__VA_ARGS__)) { fprintf(stderr,"History check failed at line %d\n",__LINE__); exit(1); } } while (0)

static id json(NSString *s) {
    id result=[NSJSONSerialization JSONObjectWithData:[s dataUsingEncoding:NSUTF8StringEncoding] options:0 error:NULL];
    CHECK(result);
    return result;
}
static int sql(NSString *path, const char *query) {
    sqlite3 *db=NULL;
    sqlite3_stmt *s=NULL;
    CHECK(sqlite3_open_v2([path fileSystemRepresentation],&db,SQLITE_OPEN_READWRITE,NULL)==SQLITE_OK);
    CHECK(sqlite3_prepare_v2(db,query,-1,&s,NULL)==SQLITE_OK);
    int rc=sqlite3_step(s);
    CHECK(rc==SQLITE_ROW || rc==SQLITE_DONE);
    int result=rc==SQLITE_ROW ? sqlite3_column_int(s,0) : 0;
    sqlite3_finalize(s);
    sqlite3_close(db);
    return result;
}

static NSDictionary *fixture(void) {
    NSMutableDictionary *note=[[LNBlank(@"Notebook",[NSArray array]) mutableCopy] autorelease];
    [note addEntriesFromDictionary:json(@"{\"shared\":true,\"source\":\"outside\",\"project\":[{\"path\":\"unrelated\"}],"
        "\"capture\":{\"uri\":\"private\"},\"audio\":{\"uri\":\"private\"},\"paper\":\"notebook:document\","
        "\"pages\":3,\"document\":\"pdf\",\"bookmarks\":[2],\"activeLayer\":\"top\","
        "\"layers\":[{\"id\":\"base\",\"hidden\":true},{\"id\":\"top\",\"opacity\":0.5}],"
        "\"objects\":[{\"id\":\"bg\",\"type\":\"image\",\"page\":2,\"locked\":true,\"png\":\"payload\"},"
        "{\"id\":\"a\",\"type\":\"rect\",\"text\":\"Plan\",\"groups\":[\"g\",\"inner\"],\"layer\":\"top\"},"
        "{\"id\":\"b\",\"type\":\"ink\",\"points\":[[1,2],[3,4]],\"groups\":[\"g\"]},"
        "{\"id\":\"c\",\"type\":\"arrow\",\"from\":\"a\",\"to\":\"gone\",\"anchor\":\"b\"}],"
        "\"wikiLinks\":{\"a\":{\"label\":\"outside\"}},\"handwriting\":[{\"ids\":[\"b\"],\"text\":\"Reading\"}]}")];
    return note;
}
static NSDictionary *readCopy(NSString *file, NSString *key, NSNumber *version, NSDictionary *original) {
    NSDictionary *snapshot=LNHistoryRead(file,key,version);
    CHECK(snapshot && !LNHistoryRead(file,@"different",version));
    for (NSString *field in [@"shared source project capture audio trash" componentsSeparatedByString:@" "])
        CHECK(![snapshot objectForKey:field]);
    NSDictionary *copy=LNHistoryPrivateCopy(snapshot);
    CHECK(![[copy objectForKey:@"shared"] boolValue] && ![copy objectForKey:@"source"] && ![copy objectForKey:@"project"]);
    CHECK(![[copy objectForKey:@"id"] isEqual:key] && ![[copy objectForKey:@"revision"] isEqual:[original objectForKey:@"revision"]]);
    for (NSString *field in [@"paper pages document bookmarks layers activeLayer" componentsSeparatedByString:@" "])
        CHECK([[copy objectForKey:field] isEqual:[original objectForKey:field]]);
    NSArray *objects=[copy objectForKey:@"objects"];
    CHECK([objects count]==4);
    NSDictionary *a=[objects objectAtIndex:1], *b=[objects objectAtIndex:2], *c=[objects lastObject];
    CHECK([[a objectForKey:@"layer"] isEqual:@"top"] && [[a objectForKey:@"groups"] count]==2);
    CHECK(![[a objectForKey:@"groups"] containsObject:@"g"]);
    CHECK([[[a objectForKey:@"groups"] firstObject] isEqual:[[b objectForKey:@"groups"] firstObject]]);
    CHECK(!LNFind(objects,@"a") && !LNFind(objects,@"b") && !LNFind(objects,@"bg"));
    CHECK([[a objectForKey:@"id"] isEqual:[c objectForKey:@"from"]] && ![c objectForKey:@"to"]);
    CHECK([[b objectForKey:@"id"] isEqual:[c objectForKey:@"anchor"]]);
    CHECK([[[[copy objectForKey:@"handwriting"] firstObject] objectForKey:@"ids"] containsObject:[b objectForKey:@"id"]]);
    CHECK([[copy objectForKey:@"wikiLinks"] objectForKey:[a objectForKey:@"id"]]);
    CHECK([[[objects firstObject] objectForKey:@"png"] isEqual:@"payload"]);
    return copy;
}

int main(void) {
    NSAutoreleasePool *pool=[NSAutoreleasePool new];
    umask(0077);
    char folder[]="/tmp/notes-history-XXXXXX";
    CHECK(mkdtemp(folder));
    NSString *root=[NSString stringWithUTF8String:folder];
    NSString *file=[root stringByAppendingPathComponent:@"library.sqlite3"];
    NSDictionary *note=fixture(), *untouched=LNBlank(@"Other",[NSArray array]);
    NSString *key=[note objectForKey:@"id"], *other=[untouched objectForKey:@"id"];
    CHECK([LNHistoryList(file,key) isEqual:[NSArray array]] && ![[NSFileManager defaultManager] fileExistsAtPath:file]);
    LNWriter *writer=[[LNWriter alloc] initWithPath:file library:[NSArray array] target:nil];
    NSArray *book=[NSArray arrayWithObjects:note,untouched,nil];
    [writer save:book]; CHECK([writer flush]);
    CHECK(![LNHistoryList(file,key) count] && !LNHistoryName(file,note,@"  "));
    book=LNChange(book,key,@"shared",[NSNumber numberWithBool:NO]);
    [writer save:book]; CHECK([writer flush]);
    CHECK(![LNHistoryList(file,key) count]);
    // Aborting the save rolls back the prior version and its artwork too.
    sql(file,"CREATE TRIGGER refuse BEFORE INSERT ON library BEGIN SELECT RAISE(ABORT,'test'); END;");
    NSArray *next=LNChange(book,key,@"title",@"Next");
    [writer save:next]; CHECK(![writer flush]);
    CHECK([LNLoad(file) isEqual:book] && ![LNHistoryList(file,key) count]);
    CHECK(sql(file,"SELECT count(*) FROM version_art")==0);
    sql(file,"DROP TRIGGER refuse");
    [writer save:next]; CHECK([writer flush]);
    NSArray *rows=LNHistoryList(file,key);
    CHECK([rows count]==1 && ![LNHistoryList(file,other) count]);
    NSNumber *automatic=[[rows firstObject] objectForKey:@"id"];
    CHECK(!LNHistoryName(file,note,@"Stale"));
    CHECK(LNHistoryName(file,LNFind(next,key),@"  Proposal  "));
    CHECK(LNHistoryName(file,LNFind(next,key),@"Proposal"));
    rows=LNHistoryList(file,key);
    CHECK([rows count]==2 && [[[rows firstObject] objectForKey:@"reason"] isEqual:@"Proposal"]);
    CHECK(sql(file,"SELECT count(*) FROM version_art")==4);
    next=LNChange(next,key,@"objects",[NSArray array]);
    [writer save:next]; CHECK([writer flush]);
    next=LNChange(next,key,@"title",@"Later");
    [writer save:next]; CHECK([writer flush]);
    CHECK([LNHistoryList(file,key) count]==2);
    [writer release];

    book=LNLoad(file);
    writer=[[LNWriter alloc] initWithPath:file library:book target:nil];
    NSDictionary *copy=readCopy(file,key,automatic,note);
    NSString *copyKey=[copy objectForKey:@"id"];
    book=[book arrayByAddingObject:copy];
    [writer save:book]; CHECK([writer flush] && [LNLoad(file) isEqual:book]);
    sql(file,"UPDATE versions SET created=created-901 WHERE name IS NULL");
    book=LNChange(book,key,@"objects",json(@"[{\"id\":\"a\",\"type\":\"text\",\"text\":\"Changed\"}]"));
    [writer save:book]; CHECK([writer flush]);
    CHECK([LNHistoryList(file,key) count]==3);
    CHECK([LNFind(LNLoad(file),copyKey) isEqual:copy]);
    NSDictionary *request=[NSDictionary dictionaryWithObjectsAndKeys:@"read",@"action",copyKey,@"id",
        [NSNumber numberWithBool:YES],@"agent",nil];
    CHECK(![[LNRead(book,request) objectForKey:@"ok"] boolValue]);
    CHECK(!LNHistoryClear(file,LNFind(book,key),rows));
    CHECK(LNHistoryName(file,LNFind(book,key),@"New drawing"));
    CHECK(sql(file,"SELECT count(*) FROM version_art")==5);
    CHECK([[[LNHistoryRead(file,key,automatic) objectForKey:@"objects"] objectAtIndex:1] isEqual:[[note objectForKey:@"objects"] objectAtIndex:1]]);
    CHECK(LNHistoryName(file,untouched,@"Blank"));
    CHECK([LNHistoryRead(file,other,[[LNHistoryList(file,other) firstObject] objectForKey:@"id"]) objectForKey:@"objects"]);
    for (int i=0;i<22;i++) {
        NSString *title=[NSString stringWithFormat:@"Revision %d",i];
        book=LNChange(book,key,@"title",title);
        [writer save:book]; CHECK([writer flush]);
        CHECK(LNHistoryName(file,LNFind(book,key),title));
    }
    rows=LNHistoryList(file,key);
    CHECK([rows count]==20 && !LNHistoryRead(file,key,automatic));
    CHECK(sql(file,"SELECT count(*) FROM version_art")==1);
    CHECK(LNHistoryClear(file,LNFind(book,key),rows));
    CHECK(![LNHistoryList(file,key) count] && [LNHistoryList(file,other) count]==1);
    CHECK(sql(file,"SELECT count(*) FROM version_art")==0);
    CHECK([LNLoad(file) isEqual:book]);
    [writer save:[NSArray arrayWithObject:copy]]; CHECK([writer flush]);
    CHECK(![LNHistoryList(file,other) count]);
    [writer release];
    CHECK([[NSFileManager defaultManager] removeItemAtPath:root error:NULL]);
    [pool drain];
    puts("Notes history: transactional milestones, named versions, private recovery, restart and pruning passed.");
    return 0;
}
