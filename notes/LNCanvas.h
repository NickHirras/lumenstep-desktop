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
    NSNumber *setting = [stroke objectForKey:@"smoothing"];
    LMInkSmoothing smoothing = [setting isKindOfClass:[NSNumber class]] ? [setting integerValue] : LMInkBalanced;
    NSUInteger count = [points count];
    LMInkSample *samples = calloc(count, sizeof(*samples));
    NSPoint *tilts = (pencil || fountain) ? calloc(count, sizeof(*tilts)) : NULL;
    if (!samples || ((pencil || fountain) && !tilts)) { free(samples); free(tilts); return nil; }
    NSUInteger i = 0;
    for (NSArray *p in points) {
        samples[i].point = NSMakePoint([[p objectAtIndex:0] doubleValue], [[p objectAtIndex:1] doubleValue]);
        samples[i].pressure = fixed || [p count] < 3 ? 1 : [[p objectAtIndex:2] doubleValue];
        if (tilts && [p count] == 5)
            tilts[i] = NSMakePoint([[p objectAtIndex:3] doubleValue], [[p objectAtIndex:4] doubleValue]);
        ++i;
    }
    NSBezierPath *grain = pencil ? [NSBezierPath bezierPath] : nil;
    NSBezierPath *outline = LMInkStyledOutline(samples, count, width, tilts, grain, fountain, smoothing);
    free(samples); free(tilts);
    return [NSArray arrayWithObjects:outline, grain, nil];
}

@class LNCanvas;
@protocol LNCanvasDelegate <NSObject>
- (void)canvas:(LNCanvas *)canvas replaceObjects:(NSArray *)objects;
@optional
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
    NSArray *objects;
    NSMutableData *frames;
    NSMutableSet *selection;
    NSString *focusID, *paper, *tool, *inkColor;
    CGFloat zoom, inkWidth;
    NSPoint origin, savedOrigin;
    CGFloat savedZoom;
    BOOL savedFitting, reviewingBounds, newDraft;
    BOOL fitting, fingerDrawing, penNear, penDown, penSelect, penErase, fingerGesture;
    BOOL drawingExcerpt, possibleTap;
    NSPoint touchStart;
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
    NSTextView *editor;
    NSDictionary *editing;
}
- (void)setDelegate:(id)owner;
- (void)showObjects:(NSArray *)values paper:(NSString *)style;
- (NSArray *)sizedAdditions:(NSArray *)entries;
- (void)showProposedObjects:(NSArray *)proposed;
- (void)showProposalBounds;
- (void)reviewNewDraft:(BOOL)flag;
- (void)selectIDs:(NSArray *)keys;
- (NSString *)tool;
- (void)setTool:(NSString *)name;
- (void)setInkWidth:(CGFloat)width;
- (void)setInkColor:(NSString *)hex;
- (void)setSmoothing:(NSInteger)level;
- (NSInteger)smoothing;
- (void)setOption:(NSString *)option enabled:(BOOL)enabled;
- (BOOL)optionEnabled:(NSString *)option;
- (void)arrangeSelection:(NSString *)command;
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
