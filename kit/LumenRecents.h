// SPDX-License-Identifier: LGPL-2.1-or-later
#pragma once
#import <Foundation/Foundation.h>
#include <errno.h>
#include <fcntl.h>
#include <math.h>
#include <sys/file.h>
#include <sys/stat.h>
#include <sys/sysmacros.h>
#include <time.h>
#include <unistd.h>

// The wire format, bounds and filesystem rules are shared with desktop/recent_history.py.
enum { LMRecentLimit = 200, LMRecentByteLimit = 4 * 1024 * 1024 };

static inline NSString *LMRecentDirectory(void);
// Pass the lexical path used for a successful, deliberate open. Keep symlinks unresolved.
static inline BOOL LMRecentRecord(NSString *path, NSString *app);
// Paths are unique and ordered by timestamp. Each row has path, timestamp, app and apps.
static inline NSArray *LMRecentItems(void);
static inline BOOL LMRecentForget(NSArray *paths);
static inline BOOL LMRecentClear(void);
static inline BOOL LMRecentClearForApp(NSString *app);
static inline NSDictionary *LMRecentPreferences(void);
static inline BOOL LMRecentSetPreferences(NSDictionary *prefs);


static inline NSString *LMRecentHome(void)
{
    const char *home = getenv("HOME");
    return home && home[0] == '/' ? [NSString stringWithUTF8String:home] : NSHomeDirectory();
}

static inline NSString *LMRecentXDGPath(const char *name, NSString *fallback)
{
    const char *value = getenv(name);
    if (value && value[0] == '/') return [NSString stringWithUTF8String:value];
    return [LMRecentHome() stringByAppendingPathComponent:fallback];
}

static inline NSString *LMRecentDirectory(void)
{
    return [LMRecentXDGPath("XDG_STATE_HOME", @".local/state") stringByAppendingPathComponent:@"lumenstep/recents"];
}

static inline NSString *LMRecentPath(id value)
{
    if (![value isKindOfClass:[NSString class]] || ![value hasPrefix:@"/"] ||
        [value lengthOfBytesUsingEncoding:NSUTF8StringEncoding] >= 4096 || ![value UTF8String]) return nil;
    for (NSUInteger i = 0; i < [value length]; i++) {
        unichar character = [value characterAtIndex:i];
        if (character < 32 || character == 127) return nil;
    }
    NSMutableArray *parts = [NSMutableArray array];
    for (NSString *part in [value componentsSeparatedByString:@"/"]) {
        if ([part isEqualToString:@"."] || [part isEqualToString:@".."]) return nil;
        if ([part length]) [parts addObject:part];
    }
    return [@"/" stringByAppendingString:[parts componentsJoinedByString:@"/"]];
}

static inline BOOL LMRecentUnder(NSString *path, NSString *root)
{
    if (![root length]) return NO;
    if ([root isEqualToString:@"/"]) return [path hasPrefix:root];
    return [path isEqualToString:root] || [path hasPrefix:[root stringByAppendingString:@"/"]];
}

static inline NSArray *LMRecentApps(void)
{
    return [NSArray arrayWithObjects:@"Files", @"Editor", @"Preview", nil];
}

static inline NSTimeInterval LMRecentTime(id value)
{
    if (![value isKindOfClass:[NSNumber class]]) return 0;
    NSTimeInterval time = [value doubleValue];
    return time > 0 && time < 1e12 && isfinite(time) ? time : 0;
}

static inline NSNumber *LMRecentNow(void)
{
    return [NSNumber numberWithDouble:[[NSDate date] timeIntervalSince1970]];
}

static inline BOOL LMRecentRemovable(NSString *device)
{
    NSString *link = [@"/sys/dev/block" stringByAppendingPathComponent:device];
    char *resolved = realpath([link fileSystemRepresentation], NULL);
    if (!resolved) return NO;
    NSString *path = [NSString stringWithUTF8String:resolved];
    free(resolved);
    for (NSString *part in [path pathComponents])
        if ([part hasPrefix:@"usb"] && [part length] > 3 &&
            [[part substringFromIndex:3] rangeOfCharacterFromSet:[[NSCharacterSet decimalDigitCharacterSet] invertedSet]].location == NSNotFound) return YES;
    for (NSString *disk in [NSArray arrayWithObjects:path, [path stringByDeletingLastPathComponent], nil]) {
        NSString *marker = [disk stringByAppendingPathComponent:@"removable"];
        int fd = open([marker fileSystemRepresentation], O_RDONLY | O_CLOEXEC);
        if (fd < 0) continue;
        char value = 0;
        ssize_t count = read(fd, &value, 1);
        close(fd);
        if (count == 1 && value == '1') return YES;
    }
    return NO;
}

