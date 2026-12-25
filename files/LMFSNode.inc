// SPDX-License-Identifier: GPL-2.0-or-later
// Self-contained POSIX + Foundation implementation for LMFSNode.
#pragma once
#import "LMFSNode.h"
#import "../kit/LumenArchive.inc"
#include <dirent.h>
#include <errno.h>
#include <grp.h>
#include <pthread.h>
#include <pwd.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>
#include <unistd.h>

static pthread_mutex_t lmFSNodeCacheLock = PTHREAD_MUTEX_INITIALIZER;
static NSMutableDictionary *lmFSNodeOwnerCache = nil;
static NSMutableDictionary *lmFSNodeGroupCache = nil;
static NSDateFormatter *lmFSNodeDateFormatter = nil;

static NSString *lmLookupUserName(uid_t uid)
{
    NSNumber *key = [NSNumber numberWithUnsignedLong:(unsigned long)uid];
    pthread_mutex_lock(&lmFSNodeCacheLock);
    if (!lmFSNodeOwnerCache) lmFSNodeOwnerCache = [[NSMutableDictionary alloc] init];
    id cached = [lmFSNodeOwnerCache objectForKey:key];
    pthread_mutex_unlock(&lmFSNodeCacheLock);
    if (cached == [NSNull null]) return nil;
    if (cached) return (NSString *)cached;

    long suggested = sysconf(_SC_GETPW_R_SIZE_MAX);
    size_t bufLen = (suggested > 0) ? (size_t)suggested : 4096;
    char *buf = (char *)malloc(bufLen);
    struct passwd pwd;
    struct passwd *res = NULL;
    int rc = buf ? getpwuid_r(uid, &pwd, buf, bufLen, &res) : ENOMEM;
    while (rc == ERANGE && bufLen < 65536) {
        bufLen *= 2;
        char *grown = (char *)realloc(buf, bufLen);
        if (!grown) { rc = ENOMEM; break; }
        buf = grown;
        rc = getpwuid_r(uid, &pwd, buf, bufLen, &res);
    }
    NSString *result = (rc == 0 && res && pwd.pw_name)
        ? [NSString stringWithUTF8String:pwd.pw_name]
        : nil;
    free(buf);

    pthread_mutex_lock(&lmFSNodeCacheLock);
    [lmFSNodeOwnerCache setObject:(result ?: (id)[NSNull null]) forKey:key];
    pthread_mutex_unlock(&lmFSNodeCacheLock);
    return result;
}

static NSString *lmLookupGroupName(gid_t gid)
{
    NSNumber *key = [NSNumber numberWithUnsignedLong:(unsigned long)gid];
    pthread_mutex_lock(&lmFSNodeCacheLock);
    if (!lmFSNodeGroupCache) lmFSNodeGroupCache = [[NSMutableDictionary alloc] init];
    id cached = [lmFSNodeGroupCache objectForKey:key];
    pthread_mutex_unlock(&lmFSNodeCacheLock);
    if (cached == [NSNull null]) return nil;
    if (cached) return (NSString *)cached;

    long suggested = sysconf(_SC_GETGR_R_SIZE_MAX);
    size_t bufLen = (suggested > 0) ? (size_t)suggested : 4096;
    char *buf = (char *)malloc(bufLen);
    struct group grp;
    struct group *res = NULL;
    int rc = buf ? getgrgid_r(gid, &grp, buf, bufLen, &res) : ENOMEM;
    while (rc == ERANGE && bufLen < 65536) {
        bufLen *= 2;
        char *grown = (char *)realloc(buf, bufLen);
        if (!grown) { rc = ENOMEM; break; }
        buf = grown;
        rc = getgrgid_r(gid, &grp, buf, bufLen, &res);
    }
    NSString *result = (rc == 0 && res && grp.gr_name)
        ? [NSString stringWithUTF8String:grp.gr_name]
        : nil;
    free(buf);

    pthread_mutex_lock(&lmFSNodeCacheLock);
    [lmFSNodeGroupCache setObject:(result ?: (id)[NSNull null]) forKey:key];
    pthread_mutex_unlock(&lmFSNodeCacheLock);
    return result;
}

