// SPDX-License-Identifier: GPL-2.0-or-later
#pragma once
#import "StoreModels.h"

@class StoreAPTBackend;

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
@end

@interface StoreAPTBackend : NSObject {
    id <StoreAPTBackendDelegate> delegate;
    NSString *helperPath;
    NSString *cacheDir;
    BOOL allowFileRepos;
}
- (id)initWithDelegate:(id <StoreAPTBackendDelegate>)del;
- (BOOL)allowFileRepos;
- (NSString *)helperPath;
- (NSString *)fwupdmgrPath;
- (BOOL)isFwupdInstalled;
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
