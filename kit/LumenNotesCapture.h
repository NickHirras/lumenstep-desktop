// SPDX-License-Identifier: LGPL-2.1-or-later
#pragma once
// Import once, after LumenSend.inc. Send the request privately on stdin.
// The app owns validation of its selection and presentation of the result.
#import "LumenNotesReference.h"
#import "LumenTask.h"
#import "LumenSend.h"
#include <linux/memfd.h>
#include <sys/syscall.h>

static inline BOOL LMNotesAvailable(void) {
    if (getenv("LUMEN_MCP_SESSION_TOKEN") || access("/usr/bin/lumen-notes", X_OK)) return NO;
    BOOL session = NO;
    const char *dirs[] = { getenv("LUMEN_RUN"), getenv("XDG_RUNTIME_DIR") };
    for (int i = 0; i < 2; ++i) {
        if (!dirs[i] || !*dirs[i]) continue;
        if (*dirs[i] != '/') return NO;
        session = YES;
        NSString *dir = [NSString stringWithUTF8String:dirs[i]];
        if (!dir || !access([[dir stringByAppendingPathComponent:@"locked"] fileSystemRepresentation], F_OK)
            || errno != ENOENT) return NO;
    }
    return session;
}

static id LMNotesDeliver(NSDictionary *request) {
    if (!LMNotesAvailable()) return nil;
    @try {
        NSData *json = [NSJSONSerialization dataWithJSONObject:request options:0 error:NULL];
        if (![json length] || [json length] > 2 * 1024 * 1024) return nil;
        // An anonymous file keeps even a long transcript off disk and argv.
        // A reader that quits early cannot block the writer or cause SIGPIPE.
        int fd = syscall(SYS_memfd_create, "notes", MFD_CLOEXEC);
        if (fd < 0) return nil;
        NSFileHandle *input = [[[NSFileHandle alloc] initWithFileDescriptor:fd closeOnDealloc:YES] autorelease];
        [input writeData:json];
        [input seekToFileOffset:0];
        if (!LMNotesAvailable()) return nil;
        NSTask *task = [[[NSTask alloc] init] autorelease];
        [task setLaunchPath:@"/usr/bin/timeout"];
        [task setArguments:[NSArray arrayWithObjects:@"--foreground", @"--kill-after=1", @"12",
            @"/usr/bin/lumen-notes", @"--json", nil]];
        [task setStandardInput:input];
        [task setStandardOutput:[NSFileHandle fileHandleWithNullDevice]];
        [task setStandardError:[NSFileHandle fileHandleWithNullDevice]];
        [task launch];
        [input closeFile];
        // --json exits successfully only for an acknowledged request.
        // Never retry after an uncertain result or wait on inherited pipes.
        if (!LMTaskEnded(task) || [task terminationStatus] != 0) return nil;
        return [NSDictionary dictionaryWithObject:[NSNumber numberWithBool:YES] forKey:@"ok"];
    } @catch (NSException *problem) {
        return nil;
    }
}

@interface LMSend (LMNotesCapture)
+ (LMSend *)notesCapture:(NSDictionary *)request target:(id)target then:(SEL)then;
@end
@implementation LMSend (LMNotesCapture)
+ (LMSend *)notesCapture:(NSDictionary *)request target:(id)target then:(SEL)then {
    return [self send:request work:LMNotesDeliver target:target then:then];
}
@end
