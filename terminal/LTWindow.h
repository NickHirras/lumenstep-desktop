// SPDX-License-Identifier: GPL-2.0-or-later
#pragma once
#import "../kit/LumenKit.h"
#import "LTTerminalView.h"
#import "../kit/LumenUtility.h"
#import "../kit/LumenTransition.h"

@class LTWindowController;
@class LTTabStripView;
@class LTFindBarView;
@class LTWindow;

@interface LTTerminalTab : NSObject {
    LTTerminalView *terminalView;
    NSString *title;
    BOOL exited;
    BOOL elevated;
    NSString *containerName;
    NSString *remoteName;
    NSUInteger tabNumber;
}
- (id)initWithView:(LTTerminalView *)view tabNumber:(NSUInteger)num;
- (LTTerminalView *)terminalView;
- (NSView *)rootView;
- (NSArray *)allTerminalViews;
- (void)setTerminalView:(LTTerminalView *)view;
- (NSString *)title;
- (NSString *)displayTitle;
- (NSString *)windowTitle;
- (void)setTitle:(NSString *)newTitle;
- (BOOL)hasExited;
- (void)setExited:(BOOL)flag;
- (BOOL)isElevated;
- (void)setElevated:(BOOL)flag;
// The container its focused pane is in, or nil.
- (NSString *)containerName;
- (void)setContainerName:(NSString *)name;
// The remote SSH host display name (host or user@host) of its focused pane, or nil.
- (NSString *)remoteName;
- (void)setRemoteName:(NSString *)name;
- (NSUInteger)tabNumber;
@end

@interface LTWindow : LMDocumentWindow {
    NSView *terminalScroll;
    NSPoint terminalPoint;
    LTWindowController *ltController;
    NSEvent *lastHandledKeyEvent;
}
- (void)setLTController:(LTWindowController *)controller;
@end

@interface LTWindowController : NSObject <LMTransitionLayout> {
    LTWindow *window;
    NSView *surface;
    LTTabStripView *tabStrip;
    LMDisclosure *tabRowDisclosure;
    LMRevealView *tabRowClip;
    CGFloat lastTargetTabRow;
    BOOL tabRowAnimating;
    BOOL stripSeparate;
    LMDisclosure *findDisclosure;
    LMRevealView *findClip;
    LTFindBarView *findBar;
    CGFloat lastFindHeight;
    CGFloat lastTargetFind;
    CGFloat lastLayoutScale;
    BOOL findAnimating;
    NSButton *restart, *closeExited;
    NSView *terminalHost;

    NSMutableArray *tabs;
    NSInteger activeIndex;
    NSUInteger nextTabNumber;
    CGFloat fontSize;
    BOOL findVisible;
    BOOL closingConfirmed;
    BOOL windowClosing;

    LTTerminalTab *beforeTabSearch;
    NSInteger confirmKind; // 0 = none, 1 = close tab, 2 = close window, 3 = quit app, 4 = close pane
    NSInteger pendingCloseTabIndex;
    NSArray *pendingViews;

    id delegate;
}
- (id)initWithDelegate:(id)appDelegate;
- (id)delegate;
- (LTWindow *)window;
- (NSArray *)tabs;
- (NSInteger)activeIndex;
- (LTTerminalTab *)activeTab;
- (LTTerminalView *)activeTerminalView;
- (NSUInteger)runningSessionCount;
- (CGFloat)fontSize;
- (BOOL)isFindVisible;
- (CGFloat)disclosedFindHeight;
- (BOOL)isFindTransitionRunning;
- (CGFloat)disclosedTabRowHeight;
- (BOOL)isTabStripSeparate;

- (void)showWindow;
- (void)layoutViews;

- (void)searchTabs:(id)sender;
- (void)acceptTabResult;
- (void)moveTab:(LTTerminalTab *)item toIndex:(NSInteger)index;
- (void)moveLeft:(id)sender;
- (void)moveRight:(id)sender;
- (BOOL)transferTab:(LTTerminalTab *)item to:(LTWindowController *)other;
- (BOOL)transferActiveTabTo:(LTWindowController *)other;
- (BOOL)isReviewing;

// Tab management
- (void)newTab:(id)sender;
- (void)closeActiveTab:(id)sender;
- (void)requestCloseTabAtIndex:(NSInteger)index;
- (void)selectTabAtIndex:(NSInteger)index;
- (void)selectPreviousTab:(id)sender;
- (void)selectNextTab:(id)sender;
- (void)restartActiveTab:(id)sender;

// Panes and workspaces
- (void)openSession:(NSString *)sessionID host:(NSString *)host directory:(NSString *)cwd;
- (void)openContainer:(NSString *)container name:(NSString *)name directory:(NSString *)cwd;
- (void)openCommand:(NSString *)program arguments:(NSArray *)args directory:(NSString *)cwd title:(NSString *)title hold:(BOOL)hold;
- (void)splitRight:(id)sender;
- (void)splitBelow:(id)sender;
- (void)nextPane:(id)sender;
- (BOOL)focusPaneInDirection:(unichar)arrow;
- (void)closePane:(id)sender;
- (void)focusPane:(LTTerminalView *)view;
// Bring a pane's window, tab and split forward. NO while a review is open.
- (BOOL)revealPane:(LTTerminalView *)view;
- (NSArray *)allTerminalViews;
- (NSDictionary *)workspaceLayout;
- (void)restoreWorkspaceLayout:(NSDictionary *)layout reconnect:(BOOL)reconnect;

// Terminal actions
- (void)copyFromActiveTerminal:(id)sender;
- (void)pasteToActiveTerminal:(id)sender;
- (void)toggleConfirmMultilinePaste:(id)sender;
- (void)clearScrollback:(id)sender;

// Find
- (void)toggleFindBar:(id)sender;
- (void)showFindBar:(id)sender;
- (void)hideFindBar:(id)sender;
- (void)findNext:(id)sender;
- (void)findPrevious:(id)sender;
- (void)performFindWithText:(NSString *)text backwards:(BOOL)backwards;

// Zoom
- (void)zoomIn:(id)sender;
- (void)zoomOut:(id)sender;
- (void)zoomReset:(id)sender;

// Lifecycle & shortcuts
- (void)stopAllSessions;
- (void)presentQuitConfirmationWithRunningCount:(NSUInteger)count;
- (BOOL)handleKeyEquivalentEvent:(NSEvent *)event;
@end

@interface NSObject (LTWindowControllerDelegate)
- (void)addContainersToMenu:(NSMenu *)menu;
- (void)terminalWindowDidChangeTabs:(LTWindowController *)controller;
- (void)terminalWindowWillPark:(LTWindowController *)controller;
- (void)terminalWindowWillClose:(LTWindowController *)controller;
- (void)parkAllWindows;
- (NSArray *)allTerminalViews;
- (void)detachAllSessions;
- (void)terminalWindowDidConfirmQuit:(BOOL)shouldQuit;
- (void)newWindow:(id)sender;
- (void)askAssistant:(id)sender;
- (void)resumeLastSession:(id)sender;
- (void)showSessions:(id)sender;
- (void)saveWorkspace:(id)sender;
- (void)openWorkspace:(id)sender;
- (void)detachTerminalTab:(LTTerminalTab *)item fromController:(LTWindowController *)controller;
@end
