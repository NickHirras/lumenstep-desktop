// SPDX-License-Identifier: LGPL-2.1-or-later
#pragma once
#import "LumenVersions.h"
#import <GNUstepBase/NSData+GNUstepBase.h>
#include <dirent.h>
#include <errno.h>
#include <fcntl.h>
#include <string.h>
#include <sys/file.h>
#include <sys/stat.h>
#include <unistd.h>

enum { LMVersionLimit = 20, LMVersionInterval = 15 * 60 };

static BOOL LMVFail(NSString **error, NSString *message)
{
    if (error) *error = message;
    return NO;
}

static BOOL LMVString(id value)
{
    return [value isKindOfClass:[NSString class]] && [value length];
}

// GNUstep's serializer can log unsupported objects and silently substitute
// a number, even if isValidForFormat: returned YES. Reject them up front.
static BOOL LMVPropertyList(id value, NSHashTable *ancestors)
{
    BOOL dictionary = [value isKindOfClass:[NSDictionary class]];
    if (!dictionary && ![value isKindOfClass:[NSArray class]])
        return [value isKindOfClass:[NSString class]] || [value isKindOfClass:[NSNumber class]] ||
               [value isKindOfClass:[NSDate class]] || [value isKindOfClass:[NSData class]];
    if ([ancestors containsObject:value]) return NO;
    [ancestors addObject:value];
    for (id item in value) {
        if (dictionary && ![item isKindOfClass:[NSString class]]) return NO;
        if (!LMVPropertyList(dictionary ? [value objectForKey:item] : item, ancestors)) return NO;
    }
    [ancestors removeObject:value];
    return YES;
}

// A bounded filename, never a path supplied by the caller. Always compare
// the exact key inside the file too, so even a collision cannot mix objects.
static NSString *LMVName(NSString *key)
{
    return [[[key dataUsingEncoding:NSUTF8StringEncoding] md5Digest] hexadecimalRepresentation];
}

static BOOL LMVPrivate(int fd, mode_t mode)
{
    struct stat st;
    return !fstat(fd, &st) && st.st_uid == geteuid() &&
           (st.st_mode & (S_IFMT | 0777)) == mode && (S_ISDIR(mode) || st.st_nlink == 1);
}

// A fresh descriptor for every transaction. Lock the directory itself so
// replacing its index never detaches a writer from the lock.
static int LMVLock(NSString *directory, NSString *key, NSString **error)
{
    if (error) *error = nil;
    const int flags = O_DIRECTORY | O_RDONLY | O_NOFOLLOW | O_CLOEXEC;
    int fd = -1;
    if (![directory isAbsolutePath] || (key && !LMVString(key))) goto failed;
    const char *path = [directory fileSystemRepresentation];
    fd = open(path, flags);
    if (fd < 0 && errno == ENOENT) {
        NSDictionary *attrs = [NSDictionary dictionaryWithObject:[NSNumber numberWithInt:0700]
                                                         forKey:NSFilePosixPermissions];
        [[NSFileManager defaultManager] createDirectoryAtPath:directory
                                 withIntermediateDirectories:YES attributes:attrs error:NULL];
        fd = open(path, flags);
    }
    if (fd < 0 || !LMVPrivate(fd, S_IFDIR | 0700)) goto failed;
    if (key) {
        const char *name = [LMVName(key) UTF8String];
        if (mkdirat(fd, name, 0700) == 0) {
            if (fsync(fd)) goto failed;
        } else if (errno != EEXIST) goto failed;
        int object = openat(fd, name, flags);
        close(fd);
        fd = object;
        if (fd < 0 || !LMVPrivate(fd, S_IFDIR | 0700)) goto failed;
    }
    while (flock(fd, LOCK_EX)) if (errno != EINTR) goto failed;
    return fd;
failed:
    if (fd >= 0) close(fd);
    LMVFail(error, @"Cannot open private version history. Check storage and permissions.");
    return -1;
}

