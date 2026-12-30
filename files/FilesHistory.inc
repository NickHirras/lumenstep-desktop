// SPDX-License-Identifier: GPL-2.0-or-later
// In-place File History scrubber, Changed Here, Show Removed, LMComparison
// diffing, and atomic FICLONE-backed Restore/Undo for LumenFiles.

#ifdef FILES_HISTORY_CLASSES
#import "../kit/LumenComparison.inc"
#include <pthread.h>
#include <sys/stat.h>
#include <fcntl.h>
#include <dirent.h>
#include <unistd.h>
#include <stdlib.h>
#include <string.h>
#include <errno.h>

// --- Shared On-Disk Contract Helpers ---

static NSString *lumenCleanAbsEnvPath(const char *envName)
{
    const char *raw = envName ? getenv(envName) : NULL;
    if (!raw || raw[0] != '/') return nil;
    NSString *s = [[NSString stringWithUTF8String:raw] stringByStandardizingPath];
    while ([s length] > 1 && [s hasSuffix:@"/"]) {
        s = [s substringToIndex:[s length] - 1];
    }
    return ([s length] && [s hasPrefix:@"/"]) ? s : nil;
}

static NSString *lumenHistorySourceRoot(void)
{
    NSString *env = lumenCleanAbsEnvPath("LUMEN_HISTORY_SOURCE");
    if (env) return env;
    NSString *base = installedSession() ? NSHomeDirectory() : documentsRoot();
    NSString *s = [base stringByStandardizingPath];
    while ([s length] > 1 && [s hasSuffix:@"/"]) {
        s = [s substringToIndex:[s length] - 1];
    }
    return s;
}

static NSString *lumenLocalHistoryRoot(void)
{
    NSString *env = lumenCleanAbsEnvPath("LUMEN_HISTORY_DIR");
    if (env) return env;
    NSString *home = NSHomeDirectory();
    if (![home isAbsolutePath]) return nil;
    return [[home stringByAppendingPathComponent:@".history"] stringByStandardizingPath];
}

static BOOL lumenPathHasPrefixDir(NSString *path, NSString *dir)
{
    if (![path length] || ![dir length]) return NO;
    if ([path isEqualToString:dir]) return YES;
    NSString *withSlash = [dir hasSuffix:@"/"] ? dir : [dir stringByAppendingString:@"/"];
    return [path hasPrefix:withSlash];
}

static BOOL lumenPathHasNoDotDot(NSString *path)
{
    if (![path isAbsolutePath]) return NO;
    for (NSString *part in [path pathComponents]) {
        if ([part isEqualToString:@".."]) return NO;
    }
    return YES;
}

static BOOL lumenIsHistorySnapshotPath(NSString *raw)
{
    if (![raw isKindOfClass:[NSString class]] || ![raw isAbsolutePath]) return NO;
    NSString *clean = [raw stringByStandardizingPath];
    if (!lumenPathHasNoDotDot(clean)) return NO;
    NSString *localRoot = lumenLocalHistoryRoot();
    if (localRoot && lumenPathHasPrefixDir(clean, localRoot)) return YES;
    NSString *backupEnv = lumenCleanAbsEnvPath("LUMEN_BACKUP_HISTORY_DIR");
    if (backupEnv && lumenPathHasPrefixDir(clean, backupEnv)) return YES;
    NSString *sourceEnv = lumenCleanAbsEnvPath("LUMEN_HISTORY_SOURCE");
    if (sourceEnv && lumenPathHasPrefixDir(clean, sourceEnv)) return YES;
    if ([clean rangeOfString:@"/.lumenstep-backup/"].location != NSNotFound) return YES;
    return NO;
}

static BOOL lumenValidMilestoneId(NSString *mid)
{
    if (![mid isKindOfClass:[NSString class]]) return NO;
    NSUInteger len = [mid length];
    if (len < 1 || len > 64) return NO;
    if ([mid isEqualToString:@"."] || [mid isEqualToString:@".."]) return NO;
    for (NSUInteger i = 0; i < len; i++) {
        unichar c = [mid characterAtIndex:i];
        BOOL ok = (c >= 'A' && c <= 'Z') || (c >= 'a' && c <= 'z') ||
                  (c >= '0' && c <= '9') || c == '.' || c == '_' || c == '-';
        if (!ok) return NO;
    }
    return YES;
}

// Relative path of `liveDir` under `sourceRoot`, or nil if outside.
static NSString *lumenHistoryRelativeSubpath(NSString *liveDir, NSString *sourceRoot)
{
    if (![liveDir length] || ![sourceRoot length]) return nil;
    NSString *ld = [liveDir stringByStandardizingPath];
    NSString *sr = [sourceRoot stringByStandardizingPath];
    if (!lumenPathHasNoDotDot(ld) || !lumenPathHasNoDotDot(sr)) return nil;
    if ([ld isEqualToString:sr]) return @"";
    NSString *prefix = [sr hasSuffix:@"/"] ? sr : [sr stringByAppendingString:@"/"];
    if (![ld hasPrefix:prefix]) return nil;
    return [ld substringFromIndex:[prefix length]];
}

// Opens a path component-by-component with O_NOFOLLOW | O_DIRECTORY so no
// symlink anywhere inside the snapshot root is ever followed.
static int lumenOpenDirNoFollow(NSString *baseDir, NSString *relPath)
{
    if (![baseDir isAbsolutePath] || !lumenPathHasNoDotDot(baseDir)) return -1;
    int fd = open([baseDir fileSystemRepresentation], O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC);
    if (fd < 0) return -1;
    if (![relPath length]) return fd;
    for (NSString *part in [relPath pathComponents]) {
        if (![part length] || [part isEqualToString:@"/"] || [part isEqualToString:@"."]) continue;
        if ([part isEqualToString:@".."]) { close(fd); return -1; }
        int next = openat(fd, [part fileSystemRepresentation], O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC);
        close(fd);
        if (next < 0) return -1;
        fd = next;
    }
    return fd;
}

static NSData *lumenReadSmallFileNoFollow(int dirFd, const char *name, size_t maxBytes)
{
    int fd = openat(dirFd, name, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC);
    if (fd < 0) return nil;
    struct stat st;
    if (fstat(fd, &st) != 0 || !S_ISREG(st.st_mode) || st.st_size < 0 || (size_t)st.st_size > maxBytes) {
        close(fd);
        return nil;
    }
    size_t cap = (size_t)st.st_size;
    if (cap == 0) { close(fd); return [NSData data]; }
    char *buf = (char *)malloc(cap);
    if (!buf) { close(fd); return nil; }
    size_t got = 0;
    while (got < cap) {
        ssize_t n = read(fd, buf + got, cap - got);
        if (n < 0 && errno == EINTR) continue;
        if (n <= 0) { free(buf); close(fd); return nil; }
        got += (size_t)n;
    }
    close(fd);
    return [NSData dataWithBytesNoCopy:buf length:got freeWhenDone:YES];
}

// --- Private Undo Storage for Restore / Replace ---

static NSString *gHistoryUndoRoot = nil;
static unsigned long gHistoryUndoSeq = 0;
static pthread_mutex_t gHistoryUndoLock = PTHREAD_MUTEX_INITIALIZER;

static void lumenHistoryCleanupUndoDir(void)
{
    pthread_mutex_lock(&gHistoryUndoLock);
    NSString *dir = gHistoryUndoRoot;
    gHistoryUndoRoot = nil;
    pthread_mutex_unlock(&gHistoryUndoLock);
    if ([dir length]) {
        treeDiscard(dir);
    }
}

static NSString *lumenHistoryEnsureUndoDir(NSString *preferredVolumeDir)
{
    pthread_mutex_lock(&gHistoryUndoLock);
    if (!gHistoryUndoRoot) {
        static BOOL registered = NO;
        if (!registered) {
            atexit(lumenHistoryCleanupUndoDir);
            registered = YES;
        }
        const char *xdg = getenv("XDG_DATA_HOME");
        NSString *base = (xdg && xdg[0] == '/')
            ? [[NSString stringWithUTF8String:xdg] stringByAppendingPathComponent:@"lumenstep"]
            : [[NSHomeDirectory() stringByAppendingPathComponent:@".local/share"] stringByAppendingPathComponent:@"lumenstep"];
        NSFileManager *fm = [NSFileManager defaultManager];
        if (![fm createDirectoryAtPath:base withIntermediateDirectories:YES
                            attributes:[NSDictionary dictionaryWithObject:[NSNumber numberWithUnsignedLong:0700]
                                                                   forKey:NSFilePosixPermissions]
                                 error:NULL]) {
            base = @"/tmp";
        }
        NSString *cand = [base stringByAppendingPathComponent:
            [NSString stringWithFormat:@"history-undo-%d", (int)getpid()]];
        if (mkdir([cand fileSystemRepresentation], 0700) == 0 || errno == EEXIST) {
            chmod([cand fileSystemRepresentation], 0700);
            gHistoryUndoRoot = [cand copy];
        } else {
            char tmpl[] = "/tmp/lumen-files-undo-XXXXXX";
            if (mkdtemp(tmpl)) {
                chmod(tmpl, 0700);
                gHistoryUndoRoot = [[NSString alloc] initWithUTF8String:tmpl];
            }
        }
    }
    NSString *root = [[gHistoryUndoRoot retain] autorelease];
    pthread_mutex_unlock(&gHistoryUndoLock);
    (void)preferredVolumeDir;
    return root;
}

static NSString *lumenHistoryNewHoldSlot(NSString *label)
{
    NSString *root = lumenHistoryEnsureUndoDir(nil);
    if (!root) return nil;
    pthread_mutex_lock(&gHistoryUndoLock);
    unsigned long seq = ++gHistoryUndoSeq;
    pthread_mutex_unlock(&gHistoryUndoLock);
    NSString *slot = [root stringByAppendingPathComponent:[NSString stringWithFormat:@"%lu", seq]];
    if (mkdir([slot fileSystemRepresentation], 0700) != 0) return nil;
    NSString *safe = [label lastPathComponent];
    if (![safe length] || [safe isEqualToString:@"."] || [safe isEqualToString:@".."]) safe = @"item";
    return [slot stringByAppendingPathComponent:safe];
}

// Moves `src` to `dst` (which must not exist), falling back to FICLONE/copy + remove across devices.
static BOOL lumenHistoryMovePath(NSString *src, NSString *dst, int *outErr)
{
    if (outErr) *outErr = 0;
    if (rename([src fileSystemRepresentation], [dst fileSystemRepresentation]) == 0) return YES;
    if (errno != EXDEV) {
        if (outErr) *outErr = errno;
        return NO;
    }
    int fromDir = treeFolderOf(src);
    int toDir = treeFolderOf(dst);
    if (fromDir < 0 || toDir < 0) {
        if (outErr) *outErr = errno ?: EIO;
        if (fromDir >= 0) close(fromDir);
        if (toDir >= 0) close(toDir);
        return NO;
    }
    FilesTree t = { .unlinked = [NSMutableSet set] };
    BOOL ok = treeCopy(fromDir, treeLeaf(src), toDir, treeLeaf(dst), &t);
    if (ok) {
        struct stat st;
        if (fstatat(fromDir, treeLeaf(src), &st, AT_SYMLINK_NOFOLLOW) == 0) {
            FilesTree rm = { .newest = { LONG_MAX, 0 }, .unlinked = [NSMutableSet set] };
            ok = treeRemove(fromDir, treeLeaf(src), -1, NULL, st.st_dev, &rm);
            if (!ok && outErr) *outErr = rm.code ?: EIO;
        }
    } else {
        if (outErr) *outErr = t.code ?: EIO;
        treeDiscard(dst);
    }
    close(fromDir);
    close(toDir);
    return ok;
}

// Ensure owner read/write (and execute for dirs) after cloning out of a read-only snapshot.
static void lumenHistoryMakeWritable(int dirFd, const char *name)
{
    struct stat st;
    if (fstatat(dirFd, name, &st, AT_SYMLINK_NOFOLLOW) != 0) return;
    if (S_ISREG(st.st_mode)) {
        mode_t mode = (st.st_mode & 0777) | 0600;
        if (fchmodat(dirFd, name, mode, 0) != 0) {}
    } else if (S_ISDIR(st.st_mode)) {
        mode_t mode = (st.st_mode & 0777) | 0700;
        if (fchmodat(dirFd, name, mode, 0) != 0) {}
        int sub = treeOpenFolder(dirFd, name);
        if (sub < 0) return;
        size_t count = 0;
        char **names = treeNames(sub, &count);
        if (names) {
            for (size_t i = 0; i < count; i++) lumenHistoryMakeWritable(sub, names[i]);
            treeForget(names, count);
        }
        close(sub);
    }
}

static NSString *lumenHistoryDatedName(NSString *filename, NSDate *date, NSString *destDir)
{
    NSString *dateStr = LMFormatDate(date ?: [NSDate date], nil, 0);
    if (![dateStr length]) dateStr = @"Earlier";
    dateStr = [dateStr stringByReplacingOccurrencesOfString:@"/" withString:@"-"];
    NSString *arcSuffix = LMArchiveSuffixForFilename(filename);
    NSString *dotExt = @"";
    NSString *stem = filename;
    if (arcSuffix && [filename length] > [arcSuffix length]) {
        dotExt = arcSuffix;
        stem = [filename substringToIndex:[filename length] - [arcSuffix length]];
    } else {
        NSString *ext = [filename pathExtension];
        if ([ext length] && ![filename hasPrefix:@"."]) {
            dotExt = [@"." stringByAppendingString:ext];
            stem = [filename stringByDeletingPathExtension];
        }
    }
    for (NSUInteger i = 1; i < 1000; i++) {
        NSString *tag = (i == 1)
            ? [NSString stringWithFormat:@" (%@)", dateStr]
            : [NSString stringWithFormat:@" (%@ %lu)", dateStr, (unsigned long)i];
        NSString *ending = [tag stringByAppendingString:dotExt];
        NSString *useStem = stem;
        while ([useStem length] > 1 &&
               strlen([[useStem stringByAppendingString:ending] fileSystemRepresentation]) > 255) {
            useStem = [useStem substringToIndex:[useStem rangeOfComposedCharacterSequenceAtIndex:[useStem length] - 1].location];
        }
        NSString *candName = [useStem stringByAppendingString:ending];
        NSString *candPath = [destDir stringByAppendingPathComponent:candName];
        if (!fileStamp(candPath, YES)) return candPath;
    }
    return [destDir stringByAppendingPathComponent:filename];
}

// --- FilesHistoryMilestone ---

@interface FilesHistoryMilestone : NSObject {
@public
    NSString *milestoneId;
    NSString *rootPath;
    NSString *filesRootPath;
    NSTimeInterval timestamp;
    NSDate *date;
    NSString *kind;
    NSString *label;
    NSString *source;
    long long generation;
    NSString *driveName;
    NSString *pillTitle;
    NSString *whenLabel;
    BOOL changedHere;
    BOOL folderExists;
}
@end

@implementation FilesHistoryMilestone
- (void)dealloc
{
    [milestoneId release];
    [rootPath release];
    [filesRootPath release];
    [date release];
    [kind release];
    [label release];
    [source release];
    [driveName release];
    [pillTitle release];
    [whenLabel release];
    [super dealloc];
}
- (NSString *)footerSourceLabel
{
    NSString *when = [whenLabel length] ? whenLabel : (pillTitle ?: @"Earlier version");
    if ([source isEqualToString:@"drive"]) {
        NSString *dn = [driveName length] ? driveName : @"Backup Drive";
        return [NSString stringWithFormat:@"Read-only · %@ · On “%@”", when, dn];
    }
    return [NSString stringWithFormat:@"Read-only · %@ · On this computer", when];
}
@end

static NSComparisonResult lumenCompareMilestonesNewestFirst(id a, id b, void *ctx)
{
    (void)ctx;
    FilesHistoryMilestone *ma = (FilesHistoryMilestone *)a;
    FilesHistoryMilestone *mb = (FilesHistoryMilestone *)b;
    if (ma->timestamp > mb->timestamp) return NSOrderedAscending;
    if (ma->timestamp < mb->timestamp) return NSOrderedDescending;
    if (ma->generation > mb->generation) return NSOrderedAscending;
    if (ma->generation < mb->generation) return NSOrderedDescending;
    return [mb->milestoneId compare:ma->milestoneId];
}

static NSString *lumenHistoryDateKey(NSDate *date)
{
    NSCalendarDate *day = LMFormatsDay(date, nil);
    return [NSString stringWithFormat:@"%04ld-%02ld-%02ld",
        (long)[day yearOfCommonEra], (long)[day monthOfYear], (long)[day dayOfMonth]];
}

