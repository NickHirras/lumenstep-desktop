// SPDX-License-Identifier: LGPL-2.1-or-later
#pragma once
#import "LumenTokens.h"
#import <AppKit/AppKit.h>
#include <math.h>

// Use the same logical frame for drawing, pointer targets and accessibility.
// Both arguments are in the parent's coordinates, including a nonzero origin.
static inline NSRect LMLogicalRect(NSRect bounds, NSRect frame, BOOL rtl) {
    if (rtl) frame.origin.x = NSMinX(bounds) + NSMaxX(bounds) - NSMaxX(frame);
    return frame;
}

// Row-major slots. Round the boundaries, never accumulate rounded widths.
static inline NSRect LMGridCell(NSRect area, NSUInteger columns, NSUInteger rows,
                                NSUInteger index, CGFloat gap) {
    if (!columns || index / columns >= rows || gap < 0) return NSZeroRect;
    CGFloat dx = (NSWidth(area)+gap)/columns, dy = (NSHeight(area)+gap)/rows;
    if (dx <= gap || dy <= gap) return NSZeroRect;
    NSUInteger col = index % columns, row = index / columns;
    CGFloat x = round(col*dx), y = round(row*dy);
    return NSMakeRect(NSMinX(area)+x, NSMinY(area)+y,
                      round((col+1)*dx)-x-gap, round((row+1)*dy)-y-gap);
}

// Keep a utility's work area and trailing pane in the same coordinate system.
// progress is the dock's current exposure, from 0 (hidden) to 1 (visible).
typedef struct {
    NSRect work, pane;
    BOOL compact;
} LMUtilityLayout;

static inline BOOL LMUtilityCanDock(CGFloat width) {
    return width >= LMLayoutCompactMin + LMLayoutListMin;
}

static inline LMUtilityLayout LMUtilitySplitWithWidth(NSRect bounds, CGFloat expandedMinimum,
        BOOL prefersPane, CGFloat progress, CGFloat workMinimum, CGFloat scale, BOOL rtl, CGFloat preferredWidth) {
    CGFloat width = NSWidth(bounds);
    CGFloat pane = MIN(LMLayoutUtilityHistoryMax*scale, MAX(LMLayoutListMin*scale, preferredWidth > 0 ? preferredWidth : floor(width/4)));
    BOOL fits = width >= workMinimum + LMLayoutListMin*scale;
    if (fits) pane = MIN(width-workMinimum, pane);
    CGFloat work = width - (fits ? round(pane * MIN(1, MAX(0, progress))) : 0);
    // Losing a preferred pane must not briefly expand the controls on the way
    // down to compact width. A deliberately hidden pane frees the full width.
    BOOL compact = work < expandedMinimum || (!fits && prefersPane && expandedMinimum > workMinimum);
    return (LMUtilityLayout){
        NSMakeRect(rtl ? NSMaxX(bounds)-work : NSMinX(bounds), NSMinY(bounds), work, NSHeight(bounds)),
        NSMakeRect(rtl ? NSMaxX(bounds)-work-pane : NSMinX(bounds)+work, NSMinY(bounds), pane, NSHeight(bounds)),
        compact
    };
}

static inline LMUtilityLayout LMUtilitySplitForSize(NSRect bounds, CGFloat expandedMinimum,
        BOOL prefersPane, CGFloat progress, CGFloat workMinimum, CGFloat scale, BOOL rtl) {
    return LMUtilitySplitWithWidth(bounds,expandedMinimum,prefersPane,progress,workMinimum,scale,rtl,0);
}

static inline LMUtilityLayout LMUtilitySplit(NSRect bounds, CGFloat expandedMinimum,
                                            BOOL prefersPane, CGFloat progress) {
    return LMUtilitySplitForSize(bounds,expandedMinimum,prefersPane,progress,LMLayoutCompactMin,1,NO);
}

// The owner keeps the selected objects, compact page and preferred widths.
// Never persist a temporary collapse or a width clamped by a small window.
typedef enum { LMNavigation, LMList, LMDetail } LMPane;
typedef enum { LMInspectorHidden, LMInspectorDocked, LMInspectorOverlay, LMInspectorPage } LMInspectorMode;
typedef struct {
    NSRect navigation, list, detail, inspector;
    LMInspectorMode inspectorMode;
} LMLayout;

