// SPDX-License-Identifier: LGPL-2.1-or-later
#pragma once
#import "LumenProgress.h"

@implementation LMProgress
- (id)initWithFrame:(NSRect)frame
{
    if ((self = [super initWithFrame:frame])) {
        working = wavy = YES;
        trackThickness = LMSizeProgressTrack;
        envelope = (LMSpring){.value=1.0, .destination=1.0, .spec=LMSpringEffectsDefault};
        NSNotificationCenter *center = [NSNotificationCenter defaultCenter];
        [center addObserver:self selector:@selector(refreshTrack:)
                       name:LMAppearanceDidChangeNotification object:nil];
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
    return [window isKeyWindow] && [window isVisible] && ![window isMiniaturized] &&
        ![self isHiddenOrHasHiddenAncestor] && !LMReducedMotion();
}
- (void)refreshTrack:(NSNotification *)note
{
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

- (void)drawRect:(NSRect)dirty
{
    NSRect bounds = [self bounds];
    CGFloat width = NSWidth(bounds), height = NSHeight(bounds);
    if (width <= 0 || height <= 0) return;
    NSTimeInterval now = LMMotionNow();
    BOOL animate = [self canMove];
    if (!animate) LMSpringTargetSpec(&edge,edge.destination,now,LMSpringEffectsFast,YES);
    BOOL advancing = LMSpringAdvance(&edge,now);
    LMPalette palette = LMPaletteCurrent();
    CGFloat y = NSMidY(bounds), thickness = MIN(height,trackThickness);
    CGFloat end = width * [self displayedFraction];
    CGFloat gap = LMSizeProgressGap;
    BOOL rtl = [self userInterfaceLayoutDirection] == NSUserInterfaceLayoutDirectionRightToLeft;
    [NSGraphicsContext saveGraphicsState];
    NSAffineTransform *transform = [NSAffineTransform transform];
    [transform translateXBy:rtl ? NSMaxX(bounds) : NSMinX(bounds) yBy:0];
    if (rtl) [transform scaleXBy:-1 yBy:1];
    [transform concat];

    // A detached ripple in the *unfilled* rail reports work, never distance.
    // Its footprint is fixed. Taper to zero at both ends to join the rail.
    CGFloat start = end > 0 ? end + gap : 0;
    CGFloat reserve = totalUnits ? gap*2 + thickness : 0;
    CGFloat span = MIN(LMSizeProgressWave,width-start-reserve);
    BOOL wantWave = working && wavy && (!totalUnits || completedUnits < totalUnits) && height > thickness;
    LMSpringTargetSpec(&envelope, wantWave ? 1.0 : 0.0, now, LMSpringEffectsDefault, !animate);
    BOOL envMoving = LMSpringAdvance(&envelope, now);
    BOOL ripple = (working || envelope.value > 0.02) && (!totalUnits || (wavy && completedUnits < totalUnits && height > thickness))
        && span >= LMSpace4 && span > thickness;
    CGFloat amplitude = wavy ? MIN(LMSpace1,(height-thickness)*.5) * MIN(1.0, MAX(0.0, envelope.value)) : 0;
    double phase = animate && ripple ? fmod(now*1000.0/LMTimeProgressCycle,1.) * 2*M_PI : 0;
    if (ripple && !totalUnits) {
        start = (width-span)*.5;
        // A flat indeterminate mark moves locally around the center.
        if (!amplitude) start += MIN(start,LMSpace2) * sin(phase);
    }
    if (end > 0) {
        [LMRawColor(palette.accentFill) setFill];
        CGFloat radius = MIN(thickness,end)*.5;
        [[NSBezierPath bezierPathWithRoundedRect:NSMakeRect(0,y-thickness*.5,end,thickness)
            xRadius:radius yRadius:radius] fill];
    }
    CGFloat tail = ripple ? start + span + gap : start;
    [LMRawColor(palette.track) setFill];
    if (tail < width) {
        CGFloat radius = MIN(thickness,width-tail)*.5;
        [[NSBezierPath bezierPathWithRoundedRect:NSMakeRect(tail,y-thickness*.5,width-tail,thickness)
            xRadius:radius yRadius:radius] fill];
    }
    if (ripple) {
        if (start > gap && !totalUnits)
            [[NSBezierPath bezierPathWithRoundedRect:NSMakeRect(0,y-thickness*.5,start-gap,thickness)
                xRadius:thickness*.5 yRadius:thickness*.5] fill];
        NSBezierPath *wave = [NSBezierPath bezierPath];
        [wave setLineWidth:thickness];
        [wave setLineCapStyle:NSRoundLineCapStyle];
        [wave setLineJoinStyle:NSRoundLineJoinStyle];
        CGFloat length = span-thickness;
        NSInteger steps = ceil(length);
        for (NSInteger i=0; i<=steps; i++) {
            double u = (double)i/steps;
            CGFloat offset = amplitude * sin(M_PI*u) * sin(4*M_PI*u-phase);
            NSPoint p = NSMakePoint(start+thickness*.5+u*length,y+offset);
            if (!i) [wave moveToPoint:p]; else [wave lineToPoint:p];
        }
        [LMRawColor(palette.accentText) setStroke];
        [wave stroke];
    }
    if (totalUnits && tail+gap+thickness <= width) {
        [LMRawColor(palette.accentText) setFill];
        [[NSBezierPath bezierPathWithOvalInRect:NSMakeRect(width-thickness,y-thickness*.5,
            thickness,thickness)] fill];
    }
    [NSGraphicsContext restoreGraphicsState];
    if (animate && (advancing || ripple || envMoving)) LMRequestFrame(self,&requested);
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
    NSString *next = [text copy];
    [message release]; message = next;
    [announcement release]; announcement = [message copy];
    failure = error;
    [self setToolTip:message];
    [self setNeedsDisplay:YES];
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
    LMPalette p = LMPaletteCurrent();
    LMLabel(message,0,0,NSWidth([self bounds]),LMTypeLabelSize,NO,failure ? p.critical : p.mutedStrong);
}
@end
