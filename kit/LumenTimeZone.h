// SPDX-License-Identifier: LGPL-2.1-or-later
#pragma once
#import "LumenHelper.h"
#import "LumenPlaceOptions.h"
#import "LumenSetupStep.h"

// The time zone question of a setup flow, as "Time zone" in
// docs/hig/workflows.md asks it. With an estimate, one page asks "Is this the
// right time?" and shows the time there, or the zone's name alone while the
// computer's clock has not been set from the network. Its secondary action
// leads to the search. Without an estimate the search is the question: the
// time zones of one country, then any town. See "Share a step between flows"
// in kit/README.md. Import LumenTimeZone.inc once per app, with
// LumenPlaces.inc and LumenHelper.inc.

// The pages, by identifier.
extern NSString *const LMTimeZonePageGuess;    // "place.guess": an estimate to confirm.
extern NSString *const LMTimeZonePageSearch;   // "place": the zones of a country, and every town.

// LMSetupStepForward means -zone holds the answer.
@interface LMTimeZoneStep : NSObject <LMHelperDelegate> {
    id<LMSetupStepOwner> owner;   // Not retained. The owner outlives the step.
    LMSetupFlow *flow;            // Not retained.
    NSDictionary *words;
    LMPlaces *places;
    LMPlaceOptions *rows;
    NSString *locale, *country, *estimate, *zone, *clockMark;
    LMSetupChooser *searchBody;
    LMSetupClock *clockBody;
    LMHelper *lookup;
    int tries;
    NSTimer *clockTimer;
    BOOL chosen, searching;
}
// The roles to give words for. See kit/README.md for what each one says.
+ (NSArray *)roles;
- (id)initWithFlow:(LMSetupFlow *)view owner:(id<LMSetupStepOwner>)delegate;
// The table of towns, the locale zones are named in, such as "en_US", and the
// words. Call it before the step is entered, and again when the language
// changes: a default the step chose is then chosen again, and an estimate
// someone turned down is offered again. The estimate itself is kept.
- (void)setPlaces:(LMPlaces *)table locale:(NSString *)identifier words:(NSDictionary *)table;
// The country whose time zones are offered while there is no estimate, as a
// two-letter code: the one the keyboard is named after, for example. When it
// keeps one time, that zone arrives chosen.
- (void)setCountry:(NSString *)code;
// The file whose presence says the network has set the clock. The time is
// shown only then. It is systemd-timesyncd's own unless a test names another.
- (void)setClockMark:(NSString *)path;

// Ask a helper for the zone the connection appears to be in: a command that
// answers {"event": "zone", "zone": "America/Chicago"} on one line, as
// setup-network zone does. Call it whenever the computer is found online. It
// asks at most twice and never while it has an estimate. NO when it did not ask.
- (BOOL)lookUp:(NSArray *)command;
// An estimate from elsewhere. NO for a name this system has no zone for.
- (BOOL)offerEstimate:(NSString *)name;
- (NSString *)estimate;

// Arrive at the step. It asks its owner to present the estimate to confirm,
// or the search when there is none or someone chose from the search before.
- (void)enter:(BOOL)forward;
// YES for a page of this step. Hand it every action on such a page.
- (BOOL)owns:(LMSetupPage *)page;
- (void)perform:(LMSetupAction)action;
// The zone that was accepted or chosen, such as "America/Chicago".
- (NSString *)zone;
// End the helper and the timer, before the app quits or lets go of the step.
- (void)stop;
@end
