// SPDX-License-Identifier: GPL-2.0-or-later
// Real multi-format audio playback engine for Lumen Music (libsndfile + libao).
// Output streaming pattern adapted from GNUstep Cynthiune Bundles/AO/ao.m
// (Copyright (C) 2002-2004 Wolfgang Sourdeau, 2012 Philippe Roussel, GPL-2.0-or-later).

#import "LMAudioEngine.h"
#include <ao/ao.h>
#include <sndfile.h>
#include <pthread.h>
#include <math.h>
#include <stdint.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>

typedef struct {
    pthread_mutex_t lock;
    pthread_cond_t cond;
    pthread_t thread;
    BOOL threadRunning;
    BOOL quitRequested;

    SNDFILE *sf;
    SF_INFO sfinfo;
    ao_device *aoDev;
    BOOL aoIsNull;
    char driverName[64];

    LMPlaybackState state;
    float volume;
    BOOL muted;
    sf_count_t currentFrame;
    sf_count_t totalFrames;
    BOOL seekPending;
    sf_count_t seekTargetFrame;

    float peakLevel;
    float rmsLevel;
    unsigned long long framesRendered;
    BOOL trackFinishedNotified;
    LMAudioEngine *owner;
} LMAudioImpl;

static int gAOInitialized = 0;

static void ensureAOInit(void) {
    if (!gAOInitialized) {
        ao_initialize();
        gAOInitialized = 1;
    }
}

static void closeStreamsLocked(LMAudioImpl *st) {
    if (st->aoDev) {
        ao_close(st->aoDev);
        st->aoDev = NULL;
    }
    if (st->sf) {
        sf_close(st->sf);
        st->sf = NULL;
    }
    st->currentFrame = 0;
    st->totalFrames = 0;
    st->seekPending = NO;
    st->peakLevel = 0.0f;
    st->rmsLevel = 0.0f;
}

static ao_device *openAODevice(int sampleRate, int channels, BOOL *isNullOut, char *nameOut, size_t nameCap) {
    ensureAOInit();
    ao_sample_format fmt;
    memset(&fmt, 0, sizeof(fmt));
    fmt.bits = 16;
    fmt.channels = channels > 0 ? channels : 2;
    fmt.rate = sampleRate > 0 ? sampleRate : 44100;
    fmt.byte_format = AO_FMT_NATIVE;

    const char *forced = getenv("LUMEN_MUSIC_AO_DRIVER");
    if (forced && forced[0]) {
        int drv = ao_driver_id(forced);
        if (drv >= 0) {
            ao_device *dev = ao_open_live(drv, &fmt, NULL);
            if (dev) {
                ao_info *info = ao_driver_info(drv);
                snprintf(nameOut, nameCap, "%s", info && info->name ? info->name : forced);
                *isNullOut = (strcmp(forced, "null") == 0);
                return dev;
            }
        }
    }

    // Try default live output (PulseAudio / PipeWire / ALSA) first
    int defDrv = ao_default_driver_id();
    if (defDrv >= 0) {
        ao_info *info = ao_driver_info(defDrv);
        if (info && info->short_name && strcmp(info->short_name, "null") != 0) {
            ao_device *dev = ao_open_live(defDrv, &fmt, NULL);
            if (dev) {
                snprintf(nameOut, nameCap, "%s", info->name ? info->name : info->short_name);
                *isNullOut = NO;
                return dev;
            }
        }
    }

    // Try explicit pulse then alsa if default failed
    const char *candidates[] = { "pulse", "alsa", NULL };
    for (int i = 0; candidates[i]; i++) {
        int drv = ao_driver_id(candidates[i]);
        if (drv >= 0) {
            ao_device *dev = ao_open_live(drv, &fmt, NULL);
            if (dev) {
                ao_info *info = ao_driver_info(drv);
                snprintf(nameOut, nameCap, "%s", info && info->name ? info->name : candidates[i]);
                *isNullOut = NO;
                return dev;
            }
        }
    }

    // Graceful fallback to libao null sink (e.g. headless container without audio daemon)
    int nullDrv = ao_driver_id("null");
    if (nullDrv >= 0) {
        ao_device *dev = ao_open_live(nullDrv, &fmt, NULL);
        if (dev) {
            snprintf(nameOut, nameCap, "Headless Null Sink");
            *isNullOut = YES;
            return dev;
        }
    }

    snprintf(nameOut, nameCap, "Unavailable");
    *isNullOut = YES;
    return NULL;
}

