// SPDX-License-Identifier: LGPL-2.1-or-later
// Measures how long an app's main run loop goes without turning, for tests.
// The shell calls an app "not responding" when it misses a ping for a few
// seconds. This finds the same stalls at a finer grain and says where the
// main thread was. The frames of a stall come before its line.
//
// The theme calls LMStallWatchStart() when it is put on, so every app that
// wears it is measured and none imports this file itself. It does nothing
// unless LUMEN_STALL_LOG names a file. That file then gets one line per stall:
//
//   stall START_MS LENGTH_MS      the loop turned again after LENGTH_MS
//   stuck START_MS LENGTH_MS      the loop has not turned for LENGTH_MS so far
//   seen                          the main thread was looked at; its frames follow
//   at MODULE(+OFFSET) ...        where it was, innermost first
//
// START_MS is milliseconds since the epoch. Only stalls of at least
// LUMEN_STALL_MS (default 100) are written. Resolve an `at` line with
// `addr2line -f -e MODULE OFFSET`.
#pragma once
#import <Foundation/Foundation.h>
#include <execinfo.h>
#include <fcntl.h>
#include <pthread.h>
#include <signal.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>
#include <unistd.h>

static int lmStallLog = -1;
static long long lmStallLimit = 100;
static volatile long long lmStallBeat;
static pthread_t lmStallMain;

static long long lmStallNow(void)
{
    struct timespec t;
    clock_gettime(CLOCK_REALTIME, &t);
    return (long long)t.tv_sec * 1000 + t.tv_nsec / 1000000;
}

@interface LMStallBeat : NSObject
+ (void)beat:(NSTimer *)timer;
@end
@implementation LMStallBeat
+ (void)beat:(NSTimer *)timer { (void)timer; lmStallBeat = lmStallNow(); }
@end

// Runs on the main thread when it next returns from the kernel. It may have
// interrupted malloc, so it only collects addresses. The watcher names them.
static void *lmStallFrames[48];
static volatile int lmStallFrameCount;
static void lmStallWhere(int number)
{
    (void)number;
    int saved = errno;
    if (!lmStallFrameCount) lmStallFrameCount = backtrace(lmStallFrames, 48);
    errno = saved;
}

static void lmStallWriteFrames(void)
{
    int count = lmStallFrameCount;
    if (!count) return;
    char **names = backtrace_symbols(lmStallFrames, count);
    (void)!write(lmStallLog, "seen\n", 5);
    for (int i = 2; names && i < count; i++) {
        (void)!write(lmStallLog, "at ", 3);
        (void)!write(lmStallLog, names[i], strlen(names[i]));
        (void)!write(lmStallLog, "\n", 1);
    }
    free(names);
    lmStallFrameCount = 0;
}

static void *lmStallWatcher(void *unused)
{
    (void)unused;
    char line[96];
    for (;;) {
        usleep(10000);
        long long beat = lmStallBeat, second = 0;
        if (lmStallNow() - beat < lmStallLimit) continue;
        pthread_kill(lmStallMain, SIGUSR2);
        // Wait for the loop to turn, then say how long it took.
        long long seen = lmStallNow() - beat;
        while (lmStallBeat == beat) {
            usleep(5000);
            lmStallWriteFrames();
            long long sofar = lmStallNow() - beat;
            // A long stall is seldom one call. Look again now and then, a few times.
            if (sofar - seen >= 60 && sofar < 1000) { seen = sofar; pthread_kill(lmStallMain, SIGUSR2); }
            if (sofar / 1000 == second) continue;
            second = sofar / 1000;
            int n = snprintf(line, sizeof line, "stuck %lld %lld\n", beat, sofar);
            (void)!write(lmStallLog, line, (size_t)n);
        }
        lmStallWriteFrames();
        int n = snprintf(line, sizeof line, "stall %lld %lld\n", beat, lmStallBeat - beat);
        (void)!write(lmStallLog, line, (size_t)n);
    }
    return NULL;
}

static void LMStallWatchStart(void)
{
    const char *path = getenv("LUMEN_STALL_LOG");
    if (!path || !path[0] || lmStallLog >= 0) return;
    lmStallLog = open(path, O_WRONLY | O_CREAT | O_APPEND | O_CLOEXEC, 0600);
    if (lmStallLog < 0) return;
    if (getenv("LUMEN_STALL_MS")) lmStallLimit = MAX(20, atoll(getenv("LUMEN_STALL_MS")));
    void *warm[2];
    backtrace(warm, 2); // Load the unwinder now, outside the signal handler.
    lmStallMain = pthread_self();
    struct sigaction action;
    memset(&action, 0, sizeof action);
    action.sa_handler = lmStallWhere;
    action.sa_flags = SA_RESTART;
    sigaction(SIGUSR2, &action, NULL);
    lmStallBeat = lmStallNow();
    NSTimer *timer = [NSTimer timerWithTimeInterval:0.02 target:[LMStallBeat class]
                                           selector:@selector(beat:) userInfo:nil repeats:YES];
    // Every mode the loop runs in while the app is alive: menus, drags and sheets too.
    for (NSString *mode in [NSArray arrayWithObjects:NSDefaultRunLoopMode, @"NSEventTrackingRunLoopMode",
                            @"NSModalPanelRunLoopMode", @"NSConnectionReplyMode", nil])
        [[NSRunLoop currentRunLoop] addTimer:timer forMode:mode];
    pthread_t watcher;
    pthread_create(&watcher, NULL, lmStallWatcher, NULL);
    pthread_detach(watcher);
}
