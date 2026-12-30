// SPDX-License-Identifier: GPL-2.0-or-later
#import "AppControl.h"
#import "ProcSampler.h"
#import "ProcessSource.h"
#include <ctype.h>
#include <dirent.h>
#include <gio/gio.h>
#include <sys/stat.h>
#include <unistd.h>

static NSString *const kGroups = @"/sys/fs/cgroup";
static NSString *const kRefused = @"The system didn’t allow it. Refresh, then try again.";

static NSString *textOf(NSString *path) {
    char text[4096];
    FILE *file = fopen([path fileSystemRepresentation],"r");
    if (!file) return nil;
    size_t length = fread(text,1,sizeof(text)-1,file);
    fclose(file);
    text[length] = 0;
    return [NSString stringWithUTF8String:text];
}

// The control group of a process, as a path under the root of them all.
static NSString *groupOf(pid_t pid) {
    for (NSString *line in [textOf([NSString stringWithFormat:@"/proc/%d/cgroup",pid])
            componentsSeparatedByString:@"\n"])
        if ([line hasPrefix:@"0::/"]) return [line substringFromIndex:3];
    return nil;
}

static BOOL isUnit(NSString *name) { return [name hasSuffix:@".scope"] || [name hasSuffix:@".service"]; }

// The innermost unit that a group belongs to, as the path of that unit's group. A container keeps its
// processes in a group below its scope.
static NSString *unitGroup(NSString *group) {
    while ([group length] > 1 && !isUnit([group lastPathComponent]))
        group = [group stringByDeletingLastPathComponent];
    return [group length] > 1 ? group : nil;
}

// Where this account's own units are: below the group of its service manager.
static NSString *ownGroups(void) {
    return [NSString stringWithFormat:@"/user.slice/user-%u.slice/user@%u.service",getuid(),getuid()];
}

static BOOL readHold(NSString *group, LAHold *hold) {
    NSString *path = [kGroups stringByAppendingString:group];
    NSString *events = textOf([path stringByAppendingString:@"/cgroup.events"]);
    if (!events) return NO;
    hold->paused = [events rangeOfString:@"frozen 1"].location != NSNotFound;
    long long quota = 0, period = 0;
    hold->limit = 0;
    if (sscanf([textOf([path stringByAppendingString:@"/cpu.max"]) UTF8String] ?: "","%lld %lld",&quota,&period) == 2
            && quota > 0 && period > 0)
        hold->limit = (int)MAX(1,MIN(100000,llround(100.0*quota/period)));
    return YES;
}

@implementation LAHolds
- (id)init {
    if ((self = [super init])) {
        units = [NSMutableDictionary new];
        moved = [NSMutableDictionary new];
    }
    return self;
}
- (void)dealloc {
    [units release]; [moved release];
    [super dealloc];
}
- (void)readBelow:(NSString *)group depth:(int)depth {
    DIR *folder = opendir([[kGroups stringByAppendingString:group] fileSystemRepresentation]);
    if (!folder) return;
    struct dirent *item;
    while ((item = readdir(folder))) {
        if (item->d_type != DT_DIR || item->d_name[0] == '.') continue;
        NSString *name = [NSString stringWithUTF8String:item->d_name];
        NSString *below = [group stringByAppendingPathComponent:name];
        LAHold hold;
        if (isUnit(name)) {
            if (readHold(below,&hold) && (hold.paused || hold.limit))
                [units setObject:[NSArray arrayWithObjects:[NSNumber numberWithBool:hold.paused],
                    [NSNumber numberWithInt:hold.limit],nil] forKey:name];
        } else if (depth < 4 && [name hasSuffix:@".slice"] && ![name isEqual:@"session.slice"]) {
            [self readBelow:below depth:depth+1];
        }
    }
    closedir(folder);
}
- (void)read {
    [units removeAllObjects];
    if (!LAMadeUpProcesses()) [self readBelow:ownGroups() depth:0];
}
- (BOOL)any { return [units count] || [moved count]; }
- (LAHold)holdOf:(LAProcessEntry *)row {
    LAHold hold = { NO, 0 };
    LAProcessEntry *lead = [row mainProcess] ?: row;
    NSNumber *number = [NSNumber numberWithInt:[lead pid]];
    NSString *unit = [lead cgroupUnit], *known = [moved objectForKey:number];
    if (known && [known isEqual:unit]) { [moved removeObjectForKey:number]; known = nil; }
    NSArray *state = [units objectForKey:known ?: unit ?: @""];
    if (state) {
        hold.paused = [[state objectAtIndex:0] boolValue];
        hold.limit = [[state objectAtIndex:1] intValue];
    }
    return hold;
}
- (void)lead:(LAProcessEntry *)lead isIn:(NSString *)unit {
    if (lead && unit) [moved setObject:unit forKey:[NSNumber numberWithInt:[lead pid]]];
}
@end

