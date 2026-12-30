// SPDX-License-Identifier: GPL-2.0-or-later
#import "../kit/LumenNavigation.h"
#import "LNCanvas.h"
#import "LNKnowledge.h"
#import "LNLibrary.h"
#import "../kit/LumenIcons.h"
#import "../kit/LumenBar.h"
#import "../kit/LumenLayout.h"
#import "LNGeometry.h"
#import "LNPages.h"
#import "LNExport.h"
#import "LNDiagram.h"
#import "LNDrop.h"
#import "../kit/LumenClipboard.h"
#include <arpa/inet.h>
#import "../kit/LumenKit.h"
#import "../kit/LumenScroll.h"
#import "../kit/LumenInk.h"
#import "LNArrange.h"
#import "LNGestures.h"
#import "LNStencils.h"

static NSPoint LNPoint(NSArray *point) {
    return NSMakePoint([[point objectAtIndex:0] doubleValue], [[point objectAtIndex:1] doubleValue]);
}
static NSArray *LNSample(NSPoint p, CGFloat pressure) {
    return [NSArray arrayWithObjects:[NSNumber numberWithDouble:p.x], [NSNumber numberWithDouble:p.y],
        [NSNumber numberWithDouble:pressure], nil];
}
static CGFloat LNPressure(NSArray *point) {
    return [point count] > 2 ? [[point objectAtIndex:2] doubleValue] : 1;
}
static NSMutableDictionary *LNObject(NSString *type, NSRect rect) {
    NSMutableDictionary *o = [NSMutableDictionary dictionaryWithObjectsAndKeys:
        [[NSUUID UUID] UUIDString], @"id", type, @"type", nil];
    LNSetFrame(o, rect);
    return o;
}
static NSComparisonResult LNReadingOrder(id a, id b, void *context) {
    NSRect first = LNFrame(a), second = LNFrame(b);
    if (NSMinY(first) != NSMinY(second)) return NSMinY(first)<NSMinY(second) ? NSOrderedAscending : NSOrderedDescending;
    if (NSMinX(first) != NSMinX(second)) return NSMinX(first)<NSMinX(second) ? NSOrderedAscending : NSOrderedDescending;
    return [LNKey(a) compare:LNKey(b)];
}
static BOOL LNText(NSDictionary *o) {
    return [LNKind(o) isEqual:@"text"] || [LNKind(o) isEqual:@"check"];
}
static NSSize LNTextSize(NSString *text, CGFloat width, BOOL checklist) {
    CGFloat inset = checklist ? LMSizeChoiceMark+LMSpace2 : 0;
    NSDictionary *attrs = [NSDictionary dictionaryWithObject:LMFont(LMTypeBodySize, NO) forKey:NSFontAttributeName];
    NSRect measured = [text boundingRectWithSize:NSMakeSize(MAX(1,width-inset),1e6)
                        options:NSStringDrawingUsesLineFragmentOrigin attributes:attrs];
    if (NSHeight(measured) <= LMSpace6)
        width = MIN(width,MAX(LMSizeTarget,inset+ceil(NSWidth(measured))+LMSpace1));
    return NSMakeSize(width,MAX(LMSpace6,ceil(NSHeight(measured))+LMSpace1));
}

static CGFloat LNMaxWidth(NSDictionary *o) {
    return LNValue(o,@"width") * ([[o objectForKey:@"brush"] isEqual:@"pencil"] ? 2.5 : 1);
}

static BOOL LNBrushTool(NSString *mode) {
    return [mode isEqual:@"fineliner"] || [mode isEqual:@"pencil"] ||
           [mode isEqual:@"fountain"] || [mode isEqual:@"brush"];
}
static BOOL LNMarkingTool(NSString *mode) {
    return [mode isEqual:@"pen"] || [mode isEqual:@"highlighter"] || LNBrushTool(mode);
}
static CGFloat LNStrokeWidth(NSString *mode, CGFloat width) {
    if ([mode isEqual:@"highlighter"]) return MAX(12,width*5);
    return [mode isEqual:@"brush"] ? width*2 : width;
}

// Ink bounds reject most objects cheaply. Do not erase a whole word just
// because a finger entered the whitespace between two strokes.
static BOOL LNHit(NSDictionary *o, NSPoint p, CGFloat tolerance) {
    if (LNShape(o) || LNConnector(o)) return LNDiagramHit(o,p,tolerance);
    CGFloat reach = tolerance + LNMaxWidth(o)/2;
    NSRect rect = LNFrame(o);
    if (!NSPointInRect(p, NSInsetRect(rect, -reach, -reach))) return NO;
    if ([LNKind(o) isEqual:@"ink"]) {
        NSPoint a = NSZeroPoint;
        BOOL first = YES;
        for (NSArray *value in [o objectForKey:@"points"]) {
            NSPoint b = LNPoint(value);
            if (LMInkDistanceToSegment(p, first ? b : a, b) <= reach) return YES;
            a = b;
            first = NO;
        }
        return NO;
    }
    return YES;
}

static NSDictionary *LNShapeAt(NSArray *list, NSPoint p, CGFloat tolerance) {
    for (NSDictionary *o in [list reverseObjectEnumerator])
        if (LNShape(o) && NSPointInRect(p,NSInsetRect(LNFrame(o),-tolerance,-tolerance))
            && LNHit(o,p,tolerance)) return o;
    return nil;
}

static BOOL LNResizable(NSDictionary *o) {
    return LNShape(o) || [LNKind(o) isEqual:@"image"] || [LNKind(o) isEqual:@"reference"] || [LNKind(o) isEqual:@"ink"];
}

static NSRect LNSelectionBounds(NSArray *list, NSSet *keys) {
    NSRect box = NSZeroRect;
    for (NSDictionary *o in list)
        if ([keys containsObject:LNKey(o)]) box = NSUnionRect(box,LNFrame(o));
    return box;
}

static NSPoint LNHandle(NSRect rect, CGFloat zoom) {
    return NSMakePoint(NSMaxX(rect)+LMSpace1/zoom,NSMaxY(rect)+LMSpace1/zoom);
}

static NSArray *LNResize(NSArray *list, NSSet *keys, NSRect rect, CGFloat dx, CGFloat dy) {
    if (NSIsEmptyRect(rect)) return list;
    CGFloat w = NSWidth(rect), h = NSHeight(rect);
    NSRect to = rect;
    to.size = NSMakeSize(MAX(1,w+dx),MAX(1,h+dy));
    // Preserve proportions for handwriting, pictures and live previews.
    for (NSDictionary *o in list) if ([keys containsObject:LNKey(o)] &&
            ([LNKind(o) isEqual:@"image"] || [LNKind(o) isEqual:@"reference"] || [LNKind(o) isEqual:@"ink"])) {
        CGFloat factor = MAX(.01,1+(dx*w+dy*h)/(w*w+h*h));
        to.size = NSMakeSize(factor*w,factor*h);
        break;
    }
    return LNScaleSelection(list,keys,rect,to);
}

static NSArray *LNTranslate(NSArray *list, NSSet *keys, CGFloat dx, CGFloat dy) {
    NSRect source = NSMakeRect(0,0,1,1);
    return LNScaleSelection(list,keys,source,NSOffsetRect(source,dx,dy));
}

@interface NSView (LNCanvasOcclusion)
- (CGFloat)canvasBottomInset;
@end

@interface LNCanvas (Rendering)
- (void)cancelGesture;
- (void)drawObject:(NSDictionary *)item proposed:(BOOL)proposed;
- (void)drawObject:(NSDictionary *)item proposed:(BOOL)proposed opacity:(CGFloat)alpha;
- (void)drawStackInRegion:(NSRect)region useOverview:(BOOL)useOverview;
- (void)endWritingZoom;
- (void)lumenTouchCancelled;
- (void)refreshPenCursor;
- (NSRect)penCursorDrawing:(BOOL)draw;
@end

@interface LNCanvasTextEditor : NSTextView
@end

@implementation LNCanvasTextEditor
- (int)lumenTextInputHints { return LMInputAutoCapitalization | LMInputMultiline; }
@end

@implementation LNCanvas
- (id)initWithFrame:(NSRect)frame {
    if ((self = [super initWithFrame:frame])) {
        [self registerForDraggedTypes:LNDropTypes()];
        artboard = [NSMutableDictionary new];
        objects = [NSArray new];
        frames = [NSMutableData new];
        selection = [NSMutableSet new];
        touches = [NSMutableDictionary new];
        paths = [NSCache new];
        images = [NSCache new];
        [paths setTotalCostLimit:160000];
        [images setTotalCostLimit:24*1024*1024];
        zoom = 1;
        inkWidth = 2.5;
        nibAngle = rulerAngle = -1;
        smoothing = 1;
        guides = NSMakePoint(NAN,NAN);
        tool = @"pen";
        paper = @"plain";
    }
    return self;
}

- (void)dealloc {
    [editor setDelegate:nil];
    [artboard release];
    [editor release]; [editing release]; [objects release]; [frames release]; [paper release];
    [tool release]; [inkColor release]; [selection release]; [focusID release];
    [touches release]; [paths release]; [images release]; [overview release]; [gesture release];
    [samples release]; [draft release]; [erased release]; [preview release]; [proposals release]; [previewIDs release];
    [heldShape release]; [snapTargets release];
    [super dealloc];
}

- (BOOL)isFlipped { return YES; }
- (BOOL)isOpaque { return YES; }
- (BOOL)acceptsFirstResponder { return YES; }
- (BOOL)acceptsFirstMouse:(NSEvent *)event { return YES; }
- (BOOL)navigationInteractionActive {
    return penDown || fingerGesture || pinching || gesture || writingZoom;
}
- (BOOL)lumenAllowsNavigationSwipeAt:(NSPoint)point { return NO; }
- (void)setDelegate:(id)owner { delegate = owner; }
- (void)setReadOnly:(BOOL)flag {
    if (flag == readOnly) return;
    [self finishEditing];
    [self cancelGesture];
    readOnly = flag;
    if ([selection count]) [self selectIDs:[self selectedIDs]];
}
- (BOOL)annotationsHidden { return annotationsHidden; }
- (void)setAnnotationsHidden:(BOOL)flag {
    if (flag==annotationsHidden) return;
    [self endWritingZoom];
    [self lumenTouchCancelled];
    [self finishEditing];
    [self cancelGesture];
    annotationsHidden=flag;
    [self selectIDs:nil];
    [self setNeedsDisplay:YES];
}

- (void)cancelGesture {
    inStrip = linedStroke = NO;
    [snapTargets release]; snapTargets = nil;
    [holdTimer invalidate]; holdTimer = nil;
    [heldShape release]; heldShape = nil;
    guides = NSMakePoint(NAN,NAN);
    [gesture release]; gesture = nil;
    [preview release]; preview = nil;
    [samples release]; samples = nil;
    [draft release]; draft = nil;
    [erased release]; erased = nil;
    [self setNeedsDisplay:YES];
}

- (NSString *)tool { return tool; }
- (void)setTool:(NSString *)name {
    [self finishEditing];
    [self cancelGesture];
    NSString *copy = [name copy];
    [tool release]; tool = copy; circled = NO;
}
- (void)setInkWidth:(CGFloat)width {
    inkWidth = MAX(.5, MIN(32, width));
    [self refreshPenCursor];
}
- (void)setInkColor:(NSString *)hex {
    NSString *copy = [hex copy];
    [inkColor release]; inkColor = copy;
    [self refreshPenCursor];
}
- (void)setSmoothing:(NSInteger)level { smoothing = MAX(0,MIN(2,level)); }
- (NSInteger)smoothing { return smoothing; }
- (BOOL)optionEnabled:(NSString *)option {
    if ([option isEqual:@"hold"]) return hold;
    if ([option isEqual:@"scratch"]) return scratch;
    if ([option isEqual:@"circle"]) return circle;
    return [option isEqual:@"snap"] && snap;
}
- (void)setOption:(NSString *)option enabled:(BOOL)enabled {
    if ([option isEqual:@"hold"]) hold = enabled;
    if ([option isEqual:@"scratch"]) scratch = enabled;
    if ([option isEqual:@"circle"]) circle = enabled;
    if ([option isEqual:@"snap"]) snap = enabled;
}
- (void)setFingerDrawing:(BOOL)enabled { fingerDrawing = enabled; }
- (NSMutableSet *)expandedSelection:(NSSet *)keys {
    NSMutableSet *found = [NSMutableSet set], *groups = [NSMutableSet set];
    if (annotationsHidden || ![keys count]) return found;
    for (NSDictionary *item in objects) {
        if (![keys containsObject:LNKey(item)] || (!readOnly && LNArtworkLocked(artboard,item))) continue;
        [found addObject:LNKey(item)];
        if (LNOuterGroup(item)) [groups addObject:LNOuterGroup(item)];
    }
    if ([groups count]) for (NSDictionary *item in objects) {
        if (LNOuterGroup(item) && [groups containsObject:LNOuterGroup(item)] &&
            (readOnly || !LNArtworkLocked(artboard,item))) [found addObject:LNKey(item)];
    }
    return found;
}
- (NSArray *)selectedIDs {
    if (![selection count]) return [NSArray array];
    NSMutableArray *keys = [NSMutableArray array];
    for (NSDictionary *o in objects)
        if ([selection containsObject:LNKey(o)]) [keys addObject:LNKey(o)];
    return keys;
}
- (void)selectIDs:(NSArray *)keys {
    circled = NO;
    if ([keys count]) [selection setSet:[self expandedSelection:[NSSet setWithArray:keys]]];
    else [selection removeAllObjects];
    [focusID release]; focusID = [[[self selectedIDs] lastObject] copy];
    [self setNeedsDisplay:YES];
    if ([delegate respondsToSelector:@selector(canvasSelectionChanged:)])
        [delegate canvasSelectionChanged:self];
    LMAccessibilityCollectionDidChange(self);
}

