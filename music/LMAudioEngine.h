// SPDX-License-Identifier: GPL-2.0-or-later
// Real multi-format audio playback engine for Lumen Music (libsndfile + PulseAudio).
// Output streaming pattern adapted from GNUstep Cynthiune Bundles/AO/ao.m
// (Copyright (C) 2002-2004 Wolfgang Sourdeau, 2012 Philippe Roussel, GPL-2.0-or-later).
#pragma once
#import <Foundation/Foundation.h>
#import "LMModels.h"

typedef enum {
    LMPlaybackStopped = 0,
    LMPlaybackPlaying,
    LMPlaybackPaused
} LMPlaybackState;

@class LMAudioEngine;

@protocol LMAudioEngineDelegate <NSObject>
@optional
- (void)audioEngineDidChangeState:(LMAudioEngine *)engine;
- (void)audioEngineDidFinishTrack:(LMAudioEngine *)engine;
- (void)audioEngine:(LMAudioEngine *)engine didEncounterError:(NSString *)message;
@end

@interface LMAudioEngine : NSObject {
    id<LMAudioEngineDelegate> delegate;
    LMTrack *currentTrack;
    LMPlaybackState state;
    float volume;      // 0.0 .. 1.0
    BOOL muted;
    double positionSeconds;
    double durationSeconds;
    float peakLevel;   // 0.0 .. 1.0 live scaled output peak
    float rmsLevel;    // 0.0 .. 1.0 live scaled output RMS
    unsigned long long framesRendered;
    NSString *activeDriverName, *liveTitle;
    BOOL usingNullFallback;
    void *impl;        // Private pthread/sndfile/PulseAudio state
}

- (id)init;
- (void)setDelegate:(id<LMAudioEngineDelegate>)aDelegate;
- (id<LMAudioEngineDelegate>)delegate;

- (BOOL)loadTrack:(LMTrack *)track autoPlay:(BOOL)autoPlay error:(NSString **)errorOut;
- (void)setPauseBoundary:(double)seconds;
- (BOOL)hasPauseBoundary;
- (void)setSpokenSpeed:(double)rate;
- (void)play;
- (void)pause;
- (void)togglePlayPause;
- (void)stop;
- (void)unload;
- (BOOL)seekToSeconds:(double)seconds;
- (void)seekByDelta:(double)deltaSeconds;

- (LMTrack *)currentTrack;
- (LMPlaybackState)state;
- (BOOL)isPlaying;
- (BOOL)isPaused;

- (float)volume;
- (void)setVolume:(float)vol;
- (BOOL)isMuted;
- (void)setMuted:(BOOL)flag;

- (double)positionSeconds;
- (double)durationSeconds;
- (float)peakLevel;
- (float)rmsLevel;
- (unsigned long long)framesRendered;
- (NSString *)activeDriverName;
- (BOOL)isUsingNullFallback;
- (NSString *)liveTitle;
- (BOOL)pollLiveTitle;

- (void)shutdown;
@end
