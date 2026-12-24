// SPDX-License-Identifier: GPL-2.0-or-later
// Lumen Watch (IPTV) — GStreamer Live/VOD Stream Engine & Lossless DVR Stream Recorder.
#pragma once
#import <AppKit/AppKit.h>
#import "LWModels.h"

typedef enum {
    LWPlayerStopped = 0,
    LWPlayerConnecting = 1,
    LWPlayerPlaying = 2,
    LWPlayerPaused = 3,
    LWPlayerError = 4
} LWPlayerState;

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
    LWEnginePollState    = (1 << 2)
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
    NSBitmapImageRep *currentFrame;
    NSString *currentSubtitleText;
    NSString *errorMessage;
    NSString *videoCodec;
    NSString *audioCodec;
    NSMutableArray *audioTracks;
    NSMutableArray *subtitleTracks;
    NSInteger currentAudioTrack;
    NSInteger currentSubtitleTrack; // -1 means subtitles Off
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
- (NSString *)currentSubtitleText;
- (NSString *)errorMessage;
- (NSString *)videoCodec;
- (NSString *)audioCodec;
@end

@interface LWStreamRecorder : NSObject {
    NSTask *recordTask;
    NSPipe *stderrPipe;
    LWRecording *activeRecording;
    NSTimeInterval startMonotonic;
}
- (BOOL)isRecording;
- (LWRecording *)activeRecording;

// Starts lossless MPEG-TS stream-copy DVR capture (`ffmpeg -c copy -f mpegts`) to outputDirectory.
- (LWRecording *)startRecordingChannel:(LWChannel *)channel
                          programTitle:(NSString *)programTitle
                             streamURI:(NSString *)uriOrPath
                             userAgent:(NSString *)ua
                              referrer:(NSString *)ref
                       outputDirectory:(NSString *)outputDir
                                 error:(NSString **)errorOut;

// Polls active recording file size, elapsed time, and unexpected ffmpeg exit.
// Returns YES if active recording state or metrics updated.
- (BOOL)poll;

// Cleanly stops active recording (`SIGTERM` / wait) and marks recording Completed (or Canceled).
- (LWRecording *)stopRecordingCanceled:(BOOL)canceled;
@end
