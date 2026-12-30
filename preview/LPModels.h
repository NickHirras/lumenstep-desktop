// SPDX-License-Identifier: GPL-2.0-or-later
// Lumen Preview — Document, PDF/Image rendering, PRICE-inspired adjustments,
// annotations, search, outline, and safe atomic export models.
#pragma once

#import <Foundation/Foundation.h>
#import <AppKit/AppKit.h>

typedef enum {
    LPDocumentKindNone = 0,
    LPDocumentKindPDF = 1,
    LPDocumentKindImage = 2
} LPDocumentKind;

typedef enum {
    LPToolSelect = 0,
    LPToolCrop = 1,
    LPToolHighlight = 2,
    LPToolRectangle = 3,
    LPToolEllipse = 4,
    LPToolArrow = 5,
    LPToolText = 6,
    LPToolNote = 7,
    LPToolFreehand = 8
} LPAnnotationTool;

typedef enum {
    LPExportFormatPDF = 0,
    LPExportFormatPNG = 1,
    LPExportFormatJPEG = 2,
    LPExportFormatTIFF = 3
} LPExportFormat;

typedef void (*LPExportProgressFn)(NSUInteger completed, NSUInteger total, void *context);

typedef struct {
    float brightness;  // -1.0 .. +1.0
    float contrast;    // -1.0 .. +1.0
    float saturation;  // -1.0 .. +1.0
    BOOL grayscale;
    BOOL invert;
} LPImageAdjustments;

static inline LPImageAdjustments LPDefaultAdjustments(void) {
    LPImageAdjustments adj;
    adj.brightness = 0.0f;
    adj.contrast = 0.0f;
    adj.saturation = 0.0f;
    adj.grayscale = NO;
    adj.invert = NO;
    return adj;
}

static inline BOOL LPAdjustmentsAreIdentity(LPImageAdjustments adj) {
    return fabsf(adj.brightness) < 0.001f &&
           fabsf(adj.contrast) < 0.001f &&
           fabsf(adj.saturation) < 0.001f &&
           !adj.grayscale && !adj.invert;
}

@interface LPAnnotation : NSObject <NSCopying> {
@public
    NSUInteger uid;
    LPAnnotationTool tool;
    NSUInteger pageIndex;
    NSRect rect;            // Unrotated source page/image coords (top-left origin)
    NSPoint startPoint;     // For arrow/line
    NSPoint endPoint;
    NSMutableArray *points; // NSValue(NSPoint) for freehand
    NSMutableArray *pressures; // 0…1 per sample, absent for older fixed-width marks
    NSString *text;         // For text box / sticky note
    int colorHex;
    CGFloat strokeWidth;
    CGFloat opacity;
    BOOL fromSourcePDF;
}
+ (LPAnnotation *)annotationWithTool:(LPAnnotationTool)tool page:(NSUInteger)page;
- (NSString *)toolDisplayName;
- (NSRect)boundingRect;
- (void)addInkPoint:(NSPoint)point pressure:(CGFloat)pressure;
- (NSBezierPath *)inkOutline;
- (BOOL)inkTouches:(NSPoint)point;
@end

@interface LPOutlineItem : NSObject {
@public
    NSString *title;
    NSUInteger pageIndex;
    NSUInteger depth;
}
@end

@interface LPSearchMatch : NSObject {
@public
    NSUInteger pageIndex;
    NSRect rect; // Unrotated source page coords (top-left origin)
    BOOL wholePage; // Found in recognized text, which has no position on the page
}
@end

@interface LPPageState : NSObject <NSCopying> {
@public
    NSInteger rotationDegrees; // 0, 90, 180, 270 clockwise
    BOOL flipHorizontal;
    BOOL flipVertical;
    BOOL hasCrop;
    NSRect cropRect;           // Unrotated source page/image coords (top-left origin)
    NSMutableArray *annotations;
}
@end

@class LPDrawer;

// Pages of a PDF being searched or read on a thread of their own. Everything
// here is for the main thread.
@class LPDocument;
@interface LPReading : NSObject {
    NSCondition *lock;
    LPDocument *copy;
    NSString *query;        // nil for the text itself
    NSUInteger at, end;     // the page being read, and the one after the last
    NSMutableArray *read;   // for each page since the last look: its matches, or its text
    double since;
    BOOL done, stopped;
    NSUInteger taken;
}
- (BOOL)waitFor:(NSTimeInterval)time;   // Whether it has read everything
- (NSArray *)take:(NSUInteger)most;     // What is new, page by page: matches, or text. 0 for all of it
- (NSUInteger)pagesTaken;               // The page after the last one taken
- (BOOL)isDone;                         // Everything has been read and taken
- (NSTimeInterval)timeOnPage;           // How long it has been at the page it is reading
- (void)stop;
@end

