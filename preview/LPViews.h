// SPDX-License-Identifier: GPL-2.0-or-later
// Lumen Preview — Native Objective-C AppKit + LumenKit UI components.
#pragma once

#import <AppKit/AppKit.h>
#import <GNUstepGUI/GSTheme.h>
#import "../kit/LumenKit.h"
#import "../kit/LumenLayout.h"
#import "../kit/LumenMotion.h"
#import "LPModels.h"
#import "../kit/LumenBar.h"
#import "../kit/LumenTabStrip.h"
#import "../kit/LumenSegments.h"
#import "../kit/LumenTransition.h"
#import "../kit/LumenAccessibleCollection.h"
#import "../kit/LumenProgress.h"
#import "../kit/LumenLifetime.h"
#import "../kit/LumenCheckpoint.h"
#import "../kit/LumenPrint.h"
#import "../kit/LumenLoad.h"

@class LPWindowController, LPPreviewTab, LPTabStripView;
@class LPSurfaceView, LMPaneDivider;
@class LPDocumentCanvasView;
@class LPThumbnailListView;
@class LPInspectorView;
@class LPToolSelectionMark;
@class LPSubbarRevealView;
@class LMVersions, LPVersionComparisonView, LPComparisonCanvasView, LPVersionListContent;

typedef enum { LPInspectorInfo = 0, LPInspectorEdit = 1, LPInspectorText = 2 } LPInspectorTab;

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

NSString *LPTroubleHeading(NSString *trouble, CGFloat width, NSDictionary *look, NSString **advice);

@interface LPPillButton : LMBarButton {
    LPButtonKind kind;
    LPGlyph glyph;
    BOOL activeState;
    BOOL drawsSelectedBackground;
    int swatchHex; // >=0 draws a color swatch dot
    NSArray *peerGroup; // unretained sibling buttons for arrow-key navigation
}
- (void)setButtonKind:(LPButtonKind)k;
- (void)setGlyph:(LPGlyph)g;
- (void)setActiveState:(BOOL)active;
- (void)setDrawsSelectedBackground:(BOOL)flag;
- (void)setSwatchHex:(int)hex;
- (void)setPeerGroup:(NSArray *)peers;
- (void)acknowledge;
- (double)pressProgress;
- (double)washProgress;
@end

@interface LPToolSelectionMark : NSView {
    LMMarkSpring spring;
    NSTimeInterval requested;
    NSRect destination;
    BOOL initialized;
}
- (void)selectRect:(NSRect)rect animated:(BOOL)animated;
- (NSRect)displayedRect;
- (NSRect)destinationRect;
- (BOOL)isAnimating;
@end

@interface LPSubbarRevealView : LMRevealView {
    LMSpring heightSpring;
    CGFloat fullHeight;
    BOOL isCropBar;
    BOOL initialized;
    LPWindowController *controller; // unretained
}
- (id)initWithFrame:(NSRect)frame controller:(LPWindowController *)ctrl crop:(BOOL)crop;
- (void)setTargetOpen:(BOOL)open fullHeight:(CGFloat)targetH animated:(BOOL)animated now:(NSTimeInterval)now;
- (BOOL)advanceAt:(NSTimeInterval)now;
- (void)snapToTarget;
- (CGFloat)currentHeight;
- (CGFloat)targetHeight;
- (double)currentVelocity;
- (BOOL)isAnimating;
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
    LMSpring markY, markH;
    NSTimeInterval markRequested;
    BOOL markInitialized;
    NSInteger hoverRow, pressedRow;
    LMControlMotion rowMotion;
    NSTrackingRectTag listTracking;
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
    LPPageText *selectedPageText;
    NSUInteger textPage;
    NSRange textRange;
    NSMutableArray *pageRects;      // NSValue(NSRect) in canvas coords
    // Interactive drag state
    BOOL panning, panMoved;
    NSPoint panStart, panOrigin;
    BOOL dragging;
    NSUInteger dragPage;
    NSPoint dragStartDisplay;       // Page display coords (unscaled)
    NSPoint dragCurrentDisplay;
    LPAnnotation *dragInk;          // uncommitted source samples
    NSUInteger inkRevision, eraseUID;
    BOOL penNear, eraseHeld, erasing;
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
- (BOOL)lumenTouchTextEnabled;
- (BOOL)lumenTouchTextAt:(NSPoint)local;
- (NSRange)lumenTouchTextRange;
- (NSRect)lumenTouchTextCaret:(NSUInteger)index;
- (NSUInteger)lumenTouchTextIndex:(NSPoint)local;
- (void)lumenTouchTextSelect:(NSRange)range;
- (void)lumenTouchTextTap:(NSPoint)local count:(NSInteger)count;
- (NSString *)lumenTouchTextSample:(NSUInteger)index caret:(NSUInteger *)offset;
- (void)lumenTouchTextScroll:(NSInteger)direction;
- (void)lumenTouchHighlight:(id)sender;
- (void)copy:(id)sender;
- (void)selectAll:(id)sender;
- (void)cancelInk;
- (BOOL)navigationInteractionActive;
- (BOOL)lumenAcceptsPen;
- (void)lumenPen:(NSString *)phase point:(NSPoint)windowPoint pressure:(CGFloat)pressure
            tilt:(NSPoint)tilt eraser:(BOOL)eraser time:(NSTimeInterval)time;
