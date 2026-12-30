// SPDX-License-Identifier: GPL-2.0-or-later
// The list of processes as apps. Part of ProcSampler.m.
//
// It works on the records of a reading and makes an object only for a row that is listed: three hundred kernel
// threads are one row. What a group is called stays with the outline from one reading to the next.

@implementation LAWindowOwners
+ (LAWindowOwners *)ownersFromList:(id)list {
    if (![list isKindOfClass:[NSArray class]] || ![list count]) return nil;
    LAWindowOwners *owners = [[LAWindowOwners new] autorelease];
    owners->pids = calloc([list count],sizeof(int));
    owners->silent = calloc([list count],sizeof(BOOL));
    for (id one in list) {
        if (![one isKindOfClass:[NSDictionary class]]) continue;
        id pid = [one objectForKey:@"pid"], responding = [one objectForKey:@"responding"];
        if (![pid isKindOfClass:[NSNumber class]] || [pid intValue] <= 1) continue;
        owners->pids[owners->count] = [pid intValue];
        // Only a plain "no" marks an app.
        owners->silent[owners->count++] = [responding isKindOfClass:[NSNumber class]] && ![responding boolValue];
    }
    return owners->count ? owners : nil;
}
- (void)dealloc { free(pids); free(silent); [super dealloc]; }
- (LAWindowOwners *)answering {
    LAWindowOwners *same = [[LAWindowOwners new] autorelease];
    same->count = count;
    same->pids = malloc(count*sizeof(int));
    memcpy(same->pids,pids,count*sizeof(int));
    same->silent = calloc(count,sizeof(BOOL));
    return same;
}
- (NSUInteger)count { return count; }
- (BOOL)hasPID:(int)pid {
    for (NSUInteger i=0; i<count; i++) if (pids[i] == pid) return YES;
    return NO;
}
- (BOOL)isSilent:(int)pid {
    for (NSUInteger i=0; i<count; i++) if (pids[i] == pid && silent[i]) return YES;
    return NO;
}
@end

// What stays of a group between readings.
@interface LAGroupName : NSObject {
@public
    NSString *key, *mostly;
    LAProcessFacts *facts;
    NSUInteger members, seen;
    int mostlyPID;
}
@end
@implementation LAGroupName
- (void)dealloc { [key release]; [mostly release]; [facts release]; [super dealloc]; }
@end

enum { None = -1 };
typedef struct {
    LAProcessFacts *facts;      // of its first member
    int first, last, count;     // members, linked in the order of the kernel
    int window;                 // the member it is about, when that one has a window
    int root, roots;            // members that no other member started
    BOOL kernel;
} LAGroupDraft;

typedef struct { LASortCtx by; BOOL appsFirst; NSDictionary *held; } LARowOrder;

static NSString *groupKeyOf(LAProcessFacts *facts) {
    if (!facts->groupKey) facts->groupKey = [[facts->appGroup ?: facts->name ?: @"" lowercaseString] retain];
    return facts->groupKey;
}
static double measured(const LAProcessFigures *f, LASortColumn column) {
    switch (column) {
        case LASortByMemory: return f->rssBytes;
        case LASortByCPUTime: return f->cpuTimeSeconds;
        case LASortByIO: return f->hasIORate ? f->ioReadBytesPerSec+f->ioWriteBytesPerSec : 0;
        case LASortByPower: return f->hasPower && f->powerScore >= 1 ? f->powerScore : 0;
        case LASortByThreads: return f->threads;
        default: return f->cpuPercent >= .05 ? f->cpuPercent : 0;
    }
}
static NSInteger compareRows(id a, id b, void *context) {
    LARowOrder *order = context;
    if (order->held) {
        NSNumber *one = [order->held objectForKey:[a identity]], *two = [order->held objectForKey:[b identity]];
        if (one && two) return [one compare:two];
        if (one || two) return one ? NSOrderedAscending : NSOrderedDescending;
    }
    if (order->appsFirst) {
        if ([a isNotResponding] != [b isNotResponding]) return [a isNotResponding] ? NSOrderedAscending : NSOrderedDescending;
        if ([a rowKind] != [b rowKind]) return [a rowKind] < [b rowKind] ? NSOrderedAscending : NSOrderedDescending;
    }
    return compareProcesses(a,b,&order->by);
}
// The processes of a reading by number.
typedef struct { const LARecord **records; int *slots; NSUInteger mask; } LAPIDTable;
static int indexOfPID(const LAPIDTable *table, int pid) {
    NSUInteger at = (unsigned)pid & table->mask;
    while (table->slots[at] != None && table->records[table->slots[at]]->facts->pid != pid) at = (at+1) & table->mask;
    return table->slots[at];
}
static BOOL isKernel(const LARecord *r) {
    return !r->vsize && (r->facts->pid == 2 || r->ppid == 2) && r->state != 'Z' && r->state != 'X';
}
static void addMember(LAGroupDraft *group, int *next, int i) {
    if (group->count++) next[group->last] = i;
    else group->first = i;
    group->last = i;
    next[i] = None;
}

