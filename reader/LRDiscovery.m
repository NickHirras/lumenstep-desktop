// SPDX-License-Identifier: GPL-3.0-or-later
// Lumen Reader — Curated Starter Catalog, Feedly Search & Feedle Topic Feeds
#import "LRDiscovery.h"
#include <stdlib.h>

static NSString *gCatalogPathOverride = nil;
static LRStarterCatalog *gSharedCatalog = nil;

NSString *LRPercentEncodeQueryComponent(NSString *text) {
    if (![text length]) return @"";
    NSData *utf8 = [text dataUsingEncoding:NSUTF8StringEncoding];
    if (!utf8) return @"";
    const unsigned char *bytes = (const unsigned char *)[utf8 bytes];
    NSUInteger len = [utf8 length];
    NSMutableString *out = [NSMutableString stringWithCapacity:len * 2];
    for (NSUInteger i = 0; i < len; i++) {
        unsigned char b = bytes[i];
        BOOL unreserved = (b >= 'A' && b <= 'Z') || (b >= 'a' && b <= 'z') ||
                          (b >= '0' && b <= '9') || b == '-' || b == '_' || b == '.' || b == '~';
        if (unreserved) {
            [out appendFormat:@"%c", (char)b];
        } else {
            [out appendFormat:@"%%%02X", (unsigned int)b];
        }
    }
    return out;
}

