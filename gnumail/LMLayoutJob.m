// SPDX-License-Identifier: GPL-2.0-or-later
#import "LMLayoutJob.h"

@implementation LMLayoutJob
- (id)initWithTarget:(id)target key:(NSArray *)identifier row:(NSDictionary *)row pictures:(BOOL)allow {
    if (!(self = [super init])) return nil;
    receiver = [target retain];
    key = [identifier copy];
    payload = [[NSDictionary alloc] initWithObjectsAndKeys:
        [row objectForKey:@"markup"], @"markup",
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
                NSData *data = [[output fileHandleForReading] readDataToEndOfFile];
                [task waitUntilExit];
                if (![self isCancelled] && [task terminationStatus] == 0 && [data length] > 5) {
                    const char *p = [data bytes], *end = memchr(p, '\n', MIN(256, [data length]));
                    if (end && end - p + 6 <= [data length] && memcmp(end + 1, "%PDF-", 5) == 0) {
                        NSData *header = [data subdataWithRange:NSMakeRange(0, end - p)];
                        id meta = [NSJSONSerialization JSONObjectWithData:header options:0 error:NULL];
                        if ([meta isKindOfClass:[NSDictionary class]]) {
                            NSMutableDictionary *reply = [meta mutableCopy];
                            NSUInteger start = end - p + 1;
                            [reply setObject:[data subdataWithRange:NSMakeRange(start, [data length] - start)] forKey:@"pdf"];
                            result = reply;
                        }
                    }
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
