// SPDX-License-Identifier: GPL-2.0-or-later
#pragma once
#import "StoreModels.h"

@class StoreAPTBackend;

typedef enum {
    StoreTxPhaseNone = 0,
    StoreTxPhaseAuthorizing,
    StoreTxPhaseVerifying,
    StoreTxPhaseWaitingLock,
    StoreTxPhaseDownloading,
    StoreTxPhaseApplying
} StoreTxPhase;

// How a reviewed change reaches the root helper. See store/README.md.
typedef enum {
    StoreAuthRouteUnknown = 0,
    StoreAuthRoutePreview,  // sample data: nothing is ever dispatched
    StoreAuthRouteRoot,     // Store is root already, in a disposable container
    StoreAuthRouteSudo,     // sudo's own rules let this account be root unasked
    StoreAuthRoutePolkit    // pkexec: polkit decides, and asks when it must
} StoreAuthRoute;

@protocol StoreAPTBackendDelegate <NSObject>
- (void)backend:(StoreAPTBackend *)backend didLoadCatalog:(NSDictionary *)catalog;
- (void)backend:(StoreAPTBackend *)backend didFailCatalog:(NSString *)error;
- (void)backend:(StoreAPTBackend *)backend didLoadFirmware:(NSDictionary *)firmware;
- (void)backend:(StoreAPTBackend *)backend didLoadDetails:(NSDictionary *)details forPackage:(NSString *)pkgName generation:(NSInteger)gen;
- (void)backend:(StoreAPTBackend *)backend didLoadScreenshots:(NSArray *)screenshots
     forPackage:(NSString *)pkgName generation:(NSInteger)gen status:(NSString *)status;
- (void)backend:(StoreAPTBackend *)backend didLoadFullImage:(NSImage *)image
    forScreenshot:(StoreScreenshot *)shot;
- (void)backend:(StoreAPTBackend *)backend didInspectLocalDeb:(StorePackage *)pkg
        preview:(StoreTransactionPreview *)preview error:(NSString *)error;
- (void)backend:(StoreAPTBackend *)backend checked:(StoreTransactionPreview *)preview current:(BOOL)current;
- (void)backend:(StoreAPTBackend *)backend didPreparePreview:(StoreTransactionPreview *)preview;
- (void)backend:(StoreAPTBackend *)backend didFinishTransaction:(StoreTransactionPreview *)preview
         status:(int)exitCode output:(NSString *)output;
@optional
- (void)backend:(StoreAPTBackend *)backend combinedPackagePreview:(StoreTransactionPreview *)preview;
- (void)backend:(StoreAPTBackend *)backend didUpdateTransaction:(StoreTransactionPreview *)preview
           info:(NSDictionary *)info;
// A download of the package lists. Nothing is installed by it.
- (void)backend:(StoreAPTBackend *)backend didUpdateListRefresh:(NSDictionary *)info;
- (void)backend:(StoreAPTBackend *)backend didFinishListRefresh:(NSDictionary *)result;
@end

