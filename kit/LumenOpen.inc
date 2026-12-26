// SPDX-License-Identifier: LGPL-2.1-or-later
#pragma once
#import "LumenOpen.h"
#import "LumenForm.inc"

static NSString *LMOpenerProgram(void) {
    const char *chosen = getenv("LUMEN_OPEN");
    NSString *first = chosen && *chosen ? [NSString stringWithUTF8String:chosen] : nil;
    NSFileManager *files = [NSFileManager defaultManager];
    for (NSString *path in [NSArray arrayWithObjects:first ?: @"",
        @"/usr/lib/lumenstep/bin/lumen-open", @"/work/open/start", nil])
        if ([path length] && [files isExecutableFileAtPath:path]) return path;
    return nil;
}

// Runs lumen-open. With an answer wanted it waits: telling a file's kind
// and starting its app take a few hundredths of a second.
static NSDictionary *LMOpenerRun(NSString *mode, NSString *path, BOOL answer, int *status) {
    NSString *program = LMOpenerProgram();
    if (status) *status = -1;
    if (!program) return nil;
    NSTask *task = [[NSTask new] autorelease];
    NSPipe *output = answer ? [NSPipe pipe] : nil;
    [task setLaunchPath:program];
    [task setArguments:[NSArray arrayWithObjects:mode, @"--", path, nil]];
    if (output) [task setStandardOutput:output];
    @try {
        [task launch];
    } @catch (NSException *exception) {
        return nil;
    }
    if (!answer) { if (status) *status = 0; return nil; }
    NSData *data = [[output fileHandleForReading] readDataToEndOfFile];
    [task waitUntilExit];
    if (status) *status = [task terminationStatus];
    id parsed = [data length] ? [NSJSONSerialization JSONObjectWithData:data options:0 error:NULL] : nil;
    return [parsed isKindOfClass:[NSDictionary class]] ? parsed : nil;
}

@implementation LMOpener
- (void)dealloc { [path release]; [super dealloc]; }

+ (LMOpenResult)openPath:(NSString *)file owner:(NSWindow *)owner header:(CGFloat)inset
    review:(LMReview **)review {
    if (review) *review = nil;
    int status = 0;
    NSDictionary *answer = LMOpenerRun(@"--probe", file, YES, &status);
    if (!answer) return LMOpenUnavailable;
    if ([[answer objectForKey:@"opened"] boolValue]) return LMOpenOpened;
    NSString *title = [answer objectForKey:@"title"];
    if (![title isKindOfClass:[NSString class]] || ![owner contentView]) return LMOpenUnavailable;
    LMOpener *opener = [[self new] autorelease];
    opener->path = [file copy];
    // The sheet keeps its target until it has answered.
    LMReview *sheet = [LMReview presentIn:owner header:inset title:title
        explanation:[answer objectForKey:@"message"] confirm:[answer objectForKey:@"find"]
        target:opener action:@selector(answered:)];
    // Another decision is already over this window. Leave that one alone.
    if (!sheet) return LMOpenAsked;
    [sheet setConstructive:YES];
    // Find an App only shows a page of the Store, so it is what Return chooses.
    [sheet setConfirmsOnReturn:[answer objectForKey:@"find"] != nil];
    if ([answer objectForKey:@"alternative"]) [sheet offerAlternative:[answer objectForKey:@"alternative"]];
    if (review) *review = sheet;
    return LMOpenAsked;
}

- (void)answered:(LMReview *)review {
    if ([review choseAlternative]) LMOpenerRun(@"--alternative", path, NO, NULL);
    else if ([review confirmed]) LMOpenerRun(@"--find-apps", path, NO, NULL);
}
@end
