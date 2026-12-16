// SPDX-License-Identifier: GPL-3.0-or-later
// Lumen Reader — Main Window Controller & Native LumenKit Views
#pragma once
#import <AppKit/AppKit.h>
#import "../kit/LumenKit.h"
#import "LRModels.h"
#import "LRFeedFetcher.h"

@class LRReaderController;

@interface LRSurfaceView : NSView {
    LRReaderController *controller;
}
- (id)initWithFrame:(NSRect)frame controller:(LRReaderController *)ctrl;
- (BOOL)ownsHeaderPoint:(NSPoint)point;
@end

@interface LRReaderController : NSObject <LRFeedFetcherDelegate> {
    LRStore *store;
    LRFeedFetcher *fetcher;

    NSWindow *window;
    LRSurfaceView *surface;

    // Header controls
    NSSearchField *searchField;
    NSView *refreshBtn;
    NSView *subscribeBtn;
    NSView *markReadBtn;
    NSView *focusBtn;
    NSProgressIndicator *spinner;

    // Banner state
    NSString *bannerText;
    BOOL bannerIsError;
    NSView *bannerDismissBtn;

    // Left sidebar
    NSScrollView *sidebarScroll;
    NSView *sidebarDocView;
    NSView *importOpmlBtn;
    NSView *exportOpmlBtn;

    // Middle article list
    NSScrollView *listScroll;
    NSView *listDocView;
    NSView *filterAllBtn;
    NSView *filterUnreadBtn;
    NSView *filterFavBtn;

    // Right article reader
    NSView *prevArtBtn;
    NSView *nextArtBtn;
    NSView *toggleReadBtn;
    NSView *toggleFavBtn;
    NSView *fontDownBtn;
    NSView *fontUpBtn;
    NSView *serifBtn;
    NSView *themeBtn;
    NSView *copyLinkBtn;
    NSView *openLinkBtn;

    NSView *articleHeaderView;
    NSScrollView *articleScroll;
    NSTextView *articleTextView;

    // Subscribe modal window
    NSPanel *subscribePanel;
    NSTextField *subURLField;
    NSTextField *subTitleField;
    NSTextField *subFolderField;
    NSTextField *subErrorLabel;

    // UI selection & typography state
    NSString *selectedFeedId; // nil = smart view
    LRArticleFilter activeFilter;
    NSString *searchQuery;
    NSArray *visibleArticles;
    NSString *selectedArticleId;

    BOOL readingMode;
    CGFloat readerFontSize;
    BOOL readerUseSerif;
    LRReaderTheme readerTheme;
    NSUInteger activeFetchCount;
}

- (void)startApplication;
- (NSWindow *)window;

// State queries for custom views
- (LRStore *)store;
- (NSString *)selectedFeedId;
- (LRArticleFilter)activeFilter;
- (NSString *)searchQuery;
- (NSArray *)visibleArticles;
- (LRArticle *)selectedArticle;
- (BOOL)isReadingMode;
- (CGFloat)readerFontSize;
- (BOOL)readerUseSerif;
- (LRReaderTheme)readerTheme;
- (NSString *)bannerText;
- (BOOL)bannerIsError;
- (BOOL)ownsHeaderPoint:(NSPoint)point;
- (BOOL)isOfflineMode;

// Selection & UI updates
- (void)selectSmartFilter:(LRArticleFilter)filter;
- (void)selectFeedWithId:(NSString *)feedId;
- (void)selectArticleAtIndex:(NSUInteger)index;
- (void)toggleFavoriteForArticle:(LRArticle *)article;
- (void)toggleReadForArticle:(LRArticle *)article;

// Actions (also wired to global DBusMenu)
- (void)refreshAllFeeds:(id)sender;
- (void)refreshSelectedFeed:(id)sender;
- (void)showSubscribePanel:(id)sender;
- (void)unsubscribeSelectedFeed:(id)sender;
- (void)importOPMLAction:(id)sender;
- (void)exportOPMLAction:(id)sender;
- (void)importLegacyGrrAction:(id)sender;
- (void)focusSearchField:(id)sender;
- (void)clearSearch:(id)sender;
- (void)selectNextArticle:(id)sender;
- (void)selectPreviousArticle:(id)sender;
- (void)toggleSelectedRead:(id)sender;
- (void)toggleSelectedFavorite:(id)sender;
- (void)markAllReadAction:(id)sender;
- (void)toggleReadingMode:(id)sender;
- (void)increaseFontSize:(id)sender;
- (void)decreaseFontSize:(id)sender;
- (void)resetFontSize:(id)sender;
- (void)toggleSerifFont:(id)sender;
- (void)cycleReaderTheme:(id)sender;
- (void)setThemeAuto:(id)sender;
- (void)setThemeLight:(id)sender;
- (void)setThemeSepia:(id)sender;
- (void)setThemeDark:(id)sender;
- (void)filterAllAction:(id)sender;
- (void)filterUnreadAction:(id)sender;
- (void)filterFavoritesAction:(id)sender;
- (void)copySelectedLink:(id)sender;
- (void)openSelectedLink:(id)sender;
- (void)showAboutPanel:(id)sender;
- (void)dismissBanner:(id)sender;

// Programmatic helpers (used by CLI flags & tests)
- (BOOL)importOPMLFromPath:(NSString *)path;
- (BOOL)exportOPMLToPath:(NSString *)path;
- (BOOL)subscribeToURL:(NSString *)url title:(NSString *)title folder:(NSString *)folder;

@end
