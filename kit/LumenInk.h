// SPDX-License-Identifier: LGPL-2.1-or-later
#pragma once
#import "LumenKit.h"
#include <math.h>
#include <stdlib.h>
#include <stdint.h>
#include <string.h>

// Preserve the raw samples in the document. The outline is disposable, in
// document points and independent of view scale. Pressure is normalized to
// [0,1]; supply 1 for a fixed-width pen. Fill once, even for translucent ink.
typedef struct {
    NSPoint point;
    CGFloat pressure;
} LMInkSample;

static inline CGFloat LMInkDistanceToSegment(NSPoint p, NSPoint a, NSPoint b) {
    CGFloat dx = b.x-a.x, dy = b.y-a.y, len2 = dx*dx + dy*dy;
    CGFloat t = len2 ? ((p.x-a.x)*dx + (p.y-a.y)*dy)/len2 : 0;
    t = MIN(1, MAX(0, t));
    return hypot(p.x-a.x-dx*t, p.y-a.y-dy*t);
}

static inline NSPoint LMInkMidpoint(NSPoint a, NSPoint b) {
    return NSMakePoint((a.x+b.x)/2, (a.y+b.y)/2);
}

// Offset both sides along the local normal. At a reversal, finish the
// preceding ribbon with a round join and start a fresh ribbon. This avoids
// twisting the outline at the tops of narrow loops and handwritten cusps.
static inline void LMInkRibbon(NSBezierPath *path, NSPoint *edge, NSUInteger count) {
    [path moveToPoint:edge[0]];
    for (NSUInteger j = 0; j < 2; ++j) {
        NSPoint *side = edge + j*count;
        if (j) [path lineToPoint:side[0]];
        for (NSUInteger i = 1; i + 1 < count; ++i) {
            NSPoint a = side[i-1], b = side[i], c = side[i+1];
            // Limit rounding to the local sample spacing. For sparse input
            // never cut across a corner by more than one document point.
            CGFloat span = MAX(hypot(b.x-a.x, b.y-a.y), hypot(c.x-b.x, c.y-b.y));
            CGFloat t = span > 2 ? 1/span : .5;
            NSPoint left = NSMakePoint(b.x + t*(a.x-b.x), b.y + t*(a.y-b.y));
            NSPoint right = NSMakePoint(b.x + t*(c.x-b.x), b.y + t*(c.y-b.y));
            [path lineToPoint:left];
            [path curveToPoint:right controlPoint1:LMInkMidpoint(left, b)
                                     controlPoint2:LMInkMidpoint(b, right)];
        }
        [path lineToPoint:side[count-1]];
    }
    [path closePath];
}

// A stroke-local sequence keeps the tooth of the paper steady across redraws,
// translations and vector export. Scatter flecks in document space along the
// smoothed centreline. Bound work even for very sparse or imported samples.
static inline CGFloat LMInkNoise(uint32_t *seed) {
    *seed = *seed * 1664525u + 1013904223u;
    return (*seed >> 8) / 16777216.;
}

static inline void LMInkGraphite(NSBezierPath *grain, LMInkSample *line, NSUInteger n, CGFloat width) {
    if (!n) return;
    // Limit one stroke to 8k flecks, distributed along its entire length.
    NSUInteger step = 1+n/8192, budget = MIN(128,8192*step/MAX(1,n));
    for (NSUInteger i = 1; i < MAX(2,n); i += step) {
        uint32_t seed = 1831 + i*2654435761u;
        NSPoint a = line[i-1].point, b = line[MIN(i,n-1)].point;
        CGFloat r0 = line[i-1].pressure, r1 = line[MIN(i,n-1)].pressure;
        // Continue the grain through the round caps, including a single dot.
        CGFloat dx = n == 1 ? 1 : b.x-a.x, dy = b.y-a.y, length = hypot(dx,dy);
        if (length < .01) continue;
        if (i == 1) { a.x -= dx*r0/length; a.y -= dy*r0/length; }
        if (i+1 >= n) { b.x += dx*r1/length; b.y += dy*r1/length; }
        dx = b.x-a.x; dy = b.y-a.y; length = hypot(dx,dy);
        NSUInteger count = MIN(budget, ceil(length * MIN(20, r0+r1)));
        for (NSUInteger j = 0; j < count; ++j) {
            CGFloat t = (j+LMInkNoise(&seed))/count;
            CGFloat radius = r0 + t*(r1-r0);
            CGFloat offset = (2*LMInkNoise(&seed)-1)*radius/length;
            CGFloat size = (.35+.65*LMInkNoise(&seed)) * (.6+.6*MIN(1, 2*radius/width));
            CGFloat x = a.x + t*dx - offset*dy, y = a.y + t*dy + offset*dx;
            // Short irregular graphite slivers along the direction of travel.
            CGFloat u = dx/length*size, v = dy/length*size;
            [grain moveToPoint:NSMakePoint(x-u,y-v)];
            [grain lineToPoint:NSMakePoint(x+.45*v,y-.45*u)];
            [grain lineToPoint:NSMakePoint(x+.8*u,y+.8*v)];
            [grain lineToPoint:NSMakePoint(x-.5*v,y+.5*u)];
            [grain closePath];
        }
    }
}

