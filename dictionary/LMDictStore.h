// SPDX-License-Identifier: GPL-2.0-or-later
// Fast offline RFC 2229 DICT (.index + .dict.dz / .dict) engine for Lumen Dictionary.
#pragma once
#import <Foundation/Foundation.h>
#include <stdint.h>

@interface LMDictDefinition : NSObject {
    NSString *headword;
    NSString *dictId;
    NSString *dictName;
    NSString *shortBadge;
    NSString *rawBody;
}
+ (id)definitionWithHeadword:(NSString *)word
                      dictId:(NSString *)did
                    dictName:(NSString *)dname
                  shortBadge:(NSString *)badge
                     rawBody:(NSString *)body;
- (NSString *)headword;
- (NSString *)dictId;
- (NSString *)dictName;
- (NSString *)shortBadge;
- (NSString *)rawBody;
@end

@interface LMDictSearchHit : NSObject {
    NSString *headword;
    NSArray *badges;
}
+ (id)hitWithHeadword:(NSString *)word badges:(NSArray *)badgeList;
- (NSString *)headword;
- (NSArray *)badges;
@end

@interface LMDictDatabase : NSObject {
    NSString *dictId;
    NSString *displayName;
    NSString *shortBadge;
    NSString *indexPath;
    NSString *dataPath;
    BOOL isDictzip;
    BOOL isGzip;

    // In-memory compact index buffer
    char *indexBuf;
    size_t indexBufLen;
    void *entries;      // LMDictEntry *
    size_t entryCount;
    size_t userEntryCount;

    // Dictzip RA chunk table (if .dict.dz with RA FEXTRA)
    int fd;
    uint32_t chunkLength;
    uint32_t chunkCount;
    uint64_t *chunkOffsets;
    uint16_t *chunkSizes;
    uint64_t dataStartOffset;
}

- (id)initWithId:(NSString *)did
       indexPath:(NSString *)idxPath
        dataPath:(NSString *)datPath;
- (BOOL)openDatabase;

- (NSString *)dictId;
- (NSString *)displayName;
- (NSString *)shortBadge;
- (NSUInteger)entryCount;

- (NSArray *)lookupExact:(NSString *)word;
- (NSArray *)searchPrefix:(NSString *)prefix limit:(NSUInteger)limit;
- (NSArray *)searchSubstring:(NSString *)needle limit:(NSUInteger)limit;
- (NSString *)randomHeadword;
// Adds single words within a slip or two of `word`, under the score of each. Lower is closer.
- (void)addWordsCloseTo:(NSString *)word to:(NSMutableDictionary *)scores;

@end

@interface LMDictStore : NSObject {
    NSMutableArray *databases;
    BOOL usingFallbackOnly;
    NSMutableArray *unavailable;
}

- (id)init;
- (void)loadDefaultDictionaries;
- (void)loadDictionariesFromDirectories:(NSArray *)dirs;
- (BOOL)addDatabaseWithId:(NSString *)did indexPath:(NSString *)idxPath dataPath:(NSString *)datPath;

- (NSArray *)databases;
- (NSUInteger)totalEntryCount;
- (BOOL)usingFallbackOnly;
- (NSArray *)unavailable;

- (NSArray *)lookupWord:(NSString *)word filterDictId:(NSString *)dictId;
// The headword to show for a word: as written, or the base form of a plural or verb form.
- (NSString *)bestHeadwordFor:(NSString *)word filterDictId:(NSString *)dictId;
- (NSArray *)searchQuery:(NSString *)query filterDictId:(NSString *)dictId limit:(NSUInteger)limit;
// For a search that found nothing: the base form, then the words closest in spelling.
- (NSArray *)wordsCloseTo:(NSString *)query filterDictId:(NSString *)dictId limit:(NSUInteger)limit;
- (NSString *)randomWordFromDictId:(NSString *)dictId;
- (NSArray *)featuredWords;

@end
