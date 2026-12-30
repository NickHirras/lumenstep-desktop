// SPDX-License-Identifier: LGPL-2.1-or-later
#pragma once
// The part of kit/LumenChart.h the figures need, frozen with the rest of this folder.
#import <Foundation/Foundation.h>
#include <math.h>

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
