// SPDX-License-Identifier: LGPL-2.1-or-later
#pragma once
#import <Foundation/Foundation.h>
#include <math.h>
#include <stdlib.h>

// Project object bounds onto one axis in document units. Keep the caller's
// index so sorting by position never changes paint order.
typedef struct {
    NSUInteger index;
    CGFloat start, extent, offset;
} LMCanvasItem;

static inline LMCanvasItem LMCanvasProject(NSRect bounds, BOOL vertical, NSUInteger index) {
    return (LMCanvasItem){index, vertical ? NSMinY(bounds) : NSMinX(bounds),
                         vertical ? NSHeight(bounds) : NSWidth(bounds), 0};
}

static inline CGFloat LMCanvasMiddle(LMCanvasItem a) { return a.start + a.extent/2; }

static inline int LMCanvasPositionOrder(const void *left, const void *right) {
    const LMCanvasItem *a = left, *b = right;
    CGFloat x = LMCanvasMiddle(*a), y = LMCanvasMiddle(*b);
    if (x != y) return x < y ? -1 : 1;
    return (a->index > b->index) - (a->index < b->index);
}

typedef enum { LMCanvasStart, LMCanvasCenter, LMCanvasEnd, LMCanvasDistribute } LMCanvasAlignment;

// The caller supplies one projected item per eligible object. Write offsets
// relative to the original snapshot. Distribution fixes both outer objects.
static inline void LMCanvasArrange(LMCanvasItem *items, NSUInteger count, LMCanvasAlignment how) {
    if (!count) return;
    CGFloat lo = items[0].start, hi = lo + items[0].extent;
    for (NSUInteger i=0; i<count; ++i) {
        lo = MIN(lo,items[i].start);
        hi = MAX(hi,items[i].start + items[i].extent);
        items[i].offset = 0;
    }
    if (how != LMCanvasDistribute) {
        CGFloat fraction = how == LMCanvasCenter ? .5 : how == LMCanvasEnd ? 1 : 0;
        for (NSUInteger i=0; i<count; ++i)
            items[i].offset = lo + fraction*(hi-lo-items[i].extent) - items[i].start;
        return;
    }
    if (count < 3) return;
    qsort(items,count,sizeof(*items),LMCanvasPositionOrder);
    CGFloat cursor = items[0].start + items[0].extent;
    CGFloat space = items[count-1].start - cursor;
    for (NSUInteger i=1; i<count-1; ++i) space -= items[i].extent;
    CGFloat gap = space/(count-1);
    // If equal gaps cannot fit, space centers evenly to keep their order.
    CGFloat first = LMCanvasMiddle(items[0]);
    CGFloat step = (LMCanvasMiddle(items[count-1])-first)/(count-1);
    for (NSUInteger i=1; i<count-1; ++i) {
        items[i].offset = gap < 0 ? first + step*i - LMCanvasMiddle(items[i])
                                  : cursor + gap - items[i].start;
        cursor += gap + items[i].extent;
    }
}

// Collect nearby guides in one pass without allocating or sorting during a
// drag. Configure one axis per direction, using the raw, unsnapped position.
typedef struct {
    LMCanvasItem moving;
    CGFloat tolerance, correction, guide, before, after;
} LMCanvasSnap;

static inline LMCanvasSnap LMCanvasBeginSnap(NSRect proposed, BOOL vertical, CGFloat tolerance) {
    return (LMCanvasSnap){LMCanvasProject(proposed,vertical,0),tolerance,0,NAN,-INFINITY,INFINITY};
}

static inline void LMCanvasTryGuide(LMCanvasSnap *axis, CGFloat position, CGFloat guide) {
    CGFloat correction = guide - position;
    if (fabs(correction) <= axis->tolerance &&
        (isnan(axis->guide) || fabs(correction) < fabs(axis->correction))) {
        axis->correction = correction;
        axis->guide = guide;
    }
}

static inline void LMCanvasConsiderSnap(LMCanvasSnap *axis, LMCanvasItem target, BOOL overlaps) {
    LMCanvasItem m = axis->moving;
    CGFloat end = m.start + m.extent, far = target.start + target.extent;
    LMCanvasTryGuide(axis,LMCanvasMiddle(m),LMCanvasMiddle(target));
    LMCanvasTryGuide(axis,m.start,target.start);
    LMCanvasTryGuide(axis,end,far);
    LMCanvasTryGuide(axis,m.start,far);
    LMCanvasTryGuide(axis,end,target.start);
    if (overlaps && far <= m.start) axis->before = MAX(axis->before,far);
    if (overlaps && target.start >= end) axis->after = MIN(axis->after,target.start);
}

// Only the nearest neighbors in the same row or column can suggest even
// spacing. A missing guide is NAN because zero is a valid paper coordinate.
static inline CGFloat LMCanvasFinishSnap(LMCanvasSnap *axis) {
    if (isfinite(axis->before) && isfinite(axis->after))
        LMCanvasTryGuide(axis,LMCanvasMiddle(axis->moving),(axis->before + axis->after)/2);
    return axis->correction;
}

// Cache target rectangles on press. Pass the original selection bounds and
// total pointer displacement on every move. Divide the desired screen
// tolerance by zoom. Both the result and optional guides are in paper units.
static inline NSPoint LMCanvasSnapDelta(const NSRect *targets, NSUInteger count, NSRect moving,
                                         NSPoint delta, CGFloat tolerance, NSPoint *guides) {
    if (guides) *guides = NSMakePoint(NAN,NAN);
    if (!count || !(tolerance > 0) || !isfinite(tolerance) || NSIsEmptyRect(moving)) return delta;
    NSRect r = NSOffsetRect(moving,delta.x,delta.y);
    // A purely horizontal drag should never move the selection vertically.
    LMCanvasSnap x = LMCanvasBeginSnap(r,NO,delta.x ? tolerance : 0);
    LMCanvasSnap y = LMCanvasBeginSnap(r,YES,delta.y ? tolerance : 0);
    for (NSUInteger i=0; i<count; ++i) {
        NSRect t = targets[i];
        CGFloat dx = MAX(NSMinX(t)-NSMaxX(r),NSMinX(r)-NSMaxX(t));
        CGFloat dy = MAX(NSMinY(t)-NSMaxY(r),NSMinY(r)-NSMaxY(t));
        // Limit a guide to a local neighborhood, retaining more reach for
        // large panels than for tiny objects on an infinite board.
        if (dx > MAX(NSWidth(t),NSWidth(r)) + 24*tolerance ||
            dy > MAX(NSHeight(t),NSHeight(r)) + 24*tolerance) continue;
        LMCanvasConsiderSnap(&x,LMCanvasProject(t,NO,0),dy <= 0);
        LMCanvasConsiderSnap(&y,LMCanvasProject(t,YES,0),dx <= 0);
    }
    delta.x += LMCanvasFinishSnap(&x);
    delta.y += LMCanvasFinishSnap(&y);
    if (guides) *guides = NSMakePoint(x.guide,y.guide);
    return delta;
}