// A page has been drawn (`page`), or looked at for text (`looked`).
extern NSString * const LPDocumentDidDrawNotification;

// Immutable source-space glyph bounds, indexed by UTF-16 offset in text.
@interface LPPageText : NSObject {
@public
    NSString *text;
    NSData *bounds;
    NSSize sourceSize;
}
@end

@interface LPDocument : NSObject {
@private
    void *popplerDoc; // PopplerDocument *
    NSData *sourceData; // A PDF as it was read. Pages are drawn from here, never from the disk again.
    NSString *identityPath; // The file behind any links, as found when it was read.
    NSData *pixels;             // owns baseRGBA, and is shared with every copy
    unsigned char *baseRGBA;
    NSInteger baseWidth;
    NSInteger baseHeight;
    NSInteger baseBitsPerSample;
    NSInteger baseSamplesPerPixel;
    BOOL baseHasAlpha;
    NSString *baseColorSpace;
    CGFloat baseDPI;

    NSString *filePath;
    NSString *fileName;
    NSString *formatLabel;
    unsigned long long fileSizeBytes;
    NSDate *fileModifiedDate;
    LPDocumentKind kind;
    NSUInteger pageCount;

    // PDF metadata
    NSString *metaTitle;
    NSString *metaAuthor;
    NSString *metaSubject;
    NSString *metaKeywords;
    NSString *metaCreator;
    NSString *metaProducer;
    NSString *metaPDFVersion;
    NSString *metaCreationDate;
    NSString *metaModDate;
    BOOL isEncrypted;
    BOOL isLocked;

    NSMutableArray *pageStates; // LPPageState per page
    NSMutableArray *outlineItems; // LPOutlineItem
    LPImageAdjustments adjustments;
    BOOL dirty;

    // Render caches
    NSMutableDictionary *pageCache;
    NSMutableArray *pageCacheOrder;
    NSMutableDictionary *thumbCache;
    NSMutableDictionary *pageTextCache;
    NSMutableArray *pageTextOrder;
    LPDrawer *drawer;           // when pages are drawn away from the main thread
    NSMutableDictionary *drawings; // what was asked of it
    NSImage *standIn;
    NSUInteger standInPage;
    NSUInteger nextAnnotationUID;

    // Undo stack
    NSMutableArray *undoStack, *redoStack;
    NSUInteger revision, nextRevision, savedRevision;
    NSString *sourceVersion;
    NSData *lastSavedData;
    NSString *pdfPassword;

    // Text recognized on scanned pages, kept only while the document is open
    NSMutableDictionary *pagesWithText, *scannedPages, *recognizedText;
    LPReading *lastReading, *promptReading;
    NSString *promptText;
    NSUInteger promptPage;

    LPDocument *imageOwner;
    NSOperation *exportOperation;
    LPExportProgressFn exportProgressFn;
    void *exportProgressCtx;
}

+ (NSArray *)supportedFileExtensions;
+ (BOOL)isSupportedPath:(NSString *)path;
+ (LPExportFormat)exportFormatForPath:(NSString *)path fallback:(LPExportFormat)fallback;
+ (NSString *)humanReadableFileSize:(unsigned long long)bytes;
// "8.5 × 11.0 in" of a page, in cm where paper is A4, and pixels of a picture.
- (NSString *)sizeText:(NSSize)size;

+ (LPDocument *)lockedPDFDocumentWithFilePath:(NSString *)path;
+ (LPDocument *)documentWithData:(NSData *)data fileName:(NSString *)name error:(NSError **)outError;
- (id)initWithFilePath:(NSString *)path password:(NSString *)password error:(NSError **)outError;
// The same, read by another name: what LMHoldPlace holds, whatever has happened to its own name since.
- (id)initWithFilePath:(NSString *)path readAs:(NSString *)held password:(NSString *)password error:(NSError **)outError;
- (BOOL)ensurePopplerLoaded;
- (NSData *)originalFileData;
- (NSData *)lastSavedMilestoneData;
- (void)setLastSavedMilestoneData:(NSData *)data;
- (NSData *)serializedDocumentData:(NSError **)outError;
- (BOOL)replaceContentsWithDocument:(LPDocument *)replacement currentPage:(NSUInteger)focusPage;