static void lumenAssignMilestoneLabels(NSArray *milestones)
{
    NSDate *nowDate = [NSDate date];
    NSTimeInterval now = [nowDate timeIntervalSince1970];
    NSCalendarDate *today = LMFormatsDay(nowDate, nil);
    NSString *todayKey = lumenHistoryDateKey(nowDate);
    NSString *yesterdayKey = lumenHistoryDateKey([nowDate dateByAddingTimeInterval:-86400.0]);
    NSInteger thisYear = [today yearOfCommonEra];

    NSCountedSet *assistantCount = [NSCountedSet set];
    NSCountedSet *dayCounts = [NSCountedSet set];
    for (FilesHistoryMilestone *m in milestones) {
        if ([m->kind isEqualToString:@"assistant"] || [m->label isEqualToString:@"Before Assistant edit"]) {
            [assistantCount addObject:@"assistant"];
        } else {
            [dayCounts addObject:lumenHistoryDateKey(m->date)];
        }
    }

    for (FilesHistoryMilestone *m in milestones) {
        NSCalendarDate *day = LMFormatsDay(m->date, nil);
        NSString *dayKey = lumenHistoryDateKey(m->date);
        NSString *clock = LMFormatClock([day hourOfDay], [day minuteOfHour]);
        NSTimeInterval age = now - m->timestamp;

        if ([m->kind isEqualToString:@"assistant"] || [m->label isEqualToString:@"Before Assistant edit"]) {
            m->whenLabel = [@"Before Assistant edit" copy];
            m->pillTitle = ([assistantCount countForObject:@"assistant"] > 1)
                ? [[NSString stringWithFormat:@"Before Assistant edit · %@", clock] copy]
                : [@"Before Assistant edit" copy];
        } else if ([m->kind isEqualToString:@"manual"] && [m->label length] &&
                   ![m->label isEqualToString:@"Saved automatically"]) {
            m->whenLabel = [m->label copy];
            m->pillTitle = [m->label copy];
        } else if (age >= -5 && age < 60) {
            m->pillTitle = [@"1m ago" copy];
            m->whenLabel = [[NSString stringWithFormat:@"Today, %@", clock] copy];
        } else if (age >= 60 && age < 3600) {
            long mins = (long)floor(age / 60.0);
            m->pillTitle = [[NSString stringWithFormat:@"%ldm ago", mins] copy];
            m->whenLabel = [[NSString stringWithFormat:@"Today, %@", clock] copy];
        } else if ([dayKey isEqualToString:todayKey]) {
            m->pillTitle = [[NSString stringWithFormat:@"Today, %@", clock] copy];
            m->whenLabel = [m->pillTitle copy];
        } else if ([dayKey isEqualToString:yesterdayKey]) {
            m->pillTitle = ([dayCounts countForObject:dayKey] > 1)
                ? [[NSString stringWithFormat:@"Yesterday, %@", clock] copy]
                : [@"Yesterday" copy];
            m->whenLabel = [[NSString stringWithFormat:@"Yesterday, %@", clock] copy];
        } else if ([day yearOfCommonEra] == thisYear) {
            NSString *shortDay = [NSString stringWithFormat:@"%@ %ld",
                [day descriptionWithCalendarFormat:@"%a %b"], (long)[day dayOfMonth]];
            m->pillTitle = ([dayCounts countForObject:dayKey] > 1)
                ? [[NSString stringWithFormat:@"%@, %@", shortDay, clock] copy]
                : [shortDay copy];
            m->whenLabel = [[NSString stringWithFormat:@"%@, %@", shortDay, clock] copy];
        } else {
            NSString *full = LMFormatDate(m->date, nil, LMDateYear);
            m->pillTitle = [full copy];
            m->whenLabel = [[NSString stringWithFormat:@"%@, %@", full, clock] copy];
        }
    }
}

// --- LMHistoryNode ---

@interface LMHistoryNode : LMFSNode {
@private
    NSString *hMilestoneId;
    NSString *hLivePath;
    NSString *hRemovedText;
    BOOL hRemoved;
}
+ (instancetype)nodeInFolder:(NSString *)folder
                        name:(NSString *)entryName
                        stat:(const struct stat *)st
                 milestoneId:(NSString *)mid
                    livePath:(NSString *)livePath
                     removed:(BOOL)removed
                 removedText:(NSString *)removedText;
@end

@implementation LMFSNode (History)
- (BOOL)isHistoryEntry { return NO; }
- (BOOL)isRemovedHistoryEntry { return NO; }
- (NSString *)historyRemovedText { return nil; }
- (NSString *)historyMilestoneId { return nil; }
- (NSString *)historyLivePath { return nil; }
@end

@implementation LMHistoryNode
+ (instancetype)nodeInFolder:(NSString *)folder
                        name:(NSString *)entryName
                        stat:(const struct stat *)st
                 milestoneId:(NSString *)mid
                    livePath:(NSString *)livePath
                     removed:(BOOL)removed
                 removedText:(NSString *)removedText
{
    LMHistoryNode *node = [[[self alloc] initInFolder:folder name:entryName type:0] autorelease];
    if (!node) return nil;
    [node takeStat:st];
    node->hMilestoneId = [mid copy];
    node->hLivePath = [livePath copy];
    node->hRemoved = removed;
    node->hRemovedText = [removedText copy];
    return node;
}
- (void)dealloc
{
    [hMilestoneId release];
    [hLivePath release];
    [hRemovedText release];
    [super dealloc];
}
- (BOOL)isWritable { return NO; }
- (BOOL)isDeletable { return NO; }
- (BOOL)isArchive { return NO; }
- (BOOL)isHistoryEntry { return YES; }
- (BOOL)isRemovedHistoryEntry { return hRemoved; }
- (NSString *)historyRemovedText { return hRemovedText; }
- (NSString *)historyMilestoneId { return hMilestoneId; }
- (NSString *)historyLivePath { return hLivePath; }
@end

// --- Snapshot Discovery & Digest Computation (Worker Thread Only) ---

static uint64_t lumenFNVUpdate(uint64_t h, const void *bytes, size_t len)
{
    const unsigned char *p = (const unsigned char *)bytes;
    for (size_t i = 0; i < len; i++) {
        h ^= (uint64_t)p[i];
        h *= 1099511628211ULL;
    }
    return h;
}

static int lumenCompareCStrPtr(const void *a, const void *b)
{
    return strcmp(*(const char *const *)a, *(const char *const *)b);
}

static void lumenHashRegularFileSample(int dirFd, const char *name, off_t size, uint64_t *hash)
{
    enum { Sample = 65536 };
    int fd = openat(dirFd, name, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC);
    if (fd < 0) return;
    char *buf = (char *)malloc(Sample);
    if (!buf) { close(fd); return; }
    ssize_t n = pread(fd, buf, (size_t)MIN((off_t)Sample, size), 0);
    if (n > 0) *hash = lumenFNVUpdate(*hash, buf, (size_t)n);
    if (size > Sample) {
        off_t tailOff = size - Sample;
        n = pread(fd, buf, Sample, tailOff);
        if (n > 0) *hash = lumenFNVUpdate(*hash, buf, (size_t)n);
    }
    free(buf);
    close(fd);
}

static NSString *lumenHistoryDigestForDir(NSString *baseDir, NSString *relPath, BOOL *outExists)
{
    if (outExists) *outExists = NO;
    int fd = lumenOpenDirNoFollow(baseDir, relPath);
    if (fd < 0) return @"<ABSENT>";
    if (outExists) *outExists = YES;
    size_t count = 0;
    char **names = treeNames(fd, &count);
    if (!names) { close(fd); return @"<UNREADABLE>"; }
    if (count > 1) qsort(names, count, sizeof *names, lumenCompareCStrPtr);
    uint64_t h = 14695981039346656037ULL;
    for (size_t i = 0; i < count; i++) {
        const char *name = names[i];
        struct stat st;
        if (fstatat(fd, name, &st, AT_SYMLINK_NOFOLLOW) != 0) continue;
        h = lumenFNVUpdate(h, name, strlen(name) + 1);
        mode_t kindBits = st.st_mode & S_IFMT;
        h = lumenFNVUpdate(h, &kindBits, sizeof kindBits);
        if (S_ISREG(st.st_mode)) {
            int64_t sz = (int64_t)st.st_size;
            h = lumenFNVUpdate(h, &sz, sizeof sz);
            lumenHashRegularFileSample(fd, name, st.st_size, &h);
        } else if (S_ISLNK(st.st_mode)) {
            char target[PATH_MAX];
            ssize_t ln = readlinkat(fd, name, target, sizeof target);
            if (ln > 0) h = lumenFNVUpdate(h, target, (size_t)ln);
        } else if (S_ISDIR(st.st_mode)) {
            int sub = openat(fd, name, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC);
            if (sub >= 0) {
                size_t scount = 0;
                char **snames = treeNames(sub, &scount);
                if (snames) {
                    if (scount > 1) qsort(snames, scount, sizeof *snames, lumenCompareCStrPtr);
                    size_t cap = MIN(scount, (size_t)256);
                    for (size_t j = 0; j < cap; j++) {
                        struct stat sst;
                        if (fstatat(sub, snames[j], &sst, AT_SYMLINK_NOFOLLOW) != 0) continue;
                        h = lumenFNVUpdate(h, snames[j], strlen(snames[j]) + 1);
                        mode_t sk = sst.st_mode & S_IFMT;
                        int64_t ssz = S_ISREG(sst.st_mode) ? (int64_t)sst.st_size : 0;
                        h = lumenFNVUpdate(h, &sk, sizeof sk);
                        h = lumenFNVUpdate(h, &ssz, sizeof ssz);
                    }
                    treeForget(snames, scount);
                }
                close(sub);
            }
        }
    }
    treeForget(names, count);
    close(fd);
    return [NSString stringWithFormat:@"%016llx", (unsigned long long)h];
}

static NSArray *lumenBackupHistoryRoots(void)
{
    NSMutableArray *roots = [NSMutableArray array];
    NSString *env = lumenCleanAbsEnvPath("LUMEN_BACKUP_HISTORY_DIR");
    if (env) {
        [roots addObject:env];
        return roots;
    }
    NSString *login = NSUserName();
    if (![login length] || [login rangeOfString:@"/"].location != NSNotFound) return roots;
    NSArray *bases = [NSArray arrayWithObjects:
        [@"/media" stringByAppendingPathComponent:login],
        [@"/run/media" stringByAppendingPathComponent:login],
        @"/mnt",
        nil];
    for (NSString *base in bases) {
        int fd = open([base fileSystemRepresentation], O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC);
        if (fd < 0) continue;
        size_t count = 0;
        char **names = treeNames(fd, &count);
        if (names) {
            for (size_t i = 0; i < count; i++) {
                NSString *drive = [NSString stringWithUTF8String:names[i]];
                if (![drive length]) continue;
                NSString *cand = [[[base stringByAppendingPathComponent:drive]
                    stringByAppendingPathComponent:@".lumenstep-backup"]
                    stringByAppendingPathComponent:login];
                int cfd = lumenOpenDirNoFollow(cand, @"");
                if (cfd >= 0) {
                    close(cfd);
                    [roots addObject:cand];
                }
            }
            treeForget(names, count);
        }
        close(fd);
    }
    return roots;
}

static void lumenScanMilestonesInRoot(NSString *rootPath, BOOL isDriveRoot, NSMutableArray *outMilestones)
{
    if (![rootPath length]) return;
    int rfd = open([rootPath fileSystemRepresentation], O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC);
    if (rfd < 0) return;
    size_t count = 0;
    char **names = treeNames(rfd, &count);
    if (!names) { close(rfd); return; }
    for (size_t i = 0; i < count; i++) {
        NSString *mid = [NSString stringWithUTF8String:names[i]];
        if (!lumenValidMilestoneId(mid)) continue;
        int mfd = openat(rfd, names[i], O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC);
        if (mfd < 0) continue;
        int filesFd = openat(mfd, "files", O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC);
        if (filesFd < 0) { close(mfd); continue; }
        close(filesFd);
        NSData *metaData = lumenReadSmallFileNoFollow(mfd, "meta.json", 65536);
        close(mfd);
        if (![metaData length]) continue;
        id json = [NSJSONSerialization JSONObjectWithData:metaData options:0 error:NULL];
        if (![json isKindOfClass:[NSDictionary class]]) continue;
        NSDictionary *meta = (NSDictionary *)json;
        id tsObj = [meta objectForKey:@"timestamp"];
        if (![tsObj respondsToSelector:@selector(doubleValue)]) continue;
        NSTimeInterval ts = [tsObj doubleValue];
        if (!isfinite(ts) || ts <= 0) continue;

        FilesHistoryMilestone *m = [[FilesHistoryMilestone new] autorelease];
        m->milestoneId = [mid copy];
        m->rootPath = [[rootPath stringByAppendingPathComponent:mid] copy];
        m->filesRootPath = [[m->rootPath stringByAppendingPathComponent:@"files"] copy];
        m->timestamp = ts;
        m->date = [[NSDate alloc] initWithTimeIntervalSince1970:ts];
        NSString *rawKind = [meta objectForKey:@"kind"];
        m->kind = [([rawKind isKindOfClass:[NSString class]] && [rawKind length]) ? rawKind : @"hourly" copy];
        NSString *rawLabel = [meta objectForKey:@"label"];
        m->label = [([rawLabel isKindOfClass:[NSString class]] && [rawLabel length]) ? rawLabel : @"Saved automatically" copy];
        NSString *rawSource = [meta objectForKey:@"source"];
        m->source = [([rawSource isKindOfClass:[NSString class]] && [rawSource isEqualToString:@"drive"]) || isDriveRoot
            ? @"drive" : @"local" copy];
        id genObj = [meta objectForKey:@"generation"];
        m->generation = [genObj respondsToSelector:@selector(longLongValue)] ? [genObj longLongValue] : 0LL;
        NSString *rawDrive = [meta objectForKey:@"drive_name"];
        if ([rawDrive isKindOfClass:[NSString class]] && [rawDrive length]) {
            m->driveName = [rawDrive copy];
        } else if (isDriveRoot) {
            NSString *guess = [[[rootPath stringByDeletingLastPathComponent] stringByDeletingLastPathComponent] lastPathComponent];
            if ([guess length]) m->driveName = [guess copy];
        }
        [outMilestones addObject:m];
    }
    treeForget(names, count);
    close(rfd);
}

static id lumenHistoryDiscoverWork(NSString *liveDir, id context, LMDiskAsk *ask)
{
    (void)context; (void)ask;
    NSString *sourceRoot = lumenHistorySourceRoot();
    NSString *relPath = lumenHistoryRelativeSubpath(liveDir, sourceRoot);
    NSMutableArray *milestones = [NSMutableArray array];
    NSString *localRoot = lumenLocalHistoryRoot();
    if (localRoot) lumenScanMilestonesInRoot(localRoot, NO, milestones);
    for (NSString *bRoot in lumenBackupHistoryRoots()) {
        lumenScanMilestonesInRoot(bRoot, YES, milestones);
    }
    [milestones sortUsingFunction:lumenCompareMilestonesNewestFirst context:NULL];
    lumenAssignMilestoneLabels(milestones);

    BOOL liveExists = NO;
    NSString *liveDigest = relPath ? lumenHistoryDigestForDir(sourceRoot, relPath, &liveExists) : @"<ABSENT>";
    NSUInteger count = [milestones count];
    NSMutableArray *digests = [NSMutableArray arrayWithCapacity:count];
    for (NSUInteger i = 0; i < count; i++) {
        FilesHistoryMilestone *m = [milestones objectAtIndex:i];
        BOOL exists = NO;
        NSString *d = relPath ? lumenHistoryDigestForDir(m->filesRootPath, relPath, &exists) : @"<ABSENT>";
        m->folderExists = exists;
        [digests addObject:d];
    }
    BOOL anyNewerChanged = NO;
    for (NSUInteger i = 0; i < count; i++) {
        FilesHistoryMilestone *m = [milestones objectAtIndex:i];
        NSString *d = [digests objectAtIndex:i];
        if (i + 1 < count) {
            NSString *older = [digests objectAtIndex:i + 1];
            m->changedHere = ![d isEqualToString:older];
            if (m->changedHere) anyNewerChanged = YES;
        } else {
            m->changedHere = m->folderExists && (![d isEqualToString:liveDigest] || anyNewerChanged);
        }
    }
    return [NSDictionary dictionaryWithObjectsAndKeys:
        milestones, @"milestones",
        [NSNumber numberWithBool:(relPath != nil)], @"covered",
        liveDir ?: @"", @"liveDir",
        nil];
}

