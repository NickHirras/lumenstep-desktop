// SPDX-License-Identifier: GPL-3.0-or-later
// Lumen Reader — Safe Asynchronous HTTP/HTTPS Feed Fetcher
#import "LRFeedFetcher.h"
#import "LRHTMLRenderer.h"
#import "../kit/LumenTask.h"
#include <stdlib.h>
#include <string.h>
#include <time.h>
#include <unistd.h>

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
@end

@implementation LRFetchResult
- (void)dealloc {
    [source release];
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
- (void)setSource:(LRFeed *)feed { source = [feed retain]; }
- (BOOL)isCanceled { @synchronized(self) { return canceled; } }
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
- (void)detach { @synchronized(self) { transport = nil; } }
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
    NSString *head = [[[NSString alloc] initWithBytes:[body bytes] length:MIN([body length], (NSUInteger)4096)
        encoding:NSISOLatin1StringEncoding] autorelease];
    for (NSString *mark in [NSArray arrayWithObjects:@"<!doctype html", @"<html", @"<head", nil])
        if ([head rangeOfString:mark options:NSCaseInsensitiveSearch].location != NSNotFound) return YES;
    return NO;
}
static NSString *LRFeedInPage(NSData *body, NSString *address) {
    NSString *page = [[[NSString alloc] initWithBytes:[body bytes] length:MIN([body length], (NSUInteger)1048576)
        encoding:NSISOLatin1StringEncoding] autorelease];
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
        NSString *found = [href length] ? [[[NSURL URLWithString:href relativeToURL:[NSURL URLWithString:address]]
            absoluteURL] absoluteString] : nil;
        if ([LRStore isSafeWebURL:found]) return found;
    }
    return nil;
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

    if (![LRStore isSafeWebURL:url]) {
        [res setSuccess:NO];
        [res setErrorMessage:@"This is not a web address. A feed’s address starts with https:// or http://."];
        return res;
    }
    if (offline) {
        [res setSuccess:NO];
        [res setErrorMessage:@"Reader is offline and shows the articles it has."];
        return res;
    }
    NSString *curlPath = [self curlExecutablePath];
    if (!curlPath) {
        [res setSuccess:NO];
        [res setErrorMessage:@"Reader cannot reach the internet, because a part of the system is missing. Install “curl” in Store."];
        return res;
    }

    NSString *pattern = [NSTemporaryDirectory() stringByAppendingPathComponent:@"reader.XXXXXX"];
    char *path = strdup([pattern fileSystemRepresentation]);
    if (!path || !mkdtemp(path)) {
        free(path);
        [res setErrorMessage:@"The feed could not be stored. Check that there is space left."];
        return res;
    }
    NSString *directory = [NSString stringWithUTF8String:path];
    free(path);
    NSString *hdrPath = [directory stringByAppendingPathComponent:@"headers"];
    NSString *bodyPath = [directory stringByAppendingPathComponent:@"body"];

    NSMutableArray *args = [NSMutableArray arrayWithObjects:
        @"--disable", @"--globoff", @"--silent", @"--show-error",
        @"--location",
        @"--max-redirs", @"5",
        @"--proto", @"=http,https",
        @"--proto-redir", @"=http,https",
        @"--connect-timeout", @"8",
        @"--max-time", @"18",
        @"--max-filesize", [NSString stringWithFormat:@"%llu", LRMaxDownload],
        @"--compressed",
        @"--user-agent", @"LumenReader/1.0 (+GNUstep; LumenStep)",
        @"-H", @"Accept: application/atom+xml, application/rss+xml, application/xml;q=0.9, text/xml;q=0.8, text/html;q=0.5, */*;q=0.1",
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
        [args insertObject:[NSString stringWithFormat:@"--fsize=%llu", LRMaxDownload] atIndex:0];
        curlPath = limiter;
    }
    [task setLaunchPath:curlPath];
    [task setArguments:args];
    [task setStandardOutput:outPipe];
    [task setStandardError:errPipe];

    NSString *stdOutStr = @"";
    int exitCode = -1;
    volatile BOOL lost = NO;

    NS_DURING
        if ([res launch:task]) {
            NSData *outData = [[outPipe fileHandleForReading] readDataToEndOfFile];
            [[errPipe fileHandleForReading] readDataToEndOfFile];
            lost = !LMTaskEnded(task);
            exitCode = lost ? -1 : [task terminationStatus];
            if ([outData length]) {
                stdOutStr = [[[NSString alloc] initWithData:outData encoding:NSUTF8StringEncoding] autorelease] ?: @"";
            }
        }
    NS_HANDLER
        [res setSuccess:NO];
        [res setErrorMessage:LRTransferProblem(0)];
    NS_ENDHANDLER
    [res detach];

    NSFileManager *fm = [NSFileManager defaultManager];
    NSData *hdrData = [NSData dataWithContentsOfFile:hdrPath];
    unsigned long long size = [[fm attributesOfItemAtPath:bodyPath error:NULL] fileSize];
    NSData *bodyData = size < LRMaxDownload ? [NSData dataWithContentsOfFile:bodyPath] : nil;
    [fm removeItemAtPath:directory error:NULL];
    if ([res isCanceled]) return res;
    if (lost) return [self performFetch:res url:url etag:etag lastModified:lastModified offlineMode:offline];

    if ([res errorMessage]) {
        return res;
    }

    NSInteger status = [stdOutStr integerValue];
    [res setHttpStatus:status];

    if (exitCode != 0) {
        [res setSuccess:NO];
        [res setErrorMessage:LRTransferProblem(size >= LRMaxDownload ? 63 : exitCode)];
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

    NSRange space = [stdOutStr rangeOfString:@" "];
    NSString *address = space.location == NSNotFound ? url : [stdOutStr substringFromIndex:NSMaxRange(space)];
    if (![LRStore isSafeWebURL:address]) address = url;
    if (LRIsWebPage(bodyData)) {
        NSString *found = [res foundURL] ? nil : LRFeedInPage(bodyData, address);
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

@end
