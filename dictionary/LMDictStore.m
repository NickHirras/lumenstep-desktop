// SPDX-License-Identifier: GPL-2.0-or-later
#define _GNU_SOURCE
#import "LMDictStore.h"
#import "NSScanner+Base64Encoding.h"
#include <ctype.h>
#include <fcntl.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>
#include <unistd.h>
#include <zlib.h>

typedef struct {
    uint32_t wordOff;
    uint16_t wordLen;
    uint16_t flags;
    uint64_t dataOff;
    uint32_t dataLen;
} LMDictEntry;

// Compare two byte slices case-insensitively (ASCII fast-path matching DICT index order).
static int ciCmp(const char *a, size_t aLen, const char *b, size_t bLen) {
    size_t n = aLen < bLen ? aLen : bLen;
    for (size_t i = 0; i < n; i++) {
        int ca = tolower((unsigned char)a[i]);
        int cb = tolower((unsigned char)b[i]);
        if (ca != cb) return ca - cb;
    }
    if (aLen < bLen) return -1;
    if (aLen > bLen) return 1;
    return 0;
}

static BOOL ciStartsWith(const char *hay, size_t hayLen, const char *pref, size_t prefLen) {
    if (prefLen > hayLen) return NO;
    for (size_t i = 0; i < prefLen; i++) {
        if (tolower((unsigned char)hay[i]) != tolower((unsigned char)pref[i])) return NO;
    }
    return YES;
}

static BOOL ciContains(const char *hay, size_t hayLen, const char *needle, size_t needleLen) {
    if (needleLen == 0) return YES;
    if (needleLen > hayLen) return NO;
    int first = tolower((unsigned char)needle[0]);
    size_t last = hayLen - needleLen;
    for (size_t i = 0; i <= last; i++) {
        if (tolower((unsigned char)hay[i]) == first) {
            size_t j = 1;
            while (j < needleLen &&
                   tolower((unsigned char)hay[i + j]) == tolower((unsigned char)needle[j])) {
                j++;
            }
            if (j == needleLen) return YES;
        }
    }
    return NO;
}

static int entrySortCmp(const void *pa, const void *pb, void *buffer) {
    const char *gSortBuf = buffer;
    const LMDictEntry *a = (const LMDictEntry *)pa;
    const LMDictEntry *b = (const LMDictEntry *)pb;
    return ciCmp(gSortBuf + a->wordOff, a->wordLen, gSortBuf + b->wordOff, b->wordLen);
}

static uint16_t readLE16(const uint8_t *p) {
    return (uint16_t)p[0] | ((uint16_t)p[1] << 8);
}

// ============================================================================
// LMDictDefinition & LMDictSearchHit
// ============================================================================

@implementation LMDictDefinition

+ (id)definitionWithHeadword:(NSString *)word
                      dictId:(NSString *)did
                    dictName:(NSString *)dname
                  shortBadge:(NSString *)badge
                     rawBody:(NSString *)body {
    LMDictDefinition *d = [[[self alloc] init] autorelease];
    d->headword = [word copy];
    d->dictId = [did copy];
    d->dictName = [dname copy];
    d->shortBadge = [badge copy];
    d->rawBody = [body copy];
    return d;
}

- (void)dealloc {
    [headword release];
    [dictId release];
    [dictName release];
    [shortBadge release];
    [rawBody release];
    [super dealloc];
}

- (NSString *)headword { return headword; }
- (NSString *)dictId { return dictId; }
- (NSString *)dictName { return dictName; }
- (NSString *)shortBadge { return shortBadge; }
- (NSString *)rawBody { return rawBody; }

@end

@implementation LMDictSearchHit

+ (id)hitWithHeadword:(NSString *)word badges:(NSArray *)badgeList {
    LMDictSearchHit *h = [[[self alloc] init] autorelease];
    h->headword = [word copy];
    h->badges = [badgeList copy];
    return h;
}

- (void)dealloc {
    [headword release];
    [badges release];
    [super dealloc];
}

- (NSString *)headword { return headword; }
- (NSArray *)badges { return badges; }

@end

// ============================================================================
// LMDictDatabase
// ============================================================================

@implementation LMDictDatabase

- (id)initWithId:(NSString *)did indexPath:(NSString *)idxPath dataPath:(NSString *)datPath {
    self = [super init];
    if (!self) return nil;
    dictId = [did copy];
    indexPath = [idxPath copy];
    dataPath = [datPath copy];
    fd = -1;

    if ([did isEqualToString:@"wn"]) {
        displayName = [@"WordNet 3.0" copy];
        shortBadge = [@"WN" copy];
    } else if ([did isEqualToString:@"gcide"]) {
        displayName = [@"GCIDE English Dictionary" copy];
        shortBadge = [@"GCIDE" copy];
    } else if ([did isEqualToString:@"foldoc"]) {
        displayName = [@"FOLDOC Computing" copy];
        shortBadge = [@"FOLDOC" copy];
    } else if ([did isEqualToString:@"jargon"]) {
        displayName = [@"Jargon File" copy];
        shortBadge = [@"JARGON" copy];
    } else if ([did isEqualToString:@"devil"]) {
        displayName = [@"Devil's Dictionary" copy];
        shortBadge = [@"DEVIL" copy];
    } else if ([did isEqualToString:@"fallback"]) {
        displayName = [@"Lumen Sample Glossary" copy];
        shortBadge = [@"SAMPLE" copy];
    } else {
        displayName = [[did capitalizedString] copy];
        shortBadge = [[did uppercaseString] copy];
    }
    return self;
}

