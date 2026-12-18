// SPDX-License-Identifier: GPL-2.0-or-later
#pragma once
#import <AppKit/AppKit.h>

typedef enum {
    StoreCategoryDiscover = 0,
    StoreCategoryCreate,
    StoreCategoryProductivity,
    StoreCategoryDeveloper,
    StoreCategoryInternet,
    StoreCategoryGames,
    StoreCategoryScience,
    StoreCategorySystem,
    StoreCategoryInstalled,
    StoreCategoryUpdates,
    StoreCategoryRepositories,
    StoreCategoryLocalDeb
} StoreCategory;

@interface StorePackage : NSObject {
    NSString *name;
    NSString *displayName;
    NSString *summary;
    NSString *fullDescription;
    NSString *version;
    NSString *installedVersion;
    NSString *section;
    NSString *architecture;
    NSString *maintainer;
    NSString *homepage;
    NSString *depends;
    NSString *localDebPath;
    NSString *debContents;
    long long installedSizeKB;
    long long downloadSizeBytes;
    BOOL installed;
    BOOL upgradable;
    BOOL featured;
    BOOL detailsLoaded;
    StoreCategory category;
}
- (NSString *)name;
- (void)setName:(NSString *)v;
- (NSString *)displayName;
- (void)setDisplayName:(NSString *)v;
- (NSString *)summary;
- (void)setSummary:(NSString *)v;
- (NSString *)fullDescription;
- (void)setFullDescription:(NSString *)v;
- (NSString *)version;
- (void)setVersion:(NSString *)v;
- (NSString *)installedVersion;
- (void)setInstalledVersion:(NSString *)v;
- (NSString *)section;
- (void)setSection:(NSString *)v;
- (NSString *)architecture;
- (void)setArchitecture:(NSString *)v;
- (NSString *)maintainer;
- (void)setMaintainer:(NSString *)v;
- (NSString *)homepage;
- (void)setHomepage:(NSString *)v;
- (NSString *)depends;
- (void)setDepends:(NSString *)v;
- (NSString *)localDebPath;
- (void)setLocalDebPath:(NSString *)v;
- (NSString *)debContents;
- (void)setDebContents:(NSString *)v;
- (long long)installedSizeKB;
- (void)setInstalledSizeKB:(long long)v;
- (long long)downloadSizeBytes;
- (void)setDownloadSizeBytes:(long long)v;
- (BOOL)isInstalled;
- (void)setInstalled:(BOOL)v;
- (BOOL)isUpgradable;
- (void)setUpgradable:(BOOL)v;
- (BOOL)isFeatured;
- (void)setFeatured:(BOOL)v;
- (BOOL)detailsLoaded;
- (void)setDetailsLoaded:(BOOL)v;
- (StoreCategory)category;
- (void)setCategory:(StoreCategory)v;
- (NSString *)formattedInstalledSize;
- (NSString *)categoryTitle;
- (NSString *)monogram;
@end

@interface StoreRepository : NSObject {
    NSString *repoId;
    NSString *filePath;
    NSString *format;
    NSString *uris;
    NSString *suites;
    NSString *components;
    NSString *signedBy;
    BOOL enabled;
    BOOL managedByStore;
}
- (NSString *)repoId;
- (void)setRepoId:(NSString *)v;
- (NSString *)filePath;
- (void)setFilePath:(NSString *)v;
- (NSString *)format;
- (void)setFormat:(NSString *)v;
- (NSString *)uris;
- (void)setUris:(NSString *)v;
- (NSString *)suites;
- (void)setSuites:(NSString *)v;
- (NSString *)components;
- (void)setComponents:(NSString *)v;
- (NSString *)signedBy;
- (void)setSignedBy:(NSString *)v;
- (BOOL)isEnabled;
- (void)setEnabled:(BOOL)v;
- (BOOL)isManagedByStore;
- (void)setManagedByStore:(BOOL)v;
@end

@interface StoreScreenshot : NSObject {
    NSString *version;
    NSString *smallURL;
    NSString *fullURL;
    NSImage *smallImage;
    NSImage *fullImage;
}
- (NSString *)version;
- (void)setVersion:(NSString *)v;
- (NSString *)smallURL;
- (void)setSmallURL:(NSString *)v;
- (NSString *)fullURL;
- (void)setFullURL:(NSString *)v;
- (NSImage *)smallImage;
- (void)setSmallImage:(NSImage *)v;
- (NSImage *)fullImage;
- (void)setFullImage:(NSImage *)v;
@end

@interface StoreTransactionPreview : NSObject {
    NSString *plan, *digest;
    NSString *action;
    NSString *title;
    NSString *targetName;
    NSString *targetPath;
    NSArray *toInstall;
    NSArray *toUpgrade;
    NSArray *toRemove;
    NSString *downloadSummary;
    NSString *diskSummary;
    NSString *rawOutput;
    NSString *repoId;
    NSString *repoURI;
    NSString *repoSuite;
    NSString *repoComponents;
    NSString *repoKeyringPath;
    NSString *keySummary;
    BOOL ok;
    NSString *errorMessage;
}
@property(copy) NSString *plan, *digest;
- (NSString *)action;
- (void)setAction:(NSString *)v;
- (NSString *)title;
- (void)setTitle:(NSString *)v;
- (NSString *)targetName;
- (void)setTargetName:(NSString *)v;
- (NSString *)targetPath;
- (void)setTargetPath:(NSString *)v;
- (NSArray *)toInstall;
- (void)setToInstall:(NSArray *)v;
- (NSArray *)toUpgrade;
- (void)setToUpgrade:(NSArray *)v;
- (NSArray *)toRemove;
- (void)setToRemove:(NSArray *)v;
- (NSString *)downloadSummary;
- (void)setDownloadSummary:(NSString *)v;
- (NSString *)diskSummary;
- (void)setDiskSummary:(NSString *)v;
- (NSString *)rawOutput;
- (void)setRawOutput:(NSString *)v;
- (NSString *)repoId;
- (void)setRepoId:(NSString *)v;
- (NSString *)repoURI;
- (void)setRepoURI:(NSString *)v;
- (NSString *)repoSuite;
- (void)setRepoSuite:(NSString *)v;
- (NSString *)repoComponents;
- (void)setRepoComponents:(NSString *)v;
- (NSString *)repoKeyringPath;
- (void)setRepoKeyringPath:(NSString *)v;
- (NSString *)keySummary;
- (void)setKeySummary:(NSString *)v;
- (BOOL)isOk;
- (void)setOk:(BOOL)v;
- (NSString *)errorMessage;
- (void)setErrorMessage:(NSString *)v;
@end

@interface StoreValidators : NSObject
+ (BOOL)isValidPackageName:(NSString *)name;
+ (BOOL)isValidRepoId:(NSString *)repoId;
+ (BOOL)isValidRepoURI:(NSString *)uri allowFile:(BOOL)allowFile;
+ (BOOL)isValidSuite:(NSString *)suite;
+ (BOOL)isValidComponents:(NSString *)components normalizedCSV:(NSString **)outCSV;
+ (BOOL)isValidScreenshotURL:(NSString *)urlString;
+ (StoreCategory)categoryForSection:(NSString *)section packageName:(NSString *)name;
+ (NSString *)titleForCategory:(StoreCategory)cat;
+ (NSString *)humanDisplayNameForPackage:(NSString *)name;
+ (NSArray *)featuredPackageNames;
@end