// Cull offscreen objects and reject hit tests without parsing dictionaries
// in the input loop. Reuse the rectangles of unchanged objects after an edit.
- (void)replaceSnapshot:(NSArray *)values {
    // Keep the entire document for publishing, but use the same visible
    // stack for drawing, selection, hit tests, zoom and accessibility.
    [artboard setObject:([[values copy] autorelease] ?: [NSArray array]) forKey:@"objects"];
    NSArray *copy = [LNArtworkStack(artboard,&layerInsertion) copy];
    NSUInteger count = [copy count], previous = [objects count];
    BOOL invalidate = count < NSMaxRange(overviewRange);
    BOOL book = LNNotebook(paper);
    BOOL recount = book && (!occupiedPages || count<previous);
    [frames setLength:count*sizeof(NSRect)];
    NSRect *rects = [frames mutableBytes];
    for (NSUInteger i = 0; i < count; i++) {
        NSDictionary *o = [copy objectAtIndex:i];
        if (i < previous && [objects objectAtIndex:i] == o) continue;
        if (NSLocationInRange(i,overviewRange)) invalidate = YES;
        CGFloat size = LNMaxWidth(o)/2;
        if ([LNKind(o) isEqual:@"arrow"]) size += LMSpace3+LNValue(o,@"width");
        NSRect frame = LNFrame(o);
        rects[i] = NSInsetRect(frame,-size,-size);
        // Appending a stroke only needs its own bounds. Moving or
        // removing a previous mark might shorten the notebook.
        if (book && i<previous) recount = YES;
        if (book && !recount) {
            NSUInteger page = LNPageAtY(NSMaxY(frame));
            if (page>occupiedPages) occupiedPages = page;
        }
    }
    if (invalidate) { [overview release]; overview = nil; overviewRange = NSMakeRange(0,0); }
    if (recount || (book && count<[values count])) occupiedPages = LNPageCount(values,1);
    if (!book) occupiedPages = 0;
    [objects release]; objects = copy;
}
- (void)setLayers:(NSArray *)layers active:(NSString *)key {
    layers = layers ?: [NSArray array];
    key = key ?: @"base";
    if ([[artboard objectForKey:@"layers"] isEqual:layers] && [[artboard objectForKey:@"activeLayer"] isEqual:key]) return;
    [self finishEditing];
    [self cancelGesture];
    [artboard setObject:[[layers copy] autorelease] forKey:@"layers"];
    [artboard setObject:key forKey:@"activeLayer"];
    [overview release]; overview = nil; overviewRange = NSMakeRange(0,0);
    [self replaceSnapshot:[artboard objectForKey:@"objects"]];
    [self selectIDs:[self selectedIDs]];
    if (fitting) [self zoomToFit:nil];
}
- (BOOL)canAddArtwork {
    NSDictionary *layer = LNLayerForID(artboard,[artboard objectForKey:@"activeLayer"]);
    return !readOnly && !annotationsHidden && !newDraft && LNWritableLayer(layer);
}
- (void)assignLayer:(NSMutableDictionary *)item {
    NSString *key = [artboard objectForKey:@"activeLayer"];
    if (key && ![key isEqual:@"base"]) [item setObject:key forKey:@"layer"];
    else [item removeObjectForKey:@"layer"];
}
- (void)showObjects:(NSArray *)values paper:(NSString *)style {
    if ([paper isEqual:style] && [[artboard objectForKey:@"objects"] isEqual:values]) return;
    [self cancelGesture];
    NSString *page = [style copy] ?: @"plain";
    [paper release]; paper = page;
    [self replaceSnapshot:values];
    [self selectIDs:[self selectedIDs]];
    if (fitting) [self zoomToFit:nil];
}
// Measure once when accepting a proposal for review, so the preview,
// committed geometry and subsequent hit tests all have the same bounds.
- (NSArray *)sizedAdditions:(NSArray *)entries {
    NSMutableArray *result = [NSMutableArray arrayWithCapacity:[entries count]];
    for (NSDictionary *o in entries) {
        if (!LNText(o)) { [result addObject:o]; continue; }
        NSMutableDictionary *item = [NSMutableDictionary dictionaryWithDictionary:o];
        NSRect frame = LNFrame(o);
        CGFloat width = MAX(LMSizeButtonMinWidth,NSWidth(frame));
        frame.size = LNTextSize([o objectForKey:@"text"] ?: @"",width,[LNKind(o) isEqual:@"check"]);
        LNSetFrame(item,frame);
        [result addObject:item];
    }
    return result;
}
- (NSDragOperation)draggingEntered:(id<NSDraggingInfo>)sender {
    return proposals || ![self canAddArtwork] ? NSDragOperationNone : LNDropOperation(sender);
}
- (NSDragOperation)draggingUpdated:(id<NSDraggingInfo>)sender { return [self draggingEntered:sender]; }
- (BOOL)performDragOperation:(id<NSDraggingInfo>)sender {
    if (![self draggingEntered:sender] || ![delegate respondsToSelector:@selector(captureDrops:)]) return NO;
    return [delegate captureDrops:LNDropRequests([sender draggingPasteboard])];
}
- (void)reviewNewDraft:(BOOL)flag {
    [self endWritingZoom];
    [self cancelGesture];
    newDraft = flag;
    if (flag) [self selectIDs:nil];
}
- (void)showProposedObjects:(NSArray *)proposed {
    if (!proposed) newDraft = NO;
    NSArray *copy = [proposed copy];
    [proposals release]; proposals = copy;
    [previewIDs release];
    previewIDs = proposed ? [[NSSet alloc] initWithArray:[proposed valueForKey:@"id"]] : nil;
    if (![proposals count] && reviewingBounds) {
        reviewingBounds = NO;
        zoom = savedZoom; origin = savedOrigin; fitting = savedFitting;
        if (fitting) [self zoomToFit:nil];
        LMAccessibilityCollectionDidChange(self);
    }
    [self setNeedsDisplay:YES];
}
- (void)publish:(NSArray *)values selected:(NSArray *)keys {
    if (readOnly || annotationsHidden) { [self cancelGesture]; return; }
    if (newDraft) return;
    NSArray *all = [artboard objectForKey:@"objects"];
    if ([all count] > [objects count]) {
        // Keep hidden entries in the replacement. Append new strokes last
        // so the recording owner can still identify a newly linked mark.
        NSMutableArray *complete = [NSMutableArray arrayWithCapacity:[all count]];
        NSUInteger index = 0;
        for (NSDictionary *item in all) {
            if (LNArtworkOpacity(artboard,item)<=0) [complete addObject:item];
            else if (index<[values count]) [complete addObject:[values objectAtIndex:index++]];
        }
        while (index<[values count]) [complete addObject:[values objectAtIndex:index++]];
        values = complete;
    }
    [self replaceSnapshot:values];
    [self cancelGesture];
    [self selectIDs:keys];
    [delegate canvas:self replaceObjects:[artboard objectForKey:@"objects"]];
    if (fitting) [self zoomToFit:nil];
}
- (void)append:(NSMutableDictionary *)o {
    [self assignLayer:o];
    [self publish:[objects arrayByAddingObject:o] selected:[NSArray arrayWithObject:LNKey(o)]];
}

- (NSPoint)paperPoint:(NSPoint)p { return NSMakePoint((p.x+origin.x)/zoom, (p.y+origin.y)/zoom); }
- (NSRect)viewRect:(NSRect)r {
    return NSMakeRect(NSMinX(r)*zoom-origin.x, NSMinY(r)*zoom-origin.y, NSWidth(r)*zoom, NSHeight(r)*zoom);
}
- (NSRect)visiblePaperRect { return NSMakeRect(origin.x/zoom,origin.y/zoom,NSWidth([self bounds])/zoom,NSHeight([self bounds])/zoom); }
- (void)viewportChanged {
    [self setNeedsDisplay:YES];
    LMAccessibilityCollectionDidChange(self);
}
- (NSDictionary *)viewport {
    return [NSDictionary dictionaryWithObjectsAndKeys:
        [NSNumber numberWithDouble:reviewingBounds ? savedZoom : zoom],@"zoom",
        [NSNumber numberWithBool:reviewingBounds ? savedFitting : fitting],@"fit",
        [NSNumber numberWithUnsignedInteger:fittedPage],@"page",
        NSStringFromPoint(reviewingBounds ? savedOrigin : origin),@"origin",nil];
}
- (void)restoreViewport:(NSDictionary *)position {
    CGFloat scale = LNValue(position,@"zoom");
    NSString *value = [position objectForKey:@"origin"];
    if (!(scale>0 && scale<=8) || ![value isKindOfClass:[NSString class]]) return;
    NSPoint point = NSPointFromString(value);
    if (!isfinite(point.x) || !isfinite(point.y)) return;
    zoom = scale; origin = point; fitting = reviewingBounds = NO;
    fittedPage = [[position objectForKey:@"page"] unsignedIntegerValue];
    if ([[position objectForKey:@"fit"] boolValue] && fittedPage && LNNotebook(paper))
        [self goToPage:fittedPage];
    else if ([[position objectForKey:@"fit"] boolValue]) [self zoomToFit:nil];
    else [self viewportChanged];
}
- (void)resetViewport {
    [self lumenTouchCancelled];
    [self endWritingZoom];
    reviewingBounds = NO;
    fittedPage = minimumPages = 0;
    fitting = pinching = NO; zoom = 1; origin = NSZeroPoint;
    [self viewportChanged];
}
- (void)zoom:(CGFloat)value at:(NSPoint)p {
    reviewingBounds = NO;
    if (!isfinite(value) || value <= 0) return;
    CGFloat scale = MAX(MIN(zoom,LMZoomMin), MIN(LMZoomMax,value));
    origin = LMZoomOrigin(origin, p, NSZeroPoint, NSZeroPoint, scale/zoom);
    fitting = NO; zoom = scale;
    [self viewportChanged];
}
- (CGFloat)lumenZoomScale {
    return gesture || penDown || newDraft || [touches count] ? 0 : zoom;
}
- (void)lumenSetZoom:(CGFloat)value at:(NSPoint)point phase:(NSInteger)phase {
    if (phase == LMZoomBegin) {
        [self finishEditing];
        pinching = YES;
        pinchZoom = zoom;
        pinchTarget = pinchOrigin = origin;
        pinchFitting = fitting;
        pinchReviewing = reviewingBounds;
        pinchFloor = MIN(zoom,LMZoomMin);
        return;
    }
    if (phase == LMZoomEnd) {
        pinching = NO;
        return;
    }
    if (phase == LMZoomStep) {
        [self finishEditing];
        [self zoom:value at:point];
        return;
    }
    if (!pinching) return;
    if (phase == LMZoomCancel) {
        zoom = pinchZoom;
        origin = pinchOrigin;
        fitting = pinchFitting;
        reviewingBounds = pinchReviewing;
        pinching = NO;
    } else {
        if (value == pinchZoom && zoom == pinchZoom) return;
        zoom = MAX(pinchFloor,MIN(LMZoomMax,value));
        if (zoom >= LMZoomMin) pinchFloor = LMZoomMin;
        pinchTarget = origin = LMZoomOrigin(pinchOrigin,point,NSZeroPoint,NSZeroPoint,zoom/pinchZoom);
        fitting = reviewingBounds = NO;
    }
    [self viewportChanged];
}
- (void)lumenPanZoomBy:(NSPoint)translation {
    if (!pinching) return;
    NSPoint target = LNOffset(pinchTarget,-translation.x,-translation.y);
    if (NSEqualPoints(origin,target)) return;
    origin = target;
    fitting = reviewingBounds = NO;
    [self viewportChanged];
}
#import "LNPenGuides.inc"
- (void)zoomIn:(id)sender { [self finishEditing]; [self zoom:LMZoomBySteps(zoom,1) at:LNCenter([self bounds])]; }
- (void)zoomOut:(id)sender { [self finishEditing]; [self zoom:LMZoomBySteps(zoom,-1) at:LNCenter([self bounds])]; }
- (void)actualSize:(id)sender { [self finishEditing]; [self zoom:1 at:LNCenter([self bounds])]; }
- (void)fitRect:(NSRect)content review:(BOOL)review {
    if (NSIsEmptyRect(content)) return;
    NSRect usable = NSInsetRect([self bounds], LMSpace6, LMSpace6);
    NSView *owner = [self superview];
    CGFloat reserved = [owner respondsToSelector:@selector(canvasBottomInset)] ?
        [owner canvasBottomInset] : (review ? LMSizeFloatingBar+2*LMSizeHeader+LMSpace5 : 0);
    usable.size.height = MAX(MIN(LMSizeTouchTarget,NSHeight(usable)), NSHeight(usable)-MAX(0,reserved));
    CGFloat scale = LMCanvasFit(usable.size,content.size,NO);
    if (scale <= 0) return;
    if (review && !reviewingBounds) {
        savedOrigin = origin; savedZoom = zoom; savedFitting = fitting;
    }
    reviewingBounds = review; fitting = !review;
    zoom = review ? MIN(scale,1) : scale;
    origin = NSMakePoint(NSMidX(content)*zoom-NSMidX(usable), NSMidY(content)*zoom-NSMidY(usable));
    [self viewportChanged];
}
- (void)showProposalBounds {
    if (editor || gesture) return;
    NSRect content = NSZeroRect;
    for (NSDictionary *o in proposals) {
        content = NSUnionRect(content,LNFrame(o));
        NSString *anchor=[o objectForKey:@"anchor"];
        NSDictionary *target=anchor && !newDraft ? LNFind(objects,anchor) : nil;
        if (target) content=NSUnionRect(content,LNFrame(target));
    }
    // Keep nearby branches visible in a small diagram. A large board must
    // never shrink a single finding to a speck.
    if (!newDraft && [objects count]<=128 && !LNNotebook(paper)) {
        NSRect diagram=content;
        BOOL context=NO;
        for (NSDictionary *o in objects) {
            if (!LNShape(o) && !LNConnector(o)) continue;
            if ([previewIDs containsObject:LNKey(o)]) context=YES;
            else diagram=NSUnionRect(diagram,LNFrame(o));
        }
        for (NSDictionary *o in proposals) if ([o objectForKey:@"anchor"]) context=YES;
        if (context) {
            NSSize available=NSInsetRect([self bounds],LMSpace6,LMSpace6).size;
            NSView *owner=[self superview];
            if ([owner respondsToSelector:@selector(canvasBottomInset)]) available.height-=[owner canvasBottomInset];
            if (LMCanvasFit(available,diagram.size,NO)>=.75) content=diagram;
        }
    }
    [self fitRect:content review:YES];
}
- (void)setMinimumPages:(NSUInteger)minimum {
    if (minimumPages==minimum) return;
    minimumPages = minimum;
    if (!LNNotebook(paper)) return;
    if (fitting && fittedPage>[self pageCount]) [self goToPage:[self pageCount]];
    [self setNeedsDisplay:YES];
}
- (NSUInteger)pageCount {
    if (!LNNotebook(paper)) return 0;
    return MAX((NSUInteger)1,MAX(occupiedPages,minimumPages));
}
- (NSUInteger)currentPage {
    if (!LNNotebook(paper)) return 0;
    NSView *owner = [self superview];
    CGFloat bottom = [owner respondsToSelector:@selector(canvasBottomInset)] ? [owner canvasBottomInset] : 0;
    CGFloat center = MAX(0,NSHeight([self bounds])-bottom)/2;
    NSUInteger page = LNPageAtY((center+origin.y)/zoom);
    return MIN(page,[self pageCount]);
}
- (void)goToPage:(NSUInteger)page {
    if (!LNNotebook(paper)) return;
    [self finishEditing];
    fittedPage = MAX((NSUInteger)1,MIN(page,[self pageCount]));
    if (writingZoom && LNPageAtY(writingAnchor.y)!=fittedPage) [self endWritingZoom];
    [self fitRect:LNPageRect(fittedPage) review:NO];
}
- (void)fitPage:(id)sender {
    [self goToPage:[self currentPage]];
}
- (void)zoomToFit:(id)sender {
    if (LNNotebook(paper)) {
        // Keep Fit anchored across rotation, even when the new centre
        // would land on a neighbouring sheet at the former scale.
        [self goToPage:fitting && fittedPage ? fittedPage : [self currentPage]];
        return;
    }
    [self finishEditing];
    NSRect content = NSZeroRect;
    const NSRect *rects = [frames bytes];
    for (NSUInteger i=0; i<[objects count]; i++) content = NSUnionRect(content,rects[i]);
    [self fitRect:content review:NO];
}
// Resolve the lettering only on request. Moving a heading changes its place
// in reading order without saving another index or identifying any words.
- (BOOL)visitHeadingForward:(BOOL)forward {
    [self finishEditing];
    NSMutableArray *lines = [NSMutableArray array];
    for (NSDictionary *o in objects) {
        if (![LNKind(o) isEqual:@"line"] || ![o objectForKey:@"sourceInk"] ||
            [o objectForKey:@"from"] || [o objectForKey:@"to"]) continue;
        NSRect r = LNFrame(o);
        if (NSWidth(r) >= 8*NSHeight(r)) [lines addObject:o];
    }
    [lines sortUsingFunction:LNReadingOrder context:NULL];
    NSUInteger n = [lines count], startAt = forward ? 0 : n;
    for (NSUInteger i=0; i<n; i++) {
        if ([selection containsObject:LNKey([lines objectAtIndex:i])]) {
            startAt = forward ? i+1 : i+n;
            break;
        }
    }
    const NSRect *rects = [frames bytes];
    for (NSUInteger step=0; step<n; step++) {
        NSUInteger index = (forward ? startAt+step : startAt-step-1)%n;
        NSDictionary *line = [lines objectAtIndex:index];
        NSRect rule = LNFrame(line);
        CGFloat gap = MAX(LMSpace2,MIN(LMSizeTouchTarget,NSWidth(rule)/5));
        NSMutableArray *keys = [NSMutableArray array];
        for (NSUInteger i=0; i<[objects count]; i++) {
            NSRect r = rects[i];
            CGFloat distance = NSMidY(rule)-NSMaxY(r);
            if (distance < -gap/2 || distance > gap || NSMidY(r) >= NSMidY(rule) ||
                NSMidX(r) < NSMinX(rule) || NSMidX(r) > NSMaxX(rule) || NSWidth(r) > NSWidth(rule)*1.25) continue;
            NSDictionary *o = [objects objectAtIndex:i];
            if ([LNKind(o) isEqual:@"ink"] && ![[o objectForKey:@"marker"] boolValue])
                [keys addObject:LNKey(o)];
        }
        if (![keys count]) continue;
        [keys addObject:LNKey(line)];
        [self selectIDs:keys];
        // Leave space below the heading so the section is visible too.
        NSRect section = LNSelectionBounds(objects,selection);
        section.size.height += NSWidth(section)/2;
        [self fitRect:section review:NO];
        fitting = NO;
        return YES;
    }
    return NO;
}

