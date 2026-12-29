// SPDX-License-Identifier: LGPL-2.1-or-later
#pragma once
#import "LumenKit.h"
#import "LumenIcons.h"
#import "LumenLayout.h"
#import "LumenMotion.h"
#import "LumenScroll.h"
#import "LumenBar.h"
#import "LumenSegments.h"
#import "LumenForm.h"
#import "LumenLifetime.h"
#import "LumenProgress.h"

// Import LumenPrint.inc in exactly one implementation file per executable.
// If another translation unit in the same executable already imports
// LumenProgress.inc, define LUMEN_PRINT_EXTERNAL_PROGRESS before importing
// LumenPrint.inc.

extern NSString *const LMPrintDestinationPDF;

typedef enum {
    LMPrintPagesAll = 0,
    LMPrintPagesCurrent = 1,
    LMPrintPagesRange = 2
} LMPrintPageMode;

typedef enum {
    LMPrintDuplexNone = 0,
    LMPrintDuplexLongEdge = 1,
    LMPrintDuplexShortEdge = 2
} LMPrintDuplexMode;

typedef enum {
    LMPrintScaleFit = 0,
    LMPrintScaleActual = 1,
    LMPrintScaleCustom = 2
} LMPrintScaleMode;

typedef enum {
    LMPrintOutcomeCanceled = 0,
    LMPrintOutcomeQueued = 1,
    LMPrintOutcomeSavedPDF = 2,
    LMPrintOutcomeUncertain = 3,
    LMPrintOutcomeFailed = 4
} LMPrintOutcome;

typedef struct {
    const char *identifier;
    const char *title;
    const char *dimensionsLabel;
    const char *cupsMedia;
    CGFloat widthPoints;
    CGFloat heightPoints;
} LMPaperSpec;

const LMPaperSpec *LMPaperPresets(NSUInteger *countOut);
const LMPaperSpec *LMPaperSpecForID(NSString *paperID);
NSString *LMDefaultPaperID(void);
NSSize LMPaperSizeForID(NSString *paperID, BOOL landscape);
NSRect LMPrintableRectForPaper(NSString *paperID, BOOL landscape, CGFloat marginPoints);

BOOL LMParsePageRange(NSString *input, NSUInteger totalPages, NSArray **pagesOut, NSString **errorOut);
NSUInteger LMPrintPhysicalSheets(NSUInteger selectedPages, LMPrintDuplexMode duplex, NSInteger copies, BOOL isPDF);
BOOL LMOpenPrintersSettings(void);
BOOL LMPrintShouldUsePortal(void);

@interface LMPrintDestination : NSObject {
    NSString *identifier;
    NSString *displayName;
    NSString *statusText;
    NSString *detailText;
    NSInteger severity;
    BOOL isDefault;
    BOOL isPDF;
    BOOL supportsDuplex;
    BOOL supportsColor;
}
+ (instancetype)pdfDestination;
- (id)initWithID:(NSString *)destID
            name:(NSString *)name
          status:(NSString *)status
          detail:(NSString *)detail
        severity:(NSInteger)sev
       isDefault:(BOOL)def
           isPDF:(BOOL)pdf
          duplex:(BOOL)duplex
           color:(BOOL)color;
- (NSString *)identifier;
- (NSString *)displayName;
- (NSString *)statusText;
- (NSString *)detailText;
- (NSInteger)severity;
- (BOOL)isDefault;
- (BOOL)isPDF;
- (BOOL)supportsDuplex;
- (BOOL)supportsColor;
@end

@interface LMPrintSettings : NSObject <NSCopying> {
    NSString *destinationID;
    NSString *paperID;
    BOOL landscape;
    LMPrintPageMode pageMode;
    NSString *rangeString;
    NSUInteger currentPage;
    NSInteger copies;
    BOOL collate;
    LMPrintDuplexMode duplex;
    BOOL monochrome;
    LMPrintScaleMode scaleMode;
    NSInteger scalePercent;
    NSInteger appOptionIndex;
}
- (NSString *)destinationID;
- (void)setDestinationID:(NSString *)value;
- (NSString *)paperID;
- (void)setPaperID:(NSString *)value;
- (BOOL)landscape;
- (void)setLandscape:(BOOL)value;
- (LMPrintPageMode)pageMode;
- (void)setPageMode:(LMPrintPageMode)value;
- (NSString *)rangeString;
- (void)setRangeString:(NSString *)value;
- (NSUInteger)currentPage;
- (void)setCurrentPage:(NSUInteger)value;
- (NSInteger)copies;
- (void)setCopies:(NSInteger)value;
- (BOOL)collate;
- (void)setCollate:(BOOL)value;
- (LMPrintDuplexMode)duplex;
- (void)setDuplex:(LMPrintDuplexMode)value;
- (BOOL)monochrome;
- (void)setMonochrome:(BOOL)value;
- (LMPrintScaleMode)scaleMode;
- (void)setScaleMode:(LMPrintScaleMode)value;
- (NSInteger)scalePercent;
- (void)setScalePercent:(NSInteger)value;
- (NSInteger)appOptionIndex;
- (void)setAppOptionIndex:(NSInteger)value;
- (NSSize)orientedPaperSize;
- (NSRect)printableRectWithMargin:(CGFloat)marginPoints;
@end

