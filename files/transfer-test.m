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
#include <pthread.h>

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

// What a name conflict review says, and whether Keep Both still holds, is
// read by a reader thread or the worker and never by the main thread. Runs on
// a thread of its own, as it does in Files. `arg` is the source and the name
// in use.
static void *testConflictOffMain(void *arg)
{
    NSAutoreleasePool *pool = [NSAutoreleasePool new];
    NSString *path = [(NSArray *)arg objectAtIndex:0], *dest = [(NSArray *)arg objectAtIndex:1];
    assert(![NSThread isMainThread]);
    FilesTransfer *found = [FilesTransfer from:path to:dest operation:FilesCopy];
    NSDictionary *facts = [found collisionFacts];
    assert(facts && ![[facts objectForKey:@"same"] boolValue]);
    assert([[facts objectForKey:@"stamp"] isEqual:fileStamp(dest,NO)]);
    // Both are told apart by size, date and folder, and never by a raw path.
    NSString *folder = [NSString stringWithFormat:@" · from “%@”",LMWaitNameOf([path stringByDeletingLastPathComponent])];
    assert([[facts objectForKey:@"inTheWay"] isEqual:describeFile(dest)] && [describeFile(dest) hasPrefix:@"File · "]);
    assert([[facts objectForKey:@"incoming"] isEqual:[describeFile(path) stringByAppendingString:folder]]);
    NSString *beside = [facts objectForKey:@"alternative"];
    assert(![beside isEqual:dest] && !fileStamp(beside,YES));
    assert(!found->expected && !found->alternative);      // Looking changes nothing.
    [found takeCollisionFacts:facts];
    assert(found->expected && [found->alternative isEqual:beside] && found->incoming && found->inTheWay);
    // Keep Both writes beside the item in the way while that is as reviewed.
    found->reviewedTarget = found->target;
    found->target = [beside copy];
    found->keepsBoth = YES;
    assert(![found run] && !found->stale && found->committed && found->undo && fileStamp(beside,YES));
    assert(found->undo->operation == FilesTrash && [found->undo->source isEqual:beside]);
    assert(!unlink([beside fileSystemRepresentation]));
    // Once it has changed, nothing is written and the item says so.
    FilesTransfer *late = [FilesTransfer from:path to:dest operation:FilesCopy];
    [late takeCollisionFacts:[late collisionFacts]];
    assert([[@"changed since the review" dataUsingEncoding:NSUTF8StringEncoding] writeToFile:dest atomically:NO]);
    late->reviewedTarget = late->target;
    late->target = [late->alternative copy];
    late->keepsBoth = YES;
    assert([[late run] hasPrefix:@"That folder changed"] && late->stale && !late->collision && !late->undo);
    assert(!fileStamp(late->target,YES));
    // A name that is free has nothing to review, and a conflict the worker
    // runs into comes back with what the review will say.
    assert(![[FilesTransfer from:path to:beside operation:FilesCopy] collisionFacts]);
    FilesTransfer *met = [FilesTransfer from:path to:dest operation:FilesCopy];
    met->collides = 0;      // The plan saw a free name a moment before.
    assert([met run] && met->collision && met->expected && met->alternative && met->inTheWay && !met->undo);
    [pool drain];
    return NULL;
}