@end

// Offers recognition on a scanned page, then shows its status and Cancel in the same place.
@interface LPTextNoticeView : LMRevealView {
    LMBarButton *actionButton, *dismissButton;
    LMLoadingIndicator *loader;
    NSString *status; // Nil while recognition is only offered
    BOOL spins;
}
- (id)initWithFrame:(NSRect)frame controller:(LPWindowController *)ctrl;
+ (CGFloat)heightForWidth:(CGFloat)width;
- (void)showStatus:(NSString *)text spins:(BOOL)flag width:(CGFloat)width;
- (NSString *)message;
- (LMBarButton *)actionButton;
- (LMBarButton *)dismissButton;
- (LMLoadingIndicator *)loader;
@end

@interface LPInspectorView : NSView {
    LPWindowController *controller; // unretained
    NSInteger activeTab; // LPInspectorTab
    NSSlider *brightnessSlider;
    NSSlider *contrastSlider;
    NSSlider *saturationSlider;
    LPPillButton *grayscaleBtn;
    LPPillButton *invertBtn;
    LPPillButton *flipHBtn;
    LPPillButton *flipVBtn;
    LPPillButton *resetAdjBtn;
    LMSegments *tabSegments;
    NSTextView *recognizedText;
    LMBarButton *recognizeBtn, *copyTextBtn, *editTextBtn, *askTextBtn, *hideTextBtn;
}
- (id)initWithFrame:(NSRect)frame controller:(LPWindowController *)ctrl;
- (void)setActiveTab:(NSInteger)tab;
- (NSInteger)activeTab;
- (LMSegments *)tabSegments;
- (void)syncControlsFromDocument;
- (void)layoutControls;
- (CGFloat)contentHeightForWidth:(CGFloat)width;
- (NSTextView *)recognizedTextView;
@end

// How long one page may be read before it counts as damaged, in seconds.
extern NSTimeInterval LPPagePatience;

@interface LPWindowController : NSObject <NSWindowDelegate, LMSplitButtonMenuProvider, LMPrintSheetDelegate> {
@private
    GSTheme *lumenTheme;
    NSWindow *window;
    LPSurfaceView *surface;

    // Header toolbar controls
    LPPillButton *sidebarBtn;
    LMButtonGroup *zoomGroup;
    LMBarButton *zoomOutBtn;
    LMBarButton *zoomLabelBtn;
    LMBarButton *zoomInBtn;
    LPPillButton *fitBtn;
    LPPillButton *rotLeftBtn;
    LPPillButton *rotRightBtn;
    LPPillButton *cropBtn;
    LPPillButton *markupBtn;
    NSSearchField *searchField;
    LPPillButton *searchPrevBtn;
    LPPillButton *searchNextBtn;
    LPPillButton *inspectorBtn;
    LMSplitButton *exportBtn;
    LPPillButton *copyImageBtn;
    LPPillButton *openBtn;

    // Sub-bar spring disclosure containers
    LPSubbarRevealView *findBarView;
    LPSubbarRevealView *markupBarView;
    LPSubbarRevealView *cropBarView;
    NSTimer *disclosureTimer;

    // Markup sub-bar controls
    LPToolSelectionMark *toolSelectionMark;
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
    LMSegments *sideModeSegments;
    NSScrollView *sidebarScroll;
    LPThumbnailListView *thumbnailView;

    NSScrollView *canvasScroll;
    LPDocumentCanvasView *canvasView;

    LPInspectorView *inspectorView;