static inline NSArray *LMRecentBlockedMounts(NSString *home)
{
    NSString *table = [NSString stringWithContentsOfFile:@"/proc/self/mountinfo" encoding:NSUTF8StringEncoding error:NULL];
    if (!table) return [NSArray arrayWithObject:@"/"];
    NSMutableArray *blocked = [NSMutableArray arrayWithObjects:@"/dev", @"/proc", @"/sys", @"/run", @"/media", @"/mnt", @"/net", @"/afs", nil];
    const char *runtimeValue = getenv("XDG_RUNTIME_DIR");
    NSString *runtime = runtimeValue ? LMRecentPath([NSString stringWithUTF8String:runtimeValue]) : nil;
    if (runtime && !LMRecentUnder(home, runtime)) [blocked addObject:runtime];
    NSMutableDictionary *removable = [NSMutableDictionary dictionary];
    NSArray *local = [@"ext2 ext3 ext4 xfs btrfs bcachefs f2fs zfs jfs reiserfs nilfs2 overlay aufs tmpfs ntfs3 vfat exfat" componentsSeparatedByString:@" "];
    NSArray *escapes = [NSArray arrayWithObjects:@"\\040", @"\\011", @"\\012", @"\\134", nil];
    NSArray *unescaped = [NSArray arrayWithObjects:@" ", @"\t", @"\n", @"\\", nil];
    for (NSString *line in [table componentsSeparatedByString:@"\n"]) {
        NSArray *sections = [line componentsSeparatedByString:@" - "];
        if ([sections count] < 2) continue;
        NSArray *fields = [[sections objectAtIndex:0] componentsSeparatedByString:@" "];
        if ([fields count] < 5) continue;
        NSString *mount = [fields objectAtIndex:4];
        for (NSUInteger i = 0; i < [escapes count]; i++)
            mount = [mount stringByReplacingOccurrencesOfString:[escapes objectAtIndex:i] withString:[unescaped objectAtIndex:i]];
        NSArray *filesystemFields = [[sections objectAtIndex:1] componentsSeparatedByString:@" "];
        NSString *filesystem = [filesystemFields objectAtIndex:0];
        if (![local containsObject:filesystem] || ([filesystem isEqualToString:@"tmpfs"] && !LMRecentUnder(home, mount))) {
            [blocked addObject:mount];
            continue;
        }
        NSString *device = [fields objectAtIndex:2];
        if ([filesystem isEqualToString:@"btrfs"] && [filesystemFields count] > 1) {
            NSString *source = [filesystemFields objectAtIndex:1];
            struct stat block;
            if ([source hasPrefix:@"/dev/"] && stat([source fileSystemRepresentation], &block) == 0 && S_ISBLK(block.st_mode))
                device = [NSString stringWithFormat:@"%u:%u", major(block.st_rdev), minor(block.st_rdev)];
        }
        NSNumber *marker = [removable objectForKey:device];
        if (!marker) {
            marker = [NSNumber numberWithBool:LMRecentRemovable(device)];
            [removable setObject:marker forKey:device];
        }
        if ([marker boolValue]) [blocked addObject:mount];
    }
    return blocked;
}

static inline BOOL LMRecentEligiblePath(NSString *path, NSArray *excluded, NSString *home, NSArray *mounts)
{
    if (![path length] || [path isEqualToString:@"/"]) return NO;
    for (NSString *mount in mounts) if (LMRecentUnder(path, mount)) return NO;
    for (NSString *folder in excluded) if (LMRecentUnder(path, folder)) return NO;
    BOOL inHome = ![home isEqualToString:@"/"] && LMRecentUnder(path, home);
    for (NSString *root in [NSArray arrayWithObjects:@"/tmp", @"/var/tmp", nil])
        if (LMRecentUnder(path, root) && !(inHome && ![home isEqualToString:root] && LMRecentUnder(home, root))) return NO;
    NSArray *privateParts = [@"trash credential credentials secret secrets password passwords keyrings id_rsa id_dsa id_ecdsa id_ed25519 authorized_keys"
                            componentsSeparatedByString:@" "];
    NSArray *privateSuffixes = [NSArray arrayWithObjects:@".tmp", @".part", @".swp", @".swo", @".crdownload", @"~", @".key", @".pem", @".p12", @".pfx", @".kdbx", @".keyring", nil];
    NSString *relative = inHome ? [path substringFromIndex:[home length]] : path;
    for (NSString *part in [[relative lowercaseString] componentsSeparatedByString:@"/"]) {
        if ([part hasPrefix:@"."] || [privateParts containsObject:[[part componentsSeparatedByString:@"."] firstObject]]) return NO;
        for (NSString *suffix in privateSuffixes) if ([part hasSuffix:suffix]) return NO;
    }
    return YES;
}

