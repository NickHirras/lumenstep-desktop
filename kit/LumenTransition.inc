// SPDX-License-Identifier: LGPL-2.1-or-later
#pragma once
#import "LumenTransition.h"
#import "LumenKit.h"

@implementation LMSelectionMark
- (BOOL)isFlipped { return YES; }
- (NSView *)hitTest:(NSPoint)point { return nil; }
- (void)drawRect:(NSRect)dirty {
    NSRect box = [self bounds];
    [LMColorAccentSoft() setFill];
    [[NSBezierPath bezierPathWithRoundedRect:box xRadius:LMRadiusControl yRadius:LMRadiusControl] fill];
    // A shape cue even without color. No moving border through the text.
    CGFloat w = MIN(LMSpace6, NSWidth(box));
    NSRect line = NSMakeRect(floor(NSMidX(box)-w/2), NSMaxY(box)-LMStrokeFocus, w, LMStrokeFocus);
    [LMColorAccentText() setFill];
    [[NSBezierPath bezierPathWithRoundedRect:line xRadius:LMStrokeRule yRadius:LMStrokeRule] fill];
}
@end

@implementation LMRevealView
- (id)initWithFrame:(NSRect)frame {
    if ((self = [super initWithFrame:frame])) [self setAutoresizesSubviews:NO];
    return self;
}
- (BOOL)isFlipped { return YES; }
- (void)setAcceptingInput:(BOOL)value { acceptingInput = value; }
- (BOOL)acceptsFirstResponder { return NO; }
- (NSView *)hitTest:(NSPoint)point {
    return acceptingInput ? [super hitTest:point] : nil;
}
@end

@interface LMTransitionTrack : NSObject {
@public
    NSView *view;
    NSRect closed, open;
    BOOL reveal, reverse, selection;
}
@end
@implementation LMTransitionTrack
- (void)dealloc { [view release]; [super dealloc]; }
@end

