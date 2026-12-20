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
    assert([changed writeToFile:dest atomically:NO]);
    assert([move execute] && [[fm contentsAtPath:path] isEqual:data] && [[fm contentsAtPath:dest] isEqual:changed]);
    move = [FilesTransfer from:path to:[folder stringByAppendingPathComponent:@"target"] operation:FilesMove];
    assert([changed writeToFile:path atomically:NO]);
    assert([move execute] && ![fm fileExistsAtPath:move->target] && [[fm contentsAtPath:path] isEqual:changed]);
    assert([fm removeItemAtPath:folder error:NULL] && [fm removeItemAtPath:other error:NULL]);
    puts("Cross-device move, interrupted removal, retry, collision and changed files passed");
    [pool drain];
    return 0;
}
