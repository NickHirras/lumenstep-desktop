// SPDX-License-Identifier: GPL-2.0-or-later
// Unit & integration tests for Lumen Recorder models, 0700/0600 permissions,
// dual-channel [You]/[System] Whisper parsing, 0 ms search, click-to-scrub,
// microphone privacy leases, LMLifetime activities, Assistant socket staging,
// and org.lumenstep.MCP JSON handlers.
#import <AppKit/AppKit.h>
#import "LRModels.h"
#import "LRViews.h"
#include <errno.h>
#include <fcntl.h>
#include <math.h>
#include <stddef.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <signal.h>
#include <sys/resource.h>
#include <sys/socket.h>
#include <sys/stat.h>
#include <sys/un.h>
#include <sys/wait.h>
#include <unistd.h>

static int gTestsRun = 0;
static int gTestsFailed = 0;

#define CHECK(cond, msg) do { \
    gTestsRun++; \
    if (!(cond)) { \
        gTestsFailed++; \
        fprintf(stderr, "FAIL [%s:%d]: %s\n", __FILE__, __LINE__, (msg)); \
    } \
} while (0)

static mode_t fileModeAt(NSString *path) {
    struct stat st;
    if (stat([path fileSystemRepresentation], &st) != 0) return 0;
    return st.st_mode & 0777;
}

static void pump(double seconds) {
    [[NSRunLoop mainRunLoop] runUntilDate:[NSDate dateWithTimeIntervalSinceNow:seconds]];
}

// A stand-in for parec, so no test ever opens a microphone.
static void standInMicrophone(NSString *dir, NSString *script) {
    NSString *path = [dir stringByAppendingPathComponent:@"parec"];
    [[@"#!/bin/sh\n" stringByAppendingString:script] writeToFile:path atomically:YES
                                                        encoding:NSUTF8StringEncoding error:NULL];
    chmod([path fileSystemRepresentation], 0700);
}

// YES when the header's length is the file's, which is what players read.
static BOOL wholeWAV(NSString *path, NSUInteger minimumBytes) {
    NSData *d = [NSData dataWithContentsOfFile:path];
    if ([d length] < 44 + minimumBytes || memcmp([d bytes], "RIFF", 4) != 0) return NO;
    const uint8_t *b = (const uint8_t *)[d bytes] + 40;
    uint32_t n = b[0] | (b[1] << 8) | (b[2] << 16) | ((uint32_t)b[3] << 24);
    return n == [d length] - 44;
}

static BOOL says(NSString *text, NSString *part) {
    return text && [text rangeOfString:part].location != NSNotFound;
}

