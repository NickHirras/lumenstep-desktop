// SPDX-License-Identifier: LGPL-2.1-or-later
#pragma once
#import "LumenKit.h"
#import "LumenMotion.h"

typedef enum {
    LMProgressStyleLinear = 0,
    LMProgressStyleCircular = 1
} LMProgressStyle;

// Expressive shape-morphing loading indicator for short (< 5 s) unquantified waits
// where no real completion fraction or unit count exists. Settles to a calm
// stationary four-lobed clover emblem under Reduce Motion or when inactive.
@interface LMLoadingIndicator : NSView {
    NSString *operationLabel;
    LMSpring presence;
    NSTimeInterval startedAt, requested;
    BOOL working, contained;
    NSTimer *lmDelayTimer;
}
- (void)setLabel:(NSString *)label;
- (void)setContained:(BOOL)contained;
- (BOOL)isContained;
- (void)setActive:(BOOL)active;
- (void)setWorking:(BOOL)working;
- (void)setWorkingDelayed:(BOOL)working;
- (BOOL)isWorking;
- (NSString *)accessibilityRole;
- (NSString *)accessibilityLabel;
- (NSString *)accessibilityHelp;
- (NSNumber *)accessibilityValue;
@end

// Publish completed units, not attempted ones. A zero total means an unquantified
// initial phase of a sustained job and sweeps continuously until totals arrive.
// The owner supplies a persistent text summary and owns cancellation, the
// initial activity delay and the final outcome. Update only on the UI thread.
@interface LMProgress : NSView {
    NSUInteger completedUnits, totalUnits;
    NSString *operationLabel;
    LMSpring edge, envelope;
    NSTimeInterval requested;
    BOOL working, wavy;
    CGFloat trackThickness;
    LMProgressStyle progressStyle;
    NSTimer *lmDelayTimer;
}
- (void)setCompleted:(NSUInteger)completed total:(NSUInteger)total label:(NSString *)label;
- (void)setActive:(BOOL)active;   // Hide and stop at the end of a job.
- (void)setWorking:(BOOL)working; // Active effort on the next unit or indeterminate phase.
- (void)setWorkingDelayed:(BOOL)working; // Reveal and animate only after LMTimeActivityDelay (300 ms).
// The frame reserves the full envelope including wave amplitude.
- (void)setThickness:(CGFloat)points;
- (void)setWavy:(BOOL)wavy;
- (BOOL)isWavy;
- (void)setStyle:(LMProgressStyle)style;
- (LMProgressStyle)style;
- (double)displayedFraction;
- (NSString *)accessibilityRole;
- (NSString *)accessibilityLabel;
- (NSString *)accessibilityHelp;
- (NSNumber *)accessibilityValue;
@end

// Reserved transfer feedback. Keep the full count available between spoken
// milestones without announcing every item in a large batch.
@interface LMTransferStatus : NSView {
    NSString *message, *announcement;
    BOOL failure;
}
- (void)setMessage:(NSString *)text error:(BOOL)error;
- (void)setOperation:(NSString *)verb completed:(NSUInteger)done total:(NSUInteger)total;
- (NSString *)stringValue;
- (NSString *)accessibilityLabel;
@end
