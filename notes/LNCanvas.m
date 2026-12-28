// SPDX-License-Identifier: GPL-2.0-or-later
#import "LNCanvas.h"
#import "LNGeometry.h"
#import "LNExport.h"
#import "../kit/LumenClipboard.h"
#include <arpa/inet.h>
#import "../kit/LumenKit.h"
#import "../kit/LumenScroll.h"
#import "../kit/LumenInk.h"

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

static NSArray *LNMovedSample(NSArray *sample, NSPoint point) {
    NSMutableArray *result = [NSMutableArray arrayWithArray:sample];
    [result replaceObjectAtIndex:0 withObject:[NSNumber numberWithDouble:point.x]];
    [result replaceObjectAtIndex:1 withObject:[NSNumber numberWithDouble:point.y]];
    return result;
}

static CGFloat LNMaxWidth(NSDictionary *o) {
    return LNValue(o,@"width") * ([[o objectForKey:@"brush"] isEqual:@"pencil"] ? 2.5 : 1);
}

// Ink bounds reject most objects cheaply. Do not erase a whole word just
// because a finger entered the whitespace between two strokes.
static BOOL LNHit(NSDictionary *o, NSPoint p, CGFloat tolerance) {
    CGFloat reach = tolerance + LNMaxWidth(o)/2;
    NSRect rect = LNFrame(o);
    if (!NSPointInRect(p, NSInsetRect(rect, -reach, -reach))) return NO;
    if ([LNKind(o) isEqual:@"arrow"])
        return LMInkDistanceToSegment(p, LNStart(o), LNEnd(o)) <= reach;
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
        if (LNShape(o) && LNHit(o, p, tolerance)) return o;
    return nil;
}

static BOOL LNResizable(NSDictionary *o) {
    return LNShape(o) || [LNKind(o) isEqual:@"image"] || [LNKind(o) isEqual:@"ink"];
}

static NSPoint LNHandle(NSDictionary *o, CGFloat zoom) {
    NSRect rect = LNFrame(o);
    return NSMakePoint(NSMaxX(rect)+LMSpace1/zoom,NSMaxY(rect)+LMSpace1/zoom);
}

static NSArray *LNResize(NSArray *list, NSString *key, CGFloat dx, CGFloat dy) {
    NSMutableArray *result = [NSMutableArray arrayWithArray:list];
    NSUInteger index = 0;
    for (NSDictionary *item in list) {
        if (![LNKey(item) isEqual:key]) { ++index; continue; }
        if (!LNResizable(item)) break;
        NSRect rect = LNFrame(item);
        CGFloat w = NSWidth(rect), h = NSHeight(rect);
        CGFloat width = MAX(1,w+dx), height = MAX(1,h+dy);
        NSMutableDictionary *o = [NSMutableDictionary dictionaryWithDictionary:item];
        // Scale ink and photos uniformly. A nearly vertical or horizontal
        // stroke has almost zero width or height, so use the long axis.
        if (!LNShape(o)) {
            CGFloat factor = MAX(.01,(width*w+height*h)/(w*w+h*h));
            width = factor*w; height = factor*h;
            if ([LNKind(o) isEqual:@"ink"]) {
                NSMutableArray *points = [NSMutableArray array];
                for (NSArray *v in [o objectForKey:@"points"]) {
                    NSPoint p = LNPoint(v);
                    [points addObject:LNMovedSample(v,LNOffset(rect.origin,(p.x-NSMinX(rect))*factor,
                                                          (p.y-NSMinY(rect))*factor))];
                }
                [o setObject:points forKey:@"points"];
                [o setObject:[NSNumber numberWithDouble:MIN(160, MAX(.2,LNValue(item,@"width")*factor))] forKey:@"width"];
            }
        }
        rect.size = NSMakeSize(width,height);
        LNSetFrame(o,rect);
        [result replaceObjectAtIndex:index withObject:o];
        break;
    }
    return LNReconnectSnapshot(result,NO);
}

