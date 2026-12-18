// SPDX-License-Identifier: GPL-2.0-or-later
// Lumen Preview — Native Objective-C AppKit + LumenKit UI components.
#pragma once

#import <AppKit/AppKit.h>
#import <GNUstepGUI/GSTheme.h>
#import "../kit/LumenKit.h"
#import "LPModels.h"
#import "../kit/LumenBar.h"
#import "../kit/LumenAccessibleCollection.h"
#import "../kit/LumenProgress.h"
#import "../kit/LumenLifetime.h"
#import "../kit/LumenCheckpoint.h"

@class LPWindowController, LPPreviewTab;
@class LPSurfaceView;
@class LPDocumentCanvasView;
@class LPThumbnailListView;
@class LPInspectorView;

typedef enum {
    LPGlyphNone = 0,
    LPGlyphSidebar,
    LPGlyphZoomOut,
    LPGlyphZoomIn,
    LPGlyphFit,
    LPGlyphRotateLeft,
    LPGlyphRotateRight,
    LPGlyphCrop,
    LPGlyphMarkup,
    LPGlyphInspector,
    LPGlyphExport,
    LPGlyphOpen,
    LPGlyphPrev,
    LPGlyphNext,
    LPGlyphUndo,
    LPGlyphTrash,
    LPGlyphSelect,
    LPGlyphHighlight,
    LPGlyphRect,
    LPGlyphEllipse,
    LPGlyphArrow,
    LPGlyphText,
    LPGlyphNote,
    LPGlyphPen,
    LPGlyphFlipH,
    LPGlyphFlipV
} LPGlyph;

typedef enum {
    LPBtnSecondary = 0,
    LPBtnPrimary,
    LPBtnGhost,
    LPBtnActive,
    LPBtnDanger
} LPButtonKind;

@interface LPPillButton : LMBarButton {
    LPButtonKind kind;
    LPGlyph glyph;
    BOOL activeState;
    int swatchHex; // >0 draws a color swatch dot
}
- (void)setButtonKind:(LPButtonKind)k;
- (void)setGlyph:(LPGlyph)g;
- (void)setActiveState:(BOOL)active;
- (void)setSwatchHex:(int)hex;
@end

@interface LPSurfaceView : NSView {
    LPWindowController *controller; // unretained
    BOOL dragHover;
}
- (id)initWithFrame:(NSRect)frame controller:(LPWindowController *)ctrl;

@end

@interface LPThumbnailListView : NSView <LMAccessibleCollection> {
    NSArray *rowIDs;
    NSUInteger focusRow;
    LPWindowController *controller; // unretained
    BOOL showOutline;
}
- (id)initWithFrame:(NSRect)frame controller:(LPWindowController *)ctrl;
- (void)setShowOutline:(BOOL)outline;
- (BOOL)showOutline;
- (void)rebuildLayout;
- (void)revealPage;
- (NSRect)rowFrame:(NSUInteger)i;
@end

@interface LPDocumentCanvasView : NSView {
    LPWindowController *controller; // unretained
    NSMutableArray *pageRects;      // NSValue(NSRect) in canvas coords
    // Interactive drag state
    BOOL panning;
    NSPoint panStart, panOrigin;
    BOOL dragging;
    NSUInteger dragPage;
    NSPoint dragStartDisplay;       // Page display coords (unscaled)
    NSPoint dragCurrentDisplay;
    NSMutableArray *dragFreehandSrc;// NSValue(NSPoint) in source coords
    // Crop selection state
    BOOL hasPendingCrop;
    NSUInteger pendingCropPage;
    NSRect pendingCropDisplayRect;  // Page display coords (unscaled)
    // Selected annotation uid
    NSUInteger selectedAnnotUID;
    NSUInteger selectedAnnotPage;
}
- (id)initWithFrame:(NSRect)frame controller:(LPWindowController *)ctrl;
- (void)rebuildLayoutForViewportWidth:(CGFloat)viewportW;
- (NSRect)rectForPage:(NSUInteger)pageIndex;
- (NSUInteger)pageIndexAtVisibleCenterY:(CGFloat)centerY;
- (BOOL)hasPendingCrop;
- (NSRect)pendingCropDisplayRect;
- (NSUInteger)pendingCropPage;
- (void)clearPendingCrop;
- (BOOL)applyPendingCrop;
- (NSUInteger)selectedAnnotationUID;
- (NSUInteger)selectedAnnotationPage;
- (void)clearSelectedAnnotation;
@end