@implementation LMTransition
- (id)init { return [self initWithSpring:LMSpringSpatialDefault]; }
- (id)initWithMotion:(LMMotionSpec)motion {
    if ((self = [super init])) {
        tracks = [NSMutableArray new];
        spec = motion;
    }
    return self;
}
- (id)initWithSpring:(LMSpringSpec)s {
    if ((self = [super init])) {
        tracks = [NSMutableArray new];
        springSpec = s;
        useSpring = YES;
    }
    return self;
}
- (void)dealloc {
    [tracks release];
    [super dealloc];
}
- (void)setLayoutDelegate:(id<LMTransitionLayout>)owner { layoutDelegate = owner; }
- (void)move:(NSView *)view from:(NSRect)closed to:(NSRect)open {
    LMTransitionTrack *track = [LMTransitionTrack new];
    track->view = [view retain];
    track->selection = [view isKindOfClass:[LMSelectionMark class]]
        && NSMinY(closed) == NSMinY(open) && NSHeight(closed) == NSHeight(open);
    hasMark |= track->selection;
    track->closed = closed;
    track->open = open;
    [tracks addObject:track];
    [track release];
}
- (void)reveal:(LMRevealView *)view frame:(NSRect)open edge:(NSRectEdge)edge {
    NSRect closed = open;
    if (edge == NSMaxXEdge) closed.origin.x = NSMaxX(open);
    if (edge == NSMaxYEdge) closed.origin.y = NSMaxY(open);
    if (edge == NSMinXEdge || edge == NSMaxXEdge) closed.size.width = 0;
    else closed.size.height = 0;
    [self move:view from:closed to:open];
    LMTransitionTrack *track = [tracks lastObject];
    track->reveal = YES;
}
- (void)exchange:(LMRevealView *)outgoing with:(LMRevealView *)incoming frame:(NSRect)frame {
    [self reveal:outgoing frame:frame edge:NSMaxXEdge];
    LMTransitionTrack *track = [tracks lastObject];
    track->reverse = YES;
    [self reveal:incoming frame:frame edge:NSMinXEdge];
}
- (void)present {
    presented = YES;
    double progress = useSpring ? spring.value : LMMotionProgress(spec, fraction);
    if (!useSpring) progress = MIN(1, MAX(0, progress)); // Never overshoot a Bézier hit target.
    for (LMTransitionTrack *track in tracks) {
        double raw = track->reverse ? 1 - progress : progress;
        double t = track->reveal ? MIN(1, MAX(0, raw)) : raw;
        NSRect a = track->closed, b = track->open;
        NSView *view = track->view;
        NSRect rect = t == 0 ? a : b;
        if (track->selection) {
            BOOL mirrored = NSMinX(a) > NSMinX(b);
            double lo = mirrored ? mark.right.value : mark.left.value;
            double hi = mirrored ? mark.left.value : mark.right.value;
            CGFloat x = round(NSMinX(a) + (NSMinX(b)-NSMinX(a))*MIN(1,MAX(0,lo)));
            CGFloat end = round(NSMaxX(a) + (NSMaxX(b)-NSMaxX(a))*MIN(1,MAX(0,hi)));
            rect = NSMakeRect(x, NSMinY(a), end-x, NSHeight(a));
        } else if (t != 0 && t != 1) {
            // Round shared edges once so adjacent views never form a seam.
            CGFloat x = round(NSMinX(a) + (NSMinX(b)-NSMinX(a))*t);
            CGFloat y = round(NSMinY(a) + (NSMinY(b)-NSMinY(a))*t);
            rect = NSMakeRect(x, y, round(NSMaxX(a) + (NSMaxX(b)-NSMaxX(a))*t)-x,
                                    round(NSMaxY(a) + (NSMaxY(b)-NSMaxY(a))*t)-y);
        }
        if (track->reveal) {
            [(LMRevealView *)view setAcceptingInput:expanded != track->reverse];
            if (NSIsEmptyRect(rect)) {
                [view setHidden:YES];
                continue;
            }
            [view setHidden:NO];
        }
        if (!NSEqualRects([view frame], rect)) [view setFrame:rect];
        if (track->reveal) {
            CGFloat y = [[view superview] isFlipped] ? NSMaxY(b)-NSMaxY(rect) : NSMinY(rect)-NSMinY(b);
            [view setBoundsOrigin:NSMakePoint(NSMaxX(b)-NSMaxX(rect), y)];
        }
        [view setNeedsDisplay:YES];
    }
    [layoutDelegate transition:self layoutAtProgress:progress];
}
- (BOOL)isRunning { return clock != nil; }
- (void)stop {
    [clock invalidate];
    clock = nil;
}
- (void)seek:(double)time {
    [self stop];
    fraction = MIN(1, MAX(0, time));
    expanded = fraction > 0;
    if (useSpring) spring = (LMSpring){.value=fraction, .destination=fraction, .spec=springSpec};
    if (hasMark) {
        mark = (LMMarkSpring){0};
        LMMarkTarget(&mark, YES, 0, NO);
        LMMarkAdvance(&mark, fraction * LMMotionMode.milliseconds/1000);
        // Scrubbing has no residual clock or velocity. A subsequent live
        // command starts at the sampled geometry, even hours later.
        mark.left.end = mark.right.end = 0;
        mark.left.velocity = mark.right.velocity = 0;
    }
    [self present];
}
- (void)advance:(NSTimer *)sender {
    NSTimeInterval now = LMMotionNow();
    if (LMReducedMotion()) { [self seek:expanded]; return; }
    BOOL moving = NO;
    if (useSpring) {
        moving = LMSpringAdvance(&spring, now);
        fraction = spring.value;
    } else {
        double delta = (now - updated) * 1000 / spec.milliseconds;
        updated = now;
        fraction += expanded ? delta : -delta;
        fraction = MIN(1, MAX(0, fraction));
        moving = fraction != expanded;
    }
    BOOL settling = hasMark && LMMarkAdvance(&mark, now);
    if (!moving && !settling) [self stop];
    [self present];
}
- (void)setExpanded:(BOOL)open animated:(BOOL)animated {
    if (!presented || !animated || (!useSpring && spec.milliseconds <= 0) || LMReducedMotion()) {
        [self seek:open ? 1 : 0];
        return;
    }
    if (expanded == open && (clock || (!useSpring && fraction == open) || (useSpring && spring.value == open && !spring.end))) return;
    expanded = open;
    // Reverse from the last painted frame, retaining instantaneous velocity.
    updated = LMMotionNow();
    if (useSpring) LMSpringTargetSpec(&spring, open ? 1.0 : 0.0, updated, springSpec, NO);
    if (hasMark) LMMarkTarget(&mark, open, updated, NO);
    [self present];
    if (!useSpring && fraction == open && !hasMark) { [self stop]; return; }
    if (useSpring && !spring.end && !hasMark) { [self stop]; return; }
    if (clock) return;
    clock = [NSTimer scheduledTimerWithTimeInterval:1./60 target:self
        selector:@selector(advance:) userInfo:nil repeats:YES];
    [[NSRunLoop currentRunLoop] addTimer:clock forMode:NSEventTrackingRunLoopMode];
    [[NSRunLoop currentRunLoop] addTimer:clock forMode:NSModalPanelRunLoopMode];
}
@end

