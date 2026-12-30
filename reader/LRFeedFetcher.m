// SPDX-License-Identifier: GPL-3.0-or-later
// Lumen Reader — Safe Asynchronous HTTP/HTTPS Feed Fetcher & Discovery
#import "LRFeedFetcher.h"
#import "LRHTMLRenderer.h"
#import "../kit/LumenTask.h"
#include <stdlib.h>
#include <string.h>
#include <time.h>
#include <unistd.h>

@implementation LRDiscoveredFeed
- (void)dealloc {
    [title release];
    [feedURL release];
    [siteURL release];
    [subtitle release];
    [source release];
    [categoryName release];
    [feedId release];
    [super dealloc];
}
- (NSString *)title { return title; }
- (void)setTitle:(NSString *)v { [title release]; title = [v copy]; }
- (NSString *)feedURL { return feedURL; }
- (void)setFeedURL:(NSString *)v { [feedURL release]; feedURL = [v copy]; }
- (NSString *)siteURL { return siteURL; }
- (void)setSiteURL:(NSString *)v { [siteURL release]; siteURL = [v copy]; }
- (NSString *)subtitle { return subtitle; }
- (void)setSubtitle:(NSString *)v { [subtitle release]; subtitle = [v copy]; }
- (NSString *)source { return source; }
- (void)setSource:(NSString *)v { [source release]; source = [v copy]; }
- (NSString *)categoryName { return categoryName; }
- (void)setCategoryName:(NSString *)v { [categoryName release]; categoryName = [v copy]; }
- (NSString *)feedId { return feedId; }
- (void)setFeedId:(NSString *)v { [feedId release]; feedId = [v copy]; }
- (NSInteger)subscribers { return subscribers; }
- (void)setSubscribers:(NSInteger)v { subscribers = v; }
- (double)velocity { return velocity; }
- (void)setVelocity:(double)v { velocity = v; }
@end

@implementation LRCancelableRequest
- (BOOL)isCanceled {
    @synchronized(self) { return canceled; }
}
- (void)cancel {
    @synchronized(self) {
        canceled = YES;
        if ([transport isRunning]) [transport terminate];
    }
}
- (BOOL)launch:(NSTask *)task {
    @synchronized(self) {
        if (canceled) return NO;
        [task launch];
        transport = task;
        return YES;
    }
}
- (void)detach {
    @synchronized(self) { transport = nil; }
}
@end

@interface LRFetchResult (Internal)
- (void)setFeedId:(NSString *)v;
- (void)setFeedURL:(NSString *)v;
- (void)setSuccess:(BOOL)v;
- (void)setNotModified:(BOOL)v;
- (void)setHttpStatus:(NSInteger)v;
- (void)setEtag:(NSString *)v;
- (void)setLastModified:(NSString *)v;
- (void)setErrorMessage:(NSString *)v;
- (void)setParsedFeed:(LRParsedFeed *)v;
- (void)setFoundURL:(NSString *)v;
- (LRCancelableRequest *)request;
@end

@implementation LRFetchResult
- (id)init {
    self = [super init];
    if (self) request = [[LRCancelableRequest alloc] init];
    return self;
}
- (void)dealloc {
    [source release];
    [request release];
    [feedId release];
    [feedURL release];
    [etag release];
    [lastModified release];
    [errorMessage release];
    [parsedFeed release];
    [foundURL release];
    [super dealloc];
}
- (LRFeed *)source { return source; }
- (void)setSource:(LRFeed *)feed { [source release]; source = [feed retain]; }
- (LRCancelableRequest *)request { return request; }
- (BOOL)isCanceled { return [request isCanceled]; }
- (void)cancel { [request cancel]; }
- (NSString *)feedId { return feedId; }
- (NSString *)feedURL { return feedURL; }
- (BOOL)isSuccess { return success; }
- (BOOL)isNotModified { return notModified; }
- (NSInteger)httpStatus { return httpStatus; }
- (NSString *)etag { return etag; }
- (NSString *)lastModified { return lastModified; }
- (NSString *)errorMessage { return errorMessage; }
- (LRParsedFeed *)parsedFeed { return parsedFeed; }

- (void)setFeedId:(NSString *)v { [feedId release]; feedId = [v copy]; }
- (void)setFeedURL:(NSString *)v { [feedURL release]; feedURL = [v copy]; }
- (void)setSuccess:(BOOL)v { success = v; }
- (void)setNotModified:(BOOL)v { notModified = v; }
- (void)setHttpStatus:(NSInteger)v { httpStatus = v; }
- (void)setEtag:(NSString *)v { [etag release]; etag = [v copy]; }
- (void)setLastModified:(NSString *)v { [lastModified release]; lastModified = [v copy]; }
- (void)setErrorMessage:(NSString *)v { [errorMessage release]; errorMessage = [v copy]; }
- (NSString *)foundURL { return foundURL; }
- (void)setFoundURL:(NSString *)v { [foundURL release]; foundURL = [v copy]; }
- (void)setParsedFeed:(LRParsedFeed *)v { [parsedFeed release]; parsedFeed = [v retain]; }
@end

@interface LRFeedFetcher (Private)
- (void)pumpQueue;
+ (LRFetchResult *)performFetch:(LRFetchResult *)result etag:(NSString *)etag
                  lastModified:(NSString *)lastModified offlineMode:(BOOL)offline;
