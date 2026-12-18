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
