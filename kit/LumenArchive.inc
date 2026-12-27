// SPDX-License-Identifier: LGPL-2.1-or-later
// Implementation of LumenArchive using libarchive. Import in at most one
// compilation unit per executable and link with -larchive.
#pragma once
#import "LumenArchive.h"
#include <archive.h>
#include <archive_entry.h>
#include <dirent.h>
#include <errno.h>
#include <fcntl.h>
#include <langinfo.h>
#include <limits.h>
#include <locale.h>
#include <pthread.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>
#include <sys/statvfs.h>
#include <sys/syscall.h>
#include <sys/time.h>
#include <unistd.h>

#ifndef RENAME_NOREPLACE
#define RENAME_NOREPLACE (1U << 0)
#endif

static const NSUInteger kLMArchiveMaxIndexedEntries = 200000;
static const NSUInteger kLMArchiveCacheCapacity = 16;

static pthread_mutex_t lmArchiveCacheMutex = PTHREAD_MUTEX_INITIALIZER;
static NSMutableDictionary *lmArchiveIndexCache = nil;
static NSMutableArray *lmArchiveIndexLRU = nil;
static pthread_once_t lmArchiveUTF8LocaleOnce = PTHREAD_ONCE_INIT;
static locale_t lmArchiveUTF8Locale = (locale_t)0;

static void lmArchiveInitUTF8Locale(void) {
    lmArchiveUTF8Locale = newlocale(LC_CTYPE_MASK, "C.UTF-8", (locale_t)0);
    if (!lmArchiveUTF8Locale) {
        lmArchiveUTF8Locale = newlocale(LC_CTYPE_MASK, "en_US.UTF-8", (locale_t)0);
    }
}

typedef struct {
    locale_t previous;
    BOOL switched;
} LMArchiveLocaleGuard;

static inline LMArchiveLocaleGuard lmArchiveEnterUTF8Locale(void) {
    LMArchiveLocaleGuard g = { (locale_t)0, NO };
    const char *cs = nl_langinfo(CODESET);
    if (cs && (strcmp(cs, "UTF-8") == 0 || strcmp(cs, "utf8") == 0)) return g;
    pthread_once(&lmArchiveUTF8LocaleOnce, lmArchiveInitUTF8Locale);
    if (lmArchiveUTF8Locale) {
        g.previous = uselocale(lmArchiveUTF8Locale);
        g.switched = (g.previous != (locale_t)0);
    }
    return g;
}

static inline void lmArchiveLeaveUTF8Locale(LMArchiveLocaleGuard g) {
    if (g.switched) uselocale(g.previous);
}

static inline BOOL lmArchivePublishNoReplace(NSString *fromPath, NSString *toPath) {
    const char *fromC = [fromPath fileSystemRepresentation];
    const char *toC = [toPath fileSystemRepresentation];
    if (!fromC || !toC) {
        errno = EINVAL;
        return NO;
    }
#ifdef SYS_renameat2
    if (syscall(SYS_renameat2, AT_FDCWD, fromC, AT_FDCWD, toC, RENAME_NOREPLACE) == 0) {
        return YES;
    }
    if (errno != ENOSYS && errno != EINVAL) {
        return NO;
    }
#endif
    struct stat st;
    if (lstat(toC, &st) == 0) {
        errno = EEXIST;
        return NO;
    }
    return rename(fromC, toC) == 0;
}

static inline NSString *lmArchiveFileStamp(NSString *path) {
    if (![path isKindOfClass:[NSString class]] || ![path isAbsolutePath]) return nil;
    struct stat st;
    const char *cpath = [path fileSystemRepresentation];
    if (!cpath || lstat(cpath, &st) != 0 || !S_ISREG(st.st_mode)) return nil;
    return [NSString stringWithFormat:@"%llu:%llu:%lld:%ld:%ld",
            (unsigned long long)st.st_dev,
            (unsigned long long)st.st_ino,
            (long long)st.st_size,
            (long)st.st_mtim.tv_sec,
            (long)st.st_mtim.tv_nsec];
}

static inline BOOL lmArchiveErrorIndicatesEncryption(struct archive *a, struct archive_entry *entry) {
    if (entry && archive_entry_is_encrypted(entry)) return YES;
    if (a && archive_read_has_encrypted_entries(a) > 0) return YES;
    const char *msg = a ? archive_error_string(a) : NULL;
    if (msg && msg[0]) {
        NSString *lower = [[NSString stringWithUTF8String:msg] lowercaseString];
        if ([lower rangeOfString:@"encrypt"].location != NSNotFound ||
            [lower rangeOfString:@"passphrase"].location != NSNotFound ||
            [lower rangeOfString:@"password"].location != NSNotFound) {
            return YES;
        }
    }
    return NO;
}

static inline NSString *lmArchiveReadableError(struct archive *a, struct archive_entry *entry, NSString *fallback) {
    if (lmArchiveErrorIndicatesEncryption(a, entry)) {
        return @"This archive is password-protected.";
    }
    return fallback ?: @"This archive is damaged or cannot be read.";
}

static inline NSString *lmArchiveEntryRawPathname(struct archive_entry *entry) {
    if (!entry) return nil;
    const char *utf8 = archive_entry_pathname_utf8(entry);
    if (utf8 && utf8[0]) {
        NSString *s = [NSString stringWithUTF8String:utf8];
        if (s) return s;
    }
    const char *raw = archive_entry_pathname(entry);
    if (!raw || !raw[0]) return nil;
    NSString *s = [NSString stringWithUTF8String:raw];
    if (!s) {
        s = [[[NSString alloc] initWithBytes:raw length:strlen(raw) encoding:NSISOLatin1StringEncoding] autorelease];
    }
    return s;
}

static inline NSString *lmArchiveEntryRawHardlink(struct archive_entry *entry) {
    if (!entry) return nil;
    const char *utf8 = archive_entry_hardlink_utf8(entry);
    if (utf8 && utf8[0]) {
        NSString *s = [NSString stringWithUTF8String:utf8];
        if (s) return s;
    }
    const char *raw = archive_entry_hardlink(entry);
    if (!raw || !raw[0]) return nil;
    NSString *s = [NSString stringWithUTF8String:raw];
    if (!s) {
        s = [[[NSString alloc] initWithBytes:raw length:strlen(raw) encoding:NSISOLatin1StringEncoding] autorelease];
    }
    return s;
}

// Normalizes an archive entry path to a clean forward-slash relative path.
// Sets *outUnsafe = YES on absolute paths, Windows drive letters, NUL/control
// escapes or ".." traversal components. Sets *outIsRoot = YES for "." / "./".
static inline NSString *lmArchiveCleanRelativePath(NSString *rawPath,
                                                   BOOL convertBackslashes,
                                                   BOOL *outTrailingSlash,
                                                   BOOL *outIsRoot,
                                                   BOOL *outUnsafe) {
    if (outTrailingSlash) *outTrailingSlash = NO;
    if (outIsRoot) *outIsRoot = NO;
    if (outUnsafe) *outUnsafe = NO;
    if (![rawPath isKindOfClass:[NSString class]] || ![rawPath length]) {
        if (outIsRoot) *outIsRoot = YES;
        return nil;
    }

    NSString *work = convertBackslashes
        ? [rawPath stringByReplacingOccurrencesOfString:@"\\" withString:@"/"]
        : rawPath;

    // No disk takes a path this long, and one of ten thousand folders would
    // use up the memory on its own.
    if ([work lengthOfBytesUsingEncoding:NSUTF8StringEncoding] >= PATH_MAX) {
        if (outUnsafe) *outUnsafe = YES;
        return nil;
    }
    if ([work characterAtIndex:0] == '/') {
        if (outUnsafe) *outUnsafe = YES;
        return nil;
    }
    if ([work length] >= 2) {
        unichar c0 = [work characterAtIndex:0];
        unichar c1 = [work characterAtIndex:1];
        if (((c0 >= 'A' && c0 <= 'Z') || (c0 >= 'a' && c0 <= 'z')) && c1 == ':') {
            if (outUnsafe) *outUnsafe = YES;
            return nil;
        }
    }
    if ([work hasSuffix:@"/"]) {
        if (outTrailingSlash) *outTrailingSlash = YES;
    }

    NSArray *parts = [work componentsSeparatedByString:@"/"];
    NSMutableArray *clean = [NSMutableArray arrayWithCapacity:[parts count]];
    for (NSString *part in parts) {
        if (![part length] || [part isEqualToString:@"."]) continue;
        if ([part isEqualToString:@".."] || [part isEqualToString:LMArchiveVirtualMarker]) {
            if (outUnsafe) *outUnsafe = YES;
            return nil;
        }
        [clean addObject:part];
    }
    if (![clean count]) {
        if (outIsRoot) *outIsRoot = YES;
        return nil;
    }
    return [clean componentsJoinedByString:@"/"];
}

static inline struct archive *lmArchiveOpenStructuredReader(NSString *path) {
    const char *cpath = [path fileSystemRepresentation];
    if (!cpath) return NULL;
    struct archive *a = archive_read_new();
    if (!a) return NULL;
    archive_read_support_format_all(a);
    archive_read_support_filter_all(a);
    if (archive_read_open_filename(a, cpath, 65536) != ARCHIVE_OK) {
        archive_read_free(a);
        return NULL;
    }
    return a;
}

