// SPDX-License-Identifier: LGPL-2.1-or-later
#pragma once
// A private summary shown above the text it describes, shared by Mail and Reader.
// desktop/local_summarize.py runs the on-device model. The text and the summary
// travel over pipes and live only in memory. Locking the session, clearing the
// card or releasing it ends the work and forgets both.
// Import LMSummary.inc once per app, after LumenForm.inc.
#import <AppKit/AppKit.h>
#import "../kit/LumenBar.h"
#import "../kit/LumenProgress.h"
#import "../kit/LumenHelper.h"

typedef enum {
    LMSummaryIdle = 0,    // Nothing is shown.
    LMSummaryWorking,
    LMSummaryReady,
    LMSummaryMissing,     // No on-device model is installed.
    LMSummaryFailed
} LMSummaryState;

@class LMSummaryCard;
@protocol LMSummaryCardDelegate <NSObject>
// The state, the height or the lock changed. Lay the card out again.
- (void)summaryCardDidChange:(LMSummaryCard *)card;
// Where the keyboard goes when a focused card closes.
- (NSView *)summaryCardReturnView:(LMSummaryCard *)card;
@end

@interface LMSummaryCard : NSView <LMHelperDelegate> {
    id<LMSummaryCardDelegate> delegate;
    LMSummaryState state;
    NSDictionary *document;
    NSArray *bullets;
    NSString *summary, *modelName, *problem, *note, *caption;
    LMHelper *current;       // The one task whose answer is still wanted.
    NSMutableArray *tasks;   // Every task that has not exited, so each one is reaped.
    NSTimer *watch;
    BOOL wasLocked, lockUnreported;

    LMPalette palette;
    CGFloat textScale, controlHeight;
    BOOL rightToLeft;
    NSScrollView *scroller;
    NSView *page;
    LMLoadingIndicator *loader;
    NSTextField *titleLabel, *noteLabel;
    NSTextView *textView;
    LMBarButton *stopButton, *copyButton, *setUpButton, *assistantButton, *retryButton, *dismissButton;
}
+ (BOOL)sessionLocked;
- (id)initWithDelegate:(id<LMSummaryCardDelegate>)owner;
// Colors come from the surface behind the card, so reading themes apply.
- (void)setPalette:(LMPalette)colors textScale:(CGFloat)scale controlHeight:(CGFloat)height rightToLeft:(BOOL)rtl;
// Keys: kind (mail or article), title, author, date and body. Replaces any earlier work.
- (void)summarize:(NSDictionary *)text;
// Stop the work, forget the text and hide.
- (void)clear;
// NO while the session is locked. The delegate hears when that ends.
- (BOOL)isAvailable;
- (LMSummaryState)state;
- (BOOL)isShown;
- (BOOL)hasFocus;
- (NSString *)summary;
- (NSString *)message;
- (NSArray *)visibleButtons;
// Place the contents for this width. Returns the height to use, at most the
// limit. Past the limit the contents scroll. Returns 0 when nothing is shown.
- (CGFloat)layoutForWidth:(CGFloat)width limit:(CGFloat)limit;
// While the card is shown, Tab goes from the first view through the card to the
// second. Call after each layout.
- (void)joinTabOrderFrom:(NSView *)before to:(NSView *)after;
// Actions
- (void)stop:(id)sender;
- (void)dismiss:(id)sender;
- (void)copySummary:(id)sender;
- (void)tryAgain:(id)sender;
- (void)setUpModels:(id)sender;
- (void)askAssistant:(id)sender;
@end
