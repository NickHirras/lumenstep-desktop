// SPDX-License-Identifier: GPL-2.0-or-later
#import <Foundation/Foundation.h>
#import "NSScanner+Base64Encoding.h"
#import "LMDictStore.h"
#import "LMDictHistory.h"
#import "LMDictFormatter.h"
#include <stdio.h>
#include <string.h>

@interface MockLinkView : NSObject {
    NSDictionary *linkAttrs;
}
- (void)setLinkTextAttributes:(NSDictionary *)attrs;
- (NSDictionary *)linkTextAttributes;
@end
@implementation MockLinkView
- (void)dealloc { [linkAttrs release]; [super dealloc]; }
- (void)setLinkTextAttributes:(NSDictionary *)attrs { [attrs retain]; [linkAttrs release]; linkAttrs = attrs; }
- (NSDictionary *)linkTextAttributes { return linkAttrs; }
@end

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

static NSString *clean(NSString *body) {
    LMDictDefinition *def = [LMDictDefinition definitionWithHeadword:@"x" dictId:@"gcide" dictName:@"GCIDE"
                                                          shortBadge:@"GCIDE" rawBody:body];
    NSString *text = [LMDictFormatter plainTextForDefinitions:[NSArray arrayWithObject:def] word:nil];
    return [[text substringFromIndex:[@"[GCIDE]\n" length]]
        stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
}

static void checkClean(NSString *body, NSString *expected) {
    NSString *actual = clean(body);
    check([actual isEqualToString:expected],
          [[NSString stringWithFormat:@"clean \"%@\" gave \"%@\"", body, actual] UTF8String]);
}

static void fixture(NSString *path, NSString *contents) {
    check([contents writeToFile:[@"/tmp/dict-fixture" stringByAppendingPathComponent:path]
        atomically:YES encoding:NSUTF8StringEncoding error:NULL], "write disposable dictionary");
}

static void checkSources(void) {
    [[NSFileManager defaultManager] createDirectoryAtPath:@"/tmp/dict-fixture"
        withIntermediateDirectories:YES attributes:nil error:NULL];
    fixture(@"a.dict",@"hello");
    fixture(@"b.dict",@"world");
    fixture(@"a.index",@"alpha\tA\tF\nAlpha\tA\tF\nalpine\tA\tF\n");
    fixture(@"b.index",@"alp\tA\tF\nalpha\tA\tF\n");
    fixture(@"missing.index",@"ghost\tA\tF\n");
    fixture(@"bad.index",@"too long\tA\tG\nbroken\t!\tA\n00-database-short\tA\tB\n");
    fixture(@"bad.dict",@"short");
    fixture(@"zip.index",@"ghost\tA\tF\n");
    fixture(@"zip.dict.dz",@"not a compressed payload");
    LMDictStore *local = [[[LMDictStore alloc] init] autorelease];
    [local loadDictionariesFromDirectories:[NSArray arrayWithObject:@"/tmp/dict-fixture"]];
    check([[local unavailable] count] == 3 && [[local databases] count] == 2,
        "missing, malformed and metadata-only sources do not mask working sources");
    NSArray *rows = [local searchQuery:@" alp " filterDictId:@"all" limit:1];
    check([[[rows firstObject] headword] isEqual:@"alp"], "later exact match outranks a full prefix page");
    rows = [local searchQuery:@"alp" filterDictId:@"a" limit:2];
    check([rows count] == 2 && [[rows.lastObject headword] isEqual:@"alpine"], "duplicate senses do not consume the limit");
    rows = [local searchQuery:@"lph" filterDictId:@"all" limit:1];
    check([rows count] == 1 && [[[rows firstObject] badges] count] == 2, "all sources attributed for substring");
    check(![[local searchQuery:@"ghost" filterDictId:@"all" limit:80] count], "no phantom search hits");
    check(![[local lookupWord:@"alp" filterDictId:@"a"] count], "no fallback to an unrelated source");
    BOOL valid = YES;
    lmDictDecodeBase64Bytes("////////////",12,&valid);
    check(!valid, "offset overflow is rejected");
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

    checkSources();

    // 2. Real Debian offline dict-wn + dict-gcide (.dict.dz) tests
    LMDictStore *store = [[[LMDictStore alloc] init] autorelease];
    [store loadDefaultDictionaries];
    check([[store databases] count] >= 2, "Loaded >= 2 real Debian dictionaries (wn + gcide)");
    check(![store usingFallbackOnly], "Not using fallback-only when dict-wn/dict-gcide installed");
    check([[store bestHeadwordFor:@"na\u00efve" filterDictId:@"wn"] isEqual:@"naive"], "An accent does not hide a word");
    check([[store bestHeadwordFor:@"cafe\u0301s" filterDictId:@"wn"] length] > 0, "Nor does a combining accent or a plural");
    check([[store searchQuery:@"na\u00efve" filterDictId:@"wn" limit:10] count] > 0, "Search finds an accented word");
    check([[store searchQuery:@"cat\u2019s cradle" filterDictId:@"wn" limit:10] count] > 0, "Search takes a curly apostrophe");
    NSArray *close = [store wordsCloseTo:@"recieve" filterDictId:@"all" limit:8];
    check([[[close firstObject] headword] isEqual:@"receive"] && [close count] <= 8, "Swapped letters lead to the word");
    check([[[[store wordsCloseTo:@"representtion" filterDictId:@"all" limit:8] firstObject] headword] isEqual:@"representation"],
        "A missing letter leads to the word");
    check([[[[store wordsCloseTo:@"mountains" filterDictId:@"wn" limit:8] firstObject] headword] isEqual:@"mountain"], "A plural leads to its base form");
    check(![[store wordsCloseTo:@"zzzzzzxx" filterDictId:@"all" limit:8] count], "Nothing is close to noise");
    NSDate *started = [NSDate date];
    [store wordsCloseTo:@"definatelly" filterDictId:@"all" limit:8];
    check(-[started timeIntervalSinceNow] < 1, "Close words are found while a person waits");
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
    for (NSArray *pair in [NSArray arrayWithObjects:
        [NSArray arrayWithObjects:@"harbors",@"harbor",nil],[NSArray arrayWithObjects:@"berries",@"berry",nil],
        [NSArray arrayWithObjects:@"jogged",@"jog",nil],[NSArray arrayWithObjects:@"ice creams",@"ice cream",nil],
        [NSArray arrayWithObjects:@"glasses",@"glasses",nil],nil]) {
        NSString *best = [store bestHeadwordFor:[pair objectAtIndex:0] filterDictId:@"wn"];
        check([best caseInsensitiveCompare:[pair objectAtIndex:1]] == NSOrderedSame,
            [[NSString stringWithFormat:@"best headword for %@ gave %@",[pair objectAtIndex:0],best] UTF8String]);
    }
    check([[store bestHeadwordFor:@"PARIS" filterDictId:@"all"] isEqual:@"Paris"], "headword keeps the entry's casing");
    for (NSString *none in [NSArray arrayWithObjects:@"zzyzxq",@"'s",@"ings",@"00-database-info",@"",nil])
        check(![store bestHeadwordFor:none filterDictId:@"wn"], "no headword for an unknown word");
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

    // GCIDE etymologies with lost Greek words
    NSString *algorithm = nil;
    for (LMDictDefinition *d in [store lookupWord:@"algorithm" filterDictId:@"gcide"])
        if ([[d rawBody] rangeOfString:@"Khow"].location != NSNotFound) algorithm = clean([d rawBody]);
    check([algorithm rangeOfString:@"connection with Greek \u201cnumber\u201d.]"].location != NSNotFound,
          "algorithm keeps the gloss of its lost Greek word");
    check(algorithm && [algorithm rangeOfString:@"\n\n\n"].location == NSNotFound, "No runs of blank lines");
    checkClean(@"n. [Gr. ???????????: cf. F.\n   calligraphie.]", @"n. [Greek: cf. F. calligraphie.]");
    checkClean(@"n. [Gr. ? far off + ? sound.]", @"n. [Greek \u201cfar off\u201d + \u201csound\u201d.]");
    checkClean(@"a. [Gr. ?, fr. ?. See {Anomia}.]", @"a. [Greek. See {Anomia}.]");
    checkClean(@"n. [Gr. ?, ?, a quail.]", @"n. [Greek \u201ca quail\u201d.]");
    checkClean(@"n. [L. labyrinthus, Gr. laby`rinthos:\n   cf. F. labyrinthe.]",
               @"n. [L. labyrinthus, Gr. laby`rinthos:\n   cf. F. labyrinthe.]");
    checkClean(@"Who will show us any good ? --Ps. iv. 6.", @"Who will show us any good ? --Ps. iv. 6.");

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
    check([[hist wordInDirection:-1] isEqual:@"algorithm"] && ![hist wordInDirection:1] &&
          [[hist currentWord] isEqual:@"serendipity"], "Preview Back without moving the reading position");
    check([[hist goBack] isEqualToString:@"algorithm"], "goBack -> algorithm");
    check([[hist wordInDirection:1] isEqual:@"serendipity"], "Preview Forward after going back");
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

    [reloaded recordVisit:@"algorithm" source:@"wn"];
    [reloaded remember:[NSDictionary dictionaryWithObject:[NSNumber numberWithInt:421] forKey:@"character"]];
    [reloaded recordVisit:@"algorithm" source:@"gcide"];
    check([[reloaded goBack] isEqual:@"algorithm"] && [[[reloaded visit] objectForKey:@"source"] isEqual:@"wn"] &&
          [[[reloaded visit] objectForKey:@"character"] intValue] == 421, "same headword in different sources retains position");
    [reloaded saveState];
    LMDictHistory *resume = [[[LMDictHistory alloc] initWithStatePath:tmpState] autorelease];
    check([[[resume resume] objectForKey:@"character"] intValue] == 421, "reading position survives relaunch");
    [reloaded clearHistory];
    resume = [[[LMDictHistory alloc] initWithStatePath:tmpState] autorelease];
    check(![resume resume] && ![[resume recentWords] count] && [resume isFavorite:@"luminous"],
        "clear removes the checkpoint and leaves favorites intact");
    LMDictHistory *blocked = [[[LMDictHistory alloc] initWithStatePath:@"/proc/no-dict-write"] autorelease];
    [blocked toggleFavorite:@"algorithm"];
    check([blocked saveFailed] && [blocked isFavorite:@"algorithm"], "failed save keeps in-memory changes");
    [[NSFileManager defaultManager] removeItemAtPath:tmpState error:NULL];

    // 4. Dark & Light link contrast verification (LMConfigureTextViewLinks / no #0000ff)
    LMPalette darkPal = LMPaletteForAppearance((LMAppearance){.dark = YES, .tinted = NO, .accent = LMDefaultAccentHex});
    LMPalette lightPal = LMPaletteForAppearance((LMAppearance){.dark = NO, .tinted = NO, .accent = LMDefaultAccentHex});
    check(darkPal.accentText != 0x0000ff && LMContrastRatio(darkPal.accentText, darkPal.controlBg) >= 4.5,
          "Dark mode cross-reference link color meets >= 4.5:1 contrast and never uses #0000ff");
    check(LMContrastRatio(lightPal.accentText, lightPal.controlBg) >= 4.5,
          "Light mode cross-reference link color meets >= 4.5:1 contrast");
    MockLinkView *linkProbe = [[[MockLinkView alloc] init] autorelease];
    LMConfigureTextViewLinks((NSTextView *)linkProbe, darkPal);
    NSColor *linkFg = [[linkProbe linkTextAttributes] objectForKey:NSForegroundColorAttributeName];
    check([LMHexFromColor(linkFg) caseInsensitiveCompare:@"#0000FF"] != NSOrderedSame,
          "LMConfigureTextViewLinks overrides default #0000ff link styling on NSTextView");

    [pool drain];

    printf("Dictionary unit tests: %d passed, %d failed\n", gPass, gFail);
    return gFail == 0 ? 0 : 1;
}
