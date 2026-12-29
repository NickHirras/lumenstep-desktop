// SPDX-License-Identifier: GPL-2.0-or-later
#pragma once
#import "../kit/LumenInk.h"
#import "../kit/LumenTokens.h"

static inline NSString *LNKey(NSDictionary *o) { return [o objectForKey:@"id"]; }
static inline NSString *LNKind(NSDictionary *o) { return [o objectForKey:@"type"]; }
static inline CGFloat LNValue(NSDictionary *o, NSString *key) {
    NSNumber *value = [o objectForKey:key];
    return value ? [value doubleValue] : 0;
}
static inline NSPoint LNOffset(NSPoint p, CGFloat x, CGFloat y) { return NSMakePoint(p.x+x, p.y+y); }
static inline NSPoint LNCenter(NSRect rect) { return NSMakePoint(NSMidX(rect), NSMidY(rect)); }
static inline NSRect LNBox(NSPoint a, NSPoint b) {
    return NSMakeRect(MIN(a.x,b.x), MIN(a.y,b.y), MAX(.1, fabs(a.x-b.x)), MAX(.1, fabs(a.y-b.y)));
}
static inline NSPoint LNStart(NSDictionary *o) { return NSMakePoint(LNValue(o,@"x"), LNValue(o,@"y")); }
static inline NSPoint LNEnd(NSDictionary *o) { return LNOffset(LNStart(o), LNValue(o,@"w"), LNValue(o,@"h")); }
static inline void LNSetFrame(NSMutableDictionary *o, NSRect r) {
    [o setObject:[NSNumber numberWithDouble:r.origin.x] forKey:@"x"];
    [o setObject:[NSNumber numberWithDouble:r.origin.y] forKey:@"y"];
    [o setObject:[NSNumber numberWithDouble:r.size.width] forKey:@"w"];
    [o setObject:[NSNumber numberWithDouble:r.size.height] forKey:@"h"];
}
static inline BOOL LNShape(NSDictionary *o) {
    return [LNKind(o) isEqual:@"rect"] || [LNKind(o) isEqual:@"ellipse"] || [LNKind(o) isEqual:@"diamond"];
}
static inline BOOL LNConnector(NSDictionary *o) {
    return [LNKind(o) isEqual:@"line"] || [LNKind(o) isEqual:@"arrow"];
}

// A bypass is an extra vertical run outside a flowchart. Keep only its
// signed distance from the outer endpoint so the route follows a move, a
// duplicate and an endpoint edit. A bypass can also enter from above when
// its departure or arrival would otherwise cut through a sibling node.
static inline CGFloat LNTrackX(NSDictionary *o) {
    CGFloat track = LNValue(o,@"track");
    NSPoint a = LNStart(o), b = LNEnd(o);
    return (track<0 ? MIN(a.x,b.x) : MAX(a.x,b.x)) + track;
}

static inline NSSize LNCaptionSize(NSString *text) {
    if (![text length]) return NSZeroSize;
    CGFloat width = MIN(208,MAX(2*LMSpace4,ceil([text length]*LMTypeBodySize*.62)+LMSpace4));
    return NSMakeSize(width,[text length]>18 ? 2*LMTypeBodyHeight : LMTypeBodyHeight);
}

// The paper, hit-testing and export all use the same label position. Leave
// the corners of diamonds and the ends of ellipses clear of lettering.
static inline NSRect LNDiagramLabelRect(NSDictionary *o) {
    NSString *label = [o objectForKey:@"text"];
    if (![label length]) return NSZeroRect;
    NSPoint a = LNStart(o), b = LNEnd(o);
    NSRect r = LNBox(a,b);
    if (LNConnector(o)) {
        NSPoint center = LNCenter(r);
        if ([o objectForKey:@"track"]) center.x = LNTrackX(o);
        else if ([[o objectForKey:@"route"] isEqual:@"elbow"]) center.x = b.x;
        NSSize size = LNCaptionSize(label);
        return NSMakeRect(center.x-size.width/2,center.y-size.height/2,size.width,size.height);
    }
    if ([LNKind(o) isEqual:@"diamond"]) return NSInsetRect(r,.20*NSWidth(r),.30*NSHeight(r));
    if ([LNKind(o) isEqual:@"ellipse"]) return NSInsetRect(r,.125*NSWidth(r),.20*NSHeight(r));
    return NSInsetRect(r,MIN(LMSpace4,.12*NSWidth(r)),MIN(LMSpace2,.12*NSHeight(r)));
}

static inline NSRect LNFrame(NSDictionary *o) {
    NSRect box = LNBox(LNStart(o), LNEnd(o));
    if ([o objectForKey:@"track"]) {
        CGFloat x = LNTrackX(o);
        box = NSUnionRect(box,NSMakeRect(x,NSMinY(box),.1,NSHeight(box)));
        if ([o objectForKey:@"route"]) box = NSInsetRect(box,0,-LMSpace6);
    }
    if (LNConnector(o) && [[o objectForKey:@"text"] length])
        box = NSUnionRect(box,LNDiagramLabelRect(o));
    return box;
}

