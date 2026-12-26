// SPDX-License-Identifier: LGPL-2.1-or-later
#pragma once
#import "LumenOpen.h"
#import "LumenForm.inc"
#include <errno.h>
#include <unistd.h>

static NSString *LMOpenerProgram(void) {
    const char *chosen = getenv("LUMEN_OPEN");
    NSString *first = chosen && *chosen ? [NSString stringWithUTF8String:chosen] : nil;
    NSFileManager *files = [NSFileManager defaultManager];
    for (NSString *path in [NSArray arrayWithObjects:first ?: @"",
        @"/usr/lib/lumenstep/bin/lumen-open", @"/work/open/start", nil])
        if ([path length] && [files isExecutableFileAtPath:path]) return path;
    return nil;
}

// lumen-open answers with one line. Its end is the answer, not the end of
// the pipe: the app it starts inherits the pipe and may run for hours.
static NSData *LMOpenerLine(int fd) {
    NSMutableData *line = [NSMutableData data];
    char byte;
    for (;;) {
        ssize_t got = read(fd, &byte, 1);
        if (got < 0 && errno == EINTR) continue;
        if (got <= 0 || byte == '\n') break;
        [line appendBytes:&byte length:1];
    }
    return line;
}

static NSDictionary *LMOpenerAnswer(NSData *line) {
    id parsed = [line length] ? [NSJSONSerialization JSONObjectWithData:line options:0 error:NULL] : nil;
    return [parsed isKindOfClass:[NSDictionary class]] ? parsed : nil;
}

static NSTask *LMOpenerStart(NSString *mode, NSString *path, NSPipe *output) {
    NSString *program = LMOpenerProgram();
    if (!program) return nil;
    NSTask *task = [[NSTask new] autorelease];
    [task setLaunchPath:program];
    [task setArguments:[NSArray arrayWithObjects:mode, @"--", path, nil]];
    if (output) [task setStandardOutput:output];
    @try {
        [task launch];
    } @catch (NSException *exception) {
        return nil;
    }
    return task;
}

@implementation LMOpener
- (void)dealloc {
    [path release]; [task release]; [owner release]; [target release]; [review release];
    [super dealloc];
}

- (NSString *)path { return path; }
- (BOOL)isFinished { return finished; }
- (LMOpenResult)result { return result; }
- (LMReview *)review { return review; }

// The sheet for a file no app opens. It keeps the opener until it has answered.
- (void)take:(NSDictionary *)answer {
    result = LMOpenUnavailable;
    if (!answer) return;
    result = LMOpenOpened;
    if ([[answer objectForKey:@"opened"] boolValue]) return;
    result = LMOpenUnavailable;
    NSString *title = [answer objectForKey:@"title"];
    if (![title isKindOfClass:[NSString class]] || ![owner contentView]) return;
    result = LMOpenAsked;
    LMReview *sheet = [LMReview presentIn:owner header:inset title:title
        explanation:[answer objectForKey:@"message"] confirm:[answer objectForKey:@"find"]
        target:self action:@selector(answered:)];
    // Another decision is already over this window. Leave that one alone.
    if (!sheet) return;
    [sheet setConstructive:YES];
    // Find an App only shows a page of the Store, so it is what Return chooses.
    [sheet setConfirmsOnReturn:[answer objectForKey:@"find"] != nil];
    if ([answer objectForKey:@"alternative"]) [sheet offerAlternative:[answer objectForKey:@"alternative"]];
    review = [sheet retain];
}

+ (LMOpenResult)openPath:(NSString *)file owner:(NSWindow *)window header:(CGFloat)header
    review:(LMReview **)sheet {
    if (sheet) *sheet = nil;
    NSPipe *output = [NSPipe pipe];
    NSTask *started = LMOpenerStart(@"--probe", file, output);
    if (!started) return LMOpenUnavailable;
    LMOpener *opener = [[self new] autorelease];
    opener->path = [file copy];
    opener->owner = [window retain];
    opener->inset = header;
    [opener take:LMOpenerAnswer(LMOpenerLine([[output fileHandleForReading] fileDescriptor]))];
    opener->finished = YES;
    if (sheet) *sheet = opener->review;
    return opener->result;
}

+ (LMOpener *)openPath:(NSString *)file owner:(NSWindow *)window header:(CGFloat)header
    target:(id)receiver action:(SEL)selector {
    LMOpener *opener = [[self new] autorelease];
    opener->path = [file copy];
    opener->owner = [window retain];
    opener->inset = header;
    opener->target = [receiver retain];
    opener->action = selector;
    opener->reading = -1;
    NSPipe *output = [NSPipe pipe];
    opener->task = [LMOpenerStart(@"--probe", file, output) retain];
    if (!opener->task) {
        [opener performSelector:@selector(arrived:) withObject:nil afterDelay:0];
        return opener;
    }
    // Our own copy of the reading end, so nothing else closes it under the reader.
    opener->reading = dup([[output fileHandleForReading] fileDescriptor]);
    [NSThread detachNewThreadSelector:@selector(read:) toTarget:opener withObject:nil];
    return opener;
}

- (void)read:(id)unused {
    (void)unused;
    NSAutoreleasePool *pool = [NSAutoreleasePool new];
    NSData *line = LMOpenerLine(reading);
    close(reading);
    [self performSelectorOnMainThread:@selector(arrived:) withObject:line waitUntilDone:NO];
    [pool drain];
}

- (void)arrived:(NSData *)line {
    if (finished) return;
    finished = YES;
    if (!stopped) {
        [self take:LMOpenerAnswer(line)];
        [target performSelector:action withObject:self];
    }
    [target autorelease]; target = nil;
    [owner autorelease]; owner = nil;
}

- (void)stop {
    if (finished || stopped) return;
    stopped = YES;
    // It may be waiting for the disk to hand over the start of the file.
    if ([task isRunning]) [task terminate];
}

- (void)answered:(LMReview *)sheet {
    NSString *mode = [sheet choseAlternative] ? @"--alternative" : [sheet confirmed] ? @"--find-apps" : nil;
    if (mode) LMOpenerStart(mode, path, nil);
    [review autorelease]; review = nil;
}
@end
