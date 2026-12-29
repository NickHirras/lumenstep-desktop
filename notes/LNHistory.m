// SPDX-License-Identifier: GPL-2.0-or-later
#import "LNHistory.h"
#import "LNLibrary.h"
#include <errno.h>
#include <sys/stat.h>

// Like LMVersions, retain the latest twenty and take the first changed
// automatic save every fifteen minutes. A notebook includes all its pages.
enum { HistoryLimit = 20, HistoryInterval = 15 * 60 };

static BOOL execute(sqlite3 *db, const char *sql) {
    return sqlite3_exec(db,sql,NULL,NULL,NULL)==SQLITE_OK;
}
static sqlite3_stmt *query(sqlite3 *db, const char *sql, NSString *key) {
    sqlite3_stmt *s=NULL;
    if (sqlite3_prepare_v2(db,sql,-1,&s,NULL)==SQLITE_OK &&
        (!key || sqlite3_bind_text(s,1,[key UTF8String],-1,SQLITE_TRANSIENT)==SQLITE_OK)) return s;
    sqlite3_finalize(s);
    return NULL;
}
static BOOL changed(sqlite3_stmt *s) {
    BOOL ok=s && sqlite3_step(s)==SQLITE_DONE;
    sqlite3_finalize(s);
    return ok;
}
static id json(sqlite3_stmt *s, int column) {
    const void *bytes=sqlite3_column_blob(s,column);
    if (!bytes) return nil;
    NSData *data=[NSData dataWithBytesNoCopy:(void *)bytes length:sqlite3_column_bytes(s,column) freeWhenDone:NO];
    return [NSJSONSerialization JSONObjectWithData:data options:0 error:NULL];
}
static NSString *text(sqlite3_stmt *s, int col) {
    const unsigned char *value=sqlite3_column_text(s,col);
    return value ? [NSString stringWithUTF8String:(const char *)value] : nil;
}

// One immutable blob per distinct state of a stroke or imported page, shared
// by linked notes and successive versions. Membership carries the draw order.
// Foreign keys are local to the Notes database, enabled by both writers.
static BOOL schema(sqlite3 *db) {
    return execute(db,
        "CREATE TABLE IF NOT EXISTS versions (seq INTEGER PRIMARY KEY AUTOINCREMENT,"
        " note TEXT NOT NULL, revision TEXT NOT NULL, created REAL NOT NULL, name TEXT, metadata BLOB NOT NULL);"
        "CREATE INDEX IF NOT EXISTS versions_note ON versions(note,seq);"
        "CREATE TABLE IF NOT EXISTS version_art (id INTEGER PRIMARY KEY, item TEXT NOT NULL, data BLOB NOT NULL);"
        "CREATE INDEX IF NOT EXISTS version_item ON version_art(item);"
        "CREATE TABLE IF NOT EXISTS version_members (version INTEGER REFERENCES versions(seq) ON DELETE CASCADE,"
        " position INTEGER, art INTEGER NOT NULL REFERENCES version_art(id), PRIMARY KEY(version,position));"
        "CREATE INDEX IF NOT EXISTS version_usage ON version_members(art);"
        "CREATE TRIGGER IF NOT EXISTS release_art AFTER DELETE ON version_members BEGIN"
        " DELETE FROM version_art WHERE id=OLD.art AND NOT EXISTS"
        " (SELECT 1 FROM version_members WHERE art=OLD.art); END;");
}

// Only the drawing and its own indexes. Shared, source, project, account,
// capture provenance and external recording access never enter a version.
static NSDictionary *metadata(NSDictionary *note) {
    NSMutableDictionary *out=[NSMutableDictionary dictionary];
    for (NSString *key in [@"title paper pages bookmarks document layers activeLayer handwriting wikiLinks"
            componentsSeparatedByString:@" "]) {
        id value=[note objectForKey:key];
        if (value) [out setObject:value forKey:key];
    }
    return out;
}