static inline CGFloat LMInkPencilScale(NSPoint tilt) {
    return 1 + 1.5 * MIN(1,hypot(tilt.x,tilt.y)/65);
}

typedef enum { LMInkRaw, LMInkBalanced, LMInkSteady } LMInkSmoothing;

static inline void LMInkSmoothPass(LMInkSample *line, NSUInteger n, BOOL steady) {
    if (n < 3) return;
    // Symmetric three-tap low-pass filter. It acts perpendicular to the
    // local chord, so unevenly spaced input cannot move a corner along
    // the stroke. Preserve deliberate changes of direction and both ends.
    // Use the unmodified predecessor so a live stroke never acquires lag.
    LMInkSample before = line[0];
    NSPoint prior = before.point;
    for (NSUInteger i=1; i+1<n; ++i) {
        LMInkSample here = line[i], after = line[i+1];
        NSPoint a = before.point, b = here.point, c = after.point;
        CGFloat x = c.x-a.x, y = c.y-a.y, length2 = x*x+y*y;
        CGFloat dot = (b.x-a.x)*(c.x-b.x)+(b.y-a.y)*(c.y-b.y);
        // Slow writing can alternate between adjacent digitizer positions,
        // producing apparent right angles on a straight line. Only soften
        // these tiny reversals when the turns on BOTH sides oppose this one.
        BOOL chatter = NO;
        if (steady && dot <= 0 && length2 > .01 && i >= 2 && i+2 < n &&
            hypot(b.x-a.x,b.y-a.y) < 1.5 && hypot(c.x-b.x,c.y-b.y) < 1.5) {
            NSPoint d = line[i+2].point;
            CGFloat turn = (b.x-a.x)*(c.y-b.y) - (b.y-a.y)*(c.x-b.x);
            CGFloat left = (a.x-prior.x)*(b.y-a.y) - (a.y-prior.y)*(b.x-a.x);
            CGFloat right = (c.x-b.x)*(d.y-c.y) - (c.y-b.y)*(d.x-c.x);
            chatter = turn*left < 0 && turn*right < 0;
        }
        if ((dot > 0 || chatter) && length2 > .01) {
            CGFloat t = ((b.x-a.x)*x+(b.y-a.y)*y)/length2;
            if (chatter) t = MIN(1,MAX(0,t));
            CGFloat dx = a.x+t*x-b.x, dy = a.y+t*y-b.y;
            CGFloat gain = .5 / MAX(1.,hypot(dx,dy));
            line[i].point = NSMakePoint(b.x+gain*dx,b.y+gain*dy);
        }
        line[i].pressure = (before.pressure+2*here.pressure+after.pressure)*.25;
        prior = a;
        before = here;
    }
}

// The two columns of this matrix are the axes of an elliptical nib. Tilt
// deflects the default cut continuously, even as the pen crosses upright.
typedef struct { NSPoint major, minor; } LMInkNib;

static inline LMInkNib LMInkFountainNib(NSPoint tilt) {
    CGFloat slope = .46 + .012 * tilt.x + .006 * tilt.y;
    CGFloat x = 1 / sqrt(1 + slope*slope), y = slope*x;
    CGFloat aspect = .48 - .18 * MIN(1, hypot(tilt.x, tilt.y)/65);
    return (LMInkNib){{x,y}, {-aspect*y,aspect*x}};
}