static NSString *lmFormatFSNodeDate(NSDate *date)
{
    if (!date) return @"—";
    pthread_mutex_lock(&lmFSNodeCacheLock);
    if (!lmFSNodeDateFormatter) {
        lmFSNodeDateFormatter = [[NSDateFormatter alloc] init];
        [lmFSNodeDateFormatter setLocale:[NSLocale currentLocale]];
        [lmFSNodeDateFormatter setDateStyle:NSDateFormatterMediumStyle];
        [lmFSNodeDateFormatter setTimeStyle:NSDateFormatterShortStyle];
    }
    NSString *str = [lmFSNodeDateFormatter stringFromDate:date];
    pthread_mutex_unlock(&lmFSNodeCacheLock);
    return str ?: @"—";
}

@implementation LMFSNode

+ (instancetype)nodeWithPath:(NSString *)apath
{
    return [[[self alloc] initWithPath:apath] autorelease];
}

- (instancetype)initWithPath:(NSString *)apath
{
    self = [super init];
    if (!self) return nil;
    if (![apath isKindOfClass:[NSString class]] || ![apath length]) {
        [self release];
        return nil;
    }
    NSString *clean = [apath stringByStandardizingPath];
    if (![clean length]) clean = apath;

    NSString *arcFile = nil;
    NSString *arcInner = nil;
    if (LMArchiveParseVirtualPath(clean, &arcFile, &arcInner)) {
        virtualArchiveNode = YES;
        if ([[NSFileManager defaultManager] fileExistsAtPath:arcFile]) {
            arcFile = [arcFile stringByResolvingSymlinksInPath];
        }
        virtualArchiveFile = [arcFile copy];
        virtualArchiveInner = [(arcInner ?: @"") copy];
        path = [LMArchiveVirtualPath(arcFile, arcInner) copy];

        struct stat arcSt;
        const char *arcC = [arcFile fileSystemRepresentation];
        BOOL hasArcStat = (arcC && lstat(arcC, &arcSt) == 0 && S_ISREG(arcSt.st_mode));
        LMArchiveIndex *idx = hasArcStat ? [LMArchiveIndex indexForArchiveAtPath:arcFile error:NULL] : nil;
        if (idx && hasArcStat) {
            uid = arcSt.st_uid;
            gid = arcSt.st_gid;
            NSTimeInterval arcMtime = (NSTimeInterval)arcSt.st_mtim.tv_sec + (NSTimeInterval)arcSt.st_mtim.tv_nsec * 1e-9;
            crTimestamp = (NSTimeInterval)arcSt.st_ctim.tv_sec + (NSTimeInterval)arcSt.st_ctim.tv_nsec * 1e-9;
            if (![arcInner length]) {
                valid = YES;
                stMode = S_IFDIR | 0555;
                fileSize = 0ULL;
                modTimestamp = arcMtime;
                name = [[arcFile lastPathComponent] copy];
                parentPath = [[arcFile stringByDeletingLastPathComponent] copy];
            } else {
                LMArchiveEntry *entry = [idx entryForInnerPath:arcInner];
                if (entry) {
                    valid = YES;
                    BOOL isDir = [entry isDirectory];
                    unsigned long perm = [entry posixPermissions] & 0777UL;
                    if (!perm) perm = isDir ? 0555UL : 0444UL;
                    perm &= ~(unsigned long)0222UL;
                    stMode = (isDir ? S_IFDIR : S_IFREG) | (mode_t)perm;
                    fileSize = [entry uncompressedSize];
                    modTimestamp = (entry->modificationTimestamp > 0) ? entry->modificationTimestamp : arcMtime;
                    name = [[entry name] copy];
                    parentPath = [LMArchiveVirtualPath(arcFile, [entry parentInnerPath]) copy];
                } else {
                    name = [[arcInner lastPathComponent] copy];
                    NSString *pInner = [arcInner stringByDeletingLastPathComponent];
                    if ([pInner isEqualToString:@"."] || [pInner isEqualToString:arcInner]) pInner = @"";
                    parentPath = [LMArchiveVirtualPath(arcFile, pInner) copy];
                }
            }
        } else {
            name = [([arcInner length] ? [arcInner lastPathComponent] : [arcFile lastPathComponent]) copy];
            NSString *pInner = [arcInner stringByDeletingLastPathComponent];
            if ([pInner isEqualToString:@"."] || [pInner isEqualToString:arcInner]) pInner = @"";
            parentPath = [([arcInner length] ? LMArchiveVirtualPath(arcFile, pInner) : [arcFile stringByDeletingLastPathComponent]) copy];
        }
        return self;
    }

    path = [clean copy];
    name = [([path isEqualToString:@"/"] ? @"/" : [path lastPathComponent]) copy];
    parentPath = [([path isEqualToString:@"/"] ? @"/" : [path stringByDeletingLastPathComponent]) copy];

    struct stat st;
    const char *cpath = [path fileSystemRepresentation];
    if (cpath && lstat(cpath, &st) == 0) {
        valid = YES;
        stMode = st.st_mode;
        uid = st.st_uid;
        gid = st.st_gid;
        fileSize = (st.st_size >= 0) ? (unsigned long long)st.st_size : 0ULL;
        modTimestamp = (NSTimeInterval)st.st_mtim.tv_sec + (NSTimeInterval)st.st_mtim.tv_nsec * 1e-9;
        crTimestamp = (NSTimeInterval)st.st_ctim.tv_sec + (NSTimeInterval)st.st_ctim.tv_nsec * 1e-9;
    }
    return self;
}

