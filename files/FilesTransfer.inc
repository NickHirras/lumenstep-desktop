// SPDX-License-Identifier: GPL-2.0-or-later
// A transfer captures both ends once. Only the main thread owns the queue,
// selection and presentation. A worker owns a single submitted item.
#include <sys/stat.h>
#include <fcntl.h>
#include <gio/gio.h>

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
    if (!plainPath(info)) return nil;
    NSString *text = [NSString stringWithContentsOfFile:info encoding:NSUTF8StringEncoding error:NULL];
    for (NSString *line in [text componentsSeparatedByString:@"\n"]) {
        if (![line hasPrefix:@"Path="]) continue;
        NSString *path = [[line substringFromIndex:5] stringByReplacingPercentEscapesUsingEncoding:NSUTF8StringEncoding];
        if ([path isAbsolutePath] && [[path stringByStandardizingPath] isEqual:path] &&
            isStrictlyInsideRoot(path)) return path;
    }
    return nil;
}

static NSString *describeFile(NSString *path)
{
    NSDictionary *a = [[NSFileManager defaultManager] attributesOfItemAtPath:path error:NULL];
    NSString *type = [[a fileType] isEqual:NSFileTypeDirectory] ? @"Folder" :
        [[a fileType] isEqual:NSFileTypeSymbolicLink] ? @"Link" : @"File";
    if (!a) return [path stringByAppendingString:@"\nUnavailable"];
    NSDateFormatter *date = [[[NSDateFormatter alloc] init] autorelease];
    [date setDateStyle:NSDateFormatterMediumStyle];
    [date setTimeStyle:NSDateFormatterMediumStyle];
    return [NSString stringWithFormat:@"%@\n%@ · %@ · %@",path,type,formatByteSize([a fileSize]),
        [date stringFromDate:[a fileModificationDate]] ?: @"Unknown modification time"];
}

typedef enum { FilesCopy, FilesMove, FilesTrash, FilesRestore, FilesDelete } FilesOperation;

@interface FilesTransfer : NSObject {
@public
    FilesOperation operation, originalOperation;
    NSString *source, *target, *revision, *destinationID, *committed, *reason;
    BOOL skipped, complete, collision, cloud, protectedSource, uncertain;
    GCancellable *cancel;
}
+ (instancetype)from:(NSString *)path to:(NSString *)destination operation:(FilesOperation)kind;
- (NSString *)execute;
- (FilesTransfer *)inverse;
- (BOOL)canRetry;
@end

@implementation FilesTransfer
+ (instancetype)from:(NSString *)path to:(NSString *)destination operation:(FilesOperation)kind
{
    FilesTransfer *item = [[[self alloc] init] autorelease];
    item->operation = item->originalOperation = kind;
    item->source = [path copy];
    item->target = [destination copy];
    item->revision = [fileStamp(path,NO) copy];
    item->destinationID = [fileStamp([destination stringByDeletingLastPathComponent],YES) copy];
    item->protectedSource = kind != FilesCopy && kind != FilesRestore && isProtectedItemPath(path);
    item->cloud = driveRoot(path) || (destination && driveRoot(destination));
    item->cancel = g_cancellable_new();
    return item;
}
- (void)dealloc
{
    [source release]; [target release]; [revision release]; [destinationID release];
    [committed release]; [reason release]; g_object_unref(cancel);
    [super dealloc];
}
- (BOOL)canRetry
{
    return !uncertain && !complete && !skipped && reason && operation != FilesDelete;
}
- (FilesTransfer *)inverse
{
    if (!complete || !committed || operation == FilesDelete || cloud) return nil;
    BOOL trash = operation == FilesCopy || operation == FilesRestore;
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
        if (!g_file_copy(input,output,G_FILE_COPY_NOFOLLOW_SYMLINKS,cancel,NULL,NULL,&error))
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
- (NSString *)execute
{
    collision = NO;
    if (g_cancellable_is_cancelled(cancel)) return @"Canceled";
    if (committed) return [self removeOriginal];
    if (![revision isEqual:fileStamp(source,NO)] || !plainPath(source))
        return @"Source changed or unavailable. Select it again.";
    if (protectedSource)
        return @"This item is protected or read-only.";
    if (cloud && operation != FilesCopy) return @"Move unavailable for cloud storage. Use Copy.";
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
@end
