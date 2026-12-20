// SPDX-License-Identifier: GPL-2.0-or-later
// Automated unit & real GStreamer/DVR engine tests for Lumen Watch.
#import <AppKit/AppKit.h>
#import "LWModels.h"
#import "LWEngine.h"
#include <math.h>
#include <stdio.h>
#include <stdlib.h>
#include <unistd.h>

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

    [pool drain];

    if (gFailures > 0) {
        fprintf(stderr, "LumenWatch tests failed (%d failures)\n", gFailures);
        return 1;
    }
    printf("ALL LUMEN WATCH TESTS PASSED\n");
    return 0;
}
