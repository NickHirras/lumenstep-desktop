// SPDX-License-Identifier: GPL-3.0-or-later
// Lumen Reader — Safe Asynchronous HTTP/HTTPS Feed Fetcher
#import "LRFeedFetcher.h"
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
- (void)setParsedFeed:(LRParsedFeed *)v { [parsedFeed release]; parsedFeed = [v retain]; }
@end

@interface LRFeedFetcher (Private)
- (void)pumpQueue;
+ (LRFetchResult *)performFetch:(LRFetchResult *)result etag:(NSString *)etag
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
    maxConcurrent = 2;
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
        [job setErrorMessage:@"Could not process this feed"];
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

+ (LRFetchResult *)performFetch:(LRFetchResult *)res etag:(NSString *)etag
                  lastModified:(NSString *)lastModified offlineMode:(BOOL)offline {
    NSString *url = [res feedURL], *feedId = [res feedId];

    if (![LRStore isSafeWebURL:url]) {
        [res setSuccess:NO];
        [res setErrorMessage:@"Blocked unsafe URL (only http:// and https:// are permitted)"];
        return res;
    }
    if (offline) {
        [res setSuccess:NO];
        [res setErrorMessage:@"Offline mode enabled (showing cached articles)"];
        return res;
    }
    NSString *curlPath = [self curlExecutablePath];
    if (!curlPath) {
        [res setSuccess:NO];
        [res setErrorMessage:@"curl executable not found for network updates"];
        return res;
    }

    NSString *pattern = [NSTemporaryDirectory() stringByAppendingPathComponent:@"reader.XXXXXX"];
    char *path = strdup([pattern fileSystemRepresentation]);
    if (!path || !mkdtemp(path)) {
        free(path);
        [res setErrorMessage:@"Cannot create temporary download folder"];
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
        @"--max-filesize", @"4194304",
        @"--compressed",
        @"--user-agent", @"LumenReader/1.0 (+GNUstep; LumenStep)",
        @"-H", @"Accept: application/atom+xml, application/rss+xml, application/xml;q=0.9, text/xml;q=0.8",
        @"--dump-header", hdrPath,
        @"--output", bodyPath,
        @"--write-out", @"%{http_code}",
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
    [task setLaunchPath:curlPath];
    [task setArguments:args];
    [task setStandardOutput:outPipe];
    [task setStandardError:errPipe];

    NSString *stdOutStr = @"";
    NSString *stdErrStr = @"";
    int exitCode = -1;

    NS_DURING
        if ([res launch:task]) {
            NSData *outData = [[outPipe fileHandleForReading] readDataToEndOfFile];
            NSData *errData = [[errPipe fileHandleForReading] readDataToEndOfFile];
            [task waitUntilExit];
            exitCode = [task terminationStatus];
            if ([outData length]) {
                stdOutStr = [[[NSString alloc] initWithData:outData encoding:NSUTF8StringEncoding] autorelease] ?: @"";
            }
            if ([errData length]) {
                stdErrStr = [[[NSString alloc] initWithData:errData encoding:NSUTF8StringEncoding] autorelease] ?: @"";
            }
        }
    NS_HANDLER
        [res setSuccess:NO];
        [res setErrorMessage:[NSString stringWithFormat:@"Fetch failed to start: %@", [localException reason]]];
    NS_ENDHANDLER
    [res detach];

    NSFileManager *fm = [NSFileManager defaultManager];
    NSData *hdrData = [NSData dataWithContentsOfFile:hdrPath];
    NSData *bodyData = [NSData dataWithContentsOfFile:bodyPath];
    [fm removeItemAtPath:directory error:NULL];
    if ([res isCanceled]) return res;

    if ([res errorMessage]) {
        return res;
    }

    NSInteger status = [stdOutStr integerValue];
    [res setHttpStatus:status];

    if (exitCode != 0) {
        NSString *cleanErr = [stdErrStr stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
        if (![cleanErr length]) cleanErr = [NSString stringWithFormat:@"Network error (curl exit %d)", exitCode];
        [res setSuccess:NO];
        [res setErrorMessage:cleanErr];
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
        [res setErrorMessage:[NSString stringWithFormat:@"HTTP %ld while fetching feed", (long)status]];
        return res;
    }
    if (![bodyData length]) {
        [res setSuccess:NO];
        [res setErrorMessage:@"Empty response body from feed server"];
        return res;
    }

    NSString *parseErr = nil;
    LRParsedFeed *parsed = [LRFeedParser parseData:bodyData baseURL:url feedId:feedId error:&parseErr];
    if (!parsed) {
        [res setSuccess:NO];
        [res setErrorMessage:parseErr ?: @"Invalid RSS/Atom XML"];
        return res;
    }

    [res setSuccess:YES];
    [res setParsedFeed:parsed];
    return res;
}

@end