// Builds the directory listing (LMHistoryNode array) for `liveDir` at `selectedMilestoneId` (nil = Now),
// optionally overlaying deleted items when `showRemoved` is YES.
static id lumenHistoryListWork(NSString *liveDir, id context, LMDiskAsk *ask)
{
    (void)ask;
    NSDictionary *params = (NSDictionary *)context;
    NSArray *milestones = [params objectForKey:@"milestones"];
    NSString *selectedId = [params objectForKey:@"milestoneId"];
    if (selectedId == (id)[NSNull null]) selectedId = nil;
    BOOL showRemoved = [[params objectForKey:@"showRemoved"] boolValue];
    BOOL includeHidden = [[params objectForKey:@"showHidden"] boolValue];
    NSString *sourceRoot = lumenHistorySourceRoot();
    NSString *relPath = lumenHistoryRelativeSubpath(liveDir, sourceRoot);
    if (!relPath) return [NSArray array];

    NSUInteger selIdx = NSNotFound;
    FilesHistoryMilestone *selM = nil;
    if ([selectedId length]) {
        for (NSUInteger i = 0; i < [milestones count]; i++) {
            FilesHistoryMilestone *m = [milestones objectAtIndex:i];
            if ([m->milestoneId isEqualToString:selectedId]) {
                selIdx = i;
                selM = m;
                break;
            }
        }
    }

    // Read live entry names so we know which historical items were deleted before Now.
    NSMutableSet *liveNames = [NSMutableSet set];
    int liveFd = lumenOpenDirNoFollow(sourceRoot, relPath);
    if (liveFd >= 0) {
        size_t lcount = 0;
        char **lnames = treeNames(liveFd, &lcount);
        if (lnames) {
            for (size_t i = 0; i < lcount; i++) {
                NSString *en = [NSString stringWithUTF8String:lnames[i]];
                if ([en length]) [liveNames addObject:en];
            }
            treeForget(lnames, lcount);
        }
        close(liveFd);
    }

    NSString *baseDir = selM ? selM->filesRootPath : sourceRoot;
    NSString *fullBaseDir = [relPath length] ? [baseDir stringByAppendingPathComponent:relPath] : baseDir;
    NSMutableArray *result = [NSMutableArray array];
    NSMutableSet *presentNames = [NSMutableSet set];

    int bfd = lumenOpenDirNoFollow(baseDir, relPath);
    if (bfd >= 0) {
        size_t bcount = 0;
        char **bnames = treeNames(bfd, &bcount);
        if (bnames) {
            NSFileManager *fm = [NSFileManager defaultManager];
            for (size_t i = 0; i < bcount; i++) {
                struct stat st;
                if (fstatat(bfd, bnames[i], &st, AT_SYMLINK_NOFOLLOW) != 0) continue;
                if (S_ISLNK(st.st_mode)) continue;
                NSString *en = [fm stringWithFileSystemRepresentation:bnames[i] length:strlen(bnames[i])];
                if (![en length]) continue;
                [presentNames addObject:en];
                if (!includeHidden && [en hasPrefix:@"."]) continue;
                BOOL missingNow = (selM != nil) && ![liveNames containsObject:en];
                NSString *remText = nil;
                if (missingNow && showRemoved) {
                    NSString *when = @"today";
                    for (NSInteger j = (NSInteger)selIdx - 1; j >= 0; j--) {
                        FilesHistoryMilestone *newer = [milestones objectAtIndex:(NSUInteger)j];
                        int nfd = lumenOpenDirNoFollow(newer->filesRootPath, relPath);
                        BOOL stillThere = NO;
                        if (nfd >= 0) {
                            struct stat nst;
                            stillThere = (fstatat(nfd, bnames[i], &nst, AT_SYMLINK_NOFOLLOW) == 0 && !S_ISLNK(nst.st_mode));
                            close(nfd);
                        }
                        if (!stillThere) {
                            when = [newer->pillTitle length] ? newer->pillTitle : (newer->whenLabel ?: @"earlier");
                            break;
                        }
                    }
                    remText = [NSString stringWithFormat:@"Removed %@", when];
                }
                LMHistoryNode *node = [LMHistoryNode nodeInFolder:fullBaseDir
                                                             name:en
                                                             stat:&st
                                                      milestoneId:(selM ? selM->milestoneId : nil)
                                                         livePath:[liveDir stringByAppendingPathComponent:en]
                                                          removed:missingNow
                                                      removedText:remText];
                if (node) [result addObject:node];
            }
            treeForget(bnames, bcount);
        }
        close(bfd);
    }

    if (showRemoved) {
        NSFileManager *fm = [NSFileManager defaultManager];
        for (NSUInteger i = 0; i < [milestones count]; i++) {
            FilesHistoryMilestone *m = [milestones objectAtIndex:i];
            int mfd = lumenOpenDirNoFollow(m->filesRootPath, relPath);
            if (mfd < 0) continue;
            size_t mcount = 0;
            char **mnames = treeNames(mfd, &mcount);
            if (mnames) {
                NSString *mDir = [relPath length] ? [m->filesRootPath stringByAppendingPathComponent:relPath] : m->filesRootPath;
                for (size_t j = 0; j < mcount; j++) {
                    NSString *en = [fm stringWithFileSystemRepresentation:mnames[j] length:strlen(mnames[j])];
                    if (![en length] || (!includeHidden && [en hasPrefix:@"."])) continue;
                    if ([liveNames containsObject:en] || [presentNames containsObject:en]) continue;
                    struct stat st;
                    if (fstatat(mfd, mnames[j], &st, AT_SYMLINK_NOFOLLOW) != 0 || S_ISLNK(st.st_mode)) continue;
                    [presentNames addObject:en];
                    NSString *when = @"today";
                    if (i > 0) {
                        FilesHistoryMilestone *goneIn = [milestones objectAtIndex:i - 1];
                        when = [goneIn->pillTitle length] ? goneIn->pillTitle : (goneIn->whenLabel ?: @"earlier");
                    }
                    LMHistoryNode *node = [LMHistoryNode nodeInFolder:mDir
                                                                 name:en
                                                                 stat:&st
                                                          milestoneId:m->milestoneId
                                                             livePath:[liveDir stringByAppendingPathComponent:en]
                                                              removed:YES
                                                          removedText:[NSString stringWithFormat:@"Removed %@", when]];
                    if (node) [result addObject:node];
                }
                treeForget(mnames, mcount);
            }
            close(mfd);
        }
    }
    return result;
}

static NSString *lumenReadTextFileNoFollow(NSString *path, size_t maxBytes)
{
    NSString *parent = [path stringByDeletingLastPathComponent];
    NSString *leaf = [path lastPathComponent];
    int pfd = lumenOpenDirNoFollow(parent, @"");
    if (pfd < 0) return nil;
    NSData *data = lumenReadSmallFileNoFollow(pfd, [leaf fileSystemRepresentation], maxBytes);
    close(pfd);
    if (!data) return nil;
    return filesTextIn(data);
}

static id lumenHistoryCompareWork(NSString *livePath, id context, LMDiskAsk *ask)
{
    (void)ask;
    NSDictionary *params = (NSDictionary *)context;
    NSArray *milestones = [params objectForKey:@"milestones"];
    NSString *sourceRoot = lumenHistorySourceRoot();
    NSString *relPath = lumenHistoryRelativeSubpath(livePath, sourceRoot);
    if (!relPath || ![relPath length]) return nil;
    NSString *currentText = lumenReadTextFileNoFollow(livePath, 2 * 1024 * 1024);
    if (!currentText) return nil;

    NSMutableArray *entries = [NSMutableArray array];
    NSMutableDictionary *textsById = [NSMutableDictionary dictionary];
    NSMutableDictionary *pathsById = [NSMutableDictionary dictionary];
    NSMutableDictionary *datesById = [NSMutableDictionary dictionary];

    for (FilesHistoryMilestone *m in milestones) {
        NSString *snapPath = [m->filesRootPath stringByAppendingPathComponent:relPath];
        NSString *text = lumenReadTextFileNoFollow(snapPath, 2 * 1024 * 1024);
        if (!text) continue;
        NSMutableDictionary *entry = [NSMutableDictionary dictionaryWithObjectsAndKeys:
            m->milestoneId, @"id",
            m->date, @"date",
            m->label ?: @"Saved automatically", @"reason",
            nil];
        if ([m->source isEqualToString:@"drive"] && [m->driveName length]) {
            [entry setObject:m->driveName forKey:@"author"];
        }
        [entries addObject:entry];
        [textsById setObject:text forKey:m->milestoneId];
        [pathsById setObject:snapPath forKey:m->milestoneId];
        [datesById setObject:m->date forKey:m->milestoneId];
    }
    return [NSDictionary dictionaryWithObjectsAndKeys:
        currentText, @"current",
        entries, @"entries",
        textsById, @"texts",
        pathsById, @"paths",
        datesById, @"dates",
        nil];
}

// --- FilesHistoryUndoTransfer ---

@interface FilesHistoryUndoTransfer : FilesTransfer {
@public
    BOOL isReplace;
    BOOL isRedo;
    NSString *livePath;
    NSString *displacedHoldPath;
    NSString *itemName;
}
+ (instancetype)undoForRestoredPath:(NSString *)live
                  displacedHoldPath:(NSString *)hold
                          isReplace:(BOOL)replace
                             isRedo:(BOOL)redo
                           revision:(NSString *)stamp;
@end

@implementation FilesHistoryUndoTransfer
+ (instancetype)undoForRestoredPath:(NSString *)live
                  displacedHoldPath:(NSString *)hold
                          isReplace:(BOOL)replace
                             isRedo:(BOOL)redo
                           revision:(NSString *)stamp
{
    FilesHistoryUndoTransfer *t = [[self new] autorelease];
    t->isReplace = replace;
    t->isRedo = redo;
    t->livePath = [live copy];
    t->displacedHoldPath = [hold copy];
    t->itemName = [[live lastPathComponent] copy];
    t->source = [live copy];
    t->target = (replace || redo) ? [live copy] : nil;
    t->operation = replace ? FilesCopy : (redo ? FilesRestore : FilesTrash);
    t->originalOperation = replace ? FilesCopy : FilesRestore;
    t->revision = [stamp copy];
    t->cancel = g_cancellable_new();
    return t;
}
- (void)dealloc
{
    [livePath release];
    [displacedHoldPath release];
    [itemName release];
    [super dealloc];
}
- (NSDictionary *)collisionFacts { return nil; }
- (BOOL)canRetry { return NO; }
- (NSString *)phrase:(int)tense
{
    NSString *quoted = [NSString stringWithFormat:@"“%@”", itemName ?: @"item"];
    if (isReplace) {
        return tense == 2
            ? [NSString stringWithFormat:@"Restored previous %@", quoted]
            : [NSString stringWithFormat:@"Restoring previous %@", quoted];
    }
    if (isRedo) {
        return tense == 2
            ? [NSString stringWithFormat:@"Restored %@", quoted]
            : [NSString stringWithFormat:@"Restoring %@", quoted];
    }
    return tense == 2
        ? [NSString stringWithFormat:@"Removed restored %@", quoted]
        : [NSString stringWithFormat:@"Removing restored %@", quoted];
}
- (NSString *)run
{
    if (![livePath length]) return @"That item is no longer available.";
    int err = 0;
    if (isReplace) {
        if (![displacedHoldPath length] || !fileStamp(displacedHoldPath, YES)) {
            return @"The previous version is no longer available.";
        }
        NSString *nowStamp = fileStamp(livePath, NO);
        if (revision && nowStamp && ![revision isEqualToString:nowStamp]) {
            return [NSString stringWithFormat:@"“%@” changed after it was restored.", itemName];
        }
        NSString *tempHold = lumenHistoryNewHoldSlot(itemName);
        if (!tempHold) return @"Could not prepare undo storage.";
        if (nowStamp && !lumenHistoryMovePath(livePath, tempHold, &err)) {
            treeDiscard([tempHold stringByDeletingLastPathComponent]);
            return filesTrouble(err, NO, itemName, LMWaitNameOf([livePath stringByDeletingLastPathComponent]));
        }
        if (!lumenHistoryMovePath(displacedHoldPath, livePath, &err)) {
            if (nowStamp) lumenHistoryMovePath(tempHold, livePath, NULL);
            treeDiscard([tempHold stringByDeletingLastPathComponent]);
            return filesTrouble(err, NO, itemName, LMWaitNameOf([livePath stringByDeletingLastPathComponent]));
        }
        NSString *newStamp = fileStamp(livePath, NO);
        committed = [newStamp copy];
        [undo release];
        undo = [[FilesHistoryUndoTransfer undoForRestoredPath:livePath
                                            displacedHoldPath:tempHold
                                                    isReplace:YES
                                                       isRedo:!isRedo
                                                     revision:newStamp] retain];
        return nil;
    }

    if (!isRedo) {
        // Undo Restore: move the restored live item into private undo storage.
        NSString *nowStamp = fileStamp(livePath, NO);
        if (!nowStamp) return [NSString stringWithFormat:@"“%@” is no longer there.", itemName];
        if (revision && ![revision isEqualToString:nowStamp]) {
            return [NSString stringWithFormat:@"“%@” changed after it was restored.", itemName];
        }
        NSString *tempHold = lumenHistoryNewHoldSlot(itemName);
        if (!tempHold) return @"Could not prepare undo storage.";
        if (!lumenHistoryMovePath(livePath, tempHold, &err)) {
            treeDiscard([tempHold stringByDeletingLastPathComponent]);
            return filesTrouble(err, NO, itemName, LMWaitNameOf([livePath stringByDeletingLastPathComponent]));
        }
        committed = nil;
        [undo release];
        undo = [[FilesHistoryUndoTransfer undoForRestoredPath:livePath
                                            displacedHoldPath:tempHold
                                                    isReplace:NO
                                                       isRedo:YES
                                                     revision:nil] retain];
        return nil;
    }

    // Redo Restore: move the held restored item back if the destination is still free.
    if (![displacedHoldPath length] || !fileStamp(displacedHoldPath, YES)) {
        return @"The restored item is no longer available.";
    }
    if (fileStamp(livePath, YES)) {
        return [NSString stringWithFormat:@"“%@” is already there.", itemName];
    }
    if (!lumenHistoryMovePath(displacedHoldPath, livePath, &err)) {
        return filesTrouble(err, NO, itemName, LMWaitNameOf([livePath stringByDeletingLastPathComponent]));
    }
    NSString *newStamp = fileStamp(livePath, NO);
    committed = [newStamp copy];
    [undo release];
    undo = [[FilesHistoryUndoTransfer undoForRestoredPath:livePath
                                        displacedHoldPath:nil
                                                isReplace:NO
                                                   isRedo:NO
                                                 revision:newStamp] retain];
    return nil;
}
@end

// --- Restore Pre-flight & Execution Workers ---

static NSString *lumenDescribeEntry(NSString *path, struct stat *stOut)
{
    struct stat st;
    if (lstat([path fileSystemRepresentation], &st) != 0) return @"Unavailable";
    if (stOut) *stOut = st;
    NSDate *mtime = [NSDate dateWithTimeIntervalSince1970:(NSTimeInterval)st.st_mtim.tv_sec];
    NSString *dateStr = LMFormatDateTime(mtime, nil, 0);
    if (S_ISDIR(st.st_mode)) return [NSString stringWithFormat:@"Folder · %@", dateStr];
    return [NSString stringWithFormat:@"%@ · %@", formatByteSize((unsigned long long)MAX(0LL, (long long)st.st_size)), dateStr];
}

static id lumenHistoryPreflightWork(NSString *destDir, id context, LMDiskAsk *ask)
{
    (void)ask;
    NSDictionary *params = (NSDictionary *)context;
    NSArray *items = [params objectForKey:@"items"];
    BOOL copyOnly = [[params objectForKey:@"copyOnly"] boolValue];
    NSMutableArray *plan = [NSMutableArray array];
    NSUInteger conflicts = 0;

    for (NSDictionary *entry in items) {
        NSString *srcPath = [entry objectForKey:@"source"];
        NSString *name = [srcPath lastPathComponent];
        NSDate *mDate = [entry objectForKey:@"date"];
        NSString *targetPath = [destDir stringByAppendingPathComponent:name];
        NSString *datedPath = lumenHistoryDatedName(name, mDate, destDir);
        BOOL exists = !copyOnly && (fileStamp(targetPath, YES) != nil);
        if (exists) conflicts++;
        NSString *useTarget = copyOnly ? datedPath : targetPath;
        NSMutableDictionary *row = [NSMutableDictionary dictionaryWithObjectsAndKeys:
            srcPath, @"source",
            useTarget, @"target",
            datedPath, @"datedTarget",
            name, @"name",
            [NSNumber numberWithBool:exists], @"exists",
            lumenDescribeEntry(srcPath, NULL), @"incomingDesc",
            nil];
        if (exists) {
            NSString *stamp = fileStamp(targetPath, NO);
            if (stamp) [row setObject:stamp forKey:@"expectedStamp"];
            [row setObject:lumenDescribeEntry(targetPath, NULL) forKey:@"existingDesc"];
        }
        [plan addObject:row];
    }
    return [NSDictionary dictionaryWithObjectsAndKeys:
        plan, @"plan",
        destDir, @"destDir",
        [NSNumber numberWithUnsignedInteger:conflicts], @"conflicts",
        [NSNumber numberWithBool:copyOnly], @"copyOnly",
        nil];
}

