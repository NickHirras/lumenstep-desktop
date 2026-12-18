// SPDX-License-Identifier: GPL-2.0-or-later
#pragma once
#import <AppKit/AppKit.h>
#import "../kit/LumenKit.h"
#import "LCModels.h"
#import "LCDigitalCamera.h"
#import "LCWebcam.h"

typedef enum {
    LCModeGrid = 0,
    LCModeLoupe,
    LCModeWebcam
} LCViewMode;

typedef enum {
    LCFilterAll = 0,
    LCFilterNewOnly,
    LCFilterImportedOnly
} LCFilterMode;

#import "../kit/LumenSelection.h"
#import "../kit/LumenLifetime.h"
#import "../kit/LumenProgress.h"

@class LCImages, LCLocations, LCLoupe;
@interface LCCameraController : NSObject <NSWindowDelegate> {
    NSWindow *window, *activityWindow;
    NSView *surface, *sidebar, *inspector;
    NSScrollView *sourceScroll, *photoScroll, *infoScroll;
    LCImages *photos;
    LCLocations *locations;
    LCLoupe *loupe;
    NSMutableDictionary *buttons, *visits, *labels;
    NSMutableArray *stops;
    NSMutableSet *visibleButtons;
    NSImageView *still;
    LMTransferStatus *status;
    NSTextField *heading, *countLabel, *webcamLabel;
    NSTextView *report;
    LMProgress *progress;
    NSMutableArray *folderSources, *gphotoSources;
    LCPhotoSource *activeSource, *importedSource;
    NSArray *visible;
    LMSelection *selection;
    LCImportEngine *importEngine;
    LCWebcamController *webcam;
    NSImage *lastWebcamFrame;
    LCViewMode viewMode;
    LCFilterMode filterMode;
    BOOL inspectorVisible, locationsPage, infoPage, quitting, recovering;
    BOOL batchOrganize, batchSkip;
    NSUInteger newCopies;
    NSThread *worker;
    LMActivity *activity;
    LCImportResult *result;
    NSArray *batch;
    NSString *batchDestination;
    NSUInteger completed;
}
- (void)startApplication;
- (void)enterSource:(id)sender;
- (void)captureWebcamStill:(id)sender;
- (void)setBanner:(NSString *)msg isError:(BOOL)err;
- (void)loadInitialSources;
- (void)cancelImport:(id)sender;
- (void)updateReport;
- (void)shutdown;
- (BOOL)prepareQuit;
- (BOOL)application:(NSApplication *)app openFile:(NSString *)filename;
- (void)setViewMode:(LCViewMode)mode;
- (BOOL)handleKey:(NSEvent *)event;
- (void)layoutViews;
- (void)publish;
- (BOOL)canChangeSource;
- (void)selectSource:(LCPhotoSource *)source;
- (void)selectWebcamView:(id)sender;
- (void)selectImportedLibrary:(id)sender;
- (void)rescanGPhotoOnly;
- (void)addFolderSourcePath:(NSString *)path select:(BOOL)selectNow;
- (void)showActivity:(id)sender;
- (NSArray *)visibleItems;
- (LCPhotoItem *)focusedItem;
@end