static inline BOOL LMRecentReadableDocument(NSString *path)
{
    const int searchOnly = 010000000; // Linux O_PATH
    const int flags = searchOnly | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC;
    int fd = open("/", flags);
    if (fd < 0) return NO;
    NSArray *parts = [[path substringFromIndex:1] componentsSeparatedByString:@"/"];
    for (NSUInteger i = 0; i + 1 < [parts count]; i++) {
        int next = openat(fd, [[parts objectAtIndex:i] fileSystemRepresentation], flags);
        close(fd);
        if (next < 0) return NO;
        fd = next;
    }
    const char *name = [[parts lastObject] fileSystemRepresentation];
    struct stat info;
    BOOL readable = fstatat(fd, name, &info, AT_SYMLINK_NOFOLLOW) == 0 && S_ISREG(info.st_mode) &&
                    faccessat(fd, name, R_OK, AT_EACCESS | AT_SYMLINK_NOFOLLOW) == 0;
    close(fd);
    return readable;
}

static inline NSData *LMRecentReadBounded(NSString *path, BOOL private)
{
    int fd = open([path fileSystemRepresentation], O_RDONLY | O_CLOEXEC | O_NOFOLLOW | O_NONBLOCK);
    if (fd < 0) return nil;
    struct stat info;
    if (fstat(fd, &info) != 0 || !S_ISREG(info.st_mode) || info.st_size > LMRecentByteLimit ||
        (private && (info.st_uid != getuid() || (info.st_mode & 077)))) {
        close(fd);
        return nil;
    }
    NSMutableData *data = [NSMutableData dataWithCapacity:(NSUInteger)info.st_size];
    char buffer[8192];
    while (YES) {
        ssize_t count = read(fd, buffer, sizeof(buffer));
        if (count < 0 && errno == EINTR) continue;
        if (count < 0 || [data length] + MAX(count, 0) > LMRecentByteLimit) data = nil;
        if (count <= 0 || !data) break;
        [data appendBytes:buffer length:(NSUInteger)count];
    }
    close(fd);
    return data;
}

static inline NSDictionary *LMRecentPrefsFromState(NSDictionary *state)
{
    id enabled = [state objectForKey:@"enabled"], days = [state objectForKey:@"days"], excluded = [state objectForKey:@"excluded"];
    if (![enabled isKindOfClass:[NSNumber class]]) enabled = [NSNumber numberWithBool:YES];
    int daysValue = [days isKindOfClass:[NSNumber class]] ? [days intValue] : 30;
    if (daysValue != 0 && daysValue != 1 && daysValue != 7 && daysValue != 30 && daysValue != 90) daysValue = 30;
    NSMutableOrderedSet *folders = [NSMutableOrderedSet orderedSet];
    if ([excluded isKindOfClass:[NSArray class]]) {
        for (id value in excluded) {
            NSString *path = LMRecentPath(value);
            if (path) [folders addObject:path];
            if ([folders count] >= LMRecentLimit) break;
        }
    }
    return [NSDictionary dictionaryWithObjectsAndKeys:[NSNumber numberWithBool:[enabled boolValue]], @"enabled",
            [NSNumber numberWithInt:daysValue], @"days", [folders array], @"excluded", nil];
}

static inline NSDictionary *LMRecentItem(NSString *path, NSDictionary *usages, NSTimeInterval since, NSString *removed)
{
    NSMutableDictionary *apps = [NSMutableDictionary dictionary];
    NSTimeInterval latest = 0;
    NSString *latestApp = nil;
    for (NSString *app in LMRecentApps()) {
        NSTimeInterval timestamp = LMRecentTime([usages objectForKey:app]);
        if (timestamp <= since || [app isEqualToString:removed]) continue;
        [apps setObject:[NSNumber numberWithDouble:timestamp] forKey:app];
        if (timestamp > latest) {
            latestApp = app;
            latest = timestamp;
        }
    }
    return latestApp ? [NSDictionary dictionaryWithObjectsAndKeys:path, @"path", apps, @"apps", latestApp, @"app",
                         [NSNumber numberWithDouble:latest], @"timestamp", nil] : nil;
}

static inline NSArray *LMRecentNativeItems(id items, NSArray *excluded, NSTimeInterval since, NSString *removed)
{
    NSMutableArray *result = [NSMutableArray array];
    if (![items isKindOfClass:[NSArray class]]) return result;
    for (id item in items) {
        if (![item isKindOfClass:[NSDictionary class]]) continue;
        NSString *path = LMRecentPath([item objectForKey:@"path"]);
        if (!path) continue;
        BOOL ignored = NO;
        for (NSString *folder in excluded) if (LMRecentUnder(path, folder)) { ignored = YES; break; }
        if (ignored) continue;
        id apps = [item objectForKey:@"apps"];
        if (![apps isKindOfClass:[NSDictionary class]]) {
            id app = [item objectForKey:@"app"], timestamp = [item objectForKey:@"timestamp"];
            if (![LMRecentApps() containsObject:app] || !timestamp) continue;
            apps = [NSDictionary dictionaryWithObject:timestamp forKey:app];
        }
        NSDictionary *normalized = LMRecentItem(path, apps, since, removed);
        if (normalized) [result addObject:normalized];
        if ([result count] >= LMRecentLimit) break;
    }
    return result;
}