static NSArray *LNTranslate(NSArray *list, NSSet *keys, CGFloat dx, CGFloat dy) {
    NSMutableArray *result = [NSMutableArray arrayWithCapacity:[list count]];
    for (NSDictionary *item in list) {
        if (![keys containsObject:LNKey(item)]) { [result addObject:item]; continue; }
        NSMutableDictionary *o = [NSMutableDictionary dictionaryWithDictionary:item];
        [o setObject:[NSNumber numberWithDouble:LNValue(o,@"x")+dx] forKey:@"x"];
        [o setObject:[NSNumber numberWithDouble:LNValue(o,@"y")+dy] forKey:@"y"];
        if ([o objectForKey:@"points"]) {
            NSMutableArray *points = [NSMutableArray array];
            for (NSArray *v in [o objectForKey:@"points"])
                [points addObject:LNMovedSample(v,LNOffset(LNPoint(v),dx,dy))];
            [o setObject:points forKey:@"points"];
        }
        [result addObject:o];
    }
    return LNReconnectSnapshot(result,NO);
}

@interface NSView (LNCanvasOcclusion)
- (CGFloat)canvasBottomInset;
@end

@implementation LNCanvas
- (id)initWithFrame:(NSRect)frame {
    if ((self = [super initWithFrame:frame])) {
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
        tool = @"pen";
        paper = @"plain";
    }
    return self;
}

- (void)dealloc {
    [editor setDelegate:nil];
    [editor release]; [editing release]; [objects release]; [frames release]; [paper release];
    [tool release]; [inkColor release]; [selection release]; [focusID release];
    [touches release]; [paths release]; [images release]; [overview release]; [gesture release];
    [samples release]; [draft release]; [erased release]; [preview release]; [proposals release];
    [super dealloc];
}

- (BOOL)isFlipped { return YES; }
- (BOOL)isOpaque { return YES; }
- (BOOL)acceptsFirstResponder { return YES; }
- (BOOL)acceptsFirstMouse:(NSEvent *)event { return YES; }
- (void)setDelegate:(id)owner { delegate = owner; }

- (void)cancelGesture {
    [gesture release]; gesture = nil;
    [preview release]; preview = nil;
    [samples release]; samples = nil;
    [draft release]; draft = nil;
    [erased release]; erased = nil;
    [self setNeedsDisplay:YES];
}

- (void)setTool:(NSString *)name {
    [self finishEditing];
    [self cancelGesture];
    NSString *copy = [name copy];
    [tool release]; tool = copy;
}
- (void)setInkWidth:(CGFloat)width { inkWidth = MAX(.5, MIN(32, width)); }
- (void)setInkColor:(NSString *)hex {
    NSString *copy = [hex copy];
    [inkColor release]; inkColor = copy;
}
- (void)setFingerDrawing:(BOOL)enabled { fingerDrawing = enabled; }
- (NSArray *)selectedIDs {
    if (![selection count]) return [NSArray array];
    NSMutableArray *keys = [NSMutableArray array];
    for (NSDictionary *o in objects)
        if ([selection containsObject:LNKey(o)]) [keys addObject:LNKey(o)];
    return keys;
}
- (void)selectIDs:(NSArray *)keys {
    [selection removeAllObjects];
    [selection addObjectsFromArray:keys ?: [NSArray array]];
    if ([selection count]) [selection intersectSet:[NSSet setWithArray:[objects valueForKey:@"id"]]];
    [focusID release]; focusID = [[[self selectedIDs] lastObject] copy];
    [self setNeedsDisplay:YES];
    if ([delegate respondsToSelector:@selector(canvasSelectionChanged:)])
        [delegate canvasSelectionChanged:self];
    LMAccessibilityCollectionDidChange(self);
}

