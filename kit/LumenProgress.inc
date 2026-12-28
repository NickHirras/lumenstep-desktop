// SPDX-License-Identifier: LGPL-2.1-or-later
#pragma once
#import "LumenProgress.h"
#import "LumenAccessibleCollection.h"

// AppKit keeps a key window after the keyboard has left the app, for another app or as its window is minimized.
// The theme says where the keyboard goes: a window number, or 0 away from this app.
static NSString * const LMProgressFocusMoved = @"LumenKeyboardFocus";
static BOOL lmProgressAway;
static void lmProgressFollow(NSNotification *note)
{
    if ([[note name] isEqual:LMProgressFocusMoved]) lmProgressAway = ![[note object] integerValue];
}

@implementation LMLoadingIndicator
+ (void)initialize
{
    if (self == [LMLoadingIndicator class])
        [[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(lmFocusMoved:)
                                                     name:LMProgressFocusMoved object:nil];
}
+ (void)lmFocusMoved:(NSNotification *)note { lmProgressFollow(note); }
- (id)initWithFrame:(NSRect)frame
{
    if (NSIsEmptyRect(frame))
        frame = NSMakeRect(0, 0, LMSizeLoading, LMSizeLoading);
    if ((self = [super initWithFrame:frame])) {
        working = YES;
        contained = NO;
        startedAt = LMMotionNow();
        presence = (LMSpring){.value = 1.0, .destination = 1.0, .spec = LMSpringEffectsDefault};
        NSNotificationCenter *center = [NSNotificationCenter defaultCenter];
        [center addObserver:self selector:@selector(refreshIndicator:)
                       name:LMAppearanceDidChangeNotification object:nil];
        [center addObserver:self selector:@selector(refreshIndicator:) name:LMProgressFocusMoved object:nil];
        [center addObserver:self selector:@selector(refreshIndicator:)
                       name:NSUserDefaultsDidChangeNotification object:[NSUserDefaults standardUserDefaults]];
    }
    return self;
}
- (void)lmCancelDelayTimer
{
    [lmDelayTimer invalidate];
    [lmDelayTimer release];
    lmDelayTimer = nil;
}
- (void)lmFireDelayedWorking:(NSTimer *)timer
{
    (void)timer;
    [self lmCancelDelayTimer];
    [self setActive:YES];
    [self setWorking:YES];
}
- (void)dealloc
{
    [self lmCancelDelayTimer];
    [[NSNotificationCenter defaultCenter] removeObserver:self];
    [operationLabel release];
    [super dealloc];
}
- (BOOL)canMove
{
    NSWindow *window = [self window];
    return working && !lmProgressAway && [window isKeyWindow] && [window isVisible] && ![window isMiniaturized] &&
        ![self isHiddenOrHasHiddenAncestor] && !LMReducedMotion();
}
- (void)refreshIndicator:(NSNotification *)note
{
    lmProgressFollow(note);
    if (![self canMove])
        LMSpringTargetSpec(&presence, 1.0, LMMotionNow(), LMSpringEffectsDefault, YES);
    [self setNeedsDisplay:YES];
}
- (void)viewWillMoveToWindow:(NSWindow *)window
{
    NSNotificationCenter *center = [NSNotificationCenter defaultCenter];
    for (NSString *name in [NSArray arrayWithObjects:NSWindowDidBecomeKeyNotification,
            NSWindowDidResignKeyNotification, NSWindowDidDeminiaturizeNotification, nil]) {
        if ([self window]) [center removeObserver:self name:name object:[self window]];
        if (window) [center addObserver:self selector:@selector(refreshIndicator:) name:name object:window];
    }
    if (!window) [self lmCancelDelayTimer];
    [super viewWillMoveToWindow:window];
}
- (void)setLabel:(NSString *)label
{
    if (![operationLabel isEqual:label]) {
        [operationLabel release];
        operationLabel = [label copy];
    }
}
- (void)setContained:(BOOL)flag
{
    if (contained == flag) return;
    contained = flag;
    [self setNeedsDisplay:YES];
}
- (BOOL)isContained { return contained; }
- (BOOL)isWorking { return working; }
- (void)setActive:(BOOL)active
{
    [self lmCancelDelayTimer];
    NSTimeInterval now = LMMotionNow();
    BOOL wasHidden = [self isHidden];
    [self setHidden:!active];
    if (active && wasHidden) {
        startedAt = now;
        BOOL instant = ![self canMove];
        presence.value = instant ? 1.0 : 0.72;
        presence.velocity = 0;
        LMSpringTargetSpec(&presence, 1.0, now, LMSpringEffectsDefault, instant);
    } else if (!active) {
        LMSpringTargetSpec(&presence, 1.0, now, LMSpringEffectsDefault, YES);
    }
    [self setNeedsDisplay:YES];
}
- (void)setWorking:(BOOL)flag
{
    [self lmCancelDelayTimer];
    if (working == flag) return;
    working = flag;
    if (flag) startedAt = LMMotionNow();
    [self setNeedsDisplay:YES];
}
- (void)setWorkingDelayed:(BOOL)flag
{
    if (!flag) {
        [self lmCancelDelayTimer];
        [self setWorking:NO];
        [self setActive:NO];
        return;
    }
    if (working && ![self isHidden]) return;
    if (lmDelayTimer) return;
    lmDelayTimer = [[NSTimer scheduledTimerWithTimeInterval:LMTimeActivityDelay / 1000.0
                                                     target:self
                                                   selector:@selector(lmFireDelayedWorking:)
                                                   userInfo:nil
                                                    repeats:NO] retain];
    [[NSRunLoop currentRunLoop] addTimer:lmDelayTimer forMode:NSEventTrackingRunLoopMode];
    [[NSRunLoop currentRunLoop] addTimer:lmDelayTimer forMode:NSModalPanelRunLoopMode];
}
- (NSString *)accessibilityRole { return NSAccessibilityProgressIndicatorRole; }
- (NSString *)accessibilityLabel { return operationLabel ?: @"Loading"; }
- (NSString *)accessibilityHelp { return working ? @"In progress" : @"Paused"; }
- (NSNumber *)accessibilityValue { return nil; }
- (void)drawRect:(NSRect)dirty
{
    (void)dirty;
    NSRect bounds = [self bounds];
    CGFloat side = MIN(NSWidth(bounds), NSHeight(bounds));
    if (side <= 1.0) return;
    NSTimeInterval now = LMMotionNow();
    BOOL animate = [self canMove];
    if (!animate) LMSpringTargetSpec(&presence, 1.0, now, LMSpringEffectsDefault, YES);
    BOOL scaling = LMSpringAdvance(&presence, now);
    double scale = MIN(1.0, MAX(0.5, presence.value));

    LMPalette palette = LMPaletteCurrent();
    unsigned int glyphHex = palette.dark ? palette.accentText : palette.accentFill;
    NSRect square = NSMakeRect(NSMidX(bounds) - side * 0.5 * scale,
                               NSMidY(bounds) - side * 0.5 * scale,
                               side * scale, side * scale);
    NSRect glyphBox = square;
    if (contained) {
        unsigned int plateHex = palette.dark
            ? LMMixHex(palette.controlBg, palette.accentFill, 0.26)
            : palette.accentSoft;
        unsigned int rimHex = LMMixHex(plateHex, glyphHex, 0.28);
        NSBezierPath *plate = [NSBezierPath bezierPathWithOvalInRect:NSInsetRect(square, 0.5, 0.5)];
        [[LMRawColor(plateHex) colorWithAlphaComponent:scale] setFill];
        [plate fill];
        [[LMRawColor(rimHex) colorWithAlphaComponent:scale] setStroke];
        [plate setLineWidth:LMStrokeRule];
        [plate stroke];
        CGFloat inset = round(NSWidth(square) * 0.20);
        glyphBox = NSInsetRect(square, inset, inset);
    }
    double step = ((now - startedAt) * 1000.0) / MAX(1.0, (double)LMTimeLoadingMorph);
    LMDrawLoadingShape(glyphBox, [LMRawColor(glyphHex) colorWithAlphaComponent:scale], step, animate);
    if (animate || scaling) LMRequestFrame(self, &requested);
}
@end

static void lmDrawLinearSpan(CGFloat x0, CGFloat x1, CGFloat y, CGFloat thickness,
                             CGFloat amplitude, CGFloat wavelength, double phase,
                             NSColor *color)
{
    CGFloat span = x1 - x0;
    if (span <= 0.25 || thickness <= 0.0 || !color) return;
    if (amplitude <= 0.12 || span < thickness * 2.2) {
        [color setFill];
        CGFloat r = MIN(thickness, span) * 0.5;
        [[NSBezierPath bezierPathWithRoundedRect:NSMakeRect(x0, y - thickness * 0.5, span, thickness)
                                         xRadius:r yRadius:r] fill];
        return;
    }
    CGFloat ax0 = x0 + thickness * 0.5;
    CGFloat ax1 = x1 - thickness * 0.5;
    CGFloat length = MAX(0.0, ax1 - ax0);
    NSInteger steps = MAX(8, (NSInteger)ceil(length * 1.25));
    CGFloat ramp = MAX(thickness * 1.6, MIN(10.0, length * 0.35));
    NSBezierPath *wave = [NSBezierPath bezierPath];
    [wave setLineWidth:thickness];
    [wave setLineCapStyle:NSRoundLineCapStyle];
    [wave setLineJoinStyle:NSRoundLineJoinStyle];
    for (NSInteger i = 0; i <= steps; i++) {
        double u = (double)i / (double)steps;
        CGFloat x = ax0 + (CGFloat)u * length;
        CGFloat edgeDist = MIN(x - ax0, ax1 - x);
        double taper = ramp > 0.0 ? sin(M_PI * 0.5 * MIN(1.0, MAX(0.0, edgeDist / ramp))) : 1.0;
        CGFloat dy = amplitude * (CGFloat)taper * (CGFloat)sin((2.0 * M_PI * x) / wavelength - phase);
        NSPoint pt = NSMakePoint(x, y + dy);
        if (i == 0) [wave moveToPoint:pt];
        else [wave lineToPoint:pt];
    }
    [color setStroke];
    [wave stroke];
}

static void lmDrawCircularArc(NSPoint center, CGFloat radius, CGFloat stroke,
                              double startAngle, double sweepAngle, double dir,
                              CGFloat amplitude, NSInteger lobes, double phase,
                              NSColor *color)
{
    double absSweep = fabs(sweepAngle);
    if (absSweep <= 0.01 || radius <= 0.5 || stroke <= 0.0 || !color) return;
    NSInteger steps = MAX(12, (NSInteger)ceil(absSweep * MAX(18.0, radius * 1.4)));
    NSBezierPath *arc = [NSBezierPath bezierPath];
    [arc setLineWidth:stroke];
    [arc setLineCapStyle:NSRoundLineCapStyle];
    [arc setLineJoinStyle:NSRoundLineJoinStyle];
    BOOL fullRing = absSweep >= 2.0 * M_PI - 0.02;
    double rampRad = MIN(0.35, absSweep * 0.35);
    for (NSInteger i = 0; i <= steps; i++) {
        double u = (double)i / (double)steps;
        double delta = u * absSweep;
        double theta = startAngle + dir * delta;
        double taper = 1.0;
        if (!fullRing && rampRad > 0.001) {
            double edgeRad = MIN(delta, absSweep - delta);
            taper = sin(M_PI * 0.5 * MIN(1.0, MAX(0.0, edgeRad / rampRad)));
        }
        CGFloat r = radius;
        if (amplitude > 0.08 && lobes > 0)
            r += amplitude * (CGFloat)taper * (CGFloat)sin((double)lobes * (theta - startAngle) * dir - phase);
        NSPoint pt = NSMakePoint(center.x + r * cos(theta), center.y + r * sin(theta));
        if (i == 0) [arc moveToPoint:pt];
        else [arc lineToPoint:pt];
    }
    [color setStroke];
    [arc stroke];
}

@implementation LMProgress
+ (void)initialize
{
    if (self == [LMProgress class]) [LMLoadingIndicator class];   // It follows the keyboard for both.
}
- (id)initWithFrame:(NSRect)frame
{
    if ((self = [super initWithFrame:frame])) {
        working = wavy = YES;
        trackThickness = LMSizeProgressTrack;
        progressStyle = LMProgressStyleLinear;
        envelope = (LMSpring){.value=1.0, .destination=1.0, .spec=LMSpringEffectsDefault};
        NSNotificationCenter *center = [NSNotificationCenter defaultCenter];
        [center addObserver:self selector:@selector(refreshTrack:)
                       name:LMAppearanceDidChangeNotification object:nil];
        [center addObserver:self selector:@selector(refreshTrack:) name:LMProgressFocusMoved object:nil];
        [center addObserver:self selector:@selector(refreshTrack:)
                       name:NSUserDefaultsDidChangeNotification object:[NSUserDefaults standardUserDefaults]];
    }
    return self;
}
- (void)lmCancelDelayTimer
{
    [lmDelayTimer invalidate];
    [lmDelayTimer release];
    lmDelayTimer = nil;
}
- (void)lmFireDelayedWorking:(NSTimer *)timer
{
    (void)timer;
    [self lmCancelDelayTimer];
    [self setActive:YES];
    [self setWorking:YES];
}
- (void)dealloc
{
    [self lmCancelDelayTimer];
    [[NSNotificationCenter defaultCenter] removeObserver:self];
    [operationLabel release];
    [super dealloc];
}
- (BOOL)canMove
{
    NSWindow *window = [self window];
    return !lmProgressAway && [window isKeyWindow] && [window isVisible] && ![window isMiniaturized] &&
        ![self isHiddenOrHasHiddenAncestor] && !LMReducedMotion();
}
- (void)refreshTrack:(NSNotification *)note
{
    lmProgressFollow(note);
    if (![self canMove]) {
        NSTimeInterval now = LMMotionNow();
        LMSpringTargetSpec(&edge,edge.destination,now,LMSpringEffectsFast,YES);
        LMSpringTargetSpec(&envelope,envelope.destination,now,LMSpringEffectsDefault,YES);
    }
    [self setNeedsDisplay:YES];
}
- (void)viewWillMoveToWindow:(NSWindow *)window
{
    NSNotificationCenter *center = [NSNotificationCenter defaultCenter];
    for (NSString *name in [NSArray arrayWithObjects:NSWindowDidBecomeKeyNotification,
            NSWindowDidResignKeyNotification,NSWindowDidDeminiaturizeNotification,nil]) {
        if ([self window]) [center removeObserver:self name:name object:[self window]];
        if (window) [center addObserver:self selector:@selector(refreshTrack:) name:name object:window];
    }
    if (!window) [self lmCancelDelayTimer];
    [super viewWillMoveToWindow:window];
}
- (void)setActive:(BOOL)active
{
    [self lmCancelDelayTimer];
    if (!active) {
        NSTimeInterval now = LMMotionNow();
        LMSpringTargetSpec(&edge,edge.destination,now,LMSpringEffectsFast,YES);
        LMSpringTargetSpec(&envelope,envelope.destination,now,LMSpringEffectsDefault,YES);
    }
    [self setHidden:!active];
}
- (void)setThickness:(CGFloat)points
{
    if (!isfinite(points)) return;
    trackThickness = MAX(LMStrokeRule,points);
    [self setNeedsDisplay:YES];
}
- (void)setWavy:(BOOL)flag
{
    wavy = flag;
    [self setNeedsDisplay:YES];
}
- (BOOL)isWavy { return wavy; }
- (void)setStyle:(LMProgressStyle)style
{
    if (progressStyle == style) return;
    progressStyle = style;
    [self setNeedsDisplay:YES];
}
- (LMProgressStyle)style { return progressStyle; }
- (void)setWorking:(BOOL)flag
{
    [self lmCancelDelayTimer];
    if (working == flag) return;
    working = flag;
    if (!flag) LMSpringTargetSpec(&edge,edge.destination,LMMotionNow(),LMSpringEffectsFast,YES);
    [self setNeedsDisplay:YES];
}
- (void)setWorkingDelayed:(BOOL)flag
{
    if (!flag) {
        [self lmCancelDelayTimer];
        [self setWorking:NO];
        [self setActive:NO];
        return;
    }
    if (working && ![self isHidden]) return;
    if (lmDelayTimer) return;
    lmDelayTimer = [[NSTimer scheduledTimerWithTimeInterval:LMTimeActivityDelay / 1000.0
                                                     target:self
                                                   selector:@selector(lmFireDelayedWorking:)
                                                   userInfo:nil
                                                    repeats:NO] retain];
    [[NSRunLoop currentRunLoop] addTimer:lmDelayTimer forMode:NSEventTrackingRunLoopMode];
    [[NSRunLoop currentRunLoop] addTimer:lmDelayTimer forMode:NSModalPanelRunLoopMode];
}
- (void)setCompleted:(NSUInteger)completed total:(NSUInteger)total label:(NSString *)label
{
    completed = MIN(completed,total);
    double fraction = total ? (double)completed/total : 0;
    // A revision, retry or new denominator must never show stale credit.
    BOOL instant = !working || !total || totalUnits != total || completed < completedUnits ||
        ![operationLabel isEqual:label] || ![self canMove];
    LMSpringTargetSpec(&edge,fraction,LMMotionNow(),LMSpringEffectsFast,instant);
    completedUnits = completed;
    totalUnits = total;
    if (![operationLabel isEqual:label]) {
        [operationLabel release];
        operationLabel = [label copy];
    }
    [self setNeedsDisplay:YES];
}
- (double)displayedFraction { return MAX(0,MIN(edge.value,edge.destination)); }
- (NSString *)accessibilityRole { return NSAccessibilityProgressIndicatorRole; }
- (NSString *)accessibilityLabel { return operationLabel ?: @"Progress"; }
- (NSString *)accessibilityHelp
{
    return totalUnits ? [NSString stringWithFormat:@"%lu of %lu complete",
        (unsigned long)completedUnits,(unsigned long)totalUnits] : @"Total unknown";
}
- (NSNumber *)accessibilityValue
{
    return totalUnits ? [NSNumber numberWithDouble:edge.destination] : nil;
}

- (void)drawCircularInBounds:(NSRect)bounds now:(NSTimeInterval)now animate:(BOOL)animate
                   advancing:(BOOL)advancing palette:(LMPalette)palette
{
    CGFloat side = MIN(NSWidth(bounds), NSHeight(bounds));
    if (side <= 2.0) return;
    CGFloat stroke = MIN(trackThickness, MAX(2.0, floor(side * 0.14)));
    BOOL canWave = wavy && side >= 22.0;
    BOOL wantWave = working && canWave && (!totalUnits || completedUnits < totalUnits);
    LMSpringTargetSpec(&envelope, wantWave ? 1.0 : 0.0, now, LMSpringEffectsDefault, !animate);
    BOOL envMoving = LMSpringAdvance(&envelope, now);
    CGFloat amp = canWave ? MIN(1.4, (side * 0.5 - stroke) * 0.13) * (CGFloat)MIN(1.0, MAX(0.0, envelope.value)) : 0.0;
    CGFloat radius = MAX(1.0, (side - stroke) * 0.5 - amp - 0.5);
    NSPoint center = NSMakePoint(NSMidX(bounds), NSMidY(bounds));
    double top = [self isFlipped] ? -M_PI_2 : M_PI_2;
    double dir = [self isFlipped] ? 1.0 : -1.0;
    if ([self userInterfaceLayoutDirection] == NSUserInterfaceLayoutDirectionRightToLeft)
        dir = -dir;
    double phase = animate && (working || envMoving) ? fmod(now * 1000.0 / LMTimeProgressCycle, 1.0) * 2.0 * M_PI : 0.0;
    NSInteger lobes = MAX(6, (NSInteger)llround((2.0 * M_PI * radius) / 13.0));
    double gapRad = radius > stroke ? MIN(0.42, (LMSizeProgressGap + stroke) / radius) : 0.28;
    NSColor *activeColor = LMRawColor(palette.dark ? palette.accentText : palette.accentFill);
    NSColor *trackColor = LMRawColor(palette.track);

    double startAngle = top;
    double sweep = 0.0;
    BOOL continuousTravel = NO;
    if (totalUnits) {
        double frac = [self displayedFraction];
        sweep = 2.0 * M_PI * frac;
        if (sweep < 0.01 && working && completedUnits < totalUnits) {
            sweep = MIN(0.52, 2.0 * M_PI * 0.10);
            activeColor = LMRawColor(palette.accentText);
        }
    } else {
        continuousTravel = animate && working;
        if (continuousTravel) {
            double cycle = fmod(now * 1000.0 / LMTimeProgressTravel, 1.0);
            startAngle = top + dir * (2.0 * M_PI * cycle);
            sweep = (0.20 + 0.46 * (0.5 - 0.5 * cos(2.0 * M_PI * cycle))) * 2.0 * M_PI;
        } else {
            sweep = 0.28 * 2.0 * M_PI;
        }
    }

    if (sweep >= 2.0 * M_PI - 0.01) {
        lmDrawCircularArc(center, radius, stroke, startAngle, 2.0 * M_PI, dir,
                          amp, lobes, phase, activeColor);
    } else if (sweep <= 0.01) {
        lmDrawCircularArc(center, radius, stroke, top, 2.0 * M_PI, dir,
                          0.0, 0, 0.0, trackColor);
    } else {
        lmDrawCircularArc(center, radius, stroke, startAngle, sweep, dir,
                          amp, lobes, phase, activeColor);
        double trackSweep = 2.0 * M_PI - sweep - 2.0 * gapRad;
        if (trackSweep > 0.04) {
            lmDrawCircularArc(center, radius, stroke,
                              startAngle + dir * (sweep + gapRad), trackSweep, dir,
                              0.0, 0, 0.0, trackColor);
        }
    }
    if (animate && (advancing || envMoving || continuousTravel || (working && amp > 0.05)))
        LMRequestFrame(self, &requested);
}

- (void)drawRect:(NSRect)dirty
{
    (void)dirty;
    NSRect bounds = [self bounds];
    CGFloat width = NSWidth(bounds), height = NSHeight(bounds);
    if (width <= 0 || height <= 0) return;
    NSTimeInterval now = LMMotionNow();
    BOOL animate = [self canMove];
    if (!animate) LMSpringTargetSpec(&edge,edge.destination,now,LMSpringEffectsFast,YES);
    BOOL advancing = LMSpringAdvance(&edge,now);
    LMPalette palette = LMPaletteCurrent();

    if (progressStyle == LMProgressStyleCircular) {
        [self drawCircularInBounds:bounds now:now animate:animate advancing:advancing palette:palette];
        return;
    }

    CGFloat y = NSMidY(bounds), thickness = MIN(height,trackThickness);
    CGFloat gap = LMSizeProgressGap;
    CGFloat wavelength = MAX(14.0, (CGFloat)LMSizeProgressWavelength);
    BOOL rtl = [self userInterfaceLayoutDirection] == NSUserInterfaceLayoutDirectionRightToLeft;
    [NSGraphicsContext saveGraphicsState];
    NSAffineTransform *transform = [NSAffineTransform transform];
    [transform translateXBy:rtl ? NSMaxX(bounds) : NSMinX(bounds) yBy:0];
    if (rtl) [transform scaleXBy:-1 yBy:1];
    [transform concat];

    BOOL canWave = wavy && height > thickness + 1.0;
    BOOL wantWave = working && canWave && (!totalUnits || completedUnits < totalUnits);
    LMSpringTargetSpec(&envelope, wantWave ? 1.0 : 0.0, now, LMSpringEffectsDefault, !animate);
    BOOL envMoving = LMSpringAdvance(&envelope, now);
    CGFloat amplitude = canWave
        ? MIN(LMSpace1 * 0.75, (height - thickness) * 0.5) * (CGFloat)MIN(1.0, MAX(0.0, envelope.value))
        : 0.0;
    double phase = animate && (working || envMoving)
        ? fmod(now * 1000.0 / LMTimeProgressCycle, 1.0) * 2.0 * M_PI : 0.0;
    NSColor *activeColor = LMRawColor(palette.dark ? palette.accentText : palette.accentFill);
    NSColor *trackColor = LMRawColor(palette.track);
    BOOL continuousTravel = NO;

    if (totalUnits) {
        CGFloat frac = (CGFloat)[self displayedFraction];
        CGFloat end = width * frac;
        BOOL starter = (end < thickness && working && completedUnits < totalUnits && width >= thickness * 3.0);
        CGFloat activeEnd = starter ? MIN(wavelength * 1.25, width * 0.18) : end;
        if (activeEnd > 0.25) {
            lmDrawLinearSpan(0.0, activeEnd, y, thickness, amplitude, wavelength, phase,
                             starter ? LMRawColor(palette.accentText) : activeColor);
        }
        CGFloat trackStart = activeEnd > 0.25 ? activeEnd + gap : 0.0;
        if (trackStart < width) {
            [trackColor setFill];
            CGFloat rem = width - trackStart;
            CGFloat r = MIN(thickness, rem) * 0.5;
            [[NSBezierPath bezierPathWithRoundedRect:NSMakeRect(trackStart, y - thickness * 0.5, rem, thickness)
                                             xRadius:r yRadius:r] fill];
        }
        if (frac < 0.995 && trackStart + thickness <= width && width >= thickness * 4.0) {
            [LMRawColor(palette.accentText) setFill];
            [[NSBezierPath bezierPathWithOvalInRect:NSMakeRect(width - thickness, y - thickness * 0.5,
                                                               thickness, thickness)] fill];
        }
    } else {
        // Indeterminate linear progress sweeps continuously from leading to trailing
        // across the rail and wraps seamlessly rather than parking in the center.
        continuousTravel = animate && working;
        CGFloat minSpan = MIN(width * 0.24, MAX(thickness * 3.0, wavelength));
        CGFloat maxSpan = MIN(width * 0.42, MAX(minSpan, wavelength * 2.6));
        if (!continuousTravel || width < thickness * 5.0) {
            CGFloat segEnd = MIN(width, minSpan);
            lmDrawLinearSpan(0.0, segEnd, y, thickness, amplitude, wavelength, phase, activeColor);
            if (segEnd + gap + thickness * 0.5 < width) {
                [trackColor setFill];
                CGFloat tailW = width - segEnd - gap;
                CGFloat r = MIN(thickness, tailW) * 0.5;
                [[NSBezierPath bezierPathWithRoundedRect:NSMakeRect(segEnd + gap, y - thickness * 0.5, tailW, thickness)
                                                 xRadius:r yRadius:r] fill];
            }
        } else {
            double t = fmod(now * 1000.0 / LMTimeProgressTravel, 1.0);
            CGFloat span = minSpan + (maxSpan - minSpan) * (CGFloat)sin(M_PI * t);
            CGFloat lead = width * (CGFloat)t;
            if (lead + span <= width) {
                CGFloat segStart = lead, segEnd = lead + span;
                if (segStart > gap + thickness * 0.5) {
                    [trackColor setFill];
                    CGFloat leadW = segStart - gap;
                    CGFloat r = MIN(thickness, leadW) * 0.5;
                    [[NSBezierPath bezierPathWithRoundedRect:NSMakeRect(0.0, y - thickness * 0.5, leadW, thickness)
                                                     xRadius:r yRadius:r] fill];
                }
                lmDrawLinearSpan(segStart, segEnd, y, thickness, amplitude, wavelength, phase, activeColor);
                if (segEnd + gap + thickness * 0.5 < width) {
                    [trackColor setFill];
                    CGFloat tailW = width - segEnd - gap;
                    CGFloat r = MIN(thickness, tailW) * 0.5;
                    [[NSBezierPath bezierPathWithRoundedRect:NSMakeRect(segEnd + gap, y - thickness * 0.5, tailW, thickness)
                                                     xRadius:r yRadius:r] fill];
                }
            } else {
                CGFloat wrapEnd = (lead + span) - width;
                if (wrapEnd >= thickness * 0.5)
                    lmDrawLinearSpan(0.0, wrapEnd, y, thickness, amplitude, wavelength, phase, activeColor);
                CGFloat midStart = wrapEnd > 0.25 ? wrapEnd + gap : 0.0;
                CGFloat midEnd = lead - gap;
                if (midEnd - midStart >= thickness * 0.5) {
                    [trackColor setFill];
                    CGFloat midW = midEnd - midStart;
                    CGFloat r = MIN(thickness, midW) * 0.5;
                    [[NSBezierPath bezierPathWithRoundedRect:NSMakeRect(midStart, y - thickness * 0.5, midW, thickness)
                                                     xRadius:r yRadius:r] fill];
                }
                if (width - lead >= thickness * 0.5)
                    lmDrawLinearSpan(lead, width, y, thickness, amplitude, wavelength, phase, activeColor);
            }
        }
    }
    [NSGraphicsContext restoreGraphicsState];
    if (animate && (advancing || envMoving || continuousTravel || (working && amplitude > 0.08)))
        LMRequestFrame(self, &requested);
}
@end

@implementation LMTransferStatus
- (void)dealloc { [message release]; [announcement release]; [super dealloc]; }
- (BOOL)isFlipped { return YES; }
- (void)lumenAccessibilityStatus {}
- (NSString *)accessibilityLabel { return announcement; }
- (NSString *)accessibilityHelp { return message; }
- (NSString *)stringValue { return message; }
- (void)setMessage:(NSString *)text error:(BOOL)error {
    BOOL changed = text != message && ![text isEqual:message];
    NSString *next = [text copy];
    [message release]; message = next;
    [announcement release]; announcement = [message copy];
    failure = error;
    [self setToolTip:message];
    [self setNeedsDisplay:YES];
    // Work that ends without an event sets this too, and a screen reader is
    // only told what is new after an event or this notice.
    if (changed) [[NSNotificationCenter defaultCenter]
        postNotificationName:LMAccessibilityCollectionChangedNotification object:self];
}
- (void)setOperation:(NSString *)verb completed:(NSUInteger)done total:(NSUInteger)total {
    if (!total) { [self setMessage:verb error:NO]; return; }
    done = MIN(done,total);
    [self setMessage:[NSString stringWithFormat:@"%@ · %lu of %lu",verb,
        (unsigned long)done,(unsigned long)total] error:NO];
    if (total>10 && done<total) {
        NSUInteger milestone = floor(4.*done/total)*25;
        [announcement release];
        announcement = milestone ? [[NSString alloc] initWithFormat:@"%@ · %lu%%",verb,(unsigned long)milestone] : [verb copy];
    }
}
- (void)drawRect:(NSRect)dirty {
    (void)dirty;
    if (![message length] || NSWidth([self bounds]) < 1) return;
    LMPalette p = LMPaletteCurrent();
    NSDictionary *attrs = [NSDictionary dictionaryWithObjectsAndKeys:
        LMFontWeight(LMTypeLabelSize, LMTypeRegularWeight), NSFontAttributeName,
        LMRawColor(failure ? p.critical : p.mutedStrong), NSForegroundColorAttributeName, nil];
    LMDrawTabularString(LMFitTabular(message, NSWidth([self bounds]), attrs), NSMakePoint(0, 0), attrs);
}
@end