@interface StoreAPTBackend : NSObject {
    id <StoreAPTBackendDelegate> delegate;
    NSString *helperPath;
    NSString *cacheDir;
    BOOL allowFileRepos;
    NSLock *txLock;
    NSTask *activeTxTask;
    BOOL activeTxHelperStarted;
    BOOL activeTxCommitted;
    BOOL activeTxAuthCanceled;
    // The helper's cancel line: the writing end of the pipe it has as standard
    // input. Closing it asks the helper to stop while it has changed nothing.
    int activeTxCancelLine;
    BOOL activeTxListening;
    BOOL lastTxHelperStarted;
    BOOL lastTxCommitted;
    BOOL lastTxAuthCanceled;
    StoreAuthRoute authRoute;
    BOOL refreshingLists;
}
+ (BOOL)parseTelemetryLine:(NSString *)rawLine intoState:(NSMutableDictionary *)state;
- (id)initWithDelegate:(id <StoreAPTBackendDelegate>)del;
- (BOOL)allowFileRepos;
- (NSString *)helperPath;
- (NSString *)fwupdmgrPath;
- (BOOL)isFwupdInstalled;
- (BOOL)requiresPolkitAuthorization;
- (BOOL)canCancelPendingAuthorization;
- (BOOL)cancelPendingAuthorization;
// Asks a helper that is waiting for another package manager to stop. The
// helper decides: it leaves with STORE_CANCELLED having changed nothing, or
// it had already begun and the run goes on whole. NO if no helper is listening.
- (BOOL)cancelWaitingHelper;
- (BOOL)didLastTransactionStartHelper;
- (BOOL)didLastTransactionStartCommit;
- (BOOL)wasLastTransactionCanceledBeforeAuth;
- (void)loadCatalogAsync;
- (void)loadFirmwareAsync;
- (void)loadDetailsForPackageAsync:(NSString *)pkgName generation:(NSInteger)gen;
- (void)fetchScreenshotsForPackageAsync:(NSString *)pkgName generation:(NSInteger)gen;
- (void)fetchFullScreenshotAsync:(StoreScreenshot *)shot packageName:(NSString *)pkgName;
- (void)inspectLocalDebAsync:(NSString *)path;
- (void)previewPackageActionAsync:(NSString *)action packageName:(NSString *)pkgName;
// Returns nil through the delegate when the reviewed plans cannot be run as one.
- (void)combinePackagePreviewsAsync:(NSArray *)previews;
// Update All: one plan for every update that removes nothing.
- (void)previewUpdateAllAsync;
// An installation that was cut off (StoreUnfinished.inc). What dpkg's records
// say is left, or nil; it also comes with every catalog. The plan for what
// setting up cannot finish. And a request to end the setup step that is
// running, which the helper takes only once it has begun.
- (NSDictionary *)unfinishedInstallation;
- (void)previewRepairAsync;
- (BOOL)stopSetupStep;
// The launcher a person knows an installed package by: a visible desktop
// entry it ships, and the name that entry shows. Nil when it has none.
+ (NSString *)desktopEntryForPackage:(NSString *)name architecture:(NSString *)architecture;
+ (NSString *)nameInDesktopEntry:(NSString *)path;
+ (NSString *)appNameForPackage:(NSString *)name architecture:(NSString *)architecture;
- (void)previewAddRepoAsync:(NSString *)repoId
                        uri:(NSString *)uri
                      suite:(NSString *)suite
                 components:(NSString *)components
                keyringPath:(NSString *)keyringPath;
- (void)previewRemoveRepoAsync:(NSString *)repoId;
- (void)previewFirmwareRefreshAsync;
- (void)previewFirmwareUpdateAsync:(StoreFirmwareDevice *)device;
- (void)previewFirmwareUpdateAllAsync:(NSArray *)devices;
- (void)checkTransactionAsync:(StoreTransactionPreview *)preview;
- (void)executeTransactionAsync:(StoreTransactionPreview *)preview;
@end

// StoreAuthorization.m
extern NSString *const StoreRefreshOK, *const StoreRefreshOffline, *const StoreRefreshPartial,
    *const StoreRefreshFailed, *const StoreRefreshBusy, *const StoreRefreshDenied, *const StoreRefreshSkipped;

// A PNG or JPEG of a reasonable size, or nil. Pictures from outside go through this.
NSImage *StoreBoundedImage(NSData *data);

@interface StoreAPTBackend (Authorization)
// The helper's first argument: it selects the polkit action, so it decides
// how often a password is asked. Nil for an action the helper does not have.
+ (NSString *)helperClassForAction:(NSString *)action;
+ (NSString *)refreshOutcomeForStatus:(int)status helperStarted:(BOOL)started output:(NSString *)output;
// Ask sudo without prompting at review time. Reconsider a previous refusal.
- (StoreAuthRoute)reviewAuthorizationRoute;
// Use the route chosen for this review, asking only if still unknown.
- (StoreAuthRoute)authorizationRoute;
// The same without asking anything: unknown until a change has been reviewed.
- (StoreAuthRoute)authorizationRouteIfKnown;
- (void)forgetAuthorizationRoute;
// The program and arguments that run the helper on a route, or nil.
- (NSArray *)helperCommand:(NSArray *)helperArgs route:(StoreAuthRoute)route;
// Package lists on this computer: "count" of lists and "refreshed", an NSDate or absent.
- (NSDictionary *)listState;
// An automatic refresh never raises a prompt and never asks sudo. It is
// skipped unless polkit already allows it for this session.
- (void)refreshListsAsync:(BOOL)automatic;
@end