static inline struct archive *lmArchiveOpenRawStreamReader(NSString *path) {
    const char *cpath = [path fileSystemRepresentation];
    if (!cpath) return NULL;
    struct archive *a = archive_read_new();
    if (!a) return NULL;
    archive_read_support_format_raw(a);
    archive_read_support_filter_all(a);
    if (archive_read_open_filename(a, cpath, 65536) != ARCHIVE_OK) {
        archive_read_free(a);
        return NULL;
    }
    return a;
}

static inline BOOL lmArchiveRawReaderHasCompressionFilter(struct archive *a) {
    if (!a) return NO;
    int count = archive_filter_count(a);
    int i;
    for (i = 0; i < count; i++) {
        int code = archive_filter_code(a, i);
        if (code != ARCHIVE_FILTER_NONE) return YES;
    }
    return NO;
}

@implementation LMArchiveEntry

- (void)dealloc {
    [archivePath release];
    [innerPath release];
    [parentInnerPath release];
    [name release];
    [super dealloc];
}

- (NSString *)archivePath { return archivePath; }
- (NSString *)innerPath { return innerPath; }
- (NSString *)parentInnerPath { return parentInnerPath; }
- (NSString *)name { return name; }
- (NSString *)virtualPath { return LMArchiveVirtualPath(archivePath, innerPath); }
- (BOOL)isDirectory { return directory; }
- (BOOL)isSynthesized { return synthesized; }
- (BOOL)isEncrypted { return encrypted; }
- (unsigned long long)uncompressedSize { return directory ? 0ULL : uncompressedSize; }
- (NSDate *)modificationDate {
    return modificationTimestamp > 0 ? [NSDate dateWithTimeIntervalSince1970:modificationTimestamp] : nil;
}
- (unsigned long)posixPermissions { return posixPermissions; }

@end

@implementation LMArchiveIndex

- (void)dealloc {
    [archivePath release];
    [stamp release];
    [formatLabel release];
    [entriesByPath release];
    [childrenByParent release];
    [super dealloc];
}

- (NSString *)archivePath { return archivePath; }
- (LMArchiveFormat)format { return format; }
- (NSString *)formatLabel { return formatLabel ?: LMArchiveKindDescription(format); }
- (unsigned long long)totalUncompressedBytes { return totalUncompressedBytes; }
- (NSUInteger)fileCount { return fileCount; }
- (NSUInteger)folderCount { return folderCount; }
- (NSUInteger)skippedUnsafeCount { return skippedUnsafeCount; }
- (BOOL)hasEncryptedEntries { return hasEncryptedEntries; }

+ (void)invalidateCacheForPath:(NSString *)path {
    if (![path length]) return;
    NSString *clean = [path stringByStandardizingPath];
    pthread_mutex_lock(&lmArchiveCacheMutex);
    if (clean) {
        [lmArchiveIndexCache removeObjectForKey:clean];
        [lmArchiveIndexLRU removeObject:clean];
    }
    pthread_mutex_unlock(&lmArchiveCacheMutex);
}

// Call once for each new entry. Searching the list for it first took minutes
// for a folder of a hundred thousand files.
static void lmArchiveInsertChildKey(NSMutableDictionary *childrenMap, NSString *parent, NSString *childPath) {
    NSString *pKey = parent ?: @"";
    NSMutableArray *list = [childrenMap objectForKey:pKey];
    if (!list) {
        list = [NSMutableArray array];
        [childrenMap setObject:list forKey:pKey];
    }
    [list addObject:childPath];
}

static void lmArchiveEnsureAncestorDirs(NSString *archiveFile,
                                        NSString *innerPath,
                                        NSTimeInterval fallbackMtime,
                                        NSMutableDictionary *entryMap,
                                        NSMutableDictionary *childrenMap) {
    NSArray *parts = [innerPath componentsSeparatedByString:@"/"];
    if ([parts count] <= 1) return;
    NSString *accum = @"";
    NSUInteger i;
    for (i = 0; i + 1 < [parts count]; i++) {
        NSString *part = [parts objectAtIndex:i];
        NSString *parent = accum;
        accum = [accum length] ? [accum stringByAppendingFormat:@"/%@", part] : part;
        LMArchiveEntry *existing = [entryMap objectForKey:accum];
        if (!existing) {
            LMArchiveEntry *dir = [[[LMArchiveEntry alloc] init] autorelease];
            dir->archivePath = [archiveFile copy];
            dir->innerPath = [accum copy];
            dir->parentInnerPath = [parent copy];
            dir->name = [part copy];
            dir->directory = YES;
            dir->synthesized = YES;
            dir->modificationTimestamp = fallbackMtime;
            dir->posixPermissions = 0755UL;
            [entryMap setObject:dir forKey:accum];
            lmArchiveInsertChildKey(childrenMap, parent, accum);
        } else if (!existing->directory) {
            existing->directory = YES;
            existing->uncompressedSize = 0ULL;
            if (!existing->posixPermissions) existing->posixPermissions = 0755UL;
        }
    }
}