// The point on the ellipse whose tangent is parallel to the pen's motion.
// Transform the normal into nib space, normalize, then transform back.
static inline NSPoint LMInkNibEdge(LMInkNib nib, NSPoint normal, CGFloat r) {
    CGFloat a = normal.x*nib.major.x + normal.y*nib.major.y;
    CGFloat b = normal.x*nib.minor.x + normal.y*nib.minor.y;
    CGFloat scale = r / hypot(a,b);
    return NSMakePoint(scale*(a*nib.major.x + b*nib.minor.x),
                       scale*(a*nib.major.y + b*nib.minor.y));
}

static inline void LMInkNibCap(NSBezierPath *path, LMInkNib nib, NSPoint p, CGFloat r) {
    NSPoint a = NSMakePoint(nib.major.x*r, nib.major.y*r);
    NSPoint b = NSMakePoint(nib.minor.x*r, nib.minor.y*r);
    // Four cubic quarter-ellipses. Match the winding of the ribbon.
    const CGFloat k = .5522847498307936;
    [path moveToPoint:NSMakePoint(p.x+a.x,p.y+a.y)];
    for (NSUInteger i=0; i<4; i++) {
        [path curveToPoint:NSMakePoint(p.x+b.x,p.y+b.y)
             controlPoint1:NSMakePoint(p.x+a.x+k*b.x,p.y+a.y+k*b.y)
             controlPoint2:NSMakePoint(p.x+b.x+k*a.x,p.y+b.y+k*a.y)];
        NSPoint next = NSMakePoint(-a.x,-a.y);
        a = b;
        b = next;
    }
    [path closePath];
}

// Ease out over just the ends, measured in document points. Insert a support
// sample on a sparse first/last segment so two distant events don't turn the
// whole stroke into a hairline. The input arrays have two spare slots.
static inline NSUInteger LMInkTaper(LMInkSample *line, LMInkNib *nibs, NSUInteger n, CGFloat width) {
    if (n < 2) return n;
    CGFloat span = MIN(12, MAX(3, 1.6*width));
    for (int end=0; end<2; end++) {
        NSUInteger i = end ? n-1 : 0, j = end ? n-2 : 1;
        NSPoint a = line[i].point, b = line[j].point;
        CGFloat length = hypot(b.x-a.x,b.y-a.y);
        if (length <= span + .05) continue;
        CGFloat t = span/length;
        LMInkSample extra = {{a.x+t*(b.x-a.x), a.y+t*(b.y-a.y)},
                             line[i].pressure+t*(line[j].pressure-line[i].pressure)};
        NSUInteger slot = end ? n-1 : 1;
        memmove(line+slot+1,line+slot,(n-slot)*sizeof(*line));
        memmove(nibs+slot+1,nibs+slot,(n-slot)*sizeof(*nibs));
        line[slot] = extra;
        nibs[slot] = nibs[end ? n : 0];
        n++;
    }
    for (int end=0; end<2; end++) {
        CGFloat distance = 0;
        for (NSUInteger j=0; j<n && distance<span; ++j) {
            NSUInteger i = end ? n-1-j : j;
            CGFloat t = distance/span;
            line[i].pressure *= .55 + .45*t*t*(3-2*t);
            if (j+1 == n) break;
            NSPoint a = line[i].point, b = line[end ? i-1 : i+1].point;
            distance += hypot(b.x-a.x,b.y-a.y);
        }
    }
    return n;
}

