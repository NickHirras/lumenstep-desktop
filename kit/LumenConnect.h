// SPDX-License-Identifier: LGPL-2.1-or-later
#pragma once
#import "LumenHelper.h"
#import "LumenSetupStep.h"

// "Connect to the internet", for a setup flow: the Wi-Fi networks in reach,
// the password for one that needs it, and what to say when there is no way to
// connect. A network cable is an answer too: the list page notices one being
// plugged in and offers to continue. See "Setup flows" in
// docs/hig/workflows.md and "Share a step between flows" in kit/README.md.
// Import LumenConnect.inc once per app, with LumenHelper.inc.
//
// The step asks a helper program and never NetworkManager itself. The helper
// is LumenStep's setup-network (desktop/setup-network), or a program that
// speaks as it does: "status", "scan" and "join" answered as JSON lines, the
// request to join read from standard input. The app names the command for
// each, which is how it chooses who the network is saved for.

// The pages, by identifier.
extern NSString *const LMConnectPageList;       // "internet": the networks to choose from.
extern NSString *const LMConnectPagePassword;   // "internet.password": the password for the chosen one.
extern NSString *const LMConnectPageOffline;    // "internet.none": no Wi-Fi here, or no network in reach.

@class LMConnectStep;
@protocol LMConnectOwner <LMSetupStepOwner>
// The program and arguments that answer "status", "scan" or "join". A join
// request is written to its standard input as {"ssid": …, "password": …},
// with no password for an open network.
- (NSArray *)connectStep:(LMConnectStep *)step commandFor:(NSString *)action;
@optional
// After every look at the connection, whether the app asked for it with
// -check or the list page looked for a cable. Read -isOnline and -hasWifi.
- (void)connectStepDidCheck:(LMConnectStep *)step;
@end

// LMSetupStepForward means the question is settled: the computer is online,
// or the person chose to go on without. -isOnline says which.
@interface LMConnectStep : NSObject <LMHelperDelegate, LMFormDelegate> {
    id<LMConnectOwner> owner;   // Not retained. The owner outlives the step.
    LMSetupFlow *flow;          // Not retained.
    NSDictionary *words;
    LMHelper *statusTask, *scanTask, *joinTask;
    NSArray *networks;
    NSString *network, *rejected, *failure;
    BOOL online, wifi, cable, heard, requested, retrying, connectionShown;
    NSTimer *cableTimer;
    LMSetupChooser *listBody;
    LMForm *form;
    LMSetupFormPane *formPane;
    LMSetupNote *note;
    NSString *noteAction;
    id noteTarget;
    SEL noteSelector;
}
// The roles to give words for. See kit/README.md for what each one says. One
// more is optional: "refused", for a flow whose person the system's rules may
// not let join. Without it such a join reads as any other that failed.
+ (NSArray *)roles;
- (id)initWithFlow:(LMSetupFlow *)view owner:(id<LMConnectOwner>)delegate words:(NSDictionary *)table;
// New words, when the language changed. Pages are made again when next shown.
// What is known about the connection is kept.
- (void)setWords:(NSDictionary *)table;
// One quiet action on the page that says there is no connection, such as
// saving the details. The sender's superview is the LMSetupNote it sits on.
- (void)setOfflineAction:(NSString *)title target:(id)target selector:(SEL)selector;

// Look at the connection now. The owner hears -connectStepDidCheck:.
- (void)check;
- (BOOL)isChecking;
// What the last look found. All NO before the first.
- (BOOL)isOnline;
- (BOOL)hasWifi;
- (BOOL)usesCable;

// Arrive at the step. It asks its owner to present the list, or the statement
// that there is no way to connect when the last look found no Wi-Fi, so look
// first. Showing the list starts looking for networks and for a cable.
- (void)enter:(BOOL)forward;
// YES for a page of this step. Hand it every action on such a page.
- (BOOL)owns:(LMSetupPage *)page;
- (void)perform:(LMSetupAction)action;
// End every helper and timer, before the app quits or lets go of the step.
- (void)stop;
@end
