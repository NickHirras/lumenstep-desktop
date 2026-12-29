// SPDX-License-Identifier: GPL-2.0-or-later
#pragma once
#import <Foundation/Foundation.h>

// A card owns its frame, never a copy of the source or its permissions.
// Empty ids means a page link. Excerpts only follow the original objects.
NSDictionary *LNReferenceCard(NSDictionary *source, NSArray *ids, NSDictionary *destination);
NSDictionary *LNReferencePreview(NSDictionary *card, NSDictionary *source);
