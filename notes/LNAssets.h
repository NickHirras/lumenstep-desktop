// SPDX-License-Identifier: GPL-2.0-or-later
#pragma once
#import <Foundation/Foundation.h>

enum { LNAssetNameLimit = 128 };
BOOL LNAssetNameValid(NSString *name);
NSArray *LNAssetsOfKind(NSArray *library, NSString *kind);

// Ordinary private notes, with an asset marker independent of the folder
// and name. Saving and using one each start a new set of object identities.
NSDictionary *LNSymbolNote(NSDictionary *source, NSArray *selection, NSString *name);
NSDictionary *LNTemplateNote(NSDictionary *source, NSUInteger page, NSString *name);
NSArray *LNSymbolPlacement(NSDictionary *symbol, NSDictionary *destination, NSRect viewport, NSUInteger page);
NSDictionary *LNNotebookFromTemplate(NSDictionary *stationery, NSString *name);