// Each file has a checksum to detect truncation or accidental corruption
// before parsing. A missing index is distinct from an unreadable one.
static NSDictionary *LMVRead(int dir, const char *name, NSDictionary *missing, NSString **error)
{
    int fd = openat(dir, name, O_RDONLY | O_CLOEXEC | O_NOFOLLOW | O_NONBLOCK);
    if (fd < 0 && errno == ENOENT && missing) return missing;
    NSDictionary *result = nil;
    if (fd >= 0) {
        @try {
            if (LMVPrivate(fd, S_IFREG | 0600)) {
                NSFileHandle *file = [[[NSFileHandle alloc] initWithFileDescriptor:fd
                    closeOnDealloc:NO] autorelease];
                NSData *data = [file readDataToEndOfFile];
                if ([data length] > 16) {
                    NSData *body = [data subdataWithRange:NSMakeRange(16, [data length] - 16)];
                    if (!memcmp([data bytes], [[body md5Digest] bytes], 16)) {
                        id value = [NSPropertyListSerialization propertyListWithData:body
                            options:NSPropertyListImmutable format:NULL error:NULL];
                        if ([value isKindOfClass:[NSDictionary class]]) result = value;
                    }
                }
            }
        } @catch (NSException *exception) { /* Report the read failure below. */ }
        close(fd);
    }
    if (!result) LMVFail(error, @"Cannot read version history. The stored data may be damaged.");
    return result;
}

// The directory lock makes a single staging name safe even after a crash.
// Sync the snapshot before publishing any reference to it in the index.
static BOOL LMVWrite(int dir, const char *name, NSDictionary *value, BOOL *published, NSString **error)
{
    if (published) *published = NO;
    NSData *data = nil;
    @try {
        data = [NSPropertyListSerialization dataWithPropertyList:value
            format:NSPropertyListBinaryFormat_v1_0 options:0 error:NULL];
        // Never replace history with a lossy representation.
        if (![value isEqual:[NSPropertyListSerialization propertyListWithData:data
            options:NSPropertyListImmutable format:NULL error:NULL]]) data = nil;
    } @catch (NSException *exception) { data = nil; }
    if (![data length]) return LMVFail(error, @"Cannot encode this version.");
    const char *stage = ".pending";
    unlinkat(dir, stage, 0);
    int fd = openat(dir, stage, O_CREAT | O_EXCL | O_WRONLY | O_CLOEXEC, 0600);
    BOOL ok = NO;
    if (fd >= 0) {
        NSUInteger left = [data length];
        const char *bytes = [data bytes];
        if (!fchmod(fd, 0600) && write(fd, [[data md5Digest] bytes], 16) == 16) {
            while (left) {
                ssize_t n = write(fd, bytes, left);
                if (n < 0 && errno == EINTR) continue;
                if (n <= 0) break;
                bytes += n;
                left -= n;
            }
            ok = !left && !fsync(fd);
        }
        if (close(fd)) ok = NO;
        if (ok) ok = !renameat(dir, stage, dir, name);
        if (ok) {
            if (published) *published = YES;
            ok = !fsync(dir);
        }
        if (!ok) unlinkat(dir, stage, 0);
    }
    return ok || LMVFail(error, @"Cannot save version history. Check free space and permissions.");
}

static BOOL LMVIdentifier(NSString *name)
{
    if (!LMVString(name) || [name length] != 36) return NO;
    NSUUID *uuid = [[[NSUUID alloc] initWithUUIDString:name] autorelease];
    return [[uuid UUIDString] isEqual:name];
}

static NSDictionary *LMVIndex(int dir, NSString *key, NSString **error)
{
    NSDictionary *empty = [NSDictionary dictionaryWithObjectsAndKeys:
        key, @"key", [NSArray array], @"versions", nil];
    NSDictionary *index = LMVRead(dir, "Index", empty, error);
    if (!index) return nil;
    NSArray *rows = [index objectForKey:@"versions"];
    NSDate *last = [index objectForKey:@"automatic"];
    if (![[index objectForKey:@"key"] isEqual:key] || ![rows isKindOfClass:[NSArray class]] ||
        [rows count] > LMVersionLimit || (last && ![last isKindOfClass:[NSDate class]])) goto damaged;
    for (NSDictionary *row in rows) {
        if (![row isKindOfClass:[NSDictionary class]] || !LMVIdentifier([row objectForKey:@"id"]) ||
            ![[row objectForKey:@"date"] isKindOfClass:[NSDate class]] ||
            !LMVString([row objectForKey:@"reason"])) goto damaged;
    }
    return index;
damaged:
    LMVFail(error, @"Cannot verify this version history.");
    return nil;
}

