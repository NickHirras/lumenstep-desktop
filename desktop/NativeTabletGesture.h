// SPDX-License-Identifier: GPL-2.0-or-later
#ifndef NATIVE_TABLET_GESTURE_H
#define NATIVE_TABLET_GESTURE_H

#include <math.h>
#include <stdbool.h>
#include "../kit/LumenTokens.h"

typedef enum {
    TabletNone, TabletPrevious, TabletNext, TabletHome, TabletOverview, TabletWindows
} TabletAction;

typedef struct {
    double x, y, peak, restX, restY, restTime;
    TabletAction direction;
    bool moved, resting, cancelled;
} TabletSwipe;

static inline void tabletSwipeBegin(TabletSwipe *swipe, double x, double y)
{
    *swipe = (TabletSwipe){.x = x, .y = y};
}

static inline TabletAction tabletSwipeMove(TabletSwipe *swipe, double x, double y, double time,
                                           double slop, double distance, double dominance)
{
    if (swipe->cancelled) return TabletNone;
    double dx = x - swipe->x, dy = y - swipe->y;
    if (hypot(dx, dy) > slop) swipe->moved = true;

    // Once a direction qualifies, pulling back cancels the whole stroke.
    // Compare with the furthest point so even a slow reversal counts.
    TabletAction action = TabletNone;
    if (dy >= distance && dy >= fabs(dx) * dominance)
        action = TabletHome;
    else if (fabs(dx) >= distance && fabs(dx) >= fabs(dy) * dominance)
        action = dx > 0 ? TabletPrevious : TabletNext;
    if (!swipe->direction) swipe->direction = action;
    if (!swipe->direction) return TabletNone;
    double travel = swipe->direction == TabletHome ? dy :
                    swipe->direction == TabletPrevious ? dx : -dx;
    if (travel < swipe->peak - slop) {
        swipe->cancelled = true;
        swipe->resting = false;
        return TabletNone;
    }
    swipe->peak = fmax(swipe->peak, travel);

    // Only count a pause after qualifying as an upward swipe. Allow the
    // finger to drift within the shared slop, measured from a fixed point.
    if (action != swipe->direction) action = TabletNone;
    if (action != TabletHome) {
        swipe->resting = false;
    } else if (!swipe->resting || hypot(x - swipe->restX, y - swipe->restY) > slop) {
        swipe->resting = true;
        swipe->restX = x;
        swipe->restY = y;
        swipe->restTime = time;
    }
    return action;
}

static inline TabletAction tabletSwipeUpdate(TabletSwipe *swipe, double x, double y, double time,
                                          double slop, double distance, double dominance)
{
    TabletAction action = tabletSwipeMove(swipe, x, y, time, slop, distance, dominance);
    if (!swipe->moved || (swipe->resting && time - swipe->restTime >= LMNavigationOverviewHoldMs / 1000))
        return TabletOverview;
    return action;
}

#endif