- (void)dealloc {
    if (fd >= 0) close(fd);
    free(indexBuf);
    free(entries);
    free(chunkOffsets);
    free(chunkSizes);
    [dictId release];
    [displayName release];
    [shortBadge release];
    [indexPath release];
    [dataPath release];
    [super dealloc];
}

- (NSString *)dictId { return dictId; }
- (NSString *)displayName { return displayName; }
- (NSString *)shortBadge { return shortBadge; }
- (NSUInteger)entryCount { return (NSUInteger)userEntryCount; }

- (BOOL)parseDictzipHeader {
    uint8_t hdr[10];
    ssize_t n = pread(fd, hdr, sizeof(hdr), 0);
    if (n <= 0) return NO;
    if (n < 3 || hdr[0] != 0x1f || hdr[1] != 0x8b) return ![dataPath hasSuffix:@".dz"];
    if (n != sizeof(hdr) || hdr[2] != 8) return NO;
    isGzip = YES;
    uint8_t flg = hdr[3];
    uint64_t pos = 10;

    if (flg & 0x04) { // FEXTRA
        uint8_t xlenBuf[2];
        if (pread(fd, xlenBuf, 2, (off_t)pos) != 2) return NO;
        uint16_t xlen = readLE16(xlenBuf);
        pos += 2;
        uint8_t *extra = (uint8_t *)malloc(xlen);
        if (!extra) return NO;
        if (pread(fd, extra, xlen, (off_t)pos) != (ssize_t)xlen) {
            free(extra);
            return NO;
        }
        uint16_t epos = 0;
        while (epos + 4 <= xlen) {
            uint8_t si1 = extra[epos];
            uint8_t si2 = extra[epos + 1];
            uint16_t slen = readLE16(extra + epos + 2);
            epos += 4;
            if (epos + slen > xlen) { free(extra); return NO; }
            if (si1 == 'R' && si2 == 'A' && slen >= 6) {
                uint16_t ver = readLE16(extra + epos);
                uint16_t chlen = readLE16(extra + epos + 2);
                uint16_t chcnt = readLE16(extra + epos + 4);
                if (ver != 1 || !chlen || !chcnt || chunkSizes || 6 + chcnt * 2 > slen) {
                    free(extra);
                    return NO;
                }
                chunkLength = chlen;
                chunkCount = chcnt;
                chunkSizes = malloc(sizeof(uint16_t) * chcnt);
                chunkOffsets = malloc(sizeof(uint64_t) * chcnt);
                if (!chunkSizes || !chunkOffsets) { free(extra); return NO; }
                for (uint32_t i = 0; i < chcnt; i++)
                    chunkSizes[i] = readLE16(extra + epos + 6 + i * 2);
                isDictzip = YES;
            }
            epos += slen;
        }
        free(extra);
        pos += xlen;
    }

    // Skip FNAME (0x08) and FCOMMENT (0x10) null-terminated strings
    for (int bit = 0; bit < 2; bit++) {
        uint8_t mask = (bit == 0) ? 0x08 : 0x10;
        if (flg & mask) {
            uint8_t c = 1;
            while (c != 0) {
                if (pread(fd, &c, 1, (off_t)pos) != 1) return NO;
                pos++;
            }
        }
    }
    if (flg & 0x02) { // FHCRC
        pos += 2;
    }

    dataStartOffset = pos;
    if (isDictzip) {
        uint64_t cur = dataStartOffset;
        for (uint32_t i = 0; i < chunkCount; i++) {
            if (!chunkSizes[i]) return NO;
            chunkOffsets[i] = cur;
            cur += chunkSizes[i];
        }
        struct stat st;
        if (fstat(fd, &st) || cur + 8 > st.st_size) return NO;
    }
    return YES;
}

