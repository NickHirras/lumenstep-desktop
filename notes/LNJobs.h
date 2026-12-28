// SPDX-License-Identifier: GPL-2.0-or-later
#pragma once
#import <AppKit/AppKit.h>

// Call on the main thread with an immutable revision. For Assistant, include
// only the selected objects. The owner receives -jobMessage: on the main thread.
void LNShareSelection(NSDictionary *note, BOOL wireframe, id owner);
void LNExportNote(NSDictionary *note, NSString *format, NSWindow *window, id owner);
