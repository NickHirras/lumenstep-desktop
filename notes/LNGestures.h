// SPDX-License-Identifier: GPL-2.0-or-later
#pragma once
#import "LNGeometry.h"

// Measure a disposable copy at equal intervals of arc length. This lets a
// deliberate pause at a corner carry the same weight as a fast sweep. Keep
// the original samples, pressure and tilt untouched for cancellation and undo.
enum { LNGSteps = 64 };
typedef struct {
    NSPoint p[LNGSteps+1], tip;
    NSRect box;
    CGFloat length, toTip;
} LNGStroke;

static inline NSPoint LNGPoint(NSArray *v) {
    return NSMakePoint([[v objectAtIndex:0] doubleValue], [[v objectAtIndex:1] doubleValue]);
}
static inline CGFloat LNGDistance(NSPoint a, NSPoint b) { return hypot(b.x-a.x,b.y-a.y); }

static inline BOOL LNGMeasure(NSDictionary *ink, CGFloat zoom, LNGStroke *s) {
    NSArray *points = [ink objectForKey:@"points"];
    if (![LNKind(ink) isEqual:@"ink"] || !isfinite(zoom) || zoom<=0 || ![points isKindOfClass:[NSArray class]] ||
        [points count]<2 || [points count]>16384) return NO;
    NSPoint low = NSZeroPoint, high = NSZeroPoint;
    CGFloat farthest = 0;
    for (int pass=0; pass<2; pass++) {
        NSPoint a = NSZeroPoint;
        CGFloat length = 0;
        int next = 0;
        for (NSArray *sample in points) {
            if (!pass && (![sample isKindOfClass:[NSArray class]] || [sample count]<2 ||
                ![[sample objectAtIndex:0] isKindOfClass:[NSNumber class]] ||
                ![[sample objectAtIndex:1] isKindOfClass:[NSNumber class]])) return NO;
            NSPoint b = LNGPoint(sample);
            if (!isfinite(b.x) || !isfinite(b.y)) return NO;
            if (!next) {
                a = low = high = s->p[0] = b;
                next++;
                continue;
            }
            CGFloat d = LNGDistance(a,b);
            if (d*zoom < 1.5) continue; // Ignore small tremors during a hold.
            if (!pass) {
                low.x = MIN(low.x,b.x); low.y = MIN(low.y,b.y);
                high.x = MAX(high.x,b.x); high.y = MAX(high.y,b.y);
                CGFloat distance = LNGDistance(s->p[0],b);
                if (distance > farthest) {
                    farthest = distance;
                    s->tip = b;
                    s->toTip = length+d;
                }
            } else {
                while (next<LNGSteps && s->length*next/LNGSteps <= length+d) {
                    CGFloat t = (s->length*next/LNGSteps-length)/d;
                    s->p[next++] = LNOffset(a,(b.x-a.x)*t,(b.y-a.y)*t);
                }
            }
            length += d;
            a = b;
        }
        if (!pass) {
            if (!isfinite(length) || farthest*zoom<12) return NO;
            s->length = length;
            s->box = LNBox(low,high);
        } else s->p[LNGSteps] = a;
    }
    return YES;
}

// A line ends at its tip. A one-stroke arrow continues backwards on
// both sides of the shaft. Directed frames keep signed width and height.
static inline NSString *LNGOpenShape(const LNGStroke *s, CGFloat zoom, NSPoint *end) {
    NSPoint a = s->p[0], b = s->p[LNGSteps];
    // Distinguish a head from repeated samples in a small patch at the
    // end of a held line. Their accumulated distance alone is misleading.
    BOOL head = NO;
    for (int i=LNGSteps; s->length*i/LNGSteps > s->toTip; i--) {
        if (LNGDistance(s->p[i],s->tip)*zoom>4) { head=YES; break; }
    }
    if (head) b = s->tip;
    CGFloat length = LNGDistance(a,b);
    if (length*zoom < (head ? 30 : 16) || s->toTip>length*1.16) return nil;
    CGFloat left = 0, right = 0, dx = (b.x-a.x)/length, dy = (b.y-a.y)/length;
    for (int i=1; i<=LNGSteps; i++) {
        NSPoint p = s->p[i];
        if (!head || s->length*i/LNGSteps <= s->toTip) {
            if (LMInkDistanceToSegment(p,a,b) > MAX(2/zoom,length*.045)) return nil;
        } else {
            CGFloat along = (b.x-p.x)*dx + (b.y-p.y)*dy;
            CGFloat across = (b.x-p.x)*dy - (b.y-p.y)*dx;
            if (along < -2/zoom || along>length*.40 || fabs(across)>along*2+2/zoom) return nil;
            left = MAX(left,across);
            right = MAX(right,-across);
        }
    }
    if (head && (MIN(left,right)<MAX(4/zoom,.035*length) || MAX(left,right)>.32*length ||
                 MIN(left,right)<.38*MAX(left,right) || s->length-s->toTip>length*1.55)) return nil;
    *end = b;
    return head ? @"arrow" : @"line";
}

