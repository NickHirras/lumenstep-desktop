// SPDX-License-Identifier: GPL-2.0-or-later
// Automated unit & real GStreamer/DVR engine tests for Lumen Watch.
#import <AppKit/AppKit.h>
#import "LWModels.h"
#import "LWEngine.h"
#import "LWViews.h"
#include <errno.h>
#include <math.h>
#include <signal.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <pthread.h>
#include <sys/socket.h>
#include <sys/un.h>
#include <sys/wait.h>
#include <time.h>
#include <unistd.h>

@interface LWWatchController (LWTestPrivate)
- (void)flushCheckpointSilently;
- (BOOL)windowShouldClose:(id)sender;
- (void)startRecordingChannel:(LWChannel *)channel programTitle:(NSString *)progTitle;
- (NSArray *)currentFilteredChannels;
@end

static long lwCurrentProcField(const char *prefix) {
    FILE *f = fopen("/proc/self/status", "r");
    if (!f) return -1;
    char line[256];
    size_t plen = strlen(prefix);
    long val = -1;
    while (fgets(line, sizeof(line), f)) {
        if (strncmp(line, prefix, plen) == 0) {
            sscanf(line + plen, "%ld", &val);
            break;
        }
    }
    fclose(f);
    return val;
}

static long lwCurrentRSSKB(void) {
    return lwCurrentProcField("VmRSS:");
}

static long lwCurrentThreadCount(void) {
    return lwCurrentProcField("Threads:");
}

static volatile sig_atomic_t gChildGotSigterm = 0;
static void lwChildSigtermHandler(int sig) {
    (void)sig;
    gChildGotSigterm = 1;
}

static double lwTestMonotonicMs(void) {
    struct timespec ts;
    clock_gettime(CLOCK_MONOTONIC, &ts);
    return (double)ts.tv_sec * 1000.0 + (double)ts.tv_nsec / 1000000.0;
}

// Milliseconds this thread has spent ready to run but waiting for a processor,
// from the kernel's schedstat, or 0 where the kernel does not keep it.
static double lwTestQueuedMs(void) {
    unsigned long long ran = 0, queued = 0;
    FILE *f = fopen("/proc/thread-self/schedstat", "r");
    if (!f) return 0.0;
    int n = fscanf(f, "%llu %llu", &ran, &queued);
    fclose(f);
    return n == 2 ? (double)queued / 1000000.0 : 0.0;
}

// How long a call held the main thread: the time it took, less the time the
// thread only waited for a processor. A busy computer does not count against
// the call, while waiting on a lock, another thread or the network still does.
typedef struct { double start, queued; } LWTestCallClock;
static LWTestCallClock lwTestCallStart(void) {
    LWTestCallClock c;
    c.start = lwTestMonotonicMs();
    c.queued = lwTestQueuedMs();
    return c;
}
static int lwTestCompareMs(const void *a, const void *b) {
    double x = *(const double *)a, y = *(const double *)b;
    return (x > y) - (x < y);
}
static double lwTestCallMs(LWTestCallClock c) {
    double queued = lwTestQueuedMs() - c.queued;
    return MAX(0.0, lwTestMonotonicMs() - c.start - queued);
}

static int gFailures = 0;

// A casting service that takes a second to answer each command, as a television may.
static int gSlowCastListener = -1;
static NSMutableArray *gSlowCastActions;
static void *lwServeSlowCast(void *unused) {
    (void)unused;
    int fd;
    while ((fd = accept(gSlowCastListener, NULL, NULL)) >= 0) {
        char line[8192];
        size_t used = 0;
        ssize_t n;
        while (used < sizeof line - 1 && (n = recv(fd, line + used, sizeof line - 1 - used, 0)) > 0) {
            used += (size_t)n;
            if (memchr(line, '\n', used)) break;
        }
        NSAutoreleasePool *pool = [[NSAutoreleasePool alloc] init];
        id asked = [NSJSONSerialization JSONObjectWithData:[NSData dataWithBytes:line length:used] options:0 error:NULL];
        @synchronized (gSlowCastActions) {
            [gSlowCastActions addObject:[asked objectForKey:@"action"] ?: @"?"];
        }
        [pool drain];
        sleep(1);
        (void)send(fd, "{\"ok\":true}\n", 12, MSG_NOSIGNAL);
        close(fd);
    }
    return NULL;
}

#define EXPECT(cond, fmt, ...) do { \
    if (!(cond)) { \
        fprintf(stderr, "FAIL [%s:%d]: " fmt "\n", __FILE__, __LINE__, ##__VA_ARGS__); \
        gFailures++; \
    } else { \
        printf("PASS: " fmt "\n", ##__VA_ARGS__); \
    } \
} while (0)

@interface LWTestFetcherDelegate : NSObject <LWSourceFetcherDelegate> {
@public
    BOOL done;
    NSString *sourceId;
    LWM3UParseResult *playlist;
    LWXMLTVParseResult *guide;
    NSString *errorMessage;
}
- (void)reset;
@end

@implementation LWTestFetcherDelegate
- (void)dealloc {
    [sourceId release];
    [playlist release];
    [guide release];
    [errorMessage release];
    [super dealloc];
}
- (void)reset {
    done = NO;
    [sourceId release]; sourceId = nil;
    [playlist release]; playlist = nil;
    [guide release]; guide = nil;
    [errorMessage release]; errorMessage = nil;
}
- (void)sourceFetcher:(LWSourceFetcher *)fetcher
     didFinishSourceId:(NSString *)sid
              playlist:(LWM3UParseResult *)list
                 guide:(LWXMLTVParseResult *)programs
                 error:(NSString *)errMsg {
    (void)fetcher;
    [sourceId release]; sourceId = [sid copy];
    [playlist release]; playlist = [list retain];
    [guide release]; guide = [programs retain];
    [errorMessage release]; errorMessage = [errMsg copy];
    done = YES;
}
@end

static BOOL pumpEngineUntil(LWStreamEngine *eng, double timeoutSec, BOOL (*pred)(LWStreamEngine *, void *), void *ctx) {
    NSTimeInterval deadline = [[NSDate date] timeIntervalSince1970] + timeoutSec;
    while ([[NSDate date] timeIntervalSince1970] < deadline) {
        [eng poll];
        if (pred(eng, ctx)) {
            return YES;
        }
        [[NSRunLoop currentRunLoop] runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.02]];
        usleep(20000);
    }
    [eng poll];
    return pred(eng, ctx);
}

static BOOL predFrames3(LWStreamEngine *eng, void *ctx) {
    (void)ctx;
    return [eng framesRendered] >= 3 && [eng videoWidth] > 0 && [eng videoHeight] > 0 && [eng currentFrame] != nil;
}

static BOOL predMultiTrackReady(LWStreamEngine *eng, void *ctx) {
    (void)ctx;
    return [eng framesRendered] >= 2 && [[eng audioTracks] count] >= 2 && [[eng subtitleTracks] count] >= 1;
}

static BOOL predSubtitleNonEmpty(LWStreamEngine *eng, void *ctx) {
    (void)ctx;
    return [[eng currentSubtitleText] length] > 0;
}

static BOOL predAudioTrack1(LWStreamEngine *eng, void *ctx) {
    (void)ctx;
    return [eng currentAudioTrack] == 1;
}

@interface LWTestLanguageDelegate : NSObject <LWSourceFetcherDelegate> {
@public
    NSDictionary *found;
}
@end

@implementation LWTestLanguageDelegate
- (void)dealloc { [found release]; [super dealloc]; }
- (void)sourceFetcher:(LWSourceFetcher *)f didFinishSourceId:(NSString *)s playlist:(LWM3UParseResult *)p
                guide:(LWXMLTVParseResult *)g error:(NSString *)e { (void)f; (void)s; (void)p; (void)g; (void)e; }
- (void)sourceFetcher:(LWSourceFetcher *)f didFindLanguages:(NSDictionary *)byIdentifier {
    (void)f;
    [found release];
    found = [byIdentifier retain];
}
@end

static BOOL lwSame(NSArray *names, NSString *line) {
    return [[names componentsJoinedByString:@";"] ?: @"" isEqualToString:line];
}

static NSDictionary *lwLookUp(NSString *identifier, NSString *table, BOOL download) {
    LWTestLanguageDelegate *del = [[[LWTestLanguageDelegate alloc] init] autorelease];
    LWSourceFetcher *fetcher = [[[LWSourceFetcher alloc] initWithDelegate:del] autorelease];
    [fetcher findLanguagesOf:[NSSet setWithObject:identifier] tablePath:table mayDownload:download];
    NSDate *end = [NSDate dateWithTimeIntervalSinceNow:3.0];
    while (!del->found && [end timeIntervalSinceNow] > 0) {
        [[NSRunLoop currentRunLoop] runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.05]];
    }
    return [[del->found retain] autorelease];
}

