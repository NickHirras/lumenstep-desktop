// SPDX-License-Identifier: GPL-2.0-or-later
#pragma once
#import "StoreAPTBackend.h"
#import "StoreKinds.h"
#import "../kit/LumenBar.h"
#import "../kit/LumenSegments.h"
#import "../kit/LumenTransition.h"
#import "../kit/LumenForm.h"
#import "../kit/LumenLifetime.h"
#import "../kit/LumenProgress.h"
#import "../kit/LumenCheckpoint.h"

@class StoreSurfaceView, StoreList, StorePage, StoreSegments, StoreLightboxView, GSTheme;

@interface StoreAppController : NSObject <StoreAPTBackendDelegate, LMFormDelegate, NSTextFieldDelegate, LMTransitionLayout, StoreKindsDelegate> {
    NSWindow *window, *activityWindow, *lightboxWindow;
    StoreSurfaceView *surface;
    GSTheme *lumenTheme;
    StoreAPTBackend *backend;
    StoreList *navigation, *results;
    LMScrollView *sidebar, *listScroll, *pageScroll, *activityScroll;
    StorePage *page, *activityPage;
    LMForm *form;
    LMBarField *searchField;
    NSTextField *heading, *subtitle, *status;
    LMBarButton *back, *clear, *reload, *activityButton, *cancel;
    StoreSegments *filter;
    LMProgress *progress, *activityProgress;
    LMLoadingIndicator *lightboxLoader;
    LMTransition *pageTransition;
    CGFloat scale, pageProgress;
    BOOL touch, rtl, integratedHeader;
    BOOL arranging, showNavigation, editingRepo, loading, catalogLoaded;
    BOOL catalogProgressVisible, screenshotsFetching, screenshotProgressVisible, lightboxLoadingFull;
    StoreCategory activeCategory;
    NSArray *allPackages, *featuredPackages, *repositories;
    NSDictionary *packagesByName;
    NSUInteger installedCount, upgradableCount, appInstalledCount, shownComponents;
    NSArray *firmwareDevices;
    NSUInteger firmwareUpdateCount;
    NSString *firmwareStatus, *firmwareError;
    BOOL firmwareInstalled, firmwareLoaded, firmwareLoading, firmwareProgressVisible, firmwareRebootPending;
    NSString *searchQuery, *savedSelection, *catalogError;
    NSPoint savedPosition;
    NSInteger savedFilter;
    NSTimer *searchTimer;
    NSMutableArray *navigationBack, *navigationForward;
    NSDictionary *navigationPending;
    BOOL restoringNavigation;

    NSOperationQueue *workers;
    NSMutableDictionary *requests, *inventory, *sourceErrors, *sourceResults;
    NSDictionary *appIDs, *appNames, *sourceReview, *iconPaths, *iconBatch;
    NSArray *remotes, *editions, *matches;
    NSString *preferredSource, *selectedChannel, *sourceProgress, *issueEdition;
    BOOL submitAfterSearch, sourceApplying, showTechnical, showLog, appsKnown, showChannels, localReload, reloadEdition;
    StorePackage *detailPackage;
    NSArray *detailScreenshots;
    NSString *screenshotStatus;
    NSInteger screenshotGeneration, lightboxIndex;
    StoreLightboxView *lightboxSurface;
    NSImageView *lightboxImageView;
    NSTextField *lightboxCaption, *lightboxMeta;
    LMBarButton *lightboxPrevButton, *lightboxNextButton, *lightboxCloseButton;
    NSString *startupLocalDeb, *startupPackage, *startupView;
    StoreKinds *kinds;
    StoreTransactionPreview *localPreview, *pending;