static void sleepForFrames(sf_count_t frames, int sampleRate) {
    if (frames <= 0 || sampleRate <= 0) return;
    double secs = (double)frames / (double)sampleRate;
    if (secs > 0.25) secs = 0.25;
    struct timespec ts;
    ts.tv_sec = (time_t)secs;
    ts.tv_nsec = (long)((secs - (double)ts.tv_sec) * 1e9);
    nanosleep(&ts, NULL);
}

static void *audioThreadMain(void *arg) {
    LMAudioImpl *st = (LMAudioImpl *)arg;
    const sf_count_t chunkFrames = 1024;
    float *fbuf = NULL;
    int16_t *pcm = NULL;
    int allocChannels = 0;

    for (;;) {
        pthread_mutex_lock(&st->lock);
        while (!st->quitRequested && (st->state != LMPlaybackPlaying || !st->sf)) {
            st->peakLevel = 0.0f;
            st->rmsLevel = 0.0f;
            pthread_cond_wait(&st->cond, &st->lock);
        }
        if (st->quitRequested) {
            pthread_mutex_unlock(&st->lock);
            break;
        }

        if (st->seekPending && st->sf) {
            sf_count_t target = st->seekTargetFrame;
            if (target < 0) target = 0;
            if (st->totalFrames > 0 && target > st->totalFrames) target = st->totalFrames;
            sf_count_t landed = sf_seek(st->sf, target, SEEK_SET);
            if (landed >= 0) {
                st->currentFrame = landed;
            }
            st->seekPending = NO;
            st->trackFinishedNotified = NO;
        }

        int channels = st->sfinfo.channels > 0 ? st->sfinfo.channels : 2;
        int sampleRate = st->sfinfo.samplerate > 0 ? st->sfinfo.samplerate : 44100;
        if (channels != allocChannels) {
            free(fbuf);
            free(pcm);
            fbuf = (float *)malloc((size_t)(chunkFrames * channels) * sizeof(float));
            pcm = (int16_t *)malloc((size_t)(chunkFrames * channels) * sizeof(int16_t));
            allocChannels = channels;
        }

        sf_count_t readFrames = sf_readf_float(st->sf, fbuf, chunkFrames);
        float vol = st->muted ? 0.0f : st->volume;
        // Perceptual gain curve (0 -> 0, 1 -> 1, smooth mid-range)
        float gain = vol <= 0.0f ? 0.0f : powf(vol, 1.5f);
        ao_device *dev = st->aoDev;
        BOOL isNull = st->aoIsNull;

        if (readFrames <= 0) {
            st->state = LMPlaybackStopped;
            st->currentFrame = st->totalFrames;
            st->peakLevel = 0.0f;
            st->rmsLevel = 0.0f;
            BOOL notify = !st->trackFinishedNotified;
            st->trackFinishedNotified = YES;
            LMAudioEngine *owner = st->owner;
            pthread_mutex_unlock(&st->lock);
            if (notify && owner) {
                [owner performSelectorOnMainThread:@selector(_handleTrackFinishedFromThread)
                                        withObject:nil
                                     waitUntilDone:NO];
            }
            continue;
        }

        sf_count_t totalSamples = readFrames * channels;
        float peak = 0.0f;
        double sumSq = 0.0;
        for (sf_count_t i = 0; i < totalSamples; i++) {
            float s = fbuf[i] * gain;
            if (s > 1.0f) s = 1.0f;
            if (s < -1.0f) s = -1.0f;
            float a = fabsf(s);
            if (a > peak) peak = a;
            sumSq += (double)s * (double)s;
            pcm[i] = (int16_t)(s * 32767.0f);
        }
        float rms = (float)sqrt(sumSq / (double)(totalSamples > 0 ? totalSamples : 1));

        st->currentFrame += readFrames;
        st->framesRendered += (unsigned long long)readFrames;
        st->peakLevel = peak;
        st->rmsLevel = rms;
        pthread_mutex_unlock(&st->lock);

        if (dev) {
            ao_play(dev, (char *)pcm, (uint_32)(totalSamples * (sf_count_t)sizeof(int16_t)));
        }
        if (isNull || !dev) {
            sleepForFrames(readFrames, sampleRate);
        }
    }

    free(fbuf);
    free(pcm);
    return NULL;
}

@implementation LMAudioEngine

- (id)init {
    self = [super init];
    if (!self) return nil;
    LMAudioImpl *st = (LMAudioImpl *)calloc(1, sizeof(LMAudioImpl));
    pthread_mutex_init(&st->lock, NULL);
    pthread_cond_init(&st->cond, NULL);
    st->volume = 0.80f;
    st->muted = NO;
    st->state = LMPlaybackStopped;
    st->owner = self;
    snprintf(st->driverName, sizeof(st->driverName), "Ready");
    if (pthread_create(&st->thread, NULL, audioThreadMain, st) == 0) {
        st->threadRunning = YES;
    }
    impl = st;
    volume = 0.80f;
    muted = NO;
    state = LMPlaybackStopped;
    activeDriverName = [@"Ready" copy];
    return self;
}

