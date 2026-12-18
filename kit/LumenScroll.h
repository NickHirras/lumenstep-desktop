// SPDX-License-Identifier: LGPL-2.1-or-later
#pragma once
#import <AppKit/AppKit.h>

// Import LumenScroll.inc once, in the same implementation file as any
// LumenForm.inc, LumenReader.inc or LumenViewport.h used by the app.
@interface LMScrollView : NSScrollView {
    CGFloat scrollTextScale;
    NSPoint remainder, lastOrigin;
}
- (void)setScrollTextScale:(CGFloat)scale;
- (void)resetScroll;
@end

// Optional Wayland event extension. Ordinary NSEvents stay with AppKit.
@interface NSEvent (LMScrollInput)
- (BOOL)lumenIsMouseWheel;
- (BOOL)lumenIsMomentum;
- (NSUInteger)lumenScrollSource;
- (double)lumenDetentsX;
- (double)lumenDetentsY;
- (double)lumenSurfaceDeltaX;
- (double)lumenSurfaceDeltaY;
@end

// Only a window which can filter synthesized events may opt in.
@interface NSWindow (LMScrollDestination)
- (void)lumenTrackScroll:(NSScrollView *)pane at:(NSPoint)point;
- (void)lumenForgetScroll:(NSScrollView *)pane;
@end
