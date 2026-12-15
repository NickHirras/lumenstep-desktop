// SPDX-License-Identifier: GPL-2.0-or-later
#pragma once
#import <AppKit/AppKit.h>
#import "../kit/LumenKit.h"
#import "LMCalcEngine.h"

typedef enum {
    LMCalcModeScientific = 0,
    LMCalcModeStandard   = 1
} LMCalcMode;

@class LMCalcController;

@interface LMCalcSurfaceView : NSView {
    LMCalcController *controller;
    NSInteger hoveredKey;
    NSInteger pressedKey;
    NSInteger hoveredHistory;
    NSInteger hoveredControl;
    CGFloat historyScroll;
}
- (id)initWithFrame:(NSRect)frame controller:(LMCalcController *)ctrl;
- (BOOL)ownsHeaderPoint:(NSPoint)point;
- (void)resetScroll;
@end

@interface LMCalcController : NSObject {
    NSWindow *window;
    LMCalcSurfaceView *surface;
    LMCalcEngine *engine;
    LMCalcMode mode;
    BOOL showHistory;
    BOOL secondActive;
    NSMutableString *expression;
    NSString *lastExpressionLabel;
    NSString *errorText;
    NSString *statusToast;
    BOOL justEvaluated;
    NSInteger historyCursor;
    NSTimer *toastTimer;
}

- (id)init;
- (void)showWindow;
- (NSWindow *)window;
- (LMCalcEngine *)engine;

- (LMCalcMode)mode;
- (void)setMode:(LMCalcMode)newMode;
- (BOOL)showHistory;
- (void)toggleHistory:(id)sender;
- (BOOL)secondActive;
- (void)toggleSecond;

- (NSString *)expression;
- (NSString *)lastExpressionLabel;
- (NSString *)errorText;
- (NSString *)statusToast;
- (NSString *)livePreview;

// Actions
- (void)insertToken:(NSString *)token;
- (void)insertFunction:(NSString *)fnName;
- (void)applyUnaryOperator:(NSString *)op;
- (void)toggleSign;
- (void)backspace:(id)sender;
- (void)clearAll:(id)sender;
- (void)evaluate:(id)sender;
- (void)copyResult:(id)sender;
- (void)copyExpression:(id)sender;
- (void)pasteExpression:(id)sender;
- (void)recallHistoryAtIndex:(NSUInteger)idx loadExpression:(BOOL)loadExpr;
- (void)stepHistory:(NSInteger)delta;
- (void)clearHistory:(id)sender;

// Angle and memory
- (void)setAngleDegrees:(id)sender;
- (void)setAngleRadians:(id)sender;
- (void)setAngleGradians:(id)sender;
- (void)memoryClear:(id)sender;
- (void)memoryRecall:(id)sender;
- (void)memoryAdd:(id)sender;
- (void)memorySubtract:(id)sender;

// Mode menu helpers
- (void)switchToStandard:(id)sender;
- (void)switchToScientific:(id)sender;
- (void)showAbout:(id)sender;

// Keyboard
- (BOOL)handleKeyEvent:(NSEvent *)event;

@end
