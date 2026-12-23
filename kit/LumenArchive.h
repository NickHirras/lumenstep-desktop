// SPDX-License-Identifier: LGPL-2.1-or-later
// Archive format recognition, compound-extension stem handling, virtual browse
// path helpers, table-of-contents indexing, and safe streaming creation and
// extraction. Import LumenArchive.inc in at most one implementation file per
// executable and link -larchive there; LumenArchive.h itself is pure Foundation.
#pragma once
#import <Foundation/Foundation.h>

#define LMArchiveVirtualMarker @".lumen-archive"

typedef enum {
    LMArchiveFormatUnknown = 0,
    LMArchiveFormatZIP,
    LMArchiveFormatTarGz,
    LMArchiveFormatTarXz,
    LMArchiveFormatTarZst,
    LMArchiveFormatTarBz2,
    LMArchiveFormatTar,
    LMArchiveFormat7z,
    LMArchiveFormatRAR,
    LMArchiveFormatCPIO,
    LMArchiveFormatGzipStream,
    LMArchiveFormatXzStream,
    LMArchiveFormatBz2Stream,
    LMArchiveFormatZstStream
} LMArchiveFormat;

typedef void (*LMArchiveProgressFn)(unsigned long long completedEntries,
                                    unsigned long long totalEntries,
                                    unsigned long long completedBytes,
                                    unsigned long long totalBytes,
                                    void *context);

static inline LMArchiveFormat LMArchiveFormatForFilename(NSString *filename) {
    if (![filename isKindOfClass:[NSString class]]) return LMArchiveFormatUnknown;
    NSString *name = [[filename lastPathComponent] lowercaseString];
    if ([name length] < 3) return LMArchiveFormatUnknown;
    if ([name hasSuffix:@".tar.gz"] || [name hasSuffix:@".tgz"]) return LMArchiveFormatTarGz;
    if ([name hasSuffix:@".tar.xz"] || [name hasSuffix:@".txz"] ||
        [name hasSuffix:@".tar.lzma"] || [name hasSuffix:@".tlz"]) return LMArchiveFormatTarXz;
    if ([name hasSuffix:@".tar.zst"] || [name hasSuffix:@".tzst"]) return LMArchiveFormatTarZst;
    if ([name hasSuffix:@".tar.bz2"] || [name hasSuffix:@".tbz2"] ||
        [name hasSuffix:@".tar.bz"] || [name hasSuffix:@".tbz"]) return LMArchiveFormatTarBz2;
    if ([name hasSuffix:@".tar.z"]) return LMArchiveFormatTarGz;
    if ([name hasSuffix:@".tar"]) return LMArchiveFormatTar;
    if ([name hasSuffix:@".zip"]) return LMArchiveFormatZIP;
    if ([name hasSuffix:@".7z"]) return LMArchiveFormat7z;
    if ([name hasSuffix:@".rar"]) return LMArchiveFormatRAR;
    if ([name hasSuffix:@".cpio"]) return LMArchiveFormatCPIO;
    if ([name hasSuffix:@".gz"]) return LMArchiveFormatGzipStream;
    if ([name hasSuffix:@".xz"] || [name hasSuffix:@".lzma"]) return LMArchiveFormatXzStream;
    if ([name hasSuffix:@".bz2"] || [name hasSuffix:@".bz"]) return LMArchiveFormatBz2Stream;
    if ([name hasSuffix:@".zst"]) return LMArchiveFormatZstStream;
    return LMArchiveFormatUnknown;
}

static inline BOOL LMArchiveIsFilename(NSString *filename) {
    return LMArchiveFormatForFilename(filename) != LMArchiveFormatUnknown;
}

static inline BOOL LMArchiveFormatIsSingleStream(LMArchiveFormat format) {
    return format == LMArchiveFormatGzipStream ||
           format == LMArchiveFormatXzStream ||
           format == LMArchiveFormatBz2Stream ||
           format == LMArchiveFormatZstStream;
}

