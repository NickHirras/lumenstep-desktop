// SPDX-License-Identifier: GPL-2.0-or-later
#pragma once
#import <Foundation/Foundation.h>

// Keys only address other objects in this request. A note owns the real IDs.
BOOL LNDiagramKey(id key);
BOOL LNDiagramLabel(id value, NSUInteger limit);
NSArray *LNLayoutDiagram(NSArray *nodes, NSArray *edges);
