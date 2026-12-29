// SPDX-License-Identifier: GPL-2.0-or-later
// Self-contained POSIX + Foundation implementation for LMFSNode.
#pragma once
#import "LMFSNode.h"
#import "../kit/LumenArchive.inc"
#import "../kit/LumenFormats.h"
#import "../kit/LumenDisk.inc"
#import "../kit/LumenWaiting.h"
#import "../kit/LumenNames.h"
#import "../kit/LumenPhoto.h"
#import "../kit/LumenPrivate.h"
#include <dirent.h>
#include <errno.h>
#include <glib.h>
#include <grp.h>
#include <pthread.h>
#include <pwd.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>
#include <unistd.h>

static id lmFSStatWork(NSString *path, id context, LMDiskAsk *ask);
static id lmFSListWork(NSString *path, id context, LMDiskAsk *ask);
static id lmFSReachWork(NSString *path, id context, LMDiskAsk *ask);

@interface LMFSNode (Reading)
- (instancetype)initReadingPath:(NSString *)apath;
- (instancetype)initPendingPath:(NSString *)apath;
- (instancetype)initAbsentPath:(NSString *)apath;
- (instancetype)initInFolder:(NSString *)folder name:(NSString *)entry type:(unsigned char)type;
- (void)takeStat:(const struct stat *)st;
- (BOOL)kindKnown;
@end

static LMFSNode *lmFSNodeFromListing(NSString *clean);

static pthread_mutex_t lmFSNodeCacheLock = PTHREAD_MUTEX_INITIALIZER;
static NSMutableDictionary *lmFSNodeOwnerCache = nil;
static NSMutableDictionary *lmFSNodeGroupCache = nil;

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
    return LMFormatDateTime(date, nil, LMDateYear);
}

// Spaces enough to push an ending out of sight are drawn together.
static NSString *lmFSShownName(NSString *name)
{
    NSString *plain = LMNameWithoutMarks(name);
    NSRange gap;
    while ((gap = [plain rangeOfString:@"    "]).length) {
        while (NSMaxRange(gap) < [plain length] && [plain characterAtIndex:NSMaxRange(gap)] == ' ') gap.length++;
        plain = [plain stringByReplacingCharactersInRange:gap withString:@" … "];
    }
    return plain;
}

// A program that is named like a document, or a name that hides its ending.
// Marks that only keep an Arabic or Hebrew name in order are no trick.
static BOOL lmFSNameMisleads(NSString *name, NSString *shown)
{
    static NSSet *programs, *documents;
    if (!documents) {
        programs = [[NSSet alloc] initWithObjects:@"desktop",@"sh",@"run",@"bin",@"appimage",@"deb",@"rpm",@"py",@"pl",@"js",@"jar",
            @"exe",@"msi",@"com",@"scr",@"pif",@"bat",@"cmd",@"vbs",@"ps1",@"hta",@"lnk",nil];
        documents = [[NSSet alloc] initWithObjects:@"jpg",@"jpeg",@"png",@"gif",@"heic",@"webp",@"tif",@"tiff",@"bmp",@"svg",@"pdf",@"txt",@"rtf",
            @"doc",@"docx",@"odt",@"xls",@"xlsx",@"ods",@"ppt",@"pptx",@"odp",@"csv",@"mp3",@"m4a",@"wav",@"flac",@"ogg",
            @"mp4",@"mov",@"avi",@"mkv",@"webm",@"zip",nil];
    }
    if (![shown isEqualToString:name]) {
        if ([shown rangeOfString:@" … "].length && ![name rangeOfString:@" … "].length) return YES;
        for (NSUInteger i = 0; i < [name length]; i++) {
            unichar c = [name characterAtIndex:i];
            if (LMNameMarkHides(c) && c != 0x061c && c != 0x200e && c != 0x200f) return YES;
        }
    }
    return [programs containsObject:[[shown pathExtension] lowercaseString]] &&
        [documents containsObject:[[[shown stringByDeletingPathExtension] pathExtension] lowercaseString]];
}

@implementation LMFSNode

+ (instancetype)nodeWithPath:(NSString *)apath
{
    return [[[self alloc] initWithPath:apath] autorelease];
}

