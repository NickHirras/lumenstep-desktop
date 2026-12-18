// SPDX-License-Identifier: LGPL-2.1-or-later
#pragma once
#import <AppKit/AppKit.h>

// Main-thread ownership. Register independent windows as they open. A real
// close retires them automatically. Use retireWindow: for an explicit
// replacement via orderOut:, never for minimizing or hiding the application.
@interface LMLifetime : NSObject {
    NSMutableSet *windows;
    NSMutableArray *activities;
    BOOL pendingExit;
}
+ (instancetype)shared;
- (void)openWindow:(NSWindow *)window;
- (void)retireWindow:(NSWindow *)window;
- (NSArray *)activities;
- (BOOL)hasWorkOrWindows;
- (void)exitIfIdle;
@end

// A local activity lasts through cancellation until the worker confirms
// completion. The owner supplies the same actions as the source window.
@interface LMActivity : NSObject {
    NSString *identifier, *label;
    id owner;
    SEL showAction, stopAction;
    BOOL stopping;
}
+ (instancetype)begin:(NSString *)name owner:(id)target show:(SEL)show stop:(SEL)stop;
- (NSString *)identifier;
- (NSString *)label;
- (void)showActivity:(id)sender;
- (void)stop:(id)sender;
- (BOOL)canStop;
- (void)stopFailed;
- (void)finish;
@end