// Restores staged items atomically with FICLONE zero-copy when supported.
// mode: @"free" | @"keepboth" | @"replace"
static id lumenHistoryExecuteRestoreWork(NSString *destDir, id context, LMDiskAsk *ask)
{
    (void)ask;
    NSDictionary *params = (NSDictionary *)context;
    NSArray *plan = [params objectForKey:@"plan"];
    NSString *mode = [params objectForKey:@"mode"];
    BOOL keepBoth = [mode isEqualToString:@"keepboth"];
    BOOL replace = [mode isEqualToString:@"replace"];

    int destFd = open([destDir fileSystemRepresentation], O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC);
    if (destFd < 0) return [NSDictionary dictionaryWithObject:filesTrouble(errno, NO, @"", LMWaitNameOf(destDir)) forKey:@"error"];
    close(destFd);

    NSMutableArray *created = [NSMutableArray array];
    NSMutableArray *undoBatch = [NSMutableArray array];
    NSString *error = nil;
    NSUInteger replacedCount = 0;

    for (NSDictionary *row in plan) {
        NSString *srcPath = [row objectForKey:@"source"];
        NSString *name = [row objectForKey:@"name"];
        BOOL exists = [[row objectForKey:@"exists"] boolValue];
        NSString *targetPath = keepBoth && exists ? [row objectForKey:@"datedTarget"] : [row objectForKey:@"target"];
        if (keepBoth && exists && fileStamp(targetPath, YES)) {
            targetPath = lumenHistoryDatedName(name, [NSDate date], destDir);
        }

        // Revalidate live target before replacing.
        NSString *expectedStamp = [row objectForKey:@"expectedStamp"];
        if (replace && exists && expectedStamp) {
            NSString *nowStamp = fileStamp(targetPath, NO);
            if (!nowStamp || ![nowStamp isEqualToString:expectedStamp]) {
                error = [NSString stringWithFormat:@"“%@” changed while you were reviewing it. Try restoring again.", name];
                break;
            }
        }

        NSString *stageDir = [destDir stringByAppendingPathComponent:
            [NSString stringWithFormat:@".lumen-transfer-%@", [[NSUUID UUID] UUIDString]]];
        int stageFd = treeStage(stageDir);
        if (stageFd < 0) {
            error = filesTrouble(errno, NO, name, LMWaitNameOf(destDir));
            break;
        }
        int fromFd = treeFolderOf(srcPath);
        if (fromFd < 0) {
            close(stageFd);
            treeDiscard(stageDir);
            error = filesTrouble(errno, YES, name, LMWaitNameOf(destDir));
            break;
        }
        FilesTree t = { .unlinked = [NSMutableSet set] };
        const char *stagedLeaf = "data";
        BOOL copied = treeCopy(fromFd, treeLeaf(srcPath), stageFd, stagedLeaf, &t);
        close(fromFd);
        if (!copied) {
            close(stageFd);
            treeDiscard(stageDir);
            error = treeTrouble(&t, LMWaitNameOf(destDir));
            break;
        }
        lumenHistoryMakeWritable(stageFd, stagedLeaf);
        close(stageFd);
        NSString *stagedPath = [stageDir stringByAppendingPathComponent:@"data"];

        if (replace && exists) {
            NSString *holdPath = lumenHistoryNewHoldSlot(name);
            int mvErr = 0;
            if (!holdPath || !lumenHistoryMovePath(targetPath, holdPath, &mvErr)) {
                treeDiscard(stageDir);
                if (holdPath) treeDiscard([holdPath stringByDeletingLastPathComponent]);
                error = filesTrouble(mvErr ?: EIO, NO, name, LMWaitNameOf(destDir));
                break;
            }
            if (!publishPath(stagedPath, targetPath)) {
                int pubErr = errno;
                lumenHistoryMovePath(holdPath, targetPath, NULL);
                treeDiscard(stageDir);
                treeDiscard([holdPath stringByDeletingLastPathComponent]);
                error = filesTrouble(pubErr, NO, name, LMWaitNameOf(destDir));
                break;
            }
            treeDiscard(stageDir);
            NSString *newStamp = fileStamp(targetPath, NO);
            [undoBatch addObject:[FilesHistoryUndoTransfer undoForRestoredPath:targetPath
                                                             displacedHoldPath:holdPath
                                                                     isReplace:YES
                                                                        isRedo:NO
                                                                      revision:newStamp]];
            [created addObject:targetPath];
            replacedCount++;
        } else {
            if (!publishPath(stagedPath, targetPath)) {
                int pubErr = errno;
                treeDiscard(stageDir);
                error = (pubErr == EEXIST)
                    ? [NSString stringWithFormat:@"“%@” already exists in “%@”.", [targetPath lastPathComponent], LMWaitNameOf(destDir)]
                    : filesTrouble(pubErr, NO, name, LMWaitNameOf(destDir));
                break;
            }
            treeDiscard(stageDir);
            NSString *newStamp = fileStamp(targetPath, NO);
            [undoBatch addObject:[FilesHistoryUndoTransfer undoForRestoredPath:targetPath
                                                             displacedHoldPath:nil
                                                                     isReplace:NO
                                                                        isRedo:NO
                                                                      revision:newStamp]];
            [created addObject:targetPath];
        }
    }

    NSMutableDictionary *out = [NSMutableDictionary dictionaryWithObjectsAndKeys:
        created, @"created",
        undoBatch, @"undoBatch",
        destDir, @"destDir",
        [NSNumber numberWithUnsignedInteger:replacedCount], @"replacedCount",
        mode ?: @"free", @"mode",
        nil];
    if (error) [out setObject:error forKey:@"error"];
    return out;
}

// --- FilesHistoryPillButton (Tabular Numerals, Zero Width Jitter) ---

@interface FilesHistoryPillButton : LMBarButton {
@public
    NSString *milestoneId;
    BOOL dimmedUnchanged;
    BOOL isNowPill;
}
- (CGFloat)stablePillWidth;
@end

@implementation FilesHistoryPillButton
- (void)dealloc
{
    [milestoneId release];
    [super dealloc];
}
- (CGFloat)stablePillWidth
{
    NSString *label = [self title] ?: @"";
    CGFloat pt = [[self font] pointSize] > 0 ? [[self font] pointSize] : (CGFloat)LMTypeCaptionSize;
    NSFont *measureFont = LMFontWeight(pt, LMTypeSemiBoldWeight);
    NSDictionary *attrs = [NSDictionary dictionaryWithObject:measureFont forKey:NSFontAttributeName];
    CGFloat tw = ceil(LMMeasureTabularString(label, attrs).width);
    return MAX(isNowPill ? 46.0 : 58.0, tw + 20.0);
}
- (void)drawRect:(NSRect)dirtyRect
{
    (void)dirtyRect;
    NSRect box = [self bounds];
    BOOL enabled = [self isEnabled];
    BOOL active = marked;
    LMControlUpdate(&motion, self, enabled, hover, held || [[self cell] isHighlighted], active);
    NSRect face = NSInsetRect(box, LMStrokeFocus, LMStrokeFocus);
    CGFloat r = MIN((CGFloat)LMRadiusControl, NSHeight(face) * 0.5);
    NSBezierPath *path = [NSBezierPath bezierPathWithRoundedRect:face xRadius:r yRadius:r];

    unsigned bgHex = active ? palette.accentSoft
        : (palette.buttonBg ? palette.buttonBg : palette.controlBg);
    [LMRawColor(bgHex) setFill];
    [path fill];

    if (motion.wash.value > 0.001) {
        [[LMRawColor(palette.ink) colorWithAlphaComponent:motion.wash.value * (dimmedUnchanged && !active ? 0.5 : 1.0)] setFill];
        [path fill];
    }

    unsigned edgeHex = active ? palette.accentBorder : palette.borderStrong;
    NSColor *edgeColor = LMRawColor(edgeHex);
    if (dimmedUnchanged && !active) edgeColor = [edgeColor colorWithAlphaComponent:0.45];
    [edgeColor setStroke];
    [path setLineWidth:active ? LMStrokeRule : 0.75];
    [path stroke];

    if ([[self window] isKeyWindow] && [[self window] firstResponder] == self) {
        [LMRawColor(palette.accentFocus) setStroke];
        [path setLineWidth:LMStrokeFocus];
        [path stroke];
    }

    NSString *label = [self title] ?: @"";
    CGFloat pt = [[self font] pointSize] > 0 ? [[self font] pointSize] : (CGFloat)LMTypeCaptionSize;
    NSFont *font = LMFontWeight(pt, active ? LMTypeSemiBoldWeight : LMTypeMediumWeight);
    unsigned inkHex = active ? palette.accentText : (dimmedUnchanged ? palette.muted : palette.ink);
    NSColor *inkColor = LMRawColor(inkHex);
    if (dimmedUnchanged && !active) inkColor = [inkColor colorWithAlphaComponent:0.70];
    NSDictionary *attrs = [NSDictionary dictionaryWithObjectsAndKeys:
        font, NSFontAttributeName, inkColor, NSForegroundColorAttributeName, nil];
    CGFloat avail = MAX(0.0, NSWidth(box) - 12.0);
    NSString *fitted = LMFitTabular(label, avail, attrs);
    NSSize sz = LMMeasureTabularString(fitted, attrs);
    CGFloat tx = round(NSMidX(box) - sz.width * 0.5);
    CGFloat ty = round(NSMidY(box) - sz.height * 0.5);
    LMDrawTabularString(fitted, NSMakePoint(tx, ty), attrs);
}
@end

// --- FilesHistoryPillsClipView ---

@class FilesHistoryBarView;
@interface FilesHistoryPillsClipView : NSView {
@public
    FilesHistoryBarView *barOwner;
    NSView *track;
    CGFloat scrollOffset;
    CGFloat contentWidth;
}
- (void)scrollOffsetTo:(CGFloat)offset;
- (void)revealRect:(NSRect)r;
@end

@interface FilesHistoryBarView : NSView {
@public
    FilesDemo *owner;
    LMBarButton *earlierButton;
    LMBarButton *laterButton;
    FilesHistoryPillsClipView *pillsViewport;
    NSMutableArray *pillButtons;
    LMBarButton *changedHereButton;
    LMBarButton *showRemovedButton;
    NSString *emptyNotice;
    BOOL compactMode;
    BOOL covered;
}
- (id)initWithOwner:(FilesDemo *)filesOwner;
- (void)rebuildPills:(NSArray *)milestones
          selectedId:(NSString *)selectedId
         changedOnly:(BOOL)changedOnly
             covered:(BOOL)isCovered
             palette:(LMPalette)p;
- (void)layoutForWidth:(CGFloat)w height:(CGFloat)h palette:(LMPalette)p;
- (void)revealSelectedPill;
- (NSArray *)visibleInteractiveControls;
- (void)checkOverlapAndClipLogForWidth:(CGFloat)w;
@end

@implementation FilesHistoryPillsClipView
- (id)initWithFrame:(NSRect)frame
{
    if ((self = [super initWithFrame:frame])) {
        track = [[[NSView alloc] initWithFrame:NSMakeRect(0, 0, frame.size.width, frame.size.height)] autorelease];
        [self addSubview:track];
    }
    return self;
}
- (BOOL)isFlipped { return YES; }
- (BOOL)lumenAllowsNavigationSwipeAt:(NSPoint)point
{
    return contentWidth <= NSWidth([self bounds]);
}
- (void)scrollOffsetTo:(CGFloat)offset
{
    CGFloat limit = MAX(0.0, contentWidth - NSWidth([self bounds]));
    scrollOffset = MAX(0.0, MIN(limit, round(offset)));
    [self setBoundsOrigin:NSMakePoint(scrollOffset, 0)];
    [self setNeedsDisplay:YES];
}
- (void)revealRect:(NSRect)r
{
    CGFloat viewW = NSWidth([self bounds]);
    if (viewW <= 0) return;
    if (NSMinX(r) < scrollOffset) [self scrollOffsetTo:NSMinX(r) - 6];
    else if (NSMaxX(r) > scrollOffset + viewW) [self scrollOffsetTo:NSMaxX(r) - viewW + 6];
    else [self scrollOffsetTo:scrollOffset];
}
- (void)scrollWheel:(NSEvent *)event
{
    CGFloat d = fabs([event deltaX]) > 0.01 ? [event deltaX] : [event deltaY];
    [self scrollOffsetTo:scrollOffset - d * 24.0];
}
@end

@implementation FilesHistoryBarView
- (id)initWithOwner:(FilesDemo *)filesOwner
{
    if ((self = [super initWithFrame:NSZeroRect])) {
        owner = filesOwner;
        covered = YES;
        pillButtons = [NSMutableArray new];

        earlierButton = [[[LMBarButton alloc] initWithFrame:NSZeroRect] autorelease];
        [earlierButton setOutlined:YES];
        [earlierButton setFont:LMFont(LMTypeCaptionSize, NO)];
        [earlierButton setTarget:owner];
        [earlierButton setAction:@selector(historyStepEarlier:)];
        [self addSubview:earlierButton];

        laterButton = [[[LMBarButton alloc] initWithFrame:NSZeroRect] autorelease];
        [laterButton setOutlined:YES];
        [laterButton setFont:LMFont(LMTypeCaptionSize, NO)];
        [laterButton setTarget:owner];
        [laterButton setAction:@selector(historyStepLater:)];
        [self addSubview:laterButton];

        pillsViewport = [[[FilesHistoryPillsClipView alloc] initWithFrame:NSZeroRect] autorelease];
        pillsViewport->barOwner = self;
        [self addSubview:pillsViewport];

        changedHereButton = [[[LMBarButton alloc] initWithFrame:NSZeroRect] autorelease];
        [changedHereButton setOutlined:YES];
        [changedHereButton setFont:LMFont(LMTypeCaptionSize, NO)];
        [changedHereButton setTarget:owner];
        [changedHereButton setAction:@selector(toggleHistoryChangedHere:)];
        [self addSubview:changedHereButton];

        showRemovedButton = [[[LMBarButton alloc] initWithFrame:NSZeroRect] autorelease];
        [showRemovedButton setOutlined:YES];
        [showRemovedButton setFont:LMFont(LMTypeCaptionSize, NO)];
        [showRemovedButton setTarget:owner];
        [showRemovedButton setAction:@selector(toggleHistoryShowRemoved:)];
        [self addSubview:showRemovedButton];
    }
    return self;
}
- (void)dealloc
{
    [pillButtons release];
    [emptyNotice release];
    [super dealloc];
}
- (BOOL)isFlipped { return YES; }

- (void)rebuildPills:(NSArray *)milestones
          selectedId:(NSString *)selectedId
         changedOnly:(BOOL)changedOnly
             covered:(BOOL)isCovered
             palette:(LMPalette)p
{
    covered = isCovered;
    for (NSView *b in pillButtons) [b removeFromSuperview];
    [pillButtons removeAllObjects];
    [emptyNotice release];
    emptyNotice = nil;

    if (!covered) {
        emptyNotice = [@"File History covers folders in Home." copy];
        [self setNeedsDisplay:YES];
        return;
    }

    FilesHistoryPillButton *nowPill = [[[FilesHistoryPillButton alloc] initWithFrame:NSZeroRect] autorelease];
    nowPill->isNowPill = YES;
    nowPill->milestoneId = nil;
    nowPill->dimmedUnchanged = NO;
    [nowPill setFont:LMFont(LMTypeCaptionSize, NO)];
    [nowPill setTarget:owner];
    [nowPill setAction:@selector(selectHistoryPill:)];
    [nowPill configure:@"Now (Current folder)" label:@"Now" selected:(selectedId == nil) palette:p];
    [pillsViewport->track addSubview:nowPill];
    [pillButtons addObject:nowPill];

    if (![milestones count]) {
        emptyNotice = [@"No earlier versions saved yet." copy];
    }

    for (FilesHistoryMilestone *m in milestones) {
        FilesHistoryPillButton *pb = [[[FilesHistoryPillButton alloc] initWithFrame:NSZeroRect] autorelease];
        pb->milestoneId = [m->milestoneId copy];
        pb->dimmedUnchanged = changedOnly && !m->changedHere;
        [pb setFont:LMFont(LMTypeCaptionSize, NO)];
        [pb setTarget:owner];
        [pb setAction:@selector(selectHistoryPill:)];
        BOOL isSel = (selectedId != nil && [selectedId isEqualToString:m->milestoneId]);
        NSString *tip = m->changedHere
            ? [NSString stringWithFormat:@"%@ (Changed in this folder)", m->whenLabel ?: m->pillTitle]
            : [NSString stringWithFormat:@"%@ (Unchanged in this folder)", m->whenLabel ?: m->pillTitle];
        if ([m->source isEqualToString:@"drive"] && [m->driveName length]) {
            tip = [tip stringByAppendingFormat:@" · On “%@”", m->driveName];
        }
        [pb configure:tip label:(m->pillTitle ?: m->whenLabel ?: @"Earlier") selected:isSel palette:p];
        [pillsViewport->track addSubview:pb];
        [pillButtons addObject:pb];
    }
    [self setNeedsDisplay:YES];
}

