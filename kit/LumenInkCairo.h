// SPDX-License-Identifier: LGPL-2.1-or-later
#pragma once
#import "LumenInk.h"
#include <cairo.h>

// Append the same vector outline used by AppKit. The caller owns color,
// transform and whether the path is filled, stroked or clipped.
static inline void LMInkAppendPath(cairo_t *cr, NSBezierPath *path) {
    for (NSInteger index = 0; index < [path elementCount]; index++) {
        NSPoint p[3];
        switch ([path elementAtIndex:index associatedPoints:p]) {
            case NSMoveToBezierPathElement: cairo_move_to(cr, p[0].x, p[0].y); break;
            case NSLineToBezierPathElement: cairo_line_to(cr, p[0].x, p[0].y); break;
            case NSCurveToBezierPathElement:
                cairo_curve_to(cr, p[0].x, p[0].y, p[1].x, p[1].y, p[2].x, p[2].y);
                break;
            case NSClosePathBezierPathElement: cairo_close_path(cr); break;
        }
    }
}