    // Document & UI state
    LPDocument *document;
    NSMutableArray *tabs, *additionalFiles;
    LPPreviewTab *activeTab;
    LPTabStripView *tabStrip;
    LMPillMark *tabMark;
    CGFloat tabRowHeight;
    NSMutableArray *pendingOpen;
    NSUInteger currentPage;
    CGFloat zoomScale;
    BOOL fitting, fitToWidth, layingOut, finding;
    BOOL resizingWindow, loadingDocument;
    CGFloat zoomFloor;
    LPDocument *pinchDocument; // identity of the document at gesture start
    NSPoint pinchScroll, pinchPageOrigin, pinchTarget;
    NSUInteger pinchPage;
    CGFloat pinchScale, pinchFloor;
    BOOL pinchFitting, pinchFitWidth;
    LMPaneDivider *sidebarDivider;
    LMPanePreferences sidebarState, sidebarStart;
    CGFloat sidebarWidth, sidebarStartWidth, sidebarMaximum;
    BOOL sidebarDragging, sidebarTemporary;
    LPPillButton *moreBtn, *backBtn;
    LMBarMark *toolMark;
    NSScrollView *inspectorScroll;
    LMProgress *progress;
    LMLoadingIndicator *openLoader;
    LMActivity *activity;
    NSOperation *operation;
    NSUInteger exportCompletedPages, exportTotalPages;
    BOOL exportProgressVisible;
    LMCheckpoint *checkpoint, *sessionCheckpoint;
    NSMutableArray *sessionAwaited;   // documents of last time on a drive or an account, not read yet
    NSUInteger queuedRevision;
    int draftLock;
    LPImageAdjustments originalAdjustment;
    BOOL closing, closeAll, saving, copyingImage, trackingAdjustment;
    BOOL restoringSession, windowClosed, discardRecovery, discardTerminates;
    NSPoint searchOrigin;
    NSUInteger searchPage;
    BOOL continuousScroll;
    BOOL sidebarVisible;
    BOOL inspectorVisible;
    BOOL markupBarVisible;
    LPAnnotationTool activeTool;
    int activeColorHex;
    CGFloat activeStrokeWidth;

    // Search & page indexing state
    NSString *searchQuery;
    NSMutableArray *mutableSearchMatches;
    NSArray *searchMatches;
    NSInteger currentMatchIndex;
    NSUInteger searchGeneration;
    NSUInteger searchScannedPage;
    NSUInteger searchPagesPerSlice;
    NSTimeInterval searchStartedAt;
    BOOL searchingPDF;
    NSTimer *searchTimer;
    LPReading *searchReading;
    NSTimeInterval searchStuckAt;
    NSUInteger searchUnread;        // pages that took too long
    NSInteger searchPreferredPage;  // whose first match to show, or -1 for the first one

    // The page whose text is being copied
    LPReading *copyReading;
    NSTimer *copyTimer;
    NSTimeInterval copyStartedAt;
    NSInteger copyBoard;            // the clipboard as it was
    NSUInteger copyPage;
    NSString *copyWaiting;          // what the banner says meanwhile

    // Status banner
    NSString *bannerText;
    BOOL bannerIsError;

    // Startup arguments
    NSString *startupDocumentPath;
    BOOL startupOpenInspector;
    BOOL startupOpenMarkup;
    BOOL startupNoRecent, startupGuarded;
    NSString *startupSearchQuery;
    BOOL startupReturns; // The first document comes to the front again once the others are in.
    NSUInteger startupPage;
    BOOL awaitingPassword;
    NSString *awaitingPasswordPath;

    // Text recognition (LPText.inc)
    LPTextNoticeView *textNotice;
    LMTransition *noticeReveal;
    NSRect noticeFrame;
    BOOL noticeShown;
    NSUInteger noticePage;        // The last page and document that were checked
    LPDocument *noticeDocument;   // unretained, compared only
    NSTask *textTask;
    NSMutableArray *textTasks;    // Includes canceled children until they end
    NSFileHandle *textOutput, *textErrors;
    LPDocument *textDocument;
    LMActivity *textActivity;
    NSUInteger textPage, textLastPage, textCompleted, textFoundPages;
    NSTimeInterval textStartedAt;
    BOOL textAllPages, textStaging, textReveals;

    // Visual Version History (LPVersions.inc)
    LMVersions *versionsStore;
    NSString *versionsStorePath;
    LPVersionComparisonView *versionComparison;
    NSResponder *versionReturnFocus;
    NSUInteger versionComparedRevision;
}

