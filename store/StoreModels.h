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
    StoreCategoryLocalDeb,
    StoreCategoryFirmware,
    StoreCategoryAPT, StoreCategorySnap, StoreCategoryFlatpak,
    StoreCategoryOpens      // apps that open one kind of file; reached from a file, not the sidebar
} StoreCategory;

@interface StorePackage : NSObject {
    NSDictionary *edition;
    NSImage *artwork;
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
    BOOL requiresSnapd;
    BOOL installed;
    BOOL upgradable;
    BOOL heldBack;
    BOOL featured;
    BOOL detailsLoaded;
    BOOL component;
    NSString *appName;
    StoreCategory category;
}
+ (StorePackage *)edition:(NSDictionary *)data provider:(NSString *)provider;
- (NSDictionary *)edition;
- (NSString *)provider;
- (NSString *)sourceTitle;
- (BOOL)requiresSnapd;
- (void)setRequiresSnapd:(BOOL)value;
- (BOOL)installsSnap;
- (BOOL)isPackageGroup;
- (NSString *)cardSummary;
- (NSString *)cardState;
- (NSString *)packageID;
- (NSImage *)artwork;
- (void)setArtwork:(NSImage *)image;
- (NSString *)name;
- (void)setName:(NSString *)v;
- (NSString *)displayName;
- (void)setDisplayName:(NSString *)v;
// The name the app gives itself, from its catalog entry. Kept from the first
// time it is known, because a search reads names on another thread.
- (void)adoptAppName:(NSString *)v;
// Whether this is an app a person opens, or a part other software needs.
// Unknown until the app catalog has been read.
- (BOOL)isComponent;
- (void)setComponent:(BOOL)v;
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
// An update APT leaves out of an upgrade because it would remove something.
// It is reviewed by itself and is never part of Update All.
- (BOOL)isHeldBack;
- (void)setHeldBack:(BOOL)v;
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
    BOOL sourceCode;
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
- (BOOL)isSourceCode;
- (void)setSourceCode:(BOOL)v;
// The source and what it brings, for whoever uses this computer. APT's own
// words for it (address, suites, sections, file) belong behind Show Details.
// The second is nil when Store does not know.
- (NSString *)displayName;
- (NSString *)purpose;
// Whether a place named by +[StoreValidators sourceProblems:] is this source.
- (BOOL)isAtPlace:(NSString *)place;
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

@interface StoreFirmwareDevice : NSObject {
    NSString *deviceId;
    NSString *name;
    NSString *vendor;
    NSString *summary;
    NSString *plugin;
    NSString *protocol;
    NSString *currentVersion;
    NSString *updateVersion;
    NSString *updateSummary;
    NSString *updateUrgency;
    NSString *updateRemote;
    NSString *updateChecksum;
    NSArray *problems;
    long long updateSizeBytes;
    BOOL needsReboot;
    BOOL needsShutdown;
    BOOL requiresAC;
    BOOL acPowerMissing;
    BOOL updatable;
}
- (NSString *)deviceId;
- (void)setDeviceId:(NSString *)v;
- (NSString *)name;
- (void)setName:(NSString *)v;
- (NSString *)vendor;
- (void)setVendor:(NSString *)v;
- (NSString *)summary;
- (void)setSummary:(NSString *)v;
- (NSString *)plugin;
- (void)setPlugin:(NSString *)v;
- (NSString *)protocol;
- (void)setProtocol:(NSString *)v;
- (NSString *)currentVersion;
- (void)setCurrentVersion:(NSString *)v;
- (NSString *)updateVersion;
- (void)setUpdateVersion:(NSString *)v;
- (NSString *)updateSummary;
- (void)setUpdateSummary:(NSString *)v;
- (NSString *)updateUrgency;
- (void)setUpdateUrgency:(NSString *)v;
- (NSString *)updateRemote;
- (void)setUpdateRemote:(NSString *)v;
- (NSString *)updateChecksum;
- (void)setUpdateChecksum:(NSString *)v;
- (NSArray *)problems;
- (void)setProblems:(NSArray *)v;
- (long long)updateSizeBytes;
- (void)setUpdateSizeBytes:(long long)v;
- (BOOL)needsReboot;
- (void)setNeedsReboot:(BOOL)v;
- (BOOL)needsShutdown;
- (void)setNeedsShutdown:(BOOL)v;
- (BOOL)requiresAC;
- (void)setRequiresAC:(BOOL)v;
- (BOOL)isACPowerMissing;
- (void)setACPowerMissing:(BOOL)v;
- (BOOL)isUpdatable;
- (void)setUpdatable:(BOOL)v;
- (BOOL)hasUpdate;
- (NSString *)formattedUpdateSize;
@end