- (void)zoomToSelection:(id)sender {
    [self finishEditing];
    NSRect box = LNSelectionBounds(objects,selection);
    if (NSIsEmptyRect(box)) return;
    [self fitRect:NSInsetRect(box,-LMSpace3,-LMSpace3) review:NO];
    fitting = NO;
}
- (void)revealContents {
    [self zoomToFit:nil];
    if (zoom>1) [self actualSize:nil];
}
- (void)resizeSubviewsWithOldSize:(NSSize)oldSize {
    [super resizeSubviewsWithOldSize:oldSize];
    if (editor) {
        // Keep the same text object, input method and selection across a turn.
        NSRect r = [editor frame], area = [self bounds];
        r.size.width = MIN(NSWidth(area),MAX(LMSizeButtonMinWidth,360*zoom));
        r.origin.x = MAX(0,MIN(NSMinX([self viewRect:LNFrame(editing)]),NSWidth(area)-NSWidth(r)));
        r.origin.y = MAX(0,MIN(NSMinY(r),NSHeight(area)-NSHeight(r)));
        [editor setFrame:r];
    } else if (reviewingBounds) [self showProposalBounds];
    else if (fitting) [self zoomToFit:nil];
    else if (LNNotebook(paper) && !gesture && oldSize.width>0 && oldSize.height>0) {
        NSSize size = [self bounds].size;
        origin = LNOffset(origin,(oldSize.width-size.width)/2,(oldSize.height-size.height)/2);
        [self viewportChanged];
    }
    [self arrangePenGuides];
}
- (void)scrollWheel:(NSEvent *)event {
    if (gesture) return;
    [self finishEditing];
    NSPoint delta = LMScrollEventDelta(event, 1, [self bounds].size);
    origin = LNOffset(origin,-delta.x,-delta.y); fitting = reviewingBounds = NO;
    [self viewportChanged];
}

- (NSDictionary *)previewForCard:(NSDictionary *)card {
    return [delegate respondsToSelector:@selector(previewForCard:)] ? [delegate previewForCard:card] : nil;
}
- (void)drawCard:(NSDictionary *)card opacity:(CGFloat)alpha {
    NSRect rect=LNFrame(card);
    NSDictionary *source=[self previewForCard:card];
    BOOL live=[[card objectForKey:@"ids"] count]>0;
    CGFloat pad=LMSpace3, header=LMTypeBodyHeight+LMTypeLabelHeight+LMSpace2;
    NSBezierPath *path=[NSBezierPath bezierPathWithRoundedRect:rect xRadius:LMRadiusPlate yRadius:LMRadiusPlate];
    [NSGraphicsContext saveGraphicsState];
    [path addClip];
    [[LMColorSurfaceBg() colorWithAlphaComponent:alpha] set]; NSRectFillUsingOperation(rect,NSCompositeSourceOver);
    NSColor *accent=[LMColorAccentText() colorWithAlphaComponent:alpha];
    NSColor *muted=[LMColorMuted() colorWithAlphaComponent:alpha];
    [[LMColorAccentSoft() colorWithAlphaComponent:alpha] set];
    NSRectFillUsingOperation(NSMakeRect(NSMinX(rect),NSMinY(rect),NSWidth(rect),live ? header : NSHeight(rect)),NSCompositeSourceOver);
    NSRect line=NSMakeRect(NSMinX(rect)+pad,NSMinY(rect)+LMSpace1,
        NSWidth(rect)-3*pad-LMSizeIcon, LMTypeBodyHeight);
    LMDrawLabel([source objectForKey:@"title"] ?: @"Note unavailable",line,LMFont(LMTypeBodySize,YES),[LMColorInk() colorWithAlphaComponent:alpha]);
    line.origin.y+=LMTypeBodyHeight; line.size.height=LMTypeLabelHeight;
    LMDrawLabel(live ? @"Live excerpt" : @"Linked note",line,LMFont(LMTypeLabelSize,NO),accent);
    if (source) LMDrawIcon(LMIconArrowUpLeft,NSMakeRect(NSMaxX(rect)-pad-LMSizeIcon,
        NSMinY(rect)+(header-LMSizeIcon)/2,LMSizeIcon,LMSizeIcon),accent,NO);
    NSRect body=NSInsetRect(rect,pad,pad);
    body.origin.y+=header; body.size.height-=header;
    if (live && !NSIsEmptyRect(body)) {
        NSRect box=[[source objectForKey:@"bounds"] rectValue];
        if (!source || NSIsEmptyRect(box)) {
            LMDrawLabel(source ? @"Selection removed" : @"Check Trash for the original.",body,
                LMFont(LMTypeLabelSize,NO),muted);
        } else {
            NSRectClip(body);
            NSAffineTransform *fit=[NSAffineTransform transform];
            [fit translateXBy:NSMidX(body) yBy:NSMidY(body)];
            [fit scaleBy:MIN(1,MIN(NSWidth(body)/NSWidth(box),NSHeight(body)/NSHeight(box)))];
            [fit translateXBy:-NSMidX(box) yBy:-NSMidY(box)];
            [fit concat];
            if ([card objectForKey:@"crop"]) NSRectClip(box);
            drawingExcerpt=YES;
            for (NSDictionary *item in [source objectForKey:@"objects"])
                [self drawObject:item proposed:NO opacity:alpha*LNArtworkOpacity(source,item)];
            drawingExcerpt=NO;
        }
    }
    [NSGraphicsContext restoreGraphicsState];
    [[LMColorBorder() colorWithAlphaComponent:alpha] set]; [path stroke];
}
- (void)drawObject:(NSDictionary *)o proposed:(BOOL)proposed {
    CGFloat alpha = proposed ? (LNText(o) ? 1 : .58) : LNArtworkOpacity(artboard,o==heldShape ? draft : o);
    [self drawObject:o proposed:proposed opacity:alpha];
}
- (void)drawObject:(NSDictionary *)o proposed:(BOOL)proposed opacity:(CGFloat)alpha {
    NSString *kind = LNKind(o);
    NSRect r = LNFrame(o);
    LMPalette p = LMPaletteCurrent();
    CGFloat width = LNValue(o,@"width") ?: 2;
    NSColor *color = LMColorFromHex([o objectForKey:@"color"]) ?: LMColorInk();
    BOOL marker = [[o objectForKey:@"marker"] boolValue];
    if (proposed && LNText(o)) color = LMColorAccentText();
    color = [color colorWithAlphaComponent:marker ? alpha*LMOpacityInkHighlighter : alpha];
    [color set];
    if ([kind isEqual:@"ink"]) {
        NSArray *values = [o objectForKey:@"points"];
        // Keep the original immutable object alongside the path. The ID
        // survives an edit but its previous geometry cannot be reused.
        NSArray *cached = [paths objectForKey:LNKey(o)];
        NSArray *layers = [cached lastObject];
        if (!layers || o == draft || [cached objectAtIndex:0] != o) {
            layers = LNInkLayers(o,width);
            NSUInteger cost = [values count] + ([layers count] > 1 ? [[layers lastObject] elementCount] : 0);
            if (layers && o != draft)
                [paths setObject:[NSArray arrayWithObjects:o,layers,nil] forKey:LNKey(o) cost:cost];
        }
        NSBezierPath *outline = [layers firstObject];
        if ([layers count] == 2) {
            [NSGraphicsContext saveGraphicsState];
            [[color colorWithAlphaComponent:alpha*LNPencilBaseOpacity] setFill];
            [outline fill]; [outline addClip];
            [[color colorWithAlphaComponent:alpha*LNPencilGrainOpacity] setFill];
            [[layers lastObject] fill];
            [NSGraphicsContext restoreGraphicsState];
        } else [outline fill];
    } else if (LNShape(o) || LNConnector(o)) {
        [LNDiagramPath(o) stroke];
        NSRect box = LNDiagramLabelRect(o);
        if (!NSIsEmptyRect(box)) {
            [NSGraphicsContext saveGraphicsState];
            if (LNConnector(o)) {
                [[LMRawColor(p.canvas) colorWithAlphaComponent:alpha] setFill];
                NSRectFillUsingOperation(box,NSCompositeSourceOver);
            }
            NSRectClip(box);
            NSString *label = [o objectForKey:@"text"];
            NSMutableParagraphStyle *style = [[[NSMutableParagraphStyle alloc] init] autorelease];
            [style setAlignment:NSCenterTextAlignment];
            for (CGFloat size=LMTypeBodySize; size>=LMTypeCaptionSize; --size) {
                NSDictionary *attrs = [NSDictionary dictionaryWithObjectsAndKeys:
                    LMFont(size,NO),NSFontAttributeName,[LMColorInk() colorWithAlphaComponent:alpha],NSForegroundColorAttributeName,
                    style,NSParagraphStyleAttributeName,nil];
                NSRect measured = [label boundingRectWithSize:NSMakeSize(NSWidth(box),1e5)
                    options:NSStringDrawingUsesLineFragmentOrigin attributes:attrs];
                if (NSHeight(measured)>NSHeight(box) && size>LMTypeCaptionSize) continue;
                box.origin.y += MAX(0,floor((NSHeight(box)-NSHeight(measured))/2));
                [label drawInRect:box withAttributes:attrs];
                break;
            }
            [NSGraphicsContext restoreGraphicsState];
        }
    } else if ([kind isEqual:@"reference"]) {
        if (!drawingExcerpt) [self drawCard:o opacity:alpha];
    } else if ([kind isEqual:@"image"]) {
        NSString *png = [o objectForKey:@"png"];
        NSImage *image = [images objectForKey:png];
        if (png && !image) {
            NSData *data = [[[NSData alloc] initWithBase64EncodedString:png options:0] autorelease];
            image = [[[NSImage alloc] initWithData:data] autorelease];
            if (image) [images setObject:image forKey:png cost:[image size].width*[image size].height];
        }
        [image drawInRect:r fromRect:NSZeroRect operation:NSCompositeSourceOver fraction:alpha respectFlipped:YES hints:nil];
    } else if (LNText(o) && [[o objectForKey:@"locked"] boolValue]) {
        NSDictionary *attrs=[NSDictionary dictionaryWithObjectsAndKeys:LMCodeFont(LMTypeLabelSize,NO),
            NSFontAttributeName,[LMColorInk() colorWithAlphaComponent:alpha],NSForegroundColorAttributeName,nil];
        [NSGraphicsContext saveGraphicsState];
        NSRectClip(r);
        CGFloat y=NSMinY(r);
        for (NSString *line in [[o objectForKey:@"text"] componentsSeparatedByString:@"\n"]) {
            [line drawAtPoint:NSMakePoint(NSMinX(r),y) withAttributes:attrs];
            y+=LMTypeLabelHeight;
        }
        [NSGraphicsContext restoreGraphicsState];
    } else if (LNText(o)) {
        BOOL done = [[o objectForKey:@"checked"] boolValue];
        if ([kind isEqual:@"check"]) {
            NSRect box = NSMakeRect(NSMinX(r),NSMinY(r)+2,LMSizeChoiceMark,LMSizeChoiceMark);
            NSBezierPath *path = [NSBezierPath bezierPathWithRoundedRect:box xRadius:LMRadiusCheckbox yRadius:LMRadiusCheckbox];
            [[LMRawColor(done ? p.accentFill : p.checkboxBorder) colorWithAlphaComponent:alpha] set];
            if (done) {
                [path fill]; [[LMColorOnAccent() colorWithAlphaComponent:alpha] set];
                path = [NSBezierPath bezierPath];
                [path moveToPoint:LNOffset(box.origin,5,10)];
                [path lineToPoint:LNOffset(box.origin,9,14)];
                [path lineToPoint:LNOffset(box.origin,16,6)];
                [path setLineWidth:2];
                color = [LMColorMuted() colorWithAlphaComponent:alpha];
            }
            [path stroke];
            r.origin.x += LMSizeChoiceMark+LMSpace2;
            r.size.width -= LMSizeChoiceMark+LMSpace2;
        }
        NSString *text=[o objectForKey:@"text"];
        NSDictionary *attrs=[NSDictionary dictionaryWithObjectsAndKeys:
            LMFont(LMTypeBodySize,NO), NSFontAttributeName, color, NSForegroundColorAttributeName, nil];
        if ([text containsString:@"[["] && !drawingExcerpt && !proposed) {
            NSMutableAttributedString *links=[[[NSMutableAttributedString alloc] initWithString:text attributes:attrs] autorelease];
            for (NSValue *value in LNWikiRanges(text)) {
                [links addAttribute:NSForegroundColorAttributeName value:[LMColorAccentText() colorWithAlphaComponent:alpha] range:[value rangeValue]];
                [links addAttribute:NSUnderlineStyleAttributeName value:[NSNumber numberWithInt:NSUnderlineStyleSingle] range:[value rangeValue]];
            }
            [links drawInRect:r];
        } else [text drawInRect:r withAttributes:attrs];
    }
    if (!drawingExcerpt && !proposed && [selection count]==1 && [selection containsObject:LNKey(o)]) {
        [LMColorAccentText() set];
        NSBezierPath *outline = [NSBezierPath bezierPathWithRect:NSInsetRect(LNFrame(o),-4/zoom,-4/zoom)];
        [outline setLineWidth:1/zoom];
        [outline stroke];
        if (LNConnector(o)) {
            for (int end=0; end<2; end++) {
                NSPoint tip = end ? LNEnd(o) : LNStart(o);
                CGFloat r = LMSpace1/zoom;
                [[NSBezierPath bezierPathWithOvalInRect:NSMakeRect(tip.x-r,tip.y-r,2*r,2*r)] fill];
            }
        } else if (LNResizable(o)) {
            NSPoint p = LNHandle(LNFrame(o),zoom);
            CGFloat radius = LMSpace1/zoom;
            NSBezierPath *handle = [NSBezierPath bezierPathWithOvalInRect:
                NSMakeRect(p.x-radius,p.y-radius,2*radius,2*radius)];
            [handle fill];
            [LMColorOnAccent() setStroke]; [handle setLineWidth:1/zoom]; [handle stroke];
        }
    }
}