- (LPDocumentKind)kind;
- (NSString *)filePath;
// The same file under another name is the same document. Found when the file
// was read, so comparing two documents never asks the disk.
- (NSString *)identityPath;
- (NSString *)fileName;
- (NSString *)formatLabel;
- (unsigned long long)fileSizeBytes;
- (NSDate *)fileModifiedDate;
- (NSUInteger)pageCount;
- (BOOL)isDirty;
- (BOOL)isLocked;

// Metadata getters
- (NSString *)metaTitle;
- (NSString *)metaAuthor;
- (NSString *)metaSubject;
- (NSString *)metaKeywords;
- (NSString *)metaCreator;
- (NSString *)metaProducer;
- (NSString *)metaPDFVersion;
- (NSString *)metaCreationDate;
- (NSString *)metaModDate;
- (BOOL)isEncrypted;
- (NSInteger)imageWidth;
- (NSInteger)imageHeight;
- (NSInteger)imageBitsPerSample;
- (NSString *)imageColorSpace;
- (CGFloat)imageDPI;
- (BOOL)imageHasAlpha;
- (NSArray *)outlineItems;
- (NSUInteger)internalLinkPageAtDisplayPoint:(NSPoint)point onPage:(NSUInteger)index;
- (NSUInteger)totalAnnotationCount;

// Page geometry & transforms
- (NSSize)sourceSizeForPage:(NSUInteger)pageIndex;
- (NSSize)displaySizeForPage:(NSUInteger)pageIndex;
- (LPPageState *)stateForPage:(NSUInteger)pageIndex;
- (NSPoint)sourcePointFromDisplayPoint:(NSPoint)pt onPage:(NSUInteger)pageIndex;
- (NSPoint)displayPointFromSourcePoint:(NSPoint)pt onPage:(NSUInteger)pageIndex;
- (NSRect)sourceRectFromDisplayRect:(NSRect)r onPage:(NSUInteger)pageIndex;
- (NSPoint)displayPointFromSourcePoint:(NSPoint)point onPage:(NSUInteger)pageIndex sourceSize:(NSSize)size;
- (NSRect)displayRectFromSourceRect:(NSRect)r onPage:(NSUInteger)pageIndex;

// Rendering
- (NSImage *)renderedPage:(NSUInteger)pageIndex scale:(CGFloat)scale;
- (NSImage *)thumbnailForPage:(NSUInteger)pageIndex maxDimension:(CGFloat)maxDim;
- (void)invalidateCachesForPage:(NSUInteger)pageIndex;
- (void)invalidateAllCaches;

// Page & image mutations (undoable)
- (void)rotatePage:(NSUInteger)pageIndex byDegrees:(NSInteger)delta;
- (void)flipPageHorizontal:(NSUInteger)pageIndex;
- (void)flipPageVertical:(NSUInteger)pageIndex;
- (void)applyCropDisplayRect:(NSRect)displayRect onPage:(NSUInteger)pageIndex;
- (void)resetCropOnPage:(NSUInteger)pageIndex;

// Image adjustments (PRICE-inspired)
- (LPImageAdjustments)imageAdjustments;
- (void)setImageAdjustments:(LPImageAdjustments)adj recordUndo:(BOOL)recordUndo;
- (void)resetImageAdjustments;

// Annotations
- (NSArray *)annotationsForPage:(NSUInteger)pageIndex;
- (LPAnnotation *)addAnnotation:(LPAnnotation *)annot;
- (NSArray *)addAnnotations:(NSArray *)annotations onPage:(NSUInteger)pageIndex;
- (BOOL)allowsPDFAnnotations;
- (BOOL)removeAnnotationWithUID:(NSUInteger)uid onPage:(NSUInteger)pageIndex;
- (void)clearUserAnnotationsOnPage:(NSUInteger)pageIndex;

// Undo
- (BOOL)canUndo;
- (BOOL)undo;
- (BOOL)canRedo;
- (BOOL)redo;
- (NSUInteger)revision;
- (NSUInteger)historyPage:(BOOL)forward;
- (void)refreshDirtyState;
- (void)markSaved:(NSUInteger)value;
- (NSDictionary *)draft;
- (BOOL)restoreDraft:(NSDictionary *)draft;
- (NSString *)draftName;
- (LPDocument *)exportSnapshot;
- (BOOL)writeCopy:(NSString *)path format:(LPExportFormat)format page:(NSUInteger)page
       operation:(NSOperation *)operation expected:(NSString *)version error:(NSError **)error;
