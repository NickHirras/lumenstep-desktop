// SPDX-License-Identifier: GPL-2.0-or-later
#pragma once
#import <AppKit/AppKit.h>
#import "../kit/LumenLayout.h"

static NSString *const LNWidths[] = {@"1.25",@"2.5",@"5",@"9"};
static NSString *const LNWidthNames[] = {@"Fine",@"Medium",@"Broad",@"Extra Broad"};
enum { LNWidthCount = sizeof(LNWidths)/sizeof(*LNWidths) };

static NSString *const stencilNames[] = {@"Phone",@"Browser",@"Button",@"Text Field",@"Card",@"Flowchart"};
static NSString *const stencilIDs[] = {@"phone",@"browser",@"button",@"field",@"card",@"flow"};
static NSString *const smoothingNames[] = {@"Raw",@"Balanced",@"Steady"};
static NSString *const optionNames[] = {@"Draw and Hold",@"Scratch to Erase",@"Circle to Select",@"Snap to Objects"};
static NSString *const optionIDs[] = {@"hold",@"scratch",@"circle",@"snap"};

@class LNRadialMenu;
@class LMPaneDivider, LNRows, LNNotice, LNInkChooser, LMBarButton, LMBarField, LMFloatingBar, LNCollections;

@interface LNWorkspace : NSView <NSTextFieldDelegate> {
    id delegate; // non-owning, receives workspaceAction:value:
    NSView *canvas;
    LNRows *folders, *list;
    NSTextField *libraryHeading, *listHeading;
    LMBarField *search, *titleField, *collection;
    LMBarButton *browse, *create, *back, *focus, *details, *paper, *share, *file, *add;
    LMBarButton *studio, *projectStatus, *connections, *returnLink, *searchOptions;
    LNCollections *library;
    BOOL canReturn;
    LMFloatingBar *palette;
    NSArray *tools;
    LMBarButton *more, *color, *undo, *redo, *selection, *inkInvoker;
    LNInkChooser *chooser;
    LNRadialMenu *penMenu;
    NSMutableArray *favorites;
    NSArray *favoriteButtons;
    BOOL leftHanded, foldedForReference;
    NSInteger penTip, smoothing;
    NSMutableSet *drawingOptions;
    LNNotice *review, *notice;

    NSArray *notes, *memberships;
    NSString *statusText, *layerName, *currentID, *filter, *tool, *ink, *query;
    NSMutableDictionary *positions;
    NSArray *navigationListVisit, *navigationDetailVisit;
    BOOL draftPreview, captured, shared, focused, selecting, detailsOpen, selectedObjects, resizing;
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
- (void)showPenMenuAt:(NSPoint)point; // canvas coordinates
- (void)toggleHandedness:(id)sender;
- (BOOL)isLeftHanded;
- (void)saveFavorite:(id)sender;
- (void)refreshInk;
- (void)setTool:(NSString *)name;
- (void)setInkWidth:(CGFloat)width;
- (void)setInkColor:(NSString *)hex;
- (void)setSmoothing:(NSInteger)level;
- (void)setOption:(NSString *)option enabled:(BOOL)enabled;
- (void)setCanUndo:(BOOL)canUndo redo:(BOOL)canRedo;
- (void)setHasSelection:(BOOL)selected;
- (void)showProposal:(NSString *)message draftTitle:(NSString *)title;
- (void)showMessage:(NSString *)message;
- (void)setProjectStatus:(NSString *)status;
- (void)focusSearch;
- (BOOL)canSaveSearch;
- (void)saveSearch;
- (void)setReturnTitle:(NSString *)title;
- (void)showInbox;
- (void)toggleFocus;
- (void)toggleSidebar;
- (void)setReadingBeside:(BOOL)reading;
- (void)resetSidebar;
- (void)showDetail;
- (BOOL)goBack;
- (BOOL)showingNoteDetail;
- (BOOL)navigationOverlayOpen;
- (id)navigationIdentity;
- (NSString *)paneNavigationTitle:(NSInteger)direction;
- (void)navigatePane:(NSInteger)direction;
@end