- (void)drawPaper:(NSRect)r {
    if (LNNotebook(paper)) { LNDrawNotebook(paper,r,zoom,[self pageCount]); return; }
    if ([paper isEqual:@"plain"]) return;
    CGFloat step = LMSpace6;
    while (step*zoom < LMSpace3) step *= 2;
    NSBezierPath *path = [NSBezierPath bezierPath];
    BOOL dots = [paper isEqual:@"dots"];
    [path setLineWidth:(dots ? 1.7 : .7)/zoom];
    [path setLineCapStyle:NSRoundLineCapStyle];
    [[LMColorMuted() colorWithAlphaComponent:dots ? .32 : .18] setStroke];
    for (CGFloat y = floor(NSMinY(r)/step)*step; y <= NSMaxY(r); y += step) {
        if (!dots) {
            [path moveToPoint:NSMakePoint(NSMinX(r),y)];
            [path lineToPoint:NSMakePoint(NSMaxX(r),y)];
        } else for (CGFloat x = floor(NSMinX(r)/step)*step; x <= NSMaxX(r); x += step) {
            [path moveToPoint:NSMakePoint(x,y)]; [path lineToPoint:NSMakePoint(x+.01,y)];
        }
    }
    if ([paper isEqual:@"grid"])
        for (CGFloat x = floor(NSMinX(r)/step)*step; x <= NSMaxX(r); x += step) {
            [path moveToPoint:NSMakePoint(x,NSMinY(r))]; [path lineToPoint:NSMakePoint(x,NSMaxY(r))];
        }
    [path stroke];
}

// A distant, dense page would replay thousands of outlines at every pinch
// update. Cache the longest run of vector marks in a bounded transparent
// image. Keep text, pictures and new marks live in their original order.
- (NSRange)prepareOverview {
    NSUInteger count = [objects count];
    NSRange none = NSMakeRange(NSNotFound,0);
    if (zoom > .5 || count < 1024 || editor || preview || erased || [selection count]) return none;
    LMPalette p = LMPaletteCurrent();
    if (overview && overviewInk == p.ink && zoom <= overviewScale*1.25) return overviewRange;
    NSRange run = NSMakeRange(0,0), best = run;
    for (NSUInteger i=0; i<count; ++i) {
        // A cached image must never straddle the live stroke.
        if (i==layerInsertion) run = NSMakeRange(i,0);
        NSDictionary *o = [objects objectAtIndex:i];
        if (LNText(o) || [LNKind(o) isEqual:@"image"] || [LNKind(o) isEqual:@"reference"]) run = NSMakeRange(i+1,0);
        else run.length++;
        if (run.length > best.length) best = run;
    }
    if (best.length < 512) return none;
    NSRect area = NSZeroRect;
    const NSRect *rects = [frames bytes];
    for (NSUInteger i=best.location; i<NSMaxRange(best); i++) area = NSUnionRect(area,rects[i]);
    area = NSInsetRect(area,-2/zoom,-2/zoom);
    CGFloat w = NSWidth(area), h = NSHeight(area);
    CGFloat scale = MIN(zoom*1.5,MIN(4096/MAX(w,h),sqrt(3000000/(w*h))));
    if (!(scale >= zoom)) return none;
    [overview release];
    overviewBounds = area;
    overviewScale = scale;
    overviewRange = best;
    overviewInk = p.ink;
    NSSize size = NSMakeSize(ceil(w*scale),ceil(h*scale));
    overview = [[NSImage alloc] initWithSize:size];
    [overview lockFocus];
    NSAffineTransform *t = [NSAffineTransform transform];
    [t translateXBy:0 yBy:size.height];
    [t scaleXBy:size.width/w yBy:-size.height/h];
    [t translateXBy:-area.origin.x yBy:-area.origin.y];
    [t concat];
    for (NSUInteger i=best.location; i<NSMaxRange(best); i++) {
        NSDictionary *o = [objects objectAtIndex:i];
        NSArray *points = [o objectForKey:@"points"];
        CGFloat width = LNValue(o,@"width");
        // Below a pixel, estimate coverage with an antialiased centerline
        // without tessellating both edges and every join of a distant mark.
        // Never cache these reduced paths as document outlines.
        if (width > 0 && width*scale < .65 && [points count] > 1 && ![[o objectForKey:@"brush"] isEqual:@"pencil"]) {
            NSBezierPath *path = [NSBezierPath bezierPath];
            [path setLineCapStyle:NSRoundLineCapStyle];
            [path setLineJoinStyle:NSRoundLineJoinStyle];
            NSPoint drawn = LNPoint([points objectAtIndex:0]);
            [path moveToPoint:drawn];
            CGFloat pressure = 0, threshold = .6/scale;
            for (NSArray *sample in points) {
                pressure += LNPressure(sample);
                NSPoint point = LNPoint(sample);
                if (sample != [points lastObject] &&
                    fabs(point.x-drawn.x) < threshold && fabs(point.y-drawn.y) < threshold) continue;
                [path lineToPoint:point];
                drawn = point;
            }
            if ([[o objectForKey:@"brush"] isEqual:@"fineliner"]) pressure = [points count];
            [path setLineWidth:width*(.26+.74*pressure/[points count])];
            NSColor *color = LMColorFromHex([o objectForKey:@"color"]) ?: LMRawColor(p.ink);
            CGFloat alpha = LNArtworkOpacity(artboard,o);
            color = [color colorWithAlphaComponent:[[o objectForKey:@"marker"] boolValue] ? alpha*LMOpacityInkHighlighter : alpha];
            [color setStroke]; [path stroke];
        } else [self drawObject:o proposed:NO];
    }
    [overview unlockFocus];
    return best;
}

- (void)drawStackInRegion:(NSRect)region useOverview:(BOOL)useOverview {
    const NSRect *rects = [frames bytes];
    NSUInteger count = [objects count];
    NSRange cached = useOverview && !annotationsHidden ? [self prepareOverview] : NSMakeRange(NSNotFound,0);
    for (NSUInteger i=0; i<count; i++) {
        if (draft && i==layerInsertion) [self drawObject:heldShape ?: draft proposed:NO];
        if (i == cached.location) {
            [overview drawInRect:overviewBounds fromRect:NSZeroRect operation:NSCompositeSourceOver
                        fraction:1 respectFlipped:YES hints:nil];
            i += cached.length-1;
            continue;
        }
        if (!NSIntersectsRect(region,rects[i]) &&
            (!preview || [preview objectAtIndex:i] == [objects objectAtIndex:i])) continue;
        NSDictionary *o = [(preview ?: objects) objectAtIndex:i];
        if (annotationsHidden && ![[o objectForKey:@"locked"] boolValue]) continue;
        if (previewIDs && [previewIDs containsObject:LNKey(o)]) continue;
        if ([erased containsObject:LNKey(o)] || [LNKey(editing) isEqual:LNKey(o)]) continue;
        [self drawObject:o proposed:NO];
    }
    if (draft && layerInsertion>=count) [self drawObject:heldShape ?: draft proposed:NO];
}

- (void)drawRect:(NSRect)dirty {
    [LMRawColor(LMPaletteCurrent().canvas) setFill]; NSRectFill(dirty);
    [NSGraphicsContext saveGraphicsState];
    NSAffineTransform *transform = [NSAffineTransform transform];
    [transform translateXBy:-origin.x yBy:-origin.y]; [transform scaleBy:zoom]; [transform concat];
    NSRect region = NSMakeRect((NSMinX(dirty)+origin.x)/zoom, (NSMinY(dirty)+origin.y)/zoom,
                                 NSWidth(dirty)/zoom, NSHeight(dirty)/zoom);
    if (!newDraft) [self drawPaper:NSInsetRect(region,-2/zoom,-2/zoom)];
    region = NSInsetRect(region,-8/zoom,-8/zoom);
    if (!newDraft) [self drawStackInRegion:region useOverview:YES];
    if (!proposals && [selection count]>1) {
        NSRect box = LNSelectionBounds(preview ?: objects,selection);
        [LMColorAccentText() set];
        NSBezierPath *outline = [NSBezierPath bezierPathWithRect:NSInsetRect(box,-LMSpace1/zoom,-LMSpace1/zoom)];
        [outline setLineWidth:LMStrokeRule/zoom]; [outline stroke];
        NSPoint corner = LNHandle(box,zoom);
        CGFloat r = LMSpace1/zoom;
        [[NSBezierPath bezierPathWithOvalInRect:NSMakeRect(corner.x-r,corner.y-r,2*r,2*r)] fill];
    }
    if (isfinite(guides.x) || isfinite(guides.y)) {
        NSBezierPath *lines = [NSBezierPath bezierPath];
        if (isfinite(guides.x)) {
            [lines moveToPoint:NSMakePoint(guides.x,NSMinY(region))];
            [lines lineToPoint:NSMakePoint(guides.x,NSMaxY(region))];
        }
        if (isfinite(guides.y)) {
            [lines moveToPoint:NSMakePoint(NSMinX(region),guides.y)];
            [lines lineToPoint:NSMakePoint(NSMaxX(region),guides.y)];
        }
        [LMColorAccentText() setStroke]; [lines setLineWidth:LMStrokeRule/zoom]; [lines stroke];
    }
    // A leader belongs to the review, never to the exported drawing.
    // Selecting a saved finding brings the same relationship back into view.
    NSArray *findings=proposals;
    if (!proposals && [selection count]==1 && !annotationsHidden && !gesture) {
        NSDictionary *o=LNFind(objects,[selection anyObject]);
        if ([o objectForKey:@"anchor"]) findings=[NSArray arrayWithObject:o];
    }
    if (!newDraft) for (NSDictionary *o in findings) {
        NSString *key=[o objectForKey:@"anchor"];
        NSDictionary *target=key ? LNFind(objects,key) : nil;
        if (!target || NSIntersectsRect(LNFrame(target),LNFrame(o))) continue;
        NSBezierPath *leader=[NSBezierPath bezierPath];
        [leader moveToPoint:LNAnchor(target,LNCenter(LNFrame(o)))];
        [leader lineToPoint:LNAnchor(o,LNCenter(LNFrame(target)))];
        [LMColorAccentText() setStroke];
        CGFloat dash[]={LMSpace1/zoom,LMSpace1/zoom};
        [leader setLineDash:dash count:2 phase:0];
        [leader setLineWidth:LMStrokeRule/zoom];
        [leader stroke];
    }
    if ([proposals count]) {
        NSRect group = NSZeroRect;
        for (NSDictionary *o in proposals) {
            group = NSUnionRect(group,LNFrame(o));
            if (NSIntersectsRect(region,LNFrame(o))) [self drawObject:o proposed:YES];
        }
        CGFloat gap = LMSpace3/zoom, radius = LMRadiusPlate/zoom;
        NSBezierPath *outline = [NSBezierPath bezierPathWithRoundedRect:NSInsetRect(group,-gap,-gap)
            xRadius:radius yRadius:radius];
        CGFloat dash[] = {LMSpace2/zoom,LMSpace1/zoom};
        [LMColorAccentText() setStroke];
        [outline setLineWidth:LMStrokeRule/zoom];
        [outline setLineDash:dash count:2 phase:0]; [outline stroke];
    }
    if ([gesture isEqual:@"lasso"]) {
        NSBezierPath *line = [NSBezierPath bezierPath];
        [line moveToPoint:start];
        for (NSArray *v in samples) [line lineToPoint:LNPoint(v)];
        [line closePath];
        [[LMColorAccent() colorWithAlphaComponent:.11] setFill]; [line fill];
        [LMColorAccentText() setStroke]; [line setLineWidth:1/zoom]; [line stroke];
    }
    [NSGraphicsContext restoreGraphicsState];
    if (!newDraft) [self drawPenGuides];
    // Keep the preview out of document geometry, cached artwork and print.
    if ([[NSGraphicsContext currentContext] isDrawingToScreen])
        paintedPenCursor = [self penCursorDrawing:YES];
}

