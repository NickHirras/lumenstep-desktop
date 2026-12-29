// SPDX-License-Identifier: GPL-2.0-or-later
#pragma once
#import <AppKit/AppKit.h>
#import "../kit/LumenAccessibleCollection.h"
#import "../kit/LumenInk.h"

static const CGFloat LNPencilBaseOpacity = .42;
static const CGFloat LNPencilGrainOpacity = .72;

// Both the live canvas and the headless exporter decode the same non-destructive
// [x, y, pressure, optional tiltX, tiltY] samples. Older x/y pairs remain valid.
static inline NSArray *LNInkLayers(NSDictionary *stroke, CGFloat width) {
    NSArray *points = [stroke objectForKey:@"points"];
    NSString *brush = [stroke objectForKey:@"brush"];
    BOOL pencil = [brush isEqual:@"pencil"], fixed = [brush isEqual:@"fineliner"];
    BOOL fountain = [brush isEqual:@"fountain"];
    BOOL wash = [brush isEqual:@"brush"];
    NSNumber *angle = fountain ? [stroke objectForKey:@"nibAngle"] : nil;
    // Rotate the input into the kit's upright nib frame, then rotate the
    // finished outline back. Never alter the stored samples or device tilt.
    NSAffineTransform *rotation = nil;
    if (angle) {
        rotation = [NSAffineTransform transform];
        LMInkNib upright = LMInkFountainNib(NSZeroPoint);
        [rotation rotateByRadians:atan2(upright.major.y,upright.major.x)-[angle doubleValue]*M_PI/180.];
    }
    NSNumber *setting = [stroke objectForKey:@"smoothing"];
    LMInkSmoothing smoothing = [setting isKindOfClass:[NSNumber class]] ? [setting integerValue] : LMInkBalanced;
    NSUInteger count = [points count];
    BOOL useTilt = pencil || (fountain && !angle);
    LMInkSample *samples = calloc(count+(wash ? 2 : 0), sizeof(*samples));
    NSPoint *tilts = useTilt ? calloc(count, sizeof(*tilts)) : NULL;
    if (!samples || (useTilt && !tilts)) { free(samples); free(tilts); return nil; }
    NSUInteger i = 0;
    for (NSArray *p in points) {
        samples[i].point = NSMakePoint([[p objectAtIndex:0] doubleValue], [[p objectAtIndex:1] doubleValue]);
        samples[i].pressure = fixed || [p count] < 3 ? 1 : [[p objectAtIndex:2] doubleValue];
        if (rotation) samples[i].point = [rotation transformPoint:samples[i].point];
        if (wash) {
            CGFloat force = MIN(1,MAX(0,samples[i].pressure));
            samples[i].pressure = force*force;
        }
        if (tilts && [p count] == 5)
            tilts[i] = NSMakePoint([[p objectAtIndex:3] doubleValue], [[p objectAtIndex:4] doubleValue]);
        ++i;
    }
    if (wash && count>1) {
        LMInkNib *spare = calloc(count+2,sizeof(*spare));
        if (spare) count = LMInkTaper(samples,spare,count,width);
        free(spare);
    }
    NSBezierPath *grain = pencil ? [NSBezierPath bezierPath] : nil;
    NSBezierPath *outline = LMInkStyledOutline(samples, count, width, tilts, grain, fountain, smoothing);
    if (rotation) { [rotation invert]; [outline transformUsingAffineTransform:rotation]; }
    free(samples); free(tilts);
    return [NSArray arrayWithObjects:outline, grain, nil];
}

@class LNCanvas, LMBarButton;
@protocol LNCanvasDelegate <NSObject>
- (void)canvas:(LNCanvas *)canvas replaceObjects:(NSArray *)objects;
@optional
- (void)showPenMenuAt:(NSPoint)canvasPoint;
- (void)undo:(id)sender;
- (void)redo:(id)sender;
- (NSDictionary *)previewForCard:(NSDictionary *)card;
- (void)openCanvasItem:(NSDictionary *)item label:(NSString *)label;
- (BOOL)captureDrops:(NSArray *)requests;
- (NSMenu *)selectionMenu;
- (void)canvasSelectionChanged:(LNCanvas *)canvas;
@end

