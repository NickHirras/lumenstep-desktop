// SPDX-License-Identifier: LGPL-2.1-or-later
#pragma once
#import <Foundation/Foundation.h>
#include <errno.h>
#include <sys/wait.h>
#include <unistd.h>

// Away from the main thread, wait for a program with LMTaskEnded and never
// with waitUntilExit.
//
// Each time a run loop turns, GNUstep collects every program that has ended.
// One that a launch on another thread has not registered yet is forgotten: its
// task says "running" for good, waitUntilExit never returns, and
// NSTaskDidTerminateNotification never comes. waitUntilExit turns a run loop
// too, so a wait on one thread can lose a program launched on another.
//
// LMTaskEnded turns no run loop. That keeps programs launched on the main
// thread safe, however their end is awaited. One launched on another thread can
// still be collected by the main run loop: then this returns NO, and nobody can
// say how the program ended. Ask again if it only read something. Never repeat
// a change.
//
// Read what the program writes first. Its pipes are closed here, because the
// notice of its end keeps the task until this thread ends.
static inline BOOL LMTaskEnded(NSTask *task) {
    BOOL ended = YES;
    for (int gone = 0; ended && [task isRunning]; usleep(5000)) {
        siginfo_t info = { 0 };
        // The run loop may be about to note the end, so allow it a second.
        if (waitid(P_PID, (id_t)[task processIdentifier], &info, WEXITED | WNOHANG | WNOWAIT) < 0 &&
            errno == ECHILD && ++gone > 200) ended = NO;
    }
    // The run loop hands the notice to this thread, which must still be there.
    if (![NSThread isMainThread]) usleep(5000);
    id ends[] = { [task standardOutput], [task standardError] };
    for (int i = 0; i < 2; i++)
        if ([ends[i] isKindOfClass:[NSPipe class]]) [[ends[i] fileHandleForReading] closeFile];
    return ended;
}
