// SPDX-License-Identifier: GPL-2.0-or-later
// The outline of apps, on a made-up /proc. Part of tests.m.

#define MADE "/tmp/outline-proc"
typedef struct { int pid, parent, uid; const char *name, *unit; int ticks, pages, moreTicks; } Actor;

// Two windows of one browser unit, an app the shell started, services, and the kernel's own.
static const Actor actors[] = {
    {   1,   0, 0, "systemd",   "init.scope", 0, 2000, 0 },
    {   2,   0, 0, "kthreadd",  "", 0, 0, 0 },
    {   3,   2, 0, "kworker",   "", 0, 0, 5 },
    {   4,   2, 0, "ksoftirqd", "", 0, 0, 0 },
    { 100,   1, 1000, "browser",  "app-gnome-browser-100.scope", 0, 9000, 2 },
    { 101, 100, 1000, "tab-one",  "app-gnome-browser-100.scope", 0, 8000, 60 },
    { 102, 100, 1000, "tab-two",  "app-gnome-browser-100.scope", 0, 50000, 1 },
    { 200, 100, 1000, "viewer",   "app-gnome-browser-100.scope", 0, 3000, 1 },
    { 201, 200, 1000, "viewer-helper", "app-gnome-browser-100.scope", 0, 1000, 3 },
    { 300,   1, 1000, "painter",  "app-gnome-painter-300.scope", 0, 4000, 0 },
    { 400,   1, 1000, "indexer",  "indexer.service", 0, 6000, 90 },
    { 500,   1, 1000, "sleep",    "session-1.scope", 0, 100, 0 },
    { 501,   1, 1000, "sleep",    "session-1.scope", 0, 100, 0 },
};
enum { Actors = sizeof(actors)/sizeof(*actors) };

static void putMade(const char *name, NSString *text) {
    NSString *path = [NSString stringWithFormat:@MADE "/%s",name];
    makeDir([[path stringByDeletingLastPathComponent] UTF8String]);
    assert([text writeToFile:path atomically:NO encoding:NSUTF8StringEncoding error:NULL]);
}
// The computer after `turn` seconds.
static void playActors(int turn) {
    putMade("reading",[NSString stringWithFormat:@"clock %d\nwall %d\ntick 100\npage 4096\nuser 0 root\nuser 1000 lumen\n",
        100+turn,1700000000+turn]);
    putMade("stat",[NSString stringWithFormat:@"cpu %d 0 0 %d 0 0 0 0\ncpu0 %d 0 0 %d 0 0 0 0\n",
        200*turn,200*turn,200*turn,200*turn]);
    putMade("meminfo",@"MemTotal: 8000000 kB\nMemFree: 4000000 kB\nMemAvailable: 5000000 kB\n");
    putMade("uptime",[NSString stringWithFormat:@"%d.0 1.0\n",100+turn]);
    putMade("loadavg",@"0.1 0.1 0.1 1/10 10\n");
    for (int i=0;i<Actors;i++) {
        const Actor *a = &actors[i];
        char at[64];
        snprintf(at,sizeof(at),"%d/stat",a->pid);
        putMade(at,[NSString stringWithFormat:@"%d (%s) S %d %d %d 0 -1 0 0 0 0 0 %d 0 0 0 20 0 2 0 %d %lu %d 0 1 1 0 0 0\n",
            a->pid,a->name,a->parent,a->pid,a->pid,a->ticks+turn*a->moreTicks,1000+a->pid,a->pages ? 40000000UL : 0UL,a->pages]);
        snprintf(at,sizeof(at),"%d/status",a->pid);
        putMade(at,[NSString stringWithFormat:@"Name:\t%s\nUid:\t%d\t%d\t%d\t%d\nThreads:\t2\n",a->name,a->uid,a->uid,a->uid,a->uid]);
        snprintf(at,sizeof(at),"%d/cmdline",a->pid);
        putMade(at,a->pages ? [NSString stringWithFormat:@"/usr/bin/%s%C",a->name,(unichar)0] : @"");
        snprintf(at,sizeof(at),"%d/cgroup",a->pid);
        putMade(at,[NSString stringWithFormat:@"0::/%s\n",a->unit]);
    }
}
static NSArray *rowsNow(LAOutline *outline, LAProcSampler *sample, LASortColumn sort, BOOL appsFirst) {
    return [outline rowsOf:sample scope:LAFilterAll query:@"" sortBy:sort ascending:NO appsFirst:appsFirst keeping:nil];
}
static LAProcessEntry *rowWith(NSArray *rows, int pid) {
    for (LAProcessEntry *row in rows) if ([row treeDepth] == 0 && ([row isGroup] ? [row hasMemberPID:pid] : [row pid] == pid)) return row;
    return nil;
}
static NSDictionary *aWindow(int pid, BOOL responding) {
    return [NSDictionary dictionaryWithObjectsAndKeys:[NSNumber numberWithInt:pid],@"pid",
        [NSNumber numberWithBool:responding],@"responding",nil];
}

