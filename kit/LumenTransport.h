// SPDX-License-Identifier: LGPL-2.1-or-later
#pragma once
#import "LumenBar.h"

#import "LumenValue.h"

@interface LMTransportSlider : LMValueSlider
@end

// Supply a new identity on every load, including repeats of the same file.
// The target handles the seek action in seconds and the separate toggle action.
@interface LMPlaybackTime : LMTransportSlider {
    id identity;
    SEL toggle;
    double clockValue;
    BOOL trackingTime;
}
- (void)setToggleAction:(SEL)action;
- (void)displaySeconds:(double)value duration:(double)duration identity:(id)key;
- (void)cancelTrackingTime;
- (BOOL)isTrackingTime;
@end

typedef enum { LMTransportPlay, LMTransportPause, LMTransportPrevious, LMTransportNext } LMTransportSymbol;
@interface LMTransportButton : LMBarButton {
    LMTransportSymbol symbol;
}
- (void)setSymbol:(LMTransportSymbol)value name:(NSString *)name;
@end

// A graduated percentage slider. Supply the route's stable identity, or nil
// when unavailable. A drag previews locally and sends one action on release.
@interface LMLevelSlider : LMTransportSlider {
    id route;
    BOOL trackingLevel, muted;
    NSInteger confirmed, digits, draft;
    LMSpring position, grip;
    NSTimeInterval requested;
}
- (void)setMaximumLevel:(NSInteger)maximum;
- (NSInteger)maximumLevel;
- (void)displayLevel:(NSInteger)value muted:(BOOL)state identity:(id)key;
- (void)cancelLevel;
- (BOOL)isEditingLevel;
@end

// Feed normalized sample peaks while a visible measurement is active.
// A missing sample is distinct from a measured zero. Reset on source change.
@interface LMPeakMeter : NSView {
    double level, peak;
    NSTimeInterval last, hold;
    BOOL measured;
}
- (void)observePeak:(double)value at:(NSTimeInterval)time;
- (void)reset;
- (double)level;
- (double)peak;
@end
