// SPDX-License-Identifier: GPL-2.0-or-later
// A transfer captures both ends once. Only the main thread owns the queue,
// selection and presentation. A worker owns a single submitted item.
#include <sys/stat.h>
#include <sys/file.h>
#include <fcntl.h>
#include <gio/gio.h>
#import "FilesDisk.inc"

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

static BOOL publishPath(NSString *from, NSString *to)
{
    return renameat2(AT_FDCWD,[from fileSystemRepresentation],
                     AT_FDCWD,[to fileSystemRepresentation],RENAME_NOREPLACE) == 0;
}

static NSString *trashFolder(void)
{
    return [[NSString stringWithUTF8String:g_get_user_data_dir()] stringByAppendingPathComponent:@"Trash/files"];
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

static NSDictionary *trashedMachine(NSString *entry)
{
    NSString *parent = [entry stringByDeletingLastPathComponent];
    if (![parent isEqual:trashFolder()] || !isTrashDirectory(parent)) return nil;
    struct stat st;
    if (lstat([entry fileSystemRepresentation], &st) || !S_ISDIR(st.st_mode) ||
        st.st_uid != getuid() || (st.st_mode & 077) || !plainPath(entry)) return nil;
    NSString *original = originalPath(entry);
    NSString *library = [[NSString stringWithUTF8String:g_get_user_data_dir()]
        stringByAppendingPathComponent:@"lumenstep/virtual-machines"];
    NSString *identifier = [original lastPathComponent];
    if (![[original stringByDeletingLastPathComponent] isEqual:library] || !machineID(identifier)) return nil;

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

static NSString *describeFile(NSString *path)
{
    NSDictionary *a = [[NSFileManager defaultManager] attributesOfItemAtPath:path error:NULL];
    NSString *type = [[a fileType] isEqual:NSFileTypeDirectory] ? @"Folder" :
        [[a fileType] isEqual:NSFileTypeSymbolicLink] ? @"Link" : @"File";
    if (!a) return [path stringByAppendingString:@"\nUnavailable"];
    NSDate *changed = [a fileModificationDate];
    return [NSString stringWithFormat:@"%@\n%@ · %@ · %@",path,type,formatByteSize([a fileSize]),
        changed ? LMFormatDateTime(changed,nil,LMDateYear|LMDateSeconds) : @"Unknown modification time"];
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
    FilesReadImage      // source is the drive's device, target the new image
} FilesOperation;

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
    NSString *reviewedStamp, *alternative, *reviewedTarget, *incoming, *inTheWay;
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
    volatile FilesDiskStage diskStage;
    volatile int archiveCancelFlag;
    volatile unsigned long long subCompleted;
    volatile unsigned long long subTotal;
    volatile BOOL subBytes;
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

static void filesCopyProgress(goffset current, goffset total, gpointer data)
{
    FilesTransfer *item = (FilesTransfer *)data;
    if (total <= 0) return;
    item->subCompleted = (unsigned long long)current;
    item->subTotal = (unsigned long long)total;
    item->subBytes = YES;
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
    }
    item->protectedSource = kind != FilesCopy && kind != FilesRestore &&
                            kind != FilesCompress && kind != FilesExtract &&
                            isProtectedItemPath(path);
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
        return [NSString stringWithFormat:@"%lu items → %@",
            (unsigned long)[archiveSources count], [target lastPathComponent]];
    }
    if (operation == FilesExtract && [archiveEntryPath length]) {
        return [NSString stringWithFormat:@"%@ (from %@)",
            [archiveEntryPath lastPathComponent], [source lastPathComponent]];
    }
    if (operation == FilesReadImage) return drive->title;
    return [source lastPathComponent];
}
- (NSString *)incomingDescription
{
    if (operation == FilesReadImage) return [NSString stringWithFormat:@"Image of %@",[drive label]];
    if (operation == FilesExtract && [archiveEntryPath length]) {
        LMFSNode *vn = [LMFSNode nodeWithPath:LMArchiveVirtualPath(source, archiveEntryPath)];
        if (vn && [vn isValid]) {
            return [NSString stringWithFormat:@"%@  (inside %@)\n%@ · %@",
                archiveEntryPath, [source lastPathComponent],
                [vn isDirectory] ? @"Folder" : @"File",
                [vn isDirectory] ? @"Archive folder" : [vn sizeDescription]];
        }
    }
    if (operation == FilesCompress && [archiveSources count] > 1) {
        return [NSString stringWithFormat:@"%lu selected items\n%@",
            (unsigned long)[archiveSources count], LMArchiveKindDescription(archiveFormat)];
    }
    return describeFile(source);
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
        { @"Create image in", @"Creating image in", @"Image created in" } };
    NSString *verb = verbs[operation][tense];
    if (operation == FilesWriteImage) {
        if (tense == 1 && diskStage != FilesDiskCopying)
            verb = diskStage == FilesDiskChecking ? @"Checking" : diskStage == FilesDiskErasing ? @"Erasing" :
                diskStage == FilesDiskFinishing ? @"Finishing" : @"Preparing";
        if (tense == 2 && !drive->optical) verb = @"Written and checked on";
        return [NSString stringWithFormat:@"%@ “%@”",verb,drive->title];
    }
    if (operation == FilesTrash || operation == FilesDelete || ![target length]) return verb;
    NSString *folder = [target stringByDeletingLastPathComponent];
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
    same = [[facts objectForKey:@"same"] boolValue];
}
- (void)dealloc
{
    [machineFiles release]; [machineInfo release];
    [source release]; [target release]; [revision release]; [destinationID release];
    [committed release]; [reason release]; [reviewedStamp release]; [alternative release];
    [reviewedTarget release]; [incoming release]; [inTheWay release]; [undo release];
    [archiveSources release]; [archiveSourceStamps release]; [archiveEntryPath release]; [drive release]; [installer release];
    g_object_unref(cancel);
    [super dealloc];
}
- (BOOL)canRetry
{
    // Writing again needs a new review: the drive may hold something else by then.
    return !uncertain && !complete && !skipped && reason && operation != FilesDelete && operation != FilesWriteImage;
}
- (FilesTransfer *)inverse
{
    if (!committed || operation == FilesDelete || operation == FilesWriteImage || cloud) return nil;
    BOOL trash = (operation == FilesCopy || operation == FilesRestore ||
                  operation == FilesCompress || operation == FilesExtract || operation == FilesReadImage);
    FilesTransfer *back = [FilesTransfer from:target to:trash ? nil : source
        operation:trash ? FilesTrash : operation == FilesTrash ? FilesRestore : FilesMove];
    back->originalOperation = originalOperation;
    [back->revision release]; back->revision = [committed copy];
    return back;
}
- (NSString *)trash
{
    NSString *identity = fileStamp(source,YES);
    GFile *file = g_file_new_for_path([source fileSystemRepresentation]);
    GError *error = NULL;
    BOOL ok = g_file_trash(file,cancel,&error);
    g_object_unref(file);
    if (!ok) {
        NSString *failure = error ? [NSString stringWithUTF8String:error->message] : @"Trash unavailable";
        g_clear_error(&error);
        return failure;
    }
    // GIO chooses the final trash name. Match the moved inode and metadata,
    // never guess from the old basename or a timestamp.
    NSString *dir = trashFolder();
    for (NSString *name in [[NSFileManager defaultManager] contentsOfDirectoryAtPath:dir error:NULL]) {
        NSString *entry = [dir stringByAppendingPathComponent:name];
        if ([identity isEqual:fileStamp(entry,YES)] && [source isEqual:originalPath(entry)]) {
            target = [entry copy];
            break;
        }
    }
    return nil;
}
- (NSString *)removeOriginal
{
    NSString *parent = [target stringByDeletingLastPathComponent];
    if (![destinationID isEqual:fileStamp(parent,YES)]) return @"Destination changed. Original retained.";
    int fd = open([parent fileSystemRepresentation],O_RDONLY|O_DIRECTORY|O_NOFOLLOW);
    BOOL synced = fd >= 0 && !fsync(fd);
    if (fd >= 0) close(fd);
    if (!synced) return @"Copied. Original remains. Could not sync the destination.";
    if (![committed isEqual:fileStamp(target,NO)] || ![revision isEqual:fileStamp(source,NO)] ||
        !plainPath(source) || !plainPath(target) || g_cancellable_is_cancelled(cancel) ||
        ![[NSFileManager defaultManager] contentsEqualAtPath:source andPath:target] ||
        unlink([source fileSystemRepresentation]))
        return @"Copied. Original remains. Retry checks both files before removing the original.";
    return nil;
}
- (NSString *)copyAndVerify:(BOOL)move directory:(BOOL)directory
{
    if (move && directory) return @"Cross-volume folder moves are unavailable. Use Copy instead.";
    // Stage beside the destination, never merge into an existing tree.
    NSString *parent = [target stringByDeletingLastPathComponent];
    NSString *tmp = [parent stringByAppendingPathComponent:
        [@".lumen-transfer-" stringByAppendingString:[[NSUUID UUID] UUIDString]]];
    if (mkdir([tmp fileSystemRepresentation],0700)) return @"Cannot stage a copy in this folder.";
    NSString *stage = [tmp stringByAppendingPathComponent:@"data"];
    NSFileManager *fm = [NSFileManager defaultManager];
    NSString *failure = nil;
    if (directory) {
        NSError *error = nil;
        if (![fm copyItemAtPath:source toPath:stage error:&error])
            failure = [error localizedDescription] ?: @"Cannot copy the folder.";
    } else {
        GFile *input = g_file_new_for_path([source fileSystemRepresentation]);
        GFile *output = g_file_new_for_path([stage fileSystemRepresentation]);
        GError *error = NULL;
        if (!g_file_copy(input,output,G_FILE_COPY_NOFOLLOW_SYMLINKS,cancel,filesCopyProgress,self,&error))
            failure = error ? [NSString stringWithUTF8String:error->message] : @"Cannot copy this file.";
        g_clear_error(&error);
        g_object_unref(input); g_object_unref(output);
        if (!failure && move) {
            int fd = open([stage fileSystemRepresentation],O_RDONLY|O_NOFOLLOW);
            if (fd < 0 || fsync(fd) || ![fm contentsEqualAtPath:source andPath:stage])
                failure = @"Could not verify the copy. Original retained.";
            if (fd >= 0) close(fd);
        }
    }
    if (!failure && (![revision isEqual:fileStamp(source,NO)] || !plainPath(source) ||
        ![destinationID isEqual:fileStamp(parent,YES)] || !plainPath(parent)))
        failure = @"Source or destination changed during copy.";
    if (g_cancellable_is_cancelled(cancel)) failure = @"Canceled";
    if (!failure && !publishPath(stage,target)) {
        collision = errno == EEXIST;
        failure = collision ? @"Name already in use" : @"Could not publish the copy safely.";
    }
    [fm removeItemAtPath:tmp error:NULL];
    if (failure || !move) return failure;
    committed = [fileStamp(target,NO) copy];
    return [self removeOriginal];
}
- (NSString *)executeArchiveCompress
{
    NSString *parent = [target stringByDeletingLastPathComponent];
    if (!plainPath(parent) || !isInsideRoot(parent) || ![destinationID isEqual:fileStamp(parent, YES)] ||
        isTrashDirectory(parent)) {
        return @"Destination missing, changed or unsafe.";
    }
    if (![archiveSources count] || [archiveSourceStamps count] != [archiveSources count]) {
        return @"Source changed or unavailable. Select it again.";
    }
    for (NSString *src in archiveSources) {
        NSString *wantStamp = [archiveSourceStamps objectForKey:src];
        if (!wantStamp || ![wantStamp isEqual:fileStamp(src, NO)] || !plainPath(src) || !isInsideRoot(src)) {
            return @"Source changed or unavailable. Select it again.";
        }
    }
    if (fileStamp(target, YES)) {
        collision = YES;
        return @"Name already in use";
    }
    archiveCancelFlag = g_cancellable_is_cancelled(cancel) ? 1 : 0;
    subCompleted = 0ULL;
    subTotal = 0ULL;
    BOOL collided = NO;
    NSString *err = LMArchiveCreate(archiveSources, target, archiveFormat,
                                    &archiveCancelFlag, lmFilesTransferArchiveProgress, self, &collided);
    if (collided) {
        collision = YES;
        return @"Name already in use";
    }
    return err;
}

