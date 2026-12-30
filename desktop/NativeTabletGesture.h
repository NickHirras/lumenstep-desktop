// SPDX-License-Identifier: GPL-2.0-or-later
#ifndef NATIVE_TABLET_GESTURE_H
#define NATIVE_TABLET_GESTURE_H

#include <math.h>
#include <stdbool.h>

typedef enum {
    TabletNone, TabletPrevious, TabletNext, TabletHome, TabletOverview
} TabletAction;

typedef struct {
    double x, y, restX, restY, restTime;
    bool moved;
} TabletSwipe;

static inline void tabletSwipeBegin(TabletSwipe *swipe, double x, double y, double time)
{
    *swipe = (TabletSwipe){.x = x, .y = y, .restX = x, .restY = y, .restTime = time};
}

static inline void tabletSwipeMove(TabletSwipe *swipe, double x, double y, double time, double slop)
{
    if (hypot(x - swipe->x, y - swipe->y) > slop) swipe->moved = true;
    if (hypot(x - swipe->restX, y - swipe->restY) > slop / 2) {
        swipe->restX = x;
        swipe->restY = y;
        swipe->restTime = time;
    }
}

static inline TabletAction tabletSwipeEnd(TabletSwipe *swipe, double x, double y, double time,
                                          double slop, double distance, double dominance)
{
    tabletSwipeMove(swipe, x, y, time, slop);
    double dx = x - swipe->x, dy = y - swipe->y;
    if (fabs(dx) >= distance && fabs(dx) >= fabs(dy) * dominance)
        return dx > 0 ? TabletPrevious : TabletNext;
    if (dy >= distance && dy >= fabs(dx) * dominance)
        return time - swipe->restTime >= 0.25 ? TabletOverview : TabletHome;
    return swipe->moved ? TabletNone : TabletOverview;
}

#endif
