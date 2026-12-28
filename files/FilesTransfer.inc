// SPDX-License-Identifier: GPL-2.0-or-later
// A transfer captures both ends once. Only the main thread owns the queue,
// selection and presentation. A worker owns a single submitted item.
#include <sys/stat.h>
#include <sys/file.h>
#include <fcntl.h>
#include <gio/gio.h>
#import "FilesDisk.inc"
#import "FilesTree.inc"

static NSString *fileStamp(NSString *path, BOOL identityOnly)
{
    struct stat st;
    if (![path isAbsolutePath] || lstat([path fileSystemRepresentation],&st)) return nil;
    NSString *key = [NSString stringWithFormat:@"%llu-%llu",(unsigned long long)st.st_dev,
        (unsigned long long)st.st_ino];
    if (identityOnly) return key;
    return [key stringByAppendingFormat:@"-%ld-%ld-%ld-%ld-%ld",st.st_size,
        st.st_mtim.tv_sec,st.st_mtim.tv_nsec,st.st_ctim.tv_sec,st.st_ctim.tv_nsec];
}

static BOOL isLinkItself(NSString *path)
{
    struct stat st;
    return !lstat([path fileSystemRepresentation],&st) && S_ISLNK(st.st_mode);
}

static BOOL plainPath(NSString *path)
{
    if (![path isAbsolutePath] || ![[path stringByStandardizingPath] isEqual:path]) return NO;
    char *real = realpath([path fileSystemRepresentation],NULL);
    BOOL valid = real && !strcmp(real,[path fileSystemRepresentation]);
    free(real);
    return valid;
}

// GNUstep file URLs append a slash to directories. Remove just that
// transport suffix so path identity and drag-start revisions still match.
// Never resolve a link or standardize away a traversal for a transfer.
static NSString *droppedPath(NSString *path)
{
    if (![path isKindOfClass:[NSString class]] || ![path isAbsolutePath]) return nil;
    NSString *arcFile = nil, *arcInner = nil;
    if (LMArchiveParseVirtualPath(path, &arcFile, &arcInner)) {
        if (![arcInner length]) return nil;
        LMFSNode *vn = [LMFSNode nodeWithPath:LMArchiveVirtualPath(arcFile, arcInner)];
        return (vn && [vn isValid]) ? [vn path] : nil;
    }
    if ([path length] > 1 && [path hasSuffix:@"/"]) {
        path = [path substringToIndex:[path length]-1];
        struct stat st;
        if (lstat([path fileSystemRepresentation],&st) || !S_ISDIR(st.st_mode)) return nil;
    }
    return path;
}

// Gives an item its name only while that name is free. Shares, online drives
// and some other disks have no such call of their own. There a file is linked
// to its name first, which fails when the name is taken, and anything that
// cannot be linked is renamed once the name has been seen to be free.
static BOOL publishPath(NSString *from, NSString *to)
{
    const char *a = [from fileSystemRepresentation], *b = [to fileSystemRepresentation];
    if (!renameat2(AT_FDCWD,a,AT_FDCWD,b,RENAME_NOREPLACE)) return YES;
    if (errno != EINVAL && errno != ENOSYS && errno != EOPNOTSUPP) return NO;
    struct stat st, taken;
    if (lstat(a,&st)) return NO;
    if (S_ISREG(st.st_mode)) {
        if (!link(a,b)) return !unlink(a) || (unlink(b), NO);
        if (errno == EEXIST) return NO;
    }
    if (!lstat(b,&taken)) { errno = EEXIST; return NO; }
    return errno == ENOENT && !rename(a,b);
}

static NSString *trashFolder(void)
{
    return [[NSString stringWithUTF8String:g_get_user_data_dir()] stringByAppendingPathComponent:@"Trash/files"];
}

// Where something at this path goes: the person's own Trash, or the one a
// drive that is plugged in keeps for them.
static NSArray *trashFolders(NSString *path)
{
    NSMutableArray *folders = [NSMutableArray arrayWithObject:trashFolder()];
    NSString *mount = [[LMDisk shared] placeOfPath:path];
    if ([mount length] > 1) {
        [folders addObject:[mount stringByAppendingFormat:@"/.Trash-%u/files",getuid()]];
        [folders addObject:[mount stringByAppendingFormat:@"/.Trash/%u/files",getuid()]];
    }
    return folders;
}

static NSString *trashInfo(NSString *entry)
{
    return [[[[entry stringByDeletingLastPathComponent] stringByDeletingLastPathComponent]
        stringByAppendingPathComponent:@"info"] stringByAppendingPathComponent:
        [[entry lastPathComponent] stringByAppendingString:@".trashinfo"]];
}

static NSString *originalPath(NSString *entry)
{
    NSString *info = trashInfo(entry);
    struct stat st;
    if (!plainPath(info) || lstat([info fileSystemRepresentation], &st) ||
        !S_ISREG(st.st_mode) || st.st_size > 16384) return nil;
    NSString *text = [NSString stringWithContentsOfFile:info encoding:NSUTF8StringEncoding error:NULL];
    NSString *path = nil;
    for (NSString *line in [text componentsSeparatedByString:@"\n"]) {
        if (![line hasPrefix:@"Path="]) continue;
        if (path) return nil;
        path = [[line substringFromIndex:5] stringByReplacingPercentEscapesUsingEncoding:NSUTF8StringEncoding];
        // The Trash of a drive counts from the top of the drive.
        if ([path length] && ![path isAbsolutePath] && ![[entry stringByDeletingLastPathComponent] isEqual:trashFolder()])
            path = [[[LMDisk shared] placeOfPath:entry] stringByAppendingPathComponent:path];
        if (![path isAbsolutePath] || ![[path stringByStandardizingPath] isEqual:path] ||
            !isStrictlyInsideRoot(path)) return nil;
    }
    return path;
}

// VM disks are large sparse files. Review the small, fixed set of names
// and their identities without copying the disk or descending into folders.
// Keep Files usable even after the optional VM package is uninstalled.
static BOOL machineID(NSString *identifier)
{
    return [identifier isKindOfClass:[NSString class]] && [identifier length] == 32 &&
        [identifier rangeOfCharacterFromSet:[[NSCharacterSet characterSetWithCharactersInString:
            @"0123456789abcdef"] invertedSet]].location == NSNotFound;
}

static BOOL machineSlot(NSString *slot)
{
    return [slot isEqual:@"base"] || machineID(slot);
}

// A trashed folder that came from the library of Virtual Machines, whatever
// state it is in. It is only ever deleted as the machine it is.
static BOOL fromMachineLibrary(NSString *entry)
{
    NSString *original = originalPath(entry), *library = [[NSString stringWithUTF8String:g_get_user_data_dir()]
        stringByAppendingPathComponent:@"lumenstep/virtual-machines"];
    return [[original stringByDeletingLastPathComponent] isEqual:library] && machineID([original lastPathComponent]);
}