- (NSString *)readSliceAtOffset:(uint64_t)offset length:(uint32_t)length {
    if (fd < 0 || length == 0 || length > 4 * 1024 * 1024) return nil;

    if (!isGzip) {
        char *buf = (char *)malloc(length + 1);
        if (!buf) return nil;
        ssize_t got = pread(fd, buf, length, (off_t)offset);
        if (got != length) { free(buf); return nil; }
        buf[got] = '\0';
        NSString *s = [[[NSString alloc] initWithBytes:buf length:(NSUInteger)got encoding:NSUTF8StringEncoding] autorelease];
        if (!s) s = [[[NSString alloc] initWithBytes:buf length:(NSUInteger)got encoding:NSISOLatin1StringEncoding] autorelease];
        free(buf);
        return s;
    }

    if (isDictzip && chunkLength > 0 && chunkCount > 0) {
        uint32_t firstChunk = (uint32_t)(offset / chunkLength);
        uint32_t lastChunk  = (uint32_t)((offset + length - 1) / chunkLength);
        if (firstChunk >= chunkCount) return nil;
        if (lastChunk >= chunkCount) return nil;

        char *result = (char *)malloc(length + 1);
        uint8_t *uncomp = (uint8_t *)malloc(chunkLength + 16);
        if (!result || !uncomp) {
            free(result);
            free(uncomp);
            return nil;
        }

        size_t outPos = 0;
        for (uint32_t c = firstChunk; c <= lastChunk && outPos < length; c++) {
            uint16_t csz = chunkSizes[c];
            uint8_t *comp = (uint8_t *)malloc(csz + 16);
            if (!comp) break;
            ssize_t got = pread(fd, comp, csz, (off_t)chunkOffsets[c]);
            if (got != (ssize_t)csz) {
                free(comp);
                break;
            }

            z_stream zs;
            memset(&zs, 0, sizeof(zs));
            zs.next_in = comp;
            zs.avail_in = csz;
            zs.next_out = uncomp;
            zs.avail_out = chunkLength;

            if (inflateInit2(&zs, -MAX_WBITS) == Z_OK) {
                int ret = inflate(&zs, Z_SYNC_FLUSH);
                size_t produced = chunkLength - zs.avail_out;
                inflateEnd(&zs);
                if ((ret == Z_OK || ret == Z_STREAM_END || ret == Z_BUF_ERROR) && (produced == chunkLength || c == chunkCount - 1)) {
                    size_t startInChunk = (c == firstChunk) ? (size_t)(offset % chunkLength) : 0;
                    if (startInChunk < produced) {
                        size_t avail = produced - startInChunk;
                        size_t need = length - outPos;
                        size_t take = avail < need ? avail : need;
                        memcpy(result + outPos, uncomp + startInChunk, take);
                        outPos += take;
                    }
                }
            }
            free(comp);
            if (outPos < length && offset + outPos != (uint64_t)(c + 1) * chunkLength) break;
        }

        free(uncomp);
        if (outPos != length) { free(result); return nil; }
        result[outPos] = '\0';
        NSString *s = [[[NSString alloc] initWithBytes:result length:outPos encoding:NSUTF8StringEncoding] autorelease];
        if (!s) s = [[[NSString alloc] initWithBytes:result length:outPos encoding:NSISOLatin1StringEncoding] autorelease];
        free(result);
        return s;
    }

    // Fallback: standard gzip stream without dictzip RA table
    gzFile gz = gzopen([dataPath fileSystemRepresentation], "rb");
    if (!gz) return nil;
    if (gzseek(gz, (z_off_t)offset, SEEK_SET) < 0) {
        gzclose(gz);
        return nil;
    }
    char *buf = (char *)malloc(length + 1);
    if (!buf) { gzclose(gz); return nil; }
    int got = gzread(gz, buf, length);
    gzclose(gz);
    if (got != length) { free(buf); return nil; }
    buf[got] = '\0';
    NSString *s = [[[NSString alloc] initWithBytes:buf length:(NSUInteger)got encoding:NSUTF8StringEncoding] autorelease];
    if (!s) s = [[[NSString alloc] initWithBytes:buf length:(NSUInteger)got encoding:NSISOLatin1StringEncoding] autorelease];
    free(buf);
    return s;
}

