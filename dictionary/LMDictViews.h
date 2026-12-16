// SPDX-License-Identifier: GPL-2.0-or-later
#pragma once
#import <AppKit/AppKit.h>
#import "../kit/LumenKit.h"
#import "LMDictStore.h"
#import "LMDictHistory.h"
#import "LMDictFormatter.h"

typedef enum {
    LMDictTabSearch    = 0,
    LMDictTabHistory   = 1,
    LMDictTabFavorites = 2
} LMDictSidebarTab;

@class LMDictController;

@interface LMDictSurfaceView : NSView {
    LMDictController *controller;
    NSInteger hoveredRow;
    NSInteger hoveredCtrl;
    CGFloat listScroll;
}
- (id)initWithFrame:(NSRect)frame controller:(LMDictController *)ctrl;
- (BOOL)ownsHeaderPoint:(NSPoint)point;
- (void)resetListScroll;
- (void)layoutChildViews;
@end

@interface LMDictController : NSObject {
    NSWindow *window;
    LMDictSurfaceView *surface;
    NSSearchField *searchField;
    NSTextView *fieldEditor;
    NSScrollView *scrollView;
    NSTextView *textView;

    LMDictStore *store;
    LMDictHistory *history;

    LMDictSidebarTab activeTab;
    NSString *filterDictId;      // @"all" or specific dictId
    NSString *currentWord;
    NSArray *currentDefinitions;
    NSArray *searchHits;
    NSInteger selectedRow;
    CGFloat readerFontSize;
    NSString *statusToast;
    NSTimer *toastTimer;
}

- (id)init;
- (void)showWindow;
- (NSWindow *)window;
- (LMDictStore *)store;
- (LMDictHistory *)history;

- (LMDictSidebarTab)activeTab;
- (void)setActiveTab:(LMDictSidebarTab)tab;
- (NSString *)filterDictId;
- (void)setFilterDictId:(NSString *)dictId;

- (NSString *)currentWord;
- (NSArray *)currentDefinitions;
- (NSArray *)visibleSidebarItems;
- (NSInteger)selectedRow;
- (NSString *)statusToast;
- (NSSearchField *)searchField;
- (NSScrollView *)scrollView;

// Lookup & navigation
- (void)lookupWord:(NSString *)word recordHistory:(BOOL)record;
- (void)selectSidebarRow:(NSInteger)row;
- (void)performSearchForQuery:(NSString *)query;

// Actions (also wired to Global Menu)
- (void)focusSearch:(id)sender;
- (void)openRandomWord:(id)sender;
- (void)goBack:(id)sender;
- (void)goForward:(id)sender;
- (void)toggleFavoriteCurrent:(id)sender;
- (void)toggleFavoriteWord:(NSString *)word;
- (void)clearHistory:(id)sender;
- (void)copyDefinition:(id)sender;
- (void)copyHeadword:(id)sender;
- (void)zoomIn:(id)sender;
- (void)zoomOut:(id)sender;
- (void)zoomReset:(id)sender;
- (void)selectSearchTab:(id)sender;
- (void)selectHistoryTab:(id)sender;
- (void)selectFavoritesTab:(id)sender;
- (void)selectFilterAll:(id)sender;
- (void)selectFilterMenuItem:(NSMenuItem *)sender;
- (void)showAbout:(id)sender;

@end
