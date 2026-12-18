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

// One group of persistent views, two layouts. Views omitted from the group
// stay put. Install a new group when the enclosing geometry changes.
@interface LMTransition : NSObject {
    NSMutableArray *tracks;
    LMMotionSpec spec;
    NSTimer *clock;
    double fraction;
    NSTimeInterval updated;
    BOOL expanded, presented;
}
- (id)initWithMotion:(LMMotionSpec)motion;
- (void)move:(NSView *)view from:(NSRect)closed to:(NSRect)open;
- (void)reveal:(LMRevealView *)view frame:(NSRect)open edge:(NSRectEdge)edge;
- (void)setExpanded:(BOOL)open animated:(BOOL)animated;
- (BOOL)isRunning;
- (void)stop;
// Direct manipulation or a scrubber. Fraction is normalized time before easing.
- (void)seek:(double)time;
@end
