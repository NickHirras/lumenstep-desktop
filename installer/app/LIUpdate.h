// SPDX-License-Identifier: GPL-2.0-or-later
// What the installer knows about a newer installer, with no user interface:
// what the update helper reported, whether there is something to offer, how an
// update ended, and what the reopened app is told. Everything here can be
// tested without a display. See "Updating the installer" in docs/installer.md.
#import <Foundation/Foundation.h>

// The longest the flow waits for the check before it carries on without an
// answer. The helper gives up on its own a moment earlier.
extern const NSTimeInterval LIUpdateCheckLimit;

typedef enum {
    LIUpdateIdle,       // Not asked yet.
    LIUpdateChecking,   // The helper is asking the archive.
    LIUpdateOffered,    // A newer installer is there, and nobody has answered.
    LIUpdateApplying,   // It is being installed.
    LIUpdateSettled     // Nothing to offer, now or later in this run.
} LIUpdateState;

typedef enum {
    LIUpdateDone,       // The newer installer is in place. Reopen.
    LIUpdateKept,       // It failed, and the installer that was there is whole. Carry on.
    LIUpdateBroken      // It failed, and nothing shows the installer is whole. Stop.
} LIUpdateOutcome;

// One run of the app asks once, offers at most once and updates at most once.
@interface LIUpdate : NSObject {
    LIUpdateState state;
    NSString *version, *heard;
    BOOL updated, intact;
}
- (LIUpdateState)state;
// The version on offer, or nil.
- (NSString *)version;
// YES when the check should start now. NO once it has been asked, whatever came of it.
- (BOOL)begin;
// A report from "update check". Only a well-formed offer of a version counts.
- (void)checkReported:(NSDictionary *)report;
// The check ended, or was given up on. There is an offer only if one was reported.
- (void)checkEnded;
// Not Now, or the app reopened after an update: nothing more is offered.
- (void)settle;
// The request for "update apply", or nil when nothing is on offer.
- (NSDictionary *)request;
- (void)applyReported:(NSDictionary *)report;
// How the update ended, given the helper's exit status. Only the helper's own
// word that the newer version is in place counts as done, and only its word
// that the old one is intact lets the flow carry on.
- (LIUpdateOutcome)applyEnded:(int)status;
@end

// A version as Debian writes one, and nothing that could be anything else.
BOOL LIUpdateVersionIsValid(NSString *version);

// What the app that closes tells the app that reopens: the answers given so
// far, which hold no secret. The reopened app checks every value against its
// own lists before it uses one.
NSString *LIResumeNote(NSString *language, NSString *keyboard);
// The answers in a note: "language" and "keyboard". nil for anything else.
NSDictionary *LIResumeAnswers(NSString *note);
