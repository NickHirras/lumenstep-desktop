// SPDX-License-Identifier: LGPL-2.1-or-later
#pragma once
#import <AppKit/AppKit.h>

// Only for non-document utilities with no windowless work. Use the normal
// window delegate's windowShouldClose: for any owner-specific decisions.
@interface LMUtilityWindow : NSWindow {
    NSScrollView *scrollPane; // Non-owning. Cleared on detach or document replacement.
    NSPoint scrollLocation;
}
- (BOOL)lumenAcceptsScrollMomentum;
@end