- (void)endText:(BOOL)save {
    if (!editor) return;
    NSString *text = [[[editor string] copy] autorelease];
    NSDictionary *original = [editing autorelease]; editing = nil;
    NSTextView *field = [editor autorelease]; editor = nil;
    [field setDelegate:nil];
    if ([[self window] firstResponder] == field) [[self window] makeFirstResponder:self];
    [field removeFromSuperview];
    [self setNeedsDisplay:YES];
    if (!save || [text isEqual:([original objectForKey:@"text"] ?: @"")]) return;
    NSUInteger index = [objects indexOfObjectIdenticalTo:original];
    NSMutableArray *next = [NSMutableArray arrayWithArray:objects];
    if (!LNText(original)) {
        if (index == NSNotFound) return;
        NSMutableDictionary *node = [NSMutableDictionary dictionaryWithDictionary:original];
        if ([text length]) [node setObject:text forKey:@"text"];
        else [node removeObjectForKey:@"text"];
        [next replaceObjectAtIndex:index withObject:node];
        [self publish:next selected:[NSArray arrayWithObject:LNKey(node)]];
        return;
    }
    if (![text length]) {
        if (index == NSNotFound) return;
        [next removeObjectAtIndex:index];
        [self publish:next selected:nil];
        return;
    }
    NSMutableDictionary *o = [NSMutableDictionary dictionaryWithDictionary:original];
    [o setObject:text forKey:@"text"];
    NSRect frame = LNFrame(o);
    frame.size = LNTextSize(text,MAX(NSWidth(frame),360),[LNKind(o) isEqual:@"check"]);
    LNSetFrame(o,frame);
    if (index == NSNotFound) [next addObject:o]; else [next replaceObjectAtIndex:index withObject:o];
    [self publish:next selected:[NSArray arrayWithObject:LNKey(o)]];
}
- (void)finishEditing { [self endText:YES]; }
- (BOOL)textView:(NSTextView *)view shouldChangeTextInRange:(NSRange)range replacementString:(NSString *)replacement {
    if (LNText(editing) || !replacement) return YES;
    NSString *label = [[view string] stringByReplacingCharactersInRange:range withString:replacement];
    return [label length] <= (LNConnector(editing) ? 32 : 80) &&
        [label rangeOfCharacterFromSet:[NSCharacterSet controlCharacterSet]].location==NSNotFound;
}
- (void)textDidEndEditing:(NSNotification *)note { [self finishEditing]; }
- (BOOL)textView:(NSTextView *)view doCommandBySelector:(SEL)command {
    if (sel_isEqual(command,@selector(cancelOperation:))) { [self endText:NO]; return YES; }
    if (sel_isEqual(command,@selector(insertNewline:)) && !([[NSApp currentEvent] modifierFlags] & NSShiftKeyMask)) {
        [self finishEditing]; return YES;
    }
    return NO;
}
- (void)edit:(NSDictionary *)item {
    if (readOnly || annotationsHidden || LNArtworkLocked(artboard,item)) return;
    [self finishEditing];
    editing = [item retain];
    NSRect label = LNText(item) ? NSZeroRect : LNDiagramLabelRect(item);
    NSRect frame = [self viewRect:NSIsEmptyRect(label) ? LNFrame(item) : label];
    frame.size.width = MAX(LMSizeButtonMinWidth,MIN(MAX(NSWidth(frame),360*zoom),NSWidth([self bounds])-NSMinX(frame)));
    frame.size.height = MAX(LMSizeTarget,NSHeight(frame));
    frame.origin.x = MAX(0, MIN(NSMinX(frame),NSWidth([self bounds])-NSWidth(frame)));
    frame.origin.y = MAX(0, MIN(NSMinY(frame),NSHeight([self bounds])-NSHeight(frame)));
    editor = [[LNCanvasTextEditor alloc] initWithFrame:frame];
    [editor setRichText:NO]; [editor setAllowsUndo:YES];
    [editor setFont:LMFont(MAX(LMTypeBodySize,LMTypeBodySize*zoom),NO)];
    [editor setBackgroundColor:LMColorFieldBg()]; [editor setTextColor:LMColorInk()];
    [editor setInsertionPointColor:LMColorInk()];
    [editor setString:[item objectForKey:@"text"] ?: @""];
    [editor setDelegate:(id)self];
    [self addSubview:editor];
    [[self window] makeFirstResponder:editor];
    [editor setSelectedRange:NSMakeRange([[editor string] length],0)];
    [self setNeedsDisplay:YES];
}

- (NSDictionary *)hit:(NSPoint)p {
    const NSRect *rects = [frames bytes];
    CGFloat reach = LMSpace1/zoom;
    for (NSUInteger i=[objects count]; i>0; --i) {
        if (!NSPointInRect(p,NSInsetRect(rects[i-1],-reach,-reach))) continue;
        NSDictionary *o = [objects objectAtIndex:i-1];
        if (!readOnly && LNArtworkLocked(artboard,o)) continue;
        // Erasing a mark over a screenshot or paragraph must leave its
        // source intact. Delete those objects explicitly through selection.
        if ([gesture isEqual:@"eraser"] && (LNText(o) || [LNKind(o) isEqual:@"image"] || [LNKind(o) isEqual:@"reference"])) continue;
        if (LNHit(o,p,reach)) return o;
    }
    return nil;
}
// Only activate the characters in a link, even with several links on a
// wrapped line. The rest of the object stays available to select and move.
- (BOOL)followAt:(NSPoint)point {
    if (readOnly || annotationsHidden || newDraft || proposals || ![delegate respondsToSelector:@selector(openCanvasItem:label:)]) return NO;
    NSDictionary *item=[self hit:point];
    if ([LNKind(item) isEqual:@"reference"]) {
        [self cancelGesture];
        [delegate openCanvasItem:item label:nil];
        return YES;
    }
    if (!LNText(item)) return NO;
    NSString *text=[item objectForKey:@"text"];
    NSArray *ranges=LNWikiRanges(text);
    if (![ranges count]) return NO;
    NSRect rect=LNFrame(item);
    if ([LNKind(item) isEqual:@"check"]) {
        rect.origin.x+=LMSizeChoiceMark+LMSpace2;
        rect.size.width-=LMSizeChoiceMark+LMSpace2;
    }
    NSTextStorage *storage=[[[NSTextStorage alloc] initWithString:text attributes:
        [NSDictionary dictionaryWithObject:LMFont(LMTypeBodySize,NO) forKey:NSFontAttributeName]] autorelease];
    NSLayoutManager *layout=[[[NSLayoutManager alloc] init] autorelease];
    NSTextContainer *container=[[[NSTextContainer alloc] initWithContainerSize:rect.size] autorelease];
    [container setLineFragmentPadding:0];
    [layout addTextContainer:container]; [storage addLayoutManager:layout];
    [layout glyphRangeForTextContainer:container];
    for (NSValue *value in ranges) {
        NSUInteger count=0;
        NSRect *boxes=[layout rectArrayForCharacterRange:[value rangeValue]
            withinSelectedCharacterRange:NSMakeRange(NSNotFound,0) inTextContainer:container rectCount:&count];
        for (NSUInteger i=0;i<count;i++) {
            if (!NSPointInRect(point,NSOffsetRect(boxes[i],NSMinX(rect),NSMinY(rect)))) continue;
            [self cancelGesture];
            [delegate openCanvasItem:item label:[text substringWithRange:[value rangeValue]]];
            return YES;
        }
    }
    return NO;
}
- (void)toggle:(NSDictionary *)item {
    if (LNArtworkLocked(artboard,item)) return;
    NSMutableDictionary *o = [NSMutableDictionary dictionaryWithDictionary:item];
    [o setObject:[NSNumber numberWithBool:![[o objectForKey:@"checked"] boolValue]] forKey:@"checked"];
    NSMutableArray *next = [NSMutableArray arrayWithArray:objects];
    [next replaceObjectAtIndex:[objects indexOfObjectIdenticalTo:item] withObject:o];
    [self publish:next selected:[NSArray arrayWithObject:LNKey(o)]];
}
- (void)removeIDs:(NSSet *)keys {
    if (![keys count]) return;
    NSMutableArray *next = [NSMutableArray array];
    for (NSDictionary *o in objects) {
        if ([keys containsObject:LNKey(o)]) continue;
        if (LNConnector(o)) {
            NSString *from = [o objectForKey:@"from"], *to = [o objectForKey:@"to"];
            if ((from && [keys containsObject:from]) || (to && [keys containsObject:to])) {
                NSMutableDictionary *arrow = [NSMutableDictionary dictionaryWithDictionary:o];
                if (from && [keys containsObject:from]) [arrow removeObjectForKey:@"from"];
                if (to && [keys containsObject:to]) [arrow removeObjectForKey:@"to"];
                o = arrow;
            }
        }
        [next addObject:o];
    }
    [self publish:LNReconnectSnapshot(next,NO) selected:nil];
}

- (NSArray *)sample:(NSPoint)p pressure:(CGFloat)pressure {
    NSArray *sample = LNSample(p,pressure);
    if (!penDown || (![gesture isEqual:@"pencil"] && ![gesture isEqual:@"fountain"])) return sample;
    return [sample arrayByAddingObjectsFromArray:[NSArray arrayWithObjects:
        [NSNumber numberWithDouble:penTilt.x], [NSNumber numberWithDouble:penTilt.y], nil]];
}

// Keep the samples in document storage only, even after reopening the note.
// The original frame lets a later restore follow moves, copies and resizes.
static NSDictionary *LNCorrectedInk(NSDictionary *raw, NSDictionary *shape) {
    NSMutableDictionary *item = [NSMutableDictionary dictionaryWithDictionary:shape];
    for (NSString *key in [NSArray arrayWithObjects:@"layer",@"groups",nil])
        if ([raw objectForKey:key]) [item setObject:[raw objectForKey:key] forKey:key];
    [item setObject:[NSDictionary dictionaryWithDictionary:raw] forKey:@"sourceInk"];
    [item setObject:[shape dictionaryWithValuesForKeys:[NSArray arrayWithObjects:@"x",@"y",@"w",@"h",nil]]
             forKey:@"sourceFrame"];
    return item;
}
- (void)held:(NSTimer *)timer {
    if (timer != holdTimer) return;
    holdTimer = nil;
    if (!hold || !draft || ![samples count]) return;
    heldShape = [LNRecognizedShape(draft,zoom) retain];
    if (heldShape) [self setNeedsDisplay:YES];
}
- (void)viewWillMoveToWindow:(NSWindow *)newWindow {
    if (!newWindow) {
        [penMenuTimer invalidate]; penMenuTimer = nil;
        penNear = penDown = penSelect = penErase = penInverted = NO;
        paintedPenCursor = NSZeroRect;
        [self lumenTouchCancelled];
        [self cancelGesture];
    }
    [super viewWillMoveToWindow:newWindow];
}
- (NSString *)inkHexAt:(NSPoint)point marker:(BOOL)marker {
    if (inkColor) return inkColor;
    if (marker) return LMHexFromColor(LMColorAccent());
    // A rendered PDF keeps its original paper when the desktop goes dark.
    // Pin automatic ink to print contrast only inside the rendered page.
    for (NSDictionary *base in objects) {
        if (![[base objectForKey:@"locked"] boolValue]) break;
        if ([LNKind(base) isEqual:@"image"] && ![base objectForKey:@"pixelWidth"] &&
            NSPointInRect(point,LNFrame(base))) return LMHexFromColor(LMRawColor(LMPaletteLightInk));
    }
    return nil;
}
- (NSString *)effectiveMode:(NSString *)mode {
    if (annotationsHidden || newDraft || [mode isEqual:@"hand"]) return @"hand";
    return readOnly ? @"select" : mode;
}
- (void)begin:(NSPoint)point pressure:(CGFloat)pressure mode:(NSString *)mode clicks:(NSInteger)clicks {
    [self finishEditing];
    [self cancelGesture];
    [[self window] makeFirstResponder:self];
    mode = [self effectiveMode:mode];
    if ([mode isEqual:@"hand"]) {
        gesture = @"hand"; start = last = point;
        return;
    }
    BOOL marking = LNMarkingTool(mode);
    if (writingZoom && NSPointInRect(point,[self writingStrip])) {
        if (!NSPointInRect(point,[self writingArea]) || (!marking && ![mode isEqual:@"eraser"])) return;
        inStrip = YES;
    } else if (writingZoom && marking) {
        gesture = @"positionWriting";
        return;
    }
    start = last = [self writingPoint:point];
    // A circle gives its contents a temporary handle. The next stroke
    // outside it continues with the writing tool that made the circle.
    BOOL adjusting = circled && [mode isEqual:tool] &&
        NSPointInRect(start,NSInsetRect(LNSelectionBounds(objects,selection),-LMSpace3/zoom,-LMSpace3/zoom));
    BOOL selecting = adjusting || [mode isEqual:@"select"];
    if (!readOnly && selecting && [selection count]>1) {
        pressBounds = LNSelectionBounds(objects,selection);
        NSPoint handle = LNHandle(pressBounds,zoom);
        if (hypot(start.x-handle.x,start.y-handle.y)*zoom <= LMSpace3) {
            gesture = @"resize";
            return;
        }
    }
    if (!readOnly && selecting && [selection count] == 1 && focusID) {
        NSUInteger index = [self lumenAccessibilityFocusIndex];
        if (index != NSNotFound) {
            NSDictionary *current = [objects objectAtIndex:index];
            pressBounds = LNFrame(current);
            if (LNConnector(current)) {
                NSPoint a = LNStart(current), b = LNEnd(current);
                CGFloat d1 = hypot(start.x-a.x,start.y-a.y), d2 = hypot(start.x-b.x,start.y-b.y);
                if (MIN(d1,d2)*zoom <= LMSpace3) {
                    gesture = d1 < d2 ? @"from" : @"to";
                    return;
                }
            }
            NSPoint handle = LNHandle(pressBounds,zoom);
            if (LNResizable(current) && hypot(start.x-handle.x,start.y-handle.y)*zoom <= LMSpace2) {
                gesture = @"resize";
                return;
            }
        }
    }
    BOOL text = [mode isEqual:@"text"] || [mode isEqual:@"check"];
    NSDictionary *hit = (selecting || text) ? [self hit:start] : nil;
    if (readOnly && hit) {
        [self selectIDs:[NSArray arrayWithObject:LNKey(hit)]];
        return;
    }
    if (!adjusting && [LNKind(hit) isEqual:@"check"] && start.x-LNStart(hit).x <= LMSizeChoiceMark+LMSpace1) {
        [self toggle:hit];
        return;
    }
    if (((text || clicks > 1) && LNText(hit)) ||
        (([mode isEqual:@"text"] || clicks > 1) && (LNShape(hit) || LNConnector(hit)))) { [self edit:hit]; return; }
    if (selecting && hit && ([[NSApp currentEvent] modifierFlags]&(NSShiftKeyMask|NSControlKeyMask))) {
        NSMutableSet *next = [NSMutableSet setWithSet:selection];
        if ([next containsObject:LNKey(hit)]) [next minusSet:[self expandedSelection:[NSSet setWithObject:LNKey(hit)]]];
        else [next addObject:LNKey(hit)];
        [self selectIDs:[next allObjects]];
        return;
    }
    if (!readOnly && (adjusting || (selecting && hit) || (selecting && [selection count]>1 && NSPointInRect(start,pressBounds)))) {
        if (!adjusting && hit && ![selection containsObject:LNKey(hit)]) [self selectIDs:[NSArray arrayWithObject:LNKey(hit)]];
        pressBounds = LNSelectionBounds(objects,selection);
        if (snap) snapTargets = [LNSnapTargets(objects,selection) retain];
        gesture = @"move";
        return;
    }
    if (!selecting && ![mode isEqual:@"eraser"] && ![self canAddArtwork]) { NSBeep(); return; }
    if ([selection count]) [self selectIDs:nil];
    if (text) {
        CGFloat width = MAX(160,MIN(360,NSMaxX([self visiblePaperRect])-start.x));
        NSMutableDictionary *item = LNObject(mode,NSMakeRect(start.x,start.y,width,LMSpace6));
        [self assignLayer:item];
        [self edit:item];
        return;
    }
    if ([mode isEqual:@"eraser"]) {
        gesture = [mode copy]; erased = [NSMutableSet new];
        NSDictionary *o = [self hit:start];
        if (o) [erased addObject:LNKey(o)];
        return;
    }
    gesture = selecting ? @"lasso" : [mode copy];
    if (selecting || marking) {
        samples = [NSMutableArray new];
        [samples addObject:[self sample:start pressure:pressure]];
        if (selecting) return;
        linedStroke = rulerAngle>=0;
        mode = @"ink";
    }
    draft = [LNObject([mode isEqual:@"elbow"] ? @"arrow" : mode,LNBox(start,start)) retain];
    [self assignLayer:draft];
    if ([mode isEqual:@"elbow"]) [draft setObject:@"elbow" forKey:@"route"];
    if (samples) [draft setObject:[NSNumber numberWithInteger:smoothing] forKey:@"smoothing"];
    if (LNBrushTool(gesture)) [draft setObject:gesture forKey:@"brush"];
    if ([gesture isEqual:@"fountain"] && nibAngle>=0)
        [draft setObject:[NSNumber numberWithDouble:nibAngle] forKey:@"nibAngle"];
    if (samples) [draft setObject:samples forKey:@"points"];
    BOOL marker = [gesture isEqual:@"highlighter"];
    CGFloat width = LNStrokeWidth(gesture,inkWidth);
    [draft setObject:[NSNumber numberWithDouble:width] forKey:@"width"];
    if (marker) [draft setObject:[NSNumber numberWithBool:YES] forKey:@"marker"];
    NSString *hex = [self inkHexAt:start marker:marker];
    if (hex) [draft setObject:hex forKey:@"color"];
    if (samples) [self setNeedsDisplayInRect:[self viewRect:NSInsetRect(LNFrame(draft),-LNMaxWidth(draft)-2,-LNMaxWidth(draft)-2)]];
}