+ (LRFetchResult *)performFetch:(LRFetchResult *)result url:(NSString *)url etag:(NSString *)etag
                  lastModified:(NSString *)lastModified offlineMode:(BOOL)offline;
@end

@implementation LRFeedFetcher

- (id)initWithDelegate:(id<LRFeedFetcherDelegate>)aDelegate {
    self = [super init];
    if (!self) return nil;
    // GNUstep initializes its concrete XML parser on first construction.
    // On a worker that initializer can synchronously wait for the main
    // thread while holding the runtime lock needed by AppKit drawing.
    // Construct it here, before dispatching any real feed parsing.
    NSData *xml = [@"<rss/>" dataUsingEncoding:NSUTF8StringEncoding];
    [[[NSXMLParser alloc] initWithData:xml] release];
    delegate = aDelegate;
    pendingQueue = [[NSMutableArray alloc] init];
    running = [NSMutableArray new];
    maxConcurrent = 6;
    const char *off = getenv("LUMEN_READER_OFFLINE");
    offlineMode = (off && strcmp(off, "1") == 0);
    return self;
}

- (void)dealloc {
    [pendingQueue release];
    [running release];
    [super dealloc];
}

- (BOOL)isOfflineMode { return offlineMode; }
- (void)setOfflineMode:(BOOL)flag { offlineMode = flag; }
- (BOOL)isBusy { return [running count] || [pendingQueue count]; }

- (void)cancelFeed:(LRFeed *)feed {
    for (LRFetchResult *result in running)
        if (!feed || [result source] == feed) [result cancel];
    // Pending jobs have no worker. Acknowledge them immediately.
    for (LRFetchResult *result in [[pendingQueue copy] autorelease]) {
        if (feed && [result source] != feed) continue;
        [result cancel];
        [pendingQueue removeObjectIdenticalTo:result];
        [delegate feedFetcherDidFinish:result];
    }
}
- (void)cancelAll { [self cancelFeed:nil]; }

- (void)fetchFeed:(LRFeed *)feed {
    if (!feed) return;
    for (LRFetchResult *job in [running arrayByAddingObjectsFromArray:pendingQueue])
        if ([job source] == feed && ![job isCanceled]) return;
    LRFetchResult *job = [[[LRFetchResult alloc] init] autorelease];
    [job setSource:feed];
    [job setFeedId:[feed feedId]];
    [job setFeedURL:[feed feedURL]];
    [pendingQueue addObject:job];
    [self pumpQueue];
}

- (void)pumpQueue {
    while ([running count] < maxConcurrent && [pendingQueue count]) {
        LRFetchResult *job = [pendingQueue firstObject];
        [running addObject:job];
        [pendingQueue removeObjectAtIndex:0];
        LRFeed *feed = [job source];
        NSArray *input = [NSArray arrayWithObjects:job, [feed etag] ?: @"", [feed lastModified] ?: @"",
                          [NSNumber numberWithBool:offlineMode], nil];
        [NSThread detachNewThreadSelector:@selector(workerMain:) toTarget:self withObject:input];
    }
}

- (void)workerMain:(NSArray *)input {
    NSAutoreleasePool *pool = [NSAutoreleasePool new];
    LRFetchResult *job = [input firstObject];
    @try {
        [LRFeedFetcher performFetch:job etag:[input objectAtIndex:1] lastModified:[input objectAtIndex:2]
                       offlineMode:[[input lastObject] boolValue]];
    } @catch (NSException *exception) {
        [job setSuccess:NO];
        [job setErrorMessage:@"This feed could not be read. Try again later."];
    }
    [self performSelectorOnMainThread:@selector(completeJobOnMainThread:) withObject:job waitUntilDone:NO];
    [pool drain];
}

- (void)completeJobOnMainThread:(LRFetchResult *)result {
    [running removeObjectIdenticalTo:result];
    [delegate feedFetcherDidFinish:result];
    [self pumpQueue];
}

+ (NSString *)curlExecutablePath {
    NSArray *paths = [NSArray arrayWithObjects:@"/usr/bin/curl", @"/bin/curl", @"/usr/local/bin/curl", nil];
    NSFileManager *fm = [NSFileManager defaultManager];
    for (NSString *p in paths) {
        if ([fm isExecutableFileAtPath:p]) return p;
    }
    return nil;
}

+ (LRFetchResult *)fetchSynchronouslyForFeedId:(NSString *)feedId
                                           url:(NSString *)url
                                          etag:(NSString *)etag
                                  lastModified:(NSString *)lastModified
                                   offlineMode:(BOOL)offline {
    LRFetchResult *res = [[[LRFetchResult alloc] init] autorelease];
    [res setFeedId:feedId];
    [res setFeedURL:url];
    return [self performFetch:res etag:etag lastModified:lastModified offlineMode:offline];
}

static const unsigned long long LRMaxDownload = 16 * 1024 * 1024;

