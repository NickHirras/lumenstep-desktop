// SPDX-License-Identifier: GPL-2.0-or-later
#import "LMDictHistory.h"
#include <stdlib.h>
#include <math.h>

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
    [saved release];
    [super dealloc];
}

- (void)recordVisit:(NSString *)word {
    [self recordVisit:word source:@"all"];
}

- (void)recordVisit:(NSString *)word source:(NSString *)source {
    NSString *trimmed = [word stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    if (![trimmed length]) return;

    // Update back/forward stack cleanly (avoiding upstream HistoryManager range bug)
    if (navIndex >= 0 && (NSUInteger)navIndex < [navStack count]) {
        NSString *cur = [self currentWord];
        if ([cur caseInsensitiveCompare:trimmed] == NSOrderedSame && [[[self visit] objectForKey:@"source"] isEqual:source]) {
            return;
        }
        NSUInteger dropStart = (NSUInteger)(navIndex + 1);
        if (dropStart < [navStack count]) {
            [navStack removeObjectsInRange:NSMakeRange(dropStart, [navStack count] - dropStart)];
        }
    }
    [navStack addObject:[NSMutableDictionary dictionaryWithObjectsAndKeys:trimmed, @"word", source, @"source", nil]];
    if ([navStack count] > kMaxRecent) [navStack removeObjectAtIndex:0];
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

- (NSString *)currentWord { return [[self visit] objectForKey:@"word"]; }
- (BOOL)saveFailed { return saveFailed; }
- (NSDictionary *)resume {
    NSDictionary *reading = [saved objectForKey:@"reading"];
    if (![reading isKindOfClass:[NSDictionary class]]) return nil;
    for (NSString *key in [NSArray arrayWithObjects:@"word",@"source",@"query",nil]) {
        id value = [reading objectForKey:key];
        if (value && ![value isKindOfClass:[NSString class]]) return nil;
    }
    for (NSString *key in [NSArray arrayWithObjects:@"zoom",@"character",@"offset",@"tab",@"scroll",nil]) {
        id value = [reading objectForKey:key];
        if (value && (![value isKindOfClass:[NSNumber class]] || !isfinite([value doubleValue]))) return nil;
    }
    return reading;
}
- (void)remember:(NSDictionary *)context {
    if (navIndex >= 0) [[navStack objectAtIndex:navIndex] addEntriesFromDictionary:context];
}
- (NSDictionary *)visit {
    if (navIndex < 0 || (NSUInteger)navIndex >= [navStack count]) return nil;
    return [navStack objectAtIndex:(NSUInteger)navIndex];
}

- (NSString *)wordInDirection:(NSInteger)direction {
    if (direction == -1 ? ![self canGoBack] : direction != 1 || ![self canGoForward]) return nil;
    return [[navStack objectAtIndex:navIndex + direction] objectForKey:@"word"];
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
    return [self currentWord];
}

- (NSString *)goForward {
    if (![self canGoForward]) return nil;
    navIndex++;
    return [self currentWord];
}

- (NSArray *)recentWords { return recentWords; }

- (void)clearHistory {
    [recentWords removeAllObjects];
    [navStack removeAllObjects];
    navIndex = -1;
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
    NSMutableDictionary *root = saved ? [[saved mutableCopy] autorelease] : [NSMutableDictionary dictionary];
    [root setObject:recentWords forKey:@"history"];
    [root setObject:favorites forKey:@"favorites"];
    [root removeObjectForKey:@"reading"];
    if ([self visit]) [root setObject:[self visit] forKey:@"reading"];
    saveFailed = invalidState || ![root writeToFile:statePath atomically:YES];
}

- (void)loadState {
    if (![statePath length]) return;
    NSDictionary *root = [NSDictionary dictionaryWithContentsOfFile:statePath];
    if (![root isKindOfClass:[NSDictionary class]]) {
        invalidState = [[NSFileManager defaultManager] fileExistsAtPath:statePath];
        return;
    }
    [saved release];
    saved = [root copy];
    NSArray *h = [root objectForKey:@"history"];
    if ([h isKindOfClass:[NSArray class]]) {
        [recentWords removeAllObjects];
        for (id obj in h) {
            if ([obj isKindOfClass:[NSString class]] && [(NSString *)obj length] && ![recentWords containsObject:obj]) {
                [recentWords addObject:obj];
                if ([recentWords count] >= kMaxRecent) break;
            }
        }
    }
    NSArray *f = [root objectForKey:@"favorites"];
    if ([f isKindOfClass:[NSArray class]]) {
        [favorites removeAllObjects];
        for (id obj in f) {
            if ([obj isKindOfClass:[NSString class]] && [(NSString *)obj length] && ![favorites containsObject:obj]) {
                [favorites addObject:obj];
            }
        }
    }
}

@end