// Document coordinates are in logical points, positive down. A gesture previews
// privately until it publishes one immutable replacement to the document owner.
@interface LNCanvas : NSView <LMAccessibleCollection> {
    id delegate;
    NSMutableDictionary *artboard;
    NSArray *objects;
    NSUInteger layerInsertion;
    NSMutableData *frames;
    NSMutableSet *selection;
    NSString *focusID, *paper, *tool, *inkColor;
    CGFloat zoom, inkWidth;
    NSPoint origin, savedOrigin;
    CGFloat savedZoom;
    CGFloat pinchZoom, pinchFloor;
    NSPoint pinchOrigin, pinchTarget;
    BOOL pinching, pinchFitting, pinchReviewing;
    NSUInteger minimumPages, occupiedPages, fittedPage;
    BOOL savedFitting, reviewingBounds, newDraft;
    BOOL fitting, fingerDrawing, penNear, penDown, penSelect, penErase, fingerGesture;
    BOOL penInverted;
    NSPoint penWindowPoint;
    NSRect paintedPenCursor;
    BOOL drawingExcerpt, possibleTap, deferredFinger;
    BOOL chord, tapReleased, writingZoom, inStrip, linedStroke;
    NSUInteger peakTouches;
    NSTimeInterval touchBegan;
    NSPoint penMenuPoint, writingAnchor;
    LMBarButton *nextLineButton, *finishWritingButton;
    CGFloat writingMargin, nibAngle, rulerAngle;
    NSTimer *penMenuTimer;
    NSPoint touchStart;
    BOOL readOnly, annotationsHidden;
    NSMutableDictionary *touches;
    NSCache *paths, *images;
    NSImage *overview;
    NSRect overviewBounds;
    CGFloat overviewScale;
    NSRange overviewRange;
    unsigned overviewInk;
    NSInteger smoothing;
    BOOL hold, scratch, circle, snap, circled;
    NSPoint holdPoint, guides;
    NSData *snapTargets;
    NSRect pressBounds;
    NSDictionary *heldShape;
    NSTimer *holdTimer;
    NSString *gesture;
    NSPoint start, last, penTilt;
    NSMutableArray *samples;
    NSMutableDictionary *draft;
    NSMutableSet *erased;
    NSArray *preview, *proposals;
    NSSet *previewIDs;
    NSTextView *editor;
    NSDictionary *editing;
}
- (void)setReadOnly:(BOOL)flag;
- (BOOL)annotationsHidden;
- (void)setAnnotationsHidden:(BOOL)flag;
- (NSPoint)paperPoint:(NSPoint)point;
- (void)setDelegate:(id)owner;
- (BOOL)navigationInteractionActive;
- (void)setLayers:(NSArray *)layers active:(NSString *)key;
- (void)showObjects:(NSArray *)values paper:(NSString *)style;
- (void)setMinimumPages:(NSUInteger)minimum;
- (NSUInteger)pageCount;
- (NSUInteger)currentPage;
- (void)goToPage:(NSUInteger)page;
- (void)fitPage:(id)sender;
- (NSArray *)sizedAdditions:(NSArray *)entries;
- (void)showProposedObjects:(NSArray *)proposed;
- (void)showProposalBounds;
- (void)reviewNewDraft:(BOOL)flag;
- (void)selectIDs:(NSArray *)keys;
- (NSString *)tool;
- (void)setTool:(NSString *)name;
- (void)setInkWidth:(CGFloat)width;
- (void)setNibAngle:(CGFloat)degrees;
- (CGFloat)nibAngle;
- (void)setRulerAngle:(CGFloat)degrees;
- (CGFloat)rulerAngle;
- (void)toggleWritingZoom:(id)sender;
- (BOOL)isWritingZoom;
- (void)advanceWritingLine:(id)sender;
- (void)drawPenGuides;
- (void)arrangePenGuides;
- (void)setInkColor:(NSString *)hex;
- (void)setSmoothing:(NSInteger)level;
- (NSInteger)smoothing;
- (void)setOption:(NSString *)option enabled:(BOOL)enabled;
- (BOOL)optionEnabled:(NSString *)option;
- (void)arrangeSelection:(NSString *)command;
- (NSRect)selectionBounds;
- (void)positionSelection:(NSRect)rect;
- (BOOL)canGroupSelection;
- (BOOL)canUngroupSelection;
- (void)groupSelection:(BOOL)group;
- (void)insertStencil:(NSString *)name;
- (BOOL)visitHeadingForward:(BOOL)forward;
- (void)zoomToSelection:(id)sender;
- (NSDictionary *)viewport;
- (void)restoreViewport:(NSDictionary *)position;
- (BOOL)canRestoreInk;
- (void)restoreInk:(id)sender;
- (void)setFingerDrawing:(BOOL)enabled;
- (NSArray *)selectedIDs;
- (void)finishEditing;
- (NSRect)visiblePaperRect;
- (void)resetViewport;
- (void)zoomIn:(id)sender;
- (void)zoomOut:(id)sender;
- (void)revealContents;
- (void)zoomToFit:(id)sender;
- (void)actualSize:(id)sender;
- (void)refineSelection:(id)sender;
- (void)selectAll:(id)sender;
- (void)copy:(id)sender;
- (void)cut:(id)sender;
- (void)paste:(id)sender;
- (void)delete:(id)sender;
@end