- (BOOL)openDatabase {
    struct stat data, index;
    if (stat([indexPath fileSystemRepresentation], &index) || !S_ISREG(index.st_mode) ||
        stat([dataPath fileSystemRepresentation], &data) || !S_ISREG(data.st_mode)) return NO;
    fd = open([dataPath fileSystemRepresentation], O_RDONLY);
    if (fd < 0) return NO;
    if (![self parseDictzipHeader]) {
        close(fd);
        fd = -1;
        return NO;
    }

    // Read entire .index file into one compact buffer
    FILE *fp = fopen([indexPath fileSystemRepresentation], "rb");
    if (!fp) {
        close(fd);
        fd = -1;
        return NO;
    }
    struct stat st;
    if (fstat(fileno(fp), &st) != 0 || st.st_size <= 0 || st.st_size > 64 * 1024 * 1024) {
        fclose(fp);
        close(fd);
        fd = -1;
        return NO;
    }

    indexBufLen = (size_t)st.st_size;
    indexBuf = (char *)malloc(indexBufLen + 1);
    if (!indexBuf) {
        fclose(fp);
        close(fd);
        fd = -1;
        return NO;
    }
    size_t nread = fread(indexBuf, 1, indexBufLen, fp);
    fclose(fp);
    indexBuf[nread] = '\0';
    indexBufLen = nread;

    size_t cap = 4096;
    LMDictEntry *arr = (LMDictEntry *)malloc(sizeof(LMDictEntry) * cap);
    if (!arr) return NO;

    size_t count = 0;
    size_t userCount = 0;
    size_t pos = 0;

    while (pos < indexBufLen) {
        size_t lineStart = pos;
        while (pos < indexBufLen && indexBuf[pos] != '\n') pos++;
        size_t lineEnd = pos;
        if (pos < indexBufLen && indexBuf[pos] == '\n') pos++;
        if (lineEnd > lineStart && indexBuf[lineEnd - 1] == '\r') lineEnd--;

        // Split: headword \t base64_off \t base64_len
        char *tab1 = (char *)memchr(indexBuf + lineStart, '\t', lineEnd - lineStart);
        if (!tab1) continue;
        size_t wLen = (size_t)(tab1 - (indexBuf + lineStart));
        if (wLen == 0 || wLen > 512) continue;

        size_t rest1Start = (size_t)(tab1 - indexBuf) + 1;
        if (rest1Start >= lineEnd) continue;
        char *tab2 = (char *)memchr(indexBuf + rest1Start, '\t', lineEnd - rest1Start);
        if (!tab2) continue;
        size_t offLen = (size_t)(tab2 - (indexBuf + rest1Start));
        size_t rest2Start = (size_t)(tab2 - indexBuf) + 1;
        if (rest2Start >= lineEnd) continue;
        size_t lenLen = lineEnd - rest2Start;

        BOOL ok1 = NO, ok2 = NO;
        uint64_t dOff = lmDictDecodeBase64Bytes(indexBuf + rest1Start, offLen, &ok1);
        uint64_t dLen = lmDictDecodeBase64Bytes(indexBuf + rest2Start, lenLen, &ok2);
        if (!ok1 || !ok2 || !dLen || dLen > 4 * 1024 * 1024 || dOff > UINT32_MAX ||
            (!isGzip && dOff + dLen > data.st_size) ||
            (isDictzip && dOff + dLen > (uint64_t)chunkCount * chunkLength)) continue;

        if (count == cap) {
            cap *= 2;
            LMDictEntry *grown = (LMDictEntry *)realloc(arr, sizeof(LMDictEntry) * cap);
            if (!grown) break;
            arr = grown;
        }
        BOOL isMeta = (wLen >= 12 && strncasecmp(indexBuf + lineStart, "00-database-", 12) == 0) ||
                      (wLen >= 3 && strncmp(indexBuf + lineStart, "00-", 3) == 0);

        arr[count].wordOff = (uint32_t)lineStart;
        arr[count].wordLen = (uint16_t)wLen;
        arr[count].flags = isMeta ? 1 : 0;
        arr[count].dataOff = dOff;
        arr[count].dataLen = (uint32_t)dLen;
        count++;
        if (!isMeta) userCount++;
    }

    // Sort case-insensitively so binary search works cleanly regardless of locale collation
    qsort_r(arr, count, sizeof(LMDictEntry), entrySortCmp, indexBuf);
    entries = arr;
    entryCount = count;
    userEntryCount = userCount;

    // Try reading real dictionary title from 00-database-short if unknown id
    if (![dictId isEqualToString:@"wn"] && ![dictId isEqualToString:@"gcide"] &&
        ![dictId isEqualToString:@"fallback"]) {
        NSArray *shortDefs = [self lookupExact:@"00-database-short"];
        if ([shortDefs count] > 0) {
            NSString *raw = [[shortDefs objectAtIndex:0] rawBody];
            NSArray *lines = [raw componentsSeparatedByCharactersInSet:[NSCharacterSet newlineCharacterSet]];
            for (NSString *ln in lines) {
                NSString *t = [ln stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
                if ([t length] > 3 && ![t hasPrefix:@"00-database"]) {
                    [displayName release];
                    displayName = [t copy];
                    break;
                }
            }
        }
    }

    // A metadata-only index or unreadable payload must not suppress the glossary.
    for (size_t i = 0; i < count; i++) {
        if (!arr[i].flags) return [[self readSliceAtOffset:arr[i].dataOff length:arr[i].dataLen] length] > 0;
    }
    return NO;
}

- (size_t)lowerBoundForBytes:(const char *)key len:(size_t)keyLen {
    LMDictEntry *arr = (LMDictEntry *)entries;
    size_t lo = 0, hi = entryCount;
    while (lo < hi) {
        size_t mid = lo + (hi - lo) / 2;
        if (ciCmp(indexBuf + arr[mid].wordOff, arr[mid].wordLen, key, keyLen) < 0) {
            lo = mid + 1;
        } else {
            hi = mid;
        }
    }
    return lo;
}

- (NSArray *)lookupExact:(NSString *)word {
    if (![word length] || entryCount == 0) return [NSArray array];
    const char *utf8 = [word UTF8String];
    if (!utf8) return [NSArray array];
    size_t klen = strlen(utf8);
    LMDictEntry *arr = (LMDictEntry *)entries;
    size_t idx = [self lowerBoundForBytes:utf8 len:klen];

    NSMutableArray *results = [NSMutableArray array];
    while (idx < entryCount &&
           ciCmp(indexBuf + arr[idx].wordOff, arr[idx].wordLen, utf8, klen) == 0) {
        NSString *hw = [[[NSString alloc] initWithBytes:indexBuf + arr[idx].wordOff
                                                 length:arr[idx].wordLen
                                               encoding:NSUTF8StringEncoding] autorelease];
        NSString *body = [self readSliceAtOffset:arr[idx].dataOff length:arr[idx].dataLen];
        if (hw && body) {
            // The WordNet index is all lower case. The entry itself starts with “Paris”.
            NSString *title = [[[body componentsSeparatedByString:@"\n"] firstObject]
                stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceCharacterSet]];
            if ([title caseInsensitiveCompare:hw] == NSOrderedSame) hw = title;
            [results addObject:[LMDictDefinition definitionWithHeadword:hw
                                                                 dictId:dictId
                                                               dictName:displayName
                                                             shortBadge:shortBadge
                                                                rawBody:body]];
        }
        idx++;
        if ([results count] >= 8) break;
    }
    return results;
}

