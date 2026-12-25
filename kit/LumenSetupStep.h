// SPDX-License-Identifier: LGPL-2.1-or-later
#pragma once
#import "LumenForm.h"
#import "LumenSetup.h"

// What the setup steps that several flows share have in common. A step is a
// question that takes more than one page or more than one answer from outside,
// such as joining a network (LumenConnect.h) or setting the clock
// (LumenTimeZone.h). The step owns its pages, their state and the helpers it
// runs. The app owns the flow: which page comes before and after, and what is
// done with the answer. See "Share a step between flows" in kit/README.md.
// Import LumenSetupStep.inc once per app. It brings LumenSetup.inc and
// LumenForm.inc with it.

// How a step ended.
typedef enum {
    LMSetupStepForward,   // Answered, or passed over where the step allows it. Ask the step which.
    LMSetupStepBack       // The person went back out of the step's first page.
} LMSetupStepOutcome;

@protocol LMSetupStepOwner <NSObject>
// Show a page of the step in the flow. The step asks when it moves between
// its own pages, so that the app's own bookkeeping sees every page.
- (void)setupStep:(id)step present:(LMSetupPage *)page forward:(BOOL)forward;
- (void)setupStep:(id)step finished:(LMSetupStepOutcome)outcome;
@optional
// A helper's report worth keeping for the details someone may save. It never
// holds a password.
- (void)setupStep:(id)step heard:(NSDictionary *)report;
@end

// The words a step shows come from the app that shows it, so they stay in
// that app's own catalog: a dictionary from the step's roles, which are plain
// names such as "title" or "passwordHelp", to the words. Each step lists its
// roles with +roles. A role that is missing shows nothing, never its name.
NSString *LMSetupWord(NSDictionary *words, NSString *role);
// The roles a dictionary gives no words for. Empty when it is complete: check
// this in the app's own tests.
NSArray *LMSetupWordsMissing(NSDictionary *words, NSArray *roles);
// The time somewhere, large enough to check against a phone or a wall clock at
// a glance, with the name of its time zone under it. Without a time the zone
// stands alone, in larger type: a clock that cannot be trusted yet is not shown.
@interface LMSetupClock : LMSetupPane {
    NSTextField *time, *zone;
}
- (void)setTime:(NSString *)clock zone:(NSString *)name;
@end

// A labeled field to try something out in, such as a keyboard layout, with a
// line of help under it. What is typed there is never an answer.
@interface LMSetupTryField : LMSetupPane {
    NSTextField *title, *help;
    NSTextField *field;
}
- (id)initWithTitle:(NSString *)label help:(NSString *)text;
- (NSTextField *)field;
@end

// A short form with a line under it for what is happening to the answer, such
// as "Connecting…", or for what became of it when no single field was at
// fault. The line's room is always kept.
@interface LMSetupFormPane : LMSetupPane {
    LMForm *form;
    LMSetupWaiting *waiting;
    NSTextField *status;
}
// Give it a hosted form (-setHosted:), because the page supplies the title
// and the action that submits. The form is not retained.
- (id)initWithForm:(LMForm *)value;
- (LMForm *)form;
- (void)setWaiting:(NSString *)reason;
- (BOOL)isWaiting;
// One sentence in the line's place, such as why the answer was turned down.
// It ends a wait. Clear it with nil as soon as the answer changes.
- (void)setStatus:(NSString *)message attention:(BOOL)attention;
@end