// A rectangle, ellipse and diamond each have unit radius in a different
// norm. Require one complete, mostly monotone turn around the box center.
// This rejects open brackets, figure eights, retraced letters and spirals.
static inline NSString *LNGLoop(const LNGStroke *s, CGFloat zoom) {
    CGFloat rx = NSWidth(s->box)/2, ry = NSHeight(s->box)/2;
    NSPoint c = LNCenter(s->box), a = s->p[0], b = s->p[LNGSteps];
    if (MIN(rx,ry)*zoom < 6 || hypot((a.x-b.x)/rx,(a.y-b.y)/ry)>.48) return nil;
    CGFloat sum[3] = {0}, peak[3] = {0}, turn = 0, travel = 0;
    CGFloat u = (a.x-c.x)/rx, v = (a.y-c.y)/ry;
    for (int i=1; i<=LNGSteps; i++) {
        CGFloat x = (s->p[i].x-c.x)/rx, y = (s->p[i].y-c.y)/ry;
        CGFloat angle = atan2(u*y-v*x,u*x+v*y);
        turn += angle;
        travel += fabs(angle);
        u = x; v = y;
        CGFloat error[] = {fabs(MAX(fabs(x),fabs(y))-1), fabs(hypot(x,y)-1), fabs(fabs(x)+fabs(y)-1)};
        for (int j=0; j<3; j++) {
            sum[j] += error[j];
            peak[j] = MAX(peak[j],error[j]);
        }
    }
    if (fabs(fabs(turn)-2*M_PI)>.65 || travel-fabs(turn)>.8) return nil;
    NSString *types[] = {@"rect",@"ellipse",@"diamond"};
    int best = 0;
    for (int i=1; i<3; i++) if (sum[i]<sum[best]) best=i;
    return sum[best]<.13*LNGSteps && peak[best]<.34 ? types[best] : nil;
}

static inline NSDictionary *LNRecognizedShape(NSDictionary *ink, CGFloat zoom) {
    LNGStroke s = {0};
    if (!LNGMeasure(ink,zoom,&s)) return nil;
    NSPoint end;
    NSString *kind = LNGOpenShape(&s,zoom,&end);
    NSRect rect = s.box;
    if (kind) rect = NSMakeRect(s.p[0].x,s.p[0].y,end.x-s.p[0].x,end.y-s.p[0].y);
    else kind = LNGLoop(&s,zoom);
    if (!kind) return nil;
    NSMutableDictionary *shape = [NSMutableDictionary dictionaryWithObject:kind forKey:@"type"];
    for (NSString *key in [NSArray arrayWithObjects:@"id",@"color",@"width",@"marker",nil])
        if ([ink objectForKey:key]) [shape setObject:[ink objectForKey:key] forKey:key];
    LNSetFrame(shape,rect);
    return shape;
}

static inline NSSet *LNCircledIDs(NSDictionary *ink, NSArray *objects, CGFloat zoom) {
    NSMutableSet *found = [NSMutableSet set];
    LNGStroke s = {0};
    if (!LNGMeasure(ink,zoom,&s) || ![LNGLoop(&s,zoom) isEqual:@"ellipse"]) return found;
    CGFloat rx = NSWidth(s.box)/2, ry = NSHeight(s.box)/2;
    if (MIN(rx,ry)*zoom<12 || MAX(rx,ry)*zoom<18) return found;
    NSPoint center = LNCenter(s.box);
    for (NSDictionary *item in objects) {
        if (!LNKey(item) || [LNKey(item) isEqual:LNKey(ink)]) continue;
        NSRect frame = LNFrame(item);
        CGFloat x = fabs(NSMidX(frame)-center.x)/rx, y = fabs(NSMidY(frame)-center.y)/ry;
        // Allow clipping the corners of an object's rectangular bounds,
        // but never select the whole background by circling its center.
        if (hypot(x,y)<=1 && hypot(x+NSWidth(frame)/(2*rx),y+NSHeight(frame)/(2*ry))<=1.26)
            [found addObject:LNKey(item)];
    }
    return found;
}

