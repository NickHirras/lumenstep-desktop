// SPDX-License-Identifier: LGPL-2.1-or-later
#pragma once
#import "LumenKit.h"
#import "LumenMotion.h"

// Publish completed units, not attempted ones. A zero total means unknown.
// The owner supplies a persistent text summary and owns cancellation, the
// initial activity delay and the final outcome. Update only on the UI thread.
@interface LMProgress : NSView {
    NSUInteger completedUnits, totalUnits;
    NSString *operationLabel;
    LMSpring edge;
    NSTimeInterval requested;
    BOOL working, wavy;
    CGFloat trackThickness;
}
- (void)setCompleted:(NSUInteger)completed total:(NSUInteger)total label:(NSString *)label;
- (void)setActive:(BOOL)active;   // Hide and stop at the end of a job.
- (void)setWorking:(BOOL)working; // Unknown effort within the next unit.
// The frame reserves the full envelope including wave amplitude.
- (void)setThickness:(CGFloat)points;
- (void)setWavy:(BOOL)wavy;
- (double)displayedFraction;
- (NSString *)accessibilityRole;
- (NSString *)accessibilityLabel;
- (NSString *)accessibilityHelp;
- (NSNumber *)accessibilityValue;
@end
