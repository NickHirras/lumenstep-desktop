// SPDX-License-Identifier: GPL-2.0-or-later
#import "LRModels.h"
#include <ctype.h>
#include <errno.h>
#include <fcntl.h>
#include <math.h>
#include <signal.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>
#include <sys/types.h>
#include <sys/wait.h>
#include <time.h>
#include <unistd.h>

enum {
    LRSampleRate = 16000,
    LRWaveformBinCount = 64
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
    time_t sec = (time_t)llround(epoch);
    struct tm tmLoc;
    memset(&tmLoc, 0, sizeof(tmLoc));
    localtime_r(&sec, &tmLoc);
    char buf[48];
    strftime(buf, sizeof(buf), "%b %d, %H:%M", &tmLoc);
    return [NSString stringWithUTF8String:buf];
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
        case LRSourceMeetingDual: return @"Meeting · Mic + System";
        case LRSourceMicrophone:
        default: return @"Microphone";
    }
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
    if (![segments count]) return @"";
    NSMutableArray *lines = [NSMutableArray arrayWithCapacity:[segments count]];
    for (LRTranscriptSegment *seg in segments) {
        [lines addObject:[seg formattedRowText]];
    }
    return [lines componentsJoinedByString:@"\n"];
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
        if (lrIsNoiseHallucination(body)) continue;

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
        return [NSDictionary dictionaryWithObjectsAndKeys:
            [NSNumber numberWithBool:YES], @"ready",
            @"whisper_cli", @"backend",
            lbl, @"label",
            cliPath, @"binary",
            modelPath, @"model_path",
            [NSNumber numberWithBool:hasRenderNode], @"use_gpu",
            nil];
    }

    return [NSDictionary dictionaryWithObjectsAndKeys:
        [NSNumber numberWithBool:NO], @"ready",
        @"unavailable", @"backend",
        @"Whisper model not installed", @"label",
        nil];
}

+ (NSArray *)runWhisperCLI:(NSString *)binary
                 modelPath:(NSString *)modelPath
                    useGPU:(BOOL)useGPU
                   wavPath:(NSString *)wavPath
                   speaker:(NSString *)speaker
                     error:(NSError **)outError {
    NSFileManager *fm = [NSFileManager defaultManager];
    if (![wavPath length] || ![fm fileExistsAtPath:wavPath]) {
        return [NSArray array];
    }

    NSTask *task = [[[NSTask alloc] init] autorelease];
    NSString *niceBin = [fm isExecutableFileAtPath:@"/usr/bin/nice"] ? @"/usr/bin/nice" : binary;
    NSMutableArray *args = [NSMutableArray array];
    if ([niceBin isEqualToString:@"/usr/bin/nice"]) {
        [args addObjectsFromArray:[NSArray arrayWithObjects:@"-n", @"15", binary, nil]];
    }
    // Cap CPU threads strictly to 6 per z16 thermal hygiene guidelines
    [args addObjectsFromArray:[NSArray arrayWithObjects:
        @"-m", modelPath,
        @"-t", @"6",
        @"-l", @"en",
        @"-np",
        @"-f", wavPath,
        nil]];
    if (!useGPU) {
        [args addObject:@"-ng"];
    }

    [task setLaunchPath:niceBin];
    [task setArguments:args];
    NSPipe *outPipe = [NSPipe pipe];
    NSPipe *errPipe = [NSPipe pipe];
    [task setStandardOutput:outPipe];
    [task setStandardError:errPipe];

    @try {
        [task launch];
    } @catch (NSException *ex) {
        if (outError) {
            *outError = [NSError errorWithDomain:@"LumenRecorder"
                                            code:50
                                        userInfo:[NSDictionary dictionaryWithObject:([ex reason] ?: @"Failed to launch whisper-cli")
                                                                             forKey:NSLocalizedDescriptionKey]];
        }
        return [NSArray array];
    }

    NSData *stdoutData = [[outPipe fileHandleForReading] readDataToEndOfFile];
    [task waitUntilExit];
    if ([task terminationStatus] != 0 && ![stdoutData length]) {
        NSData *stderrData = [[errPipe fileHandleForReading] readDataToEndOfFile];
        NSString *errText = [[[NSString alloc] initWithData:stderrData encoding:NSUTF8StringEncoding] autorelease];
        if (outError) {
            *outError = [NSError errorWithDomain:@"LumenRecorder"
                                            code:[task terminationStatus]
                                        userInfo:[NSDictionary dictionaryWithObject:(lrTrim(errText) ?: @"whisper-cli failed")
                                                                             forKey:NSLocalizedDescriptionKey]];
        }
        return [NSArray array];
    }

    NSString *rawOut = [[[NSString alloc] initWithData:stdoutData encoding:NSUTF8StringEncoding] autorelease];
    return LRParseWhisperTimestampedOutput(rawOut, speaker);
}

