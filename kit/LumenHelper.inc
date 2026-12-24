// SPDX-License-Identifier: LGPL-2.1-or-later
#pragma once
#import "LumenHelper.h"

@implementation LMHelper
+ (NSArray *)commandFromEnvironment:(const char *)variable standard:(NSArray *)standard action:(NSString *)action {
    const char *override = getenv(variable);
    NSArray *base = override && *override
        ? [NSArray arrayWithObject:[NSString stringWithUTF8String:override]] : standard;
    return [base arrayByAddingObject:action];
}
- (id)initWithName:(NSString *)label delegate:(id<LMHelperDelegate>)owner {
    if ((self = [super init])) {
        name = [label copy];
        delegate = owner;
        pending = [NSMutableData new];
    }
    return self;
}
- (void)dealloc {
    [[NSNotificationCenter defaultCenter] removeObserver:self];
    [process release]; [reader release]; [pending release]; [name release];
    [super dealloc];
}
- (NSString *)name { return name; }
- (BOOL)isRunning { return process && !(exited && drained); }
- (void)finishIfDone {
    if (!exited || !drained || told) return;
    told = YES;
    // The delegate may release this task in its answer.
    [[self retain] autorelease];
    [delegate task:self finished:[process terminationStatus]];
}
- (void)deliver:(NSData *)line {
    if (![line length]) return;
    id report = [NSJSONSerialization JSONObjectWithData:line options:0 error:NULL];
    if ([report isKindOfClass:[NSDictionary class]]) [delegate task:self report:report];
}
- (void)read:(NSNotification *)note {
    NSData *data = [[note userInfo] objectForKey:NSFileHandleNotificationDataItem];
    if (![data length]) {
        [self deliver:pending];
        [pending setLength:0];
        drained = YES;
        [self finishIfDone];
        return;
    }
    [pending appendData:data];
    const char *bytes = [pending bytes];
    NSUInteger start = 0, length = [pending length];
    [[self retain] autorelease];
    for (NSUInteger i = 0; i < length; i++) {
        if (bytes[i] != '\n') continue;
        [self deliver:[NSData dataWithBytes:bytes + start length:i - start]];
        start = i + 1;
    }
    [pending replaceBytesInRange:NSMakeRange(0, start) withBytes:NULL length:0];
    if (reader) [reader readInBackgroundAndNotify];
}
- (void)ended:(NSNotification *)note {
    exited = YES;
    [self finishIfDone];
}
- (BOOL)launch:(NSArray *)command input:(NSData *)input {
    return [self launch:command input:input mergeReports:NO];
}
- (void)requestCancellation {
    if (process && [process isRunning]) [process terminate];
}
- (BOOL)launch:(NSArray *)command input:(NSData *)input mergeReports:(BOOL)merge {
    if (process || ![command count]) return NO;
    NSString *program = [command objectAtIndex:0];
    if (![[NSFileManager defaultManager] isExecutableFileAtPath:program]) return NO;
    process = [NSTask new];
    [process setLaunchPath:program];
    [process setArguments:[command subarrayWithRange:NSMakeRange(1, [command count] - 1)]];
    NSPipe *output = [NSPipe pipe], *entry = input ? [NSPipe pipe] : nil;
    [process setStandardOutput:output];
    if (merge) [process setStandardError:output];
    [process setStandardInput:entry ? (id)entry : (id)[NSFileHandle fileHandleWithNullDevice]];
    reader = [[output fileHandleForReading] retain];
    NSNotificationCenter *center = [NSNotificationCenter defaultCenter];
    [center addObserver:self selector:@selector(read:) name:NSFileHandleReadCompletionNotification object:reader];
    [center addObserver:self selector:@selector(ended:) name:NSTaskDidTerminateNotification object:process];
    @try {
        [process launch];
    } @catch (NSException *problem) {
        [center removeObserver:self];
        [process release]; process = nil;
        [reader release]; reader = nil;
        return NO;
    }
    if (entry) {
        @try {
            [[entry fileHandleForWriting] writeData:input];
        } @catch (NSException *problem) {
            // The helper closed its input early. Its report says why.
        }
        [[entry fileHandleForWriting] closeFile];
    }
    [reader readInBackgroundAndNotify];
    return YES;
}
- (void)abandon:(BOOL)terminate {
    delegate = nil;
    told = YES;
    [[NSNotificationCenter defaultCenter] removeObserver:self];
    if (terminate && process && [process isRunning]) [process terminate];
}
@end