- (NSArray *)searchPrefix:(NSString *)prefix limit:(NSUInteger)limit {
    if (![prefix length] || entryCount == 0 || limit == 0) return [NSArray array];
    const char *utf8 = [prefix UTF8String];
    if (!utf8) return [NSArray array];
    size_t plen = strlen(utf8);
    LMDictEntry *arr = (LMDictEntry *)entries;
    size_t idx = [self lowerBoundForBytes:utf8 len:plen];

    NSMutableArray *out = [NSMutableArray array];
    while (idx < entryCount && [out count] < limit) {
        if (!ciStartsWith(indexBuf + arr[idx].wordOff, arr[idx].wordLen, utf8, plen)) {
            break;
        }
        if (arr[idx].flags == 0) {
            NSString *hw = [[[NSString alloc] initWithBytes:indexBuf + arr[idx].wordOff
                                                     length:arr[idx].wordLen
                                                   encoding:NSUTF8StringEncoding] autorelease];
            if (hw && (![out count] || [[out lastObject] caseInsensitiveCompare:hw] != NSOrderedSame)) [out addObject:hw];
        }
        idx++;
    }
    return out;
}

- (NSArray *)searchSubstring:(NSString *)needle limit:(NSUInteger)limit {
    if ([needle length] < 2 || entryCount == 0 || limit == 0) return [NSArray array];
    const char *utf8 = [needle UTF8String];
    if (!utf8) return [NSArray array];
    size_t nlen = strlen(utf8);
    LMDictEntry *arr = (LMDictEntry *)entries;

    NSMutableArray *out = [NSMutableArray array];
    for (size_t i = 0; i < entryCount && [out count] < limit; i++) {
        if (arr[i].flags != 0) continue;
        if (ciContains(indexBuf + arr[i].wordOff, arr[i].wordLen, utf8, nlen) &&
            !ciStartsWith(indexBuf + arr[i].wordOff, arr[i].wordLen, utf8, nlen)) {
            NSString *hw = [[[NSString alloc] initWithBytes:indexBuf + arr[i].wordOff
                                                     length:arr[i].wordLen
                                                   encoding:NSUTF8StringEncoding] autorelease];
            if (hw && (![out count] || [[out lastObject] caseInsensitiveCompare:hw] != NSOrderedSame)) [out addObject:hw];
        }
    }
    return out;
}

// Letters to change, add, drop or swap with a neighbor, or limit+1 when there are more.
static int slips(const char *a, int an, const char *b, int bn, int limit) {
    int rows[3][32], *before = rows[0], *last = rows[1], *now = rows[2];
    if (an > 30 || bn > 30 || abs(an-bn) > limit) return limit+1;
    for (int j = 0; j <= bn; j++) last[j] = j;
    for (int i = 1; i <= an; i++) {
        int best = now[0] = i;
        for (int j = 1; j <= bn; j++) {
            int same = tolower((unsigned char)a[i-1]) == tolower((unsigned char)b[j-1]);
            now[j] = MIN(MIN(last[j], now[j-1])+1, last[j-1]+!same);
            if (i > 1 && j > 1 && tolower((unsigned char)a[i-1]) == tolower((unsigned char)b[j-2]) &&
                tolower((unsigned char)a[i-2]) == tolower((unsigned char)b[j-1])) now[j] = MIN(now[j], before[j-2]+1);
            best = MIN(best, now[j]);
        }
        if (best > limit) return limit+1;
        int *spare = before; before = last; last = now; now = spare;
    }
    return last[bn];
}

