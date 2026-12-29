// SPDX-License-Identifier: GPL-2.0-or-later
#pragma once
#import <Foundation/Foundation.h>

#define LNBundleExtension @"lumenbook"
enum { LNBundleBytes = 64 * 1024 * 1024, LNBundleNotes = 128 };

// Immutable job snapshot: title, notes and (only for a collection) collection.
// The wire format is a single UTF-8 JSON document. No paths or external assets.
NSData *LNBundleExport(NSDictionary *snapshot, NSError **error);
// Returns new, private notes suitable for one undoable library edit.
NSArray *LNBundleCopies(NSData *data);
