// SPDX-License-Identifier: LGPL-2.1-or-later
#pragma once

#import <Foundation/Foundation.h>

// nil host denotes this account on the local machine. Run remote queries off
// the UI thread. The interactive client itself is started by LTSession.
@interface LTSessionStore : NSObject
+ (BOOL)isValidHost:(NSString *)host;
+ (NSArray *)launchArgumentsForSession:(NSString *)sid host:(NSString *)host
                             directory:(NSString *)cwd create:(BOOL)create;
// A new session here that runs `program`, a path and its arguments, in place of the shell, under a name that
// Rename can change.
+ (NSArray *)launchArgumentsForSession:(NSString *)sid program:(NSArray *)program name:(NSString *)name
                             directory:(NSString *)cwd;
+ (NSArray *)sessionsForHost:(NSString *)host error:(NSString **)error;
+ (BOOL)endSession:(NSString *)sid host:(NSString *)host;
+ (BOOL)endDetachedSession:(NSString *)sid host:(NSString *)host;
+ (BOOL)renameSession:(NSString *)sid host:(NSString *)host name:(NSString *)name;
+ (NSString *)previewSession:(NSString *)sid host:(NSString *)host;
+ (NSString *)historyForSession:(NSString *)sid host:(NSString *)host;
+ (BOOL)clearHistoryForSession:(NSString *)sid host:(NSString *)host;
@end
