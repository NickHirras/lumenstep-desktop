// SPDX-License-Identifier: GPL-2.0-or-later
#pragma once
#import "FontCatalog.h"
#import "../kit/LumenBar.h"
#import "../kit/LumenLayout.h"
#import "../kit/LumenMotion.h"
#import "../kit/LumenProgress.h"
#import "../kit/LumenRowList.h"
#import "../kit/LumenScroll.h"
#import "../kit/LumenSegments.h"
#import "../kit/LumenUtility.h"
#import "../kit/LumenLifetime.h"

typedef enum { LFViewSpecimen, LFViewWaterfall, LFViewRepertoire, LFViewMetadata } LFPreviewMode;
@class LFGrid, LFFamilies, LFStageView;

@interface LFFontsController : NSObject {
    LMUtilityWindow *window;
    NSView *surface;
    LFStageView *stage;
    LMScrollView *familyScroll, *stageScroll;
    LFFamilies *rows;
    LFGrid *grid;
    LMSegments *modeSegments;
    LMBarButton *collection, *install, *back, *modeMenu, *style, *favorite, *remove;
    LMBarButton *preset, *copyName, *refresh, *copyGlyph;
    LMLoadingIndicator *progress;
    LMBarField *search, *sample, *size;
    NSSlider *slider;
    NSTextField *title, *status, *summary, *inspect, *glyph, *unit, *empty;
    NSTextView *specimen;
    NSMutableArray *lines;
    NSArray *focusOrder, *results, *faces;
    LFTypefaceFamily *family;
    LFTypefaceFace *face;
    LFFontCatalog *catalog;
    LFCollection scope;
    LFPreviewMode mode;
    NSArray *navigationDetailVisit;
    NSPoint navigationStageOrigin;
    LMPane page;
    CGFloat scale, target;
    CGFloat specimenZoom, gestureZoom;
    LMTextAnchor specimenAnchor;
    NSPoint specimenOrigin;
    BOOL rtl, compact, quitting, failed, progressVisible;
    NSString *preferredFamily, *preferredPath, *retryDirectory, *pendingFile, *activeTask, *requestedFamily;
    NSInteger preferredIndex;
    LMValueMotion stageArrival;
    LMActivity *job;
    LFFontCatalog *worker;
    NSOperationQueue *metadata;
    LFTypefaceFace *pendingInfo;
}
- (void)startApplication;
- (BOOL)application:(NSApplication *)app openFile:(NSString *)filename;
- (BOOL)lumenOpenURLs:(NSArray *)urls action:(NSString *)action options:(NSDictionary *)options;
- (BOOL)lumenActivateWithOptions:(NSDictionary *)options;
- (void)applicationDidFinishLaunching:(NSNotification *)note;
- (void)showWindow:(id)sender;
@end
