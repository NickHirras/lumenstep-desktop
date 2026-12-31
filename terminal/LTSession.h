// SPDX-License-Identifier: LGPL-2.1-or-later
// LTSession: PTY process lifecycle, libvterm terminal emulation, scrollback
// ring buffer, color palette, and buffer search for LumenStep Terminal.
#pragma once

#import <Foundation/Foundation.h>
#include <sys/types.h>
#include <vterm.h>

@class LTSession;

// What the foreground program expects from the keyboard. Anything that cannot
// be established counts as hidden, so callers fail closed.
typedef enum {
    LTInputHidden = 0, // echo is off, or the terminal's state is unknown
    LTInputBusy,       // echo is on, but another program is in the foreground
    LTInputPrompt      // an interactive shell is reading a command line
} LTInputState;

@protocol LTSessionDelegate <NSObject>
@optional
- (void)terminalSessionDidUpdate:(LTSession *)session;
- (void)terminalSession:(LTSession *)session didScrollbackPushLines:(NSUInteger)count;
- (void)terminalSessionDidClearScrollback:(LTSession *)session;
- (void)terminalSession:(LTSession *)session didChangeTitle:(NSString *)title;
- (void)terminalSessionDidBell:(LTSession *)session;
- (void)terminalSessionDidExit:(LTSession *)session status:(int)status;
- (void)terminalSession:(LTSession *)session didChangeAltScreen:(BOOL)altScreen;
- (void)terminalSession:(LTSession *)session didChangeElevated:(BOOL)elevated;
- (void)terminalSessionDidChangeContainer:(LTSession *)session;
- (void)terminalSessionDidChangeRemote:(LTSession *)session;
@end

typedef struct {
    int cols;
    int kept; // cells held. The rest of the line is blank.
    BOOL continuesToNext;
    VTermScreenCell *cells;
} LTScrollbackLine;

@interface LTSession : NSObject <RunLoopEvents> {
    id<LTSessionDelegate> delegate; // weak

    VTerm *vt;
    VTermState *vstate;
    VTermScreen *vscreen;

    int rows;
    int cols;
    int masterFd;
    int statusReadFd;
    pid_t childPid;
    pid_t paneShellPid;
    BOOL started;
    BOOL running;
    BOOL exited;
    BOOL elevated;
    // The container that the foreground program is joined to, and what is known of the last look for one.
    NSString *containerID, *containerName;
    pid_t containerClient, containerClientGroup, containerGroup;
    NSTimeInterval containerLookedAt;
    BOOL containerExpected;
    // The SSH destination of the foreground program, and what is known of the last look for one.
    NSString *remoteHost;
    pid_t remoteClient, remoteClientGroup, remoteGroup;
    NSTimeInterval remoteLookedAt;
    // Direct OSC 7 tracking for non-tmux sessions.
    NSString *osc7Host, *osc7Directory;
    NSMutableData *pendingOscBytes;
    BOOL pendingOscOverflow;
    int exitStatus;
    BOOL exitStatusKnown;

    BOOL watchingRead;
    BOOL watchingWrite;
    NSRunLoop *watchedRunLoop;
    NSMutableData *pendingWriteData;
    NSTimer *reapTimer;
    NSTimeInterval lastActivity;
    id reapTimerTarget;

    // Terminal state properties tracked from libvterm callbacks
    NSString *terminalTitle;
    NSMutableData *pendingTitleBytes;
    BOOL altScreen;
    BOOL cursorVisible;
    BOOL cursorBlink;
    int cursorShape;
    VTermPos cursorPos;
    int mouseMode;
    BOOL screenReversed;
    BOOL focusReporting;

    // Modern dark theme default colors & 16-color ANSI palette
    VTermColor defaultFg;
    VTermColor defaultBg;

    // Scrollback circular ring buffer
    LTScrollbackLine *sbLines;
    NSUInteger sbCapacity;
    NSUInteger sbHead;
    NSUInteger sbCount;

    // Batching flag while draining PTY output
    BOOL dirtyPending;
    NSUInteger pushedLinesBatch;
    NSUInteger evictedLines;

    // While the screen is resized
    BOOL resizing;
    BOOL keepsScrollback;
    int rowsMoved; // to or from the scrollback
}

- (id)initWithRows:(int)initialRows cols:(int)initialCols maxScrollback:(NSUInteger)maxLines;
- (void)setDelegate:(id<LTSessionDelegate>)aDelegate;
- (id<LTSessionDelegate>)delegate;

// Process lifecycle
+ (NSString *)resolveExecutablePath:(NSString *)program;
- (BOOL)startDefaultShell;
- (BOOL)startWithShell:(NSString *)shellPath
             arguments:(NSArray *)args
      workingDirectory:(NSString *)cwd;
- (BOOL)startCommand:(NSString *)program
           arguments:(NSArray *)args
    workingDirectory:(NSString *)cwd;
