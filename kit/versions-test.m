// SPDX-License-Identifier: LGPL-2.1-or-later
#import <LumenStep/LumenVersions.inc>
#include <assert.h>
#include <signal.h>
#include <sys/resource.h>
#include <sys/wait.h>

static NSTimeInterval clockSeconds = 800000000;
@interface TestVersions : LMVersions
@end
@implementation TestVersions
- (NSDate *)now { return [NSDate dateWithTimeIntervalSinceReferenceDate:clockSeconds]; }
@end

static NSDictionary *Snapshot(int number)
{
    return [NSDictionary dictionaryWithObjectsAndKeys:
        [NSNumber numberWithInt:number], @"number", @"Hi ☀️\n", @"text",
        [NSData dataWithBytes:"\0\1" length:2], @"bytes", nil];
}

static BOOL Save(LMVersions *store, NSString *key, int number, BOOL automatic, NSString **error)
{
    return [store preserve:Snapshot(number) forKey:key reason:automatic ? @"Automatic" : @"Save"
                 automatic:automatic error:error];
}

static NSArray *Rows(LMVersions *store, NSString *key)
{
    NSString *error = @"old";
    NSArray *rows = [store versionsFor:key error:&error];
    assert(rows && !error);
    return rows;
}

static void AssertPrivate(NSString *path, mode_t expected)
{
    struct stat st;
    assert(!lstat([path fileSystemRepresentation], &st));
    assert((st.st_mode & (S_IFMT | 0777)) == expected);
}

static void TestFileIdentity(NSString *root)
{
    NSString *path = @"/home/sample/notes/🍏.md";
    LMVersions *store = [[[LMVersions alloc] initAt:root] autorelease];
    NSString *key = [store keyForPath:path fingerprint:@"original" error:NULL];
    assert(key && Save(store, key, 1, NO, NULL));
    assert([store bindKey:key toPath:path fingerprint:@"replacement" error:NULL]);
    store = [[[LMVersions alloc] initAt:root] autorelease];
    assert([[store keyForPath:path fingerprint:@"replacement" error:NULL] isEqual:key]);
    NSString *other = [store keyForPath:path fingerprint:@"reused" error:NULL];
    assert(other && ![other isEqual:key] && ![Rows(store, other) count]);
    assert([[store keyForPath:path fingerprint:@"replacement" error:NULL] isEqual:key]);
    assert([Rows(store, key) count] == 1);
}

static void TestMilestones(NSString *root)
{
    LMVersions *store = [[[TestVersions alloc] initAt:root] autorelease];
    NSString *key = @"/some/../opaque/文";
    assert(![Rows(store, key) count]);
    assert(Save(store, key, 1, YES, NULL));
    NSArray *first = Rows(store, key);
    NSDictionary *row = [first firstObject];
    assert([row count] == 3 && [[row objectForKey:@"reason"] isEqual:@"Automatic"] &&
           [[row objectForKey:@"date"] timeIntervalSinceReferenceDate] == clockSeconds);
    assert(Save(store, key, 1, NO, NULL));
    assert([first isEqual:Rows(store, key)]);
    assert(Save(store, key, 2, NO, NULL));
    store = [[[TestVersions alloc] initAt:root] autorelease];
    clockSeconds += 899;
    assert(Save(store, key, 3, YES, NULL));
    assert([Rows(store, key) count] == 2);
    clockSeconds++;
    assert(Save(store, key, 4, YES, NULL));
    NSArray *current = Rows(store, key);
    assert([current count] == 3);
    NSString *error = nil;
    assert(![store clear:key matching:first error:&error] && error);
    assert([current isEqual:Rows(store, key)]);
    assert([store clear:key matching:current error:&error] && !error);
    assert(![store contentsFor:key version:[row objectForKey:@"id"] error:&error] && error);
    assert([store clear:key error:NULL] && ![Rows(store, key) count]);
}