static inline BOOL LMArchiveFormatCanWrite(LMArchiveFormat format) {
    return format == LMArchiveFormatZIP ||
           format == LMArchiveFormatTarGz ||
           format == LMArchiveFormatTarXz ||
           format == LMArchiveFormatTarZst ||
           format == LMArchiveFormatTarBz2 ||
           format == LMArchiveFormatTar ||
           format == LMArchiveFormat7z;
}

static inline NSString *LMArchiveExtensionForFormat(LMArchiveFormat format) {
    switch (format) {
        case LMArchiveFormatZIP: return @"zip";
        case LMArchiveFormatTarGz: return @"tar.gz";
        case LMArchiveFormatTarXz: return @"tar.xz";
        case LMArchiveFormatTarZst: return @"tar.zst";
        case LMArchiveFormatTarBz2: return @"tar.bz2";
        case LMArchiveFormatTar: return @"tar";
        case LMArchiveFormat7z: return @"7z";
        case LMArchiveFormatRAR: return @"rar";
        case LMArchiveFormatCPIO: return @"cpio";
        case LMArchiveFormatGzipStream: return @"gz";
        case LMArchiveFormatXzStream: return @"xz";
        case LMArchiveFormatBz2Stream: return @"bz2";
        case LMArchiveFormatZstStream: return @"zst";
        default: return @"zip";
    }
}

static inline NSString *LMArchiveKindDescription(LMArchiveFormat format) {
    switch (format) {
        case LMArchiveFormatZIP: return @"ZIP archive";
        case LMArchiveFormatTarGz: return @"Gzip TAR archive";
        case LMArchiveFormatTarXz: return @"XZ TAR archive";
        case LMArchiveFormatTarZst: return @"Zstandard TAR archive";
        case LMArchiveFormatTarBz2: return @"BZip2 TAR archive";
        case LMArchiveFormatTar: return @"TAR archive";
        case LMArchiveFormat7z: return @"7-Zip archive";
        case LMArchiveFormatRAR: return @"RAR archive";
        case LMArchiveFormatCPIO: return @"CPIO archive";
        case LMArchiveFormatGzipStream: return @"Gzip archive";
        case LMArchiveFormatXzStream: return @"XZ archive";
        case LMArchiveFormatBz2Stream: return @"BZip2 archive";
        case LMArchiveFormatZstStream: return @"Zstandard archive";
        default: return @"Archive";
    }
}

// Returns the full archive suffix including its leading dot (e.g. ".tar.gz")
// when recognized, or nil when the filename has no archive suffix.
static inline NSString *LMArchiveSuffixForFilename(NSString *filename) {
    if (![filename isKindOfClass:[NSString class]]) return nil;
    NSString *base = [filename lastPathComponent];
    NSString *lower = [base lowercaseString];
    static NSString * const compound[] = {
        @".tar.lzma", @".tar.zst", @".tar.bz2", @".tar.gz", @".tar.xz", @".tar.bz", @".tar.z",
        @".tbz2", @".tzst", @".tgz", @".txz", @".tbz", @".tlz", @".cpio", @".lzma",
        @".tar", @".zip", @".rar", @".zst", @".bz2", @".7z", @".gz", @".xz", @".bz", nil
    };
    int i;
    for (i = 0; compound[i] != nil; i++) {
        NSString *suf = compound[i];
        if ([lower length] > [suf length] && [lower hasSuffix:suf]) {
            return [base substringFromIndex:[base length] - [suf length]];
        }
    }
    return nil;
}

static inline NSString *LMArchiveStemForFilename(NSString *filename) {
    if (![filename isKindOfClass:[NSString class]] || ![filename length]) return @"Archive";
    NSString *base = [filename lastPathComponent];
    NSString *suffix = LMArchiveSuffixForFilename(base);
    if (suffix && [base length] > [suffix length]) {
        NSString *stem = [base substringToIndex:[base length] - [suffix length]];
        if ([stem length] && ![stem isEqualToString:@"."]) return stem;
    }
    NSString *ext = [base pathExtension];
    if ([ext length] && [base length] > [ext length] + 1) {
        NSString *stem = [base stringByDeletingPathExtension];
        if ([stem length] && ![stem isEqualToString:@"."]) return stem;
    }
    return [base length] ? base : @"Archive";
}