// What went wrong on the way, and what to do about it.
static NSString *LRTransferProblem(int code) {
    switch (code) {
    case 6: return @"This address was not found. Check it for a mistake, and that you are online.";
    case 7: case 52: case 55: case 56: return @"The site is not answering. Check that you are online, or try again later.";
    case 28: return @"The site took too long to answer. Try again later.";
    case 35: case 51: case 58: case 60: case 77: case 83:
        return @"The site could not prove that it is the right one, so nothing was loaded from it.";
    case 47: return @"This address leads round in circles. Look for the feed’s new address on the site.";
    case 23: return @"The feed could not be stored. Check that there is space left.";
    case 63: return @"This feed is too large for Reader.";
    }
    return @"The feed could not be loaded. Try again later.";
}
static NSString *LRStatusProblem(NSInteger status) {
    if (status == 404 || status == 410) return @"There is no feed at this address any more. Look for its new address on the site.";
    if (status == 401 || status == 403) return @"The site did not let Reader in. The feed may be for members only.";
    if (status == 429) return @"The site asks for a pause. Try again later.";
    if (status >= 500) return @"The site has a problem at the moment. Try again later.";
    return @"The site did not send a feed. Try again later.";
}

// People paste the address of the site. Its page names the feed.
static BOOL LRIsWebPage(NSData *body) {
    if (![body length]) return NO;
    NSString *head = [[[NSString alloc] initWithBytes:[body bytes] length:MIN([body length], (NSUInteger)4096)
        encoding:NSISOLatin1StringEncoding] autorelease];
    for (NSString *mark in [NSArray arrayWithObjects:@"<!doctype html", @"<html", @"<head", nil])
        if ([head rangeOfString:mark options:NSCaseInsensitiveSearch].location != NSNotFound) return YES;
    return NO;
}

static BOOL LRIsValidChannelToken(NSString *tok) {
    if ([tok length] < 6 || [tok length] > 66 || ![tok hasPrefix:@"UC"]) return NO;
    for (NSUInteger i = 0; i < [tok length]; i++) {
        unichar c = [tok characterAtIndex:i];
        BOOL ok = (c >= 'A' && c <= 'Z') || (c >= 'a' && c <= 'z') || (c >= '0' && c <= '9') || c == '_' || c == '-';
        if (!ok) return NO;
    }
    return YES;
}

static NSString *LRYouTubeChannelIdInHTML(NSString *page, NSString *address) {
    NSURL *u = [NSURL URLWithString:address];
    NSString *host = [[u host] lowercaseString] ?: @"";
    BOOL looksYT = [host isEqualToString:@"youtube.com"] || [host hasSuffix:@".youtube.com"] ||
        [host isEqualToString:@"youtu.be"] ||
        [page rangeOfString:@"\"channelId\":\"UC" options:0].location != NSNotFound;
    if (!looksYT) return nil;
    NSArray *keys = [NSArray arrayWithObjects:@"\"channelId\":\"", @"\"externalId\":\"", nil];
    for (NSString *key in keys) {
        NSRange r = [page rangeOfString:key options:0];
        if (r.location == NSNotFound) continue;
        NSUInteger start = NSMaxRange(r);
        NSRange end = [page rangeOfString:@"\"" options:0 range:NSMakeRange(start, [page length] - start)];
        if (end.location == NSNotFound || end.location <= start) continue;
        NSString *candidate = [page substringWithRange:NSMakeRange(start, end.location - start)];
        if (LRIsValidChannelToken(candidate)) return candidate;
    }
    return nil;
}