static NSDictionary *trashedMachine(NSString *entry)
{
    NSString *parent = [entry stringByDeletingLastPathComponent];
    if (![parent isEqual:trashFolder()] || !isTrashDirectory(parent)) return nil;
    struct stat st;
    if (lstat([entry fileSystemRepresentation], &st) || !S_ISDIR(st.st_mode) ||
        st.st_uid != getuid() || (st.st_mode & 077) || !plainPath(entry)) return nil;
    if (!fromMachineLibrary(entry)) return nil;
    NSString *identifier = [originalPath(entry) lastPathComponent];

    NSMutableSet *allowed = [NSMutableSet setWithObjects:@"machine.json", @"lease", @"disc.iso", nil];
    NSMutableSet *slots = [NSMutableSet set];
    NSMutableDictionary *files = [NSMutableDictionary dictionary];
    for (NSString *name in [[NSFileManager defaultManager] contentsOfDirectoryAtPath:entry error:NULL]) {
        NSString *path = [entry stringByAppendingPathComponent:name];
        if (lstat([path fileSystemRepresentation], &st) || !S_ISREG(st.st_mode) ||
            st.st_nlink != 1 || st.st_uid != getuid()) return nil;
        if ([name isEqual:@"machine.json"]) {
            if (st.st_size > 256 * 1024) return nil;
            NSData *data = [NSData dataWithContentsOfFile:path];
            id config = data ? [NSJSONSerialization JSONObjectWithData:data options:0 error:NULL] : nil;
            if (![config isKindOfClass:[NSDictionary class]] || ![identifier isEqual:[config objectForKey:@"id"]] ||
                ![[NSNumber numberWithInt:0] isEqual:[config objectForKey:@"trashed"]]) return nil;
            id activeValue = [config objectForKey:@"active"];
            NSString *active = activeValue ? activeValue : @"base";
            id pointsValue = [config objectForKey:@"points"];
            NSArray *points = pointsValue ? pointsValue : [NSArray array];
            if (!machineSlot(active) || ![points isKindOfClass:[NSArray class]] || [points count] > 64) return nil;
            [slots addObject:active];
            NSMutableSet *pointIDs = [NSMutableSet set];
            for (id point in points) {
                if (![point isKindOfClass:[NSDictionary class]]) return nil;
                id pointID = [point objectForKey:@"id"];
                id pointSlot = [point objectForKey:@"slot"];
                if (!machineID(pointID) || [pointIDs containsObject:pointID] || !machineSlot(pointSlot) ||
                    [slots containsObject:pointSlot]) return nil;
                [pointIDs addObject:pointID];
                [slots addObject:pointSlot];
            }
            for (NSString *slot in slots) {
                NSString *suffix = [slot isEqual:@"base"] ? @"" : [@"-" stringByAppendingString:slot];
                [allowed addObject:[@"disk" stringByAppendingString:suffix]];
                [allowed addObject:[@"variables" stringByAppendingString:suffix]];
            }
        }
        NSString *stamp = fileStamp(path, NO);
        if (!stamp) return nil;
        [files setObject:stamp forKey:name];
    }
    if (![files objectForKey:@"machine.json"] || ![files objectForKey:@"lease"]) return nil;
    for (NSString *name in files)
        if (![allowed containsObject:name]) return nil;
    for (NSString *slot in slots) {
        NSString *suffix = [slot isEqual:@"base"] ? @"" : [@"-" stringByAppendingString:slot];
        if (![files objectForKey:[@"disk" stringByAppendingString:suffix]]) return nil;
    }
    return files;
}

// What tells two items of one name apart: kind, size and when it changed.
static NSString *describeFile(NSString *path)
{
    struct stat st;
    if (lstat([path fileSystemRepresentation], &st)) return @"No longer there";
    NSString *kind = S_ISDIR(st.st_mode) ? @"Folder" : S_ISLNK(st.st_mode) ? @"Link" : @"File", *size = nil;
    if (S_ISDIR(st.st_mode)) {
        unsigned count = 0;
        DIR *folder = opendir([path fileSystemRepresentation]);
        for (struct dirent *entry; folder && count <= 1000 && (entry = readdir(folder));)
            if (entry->d_name[0] != '.') count++;
        if (folder) closedir(folder);
        size = !folder ? nil : !count ? @"empty" : count > 1000 ? @"more than 1,000 items"
            : [NSString stringWithFormat:@"%u item%s", count, count == 1 ? "" : "s"];
    } else if (S_ISREG(st.st_mode)) size = formatByteSize(st.st_size);
    NSString *changed = LMFormatDateTime([NSDate dateWithTimeIntervalSince1970:st.st_mtime], nil, LMDateYear);
    return [[NSArray arrayWithObjects:kind, size ?: changed, size ? changed : nil, nil] componentsJoinedByString:@" · "];
}

// Which of the two changed last, when that is worth a word.
static NSString *filesNewer(NSString *incoming, NSString *there)
{
    struct stat x, y;
    if (lstat([incoming fileSystemRepresentation],&x) || lstat([there fileSystemRepresentation],&y) ||
        !S_ISREG(x.st_mode) || !S_ISREG(y.st_mode) || labs((long)(x.st_mtim.tv_sec - y.st_mtim.tv_sec)) <= 2) return @"";
    return x.st_mtim.tv_sec > y.st_mtim.tv_sec ? @"newer" : @"older";
}

// Two regular files of one size, changed in the same moment. A second copy
// would add nothing. FAT keeps two-second times.
static BOOL filesLookIdentical(NSString *a, NSString *b)
{
    struct stat x, y;
    if (lstat([a fileSystemRepresentation],&x) || lstat([b fileSystemRepresentation],&y)) return NO;
    if (!S_ISREG(x.st_mode) || !S_ISREG(y.st_mode) || x.st_size != y.st_size) return NO;
    return labs((long)(x.st_mtim.tv_sec - y.st_mtim.tv_sec)) <= 2;
}

typedef enum {
    FilesCopy,
    FilesMove,
    FilesTrash,
    FilesRestore,
    FilesDelete,
    FilesCompress,
    FilesExtract,
    FilesWriteImage,    // source is the image, the drive has no file name
    FilesReadImage,     // source is the drive's device, target the new image
    FilesFormatDrive    // source is the drive's device, and nothing is left of what it held
} FilesOperation;
// Erases a drive. Doing it again, or taking it back, needs a new review.
static BOOL filesErasesDrive(FilesOperation operation) { return operation == FilesWriteImage || operation == FilesFormatDrive; }

// Where a disk job is. Each one measures its own part of the work.
typedef enum { FilesDiskPreparing, FilesDiskErasing, FilesDiskCopying, FilesDiskChecking, FilesDiskFinishing } FilesDiskStage;

@interface NSObject (FilesActivityNotify)
+ (id)shared;
- (void)update;
@end

