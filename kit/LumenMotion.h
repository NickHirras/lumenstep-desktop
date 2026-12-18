// SPDX-License-Identifier: LGPL-2.1-or-later
#pragma once
#import "LumenTokens.h"
#import <Foundation/Foundation.h>
#include <time.h>

// Keep one zero-initialized value per animated property. Change command state
// immediately, start from the last painted value and redraw on each tick.
// The caller owns the frame clock. The last tick returns NO and still paints.
typedef struct {
    double value, start, destination;
    NSTimeInterval began, duration;
    LMMotionSpec spec;
} LMMotion;

static inline BOOL LMReducedMotion(void) {
    NSUserDefaults *defaults = [NSUserDefaults standardUserDefaults];
    return [defaults boolForKey:@"LumenReducedMotion"] ||
        [[[[NSProcessInfo processInfo] environment] objectForKey:@"LUMEN_REDUCED_MOTION"] boolValue];
}

static inline NSTimeInterval LMMotionNow(void) {
    struct timespec now;
    clock_gettime(CLOCK_MONOTONIC, &now);
    return now.tv_sec + now.tv_nsec / 1e9;
}

static inline double LMMotionCubic(double t, double a, double b) {
    double u = 1 - t;
    return t * (3 * u * (a * u + b * t) + t * t);
}

static inline double LMMotionProgress(LMMotionSpec spec, double elapsed) {
    if (elapsed <= 0) return 0;
    if (elapsed >= 1) return 1;
    // Solve x(t) for normalized time, then evaluate y(t). The settle curve
    // intentionally overshoots, so only clamp the input.
    double low = 0, high = 1;
    for (int i = 0; i < 20; i++) {
        double t = (low + high) / 2;
        if (LMMotionCubic(t, spec.x1, spec.x2) < elapsed) low = t;
        else high = t;
    }
    return LMMotionCubic((low + high) / 2, spec.y1, spec.y2);
}

static inline void LMMotionStart(LMMotion *motion, double destination,
                                 LMMotionSpec spec, BOOL reduced) {
    motion->start = motion->value;
    motion->destination = destination;
    motion->spec = spec;
    motion->began = LMMotionNow();
    motion->duration = reduced || destination == motion->start ? 0 : spec.milliseconds / 1000;
    if (!motion->duration) motion->value = destination;
}

static inline BOOL LMMotionTick(LMMotion *motion) {
    if (!motion->duration) return NO;
    double elapsed = (LMMotionNow() - motion->began) / motion->duration;
    if (elapsed >= 1) {
        motion->value = motion->destination;
        motion->duration = 0;
        return NO;
    }
    motion->value = motion->start + (motion->destination - motion->start)
        * LMMotionProgress(motion->spec, elapsed);
    return YES;
}
