// SPDX-License-Identifier: LGPL-2.1-or-later
#import <LumenStep/LumenRecents.h>
#include <sys/wait.h>

static void Require(BOOL condition, const char *message)
{
    if (condition) return;
    fprintf(stderr, "Recent documents: %s\n", message);
    exit(1);
}

static void MakeFile(NSString *path)
{
    [[NSFileManager defaultManager] createDirectoryAtPath:[path stringByDeletingLastPathComponent]
                              withIntermediateDirectories:YES attributes:nil error:NULL];
    Require([@"Sample" writeToFile:path atomically:YES encoding:NSUTF8StringEncoding error:NULL], "write sample file");
}

static void WriteXBEL(NSString *xbel, NSString *path, NSString *privatePath, NSString *daysOldPath)
{
    NSISO8601DateFormatter *formatter = [[[NSISO8601DateFormatter alloc] init] autorelease];
    [formatter setFormatOptions:NSISO8601DateFormatWithInternetDateTime];
    NSString *date = [formatter stringFromDate:[NSDate dateWithTimeIntervalSinceNow:-60]];
    NSString *old = [formatter stringFromDate:[NSDate dateWithTimeIntervalSinceNow:-40 * 86400]];
    NSString *xml = [NSString stringWithFormat:
        @"<?xml version=\"1.0\" encoding=\"UTF-8\"?>"
         "<xbel xmlns:b=\"http://www.freedesktop.org/standards/desktop-bookmarks\">"
         "<bookmark href=\"file://%@\" modified=\"%@\"/>"
         "<bookmark href=\"file://%@\" modified=\"%@\"><info><metadata><b:private/></metadata></info></bookmark>"
         "<bookmark href=\"file://%@\" modified=\"%@\"/>"
         "</xbel>",
        path, date, privatePath, date, daysOldPath, old];
    Require([xml writeToFile:xbel atomically:YES encoding:NSUTF8StringEncoding error:NULL], "write sample XBEL");
}

static BOOL HasRecent(NSString *path)
{
    for (NSDictionary *item in LMRecentItems())
        if ([[item objectForKey:@"path"] isEqualToString:path]) return YES;
    return NO;
}

