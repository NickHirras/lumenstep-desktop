// SPDX-License-Identifier: GPL-2.0-or-later
// Browsing a folder of photos: memory stays level, going back is instant, a
// changed photo is shown as it is now, and the ones passed by are not decoded.
// Usage: preview-test PHOTO... (4000 by 3000 each), inside the test container.
#define _GNU_SOURCE
#import "../kit/LumenKit.h"
#import "../kit/LumenSelection.h"
#import "LMFSNode.h"
#import "LMFSNode.inc"
#import "FilesTypes.inc"
#include <assert.h>

static long megabytes(void)
{
    long all = 0, held = 0;
    FILE *file = fopen("/proc/self/statm","r");
    assert(fscanf(file,"%ld %ld",&all,&held) == 2);
    fclose(file);
    return held * sysconf(_SC_PAGESIZE) >> 20;
}

static NSImage *show(NSString *path, double *took)
{
    double began = lmDiskNow();
    for (;;) {
        NSAutoreleasePool *pool = [NSAutoreleasePool new];
        filesPreviewPending = NO;
        NSImage *picture = [readNodePicture([LMFSNode nodeWithPath:path],FilesPictureLimit) retain];
        double turn = lmDiskNow() - began;
        if (!filesPreviewPending) {
            [pool drain];
            if (took) *took = turn;
            return [picture autorelease];
        }
        assert(turn < 20);
        [[NSRunLoop currentRunLoop] runMode:NSDefaultRunLoopMode beforeDate:[NSDate dateWithTimeIntervalSinceNow:.05]];
        [pool drain];
    }
}

int main(int argc, char **argv)
{
    NSAutoreleasePool *pool = [NSAutoreleasePool new];
    [NSApplication sharedApplication];
    NSMutableArray *photos = [NSMutableArray array];
    for (int i = 1; i < argc; i++) [photos addObject:[NSString stringWithUTF8String:argv[i]]];
    assert([photos count] >= 12);
    long start = megabytes(), most = 0;
    double slowest = 0, took;
    for (NSString *path in photos) {
        NSAutoreleasePool *each = [NSAutoreleasePool new];
        NSImage *picture = show(path,&took);
        assert(picture && [picture size].width == 4000 && [picture size].height == 3000);
        NSImageRep *rep = [[picture representations] objectAtIndex:0];
        assert([rep pixelsWide] == LMFSPictureEdge);
        slowest = MAX(slowest,took);
        most = MAX(most,megabytes() - start);
        [each drain];
    }
    assert([LMFSPreviews shared]->bytes <= LMFSKeptBytes);
    // Before, each photo stayed for good: 35 MB apiece and 490 for fourteen.
    printf("%lu photos: %ld MB more at most, %.0f ms for the slowest\n",(unsigned long)[photos count],most,slowest * 1000);
    assert(most < 200);
    // Back to the one before: at once.
    show([photos objectAtIndex:[photos count] - 2],&took);
    assert(took < 0.02);
    // Its file has changed since.
    NSString *last = [photos lastObject];
    assert([[NSData dataWithContentsOfFile:[photos objectAtIndex:0]] writeToFile:last atomically:YES]);
    [[LMDisk shared] forget:last];
    show(last,&took);
    assert(took > 0.005);
    // Arrow quickly through all of them. Only the one it ends on has to be shown.
    for (NSUInteger i = 0; i < [photos count]; i++) {
        LMFSPicture([photos objectAtIndex:i],FilesPictureLimit,NULL);
        assert([LMFSPreviews shared]->bytes <= LMFSKeptBytes);
    }
    assert(show(last,&took) && took < 2);
    // Text is kept the same way, and a disk remembers neither.
    NSString *note = [[last stringByDeletingLastPathComponent] stringByAppendingPathComponent:@"note.txt"];
    assert([@"one\n" writeToFile:note atomically:YES encoding:NSUTF8StringEncoding error:NULL]);
    assert([extractTextPreview([LMFSNode nodeWithPath:note],NULL) isEqual:@"one\n"]);
    assert(![[LMDisk shared] known:@"data" path:note] && ![[LMDisk shared] known:@"data" path:last]);
    assert([@"other\n" writeToFile:note atomically:YES encoding:NSUTF8StringEncoding error:NULL]);
    assert([extractTextPreview([LMFSNode nodeWithPath:note],NULL) isEqual:@"other\n"]);
    puts("Photos stay small in memory, come back at once and follow their files");
    [pool drain];
    return 0;
}