- (void)layoutForWidth:(CGFloat)w height:(CGFloat)h palette:(LMPalette)p
{
    BOOL rtl = LMViewIsRTL(self);
    NSRect bounds = NSMakeRect(0, 0, w, h);
    compactMode = (w < 680.0);

    NSFont *btnFont = LMFont(LMTypeCaptionSize, NO);
    NSDictionary *btnAttrs = [NSDictionary dictionaryWithObject:btnFont forKey:NSFontAttributeName];
    CGFloat pillH = 28.0;

    if (!compactMode) {
        CGFloat y = round((h - pillH) * 0.5);
        CGFloat eW = ceil([@"← Earlier" sizeWithAttributes:btnAttrs].width) + 20.0;
        CGFloat lW = ceil([@"Later →" sizeWithAttributes:btnAttrs].width) + 20.0;
        CGFloat cW = ceil([@"Changed Here" sizeWithAttributes:btnAttrs].width) + 22.0;
        CGFloat rW = ceil([@"Show Removed" sizeWithAttributes:btnAttrs].width) + 22.0;
        [earlierButton configure:@"Earlier (Step back in time)" label:@"← Earlier" selected:NO palette:p];
        [laterButton configure:@"Later (Step forward in time)" label:@"Later →" selected:NO palette:p];
        CGFloat x = 10.0;
        [earlierButton setFrame:LMLogicalRect(bounds, NSMakeRect(x, y, eW, pillH), rtl)]; x += eW + 4.0;
        [laterButton setFrame:LMLogicalRect(bounds, NSMakeRect(x, y, lW, pillH), rtl)]; x += lW + 8.0;

        CGFloat rx = w - 10.0 - rW;
        [showRemovedButton setFrame:LMLogicalRect(bounds, NSMakeRect(rx, y, rW, pillH), rtl)];
        rx -= 4.0 + cW;
        [changedHereButton setFrame:LMLogicalRect(bounds, NSMakeRect(rx, y, cW, pillH), rtl)];
        CGFloat vpW = MAX(48.0, rx - 8.0 - x);
        [pillsViewport setFrame:LMLogicalRect(bounds, NSMakeRect(x, y, vpW, pillH), rtl)];
    } else {
        // Compact 2-row layout (88 units high down to 320 wide, zero overlap/clipping).
        CGFloat pad = 8.0;
        CGFloat row1Y = 8.0;
        CGFloat row2Y = 48.0;
        [pillsViewport setFrame:LMLogicalRect(bounds, NSMakeRect(pad, row1Y, MAX(48.0, w - 2.0 * pad), pillH), rtl)];

        BOOL ultraNarrow = (w < 440.0);
        CGFloat eW = ultraNarrow ? 30.0 : ceil([@"← Earlier" sizeWithAttributes:btnAttrs].width) + 18.0;
        CGFloat lW = ultraNarrow ? 30.0 : ceil([@"Later →" sizeWithAttributes:btnAttrs].width) + 18.0;
        [earlierButton configure:@"Earlier (Step back in time)" label:(ultraNarrow ? @"←" : @"← Earlier") selected:NO palette:p];
        [laterButton configure:@"Later (Step forward in time)" label:(ultraNarrow ? @"→" : @"Later →") selected:NO palette:p];

        CGFloat availToggles = MAX(80.0, w - 2.0 * pad - eW - lW - 14.0);
        CGFloat wantC = ceil([@"Changed Here" sizeWithAttributes:btnAttrs].width) + 18.0;
        CGFloat wantR = ceil([@"Show Removed" sizeWithAttributes:btnAttrs].width) + 18.0;
        CGFloat cW = wantC, rW = wantR;
        if (wantC + wantR + 4.0 > availToggles) {
            CGFloat each = floor((availToggles - 4.0) * 0.5);
            cW = MAX(40.0, each);
            rW = MAX(40.0, availToggles - 4.0 - cW);
        }
        CGFloat x = pad;
        [earlierButton setFrame:LMLogicalRect(bounds, NSMakeRect(x, row2Y, eW, pillH), rtl)]; x += eW + 4.0;
        [laterButton setFrame:LMLogicalRect(bounds, NSMakeRect(x, row2Y, lW, pillH), rtl)]; x += lW + 6.0;
        [changedHereButton setFrame:LMLogicalRect(bounds, NSMakeRect(x, row2Y, cW, pillH), rtl)]; x += cW + 4.0;
        [showRemovedButton setFrame:LMLogicalRect(bounds, NSMakeRect(x, row2Y, rW, pillH), rtl)];
    }

    CGFloat px = 0.0;
    for (FilesHistoryPillButton *pb in pillButtons) {
        CGFloat pw = [pb stablePillWidth];
        [pb setFrame:NSMakeRect(px, 0.0, pw, pillH)];
        px += pw + 5.0;
    }
    if (px > 0) px -= 5.0;
    pillsViewport->contentWidth = MAX(px, NSWidth([pillsViewport bounds]));
    [pillsViewport->track setFrameSize:NSMakeSize(pillsViewport->contentWidth, pillH)];
    [pillsViewport scrollOffsetTo:pillsViewport->scrollOffset];
    [self setNeedsDisplay:YES];
}

- (void)revealSelectedPill
{
    for (FilesHistoryPillButton *pb in pillButtons) {
        if ([pb accessibilitySelected]) {
            [pillsViewport revealRect:[pb frame]];
            break;
        }
    }
}

- (NSArray *)visibleInteractiveControls
{
    NSMutableArray *list = [NSMutableArray array];
    if (![earlierButton isHidden] && [earlierButton isEnabled]) [list addObject:earlierButton];
    if (![laterButton isHidden] && [laterButton isEnabled]) [list addObject:laterButton];
    for (FilesHistoryPillButton *pb in pillButtons) {
        if (![pb isHidden] && [pb isEnabled]) [list addObject:pb];
    }
    if (![changedHereButton isHidden] && [changedHereButton isEnabled]) [list addObject:changedHereButton];
    if (![showRemovedButton isHidden] && [showRemovedButton isEnabled]) [list addObject:showRemovedButton];
    return list;
}

- (void)checkOverlapAndClipLogForWidth:(CGFloat)w
{
    if (!getenv("LUMEN_FILES_TEST")) return;
    NSRect b = [self bounds];
    NSArray *topControls = [NSArray arrayWithObjects:earlierButton, laterButton, pillsViewport, changedHereButton, showRemovedButton, nil];
    BOOL overlap = NO, clipped = NO;
    for (NSUInteger i = 0; i < [topControls count]; i++) {
        NSRect ri = [[topControls objectAtIndex:i] frame];
        if (NSMinX(ri) < -0.5 || NSMaxX(ri) > NSWidth(b) + 0.5 || NSMinY(ri) < -0.5 || NSMaxY(ri) > NSHeight(b) + 0.5) {
            clipped = YES;
        }
        for (NSUInteger j = i + 1; j < [topControls count]; j++) {
            NSRect rj = [[topControls objectAtIndex:j] frame];
            NSRect inter = NSIntersectionRect(ri, rj);
            if (NSWidth(inter) > 0.5 && NSHeight(inter) > 0.5) overlap = YES;
        }
    }
    NSLog(@"FilesHistory: bounds width=%.0f height=%.0f overlap=%d clipped=%d",
          w, NSHeight(b), overlap ? 1 : 0, clipped ? 1 : 0);
}

- (void)drawRect:(NSRect)dirty
{
    (void)dirty;
    LMPalette p = LMPaletteCurrent();
    NSRect b = [self bounds];
    unsigned bgHex = LMMixHex(p.windowBg, p.accentSoft, p.dark ? 0.14 : 0.22);
    [LMRawColor(bgHex) setFill];
    NSRectFill(b);
    [LMRawColor(p.border) setFill];
    NSRectFill(NSMakeRect(0, NSHeight(b) - LMStrokeRule, NSWidth(b), LMStrokeRule));

    if ([emptyNotice length]) {
        NSRect vp = [pillsViewport frame];
        CGFloat x = NSMinX(vp) + ([pillButtons count] ? 64.0 : 8.0);
        CGFloat avail = MAX(0.0, NSMaxX(vp) - x - 4.0);
        if (avail > 60.0) {
            LMDrawLabel(emptyNotice, NSMakeRect(x, NSMinY(vp) + 5.0, avail, 18.0),
                        LMFont(LMTypeCaptionSize, NO), LMRawColor(p.mutedStrong));
        }
    }
}
@end

// --- FilesHistoryComparison (LMComparison subclass hiding Clear History…) ---

@interface FilesHistoryComparison : LMComparison
@end

@implementation FilesHistoryComparison
- (LMBarButton *)button:(NSString *)name
{
    LMBarButton *btn = [super button:name];
    if ([name isEqualToString:@"Restore This Version"]) [btn setPrimary:YES];
    if ([name isEqualToString:@"Clear History…"]) {
        [btn setHidden:YES];
        [btn setEnabled:NO];
    }
    return btn;
}
- (void)resizeSubviewsWithOldSize:(NSSize)oldSize
{
    [super resizeSubviewsWithOldSize:oldSize];
    if (clear && done) {
        [clear setHidden:YES];
        [clear setEnabled:NO];
        NSRect dr = [done frame];
        [clear setFrame:NSMakeRect(rtl ? NSMaxX(dr) : NSMinX(dr), NSMinY(dr), 0, NSHeight(dr))];
    }
}
@end

// --- FilesHistorySplitMenuProvider ---

@interface FilesHistorySplitMenuProvider : NSObject <LMSplitButtonMenuProvider> {
@public
    FilesDemo *owner;
}
@end

@implementation FilesHistorySplitMenuProvider
- (NSMenu *)menuForSplitButton:(LMSplitButton *)splitButton
{
    (void)splitButton;
    NSMenu *menu = [[[NSMenu alloc] initWithTitle:@"Restore"] autorelease];
    [menu setAutoenablesItems:NO];
    BOOL hasSel = [[owner restorableHistoryItems] count] > 0;

    NSMenuItem *toCur = [menu addItemWithTitle:@"Restore to Current Folder"
                                        action:@selector(restoreHistoryDefault:)
                                 keyEquivalent:@""];
    [toCur setTarget:owner];
    [toCur setEnabled:hasSel];

    NSMenuItem *copyItem = [menu addItemWithTitle:@"Restore a Copy"
                                           action:@selector(restoreHistoryCopy:)
                                    keyEquivalent:@""];
    [copyItem setTarget:owner];
    [copyItem setEnabled:hasSel];

    NSMenuItem *toFolder = [menu addItemWithTitle:@"Restore to Folder…"
                                           action:@selector(restoreHistoryToFolder:)
                                    keyEquivalent:@""];
    [toFolder setTarget:owner];
    [toFolder setEnabled:hasSel];
    return menu;
}
@end

#endif // FILES_HISTORY_CLASSES

#ifdef FILES_HISTORY_METHODS

// --- FilesDemo History Methods ---

static void lumenHistoryInstallSwizzles(void)
{
    static BOOL installed = NO;
    if (installed) return;
    installed = YES;
    Class cls = [FilesDemo class];
    struct { SEL orig; SEL mine; } swaps[] = {
        { @selector(layoutControls), @selector(filesHistory_layoutControls) },
        { @selector(phaseOfFolder:since:failure:waited:), @selector(filesHistory_phaseOfFolder:since:failure:waited:) },
        { @selector(lumenAccessibilityLabelAtIndex:), @selector(filesHistory_accessibilityLabelAtIndex:) },
    };
    for (size_t i = 0; i < sizeof swaps / sizeof *swaps; i++) {
        Method a = class_getInstanceMethod(cls, swaps[i].orig);
        Method b = class_getInstanceMethod(cls, swaps[i].mine);
        if (a && b) method_exchangeImplementations(a, b);
    }
}

- (void)setupHistoryUI
{
    lumenHistoryInstallSwizzles();
    historyChangedHereOnly = YES;
    historyShowRemoved = NO;
    historyActive = NO;
    historyBarProgress = 0.0;
    historyBarMotion = [[LMTransition alloc] initWithSpring:LMSpringSpatialDefault];
    [historyBarMotion setLayoutDelegate:self];

    LMPalette p = LMPaletteCurrent();
    historyButton = [self barButton:@selector(toggleHistoryMode:) icon:LMIconHistory outlined:YES];
    [historyButton setFont:LMFont(LMTypeCaptionSize, NO)];
    [historyButton configure:@"Browse File History (Ctrl+Y)" label:@"History" selected:NO palette:p];

    FilesHistorySplitMenuProvider *prov = [[FilesHistorySplitMenuProvider alloc] init];
    prov->owner = self;
    historySplitMenuProvider = prov;

    restoreHistoryButton = [[[LMSplitButton alloc] initWithFrame:NSZeroRect
                                                           title:@"Restore"
                                                          target:self
                                                          action:@selector(restoreHistoryDefault:)] autorelease];
    [restoreHistoryButton setPrimary:YES];
    [restoreHistoryButton setIcon:LMIconUndo];
    [restoreHistoryButton setFont:LMFont(LMTypeCaptionSize, YES)];
    [restoreHistoryButton setMenuProvider:prov];
    [restoreHistoryButton setOpensMenuOnDownArrow:YES];
    [restoreHistoryButton setHidden:YES];
    [self addSubview:restoreHistoryButton];

    historyBarClip = [[[LMRevealView alloc] initWithFrame:NSZeroRect] autorelease];
    [historyBarClip setHidden:YES];
    [self addSubview:historyBarClip];

    historyBarView = [[[FilesHistoryBarView alloc] initWithOwner:self] autorelease];
    [historyBarClip addSubview:historyBarView];

    inspectorCompareButton = [[[LMBarButton alloc] initWithFrame:NSZeroRect] autorelease];
    [inspectorCompareButton setIcon:LMIconHistory];
    [inspectorCompareButton setOutlined:YES];
    [inspectorCompareButton setFont:LMFont(12.5, NO)];
    [inspectorCompareButton setTarget:self];
    [inspectorCompareButton setAction:@selector(compareSelectedWithCurrent:)];
    [inspectorCompareButton setHidden:YES];
    [inspectorControlsClip addSubview:inspectorCompareButton];
}

- (void)teardownHistoryState
{
    [historyBarMotion stop];
    [historyBarMotion setLayoutDelegate:nil];
    [historyBarMotion release]; historyBarMotion = nil;
    [historyMilestoneId release]; historyMilestoneId = nil;
    [historyMilestones release]; historyMilestones = nil;
    [historySplitMenuProvider release]; historySplitMenuProvider = nil;
    [historyCompareTexts release]; historyCompareTexts = nil;
    [historyComparePaths release]; historyComparePaths = nil;
    [historyCompareDates release]; historyCompareDates = nil;
    [historyCompareLivePath release]; historyCompareLivePath = nil;
    [historyCompareCurrentText release]; historyCompareCurrentText = nil;
    [historyPendingRestorePlan release]; historyPendingRestorePlan = nil;
    [historyPendingDestDir release]; historyPendingDestDir = nil;
    [historyDestPaths release]; historyDestPaths = nil;
    [historyPendingRestoreItems release]; historyPendingRestoreItems = nil;
    [historySaveCopyText release]; historySaveCopyText = nil;
    [historySaveCopyDate release]; historySaveCopyDate = nil;
    [historySaveCopyName release]; historySaveCopyName = nil;
    [historyHiddenSubviews release]; historyHiddenSubviews = nil;
    [historyComparison removeFromSuperview];
    [historyComparison release]; historyComparison = nil;
    [historyNodesCache release]; historyNodesCache = nil;
    [historyNodesCacheKey release]; historyNodesCacheKey = nil;
}

- (BOOL)isBrowsingHistory { return historyActive; }
- (BOOL)isHistoryComparisonOpen { return historyComparison != nil; }

- (FilesHistoryMilestone *)selectedHistoryMilestone
{
    if (![historyMilestoneId length]) return nil;
    for (FilesHistoryMilestone *m in historyMilestones) {
        if ([m->milestoneId isEqualToString:historyMilestoneId]) return m;
    }
    return nil;
}

- (NSString *)historyFooterLabel
{
    FilesHistoryMilestone *m = [self selectedHistoryMilestone];
    if (m) return [m footerSourceLabel];
    if (!historyCovered) return @"Read-only · File History covers Home";
    return @"Read-only · Now · On this computer";
}

- (CGFloat)historyBarTargetHeight
{
    CGFloat barW = NSWidth([self actionBarBand]);
    if (barW <= 0.0) barW = NSWidth([self bounds]);
    return (barW < 680.0) ? (LMSizeHistoryBar * 2.0) : (CGFloat)LMSizeHistoryBar;
}

- (CGFloat)historyBarVisibleHeight
{
    if (historyBarProgress <= 0.001) return 0.0;
    return round(MIN(1.0, MAX(0.0, historyBarProgress)) * [self historyBarTargetHeight]);
}

- (void)historyTransitionProgress:(CGFloat)progress
{
    historyBarProgress = MIN(1.0, MAX(0.0, progress));
    if (![historyBarMotion isRunning] && getenv("LUMEN_FILES_TEST") && historyToggleBegan > 0.0) {
        double elapsedMs = (LMMotionNow() - historyToggleBegan) * 1000.0;
        if (LMReducedMotion()) elapsedMs = 0.0;
        historyToggleBegan = 0.0;
        NSLog(@"FilesHistory: mode=%@ step=%@ changedHere=%d showRemoved=%d settled_ms=%.0f items=%lu",
              historyActive ? @"on" : @"off",
              historyMilestoneId ?: @"Now",
              historyChangedHereOnly ? 1 : 0,
              historyShowRemoved ? 1 : 0,
              elapsedMs,
              (unsigned long)[items count]);
    }
    [self layoutControls];
    [self setNeedsDisplay:YES];
}