@interface LPInspectorView : NSView {
    LPWindowController *controller; // unretained
    NSInteger activeTab; // 0 = Info, 1 = Adjust / Markup
    NSSlider *brightnessSlider;
    NSSlider *contrastSlider;
    NSSlider *saturationSlider;
    LPPillButton *grayscaleBtn;
    LPPillButton *invertBtn;
    LPPillButton *flipHBtn;
    LPPillButton *flipVBtn;
    LPPillButton *resetAdjBtn;
    LPPillButton *tabInfoBtn;
    LPPillButton *tabSecondBtn;
}
- (id)initWithFrame:(NSRect)frame controller:(LPWindowController *)ctrl;
- (void)setActiveTab:(NSInteger)tab;
- (NSInteger)activeTab;
- (void)syncControlsFromDocument;
- (void)layoutControls;
@end

@interface LPWindowController : NSObject <NSWindowDelegate> {
@private
    GSTheme *lumenTheme;
    NSWindow *window;
    LPSurfaceView *surface;

    // Header toolbar controls
    LPPillButton *sidebarBtn;
    LPPillButton *zoomOutBtn;
    LPPillButton *zoomLabelBtn;
    LPPillButton *zoomInBtn;
    LPPillButton *fitBtn;
    LPPillButton *rotLeftBtn;
    LPPillButton *rotRightBtn;
    LPPillButton *cropBtn;
    LPPillButton *markupBtn;
    NSSearchField *searchField;
    LPPillButton *searchPrevBtn;
    LPPillButton *searchNextBtn;
    LPPillButton *inspectorBtn;
    LPPillButton *exportBtn, *copyImageBtn;
    LPPillButton *openBtn;

    // Markup sub-bar controls
    NSMutableArray *toolButtons;
    NSMutableArray *swatchButtons;
    LPPillButton *strokeBtn;
    LPPillButton *undoBtn;
    LPPillButton *clearMarkupBtn;

    // Crop sub-bar controls
    LPPillButton *applyCropBtn;
    LPPillButton *resetCropBtn;
    LPPillButton *cancelCropBtn;

    // Empty state button
    LPPillButton *welcomeOpenBtn;

    // Footer status controls
    LPPillButton *prevPageBtn;
    LPPillButton *nextPageBtn;
    LPPillButton *bannerDismissBtn;

    // Panes
    LPPillButton *sideThumbsBtn;
    LPPillButton *sideOutlineBtn;
    NSScrollView *sidebarScroll;
    LPThumbnailListView *thumbnailView;

    NSScrollView *canvasScroll;
    LPDocumentCanvasView *canvasView;

    LPInspectorView *inspectorView;

    // Document & UI state
    LPDocument *document;
    NSMutableArray *tabs, *additionalFiles;
    LPPreviewTab *activeTab;
    NSScrollView *tabStrip;
    LMBarMark *tabMark;
    CGFloat tabRowHeight;
    NSMutableArray *pendingOpen;
    NSUInteger currentPage;
    CGFloat zoomScale;
    BOOL fitting, fitToWidth, layingOut, finding, sideRequested;
    CGFloat zoomFloor;
    BOOL sidebarOverlay;
    LPPillButton *moreBtn, *backBtn;
    LMBarMark *toolMark;
    NSScrollView *inspectorScroll;
    LMProgress *progress;
    LMActivity *activity;
    NSOperation *operation;
    LMCheckpoint *checkpoint;
    NSUInteger queuedRevision;
    int draftLock;
    LPImageAdjustments originalAdjustment;
    BOOL closing, closeAll, saving, copyingImage, trackingAdjustment;
    NSPoint searchOrigin;
    NSUInteger searchPage;
    BOOL continuousScroll;
    BOOL sidebarVisible;
    BOOL inspectorVisible;
    BOOL markupBarVisible;
    LPAnnotationTool activeTool;
    int activeColorHex;
    CGFloat activeStrokeWidth;

    // Search state
    NSString *searchQuery;
    NSArray *searchMatches;
    NSInteger currentMatchIndex;