// On the main thread the disk is asked through LMDisk and may not have
// answered: the node is then the last one known for this path, or pending.
- (instancetype)initWithPath:(NSString *)apath
{
    if (![NSThread isMainThread]) return [self initReadingPath:apath];
    [self release];
    if (![apath isKindOfClass:[NSString class]] || ![apath length]) return nil;
    NSString *clean = [apath stringByStandardizingPath];
    if (![clean length]) clean = apath;
    LMDiskAsk *ask = [[LMDisk shared] ask:@"stat" path:clean context:nil work:lmFSStatWork];
    LMFSNode *node = [ask answer];
    // Late: its folder may have said already, as a listing names every entry.
    if (![ask isFinished]) node = lmFSNodeFromListing(clean) ?: node;
    if (!node) node = [[[LMFSNode alloc] initPendingPath:clean] autorelease];
    return [node retain];
}

- (instancetype)initPendingPath:(NSString *)clean
{
    if (!(self = [super init])) return nil;
    NSString *arcFile = nil, *arcInner = nil;
    if (LMArchiveParseVirtualPath(clean, &arcFile, &arcInner)) {
        virtualArchiveNode = YES;
        virtualArchiveFile = [arcFile copy];
        virtualArchiveInner = [(arcInner ?: @"") copy];
        name = [([arcInner length] ? [arcInner lastPathComponent] : [arcFile lastPathComponent]) copy];
        NSString *pInner = [arcInner stringByDeletingLastPathComponent];
        if ([pInner isEqualToString:@"."] || [pInner isEqualToString:arcInner]) pInner = @"";
        parentPath = [([arcInner length] ? LMArchiveVirtualPath(arcFile, pInner) : [arcFile stringByDeletingLastPathComponent]) copy];
    } else {
        name = [([clean isEqualToString:@"/"] ? @"/" : [clean lastPathComponent]) copy];
        parentPath = [([clean isEqualToString:@"/"] ? @"/" : [clean stringByDeletingLastPathComponent]) copy];
    }
    path = [clean copy];
    pending = YES;
    reach = -1;
    return self;
}

// Known not to be there: its folder was listed and does not name it.
- (instancetype)initAbsentPath:(NSString *)clean
{
    if ((self = [self initPendingPath:clean])) { pending = NO; failure = ENOENT; }
    return self;
}

// One entry of a listing before its details are read: the folder says its
// name and, on most filesystems, what kind of thing it is.
- (instancetype)initInFolder:(NSString *)folder name:(NSString *)entry type:(unsigned char)type
{
    if (!(self = [super init])) return nil;
    path = [[folder stringByAppendingPathComponent:entry] copy];
    name = [entry copy];
    parentPath = [folder copy];
    valid = sketch = YES;
    stMode = (mode_t)type << 12;
    reach = -1;
    return self;
}

- (BOOL)kindKnown { return (stMode & S_IFMT) != 0; }

- (void)takeStat:(const struct stat *)st
{
    valid = YES;
    sketch = NO;
    stMode = st->st_mode;
    uid = st->st_uid;
    gid = st->st_gid;
    fileSize = (st->st_size >= 0) ? (unsigned long long)st->st_size : 0ULL;
    modTimestamp = (NSTimeInterval)st->st_mtim.tv_sec + (NSTimeInterval)st->st_mtim.tv_nsec * 1e-9;
    crTimestamp = (NSTimeInterval)st->st_ctim.tv_sec + (NSTimeInterval)st->st_ctim.tv_nsec * 1e-9;
}

// Reads the disk on the calling thread.
- (instancetype)initReadingPath:(NSString *)apath
{
    self = [super init];
    if (!self) return nil;
    if (![apath isKindOfClass:[NSString class]] || ![apath length]) {
        [self release];
        return nil;
    }
    reach = -1;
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
        [self takeStat:&st];
        if (S_ISLNK(st.st_mode) && stat(cpath, &st) == 0) targetMode = st.st_mode;
    } else failure = cpath ? errno : EINVAL;
    return self;
}

