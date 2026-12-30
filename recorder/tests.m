// SPDX-License-Identifier: GPL-2.0-or-later
// Unit & integration tests for Lumen Recorder models, 0700/0600 permissions,
// dual-channel [You]/[System] Whisper parsing, 0 ms search, click-to-scrub,
// microphone privacy leases, LMLifetime activities, Assistant socket staging,
// and org.lumenstep.MCP JSON handlers.
#import <AppKit/AppKit.h>
#import "LRModels.h"
#import "LRViews.h"
#import "../notes/LNRecording.h"
#import "../notes/LNCapture.h"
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
static BOOL interruptTruncate;

int __real_ftruncate(int fd, off_t length);
int __wrap_ftruncate(int fd, off_t length) {
    if (interruptTruncate && length == 40000) {
        interruptTruncate = NO;
        errno = EINTR;
        return -1;
    }
    return __real_ftruncate(fd, length);
}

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

// Runs the main loop until every transcript job has delivered its words.
static void finishTranscripts(void) {
    NSDate *limit = [NSDate dateWithTimeIntervalSinceNow:8.0];
    while ([[[LMLifetime shared] activities] count] && [limit timeIntervalSinceNow] > 0) {
        pump(0.02);
        usleep(5000); // the run loop returns at once when it has nothing to wait for
    }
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

@interface LRCaptureSession (Tests)
- (void)notePeak:(double)value;
@end

@interface LRRecorderController (Tests)
- (void)cancelRunningTranscription:(id)sender;
@end

static void writeScript(NSString *path, NSString *script) {
    [[@"#!/bin/sh\n" stringByAppendingString:script] writeToFile:path atomically:YES
                                                        encoding:NSUTF8StringEncoding error:NULL];
    chmod([path fileSystemRepresentation], 0700);
}

static double now(void) { return [[NSDate date] timeIntervalSince1970]; }

static off_t fileSize(NSString *path) {
    struct stat st;
    return stat([path fileSystemRepresentation], &st) == 0 ? st.st_size : -1;
}

// Waits for a file to grow to `bytes`, noting the most the session held.
static BOOL recordUntil(LRCaptureSession *cap, NSString *path, off_t bytes, NSUInteger *most) {
    for (double start = now(); now() - start < 30.0;) {
        pump(0.01);
        *most = MAX(*most, [cap bufferedBytes]);
        if (fileSize(path) >= bytes) return YES;
    }
    return NO;
}

static NSData *soundOf(NSString *path) {
    NSData *d = [NSData dataWithContentsOfFile:path];
    return [d length] > 44 ? [d subdataWithRange:NSMakeRange(44, [d length] - 44)] : nil;
}

// A long recording stays on disk, not in memory, and is exact.
static void checkLongRecording(NSString *baseDir) {
    NSString *bin = [baseDir stringByAppendingPathComponent:@"longbin"];
    LREnsureDirectory0700(bin, NULL);
    NSString *oldPath = [NSString stringWithUTF8String:getenv("PATH")];
    setenv("PATH", [[NSString stringWithFormat:@"%@:%@", bin, oldPath] UTF8String], 1);
    unsetenv("LUMEN_RECORDER_TEST");
    setenv("PULSE_SERVER", "unix:/nonexistent", 1);
    // The sound system is never asked, not even for the name of its output.
    writeScript([bin stringByAppendingPathComponent:@"pactl"], @"echo stand-in\n");

    NSUInteger length = 60 * 1000 * 1000;
    NSMutableData *sound = [NSMutableData dataWithLength:length];
    uint32_t *words = (uint32_t *)[sound mutableBytes], x = 2463534242u;
    for (NSUInteger i = 0; i < length / 4; i++) {
        x ^= x << 13; x ^= x >> 17; x ^= x << 5;
        words[i] = x;
    }
    NSString *source = [bin stringByAppendingPathComponent:@"sound.raw"];
    [sound writeToFile:source atomically:NO];
    NSData *mark = [[@"" stringByPaddingToLength:32000 withString:@"m" startingAtIndex:0]
        dataUsingEncoding:NSASCIIStringEncoding];
    NSString *markPath = [bin stringByAppendingPathComponent:@"mark.raw"];
    NSString *flag = [bin stringByAppendingPathComponent:@"speak"];
    [mark writeToFile:markPath atomically:NO];
    LRStore *store = [[[LRStore alloc] initWithDataDirectory:[baseDir stringByAppendingPathComponent:@"long"]] autorelease];

    {
        standInMicrophone(bin, [NSString stringWithFormat:@"cat '%@'; exec sleep 30\n", source]);
        LRCaptureSession *cap = [[[LRCaptureSession alloc] init] autorelease];
        [cap startWithSource:LRSourceMicrophone inStore:store recordingId:@"rec-long-mic" error:NULL];
        NSString *wav = [[store recordingsDirectory] stringByAppendingPathComponent:@"rec-long-mic.wav"];
        NSUInteger most = 0;
        BOOL arrived = recordUntil(cap, wav, 44 + length, &most);
        CHECK(arrived && most < 8 * 1000 * 1000, "A long recording is not kept in memory");
        [cap stopWithTitle:nil inStore:store error:NULL];
        CHECK([soundOf(wav) isEqualToData:sound] && wholeWAV(wav, length), "The long recording is exact");
    }

    // A meeting whose system side says nothing for a long time, then speaks.
    {
        standInMicrophone(bin, [NSString stringWithFormat:
            @"case \"$*\" in *' -d '*) while [ ! -e '%@' ]; do sleep 0.05; done; cat '%@'; exec sleep 30;; esac\n"
            @"cat '%@'; exec sleep 30\n", flag, markPath, source]);
        LRCaptureSession *cap = [[[LRCaptureSession alloc] init] autorelease];
        [cap startWithSource:LRSourceMeetingDual inStore:store recordingId:@"rec-long-meet" error:NULL];
        NSString *dir = [store recordingsDirectory];
        NSString *wav = [dir stringByAppendingPathComponent:@"rec-long-meet.wav"];
        NSString *mic = [dir stringByAppendingPathComponent:@"rec-long-meet_mic.wav"];
        NSString *sys = [dir stringByAppendingPathComponent:@"rec-long-meet_sys.wav"];
        NSUInteger most = 0;
        BOOL arrived = recordUntil(cap, mic, 44 + length, &most);
        CHECK(arrived && most < 8 * 1000 * 1000, "A meeting with a silent side is not kept in memory");
        [@"" writeToFile:flag atomically:NO encoding:NSUTF8StringEncoding error:NULL];
        recordUntil(cap, sys, 44 + length + [mark length], &most);
        [cap stopWithTitle:nil inStore:store error:NULL];
        NSMutableData *quietThenMark = [NSMutableData dataWithLength:length];
        [quietThenMark appendData:mark];
        NSMutableData *mixed = [NSMutableData dataWithData:sound];
        [mixed appendData:mark];
        CHECK([soundOf(mic) isEqualToData:sound], "The meeting's microphone track is exact");
        CHECK([soundOf(sys) isEqualToData:quietThenMark], "The silent side is silence, then in step");
        CHECK([soundOf(wav) isEqualToData:mixed], "The mix holds both");
    }

    // The live waveform of a very long recording stays small too.
    {
        standInMicrophone(bin, @"exec sleep 30\n");
        LRCaptureSession *cap = [[[LRCaptureSession alloc] init] autorelease];
        [cap startWithSource:LRSourceMicrophone inStore:store recordingId:@"rec-long-peaks" error:NULL];
        for (int i = 0; i < 100000; i++) [cap notePeak:(i == 5000 ? 0.9 : 0.1)];
        CHECK([[cap valueForKey:@"peakHistory"] count] <= 2048, "Peaks are merged, not piled up");
        double loudest = 0.0;
        for (NSNumber *peak in [cap waveformPeaksSnapshot]) loudest = MAX(loudest, [peak doubleValue]);
        CHECK([[cap waveformPeaksSnapshot] count] == 64 && loudest > 0.89, "A merged peak keeps the loudest");
        [cap cancelAndCleanup];
    }

    setenv("PATH", [oldPath UTF8String], 1);
    unsetenv("PULSE_SERVER");
    setenv("LUMEN_RECORDER_TEST", "1", 1);
}

static NSString *gStandIn; // folder of the made-up whisper-cli

static void standInTranscriber(NSString *mode) {
    [mode writeToFile:[gStandIn stringByAppendingPathComponent:@"mode"] atomically:YES
             encoding:NSUTF8StringEncoding error:NULL];
}

static NSArray *startedPrograms(void) {
    NSString *all = [NSString stringWithContentsOfFile:[gStandIn stringByAppendingPathComponent:@"pids"]
                                              encoding:NSUTF8StringEncoding error:NULL];
    NSMutableArray *pids = [NSMutableArray arrayWithArray:[all componentsSeparatedByString:@"\n"]];
    [pids removeObject:@""];
    return pids;
}

static BOOL programGone(NSString *pid) {
    for (int i = 0; i < 100; i++) {
        if ([pid intValue] > 0 && kill([pid intValue], 0) != 0) return YES;
        pump(0.02);
    }
    return NO;
}

static int noticePercent(LRRecorderController *ctrl) {
    return [[[ctrl transcriptNotice] objectForKey:@"percent"] intValue];
}

// Ten seconds of sound, recorded and stopped.
static LRRecording *recordTenSeconds(LRRecorderController *ctrl, LRCaptureSource source) {
    [ctrl setCaptureSource:source];
    [ctrl startNewRecording:nil];
    pump(0.3);
    [ctrl stopRecording:nil];
    return [ctrl selectedRecording];
}

static void checkTranscripts(NSString *baseDir) {
    gStandIn = [baseDir stringByAppendingPathComponent:@"whisper"];
    LREnsureDirectory0700(gStandIn, NULL);
    NSString *oldPath = [NSString stringWithUTF8String:getenv("PATH")];
    setenv("PATH", [[NSString stringWithFormat:@"%@:%@", gStandIn, oldPath] UTF8String], 1);
    unsetenv("LUMEN_RECORDER_TEST");
    setenv("LUMEN_PERSONAL", "1", 1);
    setenv("PULSE_SERVER", "unix:/nonexistent", 1);
    NSString *cli = [gStandIn stringByAppendingPathComponent:@"whisper-cli"];
    setenv("LUMEN_WHISPER_CLI", [cli UTF8String], 1);
    setenv("LUMEN_WHISPER_DIR", [gStandIn UTF8String], 1);
    [@"model" writeToFile:[gStandIn stringByAppendingPathComponent:@"ggml-small.en-q8_0.bin"]
               atomically:YES encoding:NSUTF8StringEncoding error:NULL];
    writeScript([gStandIn stringByAppendingPathComponent:@"pactl"], @"echo stand-in\n");
    standInMicrophone(gStandIn, @"head -c 320000 /dev/zero; exec sleep 30\n");
    writeScript(cli, [NSString stringWithFormat:
        @"cd '%@'; echo $$ >>pids; echo \"$*\" >args\n"
        @"say() { printf '[00:00:%%02d.000 --> 00:00:%%02d.000]  %%s\\n' $1 $2 \"$3\"; }\n"
        @"case $(cat mode) in\n"
        @"slow) for i in 0 1 2 3 4 5 6 7 8 9; do sleep 0.22; say $i $((i+1)) word$i; done;;\n"
        @"quick) say 1 2 hello; say 3 4 again;;\n"
        @"flood) head -c 1000000 /dev/zero | tr '\\0' x >&2; say 1 2 hello;;\n"
        @"fail) say 1 2 hello; echo broken >&2; exit 3;;\n"
        @"foreign) say 0 4 '[speaking foreign language]'; say 4 8 '(speaking in Spanish)';;\n"
        @"esac\n", gStandIn]);

    NSString *dir = [baseDir stringByAppendingPathComponent:@"words"];
    LRStore *store = [[[LRStore alloc] initWithDataDirectory:dir] autorelease];
    LRRecorderController *ctrl = [[[LRRecorderController alloc] initWithStore:store headless:YES] autorelease];
    NSMenuItem *make = [[[NSMenuItem alloc] initWithTitle:@"Make Transcript"
        action:@selector(makeTranscript:) keyEquivalent:@""] autorelease];

    // Stop returns at once; the sound is there while the words are made.
    standInTranscriber(@"slow");
    [ctrl setCaptureSource:LRSourceMicrophone];
    [ctrl startNewRecording:nil];
    pump(0.3);
    double before = now();
    [ctrl stopRecording:nil];
    CHECK(now() - before < 1.0, "Stop does not wait for the transcript");
    LRRecording *rec = [ctrl selectedRecording];
    NSString *rid = [[[rec recordingId] copy] autorelease];
    CHECK([[store allRecordings] count] == 1 && [[rec transcriptionStatus] isEqual:@"transcribing"] &&
          [[[ctrl player] loadedRecordingId] isEqual:rid], "The recording is listed and loaded at once");
    [ctrl togglePlayPause:nil];
    CHECK([[ctrl player] isPlaying], "It plays while the words are made");
    [ctrl stopPlayback:nil];
    NSArray *activities = [[LMLifetime shared] activities];
    CHECK([activities count] == 1 && [[[activities objectAtIndex:0] label] isEqual:@"Making a transcript"],
          "The job is a live activity");
    CHECK(![ctrl validateMenuItem:make], "No second job for the same recording");

    for (int i = 0; i < 100 && noticePercent(ctrl) == 0; i++) pump(0.05);
    int first = noticePercent(ctrl);
    for (int i = 0; i < 100 && noticePercent(ctrl) == first; i++) pump(0.05);
    int second = noticePercent(ctrl);
    CHECK(first > 0 && second > first && second < 100, "Progress arrives and grows");
    CHECK(says([[ctrl transcriptNotice] objectForKey:@"text"], @"Turning speech into words…") &&
          [[[ctrl transcriptNotice] objectForKey:@"button"] isEqual:@"Cancel"] &&
          [[[[[LMLifetime shared] activities] lastObject] statusText] hasSuffix:@"%"],
          "Progress is said, with Cancel");

    NSString *pid = [startedPrograms() lastObject];
    before = now();
    [ctrl transcriptNoticeAction:nil];
    CHECK(now() - before < 0.5 && programGone(pid), "Cancel ends the program");
    CHECK([[[store recordingForId:rid] transcriptionStatus] isEqual:@"canceled"] &&
          [[[ctrl transcriptNotice] objectForKey:@"button"] isEqual:@"Make Transcript"] &&
          [[[LMLifetime shared] activities] count] == 0 && [ctrl validateMenuItem:make],
          "A canceled recording offers Make Transcript");

    // Renaming meanwhile survives, and playback stays put.
    [ctrl makeTranscript:nil];
    pump(0.3);
    [store renameRecordingWithId:rid title:@"Named meanwhile"];
    [[ctrl player] seekToSeconds:3.0];
    finishTranscripts();
    rec = [store recordingForId:rid];
    CHECK([[rec transcriptionStatus] isEqual:@"completed"] && [[rec segments] count] == 10,
          "Make Transcript makes the words");
    CHECK([[rec title] isEqual:@"Named meanwhile"] && fabs([[ctrl player] positionSeconds] - 3.0) < 0.01,
          "A rename and the playback position survive");

    // One at a time, a meeting's two tracks included.
    LRRecording *one = recordTenSeconds(ctrl, LRSourceMicrophone);
    NSString *oneId = [[[one recordingId] copy] autorelease];
    NSUInteger programs = [startedPrograms() count];
    pump(0.2);
    NSString *twoId = [[[recordTenSeconds(ctrl, LRSourceMeetingDual) recordingId] copy] autorelease];
    CHECK(says([[ctrl transcriptNotice] objectForKey:@"text"], @"Waiting to turn speech") &&
          [startedPrograms() count] <= programs + 1, "A second job waits for the first");
    standInTranscriber(@"quick");
    for (int i = 0; i < 200 && [[[store recordingForId:twoId] transcriptionStatus] isEqual:@"transcribing"]; i++) {
        pump(0.05);
    }
    finishTranscripts();
    CHECK([[[store recordingForId:oneId] segments] count] == 10 &&
          [[[store recordingForId:twoId] segments] count] == 4, "Both get their words");

    // Deleting ends the job and leaves nothing.
    standInTranscriber(@"slow");
    recordTenSeconds(ctrl, LRSourceMicrophone);
    NSString *gone = [[[[ctrl selectedRecording] recordingId] copy] autorelease];
    pump(0.3);
    pid = [startedPrograms() lastObject];
    [ctrl deleteSelectedRecording:nil];
    BOOL left = [store recordingForId:gone] != nil;
    for (NSString *name in [[NSFileManager defaultManager] contentsOfDirectoryAtPath:[store recordingsDirectory] error:NULL]) {
        if ([name hasPrefix:gone]) left = YES;
    }
    CHECK(!left && programGone(pid) && [[[LMLifetime shared] activities] count] == 0,
          "Deleting during the job leaves nothing behind");

    standInTranscriber(@"flood");
    rec = recordTenSeconds(ctrl, LRSourceMicrophone);
    finishTranscripts();
    CHECK([[rec transcriptionStatus] isEqual:@"completed"], "A talkative program still finishes");

    standInTranscriber(@"fail");
    rec = recordTenSeconds(ctrl, LRSourceMicrophone);
    finishTranscripts();
    CHECK([[rec transcriptionStatus] isEqual:@"failed"] && ![[rec segments] count] &&
          [[[ctrl transcriptNotice] objectForKey:@"button"] isEqual:@"Try Again"],
          "A program that fails says so and offers to try again");

    // Stop in Live Activities, then quit in the middle.
    standInTranscriber(@"slow");
    rec = recordTenSeconds(ctrl, LRSourceMicrophone);
    [ctrl cancelRunningTranscription:nil];
    CHECK([[rec transcriptionStatus] isEqual:@"canceled"], "Stop in Activities cancels");
    [ctrl makeTranscript:nil];
    pump(0.3);
    pid = [startedPrograms() lastObject];
    before = now();
    [ctrl prepareForSessionExit];
    CHECK(now() - before < 1.0 && programGone(pid), "Quitting does not wait");
    LRStore *after = [[[LRStore alloc] initWithDataDirectory:dir] autorelease];
    CHECK([[[after recordingForId:[rec recordingId]] transcriptionStatus] isEqual:@"canceled"],
          "Quitting in the middle is saved as canceled");

    // A Recorder that died in the middle left "transcribing" behind.
    [[after recordingForId:[rec recordingId]] setTranscriptionStatus:@"transcribing"];
    [after save:NULL];
    (void)[[[LRRecorderController alloc] initWithStore:after headless:YES] autorelease];
    LRStore *next = [[[LRStore alloc] initWithDataDirectory:dir] autorelease];
    CHECK([[[next recordingForId:[rec recordingId]] transcriptionStatus] isEqual:@"canceled"],
          "A stale transcribing state becomes canceled at launch");

    // The language spoken: English-only models are told English and say when they heard another.
    NSString *argsPath = [gStandIn stringByAppendingPathComponent:@"args"];
    standInTranscriber(@"foreign");
    rec = recordTenSeconds(ctrl, LRSourceMicrophone);
    finishTranscripts();
    NSString *args = [NSString stringWithContentsOfFile:argsPath encoding:NSUTF8StringEncoding error:NULL];
    CHECK([args rangeOfString:@"-l en "].location != NSNotFound &&
          [[rec transcriptionStatus] isEqual:@"language"] && ![[rec segments] count] &&
          says([[ctrl transcriptNotice] objectForKey:@"text"], @"only English into words"),
          "An English-only model that hears another language says so");
    NSString *multilingual = [gStandIn stringByAppendingPathComponent:@"ggml-large-v3-turbo-q5_0.bin"];
    [@"model" writeToFile:multilingual atomically:YES encoding:NSUTF8StringEncoding error:NULL];
    standInTranscriber(@"quick");
    rec = recordTenSeconds(ctrl, LRSourceMicrophone);
    finishTranscripts();
    args = [NSString stringWithContentsOfFile:argsPath encoding:NSUTF8StringEncoding error:NULL];
    CHECK([args rangeOfString:@"-l auto "].location != NSNotFound &&
          [[rec transcriptionStatus] isEqual:@"completed"],
          "A multilingual model finds the language spoken");
    [[NSFileManager defaultManager] removeItemAtPath:multilingual error:NULL];

    unsetenv("LUMEN_WHISPER_CLI");
    unsetenv("LUMEN_WHISPER_DIR");
    unsetenv("PULSE_SERVER");
    unsetenv("LUMEN_PERSONAL");
    setenv("PATH", [oldPath UTF8String], 1);
    setenv("LUMEN_RECORDER_TEST", "1", 1);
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

    // A full disk can leave half a sample. Interrupt its removal once.
    {
        standInMicrophone(bin, stream);
        LRStore *store = [[[LRStore alloc] initWithDataDirectory:[baseDir stringByAppendingPathComponent:@"full"]] autorelease];
        LRRecorderController *ctrl = [[[LRRecorderController alloc] initWithStore:store headless:YES] autorelease];
        [ctrl setCaptureSource:LRSourceMicrophone];
        signal(SIGXFSZ, SIG_IGN);
        struct rlimit old, tight;
        getrlimit(RLIMIT_FSIZE, &old);
        tight = old;
        tight.rlim_cur = 40001;
        setrlimit(RLIMIT_FSIZE, &tight);
        interruptTruncate = YES;
        [ctrl startNewRecording:nil];
        pump(2.0);
        BOOL stopped = ![[ctrl capture] isActive];
        [ctrl stopRecording:nil];
        setrlimit(RLIMIT_FSIZE, &old);
        CHECK(stopped && says([ctrl noticeText], @"disk is full"), "A full disk ends the recording and says so");
        LRRecording *rec = [[store allRecordings] count] ? [[store allRecordings] objectAtIndex:0] : nil;
        CHECK(!interruptTruncate && rec && wholeWAV([store audioPathForRecording:rec], 39956),
              "Recorder retries an interrupted truncate and keeps a whole WAV at the last complete sample");
        interruptTruncate = NO;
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

// A pin goes out from a worker, and the main loop queues what nobody took.
static NSData *queuedPin(NSString *queue) {
    NSData *line = nil;
    for (int i = 0; i < 250 && ![line length]; i++) {
        [[NSRunLoop currentRunLoop] runMode:NSDefaultRunLoopMode beforeDate:[NSDate dateWithTimeIntervalSinceNow:.02]];
        line = [NSData dataWithContentsOfFile:queue];
    }
    return line;
}

// The isolated test mounts notes-fixture as /usr/bin/lumen-notes.
static void testNotes(LRRecorderController *ctrl, NSString *runDir) {
    NSString *dir = [NSString stringWithUTF8String:getenv("LUMEN_RECORDER_NOTE_TEST")];
    NSString *file = [dir stringByAppendingPathComponent:@"request"];
    NSString *calls = [dir stringByAppendingPathComponent:@"calls"];
    NSString *locked = [runDir stringByAppendingPathComponent:@"locked"];
    NSString *uri = @"lumen-recording:demo-meeting-wayland-sync";
    LRRecording *meeting = [ctrl selectedRecording];
    LRRecording *memo = [[ctrl store] recordingForId:@"demo-memo-release-notes"];
    CHECK(LNIsRecordingURI(uri) && LNIsRecordingURI(@"lumen-recording:x_2"), "Valid recording references");
    for (NSString *invalid in [NSArray arrayWithObjects:@"file:///tmp/a", @"lumen-recording:",
             @"lumen-recording:-StartRecordingOnLaunch", @"lumen-recording:../a",
             @"lumen-recording:abc\n", @"lumen-recording:x%2fy", @"lumen-recording:ab?z", nil])
        CHECK(!LNIsRecordingURI(invalid), "Reject a non-ID, path, or command");

    LRWriteDataAtomically0600(locked, [NSData data], NULL);
    [ctrl addToNotes:nil];
    unlink([locked fileSystemRepresentation]);
    setenv("LUMEN_MCP_SESSION_TOKEN", "test", 1);
    [ctrl addWithTranscriptToNotes:nil];
    unsetenv("LUMEN_MCP_SESSION_TOKEN");
    CHECK(![[[LMLifetime shared] activities] count] && fileSize(calls) < 0,
          "Neither a locked session nor an agent sends a note");

    [ctrl addToNotes:nil];
    [ctrl addWithTranscriptToNotes:nil];
    [ctrl selectRecording:memo moveToDetail:YES];
    finishTranscripts();
    NSDictionary *sent = [NSJSONSerialization JSONObjectWithData:[NSData dataWithContentsOfFile:file]
        options:0 error:NULL];
    CHECK(fileSize(calls) == 1 && [sent count] == 5 && [[sent objectForKey:@"action"] isEqual:@"capture"] &&
          [[sent objectForKey:@"kind"] isEqual:@"reference"] && [[sent objectForKey:@"source"] isEqual:@"Recorder"] &&
          [[sent objectForKey:@"uri"] isEqual:uri] && [[sent objectForKey:@"title"] isEqual:[meeting title]],
          "One request pinned to the selection, no transcript, audio path or agent");
    CHECK(says([ctrl noticeText], @"Inbox") && ![ctrl lastAssistantStagePayload], "Local success only");

    [ctrl applyCommandLineArguments:[NSArray arrayWithObjects:@"Recorder", @"lumen-recording:diarization", nil]];
    CHECK([ctrl selectedRecording] == memo && says([ctrl noticeText], @"no longer"),
          "Missing ID cannot select another recording by transcript");
    [meeting setTitle:@"Renamed"];
    [ctrl applyCommandLineArguments:[NSArray arrayWithObjects:@"Recorder", uri, nil]];
    CHECK([ctrl selectedRecording] == meeting && ![[ctrl player] isPlaying] && !LRMicPrivacyLeaseExists(),
          "A renamed recording opens by ID without starting playback or capture");
    [ctrl addWithTranscriptToNotes:nil];
    finishTranscripts();
    sent = [NSJSONSerialization JSONObjectWithData:[NSData dataWithContentsOfFile:file] options:0 error:NULL];
    CHECK([sent count] == 6 && [[sent objectForKey:@"text"] isEqual:[meeting plainTranscriptText]] &&
          [[sent objectForKey:@"uri"] isEqual:uri], "Explicit transcript keeps times, speakers and link");
    NSDictionary *inbox = LNValidCapture(sent) ? LNInboxCapture(sent) : nil;
    CHECK([[inbox objectForKey:@"collections"] containsObject:@"Inbox"] &&
          ![[inbox objectForKey:@"shared"] boolValue] &&
          [[inbox valueForKeyPath:@"capture.uri"] isEqual:uri] &&
          [[[[inbox objectForKey:@"objects"] firstObject] objectForKey:@"text"] isEqual:[meeting plainTranscriptText]],
          "Notes accepts the recording as a private Inbox note with the same words and link");

    LRTranscriptSegment *line = [[meeting segments] objectAtIndex:0];
    [meeting setSegments:[NSArray arrayWithObject:line]];
    [line setText:@"文"];
    NSUInteger length = 65537 - [[line formattedRowText] length];
    [line setText:[@"文" stringByPaddingToLength:length withString:@"文" startingAtIndex:0]];
    [ctrl addWithTranscriptToNotes:nil];
    finishTranscripts();
    sent = [NSJSONSerialization JSONObjectWithData:[NSData dataWithContentsOfFile:file] options:0 error:NULL];
    CHECK([[sent objectForKey:@"text"] length] == 65536, "Full Unicode transcript at the UTF-16 limit");
    [line setText:[[line text] stringByAppendingString:@"!"]];
    [ctrl addWithTranscriptToNotes:nil];
    CHECK(says([ctrl noticeText], @"too long") && fileSize(calls) == 3,
          "Never silently truncate or fall back to a link");

    NSString *refuse = [dir stringByAppendingPathComponent:@"refuse"];
    LRWriteDataAtomically0600(refuse, [NSData data], NULL);
    [ctrl addToNotes:nil];
    finishTranscripts();
    unlink([refuse fileSystemRepresentation]);
    CHECK(says([ctrl noticeText], @"before trying again") && fileSize(calls) == 4,
          "Refusal has a recovery message and is never replayed");
}

int main(int argc, const char *argv[]) {
    NSAutoreleasePool *pool = [[NSAutoreleasePool alloc] init];
    if (argc == 3 && !strcmp(argv[1], "--open") && getenv("LUMEN_RECORDER_NOTE_TEST")) {
        LNOpenRecording([NSString stringWithUTF8String:argv[2]], nil);
        finishTranscripts();
        [pool drain];
        return 0;
    }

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
        if (getenv("LUMEN_RECORDER_NOTE_TEST")) testNotes(ctrl, runDir);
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
        CHECK([[sysStop objectForKey:@"transcription_status"] isEqual:@"transcribing"],
              "MCP stop_recording returns before the words are made");
        finishTranscripts();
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

        finishTranscripts();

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
                    BOOL captured = NO;
                    int client = accept(srv, NULL, NULL);
                    if (client >= 0) {
                        char buf[16384];
                        ssize_t n = recv(client, buf, sizeof(buf) - 1, 0);
                        if (n > 0) {
                            int outFD = open([capturedOut fileSystemRepresentation], O_CREAT | O_TRUNC | O_WRONLY, 0600);
                            if (outFD >= 0) {
                                ssize_t written;
                                do {
                                    written = write(outFD, buf, (size_t)n);
                                } while (written < 0 && errno == EINTR);
                                captured = close(outFD) == 0 && written == n;
                            }
                        }
                        close(client);
                    }
                    close(srv);
                    _exit(captured ? 0 : 1);
                }
                usleep(20000);
                [ctrl summarizeInAssistant:nil];
                int st = 0;
                CHECK(readerPid > 0 && waitpid(readerPid, &st, 0) == readerPid &&
                      WIFEXITED(st) && WEXITSTATUS(st) == 0, "Assistant fixture saved the received request");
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
        NSData *line = queuedPin(queue);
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
        // These items come from another file than the controller, as the app's menu does.
        SEL needsRecording[] = { @selector(stopRecording:), @selector(pauseOrResumeRecording:), @selector(togglePlayPause:),
            @selector(copyTranscript:), @selector(exportMarkdown:), @selector(deleteSelectedRecording:) };
        for (size_t i = 0; i < sizeof needsRecording / sizeof *needsRecording; i++) {
            NSMenuItem *item = [[[NSMenuItem alloc] initWithTitle:@"" action:needsRecording[i] keyEquivalent:@""] autorelease];
            NSString *off = [NSString stringWithFormat:@"%s is off with no recording", sel_getName(needsRecording[i])];
            CHECK(![quick validateMenuItem:item], [off UTF8String]);
        }
        [quick keepOnDesktop:nil];
        line = queuedPin(queue);
        pin = line ? [NSJSONSerialization JSONObjectWithData:line options:0 error:NULL] : nil;
        CHECK([[pin objectForKey:@"title"] isEqual:@"Quick Voice Memo"] &&
              [[pin objectForKey:@"recording_id"] isEqual:@""] && [[pin objectForKey:@"path"] isEqual:@""],
              "An empty library pins the Quick Voice Memo card");
        unlink([queue fileSystemRepresentation]);
        unsetenv("LUMEN_WIDGETS_LAUNCHER");
    }

    checkInterruptions(baseDir);
    checkTranscripts(baseDir);
    checkLongRecording(baseDir);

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