// Replace or append the extension matching `format` while preserving the stem.
static inline NSString *LMArchiveApplyFormatToFilename(NSString *rawName, LMArchiveFormat format) {
    NSString *trimmed = [[rawName ?: @"" stringByTrimmingCharactersInSet:
        [NSCharacterSet whitespaceAndNewlineCharacterSet]] lastPathComponent];
    NSString *stem = [trimmed length] ? LMArchiveStemForFilename(trimmed) : @"Archive";
    if (![stem length] || [stem isEqualToString:@"."] || [stem isEqualToString:@".."]) {
        stem = @"Archive";
    }
    NSString *ext = LMArchiveExtensionForFormat(format);
    return [NSString stringWithFormat:@"%@.%@", stem, ext];
}

// Virtual browse path helpers: <realArchivePath>/.lumen-archive[/<innerPath>].
// Because <realArchivePath> is a regular file on disk, POSIX guarantees that
// no real filesystem path can collide with its virtual descendants.
static inline BOOL LMArchiveParseVirtualPath(NSString *path,
                                             NSString **outArchivePath,
                                             NSString **outInnerPath) {
    if (![path isKindOfClass:[NSString class]] || ![path length]) return NO;
    NSString *needle = @"/" LMArchiveVirtualMarker;
    NSRange r = [path rangeOfString:needle];
    if (r.location == NSNotFound || r.location == 0) return NO;
    NSUInteger end = NSMaxRange(r);
    if (end < [path length] && [path characterAtIndex:end] != '/') return NO;
    NSString *archivePath = [path substringToIndex:r.location];
    NSString *inner = (end + 1 <= [path length]) ? [path substringFromIndex:end + 1] : @"";
    while ([inner hasSuffix:@"/"]) inner = [inner substringToIndex:[inner length] - 1];
    if ([inner rangeOfString:needle].location != NSNotFound) return NO;
    if ([inner isEqualToString:@"."] || [inner isEqualToString:@".."] ||
        [inner hasPrefix:@"../"] || [inner rangeOfString:@"/../"].location != NSNotFound ||
        [inner hasSuffix:@"/.."]) {
        return NO;
    }
    if (outArchivePath) *outArchivePath = archivePath;
    if (outInnerPath) *outInnerPath = inner;
    return YES;
}

static inline BOOL LMArchiveIsVirtualPath(NSString *path) {
    return LMArchiveParseVirtualPath(path, NULL, NULL);
}

static inline NSString *LMArchiveVirtualRootPath(NSString *archivePath) {
    if (![archivePath isKindOfClass:[NSString class]] || ![archivePath length]) return nil;
    NSString *clean = [archivePath stringByStandardizingPath];
    if (![clean length]) clean = archivePath;
    return [clean stringByAppendingPathComponent:LMArchiveVirtualMarker];
}

static inline NSString *LMArchiveVirtualPath(NSString *archivePath, NSString *innerPath) {
    NSString *root = LMArchiveVirtualRootPath(archivePath);
    if (!root) return nil;
    NSString *rel = innerPath ?: @"";
    while ([rel hasPrefix:@"/"]) rel = [rel substringFromIndex:1];
    while ([rel hasSuffix:@"/"]) rel = [rel substringToIndex:[rel length] - 1];
    if (![rel length]) return root;
    return [root stringByAppendingPathComponent:rel];
}

static inline BOOL LMArchiveIsAppleDoubleWrapperPath(NSString *innerPath) {
    if (![innerPath length]) return NO;
    return [innerPath isEqualToString:@"__MACOSX"] || [innerPath hasPrefix:@"__MACOSX/"];
}