@interface FilesTransfer : NSObject {
@public
    FilesOperation operation, originalOperation;
    NSString *source, *target, *revision, *destinationID, *committed, *reason;
    // What a name conflict review shows, read from the disk once and off the
    // main thread: the item in the way as it was, a free name beside it, both
    // ends in words, and whether the two look the same. See -collisionFacts.
    NSString *reviewedStamp, *alternative, *reviewedTarget, *incoming, *inTheWay, *newer;
    BOOL expected, same, keepsBoth, stale;
    FilesTransfer *undo;        // What takes the finished work back, found by the worker.
    BOOL skipped, complete, collision, cloud, protectedSource, uncertain;
    int collides;       // Whether the target name was taken when the job was planned. -1: look.
    NSArray *archiveSources;
    NSDictionary *machineFiles;
    NSString *machineInfo;
    NSDictionary *archiveSourceStamps;
    LMArchiveFormat archiveFormat;
    NSString *archiveEntryPath;
    BOOL explicitTargetPath;
    BOOL navigateToExtractedOnSuccess;
    FilesDrive *drive;
    FilesInstaller *installer;      // set when its files are copied instead of the image
    const FilesFormat *format;      // what a drive is formatted for, and the name it gets
    NSString *volumeName;
    volatile FilesDiskStage diskStage;
    volatile int archiveCancelFlag;
    volatile unsigned long long subCompleted;
    volatile unsigned long long subTotal;
    volatile BOOL subBytes;
    FilesTree *tree;                    // the copy or removal under way, on the worker
    // A folder about to be deleted, as it was when the review was made: what
    // it holds, and the last moment anything in it had changed.
    unsigned long long heldItems, heldBytes;
    struct timespec lastChange;
    NSTimeInterval lastProgressNotify;
    GCancellable *cancel;
}
+ (instancetype)from:(NSString *)path to:(NSString *)destination operation:(FilesOperation)kind;
// The same from what a reader thread already found on the disk (filesPlanWork).
+ (instancetype)from:(NSString *)path to:(NSString *)destination operation:(FilesOperation)kind
    revision:(NSString *)stamp destinationID:(NSString *)folderID;
+ (instancetype)compressSources:(NSArray *)paths toArchive:(NSString *)destination format:(LMArchiveFormat)fmt;
+ (instancetype)extractArchive:(NSString *)archiveFile
                         entry:(NSString *)innerPath
                            to:(NSString *)destination
                explicitTarget:(BOOL)isExplicit;
+ (instancetype)writeImage:(NSString *)image toDrive:(FilesDrive *)picked installer:(FilesInstaller *)found;
// The same from what a worker already read of the image, for the main thread.
+ (instancetype)writeImage:(NSString *)image as:(NSString *)stamp toDrive:(FilesDrive *)picked installer:(FilesInstaller *)found;
+ (instancetype)imageOfDrive:(FilesDrive *)picked to:(NSString *)destination;
+ (instancetype)formatDrive:(FilesDrive *)picked for:(const FilesFormat *)use name:(NSString *)name;
- (void)progressed;
- (NSString *)sourcePath;
- (NSString *)displayLabel;
- (NSString *)incomingDescription;
- (NSString *)phrase:(int)tense;
- (NSString *)measure;
- (BOOL)matchesTarget;
- (NSDictionary *)collisionFacts;
- (void)takeCollisionFacts:(NSDictionary *)facts;
- (NSString *)run;
- (NSString *)execute;
- (NSString *)remove;
- (void)lookInside;
- (void)startTree:(FilesTree *)t total:(unsigned long long)total bytes:(BOOL)bytes;
- (NSString *)copyAndVerify:(BOOL)move;
- (BOOL)canRetry;
@end

static void lmFilesTransferArchiveProgress(unsigned long long completedEntries,
                                           unsigned long long totalEntries,
                                           unsigned long long completedBytes,
                                           unsigned long long totalBytes,
                                           void *ctx)
{
    FilesTransfer *item = (FilesTransfer *)ctx;
    if (!item) return;
    if (g_cancellable_is_cancelled(item->cancel)) {
        item->archiveCancelFlag = 1;
        return;
    }
    if (totalBytes > 0) {
        item->subCompleted = completedBytes;
        item->subTotal = totalBytes;
        item->subBytes = YES;
    } else if (totalEntries > 0) {
        item->subCompleted = completedEntries;
        item->subTotal = totalEntries;
        item->subBytes = NO;
    }
    [item progressed];
}

static void filesTreeProgress(void *context)
{
    FilesTransfer *item = context;
    if (item->tree) item->subCompleted = item->tree->done;
    [item progressed];
}

