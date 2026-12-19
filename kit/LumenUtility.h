// SPDX-License-Identifier: LGPL-2.1-or-later
#pragma once
#import <AppKit/AppKit.h>

// Common scroll routing and restoration without prescribing document lifetime.
@interface LMWindow : NSWindow {
    NSScrollView *scrollPane; // Non-owning. Cleared on detach or document replacement.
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