static NSString *lrTrimString(id value) {
    if (![value isKindOfClass:[NSString class]]) return @"";
    return [(NSString *)value stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
}

@implementation LRDiscoveryCategory
- (id)initWithId:(NSString *)cid name:(NSString *)aName summary:(NSString *)aSummary feeds:(NSArray *)feedList {
    self = [super init];
    if (!self) return nil;
    categoryId = [cid copy];
    name = [aName copy];
    summary = [aSummary copy];
    feeds = [feedList copy];
    return self;
}
- (void)dealloc {
    [categoryId release];
    [name release];
    [summary release];
    [feeds release];
    [super dealloc];
}
- (NSString *)categoryId { return categoryId; }
- (NSString *)name { return name; }
- (NSString *)summary { return summary; }
- (NSArray *)feeds { return feeds; }
@end

@implementation LRStarterCatalog

+ (void)setCatalogPathOverride:(NSString *)path {
    [gCatalogPathOverride release];
    gCatalogPathOverride = [path copy];
    [gSharedCatalog release];
    gSharedCatalog = nil;
}

+ (NSString *)resolvedCatalogPath {
    NSFileManager *fm = [NSFileManager defaultManager];
    NSMutableArray *candidates = [NSMutableArray array];
    if ([gCatalogPathOverride length]) [candidates addObject:gCatalogPathOverride];
    const char *envPath = getenv("LUMEN_READER_CATALOG_PATH");
    if (envPath && envPath[0]) [candidates addObject:[NSString stringWithUTF8String:envPath]];
    NSString *bundled = [[NSBundle mainBundle] pathForResource:@"StarterCatalog" ofType:@"json"];
    if ([bundled length]) [candidates addObject:bundled];
    [candidates addObject:@"reader/Resources/StarterCatalog.json"];
    [candidates addObject:@"/work/reader/Resources/StarterCatalog.json"];
    for (NSString *path in candidates) {
        if ([fm isReadableFileAtPath:path]) return path;
    }
    return nil;
}

+ (LRStarterCatalog *)sharedCatalog {
    if (!gSharedCatalog) {
        NSString *path = [self resolvedCatalogPath];
        gSharedCatalog = [[self catalogFromPath:path] retain];
    }
    return gSharedCatalog;
}

+ (LRStarterCatalog *)catalogFromPath:(NSString *)path {
    LRStarterCatalog *cat = [[[LRStarterCatalog alloc] initWithPath:path] autorelease];
    return cat;
}

- (id)initWithPath:(NSString *)path {
    self = [super init];
    if (!self) return nil;
    NSMutableArray *parsedCats = [NSMutableArray array];
    NSMutableArray *parsedAll = [NSMutableArray array];
    NSMutableDictionary *byId = [NSMutableDictionary dictionary];
    NSMutableSet *seenURLs = [NSMutableSet set];
    NSMutableArray *essentialIds = [NSMutableArray array];

    NSData *data = [path length] ? [NSData dataWithContentsOfFile:path] : nil;
    NSDictionary *root = nil;
    if ([data length] > 0 && [data length] < (4 * 1024 * 1024)) {
        @try {
            id obj = [NSJSONSerialization JSONObjectWithData:data options:0 error:NULL];
            if ([obj isKindOfClass:[NSDictionary class]]) root = obj;
        } @catch (NSException *ex) {
            root = nil;
        }
    }

    NSArray *rawEss = [root objectForKey:@"essentials"];
    if ([rawEss isKindOfClass:[NSArray class]]) {
        for (id entry in rawEss) {
            NSString *eid = lrTrimString(entry);
            if ([eid length]) [essentialIds addObject:eid];
        }
    }

    NSArray *rawCats = [root objectForKey:@"categories"];
    if ([rawCats isKindOfClass:[NSArray class]]) {
        for (id rawCat in rawCats) {
            if (![rawCat isKindOfClass:[NSDictionary class]]) continue;
            NSString *cid = lrTrimString([rawCat objectForKey:@"id"]);
            NSString *cname = lrTrimString([rawCat objectForKey:@"name"]);
            NSString *csum = lrTrimString([rawCat objectForKey:@"summary"]);
            NSArray *rawFeeds = [rawCat objectForKey:@"feeds"];
            if (![cid length] || ![cname length] || ![rawFeeds isKindOfClass:[NSArray class]]) continue;

            NSMutableArray *catFeeds = [NSMutableArray array];
            for (id rawFeed in rawFeeds) {
                if (![rawFeed isKindOfClass:[NSDictionary class]]) continue;
                NSString *fid = lrTrimString([rawFeed objectForKey:@"id"]);
                NSString *title = lrTrimString([rawFeed objectForKey:@"title"]);
                NSString *furl = lrTrimString([rawFeed objectForKey:@"feedURL"]);
                NSString *surl = lrTrimString([rawFeed objectForKey:@"siteURL"]);
                NSString *desc = lrTrimString([rawFeed objectForKey:@"description"]);
                if (![title length] || ![LRStore isSafeWebURL:furl] || [seenURLs containsObject:furl]) continue;
                [seenURLs addObject:furl];
                LRDiscoveredFeed *df = [[[LRDiscoveredFeed alloc] init] autorelease];
                [df setFeedId:[fid length] ? fid : nil];
                [df setTitle:title];
                [df setFeedURL:furl];
                [df setSiteURL:[LRStore isSafeWebURL:surl] ? surl : nil];
                [df setSubtitle:desc];
                [df setSource:@"Curated"];
                [df setCategoryName:cname];
                [catFeeds addObject:df];
                [parsedAll addObject:df];
                if ([fid length] && ![byId objectForKey:fid]) [byId setObject:df forKey:fid];
            }
            if ([catFeeds count]) {
                LRDiscoveryCategory *dc = [[[LRDiscoveryCategory alloc] initWithId:cid name:cname summary:csum feeds:catFeeds] autorelease];
                [parsedCats addObject:dc];
            }
        }
    }

    NSMutableArray *essList = [NSMutableArray array];
    for (NSString *eid in essentialIds) {
        LRDiscoveredFeed *df = [byId objectForKey:eid];
        if (df) [essList addObject:df];
    }

    categories = [parsedCats copy];
    allFeeds = [parsedAll copy];
    essentialFeeds = [essList copy];
    return self;
}

- (void)dealloc {
    [categories release];
    [essentialFeeds release];
    [allFeeds release];
    [super dealloc];
}

- (NSArray *)categories { return categories; }
- (NSArray *)essentialFeeds { return essentialFeeds; }
- (NSArray *)allFeeds { return allFeeds; }

- (NSArray *)feedsForCategoryId:(NSString *)categoryId {
    if (![categoryId length] || [categoryId isEqualToString:@"essentials"]) {
        return essentialFeeds;
    }
    for (LRDiscoveryCategory *cat in categories) {
        if ([[cat categoryId] isEqualToString:categoryId]) return [cat feeds];
    }
    return [NSArray array];
}

- (NSArray *)searchLocalFeeds:(NSString *)query {
    NSString *trimmed = lrTrimString(query);
    if (![trimmed length]) return essentialFeeds;
    NSString *low = [trimmed lowercaseString];
    NSMutableArray *hits = [NSMutableArray array];
    for (LRDiscoveredFeed *df in allFeeds) {
        NSString *t = [[df title] lowercaseString] ?: @"";
        NSString *s = [[df subtitle] lowercaseString] ?: @"";
        NSString *c = [[df categoryName] lowercaseString] ?: @"";
        NSString *u = [[df siteURL] lowercaseString] ?: @"";
        if ([t rangeOfString:low].location != NSNotFound ||
            [s rangeOfString:low].location != NSNotFound ||
            [c rangeOfString:low].location != NSNotFound ||
            [u rangeOfString:low].location != NSNotFound) {
            [hits addObject:df];
        }
    }
    return hits;
}

@end

// ============================================================================
// LRDiscoveryService
// ============================================================================

static NSString *LRTrimTrailingSlash(NSString *base) {
    NSString *clean = lrTrimString(base);
    while ([clean hasSuffix:@"/"]) clean = [clean substringToIndex:[clean length] - 1];
    return clean;
}

static NSString *LRDirectoryBaseURL(void) {
    const char *env = getenv("LUMEN_READER_DIRECTORY_URL");
    if (env && env[0]) {
        NSString *over = LRTrimTrailingSlash([NSString stringWithUTF8String:env]);
        if ([LRStore isSafeWebURL:over]) return over;
    }
    return @"https://cloud.feedly.com";
}

static NSString *LRFeedleBaseURL(void) {
    const char *env = getenv("LUMEN_READER_FEEDLE_URL");
    if (env && env[0]) {
        NSString *over = LRTrimTrailingSlash([NSString stringWithUTF8String:env]);
        if ([LRStore isSafeWebURL:over]) return over;
    }
    return @"https://feedle.world";
}

static NSComparisonResult LRCompareFeedlyResults(id a, id b, void *ctx) {
    (void)ctx;
    BOOL aActive = [(LRDiscoveredFeed *)a velocity] > 0.0;
    BOOL bActive = [(LRDiscoveredFeed *)b velocity] > 0.0;
    if (aActive != bActive) return aActive ? NSOrderedAscending : NSOrderedDescending;
    NSInteger sa = [(LRDiscoveredFeed *)a subscribers];
    NSInteger sb = [(LRDiscoveredFeed *)b subscribers];
    if (sa != sb) return sa > sb ? NSOrderedAscending : NSOrderedDescending;
    return [[(LRDiscoveredFeed *)a title] caseInsensitiveCompare:[(LRDiscoveredFeed *)b title]];
}

@implementation LRDiscoveryService

- (id)initWithDelegate:(id<LRDiscoveryServiceDelegate>)aDelegate {
    self = [super init];
    if (!self) return nil;
    delegate = aDelegate;
    return self;
}

- (void)dealloc {
    [self cancel];
    [super dealloc];
}

- (BOOL)isSearching { return searching; }

- (void)cancel {
    activeToken++;
    searching = NO;
    [activeRequest cancel];
    [activeRequest release];
    activeRequest = nil;
}

+ (NSArray *)parseFeedlyJSONData:(NSData *)data {
    NSMutableArray *out = [NSMutableArray array];
    if (![data length] || [data length] > (4 * 1024 * 1024)) return out;
    id root = nil;
    @try {
        root = [NSJSONSerialization JSONObjectWithData:data options:0 error:NULL];
    } @catch (NSException *ex) {
        return out;
    }
    if (![root isKindOfClass:[NSDictionary class]]) return out;
    NSArray *items = [(NSDictionary *)root objectForKey:@"results"];
    if (![items isKindOfClass:[NSArray class]]) return out;

    NSMutableSet *seen = [NSMutableSet set];
    for (id entry in items) {
        if (![entry isKindOfClass:[NSDictionary class]]) continue;
        NSDictionary *dict = (NSDictionary *)entry;
        NSString *rawId = lrTrimString([dict objectForKey:@"feedId"]);
        if ([rawId hasPrefix:@"feed/"]) rawId = [rawId substringFromIndex:5];
        if (![LRStore isSafeWebURL:rawId] || [seen containsObject:rawId]) continue;
        [seen addObject:rawId];

        NSString *title = lrTrimString([dict objectForKey:@"title"]);
        if (![title length]) title = [[NSURL URLWithString:rawId] host] ?: rawId;
        NSString *desc = lrTrimString([dict objectForKey:@"description"]);
        NSString *site = lrTrimString([dict objectForKey:@"website"]);
        if (![LRStore isSafeWebURL:site]) site = nil;
        NSInteger subs = 0;
        id subObj = [dict objectForKey:@"subscribers"];
        if ([subObj respondsToSelector:@selector(integerValue)]) subs = MAX(0, [subObj integerValue]);
        double vel = 0.0;
        id velObj = [dict objectForKey:@"velocity"];
        if ([velObj respondsToSelector:@selector(doubleValue)]) vel = MAX(0.0, [velObj doubleValue]);

        LRDiscoveredFeed *df = [[[LRDiscoveredFeed alloc] init] autorelease];
        [df setTitle:title];
        [df setFeedURL:rawId];
        [df setSiteURL:site];
        [df setSubtitle:desc];
        [df setSource:@"Feedly"];
        [df setCategoryName:@"Subscriptions"];
        [df setSubscribers:subs];
        [df setVelocity:vel];
        [out addObject:df];
    }
    [out sortUsingFunction:LRCompareFeedlyResults context:NULL];
    return out;
}

+ (LRDiscoveredFeed *)feedleTopicFeedForQuery:(NSString *)query {
    NSString *trimmed = lrTrimString(query);
    if (![trimmed length]) return nil;
    NSString *encoded = LRPercentEncodeQueryComponent(trimmed);
    NSString *url = [NSString stringWithFormat:@"%@/rss/?query=%@", LRFeedleBaseURL(), encoded];
    if (![LRStore isSafeWebURL:url]) return nil;
    LRDiscoveredFeed *topic = [[[LRDiscoveredFeed alloc] init] autorelease];
    [topic setTitle:[NSString stringWithFormat:@"Follow \u201c%@\u201d as a topic feed", trimmed]];
    [topic setFeedURL:url];
    [topic setSiteURL:LRFeedleBaseURL()];
    [topic setSubtitle:@"Live blog and essay stream for this topic via Feedle"];
    [topic setSource:@"Feedle"];
    [topic setCategoryName:@"Topics"];
    return topic;
}

- (NSUInteger)searchOnlineForQuery:(NSString *)query offlineMode:(BOOL)offline {
    [self cancel];
    NSUInteger token = ++activeToken;
    NSString *trimmed = lrTrimString(query);
    if (![trimmed length]) {
        NSArray *ess = [[LRStarterCatalog sharedCatalog] essentialFeeds];
        [delegate discoveryService:self didFinishSearch:token query:@"" results:ess statusNote:nil isError:NO];
        return token;
    }

    NSString *typedURL = [LRStore webURLFromTyped:trimmed];
    NSArray *localHits = [[LRStarterCatalog sharedCatalog] searchLocalFeeds:trimmed];

    if (offline) {
        NSString *note = typedURL
            ? @"Reader is offline. Reconnect to look up feeds at this address."
            : @"Reader is offline. Showing built-in picks.";
        [delegate discoveryService:self didFinishSearch:token query:trimmed results:localHits statusNote:note isError:NO];
        return token;
    }

    LRCancelableRequest *req = [[LRCancelableRequest alloc] init];
    activeRequest = req;
    searching = YES;

    NSDictionary *job = [NSDictionary dictionaryWithObjectsAndKeys:
        [NSNumber numberWithUnsignedInteger:token], @"token",
        trimmed, @"query",
        typedURL ?: @"", @"typedURL",
        localHits ?: [NSArray array], @"local",
        req, @"req",
        [NSNumber numberWithBool:offline], @"offline",
        nil];
    [NSThread detachNewThreadSelector:@selector(searchWorkerMain:) toTarget:self withObject:job];
    return token;
}

- (void)searchWorkerMain:(NSDictionary *)job {
    NSAutoreleasePool *pool = [NSAutoreleasePool new];
    NSUInteger token = [[job objectForKey:@"token"] unsignedIntegerValue];
    NSString *query = [job objectForKey:@"query"];
    NSString *typedURL = [job objectForKey:@"typedURL"];
    NSArray *localHits = [job objectForKey:@"local"];
    LRCancelableRequest *req = [job objectForKey:@"req"];
    BOOL offline = [[job objectForKey:@"offline"] boolValue];

    NSMutableArray *merged = [NSMutableArray array];
    NSMutableSet *seen = [NSMutableSet set];
    NSString *note = nil;
    BOOL isErr = NO;

    if ([typedURL length]) {
        NSString *discErr = nil;
        NSArray *siteFeeds = [LRFeedFetcher discoverFeedsAtURL:typedURL offlineMode:offline cancelRequest:req error:&discErr];
        if (![req isCanceled]) {
            if ([siteFeeds count]) {
                [merged addObjectsFromArray:siteFeeds];
                for (LRDiscoveredFeed *df in siteFeeds) [seen addObject:[df feedURL]];
                note = [siteFeeds count] == 1
                    ? @"Found 1 feed at this address."
                    : [NSString stringWithFormat:@"Found %lu feeds at this address.", (unsigned long)[siteFeeds count]];
            } else {
                note = discErr ?: @"No feed was found at this address.";
                isErr = YES;
            }
            for (LRDiscoveredFeed *df in localHits) {
                if (![seen containsObject:[df feedURL]]) {
                    [seen addObject:[df feedURL]];
                    [merged addObject:df];
                }
            }
        }
    } else {
        for (LRDiscoveredFeed *df in localHits) {
            if (![seen containsObject:[df feedURL]]) {
                [seen addObject:[df feedURL]];
                [merged addObject:df];
            }
        }
        NSString *encoded = LRPercentEncodeQueryComponent(query);
        NSString *apiURL = [NSString stringWithFormat:@"%@/v3/search/feeds?query=%@&count=15",
                            LRDirectoryBaseURL(), encoded];
        NSInteger status = 0;
        NSString *fetchErr = nil;
        NSData *json = [LRFeedFetcher rawGETURL:apiURL maxBytes:(2 * 1024 * 1024) timeoutSeconds:10
                                           etag:nil lastModified:nil offlineMode:offline
                                   cancelHandle:req httpStatus:&status effectiveURL:NULL headers:NULL error:&fetchErr];
        if (![req isCanceled]) {
            NSUInteger feedlyCount = 0;
            BOOL ok = (json != nil && status >= 200 && status < 300);
            if (ok) {
                NSArray *remote = [LRDiscoveryService parseFeedlyJSONData:json];
                for (LRDiscoveredFeed *df in remote) {
                    if (![seen containsObject:[df feedURL]]) {
                        [seen addObject:[df feedURL]];
                        [merged addObject:df];
                        feedlyCount++;
                    }
                }
                if (feedlyCount > 0) {
                    note = [NSString stringWithFormat:@"Showing built-in picks, %lu Feedly match%@, and a Feedle topic feed.",
                            (unsigned long)feedlyCount, feedlyCount == 1 ? @"" : @"es"];
                } else {
                    note = @"No directory matches found. Try following this topic with Feedle below.";
                }
            } else {
                note = @"Online directory is unavailable right now. Showing built-in picks and topic feed.";
            }

            LRDiscoveredFeed *topic = [LRDiscoveryService feedleTopicFeedForQuery:query];
            if (topic && ![seen containsObject:[topic feedURL]]) {
                [merged addObject:topic];
            }
        }
    }

    NSDictionary *reply = [NSDictionary dictionaryWithObjectsAndKeys:
        [NSNumber numberWithUnsignedInteger:token], @"token",
        query, @"query",
        merged, @"results",
        note ?: @"", @"note",
        [NSNumber numberWithBool:isErr], @"isError",
        nil];
    if (![req isCanceled]) {
        [self performSelectorOnMainThread:@selector(deliverSearchReply:) withObject:reply waitUntilDone:NO];
    }
    [pool drain];
}

- (void)deliverSearchReply:(NSDictionary *)reply {
    NSUInteger token = [[reply objectForKey:@"token"] unsignedIntegerValue];
    if (token != activeToken) return;
    searching = NO;
    [activeRequest release];
    activeRequest = nil;
    NSString *note = [reply objectForKey:@"note"];
    [delegate discoveryService:self
               didFinishSearch:token
                         query:[reply objectForKey:@"query"]
                       results:[reply objectForKey:@"results"]
                    statusNote:[note length] ? note : nil
                       isError:[[reply objectForKey:@"isError"] boolValue]];
}

@end
