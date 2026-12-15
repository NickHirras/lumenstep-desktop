// SPDX-License-Identifier: GPL-2.0-or-later
// Lumen Preview — Native Objective-C AppKit + LumenKit UI components.
#pragma once

#import <AppKit/AppKit.h>
#import <GNUstepGUI/GSTheme.h>
#import "../kit/LumenKit.h"
#import "LPModels.h"

@class LPWindowController;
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

@interface LPPillButton : NSButton {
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
- (BOOL)ownsHeaderPoint:(NSPoint)point;
@end

@interface LPThumbnailListView : NSView {
    LPWindowController *controller; // unretained
    BOOL showOutline;
}
- (id)initWithFrame:(NSRect)frame controller:(LPWindowController *)ctrl;
- (void)setShowOutline:(BOOL)outline;
- (BOOL)showOutline;
- (void)rebuildLayout;
@end

@interface LPDocumentCanvasView : NSView {
    LPWindowController *controller; // unretained
    NSMutableArray *pageRects;      // NSValue(NSRect) in canvas coords
    // Interactive drag state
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
    LPPillButton *exportBtn;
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
    NSUInteger currentPage;
    CGFloat zoomScale;
    BOOL fitToWidth;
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
- (void)saveAsPDFAction:(id)sender;
- (void)exportDocumentPanel:(id)sender;
- (void)exportCurrentPagePNG:(id)sender;
- (void)toggleSidebar:(id)sender;
- (void)toggleInspector:(id)sender;
- (void)toggleMarkupBar:(id)sender;
- (void)toggleCropMode:(id)sender;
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

// Programmatic safe export helper (also used by save/export panels)
- (BOOL)performSafeExportToPath:(NSString *)path format:(LPExportFormat)fmt quality:(float)q;

@end