// Supply an immutable snapshot of the printable revision so edits or view
// switches after Ctrl+P cannot mutate queued pages.
@protocol LMPrintSource <NSObject>
- (NSString *)printJobTitle;
- (NSUInteger)printPageCountForSettings:(LMPrintSettings *)settings;
- (void)drawPrintPage:(NSUInteger)oneBasedPage inRect:(NSRect)paperRect settings:(LMPrintSettings *)settings;
@optional
- (NSUInteger)initialCurrentPage;
- (BOOL)defaultLandscape;
- (LMPrintScaleMode)defaultScaleMode;
- (NSString *)appOptionLabel;
- (NSArray *)appOptionChoices;
- (NSInteger)defaultAppOptionIndex;
- (NSData *)printPDFDataForPages:(NSArray *)oneBasedPages
                        settings:(LMPrintSettings *)settings
                           error:(NSString **)errorOut;
@end

@protocol LMTextPrintBlocks
- (void)drawBlocksInRect:(NSRect)rect container:(NSTextContainer *)container atPoint:(NSPoint)origin;
@end

// Reusable paginated text/attributed-text print source with optional running
// headers, line numbers, Markdown block decorations, and an alternate mode.
@interface LMTextPrintSource : NSObject <LMPrintSource> {
    NSString *jobTitle;
    NSString *subtitleText;
    NSAttributedString *primaryText;
    NSAttributedString *secondaryText;
    NSString *rawPlainText;
    NSFont *plainFont;
    NSString *optionLabel;
    NSArray *optionChoices;
    NSInteger defaultOption;
    BOOL lineNumbersMode;
    BOOL defaultLineNumbers;
    BOOL showHeader;
    // Cached pagination for O(1) preview drawing
    NSString *cachedSignature;
    NSTextStorage *cachedStorage;
    NSLayoutManager *cachedLayout;
    NSMutableArray *cachedContainers;
    NSRect cachedBodyRect;
    BOOL cachedShowLineNumbers;
    Class layoutManagerClass;
}
+ (instancetype)sourceWithTitle:(NSString *)title
                      plainText:(NSString *)text
                           font:(NSFont *)font
              lineNumbersOption:(BOOL)offerLineNumbers
             defaultLineNumbers:(BOOL)lineNumbersOn;
+ (instancetype)sourceWithTitle:(NSString *)title
                 attributedText:(NSAttributedString *)text
                       subtitle:(NSString *)subtitle;
- (void)setAlternateAttributedText:(NSAttributedString *)alternate
                       optionLabel:(NSString *)label
                      primaryTitle:(NSString *)firstChoice
                    alternateTitle:(NSString *)secondChoice
                      defaultIndex:(NSInteger)index;
- (void)setShowsRunningHeader:(BOOL)flag;
// The NSLayoutManager subclass an app lays out its text with, so paper matches
// the screen. One that implements LMTextPrintBlocks also draws behind the text.
- (void)setLayoutManagerClass:(Class)manager;
@end

// Reusable single-image print source supporting Fit to Page, Actual Size,
// custom scale, orientation and Black & White conversion.
@interface LMImagePrintSource : NSObject <LMPrintSource> {
    NSString *jobTitle;
    NSBitmapImageRep *bitmap;
    NSSize pointSize;
}
+ (instancetype)sourceWithTitle:(NSString *)title image:(NSImage *)image;
+ (instancetype)sourceWithTitle:(NSString *)title bitmap:(NSBitmapImageRep *)rep pointSize:(NSSize)pts;
@end

// Renders selected 1-based pages from any LMPrintSource into a multi-page
// vector PDF (%PDF-1.7).
NSData *LMRenderPrintPDFData(id<LMPrintSource> source, NSArray *oneBasedPages,
                             LMPrintSettings *settings, NSString **errorOut);

// Discovers CUPS destinations (plus Save as PDF). Honors LUMEN_PRINT_FIXTURE
// in headless tests and offline demos.
NSArray *LMPrintDiscoverDestinations(NSString **defaultIDOut, NSString **serviceNoteOut);

// Submits pre-rendered PDF bytes to a CUPS destination or fixture.
LMPrintOutcome LMPrintSubmitPDFData(NSData *pdfData, NSString *jobTitle,
                                    LMPrintDestination *destination,
                                    LMPrintSettings *settings,
                                    NSInteger *jobIDOut,
                                    NSString **messageOut);