- (void)stop;
- (void)stopAndNotify:(BOOL)notify;
- (BOOL)isRunning;
- (BOOL)hasExited;
- (BOOL)isElevated;
+ (BOOL)isProcStatusElevated:(NSString *)statusText exePath:(NSString *)exePath;
// The Podman container whose program the person sees and types into: 64 hexadecimal digits, or nil. The name
// is Podman's own, or nil when it is not known.
- (NSString *)containerID;
- (NSString *)containerName;
// The SSH destination (host or user@host) of the foreground program, or nil.
- (NSString *)remoteHost;
- (NSString *)osc7Host;
- (NSString *)osc7Directory;
+ (NSString *)sshDestinationForArguments:(NSArray *)args;
+ (NSString *)remoteDisplayNameForTarget:(NSString *)target localUser:(NSString *)localUser;
+ (NSString *)remoteHostOnlyForTarget:(NSString *)target;
+ (BOOL)parseOsc7URL:(NSString *)url outHost:(NSString **)outHost outDirectory:(NSString **)outDirectory;
- (int)exitStatus;
// NO when another part of the process reaped the child first.
- (BOOL)isExitStatusKnown;
- (pid_t)childPid;
- (void)setPaneShellPid:(pid_t)pid;
+ (pid_t)foregroundGroupForShell:(pid_t)pid;
- (int)masterFd;
// Where the child's side of the terminal is, such as /dev/pts/4. Nil when nothing runs.
- (NSString *)terminalPath;
- (LTInputState)inputState;
// Unlike LTInputHidden, NO for a program that draws the text itself, such as an
// editor, and for what cannot be established.
- (BOOL)isReadingPassword;
- (pid_t)foregroundGroup;
+ (NSString *)directoryOfProcess:(pid_t)pid;
+ (NSString *)commandNameForProcess:(pid_t)pid;

// Geometry & I/O
- (int)rows;
- (int)cols;
- (void)resizeToRows:(int)newRows
                cols:(int)newCols
          pixelWidth:(int)pxWidth
         pixelHeight:(int)pxHeight;
- (void)writeBytes:(const char *)bytes length:(size_t)length;
- (void)writeString:(NSString *)text;
// Types `line` only if its first character shows up at the cursor, and otherwise
// erases that character. Readline turns echo off for itself, so the terminal's
// state cannot tell a normal prompt from one after `stty -echo` or in vi command
// mode. There, the rest of the line would go unseen or act as commands.
- (BOOL)typeVisibly:(NSString *)line;
- (void)sendKey:(VTermKey)key modifiers:(VTermModifier)mod;
- (void)sendUnichar:(uint32_t)codepoint modifiers:(VTermModifier)mod;
- (void)pasteText:(NSString *)text;
- (void)sendMouseMoveRow:(int)row col:(int)col modifiers:(VTermModifier)mod;
- (void)sendMouseButton:(int)button pressed:(BOOL)pressed modifiers:(VTermModifier)mod;
- (void)setFocus:(BOOL)focused;
- (void)feedOutputBytes:(const char *)bytes length:(size_t)length;
- (void)pollIO;

// Terminal state accessors
- (NSString *)terminalTitle;
- (BOOL)isAltScreen;
- (BOOL)isCursorVisible;
- (BOOL)isCursorBlink;
- (int)cursorShape;
- (VTermPos)cursorPos;
- (int)mouseMode;
- (BOOL)isScreenReversed;
- (BOOL)isFocusReporting;

// Screen & scrollback inspection (virtual row 0 = oldest scrollback line)
- (NSUInteger)scrollbackCount;
- (NSUInteger)scrollbackCellCount; // held in memory, for tests
// Running total of lines dropped from the top of a full scrollback.
- (NSUInteger)evictedLines;
- (NSUInteger)totalVirtualRows;
- (void)clearScrollback;
- (void)getCellAtVirtualRow:(NSUInteger)vrow col:(int)col outCell:(VTermScreenCell *)cell;
- (BOOL)isVirtualRowContinuation:(NSUInteger)vrow;
- (void)resolveColor:(VTermColor)col
        isForeground:(BOOL)isFg
              outRed:(uint8_t *)r
               green:(uint8_t *)g
                blue:(uint8_t *)b;
- (void)defaultForegroundRed:(uint8_t *)r green:(uint8_t *)g blue:(uint8_t *)b;
- (void)defaultBackgroundRed:(uint8_t *)r green:(uint8_t *)g blue:(uint8_t *)b;

// Text extraction & search
- (NSString *)webURLAtVirtualRow:(NSUInteger)row col:(int)col;
- (NSString *)textInVirtualRow:(NSUInteger)vrow
                      startCol:(int)startCol
                        endCol:(int)endCol
                  trimTrailing:(BOOL)trim;
- (NSString *)textFromVirtualRow:(NSUInteger)startRow
                             col:(int)startCol
                    toVirtualRow:(NSUInteger)endRow
                             col:(int)endCol;
// The newest `limit` lines without trailing blank rows. Soft-wrapped rows are
// joined, so a long word is never split across lines.
- (NSString *)recentTextWithLineLimit:(NSUInteger)limit;
- (BOOL)findText:(NSString *)needle
       backwards:(BOOL)backwards
  fromVirtualRow:(NSUInteger)startRow
             col:(int)startCol
        matchRow:(NSUInteger *)outRow
        startCol:(int *)outStartCol
          endCol:(int *)outEndCol;

- (BOOL)findText:(NSString *)needle
       backwards:(BOOL)backwards
  fromVirtualRow:(NSUInteger)startRow
             col:(int)startCol
        matchRow:(NSUInteger *)outRow
        startCol:(int *)outStartCol
          endCol:(int *)outEndCol
        position:(NSRange *)position; // one-based index and total


@end
