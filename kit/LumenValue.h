// SPDX-License-Identifier: LGPL-2.1-or-later
#pragma once
#import "LumenKit.h"
#import "LumenMotion.h"

// A value the person just set outranks an older reading of it.
//
// A control that shows the state of something else, such as the brightness,
// changes at once and sends the change on its way. A reading taken before the
// change arrived still has the old value, and shown, it makes the control jump
// back and forth. Keep one zero-initialized LMChosenValue beside each such
// control. Ask LMChosenOutranks before showing a reading. A reading that has
// to wait is kept, and LMChosenDue hands it over once LMTimeValueSettle has
// passed: then it is not old but what the change came to, such as a value the
// device rounded or refused. A switch uses 0 and 1.
typedef struct {
    double value, kept;
    NSTimeInterval until;
    BOOL pressed, keeping;
} LMChosenValue;

// A press or drag begins. Every reading waits until it is let go.
static inline void LMChosenPress(LMChosenValue *chosen) { chosen->pressed = YES; }
// The person set this value, by a drag, a key or a click.
static inline void LMChosenSet(LMChosenValue *chosen, double value, NSTimeInterval now) {
    chosen->value = value;
    chosen->until = now + LMTimeValueSettle/1000.;
    chosen->keeping = NO;    // What was kept is older than this.
}
static inline void LMChosenRelease(LMChosenValue *chosen, NSTimeInterval now) {
    chosen->pressed = NO;
    if (chosen->until) chosen->until = now + LMTimeValueSettle/1000.;
}
// The control shows something else now, or the change was refused.
static inline void LMChosenForget(LMChosenValue *chosen) { *chosen = (LMChosenValue){0}; }
// YES when the control should go on showing what it shows. A reading within
// the tolerance is the change arriving, and is shown.
static inline BOOL LMChosenOutranks(LMChosenValue *chosen, double reading, double tolerance, NSTimeInterval now) {
    if (!chosen->pressed) {
        if (!chosen->until || now >= chosen->until) { LMChosenForget(chosen); return NO; }
        if (fabs(reading - chosen->value) <= tolerance) { chosen->keeping = NO; return NO; }
    }
    chosen->kept = reading;
    chosen->keeping = YES;
    return YES;
}
// YES once, when a kept reading is to be shown after all.
static inline BOOL LMChosenDue(LMChosenValue *chosen, double *reading, NSTimeInterval now) {
    if (!chosen->keeping || chosen->pressed || now < chosen->until) return NO;
    *reading = chosen->kept;
    LMChosenForget(chosen);
    return YES;
}

// A bounded slider with one keyboard, assistive and AppKit action path.
@interface LMValueSlider : NSSlider {
    LMChosenValue chosen;
}
- (double)lumenAccessibilityStep;
- (BOOL)lumenAccessibilitySetValue:(double)value;
- (BOOL)adjustForKey:(unichar)key;
// Show what the thing the slider controls says its value is. While a drag
// lasts and until a change has had time to arrive, an older reading waits.
// Use -setDoubleValue: only for a value that did not come from a reading.
- (void)displayReading:(double)value;
// The change was refused, or the slider now stands for something else.
- (void)forgetChosenValue;
// For subclasses: a reading is to be shown now.
- (void)showReading:(double)value;
@end
