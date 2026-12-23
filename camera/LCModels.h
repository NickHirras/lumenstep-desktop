// SPDX-License-Identifier: GPL-2.0-or-later
// Lumen Camera photo items, EXIF metadata (libexif), sources, and safe
// non-destructive atomic import engine with SHA-256 deduplication.
#pragma once
#import <AppKit/AppKit.h>
#import "LCDigitalCamera.h"

typedef enum {
    LCSourceKindFolder = 0,
    LCSourceKindGPhoto,
    LCSourceKindImported
} LCSourceKind;

@interface LCPhotoItem : NSObject {
    NSString *itemId;
    NSString *filename;
    NSString *relativeFolder;
    NSString *sourcePath;
    LCDigitalCamera *gphotoCamera;
    LCDigitalCameraFile *gphotoFile;
    LCSourceKind sourceKind;

    unsigned long long fileSize;
    NSInteger pixelWidth;
    NSInteger pixelHeight;
    NSString *format;
    NSString *sha256;

    NSString *captureDateDisplay;
    NSString *captureDateDay;
    NSString *cameraMake;
    NSString *cameraModel;
    NSString *lensModel;
    NSString *exposureTime;
    NSString *aperture;
    NSString *isoSpeed;
    NSString *focalLength;
    NSString *caption;

    NSString *sourceRoot;
    BOOL imported;
    NSString *importedPath;
    NSImage *cachedThumbnail;
}

+ (BOOL)isSupportedImagePath:(NSString *)path;
+ (LCPhotoItem *)itemFromLocalFile:(NSString *)path relativeTo:(NSString *)root kind:(LCSourceKind)kind;
+ (LCPhotoItem *)itemFromGPhotoCamera:(LCDigitalCamera *)camera file:(LCDigitalCameraFile *)file;

- (void)loadMetadataAndHash;
- (NSImage *)thumbnailImage;
- (NSImage *)fullPreviewImage;
- (NSString *)formattedFileSize;
- (NSString *)shortHash;
- (NSString *)cameraDisplayName;

- (NSString *)itemId;
- (NSString *)filename;
- (NSString *)relativeFolder;
- (NSString *)sourcePath;
- (LCDigitalCamera *)gphotoCamera;
- (LCDigitalCameraFile *)gphotoFile;
- (LCSourceKind)sourceKind;

- (unsigned long long)fileSize;
- (NSInteger)pixelWidth;
- (NSInteger)pixelHeight;
- (NSString *)format;
- (NSString *)sha256;
- (NSString *)captureDateDisplay;
- (NSString *)captureDateDay;
- (NSString *)cameraMake;
- (NSString *)cameraModel;
- (NSString *)lensModel;
- (NSString *)exposureTime;
- (NSString *)aperture;
- (NSString *)isoSpeed;
- (NSString *)focalLength;
- (NSString *)caption;

- (NSString *)sourceRoot;
- (BOOL)isImported;
- (void)setImported:(BOOL)flag;
- (NSString *)importedPath;
- (void)setImportedPath:(NSString *)path;
@end

@interface LCPhotoSource : NSObject {
    NSString *sourceId;
    NSString *name;
    NSString *subtitle;
    NSString *rootPath;
    LCSourceKind kind;
    LCDigitalCamera *gphotoCamera;
    NSMutableArray *items;
}

- (id)initFolderSourceNamed:(NSString *)aName path:(NSString *)aPath kind:(LCSourceKind)aKind;
- (id)initGPhotoSourceWithCamera:(LCDigitalCamera *)camera;

- (NSString *)sourceId;
- (NSString *)name;
- (NSString *)subtitle;
- (NSString *)rootPath;
- (LCSourceKind)kind;
- (LCDigitalCamera *)gphotoCamera;
- (NSMutableArray *)items;
- (NSUInteger)reloadItems;
- (NSUInteger)reloadItemsWithProgressTarget:(id)target;
@end

@interface LCImportResult : NSObject {
@public
    NSUInteger importedCount;
    NSUInteger skippedDuplicates;
    NSUInteger failedCount;
    NSUInteger canceledCount;
    NSMutableArray *failedItems, *canceledItems, *details;
    NSMutableDictionary *pathsByID;
    NSMutableArray *importedPaths;
}
- (NSUInteger)importedCount;
- (NSUInteger)skippedDuplicates;
- (NSUInteger)failedCount;
- (NSArray *)importedPaths;
- (NSString *)summaryMessage;
- (void)retainCompletedFrom:(LCImportResult *)previous;
@end

@interface LCImportEngine : NSObject {
    NSString *destinationDirectory;
    NSString *manifestPath;
    NSMutableDictionary *importedByHash; // sha256 -> destination path
    NSArray *readOnlyRoots;
    BOOL organizeByDate;
    BOOL skipDuplicates;
}

- (id)initWithDestination:(NSString *)destDir dataDirectory:(NSString *)dataDir;
- (NSString *)destinationDirectory;
- (void)setDestinationDirectory:(NSString *)destDir;
- (BOOL)organizeByDate;
- (void)setOrganizeByDate:(BOOL)flag;
- (BOOL)skipDuplicates;
- (void)setSkipDuplicates:(BOOL)flag;

- (void)setReadOnlyRoots:(NSArray *)roots;
- (BOOL)canWriteTo:(NSString *)path;
- (void)refreshImportedIndex;
- (void)annotateItemsWithImportStatus:(NSArray *)items;
- (LCImportResult *)importItems:(NSArray *)items;
- (LCImportResult *)importItems:(NSArray *)items progressTarget:(id)target;
@end

// Text, QR codes and barcodes that desktop/camera_mcp.py read from one photo.
@interface LCPhotoText : NSObject {
    NSString *text, *error;
    NSArray *codes;
    BOOL truncated, staged;
}
+ (LCPhotoText *)textFromHelperOutput:(NSData *)json;
- (NSString *)text;
- (NSArray *)codes; // dictionaries with string `type` and `data`
- (NSString *)error; // set only when recognition failed
- (BOOL)isTruncated;
- (BOOL)isStaged; // an unsent draft is waiting in Assistant
- (NSString *)plainText;
// Creates a private Markdown file and returns its path.
- (NSString *)writeDraftForPhotoNamed:(NSString *)name error:(NSString **)reason;
@end

NSString *LCComputeFileSHA256(NSString *path);