- (void)drag:(NSPoint)point pressure:(CGFloat)pressure {
    if (!gesture || [gesture isEqual:@"positionWriting"]) return;
    if ([gesture isEqual:@"hand"]) {
        fitting = reviewingBounds = NO;
        origin = LNOffset(origin,last.x-point.x,last.y-point.y);
        last = point;
        [self viewportChanged];
        return;
    }
    if (writingZoom) [self setNeedsDisplayInRect:[self writingArea]];
    NSPoint p = [self writingPoint:point];
    if (NSEqualPoints(last,p)) {
        if (draft && samples && pressure > LNPressure([samples lastObject])) {
            // A dot can gain pressure without any positional motion.
            [samples addObject:[self sample:p pressure:pressure]];
            CGFloat radius = LNMaxWidth(draft)/2 + LMSpace1;
            [self setNeedsDisplayInRect:[self viewRect:NSInsetRect(LNBox(p,p),-radius,-radius)]];
        }
        return;
    }
    if (samples) {
        // Hold still to preview. Moving beyond the contact tolerance resumes
        // the exact same stroke. Only lifting can commit the correction.
        if (hold && draft && !linedStroke && !inStrip && ![gesture isEqual:@"highlighter"]) {
            if (heldShape && hypot(p.x-holdPoint.x,p.y-holdPoint.y)*zoom > LMDragThreshold) {
                [heldShape release]; heldShape = nil;
                [self setNeedsDisplay:YES];
            }
            if (!heldShape && (!holdTimer || hypot(p.x-holdPoint.x,p.y-holdPoint.y)*zoom > LMDragThreshold)) {
                holdPoint = p;
                NSDate *deadline = [NSDate dateWithTimeIntervalSinceNow:LMTimeInkHold/1000.];
                if (holdTimer) [holdTimer setFireDate:deadline];
                else holdTimer = [NSTimer scheduledTimerWithTimeInterval:LMTimeInkHold/1000.
                    target:self selector:@selector(held:) userInfo:nil repeats:NO];
            }
        }
        [samples addObject:[self sample:p pressure:pressure]];
        if (draft) {
            LNSetFrame(draft, NSUnionRect(LNFrame(draft),LNBox(last,p)));
            CGFloat margin = LNMaxWidth(draft)+LMSpace1+([gesture isEqual:@"fountain"] ? LMSpace3 : 0);
            NSRect dirty = LNBox(last,p);
            // Filtering a new point can change the preceding join and the
            // curve that reaches it. Invalidate that short tail as a unit.
            for (NSUInteger i=3; i<=7 && i<=[samples count]; i++) {
                NSPoint before = LNPoint([samples objectAtIndex:[samples count]-i]);
                dirty = NSUnionRect(dirty,LNBox(before,last));
            }
            [self setNeedsDisplayInRect:[self viewRect:NSInsetRect(dirty,-margin,-margin)]];
        } else [self setNeedsDisplay:YES];
    } else if ([gesture isEqual:@"eraser"]) {
        CGFloat length = hypot(p.x-last.x,p.y-last.y);
        NSUInteger steps = MIN(512,1+length*zoom/LMSpace1);
        for (NSUInteger i=1; i<=steps; ++i) {
            NSDictionary *o = [self hit:LNOffset(last,(p.x-last.x)*i/steps,(p.y-last.y)*i/steps)];
            if (o) [erased addObject:LNKey(o)];
        }
        [self setNeedsDisplay:YES];
    } else if ([gesture isEqual:@"resize"]) {
        [preview release];
        preview = [LNResize(objects,selection,pressBounds,p.x-start.x,p.y-start.y) retain];
        [self setNeedsDisplay:YES];
    } else if ([gesture isEqual:@"move"]) {
        [preview release];
        NSPoint shift = NSMakePoint(p.x-start.x,p.y-start.y);
        if (snap && !([[NSApp currentEvent] modifierFlags]&NSAlternateKeyMask))
            shift = LNSnapToTargets(snapTargets,pressBounds,shift,LMDragThreshold/zoom,&guides);
        else guides = NSMakePoint(NAN,NAN);
        preview = [LNTranslate(objects,selection,shift.x,shift.y) retain];
        [self setNeedsDisplay:YES];
    } else {
        if ([gesture isEqual:@"from"] || [gesture isEqual:@"to"]) {
            NSUInteger index = [self lumenAccessibilityFocusIndex];
            NSMutableDictionary *wire = [NSMutableDictionary dictionaryWithDictionary:[objects objectAtIndex:index]];
            BOOL first = [gesture isEqual:@"from"];
            NSPoint a = first ? p : LNStart(wire), b = first ? LNEnd(wire) : p;
            LNSetFrame(wire,NSMakeRect(a.x,a.y,b.x-a.x,b.y-a.y));
            NSDictionary *target = LNShapeAt(objects,p,LMSpace2/zoom);
            if (target && ![LNKey(target) isEqual:[wire objectForKey:first ? @"to" : @"from"]])
                [wire setObject:LNKey(target) forKey:gesture];
            else [wire removeObjectForKey:gesture];
            NSMutableArray *next = [NSMutableArray arrayWithArray:objects];
            [next replaceObjectAtIndex:index withObject:wire];
            [preview release]; preview = [LNReconnectSnapshot(next,NO) retain];
        } else {
            LNSetFrame(draft,LNConnector(draft) ? NSMakeRect(start.x,start.y,p.x-start.x,p.y-start.y) : LNBox(start,p));
        }
        [self setNeedsDisplay:YES];
    }
    last = p;
}

- (void)end:(NSPoint)point pressure:(CGFloat)pressure {
    if (!gesture) return;
    if ([gesture isEqual:@"positionWriting"]) {
        [self cancelGesture];
        [self positionWritingAt:point];
        [self revealWritingSource];
        return;
    }
    BOOL advance = inStrip && draft && point.x>NSMaxX([self writingArea])-LMSizeTouchTarget;
    NSPoint end=[self paperPoint:point];
    if ([gesture isEqual:@"move"] && [selection count]==1 &&
        hypot(start.x-end.x,start.y-end.y)*zoom<LMDragThreshold && [self followAt:start]) return;
    [self drag:point pressure:pressure];
    if (draft) {
        NSDictionary *item = heldShape ? LNCorrectedInk(draft,heldShape) : draft;
        if (!heldShape && samples && !linedStroke && !inStrip && ![gesture isEqual:@"highlighter"]) {
            NSSet *remove = scratch ? LNScratchTargets(draft,objects,zoom) : nil;
            if ([remove count]) {
                NSMutableSet *keys = [NSMutableSet setWithSet:remove];
                for (NSDictionary *o in objects) if ([keys containsObject:LNKey(o)] && LNArtworkLocked(artboard,o))
                    [keys removeObject:LNKey(o)];
                if ([keys count]) { [self removeIDs:keys]; return; }
            }
            NSSet *inside = circle ? LNCircledIDs(draft,objects,zoom) : nil;
            if ([inside count] && [[self expandedSelection:inside] count]) {
                [self cancelGesture];
                [self selectIDs:[inside allObjects]];
                circled = YES;
                return;
            }
        }
        if (LNConnector(item)) {
            NSDictionary *from = LNShapeAt(objects,LNStart(item),LMSpace2/zoom);
            NSDictionary *to = LNShapeAt(objects,LNEnd(item),LMSpace2/zoom);
            if (from != to) item = LNAttach(item,from,to);
        }
        if (heldShape || [LNKind(item) isEqual:@"ink"] || hypot(last.x-start.x,last.y-start.y)*zoom >= LMSpace1)
            [self publish:[objects arrayByAddingObject:item] selected:heldShape ? [NSArray arrayWithObject:LNKey(item)] : nil];
    } else if ([gesture isEqual:@"lasso"] && [samples count] > 2) {
        NSBezierPath *loop = [NSBezierPath bezierPath];
        [loop moveToPoint:start];
        for (NSArray *v in samples) [loop lineToPoint:LNPoint(v)];
        [loop closePath];
        NSMutableArray *keys = [NSMutableArray array];
        for (NSDictionary *o in objects)
            if ([loop containsPoint:LNCenter(LNFrame(o))]) [keys addObject:LNKey(o)];
        [self selectIDs:keys];
    } else if (preview) {
        BOOL keepCircle = circled;
        [self publish:preview selected:[self selectedIDs]];
        circled = keepCircle;
    } else if (erased) {
        [self removeIDs:erased];
    }
    [self cancelGesture];
    if (advance && writingZoom) [self advanceWritingStrip];
}

- (NSMenu *)menuForEvent:(NSEvent *)event {
    if (gesture || penDown || ![delegate respondsToSelector:@selector(selectionMenu)]) return nil;
    NSPoint point = [self paperPoint:[self convertPoint:[event locationInWindow] fromView:nil]];
    NSDictionary *item = [self hit:point];
    if (item && ![selection containsObject:LNKey(item)]) [self selectIDs:[NSArray arrayWithObject:LNKey(item)]];
    if (![selection count]) return nil;
    [[self window] makeFirstResponder:self];
    return [delegate selectionMenu];
}
- (void)mouseDown:(NSEvent *)event {
    if (!penDown) [self begin:[self convertPoint:[event locationInWindow] fromView:nil]
                      pressure:1 mode:tool clicks:[event clickCount]];
}
- (void)mouseDragged:(NSEvent *)event {
    if (!penDown) [self drag:[self convertPoint:[event locationInWindow] fromView:nil] pressure:1];
}
- (void)mouseUp:(NSEvent *)event {
    if (!penDown) [self end:[self convertPoint:[event locationInWindow] fromView:nil] pressure:1];
}