@implementation LMDisclosure
- (id)initWithLayoutDelegate:(id<LMTransitionLayout>)delegate {
    if ((self = [super init])) owner = delegate;
    return self;
}
- (void)stopClock {
    [clock invalidate];
    clock = nil;
}
- (void)invalidate {
    [self stopClock];
    owner = nil;
}
- (void)dealloc {
    [self invalidate];
    [super dealloc];
}
- (CGFloat)height { return MAX(0, round(spring.value)); }
- (CGFloat)destinationHeight { return targetHeight; }
- (double)velocity { return spring.velocity; }
- (BOOL)isRunning { return clock != nil; }
- (void)settle {
    [self stopClock];
    spring = (LMSpring){.value = targetHeight, .destination = targetHeight,
        .spec = LMSpringSpatialDefault, .quantum = 0.25};
}
- (void)advance:(NSTimer *)sender {
    NSTimeInterval now = LMMotionNow();
    BOOL reduced = LMReducedMotion();
    BOOL moving = NO;
    if (reduced) {
        [self settle];
    } else {
        moving = LMSpringAdvance(&spring, now);
        if (!moving) [self stopClock];
    }
    CGFloat progress = moving ? 0.5 : 1.0;
    [owner transition:(LMTransition *)self layoutAtProgress:progress];
}
- (void)setHeight:(CGFloat)destination animated:(BOOL)animated {
    destination = MAX(0, destination);
    if (presented && destination == targetHeight && (clock || (!animated && fabs(spring.value - destination) < 0.25))) return;
    BOOL instant = !presented || !animated || LMReducedMotion();
    presented = YES;
    targetHeight = destination;
    NSTimeInterval now = LMMotionNow();
    if (!clock && !spring.end) {
        spring.value = [self height];
        spring.velocity = 0;
    }
    LMSpringTargetSpatial(&spring, destination, now, LMSpringSpatialDefault, 0.25, instant);
    if (!spring.end) {
        [self stopClock];
        [owner transition:(LMTransition *)self layoutAtProgress:1.0];
        return;
    }
    if (!clock) {
        clock = [NSTimer scheduledTimerWithTimeInterval:1.0 / 60.0 target:self
            selector:@selector(advance:) userInfo:nil repeats:YES];
        [[NSRunLoop currentRunLoop] addTimer:clock forMode:NSEventTrackingRunLoopMode];
        [[NSRunLoop currentRunLoop] addTimer:clock forMode:NSModalPanelRunLoopMode];
    }
    [owner transition:(LMTransition *)self layoutAtProgress:0.0];
}
@end
