// SPDX-License-Identifier: GPL-2.0-or-later
// Standalone LumenFiles application and filesystem presentation.
#define _GNU_SOURCE
#import "../kit/LumenKit.h"
#import "../kit/LumenNavigation.h"
#import "../kit/LumenPaneDivider.inc"
#import "LMFSNode.h"
#import "LMFSNode.inc"
#import <objc/runtime.h>
#include <signal.h>
#import "../kit/LumenSelection.inc"
#import "../kit/LumenRowList.inc"
#import "../kit/LumenAccessibleCollection.h"
#import "../kit/LumenSegments.inc"
#import "../kit/LumenTabStrip.inc"
#import "../kit/LumenTableColumns.inc"
#import "../kit/LumenTransition.inc"
#import "../kit/LumenBeside.inc"
#import "../kit/LumenUtility.inc"
#import "../kit/LumenForm.inc"
#import "../kit/LumenOpen.inc"
#import "../kit/LumenChoice.h"
#define LUMEN_PRINT_EXTERNAL_PROGRESS 1
#import "../kit/LumenPrint.inc"
#import "../kit/LumenSend.inc"
#import "../kit/LumenNotesCapture.h"
#import "FilesTypes.inc"
#import "ServerMount.inc"
static NSString *const FilesConnect = @"Connect to Server…";
#import "../kit/LumenRecents.h"

#include <sys/inotify.h>
#include <sys/socket.h>
#include <sys/un.h>
#include <time.h>

// Kept outside the filesystem namespace. Never accept this as a transfer target.
static NSString *const FilesRecents = @"lumen://Recents";
static BOOL gFilesFolderViewsLoaded = NO;
static FilesViewMode gFilesDefaultViewMode = ViewList;
static FilesSortKey gFilesDefaultSortKey = SortByName;
static BOOL gFilesDefaultSortAscending = YES;
static NSMutableDictionary *gFilesFolderViewPrefs = nil;
static const NSUInteger kFilesMaxSavedFolderViews = 500;

static void lumenPruneDefaultMatchingFolderViews(void)
{
    if (!gFilesFolderViewPrefs) return;
    NSArray *keys = [[gFilesFolderViewPrefs allKeys] copy];
    for (NSString *k in keys) {
        NSDictionary *d = [gFilesFolderViewPrefs objectForKey:k];
        if (![d isKindOfClass:[NSDictionary class]]) {
            [gFilesFolderViewPrefs removeObjectForKey:k];
            continue;
        }
        int vm = [[d objectForKey:@"viewMode"] respondsToSelector:@selector(intValue)]
            ? [[d objectForKey:@"viewMode"] intValue] : (int)gFilesDefaultViewMode;
        int sk = [[d objectForKey:@"sortKey"] respondsToSelector:@selector(intValue)]
            ? [[d objectForKey:@"sortKey"] intValue] : (int)gFilesDefaultSortKey;
        BOOL sa = [[d objectForKey:@"sortAscending"] respondsToSelector:@selector(boolValue)]
            ? [[d objectForKey:@"sortAscending"] boolValue] : gFilesDefaultSortAscending;
        if (vm == (int)gFilesDefaultViewMode && sk == (int)gFilesDefaultSortKey && sa == gFilesDefaultSortAscending) {
            [gFilesFolderViewPrefs removeObjectForKey:k];
        }
    }
    [keys release];
}

static NSInteger compareFolderViewKeys(id a, id b, void *ctx)
{
    (void)ctx;
    NSDictionary *da = [gFilesFolderViewPrefs objectForKey:a];
    NSDictionary *db = [gFilesFolderViewPrefs objectForKey:b];
    long long ta = [[da objectForKey:@"updatedAt"] respondsToSelector:@selector(longLongValue)]
        ? [[da objectForKey:@"updatedAt"] longLongValue] : 0LL;
    long long tb = [[db objectForKey:@"updatedAt"] respondsToSelector:@selector(longLongValue)]
        ? [[db objectForKey:@"updatedAt"] longLongValue] : 0LL;
    if (ta < tb) return NSOrderedAscending;
    if (ta > tb) return NSOrderedDescending;
    return [(NSString *)a compare:(NSString *)b];
}

static void lumenTrimFolderViewPrefs(void)
{
    if (!gFilesFolderViewPrefs || [gFilesFolderViewPrefs count] <= kFilesMaxSavedFolderViews) return;
    NSArray *sortedKeys = [[gFilesFolderViewPrefs allKeys] sortedArrayUsingFunction:compareFolderViewKeys context:NULL];
    NSUInteger dropCount = [gFilesFolderViewPrefs count] - kFilesMaxSavedFolderViews;
    for (NSUInteger i = 0; i < dropCount && i < [sortedKeys count]; i++) {
        [gFilesFolderViewPrefs removeObjectForKey:[sortedKeys objectAtIndex:i]];
    }
}

static void lumenEnsureFolderViewsLoaded(BOOL persistent)
{
    if (!gFilesFolderViewPrefs) {
        gFilesFolderViewPrefs = [[NSMutableDictionary alloc] init];
    }
    if (!persistent || gFilesFolderViewsLoaded) return;
    gFilesFolderViewsLoaded = YES;

    NSUserDefaults *defaults = [NSUserDefaults standardUserDefaults];
    NSArray *savedTabs = [defaults arrayForKey:@"LumenFilesTabs"];
    NSDictionary *fallbackDict = nil;
    if ([defaults objectForKey:@"LumenFilesFolderViews"] == nil &&
        [savedTabs isKindOfClass:[NSArray class]] && [savedTabs count]) {
        NSInteger savedActiveIdx = [defaults integerForKey:@"LumenFilesActiveTab"];
        if (savedActiveIdx < 0 || (NSUInteger)savedActiveIdx >= [savedTabs count]) savedActiveIdx = 0;
        id candidate = [savedTabs objectAtIndex:(NSUInteger)savedActiveIdx];
        if ([candidate isKindOfClass:[NSDictionary class]]) fallbackDict = (NSDictionary *)candidate;
    }

    if ([defaults objectForKey:@"LumenFilesViewMode"] != nil) {
        int v = (int)[defaults integerForKey:@"LumenFilesViewMode"];
        if (v >= ViewList && v <= ViewColumns) gFilesDefaultViewMode = (FilesViewMode)v;
    } else if (fallbackDict) {
        NSNumber *vm = [fallbackDict objectForKey:@"viewMode"];
        if ([vm isKindOfClass:[NSNumber class]]) {
            int v = [vm intValue];
            if (v >= ViewList && v <= ViewColumns) gFilesDefaultViewMode = (FilesViewMode)v;
        }
    }
    if ([defaults objectForKey:@"LumenFilesSortKey"] != nil) {
        int s = (int)[defaults integerForKey:@"LumenFilesSortKey"];
        if (s >= SortByName && s <= SortByGroup) gFilesDefaultSortKey = (FilesSortKey)s;
    } else if (fallbackDict) {
        NSNumber *sk = [fallbackDict objectForKey:@"sortKey"];
        if ([sk isKindOfClass:[NSNumber class]]) {
            int s = [sk intValue];
            if (s >= SortByName && s <= SortByGroup) gFilesDefaultSortKey = (FilesSortKey)s;
        }
    }
    if ([defaults objectForKey:@"LumenFilesSortAscending"] != nil) {
        gFilesDefaultSortAscending = [defaults boolForKey:@"LumenFilesSortAscending"];
    } else if (fallbackDict) {
        NSNumber *sa = [fallbackDict objectForKey:@"sortAscending"];
        if ([sa isKindOfClass:[NSNumber class]]) gFilesDefaultSortAscending = [sa boolValue];
    }

    NSDictionary *rawMap = [defaults dictionaryForKey:@"LumenFilesFolderViews"];
    if ([rawMap isKindOfClass:[NSDictionary class]]) {
        for (id rawKey in rawMap) {
            if (![rawKey isKindOfClass:[NSString class]] || ![(NSString *)rawKey isAbsolutePath]) continue;
            id rawVal = [rawMap objectForKey:rawKey];
            if (![rawVal isKindOfClass:[NSDictionary class]]) continue;
            NSDictionary *d = (NSDictionary *)rawVal;
            int vm = (int)gFilesDefaultViewMode;
            if ([[d objectForKey:@"viewMode"] respondsToSelector:@selector(intValue)]) {
                int cand = [[d objectForKey:@"viewMode"] intValue];
                if (cand >= ViewList && cand <= ViewColumns) vm = cand;
            }
            int sk = (int)gFilesDefaultSortKey;
            if ([[d objectForKey:@"sortKey"] respondsToSelector:@selector(intValue)]) {
                int cand = [[d objectForKey:@"sortKey"] intValue];
                if (cand >= SortByName && cand <= SortByGroup) sk = cand;
            }
            BOOL sa = [[d objectForKey:@"sortAscending"] respondsToSelector:@selector(boolValue)]
                ? [[d objectForKey:@"sortAscending"] boolValue] : gFilesDefaultSortAscending;
            long long ts = [[d objectForKey:@"updatedAt"] respondsToSelector:@selector(longLongValue)]
                ? [[d objectForKey:@"updatedAt"] longLongValue] : 0LL;
            NSString *normKey = [(NSString *)rawKey stringByStandardizingPath];
            if (![normKey length]) continue;
            [gFilesFolderViewPrefs setObject:[NSDictionary dictionaryWithObjectsAndKeys:
                [NSNumber numberWithInt:vm], @"viewMode",
                [NSNumber numberWithInt:sk], @"sortKey",
                [NSNumber numberWithBool:sa], @"sortAscending",
                [NSNumber numberWithLongLong:ts], @"updatedAt",
                nil] forKey:normKey];
        }
        lumenPruneDefaultMatchingFolderViews();
        lumenTrimFolderViewPrefs();
    }
}

static void lumenSaveFolderViewPrefs(BOOL persistent)
{
    if (!persistent) return;
    lumenEnsureFolderViewsLoaded(YES);
    NSUserDefaults *defaults = [NSUserDefaults standardUserDefaults];
    [defaults setInteger:(NSInteger)gFilesDefaultViewMode forKey:@"LumenFilesViewMode"];
    [defaults setInteger:(NSInteger)gFilesDefaultSortKey forKey:@"LumenFilesSortKey"];
    [defaults setBool:gFilesDefaultSortAscending forKey:@"LumenFilesSortAscending"];
    [defaults setObject:[NSDictionary dictionaryWithDictionary:gFilesFolderViewPrefs] forKey:@"LumenFilesFolderViews"];
    filesSaveSettings();
}

static BOOL lumenLookupFolderView(NSString *folderPath, FilesViewMode *outMode, FilesSortKey *outSort, BOOL *outAsc)
{
    FilesViewMode vm = gFilesDefaultViewMode;
    FilesSortKey sk = gFilesDefaultSortKey;
    BOOL sa = gFilesDefaultSortAscending;
    BOOL found = NO;

    if ([folderPath length] && gFilesFolderViewPrefs) {
        NSString *real = LMFSReal(folderPath);
        NSDictionary *d = [gFilesFolderViewPrefs objectForKey:real];
        if (!d) d = [gFilesFolderViewPrefs objectForKey:[folderPath stringByStandardizingPath]];
        if ([d isKindOfClass:[NSDictionary class]]) {
            found = YES;
            if ([[d objectForKey:@"viewMode"] respondsToSelector:@selector(intValue)]) {
                int cand = [[d objectForKey:@"viewMode"] intValue];
                if (cand >= ViewList && cand <= ViewColumns) vm = (FilesViewMode)cand;
            }
            if ([[d objectForKey:@"sortKey"] respondsToSelector:@selector(intValue)]) {
                int cand = [[d objectForKey:@"sortKey"] intValue];
                if (cand >= SortByName && cand <= SortByGroup) sk = (FilesSortKey)cand;
            }
            if ([[d objectForKey:@"sortAscending"] respondsToSelector:@selector(boolValue)]) {
                sa = [[d objectForKey:@"sortAscending"] boolValue];
            }
        }
    }
    if (outMode) *outMode = vm;
    if (outSort) *outSort = sk;
    if (outAsc) *outAsc = sa;
    return found;
}

static void lumenRecordFolderView(NSString *folderPath, FilesViewMode vm, FilesSortKey sk, BOOL sa)
{
    if (![folderPath length]) return;
    if (!gFilesFolderViewPrefs) gFilesFolderViewPrefs = [[NSMutableDictionary alloc] init];
    NSString *real = LMFSReal(folderPath);
    if (![real length]) real = [folderPath stringByStandardizingPath];
    if (![real length]) return;

    if (vm == gFilesDefaultViewMode && sk == gFilesDefaultSortKey && sa == gFilesDefaultSortAscending) {
        [gFilesFolderViewPrefs removeObjectForKey:real];
        return;
    }
    static long long monotonicSeq = 0;
    long long stamp = (long long)time(NULL) * 1000LL + (++monotonicSeq % 1000LL);
    [gFilesFolderViewPrefs setObject:[NSDictionary dictionaryWithObjectsAndKeys:
        [NSNumber numberWithInt:(int)vm], @"viewMode",
        [NSNumber numberWithInt:(int)sk], @"sortKey",
        [NSNumber numberWithBool:sa], @"sortAscending",
        [NSNumber numberWithLongLong:stamp], @"updatedAt",
        nil] forKey:real];
    lumenTrimFolderViewPrefs();
}

static BOOL lumenMigrateFolderViewPaths(NSString *oldPath, NSString *newPath)
{
    if (!gFilesFolderViewPrefs || ![gFilesFolderViewPrefs count] || ![oldPath length] || ![newPath length]) return NO;
    NSString *oldParent = LMFSReal([oldPath stringByDeletingLastPathComponent]);
    NSString *oldReal = [oldParent length]
        ? [oldParent stringByAppendingPathComponent:[oldPath lastPathComponent]]
        : [oldPath stringByStandardizingPath];
    NSString *newReal = LMFSReal(newPath);
    if (![oldReal length] || ![newReal length] || [oldReal isEqual:newReal]) return NO;

    NSString *oldPrefix = [oldReal stringByAppendingString:@"/"];
    NSArray *keys = [[gFilesFolderViewPrefs allKeys] copy];
    BOOL changed = NO;
    for (NSString *k in keys) {
        if ([k isEqual:oldReal]) {
            id val = [[gFilesFolderViewPrefs objectForKey:k] retain];
            [gFilesFolderViewPrefs removeObjectForKey:k];
            [gFilesFolderViewPrefs setObject:val forKey:newReal];
            [val release];
            changed = YES;
        } else if ([k hasPrefix:oldPrefix]) {
            NSString *suffix = [k substringFromIndex:[oldReal length]];
            NSString *mapped = [newReal stringByAppendingString:suffix];
            id val = [[gFilesFolderViewPrefs objectForKey:k] retain];
            [gFilesFolderViewPrefs removeObjectForKey:k];
            [gFilesFolderViewPrefs setObject:val forKey:mapped];
            [val release];
            changed = YES;
        }
    }
    [keys release];
    lumenPruneDefaultMatchingFolderViews();
    return changed;
}

static NSDictionary *continuityMounts;
static NSMutableDictionary *ejecting; // Volume name to the task releasing it, shared by every window.
static NSDictionary *continuityPathToName;

static NSString *continuityBaseDir(void)
{
    const char *explicitDir = getenv("LUMEN_CONTINUITY_DIR");
    if (explicitDir && explicitDir[0] == '/') {
        return [NSString stringWithUTF8String:explicitDir];
    }
    if (!installedSession() && !getenv("LUMEN_PERSONAL") && !getenv("LUMEN_CONTINUITY_TEST")) {
        return nil;
    }
    const char *run = getenv("LUMEN_RUN") ?: getenv("XDG_RUNTIME_DIR");
    if (!run || run[0] != '/') return nil;
    return [[NSString stringWithUTF8String:run] stringByAppendingPathComponent:@"lumenstep-continuity"];
}

static BOOL updateContinuityMounts(void)
{
    NSString *base = continuityBaseDir();
    NSMutableDictionary *next = [NSMutableDictionary dictionary];
    if (base) {
        NSString *mountsJson = [base stringByAppendingPathComponent:@"mounts.json"];
        NSData *data = [NSData dataWithContentsOfFile:mountsJson];
        id parsed = data ? [NSJSONSerialization JSONObjectWithData:data options:0 error:NULL] : nil;
        if ([parsed isKindOfClass:[NSDictionary class]]) {
            for (NSString *label in parsed) {
                id rawPath = [parsed objectForKey:label];
                if (![label isKindOfClass:[NSString class]] || ![label length]) continue;
                if (![rawPath isKindOfClass:[NSString class]] || ![rawPath hasPrefix:@"/"]) continue;
                NSString *real = LMFSReal(rawPath);
                BOOL isDir = NO;
                if (LMFSExists(real, &isDir) && isDir) {
                    [next setObject:real forKey:label];
                }
            }
        }
    }
    if ((continuityMounts && [continuityMounts isEqual:next]) || (!continuityMounts && ![next count])) {
        return NO;
    }
    [continuityMounts release];
    continuityMounts = [next copy];
    NSMutableDictionary *rev = [NSMutableDictionary dictionary];
    for (NSString *label in continuityMounts) {
        [rev setObject:label forKey:[continuityMounts objectForKey:label]];
    }
    [continuityPathToName release];
    continuityPathToName = [rev copy];
    return YES;
}

static NSString *continuityMountRoot(NSString *path)
{
    if (![path length] || ![continuityMounts count]) return nil;
    NSString *arcFile = nil;
    if (LMArchiveParseVirtualPath(path, &arcFile, NULL)) path = arcFile;
    NSString *real = LMFSReal(path);
    for (NSString *root in [continuityMounts allValues]) {
        if ([real isEqual:root] || [real hasPrefix:[root stringByAppendingString:@"/"]]) {
            return root;
        }
    }
    return nil;
}

static NSString *continuityMountName(NSString *rootPath)
{
    if (![rootPath length] || ![continuityPathToName count]) return nil;
    return [continuityPathToName objectForKey:LMFSReal(rootPath)];
}

static NSArray *lumenFavoritesWithContinuity(void)
{
    NSArray *base = favorites();
    if (![continuityMounts count]) return base;
    NSMutableArray *merged = [NSMutableArray arrayWithArray:base];
    for (NSString *label in [[continuityMounts allKeys] sortedArrayUsingSelector:@selector(localizedCaseInsensitiveCompare:)]) {
        if (![merged containsObject:label]) [merged addObject:label];
    }
    return merged;
}

static NSString *lumenFavoritePathWithContinuity(NSString *name)
{
    NSString *mountPath = [continuityMounts objectForKey:name];
    if (mountPath) return mountPath;
    return favoritePath(name);
}

static BOOL lumenIsHistorySnapshotPath(NSString *raw);

static BOOL lumenIsInsideRoot(NSString *path)
{
    if (isInsideRoot(path)) return YES;
    if (lumenIsHistorySnapshotPath(path)) return YES;
    return continuityMountRoot(path) != nil;
}

static BOOL lumenIsStrictlyInsideRoot(NSString *path)
{
    if (isStrictlyInsideRoot(path)) return YES;
    if (![path length]) return NO;
    NSString *arcFile = nil;
    if (LMArchiveParseVirtualPath(path, &arcFile, NULL)) path = arcFile;
    if (lumenIsHistorySnapshotPath(path)) return ![path isEqualToString:@"/"];
    NSString *root = continuityMountRoot(path);
    if (!root) return NO;
    NSString *real = LMFSReal(path);
    return [real hasPrefix:[root stringByAppendingString:@"/"]];
}

static NSArray *lumenContinuityPeers(void)
{
    NSString *base = continuityBaseDir();
    if (!base) return [NSArray array];
    NSString *peersPath = [base stringByAppendingPathComponent:@"peers.json"];
    NSData *data = [NSData dataWithContentsOfFile:peersPath];
    id parsed = data ? [NSJSONSerialization JSONObjectWithData:data options:0 error:NULL] : nil;
    if (![parsed isKindOfClass:[NSArray class]]) return [NSArray array];
    NSMutableArray *out = [NSMutableArray array];
    for (id item in parsed) {
        if ([item isKindOfClass:[NSDictionary class]] && [item objectForKey:@"id"] && [item objectForKey:@"name"]) {
            [out addObject:item];
        }
    }
    return out;
}

static BOOL lumenContinuitySendRequest(NSDictionary *req)
{
    NSString *base = continuityBaseDir();
    if (!base) return NO;
    NSData *json = [NSJSONSerialization dataWithJSONObject:req options:0 error:NULL];
    if (!json) return NO;
    NSMutableData *packet = [NSMutableData dataWithData:json];
    [packet appendBytes:"\n" length:1];

    NSString *sockPath = [base stringByAppendingPathComponent:@"control.sock"];
    int fd = socket(AF_UNIX, SOCK_STREAM, 0);
    if (fd >= 0) {
        struct sockaddr_un addr;
        memset(&addr, 0, sizeof(addr));
        addr.sun_family = AF_UNIX;
        const char *cpath = [sockPath fileSystemRepresentation];
        if (strlen(cpath) < sizeof(addr.sun_path)) {
            strncpy(addr.sun_path, cpath, sizeof(addr.sun_path) - 1);
            if (connect(fd, (struct sockaddr *)&addr, sizeof(addr)) == 0) {
                const uint8_t *buf = [packet bytes];
                size_t rem = [packet length];
                BOOL sent = YES;
                while (rem > 0) {
                    ssize_t n = write(fd, buf, rem);
                    if (n < 0) { if (errno == EINTR) continue; sent = NO; break; }
                    buf += n; rem -= (size_t)n;
                }
                if (sent) { close(fd); return YES; }
            }
        }
        close(fd);
    }

    // Fallback: atomic outbox drop request polled by ContinuityService.
    NSString *outbox = [base stringByAppendingPathComponent:@"outbox"];
    NSFileManager *fm = [NSFileManager defaultManager];
    if (![fm createDirectoryAtPath:outbox withIntermediateDirectories:YES attributes:nil error:NULL]) return NO;
    static unsigned long dropSeq = 0;
    NSString *finalPath = [outbox stringByAppendingPathComponent:
        [NSString stringWithFormat:@"drop-%d-%lu.json", (int)getpid(), ++dropSeq]];
    NSString *tmpPath = [outbox stringByAppendingPathComponent:
        [NSString stringWithFormat:@".drop-%d-%lu.tmp", (int)getpid(), dropSeq]];
    int ofd = open([tmpPath fileSystemRepresentation], O_WRONLY | O_CREAT | O_TRUNC, 0600);
    if (ofd < 0) return NO;
    ssize_t wrote = write(ofd, [packet bytes], [packet length]);
    int ok = (wrote == (ssize_t)[packet length]) && (fsync(ofd) == 0);
    close(ofd);
    if (!ok || rename([tmpPath fileSystemRepresentation], [finalPath fileSystemRepresentation]) != 0) {
        unlink([tmpPath fileSystemRepresentation]);
        return NO;
    }
    return YES;
}

static BOOL lumenContinuityOpenSettings(void)
{
    if (lumenContinuitySendRequest([NSDictionary dictionaryWithObject:@"open_settings" forKey:@"action"])) {
        return YES;
    }
    const char *out = getenv("LUMEN_OUT") ?: getenv("LUMEN_RUN") ?: getenv("XDG_RUNTIME_DIR");
    if (!out || out[0] != '/') return NO;
    NSString *path = [[NSString stringWithUTF8String:out] stringByAppendingPathComponent:@"show-settings"];
    return [@"continuity\n" writeToFile:path atomically:YES encoding:NSUTF8StringEncoding error:NULL];
}

// Sends one line to the Widgets broker within a tiny budget so a drag never stutters.
static BOOL lumenSendDragWake(NSDictionary *payload)
{
    NSData *json = [NSJSONSerialization dataWithJSONObject:payload options:0 error:NULL];
    if (!json) return NO;
    NSMutableData *line = [NSMutableData dataWithData:json];
    [line appendBytes:"\n" length:1];

    const char *dirs[] = { getenv("LUMEN_RUN"), getenv("XDG_RUNTIME_DIR") };
    for (int i = 0; i < 2; i++) {
        struct sockaddr_un addr;
        memset(&addr, 0, sizeof(addr));
        addr.sun_family = AF_UNIX;
        if (!dirs[i] || !dirs[i][0]) continue;
        int length = snprintf(addr.sun_path, sizeof(addr.sun_path), "%s/lumen-widgets.sock", dirs[i]);
        if (length <= 0 || (size_t)length >= sizeof(addr.sun_path)) continue;
        int fd = socket(AF_UNIX, SOCK_STREAM, 0);
        if (fd < 0) continue;
        fcntl(fd, F_SETFD, FD_CLOEXEC);
        struct timeval wait = { 0, 100000 };
        setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &wait, sizeof(wait));
        setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &wait, sizeof(wait));
        BOOL sent = NO;
        if (connect(fd, (struct sockaddr *)&addr, sizeof(addr)) == 0) {
            // Drain the greeting snapshot first, so closing does not reset the broker's side.
            char reply[65536];
            ssize_t got;
            NSDate *deadline = [NSDate dateWithTimeIntervalSinceNow:0.1];
            while ((got = recv(fd, reply, sizeof(reply), 0)) > 0 &&
                   !memchr(reply, '\n', (size_t)got) && [deadline timeIntervalSinceNow] > 0) {}
            sent = send(fd, [line bytes], [line length], MSG_NOSIGNAL) == (ssize_t)[line length];
        }
        close(fd);
        if (sent) return YES;
    }
    return NO;
}

static NSString *lumenDragMarkerPath(void)
{
    const char *run = getenv("LUMEN_RUN");
    if (!run || !run[0]) run = getenv("XDG_RUNTIME_DIR");
    if (!run || !run[0]) return nil;
    return [[NSString stringWithUTF8String:run] stringByAppendingPathComponent:@"lumen-widget-drag.json"];
}

// Wakes the desktop's drop-to-pin target. Without a broker socket, leaves a
// marker and starts Widgets without waiting for it.
static void lumenBeginWidgetDrag(NSArray *paths)
{
    NSDictionary *wake = [NSDictionary dictionaryWithObjectsAndKeys:@"wallpaper_drop_wake", @"op",
        [NSNumber numberWithBool:YES], @"active", paths, @"paths", nil];
    if (lumenSendDragWake(wake)) return;

    NSString *marker = lumenDragMarkerPath();
    NSData *json = [NSJSONSerialization dataWithJSONObject:[NSDictionary dictionaryWithObjectsAndKeys:
        [NSNumber numberWithBool:YES], @"active", paths, @"paths", nil] options:0 error:NULL];
    if (!marker || !json) return;
    NSString *tmp = [marker stringByAppendingFormat:@".%d.tmp", (int)getpid()];
    int fd = open([tmp fileSystemRepresentation], O_WRONLY | O_CREAT | O_TRUNC | O_CLOEXEC | O_NOFOLLOW, 0600);
    if (fd < 0) return;
    BOOL ok = fchmod(fd, 0600) == 0 && write(fd, [json bytes], [json length]) == (ssize_t)[json length];
    close(fd);
    if (!ok || rename([tmp fileSystemRepresentation], [marker fileSystemRepresentation]) != 0) {
        unlink([tmp fileSystemRepresentation]);
        return;
    }
    NSString *launcher = @"/usr/lib/lumenstep/show-notifications";
    if (![[LMFSNode nodeWithPath:launcher] isExecutable]) return;
    @try {
        [NSTask launchedTaskWithLaunchPath:launcher arguments:[NSArray arrayWithObject:@"--background-drain"]];
    } @catch (NSException *exception) {
        NSLog(@"Widget drag wake: %@", [exception reason]);
    }
}

static void lumenEndWidgetDrag(void)
{
    // Remove the marker first so a broker starting now cannot wake after the drag.
    NSString *marker = lumenDragMarkerPath();
    if (marker) unlink([marker fileSystemRepresentation]);
    lumenSendDragWake([NSDictionary dictionaryWithObjectsAndKeys:@"wallpaper_drop_wake", @"op",
        [NSNumber numberWithBool:NO], @"active", nil]);
}

#define favorites lumenFavoritesWithContinuity
#define favoritePath lumenFavoritePathWithContinuity
#define isInsideRoot lumenIsInsideRoot
#define isStrictlyInsideRoot lumenIsStrictlyInsideRoot

#import "FilesAssociations.inc"
#import "FilesTransfer.inc"
#import "FilesActivity.inc"
#import "FilesMedia.inc"
#import "FilesThumbnails.inc"
#import "FilesMarkdown.inc"
#import "FilesQuickLook.inc"
#include <fcntl.h>
#include <unistd.h>

static NSString *lumenDockNormalizeFolder(NSString *raw)
{
    if (![raw isKindOfClass:[NSString class]] || ![raw length]) return nil;
    NSString *path = [raw stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    if ([path hasPrefix:@"folder://"] || [path hasPrefix:@"file://"]) {
        NSURL *url = [NSURL URLWithString:path];
        if (!url) return nil;
        NSString *host = [url host];
        if ([host length] && ![[host lowercaseString] isEqual:@"localhost"]) return nil;
        path = [url path];
    }
    if (![path hasPrefix:@"/"]) return nil;
    path = [path stringByStandardizingPath];
    while ([path length] > 1 && [path hasSuffix:@"/"]) {
        path = [path substringToIndex:[path length] - 1];
    }
    return path;
}

static NSString *lumenDockConfigPath(void)
{
    const char *xdg = getenv("XDG_CONFIG_HOME");
    NSString *base = nil;
    if (xdg && xdg[0] == '/') {
        base = [NSString stringWithUTF8String:xdg];
    } else {
        base = [NSHomeDirectory() stringByAppendingPathComponent:@".config"];
    }
    return [[base stringByAppendingPathComponent:@"lumenstep"] stringByAppendingPathComponent:@"dock.json"];
}

static void lumenDockLoadState(NSString *dockPath, NSMutableArray *apps, NSMutableArray *folders, BOOL *hasExplicitApps)
{
    *hasExplicitApps = NO;
    [apps removeAllObjects];
    [folders removeAllObjects];
    NSData *data = [NSData dataWithContentsOfFile:dockPath];
    if (!data) return;
    id json = [NSJSONSerialization JSONObjectWithData:data options:0 error:NULL];
    NSMutableSet *seenApps = [NSMutableSet set];
    NSMutableSet *seenFolders = [NSMutableSet set];
    if ([json isKindOfClass:[NSArray class]]) {
        *hasExplicitApps = YES;
        for (id item in json) {
            if (![item isKindOfClass:[NSString class]]) continue;
            if ([item hasPrefix:@"folder://"] || [item hasPrefix:@"file://"]) {
                NSString *norm = lumenDockNormalizeFolder(item);
                if (norm && ![seenFolders containsObject:norm]) {
                    [seenFolders addObject:norm];
                    [folders addObject:[NSDictionary dictionaryWithObjectsAndKeys:norm, @"path", @"recent", @"sort", nil]];
                }
            } else if (![seenApps containsObject:item]) {
                [seenApps addObject:item];
                [apps addObject:item];
            }
        }
    } else if ([json isKindOfClass:[NSDictionary class]]) {
        id rawApps = [json objectForKey:@"apps"];
        if ([rawApps isKindOfClass:[NSArray class]]) {
            *hasExplicitApps = YES;
            for (id item in rawApps) {
                if (![item isKindOfClass:[NSString class]]) continue;
                if ([item hasPrefix:@"folder://"] || [item hasPrefix:@"file://"]) {
                    NSString *norm = lumenDockNormalizeFolder(item);
                    if (norm && ![seenFolders containsObject:norm]) {
                        [seenFolders addObject:norm];
                        [folders addObject:[NSDictionary dictionaryWithObjectsAndKeys:norm, @"path", @"recent", @"sort", nil]];
                    }
                } else if (![seenApps containsObject:item]) {
                    [seenApps addObject:item];
                    [apps addObject:item];
                }
            }
        }
        id rawFolders = [json objectForKey:@"folders"];
        if ([rawFolders isKindOfClass:[NSArray class]]) {
            for (id item in rawFolders) {
                NSString *norm = nil;
                NSString *sort = @"recent";
                if ([item isKindOfClass:[NSString class]]) {
                    norm = lumenDockNormalizeFolder(item);
                } else if ([item isKindOfClass:[NSDictionary class]]) {
                    NSString *cand = [item objectForKey:@"path"] ?: [item objectForKey:@"uri"];
                    norm = lumenDockNormalizeFolder(cand);
                    id rawSort = [item objectForKey:@"sort"];
                    if ([rawSort isKindOfClass:[NSString class]] && [rawSort isEqual:@"name"]) sort = @"name";
                }
                if (norm && ![seenFolders containsObject:norm]) {
                    [seenFolders addObject:norm];
                    [folders addObject:[NSDictionary dictionaryWithObjectsAndKeys:norm, @"path", sort, @"sort", nil]];
                }
            }
        }
    }
}

static BOOL lumenIsFolderPinnedToDock(NSString *path)
{
    NSString *norm = lumenDockNormalizeFolder(path);
    if (!norm) return NO;
    NSMutableArray *apps = [NSMutableArray array];
    NSMutableArray *folders = [NSMutableArray array];
    BOOL explicitApps = NO;
    lumenDockLoadState(lumenDockConfigPath(), apps, folders, &explicitApps);
    for (NSDictionary *entry in folders) {
        if ([[entry objectForKey:@"path"] isEqual:norm]) return YES;
    }
    return NO;
}

static BOOL lumenToggleFolderPinnedToDock(NSString *path, BOOL *outPinned)
{
    NSString *norm = lumenDockNormalizeFolder(path);
    if (!norm) return NO;
    NSString *dockPath = lumenDockConfigPath();
    NSString *dir = [dockPath stringByDeletingLastPathComponent];
    NSFileManager *fm = [NSFileManager defaultManager];
    if (![fm createDirectoryAtPath:dir withIntermediateDirectories:YES attributes:nil error:NULL]) {
        return NO;
    }
    NSMutableArray *apps = [NSMutableArray array];
    NSMutableArray *folders = [NSMutableArray array];
    BOOL explicitApps = NO;
    lumenDockLoadState(dockPath, apps, folders, &explicitApps);

    NSUInteger found = NSNotFound;
    for (NSUInteger i = 0; i < [folders count]; i++) {
        if ([[[folders objectAtIndex:i] objectForKey:@"path"] isEqual:norm]) {
            found = i;
            break;
        }
    }
    BOOL pinnedNow = NO;
    if (found != NSNotFound) {
        [folders removeObjectAtIndex:found];
    } else {
        [folders addObject:[NSDictionary dictionaryWithObjectsAndKeys:norm, @"path", @"recent", @"sort", nil]];
        pinnedNow = YES;
    }

    id payload = nil;
    if (![folders count] && explicitApps) {
        payload = apps;
    } else if (explicitApps) {
        payload = [NSDictionary dictionaryWithObjectsAndKeys:apps, @"apps", folders, @"folders", nil];
    } else {
        payload = [NSDictionary dictionaryWithObject:folders forKey:@"folders"];
    }
    NSData *encoded = [NSJSONSerialization dataWithJSONObject:payload options:0 error:NULL];
    if (!encoded) return NO;

    NSString *tmpl = [dir stringByAppendingPathComponent:@".dock.json.XXXXXX"];
    const char *tmplC = [tmpl fileSystemRepresentation];
    size_t len = strlen(tmplC);
    char *buf = malloc(len + 1);
    if (!buf) return NO;
    memcpy(buf, tmplC, len + 1);
    int fd = mkstemp(buf);
    if (fd < 0) {
        free(buf);
        return NO;
    }
    const uint8_t *bytes = [encoded bytes];
    size_t rem = [encoded length];
    BOOL ok = YES;
    while (rem > 0) {
        ssize_t n = write(fd, bytes, rem);
        if (n < 0) {
            if (errno == EINTR) continue;
            ok = NO;
            break;
        }
        bytes += n;
        rem -= (size_t)n;
    }
    if (ok && fsync(fd) != 0) ok = NO;
    if (close(fd) != 0) ok = NO;
    if (ok) {
        if (rename(buf, [dockPath fileSystemRepresentation]) != 0) ok = NO;
    }
    if (!ok) unlink(buf);
    free(buf);
    if (ok && outPinned) *outPinned = pinnedNow;
    return ok;
}

@interface NSObject (FilesDragModifiers)
- (NSUInteger)lumenDraggingModifierFlags;
@end

static inline NSInteger segmentIndexForViewMode(FilesViewMode mode)
{
    return mode == ViewGrid ? 0 : (mode == ViewList ? 1 : 2);
}

static inline FilesViewMode viewModeForSegmentIndex(NSInteger idx)
{
    return idx == 0 ? ViewGrid : (idx == 1 ? ViewList : ViewColumns);
}

@class FilesDemo;
@class FilesHistoryBarView;
@class FilesHistoryComparison;

@interface FilesMotionBox : NSObject {
@public
    LMControlMotion motion;
}
@end
@implementation FilesMotionBox
@end

@interface FilesStarBarButton : LMBarButton {
@public
    BOOL starFilled;
}
@end

@implementation FilesStarBarButton
- (BOOL)sendAction:(SEL)theAction to:(id)theTarget
{
    if ([self isEnabled] && !starFilled) [self pulseSymbol];
    return [super sendAction:theAction to:theTarget];
}
- (void)acknowledgePress
{
    if ([self isEnabled] && ![self isHiddenOrHasHiddenAncestor] && !starFilled) [self pulseSymbol];
    [super acknowledgePress];
}
- (void)drawRect:(NSRect)dirtyRect
{
    NSRect box = [self bounds];
    BOOL enabled = [self isEnabled];
    LMControlUpdate(&motion, self, enabled, hover, held || [[self cell] isHighlighted], starFilled || marked);
    if (LMSpringAdvance(&symbolPulse, LMMotionNow())) LMRequestFrame(self, &motion.requested);
    NSRect face = NSInsetRect(box, LMStrokeFocus, LMStrokeFocus);
    CGFloat press = MAX(0.0, motion.press.value);
    CGFloat baseRadius = marked ? LMRadiusControlSelected : LMRadiusControl;
    CGFloat activeRadius = marked ? LMRadiusControl : LMRadiusControlPressed;
    CGFloat radius = LMInterpolateRadius(baseRadius, activeRadius, press);
    NSBezierPath *path = [NSBezierPath bezierPathWithRoundedRect:face xRadius:radius yRadius:radius];
    BOOL fillSelected = marked && !hideSelectedBg;
    if (barOutlined && !fillSelected) {
        [LMRawColor(enabled ? palette.controlBg : palette.disabledButtonBg) setFill];
        [path fill];
    } else if (fillSelected) {
        [LMRawColor(palette.accentSoft) setFill];
        [path fill];
    }
    if (motion.wash.value > 0.0) {
        [[LMRawColor(palette.ink) colorWithAlphaComponent:motion.wash.value] setFill];
        [path fill];
    }
    if (barOutlined && !fillSelected) {
        [LMRawColor(enabled ? palette.outline : palette.disabledButtonBorder) setStroke];
        [path setLineWidth:LMStrokeRule];
        [path stroke];
    }
    if ([[self window] isKeyWindow] && [[self window] firstResponder] == self) {
        [LMRawColor(palette.accentText) setStroke];
        [path setLineWidth:LMStrokeFocus];
        [path stroke];
    }
    unsigned inkHex = !enabled ? palette.disabledText : (marked ? palette.accentText : palette.ink);
    NSFont *font = marked ? LMFont([[self font] pointSize], YES) : [self font];
    NSDictionary *attrs = [NSDictionary dictionaryWithObjectsAndKeys:
        font, NSFontAttributeName, LMRawColor(inkHex), NSForegroundColorAttributeName, nil];
    CGFloat starBase = 15.0;
    CGFloat iconReserve = starBase + LMSpace2;
    NSString *s = LMFit([self title] ?: @"", MAX(0, NSWidth(box) - iconReserve - LMSpace2), attrs);
    NSSize size = [s sizeWithAttributes:attrs];
    CGFloat totalW = iconReserve + size.width;
    CGFloat startX = round(NSMidX(box) - totalW * 0.5);
    BOOL rtl = LMViewIsRTL(self);
    CGFloat starScale = 1.0 - (LMReducedMotion() ? 0.0 : LMSpringCompression * press);
    NSRect slot = LMLogicalRect(box, NSMakeRect(startX, NSMidY(box) - starBase * 0.5, starBase, starBase), rtl);
    CGFloat inset = starBase * (1.0 - starScale) * 0.5;
    unsigned bgHex = fillSelected ? palette.accentSoft : palette.controlBg;
    LMDrawAnimatedStar(NSInsetRect(slot, inset, inset),
                       [self symbolProgress], [self symbolPulseProgress], palette, bgHex);
    NSRect labelRect = LMLogicalRect(box,
        NSMakeRect(startX + iconReserve, round(NSMidY(box) - size.height * 0.5), size.width, size.height), rtl);
    [s drawAtPoint:labelRect.origin withAttributes:attrs];
}
@end

@interface FilesLocationButton : LMBarButton {
@public
    FilesDemo *filesOwner;
}
@end

@interface FilesViewSegments : LMSegments
@end

@implementation FilesViewSegments
- (void)drawSymbolAtIndex:(NSInteger)index inRect:(NSRect)rect color:(NSColor *)color
{
    LMIcon icon = (index == 0) ? LMIconGrid : (index == 1 ? LMIconList : LMIconColumns);
    LMDrawIcon(icon, rect, color, LMViewIsRTL(self));
}
@end

@interface FilesFieldBox : NSView {
@public
    LMPalette palette;
    BOOL focused;
    BOOL hasError;
    LMIcon leadIcon;
    NSTextField *ownedField;
}
- (void)layoutField:(NSTextField *)field actionButton:(NSButton *)btn showAction:(BOOL)showAction rtl:(BOOL)rtl;
@end

@implementation FilesFieldBox
- (BOOL)isFlipped { return YES; }
- (void)mouseDown:(NSEvent *)event
{
    (void)event;
    if (ownedField && [ownedField window]) {
        [[ownedField window] makeFirstResponder:ownedField];
    }
}
- (void)layoutField:(NSTextField *)field actionButton:(NSButton *)btn showAction:(BOOL)showAction rtl:(BOOL)rtl
{
    NSRect b = [self bounds];
    CGFloat w = NSWidth(b), h = NSHeight(b);
    CGFloat lead = 30.0;
    CGFloat trail = showAction ? 30.0 : 10.0;
    [btn setHidden:!showAction];
    if (showAction) {
        NSRect btnRect = LMLogicalRect(b, NSMakeRect(w - 28, round((h - 24) * 0.5), 24, 24), rtl);
        if (!NSEqualRects([btn frame], btnRect)) [btn setFrame:btnRect];
    }
    CGFloat fh = 20.0;
    NSRect fr = LMLogicalRect(b, NSMakeRect(lead, round((h - fh) * 0.5), MAX(32, w - lead - trail), fh), rtl);
    NSTextAlignment wantAlign = rtl ? NSRightTextAlignment : NSLeftTextAlignment;
    if ([field alignment] != wantAlign && ![field currentEditor]) {
        [field setAlignment:wantAlign];
    }
    if (!NSEqualRects([field frame], fr)) {
        [field setFrame:fr];
    }
}
- (void)drawRect:(NSRect)dirty
{
    (void)dirty;
    NSRect b = [self bounds];
    if (NSIsEmptyRect(b)) return;
    BOOL rtl = LMViewIsRTL(self);
    CGFloat inset = (focused || hasError) ? 1.0 : 0.5;
    CGFloat rad = (leadIcon == LMIconSearch) ? MIN(NSWidth(b), NSHeight(b)) * 0.5 : (CGFloat)LMRadiusField;
    NSBezierPath *box = [NSBezierPath bezierPathWithRoundedRect:NSInsetRect(b, inset, inset)
                                                        xRadius:MAX(0, rad - inset) yRadius:MAX(0, rad - inset)];
    unsigned wellHex = focused ? palette.canvas : (palette.fieldBg ? palette.fieldBg : palette.controlBg);
    [LMRawColor(wellHex) setFill];
    [box fill];
    if (ownedField && [ownedField currentEditor]) {
        [[ownedField currentEditor] setBackgroundColor:LMRawColor(palette.canvas)];
    }
    unsigned borderHex = hasError ? palette.critical
        : (focused ? palette.accentFocus : (palette.fieldBorder ? palette.fieldBorder : palette.outline));
    [LMRawColor(borderHex) setStroke];
    [box setLineWidth:(focused || hasError) ? LMStrokeFocus : LMStrokeRule];
    [box stroke];

    NSRect iconRect = LMLogicalRect(b, NSMakeRect(leadIcon == LMIconSearch ? 10 : 8, round(NSMidY(b) - 8), 16, 16), rtl);
    unsigned iconHex = hasError ? palette.critical : (focused ? palette.accentText : palette.mutedStrong);
    LMDrawIcon(leadIcon, iconRect, LMRawColor(iconHex), rtl);
}
@end

@interface FilesTabButton : LMTabItemButton {
@public
    FilesDemo *filesOwner;
    NSUInteger tabIndex;
}
@end

@interface FilesTabStrip : NSView <LMTabStripDragDelegate> {
@public
    FilesDemo *filesOwner;
    LMTabScrollView *tabScroll;
    LMTabDocumentView *docView;
    LMPillMark *pillMark;
    NSMutableArray *tabButtons;
    NSMutableArray *closeButtons;
    LMBarButton *plusButton;
    LMTabOverflowButton *allTabsButton;
    NSArray *cachedTabs;
    NSUInteger lastTabCount;
    NSUInteger lastActiveIdx;
    CGFloat lastWidth;
    CGFloat stride;
    NSInteger hoveredIndex;
    NSInteger dropIndex;
}
- (id)initWithOwner:(FilesDemo *)owner;
- (void)syncTabs:(NSArray *)tabs activeIndex:(NSUInteger)activeIdx palette:(LMPalette)p rtl:(BOOL)rtl animated:(BOOL)animated;
- (NSRect)tabRectAtIndex:(NSUInteger)idx inView:(NSView *)targetView;
- (BOOL)cancelTabDrag;
@end

@interface FilesDemo : NSView <NSTextFieldDelegate, LMAccessibleCollection, LMTransitionLayout, RunLoopEvents, LMSplitButtonMenuProvider, LMFormSheetValidator, FilesServerOwner>
{
    NSMutableArray *tabs;
    NSUInteger activeTabIndex;
    NSMutableArray *favoritePaths;
    NSArray *recentRecords;
    LMSelection *pendingRecentSelection;
    CGFloat pendingRecentScroll;
    NSDictionary *recentGroups, *recentTimes;
    NSUInteger recentGeneration;
    BOOL recentEnabled, keepRecentOrder;
    LMBarButton *revealButton;
    NSString *dragFavorite;
    LMTypeToFind finding;
    BOOL reordering;
    NSUInteger insertion;
    CGFloat sidebarOffset;
    BOOL inspectorVisible, showTime;
    LMTableColumns *listColumns;
    LMBarButton *columnButton;
    NSString *resizingColumn;
    CGFloat resizeX, resizeWidth;
    LMTransition *inspectorMotion;
    CGFloat inspectorProgress;
    BOOL showTabBar;
    BOOL showHidden;
    BOOL showIconPreviews;
    BOOL restoreTabs;
    BOOL restoredInitialTabs;
    CGFloat separateTabHeight;

    NSArray *items;
    FSNode *selection;
    LMSelection *collection;
    NSInteger pendingStep;
    NSString *failedPath;
    BOOL secondary;
    LMWaitPhase folderPhase;
    int folderFailure;
    double folderSince;
    BOOL waitingShown, answersQueued, answering, readAgain, selectionPending, renameRevealed;
    NSUInteger planning;
    LMBarButton *waitingRetryButton, *waitingBackButton;
    NSString *pendingReveal;
    NSArray *pendingMade;
    NSSet *madeBeside;
    LMOpener *opening;
    BOOL openingShown;
    FilesServer *connecting, *pendingServer;
    LMFormSheet *serverSheet;
    NSTimer *driveTimer;
    NSTimer *continuityTimer;
    NSImage *thumbnail;
    NSInteger pdfPageCount;
    NSUInteger pictureIndex;        // where the last selection was, and which way it went
    BOOL picturesBackward;
    NSString *textSnippet;
    NSUInteger textLineCount;
    NSUInteger mediaProbeGeneration;
    double mediaDuration;
    int mediaWidth;
    int mediaHeight;
    BOOL mediaThumbnailIsVideo;
    NSString *mediaArtist;
    LumenQuickLookWindow *previewWindow;

    FilesTabStrip *tabStrip;
    LMBarButton *backButton, *forwardButton, *upButton;
    FilesLocationButton *locationButton;
    LMBarButton *copyLocationButton;
    FilesViewSegments *viewSegments;
    LMSegments *scopeSegments;
    LMBarButton *newTabButton, *activityButton, *inspectorButton;
    LMSplitButton *extractArchiveButton;
    LMBarButton *restoreTrashButton, *emptyTrashButton;
    LMBarButton *locationsButton, *modeButton;
    LMPaneDivider *sidebarDivider;
    LMPanePreferences sidebarPrefs, sidebarBeforeDrag;
    NSRect sidebarFrame;
    CGFloat sidebarStartWidth;
    BOOL resizingSidebar;

    FilesFieldBox *searchContainer;
    LMBarField *searchField;
    LMBarButton *clearSearchButton;
    BOOL suppressSearchNotify;

    FilesFieldBox *pathContainer;
    LMBarField *pathField;
    LMBarButton *pathCopyButton, *pathGoButton, *pathCancelButton;
    BOOL pathEditing;
    BOOL pathEditError;
    BOOL committingPathEdit;
    BOOL suppressNextPathCommit;
    LMSpring pathErrorSpring;
    NSTimeInterval pathErrorRequested;

    LMBarField *inlineEditField;
    NSString *renamingPath;
    NSRect renamingRect;
    BOOL renameError;
    BOOL committingRename;
    BOOL suppressNextRenameCommit;
    LMSpring renameErrorSpring;
    NSTimeInterval renameErrorRequested;

    LMRevealView *inspectorControlsClip;
    LMBarButton *inspectorQuickLookButton;
    LMBarButton *inspectorArchiveButton;
    LMBarButton *inspectorOpenWithButton;
    FilesStarBarButton *inspectorFavoriteButton;
    LMBarButton *inspectorDeleteButton;

    LMFormSheet *activeArchiveFormSheet;
    BOOL archiveSheetIsExtract;
    BOOL archiveExtractSelective;
    LMChoice *archiveFormatChoice;
    LMChoice *archiveDestinationChoice;
    NSArray *pendingArchiveSources;
    NSArray *pendingArchiveDestDirs;
    NSString *pendingExtractArchiveFile;
    NSArray *pendingExtractInnerPaths;

    // The open Write, Create or Format sheet and what its menus stand for.
    LMFormSheet *imageSheet;
    LMChoice *imageDriveChoice, *imageFolderChoice, *formatUseChoice;
    NSArray *imageDrives, *imageFolders;
    NSArray *formatUses;        // for each drive of the Format sheet, what it can be used with
    NSString *imagePath, *imageStamp;
    // Read with the drives, off the main thread: which drives hold each
    // folder, the room each folder has, and whether the image is for a disc.
    NSDictionary *imageHeld, *imageRoom;
    BOOL imageForDisc;
    FilesInstaller *imageInstaller;
    FilesTransfer *reviewedDiskJob;
    BOOL findingDrives, openingImage;

    LMProgress *directoryProgress;
    LMProgress *transferProgress;
    NSString *unreadableFolder;
    NSRect transferStatusRect, unreadableRect;
    LMBarButton *footerCancelButton;

    NSScroller *sidebarScroller;
    NSScroller *contentScroller;
    NSScroller *columnHScroller;
    NSMutableArray *columnVScrollers;

    NSMutableDictionary *sidebarRowMotions;
    NSString *hoveredSidebarKey;
    NSString *pressedSidebarKey;
    LMSpring sidebarMarkY;
    NSTimeInterval sidebarMarkRequested;
    CGFloat sidebarMarkOffset;
    CGFloat sidebarMarkX;
    BOOL sidebarMarkReady;

    NSMutableDictionary *itemRowMotions;
    NSString *hoveredItemKey;
    NSTrackingRectTag surfaceHoverTrack;

    NSArray *reviewedDeletion;
    NSString *renameStamp;
    NSString *contextTargetPath;

    BOOL compactInspector;
    CGFloat previousWidth;
    BOOL pendingCollapse;
    LMActivity *sendingToNotes;
    BOOL dragArmed;
    NSPoint dragStart;
    NSString *dragCandidatePath;

    FilesDropTargetKind dropTargetKind;
    NSString *dropTargetPath;
    NSString *dropHint;
    NSString *favoriteDropHeading; // Short action label when the full hint does not fit.
    BOOL dropMove;
    NSRect dropTargetRect;
    // The folder or tab a paused drag would open, and the timer that opens it.
    NSString *hoverFolder, *springKey;
    NSUInteger hoverTab;
    NSTimer *springTimer;
    // Where the drag rested, and what it carries, for the preview after opening.
    NSPoint springPoint;
    NSArray *springPaths;
    BOOL springHeld;

    NSString *statusMessage;
    FilesTab *gridGestureTab;
    NSString *gridGesturePath, *gridGestureKey;
    CGFloat gridGestureOffset, gridGestureFraction;
    NSTimer *statusTimer;
    NSOperationQueue *directoryReads;

    int watchFD;
    NSUInteger watchList;           // Counts the watch lists opened, to tell a late answer for an old one.
    NSMutableSet *watchesComing;    // Folders a reader thread is adding to the list.
    BOOL watchRegistered;
    BOOL closingWindow;
    NSMutableDictionary *watchedPathsByWD;
    NSMutableDictionary *watchDescriptorsByPath;
    NSTimer *watchRefreshTimer;
    BOOL pendingWatchRefresh;
    BOOL forceInspectorReload;
    NSUInteger prevSelectedCount;

    // File History state and controls (FilesHistory.inc).
    BOOL historyActive;
    BOOL historyChangedHereOnly;
    BOOL historyShowRemoved;
    BOOL historyCovered;
    BOOL historyLoading;
    NSString *historyMilestoneId;
    NSArray *historyMilestones;
    NSArray *historyNodesCache;
    NSString *historyNodesCacheKey;
    NSString *historyDesiredSelectionLive;
    LMTransition *historyBarMotion;
    CGFloat historyBarProgress;
    NSTimeInterval historyToggleBegan;
    LMRevealView *historyBarClip;
    FilesHistoryBarView *historyBarView;
    LMBarButton *historyButton;
    LMSplitButton *restoreHistoryButton;
    id historySplitMenuProvider;
    LMBarButton *inspectorCompareButton;
    FilesHistoryComparison *historyComparison;
    NSMutableArray *historyHiddenSubviews;
    NSDictionary *historyCompareTexts;
    NSDictionary *historyComparePaths;
    NSDictionary *historyCompareDates;
    NSString *historyCompareLivePath;
    NSString *historyCompareCurrentText;
    NSArray *historyPendingRestorePlan;
    NSString *historyPendingDestDir;
    NSArray *historyPendingRestoreItems;
    NSArray *historyDestPaths;
    LMFormSheet *historyRestoreSheet;
    LMChoice *historyDestChoice;
    NSString *historySaveCopyText;
    NSDate *historySaveCopyDate;
    NSString *historySaveCopyName;
}
- (id)initWithFrame:(NSRect)frame secondary:(BOOL)isSecondary;
- (void)refresh;
- (void)reloadFolder:(id)sender;
- (void)syncDirectoryWatches;
- (void)teardownDirectoryWatches;
- (void)useCurrentViewAsDefault:(id)sender;
- (void)resetCurrentFolderView:(id)sender;
- (CGFloat)scrollLimit;
- (void)showStatus:(NSString *)message;
- (void)showStatus:(NSString *)message duration:(NSTimeInterval)seconds;
- (BOOL)isBrowsingHistory;
- (BOOL)isHistoryComparisonOpen;
- (CGFloat)historyBarTargetHeight;
- (CGFloat)historyBarVisibleHeight;
- (void)historyTransitionProgress:(CGFloat)progress;
- (void)enterHistoryModeForPath:(NSString *)optionalPath;
- (void)exitHistoryMode;
- (void)toggleHistoryMode:(id)sender;
- (void)browseEarlierVersionsContext:(id)sender;
- (void)historyFolderDidChange;
- (BOOL)canCompareSelectedWithCurrent;
- (void)compareSelectedWithCurrent:(id)sender;
- (void)dismissHistoryComparison;
- (NSArray *)restorableHistoryItems;
- (void)restoreHistoryDefault:(id)sender;
- (void)restoreHistoryCopy:(id)sender;
- (void)restoreHistoryToFolder:(id)sender;
- (void)toggleHistoryChangedHere:(id)sender;
- (void)toggleHistoryShowRemoved:(id)sender;
- (void)historyStepEarlier:(id)sender;
- (void)historyStepLater:(id)sender;
- (NSString *)historyFooterLabel;
- (NSArray *)historySubnodesOfPath:(NSString *)dirPath;
- (NSInteger)historyTargetIndexForStep:(NSInteger)dir;
- (void)requestHistoryListingPreservingSelection:(BOOL)keepSelection;
- (void)beginHistoryRestoreItems:(NSArray *)itemsToRestore toDirectory:(NSString *)destDir copyOnly:(BOOL)copyOnly;
- (void)executeHistoryRestorePlan:(NSArray *)plan destDir:(NSString *)destDir mode:(NSString *)mode;
- (void)setupHistoryUI;
- (void)teardownHistoryState;
- (void)trashPaths:(NSArray *)paths;
+ (void)releaseVolume:(NSArray *)request;
- (void)readFolderPhase;
- (BOOL)isOpeningPath:(NSString *)path;
- (void)revealWhenListed:(NSString *)path;
- (void)selectMade:(NSArray *)paths;
- (void)takePendingMade;
- (BOOL)catchUpWith:(NSString *)path;
- (void)layoutWaitingControls:(LMPalette)p;
- (void)takePendingReveal;
- (void)stopOpening:(id)sender;
- (void)step:(NSInteger)delta;
- (void)goBack:(id)sender;
- (void)goForward:(id)sender;
- (void)selectNodeAtIndex:(NSUInteger)idx extend:(BOOL)extend toggle:(BOOL)toggle;
- (void)syncSelection;
- (void)collectionChanged;
- (void)restoreVisit:(NSDictionary *)visit;
- (NSDictionary *)visit;
- (NSRect)itemRect:(NSUInteger)i;
- (BOOL)inRecents;
- (void)reloadFolder:(id)sender;
- (LMCollectionLayout)collectionLayout;
- (void)addZoomCommandsToMenu:(NSMenu *)menu;
- (void)startBatch:(NSArray *)itemsToRun name:(NSString *)name history:(NSInteger)direction;
- (void)openNewTabAtPath:(NSString *)path;
- (void)selectTabAtIndex:(NSUInteger)index;
- (void)closeTabAtIndex:(NSUInteger)index;
- (void)newTab:(id)sender;
- (void)installCommands;
- (void)select:(FSNode *)node;
- (void)scrollSelectionIntoView:(NSUInteger)index;
- (void)ensureColumnVisible;
- (void)clearSearch:(id)sender;
- (CGFloat)columnWidth;
- (NSArray *)columnPaths;
- (void)openSelected:(id)sender;
- (void)openNode:(FSNode *)node sender:(id)sender;
- (void)showInspectorOpenWithMenu:(id)sender;
- (void)openWithMenuAction:(NSMenuItem *)sender;
- (void)setDefaultAppMenuAction:(NSMenuItem *)sender;
- (void)openDefaultAppsSettings:(id)sender;
- (NSMenu *)openWithSubmenuForNodes:(NSArray *)nodes;
- (void)toggleInspector:(id)sender;
- (void)switchViewMode:(FilesViewMode)mode;
- (void)applySortKey:(FilesSortKey)key toggleIfSame:(BOOL)toggle;
- (void)navigate:(NSString *)path record:(BOOL)record;
- (void)revealFile:(NSString *)target;
- (void)consumeReveal;
- (void)enterDirectory:(NSString *)path record:(BOOL)record;
- (void)goUp:(id)sender;
- (void)beginPathEdit:(id)sender;
- (void)endPathEditAndFocusSelf:(BOOL)focusSelf;
- (void)commitPathEdit:(id)sender;
- (void)beginRenameSelected:(id)sender;
- (void)endRenameAndFocusSelf:(BOOL)focusSelf;
- (void)commitRename:(id)sender;
- (void)createNewFolder:(id)sender;
- (void)copyPath:(id)sender;
- (void)copyCurrentFolderPath:(id)sender;
- (void)cut:(id)sender;
- (void)copy:(id)sender;
- (void)paste:(id)sender;
- (void)duplicateSelected:(id)sender;
- (void)trashSelected:(id)sender;
- (void)restoreSelectedFromTrash:(id)sender;
- (void)emptyTrash:(id)sender;
- (NSArray *)everythingInTrash:(NSString *)trash;
- (BOOL)trashHoldsAnything:(NSString *)trash;
- (void)showUnreadable:(id)sender;
- (void)reviewDeletion:(NSArray *)nodes;
- (void)reviewDeletionOf:(NSArray *)batch named:(NSArray *)names;
- (void)make:(NSDictionary *)what at:(NSString *)path;
- (void)stagePaths:(NSArray *)staged cut:(BOOL)isCut;
- (void)cancelSpring;
- (NSDragOperation)previewDropAt:(NSPoint)p paths:(NSArray *)paths sender:(id<NSDraggingInfo>)sender;
- (BOOL)presentCollisionStep;
- (BOOL)reviewExpectedCollisions;
- (void)runNextTransfer;
- (BOOL)presentCollisionBatch;
- (BOOL)presentCollisionFor:(FilesTransfer *)item kind:(FilesDecision)kind;
- (void)deleteSelectedPermanently:(id)sender;
- (void)toggleHiddenFiles:(id)sender;
- (void)toggleIconPreviews:(id)sender;
- (void)toggleRestoreTabs:(id)sender;
- (void)persistState;
- (void)selectAll:(id)sender;

- (BOOL)hasClipboardFiles;
- (void)revealFocus;
- (BOOL)findByTyping:(NSEvent *)event;
- (BOOL)isPathCut:(NSString *)path;
- (void)layoutControls;
- (void)rebuildKeyViewLoop;
- (CGFloat)headerHeight;
- (CGFloat)navigationWidth;
- (void)locations:(id)sender;
- (NSRect)renameFieldRectForNode:(FSNode *)node;
- (CGFloat)workTop;
- (CGFloat)actionBarHeight;
- (CGFloat)toolbarHeight;
- (CGFloat)reviewHeaderHeight;
- (CGFloat)contentTop;
- (CGFloat)contentStartX;
- (CGFloat)bodyWidth;
- (CGFloat)inspectorWidth;
- (NSRect)sidebarRect;
- (BOOL)pointInSidebar:(NSPoint)p;
- (CGFloat)sidebarViewportHeight;
- (CGFloat)sidebarContentHeight;
- (CGFloat)sidebarScrollLimit;
- (CGFloat)sidebarScrollerWidth;
- (BOOL)showsContentScroller;
- (CGFloat)contentScrollerWidth;
- (CGFloat)contentItemsStartX;
- (CGFloat)contentBodyWidth;
- (BOOL)showsColumnHScroller;
- (CGFloat)columnBodyHeight;
- (CGFloat)columnContentHeightForNodes:(NSArray *)colNodes;
- (CGFloat)columnScrollLimitForNodes:(NSArray *)colNodes;
- (CGFloat)columnScrollerWidthForNodes:(NSArray *)colNodes;
- (void)updateScrollers;
- (NSString *)sidebarRowKeyAt:(NSPoint)p outPath:(NSString **)outPath;
- (NSString *)pinnableFolderPath;
- (NSString *)dockPinnableFolderPath:(NSString *)candidate;
- (void)togglePinDock:(id)sender;
- (void)toggleContextPinDock:(id)sender;
- (NSString *)keepableDesktopPath:(NSString *)candidate;
- (NSString *)localDesktopPath:(NSString *)candidate kinds:(NSArray *)kinds;
- (NSString *)selectedDesktopPath;
- (void)keepOnDesktop:(id)sender;
- (void)keepContextOnDesktop:(id)sender;
- (NSArray *)nodesForColumnPath:(NSString *)dirPath atIndex:(NSUInteger)colIdx;
- (CGFloat)columnOffsetForPath:(NSString *)dirPath;
- (void)completePathInput;
- (void)copyPathString:(NSString *)text label:(NSString *)label;
- (FilesMotionBox *)motionBoxForSidebarKey:(NSString *)key create:(BOOL)create;
- (FilesMotionBox *)motionBoxForItemKey:(NSString *)key create:(BOOL)create;
- (void)chooseColumns:(id)sender;
- (void)loadList:(NSDictionary *)saved;
- (void)loadFavorites;
- (void)showActivity:(id)sender;
- (void)cancelTransfer:(id)sender;
- (void)favoritesChanged:(NSNotification *)note;
- (void)drawDropOutline:(NSRect)rect radius:(CGFloat)radius;
- (NSArray *)locationNames;
- (NSArray *)selectedNodes;
- (NSString *)favoriteName:(NSString *)path;
- (NSMenu *)lumenContextMenuForEvent:(NSEvent *)event;
- (NSMenu *)locationContextMenu;
- (NSMenu *)tabContextMenuForIndex:(NSUInteger)idx;
- (void)moveTabFromIndex:(NSUInteger)fromIdx toIndex:(NSUInteger)toIdx;
- (void)detachTabAtIndex:(NSUInteger)idx;
- (void)openBesidePath:(NSString *)path;
+ (FilesDemo *)demoInWindow:(NSWindow *)win;
+ (FilesDemo *)bestWindow;
+ (FilesDemo *)createDocumentWindowWithSize:(NSSize)size template:(FilesDemo *)source;
+ (BOOL)handleOpenURLs:(NSArray *)urls action:(NSString *)action options:(NSDictionary *)options;
+ (BOOL)handleActivateWithOptions:(NSDictionary *)options;
+ (NSDictionary *)handleMCPContext;
+ (NSDictionary *)handleMCPPerform:(NSString *)op arguments:(NSDictionary *)args;
+ (NSDictionary *)openForAssistant:(NSString *)raw operation:(NSString *)op;
+ (NSDictionary *)showForAssistant:(NSString *)path operation:(NSString *)op;
- (NSDictionary *)mcpOpenFolder:(NSString *)raw;
- (BOOL)isBusyForExternalOpen;
- (void)ensureInspectorVisible:(BOOL)animated;
- (BOOL)openTargets:(NSArray *)urls action:(NSString *)action reuseInitialTab:(BOOL)reuseInitialTab animatedInspector:(BOOL)animatedInspector;
- (void)consumeColdOpenTargets;
- (BOOL)lumenOpenURLs:(NSArray *)urls action:(NSString *)action options:(NSDictionary *)options;
- (BOOL)lumenActivateWithOptions:(NSDictionary *)options;
- (NSRect)tabRectAtIndex:(NSUInteger)idx width:(CGFloat)width;
- (void)quickLookClose;
- (void)transfer:(NSArray *)paths to:(NSString *)folder move:(BOOL)move origin:(NSString *)origin;
- (BOOL)isBrowsingArchive;
- (NSString *)currentBrowsedArchiveFile;
- (NSArray *)compressibleSelectedPaths;
- (NSArray *)extractableSelectedArchiveFiles;
- (NSArray *)extractableSelectedVirtualNodes;
- (BOOL)isWritableExtractionDirectory:(NSString *)dirPath;
- (void)compressSelected:(id)sender;
- (void)presentCreateArchiveSheet:(id)sender;
- (void)extractSelectedHere:(id)sender;
- (void)extractAllFromCurrentArchive:(id)sender;
- (void)extractSelectedFromCurrentArchive:(id)sender;
- (void)presentExtractDestinationSheet:(id)sender;
- (void)presentExtractSelectedDestinationSheet:(id)sender;
- (void)inspectorArchiveAction:(id)sender;
- (void)clearArchiveSheetContext;
- (NSString *)selectedDiskImage;
- (NSString *)writableDiskImage;
- (BOOL)opensDiskImage:(FSNode *)node;
- (void)openDiskImageAtPath:(NSString *)path;
- (void)openSelectedImage:(id)sender;
- (void)writeSelectedImage:(id)sender;
- (void)createDiskImage:(id)sender;
- (void)createContextDiskImage:(id)sender;
- (void)formatDrive:(id)sender;
- (void)formatContextDrive:(id)sender;
- (const FilesFormat *)chosenFormat;
- (NSString *)imageFormErrorForKey:(NSString *)key value:(NSString *)value;
- (void)clearImageSheet;
- (void)checkDrives:(NSTimer *)timer;
- (BOOL)isItemAvailable:(NSMenuItem *)item;
@end

@implementation FilesLocationButton
- (NSMenu *)lumenContextMenuForEvent:(NSEvent *)event
{
    (void)event;
    return [filesOwner locationContextMenu];
}
- (NSMenu *)menuForEvent:(NSEvent *)event
{
    (void)event;
    return [filesOwner locationContextMenu];
}
@end

@implementation FilesTabButton
- (NSRect)lumenContextMenuAnchor { return [self bounds]; }
- (void)otherMouseDown:(NSEvent *)event
{
    if ([event buttonNumber] == 2 && filesOwner && ![self closeControl] &&
        !LMWindowHasActiveSheet([self window])) {
        [filesOwner closeTabAtIndex:tabIndex];
        return;
    }
    [super otherMouseDown:event];
}
- (NSMenu *)menuForEvent:(NSEvent *)event
{
    (void)event;
    return [filesOwner tabContextMenuForIndex:tabIndex];
}
@end

@implementation FilesTabStrip
- (id)initWithOwner:(FilesDemo *)owner
{
    if ((self = [super initWithFrame:NSZeroRect])) {
        filesOwner = owner;
        hoveredIndex = -1;
        dropIndex = -1;
        tabButtons = [NSMutableArray new];
        closeButtons = [NSMutableArray new];
        tabScroll = [[[LMTabScrollView alloc] initWithFrame:NSZeroRect] autorelease];
        docView = (LMTabDocumentView *)[tabScroll documentView];
        [self addSubview:tabScroll];
        pillMark = [[[LMPillMark alloc] initWithFrame:NSZeroRect] autorelease];
        [docView addSubview:pillMark positioned:NSWindowBelow relativeTo:nil];
        plusButton = [[[LMBarButton alloc] initWithFrame:NSZeroRect] autorelease];
        [plusButton setIcon:LMIconPlus];
        [plusButton setTonal:YES];
        [plusButton setTarget:owner];
        [plusButton setAction:@selector(newTab:)];
        [self addSubview:plusButton];
        allTabsButton = [[[LMTabOverflowButton alloc] initWithFrame:NSZeroRect] autorelease];
        [allTabsButton setTarget:self];
        [allTabsButton setAction:@selector(openAllTabsMenu:)];
        [self addSubview:allTabsButton];
    }
    return self;
}
- (BOOL)cancelTabDrag
{
    BOOL canceled = NO;
    for (FilesTabButton *tb in tabButtons) {
        if ([tb cancelActiveDrag]) canceled = YES;
    }
    return canceled;
}
- (LMTabScrollView *)tabStripScrollViewForButton:(LMTabItemButton *)button
{
    (void)button;
    return tabScroll;
}
- (CGFloat)tabStripStrideForButton:(LMTabItemButton *)button
{
    (void)button;
    return stride;
}
- (NSUInteger)tabStripCountForButton:(LMTabItemButton *)button
{
    (void)button;
    return [cachedTabs count];
}
- (BOOL)tabStripCanInteractWithButton:(LMTabItemButton *)button
{
    (void)button;
    return !LMWindowHasActiveSheet([self window]);
}
- (BOOL)tabStripCanReorderButton:(LMTabItemButton *)button
{
    (void)button;
    return [cachedTabs count] > 1;
}
- (BOOL)tabStripCanDetachButton:(LMTabItemButton *)button
{
    (void)button;
    return [cachedTabs count] > 1;
}
- (void)tabStripDetachButton:(LMTabItemButton *)button
{
    FilesTabButton *tb = (FilesTabButton *)button;
    [filesOwner detachTabAtIndex:tb->tabIndex];
}
- (void)tabStripMoveButton:(LMTabItemButton *)button toIndex:(NSUInteger)index
{
    FilesTabButton *tb = (FilesTabButton *)button;
    [filesOwner moveTabFromIndex:tb->tabIndex toIndex:index];
}
- (void)tabStripPreviewDropIndex:(NSInteger)slot forButton:(LMTabItemButton *)button
{
    (void)button;
    NSInteger count = (NSInteger)[cachedTabs count];
    NSInteger next = (slot >= 0 && slot < count) ? slot : -1;
    if (dropIndex == next) return;
    dropIndex = next;
    if (cachedTabs) {
        [self syncTabs:cachedTabs activeIndex:lastActiveIdx palette:LMPaletteCurrent() rtl:LMViewIsRTL(self) animated:YES];
    }
}
- (void)tabStripButton:(LMTabItemButton *)button hovered:(BOOL)hovered
{
    NSUInteger idx = [tabButtons indexOfObjectIdenticalTo:button];
    NSInteger next = (hovered && idx != NSNotFound)
        ? (NSInteger)idx
        : ((idx != NSNotFound && hoveredIndex == (NSInteger)idx) ? -1 : hoveredIndex);
    if (hoveredIndex == next) return;
    hoveredIndex = next;
    [docView setDividerSlots:[cachedTabs count]
                      stride:stride
                         gap:LMSpace1
                 activeIndex:(NSInteger)lastActiveIdx
                hoveredIndex:hoveredIndex
                   dropIndex:dropIndex
                         rtl:LMViewIsRTL(self)
                     palette:LMPaletteCurrent()];
}
- (void)dealloc
{
    [tabButtons release];
    [closeButtons release];
    [cachedTabs release];
    [super dealloc];
}
- (BOOL)isFlipped { return YES; }
- (NSView *)hitTest:(NSPoint)point
{
    return LMHeaderStripHit(self, [super hitTest:point]);
}
- (void)tabPressed:(FilesTabButton *)sender
{
    [filesOwner selectTabAtIndex:sender->tabIndex];
}
- (void)tabClosePressed:(LMBarButton *)sender
{
    [filesOwner closeTabAtIndex:(NSUInteger)[sender tag]];
}
- (void)selectTabFromMenu:(NSMenuItem *)sender
{
    [filesOwner selectTabAtIndex:(NSUInteger)[sender tag]];
}
- (void)openAllTabsMenu:(id)sender
{
    (void)sender;
    NSMenu *menu = [[[NSMenu alloc] initWithTitle:@"Tabs"] autorelease];
    NSMenuItem *newItem = [menu addItemWithTitle:@"New Tab" action:@selector(newTab:) keyEquivalent:@""];
    [newItem setTarget:filesOwner];
    NSArray *tabList = cachedTabs;
    if ([tabList count] > 0) {
        [menu addItem:[NSMenuItem separatorItem]];
        for (NSUInteger i = 0; i < [tabList count]; i++) {
            FilesTab *tab = [tabList objectAtIndex:i];
            NSString *name = placeTitle(tab->currentPath) ?: @"Files";
            NSMenuItem *entry = [menu addItemWithTitle:name
                                                action:@selector(selectTabFromMenu:)
                                         keyEquivalent:@""];
            [entry setTarget:self];
            [entry setTag:(NSInteger)i];
            [entry setState:(i == lastActiveIdx) ? NSOnState : NSOffState];
        }
    }
    [allTabsButton showMenu:menu];
}
- (void)syncTabs:(NSArray *)tabList activeIndex:(NSUInteger)activeIdx palette:(LMPalette)p rtl:(BOOL)rtl animated:(BOOL)animated
{
    if (cachedTabs != tabList) {
        [cachedTabs release];
        cachedTabs = [tabList copy];
    }
    NSUInteger count = [tabList count];
    BOOL addedTab = NO;
    while ([tabButtons count] < count) {
        FilesTabButton *tb = [[[FilesTabButton alloc] initWithFrame:NSZeroRect] autorelease];
        tb->filesOwner = filesOwner;
        [tb setDragDelegate:self];
        [tb setIcon:LMIconFolder];
        [tb setTarget:self];
        [tb setAction:@selector(tabPressed:)];
        [docView addSubview:tb];
        [tabButtons addObject:tb];

        LMTabCloseButton *cb = [[[LMTabCloseButton alloc] initWithFrame:NSZeroRect] autorelease];
        [cb setTarget:self];
        [cb setAction:@selector(tabClosePressed:)];
        [tb setCloseControl:cb];
        [docView addSubview:cb];
        [closeButtons addObject:cb];
        addedTab = YES;
    }
    while ([tabButtons count] > count) {
        [[tabButtons lastObject] removeFromSuperview];
        [tabButtons removeLastObject];
        [[closeButtons lastObject] removeFromSuperview];
        [closeButtons removeLastObject];
    }
    if (addedTab) {
        [pillMark retain];
        [pillMark removeFromSuperview];
        [docView addSubview:pillMark positioned:NSWindowBelow relativeTo:nil];
        [pillMark release];
    }

    NSRect bounds = [self bounds];
    CGFloat w = NSWidth(bounds), h = NSHeight(bounds);
    if (!count || w < 40) return;

    BOOL standaloneRow = !LMHeaderClass() || NSMinY([self frame]) >= LMSizeHeader;
    CGFloat leadPad = standaloneRow ? ([filesOwner navigationWidth] + LMSpace2) : LMSpace1;
    if (leadPad + 80 > w) leadPad = LMSpace2;
    CGFloat trailPad = standaloneRow ? LMSpace2 : LMSpace1;
    CGFloat plusSide = 28;
    BOOL showAll = count > 1;
    CGFloat allReserve = 0;
    if (showAll) {
        [allTabsButton configureTabCount:count overflowing:NO active:NO palette:p textScale:1.0];
        allReserve = LMSizeTarget + LMSpace1;
    }

    CGFloat avail = MAX(64, w - leadPad - trailPad - plusSide - LMSpace3 - allReserve);
    LMTabStripMetrics m = LMTabStripMeasure(avail, count, 1.0);
    if (showAll && m.overflows) {
        [allTabsButton configureTabCount:count overflowing:YES active:NO palette:p textScale:1.0];
        allReserve = [allTabsButton preferredWidthForScale:1.0] + LMSpace1;
        avail = MAX(64, w - leadPad - trailPad - plusSide - LMSpace3 - allReserve);
        m = LMTabStripMeasure(avail, count, 1.0);
    }
    stride = m.stride;

    [tabScroll setRTL:rtl];
    if (standaloneRow) {
        [tabScroll setFadeSurfaceColor:LMRawColor(p.windowBg)];
    } else {
        BOOL keyWin = [[self window] isKeyWindow];
        unsigned hdr = LMMixHex(p.headerBg, p.accent, keyWin ? LMOpacityHeaderTint : 0.0);
        [tabScroll setFadeSurfaceColor:LMRawColor(hdr)];
    }
    [tabScroll setFrame:LMLogicalRect(bounds, NSMakeRect(leadPad, 0, m.viewportWidth, h), rtl)];
    CGFloat docW = MAX(m.viewportWidth, m.contentWidth);
    [docView setFrameSize:NSMakeSize(docW, h)];
    NSRect docBounds = [docView bounds];
    [pillMark setFrame:docBounds];

    NSInteger targetSlot = (dropIndex >= 0 && (NSUInteger)dropIndex < count) ? dropIndex : (NSInteger)activeIdx;
    [docView setDividerSlots:count stride:m.stride gap:m.gap
                 activeIndex:(NSInteger)activeIdx hoveredIndex:hoveredIndex dropIndex:dropIndex
                         rtl:rtl palette:p];

    CGFloat ty = round((h - 30) * 0.5);
    NSRect activeRect = NSZeroRect;
    NSRect targetRect = NSZeroRect;
    for (NSUInteger i = 0; i < count; i++) {
        FilesTabButton *tb = [tabButtons objectAtIndex:i];
        LMBarButton *cb = [closeButtons objectAtIndex:i];
        tb->tabIndex = i;
        [cb setTag:(NSInteger)i];
        FilesTab *tab = [tabList objectAtIndex:i];
        [tb setIcon:LMArchiveIsVirtualPath(tab->currentPath) ? LMIconArchive : LMIconFolder];
        NSString *name = placeTitle(tab->currentPath) ?: @"Files";
        BOOL active = (i == activeIdx);
        CGFloat x = (CGFloat)i * m.stride;
        NSRect logTab = LMLogicalRect(docBounds, NSMakeRect(x, ty, m.tabWidth, 30), rtl);
        [tb setHidden:NO];
        [tb setFrame:logTab];
        [tb configure:[NSString stringWithFormat:@"%@ (Tab %lu of %lu)", name, (unsigned long)(i + 1), (unsigned long)count]
                label:name selected:active palette:p];
        if (active) activeRect = logTab;
        if ((NSInteger)i == targetSlot) targetRect = logTab;

        BOOL showClose = (count > 1) && (m.tabWidth >= 96);
        [tb setReservesCloseSlot:showClose];
        [cb setHidden:!showClose];
        if (showClose) {
            NSRect closeLocal = LMLogicalRect(docBounds,
                NSMakeRect(x + MAX(0.0, m.tabWidth - 32.0), round(ty + 15.0 - 15.0), 30, 30), rtl);
            [cb setFrame:closeLocal];
            [(LMTabCloseButton *)cb setTabActive:active];
            [(LMTabCloseButton *)cb setTextScale:1.0];
            [cb configure:[NSString stringWithFormat:@"Close %@ Tab", name] label:@"" selected:NO palette:p];
        }
    }

    CGFloat afterScroll = leadPad + m.viewportWidth + LMSpace3;
    [plusButton setHidden:NO];
    [plusButton configure:@"New Tab (Ctrl+T)" label:@"" selected:NO palette:p];
    NSRect plusRect = LMLogicalRect(bounds, NSMakeRect(MIN(w - trailPad - plusSide, afterScroll), round((h - plusSide) * 0.5), plusSide, plusSide), rtl);
    [plusButton setFrame:plusRect];

    [allTabsButton setHidden:!showAll];
    if (showAll) {
        CGFloat allW = m.overflows ? [allTabsButton preferredWidthForScale:1.0] : LMSizeTarget;
        CGFloat allX = MIN(w - trailPad - allW, afterScroll + plusSide + LMSpace1);
        [allTabsButton setFrame:LMLogicalRect(bounds, NSMakeRect(allX, round((h - LMSizeTarget) * 0.5), allW, LMSizeTarget), rtl)];
    }

    if (!NSIsEmptyRect(targetRect)) {
        [pillMark setHidden:NO];
        [pillMark selectRect:targetRect palette:p animated:animated];
    } else {
        [pillMark setHidden:YES];
    }

    [tabScroll clampScrollOffset];
    BOOL resized = (lastWidth > 0 && fabs(lastWidth - w) > 0.5);
    NSRect reveal = (dropIndex >= 0 && !NSIsEmptyRect(targetRect)) ? targetRect : activeRect;
    if (!NSIsEmptyRect(reveal) && (activeIdx != lastActiveIdx || count != lastTabCount || resized || lastWidth == 0 || dropIndex >= 0)) {
        [tabScroll revealRect:reveal animated:(animated && !resized && lastWidth > 0)];
    }
    lastTabCount = count;
    lastActiveIdx = activeIdx;
    lastWidth = w;
    [self setNeedsDisplay:YES];
}
- (NSRect)tabRectAtIndex:(NSUInteger)idx inView:(NSView *)targetView
{
    if ([self isHidden] || idx >= [tabButtons count]) return NSZeroRect;
    FilesTabButton *tb = [tabButtons objectAtIndex:idx];
    if ([tb isHidden]) return NSZeroRect;
    NSRect tabRect = [tb convertRect:[tb bounds] toView:targetView];
    NSRect clipRect = [tabScroll convertRect:[tabScroll bounds] toView:targetView];
    return NSIntersectionRect(tabRect, clipRect);
}
- (void)drawRect:(NSRect)dirty
{
    BOOL standaloneRow = !LMHeaderClass() || NSMinY([self frame]) >= LMSizeHeader;
    if (!standaloneRow) return;
    LMPalette p = LMPaletteCurrent();
    [LMRawColor(p.windowBg) setFill];
    NSRectFill(dirty);
    [LMRawColor(p.border) setFill];
    NSRectFill(NSMakeRect(0, NSHeight([self bounds]) - LMStrokeRule, NSWidth([self bounds]), LMStrokeRule));
}
@end

static void fileSelection(NSRect rect, BOOL selected, BOOL focused, BOOL rtl, LMPalette palette)
{
    LMCollectionDrawSelection(rect, selected, focused, palette);
    if (selected) {
        [LMRawColor(palette.accentFocus) setFill];
        CGFloat x = rtl ? (NSMaxX(rect) - LMStrokeFocusGap - LMStrokeFocus) : (NSMinX(rect) + LMStrokeFocusGap);
        NSRect bar = NSMakeRect(x, NSMidY(rect) - LMSpace2, LMStrokeFocus, LMSpace4);
        [[NSBezierPath bezierPathWithRoundedRect:bar xRadius:LMStrokeFocus * 0.5 yRadius:LMStrokeFocus * 0.5] fill];
    }
}

static void tileLabel(NSString *label, NSRect tile, CGFloat offset, CGFloat size, BOOL bold, NSColor *color)
{
    if (![label length] || NSWidth(tile) <= 16) return;
    NSFont *font = LMFont(size, bold);
    NSDictionary *attrs = [NSDictionary dictionaryWithObjectsAndKeys:
        font, NSFontAttributeName, color, NSForegroundColorAttributeName, nil];
    NSString *fitted = LMFit(label, NSWidth(tile) - 14, attrs);
    CGFloat width = MIN(NSWidth(tile) - 14, ceil([fitted sizeWithAttributes:attrs].width));
    [fitted drawInRect:NSMakeRect(floor(NSMidX(tile) - width * 0.5), NSMinY(tile) + offset, width + 2, size + 6)
        withAttributes:attrs];
}

#define FILES_HISTORY_CLASSES 1
#include "FilesHistory.inc"
#undef FILES_HISTORY_CLASSES

@implementation FilesDemo

- (BOOL)isFlipped { return YES; }
- (BOOL)isOpaque { return NO; }
- (BOOL)acceptsFirstResponder { return YES; }
- (BOOL)becomeFirstResponder { [self setNeedsDisplay:YES]; return [super becomeFirstResponder]; }
- (BOOL)resignFirstResponder { [self setNeedsDisplay:YES]; return [super resignFirstResponder]; }

- (FilesMotionBox *)motionBoxForSidebarKey:(NSString *)key create:(BOOL)create
{
    if (![key length]) return nil;
    FilesMotionBox *box = [sidebarRowMotions objectForKey:key];
    if (!box && create) {
        if ([sidebarRowMotions count] > 64) [sidebarRowMotions removeAllObjects];
        box = [[[FilesMotionBox alloc] init] autorelease];
        [sidebarRowMotions setObject:box forKey:key];
    }
    return box;
}

- (FilesMotionBox *)motionBoxForItemKey:(NSString *)key create:(BOOL)create
{
    if (![key length]) return nil;
    FilesMotionBox *box = [itemRowMotions objectForKey:key];
    if (!box && create) {
        if ([itemRowMotions count] > 96) [itemRowMotions removeAllObjects];
        box = [[[FilesMotionBox alloc] init] autorelease];
        [itemRowMotions setObject:box forKey:key];
    }
    return box;
}

- (FilesTab *)activeTab
{
    if (![tabs count]) return nil;
    if (activeTabIndex >= [tabs count]) activeTabIndex = 0;
    return [tabs objectAtIndex:activeTabIndex];
}

- (NSString *)currentPath
{
    FilesTab *tab = [self activeTab];
    if (tab && tab->currentPath) return tab->currentPath;
    return documentsRoot();
}

- (BOOL)shouldPersist
{
    return getenv("LUMEN_PERSONAL") != NULL || getenv("LUMEN_FILES_PERSIST") != NULL;
}

- (CGFloat)tabBarHeight
{
    return separateTabHeight;
}

#import "FilesServers.inc"
#import "FilesRecents.inc"
#import "FilesArchive.inc"
#import "FilesImages.inc"
#import "FilesWindows.inc"
#import "FilesWaiting.inc"
#define FILES_HISTORY_METHODS 1
#include "FilesHistory.inc"
#undef FILES_HISTORY_METHODS

- (CGFloat)contentTop
{
    return [self toolbarHeight] + [self historyBarVisibleHeight];
}

- (CGFloat)inspectorWidth
{
    return round(inspectorProgress * Preview);
}

- (void)transition:(LMTransition *)change layoutAtProgress:(CGFloat)progress
{
    if (change == historyBarMotion) {
        [self historyTransitionProgress:progress];
        return;
    }
    inspectorProgress = progress;
    [self layoutControls];
    [self setNeedsDisplay:YES];
    if (![change isRunning]) {
        [self ensureColumnVisible];
        [self revealFocus];
        [self collectionChanged];
    }
}

- (CGFloat)bodyWidth
{
    return NSWidth([self bounds]) - [self navigationWidth] - ([self docksInspector] ? [self inspectorWidth] : 0);
}

- (CGFloat)gridIconSize
{
    FilesTab *tab = [self activeTab];
    return 56 * (tab ? tab->gridZoom : 1);
}

- (NSUInteger)columnsForWidth:(CGFloat)availWidth
{
    return MAX(1, floor(MAX(0, availWidth - 24) / (64 + [self gridIconSize])));
}

- (CGFloat)gridRowStep
{
    return 68 + [self gridIconSize];
}

- (CGFloat)gridContentHeightForColumns:(NSUInteger)cols
{
    return [items count] ? (([items count] + cols - 1) / cols) * [self gridRowStep] + 19 : 0;
}

- (BOOL)showsContentScroller
{
    FilesTab *tab = [self activeTab];
    if (!tab || tab->viewMode == ViewColumns) return NO;
    if (![self docksInspector] && [self inspectorWidth] > 1) return NO;
    CGFloat bw = [self bodyWidth];
    CGFloat availH = NSHeight([self bounds]) - [self contentTop] - Footer;
    if (availH <= 1) return NO;
    CGFloat content = (tab->viewMode == ViewGrid)
        ? [self gridContentHeightForColumns:[self columnsForWidth:bw]]
        : ([items count] ? [items count] * 43 + 41 + ([self inRecents] ? [recentGroups count]*LMSizeTarget : 0) : 0);
    return content > availH + 0.5;
}

- (CGFloat)contentScrollerWidth
{
    return [self showsContentScroller] ? [NSScroller scrollerWidth] : 0;
}

- (CGFloat)contentItemsStartX
{
    return [self contentStartX] + (LMViewIsRTL(self) ? [self contentScrollerWidth] : 0);
}

- (CGFloat)contentBodyWidth
{
    return MAX(0, [self bodyWidth] - [self contentScrollerWidth]);
}

- (NSUInteger)columns
{
    return [self columnsForWidth:[self contentBodyWidth]];
}

- (BOOL)showsColumnHScroller
{
    FilesTab *tab = [self activeTab];
    if (!tab || tab->viewMode != ViewColumns) return NO;
    if (![self docksInspector] && [self inspectorWidth] > 1) return NO;
    CGFloat totalW = [[self columnPaths] count] * [self columnWidth];
    return totalW > [self bodyWidth] + 0.5;
}

- (CGFloat)columnBodyHeight
{
    CGFloat h = NSHeight([self bounds]) - [self contentTop] - Footer;
    if ([self showsColumnHScroller]) h -= [NSScroller scrollerWidth];
    return MAX(0, h);
}

- (CGFloat)columnContentHeightForNodes:(NSArray *)colNodes
{
    return [colNodes count] ? ([colNodes count] * 34 + 10) : 0;
}

- (CGFloat)columnScrollLimitForNodes:(NSArray *)colNodes
{
    CGFloat viewH = MAX(0, [self columnBodyHeight] - 29);
    return MAX(0, [self columnContentHeightForNodes:colNodes] - viewH);
}

- (CGFloat)columnScrollerWidthForNodes:(NSArray *)colNodes
{
    if (![self docksInspector] && [self inspectorWidth] > 1) return 0;
    return [self columnScrollLimitForNodes:colNodes] > 0.5 ? [NSScroller scrollerWidth] : 0;
}

- (void)applyFolderViewForPath:(NSString *)folderPath toTab:(FilesTab *)tab previousPath:(NSString *)prevPath previousMode:(FilesViewMode)prevMode
{
    if (!tab) return;
    if ([folderPath isEqual:FilesRecents]) {
        tab->viewMode = ViewList;
        tab->sortKey = SortByDate;
        tab->sortAscending = NO;
        return;
    }
    lumenEnsureFolderViewsLoaded([self shouldPersist]);
    FilesViewMode vm = gFilesDefaultViewMode;
    FilesSortKey sk = gFilesDefaultSortKey;
    BOOL sa = gFilesDefaultSortAscending;
    BOOL hasCustom = lumenLookupFolderView(folderPath, &vm, &sk, &sa);
    if (!hasCustom && prevMode == ViewColumns && [prevPath length] && [folderPath length]) {
        if (isDescendantOrSame(folderPath, prevPath) || isDescendantOrSame(prevPath, folderPath)) {
            vm = ViewColumns;
        }
    }
    tab->viewMode = vm;
    tab->sortKey = sk;
    tab->sortAscending = sa;
}

- (void)persistState
{
    if ([self shouldPersist]) {
        lumenSaveFolderViewPrefs(YES);
    }
    if (secondary || ![self shouldPersist]) return;
    NSUserDefaults *defaults = [NSUserDefaults standardUserDefaults];
    [defaults setObject:[NSArray arrayWithArray:favoritePaths] forKey:@"LumenFilesFavorites"];
    [defaults setBool:inspectorVisible forKey:@"LumenFilesInspectorVisible"];
    [defaults setBool:showTabBar forKey:@"LumenFilesShowTabBar"];
    [defaults setBool:showHidden forKey:@"LumenFilesShowHidden"];
    [defaults setBool:showIconPreviews forKey:@"LumenFilesShowIconPreviews"];
    [defaults setBool:restoreTabs forKey:@"LumenFilesRestoreTabs"];
    [defaults setInteger:(NSInteger)gFilesDefaultViewMode forKey:@"LumenFilesViewMode"];
    [defaults setInteger:(NSInteger)gFilesDefaultSortKey forKey:@"LumenFilesSortKey"];
    [defaults setBool:gFilesDefaultSortAscending forKey:@"LumenFilesSortAscending"];
    [defaults setObject:[NSDictionary dictionaryWithDictionary:(gFilesFolderViewPrefs ?: [NSDictionary dictionary])]
                 forKey:@"LumenFilesFolderViews"];
    [defaults setInteger:(NSInteger)activeTabIndex forKey:@"LumenFilesActiveTab"];
    NSMutableArray *serializedTabs = [NSMutableArray array];
    NSMutableArray *navigation = [NSMutableArray array];
    for (FilesTab *tab in tabs) {
        // Keep a bounded slice on both sides of the current folder.
        NSUInteger first = MAX(0, tab->historyIndex - 16);
        NSRange range = NSMakeRange(first, MIN(33, [tab->history count] - first));
        [navigation addObject:[NSDictionary dictionaryWithObjectsAndKeys:
            [tab->history subarrayWithRange:range], @"history",
            [NSNumber numberWithInteger:tab->historyIndex - first], @"historyIndex", nil]];
        NSDictionary *entry = [NSDictionary dictionaryWithObjectsAndKeys:
            tab->currentPath ?: documentsRoot(), @"path",
            [NSNumber numberWithInt:(int)tab->viewMode], @"viewMode",
            [NSNumber numberWithInt:(int)tab->sortKey], @"sortKey",
            [NSNumber numberWithBool:tab->sortAscending], @"sortAscending",
            nil];
        [serializedTabs addObject:entry];
    }
    // Keep navigation history in the private login runtime. Only the shell
    // carries it across an explicitly requested session restore.
    NSString *runtime = [[[NSProcessInfo processInfo] environment] objectForKey:@"XDG_RUNTIME_DIR"];
    if ([runtime isAbsolutePath] && getenv("LUMEN_DESKTOP")) {
        NSString *name = [NSString stringWithFormat:@"lumen-files-%d.plist", getpid()];
        NSData *data = [NSPropertyListSerialization dataWithPropertyList:navigation
            format:NSPropertyListXMLFormat_v1_0 options:0 error:NULL];
        [data writeToFile:[runtime stringByAppendingPathComponent:name] atomically:YES];
    }
    [defaults setObject:serializedTabs forKey:@"LumenFilesTabs"];
    filesSaveSettings();
}

- (void)loadPersistedState
{
    if (secondary || ![self shouldPersist]) return;
    NSUserDefaults *defaults = [NSUserDefaults standardUserDefaults];
    NSFileManager *fm = [NSFileManager defaultManager];

    restoreTabs = [defaults boolForKey:@"LumenFilesRestoreTabs"];
    if ([defaults objectForKey:@"LumenFilesInspectorVisible"] != nil) {
        inspectorVisible = [defaults boolForKey:@"LumenFilesInspectorVisible"];
    }
    if ([defaults objectForKey:@"LumenFilesShowTabBar"] != nil) {
        showTabBar = [defaults boolForKey:@"LumenFilesShowTabBar"];
    }
    if ([defaults objectForKey:@"LumenFilesShowHidden"] != nil) {
        showHidden = [defaults boolForKey:@"LumenFilesShowHidden"];
    }
    if ([defaults objectForKey:@"LumenFilesShowIconPreviews"] != nil) {
        showIconPreviews = [defaults boolForKey:@"LumenFilesShowIconPreviews"];
    }

    lumenEnsureFolderViewsLoaded(YES);
    NSArray *savedTabs = [defaults arrayForKey:@"LumenFilesTabs"];
    FilesTab *initialTab = [self activeTab];
    if (initialTab) {
        [self applyFolderViewForPath:initialTab->currentPath toTab:initialTab previousPath:nil previousMode:ViewList];
    }

    const char *token = getenv("LUMEN_FILES_LAYOUT");
    NSArray *navigation = nil;
    if (token) {
        NSString *name = [NSString stringWithUTF8String:token];
        NSString *runtime = [[[NSProcessInfo processInfo] environment] objectForKey:@"XDG_RUNTIME_DIR"];
        if ([runtime isAbsolutePath] && [name hasPrefix:@"login-"] && [name isEqual:[name lastPathComponent]]) {
            NSString *path = [runtime stringByAppendingPathComponent:name];
            navigation = [NSArray arrayWithContentsOfFile:path];
            [fm removeItemAtPath:path error:NULL];
        }
        unsetenv("LUMEN_FILES_LAYOUT");
    }
    if ((restoreTabs || navigation) && [savedTabs isKindOfClass:[NSArray class]] && [savedTabs count]) {
        NSMutableArray *restored = [NSMutableArray array];
        NSUInteger originalIndex = 0;
        NSInteger savedActive = [defaults integerForKey:@"LumenFilesActiveTab"];
        for (id obj in savedTabs) {
            NSUInteger i = originalIndex++;
            if (![obj isKindOfClass:[NSDictionary class]]) continue;
            NSDictionary *d = (NSDictionary *)obj;
            NSString *p = [d objectForKey:@"path"];
            if (![p isKindOfClass:[NSString class]]) continue;
            NSString *real = resolveBrowsePath(p);
            if (LMArchiveIsVirtualPath(real)) {
                FSNode *vn = [LMFSNode nodeWithPath:real];
                if (!isInsideRoot(real) || !vn || ![vn isValid] || ![vn isDirectory]) continue;
            } else if (![real isEqual:FilesRecents]) {
                // A tab on a place that has not said yet is kept: its pane says how the wait stands.
                BOOL isDir = NO;
                if (!isInsideRoot(real) || (!LMFSUnknown(real) && (!LMFSExists(real, &isDir) || !isDir))) continue;
            }
            FilesTab *tab = [[[FilesTab alloc] initWithPath:real] autorelease];
            id record = i < [navigation count] ? [navigation objectAtIndex:i] : nil;
            if (![record isKindOfClass:[NSDictionary class]]) record = nil;
            NSArray *history = [record objectForKey:@"history"];
            NSNumber *index = [record objectForKey:@"historyIndex"];
            if ([history isKindOfClass:[NSArray class]] && [history count] <= 33 &&
                [index isKindOfClass:[NSNumber class]] && [index unsignedIntegerValue] < [history count] &&
                [[history objectAtIndex:[index unsignedIntegerValue]] isEqual:real]) {
                BOOL valid = YES;
                for (id path in history)
                    if (![path isKindOfClass:[NSString class]] || (![path isEqual:FilesRecents] && !isInsideRoot(path))) { valid = NO; break; }
                if (valid) {
                    [tab->history setArray:history];
                    tab->historyIndex = [index integerValue];
                }
            }
            [self applyFolderViewForPath:real toTab:tab previousPath:nil previousMode:ViewList];
            FilesViewMode dummyM; FilesSortKey dummyK; BOOL dummyA;
            if (![real isEqual:FilesRecents] && !lumenLookupFolderView(real, &dummyM, &dummyK, &dummyA)) {
                NSNumber *vm = [d objectForKey:@"viewMode"];
                if ([vm isKindOfClass:[NSNumber class]] && [vm intValue] == ViewColumns) {
                    tab->viewMode = ViewColumns;
                }
            }
            if (i == (NSUInteger)savedActive) activeTabIndex = [restored count];
            [restored addObject:tab];
            if ([restored count] >= 8) break;
        }
        if ([restored count]) {
            [tabs setArray:restored];
            restoredInitialTabs = YES;
        }
        // A second logout can happen before the user navigates again.
        if (navigation) [self persistState];
    }

    if (getenv("LUMEN_FILES_TEST")) {
        FilesTab *cur = [self activeTab];
        NSString *vmName = cur
            ? (cur->viewMode == ViewColumns ? @"columns" : (cur->viewMode == ViewGrid ? @"grid" : @"list"))
            : @"list";
        NSLog(@"FilesState: tabs=%lu active=%lu view=%@ inspector=%@ restoreTabs=%@",
              (unsigned long)[tabs count], (unsigned long)(activeTabIndex + 1),
              vmName, inspectorVisible ? @"shown" : @"hidden", restoreTabs ? @"on" : @"off");
    }
}

- (void)showStatus:(NSString *)message
{
    [self showStatus:message duration:3.2];
}

- (void)showStatus:(NSString *)message duration:(NSTimeInterval)seconds
{
    LMAnnounce(self,message);
    if (message && getenv("LUMEN_FILES_TEST")) NSLog(@"FilesStatus: %@", message);
    [statusTimer invalidate];
    statusTimer = nil;
    [message retain];
    [statusMessage release];
    statusMessage = message;
    if (statusMessage) {
        statusTimer = [NSTimer scheduledTimerWithTimeInterval:seconds
                                                       target:self
                                                     selector:@selector(clearStatus:)
                                                     userInfo:nil
                                                      repeats:NO];
    }
    [self setNeedsDisplay:YES];
}

- (void)clearStatus:(NSTimer *)timer
{
    statusTimer = nil;
    [statusMessage release];
    statusMessage = nil;
    [self setNeedsDisplay:YES];
}

- (void)activityUpdated:(NSNotification *)note
{
    (void)note;
    FilesActivity *job = [FilesActivity shared];
    NSUInteger total = [job->batch count];
    NSUInteger done = 0, failed = 0, skipped = 0, unknown = 0;
    for (FilesTransfer *item in job->batch) {
        if (item == job->running) continue;
        if (item->complete) done++;
        else if (item->uncertain) unknown++;
        else if (item->skipped) skipped++;
        else if (item->reason) failed++;
    }
    NSUInteger left = total >= (done + failed + skipped + unknown) ? (total - done - failed - skipped - unknown) : 0;
    [transferProgress setWavy:YES];
    NSUInteger progTotal = total * 1000;
    NSUInteger progDone = done * 1000;
    if (job->running && job->running->subTotal > 0) {
        double frac = (double)job->running->subCompleted / (double)job->running->subTotal;
        if (frac < 0.0) frac = 0.0;
        if (frac > 0.99) frac = 0.99;
        progDone += (NSUInteger)llround(frac * 1000.0);
    }
    [transferProgress setCompleted:progDone total:progTotal label:job->origin ?: @"File transfer"];
    if (job->registration && left > 0) {
        BOOL activelyWorking = (job->running != nil) && !job->stopping && !job->awaitingChoice;
        if ([transferProgress isHidden] && done == 0 && activelyWorking) {
            [transferProgress setWorkingDelayed:YES];
        } else {
            [transferProgress setActive:YES];
            [transferProgress setWorking:activelyWorking];
        }
    } else {
        [transferProgress setWorkingDelayed:NO];
    }
    [self layoutControls];
    [self setNeedsDisplay:YES];
}

- (void)viewSegmentChanged:(LMSegments *)sender
{
    [self switchViewMode:viewModeForSegmentIndex([sender selectedIndex])];
}

- (void)scopeSegmentChanged:(LMSegments *)sender
{
    FilesTab *tab = [self activeTab];
    if (!tab) return;
    tab->searchRecursive = ([sender selectedIndex] == 1);
    tab->scrollOffset = 0;
    [self refresh];
}

- (void)cancelPathEdit:(id)sender
{
    (void)sender;
    [self endPathEditAndFocusSelf:YES];
}

- (void)copyTypedOrCurrentPath:(id)sender
{
    (void)sender;
    NSString *val = [[pathField stringValue] stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    [self copyPathString:([val length] ? val : [self currentPath]) label:@"Copied path"];
}

- (void)copyCurrentFolderPath:(id)sender
{
    if ([self inRecents]) return;
    if (sender != copyLocationButton) [copyLocationButton acknowledgePress];
    [self copyPathString:[self currentPath] label:@"Copied folder path"];
}

- (id)initWithFrame:(NSRect)frame secondary:(BOOL)isSecondary
{
    self = [super initWithFrame:frame];
    if (!self) return nil;
    watchFD = -1;
    secondary = isSecondary;
    lumenEnsureFolderViewsLoaded([self shouldPersist]);
    inspectorVisible = YES;
    showTabBar = NO;
    showHidden = NO;
    showIconPreviews = YES;
    restoreTabs = NO;
    favoritePaths = [NSMutableArray new];
    sidebarRowMotions = [NSMutableDictionary new];
    itemRowMotions = [NSMutableDictionary new];
    if (!secondary) [self loadFavorites];
    [[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(favoritesChanged:)
        name:@"FilesFavoritesChanged" object:nil];
    [[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(volumesChanged:)
        name:@"FilesVolumesChanged" object:nil];
    [[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(thumbnailsDidUpdate:)
        name:FilesThumbnailsDidUpdateNotification object:nil];
    [[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(iconPreviewsSettingChanged:)
        name:@"FilesIconPreviewsChanged" object:nil];
    collection = [LMSelection new];
    [FilesActivity shared];
    tabs = [[NSMutableArray alloc] initWithObjects:
        [[[FilesTab alloc] initWithPath:documentsRoot()] autorelease], nil];
    activeTabIndex = 0;
    [self applyFolderViewForPath:documentsRoot() toTab:[tabs objectAtIndex:0] previousPath:nil previousMode:ViewList];
    if (installedSession()) {
        updateDriveRoots();
        updateVolumeRoots();
        driveTimer = [NSTimer scheduledTimerWithTimeInterval:3 target:self selector:@selector(checkDrives:)
            userInfo:nil repeats:YES];
    }
    if (continuityBaseDir()) {
        updateContinuityMounts();
        continuityTimer = [NSTimer scheduledTimerWithTimeInterval:2 target:self selector:@selector(checkContinuity:)
            userInfo:nil repeats:YES];
    }
    if (!secondary) [self loadPersistedState];
    if ([self shouldPersist]) {
        NSUserDefaults *defaults = [NSUserDefaults standardUserDefaults];
        sidebarPrefs.navigationWidth = [defaults floatForKey:@"LumenFilesSidebarWidth"];
        sidebarPrefs.navigationHidden = [defaults boolForKey:@"LumenFilesSidebarHidden"];
    }
    [self loadList:[self shouldPersist] ? [[NSUserDefaults standardUserDefaults] dictionaryForKey:@"LumenFilesListColumns"] : nil];
    [[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(columnsChanged:)
        name:@"FilesListChanged" object:nil];
    inspectorMotion = [[LMTransition alloc] initWithMotion:LMMotionReorder];
    [inspectorMotion setLayoutDelegate:self];

    LMPalette p = LMPaletteCurrent();

    tabStrip = [[[FilesTabStrip alloc] initWithOwner:self] autorelease];
    [self addSubview:tabStrip];

    locationsButton = [self barButton:@selector(toggleSidebar:) icon:LMIconFolder outlined:YES];
    modeButton = [self barButton:@selector(chooseMode:) icon:LMIconList outlined:YES];
    backButton = [self barButton:@selector(goBack:) icon:LMIconBack outlined:YES];
    forwardButton = [self barButton:@selector(goForward:) icon:LMIconForward outlined:YES];
    upButton = [self barButton:@selector(goUp:) icon:LMIconUp outlined:YES];

    locationButton = [[[FilesLocationButton alloc] initWithFrame:NSZeroRect] autorelease];
    locationButton->filesOwner = self;
    [locationButton setIcon:LMIconFolder];
    [locationButton setOutlined:YES];
    [locationButton setFont:LMFont(13.5, YES)];
    [locationButton setTarget:self];
    [locationButton setAction:@selector(beginPathEdit:)];
    [self addSubview:locationButton];

    copyLocationButton = [self barButton:@selector(copyCurrentFolderPath:) icon:LMIconCopy outlined:YES];

    scopeSegments = [[[LMSegments alloc] initWithFrame:NSMakeRect(0, 0, 168, LMSizeControl)
                                                labels:[NSArray arrayWithObjects:@"This Folder", @"Subfolders", nil]
                                                target:self
                                                action:@selector(scopeSegmentChanged:)] autorelease];
    [scopeSegments setSegmentFont:LMFont(11.5, NO)];
    [self addSubview:scopeSegments];

    viewSegments = [[[FilesViewSegments alloc] initWithFrame:NSMakeRect(0, 0, 270, LMSizeControl)
                                                      labels:[NSArray arrayWithObjects:@"Icons", @"List", @"Columns", nil]
                                                      target:self
                                                      action:@selector(viewSegmentChanged:)] autorelease];
    [viewSegments setSegmentFont:LMFont(LMTypeCaptionSize, NO)];
    [viewSegments setSymbolSize:15 aboveTitle:NO];
    [viewSegments setSelectedIndex:segmentIndexForViewMode([self activeTab] ? [self activeTab]->viewMode : ViewList)];
    [self addSubview:viewSegments];

    newTabButton = [self barButton:@selector(newTab:) icon:LMIconPlus outlined:YES];
    activityButton = [self barButton:@selector(showActivity:) icon:LMIconInfo outlined:YES];
    inspectorButton = [self barButton:@selector(toggleInspector:) icon:LMIconSidebarTrailing outlined:YES];

    restoreTrashButton = [self barButton:@selector(restoreSelectedFromTrash:) icon:LMIconUndo outlined:NO];
    [restoreTrashButton setPrimary:YES];
    [restoreTrashButton setFont:LMFont(LMTypeCaptionSize, YES)];
    emptyTrashButton = [self barButton:@selector(emptyTrash:) icon:LMIconTrash outlined:YES];
    [emptyTrashButton setFont:LMFont(LMTypeCaptionSize, NO)];

    extractArchiveButton = [[[LMSplitButton alloc] initWithFrame:NSZeroRect
                                                           title:@"Extract All"
                                                          target:self
                                                          action:@selector(extractAllFromCurrentArchive:)] autorelease];
    [extractArchiveButton setPrimary:YES];
    [extractArchiveButton setIcon:LMIconArchive];
    [extractArchiveButton setFont:LMFont(LMTypeCaptionSize, YES)];
    [extractArchiveButton setMenuProvider:self];
    [extractArchiveButton setOpensMenuOnDownArrow:YES];
    [extractArchiveButton setHidden:YES];
    [self addSubview:extractArchiveButton];

    columnButton = [self barButton:@selector(chooseColumns:) icon:LMIconEllipsis outlined:NO];

    searchContainer = [[[FilesFieldBox alloc] initWithFrame:NSMakeRect(0, 0, 192, LMSizeControl)] autorelease];
    searchContainer->leadIcon = LMIconSearch;
    searchContainer->palette = p;
    [self addSubview:searchContainer];

    searchField = [[LMBarField alloc] initWithFrame:NSMakeRect(30, 6, 130, 20)];
    [searchField setBezeled:NO];
    [searchField setBordered:NO];
    [searchField setDrawsBackground:NO];
    [searchField setFont:LMFont(12.5, NO)];
    [searchField setTextColor:LMRawColor(p.ink)];
    [searchField setBackgroundColor:LMRawColor(p.controlBg)];
    [[searchField cell] setFocusRingType:NSFocusRingTypeNone];
    [[searchField cell] setWraps:NO];
    [[searchField cell] setScrollable:YES];
    [[searchField cell] setPlaceholderString:@"Search"];
    [searchField setToolTip:@"Search this folder (Ctrl+F) or include subfolders (Ctrl+Shift+F)"];
    [searchField setTarget:self];
    [searchField setAction:@selector(finishSearch:)];
    [searchField setDelegate:self];
    searchContainer->ownedField = searchField;
    [searchContainer addSubview:searchField];

    clearSearchButton = [[[LMBarButton alloc] initWithFrame:NSMakeRect(160, 4, 24, 24)] autorelease];
    [clearSearchButton setIcon:LMIconClose];
    [clearSearchButton setTarget:self];
    [clearSearchButton setAction:@selector(clearSearch:)];
    [searchContainer addSubview:clearSearchButton];

    pathContainer = [[[FilesFieldBox alloc] initWithFrame:NSMakeRect(0, 0, 320, LMSizeControl)] autorelease];
    pathContainer->leadIcon = LMIconFolder;
    pathContainer->palette = p;
    [pathContainer setHidden:YES];
    [self addSubview:pathContainer];

    pathField = [[LMBarField alloc] initWithFrame:NSMakeRect(30, 6, 250, 20)];
    [pathField setBezeled:NO];
    [pathField setBordered:NO];
    [pathField setDrawsBackground:NO];
    [pathField setFont:LMFont(12.5, NO)];
    [pathField setTextColor:LMRawColor(p.ink)];
    [pathField setBackgroundColor:LMRawColor(p.controlBg)];
    [[pathField cell] setFocusRingType:NSFocusRingTypeNone];
    [[pathField cell] setWraps:NO];
    [[pathField cell] setScrollable:YES];
    [pathField setToolTip:@"Location path"];
    [pathField setTarget:self];
    [pathField setAction:@selector(commitPathEdit:)];
    [pathField setDelegate:self];
    pathContainer->ownedField = pathField;
    [pathContainer addSubview:pathField];

    pathCopyButton = [[[LMBarButton alloc] initWithFrame:NSMakeRect(284, 4, 24, 24)] autorelease];
    [pathCopyButton setIcon:LMIconCopy];
    [pathCopyButton setTarget:self];
    [pathCopyButton setAction:@selector(copyTypedOrCurrentPath:)];
    [pathContainer addSubview:pathCopyButton];

    pathGoButton = [self barButton:@selector(commitPathEdit:) icon:-1 outlined:NO];
    [pathGoButton setPrimary:YES];
    [pathGoButton setHidden:YES];
    pathCancelButton = [self barButton:@selector(cancelPathEdit:) icon:LMIconClose outlined:YES];
    [pathCancelButton setHidden:YES];

    CGFloat scrollerW = [NSScroller scrollerWidth];
    sidebarScroller = [[[NSScroller alloc] initWithFrame:NSMakeRect(0, 0, scrollerW, 200)] autorelease];
    [sidebarScroller setTarget:self];
    [sidebarScroller setAction:@selector(sidebarScrolled:)];
    [sidebarScroller setHidden:YES];
    [self addSubview:sidebarScroller];

    contentScroller = [[[NSScroller alloc] initWithFrame:NSMakeRect(0, 0, scrollerW, 200)] autorelease];
    [contentScroller setTarget:self];
    [contentScroller setAction:@selector(contentScrolled:)];
    [contentScroller setHidden:YES];
    [self addSubview:contentScroller];

    columnHScroller = [[[NSScroller alloc] initWithFrame:NSMakeRect(0, 0, 200, scrollerW)] autorelease];
    [columnHScroller setTarget:self];
    [columnHScroller setAction:@selector(columnsHorizScrolled:)];
    [columnHScroller setHidden:YES];
    [self addSubview:columnHScroller];

    columnVScrollers = [NSMutableArray new];

    inlineEditField = [[LMBarField alloc] initWithFrame:NSMakeRect(252, 100, 180, 22)];
    [inlineEditField setBezeled:NO];
    [inlineEditField setBordered:NO];
    [inlineEditField setDrawsBackground:NO];
    [inlineEditField setFont:LMFont(13, NO)];
    [inlineEditField setTextColor:LMRawColor(p.ink)];
    [inlineEditField setBackgroundColor:LMRawColor(p.controlBg)];
    [[inlineEditField cell] setFocusRingType:NSFocusRingTypeNone];
    [[inlineEditField cell] setWraps:NO];
    [[inlineEditField cell] setScrollable:YES];
    [inlineEditField setToolTip:@"New item name"];
    [inlineEditField setTarget:self];
    [inlineEditField setAction:@selector(commitRename:)];
    [inlineEditField setDelegate:self];
    [inlineEditField setHidden:YES];
    [self addSubview:inlineEditField];

    inspectorControlsClip = [[[LMRevealView alloc] initWithFrame:NSZeroRect] autorelease];
    [self addSubview:inspectorControlsClip];

    inspectorQuickLookButton = [[[LMBarButton alloc] initWithFrame:NSZeroRect] autorelease];
    [inspectorQuickLookButton setIcon:LMIconSearch];
    [inspectorQuickLookButton setOutlined:YES];
    [inspectorQuickLookButton setFont:LMFont(12.5, NO)];
    [inspectorQuickLookButton setTarget:self];
    [inspectorQuickLookButton setAction:@selector(toggleQuickLook:)];
    [inspectorControlsClip addSubview:inspectorQuickLookButton];

    revealButton = [[[LMBarButton alloc] initWithFrame:NSZeroRect] autorelease];
    [revealButton setIcon:LMIconFolder];
    [revealButton setOutlined:YES];
    [revealButton setTarget:self];
    [revealButton setAction:@selector(revealRecent:)];
    [inspectorControlsClip addSubview:revealButton];

    inspectorArchiveButton = [[[LMBarButton alloc] initWithFrame:NSZeroRect] autorelease];
    [inspectorArchiveButton setIcon:LMIconArchive];
    [inspectorArchiveButton setOutlined:YES];
    [inspectorArchiveButton setFont:LMFont(12.5, NO)];
    [inspectorArchiveButton setTarget:self];
    [inspectorArchiveButton setAction:@selector(inspectorArchiveAction:)];
    [inspectorArchiveButton setHidden:YES];
    [inspectorControlsClip addSubview:inspectorArchiveButton];

    inspectorOpenWithButton = [[[LMBarButton alloc] initWithFrame:NSZeroRect] autorelease];
    [inspectorOpenWithButton setIcon:LMIconChevronDown];
    [inspectorOpenWithButton setOutlined:YES];
    [inspectorOpenWithButton setFont:LMFont(12.5, NO)];
    [inspectorOpenWithButton setTarget:self];
    [inspectorOpenWithButton setAction:@selector(showInspectorOpenWithMenu:)];
    [inspectorOpenWithButton setHidden:YES];
    [inspectorControlsClip addSubview:inspectorOpenWithButton];

    inspectorFavoriteButton = [[[FilesStarBarButton alloc] initWithFrame:NSZeroRect] autorelease];
    [inspectorFavoriteButton setOutlined:YES];
    [inspectorFavoriteButton setFont:LMFont(12.5, NO)];
    [inspectorFavoriteButton setTarget:self];
    [inspectorFavoriteButton setAction:@selector(togglePinFavorite:)];
    [inspectorControlsClip addSubview:inspectorFavoriteButton];

    inspectorDeleteButton = [[[LMBarButton alloc] initWithFrame:NSZeroRect] autorelease];
    [inspectorDeleteButton setIcon:LMIconTrash];
    [inspectorDeleteButton setOutlined:YES];
    [inspectorDeleteButton setFont:LMFont(12.5, NO)];
    [inspectorDeleteButton setTarget:self];
    [inspectorDeleteButton setAction:@selector(deleteSelectedPermanently:)];
    [inspectorControlsClip addSubview:inspectorDeleteButton];

    directoryProgress = [[[LMProgress alloc] initWithFrame:NSZeroRect] autorelease];
    [directoryProgress setWavy:YES];
    [directoryProgress setActive:NO];
    [self addSubview:directoryProgress];

    waitingRetryButton = [self barButton:@selector(waitingTryAgain:) icon:-1 outlined:NO];
    waitingBackButton = [self barButton:@selector(waitingGoBack:) icon:-1 outlined:YES];
    [waitingRetryButton setHidden:YES];
    [waitingBackButton setHidden:YES];

    transferProgress = [[[LMProgress alloc] initWithFrame:NSZeroRect] autorelease];
    [transferProgress setWavy:YES];
    [transferProgress setActive:NO];
    [self addSubview:transferProgress];

    footerCancelButton = [self barButton:@selector(cancelTransfer:) icon:-1 outlined:YES];
    [footerCancelButton setFont:LMFont(11.5, NO)];
    [footerCancelButton setHidden:YES];
    sidebarDivider = [[[LMPaneDivider alloc] initWithOwner:self pane:LMNavigation] autorelease];

    [self registerForDraggedTypes:[NSArray arrayWithObject:NSFilenamesPboardType]];

    NSNotificationCenter *nc = [NSNotificationCenter defaultCenter];
    [nc addObserver:self selector:@selector(seatFocus:) name:@"LumenKeyboardFocus" object:nil];
    [nc addObserver:self selector:@selector(becameKey:) name:NSWindowDidBecomeKeyNotification object:nil];
    [nc addObserver:self selector:@selector(resignedKey:) name:NSWindowDidResignKeyNotification object:nil];
    [nc addObserver:self selector:@selector(ownerClosing:) name:NSWindowWillCloseNotification object:nil];
    [nc addObserver:self selector:@selector(contentsChanged:) name:NSControlTextDidChangeNotification object:searchField];
    [nc addObserver:self selector:@selector(pathTextChanged:) name:NSControlTextDidChangeNotification object:pathField];
    [nc addObserver:self selector:@selector(renameTextChanged:) name:NSControlTextDidChangeNotification object:inlineEditField];
    [nc addObserver:self selector:@selector(filesChanged:) name:@"FilesMutationFinished" object:nil];
    [nc addObserver:self selector:@selector(diskAnswered:) name:LMDiskDidAnswerNotification object:nil];
    [nc addObserver:self selector:@selector(folderViewsChanged:) name:@"FilesFolderViewsChanged" object:nil];
    [nc addObserver:self selector:@selector(activityUpdated:) name:FilesActivityDidUpdateNotification object:nil];
    [nc addObserver:self selector:@selector(appearanceChanged:) name:LMAppearanceDidChangeNotification object:nil];
    [nc addObserver:self selector:@selector(appearanceChanged:) name:@"GSThemeDidActivateNotification" object:nil];
    [nc addObserver:self selector:@selector(appearanceChanged:) name:NSSystemColorsDidChangeNotification object:nil];

    [self setupHistoryUI];
    [inspectorMotion setExpanded:[self docksInspector] && inspectorVisible animated:NO];
    if ([self inRecents]) [self loadRecentsKeepingOrder:NO];
    [self refresh];
    [self ensureColumnVisible];
    if ([[self currentPath] isEqual:documentsRoot()]) {
        for (FSNode *node in items) {
            if ([[node name] isEqual:@"Afterglow.png"]) {
                [self select:node];
                break;
            }
        }
    }
    return self;
}

- (void)dealloc
{
    [self teardownDirectoryWatches];
    [[FilesThumbnailManager shared] cancelOwner:self];
    [gridGestureTab release];
    [gridGesturePath release];
    [gridGestureKey release];
    [watchedPathsByWD release];
    [watchDescriptorsByPath release];
    [inspectorMotion stop]; [inspectorMotion setLayoutDelegate:nil]; [inspectorMotion release];
    [self teardownHistoryState];
    [listColumns release];
    [directoryReads release];
    [pendingRecentSelection release];
    [recentRecords release]; [recentGroups release]; [recentTimes release];
    [[NSNotificationCenter defaultCenter] removeObserver:self];
    if (surfaceHoverTrack) [self removeTrackingRect:surfaceHoverTrack];
    [statusTimer invalidate]; statusTimer = nil;
    [driveTimer invalidate]; driveTimer = nil;
    [continuityTimer invalidate]; continuityTimer = nil;
    [statusMessage release];
    [tabs release];
    LMTypeToFindReset(&finding);
    [favoritePaths release]; [dragFavorite release];
    [sidebarRowMotions release];
    [hoveredSidebarKey release];
    [pressedSidebarKey release];
    [itemRowMotions release];
    [hoveredItemKey release];
    [selection release];
    [collection release];
    [failedPath release];
    [items release];
    [thumbnail release];
    [textSnippet release];
    [mediaArtist release];
    [dragCandidatePath release];
    [dropTargetPath release]; [dropHint release]; [favoriteDropHeading release];
    [hoverFolder release]; [springKey release]; [springPaths release];
    [unreadableFolder release];
    [pendingMade release];
    [madeBeside release];
    [renamingPath release];
    [reviewedDeletion release]; [renameStamp release];
    [contextTargetPath release];
    [self clearArchiveSheetContext];
    [self clearImageSheet];
    [reviewedDiskJob release];
    [previewWindow close];
    [previewWindow release];
    lumenCleanupQuickLookTempDir();
    [searchField release];
    [pathField release];
    [inlineEditField release];
    [columnVScrollers release];
    [super dealloc];
}

- (void)refreshSurfaceHoverTracking
{
    if (surfaceHoverTrack) {
        [self removeTrackingRect:surfaceHoverTrack];
        surfaceHoverTrack = 0;
    }
    if ([self window] && !NSIsEmptyRect([self bounds])) {
        [[self window] setAcceptsMouseMovedEvents:YES];
        surfaceHoverTrack = [self addTrackingRect:[self bounds] owner:self userData:NULL assumeInside:NO];
    }
}

- (void)viewDidMoveToWindow
{
    [super viewDidMoveToWindow];
    [self refreshSurfaceHoverTracking];
    [self layoutControls];
}

- (void)resetCursorRects
{
    [super resetCursorRects];
    [self refreshSurfaceHoverTracking];
}

- (BOOL)pointInVisibleScroller:(NSPoint)p
{
    if (sidebarScroller && ![sidebarScroller isHidden] && NSPointInRect(p, [sidebarScroller frame])) return YES;
    if (contentScroller && ![contentScroller isHidden] && NSPointInRect(p, [contentScroller frame])) return YES;
    if (columnHScroller && ![columnHScroller isHidden] && NSPointInRect(p, [columnHScroller frame])) return YES;
    for (NSScroller *sc in columnVScrollers) {
        if (![sc isHidden] && NSPointInRect(p, [sc frame])) return YES;
    }
    return NO;
}

- (NSString *)hoveredCollectionKeyAtPoint:(NSPoint)p
{
    CGFloat h = NSHeight([self bounds]);
    CGFloat top = [self contentTop], startX = [self contentStartX], bw = [self bodyWidth];
    if (p.x < startX || p.x >= startX + bw || p.y < top || p.y >= h - Footer) return nil;
    if ([self pointInVisibleScroller:p]) return nil;
    FilesTab *tab = [self activeTab];
    FilesViewMode vm = tab ? tab->viewMode : ViewList;
    if (vm == ViewColumns) {
        if (p.y >= top + [self columnBodyHeight]) return nil;
        CGFloat colW = [self columnWidth];
        CGFloat scrollX = tab ? tab->columnScrollX : 0;
        NSArray *colPaths = [self columnPaths];
        NSInteger colIdx = (NSInteger)floor((p.x - startX + scrollX) / colW);
        if (colIdx < 0 || colIdx >= (NSInteger)[colPaths count] || p.y < top + 32) return nil;
        NSString *dirPath = [colPaths objectAtIndex:(NSUInteger)colIdx];
        NSArray *colNodes = [self nodesForColumnPath:dirPath atIndex:(NSUInteger)colIdx];
        CGFloat colOff = [self columnOffsetForPath:dirPath];
        NSInteger rowIdx = (NSInteger)floor((p.y - (top + 32) + colOff) / 34.0);
        if (rowIdx < 0 || rowIdx >= (NSInteger)[colNodes count]) return nil;
        FSNode *n = [colNodes objectAtIndex:(NSUInteger)rowIdx];
        return resolveBrowsePath([n path]);
    }
    if (p.y < top + (vm == ViewGrid ? 1 : 34)) return nil;
    NSUInteger idx = [self itemAtPoint:p];
    if (idx == NSNotFound || idx >= [items count]) return nil;
    return resolveBrowsePath([[items objectAtIndex:idx] path]);
}

- (NSRect)overlayInspectorRect
{
    NSRect bounds = [self bounds];
    CGFloat w = NSWidth(bounds), h = NSHeight(bounds);
    if ([self docksInspector] || [self inspectorWidth] <= 1) return NSZeroRect;
    CGFloat top = [self contentTop];
    return LMLogicalRect(bounds, NSMakeRect(w - [self inspectorWidth], top, [self inspectorWidth], MAX(0, h - top - Footer)), LMViewIsRTL(self));
}

- (void)updateHoverFromEvent:(NSEvent *)event
{
    if (![[self window] isKeyWindow] || LMWindowHasActiveSheet([self window]) ||
        !LMViewAcceptsPointerAtWindowPoint(self, [event locationInWindow])) {
        if (hoveredSidebarKey || hoveredItemKey) {
            [hoveredSidebarKey release]; hoveredSidebarKey = nil;
            [hoveredItemKey release]; hoveredItemKey = nil;
            [self setNeedsDisplay:YES];
        }
        return;
    }
    NSPoint p = [self convertPoint:[event locationInWindow] fromView:nil];
    NSRect inspOverlay = [self overlayInspectorRect];
    BOOL inOverlayInsp = !NSIsEmptyRect(inspOverlay) && NSPointInRect(p, inspOverlay);
    BOOL inScroller = [self pointInVisibleScroller:p];
    NSString *nextSide = (inScroller || inOverlayInsp) ? nil : [self sidebarRowKeyAt:p outPath:NULL];
    NSString *nextItem = (inScroller || inOverlayInsp || nextSide) ? nil : [self hoveredCollectionKeyAtPoint:p];
    BOOL sideChanged = (nextSide != hoveredSidebarKey) && !(nextSide && [nextSide isEqual:hoveredSidebarKey]);
    BOOL itemChanged = (nextItem != hoveredItemKey) && !(nextItem && [nextItem isEqual:hoveredItemKey]);
    if (sideChanged) {
        [hoveredSidebarKey release];
        hoveredSidebarKey = [nextSide copy];
    }
    if (itemChanged) {
        [hoveredItemKey release];
        hoveredItemKey = [nextItem copy];
    }
    if (sideChanged || itemChanged) [self setNeedsDisplay:YES];
}

- (void)mouseEntered:(NSEvent *)event { [self updateHoverFromEvent:event]; }
- (void)mouseMoved:(NSEvent *)event { [self updateHoverFromEvent:event]; }
- (void)mouseExited:(NSEvent *)event
{
    (void)event;
    if (hoveredSidebarKey || hoveredItemKey) {
        [hoveredSidebarKey release]; hoveredSidebarKey = nil;
        [hoveredItemKey release]; hoveredItemKey = nil;
        [self setNeedsDisplay:YES];
    }
}

- (NSArray *)rawSubnodesOfPath:(NSString *)dirPath
{
    if (![dirPath length]) return [NSArray array];
    if (historyActive && historyCovered && [LMFSReal(dirPath) isEqualToString:LMFSReal([self currentPath])]) {
        return [self historySubnodesOfPath:dirPath];
    }
    // After a change the folder is read again, never answered from memory.
    return readAgain ? [LMFSNode nodesInFolderAgain:dirPath] : [LMFSNode nodesInFolder:dirPath];
}

- (NSArray *)sortedSubnodesOfPath:(NSString *)dirPath
{
    NSMutableArray *visible = [NSMutableArray array];
    // Entries that are no links resolve with their folder, so the first answers for all of them.
    int inside = -1;
    for (FSNode *node in [self rawSubnodesOfPath:dirPath]) {
        if ([node isLink] || (!showHidden && [[node name] hasPrefix:@"."])) continue;
        if (inside < 0) inside = isStrictlyInsideRoot([node path]);
        if (!inside) break;
        [visible addObject:node];
    }
    FilesTab *tab = [self activeTab];
    SortContext sc = { tab ? tab->sortKey : SortByName, tab ? tab->sortAscending : YES };
    return [visible sortedArrayUsingFunction:compareNodes context:&sc];
}

- (NSUInteger)visibleSubnodeCountOfPath:(NSString *)dirPath
{
    NSUInteger count = 0;
    int inside = -1;
    for (FSNode *node in [self rawSubnodesOfPath:dirPath]) {
        if ([node isLink] || (!showHidden && [[node name] hasPrefix:@"."])) continue;
        if (inside < 0) inside = isStrictlyInsideRoot([node path]);
        if (!inside) break;
        count++;
    }
    return count;
}

- (void)collectRecursiveMatchesInPath:(NSString *)dirPath query:(NSString *)query into:(NSMutableArray *)results depth:(int)depth
{
    if (installedSession() && depth > 0 && [[self currentPath] isEqual:@"/"]) return;
    if (remoteRoot(dirPath)) return;
    if (depth > 8 || [results count] >= 500) return;
    int inside = -1;
    for (FSNode *node in [self rawSubnodesOfPath:dirPath]) {
        if ([node isLink] || (!showHidden && [[node name] hasPrefix:@"."])) continue;
        if (inside < 0) inside = isStrictlyInsideRoot([node path]);
        if (!inside) break;
        BOOL matched = ([displayNodeName(node) rangeOfString:query options:NSCaseInsensitiveSearch].location != NSNotFound)
                    || ([kind(node) rangeOfString:query options:NSCaseInsensitiveSearch].location != NSNotFound);
        if (matched) [results addObject:node];
        if ([node isDirectory]) {
            [self collectRecursiveMatchesInPath:[node path] query:query into:results depth:depth + 1];
        }
    }
}

- (void)checkContinuity:(NSTimer *)timer
{
    if (!continuityBaseDir()) { [timer invalidate]; continuityTimer = nil; return; }
    BOOL wasMount = continuityMountRoot([self currentPath]) != nil;
    if (updateContinuityMounts()) {
        if (wasMount && !continuityMountRoot([self currentPath])) {
            [self navigate:documentsRoot() record:YES];
            [self showStatus:@"Device storage disconnected"];
        }
        [self setNeedsDisplay:YES];
    }
}

- (NSDictionary *)notesReference
{
    if (sendingToNotes || !LMNotesAvailable() || [self isBusyForExternalOpen] ||
        [self isBrowsingArchive] || isTrashDirectory([self currentPath])) return nil;
    NSArray *nodes = [self selectedNodes];
    if ([nodes count] != 1) return nil;
    return LMNotesFileReference([[nodes firstObject] path]);
}

- (void)showNotesSource:(id)sender
{
    if (![self lumenActivateWithOptions:nil]) [FilesDemo handleActivateWithOptions:nil];
}

- (void)sendToNotes:(id)sender
{
    NSDictionary *request = [self notesReference];
    if (!request) return;
    sendingToNotes = [LMActivity begin:@"Sending a link to Notes" owner:self show:@selector(showNotesSource:) stop:NULL];
    [sendingToNotes setAppIdentifier:@"org.lumenstep.files"];
    [self showStatus:@"Sending a link to Notes…"];
    [LMSend notesCapture:request target:self then:@selector(sentToNotes:)];
}

- (void)sentToNotes:(LMSend *)sent
{
    [sendingToNotes finish];
    sendingToNotes = nil;
    [self showStatus:[sent ok] ? @"Link saved in the Notes Inbox." : @"Couldn’t confirm the link. Check the Notes Inbox."];
}

- (void)sendSelectedToDevice:(NSMenuItem *)sender
{
    NSDictionary *peer = [sender representedObject];
    if (![peer isKindOfClass:[NSDictionary class]]) return;
    NSString *peerId = [peer objectForKey:@"id"];
    NSString *peerName = [peer objectForKey:@"name"] ?: peerId;
    NSMutableArray *paths = [NSMutableArray array];
    for (FSNode *n in [self selectedNodes]) {
        if (![n isLink] && ![n isDirectory]) [paths addObject:LMFSReal([n path])];
    }
    if (![paths count]) {
        [self showStatus:@"Folders and links can’t be sent. Choose one or more files."];
        return;
    }
    NSDictionary *req = [NSDictionary dictionaryWithObjectsAndKeys:
        @"send_files", @"action",
        peerId, @"peer_id",
        paths, @"paths",
        nil];
    if (lumenContinuitySendRequest(req)) {
        [self showStatus:[NSString stringWithFormat:@"Sending %lu item%@ to %@",
            (unsigned long)[paths count], [paths count] == 1 ? @"" : @"s", peerName]];
        if (getenv("LUMEN_FILES_TEST")) {
            NSLog(@"FilesContinuity: send %lu to %@", (unsigned long)[paths count], peerName);
        }
    } else {
        [self showStatus:@"The files could not be handed over. Sign out and back in, then try again."];
    }
}

static BOOL filesIsCastableExtension(NSString *ext, BOOL *outRequireVideo, NSString **outContentType)
{
    NSString *e = [ext lowercaseString];
    if (![e length]) return NO;
    if ([e isEqual:@"mp4"] || [e isEqual:@"m4v"]) { if (outRequireVideo) *outRequireVideo = YES; if (outContentType) *outContentType = @"video/mp4"; return YES; }
    if ([e isEqual:@"mkv"]) { if (outRequireVideo) *outRequireVideo = YES; if (outContentType) *outContentType = @"video/x-matroska"; return YES; }
    if ([e isEqual:@"webm"]) { if (outRequireVideo) *outRequireVideo = YES; if (outContentType) *outContentType = @"video/webm"; return YES; }
    if ([e isEqual:@"mov"]) { if (outRequireVideo) *outRequireVideo = YES; if (outContentType) *outContentType = @"video/quicktime"; return YES; }
    if ([e isEqual:@"avi"]) { if (outRequireVideo) *outRequireVideo = YES; if (outContentType) *outContentType = @"video/x-msvideo"; return YES; }
    if ([e isEqual:@"ts"]) { if (outRequireVideo) *outRequireVideo = YES; if (outContentType) *outContentType = @"video/mp2t"; return YES; }
    if ([e isEqual:@"ogv"]) { if (outRequireVideo) *outRequireVideo = YES; if (outContentType) *outContentType = @"video/ogg"; return YES; }
    if ([e isEqual:@"mp3"]) { if (outRequireVideo) *outRequireVideo = NO; if (outContentType) *outContentType = @"audio/mpeg"; return YES; }
    if ([e isEqual:@"flac"]) { if (outRequireVideo) *outRequireVideo = NO; if (outContentType) *outContentType = @"audio/flac"; return YES; }
    if ([e isEqual:@"m4a"] || [e isEqual:@"m4b"]) { if (outRequireVideo) *outRequireVideo = NO; if (outContentType) *outContentType = @"audio/mp4"; return YES; }
    if ([e isEqual:@"wav"]) { if (outRequireVideo) *outRequireVideo = NO; if (outContentType) *outContentType = @"audio/wav"; return YES; }
    if ([e isEqual:@"ogg"]) { if (outRequireVideo) *outRequireVideo = NO; if (outContentType) *outContentType = @"audio/ogg"; return YES; }
    if ([e isEqual:@"opus"]) { if (outRequireVideo) *outRequireVideo = NO; if (outContentType) *outContentType = @"audio/opus"; return YES; }
    if ([e isEqual:@"jpg"] || [e isEqual:@"jpeg"]) { if (outRequireVideo) *outRequireVideo = YES; if (outContentType) *outContentType = @"image/jpeg"; return YES; }
    if ([e isEqual:@"png"]) { if (outRequireVideo) *outRequireVideo = YES; if (outContentType) *outContentType = @"image/png"; return YES; }
    if ([e isEqual:@"webp"]) { if (outRequireVideo) *outRequireVideo = YES; if (outContentType) *outContentType = @"image/webp"; return YES; }
    return NO;
}

- (void)castSelectedToDevice:(NSMenuItem *)sender
{
    NSDictionary *dev = [sender representedObject];
    if (![dev isKindOfClass:[NSDictionary class]]) return;
    NSArray *sel = [self selectedNodes];
    if ([sel count] != 1) return;
    FSNode *node = [sel objectAtIndex:0];
    if ([node isDirectory] || [node isLink]) return;
    BOOL reqVideo = NO;
    NSString *ctype = nil;
    if (!filesIsCastableExtension(extension(node), &reqVideo, &ctype)) return;
    NSString *resolved = LMFSReal([node path]);
    NSString *tid = [dev objectForKey:@"id"];
    NSString *tName = [dev objectForKey:@"name"] ?: @"Device";
    [self showStatus:[NSString stringWithFormat:@"Connecting to %@\u2026", tName]];
    [[LMSend cast:LMCastMediaCommand(tid, resolved, ctype, [node name], @"Files", NO, 0.0)
           target:self then:@selector(castStarted:)]
        setContext:[NSArray arrayWithObjects:[node name], tName, nil]];
}

- (void)castStarted:(LMSend *)sent
{
    NSString *name = [[sent context] objectAtIndex:0], *device = [[sent context] objectAtIndex:1];
    [self showStatus:[sent ok] ? [NSString stringWithFormat:@"Casting %@ to %@", name, device]
        : [NSString stringWithFormat:@"Could not cast to %@", device]];
}

- (void)stopCastingFromFiles:(id)sender
{
    (void)sender;
    [LMSend cast:LMCastStopCommand() target:nil then:NULL];
    [self showStatus:@"Stopped casting"];
}

- (void)openCastingSettingsFromFiles:(id)sender
{
    (void)sender;
    [LMSend openCastSettings];
}

- (void)castSelectedFromFileMenu:(id)sender
{
    (void)sender;
    NSArray *sel = [self selectedNodes];
    BOOL inTrash = isTrashDirectory([self currentPath]);
    BOOL inArchive = [self isBrowsingArchive];
    BOOL reqVideo = NO;
    if ([sel count] == 1 && !inTrash && !inArchive && LMCastRuntimeDir() != nil) {
        FSNode *node = [sel objectAtIndex:0];
        if (![node isDirectory] && ![node isLink] && filesIsCastableExtension(extension(node), &reqVideo, NULL)) {
            NSMenu *castMenu = [[[NSMenu alloc] initWithTitle:@"Cast to Device"] autorelease];
            LMCastPopulateMenu(castMenu, reqVideo, self,
                               @selector(castSelectedToDevice:),
                               @selector(stopCastingFromFiles:),
                               @selector(openCastingSettingsFromFiles:));
            NSEvent *ev = [NSApp currentEvent];
            if (ev && [self window]) {
                [NSMenu popUpContextMenu:castMenu withEvent:ev forView:self];
                return;
            }
        }
    }
    [LMSend openCastSettings];
}

- (void)openPhoneSettings:(id)sender
{
    (void)sender;
    if (!lumenContinuityOpenSettings()) [self showStatus:@"Pair a phone under Continuity in System Settings"];
}

// The paired phones, then the way to pair one.
- (NSMenu *)phoneMenu
{
    NSMenu *menu = [[[NSMenu alloc] initWithTitle:@"Send to Phone"] autorelease];
    [menu setAutoenablesItems:NO];
    NSArray *phones = lumenContinuityPeers();
    for (NSDictionary *phone in phones) {
        BOOL near = [[phone objectForKey:@"online"] boolValue];
        NSString *name = [phone objectForKey:@"name"];
        NSMenuItem *item = [menu addItemWithTitle:near ? name : [name stringByAppendingString:@" (away)"]
                                           action:@selector(sendSelectedToDevice:) keyEquivalent:@""];
        [item setTarget:self];
        [item setRepresentedObject:phone];
        [item setEnabled:near];
    }
    if ([phones count]) [menu addItem:[NSMenuItem separatorItem]];
    [[menu addItemWithTitle:[phones count] ? @"Phone Settings…" : @"Pair a Phone…"
                     action:@selector(openPhoneSettings:) keyEquivalent:@""] setTarget:self];
    return menu;
}

- (void)sendSelectedToPhone:(id)sender
{
    NSEvent *event = [NSApp currentEvent];
    if ([lumenContinuityPeers() count] && event) [NSMenu popUpContextMenu:[self phoneMenu] withEvent:event forView:self];
    else [self openPhoneSettings:sender];
}

- (void)checkDrives:(NSTimer *)timer
{
    if (!installedSession()) { [timer invalidate]; return; }
    (void)timer;
    BOOL wasDrive=driveRoot([self currentPath]) != nil;
    NSDictionary *beforeDrives = [[driveRoots retain] autorelease];
    if (updateDriveRoots()) {
        for (NSString *label in beforeDrives) {
            NSString *oldRoot = [[beforeDrives objectForKey:label] objectForKey:@"path"];
            if (![oldRoot length]) continue;
            BOOL stillMounted = NO;
            for (NSDictionary *mount in [driveRoots allValues]) {
                if ([[mount objectForKey:@"path"] isEqual:oldRoot]) { stillMounted = YES; break; }
            }
            if (!stillMounted) [[FilesThumbnailManager shared] cancelUnder:oldRoot];
        }
        if (wasDrive && !driveRoot([self currentPath])) [self navigate:NSHomeDirectory() record:YES];
        [self setNeedsDisplay:YES];
    }
    // The list is shared, so every window hears about a change from whichever one read it.
    NSDictionary *before = [[volumeRoots retain] autorelease];
    if (updateVolumeRoots())
        [[NSNotificationCenter defaultCenter] postNotificationName:@"FilesVolumesChanged" object:before];
}

- (void)volumesChanged:(NSNotification *)note
{
    NSString *cur = [self currentBrowsedArchiveFile] ?: [self currentPath];
    if (!volumeName(cur)) for (NSDictionary *mount in [[note object] allValues]) {
        NSString *root = [mount objectForKey:@"path"];
        if ([cur isEqual:root] || [cur hasPrefix:[root stringByAppendingString:@"/"]]) {
            NSString *name = [[[note object] allKeysForObject:mount] lastObject];
            [self navigate:NSHomeDirectory() record:YES];
            // Leaving on purpose is said by the eject itself.
            if (name && ![ejecting objectForKey:name])
                [self showStatus:[NSString stringWithFormat:[mount objectForKey:@"network"] ? @"%@ was disconnected" : @"%@ was removed", name]];
            break;
        }
    }
    [self setNeedsDisplay:YES];
}

// Release an attached volume so it can be unplugged. Leaving it first closes
// this window's own watches. Anything else still using it makes the release
// fail, and the volume stays listed.
- (void)ejectVolume:(NSString *)name
{
    NSArray *arguments = volumeReleaseArguments(name);
    if (!arguments || [ejecting objectForKey:name]) return;
    NSString *root = [[volumeRoots objectForKey:name] objectForKey:@"path"];
    if ([volumeName([self currentPath]) isEqual:name]) [self navigate:NSHomeDirectory() record:YES];
    // A read of ours still out on the volume would keep it in use. Give them
    // up, and give a slow drive a few seconds to hand back the ones under way.
    [[LMDisk shared] cancelUnder:root];
    [[FilesThumbnailManager shared] cancelUnder:root];
    if (!ejecting) ejecting = [NSMutableDictionary new];
    [ejecting setObject:[NSNull null] forKey:name];
    [self showStatus:[NSString stringWithFormat:networkVolume(name) ? @"Disconnecting %@…" : @"Ejecting %@…", name]];
    [self setNeedsDisplay:YES];
    [FilesDemo releaseVolume:[NSArray arrayWithObjects:name, arguments, root ?: @"", [NSNumber numberWithInt:0], [NSNumber numberWithBool:networkVolume(name)], nil]];
}

// The window that asked may close while a slow drive hands its reads back.
+ (void)releaseVolume:(NSArray *)request
{
    NSString *name = [request objectAtIndex:0], *root = [request objectAtIndex:2];
    NSArray *arguments = [request objectAtIndex:1];
    int waited = [[request objectAtIndex:3] intValue];
    if ([root length] && [[LMDisk shared] readingAt:root] && waited < 50) {
        [self performSelector:@selector(releaseVolume:) withObject:[NSArray arrayWithObjects:name, arguments, root,
            [NSNumber numberWithInt:waited + 1], [request objectAtIndex:4], nil] afterDelay:0.1];
        return;
    }
    [ejecting removeObjectForKey:name];
    NSTask *task = [[[NSTask alloc] init] autorelease];
    [task setLaunchPath:@"/usr/bin/gio"];
    [task setArguments:arguments];
    BOOL network = [[request objectAtIndex:4] boolValue];
    [task setStandardError:[NSPipe pipe]];
    [task setStandardOutput:[NSFileHandle fileHandleWithNullDevice]];
    @try { [task launch]; }
    @catch (NSException *error) {
        [[FilesDemo bestWindow] showStatus:[NSString stringWithFormat:network ? @"Could not disconnect from %@" : @"Could not eject %@", name]];
        return;
    }
    [ejecting setObject:task forKey:name];
    [[NSNotificationCenter defaultCenter] addObserver:[FilesDemo class] selector:network ? @selector(disconnected:) : @selector(ejectFinished:)
        name:NSTaskDidTerminateNotification object:task];
    [[FilesDemo bestWindow] setNeedsDisplay:YES];
}

// The window that asked may have closed by now, so the class reports the outcome.
+ (void)released:(NSNotification *)note network:(BOOL)network
{
    NSTask *task = [note object];
    NSString *name = [[[[ejecting allKeysForObject:task] lastObject] retain] autorelease];
    [[NSNotificationCenter defaultCenter] removeObserver:self name:NSTaskDidTerminateNotification object:task];
    [[task retain] autorelease];
    [ejecting removeObjectForKey:name];
    FilesDemo *view = [FilesDemo bestWindow];
    if ([task terminationStatus] == 0) {
        // An image has nothing to unplug.
        [view showStatus:[NSString stringWithFormat:network ? @"%@ is disconnected" : volumeImage(name) ? @"%@ is closed" : @"%@ can be removed", name]];
    } else {
        NSData *bytes = [[[task standardError] fileHandleForReading] availableData];
        NSString *reason = [[[NSString alloc] initWithData:bytes encoding:NSUTF8StringEncoding] autorelease];
        BOOL busy = [reason rangeOfString:@"busy" options:NSCaseInsensitiveSearch].location != NSNotFound;
        [view showStatus:[NSString stringWithFormat:busy ? @"%@ is in use. Close its files and try again."
                                                         : network ? @"Could not disconnect from %@" : @"Could not eject %@", name]];
        NSLog(@"Files: eject %@ failed: %@", name, reason);
    }
    [view checkDrives:nil];
    [[NSNotificationCenter defaultCenter] postNotificationName:@"FilesVolumesChanged" object:nil];
}

+ (void)ejectFinished:(NSNotification *)note { [self released:note network:NO]; }
+ (void)disconnected:(NSNotification *)note { [self released:note network:YES]; }

- (void)ejectContextVolume:(id)sender { (void)sender; [self ejectVolume:volumeName(contextTargetPath)]; }
- (void)ejectCurrentVolume:(id)sender { (void)sender; [self ejectVolume:volumeName([self currentPath])]; }

- (void)refresh
{
    if (![self inRecents]) loadDriveNames([self currentPath]);
    FilesTab *tab = [self activeTab];
    NSString *query = [searchField stringValue] ?: @"";
    if (tab) {
        [tab->searchQuery release];
        tab->searchQuery = [query copy];
    }

    NSMutableArray *visible = [NSMutableArray array];
    if (tab && tab->searchRecursive && remoteRoot([self currentPath])) {
        tab->searchRecursive = NO;
        [self showStatus:@"Search is limited to this folder"];
    }
    if ([self inRecents]) {
        tab->searchRecursive = NO;
        [self filterRecents:query into:visible];
    } else if ([query length] && tab && tab->searchRecursive) {
        [self collectRecursiveMatchesInPath:[self currentPath] query:query into:visible depth:0];
    } else {
        NSArray *sourceNodes = [self rawSubnodesOfPath:[self currentPath]];
        int inside = -1;
        for (FSNode *node in sourceNodes) {
            if ([node isLink] || (!showHidden && [[node name] hasPrefix:@"."])) continue;
            if (inside < 0) inside = isStrictlyInsideRoot([node path]);
            if (!inside) break;
            if (![query length] ||
                [displayNodeName(node) rangeOfString:query options:NSCaseInsensitiveSearch].location != NSNotFound ||
                ([query length] >= 3 && [kind(node) rangeOfString:query options:NSCaseInsensitiveSearch].location != NSNotFound)) {
                [visible addObject:node];
            }
        }
    }

    SortContext sc = { tab ? tab->sortKey : SortByName, tab ? tab->sortAscending : YES };
    [items release];
    items = [self inRecents] ? [visible copy] : [[visible sortedArrayUsingFunction:compareNodes context:&sc] retain];

    if (tab && tab->viewMode != ViewColumns) tab->scrollOffset = MIN(tab->scrollOffset,[self scrollLimit]);
    [collection publish:[items valueForKey:@"path"]];
    [self syncSelection];
    [self layoutControls];

    if (getenv("LUMEN_FILES_TEST")) {
        NSLog(@"Files: %@, %lu items, query <%@>",
              displayPathName([self currentPath]), (unsigned long)[items count], query);
    }
    [self readFolderPhase];
    [self syncDirectoryWatches];
    [self setNeedsDisplay:YES];
}

- (void)addWatchDirectoryForPath:(NSString *)rawPath intoSet:(NSMutableSet *)set
{
    if (![rawPath length]) return;
    NSString *arcFile = nil;
    NSString *watchTarget = LMArchiveParseVirtualPath(rawPath, &arcFile, NULL)
        ? [arcFile stringByDeletingLastPathComponent]
        : rawPath;
    NSString *real = LMFSReal(watchTarget);
    if ([real length] && isInsideRoot(real) && !remoteRoot(real)) {
        [set addObject:real];
    }
}

- (NSSet *)desiredWatchedDirectories
{
    NSMutableSet *set = [NSMutableSet set];
    if (closingWindow) return set;
    if ([self inRecents]) {
        [set addObject:LMRecentDirectory()];
        return set;
    }
    [self addWatchDirectoryForPath:[self currentPath] intoSet:set];
    FilesTab *tab = [self activeTab];
    if (tab && tab->viewMode == ViewColumns) {
        for (NSString *cp in [self columnPaths]) [self addWatchDirectoryForPath:cp intoSet:set];
    }
    if (previewWindow && [previewWindow isVisible] && selection && ([selection isDirectory] || [selection isArchive])) {
        [self addWatchDirectoryForPath:[selection path] intoSet:set];
    }
    return set;
}

- (void)teardownDirectoryWatches
{
    [watchRefreshTimer invalidate];
    watchRefreshTimer = nil;
    pendingWatchRefresh = NO;
    if (watchFD >= 0) {
        if (watchRegistered) {
            [[NSRunLoop mainRunLoop] removeEvent:(void *)(intptr_t)watchFD
                                            type:ET_RDESC
                                         forMode:NSDefaultRunLoopMode
                                             all:YES];
            watchRegistered = NO;
        }
        close(watchFD);
        watchFD = -1;
    }
    [watchedPathsByWD removeAllObjects];
    [watchDescriptorsByPath removeAllObjects];
}

- (void)syncDirectoryWatches
{
    if (closingWindow) return;
    NSSet *desired = [self desiredWatchedDirectories];
    if (![desired count]) {
        if (watchFD >= 0 && [watchDescriptorsByPath count]) {
            for (NSString *p in [watchDescriptorsByPath allKeys]) {
                NSNumber *wdNum = [watchDescriptorsByPath objectForKey:p];
                if (wdNum) inotify_rm_watch(watchFD, [wdNum intValue]);
            }
            [watchedPathsByWD removeAllObjects];
            [watchDescriptorsByPath removeAllObjects];
        }
        return;
    }
    if (watchFD < 0) {
        watchFD = inotify_init1(IN_NONBLOCK | IN_CLOEXEC);
        if (watchFD < 0) return;
        watchList++;
        [watchesComing removeAllObjects];
        if (!watchedPathsByWD) watchedPathsByWD = [NSMutableDictionary new];
        if (!watchDescriptorsByPath) watchDescriptorsByPath = [NSMutableDictionary new];
        [[NSRunLoop mainRunLoop] addEvent:(void *)(intptr_t)watchFD
                                     type:ET_RDESC
                                  watcher:self
                                  forMode:NSDefaultRunLoopMode];
        watchRegistered = YES;
    }

    NSArray *existing = [[watchDescriptorsByPath allKeys] copy];
    for (NSString *p in existing) {
        if (![desired containsObject:p]) {
            NSNumber *wdNum = [watchDescriptorsByPath objectForKey:p];
            if (wdNum) {
                inotify_rm_watch(watchFD, [wdNum intValue]);
                [watchedPathsByWD removeObjectForKey:wdNum];
            }
            [watchDescriptorsByPath removeObjectForKey:p];
        }
    }
    [existing release];

    // Watching a folder looks it up on its disk, so a reader thread asks. It
    // gets its own handle on the watch list, which closing ours cannot pull away.
    if (!watchesComing) watchesComing = [NSMutableSet new];
    for (NSString *p in desired) {
        if ([watchDescriptorsByPath objectForKey:p] || [watchesComing containsObject:p]) continue;
        int handle = dup(watchFD);
        if (handle < 0) continue;
        [watchesComing addObject:p];
        [[LMDisk shared] carryOut:filesWatchWork path:p
            context:[NSArray arrayWithObjects:[NSNumber numberWithInt:handle], [NSNumber numberWithUnsignedInteger:watchList], nil]
            target:self then:@selector(watchAdded:)];
    }
}

- (void)watchAdded:(LMDiskAsk *)ask
{
    NSString *p = [ask path];
    [watchesComing removeObject:p];
    NSNumber *wdNum = [ask answer];
    // The list it was added to may be gone, and the folder may be out of view.
    if (!wdNum || closingWindow || watchFD < 0 || [[ask->context lastObject] unsignedIntegerValue] != watchList) return;
    if (![[self desiredWatchedDirectories] containsObject:p]) {
        if (![watchedPathsByWD objectForKey:wdNum]) inotify_rm_watch(watchFD, [wdNum intValue]);
        return;
    }
    NSString *prev = [watchedPathsByWD objectForKey:wdNum];
    if (prev && ![prev isEqual:p]) [watchDescriptorsByPath removeObjectForKey:prev];
    [watchedPathsByWD setObject:p forKey:wdNum];
    [watchDescriptorsByPath setObject:wdNum forKey:p];
}

- (void)scheduleWatchRefreshWithDelay:(NSTimeInterval)delay
{
    if (closingWindow || watchRefreshTimer) return;
    watchRefreshTimer = [NSTimer scheduledTimerWithTimeInterval:delay
                                                         target:self
                                                       selector:@selector(watchRefreshTick:)
                                                       userInfo:nil
                                                        repeats:NO];
}

- (void)watchRefreshTick:(NSTimer *)timer
{
    (void)timer;
    watchRefreshTimer = nil;
    if (closingWindow) return;
    if (pathEditing || renamingPath != nil || dragArmed || ([self window] && LMWindowHasActiveSheet([self window]))) {
        pendingWatchRefresh = YES;
        [self scheduleWatchRefreshWithDelay:0.25];
        return;
    }
    pendingWatchRefresh = NO;
    if ([self inRecents]) { [self loadRecentsKeepingOrder:YES]; return; }
    NSString *cur = [self currentPath];
    NSString *arcFile = nil;
    if (LMArchiveParseVirtualPath(cur, &arcFile, NULL)) {
        [LMArchiveIndex invalidateCacheForPath:arcFile];
        [[LMDisk shared] forget:arcFile];
        LMFSNode *vn = [LMFSNode nodeWithPath:cur];
        // Only a folder known to be gone is left. One that has not answered stays.
        if (![vn isPending] && !LMFSUnknown(arcFile) && (![vn isValid] || ![vn isDirectory])) {
            NSString *fallback = [arcFile stringByDeletingLastPathComponent];
            BOOL fbDir = NO;
            while ([fallback length] > 1 && isInsideRoot(fallback)) {
                if (LMFSExists(fallback, &fbDir) && fbDir) break;
                NSString *next = [fallback stringByDeletingLastPathComponent];
                if ([next isEqual:fallback]) break;
                fallback = next;
            }
            if (!isInsideRoot(fallback) || !LMFSExists(fallback, &fbDir) || !fbDir) {
                fallback = documentsRoot();
            }
            [self navigate:fallback record:YES];
            return;
        }
        readAgain = YES;
        [self refresh];
        readAgain = NO;
        return;
    }
    BOOL isDir = NO;
    if ([cur length] && !driveRoot(cur) && !volumeName(cur) && !LMFSUnknown(cur) && (!LMFSExists(cur, &isDir) || !isDir)) {
        NSString *fallback = [cur stringByDeletingLastPathComponent];
        while ([fallback length] > 1 && isInsideRoot(fallback)) {
            BOOL fbDir = NO;
            if (LMFSExists(fallback, &fbDir) && fbDir) break;
            NSString *next = [fallback stringByDeletingLastPathComponent];
            if ([next isEqual:fallback]) break;
            fallback = next;
        }
        if (!isInsideRoot(fallback) || !LMFSExists(fallback, &isDir) || !isDir) {
            fallback = documentsRoot();
        }
        [self navigate:fallback record:YES];
        return;
    }
    if (getenv("LUMEN_FILES_TEST")) {
        NSLog(@"FilesWatch: refresh %@", displayPathName(cur));
    }
    readAgain = YES;
    [self refresh];
    readAgain = NO;
}

- (void)receivedEvent:(void *)data type:(RunLoopEventType)type extra:(void *)extra forMode:(NSString *)mode
{
    (void)extra;
    (void)mode;
    if (type != ET_RDESC || watchFD < 0 || (intptr_t)data != watchFD) return;
    char buf[8192] __attribute__((aligned(__alignof__(struct inotify_event))));
    BOOL shouldRefresh = NO;
    for (;;) {
        ssize_t n = read(watchFD, buf, sizeof(buf));
        if (n < 0) {
            if (errno == EINTR) continue;
            break;
        }
        if (n == 0) break;
        ssize_t off = 0;
        while (off < n) {
            struct inotify_event *ev = (struct inotify_event *)(buf + off);
            off += (ssize_t)sizeof(struct inotify_event) + (ssize_t)ev->len;
            if (ev->mask & IN_IGNORED) {
                NSNumber *wdNum = [NSNumber numberWithInt:ev->wd];
                NSString *p = [watchedPathsByWD objectForKey:wdNum];
                if (p) [watchDescriptorsByPath removeObjectForKey:p];
                [watchedPathsByWD removeObjectForKey:wdNum];
                continue;
            }
            if (ev->mask & (IN_Q_OVERFLOW | IN_DELETE_SELF | IN_MOVE_SELF)) {
                shouldRefresh = YES;
                continue;
            }
            if ([self inRecents] && ev->len && strcmp(ev->name, "history.json")) continue;
            if (ev->len > 0 && ev->name[0] != '\0' && !showHidden && ev->name[0] == '.') {
                continue;
            }
            if (ev->mask & (IN_CREATE | IN_DELETE | IN_MOVED_FROM | IN_MOVED_TO | IN_CLOSE_WRITE | IN_ATTRIB)) {
                shouldRefresh = YES;
            }
        }
    }
    if (shouldRefresh) {
        [self scheduleWatchRefreshWithDelay:0.12];
    }
}

- (void)reloadFolder:(id)sender
{
    if ([self inRecents]) { [self loadRecentsKeepingOrder:NO]; return; }
    (void)sender;
    if (failedPath) {
        [self navigate:failedPath record:NO];
        return;
    }
    BOOL playingMedia = (previewWindow && [previewWindow isVisible] &&
                         selection && ![selection isDirectory] && isMediaExtension(extension(selection)));
    forceInspectorReload = !playingMedia;
    [[LMDisk shared] outdate:resolveBrowsePath([self currentPath])];
    [[FilesThumbnailManager shared] clearRemoteBackoffForPath:resolveBrowsePath([self currentPath])];
    readAgain = YES;
    [self refresh];
    readAgain = NO;
    forceInspectorReload = NO;
    if (getenv("LUMEN_FILES_TEST")) {
        NSLog(@"FilesRefresh: %@", displayPathName([self currentPath]));
    }
}

- (void)folderViewsChanged:(NSNotification *)note
{
    if ([note object] == self) return;
    FilesTab *tab = [self activeTab];
    if (!tab) return;
    [self applyFolderViewForPath:tab->currentPath toTab:tab previousPath:tab->currentPath previousMode:tab->viewMode];
    [self refresh];
    [self layoutControls];
}

- (void)appearanceChanged:(NSNotification *)note
{
    (void)note;
    LMAppearanceRefresh();
    LMPalette p = LMPaletteCurrent();
    NSColor *ink = LMRawColor(p.ink);
    NSColor *fieldBg = LMRawColor(p.controlBg);
    for (LMBarField *field in [NSArray arrayWithObjects:searchField, pathField, inlineEditField, nil]) {
        [field setTextColor:ink];
        [field setBackgroundColor:fieldBg];
        LMSyncTextFieldEditor(field);
    }
    searchContainer->palette = p;
    pathContainer->palette = p;
    [viewSegments setSelectedIndex:[viewSegments selectedIndex]];
    [scopeSegments setSelectedIndex:[scopeSegments selectedIndex]];
    [self layoutControls];
    for (NSView *sub in [self subviews]) [sub setNeedsDisplay:YES];
    for (NSView *sub in [searchContainer subviews]) [sub setNeedsDisplay:YES];
    for (NSView *sub in [pathContainer subviews]) [sub setNeedsDisplay:YES];
    for (NSView *sub in [inspectorControlsClip subviews]) [sub setNeedsDisplay:YES];
    for (NSView *sub in [tabStrip subviews]) [sub setNeedsDisplay:YES];
    for (NSView *sub in [tabStrip->docView subviews]) [sub setNeedsDisplay:YES];
    [self setNeedsDisplay:YES];
}

- (void)pathTextChanged:(NSNotification *)note
{
    (void)note;
    if (pathEditError) {
        pathEditError = NO;
        pathContainer->hasError = NO;
        [pathContainer setNeedsDisplay:YES];
        [self setNeedsDisplay:YES];
    }
}

- (void)renameTextChanged:(NSNotification *)note
{
    (void)note;
    if (renameError) {
        renameError = NO;
        [self setNeedsDisplay:YES];
    }
}

- (void)contentsChanged:(NSNotification *)note
{
    (void)note;
    if (suppressSearchNotify) return;
    [pendingRecentSelection release]; pendingRecentSelection = nil;
    FilesTab *tab = [self activeTab];
    if (![tab->searchQuery length] && [[searchField stringValue] length]) {
        [tab->beforeSearch release]; tab->beforeSearch = [[self visit] retain];
    }
    if (![[searchField stringValue] length] && tab->beforeSearch) {
        [self restoreVisit:tab->beforeSearch];
        return;
    }
    tab->scrollOffset = 0;
    [collection setIndexes:[NSIndexSet indexSet]];
    [self refresh];
}

- (void)filesChanged:(NSNotification *)note
{
    (void)note;
    // Files changed something itself: what the folders in view said before no longer stands.
    [[LMDisk shared] outdate:resolveBrowsePath([self currentPath])];
    [[FilesThumbnailManager shared] clearRemoteBackoffForPath:resolveBrowsePath([self currentPath])];
    readAgain = YES;
    [self refresh];
    readAgain = NO;
}

- (void)resizeSubviewsWithOldSize:(NSSize)old
{
    [super resizeSubviewsWithOldSize:old];
    [self refreshSurfaceHoverTracking];
    if ([self docksInspector]) compactInspector = NO;
    [inspectorMotion setExpanded:[self docksInspector] ? inspectorVisible : compactInspector animated:NO];
    [self layoutControls];
    if ([tabs count]) {
        FilesTab *tab = [self activeTab];
        if (tab->viewMode != ViewColumns) tab->scrollOffset = MIN(tab->scrollOffset,[self scrollLimit]);
        [self favoritesChanged:nil];
        [self revealFocus];
        [self repositionRename];
    }
}

- (void)controlTextDidBeginEditing:(NSNotification *)note
{
    id obj = [note object];
    if ([obj isKindOfClass:[NSTextField class]]) {
        LMPalette p = LMPaletteCurrent();
        [(NSTextField *)obj setTextColor:LMRawColor(p.ink)];
        [(NSTextField *)obj setBackgroundColor:LMRawColor(p.controlBg)];
        LMSyncTextFieldEditor((NSTextField *)obj);
    }
    if (obj == searchField) {
        searchContainer->focused = YES;
        [searchContainer setNeedsDisplay:YES];
    } else if (obj == pathField) {
        pathContainer->focused = YES;
        [pathContainer setNeedsDisplay:YES];
    }
    [self setNeedsDisplay:YES];
}

- (void)controlTextDidEndEditing:(NSNotification *)note
{
    id obj = [note object];
    int movement = [[[note userInfo] objectForKey:@"NSTextMovement"] intValue];
    if (obj == searchField) {
        searchContainer->focused = NO;
        [searchContainer setNeedsDisplay:YES];
    }
    if (obj == pathField && pathEditing) {
        if (movement == NSTabTextMovement) {
            suppressNextPathCommit = YES;
            [self completePathInput];
            [self performSelector:@selector(refocusPathField) withObject:nil afterDelay:0.0];
            return;
        }
        if (movement == NSReturnTextMovement) {
            return;
        }
        if (!committingPathEdit && !pathEditError) {
            suppressNextPathCommit = YES;
            [self endPathEditAndFocusSelf:NO];
        }
        return;
    }
    if (obj == inlineEditField && renamingPath) {
        if (movement == NSReturnTextMovement) {
            return;
        }
        if (!committingRename && !renameError) {
            suppressNextRenameCommit = YES;
            [self endRenameAndFocusSelf:NO];
        }
        return;
    }
    [self setNeedsDisplay:YES];
}

- (void)finishSearch:(id)sender
{
    (void)sender;
    [[self window] makeFirstResponder:self];
}

- (BOOL)control:(NSControl *)control textView:(NSTextView *)textView doCommandBySelector:(SEL)command
{
    (void)textView;
    if (control == searchField && sel_isEqual(command, @selector(cancelOperation:))) {
        [self clearSearch:self];
        return YES;
    }
    if (control == pathField) {
        if (sel_isEqual(command, @selector(cancelOperation:))) {
            [self endPathEditAndFocusSelf:YES];
            return YES;
        }
        if (sel_isEqual(command, @selector(insertTab:))) {
            [self completePathInput];
            return YES;
        }
    }
    if (control == inlineEditField && sel_isEqual(command, @selector(cancelOperation:))) {
        [self endRenameAndFocusSelf:YES];
        return YES;
    }
    return NO;
}

- (void)clearSearch:(id)sender
{
    if (sender != clearSearchButton) [clearSearchButton acknowledgePress];
    FilesTab *tab = [self activeTab];
    if (tab) {
        tab->searchRecursive = NO;
        tab->scrollOffset = 0;
    }
    suppressSearchNotify = YES;
    [[self window] makeFirstResponder:self];
    [searchField setStringValue:@""];
    searchContainer->focused = NO;
    suppressSearchNotify = NO;
    if (tab && tab->beforeSearch) [self restoreVisit:tab->beforeSearch];
    else [self refresh];
}

- (void)applyMediaProbeResult:(LumenMediaProbeResult *)res
{
    if (!res || res->generation != mediaProbeGeneration) return;
    if (!selection || ![[selection path] isEqual:res->path]) return;

    mediaDuration = res->duration;
    mediaWidth = res->width;
    mediaHeight = res->height;
    [mediaArtist release];
    mediaArtist = [res->artist copy];

    if (res->isVideo && res->posterRGB && res->posterWidth > 0 && res->posterHeight > 0) {
        NSImage *poster = lumenImageFromRGBCopy((const unsigned char *)[res->posterRGB bytes],
                                                res->posterWidth, res->posterHeight);
        if (poster) {
            [thumbnail release];
            thumbnail = [poster retain];
            mediaThumbnailIsVideo = YES;
        }
    } else if (!res->isVideo && res->coverArt) {
        [thumbnail release];
        thumbnail = [res->coverArt retain];
        mediaThumbnailIsVideo = NO;
    }
    [self setNeedsDisplay:YES];
}

- (NSImage *)quickLookImageForNode:(FSNode *)target pdfPages:(NSInteger *)outPages
{
    if (outPages) *outPages = 0;
    if (!target || [target isDirectory]) return nil;
    NSString *ext = extension(target);
    if (isImageExtension(ext)) {
        NSImage *img = (selection && [[target path] isEqual:[selection path]]) ? thumbnail : nil;
        return img ?: readNodePicture(target, FilesPictureLimit);
    }
    if (isPDFExtension(ext)) {
        if (selection && [[target path] isEqual:[selection path]] && thumbnail && pdfPageCount > 0) {
            if (outPages) *outPages = pdfPageCount;
            // Re-render at higher Quick Look resolution from cached bounded bytes
        }
        NSData *data = readBoundedNodeData(target, FilesPictureLimit);
        if (data) return filesRenderPDFPreviewData(data, 1024, outPages);
        return nil;
    }
    if (isSVGExtension(ext)) {
        if (remoteRoot([target path])) return nil;
        NSData *data = readBoundedNodeData(target, FilesThumbSVGLimit);
        if (data) return filesRenderSVGPreviewData(data, 1024);
        return nil;
    }
    if ([ext isEqual:@"url"] && showIconPreviews && isRcloneDrivePath([target path])) {
        FilesThumbEntry *entry = [[FilesThumbnailManager shared] cachedEntryForNode:target];
        if (entry && entry->kind != FilesThumbNone && entry->image) return entry->image;
    }
    return nil;
}

- (void)updateQuickLookIfVisible
{
    if (!previewWindow || ![previewWindow isVisible]) return;
    if ([self inRecents] && !selection) { [self quickLookClose]; return; }
    FSNode *target = selection ?: [LMFSNode nodeWithPath:[self currentPath]];
    if (!target || ![target isValid]) return;
    NSArray *children = [target isDirectory]
        ? [self sortedSubnodesOfPath:[target path]]
        : ([target isArchive] ? [self sortedSubnodesOfPath:LMArchiveVirtualRootPath([target path])] : nil);
    NSInteger qlPages = 0;
    NSImage *img = [self quickLookImageForNode:target pdfPages:&qlPages];
    previewWindow->pdfPageCount = qlPages;
    [previewWindow displayNode:target image:img folderChildren:children];
}

- (BOOL)isNodeSelected:(FSNode *)node
{
    return node && [[collection selectedKeys] containsObject:[node path]];
}

- (NSDictionary *)lumenConsoleSelection
{
    if ([self isBusyForExternalOpen] || [self isBrowsingArchive] || isTrashDirectory([self currentPath])) return nil;
    NSArray *nodes = [self selectedNodes];
    if (![nodes count] || [nodes count] > 64) return nil;
    for (FSNode *node in nodes)
        if ([node isDirectory] || [node isLink] || isProtectedItemPath([node path])) return nil;
    return [NSDictionary dictionaryWithObject:[nodes valueForKey:@"path"] forKey:@"paths"];
}

- (NSArray *)selectedNodes
{
    return [items objectsAtIndexes:[collection indexes]];
}

- (void)collectionChanged
{
    [self updateScrollers];
    [self setNeedsDisplay:YES];
    LMAccessibilityCollectionDidChange(self);
}

- (void)syncSelection
{
    NSUInteger i = [collection focusIndex];
    FSNode *node = i < [items count] ? [items objectAtIndex:i] : nil;
    if (![self isNodeSelected:node]) node = [[self selectedNodes] firstObject];
    NSUInteger selCount = [[collection selectedKeys] count];
    // A preview that was still on its way is asked for again.
    BOOL sameSingleFile = (!forceInspectorReload && !selectionPending &&
                           selection != nil && node != nil && selCount <= 1 && prevSelectedCount <= 1 &&
                           ![selection isDirectory] && ![node isDirectory] &&
                           [[selection path] isEqual:[node path]] &&
                           [selection fileSize] == [node fileSize] &&
                           (([selection modificationDate] == nil && [node modificationDate] == nil) ||
                            [[selection modificationDate] isEqualToDate:[node modificationDate]]));
    prevSelectedCount = selCount;
    [node retain]; [selection release]; selection = node;
    if (sameSingleFile) {
        [self layoutControls];
        [self collectionChanged];
        return;
    }
    [thumbnail release]; thumbnail = nil;
    pdfPageCount = 0;
    [textSnippet release]; textSnippet = nil;
    textLineCount = 0;
    filesPreviewPending = NO;
    mediaProbeGeneration++;
    mediaDuration = 0.0;
    mediaWidth = 0;
    mediaHeight = 0;
    mediaThumbnailIsVideo = NO;
    [mediaArtist release]; mediaArtist = nil;

    if (node && [[collection selectedKeys] count] <= 1) {
        NSString *ext = extension(node);
        if (remoteRoot([node path])) {
            // Selecting a cloud item should never download its contents.
            // Space or Open explicitly requests the file.
        } else if (![node isDirectory] && isImageExtension(ext)) {
            thumbnail = [readNodePicture(node, FilesPictureLimit) retain];
        } else if (![node isDirectory] && isPDFExtension(ext)) {
            NSData *pdfData = readBoundedNodeData(node, FilesPictureLimit);
            if (pdfData) thumbnail = [filesRenderPDFPreviewData(pdfData, 512, &pdfPageCount) retain];
        } else if (![node isDirectory] && isSVGExtension(ext)) {
            NSData *svgData = readBoundedNodeData(node, FilesThumbSVGLimit);
            if (svgData) thumbnail = [filesRenderSVGPreviewData(svgData, 512) retain];
        } else if (![node isDirectory] && isMediaExtension(ext) && ![node isVirtualArchiveEntry]) {
            if (!(previewWindow && [previewWindow isVisible])) {
                lumenStartMediaProbeAsync([node path], isVideoExtension(ext), mediaProbeGeneration, self);
            }
        } else if (![node isDirectory]) {
            textSnippet = [extractTextPreview(node, &textLineCount) copy];
        }
    }
    [self updateQuickLookIfVisible];
    selectionPending = filesPreviewPending;
    [NSObject cancelPreviousPerformRequestsWithTarget:self selector:@selector(prepareNextPicture) object:nil];
    if (thumbnail && !selectionPending && isImageExtension(extension(node)))
        [self performSelector:@selector(prepareNextPicture) withObject:nil afterDelay:0.12];
    picturesBackward = i < pictureIndex;
    pictureIndex = i;
    if ([self activeTab] && [self activeTab]->viewMode == ViewColumns) {
        [self syncDirectoryWatches];
    }
    [self layoutControls];
    [self collectionChanged];
}

// Someone who looks at one photo after another finds the next one ready.
- (void)prepareNextPicture
{
    if (picturesBackward && !pictureIndex) return;
    NSUInteger i = picturesBackward ? pictureIndex - 1 : pictureIndex + 1;
    FSNode *node = i < [items count] ? [items objectAtIndex:i] : nil;
    if (!node || [node isDirectory] || [node isLink] || remoteRoot([node path]) || !isImageExtension(extension(node)) ||
        [node fileSize] > FilesPictureLimit) return;
    LMFSPreparePicture([node path], FilesPictureLimit);
}

- (void)select:(FSNode *)node
{
    NSUInteger index = node ? [[collection keys] indexOfObject:[node path]] : NSNotFound;
    [collection setIndexes:index == NSNotFound ? [NSIndexSet indexSet] : [NSIndexSet indexSetWithIndex:index]];
    [self syncSelection];
}

- (void)selectNodeAtIndex:(NSUInteger)idx extend:(BOOL)extend toggle:(BOOL)toggle
{
    if (![collection selectIndex:idx extend:extend toggle:toggle]) return;
    [self syncSelection];
    if (getenv("LUMEN_FILES_TEST") && [[collection selectedKeys] count] > 1) {
        NSLog(@"FilesSelect: count=%lu", (unsigned long)[[collection selectedKeys] count]);
    }
}

- (void)selectAll:(id)sender
{
    (void)sender;
    if (![items count]) return;
    [collection setIndexes:[NSIndexSet indexSetWithIndexesInRange:NSMakeRange(0,[items count])]];
    [self syncSelection];
    if (getenv("LUMEN_FILES_TEST")) {
        NSLog(@"FilesSelect: all count=%lu", (unsigned long)[[collection selectedKeys] count]);
    }
}

- (void)ensureColumnVisible
{
    FilesTab *tab = [self activeTab];
    if (!tab || tab->viewMode != ViewColumns) return;
    NSArray *colPaths = [self columnPaths];
    CGFloat colW = [self columnWidth];
    CGFloat totalW = [colPaths count] * colW;
    CGFloat bw = [self bodyWidth];
    if (totalW <= bw) {
        tab->columnScrollX = 0;
    } else {
        tab->columnScrollX = MAX(0, totalW - bw);
    }
    [self updateScrollers];
}

// Every folder opens the same way, wherever it is kept. The window goes
// there at once and the folder says how its reading stands. See FilesWaiting.inc.
- (void)navigate:(NSString *)path record:(BOOL)record
{
    if (record) pendingStep = 0;
    path = [[path retain] autorelease];
    if (failedPath) [self showStatus:nil];
    [failedPath release]; failedPath = nil;
    [[FilesThumbnailManager shared] cancelOwner:self];
    [self enterDirectory:path record:record];
}

- (NSDictionary *)visit
{
    FilesTab *t = [self activeTab];
    return [NSDictionary dictionaryWithObjectsAndKeys:
        [[collection copy] autorelease], @"selection", t->searchQuery, @"query",
        [NSNumber numberWithInteger:t->viewMode], @"view",
        [NSNumber numberWithBool:t->searchRecursive], @"recursive",
        [NSNumber numberWithDouble:t->scrollOffset], @"scroll",
        [NSNumber numberWithInteger:t->sortKey], @"sort",
        [NSNumber numberWithBool:t->sortAscending], @"ascending",
        [[t->columnOffsets copy] autorelease], @"columns", t->beforeSearch, @"before", nil];
}

- (void)rememberVisit
{
    FilesTab *t = [self activeTab];
    [t->visits setObject:[self visit] forKey:[NSNumber numberWithInteger:t->historyIndex]];
}

- (void)restoreVisit:(NSDictionary *)visit
{
    FilesTab *t = [self activeTab];
    [visit retain];
    [collection release];
    collection = visit ? [[visit objectForKey:@"selection"] copy] : [LMSelection new];
    [t->beforeSearch release]; t->beforeSearch = [[visit objectForKey:@"before"] retain];
    t->scrollOffset = [[visit objectForKey:@"scroll"] doubleValue];
    t->searchRecursive = [[visit objectForKey:@"recursive"] boolValue];
    if (visit) {
        t->viewMode = [[visit objectForKey:@"view"] integerValue];
        t->sortKey = [[visit objectForKey:@"sort"] integerValue];
        t->sortAscending = [[visit objectForKey:@"ascending"] boolValue];
        [t->columnOffsets setDictionary:[visit objectForKey:@"columns"]];
    }
    suppressSearchNotify = YES;
    [searchField setStringValue:[visit objectForKey:@"query"] ?: @""];
    suppressSearchNotify = NO;
    [visit release];
    [pendingRecentSelection release]; pendingRecentSelection = nil;
    if ([self inRecents]) {
        t->viewMode = ViewList;
        if (!recentRecords) {
            // A provisional empty list must not discard the saved selection.
            pendingRecentSelection = collection;
            pendingRecentScroll = t->scrollOffset;
            collection = [LMSelection new];
        }
        [self loadRecentsKeepingOrder:NO];
    } else {
        // Do not redisplay a cached list after history was cleared elsewhere.
        [recentRecords release]; recentRecords = nil;
        [recentGroups release]; recentGroups = nil;
        [recentTimes release]; recentTimes = nil;
    }
    [self refresh];
    [self ensureColumnVisible];
}

- (void)enterDirectory:(NSString *)path record:(BOOL)record
{
    if (![path length]) return;
    [self endPathEditAndFocusSelf:NO];
    [self endRenameAndFocusSelf:NO];
    NSString *real = [[resolveBrowsePath(path) copy] autorelease];
    if (![real isEqual:FilesRecents] && !isInsideRoot(real)) return;
    NSString *arcFile = nil, *arcInner = nil;
    BOOL enteringArchive = LMArchiveParseVirtualPath(real, &arcFile, &arcInner);
    if (enteringArchive) {
        NSString *arcErr = nil;
        BOOL reading = NO;
        LMArchiveIndex *idx = LMFSArchive(arcFile, &arcErr, &reading);
        if (reading) {
            // Its disk is late. Go in, and the folder says how the reading stands.
        } else if (!idx) {
            [self showStatus:arcErr ?: [NSString stringWithFormat:@"Cannot open %@.", [arcFile lastPathComponent]]];
            if (getenv("LUMEN_FILES_TEST")) {
                NSLog(@"FilesArchive: error %@ (%@)", [arcFile lastPathComponent], arcErr ?: @"invalid");
            }
            return;
        } else {
            FSNode *vnode = [LMFSNode nodeWithPath:real];
            if (![vnode isPending] && (![vnode isValid] || ![vnode isDirectory])) {
                [self showStatus:[NSString stringWithFormat:@"Folder not found in %@", [arcFile lastPathComponent]]];
                return;
            }
        }
    } else if (![real isEqual:FilesRecents]) {
        // A folder known to be missing or closed to this person is refused
        // here. One whose disk has not answered is entered.
        FSNode *node = [LMFSNode nodeWithPath:real];
        if (![node isPending] && (![node isValid] || ![node isDirectory] || ![node isReadable] || ![node isExecutable])) {
            [failedPath release]; failedPath = [real copy];
            [self showStatus:[NSString stringWithFormat:@"Cannot open %@. Retry in Go.", [real lastPathComponent]]];
            if (getenv("LUMEN_FILES_TEST"))
                NSLog(@"FilesPath: refused %@ valid=%d folder=%d read=%d enter=%d", real, [node isValid], [node isDirectory],
                      [node isReadable], [node isExecutable]);
            return;
        }
    }
    folderSince = LMMotionNow();
    [pendingReveal release]; pendingReveal = nil;
    FilesTab *tab = [self activeTab];
    NSString *prevPath = tab ? [[tab->currentPath copy] autorelease] : nil;
    NSString *previousArchive = nil;
    LMArchiveParseVirtualPath(prevPath, &previousArchive, NULL);
    FilesViewMode prevMode = tab ? tab->viewMode : ViewList;
    [self rememberVisit];
    if (tab) {
        if (record && ![real isEqual:tab->currentPath]) {
            NSUInteger removeAt = tab->historyIndex + 1;
            if (removeAt < [tab->history count]) {
                for (NSNumber *key in [tab->visits allKeys])
                    if ([key unsignedIntegerValue] >= removeAt) [tab->visits removeObjectForKey:key];
                [tab->history removeObjectsInRange:NSMakeRange(removeAt, [tab->history count] - removeAt)];
            }
            [tab->history addObject:real];
            tab->historyIndex = (NSInteger)[tab->history count] - 1;
        }
        [tab->currentPath release];
        tab->currentPath = [real copy];
        if (!record) tab->historyIndex += pendingStep;
        if (record) {
            [self applyFolderViewForPath:real toTab:tab previousPath:prevPath previousMode:prevMode];
        }
    }
    if ([[self window] firstResponder] != self && ![[[self window] firstResponder] isKindOfClass:[NSTextView class]]) {
        [[self window] makeFirstResponder:self];
    }
    NSDictionary *savedVisit = record ? nil : [tab->visits objectForKey:[NSNumber numberWithInteger:tab->historyIndex]];
    [self restoreVisit:savedVisit];
    if (!record && tab) {
        FilesViewMode customMode;
        FilesSortKey customSort;
        BOOL customAsc;
        if (lumenLookupFolderView(real, &customMode, &customSort, &customAsc)) {
            if (tab->viewMode != customMode || tab->sortKey != customSort || tab->sortAscending != customAsc) {
                tab->viewMode = customMode;
                tab->sortKey = customSort;
                tab->sortAscending = customAsc;
                [self refresh];
                [self ensureColumnVisible];
            }
        }
    }
    if (enteringArchive && record && ![arcInner length] && ![arcFile isEqual:previousArchive])
        LMRecentRecord(arcFile, @"Files");
    if (enteringArchive && getenv("LUMEN_FILES_TEST")) {
        NSLog(@"FilesArchive: browse %@ (%@)", [arcFile lastPathComponent], [arcInner length] ? arcInner : @"/");
    }
    if (historyActive && ![prevPath isEqual:real]) {
        [self historyFolderDidChange];
    }
    [self persistState];
}

- (void)step:(NSInteger)delta
{
    if (![self lumenNavigationTitle:delta at:NSZeroPoint]) return;
    FilesTab *tab = [self activeTab];
    NSInteger next = tab->historyIndex + delta;
    pendingStep = delta;
    [self navigate:[tab->history objectAtIndex:(NSUInteger)next] record:NO];
}

// --- Tabs ---

- (void)selectTabAtIndex:(NSUInteger)index
{
    if (index >= [tabs count] || index == activeTabIndex) return;
    [self rememberVisit];
    activeTabIndex = index;
    folderSince = LMMotionNow();
    FilesTab *tab = [self activeTab];
    FSNode *node = [tab->currentPath isEqual:FilesRecents] ? nil : [LMFSNode nodeWithPath:tab->currentPath];
    if (![tab->currentPath isEqual:FilesRecents] && ![node isPending] && !volumeName(tab->currentPath) &&
        !driveRoot(tab->currentPath) && (!node || ![node isValid] || ![node isDirectory])) {
        [tab->currentPath release];
        tab->currentPath = [documentsRoot() copy];
    }
    if ([[self window] firstResponder] != self && ![[[self window] firstResponder] isKindOfClass:[NSTextView class]]) {
        [[self window] makeFirstResponder:self];
    }
    [self restoreVisit:[tab->visits objectForKey:[NSNumber numberWithInteger:tab->historyIndex]]];
    [self persistState];
    if (getenv("LUMEN_FILES_TEST")) {
        NSLog(@"FilesTab: switched to tab %lu/%lu (%@)",
              (unsigned long)(activeTabIndex + 1), (unsigned long)[tabs count],
              displayPathName(tab->currentPath));
    }
    [self layoutControls];
    [self setNeedsDisplay:YES];
}

- (void)openNewTabAtPath:(NSString *)path
{
    NSString *real = resolveBrowsePath(path);
    if (![real isEqual:FilesRecents]) {
        if (!isInsideRoot(real)) real = documentsRoot();
        FSNode *node = [LMFSNode nodeWithPath:real];
        if (![node isPending] && (!node || ![node isValid] || ![node isDirectory])) real = documentsRoot();
        else if (LMArchiveIsVirtualPath(real)) {
            NSString *archive = nil;
            if (LMArchiveParseVirtualPath(real, &archive, NULL)) LMRecentRecord(archive, @"Files");
        }
    }

    FilesTab *current = [self activeTab];
    FilesTab *created = [[[FilesTab alloc] initWithPath:real] autorelease];
    [self applyFolderViewForPath:real
                           toTab:created
                    previousPath:(current ? current->currentPath : nil)
                    previousMode:(current ? current->viewMode : ViewList)];
    NSUInteger insertIdx = MIN([tabs count], activeTabIndex + 1);
    [self rememberVisit];
    folderSince = LMMotionNow();
    [tabs insertObject:created atIndex:insertIdx];
    activeTabIndex = insertIdx;
    [self restoreVisit:nil];
    [self persistState];
    if (getenv("LUMEN_FILES_TEST")) {
        NSLog(@"FilesTab: opened tab %lu/%lu (%@)",
              (unsigned long)(activeTabIndex + 1), (unsigned long)[tabs count], [real lastPathComponent]);
    }
    [self layoutControls];
    [self setNeedsDisplay:YES];
}

- (void)moveTabFromIndex:(NSUInteger)fromIdx toIndex:(NSUInteger)toIdx
{
    if (fromIdx >= [tabs count] || toIdx >= [tabs count] || fromIdx == toIdx) return;
    FilesTab *activeObj = [self activeTab];
    FilesTab *moved = [[tabs objectAtIndex:fromIdx] retain];
    [tabs removeObjectAtIndex:fromIdx];
    [tabs insertObject:moved atIndex:toIdx];
    [moved release];
    NSUInteger nextActive = [tabs indexOfObjectIdenticalTo:activeObj];
    if (nextActive != NSNotFound) activeTabIndex = nextActive;
    [self persistState];
    [self layoutControls];
    [self setNeedsDisplay:YES];
}

- (void)detachTabAtIndex:(NSUInteger)idx
{
    if ([tabs count] <= 1 || idx >= [tabs count]) return;
    FilesTab *targetTab = [tabs objectAtIndex:idx];
    NSString *folder = [[targetTab->currentPath copy] autorelease];
    FilesViewMode detachedMode = targetTab->viewMode;
    FilesSortKey detachedSort = targetTab->sortKey;
    BOOL detachedAsc = targetTab->sortAscending;
    FilesDemo *other = [FilesDemo createDocumentWindowWithSize:NSMakeSize(780, 645) template:self];
    if (!other) return;
    [self closeTabAtIndex:idx];
    [[other window] makeKeyAndOrderFront:self];
    [other navigate:folder record:YES];
    FilesTab *otherTab = [other activeTab];
    if (otherTab && (otherTab->viewMode != detachedMode || otherTab->sortKey != detachedSort || otherTab->sortAscending != detachedAsc)) {
        otherTab->viewMode = detachedMode;
        otherTab->sortKey = detachedSort;
        otherTab->sortAscending = detachedAsc;
        [other refresh];
    }
}

- (void)moveTabLeft:(id)sender
{
    (void)sender;
    if (activeTabIndex > 0 && [tabs count] > 1) {
        [self moveTabFromIndex:activeTabIndex toIndex:activeTabIndex - 1];
    }
}

- (void)moveTabRight:(id)sender
{
    (void)sender;
    if (activeTabIndex + 1 < [tabs count]) {
        [self moveTabFromIndex:activeTabIndex toIndex:activeTabIndex + 1];
    }
}

- (void)detachActiveTab:(id)sender
{
    (void)sender;
    if ([tabs count] > 1) [self detachTabAtIndex:activeTabIndex];
}

- (void)closeTabAtIndex:(NSUInteger)index
{
    if ([tabs count] <= 1 || index >= [tabs count]) return;
    BOOL closingActive = (index == activeTabIndex);
    if (closingActive) {
        [self rememberVisit];
        folderSince = LMMotionNow();
    }
    [tabs removeObjectAtIndex:index];
    if (activeTabIndex >= [tabs count]) activeTabIndex = [tabs count] - 1;
    else if (index < activeTabIndex) activeTabIndex--;
    FilesTab *tab = [self activeTab];
    if (closingActive) {
        [self restoreVisit:[tab->visits objectForKey:[NSNumber numberWithInteger:tab->historyIndex]]];
    }
    [self persistState];
    if (getenv("LUMEN_FILES_TEST")) {
        NSLog(@"FilesTab: closed tab, remaining %lu (%@)",
              (unsigned long)[tabs count], displayPathName(tab->currentPath));
    }
    [self layoutControls];
    [self setNeedsDisplay:YES];
}

- (void)newTab:(id)sender
{
    if (sender != newTabButton && sender != tabStrip->plusButton) [newTabButton acknowledgePress];
    NSString *target = (selection && [selection isDirectory])
        ? [selection path]
        : ((selection && [selection isArchive]) ? LMArchiveVirtualRootPath([selection path]) : [self currentPath]);
    [self openNewTabAtPath:target];
}

- (void)closeTab:(id)sender
{
    if ([LMPrintSheet cancelActiveIn:[self window]]) return;
    if ([tabs count] > 1) {
        [self closeTabAtIndex:activeTabIndex];
    } else {
        [[self window] performClose:sender];
    }
}

- (void)nextTab:(id)sender
{
    (void)sender;
    if ([tabs count] > 1) [self selectTabAtIndex:(activeTabIndex + 1) % [tabs count]];
}

- (void)previousTab:(id)sender
{
    (void)sender;
    if ([tabs count] > 1) [self selectTabAtIndex:(activeTabIndex + [tabs count] - 1) % [tabs count]];
}

- (void)toggleTabBar:(id)sender
{
    (void)sender;
    showTabBar = !showTabBar;
    [self persistState];
    [self layoutControls];
    [self setNeedsDisplay:YES];
}

#import "FilesFavorites.inc"

// --- Quick Look & Open ---

- (void)showQuickLookForNode:(FSNode *)target
{
    if (!target || ![target isValid]) return;
    if ([target isLink] || !isInsideRoot([target path])) return;

    NSArray *children = [target isDirectory]
        ? [self sortedSubnodesOfPath:[target path]]
        : ([target isArchive] ? [self sortedSubnodesOfPath:LMArchiveVirtualRootPath([target path])] : nil);
    NSInteger qlPages = 0;
    NSImage *img = [self quickLookImageForNode:target pdfPages:&qlPages];

    if (previewWindow && [previewWindow isVisible]) {
        previewWindow->pdfPageCount = qlPages;
        [previewWindow displayNode:target image:img folderChildren:children];
        [previewWindow makeKeyAndOrderFront:self];
    } else {
        [previewWindow close];
        [previewWindow release];
        previewWindow = [[LumenQuickLookWindow alloc] initWithOwner:self];
        previewWindow->pdfPageCount = qlPages;
        [previewWindow displayNode:target image:img folderChildren:children];
        [previewWindow center];
        [previewWindow makeKeyAndOrderFront:self];
    }
    [self layoutControls];
    if (getenv("LUMEN_FILES_TEST")) {
        NSLog(@"FilesQuickLook: open %@", [target name]);
    }
}

- (void)quickLookClose
{
    if (previewWindow && [previewWindow isVisible]) {
        [previewWindow close];
        [[self window] makeKeyAndOrderFront:self];
        [[self window] makeFirstResponder:self];
        [self layoutControls];
        if (getenv("LUMEN_FILES_TEST")) NSLog(@"FilesQuickLook: close");
    }
}

- (void)moveSelectionBy:(NSInteger)delta extend:(BOOL)extend
{
    if (![items count]) return;
    NSUInteger current = selection ? [items indexOfObject:selection] : NSNotFound;
    NSInteger next = current == NSNotFound ? 0 : (NSInteger)current + delta;
    if (next < 0 || next >= (NSInteger)[items count]) return;
    if (extend) {
        [self selectNodeAtIndex:(NSUInteger)next extend:YES toggle:NO];
    } else {
        [self select:[items objectAtIndex:(NSUInteger)next]];
    }
    [self scrollSelectionIntoView:(NSUInteger)next];
    [self ensureColumnVisible];
}

- (void)moveSelectionBy:(NSInteger)delta
{
    [self moveSelectionBy:delta extend:NO];
}

- (void)moveSelectionByRow:(NSInteger)direction extend:(BOOL)extend
{
    FilesTab *tab = [self activeTab];
    NSInteger stride = tab && tab->viewMode == ViewGrid ? [self columns] : 1;
    [self moveSelectionBy:direction * stride extend:extend];
}

- (void)moveSelectionByRow:(NSInteger)direction
{
    [self moveSelectionByRow:direction extend:NO];
}

- (void)quickLookActivateCurrent
{
    if (!selection) { [self quickLookClose]; return; }
    if ([selection isDirectory]) {
        NSString *p = [[[selection path] copy] autorelease];
        [self quickLookClose];
        [self navigate:p record:YES];
        return;
    }
    if ([selection isArchive]) {
        NSString *vroot = LMArchiveVirtualRootPath([selection path]);
        [self quickLookClose];
        if (vroot) [self navigate:vroot record:YES];
        return;
    }
    if ([selection isVirtualArchiveEntry]) {
        [self quickLookClose];
        return;
    }
    if (getenv("LUMEN_PERSONAL")) {
        [self openNode:selection sender:self];
    } else {
        [self quickLookClose];
    }
}

- (void)toggleQuickLook:(id)sender
{
    if (sender != inspectorQuickLookButton) [inspectorQuickLookButton acknowledgePress];
    if (previewWindow && [previewWindow isVisible]) {
        [self quickLookClose];
        return;
    }
    if ([self inRecents] && !selection) return;
    FSNode *target = selection ?: [LMFSNode nodeWithPath:[self currentPath]];
    [self showQuickLookForNode:target];
}

- (void)openAudioNodes:(NSArray *)nodes withDesktopID:(NSString *)desktopID
{
    NSArray *types = filesAudioBatchTypes(nodes);
    if (![types count]) {
        [self showStatus:@"Choose available audio files to open together."];
        return;
    }
    NSString *defaultID = nil;
    NSArray *handlers = filesCommonBatchHandlers(types, &defaultID);
    if (!desktopID) desktopID = defaultID;
    if (!desktopID || ![[handlers valueForKey:@"id"] containsObject:desktopID]) {
        [self showStatus:([handlers count] ? @"Use Open With to choose one app for the selected audio files."
                                           : @"No app can open the selected audio files together.")];
        return;
    }
    NSArray *paths = [nodes valueForKey:@"path"];
    if (!filesLaunchPathsWithDesktopID(paths, desktopID)) {
        [self showStatus:@"Could not open the selected audio files."];
        return;
    }
    // Only the first track starts now. Queuing an album should not evict
    // unrelated recent documents or write the history once per song.
    LMRecentRecord([paths firstObject], @"Files");
}

- (void)openSelected:(id)sender
{
    if (sender && [[collection selectedKeys] count] > 1) {
        NSArray *nodes = [self selectedNodes];
        if (filesAreBatchAudioNodes(nodes) && !isTrashDirectory([self currentPath])) {
            [self openAudioNodes:nodes withDesktopID:nil];
        }
        return;
    }
    [self openNode:selection sender:sender];
}

- (void)openNode:(FSNode *)node sender:(id)sender
{
    if (!node) return;
    NSString *path = [[[node path] copy] autorelease];
    if ([node isDirectory]) {
        if (sender == nil) {
            [self toggleQuickLook:self];
        } else {
            [self navigate:path record:YES];
        }
        return;
    }
    if ([node isArchive]) {
        if (sender == nil) {
            [self toggleQuickLook:self];
        } else {
            [self navigate:LMArchiveVirtualRootPath(path) record:YES];
        }
        return;
    }
    if ([node isHistoryEntry] && ![node isDirectory]) {
        if (sender == nil && previewWindow && [previewWindow isVisible]) {
            [self quickLookClose];
        } else {
            [self showQuickLookForNode:node];
        }
        return;
    }
    if ([node isVirtualArchiveEntry]) {
        if (sender == nil && previewWindow && [previewWindow isVisible]) {
            [self quickLookClose];
        } else {
            [self showQuickLookForNode:node];
        }
        return;
    }
    if ([node isLink] || !isStrictlyInsideRoot(path)) return;
    if (sender != nil && [self opensDiskImage:node]) { [self openDiskImageAtPath:path]; return; }
    NSString *ext = [[path pathExtension] lowercaseString];
    if (sender != nil && [ext isEqual:@"lumenfolio"]) {
        NSDictionary *request = [NSDictionary dictionaryWithObjectsAndKeys:
            @"folio_preview", @"op", path, @"path", nil];
        [[LMSend widget:request target:self then:@selector(widgetPreviewed:)] setContext:path];
        return;
    }
    if (sender != nil && [ext isEqual:@"lumenwidget"]) {
        [[LMSend widget:LMWidgetPreviewRequest(path) target:self then:@selector(widgetPreviewed:)] setContext:path];
        return;
    }
    if (installedSession() && sender != nil && [ext isEqual:@"url"] && driveRoot(path)) {
        NSURL *url=driveDocumentURL(path);
        if (url) [NSTask launchedTaskWithLaunchPath:@"/usr/bin/gio"
               arguments:[NSArray arrayWithObjects:@"open", @"--", [url absoluteString], nil]];
        else NSRunAlertPanel(@"Cannot open this shortcut", @"Only links to Google Docs and Drive can open here.", @"OK", nil, nil);
        return;
    }
    if (!installedSession() && getenv("LUMEN_PERSONAL") && sender != nil &&
        ([ext isEqual:@"txt"] || isMarkdownExtension(ext))) {
        NSString *launcher = @"/work/editor/start";
        if ([[LMFSNode nodeWithPath:launcher] isExecutable]) {
            NSArray *args = [NSArray arrayWithObjects:@"-GSBackend", @"libgnustep-wayland", path, nil];
            [NSTask launchedTaskWithLaunchPath:launcher arguments:args];
            LMRecentRecord(path, @"Files");
            return;
        }
    }
    if (installedSession() && sender != nil) {
        // The file's app opens it. When no app here opens its kind, the
        // shared sheet says so and leads to apps that do.
        // Telling its kind reads the start of the file, which a slow disk
        // hands over late. The row says it is being opened meanwhile.
        [self beginOpening:path];
        return;
    }
    if (sender == nil && previewWindow && [previewWindow isVisible]) {
        [self quickLookClose];
        return;
    }
    [self showQuickLookForNode:node];
}

- (void)openDefaultAppsSettings:(id)sender
{
    (void)sender;
    NSString *cmd = @"/usr/bin/lumen-settings";
    if ([[LMFSNode nodeWithPath:cmd] isExecutable]) {
        [NSTask launchedTaskWithLaunchPath:cmd arguments:[NSArray arrayWithObject:@"defaults"]];
        return;
    }
    NSString *helper = @"/usr/lib/lumenstep/show-apps";
    if ([[LMFSNode nodeWithPath:helper] isExecutable]) {
        [NSTask launchedTaskWithLaunchPath:helper arguments:[NSArray arrayWithObjects:@"--settings", @"defaults", nil]];
    }
}

- (void)openWithMenuAction:(NSMenuItem *)sender
{
    NSDictionary *rep = [sender representedObject];
    NSString *appID = [rep objectForKey:@"id"];
    NSArray *paths = [rep objectForKey:@"paths"];
    if (paths) {
        NSArray *nodes = [self selectedNodes];
        if (![paths isEqual:[nodes valueForKey:@"path"]]) {
            [self showStatus:@"The selection changed. Open the menu again."];
            return;
        }
        [self openAudioNodes:nodes withDesktopID:appID];
        return;
    }
    NSString *path = [rep objectForKey:@"path"];
    if (![path length] || ![appID length] || !isStrictlyInsideRoot(path)) return;
    BOOL ok = filesLaunchPathsWithDesktopID([NSArray arrayWithObject:path], appID);
    if (ok) LMRecentRecord(path, @"Files");
    if (getenv("LUMEN_FILES_TEST")) {
        NSLog(@"FilesOpenWith: mode=once app=%@ path=%@ ok=%d", appID, path, ok ? 1 : 0);
    }
}

- (void)setDefaultAppMenuAction:(NSMenuItem *)sender
{
    NSDictionary *rep = [sender representedObject];
    NSString *ctype = [rep objectForKey:@"type"];
    NSString *appID = [rep objectForKey:@"id"];
    if (![ctype length] || ![appID length]) return;
    BOOL ok = filesSetDefaultDesktopIDForType(appID, ctype);
    if (getenv("LUMEN_FILES_TEST")) {
        NSLog(@"FilesOpenWith: mode=default app=%@ type=%@ ok=%d", appID, ctype, ok ? 1 : 0);
    }
    [self layoutControls];
    [self setNeedsDisplay:YES];
}

- (NSMenu *)openWithSubmenuForNodes:(NSArray *)nodes
{
    BOOL batch = [nodes count] > 1;
    FSNode *node = [nodes firstObject];
    NSString *ctype = batch ? nil : filesContentTypeForNode(node);
    if (!batch && ![ctype length]) return nil;
    NSString *defaultID = nil;
    NSArray *handlers = batch ? filesCommonBatchHandlers(filesAudioBatchTypes(nodes), &defaultID)
                              : filesHandlersForContentType(ctype, &defaultID, NULL);
    if (getenv("LUMEN_FILES_TEST")) {
        NSLog(@"FilesOpenWith: apps=%@ default=%@", [[handlers valueForKey:@"id"] componentsJoinedByString:@","],
              defaultID ?: @"");
    }
    BOOL hasSettings = !batch &&
        ([[LMFSNode nodeWithPath:@"/usr/bin/lumen-settings"] isExecutable] ||
         [[LMFSNode nodeWithPath:@"/usr/lib/lumenstep/show-apps"] isExecutable]);
    if (![handlers count] && !hasSettings) return nil;

    NSMenu *sub = [[[NSMenu alloc] initWithTitle:@"Open With"] autorelease];
    [sub setAutoenablesItems:NO];
    id target = batch ? (id)[nodes valueForKey:@"path"] : (id)[node path];
    for (NSDictionary *entry in handlers) {
        NSString *appID = [entry objectForKey:@"id"];
        NSString *name = [entry objectForKey:@"name"];
        NSString *label = [appID isEqual:defaultID] ? [NSString stringWithFormat:@"%@ (Default)", name] : name;
        NSMenuItem *item = [sub addItemWithTitle:label action:@selector(openWithMenuAction:) keyEquivalent:@""];
        [item setTarget:self];
        [item setEnabled:YES];
        [item setRepresentedObject:[NSDictionary dictionaryWithObjectsAndKeys:
            target, batch ? @"paths" : @"path",
            appID, @"id",
            nil]];
    }
    if (!batch && [handlers count] > 0) {
        [sub addItem:[NSMenuItem separatorItem]];
        NSMenu *alwaysMenu = [[[NSMenu alloc] initWithTitle:@"Always Open With"] autorelease];
        [alwaysMenu setAutoenablesItems:NO];
        for (NSDictionary *entry in handlers) {
            NSMenuItem *aitem = [alwaysMenu addItemWithTitle:[entry objectForKey:@"name"]
                                                      action:@selector(setDefaultAppMenuAction:)
                                               keyEquivalent:@""];
            [aitem setTarget:self];
            [aitem setEnabled:YES];
            [aitem setState:[[entry objectForKey:@"default"] boolValue] ? NSOnState : NSOffState];
            [aitem setRepresentedObject:[NSDictionary dictionaryWithObjectsAndKeys:
                [entry objectForKey:@"id"], @"id",
                ctype, @"type",
                nil]];
        }
        NSMenuItem *alwaysRoot = [sub addItemWithTitle:@"Always Open With" action:NULL keyEquivalent:@""];
        [alwaysRoot setSubmenu:alwaysMenu];
    }
    if (hasSettings) {
        if ([sub numberOfItems] > 0) [sub addItem:[NSMenuItem separatorItem]];
        NSMenuItem *prefsItem = [sub addItemWithTitle:@"Default Apps Settings…"
                                               action:@selector(openDefaultAppsSettings:)
                                        keyEquivalent:@""];
        [prefsItem setTarget:self];
        [prefsItem setEnabled:YES];
    }
    return [sub numberOfItems] > 0 ? sub : nil;
}

- (void)showInspectorOpenWithMenu:(id)sender
{
    (void)sender;
    if (!selection || [selection isDirectory]) return;
    NSString *ctype = filesContentTypeForNode(selection);
    if (![ctype length]) return;
    NSArray *handlers = filesHandlersForContentType(ctype, NULL, NULL);
    BOOL hasSettings = [[LMFSNode nodeWithPath:@"/usr/bin/lumen-settings"] isExecutable] ||
                       [[LMFSNode nodeWithPath:@"/usr/lib/lumenstep/show-apps"] isExecutable];
    if (![handlers count] && !hasSettings) return;

    NSMenu *menu = [[[NSMenu alloc] initWithTitle:@"Default Application"] autorelease];
    [menu setAutoenablesItems:NO];
    NSString *desc = filesContentTypeDescription(ctype);
    NSMenuItem *header = [menu addItemWithTitle:[NSString stringWithFormat:@"Always Open %@ With", desc]
                                         action:NULL
                                  keyEquivalent:@""];
    [header setEnabled:NO];
    for (NSDictionary *entry in handlers) {
        NSMenuItem *item = [menu addItemWithTitle:[entry objectForKey:@"name"]
                                           action:@selector(setDefaultAppMenuAction:)
                                    keyEquivalent:@""];
        [item setTarget:self];
        [item setEnabled:YES];
        [item setState:[[entry objectForKey:@"default"] boolValue] ? NSOnState : NSOffState];
        [item setRepresentedObject:[NSDictionary dictionaryWithObjectsAndKeys:
            [entry objectForKey:@"id"], @"id",
            ctype, @"type",
            nil]];
    }
    if (hasSettings) {
        [menu addItem:[NSMenuItem separatorItem]];
        NSMenuItem *prefsItem = [menu addItemWithTitle:@"Default Apps Settings…"
                                               action:@selector(openDefaultAppsSettings:)
                                        keyEquivalent:@""];
        [prefsItem setTarget:self];
        [prefsItem setEnabled:YES];
    }
    [inspectorOpenWithButton showMenu:menu];
}

// --- Column View Geometry ---

- (CGFloat)columnWidth
{
    CGFloat bw = [self bodyWidth];
    if (bw < 460) return MAX(170, floor(bw / 2.0));
    return 216;
}

static void lmAppendBrowseSegmentsFromRoot(NSMutableArray *chain, NSString *root, NSString *cur)
{
    NSString *arcFile = nil, *arcInner = nil;
    BOOL inArc = LMArchiveParseVirtualPath(cur, &arcFile, &arcInner);
    NSString *diskStop = inArc
        ? LMFSReal([arcFile stringByDeletingLastPathComponent])
        : cur;
    if (![diskStop isEqual:root] && (installedSession() || [diskStop hasPrefix:[root stringByAppendingString:@"/"]])) {
        NSString *rel = [diskStop substringFromIndex:[root isEqual:@"/"] ? 1 : [root length] + 1];
        NSString *accum = root;
        for (NSString *part in [rel pathComponents]) {
            if (![part length] || [part isEqual:@"/"]) continue;
            accum = [accum stringByAppendingPathComponent:part];
            [chain addObject:accum];
        }
    }
    if (inArc) {
        [chain addObject:LMArchiveVirtualRootPath(arcFile)];
        if ([arcInner length]) {
            NSString *innerAccum = @"";
            for (NSString *part in [arcInner pathComponents]) {
                if (![part length] || [part isEqual:@"/"]) continue;
                innerAccum = [innerAccum length] ? [innerAccum stringByAppendingPathComponent:part] : part;
                [chain addObject:LMArchiveVirtualPath(arcFile, innerAccum)];
            }
        }
    }
}

- (NSArray *)columnPaths
{
    NSMutableArray *chain = [NSMutableArray array];
    NSString *cur = resolveBrowsePath([self currentPath]);
    NSString *root = remoteRoot(cur) ?: continuityMountRoot(cur) ?: navigationRoot();
    FilesTab *tab = [self activeTab];
    if (tab && [tab->searchQuery length] > 0) {
        [chain addObject:cur];
        if (selection && [selection isDirectory] && ![[selection path] isEqual:cur]) {
            [chain addObject:resolveBrowsePath([selection path])];
        } else if (selection && [selection isArchive] &&
                   LMFSArchive([selection path], NULL, NULL) != nil) {
            [chain addObject:LMArchiveVirtualRootPath([selection path])];
        }
        return chain;
    }

    [chain addObject:root];
    lmAppendBrowseSegmentsFromRoot(chain, root, cur);
    if (selection && [selection isDirectory]) {
        NSString *selReal = resolveBrowsePath([selection path]);
        if (![chain containsObject:selReal] && isInsideRoot(selReal)) {
            [chain addObject:selReal];
        }
    } else if (selection && [selection isArchive] &&
               LMFSArchive([selection path], NULL, NULL) != nil) {
        NSString *vroot = LMArchiveVirtualRootPath([selection path]);
        if (vroot && ![chain containsObject:vroot] && isInsideRoot(vroot)) {
            [chain addObject:vroot];
        }
    }
    return chain;
}

- (NSArray *)nodesForColumnPath:(NSString *)dirPath atIndex:(NSUInteger)colIdx
{
    FilesTab *tab = [self activeTab];
    if (tab && [tab->searchQuery length] > 0 && colIdx == 0) {
        return items;
    }
    if ([dirPath isEqual:resolveBrowsePath([self currentPath])]) {
        return items;
    }
    return [self sortedSubnodesOfPath:dirPath];
}

- (CGFloat)columnOffsetForPath:(NSString *)dirPath
{
    FilesTab *tab = [self activeTab];
    if (!tab) return 0;
    NSNumber *n = [tab->columnOffsets objectForKey:dirPath];
    return n ? [n doubleValue] : 0;
}

- (void)setColumnOffset:(CGFloat)val forPath:(NSString *)dirPath
{
    FilesTab *tab = [self activeTab];
    if (!tab || !dirPath) return;
    [tab->columnOffsets setObject:[NSNumber numberWithDouble:MAX(0, val)] forKey:dirPath];
}

// --- Breadcrumb Geometry ---

- (NSArray *)breadcrumbSegmentsForWidth:(CGFloat)width height:(CGFloat)height
{
    NSMutableArray *result = [NSMutableArray array];
    CGFloat y = height - Footer;
    BOOL rtl = LMViewIsRTL(self);
    NSRect footerBand = LMLogicalRect([self bounds],
        NSMakeRect([self navigationWidth], y, MAX(0, width - [self navigationWidth]), Footer), rtl);
    NSString *cur = resolveBrowsePath([self currentPath]);
    NSString *remote = remoteRoot(cur);
    NSString *phoneRoot = remote ? nil : continuityMountRoot(cur);
    NSString *root = [self inRecents] ? FilesRecents : (remote ?: phoneRoot ?: placeRoot(cur));
    NSMutableArray *allParts = [NSMutableArray array];
    NSString *rootLabel = remote ? displayPathName(remote) : (phoneRoot ? continuityMountName(phoneRoot) : [self inRecents] ? [root lastPathComponent] : placeTitle(root));
    [allParts addObject:[NSDictionary dictionaryWithObjectsAndKeys:
        rootLabel, @"name", root, @"path", nil]];
    NSMutableArray *segPaths = [NSMutableArray array];
    if (![self inRecents]) lmAppendBrowseSegmentsFromRoot(segPaths, root, cur);
    for (NSString *segPath in segPaths) {
        [allParts addObject:[NSDictionary dictionaryWithObjectsAndKeys:
            displayPathName(segPath), @"name", segPath, @"path", nil]];
    }

    CGFloat trailReserve = [FilesActivity shared]->registration ? 340 : 190;
    CGFloat maxX = NSMaxX(footerBand) - trailReserve;
    NSDictionary *fontAttrs = [NSDictionary dictionaryWithObject:LMFont(11, YES) forKey:NSFontAttributeName];

    // Measure total width; if overflow, elide middle segments while keeping root + tail.
    NSArray *displayParts = allParts;
    CGFloat startLead = NSMinX(footerBand) + 40;
    CGFloat total = startLead;
    for (NSUInteger i = 0; i < [allParts count]; i++) {
        NSString *name = [[allParts objectAtIndex:i] objectForKey:@"name"];
        total += [name sizeWithAttributes:fontAttrs].width + 12;
        if (i + 1 < [allParts count]) total += 21;
    }
    if (total > maxX && [allParts count] > 2) {
        NSMutableArray *elided = [NSMutableArray array];
        [elided addObject:[allParts objectAtIndex:0]];
        [elided addObject:[NSDictionary dictionaryWithObjectsAndKeys:@"…", @"name", @"", @"path",
            [NSNumber numberWithBool:YES], @"ellipsis", nil]];
        CGFloat used = startLead
            + [[[allParts objectAtIndex:0] objectForKey:@"name"] sizeWithAttributes:fontAttrs].width + 12 + 21
            + [@"…" sizeWithAttributes:fontAttrs].width + 12 + 21;
        NSMutableArray *tail = [NSMutableArray array];
        for (NSInteger i = (NSInteger)[allParts count] - 1; i >= 1; i--) {
            NSDictionary *entry = [allParts objectAtIndex:(NSUInteger)i];
            CGFloat pw = [[entry objectForKey:@"name"] sizeWithAttributes:fontAttrs].width + 12;
            CGFloat extra = ([tail count] > 0) ? 21 : 0;
            if (used + pw + extra > maxX && [tail count] > 0) break;
            used += pw + extra;
            [tail insertObject:entry atIndex:0];
        }
        [elided addObjectsFromArray:tail];
        displayParts = elided;
    }

    CGFloat x = startLead;
    for (NSUInteger i = 0; i < [displayParts count]; i++) {
        NSDictionary *entry = [displayParts objectAtIndex:i];
        NSString *part = [entry objectForKey:@"name"];
        CGFloat textW = [part sizeWithAttributes:fontAttrs].width + 5;
        NSRect logRect = LMLogicalRect(footerBand, NSMakeRect(x - 4, y + 4, textW + 8, Footer - 8), rtl);
        NSRect logText = LMLogicalRect(footerBand, NSMakeRect(x, y + 7, textW, 18), rtl);
        [result addObject:[NSDictionary dictionaryWithObjectsAndKeys:
            part, @"name",
            [entry objectForKey:@"path"], @"path",
            [NSValue valueWithRect:logRect], @"rect",
            [NSNumber numberWithDouble:NSMinX(logText)], @"textX",
            [NSNumber numberWithDouble:textW], @"textW",
            [NSNumber numberWithBool:[[entry objectForKey:@"ellipsis"] boolValue]], @"ellipsis",
            [NSNumber numberWithBool:(i + 1 == [displayParts count])], @"isLast",
            nil]];
        x += textW + 7;
        if (i + 1 < [displayParts count]) x += 21;
    }
    return result;
}

- (BOOL)isPathCut:(NSString *)path
{
    if (!clipboardIsCut || ![clipboardPaths count] || ![path length]) return NO;
    if (clipboardChangeCount != [[NSPasteboard generalPasteboard] changeCount]) return NO;
    return [clipboardPaths containsObject:LMFSReal(path)];
}

- (NSRect)tabRectAtIndex:(NSUInteger)idx width:(CGFloat)width
{
    (void)width;
    return [tabStrip tabRectAtIndex:idx inView:self];
}

// --- Drawing ---

- (void)drawDropOutline:(NSRect)rect radius:(CGFloat)radius
{
    if (NSIsEmptyRect(rect)) return;
    LMPalette p = LMPaletteCurrent();
    [[LMRawColor(p.accentFill) colorWithAlphaComponent:0.15] setFill];
    NSBezierPath *fillPath = (radius > 0)
        ? [NSBezierPath bezierPathWithRoundedRect:rect xRadius:radius yRadius:radius]
        : [NSBezierPath bezierPathWithRect:rect];
    [fillPath fill];
    NSBezierPath *strokePath = (radius > 0)
        ? [NSBezierPath bezierPathWithRoundedRect:NSInsetRect(rect, 1, 1) xRadius:radius yRadius:radius]
        : [NSBezierPath bezierPathWithRect:NSInsetRect(rect, 1, 1)];
    [LMRawColor(p.accentFocus) setStroke];
    [strokePath setLineWidth:1.8];
    [strokePath stroke];
}

- (void)drawActionBar:(CGFloat)width
{
    (void)width;
    LMPalette p = LMPaletteCurrent();
    NSRect band = [self actionBarBand];
    if (NSIsEmptyRect(band)) return;
    [LMRawColor(p.windowBg) setFill];
    NSRectFill(band);
    [LMRawColor(p.border) setFill];
    NSRectFill(NSMakeRect(NSMinX(band), NSMaxY(band) - LMStrokeRule, NSWidth(band), LMStrokeRule));
}

#import "FilesCollection.inc"

- (void)drawSortIndicatorAtX:(CGFloat)x y:(CGFloat)y ascending:(BOOL)asc
{
    LMPalette pal = LMPaletteCurrent();
    NSBezierPath *p = [NSBezierPath bezierPath];
    if (asc) {
        [p moveToPoint:NSMakePoint(x, y + 6)];
        [p lineToPoint:NSMakePoint(x + 3.5, y + 2)];
        [p lineToPoint:NSMakePoint(x + 7, y + 6)];
    } else {
        [p moveToPoint:NSMakePoint(x, y + 2)];
        [p lineToPoint:NSMakePoint(x + 3.5, y + 6)];
        [p lineToPoint:NSMakePoint(x + 7, y + 2)];
    }
    [p setLineWidth:1.5];
    [p setLineCapStyle:NSRoundLineCapStyle];
    [p setLineJoinStyle:NSRoundLineJoinStyle];
    [LMRawColor(pal.accentText) setStroke];
    [p stroke];
}

#import "FilesList.inc"

- (void)drawColumnView:(CGFloat)height
{
    LMPalette p = LMPaletteCurrent();
    BOOL rtl = LMViewIsRTL(self);
    BOOL keyWin = [[self window] isKeyWindow];
    BOOL canHover = keyWin && !LMWindowHasActiveSheet([self window]);
    FilesTab *tab = [self activeTab];
    CGFloat bw = [self bodyWidth], startX = [self contentStartX];
    CGFloat top = [self contentTop];
    CGFloat bodyH = [self columnBodyHeight];
    CGFloat colW = [self columnWidth];
    CGFloat scrollX = tab ? tab->columnScrollX : 0;
    NSArray *colPaths = [self columnPaths];
    NSString *curReal = resolveBrowsePath([self currentPath]);

    [NSGraphicsContext saveGraphicsState];
    NSRectClip(NSMakeRect(startX, top, bw, bodyH));

    NSMutableArray *thumbReqs = showIconPreviews ? [NSMutableArray array] : nil;

    for (NSUInteger c = 0; c < [colPaths count]; c++) {
        NSString *dirPath = [colPaths objectAtIndex:c];
        CGFloat colX = startX + c * colW - scrollX;
        if (colX + colW < startX || colX > startX + bw) continue;

        NSRect colRect = NSMakeRect(colX, top, colW, bodyH);
        [LMRawColor(p.canvas) setFill];
        NSRectFill(colRect);
        [LMRawColor(p.windowBg) setFill];
        NSRectFill(NSMakeRect(colX, top, colW, 28));
        [LMRawColor(p.border) setFill];
        NSRectFill(NSMakeRect(colX, top + 28, colW, LMStrokeRule));

        NSArray *colNodes = [self nodesForColumnPath:dirPath atIndex:c];
        CGFloat colBarW = [self columnScrollerWidthForNodes:colNodes];
        NSString *headerName = (tab && [tab->searchQuery length] > 0 && c == 0)
            ? [NSString stringWithFormat:@"Search: %@", tab->searchQuery]
            : placeTitle(dirPath);
        NSString *cntStr = [NSString stringWithFormat:@"%lu", (unsigned long)[colNodes count]];
        CGFloat cntW = ceil([cntStr sizeWithAttributes:[NSDictionary dictionaryWithObject:LMFont(10.5, NO) forKey:NSFontAttributeName]].width) + 6;
        LMDrawLabel(headerName, NSMakeRect(colX + 12, top + 6, colW - 26 - cntW, 17), LMFont(11, YES), LMRawColor(p.mutedStrong));
        LMDrawLabel(cntStr, NSMakeRect(colX + colW - 10 - cntW, top + 7, cntW, 16), LMFont(10.5, NO), LMRawColor(p.muted));

        if (dropTargetKind == DropTargetFolder && [dropTargetPath isEqual:dirPath] &&
            NSEqualRects(dropTargetRect, NSMakeRect(colX + 2, top + 30, colW - 4, bodyH - 32))) {
            [self drawDropOutline:dropTargetRect radius:6];
        }

        CGFloat rowYStart = top + 32;
        CGFloat colOff = [self columnOffsetForPath:dirPath];
        NSString *nextPath = (c + 1 < [colPaths count]) ? [colPaths objectAtIndex:c + 1] : nil;

        [NSGraphicsContext saveGraphicsState];
        NSRectClip(NSMakeRect(colX, top + 29, MAX(0, colW - 1 - colBarW), MAX(0, bodyH - 29)));

        if (![colNodes count]) {
            // Each column says how its own folder stands.
            LMWaitPhase phase = [self phaseOfFolder:dirPath since:folderSince failure:NULL waited:NULL];
            BOOL searching = phase == LMWaitReady && c == 0 && tab && [tab->searchQuery length];
            NSString *emptyTitle = phase == LMWaitQuiet ? @""
                : phase == LMWaitOpening || phase == LMWaitArriving ? @"Opening folder…"
                : phase == LMWaitSilent ? @"Not answering"
                : phase == LMWaitFailed ? @"Could not open"
                : (searching ? @"No matching items" : (LMArchiveIsVirtualPath(dirPath) ? @"Empty archive" : @"Empty folder"));
            LMDrawLabel(emptyTitle, NSMakeRect(colX + 14, rowYStart + 10, colW - 28, 18),
                        LMFont(12, YES), LMRawColor(p.mutedStrong));
            if (phase == LMWaitSilent || phase == LMWaitFailed)
                LMDrawLabel(phase == LMWaitSilent ? @"Files is still trying" : @"Retry from the Go menu",
                            NSMakeRect(colX + 14, rowYStart + 32, colW - 28, 18), LMFont(12, NO), LMRawColor(p.muted));
            if (searching) {
                LMDrawLabel(@"Esc clears the search", NSMakeRect(colX + 14, rowYStart + 32, colW - 28, 18),
                            LMFont(12, NO), LMRawColor(p.muted));
            }
        }
        for (NSUInteger i = 0; i < [colNodes count]; i++) {
            FSNode *node = [colNodes objectAtIndex:i];
            NSRect rowR = NSMakeRect(colX + 6, rowYStart + i * 34 - colOff, MAX(32, colW - 13 - colBarW), 31);
            if (NSMaxY(rowR) <= top + 29 || NSMinY(rowR) >= top + bodyH) {
                if (thumbReqs && NSMinY(rowR) >= top + bodyH && NSMinY(rowR) < top + bodyH + 8 * 34) {
                    FilesThumbRequest *tr = filesThumbRequestForNode(node, 1);
                    if (tr) [thumbReqs addObject:tr];
                }
                continue;
            }
            NSString *nodeReal = resolveBrowsePath([node path]);
            BOOL isExpandable = [node isDirectory] || [node isArchive];
            BOOL isSelected = [self isNodeSelected:node];
            BOOL isAncestor = (nextPath && ([nextPath isEqual:nodeReal] ||
                ([node isArchive] && [nextPath isEqual:LMArchiveVirtualRootPath(nodeReal)])));
            BOOL isCurrentHighlight = isSelected || ([curReal isEqual:nodeReal] && !selection);
            BOOL isCut = [self isPathCut:nodeReal];
            BOOL isHidden = [[node name] hasPrefix:@"."];
            BOOL isRenaming = (renamingPath && [renamingPath isEqual:nodeReal]);
            BOOL isHovered = canHover && hoveredItemKey && [hoveredItemKey isEqual:nodeReal];

            if (thumbReqs) {
                FilesThumbRequest *tr = filesThumbRequestForNode(node, 2);
                if (tr) [thumbReqs addObject:tr];
            }

            FilesMotionBox *mBox = [self motionBoxForItemKey:nodeReal create:isHovered];
            CGFloat rowWash = 0.0;
            if (mBox) {
                LMControlUpdate(&mBox->motion, self, YES, isHovered, NO, isCurrentHighlight);
                rowWash = mBox->motion.wash.value;
            }

            if (isCurrentHighlight) {
                fileSelection(rowR, YES, NO, rtl, p);
            } else if (isAncestor) {
                [LMRawColor(p.surfaceAltBg) setFill];
                [[NSBezierPath bezierPathWithRoundedRect:rowR xRadius:LMRadiusSelection yRadius:LMRadiusSelection] fill];
            }
            if (!isCurrentHighlight && rowWash > 0.001) {
                [[LMRawColor(p.ink) colorWithAlphaComponent:rowWash] setFill];
                [[NSBezierPath bezierPathWithRoundedRect:rowR xRadius:LMRadiusSelection yRadius:LMRadiusSelection] fill];
            }
            if ([[self window] firstResponder] == self && [[collection focusedKey] isEqual:nodeReal])
                LMCollectionDrawSelection(rowR, NO, YES, p);
            if (dropTargetKind == DropTargetFolder && [dropTargetPath isEqual:nodeReal] && NSIntersectsRect(rowR, dropTargetRect)) {
                [self drawDropOutline:rowR radius:6];
            }

            drawNodeVisual(node, NSMinX(rowR) + 6, NSMinY(rowR) + 5.5, 20, showIconPreviews,
                           !isCurrentHighlight && (isCut || isHidden || [node isRemovedHistoryEntry]));
            if (!isRenaming) {
                CGFloat textMaxW = NSWidth(rowR) - (isExpandable ? 52 : 36);
                NSString *remText = [node historyRemovedText];
                BOOL isRemoved = [node isRemovedHistoryEntry];
                NSString *colLabel = [remText length]
                    ? [NSString stringWithFormat:@"%@  ·  %@", displayNodeName(node), remText]
                    : displayNodeName(node);
                unsigned textHex = !isCurrentHighlight && (isCut || isHidden || isRemoved) ? p.mutedStrong : p.ink;
                LMDrawLabel(colLabel, NSMakeRect(NSMinX(rowR) + 32, NSMinY(rowR) + 7, textMaxW, 18),
                            LMFont(12, isCurrentHighlight || isAncestor), LMRawColor(textHex));
            }
            if (isExpandable) {
                LMDrawIcon(LMIconChevron, NSMakeRect(NSMaxX(rowR) - 20, NSMinY(rowR) + 5.5, 20, 20),
                           LMRawColor(isCurrentHighlight ? p.accentText : p.mutedStrong), rtl);
            }
        }
        [NSGraphicsContext restoreGraphicsState];

        [LMRawColor(p.border) setFill];
        NSRectFill(NSMakeRect(colX + colW - LMStrokeRule, top, LMStrokeRule, bodyH));
    }

    if (showIconPreviews) {
        [[FilesThumbnailManager shared] updateRequests:thumbReqs forOwner:self];
    }

    [NSGraphicsContext restoreGraphicsState];
}

- (void)drawItems:(CGFloat)height
{
    FilesTab *tab = [self activeTab];
    FilesViewMode vm = tab ? tab->viewMode : ViewList;
    if (vm == ViewColumns) {
        [self drawColumnView:height];
        return;
    }

    LMPalette p = LMPaletteCurrent();
    BOOL rtl = LMViewIsRTL(self);
    BOOL keyWin = [[self window] isKeyWindow];
    BOOL canHover = keyWin && !LMWindowHasActiveSheet([self window]);
    CGFloat w = [self bodyWidth], startX = [self contentStartX];
    CGFloat contentTop = [self contentTop];
    BOOL gridView = (vm == ViewGrid);
    NSArray *order = nil;
    if ([self inRecents]) {
        NSRect header = NSMakeRect([self contentItemsStartX]+10,contentTop,[self contentBodyWidth]-20,34);
        [self drawRecentFields:nil row:header ink:LMRawColor(p.mutedStrong) detail:LMRawColor(p.mutedStrong) active:NO];
        [LMRawColor(p.border) setFill];
        NSRectFill(NSMakeRect(startX + 14, contentTop + 32, MAX(0, w - 28), LMStrokeRule));
    } else if (!gridView) {
        [self layoutList];
        order = [listColumns visibleKeys];
        BOOL sorted = tab->sortKey == SortByName;
        LMDrawLabel(@"Name", NSMakeRect(startX + 24, contentTop + 10, [listColumns pinnedWidth] - 32, 17),
                    LMFont(11, YES), LMRawColor(sorted ? p.ink : p.mutedStrong));
        if (sorted) [self drawSortIndicatorAtX:startX + 62 y:contentTop + 13 ascending:tab->sortAscending];
        [self drawListFields:nil at:contentTop keys:order];
        if ([listColumns limit] > 0) {
            CGFloat area = w - [listColumns pinnedWidth] - LMSizeTarget, total = area + [listColumns limit];
            CGFloat x = startX + [listColumns pinnedWidth] + area * [listColumns offset] / total;
            [LMRawColor(p.accentFill) setFill];
            [[NSBezierPath bezierPathWithRoundedRect:NSMakeRect(x, contentTop + 30, area * area / total, 2)
                                             xRadius:1 yRadius:1] fill];
        }
        [LMRawColor(p.border) setFill];
        NSRectFill(NSMakeRect(startX + 14, contentTop + 32, MAX(0, w - 28), LMStrokeRule));
    }

    CGFloat top = contentTop + (gridView ? 1 : 34);
    CGFloat itemStartX = [self contentItemsStartX], itemW = [self contentBodyWidth];
    NSRect paneRect = NSMakeRect(itemStartX, top, itemW, MAX(0, height - top - Footer));

    if (![self needsToDrawRect:paneRect]) return;
    [NSGraphicsContext saveGraphicsState];
    NSRectClip(paneRect);

    if (dropTargetKind == DropTargetFolder && NSEqualRects(dropTargetRect, NSInsetRect(paneRect, 6, 6))) {
        [self drawDropOutline:dropTargetRect radius:10];
    }

    BOOL waiting = folderPhase != LMWaitReady && folderPhase != LMWaitArriving && ![self inRecents];
    if (![items count] && folderPhase == LMWaitQuiet && ![self inRecents]) {
        // Asked a moment ago. An empty pane for an instant is quieter than
        // words that would be replaced at once.
    } else if (![items count]) {
        BOOL searching = !waiting && [[searchField stringValue] length] > 0;
        BOOL browsingArc = [self isBrowsingArchive];
        CGFloat left = itemStartX + 26, y = top + 34;
        [LMRawColor(p.accentSoft) setFill];
        [[NSBezierPath bezierPathWithRoundedRect:NSMakeRect(left, y, 40, 40) xRadius:12 yRadius:12] fill];
        LMIcon emptyIcon = searching ? LMIconSearch : [self inRecents] ? LMIconHistory : (browsingArc ? LMIconArchive : isTrashDirectory([self currentPath]) ? LMIconTrash : LMIconFolder);
        if (folderPhase == LMWaitArriving && ![self inRecents] && !searching) waiting = YES;
        LMDrawIcon(emptyIcon, NSMakeRect(left + 10, y + 10, 20, 20),
                   LMRawColor(p.accentText), rtl);
        NSString *emptyHeading = waiting ? ([self waitingHeading] ?: @"Opening folder…")
                               : (searching ? @"No matching items"
                                  : (browsingArc ? @"This archive is empty" : @"This folder is empty"));
        NSString *hint = waiting ? ([self waitingHint] ?: @"")
                       : !searching ? (browsingArc ? @"No files or folders are stored inside this archive."
                                                   : @"Drag files here to add them to this folder.")
                       : ((remoteRoot([self currentPath]) || (tab && tab->searchRecursive))
                            ? @"Try a shorter search, or press Esc to clear."
                            : @"Try Subfolders, or press Esc to clear.");
        if (!waiting && !searching && isTrashDirectory([self currentPath])) {
            BOOL hidden = [self trashHoldsAnything:[self currentPath]];
            emptyHeading = hidden ? @"Only hidden items are left in Trash" : @"Trash is empty";
            hint = hidden ? @"Empty Trash deletes them too. Press Ctrl+H to see them."
                          : @"What you move to Trash stays here until you empty it.";
        }
        if ([self inRecents]) {
            emptyHeading = !recentRecords ? @"Loading recent files…" : !recentEnabled ? @"File history is off"
                : searching ? @"No matching files" : @"No recent files";
            hint = !recentRecords ? @"" : !recentEnabled ? @"Turn it on under Privacy in System Settings."
                : searching ? @"Try another name or folder." : @"Files you open or save will appear here.";
        }
        LMDrawLabel(emptyHeading, NSMakeRect(left + 54, y - 2, MAX(80, w - 100), 22),
                    LMFont(16, YES), LMRawColor(p.ink));
        NSUInteger line = 0;
        for (NSString *part in [hint componentsSeparatedByString:@"\n"])
            LMDrawLabel(part, NSMakeRect(left + 54, y + 23 + 19 * line++, MAX(80, w - 100), 20),
                        LMFont(13, NO), LMRawColor(p.mutedStrong));
    }

    BOOL showRelFolder = tab && tab->searchRecursive && [tab->searchQuery length] > 0;
    NSString *curReal = resolveBrowsePath([self currentPath]);
    unsigned stripeHex = LMMixHex(p.canvas, p.surfaceAltBg, p.dark ? 0.34 : 0.50);

    // Limit layout work to the viewport, including partially visible rows.
    NSUInteger across = gridView ? [self columns] : 1;
    CGFloat step = gridView ? [self gridRowStep] : 43;
    CGFloat startY = contentTop + (gridView ? 15 : 37) - (tab ? tab->scrollOffset : 0);
    NSUInteger first = (NSUInteger)MAX(0, floor((top - startY) / step)) * across;
    NSUInteger end = (NSUInteger)MAX(0, ceil((height - Footer - startY) / step)) * across;
    if ([self inRecents]) {
        first = MAX(0, floor((top-startY-[recentGroups count]*LMSizeTarget)/step));
        for (NSNumber *start in recentGroups) {
            NSRect row = [self itemRect:[start unsignedIntegerValue]];
            row.origin.y -= LMSizeTarget;
            LMDrawLabel([recentGroups objectForKey:start], NSInsetRect(row,12,7),
                LMFont(LMTypeCaptionSize,YES), LMRawColor(p.accentText));
        }
    }
    end = MIN(end, [items count]);
    NSMutableArray *thumbReqs = showIconPreviews ? [NSMutableArray array] : nil;
    if (thumbReqs) {
        NSUInteger backStart = first > 8 ? (first - 8) : 0;
        for (NSUInteger i = backStart; i < first; i++) {
            FilesThumbRequest *tr = filesThumbRequestForNode([items objectAtIndex:i], 1);
            if (tr) [thumbReqs addObject:tr];
        }
    }
    for (NSUInteger i = first; i < end; i++) {
        FSNode *node = [items objectAtIndex:i];
        NSRect r = [self itemRect:i];
        if (NSMaxY(r) <= top || NSMinY(r) >= height - Footer) continue;
        if (thumbReqs) {
            FilesThumbRequest *tr = filesThumbRequestForNode(node, 2);
            if (tr) [thumbReqs addObject:tr];
        }
        NSString *nodeReal = resolveBrowsePath([node path]);
        BOOL active = [self isNodeSelected:node];
        BOOL isCut = [self isPathCut:nodeReal];
        BOOL isHidden = [[node name] hasPrefix:@"."];
        BOOL isRenaming = (renamingPath && [renamingPath isEqual:nodeReal]);
        BOOL isHovered = canHover && hoveredItemKey && [hoveredItemKey isEqual:nodeReal];

        FilesMotionBox *mBox = [self motionBoxForItemKey:nodeReal create:isHovered];
        CGFloat rowWash = 0.0;
        if (mBox) {
            LMControlUpdate(&mBox->motion, self, YES, isHovered, NO, active);
            rowWash = mBox->motion.wash.value;
        }

        if (!active && !gridView && i % 2 == 1) {
            [LMRawColor(stripeHex) setFill];
            [[NSBezierPath bezierPathWithRoundedRect:r xRadius:LMRadiusSelection yRadius:LMRadiusSelection] fill];
        }
        fileSelection(r, active, [[self window] firstResponder] == self &&
            [[collection focusedKey] isEqual:nodeReal], rtl, p);
        if (!active && rowWash > 0.001) {
            [[LMRawColor(p.ink) colorWithAlphaComponent:rowWash] setFill];
            [[NSBezierPath bezierPathWithRoundedRect:r xRadius:LMRadiusSelection yRadius:LMRadiusSelection] fill];
        }
        if (dropTargetKind == DropTargetFolder && [node isDirectory] &&
            [dropTargetPath isEqual:nodeReal] &&
            NSIntersectsRect(r, dropTargetRect)) {
            [self drawDropOutline:r radius:7];
        }
        unsigned rowBg = active ? LMSelectionOnSurface(&p, p.canvas, keyWin) : p.canvas;
        BOOL isRemoved = [node isRemovedHistoryEntry];
        NSString *removedText = [node historyRemovedText];
        NSString *subText = [removedText length] ? removedText : (isCut ? @"Pending move" : nil);
        unsigned labelHex = LMEnsureContrast(!active && (isCut || isHidden || isRemoved) ? p.mutedStrong : p.ink,
                                             rowBg, p.dark, 4.5);
        unsigned subHex = LMEnsureContrast(p.mutedStrong, rowBg, p.dark, 4.5);
        if ([self inRecents]) {
            [self drawRecentFields:node row:r ink:LMRawColor(labelHex) detail:LMRawColor(subHex) active:active];
        } else if (gridView) {
            CGFloat imageHeight = [self gridIconSize];
            CGFloat icon = MIN(imageHeight, MAX(0, NSWidth(r) - 16));
            drawNodeVisual(node, NSMidX(r) - icon / 2, NSMinY(r) + 11 + (imageHeight - icon) / 2, icon,
                           showIconPreviews, isCut || isHidden || isRemoved);
            if (!isRenaming) tileLabel(displayNodeName(node), r, imageHeight + 21, 12, active, LMRawColor(labelHex));
            tileLabel([subText length] ? subText : kind(node), r, imageHeight + 38, 10.5, NO, LMRawColor(subHex));
        } else {
            drawNodeVisual(node, startX + 23, NSMinY(r) + 7, 27, showIconPreviews, isCut || isHidden || isRemoved);
            if (!isRenaming) {
                NSString *label = displayNodeName(node);
                if (showRelFolder) {
                    NSString *parent = resolveBrowsePath([node parentPath]);
                    if (![parent isEqual:curReal] && [parent hasPrefix:[curReal stringByAppendingString:@"/"]]) {
                        NSString *rel = [parent substringFromIndex:[curReal length] + 1];
                        label = [NSString stringWithFormat:@"%@  —  %@", [node name], rel];
                    }
                }
                CGFloat room = [listColumns pinnedWidth] - 69;
                if ([subText length]) {
                    LMDrawLabel(subText, NSMakeRect(startX + 61, NSMinY(r) + 22, room, 16),
                                LMFont(11, NO), LMRawColor(subHex));
                }
                LMDrawLabel(label, NSMakeRect(startX + 61, NSMinY(r) + ([subText length] ? 3 : 11), room, 20),
                            LMFont(13, active), LMRawColor(labelHex));
            }
            [self drawListFields:node at:NSMinY(r) keys:order];
        }
    }
    if (thumbReqs) {
        NSUInteger aheadEnd = MIN([items count], end + 24);
        for (NSUInteger i = end; i < aheadEnd; i++) {
            FilesThumbRequest *tr = filesThumbRequestForNode([items objectAtIndex:i], 1);
            if (tr) [thumbReqs addObject:tr];
        }
        [[FilesThumbnailManager shared] updateRequests:thumbReqs forOwner:self];
    }
    [NSGraphicsContext restoreGraphicsState];
}

- (void)drawInspector:(CGFloat)width height:(CGFloat)height
{
    CGFloat iw = [self inspectorWidth];
    if (iw <= 0) return;
    LMPalette p = LMPaletteCurrent();
    BOOL rtl = LMViewIsRTL(self);
    CGFloat top = [self contentTop];
    CGFloat paneH = MAX(0, height - top - Footer);
    NSRect visFrame = LMLogicalRect([self bounds], NSMakeRect(width - iw, top, iw, paneH), rtl);

    [NSGraphicsContext saveGraphicsState];
    NSRectClip(visFrame);

    CGFloat x = rtl ? (NSMinX(visFrame) - (Preview - iw)) : NSMinX(visFrame);
    CGFloat inset = 17;
    [LMRawColor(p.windowBg) setFill];
    NSRectFill(NSMakeRect(x, top, Preview, paneH));
    CGFloat divX = rtl ? (x + Preview - LMStrokeRule) : x;
    [LMRawColor(p.border) setFill];
    NSRectFill(NSMakeRect(divX, top, LMStrokeRule, paneH));

    LMDrawLabel(@"Preview", NSMakeRect(x + inset, top + 13, Preview - 34, 16), LMFont(11, YES), LMRawColor(p.mutedStrong));

    CGFloat buttonTop = ![inspectorQuickLookButton isHidden]
        ? (top + NSMinY([inspectorQuickLookButton frame]))
        : (![inspectorArchiveButton isHidden]
            ? (top + NSMinY([inspectorArchiveButton frame]))
            : (height - Footer - 16));
    CGFloat available = buttonTop - top;
    CGFloat cardHeight = MIN(184, available - 250);
    NSRect card = NSMakeRect(x + inset, top + 38, Preview - 2 * inset, MAX(0, cardHeight));
    NSArray *selList = [self selectedNodes];
    if ([selList count] > 1) {
        if (cardHeight >= 64) {
            [LMRawColor(p.surfaceAltBg) setFill];
            [[NSBezierPath bezierPathWithRoundedRect:card xRadius:10 yRadius:10] fill];
            [LMRawColor(p.border) setStroke];
            [[NSBezierPath bezierPathWithRoundedRect:NSInsetRect(card, 0.5, 0.5) xRadius:10 yRadius:10] stroke];
            NSRect badge = NSMakeRect(NSMidX(card) - 26, NSMidY(card) - 26, 52, 52);
            [LMRawColor(p.accentSoft) setFill];
            [[NSBezierPath bezierPathWithRoundedRect:badge xRadius:12 yRadius:12] fill];
            LMDrawIcon(LMIconCopy, NSMakeRect(NSMidX(card) - 10, NSMidY(card) - 10, 20, 20), LMRawColor(p.accentText), rtl);
        }
        CGFloat y = cardHeight >= 64 ? NSMaxY(card) + 14 : top + 34;
        NSUInteger folderCount = 0, fileCount = 0;
        unsigned long long totalBytes = 0;
        for (FSNode *n in selList) {
            if ([n isDirectory]) folderCount++;
            else {
                fileCount++;
                totalBytes += [n fileSize];
            }
        }
        LMDrawLabel([NSString stringWithFormat:@"%lu items selected", (unsigned long)[selList count]],
                    NSMakeRect(x + inset, y, Preview - 2 * inset, 22), LMFont(16, YES), LMRawColor(p.ink));
        NSString *folders = [NSString stringWithFormat:@"%lu %@", (unsigned long)folderCount, folderCount == 1 ? @"folder" : @"folders"];
        NSString *files = [NSString stringWithFormat:@"%lu %@", (unsigned long)fileCount, fileCount == 1 ? @"file" : @"files"];
        NSString *summary = !folderCount ? files : !fileCount ? folders : [NSString stringWithFormat:@"%@, %@", folders, files];
        LMDrawLabel(summary, NSMakeRect(x + inset, y + 24, Preview - 2 * inset, 18), LMFont(12, NO), LMRawColor(p.mutedStrong));
        [LMRawColor(p.border) setFill];
        NSRectFill(NSMakeRect(x + inset, y + 48, Preview - 2 * inset, LMStrokeRule));
        LMDrawLabel(@"Selection", NSMakeRect(x + inset, y + 59, Preview - 2 * inset, 18), LMFont(12, YES), LMRawColor(p.ink));
        CGFloat rowY = y + 84;
        LMDrawLabel(@"Files size", NSMakeRect(x + inset, rowY, 78, 18), LMFont(12, NO), LMRawColor(p.mutedStrong));
        LMDrawLabel(fileCount ? formatByteSize(totalBytes) : @"—", NSMakeRect(x + 100, rowY, Preview - 114, 18), LMFont(12, NO), LMRawColor(p.ink));
        rowY += 23;
        LMDrawLabel(@"Where", NSMakeRect(x + inset, rowY, 78, 18), LMFont(12, NO), LMRawColor(p.mutedStrong));
        LMDrawLabel([self inRecents] ? @"Recents" : fittedPlace(relativeDisplayPath([self currentPath]), Preview - 114), NSMakeRect(x + 100, rowY, Preview - 114, 18), LMFont(12, NO), LMRawColor(p.ink));
        [NSGraphicsContext restoreGraphicsState];
        return;
    }

    if ([self inRecents] && !selection) {
        LMDrawLabel(@"Select a file to preview it.", NSMakeRect(x+inset,top+48,Preview-34,22),
            LMFont(LMTypeCaptionSize,NO), LMRawColor(p.mutedStrong));
        [NSGraphicsContext restoreGraphicsState];
        return;
    }
    FSNode *inspected = selection ?: [LMFSNode nodeWithPath:[self currentPath]];
    NSString *inspectedArcErr = nil;
    LMArchiveIndex *inspectedArcIdx = nil;
    if (inspected && [inspected isArchive]) {
        inspectedArcIdx = LMFSArchive([inspected path], &inspectedArcErr, NULL);
    } else if (inspected && [inspected isVirtualArchiveEntry] && ![[inspected virtualArchiveInnerPath] length]) {
        inspectedArcIdx = LMFSArchive([inspected virtualArchiveFilePath], &inspectedArcErr, NULL);
    }
    if (cardHeight >= 64) {
        [LMRawColor(p.surfaceAltBg) setFill];
        [[NSBezierPath bezierPathWithRoundedRect:card xRadius:10 yRadius:10] fill];
        [LMRawColor(p.border) setStroke];
        [[NSBezierPath bezierPathWithRoundedRect:NSInsetRect(card, 0.5, 0.5) xRadius:10 yRadius:10] stroke];

        FilesThumbEntry *cachedThumb = (selection && showIconPreviews &&
            (isOfficeOrEbookExtension(extension(selection)) || isRcloneDrivePath([selection path])))
            ? [[FilesThumbnailManager shared] cachedEntryForNode:selection] : nil;
        if (selection && thumbnail) {
            NSSize imageSize = [thumbnail size];
            if (imageSize.width > 0 && imageSize.height > 0) {
                CGFloat scale = MIN((NSWidth(card) - 24) / imageSize.width, (NSHeight(card) - 24) / imageSize.height);
                NSRect dest = NSMakeRect(NSMidX(card) - imageSize.width * scale / 2,
                                         NSMidY(card) - imageSize.height * scale / 2,
                                         imageSize.width * scale, imageSize.height * scale);
                [LMRawColor(p.controlBg) setFill];
                [[NSBezierPath bezierPathWithRoundedRect:NSInsetRect(dest, -3, -3) xRadius:4 yRadius:4] fill];
                [NSGraphicsContext saveGraphicsState];
                if (imageSize.width <= 320 && imageSize.height <= 320 && isImageExtension(extension(selection))) {
                    [[NSGraphicsContext currentContext] setImageInterpolation:NSImageInterpolationNone];
                } else {
                    [[NSGraphicsContext currentContext] setImageInterpolation:NSImageInterpolationHigh];
                }
                if (isPDFExtension(extension(selection))) {
                    [[NSColor whiteColor] setFill];
                    NSRectFill(dest);
                }
                [thumbnail drawInRect:dest fromRect:NSZeroRect operation:NSCompositeSourceOver fraction:1 respectFlipped:YES hints:nil];
                [NSGraphicsContext restoreGraphicsState];
                if (mediaThumbnailIsVideo) {
                    NSRect badge = NSMakeRect(NSMidX(dest) - 18, NSMidY(dest) - 18, 36, 36);
                    [[NSColor colorWithCalibratedRed:0.08 green:0.10 blue:0.14 alpha:0.74] setFill];
                    [[NSBezierPath bezierPathWithOvalInRect:badge] fill];
                    [[NSColor colorWithCalibratedWhite:1.0 alpha:0.28] setStroke];
                    [[NSBezierPath bezierPathWithOvalInRect:NSInsetRect(badge, 0.5, 0.5)] stroke];
                    drawPlayGlyph(NSInsetRect(badge, 3, 3), [NSColor whiteColor]);
                }
            }
        } else if (selection && [textSnippet length] > 0) {
            NSRect page = NSInsetRect(card, 12, 10);
            [LMRawColor(p.canvas) setFill];
            [[NSBezierPath bezierPathWithRoundedRect:page xRadius:6 yRadius:6] fill];
            [LMRawColor(p.border) setStroke];
            [[NSBezierPath bezierPathWithRoundedRect:page xRadius:6 yRadius:6] stroke];
            NSDictionary *snipAttrs = [NSDictionary dictionaryWithObjectsAndKeys:
                LMFont(10.5, NO), NSFontAttributeName, LMRawColor(p.ink), NSForegroundColorAttributeName, nil];
            [NSGraphicsContext saveGraphicsState];
            NSRectClip(NSInsetRect(page, 10, 8));
            [textSnippet drawInRect:NSInsetRect(page, 10, 8) withAttributes:snipAttrs];
            [NSGraphicsContext restoreGraphicsState];
        } else if (selection && [selection isArchive] && inspectedArcIdx &&
                   [[inspectedArcIdx topLevelPayloadEntries] count] > 0 && cardHeight >= 96) {
            NSRect page = NSInsetRect(card, 12, 10);
            [LMRawColor(p.canvas) setFill];
            [[NSBezierPath bezierPathWithRoundedRect:page xRadius:6 yRadius:6] fill];
            [LMRawColor(p.border) setStroke];
            [[NSBezierPath bezierPathWithRoundedRect:page xRadius:6 yRadius:6] stroke];
            NSArray *topEntries = [inspectedArcIdx topLevelPayloadEntries];
            CGFloat ey = NSMinY(page) + 8;
            NSUInteger shown = 0;
            for (LMArchiveEntry *ae in topEntries) {
                if (ey + 22 > NSMaxY(page) - 6) break;
                LMIcon eIcon = [ae isDirectory] ? LMIconFolder
                    : (LMArchiveIsFilename([ae name]) ? LMIconArchive
                       : (isImageExtension([[[ae name] pathExtension] lowercaseString]) ? LMIconImage : LMIconDocument));
                LMDrawFileIcon(eIcon, NSMakeRect(NSMinX(page) + 10, ey + 1, 16, 16));
                LMDrawLabel([ae name], NSMakeRect(NSMinX(page) + 32, ey + 1, NSWidth(page) - 42, 16),
                            LMFont(11, NO), LMRawColor(p.ink));
                ey += 21;
                shown++;
            }
            if ([topEntries count] > shown && ey + 14 <= NSMaxY(page) - 2) {
                LMDrawLabel([NSString stringWithFormat:@"+ %lu more", (unsigned long)([topEntries count] - shown)],
                            NSMakeRect(NSMinX(page) + 10, NSMaxY(page) - 18, NSWidth(page) - 20, 14),
                            LMFont(10.5, NO), LMRawColor(p.mutedStrong));
            }
        } else if (cachedThumb && cachedThumb->kind != FilesThumbNone && cachedThumb->image != nil) {
            NSSize imageSize = [cachedThumb->image size];
            if (imageSize.width > 0 && imageSize.height > 0) {
                CGFloat scale = MIN((NSWidth(card) - 24) / imageSize.width, (NSHeight(card) - 24) / imageSize.height);
                NSRect dest = NSMakeRect(NSMidX(card) - imageSize.width * scale / 2,
                                         NSMidY(card) - imageSize.height * scale / 2,
                                         imageSize.width * scale, imageSize.height * scale);
                BOOL isDoc = (cachedThumb->kind == FilesThumbDocument || cachedThumb->kind == FilesThumbOfficeThumb);
                [LMRawColor(p.controlBg) setFill];
                [[NSBezierPath bezierPathWithRoundedRect:NSInsetRect(dest, -3, -3) xRadius:4 yRadius:4] fill];
                [NSGraphicsContext saveGraphicsState];
                if (isDoc) {
                    [[NSColor whiteColor] setFill];
                    NSRectFill(dest);
                }
                [[NSGraphicsContext currentContext] setImageInterpolation:NSImageInterpolationHigh];
                [cachedThumb->image drawInRect:dest fromRect:NSZeroRect operation:NSCompositeSourceOver fraction:1 respectFlipped:YES hints:nil];
                [NSGraphicsContext restoreGraphicsState];
                if (cachedThumb->kind == FilesThumbVideo) {
                    NSRect badge = NSMakeRect(NSMidX(dest) - 18, NSMidY(dest) - 18, 36, 36);
                    [[NSColor colorWithCalibratedRed:0.08 green:0.10 blue:0.14 alpha:0.74] setFill];
                    [[NSBezierPath bezierPathWithOvalInRect:badge] fill];
                    [[NSColor colorWithCalibratedWhite:1.0 alpha:0.28] setStroke];
                    [[NSBezierPath bezierPathWithOvalInRect:NSInsetRect(badge, 0.5, 0.5)] stroke];
                    drawPlayGlyph(NSInsetRect(badge, 3, 3), [NSColor whiteColor]);
                }
            }
        } else if (inspected) {
            nodeIcon(inspected, NSMidX(card) - 30, NSMidY(card) - 30, 60);
        } else {
            LMDrawIcon(LMIconDocument, NSMakeRect(NSMidX(card) - 10, NSMidY(card) - 10, 20, 20), LMRawColor(p.mutedStrong), rtl);
        }
    }
    CGFloat y = cardHeight >= 64 ? NSMaxY(card) + 14 : top + 34;
    if (!inspected) {
        LMDrawLabel(@"Select an item to preview", NSMakeRect(x + inset, y, Preview - 2 * inset, 20), LMFont(13, NO), LMRawColor(p.mutedStrong));
        [NSGraphicsContext restoreGraphicsState];
        return;
    }

    BOOL atDrive = [[inspected path] isEqual:driveRoot([inspected path])];
    NSString *label = [[inspected path] isEqual:[self currentPath]] ? placeTitle([inspected path]) : displayNodeName(inspected);
    BOOL showAccount = atDrive && [label hasPrefix:@"Google Drive · "];
    LMDrawLabel(showAccount ? @"Google Drive" : label,
                NSMakeRect(x + inset, y, Preview - 2 * inset, 22), LMFont(16, YES), LMRawColor(p.ink));
    LMDrawLabel(showAccount ? [label substringFromIndex:[@"Google Drive · " length]] : kind(inspected),
                NSMakeRect(x + inset, y + 24, Preview - 2 * inset, 18), LMFont(12, NO), LMRawColor(p.mutedStrong));
    [LMRawColor(p.border) setFill];
    NSRectFill(NSMakeRect(x + inset, y + 48, Preview - 2 * inset, LMStrokeRule));
    LMDrawLabel(@"Information", NSMakeRect(x + inset, y + 59, Preview - 2 * inset, 18), LMFont(12, YES), LMRawColor(p.ink));

    CGFloat rowY = y + 84;
    LMDrawLabel(@"Modified", NSMakeRect(x + inset, rowY, 78, 18), LMFont(12, NO), LMRawColor(p.mutedStrong));
    LMDrawLabel(modifiedDate(inspected, !showTime, showTime), NSMakeRect(x + 100, rowY, Preview - 114, 18), LMFont(12, NO), LMRawColor(p.ink));
    rowY += 23;

    LMDrawLabel(@"Size", NSMakeRect(x + inset, rowY, 78, 18), LMFont(12, NO), LMRawColor(p.mutedStrong));
    NSString *sizeStr = nil;
    if ([inspected isDirectory] && remoteRoot([inspected path])) {
        sizeStr = selection ? (networkRoot([inspected path]) ? @"On server" : @"On Drive")
            : [NSString stringWithFormat:@"%lu visible", (unsigned long)[items count]];
    } else if (inspectedArcIdx && [inspected isArchive]) {
        sizeStr = [NSString stringWithFormat:@"%@ (%@ unpacked)",
            ([[inspected sizeDescription] stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceCharacterSet]] ?: @"—"),
            formatByteSize([inspectedArcIdx totalUncompressedBytes])];
    } else if (inspectedArcIdx && [inspected isVirtualArchiveEntry] && ![[inspected virtualArchiveInnerPath] length]) {
        sizeStr = [NSString stringWithFormat:@"%@ unpacked", formatByteSize([inspectedArcIdx totalUncompressedBytes])];
    } else if ([inspected isDirectory]) {
        FilesTab *tab = [self activeTab];
        NSUInteger dirCount = (!selection && ![self inRecents] && (!tab || ![tab->searchQuery length])
            && [[inspected path] isEqualToString:[self currentPath]])
            ? [items count]
            : [self visibleSubnodeCountOfPath:[inspected path]];
        sizeStr = [NSString stringWithFormat:@"%lu %@", (unsigned long)dirCount, dirCount == 1 ? @"item" : @"items"];
    } else {
        sizeStr = [[inspected sizeDescription] stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceCharacterSet]] ?: @"—";
    }
    LMDrawLabel(sizeStr, NSMakeRect(x + 100, rowY, Preview - 114, 18), LMFont(12, NO), LMRawColor(p.ink));
    rowY += 23;

    LMDrawLabel(@"Where", NSMakeRect(x + inset, rowY, 78, 18), LMFont(12, NO), LMRawColor(p.mutedStrong));
    NSString *wherePath = [self inRecents] ? recentWhere([inspected path], Preview-114) : [[inspected path] isEqual:driveRoot([inspected path])]
        ? @"Google Drive" : [[inspected path] isEqual:networkRoot([inspected path])] ? @"Network" : !installedSession() && [[inspected path] isEqual:documentsRoot()]
        ? [documentsRoot() lastPathComponent]
        : isTrashDirectory([inspected path]) ? @"This computer" : fittedPlace(relativeDisplayPath([inspected parentPath]), Preview - 114);
    LMDrawLabel(wherePath, NSMakeRect(x + 100, rowY, Preview - 114, 18), LMFont(12, NO), LMRawColor(p.ink));
    rowY += 23;

    if ((inspectedArcIdx || [inspectedArcErr length]) && rowY + 18 < buttonTop) {
        LMDrawLabel(@"Contents", NSMakeRect(x + inset, rowY, 78, 18), LMFont(12, NO), LMRawColor(p.mutedStrong));
        if (inspectedArcIdx) {
            NSString *cStr = ([inspectedArcIdx folderCount] > 0)
                ? [NSString stringWithFormat:@"%lu %@, %lu %@",
                    (unsigned long)[inspectedArcIdx fileCount], [inspectedArcIdx fileCount] == 1 ? @"file" : @"files",
                    (unsigned long)[inspectedArcIdx folderCount], [inspectedArcIdx folderCount] == 1 ? @"folder" : @"folders"]
                : [NSString stringWithFormat:@"%lu %@",
                    (unsigned long)[inspectedArcIdx fileCount], [inspectedArcIdx fileCount] == 1 ? @"file" : @"files"];
            LMDrawLabel(cStr, NSMakeRect(x + 100, rowY, Preview - 114, 18), LMFont(12, NO), LMRawColor(p.ink));
        } else {
            LMDrawLabel(inspectedArcErr, NSMakeRect(x + 100, rowY, Preview - 114, 18), LMFont(12, NO), LMRawColor(p.critical));
        }
        rowY += 23;
    }

    if (selection && mediaDuration > 0.0 && rowY + 18 < buttonTop) {
        LMDrawLabel(@"Duration", NSMakeRect(x + inset, rowY, 78, 18), LMFont(12, NO), LMRawColor(p.mutedStrong));
        LMDrawLabel(formatMediaDuration(mediaDuration), NSMakeRect(x + 100, rowY, Preview - 114, 18), LMFont(12, NO), LMRawColor(p.ink));
        rowY += 23;
    }
    if (selection && mediaWidth > 0 && mediaHeight > 0 && rowY + 18 < buttonTop) {
        LMDrawLabel(@"Dimensions", NSMakeRect(x + inset, rowY, 78, 18), LMFont(12, NO), LMRawColor(p.mutedStrong));
        LMDrawLabel([NSString stringWithFormat:@"%d × %d px", mediaWidth, mediaHeight], NSMakeRect(x + 100, rowY, Preview - 114, 18), LMFont(12, NO), LMRawColor(p.ink));
        rowY += 23;
    } else if (selection && [mediaArtist length] > 0 && rowY + 18 < buttonTop) {
        LMDrawLabel(@"Artist", NSMakeRect(x + inset, rowY, 78, 18), LMFont(12, NO), LMRawColor(p.mutedStrong));
        LMDrawLabel(mediaArtist, NSMakeRect(x + 100, rowY, Preview - 114, 18), LMFont(12, NO), LMRawColor(p.ink));
        rowY += 23;
    } else if (selection && isPDFExtension(extension(selection)) && pdfPageCount > 0 && rowY + 18 < buttonTop) {
        LMDrawLabel(@"Pages", NSMakeRect(x + inset, rowY, 78, 18), LMFont(12, NO), LMRawColor(p.mutedStrong));
        LMDrawLabel([NSString stringWithFormat:@"%ld %@", (long)pdfPageCount, pdfPageCount == 1 ? @"page" : @"pages"],
                    NSMakeRect(x + 100, rowY, Preview - 114, 18), LMFont(12, NO), LMRawColor(p.ink));
        rowY += 23;
    } else if (selection && thumbnail && !mediaThumbnailIsVideo && isImageExtension(extension(selection)) && rowY + 18 < buttonTop) {
        NSSize sz = [thumbnail size];
        LMDrawLabel(@"Dimensions", NSMakeRect(x + inset, rowY, 78, 18), LMFont(12, NO), LMRawColor(p.mutedStrong));
        LMDrawLabel([NSString stringWithFormat:@"%.0f × %.0f px", sz.width, sz.height], NSMakeRect(x + 100, rowY, Preview - 114, 18), LMFont(12, NO), LMRawColor(p.ink));
        rowY += 23;
    } else if (selection && textLineCount > 0 && rowY + 18 < buttonTop) {
        LMDrawLabel(@"Lines", NSMakeRect(x + inset, rowY, 78, 18), LMFont(12, NO), LMRawColor(p.mutedStrong));
        LMDrawLabel([NSString stringWithFormat:@"%lu %@", (unsigned long)textLineCount, textLineCount == 1 ? @"line" : @"lines"],
                    NSMakeRect(x + 100, rowY, Preview - 114, 18), LMFont(12, NO), LMRawColor(p.ink));
        rowY += 23;
    }

    if (rowY + 18 < buttonTop && [[inspected historyRemovedText] length]) {
        LMDrawLabel(@"History", NSMakeRect(x + inset, rowY, 78, 18), LMFont(12, NO), LMRawColor(p.mutedStrong));
        LMDrawLabel([inspected historyRemovedText], NSMakeRect(x + 100, rowY, Preview - 114, 18), LMFont(12, NO), LMRawColor(p.ink));
        rowY += 23;
    }

    if (rowY + 18 < buttonTop) {
        LMDrawLabel(@"Access", NSMakeRect(x + inset, rowY, 78, 18), LMFont(12, NO), LMRawColor(p.mutedStrong));
        LMDrawLabel(([self isBrowsingHistory] || [inspected isHistoryEntry]) ? @"Read Only (File History)" : formatPermissions(inspected),
                    NSMakeRect(x + 100, rowY, Preview - 114, 18), LMFont(12, NO), LMRawColor(p.ink));
    }

    [NSGraphicsContext restoreGraphicsState];
}

- (void)drawFooter:(CGFloat)width height:(CGFloat)height
{
    LMPalette p = LMPaletteCurrent();
    BOOL rtl = LMViewIsRTL(self);
    CGFloat y = height - Footer;
    NSRect footerBand = LMLogicalRect([self bounds],
        NSMakeRect([self navigationWidth], y, MAX(0, width - [self navigationWidth]), Footer), rtl);
    if (NSIsEmptyRect(footerBand)) return;

    [LMRawColor(p.windowBg) setFill];
    NSRectFill(footerBand);
    [LMRawColor(p.border) setFill];
    NSRectFill(NSMakeRect(NSMinX(footerBand), y, NSWidth(footerBand), LMStrokeRule));

    NSRect rootIconRect = LMLogicalRect(footerBand, NSMakeRect(NSMinX(footerBand) + 13, y + 4, 24, Footer - 8), rtl);
    if (dropTargetKind == DropTargetFolder && [dropTargetPath isEqual:(remoteRoot([self currentPath]) ?: continuityMountRoot([self currentPath]) ?: navigationRoot())] &&
        NSIntersectsRect(rootIconRect, dropTargetRect)) {
        [self drawDropOutline:rootIconRect radius:5];
    }
    LMDrawIcon([self inRecents] ? LMIconHistory : LMIconFolder, NSMakeRect(NSMidX(rootIconRect) - 8, NSMidY(rootIconRect) - 8, 16, 16),
               LMRawColor(p.accentText), rtl);

    NSArray *segs = [self breadcrumbSegmentsForWidth:width height:height];
    for (NSDictionary *seg in segs) {
        NSRect rect = [[seg objectForKey:@"rect"] rectValue];
        NSString *part = [seg objectForKey:@"name"];
        NSString *path = [seg objectForKey:@"path"];
        BOOL isEllipsis = [[seg objectForKey:@"ellipsis"] boolValue];
        BOOL isLast = [[seg objectForKey:@"isLast"] boolValue];
        CGFloat textX = [[seg objectForKey:@"textX"] doubleValue];
        CGFloat textW = [[seg objectForKey:@"textW"] doubleValue];

        if (!isEllipsis && dropTargetKind == DropTargetFolder && [dropTargetPath isEqual:path] &&
            NSIntersectsRect(rect, dropTargetRect)) {
            [self drawDropOutline:rect radius:5];
        }
        LMDrawLabel(part, NSMakeRect(textX, y + 7, textW + 2, 18),
                    LMFont(11, !isEllipsis), LMRawColor(isLast ? p.ink : p.mutedStrong));
        if (!isLast) {
            CGFloat chevX = rtl ? (NSMinX(rect) - 18) : (textX + textW + 5);
            LMDrawIcon(LMIconChevron, NSMakeRect(chevX, y + 8, 16, 16), LMRawColor(p.mutedStrong), rtl);
        }
    }

    FilesActivity *job = [FilesActivity shared];
    BOOL hasLiveJob = (job->registration != nil);
    NSString *rightText = nil;
    unsigned rightHex = p.mutedStrong;
    NSString *hint = dropHint;
    if (reordering && insertion != NSNotFound)
        hint = [NSString stringWithFormat:@"Reorder %@ in Favorites", [self favoriteName:dragFavorite]];
    if (hint) {
        rightText = hint;
        rightHex = p.ink;
    } else if (hasLiveJob) {
        rightText = job->stopping ? @"Canceling…" : job->awaitingChoice ? @"Needs a decision" : (job->origin ?: @"Transferring…");
        rightHex = p.accentText;
    } else if (connecting) {
        rightText = [NSString stringWithFormat:@"Connecting to %@…", connecting->host];
        rightHex = p.accentText;
    } else if ([statusMessage length]) {
        rightText = statusMessage;
        rightHex = p.accentText;
    } else if (failedPath) {
        rightText = @"Folder unavailable · Choose Retry Opening Folder in the Go menu";
        rightHex = p.critical;
    } else if (openingShown && opening) {
        rightText = [NSString stringWithFormat:@"Opening %@…", displayPathName([opening path])];
        rightHex = p.accentText;
    } else if (folderPhase == LMWaitSilent || folderPhase == LMWaitFailed) {
        rightText = [self waitingHeading];
        rightHex = folderPhase == LMWaitFailed ? p.critical : p.mutedStrong;
    } else if (waitingShown && ![items count]) {
        rightText = @"Opening folder…";
        rightHex = p.mutedStrong;
    } else if (waitingShown) {
        rightText = [NSString stringWithFormat:@"%lu %@ so far…", (unsigned long)[items count], [items count] == 1 ? @"item" : @"items"];
        rightHex = p.mutedStrong;
    } else {
        rightText = [NSString stringWithFormat:@"%lu %@", (unsigned long)[items count], [items count] == 1 ? @"item" : @"items"];
        NSUInteger selCount = [[collection selectedKeys] count] ? [[collection selectedKeys] count] : (selection ? 1 : 0);
        if ([self isBrowsingHistory]) {
            rightText = [self historyFooterLabel];
        } else if ([self isBrowsingArchive]) {
            rightText = [rightText stringByAppendingString:@"  ·  Read-only archive"];
        } else if (!selCount && networkRoot([self currentPath])) {
            rightText = [rightText stringByAppendingString:@"  ·  Network folder"];
        } else if (!selCount && driveRoot([self currentPath])) {
            rightText = [rightText stringByAppendingString:@"  ·  Cloud storage"];
        }
        if (selCount > 0 && ![self isBrowsingHistory]) {
            rightText = [rightText stringByAppendingFormat:@"  ·  %lu selected", (unsigned long)selCount];
        }
    }

    // What is here and not shown is said, and a click on it shows what can be done.
    unreadableRect = NSZeroRect;
    NSUInteger unreadable = 0, apart = [self isBrowsingHistory] || [self isBrowsingArchive] || [self inRecents] || hint || hasLiveJob || [statusMessage length] ? 1 : 0;
    if (!apart && folderPhase == LMWaitReady && ![[collection selectedKeys] count] && !selection) {
        unreadable = [LMFSNode stateOfFolder:resolveBrowsePath([self currentPath])].unreadable;
        NSUInteger hidden = isTrashDirectory([self currentPath]) && ![[searchField stringValue] length]
            ? [[self everythingInTrash:[self currentPath]] count] - [items count] : 0;
        if (hidden) rightText = [rightText stringByAppendingFormat:@"  ·  %lu hidden", (unsigned long)hidden];
        if (unreadable) rightText = [rightText stringByAppendingFormat:@"  ·  %lu can’t be shown", (unsigned long)unreadable];
    }

    BOOL boldStatus = (hint != nil) || hasLiveJob || ([statusMessage length] > 0);
    CGFloat zoom = [self lumenZoomScale];
    if (zoom > 0 && zoom != 1 && !hint && !hasLiveJob && !connecting && ![statusMessage length] &&
        !failedPath && !openingShown && !waitingShown && folderPhase == LMWaitReady)
        rightText = [NSString stringWithFormat:@"%@  ·  %@", LMZoomLabel(zoom), rightText];
    CGFloat rightW = ceil([rightText sizeWithAttributes:
        [NSDictionary dictionaryWithObject:LMFont(11, boldStatus) forKey:NSFontAttributeName]].width) + 6;
    CGFloat trailControlsW = hasLiveJob
        ? (NSWidth([footerCancelButton frame]) + (![transferProgress isHidden] ? NSWidth([transferProgress frame]) + 12 : 4) + 18)
        : (connecting || (openingShown && opening)) ? NSWidth([footerCancelButton frame]) + 22 : 15;
    rightW = MIN(rightW, MAX(24, NSWidth(footerBand) - trailControlsW - 54));
    NSRect bgMask = LMLogicalRect(footerBand,
        NSMakeRect(NSMaxX(footerBand) - trailControlsW - rightW - 8, y + 1, rightW + 12, Footer - 1), rtl);
    // A folder the words would cut in half steps aside whole. The toolbar still names the last one.
    for (NSUInteger i = [segs count]; i-- > 1;) {
        NSRect rect = [[[segs objectAtIndex:i] objectForKey:@"rect"] rectValue];
        if (NSIntersectsRect(rect, bgMask))
            bgMask = NSUnionRect(bgMask, NSMakeRect(NSMinX(rect) - 20, NSMinY(bgMask), NSWidth(rect) + 40, NSHeight(bgMask)));
    }
    [LMRawColor(p.windowBg) setFill];
    NSRectFill(bgMask);
    NSRect textBox = LMLogicalRect(footerBand,
        NSMakeRect(NSMaxX(footerBand) - trailControlsW - rightW, y + 7, rightW, 18), rtl);
    LMDrawLabel(rightText, textBox, LMFont(11, boldStatus), LMRawColor(rightHex));
    // The job's name and bar open File Activity.
    if (unreadable) unreadableRect = textBox;
    transferStatusRect = hasLiveJob && !hint ? NSUnionRect(textBox, [transferProgress frame]) : NSZeroRect;
}

- (void)drawRect:(NSRect)dirty
{
    NSTimeInterval now = LMMotionNow();
    if (LMSpringAdvance(&pathErrorSpring, now)) {
        [self layoutControls];
        LMRequestFrame(self, &pathErrorRequested);
    }
    BOOL renameShaking = LMSpringAdvance(&renameErrorSpring, now);
    if (renameShaking) LMRequestFrame(self, &renameErrorRequested);

    LMPalette p = LMPaletteCurrent();
    if (historyComparison) {
        [LMRawColor(p.windowBg) setFill];
        NSRectFill(dirty);
        return;
    }
    NSRect bounds = [self bounds];
    CGFloat w = NSWidth(bounds), h = NSHeight(bounds);
    [LMRawColor(p.canvas) setFill];
    NSRectFill(dirty);

    // Avoid entering an empty pane clip on partial redraws (e.g. the
    // search caret). Older Cairo backends lose it on a nested gsave.
    NSRect sb = [self sidebarRect];
    if (!NSIsEmptyRect(sb) && [self needsToDrawRect:sb]) [self drawSidebar:h];
    [self drawActionBar:w];
    CGFloat top = [self contentTop], startX = [self contentStartX], bw = [self bodyWidth];
    if ([self needsToDrawRect:NSMakeRect(startX, top, bw, MAX(0, h - top - Footer))]) [self drawItems:h];
    [self drawInspector:w height:h];
    [self drawFooter:w height:h];

    if (renamingPath && !NSIsEmptyRect(renamingRect)) {
        CGFloat dx = LMReducedMotion() ? 0 : round(renameErrorSpring.value);
        NSRect box = NSOffsetRect(renamingRect, dx, 0);
        [inlineEditField setFrame:NSMakeRect(NSMinX(box) + 5, NSMinY(box) + 3, MAX(40, NSWidth(box) - 10), NSHeight(box) - 5)];
        [LMRawColor(p.controlBg) setFill];
        [[NSBezierPath bezierPathWithRoundedRect:box xRadius:5 yRadius:5] fill];
        NSColor *rStroke = LMRawColor(renameError ? p.critical : p.accentFocus);
        [rStroke setStroke];
        NSBezierPath *rPath = [NSBezierPath bezierPathWithRoundedRect:NSInsetRect(box, 0.75, 0.75) xRadius:5 yRadius:5];
        [rPath setLineWidth:LMStrokeFocus];
        [rPath stroke];
    }
}

// --- Mouse Handling ---

- (void)armDragForPath:(NSString *)path atPoint:(NSPoint)p
{
    [path retain];
    [dragCandidatePath release];
    dragCandidatePath = path;
    dragStart = p;
    dragArmed = (path != nil);
}

- (void)handleColumnMouseDown:(NSEvent *)event atPoint:(NSPoint)p
{
    FilesTab *tab = [self activeTab];
    CGFloat top = [self contentTop], startX = [self contentStartX];
    if (p.y >= top + [self columnBodyHeight]) return;
    CGFloat colW = [self columnWidth];
    CGFloat scrollX = tab ? tab->columnScrollX : 0;
    NSArray *colPaths = [self columnPaths];

    NSInteger colIdx = (NSInteger)floor((p.x - startX + scrollX) / colW);
    if (colIdx < 0 || colIdx >= (NSInteger)[colPaths count]) return;
    NSString *dirPath = [colPaths objectAtIndex:(NSUInteger)colIdx];
    if (p.y < top + 29) {
        [self navigate:dirPath record:YES];
        return;
    }

    NSArray *colNodes = [self nodesForColumnPath:dirPath atIndex:(NSUInteger)colIdx];
    CGFloat colOff = [self columnOffsetForPath:dirPath];
    CGFloat rowYStart = top + 32;
    NSInteger rowIdx = (NSInteger)floor((p.y - rowYStart + colOff) / 34.0);
    if (rowIdx < 0 || rowIdx >= (NSInteger)[colNodes count]) {
        if (![dirPath isEqual:resolveBrowsePath([self currentPath])]) {
            [self navigate:dirPath record:YES];
        } else {
            [self select:nil];
        }
        return;
    }

    FSNode *node = [[[colNodes objectAtIndex:(NSUInteger)rowIdx] retain] autorelease];
    NSString *nodePath = [[[node path] copy] autorelease];
    NSUInteger mods = [event modifierFlags];
    BOOL toggleMod = (mods & (NSCommandKeyMask | NSControlKeyMask)) != 0;
    BOOL extendMod = (mods & NSShiftKeyMask) != 0;
    BOOL inCurrentDir = [dirPath isEqual:resolveBrowsePath([self currentPath])];

    if (inCurrentDir && (toggleMod || extendMod)) {
        NSUInteger idx = [items indexOfObject:node];
        if (idx != NSNotFound) {
            [self selectNodeAtIndex:idx extend:extendMod toggle:toggleMod];
            return;
        }
    }

    if ([node isDirectory]) {
        if (toggleMod) {
            [self openNewTabAtPath:nodePath];
            return;
        }
        [self navigate:nodePath record:YES];
        [self armDragForPath:nodePath atPoint:p];
        return;
    }

    if (!inCurrentDir) {
        [self navigate:dirPath record:YES];
        for (FSNode *item in items) {
            if ([[item path] isEqual:nodePath]) { node = item; break; }
        }
    }
    [self select:node];
    if ([event clickCount] > 1) [self openSelected:self];
    else [self armDragForPath:nodePath atPoint:p];
}

- (void)mouseUp:(NSEvent *)event
{
    if (pressedSidebarKey) {
        NSString *pressed = [pressedSidebarKey autorelease];
        pressedSidebarKey = nil;
        [self setNeedsDisplay:YES];
        if ([pressed isEqual:@"connect"]) {
            NSPoint up = [self convertPoint:[event locationInWindow] fromView:nil];
            if ([pressed isEqual:[self sidebarRowKeyAt:up outPath:NULL]]) [self connectServer:self];
            return;
        }
        if ([pressed hasPrefix:@"eject:"]) {
            NSPoint up = [self convertPoint:[event locationInWindow] fromView:nil];
            if ([pressed isEqual:[self sidebarRowKeyAt:up outPath:NULL]]) [self ejectVolume:[pressed substringFromIndex:6]];
            return;
        }
    }
    if (resizingColumn) {
        resizingColumn = nil;
        [self saveList];
        return;
    }
    if (dragFavorite) {
        NSString *path = [dragFavorite autorelease]; dragFavorite = nil;
        NSPoint p = [self convertPoint:[event locationInWindow] fromView:nil];
        if (reordering && insertion != NSNotFound && insertion == [self favoriteSlotAt:p]) {
            NSUInteger old = [favoritePaths indexOfObject:path];
            [self moveFavorite:path to:insertion - (old < insertion)];
        } else if (!reordering && [[self sidebarPathAt:p] isEqual:path]) [self navigate:path record:YES];
        reordering = NO;
        [self setNeedsDisplay:YES];
        return;
    }
    if (dragArmed && pendingCollapse) {
        NSUInteger index = [[collection keys] indexOfObject:dragCandidatePath];
        if (index != NSNotFound) [self selectNodeAtIndex:index extend:NO toggle:NO];
    }
    dragArmed = pendingCollapse = NO;
}

- (void)mouseDown:(NSEvent *)event
{
    if (getenv("LUMEN_FILES_TEST")) NSLog(@"FilesPress: primary");
    pendingCollapse = NO;
    NSPoint p = [self convertPoint:[event locationInWindow] fromView:nil];
    CGFloat w = NSWidth([self bounds]), h = NSHeight([self bounds]);
    CGFloat top = [self contentTop], startX = [self contentStartX], bw = [self bodyWidth];
    FilesTab *tab = [self activeTab];
    dragArmed = NO;
    [dragCandidatePath release]; dragCandidatePath = nil;

    if (pathEditing) [self endPathEditAndFocusSelf:NO];
    if (renamingPath) [self endRenameAndFocusSelf:NO];
    [[self window] makeFirstResponder:self];

    // 1. Sidebar clicks
    if ([self pointInSidebar:p]) {
        NSString *path = nil;
        NSString *rowKey = [self sidebarRowKeyAt:p outPath:&path];
        if (!rowKey) return;
        [pressedSidebarKey release];
        pressedSidebarKey = [rowKey copy];
        [self setNeedsDisplay:YES];
        if (!path || [rowKey hasPrefix:@"eject:"]) {
            // Acts on release over the same control, like any button.
        } else if ([event modifierFlags] & (NSCommandKeyMask | NSControlKeyMask)) {
            [pressedSidebarKey release]; pressedSidebarKey = nil;
            [self openNewTabAtPath:path];
        } else if ([rowKey hasPrefix:@"fav:"] && [self favoriteSlotAt:p] != NSNotFound) {
            [dragFavorite release]; dragFavorite = [path copy];
            dragStart = p;
            reordering = NO;
        } else {
            [self navigate:path record:YES];
        }
        return;
    }

    // 2. Action bar background click
    if (p.y < top) return;

    // 3. Footer breadcrumb clicks
    if (p.y >= h - Footer) {
        BOOL rtl = LMViewIsRTL(self);
        NSRect footerBand = LMLogicalRect([self bounds],
            NSMakeRect([self navigationWidth], h - Footer, MAX(0, w - [self navigationWidth]), Footer), rtl);
        NSRect rootIconRect = LMLogicalRect(footerBand, NSMakeRect(NSMinX(footerBand) + 12, h - Footer + 2, 26, Footer - 4), rtl);
        if (NSPointInRect(p, rootIconRect)) {
            [self navigate:([self inRecents] ? FilesRecents : documentsRoot()) record:YES];
            return;
        }
        if ([FilesActivity shared]->registration && NSPointInRect(p, transferStatusRect)) {
            [self showActivity:self];
            return;
        }
        if (NSPointInRect(p, unreadableRect)) { [self showUnreadable:self]; return; }
        NSArray *segs = [self breadcrumbSegmentsForWidth:w height:h];
        for (NSDictionary *seg in segs) {
            if ([[seg objectForKey:@"ellipsis"] boolValue]) continue;
            NSRect r = [[seg objectForKey:@"rect"] rectValue];
            if (NSPointInRect(p, r)) {
                NSString *target = [seg objectForKey:@"path"];
                if ([event modifierFlags] & (NSCommandKeyMask | NSControlKeyMask)) [self openNewTabAtPath:target];
                else [self navigate:target record:YES];
                return;
            }
        }
        return;
    }

    // 4. Inspector background double-click
    NSRect inspRect = LMLogicalRect([self bounds], NSMakeRect(w - [self inspectorWidth], top, [self inspectorWidth], h - top - Footer), LMViewIsRTL(self));
    if ([self inspectorWidth] > 0 && NSPointInRect(p, inspRect)) {
        if ([[collection selectedKeys] count] <= 1 && [event clickCount] > 1) {
            [self openSelected:self];
        }
        return;
    }

    // 5. Main content area clicks
    if (p.x < startX || p.x >= startX + bw) return;
    FilesViewMode vm = tab ? tab->viewMode : ViewList;
    if (vm == ViewColumns) {
        [self handleColumnMouseDown:event atPoint:p];
        return;
    }

    // List header click -> sort or column divider resize
    if (vm == ViewList && p.y >= top && p.y < top + 34) {
        if ([self inRecents]) return;
        [self layoutList];
        for (NSString *key in [listColumns visibleKeys]) {
            CGFloat edge = [listColumns originForKey:key] + [listColumns columnWidth:key];
            if (edge >= [listColumns pinnedWidth] && fabs(p.x - startX - edge) <= LMSizeDividerHit / 2) {
                if (![key isEqual:@"name"]) [listColumns setWidth:[listColumns pinnedWidth] forKey:@"name"];
                resizingColumn = key;
                resizeWidth = [listColumns columnWidth:key];
                resizeX = p.x;
                return;
            }
        }
        NSString *key = [self listKeyAt:p.x];
        if (key) [self applySortKey:[listKeys() indexOfObject:key] toggleIfSame:YES];
        return;
    }

    if (p.y >= top + (vm == ViewGrid ? 1 : 34) && p.y < h - Footer) {
        NSUInteger mods = [event modifierFlags];
        BOOL toggleMod = (mods & (NSCommandKeyMask | NSControlKeyMask)) != 0;
        BOOL extendMod = (mods & NSShiftKeyMask) != 0;
        NSUInteger i = [self itemAtPoint:p];
        if (i != NSNotFound) {
            FSNode *node = [[[items objectAtIndex:i] retain] autorelease];
            NSString *nodePath = [[[node path] copy] autorelease];
            if (toggleMod || extendMod) {
                [self selectNodeAtIndex:i extend:extendMod toggle:toggleMod];
                return;
            }
            if ([event clickCount] > 1) {
                [self select:node];
                [self openSelected:self];
                return;
            }
            // Keep multi-selection intact if beginning a drag on an already-selected item.
            if (![self isNodeSelected:node] || [[collection selectedKeys] count] <= 1) {
                [self select:node];
            }
            pendingCollapse = [[collection selectedKeys] count] > 1;
            [self armDragForPath:nodePath atPoint:p];
            return;
        }
        [self select:nil];
    }
}

- (void)runContextCommand:(NSMenuItem *)item
{
    NSDictionary *binding = [item representedObject];
    if (![[binding objectForKey:@"directory"] isEqual:[self currentPath]] ||
        ![[binding objectForKey:@"selection"] isEqual:[collection selectedKeys]]) {
        [self showStatus:@"The selection changed. Open the menu again."];
        return;
    }
    SEL action = NSSelectorFromString([binding objectForKey:@"action"]);
    [self performSelector:action withObject:self];
}

- (void)addContextItemTo:(NSMenu *)list title:(NSString *)title shortcut:(NSString *)shortcut
                  action:(SEL)action enabled:(BOOL)enabled checked:(BOOL)checked destructive:(BOOL)destructive
{
    (void)destructive;
    NSString *key = [shortcut hasPrefix:@"Ctrl+"] ? [[shortcut componentsSeparatedByString:@"+"] lastObject] : @"";
    if ([shortcut rangeOfString:@"Shift"].location == NSNotFound) key = [key lowercaseString];
    NSMenuItem *item = (id)[list addItemWithTitle:title action:@selector(runContextCommand:) keyEquivalent:key];
    [item setTarget:self];
    [item setEnabled:enabled];
    [item setState:checked ? NSOnState : NSOffState];
    [item setRepresentedObject:[NSDictionary dictionaryWithObjectsAndKeys:[self currentPath],@"directory",
        [[[collection selectedKeys] copy] autorelease],@"selection",NSStringFromSelector(action),@"action",nil]];
}

- (void)addContextSeparatorTo:(NSMenu *)list { [list addItem:[NSMenuItem separatorItem]]; }

- (NSMenu *)locationContextMenu
{
    NSMenu *entries = [[[NSMenu alloc] initWithTitle:@"Location"] autorelease];
    [entries setAutoenablesItems:NO];
    [contextTargetPath release];
    contextTargetPath = [[self currentPath] copy];
    if (getenv("LUMEN_FILES_TEST")) NSLog(@"FilesContextMenu: open");
    [self addContextItemTo:entries title:@"Edit Path…" shortcut:@"Ctrl+L" action:@selector(beginPathEdit:) enabled:YES checked:NO destructive:NO];
    if (![self inRecents]) [self addContextItemTo:entries title:@"Copy Folder Path" shortcut:@"Ctrl+Shift+C" action:@selector(copyContextPath:) enabled:YES checked:NO destructive:NO];
    if (![self inRecents] && ![self isBrowsingArchive] && !isTrashDirectory([self currentPath])) {
        [self addContextItemTo:entries title:(historyActive ? @"Exit File History" : @"Browse Earlier Versions…")
                      shortcut:@"Ctrl+Y" action:@selector(toggleHistoryMode:) enabled:YES checked:historyActive destructive:NO];
    }
    [self addContextSeparatorTo:entries];
    [self addContextItemTo:entries title:@"Refresh" shortcut:@"Ctrl+R" action:@selector(reloadFolder:) enabled:YES checked:NO destructive:NO];
    return entries;
}

- (void)contextNewTabAtIndex:(NSMenuItem *)sender
{
    NSUInteger idx = (NSUInteger)[sender tag];
    NSString *path = (idx < [tabs count]) ? ((FilesTab *)[tabs objectAtIndex:idx])->currentPath : [self currentPath];
    [self openNewTabAtPath:path];
}
- (void)contextMoveTabLeft:(NSMenuItem *)sender
{
    NSUInteger idx = (NSUInteger)[sender tag];
    if (idx > 0 && idx < [tabs count]) [self moveTabFromIndex:idx toIndex:idx - 1];
}
- (void)contextMoveTabRight:(NSMenuItem *)sender
{
    NSUInteger idx = (NSUInteger)[sender tag];
    if (idx + 1 < [tabs count]) [self moveTabFromIndex:idx toIndex:idx + 1];
}
- (void)contextDetachTab:(NSMenuItem *)sender
{
    NSUInteger idx = (NSUInteger)[sender tag];
    if (idx < [tabs count]) [self detachTabAtIndex:idx];
}
- (void)contextCloseTab:(NSMenuItem *)sender
{
    NSUInteger idx = (NSUInteger)[sender tag];
    if (idx < [tabs count]) [self closeTabAtIndex:idx];
}

- (NSMenu *)tabContextMenuForIndex:(NSUInteger)idx
{
    if (idx >= [tabs count]) return nil;
    NSMenu *entries = [[[NSMenu alloc] initWithTitle:@"Tab"] autorelease];
    [entries setAutoenablesItems:NO];
    [contextTargetPath release];
    contextTargetPath = [((FilesTab *)[tabs objectAtIndex:idx])->currentPath copy];
    if (getenv("LUMEN_FILES_TEST")) NSLog(@"FilesContextMenu: open");
    NSMenuItem *newItem = [entries addItemWithTitle:@"New Tab" action:@selector(contextNewTabAtIndex:) keyEquivalent:@""];
    [newItem setTarget:self]; [newItem setTag:(NSInteger)idx]; [newItem setEnabled:YES];
    [self addContextSeparatorTo:entries];
    [self addContextItemTo:entries title:@"Open Beside" shortcut:@"" action:@selector(openContextBeside:) enabled:YES checked:NO destructive:NO];
    NSMenuItem *leftItem = [entries addItemWithTitle:@"Move Tab Left" action:@selector(contextMoveTabLeft:) keyEquivalent:@""];
    [leftItem setTarget:self]; [leftItem setTag:(NSInteger)idx]; [leftItem setEnabled:(idx > 0)];
    NSMenuItem *rightItem = [entries addItemWithTitle:@"Move Tab Right" action:@selector(contextMoveTabRight:) keyEquivalent:@""];
    [rightItem setTarget:self]; [rightItem setTag:(NSInteger)idx]; [rightItem setEnabled:(idx + 1 < [tabs count])];
    NSMenuItem *detachItem = [entries addItemWithTitle:@"Move Tab to New Window" action:@selector(contextDetachTab:) keyEquivalent:@""];
    [detachItem setTarget:self]; [detachItem setTag:(NSInteger)idx]; [detachItem setEnabled:([tabs count] > 1)];
    [self addContextSeparatorTo:entries];
    NSMenuItem *closeItem = [entries addItemWithTitle:@"Close Tab" action:@selector(contextCloseTab:) keyEquivalent:@""];
    [closeItem setTarget:self]; [closeItem setTag:(NSInteger)idx]; [closeItem setEnabled:([tabs count] > 1)];
    return entries;
}

- (NSMenu *)menuForEvent:(NSEvent *)event { return [self lumenContextMenuForEvent:event]; }
- (NSRect)lumenContextMenuAnchor
{
    return [self lumenAccessibilityFrameAtIndex:[collection focusIndex]];
}

- (NSMenu *)lumenContextMenuForEvent:(NSEvent *)event
{
    BOOL keyboard = [event type] == NSKeyDown;
    if (keyboard) [self revealFocus];
    NSRect focusRect = [self lumenAccessibilityFrameAtIndex:[collection focusIndex]];
    NSPoint p = keyboard ? NSMakePoint(NSMidX(focusRect),NSMidY(focusRect)) :
        [self convertPoint:[event locationInWindow] fromView:nil];
    CGFloat top = [self contentTop], startX = [self contentStartX], bw = [self bodyWidth];
    if (keyboard && NSIsEmptyRect(focusRect)) p = NSMakePoint(startX + 1, top + 36);
    CGFloat w = NSWidth([self bounds]), h = NSHeight([self bounds]);
    FilesTab *tab = [self activeTab];
    FilesViewMode vm = tab ? tab->viewMode : ViewList;

    if (pathEditing) [self endPathEditAndFocusSelf:NO];
    if (renamingPath) [self endRenameAndFocusSelf:NO];
    [[self window] makeFirstResponder:self];

    [contextTargetPath release];
    contextTargetPath = nil;

    if (![self inRecents] && !keyboard && vm == ViewList && p.x >= startX && p.x < startX + bw && p.y >= top && p.y < top + 34) {
        [self layoutList];
        return [self listMenuFor:[self listKeyAt:p.x] ?: @"name"];
    }
    NSMenu *entries = [[[NSMenu alloc] initWithTitle:@"Files"] autorelease];
    [entries setAutoenablesItems:NO];
    if (getenv("LUMEN_FILES_TEST")) NSLog(@"FilesContextMenu: open");
    if ([self pointInSidebar:p]) {
        NSString *path = [self sidebarPathAt:p];
        if (path) {
            contextTargetPath = [path copy];
            [self addContextItemTo:entries title:@"Open" shortcut:@"" action:@selector(openContextPath:) enabled:YES checked:NO destructive:NO];
            [self addContextItemTo:entries title:@"Open in New Tab" shortcut:@"" action:@selector(openContextPathInNewTab:) enabled:YES checked:NO destructive:NO];
            [self addContextItemTo:entries title:@"Open Beside" shortcut:@"" action:@selector(openContextBeside:) enabled:YES checked:NO destructive:NO];
            // A sidebar entry takes the same folder commands as a folder in
            // the list, without first opening it.
            if (isTrashDirectory(path)) {
                [self addContextSeparatorTo:entries];
                [self addContextItemTo:entries title:@"Empty Trash…" shortcut:@"" action:@selector(emptyContextTrash:)
                    enabled:[self trashHoldsAnything:path] checked:NO destructive:NO];
            } else if (![path isEqual:FilesRecents]) {
                NSString *real = LMFSReal(path);
                BOOL folder = NO;
                BOOL exists = LMFSExists(real, &folder) && folder;
                [self addContextSeparatorTo:entries];
                [self addContextItemTo:entries title:@"Copy" shortcut:@"" action:@selector(copyContextItem:) enabled:exists checked:NO destructive:NO];
                [self addContextItemTo:entries title:@"Paste Into Folder" shortcut:@"" action:@selector(pasteIntoContextDir:)
                    enabled:exists && [self hasClipboardFiles] && isInsideRoot(real) &&
                        [[LMFSNode nodeWithPath:real] isWritable]
                    checked:NO destructive:NO];
                [self addContextItemTo:entries title:@"Copy Path" shortcut:@"" action:@selector(copyContextPath:) enabled:YES checked:NO destructive:NO];
                [self addContextSeparatorTo:entries];
            }
            NSString *dockP = [self dockPinnableFolderPath:path];
            if (dockP) {
                BOOL dockPinned = lumenIsFolderPinnedToDock(dockP);
                [self addContextItemTo:entries title:(dockPinned ? @"Unpin from Dock" : @"Pin to Dock")
                              shortcut:@"" action:@selector(toggleContextPinDock:) enabled:YES checked:NO destructive:NO];
            }
            if ([self keepableDesktopPath:path]) {
                [self addContextItemTo:entries title:@"Keep on Desktop" shortcut:@""
                                action:@selector(keepContextOnDesktop:) enabled:YES checked:NO destructive:NO];
            }
            NSString *volume = volumeName(path);
            if ([[[volumeRoots objectForKey:volume] objectForKey:@"path"] isEqual:path]) {
                [self addContextSeparatorTo:entries];
                [self addContextItemTo:entries title:networkVolume(volume) ? @"Disconnect" : @"Eject" shortcut:@"" action:@selector(ejectContextVolume:)
                    enabled:![ejecting objectForKey:volume] checked:NO destructive:NO];
                if (!networkVolume(volume) && !volumeImage(volume)) {
                    [self addContextItemTo:entries title:@"Create Disk Image…" shortcut:@"" action:@selector(createContextDiskImage:)
                        enabled:![FilesActivity shared]->registration checked:NO destructive:NO];
                    [self addContextItemTo:entries title:@"Format…" shortcut:@"" action:@selector(formatContextDrive:)
                        enabled:installedSession() && ![FilesActivity shared]->registration checked:NO destructive:NO];
                }
            }
            [self addContextSeparatorTo:entries];
            NSUInteger i = [favoritePaths indexOfObject:path];
            if (i != NSNotFound) {
                [self addContextItemTo:entries title:@"Move Favorite Up" shortcut:@"" action:@selector(raiseFavorite:) enabled:i>0 checked:NO destructive:NO];
                [self addContextItemTo:entries title:@"Move Favorite Down" shortcut:@"" action:@selector(lowerFavorite:) enabled:i+1<[favoritePaths count] checked:NO destructive:NO];
                [self addContextItemTo:entries title:@"Remove from Favorites" shortcut:@"" action:@selector(removeFavorite:) enabled:YES checked:NO destructive:NO];
                [self addContextSeparatorTo:entries];
            }
        }
        [self addContextItemTo:entries title:@"Restore Default Favorites" shortcut:@"" action:@selector(restoreFavorites:) enabled:YES checked:NO destructive:NO];
        return entries;
    }
    // Footer breadcrumb context menu
    if (p.y >= h - Footer && ![self pointInSidebar:p]) {
        if ([self inRecents]) return [self locationContextMenu];
        NSString *segPath = nil;
        for (NSDictionary *seg in [self breadcrumbSegmentsForWidth:w height:h]) {
            if ([[seg objectForKey:@"ellipsis"] boolValue]) continue;
            if (NSPointInRect(p, [[seg objectForKey:@"rect"] rectValue])) {
                segPath = [seg objectForKey:@"path"];
                break;
            }
        }
        NSString *target = segPath ?: [self currentPath];
        contextTargetPath = [target copy];
        if (segPath) [self addContextItemTo:entries title:@"Open in New Tab" shortcut:@"" action:@selector(openContextPathInNewTab:) enabled:YES checked:NO destructive:NO];
        [self addContextItemTo:entries title:@"Copy Path" shortcut:@"Ctrl+Shift+C" action:@selector(copyContextPath:) enabled:YES checked:NO destructive:NO];
        [self addContextItemTo:entries title:@"Edit Path…" shortcut:@"Ctrl+L" action:@selector(beginPathEdit:) enabled:YES checked:NO destructive:NO];
        return entries;
    }

    // Action bar context menu
    if (p.y >= [self workTop] && p.y < top) {
        return [self locationContextMenu];
    }

    // Main content area hit test
    if (p.x < startX || p.x >= startX + bw || p.y < top || p.y >= h - Footer) return nil;

    FSNode *hitNode = nil;
    if (vm == ViewColumns) {
        CGFloat colW = [self columnWidth];
        CGFloat scrollX = tab ? tab->columnScrollX : 0;
        NSArray *colPaths = [self columnPaths];
        NSInteger colIdx = (NSInteger)floor((p.x - startX + scrollX) / colW);
        if (colIdx >= 0 && colIdx < (NSInteger)[colPaths count]) {
            NSString *colDir = [colPaths objectAtIndex:(NSUInteger)colIdx];
            if (p.y >= top + 32) {
                NSArray *colNodes = [self nodesForColumnPath:colDir atIndex:(NSUInteger)colIdx];
                CGFloat colOff = [self columnOffsetForPath:colDir];
                NSInteger rowIdx = (NSInteger)floor((p.y - (top + 32) + colOff) / 34.0);
                if (rowIdx >= 0 && rowIdx < (NSInteger)[colNodes count]) {
                    hitNode = [colNodes objectAtIndex:(NSUInteger)rowIdx];
                    if (![colDir isEqual:resolveBrowsePath([self currentPath])]) {
                        [self navigate:colDir record:YES];
                        NSString *hp = resolveBrowsePath([hitNode path]);
                        for (FSNode *n in items) {
                            if ([resolveBrowsePath([n path]) isEqual:hp]) { hitNode = n; break; }
                        }
                    }
                }
            }
        }
    } else if (p.y >= top + (vm == ViewGrid ? 1 : 34)) {
        NSUInteger i = [self itemAtPoint:p];
        if (i != NSNotFound) hitNode = [items objectAtIndex:i];
    }

    BOOL canPaste = [self hasClipboardFiles];
    BOOL inTrash = isTrashDirectory([self currentPath]);
    BOOL inArchive = [self isBrowsingArchive];

    if (hitNode) {
        NSUInteger index = [[collection keys] indexOfObject:[hitNode path]];
        if (index == NSNotFound) return nil;
        [collection contextIndex:index];
        [self syncSelection];
        NSArray *sel = [self selectedNodes];
        NSUInteger selCount = [sel count];
        BOOL single = (selCount == 1);
        FSNode *lead = single ? [sel objectAtIndex:0] : nil;
        BOOL singleDir = lead && [lead isDirectory];
        BOOL singleArchive = lead && [lead isArchive];
        NSArray *compressible = [self compressibleSelectedPaths];
        NSArray *extractableArcs = [self extractableSelectedArchiveFiles];
        BOOL anyModifiable = NO;
        for (FSNode *n in sel) {
            if (![n isLink] && !isProtectedItemPath([n path])) { anyModifiable = YES; break; }
        }
        BOOL canRename = single && !inTrash && !inArchive && lead && ![lead isLink] && !isProtectedItemPath([lead path]) &&
            [[LMFSNode nodeWithPath:[[lead path] stringByDeletingLastPathComponent]] isWritable];

        if ([self isBrowsingHistory]) {
            BOOL canCmp = [self canCompareSelectedWithCurrent];
            BOOL canRest = [[self restorableHistoryItems] count] > 0;
            [self addContextItemTo:entries title:(singleDir ? @"Open" : @"Quick Look") shortcut:(singleDir ? @"Enter" : @"Space")
                            action:@selector(openSelected:) enabled:single checked:NO destructive:NO];
            [self addContextItemTo:entries title:@"Compare with Current…" shortcut:@""
                            action:@selector(compareSelectedWithCurrent:) enabled:canCmp checked:NO destructive:NO];
            [self addContextSeparatorTo:entries];
            [self addContextItemTo:entries title:(selCount > 1 ? @"Restore Selected" : @"Restore") shortcut:@""
                            action:@selector(restoreHistoryDefault:) enabled:canRest checked:NO destructive:NO];
            [self addContextItemTo:entries title:@"Restore a Copy" shortcut:@""
                            action:@selector(restoreHistoryCopy:) enabled:canRest checked:NO destructive:NO];
            [self addContextItemTo:entries title:@"Restore to Folder…" shortcut:@""
                            action:@selector(restoreHistoryToFolder:) enabled:canRest checked:NO destructive:NO];
            [self addContextSeparatorTo:entries];
            [self addContextItemTo:entries title:@"Copy" shortcut:@"Ctrl+C" action:@selector(copy:) enabled:(selCount > 0) checked:NO destructive:NO];
            [self addContextItemTo:entries title:(selCount > 1 ? @"Copy Paths" : @"Copy Path") shortcut:@"Ctrl+Shift+C" action:@selector(copyPath:) enabled:(selCount > 0) checked:NO destructive:NO];
            return entries;
        }

        BOOL audioBatch = !inTrash && filesAreBatchAudioNodes(sel);
        if (single || audioBatch) {
            NSString *openTitle = audioBatch ? [NSString stringWithFormat:@"Open %lu Items", (unsigned long)selCount]
                : (singleArchive ? @"Browse Archive" : single && [self opensDiskImage:lead] ? @"Open Image" : ((inArchive && !singleDir) ? @"Quick Look" : @"Open"));
            [self addContextItemTo:entries title:openTitle shortcut:(inArchive && !singleDir) ? @"Space" : @"Enter"
                            action:@selector(openSelected:) enabled:YES checked:NO destructive:NO];
            if (!singleDir && !inArchive) {
                NSMenu *openWith = [self openWithSubmenuForNodes:sel];
                if (openWith) {
                    NSMenuItem *owItem = [entries addItemWithTitle:@"Open With" action:NULL keyEquivalent:@""];
                    [owItem setSubmenu:openWith];
                    [owItem setEnabled:YES];
                }
            }
        }
        if (single) {
            if (singleDir || singleArchive) {
                contextTargetPath = [(singleArchive ? LMArchiveVirtualRootPath([lead path]) : [lead path]) copy];
                [self addContextItemTo:entries title:@"Open in New Tab" shortcut:@"" action:@selector(openContextPathInNewTab:) enabled:YES checked:NO destructive:NO];
            }
            if ([self inRecents])
                [self addContextItemTo:entries title:@"Reveal in Folder" shortcut:@"Alt+Up" action:@selector(revealRecent:) enabled:YES checked:NO destructive:NO];
            [self addContextItemTo:entries title:@"Open Beside" shortcut:@"" action:@selector(openBeside:) enabled:YES checked:NO destructive:NO];
            if (!(inArchive && !singleDir)) {
                [self addContextItemTo:entries title:@"Quick Look" shortcut:@"Space" action:@selector(toggleQuickLook:) enabled:YES checked:NO destructive:NO];
            }
            if (!inArchive && lead && ![lead isDirectory] && ![lead isLink] && !driveRoot([lead path]) &&
                (isImageExtension(extension(lead)) || isTextExtension(extension(lead)))) {
                [self addContextItemTo:entries title:@"Print…" shortcut:@"Ctrl+P" action:@selector(printSelected:) enabled:YES checked:NO destructive:NO];
            }
        }
        if (single || audioBatch) [self addContextSeparatorTo:entries];

        if ([self inRecents]) {
            [self addContextItemTo:entries title:@"Copy" shortcut:@"Ctrl+C" action:@selector(copy:) enabled:YES checked:NO destructive:NO];
            [self addContextItemTo:entries title:(single ? @"Copy Path" : @"Copy Paths") shortcut:@"Ctrl+Shift+C" action:@selector(copyPath:) enabled:YES checked:NO destructive:NO];
            [self addContextSeparatorTo:entries];
            [self addContextItemTo:entries title:@"Remove from Recents" shortcut:@"" action:@selector(forgetRecents:) enabled:YES checked:NO destructive:NO];
            return entries;
        }
        if (inArchive) {
            NSString *extTitle = (selCount > 1)
                ? [NSString stringWithFormat:@"Extract %lu Items", (unsigned long)selCount]
                : @"Extract Selected";
            [self addContextItemTo:entries title:extTitle shortcut:@"Ctrl+U" action:@selector(extractSelectedFromCurrentArchive:) enabled:YES checked:NO destructive:NO];
            [self addContextItemTo:entries title:@"Extract Selected to Folder…" shortcut:@"Ctrl+Shift+U" action:@selector(presentExtractSelectedDestinationSheet:) enabled:YES checked:NO destructive:NO];
            [self addContextSeparatorTo:entries];
            [self addContextItemTo:entries title:@"Copy" shortcut:@"Ctrl+C" action:@selector(copy:) enabled:(selCount > 0) checked:NO destructive:NO];
            [self addContextItemTo:entries title:(selCount > 1 ? @"Copy Paths" : @"Copy Path") shortcut:@"Ctrl+Shift+C" action:@selector(copyPath:) enabled:(selCount > 0) checked:NO destructive:NO];
            return entries;
        }

        [self addContextItemTo:entries title:@"Cut" shortcut:@"Ctrl+X" action:@selector(cut:) enabled:anyModifiable checked:NO destructive:NO];
        [self addContextItemTo:entries title:@"Copy" shortcut:@"Ctrl+C" action:@selector(copy:) enabled:(selCount > 0) checked:NO destructive:NO];
        if (singleDir && canPaste) {
            if (!contextTargetPath) contextTargetPath = [[lead path] copy];
            [self addContextItemTo:entries title:@"Paste Into Folder" shortcut:@"" action:@selector(pasteIntoContextDir:) enabled:YES checked:NO destructive:NO];
        }
        if (!inTrash) {
            [self addContextItemTo:entries title:@"Duplicate" shortcut:@"Ctrl+Shift+D" action:@selector(duplicateSelected:) enabled:anyModifiable checked:NO destructive:NO];
        }
        [self addContextItemTo:entries title:(selCount > 1 ? @"Copy Paths" : @"Copy Path") shortcut:@"Ctrl+Shift+C" action:@selector(copyPath:) enabled:(selCount > 0) checked:NO destructive:NO];

        if ([extractableArcs count] > 0) {
            [self addContextSeparatorTo:entries];
            NSString *extHereTitle = ([extractableArcs count] > 1)
                ? [NSString stringWithFormat:@"Extract %lu Archives Here", (unsigned long)[extractableArcs count]]
                : @"Extract Here";
            [self addContextItemTo:entries title:extHereTitle shortcut:@"Ctrl+U" action:@selector(extractSelectedHere:) enabled:YES checked:NO destructive:NO];
            [self addContextItemTo:entries title:@"Extract to Folder…" shortcut:@"Ctrl+Shift+U" action:@selector(presentExtractDestinationSheet:) enabled:YES checked:NO destructive:NO];
            if ([compressible count] > 0) {
                [self addContextItemTo:entries title:@"Create Archive…" shortcut:@"Ctrl+Shift+M" action:@selector(presentCreateArchiveSheet:) enabled:YES checked:NO destructive:NO];
            }
        } else if ([compressible count] > 0) {
            [self addContextSeparatorTo:entries];
            NSString *compTitle = (selCount == 1)
                ? [NSString stringWithFormat:@"Compress “%@”", [lead name]]
                : [NSString stringWithFormat:@"Compress %lu Items", (unsigned long)selCount];
            [self addContextItemTo:entries title:compTitle shortcut:@"Ctrl+M" action:@selector(compressSelected:) enabled:YES checked:NO destructive:NO];
            [self addContextItemTo:entries title:@"Create Archive…" shortcut:@"Ctrl+Shift+M" action:@selector(presentCreateArchiveSheet:) enabled:YES checked:NO destructive:NO];
        }

        if ([self selectedDiskImage]) {
            [self addContextSeparatorTo:entries];
            // Enter belongs to another app here, so keep this way in.
            if (![self opensDiskImage:lead])
                [self addContextItemTo:entries title:@"Open Image" shortcut:@"" action:@selector(openSelectedImage:) enabled:YES checked:NO destructive:NO];
            [self addContextItemTo:entries title:@"Write Image to Drive…" shortcut:@"" action:@selector(writeSelectedImage:)
                enabled:[self writableDiskImage] && ![FilesActivity shared]->registration checked:NO destructive:NO];
        }

        if (single) {
            [self addContextSeparatorTo:entries];
            [self addContextItemTo:entries title:@"Rename…" shortcut:@"F2" action:@selector(beginRenameSelected:) enabled:canRename checked:NO destructive:NO];
            NSString *pinP = [self pinnableFolderPath];
            if (pinP && singleDir && !inTrash) {
                BOOL pinned = [favoritePaths containsObject:pinP];
                [self addContextItemTo:entries title:(pinned ? @"Remove from Favorites" : @"Add to Favorites")
                              shortcut:@"Ctrl+D" action:@selector(togglePinFavorite:) enabled:YES checked:NO destructive:NO];
            }
            if (singleDir && !inTrash && !inArchive) {
                contextTargetPath = [[lead path] copy];
                [self addContextItemTo:entries title:@"Browse Earlier Versions…" shortcut:@""
                              action:@selector(browseEarlierVersionsContext:) enabled:YES checked:NO destructive:NO];
            }
            NSString *dockP = [self dockPinnableFolderPath:(lead ? [lead path] : nil)];
            if (dockP && singleDir && !inTrash) {
                BOOL dockPinned = lumenIsFolderPinnedToDock(dockP);
                [self addContextItemTo:entries title:(dockPinned ? @"Unpin from Dock" : @"Pin to Dock")
                              shortcut:@"" action:@selector(toggleContextPinDock:) enabled:YES checked:NO destructive:NO];
            }
            if (lead && !inTrash && [self keepableDesktopPath:[lead path]]) {
                if (!contextTargetPath) contextTargetPath = [[lead path] copy];
                [self addContextItemTo:entries title:@"Keep on Desktop" shortcut:@""
                                action:@selector(keepContextOnDesktop:) enabled:YES checked:NO destructive:NO];
            }
        }

        [self addContextSeparatorTo:entries];
        if (single && !inTrash && !inArchive && LMNotesAvailable()) {
            [self addContextItemTo:entries title:@"Send to Notes" shortcut:@"" action:@selector(sendToNotes:)
                           enabled:[self notesReference] != nil checked:NO destructive:NO];
        }
        if (!inTrash && selCount > 0 && continuityBaseDir()) {
            NSMenuItem *sendRoot = [entries addItemWithTitle:@"Send to Phone" action:NULL keyEquivalent:@""];
            [sendRoot setSubmenu:[self phoneMenu]];
            [sendRoot setEnabled:YES];
            [self addContextSeparatorTo:entries];
        }
        BOOL castRequireVideo = NO;
        if (single && !inTrash && !inArchive && lead && ![lead isDirectory] && ![lead isLink] &&
            filesIsCastableExtension(extension(lead), &castRequireVideo, NULL) && LMCastRuntimeDir() != nil) {
            NSMenu *castMenu = [[[NSMenu alloc] initWithTitle:@"Cast to Device"] autorelease];
            LMCastPopulateMenu(castMenu, castRequireVideo, self,
                               @selector(castSelectedToDevice:),
                               @selector(stopCastingFromFiles:),
                               @selector(openCastingSettingsFromFiles:));
            NSMenuItem *castRoot = [entries addItemWithTitle:@"Cast to Device" action:NULL keyEquivalent:@""];
            [castRoot setSubmenu:castMenu];
            [castRoot setEnabled:YES];
            [self addContextSeparatorTo:entries];
        }
        if (inTrash) {
            [self addContextItemTo:entries title:@"Restore from Trash" shortcut:@"" action:@selector(restoreSelectedFromTrash:) enabled:anyModifiable checked:NO destructive:NO];
        } else {
            [self addContextItemTo:entries title:@"Move to Trash" shortcut:@"Del" action:@selector(trashSelected:) enabled:anyModifiable checked:NO destructive:NO];
        }
        [self addContextItemTo:entries title:@"Delete Permanently…" shortcut:@"Shift+Del" action:@selector(deleteSelectedPermanently:) enabled:anyModifiable checked:NO destructive:NO];
    } else {
        [self select:nil];
        if ([self inRecents]) return [self locationContextMenu];
        if (historyActive) {
            [self addContextItemTo:entries title:@"Changed Here" shortcut:@"" action:@selector(toggleHistoryChangedHere:) enabled:YES checked:historyChangedHereOnly destructive:NO];
            [self addContextItemTo:entries title:@"Show Removed" shortcut:@"" action:@selector(toggleHistoryShowRemoved:) enabled:YES checked:historyShowRemoved destructive:NO];
            [self addContextItemTo:entries title:@"Exit File History" shortcut:@"Ctrl+Y" action:@selector(toggleHistoryMode:) enabled:YES checked:NO destructive:NO];
        } else if (inArchive) {
            [self addContextItemTo:entries title:@"Extract All" shortcut:@"" action:@selector(extractAllFromCurrentArchive:) enabled:YES checked:NO destructive:NO];
            [self addContextItemTo:entries title:@"Extract to Folder…" shortcut:@"" action:@selector(presentExtractDestinationSheet:) enabled:YES checked:NO destructive:NO];
        } else {
            BOOL writableDir = [[LMFSNode nodeWithPath:[self currentPath]] isWritable];
            if (!inTrash) {
                [self addContextItemTo:entries title:@"New Folder" shortcut:@"Ctrl+Shift+N" action:@selector(createNewFolder:) enabled:writableDir checked:NO destructive:NO];
                [self addContextItemTo:entries title:@"Paste" shortcut:@"Ctrl+V" action:@selector(paste:) enabled:(canPaste && writableDir) checked:NO destructive:NO];
                [self addContextSeparatorTo:entries];
                [self addContextItemTo:entries title:@"Browse Earlier Versions…" shortcut:@"Ctrl+Y"
                              action:@selector(toggleHistoryMode:) enabled:YES checked:NO destructive:NO];
            } else {
                [self addContextItemTo:entries title:@"Empty Trash…" shortcut:@"" action:@selector(emptyTrash:) enabled:[self trashHoldsAnything:[self currentPath]] checked:NO destructive:NO];
            }
            if ([LMFSNode stateOfFolder:resolveBrowsePath([self currentPath])].unreadable)
                [self addContextItemTo:entries title:@"Show Items with Unreadable Names…" shortcut:@"" action:@selector(showUnreadable:) enabled:writableDir checked:NO destructive:NO];
        }
        [self addContextSeparatorTo:entries];
        [self addContextItemTo:entries title:@"Refresh" shortcut:@"Ctrl+R" action:@selector(reloadFolder:) enabled:YES checked:NO destructive:NO];
        [self addContextItemTo:entries title:@"Select All" shortcut:@"Ctrl+A" action:@selector(selectAll:) enabled:([items count] > 0) checked:NO destructive:NO];
        contextTargetPath = [[self currentPath] copy];
        [self addContextItemTo:entries title:@"Copy Folder Path" shortcut:@"Ctrl+Shift+C" action:@selector(copyContextPath:) enabled:YES checked:NO destructive:NO];
        [self addContextItemTo:entries title:@"Edit Path…" shortcut:@"Ctrl+L" action:@selector(beginPathEdit:) enabled:YES checked:NO destructive:NO];
        [self addContextSeparatorTo:entries];
        [self addContextItemTo:entries title:@"Show Hidden Files" shortcut:@"Ctrl+H" action:@selector(toggleHiddenFiles:) enabled:YES checked:showHidden destructive:NO];
        [self addContextItemTo:entries title:@"Show Icon Previews" shortcut:@"" action:@selector(toggleIconPreviews:) enabled:YES checked:showIconPreviews destructive:NO];
    }

    return entries;
}

- (void)otherMouseDown:(NSEvent *)event
{
    // Middle-click: open folder/sidebar/breadcrumb in new tab
    if ([event buttonNumber] != 2) { [super otherMouseDown:event]; return; }
    NSPoint p = [self convertPoint:[event locationInWindow] fromView:nil];
    CGFloat w = NSWidth([self bounds]), h = NSHeight([self bounds]);
    CGFloat top = [self contentTop], startX = [self contentStartX], bw = [self bodyWidth];

    if ([self pointInSidebar:p]) {
        NSString *path = [self sidebarPathAt:p];
        if (path) [self openNewTabAtPath:path];
        return;
    }
    if (p.y >= h - Footer) {
        for (NSDictionary *seg in [self breadcrumbSegmentsForWidth:w height:h]) {
            if (![[seg objectForKey:@"ellipsis"] boolValue] && NSPointInRect(p, [[seg objectForKey:@"rect"] rectValue])) {
                [self openNewTabAtPath:[seg objectForKey:@"path"]];
                return;
            }
        }
    }
    FilesTab *tab = [self activeTab];
    if (tab && tab->viewMode != ViewColumns && p.x >= startX && p.x < startX + bw &&
        p.y >= top && p.y < h - Footer) {
        for (NSUInteger i = 0; i < [items count]; i++) {
            if (NSPointInRect(p, [self itemRect:i])) {
                FSNode *node = [items objectAtIndex:i];
                if ([node isDirectory]) [self openNewTabAtPath:[node path]];
                else if ([node isArchive]) [self openNewTabAtPath:LMArchiveVirtualRootPath([node path])];
                return;
            }
        }
    }
}

// --- Drag Source & Destination ---

- (NSDragOperation)draggingSourceOperationMaskForLocal:(BOOL)local
{
    (void)local;
    return NSDragOperationCopy;
}

// Each file as it is now, so that a move can tell when one changed between
// Cut and Paste. A slow drive hands the stamps over late. They are filled in
// when they come, and a paste made before that goes by each file as the
// paste found it.
- (NSMutableDictionary *)revisionsForPaths:(NSArray *)paths
{
    NSMutableDictionary *stamps = [NSMutableDictionary dictionary];
    if ([paths count])
        [[LMDisk shared] carryOut:filesStampsWork path:[paths objectAtIndex:0]
            context:[NSArray arrayWithObjects:paths, stamps, nil] target:[FilesDemo class] then:@selector(stamped:)];
    return stamps;
}

+ (void)stamped:(LMDiskAsk *)ask
{
    [[ask->context objectAtIndex:1] addEntriesFromDictionary:[ask answer]];
}

- (void)mouseDragged:(NSEvent *)event
{
    if (resizingColumn) {
        CGFloat x = [self convertPoint:[event locationInWindow] fromView:nil].x;
        [listColumns setWidth:MAX(2*LMSizeTarget,resizeWidth+x-resizeX) forKey:resizingColumn];
        [self layoutList];
        [self setNeedsDisplay:YES];
        return;
    }
    if (dragFavorite) {
        NSPoint p = [self convertPoint:[event locationInWindow] fromView:nil];
        if (hypot(p.x-dragStart.x,p.y-dragStart.y) < LMDragThreshold && !reordering) return;
        if (pressedSidebarKey) { [pressedSidebarKey release]; pressedSidebarKey = nil; }
        reordering = YES;
        insertion = [self favoriteSlotAt:p];
        [self setNeedsDisplay:YES];
        return;
    }
    if (!dragArmed || !dragCandidatePath) return;
    NSPoint p = [self convertPoint:[event locationInWindow] fromView:nil];
    if (hypot(p.x - dragStart.x, p.y - dragStart.y) < LMDragThreshold) return;
    dragArmed = NO;

    NSString *candReal = resolveBrowsePath(dragCandidatePath);
    NSMutableArray *dragList = [NSMutableArray array];
    if ([[collection selectedKeys] containsObject:candReal] && [[collection selectedKeys] count] > 1) {
        for (FSNode *n in [self selectedNodes]) {
            [dragList addObject:resolveBrowsePath([n path])];
        }
    } else {
        [dragList addObject:candReal];
    }
    [activeDragPaths release];
    activeDragPaths = [dragList copy];
    [dragRevisions release]; dragRevisions = [[self revisionsForPaths:dragList] retain];

    NSPasteboard *board = [NSPasteboard pasteboardWithName:NSDragPboard];
    [board declareTypes:[NSArray arrayWithObject:NSFilenamesPboardType] owner:nil];
    [board setPropertyList:dragList forType:NSFilenamesPboardType];
    NSArray *droppable = [NSArray arrayWithObjects:@"md", @"txt", @"ics", @"vcf", @"lumenwidget", nil];
    NSMutableArray *eligible = [NSMutableArray array];
    for (NSString *path in dragList) {
        NSString *real = [self localDesktopPath:path kinds:droppable];
        if (real) [eligible addObject:real];
        if ([eligible count] == 32) break;
    }
    if ([eligible count]) lumenBeginWidgetDrag(eligible);
    // dragImage: returns once the drag ends, by drop, Escape or release.
    @try {
        [self dragImage:[NSImage imageNamed:NSImageNameMultipleDocuments] at:p offset:NSZeroSize
                  event:event pasteboard:board source:self slideBack:YES];
    } @finally {
        if ([eligible count]) lumenEndWidgetDrag();
    }
}

- (void)clearDrop
{
    dropTargetKind = DropTargetNone;
    [dropTargetPath release]; dropTargetPath = nil;
    [dropHint release]; dropHint = nil;
    [favoriteDropHeading release]; favoriteDropHeading = nil;
    [hoverFolder release]; hoverFolder = nil;
    hoverTab = NSNotFound;
    dropTargetRect = NSZeroRect;
    dropMove = NO;
}

- (void)hover:(NSString *)folder
{
    [hoverFolder autorelease]; hoverFolder = [folder copy];
}

- (void)cancelSpring
{
    [springTimer invalidate]; springTimer = nil;
    [springKey release]; springKey = nil;
    [springPaths release]; springPaths = nil;
}

// A drag that rests on a folder, a sidebar entry, a path segment or another
// tab opens it, so the drop can go somewhere that was not on screen.
- (void)armSpring:(NSArray *)paths
{
    NSString *key = nil;
    if (hoverTab != NSNotFound && hoverTab != activeTabIndex) key = [NSString stringWithFormat:@"tab:%lu",(unsigned long)hoverTab];
    else if (hoverFolder && ![hoverFolder isEqual:FilesRecents] && !isTrashDirectory(hoverFolder) &&
             ![LMFSReal(hoverFolder) isEqual:LMFSReal([self currentPath])]) {
        key = hoverFolder;
        // Never open the folder being carried.
        for (NSString *source in paths) if (isDescendantOrSame(LMFSReal(key),source)) key = nil;
    }
    if (key ? [key isEqual:springKey] : !springKey) return;
    [self cancelSpring];
    if (!key) return;
    springKey = [key copy];
    springPaths = [paths copy];
    // Scripted drags hold still for a capture; those sessions may lengthen the rest.
    const char *rest = getenv("LUMEN_FILES_TEST") ? getenv("LUMEN_FILES_SPRING_MS") : NULL;
    springTimer = [NSTimer timerWithTimeInterval:(rest ? atof(rest) : LMTimeSpringOpen)/1000. target:self
        selector:@selector(springOpen:) userInfo:nil repeats:NO];
    for (NSString *mode in [NSArray arrayWithObjects:NSDefaultRunLoopMode, NSEventTrackingRunLoopMode, NSModalPanelRunLoopMode, nil])
        [[NSRunLoop currentRunLoop] addTimer:springTimer forMode:mode];
}

- (void)springOpen:(NSTimer *)timer
{
    (void)timer;
    springTimer = nil;
    NSString *key = [[springKey retain] autorelease];
    [springKey release]; springKey = nil;
    NSArray *paths = [[springPaths retain] autorelease];
    [springPaths release]; springPaths = nil;
    if (!key || LMWindowHasActiveSheet([self window])) return;
    if (getenv("LUMEN_FILES_TEST")) NSLog(@"FilesSpring: %@",key);
    if ([key hasPrefix:@"tab:"]) {
        NSUInteger index = (NSUInteger)[[key substringFromIndex:4] integerValue];
        if (index < [tabs count]) [self selectTabAtIndex:index];
    } else [self navigate:key record:YES];
    // The pointer has not moved, but what lies under it has. Until it
    // moves, a drop goes into the folder that just opened, never into
    // whichever of its rows happened to appear there.
    springHeld = YES;
    [self previewDropAt:springPoint paths:paths sender:nil];
}

- (void)draggedImage:(NSImage *)img endedAt:(NSPoint)point operation:(NSDragOperation)op
{
    (void)img; (void)point; (void)op;
    [activeDragPaths release]; activeDragPaths = nil;
    [dragRevisions release]; dragRevisions = nil;
    springHeld = NO;
    [self cancelSpring];
    [self clearDrop];
    [self setNeedsDisplay:YES];
}

- (NSArray *)pathsFromDragInfo:(id<NSDraggingInfo>)info
{
    NSArray *paths = [[info draggingPasteboard] propertyListForType:NSFilenamesPboardType];
    if (![paths isKindOfClass:[NSArray class]] || ![paths count]) return nil;
    NSMutableArray *result = [NSMutableArray array];
    for (NSString *path in paths) {
        NSString *source = droppedPath(path);
        if (!source) return nil;
        [result addObject:source];
    }
    return result;
}

- (BOOL)canDropPaths:(NSArray *)paths intoDirectory:(NSString *)destDir
{
    if (![paths count] || ![destDir length] || [destDir isEqual:FilesRecents] || LMArchiveIsVirtualPath(destDir)) return NO;
    NSString *realDest = LMFSReal(destDir);
    if (!isInsideRoot(realDest)) return NO;
    BOOL isDir = NO;
    if (!LMFSExists(realDest, &isDir) || !isDir || ![[LMFSNode nodeWithPath:realDest] isWritable]) return NO;

    // A single invalid source invalidates the preview for this destination.
    if (isTrashDirectory(realDest)) return NO;
    for (NSString *src in paths) {
        NSString *arcFile = nil, *arcInner = nil;
        if (LMArchiveParseVirtualPath(src, &arcFile, &arcInner)) {
            if (![arcInner length] || !isInsideRoot(arcFile)) return NO;
            LMFSNode *vn = [LMFSNode nodeWithPath:src];
            if (!vn || ![vn isValid]) return NO;
            continue;
        }
        if (!plainPath(src) || [[src stringByDeletingLastPathComponent] isEqual:realDest] ||
            isDescendantOrSame(realDest,src)) return NO;
    }
    return YES;
}

- (void)resolveDropAtPoint:(NSPoint)p paths:(NSArray *)paths
{
    [self clearDrop];
    if (![paths count] || !NSPointInRect(p,[self bounds])) return;
    CGFloat w = NSWidth([self bounds]), h = NSHeight([self bounds]);
    CGFloat top = [self contentTop], startX = [self contentStartX], bw = [self bodyWidth];

    // Favorites owns the whole section, including row centers and gaps.
    // Only a separate Locations row can be a sidebar transfer destination.
    if ([self pointInSidebar:p]) {
        insertion = [self favoriteSlotAt:p];
        if (insertion != NSNotFound) {
            NSArray *folders = [self favoriteFolders:paths];
            if ([folders count]) {
                dropTargetKind = DropTargetPinFavorite;
                NSUInteger existing = 0;
                for (NSString *folder in folders)
                    if ([favoritePaths containsObject:folder]) existing++;
                BOOL allPinned = existing == [folders count];
                NSString *format = !existing ? @"Add %@ to Favorites" :
                    allPinned ? @"Reorder %@ in Favorites" : @"Place %@ in Favorites";
                dropHint = [[NSString alloc] initWithFormat:format,[self favoriteSummary:folders]];
                NSString *shortHint = !existing ? @"Add to Favorites" :
                    allPinned ? @"Reorder Favorites" : @"Place in Favorites";
                favoriteDropHeading = [shortHint copy];
            } else {
                favoriteDropHeading = [@"Folders only" copy];
                dropHint = [@"Only folders can be added to Favorites" copy];
            }
            // The edges of a row place a favorite. Its middle opens it.
            for (NSUInteger i = 0; i < [favoritePaths count]; i++) {
                NSRect row = [self sideRow:i favorite:YES];
                if (NSPointInRect(p, NSInsetRect(row, 0, dropTargetKind == DropTargetPinFavorite ? NSHeight(row) / 4 : 0)))
                    [self hover:[favoritePaths objectAtIndex:i]];
            }
            return;
        }
        NSString *dest = [self sidebarPathAt:p];
        [self hover:dest];
        if (dest && [self canDropPaths:paths intoDirectory:dest]) {
            dropTargetKind = DropTargetFolder;
            dropTargetPath = [dest copy];
        }
        return;
    }

    // 2. Tab strip targets (integrated in 48px header or separate strip row)
    if ([self tabsVisible] && ![tabStrip isHidden]) {
        for (NSUInteger i = 0; i < [tabs count]; i++) {
            NSRect r = [self tabRectAtIndex:i width:w];
            if (!NSIsEmptyRect(r) && NSPointInRect(p, r)) {
                FilesTab *t = [tabs objectAtIndex:i];
                if ([t->currentPath isEqual:FilesRecents]) return;
                hoverTab = i;
                NSString *dest = LMFSReal(t->currentPath);
                if ([self canDropPaths:paths intoDirectory:dest]) {
                    dropTargetKind = DropTargetFolder;
                    dropTargetPath = [dest copy];
                    dropTargetRect = r;
                }
                return;
            }
        }
    }

    if ([self inRecents]) return;

    // 3. Footer breadcrumb targets
    if (p.y >= h - Footer) {
        BOOL rtl = LMViewIsRTL(self);
        NSRect footerBand = LMLogicalRect([self bounds],
            NSMakeRect([self navigationWidth], h - Footer, MAX(0, w - [self navigationWidth]), Footer), rtl);
        NSRect rootIconRect = LMLogicalRect(footerBand, NSMakeRect(NSMinX(footerBand) + 12, h - Footer + 4, 26, Footer - 8), rtl);
        if (NSPointInRect(p, rootIconRect)) {
            NSString *dest = remoteRoot([self currentPath]) ?: continuityMountRoot([self currentPath]) ?: navigationRoot();
            if ([self canDropPaths:paths intoDirectory:dest]) {
                dropTargetKind = DropTargetFolder;
                dropTargetPath = [dest copy];
                dropTargetRect = rootIconRect;
            }
            return;
        }
        for (NSDictionary *seg in [self breadcrumbSegmentsForWidth:w height:h]) {
            if ([[seg objectForKey:@"ellipsis"] boolValue]) continue;
            NSRect r = [[seg objectForKey:@"rect"] rectValue];
            if (NSPointInRect(p, r)) {
                NSString *dest = LMFSReal([seg objectForKey:@"path"]);
                [self hover:dest];
                if ([self canDropPaths:paths intoDirectory:dest]) {
                    dropTargetKind = DropTargetFolder;
                    dropTargetPath = [dest copy];
                    dropTargetRect = r;
                }
                return;
            }
        }
        return;
    }

    // 4. Content area targets
    if (p.y >= top && p.y < h - Footer && p.x >= startX && p.x < startX + bw) {
        FilesTab *tab = [self activeTab];
        FilesViewMode vm = tab ? tab->viewMode : ViewList;
        if (vm == ViewColumns) {
            CGFloat colW = [self columnWidth];
            CGFloat scrollX = tab ? tab->columnScrollX : 0;
            NSArray *colPaths = [self columnPaths];
            NSInteger colIdx = (NSInteger)floor((p.x - startX + scrollX) / colW);
            if (colIdx >= 0 && colIdx < (NSInteger)[colPaths count]) {
                NSString *colDir = [colPaths objectAtIndex:(NSUInteger)colIdx];
                CGFloat colX = startX + colIdx * colW - scrollX;
                CGFloat colOff = [self columnOffsetForPath:colDir];
                NSArray *colNodes = [self nodesForColumnPath:colDir atIndex:(NSUInteger)colIdx];
                NSInteger rowIdx = (NSInteger)floor((p.y - (top + 32) + colOff) / 34.0);
                if (rowIdx >= 0 && rowIdx < (NSInteger)[colNodes count]) {
                    FSNode *node = [colNodes objectAtIndex:(NSUInteger)rowIdx];
                    if ([node isDirectory]) {
                        NSString *dest = LMFSReal([node path]);
                        [self hover:dest];
                        if ([self canDropPaths:paths intoDirectory:dest]) {
                            dropTargetKind = DropTargetFolder;
                            dropTargetPath = [dest copy];
                            dropTargetRect = NSMakeRect(colX + 6, top + 32 + rowIdx * 34 - colOff, colW - 13, 31);
                        }
                        return;
                    }
                }
                if ([self canDropPaths:paths intoDirectory:colDir]) {
                    dropTargetKind = DropTargetFolder;
                    dropTargetPath = [colDir copy];
                    dropTargetRect = NSMakeRect(colX + 2, top + 30, colW - 4, h - top - Footer - 32);
                }
            }
            return;
        }

        // List / Grid view
        CGFloat itemTop = top + (vm == ViewGrid ? 1 : 34);
        if (springHeld && hypot(p.x - springPoint.x, p.y - springPoint.y) > LMDragThreshold) springHeld = NO;
        if (p.y >= itemTop && !springHeld) {
            for (NSUInteger i = 0; i < [items count]; i++) {
                NSRect r = [self itemRect:i];
                if (NSPointInRect(p, r)) {
                    FSNode *node = [items objectAtIndex:i];
                    if ([node isDirectory]) {
                        NSString *dest = LMFSReal([node path]);
                        [self hover:dest];
                        if ([self canDropPaths:paths intoDirectory:dest]) {
                            dropTargetKind = DropTargetFolder;
                            dropTargetPath = [dest copy];
                            dropTargetRect = r;
                        }
                        return;
                    }
                    break;
                }
            }
        }
        NSString *curDir = LMFSReal([self currentPath]);
        if ([self canDropPaths:paths intoDirectory:curDir]) {
            dropTargetKind = DropTargetFolder;
            dropTargetPath = [curDir copy];
            dropTargetRect = NSInsetRect(NSMakeRect(startX, itemTop, bw, h - itemTop - Footer), 6, 6);
        }
    }
}

// Resolve once for the whole batch so the verb shown before release
// matches the operation queued for every item.
- (BOOL)shouldMoveDrop:(NSArray *)paths sender:(id<NSDraggingInfo>)sender
{
    // Recents and File History snapshots are read-only even for a Shift-drag.
    if ([self inRecents]) return NO;
    for (NSString *source in paths) {
        if (LMArchiveIsVirtualPath(source) || lumenIsHistorySnapshotPath(source)) return NO;
    }
    // Native Wayland dispatches drag updates directly to the destination
    // window. NSApp.currentEvent may still be the original pointer press.
    NSUInteger mods = [(id)sender respondsToSelector:@selector(lumenDraggingModifierFlags)]
        ? [(id)sender lumenDraggingModifierFlags] : [[NSApp currentEvent] modifierFlags];
    if (![activeDragPaths isEqual:paths] || (mods & (NSAlternateKeyMask|NSControlKeyMask|NSCommandKeyMask))) return NO;
    if (mods & NSShiftKeyMask) return YES;
    // The same disk, by the kernel's table of mounts: a drag never waits for a disk.
    if (remoteRoot(dropTargetPath)) return NO;
    NSString *place = [[LMDisk shared] placeOfPath:dropTargetPath];
    for (NSString *source in paths)
        if (remoteRoot(source) || ![[[LMDisk shared] placeOfPath:source] isEqual:place]) return NO;
    return YES;
}

- (NSDragOperation)updateDropForInfo:(id<NSDraggingInfo>)sender
{
    NSPoint p = [self convertPoint:[sender draggingLocation] fromView:nil];
    return [self previewDropAt:p paths:[self pathsFromDragInfo:sender] sender:sender];
}

- (NSDragOperation)previewDropAt:(NSPoint)p paths:(NSArray *)paths sender:(id<NSDraggingInfo>)sender
{
    springPoint = p;
    [self resolveDropAtPoint:p paths:paths];
    if (dropTargetKind == DropTargetFolder) {
        dropMove = [self shouldMoveDrop:paths sender:sender];
        BOOL allVirtualArchive = ([paths count] > 0);
        for (NSString *src in paths) {
            if (!LMArchiveIsVirtualPath(src)) { allVirtualArchive = NO; break; }
        }
        NSString *fmt = allVirtualArchive ? @"Extract to %@" : (dropMove ? @"Move to %@" : @"Copy to %@");
        dropHint = [[NSString alloc] initWithFormat:fmt, [self favoriteName:dropTargetPath]];
    }
    [self armSpring:paths];
    [self setNeedsDisplay:YES];
    return (dropTargetKind != DropTargetNone) ? NSDragOperationCopy : NSDragOperationNone;
}

- (NSDragOperation)draggingEntered:(id<NSDraggingInfo>)sender
{
    return [self updateDropForInfo:sender];
}

- (NSDragOperation)draggingUpdated:(id<NSDraggingInfo>)sender
{
    return [self updateDropForInfo:sender];
}

- (void)draggingExited:(id<NSDraggingInfo>)sender
{
    (void)sender;
    springHeld = NO;
    [self cancelSpring];
    [self clearDrop];
    [self setNeedsDisplay:YES];
}

- (BOOL)performDragOperation:(id<NSDraggingInfo>)sender
{
    // Revalidate at release. A changed layout or destination must never
    // promote a shortcut preview into a file operation.
    [self cancelSpring];
    FilesDropTargetKind preview = dropTargetKind;
    NSString *dest = [dropTargetPath autorelease]; dropTargetPath = nil;
    BOOL move = dropMove;
    NSUInteger slot = insertion;
    NSPoint p = [self convertPoint:[sender draggingLocation] fromView:nil];
    NSArray *paths = [self pathsFromDragInfo:sender];
    [self resolveDropAtPoint:p paths:paths];
    BOOL valid = preview == dropTargetKind && preview != DropTargetNone;
    if (valid && preview == DropTargetFolder)
        valid = [dest isEqual:dropTargetPath] && move == [self shouldMoveDrop:paths sender:sender];
    else if (valid) valid = slot == insertion;
    springHeld = NO;
    [self clearDrop];
    [self setNeedsDisplay:YES];
    if (!valid) return NO;
    if (preview == DropTargetPinFavorite) {
        NSArray *folders = [self favoriteFolders:paths];
        if (![folders count]) return NO;
        [self placeFavorites:folders atSlot:slot];
    } else [self transfer:paths to:dest move:move origin:@"Drop"];
    return YES;
}

// The blank canvas after the last column scrolls that column.
- (NSInteger)scrollColumnAtX:(CGFloat)x count:(NSUInteger)count
{
    if (!count) return -1;
    CGFloat offset = [self activeTab]->columnScrollX;
    NSInteger index = (NSInteger)floor((x - [self contentStartX] + offset) / [self columnWidth]);
    return MIN(index, (NSInteger)count - 1);
}

- (NSUInteger)lumenTouchScrollAxesAtPoint:(NSPoint)windowPoint
{
    if (LMWindowHasActiveSheet([self window])) return 0;
    NSPoint location = [self convertPoint:windowPoint fromView:nil];
    if (NSPointInRect(location, [self overlayInspectorRect])) return 0;
    if (![sidebarDivider isHidden] && NSPointInRect(location, [sidebarDivider frame])) return 0;
    if ([self pointInSidebar:location])
        return [self sidebarScrollLimit] > 0.5 ? LMScrollTouchVertical : 0;
    FilesTab *tab = [self activeTab];
    if (!tab) return 0;
    CGFloat top = [self contentTop], startX = [self contentStartX], bw = [self bodyWidth];
    CGFloat bottom = NSHeight([self bounds]) - Footer;
    if (location.y < top || location.y >= bottom || location.x < startX || location.x >= startX + bw)
        return 0;
    if (tab->viewMode == ViewColumns) {
        if (location.y < top + 29 || location.y >= top + [self columnBodyHeight]) return 0;
        NSArray *colPaths = [self columnPaths];
        CGFloat colW = [self columnWidth];
        NSUInteger axes = [colPaths count] * colW > bw + 0.5 ? LMScrollTouchHorizontal : 0;
        NSInteger colIdx = [self scrollColumnAtX:location.x count:[colPaths count]];
        if (colIdx >= 0) {
            NSString *colDir = [colPaths objectAtIndex:(NSUInteger)colIdx];
            NSArray *colNodes = [self nodesForColumnPath:colDir atIndex:(NSUInteger)colIdx];
            if ([self columnScrollLimitForNodes:colNodes] > 0.5) axes |= LMScrollTouchVertical;
        }
        return axes ?: LMScrollTouchHoldOnly;
    }
    NSUInteger axes = [self scrollLimit] > 0.5 ? LMScrollTouchVertical : 0;
    if (tab->viewMode == ViewList) {
        if (location.y < top + 34) return 0;
        [self layoutList];
        if ([listColumns limit] > 0.5) axes |= LMScrollTouchHorizontal;
    }
    return axes ?: LMScrollTouchHoldOnly;
}

- (BOOL)lumenCanScrollMomentumAtPoint:(NSPoint)windowPoint
{
    NSUInteger axes = [self lumenTouchScrollAxesAtPoint:windowPoint];
    return (axes & (LMScrollTouchVertical | LMScrollTouchHorizontal)) != 0;
}

static CGFloat LMApplyScrollerAction(NSScroller *sender, CGFloat offset, CGFloat limit, CGFloat viewport, CGFloat lineStep)
{
    if (limit <= 0) return 0;
    CGFloat next = offset;
    switch ([sender hitPart]) {
        case NSScrollerKnob:
        case NSScrollerKnobSlot:
            next = [sender doubleValue] * limit;
            break;
        case NSScrollerDecrementLine:
            next = offset - lineStep;
            break;
        case NSScrollerIncrementLine:
            next = offset + lineStep;
            break;
        case NSScrollerDecrementPage:
            next = offset - MAX(lineStep, viewport * 0.9);
            break;
        case NSScrollerIncrementPage:
            next = offset + MAX(lineStep, viewport * 0.9);
            break;
        default:
            return offset;
    }
    return MAX(0, MIN(limit, round(next)));
}

static void LMConfigureScroller(NSScroller *scroller, NSRect frame, BOOL visible, CGFloat offset, CGFloat limit, CGFloat viewport, CGFloat content)
{
    if (!scroller) return;
    if (!visible || limit <= 0.5 || NSWidth(frame) <= 0 || NSHeight(frame) <= 0) {
        if (![scroller isHidden]) [scroller setHidden:YES];
        return;
    }
    if (!NSEqualRects([scroller frame], frame)) [scroller setFrame:frame];
    CGFloat frac = MAX(0.0, MIN(1.0, offset / limit));
    CGFloat prop = MAX(0.05, MIN(1.0, viewport / MAX(1.0, content)));
    [scroller setFloatValue:frac knobProportion:prop];
    [scroller setEnabled:YES];
    if ([scroller isHidden]) [scroller setHidden:NO];
}

- (void)updateScrollers
{
    if (!sidebarScroller || !contentScroller || !columnHScroller || ![tabs count]) return;
    NSRect bounds = [self bounds];
    CGFloat h = NSHeight(bounds);
    BOOL rtl = LMViewIsRTL(self);
    CGFloat scrollerW = [NSScroller scrollerWidth];
    CGFloat top = [self contentTop];
    NSRect inspOverlay = [self overlayInspectorRect];
    BOOL overlayInspector = !NSIsEmptyRect(inspOverlay);

    // 1. Sidebar vertical scrollbar
    NSRect sb = [self sidebarRect];
    CGFloat sideViewH = [self sidebarViewportHeight];
    CGFloat sideContentH = [self sidebarContentHeight];
    CGFloat sideLimit = [self sidebarScrollLimit];
    if (!NSIsEmptyRect(sb)) sidebarOffset = MAX(0, MIN(sidebarOffset, sideLimit));
    NSRect sideFrame = NSIsEmptyRect(sb) ? NSZeroRect
        : NSMakeRect(rtl ? (NSMinX(sb) + LMStrokeRule) : (NSMaxX(sb) - LMStrokeRule - scrollerW),
                     NSMinY(sb), scrollerW, NSHeight(sb));
    BOOL showSide = !NSIsEmptyRect(sb) && sideLimit > 0.5 &&
        (!overlayInspector || !NSIntersectsRect(sideFrame, inspOverlay));
    LMConfigureScroller(sidebarScroller, sideFrame, showSide, sidebarOffset, sideLimit, sideViewH, sideContentH);

    // 2. Main content vertical scrollbar (List & Icons views)
    FilesTab *tab = [self activeTab];
    FilesViewMode vm = tab ? tab->viewMode : ViewList;
    CGFloat startX = [self contentStartX], bw = [self bodyWidth];
    if (vm != ViewColumns) {
        BOOL gridView = (vm == ViewGrid);
        CGFloat paneTop = top + (gridView ? 0 : 33);
        CGFloat paneH = MAX(0, h - paneTop - Footer);
        CGFloat limit = [self scrollLimit];
        tab->scrollOffset = MAX(0, MIN(tab->scrollOffset, limit));
        CGFloat contentH = paneH + limit;
        NSRect mainFrame = NSMakeRect(rtl ? startX : (startX + bw - scrollerW), paneTop, scrollerW, paneH);
        BOOL showMain = [self showsContentScroller] && limit > 0.5 &&
            (!overlayInspector || !NSIntersectsRect(mainFrame, inspOverlay));
        LMConfigureScroller(contentScroller, mainFrame, showMain, tab->scrollOffset, limit, paneH, contentH);
        if (![columnHScroller isHidden]) [columnHScroller setHidden:YES];
        for (NSScroller *sc in columnVScrollers) {
            if (![sc isHidden]) [sc setHidden:YES];
        }
        return;
    }

    // 3. Column view horizontal + per-column vertical scrollbars
    if (![contentScroller isHidden]) [contentScroller setHidden:YES];
    NSArray *colPaths = [self columnPaths];
    CGFloat colW = [self columnWidth];
    CGFloat totalW = [colPaths count] * colW;
    CGFloat maxX = MAX(0, totalW - bw);
    tab->columnScrollX = MAX(0, MIN(tab->columnScrollX, maxX));
    BOOL showColH = !overlayInspector && [self showsColumnHScroller] && maxX > 0.5;
    NSRect colHFrame = NSMakeRect(startX, h - Footer - scrollerW, bw, scrollerW);
    LMConfigureScroller(columnHScroller, colHFrame, showColH, tab->columnScrollX, maxX, bw, totalW);

    CGFloat bodyH = [self columnBodyHeight];
    CGFloat colViewH = MAX(0, bodyH - 29);
    NSUInteger used = 0;

    for (NSUInteger c = 0; c < [colPaths count]; c++) {
        NSString *dirPath = [colPaths objectAtIndex:c];
        NSArray *colNodes = [self nodesForColumnPath:dirPath atIndex:c];
        CGFloat colLimit = [self columnScrollLimitForNodes:colNodes];
        CGFloat colOff = MIN([self columnOffsetForPath:dirPath], colLimit);
        if (colOff != [self columnOffsetForPath:dirPath]) [self setColumnOffset:colOff forPath:dirPath];
        if (overlayInspector || colLimit <= 0.5) continue;

        CGFloat colX = startX + c * colW - tab->columnScrollX;
        CGFloat sx = colX + colW - LMStrokeRule - scrollerW;
        if (sx < startX - 0.5 || sx + scrollerW > startX + bw + 0.5) continue;

        NSScroller *sc = nil;
        if (used < [columnVScrollers count]) {
            sc = [columnVScrollers objectAtIndex:used];
        } else {
            sc = [[[NSScroller alloc] initWithFrame:NSMakeRect(0, 0, scrollerW, 200)] autorelease];
            [sc setTarget:self];
            [sc setAction:@selector(columnVertScrolled:)];
            if (inlineEditField) [self addSubview:sc positioned:NSWindowBelow relativeTo:inlineEditField];
            else [self addSubview:sc];
            [columnVScrollers addObject:sc];
        }
        [sc setTag:(NSInteger)c];
        NSRect colFrame = NSMakeRect(sx, top + 29, scrollerW, colViewH);
        LMConfigureScroller(sc, colFrame, YES, colOff, colLimit, colViewH, [self columnContentHeightForNodes:colNodes]);
        used++;
    }
    for (NSUInteger i = used; i < [columnVScrollers count]; i++) {
        NSScroller *sc = [columnVScrollers objectAtIndex:i];
        if (![sc isHidden]) [sc setHidden:YES];
    }
}

- (void)sidebarScrolled:(NSScroller *)sender
{
    CGFloat limit = [self sidebarScrollLimit];
    sidebarOffset = LMApplyScrollerAction(sender, sidebarOffset, limit, [self sidebarViewportHeight], 34.0);
    if (getenv("LUMEN_FILES_TEST")) {
        NSLog(@"FilesScroll: sidebar=%.0f/%.0f", sidebarOffset, limit);
    }
    [self updateScrollers];
    [self setNeedsDisplay:YES];
}

- (void)contentScrolled:(NSScroller *)sender
{
    FilesTab *tab = [self activeTab];
    if (!tab || tab->viewMode == ViewColumns) return;
    if (renamingPath) [self endRenameAndFocusSelf:NO];
    BOOL gridView = (tab->viewMode == ViewGrid);
    CGFloat paneTop = [self contentTop] + (gridView ? 1 : 34);
    CGFloat paneH = MAX(1, NSHeight([self bounds]) - paneTop - Footer);
    CGFloat limit = [self scrollLimit];
    tab->scrollOffset = LMApplyScrollerAction(sender, tab->scrollOffset, limit, paneH, gridView ? [self gridRowStep] : 43);
    if (getenv("LUMEN_FILES_TEST")) {
        NSLog(@"FilesScroll: content=%.0f/%.0f", tab->scrollOffset, limit);
    }
    [self collectionChanged];
}

- (void)columnsHorizScrolled:(NSScroller *)sender
{
    FilesTab *tab = [self activeTab];
    if (!tab || tab->viewMode != ViewColumns) return;
    if (renamingPath) [self endRenameAndFocusSelf:NO];
    CGFloat bw = [self bodyWidth];
    CGFloat maxX = MAX(0, [[self columnPaths] count] * [self columnWidth] - bw);
    tab->columnScrollX = LMApplyScrollerAction(sender, tab->columnScrollX, maxX, bw, [self columnWidth] * 0.5);
    if (getenv("LUMEN_FILES_TEST")) {
        NSLog(@"FilesScroll: columnsX=%.0f/%.0f", tab->columnScrollX, maxX);
    }
    [self collectionChanged];
}

- (void)columnVertScrolled:(NSScroller *)sender
{
    FilesTab *tab = [self activeTab];
    if (!tab || tab->viewMode != ViewColumns) return;
    if (renamingPath) [self endRenameAndFocusSelf:NO];
    NSArray *colPaths = [self columnPaths];
    NSInteger idx = [sender tag];
    if (idx < 0 || idx >= (NSInteger)[colPaths count]) return;
    NSString *colDir = [colPaths objectAtIndex:(NSUInteger)idx];
    NSArray *colNodes = [self nodesForColumnPath:colDir atIndex:(NSUInteger)idx];
    CGFloat limit = [self columnScrollLimitForNodes:colNodes];
    CGFloat viewH = MAX(1, [self columnBodyHeight] - 29);
    CGFloat next = LMApplyScrollerAction(sender, [self columnOffsetForPath:colDir], limit, viewH, 34.0);
    [self setColumnOffset:next forPath:colDir];
    if (getenv("LUMEN_FILES_TEST")) {
        NSLog(@"FilesScroll: column=%ld %.0f/%.0f", (long)idx, next, limit);
    }
    [self collectionChanged];
}

- (void)scrollWheel:(NSEvent *)event
{
    if (LMWindowHasActiveSheet([self window])) return;
    if (LMRouteZoomWheel([self window], event)) return;
    NSPoint location = [self convertPoint:[event locationInWindow] fromView:nil];
    NSRect inspOverlay = [self overlayInspectorRect];
    if (!NSIsEmptyRect(inspOverlay) && NSPointInRect(location, inspOverlay)) return;
    BOOL precise = [event respondsToSelector:@selector(lumenScrollSource)];
    CGFloat scale = MAX(1.0, MIN(2.0, [[NSUserDefaults standardUserDefaults] doubleForKey:@"LumenTextScale"]));
    BOOL canTrack = precise && ![event lumenIsMomentum] && [event lumenScrollSource] == 2 &&
                    !([event modifierFlags] & (NSControlKeyMask | NSCommandKeyMask));

    if ([self pointInSidebar:location]) {
        CGFloat dy = precise ? LMScrollEventDelta(event, scale, [self sidebarRect].size).y : [event deltaY] * 24;
        CGFloat limit = [self sidebarScrollLimit];
        sidebarOffset = MAX(0, MIN(limit, sidebarOffset - dy));
        [self updateScrollers];
        [self setNeedsDisplay:YES];
        if (canTrack && limit > 0 && [[self window] respondsToSelector:@selector(lumenTrackScrollView:at:)])
            [[self window] lumenTrackScrollView:self at:[event locationInWindow]];
        return;
    }
    FilesTab *tab = [self activeTab];
    if (!tab) return;
    CGFloat top = [self contentTop], startX = [self contentStartX], bw = [self bodyWidth];
    CGFloat bodyH = MAX(1, NSHeight([self bounds]) - top - Footer);
    NSPoint d = precise ? LMScrollEventDelta(event, scale, NSMakeSize(bw, bodyH))
                        : NSMakePoint([event deltaX] * 24, [event deltaY] * 24);
    BOOL shift = ([event modifierFlags] & NSShiftKeyMask) != 0;

    if (tab->viewMode == ViewList && (shift || fabs(d.x) > fabs(d.y))) {
        [self layoutList];
        if ([listColumns limit] > 0) {
            CGFloat delta = fabs(d.x) > 0 ? d.x : d.y;
            [listColumns scrollBy:-delta];
            [self setNeedsDisplay:YES];
            if (canTrack && [[self window] respondsToSelector:@selector(lumenTrackScrollView:at:)])
                [[self window] lumenTrackScrollView:self at:[event locationInWindow]];
            return;
        }
    }

    if (tab->viewMode == ViewColumns) {
        NSArray *colPaths = [self columnPaths];
        CGFloat colW = [self columnWidth];
        BOOL horiz = shift || (fabs(d.x) > fabs(d.y));
        BOOL scrolled = NO;
        if (horiz) {
            CGFloat delta = (fabs(d.x) > 0.01) ? d.x : d.y;
            CGFloat maxX = MAX(0, [colPaths count] * colW - bw);
            tab->columnScrollX = MAX(0, MIN(maxX, tab->columnScrollX - (precise ? delta : (delta / 24.0) * 28.0)));
            scrolled = maxX > 0;
        } else if (location.x >= startX && location.x < startX + bw) {
            NSInteger colIdx = [self scrollColumnAtX:location.x count:[colPaths count]];
            if (colIdx >= 0) {
                NSString *colDir = [colPaths objectAtIndex:(NSUInteger)colIdx];
                NSArray *colNodes = [self nodesForColumnPath:colDir atIndex:(NSUInteger)colIdx];
                CGFloat limit = [self columnScrollLimitForNodes:colNodes];
                CGFloat curOff = [self columnOffsetForPath:colDir];
                [self setColumnOffset:MAX(0, MIN(limit, curOff - d.y)) forPath:colDir];
                scrolled = limit > 0;
            }
        }
        [self collectionChanged];
        if (canTrack && scrolled && [[self window] respondsToSelector:@selector(lumenTrackScrollView:at:)])
            [[self window] lumenTrackScrollView:self at:[event locationInWindow]];
        return;
    }

    CGFloat limit = [self scrollLimit];
    tab->scrollOffset = MAX(0, MIN(limit, tab->scrollOffset - d.y));
    [self collectionChanged];
    if (canTrack && limit > 0 && [[self window] respondsToSelector:@selector(lumenTrackScrollView:at:)])
        [[self window] lumenTrackScrollView:self at:[event locationInWindow]];
}

- (CGFloat)scrollLimit
{
    FilesTab *tab = [self activeTab];
    if (!tab || tab->viewMode == ViewColumns) return 0;
    BOOL gridView = (tab->viewMode == ViewGrid);
    CGFloat content = gridView
        ? [self gridContentHeightForColumns:[self columns]]
        : ([items count] ? [items count] * 43 + 41 + ([self inRecents] ? [recentGroups count]*LMSizeTarget : 0) : 0);
    return MAX(0, content - NSHeight([self bounds]) + [self contentTop] + Footer);
}

// --- Commands & Menus ---

- (BOOL)currentTabDiffersFromDefaultView
{
    FilesTab *tab = [self activeTab];
    if (!tab) return NO;
    return (tab->viewMode != gFilesDefaultViewMode ||
            tab->sortKey != gFilesDefaultSortKey ||
            tab->sortAscending != gFilesDefaultSortAscending);
}

- (BOOL)currentFolderHasCustomView
{
    FilesViewMode vm; FilesSortKey sk; BOOL sa;
    return [self currentTabDiffersFromDefaultView] ||
           lumenLookupFolderView([self currentPath], &vm, &sk, &sa);
}

- (void)useCurrentViewAsDefault:(id)sender
{
    if ([self inRecents]) return;
    (void)sender;
    FilesTab *tab = [self activeTab];
    if (!tab) return;
    gFilesDefaultViewMode = tab->viewMode;
    gFilesDefaultSortKey = tab->sortKey;
    gFilesDefaultSortAscending = tab->sortAscending;
    lumenPruneDefaultMatchingFolderViews();
    [self persistState];
    [[NSNotificationCenter defaultCenter] postNotificationName:@"FilesFolderViewsChanged" object:self];
    [self showStatus:@"Saved as default folder view"];
    if (getenv("LUMEN_FILES_TEST")) {
        NSString *vmName = (tab->viewMode == ViewColumns) ? @"columns" : (tab->viewMode == ViewGrid ? @"grid" : @"list");
        NSLog(@"FilesDefaultView: view=%@ sort=%d asc=%d", vmName, (int)tab->sortKey, tab->sortAscending ? 1 : 0);
    }
}

- (void)resetCurrentFolderView:(id)sender
{
    if ([self inRecents]) return;
    (void)sender;
    FilesTab *tab = [self activeTab];
    if (!tab) return;
    NSString *real = LMFSReal([self currentPath]);
    if ([real length]) [gFilesFolderViewPrefs removeObjectForKey:real];
    tab->viewMode = gFilesDefaultViewMode;
    tab->sortKey = gFilesDefaultSortKey;
    tab->sortAscending = gFilesDefaultSortAscending;
    tab->scrollOffset = 0;
    [self refresh];
    [self revealFocus];
    [self persistState];
    [[NSNotificationCenter defaultCenter] postNotificationName:@"FilesFolderViewsChanged" object:self];
    [self showStatus:@"Restored default folder view"];
    if (getenv("LUMEN_FILES_TEST")) {
        NSLog(@"FilesFolderViewReset: %@", displayPathName([self currentPath]));
    }
}

- (void)switchViewMode:(FilesViewMode)mode
{
    if ([self inRecents]) return;
    FilesTab *tab = [self activeTab];
    if (!tab) return;
    tab->viewMode = mode;
    tab->scrollOffset = 0;
    lumenRecordFolderView(tab->currentPath, tab->viewMode, tab->sortKey, tab->sortAscending);
    [self syncDirectoryWatches];
    [self layoutControls];
    [self revealFocus];
    [self persistState];
    [[NSNotificationCenter defaultCenter] postNotificationName:@"FilesFolderViewsChanged" object:self];
    if (getenv("LUMEN_FILES_TEST")) {
        NSString *name = (mode == ViewColumns) ? @"columns" : (mode == ViewGrid ? @"grid" : @"list");
        NSLog(@"FilesView: %@", name);
    }
    [self setNeedsDisplay:YES];
}

- (void)setLayout:(id)sender
{
    NSInteger tag = [sender tag];
    FilesViewMode next = (tag == 2) ? ViewColumns : (tag == 1 ? ViewGrid : ViewList);
    [self switchViewMode:next];
    [(LMBarButton *)[viewSegments selectedButton] acknowledgePress];
}

- (void)toggleInspector:(id)sender
{
    if (sender != inspectorButton) [inspectorButton acknowledgePress];
    BOOL wide = [self docksInspector];
    if (wide) inspectorVisible = !inspectorVisible;
    else compactInspector = !compactInspector;
    [inspectorMotion setExpanded:wide ? inspectorVisible : compactInspector animated:!LMReducedMotion()];
    if (!wide) {
        [self layoutControls];
        [self setNeedsDisplay:YES];
        return;
    }
    [self persistState];
    if (getenv("LUMEN_FILES_TEST")) {
        NSLog(@"FilesInspector: %@", inspectorVisible ? @"shown" : @"hidden");
    }
    [self layoutControls];
    [self setNeedsDisplay:YES];
}

- (void)applySortKey:(FilesSortKey)key toggleIfSame:(BOOL)toggle
{
    if ([self inRecents]) return;
    FilesTab *tab = [self activeTab];
    if (!tab) return;
    if (tab->sortKey == key && toggle) {
        tab->sortAscending = !tab->sortAscending;
    } else {
        tab->sortKey = key;
        tab->sortAscending = YES;
    }
    lumenRecordFolderView(tab->currentPath, tab->viewMode, tab->sortKey, tab->sortAscending);
    [self refresh];
    [self revealFocus];
    [self persistState];
    [[NSNotificationCenter defaultCenter] postNotificationName:@"FilesFolderViewsChanged" object:self];
    LMAnnounce(self,[self accessibilityLabel]);
}

- (void)setSortMode:(id)sender
{
    if ([self inRecents]) return;
    NSInteger tag = [sender tag];
    if (tag < 0 || tag > SortByGroup) return;
    FilesSortKey key = (FilesSortKey)tag;
    [self applySortKey:key toggleIfSame:YES];
    [listColumns reveal:[listKeys() objectAtIndex:key]];
    [[self window] makeFirstResponder:self];
}

- (void)searchFolder:(id)sender
{
    (void)sender;
    FilesTab *tab = [self activeTab];
    if (tab) tab->searchRecursive = NO;
    [[self window] makeFirstResponder:searchField];
    [self layoutControls];
    [searchContainer setNeedsDisplay:YES];
    [self setNeedsDisplay:YES];
}

- (void)searchSubfolders:(id)sender
{
    if ([self inRecents]) { [self searchFolder:sender]; return; }
    (void)sender;
    FilesTab *tab = [self activeTab];
    if (tab) tab->searchRecursive = YES;
    [[self window] makeFirstResponder:searchField];
    [self layoutControls];
    [searchContainer setNeedsDisplay:YES];
    if ([[searchField stringValue] length] > 0) [self refresh];
    else [self setNeedsDisplay:YES];
}

- (void)retryNavigation:(id)sender
{
    (void)sender;
    if (failedPath) [self navigate:failedPath record:pendingStep == 0];
    else if (folderPhase == LMWaitFailed) [self waitingTryAgain:self];
}
- (id)lumenNavigationIdentity { return [self activeTab]; }

// Window coordinates are supplied by the shared navigation router.
- (NSString *)lumenNavigationTitle:(NSInteger)direction at:(NSPoint)point
{
    (void)point;
    FilesTab *tab = [self activeTab];
    if (!tab || historyComparison || pathEditing || renamingPath ||
        (direction != -1 && direction != 1)) return nil;
    NSInteger next = tab->historyIndex + direction;
    if (next < 0 || next >= (NSInteger)[tab->history count]) return nil;
    NSString *path = [tab->history objectAtIndex:(NSUInteger)next];
    if ([path isEqual:FilesRecents]) return @"Recents";
    NSString *name = displayPathName(path);
    return [name length] ? name : path;
}
- (void)lumenNavigate:(NSInteger)direction at:(NSPoint)point
{
    if (![self lumenNavigationTitle:direction at:point]) return;
    if (direction < 0) [self goBack:self]; else [self goForward:self];
}
- (BOOL)lumenAllowsNavigationSwipeAt:(NSPoint)point
{
    FilesTab *tab = [self activeTab];
    if (!tab) return NO;
    NSPoint p = [self convertPoint:point fromView:nil];
    if ([self pointInVisibleScroller:p]) return NO;
    // Columns have their own horizontal viewport, including overscroll.
    if (tab->viewMode == ViewColumns && p.x >= [self contentStartX] &&
        p.x < [self contentStartX] + [self bodyWidth] &&
        p.y >= [self contentTop] && p.y < NSHeight([self bounds]) - Footer) return NO;
    return YES;
}

- (void)goBack:(id)sender
{
    if (sender != backButton) [backButton acknowledgePress];
    [self step:-1];
}
- (void)goForward:(id)sender
{
    if (sender != forwardButton) [forwardButton acknowledgePress];
    [self step:1];
}
- (void)goUp:(id)sender
{
    if ([self inRecents]) { [self revealRecent:sender]; return; }
    if (sender != upButton) [upButton acknowledgePress];
    NSString *cur = resolveBrowsePath([self currentPath]);
    NSString *arcFile = nil, *arcInner = nil;
    if (LMArchiveParseVirtualPath(cur, &arcFile, &arcInner)) {
        NSString *parent = nil;
        NSString *exited = nil;
        if ([arcInner length]) {
            NSString *parentInner = [arcInner stringByDeletingLastPathComponent];
            if ([parentInner isEqualToString:@"."] || [parentInner isEqualToString:arcInner]) parentInner = @"";
            parent = LMArchiveVirtualPath(arcFile, parentInner);
            exited = [[LMArchiveVirtualPath(arcFile, arcInner) copy] autorelease];
        } else {
            parent = [arcFile stringByDeletingLastPathComponent];
            if (![parent length] || !isInsideRoot(parent)) return;
            exited = [[LMFSReal(arcFile) copy] autorelease];
        }
        [self navigate:parent record:YES];
        for (NSUInteger i = 0; i < [items count]; i++) {
            FSNode *n = [items objectAtIndex:i];
            if ([resolveBrowsePath([n path]) isEqual:exited]) {
                [self select:n];
                [self scrollSelectionIntoView:i];
                [self ensureColumnVisible];
                break;
            }
        }
        return;
    }
    NSString *root = remoteRoot(cur) ?: continuityMountRoot(cur) ?: navigationRoot();
    if (![cur length] || [cur isEqual:root]) return;
    NSString *parent = [cur stringByDeletingLastPathComponent];
    if (![parent length] || [parent isEqual:cur] || !isInsideRoot(parent)) return;
    NSString *exited = [[cur copy] autorelease];
    [self navigate:parent record:YES];
    for (NSUInteger i = 0; i < [items count]; i++) {
        FSNode *n = [items objectAtIndex:i];
        if ([LMFSReal([n path]) isEqual:exited]) {
            [self select:n];
            [self scrollSelectionIntoView:i];
            [self ensureColumnVisible];
            break;
        }
    }
}
- (void)goHome:(id)sender { (void)sender; [self navigate:documentsRoot() record:YES]; }

// --- Editable Path Bar & Copy Path ---

- (void)beginPathEdit:(id)sender
{
    if (sender != locationButton) [locationButton acknowledgePress];
    [self endRenameAndFocusSelf:NO];
    pathEditing = YES;
    pathEditError = NO;
    suppressNextPathCommit = NO;
    pathErrorSpring = (LMSpring){0};
    LMPalette p = LMPaletteCurrent();
    [pathField setTextColor:LMRawColor(p.ink)];
    [pathField setBackgroundColor:LMRawColor(p.controlBg)];
    [pathField setStringValue:[self inRecents] ? documentsRoot() : [self currentPath]];
    [self layoutControls];
    [[self window] makeFirstResponder:pathField];
    LMSyncTextFieldEditor(pathField);
    NSText *ed = [pathField currentEditor];
    if (ed) [ed setSelectedRange:NSMakeRange(0, [[pathField stringValue] length])];
    if (getenv("LUMEN_FILES_TEST")) {
        NSLog(@"FilesPath: edit %@", [self currentPath]);
    }
    [self setNeedsDisplay:YES];
}

- (void)refocusPathField
{
    if (!pathEditing) return;
    suppressNextPathCommit = NO;
    [[self window] makeFirstResponder:pathField];
    LMSyncTextFieldEditor(pathField);
    NSText *ed = [pathField currentEditor];
    if (ed) [ed setSelectedRange:NSMakeRange([[pathField stringValue] length], 0)];
    [pathContainer setNeedsDisplay:YES];
    [self setNeedsDisplay:YES];
}

- (void)endPathEditAndFocusSelf:(BOOL)focusSelf
{
    if (!pathEditing) return;
    pathEditing = NO;
    pathEditError = NO;
    pathErrorSpring = (LMSpring){0};
    pathContainer->hasError = NO;
    pathContainer->focused = NO;
    [self layoutControls];
    if (focusSelf) [[self window] makeFirstResponder:self];
    if (pendingWatchRefresh) {
        pendingWatchRefresh = NO;
        [self scheduleWatchRefreshWithDelay:0.05];
    }
    [self setNeedsDisplay:YES];
}

- (void)commitPathEdit:(id)sender
{
    if (sender != pathGoButton && sender != pathField) [pathGoButton acknowledgePress];
    if (suppressNextPathCommit) {
        suppressNextPathCommit = NO;
        return;
    }
    if (!pathEditing || committingPathEdit) return;
    committingPathEdit = YES;
    NSString *raw = [pathField stringValue] ?: @"";
    NSString *address = [raw stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    if (installedSession() && serverLocation(address)) {
        committingPathEdit = NO;
        [self endPathEditAndFocusSelf:YES];
        [pathField setStringValue:@""];
        [self openServerAddress:address];
        return;
    }
    NSString *target = normalizeUserPathInput(raw, [self inRecents] ? documentsRoot() : [self currentPath]);
    if (![target length]) {
        committingPathEdit = NO;
        [self endPathEditAndFocusSelf:YES];
        return;
    }
    if (!isInsideRoot(target)) {
        pathEditError = YES;
        pathContainer->hasError = YES;
        committingPathEdit = NO;
        LMSpringImpulse(&pathErrorSpring, 140.0, LMMotionNow(), LMReducedMotion());
        [self showStatus:@"Path is outside workspace"];
        [self layoutControls];
        [pathContainer setNeedsDisplay:YES];
        [self performSelector:@selector(refocusPathField) withObject:nil afterDelay:0.0];
        return;
    }
    if (LMArchiveIsVirtualPath(target)) {
        FSNode *vn = [LMFSNode nodeWithPath:target];
        if (!vn || ![vn isValid]) {
            pathEditError = YES;
            pathContainer->hasError = YES;
            committingPathEdit = NO;
            LMSpringImpulse(&pathErrorSpring, 140.0, LMMotionNow(), LMReducedMotion());
            [self showStatus:@"Entry not found in archive"];
            if (getenv("LUMEN_FILES_TEST")) NSLog(@"FilesPath: invalid %@", raw);
            [self layoutControls];
            [pathContainer setNeedsDisplay:YES];
            [self performSelector:@selector(refocusPathField) withObject:nil afterDelay:0.0];
            return;
        }
        committingPathEdit = NO;
        [self endPathEditAndFocusSelf:YES];
        if ([vn isDirectory]) {
            [self navigate:[vn path] record:YES];
        } else {
            [self navigate:[vn parentPath] record:YES];
            for (NSUInteger i = 0; i < [items count]; i++) {
                FSNode *n = [items objectAtIndex:i];
                if ([[n path] isEqual:[vn path]]) {
                    [self select:n];
                    [self scrollSelectionIntoView:i];
                    break;
                }
            }
        }
        return;
    }
    // A place that has not said yet is gone to, like a folder. The pane
    // there says how the wait stands and what it turned out to be.
    BOOL isDir = LMFSUnknown(target);
    if (!isDir && !LMFSExists(target, &isDir)) {
        // That is what the listing of its folder says, which can be older than
        // the place looked for. The disk is asked too, and decides.
        LMDiskAsk *said = [[LMDisk shared] known:@"stat" path:[target stringByStandardizingPath]];
        if (said && ![said isFinished] && [said waited] < LMDiskSilence) {
            committingPathEdit = NO;
            NSString *looking = [NSString stringWithFormat:@"Looking for “%@”…", [target lastPathComponent]];
            if ([said waited] > .4 && ![statusMessage isEqual:looking]) [self showStatus:looking];
            [self refocusPathField];
            NSString *typed = [[raw copy] autorelease];
            [NSObject cancelPreviousPerformRequestsWithTarget:self selector:@selector(commitPathAgain:) object:typed];
            [self performSelector:@selector(commitPathAgain:) withObject:typed afterDelay:.1];
            return;
        }
        pathEditError = YES;
        pathContainer->hasError = YES;
        committingPathEdit = NO;
        LMSpringImpulse(&pathErrorSpring, 140.0, LMMotionNow(), LMReducedMotion());
        [self showStatus:@"Folder not found"];
        if (getenv("LUMEN_FILES_TEST")) NSLog(@"FilesPath: invalid %@", raw);
        [self layoutControls];
        [pathContainer setNeedsDisplay:YES];
        [self performSelector:@selector(refocusPathField) withObject:nil afterDelay:0.0];
        return;
    }

    committingPathEdit = NO;
    [self endPathEditAndFocusSelf:YES];

    if (isDir) {
        [self navigate:target record:YES];
        if (getenv("LUMEN_FILES_TEST")) NSLog(@"FilesPath: navigated %@", target);
    } else if (LMArchiveIsFilename(target) && LMFSArchive(target, NULL, NULL) != nil) {
        NSString *vroot = LMArchiveVirtualRootPath(target);
        [self navigate:vroot record:YES];
        if (getenv("LUMEN_FILES_TEST")) NSLog(@"FilesPath: navigated %@", vroot);
    } else {
        [self revealFile:target];
    }
}

- (void)commitPathAgain:(NSString *)typed
{
    if (pathEditing && [[pathField stringValue] isEqual:typed]) [self commitPathEdit:pathField];
}

- (void)revealFile:(NSString *)target
{
    NSString *parent = [target stringByDeletingLastPathComponent];
    if ([[target lastPathComponent] hasPrefix:@"."] && !showHidden) {
        showHidden = YES;
        [self persistState];
    }
    [self navigate:parent record:YES];
    // Its folder may still be on its way: the file is selected when it is listed.
    [self revealWhenListed:target];
    if (getenv("LUMEN_FILES_TEST")) NSLog(@"FilesPath: revealed %@", target);
}

- (void)completePathInput
{
    if (!pathEditing) return;
    NSString *raw = [pathField stringValue] ?: @"";
    BOOL tildePrefix = [raw hasPrefix:@"~/"];
    NSString *home = installedSession() ? NSHomeDirectory() : documentsRoot();
    NSString *expanded = raw;
    if (tildePrefix) {
        expanded = [home stringByAppendingPathComponent:[raw substringFromIndex:2]];
    } else if (![expanded isAbsolutePath]) {
        expanded = [([self inRecents] ? documentsRoot() : [self currentPath]) stringByAppendingPathComponent:expanded];
    }

    NSString *dir = nil;
    NSString *prefix = @"";
    if ([raw hasSuffix:@"/"]) {
        dir = expanded;
    } else {
        dir = [expanded stringByDeletingLastPathComponent];
        prefix = [expanded lastPathComponent];
    }
    if (![dir length]) dir = @"/";

    // What the folder has said so far. A late one completes on the next Tab.
    NSArray *entries = [LMFSNode nodesInFolder:dir];
    if (![entries count]) return;

    BOOL matchHidden = showHidden || [prefix hasPrefix:@"."];
    NSMutableArray *dirMatches = [NSMutableArray array];
    NSMutableArray *fileMatches = [NSMutableArray array];
    for (LMFSNode *entry in entries) {
        NSString *name = [entry name];
        if (!matchHidden && [name hasPrefix:@"."]) continue;
        if (![prefix length] || [[name lowercaseString] hasPrefix:[prefix lowercaseString]]) {
            NSString *full = [dir stringByAppendingPathComponent:name];
            if (!isInsideRoot(full)) continue;
            BOOL isDir = [entry isDirectory];
            if ([entry isLink]) LMFSExists(full, &isDir);
            if (isDir) [dirMatches addObject:name];
            else [fileMatches addObject:name];
        }
    }
    NSArray *matches = [dirMatches count] ? dirMatches : fileMatches;
    if (![matches count]) return;

    NSString *common = [matches objectAtIndex:0];
    for (NSUInteger i = 1; i < [matches count]; i++) {
        NSString *other = [matches objectAtIndex:i];
        NSUInteger maxLen = MIN([common length], [other length]);
        NSUInteger k = 0;
        while (k < maxLen && [common characterAtIndex:k] == [other characterAtIndex:k]) k++;
        common = [common substringToIndex:k];
    }
    if (![common length]) return;

    NSString *completed = [dir stringByAppendingPathComponent:common];
    BOOL isDir = NO;
    if ([matches count] == 1 && LMFSExists(completed, &isDir) && isDir) {
        completed = [completed stringByAppendingString:@"/"];
    }
    if (tildePrefix && [completed hasPrefix:home]) {
        NSString *rest = [completed substringFromIndex:[home length]];
        completed = [@"~" stringByAppendingString:rest];
    }
    [pathField setStringValue:completed];
    NSText *ed = [pathField currentEditor];
    if (ed) {
        [ed setString:completed];
        [ed setSelectedRange:NSMakeRange([completed length], 0)];
    }
    if ([matches count] > 1) {
        [self showStatus:[NSString stringWithFormat:@"%lu matches", (unsigned long)[matches count]]];
    }
}

- (void)copyPathString:(NSString *)text label:(NSString *)label
{
    if (![text length]) return;
    NSPasteboard *pb = [NSPasteboard generalPasteboard];
    [pb declareTypes:[NSArray arrayWithObject:NSStringPboardType] owner:nil];
    [pb setString:text forType:NSStringPboardType];
    [clipboardPaths removeAllObjects];
    clipboardIsCut = NO;
    clipboardChangeCount = -1;
    [self showStatus:label ?: @"Copied path"];
    if (getenv("LUMEN_FILES_TEST")) {
        NSLog(@"FilesCopyPath: %@", text);
    }
}

- (void)copyPath:(id)sender
{
    if ([self inRecents] && !selection) return;
    if (sender != copyLocationButton) [copyLocationButton acknowledgePress];
    NSArray *sel = [self selectedNodes];
    if ([sel count] > 1) {
        NSMutableArray *lines = [NSMutableArray arrayWithCapacity:[sel count]];
        for (FSNode *n in sel) [lines addObject:[n path]];
        [self copyPathString:[lines componentsJoinedByString:@"\n"]
                       label:[NSString stringWithFormat:@"Copied %lu paths", (unsigned long)[lines count]]];
    } else if ([sel count] == 1) {
        FSNode *n = [sel objectAtIndex:0];
        [self copyPathString:[n path] label:@"Copied path"];
    } else {
        [self copyPathString:[self currentPath] label:@"Copied folder path"];
    }
}

- (void)copyContextPath:(id)sender
{
    (void)sender;
    NSString *target = contextTargetPath ?: [self currentPath];
    [self copyPathString:target label:@"Copied path"];
}

- (NSString *)dockPinnableFolderPath:(NSString *)candidate
{
    if ([candidate isEqual:FilesRecents] || LMArchiveIsVirtualPath(candidate)) return nil;
    NSString *norm = lumenDockNormalizeFolder(candidate);
    if (!norm || isTrashDirectory(norm)) return nil;
    BOOL isDir = NO;
    if (!LMFSExists(norm, &isDir) || !isDir) return nil;
    return norm;
}

- (void)applyTogglePinDockForPath:(NSString *)rawPath
{
    NSString *path = [self dockPinnableFolderPath:rawPath];
    if (!path) return;
    BOOL pinnedNow = NO;
    if (!lumenToggleFolderPinnedToDock(path, &pinnedNow)) {
        [self showStatus:@"Could not update Dock pins"];
        return;
    }
    NSString *name = [self favoriteName:path];
    [self showStatus:[NSString stringWithFormat:pinnedNow ? @"Pinned %@ to Dock" : @"Unpinned %@ from Dock", name]];
    if (getenv("LUMEN_FILES_TEST")) {
        NSLog(@"FilesDockPin: %@ %@", pinnedNow ? @"pinned" : @"unpinned", path);
    }
}

- (void)togglePinDock:(id)sender
{
    [self applyTogglePinDockForPath:[self pinnableFolderPath]];
}

- (void)toggleContextPinDock:(id)sender
{
    [self applyTogglePinDockForPath:contextTargetPath];
}

// Widgets can bind a local folder, note, calendar or contact card.
- (NSString *)keepableDesktopPath:(NSString *)candidate
{
    return [self localDesktopPath:candidate
                            kinds:[NSArray arrayWithObjects:@"md", @"txt", @"ics", @"vcf", nil]];
}

// A local, non-Trash folder or file of one of the given kinds, resolved.
- (NSString *)localDesktopPath:(NSString *)candidate kinds:(NSArray *)kinds
{
    if (![candidate length] || [candidate isEqual:FilesRecents] || LMArchiveIsVirtualPath(candidate)) return nil;
    NSString *real = LMFSReal(candidate);
    if (!isInsideRoot(real) || remoteRoot(real) || continuityMountRoot(real)) return nil;
    for (NSString *parent = real; [parent length] > 1; parent = [parent stringByDeletingLastPathComponent])
        if (isTrashDirectory(parent)) return nil;
    BOOL isDir = NO;
    if (!LMFSExists(real, &isDir)) return nil;
    return isDir || [kinds containsObject:[[real pathExtension] lowercaseString]] ? real : nil;
}

// The single selected item, or the folder being viewed when nothing is selected.
- (NSString *)selectedDesktopPath
{
    NSArray *nodes = [self selectedNodes];
    if ([nodes count] > 1) return nil;
    return [self keepableDesktopPath:[nodes count] ? [[nodes firstObject] path] : [self currentPath]];
}

- (void)applyKeepOnDesktopForPath:(NSString *)path
{
    if (!path) return;
    [[LMSend widget:LMWidgetBindRequest(path) target:self then:@selector(keptOnDesktop:)] setContext:path];
}

- (void)widgetPreviewed:(LMSend *)sent
{
    if ([sent widgetResult] == LMWidgetSendFailed)
        [self showStatus:[[[[sent context] pathExtension] lowercaseString] isEqual:@"lumenfolio"]
            ? @"Could not open Appearance" : @"Could not reach Widgets"];
    if (getenv("LUMEN_FILES_TEST")) NSLog(@"FilesWidgetPreview: result=%d path=%@", [sent widgetResult], [sent context]);
}

- (void)keptOnDesktop:(LMSend *)sent
{
    int result = [sent widgetResult];
    NSString *path = [sent context], *name = [self favoriteName:path];
    [self showStatus:result == 1 ? [NSString stringWithFormat:@"Sent %@ to the Desktop", name]
        : result == 2 ? [NSString stringWithFormat:@"%@ will appear when Widgets is running", name]
        : @"Could not reach Widgets"];
    if (getenv("LUMEN_FILES_TEST")) NSLog(@"FilesKeepOnDesktop: result=%d path=%@", result, path);
}

- (void)keepOnDesktop:(id)sender
{
    (void)sender;
    [self applyKeepOnDesktopForPath:[self selectedDesktopPath]];
}

- (void)keepContextOnDesktop:(id)sender
{
    (void)sender;
    [self applyKeepOnDesktopForPath:[self keepableDesktopPath:contextTargetPath]];
}

- (void)openContextPathInNewTab:(id)sender
{
    (void)sender;
    if (contextTargetPath) [self openNewTabAtPath:contextTargetPath];
}

// --- Inline Rename & New Folder ---

- (NSRect)renameFieldRectForNode:(FSNode *)node
{
    FilesTab *tab = [self activeTab];
    FilesViewMode vm = tab ? tab->viewMode : ViewList;
    NSString *nodeReal = LMFSReal([node path]);
    CGFloat top = [self contentTop], startX = [self contentStartX];

    if (vm == ViewColumns) {
        CGFloat colW = [self columnWidth];
        CGFloat scrollX = tab ? tab->columnScrollX : 0;
        NSArray *colPaths = [self columnPaths];
        NSString *parentReal = LMFSReal([nodeReal stringByDeletingLastPathComponent]);
        NSUInteger colIdx = [colPaths indexOfObject:parentReal];
        if (colIdx != NSNotFound) {
            NSArray *colNodes = [self nodesForColumnPath:parentReal atIndex:colIdx];
            for (NSUInteger i = 0; i < [colNodes count]; i++) {
                if ([LMFSReal([[colNodes objectAtIndex:i] path]) isEqual:nodeReal]) {
                    CGFloat colX = startX + colIdx * colW - scrollX;
                    CGFloat colOff = [self columnOffsetForPath:parentReal];
                    CGFloat y = top + 32 + i * 34 - colOff;
                    return NSMakeRect(colX + 34, y + 3, MAX(80, colW - 50), 25);
                }
            }
        }
    }

    NSUInteger idx = NSNotFound;
    for (NSUInteger i = 0; i < [items count]; i++) {
        if ([LMFSReal([[items objectAtIndex:i] path]) isEqual:nodeReal]) {
            idx = i;
            break;
        }
    }
    if (idx == NSNotFound) return NSZeroRect;
    [self scrollSelectionIntoView:idx];
    NSRect r = [self itemRect:idx];
    if (vm == ViewGrid) {
        return NSMakeRect(NSMinX(r) + 4, NSMinY(r) + [self gridIconSize] + 17, MAX(0, NSWidth(r) - 8), 24);
    }
    [self layoutList];
    CGFloat kindX = startX + [listColumns pinnedWidth];
    return NSMakeRect(startX + 57, NSMinY(r) + 8, MAX(48, kindX - startX - 69), 25);
}

- (void)beginRenameSelected:(id)sender
{
    if ([self inRecents]) return;
    (void)sender;
    if (isTrashDirectory([self currentPath])) return;
    NSArray *sel = [self selectedNodes];
    if ([sel count] != 1) return;
    FSNode *node = [sel objectAtIndex:0];
    if ([node isLink] || isProtectedItemPath([node path])) return;
    NSString *parent = [[node path] stringByDeletingLastPathComponent];
    if (![[LMFSNode nodeWithPath:parent] isWritable]) {
        [self showStatus:@"Folder is read-only"];
        return;
    }

    [self endPathEditAndFocusSelf:NO];
    NSRect box = [self renameFieldRectForNode:node];
    if (NSIsEmptyRect(box)) return;

    [renamingPath release];
    renamingPath = [LMFSReal([node path]) copy];
    renamingRect = box;
    renameError = NO;
    renameErrorSpring = (LMSpring){0};
    suppressNextRenameCommit = NO;

    LMPalette p = LMPaletteCurrent();
    FilesTab *tab = [self activeTab];
    CGFloat fontSize = (tab && tab->viewMode != ViewList) ? 12.0 : 13.0;
    [inlineEditField setFont:LMFont(fontSize, NO)];
    [inlineEditField setTextColor:LMRawColor(p.ink)];
    [inlineEditField setBackgroundColor:LMRawColor(p.controlBg)];
    [inlineEditField setFrame:NSMakeRect(NSMinX(box) + 5, NSMinY(box) + 3, MAX(40, NSWidth(box) - 10), NSHeight(box) - 5)];
    NSString *name = [node name];
    [inlineEditField setStringValue:name];
    // What the item is now, so a rename never lands on another that took its place.
    [renameStamp release]; renameStamp = nil;
    [[LMDisk shared] carryOut:filesStampWork path:renamingPath context:nil target:self then:@selector(renameStamped:)];
    [inlineEditField setHidden:NO];
    [[self window] makeFirstResponder:inlineEditField];
    LMSyncTextFieldEditor(inlineEditField);

    NSText *ed = [inlineEditField currentEditor];
    if (ed) {
        NSUInteger selLen = [name length];
        NSString *arcSuffix = ![node isDirectory] ? LMArchiveSuffixForFilename(name) : nil;
        if (arcSuffix && [name length] > [arcSuffix length]) {
            selLen = [name length] - [arcSuffix length];
        } else if (![node isDirectory] && ![name hasPrefix:@"."]) {
            NSRange dot = [name rangeOfString:@"." options:NSBackwardsSearch];
            if (dot.location != NSNotFound && dot.location > 0) selLen = dot.location;
        }
        [ed setSelectedRange:NSMakeRange(0, selLen)];
    }
    if (getenv("LUMEN_FILES_TEST")) {
        NSLog(@"FilesRename: begin %@", name);
    }
    [self setNeedsDisplay:YES];
}

- (void)renameStamped:(LMDiskAsk *)ask
{
    if (![renamingPath isEqual:[ask path]] || committingRename) return;
    [renameStamp release]; renameStamp = [[ask answer] copy];
}

- (void)refocusInlineEditField
{
    if (!renamingPath) return;
    suppressNextRenameCommit = NO;
    [[self window] makeFirstResponder:inlineEditField];
    LMSyncTextFieldEditor(inlineEditField);
    [self setNeedsDisplay:YES];
}

- (void)endRenameAndFocusSelf:(BOOL)focusSelf
{
    if (!renamingPath) return;
    [renamingPath release];
    renamingPath = nil;
    renamingRect = NSZeroRect;
    renameError = NO;
    renameErrorSpring = (LMSpring){0};
    [inlineEditField setHidden:YES];
    if (focusSelf) [[self window] makeFirstResponder:self];
    [self rebuildKeyViewLoop];
    if (pendingWatchRefresh) {
        pendingWatchRefresh = NO;
        [self scheduleWatchRefreshWithDelay:0.05];
    }
    [self setNeedsDisplay:YES];
}

- (void)commitRename:(id)sender
{
    (void)sender;
    if (suppressNextRenameCommit) {
        suppressNextRenameCommit = NO;
        return;
    }
    if (!renamingPath || committingRename) return;
    if ([FilesActivity shared]->registration) { [self showStatus:@"Finish the current transfer before renaming."]; return; }
    committingRename = YES;
    NSString *oldPath = [[renamingPath retain] autorelease];
    NSString *oldName = [oldPath lastPathComponent];
    NSString *newName = [[inlineEditField stringValue] stringByTrimmingCharactersInSet:[NSCharacterSet newlineCharacterSet]];
    newName = nameWithOneEnding(newName, oldName);

    if (![newName length] || [newName isEqual:oldName]) {
        committingRename = NO;
        [self endRenameAndFocusSelf:YES];
        return;
    }
    if ([newName isEqual:@"."] || [newName isEqual:@".."] || [newName rangeOfString:@"/"].location != NSNotFound) {
        renameError = YES;
        committingRename = NO;
        LMSpringImpulse(&renameErrorSpring, 120.0, LMMotionNow(), LMReducedMotion());
        [self showStatus:@"A name can’t contain a slash or be a single dot."];
        [self performSelector:@selector(refocusInlineEditField) withObject:nil afterDelay:0.0];
        return;
    }

    NSString *parent = [oldPath stringByDeletingLastPathComponent];
    NSString *newPath = [parent stringByAppendingPathComponent:newName];
    // The disk renames it on a reader thread. A prompt one has answered
    // before this returns. A late one leaves the name in its field meanwhile.
    [[LMDisk shared] carryOut:filesRenameWork path:oldPath
        context:[NSArray arrayWithObjects:newPath, renameStamp ?: (id)[NSNull null], nil]
        target:self then:@selector(renamed:)];
    if (committingRename) [self showStatus:@"Renaming…"];
}

- (void)renamed:(LMDiskAsk *)ask
{
    NSString *oldPath = [ask path], *newPath = [ask->context objectAtIndex:0];
    NSString *oldName = [oldPath lastPathComponent], *newName = [newPath lastPathComponent];
    BOOL here = [renamingPath isEqual:oldPath];
    committingRename = NO;
    if ([ask failureCode] == EEXIST) {
        [self showStatus:[NSString stringWithFormat:@"“%@” is already here. Choose another name.", newName]];
        if (!here) return;
        renameError = YES;
        LMSpringImpulse(&renameErrorSpring, 120.0, LMMotionNow(), LMReducedMotion());
        [self performSelector:@selector(refocusInlineEditField) withObject:nil afterDelay:0.0];
        return;
    }
    if (here) [self endRenameAndFocusSelf:YES];
    if ([ask failureCode]) {
        [self showStatus:[ask failureCode] == EBUSY
            ? [NSString stringWithFormat:@"“%@” changed meanwhile. Try renaming it again.", oldName]
            : filesTrouble([ask failureCode], [ask failureCode] == ENOENT,
                [ask failureCode] == ENOENT ? oldName : newName, LMWaitNameOf([oldPath stringByDeletingLastPathComponent]))];
        return;
    }

    [undoBatches addObject:[NSArray arrayWithObject:[FilesTransfer from:newPath to:oldPath operation:FilesMove
        revision:[[ask answer] objectAtIndex:0] destinationID:[[ask answer] objectAtIndex:1]]]];
    [redoBatches removeAllObjects];
    if ([newName hasPrefix:@"."] && !showHidden) {
        showHidden = YES;
    }
    NSUInteger pinIdx = [favoritePaths indexOfObject:oldPath];
    if (pinIdx != NSNotFound) {
        [favoritePaths replaceObjectAtIndex:pinIdx withObject:newPath];
        [self saveFavorites];
    }
    if (lumenMigrateFolderViewPaths(oldPath, newPath)) {
        [self persistState];
    }
    [[LMDisk shared] outdate:[oldPath stringByDeletingLastPathComponent]];
    [[NSNotificationCenter defaultCenter] postNotificationName:@"FilesMutationFinished" object:self];
    [self revealWhenListed:newPath];
    [self showStatus:[NSString stringWithFormat:@"Renamed to %@", newName]];
    if (getenv("LUMEN_FILES_TEST")) {
        NSLog(@"FilesRename: %@ -> %@", oldName, newName);
    }
}

- (void)createNewFolder:(id)sender
{
    if ([self inRecents]) return;
    (void)sender;
    if (isTrashDirectory([self currentPath])) return;
    if ([FilesActivity shared]->registration) { [self showActivity:self]; return; }
    NSString *dir = LMFSReal([self currentPath]);
    if (!isInsideRoot(dir) || ![[LMFSNode nodeWithPath:dir] isWritable]) {
        [self showStatus:@"Folder is read-only"];
        return;
    }
    [self endPathEditAndFocusSelf:NO];
    [self endRenameAndFocusSelf:NO];
    if ([[searchField stringValue] length] > 0) [self clearSearch:self];

    [[LMDisk shared] carryOut:filesNewFolderWork path:dir context:nil target:self then:@selector(folderMade:)];
}

- (void)folderMade:(LMDiskAsk *)ask
{
    NSString *target = [[ask answer] objectAtIndex:0];
    if (!target) {
        [self showStatus:filesTrouble([ask failureCode], NO, @"Untitled Folder", LMWaitNameOf([ask path]))];
        return;
    }
    [[LMDisk shared] outdate:[ask path]];
    [[NSNotificationCenter defaultCenter] postNotificationName:@"FilesMutationFinished" object:self];
    [undoBatches addObject:[NSArray arrayWithObject:[FilesTransfer from:target to:nil operation:FilesTrash
        revision:[[ask answer] lastObject] destinationID:nil]]];
    [redoBatches removeAllObjects];
    if (getenv("LUMEN_FILES_TEST")) {
        NSLog(@"FilesNewFolder: %@", [target lastPathComponent]);
    }
    [self showStatus:[NSString stringWithFormat:@"Created %@", [target lastPathComponent]]];
    // Its name is opened for typing as soon as the folder lists it.
    renameRevealed = YES;
    [self revealWhenListed:target];
}

// --- Clipboard, Duplicate, Trash, Delete & Hidden Files ---

- (NSArray *)clipboardSourcePaths:(BOOL *)outIsCut
{
    if (outIsCut) *outIsCut = NO;
    NSPasteboard *pb = [NSPasteboard generalPasteboard];
    if ([clipboardPaths count] > 0 && clipboardChangeCount == [pb changeCount]) {
        if (outIsCut) *outIsCut = clipboardIsCut;
        return [[clipboardPaths copy] autorelease];
    }
    NSArray *pbPaths = [pb propertyListForType:NSFilenamesPboardType];
    if ([pbPaths isKindOfClass:[NSArray class]] && [pbPaths count] > 0) {
        return pbPaths;
    }
    return nil;
}

- (BOOL)hasClipboardFiles
{
    return [[[NSPasteboard generalPasteboard] types] containsObject:NSFilenamesPboardType];
}

- (void)pasteboardChangedOwner:(NSPasteboard *)board
{
    if (clipboardChangeCount != [board changeCount]) {
        [clipboardPaths removeAllObjects];
        clipboardIsCut = NO;
        [self setNeedsDisplay:YES];
    }
}

- (void)stageClipboardWithCut:(BOOL)isCut
{
    NSArray *sel = [self selectedNodes];
    if (![sel count]) return;
    NSMutableArray *staged = [NSMutableArray array];
    for (FSNode *n in sel) {
        NSString *real = resolveBrowsePath([n path]);
        if (isCut && ([n isLink] || isProtectedItemPath(real) || driveRoot(real))) continue;
        [staged addObject:real];
    }
    if (isCut && [staged count] != [sel count]) {
        [self showStatus:@"Selection includes protected items. No items cut."];
        return;
    }
    if (![staged count]) {
        [self showStatus:isCut ? @"Cannot cut protected items" : @"Nothing to copy"];
        return;
    }
    [self stagePaths:staged cut:isCut];
}

- (void)stagePaths:(NSArray *)staged cut:(BOOL)isCut
{
    NSPasteboard *pb = [NSPasteboard generalPasteboard];
    [pb declareTypes:[NSArray arrayWithObjects:NSFilenamesPboardType, NSStringPboardType, nil] owner:self];
    if (![pb setPropertyList:staged forType:NSFilenamesPboardType]) {
        [self showStatus:@"Could not copy file names"];
        return;
    }
    [pb setString:[staged componentsJoinedByString:@"\n"] forType:NSStringPboardType];
    [clipboardPaths setArray:staged];
    [clipboardRevisions release]; clipboardRevisions = [[self revisionsForPaths:staged] retain];
    clipboardIsCut = isCut;
    clipboardChangeCount = [pb changeCount];

    NSString *verb = isCut ? @"Cut" : @"Copied";
    NSString *what = ([staged count] == 1)
        ? [[staged objectAtIndex:0] lastPathComponent]
        : [NSString stringWithFormat:@"%lu items", (unsigned long)[staged count]];
    [self showStatus:[NSString stringWithFormat:@"%@ %@", verb, what]];
    if (getenv("LUMEN_FILES_TEST")) {
        NSLog(@"FilesClipboard: %@ %lu (%@)", isCut ? @"cut" : @"copy", (unsigned long)[staged count], what);
    }
    [self setNeedsDisplay:YES];
}

- (void)copy:(id)sender
{
    (void)sender;
    [self stageClipboardWithCut:NO];
}

- (void)cut:(id)sender
{
    if ([self inRecents]) return;
    (void)sender;
    [self stageClipboardWithCut:YES];
}

- (void)pasteIntoDirectory:(NSString *)destDir
{
    if (![destDir length] || isTrashDirectory(destDir)) return;
    NSString *realDest = LMFSReal(destDir);
    BOOL isDir = NO;
    if (!isInsideRoot(realDest) || !LMFSExists(realDest, &isDir) || !isDir || ![[LMFSNode nodeWithPath:realDest] isWritable]) {
        [self showStatus:@"Destination folder is not writable"];
        return;
    }

    BOOL isCut = NO;
    NSArray *sources = [self clipboardSourcePaths:&isCut];
    if (![sources count]) return;

    [self transfer:sources to:realDest move:isCut origin:@"Paste"];
}

- (void)paste:(id)sender
{
    if ([self inRecents]) return;
    (void)sender;
    [self pasteIntoDirectory:[self currentPath]];
}

- (void)pasteIntoContextDir:(id)sender
{
    (void)sender;
    if (contextTargetPath) [self pasteIntoDirectory:contextTargetPath];
}

- (void)copyContextItem:(id)sender
{
    (void)sender;
    if (contextTargetPath)
        [self stagePaths:[NSArray arrayWithObject:LMFSReal(contextTargetPath)] cut:NO];
}

- (void)openContextPath:(id)sender
{
    (void)sender;
    if (contextTargetPath) [self navigate:contextTargetPath record:YES];
}

- (void)emptyContextTrash:(id)sender
{
    (void)sender;
    if (contextTargetPath && isTrashDirectory(contextTargetPath))
        [self reviewDeletion:[self everythingInTrash:contextTargetPath]];
}

- (void)duplicateSelected:(id)sender
{
    if ([self inRecents]) return;
    (void)sender;
    if (isTrashDirectory([self currentPath])) return;
    [self transfer:[[self selectedNodes] valueForKey:@"path"] to:nil move:NO origin:@"Duplicate"];
}

#import "FilesJobs.inc"

- (void)toggleHiddenFiles:(id)sender
{
    (void)sender;
    showHidden = !showHidden;
    [self persistState];
    [self refresh];
    [self showStatus:showHidden ? @"Showing hidden files" : @"Hiding hidden files"];
    if (getenv("LUMEN_FILES_TEST")) {
        NSLog(@"FilesHidden: %d", showHidden ? 1 : 0);
    }
}

- (void)thumbnailsDidUpdate:(NSNotification *)note
{
    (void)note;
    if (!showIconPreviews || ![[self window] isVisible] || [[self window] isMiniaturized]) return;
    [self setNeedsDisplay:YES];
}

- (void)iconPreviewsSettingChanged:(NSNotification *)note
{
    BOOL next = [[note object] boolValue];
    if (showIconPreviews == next) return;
    showIconPreviews = next;
    if (!showIconPreviews) [[FilesThumbnailManager shared] cancelOwner:self];
    [self setNeedsDisplay:YES];
}

- (void)toggleIconPreviews:(id)sender
{
    (void)sender;
    showIconPreviews = !showIconPreviews;
    [self persistState];
    if (!showIconPreviews) [[FilesThumbnailManager shared] cancelOwner:self];
    [[NSNotificationCenter defaultCenter] postNotificationName:@"FilesIconPreviewsChanged"
                                                        object:[NSNumber numberWithBool:showIconPreviews]];
    [self setNeedsDisplay:YES];
    [self showStatus:showIconPreviews ? @"Showing icon previews" : @"Hiding icon previews"];
    if (getenv("LUMEN_FILES_TEST")) {
        NSLog(@"FilesIconPreviews: %d", showIconPreviews ? 1 : 0);
    }
}

- (void)toggleRestoreTabs:(id)sender
{
    (void)sender;
    if (secondary || ![self shouldPersist]) return;
    restoreTabs = !restoreTabs;
    [self persistState];
    NSString *homeLabel = installedSession() ? @"Home" : [documentsRoot() lastPathComponent];
    [self showStatus:restoreTabs
        ? @"Will restore previous tabs on launch"
        : [NSString stringWithFormat:@"Will start in %@ on launch", homeLabel]];
    if (getenv("LUMEN_FILES_TEST")) {
        NSLog(@"FilesRestoreTabs: %@", restoreTabs ? @"on" : @"off");
    }
}

static BOOL filesIsPrintableNode(FSNode *node)
{
    if (!node || [node isDirectory] || [node isLink] || driveRoot([node path]) || LMArchiveIsVirtualPath([node path])) return NO;
    NSString *ext = extension(node);
    return isImageExtension(ext) || isTextExtension(ext);
}

static NSAttributedString *filesPaperRecolorAttributed(NSAttributedString *input)
{
    if (![input length]) return input;
    NSMutableAttributedString *out = [[input mutableCopy] autorelease];
    NSColor *paperInk = [NSColor colorWithCalibratedRed:0.10 green:0.13 blue:0.19 alpha:1.0];
    NSUInteger len = [out length];
    NSRange run;
    for (NSUInteger i = 0; i < len; i = NSMaxRange(run)) {
        NSColor *fg = [out attribute:NSForegroundColorAttributeName atIndex:i effectiveRange:&run];
        if (fg) {
            NSColor *rgb = [fg colorUsingColorSpaceName:NSCalibratedRGBColorSpace];
            if (rgb && ([rgb redComponent] * 0.2126 + [rgb greenComponent] * 0.7152 + [rgb blueComponent] * 0.0722) > 0.65) {
                [out addAttribute:NSForegroundColorAttributeName value:paperInk range:run];
            }
        } else {
            [out addAttribute:NSForegroundColorAttributeName value:paperInk range:run];
        }
    }
    return out;
}

- (void)printSelected:(id)sender
{
    (void)sender;
    if (LMWindowHasActiveSheet([self window])) return;
    NSArray *sel = [self selectedNodes];
    if ([sel count] != 1) return;
    FSNode *node = [sel objectAtIndex:0];
    if (!filesIsPrintableNode(node) || !isInsideRoot([node path])) return;
    if ([node fileSize] > FilesPictureLimit) {
        [self showStatus:@"File is too large to print directly from Files. Open it in its application."];
        return;
    }

    NSString *path = [node path];
    NSString *title = displayNodeName(node);
    NSString *ext = extension(node);
    id<LMPrintSource> src = nil;

    if (isImageExtension(ext)) {
        NSImage *img = [[[NSImage alloc] initWithContentsOfFile:path] autorelease];
        if (!img || [img size].width <= 0 || [img size].height <= 0) {
            [self showStatus:@"Could not decode image for printing."];
            return;
        }
        src = [LMImagePrintSource sourceWithTitle:title image:img];
    } else if ([ext isEqualToString:@"rtf"]) {
        NSData *raw = [NSData dataWithContentsOfFile:path];
        NSAttributedString *rtf = [raw length]
            ? [[[NSAttributedString alloc] initWithRTF:raw documentAttributes:NULL] autorelease] : nil;
        if (!rtf) {
            [self showStatus:@"Could not read Rich Text document."];
            return;
        }
        src = [LMTextPrintSource sourceWithTitle:title
                                  attributedText:filesPaperRecolorAttributed(rtf)
                                        subtitle:@"Rich Text"];
    } else {
        NSData *raw = [NSData dataWithContentsOfFile:path];
        NSString *text = filesTextIn(raw);
        if (!text) {
            [self showStatus:@"Could not read text file for printing."];
            return;
        }
        NSFont *mono = LMCodeFont(10.5, NO);
        if (isMarkdownExtension(ext)) {
            NSAttributedString *md = filesPaperRecolorAttributed(renderMarkdown(text));
            NSColor *paperInk = [NSColor colorWithCalibratedRed:0.10 green:0.13 blue:0.19 alpha:1.0];
            NSAttributedString *rawAttr = [[[NSAttributedString alloc] initWithString:text
                attributes:[NSDictionary dictionaryWithObjectsAndKeys:
                    mono, NSFontAttributeName, paperInk, NSForegroundColorAttributeName, nil]] autorelease];
            LMTextPrintSource *ts = [LMTextPrintSource sourceWithTitle:title attributedText:md subtitle:@"Markdown"];
            [ts setAlternateAttributedText:rawAttr
                               optionLabel:@"Format"
                              primaryTitle:@"Formatted Markdown"
                            alternateTitle:@"Markdown Source"
                              defaultIndex:0];
            src = ts;
        } else {
            src = [LMTextPrintSource sourceWithTitle:title
                                           plainText:text
                                                font:mono
                                   lineNumbersOption:isCodeExtension(ext)
                                  defaultLineNumbers:NO];
        }
    }

    if (!src) return;
    LMPrintSheet *ps = [LMPrintSheet presentIn:[self window] header:[self reviewHeaderHeight] source:src delegate:nil];
    if (ps) {
        CGFloat sc = MAX(1.0, MIN(2.0, [[NSUserDefaults standardUserDefaults] doubleForKey:@"LumenTextScale"]));
        [ps setTextScale:sc touch:NO rightToLeft:LMViewIsRTL(self)];
    }
}

// The menus are checked whole, once a second. Ask the disk once for all of their items.
- (BOOL)validateMenuItem:(NSMenuItem *)item
{
    [[LMDisk shared] rememberFor:0.25];
    @try { return [self isItemAvailable:item]; }
    @finally { [[LMDisk shared] rememberFor:0]; }
}

- (BOOL)isItemAvailable:(NSMenuItem *)item
{
    SEL action = [item action];
    if (LMWindowHasActiveSheet([self window])) return NO;
    if (sel_isEqual(action, @selector(zoomIn:)) || sel_isEqual(action, @selector(zoomOut:)) ||
        sel_isEqual(action, @selector(resetZoom:)) || sel_isEqual(action, @selector(fitPreview:)))
        return [self validateZoomItem:item];
    if (sel_isEqual(action,@selector(undoFiles:)) || sel_isEqual(action,@selector(redoFiles:))) {
        BOOL redo = sel_isEqual(action,@selector(redoFiles:));
        NSArray *batch = [(redo ? redoBatches : undoBatches) lastObject];
        NSString *title = redo ? @"Redo" : @"Undo";
        if ([batch count]) {
            id firstObj = [batch firstObject];
            if ([firstObj isKindOfClass:[FilesHistoryUndoTransfer class]]) {
                title = [title stringByAppendingString:((FilesHistoryUndoTransfer *)firstObj)->isReplace ? @" Replace" : @" Restore"];
            } else {
                FilesOperation op = ((FilesTransfer *)firstObj)->originalOperation;
                NSString *verb = op == FilesCopy ? @"Copy" : op == FilesMove ? @"Move"
                    : op == FilesCompress ? @"Compress" : op == FilesExtract ? @"Extract"
                    : op == FilesReadImage ? @"Create Image of"
                    : op == FilesTrash ? @"Trash" : @"Restore";
                for (FilesTransfer *tItem in batch)
                    if (tItem->originalOperation != op) { verb = @"Transfer"; break; }
                title = [title stringByAppendingFormat:@" %@ %lu %@",verb,
                    (unsigned long)[batch count],[batch count] == 1 ? @"Item" : @"Items"];
            }
        }
        [item setTitle:title];
        return [batch count] && ![FilesActivity shared]->registration && ![[[self window] firstResponder] isKindOfClass:[NSTextView class]];
    }
    if (sel_isEqual(action, @selector(toggleHistoryMode:))) {
        [item setTitle:historyActive ? @"Exit File History" : @"Browse File History"];
        return ![self inRecents] && !isTrashDirectory([self currentPath]) && ![self isBrowsingArchive];
    }
    if (sel_isEqual(action, @selector(compareSelectedWithCurrent:))) {
        return [self canCompareSelectedWithCurrent];
    }
    if (sel_isEqual(action, @selector(restoreHistoryDefault:)) ||
        sel_isEqual(action, @selector(restoreHistoryCopy:)) ||
        sel_isEqual(action, @selector(restoreHistoryToFolder:))) {
        return historyActive && [[self restorableHistoryItems] count] > 0;
    }
    if (sel_isEqual(action,@selector(retryFailed:))) return [[FilesActivity shared] canRetry];
    if (sel_isEqual(action,@selector(sendToNotes:))) return [self notesReference] != nil;
    if (sel_isEqual(action,@selector(openBeside:))) return [[collection selectedKeys] count] == 1;
    if (sel_isEqual(action,@selector(restoreSelectedFromTrash:))) return isTrashDirectory([self currentPath]) && selection;
    if (sel_isEqual(action,@selector(emptyTrash:))) return isTrashDirectory([self currentPath]) && [self trashHoldsAnything:[self currentPath]];
    if (sel_isEqual(action,@selector(showUnreadable:)))
        return ![self inRecents] && [LMFSNode stateOfFolder:resolveBrowsePath([self currentPath])].unreadable > 0;
    FilesTab *tab = [self activeTab];
    NSArray *sel = [self selectedNodes];
    BOOL hasSel = [sel count] > 0;
    BOOL singleSel = [sel count] == 1;
    BOOL anyModifiable = NO;
    for (FSNode *n in sel) {
        if (![n isLink] && !isProtectedItemPath([n path])) { anyModifiable = YES; break; }
    }
    BOOL inTrash = isTrashDirectory([self currentPath]);
    BOOL inArchive = [self isBrowsingArchive];
    BOOL inHistory = [self isBrowsingHistory];
    if (inHistory) {
        if (sel_isEqual(action,@selector(createNewFolder:)) || sel_isEqual(action,@selector(beginRenameSelected:)) ||
            sel_isEqual(action,@selector(trashSelected:)) || sel_isEqual(action,@selector(deleteSelectedPermanently:)) ||
            sel_isEqual(action,@selector(cut:)) || sel_isEqual(action,@selector(paste:)) ||
            sel_isEqual(action,@selector(duplicateSelected:)) || sel_isEqual(action,@selector(compressSelected:)) ||
            sel_isEqual(action,@selector(presentCreateArchiveSheet:)) || sel_isEqual(action,@selector(showUnreadable:)) ||
            sel_isEqual(action,@selector(extractSelectedHere:)) || sel_isEqual(action,@selector(presentExtractDestinationSheet:))) {
            return NO;
        }
    }
    if (sel_isEqual(action,@selector(forgetRecents:))) return [self inRecents] && hasSel;
    if ([self inRecents]) {
        if (sel_isEqual(action,@selector(goUp:))) { [item setTitle:@"Reveal in Folder"]; return singleSel; }
        if (sel_isEqual(action,@selector(searchFolder:))) { [item setTitle:@"Search Recents"]; return YES; }
        if (sel_isEqual(action,@selector(toggleQuickLook:))) return singleSel;
        if (sel_isEqual(action,@selector(copyPath:)) && !hasSel) return NO;
        if (sel_isEqual(action,@selector(setLayout:)) || sel_isEqual(action,@selector(chooseColumns:)) ||
            sel_isEqual(action,@selector(setSortMode:)) || sel_isEqual(action,@selector(searchSubfolders:)) ||
            sel_isEqual(action,@selector(useCurrentViewAsDefault:)) || sel_isEqual(action,@selector(resetCurrentFolderView:)) ||
            sel_isEqual(action,@selector(beginRenameSelected:)) || sel_isEqual(action,@selector(toggleHiddenFiles:)) ||
            sel_isEqual(action,@selector(togglePinDock:))) return NO;
        anyModifiable = NO;
    }
    if (sel_isEqual(action,@selector(goUp:))) [item setTitle:@"Enclosing Folder"];
    if (sel_isEqual(action,@selector(searchFolder:))) [item setTitle:@"Search This Folder"];
    BOOL writableDir = ![self inRecents] && !inArchive && [[LMFSNode nodeWithPath:[self currentPath]] isWritable];

    if (sel_isEqual(action, @selector(compressSelected:))) {
        NSArray *comp = [self compressibleSelectedPaths];
        if ([comp count] == 1) {
            [item setTitle:[NSString stringWithFormat:@"Compress “%@”", [[[comp firstObject] lastPathComponent] description]]];
        } else if ([comp count] > 1) {
            [item setTitle:[NSString stringWithFormat:@"Compress %lu Items", (unsigned long)[comp count]]];
        } else {
            [item setTitle:@"Compress"];
        }
        return [comp count] > 0 && ![FilesActivity shared]->registration;
    }
    if (sel_isEqual(action, @selector(presentCreateArchiveSheet:))) {
        return [[self compressibleSelectedPaths] count] > 0 && ![FilesActivity shared]->registration;
    }
    if (sel_isEqual(action, @selector(extractSelectedHere:))) {
        if (inArchive) {
            NSArray *vn = [self extractableSelectedVirtualNodes];
            [item setTitle:([vn count] > 0) ? @"Extract Selected" : @"Extract All"];
            return ![FilesActivity shared]->registration;
        }
        NSArray *arcs = [self extractableSelectedArchiveFiles];
        [item setTitle:([arcs count] > 1) ? [NSString stringWithFormat:@"Extract %lu Archives Here", (unsigned long)[arcs count]] : @"Extract Here"];
        return [arcs count] > 0 && ![FilesActivity shared]->registration;
    }
    if (sel_isEqual(action, @selector(presentExtractDestinationSheet:))) {
        if (inArchive) return ![FilesActivity shared]->registration;
        return [[self extractableSelectedArchiveFiles] count] > 0 && ![FilesActivity shared]->registration;
    }

    if (sel_isEqual(action, @selector(writeSelectedImage:))) return [self writableDiskImage] && ![FilesActivity shared]->registration;
    if (sel_isEqual(action, @selector(createDiskImage:)) || sel_isEqual(action, @selector(formatDrive:)))
        return installedSession() && ![FilesActivity shared]->registration;

    if (sel_isEqual(action, @selector(retryNavigation:))) return failedPath != nil || folderPhase == LMWaitFailed;
    if (sel_isEqual(action,@selector(raiseCurrentFavorite:)) || sel_isEqual(action,@selector(lowerCurrentFavorite:))) {
        NSUInteger i = [favoritePaths indexOfObject:[self currentPath]];
        return i != NSNotFound && (sel_isEqual(action,@selector(raiseCurrentFavorite:)) ? i > 0 : i+1 < [favoritePaths count]);
    }
    if (sel_isEqual(action, @selector(goBack:))) return [self lumenNavigationTitle:-1 at:NSZeroPoint] != nil;
    if (sel_isEqual(action, @selector(goForward:))) return [self lumenNavigationTitle:1 at:NSZeroPoint] != nil;
    if (sel_isEqual(action, @selector(goUp:))) {
        return ![resolveBrowsePath([self currentPath]) isEqual:(remoteRoot([self currentPath]) ?: continuityMountRoot([self currentPath]) ?: navigationRoot())];
    }
    if (sel_isEqual(action, @selector(connectServer:))) return !connecting;
    if (sel_isEqual(action, @selector(ejectCurrentVolume:))) {
        NSString *volume = volumeName([self currentPath]);
        [item setTitle:volume ? [NSString stringWithFormat:networkVolume(volume) ? @"Disconnect “%@”" : @"Eject “%@”", volume] : @"Eject"];
        return volume && ![ejecting objectForKey:volume];
    }
    if (sel_isEqual(action, @selector(sendSelectedToPhone:))) {
        return hasSel && !inTrash && !inArchive && continuityBaseDir() != nil;
    }
    if (sel_isEqual(action, @selector(castSelectedFromFileMenu:))) {
        if ([sel count] == 1 && !inTrash && !inArchive && LMCastRuntimeDir() != nil) {
            FSNode *node = [sel objectAtIndex:0];
            BOOL reqVideo = NO;
            return ![node isDirectory] && ![node isLink] && filesIsCastableExtension(extension(node), &reqVideo, NULL);
        }
        return NO;
    }
    if (sel_isEqual(action, @selector(openSelected:))) {
        BOOL audioBatch = !inTrash && filesAreBatchAudioNodes(sel);
        [item setTitle:audioBatch ? [NSString stringWithFormat:@"Open %lu Items", (unsigned long)[sel count]] : @"Open Selection"];
        return singleSel || audioBatch;
    }
    if (sel_isEqual(action, @selector(printSelected:))) return singleSel && filesIsPrintableNode([sel objectAtIndex:0]);
    if (sel_isEqual(action, @selector(toggleQuickLook:))) return YES;
    if (sel_isEqual(action, @selector(createNewFolder:))) return !inTrash && writableDir;
    if (sel_isEqual(action, @selector(beginRenameSelected:))) {
        if (!singleSel || inTrash) return NO;
        FSNode *n = [sel objectAtIndex:0];
        return ![n isLink] && !isProtectedItemPath([n path]) &&
            [[LMFSNode nodeWithPath:[[n path] stringByDeletingLastPathComponent]] isWritable];
    }
    if (sel_isEqual(action, @selector(duplicateSelected:))) return !inTrash && anyModifiable;
    if (sel_isEqual(action, @selector(cut:))) return anyModifiable;
    if (sel_isEqual(action, @selector(copy:))) return hasSel;
    if (sel_isEqual(action, @selector(paste:))) return !inTrash && writableDir && [self hasClipboardFiles];
    if (sel_isEqual(action, @selector(copyPath:))) {
        [item setTitle:([sel count] > 1 ? @"Copy Paths" : (hasSel ? @"Copy Path" : @"Copy Folder Path"))];
        return YES;
    }
    if (sel_isEqual(action, @selector(selectAll:))) return [items count] > 0;
    if (sel_isEqual(action, @selector(trashSelected:))) return !inTrash && anyModifiable;
    if (sel_isEqual(action, @selector(deleteSelectedPermanently:))) return anyModifiable;
    if (sel_isEqual(action, @selector(closeTab:))) return YES;
    if (sel_isEqual(action, @selector(nextTab:)) || sel_isEqual(action, @selector(previousTab:))) return [tabs count] > 1;
    if (sel_isEqual(action, @selector(moveTabLeft:))) return [tabs count] > 1 && activeTabIndex > 0;
    if (sel_isEqual(action, @selector(moveTabRight:))) return [tabs count] > 1 && activeTabIndex + 1 < [tabs count];
    if (sel_isEqual(action, @selector(detachActiveTab:))) return [tabs count] > 1;
    if (sel_isEqual(action, @selector(togglePinFavorite:))) {
        NSString *p = [self pinnableFolderPath];
        BOOL pinned = p && [favoritePaths containsObject:p];
        [item setTitle:pinned ? @"Remove from Favorites" : @"Add to Favorites"];
        return p != nil;
    }
    if (sel_isEqual(action, @selector(togglePinDock:))) {
        NSString *p = [self dockPinnableFolderPath:[self pinnableFolderPath]];
        BOOL pinned = p && lumenIsFolderPinnedToDock(p);
        [item setTitle:pinned ? @"Unpin from Dock" : @"Pin to Dock"];
        return p != nil;
    }
    if (sel_isEqual(action, @selector(keepOnDesktop:))) return !inArchive && [self selectedDesktopPath] != nil;
    if (sel_isEqual(action, @selector(setLayout:))) {
        FilesViewMode vm = tab ? tab->viewMode : ViewList;
        [item setState:([item tag] == (NSInteger)vm) ? NSOnState : NSOffState];
    }
    if (sel_isEqual(action, @selector(toggleInspector:))) {
        [item setTitle:([self docksInspector] ? inspectorVisible : compactInspector) ? @"Hide Inspector" : @"Show Inspector"];
    }
    if (sel_isEqual(action, @selector(toggleTabBar:))) {
        [item setTitle:[self tabsVisible] ? @"Hide Tab Bar" : @"Show Tab Bar"];
        return [tabs count] <= 1;
    }
    if (sel_isEqual(action, @selector(toggleHiddenFiles:))) {
        [item setState:showHidden ? NSOnState : NSOffState];
    }
    if (sel_isEqual(action, @selector(toggleIconPreviews:))) {
        [item setState:showIconPreviews ? NSOnState : NSOffState];
    }
    if (sel_isEqual(action, @selector(toggleRestoreTabs:))) {
        [item setState:restoreTabs ? NSOnState : NSOffState];
        return [self shouldPersist];
    }
    if (sel_isEqual(action, @selector(setSortMode:))) {
        FilesSortKey sk = tab ? tab->sortKey : SortByName;
        [item setState:([item tag] == (NSInteger)sk) ? NSOnState : NSOffState];
    }
    if (sel_isEqual(action, @selector(useCurrentViewAsDefault:))) {
        return [self currentTabDiffersFromDefaultView];
    }
    if (sel_isEqual(action, @selector(resetCurrentFolderView:))) {
        return [self currentFolderHasCustomView];
    }
    if (sel_isEqual(action, @selector(reloadFolder:))) {
        return folderPhase == LMWaitReady || folderPhase == LMWaitFailed;
    }
    return YES;
}

- (void)installCommands
{
    NSMenu *main = [[[NSMenu alloc] initWithTitle:@"Files"] autorelease];
    for (NSString *name in [NSArray arrayWithObjects:@"Files", @"File", @"Edit", @"View", @"Go", @"Window", nil]) {
        NSMenu *menu = [[[NSMenu alloc] initWithTitle:name] autorelease];
        [[main addItemWithTitle:name action:NULL keyEquivalent:@""] setSubmenu:menu];
        if ([name isEqual:@"Files"]) {
            [menu addItemWithTitle:@"Quit Files" action:@selector(terminate:) keyEquivalent:@"q"];
        } else if ([name isEqual:@"Window"]) {
            id command = [menu addItemWithTitle:@"Open Beside" action:@selector(openBeside:) keyEquivalent:@"n"];
            [command setKeyEquivalentModifierMask:NSCommandKeyMask|NSAlternateKeyMask];
            [menu addItem:[NSMenuItem separatorItem]];
            [menu addItemWithTitle:@"Next Tab" action:@selector(nextTab:) keyEquivalent:@""];
            [menu addItemWithTitle:@"Previous Tab" action:@selector(previousTab:) keyEquivalent:@""];
            [menu addItemWithTitle:@"Move Tab Left" action:@selector(moveTabLeft:) keyEquivalent:@""];
            [menu addItemWithTitle:@"Move Tab Right" action:@selector(moveTabRight:) keyEquivalent:@""];
            [menu addItemWithTitle:@"Move Tab to New Window" action:@selector(detachActiveTab:) keyEquivalent:@""];
            [menu addItem:[NSMenuItem separatorItem]];
            [menu addItemWithTitle:@"Activity" action:@selector(showActivity:) keyEquivalent:@"A"];
            [menu addItemWithTitle:@"Retry Failed" action:@selector(retryFailed:) keyEquivalent:@"R"];
        } else if ([name isEqual:@"Edit"]) {
            [menu addItemWithTitle:@"Undo" action:@selector(undoFiles:) keyEquivalent:@"z"];
            [menu addItemWithTitle:@"Redo" action:@selector(redoFiles:) keyEquivalent:@"Z"];
            [menu addItem:[NSMenuItem separatorItem]];
            [menu addItemWithTitle:@"Cut" action:@selector(cut:) keyEquivalent:@"x"];
            [menu addItemWithTitle:@"Copy" action:@selector(copy:) keyEquivalent:@"c"];
            [menu addItemWithTitle:@"Paste" action:@selector(paste:) keyEquivalent:@"v"];
            [menu addItemWithTitle:@"Duplicate" action:@selector(duplicateSelected:) keyEquivalent:@"D"];
            [menu addItemWithTitle:@"Rename…" action:@selector(beginRenameSelected:) keyEquivalent:@""];
            [menu addItemWithTitle:@"Copy Path" action:@selector(copyPath:) keyEquivalent:@"C"];
            [menu addItemWithTitle:@"Select All" action:@selector(selectAll:) keyEquivalent:@"a"];
        } else if ([name isEqual:@"File"]) {
            [menu addItemWithTitle:@"New Folder" action:@selector(createNewFolder:) keyEquivalent:@"N"];
            [menu addItemWithTitle:@"Open Selection" action:@selector(openSelected:) keyEquivalent:@"o"];
            [menu addItemWithTitle:@"Quick Look" action:@selector(toggleQuickLook:) keyEquivalent:@""];
            [menu addItemWithTitle:@"Compare with Current…" action:@selector(compareSelectedWithCurrent:) keyEquivalent:@""];
            [menu addItemWithTitle:@"Print…" action:@selector(printSelected:) keyEquivalent:@"p"];
            [menu addItemWithTitle:@"New Tab" action:@selector(newTab:) keyEquivalent:@"t"];
            [menu addItemWithTitle:@"Close Tab" action:@selector(closeTab:) keyEquivalent:@"w"];
            [menu addItem:[NSMenuItem separatorItem]];
            [menu addItemWithTitle:@"Compress" action:@selector(compressSelected:) keyEquivalent:@"m"];
            [menu addItemWithTitle:@"Create Archive…" action:@selector(presentCreateArchiveSheet:) keyEquivalent:@"M"];
            [menu addItemWithTitle:@"Extract Here" action:@selector(extractSelectedHere:) keyEquivalent:@"u"];
            [menu addItemWithTitle:@"Extract to Folder…" action:@selector(presentExtractDestinationSheet:) keyEquivalent:@"U"];
            [menu addItem:[NSMenuItem separatorItem]];
            [menu addItemWithTitle:@"Write Image to Drive…" action:@selector(writeSelectedImage:) keyEquivalent:@""];
            [menu addItemWithTitle:@"Create Disk Image…" action:@selector(createDiskImage:) keyEquivalent:@""];
            [menu addItemWithTitle:@"Format Drive…" action:@selector(formatDrive:) keyEquivalent:@""];
            [menu addItem:[NSMenuItem separatorItem]];
            [menu addItemWithTitle:@"Remove from Recents" action:@selector(forgetRecents:) keyEquivalent:@""];
            [menu addItemWithTitle:@"Move to Trash" action:@selector(trashSelected:) keyEquivalent:@""];
            [menu addItemWithTitle:@"Restore from Trash" action:@selector(restoreSelectedFromTrash:) keyEquivalent:@""];
            [menu addItemWithTitle:@"Empty Trash…" action:@selector(emptyTrash:) keyEquivalent:@""];
            [menu addItemWithTitle:@"Delete Permanently…" action:@selector(deleteSelectedPermanently:) keyEquivalent:@""];
            [menu addItemWithTitle:@"Show Items with Unreadable Names…" action:@selector(showUnreadable:) keyEquivalent:@""];
            [menu addItem:[NSMenuItem separatorItem]];
            [menu addItemWithTitle:@"Add to Favorites" action:@selector(togglePinFavorite:) keyEquivalent:@"d"];
            [menu addItemWithTitle:@"Pin to Dock" action:@selector(togglePinDock:) keyEquivalent:@""];
            [menu addItemWithTitle:@"Keep on Desktop" action:@selector(keepOnDesktop:) keyEquivalent:@""];
            [menu addItemWithTitle:@"Send to Notes" action:@selector(sendToNotes:) keyEquivalent:@""];
            [menu addItemWithTitle:@"Send to Phone…" action:@selector(sendSelectedToPhone:) keyEquivalent:@""];
            [menu addItemWithTitle:@"Cast to Device\u2026" action:@selector(castSelectedFromFileMenu:) keyEquivalent:@""];
            [menu addItemWithTitle:@"Eject" action:@selector(ejectCurrentVolume:) keyEquivalent:@"e"];
            [menu addItemWithTitle:@"Move Favorite Up" action:@selector(raiseCurrentFavorite:) keyEquivalent:@""];
            [menu addItemWithTitle:@"Move Favorite Down" action:@selector(lowerCurrentFavorite:) keyEquivalent:@""];
            [menu addItemWithTitle:@"Restore Default Favorites" action:@selector(restoreFavorites:) keyEquivalent:@""];
            [menu addItemWithTitle:@"Search This Folder" action:@selector(searchFolder:) keyEquivalent:@"f"];
            [menu addItemWithTitle:@"Search Subfolders" action:@selector(searchSubfolders:) keyEquivalent:@"F"];
        } else if ([name isEqual:@"View"]) {
            [[menu addItemWithTitle:@"As List" action:@selector(setLayout:) keyEquivalent:@"1"] setTag:0];
            [[menu addItemWithTitle:@"As Grid" action:@selector(setLayout:) keyEquivalent:@"2"] setTag:1];
            [[menu addItemWithTitle:@"As Columns" action:@selector(setLayout:) keyEquivalent:@"3"] setTag:2];
            [self addZoomCommandsToMenu:menu];
            [menu addItemWithTitle:@"Zoom to Fit" action:@selector(fitPreview:) keyEquivalent:@"9"];
            [menu addItemWithTitle:@"Toggle Sidebar" action:@selector(toggleSidebar:) keyEquivalent:@"b"];
            [menu addItemWithTitle:@"Reset Sidebar" action:@selector(resetSidebar:) keyEquivalent:@""];
            [menu addItemWithTitle:@"Hide Inspector" action:@selector(toggleInspector:) keyEquivalent:@"i"];
            [menu addItemWithTitle:@"Show Tab Bar" action:@selector(toggleTabBar:) keyEquivalent:@""];
            [menu addItemWithTitle:@"Show Hidden Files" action:@selector(toggleHiddenFiles:) keyEquivalent:@"h"];
            [menu addItemWithTitle:@"Show Icon Previews" action:@selector(toggleIconPreviews:) keyEquivalent:@""];
            [menu addItemWithTitle:@"Browse File History" action:@selector(toggleHistoryMode:) keyEquivalent:@"y"];
            [[menu addItemWithTitle:@"Sort by Name" action:@selector(setSortMode:) keyEquivalent:@""] setTag:0];
            [[menu addItemWithTitle:@"Sort by Kind" action:@selector(setSortMode:) keyEquivalent:@""] setTag:1];
            [[menu addItemWithTitle:@"Sort by Date" action:@selector(setSortMode:) keyEquivalent:@""] setTag:2];
            [menu addItem:[NSMenuItem separatorItem]];
            [menu addItemWithTitle:@"Use as Default View" action:@selector(useCurrentViewAsDefault:) keyEquivalent:@""];
            [menu addItemWithTitle:@"Reset Folder View" action:@selector(resetCurrentFolderView:) keyEquivalent:@""];
            [menu addItemWithTitle:@"Refresh" action:@selector(reloadFolder:) keyEquivalent:@"r"];
            [menu addItem:[NSMenuItem separatorItem]];
            id columns = [menu addItemWithTitle:@"List Columns…" action:@selector(chooseColumns:) keyEquivalent:@"l"];
            [columns setKeyEquivalentModifierMask:NSCommandKeyMask|NSShiftKeyMask];
            [menu addItemWithTitle:@"Restore Previous Tabs" action:@selector(toggleRestoreTabs:) keyEquivalent:@""];
        } else {
            [menu addItemWithTitle:@"Retry Opening Folder" action:@selector(retryNavigation:) keyEquivalent:@""];
            [menu addItemWithTitle:@"Back" action:@selector(goBack:) keyEquivalent:@"["];
            [menu addItemWithTitle:@"Forward" action:@selector(goForward:) keyEquivalent:@"]"];
            [menu addItemWithTitle:@"Enclosing Folder" action:@selector(goUp:) keyEquivalent:@""];
            if (installedSession()) [menu addItemWithTitle:FilesConnect action:@selector(connectServer:) keyEquivalent:@"k"];
            [menu addItemWithTitle:@"Go to Location…" action:@selector(beginPathEdit:) keyEquivalent:@"l"];
            [menu addItemWithTitle:@"Recents" action:@selector(goRecents:) keyEquivalent:@""];
            [menu addItemWithTitle:(installedSession() ? @"Home" : [documentsRoot() lastPathComponent]) action:@selector(goHome:) keyEquivalent:@""];
            [menu addItemWithTitle:@"Next Tab" action:@selector(nextTab:) keyEquivalent:@""];
            [menu addItemWithTitle:@"Previous Tab" action:@selector(previousTab:) keyEquivalent:@""];
        }
        if (![name isEqual:@"Files"]) {
            for (NSMenuItem *item in [menu itemArray]) {
                SEL act = [item action];
                if (sel_isEqual(act, @selector(cut:)) || sel_isEqual(act, @selector(copy:)) ||
                    sel_isEqual(act, @selector(paste:)) || sel_isEqual(act, @selector(selectAll:))) {
                    [item setTarget:nil]; // Route via First Responder (text field editor or FilesDemo)
                } else {
                    [item setTarget:self];
                }
            }
        }
    }
    [NSApp setMainMenu:main];
    if (!LMHeaderClass() && [self window]) {
        [[self window] setMenu:main];
    }
}

// --- Keyboard Handling ---

- (BOOL)cycleFocusRegionBackward:(BOOL)backward
{
    NSView *toolbarTarget = ![locationButton isHidden] ? (NSView *)locationButton
                          : (![locationsButton isHidden] ? (NSView *)locationsButton : (NSView *)searchField);
    NSMutableArray *regions = [NSMutableArray array];
    if (toolbarTarget) [regions addObject:toolbarTarget];
    [regions addObject:self];
    if (![inspectorQuickLookButton isHiddenOrHasHiddenAncestor]) {
        [regions addObject:inspectorQuickLookButton];
    }
    if ([regions count] < 2) return NO;
    id fr = [[self window] firstResponder];
    NSUInteger cur = 1; // default collection
    if (fr == self) cur = [regions indexOfObjectIdenticalTo:self];
    else if ([fr isKindOfClass:[NSView class]] && [(NSView *)fr isDescendantOf:inspectorControlsClip])
        cur = [regions count] - 1;
    else cur = 0;
    NSUInteger count = [regions count];
    NSUInteger next = (cur + count + (backward ? -1 : 1)) % count;
    return [[self window] makeFirstResponder:[regions objectAtIndex:next]];
}

- (BOOL)performKeyEquivalent:(NSEvent *)event
{
    NSUInteger mods = [event modifierFlags];
    BOOL primary = (mods & (NSCommandKeyMask | NSControlKeyMask)) != 0;
    BOOL shifted = (mods & NSShiftKeyMask) != 0;
    NSString *chars = [event charactersIgnoringModifiers];

    id firstResp = [[self window] firstResponder];
    BOOL editingText = [firstResp isKindOfClass:[NSTextView class]];

    LMPrintSheet *printSheet = [LMPrintSheet activeIn:[self window]];
    if (printSheet) {
        if (primary && !shifted && [[chars lowercaseString] isEqual:@"w"]) {
            [printSheet cancel:self];
            return YES;
        }
        return [printSheet performKeyEquivalent:event];
    }
    LMReview *review = [LMReview activeIn:[self window]];
    // File Activity is another window. A sheet here never locks it away.
    if (review && primary && shifted && [[chars lowercaseString] isEqual:@"a"]) {
        [self showActivity:self];
        return YES;
    }
    if (review) return [review performKeyEquivalent:event];
    if (historyComparison) {
        if ([historyComparison handleKey:event]) return YES;
        return [super performKeyEquivalent:event];
    }
    NSInteger zoomKey = LMZoomKey(event);
    if (!editingText && zoomKey >= -1 && zoomKey <= 1 && [self lumenZoomScale] > 0) {
        [self zoomBy:zoomKey];
        return YES;
    }
    if ([chars length] == 1 && [chars characterAtIndex:0] == NSF6FunctionKey) {
        return [self cycleFocusRegionBackward:shifted];
    }
    if ([chars length] == 1 && [chars characterAtIndex:0] == NSF5FunctionKey && !pathEditing && !renamingPath) {
        [self reloadFolder:self];
        return YES;
    }
    if ([chars isEqual:@"\033"]) {
        if ([pathField currentEditor]) { [self endPathEditAndFocusSelf:YES]; return YES; }
        if ([inlineEditField currentEditor]) { [self endRenameAndFocusSelf:YES]; return YES; }
        if ([searchField currentEditor]) { [self clearSearch:self]; return YES; }
    }
    if (!editingText && [chars length] && (mods & NSAlternateKeyMask) &&
        [self moveFocusForKey:[chars characterAtIndex:0] modifiers:mods]) return YES;
    if (primary && [chars length]) {
        NSString *lower = [chars lowercaseString];
        if (getenv("LUMEN_DESKTOP") && (mods & NSCommandKeyMask) && [lower isEqual:@"q"]) {
            [NSApp terminate:self];
            return YES;
        }
        if (installedSession() && !shifted && [lower isEqual:@"k"]) {
            if (![event isARepeat]) [self connectServer:self];
            return YES;
        }
        if ([lower isEqual:@"l"]) {
            if (shifted) [self chooseColumns:self];
            else [self beginPathEdit:self];
            return YES;
        }

        if (editingText) {
            NSTextView *ed = (NSTextView *)firstResp;
            if (!shifted && !(mods & NSAlternateKeyMask) && [lower isEqual:@"r"] && !pathEditing && !renamingPath) {
                [self reloadFolder:self];
                return YES;
            }
            if ([lower isEqual:@"c"] && shifted) { [self copyPath:self]; return YES; }
            if ([lower isEqual:@"c"]) { [ed copy:self]; return YES; }
            if ([lower isEqual:@"x"]) { [ed cut:self]; return YES; }
            if ([lower isEqual:@"v"]) { [ed paste:self]; return YES; }
            if ([lower isEqual:@"a"]) { [ed selectAll:self]; return YES; }
            return [super performKeyEquivalent:event];
        }

        if ([lower isEqual:@"c"]) {
            if (shifted) [self copyPath:self];
            else [self copy:self];
            return YES;
        }
        if ([lower isEqual:@"z"]) { if (![event isARepeat]) [self applyHistory:shifted]; return YES; }
        if (shifted && [lower isEqual:@"a"]) {
            [activityButton acknowledgePress];
            [self showActivity:self];
            return YES;
        }
        if (shifted && [lower isEqual:@"r"]) { [self retryFailed:self]; return YES; }
        if (!shifted && !(mods & NSAlternateKeyMask) && [lower isEqual:@"r"]) { [self reloadFolder:self]; return YES; }
        if ((mods & NSAlternateKeyMask) && [lower isEqual:@"n"]) { [self openBeside:self]; return YES; }
        if ([lower isEqual:@"x"]) { [self cut:self]; return YES; }
        if ([lower isEqual:@"v"]) { [self paste:self]; return YES; }
        if ([lower isEqual:@"a"]) { [self selectAll:self]; return YES; }
        if ([lower isEqual:@"h"]) { [self toggleHiddenFiles:self]; return YES; }
        if ([lower isEqual:@"e"] && !shifted) { if (![event isARepeat]) [self ejectCurrentVolume:self]; return YES; }
        if ([lower isEqual:@"n"] && shifted) { [self createNewFolder:self]; return YES; }
        if ([lower isEqual:@"t"]) { [self newTab:self]; return YES; }
        if ([lower isEqual:@"w"]) { [self closeTab:self]; return YES; }
        if (!shifted && !(mods & NSAlternateKeyMask) && [lower isEqual:@"o"]) {
            if (![event isARepeat]) [self openSelected:self];
            return YES;
        }
        if (!shifted && [lower isEqual:@"p"]) { [self printSelected:self]; return YES; }
        if (!shifted && !(mods & NSAlternateKeyMask) && [lower isEqual:@"b"]) {
            if (![event isARepeat]) [self toggleSidebar:self];
            return YES;
        }
        if ([lower isEqual:@"i"]) { [self toggleInspector:self]; return YES; }
        if ([lower isEqual:@"d"]) {
            if (shifted) [self duplicateSelected:self];
            else [self togglePinFavorite:self];
            return YES;
        }
        if ([lower isEqual:@"f"]) {
            if (shifted) [self searchSubfolders:self];
            else [self searchFolder:self];
            return YES;
        }
        if ([lower isEqual:@"1"]) {
            [self switchViewMode:ViewList];
            [(LMBarButton *)[viewSegments selectedButton] acknowledgePress];
            return YES;
        }
        if ([lower isEqual:@"2"]) {
            [self switchViewMode:ViewGrid];
            [(LMBarButton *)[viewSegments selectedButton] acknowledgePress];
            return YES;
        }
        if ([lower isEqual:@"3"]) {
            [self switchViewMode:ViewColumns];
            [(LMBarButton *)[viewSegments selectedButton] acknowledgePress];
            return YES;
        }
        if ([lower isEqual:@"["]) { [backButton acknowledgePress]; [self step:-1]; return YES; }
        if ([lower isEqual:@"]"]) { [forwardButton acknowledgePress]; [self step:1]; return YES; }
        if ([lower isEqual:@"m"] && !(mods & NSAlternateKeyMask)) {
            if (shifted) [self presentCreateArchiveSheet:self];
            else [self compressSelected:self];
            return YES;
        }
        if ([lower isEqual:@"u"] && !(mods & NSAlternateKeyMask)) {
            if (shifted) [self presentExtractDestinationSheet:self];
            else [self extractSelectedHere:self];
            return YES;
        }
        if ([lower isEqual:@"y"] && !shifted && !(mods & NSAlternateKeyMask)) {
            if (![event isARepeat]) [self toggleHistoryMode:self];
            return YES;
        }
        if ([self moveFocusForKey:[chars characterAtIndex:0] modifiers:mods]) return YES;
        if ([chars characterAtIndex:0] == NSTabCharacter) {
            if (shifted) [self previousTab:self];
            else [self nextTab:self];
            return YES;
        }
    }
    return [super performKeyEquivalent:event];
}

- (void)scrollSelectionIntoView:(NSUInteger)index
{
    FilesTab *tab = [self activeTab];
    if (!tab) return;
    CGFloat top = [self contentTop];
    if (tab->viewMode == ViewColumns) {
        NSString *path = resolveBrowsePath([self currentPath]);
        CGFloat offset = [self columnOffsetForPath:path];
        CGFloat row = index * 34;
        CGFloat visible = MAX(0, [self columnBodyHeight] - 32);
        CGFloat limit = [self columnScrollLimitForNodes:items];
        [self setColumnOffset:MIN(limit, MAX(0, MIN(row, MAX(offset, row + 31 - visible)))) forPath:path];
        [self updateScrollers];
        return;
    }
    BOOL gridView = (tab->viewMode == ViewGrid);
    NSRect r = [self itemRect:index];
    tab->scrollOffset += MAX(0, NSMaxY(r) - NSHeight([self bounds]) + Footer);
    tab->scrollOffset -= MAX(0, top + (gridView ? 1 : 34) - NSMinY(r));
    tab->scrollOffset = MAX(0, MIN([self scrollLimit], tab->scrollOffset));
    [self updateScrollers];
}

- (void)keyDown:(NSEvent *)event
{
    NSString *chars = [event charactersIgnoringModifiers];
    if (![chars length]) return;
    // First, so that Space and Backspace belong to a name while one is being typed.
    if ([self findByTyping:event]) return;
    unichar c = [chars characterAtIndex:0];
    FilesTab *tab = [self activeTab];
    FilesViewMode vm = tab ? tab->viewMode : ViewList;

    NSUInteger mods = [event modifierFlags];
    BOOL shifted = (mods & NSShiftKeyMask) != 0;

    if (c == NSF6FunctionKey) {
        [self cycleFocusRegionBackward:shifted];
        return;
    }
    if (c == NSPageUpFunctionKey || c == NSPageDownFunctionKey) {
        CGFloat dir = (c == NSPageDownFunctionKey) ? 1.0 : -1.0;
        if (vm == ViewColumns) {
            NSString *path = resolveBrowsePath([self currentPath]);
            CGFloat limit = [self columnScrollLimitForNodes:items];
            CGFloat page = MAX(34.0, MAX(0, [self columnBodyHeight] - 29) * 0.9);
            CGFloat next = MAX(0, MIN(limit, [self columnOffsetForPath:path] + dir * page));
            [self setColumnOffset:next forPath:path];
        } else if (tab) {
            CGFloat paneTop = [self contentTop] + (vm == ViewGrid ? 1 : 34);
            CGFloat page = MAX(vm == ViewGrid ? [self gridRowStep] : 43, MAX(0, NSHeight([self bounds]) - paneTop - Footer) * 0.9);
            tab->scrollOffset = MAX(0, MIN([self scrollLimit], tab->scrollOffset + dir * page));
        }
        [self collectionChanged];
        return;
    }
    if ([self moveFocusForKey:c modifiers:mods]) return;
    if (c == NSMenuFunctionKey || (c == NSF10FunctionKey && shifted)) {
        NSMenu *menu = [self lumenContextMenuForEvent:event];
        if (menu) [NSMenu popUpContextMenu:menu withEvent:event forView:self];
        return;
    }
    if (c == 0x1b) {
        if (dragFavorite) {
            [dragFavorite release]; dragFavorite = nil; reordering = NO;
            [self setNeedsDisplay:YES]; return;
        }
        if (compactInspector) { [self toggleInspector:self]; return; }
        if (previewWindow && [previewWindow isVisible]) { [self quickLookClose]; return; }
        if (pathEditing) { [self endPathEditAndFocusSelf:YES]; return; }
        if (renamingPath) { [self endRenameAndFocusSelf:YES]; return; }
        if ([[searchField stringValue] length] > 0) { [self clearSearch:self]; return; }
        if (connecting) { [self stopServer:self]; return; }
        if (openingShown) { [self stopOpening:self]; return; }
        if (historyComparison) { [self dismissHistoryComparison]; return; }
        if (historyActive) { [self exitHistoryMode]; return; }
        if ([self leaveUnopenedFolder]) return;
        if (clipboardIsCut && [clipboardPaths count]) {
            [clipboardPaths removeAllObjects];
            clipboardIsCut = NO;
            [self setNeedsDisplay:YES];
            return;
        }
        return;
    }

    if (c == NSF2FunctionKey) {
        [self beginRenameSelected:self];
        return;
    }
    if (c == NSF5FunctionKey) {
        [self reloadFolder:self];
        return;
    }

    if (c == NSDeleteFunctionKey) {
        if ([self inRecents]) { [self showStatus:@"Use Remove from Recents to forget a file."]; return; }
        if (shifted) [self deleteSelectedPermanently:self];
        else [self trashSelected:self];
        return;
    }

    if (c == NSLeftArrowFunctionKey) {
        if (vm == ViewColumns) {
            [upButton acknowledgePress];
            [self goUp:self];
            return;
        }
        [backButton acknowledgePress];
        [self step:-1];
        return;
    }

    if (c == NSRightArrowFunctionKey) {
        if (vm == ViewColumns) {
            if (selection && [selection isDirectory]) {
                NSString *target = [[[selection path] copy] autorelease];
                [self navigate:target record:YES];
                if ([items count]) [self select:[items objectAtIndex:0]];
            } else if (selection && [selection isArchive]) {
                NSString *target = LMArchiveVirtualRootPath([selection path]);
                if (target) {
                    [self navigate:target record:YES];
                    if ([items count]) [self select:[items objectAtIndex:0]];
                }
            } else if (!selection && [items count]) {
                [self select:[items objectAtIndex:0]];
            }
            return;
        }
        [forwardButton acknowledgePress];
        [self step:1];
        return;
    }

    if (c == NSDeleteCharacter || c == NSBackspaceCharacter) {
        [upButton acknowledgePress];
        [self goUp:self];
        return;
    }

    if (c == ' ') {
        [self toggleQuickLook:self];
        return;
    }
    if (c == NSCarriageReturnCharacter || c == NSEnterCharacter) {
        if ([event isARepeat]) return;
        NSUInteger i = [collection focusIndex];
        if (i < [items count]) {
            FSNode *focused = [items objectAtIndex:i];
            if ([[collection selectedKeys] count] > 1 && [self isNodeSelected:focused] && !isTrashDirectory([self currentPath]) &&
                filesAreBatchAudioNodes([self selectedNodes])) {
                [self openSelected:self];
            } else if (focused == selection) {
                [self openNode:focused sender:self];
            } else {
                [self lumenAccessibilityActivateAtIndex:i];
            }
        }
        return;
    }
    if ((c == 'f' || c == 'F') && ([event modifierFlags] & (NSCommandKeyMask | NSControlKeyMask))) {
        if ([event modifierFlags] & NSShiftKeyMask) [self searchSubfolders:self];
        else [self searchFolder:self];
        return;
    }
    [super keyDown:event];
}

// Assistant bridge (org.lumenstep.MCP). Navigation and selection only.

static NSDictionary *filesMCPError(NSString *text)
{
    return [NSDictionary dictionaryWithObjectsAndKeys:[NSNumber numberWithBool:NO], @"ok", text, @"error", nil];
}

- (NSString *)mcpViewMode
{
    FilesTab *tab = [self activeTab];
    return !tab || tab->viewMode == ViewList ? @"list" : tab->viewMode == ViewColumns ? @"columns" : @"grid";
}

- (NSDictionary *)mcpOpenFolder:(NSString *)raw
{
    NSString *path = resolveBrowsePath(localPathFromURIOrPath(raw));
    BOOL dir = NO;
    if (![path length] || !isInsideRoot(path)) return filesMCPError(@"Path is outside this workspace.");
    if (!LMArchiveIsVirtualPath(path)) {
        BOOL late = LMFSUnknown(path);
        if (!late && !LMFSExists(path, &dir)) return filesMCPError(@"Folder not found.");
        if (!late && !dir && !LMArchiveIsFilename(path)) return filesMCPError(@"This is not a folder or an archive.");
        if (!late && !dir) path = LMArchiveVirtualRootPath(path);
    }
    [self lumenActivateWithOptions:nil];
    if (previewWindow && [previewWindow isVisible]) [self quickLookClose];
    [self navigate:path record:YES];
    // A folder whose disk is late loads in the background. Anything else has arrived by now or was refused.
    if (![resolveBrowsePath([self currentPath]) isEqual:path])
        return filesMCPError(@"Files could not open this folder.");
    return [NSDictionary dictionaryWithObjectsAndKeys:[NSNumber numberWithBool:YES], @"ok", path, @"path",
        [NSNumber numberWithBool:folderPhase != LMWaitReady && folderPhase != LMWaitFailed], @"loading", nil];
}

- (NSDictionary *)mcpSelectItems:(NSArray *)wanted byName:(BOOL)byName
{
    NSMutableSet *want = [NSMutableSet set];
    for (id entry in wanted) {
        if (![entry isKindOfClass:[NSString class]] || ![entry length]) continue;
        [want addObject:byName ? entry : resolveBrowsePath(entry)];
    }
    if (![want count]) return filesMCPError(@"Give the names or paths of items in the open folder.");
    if ([[searchField stringValue] length]) [self clearSearch:self];
    [self refresh];
    NSMutableIndexSet *found = [NSMutableIndexSet indexSet];
    NSMutableArray *paths = [NSMutableArray array];
    for (NSUInteger i = 0; i < [items count]; i++) {
        NSString *path = [[items objectAtIndex:i] path];
        if (![want containsObject:byName ? [path lastPathComponent] : resolveBrowsePath(path)]) continue;
        [found addIndex:i];
        [paths addObject:path];
    }
    if (![found count]) return filesMCPError(@"None of these items are visible in the open folder.");
    [self lumenActivateWithOptions:nil];
    [collection setIndexes:found];
    [collection focusIndex:[found firstIndex]];
    [self syncSelection];
    [self revealFocus];
    return [NSDictionary dictionaryWithObjectsAndKeys:[NSNumber numberWithBool:YES], @"ok", paths, @"selected_paths",
        [NSNumber numberWithUnsignedInteger:[want count] - MIN([want count], [found count])], @"missing", nil];
}

@end

@interface LumenFilesAppDelegate : NSObject <NSApplicationDelegate>
@end

@implementation LumenFilesAppDelegate

static void migrateLegacyGWorkspaceDefaults(void)
{
    if (!getenv("LUMEN_PERSONAL") && !getenv("LUMEN_FILES_PERSIST")) return;
    NSUserDefaults *defaults = [NSUserDefaults standardUserDefaults];
    if ([defaults boolForKey:@"LumenFilesInitialized"]) return;

    NSString *defaultsDir = [NSHomeDirectory() stringByAppendingPathComponent:@"GNUstep/Defaults"];
    NSArray *candidates = [NSArray arrayWithObjects:
        [defaultsDir stringByAppendingPathComponent:@"GWorkspace.plist"],
        [defaultsDir stringByAppendingPathComponent:@"org.gnustep.GWorkspace.plist"],
        nil];
    for (NSString *legacyPath in candidates) {
        NSDictionary *legacy = [NSDictionary dictionaryWithContentsOfFile:legacyPath];
        if (![legacy isKindOfClass:[NSDictionary class]]) continue;
        for (NSString *key in legacy) {
            if (![key isKindOfClass:[NSString class]] || ![key hasPrefix:@"LumenFiles"]) continue;
            if ([key isEqualToString:@"LumenFilesInitialized"]) continue;
            if ([defaults objectForKey:key] == nil) {
                id value = [legacy objectForKey:key];
                if (value) [defaults setObject:value forKey:key];
            }
        }
    }
    [defaults setBool:YES forKey:@"LumenFilesInitialized"];
    filesSaveSettings();
}

static void parseLaunchOpenArguments(void)
{
    const char *existing = getenv("LUMEN_FILES_OPEN");
    if (existing && existing[0]) return;
    NSArray *args = [[NSProcessInfo processInfo] arguments];
    NSMutableArray *targets = [NSMutableArray array];
    NSString *action = nil;
    BOOL endOpts = NO;
    NSString *cwd = [[NSFileManager defaultManager] currentDirectoryPath];
    const char *callerPwd = getenv("LUMEN_CALLER_PWD");
    if (callerPwd && callerPwd[0] == '/') cwd = [NSString stringWithUTF8String:callerPwd];

    for (NSUInteger i = 1; i < [args count]; i++) {
        NSString *arg = [args objectAtIndex:i];
        if (!endOpts) {
            if ([arg isEqualToString:@"--"]) { endOpts = YES; continue; }
            if ([arg isEqualToString:@"--select"] || [arg isEqualToString:@"--reveal"]) {
                action = @"select";
                continue;
            }
            if ([arg isEqualToString:@"--properties"]) {
                action = @"properties";
                continue;
            }
            if ([arg isEqualToString:@"--history"]) {
                action = @"history";
                continue;
            }
            if ([arg isEqualToString:@"-LumenGuarded"] && i + 1 < [args count]) {
                if ([[args objectAtIndex:++i] isEqual:@"YES"]) setenv("LUMEN_FILES_GUARDED", "1", 1);
                continue;
            }
            if ([arg isEqualToString:@"-GSFilePath"] || [arg isEqualToString:@"-NSOpen"]) {
                if (i + 1 < [args count]) {
                    NSString *val = [args objectAtIndex:++i];
                    if ([val length]) {
                        if (![val isAbsolutePath] && [val rangeOfString:@":"].location == NSNotFound)
                            val = [cwd stringByAppendingPathComponent:val];
                        [targets addObject:val];
                    }
                }
                continue;
            }
            if ([arg hasPrefix:@"-GS"] || [arg hasPrefix:@"-NS"] || [arg hasPrefix:@"-Lumen"]) {
                if (i + 1 < [args count] && ![[args objectAtIndex:i + 1] hasPrefix:@"-"]) i++;
                continue;
            }
            if ([arg hasPrefix:@"-"]) continue;
        }
        if ([arg length]) {
            NSString *val = arg;
            if (![val isAbsolutePath] && [val rangeOfString:@":"].location == NSNotFound)
                val = [cwd stringByAppendingPathComponent:val];
            [targets addObject:val];
        }
    }
    if ([targets count]) {
        setenv("LUMEN_FILES_OPEN", [[targets componentsJoinedByString:@"\n"] UTF8String], 1);
        if (action) setenv("LUMEN_FILES_ACTION", [action UTF8String], 1);
    } else if (action) {
        setenv("LUMEN_FILES_ACTION", [action UTF8String], 1);
    }
}

- (void)applicationWillFinishLaunching:(NSNotification *)note
{
    (void)note;
    if (!getenv("LUMEN_DESKTOP")) {
        NSMenu *menu = [[[NSMenu alloc] initWithTitle:@"Files"] autorelease];
        [menu addItemWithTitle:@"Quit Files" action:@selector(terminate:) keyEquivalent:@"q"];
        [NSApp setMainMenu:menu];
    }
}

- (void)applicationDidFinishLaunching:(NSNotification *)note
{
    (void)note;
    // The window comes first. The sidebar, the saved tabs and the folder
    // Files opens on may be on several places that each answer late, and each
    // would be waited for in turn. Until the window is on screen they share
    // the wait one answer gets, and what is late fills in as it arrives.
    [[LMDisk shared] waitAtMost:LMDiskGrace];
    migrateLegacyGWorkspaceDefaults();
    parseLaunchOpenArguments();
    [[LMLifetime shared] handleTerminationOnMainThread];
    FilesDemo *view = [FilesDemo createDocumentWindowWithSize:NSMakeSize(1110, 645) template:nil];
    NSWindow *win = [view window];
    [win setInitialFirstResponder:view];
    [win makeFirstResponder:view];
    const char *launchAct = getenv("LUMEN_FILES_ACTION");
    BOOL openHistory = (launchAct && !strcmp(launchAct, "history"));
    NSString *historyTarget = nil;
    if (openHistory) {
        const char *rawOpen = getenv("LUMEN_FILES_OPEN");
        if (rawOpen && rawOpen[0]) {
            historyTarget = [[NSString stringWithUTF8String:rawOpen] componentsSeparatedByString:@"\n"].firstObject;
        }
        unsetenv("LUMEN_FILES_ACTION");
    }
    [view consumeColdOpenTargets];
    [win center];
    [win makeKeyAndOrderFront:nil];
    [NSApp activateIgnoringOtherApps:YES];
    [win makeMainWindow];
    if (openHistory) {
        [view enterHistoryModeForPath:([historyTarget length] ? historyTarget : lumenHistorySourceRoot())];
    }
    [[LMDisk shared] performSelector:@selector(waitAsUsual) withObject:nil afterDelay:0];
    if (getenv("LUMEN_FILES_TEST")) NSLog(@"FilesStart: window shown");
}

- (void)applicationWillTerminate:(NSNotification *)note
{
    (void)note;
    [[FilesThumbnailManager shared] shutdown];
}

- (BOOL)applicationShouldTerminateAfterLastWindowClosed:(id)sender
{
    (void)sender;
    return ![[LMLifetime shared] hasWorkOrWindows];
}

- (BOOL)applicationShouldHandleReopen:(NSApplication *)app hasVisibleWindows:(BOOL)flag
{
    (void)app;
    if (!flag) return [FilesDemo handleActivateWithOptions:nil];
    return YES;
}

- (BOOL)lumenOpenURLs:(NSArray *)urls action:(NSString *)action options:(NSDictionary *)options
{
    if ([action isEqualToString:@"history"]) {
        FilesDemo *target = [FilesDemo bestWindow] ?: [FilesDemo createDocumentWindowWithSize:NSMakeSize(1110, 645) template:nil];
        NSString *first = [urls count] ? [[urls objectAtIndex:0] description] : lumenHistorySourceRoot();
        [target lumenActivateWithOptions:options];
        [target enterHistoryModeForPath:localPathFromURIOrPath(first) ?: first];
        return YES;
    }
    return [FilesDemo handleOpenURLs:urls action:action options:options];
}

- (BOOL)lumenActivateWithOptions:(NSDictionary *)options
{
    return [FilesDemo handleActivateWithOptions:options];
}

- (NSDictionary *)lumenMCPContext
{
    NSMutableDictionary *context = [NSMutableDictionary dictionaryWithDictionary:[FilesDemo handleMCPContext]];
    FilesDemo *view = [FilesDemo bestWindow];
    [context setObject:[NSNumber numberWithBool:YES] forKey:@"ok"];
    [context setObject:@"LumenFiles" forKey:@"app"];
    [context setObject:[context objectForKey:@"active_directory"] ?: @"" forKey:@"current_path"];
    [context setObject:view ? [view mcpViewMode] : @"" forKey:@"view_mode"];
    [context setObject:[NSNumber numberWithBool:[view isBrowsingArchive]] forKey:@"archive_mode"];
    return context;
}

- (NSDictionary *)lumenMCPPerform:(NSString *)op arguments:(NSDictionary *)args
{
    BOOL open = [op isEqual:@"open_folder"];
    if (!open && ![op isEqual:@"select_items"]) return [FilesDemo handleMCPPerform:op arguments:args];
    id paths = [args objectForKey:@"paths"], names = [args objectForKey:@"names"], path = [args objectForKey:@"path"];
    if (open && (![path isKindOfClass:[NSString class]] || ![path length])) return filesMCPError(@"Missing path.");
    if (open) return [FilesDemo openForAssistant:path operation:op];
    if (![FilesDemo bestWindow]) [FilesDemo handleActivateWithOptions:nil];
    FilesDemo *view = [FilesDemo bestWindow];
    if (!view || [view isBusyForExternalOpen]) return filesMCPError(@"Files is waiting for a decision or an edit.");
    BOOL byName = [names isKindOfClass:[NSArray class]];
    if (!byName && ![paths isKindOfClass:[NSArray class]])
        return filesMCPError(@"Give the names or paths of items in the open folder.");
    return [view mcpSelectItems:byName ? names : paths byName:byName];
}

- (BOOL)lumenValidateSessionExit
{
    if ([NSApp modalWindow]) return NO;
    if ([FilesActivity shared]->registration) return NO;
    if ([[[LMLifetime shared] activities] count]) return NO;
    for (NSWindow *win in [NSApp windows]) {
        if (([win isVisible] || [win isMiniaturized]) && LMWindowHasActiveSheet(win)) return NO;
    }
    return YES;
}

- (BOOL)lumenPrepareSessionExit
{
    if (![self lumenValidateSessionExit]) return NO;
    for (NSWindow *win in [NSApp windows]) {
        FilesDemo *demo = [FilesDemo demoInWindow:win];
        if (demo) [demo persistState];
    }
    return YES;
}

@end

int main(int argc, const char **argv)
{
    (void)argc; (void)argv;
    signal(SIGPIPE, SIG_IGN);
    NSAutoreleasePool *pool = [[NSAutoreleasePool alloc] init];
    [[NSUserDefaults standardUserDefaults] registerDefaults:[NSDictionary dictionaryWithObjectsAndKeys:
        @"YES", @"GSSuppressAppIcon",
        @"NSWindows95InterfaceStyle", @"NSInterfaceStyleDefault",
        @"NSWindows95InterfaceStyle", @"NSMenuInterfaceStyle",
        nil]];
    [NSApplication sharedApplication];
    LumenFilesAppDelegate *delegate = [[LumenFilesAppDelegate alloc] init];
    [NSApp setDelegate:delegate];
    [NSApp run];
    [delegate release];
    [pool drain];
    return 0;
}
