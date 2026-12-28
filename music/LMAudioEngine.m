// SPDX-License-Identifier: GPL-2.0-or-later
// Real multi-format audio playback engine for Lumen Music (libsndfile + PulseAudio).
// Output streaming pattern adapted from GNUstep Cynthiune Bundles/AO/ao.m
// (Copyright (C) 2002-2004 Wolfgang Sourdeau, 2012 Philippe Roussel, GPL-2.0-or-later).

#import "LMAudioEngine.h"
#include "LMOutput.h"
#import "LMSource.h"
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

    GSubprocess *decoder;
    BOOL remote, live, streamError, cleanEnd;
    double speed, elapsed, timeout;
    SNDFILE *sf;
    SF_INFO sfinfo;
    LMOutput output;
    NSUInteger generation;
    BOOL aoIsNull;
    char driverName[256];

    LMPlaybackState state;
    float volume;
    BOOL muted;
    sf_count_t currentFrame;
    sf_count_t totalFrames, pauseFrame;
    BOOL boundaryReached;

    float peakLevel;
    float rmsLevel;
    unsigned long long framesRendered;
    BOOL trackFinishedNotified;
    LMAudioEngine *owner;
} LMAudioImpl;

static void closeStreamsLocked(LMAudioImpl *st) {
    closeOutput(&st->output,NO);
    stopWorker(&st->decoder);
    st->pauseFrame=0; st->boundaryReached=NO;
    st->remote=st->streamError=st->cleanEnd=NO;
    st->generation++;
    if (st->sf) {
        sf_close(st->sf);
        st->sf = NULL;
    }
    st->currentFrame = 0;
    st->totalFrames = 0;
    st->peakLevel = 0.0f;
    st->rmsLevel = 0.0f;
}

