// SPDX-License-Identifier: GPL-2.0-or-later
// Automated unit & real-audio engine tests for Lumen Music.
#import <Foundation/Foundation.h>
#import "LMModels.h"
#import "LMAudioEngine.h"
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

int main(int argc, const char *argv[]) {
    NSAutoreleasePool *pool = [[NSAutoreleasePool alloc] init];
    if (argc < 2) {
        fprintf(stderr, "Usage: lumen-music-tests <fixture-library-dir>\n");
        return 2;
    }

    NSString *libDir = [NSString stringWithUTF8String:argv[1]];
    NSString *dataDir = @"/tmp/lumen-music-test-data";
    [[NSFileManager defaultManager] removeItemAtPath:dataDir error:NULL];

    // 1. Library scan + TagLib/libsndfile metadata
    LMLibraryStore *store = [[[LMLibraryStore alloc] initWithDataDirectory:dataDir] autorelease];
    NSUInteger added = [store scanDirectory:libDir];
    EXPECT(added == 9, "Scanned 9 multi-format tracks (got %lu)", (unsigned long)added);
    EXPECT([[store playlists] count] == 2, "Loaded 2 M3U/PLS playlists (got %lu)",
           (unsigned long)[[store playlists] count]);

    BOOL sawFlac = NO, sawOgg = NO, sawWav = NO;
    LMTrack *harbor = nil;
    for (LMTrack *t in [store allTracks]) {
        if ([[t format] isEqualToString:@"FLAC"]) sawFlac = YES;
        if ([[t format] isEqualToString:@"OGG"]) sawOgg = YES;
        if ([[t format] isEqualToString:@"WAV"]) sawWav = YES;
        if ([[t title] isEqualToString:@"Harbor Dawn"]) harbor = t;
    }
    EXPECT(sawFlac && sawOgg && sawWav, "Verified FLAC, OGG, and WAV formats decoded");
    EXPECT(harbor != nil, "Found 'Harbor Dawn' via TagLib metadata");
    EXPECT([[harbor artist] isEqualToString:@"Clara Lindqvist"], "TagLib artist == Clara Lindqvist");
    EXPECT([[harbor album] isEqualToString:@"Northern Lights"], "TagLib album == Northern Lights");
    EXPECT([harbor duration] > 17.0 && [harbor duration] < 19.0,
           "Accurate duration for Harbor Dawn (%.2fs)", [harbor duration]);

    // 2. Grouping & search
    NSArray *albums = [store albumGroupsFromTracks:nil];
    NSArray *artists = [store artistGroupsFromTracks:nil];
    EXPECT([albums count] == 3, "Grouped into 3 albums (got %lu)", (unsigned long)[albums count]);
    EXPECT([artists count] == 3, "Grouped into 3 artists (got %lu)", (unsigned long)[artists count]);
    NSArray *searchRes = [store tracksMatchingQuery:@"Kaito" source:nil sortMode:LMSortByTitle];
    EXPECT([searchRes count] == 3, "Search 'Kaito' returned 3 tracks (got %lu)", (unsigned long)[searchRes count]);

    // 3. TagLib write roundtrip on temporary copy
    NSString *copyPath = [dataDir stringByAppendingPathComponent:@"tag-edit-test.flac"];
    [[NSFileManager defaultManager] copyItemAtPath:[harbor path] toPath:copyPath error:NULL];
    LMTrack *editTrack = [LMTrack trackFromFile:copyPath];
    EXPECT(editTrack != nil, "Loaded temporary FLAC copy for tag editing");
    [editTrack setTitle:@"Harbor Dawn (Remastered)"];
    [editTrack setGenre:@"Nordic Ambient"];
    NSString *tagErr = nil;
    BOOL saved = [editTrack saveMetadataError:&tagErr];
    EXPECT(saved, "Saved edited metadata with TagLib");
    LMTrack *reloaded = [LMTrack trackFromFile:copyPath];
    EXPECT([[reloaded title] isEqualToString:@"Harbor Dawn (Remastered)"]
           && [[reloaded genre] isEqualToString:@"Nordic Ambient"],
           "Verified persisted TagLib tags after reload");

    // 4. Cynthiune-adapted M3U & PLS roundtrip
    LMPlaylist *customPl = [store createPlaylistNamed:@"Evening Mix"];
    [customPl addTrack:harbor];
    [customPl addTrack:[searchRes objectAtIndex:0]];
    NSString *m3uOut = [dataDir stringByAppendingPathComponent:@"roundtrip.m3u"];
    NSString *plsOut = [dataDir stringByAppendingPathComponent:@"roundtrip.pls"];
    EXPECT([LMPlaylistArchiver savePlaylist:customPl toM3UFile:m3uOut relativeToBase:NO],
           "Saved M3U playlist");
    EXPECT([LMPlaylistArchiver savePlaylist:customPl toPLSFile:plsOut relativeToBase:NO],
           "Saved PLS playlist");
    NSArray *m3uPaths = [LMPlaylistArchiver loadTrackPathsFromPlaylistFile:m3uOut];
    NSArray *plsPaths = [LMPlaylistArchiver loadTrackPathsFromPlaylistFile:plsOut];
    EXPECT([m3uPaths count] == 2 && [[m3uPaths objectAtIndex:0] isEqualToString:[harbor path]],
           "M3U roundtrip preserved track paths");
    EXPECT([plsPaths count] == 2 && [[plsPaths objectAtIndex:1] isEqualToString:[[searchRes objectAtIndex:0] path]],
           "PLS roundtrip preserved track paths");

    [customPl addTrack:harbor];
    EXPECT([store persistPlaylist:customPl], "Wrote A, B, A in original order");
    EXPECT(![store createPlaylistNamed:@"Evening Mix"], "Name collision rejected");
    NSArray *kept = [LMPlaylistArchiver loadTrackPathsFromPlaylistFile:[customPl filePath]];
    EXPECT([kept count] == 3 && [[kept firstObject] isEqual:[kept lastObject]],
           "Duplicate occurrences survived the rejected write");
    EXPECT([[store tracksMatchingQuery:@"" source:[customPl tracks] sortMode:LMSortOriginal]
        isEqual:[customPl tracks]], "Queue order bypasses library sorting");

    // 5. Real Audio Engine: decode, play, volume scaling, mute, seek, pause, stop
    setenv("LUMEN_MUSIC_AO_DRIVER", "null", 1);
    LMAudioEngine *eng = [[[LMAudioEngine alloc] init] autorelease];
    [eng setVolume:1.0f];
    NSString *playErr = nil;
    BOOL loaded = [eng loadTrack:harbor autoPlay:YES error:&playErr];
    EXPECT(loaded, "Loaded FLAC track into LMAudioEngine (driver=%s)",
           [[eng activeDriverName] UTF8String]);

    usleep(350000); // 350ms real paced decoding
    unsigned long long frames1 = [eng framesRendered];
    float peakFull = [eng peakLevel];
    double pos1 = [eng positionSeconds];
    EXPECT(frames1 > 2000, "Decoded real PCM audio frames (%llu frames)", frames1);
    EXPECT(peakFull > 0.05f, "Measured non-zero live PCM peak at 100%% volume (%.3f)", peakFull);
    EXPECT(pos1 > 0.15, "Playback clock advanced (%.2fs)", pos1);

    // Lower volume and verify PCM scaling
    [eng setVolume:0.25f];
    usleep(220000);
    float peakLow = [eng peakLevel];
    EXPECT(peakLow < peakFull * 0.45f,
           "Software volume scaling reduced PCM peak (low=%.3f vs full=%.3f)", peakLow, peakFull);

    // Mute and verify zeroed output
    [eng setMuted:YES];
    usleep(180000);
    float peakMuted = [eng peakLevel];
    EXPECT(peakMuted < 0.0001f, "Mute zeroed PCM output (%.5f)", peakMuted);
    [eng setMuted:NO];
    [eng setVolume:0.8f];

    // Seek forward to 10.0s while playing
    BOOL sought = [eng seekToSeconds:10.0];
    usleep(220000);
    double posAfterSeek = [eng positionSeconds];
    EXPECT(sought && posAfterSeek >= 9.8 && posAfterSeek <= 12.0,
           "Real sf_seek while playing landed at %.2fs", posAfterSeek);

    // Pause and verify clock holds steady
    [eng pause];
    usleep(120000);
    double posPaused1 = [eng positionSeconds];
    usleep(200000);
    double posPaused2 = [eng positionSeconds];
    EXPECT(![eng isPlaying] && [eng isPaused] && fabs(posPaused2 - posPaused1) < 0.08,
           "Pause halted playback cleanly (%.2fs -> %.2fs)", posPaused1, posPaused2);

    // Seek while paused
    EXPECT([eng seekToSeconds:4.5] && fabs([eng positionSeconds] - 4.5) < 0.1,
           "Seek while paused landed at %.2fs", [eng positionSeconds]);

    // Stop resets to 0
    [eng stop];
    EXPECT([eng state] == LMPlaybackStopped && [eng positionSeconds] < 0.05,
           "Stop reset playback position to 0");

    [eng unload];
    EXPECT(![eng currentTrack] && ![eng isPlaying] && ![eng seekToSeconds:1],
           "Removing the final occurrence retires the decoder");
    [eng shutdown];
    [pool drain];

    if (gFailures > 0) {
        fprintf(stderr, "LumenListen engine tests failed (%d failures)\n", gFailures);
        return 1;
    }
    printf("ALL LUMEN MUSIC ENGINE TESTS PASSED\n");
    return 0;
}