- (void)syncHistoryBarControls
{
    if (!historyBarView) return;
    LMPalette p = LMPaletteCurrent();
    [historyBarView rebuildPills:historyMilestones
                      selectedId:historyMilestoneId
                     changedOnly:historyChangedHereOnly
                         covered:historyCovered
                         palette:p];
    BOOL canEarlier = ([self historyTargetIndexForStep:1] != NSNotFound);
    BOOL canLater = (historyMilestoneId != nil);
    [historyBarView->earlierButton setEnabled:historyCovered && canEarlier];
    [historyBarView->laterButton setEnabled:historyCovered && canLater];
    [historyBarView->changedHereButton configure:@"Show and step only milestones that changed this folder"
                                           label:@"Changed Here"
                                        selected:historyChangedHereOnly
                                         palette:p];
    [historyBarView->showRemovedButton configure:@"Show items deleted from this folder"
                                           label:@"Show Removed"
                                        selected:historyShowRemoved
                                         palette:p];
    [historyBarView layoutForWidth:NSWidth([self bounds]) height:[self historyBarTargetHeight] palette:p];
    [historyBarView revealSelectedPill];
}

- (NSInteger)currentHistoryMilestoneIndex
{
    if (![historyMilestoneId length]) return -1;
    for (NSUInteger i = 0; i < [historyMilestones count]; i++) {
        FilesHistoryMilestone *m = [historyMilestones objectAtIndex:i];
        if ([m->milestoneId isEqualToString:historyMilestoneId]) return (NSInteger)i;
    }
    return -1;
}

// dir: +1 = earlier (older, larger index), -1 = later (newer, smaller index or -1 = Now).
// Returns NSNotFound when no step is available in that direction. Returns -1 for Now.
- (NSInteger)historyTargetIndexForStep:(NSInteger)dir
{
    NSInteger count = (NSInteger)[historyMilestones count];
    if (count <= 0) return NSNotFound;
    NSInteger cur = [self currentHistoryMilestoneIndex];
    if (dir > 0) {
        for (NSInteger i = cur + 1; i < count; i++) {
            FilesHistoryMilestone *m = [historyMilestones objectAtIndex:(NSUInteger)i];
            if (!historyChangedHereOnly || m->changedHere) return i;
        }
        return NSNotFound;
    }
    if (cur < 0) return NSNotFound;
    for (NSInteger i = cur - 1; i >= 0; i--) {
        FilesHistoryMilestone *m = [historyMilestones objectAtIndex:(NSUInteger)i];
        if (!historyChangedHereOnly || m->changedHere) return i;
    }
    return -1;
}

- (void)requestHistoryDiscovery
{
    NSString *liveDir = LMFSReal([self currentPath]);
    if (![liveDir length] || [self inRecents] || [self isBrowsingArchive]) {
        historyCovered = NO;
        [historyMilestones release]; historyMilestones = nil;
        [self syncHistoryBarControls];
        return;
    }
    historyLoading = YES;
    [[LMDisk shared] carryOut:lumenHistoryDiscoverWork path:liveDir context:nil
                       target:self then:@selector(historyDiscovered:)];
}

- (void)historyDiscovered:(LMDiskAsk *)ask
{
    if (!historyActive) { historyLoading = NO; return; }
    NSString *curDir = LMFSReal([self currentPath]);
    if (![[ask path] isEqualToString:curDir]) return;
    historyLoading = NO;
    NSDictionary *res = [ask answer];
    if (![res isKindOfClass:[NSDictionary class]]) return;
    historyCovered = [[res objectForKey:@"covered"] boolValue];
    [historyMilestones release];
    historyMilestones = [[res objectForKey:@"milestones"] retain];
    if (historyMilestoneId && ![self selectedHistoryMilestone]) {
        [historyMilestoneId release];
        historyMilestoneId = nil;
    }
    [self syncHistoryBarControls];
    [self requestHistoryListingPreservingSelection:YES];
    if (getenv("LUMEN_FILES_TEST")) {
        NSUInteger changed = 0;
        for (FilesHistoryMilestone *m in historyMilestones) if (m->changedHere) changed++;
        NSLog(@"FilesHistory: discovered=%lu changed=%lu covered=%d step=%@",
              (unsigned long)[historyMilestones count], (unsigned long)changed,
              historyCovered ? 1 : 0, historyMilestoneId ?: @"Now");
    }
    [self setNeedsDisplay:YES];
}

- (NSString *)historyCacheKeyForDir:(NSString *)dir
{
    return [NSString stringWithFormat:@"%@|%@|%d|%d|%lu",
        dir ?: @"", historyMilestoneId ?: @"Now",
        historyShowRemoved ? 1 : 0, showHidden ? 1 : 0,
        (unsigned long)[historyMilestones count]];
}

- (void)requestHistoryListingPreservingSelection:(BOOL)keepSelection
{
    if (!historyActive || !historyCovered) {
        [historyNodesCache release]; historyNodesCache = nil;
        [historyNodesCacheKey release]; historyNodesCacheKey = nil;
        [self refresh];
        return;
    }
    NSString *liveDir = LMFSReal([self currentPath]);
    if (keepSelection && selection) {
        NSString *selLive = [selection historyLivePath] ?: [selection path];
        [historyDesiredSelectionLive release];
        historyDesiredSelectionLive = [selLive copy];
    }
    NSDictionary *ctx = [NSDictionary dictionaryWithObjectsAndKeys:
        historyMilestones ?: [NSArray array], @"milestones",
        historyMilestoneId ?: (id)[NSNull null], @"milestoneId",
        [NSNumber numberWithBool:historyShowRemoved], @"showRemoved",
        [NSNumber numberWithBool:showHidden], @"showHidden",
        nil];
    [[LMDisk shared] carryOut:lumenHistoryListWork path:liveDir context:ctx
                       target:self then:@selector(historyListingArrived:)];
}

- (void)historyListingArrived:(LMDiskAsk *)ask
{
    if (!historyActive) return;
    NSString *curDir = LMFSReal([self currentPath]);
    if (![[ask path] isEqualToString:curDir]) return;
    NSArray *nodes = [ask answer];
    if (![nodes isKindOfClass:[NSArray class]]) return;
    [historyNodesCache release];
    historyNodesCache = [nodes copy];
    [historyNodesCacheKey release];
    historyNodesCacheKey = [[self historyCacheKeyForDir:curDir] copy];

    FilesTab *tab = [self activeTab];
    CGFloat keptScroll = tab ? tab->scrollOffset : 0.0;
    [self refresh];
    if (tab && tab->viewMode != ViewColumns) {
        tab->scrollOffset = MIN(keptScroll, [self scrollLimit]);
    }
    if ([historyDesiredSelectionLive length]) {
        for (NSUInteger i = 0; i < [items count]; i++) {
            FSNode *n = [items objectAtIndex:i];
            NSString *lp = [n historyLivePath] ?: [n path];
            if ([lp isEqualToString:historyDesiredSelectionLive]) {
                [collection setIndexes:[NSIndexSet indexSetWithIndex:i]];
                [collection focusIndex:i];
                [self syncSelection];
                break;
            }
        }
        [historyDesiredSelectionLive release];
        historyDesiredSelectionLive = nil;
    }
    if (getenv("LUMEN_FILES_TEST")) {
        NSLog(@"FilesHistory: listed step=%@ showRemoved=%d count=%lu",
              historyMilestoneId ?: @"Now", historyShowRemoved ? 1 : 0, (unsigned long)[items count]);
    }
    [self layoutControls];
    [self setNeedsDisplay:YES];
}

- (NSArray *)historySubnodesOfPath:(NSString *)dirPath
{
    if (!historyActive || !historyCovered) return [LMFSNode nodesInFolder:dirPath];
    NSString *cur = LMFSReal([self currentPath]);
    if (![LMFSReal(dirPath) isEqualToString:cur]) return [LMFSNode nodesInFolder:dirPath];
    NSString *key = [self historyCacheKeyForDir:cur];
    if (historyNodesCache && [historyNodesCacheKey isEqualToString:key]) return historyNodesCache;
    return [NSArray array];
}

- (void)enterHistoryModeForPath:(NSString *)optionalPath
{
    if ([optionalPath length]) {
        NSString *real = LMFSReal(optionalPath);
        BOOL isDir = NO;
        if (isInsideRoot(real) && LMFSExists(real, &isDir) && isDir) {
            if (![LMFSReal([self currentPath]) isEqualToString:real]) {
                [self navigate:real record:YES];
            }
        }
    }
    if ([self inRecents] || [self isBrowsingArchive]) {
        [self showStatus:@"Open a local folder to browse earlier versions."];
        return;
    }
    if (pathEditing) [self endPathEditAndFocusSelf:NO];
    if (renamingPath) [self endRenameAndFocusSelf:NO];

    if (!historyActive) {
        historyActive = YES;
        historyChangedHereOnly = YES;
        [historyMilestoneId release];
        historyMilestoneId = nil;
        historyToggleBegan = LMMotionNow();
        [self syncHistoryBarControls];
        [historyBarClip setHidden:NO];
        [historyBarMotion setExpanded:YES animated:!LMReducedMotion()];
        if (LMReducedMotion()) [self historyTransitionProgress:1.0];
        [self requestHistoryDiscovery];
    } else {
        [self requestHistoryDiscovery];
    }
    if (getenv("LUMEN_FILES_TEST")) {
        NSLog(@"FilesHistory: entered %@", displayPathName([self currentPath]));
    }
    [self layoutControls];
    [self setNeedsDisplay:YES];
}

- (void)exitHistoryMode
{
    if (historyComparison) [self dismissHistoryComparison];
    if (!historyActive) return;
    historyActive = NO;
    [historyMilestoneId release]; historyMilestoneId = nil;
    [historyNodesCache release]; historyNodesCache = nil;
    [historyNodesCacheKey release]; historyNodesCacheKey = nil;
    [historyDesiredSelectionLive release]; historyDesiredSelectionLive = nil;
    historyToggleBegan = LMMotionNow();
    [historyBarMotion setExpanded:NO animated:!LMReducedMotion()];
    if (LMReducedMotion()) {
        [self historyTransitionProgress:0.0];
        [historyBarClip setHidden:YES];
    }
    [self refresh];
    if (getenv("LUMEN_FILES_TEST")) {
        NSLog(@"FilesHistory: exited %@", displayPathName([self currentPath]));
    }
    [self layoutControls];
    [self setNeedsDisplay:YES];
}

- (void)toggleHistoryMode:(id)sender
{
    if (sender != historyButton) [historyButton acknowledgePress];
    if (historyActive) [self exitHistoryMode];
    else [self enterHistoryModeForPath:nil];
}

- (void)browseEarlierVersionsContext:(id)sender
{
    (void)sender;
    NSString *target = contextTargetPath;
    if (target) {
        BOOL isDir = NO;
        if (LMFSExists(target, &isDir) && isDir) {
            [self enterHistoryModeForPath:target];
            return;
        }
    }
    [self enterHistoryModeForPath:nil];
}

- (void)selectHistoryMilestoneAtIndex:(NSInteger)idx
{
    NSString *nextId = nil;
    if (idx >= 0 && (NSUInteger)idx < [historyMilestones count]) {
        FilesHistoryMilestone *m = [historyMilestones objectAtIndex:(NSUInteger)idx];
        nextId = m->milestoneId;
    }
    if ((nextId == nil && historyMilestoneId == nil) ||
        (nextId != nil && [nextId isEqualToString:historyMilestoneId])) {
        return;
    }
    [historyMilestoneId release];
    historyMilestoneId = [nextId copy];
    [self syncHistoryBarControls];
    [self requestHistoryListingPreservingSelection:YES];
    if (getenv("LUMEN_FILES_TEST")) {
        NSLog(@"FilesHistory: step=%@ changedHere=%d showRemoved=%d",
              historyMilestoneId ?: @"Now", historyChangedHereOnly ? 1 : 0, historyShowRemoved ? 1 : 0);
    }
    [self layoutControls];
    [self setNeedsDisplay:YES];
}

- (void)selectHistoryPill:(FilesHistoryPillButton *)sender
{
    if (!historyActive) return;
    if (!sender->milestoneId) {
        [self selectHistoryMilestoneAtIndex:-1];
        return;
    }
    for (NSUInteger i = 0; i < [historyMilestones count]; i++) {
        FilesHistoryMilestone *m = [historyMilestones objectAtIndex:i];
        if ([m->milestoneId isEqualToString:sender->milestoneId]) {
            [self selectHistoryMilestoneAtIndex:(NSInteger)i];
            return;
        }
    }
}

- (void)historyStepEarlier:(id)sender
{
    if (sender != historyBarView->earlierButton) [historyBarView->earlierButton acknowledgePress];
    NSInteger next = [self historyTargetIndexForStep:1];
    if (next == NSNotFound) return;
    [self selectHistoryMilestoneAtIndex:next];
}

- (void)historyStepLater:(id)sender
{
    if (sender != historyBarView->laterButton) [historyBarView->laterButton acknowledgePress];
    NSInteger next = [self historyTargetIndexForStep:-1];
    if (next == NSNotFound) return;
    [self selectHistoryMilestoneAtIndex:next];
}

- (void)toggleHistoryChangedHere:(id)sender
{
    if (sender != historyBarView->changedHereButton) [historyBarView->changedHereButton acknowledgePress];
    historyChangedHereOnly = !historyChangedHereOnly;
    [self syncHistoryBarControls];
    if (getenv("LUMEN_FILES_TEST")) {
        NSLog(@"FilesHistory: changedHere=%d", historyChangedHereOnly ? 1 : 0);
    }
    [self setNeedsDisplay:YES];
}

- (void)toggleHistoryShowRemoved:(id)sender
{
    if (sender != historyBarView->showRemovedButton) [historyBarView->showRemovedButton acknowledgePress];
    historyShowRemoved = !historyShowRemoved;
    [self syncHistoryBarControls];
    [self requestHistoryListingPreservingSelection:YES];
    if (getenv("LUMEN_FILES_TEST")) {
        NSLog(@"FilesHistory: showRemoved=%d", historyShowRemoved ? 1 : 0);
    }
    [self setNeedsDisplay:YES];
}

- (void)historyFolderDidChange
{
    if (!historyActive) return;
    [historyMilestoneId release]; historyMilestoneId = nil;
    [historyNodesCache release]; historyNodesCache = nil;
    [historyNodesCacheKey release]; historyNodesCacheKey = nil;
    [self requestHistoryDiscovery];
}

// --- Compare with Current… (LMComparison) ---

- (BOOL)canCompareSelectedWithCurrent
{
    if (!historyActive || !historyCovered) return NO;
    NSArray *sel = [self selectedNodes];
    if ([sel count] != 1) return NO;
    FSNode *node = [sel objectAtIndex:0];
    if ([node isDirectory] || [node isLink]) return NO;
    if ([node isRemovedHistoryEntry] && !LMFSExists([node historyLivePath] ?: @"", NULL)) return NO;
    NSString *live = [node historyLivePath];
    if (![live length]) return NO;
    BOOL liveDir = NO;
    if (!LMFSExists(live, &liveDir) || liveDir) return NO;
    if (!isTextExtension(extension(node)) && [node fileSize] > 1024 * 1024) return NO;
    return [node fileSize] <= 2 * 1024 * 1024;
}

- (void)compareSelectedWithCurrent:(id)sender
{
    (void)sender;
    if (![self canCompareSelectedWithCurrent]) return;
    FSNode *node = [[self selectedNodes] objectAtIndex:0];
    NSString *livePath = [node historyLivePath];
    NSDictionary *ctx = [NSDictionary dictionaryWithObjectsAndKeys:
        historyMilestones ?: [NSArray array], @"milestones",
        nil];
    [[LMDisk shared] carryOut:lumenHistoryCompareWork path:livePath context:ctx
                       target:self then:@selector(historyCompareLoaded:)];
}

- (void)historyCompareLoaded:(LMDiskAsk *)ask
{
    NSDictionary *data = [ask answer];
    NSArray *entries = [data objectForKey:@"entries"];
    NSString *currentText = [data objectForKey:@"current"];
    if (![data isKindOfClass:[NSDictionary class]] || ![entries count] || !currentText) {
        [self showStatus:@"Could not compare this file with the current version."];
        return;
    }
    [historyCompareLivePath release]; historyCompareLivePath = [[ask path] copy];
    [historyCompareCurrentText release]; historyCompareCurrentText = [currentText copy];
    [historyCompareTexts release]; historyCompareTexts = [[data objectForKey:@"texts"] retain];
    [historyComparePaths release]; historyComparePaths = [[data objectForKey:@"paths"] retain];
    [historyCompareDates release]; historyCompareDates = [[data objectForKey:@"dates"] retain];

    if (!historyComparison) {
        CGFloat top = [self headerHeight];
        NSRect frame = NSMakeRect(0, top, NSWidth([self bounds]), MAX(0, NSHeight([self bounds]) - top));
        FilesHistoryComparison *cmp = [[FilesHistoryComparison alloc] initWithFrame:frame];
        [cmp setAutoresizingMask:NSViewWidthSizable | NSViewHeightSizable];
        [historyHiddenSubviews release];
        historyHiddenSubviews = [NSMutableArray new];
        for (NSView *sub in [self subviews]) {
            if (![sub isHidden]) {
                [historyHiddenSubviews addObject:sub];
                [sub setHidden:YES];
            }
        }
        historyComparison = cmp;
        [self addSubview:historyComparison];
    }

    // Reorder entries so the active milestone is first if it differs, or let configureTitle select newest-first.
    NSArray *ordered = entries;
    if ([historyMilestoneId length]) {
        NSMutableArray *reordered = [NSMutableArray array];
        id chosen = nil;
        for (NSDictionary *e in entries) {
            if ([[e objectForKey:@"id"] isEqualToString:historyMilestoneId]) chosen = e;
            else [reordered addObject:e];
        }
        if (chosen) {
            [reordered insertObject:chosen atIndex:0];
            ordered = reordered;
        }
    }
    [historyComparison configureTitle:[historyCompareLivePath lastPathComponent]
                              current:historyCompareCurrentText
                             versions:ordered
                               target:self];
    [historyComparison focusSelection];
    if (getenv("LUMEN_FILES_TEST")) {
        NSLog(@"FilesHistory: compare opened %@ versions=%lu",
              [historyCompareLivePath lastPathComponent], (unsigned long)[ordered count]);
    }
}