static void TestRetention(NSString *root)
{
    LMVersions *store = [[[LMVersions alloc] initAt:root] autorelease];
    NSString *key = @"../../drafts";
    assert(Save(store, key, 0, NO, NULL));
    NSString *old = [[Rows(store, key) firstObject] objectForKey:@"id"];
    for (int i = 1; i <= 22; i++) assert(Save(store, key, i, NO, NULL));
    NSArray *rows = Rows(store, key);
    assert([rows count] == 20 && ![store contentsFor:key version:old error:NULL]);
    NSString *folder = [root stringByAppendingPathComponent:LMVName(key)];
    AssertPrivate(root, S_IFDIR | 0700);
    AssertPrivate(folder, S_IFDIR | 0700);
    NSFileManager *fm = [NSFileManager defaultManager];
    NSArray *files = [fm contentsOfDirectoryAtPath:folder error:NULL];
    assert([files count] == 21);
    for (NSString *name in files)
        AssertPrivate([folder stringByAppendingPathComponent:name], S_IFREG | 0600);

    // Let the new payload fit, then force a short write of the larger index.
    struct stat st;
    NSString *head = [folder stringByAppendingPathComponent:[[rows firstObject] objectForKey:@"id"]];
    NSString *index = [folder stringByAppendingPathComponent:@"Index"];
    assert(!stat([head fileSystemRepresentation], &st) && st.st_size < 512);
    assert(!stat([index fileSystemRepresentation], &st) && st.st_size > 512);
    struct rlimit limit;
    assert(!getrlimit(RLIMIT_FSIZE, &limit));
    struct rlimit small = { 512, limit.rlim_max };
    signal(SIGXFSZ, SIG_IGN);
    assert(!setrlimit(RLIMIT_FSIZE, &small));
    NSString *error = nil;
    assert(!Save(store, key, 23, NO, &error) && error);
    assert(!setrlimit(RLIMIT_FSIZE, &limit));
    assert([[fm contentsOfDirectoryAtPath:folder error:NULL] count] == 21);
    NSDictionary *invalid = [NSDictionary dictionaryWithObject:[NSSet set] forKey:@"unsupported"];
    assert(![store preserve:invalid forKey:key reason:@"Save" automatic:NO error:&error] && error);
    store = [[[LMVersions alloc] initAt:root] autorelease];
    assert([rows isEqual:Rows(store, key)]);
    int expected = 22;
    for (NSDictionary *row in rows) {
        NSString *identifier = [row objectForKey:@"id"];
        assert([[store contentsFor:key version:identifier error:NULL] isEqual:Snapshot(expected--)]);
        assert(![store contentsFor:@"unrelated" version:identifier error:NULL]);
    }
    assert(Save(store, key, 23, NO, NULL));
    assert([[fm contentsOfDirectoryAtPath:folder error:NULL] count] == 21);
    assert([store clear:key error:NULL]);
    assert(![[fm contentsOfDirectoryAtPath:folder error:NULL] count]);
}

static void TestFailure(NSString *root)
{
    NSString *key = @"private", *error = nil;
    LMVersions *store = [[[LMVersions alloc] initAt:root] autorelease];
    NSString *link = [root stringByAppendingPathComponent:@"link"];
    assert(!symlink([root fileSystemRepresentation], [link fileSystemRepresentation]));
    LMVersions *unsafe = [[[LMVersions alloc] initAt:link] autorelease];
    assert(!Save(unsafe, key, 1, NO, &error) && error);
    assert(![unsafe versionsFor:key error:&error] && error);
    assert(!chmod([root fileSystemRepresentation], 0755));
    assert(!Save(store, key, 1, NO, &error) && error);
    assert(!chmod([root fileSystemRepresentation], 0700));
    assert(Save(store, key, 1, NO, &error) && !error);
    NSString *folder = [root stringByAppendingPathComponent:LMVName(key)];
    NSString *identifier = [[Rows(store, key) firstObject] objectForKey:@"id"];
    NSString *snapshot = [folder stringByAppendingPathComponent:identifier];
    NSMutableData *bytes = [NSMutableData dataWithContentsOfFile:snapshot];
    ((unsigned char *)[bytes mutableBytes])[0] ^= 1;
    assert([bytes writeToFile:snapshot atomically:NO]);
    assert(![store contentsFor:key version:identifier error:&error] && error);
    assert(!Save(store, key, 2, NO, &error) && error);
    assert([Rows(store, key) count] == 1);
    NSString *index = [folder stringByAppendingPathComponent:@"Index"];
    NSData *bad = [@"corrupted" dataUsingEncoding:NSUTF8StringEncoding];
    assert([bad writeToFile:index atomically:NO]);
    assert(![store versionsFor:key error:&error] && error);
    assert(!Save(store, key, 2, NO, &error) && error);
    assert(![store clear:key error:&error] && error);
    assert([bad isEqual:[NSData dataWithContentsOfFile:index]]);
}