static inline CGFloat LMPageInset(CGFloat width) {
    return width < LMLayoutListMin + LMLayoutDetailMin ? LMLayoutCompactInset : LMLayoutPageInset;
}

static inline CGFloat LMPreferredWidth(CGFloat saved, CGFloat initial, CGFloat min, CGFloat max) {
    if (!isfinite(saved) || saved <= 0) return initial;
    return MIN(max, MAX(min, saved));
}

// NSZeroRect denotes a hidden pane. Dividers are inside the preceding pane.
// Pass measured minima for enlarged text. Zero selects the standard minimum.
typedef struct {
    BOOL hasNavigation, hasList, inspector, rtl;
    LMPane page;
    CGFloat navigationWidth, listWidth;
    CGFloat navigationMin, listMin, detailMin;
} LMColumnOptions;

static inline LMLayout LMColumns(NSRect bounds, LMColumnOptions options) {
    BOOL hasNavigation = options.hasNavigation, hasList = options.hasList;
    BOOL rtl = options.rtl;
    LMLayout result = {0};
    CGFloat width = NSWidth(bounds), height = NSHeight(bounds);
    CGFloat navMin = MAX(options.navigationMin, LMLayoutNavigationMin);
    CGFloat listMin = MAX(options.listMin, LMLayoutListMin);
    CGFloat detailMin = MAX(options.detailMin, LMLayoutDetailMin);
    CGFloat required = detailMin + (hasList ? listMin : 0) + (hasNavigation ? navMin : 0);
    if (options.inspector) {
        CGFloat extent = LMLayoutInspector;
        if (width < LMLayoutInspectorOverlayMin) {
            result.inspectorMode = LMInspectorPage;
            result.inspector = bounds;
            return result;
        }
        if (width >= required + extent) {
            result.inspectorMode = LMInspectorDocked;
            width -= extent;
        } else {
            result.inspectorMode = LMInspectorOverlay;
            extent = MIN(extent, width - LMLayoutCompactInset);
        }
        CGFloat x = rtl ? NSMinX(bounds) : NSMaxX(bounds) - extent;
        result.inspector = NSMakeRect(x, NSMinY(bounds), extent, height);
        if (rtl && result.inspectorMode == LMInspectorDocked) bounds.origin.x += extent;
    }

    CGFloat nav = 0, list = 0;
    if (hasList && width >= listMin + detailMin) {
        CGFloat preferred = LMPreferredWidth(options.listWidth, LMLayoutListInitial, LMLayoutListMin, LMLayoutListMax);
        list = MIN(MAX(listMin, preferred), width - detailMin);
    }
    if (hasNavigation && width >= required) {
        // Preserve detail first, shrinking navigation before the list.
        if (hasList) list = MIN(list, width - detailMin - navMin);
        CGFloat preferred = LMPreferredWidth(options.navigationWidth, LMLayoutNavigationInitial,
                                            LMLayoutNavigationMin, LMLayoutNavigationMax);
        nav = MIN(MAX(navMin, preferred), width - detailMin - list);
    }
    if (!nav && !list) {
        if (options.page == LMNavigation && hasNavigation) nav = width;
        if (options.page == LMList && hasList) list = width;
    }
    CGFloat detail = width - nav - list;
    CGFloat x = NSMinX(bounds), y = NSMinY(bounds);
    if (nav) result.navigation = NSMakeRect(x + (rtl ? width - nav : 0), y, nav, height);
    if (list) result.list = NSMakeRect(x + (rtl ? detail : nav), y, list, height);
    if (detail) result.detail = NSMakeRect(x + (rtl ? 0 : nav + list), y, detail, height);
    return result;
}

// Deliberate folds survive a resize. Temporary folds are computed from the
// available rectangle each time. Only the owner stores these preferences.
typedef struct {
    CGFloat navigationWidth, listWidth;
    BOOL navigationHidden, listHidden;
} LMPanePreferences;

static inline BOOL LMSinglePage(NSRect bounds, LMColumnOptions o, BOOL portraitPage) {
    CGFloat sidebar = o.hasList ? MAX(o.listMin,LMLayoutListMin) :
        o.hasNavigation ? MAX(o.navigationMin,LMLayoutNavigationMin) : 0;
    return (portraitPage && NSHeight(bounds)>NSWidth(bounds)) ||
           NSWidth(bounds)<sidebar+MAX(o.detailMin,LMLayoutDetailMin);
}