// Cull offscreen objects and reject hit tests without parsing dictionaries
// in the input loop. Reuse the rectangles of unchanged objects after an edit.
- (void)replaceSnapshot:(NSArray *)values {
    NSArray *copy = [values copy] ?: [NSArray new];
    NSUInteger count = [copy count], previous = [objects count];
    BOOL invalidate = count < NSMaxRange(overviewRange);
    [frames setLength:count*sizeof(NSRect)];
    NSRect *rects = [frames mutableBytes];
    for (NSUInteger i = 0; i < count; i++) {
        NSDictionary *o = [copy objectAtIndex:i];
        if (i < previous && [objects objectAtIndex:i] == o) continue;
        if (NSLocationInRange(i,overviewRange)) invalidate = YES;
        CGFloat size = LNMaxWidth(o)/2;
        if ([LNKind(o) isEqual:@"arrow"]) size += LMSpace3+LNValue(o,@"width");
        rects[i] = NSInsetRect(LNFrame(o),-size,-size);
    }
    if (invalidate) { [overview release]; overview = nil; overviewRange = NSMakeRange(0,0); }
    [objects release]; objects = copy;
}
- (void)showObjects:(NSArray *)values paper:(NSString *)style {
    if ([paper isEqual:style] && [objects isEqual:values]) return;
    [self cancelGesture];
    [self replaceSnapshot:values];
    NSString *page = [style copy] ?: @"plain";
    [paper release]; paper = page;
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
- (void)showProposedObjects:(NSArray *)proposed {
    NSArray *copy = [proposed copy];
    [proposals release]; proposals = copy;
    if (![proposals count] && reviewingBounds) {
        reviewingBounds = NO;
        zoom = savedZoom; origin = savedOrigin; fitting = savedFitting;
        if (fitting) [self zoomToFit:nil];
        LMAccessibilityCollectionDidChange(self);
    }
    [self setNeedsDisplay:YES];
}
- (void)publish:(NSArray *)values selected:(NSArray *)keys {
    [self replaceSnapshot:values];
    [self cancelGesture];
    [self selectIDs:keys];
    [delegate canvas:self replaceObjects:objects];
    if (fitting) [self zoomToFit:nil];
}
- (void)append:(NSDictionary *)o {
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
- (void)resetViewport {
    reviewingBounds = NO;
    fitting = NO; zoom = 1; origin = NSZeroPoint;
    [self viewportChanged];
}
- (void)zoom:(CGFloat)value at:(NSPoint)p {
    reviewingBounds = NO;
    CGFloat scale = MAX(MIN(zoom,.25), MIN(8, value));
    origin = LMZoomOrigin(origin, p, NSZeroPoint, NSZeroPoint, scale/zoom);
    fitting = NO; zoom = scale;
    [self viewportChanged];
}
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
    for (NSDictionary *o in proposals) content = NSUnionRect(content,LNFrame(o));
    [self fitRect:content review:YES];
}
- (void)zoomToFit:(id)sender {
    [self finishEditing];
    NSRect content = NSZeroRect;
    const NSRect *rects = [frames bytes];
    for (NSUInteger i=0; i<[objects count]; i++) content = NSUnionRect(content,rects[i]);
    [self fitRect:content review:NO];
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
}
- (void)scrollWheel:(NSEvent *)event {
    if (gesture) return;
    [self finishEditing];
    if ([event modifierFlags] & (NSControlKeyMask|NSCommandKeyMask)) {
        [self zoom:LMZoomBySteps(zoom,LMZoomSteps(event)) at:[self convertPoint:[event locationInWindow] fromView:nil]];
    } else {
        NSPoint delta = LMScrollEventDelta(event, 1, [self bounds].size);
        origin = LNOffset(origin,-delta.x,-delta.y); fitting = reviewingBounds = NO;
        [self viewportChanged];
    }
}

- (void)drawObject:(NSDictionary *)o proposed:(BOOL)proposed {
    NSString *kind = LNKind(o);
    NSRect r = LNFrame(o);
    LMPalette p = LMPaletteCurrent();
    CGFloat width = LNValue(o,@"width") ?: 2;
    NSColor *color = LMColorFromHex([o objectForKey:@"color"]) ?: LMColorInk();
    BOOL marker = [[o objectForKey:@"marker"] boolValue];
    CGFloat alpha = proposed && !LNText(o) ? .58 : 1;
    if (proposed && LNText(o)) color = LMColorAccentText();
    color = [color colorWithAlphaComponent:marker ? alpha*.32 : alpha];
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
    } else if (LNShape(o)) {
        NSBezierPath *path = [kind isEqual:@"ellipse"] ? [NSBezierPath bezierPathWithOvalInRect:r] :
            [NSBezierPath bezierPathWithRoundedRect:r xRadius:LMRadiusField yRadius:LMRadiusField];
        [path setLineWidth:width]; [path stroke];
    } else if ([kind isEqual:@"arrow"]) {
        NSPoint a = LNStart(o), b = LNEnd(o);
        CGFloat angle = atan2(b.y-a.y,b.x-a.x);
        CGFloat h = MIN(hypot(b.x-a.x,b.y-a.y)*.45, LMSpace3 + width);
        NSBezierPath *path = [NSBezierPath bezierPath];
        [path setLineCapStyle:NSRoundLineCapStyle];
        [path setLineJoinStyle:NSRoundLineJoinStyle];
        [path moveToPoint:a]; [path lineToPoint:b];
        [path moveToPoint:LNOffset(b,-h*cos(angle-.45),-h*sin(angle-.45))];
        [path lineToPoint:b];
        [path lineToPoint:LNOffset(b,-h*cos(angle+.45),-h*sin(angle+.45))];
        [path setLineWidth:width]; [path stroke];
    } else if ([kind isEqual:@"image"]) {
        NSString *png = [o objectForKey:@"png"];
        NSImage *image = [images objectForKey:png];
        if (png && !image) {
            NSData *data = [[[NSData alloc] initWithBase64EncodedString:png options:0] autorelease];
            image = [[[NSImage alloc] initWithData:data] autorelease];
            if (image) [images setObject:image forKey:png cost:[image size].width*[image size].height];
        }
        [image drawInRect:r fromRect:NSZeroRect operation:NSCompositeSourceOver fraction:alpha respectFlipped:YES hints:nil];
    } else if (LNText(o)) {
        BOOL done = [[o objectForKey:@"checked"] boolValue];
        if ([kind isEqual:@"check"]) {
            NSRect box = NSMakeRect(NSMinX(r),NSMinY(r)+2,LMSizeChoiceMark,LMSizeChoiceMark);
            NSBezierPath *path = [NSBezierPath bezierPathWithRoundedRect:box xRadius:LMRadiusCheckbox yRadius:LMRadiusCheckbox];
            [[LMRawColor(done ? p.accentFill : p.checkboxBorder) colorWithAlphaComponent:alpha] set];
            if (done) {
                [path fill]; [LMColorOnAccent() set];
                path = [NSBezierPath bezierPath];
                [path moveToPoint:LNOffset(box.origin,5,10)];
                [path lineToPoint:LNOffset(box.origin,9,14)];
                [path lineToPoint:LNOffset(box.origin,16,6)];
                [path setLineWidth:2];
                color = LMColorMuted();
            }
            [path stroke];
            r.origin.x += LMSizeChoiceMark+LMSpace2;
            r.size.width -= LMSizeChoiceMark+LMSpace2;
        }
        [[o objectForKey:@"text"] drawInRect:r withAttributes:[NSDictionary dictionaryWithObjectsAndKeys:
            LMFont(LMTypeBodySize,NO), NSFontAttributeName, color, NSForegroundColorAttributeName, nil]];
    }
    if (!proposed && [selection containsObject:LNKey(o)]) {
        [LMColorAccentText() set];
        NSBezierPath *outline = [NSBezierPath bezierPathWithRect:NSInsetRect(LNFrame(o),-4/zoom,-4/zoom)];
        [outline setLineWidth:1/zoom];
        [outline stroke];
        if ([selection count] == 1 && LNResizable(o)) {
            NSPoint p = LNHandle(o,zoom);
            CGFloat radius = LMSpace1/zoom;
            NSBezierPath *handle = [NSBezierPath bezierPathWithOvalInRect:
                NSMakeRect(p.x-radius,p.y-radius,2*radius,2*radius)];
            [handle fill];
            [LMColorOnAccent() setStroke]; [handle setLineWidth:1/zoom]; [handle stroke];
        }
    }
}