// Only collect files after their removal from the index is durable. Also
// collect snapshots left by a crash between the two atomic replacements.
static BOOL LMVCollect(int dir, NSArray *rows, NSString **error)
{
    NSArray *keep = [rows valueForKey:@"id"];
    int fd = openat(dir, ".", O_DIRECTORY | O_RDONLY | O_CLOEXEC);
    DIR *stream = fd >= 0 ? fdopendir(fd) : NULL;
    BOOL ok = NO;
    if (stream) {
        for (;;) {
            errno = 0;
            struct dirent *entry = readdir(stream);
            if (!entry) { ok = !errno; break; }
            NSString *name = [NSString stringWithUTF8String:entry->d_name];
            if (([name isEqual:@".pending"] || (LMVIdentifier(name) && ![keep containsObject:name])) &&
                unlinkat(dir, entry->d_name, 0)) break;
        }
        closedir(stream);
    } else if (fd >= 0) close(fd);
    return (ok && !fsync(dir)) || LMVFail(error, @"Cannot remove old versions. Check storage and permissions.");
}

@implementation LMVersions
- (instancetype)initAt:(NSString *)directory
{
    if ((self = [super init])) _directory = [directory copy];
    return self;
}

- (void)dealloc
{
    [_directory release];
    [super dealloc];
}

- (NSDate *)now { return [NSDate date]; }

- (NSArray *)versionsFor:(NSString *)key error:(NSString **)error
{
    int dir = LMVLock(_directory, key ?: @"", error);
    if (dir < 0) return nil;
    NSArray *rows = [LMVIndex(dir, key, error) objectForKey:@"versions"];
    close(dir);
    return rows;
}

- (NSDictionary *)contentsFor:(NSString *)key version:(NSString *)identifier error:(NSString **)error
{
    int dir = LMVLock(_directory, key ?: @"", error);
    if (dir < 0) return nil;
    NSArray *rows = [LMVIndex(dir, key, error) objectForKey:@"versions"];
    NSDictionary *result = nil;
    if (rows && [[rows valueForKey:@"id"] containsObject:identifier])
        result = LMVRead(dir, [identifier UTF8String], nil, error);
    else if (rows)
        LMVFail(error, @"That version is no longer available.");
    close(dir);
    return result;
}

- (BOOL)preserve:(NSDictionary *)propertyList forKey:(NSString *)key reason:(NSString *)reason
       automatic:(BOOL)automatic error:(NSString **)error
{
    if (![propertyList isKindOfClass:[NSDictionary class]] || !LMVString(reason) ||
        !LMVPropertyList(propertyList, [NSHashTable hashTableWithOptions:NSPointerFunctionsObjectPointerPersonality]))
        return LMVFail(error, @"Cannot save an invalid version.");
    int dir = LMVLock(_directory, key ?: @"", error);
    if (dir < 0) return NO;
    @try {
        NSDictionary *index = LMVIndex(dir, key, error);
        if (!index) return NO;
        NSDate *now = [self now], *last = [index objectForKey:@"automatic"];
        if (automatic && last && [now timeIntervalSinceDate:last] >= 0 &&
            [now timeIntervalSinceDate:last] < LMVersionInterval) return YES;
        NSMutableArray *rows = [NSMutableArray arrayWithArray:[index objectForKey:@"versions"]];
        NSString *head = [[rows firstObject] objectForKey:@"id"];
        if (head) {
            NSDictionary *previous = LMVRead(dir, [head UTF8String], nil, error);
            if (!previous) return NO;
            if ([previous isEqual:propertyList]) return YES;
        }

        NSString *identifier = [[NSUUID UUID] UUIDString];
        NSDictionary *row = [NSDictionary dictionaryWithObjectsAndKeys:
            identifier, @"id", now, @"date", reason, @"reason", nil];
        [rows insertObject:row atIndex:0];
        if ([rows count] > LMVersionLimit) [rows removeLastObject];
        NSMutableDictionary *next = [NSMutableDictionary dictionaryWithDictionary:index];
        [next setObject:rows forKey:@"versions"];
        if (automatic) [next setObject:now forKey:@"automatic"];
        BOOL published = NO;
        const char *name = [identifier UTF8String];
        if (!LMVWrite(dir, name, propertyList, NULL, error) ||
            !LMVWrite(dir, "Index", next, &published, error)) {
            // A failed index write must not consume space on every retry.
            // After rename the new index may already refer to this file.
            if (!published) unlinkat(dir, name, 0);
            return NO;
        }
        return LMVCollect(dir, rows, error);
    } @finally {
        close(dir);
    }
}

