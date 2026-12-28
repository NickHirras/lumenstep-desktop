// SPDX-License-Identifier: LGPL-2.1-or-later
#pragma once
#import <AppKit/AppKit.h>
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

// Supply one tilt in degrees per sample or NULL for upright. Graphite broadens
// when held on its side. Fill the outline first, then clip the grain to it.
static inline NSBezierPath *LMInkBrushOutline(const LMInkSample *samples, NSUInteger count,
                                              CGFloat width, const NSPoint *tilts, NSBezierPath *grain) {
    NSBezierPath *path = [NSBezierPath bezierPath];
    if (!samples || !count || !(width > 0) || !isfinite(width)) return path;
    LMInkSample *line = calloc(count, sizeof(*line));
    NSPoint *edge = calloc(count, 2*sizeof(*edge));
    if (!line || !edge) { free(line); free(edge); return path; }
    NSUInteger n = 0;
    for (NSUInteger i = 0; i < count; ++i) {
        NSPoint p = samples[i].point;
        if (!isfinite(p.x) || !isfinite(p.y) || !isfinite(samples[i].pressure)) continue;
        CGFloat r = width * (.13 + .37 * MIN(1, MAX(0, samples[i].pressure)));
        if (tilts) r *= LMInkPencilScale(tilts[i]);
        if (n && hypot(p.x-line[n-1].point.x, p.y-line[n-1].point.y) < .05) {
            line[n-1].pressure = MAX(line[n-1].pressure, r);
            continue;
        }
        line[n++] = (LMInkSample){p, r};
    }
    // Symmetric three-tap low-pass filter. It acts perpendicular to the
    // local chord, so unevenly spaced input cannot move a corner along
    // the stroke. Preserve deliberate changes of direction and both ends.
    // Use the unmodified predecessor so a live stroke never acquires lag.
    LMInkSample before = line[0];
    for (NSUInteger i=1; i+1<n; ++i) {
        LMInkSample here = line[i], after = line[i+1];
        NSPoint a = before.point, b = here.point, c = after.point;
        CGFloat x = c.x-a.x, y = c.y-a.y, length2 = x*x+y*y;
        CGFloat dot = (b.x-a.x)*(c.x-b.x)+(b.y-a.y)*(c.y-b.y);
        if (dot > 0 && length2 > .01) {
            CGFloat t = ((b.x-a.x)*x+(b.y-a.y)*y)/length2;
            CGFloat dx = a.x+t*x-b.x, dy = a.y+t*y-b.y;
            CGFloat gain = .5 / MAX(1.,hypot(dx,dy));
            line[i].point = NSMakePoint(b.x+gain*dx,b.y+gain*dy);
        }
        line[i].pressure = (before.pressure+2*here.pressure+after.pressure)*.25;
        before = here;
    }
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
        if (!i || i+1 == n || cusp)
            [path appendBezierPathWithOvalInRect:NSMakeRect(p.x-r, p.y-r, 2*r, 2*r)];
        if (n == 1) break;
        for (NSUInteger k = 0; k <= (NSUInteger)cusp; ++k) {
            NSPoint normal = cusp ? (k ? next : previous) : LMInkMidpoint(previous, next);
            CGFloat scale = r/hypot(normal.x, normal.y);
            CGFloat x = normal.x*scale, y = normal.y*scale;
            // Counterclockwise, like the ovals used for round caps.
            edge[i] = NSMakePoint(p.x-x, p.y-y);
            edge[2*n-1-i] = NSMakePoint(p.x+x, p.y+y);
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
    free(line);
    free(edge);
    return path;
}

static inline NSBezierPath *LMInkOutline(const LMInkSample *samples, NSUInteger count, CGFloat width) {
    return LMInkBrushOutline(samples, count, width, NULL, nil);
}
