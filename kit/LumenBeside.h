// SPDX-License-Identifier: LGPL-2.1-or-later
#pragma once
#import <AppKit/NSWindow.h>

/* Call on the main thread when invoking Open Beside. Pass the prospective
 * window's minSize, including its frame. A probe reserves no space. */
BOOL LMCanOpenBeside(NSWindow *source, NSSize targetMinimum);

/* Call immediately after makeKeyAndOrderFront: on the new independent window.
 * NO leaves placement unchanged. For a tab fallback, retire the new window. */
BOOL LMPlaceBeside(NSWindow *source, NSWindow *target, BOOL rightToLeft);
