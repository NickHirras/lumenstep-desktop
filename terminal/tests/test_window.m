// SPDX-License-Identifier: GPL-2.0-or-later
// AppKit UI tests for LTWindowController tab & header status indicators
// (green active, red elevated, gray exited) under Xvfb.
#import <AppKit/AppKit.h>
#import "../LTWindow.h"
#import "../../kit/LumenForm.h"
#import "../../kit/LumenBar.h"

#include <math.h>
#include <stdio.h>
#include <stdlib.h>

static int gPassed = 0;
static int gFailed = 0;

#define LT_ASSERT(cond, msg, ...) do { \
    if (cond) { \
        gPassed++; \
    } else { \
        gFailed++; \
        fprintf(stderr, "FAIL [%s:%d]: " msg "\n", __FILE__, __LINE__, ##__VA_ARGS__); \
    } \
} while (0)

@interface NSButton (LTAccessible)
- (NSString *)accessibilityLabel;
- (BOOL)accessibilitySelected;
- (BOOL)accessibilityPerformPress;
@end

static LMBarButton *buttonForTab(NSView *strip, LTTerminalTab *item) {
    for (NSView *button in [strip subviews])
        if ([[button className] isEqual:@"LTTabButton"] && [button valueForKey:@"item"] == item)
            return (LMBarButton *)button;
    return nil;
}