- (void)dealloc {
    [self shutdown];
    [currentTrack release];
    [activeDriverName release];
    [super dealloc];
}

- (void)shutdown {
    LMAudioImpl *st = (LMAudioImpl *)impl;
    if (!st) return;
    pthread_mutex_lock(&st->lock);
    st->quitRequested = YES;
    st->owner = nil;
    pthread_cond_broadcast(&st->cond);
    pthread_mutex_unlock(&st->lock);
    if (st->threadRunning) {
        pthread_join(st->thread, NULL);
        st->threadRunning = NO;
    }
    pthread_mutex_lock(&st->lock);
    closeStreamsLocked(st);
    pthread_mutex_unlock(&st->lock);
    pthread_cond_destroy(&st->cond);
    pthread_mutex_destroy(&st->lock);
    free(st);
    impl = NULL;
}

- (void)setDelegate:(id<LMAudioEngineDelegate>)aDelegate { delegate = aDelegate; }
- (id<LMAudioEngineDelegate>)delegate { return delegate; }

- (void)_syncSnapshotFromImpl {
    LMAudioImpl *st = (LMAudioImpl *)impl;
    if (!st) return;
    pthread_mutex_lock(&st->lock);
    state = st->state;
    int sr = st->sfinfo.samplerate > 0 ? st->sfinfo.samplerate : 44100;
    positionSeconds = (double)st->currentFrame / (double)sr;
    durationSeconds = st->totalFrames > 0 ? (double)st->totalFrames / (double)sr : [currentTrack duration];
    peakLevel = st->peakLevel;
    rmsLevel = st->rmsLevel;
    framesRendered = st->framesRendered;
    usingNullFallback = st->aoIsNull;
    NSString *drv = [NSString stringWithUTF8String:st->driverName];
    pthread_mutex_unlock(&st->lock);
    if (drv && ![drv isEqualToString:activeDriverName]) {
        [activeDriverName release];
        activeDriverName = [drv copy];
    }
}

- (void)_notifyStateChanged {
    [self _syncSnapshotFromImpl];
    if ([delegate respondsToSelector:@selector(audioEngineDidChangeState:)]) {
        [delegate audioEngineDidChangeState:self];
    }
}

- (void)_handleTrackFinishedFromThread {
    [self _syncSnapshotFromImpl];
    if ([delegate respondsToSelector:@selector(audioEngineDidFinishTrack:)]) {
        [delegate audioEngineDidFinishTrack:self];
    }
}

- (BOOL)loadTrack:(LMTrack *)track autoPlay:(BOOL)autoPlay error:(NSString **)errorOut {
    LMAudioImpl *st = (LMAudioImpl *)impl;
    if (!st || !track) return NO;

    const char *cpath = [[track path] fileSystemRepresentation];
    SF_INFO newInfo;
    memset(&newInfo, 0, sizeof(newInfo));
    SNDFILE *newSF = sf_open(cpath, SFM_READ, &newInfo);
    if (!newSF) {
        NSString *msg = [NSString stringWithFormat:@"Could not open audio file: %s",
            sf_strerror(NULL)];
        if (errorOut) *errorOut = msg;
        if ([delegate respondsToSelector:@selector(audioEngine:didEncounterError:)]) {
            [delegate audioEngine:self didEncounterError:msg];
        }
        return NO;
    }

    BOOL isNull = NO;
    char drvName[64] = {0};
    ao_device *newAO = openAODevice(newInfo.samplerate, newInfo.channels, &isNull, drvName, sizeof(drvName));

    pthread_mutex_lock(&st->lock);
    closeStreamsLocked(st);
    st->sf = newSF;
    st->sfinfo = newInfo;
    st->aoDev = newAO;
    st->aoIsNull = isNull;
    snprintf(st->driverName, sizeof(st->driverName), "%s", drvName);
    st->currentFrame = 0;
    st->totalFrames = newInfo.frames;
    st->seekPending = NO;
    st->trackFinishedNotified = NO;
    st->state = autoPlay ? LMPlaybackPlaying : LMPlaybackPaused;
    pthread_cond_broadcast(&st->cond);
    pthread_mutex_unlock(&st->lock);

    [track retain];
    [currentTrack release];
    currentTrack = track;
    [self _notifyStateChanged];
    return YES;
}

