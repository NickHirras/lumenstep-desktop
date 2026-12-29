// SPDX-License-Identifier: GPL-2.0-or-later
#pragma once
#import <Foundation/Foundation.h>

// Bind after a library edit, or with previous=nil on load. The local index
// lives in the manifest, never in a canvas object, export or agent response.
NSArray *LNBindLinks(NSArray *next, NSArray *previous);

// Every valid [[label]] in reading order. Ranges include both brackets.
NSArray *LNWikiRanges(NSString *text);
// Unique trimmed labels in reading order, without brackets. A binding may
// outlive its target's move to Trash. Check visibility before following it.
NSArray *LNWikiLabels(NSString *text);
NSString *LNWikiTarget(NSDictionary *note, NSString *objectID, NSString *label);

// For the local connections view. Outgoing, incoming and related rows have
// id, title, kind, reason and optionally ids to reveal at the destination.
// The unresolved array holds only labels the author wrote on this page.
NSDictionary *LNConnections(NSArray *library, NSString *noteID);