@implementation LAOutline
- (id)init {
    if ((self = [super init])) {
        names = [NSMutableDictionary new];
        open = [NSMutableSet new];
    }
    return self;
}
- (void)dealloc { [names release]; [open release]; [windows release]; [super dealloc]; }
- (void)setWindows:(LAWindowOwners *)owners { [owners retain]; [windows release]; windows = owners; }
- (LAWindowOwners *)windows { return windows; }
- (BOOL)isOpen:(LAProcessEntry *)row { return [row isGroup] && [open containsObject:[row identity]]; }
- (void)setOpen:(BOOL)flag row:(LAProcessEntry *)row {
    if (![row isGroup]) return;
    if (flag) [open addObject:[row identity]];
    else [open removeObject:[row identity]];
}
- (NSUInteger)matched { return matched; }

- (LAGroupName *)nameFor:(LAGroupDraft *)group key:(NSString *)key title:(NSString *)title lead:(LAProcessFacts *)lead {
    LAGroupName *name = [names objectForKey:key];
    if (!name) {
        name = [[LAGroupName new] autorelease];
        name->key = [[@"group:" stringByAppendingString:key] retain];
        [names setObject:name forKey:key];
    }
    if (!name->facts || name->facts->pid != lead->pid || name->facts->start != lead->start ||
        name->facts->uid != lead->uid || name->members != (NSUInteger)group->count) {
        [name->facts release];
        name->facts = newFacts(lead->pid,lead->start,lead->uid,lead->user,title,
            [NSString stringWithFormat:@"%d processes in %@",group->count,title],title,lead->cgroupUnit);
        name->facts->named = YES;
        name->members = group->count;
    }
    return name;
}