- (void)drawPaper:(NSRect)r {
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
        NSDictionary *o = [objects objectAtIndex:i];
        if (LNText(o) || [LNKind(o) isEqual:@"image"]) run = NSMakeRange(i+1,0);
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
            if ([[o objectForKey:@"marker"] boolValue]) color = [color colorWithAlphaComponent:.32];
            [color setStroke]; [path stroke];
        } else [self drawObject:o proposed:NO];
    }
    [overview unlockFocus];
    return best;
}

- (void)drawRect:(NSRect)dirty {
    [LMRawColor(LMPaletteCurrent().canvas) setFill]; NSRectFill(dirty);
    [NSGraphicsContext saveGraphicsState];
    NSAffineTransform *transform = [NSAffineTransform transform];
    [transform translateXBy:-origin.x yBy:-origin.y]; [transform scaleBy:zoom]; [transform concat];
    NSRect region = NSMakeRect((NSMinX(dirty)+origin.x)/zoom, (NSMinY(dirty)+origin.y)/zoom,
                                 NSWidth(dirty)/zoom, NSHeight(dirty)/zoom);
    [self drawPaper:NSInsetRect(region,-2/zoom,-2/zoom)];
    region = NSInsetRect(region,-8/zoom,-8/zoom);
    const NSRect *rects = [frames bytes];
    NSUInteger count = [objects count];
    NSRange cached = [self prepareOverview];
    for (NSUInteger i=0; i<count; i++) {
        if (i == cached.location) {
            [overview drawInRect:overviewBounds fromRect:NSZeroRect operation:NSCompositeSourceOver
                        fraction:1 respectFlipped:YES hints:nil];
            i += cached.length-1;
            continue;
        }
        if (!preview && !NSIntersectsRect(region,rects[i])) continue;
        NSDictionary *o = [(preview ?: objects) objectAtIndex:i];
        if ([erased containsObject:LNKey(o)] || [LNKey(editing) isEqual:LNKey(o)]) continue;
        [self drawObject:o proposed:NO];
    }
    if (draft) [self drawObject:draft proposed:NO];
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
    if (!save || [text isEqual:[original objectForKey:@"text"]]) return;
    NSUInteger index = [objects indexOfObjectIdenticalTo:original];
    NSMutableArray *next = [NSMutableArray arrayWithArray:objects];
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
- (void)textDidEndEditing:(NSNotification *)note { [self finishEditing]; }
- (BOOL)textView:(NSTextView *)view doCommandBySelector:(SEL)command {
    if (sel_isEqual(command,@selector(cancelOperation:))) { [self endText:NO]; return YES; }
    if (sel_isEqual(command,@selector(insertNewline:)) && !([[NSApp currentEvent] modifierFlags] & NSShiftKeyMask)) {
        [self finishEditing]; return YES;
    }
    return NO;
}
- (void)edit:(NSDictionary *)item {
    [self finishEditing];
    editing = [item retain];
    NSRect frame = [self viewRect:LNFrame(item)];
    frame.size.width = MAX(LMSizeButtonMinWidth,MIN(MAX(NSWidth(frame),360*zoom),NSWidth([self bounds])-NSMinX(frame)));
    frame.size.height = MAX(LMSizeTarget,NSHeight(frame));
    frame.origin.x = MAX(0, MIN(NSMinX(frame),NSWidth([self bounds])-NSWidth(frame)));
    frame.origin.y = MAX(0, MIN(NSMinY(frame),NSHeight([self bounds])-NSHeight(frame)));
    editor = [[NSTextView alloc] initWithFrame:frame];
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
        // Erasing a mark over a screenshot or paragraph must leave its
        // source intact. Delete those objects explicitly through selection.
        if ([gesture isEqual:@"eraser"] && (LNText(o) || [LNKind(o) isEqual:@"image"])) continue;
        if (LNHit(o,p,reach)) return o;
    }
    return nil;
}
- (void)toggle:(NSDictionary *)item {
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
        if ([LNKind(o) isEqual:@"arrow"]) {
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
    if (!penDown || ![gesture isEqual:@"pencil"]) return sample;
    return [sample arrayByAddingObjectsFromArray:[NSArray arrayWithObjects:
        [NSNumber numberWithDouble:penTilt.x], [NSNumber numberWithDouble:penTilt.y], nil]];
}

- (void)begin:(NSPoint)point pressure:(CGFloat)pressure mode:(NSString *)mode clicks:(NSInteger)clicks {
    [self finishEditing];
    [self cancelGesture];
    [[self window] makeFirstResponder:self];
    if ([mode isEqual:@"hand"]) {
        gesture = [mode copy]; start = last = point;
        return;
    }
    start = last = [self paperPoint:point];
    BOOL selecting = [mode isEqual:@"select"];
    if (selecting && [selection count] == 1 && focusID) {
        NSUInteger index = [self lumenAccessibilityFocusIndex];
        if (index != NSNotFound) {
            NSDictionary *current = [objects objectAtIndex:index];
            NSPoint handle = LNHandle(current,zoom);
            if (LNResizable(current) && hypot(start.x-handle.x,start.y-handle.y)*zoom <= LMSpace2) {
                gesture = @"resize";
                return;
            }
        }
    }
    BOOL text = [mode isEqual:@"text"] || [mode isEqual:@"check"];
    NSDictionary *hit = (selecting || text) ? [self hit:start] : nil;
    if ([LNKind(hit) isEqual:@"check"] && start.x-LNStart(hit).x <= LMSizeChoiceMark+LMSpace1) {
        [self toggle:hit];
        return;
    }
    if ((text || clicks > 1) && LNText(hit)) { [self edit:hit]; return; }
    if (selecting && hit) {
        if (![selection containsObject:LNKey(hit)]) [self selectIDs:[NSArray arrayWithObject:LNKey(hit)]];
        gesture = @"move";
        return;
    }
    if ([selection count]) [self selectIDs:nil];
    if (text) {
        CGFloat width = MAX(160,MIN(360,NSMaxX([self visiblePaperRect])-start.x));
        [self edit:LNObject(mode,NSMakeRect(start.x,start.y,width,LMSpace6))];
        return;
    }
    if ([mode isEqual:@"eraser"]) {
        gesture = [mode copy]; erased = [NSMutableSet new];
        NSDictionary *o = [self hit:start];
        if (o) [erased addObject:LNKey(o)];
        return;
    }
    gesture = selecting ? @"lasso" : [mode copy];
    BOOL brush = [mode isEqual:@"fineliner"] || [mode isEqual:@"pencil"];
    if (selecting || brush || [mode isEqual:@"pen"] || [mode isEqual:@"highlighter"]) {
        samples = [NSMutableArray new];
        [samples addObject:[self sample:start pressure:pressure]];
        if (selecting) return;
        mode = @"ink";
    }
    draft = [LNObject(mode,LNBox(start,start)) retain];
    if (brush) [draft setObject:gesture forKey:@"brush"];
    if (samples) [draft setObject:samples forKey:@"points"];
    BOOL marker = [gesture isEqual:@"highlighter"];
    [draft setObject:[NSNumber numberWithDouble:marker ? MAX(12,inkWidth*5) : inkWidth] forKey:@"width"];
    if (marker) [draft setObject:[NSNumber numberWithBool:YES] forKey:@"marker"];
    NSString *hex = inkColor ?: (marker ? LMHexFromColor(LMColorAccent()) : nil);
    if (hex) [draft setObject:hex forKey:@"color"];
}

- (void)drag:(NSPoint)point pressure:(CGFloat)pressure {
    if (!gesture) return;
    if ([gesture isEqual:@"hand"]) {
        fitting = reviewingBounds = NO;
        origin = LNOffset(origin,last.x-point.x,last.y-point.y);
        last = point;
        [self viewportChanged];
        return;
    }
    NSPoint p = [self paperPoint:point];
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
        [samples addObject:[self sample:p pressure:pressure]];
        if (draft) {
            LNSetFrame(draft, NSUnionRect(LNFrame(draft),LNBox(last,p)));
            CGFloat margin = LNMaxWidth(draft)+LMSpace1;
            NSRect dirty = LNBox(last,p);
            // Filtering a new point can change the preceding join and the
            // curve that reaches it. Invalidate that short tail as a unit.
            for (NSUInteger i=3; i<=4 && i<=[samples count]; i++) {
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
        preview = [LNResize(objects,focusID,p.x-start.x,p.y-start.y) retain];
        [self setNeedsDisplay:YES];
    } else if ([gesture isEqual:@"move"]) {
        [preview release];
        preview = [LNTranslate(objects,selection,p.x-start.x,p.y-start.y) retain];
        [self setNeedsDisplay:YES];
    } else {
        LNSetFrame(draft,[gesture isEqual:@"arrow"] ? NSMakeRect(start.x,start.y,p.x-start.x,p.y-start.y) : LNBox(start,p));
        [self setNeedsDisplay:YES];
    }
    last = p;
}

- (void)end:(NSPoint)point pressure:(CGFloat)pressure {
    if (!gesture) return;
    [self drag:point pressure:pressure];
    if (draft) {
        NSDictionary *item = draft;
        if ([gesture isEqual:@"arrow"]) {
            NSDictionary *from = LNShapeAt(objects,start,LMSpace2/zoom);
            NSDictionary *to = LNShapeAt(objects,last,LMSpace2/zoom);
            if (from != to) item = LNAttach(item,from,to);
        }
        if ([LNKind(item) isEqual:@"ink"] || hypot(last.x-start.x,last.y-start.y)*zoom >= LMSpace1)
            [self publish:[objects arrayByAddingObject:item] selected:nil];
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
        [self publish:preview selected:[self selectedIDs]];
    } else if (erased) {
        [self removeIDs:erased];
    }
    [self cancelGesture];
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
- (void)lumenPenButton:(NSInteger)button pressed:(BOOL)pressed point:(NSPoint)point {
    if (button == 1) penSelect = pressed;
    if (button == 2) penErase = pressed;
}
- (void)lumenPen:(NSString *)phase point:(NSPoint)windowPoint pressure:(CGFloat)p
            tilt:(NSPoint)tilt eraser:(BOOL)eraser time:(NSTimeInterval)time {
    penTilt = tilt;
    NSPoint point = [self convertPoint:windowPoint fromView:nil];
    if ([phase isEqual:@"leave"] || [phase isEqual:@"cancel"]) {
        if (penDown) [self cancelGesture];
        penNear = penDown = penSelect = penErase = NO;
        return;
    }
    if (!penNear) {
        if (fingerGesture) [self cancelGesture];
        [touches removeAllObjects]; fingerGesture = NO;
        penNear = YES;
    }
    if ([phase isEqual:@"down"]) {
        penDown = YES;
        [self begin:point pressure:p mode:(eraser || penErase) ? @"eraser" : penSelect ? @"select" : tool clicks:1];
    } else if (penDown && [phase isEqual:@"move"]) {
        [self drag:point pressure:p];
    } else if (penDown && [phase isEqual:@"up"]) {
        [self end:point pressure:p];
        penDown = NO;
    }
}

- (BOOL)lumenAcceptsMultiTouch { return YES; }
- (void)lumenTouchCancelled {
    if (fingerGesture) [self cancelGesture];
    fingerGesture = NO;
    [touches removeAllObjects];
}
- (void)lumenTouchDown:(int)tid point:(NSPoint)p time:(NSTimeInterval)time {
    if (penNear || [touches count] >= 2) return;
    if (fingerGesture) { [self cancelGesture]; fingerGesture = NO; }
    [touches setObject:[NSValue valueWithPoint:p] forKey:[NSNumber numberWithInt:tid]];
    if ([touches count] == 1 && fingerDrawing) {
        fingerGesture = YES;
        [self begin:p pressure:1 mode:tool clicks:1];
    }
}
- (void)lumenTouchMoved:(int)tid point:(NSPoint)p time:(NSTimeInterval)time {
    NSNumber *key = [NSNumber numberWithInt:tid];
    NSValue *value = [touches objectForKey:key];
    if (penNear || !value) return;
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
    if (![touches objectForKey:key]) return;
    if (fingerGesture) [self end:p pressure:1];
    [touches removeObjectForKey:key]; fingerGesture = NO;
}

- (void)delete:(id)sender { [self removeIDs:selection]; }
- (void)selectAll:(id)sender { [self selectIDs:[self lumenAccessibilityItemIDs]]; }
- (NSString *)accessibilityLabel { return @"Note canvas"; }
- (NSArray *)lumenAccessibilityItemIDs { return [objects valueForKey:@"id"]; }
- (NSString *)lumenAccessibilityLabelAtIndex:(NSUInteger)index {
    if (index >= [objects count]) return nil;
    NSDictionary *o = [objects objectAtIndex:index];
    NSString *type = LNKind(o), *text = [o objectForKey:@"text"];
    if ([type isEqual:@"check"]) return [NSString stringWithFormat:@"%@, %@",
        [[o objectForKey:@"checked"] boolValue] ? @"Checked" : @"Unchecked", text];
    if (text) return text;
    if ([[o objectForKey:@"brush"] isEqual:@"fineliner"]) return @"Fineliner stroke";
    if ([[o objectForKey:@"brush"] isEqual:@"pencil"]) return @"Pencil stroke";
    if ([type isEqual:@"ink"]) return [[o objectForKey:@"marker"] boolValue] ? @"Highlight" : @"Pen stroke";
    if ([type isEqual:@"rect"]) return @"Rectangle";
    return [type capitalizedString];
}
- (NSRect)lumenAccessibilityFrameAtIndex:(NSUInteger)index {
    if (index >= [objects count]) return NSZeroRect;
    return NSIntersectionRect([self bounds],[self viewRect:LNFrame([objects objectAtIndex:index])]);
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
    if ([indexes count] && [indexes lastIndex] >= [objects count]) return NO;
    [self selectIDs:[[self lumenAccessibilityItemIDs] objectsAtIndexes:indexes]];
    return YES;
}
- (BOOL)lumenAccessibilityFocusAtIndex:(NSUInteger)index {
    if (index >= [objects count] || ![[self window] makeFirstResponder:self]) return NO;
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
    if (![self lumenAccessibilityFocusAtIndex:index]) return NO;
    NSDictionary *item = [objects objectAtIndex:index];
    if ([LNKind(item) isEqual:@"check"]) [self toggle:item];
    else if (LNText(item)) [self edit:item];
    else [self selectIDs:[NSArray arrayWithObject:LNKey(item)]];
    return YES;
}

- (void)keyDown:(NSEvent *)event {
    NSString *chars = [event charactersIgnoringModifiers];
    unichar key = [chars length] ? [chars characterAtIndex:0] : 0;
    NSUInteger flags = [event modifierFlags];
    if (key == 27) {
        if (gesture) [self cancelGesture]; else [self selectIDs:nil];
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
            BOOL resize = (flags & NSControlKeyMask) && [selection count] == 1;
            NSArray *next = resize ? LNResize(objects,focusID,dx*delta,dy*delta)
                                   : LNTranslate(objects,selection,dx*delta,dy*delta);
            [self publish:next selected:[self selectedIDs]];
        } else {
            NSInteger index = [self lumenAccessibilityFocusIndex];
            if (index == NSNotFound) index = 0;
            else index = MAX(0,MIN((NSInteger)[objects count]-1,index+dx+dy));
            [self lumenAccessibilityFocusAtIndex:index];
            [self selectIDs:[NSArray arrayWithObject:focusID]];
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
        NSData *png = LNExport([NSDictionary dictionaryWithObject:items forKey:@"objects"],@"png",NULL);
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
    NSMutableArray *items = [NSMutableArray array];
    NSMutableDictionary *remap = [NSMutableDictionary dictionary];
    NSRect box = NSZeroRect;
    for (NSDictionary *o in source) {
        [remap setObject:[[NSUUID UUID] UUIDString] forKey:LNKey(o)];
        box = NSUnionRect(box,LNFrame(o));
    }
    for (NSDictionary *o in source) {
        NSMutableDictionary *next = [NSMutableDictionary dictionaryWithDictionary:o];
        [next setObject:[remap objectForKey:LNKey(o)] forKey:@"id"];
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

// Only an explicit command may replace original geometry. Reject uncertain
// strokes instead of silently flattening handwriting into a straight line.
- (void)refineSelection:(id)sender {
    NSMutableArray *next = [NSMutableArray arrayWithArray:objects];
    BOOL changed = NO;
    NSUInteger i = 0;
    for (NSDictionary *o in objects) {
        NSUInteger index = i++;
        NSArray *points = [o objectForKey:@"points"];
        if (![selection containsObject:LNKey(o)] || [points count] < 3 || ![LNKind(o) isEqual:@"ink"]) continue;
        NSPoint a = LNPoint([points objectAtIndex:0]), b = LNPoint([points lastObject]);
        NSRect box = LNFrame(o);
        CGFloat length = hypot(b.x-a.x,b.y-a.y), span = hypot(NSWidth(box),NSHeight(box));
        if (span < 8) continue;
        NSMutableDictionary *item = [NSMutableDictionary dictionaryWithDictionary:o];
        if (length > span*.65) {
            CGFloat distance = 0;
            for (NSArray *v in points) {
                CGFloat d = LMInkDistanceToSegment(LNPoint(v),a,b);
                distance = MAX(distance,d);
            }
            if (distance > MAX(2,length*.12)) continue;
            [item setObject:[NSArray arrayWithObjects:[points objectAtIndex:0],[points lastObject],nil] forKey:@"points"];
            LNSetFrame(item,LNBox(a,b));
        } else if (length < span*.25 && NSWidth(box) > 4 && NSHeight(box) > 4) {
            // Compare distances in normalized shape space. The L-infinity
            // unit circle is a rectangle, the L2 unit circle an ellipse.
            CGFloat rectangle = 0, ellipse = 0;
            for (NSArray *v in points) {
                NSPoint p = LNPoint(v);
                CGFloat u = fabs(2*(p.x-NSMidX(box))/NSWidth(box));
                CGFloat v2 = fabs(2*(p.y-NSMidY(box))/NSHeight(box));
                rectangle += fabs(1-MAX(u,v2)); ellipse += fabs(1-hypot(u,v2));
            }
            if (MIN(rectangle,ellipse) > .2*[points count]) continue;
            [item setObject:rectangle<ellipse ? @"rect" : @"ellipse" forKey:@"type"];
            [item removeObjectForKey:@"points"];
            [item removeObjectForKey:@"brush"];
        } else continue;
        [next replaceObjectAtIndex:index withObject:item];
        changed = YES;
    }
    if (changed) [self publish:next selected:[self selectedIDs]];
    else NSBeep();
}
@end
