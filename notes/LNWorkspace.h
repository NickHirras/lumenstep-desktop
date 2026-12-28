// SPDX-License-Identifier: GPL-2.0-or-later
#pragma once
#import <AppKit/AppKit.h>
#import "../kit/LumenLayout.h"

static NSString *const LNWidths[] = {@"1.25",@"2.5",@"5",@"9"};
static NSString *const LNWidthNames[] = {@"Fine",@"Medium",@"Broad",@"Extra Broad"};
enum { LNWidthCount = sizeof(LNWidths)/sizeof(*LNWidths) };

@class LMPaneDivider, LNRows, LNNotice, LMBarButton, LMBarField, LMFloatingBar;

@interface LNWorkspace : NSView <NSTextFieldDelegate> {
    id delegate; // non-owning, receives workspaceAction:value:
    NSView *canvas;
    LNRows *folders, *list;
    NSTextField *libraryHeading, *listHeading;
    LMBarField *search, *titleField, *collection;
    LMBarButton *browse, *create, *back, *focus, *details, *paper, *share, *file, *add;
    LMFloatingBar *palette;
    NSArray *tools;
    LMBarButton *more, *color, *undo, *redo, *keep, *ask;
    LNNotice *review, *notice;

    NSArray *notes, *memberships;
    NSString *currentID, *filter, *tool, *ink, *query;
    NSMutableDictionary *positions;
    BOOL shared, focused, selecting, detailsOpen, selectedObjects, resizing;
    LMPane resizingPane;
    LMPane page;
    LMLayout columns;
    LMPaneDivider *navDivider, *listDivider;
    LMPanePreferences panes, dragStart;
    CGFloat startWidth, maxWidth;
    CGFloat scale, strokeWidth;
}
- (id)initWithFrame:(NSRect)frame canvas:(NSView *)view delegate:(id)owner;
- (void)updateNotes:(NSArray *)values current:(NSString *)identifier;
- (void)setTool:(NSString *)name;
- (void)setInkWidth:(CGFloat)width;
- (void)setInkColor:(NSString *)hex;
- (void)setCanUndo:(BOOL)canUndo redo:(BOOL)canRedo;
- (void)setHasSelection:(BOOL)selected;
- (void)showProposal:(NSString *)message;
- (void)showMessage:(NSString *)message;
- (void)focusSearch;
- (void)toggleFocus;
- (void)toggleSidebar;
- (void)resetSidebar;
- (void)showDetail;
- (BOOL)goBack;
@end
