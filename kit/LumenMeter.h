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
    LMMeterFilling,    // it is being filled, such as a battery that charges
    LMMeterToneHeld    // a reading that is only old: the secondary label color, whatever the amount
};

static inline LMMeterTone LMMeterToneFor(NSInteger left) {
    return left <= LMPowerCriticalPercent ? LMMeterCritical : left <= LMPowerLowPercent ? LMMeterLow : LMMeterPlenty;
}
// The tone of every battery row. An old reading says nothing about now, so it comes before the rest.
static inline LMMeterTone LMMeterToneForBattery(NSInteger left, BOOL charging, BOOL held) {
    return held ? LMMeterToneHeld : charging ? LMMeterFilling : LMMeterToneFor(left);
}
// The tone a service names: "plenty", "low", "critical", "filling" or "held".
// NO for "none" or anything else, which leaves *tone alone: draw no meter.
static inline BOOL LMMeterToneNamed(NSString *name, LMMeterTone *tone) {
    NSString *const names[] = { @"plenty", @"low", @"critical", @"filling", @"held" };
    for (NSInteger i = 0; i <= LMMeterToneHeld; i++)
        if ([names[i] isEqual:name]) { *tone = (LMMeterTone)i; return YES; }
    return NO;
}
// How far the fill of a track this long reaches. Something left is always seen, and so is something gone.
CGFloat LMMeterReach(NSInteger left, NSSize track);
// For a view that draws a whole card by itself and has words of its own for assistive technology.
void LMDrawMeter(NSRect track, NSInteger left, LMMeterTone tone, BOOL rtl);
// The same, for a card that fades in or out as a whole.
void LMDrawFadedMeter(NSRect track, NSInteger left, LMMeterTone tone, BOOL rtl, CGFloat alpha);

// The track fills the view. Give it LMSizeMeterTrack as height, times the text scale.
@interface LMMeter : NSView {
    NSInteger left;
    NSString *label;
    BOOL rtl, charging, held;
}
- (void)setLeft:(NSInteger)percent;   // 0 to 100
- (NSInteger)left;
- (LMMeterTone)tone;
// For a battery: the tone is then LMMeterToneForBattery's.
- (void)setCharging:(BOOL)filling held:(BOOL)old;
- (void)setRightToLeft:(BOOL)flag;
// The one sentence assistive technology reads: what it measures, how much is left, and what follows.
- (void)setLabel:(NSString *)sentence;
- (NSString *)accessibilityLabel;
- (NSString *)accessibilityRole;
@end
