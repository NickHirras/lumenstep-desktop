// SPDX-License-Identifier: LGPL-2.1-or-later
#pragma once
#import <AppKit/AppKit.h>
#import "LumenTokens.h"
#include <math.h>

// A nonnegative series in a flipped view. The owner supplies samples oldest
// first and a common ceiling, labels the units and exposes a textual reading.
// A nonfinite value is a gap, not an observed zero. No paths cross gaps.
typedef struct {
    NSUInteger count;
    double minimum, maximum, mean;
} LMChartRange;

static inline LMChartRange LMChartMeasure(const double *values, NSUInteger count) {
    LMChartRange range = {0};
    for (NSUInteger i = 0; values && i < count; i++) {
        double v = values[i];
        if (!isfinite(v)) continue;
        if (!range.count || v < range.minimum) range.minimum = v;
        if (!range.count || v > range.maximum) range.maximum = v;
        range.count++;
        range.mean += (v-range.mean)/range.count;
    }
    return range;
}

// index is the slot in the entire plot, including unused leading slots.
static inline NSPoint LMChartPoint(NSRect plot, NSUInteger index, NSUInteger capacity,
                                    double value, double maximum) {
    double x = capacity > 1 ? MIN(1, (double)index/(capacity-1)) : 1;
    double y = maximum > 0 && isfinite(value) ? MIN(1, MAX(0, value/maximum)) : 0;
    return NSMakePoint(NSMinX(plot)+x*NSWidth(plot), NSMaxY(plot)-y*NSHeight(plot));
}

// Draw only the latest capacity samples. Leave half a marker's width on
// each side of plot. Supply the same capacity for time-aligned series.
static inline void LMChartDraw(NSRect plot, const double *values, NSUInteger count,
                               NSUInteger capacity, double maximum, NSColor *color, BOOL filled) {
    if (!values || !capacity || !(maximum > 0) || !color || NSIsEmptyRect(plot)) return;
    if (count > capacity) { values += count-capacity; count = capacity; }
    for (NSUInteger i = 0; i < count;) {
        if (!isfinite(values[i])) { i++; continue; }
        NSPoint first = LMChartPoint(plot, capacity-count+i, capacity, values[i], maximum);
        NSPoint last = first;
        NSBezierPath *line = [NSBezierPath bezierPath];
        [line moveToPoint:first];
        while (++i < count && isfinite(values[i])) {
            last = LMChartPoint(plot, capacity-count+i, capacity, values[i], maximum);
            [line lineToPoint:last];
        }
        if (filled && last.x > first.x) {
            NSBezierPath *area = [[line copy] autorelease];
            [area lineToPoint:NSMakePoint(last.x, NSMaxY(plot))];
            [area lineToPoint:NSMakePoint(first.x, NSMaxY(plot))];
            [area closePath];
            [[color colorWithAlphaComponent:LMAccentSelectionLight] setFill];
            [area fill];
        }
        [color set];
        [line setLineWidth:LMStrokeIcon];
        [line setLineJoinStyle:NSRoundLineJoinStyle];
        [line stroke];
        if (last.x == first.x || i == count) {
            CGFloat r = LMStrokeFocus;
            [[NSBezierPath bezierPathWithOvalInRect:NSMakeRect(last.x-r,last.y-r,2*r,2*r)] fill];
        }
    }
}