- (void)dismissHistoryComparison
{
    if (!historyComparison) return;
    [historyComparison removeFromSuperview];
    [historyComparison autorelease];
    historyComparison = nil;
    for (NSView *sub in historyHiddenSubviews) {
        [sub setHidden:NO];
    }
    [historyHiddenSubviews release];
    historyHiddenSubviews = nil;
    [[self window] makeFirstResponder:self];
    [self layoutControls];
    [self setNeedsDisplay:YES];
    if (getenv("LUMEN_FILES_TEST")) {
        NSLog(@"FilesHistory: compare closed");
    }
}

- (NSString *)comparisonText:(NSString *)identifier
{
    return identifier ? [historyCompareTexts objectForKey:identifier] : nil;
}

- (void)comparisonCommand:(NSString *)command version:(NSString *)identifier
{
    if (!historyComparison) return;
    if ([command isEqualToString:@"Done"]) {
        [self dismissHistoryComparison];
        return;
    }
    NSString *snapPath = identifier ? [historyComparePaths objectForKey:identifier] : nil;
    NSDate *mDate = identifier ? [historyCompareDates objectForKey:identifier] : [NSDate date];
    NSString *livePath = [[historyCompareLivePath copy] autorelease];
    if (![snapPath length] || ![livePath length]) return;

    if ([command isEqualToString:@"Save a Copy…"]) {
        NSString *destDir = [livePath stringByDeletingLastPathComponent];
        NSString *datedPath = lumenHistoryDatedName([livePath lastPathComponent], mDate, destDir);
        NSDictionary *item = [NSDictionary dictionaryWithObjectsAndKeys:
            snapPath, @"source",
            datedPath, @"target",
            datedPath, @"datedTarget",
            [livePath lastPathComponent], @"name",
            [NSNumber numberWithBool:NO], @"exists",
            nil];
        [historyComparison setStatus:[NSString stringWithFormat:@"Saved copy “%@”", [datedPath lastPathComponent]]];
        NSDictionary *ctx = [NSDictionary dictionaryWithObjectsAndKeys:
            [NSArray arrayWithObject:item], @"plan",
            @"keepboth", @"mode",
            nil];
        [[LMDisk shared] carryOut:lumenHistoryExecuteRestoreWork path:destDir context:ctx
                           target:self then:@selector(historyRestoreCopySaved:)];
        return;
    }
    if ([command isEqualToString:@"Restore This Version"]) {
        [self dismissHistoryComparison];
        NSDictionary *req = [NSDictionary dictionaryWithObjectsAndKeys:
            snapPath, @"source",
            mDate ?: [NSDate date], @"date",
            identifier, @"milestoneId",
            nil];
        [self beginHistoryRestoreItems:[NSArray arrayWithObject:req]
                           toDirectory:[livePath stringByDeletingLastPathComponent]
                              copyOnly:NO];
    }
}

- (void)historyRestoreCopySaved:(LMDiskAsk *)ask
{
    NSDictionary *res = [ask answer];
    NSString *err = [res objectForKey:@"error"];
    if ([err length]) {
        if (historyComparison) [historyComparison setStatus:err];
        else [self showStatus:err duration:4.0];
        return;
    }
    NSArray *created = [res objectForKey:@"created"];
    NSString *name = [[created firstObject] lastPathComponent];
    if (historyComparison && [name length]) {
        [historyComparison setStatus:[NSString stringWithFormat:@"Saved “%@”", name]];
    }
    [[LMDisk shared] outdate:[ask path]];
    [[NSNotificationCenter defaultCenter] postNotificationName:@"FilesMutationFinished" object:self];
}

// --- Restore Split Button, Collision LMReview & Folder Sheet ---

- (NSArray *)restorableHistoryItems
{
    if (!historyActive) return [NSArray array];
    NSArray *sel = [self selectedNodes];
    if (![sel count]) return [NSArray array];
    NSMutableArray *itemsToRestore = [NSMutableArray array];
    FilesHistoryMilestone *activeM = [self selectedHistoryMilestone];
    for (FSNode *n in sel) {
        if (![n isHistoryEntry]) continue;
        // Skip live-only Now entries that aren't removed or from an earlier snapshot.
        if (![n historyMilestoneId] && ![n isRemovedHistoryEntry]) continue;
        NSDate *mDate = activeM ? activeM->date : ([n modificationDate] ?: [NSDate date]);
        if ([n historyMilestoneId]) {
            for (FilesHistoryMilestone *m in historyMilestones) {
                if ([m->milestoneId isEqualToString:[n historyMilestoneId]]) {
                    mDate = m->date;
                    break;
                }
            }
        }
        [itemsToRestore addObject:[NSDictionary dictionaryWithObjectsAndKeys:
            [n path], @"source",
            mDate ?: [NSDate date], @"date",
            [n historyMilestoneId] ?: @"", @"milestoneId",
            nil]];
    }
    return itemsToRestore;
}

- (void)restoreHistoryDefault:(id)sender
{
    if (sender != restoreHistoryButton && sender != [restoreHistoryButton primaryButton]) {
        [restoreHistoryButton acknowledgePress];
    }
    NSArray *list = [self restorableHistoryItems];
    if (![list count]) {
        [self showStatus:@"Select an earlier version or removed item to restore." duration:3.2];
        return;
    }
    [self beginHistoryRestoreItems:list toDirectory:LMFSReal([self currentPath]) copyOnly:NO];
}

- (void)restoreHistoryCopy:(id)sender
{
    (void)sender;
    NSArray *list = [self restorableHistoryItems];
    if (![list count]) return;
    [self beginHistoryRestoreItems:list toDirectory:LMFSReal([self currentPath]) copyOnly:YES];
}

- (void)restoreHistoryToFolder:(id)sender
{
    (void)sender;
    NSArray *list = [self restorableHistoryItems];
    if (![list count] || LMWindowHasActiveSheet([self window])) return;
    NSArray *destPaths = nil;
    NSArray *destLabels = [self writableDestinationLabelsWithPreferred:LMFSReal([self currentPath])
                                                         preferredNote:@"Current folder"
                                                              outPaths:&destPaths];
    if (![destPaths count]) {
        [self showStatus:@"No writable folder is available." duration:3.2];
        return;
    }
    [historyPendingRestoreItems release];
    historyPendingRestoreItems = [list copy];
    [historyDestPaths release];
    historyDestPaths = [destPaths copy];

    NSString *title = ([list count] == 1)
        ? [NSString stringWithFormat:@"Restore “%@” to folder", [[[list firstObject] objectForKey:@"source"] lastPathComponent]]
        : [NSString stringWithFormat:@"Restore %lu items to folder", (unsigned long)[list count]];
    LMFormSheet *sheet = [LMFormSheet presentFormIn:[self window]
                                             header:[self reviewHeaderHeight]
                                              title:title
                                        explanation:@"The saved copy in File History stays unchanged."
                                            confirm:@"Restore"
                                             target:self
                                             action:@selector(historyRestoreFolderSheetFinished:)];
    if (!sheet) return;
    historyRestoreSheet = sheet;
    LMChoice *choice = [[[LMChoice alloc] initWithFrame:NSMakeRect(0, 0, 260, LMSizeControl)] autorelease];
    [choice addItemsWithTitles:destLabels];
    [choice selectItemAtIndex:0];
    [choice setTarget:self];
    [choice setAction:@selector(historyDestChoiceChanged:)];
    historyDestChoice = choice;
    [sheet addControl:@"preset" label:@"Destination" control:choice help:nil];
    [sheet addField:@"folder" label:@"Folder path" required:YES value:[destPaths objectAtIndex:0]
               help:nil remedy:@"Choose a writable folder."];
}

- (void)historyDestChoiceChanged:(LMChoice *)sender
{
    if (!historyRestoreSheet) return;
    NSInteger idx = [sender indexOfSelectedItem];
    if (idx >= 0 && (NSUInteger)idx < [historyDestPaths count]) {
        [historyRestoreSheet setString:[historyDestPaths objectAtIndex:(NSUInteger)idx] forKey:@"folder"];
    }
}

- (void)historyRestoreFolderSheetFinished:(LMFormSheet *)sheet
{
    BOOL confirmed = [sheet confirmed];
    NSString *rawFolder = [sheet stringForKey:@"folder"];
    NSArray *list = [[historyPendingRestoreItems retain] autorelease];
    historyRestoreSheet = nil;
    historyDestChoice = nil;
    [historyPendingRestoreItems release]; historyPendingRestoreItems = nil;
    if (!confirmed || ![list count]) return;
    NSString *dest = normalizeUserPathInput(rawFolder, LMFSReal([self currentPath]));
    if (![self isWritableExtractionDirectory:dest]) {
        [self showStatus:@"Choose a writable folder." duration:3.2];
        return;
    }
    [self beginHistoryRestoreItems:list toDirectory:dest copyOnly:NO];
}

- (void)beginHistoryRestoreItems:(NSArray *)itemsToRestore toDirectory:(NSString *)destDir copyOnly:(BOOL)copyOnly
{
    if (![itemsToRestore count] || ![destDir length]) return;
    NSDictionary *ctx = [NSDictionary dictionaryWithObjectsAndKeys:
        itemsToRestore, @"items",
        [NSNumber numberWithBool:copyOnly], @"copyOnly",
        nil];
    [[LMDisk shared] carryOut:lumenHistoryPreflightWork path:destDir context:ctx
                       target:self then:@selector(historyRestorePreflightDone:)];
}

- (void)historyRestorePreflightDone:(LMDiskAsk *)ask
{
    NSDictionary *res = [ask answer];
    if (![res isKindOfClass:[NSDictionary class]]) {
        [self showStatus:@"Could not prepare the restore." duration:3.2];
        return;
    }
    NSArray *plan = [res objectForKey:@"plan"];
    NSString *destDir = [res objectForKey:@"destDir"];
    NSUInteger conflicts = [[res objectForKey:@"conflicts"] unsignedIntegerValue];
    BOOL copyOnly = [[res objectForKey:@"copyOnly"] boolValue];

    if (copyOnly) {
        [self executeHistoryRestorePlan:plan destDir:destDir mode:@"keepboth"];
        return;
    }
    if (conflicts == 0) {
        [self executeHistoryRestorePlan:plan destDir:destDir mode:@"free"];
        return;
    }

    // Present LMReview collision sheet defaulting to Keep Both!
    [historyPendingRestorePlan release];
    historyPendingRestorePlan = [plan copy];
    [historyPendingDestDir release];
    historyPendingDestDir = [destDir copy];

    NSDictionary *firstConflict = nil;
    for (NSDictionary *row in plan) {
        if ([[row objectForKey:@"exists"] boolValue]) { firstConflict = row; break; }
    }
    NSString *folderName = [self favoriteName:destDir];
    NSString *title = nil;
    NSMutableString *explanation = [NSMutableString string];
    if (conflicts == 1 && firstConflict) {
        NSString *name = [firstConflict objectForKey:@"name"];
        NSString *datedName = [[firstConflict objectForKey:@"datedTarget"] lastPathComponent];
        title = [NSString stringWithFormat:@"“%@” already exists in “%@”", name, folderName];
        [explanation appendFormat:@"Earlier version\n%@\n\nCurrent version\n%@\n\n",
            [firstConflict objectForKey:@"incomingDesc"],
            [firstConflict objectForKey:@"existingDesc"]];
        [explanation appendFormat:@"Keep Both saves the earlier version as “%@” and keeps your current file. Replace overwrites the current file; you can undo it with Ctrl+Z.", datedName];
    } else {
        title = [NSString stringWithFormat:@"%lu of %lu items already exist in “%@”",
            (unsigned long)conflicts, (unsigned long)[plan count], folderName];
        [explanation appendString:@"Keep Both saves each earlier version beside the current one with its date in the name. Replace overwrites the current items; you can undo it with Ctrl+Z."];
    }

    LMReview *sheet = [LMReview presentIn:[self window]
                                   header:[self reviewHeaderHeight]
                                    title:title
                              explanation:explanation
                                  confirm:@"Replace"
                                   target:self
                                   action:@selector(historyRestoreCollisionAnswered:)];
    if (!sheet) return;
    [sheet offerSafeDefault:@"Keep Both"];
    if (getenv("LUMEN_FILES_TEST")) {
        NSLog(@"FilesHistory: collision title=%@ conflicts=%lu", title, (unsigned long)conflicts);
    }
    [[[self window] contentView] setNeedsDisplay:YES];
}

- (void)historyRestoreCollisionAnswered:(LMReview *)sheet
{
    NSArray *plan = [[historyPendingRestorePlan retain] autorelease];
    NSString *destDir = [[historyPendingDestDir retain] autorelease];
    [historyPendingRestorePlan release]; historyPendingRestorePlan = nil;
    [historyPendingDestDir release]; historyPendingDestDir = nil;
    if (!plan || !destDir) return;

    if ([sheet choseSave]) {
        [self executeHistoryRestorePlan:plan destDir:destDir mode:@"keepboth"];
    } else if ([sheet confirmed]) {
        [self executeHistoryRestorePlan:plan destDir:destDir mode:@"replace"];
    }
}

- (void)executeHistoryRestorePlan:(NSArray *)plan destDir:(NSString *)destDir mode:(NSString *)mode
{
    NSDictionary *ctx = [NSDictionary dictionaryWithObjectsAndKeys:
        plan, @"plan",
        mode ?: @"free", @"mode",
        nil];
    [[LMDisk shared] carryOut:lumenHistoryExecuteRestoreWork path:destDir context:ctx
                       target:self then:@selector(historyRestoreFinished:)];
}

- (void)historyRestoreFinished:(LMDiskAsk *)ask
{
    NSDictionary *res = [ask answer];
    NSString *err = [res objectForKey:@"error"];
    NSArray *created = [res objectForKey:@"created"];
    NSArray *undoBatch = [res objectForKey:@"undoBatch"];
    NSString *destDir = [res objectForKey:@"destDir"];
    NSString *mode = [res objectForKey:@"mode"];
    NSUInteger replaced = [[res objectForKey:@"replacedCount"] unsignedIntegerValue];

    if ([undoBatch count]) {
        [undoBatches addObject:[[undoBatch copy] autorelease]];
        [redoBatches removeAllObjects];
    }
    if ([err length]) {
        [self showStatus:err duration:4.0];
        return;
    }

    // Return to Now with restored items selected and a 4-second zero-shift toast.
    if (historyActive) [self exitHistoryMode];
    if ([destDir length] && ![LMFSReal([self currentPath]) isEqualToString:LMFSReal(destDir)]) {
        [self navigate:destDir record:YES];
    }
    [[LMDisk shared] outdate:destDir];
    [[NSNotificationCenter defaultCenter] postNotificationName:@"FilesMutationFinished" object:self];
    [self refresh];

    NSMutableIndexSet *selIdx = [NSMutableIndexSet indexSet];
    NSSet *want = [NSSet setWithArray:created];
    for (NSUInteger i = 0; i < [items count]; i++) {
        FSNode *n = [items objectAtIndex:i];
        if ([want containsObject:LMFSReal([n path])] || [want containsObject:[n path]]) {
            [selIdx addIndex:i];
        }
    }
    if ([selIdx count]) {
        [collection setIndexes:selIdx];
        [collection focusIndex:[selIdx firstIndex]];
        [self syncSelection];
        [self revealFocus];
    } else if ([created count]) {
        [self selectMade:created];
    }

    NSString *toast = nil;
    if ([created count] == 1) {
        NSString *name = [[created firstObject] lastPathComponent];
        toast = replaced > 0
            ? [NSString stringWithFormat:@"Replaced “%@”", name]
            : [NSString stringWithFormat:@"Restored “%@”", name];
    } else {
        toast = replaced > 0
            ? [NSString stringWithFormat:@"Replaced %lu items", (unsigned long)[created count]]
            : [NSString stringWithFormat:@"Restored %lu items", (unsigned long)[created count]];
    }
    [self showStatus:toast duration:4.0];
    if (getenv("LUMEN_FILES_TEST")) {
        NSLog(@"FilesHistory: restored mode=%@ count=%lu first=%@",
              mode, (unsigned long)[created count], [[created firstObject] lastPathComponent]);
    }
}

