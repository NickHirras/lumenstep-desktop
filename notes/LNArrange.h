// SPDX-License-Identifier: GPL-2.0-or-later
#pragma once
#import "LNArtboard.h"
#import "../kit/LumenCanvas.h"

// Apply the same transform to signed line vectors and absolute samples.
// Never reconstruct samples from rendered paths or discard pressure and tilt.
static inline NSDictionary *LNTransformItem(NSDictionary *item, NSPoint anchor, NSPoint shift, NSSize scale) {
    NSPoint origin = LNStart(item);
    CGFloat x = scale.width, y = scale.height;
    NSPoint p = LNOffset(origin,shift.x + (origin.x-anchor.x)*(x-1),
                               shift.y + (origin.y-anchor.y)*(y-1));
    CGFloat w = LNValue(item,@"w"), h = LNValue(item,@"h");
    // Text and checkboxes use a fixed type size. Move their centers with
    // the selection while keeping their full measured frames.
    if ([LNKind(item) isEqual:@"text"] || [LNKind(item) isEqual:@"check"]) {
        p = LNOffset(p,w*(x-1)/2,h*(y-1)/2);
        x = y = 1;
    }
    if (NSEqualPoints(origin,p) && x == 1 && y == 1) return item;
    NSMutableDictionary *out = [NSMutableDictionary dictionaryWithDictionary:item];
    LNSetFrame(out,NSMakeRect(p.x,p.y,w*x,h*y));
    if (x!=1 && [item objectForKey:@"track"])
        [out setObject:[NSNumber numberWithDouble:x*LNValue(item,@"track")] forKey:@"track"];
    if ([LNKind(item) isEqual:@"ink"]) {
        NSArray *source = [item objectForKey:@"points"];
        NSMutableArray *points = [NSMutableArray arrayWithCapacity:[source count]];
        for (NSArray *sample in source) {
            CGFloat px = [[sample objectAtIndex:0] doubleValue], py = [[sample objectAtIndex:1] doubleValue];
            NSMutableArray *next = [NSMutableArray arrayWithArray:sample];
            [next replaceObjectAtIndex:0 withObject:[NSNumber numberWithDouble:p.x + (px-origin.x)*x]];
            [next replaceObjectAtIndex:1 withObject:[NSNumber numberWithDouble:p.y + (py-origin.y)*y]];
            [points addObject:next];
        }
        [out setObject:points forKey:@"points"];
        if ((x != 1 || y != 1) && [item objectForKey:@"width"]) {
            CGFloat width = LNValue(item,@"width") * sqrt(x*y);
            [out setObject:[NSNumber numberWithDouble:MIN(160,MAX(.2,width))] forKey:@"width"];
        }
    }
    return out;
}

// Retarget a pen line along its original axis. A horizontal shaft can turn
// vertical without magnifying a one-point wobble into a full-height zigzag.
static inline NSDictionary *LNOriginalInk(NSDictionary *item) {
    NSDictionary *ink = [item objectForKey:@"sourceInk"], *source = [item objectForKey:@"sourceFrame"];
    if (![ink isKindOfClass:[NSDictionary class]] || ![source isKindOfClass:[NSDictionary class]]) return nil;
    NSPoint a = LNStart(source), b = LNStart(item);
    NSPoint delta = NSMakePoint(b.x-a.x,b.y-a.y);
    CGFloat x = LNValue(source,@"w"), y = LNValue(source,@"h");
    CGFloat w = LNValue(item,@"w"), h = LNValue(item,@"h");
    NSMutableDictionary *out;
    if (LNConnector(item) && x*x+y*y > 0 && (x!=w || y!=h)) {
        out = [NSMutableDictionary dictionaryWithDictionary:ink];
        CGFloat c = (x*w+y*h)/(x*x+y*y), s = (x*h-y*w)/(x*x+y*y);
        NSMutableArray *points = [NSMutableArray array];
        NSRect bounds = NSZeroRect;
        for (NSArray *sample in [ink objectForKey:@"points"]) {
            CGFloat u = [[sample objectAtIndex:0] doubleValue]-a.x;
            CGFloat v = [[sample objectAtIndex:1] doubleValue]-a.y;
            NSPoint p = LNOffset(b,c*u-s*v,s*u+c*v);
            NSMutableArray *next = [NSMutableArray arrayWithArray:sample];
            [next replaceObjectAtIndex:0 withObject:[NSNumber numberWithDouble:p.x]];
            [next replaceObjectAtIndex:1 withObject:[NSNumber numberWithDouble:p.y]];
            [points addObject:next];
            bounds = NSUnionRect(bounds,LNBox(p,p));
        }
        LNSetFrame(out,bounds);
        [out setObject:points forKey:@"points"];
    } else {
        NSSize scale = NSMakeSize(x ? w/x : 1,y ? h/y : 1);
        out = [NSMutableDictionary dictionaryWithDictionary:LNTransformItem(ink,a,delta,scale)];
    }
    [out setObject:LNKey(item) forKey:@"id"];
    // Membership can change after recognition, including on a pasted copy.
    for (NSString *key in [NSArray arrayWithObjects:@"layer",@"groups",nil]) {
        if ([item objectForKey:key]) [out setObject:[item objectForKey:key] forKey:key];
        else [out removeObjectForKey:key];
    }
    return out;
}

