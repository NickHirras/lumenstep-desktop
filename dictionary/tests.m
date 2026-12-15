// SPDX-License-Identifier: GPL-2.0-or-later
#import <Foundation/Foundation.h>
#import "NSScanner+Base64Encoding.h"
#import "LMDictStore.h"
#import "LMDictHistory.h"
#include <stdio.h>
#include <string.h>

static int gPass = 0;
static int gFail = 0;

static void check(BOOL cond, const char *desc) {
    if (cond) {
        gPass++;
    } else {
        gFail++;
        fprintf(stderr, "FAIL: %s\n", desc);
    }
}

int main(void) {
    NSAutoreleasePool *pool = [[NSAutoreleasePool alloc] init];

    // 1. Upstream DictionaryReader Base64 decoding tests
    check(indexInB64('A') == 0, "indexInB64('A') == 0");
    check(indexInB64('Z') == 25, "indexInB64('Z') == 25");
    check(indexInB64('a') == 26, "indexInB64('a') == 26");
    check(indexInB64('0') == 52, "indexInB64('0') == 52");
    check(indexInB64('+') == 62, "indexInB64('+') == 62");
    check(indexInB64('/') == 63, "indexInB64('/') == 63");

    NSScanner *sc = [NSScanner scannerWithString:@"BA"];
    int val = -1;
    check([sc scanBase64Int:&val] && val == 64, "NSScanner scanBase64Int 'BA' == 64");

    BOOL valid = NO;
    uint64_t b64v = lmDictDecodeBase64Bytes("B", 1, &valid);
    check(valid && b64v == 1, "lmDictDecodeBase64Bytes 'B' == 1");
    b64v = lmDictDecodeBase64Bytes("BNx", 3, &valid);
    check(valid && b64v == (1ULL * 64 * 64 + 13ULL * 64 + 49ULL), "lmDictDecodeBase64Bytes 'BNx'");

    // 2. Real Debian offline dict-wn + dict-gcide (.dict.dz) tests
    LMDictStore *store = [[[LMDictStore alloc] init] autorelease];
    [store loadDefaultDictionaries];
    check([[store databases] count] >= 2, "Loaded >= 2 real Debian dictionaries (wn + gcide)");
    check(![store usingFallbackOnly], "Not using fallback-only when dict-wn/dict-gcide installed");
    check([store totalEntryCount] > 300000, "Indexed > 300,000 real offline entries");

    // Exact multi-dictionary lookup
    NSArray *lum = [store lookupWord:@"luminous" filterDictId:@"all"];
    check([lum count] >= 2, "Exact lookup 'luminous' returns entries from both wn and gcide");
    BOOL sawWN = NO, sawGCIDE = NO;
    for (LMDictDefinition *d in lum) {
        if ([[d dictId] isEqualToString:@"wn"] && [[d rawBody] rangeOfString:@"radiant"].location != NSNotFound) sawWN = YES;
        if ([[d dictId] isEqualToString:@"gcide"] && [[d rawBody] rangeOfString:@"Shining"].location != NSNotFound) sawGCIDE = YES;
    }
    check(sawWN, "WordNet dictzip random-access read of 'luminous' contains expected definition");
    check(sawGCIDE, "GCIDE dictzip random-access read of 'luminous' contains expected definition");

    // Case-insensitive lookup + filter by dictId
    NSArray *algoWN = [store lookupWord:@"ALGORITHM" filterDictId:@"wn"];
    check([algoWN count] == 1 && [[[algoWN objectAtIndex:0] dictId] isEqualToString:@"wn"],
          "Filtered case-insensitive lookup 'ALGORITHM' in wn");
    NSArray *serend = [store lookupWord:@"serendipity" filterDictId:@"all"];
    check([serend count] >= 1, "Lookup 'serendipity' succeeds offline");

    // Prefix search + deduplication + exact match promotion
    NSArray *hits = [store searchQuery:@"lumin" filterDictId:@"all" limit:25];
    check([hits count] >= 5, "Prefix search 'lumin' returns >= 5 matches");
    BOOL foundLuminous = NO;
    for (LMDictSearchHit *h in hits) {
        if ([[h headword] caseInsensitiveCompare:@"luminous"] == NSOrderedSame) {
            foundLuminous = YES;
            check([[h badges] count] >= 2, "Deduplicated hit 'luminous' aggregates WN + GCIDE badges");
        }
    }
    check(foundLuminous, "Prefix search 'lumin' includes 'luminous'");

    // Substring fallback search
    NSArray *subHits = [store searchQuery:@"rendipit" filterDictId:@"all" limit:20];
    check([subHits count] >= 1, "Substring search 'rendipit' finds matches");

    // Plain uncompressed .dict test (using bundled fallback)
    LMDictStore *plainStore = [[[LMDictStore alloc] init] autorelease];
    BOOL addedPlain = [plainStore addDatabaseWithId:@"fallback"
                                          indexPath:@"/work/build/dictionary/LumenDictionary.app/Resources/fallback.index"
                                           dataPath:@"/work/build/dictionary/LumenDictionary.app/Resources/fallback.dict"];
    check(addedPlain, "Plain uncompressed .dict database loads cleanly");
    NSArray *plainDefs = [plainStore lookupWord:@"solstice" filterDictId:@"all"];
    check([plainDefs count] == 1 &&
          [[[plainDefs objectAtIndex:0] rawBody] rangeOfString:@"highest or lowest point"].location != NSNotFound,
          "Plain uncompressed .dict lookup 'solstice' returns expected text");

    // 3. History & Favorites + persistence + back/forward branch truncation
    NSString *tmpState = @"/tmp/lumen-dict-test-state.plist";
    [[NSFileManager defaultManager] removeItemAtPath:tmpState error:NULL];
    LMDictHistory *hist = [[[LMDictHistory alloc] initWithStatePath:tmpState] autorelease];
    [hist recordVisit:@"luminous"];
    [hist recordVisit:@"algorithm"];
    [hist recordVisit:@"serendipity"];
    check([hist canGoBack] && ![hist canGoForward], "History at end of 3-item nav stack");
    check([[hist goBack] isEqualToString:@"algorithm"], "goBack -> algorithm");
    check([hist canGoForward], "canGoForward after goBack");
    check([[hist goBack] isEqualToString:@"luminous"], "goBack -> luminous");
    check(![hist canGoBack], "cannot goBack past start");
    check([[hist goForward] isEqualToString:@"algorithm"], "goForward -> algorithm");

    // Branch truncation after navigating to a new word from middle of stack
    [hist recordVisit:@"ephemeral"];
    check(![hist canGoForward], "Forward stack truncated cleanly after branching visit");
    check([[hist goBack] isEqualToString:@"algorithm"], "goBack from branch -> algorithm");

    // Favorites toggle & persistence
    check(![hist isFavorite:@"algorithm"], "algorithm initially not favorite");
    check([hist toggleFavorite:@"algorithm"] == YES, "toggleFavorite adds algorithm");
    check([hist isFavorite:@"ALGORITHM"], "isFavorite is case-insensitive");
    check([hist toggleFavorite:@"luminous"] == YES, "toggleFavorite adds luminous");

    LMDictHistory *reloaded = [[[LMDictHistory alloc] initWithStatePath:tmpState] autorelease];
    check([reloaded isFavorite:@"algorithm"] && [reloaded isFavorite:@"luminous"],
          "Favorites persisted across reload");
    check([[reloaded recentWords] count] >= 3, "Recent history persisted across reload");
    check([reloaded toggleFavorite:@"algorithm"] == NO && ![reloaded isFavorite:@"algorithm"],
          "toggleFavorite removes existing favorite");

    [[NSFileManager defaultManager] removeItemAtPath:tmpState error:NULL];
    [pool drain];

    printf("Dictionary unit tests: %d passed, %d failed\n", gPass, gFail);
    return gFail == 0 ? 0 : 1;
}
