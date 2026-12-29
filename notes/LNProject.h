// SPDX-License-Identifier: GPL-2.0-or-later
#pragma once
#import <Foundation/Foundation.h>
#import "../kit/LumenDisk.h"

// Private manifest only. A binding pins a path, a reviewed metadata version
// and object IDs. Empty IDs deliberately mean the entire note.
enum { LNProjectSourceLimit = 16 };
id LNProjectProbe(NSString *path, id context, LMDiskAsk *ask);
NSArray *LNProjectLink(NSArray *sources, NSString *path, NSArray *ids, NSDictionary *version);
NSString *LNProjectScope(NSDictionary *link, NSArray *visible);
NSArray *LNProjectDecisions(NSDictionary *note);
NSArray *LNProjectReviewIDs(NSDictionary *note, NSArray *selection);
NSString *LNProjectPrompt(void);

@interface LNProject : NSObject {
    NSString *noteID;
    NSArray *sources, *observed;
    LMDiskAsk *pending;
    id owner;
}
- (id)initWithNote:(NSDictionary *)note;
- (BOOL)matches:(NSDictionary *)note;
- (void)check:(id)target; // calls projectChecked: on the main thread
- (void)cancel;
- (BOOL)checking;
- (NSArray *)sources;
- (NSArray *)reviewed;
- (NSString *)status;
- (NSString *)report:(NSArray *)library;
- (NSArray *)affectedIDs:(NSDictionary *)note;
@end
