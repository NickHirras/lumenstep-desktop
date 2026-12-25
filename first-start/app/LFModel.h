// SPDX-License-Identifier: GPL-2.0-or-later
// What the first-start pages decide, apart from how they look: the order of
// the questions, what an answer from first-start/ask means for the flow, and
// what the saved details hold. Needs Foundation only, so first-start/app/tests.m
// checks it without a display. See first-start/README.md for what ask says.
#import <Foundation/Foundation.h>
#import "../../kit/LumenAccount.h"
#import "../../kit/LumenPlaces.h"

// The questions, in the order they are asked. Each is also where its page
// begins: the network and time zone steps are LumenKit's and name their own pages.
extern NSString *const LFHello, *const LFInternet, *const LFPlace, *const LFName, *const LFPassword;

// A computer that is online already is not asked for a network.
NSArray *LFSteps(BOOL online);
// The step before or after one, or nil past either end. A step that is left
// out is passed over in both directions.
NSString *LFStepFrom(NSString *step, NSInteger direction, BOOL online);

// "America/Chicago" from where /etc/localtime points: the time zone the
// computer was set up with. nil for anything that is not a link into the
// system's zones.
NSString *LFZoneFromLink(NSString *target);
// The country the keyboard is named after, when the table of towns has it:
// "DE" for the layouts "de,us". It says whose time zones to offer first.
NSString *LFCountryForLayout(LMPlaces *places, NSString *layouts);

// Whether first start is still due, as "ask status" answered.
typedef enum {
    LFStatusDue,      // Nobody has an account yet.
    LFStatusDone,     // Refused: an account exists, and the sign-in screen is next.
    LFStatusUnknown   // No helper answered.
} LFStatus;
LFStatus LFStatusFrom(NSArray *reports);

// What "ask finish" reads on its standard input, or nil unless every answer
// passes the rules the helper will ask again. The password goes nowhere else.
NSData *LFFinishRequest(NSString *name, NSString *login, NSString *password, NSString *zone);
// How "ask finish" ended, from its reports: nil when the owner is signed in,
// or else the code of what went wrong. A helper that ended without saying is "failed".
NSString *LFFinishCode(NSArray *reports);
// The app's own code for a helper that did not answer in time.
extern NSString *const LFCodeSlow;
// "sign-in" needs no second look: the account exists. After anything else
// the app asks whether first start is still due before it says a word.
BOOL LFFinishNeedsStatus(NSString *code);

// What a Finish that failed means for the flow.
@interface LFFailure : NSObject {
@public
    NSString *code;
    BOOL exits;          // The account exists. The sign-in screen takes over.
    NSString *step;      // The question to put back in front of the person, if one answer was at fault.
    NSString *sentence;  // The catalog key of one sentence to show beside that question.
    BOOL signInName;     // The sentence is about the sign-in name, so its field is shown.
    NSString *stop;      // Or the prefix of a stopped page's words, such as "stop.account".
}
+ (LFFailure *)failureForCode:(NSString *)code status:(LFStatus)status;
@end

// Every code "ask finish" can fail with, for the tests and the catalog.
NSArray *LFFinishCodes(void);

// The text someone can save and pass on: what the helpers reported and which
// pages were shown. It never holds a password, a name or a sign-in name.
NSString *LFDetails(NSArray *events);
