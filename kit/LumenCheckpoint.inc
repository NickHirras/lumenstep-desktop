// SPDX-License-Identifier: LGPL-2.1-or-later
#pragma once
#import "LumenCheckpoint.h"
#include <errno.h>
#include <fcntl.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>

// Stage privately in the destination directory. Until rename succeeds, the
// previous checkpoint remains intact, even on a short write or a full disk.
static BOOL LMWriteCheckpoint(NSData *data, NSString *path) {
    NSString *dir = [path stringByDeletingLastPathComponent];
    if (![dir length]) dir = @".";
    NSDictionary *attrs = [NSDictionary dictionaryWithObject:[NSNumber numberWithInt:0700]
                                                     forKey:NSFilePosixPermissions];
    if (![[NSFileManager defaultManager] createDirectoryAtPath:dir
                                  withIntermediateDirectories:YES attributes:attrs error:NULL]) return NO;
    int directory = open([dir fileSystemRepresentation], O_RDONLY | O_DIRECTORY | O_CLOEXEC);
    if (directory < 0) return NO;
    NSString *pattern = [dir stringByAppendingPathComponent:@".lumen.XXXXXX"];
    char *temp = strdup([pattern fileSystemRepresentation]);
    int fd = temp ? mkstemp(temp) : -1;
    BOOL ok = NO;
    if (fd >= 0) {
        const char *bytes = [data bytes];
        NSUInteger remaining = [data length];
        while (remaining) {
            ssize_t n = write(fd, bytes, remaining);
            if (n < 0 && errno == EINTR) continue;
            if (n <= 0) break;
            bytes += n;
            remaining -= n;
        }
        ok = !remaining && !fsync(fd);
        if (close(fd)) ok = NO;
        if (ok && !rename(temp, [path fileSystemRepresentation])) {
            ok = !fsync(directory);
        } else {
            unlink(temp);
            ok = NO;
        }
    }
    free(temp);
    close(directory);
    return ok;
}

@implementation LMCheckpoint
- (instancetype)initWithPath:(NSString *)destination byteLimit:(NSUInteger)bytes {
    if (!(self = [super init])) return nil;
    path = [destination copy];
    limit = bytes;
    writer = [NSOperationQueue new];
    [writer setMaxConcurrentOperationCount:1];
    return self;
}
- (void)dealloc {
    [path release];
    [writer release];
    [super dealloc];
}
- (BOOL)failed { return failed; }
- (NSDictionary *)restore {
    NSData *data = [NSData dataWithContentsOfFile:path];
    if (![data length] || [data length] > limit) return nil;
    id value = [NSPropertyListSerialization propertyListWithData:data
        options:NSPropertyListImmutable format:NULL error:NULL];
    return ([value isKindOfClass:[NSDictionary class]] && [(NSDictionary *)value count]) ? value : nil;
}
- (BOOL)writeSnapshot:(NSDictionary *)snapshot {
    NSData *data = [NSPropertyListSerialization dataWithPropertyList:snapshot
        format:NSPropertyListBinaryFormat_v1_0 options:0 error:NULL];
    return [data length] && [data length] <= limit && LMWriteCheckpoint(data, path);
}
- (void)completed:(NSArray *)result {
    // An older failure must never overwrite the status of a newer save.
    if ([[result firstObject] unsignedIntegerValue] != revision) return;
    failed = ![[result lastObject] boolValue];
    [[NSNotificationCenter defaultCenter] postNotificationName:LMCheckpointDidFinish object:self];
}
- (void)writeRevision:(NSArray *)request {
    NSAutoreleasePool *pool = [NSAutoreleasePool new];
    BOOL saved = [self writeSnapshot:[request lastObject]];
    NSArray *result = [NSArray arrayWithObjects:[request firstObject],[NSNumber numberWithBool:saved],nil];
    [self performSelectorOnMainThread:@selector(completed:) withObject:result waitUntilDone:NO];
    [pool drain];
}
- (void)enqueue:(NSDictionary *)snapshot {
    [writer cancelAllOperations];
    NSArray *request = [NSArray arrayWithObjects:[NSNumber numberWithUnsignedInteger:++revision],snapshot,nil];
    NSInvocationOperation *save = [[NSInvocationOperation alloc] initWithTarget:self
        selector:@selector(writeRevision:) object:request];
    [writer addOperation:save];
    [save release];
}
- (BOOL)flush:(NSDictionary *)snapshot {
    revision++;
    [writer cancelAllOperations];
    [writer waitUntilAllOperationsAreFinished];
    failed = ![self writeSnapshot:snapshot];
    return !failed;
}
- (BOOL)clear {
    return [self flush:[NSDictionary dictionary]];
}
@end