    // The foreground review and the submitted transaction have independent owners.
    StorePackage *planningPackage;
    StoreTransactionPreview *reviewPreview;
    NSMutableArray *waitingChanges, *changeResults;
    NSArray *runningChanges;
    NSUInteger nextChangeID, queueCompleted, queueFailed, queueCanceled;
    BOOL combiningChanges, queueRefresh, backgroundReload, cancelPlanning;
    LMActivity *job;
    BOOL canceling, cancelingAuth, applying, showProgress, inspecting, needsReload, recovering, quitPending;
    // The helper was asked to stop while it waited for another package manager.
    // It answers by leaving with nothing changed, or by having begun already.
    BOOL cancelingWait, cancelTooLate, txCommitted;
    StoreTxPhase txPhase;
    StoreAuthRoute txRoute;
    NSInteger txCompleted, txTotal;
    NSString *txStep, *txLockHolder, *txLiveOutput;
    NSTimeInterval txStartedAt, txLastUpdateAt;
    NSTimer *txPulseTimer;
    NSDictionary *recoveryRecord;
    NSArray *launchCommand;
    NSString *outcome, *diagnostic;
    LMCheckpoint *checkpoint;
    BOOL failed;

    // StoreCatalogRefresh.inc: the package lists and their download.
    LMBarButton *checkButton;
    BOOL refreshing, refreshConsidered, refreshProgressVisible;
    BOOL webSilent;                // No web source answered the last time. Kept while Store tries again.
    NSInteger refreshPercent;
    NSUInteger listCount;
    NSDate *listsRefreshed;
    NSString *meantQuery;          // The word that was looked for in place of a mistyped one.
    NSString *refreshOutcome;
    NSArray *sourceProblems;        // +[StoreValidators sourceProblems:] of the last time the sources were read.

    // StoreUpdateAll.inc: every update under one review.
    LMBarButton *updateAllButton;
    NSUInteger batchCount;          // updates Update All would install
    BOOL batchExpanded;             // the review lists every package
    BOOL batchSettling;             // a run ended and the catalog is being read again
    int batchStatus;
    BOOL batchUnfinished;           // the result on show is of an Update All that did not install everything
    NSInteger txUnitsDone;
    NSString *txUnit;

    // StoreUnfinished.inc: an installation that was cut off.
    LMBarButton *finishButton;
    NSDictionary *unfinished;       // what dpkg's records say is left, with the catalog, or nil
    BOOL unfinishedLooked;          // a catalog has been read since launch
    BOOL finishSettling;            // a run ended and the catalog is being read again
    BOOL finishWasRepair;
    int finishStatus;
    BOOL finishLeft;                // the result on show says what could not be finished
    BOOL stopAsked;                 // the setup step that is running was asked to stop
}
- (StoreAPTBackend *)newBackend;
- (BOOL)saveIssue:(NSString *)issue;
- (void)beginJob:(NSString *)label canStop:(BOOL)safe;
- (void)finishJob;
- (void)recordFailure:(NSString *)message details:(NSString *)details;
- (void)startApplication;
- (void)buildKindsPage;
- (void)openFileInInstalledKindApp;
- (void)reopen:(id)sender;
- (void)appearanceChanged:(NSNotification *)note;
- (void)clearSearch:(id)sender;
- (BOOL)application:(NSApplication *)app openFile:(NSString *)filename;
- (BOOL)openURLs:(NSArray *)urls;
- (void)layoutMainWindow;
- (void)layoutLightbox;
- (void)triggerPageSettle;
- (void)inspectLocalDebPath:(NSString *)path;
- (void)selectCategory:(StoreCategory)cat;
- (void)openPackageDetail:(StorePackage *)pkg;
- (void)openScreenshotAtIndex:(NSInteger)index;
- (void)navigateBack:(id)sender;
- (void)navigateForward:(id)sender;
- (BOOL)navigationAvailable:(NSInteger)direction;
- (StorePackage *)navigationPackage:(NSDictionary *)place;
- (NSString *)lumenNavigationTitle:(NSInteger)direction at:(NSPoint)point;
- (void)lumenNavigate:(NSInteger)direction at:(NSPoint)point;
- (void)refreshCatalog:(id)sender;
- (void)refreshFirmware:(id)sender;
- (void)installFwupd:(id)sender;
- (void)checkFirmwareUpdates:(id)sender;
- (void)updateFirmwareDevice:(id)sender;
- (void)updateAllFirmware:(id)sender;
- (void)layoutActivity;
- (void)showActivity:(id)sender;
- (void)updateStatus;
- (void)offerLog;
- (NSString *)countHint;
- (void)updatePage;
- (void)renderLiveTransactionOnPage;
- (void)reconcileRecoveryWithCatalog;
- (void)applySearchNow;
- (void)showReview:(StoreTransactionPreview *)preview;
- (BOOL)canNavigate;
- (BOOL)canPlan;
- (BOOL)canPlanFirmware;
- (BOOL)isCatalogOrSearchBusy;
- (NSString *)emptyCatalogHeading;
- (NSString *)emptyCatalogDetail;
- (NSApplicationTerminateReply)requestQuit;
// Assistant bridge. It navigates and searches. Every package change stays behind a click in this window.
- (NSDictionary *)bridgeContext;
- (NSDictionary *)bridgePerform:(NSString *)op arguments:(NSDictionary *)args;
@end

