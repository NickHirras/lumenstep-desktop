// SPDX-License-Identifier: LGPL-2.1-or-later
#pragma once
#import <Foundation/Foundation.h>

// A logical view is independent of the AppKit views used to render it.
// Offsets use NSString units. A selection excludes insertions at its edges.
// A caret follows an insertion at the same position.
static inline NSUInteger LMOffsetAfterEdit(NSUInteger offset, NSRange edit, NSUInteger length, BOOL trailing)
{
    if (offset < edit.location) return offset;
    if (offset > NSMaxRange(edit)) return offset - edit.length + length;
    return edit.location + ((trailing || (edit.length && offset == NSMaxRange(edit))) ? length : 0);
}
static inline NSRange LMSelectionAfterEdit(NSRange range, NSRange edit, NSUInteger length)
{
    if (range.location == NSNotFound) return range;
    NSUInteger start = LMOffsetAfterEdit(range.location, edit, length, YES);
    NSUInteger end = LMOffsetAfterEdit(NSMaxRange(range), edit, length, NO);
    return NSMakeRange(start, end > start ? end - start : 0);
}

@interface LMDocumentViewState : NSObject {
@public
    NSString *viewID, *windowID;
    NSDictionary *geometry;
    NSUInteger tabIndex, base, viewportAnchor;
    CGFloat viewportInset;
    BOOL selectedInWindow, anchored;
    NSRange selection;
    NSPoint scroll;
}
- (void)applyEdit:(NSRange)range replacementLength:(NSUInteger)length;
- (void)placeInWindow:(NSString *)identifier index:(NSUInteger)index
             selected:(BOOL)selected geometry:(NSDictionary *)frame;
- (NSDictionary *)viewState;
- (void)restoreViewState:(NSDictionary *)state length:(NSUInteger)length;
@end
