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
    assert([[NSFileManager defaultManager] removeItemAtPath:base error:NULL]);
    [pool drain];
    puts("LumenKit local version history passed");
    return 0;
}