static void testMachineTrash(NSString *data)
{
    NSFileManager *fm = [NSFileManager defaultManager];
    NSString *trash = trashFolder();
    assert([trash isEqual:[data stringByAppendingPathComponent:@"Trash/files"]]);
    setenv("LUMEN_TRASH", [trash fileSystemRepresentation], 1);
    NSString *entry = [trash stringByAppendingPathComponent:@"Example (Virtual Machine)"];
    NSString *info = trashInfo(entry);
    NSString *identifier = @"00112233445566778899aabbccddeeff";
    NSString *library = [data stringByAppendingPathComponent:@"lumenstep/virtual-machines"];
    NSString *original = [library stringByAppendingPathComponent:identifier];
    for (NSString *dir in [NSArray arrayWithObjects:library, entry, [info stringByDeletingLastPathComponent], nil])
        assert([fm createDirectoryAtPath:dir withIntermediateDirectories:YES attributes:nil error:NULL]);
    assert(!chmod([entry fileSystemRepresentation], 0700));
    NSString *metadata = [NSString stringWithFormat:@"[Trash Info]\nPath=%@\nDeletionDate=2026-12-24T11:11:11\n", original];
    assert([metadata writeToFile:info atomically:YES encoding:NSUTF8StringEncoding error:NULL]);
    NSString *activeSlot = @"11112222333344445555666677778888";
    NSString *pointSlot = @"aaaabbbbccccddddeeeeffff00001111";
    NSString *disk = [entry stringByAppendingPathComponent:[@"disk-" stringByAppendingString:activeSlot]];
    NSString *pointDisk = [entry stringByAppendingPathComponent:[@"disk-" stringByAppendingString:pointSlot]];
    NSString *pointVariables = [entry stringByAppendingPathComponent:[@"variables-" stringByAppendingString:pointSlot]];
    NSString *config = [entry stringByAppendingPathComponent:@"machine.json"];
    NSString *lease = [entry stringByAppendingPathComponent:@"lease"];
    NSString *extra = [entry stringByAppendingPathComponent:@"notes"];
    NSString *json = [NSString stringWithFormat:@"{\"id\":\"%@\",\"trashed\":0,\"active\":\"%@\",\"points\":[{\"id\":\"0123456789abcdef0123456789abcdef\",\"slot\":\"%@\"}]}", identifier, activeSlot, pointSlot];
    assert([json writeToFile:config atomically:YES encoding:NSUTF8StringEncoding error:NULL]);
    assert([fm createFileAtPath:disk contents:nil attributes:nil]);
    assert([fm createFileAtPath:pointDisk contents:nil attributes:nil]);
    assert([fm createFileAtPath:pointVariables contents:nil attributes:nil]);
    assert([fm createFileAtPath:lease contents:nil attributes:nil]);
    FilesTransfer *remove = [FilesTransfer from:entry to:nil operation:FilesDelete];
    assert(remove->machineFiles && [remove->machineFiles count] == 5);
    assert([@"edited" writeToFile:disk atomically:NO encoding:NSUTF8StringEncoding error:NULL]);
    assert([remove execute] && [fm fileExistsAtPath:disk]);
    assert([fm createFileAtPath:extra contents:nil attributes:nil]);
    remove = [FilesTransfer from:entry to:nil operation:FilesDelete];
    assert(!remove->machineFiles && [remove execute] && [fm fileExistsAtPath:extra]);
    assert([fm removeItemAtPath:extra error:NULL]);
    NSString *link = [entry stringByAppendingPathComponent:@"disc.iso"];
    assert(!symlink([disk fileSystemRepresentation], [link fileSystemRepresentation]));
    assert(!trashedMachine(entry) && !unlink([link fileSystemRepresentation]));
    int fd = open([lease fileSystemRepresentation], O_RDONLY);
    assert(fd >= 0 && !flock(fd, LOCK_EX));
    assert([[FilesTransfer from:entry to:nil operation:FilesDelete] execute]);
    assert([[FilesTransfer from:entry to:original operation:FilesRestore] execute]);
    close(fd);
    assert(!mkdir([original fileSystemRepresentation], 0700));
    assert([[FilesTransfer from:entry to:original operation:FilesRestore] execute]);
    assert([fm fileExistsAtPath:info] && !rmdir([original fileSystemRepresentation]));
    assert(![[FilesTransfer from:entry to:original operation:FilesRestore] execute]);
    assert(![fm fileExistsAtPath:info] && [fm fileExistsAtPath:[original stringByAppendingPathComponent:[disk lastPathComponent]]] &&
        [fm fileExistsAtPath:[original stringByAppendingPathComponent:[pointDisk lastPathComponent]]] &&
        [fm fileExistsAtPath:[original stringByAppendingPathComponent:[pointVariables lastPathComponent]]]);
    assert(!rename([original fileSystemRepresentation], [entry fileSystemRepresentation]));
    assert([metadata writeToFile:info atomically:YES encoding:NSUTF8StringEncoding error:NULL]);
    NSString *otherSlot = @"22223333444455556666777788889999";
    NSString *otherDisk = [entry stringByAppendingPathComponent:[@"disk-" stringByAppendingString:otherSlot]];
    assert([fm createFileAtPath:otherDisk contents:nil attributes:nil]);
    NSString *badJSON = [NSString stringWithFormat:@"{\"id\":\"%@\",\"trashed\":0,\"active\":\"%@\",\"points\":[{\"id\":\"0123456789abcdef0123456789abcdef\",\"slot\":\"%@\"},{\"id\":\"0123456789abcdef0123456789abcdef\",\"slot\":\"%@\"}]}", identifier, activeSlot, pointSlot, otherSlot];
    assert([badJSON writeToFile:config atomically:YES encoding:NSUTF8StringEncoding error:NULL]);
    assert(!trashedMachine(entry));
    assert([json writeToFile:config atomically:YES encoding:NSUTF8StringEncoding error:NULL]);
    assert([fm removeItemAtPath:otherDisk error:NULL]);
    remove = [FilesTransfer from:entry to:nil operation:FilesDelete];
    assert([metadata writeToFile:info atomically:YES encoding:NSUTF8StringEncoding error:NULL]);
    assert([remove execute] && [fm fileExistsAtPath:disk]);
    assert(![[FilesTransfer from:entry to:nil operation:FilesDelete] execute]);
    assert(![fm fileExistsAtPath:info] && ![fm fileExistsAtPath:entry]);
    NSString *legacyEntry = [trash stringByAppendingPathComponent:@"Legacy Virtual Machine"];
    NSString *legacyID = @"ffeeddccbbaa99887766554433221100";
    NSString *legacyOriginal = [library stringByAppendingPathComponent:legacyID];
    NSString *legacyInfo = trashInfo(legacyEntry);
    assert([fm createDirectoryAtPath:legacyEntry withIntermediateDirectories:YES attributes:nil error:NULL]);
    assert(!chmod([legacyEntry fileSystemRepresentation], 0700));
    NSString *legacyMetadata = [NSString stringWithFormat:@"[Trash Info]\nPath=%@\nDeletionDate=2026-12-24T11:11:11\n", legacyOriginal];
    NSString *legacyConfig = [NSString stringWithFormat:@"{\"id\":\"%@\",\"trashed\":0}", legacyID];
    assert([legacyMetadata writeToFile:legacyInfo atomically:YES encoding:NSUTF8StringEncoding error:NULL]);
    assert([legacyConfig writeToFile:[legacyEntry stringByAppendingPathComponent:@"machine.json"] atomically:YES encoding:NSUTF8StringEncoding error:NULL]);
    assert([fm createFileAtPath:[legacyEntry stringByAppendingPathComponent:@"disk"] contents:nil attributes:nil]);
    assert([fm createFileAtPath:[legacyEntry stringByAppendingPathComponent:@"lease"] contents:nil attributes:nil]);
    assert(trashedMachine(legacyEntry));
    assert([fm removeItemAtPath:legacyEntry error:NULL] && [fm removeItemAtPath:legacyInfo error:NULL]);
    puts("Virtual machine restore points, collision, changed review, lock and safe deletion passed");
}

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
    setenv("XDG_DATA_HOME", local, 1);
    testMachineTrash(folder);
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
    pthread_t reader;
    assert(!pthread_create(&reader,NULL,testConflictOffMain,[NSArray arrayWithObjects:path,dest,nil]));
    pthread_join(reader,NULL);
    assert([[@"a longer item" dataUsingEncoding:NSUTF8StringEncoding] writeToFile:dest atomically:NO]);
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
    assert([kind([LMFSNode nodeWithPath:@"/tmp/Trail.PDF"]) isEqual:@"PDF document"]);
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
