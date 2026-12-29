// SPDX-License-Identifier: LGPL-2.1-or-later
// How much of something is left: a battery, a plan's allowance, room on a disk. A level, not
// progress: nothing is being done, and it never moves by itself.
// Follow docs/hig/controls.md, "Level meters".
//
//     LMMeter *meter = [[[LMMeter alloc] initWithFrame:NSZeroRect] autorelease];
//     [meter setLeft:12];
//     [meter setLabel:@"This week, 12% left, resets Sunday at 9:00 AM"];
//
// Put the same words beside it: the color is never the only thing that says it is low. Where the
// amount is not known, show no meter. An empty one says that nothing is left.
//
// Import LumenMeter.inc once per executable.
#pragma once
#import "LumenKit.h"

typedef NS_ENUM(NSInteger, LMMeterTone) {
    LMMeterPlenty,
    LMMeterLow,        // LMPowerLowPercent or less
    LMMeterCritical,   // LMPowerCriticalPercent or less, and empty
    LMMeterFilling     // it is being filled, such as a battery that charges
};

static inline LMMeterTone LMMeterToneFor(NSInteger left) {
    return left <= LMPowerCriticalPercent ? LMMeterCritical : left <= LMPowerLowPercent ? LMMeterLow : LMMeterPlenty;
}
// How far the fill of a track this long reaches. Something left is always seen, and so is something gone.
CGFloat LMMeterReach(NSInteger left, NSSize track);
// For a view that draws a whole card by itself and has words of its own for assistive technology.
void LMDrawMeter(NSRect track, NSInteger left, LMMeterTone tone, BOOL rtl);

// The track fills the view. Give it LMSizeMeterTrack as height, times the text scale.
@interface LMMeter : NSView {
    NSInteger left;
    NSString *label;
    BOOL rtl;
}
- (void)setLeft:(NSInteger)percent;   // 0 to 100
- (NSInteger)left;
- (LMMeterTone)tone;
- (void)setRightToLeft:(BOOL)flag;
// The one sentence assistive technology reads: what it measures, how much is left, and what follows.
- (void)setLabel:(NSString *)sentence;
- (NSString *)accessibilityLabel;
- (NSString *)accessibilityRole;
@end
