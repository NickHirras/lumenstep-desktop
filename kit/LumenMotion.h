// SPDX-License-Identifier: LGPL-2.1-or-later
#pragma once
#import "LumenTokens.h"
#import <AppKit/AppKit.h>
#include <time.h>
#include <math.h>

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

// A critically damped, normalized track. Keep velocity in track lengths per
// second. Integrating from elapsed time avoids frame-rate dependent friction.
typedef struct {
    double value, velocity, destination;
    NSTimeInterval updated, end;
} LMSpring;

static inline BOOL LMSpringAdvanceAtRate(LMSpring *spring, NSTimeInterval now, double rate) {
    if (!spring->end) return NO;
    if (now >= spring->end) {
        spring->value = spring->destination;
        spring->velocity = spring->end = 0;
        return NO;
    }
    double t = MAX(0, now - spring->updated);
    double offset = spring->value - spring->destination;
    double speed = spring->velocity + rate * offset;
    double decay = exp(-rate * t);
    spring->value = spring->destination + (offset + speed * t) * decay;
    spring->velocity = (spring->velocity - rate * speed * t) * decay;
    spring->updated = now;
    return YES;
}

static inline BOOL LMSpringAdvance(LMSpring *spring, NSTimeInterval now) {
    return LMSpringAdvanceAtRate(spring, now, LMSpringFrequency);
}

static inline void LMSpringTarget(LMSpring *spring, double destination,
                                  NSTimeInterval now, BOOL reduced) {
    LMSpringAdvance(spring, now);
    if (reduced) {
        *spring = (LMSpring){.value=destination, .destination=destination};
    } else if (spring->destination != destination) {
        spring->destination = destination;
        spring->updated = now;
        spring->end = now + LMSpringSettleMs / 1000;
    }
}

// Independent physical edges let the selection stretch into the new slot.
// A reversal swaps the rates, retaining each edge's position and velocity.
typedef struct { LMSpring left, right; BOOL forward; } LMMarkSpring;

static inline BOOL LMMarkAdvance(LMMarkSpring *mark, NSTimeInterval now) {
    BOOL forward = mark->forward;
    BOOL moving = LMSpringAdvanceAtRate(&mark->left, now, forward ? LMSpringMarkTrail : LMSpringMarkLead);
    moving |= LMSpringAdvanceAtRate(&mark->right, now, forward ? LMSpringMarkLead : LMSpringMarkTrail);
    return moving;
}

// Use absolute edges for multi-item strips, a normalized pair for LMTransition.
static inline void LMMarkEdges(LMMarkSpring *mark, double left, double right,
                               NSTimeInterval now, BOOL instant) {
    LMMarkAdvance(mark, now);
    // A scrubbed track has no active clock and may still be short of its
    // previous target. A live command to that target must restart it.
    if (!instant && left == mark->left.destination && right == mark->right.destination &&
        (mark->left.end || (left == mark->left.value && right == mark->right.value))) return;
    mark->forward = left+right > mark->left.value+mark->right.value;
    mark->left.destination = left;
    mark->right.destination = right;
    mark->left.updated = mark->right.updated = now;
    mark->left.end = mark->right.end = instant ? 0 : now + LMMotionMode.milliseconds/1000;
    if (instant) {
        mark->left.value = left;
        mark->right.value = right;
        mark->left.velocity = mark->right.velocity = 0;
    }
}

static inline void LMMarkTarget(LMMarkSpring *mark, BOOL right, NSTimeInterval now, BOOL instant) {
    LMMarkEdges(mark, right, right, now, instant);
}

// Views request one redraw at a time. Run while AppKit tracks a press as
// well as in the ordinary event loop. No timer runs on a resting surface.
static inline void LMRequestFrame(NSView *view, NSTimeInterval *requested) {
    double now = LMMotionNow();
    if (now - *requested < 1.0/120) return;
    *requested = now;
    SEL redraw = @selector(setNeedsDisplay:);
    NSInvocation *call = [NSInvocation invocationWithMethodSignature:[view methodSignatureForSelector:redraw]];
    BOOL yes = YES;
    [call setTarget:view];
    [call setSelector:redraw];
    [call setArgument:&yes atIndex:2];
    [call retainArguments];
    NSTimer *timer = [NSTimer timerWithTimeInterval:1.0/60 invocation:call repeats:NO];
    NSRunLoop *loop = [NSRunLoop currentRunLoop];
    // GNUstep retains expired timers in dormant modes. Schedule only in
    // the mode doing the drawing. A mode change redraws on release.
    NSString *mode = [loop currentMode];
    if (![mode isEqual:NSEventTrackingRunLoopMode] && ![mode isEqual:NSModalPanelRunLoopMode])
        mode = NSDefaultRunLoopMode;
    [loop addTimer:timer forMode:mode];
}

