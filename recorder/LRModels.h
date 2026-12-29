// SPDX-License-Identifier: GPL-2.0-or-later
// Lumen Recorder data models, 0700/0600 private persistence, dual-channel
// PulseAudio/PipeWire capture, sample-accurate playback, and local Whisper
// transcription.
#pragma once
#import <Foundation/Foundation.h>

typedef enum {
    LRSourceMicrophone = 0,
    LRSourceSystemAudio = 1,
    LRSourceMeetingDual = 2
} LRCaptureSource;

NSString *LRCaptureSourceKey(LRCaptureSource source);
LRCaptureSource LRCaptureSourceFromString(NSString *raw);
NSString *LRCaptureSourceDisplayLabel(LRCaptureSource source);
NSString *LRDefaultRecordingTitle(LRCaptureSource source, NSTimeInterval time);

NSString *LRFormatTimestamp(double seconds);
double LRParseTimestampString(NSString *timestamp);

NSString *LRDefaultDataDirectory(void);
BOOL LRWriteDataAtomically0600(NSString *path, NSData *data, NSError **outError);
BOOL LREnsureDirectory0700(NSString *path, NSError **outError);

// Microphone privacy lease helpers ($LUMEN_RUN/lumen-recorder-mic.json, 0600).
NSArray *LRMicPrivacyLeasePaths(void);
BOOL LRPublishMicPrivacyLease(LRCaptureSource source);
void LRReleaseMicPrivacyLease(void);
BOOL LRMicPrivacyLeaseExists(void);

@interface LRTranscriptSegment : NSObject <NSCopying> {
    NSString *segmentId;
    double startSeconds;
    double endSeconds;
    NSString *speaker; // @"You" or @"System"
    NSString *text;
}
+ (instancetype)segmentWithId:(NSString *)segId
                        start:(double)startSec
                          end:(double)endSec
                      speaker:(NSString *)spk
                         text:(NSString *)body;
+ (instancetype)segmentFromDictionary:(NSDictionary *)dict fallbackIndex:(NSUInteger)idx;
- (NSDictionary *)dictionaryRepresentation;

- (NSString *)segmentId;
- (void)setSegmentId:(NSString *)value;
- (double)startSeconds;
- (void)setStartSeconds:(double)value;
- (double)endSeconds;
- (void)setEndSeconds:(double)value;
- (NSString *)speaker;
- (void)setSpeaker:(NSString *)value;
- (NSString *)text;
- (void)setText:(NSString *)value;

- (NSString *)formattedTimestamp;
- (NSString *)formattedRowText;      // "00:12 · [You] ..."
- (NSString *)formattedMCPText;      // "[00:12] [You] ..."
- (NSString *)formattedMarkdownLine; // "- **00:12** · **[You]** ..."
@end

@interface LRRecording : NSObject <NSCopying> {
    NSString *recordingId;
    NSString *title;
    NSTimeInterval createdAt;
    NSString *createdISO;
    double durationSeconds;
    LRCaptureSource source;
    NSString *audioFilename;
    NSString *micFilename;
    NSString *systemFilename;
    NSString *transcriptionStatus; // @"completed", @"transcribing", @"none", @"language", @"failed", @"canceled"
    NSString *engineLabel;
    NSArray *waveformPeaks;        // NSArray of NSNumber (0.0 .. 1.0)
    NSArray *segments;             // NSArray of LRTranscriptSegment
}
+ (instancetype)recordingFromDictionary:(NSDictionary *)dict;
- (NSDictionary *)dictionaryRepresentation;
- (NSDictionary *)mcpSummaryDictionary;

- (NSString *)recordingId;
- (void)setRecordingId:(NSString *)value;
- (NSString *)title;
- (void)setTitle:(NSString *)value;
- (NSTimeInterval)createdAt;
- (void)setCreatedAt:(NSTimeInterval)value;
- (NSString *)createdISO;
- (void)setCreatedISO:(NSString *)value;
- (double)durationSeconds;
- (void)setDurationSeconds:(double)value;
- (LRCaptureSource)source;
- (void)setSource:(LRCaptureSource)value;
- (NSString *)audioFilename;
- (void)setAudioFilename:(NSString *)value;
- (NSString *)micFilename;
- (void)setMicFilename:(NSString *)value;
- (NSString *)systemFilename;
- (void)setSystemFilename:(NSString *)value;
- (NSString *)transcriptionStatus;
- (void)setTranscriptionStatus:(NSString *)value;
- (NSString *)engineLabel;
- (void)setEngineLabel:(NSString *)value;
- (NSArray *)waveformPeaks;
- (void)setWaveformPeaks:(NSArray *)value;
- (NSArray *)segments;
- (void)setSegments:(NSArray *)value;