@implementation FilesTransfer
- (id)init
{
    if ((self = [super init])) collides = -1;
    return self;
}
+ (instancetype)from:(NSString *)path to:(NSString *)destination operation:(FilesOperation)kind
{
    FilesTransfer *item = [[[self alloc] init] autorelease];
    item->operation = item->originalOperation = kind;
    item->source = [path copy];
    item->target = [destination copy];
    item->revision = [fileStamp(path,NO) copy];
    item->destinationID = [fileStamp([destination stringByDeletingLastPathComponent],YES) copy];
    if (kind == FilesRestore || kind == FilesDelete) {
        item->machineFiles = [trashedMachine(path) copy];
        if (item->machineFiles) item->machineInfo = [fileStamp(trashInfo(path), NO) copy];
        else if (kind == FilesDelete) [item lookInside];
    }
    item->protectedSource = kind != FilesCopy && kind != FilesRestore &&
                            kind != FilesCompress && kind != FilesExtract &&
                            (kind == FilesDelete && isLinkItself(path)
                                ? ![[LMFSNode nodeWithPath:[path stringByDeletingLastPathComponent]] isWritable]
                                : isProtectedItemPath(path));
    item->cloud = driveRoot(path) || (destination && driveRoot(destination));
    item->cancel = g_cancellable_new();
    return item;
}
+ (instancetype)from:(NSString *)path to:(NSString *)destination operation:(FilesOperation)kind
    revision:(NSString *)stamp destinationID:(NSString *)folderID
{
    FilesTransfer *item = [[[self alloc] init] autorelease];
    item->operation = item->originalOperation = kind;
    item->source = [path copy];
    item->target = [destination copy];
    item->revision = [stamp copy];
    item->destinationID = [folderID copy];
    item->protectedSource = kind != FilesCopy && isProtectedItemPath(path);
    item->cloud = driveRoot(path) || (destination && driveRoot(destination));
    item->cancel = g_cancellable_new();
    return item;
}
+ (instancetype)compressSources:(NSArray *)paths toArchive:(NSString *)destination format:(LMArchiveFormat)fmt
{
    FilesTransfer *item = [[[self alloc] init] autorelease];
    item->operation = item->originalOperation = FilesCompress;
    item->archiveSources = [paths copy];
    item->archiveFormat = fmt;
    item->source = [[paths firstObject] copy];
    item->target = [destination copy];
    NSMutableDictionary *stamps = [NSMutableDictionary dictionaryWithCapacity:[paths count]];
    BOOL anyCloud = (destination && driveRoot(destination) != nil);
    for (NSString *p in paths) {
        NSString *st = fileStamp(p, NO);
        if (st) [stamps setObject:st forKey:p];
        if (driveRoot(p)) anyCloud = YES;
    }
    item->archiveSourceStamps = [stamps copy];
    item->revision = [[stamps objectForKey:item->source] copy];
    item->destinationID = [fileStamp([destination stringByDeletingLastPathComponent], YES) copy];
    item->protectedSource = NO;
    item->cloud = anyCloud;
    item->cancel = g_cancellable_new();
    return item;
}
+ (instancetype)extractArchive:(NSString *)archiveFile
                         entry:(NSString *)innerPath
                            to:(NSString *)destination
                explicitTarget:(BOOL)isExplicit
{
    FilesTransfer *item = [[[self alloc] init] autorelease];
    item->operation = item->originalOperation = FilesExtract;
    item->source = [archiveFile copy];
    item->archiveEntryPath = [innerPath length] ? [innerPath copy] : nil;
    item->explicitTargetPath = isExplicit;
    if (isExplicit || [innerPath length]) {
        item->target = [destination copy];
    } else {
        NSString *stem = LMArchiveStemForFilename([archiveFile lastPathComponent]);
        item->target = [[destination stringByAppendingPathComponent:stem] copy];
    }
    item->revision = [fileStamp(archiveFile, NO) copy];
    item->destinationID = [fileStamp([item->target stringByDeletingLastPathComponent], YES) copy];
    item->protectedSource = NO;
    item->cloud = driveRoot(archiveFile) || (item->target && driveRoot(item->target));
    item->cancel = g_cancellable_new();
    return item;
}
+ (instancetype)writeImage:(NSString *)image toDrive:(FilesDrive *)picked installer:(FilesInstaller *)found
{
    FilesTransfer *item = [self from:image to:nil operation:FilesWriteImage];
    item->protectedSource = NO;
    item->drive = [picked retain];
    if (!picked->optical) item->installer = [found retain];
    return item;
}
+ (instancetype)writeImage:(NSString *)image as:(NSString *)stamp toDrive:(FilesDrive *)picked installer:(FilesInstaller *)found
{
    FilesTransfer *item = [[[self alloc] init] autorelease];
    item->operation = item->originalOperation = FilesWriteImage;
    item->source = [image copy];
    item->revision = [stamp copy];
    item->cloud = driveRoot(image) != nil;
    item->cancel = g_cancellable_new();
    item->drive = [picked retain];
    if (!picked->optical) item->installer = [found retain];
    return item;
}
+ (instancetype)imageOfDrive:(FilesDrive *)picked to:(NSString *)destination
{
    FilesTransfer *item = [self from:picked->device to:destination operation:FilesReadImage];
    item->protectedSource = NO;
    item->drive = [picked retain];
    return item;
}
+ (instancetype)formatDrive:(FilesDrive *)picked for:(const FilesFormat *)use name:(NSString *)name
{
    FilesTransfer *item = [[[self alloc] init] autorelease];
    item->operation = item->originalOperation = FilesFormatDrive;
    item->source = [picked->device copy];
    item->cancel = g_cancellable_new();
    item->drive = [picked retain];
    item->format = use;
    item->volumeName = [name copy];
    return item;
}
// From the worker. The window hears at most about sixteen times a second.
- (void)progressed
{
    NSTimeInterval now = [NSDate timeIntervalSinceReferenceDate];
    if (now - lastProgressNotify < 0.06) return;
    lastProgressNotify = now;
    [self performSelectorOnMainThread:@selector(notifyArchiveProgress) withObject:nil waitUntilDone:NO];
}
- (void)notifyArchiveProgress
{
    Class actCls = NSClassFromString(@"FilesActivity");
    if (actCls && [actCls respondsToSelector:@selector(shared)]) {
        [[actCls shared] update];
    }
}
- (NSString *)sourcePath { return source; }
- (NSString *)displayLabel
{
    if (operation == FilesCompress && [archiveSources count] > 1) {
        return [NSString stringWithFormat:@"%lu items in %@",
            (unsigned long)[archiveSources count], [target lastPathComponent]];
    }
    if (operation == FilesExtract && [archiveEntryPath length]) {
        return [NSString stringWithFormat:@"%@ (from %@)",
            [archiveEntryPath lastPathComponent], [source lastPathComponent]];
    }
    if (operation == FilesReadImage || operation == FilesFormatDrive) return drive->title;
    return [source lastPathComponent];
}
- (NSString *)incomingDescription
{
    if (operation == FilesReadImage) return [NSString stringWithFormat:@"Image of %@",[drive label]];
    if (operation == FilesExtract && [archiveEntryPath length]) {
        LMFSNode *vn = [LMFSNode nodeWithPath:LMArchiveVirtualPath(source, archiveEntryPath)];
        if (vn && [vn isValid]) {
            return [NSString stringWithFormat:[vn isDirectory] ? @"Folder in “%@”" : @"File in “%@” · %@",
                [source lastPathComponent], [vn sizeDescription]];
        }
    }
    if (operation == FilesCompress && [archiveSources count] > 1) {
        return [NSString stringWithFormat:@"%lu selected items · %@",
            (unsigned long)[archiveSources count], LMArchiveKindDescription(archiveFormat)];
    }
    if (operation == FilesCompress || operation == FilesExtract)
        return [NSString stringWithFormat:@"From “%@”", [source lastPathComponent]];
    return [NSString stringWithFormat:@"%@ · from “%@”", describeFile(source), LMWaitNameOf([source stringByDeletingLastPathComponent])];
}
// The work as a phrase: 0 still to do, 1 under way, 2 done.
- (NSString *)phrase:(int)tense
{
    static NSString *const verbs[][3] = {
        { @"Copy to", @"Copying to", @"Copied to" }, { @"Move to", @"Moving to", @"Moved to" },
        { @"Move to Trash", @"Moving to Trash", @"Moved to Trash" },
        { @"Restore to", @"Restoring to", @"Restored to" },
        { @"Delete permanently", @"Deleting", @"Deleted" },
        { @"Compress into", @"Compressing into", @"Compressed into" },
        { @"Extract to", @"Extracting to", @"Extracted to" },
        { @"Write to", @"Writing to", @"Written to" },
        { @"Create image in", @"Creating image in", @"Image created in" },
        { @"Format as", @"Formatting as", @"Formatted as" } };
    NSString *verb = verbs[operation][tense];
    if (operation == FilesFormatDrive) return [NSString stringWithFormat:@"%@ “%@”",verb,volumeName];
    if (operation == FilesWriteImage) {
        if (tense == 1 && diskStage != FilesDiskCopying)
            verb = diskStage == FilesDiskChecking ? @"Checking" : diskStage == FilesDiskErasing ? @"Erasing" :
                diskStage == FilesDiskFinishing ? @"Finishing" : @"Preparing";
        if (tense == 2 && !drive->optical) verb = @"Written and checked on";
        return [NSString stringWithFormat:@"%@ “%@”",verb,drive->title];
    }
    if (operation == FilesTrash || operation == FilesDelete || ![target length]) return verb;
    NSString *folder = [target stringByDeletingLastPathComponent];
    if (operation == FilesMove && [folder isEqual:[source stringByDeletingLastPathComponent]]) {
        static NSString *const names[] = { @"Rename to", @"Renaming to", @"Renamed to" };
        return [NSString stringWithFormat:@"%@ “%@”",names[tense],[target lastPathComponent]];
    }
    return [NSString stringWithFormat:@"%@ “%@”",verb,[folder isEqual:@"/"] ? @"File System" : [folder lastPathComponent]];
}
// How far the running item is, when the worker can tell.
- (NSString *)measure
{
    unsigned long long done = subCompleted, total = subTotal;
    if (!total) return nil;
    if (drive) {
        // Checking reads the whole image again, so it counts as a second half.
        if (diskStage != FilesDiskCopying && diskStage != FilesDiskChecking) return nil;
        unsigned long long whole = operation == FilesWriteImage && !drive->optical ? total / 2 : total;
        if (diskStage == FilesDiskChecking) done -= MIN(done,whole);
        return [NSString stringWithFormat:@"%@ of %@",diskSize(MIN(done,whole)),diskSize(whole)];
    }
    if (subBytes) return [NSString stringWithFormat:@"%@ of %@",formatByteSize(MIN(done,total)),formatByteSize(total)];
    return [NSString stringWithFormat:@"%llu of %llu items",MIN(done,total),total];
}
// Whether the destination name is taken before any work starts.
- (BOOL)expectsCollision
{
    if (machineFiles || committed || ![target length] || [target isEqual:source]) return NO;
    if (operation == FilesTrash || operation == FilesDelete) return NO;
    if (operation == FilesExtract && ![archiveEntryPath length] && !explicitTargetPath) return NO;
    // What the plan found a moment ago stands for the first look only.
    if (collides >= 0) return collides;
    return fileStamp(target,YES) != nil;
}
- (BOOL)matchesTarget
{
    return (operation == FilesCopy || operation == FilesMove || operation == FilesRestore) &&
        filesLookIdentical(source,target);
}
// Everything a name conflict review needs from the disk, for a reader thread
// or the worker: nil when the name is free. Changes nothing here, so a look
// that comes back after the job was stopped is simply dropped.
- (NSDictionary *)collisionFacts
{
    if (!collision && ![self expectsCollision]) return nil;
    return [NSDictionary dictionaryWithObjectsAndKeys:
        uniqueDestinationPath([target stringByDeletingLastPathComponent],[target lastPathComponent]),@"alternative",
        [self incomingDescription],@"incoming",describeFile(target),@"inTheWay",
        [NSNumber numberWithBool:[self matchesTarget]],@"same",
        operation == FilesExtract || operation == FilesCompress ? @"" : filesNewer(source,target),@"newer",
        // Last, so a name that was freed meanwhile ends the list.
        fileStamp(target,NO),@"stamp",nil];
}
- (void)takeCollisionFacts:(NSDictionary *)facts
{
    collides = -1;
    expected = facts != nil;
    [reviewedStamp release]; reviewedStamp = [[facts objectForKey:@"stamp"] copy];
    [alternative release]; alternative = [[facts objectForKey:@"alternative"] copy];
    [incoming release]; incoming = [[facts objectForKey:@"incoming"] copy];
    [inTheWay release]; inTheWay = [[facts objectForKey:@"inTheWay"] copy];
    [newer release]; newer = [[facts objectForKey:@"newer"] copy];
    same = [[facts objectForKey:@"same"] boolValue];
}
- (void)dealloc
{
    [machineFiles release]; [machineInfo release];
    [source release]; [target release]; [revision release]; [destinationID release];
    [committed release]; [reason release]; [reviewedStamp release]; [alternative release];
    [reviewedTarget release]; [incoming release]; [inTheWay release]; [newer release]; [undo release];
    [archiveSources release]; [archiveSourceStamps release]; [archiveEntryPath release]; [drive release]; [installer release];
    [volumeName release];
    g_object_unref(cancel);
    [super dealloc];
}
- (BOOL)canRetry
{
    // Writing again needs a new review: the drive may hold something else by then.
    return !uncertain && !complete && !skipped && reason && operation != FilesDelete && !filesErasesDrive(operation);
}
- (FilesTransfer *)inverse
{
    if (!committed || operation == FilesDelete || filesErasesDrive(operation) || cloud) return nil;
    BOOL trash = (operation == FilesCopy || operation == FilesRestore ||
                  operation == FilesCompress || operation == FilesExtract || operation == FilesReadImage);
    FilesTransfer *back = [FilesTransfer from:target to:trash ? nil : source
        operation:trash ? FilesTrash : operation == FilesTrash ? FilesRestore : FilesMove];
    back->originalOperation = originalOperation;
    [back->revision release]; back->revision = [committed copy];
    return back;
}
// What a deletion would take with it. The folder itself is not counted.
- (void)lookInside
{
    struct stat st;
    int dir = treeFolderOf(source);
    FilesTree t = { 0 };
    if (dir >= 0 && !fstatat(dir,treeLeaf(source),&st,AT_SYMLINK_NOFOLLOW) && S_ISDIR(st.st_mode)) {
        // One that cannot be read to the end says what was found. The rest stays.
        treeMeasure(dir,treeLeaf(source),&t);
        heldItems = t.items ? t.items - 1 : 0;
        heldBytes = t.bytes;
        lastChange = t.newest;
    }
    if (dir >= 0) close(dir);
}
// The folder or drive being written to, as the person knows it.
- (NSString *)place { return [target length] ? LMWaitNameOf([target stringByDeletingLastPathComponent]) : nil; }
- (void)startTree:(FilesTree *)t total:(unsigned long long)total bytes:(BOOL)bytes
{
    t->cancel = cancel;
    t->moved = filesTreeProgress;
    t->context = self;
    t->done = 0;
    subCompleted = 0ULL;
    subBytes = bytes;
    subTotal = total;
    tree = t;
}
- (NSString *)trash
{
    NSString *identity = fileStamp(source,YES), *name = [source lastPathComponent];
    GFile *file = g_file_new_for_path([source fileSystemRepresentation]);
    GError *error = NULL;
    BOOL ok = g_file_trash(file,cancel,&error);
    g_object_unref(file);
    if (!ok) {
        int code = error && error->domain == G_IO_ERROR ? error->code : G_IO_ERROR_FAILED;
        if (error) NSLog(@"Files: could not move to Trash: %s",error->message);
        g_clear_error(&error);
        if (code == G_IO_ERROR_CANCELLED) return @"Canceled";
        if (code == G_IO_ERROR_NO_SPACE) return filesTrouble(ENOSPC,NO,name,@"Trash");
        if (code == G_IO_ERROR_READ_ONLY) return filesTrouble(EROFS,NO,name,nil);
        if (code == G_IO_ERROR_PERMISSION_DENIED)
            return [NSString stringWithFormat:@"You don’t have permission to remove “%@” from its folder.",name];
        return [NSString stringWithFormat:@"“%@” is on a drive without a Trash. To remove it, press Shift+Delete to delete it permanently.",name];
    }
    // GIO chooses the final trash name. Match the moved inode and metadata,
    // never guess from the old basename or a timestamp. Most keep their name,
    // so look there before going through everything in Trash. A drive that was
    // plugged in has a Trash of its own, where Undo finds the item too.
    NSFileManager *fm = [NSFileManager defaultManager];
    for (NSString *dir in trashFolders(source)) {
        BOOL kept = [identity isEqual:fileStamp([dir stringByAppendingPathComponent:name],YES)];
        for (NSString *entry in kept ? [NSArray arrayWithObject:name] : [fm contentsOfDirectoryAtPath:dir error:NULL]) {
            entry = [dir stringByAppendingPathComponent:entry];
            if (![identity isEqual:fileStamp(entry,YES)] || ![source isEqual:originalPath(entry)]) continue;
            target = [entry copy];
            return nil;
        }
    }
    return nil;
}
// The last part of a move to another drive: the copy is in place and checked,
// so the original goes. Whatever changed or arrived meanwhile stays behind.
- (NSString *)removeOriginal
{
    NSString *parent = [target stringByDeletingLastPathComponent], *name = [source lastPathComponent];
    if (![destinationID isEqual:fileStamp(parent,YES)])
        return [NSString stringWithFormat:@"“%@” was copied, but its new folder has moved. The original is still in its old place.",name];
    int fd = open([parent fileSystemRepresentation],O_RDONLY|O_DIRECTORY|O_NOFOLLOW);
    BOOL synced = fd >= 0 && !syncfs(fd);
    if (fd >= 0) close(fd);
    struct stat st;
    if (!synced || g_cancellable_is_cancelled(cancel) || ![committed isEqual:fileStamp(target,NO)] ||
        !plainPath(source) || !plainPath(target) || lstat([source fileSystemRepresentation],&st) ||
        (!S_ISDIR(st.st_mode) && ![revision isEqual:fileStamp(source,NO)]))
        return [NSString stringWithFormat:@"“%@” was copied. The original is still in its old place too.",name];
    FilesTree t = { .newest = lastChange, .unlinked = [NSMutableSet set] };
    int from = treeFolderOf(source), to = treeFolderOf(target);
    BOOL gone = from >= 0 && to >= 0 && treeRemove(from,treeLeaf(source),to,treeLeaf(target),st.st_dev,&t);
    if (from >= 0) close(from);
    if (to >= 0) close(to);
    if (gone && !t.left) return nil;
    return S_ISDIR(st.st_mode)
        ? [NSString stringWithFormat:@"“%@” was copied. Some of the original is still in its old place, because it changed or can’t be removed.",name]
        : [NSString stringWithFormat:@"“%@” was copied. The original is still in its old place too.",name];
}
- (NSString *)copyAndVerify:(BOOL)move
{
    // Stage beside the destination, never merge into an existing tree.
    NSString *parent = [target stringByDeletingLastPathComponent], *place = [self place];
    NSString *tmp = [parent stringByAppendingPathComponent:
        [@".lumen-transfer-" stringByAppendingString:[[NSUUID UUID] UUIDString]]];
    NSString *stage = [tmp stringByAppendingPathComponent:@"data"];
    treeSweepFolder(parent,destinationID,cancel);
    FilesTree t = { .cancel = cancel };
    int from = treeFolderOf(source), to = -1;
    BOOL staged = NO, ok = from >= 0 && treeMeasure(from,treeLeaf(source),&t);
    if (from < 0) treeFail(&t,errno,YES,treeLeaf(source));
    struct stat st = { 0 }, there = { 0 };
    if (ok) {
        // Say at once that it will not fit, not an hour later.
        struct statvfs room;
        fstatat(from,treeLeaf(source),&st,AT_SYMLINK_NOFOLLOW);
        if (!stat([parent fileSystemRepresentation],&there) && there.st_dev != st.st_dev &&
            !statvfs([parent fileSystemRepresentation],&room) && room.f_blocks &&
            (unsigned long long)room.f_bavail * room.f_frsize < t.bytes) {
            close(from);
            return [NSString stringWithFormat:@"“%@” needs %@ and “%@” has %@ free. Free some space there, then try again.",
                [source lastPathComponent],formatByteSize(t.bytes),place,
                formatByteSize((unsigned long long)room.f_bavail * room.f_frsize)];
        }
        to = treeStage(tmp);
        staged = YES;
        ok = to >= 0 || treeFail(&t,errno,NO,treeLeaf(source));
    }
    if (ok) {
        [self startTree:&t total:t.bytes bytes:YES];
        ok = treeCopy(from,treeLeaf(source),to,"data",&t);
        subCompleted = t.done;
        tree = NULL;
    }
    if (ok && move) {
        // On the disk itself, and the same as the original as it is now.
        FilesTree now = { .cancel = cancel };
        if (syncfs(to)) ok = treeFail(&t,errno,NO,treeLeaf(source));
        else if (!treeMeasure(from,treeLeaf(source),&now) || !treeSame(from,treeLeaf(source),to,"data",&now)) {
            t = now;
            ok = NO;
        }
        lastChange = now.newest;
    }
    NSString *failure = nil;
    if (ok && (![revision isEqual:fileStamp(source,NO)] || !plainPath(source))) ok = treeFail(&t,FilesTreeChanged,YES,treeLeaf(source));
    if (ok && (![destinationID isEqual:fileStamp(parent,YES)] || !plainPath(parent))) ok = treeFail(&t,ENOENT,NO,"");
    if (g_cancellable_is_cancelled(cancel)) { ok = NO; failure = @"Canceled"; }
    // A folder that is closed to changes cannot be moved into place until it is open.
    if (ok && S_ISDIR(st.st_mode) && fchmodat(to,"data",0700,0)) ok = treeFail(&t,errno,NO,treeLeaf(source));
    if (ok && !publishPath(stage,target)) {
        int code = errno;
        ok = NO;
        collision = code == EEXIST;
        failure = collision ? @"That name is already in use" : filesTrouble(code,NO,[target lastPathComponent],place);
    }
    if (!ok && !failure) failure = treeTrouble(&t,place);
    if (ok && S_ISDIR(st.st_mode)) {
        int fd = open([target fileSystemRepresentation],O_RDONLY|O_DIRECTORY|O_NOFOLLOW|O_CLOEXEC);
        if (fd >= 0) {
            fchmod(fd,st.st_mode & 0777);
            futimens(fd,(struct timespec[]){ st.st_atim, st.st_mtim });
            close(fd);
        }
    }
    if (from >= 0) close(from);
    if (to >= 0) close(to);
    if (staged) treeDiscard(tmp);
    if (failure) treeSweepAgain();
    if (failure || !move) return failure;
    committed = [fileStamp(target,NO) copy];
    return [self removeOriginal];
}
- (NSString *)executeArchiveCompress
{
    NSString *parent = [target stringByDeletingLastPathComponent];
    if (!plainPath(parent) || !isInsideRoot(parent) || ![destinationID isEqual:fileStamp(parent, YES)] ||
        isTrashDirectory(parent)) {
        return @"The folder it was going to has moved or is no longer there. Open it again, then try once more.";
    }
    if (![archiveSources count] || [archiveSourceStamps count] != [archiveSources count]) {
        return @"Some of these items have changed or are no longer there. Select them again.";
    }
    for (NSString *src in archiveSources) {
        NSString *wantStamp = [archiveSourceStamps objectForKey:src];
        if (!wantStamp || ![wantStamp isEqual:fileStamp(src, NO)] || !plainPath(src) || !isInsideRoot(src)) {
            return @"Some of these items have changed or are no longer there. Select them again.";
        }
    }
    if (fileStamp(target, YES)) {
        collision = YES;
        return @"That name is already in use";
    }
    archiveCancelFlag = g_cancellable_is_cancelled(cancel) ? 1 : 0;
    subCompleted = 0ULL;
    subTotal = 0ULL;
    BOOL collided = NO;
    NSString *err = LMArchiveCreate(archiveSources, target, archiveFormat,
                                    &archiveCancelFlag, lmFilesTransferArchiveProgress, self, &collided);
    if (collided) {
        collision = YES;
        return @"That name is already in use";
    }
    return err;
}

