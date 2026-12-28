// SPDX-License-Identifier: LGPL-2.1-or-later
// Programs that end before their launch has registered them. See LumenTask.h.
#import <LumenStep/LumenTask.h>
#include <dirent.h>
#include <dlfcn.h>
#include <stdlib.h>

// A busy computer can hold a launch back until its program has already ended.
// This does so for as many launches as asked.
static volatile int held;
pid_t fork(void) {
    static pid_t (*launch)(void);
    if (!launch) launch = (pid_t (*)(void))dlsym(RTLD_NEXT, "fork");
    pid_t pid = launch();
    if (pid > 0 && held > 0) {
        held--;
        // The end of the program cuts a single sleep short.
        for (int i = 0; i < 60; i++) usleep(5000);
    }
    return pid;
}

static NSTask *shell(NSString *script) {
    NSTask *task = [[NSTask new] autorelease];
    [task setLaunchPath:@"/bin/sh"];
    [task setArguments:[NSArray arrayWithObjects:@"-c", script, nil]];
    return task;
}
static int openFiles(void) {
    DIR *folder = opendir("/proc/self/fd");
    int count = 0;
    while (readdir(folder)) count++;
    closedir(folder);
    return count;
}

@interface Worker : NSObject { @public volatile BOOL waiting, done; BOOL ended, noticed; int status, files; }
@end
@implementation Worker
- (void)quick:(id)unused {
    NSAutoreleasePool *pool = [NSAutoreleasePool new];
    NSTask *task = shell(@"exit 0");
    held = 1;
    [task launch];
    ended = LMTaskEnded(task);
    done = YES;
    [pool drain];
}
- (void)slow:(id)unused {
    NSAutoreleasePool *pool = [NSAutoreleasePool new];
    NSTask *task = shell(@"sleep 2; exit 3");
    [task launch];
    waiting = YES;
    ended = LMTaskEnded(task);
    status = ended ? [task terminationStatus] : -1;
    done = YES;
    [pool drain];
}
- (void)many:(id)unused {
    int before = openFiles();
    for (int i = 0; i < 40; i++) {
        NSAutoreleasePool *pool = [NSAutoreleasePool new];
        NSTask *task = shell(@"echo word");
        NSPipe *output = [NSPipe pipe], *errors = [NSPipe pipe];
        [task setStandardOutput:output];
        [task setStandardError:errors];
        [task launch];
        NSData *word = [[output fileHandleForReading] readDataToEndOfFile];
        [[errors fileHandleForReading] readDataToEndOfFile];
        // On a busy computer now and then one ends unseen. Its words count.
        LMTaskEnded(task);
        if ([word length] == 5) status++;
        [pool drain];
    }
    files = openFiles() - before;
    done = YES;
}
- (void)ended:(NSNotification *)note { noticed = YES; }
// The run loop of a window always watches something. Only then does it collect.
- (void)turnUntil:(volatile BOOL *)flag {
    NSDate *limit = [NSDate dateWithTimeIntervalSinceNow:6];
    while (!*flag && [limit timeIntervalSinceNow] > 0)
        [[NSRunLoop currentRunLoop] runMode:NSDefaultRunLoopMode beforeDate:[NSDate dateWithTimeIntervalSinceNow:.02]];
}
@end

int main(void) {
    NSAutoreleasePool *pool = [NSAutoreleasePool new];
    NSPipe *watched = [NSPipe pipe];
    [[watched fileHandleForReading] waitForDataInBackgroundAndNotify];

    Worker *quick = [Worker new];
    [NSThread detachNewThreadSelector:@selector(quick:) toTarget:quick withObject:nil];
    [quick turnUntil:&quick->done];
    NSCAssert(quick->done, @"The wait for a program that the run loop collected never ends");
    NSCAssert(!held && !quick->ended, @"An end that nobody saw is not said to be known");

    // A wait on another thread must not lose what the main thread launches.
    Worker *slow = [Worker new];
    [NSThread detachNewThreadSelector:@selector(slow:) toTarget:slow withObject:nil];
    while (!slow->waiting) usleep(1000);
    for (int i = 0; i < 3; i++) {
        NSTask *task = shell(@"exit 0");
        [[NSNotificationCenter defaultCenter] addObserver:slow selector:@selector(ended:)
            name:NSTaskDidTerminateNotification object:task];
        slow->noticed = NO;
        held = 1;
        [task launch];
        [slow turnUntil:&slow->noticed];
        NSCAssert(slow->noticed, @"Program %d of the main thread ended unnoticed", i + 1);
        [[NSNotificationCenter defaultCenter] removeObserver:slow];
    }
    [slow turnUntil:&slow->done];
    NSCAssert(slow->ended && slow->status == 3, @"The status of a program: %d", slow->status);

    Worker *many = [Worker new];
    [NSThread detachNewThreadSelector:@selector(many:) toTarget:many withObject:nil];
    [many turnUntil:&many->done];
    // The thread itself may keep a pipe that wakes its run loop.
    NSCAssert(many->status == 40 && many->files < 10, @"%d of 40 programs were read, %d files stayed open",
              many->status, many->files);
    printf("LumenKit waits for programs that ended early, and loses none of the main thread passed\n");
    [quick release]; [slow release]; [many release];
    [pool drain];
    return 0;
}
