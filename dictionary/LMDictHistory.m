// SPDX-License-Identifier: GPL-2.0-or-later
#import "LMDictHistory.h"
#include <stdlib.h>

static const NSUInteger kMaxRecent = 100;

@implementation LMDictHistory

+ (NSString *)defaultStatePath {
    const char *override = getenv("LUMEN_DICT_STATE");
    if (override && override[0]) {
        return [NSString stringWithUTF8String:override];
    }
    const char *xdg = getenv("XDG_CONFIG_HOME");
    NSString *base = (xdg && xdg[0])
        ? [NSString stringWithUTF8String:xdg]
        : [NSHomeDirectory() stringByAppendingPathComponent:@".config"];
    return [[base stringByAppendingPathComponent:@"lumenstep"]
            stringByAppendingPathComponent:@"dictionary.plist"];
}

- (id)init {
    return [self initWithStatePath:[LMDictHistory defaultStatePath]];
}

- (id)initWithStatePath:(NSString *)path {
    self = [super init];
    if (!self) return nil;
    navStack = [[NSMutableArray alloc] init];
    navIndex = -1;
    recentWords = [[NSMutableArray alloc] init];
    favorites = [[NSMutableArray alloc] init];
    statePath = [path copy];
    [self loadState];
    return self;
}

- (void)dealloc {
    [navStack release];
    [recentWords release];
    [favorites release];
    [statePath release];
    [super dealloc];
}

- (void)recordVisit:(NSString *)word {
    NSString *trimmed = [word stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    if (![trimmed length]) return;

    // Update back/forward stack cleanly (avoiding upstream HistoryManager range bug)
    if (navIndex >= 0 && (NSUInteger)navIndex < [navStack count]) {
        NSString *cur = [navStack objectAtIndex:(NSUInteger)navIndex];
        if ([cur caseInsensitiveCompare:trimmed] == NSOrderedSame) {
            return;
        }
        NSUInteger dropStart = (NSUInteger)(navIndex + 1);
        if (dropStart < [navStack count]) {
            [navStack removeObjectsInRange:NSMakeRange(dropStart, [navStack count] - dropStart)];
        }
    }
    [navStack addObject:trimmed];
    navIndex = (NSInteger)[navStack count] - 1;

    // Update deduplicated recent list (most recent first)
    for (NSInteger i = (NSInteger)[recentWords count] - 1; i >= 0; i--) {
        if ([[recentWords objectAtIndex:(NSUInteger)i] caseInsensitiveCompare:trimmed] == NSOrderedSame) {
            [recentWords removeObjectAtIndex:(NSUInteger)i];
        }
    }
    [recentWords insertObject:trimmed atIndex:0];
    while ([recentWords count] > kMaxRecent) {
        [recentWords removeLastObject];
    }
    [self saveState];
}

- (NSString *)currentWord {
    if (navIndex < 0 || (NSUInteger)navIndex >= [navStack count]) return nil;
    return [navStack objectAtIndex:(NSUInteger)navIndex];
}

- (BOOL)canGoBack {
    return navIndex > 0;
}

- (BOOL)canGoForward {
    return navIndex >= 0 && (NSUInteger)(navIndex + 1) < [navStack count];
}

- (NSString *)goBack {
    if (![self canGoBack]) return nil;
    navIndex--;
    return [navStack objectAtIndex:(NSUInteger)navIndex];
}

- (NSString *)goForward {
    if (![self canGoForward]) return nil;
    navIndex++;
    return [navStack objectAtIndex:(NSUInteger)navIndex];
}

- (NSArray *)recentWords { return recentWords; }

- (void)clearHistory {
    [recentWords removeAllObjects];
    NSString *cur = [[self currentWord] retain];
    [navStack removeAllObjects];
    navIndex = -1;
    if (cur) {
        [navStack addObject:cur];
        navIndex = 0;
        [cur release];
    }
    [self saveState];
}

- (NSArray *)favorites { return favorites; }

- (NSInteger)indexOfFavorite:(NSString *)word {
    if (![word length]) return -1;
    for (NSUInteger i = 0; i < [favorites count]; i++) {
        if ([[favorites objectAtIndex:i] caseInsensitiveCompare:word] == NSOrderedSame) {
            return (NSInteger)i;
        }
    }
    return -1;
}

- (BOOL)isFavorite:(NSString *)word {
    return [self indexOfFavorite:word] >= 0;
}

- (BOOL)toggleFavorite:(NSString *)word {
    NSString *trimmed = [word stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    if (![trimmed length]) return NO;
    NSInteger idx = [self indexOfFavorite:trimmed];
    BOOL added = NO;
    if (idx >= 0) {
        [favorites removeObjectAtIndex:(NSUInteger)idx];
        added = NO;
    } else {
        [favorites insertObject:trimmed atIndex:0];
        added = YES;
    }
    [self saveState];
    return added;
}

- (void)saveState {
    if (![statePath length]) return;
    NSString *dir = [statePath stringByDeletingLastPathComponent];
    [[NSFileManager defaultManager] createDirectoryAtPath:dir
                              withIntermediateDirectories:YES
                                               attributes:nil
                                                    error:NULL];
    NSDictionary *root = [NSDictionary dictionaryWithObjectsAndKeys:
        recentWords, @"history",
        favorites, @"favorites",
        nil];
    [root writeToFile:statePath atomically:YES];
}

- (void)loadState {
    if (![statePath length]) return;
    NSDictionary *root = [NSDictionary dictionaryWithContentsOfFile:statePath];
    if (![root isKindOfClass:[NSDictionary class]]) return;
    NSArray *h = [root objectForKey:@"history"];
    if ([h isKindOfClass:[NSArray class]]) {
        [recentWords removeAllObjects];
        for (id obj in h) {
            if ([obj isKindOfClass:[NSString class]] && [(NSString *)obj length]) {
                [recentWords addObject:obj];
                if ([recentWords count] >= kMaxRecent) break;
            }
        }
    }
    NSArray *f = [root objectForKey:@"favorites"];
    if ([f isKindOfClass:[NSArray class]]) {
        [favorites removeAllObjects];
        for (id obj in f) {
            if ([obj isKindOfClass:[NSString class]] && [(NSString *)obj length]) {
                [favorites addObject:obj];
            }
        }
    }
}

@end