static BOOL preserve(sqlite3 *db, NSDictionary *note, NSString *name) {
    NSString *key=[note objectForKey:@"id"], *revision=[note objectForKey:@"revision"];
    NSTimeInterval now=[[NSDate date] timeIntervalSince1970];
    sqlite3_stmt *s=query(db,"SELECT revision,name,(SELECT max(created) FROM versions WHERE note=?1 AND name IS NULL)"
        " FROM versions WHERE note=?1 ORDER BY seq DESC LIMIT 1",key);
    if (!s) return NO;
    int rc=sqlite3_step(s);
    BOOL same=rc==SQLITE_ROW && [revision isEqual:text(s,0)];
    double age=rc==SQLITE_ROW ? now-sqlite3_column_double(s,2) : HistoryInterval;
    BOOL skip=name ? (same && [name isEqual:text(s,1)]) : (same || (age>=0 && age<HistoryInterval));
    sqlite3_finalize(s);
    if (rc!=SQLITE_ROW && rc!=SQLITE_DONE) return NO;
    if (skip) return YES;

    NSArray *objects=[note objectForKey:@"objects"];
    NSMutableDictionary *row=[[metadata(note) mutableCopy] autorelease];
    [row setObject:[objects valueForKey:@"id"] forKey:@"objects"];
    NSData *bytes=[NSJSONSerialization dataWithJSONObject:row options:0 error:NULL];
    if (!bytes) return NO;
    s=query(db,"INSERT INTO versions(note,revision,created,name,metadata) VALUES(?,?,?,?,?)",key);
    if (!s) return NO;
    sqlite3_bind_text(s,2,[revision UTF8String],-1,SQLITE_TRANSIENT);
    sqlite3_bind_double(s,3,now);
    if (name && sqlite3_bind_text(s,4,[name UTF8String],-1,SQLITE_TRANSIENT)!=SQLITE_OK) {
        sqlite3_finalize(s); return NO;
    }
    sqlite3_bind_blob64(s,5,[bytes bytes],[bytes length],SQLITE_TRANSIENT);
    if (!changed(s)) return NO;
    sqlite3_int64 version=sqlite3_last_insert_rowid(db);
    // Copy the bytes of the durable revision directly inside SQLite. Never
    // decode or re-encode a notebook of imported pages just to checkpoint it.
    s=query(db,"INSERT INTO version_art(item,data) SELECT o.id,o.data FROM versions v,"
        " json_each(CAST(v.metadata AS TEXT),'$.objects') j JOIN objects o ON o.id=j.value"
        " WHERE v.seq=? AND NOT EXISTS (SELECT 1 FROM version_art a WHERE a.item=o.id AND a.data=o.data)",nil);
    if (!s) return NO;
    sqlite3_bind_int64(s,1,version);
    if (!changed(s)) return NO;
    s=query(db,"INSERT INTO version_members(version,position,art) SELECT v.seq,j.key,a.id FROM versions v,"
        " json_each(CAST(v.metadata AS TEXT),'$.objects') j JOIN objects o ON o.id=j.value"
        " JOIN version_art a ON a.item=o.id AND a.data=o.data WHERE v.seq=?",nil);
    if (!s) return NO;
    sqlite3_bind_int64(s,1,version);
    if (!changed(s) || (NSUInteger)sqlite3_changes(db)!=[objects count]) return NO;
    s=query(db,"DELETE FROM versions WHERE seq IN (SELECT seq FROM versions WHERE note=?"
        " ORDER BY seq DESC LIMIT -1 OFFSET ?)",key);
    if (!s) return NO;
    sqlite3_bind_int(s,2,HistoryLimit);
    return changed(s);
}

BOOL LNHistoryPreserve(sqlite3 *db, NSArray *previous, NSArray *next) {
    if (!schema(db)) return NO;
    NSMutableDictionary *byID=[NSMutableDictionary dictionaryWithCapacity:[next count]];
    for (NSDictionary *note in next) [byID setObject:note forKey:[note objectForKey:@"id"]];
    for (NSDictionary *note in previous) {
        NSString *key=[note objectForKey:@"id"];
        NSDictionary *replacement=[byID objectForKey:key];
        if (!replacement) {
            if (!changed(query(db,"DELETE FROM versions WHERE note=?",key))) return NO;
        } else if (replacement!=note && ![note objectForKey:@"trash"] &&
            (![[note objectForKey:@"objects"] isEqual:[replacement objectForKey:@"objects"]] ||
             ![metadata(note) isEqual:metadata(replacement)]) && !preserve(db,note,nil)) return NO;
    }
    return YES;
}

static sqlite3 *openHistory(NSString *path, BOOL writing) {
    sqlite3 *db=NULL;
    int flags=writing ? SQLITE_OPEN_READWRITE : SQLITE_OPEN_READONLY;
    if (sqlite3_open_v2([path fileSystemRepresentation],&db,flags|SQLITE_OPEN_NOFOLLOW,NULL)!=SQLITE_OK) {
        sqlite3_close(db); return NULL;
    }
    sqlite3_busy_timeout(db,1000);
    if (writing && !execute(db,"PRAGMA foreign_keys=ON; BEGIN IMMEDIATE")) {
        sqlite3_close(db); return NULL;
    }
    return db;
}