// --- Swizzled Layout, Wait Phase & Accessibility Hooks ---

- (LMWaitPhase)filesHistory_phaseOfFolder:(NSString *)folder since:(double)since failure:(int *)failure waited:(NSTimeInterval *)waited
{
    if (historyActive && historyCovered) {
        if (failure) *failure = 0;
        if (waited) *waited = 0;
        return LMWaitReady;
    }
    return [self filesHistory_phaseOfFolder:folder since:since failure:failure waited:waited];
}

- (NSString *)filesHistory_accessibilityLabelAtIndex:(NSUInteger)i
{
    NSString *base = [self filesHistory_accessibilityLabelAtIndex:i];
    if (!base || i >= [items count]) return base;
    FSNode *node = [items objectAtIndex:i];
    if (![node isHistoryEntry]) return base;
    NSMutableString *s = [NSMutableString stringWithString:base];
    NSString *rem = [node historyRemovedText];
    if ([rem length]) [s appendFormat:@", %@", rem];
    else if ([node historyMilestoneId]) [s appendString:@", earlier version"];
    return s;
}

static CGFloat lumenLogicalMinX(NSRect band, NSRect frame, BOOL rtl)
{
    return rtl ? (NSMaxX(band) - (NSMaxX(frame) - NSMinX(band))) : NSMinX(frame);
}

static CGFloat lumenLogicalMaxX(NSRect band, NSRect frame, BOOL rtl)
{
    return rtl ? (NSMaxX(band) - (NSMinX(frame) - NSMinX(band))) : NSMaxX(frame);
}

- (void)filesHistory_layoutControls
{
    [self filesHistory_layoutControls];
    if (!historyButton || ![tabs count]) return;
    if (historyComparison) {
        CGFloat top = [self headerHeight];
        [historyComparison setFrame:NSMakeRect(0, top, NSWidth([self bounds]), MAX(0, NSHeight([self bounds]) - top))];
        return;
    }

    LMPalette p = LMPaletteCurrent();
    BOOL rtl = LMViewIsRTL(self);
    CGFloat w = NSWidth([self bounds]);
    BOOL narrow = [self compactBar];
    NSRect band = [self actionBarBand];
    BOOL inTrash = isTrashDirectory([self currentPath]);
    BOOL inArchive = [self isBrowsingArchive];
    BOOL recents = [self inRecents];
    BOOL showHistoryToggle = !recents && !inTrash && !inArchive && !pathEditing;
    BOOL showRestoreBtn = historyActive && showHistoryToggle;

    [historyButton setHidden:!showHistoryToggle];
    [restoreHistoryButton setHidden:!showRestoreBtn];

    if (showHistoryToggle) {
        if (!narrow) {
            CGFloat y = NSMinY(band) + 8.0;
            // The view switcher was just laid out. History keeps its label exactly as long as the switcher keeps its own.
            BOOL labeledViews = ![viewSegments isHidden] && NSWidth([viewSegments frame]) > 112.0;
            CGFloat histW = labeledViews ? 84.0 : 32.0;
            [historyButton configure:@"Browse File History (Ctrl+Y)"
                               label:(labeledViews ? @"History" : @"")
                            selected:historyActive
                             palette:p];

            CGFloat leadEnd = NSMinX(band) + 12.0 + 112.0 + (LMSinglePage([self bounds], [self sidebarOptions], YES) ? 86.0 : (CGFloat)LMSizeTarget) + LMSpace1;
            NSView *anchorView = ![viewSegments isHidden] ? (NSView *)viewSegments
                               : (![scopeSegments isHidden] ? (NSView *)scopeSegments : (NSView *)newTabButton);
            CGFloat anchorX = lumenLogicalMinX(band, [anchorView frame], rtl) - 8.0;

            if (showRestoreBtn) {
                NSUInteger restCount = [[self restorableHistoryItems] count];
                NSString *restLabel = (restCount > 1) ? @"Restore Selected" : @"Restore";
                CGFloat restW = (restCount > 1) ? 164.0 : 128.0;
                // Keep viewSegments compact icon-only while History bar is open to give generous room.
                if (labeledViews) {
                    CGFloat segEnd = lumenLogicalMaxX(band, [viewSegments frame], rtl);
                    CGFloat segX = segEnd - 108.0;
                    [viewSegments setFrame:LMLogicalRect(band, NSMakeRect(segX, y, 108.0, LMSizeControl), rtl)];
                    [viewSegments setSymbolSize:16 aboveTitle:NO];
                    NSArray *segNames = [NSArray arrayWithObjects:@"Icons (Ctrl+2)", @"List (Ctrl+1)", @"Columns (Ctrl+3)", nil];
                    NSInteger targetSeg = segmentIndexForViewMode([self activeTab] ? [self activeTab]->viewMode : ViewList);
                    for (NSInteger s = 0; s < 3; s++) {
                        [(LMBarButton *)[viewSegments buttonAtIndex:s] configure:[segNames objectAtIndex:s] label:@"" selected:(s == targetSeg) palette:p];
                    }
                    anchorX = segX - 8.0;
                }
                [restoreHistoryButton setEnabled:(restCount > 0)];
                [restoreHistoryButton configure:restLabel label:restLabel menuLabel:@"Restore Options" palette:p];
                anchorX -= restW;
                [restoreHistoryButton setFrame:LMLogicalRect(band, NSMakeRect(anchorX, y, restW, LMSizeControl), rtl)];
                anchorX -= 6.0;
            }
            anchorX -= histW;
            [historyButton setFrame:LMLogicalRect(band, NSMakeRect(anchorX, y, histW, LMSizeControl), rtl)];

            // Clamp or hide locationButton / copyLocationButton so nothing ever overlaps historyButton.
            CGFloat maxLocEnd = anchorX - 8.0;
            if (![copyLocationButton isHidden] && lumenLogicalMaxX(band, [copyLocationButton frame], rtl) > maxLocEnd) {
                [copyLocationButton setHidden:YES];
            }
            if (![locationButton isHidden] && lumenLogicalMaxX(band, [locationButton frame], rtl) > maxLocEnd) {
                CGFloat locStart = lumenLogicalMinX(band, [locationButton frame], rtl);
                CGFloat locW = maxLocEnd - locStart;
                if (locW < 52.0 || leadEnd > maxLocEnd) [locationButton setHidden:YES];
                else [locationButton setFrame:LMLogicalRect(band, NSMakeRect(locStart, y, locW, LMSizeControl), rtl)];
            }
        } else {
            // Narrow / compact layout (down to 320 logical units wide).
            CGFloat y1 = NSMinY(band) + 8.0;
            BOOL ultra = (w < 440.0);
            CGFloat pad = ultra ? 6.0 : 8.0;
            CGFloat gap = ultra ? 3.0 : 4.0;
            CGFloat btnW = ultra ? 28.0 : 32.0;
            CGFloat locBtnW = ultra ? 28.0 : (LMSinglePage([self bounds], [self sidebarOptions], YES) ? 72.0 : 32.0);
            CGFloat modeW = ultra ? 28.0 : 80.0;

            CGFloat x = NSMinX(band) + pad;
            [locationsButton configure:(ultra ? @"Places (Ctrl+B)" : @"Places (Ctrl+B)")
                                 label:(ultra ? @"" : (LMSinglePage([self bounds], [self sidebarOptions], YES) ? @"Places" : @""))
                              selected:([self navigationWidth] > 0) palette:p];
            [locationsButton setFrame:LMLogicalRect(band, NSMakeRect(x, y1, locBtnW, LMSizeControl), rtl)];
            x += locBtnW + gap;
            [backButton setFrame:LMLogicalRect(band, NSMakeRect(x, y1, btnW, LMSizeControl), rtl)]; x += btnW + gap;
            [forwardButton setFrame:LMLogicalRect(band, NSMakeRect(x, y1, btnW, LMSizeControl), rtl)]; x += btnW + gap;
            [upButton setFrame:LMLogicalRect(band, NSMakeRect(x, y1, btnW, LMSizeControl), rtl)]; x += btnW + gap;

            [historyButton configure:@"Browse File History (Ctrl+Y)" label:@"" selected:historyActive palette:p];
            [historyButton setFrame:LMLogicalRect(band, NSMakeRect(x, y1, btnW, LMSizeControl), rtl)];
            x += btnW + gap;

            CGFloat modeX = NSMaxX(band) - pad - modeW;
            FilesViewMode mode = [self activeTab] ? [self activeTab]->viewMode : ViewList;
            NSString *modeTitle = (mode == ViewGrid) ? @"Icons" : (mode == ViewColumns ? @"Columns" : @"List");
            [modeButton configure:@"View and Search Options" label:(ultra ? @"" : modeTitle) selected:NO palette:p];
            [modeButton setFrame:LMLogicalRect(band, NSMakeRect(modeX, y1, modeW, LMSizeControl), rtl)];

            if (showRestoreBtn) {
                NSUInteger restCount = [[self restorableHistoryItems] count];
                CGFloat restAvail = MAX(68.0, modeX - gap - x);
                CGFloat restW = MIN(ultra ? 108.0 : 124.0, restAvail);
                [restoreHistoryButton setEnabled:(restCount > 0)];
                [restoreHistoryButton configure:@"Restore" label:@"Restore" menuLabel:@"Restore Options" palette:p];
                [restoreHistoryButton setFrame:LMLogicalRect(band, NSMakeRect(modeX - gap - restW, y1, restW, LMSizeControl), rtl)];
                [locationButton setHidden:YES];
            } else {
                CGFloat locAvail = modeX - gap - x;
                BOOL showLoc = locAvail >= 64.0;
                [locationButton setHidden:!showLoc];
                if (showLoc) {
                    NSString *folderTitle = placeTitle([self currentPath]) ?: @"Files";
                    [locationButton configure:[NSString stringWithFormat:@"%@ — Edit Location (Ctrl+L)", [self currentPath]]
                                        label:folderTitle selected:NO palette:p];
                    [locationButton setFrame:LMLogicalRect(band, NSMakeRect(x, y1, locAvail, LMSizeControl), rtl)];
                }
            }
        }
    }

    // Position the History scrubber bar clip directly beneath toolbarHeight, aligned to the action band.
    CGFloat barH = [self historyBarTargetHeight];
    CGFloat visH = [self historyBarVisibleHeight];
    CGFloat barY = [self toolbarHeight];
    CGFloat barX = NSMinX(band);
    CGFloat barW = NSWidth(band);
    if (visH > 0.5 && barW > 0.5) {
        [historyBarClip setHidden:NO];
        [historyBarClip setAcceptingInput:historyActive];
        [historyBarClip setFrame:NSMakeRect(barX, barY, barW, visH)];
        [historyBarView setFrame:NSMakeRect(0, 0, barW, barH)];
        [historyBarView layoutForWidth:barW height:barH palette:p];
        [historyBarClip setBoundsOrigin:NSMakePoint(0, barH - visH)];
        if (historyActive) [historyBarView checkOverlapAndClipLogForWidth:w];
    } else {
        [historyBarClip setAcceptingInput:NO];
        [historyBarClip setHidden:YES];
    }

    // Position Compare with Current… inside inspectorControlsClip when applicable.
    if (inspectorCompareButton) {
        if (historyActive) {
            [inspectorOpenWithButton setHidden:YES];
            [inspectorDeleteButton setHidden:YES];
            [inspectorArchiveButton setHidden:YES];
            [inspectorFavoriteButton setHidden:YES];
        }
        BOOL canCompare = [self canCompareSelectedWithCurrent] && ![inspectorControlsClip isHidden];
        [inspectorCompareButton setHidden:!canCompare];
        if (canCompare) {
            CGFloat bx = 16.0, bw = Preview - 32.0;
            CGFloat cy = ![inspectorQuickLookButton isHidden] ? (NSMaxY([inspectorQuickLookButton frame]) + 6.0) : 435.0;
            CGFloat maxBottom = NSHeight([inspectorControlsClip bounds]) - 44.0;
            if (cy > maxBottom) cy = maxBottom;
            [inspectorCompareButton setFrame:NSMakeRect(bx, cy, bw, 32.0)];
            [inspectorCompareButton configure:@"Compare with Current…" label:@"Compare with Current…" selected:NO palette:p];
            if (![inspectorFavoriteButton isHidden]) {
                [inspectorFavoriteButton setHidden:YES];
            }
        }
    }
    // Keep keyboard Tab order inclusive of visible History controls.
    if (historyActive || ![historyButton isHidden]) {
        NSMutableArray *candidates = [NSMutableArray array];
        if (locationsButton) [candidates addObject:locationsButton];
        if (backButton) [candidates addObject:backButton];
        if (forwardButton) [candidates addObject:forwardButton];
        if (upButton) [candidates addObject:upButton];
        if (locationButton) [candidates addObject:locationButton];
        if (copyLocationButton) [candidates addObject:copyLocationButton];
        if (![historyButton isHidden]) [candidates addObject:historyButton];
        if (![restoreHistoryButton isHidden]) {
            if ([restoreHistoryButton primaryButton]) [candidates addObject:[restoreHistoryButton primaryButton]];
            if ([restoreHistoryButton menuButton]) [candidates addObject:[restoreHistoryButton menuButton]];
        }
        if (scopeSegments && ![scopeSegments isHidden] && [scopeSegments selectedButton]) [candidates addObject:[scopeSegments selectedButton]];
        if (viewSegments && ![viewSegments isHidden] && [viewSegments selectedButton]) [candidates addObject:[viewSegments selectedButton]];
        if (modeButton) [candidates addObject:modeButton];
        if (newTabButton) [candidates addObject:newTabButton];
        if (activityButton) [candidates addObject:activityButton];
        if (inspectorButton) [candidates addObject:inspectorButton];
        if (searchField) [candidates addObject:searchField];
        if (clearSearchButton) [candidates addObject:clearSearchButton];

        NSMutableArray *order = [NSMutableArray array];
        for (NSView *v in candidates) {
            if (![v isHiddenOrHasHiddenAncestor] && (![v isKindOfClass:[NSControl class]] || [(NSControl *)v isEnabled])) {
                [order addObject:v];
            }
        }
        if (historyActive && historyBarView) {
            [order addObjectsFromArray:[historyBarView visibleInteractiveControls]];
        }
        [order addObject:self];
        for (NSView *v in [NSArray arrayWithObjects:columnButton, inspectorQuickLookButton, inspectorCompareButton, nil]) {
            if (v && ![v isHiddenOrHasHiddenAncestor] && (![v isKindOfClass:[NSControl class]] || [(NSControl *)v isEnabled])) {
                [order addObject:v];
            }
        }
        for (NSUInteger i = 0; i < [order count]; i++) {
            [[order objectAtIndex:i] setNextKeyView:[order objectAtIndex:(i + 1) % [order count]]];
        }
    }

    if (getenv("LUMEN_FILES_TEST")) {
        if (historyButton && ![historyButton isHiddenOrHasHiddenAncestor])
            filesLogButton(@"HistToggle", historyButton);
        if (!narrow && historyButton && ![historyButton isHidden])
            NSLog(@"FilesToolbar: width=%.0f history=%d views=%d on=%d", w, [[historyButton title] length] > 0,
                  [[[viewSegments buttonAtIndex:0] title] length] > 0, historyActive);
        if (restoreHistoryButton && ![[restoreHistoryButton primaryButton] isHiddenOrHasHiddenAncestor])
            filesLogButton(@"HistRestore", [restoreHistoryButton primaryButton]);
        if (restoreHistoryButton && ![[restoreHistoryButton menuButton] isHiddenOrHasHiddenAncestor])
            filesLogButton(@"HistRestoreMenu", [restoreHistoryButton menuButton]);
        if (inspectorCompareButton && ![inspectorCompareButton isHiddenOrHasHiddenAncestor])
            filesLogButton(@"HistCompare", inspectorCompareButton);
        if (historyActive && historyBarView) {
            if (![historyBarView->earlierButton isHiddenOrHasHiddenAncestor])
                filesLogButton(@"HistEarlier", historyBarView->earlierButton);
            if (![historyBarView->laterButton isHiddenOrHasHiddenAncestor])
                filesLogButton(@"HistLater", historyBarView->laterButton);
            if (![historyBarView->changedHereButton isHiddenOrHasHiddenAncestor])
                filesLogButton(@"HistChangedHere", historyBarView->changedHereButton);
            if (![historyBarView->showRemovedButton isHiddenOrHasHiddenAncestor])
                filesLogButton(@"HistShowRemoved", historyBarView->showRemovedButton);
            if ([historyBarView->pillButtons count]) {
                NSButton *nowBtn = [historyBarView->pillButtons objectAtIndex:0];
                if (![nowBtn isHiddenOrHasHiddenAncestor]) filesLogButton(@"HistNow", nowBtn);
            }
        }
    }
}

#endif // FILES_HISTORY_METHODS