@interface StoreTransactionPreview : NSObject {
    NSString *plan, *digest, *planDigest;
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
    NSString *firmwareDeviceId;
    NSString *firmwareVendor;
    NSString *firmwareCurrentVersion;
    NSString *firmwareTargetVersion;
    NSString *firmwareUpdateSummary;
    NSString *firmwareRemote;
    NSArray *firmwarePlanItems;
    NSUInteger firmwareUpdateCount;
    BOOL firmwareNeedsReboot;
    BOOL firmwareNeedsShutdown;
    BOOL firmwareRequiresAC;
    BOOL firmwareACMissing;
    BOOL ok;
    NSString *errorMessage;
    NSDictionary *batch;
    NSArray *batchTargets;
}
// "plan" is the records of APT's simulation, shown and compared in Store.
// "planDigest" names them for the helper (StorePlan.h). "digest" is that of a
// reviewed file: a local package, a keyring or a source file.
@property(copy) NSString *plan, *digest, *planDigest;
// Update All: "apps" (names a person would know), "keptBack" (package names
// left for a review of their own) and "blocked" (set when nothing may be applied).
@property(retain) NSDictionary *batch;
// Independently reviewed package requests combined for one APT run.
@property(copy) NSArray *batchTargets;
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
- (NSString *)firmwareDeviceId;
- (void)setFirmwareDeviceId:(NSString *)v;
- (NSString *)firmwareVendor;
- (void)setFirmwareVendor:(NSString *)v;
- (NSString *)firmwareCurrentVersion;
- (void)setFirmwareCurrentVersion:(NSString *)v;
- (NSString *)firmwareTargetVersion;
- (void)setFirmwareTargetVersion:(NSString *)v;
- (NSString *)firmwareUpdateSummary;
- (void)setFirmwareUpdateSummary:(NSString *)v;
- (NSString *)firmwareRemote;
- (void)setFirmwareRemote:(NSString *)v;
- (NSArray *)firmwarePlanItems;
- (void)setFirmwarePlanItems:(NSArray *)v;
- (NSUInteger)firmwareUpdateCount;
- (void)setFirmwareUpdateCount:(NSUInteger)v;
- (BOOL)firmwareNeedsReboot;
- (void)setFirmwareNeedsReboot:(BOOL)v;
- (BOOL)firmwareNeedsShutdown;
- (void)setFirmwareNeedsShutdown:(BOOL)v;
- (BOOL)firmwareRequiresAC;
- (void)setFirmwareRequiresAC:(BOOL)v;
- (BOOL)firmwareACMissing;
- (void)setFirmwareACMissing:(BOOL)v;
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
+ (BOOL)isValidFirmwareDeviceId:(NSString *)deviceId;
+ (BOOL)isValidFirmwareVersion:(NSString *)version;
+ (StoreCategory)categoryForSection:(NSString *)section packageName:(NSString *)name;
// What the sidebar calls a page, and the name -View, the log and the
// assistant's bridge use for it. The second does not change with the wording.
+ (NSString *)titleForCategory:(StoreCategory)cat;
+ (NSString *)nameForCategory:(StoreCategory)cat;
// Why a package tool stopped, in words for whoever uses this computer. Nil
// when what it printed says nothing Store knows. The output itself belongs
// behind Show Details.
+ (NSString *)plainReason:(NSString *)output;
// The sources APT could not use, from what it printed, in its order: "place"
// is the address without its scheme, or the path of a file that makes no
// sense, "name" the part to show and "reason" one sentence.
+ (NSArray *)sourceProblems:(NSString *)output;
// The version its makers gave an app: 3.2.2 for 3.2.2-1ubuntu0.26.04.1.
+ (NSString *)plainVersion:(NSString *)version;
// What a typed search finds, best first. Words may stand in any order. When
// nothing has them, words nobody uses are read as the closest one that is used,
// and "meant" says what was looked for instead.
+ (NSArray *)packages:(NSArray *)packages matching:(NSString *)query meant:(NSString **)meant during:(NSOperation *)operation;
+ (NSString *)humanDisplayNameForPackage:(NSString *)name;
+ (NSArray *)featuredPackageNames;
@end
