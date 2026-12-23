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

@interface LIDrive : NSObject {
@public
    NSString *path, *model, *name, *title, *contents;
    NSArray *systems;               // Other systems found on it, by name.
    unsigned long long size, files; // files: bytes in use that we could measure
    BOOL usb, tooSmall, hasVolumes, unreadable, locked;
}
// Usable drives first, built-in before USB, larger before smaller.
+ (NSArray *)drivesFromProbe:(NSDictionary *)probe;
+ (LIDrive *)largestIn:(NSArray *)drives;
+ (BOOL)anyUsableIn:(NSArray *)drives;
- (NSString *)eraseStatement;
// What the engine compares against the drive it finds when it is told to install.
- (NSDictionary *)identity;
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
}
// nil when an answer is missing. The password is in the result; never log it.
- (NSDictionary *)request;
@end

// How a stop is explained: what happened, and the next step.
@interface LIStop : NSObject {
@public
    NSString *title, *message, *next, *primary, *identifier;
    BOOL retriesProbe;   // The next step looks at the drives again.
}
+ (LIStop *)stopForProbeFailure:(NSString *)code;
+ (LIStop *)stopForDrives:(NSArray *)drives required:(unsigned long long)bytes;
// state is what the engine knows about the drive: "untouched", "changed" or
// "unknown". Only "untouched" lets the page say that nothing was changed.
+ (LIStop *)stopForInstallFailure:(NSString *)code drive:(LIDrive *)drive state:(NSString *)state;
@end

// The saved report for whoever helps: no passwords, no serial numbers.
NSString *LIDetails(NSDictionary *probe, NSArray *events, NSString *engineLog);