// One call to the service manager of this account. Nil is a failure, and `gone` that there is none to ask.
static GVariant *ask(const char *method, GVariant *arguments, const char *reply, BOOL *gone) {
    static GDBusConnection *bus;
    GError *problem = NULL;
    if (!bus) bus = g_bus_get_sync(G_BUS_TYPE_SESSION,NULL,NULL);
    if (!bus) {
        if (gone) *gone = YES;
        g_variant_unref(g_variant_ref_sink(arguments));
        return NULL;
    }
    GVariant *answer = g_dbus_connection_call_sync(bus,"org.freedesktop.systemd1","/org/freedesktop/systemd1",
        "org.freedesktop.systemd1.Manager",method,arguments,reply ? G_VARIANT_TYPE(reply) : NULL,
        G_DBUS_CALL_FLAGS_NO_AUTO_START,4000,NULL,&problem);
    if (!answer) {
        if (gone) *gone = g_error_matches(problem,G_DBUS_ERROR,G_DBUS_ERROR_SERVICE_UNKNOWN) ||
            g_error_matches(problem,G_DBUS_ERROR,G_DBUS_ERROR_NAME_HAS_NO_OWNER);
        NSLog(@"systemd %s: %s",method,problem ? problem->message : "no answer");
        g_clear_error(&problem);
    }
    return answer;
}

static GVariant *numbers(NSArray *pids) {
    GVariantBuilder list;
    g_variant_builder_init(&list,G_VARIANT_TYPE("au"));
    for (NSNumber *pid in pids) g_variant_builder_add(&list,"u",(guint32)[pid intValue]);
    return g_variant_builder_end(&list);
}

// The parent of a process that still runs, and 0 for one that has ended and waits to be collected.
static pid_t parentOfLive(pid_t pid) {
    char path[64], text[512];
    snprintf(path,sizeof(path),"/proc/%d/stat",pid);
    FILE *file = fopen(path,"r");
    if (!file) return 0;
    size_t length = fread(text,1,sizeof(text)-1,file);
    fclose(file);
    text[length] = 0;
    char *end = strrchr(text,')'), state = 0;
    int parent = 0;
    return end && sscanf(end+1," %c %d",&state,&parent) == 2 && state != 'Z' && state != 'X' ? parent : 0;
}

// `roots` and every process of this account that descends from one of them.
static NSArray *withDescendants(NSArray *roots) {
    NSMutableDictionary *parents = [NSMutableDictionary dictionary];
    DIR *folder = opendir("/proc");
    struct dirent *item;
    struct stat owner;
    char path[64];
    while (folder && (item = readdir(folder))) {
        int pid = isdigit((unsigned char)item->d_name[0]) ? atoi(item->d_name) : 0;
        snprintf(path,sizeof(path),"/proc/%d",pid);
        if (pid <= 1 || stat(path,&owner) != 0 || owner.st_uid != getuid()) continue;
        pid_t parent = parentOfLive(pid);
        if (parent > 0) [parents setObject:[NSNumber numberWithInt:parent] forKey:[NSNumber numberWithInt:pid]];
    }
    if (folder) closedir(folder);
    NSMutableSet *found = [NSMutableSet set];
    for (NSNumber *pid in roots) if ([parents objectForKey:pid]) [found addObject:pid];
    for (BOOL grew = YES; grew;) {
        grew = NO;
        for (NSNumber *pid in parents) {
            if ([found containsObject:pid] || ![found containsObject:[parents objectForKey:pid]]) continue;
            [found addObject:pid];
            grew = YES;
        }
    }
    return [found allObjects];
}

static NSArray *membersOf(NSString *group) {
    NSMutableArray *found = [NSMutableArray array];
    for (NSString *line in [textOf([NSString stringWithFormat:@"%@%@/cgroup.procs",kGroups,group])
            componentsSeparatedByString:@"\n"])
        if ([line intValue] > 0) [found addObject:[NSNumber numberWithInt:[line intValue]]];
    return found;
}

// A name for the scope of an app, of which the list makes the app's own name again.
static NSString *scopeFor(LAProcessEntry *lead) {
    NSMutableString *name = [NSMutableString string];
    for (const char *c = [[lead name] UTF8String] ?: ""; *c; c++)
        [name appendFormat:@"%c",isalnum((unsigned char)*c) || *c == '.' || *c == '-' ? *c : '_'];
    return [NSString stringWithFormat:@"app-lumen-%@-%d.scope",[name length] ? (NSString *)name : @"app",[lead pid]];
}