- (BOOL)lumenAcceptsPen { return YES; }
- (BOOL)lumenDrawsPenCursor { return YES; }
- (NSString *)penMode {
    return (penInverted || penErase) ? @"eraser" : penSelect ? @"select" : tool;
}
// Resolve in view points, even when the page or the magnifier moves under a
// stationary tip. Hover has no meaningful pressure, so show the nominal nib.
- (NSRect)penCursorDrawing:(BOOL)draw {
    if (!penNear || (penDown && ![gesture isEqual:@"eraser"])) return NSZeroRect;
    NSPoint point = [self convertPoint:penWindowPoint fromView:nil];
    if (!NSPointInRect(point,[self bounds])) return NSZeroRect;
    NSString *mode = penDown ? gesture : [self effectiveMode:[self penMode]];
    BOOL strip = writingZoom && NSPointInRect(point,[self writingArea]);
    CGFloat scale = strip ? [self writingScale] : zoom;
    CGFloat width = LNStrokeWidth(mode,inkWidth)*scale;
    LMInkCursorKind kind;
    if ([mode isEqual:@"hand"]) kind = LMInkCursorHand;
    else if ([mode isEqual:@"select"]) kind = LMInkCursorArrow;
    else if (writingZoom && NSPointInRect(point,[self writingStrip]) &&
            (!strip || (!LNMarkingTool(mode) && ![mode isEqual:@"eraser"]))) kind = LMInkCursorArrow;
    else if ([mode isEqual:@"eraser"]) {
        kind = LMInkCursorEraser;
        width = 2*LMSpace1*scale/zoom;  // Same tolerance as hit:, including in the strip.
    } else if (![self canAddArtwork]) kind = LMInkCursorArrow;
    else if (writingZoom && !strip && LNMarkingTool(mode)) kind = LMInkCursorCrosshair;
    else if ([mode isEqual:@"text"] || [mode isEqual:@"check"]) kind = LMInkCursorText;
    else if ([mode isEqual:@"fountain"]) kind = LMInkCursorFountain;
    else if ([mode isEqual:@"pencil"]) kind = LMInkCursorPencil;
    else if ([mode isEqual:@"highlighter"]) kind = LMInkCursorHighlighter;
    else if (LNMarkingTool(mode)) kind = LMInkCursorPen;
    else kind = LMInkCursorCrosshair;

    BOOL fixed = kind==LMInkCursorFountain && nibAngle>=0;
    NSPoint tilt = fixed ? NSZeroPoint : penTilt;
    NSRect bounds = LMInkCursorBounds(kind,point,width,tilt);
    if (!draw) return bounds;
    NSPoint paperPoint = strip ? [self stripPoint:point] : [self paperPoint:point];
    NSString *hex = LNMarkingTool(mode) ? [self inkHexAt:paperPoint marker:kind==LMInkCursorHighlighter] : nil;
    if (fixed) {
        // Match the fixed-angle rotation in LNInkLayers.
        [NSGraphicsContext saveGraphicsState];
        LMInkNib nib = LMInkFountainNib(NSZeroPoint);
        NSAffineTransform *turn = [NSAffineTransform transform];
        [turn translateXBy:point.x yBy:point.y];
        [turn rotateByRadians:nibAngle*M_PI/180.-atan2(nib.major.y,nib.major.x)];
        [turn concat];
        point = NSZeroPoint;
    }
    LMDrawInkCursor(kind,point,width,tilt,LMColorFromHex(hex) ?: LMColorInk());
    if (fixed) [NSGraphicsContext restoreGraphicsState];
    return bounds;
}
- (void)refreshPenCursor {
    // Invalidate the last *painted* position even if several tablet samples
    // arrived between frames. A stroke already supplies its own dirty region.
    NSRect next = [self penCursorDrawing:NO];
    if (!NSIsEmptyRect(paintedPenCursor)) [self setNeedsDisplayInRect:paintedPenCursor];
    if (!NSIsEmptyRect(next) && !NSEqualRects(next,paintedPenCursor)) [self setNeedsDisplayInRect:next];
}
- (void)offerPenTools:(NSTimer *)timer {
    if (penMenuTimer!=timer) return;
    penMenuTimer=nil;
    if (!penSelect || penDown || !penNear || penErase || [self isHiddenOrHasHiddenAncestor] ||
        readOnly || annotationsHidden || [proposals count] || newDraft) return;
    penSelect=NO;
    [self refreshPenCursor];
    [delegate showPenMenuAt:penMenuPoint];
}
- (void)lumenPenButton:(NSInteger)button pressed:(BOOL)pressed point:(NSPoint)point {
    [penMenuTimer invalidate]; penMenuTimer=nil;
    if (button == 1) penSelect = pressed;
    if (button == 2) penErase = pressed;
    penWindowPoint = point;
    [self refreshPenCursor];
    if (button==1 && pressed && !penDown && [delegate respondsToSelector:@selector(showPenMenuAt:)]) {
        penMenuPoint=[self convertPoint:point fromView:nil];
        penMenuTimer=[NSTimer scheduledTimerWithTimeInterval:LMTimeInkHold/1000.
            target:self selector:@selector(offerPenTools:) userInfo:nil repeats:NO];
    }
}
- (void)lumenPen:(NSString *)phase point:(NSPoint)windowPoint pressure:(CGFloat)p
            tilt:(NSPoint)tilt eraser:(BOOL)eraser time:(NSTimeInterval)time {
    if ([phase isEqual:@"leave"] || [phase isEqual:@"cancel"]) {
        [penMenuTimer invalidate]; penMenuTimer=nil;
        if (penDown) [self cancelGesture];
        penNear = penDown = penSelect = penErase = penInverted = NO;
        [self refreshPenCursor];
        return;
    }
    if (!penNear) {
        [self lumenTouchCancelled];
        penNear = YES;
    }
    penWindowPoint = windowPoint;
    penTilt = tilt;
    penInverted = eraser;
    NSPoint point = [self convertPoint:windowPoint fromView:nil];
    if ([phase isEqual:@"down"]) {
        [penMenuTimer invalidate]; penMenuTimer=nil;
        penDown = YES;
        [self begin:point pressure:p mode:[self penMode] clicks:1];
    } else if (penDown && [phase isEqual:@"move"]) {
        [self drag:point pressure:p];
    } else if (penDown && [phase isEqual:@"up"]) {
        [self end:point pressure:p];
        penDown = NO;
    }
    [self refreshPenCursor];
}

- (BOOL)lumenAcceptsMultiTouch { return YES; }
- (void)lumenTouchCancelled {
    if (fingerGesture) [self cancelGesture];
    fingerGesture = NO;
    possibleTap=chord=tapReleased=deferredFinger=NO;
    [touches removeAllObjects];
}
- (void)lumenTouchDown:(int)tid point:(NSPoint)p time:(NSTimeInterval)time {
    if (pinching) [self lumenSetZoom:pinchZoom at:NSZeroPoint phase:LMZoomCancel];
    if (penNear) return;
    if (![touches count]) {
        chord=!editor && !newDraft && !readOnly && !annotationsHidden && ![proposals count];
        peakTouches=0; tapReleased=NO; touchBegan=time;
    } else if (tapReleased || [touches count]>=3) chord=NO;
    if (fingerGesture) { [self cancelGesture]; fingerGesture = deferredFinger = NO; }
    possibleTap=!fingerDrawing && ![touches count]; touchStart=p;
    [touches setObject:[NSValue valueWithPoint:p] forKey:[NSNumber numberWithInt:tid]];
    peakTouches=MAX(peakTouches,[touches count]);
    if ([touches count] == 1 && fingerDrawing) {
        fingerGesture = YES;
        // These tools can open an editor or tick a box on contact. Wait
        // until this is known to be one finger before committing either.
        deferredFinger = [tool isEqual:@"check"] || [tool isEqual:@"text"] || [tool isEqual:@"select"];
        if (!deferredFinger) [self begin:p pressure:1 mode:tool clicks:1];
    }
}
- (void)lumenTouchMoved:(int)tid point:(NSPoint)p time:(NSTimeInterval)time {
    NSNumber *key = [NSNumber numberWithInt:tid];
    NSValue *value = [touches objectForKey:key];
    if (penNear || !value) return;
    // Keep original contact locations until the movement threshold. A
    // stationary history tap should leave the viewport exactly as it was.
    NSPoint initial = fingerGesture ? touchStart : [value pointValue];
    if (hypot(p.x-initial.x,p.y-initial.y)>=LMDragThreshold) chord=NO;
    if (deferredFinger) {
        if (hypot(p.x-initial.x,p.y-initial.y)<LMDragThreshold) return;
        deferredFinger=NO;
        [self begin:touchStart pressure:1 mode:tool clicks:1];
    }
    if (!fingerGesture && (chord || (possibleTap && hypot(p.x-touchStart.x,p.y-touchStart.y)<LMDragThreshold))) return;
    possibleTap=NO;
    if (peakTouches>2) return;
    NSPoint a = [value pointValue], b = p;
    if (fingerGesture) [self drag:p pressure:1];
    else {
        [self finishEditing];
        if ([touches count] == 2) {
            for (NSNumber *other in touches) if (![other isEqual:key]) {
                NSPoint q = [[touches objectForKey:other] pointValue];
                CGFloat before = hypot(a.x-q.x,a.y-q.y), after = hypot(p.x-q.x,p.y-q.y);
                a = LMInkMidpoint(a,q); b = LMInkMidpoint(b,q);
                if (before > LMSpace2 && after > LMSpace2) [self zoom:zoom*after/before at:a];
            }
        }
        fitting = reviewingBounds = NO;
        origin = LNOffset(origin,a.x-b.x,a.y-b.y);
        [self viewportChanged];
    }
    [touches setObject:[NSValue valueWithPoint:p] forKey:key];
}
- (void)lumenTouchUp:(int)tid point:(NSPoint)p time:(NSTimeInterval)time {
    NSNumber *key = [NSNumber numberWithInt:tid];
    NSValue *value = [touches objectForKey:key];
    if (!value) return;
    if (time<touchBegan || time-touchBegan > LMTimeInkHold/1000. ||
        hypot(p.x-[value pointValue].x,p.y-[value pointValue].y)>=LMDragThreshold) chord=NO;
    tapReleased=YES;
    if (deferredFinger) {
        deferredFinger=NO;
        [self begin:touchStart pressure:1 mode:tool clicks:1];
    }
    if (fingerGesture) [self end:p pressure:1];
    [touches removeObjectForKey:key]; fingerGesture = NO;
    if (possibleTap && !penNear && !annotationsHidden && hypot(p.x-touchStart.x,p.y-touchStart.y)<LMDragThreshold) {
        if (writingZoom) {
            if (!NSPointInRect(p,[self writingStrip])) {
                [self positionWritingAt:p];
                [self revealWritingSource];
            }
        } else [self followAt:[self paperPoint:p]];
    }
    possibleTap=NO;
    if (![touches count] && chord && !penNear && !newDraft && !readOnly && !annotationsHidden && ![proposals count]) {
        chord=NO;
        if (peakTouches==2 && [delegate respondsToSelector:@selector(undo:)]) [delegate undo:self];
        else if (peakTouches==3 && [delegate respondsToSelector:@selector(redo:)]) [delegate redo:self];
    }
}

- (void)delete:(id)sender { [self removeIDs:selection]; }
- (void)selectAll:(id)sender { [self selectIDs:[self lumenAccessibilityItemIDs]]; }
- (NSString *)accessibilityLabel { return @"Note canvas"; }
- (NSArray *)accessibleObjects {
    if (newDraft) return proposals;
    if (!annotationsHidden) return objects;
    NSUInteger count=0;
    for (NSDictionary *item in objects) {
        if (![[item objectForKey:@"locked"] boolValue]) break;
        count++;
    }
    return [objects subarrayWithRange:NSMakeRange(0,count)];
}
- (NSArray *)lumenAccessibilityItemIDs { return [[self accessibleObjects] valueForKey:@"id"]; }
- (NSString *)lumenAccessibilityLabelAtIndex:(NSUInteger)index {
    NSArray *visible = [self accessibleObjects];
    if (index >= [visible count]) return nil;
    NSDictionary *o = [visible objectAtIndex:index];
    NSString *type = LNKind(o), *text = [o objectForKey:@"text"];
    if ([type isEqual:@"reference"]) return [NSString stringWithFormat:@"%@, %@",
        [[o objectForKey:@"ids"] count] ? @"Live excerpt" : @"Linked note",
        [[self previewForCard:o] objectForKey:@"title"] ?: @"Note unavailable"];
    if ([type isEqual:@"check"]) return [NSString stringWithFormat:@"%@, %@",
        [[o objectForKey:@"checked"] boolValue] ? @"Checked" : @"Unchecked", text];
    if ([text length]) return text;
    if ([[o objectForKey:@"brush"] isEqual:@"fountain"]) return @"Fountain pen stroke";
    if ([[o objectForKey:@"brush"] isEqual:@"brush"]) return @"Brush stroke";
    if ([[o objectForKey:@"route"] isEqual:@"elbow"]) return @"Elbow connector";
    if ([[o objectForKey:@"brush"] isEqual:@"fineliner"]) return @"Fineliner stroke";
    if ([[o objectForKey:@"brush"] isEqual:@"pencil"]) return @"Pencil stroke";
    if ([type isEqual:@"ink"]) return [[o objectForKey:@"marker"] boolValue] ? @"Highlight" : @"Pen stroke";
    if ([type isEqual:@"rect"]) return @"Rectangle";
    return [type capitalizedString];
}
- (NSRect)lumenAccessibilityFrameAtIndex:(NSUInteger)index {
    NSArray *visible = [self accessibleObjects];
    if (index >= [visible count]) return NSZeroRect;
    return NSIntersectionRect([self bounds],[self viewRect:LNFrame([visible objectAtIndex:index])]);
}
- (NSIndexSet *)lumenAccessibilitySelection {
    NSMutableIndexSet *result = [NSMutableIndexSet indexSet];
    NSUInteger i = 0;
    for (NSDictionary *o in objects) {
        if ([selection containsObject:LNKey(o)]) [result addIndex:i];
        i++;
    }
    return result;
}
- (NSUInteger)lumenAccessibilityFocusIndex {
    return focusID ? [[self lumenAccessibilityItemIDs] indexOfObject:focusID] : NSNotFound;
}
- (BOOL)lumenAccessibilitySetSelection:(NSIndexSet *)indexes {
    if (newDraft || annotationsHidden || ([indexes count] && [indexes lastIndex] >= [objects count])) return NO;
    [self selectIDs:[[self lumenAccessibilityItemIDs] objectsAtIndexes:indexes]];
    return YES;
}
- (BOOL)lumenAccessibilityFocusAtIndex:(NSUInteger)index {
    if (newDraft || index >= [[self accessibleObjects] count] || ![[self window] makeFirstResponder:self]) return NO;
    NSDictionary *o = [objects objectAtIndex:index];
    [focusID release]; focusID = [LNKey(o) copy];
    NSRect rect = [self viewRect:LNFrame(o)];
    if (!NSIntersectsRect(rect,[self bounds])) {
        origin = LNOffset(origin,NSMidX(rect)-NSMidX([self bounds]),NSMidY(rect)-NSMidY([self bounds]));
        fitting = reviewingBounds = NO;
    }
    [self viewportChanged];
    return YES;
}
- (BOOL)lumenAccessibilityActivateAtIndex:(NSUInteger)index {
    if (readOnly || annotationsHidden || ![self lumenAccessibilityFocusAtIndex:index]) return NO;
    NSDictionary *item = [objects objectAtIndex:index];
    if (LNArtworkLocked(artboard,item)) return NO;
    if ([LNKind(item) isEqual:@"reference"] && [delegate respondsToSelector:@selector(openCanvasItem:label:)])
        [delegate openCanvasItem:item label:nil];
    else if ([LNKind(item) isEqual:@"check"]) [self toggle:item];
    else if (LNText(item) || LNShape(item) || LNConnector(item)) [self edit:item];
    else [self selectIDs:[NSArray arrayWithObject:LNKey(item)]];
    return YES;
}

