// SPDX-License-Identifier: GPL-2.0-or-later
#pragma once
#import "../kit/LumenKit.h"
#import "ProcSampler.h"

typedef enum {
    LAViewOverview = 0,
    LAViewProcesses,
    LAViewResources
} LAViewMode;

@class LAActivitySurfaceView;
@class LAProcessTableView;
@class LAResourcesStageView;

@interface LAActivityController : NSObject {
    LAProcSampler *sampler;
    NSTimer *refreshTimer;
    NSTimeInterval refreshInterval;
    BOOL paused;

    NSWindow *window;
    LAActivitySurfaceView *surface;
    NSSearchField *searchField;
    NSTextView *fieldEditor;

    NSScrollView *inspectorScroll;
    NSScrollView *processScroll;
    LAProcessTableView *processTable;
    NSScrollView *resourcesScroll;
    LAResourcesStageView *resourcesView;

    LAViewMode viewMode;
    LAProcessScope scopeFilter;
    LASortColumn sortColumn;
    BOOL sortAscending;
    BOOL inspectorVisible;
    NSString *searchQuery;

    NSArray *visibleProcesses;
    int selectedPID;
    LAProcessDetail *selectedDetail;

    NSString *bannerText;
    BOOL bannerIsError;
    NSString *startupView;
}

- (void)startApplication;

- (LAProcSampler *)sampler;
- (LAViewMode)viewMode;
- (LAProcessScope)scopeFilter;
- (LASortColumn)sortColumn;
- (BOOL)sortAscending;
- (BOOL)isPaused;
- (BOOL)isInspectorVisible;
- (NSTimeInterval)refreshInterval;
- (NSArray *)visibleProcesses;
- (int)selectedPID;
- (LAProcessEntry *)selectedProcess;
- (LAProcessDetail *)selectedDetail;
- (NSString *)bannerText;
- (BOOL)bannerIsError;
- (BOOL)canSignalProcess:(LAProcessEntry *)entry reason:(NSString **)reasonOut;

- (void)selectViewMode:(LAViewMode)mode;
- (void)selectScopeFilter:(LAProcessScope)scope;
- (void)toggleSortByColumn:(LASortColumn)column;
- (void)selectSortColumn:(LASortColumn)column ascending:(BOOL)asc;
- (void)selectProcessPID:(int)pid;
- (void)selectRelativeProcess:(NSInteger)delta;
- (void)toggleInspector:(id)sender;
- (void)togglePause:(id)sender;
- (void)setUpdateInterval:(NSTimeInterval)seconds;
- (void)refreshNow:(id)sender;
- (void)focusSearch:(id)sender;
- (void)clearFilter:(id)sender;
- (void)copySelectedProcessSummary:(id)sender;
- (void)requestQuitSelectedProcess:(id)sender;
- (void)requestForceQuitSelectedProcess:(id)sender;
- (void)dismissBanner:(id)sender;
- (void)layoutMainWindow;
@end