- (void)dealloc
{
    [path release];
    [name release];
    [parentPath release];
    [virtualArchiveFile release];
    [virtualArchiveInner release];
    [modDate release];
    [crDate release];
    [ownerName release];
    [groupName release];
    [ownerIdNum release];
    [groupIdNum release];
    [super dealloc];
}

- (NSString *)path { return path; }
- (NSString *)name { return name; }
- (NSString *)lastPathComponent { return name; }
- (NSString *)parentPath { return parentPath; }
- (NSString *)fileExtension { return [name pathExtension]; }

- (BOOL)isValid { return valid; }
- (BOOL)isDirectory { return valid && S_ISDIR(stMode); }
- (BOOL)isPlain { return valid && S_ISREG(stMode); }
- (BOOL)isLink { return valid && S_ISLNK(stMode); }
- (BOOL)isSocket { return valid && S_ISSOCK(stMode); }
- (BOOL)isCharspecial { return valid && S_ISCHR(stMode); }
- (BOOL)isBlockspecial { return valid && S_ISBLK(stMode); }
- (BOOL)isFifo { return valid && S_ISFIFO(stMode); }

- (BOOL)isReadable
{
    if (!valid) return NO;
    if (virtualArchiveNode) return YES;
    const char *cpath = [path fileSystemRepresentation];
    return cpath && access(cpath, R_OK) == 0;
}

- (BOOL)isWritable
{
    if (!valid || virtualArchiveNode) return NO;
    const char *cpath = [path fileSystemRepresentation];
    return cpath && access(cpath, W_OK) == 0;
}

- (BOOL)isExecutable
{
    if (!valid) return NO;
    if (virtualArchiveNode) return (stMode & 0111) != 0;
    const char *cpath = [path fileSystemRepresentation];
    return cpath && access(cpath, X_OK) == 0;
}

- (BOOL)isDeletable
{
    if (!valid || virtualArchiveNode || [path isEqualToString:@"/"]) return NO;
    const char *p = [parentPath fileSystemRepresentation];
    return p && access(p, W_OK | X_OK) == 0;
}

- (BOOL)isArchive
{
    return valid && !virtualArchiveNode && S_ISREG(stMode) && LMArchiveIsFilename(name);
}

// An image of a disc or drive that Files can open, write or make.
- (BOOL)isDiskImage
{
    NSString *ext = [[name pathExtension] lowercaseString];
    return valid && !virtualArchiveNode && S_ISREG(stMode) && ([ext isEqual:@"iso"] || [ext isEqual:@"img"]);
}

- (BOOL)isVirtualArchiveEntry
{
    return virtualArchiveNode;
}

