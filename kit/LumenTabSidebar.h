// SPDX-License-Identifier: LGPL-2.1-or-later
#pragma once
#import "LumenBar.h"
#import "LumenTransition.h"

@class LMTabSidebar;
@protocol LMTabSidebarDelegate
- (void)newTab:(id)sender;
- (void)selectTabID:(NSInteger)key;
- (void)closeTabID:(NSInteger)key;
- (void)tabSidebarLayoutChanged:(LMTabSidebar *)sidebar;
@end

// The owner supplies unique integer occurrence IDs, independent of URLs or titles.
@interface LMTabSidebar : NSView <LMTransitionLayout> {
    id<LMTabSidebarDelegate> owner;
    LMBarButton *pin, *create;
    LMBarMark *mark;
    NSScrollView *pane;
    NSView *list;
    NSArray *keys, *titles;
    NSMutableDictionary *buttons, *closers;
    NSInteger selected;
    LMTransition *motion;
    NSRect area;
    BOOL pinned, expanded, inside, focused, rtl;
    NSTrackingRectTag tracking;
}
- (id)initWithOwner:(id<LMTabSidebarDelegate>)delegate;
- (void)setIDs:(NSArray *)ids titles:(NSArray *)names selected:(NSInteger)key;
- (NSRect)layoutIn:(NSRect)bounds minimumPage:(CGFloat)minimum;
- (BOOL)isPinned;
- (BOOL)isExpanded;
- (void)togglePin:(id)sender;
// Forward mouse moves from the containing window, including over child controls.
- (void)trackPointer:(NSEvent *)event;
- (void)focusSelection;
- (void)dismiss;
@end
