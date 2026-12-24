// SPDX-License-Identifier: LGPL-2.1-or-later
#pragma once
// Runs one helper program and reads its reports: JSON objects, one per line.
// Work that needs another account or must outlive a view belongs in a helper,
// and the app only shows what the helper says. Import LumenHelper.inc once per app.
#import <Foundation/Foundation.h>

@class LMHelper;
@protocol LMHelperDelegate <NSObject>
- (void)task:(LMHelper *)task report:(NSDictionary *)report;
// After the last report. Status is the helper's exit status.
- (void)task:(LMHelper *)task finished:(int)status;
@end

@interface LMHelper : NSObject {
    NSTask *process;
    NSFileHandle *reader;
    NSMutableData *pending;
    id<LMHelperDelegate> delegate;
    NSString *name;
    BOOL exited, drained, told;
}
// The command to run: the program named by an environment variable when it is
// set, so tests can point at a stand-in, or else the standard one. The action
// is added as the last argument.
+ (NSArray *)commandFromEnvironment:(const char *)variable standard:(NSArray *)standard action:(NSString *)action;
- (id)initWithName:(NSString *)label delegate:(id<LMHelperDelegate>)owner;
// Input, if any, is written to the helper's standard input and closed, so a
// password never appears in an argument or the environment.
- (BOOL)launch:(NSArray *)command input:(NSData *)input;
// Helpers that reserve stdout for the result may stream JSON progress on stderr.
- (BOOL)launch:(NSArray *)command input:(NSData *)input mergeReports:(BOOL)merge;
// Keep delivering reports and the final status until the worker confirms exit.
- (void)requestCancellation;
- (NSString *)name;
- (BOOL)isRunning;
// Stop listening. A helper that only looks, such as a drive check, is ended.
- (void)abandon:(BOOL)terminate;
@end
