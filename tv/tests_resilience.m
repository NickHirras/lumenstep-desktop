// SPDX-License-Identifier: GPL-2.0-or-later
// What Watch does when a channel drops, freezes, vanishes or sends rubbish, and when a recording ends early.
// Usage: lumen-tv-resilience-tests <fixture-dir> <http-base-url>
#import <AppKit/AppKit.h>
#import "LWEngine.h"
#import "LWModels.h"
#include <signal.h>
#include <sys/wait.h>
#include <time.h>
#include <unistd.h>

static int gFailures = 0;
static NSString *gBase = nil;

static NSString *at(NSString *path) { return [gBase stringByAppendingString:path]; }

#define EXPECT(cond, fmt, ...) do { \
    BOOL ok_ = (cond) ? YES : NO; \
    printf("%s: " fmt "\n", ok_ ? "PASS" : "FAIL", ##__VA_ARGS__); \
    if (!ok_) gFailures++; \
    fflush(stdout); \
} while (0)

static double now(void)
{
    struct timespec ts;
    clock_gettime(CLOCK_MONOTONIC, &ts);
    return (double)ts.tv_sec + (double)ts.tv_nsec / 1e9;
}

typedef struct {
    BOOL reconnected, waited, frameKept, playedAgain, failed;
    unsigned long long frames;
} Seen;

// Watches the player until it fails, or has come back after a drop, or time is up.
static Seen watch(LWStreamEngine *eng, double seconds)
{
    Seen seen = { NO, NO, NO, NO, NO, 0 };
    double until = now() + seconds;
    while (now() < until && !seen.failed && !seen.playedAgain) {
        NSAutoreleasePool *pool = [[NSAutoreleasePool alloc] init];
        unsigned long long before = [eng framesRendered];
        [eng pollEvents];
        if ([eng framesRendered] > before) seen.frames++;
        if ([eng isWaiting]) seen.waited = YES;
        if ([eng isReconnecting]) {
            seen.reconnected = YES;
            if ([eng currentFrame]) seen.frameKept = YES;
        } else if (seen.reconnected && [eng isPlaying] && [eng framesRendered] > before) {
            seen.playedAgain = YES;
        }
        seen.failed = [eng state] == LWPlayerError;
        [pool drain];
        usleep(15000);
    }
    return seen;
}

static BOOL plain(NSString *said)
{
    if (![said length]) return NO;
    for (NSString *word in [NSArray arrayWithObjects:@"gst", @"stream", @"codec", @"uri", @"http", @"pipeline",
                                                     @"ffmpeg", @"error", @"/", nil]) {
        if ([[said lowercaseString] rangeOfString:word].location != NSNotFound) return NO;
    }
    return YES;
}

static void expectProblem(LWStreamEngine *eng, NSString *uri, LWProblem wanted, const char *what)
{
    [eng openURI:uri userAgent:nil referrer:nil isLive:YES autoPlay:YES];
    Seen seen = watch(eng, 12.0);
    EXPECT(seen.failed && !seen.reconnected && [eng problem] == wanted && plain([eng errorMessage]),
           "%s: problem %d, “%s”", what, (int)[eng problem], [[eng errorMessage] UTF8String]);
}

static LWChannel *channelNamed(NSString *name)
{
    LWChannel *ch = [[[LWChannel alloc] init] autorelease];
    [ch setChannelId:name];
    [ch setName:name];
    return ch;
}

static LWRecording *record(LWStreamRecorder *rec, NSString *uri, NSString *dir, NSString **why)
{
    return [rec startRecordingChannel:channelNamed(@"Test") programTitle:nil streamURI:uri
                            userAgent:nil referrer:nil outputDirectory:dir error:why];
}

static void pollUntil(LWStreamRecorder *rec, double seconds, unsigned long long bytes)
{
    double until = now() + seconds;
    while (now() < until && [rec isRecording] && [[rec activeRecording] byteSize] < bytes) {
        [rec poll];
        usleep(20000);
    }
}

// Running programs that have this text in their command line.
static int programsWith(NSString *text)
{
    int count = 0;
    for (NSString *pid in [[NSFileManager defaultManager] directoryContentsAtPath:@"/proc"]) {
        if ([pid intValue] <= 0 || [pid intValue] == getpid()) continue;
        FILE *f = fopen([[NSString stringWithFormat:@"/proc/%@/cmdline", pid] fileSystemRepresentation], "r");
        if (!f) continue;
        char buf[4096];
        size_t got = fread(buf, 1, sizeof(buf) - 1, f);
        fclose(f);
        buf[got] = 0;
        for (size_t i = 0; i < got; i++) if (!buf[i]) buf[i] = ' ';
        if (strstr(buf, [text UTF8String]) && strstr(buf, "ffmpeg")) count++;
    }
    return count;
}