static inline NSMutableDictionary *LMRecentCuts(id value)
{
    NSMutableDictionary *result = [NSMutableDictionary dictionary];
    if (![value isKindOfClass:[NSDictionary class]]) return result;
    for (NSString *key in value) {
        NSTimeInterval timestamp = LMRecentTime([value objectForKey:key]);
        if (timestamp) [result setObject:[NSNumber numberWithDouble:timestamp] forKey:key];
    }
    return result;
}

static inline BOOL LMRecentPrivateDirectory(NSString *directory)
{
    struct stat info;
    return lstat([directory fileSystemRepresentation], &info) == 0 && S_ISDIR(info.st_mode) &&
           info.st_uid == getuid() && !(info.st_mode & 077);
}

static inline NSMutableDictionary *LMRecentState(void)
{
    NSString *directory = LMRecentDirectory();
    if (!directory) return nil;
    NSString *path = [directory stringByAppendingPathComponent:@"history.json"];
    NSDictionary *raw = nil;
    struct stat info;
    if (lstat([directory fileSystemRepresentation], &info) == 0) {
        if (!LMRecentPrivateDirectory(directory)) return nil;
        if (lstat([path fileSystemRepresentation], &info) == 0) {
            NSData *data = LMRecentReadBounded(path, YES);
            if (!data) return nil;
            raw = [NSJSONSerialization JSONObjectWithData:data options:0 error:NULL];
            if (![raw isKindOfClass:[NSDictionary class]]) return nil;
        } else if (errno != ENOENT) return nil;
    } else if (errno != ENOENT) return nil;
    NSMutableDictionary *state = [NSMutableDictionary dictionaryWithDictionary:LMRecentPrefsFromState(raw)];
    [state setObject:LMRecentNativeItems([raw objectForKey:@"items"], nil, 0, nil) forKey:@"items"];
    [state setObject:[NSNumber numberWithDouble:LMRecentTime([raw objectForKey:@"cutoff"])] forKey:@"cutoff"];
    for (NSString *key in [NSArray arrayWithObjects:@"forgotten", @"folderCutoffs", @"appCutoffs", nil])
        [state setObject:LMRecentCuts([raw objectForKey:key]) forKey:key];
    return state;
}

static inline int LMRecentLock(void)
{
    NSString *directory = LMRecentDirectory();
    if (!directory) return -1;
    if (!LMRecentPrivateDirectory(directory)) {
        [[NSFileManager defaultManager] createDirectoryAtPath:directory withIntermediateDirectories:YES
                                                   attributes:[NSDictionary dictionaryWithObject:[NSNumber numberWithInt:0700] forKey:NSFilePosixPermissions] error:NULL];
        if (!LMRecentPrivateDirectory(directory)) return -1;
    }
    NSString *path = [directory stringByAppendingPathComponent:@"lock"];
    int fd = open([path fileSystemRepresentation], O_WRONLY | O_CREAT | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK, 0600);
    if (fd < 0) return -1;
    struct stat info;
    if (fstat(fd, &info) != 0 || !S_ISREG(info.st_mode) || info.st_uid != getuid() || (info.st_mode & 077)) {
        close(fd);
        return -1;
    }
    int result;
    do { result = flock(fd, LOCK_EX); } while (result < 0 && errno == EINTR);
    if (result < 0) { close(fd); return -1; }
    return fd;
}

static inline NSComparisonResult LMRecentDescending(id first, id second, void *context)
{
    return [second compare:first];
}

static inline NSComparisonResult LMRecentItemOrder(id first, id second, void *context)
{
    NSComparisonResult order = LMRecentDescending([first objectForKey:@"timestamp"], [second objectForKey:@"timestamp"], NULL);
    return order == NSOrderedSame ? [[first objectForKey:@"path"] compare:[second objectForKey:@"path"]] : order;
}

static inline void LMRecentCompactCuts(NSMutableDictionary *state)
{
    NSArray *keys = [NSArray arrayWithObjects:@"forgotten", @"folderCutoffs", @"appCutoffs", nil];
    NSTimeInterval cutoff = LMRecentTime([state objectForKey:@"cutoff"]);
    for (NSString *key in keys) {
        NSDictionary *cuts = [state objectForKey:key];
        NSArray *times = [[cuts allValues] sortedArrayUsingFunction:LMRecentDescending context:NULL];
        if ([times count] > LMRecentLimit) cutoff = MAX(cutoff, LMRecentTime([times objectAtIndex:LMRecentLimit]));
    }
    [state setObject:[NSNumber numberWithDouble:cutoff] forKey:@"cutoff"];
    for (NSString *key in keys) {
        NSMutableDictionary *cuts = [state objectForKey:key];
        for (NSString *path in [cuts allKeys])
            if (LMRecentTime([cuts objectForKey:path]) <= cutoff) [cuts removeObjectForKey:path];
    }
}