- (void)addWordsCloseTo:(NSString *)word to:(NSMutableDictionary *)scores {
    const char *utf8 = [word UTF8String];
    int len = utf8 ? (int)strlen(utf8) : 0, limit = len < 6 ? 1 : 2;
    if (len < 4) return;
    LMDictEntry *arr = (LMDictEntry *)entries;
    for (size_t i = 0; i < entryCount; i++) {
        const char *entry = indexBuf + arr[i].wordOff;
        if (arr[i].flags || abs((int)arr[i].wordLen-len) > limit || memchr(entry,' ',arr[i].wordLen)) continue;
        int count = slips(utf8, len, entry, arr[i].wordLen, limit);
        if (count > limit) continue;
        // The first letter is seldom the wrong one.
        int score = count*4 + (tolower((unsigned char)*entry) == tolower((unsigned char)*utf8) ? 0 : 3);
        NSString *hw = [[[[NSString alloc] initWithBytes:entry length:arr[i].wordLen
            encoding:NSUTF8StringEncoding] autorelease] lowercaseString];
        if (hw) [scores setObject:[NSNumber numberWithInt:score] forKey:hw];
    }
}

- (NSString *)randomHeadword {
    if (entryCount == 0) return nil;
    LMDictEntry *arr = (LMDictEntry *)entries;
    for (int tries = 0; tries < 64; tries++) {
        size_t idx = (size_t)(arc4random_uniform((uint32_t)entryCount));
        if (arr[idx].flags != 0) continue;
        if (arr[idx].wordLen < 4 || arr[idx].wordLen > 24) continue;
        // Prefer clean alphabetic words
        BOOL good = YES;
        for (uint16_t j = 0; j < arr[idx].wordLen; j++) {
            unsigned char c = (unsigned char)indexBuf[arr[idx].wordOff + j];
            if (!isalpha(c)) { good = NO; break; }
        }
        if (!good) continue;
        return [[[NSString alloc] initWithBytes:indexBuf + arr[idx].wordOff
                                         length:arr[idx].wordLen
                                       encoding:NSUTF8StringEncoding] autorelease];
    }
    for (size_t i = 0; i < entryCount; i++)
        if (!arr[i].flags) return [[[NSString alloc] initWithBytes:indexBuf + arr[i].wordOff
            length:arr[i].wordLen encoding:NSUTF8StringEncoding] autorelease];
    return nil;
}

@end

// ============================================================================
// LMDictStore
// ============================================================================

@implementation LMDictStore

- (id)init {
    self = [super init];
    if (!self) return nil;
    databases = [[NSMutableArray alloc] init];
    unavailable = [NSMutableArray new];
    usingFallbackOnly = NO;
    return self;
}

- (void)dealloc {
    [databases release];
    [unavailable release];
    [super dealloc];
}

- (BOOL)addDatabaseWithId:(NSString *)did indexPath:(NSString *)idxPath dataPath:(NSString *)datPath {
    LMDictDatabase *db = [[[LMDictDatabase alloc] initWithId:did indexPath:idxPath dataPath:datPath] autorelease];
    if ([db openDatabase]) {
        [databases addObject:db];
        return YES;
    }
    return NO;
}

- (void)loadDictionariesFromDirectories:(NSArray *)dirs {
    NSFileManager *fm = [NSFileManager defaultManager];
    NSMutableSet *seenIds = [NSMutableSet set];
    for (LMDictDatabase *existing in databases) {
        [seenIds addObject:[existing dictId]];
    }

    // Prefer WordNet and GCIDE first for the cleanest reading order
    NSArray *preferredOrder = [NSArray arrayWithObjects:@"wn", @"gcide", @"foldoc", @"jargon", @"devil", nil];

    for (NSString *dir in dirs) {
        NSArray *files = [fm contentsOfDirectoryAtPath:dir error:NULL];
        if (!files) continue;

        NSMutableArray *orderedNames = [NSMutableArray array];
        for (NSString *pref in preferredOrder) {
            NSString *idxName = [pref stringByAppendingString:@".index"];
            if ([files containsObject:idxName]) [orderedNames addObject:idxName];
        }
        NSArray *sorted = [files sortedArrayUsingSelector:@selector(compare:)];
        for (NSString *f in sorted) {
            if ([f hasSuffix:@".index"] && ![orderedNames containsObject:f]) {
                [orderedNames addObject:f];
            }
        }

        for (NSString *idxFile in orderedNames) {
            NSString *did = [idxFile substringToIndex:[idxFile length] - 6];
            if ([seenIds containsObject:did]) continue;
            NSString *idxPath = [dir stringByAppendingPathComponent:idxFile];
            NSString *dzPath = [dir stringByAppendingPathComponent:[did stringByAppendingString:@".dict.dz"]];
            NSString *plainPath = [dir stringByAppendingPathComponent:[did stringByAppendingString:@".dict"]];
            NSString *dataPath = dzPath;
            if (![self addDatabaseWithId:did indexPath:idxPath dataPath:dataPath]) {
                dataPath = plainPath;
                if (![self addDatabaseWithId:did indexPath:idxPath dataPath:dataPath]) {
                    if (![unavailable containsObject:did]) [unavailable addObject:did];
                    continue;
                }
            }
            [unavailable removeObject:did];
            [seenIds addObject:did];
            NSLog(@"LumenDictionary loaded %@ (%lu entries) from %@",
                      did, (unsigned long)[[databases lastObject] entryCount], dataPath);
        }
    }
}

