// SPDX-License-Identifier: GPL-2.0-or-later
#import "LNLibrary.h"
#import "LNHistory.h"
#include <sqlite3.h>

NSString *LNPath(void) {
    NSDictionary *env = [[NSProcessInfo processInfo] environment];
    NSString *root = [env objectForKey:@"XDG_DATA_HOME"];
    if (![root isAbsolutePath]) root = [([env objectForKey:@"HOME"] ?: NSHomeDirectory())
        stringByAppendingPathComponent:@".local/share"];
    return [root stringByAppendingPathComponent:@"lumenstep/notes/library.sqlite3"];
}

static BOOL execSQL(sqlite3 *db, const char *sql) {
    return sqlite3_exec(db,sql,NULL,NULL,NULL) == SQLITE_OK;
}
static sqlite3 *openDB(NSString *path, BOOL create) {
    sqlite3 *db = NULL;
    int flags = SQLITE_OPEN_READWRITE | SQLITE_OPEN_NOFOLLOW;
    if (create) {
        if (![[NSFileManager defaultManager] createDirectoryAtPath:[path stringByDeletingLastPathComponent]
            withIntermediateDirectories:YES attributes:[NSDictionary dictionaryWithObject:
                [NSNumber numberWithInt:0700] forKey:NSFilePosixPermissions] error:NULL]) return NULL;
        flags |= SQLITE_OPEN_CREATE;
    }
    if (sqlite3_open_v2([path fileSystemRepresentation],&db,flags,NULL) != SQLITE_OK) {
        sqlite3_close(db);
        return NULL;
    }
    sqlite3_busy_timeout(db,1000);
    return db;
}
static id decode(sqlite3_stmt *s, int col) {
    NSData *d = [NSData dataWithBytes:sqlite3_column_blob(s,col) length:sqlite3_column_bytes(s,col)];
    return [NSJSONSerialization JSONObjectWithData:d options:0 error:NULL];
}
// Read membership and geometry in one snapshot. A missing object or an
// unreadable manifest is a failed open, never a blank, writable replacement.
NSArray *LNLoad(NSString *path) {
    if (![[NSFileManager defaultManager] fileExistsAtPath:path]) return [NSArray array];
    sqlite3 *db = openDB(path,NO);
    if (!db) return nil;
    sqlite3_stmt *s = NULL;
    NSMutableArray *notes = [NSMutableArray array];
    NSMutableDictionary *objects = [NSMutableDictionary dictionary];
    BOOL ok = execSQL(db,"BEGIN") &&
        sqlite3_prepare_v2(db,"SELECT data FROM objects",-1,&s,NULL)==SQLITE_OK;
    int rc = 0;
    while (ok && (rc=sqlite3_step(s))==SQLITE_ROW) {
        id obj = decode(s,0);
        if (![obj isKindOfClass:[NSDictionary class]] || ![obj objectForKey:@"id"]) { ok=NO; break; }
        [objects setObject:obj forKey:[obj objectForKey:@"id"]];
    }
    sqlite3_finalize(s); s = NULL;
    ok = ok && rc==SQLITE_DONE && sqlite3_prepare_v2(db,"SELECT data FROM library",-1,&s,NULL)==SQLITE_OK
        && sqlite3_step(s)==SQLITE_ROW;
    NSArray *rows = ok ? decode(s,0) : nil;
    ok = [rows isKindOfClass:[NSArray class]];
    if (ok) for (NSDictionary *n in rows) {
        if (![n isKindOfClass:[NSDictionary class]] ||
            ![[n objectForKey:@"id"] isKindOfClass:[NSString class]] ||
            ![[n objectForKey:@"revision"] isKindOfClass:[NSString class]] ||
            ![[n objectForKey:@"title"] isKindOfClass:[NSString class]] ||
            ![[n objectForKey:@"collections"] isKindOfClass:[NSArray class]] ||
            ![[n objectForKey:@"objects"] isKindOfClass:[NSArray class]]) { ok=NO; break; }
        NSMutableDictionary *note = [NSMutableDictionary dictionaryWithDictionary:n];
        NSMutableArray *contents = [NSMutableArray array];
        for (NSString *key in [n objectForKey:@"objects"]) {
            id obj = [objects objectForKey:key];
            if (!obj) { ok=NO; break; }
            [contents addObject:obj];
        }
        if (!ok) break;
        [note setObject:contents forKey:@"objects"];
        [notes addObject:note];
    }
    sqlite3_finalize(s);
    sqlite3_close(db);
    return ok ? notes : nil;
}