- (NSString *)virtualArchiveFilePath
{
    return virtualArchiveFile;
}

- (NSString *)virtualArchiveInnerPath
{
    return virtualArchiveInner;
}

- (BOOL)isApplication
{
    if (![self isDirectory]) return NO;
    return [[[name pathExtension] lowercaseString] isEqualToString:@"app"];
}

- (BOOL)isPackage
{
    if (![self isDirectory]) return NO;
    NSString *ext = [[name pathExtension] lowercaseString];
    static NSSet *pkgExts = nil;
    if (!pkgExts) {
        pkgExts = [[NSSet alloc] initWithObjects:@"app", @"bundle", @"gorm", @"pcproj", @"framework", @"rtfd", nil];
    }
    return [pkgExts containsObject:ext];
}

- (unsigned long long)size { return valid ? fileSize : 0ULL; }
- (unsigned long long)fileSize { return valid ? fileSize : 0ULL; }

- (NSString *)sizeDescription
{
    if (!valid || [self isDirectory]) return @"—";
    if (fileSize < 1024ULL) return [NSString stringWithFormat:@"%llu B", fileSize];
    double val = (double)fileSize / 1024.0;
    if (val < 1024.0) return [NSString stringWithFormat:@"%.1f KB", val];
    val /= 1024.0;
    if (val < 1024.0) return [NSString stringWithFormat:@"%.1f MB", val];
    val /= 1024.0;
    return [NSString stringWithFormat:@"%.2f GB", val];
}

- (NSDate *)modificationDate
{
    if (!valid) return nil;
    if (!modDate) modDate = [[NSDate alloc] initWithTimeIntervalSince1970:modTimestamp];
    return modDate;
}

- (NSDate *)creationDate
{
    if (!valid) return nil;
    if (!crDate) crDate = [[NSDate alloc] initWithTimeIntervalSince1970:crTimestamp];
    return crDate;
}

- (NSString *)modDateDescription { return lmFormatFSNodeDate([self modificationDate]); }
- (NSString *)crDateDescription { return lmFormatFSNodeDate([self creationDate]); }

- (unsigned long)posixPermissions { return valid ? (unsigned long)(stMode & 07777) : 0UL; }
- (unsigned long)permissions { return [self posixPermissions]; }

- (NSString *)symbolicPermissions
{
    unsigned long mode = [self posixPermissions];
    char text[] = "rwxrwxrwx";
    for (int i = 0; i < 9; i++) {
        if (!(mode & (0400 >> i))) text[i] = '-';
    }
    if (mode & 04000) text[2] = (mode & 0100) ? 's' : 'S';
    if (mode & 02000) text[5] = (mode & 0010) ? 's' : 'S';
    if (mode & 01000) text[8] = (mode & 0001) ? 't' : 'T';
    return [NSString stringWithUTF8String:text];
}

- (NSString *)owner
{
    if (!valid) return nil;
    if (!ownerLookedUp) {
        ownerLookedUp = YES;
        ownerName = [lmLookupUserName(uid) copy];
    }
    return ownerName;
}

- (NSNumber *)ownerId
{
    if (!valid) return nil;
    if (!ownerIdNum) ownerIdNum = [[NSNumber alloc] initWithUnsignedLong:(unsigned long)uid];
    return ownerIdNum;
}

- (NSString *)group
{
    if (!valid) return nil;
    if (!groupLookedUp) {
        groupLookedUp = YES;
        groupName = [lmLookupGroupName(gid) copy];
    }
    return groupName;
}

- (NSNumber *)groupId
{
    if (!valid) return nil;
    if (!groupIdNum) groupIdNum = [[NSNumber alloc] initWithUnsignedLong:(unsigned long)gid];
    return groupIdNum;
}

- (NSString *)fileType
{
    if (!valid) return NSFileTypeUnknown;
    if (S_ISDIR(stMode)) return NSFileTypeDirectory;
    if (S_ISREG(stMode)) return NSFileTypeRegular;
    if (S_ISLNK(stMode)) return NSFileTypeSymbolicLink;
    if (S_ISSOCK(stMode)) return NSFileTypeSocket;
    if (S_ISCHR(stMode)) return NSFileTypeCharacterSpecial;
    if (S_ISBLK(stMode)) return NSFileTypeBlockSpecial;
    return NSFileTypeUnknown;
}