- (void)loadDefaultDictionaries {
    NSMutableArray *dirs = [NSMutableArray array];
    const char *envDirs = getenv("LUMEN_DICTIONARY_DIRS");
    if (envDirs && envDirs[0]) {
        NSString *s = [NSString stringWithUTF8String:envDirs];
        for (NSString *part in [s componentsSeparatedByString:@":"]) {
            if ([part length]) [dirs addObject:part];
        }
    }
    [dirs addObject:@"/usr/share/dictd"];
    [dirs addObject:@"/usr/local/share/dictd"];
    [dirs addObject:[NSHomeDirectory() stringByAppendingPathComponent:@".local/share/dictd"]];

    [self loadDictionariesFromDirectories:dirs];

    if ([databases count] == 0) {
        // Load bundled minimal offline glossary so the app stays informative even without dict-wn/dict-gcide
        NSString *resIdx = [[NSBundle mainBundle] pathForResource:@"fallback" ofType:@"index"];
        NSString *resDict = [[NSBundle mainBundle] pathForResource:@"fallback" ofType:@"dict"];
        if (resIdx && resDict && [self addDatabaseWithId:@"fallback" indexPath:resIdx dataPath:resDict]) {
            usingFallbackOnly = YES;
            NSLog(@"LumenDictionary using bundled fallback glossary (%lu entries)",
                  (unsigned long)[[databases lastObject] entryCount]);
        }
    }
}

- (NSArray *)unavailable { return unavailable; }
- (NSArray *)databases { return databases; }
- (BOOL)usingFallbackOnly { return usingFallbackOnly; }

- (NSUInteger)totalEntryCount {
    NSUInteger sum = 0;
    for (LMDictDatabase *db in databases) {
        sum += [db entryCount];
    }
    return sum;
}

- (NSArray *)lookupWord:(NSString *)word filterDictId:(NSString *)dictId {
    NSString *trimmed = [word stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    if (![trimmed length]) return [NSArray array];

    NSMutableArray *all = [NSMutableArray array];
    for (LMDictDatabase *db in databases) {
        if ([dictId length] && ![dictId isEqualToString:@"all"] && ![[db dictId] isEqualToString:dictId]) {
            continue;
        }
        [all addObjectsFromArray:[db lookupExact:trimmed]];
    }
    return all;
}

static void addStem(NSMutableArray *found, NSString *word, NSUInteger drop, NSString *ending, NSUInteger start) {
    NSUInteger kept = [word length]-drop;
    if (kept-start+[ending length] > 1)
        [found addObject:[[word substringToIndex:kept] stringByAppendingString:ending]];
}

// Base forms of the last word, best guess first. Keep in step with _stems in desktop/reference_mcp.py.
static NSArray *stemsOf(NSString *word) {
    NSRange space = [word rangeOfString:@" " options:NSBackwardsSearch];
    NSUInteger start = space.length ? NSMaxRange(space) : 0;
    NSString *low = [[word substringFromIndex:start] lowercaseString];
    NSMutableArray *found = [NSMutableArray array];
    if ([low hasSuffix:@"'s"]) addStem(found,word,2,@"",start);
    else if ([low hasSuffix:@"s'"]) { addStem(found,word,1,@"",start); addStem(found,word,2,@"",start); }
    else if ([low hasSuffix:@"ies"]) { addStem(found,word,3,@"y",start); addStem(found,word,1,@"",start); }
    else if ([low hasSuffix:@"s"] && ![low hasSuffix:@"ss"]) {
        addStem(found,word,1,@"",start);
        if ([low hasSuffix:@"es"]) addStem(found,word,2,@"",start);
    }
    else if ([low hasSuffix:@"ied"]) addStem(found,word,3,@"y",start);
    else if ([low hasSuffix:@"ed"] || [low hasSuffix:@"ing"]) {
        NSUInteger drop = [low hasSuffix:@"ed"] ? 2 : 3, left = [low length]-drop;
        addStem(found,word,drop,@"e",start);
        addStem(found,word,drop,@"",start);
        if (left > 2 && [low characterAtIndex:left-1] == [low characterAtIndex:left-2]) addStem(found,word,drop+1,@"",start);
    }
    return found;
}

// “naïve” and “café” are filed under their plain letters.
static NSString *unaccented(NSString *word) {
    NSMutableString *plain = [NSMutableString string];
    NSString *parts = [word decomposedStringWithCanonicalMapping];
    for (NSUInteger i = 0; i < [parts length]; i++) {
        unichar c = [parts characterAtIndex:i];
        if (c < 0x300 || c > 0x36f) [plain appendString:[NSString stringWithCharacters:&c length:1]];
    }
    return plain;
}

static NSInteger closerFirst(id a, id b, void *scores) {
    NSComparisonResult order = [[(id)scores objectForKey:a] compare:[(id)scores objectForKey:b]];
    return order ?: [a compare:b];
}

- (NSString *)bestHeadwordFor:(NSString *)word filterDictId:(NSString *)dictId {
    NSString *plain = [word stringByReplacingOccurrencesOfString:@"\u2019" withString:@"'"];
    if ([plain hasPrefix:@"00-"]) return nil;
    NSMutableArray *candidates = [NSMutableArray arrayWithObject:plain];
    [candidates addObjectsFromArray:stemsOf(plain)];
    NSString *bare = unaccented(plain);
    if (![bare isEqual:plain]) {
        [candidates addObject:bare];
        [candidates addObjectsFromArray:stemsOf(bare)];
    }
    for (NSString *candidate in candidates) {
        LMDictDefinition *found = [[self lookupWord:candidate filterDictId:dictId] firstObject];
        if (found) return [found headword];
    }
    return nil;
}

- (NSArray *)searchQuery:(NSString *)query filterDictId:(NSString *)dictId limit:(NSUInteger)limit {
    NSString *trimmed = [[query stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]]
        stringByReplacingOccurrencesOfString:@"\u2019" withString:@"'"];
    if (![trimmed length]) return [NSArray array];

    NSMutableArray *order = [NSMutableArray array];
    NSMutableDictionary *displayWord = [NSMutableDictionary dictionary];
    NSMutableDictionary *badgeMap = [NSMutableDictionary dictionary];

    // Each source contributes up to limit distinct candidates per pass. Merge
    // before truncation so a later exact hit and all its badges survive.
    for (int pass = 0; pass < 2; pass++) {
        if (pass && ([order count] >= MIN(limit, 12) || [trimmed length] < 3)) break;
        NSMutableArray *keys = [NSMutableArray array];
        for (LMDictDatabase *db in databases) {
            if ([dictId length] && ![dictId isEqual:@"all"] && ![[db dictId] isEqual:dictId]) continue;
            NSArray *hits = pass ? [db searchSubstring:trimmed limit:limit] : [db searchPrefix:trimmed limit:limit];
            for (NSString *hw in hits) {
                NSString *key = [hw lowercaseString];
                NSMutableArray *badges = [badgeMap objectForKey:key];
                if (!badges) {
                    [keys addObject:key];
                    [displayWord setObject:hw forKey:key];
                    badges = [NSMutableArray array];
                    [badgeMap setObject:badges forKey:key];
                }
                if (![badges containsObject:[db shortBadge]]) [badges addObject:[db shortBadge]];
            }
        }
        [keys sortUsingSelector:@selector(compare:)];
        [order addObjectsFromArray:keys];
    }
    NSString *bare = [order count] ? trimmed : unaccented(trimmed);
    if (![bare isEqual:trimmed]) return [self searchQuery:bare filterDictId:dictId limit:limit];
    if ([order count] > limit) [order removeObjectsInRange:NSMakeRange(limit, [order count]-limit)];

    NSMutableArray *results = [NSMutableArray arrayWithCapacity:[order count]];
    for (NSString *key in order) {
        [results addObject:[LMDictSearchHit hitWithHeadword:[displayWord objectForKey:key]
                                                     badges:[badgeMap objectForKey:key]]];
    }
    return results;
}

