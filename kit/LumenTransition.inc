// SPDX-License-Identifier: LGPL-2.1-or-later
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
    BOOL reveal;
}
@end
@implementation LMTransitionTrack
- (void)dealloc { [view release]; [super dealloc]; }
@end

@implementation LMTransition
- (id)init { return [self initWithMotion:LMMotionMode]; }
- (id)initWithMotion:(LMMotionSpec)motion {
    if ((self = [super init])) {
        tracks = [NSMutableArray new];
        spec = motion;
    }
    return self;
}
- (void)dealloc {
    [tracks release];
    [super dealloc];
}
- (void)move:(NSView *)view from:(NSRect)closed to:(NSRect)open {
    LMTransitionTrack *track = [LMTransitionTrack new];
    track->view = [view retain];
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
- (void)present {
    presented = YES;
    double t = LMMotionProgress(spec, fraction);
    t = MIN(1, MAX(0, t)); // Never overshoot a hit target.
    for (LMTransitionTrack *track in tracks) {
        NSRect a = track->closed, b = track->open;
        NSView *view = track->view;
        NSRect rect = t == 0 ? a : b;
        if (t > 0 && t < 1) {
            // Round shared edges once so adjacent views never form a seam.
            CGFloat x = round(NSMinX(a) + (NSMinX(b)-NSMinX(a))*t);
            CGFloat y = round(NSMinY(a) + (NSMinY(b)-NSMinY(a))*t);
            rect = NSMakeRect(x, y, round(NSMaxX(a) + (NSMaxX(b)-NSMaxX(a))*t)-x,
                                    round(NSMaxY(a) + (NSMaxY(b)-NSMaxY(a))*t)-y);
        }
        if (track->reveal) {
            [(LMRevealView *)view setAcceptingInput:expanded];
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
    [self present];
}
- (void)advance:(NSTimer *)sender {
    NSTimeInterval now = LMMotionNow();
    double delta = (now - updated) * 1000 / spec.milliseconds;
    updated = now;
    fraction += expanded ? delta : -delta;
    if (fraction <= 0 || fraction >= 1 || LMReducedMotion()) {
        fraction = expanded;
        [self stop];
    }
    [self present];
}
- (void)setExpanded:(BOOL)open animated:(BOOL)animated {
    if (!presented || !animated || spec.milliseconds <= 0 || LMReducedMotion()) {
        [self seek:open ? 1 : 0];
        return;
    }
    if (expanded == open && (clock || fraction == open)) return;
    expanded = open;
    // Reverse from the last painted frame, retracing only the distance used.
    updated = LMMotionNow();
    [self present];
    if (fraction == open) { [self stop]; return; }
    if (clock) return;
    clock = [NSTimer scheduledTimerWithTimeInterval:1./60 target:self
        selector:@selector(advance:) userInfo:nil repeats:YES];
    [[NSRunLoop currentRunLoop] addTimer:clock forMode:NSEventTrackingRunLoopMode];
    [[NSRunLoop currentRunLoop] addTimer:clock forMode:NSModalPanelRunLoopMode];
}
@end
