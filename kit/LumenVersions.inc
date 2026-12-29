// SPDX-License-Identifier: LGPL-2.1-or-later
#pragma once
#import "LumenVersions.h"
#import <GNUstepBase/NSData+GNUstepBase.h>
#include <dirent.h>
#include <errno.h>
#include <fcntl.h>
#include <math.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/file.h>
#include <sys/stat.h>
#include <unistd.h>

enum { LMVersionLimit = 20, LMVersionInterval = 15 * 60 };
static NSString *const LMVHistoryPrefix = @"history:";
static const off_t LMVMaxMetaBytes = 65536;
static const off_t LMVMaxReadBytes = 512LL * 1024 * 1024;

// Pure-C SHA-256 (FIPS 180-4) for streaming deduplication without loading
// large snapshot files into memory.
typedef struct {
    uint32_t state[8];
    uint64_t count;
    uint8_t buf[64];
} LMVSha256Ctx;

static const uint32_t lmvSha256K[64] = {
    0x428a2f98u, 0x71374491u, 0xb5c0fbcfu, 0xe9b5dba5u, 0x3956c25bu, 0x59f111f1u, 0x923f82a4u, 0xab1c5ed5u,
    0xd807aa98u, 0x12835b01u, 0x243185beu, 0x550c7dc3u, 0x72be5d74u, 0x80deb1feu, 0x9bdc06a7u, 0xc19bf174u,
    0xe49b69c1u, 0xefbe4786u, 0x0fc19dc6u, 0x240ca1ccu, 0x2de92c6fu, 0x4a7484aau, 0x5cb0a9dcu, 0x76f988dau,
    0x983e5152u, 0xa831c66du, 0xb00327c8u, 0xbf597fc7u, 0xc6e00bf3u, 0xd5a79147u, 0x06ca6351u, 0x14292967u,
    0x27b70a85u, 0x2e1b2138u, 0x4d2c6dfcu, 0x53380d13u, 0x650a7354u, 0x766a0abbu, 0x81c2c92eu, 0x92722c85u,
    0xa2bfe8a1u, 0xa81a664bu, 0xc24b8b70u, 0xc76c51a3u, 0xd192e819u, 0xd6990624u, 0xf40e3585u, 0x106aa070u,
    0x19a4c116u, 0x1e376c08u, 0x2748774cu, 0x34b0bcb5u, 0x391c0cb3u, 0x4ed8aa4au, 0x5b9cca4fu, 0x682e6ff3u,
    0x748f82eeu, 0x78a5636fu, 0x84c87814u, 0x8cc70208u, 0x90befffau, 0xa4506cebu, 0xbef9a3f7u, 0xc67178f2u
};

static inline uint32_t lmvRor32(uint32_t x, unsigned n) {
    return (x >> n) | (x << (32u - n));
}

static void LMVSha256Transform(uint32_t state[8], const uint8_t block[64]) {
    uint32_t w[64];
    for (int i = 0; i < 16; i++) {
        w[i] = ((uint32_t)block[i * 4] << 24) | ((uint32_t)block[i * 4 + 1] << 16) |
               ((uint32_t)block[i * 4 + 2] << 8) | (uint32_t)block[i * 4 + 3];
    }
    for (int i = 16; i < 64; i++) {
        uint32_t s0 = lmvRor32(w[i - 15], 7) ^ lmvRor32(w[i - 15], 18) ^ (w[i - 15] >> 3);
        uint32_t s1 = lmvRor32(w[i - 2], 17) ^ lmvRor32(w[i - 2], 19) ^ (w[i - 2] >> 10);
        w[i] = w[i - 16] + s0 + w[i - 7] + s1;
    }
    uint32_t a = state[0], b = state[1], c = state[2], d = state[3];
    uint32_t e = state[4], f = state[5], g = state[6], h = state[7];
    for (int i = 0; i < 64; i++) {
        uint32_t S1 = lmvRor32(e, 6) ^ lmvRor32(e, 11) ^ lmvRor32(e, 25);
        uint32_t ch = (e & f) ^ ((~e) & g);
        uint32_t t1 = h + S1 + ch + lmvSha256K[i] + w[i];
        uint32_t S0 = lmvRor32(a, 2) ^ lmvRor32(a, 13) ^ lmvRor32(a, 22);
        uint32_t maj = (a & b) ^ (a & c) ^ (b & c);
        uint32_t t2 = S0 + maj;
        h = g; g = f; f = e; e = d + t1;
        d = c; c = b; b = a; a = t1 + t2;
    }
    state[0] += a; state[1] += b; state[2] += c; state[3] += d;
    state[4] += e; state[5] += f; state[6] += g; state[7] += h;
}

