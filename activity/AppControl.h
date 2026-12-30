// SPDX-License-Identifier: GPL-2.0-or-later
// Pausing an app, and holding it to a share of a processor.
//
// Linux stops or limits every process of a control group at once, and systemd keeps a group for each of its
// units. What the desktop starts shares the group of the login session with everything else there, so its
// processes are first moved into a scope of their own, named so that the list still shows them as one app.
// What already has a unit of its own, as a container or a service of this account has, is paused or limited
// as that unit, with whatever else runs in it. Nothing here needs a password, and nothing here reaches
// another account's processes or the units of the system.
#import <Foundation/Foundation.h>

@class LAProcessEntry;

// What holds a row back. `limit` is in percent of one core, and 0 for none.
typedef struct {
    BOOL paused;
    int limit;
} LAHold;

// What this account's units say, read from the control groups. Main thread only.
@interface LAHolds : NSObject {
    NSMutableDictionary *units;     // of a unit that is paused or limited: its name to @[paused, limit]
    NSMutableDictionary *moved;     // of a process this app moved, until the list has read where it is: to its unit
}
// Reads again. It is a few dozen small files that the kernel answers from memory.
- (void)read;
// Whether anything is paused or limited, so that it is worth reading often.
- (BOOL)any;
- (LAHold)holdOf:(LAProcessEntry *)row;
// The list reads the unit of a process only now and then. Until it has, this is where `lead` is.
- (void)lead:(LAProcessEntry *)lead isIn:(NSString *)unit;
@end

// The unit of one app or process, found or made. Its methods wait for systemd, for up to a few seconds: call
// them away from the main thread. Each failure is a sentence for a person, and what systemd said goes to the log.
@interface LAAppControl : NSObject {
    NSString *unit, *group;     // its name, and the path of its control group
    NSArray *pids;
    BOOL wider;
}
// `members` are the processes of the row, as numbers, and `lead` the one that stands for it. What they started
// since is found here. With `make`, they get a unit of their own when they share one that can be left. Nil
// with nothing in `error` means that no unit can do it: there is no systemd to ask, or the process belongs to
// the system.
+ (LAAppControl *)controlOf:(LAProcessEntry *)lead members:(NSArray *)members make:(BOOL)make
                      error:(NSString **)error;
// The unit that `lead` is in now, to take back what holds it. Nil when it is not one of this account's.
+ (LAAppControl *)heldUnitOf:(LAProcessEntry *)lead;
- (NSString *)unit;
// Every process that pauses with it.
- (NSArray *)pids;
// The unit holds more than was chosen: the rest of a container or of a service.
- (BOOL)wider;
- (NSString *)setPaused:(BOOL)paused;
// In percent of one core, 0 for none.
- (NSString *)setLimit:(int)percent;
@end