- (NSString *)executeArchiveExtract
{
    if (![revision isEqual:fileStamp(source, NO)] || !plainPath(source)) {
        return @"The archive has changed or is no longer there. Select it again.";
    }
    NSString *parent = [target stringByDeletingLastPathComponent];
    if (!plainPath(parent) || !isInsideRoot(parent) || ![destinationID isEqual:fileStamp(parent, YES)] ||
        isTrashDirectory(parent)) {
        return @"The folder it was going to has moved or is no longer there. Open it again, then try once more.";
    }
    archiveCancelFlag = g_cancellable_is_cancelled(cancel) ? 1 : 0;
    subCompleted = 0ULL;
    subTotal = 0ULL;

    LMArchiveExtractResult res;
    if ([archiveEntryPath length]) {
        if (fileStamp(target, YES)) {
            collision = YES;
            return @"That name is already in use";
        }
        res = LMArchiveExtractSubtree(source, archiveEntryPath, target,
                                      &archiveCancelFlag, lmFilesTransferArchiveProgress, self);
    } else {
        if (explicitTargetPath && fileStamp(target, YES)) {
            collision = YES;
            return @"That name is already in use";
        }
        res = LMArchiveExtractAll(source, parent, explicitTargetPath ? target : nil,
                                  &archiveCancelFlag, lmFilesTransferArchiveProgress, self);
    }
    if (res.ok && [res.publishedPath length]) {
        NSString *nextTarget = [res.publishedPath copy];
        [target release];
        target = nextTarget;
        return nil;
    }
    if (res.collision) {
        collision = YES;
        explicitTargetPath = YES;
        if ([res.collidingPath length]) {
            NSString *nextTarget = [res.collidingPath copy];
            [target release];
            target = nextTarget;
        }
        return @"That name is already in use";
    }
    if (res.canceled || g_cancellable_is_cancelled(cancel)) {
        return @"Canceled";
    }
    return res.errorMessage ?: @"Could not extract archive.";
}

