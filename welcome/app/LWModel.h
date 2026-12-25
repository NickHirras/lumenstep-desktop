// SPDX-License-Identifier: GPL-2.0-or-later
// What Welcome knows and decides, apart from its window: which steps this
// computer can offer and in what order, what happened at each, and what the
// last page says about it. Tested by tests.m without a display.
#import <Foundation/Foundation.h>

extern NSString *const LWWelcome, *const LWInternet, *const LWPicture, *const LWAccounts, *const LWAssistant,
    *const LWReport, *const LWWay, *const LWDone;
// Two pages inside the picture step, for a photo taken with the camera: the
// live picture, then the photo. Neither is a step of its own.
extern NSString *const LWPhoto, *const LWTaken;

// One sentence for the last page: a key in the string catalog and, for some, a blank to fill.
@interface LWLine : NSObject {
@public
    NSString *key, *argument;
    NSInteger count;
}
@end

@interface LWModel : NSObject {
@public
    NSString *name;        // What to call the person, or nil.
    NSString *initial;     // Drawn where a picture would be.
    BOOL hasPicture;       // The account had a picture on arrival.
    NSData *photo;         // That picture, as a PNG.
    NSString *camera;      // The camera a photo would be taken with, or nil when there is none.
    BOOL internetOn;       // Offered a network to join, the computer is online now.
    BOOL pictureSet, assistantOpened, reportSent;
    NSString *report;      // The hardware report as it would be sent, once it is ready.
    NSArray *steps;        // The optional steps on offer, in order.
    NSArray *accounts;     // Addresses connected now.
    BOOL driveOff;         // One of them has Google Drive to turn on, and it is off.
    NSSet *accountsBefore; // Addresses connected before Welcome added any, or nil until the first list.
}
// What the helper says about the account and this computer. NO when it makes no sense.
- (BOOL)takeState:(NSDictionary *)answer;
// The helper's list of accounts. Returns the addresses that are new since the last list.
- (NSArray *)takeAccounts:(NSDictionary *)answer;
// A step that turned out to have nothing to show is left out from here on.
- (void)withdraw:(NSString *)step;
- (BOOL)offers:(NSString *)step;
- (NSString *)pageAfter:(NSString *)identifier;
- (NSString *)pageBefore:(NSString *)identifier;
// Accounts Welcome added, as opposed to ones that were already there.
- (NSArray *)accountsAdded;
// The last page: what was set up, then where each step left for later lives.
- (NSArray *)did;
- (NSArray *)later;
@end