- (void)dealloc
{
    [path release];
    [name release];
    [shownName release];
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
- (NSString *)shownName
{
    if (!shownName) {
        NSString *made = [lmFSShownName(name) copy];
        if (!__sync_bool_compare_and_swap(&shownName, nil, made)) [made release];
    }
    return shownName;
}
- (BOOL)nameMisleads { return ![self isDirectory] && lmFSNameMisleads(name, [self shownName]); }
- (NSString *)lastPathComponent { return name; }
- (NSString *)parentPath { return parentPath; }
- (NSString *)fileExtension { return [name pathExtension]; }

- (BOOL)isValid { return valid; }
- (BOOL)isPending { return pending; }
- (BOOL)awaitsDetails { return sketch; }
- (int)failure { return failure; }
- (BOOL)leadsSomewhere { return valid && (!S_ISLNK(stMode) || targetMode); }
- (BOOL)leadsToDirectory { return valid && (S_ISLNK(stMode) ? S_ISDIR(targetMode) : S_ISDIR(stMode)); }
- (BOOL)isDirectory { return valid && S_ISDIR(stMode); }
- (BOOL)isPlain { return valid && S_ISREG(stMode); }
- (BOOL)isLink { return valid && S_ISLNK(stMode); }
- (BOOL)isSocket { return valid && S_ISSOCK(stMode); }
- (BOOL)isCharspecial { return valid && S_ISCHR(stMode); }
- (BOOL)isBlockspecial { return valid && S_ISBLK(stMode); }
- (BOOL)isFifo { return valid && S_ISFIFO(stMode); }

// What access(2) says, asked once per node. While the place has not said,
// the answer is read off the permission bits, which is right for an owner.
- (int)reach
{
    if (reach >= 0 || !valid || virtualArchiveNode) return reach;
    if (![NSThread isMainThread]) {
        reach = [lmFSReachWork(path, nil, nil) intValue];
        return reach;
    }
    LMDiskAsk *ask = [[LMDisk shared] ask:@"reach" path:path context:nil work:lmFSReachWork];
    if ([ask isFinished]) return reach = [[ask answer] intValue];
    if ([ask answer]) return [[ask answer] intValue];
    // Only its name is known so far. It is refused once its place says so, not before.
    if (sketch) return 15;
    BOOL mine = uid == geteuid();
    int bits = mine ? (stMode >> 6) & 7 : stMode & 7;
    return bits | 8;
}

- (BOOL)isReadable
{
    if (!valid) return NO;
    if (virtualArchiveNode) return YES;
    return ([self reach] & 4) != 0;
}

- (BOOL)isWritable
{
    if (!valid || virtualArchiveNode) return NO;
    return ([self reach] & 2) != 0;
}

- (BOOL)isExecutable
{
    if (!valid) return NO;
    if (virtualArchiveNode) return (stMode & 0111) != 0;
    return ([self reach] & 1) != 0;
}

- (BOOL)isDeletable
{
    if (!valid || virtualArchiveNode || [path isEqualToString:@"/"]) return NO;
    return ([self reach] & 8) != 0;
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
    if (!valid || sketch || [self isDirectory]) return @"—";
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
    if (!valid || sketch) return nil;
    if (!modDate) modDate = [[NSDate alloc] initWithTimeIntervalSince1970:modTimestamp];
    return modDate;
}

- (NSDate *)creationDate
{
    if (!valid || sketch) return nil;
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
    return [[self subNodes] valueForKey:@"name"];
}

- (NSArray *)subNodes
{
    if (![self isDirectory]) return [NSArray array];
    return [LMFSNode nodesInFolder:path];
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

// The parts that are text stay as they are. The other bytes are read as an
// older Windows wrote them, which is where most such names come from.
NSString *LMFSReadableName(const char *raw)
{
    NSMutableString *name = [NSMutableString string];
    const char *rest = raw, *end;
    while (*rest) {
        BOOL valid = g_utf8_validate(rest, -1, &end);
        if (end > rest) {
            NSString *text = [[NSString alloc] initWithBytes:rest length:(NSUInteger)(end - rest) encoding:NSUTF8StringEncoding];
            [name appendString:text ?: @"_"];
            [text release];
        }
        if (valid) break;
        NSString *letter = [[NSString alloc] initWithBytes:end length:1 encoding:NSWindowsCP1252StringEncoding];
        unichar c = [letter length] ? [letter characterAtIndex:0] : 0;
        [name appendString:c < 160 && c >= 127 ? @"_" : c ? letter : @"_"];
        [letter release];
        rest = end + 1;
    }
    return name;
}

@implementation LMFSListing
- (void)dealloc { [nodes release]; [byName release]; [unreadable release]; [super dealloc]; }
// Main thread only.
- (LMFSNode *)nodeNamed:(NSString *)entry
{
    if (!byName) byName = [[NSDictionary alloc] initWithObjects:nodes forKeys:[nodes valueForKey:@"name"]];
    return [byName objectForKey:entry];
}
+ (LMFSListing *)listing:(NSArray *)found complete:(BOOL)done
{
    LMFSListing *listing = [[self new] autorelease];
    listing->nodes = [found copy];
    listing->complete = done;
    return listing;
}
@end

// ---- On a reader thread ------------------------------------------------------

static id lmFSStatWork(NSString *path, id context, LMDiskAsk *ask)
{
    (void)context;
    LMFSNode *node = [[[LMFSNode alloc] initReadingPath:path] autorelease];
    if (![node isValid] && [node failure] && [node failure] != ENOENT) [ask fail:[node failure] reason:nil];
    return node;
}

static id lmFSReachWork(NSString *path, id context, LMDiskAsk *ask)
{
    (void)context; (void)ask;
    const char *cpath = [path fileSystemRepresentation];
    const char *parent = [[path stringByDeletingLastPathComponent] fileSystemRepresentation];
    int bits = 0;
    if (cpath && access(cpath, R_OK) == 0) bits |= 4;
    if (cpath && access(cpath, W_OK) == 0) bits |= 2;
    if (cpath && access(cpath, X_OK) == 0) bits |= 1;
    if (parent && access(parent, W_OK | X_OK) == 0) bits |= 8;
    return [NSNumber numberWithInt:bits];
}

typedef struct {
    int folder;                  // The open folder, so each entry is found by name.
    char **names;
    struct stat *stats;
    signed char *results;        // 0 not read yet, 1 read, -1 refused
    size_t count;
    volatile size_t next, done;
    volatile BOOL stop;
    LMDiskAsk *ask;
} LMFSStats;

static void *lmFSStatSome(void *arg)
{
    LMFSStats *job = arg;
    for (;;) {
        size_t i = __sync_fetch_and_add(&job->next, 1);
        if (i >= job->count || job->stop || [job->ask isCancelled]) break;
        job->results[i] = fstatat(job->folder, job->names[i], &job->stats[i], AT_SYMLINK_NOFOLLOW) == 0 ? 1 : -1;
        __sync_fetch_and_add(&job->done, 1);
    }
    return NULL;
}

static double lmFSClock(void)
{
    struct timespec t;
    clock_gettime(CLOCK_MONOTONIC, &t);
    return t.tv_sec + t.tv_nsec / 1e9;
}

// Reads a folder: first the names, then the details of each entry. A place
// that answers late gets the names shown as soon as they are known and the
// details read several at a time, handed over as they come.
static id lmFSListWork(NSString *path, id context, LMDiskAsk *ask)
{
    (void)context;
    NSString *arcFile = nil, *arcInner = nil;
    if (LMArchiveParseVirtualPath(path, &arcFile, &arcInner)) {
        NSString *reason = nil;
        LMArchiveIndex *idx = [LMArchiveIndex indexForArchiveAtPath:arcFile error:&reason];
        if (!idx) { [ask fail:EIO reason:reason]; return nil; }
        NSMutableArray *nodes = [NSMutableArray array];
        for (LMArchiveEntry *e in [idx entriesInDirectory:(arcInner ?: @"") includeHidden:YES]) {
            LMFSNode *node = [[[LMFSNode alloc] initReadingPath:[e virtualPath]] autorelease];
            if ([node isValid]) [nodes addObject:node];
        }
        return [LMFSListing listing:nodes complete:YES];
    }
    const char *cpath = [path fileSystemRepresentation];
    double began = lmFSClock();
    DIR *dir = cpath ? opendir(cpath) : NULL;
    if (!dir) { [ask fail:(cpath ? errno : EINVAL) reason:nil]; return nil; }
    NSFileManager *fm = [NSFileManager defaultManager];
    NSMutableArray *nodes = [NSMutableArray array], *unreadable = [NSMutableArray array];
    size_t room = 256, count = 0;
    char **names = malloc(room * sizeof *names);
    struct dirent *ent;
    errno = 0;
    while ((ent = readdir(dir)) != NULL) {
        if (strcmp(ent->d_name, ".") == 0 || strcmp(ent->d_name, "..") == 0) continue;
        NSString *entry = [fm stringWithFileSystemRepresentation:ent->d_name length:strlen(ent->d_name)];
        if (![entry length]) {
            // A path is text everywhere else, so nothing could open this one.
            [unreadable addObject:LMFSReadableName(ent->d_name)];
            errno = 0;
            continue;
        }
        if (count == room) names = realloc(names, (room *= 2) * sizeof *names);
        names[count++] = strdup(ent->d_name);
        [nodes addObject:[[[LMFSNode alloc] initInFolder:path name:entry type:ent->d_type] autorelease]];
        errno = 0;
    }
    int refused = errno;
    LMFSStats job = { dirfd(dir), names, calloc(count ? count : 1, sizeof(struct stat)),
                      calloc(count ? count : 1, 1), count, 0, 0, NO, ask };
    // Late already: show the names now. Entries of unknown kind wait for their details.
    BOOL late = lmFSClock() - began > LMDiskGrace, handed = NO;
    if (late && count && !refused) {
        NSMutableArray *known = [NSMutableArray array];
        for (LMFSNode *node in nodes) if ([node kindKnown]) [known addObject:node];
        [ask publish:[LMFSListing listing:known complete:NO]];
        handed = YES;
    }
    // The first entry tells whether details come quickly here.
    pthread_t helpers[5];
    int helping = 0;
    double first = lmFSClock();
    if (count && !refused) {
        size_t i = __sync_fetch_and_add(&job.next, 1);
        job.results[i] = fstatat(job.folder, names[i], &job.stats[i], AT_SYMLINK_NOFOLLOW) == 0 ? 1 : -1;
        job.done = 1;
    }
    if (!refused && count > 1 && (late || lmFSClock() - first > 0.02)) {
        for (; helping < 5 && (size_t)helping + 1 < count; helping++)
            if (pthread_create(&helpers[helping], NULL, lmFSStatSome, &job)) break;
    }
    if (helping) {
        // Hand over what has arrived a few times a second.
        size_t shown = 0;
        while (job.done < count && !(job.stop = [ask isCancelled])) {
            usleep(150000);
            if (job.done == shown) continue;
            shown = job.done;
            NSMutableArray *sofar = [NSMutableArray arrayWithCapacity:count];
            for (size_t i = 0; i < count; i++) {
                LMFSNode *node = [nodes objectAtIndex:i];
                if (job.results[i] > 0 && [node awaitsDetails]) {
                    LMFSNode *full = [[[LMFSNode alloc] initInFolder:path name:[node name] type:0] autorelease];
                    [full takeStat:&job.stats[i]];
                    [nodes replaceObjectAtIndex:i withObject:(node = full)];
                }
                if (job.results[i] >= 0 && [node kindKnown]) [sofar addObject:node];
            }
            [ask publish:[LMFSListing listing:sofar complete:NO]];
            handed = YES;
        }
        for (int i = 0; i < helping; i++) pthread_join(helpers[i], NULL);
    } else if (!refused) {
        lmFSStatSome(&job);
    }
    NSMutableArray *all = [NSMutableArray arrayWithCapacity:count];
    for (size_t i = 0; i < count; i++) {
        LMFSNode *node = [nodes objectAtIndex:i];
        if (job.results[i] > 0 && [node awaitsDetails]) {
            // A node already handed to the main thread is never changed under it.
            if (handed) node = [[[LMFSNode alloc] initInFolder:path name:[node name] type:0] autorelease];
            [node takeStat:&job.stats[i]];
        }
        if (job.results[i] > 0) [all addObject:node];
        free(names[i]);
    }
    free(names); free(job.stats); free(job.results);
    closedir(dir);
    if (refused) { [ask fail:refused reason:nil]; return nil; }
    LMFSListing *listing = [LMFSListing listing:all complete:YES];
    listing->unreadable = [unreadable copy];
    return listing;
}

static id lmFSRealWork(NSString *path, id context, LMDiskAsk *ask)
{
    (void)context; (void)ask;
    return [path stringByResolvingSymlinksInPath];
}

static id lmFSDataWork(NSString *path, id context, LMDiskAsk *ask)
{
    unsigned long long limit = [context unsignedLongLongValue];
    NSString *arcFile = nil, *arcInner = nil;
    if (LMArchiveParseVirtualPath(path, &arcFile, &arcInner)) {
        NSString *reason = nil;
        LMArchiveIndex *idx = [arcInner length] ? [LMArchiveIndex indexForArchiveAtPath:arcFile error:&reason] : nil;
        NSData *data = [idx dataForEntryAtInnerPath:arcInner maxBytes:limit error:&reason];
        if (!data) [ask fail:EIO reason:reason];
        return data;
    }
    const char *cpath = [path fileSystemRepresentation];
    struct stat st;
    if (!cpath || stat(cpath, &st) != 0) { [ask fail:(cpath ? errno : EINVAL) reason:nil]; return nil; }
    if (!S_ISREG(st.st_mode) || (unsigned long long)st.st_size > limit) { [ask fail:EFBIG reason:nil]; return nil; }
    NSData *data = [NSData dataWithContentsOfFile:path];
    if (!data) [ask fail:EIO reason:nil];
    return data;
}

static id lmFSArchiveWork(NSString *path, id context, LMDiskAsk *ask)
{
    (void)context;
    NSString *reason = nil;
    LMArchiveIndex *idx = [LMArchiveIndex indexForArchiveAtPath:path error:&reason];
    if (!idx) [ask fail:EIO reason:reason];
    return idx;
}

// ---- On the main thread --------------------------------------------------------

// What the listing of its folder says about a path: the entry, a node that
// says nothing is there when a whole listing does not name it, or nil when
// the folder has not been listed.
static LMFSNode *lmFSNodeFromListing(NSString *clean)
{
    NSString *folder = [clean stringByDeletingLastPathComponent];
    if (![folder length] || [folder isEqualToString:clean]) return nil;
    LMDiskAsk *listed = [[LMDisk shared] known:@"list" path:folder];
    LMFSListing *listing = [listed answer];
    if (!listing) return nil;
    LMFSNode *node = [listing nodeNamed:[clean lastPathComponent]];
    if (node || ![listed isFinished] || [listed isOutdated] || !listing->complete) return node;
    return [[[LMFSNode alloc] initAbsentPath:clean] autorelease];
}

@implementation LMFSNode (Folders)
+ (NSArray *)nodesInFolder:(NSString *)folder again:(BOOL)again
{
    if (![folder length]) return [NSArray array];
    NSString *clean = [folder stringByStandardizingPath];
    LMDisk *disk = [LMDisk shared];
    LMDiskAsk *ask = again ? [disk askAgain:@"list" path:clean context:nil work:lmFSListWork]
                           : [disk ask:@"list" path:clean context:nil work:lmFSListWork];
    LMFSListing *listing = [ask answer];
    return listing ? listing->nodes : [NSArray array];
}
+ (NSArray *)nodesInFolder:(NSString *)folder { return [self nodesInFolder:folder again:NO]; }
+ (NSArray *)nodesInFolderAgain:(NSString *)folder { return [self nodesInFolder:folder again:YES]; }

+ (LMFSFolderState)stateOfFolder:(NSString *)folder
{
    LMFSFolderState state = { NO, NO, NO, 0, 0, 0, 0 };
    if (![folder length]) return state;
    LMDiskAsk *ask = [[LMDisk shared] known:@"list" path:[folder stringByStandardizingPath]];
    if (!ask) return state;
    LMFSListing *listing = [ask answer];
    state.arrived = listing ? [listing->nodes count] : 0;
    state.unreadable = listing ? [listing->unreadable count] : 0;
    state.loading = ![ask isFinished];
    state.refreshing = [ask isRefreshing];
    state.failure = [ask isFinished] ? [ask failureCode] : 0;
    state.waited = [ask waited];
    state.silent = state.loading && state.waited >= LMDiskSilence;
    return state;
}

+ (NSArray *)unreadableInFolder:(NSString *)folder
{
    LMFSListing *listing = [[[LMDisk shared] known:@"list" path:[folder stringByStandardizingPath]] answer];
    return listing ? listing->unreadable : nil;
}
@end

NSString *LMFSReal(NSString *path)
{
    if (![path length]) return path;
    if (![NSThread isMainThread]) return [path stringByResolvingSymlinksInPath];
    // An entry of a folder just listed that is no link resolves with its folder.
    NSString *clean = [path stringByStandardizingPath];
    NSString *folder = [clean stringByDeletingLastPathComponent];
    LMDisk *disk = [LMDisk shared];
    if ([folder length] > 1 && ![folder isEqualToString:clean]) {
        LMFSListing *listing = [[disk known:@"list" path:folder] answer];
        LMFSNode *entry = [listing nodeNamed:[clean lastPathComponent]];
        if (entry && ![entry isLink]) return [LMFSReal(folder) stringByAppendingPathComponent:[clean lastPathComponent]];
    }
    // The same path is asked for many times within one redraw.
    LMDiskAsk *lately = [disk known:@"real" path:clean];
    if ([lately isFinished] && [lately answer] && lmDiskNow() - lately->ended < 1.0) return [lately answer];
    LMDiskAsk *ask = [disk ask:@"real" path:clean context:nil work:lmFSRealWork];
    return [ask answer] ?: clean;
}

BOOL LMFSExists(NSString *path, BOOL *isDirectory)
{
    if (isDirectory) *isDirectory = NO;
    if (![path length]) return NO;
    LMFSNode *node = [LMFSNode nodeWithPath:path];
    if (![node leadsSomewhere]) return NO;
    if (isDirectory) *isDirectory = [node leadsToDirectory];
    return YES;
}

BOOL LMFSUnknown(NSString *path)
{
    return [path length] && [[LMFSNode nodeWithPath:path] isPending];
}

// ---- What a preview was made of ------------------------------------------------

// The last few previews, so that going back to one shows it at once. Pictures
// are kept as small as they are shown (LumenPhoto.h) and texts are short. The
// oldest go first, and one whose file has changed is made again.
static const long LMFSPictureEdge = 2048;
static const NSUInteger LMFSKeptBytes = 64 << 20;

@interface LMFSKept : NSObject {
@public
    NSString *path, *stamp;
    NSData *bytes;       // still to be decoded, or the preview itself
    NSImage *picture;    // nil when it is no picture
    NSUInteger cost;
    NSConditionLock *made;
}
@end
@implementation LMFSKept
- (void)dealloc
{
    [path release]; [stamp release]; [bytes release]; [picture release]; [made release];
    [super dealloc];
}
@end

// Main thread only, but for -decode:. A photo takes longer to decode than a
// disk should take to answer, so it is not work for LMDisk, which would take
// the disk for a slow one. One is decoded at a time, since each needs a
// hundred megabytes while it lasts, and of those asked for meanwhile only the
// last is still wanted.
@interface LMFSPreviews : NSObject {
@public
    NSMutableArray *kept;      // LMFSKept, the most recent last
    LMFSKept *decoding, *next;
    LMDiskAsk *awaited;        // bytes a late disk has still to hand over
    NSUInteger bytes;
}
@end

@implementation LMFSPreviews
+ (LMFSPreviews *)shared
{
    static LMFSPreviews *shared;
    if (!shared) {
        shared = [self new];
        shared->kept = [NSMutableArray new];
    }
    return shared;
}

// What the file is now, as its folder says. A preview made of another is not of use.
static NSString *lmFSPreviewStamp(NSString *path)
{
    LMFSNode *node = [LMFSNode nodeWithPath:path];
    NSString *archive = [node isVirtualArchiveEntry] ? [node virtualArchiveFilePath] : nil;
    return [NSString stringWithFormat:@"%llu %.6f %@", [node fileSize],
        [[node modificationDate] timeIntervalSinceReferenceDate], archive ? lmFSPreviewStamp(archive) : @""];
}

- (LMFSKept *)keptAt:(NSString *)path stamp:(NSString *)stamp
{
    for (LMFSKept *each in [kept reverseObjectEnumerator]) {
        if (![each->path isEqual:path]) continue;
        [[each retain] autorelease];
        [kept removeObjectIdenticalTo:each];
        if (![each->stamp isEqual:stamp]) { bytes -= each->cost; return nil; }
        [kept addObject:each];
        return each;
    }
    return nil;
}

- (void)keep:(LMFSKept *)one
{
    [self keptAt:one->path stamp:nil];
    [kept addObject:one];
    bytes += one->cost;
    // Hundreds of files that are no picture cost little and need an end too.
    while ([kept count] > 1 && (bytes > LMFSKeptBytes || [kept count] > 256)) {
        bytes -= ((LMFSKept *)[kept objectAtIndex:0])->cost;
        [kept removeObjectAtIndex:0];
    }
}

- (void)decode:(LMFSKept *)one
{
    NSAutoreleasePool *pool = [NSAutoreleasePool new];
    @try {
        one->picture = [LMPhotoMake(one->bytes, LMFSPictureEdge, NULL) retain];
        for (NSImageRep *rep in [one->picture representations])
            one->cost += (NSUInteger)([rep pixelsWide] * [rep pixelsHigh] * ([rep hasAlpha] ? 4 : 3));
    }
    @catch (NSException *problem) { NSLog(@"Files: no preview: %@", problem); }
    [one->bytes release]; one->bytes = nil;
    [pool drain];
    [one->made lock];
    [one->made unlockWithCondition:1];
    [self performSelectorOnMainThread:@selector(decoded:) withObject:one waitUntilDone:NO];
}

- (void)start:(LMFSKept *)one
{
    decoding = [one retain];
    [NSThread detachNewThreadSelector:@selector(decode:) toTarget:self withObject:one];
}

- (void)take:(LMFSKept *)one
{
    if (decoding != one) return;
    LMFSKept *after = [next autorelease];
    next = nil;
    [self keep:one];
    [decoding release];
    decoding = nil;
    if (after) [self start:after];
}

- (void)decoded:(LMFSKept *)one
{
    if (decoding != one) return;       // It was waited for.
    [self take:one];
    [[NSNotificationCenter defaultCenter] postNotificationName:LMDiskDidAnswerNotification object:nil];
}
@end

// The bytes of a file for a preview, once its disk has handed them over. The
// disk remembers nothing of them: they are large, and each is asked for once.
static NSData *lmFSTakeBytes(NSString *path, unsigned long long limit, BOOL *pending)
{
    LMDisk *disk = [LMDisk shared];
    LMFSPreviews *previews = [LMFSPreviews shared];
    LMDiskAsk *ask = [disk ask:@"data" path:path context:[NSNumber numberWithUnsignedLongLong:limit] work:lmFSDataWork];
    // Nobody looks at the one before any more.
    if (previews->awaited != ask) [disk letGo:previews->awaited];
    [previews->awaited autorelease];
    previews->awaited = nil;
    *pending = ![ask isFinished];
    if (*pending) { previews->awaited = [ask retain]; return nil; }
    NSData *data = [ask answer];
    [disk letGo:ask];
    return data;
}

NSData *LMFSData(NSString *path, unsigned long long limit, BOOL *pending)
{
    BOOL late = NO;
    if (pending) *pending = NO;
    if (![path length]) return nil;
    path = [path stringByStandardizingPath];
    LMFSPreviews *previews = [LMFSPreviews shared];
    NSString *stamp = lmFSPreviewStamp(path);
    LMFSKept *one = [previews keptAt:path stamp:stamp];
    if (one && !one->made) return one->bytes;
    NSData *data = lmFSTakeBytes(path, limit, &late);
    if (pending) *pending = late;
    if (!data) return nil;
    one = [[LMFSKept new] autorelease];
    one->path = [path copy];
    one->stamp = [stamp copy];
    one->bytes = [data retain];
    one->cost = [data length];
    [previews keep:one];
    return data;
}

NSImage *LMFSPicture(NSString *path, unsigned long long limit, BOOL *pending)
{
    if (pending) *pending = NO;
    if (![path length]) return nil;
    path = [path stringByStandardizingPath];
    LMFSPreviews *previews = [LMFSPreviews shared];
    NSString *stamp = lmFSPreviewStamp(path);
    LMFSKept *one = [previews keptAt:path stamp:stamp];
    if (one && one->made) return one->picture;
    for (LMFSKept *coming in [NSArray arrayWithObjects:previews->decoding ?: previews->next, previews->next, nil])
        if ([coming->path isEqual:path] && [coming->stamp isEqual:stamp]) one = coming;
    if (!one || !one->made) {
        BOOL late = NO;
        NSData *data = lmFSTakeBytes(path, limit, &late);
        if (pending) *pending = late;
        if (![data length]) return nil;
        one = [[LMFSKept new] autorelease];
        one->path = [path copy];
        one->stamp = [stamp copy];
        one->bytes = [data retain];
        one->made = [[NSConditionLock alloc] initWithCondition:0];
        if (previews->decoding) { [previews->next release]; previews->next = [one retain]; }
        else [previews start:one];
    }
    // A small one is worth a moment's wait, so that nothing flickers. Behind another it is not.
    if (one == previews->decoding && [one->made lockWhenCondition:1 beforeDate:[NSDate dateWithTimeIntervalSinceNow:LMDiskGrace]]) {
        [one->made unlock];
        [[one retain] autorelease];
        [previews take:one];
        return one->picture;
    }
    if (pending) *pending = YES;
    return nil;
}

void LMFSPreparePicture(NSString *path, unsigned long long limit)
{
    path = [path stringByStandardizingPath];
    LMDisk *disk = [LMDisk shared];
    LMFSPreviews *previews = [LMFSPreviews shared];
    if (previews->decoding || previews->awaited || [disk mayAnswerLate:path] || [disk stateOfPath:path] != LMPlacePrompt) return;
    NSString *stamp = lmFSPreviewStamp(path);
    if ([previews keptAt:path stamp:stamp]) return;
    BOOL late = NO;
    NSData *data = lmFSTakeBytes(path, limit, &late);
    if (![data length]) return;
    LMFSKept *one = [[LMFSKept new] autorelease];
    one->path = [path copy];
    one->stamp = [stamp copy];
    one->bytes = [data retain];
    one->made = [[NSConditionLock alloc] initWithCondition:0];
    [previews start:one];
}

LMArchiveIndex *LMFSArchive(NSString *path, NSString **error, BOOL *pending)
{
    if (error) *error = nil;
    if (pending) *pending = NO;
    if (![path length]) return nil;
    LMDiskAsk *ask = [[LMDisk shared] ask:@"archive" path:[path stringByStandardizingPath] context:nil work:lmFSArchiveWork];
    if (pending) *pending = ![ask isFinished];
    if (error && [ask isFinished]) *error = [ask failure];
    return [ask answer];
}