+ (instancetype)indexForArchiveAtPath:(NSString *)path error:(NSString **)outError {
    if (outError) *outError = nil;
    if (![path isKindOfClass:[NSString class]] || ![path length]) {
        if (outError) *outError = @"Archive path is missing.";
        return nil;
    }
    NSString *cleanPath = [path stringByStandardizingPath];
    if ([[NSFileManager defaultManager] fileExistsAtPath:cleanPath]) {
        cleanPath = [cleanPath stringByResolvingSymlinksInPath];
    }
    NSString *currentStamp = lmArchiveFileStamp(cleanPath);
    if (!currentStamp) {
        if (outError) *outError = @"Archive file was not found.";
        return nil;
    }

    pthread_mutex_lock(&lmArchiveCacheMutex);
    LMArchiveIndex *cached = [[lmArchiveIndexCache objectForKey:cleanPath] retain];
    if (cached && [cached->stamp isEqualToString:currentStamp]) {
        [lmArchiveIndexLRU removeObject:cleanPath];
        [lmArchiveIndexLRU addObject:cleanPath];
        pthread_mutex_unlock(&lmArchiveCacheMutex);
        return [cached autorelease];
    }
    [cached release];
    pthread_mutex_unlock(&lmArchiveCacheMutex);

    struct stat archiveStat;
    memset(&archiveStat, 0, sizeof(archiveStat));
    lstat([cleanPath fileSystemRepresentation], &archiveStat);
    NSTimeInterval archiveMtime = (NSTimeInterval)archiveStat.st_mtim.tv_sec +
                                  (NSTimeInterval)archiveStat.st_mtim.tv_nsec * 1e-9;

    LMArchiveLocaleGuard locGuard = lmArchiveEnterUTF8Locale();
    LMArchiveFormat detectedFmt = LMArchiveFormatForFilename(cleanPath);
    BOOL convertBackslashes = (detectedFmt == LMArchiveFormatZIP ||
                               detectedFmt == LMArchiveFormat7z ||
                               detectedFmt == LMArchiveFormatRAR);

    NSMutableDictionary *entryMap = [NSMutableDictionary dictionary];
    NSMutableDictionary *childrenMap = [NSMutableDictionary dictionary];
    unsigned long long totalBytes = 0ULL;
    NSUInteger skippedUnsafe = 0;
    BOOL sawEncrypted = NO;
    BOOL usedRawStream = NO;

    struct archive *a = lmArchiveOpenStructuredReader(cleanPath);
    struct archive_entry *ae = NULL;
    int firstRc = a ? archive_read_next_header(a, &ae) : ARCHIVE_FATAL;

    if ((!a || firstRc == ARCHIVE_FATAL) && LMArchiveFormatIsSingleStream(detectedFmt)) {
        if (a) {
            archive_read_free(a);
            a = NULL;
        }
        struct archive *raw = lmArchiveOpenRawStreamReader(cleanPath);
        struct archive_entry *rawEntry = NULL;
        int rawRc = raw ? archive_read_next_header(raw, &rawEntry) : ARCHIVE_FATAL;
        if (raw && rawRc == ARCHIVE_OK && lmArchiveRawReaderHasCompressionFilter(raw)) {
            unsigned char probeBuf[32768];
            unsigned long long streamBytes = 0ULL;
            BOOL streamOK = YES;
            for (;;) {
                ssize_t nr = archive_read_data(raw, probeBuf, sizeof(probeBuf));
                if (nr > 0) {
                    streamBytes += (unsigned long long)nr;
                    if (streamBytes > 512ULL * 1024ULL * 1024ULL) break;
                } else if (nr == 0) {
                    break;
                } else {
                    streamOK = NO;
                    break;
                }
            }
            if (streamOK) {
                usedRawStream = YES;
                NSString *innerName = LMArchiveStemForFilename([cleanPath lastPathComponent]);
                if (![innerName length] || [innerName isEqualToString:[cleanPath lastPathComponent]]) {
                    innerName = [[cleanPath lastPathComponent] stringByAppendingString:@".out"];
                }
                LMArchiveEntry *single = [[[LMArchiveEntry alloc] init] autorelease];
                single->archivePath = [cleanPath copy];
                single->innerPath = [innerName copy];
                single->parentInnerPath = [@"" copy];
                single->name = [innerName copy];
                single->directory = NO;
                single->uncompressedSize = streamBytes;
                single->modificationTimestamp = archiveMtime;
                single->posixPermissions = 0644UL;
                [entryMap setObject:single forKey:innerName];
                lmArchiveInsertChildKey(childrenMap, @"", innerName);
                totalBytes = streamBytes;
            } else {
                if (outError) *outError = lmArchiveReadableError(raw, rawEntry, @"This compressed file is damaged or incomplete.");
                archive_read_free(raw);
                lmArchiveLeaveUTF8Locale(locGuard);
                return nil;
            }
            archive_read_free(raw);
        } else {
            if (outError) *outError = lmArchiveReadableError(raw, rawEntry, @"This compressed file is damaged or cannot be read.");
            if (raw) archive_read_free(raw);
            lmArchiveLeaveUTF8Locale(locGuard);
            return nil;
        }
    } else if (!a) {
        if (outError) *outError = @"This archive is damaged or cannot be read.";
        lmArchiveLeaveUTF8Locale(locGuard);
        return nil;
    } else {
        int rc = firstRc;
        NSUInteger seen = 0;
        NSAutoreleasePool *pool = [NSAutoreleasePool new];
        while (rc == ARCHIVE_OK || rc == ARCHIVE_WARN) {
            if (++seen % 256 == 0) {
                [pool release];
                pool = [NSAutoreleasePool new];
            }
            if ([entryMap count] >= kLMArchiveMaxIndexedEntries) {
                [pool release];
                archive_read_free(a);
                lmArchiveLeaveUTF8Locale(locGuard);
                if (outError) *outError = @"Archive contains too many entries to browse safely.";
                return nil;
            }
            if (archive_entry_is_encrypted(ae)) {
                sawEncrypted = YES;
            }
            NSString *rawName = lmArchiveEntryRawPathname(ae);
            BOOL trailingSlash = NO, isRoot = NO, isUnsafe = NO;
            NSString *cleanInner = lmArchiveCleanRelativePath(rawName, convertBackslashes, &trailingSlash, &isRoot, &isUnsafe);
            if (isUnsafe) {
                skippedUnsafe++;
                archive_read_data_skip(a);
                rc = archive_read_next_header(a, &ae);
                continue;
            }
            if (isRoot || ![cleanInner length]) {
                archive_read_data_skip(a);
                rc = archive_read_next_header(a, &ae);
                continue;
            }

            mode_t ftype = archive_entry_filetype(ae);
            const char *sym = archive_entry_symlink(ae);
            NSString *hard = lmArchiveEntryRawHardlink(ae);
            BOOL isDir = (ftype == AE_IFDIR) || (trailingSlash && ftype == 0 && !sym && !hard);
            BOOL isReg = (ftype == AE_IFREG) || (!trailingSlash && ftype == 0 && !sym);

            if (sym || ftype == AE_IFLNK || ftype == AE_IFCHR || ftype == AE_IFBLK ||
                ftype == AE_IFIFO || ftype == AE_IFSOCK || (!isDir && !isReg)) {
                skippedUnsafe++;
                archive_read_data_skip(a);
                rc = archive_read_next_header(a, &ae);
                continue;
            }
            if (hard) {
                BOOL hlSlash = NO, hlRoot = NO, hlUnsafe = NO;
                NSString *cleanHL = lmArchiveCleanRelativePath(hard, convertBackslashes, &hlSlash, &hlRoot, &hlUnsafe);
                if (hlUnsafe || hlRoot || ![cleanHL length]) {
                    skippedUnsafe++;
                    archive_read_data_skip(a);
                    rc = archive_read_next_header(a, &ae);
                    continue;
                }
            }

            NSTimeInterval entryMtime = archive_entry_mtime_is_set(ae)
                ? (NSTimeInterval)archive_entry_mtime(ae)
                : archiveMtime;
            unsigned long perm = (unsigned long)(archive_entry_perm(ae) & 0777);
            if (!perm) perm = isDir ? 0755UL : 0644UL;
            la_int64_t rawSz = archive_entry_size_is_set(ae) ? archive_entry_size(ae) : 0;
            unsigned long long uSize = (!isDir && rawSz > 0) ? (unsigned long long)rawSz : 0ULL;

            lmArchiveEnsureAncestorDirs(cleanPath, cleanInner, entryMtime, entryMap, childrenMap);

            NSString *parent = [cleanInner stringByDeletingLastPathComponent];
            if ([parent isEqualToString:@"."] || [parent isEqualToString:cleanInner]) parent = @"";
            NSString *baseName = [cleanInner lastPathComponent];

            LMArchiveEntry *existing = [entryMap objectForKey:cleanInner];
            if (existing) {
                if (isDir) existing->directory = YES;
                existing->synthesized = NO;
                if (archive_entry_is_encrypted(ae)) existing->encrypted = YES;
                if (entryMtime > 0) existing->modificationTimestamp = entryMtime;
                if (perm) existing->posixPermissions = perm;
                if (!existing->directory && uSize > existing->uncompressedSize) {
                    totalBytes += (uSize - existing->uncompressedSize);
                    existing->uncompressedSize = uSize;
                }
            } else {
                LMArchiveEntry *item = [[[LMArchiveEntry alloc] init] autorelease];
                item->archivePath = [cleanPath copy];
                item->innerPath = [cleanInner copy];
                item->parentInnerPath = [parent copy];
                item->name = [baseName copy];
                item->directory = isDir;
                item->synthesized = NO;
                item->encrypted = archive_entry_is_encrypted(ae) != 0;
                item->uncompressedSize = isDir ? 0ULL : uSize;
                item->modificationTimestamp = entryMtime;
                item->posixPermissions = perm;
                [entryMap setObject:item forKey:cleanInner];
                lmArchiveInsertChildKey(childrenMap, parent, cleanInner);
                if (!isDir) totalBytes += uSize;
            }

            archive_read_data_skip(a);
            rc = archive_read_next_header(a, &ae);
        }

        [pool release];

        if (archive_read_has_encrypted_entries(a) > 0) sawEncrypted = YES;
        if (rc != ARCHIVE_EOF) {
            NSString *err = lmArchiveReadableError(a, ae, @"This archive is damaged or cannot be read.");
            archive_read_free(a);
            lmArchiveLeaveUTF8Locale(locGuard);
            if (outError) *outError = err;
            return nil;
        }
        archive_read_free(a);
    }
    lmArchiveLeaveUTF8Locale(locGuard);

    // Filter __MACOSX wrapper entries from browsing whenever real payload entries exist.
    BOOL hasRealPayload = NO;
    for (NSString *k in entryMap) {
        if (!LMArchiveIsAppleDoubleWrapperPath(k)) {
            hasRealPayload = YES;
            break;
        }
    }
    if (hasRealPayload) {
        NSArray *allKeys = [[entryMap allKeys] copy];
        for (NSString *k in allKeys) {
            if (LMArchiveIsAppleDoubleWrapperPath(k)) {
                LMArchiveEntry *dropped = [entryMap objectForKey:k];
                if (dropped && !dropped->directory && totalBytes >= dropped->uncompressedSize) {
                    totalBytes -= dropped->uncompressedSize;
                }
                [childrenMap removeObjectForKey:k];    // Its parent's list skips it below.
                [entryMap removeObjectForKey:k];
            }
        }
        [allKeys release];
    }

    NSUInteger files = 0, folders = 0;
    for (NSString *k in entryMap) {
        LMArchiveEntry *e = [entryMap objectForKey:k];
        if (e->directory) folders++;
        else files++;
    }

    if (files == 0 && folders == 0 && sawEncrypted) {
        if (outError) *outError = @"This archive is password-protected.";
        return nil;
    }

    NSMutableDictionary *resolvedChildren = [NSMutableDictionary dictionaryWithCapacity:[childrenMap count]];
    for (NSString *parentKey in childrenMap) {
        NSArray *childKeys = [childrenMap objectForKey:parentKey];
        NSMutableArray *objs = [NSMutableArray arrayWithCapacity:[childKeys count]];
        for (NSString *ck in childKeys) {
            LMArchiveEntry *ce = [entryMap objectForKey:ck];
            if (ce) [objs addObject:ce];
        }
        [resolvedChildren setObject:[NSArray arrayWithArray:objs] forKey:parentKey];
    }

    LMArchiveIndex *idx = [[[LMArchiveIndex alloc] init] autorelease];
    idx->archivePath = [cleanPath copy];
    idx->stamp = [currentStamp copy];
    idx->format = detectedFmt;
    idx->formatLabel = [LMArchiveKindDescription(detectedFmt) copy];
    idx->entriesByPath = [[NSDictionary alloc] initWithDictionary:entryMap];
    idx->childrenByParent = [[NSDictionary alloc] initWithDictionary:resolvedChildren];
    idx->totalUncompressedBytes = totalBytes;
    idx->fileCount = files;
    idx->folderCount = folders;
    idx->skippedUnsafeCount = skippedUnsafe;
    idx->hasEncryptedEntries = sawEncrypted;
    idx->rawSingleStream = usedRawStream;

    pthread_mutex_lock(&lmArchiveCacheMutex);
    if (!lmArchiveIndexCache) lmArchiveIndexCache = [[NSMutableDictionary alloc] init];
    if (!lmArchiveIndexLRU) lmArchiveIndexLRU = [[NSMutableArray alloc] init];
    [lmArchiveIndexCache setObject:idx forKey:cleanPath];
    [lmArchiveIndexLRU removeObject:cleanPath];
    [lmArchiveIndexLRU addObject:cleanPath];
    while ([lmArchiveIndexLRU count] > kLMArchiveCacheCapacity) {
        NSString *oldest = [[[lmArchiveIndexLRU objectAtIndex:0] retain] autorelease];
        [lmArchiveIndexLRU removeObjectAtIndex:0];
        [lmArchiveIndexCache removeObjectForKey:oldest];
    }
    pthread_mutex_unlock(&lmArchiveCacheMutex);

    return idx;
}

