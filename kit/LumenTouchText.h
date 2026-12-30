// SPDX-License-Identifier: LGPL-2.1-or-later
#pragma once
#import <AppKit/AppKit.h>

// For a view that draws its own text. NSTextView and NSTextField participate
// automatically. All points and rectangles here are in the view's coordinates.
// Indices are insertion boundaries in the document's own units. Return a range
// at NSNotFound when there is neither a selection nor a local insertion point.
@interface NSView (LMTouchTextSource)
- (BOOL)lumenTouchTextEnabled;
- (BOOL)lumenTouchTextAt:(NSPoint)local; // optional, exclude links and controls
- (NSRange)lumenTouchTextRange;
- (NSRect)lumenTouchTextCaret:(NSUInteger)index;
- (NSUInteger)lumenTouchTextIndex:(NSPoint)local;
- (void)lumenTouchTextSelect:(NSRange)range;
- (void)lumenTouchTextTap:(NSPoint)local count:(NSInteger)count;
// A short line fragment. The offset into this string is always UTF-16.
// Return nil to suppress the lens on private content.
- (NSString *)lumenTouchTextSample:(NSUInteger)index caret:(NSUInteger *)offset;
- (void)lumenTouchTextScroll:(NSInteger)direction;
- (void)lumenTouchHighlight:(id)sender; // optional
@end

@interface NSWindow (LMTouchTextInput)
- (NSInteger)lumenTouchTextBegin:(NSPoint)point count:(NSInteger)count;
- (void)lumenTouchTextHold;
- (void)lumenTouchTextMove:(NSPoint)point;
- (void)lumenTouchTextEnd:(NSPoint)point cancel:(BOOL)cancel;
- (void)lumenTouchHeldAt:(NSPoint)point active:(BOOL)active;
@end