int main(void) {
    NSAutoreleasePool *pool = [[NSAutoreleasePool alloc] init];
    [NSApplication sharedApplication];

    LTWindowController *ctrl = [[LTWindowController alloc] initWithDelegate:nil];
    LTWindow *win = [ctrl window];
    [ctrl showWindow];
    [ctrl layoutViews];

    NSView *surface = [win contentView];
    NSView *tabStrip = nil;
    for (NSView *sub in [surface subviews]) {
        if ([[sub className] isEqualToString:@"LTTabStripView"]) {
            tabStrip = sub;
            break;
        }
    }
    LT_ASSERT(tabStrip != nil, "Expected LTTabStripView subview in terminal window");
    if (!tabStrip) {
        [ctrl release];
        [pool release];
        return 1;
    }

    LTTerminalTab *tab0 = [ctrl activeTab];
    [tab0 setElevated:NO];
    [tab0 setExited:NO];
    [ctrl layoutViews];
    LMBarButton *button = buttonForTab(tabStrip,tab0);
    LT_ASSERT([button accessibilitySelected] && [[button accessibilityLabel] containsString:@"running"],
        "Initial tab announces running state and selection");
    [tab0 setElevated:YES];
    [ctrl layoutViews];
    LT_ASSERT([[button accessibilityLabel] containsString:@"Elevated"], "Elevated state is named");
    [tab0 setExited:YES];
    [ctrl layoutViews];
    LT_ASSERT([[button accessibilityLabel] containsString:@"Exited"], "Exit supersedes elevated state");
    [tab0 setExited:NO];
    [tab0 setElevated:NO];
    [ctrl newTab:nil];
    LTTerminalTab *tab1 = [ctrl activeTab];
    LT_ASSERT([[ctrl tabs] count] == 2 && ![button accessibilitySelected], "New tab selected");
    LT_ASSERT([button accessibilityPerformPress] && [ctrl activeTab] == tab0, "Accessible press selects original tab");
    [ctrl newTab:nil];
    LTTerminalTab *middle = [ctrl activeTab];
    LT_ASSERT([[ctrl tabs] objectAtIndex:1] == middle, "New tab follows active");
    [ctrl moveRight:nil];
    LT_ASSERT([ctrl activeIndex] == 2 && [ctrl activeTab] == middle, "Moving tab keeps identity");
    [ctrl closeActiveTab:nil];
    LT_ASSERT([ctrl isReviewing] && ![[ctrl activeTerminalView] readyForSessionExit],
        "Plain live PTY requires a decision");
    [[LMReview activeIn:win] cancel:nil];
    LT_ASSERT([ctrl activeTab] == middle && ![ctrl isReviewing], "Cancel preserves pane");
    LTWindowController *moved = [[LTWindowController alloc] initWithDelegate:nil];
    LTTerminalView *live = [ctrl activeTerminalView];
    [ctrl selectTabAtIndex:0];
    [ctrl searchTabs:nil];
    [ctrl performFindWithText:[middle displayTitle] backwards:NO];
    LT_ASSERT([ctrl activeTab] == middle && [ctrl isFindVisible], "Search previews the tab to move");
    LT_ASSERT([ctrl transferActiveTabTo:moved] && [moved activeTerminalView] == live &&
              [ctrl activeTab] == tab1 && [[ctrl tabs] count] == 2 && ![ctrl isFindVisible],
              "Detach moves the highlighted live view and selects its next sibling");
    [moved stopAllSessions];
    [moved release];
    [ctrl searchTabs:nil];
    [ctrl performFindWithText:@"1  " backwards:NO];
    LT_ASSERT([ctrl activeTab] == tab0, "Search by stable ordinal");
    [ctrl hideFindBar:nil];
    LT_ASSERT([ctrl activeTab] == tab1, "Cancel search restores original tab");
    [ctrl showFindBar:nil];
    [win setContentSize:NSMakeSize(LMLayoutCompactMin,440)];
    [[NSUserDefaults standardUserDefaults] setDouble:2 forKey:@"LumenTextScale"];
    [ctrl layoutViews];
    for (NSView *sub in [tabStrip subviews]) {
        if ([sub isHidden] || ![sub isKindOfClass:[LMBarButton class]]) continue;
        LT_ASSERT(NSContainsRect([tabStrip bounds],[sub frame]) && NSWidth([sub frame]) >= LMSizeTarget,
            "Compact target fits: %s", [NSStringFromRect([sub frame]) UTF8String]);
    }
    LT_ASSERT(![buttonForTab(tabStrip,tab1) isHidden], "Selected tab remains visible in overflow");
    [[NSUserDefaults standardUserDefaults] removeObjectForKey:@"LumenTextScale"];
    [win setContentSize:NSMakeSize(980,660)];
    [ctrl hideFindBar:nil];

    // Split just the active pane. Focus, keyboard cycling and the restored
    // split tree must agree on which shell receives input.
    [tab1 setExited:NO];
    LTTerminalView *first = [ctrl activeTerminalView];
    [ctrl splitRight:nil];
    LTTerminalView *right = [ctrl activeTerminalView];
    LT_ASSERT(first != right && [[tab1 allTerminalViews] count] == 2, "Split right focuses its new shell");
    LT_ASSERT(NSMinX([right frame]) > NSMaxX([first frame]), "Right pane starts after divider");
    [ctrl splitBelow:nil];
    LTTerminalView *below = [ctrl activeTerminalView];
    LT_ASSERT(NSMinY([below frame]) > NSMaxY([right frame]), "Lower pane begins below divider");
    LT_ASSERT([[ctrl allTerminalViews] count] == 4, "All views across two tabs");
    [ctrl nextPane:nil];
    LT_ASSERT([ctrl activeTerminalView] == first, "Cycle wraps around nested split");
    [win makeFirstResponder:right];
    LT_ASSERT([ctrl activeTerminalView] == right, "Mouse focus changes the active shell");
    [ctrl selectPreviousTab:nil];
    [ctrl selectNextTab:nil];
    LT_ASSERT([win firstResponder] == right, "Switching tabs preserves pane focus");
    [win setContentSize:NSMakeSize(LMLayoutCompactMin,440)];
    [ctrl layoutViews];
    LT_ASSERT([first isHidden] && ![right isHiddenOrHasHiddenAncestor], "Compact split presents focused branch");
    [ctrl nextPane:nil];
    [ctrl nextPane:nil];
    LT_ASSERT([ctrl activeTerminalView] == first && ![first isHiddenOrHasHiddenAncestor],
        "Keyboard reaches collapsed pane");
    [ctrl nextPane:nil];
    [win setContentSize:NSMakeSize(980,660)];
    [ctrl layoutViews];
    LT_ASSERT(![first isHidden] && ![right isHiddenOrHasHiddenAncestor], "Expansion restores both branches");
    NSDictionary *layout = [ctrl workspaceLayout];
    LTWindowController *restored = [[LTWindowController alloc] initWithDelegate:nil];
    [restored restoreWorkspaceLayout:layout reconnect:NO];
    [restored showWindow];
    NSArray *panes = [[restored activeTab] allTerminalViews];
    LT_ASSERT([restored activeIndex] == 1 && [panes count] == 3, "Restored both tabs and nested panes");
    if ([panes count] == 3) {
        LTTerminalView *focused = [restored activeTerminalView];
        LT_ASSERT(focused == [panes objectAtIndex:1], "Restored active pane");
        LT_ASSERT([(NSSplitView *)[[panes objectAtIndex:0] superview] isVertical] && ![(NSSplitView *)[focused superview] isVertical],
                  "Restored both split directions");
        [focused stopShell];
        [restored closePane:nil];
        LT_ASSERT([[[restored activeTab] allTerminalViews] count] == 2 &&
                  [restored activeTerminalView] == [panes objectAtIndex:2],
                  "Closing a pane expands and focuses its sibling");
    }
    [restored stopAllSessions];
    [restored release];
    [ctrl stopAllSessions];
    [ctrl release];

    printf("LTWindow indicator tests complete: %d passed, %d failed\n", gPassed, gFailed);
    [pool release];
    return (gFailed == 0) ? 0 : 1;
}
