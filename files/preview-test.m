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
    // The cover of a song comes from a stranger's file: small, upright, or nothing.
    NSData *plain = [NSData dataWithContentsOfFile:last];
    const uint8_t *p = [plain bytes];
    NSMutableData *turned = [NSMutableData dataWithBytes:p length:2];
    [turned appendBytes:"\xff\xe1\0\x22" "Exif\0\0MM\0*\0\0\0\x08\0\x01\x01\x12\0\x03\0\0\0\x01\0\x06\0\0\0\0\0\0" length:36];
    [turned appendBytes:p + 2 length:[plain length] - 2];
    NSImage *cover = coverPicture(plain);
    assert([cover size].width == 4000 && [[[cover representations] objectAtIndex:0] pixelsWide] == LMFSPictureEdge);
    cover = coverPicture(turned);
    assert([cover size].width == 3000 && [cover size].height == 4000 && [[[cover representations] objectAtIndex:0] pixelsHigh] == LMFSPictureEdge);
    NSMutableData *huge = [NSMutableData dataWithData:plain];
    uint8_t *h = [huge mutableBytes];
    for (NSUInteger i = 2; i + 9 < [huge length]; i += 2 + (h[i + 2] << 8 | h[i + 3]))
        if (h[i + 1] == 0xc0) { memset(h + i + 5,0xff,4); break; }
    assert(LMPhotoLook(huge).wide == 65535 && !coverPicture(huge));
    assert(!coverPicture([@"no picture" dataUsingEncoding:NSUTF8StringEncoding]) && !coverPicture([NSData data]) && !coverPicture(nil));
    // A long place keeps its end, the folder nearest to the item.
    assert([fittedPlace(@"Home / Pictures / DCIM / 100CANON",120) hasPrefix:@"… / "] && [fittedPlace(@"Home / Pictures / DCIM / 100CANON",120) hasSuffix:@"/ 100CANON"]);
    // Text is kept the same way, and a disk remembers neither.
    NSString *note = [[last stringByDeletingLastPathComponent] stringByAppendingPathComponent:@"note.txt"];
    assert([@"one\n" writeToFile:note atomically:YES encoding:NSUTF8StringEncoding error:NULL]);
    assert([extractTextPreview([LMFSNode nodeWithPath:note],NULL) isEqual:@"one\n"]);
    assert(![[LMDisk shared] known:@"data" path:note] && ![[LMDisk shared] known:@"data" path:last]);
    assert([@"other\n" writeToFile:note atomically:YES encoding:NSUTF8StringEncoding error:NULL]);
    assert([extractTextPreview([LMFSNode nodeWithPath:note],NULL) isEqual:@"other\n"]);

    // Text of any age is read, and something that is not text is not shown as such.
    #define TEXT(bytes) filesTextIn([NSData dataWithBytes:bytes length:sizeof(bytes) - 1])
    assert([TEXT("Gr\xc3\xbc\xc3\x9f" "e") isEqual:@"Grüße"] && [TEXT("Gr\xfc\xdf" "e 20 \x80") isEqual:@"Grüße 20 €"]);
    assert([TEXT("\xff\xfeG\0\xfc\0") isEqual:@"Gü"] && [TEXT("\xfe\xff\0G\0\xfc") isEqual:@"Gü"]);
    assert(!TEXT("\1\2\xfc") && !TEXT("a\0b") && !filesTextIn(nil));
    NSUInteger end = 0;
    assert(filesLineCount(@"one\r\ntwo\r\n",0,NULL) == 2 && filesLineCount(@"one\n\nthree",0,NULL) == 3 && !filesLineCount(@"\n\n",0,NULL));
    // A line ending that falls across two parts of the text is still one.
    NSString *across = [[@"" stringByPaddingToLength:1023 withString:@"x" startingAtIndex:0] stringByAppendingString:@"\r\nend\nmore"];
    assert(filesLineCount(across,2,&end) == 3 && end == 1028);
    // The pane gets the beginning of a long text, and the count of all of it.
    NSMutableString *many = [NSMutableString string];
    for (int i = 0; i < 100000; i++) [many appendString:@"7\n"];
    NSString *log = [note stringByAppendingPathExtension:@"txt"];
    assert([many writeToFile:log atomically:NO encoding:NSUTF8StringEncoding error:NULL]);
    assert([extractTextPreview([LMFSNode nodeWithPath:log],&end) length] < 100 && end == 100000);
    assert(!unlink([log fileSystemRepresentation]));
    puts("Photos stay small in memory, come back at once and follow their files");
    [pool drain];
    return 0;
}
