// SPDX-License-Identifier: GPL-2.0-or-later
#include "NativeTabletGesture.h"
#include <assert.h>

static TabletAction finish(TabletSwipe *swipe, double x, double y, double time)
{
    return tabletSwipeUpdate(swipe, x, y, time, 8, 44, 1.6);
}

int main(void)
{
    TabletSwipe swipe;
    tabletSwipeBegin(&swipe, 44, 4);
    assert(finish(&swipe, 100, 9, 1.1) == TabletPrevious);

    tabletSwipeBegin(&swipe, 44, 4);
    assert(finish(&swipe, -15, 12, 2.1) == TabletNext);

    tabletSwipeBegin(&swipe, 44, 4);
    assert(finish(&swipe, 47, 60, 3.2) == TabletHome);

    tabletSwipeBegin(&swipe, 44, 4);
    tabletSwipeMove(&swipe, 44, 60, 4.12, 8, 44, 1.6);
    assert(finish(&swipe, 45, 62, 4.4) == TabletOverview);

    tabletSwipeBegin(&swipe, 44, 4);
    assert(finish(&swipe, 45, 6, 5.1) == TabletOverview);

    tabletSwipeBegin(&swipe, 44, 4);
    assert(finish(&swipe, 102, 62, 6.1) == TabletNone);

    tabletSwipeBegin(&swipe, 44, 4);
    assert(finish(&swipe, 44, -52, 7.1) == TabletNone);

    tabletSwipeBegin(&swipe, 44, 4);
    tabletSwipeMove(&swipe, 44, 55, 8.12, 8, 44, 1.6);
    assert(finish(&swipe, 44, 5, 8.5) == TabletNone);

    tabletSwipeBegin(&swipe, 44, 4);
    tabletSwipeMove(&swipe, 44, 55, 9.12, 8, 44, 1.6);
    assert(finish(&swipe, 44, 65, 9.5) == TabletHome);

    // Still after crossing the threshold, even with no final motion.
    tabletSwipeBegin(&swipe, 44, 4);
    tabletSwipeMove(&swipe, 44, 60, 10, 8, 44, 1.6);
    assert(finish(&swipe, 44, 60, 10.25) == TabletOverview);

    // Small unsteady movement just before release is part of the pause.
    tabletSwipeBegin(&swipe, 44, 4);
    tabletSwipeMove(&swipe, 44, 60, 11, 8, 44, 1.6);
    tabletSwipeMove(&swipe, 50, 60, 11.28, 8, 44, 1.6);
    assert(finish(&swipe, 50, 60, 11.30) == TabletOverview);

    // Pausing below the threshold does not count towards Overview.
    tabletSwipeBegin(&swipe, 44, 4);
    tabletSwipeMove(&swipe, 44, 46, 12, 8, 44, 1.6);
    assert(finish(&swipe, 44, 49, 12.4) == TabletHome);

    // A held swipe that retreats slowly cancels, even above the threshold.
    tabletSwipeBegin(&swipe, 44, 4);
    tabletSwipeMove(&swipe, 44, 120, 13, 8, 44, 1.6);
    tabletSwipeMove(&swipe, 44, 114, 13.4, 8, 44, 1.6);
    tabletSwipeMove(&swipe, 44, 110, 13.5, 8, 44, 1.6);
    assert(finish(&swipe, 44, 120, 14) == TabletNone);

    // A small drift back still counts as a pause.
    tabletSwipeBegin(&swipe, 44, 4);
    tabletSwipeMove(&swipe, 44, 120, 15, 8, 44, 1.6);
    assert(finish(&swipe, 44, 112, 15.3) == TabletOverview);

    // Reversing through the origin must not switch in the other direction.
    tabletSwipeBegin(&swipe, 44, 4);
    tabletSwipeMove(&swipe, -20, 4, 16, 8, 44, 1.6);
    assert(finish(&swipe, 120, 4, 16.2) == TabletNone);
}