- (void)keyDown:(NSEvent *)event {
    if (LMNavigationKey(event) && ([self navigationInteractionActive] || ![selection count])) return;
    if (newDraft || annotationsHidden) { [super keyDown:event]; return; }
    NSString *chars = [event charactersIgnoringModifiers];
    unichar key = [chars length] ? [chars characterAtIndex:0] : 0;
    NSUInteger flags = [event modifierFlags];
    if (writingZoom && key == NSCarriageReturnCharacter) [self advanceWritingLine:nil];
    else if (key == 27) {
        if (gesture) [self cancelGesture];
        else if (writingZoom) [self toggleWritingZoom:nil];
        else if (rulerAngle>=0) [self setRulerAngle:-1];
        else [self selectIDs:nil];
    } else if (key == NSDeleteCharacter || key == NSBackspaceCharacter || key == NSDeleteFunctionKey)
        [self delete:nil];
    else if ((key == NSCarriageReturnCharacter || key == ' ') && focusID)
        [self lumenAccessibilityActivateAtIndex:[self lumenAccessibilityFocusIndex]];
    else if (key == NSCarriageReturnCharacter && ([tool isEqual:@"text"] || [tool isEqual:@"check"]))
        [self begin:LNCenter([self bounds]) pressure:1 mode:tool clicks:1];
    else if (key >= NSUpArrowFunctionKey && key <= NSRightArrowFunctionKey && [objects count]) {
        NSInteger dx = (key == NSRightArrowFunctionKey) - (key == NSLeftArrowFunctionKey);
        NSInteger dy = (key == NSDownArrowFunctionKey) - (key == NSUpArrowFunctionKey);
        if ((flags & NSAlternateKeyMask) && [selection count]) {
            CGFloat delta = flags & NSShiftKeyMask ? 10 : 1;
            BOOL resize = (flags & NSControlKeyMask) != 0;
            NSArray *next = resize ? LNResize(objects,selection,LNSelectionBounds(objects,selection),dx*delta,dy*delta)
                                   : LNTranslate(objects,selection,dx*delta,dy*delta);
            [self publish:next selected:[self selectedIDs]];
        } else {
            NSInteger index = [self lumenAccessibilityFocusIndex], step = dx+dy;
            NSString *currentGroup = index==NSNotFound ? nil : LNOuterGroup([objects objectAtIndex:index]);
            index = index == NSNotFound ? (step>0 ? 0 : (NSInteger)[objects count]-1) : index+step;
            for (; index>=0 && index<(NSInteger)[objects count]; index+=step) {
                NSDictionary *candidate = [objects objectAtIndex:index];
                if ((!readOnly && LNArtworkLocked(artboard,candidate)) ||
                    [currentGroup isEqual:LNOuterGroup(candidate)]) continue;
                [self selectIDs:[NSArray arrayWithObject:LNKey(candidate)]];
                [self lumenAccessibilityFocusAtIndex:index];
                break;
            }
        }
    } else [super keyDown:event];
}

// A private, in-process copy preserves editable objects without deserializing
// untrusted geometry from another clipboard owner. Other apps get text or PNG.
static NSArray *copied;
static NSInteger copiedGeneration;
- (BOOL)copySelection {
    NSMutableArray *items = [NSMutableArray array], *lines = [NSMutableArray array];
    NSRect bounds = NSZeroRect;
    for (NSDictionary *o in objects) {
        if (![selection containsObject:LNKey(o)]) continue;
        [items addObject:o];
        if (LNText(o)) [lines addObject:[o objectForKey:@"text"] ?: @""];
        bounds = NSUnionRect(bounds,LNFrame(o));
    }
    if (![items count]) return NO;
    NSPasteboard *board = [NSPasteboard generalPasteboard];
    if ([items count] == [lines count]) {
        if (!LMCopyPlainText([lines componentsJoinedByString:@"\n"],self,[self viewRect:bounds])) return NO;
    } else {
        NSDictionary *note = [NSDictionary dictionaryWithObjectsAndKeys:items,@"objects",[artboard objectForKey:@"layers"],@"layers",nil];
        NSData *png = LNExport(note,@"png",NULL);
        if (![png length]) return NO;
        [board declareTypes:[NSArray arrayWithObject:@"image/png"] owner:nil];
        if (![board setData:png forType:@"image/png"]) return NO;
    }
    [copied release]; copied = [items copy];
    copiedGeneration = [board changeCount];
    return YES;
}
- (void)copy:(id)sender { if (![self copySelection]) NSBeep(); }
- (void)cut:(id)sender { if ([self copySelection]) [self delete:nil]; else NSBeep(); }
- (void)pasteObjects:(NSArray *)source {
    if (![self canAddArtwork]) { NSBeep(); return; }
    NSMutableArray *items = [NSMutableArray array];
    NSMutableDictionary *remap = [NSMutableDictionary dictionary];
    NSMutableDictionary *groupIDs = [NSMutableDictionary dictionary];
    NSRect box = NSZeroRect;
    for (NSDictionary *o in source) {
        [remap setObject:[[NSUUID UUID] UUIDString] forKey:LNKey(o)];
        box = NSUnionRect(box,LNFrame(o));
    }
    for (NSDictionary *o in source) {
        NSMutableDictionary *next = [NSMutableDictionary dictionaryWithDictionary:o];
        [self assignLayer:next];
        [next setObject:[remap objectForKey:LNKey(o)] forKey:@"id"];
        if (LNOuterGroup(o)) [next setObject:LNRemappedGroups(o,groupIDs) forKey:@"groups"];
        for (NSString *key in [NSArray arrayWithObjects:@"from",@"to",nil]) {
            NSString *value = [o objectForKey:key];
            if (!value) continue;
            if ([remap objectForKey:value]) [next setObject:[remap objectForKey:value] forKey:key];
            else [next removeObjectForKey:key];
        }
        [items addObject:next];
    }
    NSArray *keys = [remap allValues];
    NSRect viewport = [self visiblePaperRect];
    CGFloat dx = LMSpace4/zoom, dy = dx;
    if (!NSIntersectsRect(viewport,NSOffsetRect(box,dx,dy))) {
        dx = NSMidX(viewport)-NSMidX(box);
        dy = NSMidY(viewport)-NSMidY(box);
    }
    [self publish:[objects arrayByAddingObjectsFromArray:LNTranslate(items,[NSSet setWithArray:keys],dx,dy)] selected:keys];
}

- (void)paste:(id)sender {
    [self finishEditing];
    if (![self canAddArtwork]) { NSBeep(); return; }
    NSPasteboard *board = [NSPasteboard generalPasteboard];
    if (copied && [board changeCount] == copiedGeneration) { [self pasteObjects:copied]; return; }
    [copied release]; copied = nil;
    NSRect viewport = [self visiblePaperRect];
    if ([[board types] containsObject:@"image/png"]) {
        NSData *png = [board dataForType:@"image/png"];
        uint32_t size[2];
        if ([png length] < 24 || [png length] > 16*1024*1024 || memcmp([png bytes],"\x89PNG\r\n\x1a\n",8)) {
            NSBeep(); return;
        }
        [png getBytes:size range:NSMakeRange(16,8)];
        CGFloat w = ntohl(size[0]), h = ntohl(size[1]);
        if (!w || !h || w>16384 || h>16384 || w*h>24*1024*1024) { NSBeep(); return; }
        NSImage *image = [[[NSImage alloc] initWithData:png] autorelease];
        if (![image isValid]) { NSBeep(); return; }
        CGFloat ratio = MIN(1,LMCanvasFit(NSMakeSize(NSWidth(viewport)*.8,NSHeight(viewport)*.8),NSMakeSize(w,h),NO));
        w *= ratio; h *= ratio;
        NSMutableDictionary *o = LNObject(@"image",NSMakeRect(NSMidX(viewport)-w/2,NSMidY(viewport)-h/2,w,h));
        NSString *base64 = [png base64EncodedStringWithOptions:0];
        [o setObject:base64 forKey:@"png"];
        [images setObject:image forKey:base64 cost:[image size].width*[image size].height];
        [self append:o];
    } else {
        NSString *text = [board stringForType:NSStringPboardType];
        if (![text length]) { NSBeep(); return; }
        CGFloat width = MAX(160,MIN(360,NSWidth(viewport)*.8));
        NSSize size = LNTextSize(text,width,NO);
        NSMutableDictionary *o = LNObject(@"text",NSMakeRect(NSMidX(viewport)-size.width/2,
            MAX(NSMinY(viewport)+LMSpace4,NSMidY(viewport)-size.height/2),size.width,size.height));
        [o setObject:text forKey:@"text"];
        [self append:o];
    }
}

// Explicit refinement uses the same recognizer as a hold. Reject uncertain
// strokes instead of silently flattening handwriting into a straight line.
- (void)refineSelection:(id)sender {
    NSMutableArray *next = [NSMutableArray arrayWithArray:objects];
    BOOL changed = NO;
    NSUInteger index = 0;
    for (NSDictionary *o in objects) {
        if ([selection containsObject:LNKey(o)] && [LNKind(o) isEqual:@"ink"]) {
            NSDictionary *shape = LNRecognizedShape(o,zoom);
            if (shape) {
                [next replaceObjectAtIndex:index withObject:LNCorrectedInk(o,shape)];
                changed = YES;
            }
        }
        index++;
    }
    if (changed) [self publish:LNReconnectSnapshot(next,NO) selected:[self selectedIDs]];
    else NSBeep();
}
- (BOOL)canRestoreInk {
    for (NSDictionary *o in objects)
        if ([selection containsObject:LNKey(o)] && [o objectForKey:@"sourceInk"]) return YES;
    return NO;
}
- (void)restoreInk:(id)sender {
    NSMutableArray *next = [NSMutableArray arrayWithArray:objects];
    NSUInteger index = 0;
    for (NSDictionary *o in objects) {
        if ([selection containsObject:LNKey(o)]) {
            NSDictionary *restored = LNOriginalInk(o);
            if (restored) [next replaceObjectAtIndex:index withObject:restored];
        }
        index++;
    }
    [self publish:next selected:[self selectedIDs]];
}
- (NSRect)selectionBounds { return LNSelectionBounds(objects,selection); }
- (void)positionSelection:(NSRect)rect {
    [self finishEditing];
    if (readOnly || proposals || annotationsHidden || ![selection count] || NSIsEmptyRect(rect)) return;
    if (!(fabs(NSMinX(rect))<=100000 && fabs(NSMinY(rect))<=100000 &&
          NSWidth(rect)>=.1 && NSHeight(rect)>=.1 && NSWidth(rect)<=100000 && NSHeight(rect)<=100000)) return;
    NSRect from = [self selectionBounds];
    if ([selection count]==1 && LNText(LNFind(objects,[selection anyObject]))) rect.size = from.size;
    NSArray *next = LNScaleSelection(objects,selection,from,rect);
    if (![next isEqual:objects]) [self publish:next selected:[self selectedIDs]];
}
- (BOOL)canGroupSelection {
    if (readOnly || proposals || annotationsHidden || [selection count]<2) return NO;
    // A group belongs to one layer so hiding or locking that layer can
    // never leave a partially editable group. An existing group is one unit.
    NSString *layer = nil, *first = nil;
    BOOL multiple = NO;
    for (NSDictionary *item in objects) if ([selection containsObject:LNKey(item)]) {
        if ([[item objectForKey:@"groups"] count] >= LNGroupLimit) return NO;
        if (!layer) layer = LNLayerID(item);
        else if (![layer isEqual:LNLayerID(item)]) return NO;
        NSString *unit = LNOuterGroup(item) ?: LNKey(item);
        if (!first) first = unit;
        else if (![first isEqual:unit]) multiple = YES;
    }
    return multiple;
}
- (BOOL)canUngroupSelection {
    if (readOnly || proposals || annotationsHidden || ![selection count]) return NO;
    for (NSDictionary *item in objects)
        if ([selection containsObject:LNKey(item)] && LNOuterGroup(item)) return YES;
    return NO;
}
- (void)groupSelection:(BOOL)group {
    [self finishEditing];
    if (!(group ? [self canGroupSelection] : [self canUngroupSelection])) return;
    NSString *key = group ? [[NSUUID UUID] UUIDString] : nil;
    NSMutableArray *result = [NSMutableArray arrayWithCapacity:[objects count]];
    for (NSDictionary *item in objects) {
        if (![selection containsObject:LNKey(item)] || (!group && !LNOuterGroup(item))) {
            [result addObject:item];
            continue;
        }
        NSMutableDictionary *next = [NSMutableDictionary dictionaryWithDictionary:item];
        NSMutableArray *path = [NSMutableArray arrayWithArray:[item objectForKey:@"groups"] ?: [NSArray array]];
        if (group) [path insertObject:key atIndex:0];
        else [path removeObjectAtIndex:0];
        if ([path count]) [next setObject:path forKey:@"groups"];
        else [next removeObjectForKey:@"groups"];
        [result addObject:next];
    }
    [self publish:result selected:[self selectedIDs]];
}
- (void)arrangeSelection:(NSString *)command {
    if (![selection count]) return;
    if ([command isEqual:@"duplicate"]) {
        NSMutableArray *items = [NSMutableArray array];
        for (NSDictionary *o in objects) if ([selection containsObject:LNKey(o)]) [items addObject:o];
        [self pasteObjects:items];
        return;
    }
    NSArray *next = LNArrange(objects,selection,command);
    if (![next isEqual:objects]) [self publish:next selected:[self selectedIDs]];
}
- (void)insertStencil:(NSString *)name {
    [self finishEditing];
    if (![self canAddArtwork]) { NSBeep(); return; }
    NSRect area = [self visiblePaperRect];
    if ([[self superview] respondsToSelector:@selector(canvasBottomInset)])
        area.size.height -= [[self superview] canvasBottomInset]/zoom;
    NSArray *items = LNStencil(name,LNCenter(area));
    if (![items count]) return;
    // Start adjacent to the selection when adding another wireframe.
    // Leave an existing page where it is and expand the view if needed.
    NSRect prior = LNSelectionBounds(objects,selection);
    if (!NSIsEmptyRect(prior) && NSIntersectsRect(area,prior)) {
        NSRect box = NSZeroRect;
        for (NSDictionary *item in items) box = NSUnionRect(box,LNFrame(item));
        NSPoint center = NSHeight(area)>NSWidth(area) ?
            NSMakePoint(NSMidX(prior),NSMaxY(prior)+LMSpace6+NSHeight(box)/2) :
            NSMakePoint(NSMaxX(prior)+LMSpace6+NSWidth(box)/2,NSMidY(prior));
        items = LNStencil(name,center);
    }
    NSMutableArray *next = [NSMutableArray arrayWithArray:objects];
    for (NSDictionary *item in items) {
        NSMutableDictionary *part = [NSMutableDictionary dictionaryWithDictionary:item];
        [self assignLayer:part];
        [next addObject:part];
    }
    [self publish:next selected:[items valueForKey:@"id"]];
    NSRect box = LNSelectionBounds(objects,selection);
    if (!NSContainsRect(area,box)) {
        if (!NSIntersectsRect(area,prior)) [self zoomToSelection:nil];
        else {
            [self fitRect:NSUnionRect(prior,box) review:NO];
            fitting = NO;
        }
    }
}
@end