- (LMArchiveEntry *)entryForInnerPath:(NSString *)innerPath {
    NSString *key = innerPath ?: @"";
    while ([key hasPrefix:@"/"]) key = [key substringFromIndex:1];
    while ([key hasSuffix:@"/"]) key = [key substringToIndex:[key length] - 1];
    if (![key length]) return nil;
    return [entriesByPath objectForKey:key];
}

- (NSArray *)entriesInDirectory:(NSString *)innerDir includeHidden:(BOOL)includeHidden {
    NSString *key = innerDir ?: @"";
    while ([key hasPrefix:@"/"]) key = [key substringFromIndex:1];
    while ([key hasSuffix:@"/"]) key = [key substringToIndex:[key length] - 1];
    NSArray *all = [childrenByParent objectForKey:key];
    if (![all count]) return [NSArray array];
    if (includeHidden) return all;
    NSMutableArray *filtered = [NSMutableArray arrayWithCapacity:[all count]];
    for (LMArchiveEntry *e in all) {
        if (![[e name] hasPrefix:@"."]) [filtered addObject:e];
    }
    return filtered;
}

- (NSArray *)topLevelPayloadEntries {
    return [childrenByParent objectForKey:@""] ?: [NSArray array];
}

- (BOOL)streamEntryAtInnerPath:(NSString *)targetInner
                    intoBuffer:(NSMutableData *)outData
                        intoFD:(int)outFD
                      maxBytes:(unsigned long long)maxBytes
                    cancelFlag:(volatile int *)cancelFlag
                         links:(int)links
                         error:(NSString **)outError {
    if (outError) *outError = nil;
    LMArchiveEntry *meta = [self entryForInnerPath:targetInner];
    if (!meta || meta->directory) {
        if (outError) *outError = @"Entry is not a regular file inside this archive.";
        return NO;
    }
    if (meta->encrypted) {
        if (outError) *outError = @"This archive is password-protected.";
        return NO;
    }
    if (maxBytes > 0 && meta->uncompressedSize > maxBytes) {
        if (outError) *outError = @"Entry is too large to preview directly. Extract it first.";
        return NO;
    }

    LMArchiveLocaleGuard locGuard = lmArchiveEnterUTF8Locale();
    struct archive *a = rawSingleStream
        ? lmArchiveOpenRawStreamReader(archivePath)
        : lmArchiveOpenStructuredReader(archivePath);
    if (!a) {
        lmArchiveLeaveUTF8Locale(locGuard);
        if (outError) *outError = @"Could not open archive.";
        return NO;
    }

    BOOL convertBackslashes = (format == LMArchiveFormatZIP ||
                               format == LMArchiveFormat7z ||
                               format == LMArchiveFormatRAR);
    struct archive_entry *ae = NULL;
    BOOL found = NO;
    NSString *failure = nil;
    unsigned char buf[65536];
    int hrc = archive_read_next_header(a, &ae);

    while (hrc == ARCHIVE_OK || hrc == ARCHIVE_WARN) {
        if (cancelFlag && *cancelFlag) {
            failure = @"Canceled";
            break;
        }
        NSString *cleanInner = nil;
        if (rawSingleStream) {
            cleanInner = meta->innerPath;
        } else {
            BOOL slash = NO, root = NO, unsafe = NO;
            cleanInner = lmArchiveCleanRelativePath(lmArchiveEntryRawPathname(ae),
                                                    convertBackslashes, &slash, &root, &unsafe);
            if (unsafe || root || ![cleanInner length]) {
                archive_read_data_skip(a);
                hrc = archive_read_next_header(a, &ae);
                continue;
            }
        }
        if (![cleanInner isEqualToString:meta->innerPath]) {
            archive_read_data_skip(a);
            hrc = archive_read_next_header(a, &ae);
            continue;
        }
        if (archive_entry_is_encrypted(ae)) {
            failure = @"This archive is password-protected.";
            break;
        }
        // A link names a file stored earlier, so a real archive needs one step.
        // Two that name each other would go round forever.
        NSString *hard = rawSingleStream ? nil : lmArchiveEntryRawHardlink(ae);
        if ([hard length]) {
            BOOL hs = NO, hr = NO, hu = NO;
            NSString *cleanHard = lmArchiveCleanRelativePath(hard, convertBackslashes, &hs, &hr, &hu);
            archive_read_free(a);
            lmArchiveLeaveUTF8Locale(locGuard);
            if (hu || hr || ![cleanHard length] || links >= 8) {
                if (outError) *outError = @"Cannot read linked archive entry.";
                return NO;
            }
            return [self streamEntryAtInnerPath:cleanHard
                                     intoBuffer:outData
                                         intoFD:outFD
                                       maxBytes:maxBytes
                                     cancelFlag:cancelFlag
                                          links:links + 1
                                          error:outError];
        }

        found = YES;
        unsigned long long total = 0ULL;
        for (;;) {
            if (cancelFlag && *cancelFlag) {
                failure = @"Canceled";
                break;
            }
            ssize_t nr = archive_read_data(a, buf, sizeof(buf));
            if (nr > 0) {
                total += (unsigned long long)nr;
                if (maxBytes > 0 && total > maxBytes) {
                    failure = @"Entry exceeds preview size limit. Extract it to open.";
                    break;
                }
                if (outData) {
                    [outData appendBytes:buf length:(NSUInteger)nr];
                }
                if (outFD >= 0) {
                    size_t off = 0;
                    while (off < (size_t)nr) {
                        ssize_t nw = write(outFD, buf + off, (size_t)nr - off);
                        if (nw < 0) {
                            if (errno == EINTR) continue;
                            failure = (errno == ENOSPC)
                                ? @"Not enough free disk space."
                                : @"Could not write preview file.";
                            break;
                        }
                        off += (size_t)nw;
                    }
                    if (failure) break;
                }
            } else if (nr == 0) {
                break;
            } else {
                failure = lmArchiveReadableError(a, ae, @"This archive entry is damaged or encrypted.");
                break;
            }
        }
        break;
    }

    archive_read_free(a);
    lmArchiveLeaveUTF8Locale(locGuard);
    if (!found && !failure) {
        failure = @"Entry was not found in this archive.";
    }
    if (failure) {
        if (outError) *outError = failure;
        return NO;
    }
    return YES;
}

- (NSData *)dataForEntryAtInnerPath:(NSString *)innerPath
                           maxBytes:(unsigned long long)maxBytes
                              error:(NSString **)outError {
    LMArchiveEntry *meta = [self entryForInnerPath:innerPath];
    NSUInteger cap = (meta && meta->uncompressedSize > 0 && meta->uncompressedSize <= 4ULL * 1024ULL * 1024ULL)
        ? (NSUInteger)meta->uncompressedSize : 4096U;
    NSMutableData *buf = [NSMutableData dataWithCapacity:cap];
    if (![self streamEntryAtInnerPath:innerPath intoBuffer:buf intoFD:-1 maxBytes:maxBytes cancelFlag:NULL links:0 error:outError]) {
        return nil;
    }
    return buf;
}

- (BOOL)extractEntryAtInnerPath:(NSString *)innerPath
                         toPath:(NSString *)destinationFile
                       maxBytes:(unsigned long long)maxBytes
                     cancelFlag:(volatile int *)cancelFlag
                          error:(NSString **)outError {
    const char *cpath = [destinationFile fileSystemRepresentation];
    if (!cpath) {
        if (outError) *outError = @"Invalid preview path.";
        return NO;
    }
    int fd = open(cpath, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0600);
    if (fd < 0) {
        if (outError) *outError = @"Could not create temporary preview file.";
        return NO;
    }
    BOOL ok = [self streamEntryAtInnerPath:innerPath intoBuffer:nil intoFD:fd maxBytes:maxBytes cancelFlag:cancelFlag links:0 error:outError];
    close(fd);
    if (!ok) {
        unlink(cpath);
        return NO;
    }
    chmod(cpath, 0400);
    return YES;
}

@end

// --- Safe staging helpers for Extraction & Creation ---

