// SPDX-License-Identifier: GPL-2.0-or-later
// Automated unit & real-audio engine tests for Lumen Music.
#import <Foundation/Foundation.h>
#import "LMModels.h"
#import "LMAudioEngine.h"
#import "LMTranscript.h"
#include <stdio.h>
#include <stdlib.h>
#include <sys/stat.h>
#include <fcntl.h>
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

static NSDictionary *span(NSString *name, double start, double end) {
    return [NSDictionary dictionaryWithObjectsAndKeys:name,@"id",name,@"title",
        [NSNumber numberWithDouble:start],@"start",[NSNumber numberWithDouble:end],@"end",nil];
}
static NSDictionary *part(NSString *file, double start, double length) {
    return [NSDictionary dictionaryWithObjectsAndKeys:file,@"file",[NSNumber numberWithDouble:start],@"start",
        [NSNumber numberWithDouble:length],@"duration",nil];
}
static LMTrack *source(NSString *kind, NSString *title, NSDictionary *extra) {
    NSMutableDictionary *row = [NSMutableDictionary dictionaryWithObjectsAndKeys:
        [@"" stringByPaddingToLength:64 withString:@"ab" startingAtIndex:0],@"id",title,@"title",@"Nina Hart",@"artist",
        @"https://media.example/stream?token=s3cr3t",@"url",kind,@"kind",nil];
    [row addEntriesFromDictionary:extra];
    return [LMTrack source:row directory:@"/tmp/lumen-music-test-data"];
}
static NSDictionary *segment(int start, int end, NSString *text) {
    return [NSDictionary dictionaryWithObjectsAndKeys:[NSNumber numberWithInt:start],@"start_ms",
        [NSNumber numberWithInt:end],@"end_ms",text,@"text",nil];
}

