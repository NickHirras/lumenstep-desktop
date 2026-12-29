// SPDX-License-Identifier: GPL-2.0-or-later
#pragma once
#import <Foundation/Foundation.h>
#include <sqlite3.h>

// Run only on the writer, before replacing any of the old object rows.
// The transaction belongs to LNStore. No milestone may outlive a failed save.
BOOL LNHistoryPreserve(sqlite3 *db, NSArray *previous, NSArray *next);

// Worker-only. Name and clear check the durable note revision under the write
// lock. Clearing also compares the complete ordered list the person reviewed.
BOOL LNHistoryName(NSString *path, NSDictionary *note, NSString *name);
BOOL LNHistoryClear(NSString *path, NSDictionary *note, NSArray *entries);
NSArray *LNHistoryList(NSString *path, NSString *key);
NSDictionary *LNHistoryRead(NSString *path, NSString *key, NSNumber *version);
NSDictionary *LNHistoryPrivateCopy(NSDictionary *snapshot);
