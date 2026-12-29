// SPDX-License-Identifier: GPL-2.0-or-later
#pragma once
#import <AppKit/AppKit.h>
#import "../kit/LumenKit.h"
#import "../kit/LumenBar.h"
#import "../kit/LumenSegments.h"
#import "../kit/LumenTransition.h"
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
@interface LCCameraController : NSObject <NSWindowDelegate, LMTransitionLayout> {
    NSWindow *window, *activityWindow;
    NSView *surface, *sidebar, *inspector;
    LMRevealView *inspectorReveal;
    NSScrollView *sourceScroll, *photoScroll, *infoScroll;
    LCImages *photos;
    LCLocations *locations;
    LCLoupe *loupe;
    LMSegments *modeSegments;
    LMPillMark *filterPillMark;
    CGFloat lastFilterWidth;
    LMTransition *inspectorTransition, *loupeTransition;
    CGFloat inspectorProgress, loupeProgress;
    BOOL layingOut, resizingWindow;
    NSMutableDictionary *buttons, *visits, *labels;
    NSMutableArray *stops;
    NSMutableSet *visibleButtons;
    NSImageView *still;
    LMTransferStatus *status, *activityStatus;
    NSTextField *heading, *countLabel, *webcamLabel;
    NSTextView *report;
    LMProgress *progress, *activityProgress;
    NSMutableArray *folderSources, *gphotoSources;
    LCPhotoSource *activeSource, *importedSource;
    NSArray *visible;
    LMSelection *selection;
    LCImportEngine *importEngine;
    LCWebcamController *webcam;
    NSString *cameraProblem;
    NSImage *lastWebcamFrame;
    NSString *forwardPhotoId;
    LCViewMode viewMode;
    LCFilterMode filterMode;
    BOOL inspectorVisible, locationsPage, infoPage, quitting, recovering;
    BOOL batchOrganize, batchSkip;
    NSUInteger newCopies;
    NSThread *worker, *scanWorker;
    BOOL scanning;
    NSUInteger scanDone, scanTotal;
    NSString *scanningLabel;
    LMActivity *activity;
    NSTextView *photoText;
    NSMutableDictionary *photoTexts;
    NSMutableArray *textTasks;
    NSTask *textTask;
    NSFileHandle *textOutput;
    LCPhotoItem *textItem;
    NSString *pendingPhotoPath;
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
- (void)cancelScan:(id)sender;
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
- (void)beginAsyncScanForSource:(LCPhotoSource *)source;
- (void)showActivity:(id)sender;
- (void)extractText:(id)sender;
- (void)askAssistant:(id)sender;
- (void)cancelTextJob;
- (LCPhotoText *)focusedText;
- (NSDictionary *)lumenMCPContext;
- (NSDictionary *)lumenMCPPerform:(NSString *)operation arguments:(NSDictionary *)args;
- (NSArray *)visibleItems;
- (LCPhotoItem *)focusedItem;
- (LCViewMode)viewMode;
- (BOOL)isInspectorVisible;
- (BOOL)isAnimatingLayout;
- (CGFloat)inspectorTransitionProgress;
- (CGFloat)loupeTransitionProgress;
- (LMSegments *)modeSegments;
- (LMPillMark *)filterPillMark;
- (LMProgress *)activityProgressIndicator;
- (LMTransferStatus *)activityStatusView;
- (BOOL)isScanningSource;
- (NSString *)emptyStateText;
@end
