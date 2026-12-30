// SPDX-License-Identifier: GPL-2.0-or-later
// What Details says of a process beyond its figures: what started it, which ports it listens on, and how much
// of the disk it holds through files that were deleted while it had them open. Read when Details opens and
// never with a reading, since it looks at each open file of the process. A process of another account cannot
// be looked into, and gives its ancestry only. The words are made in Figures.m.
#import <Foundation/Foundation.h>
#import "ProcSampler.h"

typedef enum { LAReachAny, LAReachHere, LAReachOne } LAReach;

// One port a process waits on.
@interface LAPort : NSObject {
@public
    BOOL datagram;
    int number;
    LAReach reach;
    NSString *address;
}
- (BOOL)datagram;           // UDP, where TCP is the other.
- (int)number;
- (LAReach)reach;           // From any network, from this computer only, or at one address of this computer.
- (NSString *)address;      // That address, for LAReachOne.
@end

@interface LADetailFacts : NSObject {
@public
    NSArray *ancestors, *ports;
    NSString *service;
    unsigned long long heldBytes;
    NSUInteger heldFiles;
}
// The names of what started it, the nearest first: its parent, the parent's parent and so on, without the
// first process of the system. Empty when that one started it itself.
- (NSArray *)ancestors;
// The systemd service it belongs to, as "name.service", or nil for what is no service.
- (NSString *)service;
// LAPorts in ascending order, each port once however many sockets wait on it.
- (NSArray *)ports;
// The room on a disk that deleted files take which the process still has open, and how many they are. Only
// ordinary files on a disk: shared memory and files in memory take none. The room is freed when every program
// that holds a file lets go, which for most is when they quit.
- (unsigned long long)heldBytes;
- (NSUInteger)heldFiles;
@end

// The facts of a row in that reading: of the process, or of all the processes of an app's row together, with
// the ancestry and service of its main process.
LADetailFacts *LAFactsOf(LAProcSampler *sample, LAProcessEntry *row);
