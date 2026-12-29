// SPDX-License-Identifier: GPL-2.0-or-later
#pragma once
#import <Foundation/Foundation.h>

// Validate the request and decode any picture on the control worker.
BOOL LNValidCapture(NSDictionary *request);
NSDictionary *LNInboxCapture(NSDictionary *validated);
NSString *LNCaptureDestination(NSString *uri);