// What a transcript covers, how its times line up, and saved quotes.
static void testTranscripts(LMTrack *song, NSString *dataDir) {
    LMTranscriptScope *whole = [LMTranscriptScope scopeForTrack:song at:5];
    EXPECT([whole->file isEqual:[song path]] && !whole->start && !whole->length && [[whole kind] isEqual:@"Track"],
           "A song is transcribed whole");
    EXPECT(![LMTranscriptScope scopeForTrack:source(@"station",@"Jazz",nil) at:0], "Live radio has no local audio");
    LMTrack *episode = source(@"episode",@"In the observatory",nil);
    EXPECT(![LMTranscriptScope scopeForTrack:episode at:0] && !LMLocalAudioPath(episode,0),
           "An episode that was not downloaded has no local audio");
    [[NSFileManager defaultManager] createDirectoryAtPath:[[episode downloadPath] stringByDeletingLastPathComponent]
        withIntermediateDirectories:YES attributes:nil error:NULL];
    [[NSFileManager defaultManager] copyItemAtPath:[song path] toPath:[episode downloadPath] error:NULL];
    EXPECT([[LMTranscriptScope scopeForTrack:episode at:0]->file isEqual:[episode downloadPath]],
           "A downloaded episode uses its saved file");
    LMTrack *remote = source(@"song",@"Harbor Lights",[NSDictionary dictionaryWithObject:@"key" forKey:@"server"]);
    EXPECT(!LMLocalAudioPath(remote,0) && LMStartOfFileInTrack([song path],remote) < 0, "Server audio is never local");

    NSString *second = [dataDir stringByAppendingPathComponent:@"part two.flac"];
    [[NSFileManager defaultManager] copyItemAtPath:[song path] toPath:second error:NULL];
    LMTrack *book = source(@"book",@"River Atlas",[NSDictionary dictionaryWithObjectsAndKeys:@"Leo Brooks",@"narrator",
        [NSArray arrayWithObjects:part([song path],0,18),part(second,18,18),nil],@"parts",
        [NSArray arrayWithObjects:span(@"Source",0,10),span(@"Delta",10,24),span(@"Sea",24,36),nil],@"chapters",nil]);
    LMTranscriptScope *sea = [LMTranscriptScope scopeForTrack:book at:30];
    EXPECT([sea->file isEqual:second] && fabs(sea->start-6) < .001 && fabs(sea->length-12) < .001 && sea->partStart == 18,
           "A chapter maps to its own file (%.1f + %.1f)", sea->start, sea->length);
    EXPECT([[sea helperArguments] isEqual:([NSArray arrayWithObjects:second,@"--start-seconds",@"6.000",
        @"--duration-seconds",@"12.000",nil])], "The helper receives the chapter's slice");
    LMTranscriptScope *delta = [LMTranscriptScope scopeForTrack:book at:12];
    EXPECT(delta->start == 10 && fabs(delta->length-8) < .001, "A chapter across two files stops with the first");
    EXPECT([sea covers:[LMTranscriptScope scopeForTrack:book at:25]] && ![sea covers:delta], "Chapters are told apart");
    EXPECT(LMStartOfFileInTrack(second,book) == 18 && LMStartOfFileInTrack(@"/tmp/none",book) < 0,
           "A part of a book is found by its file");

    NSDictionary *report = [NSDictionary dictionaryWithObjectsAndKeys:[NSNumber numberWithBool:YES],@"ok",
        [NSArray arrayWithObjects:segment(6500,8000,@"The river meets the sea."),segment(8000,9900,@"Gulls follow the boats."),
            segment(100,200,@"Out of order"),[NSArray array],nil],@"segments",nil];
    NSArray *phrases = [sea phrasesFromReport:report];
    EXPECT([phrases count] == 2 && [[[phrases objectAtIndex:0] objectForKey:@"start"] doubleValue] == 24.5,
           "Phrase times are on the player's clock");
    EXPECT(LMPhraseAt(phrases,24) == NSNotFound && LMPhraseAt(phrases,25) == 0 && LMPhraseAt(phrases,25.995) == 1 &&
           LMPhraseAt(phrases,40) == NSNotFound, "Playback finds the phrase being spoken");
    EXPECT([LMPhrasesMatching(phrases,@" GULLS ") isEqual:[NSIndexSet indexSetWithIndex:1]] &&
           [LMPhrasesMatching(phrases,@"") count] == 2 && ![LMPhrasesMatching(phrases,@"desert") count],
           "Search filters phrases");
    NSArray *cafe=[NSArray arrayWithObject:[NSDictionary dictionaryWithObject:@"Meet at the Café Ålborg" forKey:@"text"]];
    EXPECT([LMPhrasesMatching(cafe,@"cafe") count] && [LMPhrasesMatching(cafe,@"CAFÉ å") count] &&
           ![LMPhrasesMatching(cafe,@"caff") count], "Search ignores case and accents");
    NSDictionary *input = [NSJSONSerialization JSONObjectWithData:[sea helperInputForPhrases:phrases] options:0 error:NULL];
    EXPECT([[[[input objectForKey:@"segments"] objectAtIndex:0] objectForKey:@"start_ms"] intValue] == 24500,
           "Assistant receives the player's clock");
    EXPECT([LMTranscriptClock(65.9) isEqual:@"01:05"] && [LMTranscriptClock(3725) isEqual:@"1:02:05"],
           "Timestamps read MM:SS or H:MM:SS");
    NSString *shared = LMShareableText(@"Jazz https://radio.example/live?token=s3cr3t api_key=s3cr3t now");
    EXPECT([shared rangeOfString:@"s3cr3t"].length == 0 && [shared rangeOfString:@"radio.example"].length == 0 &&
           [shared hasPrefix:@"Jazz "] && [shared hasSuffix:@" now"], "Shared text hides addresses and tokens");

    EXPECT([LMQuoteMarkdown(sea,phrases) isEqual:@"# River Atlas · Sea\n\nNina Hart · Read by Leo Brooks\n\n"
        "> [00:24] The river meets the sea.\n>\n> [00:26] Gulls follow the boats.\n"], "Quotes are Markdown with timestamps");
    unsetenv("LUMEN_PERSONAL"); unsetenv("LUMEN_RUN");
    setenv("XDG_RUNTIME_DIR",[dataDir fileSystemRepresentation],1);
    NSString *one = LMSaveQuote(sea,phrases), *two = LMSaveQuote(sea,phrases);
    struct stat file, folder;
    memset(&file,0,sizeof file); memset(&folder,0,sizeof folder);
    stat([one fileSystemRepresentation],&file); stat([[one stringByDeletingLastPathComponent] fileSystemRepresentation],&folder);
    EXPECT((file.st_mode & 0777) == 0600 && (folder.st_mode & 0777) == 0700, "Quotes are private (%o in %o)",
           file.st_mode & 0777, folder.st_mode & 0777);
    EXPECT([[one lastPathComponent] isEqual:@"River Atlas Sea 00.24.md"] &&
           [[two lastPathComponent] isEqual:@"River Atlas Sea 00.24 2.md"], "A second quote keeps the first");
    EXPECT([[[one stringByDeletingLastPathComponent] lastPathComponent] isEqual:@"lumen-listen-quotes"],
           "A preview session saves quotes in its runtime folder");
    setenv("LUMEN_PERSONAL","1",1); setenv("XDG_STATE_HOME",[dataDir fileSystemRepresentation],1);
    EXPECT([LMSaveQuote(sea,phrases) hasSuffix:@"/lumenstep/listen-quotes/River Atlas Sea 00.24.md"],
           "An installed session saves quotes with its state");
    unsetenv("LUMEN_PERSONAL");
}