- (void)startApplication;
- (void)parseLaunchArgumentsFromArray:(NSArray *)args;
- (NSString *)startupDocumentPath;
- (NSString *)startupSearchQuery;
- (NSUInteger)startupPage;
- (CGFloat)additionalBarHeight;
- (void)cycleTab:(BOOL)backward;
- (void)closeTab:(id)sender;
- (BOOL)application:(NSApplication *)app openFile:(NSString *)filename;
- (BOOL)openDocumentAtPath:(NSString *)path;
// The same for a document a person chose, without waiting for its disk: the
// tab appears when the file has been read. See kit/LumenLoad.h.
- (BOOL)openChosen:(NSString *)path recordRecent:(BOOL)recordRecent;
// guarded: somebody else named the file, so it does not open from where sign-ins and keys are kept.
- (BOOL)openChosen:(NSString *)path recordRecent:(BOOL)recordRecent guarded:(BOOL)guarded;
- (BOOL)openDocumentAtPath:(NSString *)path allowPasswordPrompt:(BOOL)allowPrompt;
- (BOOL)attachDocumentTab:(LPDocument *)doc;
- (void)applySearchQuery:(NSString *)query preferringPage:(NSInteger)preferredPageIndex;
- (BOOL)openURLs:(NSArray *)urls recordRecent:(BOOL)recordRecent guarded:(BOOL)guarded;
- (void)activateWindow;
- (NSDictionary *)lumenMCPContext;
- (NSDictionary *)lumenMCPPerform:(NSString *)op arguments:(NSDictionary *)args;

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
- (BOOL)isBusyForTabs;
- (int)activeColorHex;
- (CGFloat)activeStrokeWidth;
- (NSArray *)searchMatches;
- (NSInteger)currentMatchIndex;
- (NSString *)bannerText;
- (BOOL)bannerIsError;
- (BOOL)isLoadingDocument;
- (BOOL)isSearchingPDF;
- (LPDocumentCanvasView *)canvasView;
- (LPInspectorView *)inspector;
- (LPTextNoticeView *)textNotice;
- (BOOL)canRecognizeText;
- (BOOL)isRecognizingText;
- (NSString *)recognitionStatus; // Nil when idle
- (void)sizeInspector;
- (LMSegments *)sidebarModeSegments;
- (LMProgress *)progressIndicator;
- (CGFloat)revealedFindBarHeight;
- (CGFloat)revealedMarkupBarHeight;
- (CGFloat)revealedCropBarHeight;
- (double)markupDisclosureVelocity;
- (NSRect)currentToolSelectionRect;
- (void)setSearchPagesPerSlice:(NSUInteger)pages;
- (LMTabScrollView *)tabScrollView;
- (LMTabOverflowButton *)allTabsButton;
- (void)layoutTabs;
- (void)moveTab:(LPPreviewTab *)item toIndex:(NSUInteger)index;
- (void)moveTabLeft:(id)sender;
- (void)moveTabRight:(id)sender;
- (void)nextTabAction:(id)sender;
- (void)previousTabAction:(id)sender;

// Layout & updates
- (void)layoutMainWindow;
- (void)handleWindowResize;
- (void)refreshDocumentViews;
- (void)updateToolbarStates;
- (void)setStatusBanner:(NSString *)text isError:(BOOL)isError;
- (void)scrollToPage:(NSUInteger)pageIndex;
- (void)jumpToPage:(NSUInteger)pageIndex;
- (void)selectPageFromCanvasScroll;
- (void)setActiveTool:(LPAnnotationTool)tool;