// Preview from the press snapshot, never from a previous preview. A linked
// excerpt may omit one endpoint, so only a full library edit may detach it.
static inline NSArray *LNScaleSelection(NSArray *objects, NSSet *keys, NSRect from, NSRect to) {
    if (![keys count] || NSIsEmptyRect(from) || NSIsEmptyRect(to) || NSEqualRects(from,to)) return objects;
    NSSize scale = NSMakeSize(NSWidth(to)/NSWidth(from),NSHeight(to)/NSHeight(from));
    NSPoint shift = NSMakePoint(NSMinX(to)-NSMinX(from),NSMinY(to)-NSMinY(from));
    if (!isfinite(scale.width) || !isfinite(scale.height) || !isfinite(shift.x) || !isfinite(shift.y))
        return objects;
    NSMutableArray *result = [NSMutableArray arrayWithCapacity:[objects count]];
    for (NSDictionary *item in objects)
        [result addObject:[keys containsObject:LNKey(item)] ? LNTransformItem(item,from.origin,shift,scale) : item];
    return LNReconnectSnapshot(result,NO);
}

static inline NSArray *LNArrange(NSArray *objects, NSSet *keys, NSString *command) {
    if (![keys count]) return objects;
    BOOL front = [command isEqual:@"front"];
    if (front || [command isEqual:@"back"]) {
        NSMutableArray *result = [NSMutableArray arrayWithCapacity:[objects count]];
        for (int pass=0; pass<2; ++pass) {
            BOOL selected = front ? pass == 1 : pass == 0;
            for (NSDictionary *item in objects)
                if ([keys containsObject:LNKey(item)] == selected) [result addObject:item];
        }
        return result;
    }
    BOOL vertical = [command isEqual:@"top"] || [command isEqual:@"bottom"] ||
                    [command isEqual:@"centerY"] || [command isEqual:@"distributeY"];
    LMCanvasAlignment alignment;
    if ([command isEqual:@"left"] || [command isEqual:@"top"]) alignment = LMCanvasStart;
    else if ([command isEqual:@"right"] || [command isEqual:@"bottom"]) alignment = LMCanvasEnd;
    else if ([command isEqual:@"centerX"] || [command isEqual:@"centerY"]) alignment = LMCanvasCenter;
    else if ([command isEqual:@"distributeX"] || [command isEqual:@"distributeY"]) alignment = LMCanvasDistribute;
    else return objects;
    // Project a group once, using its complete envelope. Apply its offset
    // to all members, including internal connectors, before reconnecting.
    NSMutableDictionary *groups = [NSMutableDictionary dictionary];
    NSMutableArray *units = [NSMutableArray array];
    NSUInteger index = 0;
    for (NSDictionary *item in objects) {
        NSUInteger i = index++;
        if (![keys containsObject:LNKey(item)]) continue;
        NSString *group = LNOuterGroup(item);
        if (!group && ([item objectForKey:@"from"] || [item objectForKey:@"to"])) continue;
        NSMutableIndexSet *unit = group ? [groups objectForKey:group] : nil;
        if (!unit) {
            unit = [NSMutableIndexSet indexSet];
            [units addObject:unit];
            if (group) [groups setObject:unit forKey:group];
        }
        [unit addIndex:i];
    }
    NSUInteger count = [units count];
    if (count < 2 || (alignment == LMCanvasDistribute && count < 3)) return objects;
    LMCanvasItem *items = calloc(count,sizeof(*items));
    if (!items) return objects;
    for (NSUInteger i=0; i<count; ++i) {
        NSRect bounds = NSZeroRect;
        for (NSDictionary *item in [objects objectsAtIndexes:[units objectAtIndex:i]])
            bounds = NSUnionRect(bounds,LNFrame(item));
        items[i] = LMCanvasProject(bounds,vertical,i);
    }
    LMCanvasArrange(items,count,alignment);
    NSMutableArray *result = nil;
    for (NSUInteger i=0; i<count; ++i) {
        CGFloat d = items[i].offset;
        if (!d) continue;
        if (!result) result = [NSMutableArray arrayWithArray:objects];
        NSPoint shift = vertical ? NSMakePoint(0,d) : NSMakePoint(d,0);
        NSIndexSet *unit = [units objectAtIndex:items[i].index];
        for (NSUInteger j=[unit firstIndex]; j!=NSNotFound; j=[unit indexGreaterThanIndex:j]) {
            NSDictionary *item = [objects objectAtIndex:j];
            [result replaceObjectAtIndex:j withObject:LNTransformItem(item,NSZeroPoint,shift,NSMakeSize(1,1))];
        }
    }
    free(items);
    return result ? LNReconnectSnapshot(result,NO) : objects;
}

// Freeze unselected layout targets once on press. Neither strokes nor
// connector segments should pull a shape away from a neighboring node.
static inline NSData *LNSnapTargets(NSArray *objects, NSSet *keys) {
    NSMutableData *data = [NSMutableData dataWithLength:[objects count]*sizeof(NSRect)];
    NSRect *targets = [data mutableBytes];
    NSUInteger count = 0;
    for (NSDictionary *item in objects) {
        if ([LNKind(item) isEqual:@"ink"] || LNConnector(item) || [keys containsObject:LNKey(item)]) continue;
        targets[count++] = LNFrame(item);
    }
    [data setLength:count*sizeof(NSRect)];
    return data;
}

static inline NSPoint LNSnapToTargets(NSData *targets, NSRect moving, NSPoint delta,
                                      CGFloat tolerance, NSPoint *guides) {
    return LMCanvasSnapDelta([targets bytes],[targets length]/sizeof(NSRect),moving,delta,tolerance,guides);
}

static inline NSPoint LNSnapDelta(NSArray *objects, NSSet *keys, NSRect moving,
                                   NSPoint delta, CGFloat tolerance, NSPoint *guides) {
    return LNSnapToTargets(LNSnapTargets(objects,keys),moving,delta,tolerance,guides);
}