@interface LAAppControl ()
- (void)gather;
- (NSString *)waitFor:(BOOL)paused limit:(int)percent;
@end

@implementation LAAppControl
- (id)initWithGroup:(NSString *)path pids:(NSArray *)list wider:(BOOL)more {
    if ((self = [super init])) {
        group = [path copy];
        unit = [[path lastPathComponent] copy];
        pids = [list copy];
        wider = more;
    }
    return self;
}
- (void)dealloc {
    [unit release]; [group release]; [pids release];
    [super dealloc];
}
- (NSString *)unit { return unit; }
- (NSArray *)pids { return pids; }
- (BOOL)wider { return wider; }

+ (LAAppControl *)controlOf:(LAProcessEntry *)lead members:(NSArray *)members make:(BOOL)make
                      error:(NSString **)error {
    NSString *failure = [lead signalRestriction];
    if (!lead) failure = @"Select a process first.";
    else if (LAMadeUpProcesses()) failure = @"These processes are a recording, so nothing was changed.";
    else if (!failure && ![lead stillMatches]) failure = @"This process has already quit. Select another.";
    if (failure) { if (error) *error = failure; return nil; }

    NSArray *chosen = withDescendants([members count] ? members : [NSArray arrayWithObject:
        [NSNumber numberWithInt:[lead pid]]]);
    NSString *group = groupOf([lead pid]), *held = group ? unitGroup(group) : nil;
    NSString *own = [ownGroups() stringByAppendingString:@"/"], *mine = groupOf(getpid());
    NSString *name = [held lastPathComponent];
    BOOL below = [held hasPrefix:own];
    BOOL session = [held hasPrefix:[NSString stringWithFormat:@"/user.slice/user-%u.slice/session-",getuid()]] &&
        [name hasSuffix:@".scope"];
    // A scope only says which processes belong together, so they can leave it for another. A service is
    // run by systemd, and a container counts on its group.
    BOOL leaves = session || (below && [name hasSuffix:@".scope"] &&
        ([name hasPrefix:@"app-"] || [name hasPrefix:@"tmux-spawn-"]));
    BOOL whole = below && !session && ![held hasPrefix:[own stringByAppendingString:@"session.slice/"]] &&
        ![name isEqual:@"init.scope"];
    if (!leaves && !whole) return nil;

    NSString *made = scopeFor(lead);
    if (leaves && !session) {
        // An app that already has a scope to itself stays in it.
        NSSet *all = [NSSet setWithArray:chosen];
        BOOL alone = [name isEqual:made];
        if (!alone) {
            alone = YES;
            for (NSNumber *pid in membersOf(held)) if (![all containsObject:pid]) { alone = NO; break; }
        }
        if (alone) { leaves = NO; whole = YES; }
    }
    if (!leaves) {
        // Never the unit that this monitor, or the desktop under it, runs in.
        NSArray *inside = membersOf(group);
        BOOL desktop = NO;
        for (NSNumber *pid in inside) desktop |= LAHoldsSession([pid intValue]);
        if (desktop || [mine isEqual:held] || [mine hasPrefix:[held stringByAppendingString:@"/"]]) {
            if (error) *error = @"Your desktop runs in this. Pausing or limiting it would hold up the screen.";
            return nil;
        }
        NSSet *all = [NSSet setWithArray:chosen];
        BOOL more = NO;
        for (NSNumber *pid in inside) if (![all containsObject:pid]) more = YES;
        return [[[self alloc] initWithGroup:held pids:more ? inside : chosen wider:more] autorelease];
    }
    if (!make) return nil;

    NSMutableArray *moving = [NSMutableArray array];
    for (NSNumber *pid in chosen) {
        if ([pid intValue] == getpid()) continue;
        if (LAHoldsSession([pid intValue])) {
            if (error) *error = @"Your desktop runs in this process. Pausing or limiting it would hold up the screen.";
            return nil;
        }
        [moving addObject:pid];
    }
    GVariantBuilder properties;
    g_variant_builder_init(&properties,G_VARIANT_TYPE("a(sv)"));
    g_variant_builder_add(&properties,"(sv)","Description",
        g_variant_new_string([[NSString stringWithFormat:@"%@, as Activity Monitor holds it",[lead name]] UTF8String]));
    g_variant_builder_add(&properties,"(sv)","Slice",g_variant_new_string("app.slice"));
    // systemd adds a process to a running unit only where the unit may arrange its own group.
    g_variant_builder_add(&properties,"(sv)","Delegate",g_variant_new_boolean(TRUE));
    // Only the lead starts it: a helper that ends in this moment would have systemd refuse them all.
    g_variant_builder_add(&properties,"(sv)","PIDs",numbers([NSArray arrayWithObject:[NSNumber numberWithInt:[lead pid]]]));
    BOOL gone = NO;
    GVariantBuilder none;
    g_variant_builder_init(&none,G_VARIANT_TYPE("a(sa(sv))"));
    GVariant *job = ask("StartTransientUnit",g_variant_new("(ssa(sv)a(sa(sv)))",[made UTF8String],"fail",
        &properties,&none),"(o)",&gone);
    if (!job) {
        if (error && !gone) *error = kRefused;
        return nil;
    }
    g_variant_unref(job);
    // The scope is there once its job has run, and the lead is in it then.
    for (int tries = 0; tries < 300 && ![[groupOf([lead pid]) lastPathComponent] isEqual:made]; tries++) usleep(10000);
    if (![[groupOf([lead pid]) lastPathComponent] isEqual:made]) {
        if (error) *error = [lead stillMatches] ? kRefused : @"This process has already quit. Select another.";
        return nil;
    }
    LAAppControl *control = [[[self alloc] initWithGroup:groupOf([lead pid]) pids:moving wider:NO] autorelease];
    [control gather];
    return control;
}

