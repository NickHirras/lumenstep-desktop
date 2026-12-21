// SPDX-License-Identifier: LGPL-2.1-or-later
#pragma once
#import <AppKit/AppKit.h>

// Main-thread ownership. Register independent windows as they open. A real
// close retires them automatically. Use retireWindow: for an explicit
// replacement via orderOut:, never for minimizing or hiding the application.
@class LMActivity;
@interface LMLifetime : NSObject <RunLoopEvents> {
    NSMutableSet *windows;
    NSMutableArray *activities;
    BOOL pendingExit;
    NSUInteger commandDepth;
    BOOL terminationRequested;
    int activitySocket;
    NSMutableData *activityReadBuffer;
    NSMutableData *activityWriteBuffer;
    NSTimer *activityReconnectTimer;
    BOOL activityWriteWatcherActive;
}
+ (instancetype)shared;
// Opt in once after launch if the app owns SIGTERM. Dispatch the ordinary
// Quit request on the main thread after the current UI event.
- (BOOL)handleTerminationOnMainThread;
// Bracket commands that pump a nested run loop, e.g. NSButton key tracking.
- (void)beginCommand;
- (void)endCommand;
- (void)openWindow:(NSWindow *)window;
- (void)retireWindow:(NSWindow *)window;
- (NSArray *)activities;
- (void)activityDidChange:(LMActivity *)activity;
- (BOOL)hasWorkOrWindows;
- (void)exitIfIdle;
@end

// A local activity lasts through cancellation until the worker confirms
// completion. The owner supplies the same actions as the source window.
@interface LMActivity : NSObject {
    NSString *identifier, *label, *statusText, *appIdentifier, *kind;
    NSInteger completedUnits, totalUnits;
    id owner;
    SEL showAction, stopAction;
    BOOL stopping;
}
+ (instancetype)begin:(NSString *)name owner:(id)target show:(SEL)show stop:(SEL)stop;
- (NSString *)identifier;
- (NSString *)label;
- (void)setProgressCompleted:(NSInteger)completed total:(NSInteger)total;
- (NSInteger)completedUnits;
- (NSInteger)totalUnits;
- (void)setStatusText:(NSString *)detail;
- (NSString *)statusText;
- (void)setAppIdentifier:(NSString *)desktopID;
- (NSString *)appIdentifier;
- (void)setActivityKind:(NSString *)activityKind;
- (NSString *)activityKind;
- (BOOL)isStopping;
- (void)showActivity:(id)sender;
- (void)stop:(id)sender;
- (BOOL)canStop;
- (void)stopFailed;
- (void)finish;
@end
