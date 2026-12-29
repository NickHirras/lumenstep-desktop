// SPDX-License-Identifier: GPL-2.0-or-later
#pragma once
#import <Foundation/Foundation.h>

BOOL LNAgentAction(NSString *action);

// Pass the live current note and its selection for selection/render. Other
// requests name a shared note, or nil for a new private wireframe/table.
// Mutation results are internal review data, never replies to send to peers.
// The owner rechecks the grant and revision at acceptance. Render uses
// only projected geometry and labels, never pixels from the canvas.
NSDictionary *LNAgentRequest(NSDictionary *request, NSDictionary *note, NSArray *selectedIDs);