#import "FilesDiskJobs.inc"

// Share the directory and running-guest locks with lumen-vm. A restore
// keeps the exact library ID, even if a new occupant appeared during review.
- (NSString *)executeMachine
{
    int dir = open([source fileSystemRepresentation], O_RDONLY|O_DIRECTORY|O_NOFOLLOW);
    if (dir < 0) return @"Virtual machine unavailable. Refresh Trash.";
    int lease = -1;
    @try {
        if (flock(dir, LOCK_EX|LOCK_NB) ||
            (lease = openat(dir, "lease", O_RDONLY|O_NOFOLLOW|O_NONBLOCK)) < 0 ||
            flock(lease, LOCK_EX|LOCK_NB)) return @"Virtual machine in use. Try again after it shuts down.";
        struct stat opened, current;
        if (fstat(dir, &opened) || lstat([source fileSystemRepresentation], &current) ||
            opened.st_dev != current.st_dev || opened.st_ino != current.st_ino ||
            ![revision isEqual:fileStamp(source, NO)] || ![machineFiles isEqual:trashedMachine(source)] ||
            ![machineInfo isEqual:fileStamp(trashInfo(source), NO)])
            return @"Virtual machine changed. Review it again in Trash.";
        if (g_cancellable_is_cancelled(cancel)) return @"Canceled";
        if (operation == FilesRestore) {
            NSString *parent = [target stringByDeletingLastPathComponent];
            if (![target isEqual:originalPath(source)] || !plainPath(parent) ||
                ![destinationID isEqual:fileStamp(parent, YES)] || !publishPath(source, target))
                return @"Can’t restore to the original location. The machine is still in Trash.";
        } else if (operation == FilesDelete) {
            for (NSString *name in machineFiles) {
                NSString *path = [source stringByAppendingPathComponent:name];
                if (![[machineFiles objectForKey:name] isEqual:fileStamp(path, NO)] ||
                    unlinkat(dir, [name fileSystemRepresentation], 0))
                    return @"Couldn’t finish deleting this machine. Check its folder in Trash.";
            }
            if (rmdir([source fileSystemRepresentation])) return @"Some files remain in Trash.";
        } else return @"Refresh Trash and try again.";
        unlink([trashInfo(source) fileSystemRepresentation]);
        return nil;
    } @finally {
        if (lease >= 0) close(lease);
        close(dir);
    }
}

