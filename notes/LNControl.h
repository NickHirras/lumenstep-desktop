// SPDX-License-Identifier: GPL-2.0-or-later
#pragma once
#import <Foundation/Foundation.h>

enum { LNRequestLimit=24*1024*1024, LNCommandLimit=2*1024*1024 };

// Call on the main thread before creating NSApplication. The owner retains
// target until Stop and calls -handleRequest: only after launch, on main.
// Return an immutable snapshot. The worker serializes it off the main thread.
// Return 1 for the owner, 0 for another instance, -1 on error or screen lock.
int LNControlStart(id target);
void LNControlStop(void);

// Synchronous, for the command line or a second launch only. Both dictionaries
// are JSON. A missing reply does not guarantee the request was never handled.
NSDictionary *LNControlSend(NSDictionary *request);
