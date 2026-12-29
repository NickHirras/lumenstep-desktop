// SPDX-License-Identifier: GPL-2.0-or-later
// Self-contained POSIX + Foundation filesystem node model replacing FSNode.framework.
//
// A node is what the disk said about one path at one moment. On the main
// thread it never waits for the disk longer than LMDiskGrace: it asks
// through LMDisk (kit/LumenDisk.h) and, when the place is late, comes back
// as what was known before or as not known yet (-isPending). Ask again when
// LMDiskDidAnswerNotification arrives. Off the main thread every call reads
// the disk directly, as a transfer needs.
#pragma once
#import <AppKit/AppKit.h>
#import "../kit/LumenArchive.h"
#include <sys/types.h>
#include <time.h>

@interface LMFSNode : NSObject
{
@private
    NSString *path;
    NSString *name;
    NSString *shownName;
    NSString *parentPath;
    BOOL valid;
    BOOL virtualArchiveNode;
    NSString *virtualArchiveFile;
    NSString *virtualArchiveInner;
    mode_t stMode;
    uid_t uid;
    gid_t gid;
    unsigned long long fileSize;
    NSTimeInterval modTimestamp;
    NSTimeInterval crTimestamp;
    NSDate *modDate;
    NSDate *crDate;
    NSString *ownerName;
    NSString *groupName;
    NSNumber *ownerIdNum;
    NSNumber *groupIdNum;
    BOOL ownerLookedUp;
    BOOL groupLookedUp;
    BOOL pending;       // The place has not said yet. -isValid is NO meanwhile.
    BOOL sketch;        // Known from its folder's listing only: a name and a kind.
    mode_t targetMode;  // For a link, what it leads to. 0 when that is missing.
    int reach;          // What access(2) said, or -1 before anyone asked.
    int failure;        // The errno when the place refused.
}

+ (instancetype)nodeWithPath:(NSString *)apath;
- (instancetype)initWithPath:(NSString *)apath;

- (NSString *)path;
- (NSString *)name;
- (NSString *)lastPathComponent;
// The name as it is shown: without marks that turn it around, and with its
// ending in sight. The same as -name for nearly every file.
- (NSString *)shownName;
// Whether the name itself tries to look like another one.
- (BOOL)nameMisleads;
- (NSString *)parentPath;
- (NSString *)fileExtension;

- (BOOL)isValid;
// Asked on the main thread of a place that has not answered yet.
- (BOOL)isPending;
// Listed, but its size, dates and owner are still to come.
- (BOOL)awaitsDetails;
// Why the place refused it, as an errno. 0 when it answered or has not yet.
- (int)failure;
// Follows a link: whether something is there, and whether that is a folder.
- (BOOL)leadsSomewhere;
- (BOOL)leadsToDirectory;
- (BOOL)isDirectory;
- (BOOL)isPlain;
- (BOOL)isLink;
- (BOOL)isSocket;
- (BOOL)isCharspecial;
- (BOOL)isBlockspecial;
- (BOOL)isFifo;

- (BOOL)isReadable;
- (BOOL)isWritable;
- (BOOL)isExecutable;
- (BOOL)isDeletable;

- (BOOL)isPackage;
- (BOOL)isApplication;
- (BOOL)isArchive;
- (BOOL)isDiskImage;
- (BOOL)isVirtualArchiveEntry;
- (NSString *)virtualArchiveFilePath;
- (NSString *)virtualArchiveInnerPath;

- (unsigned long long)size;
- (unsigned long long)fileSize;
- (NSString *)sizeDescription;

- (NSDate *)modificationDate;
- (NSDate *)creationDate;
- (NSString *)modDateDescription;
- (NSString *)crDateDescription;

- (unsigned long)posixPermissions;
- (unsigned long)permissions;
- (NSString *)symbolicPermissions;

- (NSString *)owner;
- (NSNumber *)ownerId;
- (NSString *)group;
- (NSNumber *)groupId;

- (NSString *)typeDescription;
- (NSString *)fileType;

- (NSArray *)subNodes;
- (NSArray *)subNodeNames;

- (BOOL)isEqualToNode:(LMFSNode *)anode;
- (NSComparisonResult)compareAccordingToName:(LMFSNode *)aNode;

@end

// What a folder holds, as far as the disk has said.
@interface LMFSListing : NSObject
{
@public
    NSArray *nodes;     // LMFSNode, in the order the disk gave them
    BOOL complete;      // every entry is there with its details
    NSDictionary *byName;
    NSArray *unreadable; // names that are not text, as they could be written
}
- (LMFSNode *)nodeNamed:(NSString *)entry;
@end

// How the reading of one folder stands, for a view that shows it.
typedef struct {
    BOOL loading;       // Not everything has arrived.
    BOOL refreshing;    // Showing what was there before while it is read again.
    BOOL silent;        // The place has not answered for LMDiskSilence.
    int failure;        // errno when the place refused, else 0.
    NSTimeInterval waited;
    NSUInteger arrived; // Entries known so far.
    NSUInteger unreadable; // Entries whose names are not text, which are not shown.
} LMFSFolderState;

@interface LMFSNode (Folders)
// The entries of a folder. On the main thread this is what has arrived so
// far, which may be nothing. See +stateOfFolder:.
+ (NSArray *)nodesInFolder:(NSString *)path;
// The same, never answered from what is remembered. For Refresh.
+ (NSArray *)nodesInFolderAgain:(NSString *)path;
+ (LMFSFolderState)stateOfFolder:(NSString *)path;
// What the names that are not text could be, in no order.
+ (NSArray *)unreadableInFolder:(NSString *)path;
@end

// Main-thread stand-ins for calls that read the disk. Each answers at once:
// from the disk when the place is prompt, else from what is known.
NSString *LMFSReal(NSString *path);                    // -stringByResolvingSymlinksInPath
BOOL LMFSExists(NSString *path, BOOL *isDirectory);    // -fileExistsAtPath:isDirectory:
// The place has not said whether the path is there. LMFSExists is NO meanwhile,
// so ask this before telling a person that something is missing.
BOOL LMFSUnknown(NSString *path);
// The file's bytes when it is no larger than `limit`. nil while it is being
// read, when it is larger, and when it cannot be read: `pending` tells which.
NSData *LMFSData(NSString *path, unsigned long long limit, BOOL *pending);
// The same as a decoded picture, for a preview: upright, as small as it is
// shown, with the size in pixels of the whole. The last few are kept.
NSImage *LMFSPicture(NSString *path, unsigned long long limit, BOOL *pending);
// The picture a person is likely to look at next, made while nothing else is.
void LMFSPreparePicture(NSString *path, unsigned long long limit);
LMArchiveIndex *LMFSArchive(NSString *path, NSString **error, BOOL *pending);

@compatibility_alias FSNode LMFSNode;

// A name that is not text, from an older system, as text.
NSString *LMFSReadableName(const char *raw);

@interface LMFSNode (History)
- (BOOL)isHistoryEntry;
- (BOOL)isRemovedHistoryEntry;
- (NSString *)historyRemovedText;
- (NSString *)historyMilestoneId;
- (NSString *)historyLivePath;
@end
