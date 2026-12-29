// SPDX-License-Identifier: GPL-2.0-or-later
#pragma once
#import <Foundation/Foundation.h>

// Revisions are immutable. Each linked note is an ordered subset of the
// original's objects. Same ID always means the same object in every view.
NSString *LNID(void);
NSDictionary *LNBlank(NSString *title, NSArray *collections);
NSDictionary *LNFind(NSArray *library, NSString *key);
NSArray *LNVisible(NSArray *library);
NSArray *LNEdit(NSArray *library, NSString *key, NSArray *objects);
NSArray *LNChange(NSArray *library, NSString *key, NSString *field, id value);
NSArray *LNKeep(NSArray *library, NSString *key, NSArray *selection);
NSArray *LNReissue(NSArray *snapshot, NSArray *live);
NSDictionary *LNRead(NSArray *library, NSDictionary *request);
NSArray *LNSharedObjects(NSArray *objects);
NSArray *LNAdditions(NSDictionary *request);
NSArray *LNLinkedAdditions(NSArray *entries, NSDictionary *existingByID);
NSDictionary *LNPatchedObject(NSDictionary *old, NSDictionary *update);
NSDictionary *LNError(NSString *message);
BOOL LNLocked(void);

NSString *LNPath(void);
NSArray *LNLoad(NSString *path);
@interface LNWriter : NSObject {
    NSCondition *gate;
    NSString *path;
    NSArray *saved, *pending;
    BOOL writing, failed;
    id target;
}
- (id)initWithPath:(NSString *)file library:(NSArray *)library target:(id)owner;
- (void)save:(NSArray *)library;
- (BOOL)flush;
@end