static void LMVSha256Init(LMVSha256Ctx *ctx) {
    ctx->state[0] = 0x6a09e667u; ctx->state[1] = 0xbb67ae85u;
    ctx->state[2] = 0x3c6ef372u; ctx->state[3] = 0xa54ff53au;
    ctx->state[4] = 0x510e527fu; ctx->state[5] = 0x9b05688cu;
    ctx->state[6] = 0x1f83d9abu; ctx->state[7] = 0x5be0cd19u;
    ctx->count = 0;
}

static void LMVSha256Update(LMVSha256Ctx *ctx, const uint8_t *data, size_t len) {
    size_t idx = (size_t)(ctx->count & 63u);
    ctx->count += len;
    if (idx) {
        size_t take = 64u - idx;
        if (take > len) take = len;
        memcpy(ctx->buf + idx, data, take);
        data += take;
        len -= take;
        if (idx + take == 64u) LMVSha256Transform(ctx->state, ctx->buf);
    }
    while (len >= 64u) {
        LMVSha256Transform(ctx->state, data);
        data += 64u;
        len -= 64u;
    }
    if (len) memcpy(ctx->buf, data, len);
}

static void LMVSha256Final(LMVSha256Ctx *ctx, uint8_t out[32]) {
    uint64_t bitCount = ctx->count * 8u;
    uint8_t pad = 0x80u;
    LMVSha256Update(ctx, &pad, 1);
    uint8_t zero = 0;
    while ((ctx->count & 63u) != 56u) LMVSha256Update(ctx, &zero, 1);
    uint8_t lenBytes[8];
    for (int i = 0; i < 8; i++) lenBytes[i] = (uint8_t)(bitCount >> (56 - i * 8));
    LMVSha256Update(ctx, lenBytes, 8);
    for (int i = 0; i < 8; i++) {
        out[i * 4 + 0] = (uint8_t)(ctx->state[i] >> 24);
        out[i * 4 + 1] = (uint8_t)(ctx->state[i] >> 16);
        out[i * 4 + 2] = (uint8_t)(ctx->state[i] >> 8);
        out[i * 4 + 3] = (uint8_t)(ctx->state[i]);
    }
}

static void LMVSha256Bytes(const void *bytes, size_t len, uint8_t out[32]) {
    LMVSha256Ctx ctx;
    LMVSha256Init(&ctx);
    if (bytes && len) LMVSha256Update(&ctx, (const uint8_t *)bytes, len);
    LMVSha256Final(&ctx, out);
}

static BOOL LMVSha256FD(int fd, uint8_t out[32], uint64_t *outSize) {
    LMVSha256Ctx ctx;
    LMVSha256Init(&ctx);
    uint8_t buf[65536];
    uint64_t total = 0;
    for (;;) {
        ssize_t n = read(fd, buf, sizeof(buf));
        if (n < 0) {
            if (errno == EINTR) continue;
            return NO;
        }
        if (n == 0) break;
        LMVSha256Update(&ctx, buf, (size_t)n);
        total += (uint64_t)n;
    }
    LMVSha256Final(&ctx, out);
    if (outSize) *outSize = total;
    return YES;
}

static NSData *LMVReadFDData(int fd, off_t maxBytes) {
    struct stat st;
    if (fstat(fd, &st) || !S_ISREG(st.st_mode) || st.st_uid != geteuid()) return nil;
    if (st.st_size < 0 || (maxBytes > 0 && st.st_size > maxBytes)) return nil;
    NSMutableData *data = [NSMutableData dataWithCapacity:(NSUInteger)st.st_size];
    uint8_t buf[65536];
    off_t total = 0;
    for (;;) {
        ssize_t n = read(fd, buf, sizeof(buf));
        if (n < 0) {
            if (errno == EINTR) continue;
            return nil;
        }
        if (n == 0) break;
        total += n;
        if (maxBytes > 0 && total > maxBytes) return nil;
        [data appendBytes:buf length:(NSUInteger)n];
    }
    return data;
}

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

static NSString *LMVHomeDirectory(void)
{
    const char *home = getenv("HOME");
    return home && home[0] == '/' ? [NSString stringWithUTF8String:home] : NSHomeDirectory();
}

static NSString *LMVHistoryRoot(void)
{
    const char *env = getenv("LUMEN_HISTORY_DIR");
    NSString *root = (env && env[0])
        ? [NSString stringWithUTF8String:env]
        : [LMVHomeDirectory() stringByAppendingPathComponent:@".history"];
    return [root isAbsolutePath] ? root : nil;
}

static NSString *LMVHistorySourceRoot(void)
{
    const char *env = getenv("LUMEN_HISTORY_SOURCE");
    NSString *root = (env && env[0])
        ? [NSString stringWithUTF8String:env]
        : LMVHomeDirectory();
    return [root isAbsolutePath] ? root : nil;
}