static void testLanguages(NSString *httpBase, NSString *tmpRoot) {
    // Names
    EXPECT([LWLanguageName(@"es") isEqualToString:@"Spanish"] && [LWLanguageName(@"SPA") isEqualToString:@"Spanish"]
           && [LWLanguageName(@"es-MX") isEqualToString:@"Spanish"] && [LWLanguageName(@"pt_BR") isEqualToString:@"Portuguese"],
           "A language has one name for its codes, with a region or without");
    EXPECT(!LWLanguageName(@"und") && !LWLanguageName(@"mul") && !LWLanguageName(@"") && !LWLanguageName(nil)
           && !LWLanguageName(@"english"), "What names no language gives none");
    for (NSString *code in [NSArray arrayWithObjects:@"mon", @"kaz", @"tam", @"cat", @"kur", @"zul", nil]) {
        EXPECT([LWLanguageName(code) length] > 3, "%s is %s", [code UTF8String], [LWLanguageName(code) UTF8String] ?: "unknown");
    }
    EXPECT(lwSame(LWLanguageNames(@"eng; Greek,ell;undefined"), @"English;Greek"), "A list may mix codes and names");
    EXPECT(lwSame(LWLanguageNames(nil), @"") && lwSame(LWLanguageNames(@" ; "), @""), "An empty list names none");

    // Reading and writing lists
    NSString *text = @"#EXTM3U\n"
        "#EXTINF:-1 tvg-id=\"a.fr\" tvg-language=\"French;English\" group-title=\"Spanish\",A\nhttp://127.0.0.1/a\n"
        "#EXTINF:-1 tvg-id=\"b.xx\" group-title=\"Arabic | News\",B\nhttp://127.0.0.1/b\n"
        "#EXTINF:-1 tvg-id=\"c.xx\" group-title=\"AR | News\",C\nhttp://127.0.0.1/c\n"
        "#EXTINF:-1 tvg-id=\"ERT1.gr\" group-title=\"News\",D\nhttp://127.0.0.1/d\n";
    NSArray *read = [[LWM3UParser parseData:[text dataUsingEncoding:NSUTF8StringEncoding] sourceId:@"s" basePath:nil baseURL:nil] channels];
    LWChannel *a = [read objectAtIndex:0], *b = [read objectAtIndex:1], *c = [read objectAtIndex:2], *d = [read objectAtIndex:3];
    EXPECT(lwSame([a languages], @"French;English") && [a languagesFromList], "tvg-language comes before the group");
    EXPECT([[a shortLanguage] isEqualToString:@"French +1"] && [[a languageLine] isEqualToString:@"French, English"], "Two languages in short and in full");
    EXPECT(lwSame([b languages], @"Arabic") && ![b languagesFromList], "A group that spells out a language gives it");
    EXPECT(![c languages] && ![d languages], "A group's country letters give no language");
    NSString *written = [LWM3UParser exportM3UForChannels:read];
    NSArray *again = [[LWM3UParser parseData:[written dataUsingEncoding:NSUTF8StringEncoding] sourceId:@"s" basePath:nil baseURL:nil] channels];
    EXPECT([again count] == 4 && lwSame([[again objectAtIndex:0] languages], @"French;English") && ![[again objectAtIndex:2] languages],
           "A written list keeps the languages");
    LWChannel *kept = [LWChannel fromPropertyList:[a propertyList]];
    EXPECT([[kept languages] isEqual:[a languages]] && [kept languagesFromList], "Saved channels keep their languages");
    NSMutableDictionary *broken = [NSMutableDictionary dictionaryWithDictionary:[a propertyList]];
    [broken setObject:[NSArray arrayWithObject:[NSNumber numberWithInt:3]] forKey:@"languages"];
    EXPECT(![[LWChannel fromPropertyList:broken] languages], "A damaged file gives no languages");

    // The public list
    NSString *json = @"[{\"channel\":\"ERT1.gr\",\"id\":\"SD\",\"alt_names\":[\"x \\\"} {\"],\"is_main\":true,\"languages\":[\"ell\"]},"
        "{\"channel\":\"Euronews.fr\",\"id\":\"English\",\"is_main\":false,\"languages\":[\"eng\"]},"
        "{\"channel\":\"Euronews.fr\",\"id\":\"French\",\"is_main\":true,\"languages\":[\"fra\",7,\"a b\"]},"
        "{\"channel\":\"None.xx\",\"id\":\"SD\",\"is_main\":true,\"languages\":[]},{\"channel\":3},{broken}, 5";
    NSData *table = LWLanguageTable([json dataUsingEncoding:NSUTF8StringEncoding]);
    NSDictionary *found = LWLanguagesInTable(table, [NSSet setWithObjects:@"ERT1.gr", @"euronews.fr", @"Euronews.fr@English",
                                                                         @"Euronews.fr@Gone", @"None.xx", @"Other.xx", nil]);
    EXPECT(lwSame([found objectForKey:@"ert1.gr"], @"Greek") && lwSame([found objectForKey:@"euronews.fr"], @"French")
           && lwSame([found objectForKey:@"euronews.fr@english"], @"English")
           && lwSame([found objectForKey:@"euronews.fr@gone"], @"French") && [found count] == 4,
           "The public list answers for a channel, a feed of it and a feed it does not know");
    EXPECT(![LWLanguageTable([@"<html>{}</html>" dataUsingEncoding:NSUTF8StringEncoding]) length] && ![LWLanguageTable(nil) length],
           "A web page in its place gives nothing");
    EXPECT([LWPublicCatalog publishesList:@"https://iptv-org.github.io/iptv/countries/gr.m3u"]
           && ![LWPublicCatalog publishesList:@"https://example.com/iptv-org.github.io/list.m3u"]
           && ![LWPublicCatalog publishesList:@"/home/someone/list.m3u"] && ![LWPublicCatalog publishesList:nil],
           "Only the public catalogs count as published");

    // The library
    LWLibrary *lib = [[[LWLibrary alloc] init] autorelease];
    [lib addOrUpdateSource:[LWSource sourceWithId:@"s" name:@"S" m3uLocation:@"/tmp/s.m3u" epgLocation:nil]];
    [lib replaceChannels:read forSourceId:@"s"];
    [lib applyLanguages:[NSDictionary dictionaryWithObjectsAndKeys:[NSArray arrayWithObject:@"German"], @"a.fr",
                                                                    [NSArray arrayWithObject:@"Greek"], @"ert1.gr", nil]];
    EXPECT(lwSame([a languages], @"French;English") && lwSame([d languages], @"Greek"), "Found languages never replace the list's own");
    NSCountedSet *spoken = [lib languagesInScope:@"all"];
    EXPECT([spoken countForObject:@"English"] == 1 && [spoken countForObject:@"Greek"] == 1
           && [spoken countForObject:LWLanguageNotListed] == 1, "The languages of a scope are counted");
    EXPECT([[lib channelsMatchingScope:@"all" query:nil language:@"English"] isEqual:[NSArray arrayWithObject:a]]
           && [[lib channelsMatchingScope:@"all" query:nil language:LWLanguageNotListed] isEqual:[NSArray arrayWithObject:c]]
           && [[lib channelsMatchingScope:@"group:News" query:nil language:@"English"] count] == 0
           && [[lib channelsMatchingScope:@"all" query:@"greek" language:nil] isEqual:[NSArray arrayWithObject:d]]
           && [[lib channelsMatchingScope:@"all" query:nil language:nil] count] == 4,
           "Channels are filtered by language, by category too, and found by its name");
    EXPECT(![lib setLanguages:[NSArray arrayWithObject:@"Welsh"] ofUnlistedChannel:d]
           && [lib setLanguages:[NSArray arrayWithObject:@"Welsh"] ofUnlistedChannel:c], "A stream only speaks for a channel without a language");
    [lib replaceChannels:[[LWM3UParser parseData:[text dataUsingEncoding:NSUTF8StringEncoding] sourceId:@"s" basePath:nil baseURL:nil] channels]
             forSourceId:@"s"];
    EXPECT([[lib channelsMatchingScope:@"all" query:nil language:@"Greek"] count] == 1
           && [[lib channelsMatchingScope:@"all" query:nil language:@"Welsh"] count] == 1, "A refresh keeps what was found out");

    // Fetching it
    if (!httpBase) return;
    NSFileManager *fm = [NSFileManager defaultManager];
    NSString *path = [tmpRoot stringByAppendingPathComponent:@"channel-languages.tsv"];
    setenv("LUMEN_TV_CATALOG_BASE_URL", [httpBase UTF8String], 1);
    EXPECT(!lwLookUp(@"ERT1.gr", path, NO) && ![fm fileExistsAtPath:path], "Someone's own lists never fetch the public one");
    EXPECT(lwSame([lwLookUp(@"ERT1.gr", path, YES) objectForKey:@"ert1.gr"], @"Greek") && [fm fileExistsAtPath:path],
           "The public list is fetched and kept");
    setenv("LUMEN_TV_CATALOG_BASE_URL", [[httpBase stringByAppendingString:@"/chaos/notfound"] UTF8String], 1);
    EXPECT(lwSame([lwLookUp(@"ERT1.gr", path, YES) objectForKey:@"ert1.gr"], @"Greek"), "The kept one answers without the network");
    [fm setAttributes:[NSDictionary dictionaryWithObject:[NSDate dateWithTimeIntervalSinceNow:-30.0 * 86400.0] forKey:NSFileModificationDate]
         ofItemAtPath:path error:NULL];
    EXPECT(lwSame([lwLookUp(@"ERT1.gr", path, YES) objectForKey:@"ert1.gr"], @"Greek"), "An old one answers when a new one cannot be had");
    [fm removeItemAtPath:path error:NULL];
    EXPECT(!lwLookUp(@"ERT1.gr", path, YES) && ![fm fileExistsAtPath:path], "A failed fetch leaves nothing behind");
    unsetenv("LUMEN_TV_CATALOG_BASE_URL");

    // The window's filter, kept for the next time
    NSString *state = [tmpRoot stringByAppendingPathComponent:@"languages"];
    LWWatchController *ctrl = [[LWWatchController alloc] initWithStateDirectory:state recordingsDirectory:tmpRoot];
    [[ctrl library] addOrUpdateSource:[LWSource sourceWithId:@"s" name:@"S" m3uLocation:@"/tmp/s.m3u" epgLocation:nil]];
    [[ctrl library] replaceChannels:read forSourceId:@"s"];
    [ctrl setLanguageFilter:@"Greek"];
    EXPECT([[ctrl currentFilteredChannels] isEqual:[NSArray arrayWithObject:d]], "The window shows the channels of the language");
    [ctrl flushCheckpointSilently];
    [ctrl release];
    ctrl = [[LWWatchController alloc] initWithStateDirectory:state recordingsDirectory:tmpRoot];
    EXPECT([[ctrl languageFilter] isEqualToString:@"Greek"] && [[ctrl currentFilteredChannels] count] == 1, "The filter is kept");
    [ctrl setLanguageFilter:nil];
    EXPECT(![ctrl languageFilter] && [[ctrl currentFilteredChannels] count] == 4, "All Languages shows every channel");
    [ctrl release];
}