    // Status banner
    NSString *bannerText;
    BOOL bannerIsError;

    // Startup arguments
    NSString *startupDocumentPath;
    BOOL startupOpenInspector;
    BOOL startupOpenMarkup;
    NSString *startupSearchQuery;
}

- (void)startApplication;
- (CGFloat)additionalBarHeight;
- (void)cycleTab:(BOOL)backward;
- (void)closeTab:(id)sender;
- (BOOL)application:(NSApplication *)app openFile:(NSString *)filename;
- (BOOL)openDocumentAtPath:(NSString *)path;

// State accessors for subviews
- (LPDocument *)document;
- (NSUInteger)currentPage;
- (CGFloat)zoomScale;
- (BOOL)continuousScroll;
- (BOOL)sidebarVisible;
- (BOOL)inspectorVisible;
- (BOOL)markupBarVisible;
- (BOOL)cropBarVisible;
- (LPAnnotationTool)activeTool;
- (int)activeColorHex;
- (CGFloat)activeStrokeWidth;
- (NSArray *)searchMatches;
- (NSInteger)currentMatchIndex;
- (NSString *)bannerText;
- (BOOL)bannerIsError;
- (LPDocumentCanvasView *)canvasView;

// Layout & updates
- (void)layoutMainWindow;
- (void)refreshDocumentViews;
- (void)updateToolbarStates;
- (void)setStatusBanner:(NSString *)text isError:(BOOL)isError;
- (void)scrollToPage:(NSUInteger)pageIndex;
- (void)selectPageFromCanvasScroll;
- (void)setActiveTool:(LPAnnotationTool)tool;

// User actions
- (void)openDocumentPanel:(id)sender;
- (void)saveCopyAction:(id)sender;
- (void)saveAsPDFAction:(id)sender;
- (void)exportDocumentPanel:(id)sender;
- (void)exportCurrentPagePNG:(id)sender;
- (void)toggleSidebar:(id)sender;
- (void)toggleInspector:(id)sender;
- (void)toggleMarkupBar:(id)sender;
- (void)toggleCropMode:(id)sender;
- (void)zoomSteps:(CGFloat)steps at:(NSPoint)point;
- (void)redoAction:(id)sender;
- (BOOL)canLeave;
- (void)activateTab:(LPPreviewTab *)tab;
- (void)endAdjustment;
- (void)beginAdjustment;
- (void)previewAdjustment:(LPImageAdjustments)adj;
- (void)revealMatch:(LPSearchMatch *)match;
- (BOOL)handleKey:(NSEvent *)event;
- (void)zoomIn:(id)sender;
- (void)zoomOut:(id)sender;
- (void)zoomActualSize:(id)sender;
- (void)zoomToFit:(id)sender;
- (void)zoomFitWidth:(id)sender;
- (void)setContinuousMode:(id)sender;
- (void)setSinglePageMode:(id)sender;
- (void)rotateLeft:(id)sender;
- (void)rotateRight:(id)sender;
- (void)flipHorizontal:(id)sender;
- (void)flipVertical:(id)sender;
- (void)applyCropAction:(id)sender;
- (void)resetCropAction:(id)sender;
- (void)cancelCropAction:(id)sender;
- (void)undoAction:(id)sender;
- (void)copyPageTextAction:(id)sender;
- (void)clearPageAnnotationsAction:(id)sender;
- (void)deleteSelectedAnnotationAction:(id)sender;
- (void)previousPage:(id)sender;
- (void)nextPage:(id)sender;
- (void)firstPage:(id)sender;
- (void)lastPage:(id)sender;
- (void)focusSearch:(id)sender;
- (void)searchSubmitted:(id)sender;
- (void)computeFitZoomForCurrentViewport:(BOOL)widthOnly;
- (void)findNextMatch:(id)sender;
- (void)findPrevMatch:(id)sender;
- (NSString *)promptForAnnotationTextTitle:(NSString *)title defaultText:(NSString *)defText;

- (BOOL)startOutput:(NSString *)path format:(LPExportFormat)format save:(BOOL)save clipboard:(BOOL)copy;
- (BOOL)startExport:(NSString *)path format:(LPExportFormat)format save:(BOOL)save;
@end
