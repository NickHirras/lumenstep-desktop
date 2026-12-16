// SPDX-License-Identifier: LGPL-2.1-or-later
// LTTerminalView: Native GNUstep AppKit terminal emulator NSView backed by
// libvterm and forkpty for LumenStep Terminal.
#pragma once

#import <AppKit/AppKit.h>

extern NSString *const LTTerminalTitleDidChange;
extern NSString *const LTTerminalDidExit;
extern NSString *const LTTerminalElevatedDidChange;

@class LTSession;

@interface LTTerminalView : NSView {
    LTSession *session;

    // Typography & cell grid metrics
    CGFloat fontSize;
    NSFont *regularFont;
    NSFont *boldFont;
    NSFont *italicFont;
    NSFont *boldItalicFont;
    CGFloat cellWidth;
    CGFloat cellHeight;
    CGFloat fontAscent;
    CGFloat padX;
    CGFloat padY;
    CGFloat scrollbarWidth;

    // Viewport scroll offset (lines above bottom; 0 = live screen)
    NSUInteger scrollOffset;
    BOOL draggingScrollbar;

    // Mouse and keyboard share one highlighted range in virtual rows.
    BOOL keyboardSelection;
    NSInteger keyboardAnchor, keyboardCaret;
    NSUInteger evictedLinesSeen;
    BOOL selecting;
    BOOL hasSelection;
    NSUInteger selAnchorRow;
    int selAnchorCol;
    NSUInteger selEndRow;
    int selEndCol;
    int lastMouseRow;
    int lastMouseCol;
    BOOL mouseDownForwarded;

    // Find state
    NSString *lastFindText;
    BOOL hasFindMatch;
    NSRange findPosition;
    NSUInteger findMatchRow;
    int findMatchStartCol;
    int findMatchEndCol;

    // Focus, bell & cursor blink state
    BOOL viewFocused;
    BOOL windowKey;
    BOOL cursorBlinkPhaseOn;
    NSTimer *blinkTimer;
    id blinkTimerTarget;
    BOOL visualBellActive;
    NSTimer *bellTimer;
    id bellTimerTarget;
    CGFloat copyFlash; // 1 just after a copy, fading to 0
    NSTimeInterval copyFlashStart;
    NSTimer *copyFlashTimer;
    id copyFlashTimerTarget;
}

- (id)initWithFrame:(NSRect)frame;
- (void)startShell;
- (void)stopShell;
- (NSString *)terminalTitle;
- (BOOL)hasExited;
- (BOOL)isElevated;
- (void)copy:(id)sender;
- (void)paste:(id)sender;
- (void)clearScrollback:(id)sender;
- (void)setFontSize:(CGFloat)size;
- (NSRange)findPosition;
- (void)findText:(NSString *)text backwards:(BOOL)backwards;

@end