- (NSString *)executeArchiveExtract
{
    if (![revision isEqual:fileStamp(source, NO)] || !plainPath(source)) {
        return @"Archive changed or unavailable. Select it again.";
    }
    NSString *parent = [target stringByDeletingLastPathComponent];
    if (!plainPath(parent) || !isInsideRoot(parent) || ![destinationID isEqual:fileStamp(parent, YES)] ||
        isTrashDirectory(parent)) {
        return @"Destination missing, changed or unsafe.";
    }
    archiveCancelFlag = g_cancellable_is_cancelled(cancel) ? 1 : 0;
    subCompleted = 0ULL;
    subTotal = 0ULL;

    LMArchiveExtractResult res;
    if ([archiveEntryPath length]) {
        if (fileStamp(target, YES)) {
            collision = YES;
            return @"Name already in use";
        }
        res = LMArchiveExtractSubtree(source, archiveEntryPath, target,
                                      &archiveCancelFlag, lmFilesTransferArchiveProgress, self);
    } else {
        if (explicitTargetPath && fileStamp(target, YES)) {
            collision = YES;
            return @"Name already in use";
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
        return @"Name already in use";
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
    if (committed) return [self removeOriginal];
    if (![revision isEqual:fileStamp(source,NO)] || !plainPath(source))
        return @"Source changed or unavailable. Select it again.";
    if (protectedSource)
        return @"This item is protected or read-only.";
    if (cloud && operation != FilesCopy) return @"Move unavailable for cloud storage. Use Copy.";
    if (machineFiles) return [self executeMachine];
    if (operation == FilesTrash) return [self trash];
    if (operation == FilesDelete) {
        // Never recursively unlink descendants that were absent from review.
        struct stat st;
        if (lstat([source fileSystemRepresentation],&st)) return @"Item unavailable.";
        if (S_ISDIR(st.st_mode)) {
            if (rmdir([source fileSystemRepresentation]))
                return @"Cannot permanently delete this folder. Check that it is empty and writable.";
        } else if (unlink([source fileSystemRepresentation])) return @"Could not delete this file.";
        if (isTrashDirectory([source stringByDeletingLastPathComponent]))
            unlink([trashInfo(source) fileSystemRepresentation]);
        return nil;
    }
    NSString *parent = [target stringByDeletingLastPathComponent];
    if (!plainPath(parent) || !isInsideRoot(parent) || ![destinationID isEqual:fileStamp(parent,YES)] ||
        isDescendantOrSame(parent,source) || isTrashDirectory(parent))
        return @"Destination missing, changed or unsafe.";
    if ([target isEqual:source]) return @"Already in this folder.";
    if (operation == FilesRestore && ![originalPath(source) length]) return @"Missing Trash information.";
    if (fileStamp(target,YES)) { collision = YES; return @"Name already in use"; }
    struct stat st;
    if (lstat([source fileSystemRepresentation],&st) || !(S_ISREG(st.st_mode) || S_ISDIR(st.st_mode)))
        return @"Unsupported file type.";
    if (operation == FilesCopy) return [self copyAndVerify:NO directory:S_ISDIR(st.st_mode)];
    if (!publishPath(source,target)) {
        int code = errno;
        if (code == EXDEV && operation == FilesMove) return [self copyAndVerify:YES directory:S_ISDIR(st.st_mode)];
        collision = code == EEXIST;
        return [NSString stringWithUTF8String:strerror(code)];
    }
    if (operation == FilesRestore) unlink([trashInfo(source) fileSystemRepresentation]);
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
            return @"Destination changed. Retry to review again.";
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