// StoreCatalogRefresh.inc: the package lists, their download, and what a review says will be asked.
@interface StoreAppController (CatalogRefresh)
- (void)checkForUpdates:(id)sender;
- (BOOL)canCheckForUpdates;
- (void)considerListRefresh;
- (BOOL)catalogMissing;
- (BOOL)showsCheckButton;
- (NSString *)missingCatalogHeading;
- (NSString *)missingCatalogDetail;
- (NSString *)listsHint;
- (NSString *)authorizationScopeFor:(NSString *)action;
- (NSString *)idleStatus;
- (NSString *)authorizationRouteName;
@end

// StoreUpdateAll.inc: Update All, its review, its progress and its result.
@interface StoreAppController (UpdateAll)
- (void)updateAll:(id)sender;
- (BOOL)canUpdateAll;
- (BOOL)showsUpdateAllButton;
- (BOOL)isUpdateAll:(StoreTransactionPreview *)preview;
- (NSString *)updateAllExplanation:(StoreTransactionPreview *)preview;
- (NSString *)updateAllDocument:(StoreTransactionPreview *)preview;
- (BOOL)explainUpdateAllStop:(StoreTransactionPreview *)preview;
- (NSString *)updateAllTargets:(StoreTransactionPreview *)preview;
- (NSString *)updateAllHeading;
- (NSString *)updateAllSummary;
- (NSString *)updateAllGuidance;
- (void)finishUpdateAll:(StoreTransactionPreview *)preview status:(int)code output:(NSString *)output;
- (BOOL)settleUpdateAll;
@end

// StoreUnfinished.inc: an installation that was cut off, and Finish Installing.
@interface StoreAppController (Unfinished)
- (void)finishInstalling:(id)sender;
- (BOOL)canFinishInstalling;
- (BOOL)showsFinishOffer;
- (BOOL)isFinishing:(StoreTransactionPreview *)preview;
- (BOOL)blockedByUnfinished:(BOOL)localFile;
- (void)renderFinishOffer:(BOOL)blocked;
- (NSString *)repairExplanation:(StoreTransactionPreview *)preview;
- (BOOL)explainRepairStop:(StoreTransactionPreview *)preview;
- (BOOL)offerRepairInstead:(StoreTransactionPreview *)preview;
- (BOOL)canStopSetupStep;
- (void)stopSetupStep:(id)sender;
- (NSString *)finishHeading;
- (NSString *)finishSummary;
- (NSString *)finishGuidance;
- (NSString *)finishStages;
- (void)finishedFinishing:(StoreTransactionPreview *)preview status:(int)code output:(NSString *)output;
- (BOOL)settleFinishing;
- (void)noteUnfinished;
@end

@interface StoreAppController (Queue)
- (BOOL)hasPackageWork;
- (BOOL)canQueuePackage:(StorePackage *)pkg;
- (NSString *)queuedLabelFor:(StorePackage *)pkg;
- (void)beginPackageReview:(StorePackage *)pkg;
- (void)endPackageReview;
- (void)enqueueSourceChange:(NSDictionary *)apply package:(StorePackage *)pkg;
- (void)queueChangeFinished:(BOOL)success;
- (void)cancelQueuedChange:(id)sender;
@end