+ (NSArray *)fixtureSegmentsForRecording:(LRRecording *)recording {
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

+ (NSArray *)transcribeRecording:(LRRecording *)recording
                         inStore:(LRStore *)store
                     engineLabel:(NSString **)outEngineLabel
                           error:(NSError **)outError {
    if (!recording || !store) return [NSArray array];
    NSDictionary *backend = [self discoverBackend];
    NSString *label = [backend objectForKey:@"label"] ?: @"";
    if (outEngineLabel) *outEngineLabel = label;

    if (![[backend objectForKey:@"ready"] boolValue]) {
        return [NSArray array];
    }
    NSString *kind = [backend objectForKey:@"backend"];
    if ([kind isEqualToString:@"test"]) {
        return [self fixtureSegmentsForRecording:recording];
    }

    NSString *binary = [backend objectForKey:@"binary"];
    NSString *modelPath = [backend objectForKey:@"model_path"];
    BOOL useGPU = [[backend objectForKey:@"use_gpu"] boolValue];

    if ([recording source] == LRSourceMeetingDual) {
        NSString *micPath = [store micTrackPathForRecording:recording];
        NSString *sysPath = [store systemTrackPathForRecording:recording];
        NSFileManager *fm = [NSFileManager defaultManager];
        if ([micPath length] && [fm fileExistsAtPath:micPath] &&
            [sysPath length] && [fm fileExistsAtPath:sysPath]) {
            NSArray *micSegs = [self runWhisperCLI:binary modelPath:modelPath useGPU:useGPU
                                           wavPath:micPath speaker:@"You" error:outError];
            NSArray *sysSegs = [self runWhisperCLI:binary modelPath:modelPath useGPU:useGPU
                                           wavPath:sysPath speaker:@"System" error:NULL];
            return LRMergeDualChannelSegments(micSegs, sysSegs);
        }
    }

    NSString *speaker = ([recording source] == LRSourceSystemAudio) ? @"System" : @"You";
    NSString *wavPath = [store audioPathForRecording:recording];
    return [self runWhisperCLI:binary modelPath:modelPath useGPU:useGPU
                       wavPath:wavPath speaker:speaker error:outError];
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
            [task waitUntilExit];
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
    if (pipe(fds) != 0) return NO;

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
    int clo = fcntl(fds[0], F_GETFD, 0);
    if (clo >= 0) fcntl(fds[0], F_SETFD, clo | FD_CLOEXEC);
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
    }
    return self;
}