static void testOutline(void) {
    NSAutoreleasePool *pool = [NSAutoreleasePool new];
    [LAProcSampler stopReading];
    assert(!setenv("LUMEN_ACTIVITY_PROCESS_ROOT",MADE,1));
    playActors(0);
    LAProcSampler *sample = [[[LAProcSampler alloc] init] autorelease];
    playActors(1);
    sample = [[[LAProcSampler alloc] initWithPrevious:sample] autorelease];
    assert([sample available] && [[sample processes] count] == Actors);
    LAOutline *outline = [[LAOutline new] autorelease];

    // Without the desktop's word, an app is what was started as one. The kernel is one row, and last.
    NSArray *rows = rowsNow(outline,sample,LASortByCPU,YES);
    assert([outline matched] == Actors);
    assert([rowWith(rows,100) rowKind] == LARowApp && [rowWith(rows,100) groupMemberCount] == 5);
    assert([rowWith(rows,400) rowKind] == LARowBackground && [[rows lastObject] rowKind] == LARowKernel);
    assert([[rows lastObject] groupMemberCount] == 3 && ![[rows lastObject] mainProcess]);

    // A process with a window is an app of its own, with what it started. A broken list says nothing.
    assert(![LAWindowOwners ownersFromList:@"no list"] && ![LAWindowOwners ownersFromList:[NSArray array]]);
    [outline setWindows:[LAWindowOwners ownersFromList:[NSArray arrayWithObjects:aWindow(100,YES),aWindow(200,YES),
        aWindow(300,YES),nil]]];
    rows = rowsNow(outline,sample,LASortByCPU,YES);
    LAProcessEntry *browser = rowWith(rows,100), *viewer = rowWith(rows,201), *sleeps = rowWith(rows,500);
    assert([browser groupMemberCount] == 3 && [viewer groupMemberCount] == 2 && [viewer hasMemberPID:200]);
    assert([rows objectAtIndex:0] == browser && [[rows objectAtIndex:1] rowKind] == LARowApp);

    // The row adds up its members, says who is behind it, and Quit is about the one with the window.
    double cpu = 0;
    unsigned long long memory = 0;
    for (LAProcessEntry *one in [sample processes]) if ([one pid] >= 100 && [one pid] <= 102) {
        cpu += [one cpuPercent];
        memory += [one rssBytes];
    }
    assert(cpu > 0 && fabs([browser cpuPercent]-cpu) < 1e-9 && [browser rssBytes] == memory);
    // On the scale where one core is 100%, too.
    assert([browser cpuCores] == [[[sample processes] lastObject] cpuCores] && [browser cpuCores] >= 1);
    assert(fabs([browser cpuCorePercent]-cpu*[browser cpuCores]) < 1e-9);
    assert([[rows lastObject] cpuCores] == [browser cpuCores]);
    assert([[browser mostly] isEqual:@"Mostly tab-one"] && [[browser mainProcess] pid] == 100);
    assert([[browser mainProcess] startTimeTicks] == 1100);
    // Two programs of one name have no main process, so there is nothing to quit until one is chosen.
    assert([sleeps groupMemberCount] == 2 && ![sleeps mainProcess] && ![sleeps mostly]);

    // Who is behind it depends on the question. In a plain sort the busiest is first, app or not.
    rows = rowsNow(outline,sample,LASortByMemory,NO);
    assert([[rowWith(rows,100) mostly] isEqual:@"Mostly tab-two"]);
    rows = rowsNow(outline,sample,LASortByCPU,NO);
    assert([[rows objectAtIndex:0] pid] == 400);

    // Opened, the members follow in the order of the sort, and it stays open and the same row.
    NSString *was = [[browser identity] copy];
    [outline setOpen:YES row:browser];
    rows = rowsNow(outline,sample,LASortByCPU,YES);
    assert([outline isOpen:[rows objectAtIndex:0]] && [[[rows objectAtIndex:0] identity] isEqual:was]);
    assert([[rows objectAtIndex:1] pid] == 101 && [[rows objectAtIndex:1] treeDepth] == 1);
    assert([[rows objectAtIndex:3] treeLastChild] && ![[rows objectAtIndex:4] treeDepth]);
    assert([outline matched] == Actors);
    [outline setOpen:NO row:[rows objectAtIndex:0]];
    assert([rowsNow(outline,sample,LASortByCPU,YES) count] == [rows count]-3);
    [was release];

    // An app that does not answer is first, whatever the sort, until the desktop hears from it. When the
    // desktop can't be asked, nobody is accused.
    [outline setWindows:[LAWindowOwners ownersFromList:[NSArray arrayWithObjects:aWindow(100,YES),aWindow(200,YES),
        aWindow(300,NO),nil]]];
    rows = rowsNow(outline,sample,LASortByMemory,YES);
    assert([[rows objectAtIndex:0] pid] == 300 && [[rows objectAtIndex:0] isNotResponding]);
    for (NSUInteger i=1;i<[rows count];i++) assert(![[rows objectAtIndex:i] isNotResponding]);
    [outline setWindows:[[outline windows] answering]];
    assert([[outline windows] count] == 3 && ![rowWith(rowsNow(outline,sample,LASortByMemory,YES),300) isNotResponding]);

    // Rows that are held keep their places under the pointer, with the new figures.
    NSArray *held = rowsNow(outline,sample,LASortByMemory,YES);
    NSArray *kept = [outline rowsOf:sample scope:LAFilterAll query:@"" sortBy:LASortByCPU ascending:YES appsFirst:YES keeping:held];
    assert([[held valueForKey:@"identity"] isEqual:[kept valueForKey:@"identity"]]);

    // A search counts only what it finds.
    rows = [outline rowsOf:sample scope:LAFilterAll query:@"tab-" sortBy:LASortByCPU ascending:NO appsFirst:YES keeping:nil];
    assert([rows count] == 1 && [outline matched] == 2);
    assert(![[outline rowsOf:sample scope:LAFilterAll query:@"no such" sortBy:LASortByCPU ascending:NO appsFirst:YES keeping:nil] count]);

    [LAProcSampler stopReading];
    assert(!unsetenv("LUMEN_ACTIVITY_PROCESS_ROOT"));
    [pool drain];
}
