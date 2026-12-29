// SPDX-License-Identifier: GPL-2.0-or-later
#import "LNRecording.h"
#import "LNLibrary.h"
#import "../kit/LumenLifetime.h"

@interface NSObject (LNRecordingOwner)
- (void)jobMessage:(NSString *)message;
@end

NSString *LNLaunchRecording(NSString *uri) {
    if (!LNIsRecordingURI(uri)) return @"This recording link is invalid. Add the recording again from Recorder.";
    NSString *message = @"Recorder is unavailable. Check the LumenStep installation.";
    @try {
        NSFileManager *files = [NSFileManager defaultManager];
        NSString *path = @"/usr/bin/lumen-recorder";
        if (![files isExecutableFileAtPath:path]) path = @"/work/recorder/start";
        if (LNLocked() || getenv("LUMEN_MCP_SESSION_TOKEN")) {
            message = @"Open the recording from Notes in an unlocked session.";
        } else if ([files isExecutableFileAtPath:path]) {
            // A running Recorder receives the URI through Open. A new one
            // reads the same argument. Never wait for its window to close.
            NSTask *task = [[[NSTask alloc] init] autorelease];
            NSMutableDictionary *env = [NSMutableDictionary dictionaryWithDictionary:
                [[NSProcessInfo processInfo] environment]];
            [env setObject:@"org.lumenstep.recorder" forKey:@"LUMEN_APP_ID"];
            [task setEnvironment:env];
            [task setLaunchPath:path];
            [task setArguments:[NSArray arrayWithObject:uri]];
            [task setStandardInput:[NSFileHandle fileHandleWithNullDevice]];
            [task launch];
            return nil;
        }
    } @catch (NSException *exception) {
        message = @"Couldn’t open Recorder. Try opening it from All Apps.";
    }
    return message;
}

@interface LNRecordingOpen : NSObject {
    id owner;
    LMActivity *activity;
}
- (void)open:(NSString *)uri owner:(id)target;
@end

@implementation LNRecordingOpen
- (void)dealloc {
    [owner release];
    [super dealloc];
}
- (void)show:(id)sender {
    [NSApp activateIgnoringOtherApps:YES];
}
- (void)finish:(NSString *)message {
    [owner jobMessage:message];
    [activity finish];
}
- (void)launch:(NSString *)uri {
    NSAutoreleasePool *pool = [NSAutoreleasePool new];
    NSString *message = LNLaunchRecording(uri) ?: @"Opening in Recorder…";
    [self performSelectorOnMainThread:@selector(finish:) withObject:message waitUntilDone:NO];
    [pool drain];
}
- (void)open:(NSString *)uri owner:(id)target {
    owner = [target retain];
    activity = [LMActivity begin:@"Opening a recording" owner:self show:@selector(show:) stop:NULL];
    [NSThread detachNewThreadSelector:@selector(launch:) toTarget:self withObject:[[uri copy] autorelease]];
}
@end

void LNOpenRecording(NSString *uri, id owner) {
    if (!LNIsRecordingURI(uri)) {
        [owner jobMessage:@"This recording link is invalid. Add the recording again from Recorder."];
        return;
    }
    [[[LNRecordingOpen new] autorelease] open:uri owner:owner];
}
