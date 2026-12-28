// SPDX-License-Identifier: LGPL-2.1-or-later
#pragma once
#import <AppKit/AppKit.h>
#import <GNUstepGUI/GSDisplayServer.h>
#include <stdlib.h>

// A moving picture, shown by the compositor.
//
// A player that draws each frame in drawRect: has the frame scaled by Cairo,
// compared and copied with the rest of its window, then uploaded and drawn
// again by the compositor, for every frame of the film. LMPictureShow gives
// the frame to the compositor as the decoder made it. The compositor scales
// it, on the graphics card where there is one, on a surface under the window,
// and the window is not redrawn for a frame at all (wayland/Pictures.inc).
//
// In drawRect:, fit the picture and ask:
//
//     if (LMPictureShow(self, fitted, pixels, width, height, bytesPerRow, serial))
//         LMPictureClear(self, fitted);       // the picture shows through here
//     else
//         ...draw the frame as before...
//     ...captions and controls over it, as before...
//
// When the next frame arrives and nothing else has changed, call
// LMPictureShow again from where it arrives and do not mark the view for
// display. Redraw the view when its place, its captions or its state change.
// Call LMPictureHide when there is no picture or the view leaves the window.
//
// The pixels are rows from the top of blue, green, red and one byte that is
// not read: GStreamer's BGRx. The serial names the frame, and one that is
// already shown is not sent twice, so asking again while drawing costs
// nothing. Call from the main thread.
//
// It answers NO where the display cannot do this, and for a picture that
// would reach a rounded corner of its window: the compositor rounds the
// window and not what is under it. Keep the drawing for those. A window has
// one picture.

@interface GSDisplayServer (LMPicture)
- (BOOL)lumenShowPicture:(const void *)pixels
                    size:(NSSize)size
             bytesPerRow:(int)bytesPerRow
                  serial:(unsigned long long)serial
                      in:(NSRect)rect
               clippedTo:(NSRect)clip
                ofWindow:(int)window;
- (void)lumenHidePictureOfWindow:(int)window;
@end

// LUMEN_PICTURE_DRAWN=1 keeps every picture in its window, to compare the two.
static inline BOOL LMPictureShow(NSView *view, NSRect rect, const void *pixels, int width, int height,
                                 int bytesPerRow, unsigned long long serial) {
    static int drawn = -1;
    if (drawn < 0) drawn = getenv("LUMEN_PICTURE_DRAWN") != NULL;
    GSDisplayServer *server = GSCurrentServer();
    NSInteger number = [[view window] windowNumber];
    if (drawn || number <= 0 || !pixels || [view isHiddenOrHasHiddenAncestor] ||
        ![server respondsToSelector:@selector(lumenShowPicture:size:bytesPerRow:serial:in:clippedTo:ofWindow:)]) {
        return NO;
    }
    return [server lumenShowPicture:pixels
                               size:NSMakeSize(width, height)
                        bytesPerRow:bytesPerRow
                             serial:serial
                                 in:[view convertRect:rect toView:nil]
                          clippedTo:[view convertRect:[view visibleRect] toView:nil]
                           ofWindow:(int)number];
}

// Leave the window clear where the compositor shows the picture.
static inline void LMPictureClear(NSView *view, NSRect rect) {
    NSRectFillUsingOperation(NSIntersectionRect(rect, [view visibleRect]), NSCompositeClear);
}

static inline void LMPictureHide(NSWindow *window) {
    GSDisplayServer *server = GSCurrentServer();
    if ([window windowNumber] > 0 && [server respondsToSelector:@selector(lumenHidePictureOfWindow:)]) {
        [server lumenHidePictureOfWindow:(int)[window windowNumber]];
    }
}