static inline BOOL LMRecentWrite(NSMutableDictionary *state)
{
    if (!state) return NO;
    LMRecentCompactCuts(state);
    NSData *data = [NSJSONSerialization dataWithJSONObject:state options:0 error:NULL];
    if (!data || [data length] > LMRecentByteLimit) return NO;
    NSString *directory = LMRecentDirectory();
    NSString *destination = [directory stringByAppendingPathComponent:@"history.json"];
    char *temporary = strdup([[directory stringByAppendingPathComponent:@".history-XXXXXX"] fileSystemRepresentation]);
    if (!temporary) return NO;
    int fd = mkstemp(temporary);
    BOOL success = NO;
    if (fd >= 0) {
        const char *bytes = [data bytes];
        NSUInteger remaining = [data length];
        while (remaining) {
            ssize_t count = write(fd, bytes, remaining);
            if (count < 0 && errno == EINTR) continue;
            if (count <= 0) break;
            bytes += count;
            remaining -= (NSUInteger)count;
        }
        BOOL synced = !remaining && fsync(fd) == 0;
        success = close(fd) == 0 && synced && rename(temporary, [destination fileSystemRepresentation]) == 0;
        if (success) {
            int directoryFD = open([directory fileSystemRepresentation], O_RDONLY | O_DIRECTORY | O_CLOEXEC);
            if (directoryFD >= 0) { fsync(directoryFD); close(directoryFD); }
        } else unlink(temporary);
    }
    free(temporary);
    return success;
}

static inline NSString *LMRecentLocalPath(NSString *uri)
{
    if (![uri hasPrefix:@"file://"] || [uri length] >= 3 * 4096) return nil;
    NSString *suffix = [uri substringFromIndex:7];
    NSRange firstSlash = [suffix rangeOfString:@"/"];
    if (firstSlash.location == NSNotFound) return nil;
    NSString *host = [[suffix substringToIndex:firstSlash.location] lowercaseString];
    if ([host length] && ![host isEqualToString:@"localhost"]) return nil;
    NSString *path = [suffix substringFromIndex:firstSlash.location];
    if ([path rangeOfString:@"?"].location != NSNotFound || [path rangeOfString:@"#"].location != NSNotFound) return nil;
    return LMRecentPath([path stringByRemovingPercentEncoding]);
}

static inline NSTimeInterval LMRecentISOTime(NSString *value)
{
    const char *text = [value UTF8String];
    if (!text || strlen(text) < 20 || strlen(text) > 40) return 0;
    int year, month, day, hour, minute, second, parsed = 0;
    if (sscanf(text, "%4d-%2d-%2dT%2d:%2d:%2d%n", &year, &month, &day, &hour, &minute, &second, &parsed) != 6 ||
        parsed != 19 || year < 1970 || month < 1 || month > 12 || day < 1 || day > 31 ||
        hour < 0 || hour > 23 || minute < 0 || minute > 59 || second < 0 || second > 59) return 0;
    struct tm date = {.tm_year = year - 1900, .tm_mon = month - 1, .tm_mday = day,
                      .tm_hour = hour, .tm_min = minute, .tm_sec = second};
    double timestamp = timegm(&date);
    if (date.tm_mday != day || date.tm_mon != month - 1) return 0;
    const char *zone = text + parsed;
    if (*zone == '.') {
        double place = 0.1;
        zone++;
        if (*zone < '0' || *zone > '9') return 0;
        while (*zone >= '0' && *zone <= '9') {
            timestamp += (*zone++ - '0') * place;
            place *= 0.1;
        }
    }
    if (strcmp(zone, "Z") == 0) return timestamp;
    int zoneHour, zoneMinute;
    parsed = 0;
    if ((*zone != '+' && *zone != '-') || sscanf(zone + 1, "%2d:%2d%n", &zoneHour, &zoneMinute, &parsed) != 2 ||
        parsed != 5 || zone[parsed + 1] || zoneHour < 0 || zoneHour > 23 || zoneMinute < 0 || zoneMinute > 59) return 0;
    int offset = zoneHour * 3600 + zoneMinute * 60;
    return *zone == '+' ? timestamp - offset : timestamp + offset;
}

static inline BOOL LMRecentBookmarkNode(NSXMLNode *node, NSString *localName)
{
    return [node kind] == NSXMLElementKind && [[node localName] isEqualToString:localName] &&
           [[node URI] isEqualToString:@"http://www.freedesktop.org/standards/desktop-bookmarks"];
}