static NSArray *entriesFor(sqlite3 *db, NSString *key) {
    sqlite3_stmt *s=query(db,"SELECT seq,created,name FROM versions WHERE note=? ORDER BY seq DESC",key);
    if (!s) return nil;
    NSMutableArray *rows=[NSMutableArray array];
    int rc;
    while ((rc=sqlite3_step(s))==SQLITE_ROW) {
        [rows addObject:[NSDictionary dictionaryWithObjectsAndKeys:
            [NSNumber numberWithLongLong:sqlite3_column_int64(s,0)],@"id",
            [NSDate dateWithTimeIntervalSince1970:sqlite3_column_double(s,1)],@"date",
            text(s,2) ?: @"Automatic",@"reason",nil]];
    }
    sqlite3_finalize(s);
    return rc==SQLITE_DONE ? [NSArray arrayWithArray:rows] : nil;
}

NSArray *LNHistoryList(NSString *path, NSString *key) {
    // An untouched sheet and a pre-history library both have empty history.
    // Looking at either must not create a database or save the blank note.
    struct stat st;
    if (lstat([path fileSystemRepresentation],&st)<0 && errno==ENOENT) return [NSArray array];
    sqlite3 *db=openHistory(path,NO);
    if (!db) return nil;
    sqlite3_stmt *s=query(db,"SELECT 1 FROM sqlite_schema WHERE type='table' AND name='versions'",nil);
    int rc=s ? sqlite3_step(s) : SQLITE_ERROR;
    NSArray *rows=rc==SQLITE_ROW ? entriesFor(db,key) : rc==SQLITE_DONE ? [NSArray array] : nil;
    sqlite3_finalize(s);
    sqlite3_close(db);
    return rows;
}

static BOOL updateHistory(NSString *path, NSDictionary *note, NSString *name, NSArray *reviewed) {
    sqlite3 *db=openHistory(path,YES);
    if (!db) return NO;
    NSString *key=[note objectForKey:@"id"];
    sqlite3_stmt *s=query(db,"SELECT json_extract(j.value,'$.revision') FROM library,"
        " json_each(CAST(library.data AS TEXT)) j WHERE json_extract(j.value,'$.id')=?"
        " AND json_extract(j.value,'$.trash') IS NULL",key);
    BOOL ok=s && sqlite3_step(s)==SQLITE_ROW && [[note objectForKey:@"revision"] isEqual:text(s,0)];
    sqlite3_finalize(s);
    if (ok && !LNLocked()) {
        if (name) ok=preserve(db,note,name);
        else ok=[reviewed isEqual:entriesFor(db,key)] && changed(query(db,"DELETE FROM versions WHERE note=?",key));
        ok=ok && execute(db,"COMMIT");
    } else ok=NO;
    sqlite3_close(db);
    return ok;
}

