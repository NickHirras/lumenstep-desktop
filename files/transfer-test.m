// SPDX-License-Identifier: GPL-2.0-or-later
// Run only inside the disposable files/run test container.
#define _GNU_SOURCE
#import "../kit/LumenKit.h"
#import "../kit/LumenSelection.h"
#import "LMFSNode.h"
#import "LMFSNode.inc"
#import "FilesTypes.inc"
#import "FilesTransfer.inc"
#include <assert.h>

// Inject an interruption after publishing, before source removal.
@interface InterruptedTransfer : FilesTransfer
@end
@implementation InterruptedTransfer
- (NSString *)removeOriginal
{
    if (getenv("STOP_AFTER_COPY")) g_cancellable_cancel(cancel);
    return [super removeOriginal];
}
@end

int main(void)
{
    NSAutoreleasePool *pool = [NSAutoreleasePool new];
    assert([modeText(04755) isEqual:@"rwsr-xr-x  4755"]);
    assert([modeText(02640) isEqual:@"rw-r-S---  2640"]);
    assert([modeText(01777) isEqual:@"rwxrwxrwt  1777"]);
    char local[] = "/tmp/files-XXXXXX", remote[] = "/dev/shm/files-XXXXXX";
    assert(installedSession() && mkdtemp(local) && mkdtemp(remote));
    struct stat a,b;
    assert(!stat(local,&a) && !stat(remote,&b) && a.st_dev != b.st_dev);
    NSString *folder = [NSString stringWithUTF8String:local];
    NSString *other = [NSString stringWithUTF8String:remote];
    NSString *path = [folder stringByAppendingPathComponent:@"incoming"];
    NSString *dest = [other stringByAppendingPathComponent:@"published"];
    NSFileManager *fm = [NSFileManager defaultManager];
    NSData *data = [@"original" dataUsingEncoding:NSUTF8StringEncoding];
    NSData *changed = [@"external" dataUsingEncoding:NSUTF8StringEncoding];
    assert([data writeToFile:path atomically:NO]);
    // Directory URLs add a slash. Keep the drag-start revision key, but
    // do not turn a file, a link or a traversal into a valid directory.
    assert([droppedPath([folder stringByAppendingString:@"/"]) isEqual:folder]);
    assert(!droppedPath([path stringByAppendingString:@"/"]));
    assert(!droppedPath(@"relative") && !droppedPath((id)[NSNull null]));
    NSString *link = [folder stringByAppendingPathComponent:@"link"];
    assert(!symlink(remote,[link fileSystemRepresentation]));
    assert(!droppedPath([link stringByAppendingString:@"/"]));
    assert(!plainPath(droppedPath([folder stringByAppendingString:@"/../"])));
    // A name in use is known before any work. Two files of one size and
    // time count as the same item, and anything else does not.
    FilesTransfer *early = [FilesTransfer from:path to:dest operation:FilesCopy];
    assert(![early expectsCollision] && ![early matchesTarget]);
    assert(![early execute] && early->subBytes && early->subTotal == [data length]);
    assert([[early measure] hasSuffix:[@" of " stringByAppendingString:formatByteSize([data length])]]);
    NSString *done = [@"Copied to “" stringByAppendingString:[[other lastPathComponent] stringByAppendingString:@"”"]];
    assert([[early phrase:2] isEqual:done]);
    early = [FilesTransfer from:path to:dest operation:FilesCopy];
    assert([early expectsCollision] && [early matchesTarget]);
    assert([[@"a longer item" dataUsingEncoding:NSUTF8StringEncoding] writeToFile:dest atomically:NO]);
    assert([early expectsCollision] && ![early matchesTarget]);
    assert(![[FilesTransfer from:path to:nil operation:FilesTrash] expectsCollision]);
    assert(![[FilesTransfer from:path to:path operation:FilesCopy] expectsCollision]);
    assert(![[FilesTransfer from:folder to:other operation:FilesCopy] matchesTarget]);
    assert([fm removeItemAtPath:dest error:NULL]);
    FilesTransfer *move = [InterruptedTransfer from:path to:dest operation:FilesMove];
    setenv("STOP_AFTER_COPY","1",1);
    assert([move execute] && move->committed && [fm contentsEqualAtPath:path andPath:dest]);
    unsetenv("STOP_AFTER_COPY");
    g_cancellable_reset(move->cancel);
    assert(![move execute] && ![fm fileExistsAtPath:path] && [[fm contentsAtPath:dest] isEqual:data]);
    assert([data writeToFile:path atomically:NO]);
    move = [InterruptedTransfer from:path to:dest operation:FilesMove];
    assert([move execute] && move->collision);
    assert([fm removeItemAtPath:dest error:NULL]);
    setenv("STOP_AFTER_COPY","1",1);
    assert([move execute] && move->committed);
    unsetenv("STOP_AFTER_COPY");
    g_cancellable_reset(move->cancel);
    usleep(15000);
    assert([changed writeToFile:dest atomically:NO]);
    assert([move execute] && [[fm contentsAtPath:path] isEqual:data] && [[fm contentsAtPath:dest] isEqual:changed]);
    move = [FilesTransfer from:path to:[folder stringByAppendingPathComponent:@"target"] operation:FilesMove];
    usleep(15000);
    assert([changed writeToFile:path atomically:NO]);
    assert([move execute] && ![fm fileExistsAtPath:move->target] && [[fm contentsAtPath:path] isEqual:changed]);

    // Archive creation, virtual LMFSNode browsing, smart extraction, Keep Both collision & Undo inverse
    NSString *studyDir = [folder stringByAppendingPathComponent:@"Fieldwork"];
    assert([fm createDirectoryAtPath:[studyDir stringByAppendingPathComponent:@"Data"]
         withIntermediateDirectories:YES attributes:nil error:NULL]);
    assert([@"# North Shore\nLine two\n" writeToFile:[studyDir stringByAppendingPathComponent:@"Brief.md"]
                                          atomically:YES encoding:NSUTF8StringEncoding error:NULL]);
    assert([@"a,b\n1,2\n" writeToFile:[studyDir stringByAppendingPathComponent:@"Data/Counts.csv"]
                           atomically:YES encoding:NSUTF8StringEncoding error:NULL]);
    NSString *tarGz = [folder stringByAppendingPathComponent:@"Fieldwork.tar.gz"];
    FilesTransfer *comp = [FilesTransfer compressSources:[NSArray arrayWithObject:studyDir]
                                               toArchive:tarGz
                                                  format:LMArchiveFormatTarGz];
    assert(![comp execute]);
    comp->complete = YES;
    comp->committed = [fileStamp(comp->target, NO) copy];
    FilesTransfer *compUndo = [comp inverse];
    assert(compUndo && compUndo->operation == FilesTrash && compUndo->originalOperation == FilesCompress);

    LMFSNode *arcNode = [LMFSNode nodeWithPath:tarGz];
    assert([arcNode isValid] && [arcNode isArchive] && ![arcNode isDirectory]);
    assert([kind(arcNode) isEqualToString:@"Gzip TAR archive"]);
    assert([uniqueDestinationPath(folder, @"Fieldwork.tar.gz")
            isEqualToString:[folder stringByAppendingPathComponent:@"Fieldwork copy.tar.gz"]]);

    NSString *vRootPath = LMArchiveVirtualRootPath(tarGz);
    LMFSNode *vRoot = [LMFSNode nodeWithPath:vRootPath];
    assert([vRoot isValid] && [vRoot isDirectory] && [vRoot isVirtualArchiveEntry] && ![vRoot isWritable]);
    assert([[vRoot subNodes] count] == 1);
    NSString *vBriefPath = LMArchiveVirtualPath(tarGz, @"Fieldwork/Brief.md");
    LMFSNode *vBrief = [LMFSNode nodeWithPath:vBriefPath];
    assert([vBrief isValid] && ![vBrief isDirectory] && [vBrief isVirtualArchiveEntry]);
    assert([formatPermissions(vBrief) isEqualToString:@"Read Only (Archive)"]);
    NSUInteger lineCount = 0;
    NSString *snippet = extractTextPreview(vBrief, &lineCount);
    assert([snippet isEqualToString:@"# North Shore\nLine two\n"] && lineCount == 2);
    assert([droppedPath(vBriefPath) isEqualToString:vBriefPath]);
    assert([droppedPath([LMArchiveVirtualPath(tarGz, @"Fieldwork/Data") stringByAppendingString:@"/"])
            isEqualToString:LMArchiveVirtualPath(tarGz, @"Fieldwork/Data")]);

    // Extract into folder where Fieldwork already exists -> collision without overwrite, then Keep Both
    FilesTransfer *ext = [FilesTransfer extractArchive:tarGz entry:nil to:folder explicitTarget:NO];
    assert([ext execute] && ext->collision && ext->explicitTargetPath);
    assert([ext->target isEqualToString:studyDir]);
    NSString *altStudy = uniqueDestinationPath(folder, @"Fieldwork");
    [ext->target release];
    ext->target = [altStudy copy];
    assert(![ext execute] && [fm fileExistsAtPath:[altStudy stringByAppendingPathComponent:@"Data/Counts.csv"]]);
    ext->complete = YES;
    ext->committed = [fileStamp(ext->target, NO) copy];
    FilesTransfer *extUndo = [ext inverse];
    assert(extUndo && extUndo->operation == FilesTrash && extUndo->originalOperation == FilesExtract);

    // Selective subtree extraction across main-thread -> worker-thread pool drain
    FilesTransfer *subExt = nil;
    {
        NSAutoreleasePool *stagePool = [NSAutoreleasePool new];
        NSString *pickedCsv = [other stringByAppendingPathComponent:@"Counts.csv"];
        subExt = [[FilesTransfer extractArchive:tarGz
                                          entry:@"Fieldwork/Data/Counts.csv"
                                             to:pickedCsv
                                 explicitTarget:YES] retain];
        [stagePool drain];
    }
    NSAutoreleasePool *workerPool = [NSAutoreleasePool new];
    assert(![subExt execute] && [fm fileExistsAtPath:[other stringByAppendingPathComponent:@"Counts.csv"]]);
    [workerPool drain];
    [subExt release];

    assert([fm removeItemAtPath:folder error:NULL] && [fm removeItemAtPath:other error:NULL]);
    puts("Cross-device move, interrupted removal, retry, collision, archive virtual nodes and extraction passed");
    [pool drain];
    return 0;
}
