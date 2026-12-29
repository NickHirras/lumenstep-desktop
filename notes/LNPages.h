// SPDX-License-Identifier: GPL-2.0-or-later
#pragma once
#import "LNGeometry.h"

// Coordinates are part of the stored note. Letter at 72 points/inch with a
// half-inch writing margin. Changing locale or rotating never moves the ink.
enum { LNPageWidth = 612, LNPageHeight = 792, LNPageMargin = 36,
       LNPageStride = LNPageHeight + LMSpace6 };

static inline BOOL LNNotebook(NSString *paper) {
    return [paper hasPrefix:@"notebook:"];
}

// Public page numbers start at one. These rectangles are in document space.
static inline NSRect LNPageRect(NSUInteger page) {
    return NSMakeRect(0, (page ? page-1 : 0)*(CGFloat)LNPageStride, LNPageWidth, LNPageHeight);
}
static inline NSRect LNPageContentRect(NSUInteger page) {
    return NSInsetRect(LNPageRect(page),LNPageMargin,LNPageMargin);
}
static inline NSUInteger LNPageAtY(CGFloat y) {
    if (!isfinite(y) || y<=0) return 1;
    // In the gutter, choose whichever sheet is closer.
    return 1+(NSUInteger)floor((MIN(y,(CGFloat)NSIntegerMax)+LMSpace6/2.)/LNPageStride);
}
// Store explicit blank pages on the note. Ink beyond the last one extends
// the notebook automatically, without adding an undo operation per page.
static inline NSUInteger LNPageCount(NSArray *objects, NSUInteger minimum) {
    NSUInteger count = MAX((NSUInteger)1,minimum);
    for (NSDictionary *o in objects) count = MAX(count,LNPageAtY(NSMaxY(LNFrame(o))));
    return count;
}

// Only drawing needs this entry point. Imports and exports use the inline
// geometry above without a view or a live AppKit application.
void LNDrawNotebook(NSString *paper, NSRect region, CGFloat zoom, NSUInteger pages);
