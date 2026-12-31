// SPDX-License-Identifier: LGPL-2.1-or-later
#pragma once
#include "LumenTokens.h"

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

#ifdef __OBJC__
#import <AppKit/AppKit.h>
#import <GNUstepGUI/GSDisplayServer.h>
#include <time.h>
#include <math.h>

// The Wayland backend redraws a view when the compositor has shown the last
// frame of its window (wayland/Frames.inc). NO for a window not on a screen.
// It also says whether that frame is still to be shown.
@interface GSDisplayServer (LMFrame)
- (BOOL)lumenRedraw:(NSView *)view atFrameOfWindow:(int)win;
- (BOOL)lumenAwaitsFrameOfWindow:(int)win;
@end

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

// A damped harmonic oscillator, normalized by default. Velocity is in units
// per second. Integrating analytically from elapsed time avoids frame-rate
// dependent friction and preserves momentum across mid-flight reversals.
typedef struct {
    double value, velocity, destination;
    NSTimeInterval updated, end;
    LMSpringSpec spec;
    double quantum;
} LMSpring;

static inline BOOL LMSpringAdvanceSpec(LMSpring *spring, NSTimeInterval now, LMSpringSpec spec) {
    if (!spring->end) return NO;
    if (now >= spring->end) {
        spring->value = spring->destination;
        spring->velocity = spring->end = 0;
        return NO;
    }
    double t = MAX(0, now - spring->updated);
    double omega = spec.omega > 0 ? spec.omega : LMSpringFrequency;
    double zeta = spec.damping > 0 ? spec.damping : 1.0;
    double y0 = spring->value - spring->destination;
    double v0 = spring->velocity;
    if (fabs(zeta - 1.0) < 1e-6) {
        double speed = v0 + omega * y0;
        double decay = exp(-omega * t);
        spring->value = spring->destination + (y0 + speed * t) * decay;
        spring->velocity = (v0 - omega * speed * t) * decay;
    } else if (zeta < 1.0) {
        double wd = omega * sqrt(1.0 - zeta * zeta);
        double decay = exp(-zeta * omega * t);
        double a = y0;
        double b = (v0 + zeta * omega * y0) / wd;
        double c = cos(wd * t), s = sin(wd * t);
        spring->value = spring->destination + decay * (a * c + b * s);
        spring->velocity = decay * (v0 * c - (zeta * omega * v0 + omega * omega * y0) / wd * s);
    } else {
        double gamma = omega * sqrt(zeta * zeta - 1.0);
        double r1 = -omega * zeta + gamma;
        double r2 = -omega * zeta - gamma;
        double c1 = (v0 - r2 * y0) / (2.0 * gamma);
        double c2 = (r1 * y0 - v0) / (2.0 * gamma);
        double e1 = exp(r1 * t), e2 = exp(r2 * t);
        spring->value = spring->destination + c1 * e1 + c2 * e2;
        spring->velocity = c1 * r1 * e1 + c2 * r2 * e2;
    }
    spring->updated = now;
    double eps = spring->quantum > 0 ? spring->quantum : 0.001;
    if (spring->spec.omega > 0 &&
        fabs(spring->value - spring->destination) < eps &&
        fabs(spring->velocity) < eps * MAX(10.0, omega)) {
        spring->value = spring->destination;
        spring->velocity = spring->end = 0;
        return NO;
    }
    return YES;
}

static inline BOOL LMSpringAdvanceAtRate(LMSpring *spring, NSTimeInterval now, double rate) {
    return LMSpringAdvanceSpec(spring, now, (LMSpringSpec){rate, 1.0});
}

static inline BOOL LMSpringAdvance(LMSpring *spring, NSTimeInterval now) {
    LMSpringSpec spec = spring->spec.omega > 0 ? spring->spec : (LMSpringSpec){LMSpringFrequency, 1.0};
    return LMSpringAdvanceSpec(spring, now, spec);
}

static inline void LMSpringTargetSpec(LMSpring *spring, double destination,
                                      NSTimeInterval now, LMSpringSpec spec, BOOL reduced) {
    LMSpringAdvance(spring, now);
    double q = spring->quantum;
    if (reduced) {
        *spring = (LMSpring){.value=destination, .destination=destination, .spec=spec, .quantum=q};
    } else if (spring->destination != destination ||
               (!spring->end && spring->value != destination) ||
               spring->spec.omega != spec.omega || spring->spec.damping != spec.damping) {
        spring->destination = destination;
        spring->spec = spec;
        spring->updated = now;
        spring->end = now + 2.0;
    }
}