// Supply one tilt in degrees per sample or NULL for upright. Graphite broadens
// on its side, a fountain nib turns with the pen. Fill the outline first,
// then clip any graphite grain to it. Samples always remain untouched.
// The optional weights, one in [0,1] per sample, thin the mark where it is
// drawn and never reach the samples: ink that goes away by itself narrows to
// nothing along the stroke.
static inline NSBezierPath *LMInkWeightedOutline(const LMInkSample *samples, NSUInteger count,
        CGFloat width, const NSPoint *tilts, NSBezierPath *grain, BOOL fountain, LMInkSmoothing smoothing,
        const CGFloat *weights) {
    NSBezierPath *path = [NSBezierPath bezierPath];
    if (!samples || !count || !(width > 0) || !isfinite(width) || count > SIZE_MAX-2) return path;
    NSUInteger capacity = count + (fountain ? 2 : 0);
    LMInkSample *line = calloc(capacity, sizeof(*line));
    NSPoint *edge = calloc(capacity, 2*sizeof(*edge));
    LMInkNib *nibs = fountain ? calloc(capacity, sizeof(*nibs)) : NULL;
    if (!line || !edge || (fountain && !nibs)) { free(line); free(edge); free(nibs); return path; }
    NSUInteger n = 0;
    for (NSUInteger i = 0; i < count; ++i) {
        NSPoint p = samples[i].point;
        if (!isfinite(p.x) || !isfinite(p.y) || !isfinite(samples[i].pressure)) continue;
        NSPoint tilt = tilts ? tilts[i] : NSZeroPoint;
        if (!isfinite(tilt.x) || !isfinite(tilt.y)) tilt = NSZeroPoint;
        CGFloat pressure = MIN(1, MAX(0, samples[i].pressure));
        CGFloat r = width * (fountain ? .09 + .41*pressure : .13 + .37*pressure);
        if (tilts && !fountain) r *= LMInkPencilScale(tilt);
        if (weights) r *= isfinite(weights[i]) ? MIN(1, MAX(0, weights[i])) : 1;
        if (n && hypot(p.x-line[n-1].point.x, p.y-line[n-1].point.y) < .05) {
            line[n-1].pressure = MAX(line[n-1].pressure, r);
            continue;
        }
        if (nibs) nibs[n] = LMInkFountainNib(tilt);
        line[n++] = (LMInkSample){p, r};
    }
    // A bounded symmetric filter needs no clock or predicted points. Only
    // the last four filtered samples can change on the next pen event.
    int passes = smoothing == LMInkRaw ? 0 : smoothing == LMInkSteady ? 3 : 1;
    for (int pass=0; pass<passes; pass++) LMInkSmoothPass(line,n,pass == 0 && smoothing == LMInkSteady);
    if (nibs) n = LMInkTaper(line,nibs,n,width);
    if (grain) LMInkGraphite(grain, line, n, width);
    NSPoint previous = NSZeroPoint;
    NSUInteger start = 0;
    for (NSUInteger i = 0; i < n; ++i) {
        NSPoint p = line[i].point, next = previous;
        CGFloat r = line[i].pressure;
        if (i+1 < n) {
            CGFloat dx = line[i+1].point.x-p.x, dy = line[i+1].point.y-p.y;
            CGFloat length = hypot(dx, dy);
            if (length > 0) next = NSMakePoint(-dy/length, dx/length);
        }
        if (!i) previous = next;
        BOOL cusp = previous.x*next.x + previous.y*next.y < .25;
        if (!i || i+1 == n || cusp) {
            if (nibs) LMInkNibCap(path,nibs[i],p,r);
            else [path appendBezierPathWithOvalInRect:NSMakeRect(p.x-r, p.y-r, 2*r, 2*r)];
        }
        if (n == 1) break;
        for (NSUInteger k = 0; k <= (NSUInteger)cusp; ++k) {
            NSPoint normal = cusp ? (k ? next : previous) : LMInkMidpoint(previous, next);
            NSPoint offset;
            if (nibs) {
                offset = LMInkNibEdge(nibs[i],normal,r);
            } else {
                CGFloat scale = r/hypot(normal.x, normal.y);
                offset = NSMakePoint(normal.x*scale,normal.y*scale);
            }
            // Counterclockwise, like the ovals used for round caps.
            edge[i] = NSMakePoint(p.x-offset.x, p.y-offset.y);
            edge[2*n-1-i] = NSMakePoint(p.x+offset.x, p.y+offset.y);
            if ((cusp && !k) || i+1 == n) {
                NSUInteger length = i+1-start;
                // A cusp ends a subpath early. Compact its return edge next
                // to the outbound edge, without overwriting future samples.
                memmove(edge+i+1, edge+2*n-1-i, length*sizeof(*edge));
                LMInkRibbon(path, edge+start, length);
                start = i;
            }
        }
        previous = next;
    }
    free(nibs);
    free(line);
    free(edge);
    return path;
}