static BOOL lmArchiveEnsureSafeDirectory(NSString *stageRoot, NSString *relDir, NSString **outError) {
    if (![relDir length]) return YES;
    NSArray *parts = [relDir componentsSeparatedByString:@"/"];
    NSString *cur = stageRoot;
    for (NSString *part in parts) {
        if (![part length] || [part isEqualToString:@"."]) continue;
        if ([part isEqualToString:@".."]) {
            if (outError) *outError = @"Archive contains an unsafe path.";
            return NO;
        }
        cur = [cur stringByAppendingPathComponent:part];
        const char *cpath = [cur fileSystemRepresentation];
        if (!cpath) {
            if (outError) *outError = @"Archive contains an invalid filename.";
            return NO;
        }
        struct stat st;
        if (lstat(cpath, &st) == 0) {
            if (!S_ISDIR(st.st_mode)) {
                if (outError) *outError = @"Archive has conflicting file and folder names.";
                return NO;
            }
        } else {
            if (mkdir(cpath, 0700) != 0 && errno != EEXIST) {
                if (outError) *outError = (errno == ENOSPC)
                    ? @"Not enough free disk space to extract this archive."
                    : @"Could not create folder while extracting archive.";
                return NO;
            }
            if (lstat(cpath, &st) != 0 || !S_ISDIR(st.st_mode)) {
                if (outError) *outError = @"Archive contains an unsafe folder path.";
                return NO;
            }
        }
    }
    return YES;
}

static void lmArchiveApplyTimestamp(const char *cpath, NSTimeInterval ts) {
    if (!cpath || ts <= 0) return;
    struct timespec times[2];
    time_t sec = (time_t)ts;
    long nsec = (long)((ts - (NSTimeInterval)sec) * 1e9);
    if (nsec < 0) nsec = 0;
    if (nsec >= 1000000000L) nsec = 999999999L;
    times[0].tv_sec = sec;
    times[0].tv_nsec = nsec;
    times[1] = times[0];
    utimensat(AT_FDCWD, cpath, times, AT_SYMLINK_NOFOLLOW);
}

static BOOL lmArchiveCopyRegularFileNoFollow(const char *srcC, const char *dstC, mode_t mode, NSTimeInterval mtime, NSString **outError) {
    struct stat st;
    if (lstat(srcC, &st) != 0 || !S_ISREG(st.st_mode)) {
        if (outError) *outError = @"Archive contains an invalid internal link.";
        return NO;
    }
    int inFD = open(srcC, O_RDONLY | O_NOFOLLOW | O_CLOEXEC);
    if (inFD < 0) {
        if (outError) *outError = @"Could not read linked entry inside archive.";
        return NO;
    }
    int outFD = open(dstC, O_WRONLY | O_CREAT | O_TRUNC | O_NOFOLLOW | O_CLOEXEC, 0600);
    if (outFD < 0) {
        close(inFD);
        if (outError) *outError = @"Could not write linked entry while extracting.";
        return NO;
    }
    unsigned char buf[65536];
    BOOL ok = YES;
    for (;;) {
        ssize_t nr = read(inFD, buf, sizeof(buf));
        if (nr > 0) {
            size_t off = 0;
            while (off < (size_t)nr) {
                ssize_t nw = write(outFD, buf + off, (size_t)nr - off);
                if (nw < 0) {
                    if (errno == EINTR) continue;
                    ok = NO;
                    if (outError) *outError = (errno == ENOSPC)
                        ? @"Not enough free disk space to extract this archive."
                        : @"Could not write extracted file.";
                    break;
                }
                off += (size_t)nw;
            }
            if (!ok) break;
        } else if (nr == 0) {
            break;
        } else {
            if (errno == EINTR) continue;
            ok = NO;
            if (outError) *outError = @"Could not finish copying linked archive entry.";
            break;
        }
    }
    close(outFD);
    close(inFD);
    if (ok) {
        chmod(dstC, (mode & 0777) | 0600);
        lmArchiveApplyTimestamp(dstC, mtime);
    } else {
        unlink(dstC);
    }
    return ok;
}

