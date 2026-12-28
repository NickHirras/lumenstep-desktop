// SPDX-License-Identifier: GPL-2.0-or-later
#import "LMLayoutJob.h"
#import "../kit/LumenTask.h"

#include <errno.h>
#include <unistd.h>

static BOOL readBytes(int fd, unsigned char *bytes, NSUInteger length) {
    while (length) {
        ssize_t n = read(fd, bytes, length);
        if (n < 0 && errno == EINTR) continue;
        if (n <= 0) return NO;
        bytes += n;
        length -= n;
    }
    return YES;
}

// The helper emits at most one early layout and one final layout. Read
// exactly one frame without waiting for the download workers to exit.
static NSDictionary *readLayout(int fd) {
    unsigned char line[256];
    NSUInteger i = 0;
    while (i < sizeof(line) && readBytes(fd, &line[i], 1)) {
        if (line[i] == '\n') {
            NSData *header = [NSData dataWithBytes:line length:i];
            id meta = [NSJSONSerialization JSONObjectWithData:header options:NSJSONReadingMutableContainers error:NULL];
            if (![meta isKindOfClass:[NSMutableDictionary class]]) return nil;
            NSInteger size = [[meta objectForKey:@"size"] integerValue];
            if (size < 5 || size > (12 << 20)) return nil;
            NSMutableData *pdf = [NSMutableData dataWithLength:size];
            if (!readBytes(fd, [pdf mutableBytes], size) || memcmp([pdf bytes], "%PDF-", 5)) return nil;
            [meta setObject:pdf forKey:@"pdf"];
            return meta;
        }
        i++;
    }
    return nil;
}

@implementation LMLayoutJob
- (id)initWithTarget:(id)target key:(NSArray *)identifier row:(NSDictionary *)row pictures:(BOOL)allow {
    if (!(self = [super init])) return nil;
    receiver = [target retain];
    key = [identifier copy];
    payload = [[NSDictionary alloc] initWithObjectsAndKeys:
        [row objectForKey:@"markup"], @"markup",
        [NSNumber numberWithDouble:[[NSUserDefaults standardUserDefaults] doubleForKey:@"LumenTextScale"]], @"scale",
        [NSNumber numberWithBool:allow], @"pictures",
        [row objectForKey:@"inlineImages"] ?: [NSDictionary dictionary], @"inline", nil];
    return self;
}
- (NSArray *)key { return key; }
- (NSDictionary *)result { return result; }
- (void)dealloc {
    [worker release];
    [key release];
    [payload release];
    [receiver release];
    [result release];
    [super dealloc];
}
- (void)cancel {
    [super cancel];
    @synchronized(self) {
        if ([worker isRunning]) [worker terminate];
    }
}
- (void)main {
    NSAutoreleasePool *pool = [NSAutoreleasePool new];
    @try {
        NSData *json = [NSJSONSerialization dataWithJSONObject:payload options:0 error:NULL];
        NSString *bundle = [[[NSBundle mainBundle] executablePath] stringByDeletingLastPathComponent];
        NSString *script = [bundle stringByAppendingPathComponent:@"Resources/mail_layout.py"];
        if (json && ![self isCancelled]) {
            NSPipe *input = [NSPipe pipe], *output = [NSPipe pipe];
            NSTask *task = [[[NSTask alloc] init] autorelease];
            [task setLaunchPath:@"/usr/bin/python3"];
            [task setArguments:[NSArray arrayWithObjects:@"-IB", script, nil]];
            [task setCurrentDirectoryPath:@"/"];
            [task setEnvironment:[NSDictionary dictionaryWithObject:@"C.UTF-8" forKey:@"LANG"]];
            [task setStandardInput:input];
            [task setStandardOutput:output];
            [task setStandardError:[NSFileHandle fileHandleWithNullDevice]];
            @synchronized(self) {
                if (![self isCancelled]) {
                    [task launch];
                    worker = [task retain];
                }
            }
            if (worker) {
                @try { [[input fileHandleForWriting] writeData:json]; }
                @finally { [[input fileHandleForWriting] closeFile]; }
                int fd = [[output fileHandleForReading] fileDescriptor];
                NSDictionary *frame = readLayout(fd);
                if ([[frame objectForKey:@"partial"] boolValue] && ![self isCancelled]) {
                    result = [frame retain];
                    [receiver performSelectorOnMainThread:@selector(layoutProgress:) withObject:self waitUntilDone:YES];
                    [result release]; result = nil;
                    frame = readLayout(fd);
                }
                if (!frame || [[frame objectForKey:@"partial"] boolValue]) {
                    if ([task isRunning]) [task terminate];
                } else {
                    // A whole answer counts, even when nobody saw how it ended.
                    if (!LMTaskEnded(task) || [task terminationStatus] == 0) result = [frame retain];
                }
            }
        }
    } @catch (NSException *exception) {
        // A cancelled worker can close either pipe. Fail back to readable text.
        if ([worker isRunning]) [worker terminate];
    }
    if (![self isCancelled])
        [receiver performSelectorOnMainThread:@selector(layoutFinished:) withObject:self waitUntilDone:NO];
    [pool drain];
}
@end
