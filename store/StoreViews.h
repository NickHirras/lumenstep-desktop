// SPDX-License-Identifier: GPL-2.0-or-later
#pragma once
#import "../kit/LumenKit.h"
#import <GNUstepGUI/GSTheme.h>
#import "StoreModels.h"
#import "StoreAPTBackend.h"

@class StoreAppController;

@interface StoreSurfaceView : NSView {
    StoreAppController *controller;
    BOOL dragHover;
    NSString *dragHint;
}
- (id)initWithFrame:(NSRect)frame controller:(StoreAppController *)ctrl;
- (void)setDragHover:(BOOL)hover hint:(NSString *)hint;
- (BOOL)ownsHeaderPoint:(NSPoint)point;
@end

@interface StoreStageView : NSView {
    StoreAppController *controller;
    NSArray *interactiveRects;
}
- (id)initWithFrame:(NSRect)frame controller:(StoreAppController *)ctrl;
- (void)rebuildContentForWidth:(CGFloat)width;
@end

@interface StoreAppController : NSObject <StoreAPTBackendDelegate> {
    NSWindow *window;
    StoreSurfaceView *surface;
    NSScrollView *stageScroll;
    StoreStageView *stageView;
    NSTextField *searchField;
    NSButton *backBtn;
    NSButton *openDebBtn;
    NSButton *addRepoBtn;
    NSButton *refreshBtn;
    NSProgressIndicator *spinner;
    GSTheme *lumenTheme;

    StoreAPTBackend *backend;
    NSArray *allPackages;
    NSDictionary *packagesByName;
    NSArray *featuredPackages;
    NSArray *repositories;
    NSUInteger installedCount;
    NSUInteger upgradableCount;
    BOOL catalogLoaded;
    BOOL busyTransaction;
    NSString *statusBannerText;
    BOOL statusBannerIsError;
    NSString *lastTransactionLog;

    StoreCategory activeCategory;
    NSInteger filterMode; // 0=All, 1=Installed, 2=Available
    NSUInteger visibleLimit;
    NSString *searchQuery;
    NSArray *filteredPackages;
    NSTimer *searchTimer;

    StorePackage *detailPackage;
    NSArray *detailScreenshots;
    NSString *screenshotStatus;
    BOOL loadingScreenshots;
    NSInteger screenshotGeneration;
    StoreCategory returnCategory;

    StorePackage *localDebPackage;
    StoreTransactionPreview *localDebPreview;
    NSString *localDebError;
    BOOL inspectingDeb;

    // Add-repository form controls (embedded in Repositories view)
    NSTextField *repoIdField;
    NSTextField *repoUriField;
    NSTextField *repoSuiteField;
    NSTextField *repoCompField;
    NSTextField *repoKeyField;
    NSString *repoFormError;

    // Modals
    NSWindow *confirmWindow;
    StoreTransactionPreview *pendingPreview;
    NSWindow *lightboxWindow;
    NSImageView *lightboxImageView;
    NSTextField *lightboxCaption;
    NSInteger lightboxIndex;

    // Startup flags
    NSString *startupLocalDeb;
    NSString *startupPackage;
    NSString *startupView;
}

- (void)startApplication;
- (BOOL)application:(NSApplication *)app openFile:(NSString *)filename;
- (void)selectCategory:(StoreCategory)cat;
- (void)recomputeFilteredPackages;
- (void)applySearchNow;
- (void)showConfirmationWindowForPreview:(StoreTransactionPreview *)preview;
- (void)openPackageDetail:(StorePackage *)pkg;
- (void)navigateBack:(id)sender;
- (void)openLocalDebPanel:(id)sender;
- (void)inspectLocalDebPath:(NSString *)path;
- (void)openRepositoriesView:(id)sender;
- (void)refreshCatalog:(id)sender;
- (void)clearSearch:(id)sender;
- (void)setFilterMode:(NSInteger)mode;
- (void)loadMorePackages:(id)sender;
- (void)requestAction:(NSString *)action forPackage:(StorePackage *)pkg;
- (void)requestInstallCurrentLocalDeb:(id)sender;
- (void)requestAddRepoFromForm:(id)sender;
- (void)browseKeyringFile:(id)sender;
- (void)requestRemoveRepo:(NSString *)repoId;
- (void)openScreenshotAtIndex:(NSInteger)index;
- (void)dismissStatusBanner:(id)sender;
- (void)showLastTransactionLog:(id)sender;

// Accessors for StoreSurfaceView / StoreStageView drawing
- (StoreCategory)activeCategory;
- (StorePackage *)detailPackage;
- (NSArray *)featuredPackages;
- (NSArray *)filteredPackages;
- (NSArray *)allPackages;
- (NSArray *)repositories;
- (NSUInteger)installedCount;
- (NSUInteger)upgradableCount;
- (BOOL)catalogLoaded;
- (BOOL)busyTransaction;
- (NSString *)statusBannerText;
- (BOOL)statusBannerIsError;
- (NSString *)searchQuery;
- (NSInteger)filterMode;
- (NSUInteger)visibleLimit;
- (NSArray *)detailScreenshots;
- (NSString *)screenshotStatus;
- (BOOL)loadingScreenshots;
- (StorePackage *)localDebPackage;
- (StoreTransactionPreview *)localDebPreview;
- (NSString *)localDebError;
- (BOOL)inspectingDeb;
- (NSString *)repoFormError;
- (NSTextField *)repoIdField;
- (NSTextField *)repoUriField;
- (NSTextField *)repoSuiteField;
- (NSTextField *)repoCompField;
- (NSTextField *)repoKeyField;
- (BOOL)allowFileRepos;
- (void)layoutMainWindow;
- (BOOL)handleSidebarClickAtPoint:(NSPoint)pt;
@end
