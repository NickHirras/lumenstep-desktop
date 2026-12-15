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

@interface LCCameraController : NSObject <NSWindowDelegate> {
    NSWindow *window;
    NSView *surface;
    NSView *sidebarView;
    NSScrollView *stageScroll;
    NSView *stageView;
    NSScrollView *inspectorScroll;
    NSView *inspectorView;

    NSView *openFolderBtn;
    NSView *destBtn;
    NSView *importBtn;
    NSView *inspToggleBtn;

    NSMutableArray *folderSources;
    NSMutableArray *gphotoSources;
    LCPhotoSource *importedSource;
    LCPhotoSource *activeSource;
    NSString *gphotoStatus;

    LCImportEngine *importEngine;
    LCWebcamController *webcam;
    NSImage *lastWebcamFrame;

    LCViewMode viewMode;
    LCFilterMode filterMode;
    BOOL inspectorVisible;
    LCPhotoItem *focusedItem;
    NSString *statusBanner;
    BOOL statusIsError;
}

- (void)startApplication;
- (void)layoutViews;
- (void)loadInitialSources;
- (void)rescanGPhotoOnly;
- (BOOL)application:(NSApplication *)app openFile:(NSString *)filename;
- (void)shutdown;

// Sources & Navigation
- (void)selectSource:(LCPhotoSource *)source;
- (void)selectImportedLibrary:(id)sender;
- (void)selectWebcamView:(id)sender;
- (void)openFolderPanel:(id)sender;
- (void)chooseDestinationPanel:(id)sender;
- (void)rescanSources:(id)sender;
- (void)addFolderSourcePath:(NSString *)path select:(BOOL)selectNow;

// View & Selection
- (void)setViewMode:(LCViewMode)mode;
- (void)setFilterMode:(LCFilterMode)mode;
- (void)toggleInspector:(id)sender;
- (void)focusItem:(LCPhotoItem *)item;
- (void)toggleSelectionForItem:(LCPhotoItem *)item;
- (void)selectAllVisible:(id)sender;
- (void)selectNewOnly:(id)sender;
- (void)clearSelection:(id)sender;
- (void)previousPhoto:(id)sender;
- (void)nextPhoto:(id)sender;

// Non-destructive Import
- (void)importSelected:(id)sender;
- (void)importAllNew:(id)sender;
- (void)importFocusedPhoto:(id)sender;
- (void)toggleOrganizeByDate:(id)sender;
- (void)toggleSkipDuplicates:(id)sender;

// Explicit Opt-in Webcam
- (void)activateWebcam:(id)sender;
- (void)deactivateWebcam:(id)sender;
- (void)captureWebcamStill:(id)sender;

// Accessors
- (NSArray *)folderSources;
- (NSArray *)gphotoSources;
- (LCPhotoSource *)importedSource;
- (LCPhotoSource *)activeSource;
- (NSString *)gphotoStatus;
- (LCImportEngine *)importEngine;
- (LCWebcamController *)webcam;
- (NSImage *)lastWebcamFrame;
- (LCViewMode)viewMode;
- (LCFilterMode)filterMode;
- (BOOL)isInspectorVisible;
- (LCPhotoItem *)focusedItem;
- (NSArray *)visibleItems;
- (NSUInteger)selectedCount;
- (unsigned long long)selectedBytes;
- (NSString *)statusBanner;
- (BOOL)statusIsError;
- (void)reloadUI;
@end