@interface FetchResult : NSObject <LWSourceFetcherDelegate> {
@public
    BOOL done;
    LWM3UParseResult *playlist;
    LWXMLTVParseResult *guide;
    NSString *said;
}
@end
@implementation FetchResult
- (void)dealloc
{
    [playlist release];
    [guide release];
    [said release];
    [super dealloc];
}
- (void)sourceFetcher:(LWSourceFetcher *)f didFinishSourceId:(NSString *)sid playlist:(LWM3UParseResult *)list
                guide:(LWXMLTVParseResult *)programs error:(NSString *)message
{
    (void)f; (void)sid;
    playlist = [list retain];
    guide = [programs retain];
    said = [message copy];
    done = YES;
}
@end

static FetchResult *fetch(NSString *link, NSString *guideLink, double seconds)
{
    FetchResult *result = [[[FetchResult alloc] init] autorelease];
    LWSourceFetcher *fetcher = [[LWSourceFetcher alloc] initWithDelegate:result];
    [fetcher setOfflineOnly:NO];
    [fetcher fetchSource:[LWSource sourceWithId:@"s" name:@"Test" m3uLocation:link epgLocation:guideLink]];
    double until = now() + seconds;
    while (!result->done && now() < until) {
        [[NSRunLoop currentRunLoop] runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.02]];
        usleep(5000);
    }
    [fetcher setDelegate:nil];
    [fetcher release];
    return result;
}

static void expectNoChannels(NSString *link, NSString *word, const char *what)
{
    double start = now();
    FetchResult *r = fetch(link, nil, 20.0);
    EXPECT(r->done && !r->playlist && [r->said rangeOfString:word].location != NSNotFound,
           "%s: “%s” (%.1f s)", what, [r->said UTF8String], now() - start);
}

static void testLists(NSString *fixtures)
{
    expectNoChannels(at(@"/chaos/list/empty.m3u"), @"no channels", "A list with nothing in it");
    expectNoChannels(at(@"/chaos/page/tv"), @"web page", "A link to a web page");
    expectNoChannels(at(@"/guide.xml"), @"TV guide", "A link to a guide");
    expectNoChannels(at(@"/chaos/notfound/tv.m3u"), @"nothing at this link", "A list that is gone");
    expectNoChannels(at(@"/chaos/forbidden/tv.m3u"), @"doesn’t accept", "A link that expired");
    expectNoChannels(at(@"/chaos/list/redirect.m3u"), @"answering", "A redirect to a file on this computer");
    expectNoChannels(at(@"/chaos/list/endless.m3u"), @"too much", "A list without an end");
    expectNoChannels(@"/dev/zero", @"isn’t a list", "A device");
    expectNoChannels(@"/nowhere/tv.m3u", @"can’t be found", "A file that is gone");

    FetchResult *r = fetch(at(@"/chaos/freeze/live.ts"), nil, 10.0);
    EXPECT([[r->playlist channels] count] == 1 &&
           [[[[r->playlist channels] objectAtIndex:0] streamURI] isEqualToString:at(@"/chaos/freeze/live.ts")],
           "A link straight to a channel adds that channel");

    r = fetch(at(@"/chaos/list/hostile.m3u"), nil, 10.0);
    LWChannel *only = [[r->playlist channels] count] == 1 ? [[r->playlist channels] objectAtIndex:0] : nil;
    EXPECT([[only name] isEqualToString:@"Real"] && ![[only logoLocation] length] && !r->guide &&
           ![[r->playlist embeddedEPGURL] length] && [[only userAgent] isEqualToString:@"SetTop-Box: 1"],
           "A list from a website cannot name files, shares or extra headers (%lu channels, “%s”)",
           (unsigned long)[[r->playlist channels] count], [[only userAgent] UTF8String]);

    r = fetch(at(@"/chaos/list/ranges.m3u"), nil, 10.0);
    NSString *asked = [NSString stringWithContentsOfURL:[NSURL URLWithString:at(@"/chaos/counted")]];
    EXPECT([[r->playlist channels] count] == 1 && [r->said length] && [asked intValue] <= 2,
           "A guide address with a range in it is one address (asked %d times): “%s”", [asked intValue], [r->said UTF8String]);

    NSString *local = [fixtures stringByAppendingPathComponent:@"channels.m3u"];
    r = fetch(local, [fixtures stringByAppendingPathComponent:@"guide.xml"], 10.0);
    EXPECT([[r->playlist channels] count] > 1 && [r->guide totalPrograms] > 0 && !r->said, "A list on this computer still works");
}

