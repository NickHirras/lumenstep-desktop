// SPDX-License-Identifier: GPL-2.0-or-later
#pragma once
#import "../kit/LumenKit.h"
#import "FontCatalog.h"

typedef enum {
    LFViewSpecimen = 0,
    LFViewWaterfall,
    LFViewRepertoire,
    LFViewMetadata
} LFPreviewMode;

@class LFFontsSurfaceView;
@class LFFamilyListView;
@class LFStageView;

@interface LFFontsController : NSObject {
    LFFontCatalog *catalog;
    NSWindow *window;
    LFFontsSurfaceView *surface;

    NSSearchField *searchField;
    NSTextField *sampleField;
    NSTextView *fieldEditor;
    NSSlider *sizeSlider;

    NSScrollView *familyScroll;
    LFFamilyListView *familyListView;
    NSScrollView *stageScroll;
    LFStageView *stageView;

    LFCollection activeCollection;
    LFPreviewMode previewMode;
    NSString *searchQuery;
    NSString *sampleText;
    CGFloat previewSize;
    unichar inspectedGlyph;

    NSArray *filteredFamilies;
    LFTypefaceFamily *selectedFamily;
    LFTypefaceFace *selectedFace;

    NSString *bannerText;
    BOOL bannerIsError;
    NSString *startupFamily;
    NSString *startupView;
    NSString *startupInstallPath;
}

- (void)startApplication;
- (BOOL)application:(NSApplication *)app openFile:(NSString *)filename;

- (LFFontCatalog *)catalog;
- (NSArray *)filteredFamilies;
- (LFCollection)activeCollection;
- (LFPreviewMode)previewMode;
- (LFTypefaceFamily *)selectedFamily;
- (LFTypefaceFace *)selectedFace;
- (NSString *)sampleText;
- (CGFloat)previewSize;
- (unichar)inspectedGlyph;
- (NSString *)bannerText;
- (BOOL)bannerIsError;

- (void)selectCollection:(LFCollection)collection;
- (void)selectPreviewMode:(LFPreviewMode)mode;
- (void)selectFamily:(LFTypefaceFamily *)family;
- (void)selectFamilyNamed:(NSString *)familyName;
- (void)selectFace:(LFTypefaceFace *)face;
- (void)toggleFavoriteForFamily:(LFTypefaceFamily *)family;
- (void)setSamplePreset:(NSString *)text;
- (void)setInspectedGlyph:(unichar)ch;
- (void)adjustPreviewSizeBy:(CGFloat)delta;
- (void)resetPreviewSize:(id)sender;
- (void)openInstallPanel:(id)sender;
- (void)installFontFromPath:(NSString *)path;
- (void)removeSelectedUserFont:(id)sender;
- (void)refreshCatalog:(id)sender;
- (void)dismissBanner:(id)sender;
- (void)focusSearch:(id)sender;
- (void)copySelectedFontName:(id)sender;
- (void)copySpecimenText:(id)sender;
- (void)selectRelativeFamily:(NSInteger)delta;
- (void)layoutMainWindow;
@end