static LMArchiveExtractResult lmArchiveExtractInternal(NSString *archivePath,
                                                       NSString *destinationDirectory,
                                                       NSString *filterSubtree,
                                                       NSString *explicitTargetPath,
                                                       volatile int *cancelFlag,
                                                       LMArchiveProgressFn progressFn,
                                                       void *progressContext) {
    LMArchiveExtractResult res;
    memset(&res, 0, sizeof(res));

    if (cancelFlag && *cancelFlag) {
        res.canceled = YES;
        res.errorMessage = @"Canceled";
        return res;
    }

    NSString *indexErr = nil;
    LMArchiveIndex *index = [LMArchiveIndex indexForArchiveAtPath:archivePath error:&indexErr];
    if (!index) {
        res.errorMessage = indexErr ?: @"This archive is damaged or cannot be read.";
        return res;
    }
    if (index->hasEncryptedEntries) {
        res.errorMessage = @"This archive is password-protected.";
        return res;
    }

    NSString *filterClean = filterSubtree ?: @"";
    while ([filterClean hasPrefix:@"/"]) filterClean = [filterClean substringFromIndex:1];
    while ([filterClean hasSuffix:@"/"]) filterClean = [filterClean substringToIndex:[filterClean length] - 1];
    BOOL selective = ([filterClean length] > 0);
    LMArchiveEntry *selectedRoot = selective ? [index entryForInnerPath:filterClean] : nil;
    if (selective && !selectedRoot) {
        res.errorMessage = @"Selected item was not found in this archive.";
        return res;
    }

    NSString *parentDir = [explicitTargetPath length]
        ? [explicitTargetPath stringByDeletingLastPathComponent]
        : destinationDirectory;
    if (![parentDir length]) {
        res.errorMessage = @"Destination folder is missing.";
        return res;
    }

    struct statvfs vfs;
    unsigned long long freeDiskBytes = 0ULL;
    if (statvfs([parentDir fileSystemRepresentation], &vfs) == 0) {
        freeDiskBytes = (unsigned long long)vfs.f_bavail * (unsigned long long)vfs.f_frsize;
        if (freeDiskBytes > 0 && index->totalUncompressedBytes > 0 && !selective &&
            index->totalUncompressedBytes + (4ULL * 1024ULL * 1024ULL) > freeDiskBytes) {
            res.errorMessage = @"Not enough free disk space to extract this archive.";
            return res;
        }
    }

    NSString *tmpStage = [parentDir stringByAppendingPathComponent:
        [@".lumen-archive-" stringByAppendingString:[[NSUUID UUID] UUIDString]]];
    if (mkdir([tmpStage fileSystemRepresentation], 0700) != 0) {
        res.errorMessage = @"Destination folder is not writable.";
        return res;
    }
    NSString *payloadRoot = [tmpStage stringByAppendingPathComponent:@"payload"];
    if (mkdir([payloadRoot fileSystemRepresentation], 0700) != 0) {
        [[NSFileManager defaultManager] removeItemAtPath:tmpStage error:NULL];
        res.errorMessage = @"Could not stage archive extraction.";
        return res;
    }

    unsigned long long totalGoalEntries = 0ULL;
    unsigned long long totalGoalBytes = 0ULL;
    NSString *filterPrefix = selective ? [filterClean stringByAppendingString:@"/"] : nil;
    for (NSString *k in index->entriesByPath) {
        if (selective && ![k isEqualToString:filterClean] && ![k hasPrefix:filterPrefix]) continue;
        LMArchiveEntry *e = [index->entriesByPath objectForKey:k];
        totalGoalEntries++;
        if (!e->directory) totalGoalBytes += e->uncompressedSize;
    }

    if (totalGoalEntries == 0 && index->skippedUnsafeCount > 0) {
        [[NSFileManager defaultManager] removeItemAtPath:tmpStage error:NULL];
        res.errorMessage = @"Archive contains unsupported or unsafe links.";
        return res;
    }

    LMArchiveLocaleGuard locGuard = lmArchiveEnterUTF8Locale();
    struct archive *a = index->rawSingleStream
        ? lmArchiveOpenRawStreamReader(index->archivePath)
        : lmArchiveOpenStructuredReader(index->archivePath);
    if (!a) {
        lmArchiveLeaveUTF8Locale(locGuard);
        [[NSFileManager defaultManager] removeItemAtPath:tmpStage error:NULL];
        res.errorMessage = @"Could not open archive for extraction.";
        return res;
    }

    BOOL convertBackslashes = (index->format == LMArchiveFormatZIP ||
                               index->format == LMArchiveFormat7z ||
                               index->format == LMArchiveFormatRAR);
    BOOL hasRealPayload = ([[index topLevelPayloadEntries] count] > 0);
    NSMutableArray *dirSchedule = [NSMutableArray array];
    NSMutableArray *deferredHardlinks = [NSMutableArray array];

    if (selective && selectedRoot->directory) {
        // Ensure the subtree root exists even if it had only synthesized directories.
        NSString *rootFolderName = [selectedRoot name];
        NSString *rootStage = [payloadRoot stringByAppendingPathComponent:rootFolderName];
        mkdir([rootStage fileSystemRepresentation], 0700);
        [dirSchedule addObject:[NSDictionary dictionaryWithObjectsAndKeys:
            rootStage, @"path",
            [NSNumber numberWithUnsignedLong:(selectedRoot->posixPermissions | 0700UL)], @"mode",
            [NSNumber numberWithDouble:selectedRoot->modificationTimestamp], @"mtime",
            nil]];
    }

    struct archive_entry *ae = NULL;
    int rc = archive_read_next_header(a, &ae);
    NSString *failure = nil;
    unsigned char buf[65536];
    unsigned long long doneEntries = 0ULL;
    unsigned long long doneBytes = 0ULL;

    NSUInteger seen = 0;
    NSAutoreleasePool *pool = [NSAutoreleasePool new];    // Every failure below is a constant.
    while ((rc == ARCHIVE_OK || rc == ARCHIVE_WARN) && !failure) {
        if (++seen % 256 == 0) {
            [pool release];
            pool = [NSAutoreleasePool new];
        }
        if (cancelFlag && *cancelFlag) {
            res.canceled = YES;
            failure = @"Canceled";
            break;
        }
        if (archive_entry_is_encrypted(ae)) {
            failure = @"This archive is password-protected.";
            break;
        }

        NSString *cleanInner = nil;
        if (index->rawSingleStream) {
            LMArchiveEntry *only = [[index topLevelPayloadEntries] firstObject];
            cleanInner = only ? only->innerPath : LMArchiveStemForFilename([index->archivePath lastPathComponent]);
        } else {
            BOOL slash = NO, root = NO, unsafe = NO;
            cleanInner = lmArchiveCleanRelativePath(lmArchiveEntryRawPathname(ae),
                                                    convertBackslashes, &slash, &root, &unsafe);
            if (unsafe || root || ![cleanInner length]) {
                archive_read_data_skip(a);
                rc = archive_read_next_header(a, &ae);
                continue;
            }
        }

        if (hasRealPayload && LMArchiveIsAppleDoubleWrapperPath(cleanInner)) {
            archive_read_data_skip(a);
            rc = archive_read_next_header(a, &ae);
            continue;
        }

        if (selective && ![cleanInner isEqualToString:filterClean] && ![cleanInner hasPrefix:filterPrefix]) {
            archive_read_data_skip(a);
            rc = archive_read_next_header(a, &ae);
            continue;
        }

        // Compute relative path inside payloadRoot.
        NSString *relDest = cleanInner;
        if (selective) {
            NSString *stripParent = [filterClean stringByDeletingLastPathComponent];
            if (![stripParent isEqualToString:@"."] && ![stripParent isEqualToString:filterClean] && [stripParent length]) {
                NSString *pPrefix = [stripParent stringByAppendingString:@"/"];
                if ([relDest hasPrefix:pPrefix]) relDest = [relDest substringFromIndex:[pPrefix length]];
            }
        }

        mode_t ftype = index->rawSingleStream ? AE_IFREG : archive_entry_filetype(ae);
        const char *sym = index->rawSingleStream ? NULL : archive_entry_symlink(ae);
        NSString *hard = index->rawSingleStream ? nil : lmArchiveEntryRawHardlink(ae);
        LMArchiveEntry *indexedMeta = [index entryForInnerPath:cleanInner];
        BOOL isDir = (indexedMeta && indexedMeta->directory) || (ftype == AE_IFDIR);
        BOOL isReg = !isDir && ((ftype == AE_IFREG) || (ftype == 0 && !sym));

        if (sym || ftype == AE_IFLNK || ftype == AE_IFCHR || ftype == AE_IFBLK ||
            ftype == AE_IFIFO || ftype == AE_IFSOCK || (!isDir && !isReg)) {
            archive_read_data_skip(a);
            rc = archive_read_next_header(a, &ae);
            continue;
        }

        NSTimeInterval entryMtime = (!index->rawSingleStream && archive_entry_mtime_is_set(ae))
            ? (NSTimeInterval)archive_entry_mtime(ae)
            : (indexedMeta ? indexedMeta->modificationTimestamp : 0);
        unsigned long perm = (!index->rawSingleStream)
            ? (unsigned long)(archive_entry_perm(ae) & 0777)
            : 0644UL;
        if (!perm) perm = isDir ? 0755UL : 0644UL;

        if (isDir) {
            if (!lmArchiveEnsureSafeDirectory(payloadRoot, relDest, &failure)) break;
            NSString *fullDir = [payloadRoot stringByAppendingPathComponent:relDest];
            [dirSchedule addObject:[NSDictionary dictionaryWithObjectsAndKeys:
                fullDir, @"path",
                [NSNumber numberWithUnsignedLong:(perm | 0700UL)], @"mode",
                [NSNumber numberWithDouble:entryMtime], @"mtime",
                nil]];
            doneEntries++;
            if (progressFn) progressFn(doneEntries, totalGoalEntries, doneBytes, totalGoalBytes, progressContext);
            archive_read_data_skip(a);
            rc = archive_read_next_header(a, &ae);
            continue;
        }

        NSString *relParent = [relDest stringByDeletingLastPathComponent];
        if ([relParent isEqualToString:@"."] || [relParent isEqualToString:relDest]) relParent = @"";
        if ([relParent length] && !lmArchiveEnsureSafeDirectory(payloadRoot, relParent, &failure)) break;

        NSString *fullFile = [payloadRoot stringByAppendingPathComponent:relDest];
        if ([hard length]) {
            BOOL hs = NO, hr = NO, hu = NO;
            NSString *cleanHard = lmArchiveCleanRelativePath(hard, convertBackslashes, &hs, &hr, &hu);
            if (!hu && !hr && [cleanHard length]) {
                NSString *relHard = cleanHard;
                if (selective) {
                    if (![cleanHard isEqualToString:filterClean] && ![cleanHard hasPrefix:filterPrefix]) {
                        relHard = nil;
                    } else {
                        NSString *stripParent = [filterClean stringByDeletingLastPathComponent];
                        if (![stripParent isEqualToString:@"."] && ![stripParent isEqualToString:filterClean] && [stripParent length]) {
                            NSString *pPrefix = [stripParent stringByAppendingString:@"/"];
                            if ([relHard hasPrefix:pPrefix]) relHard = [relHard substringFromIndex:[pPrefix length]];
                        }
                    }
                }
                if ([relHard length]) {
                    [deferredHardlinks addObject:[NSDictionary dictionaryWithObjectsAndKeys:
                        [payloadRoot stringByAppendingPathComponent:relHard], @"src",
                        fullFile, @"dst",
                        [NSNumber numberWithUnsignedLong:(perm | 0600UL)], @"mode",
                        [NSNumber numberWithDouble:entryMtime], @"mtime",
                        nil]];
                }
            }
            archive_read_data_skip(a);
            rc = archive_read_next_header(a, &ae);
            continue;
        }

        const char *fileC = [fullFile fileSystemRepresentation];
        int fd = fileC ? open(fileC, O_WRONLY | O_CREAT | O_TRUNC | O_NOFOLLOW | O_CLOEXEC, 0600) : -1;
        if (fd < 0) {
            failure = (errno == ENOSPC)
                ? @"Not enough free disk space to extract this archive."
                : @"Could not create extracted file.";
            break;
        }

        for (;;) {
            if (cancelFlag && *cancelFlag) {
                res.canceled = YES;
                failure = @"Canceled";
                break;
            }
            ssize_t nr = archive_read_data(a, buf, sizeof(buf));
            if (nr > 0) {
                doneBytes += (unsigned long long)nr;
                if (freeDiskBytes > 0 && doneBytes + (2ULL * 1024ULL * 1024ULL) > freeDiskBytes) {
                    failure = @"Not enough free disk space to extract this archive.";
                    break;
                }
                size_t off = 0;
                while (off < (size_t)nr) {
                    ssize_t nw = write(fd, buf + off, (size_t)nr - off);
                    if (nw < 0) {
                        if (errno == EINTR) continue;
                        failure = (errno == ENOSPC)
                            ? @"Not enough free disk space to extract this archive."
                            : @"Could not write extracted file.";
                        break;
                    }
                    off += (size_t)nw;
                }
                if (failure) break;
                if (progressFn) progressFn(doneEntries, totalGoalEntries, doneBytes, totalGoalBytes, progressContext);
            } else if (nr == 0) {
                break;
            } else {
                failure = lmArchiveReadableError(a, ae, @"This archive entry is damaged or incomplete.");
                break;
            }
        }
        close(fd);
        if (failure) {
            if (fileC) unlink(fileC);
            break;
        }

        chmod(fileC, (mode_t)((perm & 0777UL) | 0600UL));
        lmArchiveApplyTimestamp(fileC, entryMtime);
        doneEntries++;
        if (progressFn) progressFn(doneEntries, totalGoalEntries, doneBytes, totalGoalBytes, progressContext);
        rc = archive_read_next_header(a, &ae);
    }

    [pool release];

    if (!failure && rc != ARCHIVE_EOF) {
        failure = lmArchiveReadableError(a, ae, @"This archive is damaged or incomplete.");
    }
    archive_read_free(a);
    lmArchiveLeaveUTF8Locale(locGuard);

    if (!failure) {
        for (NSDictionary *hl in deferredHardlinks) {
            NSString *srcP = [hl objectForKey:@"src"];
            NSString *dstP = [hl objectForKey:@"dst"];
            mode_t mode = (mode_t)[[hl objectForKey:@"mode"] unsignedLongValue];
            NSTimeInterval mt = [[hl objectForKey:@"mtime"] doubleValue];
            if (!lmArchiveCopyRegularFileNoFollow([srcP fileSystemRepresentation],
                                                  [dstP fileSystemRepresentation],
                                                  mode, mt, &failure)) {
                break;
            }
            doneEntries++;
        }
    }

    // Apply directory modes & mtimes deepest-last so child population never hits 0500 parents.
    if (!failure) {
        NSInteger i;
        for (i = (NSInteger)[dirSchedule count] - 1; i >= 0; i--) {
            NSDictionary *d = [dirSchedule objectAtIndex:(NSUInteger)i];
            const char *dc = [[d objectForKey:@"path"] fileSystemRepresentation];
            if (dc) {
                chmod(dc, (mode_t)([[d objectForKey:@"mode"] unsignedLongValue] & 0777UL));
                lmArchiveApplyTimestamp(dc, [[d objectForKey:@"mtime"] doubleValue]);
            }
        }
    }

    NSFileManager *fm = [NSFileManager defaultManager];
    if (failure) {
        [fm removeItemAtPath:tmpStage error:NULL];
        res.errorMessage = failure;
        return res;
    }

    // Determine single atomic object to publish!
    NSArray *topItems = [fm contentsOfDirectoryAtPath:payloadRoot error:NULL] ?: [NSArray array];
    NSString *stageSource = nil;
    NSString *finalTarget = nil;

    if (selective) {
        NSString *itemName = [selectedRoot name];
        stageSource = [payloadRoot stringByAppendingPathComponent:itemName];
        if (![fm fileExistsAtPath:stageSource] && [topItems count] == 1) {
            stageSource = [payloadRoot stringByAppendingPathComponent:[topItems objectAtIndex:0]];
        }
        finalTarget = [explicitTargetPath length]
            ? explicitTargetPath
            : [destinationDirectory stringByAppendingPathComponent:itemName];
    } else if ([topItems count] == 1) {
        NSString *singleName = [topItems objectAtIndex:0];
        stageSource = [payloadRoot stringByAppendingPathComponent:singleName];
        finalTarget = [explicitTargetPath length]
            ? explicitTargetPath
            : [destinationDirectory stringByAppendingPathComponent:singleName];
    } else {
        // Empty archive or 2+ top-level items: publish payloadRoot itself as <ArchiveStem>/!
        stageSource = payloadRoot;
        NSString *stem = LMArchiveStemForFilename([index->archivePath lastPathComponent]);
        if (![stem length] || [stem isEqualToString:@"."] || [stem isEqualToString:@".."]) {
            stem = @"Extracted Archive";
        }
        finalTarget = [explicitTargetPath length]
            ? explicitTargetPath
            : [destinationDirectory stringByAppendingPathComponent:stem];
    }

    if (!lmArchivePublishNoReplace(stageSource, finalTarget)) {
        int errCode = errno;
        [fm removeItemAtPath:tmpStage error:NULL];
        if (errCode == EEXIST) {
            res.collision = YES;
            res.collidingPath = [[finalTarget copy] autorelease];
            res.errorMessage = @"Name already in use";
        } else {
            res.errorMessage = @"Could not publish extracted files into destination folder.";
        }
        return res;
    }

    [fm removeItemAtPath:tmpStage error:NULL];
    res.ok = YES;
    res.publishedPath = [[finalTarget copy] autorelease];
    res.extractedEntries = doneEntries;
    res.extractedBytes = doneBytes;
    return res;
}

