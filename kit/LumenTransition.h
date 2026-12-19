// SPDX-License-Identifier: LGPL-2.1-or-later
#pragma once
#import "LumenMotion.h"

// Decorative, non-interactive selection behind a pair of transparent buttons.
@interface LMSelectionMark : NSView @end

// A flipped clipping container. Lay out its children once at the open size.
// The edge is in the parent coordinate system (minY is top in a flipped view).
@interface LMRevealView : NSView {
    BOOL acceptingInput;
}
- (void)setAcceptingInput:(BOOL)value;
@end

@class LMTransition;
@protocol LMTransitionLayout
// For adaptive layouts which cannot be expressed by two fixed rectangles.
- (void)transition:(LMTransition *)change layoutAtProgress:(CGFloat)progress;
@end

// One group of persistent views, two layouts. Views omitted from the group
// stay put. Install a new group when the enclosing geometry changes.
@interface LMTransition : NSObject {
    NSMutableArray *tracks;
    LMMotionSpec spec;
    LMSpringSpec springSpec;
    LMSpring spring;
    NSTimer *clock;
    double fraction;
    NSTimeInterval updated;
    BOOL expanded, presented, hasMark, useSpring;
    LMMarkSpring mark;
    id<LMTransitionLayout> layoutDelegate;
}
- (id)initWithMotion:(LMMotionSpec)motion;
- (id)initWithSpring:(LMSpringSpec)springSpec;
// Non-owning. Clear before tearing down the owner.
- (void)setLayoutDelegate:(id<LMTransitionLayout>)owner;
- (void)move:(NSView *)view from:(NSRect)closed to:(NSRect)open;
- (void)reveal:(LMRevealView *)view frame:(NSRect)open edge:(NSRectEdge)edge;
// Two pages occupy one slot. The incoming page enters from the left.
- (void)exchange:(LMRevealView *)outgoing with:(LMRevealView *)incoming frame:(NSRect)frame;
- (void)setExpanded:(BOOL)open animated:(BOOL)animated;
- (BOOL)isRunning;
- (void)stop;
// Direct manipulation or a scrubber. Fraction is normalized time before easing.
- (void)seek:(double)time;
@end

// Animate a disclosure between arbitrary heights (e.g. hidden, Find,
// Find and Replace) with a pixel-space spring that preserves velocity
// across mid-flight reversals and multi-step height changes.
@interface LMDisclosure : NSObject {
    id<LMTransitionLayout> owner;
    LMSpring spring;
    NSTimer *clock;
    CGFloat targetHeight;
    BOOL presented;
}
- (id)initWithLayoutDelegate:(id<LMTransitionLayout>)delegate;
- (void)setHeight:(CGFloat)destination animated:(BOOL)animated;
- (CGFloat)height;
- (CGFloat)destinationHeight;
- (double)velocity;
- (BOOL)isRunning;
- (void)settle;
- (void)invalidate;
@end