int main(int argc, char **argv)
{
    NSAutoreleasePool *pool = [NSAutoreleasePool new];
    if (argc == 3 && !strcmp(argv[1], "--record")) {
        BOOL recorded = LMRecentRecord([NSString stringWithUTF8String:argv[2]], @"Editor");
        [pool drain];
        return recorded ? 0 : 1;
    }

    char scratch[] = "/tmp/lumen-recent-test.XXXXXX";
    Require(mkdtemp(scratch) != NULL, "create disposable profile");
    NSString *root = [NSString stringWithUTF8String:scratch];
    NSString *home = [root stringByAppendingPathComponent:@"home"];
    NSString *state = [root stringByAppendingPathComponent:@"state"];
    NSString *data = [root stringByAppendingPathComponent:@"data"];
    setenv("HOME", [home fileSystemRepresentation], 1);
    setenv("XDG_STATE_HOME", [state fileSystemRepresentation], 1);
    setenv("XDG_DATA_HOME", [data fileSystemRepresentation], 1);

    NSString *first = [home stringByAppendingPathComponent:@"Documents/First.txt"];
    NSString *external = [home stringByAppendingPathComponent:@"Documents/External.txt"];
    NSString *hidden = [home stringByAppendingPathComponent:@".hidden/Secret.txt"];
    NSString *credential = [home stringByAppendingPathComponent:@"Documents/Keys.pem"];
    NSString *private = [home stringByAppendingPathComponent:@"Documents/Private.txt"];
    NSString *tooOld = [home stringByAppendingPathComponent:@"Documents/Too-old.txt"];
    NSString *temp = [root stringByAppendingPathComponent:@"Temp.txt"];
    NSString *link = [home stringByAppendingPathComponent:@"Linked-folder"];
    NSString *aliased = [link stringByAppendingPathComponent:@"First.txt"];
    NSString *xbel = [data stringByAppendingPathComponent:@"recently-used.xbel"];
    for (NSString *file in [NSArray arrayWithObjects:first, external, hidden, credential, private, tooOld, temp, xbel, nil]) MakeFile(file);
    Require(symlink([[first stringByDeletingLastPathComponent] fileSystemRepresentation], [link fileSystemRepresentation]) == 0,
            "create sample symlink");
    WriteXBEL(xbel, external, private, tooOld);
    NSData *xbelBefore = [NSData dataWithContentsOfFile:xbel];
    Require([[[LMRecentPreferences() objectForKey:@"days"] stringValue] isEqualToString:@"30"], "default retention");
    Require([LMRecentItems() count] == 1 && HasRecent(external), "import only eligible external history");
    Require(!LMRecentRecord(hidden, @"Editor") && !LMRecentRecord(credential, @"Editor") &&
            !LMRecentRecord(temp, @"Editor") && !LMRecentRecord(aliased, @"Editor") &&
            !LMRecentRecord(private, @"Editor") && !LMRecentRecord(@"/mnt/External.txt", @"Preview") &&
            !LMRecentRecord([home stringByAppendingPathComponent:@"Missing.txt"], @"Files"), "exclude private or invalid files");
    Require(LMRecentRecord(first, @"Files") && LMRecentRecord(first, @"Editor"), "record native opens");
    NSDictionary *item = [LMRecentItems() objectAtIndex:0];
    Require([[item objectForKey:@"path"] isEqualToString:first] &&
            [[item objectForKey:@"app"] isEqualToString:@"Editor"] &&
            [[item objectForKey:@"apps"] count] == 2 && [LMRecentItems() count] == 2,
            "sort and deduplicate native history while preserving app identity");
    Require(LMRecentClearForApp(@"Editor") && HasRecent(first), "per-app clear preserves Files history");
    item = [LMRecentItems() objectAtIndex:0];
    Require([[item objectForKey:@"app"] isEqualToString:@"Files"], "recompute latest app after per-app clear");

    Require(LMRecentForget([NSArray arrayWithObject:first]) && !HasRecent(first), "forget removes native history");
    Require(![[LMRecentState() objectForKey:@"forgotten"] objectForKey:first], "forgetting a native-only path leaves no marker");
    Require(LMRecentRecord(first, @"Files"), "a deliberate reopen returns to history");
    Require(LMRecentForget([NSArray arrayWithObject:external]) && !HasRecent(external), "forget suppresses XBEL");
    Require([xbelBefore isEqualToData:[NSData dataWithContentsOfFile:xbel]], "forget preserves XBEL bytes");
    NSMutableDictionary *prefs = [NSMutableDictionary dictionaryWithDictionary:LMRecentPreferences()];
    [prefs setObject:[NSArray arrayWithObject:[first stringByDeletingLastPathComponent]] forKey:@"excluded"];
    Require(LMRecentSetPreferences(prefs) && !HasRecent(first) && !LMRecentRecord(first, @"Editor"), "exclude and purge folder");
    [prefs setObject:[NSArray array] forKey:@"excluded"];
    Require(LMRecentSetPreferences(prefs) && !HasRecent(first), "removing exclusion preserves purge");
    Require(LMRecentRecord(first, @"Editor"), "allow new opens after removing exclusion");
    [prefs setObject:[NSNumber numberWithBool:NO] forKey:@"enabled"];
    Require(LMRecentSetPreferences(prefs) && !LMRecentRecord(first, @"Files") && [LMRecentItems() count] == 0, "disable purges history");
    [prefs setObject:[NSNumber numberWithBool:YES] forKey:@"enabled"];
    Require(LMRecentSetPreferences(prefs) && [LMRecentItems() count] == 0, "re-enable does not restore history");
    Require(LMRecentRecord(first, @"Editor") && LMRecentClear() && [LMRecentItems() count] == 0, "clear native and external history");
    Require([xbelBefore isEqualToData:[NSData dataWithContentsOfFile:xbel]], "clear preserves XBEL bytes");

    Require([@"<!DOCTYPE xbel [<!ENTITY xxe 'bad'>]><xbel>&xxe;</xbel>" writeToFile:xbel atomically:YES
            encoding:NSUTF8StringEncoding error:NULL], "write untrusted XML fixture");
    Require([LMRecentItems() count] == 0, "reject unsafe XBEL");
    for (int i = 0; i < 6; i++) {
        NSString *path = [home stringByAppendingPathComponent:[NSString stringWithFormat:@"Note%d.txt", i]];
        MakeFile(path);
        pid_t child = fork();
        Require(child >= 0, "start concurrent recorder");
        if (!child) _exit(LMRecentRecord(path, @"Files") ? 0 : 1);
    }
    for (int i = 0; i < 6; i++) {
        int status;
        Require(wait(&status) > 0 && WIFEXITED(status) && !WEXITSTATUS(status), "finish concurrent recorder");
    }
    Require([LMRecentItems() count] == 6, "concurrent opens do not overwrite another app's history");
    NSMutableDictionary *historyState = LMRecentState();
    NSMutableArray *withExpired = [NSMutableArray arrayWithArray:[historyState objectForKey:@"items"]];
    NSNumber *expired = [NSNumber numberWithDouble:[[NSDate date] timeIntervalSince1970] - 40 * 86400];
    [withExpired addObject:LMRecentItem(tooOld, [NSDictionary dictionaryWithObject:expired forKey:@"Editor"], 0, nil)];
    [historyState setObject:withExpired forKey:@"items"];
    Require(LMRecentWrite(historyState), "seed expired native entry");
    Require([LMRecentItems() count] == 6 && [[LMRecentState() objectForKey:@"items"] count] == 6,
            "expired reads prune the on-disk record");
    struct stat info;
    NSString *history = [LMRecentDirectory() stringByAppendingPathComponent:@"history.json"];
    Require(stat([history fileSystemRepresentation], &info) == 0 && (info.st_mode & 0777) == 0600, "private state file");
    Require(stat([LMRecentDirectory() fileSystemRepresentation], &info) == 0 && (info.st_mode & 0777) == 0700, "private state directory");

    Require(LMRecentClear(), "start with an empty history");
    for (int i = 0; i <= 200; i++) {
        NSAutoreleasePool *iteration = [NSAutoreleasePool new];
        NSString *path = [home stringByAppendingPathComponent:[NSString stringWithFormat:@"Visit-%03d.txt", i]];
        MakeFile(path);
        Require(LMRecentRecord(path, @"Preview"), "record a distinct file");
        [iteration drain];
    }
    NSArray *bounded = LMRecentItems();
    Require([bounded count] == 200 && [[LMRecentState() objectForKey:@"items"] count] == 200 &&
            [[[bounded firstObject] objectForKey:@"path"] hasSuffix:@"/Visit-200.txt"] &&
            [[[bounded lastObject] objectForKey:@"path"] hasSuffix:@"/Visit-001.txt"],
            "the 201st open evicts only the oldest document from disk and the view");

    [[NSFileManager defaultManager] removeItemAtPath:root error:NULL];
    [pool drain];
    puts("LumenKit recent history policy, XBEL, privacy and concurrent writers passed");
    return 0;
}