// User actions
- (void)openDocumentPanel:(id)sender;
- (void)saveCopyAction:(id)sender;
- (void)saveAsPDFAction:(id)sender;
- (void)exportDocumentPanel:(id)sender;
- (void)exportCurrentPagePNG:(id)sender;
- (void)printDocumentAction:(id)sender;
- (BOOL)validateMenuItem:(NSMenuItem *)item;
- (void)toggleSidebar:(id)sender;
- (void)resetSidebar:(id)sender;
- (void)sidebarPageChosen;
- (void)resizePane:(LMPane)pane by:(CGFloat)delta finished:(BOOL)finished;
- (CGFloat)sidebarWidth;
- (void)toggleInspector:(id)sender;
- (void)toggleMarkupBar:(id)sender;
- (void)toggleCropMode:(id)sender;
- (void)zoomSteps:(CGFloat)steps at:(NSPoint)point;
- (void)redoAction:(id)sender;
- (BOOL)canLeave;
- (BOOL)lumenPrepareSessionExit;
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
- (void)recognizePageText:(id)sender;
- (void)recognizeAllPages:(id)sender;
- (void)cancelTextAction:(id)sender;
- (void)dismissTextNotice:(id)sender;
- (void)showRecognizedText:(id)sender;
- (void)hideRecognizedText:(id)sender;
- (void)copyRecognizedText:(id)sender;
- (void)openRecognizedTextInEditor:(id)sender;
- (void)askAssistantAboutText:(id)sender;
- (void)clearPageAnnotationsAction:(id)sender;
- (void)deleteSelectedAnnotationAction:(id)sender;
- (void)previousPage:(id)sender;
- (void)nextPage:(id)sender;
- (void)firstPage:(id)sender;
- (void)lastPage:(id)sender;
- (void)focusSearch:(id)sender;
- (void)searchSubmitted:(id)sender;
- (void)searchTimerTick:(NSTimer *)sender;
- (void)dismissBanner:(id)sender;
- (void)computeFitZoomForCurrentViewport:(BOOL)widthOnly;
- (void)findNextMatch:(id)sender;
- (void)findPrevMatch:(id)sender;
- (NSString *)promptForAnnotationTextTitle:(NSString *)title defaultText:(NSString *)defText;

- (BOOL)startOutput:(NSString *)path format:(LPExportFormat)format save:(BOOL)save clipboard:(BOOL)copy;
- (BOOL)startExport:(NSString *)path format:(LPExportFormat)format save:(BOOL)save;
@end

@interface LPVersionComparisonView : NSView {
@public
    LPWindowController *controller; // unretained
    NSString *documentTitle;
    NSString *scopeText;
    NSArray *entries;
    NSString *selectedID;
    NSInteger selectedIndex;
    LPDocument *currentDoc;
    LPDocument *historicalDoc;
    NSData *currentData;
    NSData *historicalData;
    BOOL historicalAvailable;
    BOOL identical;
    BOOL compactMode;
    BOOL syncingScroll;
    BOOL fitMode;
    NSInteger compactSegment; // 0 = Current, 1 = Selected Version
    NSUInteger comparedPage;
    CGFloat comparedZoom;
    BOOL rtl;

    LMBarButton *doneBtn;
    LPPillButton *saveCopyBtn;
    LPPillButton *restoreBtn;
    LMSegments *modeSegments;
    LMBarButton *prevPageBtn;
    LMBarButton *nextPageBtn;
    LMBarButton *zoomOutBtn;
    LMBarButton *zoomResetBtn;
    LMBarButton *zoomInBtn;
    LMBarButton *fitBtn;

    LMScrollView *listScroll;
    LPVersionListContent *listContent;
    LMScrollView *paneScrolls[2]; // 0 = Current, 1 = Selected Version
    LPComparisonCanvasView *panes[2];
    NSRect syncBarRect;
    NSRect paneHeaderRects[2];
    NSRect listPanelRect;
}
- (void)configureTitle:(NSString *)title
            currentDoc:(LPDocument *)curDoc
           currentData:(NSData *)curBytes
              versions:(NSArray *)rows
                  page:(NSUInteger)initialPage
            controller:(LPWindowController *)ctrl;
- (void)setStatus:(NSString *)message;
- (void)focusSelection;
- (void)refreshAppearance;
- (BOOL)handleKey:(NSEvent *)event;
- (void)syncScrollFrom:(LMScrollView *)source;
- (void)adjustZoomSteps:(CGFloat)steps;

// Actions & inspection helpers
- (void)prevPagePressed:(id)sender;
- (void)nextPagePressed:(id)sender;
- (void)zoomInPressed:(id)sender;
- (void)fitPressed:(id)sender;
- (BOOL)isCompactLayout;
- (NSUInteger)versionCount;
- (NSArray *)versionEntries;
- (NSInteger)selectedVersionIndex;
- (NSInteger)compactSegmentIndex;
- (NSUInteger)comparedPage;
- (CGFloat)comparedZoomScale;
- (LMSegments *)modeSegments;
- (void)selectVersionAtIndex:(NSInteger)idx;
- (void)selectCompactSegment:(NSInteger)seg;
- (NSString *)selectedVersionID;
- (NSString *)statusText;
@end

@interface LPWindowController (LPVersions)
- (void)showVersionHistory:(id)sender;
- (void)endVersionHistory:(id)sender;
- (void)revealInFilesAction:(id)sender;
- (BOOL)isShowingVersionHistory;
- (LPVersionComparisonView *)versionComparisonView;
- (void)setRegularViewsHiddenForHistory:(BOOL)hidden;
@end
