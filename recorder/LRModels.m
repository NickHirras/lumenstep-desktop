// SPDX-License-Identifier: GPL-2.0-or-later
#define _GNU_SOURCE // pipe2, environ
#import "LRModels.h"
#import "../kit/LumenFormats.h"
#import "../kit/LumenTask.h"
#include <ctype.h>
#include <errno.h>
#include <fcntl.h>
#include <poll.h>
#include <spawn.h>
#include <math.h>
#include <signal.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/file.h>
#include <sys/stat.h>
#include <sys/types.h>
#include <sys/wait.h>
#include <time.h>
#include <unistd.h>

enum {
    LRSampleRate = 16000,
    LRWaveformBinCount = 64,
    LRPeakLimit = 2048,
    LRDrainLimit = 2 * 1024 * 1024 // per stream, each 50 ms
};

static double lrMonotonicSeconds(void) {
    struct timespec ts = {0, 0};
    if (clock_gettime(CLOCK_MONOTONIC, &ts) == 0) {
        return (double)ts.tv_sec + (double)ts.tv_nsec * 1e-9;
    }
    return [[NSDate date] timeIntervalSince1970];
}

static NSString *lrTrim(NSString *s) {
    if (![s isKindOfClass:[NSString class]]) return @"";
    return [s stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
}

static NSString *lrStripControlChars(NSString *raw) {
    if (![raw isKindOfClass:[NSString class]] || ![raw length]) return @"";
    NSMutableString *out = [NSMutableString stringWithCapacity:[raw length]];
    NSUInteger len = [raw length];
    for (NSUInteger i = 0; i < len; i++) {
        unichar ch = [raw characterAtIndex:i];
        if (ch == '\t' || ch == '\r' || ch == '\n') {
            [out appendString:@" "];
        } else if (ch >= 0x20 && ch != 0x7f) {
            [out appendFormat:@"%C", ch];
        }
    }
    NSArray *parts = [out componentsSeparatedByCharactersInSet:[NSCharacterSet whitespaceCharacterSet]];
    NSMutableArray *nonEmpty = [NSMutableArray arrayWithCapacity:[parts count]];
    for (NSString *p in parts) {
        if ([p length]) [nonEmpty addObject:p];
    }
    return [nonEmpty componentsJoinedByString:@" "];
}

static NSString *lrISO8601FromEpoch(NSTimeInterval epoch) {
    time_t sec = (time_t)llround(epoch);
    struct tm tmUtc;
    memset(&tmUtc, 0, sizeof(tmUtc));
    gmtime_r(&sec, &tmUtc);
    char buf[40];
    strftime(buf, sizeof(buf), "%Y-%m-%dT%H:%M:%SZ", &tmUtc);
    return [NSString stringWithUTF8String:buf];
}

static NSString *lrShortLocalDateFromEpoch(NSTimeInterval epoch) {
    return LMFormatDateTime([NSDate dateWithTimeIntervalSince1970:llround(epoch)], nil, 0);
}

NSString *LRCaptureSourceKey(LRCaptureSource source) {
    switch (source) {
        case LRSourceSystemAudio: return @"system";
        case LRSourceMeetingDual: return @"meeting";
        case LRSourceMicrophone:
        default: return @"microphone";
    }
}

LRCaptureSource LRCaptureSourceFromString(NSString *raw) {
    NSString *low = [lrTrim(raw) lowercaseString];
    if ([low isEqualToString:@"system"] || [low isEqualToString:@"system_audio"] ||
        [low isEqualToString:@"system audio"] || [low isEqualToString:@"monitor"]) {
        return LRSourceSystemAudio;
    }
    if ([low isEqualToString:@"meeting"] || [low isEqualToString:@"dual"] ||
        [low isEqualToString:@"mic+system"] || [low isEqualToString:@"mic_and_system"] ||
        [low hasPrefix:@"meeting"]) {
        return LRSourceMeetingDual;
    }
    return LRSourceMicrophone;
}

NSString *LRCaptureSourceDisplayLabel(LRCaptureSource source) {
    switch (source) {
        case LRSourceSystemAudio: return @"System Audio";
        case LRSourceMeetingDual: return @"Meeting";
        case LRSourceMicrophone:
        default: return @"Microphone";
    }
}

NSString *LRDefaultRecordingTitle(LRCaptureSource source, NSTimeInterval time) {
    NSString *prefix = source == LRSourceMicrophone ? @"Voice Memo" : LRCaptureSourceDisplayLabel(source);
    return [NSString stringWithFormat:@"%@ · %@", prefix, lrShortLocalDateFromEpoch(time)];
}

NSString *LRFormatTimestamp(double seconds) {
    if (!isfinite(seconds) || seconds < 0.0) seconds = 0.0;
    long total = (long)floor(seconds + 1e-6);
    long hrs = total / 3600;
    long mins = (total % 3600) / 60;
    long secs = total % 60;
    if (hrs > 0) {
        return [NSString stringWithFormat:@"%ld:%02ld:%02ld", hrs, mins, secs];
    }
    return [NSString stringWithFormat:@"%02ld:%02ld", mins, secs];
}

double LRParseTimestampString(NSString *timestamp) {
    NSString *clean = lrTrim(timestamp);
    if ([clean hasPrefix:@"["] && [clean hasSuffix:@"]"] && [clean length] > 2) {
        clean = [clean substringWithRange:NSMakeRange(1, [clean length] - 2)];
    }
    clean = [clean stringByReplacingOccurrencesOfString:@"," withString:@"."];
    NSArray *parts = [clean componentsSeparatedByString:@":"];
    if ([parts count] == 3) {
        double h = [[parts objectAtIndex:0] doubleValue];
        double m = [[parts objectAtIndex:1] doubleValue];
        double s = [[parts objectAtIndex:2] doubleValue];
        return MAX(0.0, h * 3600.0 + m * 60.0 + s);
    }
    if ([parts count] == 2) {
        double m = [[parts objectAtIndex:0] doubleValue];
        double s = [[parts objectAtIndex:1] doubleValue];
        return MAX(0.0, m * 60.0 + s);
    }
    return MAX(0.0, [clean doubleValue]);
}

NSString *LRDefaultDataDirectory(void) {
    const char *envDir = getenv("LUMEN_RECORDER_DATA_DIR");
    if (envDir && envDir[0]) {
        return [[NSString stringWithUTF8String:envDir] stringByExpandingTildeInPath];
    }
    NSString *home = NSHomeDirectory();
    if (![home length]) {
        const char *h = getenv("HOME");
        home = (h && h[0]) ? [NSString stringWithUTF8String:h] : @"/tmp";
    }
    return [home stringByAppendingPathComponent:@"GNUstep/Library/LumenRecorder"];
}

BOOL LREnsureDirectory0700(NSString *path, NSError **outError) {
    if (![path length]) return NO;
    NSFileManager *fm = [NSFileManager defaultManager];
    NSDictionary *attrs = [NSDictionary dictionaryWithObject:[NSNumber numberWithUnsignedLong:0700]
                                                      forKey:NSFilePosixPermissions];
    NSError *err = nil;
    if (![fm createDirectoryAtPath:path withIntermediateDirectories:YES attributes:attrs error:&err]) {
        if (outError) *outError = err;
        return NO;
    }
    chmod([path fileSystemRepresentation], 0700);
    return YES;
}

BOOL LRWriteDataAtomically0600(NSString *path, NSData *data, NSError **outError) {
    if (![path length] || !data) return NO;
    NSString *parent = [path stringByDeletingLastPathComponent];
    if (!LREnsureDirectory0700(parent, outError)) return NO;

    NSString *tmplStr = [parent stringByAppendingPathComponent:@".lumen-rec-XXXXXX"];
    const char *cTmpl = [tmplStr fileSystemRepresentation];
    size_t len = strlen(cTmpl);
    char *buf = (char *)malloc(len + 1);
    if (!buf) return NO;
    memcpy(buf, cTmpl, len + 1);

    int fd = mkstemp(buf);
    if (fd < 0) {
        int errNo = errno;
        free(buf);
        if (outError) {
            *outError = [NSError errorWithDomain:NSPOSIXErrorDomain code:errNo userInfo:nil];
        }
        return NO;
    }
    fchmod(fd, 0600);

    const uint8_t *bytes = (const uint8_t *)[data bytes];
    NSUInteger remaining = [data length];
    NSUInteger offset = 0;
    BOOL writeOK = YES;
    while (remaining > 0) {
        ssize_t n = write(fd, bytes + offset, remaining);
        if (n < 0) {
            if (errno == EINTR) continue;
            writeOK = NO;
            break;
        }
        offset += (NSUInteger)n;
        remaining -= (NSUInteger)n;
    }
    if (writeOK) {
        fsync(fd);
    }
    close(fd);

    if (!writeOK || rename(buf, [path fileSystemRepresentation]) != 0) {
        int errNo = errno;
        unlink(buf);
        free(buf);
        if (outError) {
            *outError = [NSError errorWithDomain:NSPOSIXErrorDomain code:errNo userInfo:nil];
        }
        return NO;
    }
    chmod([path fileSystemRepresentation], 0600);
    free(buf);
    return YES;
}

// ---------------------------------------------------------------------------
// Microphone Privacy Lease ($LUMEN_RUN/lumen-recorder-mic.json)
// ---------------------------------------------------------------------------

NSArray *LRMicPrivacyLeasePaths(void) {
    NSMutableArray *paths = [NSMutableArray arrayWithCapacity:2];
    const char *lumenRun = getenv("LUMEN_RUN");
    const char *xdgRun = getenv("XDG_RUNTIME_DIR");
    if (lumenRun && lumenRun[0]) {
        NSString *p = [[NSString stringWithUTF8String:lumenRun]
            stringByAppendingPathComponent:@"lumen-recorder-mic.json"];
        [paths addObject:p];
    }
    if (xdgRun && xdgRun[0]) {
        NSString *p = [[NSString stringWithUTF8String:xdgRun]
            stringByAppendingPathComponent:@"lumen-recorder-mic.json"];
        if (![paths containsObject:p]) {
            [paths addObject:p];
        }
    }
    return paths;
}

BOOL LRPublishMicPrivacyLease(LRCaptureSource source) {
    if (source == LRSourceSystemAudio) {
        LRReleaseMicPrivacyLease();
        return NO;
    }
    NSArray *paths = LRMicPrivacyLeasePaths();
    if (![paths count]) return NO;
    NSDictionary *payload = [NSDictionary dictionaryWithObjectsAndKeys:
        @"org.lumenstep.recorder", @"app_id",
        @"Recorder", @"app_name",
        @"mic", @"capability",
        LRCaptureSourceKey(source), @"source",
        [NSNumber numberWithInt:(int)getpid()], @"pid",
        [NSNumber numberWithDouble:[[NSDate date] timeIntervalSince1970]], @"started_at",
        nil];
    NSData *json = [NSJSONSerialization dataWithJSONObject:payload options:0 error:NULL];
    if (!json) return NO;
    BOOL ok = NO;
    for (NSString *path in paths) {
        if (LRWriteDataAtomically0600(path, json, NULL)) {
            ok = YES;
        }
    }
    return ok;
}

void LRReleaseMicPrivacyLease(void) {
    for (NSString *path in LRMicPrivacyLeasePaths()) {
        unlink([path fileSystemRepresentation]);
    }
}

BOOL LRMicPrivacyLeaseExists(void) {
    NSFileManager *fm = [NSFileManager defaultManager];
    for (NSString *path in LRMicPrivacyLeasePaths()) {
        if ([fm fileExistsAtPath:path]) return YES;
    }
    return NO;
}

// ---------------------------------------------------------------------------
// WAV Builder & Deterministic Offline Sample Audio Synthesizer
// ---------------------------------------------------------------------------

static void lrWriteLE16(uint8_t *dst, uint16_t val) {
    dst[0] = (uint8_t)(val & 0xff);
    dst[1] = (uint8_t)((val >> 8) & 0xff);
}

static void lrWriteLE32(uint8_t *dst, uint32_t val) {
    dst[0] = (uint8_t)(val & 0xff);
    dst[1] = (uint8_t)((val >> 8) & 0xff);
    dst[2] = (uint8_t)((val >> 16) & 0xff);
    dst[3] = (uint8_t)((val >> 24) & 0xff);
}

NSData *LRBuildWAVDataFromPCM(const int16_t *samples, NSUInteger sampleCount, uint32_t sampleRate) {
    if (sampleRate == 0) sampleRate = LRSampleRate;
    uint32_t dataBytes = (uint32_t)(sampleCount * sizeof(int16_t));
    uint32_t riffSize = 36 + dataBytes;
    NSMutableData *wav = [NSMutableData dataWithLength:44 + dataBytes];
    uint8_t *hdr = (uint8_t *)[wav mutableBytes];

    memcpy(hdr + 0, "RIFF", 4);
    lrWriteLE32(hdr + 4, riffSize);
    memcpy(hdr + 8, "WAVE", 4);
    memcpy(hdr + 12, "fmt ", 4);
    lrWriteLE32(hdr + 16, 16);
    lrWriteLE16(hdr + 20, 1); // PCM
    lrWriteLE16(hdr + 22, 1); // Mono
    lrWriteLE32(hdr + 24, sampleRate);
    lrWriteLE32(hdr + 28, sampleRate * 2);
    lrWriteLE16(hdr + 32, 2);
    lrWriteLE16(hdr + 34, 16);
    memcpy(hdr + 36, "data", 4);
    lrWriteLE32(hdr + 40, dataBytes);

    uint8_t *body = hdr + 44;
    for (NSUInteger i = 0; i < sampleCount; i++) {
        int16_t s = samples ? samples[i] : 0;
        lrWriteLE16(body + i * 2, (uint16_t)s);
    }
    return wav;
}

// The header names the length, so it is rewritten as the file grows.
static BOOL lrPatchWAVHeader(int fd, NSUInteger dataBytes) {
    uint8_t riff[4], data[4];
    lrWriteLE32(riff, (uint32_t)(36 + dataBytes));
    lrWriteLE32(data, (uint32_t)dataBytes);
    return pwrite(fd, riff, 4, 4) == 4 && pwrite(fd, data, 4, 40) == 4;
}

// Locked while it is being written, so recovery leaves a live recording alone.
static int lrOpenLiveWAV(NSString *path) {
    int fd = open([path fileSystemRepresentation], O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC, 0600);
    if (fd < 0) return -1;
    NSData *header = LRBuildWAVDataFromPCM(NULL, 0, LRSampleRate);
    ssize_t n = -1;
    if (flock(fd, LOCK_EX | LOCK_NB) == 0) n = write(fd, [header bytes], [header length]);
    if (n != (ssize_t)[header length]) {
        int err = n < 0 ? errno : ENOSPC;
        unlink([path fileSystemRepresentation]);
        close(fd);
        errno = err;
        return -1;
    }
    return fd;
}

// Returns 0, or the errno of the write that failed. What was written stays whole.
// The first byte of pcm is byte `dropped` of the sound.
static int lrAppendPCM(int fd, NSData *pcm, NSUInteger dropped, NSUInteger *written) {
    NSUInteger length = ((dropped + [pcm length]) / 2) * 2;
    if (fd < 0 || length <= *written) return 0;
    const uint8_t *bytes = (const uint8_t *)[pcm bytes];
    NSUInteger at = *written;
    int err = 0;
    while (at < length) {
        ssize_t n = pwrite(fd, bytes + (at - dropped), length - at, (off_t)(44 + at));
        if (n < 0 && errno == EINTR) continue;
        if (n <= 0) { err = n < 0 ? errno : ENOSPC; break; }
        at += (NSUInteger)n;
    }
    *written = (at / 2) * 2;
    if (at != *written) {
        int result;
        do {
            result = ftruncate(fd, (off_t)(44 + *written));
        } while (result < 0 && errno == EINTR);
        if (result < 0) {
            NSLog(@"Recorder: couldn’t remove an incomplete audio sample: %s", strerror(errno));
        }
    }
    // Keep the original write error and declare only complete samples, even
    // if the file system refused to remove the trailing byte.
    if (!lrPatchWAVHeader(fd, *written) && !err) err = errno;
    return err;
}

static NSArray *lrDownsamplePeaksFromPCM(const int16_t *samples, NSUInteger sampleCount, NSUInteger bins) {
    if (bins == 0) bins = LRWaveformBinCount;
    NSMutableArray *peaks = [NSMutableArray arrayWithCapacity:bins];
    if (!samples || sampleCount == 0) {
        for (NSUInteger b = 0; b < bins; b++) {
            [peaks addObject:[NSNumber numberWithDouble:0.08]];
        }
        return peaks;
    }
    for (NSUInteger b = 0; b < bins; b++) {
        NSUInteger start = (b * sampleCount) / bins;
        NSUInteger end = ((b + 1) * sampleCount) / bins;
        if (end <= start) end = MIN(sampleCount, start + 1);
        int32_t maxAbs = 0;
        for (NSUInteger i = start; i < end; i++) {
            int32_t v = abs((int)samples[i]);
            if (v > maxAbs) maxAbs = v;
        }
        double norm = MIN(1.0, MAX(0.04, (double)maxAbs / 26000.0));
        [peaks addObject:[NSNumber numberWithDouble:round(norm * 1000.0) / 1000.0]];
    }
    return peaks;
}

BOOL LRWriteSyntheticWAV0600(NSString *path, double durationSeconds, double baseFreqHz, NSArray **outPeaks) {
    if (durationSeconds < 0.25) durationSeconds = 0.25;
    if (durationSeconds > 120.0) durationSeconds = 120.0;
    if (baseFreqHz < 80.0) baseFreqHz = 220.0;
    NSUInteger count = (NSUInteger)llround(durationSeconds * (double)LRSampleRate);
    int16_t *pcm = (int16_t *)calloc(count, sizeof(int16_t));
    if (!pcm) return NO;

    for (NSUInteger i = 0; i < count; i++) {
        double t = (double)i / (double)LRSampleRate;
        // Conversational cadence envelope with gentle speech-like pauses
        double phrase = sin(t * 2.1) * 0.5 + 0.5;
        double syllable = sin(t * 7.5) * 0.35 + 0.65;
        double gate = (fmod(t, 5.5) < 4.4) ? 1.0 : 0.12;
        double env = gate * (0.18 + 0.72 * phrase * syllable);
        double freq = baseFreqHz * (1.0 + 0.06 * sin(t * 0.9));
        double wave = 0.65 * sin(2.0 * M_PI * freq * t)
                    + 0.25 * sin(2.0 * M_PI * (freq * 1.5) * t)
                    + 0.10 * sin(2.0 * M_PI * (freq * 2.0) * t);
        double sample = wave * env * 9500.0;
        if (sample > 32000.0) sample = 32000.0;
        if (sample < -32000.0) sample = -32000.0;
        pcm[i] = (int16_t)llround(sample);
    }

    if (outPeaks) {
        *outPeaks = lrDownsamplePeaksFromPCM(pcm, count, LRWaveformBinCount);
    }
    NSData *wav = LRBuildWAVDataFromPCM(pcm, count, LRSampleRate);
    free(pcm);
    return LRWriteDataAtomically0600(path, wav, NULL);
}

// ---------------------------------------------------------------------------
// LRTranscriptSegment
// ---------------------------------------------------------------------------

@implementation LRTranscriptSegment

+ (instancetype)segmentWithId:(NSString *)segId
                        start:(double)startSec
                          end:(double)endSec
                      speaker:(NSString *)spk
                         text:(NSString *)body {
    LRTranscriptSegment *seg = [[[self alloc] init] autorelease];
    [seg setSegmentId:([segId length] ? segId : @"seg-1")];
    double s = isfinite(startSec) && startSec >= 0.0 ? startSec : 0.0;
    double e = isfinite(endSec) && endSec >= s ? endSec : (s + 2.0);
    [seg setStartSeconds:s];
    [seg setEndSeconds:e];
    NSString *cleanSpk = lrTrim(spk);
    if (![cleanSpk length]) cleanSpk = @"You";
    [seg setSpeaker:cleanSpk];
    [seg setText:lrStripControlChars(body)];
    return seg;
}

+ (instancetype)segmentFromDictionary:(NSDictionary *)dict fallbackIndex:(NSUInteger)idx {
    if (![dict isKindOfClass:[NSDictionary class]]) return nil;
    NSString *sid = [[dict objectForKey:@"segment_id"] isKindOfClass:[NSString class]]
        ? [dict objectForKey:@"segment_id"]
        : [NSString stringWithFormat:@"seg-%lu", (unsigned long)(idx + 1)];
    double st = [[dict objectForKey:@"start_seconds"] respondsToSelector:@selector(doubleValue)]
        ? [[dict objectForKey:@"start_seconds"] doubleValue] : 0.0;
    double en = [[dict objectForKey:@"end_seconds"] respondsToSelector:@selector(doubleValue)]
        ? [[dict objectForKey:@"end_seconds"] doubleValue] : (st + 2.0);
    NSString *spk = [[dict objectForKey:@"speaker"] isKindOfClass:[NSString class]]
        ? [dict objectForKey:@"speaker"] : @"You";
    NSString *txt = [[dict objectForKey:@"text"] isKindOfClass:[NSString class]]
        ? [dict objectForKey:@"text"] : @"";
    return [self segmentWithId:sid start:st end:en speaker:spk text:txt];
}

- (id)copyWithZone:(NSZone *)zone {
    LRTranscriptSegment *copy = [[LRTranscriptSegment allocWithZone:zone] init];
    [copy setSegmentId:segmentId];
    [copy setStartSeconds:startSeconds];
    [copy setEndSeconds:endSeconds];
    [copy setSpeaker:speaker];
    [copy setText:text];
    return copy;
}

- (void)dealloc {
    [segmentId release];
    [speaker release];
    [text release];
    [super dealloc];
}

- (NSDictionary *)dictionaryRepresentation {
    return [NSDictionary dictionaryWithObjectsAndKeys:
        (segmentId ?: @"seg-1"), @"segment_id",
        [NSNumber numberWithDouble:round(startSeconds * 100.0) / 100.0], @"start_seconds",
        [NSNumber numberWithDouble:round(endSeconds * 100.0) / 100.0], @"end_seconds",
        [self formattedTimestamp], @"timestamp",
        (speaker ?: @"You"), @"speaker",
        (text ?: @""), @"text",
        nil];
}

- (NSString *)segmentId { return segmentId ?: @"seg-1"; }
- (void)setSegmentId:(NSString *)value {
    if (segmentId != value) { [segmentId release]; segmentId = [value copy]; }
}
- (double)startSeconds { return startSeconds; }
- (void)setStartSeconds:(double)value { startSeconds = MAX(0.0, value); }
- (double)endSeconds { return endSeconds; }
- (void)setEndSeconds:(double)value { endSeconds = MAX(startSeconds, value); }
- (NSString *)speaker { return [speaker length] ? speaker : @"You"; }
- (void)setSpeaker:(NSString *)value {
    if (speaker != value) { [speaker release]; speaker = [value copy]; }
}
- (NSString *)text { return text ?: @""; }
- (void)setText:(NSString *)value {
    if (text != value) { [text release]; text = [value copy]; }
}

- (NSString *)formattedTimestamp {
    return LRFormatTimestamp(startSeconds);
}

- (NSString *)formattedRowText {
    return [NSString stringWithFormat:@"%@ · [%@] %@",
            [self formattedTimestamp], [self speaker], [self text]];
}

- (NSString *)formattedMCPText {
    return [NSString stringWithFormat:@"[%@] [%@] %@",
            [self formattedTimestamp], [self speaker], [self text]];
}

- (NSString *)formattedMarkdownLine {
    return [NSString stringWithFormat:@"- **%@** · **[%@]** %@",
            [self formattedTimestamp], [self speaker], [self text]];
}

@end

// ---------------------------------------------------------------------------
// LRRecording
// ---------------------------------------------------------------------------

@implementation LRRecording

+ (instancetype)recordingFromDictionary:(NSDictionary *)dict {
    if (![dict isKindOfClass:[NSDictionary class]]) return nil;
    NSString *rid = [[dict objectForKey:@"recording_id"] isKindOfClass:[NSString class]]
        ? lrTrim([dict objectForKey:@"recording_id"]) : @"";
    if (![rid length]) return nil;

    LRRecording *rec = [[[self alloc] init] autorelease];
    [rec setRecordingId:rid];
    NSString *ttl = [[dict objectForKey:@"title"] isKindOfClass:[NSString class]]
        ? lrTrim([dict objectForKey:@"title"]) : @"Voice Note";
    [rec setTitle:([ttl length] ? ttl : @"Voice Note")];

    NSTimeInterval created = [[dict objectForKey:@"created_at"] respondsToSelector:@selector(doubleValue)]
        ? [[dict objectForKey:@"created_at"] doubleValue]
        : [[NSDate date] timeIntervalSince1970];
    [rec setCreatedAt:created];

    NSString *iso = [[dict objectForKey:@"created_iso"] isKindOfClass:[NSString class]]
        ? [dict objectForKey:@"created_iso"] : lrISO8601FromEpoch(created);
    [rec setCreatedISO:iso];

    double dur = [[dict objectForKey:@"duration_seconds"] respondsToSelector:@selector(doubleValue)]
        ? [[dict objectForKey:@"duration_seconds"] doubleValue] : 0.0;
    [rec setDurationSeconds:MAX(0.0, dur)];

    NSString *srcStr = [[dict objectForKey:@"source"] isKindOfClass:[NSString class]]
        ? [dict objectForKey:@"source"] : @"microphone";
    [rec setSource:LRCaptureSourceFromString(srcStr)];

    if ([[dict objectForKey:@"audio_filename"] isKindOfClass:[NSString class]]) {
        [rec setAudioFilename:[dict objectForKey:@"audio_filename"]];
    }
    if ([[dict objectForKey:@"mic_filename"] isKindOfClass:[NSString class]]) {
        [rec setMicFilename:[dict objectForKey:@"mic_filename"]];
    }
    if ([[dict objectForKey:@"system_filename"] isKindOfClass:[NSString class]]) {
        [rec setSystemFilename:[dict objectForKey:@"system_filename"]];
    }
    NSString *st = [[dict objectForKey:@"transcription_status"] isKindOfClass:[NSString class]]
        ? [dict objectForKey:@"transcription_status"] : @"completed";
    [rec setTranscriptionStatus:st];

    NSString *eng = [[dict objectForKey:@"engine_label"] isKindOfClass:[NSString class]]
        ? [dict objectForKey:@"engine_label"] : @"";
    [rec setEngineLabel:eng];

    if ([[dict objectForKey:@"waveform_peaks"] isKindOfClass:[NSArray class]]) {
        NSMutableArray *pks = [NSMutableArray array];
        for (id num in [dict objectForKey:@"waveform_peaks"]) {
            if ([num respondsToSelector:@selector(doubleValue)]) {
                double v = MIN(1.0, MAX(0.0, [num doubleValue]));
                [pks addObject:[NSNumber numberWithDouble:v]];
            }
        }
        [rec setWaveformPeaks:pks];
    }

    NSMutableArray *segs = [NSMutableArray array];
    id rawSegs = [dict objectForKey:@"segments"];
    if ([rawSegs isKindOfClass:[NSArray class]]) {
        NSUInteger idx = 0;
        for (id item in rawSegs) {
            LRTranscriptSegment *seg = [LRTranscriptSegment segmentFromDictionary:item fallbackIndex:idx++];
            if (seg && [[seg text] length]) {
                [segs addObject:seg];
            }
        }
    }
    [rec setSegments:segs];
    return rec;
}

- (id)copyWithZone:(NSZone *)zone {
    LRRecording *copy = [[LRRecording allocWithZone:zone] init];
    [copy setRecordingId:recordingId];
    [copy setTitle:title];
    [copy setCreatedAt:createdAt];
    [copy setCreatedISO:createdISO];
    [copy setDurationSeconds:durationSeconds];
    [copy setSource:source];
    [copy setAudioFilename:audioFilename];
    [copy setMicFilename:micFilename];
    [copy setSystemFilename:systemFilename];
    [copy setTranscriptionStatus:transcriptionStatus];
    [copy setEngineLabel:engineLabel];
    [copy setWaveformPeaks:waveformPeaks];
    if (segments) {
        NSMutableArray *segCopies = [NSMutableArray arrayWithCapacity:[segments count]];
        for (LRTranscriptSegment *s in segments) {
            [segCopies addObject:[[s copy] autorelease]];
        }
        [copy setSegments:segCopies];
    }
    return copy;
}

- (void)dealloc {
    [recordingId release];
    [title release];
    [createdISO release];
    [audioFilename release];
    [micFilename release];
    [systemFilename release];
    [transcriptionStatus release];
    [engineLabel release];
    [waveformPeaks release];
    [segments release];
    [super dealloc];
}

- (NSDictionary *)dictionaryRepresentation {
    NSMutableArray *segDicts = [NSMutableArray arrayWithCapacity:[segments count]];
    for (LRTranscriptSegment *seg in segments) {
        [segDicts addObject:[seg dictionaryRepresentation]];
    }
    NSMutableDictionary *d = [NSMutableDictionary dictionaryWithObjectsAndKeys:
        (recordingId ?: @""), @"recording_id",
        (title ?: @"Voice Note"), @"title",
        [NSNumber numberWithDouble:round(createdAt * 100.0) / 100.0], @"created_at",
        (createdISO ?: lrISO8601FromEpoch(createdAt)), @"created_iso",
        [NSNumber numberWithDouble:round(durationSeconds * 100.0) / 100.0], @"duration_seconds",
        [self formattedDuration], @"formatted_duration",
        LRCaptureSourceKey(source), @"source",
        LRCaptureSourceDisplayLabel(source), @"source_label",
        (transcriptionStatus ?: @"completed"), @"transcription_status",
        (engineLabel ?: @""), @"engine_label",
        (waveformPeaks ?: [NSArray array]), @"waveform_peaks",
        segDicts, @"segments",
        nil];
    if ([audioFilename length]) [d setObject:audioFilename forKey:@"audio_filename"];
    if ([micFilename length]) [d setObject:micFilename forKey:@"mic_filename"];
    if ([systemFilename length]) [d setObject:systemFilename forKey:@"system_filename"];
    return d;
}

- (NSDictionary *)mcpSummaryDictionary {
    NSString *preview = @"";
    if ([segments count] > 0) {
        LRTranscriptSegment *first = [segments objectAtIndex:0];
        preview = [first formattedMCPText];
        if ([preview length] > 180) {
            preview = [[preview substringToIndex:179] stringByAppendingString:@"…"];
        }
    }
    NSMutableSet *speakers = [NSMutableSet set];
    for (LRTranscriptSegment *seg in segments) {
        if ([[seg speaker] length]) [speakers addObject:[seg speaker]];
    }
    NSArray *sortedSpeakers = [[speakers allObjects] sortedArrayUsingSelector:@selector(compare:)];
    return [NSDictionary dictionaryWithObjectsAndKeys:
        (recordingId ?: @""), @"recording_id",
        (title ?: @"Voice Note"), @"title",
        [NSNumber numberWithDouble:round(createdAt * 100.0) / 100.0], @"created_at",
        (createdISO ?: lrISO8601FromEpoch(createdAt)), @"created_iso",
        [NSNumber numberWithDouble:round(durationSeconds * 100.0) / 100.0], @"duration_seconds",
        [self formattedDuration], @"formatted_duration",
        LRCaptureSourceKey(source), @"source",
        LRCaptureSourceDisplayLabel(source), @"source_label",
        (transcriptionStatus ?: @"completed"), @"transcription_status",
        [NSNumber numberWithUnsignedInteger:[segments count]], @"segment_count",
        sortedSpeakers, @"speakers",
        preview, @"excerpt",
        nil];
}

- (NSString *)recordingId { return recordingId ?: @""; }
- (void)setRecordingId:(NSString *)value {
    if (recordingId != value) { [recordingId release]; recordingId = [value copy]; }
}
- (NSString *)title { return [title length] ? title : @"Voice Note"; }
- (void)setTitle:(NSString *)value {
    if (title != value) { [title release]; title = [value copy]; }
}
- (NSTimeInterval)createdAt { return createdAt; }
- (void)setCreatedAt:(NSTimeInterval)value { createdAt = value; }
- (NSString *)createdISO { return [createdISO length] ? createdISO : lrISO8601FromEpoch(createdAt); }
- (void)setCreatedISO:(NSString *)value {
    if (createdISO != value) { [createdISO release]; createdISO = [value copy]; }
}
- (double)durationSeconds { return durationSeconds; }
- (void)setDurationSeconds:(double)value { durationSeconds = MAX(0.0, value); }
- (LRCaptureSource)source { return source; }
- (void)setSource:(LRCaptureSource)value { source = value; }
- (NSString *)audioFilename { return audioFilename; }
- (void)setAudioFilename:(NSString *)value {
    if (audioFilename != value) { [audioFilename release]; audioFilename = [value copy]; }
}
- (NSString *)micFilename { return micFilename; }
- (void)setMicFilename:(NSString *)value {
    if (micFilename != value) { [micFilename release]; micFilename = [value copy]; }
}
- (NSString *)systemFilename { return systemFilename; }
- (void)setSystemFilename:(NSString *)value {
    if (systemFilename != value) { [systemFilename release]; systemFilename = [value copy]; }
}
- (NSString *)transcriptionStatus { return [transcriptionStatus length] ? transcriptionStatus : @"completed"; }
- (void)setTranscriptionStatus:(NSString *)value {
    if (transcriptionStatus != value) { [transcriptionStatus release]; transcriptionStatus = [value copy]; }
}
- (NSString *)engineLabel { return engineLabel ?: @""; }
- (void)setEngineLabel:(NSString *)value {
    if (engineLabel != value) { [engineLabel release]; engineLabel = [value copy]; }
}
- (NSArray *)waveformPeaks { return waveformPeaks ?: [NSArray array]; }
- (void)setWaveformPeaks:(NSArray *)value {
    if (waveformPeaks != value) { [waveformPeaks release]; waveformPeaks = [value copy]; }
}
- (NSArray *)segments { return segments ?: [NSArray array]; }
- (void)setSegments:(NSArray *)value {
    if (segments != value) { [segments release]; segments = [value copy]; }
}

- (NSString *)formattedDuration {
    return LRFormatTimestamp(durationSeconds);
}

- (NSString *)formattedDateShort {
    return lrShortLocalDateFromEpoch(createdAt);
}

- (NSString *)subtitleSummary {
    NSString *srcShort = (source == LRSourceMeetingDual) ? @"Meeting"
        : (source == LRSourceSystemAudio ? @"System" : @"Mic");
    return [NSString stringWithFormat:@"%@ · %@ · %@",
            [self formattedDuration], srcShort, [self formattedDateShort]];
}

static NSArray *lrQueryTokens(NSString *query) {
    NSString *q = [lrTrim(query) lowercaseString];
    if (![q length]) return [NSArray array];
    NSArray *raw = [q componentsSeparatedByCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    NSMutableArray *tokens = [NSMutableArray arrayWithCapacity:[raw count]];
    for (NSString *t in raw) {
        if ([t length]) [tokens addObject:t];
    }
    return tokens;
}

- (BOOL)matchesSearchQuery:(NSString *)query {
    NSArray *tokens = lrQueryTokens(query);
    if (![tokens count]) return YES;

    NSString *titleLow = [[self title] lowercaseString];
    NSString *srcLow = [LRCaptureSourceDisplayLabel(source) lowercaseString];
    NSString *idLow = [[self recordingId] lowercaseString];

    for (NSString *tok in tokens) {
        BOOL hit = ([titleLow rangeOfString:tok].location != NSNotFound)
                || ([srcLow rangeOfString:tok].location != NSNotFound)
                || ([idLow rangeOfString:tok].location != NSNotFound);
        if (!hit) {
            for (LRTranscriptSegment *seg in segments) {
                NSString *rowLow = [[seg formattedRowText] lowercaseString];
                if ([rowLow rangeOfString:tok].location != NSNotFound) {
                    hit = YES;
                    break;
                }
            }
        }
        if (!hit) return NO;
    }
    return YES;
}

- (NSIndexSet *)matchingSegmentIndicesForQuery:(NSString *)query {
    NSMutableIndexSet *set = [NSMutableIndexSet indexSet];
    NSArray *tokens = lrQueryTokens(query);
    if (![tokens count]) return set;
    NSUInteger count = [segments count];
    for (NSUInteger i = 0; i < count; i++) {
        LRTranscriptSegment *seg = [segments objectAtIndex:i];
        NSString *rowLow = [[seg formattedRowText] lowercaseString];
        for (NSString *tok in tokens) {
            if ([rowLow rangeOfString:tok].location != NSNotFound) {
                [set addIndex:i];
                break;
            }
        }
    }
    return set;
}

- (NSUInteger)segmentIndexAtSeconds:(double)seconds {
    NSUInteger count = [segments count];
    if (count == 0) return NSNotFound;
    if (!isfinite(seconds) || seconds < 0.0) seconds = 0.0;

    NSUInteger best = NSNotFound;
    for (NSUInteger i = 0; i < count; i++) {
        LRTranscriptSegment *seg = [segments objectAtIndex:i];
        if (seconds + 0.05 >= [seg startSeconds]) {
            best = i;
        } else {
            break;
        }
    }
    return (best == NSNotFound) ? 0 : best;
}

- (NSString *)plainTranscriptText {
    return [self plainTranscriptTextWithLimit:NSUIntegerMax];
}

- (NSString *)plainTranscriptTextWithLimit:(NSUInteger)limit {
    NSMutableString *text = [NSMutableString string];
    for (LRTranscriptSegment *seg in segments) {
        NSString *line = [seg formattedRowText];
        if ([text length]) [text appendString:@"\n"];
        if ([text length] > limit || [line length] > limit - [text length]) return nil;
        [text appendString:line];
    }
    return text;
}

- (NSString *)mcpBoundedTranscriptWithMaxBytes:(NSUInteger)maxBytes truncated:(BOOL *)outTruncated {
    if (maxBytes == 0) maxBytes = 65536;
    if (outTruncated) *outTruncated = NO;
    if (![segments count]) return @"";

    NSMutableString *acc = [NSMutableString string];
    NSUInteger usedBytes = 0;
    BOOL first = YES;

    for (LRTranscriptSegment *seg in segments) {
        NSString *line = [seg formattedMCPText];
        NSString *piece = first ? line : [@"\n" stringByAppendingString:line];
        NSData *utf8 = [piece dataUsingEncoding:NSUTF8StringEncoding];
        if (usedBytes + [utf8 length] > maxBytes) {
            if (outTruncated) *outTruncated = YES;
            // Fit partial first line safely on UTF-8 character boundaries if nothing added yet
            if (first && maxBytes > 16) {
                NSUInteger limit = MIN([line length], maxBytes / 4);
                while (limit < [line length]) {
                    NSString *cand = [[line substringToIndex:limit + 1] stringByAppendingString:@"…"];
                    if ([[cand dataUsingEncoding:NSUTF8StringEncoding] length] > maxBytes) break;
                    limit++;
                }
                [acc appendString:[[line substringToIndex:limit] stringByAppendingString:@"…"]];
            }
            break;
        }
        [acc appendString:piece];
        usedBytes += [utf8 length];
        first = NO;
    }
    return acc;
}

- (NSString *)markdownDocument {
    NSMutableString *md = [NSMutableString string];
    [md appendFormat:@"# %@\n\n", [self title]];
    [md appendFormat:@"- **Date:** %@\n", [self createdISO]];
    [md appendFormat:@"- **Duration:** %@\n", [self formattedDuration]];
    [md appendFormat:@"- **Source:** %@\n\n", LRCaptureSourceDisplayLabel(source)];
    [md appendString:@"## Transcript\n\n"];
    if (![segments count]) {
        [md appendString:@"_No transcript segments available._\n"];
    } else {
        for (LRTranscriptSegment *seg in segments) {
            [md appendFormat:@"%@\n", [seg formattedMarkdownLine]];
        }
    }
    return md;
}

@end

// ---------------------------------------------------------------------------
// LRStore
// ---------------------------------------------------------------------------

@implementation LRStore

- (instancetype)initWithDataDirectory:(NSString *)dirPath {
    if ((self = [super init])) {
        NSString *resolved = [dirPath length] ? [dirPath stringByExpandingTildeInPath] : LRDefaultDataDirectory();
        dataDirectory = [resolved copy];
        recordingsDirectory = [[dataDirectory stringByAppendingPathComponent:@"recordings"] copy];
        indexPath = [[dataDirectory stringByAppendingPathComponent:@"index.json"] copy];
        recordings = [[NSMutableArray alloc] init];

        LREnsureDirectory0700(dataDirectory, NULL);
        LREnsureDirectory0700(recordingsDirectory, NULL);
        [self reload];
    }
    return self;
}

- (void)dealloc {
    [dataDirectory release];
    [recordingsDirectory release];
    [indexPath release];
    [recordings release];
    [super dealloc];
}

- (NSString *)dataDirectory { return dataDirectory; }
- (NSString *)recordingsDirectory { return recordingsDirectory; }
- (NSString *)indexPath { return indexPath; }

static NSInteger lrCompareRecordingsNewestFirst(id a, id b, void *ctx) {
    (void)ctx;
    NSTimeInterval ta = [(LRRecording *)a createdAt];
    NSTimeInterval tb = [(LRRecording *)b createdAt];
    if (ta > tb) return NSOrderedAscending;
    if (ta < tb) return NSOrderedDescending;
    return [[(LRRecording *)a recordingId] compare:[(LRRecording *)b recordingId]];
}

- (void)sortRecordingsLocked {
    [recordings sortUsingFunction:lrCompareRecordingsNewestFirst context:NULL];
}

- (BOOL)reload {
    [recordings removeAllObjects];
    NSFileManager *fm = [NSFileManager defaultManager];
    NSDictionary *rootDict = nil;

    if ([fm fileExistsAtPath:indexPath]) {
        NSData *raw = [NSData dataWithContentsOfFile:indexPath];
        if ([raw length]) {
            id obj = [NSJSONSerialization JSONObjectWithData:raw options:0 error:NULL];
            if ([obj isKindOfClass:[NSDictionary class]]) {
                rootDict = obj;
            } else if ([obj isKindOfClass:[NSArray class]]) {
                rootDict = [NSDictionary dictionaryWithObject:obj forKey:@"recordings"];
            }
        }
        if (!rootDict && [raw length]) {
            // The next save would write over it, so set it aside first.
            NSString *aside = [indexPath stringByAppendingFormat:@".damaged-%ld", (long)time(NULL)];
            NSLog(@"Recorder: %@ cannot be read, kept as %@", indexPath, aside);
            (void)rename([indexPath fileSystemRepresentation], [aside fileSystemRepresentation]);
        }
    } else {
        NSString *plistFallback = [dataDirectory stringByAppendingPathComponent:@"Library.plist"];
        if ([fm fileExistsAtPath:plistFallback]) {
            NSDictionary *pl = [NSDictionary dictionaryWithContentsOfFile:plistFallback];
            if ([pl isKindOfClass:[NSDictionary class]]) rootDict = pl;
        }
    }

    id list = [rootDict objectForKey:@"recordings"];
    if ([list isKindOfClass:[NSArray class]]) {
        for (id item in list) {
            LRRecording *rec = [LRRecording recordingFromDictionary:item];
            if (rec) [recordings addObject:rec];
        }
    }
    [self sortRecordingsLocked];
    return rootDict != nil;
}

// Makes the header match what reached the disk. NO for a file with no sound.
static BOOL lrRepairWAV(int fd, NSUInteger *outBytes) {
    struct stat st;
    uint8_t magic[4];
    if (fstat(fd, &st) != 0 || st.st_size <= 45 || st.st_size > (off_t)0x7fffffff) return NO;
    if (pread(fd, magic, 4, 0) != 4 || memcmp(magic, "RIFF", 4) != 0) return NO;
    *outBytes = ((NSUInteger)(st.st_size - 44) / 2) * 2;
    return lrPatchWAVHeader(fd, *outBytes);
}

- (NSUInteger)recoverUnsavedRecordings {
    NSFileManager *fm = [NSFileManager defaultManager];
    NSMutableSet *known = [NSMutableSet set];
    for (LRRecording *rec in recordings) {
        [known addObject:[rec recordingId]];
    }
    NSMutableSet *found = [NSMutableSet set];
    for (NSString *name in [fm contentsOfDirectoryAtPath:recordingsDirectory error:NULL]) {
        if (![name hasPrefix:@"rec-"] || ![name hasSuffix:@".wav"]) continue;
        NSString *rid = [name stringByDeletingPathExtension];
        if ([rid hasSuffix:@"_mic"] || [rid hasSuffix:@"_sys"]) rid = [rid substringToIndex:[rid length] - 4];
        if (![known containsObject:rid]) [found addObject:rid];
    }

    NSUInteger count = 0;
    for (NSString *rid in found) {
        NSArray *names = [NSArray arrayWithObjects:
            [rid stringByAppendingString:@".wav"],
            [rid stringByAppendingString:@"_mic.wav"],
            [rid stringByAppendingString:@"_sys.wav"], nil];
        NSString *longest = nil;
        NSUInteger longestBytes = 0;
        BOOL busy = NO;
        time_t when = 0;
        for (NSString *name in names) {
            NSString *path = [recordingsDirectory stringByAppendingPathComponent:name];
            int fd = open([path fileSystemRepresentation], O_RDWR | O_CLOEXEC);
            if (fd < 0) continue;
            NSUInteger bytes = 0;
            struct stat st;
            if (flock(fd, LOCK_EX | LOCK_NB) != 0) busy = YES;
            else if (lrRepairWAV(fd, &bytes) && bytes > longestBytes) {
                longest = name;
                longestBytes = bytes;
                if (fstat(fd, &st) == 0) when = st.st_mtime;
            }
            close(fd);
        }
        if (busy || !longest) continue;

        LRRecording *rec = [[[LRRecording alloc] init] autorelease];
        [rec setRecordingId:rid];
        [rec setCreatedAt:(NSTimeInterval)when];
        [rec setCreatedISO:lrISO8601FromEpoch(when)];
        [rec setTitle:[NSString stringWithFormat:@"Recovered · %@", lrShortLocalDateFromEpoch(when)]];
        [rec setDurationSeconds:(double)longestBytes / (2.0 * LRSampleRate)];
        [rec setAudioFilename:longest];
        NSString *mic = [names objectAtIndex:1], *sys = [names objectAtIndex:2];
        BOOL hasMic = [fm fileExistsAtPath:[recordingsDirectory stringByAppendingPathComponent:mic]];
        BOOL hasSys = [fm fileExistsAtPath:[recordingsDirectory stringByAppendingPathComponent:sys]];
        if (hasMic) [rec setMicFilename:mic];
        if (hasSys) [rec setSystemFilename:sys];
        [rec setSource:(hasMic || hasSys) ? LRSourceMeetingDual : LRSourceMicrophone];
        [rec setTranscriptionStatus:@"canceled"];
        [self addOrUpdateRecording:rec];
        count++;
    }
    if (count) [self save:NULL];
    return count;
}

- (BOOL)save:(NSError **)outError {
    LREnsureDirectory0700(dataDirectory, outError);
    LREnsureDirectory0700(recordingsDirectory, outError);

    NSMutableArray *items = [NSMutableArray arrayWithCapacity:[recordings count]];
    for (LRRecording *rec in recordings) {
        [items addObject:[rec dictionaryRepresentation]];
    }
    NSDictionary *payload = [NSDictionary dictionaryWithObjectsAndKeys:
        [NSNumber numberWithInt:1], @"version",
        items, @"recordings",
        nil];
    NSData *json = [NSJSONSerialization dataWithJSONObject:payload
                                                   options:NSJSONWritingPrettyPrinted
                                                     error:outError];
    if (!json) return NO;
    NSMutableData *withNewline = [NSMutableData dataWithData:json];
    [withNewline appendBytes:"\n" length:1];
    return LRWriteDataAtomically0600(indexPath, withNewline, outError);
}

- (void)seedDemoRecordingsIfNeeded:(BOOL)forceDemo {
    if ([recordings count] > 0) return;
    NSFileManager *fm = [NSFileManager defaultManager];
    if (!forceDemo && [fm fileExistsAtPath:indexPath]) return;

    const char *demoEnv = getenv("LUMEN_RECORDER_DEMO");
    const char *noDemoEnv = getenv("LUMEN_RECORDER_NO_DEMO");
    const char *testEnv = getenv("LUMEN_RECORDER_TEST");
    const char *personalEnv = getenv("LUMEN_PERSONAL");

    if (noDemoEnv && strcmp(noDemoEnv, "1") == 0) return;
    BOOL shouldSeed = forceDemo
        || (demoEnv && strcmp(demoEnv, "1") == 0)
        || ((!personalEnv || !personalEnv[0] || strcmp(personalEnv, "0") == 0)
            && (!testEnv || strcmp(testEnv, "1") != 0));
    if (!shouldSeed) return;

    NSTimeInterval now = [[NSDate date] timeIntervalSince1970];

    // Sample 1: Dual-Channel Meeting (Mic + System)
    LRRecording *meeting = [[[LRRecording alloc] init] autorelease];
    [meeting setRecordingId:@"demo-meeting-wayland-sync"];
    [meeting setTitle:@"Design Review · Wayland Tiling & Recorder"];
    [meeting setCreatedAt:(now - 1800.0)];
    [meeting setCreatedISO:lrISO8601FromEpoch(now - 1800.0)];
    [meeting setDurationSeconds:32.0];
    [meeting setSource:LRSourceMeetingDual];
    [meeting setAudioFilename:@"demo-meeting-wayland-sync.wav"];
    [meeting setTranscriptionStatus:@"completed"];
    [meeting setEngineLabel:@"whisper.cpp (Vulkan)"];

    NSArray *meetingPeaks = nil;
    LRWriteSyntheticWAV0600([self audioPathForRecording:meeting], 32.0, 196.0, &meetingPeaks);
    [meeting setWaveformPeaks:meetingPeaks];
    [meeting setSegments:[NSArray arrayWithObjects:
        [LRTranscriptSegment segmentWithId:@"seg-1" start:0.0 end:6.2 speaker:@"You"
            text:@"Let's verify dual-channel meeting capture so local mic and system monitor stay separate."],
        [LRTranscriptSegment segmentWithId:@"seg-2" start:6.5 end:12.8 speaker:@"System"
            text:@"Agreed. Separating the PipeWire monitor track avoids cloud speaker diarization altogether."],
        [LRTranscriptSegment segmentWithId:@"seg-3" start:13.2 end:19.0 speaker:@"You"
            text:@"Clicking any timestamped row scrubs playback straight to that moment in zero milliseconds."],
        [LRTranscriptSegment segmentWithId:@"seg-4" start:19.4 end:25.8 speaker:@"System"
            text:@"And closing the window mid-recording keeps the job controllable in Live Activities."],
        [LRTranscriptSegment segmentWithId:@"seg-5" start:26.2 end:31.8 speaker:@"You"
            text:@"Great — let's stage the summary in Assistant without auto-sending so the user stays in control."],
        nil]];

    // Sample 2: Personal Voice Memo (Microphone)
    LRRecording *memo = [[[LRRecording alloc] init] autorelease];
    [memo setRecordingId:@"demo-memo-release-notes"];
    [memo setTitle:@"Voice Memo · Release Packaging Notes"];
    [memo setCreatedAt:(now - 7200.0)];
    [memo setCreatedISO:lrISO8601FromEpoch(now - 7200.0)];
    [memo setDurationSeconds:18.0];
    [memo setSource:LRSourceMicrophone];
    [memo setAudioFilename:@"demo-memo-release-notes.wav"];
    [memo setTranscriptionStatus:@"completed"];
    [memo setEngineLabel:@"whisper.cpp (Vulkan)"];

    NSArray *memoPeaks = nil;
    LRWriteSyntheticWAV0600([self audioPathForRecording:memo], 18.0, 246.94, &memoPeaks);
    [memo setWaveformPeaks:memoPeaks];
    [memo setSegments:[NSArray arrayWithObjects:
        [LRTranscriptSegment segmentWithId:@"seg-1" start:0.0 end:5.8 speaker:@"You"
            text:@"Remember to verify 0700 directory permissions and 0600 audio files under LumenRecorder."],
        [LRTranscriptSegment segmentWithId:@"seg-2" start:6.1 end:12.0 speaker:@"You"
            text:@"Check that recorder_start_recording requires Tier 3 approval in Safe Mode."],
        [LRTranscriptSegment segmentWithId:@"seg-3" start:12.3 end:17.8 speaker:@"You"
            text:@"Export Markdown drafts cleanly to Editor with one click."],
        nil]];

    [recordings addObject:meeting];
    [recordings addObject:memo];
    [self sortRecordingsLocked];
    [self save:NULL];
}

- (NSArray *)allRecordings {
    return [[recordings copy] autorelease];
}

- (NSArray *)recordingsMatchingQuery:(NSString *)query {
    NSString *trimmed = lrTrim(query);
    if (![trimmed length]) return [self allRecordings];
    NSMutableArray *matched = [NSMutableArray array];
    for (LRRecording *rec in recordings) {
        if ([rec matchesSearchQuery:trimmed]) {
            [matched addObject:rec];
        }
    }
    return matched;
}

- (LRRecording *)recordingForId:(NSString *)recId {
    NSString *clean = lrTrim(recId);
    if (![clean length]) return nil;
    for (LRRecording *rec in recordings) {
        if ([[rec recordingId] isEqualToString:clean]) return rec;
    }
    return nil;
}

- (LRRecording *)resolveRecordingByIdOrQuery:(NSString *)idOrQuery {
    NSString *q = lrTrim(idOrQuery);
    if (![q length]) return nil;
    LRRecording *exact = [self recordingForId:q];
    if (exact) return exact;

    NSString *qLow = [q lowercaseString];
    for (LRRecording *rec in recordings) {
        if ([[[rec title] lowercaseString] isEqualToString:qLow]) return rec;
    }
    for (LRRecording *rec in recordings) {
        if ([[[rec title] lowercaseString] hasPrefix:qLow]) return rec;
    }
    NSArray *matches = [self recordingsMatchingQuery:q];
    return [matches count] ? [matches objectAtIndex:0] : nil;
}

- (void)addOrUpdateRecording:(LRRecording *)recording {
    if (!recording || ![[recording recordingId] length]) return;
    NSUInteger count = [recordings count];
    for (NSUInteger i = 0; i < count; i++) {
        LRRecording *existing = [recordings objectAtIndex:i];
        if ([[existing recordingId] isEqualToString:[recording recordingId]]) {
            [recordings replaceObjectAtIndex:i withObject:recording];
            [self sortRecordingsLocked];
            return;
        }
    }
    [recordings addObject:recording];
    [self sortRecordingsLocked];
}

- (BOOL)renameRecordingWithId:(NSString *)recId title:(NSString *)newTitle {
    LRRecording *rec = [self recordingForId:recId];
    NSString *clean = lrStripControlChars(newTitle);
    if (!rec || ![clean length]) return NO;
    [rec setTitle:clean];
    return [self save:NULL];
}

- (BOOL)deleteRecordingWithId:(NSString *)recId {
    LRRecording *rec = [self recordingForId:recId];
    if (!rec) return NO;
    NSArray *files = [NSArray arrayWithObjects:
        ([self audioPathForRecording:rec] ?: @""),
        ([self micTrackPathForRecording:rec] ?: @""),
        ([self systemTrackPathForRecording:rec] ?: @""),
        nil];
    for (NSString *p in files) {
        if ([p length]) unlink([p fileSystemRepresentation]);
    }
    [recordings removeObject:rec];
    return [self save:NULL];
}

static NSString *lrSafeBasename(NSString *filename) {
    NSString *base = [[filename lastPathComponent] stringByTrimmingCharactersInSet:
                      [NSCharacterSet whitespaceAndNewlineCharacterSet]];
    if (![base length] || [base isEqualToString:@"."] || [base isEqualToString:@".."]) return nil;
    return base;
}

- (NSString *)audioPathForRecording:(LRRecording *)recording {
    NSString *base = lrSafeBasename([recording audioFilename]);
    if (!base) return nil;
    return [recordingsDirectory stringByAppendingPathComponent:base];
}

- (NSString *)micTrackPathForRecording:(LRRecording *)recording {
    NSString *base = lrSafeBasename([recording micFilename]);
    if (!base) return nil;
    return [recordingsDirectory stringByAppendingPathComponent:base];
}

- (NSString *)systemTrackPathForRecording:(LRRecording *)recording {
    NSString *base = lrSafeBasename([recording systemFilename]);
    if (!base) return nil;
    return [recordingsDirectory stringByAppendingPathComponent:base];
}

- (NSString *)writeScratchMarkdownForRecording:(LRRecording *)recording error:(NSError **)outError {
    if (!recording) return nil;
    const char *xdgState = getenv("XDG_STATE_HOME");
    NSString *stateRoot = (xdgState && xdgState[0])
        ? [NSString stringWithUTF8String:xdgState]
        : [NSHomeDirectory() stringByAppendingPathComponent:@".local/state"];
    NSString *draftsDir = [stateRoot stringByAppendingPathComponent:@"lumenstep/drafts"];
    if (!LREnsureDirectory0700(draftsDir, outError)) {
        draftsDir = [dataDirectory stringByAppendingPathComponent:@"drafts"];
        if (!LREnsureDirectory0700(draftsDir, outError)) return nil;
    }

    NSMutableString *slug = [NSMutableString string];
    NSString *rawTitle = [recording title];
    for (NSUInteger i = 0; i < [rawTitle length] && [slug length] < 40; i++) {
        unichar c = [rawTitle characterAtIndex:i];
        if ((c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') || (c >= '0' && c <= '9')) {
            [slug appendFormat:@"%c", tolower((unsigned char)c)];
        } else if ([slug length] > 0 && [slug characterAtIndex:[slug length] - 1] != '-') {
            [slug appendString:@"-"];
        }
    }
    while ([slug hasSuffix:@"-"]) {
        [slug deleteCharactersInRange:NSMakeRange([slug length] - 1, 1)];
    }
    if (![slug length]) [slug appendString:@"transcript"];

    NSString *filename = [NSString stringWithFormat:@"%@-%@.md", slug, [recording recordingId]];
    NSString *dest = [draftsDir stringByAppendingPathComponent:filename];
    NSData *utf8 = [[recording markdownDocument] dataUsingEncoding:NSUTF8StringEncoding];
    if (!LRWriteDataAtomically0600(dest, utf8, outError)) return nil;
    return dest;
}

@end

// ---------------------------------------------------------------------------
// Whisper Output Parsing & Dual-Channel Merging
// ---------------------------------------------------------------------------

static BOOL lrIsNoiseHallucination(NSString *text) {
    NSString *clean = [lrTrim(text) lowercaseString];
    if (![clean length]) return YES;
    NSArray *noiseTokens = [NSArray arrayWithObjects:
        @"[blank_audio]", @"(blank_audio)", @"[silence]", @"(silence)",
        @"[inaudible]", @"(inaudible)", @"[music]", @"(music)",
        @"[applause]", @"[noise]", @"(noise)", nil];
    for (NSString *tok in noiseTokens) {
        if ([clean isEqualToString:tok]) return YES;
    }
    return NO;
}

// An English-only model marks speech in another language instead of writing it,
// as "[speaking foreign language]", "(speaking in Spanish)" and the like.
BOOL LRIsOtherLanguageMarker(NSString *text) {
    NSString *clean = [lrTrim(text) lowercaseString];
    if ([clean length] < 3) return NO;
    unichar first = [clean characterAtIndex:0], last = [clean characterAtIndex:[clean length] - 1];
    if (!((first == '[' && last == ']') || (first == '(' && last == ')'))) return NO;
    NSString *inside = lrTrim([clean substringWithRange:NSMakeRange(1, [clean length] - 2)]);
    return [inside rangeOfString:@"foreign"].location != NSNotFound ||
           [inside rangeOfString:@"language"].location != NSNotFound ||
           [inside hasPrefix:@"speaking "] || [inside hasPrefix:@"speaks "];
}

NSArray *LRParseWhisperTimestampedOutput(NSString *rawOutput, NSString *speaker) {
    if (![rawOutput isKindOfClass:[NSString class]] || ![rawOutput length]) {
        return [NSArray array];
    }
    NSString *spk = [lrTrim(speaker) length] ? lrTrim(speaker) : @"You";
    NSMutableArray *out = [NSMutableArray array];
    NSArray *lines = [rawOutput componentsSeparatedByCharactersInSet:[NSCharacterSet newlineCharacterSet]];
    NSUInteger idx = 1;

    for (NSString *rawLine in lines) {
        NSString *line = lrTrim(rawLine);
        if (![line hasPrefix:@"["]) continue;
        NSRange closeBracket = [line rangeOfString:@"]"];
        NSRange arrow = [line rangeOfString:@"-->"];
        if (closeBracket.location == NSNotFound || arrow.location == NSNotFound ||
            arrow.location > closeBracket.location) {
            continue;
        }
        NSString *startPart = [line substringWithRange:NSMakeRange(1, arrow.location - 1)];
        NSUInteger endStart = arrow.location + arrow.length;
        NSString *endPart = [line substringWithRange:NSMakeRange(endStart, closeBracket.location - endStart)];
        NSString *body = lrStripControlChars([line substringFromIndex:closeBracket.location + 1]);
        if (lrIsNoiseHallucination(body) || LRIsOtherLanguageMarker(body)) continue;

        double st = LRParseTimestampString(startPart);
        double en = MAX(st + 0.2, LRParseTimestampString(endPart));
        LRTranscriptSegment *seg = [LRTranscriptSegment
            segmentWithId:[NSString stringWithFormat:@"seg-%lu", (unsigned long)idx++]
                    start:st
                      end:en
                  speaker:spk
                     text:body];
        [out addObject:seg];
    }
    return out;
}

NSArray *LRParseWhisperJSONOutput(NSData *jsonData, NSString *speaker) {
    if (![jsonData length]) return [NSArray array];
    id obj = [NSJSONSerialization JSONObjectWithData:jsonData options:0 error:NULL];
    if (![obj isKindOfClass:[NSDictionary class]]) return [NSArray array];
    id arr = [(NSDictionary *)obj objectForKey:@"transcription"];
    if (![arr isKindOfClass:[NSArray class]]) return [NSArray array];

    NSString *spk = [lrTrim(speaker) length] ? lrTrim(speaker) : @"You";
    NSMutableArray *out = [NSMutableArray array];
    NSUInteger idx = 1;
    for (id item in arr) {
        if (![item isKindOfClass:[NSDictionary class]]) continue;
        NSString *body = lrStripControlChars([item objectForKey:@"text"]);
        if (lrIsNoiseHallucination(body)) continue;
        NSDictionary *offsets = [[item objectForKey:@"offsets"] isKindOfClass:[NSDictionary class]]
            ? [item objectForKey:@"offsets"] : nil;
        double st = [[offsets objectForKey:@"from"] respondsToSelector:@selector(doubleValue)]
            ? [[offsets objectForKey:@"from"] doubleValue] / 1000.0 : 0.0;
        double en = [[offsets objectForKey:@"to"] respondsToSelector:@selector(doubleValue)]
            ? [[offsets objectForKey:@"to"] doubleValue] / 1000.0 : (st + 2.0);
        [out addObject:[LRTranscriptSegment
            segmentWithId:[NSString stringWithFormat:@"seg-%lu", (unsigned long)idx++]
                    start:st
                      end:MAX(st + 0.2, en)
                  speaker:spk
                     text:body]];
    }
    return out;
}

static NSInteger lrCompareSegmentsChronological(id a, id b, void *ctx) {
    (void)ctx;
    LRTranscriptSegment *sa = (LRTranscriptSegment *)a;
    LRTranscriptSegment *sb = (LRTranscriptSegment *)b;
    double diff = [sa startSeconds] - [sb startSeconds];
    if (fabs(diff) > 1e-3) {
        return diff < 0.0 ? NSOrderedAscending : NSOrderedDescending;
    }
    BOOL aYou = [[sa speaker] isEqualToString:@"You"];
    BOOL bYou = [[sb speaker] isEqualToString:@"You"];
    if (aYou != bYou) return aYou ? NSOrderedAscending : NSOrderedDescending;
    double endDiff = [sa endSeconds] - [sb endSeconds];
    if (fabs(endDiff) > 1e-3) {
        return endDiff < 0.0 ? NSOrderedAscending : NSOrderedDescending;
    }
    return NSOrderedSame;
}

NSArray *LRMergeDualChannelSegments(NSArray *micSegments, NSArray *systemSegments) {
    NSMutableArray *merged = [NSMutableArray arrayWithCapacity:[micSegments count] + [systemSegments count]];
    for (LRTranscriptSegment *seg in micSegments) {
        if (![[seg text] length]) continue;
        LRTranscriptSegment *copy = [[seg copy] autorelease];
        [copy setSpeaker:@"You"];
        [merged addObject:copy];
    }
    for (LRTranscriptSegment *seg in systemSegments) {
        if (![[seg text] length]) continue;
        LRTranscriptSegment *copy = [[seg copy] autorelease];
        [copy setSpeaker:@"System"];
        [merged addObject:copy];
    }

    [merged sortUsingFunction:lrCompareSegmentsChronological context:NULL];

    NSUInteger idx = 1;
    for (LRTranscriptSegment *seg in merged) {
        [seg setSegmentId:[NSString stringWithFormat:@"seg-%lu", (unsigned long)idx++]];
    }
    return merged;
}

// ---------------------------------------------------------------------------
// LRTranscriber
// ---------------------------------------------------------------------------

static NSString *lrFindExecutableInPath(NSString *name) {
    const char *pathEnv = getenv("PATH");
    if (!pathEnv || !pathEnv[0]) return nil;
    NSFileManager *fm = [NSFileManager defaultManager];
    NSArray *dirs = [[NSString stringWithUTF8String:pathEnv] componentsSeparatedByString:@":"];
    for (NSString *d in dirs) {
        if (![d length]) continue;
        NSString *cand = [d stringByAppendingPathComponent:name];
        if ([fm isExecutableFileAtPath:cand]) return cand;
    }
    return nil;
}

static NSString *lrDefaultWhisperModelDirectory(void) {
    const char *explicitDir = getenv("LUMEN_WHISPER_DIR");
    if (explicitDir && explicitDir[0]) {
        return [[NSString stringWithUTF8String:explicitDir] stringByExpandingTildeInPath];
    }
    const char *xdgData = getenv("XDG_DATA_HOME");
    if (xdgData && xdgData[0]) {
        return [[NSString stringWithUTF8String:xdgData] stringByAppendingPathComponent:@"lumenstep/whisper"];
    }
    return [NSHomeDirectory() stringByAppendingPathComponent:@".local/share/lumenstep/whisper"];
}

static NSDictionary *lrLoadTestFixtureDictionary(void) {
    NSMutableArray *candidates = [NSMutableArray array];
    const char *explicitFixture = getenv("LUMEN_RECORDER_TEST_FIXTURE");
    if (explicitFixture && explicitFixture[0]) {
        [candidates addObject:[NSString stringWithUTF8String:explicitFixture]];
    }
    const char *lumenRun = getenv("LUMEN_RUN");
    if (lumenRun && lumenRun[0]) {
        [candidates addObject:[[NSString stringWithUTF8String:lumenRun]
            stringByAppendingPathComponent:@"lumen-recorder-test.json"]];
    }
    const char *xdgRun = getenv("XDG_RUNTIME_DIR");
    if (xdgRun && xdgRun[0]) {
        [candidates addObject:[[NSString stringWithUTF8String:xdgRun]
            stringByAppendingPathComponent:@"lumen-recorder-test.json"]];
    }
    NSFileManager *fm = [NSFileManager defaultManager];
    for (NSString *path in candidates) {
        if (![fm fileExistsAtPath:path]) continue;
        NSData *data = [NSData dataWithContentsOfFile:path];
        if (![data length]) continue;
        id parsed = [NSJSONSerialization JSONObjectWithData:data options:0 error:NULL];
        if ([parsed isKindOfClass:[NSDictionary class]]) return parsed;
    }
    return nil;
}

@implementation LRTranscriber

+ (NSDictionary *)discoverBackend {
    const char *testEnv = getenv("LUMEN_RECORDER_TEST");
    if (testEnv && strcmp(testEnv, "1") == 0) {
        NSDictionary *fixture = lrLoadTestFixtureDictionary();
        if ([[fixture objectForKey:@"simulateUnavailable"] respondsToSelector:@selector(boolValue)] &&
            [[fixture objectForKey:@"simulateUnavailable"] boolValue]) {
            return [NSDictionary dictionaryWithObjectsAndKeys:
                [NSNumber numberWithBool:NO], @"ready",
                @"unavailable", @"backend",
                @"Model required", @"label",
                nil];
        }
        NSString *lbl = [[fixture objectForKey:@"engineLabel"] isKindOfClass:[NSString class]]
            ? [fixture objectForKey:@"engineLabel"] : @"whisper.cpp (Vulkan · Test Fixture)";
        return [NSDictionary dictionaryWithObjectsAndKeys:
            [NSNumber numberWithBool:YES], @"ready",
            @"test", @"backend",
            lbl, @"label",
            nil];
    }

    NSFileManager *fm = [NSFileManager defaultManager];
    NSString *cliPath = nil;
    const char *explicitCli = getenv("LUMEN_WHISPER_CLI");
    if (explicitCli && explicitCli[0]) {
        NSString *cand = [[NSString stringWithUTF8String:explicitCli] stringByExpandingTildeInPath];
        if ([fm isExecutableFileAtPath:cand]) cliPath = cand;
    }
    if (!cliPath) {
        NSArray *bundled = [NSArray arrayWithObjects:
            @"/usr/lib/lumenstep/opt/lumen/whisper-cli",
            @"/opt/lumen/whisper-cli",
            [NSHomeDirectory() stringByAppendingPathComponent:@".local/bin/whisper-cli"],
            nil];
        for (NSString *cand in bundled) {
            if ([fm isExecutableFileAtPath:cand]) { cliPath = cand; break; }
        }
    }
    if (!cliPath) {
        cliPath = lrFindExecutableInPath(@"whisper-cli") ?: lrFindExecutableInPath(@"whisper-cpp");
    }

    NSString *modelDir = lrDefaultWhisperModelDirectory();
    NSString *modelPath = nil;
    if ([fm fileExistsAtPath:modelDir]) {
        NSArray *preferred = [NSArray arrayWithObjects:
            @"ggml-large-v3-turbo-q5_0.bin",
            @"ggml-medium.en-q8_0.bin",
            @"ggml-small.en-q8_0.bin",
            nil];
        for (NSString *fname in preferred) {
            NSString *cand = [modelDir stringByAppendingPathComponent:fname];
            NSDictionary *attrs = [fm attributesOfItemAtPath:cand error:NULL];
            if ([attrs fileSize] > 0) { modelPath = cand; break; }
        }
        if (!modelPath) {
            NSArray *entries = [fm contentsOfDirectoryAtPath:modelDir error:NULL];
            for (NSString *fname in entries) {
                if ([fname hasPrefix:@"ggml-"] && [fname hasSuffix:@".bin"]) {
                    NSString *cand = [modelDir stringByAppendingPathComponent:fname];
                    NSDictionary *attrs = [fm attributesOfItemAtPath:cand error:NULL];
                    if ([attrs fileSize] > 0) { modelPath = cand; break; }
                }
            }
        }
    }

    if ([cliPath length] && [modelPath length]) {
        BOOL hasRenderNode = [fm fileExistsAtPath:@"/dev/dri/renderD128"]
                          || [fm fileExistsAtPath:@"/dev/dri/renderD129"];
        NSString *lbl = hasRenderNode ? @"whisper.cpp (Vulkan)" : @"whisper.cpp (CPU · 6 threads)";
        // whisper.cpp names a model that knows only English "….en…".
        BOOL englishOnly = [[modelPath lastPathComponent] rangeOfString:@".en"].location != NSNotFound;
        return [NSDictionary dictionaryWithObjectsAndKeys:
            [NSNumber numberWithBool:YES], @"ready",
            @"whisper_cli", @"backend",
            lbl, @"label",
            cliPath, @"binary",
            modelPath, @"model_path",
            [NSNumber numberWithBool:hasRenderNode], @"use_gpu",
            [NSNumber numberWithBool:englishOnly], @"english_only",
            nil];
    }

    return [NSDictionary dictionaryWithObjectsAndKeys:
        [NSNumber numberWithBool:NO], @"ready",
        @"unavailable", @"backend",
        @"Transcripts not set up", @"label",
        nil];
}

@end

static NSArray *lrFixtureSegments(LRRecording *recording) {
    NSDictionary *fixture = lrLoadTestFixtureDictionary();
    if ([fixture isKindOfClass:[NSDictionary class]]) {
        id customSegs = [fixture objectForKey:@"segments"];
        if ([customSegs isKindOfClass:[NSArray class]] && [customSegs count] > 0) {
            NSMutableArray *parsed = [NSMutableArray array];
            NSUInteger idx = 0;
            for (id item in customSegs) {
                LRTranscriptSegment *s = [LRTranscriptSegment segmentFromDictionary:item fallbackIndex:idx++];
                if (s && [[s text] length]) [parsed addObject:s];
            }
            if ([parsed count]) return parsed;
        }
    }

    double dur = MAX(3.0, [recording durationSeconds]);
    LRCaptureSource src = [recording source];
    if (src == LRSourceMeetingDual) {
        NSArray *micSegs = [NSArray arrayWithObjects:
            [LRTranscriptSegment segmentWithId:@"m1" start:0.0 end:MIN(dur, 4.0) speaker:@"You"
                text:@"Starting the dual-channel meeting check on LumenStep."],
            [LRTranscriptSegment segmentWithId:@"m2" start:MIN(dur * 0.55, 8.0) end:MIN(dur, 12.0) speaker:@"You"
                text:@"Confirmed that clicking any row seeks straight to its timestamp."],
            nil];
        NSArray *sysSegs = [NSArray arrayWithObjects:
            [LRTranscriptSegment segmentWithId:@"s1" start:MIN(dur * 0.28, 4.2) end:MIN(dur, 7.8) speaker:@"System"
                text:@"Remote audio monitor captured cleanly on the separate PipeWire track."],
            nil];
        return LRMergeDualChannelSegments(micSegs, sysSegs);
    }
    if (src == LRSourceSystemAudio) {
        return [NSArray arrayWithObjects:
            [LRTranscriptSegment segmentWithId:@"seg-1" start:0.0 end:MIN(dur * 0.5, 4.0) speaker:@"System"
                text:@"System audio lecture capture with local timestamped segments."],
            [LRTranscriptSegment segmentWithId:@"seg-2" start:MIN(dur * 0.5, 4.2) end:dur speaker:@"System"
                text:@"All audio stays private in 0600 files on this computer."],
            nil];
    }
    return [NSArray arrayWithObjects:
        [LRTranscriptSegment segmentWithId:@"seg-1" start:0.0 end:MIN(dur * 0.5, 4.0) speaker:@"You"
            text:@"Local voice memo recorded privately with Lumen Recorder."],
        [LRTranscriptSegment segmentWithId:@"seg-2" start:MIN(dur * 0.5, 4.2) end:dur speaker:@"You"
            text:@"Ready to search, scrub, export to Editor, or summarize in Assistant."],
        nil];
}

// ---------------------------------------------------------------------------
// LRTranscription
// ---------------------------------------------------------------------------

enum { LRStdoutLimit = 16 * 1024 * 1024, LRStderrKept = 4096 };

@implementation LRTranscription

- (instancetype)initWithRecording:(LRRecording *)rec
                            store:(LRStore *)store
                          backend:(NSDictionary *)transcriber {
    if ((self = [super init])) {
        recording = [rec copy];
        backend = [transcriber copy];
        lock = [[NSLock alloc] init];
        NSFileManager *fm = [NSFileManager defaultManager];
        NSString *mic = [store micTrackPathForRecording:rec];
        NSString *sys = [store systemTrackPathForRecording:rec];
        NSString *main = [store audioPathForRecording:rec] ?: @"";
        if ([rec source] == LRSourceMeetingDual && [mic length] && [fm fileExistsAtPath:mic] &&
            [sys length] && [fm fileExistsAtPath:sys]) {
            tracks = [[NSArray alloc] initWithObjects:
                [NSDictionary dictionaryWithObjectsAndKeys:mic, @"path", @"You", @"speaker", nil],
                [NSDictionary dictionaryWithObjectsAndKeys:sys, @"path", @"System", @"speaker", nil], nil];
        } else {
            NSString *speaker = [rec source] == LRSourceSystemAudio ? @"System" : @"You";
            tracks = [[NSArray alloc] initWithObjects:
                [NSDictionary dictionaryWithObjectsAndKeys:main, @"path", speaker, @"speaker", nil], nil];
        }
    }
    return self;
}

- (void)dealloc {
    [recording release];
    [tracks release];
    [backend release];
    [segments release];
    [lock release];
    [super dealloc];
}

- (void)setDelegate:(id<LRTranscriptionDelegate>)del { delegate = del; }
- (NSString *)recordingId { return [recording recordingId]; }
- (BOOL)isStarted { return started; }
- (int)percent { return percent; }
- (NSArray *)segments { return segments; }
- (NSString *)engineLabel { return [backend objectForKey:@"label"] ?: @""; }
- (BOOL)failed { return failed; }
- (BOOL)heardAnotherLanguage { return otherLanguage; }

- (void)start {
    if (started) return;
    started = YES;
    [NSThread detachNewThreadSelector:@selector(work:) toTarget:self withObject:nil];
}

- (BOOL)isCancelled {
    [lock lock];
    BOOL result = cancelled;
    [lock unlock];
    return result;
}

- (void)cancel {
    delegate = nil;
    [lock lock];
    cancelled = YES;
    if (child > 0) kill(child, SIGKILL);
    [lock unlock];
}

- (void)toMain:(SEL)selector with:(id)value {
    [self performSelectorOnMainThread:selector withObject:value waitUntilDone:NO
                                modes:[NSArray arrayWithObjects:NSDefaultRunLoopMode,
                                       @"NSEventTrackingRunLoopMode", @"NSModalPanelRunLoopMode", nil]];
}

- (void)deliverProgress:(NSNumber *)value {
    percent = [value intValue];
    [delegate transcriptionDidProgress:self];
}

- (void)deliverEnd:(id)unused {
    (void)unused;
    [delegate transcriptionDidFinish:self];
}

// How far through all tracks, from how far through this one.
- (void)reachedFraction:(double)fraction ofTrack:(NSUInteger)track {
    int value = (int)(100.0 * ((double)track + MIN(1.0, MAX(0.0, fraction))) / (double)[tracks count]);
    value = MIN(99, value);
    if (value <= reported) return;
    reported = value;
    [self toMain:@selector(deliverProgress:) with:[NSNumber numberWithInt:value]];
}

// The words of one track, or nil when the program could not make them.
- (NSArray *)wordsOfTrack:(NSUInteger)index {
    NSString *path = [[tracks objectAtIndex:index] objectForKey:@"path"];
    NSString *binary = [backend objectForKey:@"binary"];
    if (![[NSFileManager defaultManager] fileExistsAtPath:path]) return nil;

    const char *argv[20];
    int k = 0;
    if (access("/usr/bin/nice", X_OK) == 0) {
        argv[k++] = "/usr/bin/nice";
        argv[k++] = "-n";
        argv[k++] = "15";
    }
    argv[k++] = [binary fileSystemRepresentation];
    argv[k++] = "-m";
    argv[k++] = [[backend objectForKey:@"model_path"] fileSystemRepresentation];
    argv[k++] = "-t"; // at most 6, so the computer stays cool and usable
    argv[k++] = "6";
    // The language spoken: a multilingual model finds it, and one that knows only English is told so.
    BOOL englishOnly = [[backend objectForKey:@"english_only"] boolValue];
    argv[k++] = "-l";
    argv[k++] = englishOnly ? "en" : "auto";
    argv[k++] = "-np";
    argv[k++] = "-pp";
    argv[k++] = "-f";
    argv[k++] = [path fileSystemRepresentation];
    if (![[backend objectForKey:@"use_gpu"] boolValue]) argv[k++] = "-ng";
    argv[k] = NULL;

    int out[2], err[2];
    if (pipe2(out, O_CLOEXEC) != 0) return nil;
    if (pipe2(err, O_CLOEXEC) != 0) {
        close(out[0]);
        close(out[1]);
        return nil;
    }
    posix_spawn_file_actions_t actions;
    posix_spawn_file_actions_init(&actions);
    posix_spawn_file_actions_addopen(&actions, STDIN_FILENO, "/dev/null", O_RDONLY, 0);
    posix_spawn_file_actions_adddup2(&actions, out[1], STDOUT_FILENO);
    posix_spawn_file_actions_adddup2(&actions, err[1], STDERR_FILENO);

    int problem = ECANCELED;
    pid_t pid = -1;
    [lock lock];
    if (!cancelled) {
        problem = posix_spawn(&pid, argv[0], &actions, NULL, (char * const *)argv, environ);
        if (!problem) child = pid;
    }
    [lock unlock];
    posix_spawn_file_actions_destroy(&actions);
    close(out[1]);
    close(err[1]);
    if (problem) {
        NSLog(@"Recorder: could not start %@: %s", binary, strerror(problem));
        close(out[0]);
        close(err[0]);
        return nil;
    }

    // Both at once, so a talkative program never waits on a full pipe.
    NSMutableData *output = [NSMutableData data];
    NSMutableData *errors = [NSMutableData data];
    double length = MAX(1.0, [recording durationSeconds]);
    NSUInteger lineStart = 0;
    struct pollfd fds[2] = {{out[0], POLLIN, 0}, {err[0], POLLIN, 0}};
    while ((fds[0].fd >= 0 || fds[1].fd >= 0) && ![self isCancelled]) {
        if (poll(fds, 2, 200) <= 0) continue;
        NSAutoreleasePool *pool = [[NSAutoreleasePool alloc] init];
        for (int i = 0; i < 2; i++) {
            if (fds[i].fd < 0 || !fds[i].revents) continue;
            char chunk[8192];
            ssize_t n = read(fds[i].fd, chunk, sizeof(chunk));
            if (n < 0 && errno == EINTR) continue;
            if (n <= 0) {
                fds[i].fd = -1;
                continue;
            }
            if (i == 0) {
                if ([output length] >= LRStdoutLimit) continue;
                [output appendBytes:chunk length:(NSUInteger)n];
                // Each finished segment is a line: "[00:00:01.200 --> 00:00:05.400]  text"
                const char *bytes = (const char *)[output bytes];
                for (NSUInteger at = [output length] - (NSUInteger)n; at < [output length]; at++) {
                    if (bytes[at] != '\n') continue;
                    NSString *line = [[[NSString alloc] initWithBytes:bytes + lineStart
                        length:at - lineStart encoding:NSUTF8StringEncoding] autorelease];
                    lineStart = at + 1;
                    NSRange arrow = [line rangeOfString:@"-->"];
                    NSRange bracket = [line rangeOfString:@"]"];
                    if (![line hasPrefix:@"["] || arrow.location == NSNotFound ||
                        bracket.location == NSNotFound || bracket.location < NSMaxRange(arrow)) continue;
                    NSString *end = [line substringWithRange:
                        NSMakeRange(NSMaxRange(arrow), bracket.location - NSMaxRange(arrow))];
                    [self reachedFraction:LRParseTimestampString(end) / length ofTrack:index];
                }
            } else {
                [errors appendBytes:chunk length:(NSUInteger)n];
                if ([errors length] > LRStderrKept) {
                    [errors replaceBytesInRange:NSMakeRange(0, [errors length] - LRStderrKept)
                                      withBytes:NULL length:0];
                }
                NSString *tail = [[[NSString alloc] initWithData:errors
                                                        encoding:NSISOLatin1StringEncoding] autorelease];
                NSRange mark = [tail rangeOfString:@"progress =" options:NSBackwardsSearch];
                if (mark.location != NSNotFound) {
                    [self reachedFraction:[[tail substringFromIndex:NSMaxRange(mark)] intValue] / 100.0
                                  ofTrack:index];
                }
            }
        }
        [pool drain];
    }
    close(out[0]);
    close(err[0]);

    int status = 0;
    pid_t ended = 0;
    while (!ended) {
        [lock lock];
        ended = waitpid(pid, &status, WNOHANG);
        if (ended) child = 0;
        [lock unlock];
        if (!ended) usleep(20000);
    }
    NSString *text = [[[NSString alloc] initWithData:output encoding:NSUTF8StringEncoding] autorelease];
    if ((ended == pid && !(WIFEXITED(status) && WEXITSTATUS(status) == 0)) || !text) {
        if (![self isCancelled]) {
            NSLog(@"Recorder: %@ failed (status %d): %@", binary, status,
                  [[[NSString alloc] initWithData:errors encoding:NSISOLatin1StringEncoding] autorelease]);
        }
        return nil;
    }
    NSArray *words = LRParseWhisperTimestampedOutput(text, [[tracks objectAtIndex:index] objectForKey:@"speaker"]);
    if (englishOnly) {
        for (NSString *line in [text componentsSeparatedByString:@"\n"]) {
            NSRange bracket = [line rangeOfString:@"]"];
            if ([line hasPrefix:@"["] && bracket.location != NSNotFound &&
                LRIsOtherLanguageMarker([line substringFromIndex:NSMaxRange(bracket)])) otherLanguage = YES;
        }
    }
    return words;
}

- (void)work:(id)unused {
    (void)unused;
    NSAutoreleasePool *pool = [[NSAutoreleasePool alloc] init];
    NSArray *words = nil;
    if ([[backend objectForKey:@"backend"] isEqualToString:@"test"]) {
        // "seconds" in the fixture makes the made-up job take that long.
        // A message to nil need not return 0.0, so ask only a value that is there.
        NSNumber *slow = [lrLoadTestFixtureDictionary() objectForKey:@"seconds"];
        double seconds = slow ? [slow doubleValue] : 0.0;
        for (double spent = 0.0; spent < seconds && ![self isCancelled]; spent += 0.05) {
            [self reachedFraction:spent / seconds * (double)[tracks count] ofTrack:0];
            usleep(50000);
        }
        words = lrFixtureSegments(recording);
    } else {
        NSMutableArray *each = [NSMutableArray array];
        for (NSUInteger i = 0; i < [tracks count] && ![self isCancelled]; i++) {
            NSArray *one = [self wordsOfTrack:i];
            if (!one) break;
            [each addObject:one];
            [self reachedFraction:1.0 ofTrack:i];
        }
        if ([each count] == [tracks count]) {
            words = [each count] == 2
                ? LRMergeDualChannelSegments([each objectAtIndex:0], [each objectAtIndex:1])
                : [each objectAtIndex:0];
        }
    }
    if (![self isCancelled]) {
        failed = words == nil;
        segments = [words retain];
        [self toMain:@selector(deliverEnd:) with:nil];
    }
    [pool drain];
}

@end

// ---------------------------------------------------------------------------
// LRCaptureSession (PulseAudio / PipeWire parec + deterministic test fallback)
// ---------------------------------------------------------------------------

static NSString *lrResolveDefaultMonitorSource(void) {
    NSString *pactl = lrFindExecutableInPath(@"pactl");
    if ([pactl length]) {
        NSTask *task = [[[NSTask alloc] init] autorelease];
        [task setLaunchPath:pactl];
        [task setArguments:[NSArray arrayWithObject:@"get-default-sink"]];
        NSPipe *pipe = [NSPipe pipe];
        [task setStandardOutput:pipe];
        [task setStandardError:[NSPipe pipe]];
        @try {
            [task launch];
            NSData *data = [[pipe fileHandleForReading] readDataToEndOfFile];
            if (!LMTaskEnded(task)) return lrResolveDefaultMonitorSource();
            if ([task terminationStatus] == 0 && [data length]) {
                NSString *sink = lrTrim([[[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding] autorelease]);
                if ([sink length] && ![sink hasPrefix:@"@"]) {
                    return [sink stringByAppendingString:@".monitor"];
                }
            }
        } @catch (NSException *ex) {
            (void)ex;
        }
    }
    return @"@DEFAULT_MONITOR@";
}

// Made-up sound stands in for the sound system in tests and previews only.
static BOOL lrSyntheticAudioAllowed(void) {
    const char *names[] = {"LUMEN_RECORDER_TEST", "LUMEN_RECORDER_SYNTHETIC_AUDIO", "LUMEN_RECORDER_DEMO"};
    for (int i = 0; i < 3; i++) {
        const char *v = getenv(names[i]);
        if (v && strcmp(v, "1") == 0) return YES;
    }
    return NO;
}

static BOOL lrPulseServerLikelyAvailable(void) {
    const char *testEnv = getenv("LUMEN_RECORDER_TEST");
    if (testEnv && strcmp(testEnv, "1") == 0) return NO;
    const char *synthEnv = getenv("LUMEN_RECORDER_SYNTHETIC_AUDIO");
    if (synthEnv && strcmp(synthEnv, "1") == 0) return NO;

    const char *pulseServer = getenv("PULSE_SERVER");
    if (pulseServer && pulseServer[0]) return YES;
    const char *xdgRun = getenv("XDG_RUNTIME_DIR");
    if (xdgRun && xdgRun[0]) {
        NSString *nativeSock = [[NSString stringWithUTF8String:xdgRun]
            stringByAppendingPathComponent:@"pulse/native"];
        if ([[NSFileManager defaultManager] fileExistsAtPath:nativeSock]) return YES;
    }
    return NO;
}

static BOOL lrSpawnParecStream(NSString *deviceOrNil, int *outReadFD, pid_t *outPid) {
    NSString *parec = lrFindExecutableInPath(@"parec");
    NSString *ffmpeg = parec ? nil : lrFindExecutableInPath(@"ffmpeg");
    if (![parec length] && ![ffmpeg length]) return NO;

    int fds[2] = {-1, -1};
    // Close-on-exec from the start: a transcription may be starting on its thread.
    if (pipe2(fds, O_CLOEXEC) != 0) return NO;

    pid_t pid = fork();
    if (pid < 0) {
        close(fds[0]);
        close(fds[1]);
        return NO;
    }
    if (pid == 0) {
        close(fds[0]);
        dup2(fds[1], STDOUT_FILENO);
        if (fds[1] != STDOUT_FILENO) close(fds[1]);
        int devNull = open("/dev/null", O_RDWR);
        if (devNull >= 0) {
            dup2(devNull, STDIN_FILENO);
            dup2(devNull, STDERR_FILENO);
            if (devNull > 2) close(devNull);
        }
        if ([parec length]) {
            const char *argv[16];
            int k = 0;
            argv[k++] = [parec fileSystemRepresentation];
            argv[k++] = "--raw";
            argv[k++] = "--format=s16le";
            argv[k++] = "--rate=16000";
            argv[k++] = "--channels=1";
            argv[k++] = "--latency-msec=40";
            argv[k++] = "--property=application.id=org.lumenstep.recorder";
            argv[k++] = "--property=application.name=Recorder";
            if ([deviceOrNil length]) {
                argv[k++] = "-d";
                argv[k++] = [deviceOrNil UTF8String];
            }
            argv[k] = NULL;
            execv(argv[0], (char * const *)argv);
        } else {
            const char *dev = [deviceOrNil length] ? [deviceOrNil UTF8String] : "default";
            const char *argv[] = {
                [ffmpeg fileSystemRepresentation],
                "-nostdin", "-v", "error",
                "-f", "pulse", "-i", dev,
                "-ac", "1", "-ar", "16000",
                "-f", "s16le", "-",
                NULL
            };
            execv(argv[0], (char * const *)argv);
        }
        _exit(127);
    }

    close(fds[1]);
    int flags = fcntl(fds[0], F_GETFL, 0);
    if (flags >= 0) fcntl(fds[0], F_SETFL, flags | O_NONBLOCK);
    *outReadFD = fds[0];
    *outPid = pid;
    return YES;
}

static void lrTerminateStream(int *fdPtr, pid_t *pidPtr) {
    if (fdPtr && *fdPtr >= 0) {
        close(*fdPtr);
        *fdPtr = -1;
    }
    if (pidPtr && *pidPtr > 0) {
        pid_t p = *pidPtr;
        *pidPtr = -1;
        kill(p, SIGTERM);
        int status = 0;
        for (int i = 0; i < 15; i++) {
            pid_t w = waitpid(p, &status, WNOHANG);
            if (w == p || w < 0) return;
            usleep(5000);
        }
        kill(p, SIGKILL);
        waitpid(p, &status, 0);
    }
}

static double lrPeakFromPCMBytes(const uint8_t *bytes, NSUInteger byteLen) {
    NSUInteger samples = byteLen / 2;
    if (samples == 0) return 0.0;
    int32_t maxAbs = 0;
    const int16_t *pcm = (const int16_t *)bytes;
    for (NSUInteger i = 0; i < samples; i++) {
        int32_t v = abs((int)pcm[i]);
        if (v > maxAbs) maxAbs = v;
    }
    return MIN(1.0, (double)maxAbs / 24000.0);
}

@implementation LRCaptureSession

- (instancetype)init {
    if ((self = [super init])) {
        micPipeFD = -1;
        micPid = -1;
        sysPipeFD = -1;
        sysPid = -1;
        mainFD = micFD = sysFD = -1;
    }
    return self;
}

- (void)dealloc {
    [self cancelAndCleanup];
    [interruption release];
    [super dealloc];
}

- (NSString *)interruption { return interruption; }
- (void)setInterruption:(NSString *)message {
    [interruption autorelease];
    interruption = [message copy];
}

- (void)closeLiveFiles {
    int *fds[3] = {&mainFD, &micFD, &sysFD};
    for (int i = 0; i < 3; i++) {
        if (*fds[i] >= 0) close(*fds[i]);
        *fds[i] = -1;
    }
}

- (void)setDelegate:(id<LRCaptureSessionDelegate>)del { delegate = del; }
- (id<LRCaptureSessionDelegate>)delegate { return delegate; }
- (BOOL)isActive { return active; }
- (BOOL)isPaused { return paused; }
- (LRCaptureSource)source { return source; }
- (NSString *)recordingId { return recordingId; }
- (double)currentLevel { return currentLevel; }

- (double)elapsedSeconds {
    if (!active) return accumulatedSeconds;
    if (paused) return accumulatedSeconds;
    double live = accumulatedSeconds + MAX(0.0, lrMonotonicSeconds() - segmentStartedMono);
    return live;
}

// A long recording keeps fewer, coarser peaks, each the loudest of its span.
- (void)notePeak:(double)value {
    peakPending = MAX(peakPending, value);
    if (++peakCount < peakStride) return;
    [peakHistory addObject:[NSNumber numberWithDouble:peakPending]];
    peakPending = 0.0;
    peakCount = 0;
    if ([peakHistory count] < LRPeakLimit) return;
    for (NSUInteger i = 0; i < LRPeakLimit / 2; i++) {
        double a = [[peakHistory objectAtIndex:i * 2] doubleValue];
        double b = [[peakHistory objectAtIndex:i * 2 + 1] doubleValue];
        [peakHistory replaceObjectAtIndex:i withObject:[NSNumber numberWithDouble:MAX(a, b)]];
    }
    [peakHistory removeObjectsInRange:NSMakeRange(LRPeakLimit / 2, LRPeakLimit / 2)];
    peakStride *= 2;
}

- (NSArray *)waveformPeaksSnapshot {
    NSMutableArray *all = [NSMutableArray arrayWithArray:peakHistory];
    if (peakCount) [all addObject:[NSNumber numberWithDouble:peakPending]];
    if ([all count] <= LRWaveformBinCount) return all;
    NSMutableArray *down = [NSMutableArray arrayWithCapacity:LRWaveformBinCount];
    NSUInteger total = [all count];
    for (NSUInteger b = 0; b < LRWaveformBinCount; b++) {
        NSUInteger st = (b * total) / LRWaveformBinCount;
        NSUInteger en = ((b + 1) * total) / LRWaveformBinCount;
        if (en <= st) en = MIN(total, st + 1);
        double maxV = 0.04;
        for (NSUInteger i = st; i < en; i++) {
            double v = [[all objectAtIndex:i] doubleValue];
            if (v > maxV) maxV = v;
        }
        [down addObject:[NSNumber numberWithDouble:round(maxV * 1000.0) / 1000.0]];
    }
    return down;
}

- (void)stopSubprocessesOnly {
    lrTerminateStream(&micPipeFD, &micPid);
    lrTerminateStream(&sysPipeFD, &sysPid);
}

- (BOOL)openCaptureStreamsIfNeeded {
    if (syntheticMode) return YES;
    if (source == LRSourceMicrophone) {
        return lrSpawnParecStream(nil, &micPipeFD, &micPid);
    }
    if (source == LRSourceSystemAudio) {
        NSString *mon = lrResolveDefaultMonitorSource();
        return lrSpawnParecStream(mon, &sysPipeFD, &sysPid);
    }
    // LRSourceMeetingDual: simultaneous mic + default output monitor
    NSString *mon = lrResolveDefaultMonitorSource();
    if (!lrSpawnParecStream(nil, &micPipeFD, &micPid)) return NO;
    if (!lrSpawnParecStream(mon, &sysPipeFD, &sysPid)) {
        lrTerminateStream(&micPipeFD, &micPid);
        return NO;
    }
    return YES;
}

- (BOOL)startWithSource:(LRCaptureSource)captureSource
                inStore:(LRStore *)store
            recordingId:(NSString *)recId
                  error:(NSError **)outError {
    if (active) [self cancelAndCleanup];
    if (!store) return NO;
    if (!LREnsureDirectory0700([store recordingsDirectory], outError)) return NO;

    source = captureSource;
    if (![recId length]) {
        time_t nowSec = time(NULL);
        struct tm tmLoc;
        localtime_r(&nowSec, &tmLoc);
        char stamp[32];
        strftime(stamp, sizeof(stamp), "%Y%m%d-%H%M%S", &tmLoc);
        recId = [NSString stringWithFormat:@"rec-%s-%04x", stamp, (unsigned)(arc4random() & 0xffff)];
    }
    recordingId = [recId copy];

    NSString *recDir = [store recordingsDirectory];
    mainWavPath = [[recDir stringByAppendingPathComponent:[NSString stringWithFormat:@"%@.wav", recordingId]] copy];
    if (source == LRSourceMeetingDual) {
        micWavPath = [[recDir stringByAppendingPathComponent:[NSString stringWithFormat:@"%@_mic.wav", recordingId]] copy];
        sysWavPath = [[recDir stringByAppendingPathComponent:[NSString stringWithFormat:@"%@_sys.wav", recordingId]] copy];
    }

    micPCM = [[NSMutableData alloc] init];
    sysPCM = [[NSMutableData alloc] init];
    mixedPCM = [[NSMutableData alloc] init];
    peakHistory = [[NSMutableArray alloc] init];
    micDropped = sysDropped = mixedDropped = 0;
    micQuiet = sysQuiet = NO;
    peakStride = 1;
    peakCount = 0;
    peakPending = 0.0;
    accumulatedSeconds = 0.0;
    currentLevel = 0.0;
    paused = NO;

    [self setInterruption:nil];
    mainWritten = micWritten = sysWritten = 0;
    lastSynced = 0.0;
    stopping = NO;

    syntheticMode = !lrPulseServerLikelyAvailable();
    if (!syntheticMode && ![self openCaptureStreamsIfNeeded]) syntheticMode = YES;
    NSString *problem = nil;
    if (syntheticMode && !lrSyntheticAudioAllowed()) {
        NSLog(@"Recorder: no PulseAudio server, or parec could not start");
        problem = @"Recorder can’t reach the computer’s sound. Sign out and back in, then press Record.";
    } else {
        mainFD = lrOpenLiveWAV(mainWavPath);
        BOOL opened = mainFD >= 0;
        if (opened && source == LRSourceMeetingDual) {
            micFD = lrOpenLiveWAV(micWavPath);
            sysFD = micFD >= 0 ? lrOpenLiveWAV(sysWavPath) : -1;
            opened = sysFD >= 0;
        }
        if (!opened) {
            int err = errno;
            NSLog(@"Recorder: cannot create %@: %s", mainWavPath, strerror(err));
            problem = (err == ENOSPC || err == EDQUOT || err == EFBIG)
                ? @"The disk is full. Free some space, then press Record again."
                : @"Recorder can’t save in its folder. Restart the computer, then press Record again.";
        }
    }
    if (problem) {
        [self cancelAndCleanup];
        if (outError) {
            *outError = [NSError errorWithDomain:@"LumenRecorder" code:40
                userInfo:[NSDictionary dictionaryWithObject:problem forKey:NSLocalizedDescriptionKey]];
        }
        return NO;
    }

    active = YES;
    lastHeardMono = lrMonotonicSeconds();
    segmentStartedMono = lrMonotonicSeconds();
    LRPublishMicPrivacyLease(source);

    pollTimer = [[NSTimer timerWithTimeInterval:0.05
                                         target:self
                                       selector:@selector(pollTick:)
                                       userInfo:nil
                                        repeats:YES] retain];
    [[NSRunLoop mainRunLoop] addTimer:pollTimer forMode:NSDefaultRunLoopMode];
    [[NSRunLoop mainRunLoop] addTimer:pollTimer forMode:@"NSEventTrackingRunLoopMode"];
    return YES;
}

// NO once the capture program has ended, which is what unplugging looks like.
- (BOOL)drainPipe:(int)fd into:(NSMutableData *)buffer outPeak:(double *)outPeak {
    if (fd < 0 || !buffer) return YES;
    BOOL open = YES;
    uint8_t chunk[8192];
    double maxP = 0.0;
    // Bounded, so what arrives faster than sound is written as it goes.
    for (NSUInteger taken = 0; taken < LRDrainLimit;) {
        ssize_t n = read(fd, chunk, sizeof(chunk));
        if (n > 0) {
            taken += (NSUInteger)n;
            if (fd == micPipeFD || source == LRSourceSystemAudio) lastHeardMono = lrMonotonicSeconds();
            if (!paused) {
                [buffer appendBytes:chunk length:(NSUInteger)n];
                double p = lrPeakFromPCMBytes(chunk, (NSUInteger)n);
                if (p > maxP) maxP = p;
            }
            continue;
        }
        if (n < 0 && errno == EINTR) continue;
        if (n == 0) open = NO;
        break;
    }
    if (outPeak) *outPeak = maxP;
    return open;
}

- (void)interruptedBecause:(NSString *)message {
    if (interruption) return;
    [self setInterruption:message];
    if (!stopping && [delegate respondsToSelector:@selector(captureSessionWasInterrupted:)]) {
        [delegate captureSessionWasInterrupted:self];
    }
}

- (NSString *)keptSentenceForError:(int)err {
    NSString *kept = LRFormatTimestamp((double)MAX(mainWritten, micWritten) / (2.0 * LRSampleRate));
    if (err == ENOSPC || err == EDQUOT || err == EFBIG) {
        return [NSString stringWithFormat:@"The disk is full. Recorder kept the first %@. Free some space, then record again.", kept];
    }
    return [NSString stringWithFormat:@"Recorder couldn’t keep writing. The first %@ is saved. Restart the computer, then record again.", kept];
}

- (NSUInteger)bufferedBytes {
    return [micPCM length] + [sysPCM length] + [mixedPCM length];
}

static void lrDropFront(NSMutableData *pcm, NSUInteger *dropped, NSUInteger upTo) {
    if (upTo <= *dropped) return;
    NSUInteger n = MIN(upTo - *dropped, [pcm length]);
    [pcm replaceBytesInRange:NSMakeRange(0, n) withBytes:NULL length:0];
    *dropped += n;
}

// Returns 0, or why the sound could not reach the disk.
- (int)writeLiveFiles {
    // A meeting's main file is the mix; otherwise it is the one stream.
    int err, micErr = 0, sysErr = 0;
    if (source == LRSourceMeetingDual) {
        err = lrAppendPCM(mainFD, mixedPCM, mixedDropped, &mainWritten);
        micErr = lrAppendPCM(micFD, micPCM, micDropped, &micWritten);
        sysErr = lrAppendPCM(sysFD, sysPCM, sysDropped, &sysWritten);
        NSUInteger mixed = mixedDropped + [mixedPCM length];
        lrDropFront(micPCM, &micDropped, MIN(micWritten, mixed));
        lrDropFront(sysPCM, &sysDropped, MIN(sysWritten, mixed));
        lrDropFront(mixedPCM, &mixedDropped, mainWritten);
    } else if (source == LRSourceMicrophone) {
        err = lrAppendPCM(mainFD, micPCM, micDropped, &mainWritten);
        lrDropFront(micPCM, &micDropped, mainWritten);
    } else {
        err = lrAppendPCM(mainFD, sysPCM, sysDropped, &mainWritten);
        lrDropFront(sysPCM, &sysDropped, mainWritten);
    }
    if (!err) err = micErr ? micErr : sysErr;
    double now = lrMonotonicSeconds();
    if (now - lastSynced >= 2.0) {
        int fds[3] = {mainFD, micFD, sysFD};
        for (int i = 0; i < 3; i++) {
            if (fds[i] >= 0 && fdatasync(fds[i]) != 0 && !err) err = errno;
        }
        lastSynced = now;
    }
    return err;
}

- (void)mixDualBuffers {
    NSUInteger micTotal = micDropped + [micPCM length];
    NSUInteger sysTotal = sysDropped + [sysPCM length];
    NSUInteger done = mixedDropped + [mixedPCM length];
    NSUInteger ready = (MIN(micTotal, sysTotal) / 2) * 2;
    if (ready <= done) return;

    const int16_t *mPtr = (const int16_t *)((const uint8_t *)[micPCM bytes] + (done - micDropped));
    const int16_t *sPtr = (const int16_t *)((const uint8_t *)[sysPCM bytes] + (done - sysDropped));
    NSUInteger count = (ready - done) / 2;
    NSMutableData *chunk = [NSMutableData dataWithLength:count * 2];
    int16_t *outPtr = (int16_t *)[chunk mutableBytes];
    for (NSUInteger i = 0; i < count; i++) {
        int32_t sum = (int32_t)mPtr[i] + (int32_t)sPtr[i];
        if (sum > 32767) sum = 32767;
        if (sum < -32768) sum = -32768;
        outPtr[i] = (int16_t)sum;
    }
    [mixedPCM appendData:chunk];
}

// A meeting side may send nothing for long (an idle output does). Once it is
// far behind it is kept level with silence, so both tracks stay lined up in
// time and nothing piles up in memory waiting to be mixed.
- (void)fillQuietSideHeardMic:(BOOL)heardMic system:(BOOL)heardSys {
    NSUInteger micTotal = micDropped + [micPCM length];
    NSUInteger sysTotal = sysDropped + [sysPCM length];
    NSUInteger limit = 5 * LRSampleRate * 2;
    if (heardMic) micQuiet = NO;
    else if (sysTotal > micTotal + limit) micQuiet = YES;
    if (heardSys) sysQuiet = NO;
    else if (micTotal > sysTotal + limit) sysQuiet = YES;
    if (micQuiet && sysTotal > micTotal) [micPCM increaseLengthBy:((sysTotal - micTotal) / 2) * 2];
    if (sysQuiet && micTotal > sysTotal) [sysPCM increaseLengthBy:((micTotal - sysTotal) / 2) * 2];
}

- (void)appendSyntheticTick {
    NSUInteger tickSamples = LRSampleRate / 20; // 50 ms = 800 samples
    double t0 = [self elapsedSeconds];
    int16_t micBuf[800];
    int16_t sysBuf[800];
    int16_t mixBuf[800];
    int32_t maxAbs = 0;

    for (NSUInteger i = 0; i < tickSamples; i++) {
        double t = t0 + (double)i / (double)LRSampleRate;
        double envM = 0.25 + 0.65 * (0.5 + 0.5 * sin(t * 4.3));
        double envS = 0.20 + 0.60 * (0.5 + 0.5 * cos(t * 3.1));
        int16_t mVal = (int16_t)llround(sin(2.0 * M_PI * 220.0 * t) * envM * 9000.0);
        int16_t sVal = (int16_t)llround(sin(2.0 * M_PI * 330.0 * t) * envS * 8000.0);
        micBuf[i] = mVal;
        sysBuf[i] = sVal;
        int32_t combined = (source == LRSourceMicrophone) ? mVal
                         : (source == LRSourceSystemAudio ? sVal : ((int32_t)mVal + (int32_t)sVal) / 2);
        mixBuf[i] = (int16_t)combined;
        int32_t a = abs(combined);
        if (a > maxAbs) maxAbs = a;
    }

    if (source == LRSourceMicrophone) {
        [micPCM appendBytes:micBuf length:sizeof(micBuf)];
    } else if (source == LRSourceSystemAudio) {
        [sysPCM appendBytes:sysBuf length:sizeof(sysBuf)];
    } else {
        [micPCM appendBytes:micBuf length:sizeof(micBuf)];
        [sysPCM appendBytes:sysBuf length:sizeof(sysBuf)];
        [mixedPCM appendBytes:mixBuf length:sizeof(mixBuf)];
    }
    currentLevel = MIN(1.0, MAX(0.08, (double)maxAbs / 18000.0));
    [self notePeak:currentLevel];
}

- (void)pollTick:(NSTimer *)timer {
    (void)timer;
    if (!active) return;
    BOOL micOpen = YES, sysOpen = YES;
    if (paused) {
        currentLevel = 0.0;
        if (micPipeFD >= 0) micOpen = [self drainPipe:micPipeFD into:micPCM outPeak:NULL];
        if (sysPipeFD >= 0) sysOpen = [self drainPipe:sysPipeFD into:sysPCM outPeak:NULL];
        if ([delegate respondsToSelector:@selector(captureSession:didUpdateLevel:elapsedSeconds:)]) {
            [delegate captureSession:self didUpdateLevel:0.0 elapsedSeconds:[self elapsedSeconds]];
        }
        return;
    }

    if (syntheticMode) {
        [self appendSyntheticTick];
    } else {
        double pMic = 0.0, pSys = 0.0;
        NSUInteger micBefore = [micPCM length], sysBefore = [sysPCM length];
        if (micPipeFD >= 0) micOpen = [self drainPipe:micPipeFD into:micPCM outPeak:&pMic];
        if (sysPipeFD >= 0) sysOpen = [self drainPipe:sysPipeFD into:sysPCM outPeak:&pSys];
        if (source == LRSourceMeetingDual) {
            [self fillQuietSideHeardMic:[micPCM length] > micBefore system:[sysPCM length] > sysBefore];
            [self mixDualBuffers];
        }
        double peak = MAX(pMic, pSys);
        currentLevel = peak;
        [self notePeak:MAX(0.04, peak)];
    }

    if ([delegate respondsToSelector:@selector(captureSession:didUpdateLevel:elapsedSeconds:)]) {
        [delegate captureSession:self didUpdateLevel:currentLevel elapsedSeconds:[self elapsedSeconds]];
    }

    int err = [self writeLiveFiles];
    // A silent monitor is normal; a microphone always sends something.
    BOOL micSilent = !paused && !syntheticMode && micPipeFD >= 0 && lrMonotonicSeconds() - lastHeardMono > 8.0;
    if (err) {
        NSLog(@"Recorder: writing %@ failed: %s", mainWavPath, strerror(err));
        [self interruptedBecause:[self keptSentenceForError:err]];
    } else if (!micOpen || !sysOpen || micSilent) {
        NSLog(@"Recorder: capture ended (microphone %d, system %d, quiet %d)", micOpen, sysOpen, micSilent);
        [self interruptedBecause:(!micOpen || micSilent)
            ? @"The microphone stopped. What was recorded is saved. Plug it in, then press Record."
            : @"The computer’s sound stopped. What was recorded is saved. Press Record to go on."];
    }
}

- (void)pause {
    if (!active || paused) return;
    [self pollTick:nil];
    if (!active) return; // the poll found the microphone gone and stopped
    accumulatedSeconds += MAX(0.0, lrMonotonicSeconds() - segmentStartedMono);
    paused = YES;
    currentLevel = 0.0;
    // Release the active microphone lease while paused so the privacy pill reflects truth
    LRReleaseMicPrivacyLease();
}

- (void)resume {
    if (!active || !paused) return;
    paused = NO;
    segmentStartedMono = lrMonotonicSeconds();
    lastHeardMono = segmentStartedMono;
    LRPublishMicPrivacyLease(source);
}

// A meeting side that fell behind, or never spoke, counts as silence.
- (void)mixRemainder {
    [self mixDualBuffers];
    BOOL micLonger = micDropped + [micPCM length] >= sysDropped + [sysPCM length];
    NSData *longer = micLonger ? micPCM : sysPCM;
    NSUInteger dropped = micLonger ? micDropped : sysDropped;
    NSUInteger done = mixedDropped + [mixedPCM length];
    NSUInteger total = ((dropped + [longer length]) / 2) * 2;
    if (total > done) [mixedPCM appendData:[longer subdataWithRange:NSMakeRange(done - dropped, total - done)]];
}

- (LRRecording *)stopWithTitle:(NSString *)customTitle
                       inStore:(LRStore *)store
                         error:(NSError **)outError {
    if (!active) return nil;
    stopping = YES;
    if (!paused) {
        [self pollTick:nil];
        accumulatedSeconds += MAX(0.0, lrMonotonicSeconds() - segmentStartedMono);
    }
    if (pollTimer) {
        [pollTimer invalidate];
        [pollTimer release];
        pollTimer = nil;
    }
    [self stopSubprocessesOnly];
    LRReleaseMicPrivacyLease();
    active = NO;
    paused = NO;
    currentLevel = 0.0;

    if (source == LRSourceMeetingDual) [self mixRemainder];
    int err = [self writeLiveFiles];
    lastSynced = 0.0;
    if (!err) err = [self writeLiveFiles]; // and this time to the disk itself
    if (err) {
        NSLog(@"Recorder: finishing %@ failed: %s", mainWavPath, strerror(err));
        [self setInterruption:[self keptSentenceForError:err]];
    }

    NSUInteger mainSamples = mainWritten / 2;
    if (mainSamples == 0) {
        NSString *why = err ? @"The disk is full, so nothing was recorded. Free some space, then press Record."
            : (source == LRSourceSystemAudio
               ? @"Nothing was recorded. Check your speakers in Settings → Sound, then press Record."
               : @"Recorder heard nothing. Plug in a microphone, then press Record.");
        [self setInterruption:why];
        [self cancelAndCleanup];
        if (outError) {
            *outError = [NSError errorWithDomain:@"LumenRecorder" code:41
                userInfo:[NSDictionary dictionaryWithObject:why forKey:NSLocalizedDescriptionKey]];
        }
        return nil;
    }
    double dur = (double)mainSamples / (double)LRSampleRate;
    if (syntheticMode) dur = MAX(MAX(0.5, accumulatedSeconds), dur); // made-up sound runs on the clock
    [self closeLiveFiles];

    NSTimeInterval now = [[NSDate date] timeIntervalSince1970];
    NSString *resolvedTitle = lrStripControlChars(customTitle);
    if (![resolvedTitle length]) resolvedTitle = LRDefaultRecordingTitle(source, now);

    LRRecording *rec = [[[LRRecording alloc] init] autorelease];
    [rec setRecordingId:recordingId];
    [rec setTitle:resolvedTitle];
    [rec setCreatedAt:now];
    [rec setCreatedISO:lrISO8601FromEpoch(now)];
    [rec setDurationSeconds:dur];
    [rec setSource:source];
    [rec setAudioFilename:[mainWavPath lastPathComponent]];
    if ([micWavPath length]) [rec setMicFilename:[micWavPath lastPathComponent]];
    if ([sysWavPath length]) [rec setSystemFilename:[sysWavPath lastPathComponent]];
    [rec setTranscriptionStatus:@"transcribing"];

    [rec setWaveformPeaks:[self waveformPeaksSnapshot]];

    [store addOrUpdateRecording:rec];
    NSError *saveErr = nil;
    if (![store save:&saveErr]) {
        NSLog(@"Recorder: could not save the list of recordings: %@", saveErr);
        if (!interruption) {
            [self setInterruption:@"The sound is saved, but not yet listed. Free some disk space, then open Recorder again."];
        }
    }

    [recordingId release]; recordingId = nil;
    [mainWavPath release]; mainWavPath = nil;
    [micWavPath release]; micWavPath = nil;
    [sysWavPath release]; sysWavPath = nil;
    [micPCM release]; micPCM = nil;
    [sysPCM release]; sysPCM = nil;
    [mixedPCM release]; mixedPCM = nil;
    [peakHistory release]; peakHistory = nil;
    return rec;
}

- (void)cancelAndCleanup {
    if (pollTimer) {
        [pollTimer invalidate];
        [pollTimer release];
        pollTimer = nil;
    }
    [self stopSubprocessesOnly];
    LRReleaseMicPrivacyLease();
    active = NO;
    paused = NO;
    currentLevel = 0.0;

    [self closeLiveFiles];
    if ([mainWavPath length]) unlink([mainWavPath fileSystemRepresentation]);
    if ([micWavPath length]) unlink([micWavPath fileSystemRepresentation]);
    if ([sysWavPath length]) unlink([sysWavPath fileSystemRepresentation]);

    [recordingId release]; recordingId = nil;
    [mainWavPath release]; mainWavPath = nil;
    [micWavPath release]; micWavPath = nil;
    [sysWavPath release]; sysWavPath = nil;
    [micPCM release]; micPCM = nil;
    [sysPCM release]; sysPCM = nil;
    [mixedPCM release]; mixedPCM = nil;
    [peakHistory release]; peakHistory = nil;
}

@end

// ---------------------------------------------------------------------------
// LRPlayer (Sample-accurate click-to-scrub playback)
// ---------------------------------------------------------------------------

@implementation LRPlayer

- (instancetype)init {
    if ((self = [super init])) {
        playPid = -1;
    }
    return self;
}

- (void)dealloc {
    [self stop];
    [loadedRecordingId release];
    [loadedAudioPath release];
    [loadedPeaks release];
    [super dealloc];
}

- (void)setDelegate:(id<LRPlayerDelegate>)del { delegate = del; }
- (id<LRPlayerDelegate>)delegate { return delegate; }
- (NSString *)loadedRecordingId { return loadedRecordingId; }
- (double)durationSeconds { return durationSeconds; }
- (double)positionSeconds { return positionSeconds; }
- (BOOL)isPlaying { return playing; }

- (double)currentPlaybackLevel {
    if (!playing || ![loadedPeaks count] || durationSeconds <= 0.0) return 0.0;
    double frac = MIN(0.9999, MAX(0.0, positionSeconds / durationSeconds));
    NSUInteger idx = (NSUInteger)floor(frac * (double)[loadedPeaks count]);
    if (idx >= [loadedPeaks count]) idx = [loadedPeaks count] - 1;
    return [[loadedPeaks objectAtIndex:idx] doubleValue];
}

- (void)terminateAudioProcess {
    if (playPid > 0) {
        pid_t p = playPid;
        playPid = -1;
        kill(p, SIGTERM);
        int status = 0;
        for (int i = 0; i < 10; i++) {
            pid_t w = waitpid(p, &status, WNOHANG);
            if (w == p || w < 0) return;
            usleep(4000);
        }
        kill(p, SIGKILL);
        waitpid(p, &status, 0);
    }
}

- (void)stopTickTimer {
    if (tickTimer) {
        [tickTimer invalidate];
        [tickTimer release];
        tickTimer = nil;
    }
}

- (void)loadRecording:(LRRecording *)recording audioPath:(NSString *)audioPath {
    [self stop];
    [loadedRecordingId release];
    loadedRecordingId = [[recording recordingId] copy];
    [loadedAudioPath release];
    loadedAudioPath = [audioPath copy];
    [loadedPeaks release];
    loadedPeaks = [[recording waveformPeaks] copy];
    durationSeconds = recording ? MAX(0.0, [recording durationSeconds]) : 0.0;
    positionSeconds = 0.0;
}

- (void)spawnAudioAtOffset:(double)offsetSec {
    [self terminateAudioProcess];
    if (!lrPulseServerLikelyAvailable()) return;
    if (![loadedAudioPath length] || ![[NSFileManager defaultManager] fileExistsAtPath:loadedAudioPath]) return;

    NSString *pacat = lrFindExecutableInPath(@"pacat");
    NSString *ffplay = pacat ? nil : lrFindExecutableInPath(@"ffplay");
    if (![pacat length] && ![ffplay length]) return;

    const char *cWav = [loadedAudioPath fileSystemRepresentation];
    off_t byteOffset = 44 + (off_t)llround(MAX(0.0, offsetSec) * (double)LRSampleRate) * 2;

    pid_t pid = fork();
    if (pid < 0) return;
    if (pid == 0) {
        int devNull = open("/dev/null", O_RDWR);
        if (devNull >= 0) {
            dup2(devNull, STDOUT_FILENO);
            dup2(devNull, STDERR_FILENO);
        }
        if ([pacat length]) {
            int wavFD = open(cWav, O_RDONLY);
            if (wavFD < 0) _exit(1);
            struct stat st;
            if (fstat(wavFD, &st) == 0 && byteOffset < st.st_size) {
                lseek(wavFD, byteOffset, SEEK_SET);
            } else {
                close(wavFD);
                _exit(0);
            }
            dup2(wavFD, STDIN_FILENO);
            if (wavFD > 2) close(wavFD);
            if (devNull > 2) close(devNull);
            const char *argv[] = {
                [pacat fileSystemRepresentation],
                "--playback",
                "--raw",
                "--format=s16le",
                "--rate=16000",
                "--channels=1",
                "--latency-msec=40",
                "--property=application.id=org.lumenstep.recorder",
                "--property=application.name=Recorder",
                NULL
            };
            execv(argv[0], (char * const *)argv);
        } else {
            if (devNull >= 0) {
                dup2(devNull, STDIN_FILENO);
                if (devNull > 2) close(devNull);
            }
            char ssBuf[32];
            snprintf(ssBuf, sizeof(ssBuf), "%.2f", MAX(0.0, offsetSec));
            const char *argv[] = {
                [ffplay fileSystemRepresentation],
                "-nodisp", "-autoexit", "-loglevel", "quiet",
                "-ss", ssBuf,
                cWav,
                NULL
            };
            execv(argv[0], (char * const *)argv);
        }
        _exit(127);
    }
    playPid = pid;
}

- (void)play {
    if (durationSeconds <= 0.0 || playing) return;
    if (positionSeconds >= durationSeconds - 0.05) {
        positionSeconds = 0.0;
    }
    playing = YES;
    playStartOffset = positionSeconds;
    playStartedMono = lrMonotonicSeconds();
    [self spawnAudioAtOffset:positionSeconds];
    [self stopTickTimer];
    tickTimer = [[NSTimer timerWithTimeInterval:0.05
                                         target:self
                                       selector:@selector(playbackTick:)
                                       userInfo:nil
                                        repeats:YES] retain];
    [[NSRunLoop mainRunLoop] addTimer:tickTimer forMode:NSDefaultRunLoopMode];
    [[NSRunLoop mainRunLoop] addTimer:tickTimer forMode:@"NSEventTrackingRunLoopMode"];
    if ([delegate respondsToSelector:@selector(playerDidUpdatePosition:)]) {
        [delegate playerDidUpdatePosition:self];
    }
}

- (void)pause {
    if (!playing) return;
    positionSeconds = MIN(durationSeconds, playStartOffset + MAX(0.0, lrMonotonicSeconds() - playStartedMono));
    playing = NO;
    [self stopTickTimer];
    [self terminateAudioProcess];
    if ([delegate respondsToSelector:@selector(playerDidUpdatePosition:)]) {
        [delegate playerDidUpdatePosition:self];
    }
}

- (void)togglePlayPause {
    if (playing) [self pause];
    else [self play];
}

- (void)stop {
    playing = NO;
    positionSeconds = 0.0;
    [self stopTickTimer];
    [self terminateAudioProcess];
    if ([delegate respondsToSelector:@selector(playerDidUpdatePosition:)]) {
        [delegate playerDidUpdatePosition:self];
    }
}

- (void)seekToSeconds:(double)seconds {
    if (!isfinite(seconds)) seconds = 0.0;
    double clamped = MIN(durationSeconds, MAX(0.0, seconds));
    positionSeconds = clamped;
    if (playing) {
        playStartOffset = clamped;
        playStartedMono = lrMonotonicSeconds();
        [self spawnAudioAtOffset:clamped];
    }
    if ([delegate respondsToSelector:@selector(playerDidUpdatePosition:)]) {
        [delegate playerDidUpdatePosition:self];
    }
}

- (void)skipBySeconds:(double)deltaSeconds {
    [self seekToSeconds:(positionSeconds + deltaSeconds)];
}

- (void)playbackTick:(NSTimer *)timer {
    (void)timer;
    if (!playing) return;
    if (playPid > 0) {
        int status = 0;
        pid_t w = waitpid(playPid, &status, WNOHANG);
        if (w == playPid) playPid = -1;
    }
    double nextPos = playStartOffset + MAX(0.0, lrMonotonicSeconds() - playStartedMono);
    if (nextPos >= durationSeconds) {
        positionSeconds = durationSeconds;
        playing = NO;
        [self stopTickTimer];
        [self terminateAudioProcess];
        if ([delegate respondsToSelector:@selector(playerDidUpdatePosition:)]) {
            [delegate playerDidUpdatePosition:self];
        }
        if ([delegate respondsToSelector:@selector(playerDidFinishPlaying:)]) {
            [delegate playerDidFinishPlaying:self];
        }
        return;
    }
    positionSeconds = nextPos;
    if ([delegate respondsToSelector:@selector(playerDidUpdatePosition:)]) {
        [delegate playerDidUpdatePosition:self];
    }
}

@end
