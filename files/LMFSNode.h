// SPDX-License-Identifier: GPL-2.0-or-later
// Self-contained POSIX + Foundation filesystem node model replacing FSNode.framework.
#pragma once
#import <Foundation/Foundation.h>
#import "../kit/LumenArchive.h"
#include <sys/types.h>
#include <time.h>

@interface LMFSNode : NSObject
{
@private
    NSString *path;
    NSString *name;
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
}

+ (instancetype)nodeWithPath:(NSString *)apath;
- (instancetype)initWithPath:(NSString *)apath;

- (NSString *)path;
- (NSString *)name;
- (NSString *)lastPathComponent;
- (NSString *)parentPath;
- (NSString *)fileExtension;

- (BOOL)isValid;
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

@compatibility_alias FSNode LMFSNode;