static inline void LMSpringTargetSpatial(LMSpring *spring, double destination,
                                         NSTimeInterval now, LMSpringSpec spec,
                                         double quantum, BOOL reduced) {
    spring->quantum = quantum;
    LMSpringTargetSpec(spring, destination, now, spec, reduced);
}

// Impart a velocity impulse around rest (0), e.g. a subtle warning nudge.
static inline void LMSpringImpulse(LMSpring *spring, double velocity,
                                   NSTimeInterval now, BOOL reduced) {
    if (reduced) {
        *spring = (LMSpring){.value = 0, .destination = 0, .spec = LMSpringSpatialDefault, .quantum = 0.1};
        return;
    }
    spring->destination = 0;
    spring->velocity = velocity;
    spring->spec = LMSpringSpatialDefault;
    spring->quantum = 0.1;
    spring->updated = now;
    spring->end = now + 1.0;
}

static inline void LMSpringTarget(LMSpring *spring, double destination,
                                  NSTimeInterval now, BOOL reduced) {
    LMSpringAdvance(spring, now);
    if (reduced) {
        *spring = (LMSpring){.value=destination, .destination=destination};
    } else if (spring->destination != destination || (!spring->end && spring->value != destination)) {
        spring->destination = destination;
        spring->updated = now;
        spring->end = now + LMSpringSettleMs / 1000;
    }
}

static inline CGFloat LMInterpolateRadius(CGFloat resting, CGFloat active, double progress) {
    return MAX(0, resting + (active - resting) * progress);
}

// Independent physical edges let the selection stretch into the new slot.
// A reversal swaps the rates, retaining each edge's position and velocity.
typedef struct { LMSpring left, right; BOOL forward; } LMMarkSpring;

static inline BOOL LMMarkAdvance(LMMarkSpring *mark, NSTimeInterval now) {
    BOOL moving = LMSpringAdvance(&mark->left, now);
    moving |= LMSpringAdvance(&mark->right, now);
    return moving;
}

// Use absolute edges for multi-item strips, a normalized pair for LMTransition.
static inline void LMMarkEdges(LMMarkSpring *mark, double left, double right,
                               NSTimeInterval now, BOOL instant) {
    LMMarkAdvance(mark, now);
    // A scrubbed track has no active clock and may still be short of its
    // previous target. A live command to that target must restart it.
    if (!instant && left == mark->left.destination && right == mark->right.destination &&
        (mark->left.end || mark->right.end || (left == mark->left.value && right == mark->right.value))) return;
    double q = (fabs(right - left) > 2.0 || fabs(left) > 2.0 || fabs(right) > 2.0) ? 0.25 : 0.001;
    mark->forward = left+right > mark->left.value+mark->right.value;
    LMSpringSpec lead = {LMSpringMarkLead, 0.82}, trail = {LMSpringMarkTrail, 1.0};
    LMSpringTargetSpatial(&mark->left, left, now, mark->forward ? trail : lead, q, instant);
    LMSpringTargetSpatial(&mark->right, right, now, mark->forward ? lead : trail, q, instant);
}

static inline void LMMarkTarget(LMMarkSpring *mark, BOOL right, NSTimeInterval now, BOOL instant) {
    LMMarkEdges(mark, right, right, now, instant);
}

// A view has one frame pending in each run loop mode, however many of its
// springs ask. The run loop fires one timer a pass, so a timer for each
// spring outruns a slow redraw, and every other timer in the app, a drag's
// among them, then waits behind the frames.
static inline void lmScheduleFrameTimer(NSView *view, NSRunLoop *loop, NSString *mode) {
    static NSMapTable *pending[3];
    NSMapTable **frames = &pending[[mode isEqual:NSDefaultRunLoopMode] ? 0 :
        [mode isEqual:NSEventTrackingRunLoopMode] ? 1 : 2];
    if (!*frames) *frames = NSCreateMapTable(NSNonOwnedPointerMapKeyCallBacks, NSObjectMapValueCallBacks, 8);
    // A timer that has fired is invalid and has let go of its view.
    if ([(NSTimer *)NSMapGet(*frames, view) isValid]) return;
    if (NSCountMapTable(*frames) > 256) NSResetMapTable(*frames);
    SEL redraw = @selector(setNeedsDisplay:);
    NSInvocation *call = [NSInvocation invocationWithMethodSignature:[view methodSignatureForSelector:redraw]];
    BOOL yes = YES;
    [call setTarget:view];
    [call setSelector:redraw];
    [call setArgument:&yes atIndex:2];
    [call retainArguments];
    NSTimer *frame = [NSTimer timerWithTimeInterval:1.0/60 invocation:call repeats:NO];
    NSMapInsert(*frames, view, frame);
    [loop addTimer:frame forMode:mode];
}

