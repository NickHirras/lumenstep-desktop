// SPDX-License-Identifier: LGPL-2.1-or-later
#pragma once
#import <AppKit/AppKit.h>
#import <GNUstepGUI/GSDisplayServer.h>

@interface GSDisplayServer (LMToplevelState)
- (void)toggleMaximizeToplevel:(int)number;
- (BOOL)isToplevelMaximized:(int)number;
- (void)setToplevel:(int)number fullScreen:(BOOL)flag;
- (BOOL)isToplevelFullScreen:(int)number;
- (BOOL)setToplevel:(int)number inhibitsShortcuts:(BOOL)flag;
@end

// The compositor owns this state. Screen frames use output pixels, so on a
// scaled display they cannot be compared with a window's logical width.
static inline BOOL LMWindowIsMaximized(NSWindow *window) {
    GSDisplayServer *server = GSCurrentServer();
    if ([server respondsToSelector:@selector(isToplevelMaximized:)])
        return [server isToplevelMaximized:(int)[window windowNumber]];
    return [window screen] && NSWidth([window frame]) >= NSWidth([[window screen] frame]) - 2;
}

// Full screen is a compositor request, independent of maximize. Relayout
// on LumenToplevelStateDidChange, including when the shell changed it.
static inline BOOL LMWindowSupportsFullScreen(void) {
    return [GSCurrentServer() respondsToSelector:@selector(setToplevel:fullScreen:)];
}
static inline BOOL LMWindowIsFullScreen(NSWindow *window) {
    GSDisplayServer *server = GSCurrentServer();
    return [server respondsToSelector:@selector(isToplevelFullScreen:)] &&
        [server isToplevelFullScreen:(int)[window windowNumber]];
}
static inline void LMWindowSetFullScreen(NSWindow *window, BOOL flag) {
    if (LMWindowSupportsFullScreen())
        [GSCurrentServer() setToplevel:(int)[window windowNumber] fullScreen:flag];
}
static inline BOOL LMWindowSetInhibitsShortcuts(NSWindow *window, BOOL flag) {
    GSDisplayServer *server = GSCurrentServer();
    return window && [server respondsToSelector:@selector(setToplevel:inhibitsShortcuts:)] &&
        [server setToplevel:(int)[window windowNumber] inhibitsShortcuts:flag];
}

// Common scroll routing and restoration without prescribing document lifetime.
@interface LMWindow : NSWindow {
    NSView *scrollPane; // Non-owning. Cleared on detach or document replacement.
    NSPoint scrollLocation;
    NSSize restoredSize;
}
- (BOOL)lumenAcceptsScrollMomentum;
// Set a content minimum first. Restore once before ordering front. Placement
// belongs to the compositor, so a checkpoint stores no screen coordinates.
- (void)restoreUtilityGeometry:(NSDictionary *)state;
- (NSDictionary *)utilityGeometry;
@end

// Register independent, session-owned windows when they appear. Closing an
// app's window flushes workspace and draft checkpoints silently without a
// save/discard modal; reserve blocking review sheets for explicit dirty-tab
// retirement or failed recovery writes.
@interface LMDocumentWindow : LMWindow
@end

// Only for non-document utilities with no windowless work.
@interface LMUtilityWindow : LMDocumentWindow
@end