LMArchiveExtractResult LMArchiveExtractAll(NSString *archivePath,
                                           NSString *destinationDirectory,
                                           NSString *explicitTargetPath,
                                           volatile int *cancelFlag,
                                           LMArchiveProgressFn progressFn,
                                           void *progressContext) {
    return lmArchiveExtractInternal(archivePath, destinationDirectory, nil, explicitTargetPath,
                                    cancelFlag, progressFn, progressContext);
}

LMArchiveExtractResult LMArchiveExtractSubtree(NSString *archivePath,
                                               NSString *innerPath,
                                               NSString *destinationPath,
                                               volatile int *cancelFlag,
                                               LMArchiveProgressFn progressFn,
                                               void *progressContext) {
    if (![innerPath length] || ![destinationPath length]) {
        LMArchiveExtractResult r;
        memset(&r, 0, sizeof(r));
        r.errorMessage = @"Missing archive entry or destination path.";
        return r;
    }
    return lmArchiveExtractInternal(archivePath,
                                    [destinationPath stringByDeletingLastPathComponent],
                                    innerPath,
                                    destinationPath,
                                    cancelFlag,
                                    progressFn,
                                    progressContext);
}

// --- Streaming Archive Creation ---

@interface LMArchiveWriteItem : NSObject {
@public
    NSString *diskPath;
    NSString *archiveRelPath;
    BOOL directory;
    unsigned long long size;
    mode_t mode;
    time_t mtimeSec;
    long mtimeNsec;
}
@end

@implementation LMArchiveWriteItem
- (void)dealloc {
    [diskPath release];
    [archiveRelPath release];
    [super dealloc];
}
@end

static BOOL lmArchiveCollectSourceTree(NSString *diskPath,
                                       NSString *relPath,
                                       NSString *skipRealTarget,
                                       NSMutableArray *items,
                                       unsigned long long *ioTotalBytes,
                                       NSString **outError) {
    const char *cpath = [diskPath fileSystemRepresentation];
    if (!cpath) {
        if (outError) *outError = @"Invalid source path.";
        return NO;
    }
    if (skipRealTarget && [[diskPath stringByStandardizingPath] isEqualToString:skipRealTarget]) {
        return YES;
    }
    struct stat st;
    if (lstat(cpath, &st) != 0) {
        if (outError) *outError = [NSString stringWithFormat:@"Cannot read “%@”.", [diskPath lastPathComponent]];
        return NO;
    }
    // Skip symbolic links and special device/socket/FIFO nodes safely.
    if (S_ISLNK(st.st_mode) || (!S_ISREG(st.st_mode) && !S_ISDIR(st.st_mode))) {
        return YES;
    }

    BOOL isDir = S_ISDIR(st.st_mode);
    LMArchiveWriteItem *rec = [[[LMArchiveWriteItem alloc] init] autorelease];
    rec->diskPath = [diskPath copy];
    rec->archiveRelPath = [relPath copy];
    rec->directory = isDir;
    rec->size = (!isDir && st.st_size > 0) ? (unsigned long long)st.st_size : 0ULL;
    rec->mode = st.st_mode & 0777;
    if (!rec->mode) rec->mode = isDir ? 0755 : 0644;
    rec->mtimeSec = st.st_mtim.tv_sec;
    rec->mtimeNsec = st.st_mtim.tv_nsec;
    [items addObject:rec];
    if (!isDir && ioTotalBytes) *ioTotalBytes += rec->size;

    if (!isDir) return YES;

    DIR *dir = opendir(cpath);
    if (!dir) {
        if (outError) *outError = [NSString stringWithFormat:@"Cannot read folder “%@”.", [diskPath lastPathComponent]];
        return NO;
    }
    NSMutableArray *childNames = [NSMutableArray array];
    NSFileManager *fm = [NSFileManager defaultManager];
    struct dirent *ent;
    while ((ent = readdir(dir)) != NULL) {
        if (strcmp(ent->d_name, ".") == 0 || strcmp(ent->d_name, "..") == 0) continue;
        if (strncmp(ent->d_name, ".lumen-archive-", 15) == 0 ||
            strncmp(ent->d_name, ".lumen-transfer-", 16) == 0) {
            continue;
        }
        NSString *name = [fm stringWithFileSystemRepresentation:ent->d_name length:strlen(ent->d_name)];
        if ([name length]) [childNames addObject:name];
    }
    closedir(dir);
    [childNames sortUsingSelector:@selector(caseInsensitiveCompare:)];

    for (NSString *child in childNames) {
        NSString *childDisk = [diskPath stringByAppendingPathComponent:child];
        NSString *childRel = [relPath stringByAppendingFormat:@"/%@", child];
        if (!lmArchiveCollectSourceTree(childDisk, childRel, skipRealTarget, items, ioTotalBytes, outError)) {
            return NO;
        }
    }
    return YES;
}

