// SPDX-License-Identifier: LGPL-2.1-or-later
#pragma once
#import <AppKit/AppKit.h>

// Only for non-document utilities with no windowless work. Use the normal
// window delegate's windowShouldClose: for any owner-specific decisions.
@interface LMUtilityWindow : NSWindow {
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