static inline NSBezierPath *LMInkStyledOutline(const LMInkSample *samples, NSUInteger count,
        CGFloat width, const NSPoint *tilts, NSBezierPath *grain, BOOL fountain, LMInkSmoothing smoothing) {
    return LMInkWeightedOutline(samples,count,width,tilts,grain,fountain,smoothing,NULL);
}

static inline NSBezierPath *LMInkBrushOutline(const LMInkSample *samples, NSUInteger count,
                                              CGFloat width, const NSPoint *tilts, NSBezierPath *grain) {
    return LMInkStyledOutline(samples,count,width,tilts,grain,NO,LMInkBalanced);
}

static inline NSBezierPath *LMInkOutline(const LMInkSample *samples, NSUInteger count, CGFloat width) {
    return LMInkBrushOutline(samples, count, width, NULL, nil);
}

// Pen feedback lives in flipped view coordinates, outside the document
// transform. Pass the nominal width at the current zoom. Hover has no
// pressure, so use the full nib instead of a zero-pressure hairline.
typedef enum {
    LMInkCursorPen, LMInkCursorPencil, LMInkCursorFountain, LMInkCursorHighlighter,
    LMInkCursorEraser, LMInkCursorCrosshair, LMInkCursorArrow, LMInkCursorHand, LMInkCursorText
} LMInkCursorKind;

static inline CGFloat LMInkCursorDiameter(LMInkCursorKind kind, CGFloat width, NSPoint tilt) {
    if (!isfinite(width)) width = 0;
    switch (kind) {
        case LMInkCursorPencil:
            if (isfinite(tilt.x) && isfinite(tilt.y)) width *= LMInkPencilScale(tilt);
            break;
        case LMInkCursorEraser: return MAX(LMSizeInkCursorRing,width);
        case LMInkCursorCrosshair: case LMInkCursorArrow:
        case LMInkCursorHand: case LMInkCursorText: return LMSizeCursor;
        default: break;
    }
    return MAX(LMSizeInkCursorMin,width);
}

// Include the keyline, antialiasing and any rotation of the nib. Computing
// damage for the old and new positions needs no paths or graphics context.
static inline NSRect LMInkCursorBounds(LMInkCursorKind kind, NSPoint point, CGFloat width, NSPoint tilt) {
    if (!isfinite(point.x) || !isfinite(point.y)) return NSZeroRect;
    CGFloat d = LMInkCursorDiameter(kind,width,tilt);
    CGFloat offset = kind == LMInkCursorArrow ? 0 : d/2;
    NSRect box = NSMakeRect(point.x-offset,point.y-offset,d,d);
    return NSIntegralRect(NSInsetRect(box,-2*LMStrokeRule,-2*LMStrokeRule));
}

// The platform cursor image can be owned entirely by the compositor.
// Draw the non-writing tools as vectors on the same 24-unit grid.
static inline void LMInkCursorSymbol(NSBezierPath *path, LMInkCursorKind kind, NSPoint point) {
    if (kind == LMInkCursorArrow) {
        NSPoint arrow[] = {{0,0},{0,17},{4,13},{8,21},{11,19.5},{7,12},{14,12}};
        [path appendBezierPathWithPoints:arrow count:sizeof(arrow)/sizeof(*arrow)];
        [path closePath];
    } else if (kind == LMInkCursorHand) {
        [path moveToPoint:NSMakePoint(-6,1)];
        for (int i=0; i<4; i++) {
            CGFloat x = -6+4*i, y = i == 1 ? -9 : i == 3 ? -5 : -7;
            [path lineToPoint:NSMakePoint(x,y)];
            [path curveToPoint:NSMakePoint(x+4,y) controlPoint1:NSMakePoint(x,y-2.6)
                controlPoint2:NSMakePoint(x+4,y-2.6)];
            [path lineToPoint:NSMakePoint(x+4,i == 3 ? 2 : -1)];
        }
        [path curveToPoint:NSMakePoint(-5,7) controlPoint1:NSMakePoint(10,11)
            controlPoint2:NSMakePoint(0,13)];
        [path lineToPoint:NSMakePoint(-10,1)];
        [path curveToPoint:NSMakePoint(-6,1) controlPoint1:NSMakePoint(-12,-2)
            controlPoint2:NSMakePoint(-9,-3)];
        [path closePath];
    } else if (kind == LMInkCursorText) {
        for (int y=-9; y<=9; y+=18) {
            [path moveToPoint:NSMakePoint(-4,y)];
            [path lineToPoint:NSMakePoint(4,y)];
        }
        [path moveToPoint:NSMakePoint(0,-9)];
        [path lineToPoint:NSMakePoint(0,9)];
    } else {
        for (int sign=-1; sign<=1; sign+=2) {
            [path moveToPoint:NSMakePoint(3*sign,0)];
            [path lineToPoint:NSMakePoint(10*sign,0)];
            [path moveToPoint:NSMakePoint(0,3*sign)];
            [path lineToPoint:NSMakePoint(0,10*sign)];
        }
    }
    NSAffineTransform *placement = [NSAffineTransform transform];
    [placement translateXBy:point.x yBy:point.y];
    [placement scaleBy:LMSizeCursor/24.];
    [path transformUsingAffineTransform:placement];
}