- (NSString *)execute
{
    collision = NO;
    if (g_cancellable_is_cancelled(cancel)) return @"Canceled";
    if (operation == FilesCompress) return [self executeArchiveCompress];
    if (operation == FilesExtract) return [self executeArchiveExtract];
    if (operation == FilesWriteImage) return drive->optical ? [self executeWriteDisc] :
        installer ? [self executeWriteInstaller] : [self executeWriteDrive];
    if (operation == FilesReadImage) return [self executeReadImage];
    if (operation == FilesFormatDrive) return [self executeFormat];
    if (committed) return [self removeOriginal];
    NSString *name = [source lastPathComponent];
    // A link in Trash is deleted itself, never what it leads to.
    BOOL plain = operation == FilesDelete && isLinkItself(source)
        ? plainPath([source stringByDeletingLastPathComponent]) : plainPath(source);
    if (![revision isEqual:fileStamp(source,NO)] || !plain)
        return [NSString stringWithFormat:@"“%@” has changed or is no longer there. Select it again.",name];
    if (protectedSource)
        return [NSString stringWithFormat:@"“%@” belongs where it is, or its folder can’t be changed.",name];
    if (cloud && operation != FilesCopy) return @"Items in an online drive can’t be moved from here. Copy them instead.";
    if (machineFiles) return [self executeMachine];
    if (operation == FilesTrash) return [self trash];
    if (operation == FilesDelete) return [self remove];
    NSString *parent = [target stringByDeletingLastPathComponent];
    if (isDescendantOrSame(parent,source))
        return [NSString stringWithFormat:@"“%@” can’t go inside itself. Choose another folder.",name];
    if (operation == FilesRestore && ![originalPath(source) length])
        return @"Trash no longer knows where this came from. Open Trash and drag it to a folder instead.";
    if (!plainPath(parent) || !isInsideRoot(parent) || ![destinationID isEqual:fileStamp(parent,YES)] || isTrashDirectory(parent))
        return operation == FilesRestore
            ? @"The folder this came from is no longer there. Open Trash and drag it to another folder instead."
            : @"The folder it was going to has moved or is no longer there. Open it again, then try once more.";
    if ([target isEqual:source]) return @"Already in this folder.";
    if (fileStamp(target,YES)) { collision = YES; return @"That name is already in use"; }
    struct stat st;
    if (lstat([source fileSystemRepresentation],&st) || !(S_ISREG(st.st_mode) || S_ISDIR(st.st_mode)))
        return @"This is a system item, not a file. It can’t be copied or moved.";
    if (operation == FilesCopy) return [self copyAndVerify:NO];
    if (!publishPath(source,target)) {
        int code = errno;
        if (code == EXDEV) {
            NSString *info = operation == FilesRestore ? trashInfo(source) : nil;
            NSString *failure = [self copyAndVerify:YES];
            if (!failure && info) unlink([info fileSystemRepresentation]);
            return failure;
        }
        collision = code == EEXIST;
        return collision ? @"That name is already in use" : filesTrouble(code,NO,name,[self place]);
    }
    if (operation == FilesRestore) unlink([trashInfo(source) fileSystemRepresentation]);
    return nil;
}