BOOL LNHistoryName(NSString *path, NSDictionary *note, NSString *name) {
    name=[name stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    if (![name length] || [name length]>80 ||
        [name rangeOfCharacterFromSet:[NSCharacterSet controlCharacterSet]].length) return NO;
    return updateHistory(path,note,name,nil);
}
BOOL LNHistoryClear(NSString *path, NSDictionary *note, NSArray *entries) {
    return [entries count] && updateHistory(path,note,nil,entries);
}

NSDictionary *LNHistoryRead(NSString *path, NSString *key, NSNumber *version) {
    sqlite3 *db=openHistory(path,NO);
    if (!db) return nil;
    // Send the manifest just once, even with thousands of strokes.
    sqlite3_stmt *s=query(db,"SELECT CASE WHEN coalesce(m.position,0)=0 THEN v.metadata END,a.data"
        " FROM versions v LEFT JOIN version_members m"
        " ON m.version=v.seq LEFT JOIN version_art a ON a.id=m.art WHERE v.note=? AND v.seq=?"
        " ORDER BY m.position",key);
    if (s) sqlite3_bind_int64(s,2,[version longLongValue]);
    int rc=s ? sqlite3_step(s) : SQLITE_ERROR;
    id row=rc==SQLITE_ROW ? json(s,0) : nil;
    BOOL ok=[row isKindOfClass:[NSDictionary class]] &&
        [[row objectForKey:@"objects"] isKindOfClass:[NSArray class]] &&
        [[row objectForKey:@"title"] isKindOfClass:[NSString class]] &&
        [[row objectForKey:@"paper"] isKindOfClass:[NSString class]];
    NSArray *ids=ok ? [row objectForKey:@"objects"] : nil;
    NSMutableArray *objects=[NSMutableArray array];
    while (ok && rc==SQLITE_ROW) {
        if ([ids count]) {
            id obj=json(s,1);
            ok=[objects count]<[ids count] && [obj isKindOfClass:[NSDictionary class]] &&
                [[obj objectForKey:@"id"] isKindOfClass:[NSString class]] &&
                [[obj objectForKey:@"id"] isEqual:[ids objectAtIndex:[objects count]]];
            if (ok) [objects addObject:obj];
        }
        rc=sqlite3_step(s);
    }
    sqlite3_finalize(s);
    sqlite3_close(db);
    if (!ok || rc!=SQLITE_DONE || [objects count]!=[ids count]) return nil;
    NSMutableDictionary *snapshot=[[metadata(row) mutableCopy] autorelease];
    [snapshot setObject:[NSArray arrayWithArray:objects] forKey:@"objects"];
    return [NSDictionary dictionaryWithDictionary:snapshot];
}

NSDictionary *LNHistoryPrivateCopy(NSDictionary *snapshot) {
    if (!snapshot) return nil;
    NSMutableDictionary *note=[[metadata(snapshot) mutableCopy] autorelease];
    NSString *title=[@"Recovered — " stringByAppendingString:[snapshot objectForKey:@"title"]];
    [note addEntriesFromDictionary:LNBlank(title,[NSArray arrayWithObject:@"Inbox"])];
    [note setObject:[snapshot objectForKey:@"paper"] forKey:@"paper"];
    // Objects have library-wide IDs. Reusing even one would splice the
    // recovered drawing into the original on the next save and restart.
    NSMutableDictionary *ids=[NSMutableDictionary dictionary];
    for (NSDictionary *item in [snapshot objectForKey:@"objects"]) [ids setObject:LNID() forKey:[item objectForKey:@"id"]];
    NSMutableArray *objects=[NSMutableArray array];
    NSMutableDictionary *links=[NSMutableDictionary dictionary], *groups=[NSMutableDictionary dictionary];
    NSArray *edges=[NSArray arrayWithObjects:@"from",@"to",@"anchor",nil];
    for (NSDictionary *item in [snapshot objectForKey:@"objects"]) {
        NSMutableDictionary *copy=[[item mutableCopy] autorelease];
        NSString *key=[item objectForKey:@"id"], *fresh=[ids objectForKey:key];
        [copy setObject:fresh forKey:@"id"];
        for (NSString *field in edges) {
            NSString *old=[item objectForKey:field];
            if (!old) continue;
            NSString *value=[ids objectForKey:old];
            if (value) [copy setObject:value forKey:field]; else [copy removeObjectForKey:field];
        }
        if ([[item objectForKey:@"groups"] count]) {
            NSMutableArray *chain=[NSMutableArray array];
            for (NSString *group in [item objectForKey:@"groups"]) {
                if (![groups objectForKey:group]) [groups setObject:LNID() forKey:group];
                [chain addObject:[groups objectForKey:group]];
            }
            [copy setObject:[NSArray arrayWithArray:chain] forKey:@"groups"];
        }
        id binding=[[snapshot objectForKey:@"wikiLinks"] objectForKey:key];
        if (binding) [links setObject:binding forKey:fresh];
        [objects addObject:[NSDictionary dictionaryWithDictionary:copy]];
    }
    [note setObject:[NSArray arrayWithArray:objects] forKey:@"objects"];
    if ([snapshot objectForKey:@"wikiLinks"]) [note setObject:links forKey:@"wikiLinks"];
    NSMutableArray *readings=[NSMutableArray array];
    for (NSDictionary *reading in [snapshot objectForKey:@"handwriting"]) {
        NSMutableArray *keys=[NSMutableArray array];
        for (NSString *key in [reading objectForKey:@"ids"]) if ([ids objectForKey:key]) [keys addObject:[ids objectForKey:key]];
        if ([keys count] && [keys count]==[[reading objectForKey:@"ids"] count]) {
            NSMutableDictionary *copy=[[reading mutableCopy] autorelease];
            [copy setObject:keys forKey:@"ids"];
            [readings addObject:copy];
        }
    }
    if ([snapshot objectForKey:@"handwriting"]) [note setObject:readings forKey:@"handwriting"];
    return [NSDictionary dictionaryWithDictionary:note];
}
