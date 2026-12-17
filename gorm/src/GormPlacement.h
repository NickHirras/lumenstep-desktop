// SPDX-License-Identifier: GPL-2.0-or-later
// Geometry in the edited view's coordinates. Only new Library objects use
// these defaults. Existing frames, even in legacy documents, stay untouched.
#pragma once
#import <AppKit/AppKit.h>

#import "GormMetrics.h"

static inline NSSize GormControlSize(NSView *view) {
    NSSize size=[view frame].size;
    if ([view isKindOfClass:[NSButton class]] ||
        ([view isKindOfClass:[NSTextField class]] && [(NSTextField *)view isEditable]) ||
        [view isKindOfClass:[NSSlider class]] || [view isKindOfClass:[NSStepper class]] ||
        [view isKindOfClass:[NSColorWell class]]) {
        size.height=MAX(size.height,GormTarget);
        size.width=MAX(size.width,GormTarget);
        if ([view isKindOfClass:[NSButton class]] && [(NSButton *)view isBordered])
            size.width=MAX(size.width,2*GormTarget+2*GormGap);
    }
    return size;
}

typedef struct {
    CGFloat start, length, min, max, distance, line, result;
} GormAxis;

static inline void GormTryGuide(GormAxis *axis, CGFloat line, CGFloat offset) {
    CGFloat start=round(line-offset), distance=fabs(start-axis->start);
    if (start<axis->min || start+axis->length>axis->max || distance>=axis->distance) return;
    axis->distance=distance;
    axis->line=line;
    axis->result=start;
}

// Compare like edges and centres. Only offer an 8-point gap when the
// controls share a row or column. A distant label shouldn't catch the drag.
static inline void GormAlign(GormAxis *axis, CGFloat low, CGFloat high, BOOL adjacent) {
    GormTryGuide(axis,(low+high)/2,axis->length/2);
    // Centre neighbouring controls with slightly different heights.
    if (fabs(high-low-axis->length)>GormLift) {
        GormTryGuide(axis,low,0);
        GormTryGuide(axis,high,axis->length);
    }
    if (adjacent) {
        GormTryGuide(axis,low-GormGap,axis->length);
        GormTryGuide(axis,high+GormGap,0);
    }
}

static inline NSRect GormPlace(NSView *parent, NSSize size, NSPoint center, BOOL snap, NSPoint *guides) {
    NSRect b=[parent bounds];
    if (size.width>NSWidth(b) || size.height>NSHeight(b)) return NSZeroRect;
    CGFloat left=round(center.x-size.width/2), bottom=round(center.y-size.height/2);
    GormAxis x={left,size.width,NSMinX(b),NSMaxX(b),GormLift+1,NAN,MIN(MAX(left,NSMinX(b)),NSMaxX(b)-size.width)};
    GormAxis y={bottom,size.height,NSMinY(b),NSMaxY(b),GormLift+1,NAN,MIN(MAX(bottom,NSMinY(b)),NSMaxY(b)-size.height)};
    if (snap) {
        for (NSView *sibling in [parent subviews]) {
            NSRect r=[sibling frame];
            GormAlign(&x,NSMinX(r),NSMaxX(r),bottom<NSMaxY(r) && bottom+size.height>NSMinY(r));
            GormAlign(&y,NSMinY(r),NSMaxY(r),left<NSMaxX(r) && left+size.width>NSMinX(r));
        }
        GormAlign(&x,x.min+GormInset,x.max-GormInset,NO);
        GormAlign(&y,y.min+GormInset,y.max-GormInset,NO);
    }
    *guides=NSMakePoint(x.line,y.line);
    return NSMakeRect(x.result,y.result,size.width,size.height);
}

// Scan in reading order. Skip straight over occupied spans, including
// editor wrappers, and relax margins before giving up on a small window.
static inline NSRect GormFreeSpace(NSView *parent, NSSize size) {
    for (int inset=GormInset; inset>=0; inset-=GormGap) {
        NSRect b=NSInsetRect([parent bounds],inset,inset);
        for (CGFloat row=0; row+size.height<=NSHeight(b); row+=GormGap) {
            CGFloat y=[parent isFlipped] ? NSMinY(b)+row : NSMaxY(b)-size.height-row;
            NSRect candidate=NSMakeRect(NSMinX(b),y,size.width,size.height);
            while (NSMaxX(candidate)<=NSMaxX(b)) {
                CGFloat next=NSMinX(candidate);
                for (NSView *sibling in [parent subviews]) {
                    NSRect occupied=NSInsetRect([sibling frame],-GormGap,-GormGap);
                    if (NSIntersectsRect(occupied,candidate)) next=MAX(next,ceil(NSMaxX(occupied)));
                }
                if (next==NSMinX(candidate)) return candidate;
                candidate.origin.x=next;
            }
        }
    }
    return NSZeroRect;
}