- (BOOL)clear:(NSString *)key error:(NSString **)error
{
    return [self clear:key matching:nil error:error];
}

- (BOOL)clear:(NSString *)key matching:(NSArray *)reviewedMetadata error:(NSString **)error
{
    int dir = LMVLock(_directory, key ?: @"", error);
    if (dir < 0) return NO;
    @try {
        NSArray *rows = [LMVIndex(dir, key, error) objectForKey:@"versions"];
        if (!rows) return NO;
        if (reviewedMetadata && ![rows isEqual:reviewedMetadata])
            return LMVFail(error, @"Version history changed. Review the versions again.");
        if ((unlinkat(dir, "Index", 0) && errno != ENOENT) || fsync(dir))
            return LMVFail(error, @"Cannot clear version history.");
        return LMVCollect(dir, [NSArray array], error);
    } @finally {
        close(dir);
    }
}

// One binding per path. A lookup never changes the binding, even if it
// comes from an older recovery draft or a different file at the same path.
- (NSString *)keyForPath:(NSString *)path fingerprint:(NSString *)stamp error:(NSString **)error
{
    if (![path isAbsolutePath] || !LMVString(stamp)) {
        LMVFail(error, @"Cannot identify this file revision.");
        return nil;
    }
    int dir = LMVLock(_directory, nil, error);
    if (dir < 0) return nil;
    NSString *name = [@"Path-" stringByAppendingString:LMVName(path)];
    NSDictionary *binding = LMVRead(dir, [name UTF8String], [NSDictionary dictionary], error);
    close(dir);
    if (!binding) return nil;
    if ([binding count] && (![[binding objectForKey:@"path"] isEqual:path] ||
        !LMVString([binding objectForKey:@"stamp"]) || !LMVString([binding objectForKey:@"key"]))) {
        LMVFail(error, @"Cannot verify this file’s version history.");
        return nil;
    }
    if ([[binding objectForKey:@"stamp"] isEqual:stamp]) return [binding objectForKey:@"key"];
    return [NSString stringWithFormat:@"file:%lu:%@:%@", (unsigned long)[path length], path, stamp];
}

- (BOOL)bindKey:(NSString *)key toPath:(NSString *)path fingerprint:(NSString *)stamp error:(NSString **)error
{
    if (![path isAbsolutePath] || !LMVString(stamp) || !LMVString(key))
        return LMVFail(error, @"Cannot identify this file revision.");
    int dir = LMVLock(_directory, nil, error);
    if (dir < 0) return NO;
    NSString *name = [@"Path-" stringByAppendingString:LMVName(path)];
    NSDictionary *binding = [NSDictionary dictionaryWithObjectsAndKeys:
        key, @"key", path, @"path", stamp, @"stamp", nil];
    NSDictionary *old = LMVRead(dir, [name UTF8String], binding, error);
    BOOL ok = old && ([[old objectForKey:@"path"] isEqual:path] ?
        LMVWrite(dir, [name UTF8String], binding, NULL, error) :
        LMVFail(error, @"Cannot verify this file’s version history."));
    close(dir);
    return ok;
}
@end