- (NSArray *)rowsOf:(LAProcSampler *)sample scope:(LAProcessScope)scope query:(NSString *)query
             sortBy:(LASortColumn)column ascending:(BOOL)ascending appsFirst:(BOOL)appsFirst
            keeping:(NSArray *)held {
    NSUInteger total;
    const LARecord **records = recordsOf(sample,&total);
    NSString *q = trimmedQuery(query);
    LARowOrder order = { { column, ascending }, appsFirst, nil };
    if (held) {
        NSMutableDictionary *places = [NSMutableDictionary dictionaryWithCapacity:[held count]];
        NSUInteger place = 0;
        for (LAProcessEntry *row in held) [places setObject:[NSNumber numberWithUnsignedInteger:place++] forKey:[row identity]];
        order.held = places;
    }
    matched = 0;
    if (!total) return [NSArray array];

    LAProcessFigures *figures = malloc(total*sizeof(*figures));
    LAGroupDraft *groups = malloc((total+1)*sizeof(*groups));
    // Twice as many places as processes, so that a search in either table ends soon.
    NSUInteger places = 16;
    while (places < 2*total) places *= 2;
    int *next = malloc(total*sizeof(int)), *owner = malloc(total*sizeof(int));
    int *byPID = malloc(places*sizeof(int)), *byKey = malloc(places*sizeof(int));
    memset(byPID,0xff,places*sizeof(int));
    memset(byKey,0xff,places*sizeof(int));
    LAPIDTable table = { records, byPID, places-1 };
    for (NSUInteger i=0; i<total; i++) {
        figuresOf(sample,records[i],&figures[i]);
        next[i] = None;
        owner[i] = None;
        if (!isWanted(records[i]->facts,&figures[i],scope,q,[sample currentUid])) { next[i] = None-1; continue; }
        matched++;
        NSUInteger at = (unsigned)records[i]->facts->pid & table.mask;
        while (byPID[at] != None) at = (at+1) & table.mask;
        byPID[at] = i;
    }

    // By unit or name first. In `byKey` stands the first group of a key: the one without a window of its own.
    int count = 0, kernel = None;
    for (NSUInteger i=0; i<total; i++) {
        if (next[i] == None-1) continue;
        LAGroupDraft fresh = { .facts = records[i]->facts, .window = None, .root = None };
        if (isKernel(records[i])) {
            if (kernel == None) { kernel = count; fresh.kernel = YES; groups[count++] = fresh; }
            owner[i] = kernel;
            continue;
        }
        NSString *key = groupKeyOf(records[i]->facts);
        NSUInteger at = [key hash] & table.mask;
        while (byKey[at] != None && ![groupKeyOf(groups[byKey[at]].facts) isEqualToString:key]) at = (at+1) & table.mask;
        if (byKey[at] == None) { byKey[at] = count; groups[count++] = fresh; }
        owner[i] = byKey[at];
    }
    // A process with a window is an app of its own. The first of a unit takes in what belongs to none of them.
    int units = count;
    for (NSUInteger i=0; windows && i<total; i++) {
        if (owner[i] == None || owner[i] == kernel || ![windows hasPID:records[i]->facts->pid]) continue;
        if (groups[owner[i]].window == None) { groups[owner[i]].window = i; continue; }
        LAGroupDraft fresh = { .facts = records[i]->facts, .window = i, .root = None };
        groups[count] = fresh;
        owner[i] = count++;
    }
    if (count > units) for (NSUInteger i=0; i<total; i++) {
        if (owner[i] == None || owner[i] >= units || groups[owner[i]].window == (int)i) continue;
        // Up to the nearest one with a window, inside the unit. Only a broken reading has a circle in it.
        int up = i;
        for (int steps=0; steps<64; steps++) {
            up = indexOfPID(&table,records[up]->ppid);
            if (up == None || owner[up] == None) break;
            BOOL split = owner[up] >= units;
            if (!split && owner[up] != owner[i]) break;
            if (groups[owner[up]].window != up) continue;
            if (split) owner[i] = owner[up];
            break;
        }
    }
    for (NSUInteger i=0; i<total; i++) {
        if (owner[i] == None) continue;
        LAGroupDraft *group = &groups[owner[i]];
        addMember(group,next,i);
        int parent = indexOfPID(&table,records[i]->ppid);
        if (parent == None || parent == (int)i || owner[parent] != owner[i]) { group->root = i; group->roots++; }
    }

    NSMutableArray *top = [NSMutableArray arrayWithCapacity:count];
    int named = 0;
    NSMutableDictionary *inside = nil;  // of the rows that are open, by identity
    for (int g=0; g<count; g++) {
        LAGroupDraft *group = &groups[g];
        if (!group->count) continue;
        BOOL silent = group->window != None && [windows isSilent:records[group->window]->facts->pid];
        NSString *unit = group->facts->cgroupUnit;
        BOOL started = !windows && [unit hasPrefix:@"app-"] && [unit rangeOfString:@"autostart"].location == NSNotFound;
        LARowKind kind = group->kernel ? LARowKernel : group->window != None || started ? LARowApp : LARowBackground;
        if (group->count == 1 && !group->kernel) {
            LAProcessEntry *row = newEntry(records[group->first]->facts,&figures[group->first],nil);
            markRow(row,kind,silent);
            [top addObject:row];
            [row release];
            continue;
        }
        LAProcessFigures sum = { .powerWatts = NAN, .state = 'S' };
        int *members = malloc(group->count*sizeof(int)), most = group->first, n = 0;
        for (int i=group->first; i != None; i = next[i]) {
            members[n++] = records[i]->facts->pid;
            addFigures(&sum,&figures[i]);
            if (measured(&figures[i],column) > measured(&figures[most],column)) most = i;
        }
        double all = measured(&sum,column), share = measured(&figures[most],column);
        limitFigures(&sum);
        int chief = group->kernel ? None : group->window != None ? group->window : group->roots == 1 ? group->root : None;
        int lead = chief != None ? chief : group->first;
        sum.ppid = figures[lead].ppid;
        sum.nice = figures[lead].nice;
        NSString *key = groupKeyOf(group->facts), *title = group->facts->appGroup ?: group->facts->name ?: @"";
        if (group->kernel) { key = @"\nkernel"; title = @"Kernel threads"; }
        else if (g >= units) {
            title = group->facts->name ?: title;
            key = [NSString stringWithFormat:@"%@\n%d:%llu",key,group->facts->pid,group->facts->start];
        }
        LAGroupName *name = [self nameFor:group key:key title:title lead:records[lead]->facts];
        name->seen = pass;
        named++;
        BOOL ranks = column != LASortByPID && column != LASortByName && column != LASortByUser;
        LAProcessFacts *top1 = records[most]->facts;
        if (!ranks || !(all > 0) || share < .6*all) { [name->mostly release]; name->mostly = nil; name->mostlyPID = 0; }
        else if (name->mostlyPID != top1->pid || !name->mostly) {
            [name->mostly release];
            name->mostlyPID = top1->pid;
            BOOL same = !top1->name || [top1->name caseInsensitiveCompare:title] == NSOrderedSame;
            name->mostly = [(same ? [NSString stringWithFormat:@"Mostly PID %d",top1->pid]
                : [@"Mostly " stringByAppendingString:top1->name]) retain];
        }
        LAProcessEntry *main = chief == None ? nil : [newEntry(records[chief]->facts,&figures[chief],nil) autorelease];
        LAProcessEntry *row = newEntry(name->facts,&sum,nil);
        markRow(row,kind,silent);
        if (main) markRow(main,LARowProcess,silent);
        makeGroup(row,members,group->count,name->key,name->mostly,main);
        [top addObject:row];
        if ([open containsObject:name->key]) {
            NSMutableArray *list = [NSMutableArray arrayWithCapacity:group->count];
            for (int i=group->first; i != None; i = next[i]) {
                LAProcessEntry *child = newEntry(records[i]->facts,&figures[i],nil);
                markRow(child,LARowProcess,silent && i == group->window);
                [list addObject:child];
                [child release];
            }
            LARowOrder within = order;
            within.appsFirst = NO;
            [list sortUsingFunction:compareRows context:&within];
            for (NSUInteger i=0; i<[list count]; i++) {
                LAProcessEntry *child = [[list objectAtIndex:i] copyWithTreeDepth:1 lastChild:i+1 == [list count]];
                [list replaceObjectAtIndex:i withObject:child];
                [child release];
            }
            if (!inside) inside = [NSMutableDictionary dictionary];
            [inside setObject:list forKey:name->key];
        }
        [row release];
    }
    [top sortUsingFunction:compareRows context:&order];
    free(figures); free(groups); free(next); free(owner); free(byPID); free(byKey);
    if ([names count] > (NSUInteger)named) for (NSString *key in [names allKeys]) {
        LAGroupName *name = [names objectForKey:key];
        if (name->seen != pass) [names removeObjectForKey:key];
    }
    pass++;
    if (!inside) return top;
    NSMutableArray *rows = [NSMutableArray arrayWithCapacity:matched];
    for (LAProcessEntry *row in top) {
        [rows addObject:row];
        NSArray *list = [row isGroup] ? [inside objectForKey:[row identity]] : nil;
        if (list) [rows addObjectsFromArray:list];
    }
    return rows;
}
@end
