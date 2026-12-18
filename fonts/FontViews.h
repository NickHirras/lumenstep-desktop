// SPDX-License-Identifier: GPL-2.0-or-later
#pragma once
#import "FontCatalog.h"
#import "../kit/LumenBar.h"
#import "../kit/LumenLayout.h"
#import "../kit/LumenRowList.h"
#import "../kit/LumenScroll.h"
#import "../kit/LumenUtility.h"
#import "../kit/LumenLifetime.h"

typedef enum { LFViewSpecimen, LFViewWaterfall, LFViewRepertoire, LFViewMetadata } LFPreviewMode;
@class LFGrid, LFFamilies;

@interface LFFontsController : NSObject {
    LMUtilityWindow *window;
    NSView *surface, *stage;
    LMScrollView *familyScroll, *stageScroll;
    LFFamilies *rows;
    LFGrid *grid;
    LMBarButton *collection, *install, *back, *modes[4], *modeMenu, *style, *favorite, *remove;
    LMBarButton *preset, *copyName, *refresh, *copyGlyph;
    LMBarMark *mark;
    LMBarField *search, *sample, *size;
    NSSlider *slider;
    NSTextField *title, *status, *summary, *inspect, *glyph, *unit, *empty;
    NSMutableArray *lines;
    NSArray *focusOrder, *results, *faces;
    LFTypefaceFamily *family;
    LFTypefaceFace *face;
    LFFontCatalog *catalog;
    LFCollection scope;
    LFPreviewMode mode;
    LMPane page;
    CGFloat scale, target;
    BOOL rtl, compact, animate, quitting, failed;
    NSString *preferredFamily, *preferredPath, *retryDirectory, *pendingFile;
    NSInteger preferredIndex;
    LMActivity *job;
    LFFontCatalog *worker;
    NSOperationQueue *metadata;
    LFTypefaceFace *pendingInfo;
}
- (void)startApplication;
- (BOOL)application:(NSApplication *)app openFile:(NSString *)filename;
- (void)applicationDidFinishLaunching:(NSNotification *)note;
- (void)showWindow:(id)sender;
@end