// For a custom segmented control. Draw behind the stationary glyphs. Supply
// track-local coordinates so moving the control never stretches the marker.
typedef struct {
    LMMarkSpring spring;
    NSTimeInterval requested;
    CGFloat previousWidth;
} LMSegmentMark;

static inline NSRect LMSegmentMarkRect(LMSegmentMark *mark, NSView *view,
                                       NSRect track, NSRect target) {
    NSTimeInterval now = LMMotionNow();
    BOOL snap = mark->previousWidth != NSWidth(track) || LMReducedMotion();
    mark->previousWidth = NSWidth(track);
    LMMarkEdges(&mark->spring,NSMinX(target)-NSMinX(track),NSMaxX(target)-NSMinX(track),now,snap);
    if (mark->spring.left.end || mark->spring.right.end) LMRequestFrame(view,&mark->requested);
    CGFloat left = MAX(0,round(mark->spring.left.value));
    CGFloat right = MIN(NSWidth(track),round(mark->spring.right.value));
    return NSMakeRect(NSMinX(track)+left,NSMinY(target),MAX(0,right-left),NSHeight(target));
}

typedef struct {
    LMMotion wash, press;
    LMSpring thumb;
    NSTimeInterval requested;
    BOOL initialized;
} LMControlMotion;

// A command delivered without a pointer-down phase (keyboard shortcut or
// accessibility action) still lights the actual control. Never send an action here.
static inline void LMControlActivate(LMControlMotion *m, NSView *view) {
    if (LMReducedMotion()) return;
    m->press.value = 1;
    m->wash.value = LMOpacityPressed;
    LMMotionStart(&m->press, 0, LMMotionRelease, NO);
    LMMotionStart(&m->wash, 0, LMMotionRelease, NO);
    [view setNeedsDisplay:YES];
}

// One-shot value feedback. Start after committing a result, never on redraw.
typedef struct { LMMotion travel; NSTimeInterval requested; } LMValueMotion;
static inline void LMValueChanged(LMValueMotion *m, NSView *view) {
    m->travel.value = 1;
    LMMotionStart(&m->travel, 0, LMMotionValue, LMReducedMotion());
    [view setNeedsDisplay:YES];
}
static inline CGFloat LMValueOffset(LMValueMotion *m, NSView *view) {
    if (LMMotionTick(&m->travel)) LMRequestFrame(view, &m->requested);
    return round(LMSpace2 * m->travel.value);
}

// One zero-initialized instance per control, never per shared cell. The
// caller paints the face and glyph only. Hit testing always uses the frame.
static inline void LMControlUpdate(LMControlMotion *m, id view, BOOL enabled,
                                   BOOL hover, BOOL pressed, BOOL on) {
    double wash = !enabled ? 0 : pressed ? LMOpacityPressed : hover ? LMOpacityHover : 0;
    double pressure = enabled && pressed;
    double now = LMMotionNow();
    BOOL changed = wash != m->wash.destination || pressure != m->press.destination
        || on != m->thumb.destination;
    if (changed || !m->initialized) {
        BOOL instant = !m->initialized || !enabled || LMReducedMotion();
        if (wash != m->wash.destination)
            LMMotionStart(&m->wash, wash, pressure ? LMMotionPress : LMMotionHover, instant);
        if (pressure != m->press.destination)
            LMMotionStart(&m->press, pressure, pressure ? LMMotionPress : LMMotionRelease, instant);
        LMSpringTarget(&m->thumb, on, now, instant);
        m->initialized = YES;
    }
    BOOL active = LMMotionTick(&m->wash);
    active |= LMMotionTick(&m->press);
    active |= LMSpringAdvance(&m->thumb, now);
    if (m->wash.value < 0) m->wash.value = 0;
    if (active) LMRequestFrame(view, &m->requested);
}
