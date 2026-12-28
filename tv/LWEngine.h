// SPDX-License-Identifier: GPL-2.0-or-later
// Lumen Watch (IPTV) — GStreamer Live/VOD Stream Engine & Lossless DVR Stream Recorder.
#pragma once
#import <AppKit/AppKit.h>
#import "LWModels.h"

// Something is about to play. Poll often from here on.
extern NSString * const LWEngineWillBeginNotification;

typedef enum {
    LWPlayerStopped = 0,
    LWPlayerConnecting = 1,
    LWPlayerPlaying = 2,
    LWPlayerPaused = 3,
    LWPlayerError = 4
} LWPlayerState;

// Why nothing plays. The words for each are in LWProblem.inc.
typedef enum {
    LWProblemNone = 0,
    LWProblemOffline,
    LWProblemNotThere,
    LWProblemNotAllowed,
    LWProblemSlow,
    LWProblemFormat,
    LWProblemProtected,
    LWProblemDamaged,
    LWProblemMissingFile,
    LWProblemNoPermission,
    LWProblemWatch
} LWProblem;

NSString *LWProblemTitle(LWProblem problem, BOOL channel, NSString *name);
NSString *LWProblemAdvice(LWProblem problem, BOOL channel);
BOOL LWHasNetworkRoute(void);

typedef enum {
    LWAspectFit = 0,
    LWAspectFill = 1,
    LWAspect16By9 = 2,
    LWAspect4By3 = 3
} LWAspectMode;

typedef enum {
    LWEnginePollNone     = 0,
    LWEnginePollFrame    = (1 << 0),
    LWEnginePollPosition = (1 << 1),
    LWEnginePollState    = (1 << 2),
    LWEnginePollCaption  = (1 << 3)  // with LWEnginePollFrame: the words over the picture changed
} LWEnginePollFlags;

@interface LWTrackInfo : NSObject {
    NSInteger index;
    NSString *language;
    NSString *title;
    NSString *codec;
}
+ (LWTrackInfo *)trackWithIndex:(NSInteger)idx
                       language:(NSString *)lang
                          title:(NSString *)ttl
                          codec:(NSString *)cdc;
- (NSInteger)index;
- (NSString *)language;
- (NSString *)title;
- (NSString *)codec;
- (NSString *)displayLabel;
@end

NSString *LWRedactStreamURL(NSString *input);

@interface LWStreamEngine : NSObject {
    void *internalState;
    NSString *currentURI;
    NSString *userAgent;
    NSString *httpReferrer;
    NSString *deferredURI;
    NSString *deferredUserAgent;
    NSString *deferredReferrer;
    BOOL deferredIsLive;
    BOOL deferredAutoPlay;
    BOOL hasDeferredOpen;
    NSTimer *deferredOpenTimer;
    LWPlayerState state;
    BOOL liveStream;
    BOOL seekable;
    BOOL muted;
    double volume;
    double positionSeconds;
    double durationSeconds;
    int videoWidth;
    int videoHeight;
    unsigned long long framesRendered;
    NSBitmapImageRep *currentFrame;   // made from framePixels when someone asks for it
    unsigned char *framePixels;       // the newest picture as the decoder made it
    size_t frameCapacity;
    int frameWidth;
    int frameHeight;
    unsigned long long frameSerial;
    NSString *currentSubtitleText;
    NSString *errorMessage;
    NSString *videoCodec;
    NSString *audioCodec;
    NSMutableArray *audioTracks;
    NSMutableArray *subtitleTracks;
    NSInteger currentAudioTrack;
    NSInteger currentSubtitleTrack; // -1 means subtitles Off

    LWProblem problem;
    BOOL hasPlayed;          // this address has shown or sounded since it was opened
    BOOL waiting;            // playing, but nothing has arrived for a moment
    BOOL reopenOnPlay;       // dropped while paused: Play opens it again
    BOOL videoHidden;
    NSUInteger reconnects;   // attempts since it last played well
    double reconnectAt;      // monotonic, 0 when none is due
    double lastProgress;     // monotonic, when media last arrived
    double playingSince;
    NSInteger wantedAudioTrack, wantedSubtitleTrack; // chosen before a reconnection
}
+ (BOOL)isGStreamerAvailable;
+ (NSUInteger)pendingTeardownCount;
+ (NSUInteger)stuckTeardownCount;
+ (NSUInteger)activeTeardownWorkerCount;
+ (NSString *)lastStalledTeardownWarning;
+ (void)clearLastStalledTeardownWarning;
+ (BOOL)waitForPendingTeardownsWithTimeout:(double)timeoutSeconds;