// Returns timestamps only. A zero timestamp marks private entries and wins over public duplicates.
static inline NSDictionary *LMRecentBookmarks(NSArray *mounts, NSString *privatePath)
{
    NSString *path = [LMRecentXDGPath("XDG_DATA_HOME", @".local/share") stringByAppendingPathComponent:@"recently-used.xbel"];
    if (!path) return nil;
    for (NSString *mount in mounts) if (LMRecentUnder(path, mount)) return nil;
    NSData *data = LMRecentReadBounded(path, NO);
    if (![data length] || memchr([data bytes], 0, [data length])) return nil;
    NSString *xml = [[[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding] autorelease];
    if (!xml || (privatePath && [xml rangeOfString:@"private"].location == NSNotFound) ||
        [xml rangeOfString:@"<!DOCTYPE" options:NSCaseInsensitiveSearch].location != NSNotFound ||
        [xml rangeOfString:@"<!ENTITY" options:NSCaseInsensitiveSearch].location != NSNotFound) return nil;
    NSError *error = nil;
    NSXMLDocument *document = [[[NSXMLDocument alloc] initWithXMLString:xml options:NSXMLNodeLoadExternalEntitiesNever error:&error] autorelease];
    if (error) return nil;
    NSXMLElement *root = [document rootElement];
    if (![[root name] isEqualToString:@"xbel"]) return nil;
    NSMutableDictionary *bookmarks = [NSMutableDictionary dictionary];
    for (NSXMLElement *bookmark in [root elementsForName:@"bookmark"]) {
        NSString *documentPath = LMRecentLocalPath([[bookmark attributeForName:@"href"] stringValue]);
        if (!documentPath || (privatePath && ![privatePath isEqualToString:documentPath])) continue;
        NSTimeInterval timestamp = 0;
        if (!privatePath) {
            for (NSString *field in [NSArray arrayWithObjects:@"visited", @"modified", @"added", nil]) {
                NSTimeInterval value = LMRecentISOTime([[bookmark attributeForName:field] stringValue]);
                if (value > timestamp) timestamp = value;
            }
        }
        BOOL private = NO;
        for (NSXMLElement *info in [bookmark elementsForName:@"info"])
            for (NSXMLElement *meta in [info elementsForName:@"metadata"])
                for (NSXMLNode *child in [meta children]) {
                    if (LMRecentBookmarkNode(child, @"private")) {
                        if (privatePath) return [NSDictionary dictionaryWithObject:[NSNumber numberWithInt:0] forKey:privatePath];
                        private = YES;
                    }
                    if (privatePath || !LMRecentBookmarkNode(child, @"applications")) continue;
                    for (NSXMLNode *node in [child children]) {
                        if (!LMRecentBookmarkNode(node, @"application")) continue;
                        NSTimeInterval value = LMRecentISOTime([[(NSXMLElement *)node attributeForName:@"modified"] stringValue]);
                        if (value > timestamp) timestamp = value;
                    }
                }
        NSNumber *previous = [bookmarks objectForKey:documentPath];
        if (private) [bookmarks setObject:[NSNumber numberWithInt:0] forKey:documentPath];
        else if (timestamp > 0 && (!previous || ([previous doubleValue] > 0 && [previous doubleValue] < timestamp)))
            [bookmarks setObject:[NSNumber numberWithDouble:timestamp] forKey:documentPath];
    }
    return bookmarks;
}

static inline NSTimeInterval LMRecentRetention(NSDictionary *state, NSTimeInterval now)
{
    NSInteger days = [[state objectForKey:@"days"] integerValue];
    return days ? now - days * 86400 : 0;
}

static inline NSDictionary *LMRecentPreferences(void)
{
    return LMRecentPrefsFromState(LMRecentState());
}

static inline NSDictionary *LMRecentPruneExpired(NSDictionary *snapshot, NSTimeInterval now)
{
    NSTimeInterval since = LMRecentRetention(snapshot, now);
    BOOL expired = NO;
    for (NSDictionary *item in [snapshot objectForKey:@"items"])
        for (NSNumber *stamp in [[item objectForKey:@"apps"] allValues])
            if ([stamp doubleValue] <= since) { expired = YES; break; }
    if (!expired) return snapshot;
    int lock = LMRecentLock();
    if (lock < 0) return snapshot;
    NSMutableDictionary *state = LMRecentState();
    NSArray *retained = LMRecentNativeItems([state objectForKey:@"items"], [state objectForKey:@"excluded"],
                                            LMRecentRetention(state, now), nil);
    if (state && ![retained isEqualToArray:[state objectForKey:@"items"]]) {
        [state setObject:retained forKey:@"items"];
        LMRecentWrite(state);
    }
    close(lock);
    return state ?: snapshot;
}

static inline NSArray *LMRecentItems(void)
{
    NSDictionary *state = LMRecentState();
    if (![[state objectForKey:@"enabled"] boolValue]) return [NSArray array];
    NSTimeInterval now = [LMRecentNow() doubleValue];
    state = LMRecentPruneExpired(state, now);
    if (![[state objectForKey:@"enabled"] boolValue]) return [NSArray array];
    NSTimeInterval since = LMRecentRetention(state, now);
    NSTimeInterval cutoff = MAX(since, LMRecentTime([state objectForKey:@"cutoff"]));
    NSString *home = LMRecentPath(LMRecentHome());
    NSArray *mounts = LMRecentBlockedMounts(home), *excluded = [state objectForKey:@"excluded"];
    NSDictionary *bookmarks = LMRecentBookmarks(mounts, nil);
    NSMutableDictionary *items = [NSMutableDictionary dictionary];
    for (NSDictionary *item in LMRecentNativeItems([state objectForKey:@"items"], excluded, since, nil)) {
        NSString *path = [item objectForKey:@"path"];
        NSNumber *bookmark = [bookmarks objectForKey:path];
        if ((bookmark && ![bookmark doubleValue]) || !LMRecentEligiblePath(path, excluded, home, mounts) || !LMRecentReadableDocument(path)) continue;
        [items setObject:item forKey:path];
    }
    NSDictionary *forgotten = [state objectForKey:@"forgotten"], *folderCutoffs = [state objectForKey:@"folderCutoffs"];
    for (NSString *path in bookmarks) {
        NSNumber *date = [bookmarks objectForKey:path];
        NSTimeInterval timestamp = [date doubleValue];
        NSTimeInterval pathCutoff = MAX(cutoff, LMRecentTime([forgotten objectForKey:path]));
        if (timestamp <= pathCutoff || timestamp > now) continue;
        for (NSString *folder in folderCutoffs)
            if (LMRecentUnder(path, folder)) pathCutoff = MAX(pathCutoff, LMRecentTime([folderCutoffs objectForKey:folder]));
        if (timestamp <= pathCutoff) continue;
        NSDictionary *existing = [items objectForKey:path];
        if (!existing && (!LMRecentEligiblePath(path, excluded, home, mounts) || !LMRecentReadableDocument(path))) continue;
        if (timestamp <= LMRecentTime([existing objectForKey:@"timestamp"])) continue;
        NSDictionary *row = [NSDictionary dictionaryWithObjectsAndKeys:path, @"path", date, @"timestamp", @"", @"app",
                             ([existing objectForKey:@"apps"] ?: [NSDictionary dictionary]), @"apps", nil];
        [items setObject:row forKey:path];
    }
    NSArray *sorted = [[items allValues] sortedArrayUsingFunction:LMRecentItemOrder context:NULL];
    return [sorted subarrayWithRange:NSMakeRange(0, MIN([sorted count], LMRecentLimit))];
}

static inline BOOL LMRecentRecord(NSString *rawPath, NSString *app)
{
    NSString *path = LMRecentPath(rawPath);
    if (!path || ![LMRecentApps() containsObject:app]) return NO;
    NSMutableDictionary *snapshot = LMRecentState();
    if (![[snapshot objectForKey:@"enabled"] boolValue]) return NO;
    NSString *home = LMRecentPath(LMRecentHome());
    NSArray *mounts = LMRecentBlockedMounts(home);
    if (!LMRecentEligiblePath(path, [snapshot objectForKey:@"excluded"], home, mounts) || !LMRecentReadableDocument(path)) return NO;
    NSNumber *bookmark = [LMRecentBookmarks(mounts, path) objectForKey:path];
    if (bookmark && ![bookmark doubleValue]) return NO;
    int lock = LMRecentLock();
    if (lock < 0) return NO;
    NSMutableDictionary *state = LMRecentState();
    NSArray *excluded = [state objectForKey:@"excluded"];
    BOOL saved = NO;
    if ([[state objectForKey:@"enabled"] boolValue] && LMRecentEligiblePath(path, excluded, home, mounts)) {
        NSNumber *now = LMRecentNow();
        NSArray *existing = LMRecentNativeItems([state objectForKey:@"items"], excluded, LMRecentRetention(state, [now doubleValue]), nil);
        NSMutableArray *items = [NSMutableArray arrayWithCapacity:MIN([existing count] + 1, LMRecentLimit)];
        NSMutableDictionary *usages = [NSMutableDictionary dictionary];
        for (NSDictionary *item in existing) {
            if ([[item objectForKey:@"path"] isEqualToString:path]) [usages addEntriesFromDictionary:[item objectForKey:@"apps"]];
            else [items addObject:item];
        }
        [usages setObject:now forKey:app];
        [items addObject:LMRecentItem(path, usages, 0, nil)];
        [items sortUsingFunction:LMRecentItemOrder context:NULL];
        if ([items count] > LMRecentLimit) [items removeLastObject];
        [state setObject:items forKey:@"items"];
        saved = LMRecentWrite(state);
    }
    close(lock);
    return saved;
}

static inline void LMRecentReset(NSMutableDictionary *state, NSNumber *now)
{
    [state setObject:[NSArray array] forKey:@"items"];
    if ([now doubleValue] > LMRecentTime([state objectForKey:@"cutoff"])) [state setObject:now forKey:@"cutoff"];
    for (NSString *key in [NSArray arrayWithObjects:@"forgotten", @"folderCutoffs", @"appCutoffs", nil])
        [[state objectForKey:key] removeAllObjects];
}

static inline BOOL LMRecentSetPreferences(NSDictionary *prefs)
{
    if (![prefs isKindOfClass:[NSDictionary class]]) return NO;
    NSDictionary *normalized = LMRecentPrefsFromState(prefs);
    if (![normalized isEqualToDictionary:prefs]) return NO;
    int lock = LMRecentLock();
    if (lock < 0) return NO;
    NSMutableDictionary *state = LMRecentState();
    NSNumber *now = LMRecentNow();
    for (NSString *folder in [state objectForKey:@"excluded"])
        if (![[prefs objectForKey:@"excluded"] containsObject:folder]) [[state objectForKey:@"folderCutoffs"] setObject:now forKey:folder];
    NSTimeInterval previous = LMRecentRetention(state, [now doubleValue]);
    BOOL wasEnabled = [[state objectForKey:@"enabled"] boolValue];
    [state addEntriesFromDictionary:normalized];
    if (!wasEnabled || ![[state objectForKey:@"enabled"] boolValue]) LMRecentReset(state, now);
    else {
        NSTimeInterval cutoff = MAX(LMRecentTime([state objectForKey:@"cutoff"]), MAX(previous, LMRecentRetention(state, [now doubleValue])));
        [state setObject:[NSNumber numberWithDouble:cutoff] forKey:@"cutoff"];
        [state setObject:LMRecentNativeItems([state objectForKey:@"items"], [state objectForKey:@"excluded"], cutoff, nil) forKey:@"items"];
    }
    BOOL saved = LMRecentWrite(state);
    close(lock);
    return saved;
}

static inline BOOL LMRecentForget(NSArray *paths)
{
    if (![paths isKindOfClass:[NSArray class]]) return NO;
    int lock = LMRecentLock();
    if (lock < 0) return NO;
    NSMutableDictionary *state = LMRecentState();
    NSString *home = LMRecentPath(LMRecentHome());
    NSArray *mounts = LMRecentBlockedMounts(home), *excluded = [state objectForKey:@"excluded"];
    NSMutableSet *forgotten = [NSMutableSet set];
    NSNumber *now = LMRecentNow();
    if ([[state objectForKey:@"enabled"] boolValue]) {
        NSDictionary *bookmarks = LMRecentBookmarks(mounts, nil);
        NSTimeInterval cutoff = MAX(LMRecentRetention(state, [now doubleValue]), LMRecentTime([state objectForKey:@"cutoff"]));
        for (id value in paths) {
            NSString *path = LMRecentPath(value);
            if (!LMRecentEligiblePath(path, excluded, home, mounts)) continue;
            [forgotten addObject:path];
            NSTimeInterval bookmark = LMRecentTime([bookmarks objectForKey:path]);
            if (bookmark > cutoff)
                [[state objectForKey:@"forgotten"] setObject:now forKey:path];
        }
    }
    NSMutableArray *items = [NSMutableArray array];
    for (NSDictionary *item in LMRecentNativeItems([state objectForKey:@"items"], excluded, LMRecentRetention(state, [now doubleValue]), nil))
        if (![forgotten containsObject:[item objectForKey:@"path"]]) [items addObject:item];
    [state setObject:items forKey:@"items"];
    BOOL saved = LMRecentWrite(state);
    close(lock);
    return saved;
}

static inline BOOL LMRecentClear(void)
{
    int lock = LMRecentLock();
    if (lock < 0) return NO;
    NSMutableDictionary *state = LMRecentState();
    LMRecentReset(state, LMRecentNow());
    BOOL saved = LMRecentWrite(state);
    close(lock);
    return saved;
}

static inline BOOL LMRecentClearForApp(NSString *app)
{
    if (![LMRecentApps() containsObject:app]) return NO;
    int lock = LMRecentLock();
    if (lock < 0) return NO;
    NSMutableDictionary *state = LMRecentState();
    NSNumber *now = LMRecentNow();
    [[state objectForKey:@"appCutoffs"] setObject:now forKey:[@"app:" stringByAppendingString:app]];
    [state setObject:LMRecentNativeItems([state objectForKey:@"items"], [state objectForKey:@"excluded"],
                                        LMRecentRetention(state, [now doubleValue]), app) forKey:@"items"];
    BOOL saved = LMRecentWrite(state);
    close(lock);
    return saved;
}
