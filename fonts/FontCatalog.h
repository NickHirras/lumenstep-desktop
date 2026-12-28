// SPDX-License-Identifier: GPL-2.0-or-later
#pragma once
#include <sys/stat.h>
#include <fontconfig/fontconfig.h>
#import <AppKit/AppKit.h>

typedef enum {
    LFCollectionAll = 0,
    LFCollectionFavorites,
    LFCollectionUser,
    LFCollectionSans,
    LFCollectionSerif,
    LFCollectionMonospace,
    LFCollectionDisplay
} LFCollection;

@interface LFTypefaceFace : NSObject {
    NSString *family;
    NSString *style;
    NSString *postscriptName;
    NSString *fullName;
    NSString *filePath;
    NSString *fontFormat;
    NSString *foundry;
    NSString *versionString;
    NSInteger weight;
    NSInteger slant;
    NSInteger spacing;
    NSInteger faceIndex;
    BOOL userInstalled;
    unsigned long long fileSizeBytes;

    struct stat identity;
    FcCharSet *coverage;
    // Lazily populated SFNT name records
    BOOL metadataLoaded;
    NSInteger glyphCount;
    NSArray *languages;
    NSString *copyrightNotice;
    NSString *licenseInfo;
    NSString *designer;
    NSString *manufacturer;
    NSString *sfntVersion;
}

- (NSString *)family;
- (NSString *)style;
- (NSString *)postscriptName;
- (NSString *)fullName;
- (NSString *)filePath;
- (NSString *)fontFormat;
- (NSString *)foundry;
- (NSString *)versionString;
- (NSInteger)weight;
- (NSInteger)slant;
- (NSInteger)spacing;
- (NSInteger)faceIndex;
- (BOOL)isUserInstalled;
- (unsigned long long)fileSizeBytes;

- (BOOL)matches:(NSString *)query;
- (BOOL)matchesFile;
- (BOOL)covers:(unichar)character;
- (BOOL)metadataLoaded;
- (NSInteger)glyphCount;
- (NSArray *)languages;
- (NSString *)copyrightNotice;
- (NSString *)licenseInfo;
- (NSString *)designer;
- (NSString *)manufacturer;
- (NSString *)sfntVersion;

- (NSString *)weightLabel;
- (NSString *)slantLabel;
- (NSString *)spacingLabel;
- (NSString *)formattedFileSize;
- (NSFont *)appKitFontOfSize:(CGFloat)size;
- (void)ensureMetadataLoaded;
@end

@interface LFTypefaceFamily : NSObject {
    NSString *name;
    NSMutableArray *faces;
    LFCollection classification;
    BOOL hasUserInstalledFace;
}

- (id)initWithName:(NSString *)familyName;
- (NSString *)name;
- (NSArray *)faces;
- (LFTypefaceFace *)defaultFace;
- (LFCollection)classification;
- (NSString *)classificationLabel;
- (BOOL)hasUserInstalledFace;
- (void)addFace:(LFTypefaceFace *)face;
- (void)finalizeSorting;
@end

@interface LFFontCatalog : NSObject {
    NSMutableArray *families;
    NSMutableSet *favorites;
    NSString *favoritesPath;
    NSString *userFontsDir;
    NSUInteger totalFaceCount;
    BOOL alreadyInstalled;
    struct _GCancellable *cancellation;
}

+ (NSString *)defaultUserFontsDirectory;
+ (NSString *)defaultFavoritesFilePath;

- (void)cancel;
- (BOOL)reloadCatalog;
- (BOOL)refreshCache:(NSString *)directory;
- (NSArray *)allFamilies;
- (NSUInteger)totalFaceCount;
- (NSArray *)familiesInCollection:(LFCollection)collection matchingQuery:(NSString *)query;
- (NSUInteger)countForCollection:(LFCollection)collection;

- (BOOL)isFavoriteFamily:(NSString *)familyName;
- (BOOL)toggleFavoriteFamily:(NSString *)familyName;
- (BOOL)saveFavorites;

- (NSString *)userFontsDirectory;
- (BOOL)canRemoveFace:(LFTypefaceFace *)face;
- (BOOL)installFontFileAtPath:(NSString *)sourcePath
              installedFamily:(NSString **)outFamily
                 installedPath:(NSString **)outPath
                         error:(NSString **)outError;
// The last font asked for was here already, and its copy was used.
- (BOOL)alreadyInstalled;
- (BOOL)removeUserFontFace:(LFTypefaceFace *)face error:(NSString **)outError;
@end