// Non-shifting bottom-center confirmation toast (4s unpaused lifetime).
@interface LMPrintToast : NSView {
    NSString *messageText;
    NSString *actionTitle;
    LMBarButton *actionButton;
    id actionTarget;
    SEL actionSelector;
    LMSpring entrance;
    NSTimer *animTimer;
    NSTimer *holdTimer;
    NSTimeInterval remainingSeconds;
    NSTimeInterval lastTick;
    BOOL closing;
    BOOL hovered;
    NSTrackingRectTag trackingTag;
}
+ (instancetype)showInWindow:(NSWindow *)window
                     message:(NSString *)message
                 actionTitle:(NSString *)verb
                      target:(id)target
                      action:(SEL)selector;
- (void)dismissAnimated:(BOOL)animated;
@end

@class LMPrintSheet;
@protocol LMPrintSheetDelegate <NSObject>
@optional
- (void)printSheetDidFinish:(LMPrintSheet *)sheet
                    outcome:(LMPrintOutcome)outcome
                      jobID:(NSInteger)jobID
                destination:(NSString *)destinationName
                    pdfPath:(NSString *)savedPath;
@end

// Owner-bound Print sheet attached flush below the window header.
@interface LMPrintSheet : NSView <NSTextFieldDelegate> {
    id<LMPrintSource> source;
    id<LMPrintSheetDelegate> sheetDelegate;
    LMPrintSettings *settings;
    NSArray *destinations;
    NSArray *resolvedPages;
    NSString *rangeError;
    NSString *statusError;
    NSString *serviceNote;
    NSUInteger totalSourcePages;
    NSUInteger previewCursor;
    CGFloat headerInset;
    CGFloat textScale;
    BOOL touch;
    BOOL rtl;
    BOOL moreExpanded;
    BOOL uncertainAck;
    BOOL spooling;
    BOOL dismissed;
    BOOL hasCurrentPageChoice;

    NSView *panel;
    LMScrollView *controlsScroll;
    NSView *controlsDoc;
    NSView *previewCard;
    NSView *previewCanvas;

    NSTextField *headingLabel;
    NSTextField *summaryLabel;
    NSTextField *destLabel;
    NSPopUpButton *destChoice;
    NSTextField *destStatusLabel;

    NSTextField *pagesLabel;
    LMSegments *pagesSegments;
    NSTextField *rangeField;
    NSTextField *rangeErrorLabel;

    NSTextField *copiesLabel;
    LMBarButton *copiesMinusButton;
    NSTextField *copiesField;
    LMBarButton *copiesPlusButton;
    NSButton *collateCheck;

    NSTextField *layoutLabel;
    LMSegments *layoutSegments;

    LMBarButton *moreButton;
    NSTextField *paperLabel;
    NSPopUpButton *paperChoice;
    NSTextField *duplexLabel;
    NSPopUpButton *duplexChoice;
    NSTextField *colorLabel;
    LMSegments *colorSegments;
    NSTextField *scaleLabel;
    NSPopUpButton *scaleChoice;
    NSTextField *scaleField;
    NSTextField *appOptionLabel;
    NSPopUpButton *appOptionChoice;
    NSButton *appOptionCheck;

    LMBarButton *prevPageButton;
    NSTextField *pageReadoutLabel;
    LMBarButton *nextPageButton;

    LMLoadingIndicator *busyIndicator;
    NSTextField *errorBannerLabel;
    NSView *uncertainBox;
    NSTextField *uncertainHeading;
    NSTextField *uncertainBody;

    LMBarButton *printersButton;
    LMBarButton *resubmitButton;
    NSButton *cancelButton;
    NSButton *commitButton;

    NSView *previousFocus;
    NSRange previousSelection;
    NSButtonCell *previousDefault;
    NSString *previousKey;
    NSImage *departure;
    LMSpring travel;
    LMSpring scrim;
    LMSpring moreChevron;
    CGFloat departFrom;
    NSTimer *motionTimer;
    LMActivity *spoolActivity;
    NSUInteger discoveryGen;
}
+ (instancetype)presentIn:(NSWindow *)owner
                   header:(CGFloat)inset
                   source:(id<LMPrintSource>)printSource
                 delegate:(id<LMPrintSheetDelegate>)delegate;
+ (instancetype)activeIn:(NSWindow *)owner;
+ (BOOL)cancelActiveIn:(NSWindow *)owner;
- (void)setTextScale:(CGFloat)scale touch:(BOOL)coarse rightToLeft:(BOOL)rightToLeft;
- (LMPrintSettings *)settings;
- (NSArray *)destinations;
- (NSArray *)resolvedPages;
- (NSUInteger)totalSourcePages;
- (BOOL)isUncertainAcknowledgement;
- (NSString *)summaryString;
- (BOOL)savePDFToPath:(NSString *)destPath error:(NSString **)errorOut;
- (void)submitPrint:(id)sender;
- (void)cancel:(id)sender;
@end