// Intersect the ray from the shape center with its actual boundary.
static inline NSPoint LNAnchor(NSDictionary *shape, NSPoint other) {
    NSRect rect = LNFrame(shape);
    NSPoint center = LNCenter(rect);
    CGFloat x = other.x-center.x, y = other.y-center.y;
    CGFloat dx = 2*x/NSWidth(rect), dy = 2*y/NSHeight(rect);
    CGFloat d = [LNKind(shape) isEqual:@"ellipse"] ? hypot(dx,dy) :
                [LNKind(shape) isEqual:@"diamond"] ? fabs(dx)+fabs(dy) : MAX(fabs(dx),fabs(dy));
    return d >= 1 ? LNOffset(center, x/d, y/d) : center;
}

// An elbow goes across, then up or down. Clip that same route at both
// ends. If the bend falls inside a node, only the other leg is visible.
static inline NSPoint LNElbowAnchor(NSDictionary *shape, NSPoint other, BOOL across) {
    NSRect r = LNFrame(shape);
    NSPoint c = LNCenter(r);
    CGFloat dx = other.x-c.x, dy = other.y-c.y;
    CGFloat a = (across ? NSWidth(r) : NSHeight(r))/2;
    CGFloat b = (across ? NSHeight(r) : NSWidth(r))/2;
    CGFloat offset = fabs(across ? dx : dy);
    if (offset >= a)
        return across ? LNOffset(c,copysign(a,dx),0) : LNOffset(c,0,copysign(a,dy));
    CGFloat extent = b;
    if ([LNKind(shape) isEqual:@"ellipse"]) extent *= sqrt(1-offset*offset/(a*a));
    else if ([LNKind(shape) isEqual:@"diamond"]) extent *= 1-offset/a;
    else {
        CGFloat radius = MIN(LMRadiusField,MIN(a,b));
        CGFloat corner = MAX(0,offset-a+radius);
        extent += sqrt(radius*radius-corner*corner)-radius;
    }
    if (fabs(across ? dy : dx) < extent) return c;
    return across ? NSMakePoint(other.x,c.y+copysign(extent,dy)) : NSMakePoint(c.x+copysign(extent,dx),other.y);
}

static inline NSDictionary *LNAttach(NSDictionary *connector, NSDictionary *from, NSDictionary *to) {
    NSPoint a = from ? LNCenter(LNFrame(from)) : LNStart(connector);
    NSPoint b = to ? LNCenter(LNFrame(to)) : LNEnd(connector);
    BOOL elbow = [[connector objectForKey:@"route"] isEqual:@"elbow"];
    NSPoint first = from ? (elbow ? LNElbowAnchor(from,b,YES) : LNAnchor(from,b)) : a;
    NSPoint last = to ? (elbow ? LNElbowAnchor(to,a,NO) : LNAnchor(to,a)) : b;
    if ([connector objectForKey:@"track"]) {
        CGFloat side = LNValue(connector,@"track")<0 ? -1 : 1;
        if (from) first = elbow ? LNOffset(a,0,NSHeight(LNFrame(from))/2) :
            LNOffset(a,side*NSWidth(LNFrame(from))/2,0);
        if (to) last = elbow ? LNOffset(b,0,-NSHeight(LNFrame(to))/2) :
            LNOffset(b,side*NSWidth(LNFrame(to))/2,0);
    }
    NSMutableDictionary *o = [NSMutableDictionary dictionaryWithDictionary:connector];
    if (from) [o setObject:LNKey(from) forKey:@"from"]; else [o removeObjectForKey:@"from"];
    if (to) [o setObject:LNKey(to) forKey:@"to"]; else [o removeObjectForKey:@"to"];
    LNSetFrame(o, NSMakeRect(first.x, first.y, last.x-first.x, last.y-first.y));
    return [NSDictionary dictionaryWithDictionary:o];
}