// Views request one redraw at a time. Run while AppKit tracks a press as
// well as in the ordinary event loop. No timer runs on a resting surface.
// On Wayland the next redraw comes when the compositor has shown this one, so
// motion steps at the display's own rate and slows to a few steps a second
// while nobody can see the window. Anywhere else a timer stands in.
static inline void LMRequestFrame(NSView *view, NSTimeInterval *requested) {
    *requested = LMMotionNow();
    GSDisplayServer *server = GSCurrentServer();
    NSInteger number = [[view window] windowNumber];
    if (number > 0 && [server respondsToSelector:@selector(lumenRedraw:atFrameOfWindow:)] &&
        [server lumenRedraw:view atFrameOfWindow:(int)number]) return;
    NSRunLoop *loop = [NSRunLoop currentRunLoop];
    // GNUstep retains expired timers in dormant modes, and adding one NSTimer
    // instance to a second mode unlinks it from the first. Never touch
    // tracking/modal modes from default mode; when drawing inside mouse
    // tracking, schedule a distinct fallback timer in NSDefaultRunLoopMode so
    // returning on mouseUp before the frame never strands the spring.
    NSString *mode = [loop currentMode];
    if (![mode isEqual:NSEventTrackingRunLoopMode] && ![mode isEqual:NSModalPanelRunLoopMode])
        mode = NSDefaultRunLoopMode;
    lmScheduleFrameTimer(view, loop, mode);
    if ([mode isEqual:NSEventTrackingRunLoopMode])
        lmScheduleFrameTimer(view, loop, NSDefaultRunLoopMode);
}

// For a view that has something new to show which it did not ask for: the
// next picture of a film, a level, a reading. It is redrawn now when the
// compositor has shown its window's last frame, and when it has otherwise.
// Nothing is then drawn that nobody sees: two readings inside one frame are
// drawn once, and in a window out of sight a few times a second.
static inline void LMRedrawAtFrame(NSView *view) {
    GSDisplayServer *server = GSCurrentServer();
    NSInteger number = [[view window] windowNumber];
    NSTimeInterval asked;
    if (number > 0 && [server respondsToSelector:@selector(lumenAwaitsFrameOfWindow:)] &&
        [server lumenAwaitsFrameOfWindow:(int)number]) LMRequestFrame(view, &asked);
    else [view setNeedsDisplay:YES];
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
    LMSpring wash, press, thumb;
    NSTimeInterval requested;
    BOOL initialized;
} LMControlMotion;

// A command delivered without a pointer-down phase (keyboard shortcut or
// accessibility action) still lights the actual control. Never send an action here.
static inline void LMControlActivate(LMControlMotion *m, NSView *view) {
    if (LMReducedMotion()) return;
    NSTimeInterval now = LMMotionNow();
    m->press.value = 1;
    m->press.velocity = 0;
    m->wash.value = LMOpacityPressed;
    m->wash.velocity = 0;
    m->initialized = YES;
    LMSpringTargetSpec(&m->press, 0, now, LMSpringSpatialFast, NO);
    LMSpringTargetSpec(&m->wash, 0, now, LMSpringEffectsFast, NO);
    [view setNeedsDisplay:YES];
}

// One-shot value feedback. Start after committing a result, never on redraw.
typedef struct { LMSpring travel; NSTimeInterval requested; } LMValueMotion;
static inline void LMValueChanged(LMValueMotion *m, NSView *view) {
    NSTimeInterval now = LMMotionNow();
    m->travel.value = 1;
    m->travel.velocity = 0;
    LMSpringTargetSpec(&m->travel, 0, now, LMSpringSpatialDefault, LMReducedMotion());
    [view setNeedsDisplay:YES];
}
static inline CGFloat LMValueOffset(LMValueMotion *m, NSView *view) {
    if (LMSpringAdvance(&m->travel, LMMotionNow())) LMRequestFrame(view, &m->requested);
    return round(LMSpace2 * m->travel.value);
}

