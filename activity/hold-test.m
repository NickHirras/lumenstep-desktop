// SPDX-License-Identifier: GPL-2.0-or-later
// Pause and Limit CPU against the real systemd of a made-up account: see hold-test.
#import "AppControl.h"
#import "ProcSampler.h"
#include <assert.h>
#include <signal.h>
#include <stdlib.h>
#include <string.h>
#include <sys/prctl.h>
#include <sys/wait.h>
#include <unistd.h>

static LAProcessEntry *find(int pid) {
    LAProcSampler *sample = [[[LAProcSampler alloc] init] autorelease];
    NSArray *items = [sample filteredProcessesWithScope:LAFilterMine
        query:[NSString stringWithFormat:@"pid:%d",pid] sortBy:LASortByCPU ascending:NO];
    if ([items count] != 1) { printf("no row for process %d (%lu)\n",pid,(unsigned long)[items count]); abort(); }
    return [items objectAtIndex:0];
}

static NSString *text(NSString *path) {
    return [NSString stringWithContentsOfFile:path encoding:NSUTF8StringEncoding error:NULL] ?: @"";
}
static NSString *groupOf(int pid) {
    NSString *line = [text([NSString stringWithFormat:@"/proc/%d/cgroup",pid])
        stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    return [line hasPrefix:@"0::"] ? [line substringFromIndex:3] : @"";
}
static NSArray *membersOf(NSString *group) {
    NSMutableArray *found = [NSMutableArray array];
    for (NSString *line in [text([NSString stringWithFormat:@"/sys/fs/cgroup%@/cgroup.procs",group])
            componentsSeparatedByString:@"\n"])
        if ([line intValue] > 0) [found addObject:[NSNumber numberWithInt:[line intValue]]];
    return found;
}
// Processor time of every process of a group, in microseconds.
static long long used(NSString *group) {
    long long usec = -1;
    sscanf([text([NSString stringWithFormat:@"/sys/fs/cgroup%@/cpu.stat",group]) UTF8String],"usage_usec %lld",&usec);
    return usec;
}

static void run(const char *command) { if (system(command)) {} }

// A made-up app: twelve busy helpers, and one that keeps starting short-lived ones, as a build does.
static pid_t startApp(void) {
    pid_t app = fork();
    assert(app >= 0);
    if (app) return app;
    prctl(PR_SET_NAME,"MadeUp-App");
    for (int i=0; i<12; i++) if (!fork()) for (;;) ;
    if (!fork()) for (;;) {
        pid_t brief = fork();
        if (!brief) { usleep(20000); _exit(0); }
        usleep(3000);
        while (waitpid(-1,NULL,WNOHANG) > 0) ;
    }
    for (;;) pause();
}

int main(void) {
    NSAutoreleasePool *pool = [NSAutoreleasePool new];
    setvbuf(stdout,NULL,_IONBF,0);
    NSString *session = groupOf(getpid()), *why = nil;
    assert([[session lastPathComponent] hasPrefix:@"session-"]);    // Where the desktop starts its apps today.
    pid_t app = startApp();
    usleep(300000);
    LAProcessEntry *lead = find(app);
    LAHolds *holds = [[LAHolds new] autorelease];
    [holds read];
    assert(![holds holdOf:lead].paused && ![holds holdOf:lead].limit);

    // Pause: the whole tree leaves the session for a scope of its own and stands still at once.
    LAAppControl *control = [LAAppControl controlOf:lead members:nil make:YES error:&why];
    assert(control && !why && ![control wider]);
    NSString *unit = [control unit];
    assert(([unit isEqual:[NSString stringWithFormat:@"app-lumen-MadeUp-App-%d.scope",app]]));
    assert(![control setPaused:YES]);
    NSString *group = groupOf(app);
    assert([[group lastPathComponent] isEqual:unit] && [group rangeOfString:@"/app.slice/"].location != NSNotFound);
    long long before = used(group);
    sleep(4);
    assert(used(group) == before);
    assert([membersOf(group) count] >= 14 && [[control pids] count] == [membersOf(group) count]);
    assert([[NSSet setWithArray:[control pids]] isEqual:[NSSet setWithArray:membersOf(group)]]);
    // None of what it started in the meantime is left behind, where it would run on.
    for (NSNumber *pid in membersOf(session)) assert(LAParentOf([pid intValue]) != app);
    for (NSNumber *pid in membersOf(group))
        assert([pid intValue] == app || [[groupOf(LAParentOf([pid intValue])) lastPathComponent] isEqual:unit]);
    [holds lead:lead isIn:unit];
    [holds read];
    assert([holds any] && [holds holdOf:lead].paused);
    // The list still shows it under its own name.
    assert([[find(app) appGroup] isEqual:@"MadeUp-App"] && [[find(app) cgroupUnit] isEqual:unit]);
    assert([holds holdOf:find(app)].paused);
    puts("paused: every process stands still, and none was left behind");

    // Resume, from any of its rows.
    LAAppControl *again = [LAAppControl heldUnitOf:find([[membersOf(group) lastObject] intValue])];
    assert([[again unit] isEqual:unit] && ![again setPaused:NO]);
    before = used(group);
    sleep(1);
    assert(used(group) > before+500000);
    [holds read];
    assert(![holds holdOf:find(app)].paused);

    // Limit: 30% of one core for all of it together, where it took every core before. It stays in its scope.
    control = [LAAppControl controlOf:find(app) members:nil make:YES error:&why];
    assert(control && [[control unit] isEqual:unit] && ![control setLimit:30]);
    usleep(300000);
    before = used(group);
    sleep(5);
    double share = (used(group)-before)/50000.0;
    printf("limited to 30%%: measured %.0f%% of one core\n",share);
    assert(share > 20 && share < 40);
    [holds read];
    assert([holds holdOf:find(app)].limit == 30 && ![holds holdOf:find(app)].paused);
    assert(![[LAAppControl heldUnitOf:find(app)] setLimit:0]);
    before = used(group);
    sleep(2);
    assert((used(group)-before)/20000.0 > 90);
    [holds read];
    assert(![holds holdOf:find(app)].limit && ![holds any]);

    // A part of it gets a scope of its own.
    pid_t helper = [[membersOf(group) objectAtIndex:3] intValue];
    control = [LAAppControl controlOf:find(helper) members:nil make:YES error:&why];
    assert(control && ![[control unit] isEqual:unit] && [[control pids] count] == 1 && ![control setPaused:YES]);
    assert([text([NSString stringWithFormat:@"/sys/fs/cgroup%@/cgroup.events",groupOf(helper)]) rangeOfString:@"frozen 1"].location != NSNotFound);
    assert([text([NSString stringWithFormat:@"/sys/fs/cgroup%@/cgroup.events",group]) rangeOfString:@"frozen 0"].location != NSNotFound);
    assert(![control setPaused:NO]);

    // What this test runs in, as the desktop is to the monitor, is refused, and nothing was moved.
    why = nil;
    assert(![LAAppControl controlOf:find(getppid()) members:nil make:YES error:&why] && [why rangeOfString:@"desktop"].location != NSNotFound);
    assert([groupOf(getppid()) isEqual:session]);

    // A service of this account is paused as it is, with what else runs in it.
    run("systemd-run --user --quiet --unit hold-test-service sh -c 'sleep 600 & while :; do :; done'");
    usleep(500000);
    NSString *service = nil;
    for (NSNumber *pid in membersOf([[session stringByDeletingLastPathComponent]
            stringByAppendingFormat:@"/user@%u.service/app.slice/hold-test-service.service",getuid()]))
        if ([[find([pid intValue]) name] isEqual:@"sleep"]) {
            control = [LAAppControl controlOf:find([pid intValue]) members:nil make:YES error:&why];
            service = groupOf([pid intValue]);
        }
    assert(service && control && [control wider] && [[control unit] isEqual:@"hold-test-service.service"]);
    assert(![control setPaused:YES]);
    before = used(service);
    sleep(2);
    assert(used(service) == before && [[control pids] count] == 2);
    assert(![control setPaused:NO]);
    run("systemctl --user --quiet stop hold-test-service");

    // The account's own service manager has no unit that can hold it, and no error to show for it.
    why = nil;
    pid_t manager = LAParentOf([[membersOf(service) lastObject] intValue] ?: 0);
    for (NSNumber *pid in membersOf([[session stringByDeletingLastPathComponent]
            stringByAppendingFormat:@"/user@%u.service/init.scope",getuid()])) manager = [pid intValue];
    assert(manager > 1 && ![LAAppControl controlOf:find(manager) members:nil make:YES error:&why] && !why);

    // One that quit is said to have quit.
    kill(-getpgrp(),0);
    run([[NSString stringWithFormat:@"systemctl --user --quiet kill %@",unit] UTF8String]);
    usleep(300000);
    waitpid(app,NULL,WNOHANG);
    assert(![LAAppControl controlOf:lead members:nil make:YES error:&why] && [why rangeOfString:@"quit"].location != NSNotFound);
    puts("Verified pause, resume, a limit, a part, a service, the desktop's own processes and one that quit");
    [pool release];
    return 0;
}