static void TestConcurrent(NSString *root)
{
    NSString *key = @"shared";
    LMVersions *store = [[[LMVersions alloc] initAt:root] autorelease];
    pid_t child = fork();
    assert(child >= 0);
    for (int i = 0; i < 10; i++) assert(Save(store, key, i + (child ? 10 : 0), NO, NULL));
    if (!child) _exit(0);
    int status;
    assert(waitpid(child, &status, 0) == child && WIFEXITED(status) && !WEXITSTATUS(status));
    NSMutableSet *seen = [NSMutableSet set];
    for (NSDictionary *row in Rows(store, key))
        [seen addObject:[store contentsFor:key version:[row objectForKey:@"id"] error:NULL]];
    assert([seen count] == 20);
}

static void MakeSnap(NSString *base, NSString *histDir, NSString *outsidePath,
                     NSString *snapID, NSTimeInterval epoch, NSString *kind, NSString *label,
                     NSString *source, NSString *driveName, NSData *bytes,
                     BOOL symlinkLeaf, BOOL symlinkDir, BOOL badMetaID)
{
    NSFileManager *fm = [NSFileManager defaultManager];
    NSDictionary *priv = [NSDictionary dictionaryWithObject:[NSNumber numberWithInt:0700]
                                                   forKey:NSFilePosixPermissions];
    NSString *snapRoot = [histDir stringByAppendingPathComponent:snapID];
    NSString *filesDir = [snapRoot stringByAppendingPathComponent:@"files"];
    NSString *targetDir = [filesDir stringByAppendingPathComponent:@"Documents"];
    assert([fm createDirectoryAtPath:filesDir withIntermediateDirectories:YES attributes:priv error:NULL]);
    if (symlinkDir) {
        NSString *escape = [base stringByAppendingPathComponent:@"escape-dir"];
        assert([fm createDirectoryAtPath:escape withIntermediateDirectories:YES attributes:priv error:NULL]);
        assert([bytes writeToFile:[escape stringByAppendingPathComponent:@"Journal.txt"] atomically:YES]);
        assert(!symlink([escape fileSystemRepresentation], [targetDir fileSystemRepresentation]));
    } else {
        assert([fm createDirectoryAtPath:targetDir withIntermediateDirectories:YES attributes:priv error:NULL]);
        NSString *leaf = [targetDir stringByAppendingPathComponent:@"Journal.txt"];
        if (symlinkLeaf) {
            assert(!symlink([outsidePath fileSystemRepresentation], [leaf fileSystemRepresentation]));
        } else if (bytes) {
            assert([bytes writeToFile:leaf atomically:YES]);
        }
    }
    NSMutableDictionary *meta = [NSMutableDictionary dictionaryWithObjectsAndKeys:
        badMetaID ? @"wrong-id" : snapID, @"id",
        [NSNumber numberWithDouble:epoch], @"timestamp",
        kind, @"kind",
        source ?: @"local", @"source",
        nil];
    if (label) [meta setObject:label forKey:@"label"];
    if (driveName) [meta setObject:driveName forKey:@"drive_name"];
    NSData *json = [NSJSONSerialization dataWithJSONObject:meta options:0 error:NULL];
    assert(json);
    NSString *metaPath = [snapRoot stringByAppendingPathComponent:@"meta.json"];
    assert([json writeToFile:metaPath atomically:YES]);
    assert(!chmod([metaPath fileSystemRepresentation], 0600));
}