- (void)play {
    LMAudioImpl *st = (LMAudioImpl *)impl;
    if (!st) return;
    pthread_mutex_lock(&st->lock);
    if (st->sf) {
        if (st->currentFrame >= st->totalFrames && st->totalFrames > 0) {
            st->seekTargetFrame = 0;
            st->seekPending = YES;
        }
        st->state = LMPlaybackPlaying;
        st->trackFinishedNotified = NO;
        pthread_cond_broadcast(&st->cond);
    }
    pthread_mutex_unlock(&st->lock);
    [self _notifyStateChanged];
}

- (void)pause {
    LMAudioImpl *st = (LMAudioImpl *)impl;
    if (!st) return;
    pthread_mutex_lock(&st->lock);
    if (st->state == LMPlaybackPlaying) {
        st->state = LMPlaybackPaused;
    }
    pthread_mutex_unlock(&st->lock);
    [self _notifyStateChanged];
}

- (void)togglePlayPause {
    [self _syncSnapshotFromImpl];
    if (state == LMPlaybackPlaying) [self pause];
    else if (currentTrack) [self play];
}

- (void)stop {
    LMAudioImpl *st = (LMAudioImpl *)impl;
    if (!st) return;
    pthread_mutex_lock(&st->lock);
    st->state = LMPlaybackStopped;
    if (st->sf) {
        sf_seek(st->sf, 0, SEEK_SET);
        st->currentFrame = 0;
    }
    st->seekPending = NO;
    st->peakLevel = 0.0f;
    st->rmsLevel = 0.0f;
    pthread_mutex_unlock(&st->lock);
    [self _notifyStateChanged];
}

- (BOOL)seekToSeconds:(double)seconds {
    LMAudioImpl *st = (LMAudioImpl *)impl;
    if (!st) return NO;
    BOOL ok = NO;
    pthread_mutex_lock(&st->lock);
    if (st->sf && st->sfinfo.samplerate > 0) {
        if (seconds < 0.0) seconds = 0.0;
        sf_count_t target = (sf_count_t)(seconds * (double)st->sfinfo.samplerate);
        if (st->totalFrames > 0 && target > st->totalFrames) target = st->totalFrames;
        if (st->state == LMPlaybackPlaying) {
            st->seekTargetFrame = target;
            st->seekPending = YES;
            st->currentFrame = target;
            ok = YES;
        } else {
            sf_count_t landed = sf_seek(st->sf, target, SEEK_SET);
            if (landed >= 0) {
                st->currentFrame = landed;
                ok = YES;
            }
        }
    }
    pthread_mutex_unlock(&st->lock);
    [self _syncSnapshotFromImpl];
    return ok;
}

- (void)seekByDelta:(double)deltaSeconds {
    [self _syncSnapshotFromImpl];
    double target = positionSeconds + deltaSeconds;
    if (target < 0.0) target = 0.0;
    if (durationSeconds > 0.0 && target > durationSeconds) target = durationSeconds - 0.5;
    [self seekToSeconds:target];
}

- (LMTrack *)currentTrack { return currentTrack; }

- (LMPlaybackState)state {
    [self _syncSnapshotFromImpl];
    return state;
}

- (BOOL)isPlaying { return [self state] == LMPlaybackPlaying; }
- (BOOL)isPaused { return [self state] == LMPlaybackPaused; }

- (float)volume { return volume; }

- (void)setVolume:(float)vol {
    if (vol < 0.0f) vol = 0.0f;
    if (vol > 1.0f) vol = 1.0f;
    volume = vol;
    LMAudioImpl *st = (LMAudioImpl *)impl;
    if (st) {
        pthread_mutex_lock(&st->lock);
        st->volume = vol;
        pthread_mutex_unlock(&st->lock);
    }
}

- (BOOL)isMuted { return muted; }

- (void)setMuted:(BOOL)flag {
    muted = flag;
    LMAudioImpl *st = (LMAudioImpl *)impl;
    if (st) {
        pthread_mutex_lock(&st->lock);
        st->muted = flag;
        pthread_mutex_unlock(&st->lock);
    }
}

- (double)positionSeconds { [self _syncSnapshotFromImpl]; return positionSeconds; }
- (double)durationSeconds { [self _syncSnapshotFromImpl]; return durationSeconds; }
- (float)peakLevel { [self _syncSnapshotFromImpl]; return peakLevel; }
- (float)rmsLevel { [self _syncSnapshotFromImpl]; return rmsLevel; }
- (unsigned long long)framesRendered { [self _syncSnapshotFromImpl]; return framesRendered; }
- (NSString *)activeDriverName { [self _syncSnapshotFromImpl]; return activeDriverName; }
- (BOOL)isUsingNullFallback { [self _syncSnapshotFromImpl]; return usingNullFallback; }

@end