static inline NSBezierPath *LNDiagramPath(NSDictionary *o) {
    NSString *kind = LNKind(o);
    NSRect rect = LNFrame(o);
    CGFloat width = LNValue(o,@"width") ?: 2;
    NSBezierPath *path;
    if ([kind isEqual:@"rect"])
        path = [NSBezierPath bezierPathWithRoundedRect:rect xRadius:LMRadiusField yRadius:LMRadiusField];
    else if ([kind isEqual:@"ellipse"]) path = [NSBezierPath bezierPathWithOvalInRect:rect];
    else if ([kind isEqual:@"diamond"]) {
        path = [NSBezierPath bezierPath];
        [path moveToPoint:NSMakePoint(NSMidX(rect),NSMinY(rect))];
        [path lineToPoint:NSMakePoint(NSMaxX(rect),NSMidY(rect))];
        [path lineToPoint:NSMakePoint(NSMidX(rect),NSMaxY(rect))];
        [path lineToPoint:NSMakePoint(NSMinX(rect),NSMidY(rect))];
        [path closePath];
    } else if (LNConnector(o)) {
        NSPoint a = LNStart(o), b = LNEnd(o);
        path = [NSBezierPath bezierPath];
        [path setLineCapStyle:NSRoundLineCapStyle];
        [path setLineJoinStyle:NSRoundLineJoinStyle];
        [path moveToPoint:a];
        if ([o objectForKey:@"track"]) {
            CGFloat x = LNTrackX(o);
            CGFloat lead = [o objectForKey:@"route"] ? LMSpace6 : 0;
            if (lead) [path lineToPoint:LNOffset(a,0,lead)];
            [path lineToPoint:NSMakePoint(x,a.y+lead)];
            a = NSMakePoint(x,b.y-lead);
            [path lineToPoint:a];
            if (lead) { a = LNOffset(b,0,-lead); [path lineToPoint:a]; }
        } else if ([[o objectForKey:@"route"] isEqual:@"elbow"] && a.x != b.x && a.y != b.y) {
            a = NSMakePoint(b.x,a.y);
            [path lineToPoint:a];
        }
        [path lineToPoint:b];
        if ([kind isEqual:@"arrow"]) {
            CGFloat angle = atan2(b.y-a.y,b.x-a.x);
            CGFloat h = MIN(hypot(b.x-a.x,b.y-a.y)*.45,LMSpace3+width);
            [path moveToPoint:LNOffset(b,-h*cos(angle-.45),-h*sin(angle-.45))];
            [path lineToPoint:b];
            [path lineToPoint:LNOffset(b,-h*cos(angle+.45),-h*sin(angle+.45))];
        }
    } else return nil;
    [path setLineWidth:width];
    return path;
}

// Shapes can be grabbed anywhere inside. Connectors only respond along
// drawn segments, including their arrowhead, never across the empty diagonal.
static inline BOOL LNDiagramHit(NSDictionary *o, NSPoint p, CGFloat tolerance) {
    CGFloat width = LNValue(o,@"width") ?: 2;
    CGFloat reach = tolerance+width/2;
    CGFloat pad = reach + ([LNKind(o) isEqual:@"arrow"] ? LMSpace3+width : 0);
    NSRect bounds = NSInsetRect(LNFrame(o),-pad,-pad);
    if (p.x < NSMinX(bounds) || p.x > NSMaxX(bounds) || p.y < NSMinY(bounds) || p.y > NSMaxY(bounds)) return NO;
    if (LNConnector(o) && NSPointInRect(p,LNDiagramLabelRect(o))) return YES;
    NSBezierPath *path = LNDiagramPath(o);
    if (LNShape(o) && [path containsPoint:p]) return YES;
    path = [path bezierPathByFlatteningPath];
    NSPoint start = NSZeroPoint, previous = NSZeroPoint;
    for (NSInteger i=0; i<[path elementCount]; ++i) {
        NSPoint points[3];
        NSBezierPathElement type = [path elementAtIndex:i associatedPoints:points];
        if (type == NSMoveToBezierPathElement) start = previous = points[0];
        else {
            NSPoint end = type == NSClosePathBezierPathElement ? start : points[0];
            if (LMInkDistanceToSegment(p,previous,end) <= reach) return YES;
            previous = end;
        }
    }
    return NO;
}

// Reconnect the full note after applying any linked edits. A referenced
// shape missing from that complete snapshot has been removed. Keep the last
// known location of its endpoint, and release the binding. Previews of
// incomplete selections have no authority to break a binding.
static inline NSArray *LNReconnectSnapshot(NSArray *list, BOOL complete) {
    BOOL linked = NO;
    for (NSDictionary *o in list) {
        if ([o objectForKey:@"from"] || [o objectForKey:@"to"]) { linked = YES; break; }
    }
    if (!linked) return list;
    NSMutableDictionary *shapes = [NSMutableDictionary dictionary];
    for (NSDictionary *o in list) if (LNShape(o)) [shapes setObject:o forKey:LNKey(o)];
    NSMutableArray *result = [NSMutableArray arrayWithCapacity:[list count]];
    for (NSDictionary *o in list) {
        NSString *from = [o objectForKey:@"from"], *to = [o objectForKey:@"to"];
        if (LNConnector(o) && (from || to)) {
            NSDictionary *a = from ? [shapes objectForKey:from] : nil;
            NSDictionary *b = to ? [shapes objectForKey:to] : nil;
            if (complete || ((!from || a) && (!to || b))) {
                NSDictionary *next = LNAttach(o,a,b);
                if (![next isEqual:o]) o = next;
            }
        }
        [result addObject:o];
    }
    return result;
}

static inline NSArray *LNReconnect(NSArray *objects) {
    return LNReconnectSnapshot(objects,YES);
}