- (NSString *)formattedDuration;
- (NSString *)formattedDateShort;
- (NSString *)subtitleSummary;
- (BOOL)matchesSearchQuery:(NSString *)query;
- (NSIndexSet *)matchingSegmentIndicesForQuery:(NSString *)query;
- (NSUInteger)segmentIndexAtSeconds:(double)seconds;
- (NSString *)plainTranscriptText;
- (NSString *)plainTranscriptTextWithLimit:(NSUInteger)limit; // nil if it won't fit
- (NSString *)mcpBoundedTranscriptWithMaxBytes:(NSUInteger)maxBytes truncated:(BOOL *)outTruncated;
- (NSString *)markdownDocument;
@end

@interface LRStore : NSObject {
    NSString *dataDirectory;
    NSString *recordingsDirectory;
    NSString *indexPath;
    NSMutableArray *recordings; // sorted newest-first
}
- (instancetype)initWithDataDirectory:(NSString *)dirPath;
- (NSString *)dataDirectory;
- (NSString *)recordingsDirectory;
- (NSString *)indexPath;

- (BOOL)reload;
// Lists recordings left on disk by a Recorder that ended without saving them.
- (NSUInteger)recoverUnsavedRecordings;
- (BOOL)save:(NSError **)outError;
- (void)seedDemoRecordingsIfNeeded:(BOOL)forceDemo;

- (NSArray *)allRecordings;
- (NSArray *)recordingsMatchingQuery:(NSString *)query;
- (LRRecording *)recordingForId:(NSString *)recId;
- (LRRecording *)resolveRecordingByIdOrQuery:(NSString *)idOrQuery;

- (void)addOrUpdateRecording:(LRRecording *)recording;
- (BOOL)renameRecordingWithId:(NSString *)recId title:(NSString *)newTitle;
- (BOOL)deleteRecordingWithId:(NSString *)recId;

- (NSString *)audioPathForRecording:(LRRecording *)recording;
- (NSString *)micTrackPathForRecording:(LRRecording *)recording;
- (NSString *)systemTrackPathForRecording:(LRRecording *)recording;
- (NSString *)writeScratchMarkdownForRecording:(LRRecording *)recording error:(NSError **)outError;
@end

// Whisper output parsing & deterministic dual-channel [You] / [System] merging.
NSArray *LRParseWhisperTimestampedOutput(NSString *rawOutput, NSString *speaker);
BOOL LRIsOtherLanguageMarker(NSString *text);
NSArray *LRParseWhisperJSONOutput(NSData *jsonData, NSString *speaker);
NSArray *LRMergeDualChannelSegments(NSArray *micSegments, NSArray *systemSegments);

@interface LRTranscriber : NSObject
+ (NSDictionary *)discoverBackend;
@end

@class LRTranscription;
// Both arrive on the main thread.
@protocol LRTranscriptionDelegate <NSObject>
- (void)transcriptionDidProgress:(LRTranscription *)job;
- (void)transcriptionDidFinish:(LRTranscription *)job;
@end

// Turns one recording into words on its own thread. Everything it needs is
// taken from the store when it is made, so the thread never touches it.
@interface LRTranscription : NSObject {
    id<LRTranscriptionDelegate> delegate; // non-owning
    LRRecording *recording;               // a private copy
    NSArray *tracks;                      // { path, speaker }
    NSDictionary *backend;
    NSArray *segments;
    NSLock *lock;                         // guards child and cancelled
    pid_t child;
    BOOL cancelled, started, failed;
    BOOL otherLanguage;                   // an English-only model heard another language
    int percent;                          // main thread
    int reported;                         // worker thread
}
- (instancetype)initWithRecording:(LRRecording *)rec
                            store:(LRStore *)store
                          backend:(NSDictionary *)transcriber;
- (void)setDelegate:(id<LRTranscriptionDelegate>)del;
- (NSString *)recordingId;
- (BOOL)isStarted;
- (int)percent;
- (NSArray *)segments;
- (NSString *)engineLabel;
- (BOOL)failed;
- (BOOL)heardAnotherLanguage;
- (void)start;
- (void)cancel; // ends the program and returns at once
@end