- (BOOL)writeCopy:(NSString *)path format:(LPExportFormat)format page:(NSUInteger)page
       operation:(NSOperation *)operation expected:(NSString *)version
        progress:(LPExportProgressFn)progressFn context:(void *)progressCtx error:(NSError **)error;

// PDF Text & Search
- (NSArray *)searchText:(NSString *)query; // NSArray of LPSearchMatch
- (NSArray *)searchText:(NSString *)query onPage:(NSUInteger)pageIndex;
- (NSArray *)recognizedMatchesFor:(NSString *)query onPage:(NSUInteger)pageIndex;
- (NSString *)textForPage:(NSUInteger)pageIndex;

// Scanned pages. The answers are cached and always NO for images and locked PDFs.
- (BOOL)hasEmbeddedTextOnPage:(NSUInteger)pageIndex;
- (BOOL)isScannedPage:(NSUInteger)pageIndex; // Shows something but has no selectable text
// Nil until the page is recognized, empty when no text was found. Never an edit to the file.
- (NSString *)recognizedTextForPage:(NSUInteger)pageIndex;
- (void)setRecognizedText:(NSString *)text forPage:(NSUInteger)pageIndex;
- (NSString *)readableTextForPage:(NSUInteger)pageIndex; // Selectable text, or else recognized text
- (NSString *)password;       // For the recognizer's standard input only
- (BOOL)sourceHasChanged;

// Safe atomic Save As / Export
- (BOOL)saveAsPDFToPath:(NSString *)destPath error:(NSError **)outError;
- (BOOL)exportPage:(NSUInteger)pageIndex
       toImagePath:(NSString *)destPath
            format:(LPExportFormat)format
           quality:(float)quality
             error:(NSError **)outError;
- (BOOL)exportToPath:(NSString *)destPath
              format:(LPExportFormat)format
         currentPage:(NSUInteger)pageIndex
             quality:(float)quality
               error:(NSError **)outError;

// Print preview & vector PDF spooling on an exportSnapshot
- (void)drawPrintPage:(NSUInteger)pageIndex
               inRect:(NSRect)printableRect
          scaleFactor:(CGFloat)scaleFactor
       fitToPrintable:(BOOL)fitToPrintable
   includeAnnotations:(BOOL)includeAnnotations
           monochrome:(BOOL)monochrome;
- (NSData *)printPDFDataForPages:(NSArray *)oneBasedPages
                       paperSize:(NSSize)paperSize
                   printableRect:(NSRect)printableRect
                     scaleFactor:(CGFloat)scaleFactor
                  fitToPrintable:(BOOL)fitToPrintable
              includeAnnotations:(BOOL)includeAnnotations
                      monochrome:(BOOL)monochrome
                           error:(NSString **)outError;
@end

@interface LPDocument (Drawing)
// With this on, a page that takes a moment is drawn away from the main thread.
// What is asked for returns what there is to show meanwhile, or nil, and
// LPDocumentDidDrawNotification says when to ask again.
- (void)setDrawsLater:(BOOL)later;
- (LPPageText *)pageTextForPage:(NSUInteger)page request:(BOOL)request;
- (NSTimeInterval)waitForPage:(NSUInteger)pageIndex;   // How long it has been drawn, or 0
- (BOOL)pageCannotBeDrawn:(NSUInteger)pageIndex;
@end

@interface LPDocument (Reading)
// Searches the pages for `query`, or reads their text without one. nil when
// this cannot be done now.
- (LPReading *)readPages:(NSRange)pages find:(NSString *)query;
- (NSString *)promptTextForPage:(NSUInteger)page;
- (void)stopReading;
@end

// Safe atomic file helper exposed for unit testing as well
BOOL LPValidateSafeOutputPath(NSString *destPath, NSError **outError);
BOOL LPWriteDataAtomically(NSData *data, NSString *destPath, NSError **outError);

NSString *LPFileVersion(NSString *path);

// Saves a private Markdown draft for Editor under a new name and returns its path.
NSString *LPWriteRecognizedTextDraft(NSString *document, NSUInteger page, NSString *text, NSString **reason);