static void checkInterruptions(NSString *baseDir) {
    NSString *bin = [baseDir stringByAppendingPathComponent:@"bin"];
    LREnsureDirectory0700(bin, NULL);
    NSString *oldPath = [NSString stringWithUTF8String:getenv("PATH")];
    setenv("PATH", [[NSString stringWithFormat:@"%@:%@", bin, oldPath] UTF8String], 1);
    unsetenv("LUMEN_RECORDER_TEST");
    unsetenv("LUMEN_RECORDER_DEMO");
    setenv("LUMEN_PERSONAL", "1", 1);
    NSString *stream = @"while :; do head -c 6400 /dev/zero || exit; sleep 0.1; done\n";

    // No sound system: say so, and record nothing made up.
    {
        unsetenv("PULSE_SERVER");
        LRStore *store = [[[LRStore alloc] initWithDataDirectory:[baseDir stringByAppendingPathComponent:@"nosound"]] autorelease];
        LRCaptureSession *cap = [[[LRCaptureSession alloc] init] autorelease];
        NSError *err = nil;
        BOOL started = [cap startWithSource:LRSourceMicrophone inStore:store recordingId:nil error:&err];
        CHECK(!started && says([err localizedDescription], @"can’t reach"), "No sound system refuses to record");
        [cap cancelAndCleanup];
    }
    setenv("PULSE_SERVER", "unix:/nonexistent", 1);

    // Unplugged in the middle: stop, keep what was heard and say so.
    {
        standInMicrophone(bin, @"head -c 64000 /dev/zero; sleep 0.3\n");
        LRStore *store = [[[LRStore alloc] initWithDataDirectory:[baseDir stringByAppendingPathComponent:@"unplug"]] autorelease];
        LRRecorderController *ctrl = [[[LRRecorderController alloc] initWithStore:store headless:YES] autorelease];
        [ctrl setCaptureSource:LRSourceMicrophone];
        [ctrl startNewRecording:nil];
        pump(1.5);
        CHECK(![[ctrl capture] isActive], "A microphone that goes away ends the recording");
        CHECK(says([ctrl noticeText], @"microphone stopped"), "The person is told the microphone stopped");
        LRRecording *rec = [[store allRecordings] count] ? [[store allRecordings] objectAtIndex:0] : nil;
        CHECK(rec && fabs([rec durationSeconds] - 2.0) < 0.05 && wholeWAV([store audioPathForRecording:rec], 64000),
              "What was heard before unplugging is saved, at its true length");
        [ctrl stopRecording:nil];
    }

    // No microphone at all: nothing is saved, least of all silence.
    {
        standInMicrophone(bin, @"exit 1\n");
        LRStore *store = [[[LRStore alloc] initWithDataDirectory:[baseDir stringByAppendingPathComponent:@"nomic"]] autorelease];
        LRRecorderController *ctrl = [[[LRRecorderController alloc] initWithStore:store headless:YES] autorelease];
        [ctrl setCaptureSource:LRSourceMicrophone];
        [ctrl startNewRecording:nil];
        pump(0.6);
        [ctrl stopRecording:nil];
        CHECK([[store allRecordings] count] == 0 &&
              [[[NSFileManager defaultManager] contentsOfDirectoryAtPath:[store recordingsDirectory] error:NULL] count] == 0,
              "No microphone saves no silent recording");
        CHECK(says([ctrl noticeText], @"Plug in a microphone"), "No microphone says what to do");
    }

    // A full disk (stood in for by a file size limit).
    {
        standInMicrophone(bin, stream);
        LRStore *store = [[[LRStore alloc] initWithDataDirectory:[baseDir stringByAppendingPathComponent:@"full"]] autorelease];
        LRRecorderController *ctrl = [[[LRRecorderController alloc] initWithStore:store headless:YES] autorelease];
        [ctrl setCaptureSource:LRSourceMicrophone];
        signal(SIGXFSZ, SIG_IGN);
        struct rlimit old, tight;
        getrlimit(RLIMIT_FSIZE, &old);
        tight = old;
        tight.rlim_cur = 40000;
        setrlimit(RLIMIT_FSIZE, &tight);
        [ctrl startNewRecording:nil];
        pump(2.0);
        BOOL stopped = ![[ctrl capture] isActive];
        [ctrl stopRecording:nil];
        setrlimit(RLIMIT_FSIZE, &old);
        CHECK(stopped && says([ctrl noticeText], @"disk is full"), "A full disk ends the recording and says so");
        LRRecording *rec = [[store allRecordings] count] ? [[store allRecordings] objectAtIndex:0] : nil;
        CHECK(rec && wholeWAV([store audioPathForRecording:rec], 30000), "A full disk keeps a playable recording");
    }

    // Killed outright, then opened again.
    {
        standInMicrophone(bin, stream);
        NSString *dir = [baseDir stringByAppendingPathComponent:@"killed"];
        LRStore *store = [[[LRStore alloc] initWithDataDirectory:dir] autorelease];
        fflush(NULL);
        pid_t child = fork();
        if (child == 0) {
            LRCaptureSession *cap = [[LRCaptureSession alloc] init];
            [cap startWithSource:LRSourceMicrophone inStore:store recordingId:@"rec-killed" error:NULL];
            pump(1.0);
            raise(SIGKILL);
            _exit(1);
        }
        int status = 0;
        waitpid(child, &status, 0);
        NSString *wav = [[store recordingsDirectory] stringByAppendingPathComponent:@"rec-killed.wav"];
        CHECK(WIFSIGNALED(status) && wholeWAV(wav, 6400), "A recording cut off by kill -9 is a whole WAV file");
        LRRecorderController *ctrl = [[[LRRecorderController alloc] initWithStore:store headless:YES] autorelease];
        LRRecording *rec = [store recordingForId:@"rec-killed"];
        CHECK(rec && [rec durationSeconds] > 0.1 && [[rec title] hasPrefix:@"Recovered"] &&
              [[ctrl selectedRecording] recordingId] != nil, "The next launch lists it");

        LRCaptureSession *live = [[[LRCaptureSession alloc] init] autorelease];
        [live startWithSource:LRSourceMicrophone inStore:store recordingId:@"rec-live" error:NULL];
        pump(0.4);
        LRStore *other = [[[LRStore alloc] initWithDataDirectory:dir] autorelease];
        CHECK([other recoverUnsavedRecordings] == 0, "A recording still being written is left alone");
        [live cancelAndCleanup];

        // A list that cannot be read is kept, not written over.
        [@"{half" writeToFile:[store indexPath] atomically:YES encoding:NSUTF8StringEncoding error:NULL];
        (void)[[[LRStore alloc] initWithDataDirectory:dir] autorelease];
        BOOL kept = NO;
        for (NSString *name in [[NSFileManager defaultManager] contentsOfDirectoryAtPath:dir error:NULL]) {
            if ([name hasPrefix:@"index.json.damaged"]) kept = YES;
        }
        CHECK(kept, "A damaged list is set aside");

        // Sound that has gone missing is said, not mimed.
        [ctrl selectRecording:rec moveToDetail:YES];
        unlink([wav fileSystemRepresentation]);
        [ctrl togglePlayPause:nil];
        CHECK(![[ctrl player] isPlaying] && says([ctrl noticeText], @"missing or damaged"),
              "Missing sound does not pretend to play");
    }

    setenv("PATH", [oldPath UTF8String], 1);
    unsetenv("PULSE_SERVER");
    unsetenv("LUMEN_PERSONAL");
    setenv("LUMEN_RECORDER_TEST", "1", 1);
}