// One zero-initialized instance per control, never per shared cell. The
// caller paints the face and glyph only. Hit testing always uses the frame.
static inline void LMControlUpdate(LMControlMotion *m, id view, BOOL enabled,
                                   BOOL hover, BOOL pressed, BOOL on) {
    double wash = !enabled ? 0 : pressed ? LMOpacityPressed : hover ? LMOpacityHover : 0;
    double pressure = enabled && pressed;
    NSTimeInterval now = LMMotionNow();
    BOOL changed = wash != m->wash.destination || pressure != m->press.destination
        || on != m->thumb.destination;
    BOOL moving = m->wash.end != 0 || m->press.end != 0 || m->thumb.end != 0;
    BOOL snapReduced = m->initialized && LMReducedMotion() && moving;
    if (changed || !m->initialized || snapReduced) {
        BOOL instant = !m->initialized || !enabled || LMReducedMotion();
        if (wash != m->wash.destination || !m->initialized || (snapReduced && m->wash.end != 0))
            LMSpringTargetSpec(&m->wash, wash, now, LMSpringEffectsFast, instant);
        if (pressure != m->press.destination || !m->initialized || (snapReduced && m->press.end != 0))
            LMSpringTargetSpec(&m->press, pressure, now, LMSpringSpatialFast, instant);
        LMSpringTargetSpec(&m->thumb, on, now, LMSpringSpatialFast, instant);
        m->initialized = YES;
    }
    BOOL active = LMSpringAdvance(&m->wash, now);
    active |= LMSpringAdvance(&m->press, now);
    active |= LMSpringAdvance(&m->thumb, now);
    if (m->wash.value < 0) m->wash.value = 0;
    if (active) LMRequestFrame(view, &m->requested);
}

// Expressive 7-shape polar rounded-polygon sequence for short indeterminate waits:
// 0: Soft Burst (10) -> 1: Cookie (9) -> 2: Pentagon (5) -> 3: Capsule Pill (2)
// -> 4: Sunny (8) -> 5: Four-Sided Clover (4) -> 6: Oval (2).
static inline double lmLoadingProfile(NSInteger shape, double phi, double radiusPx) {
    double hi = MIN(1.0, MAX(0.35, radiusPx / 8.5));
    switch (shape % 7) {
        case 0: return (1.0 - 0.16 * hi) + (0.16 * hi) * cos(10.0 * phi);
        case 1: return (1.0 - 0.14 * hi) + (0.14 * hi) * cos(9.0 * phi);
        case 2: return 0.85 + 0.15 * cos(5.0 * phi);
        case 3: return 0.76 + 0.21 * cos(2.0 * phi) + 0.03 * cos(4.0 * phi);
        case 4: return (1.0 - 0.18 * hi) + (0.18 * hi) * cos(8.0 * phi);
        case 5: return 0.79 + 0.21 * cos(4.0 * phi);
        default: return 0.89 + 0.10 * cos(2.0 * phi) + 0.01 * cos(4.0 * phi);
    }
}

static inline void LMDrawLoadingShape(NSRect box, NSColor *fillColor,
                                      double stepProgress, BOOL animate) {
    CGFloat side = MIN(NSWidth(box), NSHeight(box));
    if (side <= 1.0 || !fillColor) return;
    CGFloat radius = MAX(1.0, side * 0.5 - 0.75);
    CGFloat cx = NSMidX(box), cy = NSMidY(box);
    NSInteger s0 = 5, s1 = 5;
    double blend = 0.0, angle = M_PI * 0.25;
    if (animate) {
        double f = floor(stepProgress);
        s0 = ((NSInteger)f) % 7;
        if (s0 < 0) s0 += 7;
        s1 = (s0 + 1) % 7;
        double u = stepProgress - f;
        double t = MIN(1.0, MAX(0.0, u / 0.72));
        blend = t * t * (3.0 - 2.0 * t);
        angle = stepProgress * 0.92 + blend * 0.52;
    }
    const NSInteger samples = 84;
    NSBezierPath *path = [NSBezierPath bezierPath];
    for (NSInteger i = 0; i < samples; i++) {
        double theta = (2.0 * M_PI * (double)i) / (double)samples;
        double phi = theta - angle;
        double rNorm = (1.0 - blend) * lmLoadingProfile(s0, phi, radius)
                     + blend * lmLoadingProfile(s1, phi, radius);
        CGFloat r = radius * (CGFloat)rNorm;
        NSPoint pt = NSMakePoint(cx + r * cos(theta), cy + r * sin(theta));
        if (i == 0) [path moveToPoint:pt];
        else [path lineToPoint:pt];
    }
    [path closePath];
    if (!animate && radius >= 5.0) {
        CGFloat hole = MAX(1.5, radius * 0.24);
        [path setWindingRule:NSEvenOddWindingRule];
        [path appendBezierPathWithOvalInRect:NSMakeRect(cx - hole, cy - hole, hole * 2.0, hole * 2.0)];
    }
    [fillColor setFill];
    [path fill];
}

#endif /* __OBJC__ */