// Build a valid 0600 16 kHz mono s16le WAV file from PCM samples (or synthesize a gentle tone).
NSData *LRBuildWAVDataFromPCM(const int16_t *samples, NSUInteger sampleCount, uint32_t sampleRate);
BOOL LRWriteSyntheticWAV0600(NSString *path, double durationSeconds, double baseFreqHz, NSArray **outPeaks);

@class LRCaptureSession;
@protocol LRCaptureSessionDelegate <NSObject>
@optional
- (void)captureSession:(LRCaptureSession *)session
        didUpdateLevel:(double)peakLevel
        elapsedSeconds:(double)elapsed;
// The microphone went away or the disk filled. Stop to keep what there is.
- (void)captureSessionWasInterrupted:(LRCaptureSession *)session;
@end

@interface LRCaptureSession : NSObject {
    id<LRCaptureSessionDelegate> delegate; // non-owning
    LRCaptureSource source;
    BOOL active;
    BOOL paused;
    BOOL syntheticMode;
    NSString *recordingId;
    NSString *mainWavPath;
    NSString *micWavPath;
    NSString *sysWavPath;

    int micPipeFD;
    pid_t micPid;
    int sysPipeFD;
    pid_t sysPid;

    // Only what is not yet written (and, in a meeting, not yet mixed).
    NSMutableData *micPCM;
    NSMutableData *sysPCM;
    NSMutableData *mixedPCM;
    NSUInteger micDropped, sysDropped, mixedDropped; // bytes gone from the front
    BOOL micQuiet, sysQuiet; // a meeting side being filled with silence
    NSMutableArray *peakHistory;
    NSUInteger peakStride, peakCount;
    double peakPending;

    NSTimer *pollTimer;
    double currentLevel;
    double accumulatedSeconds;
    NSTimeInterval segmentStartedMono;

    // The files are written while recording, so what was heard survives.
    int mainFD, micFD, sysFD;
    NSUInteger mainWritten, micWritten, sysWritten;
    NSTimeInterval lastSynced, lastHeardMono;
    BOOL stopping;
    NSString *interruption; // why recording cannot go on, in plain words
}
- (void)setDelegate:(id<LRCaptureSessionDelegate>)del;
- (id<LRCaptureSessionDelegate>)delegate;
- (BOOL)isActive;
- (BOOL)isPaused;
- (LRCaptureSource)source;
- (NSString *)recordingId;
- (double)elapsedSeconds;
- (double)currentLevel;
- (NSArray *)waveformPeaksSnapshot;
- (NSUInteger)bufferedBytes;
// Set when the recording stopped on its own or was not all kept.
- (NSString *)interruption;

- (BOOL)startWithSource:(LRCaptureSource)captureSource
                inStore:(LRStore *)store
            recordingId:(NSString *)recId
                  error:(NSError **)outError;
- (void)pause;
- (void)resume;
- (LRRecording *)stopWithTitle:(NSString *)customTitle
                       inStore:(LRStore *)store
                         error:(NSError **)outError;
- (void)cancelAndCleanup;
@end

@class LRPlayer;
@protocol LRPlayerDelegate <NSObject>
@optional
- (void)playerDidUpdatePosition:(LRPlayer *)player;
- (void)playerDidFinishPlaying:(LRPlayer *)player;
@end

@interface LRPlayer : NSObject {
    id<LRPlayerDelegate> delegate; // non-owning
    NSString *loadedRecordingId;
    NSString *loadedAudioPath;
    NSArray *loadedPeaks;
    double durationSeconds;
    double positionSeconds;
    BOOL playing;

    pid_t playPid;
    NSTimer *tickTimer;
    NSTimeInterval playStartedMono;
    double playStartOffset;
}
- (void)setDelegate:(id<LRPlayerDelegate>)del;
- (id<LRPlayerDelegate>)delegate;
- (NSString *)loadedRecordingId;
- (double)durationSeconds;
- (double)positionSeconds;
- (BOOL)isPlaying;
- (double)currentPlaybackLevel;

- (void)loadRecording:(LRRecording *)recording audioPath:(NSString *)audioPath;
- (void)play;
- (void)pause;
- (void)togglePlayPause;
- (void)stop;
- (void)seekToSeconds:(double)seconds;
- (void)skipBySeconds:(double)deltaSeconds;
@end