static BOOL writeRow(sqlite3_stmt *s, NSString *key, id value) {
    sqlite3_reset(s);
    if (sqlite3_bind_text(s,1,[key UTF8String],-1,SQLITE_TRANSIENT)!=SQLITE_OK) return NO;
    if (value) {
        NSData *bytes = [NSJSONSerialization dataWithJSONObject:value options:0 error:NULL];
        if (!bytes || sqlite3_bind_blob(s,2,[bytes bytes],(int)[bytes length],SQLITE_TRANSIENT)!=SQLITE_OK) return NO;
    }
    return sqlite3_step(s)==SQLITE_DONE;
}
// Only changed strokes/images are serialized. A link and its source commit
// atomically. Never replay a stale snapshot over another session's save.
static BOOL persist(NSString *path, NSArray *previous, NSArray *notes) {
    NSMutableDictionary *old = [NSMutableDictionary dictionary];
    for (NSDictionary *n in previous) for (NSDictionary *o in [n objectForKey:@"objects"])
        [old setObject:o forKey:[o objectForKey:@"id"]];
    sqlite3 *db = openDB(path,YES);
    if (!db) return NO;
    sqlite3_stmt *put=NULL,*del=NULL,*manifest=NULL,*check=NULL;
    BOOL ok = execSQL(db,"PRAGMA foreign_keys=ON; BEGIN IMMEDIATE;"
        "CREATE TABLE IF NOT EXISTS objects (id TEXT PRIMARY KEY, data BLOB NOT NULL);"
        "CREATE TABLE IF NOT EXISTS library (id TEXT PRIMARY KEY, data BLOB NOT NULL);")
        && sqlite3_prepare_v2(db,"SELECT data FROM library",-1,&check,NULL)==SQLITE_OK;
    if (ok) {
        int rc = sqlite3_step(check);
        NSArray *disk = rc==SQLITE_ROW ? decode(check,0) : nil;
        ok = (rc==SQLITE_DONE && ![previous count]) ||
            ([disk isKindOfClass:[NSArray class]] &&
            [[disk valueForKey:@"revision"] isEqual:[previous valueForKey:@"revision"]]);
    }
    sqlite3_finalize(check);
    ok = ok && LNHistoryPreserve(db,previous,notes)
        && sqlite3_prepare_v2(db,"REPLACE INTO objects VALUES (?,?)",-1,&put,NULL)==SQLITE_OK
        && sqlite3_prepare_v2(db,"DELETE FROM objects WHERE id=?",-1,&del,NULL)==SQLITE_OK
        && sqlite3_prepare_v2(db,"REPLACE INTO library VALUES (?,?)",-1,&manifest,NULL)==SQLITE_OK;
    NSMutableArray *rows = [NSMutableArray array];
    NSMutableSet *seen = [NSMutableSet set];
    for (NSDictionary *n in notes) {
        if (!ok) break;
        NSMutableArray *keys = [NSMutableArray array];
        for (NSDictionary *obj in [n objectForKey:@"objects"]) {
            NSString *key = [obj objectForKey:@"id"];
            [keys addObject:key];
            if ([seen containsObject:key]) continue;
            [seen addObject:key];
            if ([old objectForKey:key]!=obj && !writeRow(put,key,obj)) { ok=NO; break; }
            [old removeObjectForKey:key];
        }
        NSMutableDictionary *row = [NSMutableDictionary dictionaryWithDictionary:n];
        [row setObject:keys forKey:@"objects"];
        [rows addObject:row];
    }
    if (ok) for (NSString *key in old) if (!writeRow(del,key,nil)) { ok=NO; break; }
    ok = ok && writeRow(manifest,@"notes",rows);
    sqlite3_finalize(put); sqlite3_finalize(del); sqlite3_finalize(manifest);
    ok = ok && execSQL(db,"COMMIT");
    sqlite3_close(db);
    return ok;
}

@implementation LNWriter
- (id)initWithPath:(NSString *)file library:(NSArray *)library target:(id)owner {
    if ((self=[super init])) {
        path=[file copy]; saved=[library retain]; gate=[NSCondition new]; target=owner;
    }
    return self;
}
- (void)dealloc { [path release]; [saved release]; [gate release]; [pending release]; [super dealloc]; }
- (void)drain {
    for (;;) {
        NSAutoreleasePool *pool = [NSAutoreleasePool new];
        [gate lock];
        NSArray *next = pending; pending=nil;
        [gate unlock];
        BOOL ok = NO;
        @try { ok = persist(path,saved,next); }
        @catch (NSException *e) { ok=NO; }
        [gate lock];
        if (ok) { [saved release]; saved=next; } else [next release];
        if (failed==ok) [target performSelectorOnMainThread:@selector(saveStatus:)
            withObject:[NSNumber numberWithBool:ok] waitUntilDone:NO];
        failed=!ok;
        BOOL more = pending!=nil;
        if (!more) { writing=NO; [gate broadcast]; }
        [gate unlock];
        [pool drain];
        if (!more) return;
    }
}
- (void)save:(NSArray *)library {
    [gate lock];
    [pending release]; pending=[library retain];
    if (!writing) { writing=YES; [NSThread detachNewThreadSelector:@selector(drain) toTarget:self withObject:nil]; }
    [gate unlock];
}
- (BOOL)flush {
    [gate lock];
    while (writing) [gate wait];
    BOOL ok = !failed;
    [gate unlock];
    return ok;
}
@end