- (void)dealloc {
    [self cancelAndCleanup];
    [super dealloc];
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

- (NSArray *)waveformPeaksSnapshot {
    if (![peakHistory count]) return [NSArray array];
    if ([peakHistory count] <= LRWaveformBinCount) {
        return [[peakHistory copy] autorelease];
    }
    NSMutableArray *down = [NSMutableArray arrayWithCapacity:LRWaveformBinCount];
    NSUInteger total = [peakHistory count];
    for (NSUInteger b = 0; b < LRWaveformBinCount; b++) {
        NSUInteger st = (b * total) / LRWaveformBinCount;
        NSUInteger en = ((b + 1) * total) / LRWaveformBinCount;
        if (en <= st) en = MIN(total, st + 1);
        double maxV = 0.04;
        for (NSUInteger i = st; i < en; i++) {
            double v = [[peakHistory objectAtIndex:i] doubleValue];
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
    accumulatedSeconds = 0.0;
    currentLevel = 0.0;
    paused = NO;

    syntheticMode = !lrPulseServerLikelyAvailable();
    if (!syntheticMode) {
        if (![self openCaptureStreamsIfNeeded]) {
            syntheticMode = YES;
        }
    }

    active = YES;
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

- (void)drainPipe:(int)fd into:(NSMutableData *)buffer outPeak:(double *)outPeak {
    if (fd < 0 || !buffer) return;
    uint8_t chunk[8192];
    double maxP = 0.0;
    for (;;) {
        ssize_t n = read(fd, chunk, sizeof(chunk));
        if (n > 0) {
            if (!paused) {
                [buffer appendBytes:chunk length:(NSUInteger)n];
                double p = lrPeakFromPCMBytes(chunk, (NSUInteger)n);
                if (p > maxP) maxP = p;
            }
            continue;
        }
        if (n < 0 && errno == EINTR) continue;
        break;
    }
    if (outPeak) *outPeak = maxP;
}

- (void)mixDualBuffers {
    NSUInteger micSamples = [micPCM length] / 2;
    NSUInteger sysSamples = [sysPCM length] / 2;
    NSUInteger mixedDone = [mixedPCM length] / 2;
    NSUInteger ready = MIN(micSamples, sysSamples);
    if (ready <= mixedDone) return;

    const int16_t *mPtr = (const int16_t *)[micPCM bytes];
    const int16_t *sPtr = (const int16_t *)[sysPCM bytes];
    NSUInteger count = ready - mixedDone;
    NSMutableData *chunk = [NSMutableData dataWithLength:count * 2];
    int16_t *outPtr = (int16_t *)[chunk mutableBytes];
    for (NSUInteger i = 0; i < count; i++) {
        int32_t sum = (int32_t)mPtr[mixedDone + i] + (int32_t)sPtr[mixedDone + i];
        if (sum > 32767) sum = 32767;
        if (sum < -32768) sum = -32768;
        outPtr[i] = (int16_t)sum;
    }
    [mixedPCM appendData:chunk];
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
    [peakHistory addObject:[NSNumber numberWithDouble:currentLevel]];
}

- (void)pollTick:(NSTimer *)timer {
    (void)timer;
    if (!active) return;
    if (paused) {
        currentLevel = 0.0;
        if (micPipeFD >= 0) [self drainPipe:micPipeFD into:micPCM outPeak:NULL];
        if (sysPipeFD >= 0) [self drainPipe:sysPipeFD into:sysPCM outPeak:NULL];
        if ([delegate respondsToSelector:@selector(captureSession:didUpdateLevel:elapsedSeconds:)]) {
            [delegate captureSession:self didUpdateLevel:0.0 elapsedSeconds:[self elapsedSeconds]];
        }
        return;
    }

    if (syntheticMode) {
        [self appendSyntheticTick];
    } else {
        double pMic = 0.0, pSys = 0.0;
        if (micPipeFD >= 0) [self drainPipe:micPipeFD into:micPCM outPeak:&pMic];
        if (sysPipeFD >= 0) [self drainPipe:sysPipeFD into:sysPCM outPeak:&pSys];
        if (source == LRSourceMeetingDual) {
            [self mixDualBuffers];
        }
        double peak = MAX(pMic, pSys);
        currentLevel = peak;
        [peakHistory addObject:[NSNumber numberWithDouble:MAX(0.04, peak)]];
    }

    if ([delegate respondsToSelector:@selector(captureSession:didUpdateLevel:elapsedSeconds:)]) {
        [delegate captureSession:self didUpdateLevel:currentLevel elapsedSeconds:[self elapsedSeconds]];
    }
}

- (void)pause {
    if (!active || paused) return;
    [self pollTick:nil];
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
    LRPublishMicPrivacyLease(source);
}

static NSData *lrAlignedPCMData(NSData *raw, double fallbackDurationSec) {
    NSUInteger alignedLen = ([raw length] / 2) * 2;
    if (alignedLen >= 640) {
        return [raw subdataWithRange:NSMakeRange(0, alignedLen)];
    }
    NSUInteger count = MAX((NSUInteger)800, (NSUInteger)llround(MAX(0.5, fallbackDurationSec) * LRSampleRate));
    NSMutableData *zeros = [NSMutableData dataWithLength:count * 2];
    return zeros;
}

- (LRRecording *)stopWithTitle:(NSString *)customTitle
                       inStore:(LRStore *)store
                         error:(NSError **)outError {
    if (!active) return nil;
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

    double dur = MAX(0.5, accumulatedSeconds);
    NSData *finalMainPCM = nil;
    if (source == LRSourceMicrophone) {
        finalMainPCM = lrAlignedPCMData(micPCM, dur);
    } else if (source == LRSourceSystemAudio) {
        finalMainPCM = lrAlignedPCMData(sysPCM, dur);
    } else {
        [self mixDualBuffers];
        if ([mixedPCM length] >= 640) {
            finalMainPCM = lrAlignedPCMData(mixedPCM, dur);
        } else if ([micPCM length] >= [sysPCM length]) {
            finalMainPCM = lrAlignedPCMData(micPCM, dur);
        } else {
            finalMainPCM = lrAlignedPCMData(sysPCM, dur);
        }
    }

    NSUInteger mainSamples = [finalMainPCM length] / 2;
    double pcmDuration = (double)mainSamples / (double)LRSampleRate;
    if (pcmDuration > 0.25) dur = MAX(dur, pcmDuration);

    NSData *mainWav = LRBuildWAVDataFromPCM((const int16_t *)[finalMainPCM bytes], mainSamples, LRSampleRate);
    if (!LRWriteDataAtomically0600(mainWavPath, mainWav, outError)) {
        [self cancelAndCleanup];
        return nil;
    }

    if (source == LRSourceMeetingDual) {
        NSData *mData = lrAlignedPCMData(micPCM, dur);
        NSData *sData = lrAlignedPCMData(sysPCM, dur);
        NSData *mWav = LRBuildWAVDataFromPCM((const int16_t *)[mData bytes], [mData length] / 2, LRSampleRate);
        NSData *sWav = LRBuildWAVDataFromPCM((const int16_t *)[sData bytes], [sData length] / 2, LRSampleRate);
        LRWriteDataAtomically0600(micWavPath, mWav, NULL);
        LRWriteDataAtomically0600(sysWavPath, sWav, NULL);
    }

    NSTimeInterval now = [[NSDate date] timeIntervalSince1970];
    NSString *defaultPrefix = (source == LRSourceMeetingDual) ? @"Meeting"
                            : (source == LRSourceSystemAudio ? @"System Audio" : @"Voice Memo");
    NSString *resolvedTitle = lrStripControlChars(customTitle);
    if (![resolvedTitle length]) {
        resolvedTitle = [NSString stringWithFormat:@"%@ · %@", defaultPrefix, lrShortLocalDateFromEpoch(now)];
    }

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

    NSArray *peaks = [self waveformPeaksSnapshot];
    if (![peaks count]) {
        peaks = lrDownsamplePeaksFromPCM((const int16_t *)[finalMainPCM bytes], mainSamples, LRWaveformBinCount);
    }
    [rec setWaveformPeaks:peaks];

    [store addOrUpdateRecording:rec];
    [store save:NULL];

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
