// SPDX-License-Identifier: GPL-2.0-or-later
#ifndef NATIVE_TABLET_GESTURE_H
#define NATIVE_TABLET_GESTURE_H

#include <math.h>
#include <stdbool.h>
#include "../kit/LumenTokens.h"

typedef enum {
    TabletNone, TabletPrevious, TabletNext, TabletHome, TabletOverview
} TabletAction;

typedef struct {
    double x, y, restX, restY, restTime;
    bool moved, resting;
} TabletSwipe;

static inline void tabletSwipeBegin(TabletSwipe *swipe, double x, double y)
{
    *swipe = (TabletSwipe){.x = x, .y = y};
}

static inline bool tabletSwipeUpward(const TabletSwipe *swipe, double x, double y,
                                     double distance, double dominance)
{
    double dy = y - swipe->y;
    return dy >= distance && dy >= fabs(x - swipe->x) * dominance;
}

static inline void tabletSwipeMove(TabletSwipe *swipe, double x, double y, double time,
                                   double slop, double distance, double dominance)
{
    if (hypot(x - swipe->x, y - swipe->y) > slop) swipe->moved = true;

    // Only count a pause after qualifying as an upward swipe. Allow the
    // finger to drift within the shared slop, measured from a fixed point.
    if (!tabletSwipeUpward(swipe, x, y, distance, dominance)) {
        swipe->resting = false;
    } else if (!swipe->resting || hypot(x - swipe->restX, y - swipe->restY) > slop) {
        swipe->resting = true;
        swipe->restX = x;
        swipe->restY = y;
        swipe->restTime = time;
    }
}

static inline TabletAction tabletSwipeUpdate(TabletSwipe *swipe, double x, double y, double time,
                                          double slop, double distance, double dominance)
{
    tabletSwipeMove(swipe, x, y, time, slop, distance, dominance);
    double dx = x - swipe->x, dy = y - swipe->y;
    if (fabs(dx) >= distance && fabs(dx) >= fabs(dy) * dominance)
        return dx > 0 ? TabletPrevious : TabletNext;
    if (swipe->resting)
        return time - swipe->restTime >= LMNavigationOverviewHoldMs / 1000 ? TabletOverview : TabletHome;
    return swipe->moved ? TabletNone : TabletOverview;
}

#endif