int main(int argc, const char *argv[])
{
    NSAutoreleasePool *pool = [[NSAutoreleasePool alloc] init];
    if (argc < 3) {
        fprintf(stderr, "Usage: lumen-tv-resilience-tests <fixture-dir> <http-base-url>\n");
        return 2;
    }
    gBase = [NSString stringWithUTF8String:argv[2]];

    if (argc > 3) { // The recording half of the test below: record until killed.
        LWStreamRecorder *rec = [[LWStreamRecorder alloc] init];
        record(rec, at(@"/chaos/valid/index.m3u8"), [NSString stringWithUTF8String:argv[3]], NULL);
        pollUntil(rec, 60.0, ~0ULL);
        return 0;
    }

    NSString *dir = [NSTemporaryDirectory() stringByAppendingPathComponent:
        [NSString stringWithFormat:@"lumen-tv-resilience-%d", (int)getpid()]];
    LWStreamEngine *eng = [[LWStreamEngine alloc] init];

    testLists([NSString stringWithUTF8String:argv[1]]);

    // ---- Channels that never start ----
    [LWStreamEngine setStallSeconds:1.5 connectSeconds:2.0 retrySeconds:0.1];
    expectProblem(eng, at(@"/chaos/notfound/live.ts"), LWProblemNotThere, "A channel that is gone");
    expectProblem(eng, at(@"/chaos/forbidden/live.ts"), LWProblemNotAllowed, "A channel for subscribers");
    expectProblem(eng, at(@"/chaos/page/live.ts"), LWProblemNotThere, "A web page where the channel was");
    expectProblem(eng, at(@"/chaos/hang/live.ts"), LWProblemSlow, "A channel that never answers");
    expectProblem(eng, @"http://127.0.0.1:9/live.ts", LWProblemNotThere, "A computer that refuses");
    expectProblem(eng, @"dvb://BBC", LWProblemFormat, "An address of another kind");
    expectProblem(eng, @"/nowhere/film.mp4", LWProblemMissingFile, "A file that is gone");

    // ---- Channels that were playing ----
    [eng openURI:at(@"/chaos/drop/live.ts") userAgent:nil referrer:nil isLive:YES autoPlay:YES];
    Seen seen = watch(eng, 20.0);
    EXPECT(seen.reconnected && seen.playedAgain && !seen.failed && seen.frameKept,
           "A channel that hangs up is opened again, with its last picture still there");

    [eng openURI:at(@"/chaos/once/gone.ts") userAgent:nil referrer:nil isLive:YES autoPlay:YES];
    seen = watch(eng, 20.0);
    EXPECT(seen.reconnected && seen.failed && [eng problem] == LWProblemNotThere && plain([eng errorMessage]),
           "A channel that does not come back says so after a few attempts: “%s”", [[eng errorMessage] UTF8String]);

    [eng openURI:at(@"/chaos/freeze/live.ts") userAgent:nil referrer:nil isLive:YES autoPlay:YES];
    seen = watch(eng, 20.0);
    EXPECT(seen.waited && seen.reconnected && !seen.failed,
           "A channel that freezes says it is waiting, then is opened again");

    // Paused during the wait for the next attempt: nothing opens until Play.
    [eng openURI:at(@"/chaos/drop/live.ts") userAgent:nil referrer:nil isLive:YES autoPlay:YES];
    double until = now() + 20.0;
    while (now() < until && ![eng isReconnecting]) { [eng pollEvents]; usleep(15000); }
    [eng pause];
    for (int i = 0; i < 40; i++) { [eng pollEvents]; usleep(15000); }
    BOOL stayed = [eng isPaused];
    [eng play];
    EXPECT(stayed && [eng isConnecting] && !watch(eng, 5.0).failed, "Pausing a dropped channel stays paused, and Play opens it again");

    // ---- A picture nobody sees ----
    [LWStreamEngine setStallSeconds:12.0 connectSeconds:25.0 retrySeconds:1.0];
    NSString *film = [[NSString stringWithUTF8String:argv[1]] stringByAppendingPathComponent:@"streams/science.mkv"];
    [eng openURI:film userAgent:nil referrer:nil isLive:NO autoPlay:YES];
    until = now() + 10.0;
    while (now() < until && [eng framesRendered] < 10) { [eng pollEvents]; usleep(10000); }
    unsigned long long shown = [eng framesRendered];
    until = now() + 2.0;
    while (now() < until) { [eng pollEvents]; usleep(10000); }
    unsigned long long visible = [eng framesRendered] - shown;
    [eng setVideoHidden:YES];
    for (int i = 0; i < 20; i++) { [eng pollEvents]; usleep(10000); }
    shown = [eng framesRendered];
    until = now() + 2.0;
    while (now() < until) { [eng pollEvents]; usleep(10000); }
    unsigned long long hidden = [eng framesRendered] - shown;
    double at4 = [eng positionSeconds];
    [eng setVideoHidden:NO];
    shown = [eng framesRendered];
    until = now() + 2.0;
    while (now() < until) { [eng pollEvents]; usleep(10000); }
    EXPECT(visible > 20 && hidden >= 1 && hidden <= 3 && at4 > 3.0 && at4 < 7.0 && [eng framesRendered] - shown > 8,
           "A hidden picture costs a frame a second and keeps time (2 s each: %llu frames shown, %llu hidden, %llu shown again; at %.1f s)",
           visible, hidden, [eng framesRendered] - shown, at4);
    [eng stop];

    // ---- Recordings ----
    NSString *why = nil;
    LWStreamRecorder *rec = [[LWStreamRecorder alloc] init];
    EXPECT(!record(rec, @"concat:/etc/passwd", dir, &why) && plain(why), "A channel cannot name anything but a stream: “%s”", [why UTF8String]);

    EXPECT(record(rec, at(@"/chaos/gaps/index.m3u8"), dir, &why) != nil, "Recording a channel with thousands of gaps started");
    pollUntil(rec, 25.0, ~0ULL);
    LWRecording *r = [rec activeRecording];
    EXPECT([r status] == LWRecordingCompleted && [r byteSize] > 0, "It ended by itself and kept %llu bytes", [r byteSize]);
    [rec stopRecordingCanceled:NO];

    [rec setMinimumFreeBytes:~0ULL];
    EXPECT(!record(rec, at(@"/chaos/valid/index.m3u8"), dir, &why) && plain(why), "No recording starts on a full disk: “%s”", [why UTF8String]);
    [rec setMinimumFreeBytes:0];
    record(rec, at(@"/chaos/valid/index.m3u8"), dir, &why);
    pollUntil(rec, 15.0, 4096);
    [rec setMinimumFreeBytes:~0ULL];
    pollUntil(rec, 6.0, ~0ULL);
    r = [rec activeRecording];
    EXPECT(![rec isRecording] && [r status] == LWRecordingCompleted && [r byteSize] > 0 && plain([r errorMessage]),
           "A recording stops before the disk is full and is kept: “%s”", [[r errorMessage] UTF8String]);
    [eng openURI:[r filePath] userAgent:nil referrer:nil isLive:NO autoPlay:YES];
    until = now() + 8.0;
    while (now() < until && [eng framesRendered] < 3) { [eng pollEvents]; usleep(10000); }
    EXPECT([eng framesRendered] >= 3, "What was kept plays");
    [eng stop];
    [rec stopRecordingCanceled:NO];

    NSString *killedDir = [dir stringByAppendingPathComponent:@"killed"];
    pid_t child = fork();
    if (child == 0) {
        execl(argv[0], argv[0], argv[1], argv[2], [killedDir fileSystemRepresentation], (char *)NULL);
        _exit(127);
    }
    until = now() + 10.0;
    while (now() < until && !programsWith([killedDir stringByAppendingString:@"/Test"])) usleep(50000);
    int during = programsWith([killedDir stringByAppendingString:@"/Test"]);
    usleep(500000);
    kill(child, SIGKILL);
    waitpid(child, NULL, 0);
    until = now() + 6.0;
    while (now() < until && programsWith([killedDir stringByAppendingString:@"/Test"])) usleep(50000);
    EXPECT(during > 0 && programsWith([killedDir stringByAppendingString:@"/Test"]) == 0,
           "A recording ends with Watch when Watch is killed");

    [rec release];
    [eng release];
    [LWStreamEngine waitForPendingTeardownsWithTimeout:8.0];
    [[NSFileManager defaultManager] removeFileAtPath:dir handler:nil];
    [pool drain];
    if (gFailures) {
        fprintf(stderr, "Watch resilience tests failed (%d failures)\n", gFailures);
        return 1;
    }
    printf("ALL WATCH RESILIENCE TESTS PASSED\n");
    return 0;
}
