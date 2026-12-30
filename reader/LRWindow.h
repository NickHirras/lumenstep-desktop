// SPDX-License-Identifier: GPL-3.0-or-later
// Lumen Reader — Main Window Controller & Native LumenKit Views
#pragma once
#import <AppKit/AppKit.h>
#import "../kit/LumenKit.h"
#import "LRModels.h"
#import "LRFeedFetcher.h"
#import "LRDiscovery.h"

#import "../kit/LumenBar.h"
#import "../kit/LumenForm.h"
#import "../kit/LumenUtility.h"
#import "../kit/LumenLifetime.h"
#import "../kit/LumenProgress.h"
#import "../kit/LumenRowList.h"
#import "../kit/LumenPrint.h"
#import "../mail/LMSummary.h"

typedef enum {
    LRGlyphNone = 0,
    LRGlyphPrev,
    LRGlyphNext,
    LRGlyphStar,
    LRGlyphText
} LRButtonGlyph;

@interface LRBarButton : LMBarButton {
    LRButtonGlyph glyph;
    LMSpring starPop;
    NSTimeInterval popRequested;
}
- (void)setGlyph:(LRButtonGlyph)g;
- (void)pulseStar;
@end

@class LRRows, LRTypePopover, LMRevealView, LMTransition, LREmptyOnboardingView, LRAddFeedsView;
@interface LRReaderController : NSObject <LRFeedFetcherDelegate, LRDiscoveryServiceDelegate, LMFormDelegate, LMSummaryCardDelegate> {
    LRStore *store;
    LRFeedFetcher *fetcher;
    LRDiscoveryService *discoveryService;
    LMUtilityWindow *window;
    NSView *surface;
    LMRevealView *navPane, *listPane, *formHost;
    LMScrollView *sidebarScroll, *listScroll, *articleScroll;
    LRRows *sidebar, *list;
    NSTextView *articleTextView;
    LMBarField *searchField;
    LRBarButton *subscribe, *refresh, *mark, *focus, *more, *folders, *back, *toggleSidebar;
    LRBarButton *filters[3], *prev, *next, *read, *favorite, *type, *open, *summarize, *copyLink;
    LRBarButton *importButton, *exportButton, *statusAction;
    LMBarMark *filterMark;
    NSTextField *status;
    LMForm *form;
    LRAddFeedsView *addFeedsView;
    LREmptyOnboardingView *emptyOnboardingView;
    NSView *departingOverlay;
    LRTypePopover *typePopover;
    LMSummaryCard *summaryCard;
    NSArray *summaryKey;  // The article and scope the card belongs to.
    LMTransition *readingTransition, *formTransition;
    LMProgress *progress;
    LMLoadingIndicator *feedLoader;
    LMActivity *activity;
    LMLayout layout;
    NSArray *navigationListVisit, *navigationDetailVisit;
    BOOL navigationReadingMode;
    LMTextAnchor navigationArticleAnchor;
    LMPane page;
    LMTextAnchor anchor;
    NSMutableDictionary *positions, *visits;
    NSUndoManager *history;
    NSString *selectedFeedId, *folder, *selectedArticleId, *searchQuery, *editingFeedId;
    NSArray *renderedSource;
    NSString *renderedKey, *bannerText, *pendingLink;
    NSArray *visibleArticles;
    NSMutableArray *waitingLists; // chosen before the library was read
    LRArticleFilter activeFilter;
    LRReaderTheme readerTheme;
    CGFloat readerFontSize, scale, barHeight, target, lastFilterStripWidth;
    double readingProgress, formProgress;
    NSLock *saveLock;
    NSUInteger saveCount; // under saveLock
    BOOL opening; // a large library is being read on another thread
    BOOL saveSoon, saveRunning, reloadDue, searchDue;
    BOOL readingMode, readerUseSerif, rtl, touch, bannerIsError, saveFailed;
    BOOL canceling, quitting, layingOut, animatingFilter;
    NSUInteger started, completed;
}
- (void)startApplication;
- (NSWindow *)window;
- (LRStore *)store;
- (LRArticle *)selectedArticle;
- (NSString *)lumenNavigationTitle:(NSInteger)direction at:(NSPoint)point;
- (void)lumenNavigate:(NSInteger)direction at:(NSPoint)point;
- (NSArray *)visibleArticles;
- (NSString *)searchQuery;
- (void)selectArticleAtIndex:(NSUInteger)index;
- (void)toggleFavoriteForArticle:(LRArticle *)article;
- (void)cancelRefresh:(id)sender;
- (void)retry:(id)sender;
- (void)restoreSubscription:(id)sender;
- (void)undo:(id)sender;
- (void)redo:(id)sender;
- (void)showFolders:(id)sender;
- (void)showList:(id)sender;
- (void)showDetail:(id)sender;
- (NSApplicationTerminateReply)prepareToQuit;
- (void)reopen:(id)sender;
// Actions (also wired to global DBusMenu)
- (void)refreshAllFeeds:(id)sender;
- (void)refreshSelectedFeed:(id)sender;
- (void)showDiscoverPanel:(id)sender;
- (void)showSubscribePanel:(id)sender;
- (void)showFeedSettingsPanel:(id)sender;
- (void)unsubscribeSelectedFeed:(id)sender;
- (void)keepOnDesktop:(id)sender;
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
- (void)printSelectedArticle:(id)sender;
- (void)summarizeArticle:(id)sender;
- (void)endSummary;
- (NSArray *)articleKey;
- (LMPalette)summaryPalette;
- (void)showAboutPanel:(id)sender;
- (void)dismissBanner:(id)sender;
- (void)showType:(id)sender;
- (void)dismissTypePopover:(BOOL)animated;
- (BOOL)isTypePopoverOpen;
- (BOOL)isTypeThemeMarkAnimating;
- (BOOL)isScopeFetching;
- (BOOL)isAnimatingLayout;
- (BOOL)isOverlayOpen;
- (BOOL)isAddFeedsOpen;
- (NSInteger)addFeedsSegment;
- (BOOL)shouldShowEmptyOnboarding;
- (BOOL)isShowingEmptyOnboarding;
- (double)readingTransitionProgress;
- (double)formTransitionProgress;
- (LRReaderTheme)readerTheme;
- (CGFloat)readerFontSize;
- (BOOL)readerUseSerif;

// Discovery callbacks (used by LREmptyOnboardingView & LRAddFeedsView)
- (BOOL)addDiscoveredFeed:(LRDiscoveredFeed *)feed;
- (NSUInteger)subscribeToFeeds:(NSArray *)discoveredFeeds;
- (void)runOnlineDiscoveryForQuery:(NSString *)query;
- (void)cancelDiscoverySearch;

// Programmatic helpers (used by CLI flags, Desktop MCP & tests)
- (id)initWithHeadlessStore:(LRStore *)customStore;
- (void)openOPMLFile:(NSString *)path;
- (BOOL)importOPMLFromPath:(NSString *)path;
- (BOOL)importOPMLData:(NSData *)data named:(NSString *)name;
- (BOOL)exportOPMLToPath:(NSString *)path;
- (BOOL)subscribeToURL:(NSString *)url title:(NSString *)title folder:(NSString *)folder;
- (BOOL)selectArticleMatching:(NSString *)idOrQuery;
- (NSDictionary *)lumenMCPContext;
- (NSDictionary *)lumenMCPPerform:(NSString *)op arguments:(NSDictionary *)args;

@end