+ (NSArray *)feedsInHTMLData:(NSData *)body baseURL:(NSString *)address {
    NSMutableArray *found = [NSMutableArray array];
    NSMutableSet *seen = [NSMutableSet set];
    if (![body length] || ![address length]) return found;
    NSString *page = [[[NSString alloc] initWithBytes:[body bytes] length:MIN([body length], (NSUInteger)1048576)
        encoding:NSISOLatin1StringEncoding] autorelease];
    NSURL *base = [NSURL URLWithString:address];
    NSString *fallbackHost = [base host] ?: address;
    NSUInteger at = 0, length = [page length];
    while (at < length) {
        NSRange start = [page rangeOfString:@"<link" options:NSCaseInsensitiveSearch range:NSMakeRange(at, length - at)];
        if (start.location == NSNotFound) break;
        NSRange end = [page rangeOfString:@">" options:0 range:NSMakeRange(start.location, length - start.location)];
        if (end.location == NSNotFound) break;
        at = NSMaxRange(end);
        NSString *link = [page substringWithRange:NSMakeRange(NSMaxRange(start), end.location - NSMaxRange(start))];
        NSString *type = [[LRHTMLRenderer attribute:@"type" in:link] lowercaseString];
        if ([[[LRHTMLRenderer attribute:@"rel" in:link] lowercaseString] rangeOfString:@"alternate"].location == NSNotFound ||
            !([type hasPrefix:@"application/rss+xml"] || [type hasPrefix:@"application/atom+xml"])) continue;
        NSString *href = [LRHTMLRenderer attribute:@"href" in:link];
        NSString *resolved = [href length] ? [[[NSURL URLWithString:href relativeToURL:base] absoluteURL] absoluteString] : nil;
        if (![LRStore isSafeWebURL:resolved] || [seen containsObject:resolved]) continue;
        [seen addObject:resolved];
        NSString *title = [[LRHTMLRenderer attribute:@"title" in:link]
            stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
        LRDiscoveredFeed *item = [[[LRDiscoveredFeed alloc] init] autorelease];
        [item setTitle:[title length] ? title : fallbackHost];
        [item setFeedURL:resolved];
        [item setSiteURL:address];
        [item setSubtitle:[type hasPrefix:@"application/atom+xml"] ? @"Atom feed advertised by site" : @"RSS feed advertised by site"];
        [item setSource:@"Site"];
        [item setCategoryName:@"Subscriptions"];
        [found addObject:item];
    }
    NSString *ytId = LRYouTubeChannelIdInHTML(page, address);
    if (ytId) {
        NSString *ytURL = [NSString stringWithFormat:@"https://www.youtube.com/feeds/videos.xml?channel_id=%@", ytId];
        if ([LRStore isSafeWebURL:ytURL] && ![seen containsObject:ytURL]) {
            [seen addObject:ytURL];
            LRDiscoveredFeed *yt = [[[LRDiscoveredFeed alloc] init] autorelease];
            [yt setTitle:fallbackHost];
            [yt setFeedURL:ytURL];
            [yt setSiteURL:address];
            [yt setSubtitle:@"YouTube channel video feed"];
            [yt setSource:@"Site"];
            [yt setCategoryName:@"Subscriptions"];
            [found addObject:yt];
        }
    }
    return found;
}

static NSString *LRFeedInPage(NSData *body, NSString *address) {
    NSArray *list = [LRFeedFetcher feedsInHTMLData:body baseURL:address];
    return [list count] ? [[list objectAtIndex:0] feedURL] : nil;
}

static NSArray *LRFallbackFeedURLsForAddress(NSString *address) {
    NSMutableArray *candidates = [NSMutableArray array];
    NSURL *u = [NSURL URLWithString:address];
    if (!u || ![[u scheme] length] || ![[u host] length]) return candidates;
    NSString *scheme = [[u scheme] lowercaseString];
    if (![scheme isEqualToString:@"http"] && ![scheme isEqualToString:@"https"]) return candidates;
    NSString *host = [u host];
    NSNumber *port = [u port];
    NSString *origin = port ? [NSString stringWithFormat:@"%@://%@:%@", scheme, host, port]
                            : [NSString stringWithFormat:@"%@://%@", scheme, host];
    // Preserve trailing slash from the raw URL string (GNUstep NSURL -path strips it).
    NSString *rawPath = @"/";
    NSRange schemeEnd = [address rangeOfString:@"://"];
    if (schemeEnd.location != NSNotFound) {
        NSUInteger afterScheme = NSMaxRange(schemeEnd);
        NSRange slash = [address rangeOfString:@"/" options:0 range:NSMakeRange(afterScheme, [address length] - afterScheme)];
        if (slash.location != NSNotFound) {
            NSString *rest = [address substringFromIndex:slash.location];
            NSRange cut = [rest rangeOfCharacterFromSet:[NSCharacterSet characterSetWithCharactersInString:@"?#"]];
            rawPath = (cut.location == NSNotFound) ? rest : [rest substringToIndex:cut.location];
        }
    }
    NSString *dir = @"/";
    if ([rawPath length] > 1) {
        if ([rawPath hasSuffix:@"/"]) dir = rawPath;
        else {
            NSRange slash = [rawPath rangeOfString:@"/" options:NSBackwardsSearch];
            dir = (slash.location == NSNotFound) ? @"/" : [rawPath substringToIndex:slash.location + 1];
        }
    }
    NSArray *suffixes = [NSArray arrayWithObjects:@"feed", @"rss.xml", @"atom.xml", @"index.xml", nil];
    for (NSString *suf in suffixes) {
        NSString *cand = [NSString stringWithFormat:@"%@%@%@", origin, dir, suf];
        if (![cand isEqualToString:address] && [LRStore isSafeWebURL:cand]) {
            [candidates addObject:cand];
        }
    }
    return candidates;
}

+ (NSArray *)platformCandidateURLsForURL:(NSString *)urlString {
    NSMutableArray *out = [NSMutableArray array];
    NSString *safe = [LRStore isSafeWebURL:urlString] ? urlString : [LRStore webURLFromTyped:urlString];
    if (!safe) return out;
    NSURL *u = [NSURL URLWithString:safe];
    NSString *scheme = [[u scheme] lowercaseString];
    NSString *rawHost = [u host] ?: @"";
    NSString *host = [rawHost lowercaseString];
    NSNumber *port = [u port];
    NSString *authority = port ? [NSString stringWithFormat:@"%@:%@", rawHost, port] : rawHost;
    NSString *path = [u path] ?: @"";
    NSMutableArray *parts = [NSMutableArray array];
    for (NSString *seg in [path componentsSeparatedByString:@"/"]) {
        if ([seg length]) [parts addObject:seg];
    }

    // Substack: https://name.substack.com -> https://name.substack.com/feed
    if ([host hasSuffix:@".substack.com"] && ![host isEqualToString:@"substack.com"] &&
        ![path hasSuffix:@"/feed"] && ![path hasSuffix:@"/feed/"]) {
        NSString *cand = [NSString stringWithFormat:@"https://%@/feed", authority];
        if ([LRStore isSafeWebURL:cand]) [out addObject:cand];
        return out;
    }

    // YouTube channel URL: /channel/UC...
    if (([host isEqualToString:@"youtube.com"] || [host isEqualToString:@"www.youtube.com"] ||
         [host isEqualToString:@"m.youtube.com"]) &&
        [parts count] >= 2 && [[[parts objectAtIndex:0] lowercaseString] isEqualToString:@"channel"]) {
        NSString *cid = [parts objectAtIndex:1];
        if (LRIsValidChannelToken(cid)) {
            NSString *cand = [NSString stringWithFormat:@"https://www.youtube.com/feeds/videos.xml?channel_id=%@", cid];
            if ([LRStore isSafeWebURL:cand]) [out addObject:cand];
        }
        return out;
    }

    // Bluesky profile: https://bsky.app/profile/<handle> -> /rss
    if (([host isEqualToString:@"bsky.app"] || [host isEqualToString:@"www.bsky.app"]) &&
        [parts count] == 2 && [[[parts objectAtIndex:0] lowercaseString] isEqualToString:@"profile"]) {
        NSString *handle = [parts objectAtIndex:1];
        NSString *cand = [NSString stringWithFormat:@"https://bsky.app/profile/%@/rss", handle];
        if ([LRStore isSafeWebURL:cand]) [out addObject:cand];
        return out;
    }

    // GitHub repository: https://github.com/<owner>/<repo> -> releases.atom, commits.atom
    if (([host isEqualToString:@"github.com"] || [host isEqualToString:@"www.github.com"]) && [parts count] == 2) {
        NSString *owner = [parts objectAtIndex:0];
        NSString *repo = [parts objectAtIndex:1];
        NSString *ownerLow = [owner lowercaseString];
        NSSet *reserved = [NSSet setWithObjects:
            @"settings", @"explore", @"topics", @"notifications", @"pulls", @"issues",
            @"marketplace", @"sponsors", @"orgs", @"login", @"signup", @"search",
            @"features", @"pricing", @"about", nil];
        if (![reserved containsObject:ownerLow] && ![repo hasSuffix:@".atom"]) {
            NSString *rel = [NSString stringWithFormat:@"https://github.com/%@/%@/releases.atom", owner, repo];
            NSString *com = [NSString stringWithFormat:@"https://github.com/%@/%@/commits.atom", owner, repo];
            if ([LRStore isSafeWebURL:rel]) [out addObject:rel];
            if ([LRStore isSafeWebURL:com]) [out addObject:com];
            return out;
        }
    }

    // Mastodon / ActivityPub: https://host/@user -> https://host/@user.rss
    if ([parts count] == 1) {
        NSString *seg = [parts objectAtIndex:0];
        if ([seg hasPrefix:@"@"] && [seg length] >= 2 &&
            ![[seg lowercaseString] hasSuffix:@".rss"] &&
            ![[seg lowercaseString] hasSuffix:@".atom"]) {
            NSString *cand = [NSString stringWithFormat:@"%@://%@/%@.rss", scheme, authority, seg];
            if ([LRStore isSafeWebURL:cand]) [out addObject:cand];
            return out;
        }
    }

    return out;
}

+ (NSData *)rawGETURL:(NSString *)url
             maxBytes:(unsigned long long)maxBytes
       timeoutSeconds:(NSInteger)timeoutSeconds
                 etag:(NSString *)etag
         lastModified:(NSString *)lastModified
          offlineMode:(BOOL)offline
         cancelHandle:(LRCancelableRequest *)cancelHandle
           httpStatus:(NSInteger *)outStatus
         effectiveURL:(NSString **)outEffectiveURL
              headers:(NSData **)outHeaders
                error:(NSString **)outError {
    if (outStatus) *outStatus = 0;
    if (outEffectiveURL) *outEffectiveURL = url;
    if (outHeaders) *outHeaders = nil;
    if (outError) *outError = nil;

    if (![LRStore isSafeWebURL:url]) {
        if (outError) *outError = @"This is not a web address. A feed’s address starts with https:// or http://.";
        return nil;
    }
    if (offline) {
        if (outError) *outError = @"Reader is offline and shows the articles it has.";
        return nil;
    }
    if (cancelHandle && [cancelHandle isCanceled]) return nil;

    NSString *curlPath = [self curlExecutablePath];
    if (!curlPath) {
        if (outError) *outError = @"Reader cannot reach the internet, because a part of the system is missing. Install “curl” in Store.";
        return nil;
    }

    NSString *pattern = [NSTemporaryDirectory() stringByAppendingPathComponent:@"reader.XXXXXX"];
    char *path = strdup([pattern fileSystemRepresentation]);
    if (!path || !mkdtemp(path)) {
        free(path);
        if (outError) *outError = @"The feed could not be stored. Check that there is space left.";
        return nil;
    }
    NSString *directory = [NSString stringWithUTF8String:path];
    free(path);
    NSString *hdrPath = [directory stringByAppendingPathComponent:@"headers"];
    NSString *bodyPath = [directory stringByAppendingPathComponent:@"body"];

    NSInteger maxTime = timeoutSeconds > 0 ? timeoutSeconds : 18;
    NSInteger connectTimeout = MIN(8, maxTime);
    unsigned long long limit = maxBytes > 0 ? maxBytes : LRMaxDownload;

    NSMutableArray *args = [NSMutableArray arrayWithObjects:
        @"--disable", @"--globoff", @"--silent", @"--show-error",
        @"--location",
        @"--max-redirs", @"5",
        @"--proto", @"=http,https",
        @"--proto-redir", @"=http,https",
        @"--connect-timeout", [NSString stringWithFormat:@"%ld", (long)connectTimeout],
        @"--max-time", [NSString stringWithFormat:@"%ld", (long)maxTime],
        @"--max-filesize", [NSString stringWithFormat:@"%llu", limit],
        @"--compressed",
        @"--user-agent", @"LumenReader/1.0 (+GNUstep; LumenStep)",
        @"-H", @"Accept: application/atom+xml, application/rss+xml, application/xml;q=0.9, application/json;q=0.8, text/xml;q=0.8, text/html;q=0.5, */*;q=0.1",
        @"--dump-header", hdrPath,
        @"--output", bodyPath,
        @"--write-out", @"%{http_code} %{url_effective}",
        nil];

    if ([etag length] > 0) {
        [args addObject:@"-H"];
        [args addObject:[NSString stringWithFormat:@"If-None-Match: %@", etag]];
    }
    if ([lastModified length] > 0) {
        [args addObject:@"-H"];
        [args addObject:[NSString stringWithFormat:@"If-Modified-Since: %@", lastModified]];
    }
    [args addObject:@"--"];
    [args addObject:url];

    NSTask *task = [[[NSTask alloc] init] autorelease];
    NSPipe *outPipe = [NSPipe pipe];
    NSPipe *errPipe = [NSPipe pipe];
    // curl limits what it receives, and not what that unpacks to. The system
    // stops it from writing more.
    NSString *limiter = @"/usr/bin/prlimit";
    if ([[NSFileManager defaultManager] isExecutableFileAtPath:limiter]) {
        [args insertObject:curlPath atIndex:0];
        [args insertObject:@"--core=0" atIndex:0];
        [args insertObject:[NSString stringWithFormat:@"--fsize=%llu", limit] atIndex:0];
        curlPath = limiter;
    }
    [task setLaunchPath:curlPath];
    [task setArguments:args];
    [task setStandardOutput:outPipe];
    [task setStandardError:errPipe];

    NSString *stdOutStr = @"";
    int exitCode = -1;
    volatile BOOL lost = NO;
    BOOL threw = NO;

    NS_DURING
        if (!cancelHandle || [cancelHandle launch:task]) {
            if (!cancelHandle) [task launch];
            NSData *outData = [[outPipe fileHandleForReading] readDataToEndOfFile];
            [[errPipe fileHandleForReading] readDataToEndOfFile];
            lost = !LMTaskEnded(task);
            exitCode = lost ? -1 : [task terminationStatus];
            if ([outData length]) {
                stdOutStr = [[[NSString alloc] initWithData:outData encoding:NSUTF8StringEncoding] autorelease] ?: @"";
            }
        }
    NS_HANDLER
        threw = YES;
    NS_ENDHANDLER
    if (cancelHandle) [cancelHandle detach];

    NSFileManager *fm = [NSFileManager defaultManager];
    NSData *hdrData = [NSData dataWithContentsOfFile:hdrPath];
    unsigned long long size = [[fm attributesOfItemAtPath:bodyPath error:NULL] fileSize];
    NSData *bodyData = size < limit ? [NSData dataWithContentsOfFile:bodyPath] : nil;
    [fm removeItemAtPath:directory error:NULL];

    if (cancelHandle && [cancelHandle isCanceled]) return nil;
    if (threw) {
        if (outError) *outError = LRTransferProblem(0);
        return nil;
    }
    if (lost) {
        return [self rawGETURL:url maxBytes:limit timeoutSeconds:maxTime etag:etag lastModified:lastModified
                   offlineMode:offline cancelHandle:cancelHandle httpStatus:outStatus
                  effectiveURL:outEffectiveURL headers:outHeaders error:outError];
    }

    NSInteger status = [stdOutStr integerValue];
    if (outStatus) *outStatus = status;
    if (outHeaders) *outHeaders = hdrData;
    NSRange space = [stdOutStr rangeOfString:@" "];
    NSString *address = space.location == NSNotFound ? url : [stdOutStr substringFromIndex:NSMaxRange(space)];
    if (![LRStore isSafeWebURL:address]) address = url;
    if (outEffectiveURL) *outEffectiveURL = address;

    if (exitCode != 0) {
        if (outError) *outError = LRTransferProblem(size >= limit ? 63 : exitCode);
        return nil;
    }
    return bodyData ?: [NSData data];
}

+ (LRFetchResult *)performFetch:(LRFetchResult *)res etag:(NSString *)etag
                  lastModified:(NSString *)lastModified offlineMode:(BOOL)offline {
    [self performFetch:res url:[res feedURL] etag:etag lastModified:lastModified offlineMode:offline];
    NSString *found = [[[res foundURL] retain] autorelease];
    if (!found || [res isCanceled]) return res;
    [res setErrorMessage:nil];
    [self performFetch:res url:found etag:nil lastModified:nil offlineMode:offline];
    return res;
}

+ (LRFetchResult *)performFetch:(LRFetchResult *)res url:(NSString *)url etag:(NSString *)etag
                  lastModified:(NSString *)lastModified offlineMode:(BOOL)offline {
    NSString *feedId = [res feedId];
    NSInteger status = 0;
    NSString *address = url;
    NSData *hdrData = nil;
    NSString *transportErr = nil;

    NSData *bodyData = [self rawGETURL:url maxBytes:LRMaxDownload timeoutSeconds:18
                                  etag:etag lastModified:lastModified offlineMode:offline
                          cancelHandle:[res request] httpStatus:&status
                          effectiveURL:&address headers:&hdrData error:&transportErr];
    [res setHttpStatus:status];
    if ([res isCanceled]) return res;
    if (!bodyData) {
        [res setSuccess:NO];
        [res setErrorMessage:transportErr ?: LRTransferProblem(0)];
        return res;
    }

    // Parse ETag and Last-Modified from last response header block
    if ([hdrData length] > 0) {
        NSString *hdrStr = [[[NSString alloc] initWithData:hdrData encoding:NSISOLatin1StringEncoding] autorelease];
        NSArray *lines = [hdrStr componentsSeparatedByCharactersInSet:[NSCharacterSet newlineCharacterSet]];
        for (NSString *line in lines) {
            if ([line hasPrefix:@"HTTP/"]) { [res setEtag:nil]; [res setLastModified:nil]; continue; }
            NSRange colon = [line rangeOfString:@":"];
            if (colon.location == NSNotFound) continue;
            NSString *k = [[[line substringToIndex:colon.location] lowercaseString]
                           stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
            NSString *v = [[line substringFromIndex:colon.location + 1]
                           stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
            if ([k isEqualToString:@"etag"] && [v length]) [res setEtag:v];
            else if ([k isEqualToString:@"last-modified"] && [v length]) [res setLastModified:v];
        }
    }

    if (status == 304) {
        [res setSuccess:YES];
        [res setNotModified:YES];
        return res;
    }
    if (status < 200 || status >= 300) {
        [res setSuccess:NO];
        [res setErrorMessage:LRStatusProblem(status)];
        return res;
    }
    if (![bodyData length]) {
        [res setSuccess:NO];
        [res setErrorMessage:LRStatusProblem(0)];
        return res;
    }

    if (LRIsWebPage(bodyData)) {
        BOOL alreadyFollowed = ([res foundURL] != nil);
        NSString *found = alreadyFollowed ? nil : LRFeedInPage(bodyData, address);
        if (!found && !alreadyFollowed && ![res isCanceled]) {
            for (NSString *cand in LRFallbackFeedURLsForAddress(address)) {
                if ([res isCanceled]) return res;
                NSInteger pStatus = 0;
                NSString *pAddr = cand;
                NSData *pBody = [self rawGETURL:cand maxBytes:LRMaxDownload timeoutSeconds:4
                                           etag:nil lastModified:nil offlineMode:offline
                                   cancelHandle:[res request] httpStatus:&pStatus
                                   effectiveURL:&pAddr headers:NULL error:NULL];
                if ([res isCanceled]) return res;
                if (pBody && [pBody length] && pStatus >= 200 && pStatus < 300 && !LRIsWebPage(pBody)) {
                    LRParsedFeed *parsed = [LRFeedParser parseData:pBody baseURL:pAddr feedId:feedId error:NULL];
                    if (parsed) {
                        [res setFoundURL:cand];
                        [res setHttpStatus:pStatus];
                        [res setParsedFeed:parsed];
                        [res setSuccess:YES];
                        [res setErrorMessage:nil];
                        return res;
                    }
                }
            }
        }
        [res setSuccess:NO];
        [res setFoundURL:found];
        [res setErrorMessage:@"This is a web page without a feed. Look for “RSS” or “Atom” on the site and copy that address."];
        return res;
    }

    NSString *parseErr = nil;
    LRParsedFeed *parsed = [LRFeedParser parseData:bodyData baseURL:address feedId:feedId error:&parseErr];
    if (!parsed) {
        [res setSuccess:NO];
        [res setErrorMessage:parseErr];
        return res;
    }

    [res setSuccess:YES];
    [res setParsedFeed:parsed];
    return res;
}

+ (NSArray *)discoverFeedsAtURL:(NSString *)url
                    offlineMode:(BOOL)offline
                  cancelRequest:(LRCancelableRequest *)req
                          error:(NSString **)errorOut {
    if (errorOut) *errorOut = nil;
    NSString *safeURL = [LRStore isSafeWebURL:url] ? url : [LRStore webURLFromTyped:url];
    if (!safeURL) {
        if (errorOut) *errorOut = @"This is not a web address. A feed’s address starts with https:// or http://.";
        return [NSArray array];
    }
    if (offline) {
        if (errorOut) *errorOut = @"Reader is offline. Reconnect to look up feeds at this address.";
        return [NSArray array];
    }

    NSMutableArray *discovered = [NSMutableArray array];
    NSMutableSet *seen = [NSMutableSet set];

    // 1. Check deterministic platform candidates first (Substack, YouTube, Bluesky, Mastodon, GitHub).
    NSArray *platformCandidates = [self platformCandidateURLsForURL:safeURL];
    for (NSString *cand in platformCandidates) {
        if (req && [req isCanceled]) return [NSArray array];
        NSInteger status = 0;
        NSString *eff = cand;
        NSData *data = [self rawGETURL:cand maxBytes:LRMaxDownload timeoutSeconds:8
                                  etag:nil lastModified:nil offlineMode:offline
                          cancelHandle:req httpStatus:&status effectiveURL:&eff headers:NULL error:NULL];
        if (req && [req isCanceled]) return [NSArray array];
        if (data && [data length] && status >= 200 && status < 300 && !LRIsWebPage(data)) {
            LRParsedFeed *pf = [LRFeedParser parseData:data baseURL:eff feedId:@"discover" error:NULL];
            if (pf && ![seen containsObject:cand]) {
                [seen addObject:cand];
                LRDiscoveredFeed *item = [[[LRDiscoveredFeed alloc] init] autorelease];
                [item setTitle:[[pf title] length] ? [pf title] : ([[NSURL URLWithString:cand] host] ?: cand)];
                [item setFeedURL:cand];
                [item setSiteURL:[[pf siteURL] length] ? [pf siteURL] : safeURL];
                [item setSubtitle:[[pf subtitle] length] ? [pf subtitle] : ([pf formatName] ?: @"Feed")];
                [item setSource:@"Site"];
                [item setCategoryName:@"Subscriptions"];
                [discovered addObject:item];
            }
        }
    }
    if ([discovered count]) return discovered;

    // 2. Fetch the URL itself.
    NSInteger status = 0;
    NSString *address = safeURL;
    NSString *transportErr = nil;
    NSData *body = [self rawGETURL:safeURL maxBytes:LRMaxDownload timeoutSeconds:12
                              etag:nil lastModified:nil offlineMode:offline
                      cancelHandle:req httpStatus:&status effectiveURL:&address headers:NULL error:&transportErr];
    if (req && [req isCanceled]) return [NSArray array];
    if (!body) {
        if (errorOut) *errorOut = transportErr ?: LRTransferProblem(0);
        return [NSArray array];
    }
    if (status < 200 || status >= 300) {
        if (errorOut) *errorOut = LRStatusProblem(status);
        return [NSArray array];
    }
    if (![body length]) {
        if (errorOut) *errorOut = LRStatusProblem(0);
        return [NSArray array];
    }

    // 3. Direct RSS/Atom feed.
    if (!LRIsWebPage(body)) {
        NSString *parseErr = nil;
        LRParsedFeed *pf = [LRFeedParser parseData:body baseURL:address feedId:@"discover" error:&parseErr];
        if (!pf) {
            if (errorOut) *errorOut = parseErr ?: @"The site did not send a feed. Try again later.";
            return [NSArray array];
        }
        LRDiscoveredFeed *item = [[[LRDiscoveredFeed alloc] init] autorelease];
        [item setTitle:[[pf title] length] ? [pf title] : ([[NSURL URLWithString:address] host] ?: address)];
        [item setFeedURL:address];
        [item setSiteURL:[[pf siteURL] length] ? [pf siteURL] : address];
        [item setSubtitle:[[pf subtitle] length] ? [pf subtitle] : ([pf formatName] ?: @"Feed")];
        [item setSource:@"Site"];
        [item setCategoryName:@"Subscriptions"];
        return [NSArray arrayWithObject:item];
    }

    // 4. HTML page: collect ALL alternate feed links (and YouTube channelId metadata).
    NSArray *pageFeeds = [self feedsInHTMLData:body baseURL:address];
    if ([pageFeeds count]) return pageFeeds;

    // 5. Fallback path probing (at most 4 quick same-origin probes).
    for (NSString *cand in LRFallbackFeedURLsForAddress(address)) {
        if (req && [req isCanceled]) return [NSArray array];
        NSInteger pStatus = 0;
        NSString *pAddr = cand;
        NSData *pBody = [self rawGETURL:cand maxBytes:LRMaxDownload timeoutSeconds:4
                                   etag:nil lastModified:nil offlineMode:offline
                           cancelHandle:req httpStatus:&pStatus effectiveURL:&pAddr headers:NULL error:NULL];
        if (req && [req isCanceled]) return [NSArray array];
        if (pBody && [pBody length] && pStatus >= 200 && pStatus < 300 && !LRIsWebPage(pBody)) {
            LRParsedFeed *pf = [LRFeedParser parseData:pBody baseURL:pAddr feedId:@"discover" error:NULL];
            if (pf) {
                LRDiscoveredFeed *item = [[[LRDiscoveredFeed alloc] init] autorelease];
                [item setTitle:[[pf title] length] ? [pf title] : ([[NSURL URLWithString:cand] host] ?: cand)];
                [item setFeedURL:cand];
                [item setSiteURL:[[pf siteURL] length] ? [pf siteURL] : address];
                [item setSubtitle:[[pf subtitle] length] ? [pf subtitle] : ([pf formatName] ?: @"Feed")];
                [item setSource:@"Site"];
                [item setCategoryName:@"Subscriptions"];
                return [NSArray arrayWithObject:item];
            }
        }
    }

    if (errorOut) *errorOut = @"This is a web page without a feed. Look for “RSS” or “Atom” on the site and copy that address.";
    return [NSArray array];
}

@end
