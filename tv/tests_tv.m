// SPDX-License-Identifier: GPL-2.0-or-later
// Automated unit & real GStreamer/DVR engine tests for Lumen Watch.
#import <AppKit/AppKit.h>
#import "LWModels.h"
#import "LWEngine.h"
#include <math.h>
#include <stdio.h>
#include <stdlib.h>
#include <time.h>
#include <unistd.h>

static double lwTestMonotonicMs(void) {
    struct timespec ts;
    clock_gettime(CLOCK_MONOTONIC, &ts);
    return (double)ts.tv_sec * 1000.0 + (double)ts.tv_nsec / 1000000.0;
}

static int gFailures = 0;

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
    NSData *m3uData;
    NSData *epgData;
    NSString *resolvedM3U;
    NSString *resolvedEPG;
    NSString *errorMessage;
}
- (void)reset;
@end

@implementation LWTestFetcherDelegate
- (void)dealloc {
    [sourceId release];
    [m3uData release];
    [epgData release];
    [resolvedM3U release];
    [resolvedEPG release];
    [errorMessage release];
    [super dealloc];
}
- (void)reset {
    done = NO;
    [sourceId release]; sourceId = nil;
    [m3uData release]; m3uData = nil;
    [epgData release]; epgData = nil;
    [resolvedM3U release]; resolvedM3U = nil;
    [resolvedEPG release]; resolvedEPG = nil;
    [errorMessage release]; errorMessage = nil;
}
- (void)sourceFetcher:(LWSourceFetcher *)fetcher
     didFinishSourceId:(NSString *)sid
               m3uData:(NSData *)m3u
               epgData:(NSData *)epg
          resolvedM3U:(NSString *)resM3U
          resolvedEPG:(NSString *)resEPG
                 error:(NSString *)errMsg {
    (void)fetcher;
    [sourceId release]; sourceId = [sid copy];
    [m3uData release]; m3uData = [m3u retain];
    [epgData release]; epgData = [epg retain];
    [resolvedM3U release]; resolvedM3U = [resM3U copy];
    [resolvedEPG release]; resolvedEPG = [resEPG copy];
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

int main(int argc, const char *argv[]) {
    NSAutoreleasePool *pool = [[NSAutoreleasePool alloc] init];
    if (argc < 2) {
        fprintf(stderr, "Usage: lumen-tv-tests <fixture-dir> [http-base-url]\n");
        return 2;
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
        EXPECT(fdel->done && fdel->errorMessage != nil && fdel->m3uData == nil,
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
        EXPECT(fdel->done && fdel->errorMessage == nil && fdel->m3uData != nil && fdel->epgData != nil,
               "Async LWSourceFetcher loaded M3U (%lu B) and .xml.gz EPG (%lu B) over loopback HTTP",
               (unsigned long)[fdel->m3uData length], (unsigned long)[fdel->epgData length]);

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
               && fdel->m3uData != nil && [fdel->m3uData length] > 0
               && fdel->epgData != nil && [fdel->epgData length] > 0,
               "Fetched catalog-freetv-us M3U (%lu B) and EPG (%lu B) over loopback HTTP",
               (unsigned long)[fdel->m3uData length], (unsigned long)[fdel->epgData length]);
        unsetenv("LUMEN_TV_CATALOG_BASE_URL");
    }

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
    for (int i = 0; i < 10; i++) { [eng poll]; usleep(20000); }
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
        double t0 = lwTestMonotonicMs();
        NSUInteger lastMatches = 0;
        for (NSString *q in queries) {
            NSArray *m = [scaleLib channelsMatchingScope:@"all" query:q];
            lastMatches = [m count];
        }
        double meanFilterMs = (lwTestMonotonicMs() - t0) / (double)[queries count];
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
        double pollT0 = lwTestMonotonicMs();
        for (int iter = 0; iter < 300; iter++) {
            NSAutoreleasePool *tickPool = [[NSAutoreleasePool alloc] init];
            LWEnginePollFlags flags = [eng pollEvents];
            if (flags & LWEnginePollFrame) frameFlagsSeen++;
            if (flags & LWEnginePollState) {
                unexpectedStateFlags++;
                (void)[scaleLib channelsMatchingScope:@"all" query:@"cn"];
            }
            [tickPool drain];
            if (iter < 15) usleep(8000);
        }
        double meanPollMs = (lwTestMonotonicMs() - pollT0) / 300.0;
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

    [pool drain];

    if (gFailures > 0) {
        fprintf(stderr, "LumenWatch tests failed (%d failures)\n", gFailures);
        return 1;
    }
    printf("ALL LUMEN WATCH TESTS PASSED\n");
    return 0;
}
