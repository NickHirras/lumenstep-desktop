// SPDX-License-Identifier: GPL-2.0-or-later
// What the installer knows and decides, with no user interface: the copy, the
// drives the engine reported, the account being created and the request sent
// back to the engine. Everything here can be tested without a display.
#import <Foundation/Foundation.h>

// Copy comes from Localizable.strings so it can be translated in one place.
// A missing translation falls back to English, then to the key.
NSString *LIText(NSString *key);
NSString *LIFormat(NSString *key, ...);
// Where the .lproj folders are. Defaults to the app's resources.
void LISetResources(NSString *directory);
// The languages the app holds copy for, English first. Keys are .lproj names,
// titles are each language's own name and groups are the locale to install.
NSArray *LILanguages(void);
void LIUseLanguage(NSString *name);
// Sizes as printed on a drive's box: decimal, rounded for reading.
NSString *LISize(unsigned long long bytes);
NSString *LIJoin(NSArray *names);

@class LIStop;

// How a drive is shared with the system already on it: that system's volume
// gives up room it is not using, and LumenStep is installed in that room.
@interface LIShare : NSObject {
@public
    NSString *volume, *system;   // The volume that makes room, and whose it is.
    unsigned long long size, used, least, most;   // The volume now, and the bounds on what it keeps.
    unsigned long long keep;     // What the other system keeps. The rest is LumenStep's.
}
- (unsigned long long)room;
// Ways to divide the room, the even split first: LIChoice objects whose keys
// are "even", "more" and "less" for LumenStep's part. Splits that come out the
// same are offered once.
- (NSArray *)choices;
- (void)choose:(NSString *)key;
- (NSString *)chosen;
// "Windows keeps 150 GB. LumenStep gets 100 GB."
- (NSString *)statementKeeping:(unsigned long long)bytes;
@end

@interface LIDrive : NSObject {
@public
    NSString *path, *model, *name, *title, *contents;
    NSArray *systems;               // Other systems found on it, by name.
    unsigned long long size, files; // files: bytes in use that we could measure
    BOOL usb, tooSmall, hasVolumes, unreadable, locked;
    NSString *layout;
    NSArray *volumes;               // As the engine reported them.
    unsigned long long required;
    BOOL windowsAsleep, linuxAsleep;   // On any drive: a sleeping system remembers them all.
}
// Usable drives first, built-in before USB, larger before smaller.
+ (NSArray *)drivesFromProbe:(NSDictionary *)probe;
+ (LIDrive *)largestIn:(NSArray *)drives;
+ (BOOL)anyUsableIn:(NSArray *)drives;
- (NSString *)eraseStatement;
// What the engine compares against the drive it finds when it is told to install.
- (NSDictionary *)identity;
@end

@interface LIDrive (Sharing)
// How this drive can be shared with the system on it. When that is not safe
// the result is nil and why says so. Nothing is ever assumed: a drive that
// cannot be read, or holds more than one system, is not shared.
- (LIShare *)shareOrStop:(LIStop **)why;
@end

// The name as the account record can hold it: single spaces, no separators.
NSString *LIPlainName(NSString *name);
// A sign-in name people can type anywhere: a-z, 0-9, starting with a letter.
BOOL LILoginIsValid(NSString *login, NSSet *taken);
NSString *LILoginFromName(NSString *name, NSSet *taken);
NSSet *LILoginsTaken(NSString *passwd, NSString *group);
NSString *LIComputerName(NSString *login, NSString *chassis);
BOOL LIPasswordIsValid(NSString *password);

// Keyboard layouts from xkeyboard-config's list. Keys are "layout" or "layout:variant".
NSArray *LIKeyboards(NSString *list);
void LIKeyboardParts(NSString *key, NSString **layout, NSString **variant);
// Places from tzdata's zone and country tables. Keys are time zone names.
NSArray *LIPlaces(NSString *zones, NSString *countries);
// The place a keyboard implies, when its country keeps one time everywhere.
NSString *LIPlaceForKeyboard(NSArray *places, NSString *keyboard);

@interface LIChoice : NSObject {
@public
    NSString *key, *title, *note, *terms, *group;
}
@end

@interface LIAnswers : NSObject {
@public
    NSString *language, *keyboard, *place, *name, *login, *computer, *password;
    LIDrive *drive;
    LIShare *share;   // nil when LumenStep takes the whole drive.
}
// nil when an answer is missing. The password is in the result; never log it.
- (NSDictionary *)request;
@end

// How a stop is explained: what happened, and the next step.
@interface LIStop : NSObject {
@public
    NSString *title, *message, *next, *primary, *identifier;
    BOOL retriesProbe;   // The next step looks at the drives again.
    BOOL choosesAgain;   // The drive is fine. Only this way of using it is not.
}
+ (LIStop *)stopForProbeFailure:(NSString *)code;
+ (LIStop *)stopForDrives:(NSArray *)drives required:(unsigned long long)bytes;
// state is what the engine knows about the drive: "untouched", "changed" or
// "unknown". Only "untouched" lets the page say that nothing was changed.
+ (LIStop *)stopForInstallFailure:(NSString *)code drive:(LIDrive *)drive state:(NSString *)state;
// The same for a drive that was being shared with another system.
+ (LIStop *)stopForInstallFailure:(NSString *)code drive:(LIDrive *)drive share:(LIShare *)share
                            state:(NSString *)state;
@end

// The saved report for whoever helps: no passwords, no serial numbers.
NSString *LIDetails(NSDictionary *probe, NSArray *events, NSString *engineLog);