- (NSArray *)wordsCloseTo:(NSString *)query filterDictId:(NSString *)dictId limit:(NSUInteger)limit {
    NSString *trimmed = [unaccented([query stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]])
        stringByReplacingOccurrencesOfString:@"\u2019" withString:@"'"];
    NSMutableDictionary *scores = [NSMutableDictionary dictionary];
    for (LMDictDatabase *db in databases) {
        if ([dictId length] && ![dictId isEqual:@"all"] && ![[db dictId] isEqual:dictId]) continue;
        [db addWordsCloseTo:trimmed to:scores];
    }
    // “mountains” is not a spelling slip.
    NSString *base = [[self bestHeadwordFor:trimmed filterDictId:dictId] lowercaseString];
    if (base) [scores setObject:[NSNumber numberWithInt:0] forKey:base];
    NSArray *close = [[scores allKeys] sortedArrayUsingFunction:closerFirst context:scores];
    NSMutableArray *results = [NSMutableArray array];
    for (NSString *key in close) {
        if ([results count] >= limit) break;
        NSMutableArray *badges = [NSMutableArray array];
        NSString *shown = key;
        for (LMDictDefinition *found in [self lookupWord:key filterDictId:dictId]) {
            if (![badges count]) shown = [found headword];
            if (![badges containsObject:[found shortBadge]]) [badges addObject:[found shortBadge]];
        }
        if ([badges count]) [results addObject:[LMDictSearchHit hitWithHeadword:shown badges:badges]];
    }
    return results;
}

- (NSString *)randomWordFromDictId:(NSString *)dictId {
    for (LMDictDatabase *db in databases) {
        if ([dictId length] && ![dictId isEqualToString:@"all"] && ![[db dictId] isEqualToString:dictId]) {
            continue;
        }
        NSString *w = [db randomHeadword];
        if ([w length]) return w;
    }
    return @"luminous";
}

- (NSArray *)featuredWords {
    return [NSArray arrayWithObjects:
        @"luminous", @"algorithm", @"ephemeral", @"serendipity",
        @"solstice", @"labyrinth", @"verisimilitude", @"calligraphy", nil];
}

@end
