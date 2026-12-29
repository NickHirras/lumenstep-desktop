// SPDX-License-Identifier: LGPL-2.1-or-later
#pragma once
#import "LumenBar.h"
#import "LumenTransition.h"
#import "LumenLayout.h"
#import "LumenRowStatus.h"

typedef NS_ENUM(NSInteger, LMTabActivity) { LMTabIdle, LMTabWorking, LMTabNeedsAttention };
@class LMTabSidebar, LMPaneDivider;
@protocol LMTabSidebarDelegate <NSObject>
- (void)newTab:(id)sender;
- (void)selectTabID:(NSInteger)key;
- (void)closeTabID:(NSInteger)key;
- (void)tabSidebarLayoutChanged:(LMTabSidebar *)sidebar;
@optional
// The owner stores only deliberate, completed changes to the dock.
- (void)tabSidebarPreferencesChanged:(LMTabSidebar *)sidebar;
// Opt in to reversible close. Archived tabs follow open tabs in setIDs:.
// Choosing one restores it through selectTabID:. Search includes both groups.
- (BOOL)canArchiveTabID:(NSInteger)key;
- (BOOL)isArchivedTabID:(NSInteger)key;
// Return a shared stable ID for adjacent grouped tabs, or nil for a solo tab.
- (NSString *)tabGroupIDForID:(NSInteger)key;
- (NSString *)tabGroupTitleForID:(NSInteger)key;
- (NSString *)tabSearchTextForID:(NSInteger)key;
// Opt in to a folder overview with direct access to tabs waiting for input.
- (LMTabActivity)tabActivityForID:(NSInteger)key;
// Return a fresh command bound to the target identity, or nil for a read-only item.
- (NSMenuItem *)tabRenameItemForID:(NSInteger)key;
- (NSMenuItem *)tabRenameItemForGroup:(NSString *)group;
// Clients can look up additional local matches without sending whole archives to the view.
- (void)tabSidebar:(LMTabSidebar *)sidebar searchChanged:(NSString *)query;
// A drag onto any member (or its group heading) joins the source to that group.
- (void)tabSidebar:(LMTabSidebar *)sidebar moveID:(NSInteger)source ontoID:(NSInteger)target;
- (void)tabSidebar:(LMTabSidebar *)sidebar ungroupID:(NSInteger)source;
// Implement for icon-based collapsed tabs. A nil result shows the document symbol.
- (NSImage *)tabIconForID:(NSInteger)key;
// Additional searchable context, such as a URL or file path.
- (NSString *)tabDetailForID:(NSInteger)key;
// Opt in to rows that report on work: a second line with the state and a time, a mark for
// the row and its folder, and large text. Nil leaves a row as it is, and archived rows are
// never asked. Keep it consistent with tabActivityForID:.
- (LMRowStatus *)tabStatusForID:(NSInteger)key;
@end

// The owner supplies unique integer occurrence IDs, independent of URLs or titles.
@interface LMTabSidebar : NSView <LMTransitionLayout, NSTextFieldDelegate> {
    id<LMTabSidebarDelegate> owner;
    LMBarButton *pin, *create, *find, *archiveHeading;
    NSUInteger openCount;
    BOOL showingArchive;
    LMBarField *query;
    NSTextField *summary;
    NSArray *matches;
    NSNumber *candidate;
    NSPoint savedScroll;
    BOOL searching;
    LMBarMark *mark;
    NSScrollView *pane;
    NSView *list;
    NSArray *keys, *titles;
    NSMutableDictionary *buttons, *closers;
    NSMutableDictionary *groupHeadings, *collapsedGroups;
    NSString *openGroup, *forwardGroup;
    NSPoint overviewScroll;
    LMBarButton *back, *folderTitle;
    NSTextField *collectionTitle, *needsTitle, *groupsTitle, *othersTitle;
    NSMutableDictionary *shortcuts;
    NSArray *folderNavigation;
    NSNumber *hoverKey;
    NSNumber *dropTarget;
    NSInteger selected;
    LMTransition *motion;
    NSRect area;
    BOOL pinned, expanded, inside, focused, rtl;
    LMPaneDivider *divider;
    LMPanePreferences dragStart;
    CGFloat preferredWidth, pageMinimum, startWidth, overlayWidth;
    BOOL compact, overlayOpen, resizing, interrupted, wasExpanded;
    NSTrackingRectTag tracking;
    NSInteger lmTabLastKey;
    CGFloat lmTabLastY;
    BOOL lmTabLastSearch, lmTabInTransition;
    // The one wake a minute for times, and the rows that show one.
    NSTimeInterval agesDue, agesAt;
    NSMutableArray *timedRows;
}
- (id)initWithOwner:(id<LMTabSidebarDelegate>)delegate;
- (void)setIDs:(NSArray *)ids titles:(NSArray *)names selected:(NSInteger)key;
- (NSRect)layoutIn:(NSRect)bounds minimumPage:(CGFloat)minimum;
- (void)restoreWidth:(CGFloat)width pinned:(BOOL)flag;
- (CGFloat)preferredWidth;
- (BOOL)isPinned;
- (BOOL)cancelResize;
- (BOOL)dismissOverlay;
- (BOOL)isExpanded;
- (void)togglePin:(id)sender;
// Forward mouse moves from the containing window, including over child controls.
- (void)trackPointer:(NSEvent *)event;
- (void)focusSelection;
- (void)searchTabs:(id)sender;
- (BOOL)isSearching;
- (NSString *)openGroup;
- (void)endSearch;
// Forward key downs before the window dispatches to the field editor.
- (BOOL)handleSearchKey:(NSEvent *)event;
- (void)dismiss;
@end