- (NSString *)typeDescription
{
    if (!valid) return @"Unknown";
    if (S_ISDIR(stMode)) return @"Folder";
    if (S_ISREG(stMode)) return @"Plain file";
    if (S_ISLNK(stMode)) return @"Symbolic link";
    if (S_ISSOCK(stMode)) return @"Socket";
    if (S_ISCHR(stMode)) return @"Character device";
    if (S_ISBLK(stMode)) return @"Block device";
    if (S_ISFIFO(stMode)) return @"FIFO";
    return @"Unknown";
}

- (NSArray *)subNodeNames
{
    if (![self isDirectory]) return [NSArray array];
    if (virtualArchiveNode) {
        LMArchiveIndex *idx = [LMArchiveIndex indexForArchiveAtPath:virtualArchiveFile error:NULL];
        if (!idx) return [NSArray array];
        NSArray *entries = [idx entriesInDirectory:virtualArchiveInner includeHidden:YES];
        NSMutableArray *names = [NSMutableArray arrayWithCapacity:[entries count]];
        for (LMArchiveEntry *e in entries) {
            if ([e name]) [names addObject:[e name]];
        }
        return names;
    }
    const char *cpath = [path fileSystemRepresentation];
    if (!cpath) return [NSArray array];
    DIR *dir = opendir(cpath);
    if (!dir) return [NSArray array];
    NSMutableArray *names = [NSMutableArray array];
    NSFileManager *fm = [NSFileManager defaultManager];
    struct dirent *ent;
    while ((ent = readdir(dir)) != NULL) {
        if (strcmp(ent->d_name, ".") == 0 || strcmp(ent->d_name, "..") == 0) continue;
        NSString *entry = [fm stringWithFileSystemRepresentation:ent->d_name length:strlen(ent->d_name)];
        if ([entry length]) [names addObject:entry];
    }
    closedir(dir);
    return names;
}

- (NSArray *)subNodes
{
    if (![self isDirectory]) return [NSArray array];
    if (virtualArchiveNode) {
        LMArchiveIndex *idx = [LMArchiveIndex indexForArchiveAtPath:virtualArchiveFile error:NULL];
        if (!idx) return [NSArray array];
        NSArray *entries = [idx entriesInDirectory:virtualArchiveInner includeHidden:YES];
        NSMutableArray *nodes = [NSMutableArray arrayWithCapacity:[entries count]];
        for (LMArchiveEntry *e in entries) {
            LMFSNode *node = [[LMFSNode alloc] initWithPath:[e virtualPath]];
            if (node) {
                if ([node isValid]) [nodes addObject:node];
                [node release];
            }
        }
        return nodes;
    }
    NSArray *names = [self subNodeNames];
    if (![names count]) return [NSArray array];
    NSMutableArray *nodes = [NSMutableArray arrayWithCapacity:[names count]];
    for (NSString *entry in names) {
        NSString *full = [path stringByAppendingPathComponent:entry];
        LMFSNode *node = [[LMFSNode alloc] initWithPath:full];
        if (node) {
            if ([node isValid]) [nodes addObject:node];
            [node release];
        }
    }
    return nodes;
}

- (BOOL)isEqualToNode:(LMFSNode *)anode
{
    if (anode == self) return YES;
    if (!anode || ![anode isKindOfClass:[LMFSNode class]]) return NO;
    return [path isEqualToString:[anode path]];
}

- (BOOL)isEqual:(id)other
{
    if (other == self) return YES;
    if (![other isKindOfClass:[LMFSNode class]]) return NO;
    return [path isEqualToString:[(LMFSNode *)other path]];
}

- (NSUInteger)hash
{
    return [path hash];
}

- (NSComparisonResult)compareAccordingToName:(LMFSNode *)aNode
{
    return [name caseInsensitiveCompare:[aNode name]];
}

- (NSString *)description
{
    return [NSString stringWithFormat:@"<%@ %p: %@>", NSStringFromClass([self class]), self, path];
}

@end
