// SPDX-License-Identifier: GPL-2.0-or-later
// The assistant's view of Terminal: redaction, checks for staged commands, the
// session D-Bus export and the unsent handoff to Assistant.
#pragma once
#import <Foundation/Foundation.h>

enum {
    LTBridgeDefaultLines = 80,
    LTBridgeMaxLines = 400,
    LTBridgeMaxBytes = 32768,
    LTBridgeMaxCommandBytes = 1024,
    LTBridgeAskLines = 60
};

@interface LTBridge : NSObject
+ (BOOL)isSessionLocked;
// Keep the patterns in step with redact_terminal_scrollback in
// desktop/terminal_mcp.py, which also runs on everything this returns.
+ (NSString *)redact:(NSString *)text;
// The command without trailing whitespace, or nil unless it is one printable line.
+ (NSString *)validatedCommand:(id)raw error:(NSString **)error;
// Redacts before cutting, so neither limit can expose part of a secret.
+ (NSString *)boundedText:(NSString *)text lines:(NSUInteger)lines truncated:(BOOL *)truncated;
+ (NSString *)promptForOutput:(NSString *)output directory:(NSString *)cwd;
// Opens Assistant with an editable prompt. Never submits it.
+ (BOOL)stagePrompt:(NSString *)prompt;
+ (NSDictionary *)failure:(NSString *)message;

// `target` answers -lumenMCPContext and -lumenMCPPerform:arguments:. Does
// nothing when LumenMenus.bundle already exports this app.
+ (void)startForTarget:(id)target;
+ (void)stop;
// Ask the desktop shell to raise this app. A no-op outside the desktop.
+ (void)raiseApplication;
@end

@interface NSObject (LTBridgeTarget)
- (NSDictionary *)lumenMCPContext;
- (NSDictionary *)lumenMCPPerform:(NSString *)operation arguments:(NSDictionary *)arguments;
@end
