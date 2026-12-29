// SPDX-License-Identifier: GPL-2.0-or-later
#pragma once
#import <Foundation/Foundation.h>

NSString *LNConversionHint(NSString *kind);

// Pass LNInkIDs and the visible, corrected reading. No search metadata is
// copied. Preview the additions with -sizedAdditions: and commit the same
// objects together with the existing ones after rechecking the revision.
NSArray *LNConvertInk(NSDictionary *note, NSArray *ids, NSString *kind, NSString *reading, NSString **error);