+ (LAAppControl *)heldUnitOf:(LAProcessEntry *)lead {
    NSString *group = LAMadeUpProcesses() || !lead ? nil : groupOf([lead pid]), *held = group ? unitGroup(group) : nil;
    if (![held hasPrefix:[ownGroups() stringByAppendingString:@"/"]]) return nil;
    return [[[self alloc] initWithGroup:held pids:membersOf(group) wider:YES] autorelease];
}

// Brings in every chosen process that is still elsewhere, and what they started between being counted and
// being moved. A process starts where its parent is, so each round leaves fewer.
- (void)gather {
    if (wider) return;
    for (int pass = 0; pass < 6; pass++) {
        NSMutableArray *strays = [NSMutableArray array];
        NSArray *all = withDescendants(pids);
        for (NSNumber *pid in all)
            if ([pid intValue] != getpid() && ![[unitGroup(groupOf([pid intValue]) ?: @"/") lastPathComponent] isEqual:unit])
                [strays addObject:pid];
        [pids release];
        pids = [all copy];
        if (![strays count]) return;
        GVariant *done = ask("AttachProcessesToUnit",g_variant_new("(ss@au)",[unit UTF8String],"",numbers(strays)),NULL,NULL);
        // One that ended has the rest refused with it, so they go one at a time.
        if (!done) for (NSNumber *pid in strays) {
            GVariant *one = ask("AttachProcessesToUnit",g_variant_new("(ss@au)",[unit UTF8String],"",
                numbers([NSArray arrayWithObject:pid])),NULL,NULL);
            if (one) g_variant_unref(one);
        }
        if (done) g_variant_unref(done);
    }
}
// systemd answers before the kernel has it. What a person is told is what the control group says.
- (NSString *)waitFor:(BOOL)paused limit:(int)percent {
    LAHold now = { NO, 0 };
    for (int tries = 0; tries < 400; tries++) {
        if (!readHold(group,&now)) return @"It has already quit.";
        if (percent < 0 ? now.paused == paused : now.limit == percent) return nil;
        usleep(10000);
    }
    return kRefused;
}
- (NSString *)setPaused:(BOOL)paused {
    GVariant *done = ask(paused ? "FreezeUnit" : "ThawUnit",g_variant_new("(s)",[unit UTF8String]),NULL,NULL);
    if (!done) return kRefused;
    g_variant_unref(done);
    // Paused, none of them starts another, so one more look finds them all.
    if (paused) [self gather];
    return [self waitFor:paused limit:-1];
}
- (NSString *)setLimit:(int)percent {
    GVariantBuilder properties;
    g_variant_builder_init(&properties,G_VARIANT_TYPE("a(sv)"));
    g_variant_builder_add(&properties,"(sv)","CPUQuotaPerSecUSec",
        g_variant_new_uint64(percent > 0 ? (guint64)percent*10000 : G_MAXUINT64));
    GVariant *done = ask("SetUnitProperties",g_variant_new("(sba(sv))",[unit UTF8String],TRUE,&properties),NULL,NULL);
    if (!done) return kRefused;
    g_variant_unref(done);
    [self gather];
    return [self waitFor:NO limit:percent];
}
@end