// Delete for good what the review showed: the item, and for a folder what was
// in it then. Anything that changed or arrived since stays.
- (NSString *)remove
{
    NSString *name = [source lastPathComponent];
    struct stat st;
    if (fromMachineLibrary(source))
        return [NSString stringWithFormat:@"“%@” is a virtual machine with something unexpected in its folder. Restore it, then delete it in Virtual Machines.",name];
    int dir = treeFolderOf(source);
    if (dir < 0 || fstatat(dir,treeLeaf(source),&st,AT_SYMLINK_NOFOLLOW)) {
        if (dir >= 0) close(dir);
        return [NSString stringWithFormat:@"“%@” is no longer there.",name];
    }
    FilesTree t = { .newest = S_ISDIR(st.st_mode) ? lastChange : st.st_ctim, .unlinked = [NSMutableSet set] };
    [self startTree:&t total:heldItems + 1 bytes:NO];
    BOOL ok = treeRemove(dir,treeLeaf(source),-1,NULL,st.st_dev,&t);
    subCompleted = t.done;
    tree = NULL;
    close(dir);
    if (!ok && t.code == FilesTreeStopped)
        return t.done ? @"Stopped. What was already deleted can’t be brought back. The rest is still there." : @"Canceled";
    if (!ok) return t.code == EACCES || t.code == EPERM
        ? [NSString stringWithFormat:@"You don’t have permission to delete everything in “%@”.",name] : treeTrouble(&t,nil);
    if (t.left) return [NSString stringWithFormat:@"Some of “%@” changed after you were asked, so it was not deleted. Look at it again first.",name];
    if (isTrashDirectory([source stringByDeletingLastPathComponent])) unlink([trashInfo(source) fileSystemRepresentation]);
    return nil;
}

// The whole of an item's turn on the worker: the work, and then everything
// the window will want to know from the disk about how it ended, so the main
// thread never has to ask a drive that may not answer.
- (NSString *)run
{
    NSString *failure = nil;
    stale = NO;
    if (keepsBoth) {
        // Keep Both holds only while the destination is as the review showed it.
        keepsBoth = NO;
        if (![reviewedStamp isEqual:fileStamp(reviewedTarget,NO)] || fileStamp(target,YES)) {
            stale = YES;
            collision = NO;
            return @"That folder changed meanwhile. Try again to see what is there now.";
        }
    }
    failure = [self execute];
    if (collision) [self takeCollisionFacts:[self collisionFacts]];
    else if (![failure length]) {
        if (!committed) committed = [fileStamp(target,NO) copy];
        [undo release]; undo = [[self inverse] retain];
    }
    return failure;
}
@end

// Renaming in place, on a reader thread. Answers with what the item and its
// folder are now, for Undo.
// context: the new path, then the stamp taken when the name was opened for
// editing, or NSNull when the disk had not said by then.
static id filesRenameWork(NSString *oldPath, id context, LMDiskAsk *ask)
{
    NSString *newPath = [context objectAtIndex:0];
    id stamp = [context objectAtIndex:1];
    if (![fileStamp(oldPath, YES) length]) { [ask fail:ENOENT reason:nil]; return nil; }
    if ((stamp != [NSNull null] && ![stamp isEqual:fileStamp(oldPath, NO)]) || !plainPath(oldPath)) {
        [ask fail:EBUSY reason:nil];
        return nil;
    }
    if ([fileStamp(newPath, YES) isEqual:fileStamp(oldPath, YES)] && [newPath caseInsensitiveCompare:oldPath] == NSOrderedSame) {
        // A drive that takes "photo" and "Photo" for one name says that the new
        // one is taken, by the file itself. It goes there by way of another.
        NSString *between = [[oldPath stringByDeletingLastPathComponent] stringByAppendingPathComponent:
            [@".lumen-rename-" stringByAppendingString:[[NSUUID UUID] UUIDString]]];
        if (!publishPath(oldPath, between)) { [ask fail:errno reason:nil]; return nil; }
        if (!publishPath(between, newPath)) {
            int refused = errno;
            publishPath(between, oldPath);
            [ask fail:refused reason:nil];
            return nil;
        }
    } else if (!publishPath(oldPath, newPath)) {
        [ask fail:errno reason:nil];
        return nil;
    }
    return [NSArray arrayWithObjects:fileStamp(newPath, NO) ?: @"",
        fileStamp([newPath stringByDeletingLastPathComponent], YES) ?: @"", nil];
}

// A name that is not text cannot be passed to an app, a transfer or a menu, so
// such an item stays out of the folder until it is renamed. Only its name changes.
static id filesReadableWork(NSString *folder, id context, LMDiskAsk *ask)
{
    int dir = open([folder fileSystemRepresentation], O_RDONLY|O_DIRECTORY|O_NOFOLLOW|O_CLOEXEC);
    size_t count = 0;
    char **names = dir < 0 ? NULL : treeNames(dir, &count);
    if (!names) { [ask fail:errno reason:nil]; if (dir >= 0) close(dir); return nil; }
    int info = isTrashDirectory(folder) ? openat(dir, "../info", O_RDONLY|O_DIRECTORY|O_NOFOLLOW|O_CLOEXEC) : -1;
    int refused = 0;
    NSMutableArray *renamed = [NSMutableArray array];
    for (size_t i = 0; i < count; i++) {
        if (g_utf8_validate(names[i], -1, NULL)) continue;
        NSString *name = [uniqueDestinationPath(folder, LMFSReadableName(names[i])) lastPathComponent];
        struct stat st;
        int code = 0;
        if (renameat2(dir, names[i], dir, [name fileSystemRepresentation], RENAME_NOREPLACE)) {
            code = errno;
            if ((code == EINVAL || code == ENOSYS || code == EOPNOTSUPP) &&
                fstatat(dir, [name fileSystemRepresentation], &st, AT_SYMLINK_NOFOLLOW) && errno == ENOENT)
                code = renameat(dir, names[i], dir, [name fileSystemRepresentation]) ? errno : 0;
        }
        if (code) { refused = code; continue; }
        [renamed addObject:name];
        if (info >= 0) {
            // What Trash knows about it goes by the same name.
            char old[NAME_MAX + 16];
            snprintf(old, sizeof old, "%s.trashinfo", names[i]);
            renameat2(info, old, info, [[name stringByAppendingString:@".trashinfo"] fileSystemRepresentation], RENAME_NOREPLACE);
        }
    }
    treeForget(names, count);
    if (info >= 0) close(info);
    close(dir);
    if (refused && ![renamed count]) { [ask fail:refused reason:nil]; return nil; }
    return [NSArray arrayWithObjects:renamed, [NSNumber numberWithInt:refused], nil];
}
