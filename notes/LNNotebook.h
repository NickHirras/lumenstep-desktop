// SPDX-License-Identifier: GPL-2.0-or-later
#pragma once
#import <AppKit/AppKit.h>

// Turn an already decoded document into a private, independent notebook.
NSDictionary *LNDocumentNote(NSDictionary *imported);
NSArray *LNToggleBookmark(NSArray *library, NSString *key, NSUInteger page);
NSUInteger LNNextBookmark(NSDictionary *note, NSUInteger page);
NSDictionary *LNRegionCard(NSDictionary *source, NSRect crop, NSDictionary *destination);
NSArray *LNMeasureLine(NSArray *library, NSString *key, NSArray *ids);