// Only the main thread starts a decoder. The playback thread never waits
// for the network or a subprocess while holding the engine lock.
static void startDecoder(LMAudioImpl *st, LMTrack *track) {
    stopWorker(&st->decoder);
    st->streamError=st->cleanEnd=NO;
    st->boundaryReached=NO;
    st->timeout=outputClock()+35;
    st->elapsed=st->currentFrame;
    st->decoder=sourceWorker([NSDictionary dictionaryWithObjectsAndKeys:
        @"decode",@"action",[track account]?:[NSDictionary dictionary],@"account",[track source],@"item",[track cacheDirectory],@"directory",
        [NSNumber numberWithDouble:st->currentFrame/48000.],@"start",
        [NSNumber numberWithDouble:st->live?1:st->speed],@"speed",nil]);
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
        while (!st->quitRequested && (st->state != LMPlaybackPlaying || (!st->sf && !st->remote))) {
            st->peakLevel = 0.0f;
            st->rmsLevel = 0.0f;
            pthread_cond_wait(&st->cond, &st->lock);
        }
        if (st->quitRequested) {
            pthread_mutex_unlock(&st->lock);
            break;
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

        int available = st->aoIsNull ? chunkFrames : writableFrames(&st->output,sampleRate,channels);
        if (!st->aoIsNull && st->output.label[0])
            snprintf(st->driverName,sizeof(st->driverName),"%s",st->output.label);
        if (available < 0) goto lost;
        if (!available && !st->output.drained) goto wait;
        sf_count_t readFrames=0;
        // Stop submitting audio at the chapter cut, even with buffered output
        // and a non-unit tempo. Drain only the frames already submitted.
        if (st->pauseFrame)
            available=MIN(available,MAX(0,ceil((st->pauseFrame-st->elapsed)/st->speed)));
        if (st->remote && !st->cleanEnd && available>0) {
            gssize bytes=readWorker(st->decoder,fbuf,MIN(chunkFrames,available)*8);
            if (bytes==-2 && outputClock()<st->timeout) goto wait;
            if (bytes<=0 || bytes%8>1) { st->streamError=YES; goto lost; }
            st->cleanEnd=bytes%8==1;
            readFrames=bytes/8;
            st->timeout=outputClock()+25;
        } else if (st->sf && !st->output.drained) {
            readFrames=sf_readf_float(st->sf,fbuf,MIN(chunkFrames,available));
        }
        float vol = st->muted ? 0.0f : st->volume;
        // Perceptual gain curve (0 -> 0, 1 -> 1, smooth mid-range)
        float gain = vol <= 0.0f ? 0.0f : powf(vol, 1.5f);
        BOOL isNull = st->aoIsNull;
        if (readFrames <= 0) {
            if (!isNull && !st->output.drained) {
                pa_operation *op = pa_stream_drain(st->output.stream,outputDrained,&st->output);
                if (!op) goto lost;
                pa_operation_unref(op);
                st->output.draining = YES;
                goto wait;
            }
            if (st->remote && st->live) { st->streamError=YES; goto lost; }
            if (st->pauseFrame) {
                st->currentFrame=st->pauseFrame;
                st->pauseFrame=0;
                st->state=LMPlaybackPaused;
                st->boundaryReached=YES;
                goto notify;
            }
            st->state = LMPlaybackStopped;
            st->currentFrame = st->totalFrames;
            st->trackFinishedNotified = YES;
            goto notify;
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

        if (!isNull && pa_stream_write(st->output.stream,pcm,totalSamples*sizeof(int16_t),
                                       NULL,0,PA_SEEK_RELATIVE)<0) {
            if (st->sf) sf_seek(st->sf,st->currentFrame,SEEK_SET);
            goto lost;
        }
        if (st->remote) {
            if (!st->live) {
                st->elapsed+=readFrames*st->speed;
                st->currentFrame=st->elapsed;
            }
        } else st->currentFrame += readFrames;
        st->framesRendered += (unsigned long long)readFrames;
        st->peakLevel = peak;
        st->rmsLevel = rms;
        pthread_mutex_unlock(&st->lock);

        if (isNull) sleepForFrames(readFrames,sampleRate);
        continue;
wait:
        pthread_mutex_unlock(&st->lock);
        sleepForFrames(1,200);
        continue;
lost:
        st->pauseFrame=0;
        st->state = LMPlaybackPaused;
        st->trackFinishedNotified = NO;
notify: {
        stopWorker(&st->decoder);
        closeOutput(&st->output, !st->trackFinishedNotified);
        NSAutoreleasePool *pool = [NSAutoreleasePool new];
        NSNumber *token = [NSNumber numberWithUnsignedInteger:st->generation];
        LMAudioEngine *owner = st->owner;
        pthread_mutex_unlock(&st->lock);
        [owner performSelectorOnMainThread:@selector(outputEnded:) withObject:token waitUntilDone:NO];
        [pool drain];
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
    st->speed = 1;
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
    [liveTitle release];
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

- (void)outputEnded:(NSNumber *)token {
    LMAudioImpl *st = impl;
    if (!st || st->generation != [token unsignedIntegerValue]) return;
    [self _syncSnapshotFromImpl];
    if (st->boundaryReached) {
        [self _notifyStateChanged];
    } else if (st->trackFinishedNotified) {
        if ([delegate respondsToSelector:@selector(audioEngineDidFinishTrack:)])
            [delegate audioEngineDidFinishTrack:self];
    } else {
        if ([delegate respondsToSelector:@selector(audioEngine:didEncounterError:)])
            [delegate audioEngine:self didEncounterError:st->streamError?
                ([[currentTrack source] objectForKey:@"server"]?@"Stream unavailable · Reconnect in Services or check server access":[currentTrack isBook]?@"Book unavailable · Restore the files or add the book again":@"Stream unavailable · Check your internet connection, then press Play"):[NSString stringWithFormat:
                @"%@ unavailable · Connect it or choose another output, then press Play",activeDriverName]];
        [self _notifyStateChanged];
    }
}

- (BOOL)loadTrack:(LMTrack *)track autoPlay:(BOOL)autoPlay error:(NSString **)errorOut {
    LMAudioImpl *st = (LMAudioImpl *)impl;
    if (!st || !track) return NO;

    if ([track isShow]) return NO;
    SF_INFO newInfo;
    memset(&newInfo, 0, sizeof(newInfo));
    SNDFILE *newSF = NULL;
    if ([track source]) {
        newInfo.channels=2; newInfo.samplerate=48000; newInfo.frames=[track duration]*48000;
    } else newSF=sf_open([[track path] fileSystemRepresentation], SFM_READ, &newInfo);
    if (![track source] && !newSF) {
        NSLog(@"LumenListen: %@ does not open: %s", [[track path] lastPathComponent], sf_strerror(NULL));
        NSString *msg = [[NSFileManager defaultManager] fileExistsAtPath:[track path]]
            ? [NSString stringWithFormat:@"“%@” can’t be played · The file is damaged or not music", [track title]]
            : [NSString stringWithFormat:@"“%@” isn’t there · Plug in its drive or restore the file", [track title]];
        if (errorOut) *errorOut = msg;
        if ([delegate respondsToSelector:@selector(audioEngine:didEncounterError:)]) {
            [delegate audioEngine:self didEncounterError:msg];
        }
        return NO;
    }

    const char *driver = getenv("LUMEN_MUSIC_AO_DRIVER");
    BOOL isNull = driver && strcmp(driver,"null")==0;

    pthread_mutex_lock(&st->lock);
    closeStreamsLocked(st);
    st->remote=[track source]!=nil; st->live=[track isStation];
    if (![track isSpoken]) st->speed=1;
    if (st->remote && autoPlay) startDecoder(st,track);
    st->framesRendered=0;
    st->sf = newSF;
    st->sfinfo = newInfo;
    st->aoIsNull = isNull;
    snprintf(st->driverName,sizeof(st->driverName),"%s",isNull?"Demo output":"Audio output");
    st->currentFrame = 0;
    st->totalFrames = newInfo.frames;
    st->trackFinishedNotified = NO;
    st->state = autoPlay ? LMPlaybackPlaying : LMPlaybackPaused;
    pthread_cond_broadcast(&st->cond);
    pthread_mutex_unlock(&st->lock);

    [liveTitle release]; liveTitle=nil;
    [track retain];
    [currentTrack release];
    currentTrack = track;
    [self _notifyStateChanged];
    return YES;
}

- (void)setPauseBoundary:(double)seconds {
    LMAudioImpl *st=impl;
    pthread_mutex_lock(&st->lock);
    sf_count_t frame=llround(seconds*48000);
    st->pauseFrame=[currentTrack isBook] && frame>st->currentFrame?MIN(st->totalFrames,frame):0;
    pthread_mutex_unlock(&st->lock);
}
- (BOOL)hasPauseBoundary {
    LMAudioImpl *st=impl;
    pthread_mutex_lock(&st->lock);
    BOOL active=st->pauseFrame>0;
    pthread_mutex_unlock(&st->lock);
    return active;
}
- (void)setSpokenSpeed:(double)rate {
    LMAudioImpl *st=impl;
    if (!st || rate<.5 || rate>3) return;
    pthread_mutex_lock(&st->lock);
    st->speed=rate;
    if (st->remote && !st->live && st->state==LMPlaybackPlaying) {
        closeOutput(&st->output,NO);
        st->generation++;
        startDecoder(st,currentTrack);
    }
    pthread_mutex_unlock(&st->lock);
}

- (void)play {
    LMAudioImpl *st = (LMAudioImpl *)impl;
    if (!st) return;
    pthread_mutex_lock(&st->lock);
    if (st->sf || st->remote) {
        if (st->currentFrame >= st->totalFrames && st->totalFrames > 0) {
            if (st->sf) sf_seek(st->sf,0,SEEK_SET);
            st->currentFrame = 0;
        }
        st->generation++;
        if (st->remote) startDecoder(st,currentTrack);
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
    st->generation++; st->pauseFrame=0;
    closeOutput(&st->output,YES);
    stopWorker(&st->decoder);
    if (st->sf || st->remote) {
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

- (void)unload {
    LMAudioImpl *st = impl;
    if (!st) return;
    pthread_mutex_lock(&st->lock);
    closeStreamsLocked(st);
    closeOutput(&st->output,YES);
    st->state = LMPlaybackStopped;
    pthread_mutex_unlock(&st->lock);
    [currentTrack release];
    currentTrack = nil;
    [self _notifyStateChanged];
}

- (void)stop {
    LMAudioImpl *st = (LMAudioImpl *)impl;
    if (!st) return;
    pthread_mutex_lock(&st->lock);
    st->generation++; st->pauseFrame=0;
    closeOutput(&st->output,YES);
    st->state = LMPlaybackStopped;
    stopWorker(&st->decoder);
    if (st->sf || st->remote) {
        if (st->sf) sf_seek(st->sf, 0, SEEK_SET);
        st->currentFrame = 0;
    }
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
    if (st->remote && !st->live && isfinite(seconds)) {
        closeOutput(&st->output,NO);
        st->pauseFrame=0;
        st->currentFrame=llround(MAX(0,MIN(st->totalFrames?st->totalFrames:48000LL*604800,seconds*48000)));
        st->generation++;
        if (st->state==LMPlaybackPlaying) startDecoder(st,currentTrack);
        ok=YES;
    } else if (st->sf && st->sfinfo.seekable && isfinite(seconds)) {
        sf_count_t target = MAX(0,MIN(st->totalFrames,seconds*st->sfinfo.samplerate));
        sf_count_t landed = sf_seek(st->sf,target,SEEK_SET);
        if (landed >= 0) {
            closeOutput(&st->output,NO);
            st->currentFrame = landed;
            st->generation++;
            ok = YES;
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
    if (durationSeconds > 0.0 && target > durationSeconds) target = durationSeconds;
    [self seekToSeconds:target];
}

- (LMTrack *)currentTrack { return currentTrack; }
- (NSString *)liveTitle { return [currentTrack isStation]?liveTitle:nil; }
- (BOOL)pollLiveTitle {
    if (![currentTrack isStation]) return NO;
    LMAudioImpl *st=impl;
    char buffer[4096];
    pthread_mutex_lock(&st->lock);
    GInputStream *pipe=st->decoder?g_subprocess_get_stderr_pipe(st->decoder):NULL;
    gssize n=pipe?g_pollable_input_stream_read_nonblocking(G_POLLABLE_INPUT_STREAM(pipe),
        buffer,sizeof(buffer)-1,NULL,NULL):0;
    pthread_mutex_unlock(&st->lock);
    if (n<=0) return NO;
    buffer[n]=0;
    NSString *text=[NSString stringWithUTF8String:buffer];
    for (NSString *line in [[text componentsSeparatedByString:@"\n"] reverseObjectEnumerator]) {
        if (![line hasPrefix:@"Title "]) continue;
        NSString *value=[line substringFromIndex:6];
        if ([value isEqual:liveTitle]) return NO;
        [liveTitle release]; liveTitle=[value length]?[value copy]:nil;
        return YES;
    }
    return NO;
}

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
