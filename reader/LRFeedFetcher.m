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
    [feedId release];
    [feedURL release];
    [etag release];
    [lastModified release];
    [errorMessage release];
    [parsedFeed release];
    [super dealloc];
}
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
@end

@implementation LRFeedFetcher

- (id)initWithDelegate:(id<LRFeedFetcherDelegate>)aDelegate {
    self = [super init];
    if (!self) return nil;
    delegate = aDelegate;
    pendingQueue = [[NSMutableArray alloc] init];
    maxConcurrent = 2;
    const char *off = getenv("LUMEN_READER_OFFLINE");
    offlineMode = (off && strcmp(off, "1") == 0);
    return self;
}

- (void)dealloc {
    [pendingQueue release];
    [super dealloc];
}

- (BOOL)isOfflineMode { return offlineMode; }
- (void)setOfflineMode:(BOOL)flag { offlineMode = flag; }
- (BOOL)isBusy { return activeCount > 0 || [pendingQueue count] > 0; }

- (void)fetchFeed:(LRFeed *)feed {
    if (!feed) return;
    NSDictionary *job = [NSDictionary dictionaryWithObjectsAndKeys:
        [feed feedId] ?: @"", @"feedId",
        [feed feedURL] ?: @"", @"url",
        [feed etag] ?: @"", @"etag",
        [feed lastModified] ?: @"", @"lastModified",
        [NSNumber numberWithBool:offlineMode], @"offline",
        nil];
    [pendingQueue addObject:job];
    [self pumpQueue];
}

- (void)pumpQueue {
    while (activeCount < maxConcurrent && [pendingQueue count] > 0) {
        NSDictionary *job = [[[pendingQueue objectAtIndex:0] retain] autorelease];
        [pendingQueue removeObjectAtIndex:0];
        activeCount++;
        [NSThread detachNewThreadSelector:@selector(workerMain:) toTarget:self withObject:job];
    }
}

- (void)workerMain:(NSDictionary *)job {
    NSAutoreleasePool *pool = [[NSAutoreleasePool alloc] init];
    LRFetchResult *res = [LRFeedFetcher fetchSynchronouslyForFeedId:[job objectForKey:@"feedId"]
                                                                url:[job objectForKey:@"url"]
                                                               etag:[job objectForKey:@"etag"]
                                                       lastModified:[job objectForKey:@"lastModified"]
                                                        offlineMode:[[job objectForKey:@"offline"] boolValue]];
    [self performSelectorOnMainThread:@selector(completeJobOnMainThread:)
                           withObject:res
                        waitUntilDone:NO];
    [pool drain];
}

- (void)completeJobOnMainThread:(LRFetchResult *)result {
    if (activeCount > 0) activeCount--;
    if (delegate && [delegate respondsToSelector:@selector(feedFetcherDidFinish:)]) {
        [delegate feedFetcherDidFinish:result];
    }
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

    static unsigned long fetchSeq = 0;
    unsigned long seq = __sync_add_and_fetch(&fetchSeq, 1);
    NSString *tmpPrefix = [NSTemporaryDirectory() stringByAppendingPathComponent:
        [NSString stringWithFormat:@"lumen-reader-%d-%lu-%lu", (int)getpid(), (unsigned long)time(NULL), seq]];
    NSString *hdrPath = [tmpPrefix stringByAppendingString:@".hdr"];
    NSString *bodyPath = [tmpPrefix stringByAppendingString:@".xml"];

    NSMutableArray *args = [NSMutableArray arrayWithObjects:
        @"--silent", @"--show-error",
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
        [task launch];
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
    NS_HANDLER
        [res setSuccess:NO];
        [res setErrorMessage:[NSString stringWithFormat:@"Fetch failed to start: %@", [localException reason]]];
    NS_ENDHANDLER

    NSFileManager *fm = [NSFileManager defaultManager];
    NSData *hdrData = [NSData dataWithContentsOfFile:hdrPath];
    NSData *bodyData = [NSData dataWithContentsOfFile:bodyPath];
    [fm removeItemAtPath:hdrPath error:NULL];
    [fm removeItemAtPath:bodyPath error:NULL];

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