@interface LMArchiveEntry : NSObject {
@public
    NSString *archivePath;
    NSString *innerPath;
    NSString *parentInnerPath;
    NSString *name;
    BOOL directory;
    BOOL synthesized;
    BOOL encrypted;
    unsigned long long uncompressedSize;
    NSTimeInterval modificationTimestamp;
    unsigned long posixPermissions;
}
- (NSString *)archivePath;
- (NSString *)innerPath;
- (NSString *)parentInnerPath;
- (NSString *)name;
- (NSString *)virtualPath;
- (BOOL)isDirectory;
- (BOOL)isSynthesized;
- (BOOL)isEncrypted;
- (unsigned long long)uncompressedSize;
- (NSDate *)modificationDate;
- (unsigned long)posixPermissions;
@end

@interface LMArchiveIndex : NSObject {
@public
    NSString *archivePath;
    NSString *stamp;
    LMArchiveFormat format;
    NSString *formatLabel;
    NSDictionary *entriesByPath;
    NSDictionary *childrenByParent;
    unsigned long long totalUncompressedBytes;
    NSUInteger fileCount;
    NSUInteger folderCount;
    NSUInteger skippedUnsafeCount;
    BOOL hasEncryptedEntries;
    BOOL rawSingleStream;
}
+ (instancetype)indexForArchiveAtPath:(NSString *)path error:(NSString **)outError;
+ (void)invalidateCacheForPath:(NSString *)path;
- (NSString *)archivePath;
- (LMArchiveFormat)format;
- (NSString *)formatLabel;
- (unsigned long long)totalUncompressedBytes;
- (NSUInteger)fileCount;
- (NSUInteger)folderCount;
- (NSUInteger)skippedUnsafeCount;
- (BOOL)hasEncryptedEntries;
- (LMArchiveEntry *)entryForInnerPath:(NSString *)innerPath;
- (NSArray *)entriesInDirectory:(NSString *)innerDir includeHidden:(BOOL)includeHidden;
- (NSArray *)topLevelPayloadEntries;
- (NSData *)dataForEntryAtInnerPath:(NSString *)innerPath
                           maxBytes:(unsigned long long)maxBytes
                              error:(NSString **)outError;
- (BOOL)extractEntryAtInnerPath:(NSString *)innerPath
                         toPath:(NSString *)destinationFile
                       maxBytes:(unsigned long long)maxBytes
                     cancelFlag:(volatile int *)cancelFlag
                          error:(NSString **)outError;
@end

typedef struct {
    BOOL ok;
    BOOL collision;
    BOOL canceled;
    NSString *publishedPath;
    NSString *collidingPath;
    NSString *errorMessage;
    unsigned long long extractedEntries;
    unsigned long long extractedBytes;
} LMArchiveExtractResult;

#ifdef __cplusplus
extern "C" {
#endif

// Streaming archive creation into an atomic temporary file beside destinationArchivePath,
// published with RENAME_NOREPLACE (sets *outCollision = YES on EEXIST without overwriting).
NSString *LMArchiveCreate(NSArray *sourcePaths,
                          NSString *destinationArchivePath,
                          LMArchiveFormat format,
                          volatile int *cancelFlag,
                          LMArchiveProgressFn progressFn,
                          void *progressContext,
                          BOOL *outCollision);

// Smart whole-archive extraction:
// - If `explicitTargetPath` is non-nil (e.g. user accepted a Keep Both name), publishes there.
// - Otherwise inspects extracted top-level payload items: a single root file or folder
//   publishes directly into `destinationDirectory`; empty or multi-root archives wrap cleanly
//   inside `<destinationDirectory>/<ArchiveStem>`.
LMArchiveExtractResult LMArchiveExtractAll(NSString *archivePath,
                                           NSString *destinationDirectory,
                                           NSString *explicitTargetPath,
                                           volatile int *cancelFlag,
                                           LMArchiveProgressFn progressFn,
                                           void *progressContext);

// Extract a single selected entry (file or recursive directory subtree) from inside
// `archivePath` and publish it atomically at `destinationPath` via RENAME_NOREPLACE.
LMArchiveExtractResult LMArchiveExtractSubtree(NSString *archivePath,
                                               NSString *innerPath,
                                               NSString *destinationPath,
                                               volatile int *cancelFlag,
                                               LMArchiveProgressFn progressFn,
                                               void *progressContext);

#ifdef __cplusplus
}
#endif