static void TestUnifiedFileHistory(NSString *base)
{
    NSFileManager *fm = [NSFileManager defaultManager];
    NSString *storeDir = [base stringByAppendingPathComponent:@"unified/Versions"];
    NSString *srcHome = [base stringByAppendingPathComponent:@"home"];
    NSString *histDir = [srcHome stringByAppendingPathComponent:@".history"];
    NSString *docsDir = [srcHome stringByAppendingPathComponent:@"Documents"];
    NSDictionary *priv = [NSDictionary dictionaryWithObject:[NSNumber numberWithInt:0700]
                                                   forKey:NSFilePosixPermissions];
    assert([fm createDirectoryAtPath:docsDir withIntermediateDirectories:YES attributes:priv error:NULL]);
    assert([fm createDirectoryAtPath:histDir withIntermediateDirectories:YES attributes:priv error:NULL]);

    NSString *docPath = [docsDir stringByAppendingPathComponent:@"Journal.txt"];
    NSString *outsidePath = [base stringByAppendingPathComponent:@"outside.txt"];
    NSString *insideHistPath = [histDir stringByAppendingPathComponent:@"secret.txt"];
    assert([@"live\n" writeToFile:docPath atomically:YES encoding:NSUTF8StringEncoding error:NULL]);
    assert([@"outside\n" writeToFile:outsidePath atomically:YES encoding:NSUTF8StringEncoding error:NULL]);
    assert([@"secret\n" writeToFile:insideHistPath atomically:YES encoding:NSUTF8StringEncoding error:NULL]);

    setenv("LUMEN_HISTORY_SOURCE", [srcHome fileSystemRepresentation], 1);
    setenv("LUMEN_HISTORY_DIR", [histDir fileSystemRepresentation], 1);

    LMVersions *store = [[[TestVersions alloc] initAt:storeDir] autorelease];

    // Clean defaults: nil, outside source root, inside history root, traversal.
    NSString *err = @"old";
    NSArray *empty = [store versionsFor:nil filePath:nil error:&err];
    assert(empty && ![empty count] && !err);
    assert([[store versionsFor:nil filePath:outsidePath error:&err] count] == 0 && !err);
    assert([[store versionsFor:nil filePath:insideHistPath error:&err] count] == 0 && !err);
    assert([[store versionsFor:nil filePath:[docsDir stringByAppendingString:@"/../Documents/Journal.txt"] error:&err] count] == 0 && !err);

    NSTimeInterval t0 = 1798500000.0;
    NSData *v1Bytes = [@"First draft\n" dataUsingEncoding:NSUTF8StringEncoding];
    NSData *v2Bytes = [@"Second draft\r\nline two\r\n" dataUsingEncoding:NSUTF8StringEncoding];
    NSData *v3Bytes = [@"Third draft\n" dataUsingEncoding:NSUTF8StringEncoding];

    // Snapshot 1 (t0 + 0): v1 hourly -> kept.
    MakeSnap(base, histDir, outsidePath, @"20261229-090000-hourly", t0, @"hourly", @"Saved automatically", @"local", nil, v1Bytes, NO, NO, NO);
    // Snapshot 2 (t0 + 3600): v1 hourly again -> deduplicated!
    MakeSnap(base, histDir, outsidePath, @"20261229-100000-hourly", t0 + 3600, @"hourly", @"Saved automatically", @"local", nil, v1Bytes, NO, NO, NO);
    // Snapshot 3 (t0 + 5400): v1 missing file -> skipped!
    MakeSnap(base, histDir, outsidePath, @"20261229-103000-hourly", t0 + 5400, @"hourly", @"Saved automatically", @"local", nil, nil, NO, NO, NO);
    // Snapshot 4 (t0 + 7200): v2 assistant edit -> kept ("Before Assistant edit").
    MakeSnap(base, histDir, outsidePath, @"20261229-110000-assistant", t0 + 7200, @"assistant", nil, @"local", nil, v2Bytes, NO, NO, NO);
    // Snapshot 5 (t0 + 7500): symlink leaf -> rejected!
    MakeSnap(base, histDir, outsidePath, @"20261229-110500-badleaf", t0 + 7500, @"manual", @"Symlink leaf", @"local", nil, v3Bytes, YES, NO, NO);
    // Snapshot 6 (t0 + 7800): symlink dir -> rejected!
    MakeSnap(base, histDir, outsidePath, @"20261229-111000-baddir", t0 + 7800, @"manual", @"Symlink dir", @"local", nil, v3Bytes, NO, YES, NO);
    // Snapshot 7 (t0 + 8100): mismatched meta.json id -> rejected!
    MakeSnap(base, histDir, outsidePath, @"20261229-111500-badid", t0 + 8100, @"manual", @"Bad ID", @"local", nil, v3Bytes, NO, NO, YES);
    // Snapshot 8 (t0 + 8400): banned word in label -> sanitized!
    MakeSnap(base, histDir, outsidePath, @"20261229-112000-manual", t0 + 8400, @"manual", @"Btrfs subvolume copy", @"local", nil, v3Bytes, NO, NO, NO);
    // Snapshot 9 (t0 + 10800): drive backup with distinct content (back to v1 bytes -> kept because v3 was in between!).
    MakeSnap(base, histDir, outsidePath, @"20261229-120000-backup", t0 + 10800, @"backup", @"Nightly", @"drive", @"Studio Backup", v1Bytes, NO, NO, NO);

    // Add a symlinked snapshot directory inside .history -> rejected!
    NSString *outsideSnap = [base stringByAppendingPathComponent:@"escape-snap"];
    assert([fm createDirectoryAtPath:outsideSnap withIntermediateDirectories:YES attributes:priv error:NULL]);
    assert(!symlink([outsideSnap fileSystemRepresentation],
                    [[histDir stringByAppendingPathComponent:@"20261229-121000-linksnap"] fileSystemRepresentation]));

    // Add an app-saved plist version matching v1Bytes at t0 + 1800 (should coalesce with snapshot 1,
    // preferring the app entry!) and another app version at t0 + 12000 (newest!).
    NSString *key = [store keyForPath:docPath fingerprint:@"fp1" error:NULL];
    assert(key);
    clockSeconds = [[NSDate dateWithTimeIntervalSince1970:t0 + 1800] timeIntervalSinceReferenceDate];
    NSDictionary *appV1 = [NSDictionary dictionaryWithObjectsAndKeys:
        @"First draft\n", @"text", @"UTF-8", @"encoding", @"LF", @"eol", nil];
    assert([store preserve:appV1 forKey:key reason:@"Before Save" automatic:NO error:NULL]);
    assert([store bindKey:key toPath:docPath fingerprint:@"fp1" error:NULL]);

    // Simulate a later external edit changing the fingerprint while keyForPath returns a new key.
    NSString *newKey = [store keyForPath:docPath fingerprint:@"fp2" error:NULL];
    assert(newKey && ![newKey isEqual:key]);

    clockSeconds = [[NSDate dateWithTimeIntervalSince1970:t0 + 12000] timeIntervalSinceReferenceDate];
    NSDictionary *appV4 = [NSDictionary dictionaryWithObjectsAndKeys:
        @"Latest in-app text\n", @"text", @"UTF-8", @"encoding", @"LF", @"eol", nil];
    assert([store preserve:appV4 forKey:key reason:@"Before Auto Save" automatic:NO error:NULL]);

    // Also add an identical hourly snapshot after t0 + 12000 -> deduplicated!
    MakeSnap(base, histDir, outsidePath, @"20261229-130000-hourly", t0 + 12600, @"hourly", @"Saved automatically", @"local", nil,
             [@"Latest in-app text\n" dataUsingEncoding:NSUTF8StringEncoding], NO, NO, NO);

    NSArray *unified = [store versionsFor:newKey filePath:docPath error:&err];
    assert(unified && !err);
    // Expected newest-first:
    // 0: appV4 ("Before Auto Save", t0+12000) — hourly duplicate at t0+12600 dropped
    // 1: backup ("File History · Studio Backup", t0+10800, v1Bytes)
    // 2: manual ("File History · Saved milestone", t0+8400, v3Bytes — banned words sanitized!)
    // 3: assistant ("File History · Before Assistant edit", t0+7200, v2Bytes)
    // 4: appV1 ("Before Save", t0+1800, v1Bytes — coalesced over t0 hourly snapshot)
    assert([unified count] == 5);
    assert([[[unified objectAtIndex:0] objectForKey:@"reason"] isEqual:@"Before Auto Save"]);
    assert([[[unified objectAtIndex:1] objectForKey:@"id"] isEqual:@"history:20261229-120000-backup"]);
    assert([[[unified objectAtIndex:1] objectForKey:@"reason"] isEqual:@"File History · Studio Backup"]);
    assert([[[unified objectAtIndex:2] objectForKey:@"id"] isEqual:@"history:20261229-112000-manual"]);
    assert([[[unified objectAtIndex:2] objectForKey:@"reason"] isEqual:@"File History · Saved milestone"]);
    assert([[[unified objectAtIndex:3] objectForKey:@"id"] isEqual:@"history:20261229-110000-assistant"]);
    assert([[[unified objectAtIndex:3] objectForKey:@"reason"] isEqual:@"File History · Before Assistant edit"]);
    assert([[[unified objectAtIndex:4] objectForKey:@"reason"] isEqual:@"Before Save"]);

    // Verify zero banned words anywhere in labels.
    for (NSDictionary *row in unified) {
        NSString *low = [[row objectForKey:@"reason"] lowercaseString];
        for (NSString *word in [NSArray arrayWithObjects:@"btrfs", @"snapper", @"subvolume", @"ficlone", @"luks", @"qgroup", @"rclone", nil])
            assert([low rangeOfString:word].location == NSNotFound);
    }

    // Verify dataFor: and contentsFor: for both history and bound-key app versions.
    NSData *gotV2Data = [store dataFor:newKey version:@"history:20261229-110000-assistant" filePath:docPath error:&err];
    assert([gotV2Data isEqual:v2Bytes] && !err);
    NSDictionary *gotV2Text = [store contentsFor:newKey version:@"history:20261229-110000-assistant" filePath:docPath error:&err];
    assert(gotV2Text && !err);
    assert([[gotV2Text objectForKey:@"text"] isEqual:@"Second draft\nline two\n"]);
    assert([[gotV2Text objectForKey:@"encoding"] isEqual:@"UTF-8"]);
    assert([[gotV2Text objectForKey:@"eol"] isEqual:@"CRLF"]);

    NSString *appV4ID = [[unified objectAtIndex:0] objectForKey:@"id"];
    NSData *gotAppData = [store dataFor:newKey version:appV4ID filePath:docPath error:&err];
    assert([gotAppData isEqual:[@"Latest in-app text\n" dataUsingEncoding:NSUTF8StringEncoding]] && !err);
    NSDictionary *gotAppContents = [store contentsFor:newKey version:appV4ID filePath:docPath error:&err];
    assert([[gotAppContents objectForKey:@"text"] isEqual:@"Latest in-app text\n"] && !err);

    // Symlinked / missing history IDs fail cleanly.
    assert(![store dataFor:newKey version:@"history:20261229-110500-badleaf" filePath:docPath error:&err] && err);
    assert(![store dataFor:newKey version:@"history:20261229-111000-baddir" filePath:docPath error:&err] && err);
    assert(![store dataFor:newKey version:@"history:20261229-111500-badid" filePath:docPath error:&err] && err);
    assert(![store contentsFor:newKey version:@"history:../escape" filePath:docPath error:&err] && err);
    assert(![store contentsFor:newKey version:@"history:20261229-103000-hourly" filePath:docPath error:&err] && err);

    // clear:matching: ignores history: entries when verifying local rows.
    assert([store clear:key matching:unified error:&err] && !err);
    assert(![[store versionsFor:key error:&err] count]);

    // Symlinked LUMEN_HISTORY_DIR root is rejected cleanly with empty array.
    NSString *linkHist = [base stringByAppendingPathComponent:@"link-history"];
    assert(!symlink([histDir fileSystemRepresentation], [linkHist fileSystemRepresentation]));
    setenv("LUMEN_HISTORY_DIR", [linkHist fileSystemRepresentation], 1);
    assert([[store versionsFor:nil filePath:docPath error:&err] count] == 0 && !err);

    // Missing LUMEN_HISTORY_DIR returns empty array with no error.
    setenv("LUMEN_HISTORY_DIR", [[base stringByAppendingPathComponent:@"nonexistent-history"] fileSystemRepresentation], 1);
    assert([[store versionsFor:nil filePath:docPath error:&err] count] == 0 && !err);

    unsetenv("LUMEN_HISTORY_DIR");
    unsetenv("LUMEN_HISTORY_SOURCE");
}

int main(void)
{
    NSAutoreleasePool *pool = [NSAutoreleasePool new];
    char directory[] = "/tmp/lmversions-XXXXXX";
    assert(mkdtemp(directory));
    NSString *base = [NSString stringWithUTF8String:directory];
    NSString *root = [base stringByAppendingPathComponent:@"profile/History"];
    TestFileIdentity(root);
    TestMilestones(root);
    TestRetention(root);
    TestFailure(root);
    TestConcurrent(root);
    TestUnifiedFileHistory(base);
    assert([[NSFileManager defaultManager] removeItemAtPath:base error:NULL]);
    [pool drain];
    puts("LumenKit local version history passed");
    return 0;
}