// Reject ".", ".." and relative/directory-ending paths so lookups never traverse.
static NSArray *LMVCleanPathComponents(NSString *path)
{
    if (![path isKindOfClass:[NSString class]] || ![path isAbsolutePath]) return nil;
    NSArray *raw = [path componentsSeparatedByString:@"/"];
    NSMutableArray *clean = [NSMutableArray array];
    for (NSString *part in raw) {
        if (![part length]) continue;
        if ([part isEqual:@"."] || [part isEqual:@".."]) return nil;
        [clean addObject:part];
    }
    return clean;
}

static BOOL LMVComponentsHavePrefix(NSArray *parts, NSArray *prefix)
{
    NSUInteger pn = [prefix count];
    if ([parts count] < pn) return NO;
    for (NSUInteger i = 0; i < pn; i++) {
        if (![[parts objectAtIndex:i] isEqual:[prefix objectAtIndex:i]]) return NO;
    }
    return YES;
}

static NSArray *LMVRelativeComponents(NSString *filePath, NSString *sourceRoot, NSString *historyRoot)
{
    if (![filePath isKindOfClass:[NSString class]] || ![filePath isAbsolutePath] ||
        [filePath hasSuffix:@"/"] || !sourceRoot) return nil;
    NSArray *fileParts = LMVCleanPathComponents(filePath);
    NSArray *srcParts = LMVCleanPathComponents(sourceRoot);
    if (!fileParts || ![fileParts count] || !srcParts) return nil;
    if (historyRoot) {
        NSArray *histParts = LMVCleanPathComponents(historyRoot);
        if (histParts && LMVComponentsHavePrefix(fileParts, histParts)) return nil;
    }
    if ([fileParts count] <= [srcParts count] || !LMVComponentsHavePrefix(fileParts, srcParts)) return nil;
    return [fileParts subarrayWithRange:NSMakeRange([srcParts count], [fileParts count] - [srcParts count])];
}

static BOOL LMVValidSnapshotID(NSString *name)
{
    if (!LMVString(name) || [name length] > 64) return NO;
    if ([name isEqual:@"."] || [name isEqual:@".."]) return NO;
    for (NSUInteger i = 0; i < [name length]; i++) {
        unichar c = [name characterAtIndex:i];
        BOOL ok = (c >= 'A' && c <= 'Z') || (c >= 'a' && c <= 'z') ||
                  (c >= '0' && c <= '9') || c == '.' || c == '_' || c == '-';
        if (!ok) return NO;
    }
    return YES;
}

static BOOL LMVOwnerOnlyDir(int fd)
{
    struct stat st;
    return !fstat(fd, &st) && S_ISDIR(st.st_mode) && st.st_uid == geteuid() && (st.st_mode & 0022) == 0;
}

static BOOL LMVContainsBannedWord(NSString *value)
{
    if (![value length]) return NO;
    NSString *low = [value lowercaseString];
    static NSString *const banned[] = {
        @"btrfs", @"snapper", @"subvolume", @"ficlone", @"luks", @"qgroup", @"rclone"
    };
    for (size_t i = 0; i < sizeof(banned) / sizeof(banned[0]); i++) {
        if ([low rangeOfString:banned[i]].location != NSNotFound) return YES;
    }
    return NO;
}