int main(int argc, const char *argv[]) {
    NSAutoreleasePool *pool = [[NSAutoreleasePool alloc] init];
    if (argc < 2) {
        fprintf(stderr, "Usage: lumen-tv-tests <fixture-dir> [http-base-url]\n");
        return 2;
    }

    // Subprocess helper mode: verify SIGTERM / Quit exits cleanly and rapidly
    // even while a background GStreamer pipeline teardown is permanently wedged
    // on GST_PAD_STREAM_LOCK (reproducing the production eu-stack deadlock).
    if (argc >= 3 && strcmp(argv[1], "--quit-under-wedged-teardown") == 0) {
        setenv("LUMEN_TV_AUDIO_SINK", "null", 1);
        setenv("LUMEN_TV_ALLOW_LOCALHOST", "1", 1);
        setenv("LUMEN_TV_TEARDOWN_STALL_SEC", "0.15", 1);

        struct sigaction sa;
        memset(&sa, 0, sizeof(sa));
        sa.sa_handler = lwChildSigtermHandler;
        sigemptyset(&sa.sa_mask);
        sigaction(SIGTERM, &sa, NULL);

        NSString *base = [NSString stringWithUTF8String:argv[2]];
        NSString *validURI = [base stringByAppendingString:@"/chaos/valid/index.m3u8"];
        LWWatchController *ctrl = [[LWWatchController alloc]
            initWithStateDirectory:@"/tmp/lumen-tv-quit-child-state"
               recordingsDirectory:@"/tmp/lumen-tv-quit-child-rec"];
        LWChannel *ch = [[[LWChannel alloc] init] autorelease];
        [ch setChannelId:@"ch-wedged"];
        [ch setSourceId:@"src-wedged"];
        [ch setName:@"Wedged Stream"];
        [ch setStreamURI:validURI];
        [[ctrl library] replaceChannels:[NSArray arrayWithObject:ch] forSourceId:@"src-wedged"];

        if (![ctrl playChannelImmediate:ch]) {
            fprintf(stderr, "child: playChannelImmediate failed\n");
            return 3;
        }
        if (!pumpEngineUntil([ctrl engine], 8.0, predFrames3, NULL)) {
            fprintf(stderr, "child: stream did not render frames\n");
            return 4;
        }
        if (![[ctrl engine] simulateWedgedPipelineTeardownForTesting]) {
            fprintf(stderr, "child: simulateWedgedPipelineTeardownForTesting failed\n");
            return 5;
        }
        // Trigger teardown onto the background worker while GST_PAD_STREAM_LOCK is held.
        [ctrl stopPlayback:nil];
        usleep(40000);

        printf("READY\n");
        fflush(stdout);

        double deadline = lwTestMonotonicMs() + 5000.0;
        while (!gChildGotSigterm && lwTestMonotonicMs() < deadline) {
            [[NSRunLoop currentRunLoop] runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.02]];
            usleep(10000);
        }
        if (!gChildGotSigterm) {
            fprintf(stderr, "child: timed out waiting for SIGTERM\n");
            return 6;
        }

        // Execute the exact LWAppDelegate -applicationWillTerminate: shutdown path.
        [ctrl shutdownForTermination];
        if (![LWStreamEngine waitForPendingTeardownsWithTimeout:0.05]) {
            _exit(0);
        }
        [ctrl release];
        [pool drain];
        return 0;
    }

    setenv("LUMEN_TV_AUDIO_SINK", "null", 1);
    setenv("LUMEN_TV_ALLOW_LOCALHOST", "1", 1);
    setenv("LUMEN_TV_FAST_RECORD", "1", 1);

    NSFileManager *fm = [NSFileManager defaultManager];
    NSString *fixtureDir = [NSString stringWithUTF8String:argv[1]];
    NSString *httpBase = (argc >= 3) ? [NSString stringWithUTF8String:argv[2]] : nil;

    NSString *tmpRoot = @"/tmp/lumen-tv-test-data";
    [fm removeItemAtPath:tmpRoot error:NULL];
    [fm createDirectoryAtPath:tmpRoot withIntermediateDirectories:YES attributes:nil error:NULL];

    // ------------------------------------------------------------------
    // 1. LWM3UParser tests
    // ------------------------------------------------------------------
    NSString *m3uPath = [fixtureDir stringByAppendingPathComponent:@"channels.m3u"];
    NSData *m3uData = [NSData dataWithContentsOfFile:m3uPath];
    EXPECT(m3uData != nil && [m3uData length] > 0, "Loaded fixture channels.m3u (%lu bytes)",
           (unsigned long)[m3uData length]);

    LWM3UParseResult *m3uRes = [LWM3UParser parseData:m3uData
                                             sourceId:@"src-demo"
                                             basePath:m3uPath
                                              baseURL:nil];
    NSArray *channels = [m3uRes channels];
    EXPECT([channels count] == 6, "Parsed 6 channels from fixture channels.m3u (got %lu)",
           (unsigned long)[channels count]);
    EXPECT([[m3uRes embeddedEPGURL] length] > 0, "Extracted url-tvg from #EXTM3U header (%s)",
           [[m3uRes embeddedEPGURL] UTF8String]);

    BOOL sawTvgId = NO, sawChno = NO, sawGroup = NO, sawExistingStream = NO;
    LWChannel *hlsChannel = nil;
    LWChannel *multiTrackChannel = nil;
    for (LWChannel *ch in channels) {
        if ([[ch tvgId] length] > 0) sawTvgId = YES;
        if ([[ch channelNumber] length] > 0) sawChno = YES;
        if ([[ch groupTitle] length] > 0) sawGroup = YES;
        NSString *uri = [ch streamURI];
        if (uri && [uri hasPrefix:@"/"] && [fm fileExistsAtPath:uri]) {
            sawExistingStream = YES;
        }
        if (uri && ([uri rangeOfString:@".m3u8" options:NSCaseInsensitiveSearch].location != NSNotFound)) {
            if (!hlsChannel) hlsChannel = ch;
        }
        if (uri && ([uri rangeOfString:@"science" options:NSCaseInsensitiveSearch].location != NSNotFound ||
                    [uri rangeOfString:@".mkv" options:NSCaseInsensitiveSearch].location != NSNotFound)) {
            multiTrackChannel = ch;
        }
    }
    EXPECT(sawTvgId && sawChno && sawGroup, "Parsed tvg-id, tvg-chno, and group-title attributes");
    EXPECT(sawExistingStream, "Resolved relative stream path to existing local fixture file");

    // EXTVLCOPT parsing test
    NSString *vlcM3U =
        @"#EXTM3U\n"
        @"#EXTINF:-1 tvg-id=\"test.1\" tvg-chno=\"99\" group-title=\"Testing\",VLC Opt Channel\n"
        @"#EXTVLCOPT:http-user-agent=LumenWatchTestUA/2.0\n"
        @"#EXTVLCOPT:http-referrer=https://example.invalid/player\n"
        @"streams/sample.ts\n";
    LWM3UParseResult *vlcRes = [LWM3UParser parseData:[vlcM3U dataUsingEncoding:NSUTF8StringEncoding]
                                             sourceId:@"src-vlc"
                                             basePath:m3uPath
                                              baseURL:nil];
    LWChannel *vlcChan = ([[vlcRes channels] count] == 1) ? [[vlcRes channels] objectAtIndex:0] : nil;
    EXPECT(vlcChan != nil
           && [[vlcChan userAgent] isEqualToString:@"LumenWatchTestUA/2.0"]
           && [[vlcChan httpReferrer] isEqualToString:@"https://example.invalid/player"],
           "Parsed #EXTVLCOPT http-user-agent and http-referrer");

    // Direct single-HLS .m3u8 detection test
    NSString *hlsMediaPlaylist =
        @"#EXTM3U\n"
        @"#EXT-X-VERSION:3\n"
        @"#EXT-X-TARGETDURATION:2\n"
        @"#EXTINF:2.0,\n"
        @"seg0.ts\n"
        @"#EXT-X-ENDLIST\n";
    LWM3UParseResult *directHLS = [LWM3UParser parseData:[hlsMediaPlaylist dataUsingEncoding:NSUTF8StringEncoding]
                                                sourceId:@"src-hls"
                                                basePath:nil
                                                 baseURL:@"http://127.0.0.1:18923/streams/public/index.m3u8"];
    EXPECT([[directHLS channels] count] == 1
           && [[[[directHLS channels] objectAtIndex:0] streamURI] isEqualToString:@"http://127.0.0.1:18923/streams/public/index.m3u8"],
           "Detected direct single-HLS .m3u8 media playlist as 1 playable channel");

    // Multi-URL x-tvg-url (> 3 comma-separated country URLs) should be ignored
    NSString *multiTvgM3U =
        @"#EXTM3U x-tvg-url=\"http://a/1.xml, http://a/2.xml, http://a/3.xml, http://a/4.xml\"\n"
        @"#EXTINF:-1,Test\n"
        @"http://a/s.m3u8\n";
    LWM3UParseResult *multiTvgRes = [LWM3UParser parseData:[multiTvgM3U dataUsingEncoding:NSUTF8StringEncoding]
                                                  sourceId:@"src-multi-tvg"
                                                  basePath:nil
                                                   baseURL:nil];
    EXPECT([[multiTvgRes channels] count] == 1 && [[multiTvgRes embeddedEPGURL] length] == 0,
           "Ignored multi-URL x-tvg-url header (> 3 comma-separated URLs)");

    // ------------------------------------------------------------------
    // 1b. LWPublicCatalog & LWCatalogEntry tests
    // ------------------------------------------------------------------
    unsetenv("LUMEN_TV_CATALOG_BASE_URL");
    EXPECT([[LWPublicCatalog allEntries] count] == 13,
           "LWPublicCatalog contains 13 entries (got %lu)",
           (unsigned long)[[LWPublicCatalog allEntries] count]);
    EXPECT([[LWPublicCatalog regionalEntries] count] == 4
           && [[LWPublicCatalog topicEntries] count] == 9,
           "LWPublicCatalog has 4 regional and 9 topic entries (got %lu / %lu)",
           (unsigned long)[[LWPublicCatalog regionalEntries] count],
           (unsigned long)[[LWPublicCatalog topicEntries] count]);
    EXPECT([[LWPublicCatalog recommendedStarterEntries] count] == 3,
           "LWPublicCatalog has 3 recommended starter entries (got %lu)",
           (unsigned long)[[LWPublicCatalog recommendedStarterEntries] count]);

    LWCatalogEntry *usEntry = [LWPublicCatalog entryForId:@"catalog-freetv-us"];
    LWSource *usSource = [usEntry toSource];
    EXPECT(usEntry != nil
           && [usEntry hasProgramGuide] == YES
           && usSource != nil
           && [usSource ignoreEmbeddedEPG] == YES
           && [[usSource effectiveEPGLocation] length] > 0,
           "catalog-freetv-us has program guide, ignoreEmbeddedEPG=YES, and non-empty effectiveEPGLocation");

    LWCatalogEntry *globalEntry = [LWPublicCatalog entryForId:@"catalog-freetv-global"];
    LWSource *globalSource = [globalEntry toSource];
    EXPECT(globalEntry != nil
           && [globalEntry hasProgramGuide] == NO
           && globalSource != nil
           && [globalSource ignoreEmbeddedEPG] == YES
           && [globalSource effectiveEPGLocation] == nil,
           "catalog-freetv-global has no program guide, ignoreEmbeddedEPG=YES, and nil effectiveEPGLocation");

    // +exportM3UForChannels: round-trip
    NSString *exportedM3U = [LWM3UParser exportM3UForChannels:channels];
    EXPECT([exportedM3U length] > 0 && [exportedM3U hasPrefix:@"#EXTM3U"], "Exported M3U playlist");
    LWM3UParseResult *roundtripRes = [LWM3UParser parseData:[exportedM3U dataUsingEncoding:NSUTF8StringEncoding]
                                                   sourceId:@"src-rt"
                                                   basePath:m3uPath
                                                    baseURL:nil];
    EXPECT([[roundtripRes channels] count] == 6, "M3U export round-trip preserved 6 channels (got %lu)",
           (unsigned long)[[roundtripRes channels] count]);
    if ([[roundtripRes channels] count] == 6) {
        LWChannel *orig0 = [channels objectAtIndex:0];
        LWChannel *rt0 = [[roundtripRes channels] objectAtIndex:0];
        EXPECT([[orig0 name] isEqualToString:[rt0 name]]
               && [[orig0 streamURI] isEqualToString:[rt0 streamURI]]
               && [[orig0 tvgId] isEqualToString:[rt0 tvgId]],
               "M3U export round-trip preserved channel name, streamURI, and tvg-id");
    }

    // ------------------------------------------------------------------
    // 2. LWXMLTVParser tests (plain XML + gzipped .xml.gz + timestamps)
    // ------------------------------------------------------------------
    NSString *xmlPath = [fixtureDir stringByAppendingPathComponent:@"guide.xml"];
    NSString *xmlGzPath = [fixtureDir stringByAppendingPathComponent:@"guide.xml.gz"];
    NSData *xmlData = [NSData dataWithContentsOfFile:xmlPath];
    NSData *xmlGzData = [NSData dataWithContentsOfFile:xmlGzPath];
    NSString *epgErr = nil;
    LWXMLTVParseResult *epgRes = [LWXMLTVParser parseData:xmlData error:&epgErr];
    EXPECT(epgRes != nil && epgErr == nil && [epgRes totalPrograms] > 0,
           "Parsed guide.xml (%lu programs)", (unsigned long)[epgRes totalPrograms]);

    NSString *gzErr = nil;
    LWXMLTVParseResult *gzRes = [LWXMLTVParser parseData:xmlGzData error:&gzErr];
    EXPECT(gzRes != nil && gzErr == nil && [gzRes totalPrograms] == [epgRes totalPrograms],
           "Parsed gzipped guide.xml.gz (%lu programs)", (unsigned long)[gzRes totalPrograms]);

    BOOL validUTC = NO, validPlus1 = NO, validMinus5 = NO, validBad = YES;
    NSTimeInterval tsUTC = [LWXMLTVParser parseXMLTVTimestamp:@"20261220120000 +0000" valid:&validUTC];
    NSTimeInterval tsPlus1 = [LWXMLTVParser parseXMLTVTimestamp:@"20261220130000 +0100" valid:&validPlus1];
    NSTimeInterval tsMinus5 = [LWXMLTVParser parseXMLTVTimestamp:@"20261220070000 -0500" valid:&validMinus5];
    [LWXMLTVParser parseXMLTVTimestamp:@"invalid-date" valid:&validBad];
    EXPECT(validUTC && validPlus1 && validMinus5 && !validBad
           && fabs(tsUTC - tsPlus1) < 1.0 && fabs(tsUTC - tsMinus5) < 1.0,
           "XMLTV timezone timestamp parsing matched across +0000, +0100, -0500");

    // ------------------------------------------------------------------
    // 3. LWSourceFetcher tests (offline blocking + loopback HTTP fetch)
    // ------------------------------------------------------------------
    NSString *offResolved = nil, *offErr = nil;
    NSData *blocked = [LWSourceFetcher loadLocationSynchronously:@"https://example.com/playlist.m3u"
                                                   offlineOnly:YES
                                                  resolvedPath:&offResolved
                                                         error:&offErr];
    EXPECT(blocked == nil && offErr != nil, "Offline mode blocked external HTTPS URL (%s)",
           offErr ? [offErr UTF8String] : "nil");

    if (httpBase) {
        NSString *httpM3UURL = [httpBase stringByAppendingString:@"/channels.m3u"];
        NSString *httpEPGURL = [httpBase stringByAppendingString:@"/guide.xml.gz"];
        NSString *syncErr = nil, *syncRes = nil;
        NSData *httpM3U = [LWSourceFetcher loadLocationSynchronously:httpM3UURL
                                                       offlineOnly:NO
                                                      resolvedPath:&syncRes
                                                             error:&syncErr];
        EXPECT(httpM3U != nil && syncErr == nil && [httpM3U length] > 0,
               "Synchronously fetched M3U over loopback HTTP (%lu bytes)", (unsigned long)[httpM3U length]);

        LWTestFetcherDelegate *fdel = [[[LWTestFetcherDelegate alloc] init] autorelease];
        LWSourceFetcher *fetcher = [[[LWSourceFetcher alloc] initWithDelegate:fdel] autorelease];
        [fetcher setOfflineOnly:YES];
        LWSource *extSrc = [LWSource sourceWithId:@"ext-1"
                                             name:@"Blocked External"
                                      m3uLocation:@"https://example.com/live.m3u"
                                      epgLocation:nil];
        [fetcher fetchSource:extSrc];
        NSTimeInterval fDeadline = [[NSDate date] timeIntervalSince1970] + 3.0;
        while (!fdel->done && [[NSDate date] timeIntervalSince1970] < fDeadline) {
            [[NSRunLoop currentRunLoop] runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.05]];
        }
        EXPECT(fdel->done && fdel->errorMessage != nil && fdel->playlist == nil,
               "Async LWSourceFetcher blocked external URL in offlineOnly mode");

        [fdel reset];
        [fetcher setOfflineOnly:NO];
        LWSource *httpSrc = [LWSource sourceWithId:@"http-1"
                                              name:@"Loopback HTTP"
                                       m3uLocation:httpM3UURL
                                       epgLocation:httpEPGURL];
        [fetcher fetchSource:httpSrc];
        fDeadline = [[NSDate date] timeIntervalSince1970] + 6.0;
        while (!fdel->done && [[NSDate date] timeIntervalSince1970] < fDeadline) {
            [[NSRunLoop currentRunLoop] runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.05]];
        }
        EXPECT(fdel->done && fdel->errorMessage == nil && fdel->playlist != nil && fdel->guide != nil,
               "Async LWSourceFetcher loaded M3U (%lu channels) and .xml.gz EPG (%lu programs) over loopback HTTP",
               (unsigned long)[[fdel->playlist channels] count], (unsigned long)[fdel->guide totalPrograms]);

        setenv("LUMEN_TV_CATALOG_BASE_URL", [httpBase UTF8String], 1);
        LWCatalogEntry *usOverride = [LWPublicCatalog entryForId:@"catalog-freetv-us"];
        LWSource *usOverrideSrc = [usOverride toSource];
        EXPECT(usOverride != nil && usOverrideSrc != nil,
               "Loaded catalog-freetv-us override entry for loopback HTTP");
        [fdel reset];
        [fetcher fetchSource:usOverrideSrc];
        fDeadline = [[NSDate date] timeIntervalSince1970] + 6.0;
        while (!fdel->done && [[NSDate date] timeIntervalSince1970] < fDeadline) {
            [[NSRunLoop currentRunLoop] runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.05]];
        }
        EXPECT(fdel->done && fdel->errorMessage == nil
               && [[fdel->playlist channels] count] > 0
               && [fdel->guide totalPrograms] > 0,
               "Fetched catalog-freetv-us M3U (%lu channels) and EPG (%lu programs) over loopback HTTP",
               (unsigned long)[[fdel->playlist channels] count], (unsigned long)[fdel->guide totalPrograms]);
        unsetenv("LUMEN_TV_CATALOG_BASE_URL");
    }

    testLanguages(httpBase, tmpRoot);

    // ------------------------------------------------------------------
    // 4. LWLibrary queries, EPG windows, favorites undo/redo, trash undo, checkpoint
    // ------------------------------------------------------------------
    LWLibrary *lib = [[[LWLibrary alloc] init] autorelease];
    LWSource *demoSrc = [LWSource sourceWithId:@"src-demo"
                                          name:@"Demo IPTV"
                                   m3uLocation:m3uPath
                                   epgLocation:xmlPath];
    [lib addOrUpdateSource:demoSrc];
    [lib replaceChannels:channels forSourceId:@"src-demo"];
    [lib mergeEPGResult:epgRes forSourceId:@"src-demo"];

    EXPECT([[lib allChannels] count] == 6, "LWLibrary holds 6 channels");
    NSArray *groups = [lib groupTitles];
    EXPECT([groups count] >= 1, "LWLibrary discovered %lu channel groups", (unsigned long)[groups count]);
    if ([groups count] > 0) {
        NSString *g0 = [groups objectAtIndex:0];
        NSString *groupScope = [NSString stringWithFormat:@"group:%@", g0];
        NSArray *gFiltered = [lib channelsMatchingScope:groupScope query:nil];
        EXPECT([gFiltered count] >= 1 && [gFiltered count] < 6,
               "Group filter '%s' returned %lu channels", [g0 UTF8String], (unsigned long)[gFiltered count]);
    }
    NSString *firstChanName = [[channels objectAtIndex:0] name];
    NSArray *qFiltered = [lib channelsMatchingScope:nil query:firstChanName];
    EXPECT([qFiltered count] >= 1 && [qFiltered count] < 6,
           "Search filter '%s' returned %lu channels", [firstChanName UTF8String], (unsigned long)[qFiltered count]);

    NSTimeInterval nowTs = [[NSDate date] timeIntervalSince1970];
    BOOL foundCurrentProg = NO, foundNextProg = NO, foundWindowProgs = NO;
    for (LWChannel *ch in channels) {
        LWProgram *cur = [lib currentProgramForChannel:ch at:nowTs];
        LWProgram *nxt = [lib nextProgramForChannel:ch at:nowTs];
        NSArray *win = [lib programsForChannel:ch from:nowTs - 3600.0 to:nowTs + 14400.0];
        if (cur) foundCurrentProg = YES;
        if (nxt) foundNextProg = YES;
        if ([win count] > 0) foundWindowProgs = YES;
    }
    EXPECT(foundCurrentProg && foundNextProg && foundWindowProgs,
           "LWLibrary EPG current/next/timeline window queries succeeded");

    // Favorites reorder + Undo/Redo
    NSString *c0Id = [[channels objectAtIndex:0] channelId];
    NSString *c1Id = [[channels objectAtIndex:1] channelId];
    [lib setFavorite:YES forChannelId:c0Id];
    [lib setFavorite:YES forChannelId:c1Id];
    NSArray *favBefore = [[lib favoriteIds] copy];
    NSString *firstFav = [favBefore objectAtIndex:0];
    BOOL moved = [lib moveFavoriteChannelId:firstFav byOffset:1];
    NSArray *favMoved = [[lib favoriteIds] copy];
    EXPECT(moved && ![favMoved isEqualToArray:favBefore] && [lib canUndo],
           "Moved favorite channel and pushed undo action");
    EXPECT([lib performUndo] && [[lib favoriteIds] isEqualToArray:favBefore] && [lib canRedo],
           "Undo restored favorite order");
    EXPECT([lib performRedo] && [[lib favoriteIds] isEqualToArray:favMoved],
           "Redo reapplied favorite order");
    [favBefore release];
    [favMoved release];

    [lib recordRecentChannelId:c0Id];

    // Recording Trash + Undo file restoration
    NSString *recDir = [tmpRoot stringByAppendingPathComponent:@"recordings"];
    NSString *trashDir = [tmpRoot stringByAppendingPathComponent:@"trash"];
    [fm createDirectoryAtPath:recDir withIntermediateDirectories:YES attributes:nil error:NULL];
    [fm createDirectoryAtPath:trashDir withIntermediateDirectories:YES attributes:nil error:NULL];
    NSString *dummyTsPath = [recDir stringByAppendingPathComponent:@"dummy-show.ts"];
    [@"TSDATA" writeToFile:dummyTsPath atomically:YES encoding:NSUTF8StringEncoding error:NULL];

    LWRecording *dummyRec = [[[LWRecording alloc] init] autorelease];
    [dummyRec setRecordingId:@"rec-dummy-1"];
    [dummyRec setChannelId:c0Id];
    [dummyRec setChannelName:firstChanName];
    [dummyRec setProgramTitle:@"Dummy News"];
    [dummyRec setFilePath:dummyTsPath];
    [dummyRec setStartedAt:nowTs - 60.0];
    [dummyRec setEndedAt:nowTs];
    [dummyRec setDurationSeconds:60.0];
    [dummyRec setByteSize:6];
    [dummyRec setStatus:LWRecordingCompleted];
    [lib addOrUpdateRecording:dummyRec];

    NSString *trashErr = nil;
    BOOL trashed = [lib trashRecordingId:@"rec-dummy-1" trashDirectory:trashDir error:&trashErr];
    EXPECT(trashed && trashErr == nil && ![fm fileExistsAtPath:dummyTsPath]
           && [lib recordingForId:@"rec-dummy-1"] == nil,
           "Trashed recording moved file and removed entry");
    EXPECT([lib performUndo] && [fm fileExistsAtPath:dummyTsPath]
           && [lib recordingForId:@"rec-dummy-1"] != nil,
           "Undo restored trashed recording file and library entry");

    // Checkpoint round-trip
    NSDictionary *ckpt = [lib checkpointDictionary];
    LWLibrary *restored = [[[LWLibrary alloc] init] autorelease];
    [restored restoreFromCheckpointDictionary:ckpt];
    EXPECT([[restored sources] count] == [[lib sources] count]
           && [[restored allChannels] count] == [[lib allChannels] count]
           && [[restored favoriteIds] isEqualToArray:[lib favoriteIds]]
           && [[restored recentIds] isEqualToArray:[lib recentIds]]
           && [[restored recordings] count] == [[lib recordings] count],
           "Checkpoint dictionary round-trip preserved sources, channels, favorites, recents, and recordings");

    // ------------------------------------------------------------------
    // 5. LWStreamEngine tests (HLS playback + multi-track audio & subtitles)
    // ------------------------------------------------------------------
    EXPECT([LWStreamEngine isGStreamerAvailable], "GStreamer stream engine is available");
    LWStreamEngine *eng = [[[LWStreamEngine alloc] init] autorelease];

    NSString *hlsLocalPath = [fixtureDir stringByAppendingPathComponent:@"streams/public/index.m3u8"];
    NSString *hlsURI = httpBase
        ? [httpBase stringByAppendingString:@"/streams/public/index.m3u8"]
        : ([fm fileExistsAtPath:hlsLocalPath] ? hlsLocalPath : [hlsChannel streamURI]);
    BOOL openedHLS = [eng openURI:hlsURI userAgent:nil referrer:nil isLive:YES autoPlay:YES];
    EXPECT(openedHLS, "Opened HLS stream (%s)", [hlsURI UTF8String]);
    BOOL hlsRendered = pumpEngineUntil(eng, 8.0, predFrames3, NULL);
    EXPECT(hlsRendered, "HLS rendered %llu frames (%dx%d, frame=%p)",
           [eng framesRendered], [eng videoWidth], [eng videoHeight], [eng currentFrame]);
    [eng stop];

    // Multi-track stream (audioTracks >= 2, subtitleTracks >= 1)
    NSString *multiPath = nil;
    NSString *candMkv = [fixtureDir stringByAppendingPathComponent:@"streams/science.mkv"];
    NSString *candTs = [fixtureDir stringByAppendingPathComponent:@"streams/science.ts"];
    if ([fm fileExistsAtPath:candMkv]) multiPath = candMkv;
    else if ([fm fileExistsAtPath:candTs]) multiPath = candTs;
    else if (multiTrackChannel) multiPath = [multiTrackChannel streamURI];
    else multiPath = hlsLocalPath;

    BOOL openedMulti = [eng openURI:multiPath userAgent:nil referrer:nil isLive:NO autoPlay:YES];
    EXPECT(openedMulti, "Opened multi-track stream (%s)", [multiPath UTF8String]);
    BOOL tracksReady = pumpEngineUntil(eng, 8.0, predMultiTrackReady, NULL);
    EXPECT(tracksReady, "Discovered %lu audio tracks and %lu subtitle tracks",
           (unsigned long)[[eng audioTracks] count], (unsigned long)[[eng subtitleTracks] count]);

    [eng selectAudioTrack:1];
    pumpEngineUntil(eng, 6.0, predAudioTrack1, NULL);       // a busy computer switches later
    EXPECT([eng currentAudioTrack] == 1, "Selected audio track 1 (current=%ld)", (long)[eng currentAudioTrack]);

    [eng selectSubtitleTrack:0];
    BOOL gotSubtitle = pumpEngineUntil(eng, 6.0, predSubtitleNonEmpty, NULL);
    EXPECT(gotSubtitle, "Received live subtitle cue on track 0 ('%s')",
           [[eng currentSubtitleText] UTF8String]);

    [eng selectSubtitleTrack:-1];
    for (int i = 0; i < 10; i++) { [eng poll]; usleep(20000); }
    EXPECT([eng currentSubtitleTrack] == -1 && [[eng currentSubtitleText] length] == 0,
           "Cleared subtitle cue when track set to -1");
    [eng stop];

    // ------------------------------------------------------------------
    // 6. LWStreamRecorder DVR test + playback verification
    // ------------------------------------------------------------------
    LWStreamRecorder *recorder = [[[LWStreamRecorder alloc] init] autorelease];
    LWChannel *recChan = hlsChannel ? hlsChannel : [channels objectAtIndex:0];
    NSString *recStreamURI = hlsLocalPath;
    if (![fm fileExistsAtPath:recStreamURI] && recChan) {
        recStreamURI = [recChan streamURI];
    }
    NSString *recErr = nil;
    LWRecording *startedRec = [recorder startRecordingChannel:recChan
                                                 programTitle:@"DVR Integration Test"
                                                    streamURI:recStreamURI
                                                    userAgent:[recChan userAgent]
                                                     referrer:[recChan httpReferrer]
                                              outputDirectory:recDir
                                                        error:&recErr];
    EXPECT(startedRec != nil && recErr == nil && [recorder isRecording],
           "Started lossless DVR stream capture");

    NSTimeInterval recDeadline = [[NSDate date] timeIntervalSince1970] + 8.0;
    NSTimeInterval recMinStop = [[NSDate date] timeIntervalSince1970] + 1.5;
    while ([recorder isRecording] && [[NSDate date] timeIntervalSince1970] < recDeadline) {
        [recorder poll];
        LWRecording *act = [recorder activeRecording];
        if (act && [act byteSize] > 4096 && [[NSDate date] timeIntervalSince1970] >= recMinStop) {
            break;
        }
        usleep(50000);
    }
    LWRecording *finishedRec = [recorder isRecording]
        ? [recorder stopRecordingCanceled:NO]
        : startedRec;
    NSDictionary *recAttrs = [fm attributesOfItemAtPath:[finishedRec filePath] error:NULL];
    unsigned long long fileSize = [recAttrs fileSize];
    EXPECT(finishedRec != nil
           && [finishedRec status] == LWRecordingCompleted
           && [fm fileExistsAtPath:[finishedRec filePath]]
           && fileSize > 0,
           "Completed DVR recording to %s (%llu bytes)",
           [[finishedRec filePath] UTF8String], fileSize);

    BOOL openedRecorded = [eng openURI:[finishedRec filePath] userAgent:nil referrer:nil isLive:NO autoPlay:YES];
    BOOL playedRecorded = openedRecorded && pumpEngineUntil(eng, 6.0, predFrames3, NULL);
    EXPECT(playedRecorded, "Played back recorded MPEG-TS file in LWStreamEngine (%llu frames, %dx%d)",
           [eng framesRendered], [eng videoWidth], [eng videoHeight]);
    [eng stop];

    // ------------------------------------------------------------------------
    // 7. Smart Source Auto-Naming, Legacy Host Migration & #PLAYLIST Title
    // ------------------------------------------------------------------------
    EXPECT([[LWSource suggestedNameForM3ULocation:@"https://iptv-org.github.io/iptv/countries/gr.m3u"] isEqualToString:@"Greece"],
           "Auto-named iptv-org countries/gr.m3u to 'Greece'");
    EXPECT([[LWSource suggestedNameForM3ULocation:@"https://iptv-org.github.io/iptv/languages/ell.m3u"] isEqualToString:@"Greek"],
           "Auto-named iptv-org languages/ell.m3u to 'Greek'");
    EXPECT([[LWSource suggestedNameForM3ULocation:@"https://raw.githubusercontent.com/Free-TV/IPTV/master/playlists/playlist_greece.m3u8"] isEqualToString:@"Greece"],
           "Auto-named Free-TV playlist_greece.m3u8 to 'Greece'");
    EXPECT([[LWSource suggestedNameForM3ULocation:@"https://iptv-org.github.io/iptv/categories/animation.m3u"] isEqualToString:@"Animation"],
           "Auto-named iptv-org categories/animation.m3u to 'Animation'");

    LWSource *migratedSrc = [LWSource fromPropertyList:[NSDictionary dictionaryWithObjectsAndKeys:
        @"src-gr", @"sourceId",
        @"iptv-org.github.io", @"name",
        @"https://iptv-org.github.io/iptv/countries/gr.m3u", @"m3uLocation",
        nil]];
    EXPECT(migratedSrc != nil && [[migratedSrc name] isEqualToString:@"Greece"],
           "Auto-migrated legacy 'iptv-org.github.io' source name to '%s'",
           [[migratedSrc name] UTF8String]);

    NSString *playlistTagM3U = @"#EXTM3U\n#PLAYLIST:Hellas Public Broadcasts\n#EXTINF:-1,ERT News\nhttp://127.0.0.1:18923/streams/public/index.m3u8\n";
    LWM3UParseResult *ptRes = [LWM3UParser parseData:[playlistTagM3U dataUsingEncoding:NSUTF8StringEncoding]
                                            sourceId:@"s-pt"
                                            basePath:nil
                                             baseURL:nil];
    EXPECT([[ptRes playlistTitle] isEqualToString:@"Hellas Public Broadcasts"],
           "Parsed #PLAYLIST directive ('%s')", [[ptRes playlistTitle] UTF8String]);

    // ------------------------------------------------------------------------
    // 8. 5,000-Channel + 100,000-Program Scale, Search Latency & Poll Isolation
    // ------------------------------------------------------------------------
    {
        NSAutoreleasePool *scalePool = [[NSAutoreleasePool alloc] init];
        LWLibrary *scaleLib = [[[LWLibrary alloc] init] autorelease];
        LWSource *scaleSrc = [LWSource sourceWithId:@"scale-src"
                                               name:@"Scale Benchmark"
                                        m3uLocation:@"https://example.invalid/scale.m3u"
                                        epgLocation:nil];
        [scaleLib addOrUpdateSource:scaleSrc];

        const NSUInteger kNumCh = 5000;
        const NSUInteger kProgsPerCh = 20; // 100,000 total XMLTV programs
        NSMutableArray *scaleChans = [NSMutableArray arrayWithCapacity:kNumCh];
        NSMutableDictionary *progMap = [NSMutableDictionary dictionaryWithCapacity:kNumCh];
        NSMutableDictionary *dispMap = [NSMutableDictionary dictionaryWithCapacity:kNumCh];
        NSTimeInterval baseNow = floor([[NSDate date] timeIntervalSince1970] / 1800.0) * 1800.0;

        for (NSUInteger i = 0; i < kNumCh; i++) {
            LWChannel *c = [[[LWChannel alloc] init] autorelease];
            NSString *cid = [NSString stringWithFormat:@"scale:%05lu", (unsigned long)i];
            NSString *tvg = [NSString stringWithFormat:@"ch%05lu.tv", (unsigned long)i];
            NSString *cname = (i % 97 == 0)
                ? [NSString stringWithFormat:@"CNBC World %lu", (unsigned long)i]
                : [NSString stringWithFormat:@"Channel %05lu HD", (unsigned long)i];
            [c setChannelId:cid];
            [c setSourceId:@"scale-src"];
            [c setName:cname];
            [c setTvgId:tvg];
            [c setTvgName:cname];
            [c setChannelNumber:[NSString stringWithFormat:@"%lu", (unsigned long)(i + 1)]];
            [c setGroupTitle:(i % 5 == 0) ? @"News" : @"General"];
            [c setStreamURI:@"http://127.0.0.1:18923/streams/public/index.m3u8"];
            [scaleChans addObject:c];

            NSMutableArray *plist = [NSMutableArray arrayWithCapacity:kProgsPerCh];
            for (NSUInteger p = 0; p < kProgsPerCh; p++) {
                LWProgram *pr = [[[LWProgram alloc] init] autorelease];
                NSTimeInterval st = baseNow + ((NSInteger)p - 5) * 1800.0;
                [pr setProgramId:[NSString stringWithFormat:@"p-%lu-%lu", (unsigned long)i, (unsigned long)p]];
                [pr setChannelTvgId:tvg];
                [pr setTitle:(p == 5 && (i % 131 == 0))
                    ? @"CN Evening Market Report"
                    : [NSString stringWithFormat:@"Program Slot %lu", (unsigned long)p]];
                [pr setStartTimestamp:st];
                [pr setStopTimestamp:st + 1800.0];
                [plist addObject:pr];
            }
            [progMap setObject:plist forKey:tvg];
            [dispMap setObject:cname forKey:tvg];
        }

        [scaleLib replaceChannels:scaleChans forSourceId:@"scale-src"];
        LWXMLTVParseResult *scaleEPG = [[[LWXMLTVParseResult alloc] init] autorelease];
        [scaleEPG setProgramsByChannelId:progMap];
        [scaleEPG setChannelDisplayNames:dispMap];
        [scaleEPG setTotalPrograms:(kNumCh * kProgsPerCh)];
        [scaleLib mergeEPGResult:scaleEPG forSourceId:@"scale-src"];

        // Verify full 5,000-channel checkpoint persistence (no 2,500 truncation)
        NSDictionary *scaleSnap = [scaleLib checkpointDictionary];
        LWLibrary *restoredScale = [[[LWLibrary alloc] init] autorelease];
        [restoredScale restoreFromCheckpointDictionary:scaleSnap];
        EXPECT([[restoredScale allChannels] count] == kNumCh,
               "Full 5,000-channel checkpoint round-trip preserved %lu channels (expected %lu)",
               (unsigned long)[[restoredScale allChannels] count], (unsigned long)kNumCh);

        // Warm EPG key resolution cache once (as initial list/guide display does), then time 20 incremental queries
        (void)[scaleLib channelsMatchingScope:@"all" query:@"c"];
        NSArray *queries = [NSArray arrayWithObjects:
            @"c", @"cn", @"cnb", @"cnbc", @"cnb", @"cn", @"market", @"report",
            @"hd", @"news", @"0499", @"cn", @"cnbc world", @"evening", @"slot 5",
            @"general", @"channel 01", @"cn", @"cnb", @"cnbc", nil];
        LWTestCallClock t0 = lwTestCallStart();
        NSUInteger lastMatches = 0;
        for (NSString *q in queries) {
            NSArray *m = [scaleLib channelsMatchingScope:@"all" query:q];
            lastMatches = [m count];
        }
        double meanFilterMs = lwTestCallMs(t0) / (double)[queries count];
        EXPECT(lastMatches > 0 && meanFilterMs < 5.0,
               "5k-channel + 100k-program incremental search averaged %.3f ms (< 5.0 ms, matches=%lu)",
               meanFilterMs, (unsigned long)lastMatches);

        // Live 300-iteration pollEvents frame-tick benchmark while streaming HLS
        BOOL liveOk = [eng openURI:hlsURI userAgent:nil referrer:nil isLive:YES autoPlay:YES];
        BOOL primed = liveOk && pumpEngineUntil(eng, 8.0, predFrames3, NULL);
        // Drain any remaining initial track/dimension state flags once
        (void)[eng pollEvents];

        [scaleLib resetFilterEvaluationCount];
        NSUInteger frameFlagsSeen = 0;
        NSUInteger unexpectedStateFlags = 0;
        double pollMs = 0.0;
        for (int iter = 0; iter < 300; iter++) {
            NSAutoreleasePool *tickPool = [[NSAutoreleasePool alloc] init];
            LWTestCallClock tick = lwTestCallStart();
            LWEnginePollFlags flags = [eng pollEvents];
            if (flags & LWEnginePollFrame) frameFlagsSeen++;
            if (flags & LWEnginePollState) {
                unexpectedStateFlags++;
                (void)[scaleLib channelsMatchingScope:@"all" query:@"cn"];
            }
            pollMs += lwTestCallMs(tick);
            [tickPool drain];
            // The first ticks wait for frames, which is not the ticks' own time.
            if (iter < 15) usleep(8000);
        }
        double meanPollMs = pollMs / 300.0;
        [eng stop];

        EXPECT(primed && frameFlagsSeen > 0 && [scaleLib filterEvaluationCount] == 0 && meanPollMs < 0.5,
               "300 live pollEvents ticks triggered %lu filter scans (expected 0), stateChanges=%lu, frames=%lu, mean=%.3f ms (< 0.5 ms)",
               (unsigned long)[scaleLib filterEvaluationCount],
               (unsigned long)unexpectedStateFlags,
               (unsigned long)frameFlagsSeen,
               meanPollMs);

        [scalePool drain];
    }

    // ------------------------------------------------------------------------
    // 9. Picture-in-Picture State, 16:9 Clamping & Uninterrupted Playback
    // ------------------------------------------------------------------------
    {
        LWPipSession *pip = [[[LWPipSession alloc] init] autorelease];
        EXPECT(![pip isActive]
               && [[pip windowTitle] isEqualToString:@"Watch — Picture in Picture"]
               && [[pip toggleActionAccessibilityLabel] isEqualToString:@"Enter Picture in Picture"],
               "LWPipSession starts inactive with expected window title and AT-SPI label");
        NSSize defSz = [pip defaultSize];
        NSSize minSz = [pip minSize];
        EXPECT(fabs(defSz.width - 384.0) < 0.5 && fabs(defSz.height - 216.0) < 0.5
               && fabs(minSz.width - 288.0) < 0.5 && fabs(minSz.height - 162.0) < 0.5,
               "LWPipSession defaults to 384x216 with 288x162 minimum (16:9)");
        NSSize clampedMin = [pip fittedSizeForProposedSize:NSMakeSize(120.0, 90.0)];
        NSSize clampedMid = [pip fittedSizeForProposedSize:NSMakeSize(512.0, 400.0)];
        EXPECT(fabs(clampedMin.width - 288.0) < 0.5 && fabs(clampedMin.height - 162.0) < 0.5
               && fabs((clampedMid.width / clampedMid.height) - (16.0 / 9.0)) < 0.02,
               "LWPipSession clamps minimum to 288x162 and preserves 16:9 aspect (mid=%.0fx%.0f)",
               clampedMid.width, clampedMid.height);

        // Start real HLS playback, enter PiP, confirm decoding keeps running, return, then close PiP
        BOOL pipOpened = [eng openURI:hlsURI userAgent:nil referrer:nil isLive:YES autoPlay:YES];
        BOOL pipPrimed = pipOpened && pumpEngineUntil(eng, 8.0, predFrames3, NULL);
        unsigned long long framesBeforePip = [eng framesRendered];
        [pip enterPip];
        EXPECT(pipPrimed && [pip isActive]
               && [[pip toggleActionAccessibilityLabel] isEqualToString:@"Return to Full Window"],
               "Entered Picture in Picture with AT-SPI label 'Return to Full Window'");
        usleep(220000);
        [eng poll];
        unsigned long long framesDuringPip = [eng framesRendered];
        EXPECT(framesDuringPip >= framesBeforePip && [eng isPlaying],
               "Live playback continued uninterrupted in PiP (frames %llu -> %llu)",
               framesBeforePip, framesDuringPip);
        [pip returnToFullWindow];
        EXPECT(![pip isActive] && [eng isPlaying]
               && [[pip toggleActionAccessibilityLabel] isEqualToString:@"Enter Picture in Picture"],
               "Returned to full window without interrupting playback");
        [pip enterPip];
        BOOL shouldStop = NO;
        [pip closePipWithActivePlayback:[eng isPlaying] shouldStopPlayback:&shouldStop];
        if (shouldStop) [eng stop];
        EXPECT(shouldStop && ![pip isActive] && [eng state] == LWPlayerStopped,
               "Closing PiP stops active playback cleanly per Purposeful Lifetime");
    }

    // ------------------------------------------------------------------------
    // 10. 220-Switch Local Chaos Regression (mid-stall, hang, 404, valid HLS)
    // ------------------------------------------------------------------------
    // Main-thread budget justification:
    //   16.67 ms is one 60 Hz display frame and 50 ms is the HIG perceptual
    //   immediate-feedback ceiling. Because pipeline teardown runs off the main
    //   thread and audio sink probing is cached, every openURI: and stop call on
    //   the main thread should finish well within 25.0 ms (~1.5 frames at 60 Hz)
    //   even under containerized 4-core CPU limits. Time the thread spent only
    //   waiting for a processor on a busy computer is not counted.
    if (httpBase) {
        NSAutoreleasePool *chaosPool = [[NSAutoreleasePool alloc] init];
        const double kMaxMainThreadCallMs = 25.0;
        // A call that waits on a stream or a teardown waits far longer: on the
        // hanging server, or forever on a wedged pipeline. One slow call under
        // this is a busy computer; the 95th percentile still holds 25 ms.
        const double kMaxStallMs = 100.0;

        NSString *chaosHangURI = [httpBase stringByAppendingString:@"/chaos/hang/index.m3u8"];
        NSString *chaosMidStallURI = [httpBase stringByAppendingString:@"/chaos/midstall/index.m3u8"];
        NSString *chaos404URI = [httpBase stringByAppendingString:@"/chaos/notfound/index.m3u8"];
        NSString *chaosValidURI = [httpBase stringByAppendingString:@"/chaos/valid/index.m3u8"];
        NSArray *chaosURIs = [NSArray arrayWithObjects:
            chaosHangURI, chaosMidStallURI, chaos404URI, chaosValidURI, nil];

        // Warm up the bounded 4-worker teardown pool & glibc thread arenas first
        // so post-warmup RSS delta measures real pipeline/frame retention.
        for (int w = 0; w < 24; w++) {
            NSAutoreleasePool *wp = [[NSAutoreleasePool alloc] init];
            NSString *u = [chaosURIs objectAtIndex:(NSUInteger)(w % 4)];
            [eng openURI:u userAgent:@"LumenChaosTest/1.0" referrer:@"http://127.0.0.1:18923/" isLive:YES autoPlay:YES];
            (void)[eng pollEvents];
            usleep(4000);
            [wp drain];
        }
        [eng stop];
        BOOL warmDrained = [LWStreamEngine waitForPendingTeardownsWithTimeout:10.0];
        EXPECT(warmDrained, "Warm-up chaos teardowns drained cleanly");
        // Allow idle teardown workers (1.0s idle timeout) to exit before taking thread baseline
        NSTimeInterval idleWaitDeadline = [[NSDate date] timeIntervalSince1970] + 2.5;
        while ([LWStreamEngine activeTeardownWorkerCount] > 0 &&
               [[NSDate date] timeIntervalSince1970] < idleWaitDeadline) {
            usleep(50000);
        }
        long baselineThreads = lwCurrentThreadCount();
        long baselineRSSKB = lwCurrentRSSKB();

        const int kTotalSwitches = 220; // >= 200 rapid switches across all 4 endpoints
        double maxOpenMs = 0.0, sumOpenMs = 0.0, openMs[220];
        double maxStopMs = 0.0, sumStopMs = 0.0;
        int stopCount = 0;
        NSUInteger peakPendingTeardowns = 0;

        for (int i = 0; i < kTotalSwitches; i++) {
            NSAutoreleasePool *iterPool = [[NSAutoreleasePool alloc] init];
            // Ensure the final switch (#219) lands on the valid live HLS stream.
            NSString *targetURI = (i == kTotalSwitches - 1)
                ? chaosValidURI
                : [chaosURIs objectAtIndex:(NSUInteger)((i * 3 + 1) % 4)];

            LWTestCallClock tOpen0 = lwTestCallStart();
            [eng openURI:targetURI
               userAgent:@"LumenChaosTest/1.0"
                referrer:@"http://127.0.0.1:18923/guide"
                  isLive:YES
                autoPlay:YES];
            double openDt = lwTestCallMs(tOpen0);
            openMs[i] = openDt;
            sumOpenMs += openDt;
            if (openDt > maxOpenMs) maxOpenMs = openDt;

            NSUInteger pend = [LWStreamEngine pendingTeardownCount];
            if (pend > peakPendingTeardowns) peakPendingTeardowns = pend;

            // Let streaming threads enter network/demux/decode work and pump runloop/events.
            if (i % 5 == 0) {
                usleep(3500);
                (void)[eng pollEvents];
                [[NSRunLoop currentRunLoop] runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.002]];
            }

            // Interleave explicit stop calls every 17 switches (except the final switch).
            if (i < kTotalSwitches - 1 && (i % 17 == 16)) {
                LWTestCallClock tStop0 = lwTestCallStart();
                [eng stop];
                double stopDt = lwTestCallMs(tStop0);
                sumStopMs += stopDt;
                if (stopDt > maxStopMs) maxStopMs = stopDt;
                stopCount++;
            }
            [iterPool drain];
        }

        // Nineteen calls in twenty within a frame and a half, and none waiting on a stream.
        qsort(openMs, kTotalSwitches, sizeof(double), lwTestCompareMs);
        double p95OpenMs = openMs[kTotalSwitches * 95 / 100];
        EXPECT(p95OpenMs <= kMaxMainThreadCallMs && maxOpenMs <= kMaxStallMs,
               "220 rapid chaos openURI: calls stayed non-blocking (mean=%.2f ms, 95th percentile=%.2f ms <= %.1f ms, max=%.2f ms <= %.1f ms)",
               sumOpenMs / (double)kTotalSwitches, p95OpenMs, kMaxMainThreadCallMs, maxOpenMs, kMaxStallMs);
        EXPECT(stopCount > 0 && sumStopMs / (double)stopCount <= kMaxMainThreadCallMs && maxStopMs <= kMaxStallMs,
               "%d interleaved stop calls stayed non-blocking (mean=%.2f ms <= %.1f ms, max=%.2f ms <= %.1f ms)",
               stopCount, sumStopMs / (double)stopCount, kMaxMainThreadCallMs, maxStopMs, kMaxStallMs);
        EXPECT(peakPendingTeardowns <= 16,
               "Pending background teardowns stayed bounded during 220-switch burst (peak=%lu <= 16)",
               (unsigned long)peakPendingTeardowns);

        // Without issuing any additional openURI:, verify the 220th requested channel is the one playing.
        BOOL finalMatches = [[eng currentURI] isEqualToString:chaosValidURI];
        BOOL finalPlayed = pumpEngineUntil(eng, 10.0, predFrames3, NULL);
        EXPECT(finalMatches && finalPlayed && [eng isPlaying],
               "Final (220th) requested channel '%s' is actively playing (%llu frames, %dx%d, state=%d)",
               [[eng currentURI] UTF8String], [eng framesRendered],
               [eng videoWidth], [eng videoHeight], (int)[eng state]);

        LWTestCallClock tFinalStop = lwTestCallStart();
        [eng stop];
        double finalStopMs = lwTestCallMs(tFinalStop);
        EXPECT(finalStopMs <= kMaxStallMs,
               "Final stop after live playback completed in %.2f ms (<= %.1f ms)",
               finalStopMs, kMaxStallMs);

        BOOL allDrained = [LWStreamEngine waitForPendingTeardownsWithTimeout:12.0];
        EXPECT(allDrained && [LWStreamEngine pendingTeardownCount] == 0,
               "All background chaos teardowns drained to 0 (pending=%lu)",
               (unsigned long)[LWStreamEngine pendingTeardownCount]);

        NSTimeInterval workerExitDeadline = [[NSDate date] timeIntervalSince1970] + 2.5;
        while ([LWStreamEngine activeTeardownWorkerCount] > 0 &&
               [[NSDate date] timeIntervalSince1970] < workerExitDeadline) {
            usleep(50000);
        }
        long settledThreads = lwCurrentThreadCount();
        long settledRSSKB = lwCurrentRSSKB();
        double rssDeltaMB = (baselineRSSKB > 0 && settledRSSKB > 0)
            ? ((double)(settledRSSKB - baselineRSSKB) / 1024.0)
            : 0.0;
        EXPECT([LWStreamEngine activeTeardownWorkerCount] == 0 &&
               (baselineThreads < 0 || settledThreads <= baselineThreads + 4),
               "Teardown worker threads settled after burst (workers=%lu, threads=%ld -> %ld)",
               (unsigned long)[LWStreamEngine activeTeardownWorkerCount], baselineThreads, settledThreads);
        EXPECT(rssDeltaMB < 48.0,
               "RSS memory settled after 220 chaos switches (%.1f MB -> %.1f MB, delta=%+.1f MB < 48.0 MB)",
               baselineRSSKB / 1024.0, settledRSSKB / 1024.0, rssDeltaMB);

        // --------------------------------------------------------------------
        // 11. Coalesced LWWatchController Switching (4,000 ch), DVR Recording
        //     While Switching, and Live MCP Bridge
        // --------------------------------------------------------------------
        NSString *ctrlStateDir = [tmpRoot stringByAppendingPathComponent:@"ctrl-state"];
        NSString *ctrlRecDir = [tmpRoot stringByAppendingPathComponent:@"ctrl-rec"];
        [fm createDirectoryAtPath:ctrlStateDir withIntermediateDirectories:YES attributes:nil error:NULL];
        [fm createDirectoryAtPath:ctrlRecDir withIntermediateDirectories:YES attributes:nil error:NULL];

        LWWatchController *ctrl = [[[LWWatchController alloc]
            initWithStateDirectory:ctrlStateDir
               recordingsDirectory:ctrlRecDir] autorelease];
        LWLibrary *clib = [ctrl library];

        for (int s = 0; s < 10; s++) {
            NSString *sid = [NSString stringWithFormat:@"csrc-%d", s];
            [clib addOrUpdateSource:[LWSource sourceWithId:sid
                                                      name:[NSString stringWithFormat:@"Source %d", s]
                                               m3uLocation:@"http://127.0.0.1:18923/channels.m3u"
                                               epgLocation:nil]];
        }
        const int kCtrlChannels = 4000;
        NSMutableDictionary *bySrc = [NSMutableDictionary dictionary];
        for (int i = 0; i < kCtrlChannels; i++) {
            NSString *sid = [NSString stringWithFormat:@"csrc-%d", i % 10];
            NSMutableArray *arr = [bySrc objectForKey:sid];
            if (!arr) {
                arr = [NSMutableArray array];
                [bySrc setObject:arr forKey:sid];
            }
            LWChannel *c = [[[LWChannel alloc] init] autorelease];
            [c setChannelId:[NSString stringWithFormat:@"c4k:%04d", i]];
            [c setSourceId:sid];
            [c setName:[NSString stringWithFormat:@"Watch Channel %04d", i]];
            [c setChannelNumber:[NSString stringWithFormat:@"%d", i + 1]];
            [c setGroupTitle:[NSString stringWithFormat:@"Group %02d", i % 60]];
            // Channel 3960 (reached after 40 rapid Previous steps from index 0) is valid HLS;
            // intermediate channels point to hang/midstall/404 chaos endpoints.
            NSString *u = (i == 3960 || i == 0)
                ? chaosValidURI
                : [chaosURIs objectAtIndex:(NSUInteger)(i % 3)];
            [c setStreamURI:u];
            [arr addObject:c];
        }
        for (int s = 0; s < 10; s++) {
            NSString *sid = [NSString stringWithFormat:@"csrc-%d", s];
            [clib replaceChannels:[bySrc objectForKey:sid] forSourceId:sid];
        }

        NSArray *ordered4k = [ctrl currentFilteredChannels];
        LWChannel *startCh = [ordered4k objectAtIndex:0];
        LWChannel *settledTargetCh = [ordered4k objectAtIndex:([ordered4k count] - 40)];
        [startCh setStreamURI:chaosValidURI];
        [settledTargetCh setStreamURI:chaosValidURI];
        NSString *settledTargetId = [settledTargetCh channelId];

        // Start playing channel 0, then step backward 40 times rapidly (simulating MPRIS Previous burst).
        [ctrl playChannelImmediate:startCh];
        (void)pumpEngineUntil([ctrl engine], 8.0, predFrames3, NULL);

        double maxStepMs = 0.0;
        for (int step = 0; step < 40; step++) {
            LWTestCallClock t0 = lwTestCallStart();
            [ctrl previousChannel:nil];
            double dt = lwTestCallMs(t0);
            if (dt > maxStepMs) maxStepMs = dt;
        }
        // Only the initial channel 0 pipeline should have been torn down — the 39 intermediate
        // dead channels were coalesced without spawning 39 GStreamer pipelines!
        NSUInteger teardownsDuringBurst = [LWStreamEngine pendingTeardownCount];
        EXPECT([[[ctrl selectedChannel] channelId] isEqualToString:settledTargetId] &&
               [[[ctrl playingChannel] channelId] isEqualToString:settledTargetId] &&
               maxStepMs <= 15.0 && teardownsDuringBurst <= 1,
               "40 rapid Previous switches across 4,000 channels updated selection immediately to %s and coalesced pipelines (max=%.2f ms, teardowns=%lu)",
               [settledTargetId UTF8String], maxStepMs, (unsigned long)teardownsDuringBurst);

        // Let the 100 ms coalesce settle timer fire and verify settledTargetCh connects & renders frames.
        NSTimeInterval coalesceDeadline = [[NSDate date] timeIntervalSince1970] + 0.45;
        while ([[[ctrl engine] currentURI] length] == 0 &&
               [[NSDate date] timeIntervalSince1970] < coalesceDeadline) {
            [[NSRunLoop currentRunLoop] runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.02]];
            usleep(15000);
        }
        BOOL coalescedPlayed = pumpEngineUntil([ctrl engine], 8.0, predFrames3, NULL);
        EXPECT(coalescedPlayed && [[[ctrl engine] currentURI] isEqualToString:chaosValidURI],
               "Coalesced rapid switch opened only settled channel %s and rendered %llu frames",
               [settledTargetId UTF8String], [[ctrl engine] framesRendered]);

        // Verify initial 4,000-channel cache write + subsequent switch checkpoint flush stay fast.
        [ctrl flushCheckpointSilently]; // writes channels-cache.json once
        LWTestCallClock tFlush0 = lwTestCallStart();
        [ctrl flushCheckpointSilently]; // subsequent switch/close flush writes only metadata watch.plist
        double switchFlushMs = lwTestCallMs(tFlush0);
        EXPECT(switchFlushMs <= 25.0,
               "4,000-channel switch/close flushCheckpointSilently took %.2f ms (<= 25.0 ms)",
               switchFlushMs);

        // DVR Recording while switching rapidly across dead/stalled/404/valid channels
        [ctrl startRecordingChannel:startCh programTitle:@"Record While Switching Test"];
        EXPECT([[ctrl recorder] isRecording], "Started DVR recording on channel c4k:0000 before rapid switching");
        for (int sw = 0; sw < 20; sw++) {
            LWChannel *nextCh = [clib channelForId:[NSString stringWithFormat:@"c4k:%04d", (sw == 19) ? 3960 : (sw + 1)]];
            [ctrl playChannelImmediate:nextCh];
            [[ctrl recorder] poll];
            (void)[[ctrl engine] pollEvents];
            usleep(45000);
        }
        NSTimeInterval dvrWait = [[NSDate date] timeIntervalSince1970] + 6.0;
        while ([[ctrl recorder] isRecording] &&
               [[[ctrl recorder] activeRecording] byteSize] < 4096 &&
               [[NSDate date] timeIntervalSince1970] < dvrWait) {
            [[ctrl recorder] poll];
            usleep(40000);
        }
        BOOL stillRecordingAfterSwitches = [[ctrl recorder] isRecording];
        unsigned long long dvrBytes = [[[ctrl recorder] activeRecording] byteSize];
        [ctrl stopActiveRecording:nil];
        EXPECT(stillRecordingAfterSwitches && dvrBytes >= 4096 && ![[ctrl recorder] isRecording],
               "DVR recording continued uninterrupted across 20 live channel switches (%llu bytes captured)",
               dvrBytes);

        // Exercise live MCP bridge methods on LWWatchController
        NSDictionary *mcpSearch = [ctrl lumenMCPPerform:@"search_channels"
                                              arguments:[NSDictionary dictionaryWithObjectsAndKeys:
                                                  @"3960", @"query", nil]];
        NSDictionary *mcpPlay = [ctrl lumenMCPPerform:@"play_channel"
                                            arguments:[NSDictionary dictionaryWithObjectsAndKeys:
                                                @"c4k:0000", @"channel_id", nil]];
        NSDictionary *mcpCtx = [ctrl lumenMCPContext];
        EXPECT([[mcpSearch objectForKey:@"total_matches"] unsignedIntegerValue] >= 1 &&
               [[mcpPlay objectForKey:@"ok"] boolValue] &&
               [[mcpCtx objectForKey:@"channel_count"] unsignedIntegerValue] == (NSUInteger)kCtrlChannels,
               "LWWatchController org.lumenstep.MCP search_channels, play_channel, and GetContext succeeded at 4,000 channels");

        // Casting hands the command to a worker, so a TV that takes a second to answer holds nothing up.
        {
            char castDir[] = "/tmp/lumen-tv-cast-XXXXXX";
            struct sockaddr_un addr;
            memset(&addr, 0, sizeof addr);
            addr.sun_family = AF_UNIX;
            snprintf(addr.sun_path, sizeof addr.sun_path, "%s/control.sock", mkdtemp(castDir));
            gSlowCastActions = [[NSMutableArray alloc] init];
            gSlowCastListener = socket(AF_UNIX, SOCK_STREAM, 0);
            pthread_t server;
            BOOL serving = bind(gSlowCastListener, (struct sockaddr *)&addr, sizeof addr) == 0 &&
                listen(gSlowCastListener, 8) == 0 && pthread_create(&server, NULL, lwServeSlowCast, NULL) == 0;
            setenv("LUMEN_CAST_SOCKET", addr.sun_path, 1);
            NSMenuItem *den = [[[NSMenuItem alloc] initWithTitle:@"Den TV" action:NULL keyEquivalent:@""] autorelease];
            [den setRepresentedObject:[NSDictionary dictionaryWithObjectsAndKeys:@"tv-1", @"id", @"Den TV", @"name", nil]];
            LWTestCallClock tCast = lwTestCallStart();
            [ctrl castToDeviceItem:den];
            double castMs = lwTestCallMs(tCast);
            BOOL waitedFirst = ![ctrl isCastingActive];
            for (int i = 0; i < 200 && ![ctrl isCastingActive]; i++)
                [[NSRunLoop currentRunLoop] runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.02]];
            EXPECT(serving && castMs < 100.0 && waitedFirst && [ctrl isCastingActive] &&
                   [[ctrl castTargetName] isEqual:@"Den TV"],
                   "Casting to a TV that answers in a second returned in %.2f ms and cast once it answered", castMs);
            // A cast still on its way when Stop is chosen is not taken up when it answers.
            [ctrl stopCasting:nil];
            [ctrl castToDeviceItem:den];
            [ctrl stopCasting:nil];
            for (int i = 0; i < 200; i++) {
                @synchronized (gSlowCastActions) { if ([gSlowCastActions count] >= 4) break; }
                [[NSRunLoop currentRunLoop] runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.02]];
            }
            [[NSRunLoop currentRunLoop] runUntilDate:[NSDate dateWithTimeIntervalSinceNow:1.2]];
            NSString *order = nil;
            @synchronized (gSlowCastActions) { order = [gSlowCastActions componentsJoinedByString:@" "]; }
            EXPECT(![ctrl isCastingActive] && [order isEqual:@"cast_media stop cast_media stop"],
                   "Stop during a cast on its way left nothing casting (sent in order: %s)", [order UTF8String]);
            unsetenv("LUMEN_CAST_SOCKET");
            shutdown(gSlowCastListener, SHUT_RDWR);
            close(gSlowCastListener);
            if (serving) pthread_join(server, NULL);
            unlink(addr.sun_path);
            rmdir(castDir);
        }

        [ctrl stopPlayback:nil];
        [LWStreamEngine waitForPendingTeardownsWithTimeout:8.0];

        // --------------------------------------------------------------------
        // 12. Stuck Teardown Resilience: URL Redaction, Continued Playback,
        //     PiP, Window Close, and Clean SIGTERM Quit
        // --------------------------------------------------------------------
        setenv("LUMEN_TV_TEARDOWN_STALL_SEC", "0.20", 1);
        [LWStreamEngine clearLastStalledTeardownWarning];

        NSString *secretURI = nil;
        if ([httpBase hasPrefix:@"http://"]) {
            secretURI = [NSString stringWithFormat:@"http://alice:supersecretpw@%@/chaos/valid/index.m3u8?token=topsecrettok77",
                [httpBase substringFromIndex:7]];
        } else {
            secretURI = [chaosValidURI stringByAppendingString:@"?token=topsecrettok77"];
        }
        EXPECT([eng openURI:secretURI userAgent:nil referrer:nil isLive:YES autoPlay:YES] &&
               pumpEngineUntil(eng, 8.0, predFrames3, NULL),
               "Opened credentialed local HLS stream before wedging pad stream lock");
        EXPECT([eng simulateWedgedPipelineTeardownForTesting],
               "Wedged videoscale sink pad GST_PAD_STREAM_LOCK to simulate deadlocked streaming thread");

        LWTestCallClock tStuckSwitch = lwTestCallStart();
        BOOL openedDuringStuck = [eng openURI:chaosValidURI userAgent:nil referrer:nil isLive:YES autoPlay:YES];
        double stuckSwitchMs = lwTestCallMs(tStuckSwitch);
        EXPECT(openedDuringStuck && stuckSwitchMs <= kMaxStallMs,
               "Switching away from wedged pipeline did not block main thread (%.2f ms <= %.1f ms)",
               stuckSwitchMs, kMaxStallMs);

        BOOL playedWhileStuck = pumpEngineUntil(eng, 8.0, predFrames3, NULL);
        // Wait briefly past the 0.20s stall threshold so the teardown monitor logs & classifies it
        NSTimeInterval stallWait = [[NSDate date] timeIntervalSince1970] + 1.2;
        while ([LWStreamEngine stuckTeardownCount] == 0 &&
               [[NSDate date] timeIntervalSince1970] < stallWait) {
            usleep(40000);
        }
        NSString *stallWarn = [LWStreamEngine lastStalledTeardownWarning] ?: @"";
        EXPECT([LWStreamEngine stuckTeardownCount] == 1 && playedWhileStuck,
               "New stream rendered %llu frames while 1 background teardown remained stuck",
               [eng framesRendered]);
        EXPECT([stallWarn length] > 0 &&
               [stallWarn rangeOfString:@"[redacted]"].location != NSNotFound &&
               [stallWarn rangeOfString:@"supersecretpw"].location == NSNotFound &&
               [stallWarn rangeOfString:@"topsecrettok77"].location == NSNotFound,
               "Stalled teardown warning logged with credentials & query token redacted ('%s')",
               [stallWarn UTF8String]);

        // Exercise PiP and windowShouldClose: while the stuck teardown is still wedged
        LWPipSession *stuckPip = [[[LWPipSession alloc] init] autorelease];
        [stuckPip enterPip];
        unsigned long long fBefore = [eng framesRendered];
        usleep(180000);
        [eng poll];
        BOOL pipOkWhileStuck = [stuckPip isActive] && [eng isPlaying] && ([eng framesRendered] >= fBefore);
        [stuckPip returnToFullWindow];

        LWTestCallClock tClose0 = lwTestCallStart();
        BOOL shouldCloseOk = [ctrl windowShouldClose:[ctrl mainWindow]];
        double closeMs = lwTestCallMs(tClose0);
        EXPECT(pipOkWhileStuck && shouldCloseOk && closeMs <= kMaxStallMs,
               "PiP playback and windowShouldClose: succeeded without blocking during stuck teardown (close=%.2f ms)",
               closeMs);

        [eng stop];

        // Spawn child process with its own wedged GST_PAD_STREAM_LOCK teardown,
        // send SIGTERM, and verify clean exit code 0 in < 1.5s (no SIGKILL needed).
        int readyPipe[2] = { -1, -1 };
        if (pipe(readyPipe) == 0) {
            pid_t child = fork();
            if (child == 0) {
                close(readyPipe[0]);
                dup2(readyPipe[1], STDOUT_FILENO);
                close(readyPipe[1]);
                execl(argv[0], argv[0], "--quit-under-wedged-teardown", [httpBase UTF8String], (char *)NULL);
                _exit(127);
            }
            close(readyPipe[1]);
            char rbuf[64];
            memset(rbuf, 0, sizeof(rbuf));
            ssize_t rn = read(readyPipe[0], rbuf, sizeof(rbuf) - 1);
            close(readyPipe[0]);

            BOOL childReady = (rn > 0 && strstr(rbuf, "READY") != NULL);
            double tKill0 = lwTestMonotonicMs();
            if (child > 0) {
                kill(child, SIGTERM);
            }
            int wstatus = 0;
            pid_t reaped = 0;
            while (child > 0 && (lwTestMonotonicMs() - tKill0) < 2000.0) {
                reaped = waitpid(child, &wstatus, WNOHANG);
                if (reaped == child) break;
                usleep(15000);
            }
            double termElapsedMs = lwTestMonotonicMs() - tKill0;
            if (child > 0 && reaped != child) {
                kill(child, SIGKILL);
                waitpid(child, &wstatus, 0);
            }
            EXPECT(childReady && reaped == child && WIFEXITED(wstatus) && WEXITSTATUS(wstatus) == 0 && termElapsedMs < 1500.0,
                   "Child process with wedged pipeline teardown exited cleanly on SIGTERM in %.1f ms (< 1500 ms, status=%d)",
                   termElapsedMs, WIFEXITED(wstatus) ? WEXITSTATUS(wstatus) : -1);
        }

        // Release parent's simulated wedged pad lock and confirm worker drains cleanly.
        [LWStreamEngine releaseSimulatedWedgedTeardownsForTesting];
        BOOL recoveredDrain = [LWStreamEngine waitForPendingTeardownsWithTimeout:5.0];
        EXPECT(recoveredDrain && [LWStreamEngine stuckTeardownCount] == 0 && [LWStreamEngine pendingTeardownCount] == 0,
               "Releasing wedged stream lock drained stuck worker cleanly back to 0");
        unsetenv("LUMEN_TV_TEARDOWN_STALL_SEC");

        [chaosPool drain];
    }

    [pool drain];

    if (gFailures > 0) {
        fprintf(stderr, "LumenWatch tests failed (%d failures)\n", gFailures);
        return 1;
    }
    printf("ALL LUMEN WATCH TESTS PASSED\n");
    return 0;
}