static inline void LMDrawInkCursor(LMInkCursorKind kind, NSPoint point, CGFloat width,
                                   NSPoint tilt, NSColor *color) {
    if (!isfinite(point.x) || !isfinite(point.y)) return;
    if (!isfinite(tilt.x) || !isfinite(tilt.y)) tilt = NSZeroPoint;
    CGFloat d = LMInkCursorDiameter(kind,width,tilt);
    NSBezierPath *path = [NSBezierPath bezierPath];
    BOOL solid = NO;
    switch (kind) {
        case LMInkCursorArrow: case LMInkCursorHand:
        case LMInkCursorCrosshair: case LMInkCursorText:
            LMInkCursorSymbol(path,kind,point);
            solid = kind == LMInkCursorArrow || kind == LMInkCursorHand;
            if (solid) color = kind == LMInkCursorHand ? [NSColor whiteColor] : [NSColor blackColor];
            break;
        case LMInkCursorFountain:
            LMInkNibCap(path,LMInkFountainNib(tilt),point,d/2);
            solid = YES;
            break;
        default:
            [path appendBezierPathWithOvalInRect:NSMakeRect(point.x-d/2,point.y-d/2,d,d)];
            solid = d < LMSizeInkCursorRing && kind != LMInkCursorHighlighter;
            break;
    }

    // Contrast against the pigment itself. On a photo or inverted paper,
    // at least one of the two adjacent colors remains visible.
    NSColor *rgb = [color colorUsingColorSpaceName:NSCalibratedRGBColorSpace] ?: [NSColor blackColor];
    unsigned hex = lmPackRgb([rgb redComponent],[rgb greenComponent],[rgb blueComponent]);
    NSColor *edge = LMContrastRatio(hex,0) > LMContrastRatio(hex,0xffffff)
        ? [NSColor blackColor] : [NSColor whiteColor];
    [NSGraphicsContext saveGraphicsState];
    if (kind == LMInkCursorHighlighter) {
        [[rgb colorWithAlphaComponent:LMOpacityInkHighlighter] setFill];
        [path fill];
    }
    [path setLineJoinStyle:NSRoundLineJoinStyle];
    BOOL openPath = kind == LMInkCursorCrosshair || kind == LMInkCursorText;
    [path setLineWidth:(openPath ? 3 : 2)*LMStrokeRule];
    [edge setStroke];
    [path stroke];
    if (solid) {
        [rgb setFill];
        [path fill];
        if (kind == LMInkCursorHand) {
            // Keep the lines between adjacent fingers inside the palm.
            [edge setStroke];
            [path setLineWidth:LMStrokeRule];
            [path stroke];
        }
    } else {
        // Keep a single keyline outside a hollow tip. Its inner edge
        // stays open even at the minimum size.
        if (openPath) [path setLineWidth:LMStrokeRule];
        else [path addClip];
        [rgb setStroke];
        [path stroke];
    }
    [NSGraphicsContext restoreGraphicsState];
}