// Opt-in alternative for a two- or three-pane workspace. On a page stack
// all destinations are reachable, including a deliberately folded sidebar.
static inline LMLayout LMAdaptiveColumns(NSRect bounds, LMColumnOptions o,
                                         LMPanePreferences prefs, BOOL portraitPage) {
    if (LMSinglePage(bounds,o,portraitPage)) {
        o.detailMin = MAX(o.detailMin,NSWidth(bounds));
    } else {
        if (o.hasList && prefs.listHidden) o.hasNavigation = o.hasList = NO;
        if (prefs.navigationHidden) o.hasNavigation = NO;
    }
    if (prefs.navigationWidth>0) o.navigationWidth = prefs.navigationWidth;
    if (prefs.listWidth>0) o.listWidth = prefs.listWidth;
    return LMColumns(bounds,o);
}

// After reaching the minimum, pan the full-size contents behind the edge.
// Gradually increase resistance without a dead zone at the minimum.
static inline CGFloat LMPaneExposure(CGFloat wanted, CGFloat minimum) {
    CGFloat fraction=MAX(0,MIN(1,wanted/MAX(1,minimum)));
    return fraction + fraction*(1-fraction)*(1-fraction);
}

// Always start from the snapshot taken on press, including when reversing
// through the fold point. A cancelled drag delivers a zero final delta.
static inline LMPanePreferences LMResizePane(LMPanePreferences original, LMPane pane,
        CGFloat startWidth, CGFloat delta, CGFloat minimum, CGFloat maximum) {
    if (!delta || pane==LMDetail) return original;
    CGFloat wanted = startWidth+delta;
    BOOL folded = startWidth>0 ? wanted<minimum*LMLayoutPaneFoldPercent/100.0 : wanted<LMSizeTouchTarget;
    BOOL nav = pane==LMNavigation;
    if (nav) original.navigationHidden=folded; else original.listHidden=folded;
    if (!folded && (startWidth>0 || wanted>=minimum)) {
        CGFloat width = MIN(MAX(minimum,maximum),MAX(minimum,round(wanted)));
        if (nav) original.navigationWidth=width; else original.listWidth=width;
    }
    return original;
}

// Limit the content after reserving margins. The initial window size is
// independent of this measure.
static inline CGFloat LMFormWidth(CGFloat available, CGFloat inset) {
    return MAX(1, MIN(available - 2 * inset, LMLayoutSettingsFormMax));
}

// Pass stable, representative text in the reader's language and effective font.
// Column widths for a text table. Columns keep their natural width when they
// fit. Otherwise each gets its longest word and they share what is left. When
// even the words do not fit, short columns keep theirs and the others give way.
static inline void LMTableColumnWidths(const CGFloat *natural, const CGFloat *minimum, NSUInteger columns,
                                       CGFloat width, CGFloat *widths) {
    CGFloat total = 0, least = 0;
    for (NSUInteger c = 0; c < columns; c++) {
        total += natural[c];
        least += minimum[c];
        widths[c] = 0;
    }
    if (total <= width || least < width) {
        for (NSUInteger c = 0; c < columns; c++)
            widths[c] = total <= width ? natural[c]
                : floor(minimum[c] + (natural[c] - minimum[c]) * (width - least) / (total - least));
        return;
    }
    NSUInteger open = columns;
    for (BOOL settled = NO; open && !settled;) {
        settled = YES;
        for (NSUInteger c = 0; c < columns; c++) {
            if (widths[c] || minimum[c] > width / open) continue;
            widths[c] = minimum[c];
            width -= minimum[c];
            settled = NO;
            if (!--open) break;
        }
    }
    for (NSUInteger c = 0; c < columns; c++)
        if (!widths[c]) widths[c] = floor(width / open);
}
static inline CGFloat LMReadingWidth(CGFloat available, NSFont *font, NSString *sample) {
    if (![sample length]) return available;
    CGFloat mean = [font widthOfString:sample] / [sample length];
    return MIN(available, ceil(mean * LMLayoutReadingColumns));
}