static BOOL lmArchiveConfigureWriterFormat(struct archive *a, LMArchiveFormat format) {
    switch (format) {
        case LMArchiveFormatZIP:
            if (archive_write_set_format_zip(a) != ARCHIVE_OK) return NO;
            archive_write_set_options(a, "zip:compression=deflate,hdrcharset=UTF-8");
            return YES;
        case LMArchiveFormatTarGz:
            return archive_write_set_format_pax_restricted(a) == ARCHIVE_OK &&
                   archive_write_add_filter_gzip(a) == ARCHIVE_OK;
        case LMArchiveFormatTarXz:
            return archive_write_set_format_pax_restricted(a) == ARCHIVE_OK &&
                   archive_write_add_filter_xz(a) == ARCHIVE_OK;
        case LMArchiveFormatTarZst:
            return archive_write_set_format_pax_restricted(a) == ARCHIVE_OK &&
                   archive_write_add_filter_zstd(a) == ARCHIVE_OK;
        case LMArchiveFormatTarBz2:
            return archive_write_set_format_pax_restricted(a) == ARCHIVE_OK &&
                   archive_write_add_filter_bzip2(a) == ARCHIVE_OK;
        case LMArchiveFormatTar:
            return archive_write_set_format_pax_restricted(a) == ARCHIVE_OK &&
                   archive_write_add_filter_none(a) == ARCHIVE_OK;
        case LMArchiveFormat7z:
            if (archive_write_set_format_7zip(a) != ARCHIVE_OK) return NO;
            return YES;
        default:
            return NO;
    }
}

NSString *LMArchiveCreate(NSArray *sourcePaths,
                          NSString *destinationArchivePath,
                          LMArchiveFormat format,
                          volatile int *cancelFlag,
                          LMArchiveProgressFn progressFn,
                          void *progressContext,
                          BOOL *outCollision) {
    if (outCollision) *outCollision = NO;
    if (cancelFlag && *cancelFlag) return @"Canceled";
    if (![sourcePaths isKindOfClass:[NSArray class]] || ![sourcePaths count]) {
        return @"Select at least one file or folder to archive.";
    }
    if (![destinationArchivePath isKindOfClass:[NSString class]] || ![destinationArchivePath isAbsolutePath]) {
        return @"Archive destination path is invalid.";
    }
    if (!LMArchiveFormatCanWrite(format)) {
        return @"Unsupported archive format.";
    }

    NSString *destClean = [destinationArchivePath stringByStandardizingPath];
    NSString *parentDir = [destClean stringByDeletingLastPathComponent];
    struct stat existingSt;
    if (lstat([destClean fileSystemRepresentation], &existingSt) == 0) {
        if (outCollision) *outCollision = YES;
        return @"Name already in use";
    }

    NSMutableArray *allItems = [NSMutableArray array];
    NSMutableSet *usedTopNames = [NSMutableSet set];
    unsigned long long totalBytes = 0ULL;
    NSString *collectErr = nil;

    for (id rawSrc in sourcePaths) {
        if (![rawSrc isKindOfClass:[NSString class]] || ![(NSString *)rawSrc length]) continue;
        NSString *srcPath = [(NSString *)rawSrc stringByStandardizingPath];
        NSString *baseName = [srcPath lastPathComponent];
        if (![baseName length] || [baseName isEqualToString:@"/"]) continue;
        NSString *uniqueTop = baseName;
        if ([usedTopNames containsObject:uniqueTop]) {
            NSString *ext = [baseName pathExtension];
            NSString *stem = [ext length] ? [baseName stringByDeletingPathExtension] : baseName;
            NSUInteger n;
            for (n = 2; n < 1000; n++) {
                NSString *cand = [ext length]
                    ? [NSString stringWithFormat:@"%@ (%lu).%@", stem, (unsigned long)n, ext]
                    : [NSString stringWithFormat:@"%@ (%lu)", stem, (unsigned long)n];
                if (![usedTopNames containsObject:cand]) {
                    uniqueTop = cand;
                    break;
                }
            }
        }
        [usedTopNames addObject:uniqueTop];
        if (!lmArchiveCollectSourceTree(srcPath, uniqueTop, destClean, allItems, &totalBytes, &collectErr)) {
            return collectErr ?: @"Cannot read selected files.";
        }
    }

    if (![allItems count]) {
        return @"No readable files or folders to archive.";
    }

    NSString *tmpStage = [parentDir stringByAppendingPathComponent:
        [@".lumen-archive-" stringByAppendingString:[[NSUUID UUID] UUIDString]]];
    if (mkdir([tmpStage fileSystemRepresentation], 0700) != 0) {
        return @"Destination folder is not writable.";
    }
    NSString *stageFile = [tmpStage stringByAppendingPathComponent:@"archive.part"];
    const char *stageC = [stageFile fileSystemRepresentation];
    int outFD = stageC ? open(stageC, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0644) : -1;
    if (outFD < 0) {
        [[NSFileManager defaultManager] removeItemAtPath:tmpStage error:NULL];
        return @"Could not create archive in destination folder.";
    }

    LMArchiveLocaleGuard locGuard = lmArchiveEnterUTF8Locale();
    struct archive *a = archive_write_new();
    if (!a || !lmArchiveConfigureWriterFormat(a, format) || archive_write_open_fd(a, outFD) != ARCHIVE_OK) {
        if (a) archive_write_free(a);
        lmArchiveLeaveUTF8Locale(locGuard);
        close(outFD);
        [[NSFileManager defaultManager] removeItemAtPath:tmpStage error:NULL];
        return @"Could not initialize archive writer.";
    }

    unsigned long long totalEntries = (unsigned long long)[allItems count];
    unsigned long long doneEntries = 0ULL;
    unsigned long long doneBytes = 0ULL;
    NSString *failure = nil;
    unsigned char buf[65536];

    for (LMArchiveWriteItem *item in allItems) {
        if (cancelFlag && *cancelFlag) {
            failure = @"Canceled";
            break;
        }
        struct archive_entry *ae = archive_entry_new();
        if (!ae) {
            failure = @"Out of memory while creating archive.";
            break;
        }
        NSString *storedPath = item->directory
            ? [item->archiveRelPath stringByAppendingString:@"/"]
            : item->archiveRelPath;
        archive_entry_set_pathname_utf8(ae, [storedPath UTF8String]);
        archive_entry_set_filetype(ae, item->directory ? AE_IFDIR : AE_IFREG);
        archive_entry_set_perm(ae, item->mode);
        archive_entry_set_mtime(ae, item->mtimeSec, item->mtimeNsec);
        archive_entry_set_size(ae, item->directory ? 0 : (la_int64_t)item->size);

        if (archive_write_header(a, ae) != ARCHIVE_OK) {
            failure = (errno == ENOSPC)
                ? @"Not enough free disk space to create archive."
                : @"Could not write archive header.";
            archive_entry_free(ae);
            break;
        }
        archive_entry_free(ae);

        if (!item->directory && item->size > 0) {
            const char *srcC = [item->diskPath fileSystemRepresentation];
            int inFD = srcC ? open(srcC, O_RDONLY | O_NOFOLLOW | O_CLOEXEC) : -1;
            if (inFD < 0) {
                failure = [NSString stringWithFormat:@"Cannot read “%@”.", [item->diskPath lastPathComponent]];
                break;
            }
            unsigned long long remaining = item->size;
            while (remaining > 0) {
                if (cancelFlag && *cancelFlag) {
                    failure = @"Canceled";
                    break;
                }
                size_t want = (remaining < sizeof(buf)) ? (size_t)remaining : sizeof(buf);
                ssize_t nr = read(inFD, buf, want);
                if (nr > 0) {
                    la_ssize_t nw = archive_write_data(a, buf, (size_t)nr);
                    if (nw != (la_ssize_t)nr) {
                        failure = (errno == ENOSPC)
                            ? @"Not enough free disk space to create archive."
                            : @"Could not write compressed data.";
                        break;
                    }
                    remaining -= (unsigned long long)nr;
                    doneBytes += (unsigned long long)nr;
                    if (progressFn) progressFn(doneEntries, totalEntries, doneBytes, totalBytes, progressContext);
                } else if (nr == 0) {
                    break;
                } else {
                    if (errno == EINTR) continue;
                    failure = [NSString stringWithFormat:@"Error reading “%@”.", [item->diskPath lastPathComponent]];
                    break;
                }
            }
            close(inFD);
            if (failure) break;
        }

        doneEntries++;
        if (progressFn) progressFn(doneEntries, totalEntries, doneBytes, totalBytes, progressContext);
    }

    if (!failure && archive_write_close(a) != ARCHIVE_OK) {
        failure = (errno == ENOSPC)
            ? @"Not enough free disk space to finish archive."
            : @"Could not finalize archive.";
    }
    archive_write_free(a);
    lmArchiveLeaveUTF8Locale(locGuard);

    if (!failure && fsync(outFD) != 0) {
        failure = @"Could not flush archive to disk.";
    }
    close(outFD);

    NSFileManager *fm = [NSFileManager defaultManager];
    if (failure) {
        [fm removeItemAtPath:tmpStage error:NULL];
        return failure;
    }

    if (!lmArchivePublishNoReplace(stageFile, destClean)) {
        int errCode = errno;
        [fm removeItemAtPath:tmpStage error:NULL];
        if (errCode == EEXIST) {
            if (outCollision) *outCollision = YES;
            return @"Name already in use";
        }
        return @"Could not save archive in destination folder.";
    }

    [LMArchiveIndex invalidateCacheForPath:destClean];
    int dirFD = open([parentDir fileSystemRepresentation], O_RDONLY | O_DIRECTORY | O_CLOEXEC);
    if (dirFD >= 0) {
        fsync(dirFD);
        close(dirFD);
    }
    [fm removeItemAtPath:tmpStage error:NULL];
    return nil;
}