int main(int argc, const char *argv[]) {
    (void)argc;
    (void)argv;
    NSAutoreleasePool *pool = [[NSAutoreleasePool alloc] init];

    char tmpTmpl[] = "/tmp/lumen-recorder-unit-XXXXXX";
    char *tmpBase = mkdtemp(tmpTmpl);
    if (!tmpBase) {
        fprintf(stderr, "mkdtemp failed\n");
        return 1;
    }
    NSString *baseDir = [NSString stringWithUTF8String:tmpBase];
    NSString *dataDir = [baseDir stringByAppendingPathComponent:@"LumenRecorder"];
    NSString *runDir = [baseDir stringByAppendingPathComponent:@"run"];
    NSString *stateDir = [baseDir stringByAppendingPathComponent:@"state"];
    LREnsureDirectory0700(runDir, NULL);
    LREnsureDirectory0700(stateDir, NULL);

    setenv("LUMEN_RECORDER_DATA_DIR", [dataDir UTF8String], 1);
    setenv("LUMEN_RECORDER_TEST", "1", 1);
    setenv("LUMEN_RUN", [runDir UTF8String], 1);
    setenv("XDG_RUNTIME_DIR", [runDir UTF8String], 1);
    setenv("XDG_STATE_HOME", [stateDir UTF8String], 1);

    // 1. Store creation, 0700 directory & 0600 index/WAV file permissions
    {
        LRStore *store = [[[LRStore alloc] initWithDataDirectory:dataDir] autorelease];
        CHECK(fileModeAt([store dataDirectory]) == 0700, "Data directory must be 0700");
        CHECK(fileModeAt([store recordingsDirectory]) == 0700, "Recordings directory must be 0700");

        [store seedDemoRecordingsIfNeeded:YES];
        CHECK([[store allRecordings] count] == 2, "Demo seed creates 2 realistic recordings");
        CHECK(fileModeAt([store indexPath]) == 0600, "index.json must have strict 0600 permissions");

        for (LRRecording *rec in [store allRecordings]) {
            NSString *wav = [store audioPathForRecording:rec];
            CHECK([[NSFileManager defaultManager] fileExistsAtPath:wav], "Seeded WAV file exists");
            CHECK(fileModeAt(wav) == 0600, "Seeded WAV file must have strict 0600 permissions");
            NSData *hdr = [NSData dataWithContentsOfFile:wav];
            CHECK([hdr length] > 44 && memcmp([hdr bytes], "RIFF", 4) == 0, "Seeded WAV has valid RIFF header");
        }

        // Round-trip reload from disk
        LRStore *reloaded = [[[LRStore alloc] initWithDataDirectory:dataDir] autorelease];
        CHECK([[reloaded allRecordings] count] == 2, "Reloaded store preserves all recordings");
        LRRecording *meeting = [reloaded recordingForId:@"demo-meeting-wayland-sync"];
        CHECK(meeting != nil, "Meeting sample resolved by ID");
        CHECK([meeting source] == LRSourceMeetingDual, "Meeting sample preserves dual source");
        CHECK([[meeting segments] count] == 5, "Meeting sample preserves 5 [You]/[System] segments");

        // 0600 scratch Markdown draft export
        NSError *mdErr = nil;
        NSString *draftPath = [reloaded writeScratchMarkdownForRecording:meeting error:&mdErr];
        CHECK([draftPath length] > 0 && mdErr == nil, "Scratch Markdown draft written cleanly");
        CHECK(fileModeAt(draftPath) == 0600, "Scratch Markdown draft must be 0600");
        NSString *mdText = [NSString stringWithContentsOfFile:draftPath encoding:NSUTF8StringEncoding error:NULL];
        CHECK([mdText rangeOfString:@"# Design Review"].location != NSNotFound, "Markdown contains title heading");
        CHECK([mdText rangeOfString:@"**[You]**"].location != NSNotFound &&
              [mdText rangeOfString:@"**[System]**"].location != NSNotFound,
              "Markdown contains both [You] and [System] speaker badges");
    }

    // 2. Dual-channel Whisper timestamp parsing & chronological [You]/[System] merging
    {
        NSString *rawMic =
            @"[00:00:01.200 --> 00:00:05.400]   Hello everyone, let's check the compositor latency.\n"
            @"[00:00:05.500 --> 00:00:08.000]   [BLANK_AUDIO]\n"
            @"[00:00:14.000 --> 00:00:18.250]   Great, let's ship it.\n";
        NSString *rawSys =
            @"[00:06.100 --> 00:13.500]   Frame pacing stayed locked at 60 Hz across both outputs.\n"
            @"[00:13.600 --> 00:13.900]   (silence)\n";

        NSArray *micSegs = LRParseWhisperTimestampedOutput(rawMic, @"You");
        NSArray *sysSegs = LRParseWhisperTimestampedOutput(rawSys, @"System");
        CHECK([micSegs count] == 2, "Whisper parser strips [BLANK_AUDIO] and keeps 2 mic segments");
        CHECK([sysSegs count] == 1, "Whisper parser strips (silence) and keeps 1 system segment");

        NSArray *merged = LRMergeDualChannelSegments(micSegs, sysSegs);
        CHECK([merged count] == 3, "Dual-channel merge combines all 3 segments");
        LRTranscriptSegment *s0 = [merged objectAtIndex:0];
        LRTranscriptSegment *s1 = [merged objectAtIndex:1];
        LRTranscriptSegment *s2 = [merged objectAtIndex:2];
        CHECK([[s0 speaker] isEqualToString:@"You"] && fabs([s0 startSeconds] - 1.2) < 0.01, "Segment 0 is [You] at 00:01");
        CHECK([[s1 speaker] isEqualToString:@"System"] && fabs([s1 startSeconds] - 6.1) < 0.01, "Segment 1 is [System] at 00:06");
        CHECK([[s2 speaker] isEqualToString:@"You"] && fabs([s2 startSeconds] - 14.0) < 0.01, "Segment 2 is [You] at 00:14");
        CHECK([[s1 formattedRowText] hasPrefix:@"00:06 · [System] Frame pacing"], "Row text uses 'MM:SS · [Speaker]'");
        CHECK([[s1 formattedMCPText] hasPrefix:@"[00:06] [System] Frame pacing"], "MCP text uses '[MM:SS] [Speaker]'");

        // JSON -oj output parser
        NSString *jsonSample = @"{\"transcription\":[{\"offsets\":{\"from\":12500,\"to\":16800},\"text\":\" Vulkan decode ok \"}]}";
        NSArray *jsonSegs = LRParseWhisperJSONOutput([jsonSample dataUsingEncoding:NSUTF8StringEncoding], @"You");
        CHECK([jsonSegs count] == 1 && fabs([[jsonSegs objectAtIndex:0] startSeconds] - 12.5) < 0.01,
              "Whisper JSON output parser extracts millisecond offsets");
    }

    // 3. Instant search, 64 KiB UTF-8 bounding, Click-to-Scrub & CLI flags
    {
        LRStore *store = [[[LRStore alloc] initWithDataDirectory:dataDir] autorelease];
        NSArray *diarHits = [store recordingsMatchingQuery:@"diarization"];
        CHECK([diarHits count] == 1 &&
              [[[diarHits objectAtIndex:0] recordingId] isEqualToString:@"demo-meeting-wayland-sync"],
              "Search matches words inside [System] transcript segments");

        NSArray *tierHits = [store recordingsMatchingQuery:@"Tier 3 approval"];
        CHECK([tierHits count] == 1 &&
              [[[tierHits objectAtIndex:0] recordingId] isEqualToString:@"demo-memo-release-notes"],
              "Multi-token search matches voice memo transcript");

        // 64 KiB transcript cap check with multi-byte UTF-8 glyphs
        LRRecording *huge = [[[LRRecording alloc] init] autorelease];
        [huge setRecordingId:@"huge-test"];
        [huge setTitle:@"Long Lecture"];
        NSMutableArray *manySegs = [NSMutableArray array];
        for (int i = 0; i < 900; i++) {
            [manySegs addObject:[LRTranscriptSegment
                segmentWithId:[NSString stringWithFormat:@"seg-%d", i + 1]
                        start:(double)(i * 5)
                          end:(double)(i * 5 + 4)
                      speaker:(i % 2 == 0 ? @"You" : @"System")
                         text:@"Detailed architecture notes — Wayland surfaces, ✦ optical sizing, and Vulkan Whisper."]];
        }
        [huge setSegments:manySegs];
        BOOL truncated = NO;
        NSString *bounded = [huge mcpBoundedTranscriptWithMaxBytes:65536 truncated:&truncated];
        NSUInteger utf8Len = [[bounded dataUsingEncoding:NSUTF8StringEncoding] length];
        CHECK(truncated == YES, "Oversized transcript sets truncated = YES");
        CHECK(utf8Len > 60000 && utf8Len <= 65536, "Bounded transcript strictly respects 64 KiB UTF-8 ceiling");

        // Controller Click-to-Scrub & CLI flags
        LRRecorderController *ctrl = [[[LRRecorderController alloc] initWithStore:store headless:YES] autorelease];
        [ctrl applyCommandLineArguments:[NSArray arrayWithObjects:
            @"LumenRecorder", @"-SelectRecording", @"Design Review", @"-SeekSeconds", @"19.4", nil]];
        CHECK([[[ctrl selectedRecording] recordingId] isEqualToString:@"demo-meeting-wayland-sync"],
              "-SelectRecording selects matching recording");
        CHECK(fabs([[ctrl player] positionSeconds] - 19.4) < 0.05,
              "-SeekSeconds seeks player to requested timestamp");
        CHECK([[ctrl selectedRecording] segmentIndexAtSeconds:19.4] == 3,
              "Active segment index at 19.4s resolves to segment index 3");

        // Click-to-scrub to segment index 2 (13.2s)
        [ctrl scrubToSegmentAtIndex:2 autoPlay:YES];
        CHECK(fabs([[ctrl player] positionSeconds] - 13.2) < 0.05,
              "Click-to-scrub jumps directly to segment.startSeconds (13.2s)");
        CHECK([[ctrl player] isPlaying] == YES, "Click-to-scrub starts playback");
        [ctrl skipForward15:nil];
        CHECK(fabs([[ctrl player] positionSeconds] - 28.2) < 0.2, "+15s skip advances position by 15s");
        [ctrl skipBackward15:nil];
        CHECK(fabs([[ctrl player] positionSeconds] - 13.2) < 0.2, "-15s skip rewinds position by 15s");
        [ctrl stopPlayback:nil];
        CHECK([[ctrl player] isPlaying] == NO && fabs([[ctrl player] positionSeconds]) < 0.01,
              "Stop resets playback cleanly");
    }

    // 4. Dual-channel capture, microphone privacy lease, LMLifetime activity & MCP handlers
    {
        LRStore *store = [[[LRStore alloc] initWithDataDirectory:dataDir] autorelease];
        LRRecorderController *ctrl = [[[LRRecorderController alloc] initWithStore:store headless:YES] autorelease];

        // System Audio capture must NOT publish microphone privacy lease
        NSDictionary *sysStart = [ctrl lumenMCPPerform:@"start_recording"
                                             arguments:[NSDictionary dictionaryWithObject:@"system" forKey:@"source"]];
        CHECK([[sysStart objectForKey:@"ok"] boolValue] == YES, "MCP start_recording (system) succeeds");
        CHECK(LRMicPrivacyLeaseExists() == NO, "System Audio capture does NOT publish microphone privacy lease");
        CHECK([[[LMLifetime shared] activities] count] == 1, "Active recording registers LMLifetime activity");
        NSDictionary *sysStop = [ctrl lumenMCPPerform:@"stop_recording"
                                            arguments:[NSDictionary dictionaryWithObject:@"System Lecture Take" forKey:@"title"]];
        CHECK([[sysStop objectForKey:@"ok"] boolValue] == YES, "MCP stop_recording (system) succeeds");
        CHECK([[[LMLifetime shared] activities] count] == 0, "Stopping recording finishes LMLifetime activity");

        // Meeting · Mic + System capture MUST publish 0600 microphone privacy lease & produce [You] + [System] segments
        NSDictionary *meetStart = [ctrl lumenMCPPerform:@"start_recording"
                                              arguments:[NSDictionary dictionaryWithObject:@"meeting" forKey:@"source"]];
        CHECK([[meetStart objectForKey:@"ok"] boolValue] == YES, "MCP start_recording (meeting) succeeds");
        CHECK(LRMicPrivacyLeaseExists() == YES, "Meeting capture publishes microphone privacy lease");
        NSString *leaseFile = [[LRMicPrivacyLeasePaths() objectAtIndex:0] description];
        CHECK(fileModeAt(leaseFile) == 0600, "Microphone privacy lease file must be 0600");

        // Pause releases active mic lease; resume republishes it
        [ctrl pauseOrResumeRecording:nil];
        CHECK([[ctrl capture] isPaused] == YES && LRMicPrivacyLeaseExists() == NO,
              "Pausing recording releases active mic privacy lease");
        [ctrl pauseOrResumeRecording:nil];
        CHECK([[ctrl capture] isPaused] == NO && LRMicPrivacyLeaseExists() == YES,
              "Resuming recording restores mic privacy lease");

        NSDictionary *meetStop = [ctrl lumenMCPPerform:@"stop_recording"
                                             arguments:[NSDictionary dictionaryWithObject:@"Dual Track Sync" forKey:@"title"]];
        CHECK([[meetStop objectForKey:@"ok"] boolValue] == YES, "MCP stop_recording (meeting) succeeds");
        CHECK(LRMicPrivacyLeaseExists() == NO, "Stopping recording unlinks mic privacy lease");

        NSString *newId = [meetStop objectForKey:@"recording_id"];
        LRRecording *savedMeet = [store recordingForId:newId];
        CHECK(savedMeet != nil && [[savedMeet title] isEqualToString:@"Dual Track Sync"],
              "Stopped meeting recording persisted with custom title");
        CHECK(fileModeAt([store audioPathForRecording:savedMeet]) == 0600, "Saved main WAV is 0600");
        CHECK(fileModeAt([store micTrackPathForRecording:savedMeet]) == 0600, "Saved mic track WAV is 0600");
        CHECK(fileModeAt([store systemTrackPathForRecording:savedMeet]) == 0600, "Saved system track WAV is 0600");

        NSDictionary *txRes = [ctrl lumenMCPPerform:@"read_transcript"
                                          arguments:[NSDictionary dictionaryWithObject:newId forKey:@"recording_id"]];
        NSString *txText = [txRes objectForKey:@"transcript"] ?: @"";
        CHECK([[txRes objectForKey:@"ok"] boolValue] == YES, "MCP read_transcript succeeds");
        CHECK([txText rangeOfString:@"[You]"].location != NSNotFound &&
              [txText rangeOfString:@"[System]"].location != NSNotFound,
              "Dual-channel meeting transcript deterministically contains both [You] and [System]");

        NSDictionary *ctx = [ctrl lumenMCPContext];
        NSData *ctxJson = [NSJSONSerialization dataWithJSONObject:ctx options:0 error:NULL];
        CHECK([ctxJson length] > 0, "lumenMCPContext serializes to valid JSON");

        NSDictionary *openRes = [ctrl lumenMCPPerform:@"open_recording"
                                            arguments:[NSDictionary dictionaryWithObjectsAndKeys:
                                                       @"Design Review", @"query",
                                                       [NSNumber numberWithDouble:13.2], @"seek_seconds",
                                                       nil]];
        CHECK([[openRes objectForKey:@"ok"] boolValue] == YES &&
              fabs([[openRes objectForKey:@"position_seconds"] doubleValue] - 13.2) < 0.05,
              "MCP open_recording resolves query and seeks to seek_seconds");

        // 5. Summarize in Assistant over $LUMEN_RUN/lumen-assistant.sock (strictly unsent!)
        NSString *sockPath = [runDir stringByAppendingPathComponent:@"lumen-assistant.sock"];
        int srv = socket(AF_UNIX, SOCK_STREAM, 0);
        CHECK(srv >= 0, "Created mock lumen-assistant.sock server");
        if (srv >= 0) {
            struct sockaddr_un addr;
            memset(&addr, 0, sizeof(addr));
            addr.sun_family = AF_UNIX;
            strncpy(addr.sun_path, [sockPath fileSystemRepresentation], sizeof(addr.sun_path) - 1);
            unlink(addr.sun_path);
            if (bind(srv, (struct sockaddr *)&addr, sizeof(addr)) == 0 && listen(srv, 2) == 0) {
                chmod(addr.sun_path, 0600);
                // Perform non-blocking connect/send from controller while accepting in child or verify payload
                pid_t readerPid = fork();
                NSString *capturedOut = [runDir stringByAppendingPathComponent:@"assistant-received.json"];
                if (readerPid == 0) {
                    int client = accept(srv, NULL, NULL);
                    if (client >= 0) {
                        char buf[16384];
                        ssize_t n = recv(client, buf, sizeof(buf) - 1, 0);
                        if (n > 0) {
                            int outFD = open([capturedOut fileSystemRepresentation], O_CREAT | O_TRUNC | O_WRONLY, 0600);
                            if (outFD >= 0) {
                                (void)write(outFD, buf, (size_t)n);
                                close(outFD);
                            }
                        }
                        close(client);
                    }
                    close(srv);
                    _exit(0);
                }
                usleep(20000);
                [ctrl summarizeInAssistant:nil];
                int st = 0;
                waitpid(readerPid, &st, 0);
                NSData *recData = [NSData dataWithContentsOfFile:capturedOut];
                NSDictionary *msg = [recData length]
                    ? [NSJSONSerialization JSONObjectWithData:recData options:0 error:NULL] : nil;
                CHECK([msg isKindOfClass:[NSDictionary class]], "Received valid JSON over lumen-assistant.sock");
                CHECK([[[msg objectForKey:@"op"] description] isEqualToString:@"stage_attachment"],
                      "Socket op is stage_attachment");
                CHECK([[msg objectForKey:@"auto_send"] boolValue] == NO,
                      "Summarize in Assistant MUST NOT auto-send");
                NSDictionary *att = [msg objectForKey:@"attachment"];
                CHECK([[[att objectForKey:@"kind"] description] isEqualToString:@"transcript"],
                      "Staged attachment kind is transcript");
                unlink(addr.sun_path);
            }
            close(srv);
        }
    }

    // Keep on Desktop pins the selected recording, or Quick Voice Memo without one.
    {
        setenv("LUMEN_WIDGETS_LAUNCHER", "/nonexistent", 1);
        NSString *queue = [runDir stringByAppendingPathComponent:@"lumen-widgets-pending.jsonl"];
        LRStore *store = [[[LRStore alloc] initWithDataDirectory:[baseDir stringByAppendingPathComponent:@"pin"]] autorelease];
        [store seedDemoRecordingsIfNeeded:YES];
        LRRecorderController *ctrl = [[[LRRecorderController alloc] initWithStore:store headless:YES] autorelease];
        LRRecording *memo = [store recordingForId:@"demo-memo-release-notes"];
        [ctrl selectRecording:memo moveToDetail:NO];
        [ctrl keepOnDesktop:nil];
        NSData *line = [NSData dataWithContentsOfFile:queue];
        NSDictionary *pin = line ? [NSJSONSerialization JSONObjectWithData:line options:0 error:NULL] : nil;
        CHECK([[pin objectForKey:@"kind"] isEqual:@"recording"] &&
              [[pin objectForKey:@"recording_id"] isEqual:@"demo-memo-release-notes"] &&
              [[pin objectForKey:@"title"] isEqual:[memo title]] &&
              [[pin objectForKey:@"duration"] isEqual:[memo formattedDuration]],
              "Keep on Desktop pins the selected recording");
        NSString *excerpt = [pin objectForKey:@"excerpt"];
        CHECK([excerpt length] > 0 && [excerpt length] <= 280 && [excerpt rangeOfString:@"\n"].location == NSNotFound,
              "Pinned excerpt is one bounded line");
        unlink([queue fileSystemRepresentation]);

        // The session harness asks for sample recordings, which would fill this library.
        unsetenv("LUMEN_RECORDER_DEMO");
        LRStore *emptyStore = [[[LRStore alloc]
            initWithDataDirectory:[baseDir stringByAppendingPathComponent:@"empty"]] autorelease];
        LRRecorderController *quick = [[[LRRecorderController alloc] initWithStore:emptyStore headless:YES] autorelease];
        NSMenuItem *keep = [[[NSMenuItem alloc] initWithTitle:@"Keep on Desktop"
            action:@selector(keepOnDesktop:) keyEquivalent:@""] autorelease];
        CHECK([quick selectedRecording] == nil && [quick validateMenuItem:keep],
              "Keep on Desktop stays available with an empty library");
        [quick keepOnDesktop:nil];
        line = [NSData dataWithContentsOfFile:queue];
        pin = line ? [NSJSONSerialization JSONObjectWithData:line options:0 error:NULL] : nil;
        CHECK([[pin objectForKey:@"title"] isEqual:@"Quick Voice Memo"] &&
              [[pin objectForKey:@"recording_id"] isEqual:@""] && [[pin objectForKey:@"path"] isEqual:@""],
              "An empty library pins the Quick Voice Memo card");
        unlink([queue fileSystemRepresentation]);
        unsetenv("LUMEN_WIDGETS_LAUNCHER");
    }

    checkInterruptions(baseDir);

    // Clean up temporary directory
    [[NSFileManager defaultManager] removeItemAtPath:baseDir error:NULL];

    if (gTestsFailed > 0) {
        fprintf(stderr, "FAILED %d of %d Recorder unit checks.\n", gTestsFailed, gTestsRun);
        [pool drain];
        return 1;
    }
    printf("PASSED all %d Lumen Recorder unit checks.\n", gTestsRun);
    [pool drain];
    return 0;
}