- (BOOL)openURI:(NSString *)uriOrPath
      userAgent:(NSString *)ua
       referrer:(NSString *)ref
         isLive:(BOOL)isLive
       autoPlay:(BOOL)autoPlay;
- (void)play;
- (void)pause;
- (void)togglePlayPause;
- (void)stop;
- (BOOL)seekToSeconds:(double)seconds;
- (BOOL)seekAccuratelyToSeconds:(double)seconds;
- (BOOL)seekByDelta:(double)deltaSeconds;
// How long a channel may send nothing before Watch opens it again, and the first pause between attempts.
+ (void)setStallSeconds:(double)stall connectSeconds:(double)connect retrySeconds:(double)retry;
- (BOOL)simulateWedgedPipelineTeardownForTesting;
+ (void)releaseSimulatedWedgedTeardownsForTesting;

- (void)setVolume:(double)vol; // 0.0 .. 1.0
- (double)volume;
- (void)setMuted:(BOOL)flag;
- (BOOL)isMuted;

- (NSArray *)audioTracks;
- (NSInteger)currentAudioTrack;
- (void)selectAudioTrack:(NSInteger)trackIndex;

- (NSArray *)subtitleTracks;
- (NSInteger)currentSubtitleTrack;
- (void)selectSubtitleTrack:(NSInteger)trackIndex; // -1 disables subtitles

// Drain GStreamer bus, frame buffer, subtitle cues, and stream positions on main thread.
// pollEvents distinguishes high-rate frame/cue arrivals from 1 Hz clock ticks and state changes.
- (LWEnginePollFlags)pollEvents;
- (BOOL)poll;

- (NSString *)currentURI;
- (LWPlayerState)state;
- (BOOL)isPlaying;
- (BOOL)isPaused;
- (BOOL)isConnecting;
- (BOOL)isLiveStream;
- (BOOL)isSeekable;
- (double)positionSeconds;
- (double)durationSeconds;
- (int)videoWidth;
- (int)videoHeight;
- (unsigned long long)framesRendered;
- (NSBitmapImageRep *)currentFrame;
// The same picture for the compositor to show (kit/LumenPicture.h): rows from the top of blue, green,
// red and a byte that is not read, four times frameWidth to a row. NULL when there is none. The serial
// changes with every picture.
- (const unsigned char *)framePixels;
- (int)frameWidth;
- (int)frameHeight;
- (unsigned long long)frameSerial;
- (NSString *)currentSubtitleText;
// Set in LWPlayerError. errorMessage is the advice for problem.
- (LWProblem)problem;
- (NSString *)errorMessage;
// A live channel that dropped and is being opened again. The last picture stays in currentFrame.
- (BOOL)isReconnecting;
- (BOOL)isWaiting;
// While no window shows the picture, one frame a second is enough to keep the pipeline going.
- (void)setVideoHidden:(BOOL)hidden;
- (NSString *)videoCodec;
- (NSString *)audioCodec;
@end

@interface LWStreamRecorder : NSObject {
    NSTask *recordTask;
    NSPipe *stderrPipe;
    LWRecording *activeRecording;
    NSTimeInterval startMonotonic;
    NSMutableData *stderrTail;
    double lastSpaceCheck;
    unsigned long long minimumFreeBytes;
}
- (BOOL)isRecording;
// A recording ends by itself, kept and playable, before the disk is full.
- (void)setMinimumFreeBytes:(unsigned long long)bytes;
- (LWRecording *)activeRecording;

// Starts lossless MPEG-TS stream-copy DVR capture (`ffmpeg -c copy -f mpegts`) to outputDirectory.
- (LWRecording *)startRecordingChannel:(LWChannel *)channel
                          programTitle:(NSString *)programTitle
                             streamURI:(NSString *)uriOrPath
                             userAgent:(NSString *)ua
                              referrer:(NSString *)ref
                       outputDirectory:(NSString *)outputDir
                                 error:(NSString **)errorOut;

// Polls active recording file size, elapsed time, free space, and unexpected ffmpeg exit. A recording that
// ended early but has something in it is Completed, with errorMessage saying why it is short.
// Returns YES if active recording state or metrics updated.
- (BOOL)poll;

// Cleanly stops active recording (`SIGTERM` / wait) and marks recording Completed (or Canceled).
- (LWRecording *)stopRecordingCanceled:(BOOL)canceled;
@end