int main(int argc, const char *argv[]) {
    NSAutoreleasePool *pool = [[NSAutoreleasePool alloc] init];
    NSString *libDir = argc > 1 ? [NSString stringWithUTF8String:argv[1]] : @"/tmp/lumen-music-library";
    if (argc < 2 && ![[NSFileManager defaultManager] fileExistsAtPath:libDir]) {
        // Without an argument, make the sample library from the project root.
        NSTask *seed = [NSTask launchedTaskWithLaunchPath:@"/usr/bin/python3"
            arguments:[NSArray arrayWithObjects:@"-B",@"music/seed_fixtures.py",libDir,nil]];
        [seed waitUntilExit];
    }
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

    // A library read once is not read again, and one on a drive that is away is not forgotten.
    {
        NSFileManager *fm = [NSFileManager defaultManager];
        NSString *drive = @"/tmp/lumen-music-test-drive", *away = @"/tmp/lumen-music-test-away";
        NSString *notes = @"/tmp/lumen-music-test-notes";
        for (NSString *old in [NSArray arrayWithObjects:drive, away, notes, nil]) [fm removeItemAtPath:old error:NULL];
        [fm createDirectoryAtPath:drive withIntermediateDirectories:YES attributes:nil error:NULL];
        NSString *song = [drive stringByAppendingPathComponent:@"one.flac"];
        [fm copyItemAtPath:[harbor path] toPath:song error:NULL];
        LMLibraryStore *first = [[[LMLibraryStore alloc] initWithDataDirectory:notes] autorelease];
        [first scanAtLaunch:drive];
        // Spoil the song where it lies, with the same size and date: only a second reading would notice.
        struct stat st;
        stat([song fileSystemRepresentation], &st);
        FILE *f = fopen([song fileSystemRepresentation], "r+");
        for (int i = 0; i < 4096; i++) fputc(0, f);
        fclose(f);
        struct timespec times[2] = {st.st_atim, st.st_mtim};
        utimensat(AT_FDCWD, [song fileSystemRepresentation], times, 0);
        LMLibraryStore *second = [[[LMLibraryStore alloc] initWithDataDirectory:notes] autorelease];
        [second scanAtLaunch:drive];
        EXPECT([[[second trackForPath:song] title] isEqualToString:@"Harbor Dawn"] &&
               [[second trackForPath:song] duration] > 17.0, "A song read before is not read again");
        times[1].tv_sec += 60;
        utimensat(AT_FDCWD, [song fileSystemRepresentation], times, 0);
        LMLibraryStore *third = [[[LMLibraryStore alloc] initWithDataDirectory:notes] autorelease];
        [third scanAtLaunch:drive];
        EXPECT(![third trackForPath:song], "A song that changed is read again");

        rename([drive fileSystemRepresentation], [away fileSystemRepresentation]);
        LMLibraryStore *without = [[[LMLibraryStore alloc] initWithDataDirectory:notes] autorelease];
        [without scanAtLaunch:drive];
        EXPECT([[without libraryRoots] containsObject:drive], "A folder whose drive is away stays in the library");
        rename([away fileSystemRepresentation], [drive fileSystemRepresentation]);

        [fm removeItemAtPath:song error:NULL];
        int linksCreated = 0;
        for (int i = 0; i < 60; i++) {
            if (symlink([[harbor path] fileSystemRepresentation],
                        [[drive stringByAppendingFormat:@"/%d.flac", i] fileSystemRepresentation]) == 0)
                linksCreated++;
        }
        EXPECT(linksCreated == 60, "Created 60 song links (got %d)", linksCreated);
        LMLibraryStore *many = [[[LMLibraryStore alloc] initWithDataDirectory:notes] autorelease];
        [many scanAtLaunch:drive];
        EXPECT([[many unreadFiles] count] == 60 && ![[many allTracks] count], "Many new songs are left for a reader thread");
        [many includeRead:[NSDictionary dictionaryWithObject:[LMLibraryStore readFiles:[many unreadFiles] ask:nil] forKey:@"tracks"]];
        EXPECT([[many allTracks] count] == 60 && ![[many unreadFiles] count], "and are in the library once read");
        [@"not a list" writeToFile:[notes stringByAppendingPathComponent:@"songs.plist"] atomically:YES
                          encoding:NSUTF8StringEncoding error:NULL];
        LMLibraryStore *spoiled = [[[LMLibraryStore alloc] initWithDataDirectory:notes] autorelease];
        [spoiled scanDirectory:drive];
        EXPECT([[spoiled allTracks] count] == 60, "A damaged list of songs is made again");

        NSString *pipe = [notes stringByAppendingPathComponent:@"pipe.m3u"];
        mkfifo([pipe fileSystemRepresentation], 0600);
        alarm(20); // opening the pipe would wait for ever
        EXPECT([[LMPlaylistArchiver loadTrackPathsFromPlaylistFile:pipe] count] == 0, "A pipe is not taken for a playlist");
        alarm(0);
        NSString *list = [notes stringByAppendingPathComponent:@"long.m3u"];
        NSMutableString *text = [NSMutableString string];
        for (int i = 0; i < 300000; i++) [text appendString:@"a//"];
        [text appendString:@".mp3\ngood.mp3\n"];
        [text writeToFile:list atomically:YES encoding:NSUTF8StringEncoding error:NULL];
        EXPECT([[LMPlaylistArchiver loadTrackPathsFromPlaylistFile:list] count] == 1,
               "A line too long to be a path is passed over");
        [text setString:@""];
        for (int i = 0; i < 100010; i++) [text appendString:@"a.mp3\n"];
        [text writeToFile:list atomically:YES encoding:NSUTF8StringEncoding error:NULL];
        EXPECT([[LMPlaylistArchiver loadTrackPathsFromPlaylistFile:list] count] == 100000, "A playlist has an end");

        NSString *tagged = [notes stringByAppendingPathComponent:@"tagged.flac"];
        [fm copyItemAtPath:[harbor path] toPath:tagged error:NULL];
        LMTrack *long1 = [LMTrack trackFromFile:tagged];
        [long1 setTitle:[@"One\n/etc/two.mp3\n" stringByPaddingToLength:200000 withString:@"word " startingAtIndex:0]];
        [long1 saveMetadataError:NULL];
        NSString *title = [[LMTrack trackFromFile:tagged] title];
        EXPECT([title hasPrefix:@"One /etc/two.mp3 word"] && [title length] <= 1024,
               "A huge tag with line breaks is read as one short line");

        for (NSString *old in [NSArray arrayWithObjects:drive, notes, nil]) [fm removeItemAtPath:old error:NULL];
    }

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

    testTranscripts(harbor, dataDir);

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
