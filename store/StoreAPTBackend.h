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
- (void)backend:(StoreAPTBackend *)backend didUpdateTransaction:(StoreTransactionPreview *)preview
           info:(NSDictionary *)info;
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
    BOOL lastTxHelperStarted;
    BOOL lastTxCommitted;
    BOOL lastTxAuthCanceled;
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
