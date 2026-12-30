// SPDX-License-Identifier: GPL-2.0-or-later
#include "NativeTabletGesture.h"
#include <assert.h>

static TabletAction finish(TabletSwipe *swipe, double x, double y, double time)
{
    return tabletSwipeEnd(swipe, x, y, time, 8, 44, 1.6);
}

int main(void)
{
    TabletSwipe swipe;
    tabletSwipeBegin(&swipe, 44, 4, 1);
    assert(finish(&swipe, 100, 9, 1.1) == TabletPrevious);

    tabletSwipeBegin(&swipe, 44, 4, 2);
    assert(finish(&swipe, -15, 12, 2.1) == TabletNext);

    tabletSwipeBegin(&swipe, 44, 4, 3);
    assert(finish(&swipe, 47, 60, 3.2) == TabletHome);

    tabletSwipeBegin(&swipe, 44, 4, 4);
    tabletSwipeMove(&swipe, 44, 60, 4.12, 8);
    assert(finish(&swipe, 45, 62, 4.4) == TabletOverview);

    tabletSwipeBegin(&swipe, 44, 4, 5);
    assert(finish(&swipe, 45, 6, 5.1) == TabletOverview);

    tabletSwipeBegin(&swipe, 44, 4, 6);
    assert(finish(&swipe, 102, 62, 6.1) == TabletNone);

    tabletSwipeBegin(&swipe, 44, 4, 7);
    assert(finish(&swipe, 44, -52, 7.1) == TabletNone);

    tabletSwipeBegin(&swipe, 44, 4, 8);
    tabletSwipeMove(&swipe, 44, 55, 8.12, 8);
    assert(finish(&swipe, 44, 5, 8.5) == TabletNone);

    tabletSwipeBegin(&swipe, 44, 4, 9);
    tabletSwipeMove(&swipe, 44, 55, 9.12, 8);
    assert(finish(&swipe, 44, 65, 9.5) == TabletHome);
}
