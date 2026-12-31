// SPDX-License-Identifier: LGPL-2.1-or-later
// LTTerminalView: Native GNUstep AppKit terminal emulator NSView backed by
// libvterm and forkpty for LumenStep Terminal.
#pragma once

#import <AppKit/AppKit.h>
#import "../kit/LumenMotion.h"
#import "LTSession.h"

extern NSString *const LTTerminalTitleDidChange;
extern NSString *const LTTerminalDidExit;
extern NSString *const LTTerminalElevatedDidChange;
extern NSString *const LTTerminalContainerDidChange;
extern NSString *const LTTerminalRemoteDidChange;
extern NSString *const LTConfirmMultilinePasteKey;

@interface LTTerminalView : NSView {
    LTSession *session;
    NSString *sessionID, *sessionHost, *customName, *defaultTitle, *initialDirectory, *startedContainer;
    NSString *lastRemoteOscTitle, *staleRemoteOscTitle;
    pid_t panePid, jobGroup;
    NSTimeInterval jobStart, modeCheckedAt;
    BOOL jobFinished, paneAlternate, paneMouse, autoCloseOnCleanExit;

    // Typography & cell grid metrics
    CGFloat fontSize, zoomStart;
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
    CGFloat scrollRemainder;
    NSInteger scrollMode;
    NSUInteger preFindOffset;
    NSString *pendingPaste, *pressedURL;
    pid_t pasteProcess, pasteGroup;
    NSUInteger inputRevision, pasteRevision;
    BOOL copyCheck;
    NSString *paneID;
    NSTimeInterval stagedAt;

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

    // Split-pane focus springs & disclosure resize coordination
    BOOL gridResizeSuspended;
    BOOL focusSpringInitialized;
    LMSpring focusAlphaSpring;
    LMSpring focusSpanSpring;
    NSTimeInterval focusFrameRequested;
}
- (CGFloat)lumenZoomScale;
- (void)lumenSetZoom:(CGFloat)scale at:(NSPoint)point phase:(NSInteger)phase;

- (id)initWithFrame:(NSRect)frame;
+ (void)enablePersistentSessions;
- (void)startShell;
- (void)startSession:(NSString *)sid host:(NSString *)host directory:(NSString *)cwd;
// A shell in a Podman container of this account, in a session like any other local one.
- (void)startContainer:(NSString *)container name:(NSString *)name directory:(NSString *)cwd;
// The container it was started in, whatever runs now.
- (NSString *)startedContainer;
- (void)startCommand:(NSString *)program arguments:(NSArray *)args directory:(NSString *)cwd title:(NSString *)title hold:(BOOL)hold;
- (BOOL)shouldAutoCloseOnExit;
- (NSString *)sessionID;
- (LTTerminalColors)terminalColors;
- (NSString *)sessionHost;
- (NSString *)workingDirectory;
// The terminal the pane itself opened. A shell in a session runs in the session
// server's terminal instead, which LTSessionStore lists as "tty".
- (NSString *)terminalPath;
// The assistant bridge. The identifier is the session ID where there is one,
// and otherwise lasts as long as the pane.
- (NSString *)paneIdentifier;
- (NSDictionary *)paneState;
- (BOOL)isInputHidden;
- (BOOL)lumenHidesInput;
- (NSString *)recentTextWithLineLimit:(NSUInteger)limit;
// Types one validated line at an idle shell prompt and never presses Return.
- (BOOL)stageLine:(NSString *)line error:(NSString **)error;
- (BOOL)needsSessionInfo;
- (void)checkForegroundJob;
- (NSString *)foregroundCommandName;
- (BOOL)canCoast;
- (NSString *)accessibilitySelectedText;
- (void)updateSessionInfo:(NSDictionary *)info;
- (void)detachShell;
- (void)stopShell;
- (NSString *)terminalTitle;
- (BOOL)hasExited;
- (BOOL)isElevated;
// The container the foreground program is in, by its id, and as a person sees it. Nil outside of one.
- (NSString *)containerID;
- (NSString *)containerName;
// The SSH destination of a managed or foreground SSH session, and its display name (host or user@host).
- (NSString *)remoteHost;
- (NSString *)remoteName;
- (void)copy:(id)sender;
- (void)paste:(id)sender;
- (void)selectAll:(id)sender;
- (int)lumenTextInputPurpose;
- (BOOL)lumenTouchTextEnabled;
- (NSRange)lumenTouchTextRange;
- (NSRect)lumenTouchTextCaret:(NSUInteger)index;
- (NSUInteger)lumenTouchTextIndex:(NSPoint)local;
- (void)lumenTouchTextSelect:(NSRange)range;
- (void)lumenTouchTextTap:(NSPoint)local count:(NSInteger)count;
- (NSString *)lumenTouchTextSample:(NSUInteger)index caret:(NSUInteger *)offset;
- (void)lumenTouchTextScroll:(NSInteger)direction;
- (BOOL)hasPendingPaste;
- (void)clearScrollback:(id)sender;
- (void)setFontSize:(CGFloat)size;
- (NSRange)findPosition;
- (void)findText:(NSString *)text backwards:(BOOL)backwards;
- (NSUInteger)scrollbackOffset;
- (void)setScrollbackOffset:(NSUInteger)offset;
- (void)setGridResizeSuspended:(BOOL)suspended;
- (double)activePaneFocusAlpha;
- (double)activePaneFocusSpan;
- (BOOL)isFocusTransitionAnimating;

@end