static NSString *LMVTrimString(id value)
{
    if (![value isKindOfClass:[NSString class]]) return @"";
    return [(NSString *)value stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
}

static long long LMVDaysFromCivil(int y, unsigned m, unsigned d)
{
    y -= (m <= 2);
    long long era = (y >= 0 ? y : y - 399) / 400;
    unsigned yoe = (unsigned)(y - era * 400);
    unsigned doy = (153 * (m + (m > 2 ? -3 : 9)) + 2) / 5 + d - 1;
    unsigned doe = yoe * 365 + yoe / 4 - yoe / 100 + doy;
    return era * 146097LL + (long long)doe - 719468LL;
}

static NSDate *LMVParseISO8601Date(NSString *text)
{
    if (!LMVString(text)) return nil;
    const char *s = [text UTF8String];
    int year = 0, month = 0, day = 0, hour = 0, minute = 0, second = 0, consumed = 0;
    if (sscanf(s, "%4d-%2d-%2dT%2d:%2d:%2d%n", &year, &month, &day, &hour, &minute, &second, &consumed) != 6)
        return nil;
    if (month < 1 || month > 12 || day < 1 || day > 31 ||
        hour < 0 || hour > 23 || minute < 0 || minute > 59 || second < 0 || second > 60)
        return nil;
    const char *rest = s + consumed;
    double frac = 0.0;
    if (*rest == '.') {
        rest++;
        double place = 0.1;
        while (*rest >= '0' && *rest <= '9') {
            frac += (*rest - '0') * place;
            place *= 0.1;
            rest++;
        }
    }
    int offsetSeconds = 0;
    if (*rest == 'Z' || *rest == 'z') {
        rest++;
    } else if (*rest == '+' || *rest == '-') {
        int sign = (*rest == '+') ? 1 : -1;
        rest++;
        int oh = 0, om = 0, oc = 0;
        if (sscanf(rest, "%2d:%2d%n", &oh, &om, &oc) == 2 || sscanf(rest, "%2d%2d%n", &oh, &om, &oc) == 2) {
            if (oh > 23 || om > 59) return nil;
            offsetSeconds = sign * (oh * 3600 + om * 60);
            rest += oc;
        } else {
            return nil;
        }
    }
    if (*rest != '\0') return nil;
    long long days = LMVDaysFromCivil(year, (unsigned)month, (unsigned)day);
    double epoch = (double)(days * 86400LL + hour * 3600LL + minute * 60LL + second - offsetSeconds) + frac;
    return isfinite(epoch) ? [NSDate dateWithTimeIntervalSince1970:epoch] : nil;
}

static NSString *LMVFormatHistoryReason(NSDictionary *meta)
{
    NSString *source = [LMVTrimString([meta objectForKey:@"source"]) lowercaseString];
    NSString *kind = [LMVTrimString([meta objectForKey:@"kind"]) lowercaseString];
    NSString *label = LMVTrimString([meta objectForKey:@"label"]);
    NSString *driveName = LMVTrimString([meta objectForKey:@"drive_name"]);
    if ([label hasPrefix:@"File History · "])
        label = LMVTrimString([label substringFromIndex:[@"File History · " length]]);
    if (LMVContainsBannedWord(label)) label = @"";
    if (LMVContainsBannedWord(driveName)) driveName = @"";
    NSString *detail = nil;
    if ([source isEqual:@"drive"]) {
        detail = [driveName length] ? driveName : ([label length] ? label : @"Backup drive");
    } else if ([kind isEqual:@"assistant"]) {
        detail = (![label length] || [label isEqual:@"Saved automatically"]) ? @"Before Assistant edit" : label;
    } else if ([label length]) {
        detail = label;
    } else if ([kind isEqual:@"pre-restore"]) {
        detail = @"Before restore";
    } else if ([kind isEqual:@"manual"]) {
        detail = @"Saved milestone";
    } else if ([kind isEqual:@"backup"]) {
        detail = [driveName length] ? driveName : @"Backup drive";
    } else {
        detail = @"Saved automatically";
    }
    return [NSString stringWithFormat:@"File History · %@", detail];
}

static NSData *LMVEncodeTextPayload(NSDictionary *plist)
{
    NSString *text = [plist objectForKey:@"text"];
    if (![text isKindOfClass:[NSString class]]) return nil;
    NSString *eol = [plist objectForKey:@"eol"];
    NSString *encName = [plist objectForKey:@"encoding"];
    NSString *converted = text;
    if ([eol isEqual:@"CRLF"]) {
        converted = [text stringByReplacingOccurrencesOfString:@"\n" withString:@"\r\n"];
    } else if ([eol isEqual:@"CR"]) {
        converted = [text stringByReplacingOccurrencesOfString:@"\n" withString:@"\r"];
    }
    NSStringEncoding encoding = NSUTF8StringEncoding;
    const unsigned char *bom = NULL;
    size_t bomLen = 0;
    if ([encName isEqual:@"UTF-8 BOM"]) {
        encoding = NSUTF8StringEncoding;
        bom = (const unsigned char *)"\xef\xbb\xbf";
        bomLen = 3;
    } else if ([encName isEqual:@"UTF-16 LE"]) {
        encoding = NSUTF16LittleEndianStringEncoding;
        bom = (const unsigned char *)"\xff\xfe";
        bomLen = 2;
    } else if ([encName isEqual:@"UTF-16 BE"]) {
        encoding = NSUTF16BigEndianStringEncoding;
        bom = (const unsigned char *)"\xfe\xff";
        bomLen = 2;
    } else if ([encName isEqual:@"ISO-8859-1"]) {
        encoding = NSISOLatin1StringEncoding;
    } else if ([encName isEqual:@"Windows-1252"]) {
        encoding = NSWindowsCP1252StringEncoding;
    } else if ([encName isEqual:@"ASCII"]) {
        encoding = NSASCIIStringEncoding;
    }
    NSData *body = [converted dataUsingEncoding:encoding allowLossyConversion:NO];
    if (!body) return nil;
    if (!bomLen) return body;
    NSMutableData *out = [NSMutableData dataWithCapacity:bomLen + [body length]];
    [out appendBytes:bom length:bomLen];
    [out appendData:body];
    return out;
}

static NSDictionary *LMVDecodeTextData(NSData *raw, NSString **error)
{
    if (!raw) {
        LMVFail(error, @"That version is no longer available.");
        return nil;
    }
    NSUInteger len = [raw length];
    if (!len) {
        return [NSDictionary dictionaryWithObjectsAndKeys:
            @"", @"text", @"UTF-8", @"encoding", @"LF", @"eol", nil];
    }
    const unsigned char *bytes = (const unsigned char *)[raw bytes];
    NSString *encName = nil;
    NSString *decoded = nil;
    BOOL allowNul = NO;
    if (len >= 3 && bytes[0] == 0xef && bytes[1] == 0xbb && bytes[2] == 0xbf) {
        encName = @"UTF-8 BOM";
        NSData *body = [raw subdataWithRange:NSMakeRange(3, len - 3)];
        decoded = len == 3 ? @"" : [[[NSString alloc] initWithData:body encoding:NSUTF8StringEncoding] autorelease];
    } else if (len >= 2 && bytes[0] == 0xff && bytes[1] == 0xfe) {
        encName = @"UTF-16 LE";
        allowNul = YES;
        NSData *body = [raw subdataWithRange:NSMakeRange(2, len - 2)];
        decoded = len == 2 ? @"" : [[[NSString alloc] initWithData:body encoding:NSUTF16LittleEndianStringEncoding] autorelease];
    } else if (len >= 2 && bytes[0] == 0xfe && bytes[1] == 0xff) {
        encName = @"UTF-16 BE";
        allowNul = YES;
        NSData *body = [raw subdataWithRange:NSMakeRange(2, len - 2)];
        decoded = len == 2 ? @"" : [[[NSString alloc] initWithData:body encoding:NSUTF16BigEndianStringEncoding] autorelease];
    }
    if (!allowNul && memchr(bytes, 0, len) != NULL) {
        LMVFail(error, @"This version is not a text file.");
        return nil;
    }
    if (!decoded && !encName) {
        decoded = [[[NSString alloc] initWithData:raw encoding:NSUTF8StringEncoding] autorelease];
        if (decoded) encName = @"UTF-8";
    }
    if (!decoded && (!encName || [encName isEqual:@"UTF-8"])) {
        decoded = [[[NSString alloc] initWithData:raw encoding:NSWindowsCP1252StringEncoding] autorelease];
        if (decoded) encName = @"Windows-1252";
    }
    if (!decoded && (!encName || [encName isEqual:@"Windows-1252"])) {
        decoded = [[[NSString alloc] initWithData:raw encoding:NSISOLatin1StringEncoding] autorelease];
        if (decoded) encName = @"ISO-8859-1";
    }
    if (!decoded) {
        LMVFail(error, @"This version is not a text file.");
        return nil;
    }
    NSString *eol = @"LF";
    NSUInteger dlen = [decoded length];
    for (NSUInteger i = 0; i < dlen; i++) {
        unichar c = [decoded characterAtIndex:i];
        if (c == '\r') {
            eol = (i + 1 < dlen && [decoded characterAtIndex:i + 1] == '\n') ? @"CRLF" : @"CR";
            break;
        }
        if (c == '\n') {
            eol = @"LF";
            break;
        }
    }
    NSString *normalized = [[decoded stringByReplacingOccurrencesOfString:@"\r\n" withString:@"\n"]
        stringByReplacingOccurrencesOfString:@"\r" withString:@"\n"];
    return [NSDictionary dictionaryWithObjectsAndKeys:
        normalized, @"text", encName ?: @"UTF-8", @"encoding", eol, @"eol", nil];
}

// Opens <snapID>/meta.json and validates it matches snapID, then opens
// <snapID>/files/<relComponents> with O_NOFOLLOW on every path component.
static int LMVOpenSnapshotLeaf(int rootFD, NSString *snapID, NSArray *relParts,
                               NSDictionary **outMeta, struct stat *outLeafStat)
{
    if (!LMVValidSnapshotID(snapID) || ![relParts count]) return -1;
    int snapFD = openat(rootFD, [snapID UTF8String], O_DIRECTORY | O_RDONLY | O_NOFOLLOW | O_CLOEXEC);
    if (snapFD < 0 || !LMVOwnerOnlyDir(snapFD)) {
        if (snapFD >= 0) close(snapFD);
        return -1;
    }
    int metaFD = openat(snapFD, "meta.json", O_RDONLY | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK);
    NSDictionary *meta = nil;
    if (metaFD >= 0) {
        NSData *metaData = LMVReadFDData(metaFD, LMVMaxMetaBytes);
        close(metaFD);
        if ([metaData length]) {
            id parsed = [NSJSONSerialization JSONObjectWithData:metaData options:0 error:NULL];
            if ([parsed isKindOfClass:[NSDictionary class]] &&
                [[parsed objectForKey:@"id"] isKindOfClass:[NSString class]] &&
                [[parsed objectForKey:@"id"] isEqual:snapID]) {
                meta = parsed;
            }
        }
    }
    if (!meta) {
        close(snapFD);
        return -1;
    }
    int curFD = openat(snapFD, "files", O_DIRECTORY | O_RDONLY | O_NOFOLLOW | O_CLOEXEC);
    close(snapFD);
    struct stat st;
    if (curFD < 0 || fstat(curFD, &st) || !S_ISDIR(st.st_mode) || st.st_uid != geteuid()) {
        if (curFD >= 0) close(curFD);
        return -1;
    }
    NSUInteger count = [relParts count];
    for (NSUInteger i = 0; i + 1 < count; i++) {
        NSString *part = [relParts objectAtIndex:i];
        int nextFD = openat(curFD, [part fileSystemRepresentation], O_DIRECTORY | O_RDONLY | O_NOFOLLOW | O_CLOEXEC);
        close(curFD);
        curFD = nextFD;
        if (curFD < 0 || fstat(curFD, &st) || !S_ISDIR(st.st_mode) || st.st_uid != geteuid()) {
            if (curFD >= 0) close(curFD);
            return -1;
        }
    }
    NSString *leaf = [relParts lastObject];
    int leafFD = openat(curFD, [leaf fileSystemRepresentation], O_RDONLY | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK);
    close(curFD);
    if (leafFD < 0 || fstat(leafFD, &st) || !S_ISREG(st.st_mode) || st.st_uid != geteuid()) {
        if (leafFD >= 0) close(leafFD);
        return -1;
    }
    if (outMeta) *outMeta = meta;
    if (outLeafStat) *outLeafStat = st;
    return leafFD;
}

static NSString *LMVBoundKeyForPath(NSString *directory, NSString *path)
{
    if (![directory isAbsolutePath] || ![path isAbsolutePath]) return nil;
    int fd = open([directory fileSystemRepresentation], O_DIRECTORY | O_RDONLY | O_NOFOLLOW | O_CLOEXEC);
    if (fd < 0) return nil;
    NSString *bound = nil;
    if (LMVPrivate(fd, S_IFDIR | 0700)) {
        while (flock(fd, LOCK_EX)) if (errno != EINTR) { close(fd); return nil; }
        NSString *name = [@"Path-" stringByAppendingString:LMVName(path)];
        NSDictionary *binding = LMVRead(fd, [name UTF8String], [NSDictionary dictionary], NULL);
        if ([binding count] && [[binding objectForKey:@"path"] isEqual:path] &&
            LMVString([binding objectForKey:@"key"])) {
            bound = [[[binding objectForKey:@"key"] copy] autorelease];
        }
    }
    close(fd);
    return bound;
}

@interface LMVCandidate : NSObject {
@public
    NSString *identifier;
    NSDate *date;
    NSString *reason;
    long long generation;
    BOOL isApp;
    uint8_t kindNamespace;
    uint64_t byteSize;
    uint8_t digest[32];
}
@end

@implementation LMVCandidate
- (void)dealloc
{
    [identifier release];
    [date release];
    [reason release];
    [super dealloc];
}
@end

static NSComparisonResult LMVCompareCandidatesOldestFirst(id aObj, id bObj, void *ctx)
{
    (void)ctx;
    LMVCandidate *a = (LMVCandidate *)aObj;
    LMVCandidate *b = (LMVCandidate *)bObj;
    NSComparisonResult dc = [a->date compare:b->date];
    if (dc != NSOrderedSame) return dc;
    if (a->generation < b->generation) return NSOrderedAscending;
    if (a->generation > b->generation) return NSOrderedDescending;
    if (a->isApp != b->isApp) return a->isApp ? NSOrderedDescending : NSOrderedAscending;
    return [a->identifier compare:b->identifier];
}

static BOOL LMVDigestForPlist(NSDictionary *plist, uint8_t *outKindNS, uint64_t *outSize, uint8_t outDigest[32])
{
    id raw = [plist objectForKey:@"data"];
    if ([raw isKindOfClass:[NSData class]]) {
        NSData *data = (NSData *)raw;
        *outKindNS = 0;
        *outSize = (uint64_t)[data length];
        LMVSha256Bytes([data bytes], [data length], outDigest);
        return YES;
    }
    if ([[plist objectForKey:@"text"] isKindOfClass:[NSString class]]) {
        NSData *encoded = LMVEncodeTextPayload(plist);
        if (encoded) {
            *outKindNS = 0;
            *outSize = (uint64_t)[encoded length];
            LMVSha256Bytes([encoded bytes], [encoded length], outDigest);
            return YES;
        }
    }
    NSData *serialized = [NSPropertyListSerialization dataWithPropertyList:plist
        format:NSPropertyListBinaryFormat_v1_0 options:0 error:NULL];
    if (!serialized) return NO;
    *outKindNS = 1;
    *outSize = (uint64_t)[serialized length];
    LMVSha256Bytes([serialized bytes], [serialized length], outDigest);
    return YES;
}

static NSDate *LMVDateFromMeta(NSDictionary *meta, const struct stat *leafStat)
{
    id ts = [meta objectForKey:@"timestamp"];
    id dateStr = [meta objectForKey:@"date"];
    if (ts) {
        if ([ts isKindOfClass:[NSNumber class]]) {
            double v = [ts doubleValue];
            if (isfinite(v) && v > 0.0) return [NSDate dateWithTimeIntervalSince1970:v];
        }
        return nil;
    }
    if (dateStr) return LMVParseISO8601Date(dateStr);
    if (leafStat) {
        return [NSDate dateWithTimeIntervalSince1970:
            (NSTimeInterval)leafStat->st_mtim.tv_sec + (NSTimeInterval)leafStat->st_mtim.tv_nsec / 1e9];
    }
    return nil;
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

- (void)appendAppCandidatesForKey:(NSString *)key into:(NSMutableArray *)candidates
                          seenIDs:(NSMutableSet *)seen error:(NSString **)error
{
    if (!LMVString(key)) return;
    int dir = LMVLock(_directory, key, error);
    if (dir < 0) return;
    NSArray *rows = [LMVIndex(dir, key, error) objectForKey:@"versions"];
    for (NSDictionary *row in rows) {
        NSString *rid = [row objectForKey:@"id"];
        if (!LMVString(rid) || [seen containsObject:rid]) continue;
        NSDictionary *plist = LMVRead(dir, [rid UTF8String], nil, NULL);
        if (!plist) continue;
        uint8_t ns = 0;
        uint64_t size = 0;
        uint8_t digest[32];
        if (!LMVDigestForPlist(plist, &ns, &size, digest)) continue;
        LMVCandidate *cand = [[[LMVCandidate alloc] init] autorelease];
        cand->identifier = [rid copy];
        cand->date = [[row objectForKey:@"date"] retain];
        cand->reason = [[row objectForKey:@"reason"] copy];
        cand->isApp = YES;
        cand->kindNamespace = ns;
        cand->byteSize = size;
        memcpy(cand->digest, digest, 32);
        [candidates addObject:cand];
        [seen addObject:rid];
    }
    close(dir);
}

- (NSArray *)versionsFor:(NSString *)key filePath:(NSString *)path error:(NSString **)error
{
    if (error) *error = nil;
    NSMutableArray *candidates = [NSMutableArray array];
    NSMutableSet *seenIDs = [NSMutableSet set];

    if (LMVString(key)) {
        NSString *appErr = nil;
        [self appendAppCandidatesForKey:key into:candidates seenIDs:seenIDs error:&appErr];
        if (appErr) {
            LMVFail(error, appErr);
            return nil;
        }
    }
    NSString *boundKey = LMVBoundKeyForPath(_directory, path);
    if (LMVString(boundKey) && ![boundKey isEqual:key]) {
        [self appendAppCandidatesForKey:boundKey into:candidates seenIDs:seenIDs error:NULL];
    }

    NSString *historyRoot = LMVHistoryRoot();
    NSString *sourceRoot = LMVHistorySourceRoot();
    NSArray *relParts = LMVRelativeComponents(path, sourceRoot, historyRoot);
    if (historyRoot && relParts) {
        int rootFD = open([historyRoot fileSystemRepresentation], O_DIRECTORY | O_RDONLY | O_NOFOLLOW | O_CLOEXEC);
        if (rootFD >= 0 && LMVOwnerOnlyDir(rootFD)) {
            DIR *stream = fdopendir(rootFD);
            if (stream) {
                for (;;) {
                    errno = 0;
                    struct dirent *entry = readdir(stream);
                    if (!entry) break;
                    NSString *snapID = [NSString stringWithUTF8String:entry->d_name];
                    if (!LMVValidSnapshotID(snapID)) continue;
                    NSDictionary *meta = nil;
                    struct stat leafStat;
                    int leafFD = LMVOpenSnapshotLeaf(dirfd(stream), snapID, relParts, &meta, &leafStat);
                    if (leafFD < 0) continue;
                    NSDate *date = LMVDateFromMeta(meta, &leafStat);
                    uint8_t digest[32];
                    uint64_t byteSize = 0;
                    BOOL hashed = date && LMVSha256FD(leafFD, digest, &byteSize);
                    close(leafFD);
                    if (!hashed) continue;
                    NSString *prefixedID = [LMVHistoryPrefix stringByAppendingString:snapID];
                    if ([seenIDs containsObject:prefixedID]) continue;
                    LMVCandidate *cand = [[[LMVCandidate alloc] init] autorelease];
                    cand->identifier = [prefixedID copy];
                    cand->date = [date retain];
                    cand->reason = [LMVFormatHistoryReason(meta) copy];
                    id gen = [meta objectForKey:@"generation"];
                    cand->generation = [gen isKindOfClass:[NSNumber class]] ? [gen longLongValue] : 0;
                    cand->isApp = NO;
                    cand->kindNamespace = 0;
                    cand->byteSize = byteSize;
                    memcpy(cand->digest, digest, 32);
                    [candidates addObject:cand];
                    [seenIDs addObject:prefixedID];
                }
                closedir(stream);
            } else {
                close(rootFD);
            }
        } else if (rootFD >= 0) {
            close(rootFD);
        }
    }

    if (![candidates count]) return [NSArray array];
    [candidates sortUsingFunction:LMVCompareCandidatesOldestFirst context:NULL];

    NSMutableArray *kept = [NSMutableArray array];
    for (LMVCandidate *cand in candidates) {
        LMVCandidate *last = [kept lastObject];
        if (!last ||
            last->kindNamespace != cand->kindNamespace ||
            last->byteSize != cand->byteSize ||
            memcmp(last->digest, cand->digest, 32) != 0) {
            [kept addObject:cand];
        } else if (!last->isApp && cand->isApp) {
            [kept replaceObjectAtIndex:[kept count] - 1 withObject:cand];
        }
    }

    NSMutableArray *result = [NSMutableArray arrayWithCapacity:[kept count]];
    for (LMVCandidate *cand in [kept reverseObjectEnumerator]) {
        [result addObject:[NSDictionary dictionaryWithObjectsAndKeys:
            cand->identifier, @"id", cand->date, @"date", cand->reason, @"reason", nil]];
    }
    return result;
}

- (NSData *)dataFor:(NSString *)key version:(NSString *)identifier filePath:(NSString *)path error:(NSString **)error
{
    if (error) *error = nil;
    if (!LMVString(identifier)) {
        LMVFail(error, @"That version is no longer available.");
        return nil;
    }
    if ([identifier hasPrefix:LMVHistoryPrefix]) {
        NSString *snapID = [identifier substringFromIndex:[LMVHistoryPrefix length]];
        NSString *historyRoot = LMVHistoryRoot();
        NSString *sourceRoot = LMVHistorySourceRoot();
        NSArray *relParts = LMVRelativeComponents(path, sourceRoot, historyRoot);
        if (!historyRoot || !relParts || !LMVValidSnapshotID(snapID)) {
            LMVFail(error, @"That version is no longer available.");
            return nil;
        }
        int rootFD = open([historyRoot fileSystemRepresentation], O_DIRECTORY | O_RDONLY | O_NOFOLLOW | O_CLOEXEC);
        if (rootFD < 0 || !LMVOwnerOnlyDir(rootFD)) {
            if (rootFD >= 0) close(rootFD);
            LMVFail(error, @"That version is no longer available.");
            return nil;
        }
        int leafFD = LMVOpenSnapshotLeaf(rootFD, snapID, relParts, NULL, NULL);
        close(rootFD);
        if (leafFD < 0) {
            LMVFail(error, @"That version is no longer available.");
            return nil;
        }
        NSData *data = LMVReadFDData(leafFD, LMVMaxReadBytes);
        close(leafFD);
        if (!data) LMVFail(error, @"That version is no longer available.");
        return data;
    }
    NSDictionary *plist = [self contentsFor:key version:identifier filePath:path error:error];
    if (!plist) return nil;
    id raw = [plist objectForKey:@"data"];
    if ([raw isKindOfClass:[NSData class]]) return raw;
    id bytes = [plist objectForKey:@"bytes"];
    if ([bytes isKindOfClass:[NSData class]]) return bytes;
    NSData *encoded = LMVEncodeTextPayload(plist);
    if (encoded) return encoded;
    LMVFail(error, @"That version is no longer available.");
    return nil;
}

- (NSDictionary *)contentsFor:(NSString *)key version:(NSString *)identifier filePath:(NSString *)path error:(NSString **)error
{
    if (error) *error = nil;
    if (!LMVString(identifier)) {
        LMVFail(error, @"That version is no longer available.");
        return nil;
    }
    if ([identifier hasPrefix:LMVHistoryPrefix]) {
        NSData *data = [self dataFor:key version:identifier filePath:path error:error];
        if (!data) return nil;
        return LMVDecodeTextData(data, error);
    }
    NSString *firstErr = nil;
    NSDictionary *plist = LMVString(key) ? [self contentsFor:key version:identifier error:&firstErr] : nil;
    if (plist) return plist;
    NSString *boundKey = LMVBoundKeyForPath(_directory, path);
    if (LMVString(boundKey) && ![boundKey isEqual:key]) {
        plist = [self contentsFor:boundKey version:identifier error:error];
        if (plist) return plist;
    }
    if (error && !*error) *error = firstErr ?: @"That version is no longer available.";
    return nil;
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
        if (reviewedMetadata) {
            NSMutableArray *localOnly = [NSMutableArray array];
            for (id row in reviewedMetadata) {
                if ([row isKindOfClass:[NSDictionary class]]) {
                    id rid = [row objectForKey:@"id"];
                    if ([rid isKindOfClass:[NSString class]] && [rid hasPrefix:LMVHistoryPrefix]) continue;
                }
                [localOnly addObject:row];
            }
            if (![rows isEqual:localOnly])
                return LMVFail(error, @"Version history changed. Review the versions again.");
        }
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