// Exact intersections also catch the middle of long, sparsely sampled
// segments. The endpoint checks cover dots, parallel strokes and near misses.
static inline BOOL LNGContact(NSPoint a, NSPoint b, NSPoint c, NSPoint d, CGFloat reach) {
    if (MAX(a.x,b.x)+reach<MIN(c.x,d.x) || MAX(c.x,d.x)+reach<MIN(a.x,b.x) ||
        MAX(a.y,b.y)+reach<MIN(c.y,d.y) || MAX(c.y,d.y)+reach<MIN(a.y,b.y)) return NO;
    CGFloat ac = (b.x-a.x)*(c.y-a.y)-(b.y-a.y)*(c.x-a.x);
    CGFloat ad = (b.x-a.x)*(d.y-a.y)-(b.y-a.y)*(d.x-a.x);
    CGFloat ca = (d.x-c.x)*(a.y-c.y)-(d.y-c.y)*(a.x-c.x);
    CGFloat cb = (d.x-c.x)*(b.y-c.y)-(d.y-c.y)*(b.x-c.x);
    return (ac*ad<0 && ca*cb<0) || LMInkDistanceToSegment(a,c,d)<=reach ||
        LMInkDistanceToSegment(b,c,d)<=reach || LMInkDistanceToSegment(c,a,b)<=reach ||
        LMInkDistanceToSegment(d,a,b)<=reach;
}

static inline NSSet *LNScratchTargets(NSDictionary *ink, NSArray *objects, CGFloat zoom) {
    NSMutableSet *found = [NSMutableSet set];
    LNGStroke s = {0};
    if (!LNGMeasure(ink,zoom,&s)) return found;
    // Keep this horizontal. A vertical zigzag could just be a tall W.
    CGFloat span = NSWidth(s.box), depth = NSHeight(s.box);
    if (span*zoom<36 || depth*zoom<6 || span<1.65*depth || s.length<span*3.5 || s.length>span*12) return found;

    // Count complete traversals between opposite outer quarters, not
    // direction changes caused by tremor. Ignore the turnaround itself.
    unsigned sweep[LNGSteps+1] = {0};
    int turn[LNGSteps+1] = {0};
    NSPoint center = LNCenter(s.box);
    CGFloat area = 0;
    int last = 0, passes = 0;
    for (int i=0; i<=LNGSteps; i++) {
        CGFloat t = (s.p[i].x-NSMinX(s.box))/span;
        NSPoint p = s.p[i], q = s.p[i==LNGSteps ? 0 : i+1];
        area += (p.x-center.x)*(q.y-center.y)-(q.x-center.x)*(p.y-center.y);
        int side = t<.22 ? -1 : t>.78 ? 1 : 0;
        if (!side) continue;
        if (last && last!=side) passes++;
        if (last!=side || side*(p.x-s.p[turn[passes]].x)>0) turn[passes] = i;
        last = side;
    }
    // Repeated ovals can reach both edges, but enclose far more area.
    if (passes<4 || fabs(area)>.5*passes*span*depth) return found;
    for (int j=1; j<=passes; j++) {
        // Count crossings near either end of a word. Do not double-count
        // one touch where the pen slows down to reverse direction.
        for (int i=turn[j-1]+1; i<=turn[j]; i++) {
            CGFloat mid = (s.p[i-1].x+s.p[i].x)/2;
            if (fabs(mid-s.p[turn[j-1]].x)>.05*span && fabs(mid-s.p[turn[j]].x)>.05*span) sweep[i]=j;
        }
    }
    for (NSDictionary *item in objects) {
        if (![LNKind(item) isEqual:@"ink"] || !LNKey(item) || [LNKey(item) isEqual:LNKey(ink)]) continue;
        CGFloat reach = 1/zoom + MIN(4/zoom,(LNValue(ink,@"width")+LNValue(item,@"width"))/2);
        if (!NSIntersectsRect(NSInsetRect(s.box,-reach,-reach),LNFrame(item))) continue;
        unsigned hit = 0;
        BOOL twice = NO;
        NSPoint a = NSZeroPoint;
        BOOL first = YES;
        for (NSArray *sample in [item objectForKey:@"points"]) {
            NSPoint b = LNGPoint(sample);
            if (first) { a = b; first = NO; }
            for (int i=1; i<=LNGSteps; i++) {
                if (!sweep[i] || sweep[i]==hit ||
                    !LNGContact(a,b,s.p[i-1],s.p[i],reach)) continue;
                if (hit) { twice = YES; break; }
                hit = sweep[i];
            }
            if (twice) { [found addObject:LNKey(item)]; break; }
            a = b;
        }
    }
    return found;
}
