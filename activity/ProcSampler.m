// SPDX-License-Identifier: GPL-2.0-or-later
#ifndef _GNU_SOURCE
#define _GNU_SOURCE
#endif
#import "ProcSampler.h"
#import "ProcessSource.h"
#import "KeptFiles.h"
#include <ctype.h>
#include <errno.h>
#include <fcntl.h>
#include <sys/pidfd.h>
#include <signal.h>
#include <dirent.h>
#include <limits.h>
#include <math.h>
#include <sys/stat.h>
#include <pwd.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <strings.h>
#include <sys/resource.h>
#include <sys/socket.h>
#include <sys/syscall.h>
#include <sys/un.h>
#include <sys/utsname.h>
#include <time.h>
#include <unistd.h>

static unsigned long long sumCpuTicks(const LACpuTicks *t) {
    return t->user + t->nice + t->system + t->idle +
           t->iowait + t->irq + t->softirq + t->steal;
}

static BOOL parseCpuLine(const char *line, LACpuTicks *out) {
    unsigned long long fields[8] = {0};
    int count = 0;
    while (*line && *line != ' ') line++;
    while (count < 8) {
        while (*line == ' ') line++;
        if (*line < '0' || *line > '9') break;
        while (*line >= '0' && *line <= '9') fields[count] = fields[count]*10+(unsigned long long)(*line++-'0');
        count++;
    }
    *out = (LACpuTicks){ fields[0], fields[1], fields[2], fields[3], fields[4], fields[5], fields[6], fields[7] };
    return count >= 4;
}

// A process controls its display name. Keep line breaks and formatting
// controls out of the review question.
static NSString *displayName(NSString *name) {
    return [[name componentsSeparatedByCharactersInSet:[NSCharacterSet controlCharacterSet]]
        componentsJoinedByString:@" "];
}

// What the kernel says about a process are bytes, not always text: an old
// program may be started with a Latin-1 file name, and the kernel's limit can cut
// a character in half. What is UTF-8 is kept, and any other byte is read as
// Latin-1. Where the text was cut, half a character at its end is left out.
static NSString *readableText(const char *start, size_t length, BOOL cut) {
    const unsigned char *bytes = (const unsigned char *)start;
    NSString *whole = [[[NSString alloc] initWithBytes:start length:length encoding:NSUTF8StringEncoding] autorelease];
    if (whole) return whole;
    NSMutableData *utf8 = [NSMutableData dataWithCapacity:length*2];
    for (size_t i=0; i<length; ) {
        unsigned char c = bytes[i];
        size_t need = c < 0x80 ? 1 : c >= 0xC2 && c < 0xE0 ? 2 : (c & 0xF0) == 0xE0 ? 3 : c >= 0xF0 && c < 0xF5 ? 4 : 0;
        size_t have = need ? 1 : 0;
        while (have && have < need && i+have < length && (bytes[i+have] & 0xC0) == 0x80) have++;
        if (cut && have < need && i+have == length) break;
        // The decoder also refuses surrogates and overlong forms.
        if (have == need && need && (need == 1 ||
            [[[NSString alloc] initWithBytes:bytes+i length:need encoding:NSUTF8StringEncoding] autorelease])) {
            [utf8 appendBytes:bytes+i length:need];
            i += need;
            continue;
        }
        unsigned char latin[2] = { 0xC0 | (c >> 6), 0x80 | (c & 0x3F) };
        [utf8 appendBytes:latin length:2];
        i++;
    }
    return [[[NSString alloc] initWithData:utf8 encoding:NSUTF8StringEncoding] autorelease];
}

NSArray *LAKeepingOrder(NSArray *shown, NSArray *fresh) {
    NSMutableDictionary *byKey = [NSMutableDictionary dictionaryWithCapacity:[fresh count]];
    for (LAProcessEntry *entry in fresh) [byKey setObject:entry forKey:[entry identity]];
    NSMutableArray *kept = [NSMutableArray arrayWithCapacity:[fresh count]];
    for (LAProcessEntry *entry in shown) {
        LAProcessEntry *now = [byKey objectForKey:[entry identity]];
        if (!now) continue;
        [kept addObject:now];
        [byKey removeObjectForKey:[entry identity]];
    }
    for (LAProcessEntry *entry in fresh)
        if ([byKey objectForKey:[entry identity]]) [kept addObject:entry];
    return kept;
}

static NSString *processName(const char *start, size_t length) {
    return displayName(readableText(start,length,length >= 15));
}

// Whether a process shown under this name is the one the kernel gives this name
// of "length" bytes. The kernel keeps 15 of them.
static BOOL sameName(NSString *shown, NSString *kernel, size_t length) {
    return length >= 15 ? [shown hasPrefix:kernel] : [shown isEqual:kernel];
}

// The process at the other end of this session's display socket.
static pid_t compositorPID(void) {
    static pid_t found;
    if (found) return found;
    const char *display = getenv("WAYLAND_DISPLAY"), *runtime = getenv("XDG_RUNTIME_DIR");
    struct sockaddr_un addr = { .sun_family = AF_UNIX };
    if (!display || !*display) display = "wayland-0";
    int length = display[0] == '/' ? snprintf(addr.sun_path,sizeof(addr.sun_path),"%s",display)
        : snprintf(addr.sun_path,sizeof(addr.sun_path),"%s/%s",runtime ?: "",display);
    if (length <= 0 || length >= (int)sizeof(addr.sun_path)) return 0;
    int fd = socket(AF_UNIX,SOCK_STREAM | SOCK_CLOEXEC | SOCK_NONBLOCK,0);
    if (fd < 0) return 0;
    struct ucred peer;
    socklen_t size = sizeof(peer);
    if (connect(fd,(struct sockaddr *)&addr,sizeof(addr)) == 0 &&
        getsockopt(fd,SOL_SOCKET,SO_PEERCRED,&peer,&size) == 0) found = peer.pid;
    close(fd);
    return found;
}
pid_t LAParentOf(pid_t pid) {
    char path[PATH_MAX], buffer[512];
    snprintf(path,sizeof(path),"%s/%d/stat",LAProcessRoot(),pid);
    FILE *file = fopen(path,"r");
    if (!file) return 0;
    size_t n = fread(buffer,1,sizeof(buffer)-1,file);
    fclose(file);
    buffer[n] = 0;
    char *end = strrchr(buffer,')');
    int parent = 0;
    return end && sscanf(end+1," %*c %d",&parent) == 1 ? parent : 0;
}
static BOOL isAncestor(pid_t candidate, pid_t pid) {
    for (int depth = 0; pid > 1 && depth < 64; depth++) {
        pid = LAParentOf(pid);
        if (pid == candidate) return YES;
    }
    return NO;
}
BOOL LAHoldsSession(pid_t pid) {
    if (pid <= 1 || pid == getpid()) return NO;
    pid_t compositor = compositorPID();
    return pid == compositor || isAncestor(pid,getpid()) || (compositor > 1 && isAncestor(pid,compositor));
}
// What went wrong, for a person. The number of a process and the name of an
// error help nobody decide what to do next.
static NSString *plainError(int code) {
    if (code == ESRCH) return @"It has already quit.";
    if (code == EPERM || code == EACCES) return @"Only an administrator can change this process.";
    return @"The system didn’t allow it. Refresh, then try again.";
}

static BOOL parseDRMEngineSeconds(const char *s, double *outSecs) {
    while (*s && isspace((unsigned char)*s)) s++;
    if (!*s) return NO;
    char *end = NULL;
    errno = 0;
    double val = strtod(s, &end);
    if (errno || end == s || !isfinite(val) || val < 0.0) return NO;
    while (*end && isspace((unsigned char)*end)) end++;
    double scale = 1e-9; // Linux DRM fdinfo engine counters default to ns
    if (strncasecmp(end, "ns", 2) == 0) scale = 1e-9;
    else if (strncasecmp(end, "us", 2) == 0) scale = 1e-6;
    else if (strncasecmp(end, "ms", 2) == 0) scale = 1e-3;
    else if (*end == 's' || *end == 'S') scale = 1.0;
    // More than a counter of nanoseconds can hold is not a time.
    if (val * scale > 1.9e10) return NO;
    if (outSecs) *outSecs = val * scale;
    return YES;
}

static NSString *trimmedFieldValue(const char *s) {
    NSString *str = [NSString stringWithUTF8String:s];
    if (!str) return nil;
    NSString *t = [str stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    return [t length] ? t : nil;
}

#include "ProcessStore.inc"

static NSString *unescapeSystemdUnit(NSString *s) {
    if ([s rangeOfString:@"\\x2d"].location == NSNotFound) return s;
    return [s stringByReplacingOccurrencesOfString:@"\\x2d" withString:@"-"];
}

// The innermost service or scope that the text of a process's cgroup names.
static NSString *unitIn(char *buf) {
    NSString *best = nil;
    char *line = buf;
    while (line && *line) {
        char *nl = strchr(line, '\n');
        if (nl) *nl = '\0';

        // Format: hierarchy-ID:controller-list:cgroup-path
        char *c1 = strchr(line, ':');
        char *c2 = c1 ? strchr(c1 + 1, ':') : NULL;
        if (c2) {
            BOOL isV2 = (line[0] == '0' && line[1] == ':' && line[2] == ':');
            char *cgPath = c2 + 1;
            size_t plen = strlen(cgPath);
            while (plen > 0 && (cgPath[plen - 1] == '\r' || cgPath[plen - 1] == ' ' || cgPath[plen - 1] == '/')) {
                cgPath[--plen] = '\0';
            }
            // Walk path components from right to left for the innermost .service or .scope
            while (plen > 0) {
                char *slash = strrchr(cgPath, '/');
                const char *comp = slash ? (slash + 1) : cgPath;
                size_t clen = strlen(comp);
                if ((clen > 8 && strcmp(comp + clen - 8, ".service") == 0) ||
                    (clen > 6 && strcmp(comp + clen - 6, ".scope") == 0)) {
                    NSString *found = [NSString stringWithUTF8String:comp];
                    if (found) {
                        best = found;
                        if (isV2) return best;
                    }
                    break;
                }
                if (!slash) break;
                *slash = '\0';
                plen = (size_t)(slash - cgPath);
            }
        }
        line = nl ? (nl + 1) : NULL;
    }
    return best;
}

static NSString *stripTrailingInstanceToken(NSString *s) {
    NSRange at = [s rangeOfString:@"@"];
    if (at.location != NSNotFound && at.location > 0) {
        s = [s substringToIndex:at.location];
    }
    // Strip trailing -<digits> or -<long-hex-uuid> from systemd app scopes
    NSRange dash = [s rangeOfString:@"-" options:NSBackwardsSearch];
    if (dash.location != NSNotFound && dash.location > 0 && dash.location + 1 < [s length]) {
        NSString *tail = [s substringFromIndex:dash.location + 1];
        const char *t = [tail UTF8String];
        BOOL allDigits = YES, allHex = YES;
        size_t tlen = strlen(t);
        for (size_t i = 0; i < tlen; i++) {
            if (!isdigit((unsigned char)t[i])) allDigits = NO;
            if (!isxdigit((unsigned char)t[i])) allHex = NO;
        }
        if ((allDigits && tlen >= 1) || (allHex && tlen >= 8)) {
            s = [s substringToIndex:dash.location];
        }
    }
    return s;
}

static NSString *deriveAppGroup(NSString *cgroupUnit, NSString *procName) {
    if ([cgroupUnit length]) {
        NSString *u = unescapeSystemdUnit(cgroupUnit);
        BOOL isScope = [u hasSuffix:@".scope"];
        BOOL isService = [u hasSuffix:@".service"];
        if ([u hasPrefix:@"app-"] && (isScope || isService)) {
            NSString *core = [u substringFromIndex:4];
            core = [core substringToIndex:[core length] - (isScope ? 6 : 8)];
            core = stripTrailingInstanceToken(core);

            NSArray *prefixes = [NSArray arrayWithObjects:
                @"gnome-", @"kde-", @"flatpak-", @"lumen-", @"snap.", @"dbus-:", nil];
            for (NSString *pref in prefixes) {
                if ([[core lowercaseString] hasPrefix:pref] && [core length] > [pref length]) {
                    core = [core substringFromIndex:[pref length]];
                    break;
                }
            }
            // Strip reverse-DNS prefixes like org.mozilla.firefox -> firefox
            NSArray *dots = [core componentsSeparatedByString:@"."];
            if ([dots count] >= 3) {
                NSString *first = [[dots objectAtIndex:0] lowercaseString];
                if ([first isEqualToString:@"org"] || [first isEqualToString:@"com"] ||
                    [first isEqualToString:@"io"] || [first isEqualToString:@"net"] ||
                    [first isEqualToString:@"dev"] || [first isEqualToString:@"app"]) {
                    NSString *last = [dots lastObject];
                    if ([last length]) core = last;
                }
            }
            core = [core stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
            if ([core length]) return core;
        } else if (isService &&
                   ![u hasPrefix:@"user@"] &&
                   ![u isEqualToString:@"init.scope"]) {
            NSString *core = [u substringToIndex:[u length] - 8];
            NSRange at = [core rangeOfString:@"@"];
            if (at.location != NSNotFound && at.location > 0) {
                core = [core substringToIndex:at.location];
            }
            if ([core length]) return core;
        }
    }

    NSString *name = [procName length] ? procName : @"(unknown)";
    if ([name hasPrefix:@"Web Content"] ||
        [name hasPrefix:@"Isolated Web Co"] ||
        [name hasPrefix:@"Privileged Cont"] ||
        [name hasPrefix:@"WebExtensions"] ||
        [name hasPrefix:@"RDD Process"] ||
        [name hasPrefix:@"Socket Process"]) {
        return @"firefox";
    }
    NSString *lower = [name lowercaseString];
    if ([lower hasPrefix:@"chromium"]) return @"chromium";
    if ([lower hasPrefix:@"chrome"]) return @"chrome";
    return name;
}

#include "ProcessReader.inc"

static double powerScore(double cpuPct, NSUInteger cores, double gpuPct, double wakeups, double ioBps,
                         double *outCPU, double *outGPU, double *outWakeup, double *outIO) {
    double c = MAX(0.0, isfinite(cpuPct) ? cpuPct : 0.0) * (double)MAX((NSUInteger)1, cores);
    double g = MAX(0.0, isfinite(gpuPct) ? gpuPct : 0.0) * 1.2;
    double w = MAX(0.0, isfinite(wakeups) ? wakeups : 0.0) * 0.01;
    double io = (MAX(0.0, isfinite(ioBps) ? ioBps : 0.0) / (1024.0 * 1024.0)) * 0.5;
    if (outCPU) *outCPU = c;
    if (outGPU) *outGPU = g;
    if (outWakeup) *outWakeup = w;
    if (outIO) *outIO = io;
    return c + g + w + io;
}

@interface LAProcessEntry (Figures)
- (const LAProcessFigures *)figures;
@end

@implementation LAProcessEntry
- (BOOL)holdsSession {
    return ![self isGroup] && LAHoldsSession(pid);
}
- (NSString *)identity {
    if (key) return key;
    if ([self isGroup]) {
        return [NSString stringWithFormat:@"group:%@", [self appGroup]];
    }
    return [NSString stringWithFormat:@"%d:%llu", pid, startTimeTicks];
}

- (NSString *)signalRestriction {
    if ([self isGroup]) return @"Expand this group or switch to Flat/Tree view to control individual processes.";
    if (pid <= 1) return @"This process runs the whole computer, so it can’t be stopped here.";
    if (pid == getpid()) return @"Use Ctrl+Q to quit Activity Monitor.";
    if (uid != getuid()) return @"Only your own processes can be stopped.";
    if (figures.state == 'Z' || figures.state == 'X') return @"This process has already exited.";
    return nil;
}

- (BOOL)stillMatches {
    char path[PATH_MAX], buffer[2048];
    snprintf(path,sizeof(path),"%s/%d/stat",LAProcessRoot(),pid);
    FILE *file = fopen(path,"r");
    if (!file) return NO;
    size_t n = fread(buffer,1,sizeof(buffer)-1,file);
    fclose(file);
    buffer[n] = 0;
    char *start = strchr(buffer,'('), *end = strrchr(buffer,')');
    if (!start || !end || end <= start || end[1] != ' ' || end[2] == 'Z' || end[2] == 'X' ||
        !sameName([self name],processName(start+1,end-start-1),end-start-1)) return NO;
    // Field 3 follows the closing parenthesis. Field 22 is starttime.
    char *token = end+2;
    for (int field = 3; field < 22; field++) {
        token = strchr(token,' ');
        if (!token) return NO;
        token++;
    }
    if (!startTimeTicks || strtoull(token,NULL,10) != startTimeTicks) return NO;
    snprintf(path,sizeof(path),"%s/%d/status",LAProcessRoot(),pid);
    file = fopen(path,"r");
    if (!file) return NO;
    unsigned owner = UINT_MAX;
    while (fgets(buffer,sizeof(buffer),file))
        if (sscanf(buffer,"Uid: %u",&owner) == 1) break;
    fclose(file);
    return owner != UINT_MAX && owner == uid;
}

- (void)dealloc {
    [facts release];
    [groupMemberPIDs release];
    [key release]; [mostly release]; [mainProcess release];
    free(memberPIDs);
    [super dealloc];
}

- (const LAProcessFigures *)figures { return &figures; }
- (int)pid { return pid; }
- (int)ppid { return figures.ppid; }
- (unsigned int)uid { return uid; }
- (NSString *)user { return facts->user ?: @"—"; }
- (NSString *)name { return facts->name ?: @"(unknown)"; }
- (NSString *)commandLine {
    if (!facts->named) return @"—";
    return [facts->commandLine length] ? facts->commandLine : (facts->name ?: @"");
}
- (NSString *)appGroup { return [facts->appGroup length] ? facts->appGroup : [self name]; }
- (NSString *)cgroupUnit { return facts->cgroupUnit; }
- (char)stateChar { return figures.state; }
- (NSInteger)niceValue { return figures.nice; }
- (NSInteger)threads { return figures.threads; }
- (double)cpuPercent { return figures.cpuPercent; }
- (double)cpuCores { return figures.cores; }
- (double)cpuCorePercent { return figures.cpuPercent * figures.cores; }
- (double)cpuTimeSeconds { return figures.cpuTimeSeconds; }
- (unsigned long long)rssBytes { return figures.rssBytes; }
- (unsigned long long)vsizeBytes { return figures.vsizeBytes; }
- (BOOL)hasSwap { return figures.hasSwap; }
- (unsigned long long)swapBytes { return figures.swapBytes; }
- (double)memPercent { return figures.memPercent; }
- (unsigned long long)startTimeTicks { return startTimeTicks; }
- (BOOL)hasIORate { return figures.hasIORate; }
- (double)ioReadBytesPerSec { return figures.ioReadBytesPerSec; }
- (double)ioWriteBytesPerSec { return figures.ioWriteBytesPerSec; }
- (double)ioTotalBytesPerSec {
    return figures.hasIORate ? (figures.ioReadBytesPerSec + figures.ioWriteBytesPerSec) : 0.0;
}
- (BOOL)hasPower { return figures.hasPower; }
- (double)powerScore { return figures.powerScore; }
- (double)powerWatts { return figures.powerWatts; }
- (double)powerCPU { return figures.powerCPU; }
- (double)powerGPU { return figures.powerGPU; }
- (double)powerWakeup { return figures.powerWakeup; }
- (double)powerIO { return figures.powerIO; }
- (double)wakeupsPerSec { return figures.wakeupsPerSec; }
- (BOOL)hasGPUActivity { return figures.hasGPUActivity; }
- (double)gpuPercent { return figures.gpuPercent; }

+ (NSString *)formatPowerScore:(double)score watts:(double)watts available:(BOOL)available {
    if (!available || !isfinite(score) || score < 0.05) return @"—";
    if (isfinite(watts) && watts >= 0.0) {
        if (watts < LAPowerNoiseWatts) return @"<0.1 W";
        return [NSString stringWithFormat:@"~%.1f W", watts];
    }
    if (score >= 100.0) return [NSString stringWithFormat:@"%.0f", score];
    return [NSString stringWithFormat:@"%.1f", score];
}

- (NSString *)formattedPower {
    return [LAProcessEntry formatPowerScore:figures.powerScore watts:figures.powerWatts available:figures.hasPower];
}

- (NSString *)formattedPowerDetail {
    double powerScore = figures.powerScore, powerWatts = figures.powerWatts;
    if (!figures.hasPower || !isfinite(powerScore)) return @"—";
    if (powerScore < 0.05) return @"Idle";
    NSString *impact = powerScore >= 100.0
        ? [NSString stringWithFormat:@"Impact %.0f", powerScore]
        : [NSString stringWithFormat:@"Impact %.1f", powerScore];
    if (isfinite(powerWatts) && powerWatts >= 0.0) {
        NSString *wStr = powerWatts < LAPowerNoiseWatts ? @"<0.1 W" : [NSString stringWithFormat:@"~%.1f W", powerWatts];
        return [NSString stringWithFormat:@"%@ · %@", wStr, impact];
    }
    return impact;
}

- (NSString *)formattedPowerBreakdown {
    if (!figures.hasPower || !isfinite(figures.powerScore) || figures.powerScore < 0.05) return nil;
    const char *labels[] = {"CPU", "GPU", "Wakeups", "I/O"};
    double vals[] = {MAX(0.0, figures.powerCPU), MAX(0.0, figures.powerGPU), MAX(0.0, figures.powerWakeup),
        MAX(0.0, figures.powerIO)};
    double sum = vals[0] + vals[1] + vals[2] + vals[3];
    if (sum <= 0.0) return nil;
    NSMutableArray *parts = [NSMutableArray arrayWithCapacity:4];
    for (int i = 0; i < 4; i++) {
        double pct = (vals[i] / sum) * 100.0;
        if (pct >= 1.0) {
            [parts addObject:[NSString stringWithFormat:@"%s %.0f%%", labels[i], pct]];
        }
    }
    return [parts count] ? [parts componentsJoinedByString:@" · "] : nil;
}

+ (double)powerScoreForCPUPercent:(double)cpuPct
                            cores:(NSUInteger)cores
                       gpuPercent:(double)gpuPct
                    wakeupsPerSec:(double)wakeups
                    ioBytesPerSec:(double)ioBps
                           outCPU:(double *)outCPU
                           outGPU:(double *)outGPU
                        outWakeup:(double *)outWakeup
                            outIO:(double *)outIO {
    return powerScore(cpuPct,cores,gpuPct,wakeups,ioBps,outCPU,outGPU,outWakeup,outIO);
}

+ (double)parseDRMEngineSecondsFromFDInfo:(const char *)text
                                   driver:(NSString **)outDriver
                                 clientID:(NSString **)outClientID
                                   hasDRM:(BOOL *)outHasDRM {
    char driver[64], client[64];
    double seconds = 0;
    BOOL card = parseCardFile(text ?: "",driver,client,&seconds);
    if (outDriver) *outDriver = *driver ? [NSString stringWithUTF8String:driver] : nil;
    if (outClientID) *outClientID = *client ? [NSString stringWithUTF8String:client] : nil;
    if (outHasDRM) *outHasDRM = card;
    return seconds;
}

- (NSUInteger)treeDepth { return treeDepth; }
- (BOOL)treeLastChild { return treeLastChild; }
- (BOOL)isGroup { return groupMemberPIDs || memberPIDs; }
- (NSUInteger)groupMemberCount { return memberPIDs ? memberCount : [groupMemberPIDs count]; }
- (NSArray *)groupMemberPIDs {
    if (!memberPIDs) return groupMemberPIDs;
    NSMutableArray *list = [NSMutableArray arrayWithCapacity:memberCount];
    for (NSUInteger i=0; i<memberCount; i++) [list addObject:[NSNumber numberWithInt:memberPIDs[i]]];
    return list;
}
- (LARowKind)rowKind { return kind; }
- (BOOL)isNotResponding { return notResponding; }
- (NSString *)mostly { return mostly; }
- (BOOL)hasMemberPID:(int)member {
    for (NSUInteger i=0; i<memberCount; i++) if (memberPIDs[i] == member) return YES;
    return NO;
}
- (LAProcessEntry *)mainProcess { return [self isGroup] ? mainProcess : self; }

static LAProcessEntry *newEntry(LAProcessFacts *facts, const LAProcessFigures *figures, NSArray *members) {
    LAProcessEntry *entry = [[LAProcessEntry alloc] init];
    entry->pid = facts->pid;
    entry->uid = facts->uid;
    entry->startTimeTicks = facts->start;
    entry->facts = [facts retain];
    entry->figures = *figures;
    entry->groupMemberPIDs = [members copy];
    return entry;
}

static LAProcessFacts *factsOf(LAProcessEntry *entry) { return entry->facts; }
static void markRow(LAProcessEntry *entry, LARowKind kind, BOOL silent) {
    entry->kind = kind;
    entry->notResponding = silent;
}
// Takes the list of members over.
static void makeGroup(LAProcessEntry *entry, int *members, NSUInteger count, NSString *key, NSString *mostly,
                      LAProcessEntry *mainProcess) {
    entry->memberPIDs = members;
    entry->memberCount = count;
    entry->key = [key retain];
    entry->mostly = [mostly retain];
    entry->mainProcess = [mainProcess retain];
}

- (LAProcessEntry *)copyWithTreeDepth:(NSUInteger)depth lastChild:(BOOL)last {
    LAProcessEntry *copy = newEntry(facts,&figures,groupMemberPIDs);
    copy->kind = kind;
    copy->notResponding = notResponding;
    copy->treeDepth = depth;
    copy->treeLastChild = last;
    return copy;
}

- (NSString *)stateLabel {
    switch (figures.state) {
        case 'R': return @"Running";
        case 'S': return @"Sleeping";
        case 'D': return @"Disk Wait";
        case 'Z': return @"Zombie";
        case 'T': return @"Stopped";
        case 't': return @"Tracing";
        case 'I': return @"Idle";
        default: return [NSString stringWithFormat:@"State %c", isgraph((unsigned char)figures.state) ? figures.state : '?'];
    }
}

- (NSString *)formattedCPUTime {
    unsigned long long totalTenths = (unsigned long long)MIN(figures.cpuTimeSeconds * 10.0, 1e18);
    unsigned long long tenths = totalTenths % 10ULL;
    unsigned long long secs = (totalTenths / 10ULL) % 60ULL;
    unsigned long long mins = (totalTenths / 600ULL) % 60ULL;
    unsigned long long hrs = totalTenths / 36000ULL;
    if (hrs > 0) {
        return [NSString stringWithFormat:@"%lluh %02llum", hrs, mins];
    }
    return [NSString stringWithFormat:@"%02llu:%02llu.%llu", mins, secs, tenths];
}

@end

static NSString *const kMadeUp = @"These processes are a recording, so nothing was changed.";

@implementation LAProcessReview
- (id)initWithEntry:(LAProcessEntry *)process signal:(int)number error:(NSString **)error {
    if (!(self = [super init])) return nil;
    handle = -1;
    NSString *failure = [process signalRestriction];
    BOOL allowedSig = (number == SIGTERM || number == SIGKILL ||
                       number == SIGSTOP || number == SIGCONT);
    if (!process || !allowedSig) failure = @"Select a process first.";
    else if (LAMadeUpProcesses()) failure = kMadeUp;
    if (!failure && number == SIGSTOP && [process holdsSession])
        failure = @"Your desktop runs in this process. Suspending it would freeze the screen.";
    if (!failure) {
        handle = pidfd_open([process pid],0);
        if (handle < 0) failure = plainError(errno);
        else if (![process stillMatches]) failure = @"This process has already quit. Select another.";
    }
    if (failure) {
        if (error) *error = failure;
        [self release];
        return nil;
    }
    requested = number;
    entry = [process retain];
    return self;
}
- (NSString *)sendOnce {
    if (handle < 0) return @"Review the process again.";
    NSString *failure = [entry signalRestriction];
    if (!failure && ![entry stillMatches]) failure = @"This process has already quit. Select another.";
    if (!failure && pidfd_send_signal(handle,requested,NULL,0) != 0)
        failure = plainError(errno);
    close(handle);
    handle = -1;
    return failure;
}
+ (BOOL)mayChangeNice:(int)from to:(int)to {
    if (to >= from || geteuid() == 0) return YES;
    struct rlimit limit;
    // The limit counts from 1 for 19 to 40 for -20.
    return getrlimit(RLIMIT_NICE,&limit) == 0 &&
        (limit.rlim_cur == RLIM_INFINITY || 20 - to <= (long)limit.rlim_cur);
}
// Linux keeps a priority for each thread. A thread that starts later takes
// the one of the thread that starts it, so go round again until none is new.
static int niceEveryThread(pid_t pid, int niceValue) {
    char path[64];
    snprintf(path,sizeof(path),"/proc/%d/task",pid);
    int problem = 0;
    for (int pass = 0; pass < 4; pass++) {
        DIR *tasks = opendir(path);
        if (!tasks) return errno == ENOENT ? ESRCH : errno;
        BOOL changed = NO;
        struct dirent *item;
        problem = 0;
        while ((item = readdir(tasks))) {
            int thread = atoi(item->d_name);
            if (thread <= 0) continue;
            errno = 0;
            int now = getpriority(PRIO_PROCESS,(id_t)thread);
            if (errno || now == niceValue) continue;
            if (setpriority(PRIO_PROCESS,(id_t)thread,niceValue) == 0) changed = YES;
            else if (errno != ESRCH) problem = errno;
        }
        closedir(tasks);
        if (!changed || problem) break;
    }
    return problem;
}
+ (NSString *)setNice:(int)niceValue forEntry:(LAProcessEntry *)process {
    if (!process) return @"Select a process first.";
    if (LAMadeUpProcesses()) return kMadeUp;
    if (niceValue < -20 || niceValue > 19) return @"Priority must be between -20 and 19.";
    NSString *failure = [process signalRestriction];
    if (failure) return failure;
    int fd = pidfd_open([process pid], 0);
    if (fd < 0) {
        return plainError(errno);
    }
    if (![process stillMatches]) {
        failure = @"This process has already quit. Select another.";
    } else {
        int problem = niceEveryThread([process pid],niceValue);
        if (problem == EPERM || problem == EACCES)
            failure = @"Only an administrator can raise the priority of a process.";
        else if (problem) failure = plainError(problem);
    }
    close(fd);
    return failure;
}
- (void)dealloc {
    if (handle >= 0) close(handle);
    [entry release];
    [super dealloc];
}
@end

@implementation LAProcessDetail

- (id)initWithPID:(int)aPid
          exePath:(NSString *)aExe
          cwdPath:(NSString *)aCwd
          openFDs:(NSInteger)aFds
      ioReadBytes:(unsigned long long)aRead
     ioWriteBytes:(unsigned long long)aWrite
       hasIOStats:(BOOL)aHasIO
voluntarySwitches:(unsigned long long)aVol
nonVoluntarySwitches:(unsigned long long)aNonVol
      hasGPUStats:(BOOL)aHasGPU
        gpuDriver:(NSString *)aGpuDriver
     gpuVRAMBytes:(unsigned long long)aGpuVRAM
 gpuEngineSeconds:(double)aGpuEngineSecs {
    self = [super init];
    if (!self) return nil;
    pid = aPid;
    exePath = [aExe copy];
    cwdPath = [aCwd copy];
    openFDs = aFds;
    ioReadBytes = aRead;
    ioWriteBytes = aWrite;
    hasIOStats = aHasIO;
    voluntarySwitches = aVol;
    nonVoluntarySwitches = aNonVol;
    hasGPUStats = aHasGPU;
    gpuDriver = [aGpuDriver copy];
    gpuVRAMBytes = aGpuVRAM;
    gpuEngineSeconds = aGpuEngineSecs;
    return self;
}

- (void)dealloc {
    [exePath release];
    [cwdPath release];
    [gpuDriver release];
    [super dealloc];
}

- (int)pid { return pid; }
- (NSString *)exePath { return exePath; }
- (NSString *)cwdPath { return cwdPath; }
- (NSInteger)openFDs { return openFDs; }
- (unsigned long long)ioReadBytes { return ioReadBytes; }
- (unsigned long long)ioWriteBytes { return ioWriteBytes; }
- (BOOL)hasIOStats { return hasIOStats; }
- (unsigned long long)voluntarySwitches { return voluntarySwitches; }
- (unsigned long long)nonVoluntarySwitches { return nonVoluntarySwitches; }
- (BOOL)hasGPUStats { return hasGPUStats; }
- (NSString *)gpuDriver { return gpuDriver; }
- (unsigned long long)gpuVRAMBytes { return gpuVRAMBytes; }
- (double)gpuEngineSeconds { return gpuEngineSeconds; }

@end

// Sysfs attributes are short lines. Their reported file size need not match
// the data returned by read().
static NSString *attribute(NSString *device, NSString *key) {
    FILE *file = fopen([[device stringByAppendingPathComponent:key] fileSystemRepresentation],"r");
    if (!file) return nil;
    char line[512];
    NSString *value = fgets(line,sizeof(line),file) ? [NSString stringWithUTF8String:line] : nil;
    fclose(file);
    return [value stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
}

// Look up the PCI family once per device when Debian's optional pci.ids is
// installed. A device ID can cover several models, so keep the full name.
static NSString *gpuModel(NSString *device) {
    NSString *product = attribute(device,@"product_name");
    if ([product length]) return product;
    NSString *vendor = attribute(device,@"vendor"), *chip = attribute(device,@"device");
    if ([vendor length]!=6 || [chip length]!=6 ||
        ![vendor hasPrefix:@"0x"] || ![chip hasPrefix:@"0x"]) return nil;
    NSString *vendorID = [vendor substringFromIndex:2], *chipID = [chip substringFromIndex:2];
    FILE *file = fopen("/usr/share/misc/pci.ids","r");
    if (file) {
        BOOL match = NO;
        char line[512];
        while (fgets(line,sizeof(line),file)) {
            if (isxdigit((unsigned char)line[0])) {
                if (match) break;
                match = !strncasecmp(line,[vendorID UTF8String],4);
            } else if (match && line[0]=='\t' && !strncasecmp(line+1,[chipID UTF8String],4)) {
                product = [[NSString stringWithUTF8String:line+5]
                    stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
                break;
            }
        }
        fclose(file);
    }
    return [product length] ? product : [NSString stringWithFormat:@"PCI %@:%@",vendorID,chipID];
}

@interface LAGPU (Reading)
- (id)initAfter:(LAGPU *)old historyCount:(NSUInteger)count append:(BOOL)append;
@end

@implementation LAGPU
// The list of temperatures leaves out what a card shows itself, so that needs to know the cards as well.
+ (NSArray *)sampleCards:(NSArray *)previous needs:(LANeeds)needs historyCount:(NSUInteger)count append:(BOOL)append
    afterGap:(BOOL)gap {
    NSMutableArray *cards = [NSMutableArray array];
    if (!(needs & (LANeedGraphics|LANeedTemperatures))) {
        // Their charts go on with a gap.
        for (LAGPU *old in previous) {
            LAGPU *gpu = [[[LAGPU alloc] initAfter:old historyCount:count append:append] autorelease];
            gpu->model = [old->model retain];
            [cards addObject:gpu];
        }
        return cards;
    }
    LABeginReading();
    const char *made = getenv("LUMEN_ACTIVITY_SYS_ROOT");
    char root[PATH_MAX-600], device[PATH_MAX-300], path[PATH_MAX];
    snprintf(root,sizeof(root),"%s/class/drm",made ?: "");
    if (!made || !*made || !LAList(root)->count) snprintf(root,sizeof(root),"/sys/class/drm");
    LAFolder *entries = LAList(root);
    for (NSUInteger i=0; i<entries->count; i++) {
        const char *node = entries->names[i];
        if (strncmp(node,"card",4) || !node[4] || strspn(node+4,"0123456789") != strlen(node+4)) continue;
        snprintf(device,sizeof(device),"%s/%s/device",root,node);
#define FILE_OF(name) (snprintf(path,sizeof(path),"%s/%s",device,name),path)
        struct stat info;
        if (stat(device,&info)) continue;
        if (!LAThere(FILE_OF("gpu_busy_percent")) && !LAThere(FILE_OF("mem_info_vram_used"))) continue;

        // A newly attached device can reuse a card number. Only inherit
        // readings from the same kernel device, padding earlier slots with gaps.
        LAGPU *old = nil;
        for (LAGPU *candidate in previous)
            if (candidate->deviceInode == info.st_ino) { old = candidate; break; }
        LAGPU *gpu = [[[LAGPU alloc] init] autorelease];
        gpu->deviceInode = info.st_ino;
        NSString *title = [NSString stringWithFormat:@"GPU %s",node+4];
        gpu->name = [old && [old->name isEqual:title] ? old->name : title retain];
        gpu->model = [(old ? old->model : gpuModel([NSString stringWithUTF8String:device])) retain];

        // Reading a busy counter can wake a runtime-suspended discrete GPU.
        BOOL wanted = (needs & LANeedGraphics) != 0;
        const char *state = wanted ? LARead(FILE_OF("power/runtime_status"),LAEveryReading,0)->line ?: "" : "";
        gpu->suspended = !strcmp(state,"suspended") || !strcmp(state,"suspending");
        if (wanted && !gpu->suspended && strcmp(state,"resuming")) {
            unsigned long long busy;
            if (LACounter(LARead(FILE_OF("gpu_busy_percent"),LAEveryReading,0),&busy) && busy <= 100)
                gpu->utilization = busy;
            if (LACounter(LARead(FILE_OF("mem_info_vram_total"),LAEveryReading,0),&gpu->vramTotal) && gpu->vramTotal &&
                LACounter(LARead(FILE_OF("mem_info_vram_used"),LAEveryReading,0),&gpu->vramUsed) &&
                gpu->vramUsed <= gpu->vramTotal) gpu->vramPercent = 100.0*gpu->vramUsed/gpu->vramTotal;
            LACardReadings now;
            LAReadCard(device,&now);
            gpu->tempEdgeCelsius = now.edge;
            gpu->tempHotspotCelsius = now.hotspot;
            gpu->tempMemCelsius = now.memory;
            gpu->fanRPM = now.fan;
            gpu->powerWatts = now.watts;
            gpu->coreClockMHz = now.coreClock;
            gpu->memClockMHz = now.memoryClock;
        }
#undef FILE_OF
        double values[] = { gpu->utilization, gpu->vramPercent, [gpu primaryTempCelsius] };
        for (int v=0; gap && v<3; v++) values[v] = NAN;
        gpu->history = LAExtend(old ? old->history : (LATrack){0},3,count,append,values);
        [cards addObject:gpu];
    }
    LAEndReading();
    return cards;
}
- (id)init {
    if (!(self = [super init])) return nil;
    utilization = vramPercent = tempEdgeCelsius = tempHotspotCelsius = tempMemCelsius = NAN;
    fanRPM = powerWatts = coreClockMHz = memClockMHz = NAN;
    return self;
}
- (id)initAfter:(LAGPU *)old historyCount:(NSUInteger)count append:(BOOL)append {
    if (!(self = [self init])) return nil;
    name = [old->name retain];
    deviceInode = old->deviceInode;
    history = LAExtend(old->history,3,count,append,(double[]){ NAN, NAN, NAN });
    return self;
}
- (void)dealloc { [name release]; [model release]; [history.held release]; [super dealloc]; }
- (NSString *)name { return name; }
- (NSString *)model { return model; }
- (unsigned long long)deviceInode { return deviceInode; }
- (BOOL)suspended { return suspended; }
- (double)utilization { return utilization; }
- (double)vramPercent { return vramPercent; }
- (unsigned long long)vramUsed { return vramUsed; }
- (unsigned long long)vramTotal { return vramTotal; }
- (double)tempEdgeCelsius { return tempEdgeCelsius; }
- (double)tempHotspotCelsius { return tempHotspotCelsius; }
- (double)tempMemCelsius { return tempMemCelsius; }
- (double)primaryTempCelsius {
    if (isfinite(tempEdgeCelsius)) return tempEdgeCelsius;
    if (isfinite(tempHotspotCelsius)) return tempHotspotCelsius;
    if (isfinite(tempMemCelsius)) return tempMemCelsius;
    return NAN;
}
- (double)fanRPM { return fanRPM; }
- (double)powerWatts { return powerWatts; }
- (double)coreClockMHz { return coreClockMHz; }
- (double)memClockMHz { return memClockMHz; }
- (const double *)historyUtilization { return LAColumn(history,0); }
- (const double *)historyVRAM { return LAColumn(history,1); }
- (const double *)historyTemp { return LAColumn(history,2); }
@end

static void giveRoomBack(void);
@interface LAProcSampler (Reading)
- (void)sampleNow:(LAProcSampler *)previous afterGap:(BOOL)gap;
@end

@implementation LAProcSampler
- (BOOL)available { return available; }

+ (NSString *)formatBytes:(unsigned long long)bytes {
    double v = (double)bytes;
    if (v >= 1024.0 * 1024.0 * 1024.0) {
        return [NSString stringWithFormat:@"%.2f GiB", v / (1024.0 * 1024.0 * 1024.0)];
    }
    if (v >= 1024.0 * 1024.0) {
        return [NSString stringWithFormat:@"%.1f MiB", v / (1024.0 * 1024.0)];
    }
    if (v >= 1024.0) {
        return [NSString stringWithFormat:@"%.0f KiB", v / 1024.0];
    }
    return [NSString stringWithFormat:@"%llu B", bytes];
}

+ (NSString *)formatUptime:(double)seconds {
    unsigned long long s = (unsigned long long)(seconds > 0 ? MIN(seconds, 1e18) : 0);
    unsigned long long days = s / 86400ULL;
    unsigned long long hrs = (s % 86400ULL) / 3600ULL;
    unsigned long long mins = (s % 3600ULL) / 60ULL;
    unsigned long long rem = s % 60ULL;
    if (days > 0) {
        return [NSString stringWithFormat:@"%llud %lluh %llum", days, hrs, mins];
    }
    if (hrs > 0) {
        return [NSString stringWithFormat:@"%lluh %02llum %02llus", hrs, mins, rem];
    }
    return [NSString stringWithFormat:@"%llum %02llus", mins, rem];
}

- (void)readStaticSystemInfo {
    struct utsname uts;
    if (uname(&uts) == 0) {
        kernelRelease = [[NSString stringWithFormat:@"%s %s", uts.sysname, uts.release] copy];
        hostname = [[NSString stringWithUTF8String:uts.nodename] copy];
    } else {
        kernelRelease = [@"Linux" copy];
        hostname = [@"localhost" copy];
    }

    FILE *f = LAOpenSystemFile("cpuinfo");
    if (f) {
        char line[512];
        while (fgets(line, sizeof(line), f)) {
            if (strncmp(line, "model name", 10) == 0 || strncmp(line, "Hardware", 8) == 0) {
                char *colon = strchr(line, ':');
                if (colon) {
                    colon++;
                    while (*colon == ' ' || *colon == '\t') colon++;
                    size_t len = strlen(colon);
                    while (len > 0 && (colon[len - 1] == '\n' || colon[len - 1] == '\r' || colon[len - 1] == ' ')) {
                        colon[--len] = '\0';
                    }
                    if (len > 0) {
                        cpuModel = [[NSString stringWithUTF8String:colon] copy];
                        break;
                    }
                }
            }
        }
        fclose(f);
    }
    if (![cpuModel length]) {
        cpuModel = [@"Linux Processor" copy];
    }
}

- (id)init { return [self initWithPrevious:nil]; }
- (id)initWithPrevious:(LAProcSampler *)previous {
    return [self initWithPrevious:previous needs:LANeedEverything afterGap:NO];
}

- (id)initWithPrevious:(LAProcSampler *)previous needs:(LANeeds)wanted afterGap:(BOOL)gap {
    self = [super init];
    if (!self) return nil;
    LABeginReading();
    // A new series trusts nothing that was read for an earlier one.
    if (!previous || !processRoot || strcmp(processRoot,LAProcessRoot())) {
        LAForgetFiles();
        forgetProcesses();
        processRoot = strdup(LAProcessRoot());
    }
    needs = wanted;
    clockTicksPerSec = sysconf(_SC_CLK_TCK);
    if (clockTicksPerSec <= 0) clockTicksPerSec = 100;
    pageSizeBytes = sysconf(_SC_PAGESIZE);
    if (pageSizeBytes <= 0) pageSizeBytes = 4096;
    currentUid = (unsigned int)getuid();
    if (LAMadeUpProcesses()) {
        double tick = LAReadingNumber("tick",0), page = LAReadingNumber("page",0);
        if (tick >= 1 && tick <= 1e6) clockTicksPerSec = (long)tick;
        if (page >= 1 && page <= 1 << 30) pageSizeBytes = (long)page;
    }
    cpuIdlePercent = 100.0;
    if (previous) {
        cpuModel = [previous->cpuModel retain];
        kernelRelease = [previous->kernelRelease retain];
        hostname = [previous->hostname retain];
        sampleCount = previous->sampleCount;
        historyCount = previous->historyCount;
    } else [self readStaticSystemInfo];
    [self sampleNow:previous afterGap:gap && previous];
    LAEndReading();
    return self;
}

+ (LAProcSampler *)sampleOfEverythingAfter:(LAProcSampler *)previous span:(double)span afterGap:(BOOL)gap {
    LAProcSampler *first = [[LAProcSampler alloc] initWithPrevious:previous needs:LANeedEverything afterGap:gap];
    usleep((useconds_t)(span*1e6));
    LAProcSampler *second = [[LAProcSampler alloc] initWithPrevious:first needs:LANeedEverything afterGap:NO];
    [first release];
    return [second autorelease];
}

+ (void)stopReading {
    LABeginReading();
    LAForgetFiles();
    forgetProcesses();
    giveRoomBack();
    LAEndReading();
}
+ (NSUInteger)filesKeptOpen {
    LABeginReading();
    NSUInteger count = LAKeptFiles();
    LAEndReading();
    return count;
}

- (void)dealloc {
    free(cores);
    free(records);
    [pages release];
    [history.held release];
    [cpuModel release];
    [kernelRelease release];
    [hostname release];
    [gpus release];
    [telemetry release];
    [super dealloc];
}

static LAText *systemFile(const char *name) {
    char path[PATH_MAX];
    snprintf(path,sizeof(path),"%s/%s",LAProcessRoot(),name);
    return LARead(path,LAEveryReading,LAWhole);
}

static unsigned long long since(unsigned long long now, unsigned long long then) {
    return now > then ? now-then : 0;
}

// Ticks the whole computer spent since `before`, 0 when that is not known.
- (unsigned long long)sampleCPU:(LAProcSampler *)before {
    LAText *file = systemFile("stat");
    if (file->length < 0) return 0;
    LACpuTicks total = {0};
    BOOL gotTotal = NO;
    NSUInteger seen = 0, room = before ? before->coreCount : 0;
    if (room) {
        cores = malloc(room*sizeof(LACore));
        for (NSUInteger i=0; i<room; i++) cores[i] = (LACore){ before->cores[i].ticks, 0 };
    }
    for (const char *line = file->text; line && !strncmp(line,"cpu",3); ) {
        LACpuTicks ticks;
        if (line[3] == ' ') gotTotal = parseCpuLine(line,&total);
        else if (isdigit((unsigned char)line[3])) {
            unsigned long index = strtoul(line+3,NULL,10);
            if (index < 512 && parseCpuLine(line,&ticks)) {
                if (index >= room) {
                    NSUInteger more = MAX(index+1,room*2);
                    cores = realloc(cores,more*sizeof(LACore));
                    memset(cores+room,0,(more-room)*sizeof(LACore));
                    room = more;
                }
                if (before && index < before->coreCount) {
                    LACpuTicks *old = &before->cores[index].ticks;
                    unsigned long long spent = since(sumCpuTicks(&ticks),sumCpuTicks(old));
                    unsigned long long idle = since(ticks.idle+ticks.iowait,old->idle+old->iowait);
                    if (spent) cores[index].percent = MIN(100.0,spent > idle ? (double)(spent-idle)*100.0/(double)spent : 0.0);
                }
                cores[index].ticks = ticks;
                seen = MAX(seen,index+1);
            }
        }
        line = strchr(line,'\n');
        if (line) line++;
    }
    coreCount = seen ?: before ? before->coreCount : 0;
    if (!gotTotal) {
        if (before) totalTicks = before->totalTicks;
        return 0;
    }
    available = YES;
    totalTicks = total;
    if (!before) return 0;
    const LACpuTicks *old = &before->totalTicks;
    unsigned long long spent = since(sumCpuTicks(&total),sumCpuTicks(old));
    if (!spent) return 0;
    unsigned long long user = since(total.user+total.nice,old->user+old->nice);
    unsigned long long kernel = since(total.system+total.irq+total.softirq+total.steal,
        old->system+old->irq+old->softirq+old->steal);
    unsigned long long waiting = since(total.iowait,old->iowait);
    cpuUserPercent = MIN(100.0,(double)user*100.0/(double)spent);
    cpuSystemPercent = MIN(100.0,(double)kernel*100.0/(double)spent);
    cpuIOWaitPercent = MIN(100.0,(double)waiting*100.0/(double)spent);
    cpuTotalPercent = MIN(100.0,cpuUserPercent+cpuSystemPercent+cpuIOWaitPercent);
    cpuIdlePercent = MAX(0.0,100.0-cpuTotalPercent);
    return spent;
}

// The bytes on the line of meminfo that starts with `name`, 0 without one.
static unsigned long long memoryLine(const char *text, const char *name) {
    unsigned long long kib = 0;
    if (!strncmp(text,name+1,strlen(name+1))) kib = strtoull(text+strlen(name+1),NULL,10);
    else numberIn(text,name,&kib);
    return kib*1024ULL;
}
- (void)sampleMemory {
    LAText *file = systemFile("meminfo");
    if (file->length < 0) return;
    const char *text = file->text;
    memTotalBytes = memoryLine(text,"\nMemTotal:");
    memFreeBytes = memoryLine(text,"\nMemFree:");
    memBuffersBytes = memoryLine(text,"\nBuffers:");
    memCachedBytes = memoryLine(text,"\nCached:");
    memReclaimableBytes = memoryLine(text,"\nSReclaimable:");
    memSharedBytes = memoryLine(text,"\nShmem:");
    memAvailableBytes = strstr(text,"MemAvailable:") ? memoryLine(text,"\nMemAvailable:")
        : memFreeBytes+memBuffersBytes+memCachedBytes+memReclaimableBytes;
    memUsedBytes = since(memTotalBytes,memAvailableBytes);
    swapTotalBytes = memoryLine(text,"\nSwapTotal:");
    swapUsedBytes = since(swapTotalBytes,memoryLine(text,"\nSwapFree:"));
    memUsedPercent = memTotalBytes ? (double)memUsedBytes*100.0/(double)memTotalBytes : 0.0;
    swapUsedPercent = swapTotalBytes ? (double)swapUsedBytes*100.0/(double)swapTotalBytes : 0.0;
}

- (void)sampleLoadAndUptime {
    // These read words like "inf" and "nan" too.
    LAText *file = systemFile("loadavg");
    if (file->length > 0 && (sscanf(file->text,"%lf %lf %lf",&load1,&load5,&load15) != 3 ||
        !(load1 >= 0 && load1 < 1e9 && load5 >= 0 && load5 < 1e9 && load15 >= 0 && load15 < 1e9))) load1 = load5 = load15 = 0.0;
    file = systemFile("uptime");
    if (file->length > 0 && (sscanf(file->text,"%lf",&uptimeSeconds) != 1 ||
        !(uptimeSeconds >= 0 && uptimeSeconds < 1e12))) uptimeSeconds = 0.0;
}

// Room for the processes of one reading, which the next uses again.
static char *entries;
static int *pids;
static LARecord *drafts;
static LAProcess **looked;
static LACardClaim *claims;
static NSUInteger pidRoom, draftRoom, claimRoom;
static void giveRoomBack(void) {
    free(entries); free(pids); free(drafts); free(looked); free(claims);
    entries = NULL; pids = NULL; drafts = NULL; looked = NULL; claims = NULL;
    pidRoom = draftRoom = claimRoom = 0;
}

// The numbers in the process folder, in the order it lists them. That order decides which name a group shows.
static void listProcesses(NSUInteger *count) {
    enum { EntryRoom = 16384 };
    if (!entries) entries = malloc(EntryRoom);
    *count = 0;
    for (int tries = 0; tries < 2 && !*count; tries++) {
        if (processList < 0) {
            processList = LAOpenFile(processRoot,O_DIRECTORY);
            processListKept = processList >= 0 && LAMayKeep(LAFolderFile);
        } else if (lseek(processList,0,SEEK_SET) < 0) break;
        long got;
        while (processList >= 0 && (got = syscall(SYS_getdents64,processList,entries,EntryRoom)) > 0)
            for (long at = 0; at < got; ) {
                struct dirent64 *entry = (struct dirent64 *)(entries+at);
                at += entry->d_reclen;
                const char *name = entry->d_name;
                int pid = 0;
                // A process has one name: "7" and not "07". Linux gives numbers up to 4194304.
                if (*name == '0') continue;
                while (*name >= '0' && *name <= '9' && pid < 100000000) pid = pid*10+(*name++-'0');
                if (*name || pid <= 0) continue;
                if (*count == pidRoom) pids = realloc(pids,(pidRoom = MAX((NSUInteger)512,pidRoom*2))*sizeof(int));
                pids[(*count)++] = pid;
            }
        if (*count && processListKept) break;
        // The folder was replaced, or no file may stay open.
        if (processList >= 0) close(processList);
        if (processListKept) LAGiveBack(LAFolderFile);
        processList = -1;
        processListKept = NO;
    }
}

static const LARecord *recordOf(LAProcSampler *sample, int pid, unsigned long long start) {
    for (NSUInteger i=0; sample && i<sample->totalProcesses; i++) {
        const LARecord *record = sample->records[i];
        if (record->facts->pid == pid && record->facts->start == start) return record;
    }
    return NULL;
}

// Credits each client of a graphics card to one of the processes that have it open: the one that started
// first, or the lower number. A child that inherits the file does not count the work again.
static void creditCards(LACardClaim *claims, NSUInteger count, LARecord *drafts, LAProcess *const *looked) {
    for (NSUInteger i=0; i<count; i++) {
        LAProcess *mine = looked[claims[i].process];
        BOOL owns = YES;
        for (NSUInteger j=0; owns && j<count; j++) {
            if (j == i || strcmp(claims[i].client->key,claims[j].client->key)) continue;
            LAProcess *other = looked[claims[j].process];
            if (other == mine) owns = i < j;
            else owns = mine->start < other->start || (mine->start == other->start && mine->pid < other->pid);
        }
        if (!owns) continue;
        LARecord *record = &drafts[claims[i].process];
        record->has |= LAHasGPU;
        record->gpuSeconds += claims[i].client->seconds;
    }
    for (NSUInteger i=0; i<count; i++) {
        LARecord *record = &drafts[claims[i].process];
        const LARecord *before = looked[claims[i].process]->before;
        if (!(record->has & LAHasGPU) || !before || !(before->has & LAHasGPU)) continue;
        record->has |= LAHasGPURate;
        record->gpuSince = record->gpuSeconds >= before->gpuSeconds ? record->gpuSeconds-before->gpuSeconds : 0.0;
    }
}

- (void)sampleProcesses:(LAProcSampler *)before {
    if (!(needs & LANeedProcesses)) {
        LACloseProcessFiles();
        return;
    }
    swapInUse = swapUsedBytes > 0;
    for (int i=0; i<ProcessBuckets; i++)
        for (LAProcess *process = processTable[i]; process; process = process->next) process->before = NULL;
    for (NSUInteger i=0; before && i<before->totalProcesses; i++) {
        const LARecord *record = before->records[i];
        LAProcess *process = findProcess(record->facts->pid) ?: addProcess(record->facts->pid,record->facts->start);
        if (process->start != record->facts->start) continue;
        process->before = record;
        if (!process->facts) process->facts = [record->facts retain];
    }

    NSUInteger listed = 0, count = 0, claimed = 0;
    unsigned reading = LAThisReading();
    listProcesses(&listed);
    if (listed > draftRoom) {
        draftRoom = listed+listed/4;
        drafts = realloc(drafts,draftRoom*sizeof(LARecord));
        looked = realloc(looked,draftRoom*sizeof(LAProcess *));
    }
    for (NSUInteger i=0; i<listed; i++) {
        char text[2048];
        int pid = pids[i], opened;
        LAProcess *process = findProcess(pid);
        LAStat stat;
        if (readStat(process,pid,text,sizeof(text),&opened) <= 0) continue;
        if (!parseStat(text,pageSizeBytes,&stat)) {
            if (opened >= 0) { close(opened); LAGiveBack(LAProcessFile); }
            if (process) process->seen = reading;
            continue;
        }
        if (!process) process = addProcess(pid,stat.start);
        else if (process->start != stat.start) {
            // The snapshot before knows the number once. To look for it again takes long where many are new.
            BOOL known = process->before != NULL;
            becomeAnother(process,stat.start);
            if (!known) process->before = recordOf(before,pid,stat.start);
        }
        if (opened >= 0) process->file = opened;
        process->seen = reading;

        LARecord *draft = &drafts[count];
        memset(draft,0,sizeof(*draft));
        lookAt(process,&stat,needs,sampleCount,currentUid,draft);
        if (stat.state == 'R') runningProcesses++;
        else if (stat.state == 'S' || stat.state == 'I') sleepingProcesses++;
        if (stat.threads > 0) totalThreads += (NSUInteger)stat.threads;
        for (int c=0; needs & LANeedActivity && c<process->clientCount; c++) {
            if (claimed == claimRoom) claims = realloc(claims,(claimRoom = claimRoom*2 ?: 64)*sizeof(*claims));
            claims[claimed++] = (LACardClaim){ &process->clients[c], count };
        }
        looked[count++] = process;
    }
    creditCards(claims,claimed,drafts,looked);

    // What stayed the same is not written again. Every so often all of it is, so old pages can go.
    BOOL shared = before && before->pages && before->pages->snapshots < SnapshotsToPages;
    pages = shared ? [before->pages retain] : [[LAPages alloc] init];
    pages->snapshots++;
    records = malloc(MAX(count,(NSUInteger)1)*sizeof(LARecord *));
    for (NSUInteger i=0; i<count; i++) {
        const LARecord *old = shared ? looked[i]->before : NULL;
        records[i] = old && !memcmp(old,&drafts[i],sizeof(LARecord)) ? old : keepRecord(pages,&drafts[i],count);
    }
    totalProcesses = count;
    forgetEnded(reading);
}

// The one place that works out what is shown of a process.
static void figuresOf(LAProcSampler *s, const LARecord *r, LAProcessFigures *f) {
    memset(f,0,sizeof(*f));
    double dt = s->sinceBefore;
    BOOL timed = dt > 0.01;
    f->ppid = r->ppid;
    f->state = r->state;
    f->nice = r->nice;
    f->threads = r->threads;
    f->rssBytes = r->rss;
    f->vsizeBytes = r->vsize;
    f->hasSwap = r->has & LAHasActivity;
    f->swapBytes = r->swap;
    f->cpuTimeSeconds = (double)r->cpuTicks / (double)s->clockTicksPerSec;
    // Of the whole computer, so that the processes add up to its figure.
    if (s->ticksSpent) f->cpuPercent = MIN(100.0, (double)r->cpuSpent * 100.0 / (double)s->ticksSpent);
    // Linux counts a page each time a process maps it, so that may add up to more than there is.
    if (s->memTotalBytes) f->memPercent = MIN(100.0, (double)r->rss * 100.0 / (double)s->memTotalBytes);
    f->cores = MAX((NSUInteger)1,s->coreCount);
    f->powerWatts = NAN;
    if (!timed) return;
    if (r->has & LAHasIORate) {
        f->hasIORate = YES;
        f->ioReadBytesPerSec = (double)r->readSince / dt;
        f->ioWriteBytesPerSec = (double)r->writtenSince / dt;
    }
    f->wakeupsPerSec = (double)r->switchesSince / dt;
    if (r->has & LAHasGPURate) {
        f->hasGPUActivity = YES;
        f->gpuPercent = MIN(400.0, MAX(0.0, (r->gpuSince / dt) * 100.0));
    }
    if (!(r->has & LAHasPower)) return;
    f->hasPower = YES;
    f->powerScore = powerScore(f->cpuPercent,s->coreCount,f->gpuPercent,f->wakeupsPerSec,
        f->ioReadBytesPerSec+f->ioWriteBytesPerSec,&f->powerCPU,&f->powerGPU,&f->powerWakeup,&f->powerIO);
    if (s->powerShared > 0)
        f->powerWatts = f->powerScore > 0.0 ? s->batteryWatts * (f->powerScore / s->powerShared) : 0.0;
}

// What the battery gives is shared out by power score. The part for the screen and an idle computer keeps
// one nearly idle process from claiming all of it.
- (void)shareBattery:(LAPowerStatus *)power {
    static const double idleScore = 25.0;
    batteryWatts = [power batteryPowerWatts];
    if (![power hasBattery] || !isfinite(batteryWatts) || batteryWatts <= 0.05 || ![power batteryStatus] ||
        [[power batteryStatus] caseInsensitiveCompare:@"Discharging"] != NSOrderedSame) return;
    double total = 0;
    for (NSUInteger i=0; i<totalProcesses; i++) {
        LAProcessFigures figures;
        figuresOf(self,records[i],&figures);
        if (figures.hasPower && isfinite(figures.powerScore) && figures.powerScore > 0.0) total += figures.powerScore;
    }
    powerShared = total+idleScore;
}

- (void)sampleNow:(LAProcSampler *)previous afterGap:(BOOL)gap {
    // After a gap nothing is measured against what came before it.
    LAProcSampler *before = gap ? nil : previous;
    double now = LAReadingClock();
    sinceBefore = before && before->sampleTimestamp > 0.0 ? now-before->sampleTimestamp : 0.0;
    sampleTimestamp = now;
    sampleWallTime = LAMadeUpProcesses() ? LAReadingNumber("wall",0)
        : [[NSDate date] timeIntervalSince1970];

    ticksSpent = [self sampleCPU:before];
    [self sampleMemory];
    [self sampleLoadAndUptime];
    [self sampleProcesses:before];
    available = available && memTotalBytes && (totalProcesses || !(needs & LANeedProcesses));

    BOOL append = ticksSpent || (gap && historyCount);
    gpus = [[LAGPU sampleCards:previous ? previous->gpus : nil needs:needs
        historyCount:historyCount append:append afterGap:gap] retain];
    telemetry = [[LASystemTelemetry sampleWithPrevious:[previous telemetry] cards:gpus needs:needs
        historyCount:historyCount append:append afterGap:gap] retain];
    [self shareBattery:[telemetry battery]];

    // The charts: these six, then each processor.
    double values[6+512] = { cpuUserPercent, cpuSystemPercent, cpuIOWaitPercent, cpuTotalPercent,
        memUsedPercent, swapUsedPercent };
    for (NSUInteger i=0; i<coreCount; i++) values[6+i] = cores[i].percent;
    for (NSUInteger i=0; gap && i<6+coreCount; i++) values[i] = NAN;
    history = LAExtend(previous ? previous->history : (LATrack){0},6+coreCount,historyCount,append,values);
    if (append && historyCount < LA_HISTORY_MAX) historyCount++;
    sampleCount++;
}

static BOOL parseDRMBytes(const char *s, unsigned long long *outBytes) {
    while (*s && isspace((unsigned char)*s)) s++;
    if (!*s) return NO;
    char *end = NULL;
    errno = 0;
    double val = strtod(s, &end);
    if (errno || end == s || !isfinite(val) || val < 0.0) return NO;
    while (*end && isspace((unsigned char)*end)) end++;
    double mult = 1.0;
    if (strncasecmp(end, "TiB", 3) == 0 || strncasecmp(end, "TB", 2) == 0 || *end == 'T' || *end == 't') {
        mult = 1024.0 * 1024.0 * 1024.0 * 1024.0;
    } else if (strncasecmp(end, "GiB", 3) == 0 || strncasecmp(end, "GB", 2) == 0 || *end == 'G' || *end == 'g') {
        mult = 1024.0 * 1024.0 * 1024.0;
    } else if (strncasecmp(end, "MiB", 3) == 0 || strncasecmp(end, "MB", 2) == 0 || *end == 'M' || *end == 'm') {
        mult = 1024.0 * 1024.0;
    } else if (strncasecmp(end, "KiB", 3) == 0 || strncasecmp(end, "KB", 2) == 0 || *end == 'K' || *end == 'k') {
        mult = 1024.0;
    }
    if (val * mult >= 0x1p63) return NO;
    if (outBytes) *outBytes = (unsigned long long)llround(val * mult);
    return YES;
}

// Where the program has no file to spare, these take back one that was kept open.
static FILE *openText(const char *path) {
    int fd = LAOpenFile(path,0);
    return fd < 0 ? NULL : fdopen(fd,"r");
}
static DIR *openFolder(const char *path) {
    int fd = LAOpenFile(path,O_DIRECTORY);
    return fd < 0 ? NULL : fdopendir(fd);
}

- (LAProcessDetail *)inspectDetailForPID:(int)pid {
    if (pid <= 0) return nil;
    char path[PATH_MAX];
    char linkBuf[PATH_MAX];
    const char *root = LAProcessRoot();

    NSString *exePath = nil;
    snprintf(path, sizeof(path), "%s/%d/exe", root, pid);
    ssize_t elen = readlink(path, linkBuf, sizeof(linkBuf) - 1);
    if (elen > 0) {
        linkBuf[elen] = '\0';
        exePath = readableText(linkBuf,(size_t)elen,NO);
    }

    NSString *cwdPath = nil;
    snprintf(path, sizeof(path), "%s/%d/cwd", root, pid);
    ssize_t clen = readlink(path, linkBuf, sizeof(linkBuf) - 1);
    if (clen > 0) {
        linkBuf[clen] = '\0';
        cwdPath = readableText(linkBuf,(size_t)clen,NO);
    }

    NSInteger fdCount = -1;
    snprintf(path, sizeof(path), "%s/%d/fd", root, pid);
    DIR *fdd = openFolder(path);
    if (fdd) {
        fdCount = 0;
        struct dirent *de;
        while ((de = readdir(fdd)) != NULL) {
            if (de->d_name[0] != '.') fdCount++;
        }
        closedir(fdd);
    }

    BOOL hasIO = NO;
    unsigned long long rBytes = 0, wBytes = 0;
    snprintf(path, sizeof(path), "%s/%d/io", root, pid);
    FILE *iof = openText(path);
    if (iof) {
        char line[256];
        while (fgets(line, sizeof(line), iof)) {
            if (sscanf(line, "read_bytes: %llu", &rBytes) == 1) hasIO = YES;
            else if (sscanf(line, "write_bytes: %llu", &wBytes) == 1) hasIO = YES;
        }
        fclose(iof);
    }

    unsigned long long vol = 0, nonvol = 0;
    snprintf(path, sizeof(path), "%s/%d/status", root, pid);
    FILE *stf = openText(path);
    if (stf) {
        char line[256];
        while (fgets(line, sizeof(line), stf)) {
            sscanf(line, "voluntary_ctxt_switches: %llu", &vol);
            sscanf(line, "nonvoluntary_ctxt_switches: %llu", &nonvol);
        }
        fclose(stf);
    }

    BOOL hasGPU = NO;
    NSString *gpuDriver = nil;
    unsigned long long gpuVRAM = 0;
    double gpuEngineSecs = 0.0;

    snprintf(path, sizeof(path), "%s/%d/fdinfo", root, pid);
    DIR *fdi = openFolder(path);
    if (fdi) {
        NSMutableSet *seenClients = [NSMutableSet set];
        struct dirent *de;
        NSUInteger scanned = 0;
        while (scanned < 512 && (de = readdir(fdi)) != NULL) {
            if (de->d_name[0] == '.') continue;
            scanned++;
            char fdPath[PATH_MAX];
            snprintf(fdPath, sizeof(fdPath), "%s/%d/fdinfo/%s", root, pid, de->d_name);
            FILE *ff = openText(fdPath);
            if (!ff) continue;

            NSString *fdDriver = nil;
            NSString *clientId = nil;
            unsigned long long fdVRAM = 0;
            double fdEngine = 0.0;
            BOOL fdHasDRM = NO;
            char fline[256];
            while (fgets(fline, sizeof(fline), ff)) {
                if (strncmp(fline, "drm-driver:", 11) == 0) {
                    fdDriver = trimmedFieldValue(fline + 11);
                    if (fdDriver) fdHasDRM = YES;
                } else if (strncmp(fline, "drm-client-id:", 14) == 0) {
                    clientId = trimmedFieldValue(fline + 14);
                } else if (strncmp(fline, "drm-memory-vram:", 16) == 0) {
                    unsigned long long b = 0;
                    if (parseDRMBytes(fline + 16, &b)) {
                        fdVRAM += b;
                        fdHasDRM = YES;
                    }
                } else if (strncmp(fline, "drm-engine-", 11) == 0 &&
                           strncmp(fline + 11, "capacity-", 9) != 0) {
                    const char *colon = strchr(fline + 11, ':');
                    double sec = 0.0;
                    if (colon && parseDRMEngineSeconds(colon + 1, &sec)) {
                        fdEngine += sec;
                        fdHasDRM = YES;
                    }
                }
            }
            fclose(ff);

            if (!fdHasDRM) continue;
            if ([clientId length]) {
                NSString *clientKey = [NSString stringWithFormat:@"%@:%@", fdDriver ?: @"", clientId];
                if ([seenClients containsObject:clientKey]) continue;
                [seenClients addObject:clientKey];
            }
            hasGPU = YES;
            if (!gpuDriver && fdDriver) gpuDriver = fdDriver;
            gpuVRAM += fdVRAM;
            gpuEngineSecs += fdEngine;
        }
        closedir(fdi);
    }

    return [[[LAProcessDetail alloc]
        initWithPID:pid
            exePath:exePath
            cwdPath:cwdPath
            openFDs:fdCount
        ioReadBytes:rBytes
       ioWriteBytes:wBytes
         hasIOStats:hasIO
  voluntarySwitches:vol
nonVoluntarySwitches:nonvol
        hasGPUStats:hasGPU
          gpuDriver:gpuDriver
       gpuVRAMBytes:gpuVRAM
   gpuEngineSeconds:gpuEngineSecs] autorelease];
}

// Accessors
- (NSUInteger)sampleCount { return sampleCount; }
- (double)sampleWallTime { return sampleWallTime; }
- (NSUInteger)coreCount { return coreCount; }
- (unsigned int)currentUid { return currentUid; }
- (NSString *)cpuModel { return cpuModel; }
- (NSString *)kernelRelease { return kernelRelease; }
- (NSString *)hostname { return hostname; }

- (double)cpuTotalPercent { return cpuTotalPercent; }
- (double)cpuUserPercent { return cpuUserPercent; }
- (double)cpuSystemPercent { return cpuSystemPercent; }
- (double)cpuIOWaitPercent { return cpuIOWaitPercent; }
- (double)cpuIdlePercent { return cpuIdlePercent; }
- (double)corePercentAtIndex:(NSUInteger)index {
    return index < coreCount ? cores[index].percent : 0.0;
}
- (const double *)historyForCoreAtIndex:(NSUInteger)index {
    return index < coreCount ? LAColumn(history,6+index) : NULL;
}

- (unsigned long long)memTotalBytes { return memTotalBytes; }
- (unsigned long long)memAvailableBytes { return memAvailableBytes; }
- (unsigned long long)memUsedBytes { return memUsedBytes; }
- (unsigned long long)memBuffersBytes { return memBuffersBytes; }
- (unsigned long long)memCachedBytes { return memCachedBytes; }
- (unsigned long long)memReclaimableBytes { return memReclaimableBytes; }
- (unsigned long long)memSharedBytes { return memSharedBytes; }
- (unsigned long long)memFreeBytes { return memFreeBytes; }
- (unsigned long long)swapTotalBytes { return swapTotalBytes; }
- (unsigned long long)swapUsedBytes { return swapUsedBytes; }
- (double)memUsedPercent { return memUsedPercent; }
- (double)swapUsedPercent { return swapUsedPercent; }

- (double)load1 { return load1; }
- (double)load5 { return load5; }
- (double)load15 { return load15; }
- (double)uptimeSeconds { return uptimeSeconds; }
- (NSUInteger)totalProcesses { return totalProcesses; }
- (NSUInteger)runningProcesses { return runningProcesses; }
- (NSUInteger)sleepingProcesses { return sleepingProcesses; }
- (NSUInteger)totalThreads { return totalThreads; }

- (LANeeds)needs { return needs; }
// For the outline.
static const LARecord **recordsOf(LAProcSampler *s, NSUInteger *count) {
    *count = s ? s->totalProcesses : 0;
    return s ? s->records : NULL;
}
- (NSArray *)gpus { return needs & LANeedGraphics ? gpus : [NSArray array]; }
- (LASystemTelemetry *)telemetry { return telemetry; }
- (NSUInteger)historyCount { return historyCount; }
- (const double *)historyCpuUser { return LAColumn(history,0); }
- (const double *)historyCpuSys { return LAColumn(history,1); }
- (const double *)historyCpuIO { return LAColumn(history,2); }
- (const double *)historyCpuTotal { return LAColumn(history,3); }
- (const double *)historyMemPercent { return LAColumn(history,4); }
- (const double *)historySwapPercent { return LAColumn(history,5); }
// Made anew each time: sixty snapshots are kept, and few of them are ever looked at.
- (NSArray *)processes {
    NSMutableArray *all = [NSMutableArray arrayWithCapacity:totalProcesses];
    for (NSUInteger i=0; i<totalProcesses; i++) {
        LAProcessFigures figures;
        figuresOf(self,records[i],&figures);
        LAProcessEntry *entry = newEntry(records[i]->facts,&figures,nil);
        [all addObject:entry];
        [entry release];
    }
    return all;
}

typedef struct {
    LASortColumn col;
    BOOL asc;
} LASortCtx;

static NSInteger compareProcesses(id a, id b, void *ctx) {
    LAProcessEntry *pa = (LAProcessEntry *)a;
    LAProcessEntry *pb = (LAProcessEntry *)b;
    LASortCtx *c = (LASortCtx *)ctx;
    NSComparisonResult r = NSOrderedSame;

    switch (c->col) {
        case LASortByCPU:
            if ([pa cpuPercent] != [pb cpuPercent])
                r = ([pa cpuPercent] < [pb cpuPercent]) ? NSOrderedAscending : NSOrderedDescending;
            else if ([pa rssBytes] != [pb rssBytes])
                r = ([pa rssBytes] < [pb rssBytes]) ? NSOrderedAscending : NSOrderedDescending;
            break;
        case LASortByMemory:
            if ([pa rssBytes] != [pb rssBytes])
                r = ([pa rssBytes] < [pb rssBytes]) ? NSOrderedAscending : NSOrderedDescending;
            break;
        case LASortByPID:
            if ([pa pid] != [pb pid])
                r = ([pa pid] < [pb pid]) ? NSOrderedAscending : NSOrderedDescending;
            break;
        case LASortByName:
            r = [[pa name] caseInsensitiveCompare:[pb name]];
            break;
        case LASortByUser:
            r = [[pa user] caseInsensitiveCompare:[pb user]];
            break;
        case LASortByThreads:
            if ([pa threads] != [pb threads])
                r = ([pa threads] < [pb threads]) ? NSOrderedAscending : NSOrderedDescending;
            break;
        case LASortByCPUTime:
            if ([pa cpuTimeSeconds] != [pb cpuTimeSeconds])
                r = ([pa cpuTimeSeconds] < [pb cpuTimeSeconds]) ? NSOrderedAscending : NSOrderedDescending;
            break;
        case LASortByIO: {
            double ia = [pa ioTotalBytesPerSec], ib = [pb ioTotalBytesPerSec];
            if (ia != ib)
                r = (ia < ib) ? NSOrderedAscending : NSOrderedDescending;
            else if ([pa cpuPercent] != [pb cpuPercent])
                r = ([pa cpuPercent] < [pb cpuPercent]) ? NSOrderedAscending : NSOrderedDescending;
            break;
        }
        case LASortByPower: {
            double wa = [pa hasPower] ? [pa powerScore] : -1.0;
            double wb = [pb hasPower] ? [pb powerScore] : -1.0;
            if (wa != wb)
                r = (wa < wb) ? NSOrderedAscending : NSOrderedDescending;
            else if ([pa cpuPercent] != [pb cpuPercent])
                r = ([pa cpuPercent] < [pb cpuPercent]) ? NSOrderedAscending : NSOrderedDescending;
            break;
        }
    }
    if (r == NSOrderedSame) {
        return ([pa pid] < [pb pid]) ? NSOrderedAscending : (([pa pid] > [pb pid]) ? NSOrderedDescending : NSOrderedSame);
    }
    if (!c->asc) {
        if (r == NSOrderedAscending) return NSOrderedDescending;
        if (r == NSOrderedDescending) return NSOrderedAscending;
    }
    return r;
}

// The figures of a group are its members' together.
static void addFigures(LAProcessFigures *sum, const LAProcessFigures *one) {
    sum->cores = one->cores;
    sum->cpuPercent += one->cpuPercent;
    sum->cpuTimeSeconds += one->cpuTimeSeconds;
    sum->rssBytes += one->rssBytes;
    sum->vsizeBytes += one->vsizeBytes;
    sum->memPercent += one->memPercent;
    sum->threads += one->threads;
    if (one->hasSwap) {
        sum->hasSwap = YES;
        sum->swapBytes += one->swapBytes;
    }
    if (one->hasIORate) {
        sum->hasIORate = YES;
        sum->ioReadBytesPerSec += one->ioReadBytesPerSec;
        sum->ioWriteBytesPerSec += one->ioWriteBytesPerSec;
    }
    if (one->hasPower) {
        sum->hasPower = YES;
        sum->powerScore += one->powerScore;
        sum->powerCPU += one->powerCPU;
        sum->powerGPU += one->powerGPU;
        sum->powerWakeup += one->powerWakeup;
        sum->powerIO += one->powerIO;
        sum->wakeupsPerSec += one->wakeupsPerSec;
        if (isfinite(one->powerWatts))
            sum->powerWatts = (isfinite(sum->powerWatts) ? sum->powerWatts : 0.0) + one->powerWatts;
    }
    if (one->hasGPUActivity) {
        sum->hasGPUActivity = YES;
        sum->gpuPercent += one->gpuPercent;
    }
    if (one->state == 'R') sum->state = 'R';
}
static void limitFigures(LAProcessFigures *sum) {
    sum->cpuPercent = MIN(100.0, sum->cpuPercent);
    sum->memPercent = MIN(100.0, sum->memPercent);
    sum->gpuPercent = MIN(400.0, sum->gpuPercent);
}

static void flattenProcessTree(LAProcessEntry *node,
                               NSUInteger depth,
                               BOOL isLast,
                               NSDictionary *childrenByPid,
                               NSMutableSet *visited,
                               NSMutableArray *out,
                               LASortCtx *ctx) {
    NSNumber *key = [NSNumber numberWithInt:[node pid]];
    if ([visited containsObject:key]) return;
    [visited addObject:key];

    NSUInteger clampedDepth = (depth > 12) ? 12 : depth;
    LAProcessEntry *copy = [node copyWithTreeDepth:clampedDepth lastChild:isLast];
    [out addObject:copy];
    [copy release];

    NSMutableArray *kids = [childrenByPid objectForKey:key];
    if (![kids count]) return;
    [kids sortUsingFunction:compareProcesses context:ctx];
    NSUInteger count = [kids count];
    for (NSUInteger i = 0; i < count; i++) {
        flattenProcessTree([kids objectAtIndex:i],
                           depth + 1,
                           (i + 1 == count),
                           childrenByPid,
                           visited,
                           out,
                           ctx);
    }
}

// Whether a process passes the filter and the search. `q` is trimmed and in lower case.
static BOOL isWanted(LAProcessFacts *facts, const LAProcessFigures *f, LAProcessScope scope, NSString *q, unsigned int me) {
    if (scope == LAFilterMine && facts->uid != me) return NO;
    if (scope == LAFilterActive && f->cpuPercent < 0.05 && f->gpuPercent < 0.5 && f->state != 'R') return NO;
    if (![q length]) return YES;
    NSString *number = [NSString stringWithFormat:@"%d", facts->pid];
    if ([q hasPrefix:@"pid:"]) return [[q substringFromIndex:4] isEqual:number];
    NSString *texts[] = {facts->name, facts->appGroup, facts->commandLine, facts->user};
    for (int i=0; i<4; i++) if (texts[i] && [[texts[i] lowercaseString] rangeOfString:q].location != NSNotFound) return YES;
    return [number rangeOfString:q].location != NSNotFound;
}
static NSString *trimmedQuery(NSString *query) {
    return [[query ?: @"" stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]] lowercaseString];
}

- (NSArray *)filteredProcessesWithScope:(LAProcessScope)scope
                                  query:(NSString *)query
                                 sortBy:(LASortColumn)column
                              ascending:(BOOL)ascending {
    return [self filteredProcessesWithScope:scope
                                      query:query
                                     sortBy:column
                                  ascending:ascending
                                displayMode:LAProcessListFlat];
}

- (NSArray *)filteredProcessesWithScope:(LAProcessScope)scope
                                  query:(NSString *)query
                                 sortBy:(LASortColumn)column
                              ascending:(BOOL)ascending
                               treeMode:(BOOL)treeMode {
    return [self filteredProcessesWithScope:scope
                                      query:query
                                     sortBy:column
                                  ascending:ascending
                                displayMode:(treeMode ? LAProcessListTree : LAProcessListFlat)];
}

- (NSArray *)filteredProcessesWithScope:(LAProcessScope)scope
                                  query:(NSString *)query
                                 sortBy:(LASortColumn)column
                              ascending:(BOOL)ascending
                            displayMode:(LAProcessDisplayMode)displayMode {
    NSString *q = trimmedQuery(query);
    NSMutableArray *res = [NSMutableArray arrayWithCapacity:totalProcesses];
    for (LAProcessEntry *p in [self processes]) {
        if (!isWanted(factsOf(p),[p figures],scope,q,currentUid)) continue;
        [res addObject:p];
    }

    LASortCtx ctx;
    ctx.col = column;
    ctx.asc = ascending;

    if (displayMode == LAProcessListFlat) {
        [res sortUsingFunction:compareProcesses context:&ctx];
        return res;
    }

    if (displayMode == LAProcessListGrouped) {
        NSMutableArray *groupOrder = [NSMutableArray array];
        NSMutableDictionary *groups = [NSMutableDictionary dictionary];
        NSMutableDictionary *groupDisplayName = [NSMutableDictionary dictionary];
        for (LAProcessEntry *p in res) {
            NSString *grp = [p appGroup];
            NSString *key = [grp lowercaseString];
            NSMutableArray *members = [groups objectForKey:key];
            if (!members) {
                members = [NSMutableArray array];
                [groups setObject:members forKey:key];
                [groupDisplayName setObject:grp forKey:key];
                [groupOrder addObject:key];
            }
            [members addObject:p];
        }

        NSMutableArray *grouped = [NSMutableArray arrayWithCapacity:[groupOrder count]];
        for (NSString *key in groupOrder) {
            NSArray *members = [groups objectForKey:key];
            if ([members count] == 1) {
                [grouped addObject:[members objectAtIndex:0]];
                continue;
            }
            LAProcessEntry *lead = [members objectAtIndex:0];
            NSMutableArray *pids = [NSMutableArray arrayWithCapacity:[members count]];
            LAProcessFigures sum = { .powerWatts = NAN, .state = 'S' };
            for (LAProcessEntry *m in members) {
                const LAProcessFigures *one = [m figures];
                [pids addObject:[NSNumber numberWithInt:[m pid]]];
                if ([m cpuPercent] > [lead cpuPercent] ||
                    ([m cpuPercent] == [lead cpuPercent] && [m rssBytes] > [lead rssBytes]) ||
                    ([m cpuPercent] == [lead cpuPercent] && [m rssBytes] == [lead rssBytes] && [m pid] < [lead pid])) {
                    lead = m;
                }
                addFigures(&sum,one);
            }
            limitFigures(&sum);
            sum.ppid = [lead ppid];
            sum.nice = [lead niceValue];

            NSString *displayGrp = [groupDisplayName objectForKey:key];
            LAProcessFacts *facts = newFacts([lead pid],[lead startTimeTicks],[lead uid],[lead user],displayGrp,
                [NSString stringWithFormat:@"%lu processes in %@",(unsigned long)[members count],displayGrp],
                displayGrp,[lead cgroupUnit]);
            facts->named = YES;
            LAProcessEntry *agg = [newEntry(facts,&sum,pids) autorelease];
            [facts release];
            [grouped addObject:agg];
        }
        [grouped sortUsingFunction:compareProcesses context:&ctx];
        return grouped;
    }

    // LAProcessListTree
    NSMutableDictionary *byPid = [NSMutableDictionary dictionaryWithCapacity:[res count]];
    for (LAProcessEntry *p in res) {
        [byPid setObject:p forKey:[NSNumber numberWithInt:[p pid]]];
    }

    NSMutableDictionary *childrenByPid = [NSMutableDictionary dictionary];
    NSMutableArray *roots = [NSMutableArray array];
    for (LAProcessEntry *p in res) {
        int pidVal = [p pid];
        int ppidVal = [p ppid];
        NSNumber *ppidKey = [NSNumber numberWithInt:ppidVal];
        if (ppidVal != pidVal && [byPid objectForKey:ppidKey] != nil) {
            NSMutableArray *kids = [childrenByPid objectForKey:ppidKey];
            if (!kids) {
                kids = [NSMutableArray array];
                [childrenByPid setObject:kids forKey:ppidKey];
            }
            [kids addObject:p];
        } else {
            [roots addObject:p];
        }
    }

    [roots sortUsingFunction:compareProcesses context:&ctx];
    NSMutableSet *visited = [NSMutableSet setWithCapacity:[res count]];
    NSMutableArray *flat = [NSMutableArray arrayWithCapacity:[res count]];

    NSUInteger rootCount = [roots count];
    for (NSUInteger i = 0; i < rootCount; i++) {
        flattenProcessTree([roots objectAtIndex:i], 0, (i + 1 == rootCount), childrenByPid, visited, flat, &ctx);
    }

    // Cycle fallback: if any filtered processes were part of a detached cycle, emit them cleanly
    if ([visited count] < [res count]) {
        NSMutableArray *remaining = [NSMutableArray array];
        for (LAProcessEntry *p in res) {
            if (![visited containsObject:[NSNumber numberWithInt:[p pid]]]) {
                [remaining addObject:p];
            }
        }
        [remaining sortUsingFunction:compareProcesses context:&ctx];
        NSUInteger remCount = [remaining count];
        for (NSUInteger i = 0; i < remCount; i++) {
            flattenProcessTree([remaining objectAtIndex:i], 0, (i + 1 == remCount), childrenByPid, visited, flat, &ctx);
        }
    }

    return flat;
}

// ============================================================================
// Diagnostic Snapshot Exports
// ============================================================================
NSString *LATimestamp(double wallTime) {
    time_t secs = wallTime > 0.0 && wallTime < 1e15 ? (time_t)wallTime : time(NULL);
    struct tm gmt;
    if (!gmtime_r(&secs, &gmt)) return @"1970-01-01T00:00:00Z";
    char buf[32];
    if (strftime(buf, sizeof(buf), "%Y-%m-%dT%H:%M:%SZ", &gmt) == 0) {
        return @"1970-01-01T00:00:00Z";
    }
    return [NSString stringWithUTF8String:buf];
}

static NSString *jsonEscape(NSString *s) {
    if (!s) return @"null";
    NSMutableString *out = [NSMutableString stringWithCapacity:[s length] + 8];
    [out appendString:@"\""];
    NSUInteger len = [s length];
    for (NSUInteger i = 0; i < len; i++) {
        unichar ch = [s characterAtIndex:i];
        switch (ch) {
            case '"':  [out appendString:@"\\\""]; break;
            case '\\': [out appendString:@"\\\\"]; break;
            case '\b': [out appendString:@"\\b"]; break;
            case '\f': [out appendString:@"\\f"]; break;
            case '\n': [out appendString:@"\\n"]; break;
            case '\r': [out appendString:@"\\r"]; break;
            case '\t': [out appendString:@"\\t"]; break;
            default:
                if (ch < 0x20) {
                    [out appendFormat:@"\\u%04x", (unsigned int)ch];
                } else {
                    [out appendFormat:@"%C", ch];
                }
                break;
        }
    }
    [out appendString:@"\""];
    return out;
}

static NSString *jsonNum(double v, int decimals) {
    if (!isfinite(v)) return @"null";
    if (fabs(v) < 1e-9) v = 0.0;
    return [NSString stringWithFormat:@"%.*f", decimals, v];
}

static NSString *jsonBytes(BOOL known, unsigned long long bytes) {
    return known ? [NSString stringWithFormat:@"%llu", bytes] : @"null";
}

static NSString *reportPercent(double percent) {
    return isfinite(percent) ? [NSString stringWithFormat:@"%.1f%%", percent] : @"—";
}

- (NSString *)exportTextReportFahrenheit:(BOOL)useFahrenheit {
    NSMutableString *out = [NSMutableString stringWithCapacity:4096];
    [out appendFormat:@"LumenStep Activity Monitor Snapshot\n"];
    [out appendFormat:@"Timestamp: %@\n", LATimestamp(sampleWallTime)];
    [out appendFormat:@"Host: %@ | Kernel: %@\n", hostname ?: @"—", kernelRelease ?: @"—"];
    [out appendFormat:@"CPU Model: %@ (%lu cores)\n", cpuModel ?: @"—", (unsigned long)coreCount];
    [out appendFormat:@"Uptime: %@ | Load: %.2f, %.2f, %.2f\n\n",
        [LAProcSampler formatUptime:uptimeSeconds], load1, load5, load15];
    if (needs != LANeedEverything)
        [out appendFormat:@"Not read in this snapshot: %@\n\n", LANamesOfNeeds(LANeedEverything & ~needs)];

    [out appendFormat:@"CPU: %.1f%% total (user %.1f%%, system %.1f%%, I/O wait %.1f%%, idle %.1f%%)\n",
        cpuTotalPercent, cpuUserPercent, cpuSystemPercent, cpuIOWaitPercent, cpuIdlePercent];
    [out appendFormat:@"Memory: %@ / %@ (%.1f%%) | Available: %@ | Cache: %@ | Buffers: %@\n",
        [LAProcSampler formatBytes:memUsedBytes], [LAProcSampler formatBytes:memTotalBytes],
        memUsedPercent, [LAProcSampler formatBytes:memAvailableBytes],
        [LAProcSampler formatBytes:memCachedBytes], [LAProcSampler formatBytes:memBuffersBytes]];
    [out appendFormat:@"Swap: %@ / %@ (%.1f%%)\n",
        [LAProcSampler formatBytes:swapUsedBytes], [LAProcSampler formatBytes:swapTotalBytes], swapUsedPercent];
    if (needs & LANeedProcesses) [out appendFormat:@"Tasks: %lu total (%lu running, %lu sleeping, %lu threads)\n",
        (unsigned long)totalProcesses, (unsigned long)runningProcesses,
        (unsigned long)sleepingProcesses, (unsigned long)totalThreads];

    NSArray *cards = [self gpus];
    if ([cards count]) {
        [out appendString:@"\nGPUs:\n"];
        for (LAGPU *g in cards) {
            NSString *title = [[g model] length]
                ? [NSString stringWithFormat:@"%@ (%@)", [g name], [g model]]
                : [g name];
            if ([g suspended]) {
                [out appendFormat:@"  %@: Suspended\n", title];
            } else {
                NSMutableArray *parts = [NSMutableArray array];
                if (isfinite([g utilization])) [parts addObject:[NSString stringWithFormat:@"Util %.1f%%", [g utilization]]];
                if (isfinite([g vramPercent])) {
                    [parts addObject:[NSString stringWithFormat:@"VRAM %@ / %@ (%.1f%%)",
                        [LAProcSampler formatBytes:[g vramUsed]], [LAProcSampler formatBytes:[g vramTotal]], [g vramPercent]]];
                }
                if (isfinite([g primaryTempCelsius])) {
                    [parts addObject:[NSString stringWithFormat:@"Temp %@",
                        [LATempSensor formatTemp:[g primaryTempCelsius] fahrenheit:useFahrenheit]]];
                }
                if (isfinite([g tempHotspotCelsius])) {
                    [parts addObject:[NSString stringWithFormat:@"Hotspot %@",
                        [LATempSensor formatTemp:[g tempHotspotCelsius] fahrenheit:useFahrenheit]]];
                }
                if (isfinite([g powerWatts])) {
                    [parts addObject:[NSString stringWithFormat:@"Power %@", [LAPowerStatus formatWatts:[g powerWatts]]]];
                }
                if (isfinite([g fanRPM])) {
                    [parts addObject:[NSString stringWithFormat:@"Fan %.0f RPM", [g fanRPM]]];
                }
                if (isfinite([g coreClockMHz])) {
                    [parts addObject:[NSString stringWithFormat:@"Core %@", [LAPowerStatus formatFrequencyMHz:[g coreClockMHz]]]];
                }
                if (isfinite([g memClockMHz])) {
                    [parts addObject:[NSString stringWithFormat:@"Mem %@", [LAPowerStatus formatFrequencyMHz:[g memClockMHz]]]];
                }
                [out appendFormat:@"  %@: %@\n", title, [parts count] ? [parts componentsJoinedByString:@" | "] : @"Active"];
            }
        }
    }

    if (telemetry) {
        NSArray *temps = [telemetry temperatures];
        NSArray *fans = [telemetry fans];
        if ([temps count] || [fans count]) {
            [out appendString:@"\nTemperatures & Fans:\n"];
            for (LATempSensor *t in temps) {
                [out appendFormat:@"  [%@] %@: %@\n",
                    [LATempSensor categoryTitle:[t category]], [t label],
                    [t suspended] ? @"Suspended" : [LATempSensor formatTemp:[t celsius] fahrenheit:useFahrenheit]];
            }
            for (LAFanSensor *fn in fans) {
                if ([fn suspended]) {
                    [out appendFormat:@"  [Fan] %@: Suspended\n", [fn label]];
                } else if (isfinite([fn pwmPercent])) {
                    [out appendFormat:@"  [Fan] %@: %.0f RPM (set to %.0f%%)\n", [fn label], [fn rpm], [fn pwmPercent]];
                } else {
                    [out appendFormat:@"  [Fan] %@: %.0f RPM\n", [fn label], [fn rpm]];
                }
            }
        }

        LAPowerStatus *pw = [telemetry power];
        if ([pw available]) {
            [out appendString:@"\nPower & Clocks:\n"];
            [out appendFormat:@"  Source: %@ | Headline Power: %@\n",
                [pw onAC] ? @"AC" : ([pw hasBattery] ? @"Battery" : @"Unknown"),
                [LAPowerStatus formatWatts:[pw headlinePowerWatts]]];
            if ([pw hasBattery]) {
                NSString *until = [pw timeRemainingUntil];
                [out appendFormat:@"  Battery: %@, %@ | Power %@ | %@ %@\n",
                    [pw batteryStatus] ?: @"status unknown",
                    isfinite([pw batteryPercent]) ? [NSString stringWithFormat:@"%.0f%% charged", [pw batteryPercent]]
                        : @"charge unknown",
                    [LAPowerStatus formatWatts:[pw batteryPowerWatts]],
                    [until isEqual:@"full"] ? @"Time to full" : @"Time left",
                    [LAPowerStatus formatDuration:[pw timeRemainingSeconds]]];
            }
            if (isfinite([pw cpuFreqAvgMHz])) {
                [out appendFormat:@"  CPU Clock: avg %@ (min %@, max %@) | Governor: %@\n",
                    [LAPowerStatus formatFrequencyMHz:[pw cpuFreqAvgMHz]],
                    [LAPowerStatus formatFrequencyMHz:[pw cpuFreqMinMHz]],
                    [LAPowerStatus formatFrequencyMHz:[pw cpuFreqMaxMHz]],
                    [pw cpuGovernor] ?: @"—"];
            }
            if ([[pw powerProfile] length] || [pw hasThrottleInfo]) {
                [out appendFormat:@"  Profile: %@ | Thermal Throttles: %@\n",
                    [pw powerProfile] ?: @"—",
                    [pw hasThrottleInfo] ? [NSString stringWithFormat:@"%llu", [pw thermalThrottleCount]] : @"—"];
            }
        }

        LADiskStats *dk = [telemetry disk];
        if ([dk available]) {
            [out appendFormat:@"\nDisk I/O: Read %@ | Write %@ | Busy %@\n",
                [LADiskStats formatRate:[dk readBytesPerSec]],
                [LADiskStats formatRate:[dk writeBytesPerSec]],
                reportPercent([dk busyPercent])];
            for (LADiskDevice *d in [dk devices]) {
                [out appendFormat:@"  %@: Read %@ | Write %@ | Busy %@\n",
                    [d name], [LADiskStats formatRate:[d readBytesPerSec]],
                    [LADiskStats formatRate:[d writeBytesPerSec]], reportPercent([d busyPercent])];
            }
        }

        LANetworkStats *net = [telemetry network];
        if ([net available]) {
            [out appendFormat:@"\nNetwork: RX %@ | TX %@\n",
                [LADiskStats formatRate:[net rxBytesPerSec]],
                [LADiskStats formatRate:[net txBytesPerSec]]];
            for (LANetInterface *iface in [net interfaces]) {
                [out appendFormat:@"  %@: RX %@ | TX %@\n",
                    [iface name], [LADiskStats formatRate:[iface rxBytesPerSec]],
                    [LADiskStats formatRate:[iface txBytesPerSec]]];
            }
        }

        LAPressureStats *psi = [telemetry pressure];
        if ([psi available]) {
            [out appendFormat:@"\nSystem Pressure (PSI): %@\n", [psi summaryLabel]];
            [out appendFormat:@"  CPU some10=%.2f%% some60=%.2f%% | Mem some10=%.2f%% full10=%.2f%% | IO some10=%.2f%% full10=%.2f%%\n",
                isfinite([psi cpuSome10]) ? [psi cpuSome10] : 0.0,
                isfinite([psi cpuSome60]) ? [psi cpuSome60] : 0.0,
                isfinite([psi memSome10]) ? [psi memSome10] : 0.0,
                isfinite([psi memFull10]) ? [psi memFull10] : 0.0,
                isfinite([psi ioSome10]) ? [psi ioSome10] : 0.0,
                isfinite([psi ioFull10]) ? [psi ioFull10] : 0.0];
        }
    }

    NSArray *top = [self filteredProcessesWithScope:LAFilterAll
                                              query:@""
                                             sortBy:LASortByCPU
                                          ascending:NO
                                        displayMode:LAProcessListFlat];
    NSUInteger limit = MIN([top count], (NSUInteger)15);
    [out appendFormat:@"\nTop %lu Processes (by CPU, where 100%% is one core; power is an estimate):\n",
        (unsigned long)limit];
    for (NSUInteger i = 0; i < limit; i++) {
        LAProcessEntry *p = [top objectAtIndex:i];
        [out appendFormat:@"  %6d  %-12s  %5.1f%%  %7s  %9s  %-9s  %@\n",
            [p pid], [[p user] UTF8String], [p cpuCorePercent],
            [[p formattedPower] UTF8String],
            [[LAProcSampler formatBytes:[p rssBytes]] UTF8String],
            [[p stateLabel] UTF8String], [p name]];
    }
    return out;
}

- (NSString *)exportJSONReport {
    NSMutableString *j = [NSMutableString stringWithCapacity:8192];
    [j appendString:@"{\n"];
    [j appendFormat:@"  \"timestamp\": %@,\n", jsonEscape(LATimestamp(sampleWallTime))];
    [j appendFormat:@"  \"sampleWallTime\": %@,\n", jsonNum(sampleWallTime, 3)];
    // What this snapshot left out is named here, and is null below. A full one has nothing to name.
    if (needs != LANeedEverything)
        [j appendFormat:@"  \"notRead\": [\"%@\"],\n",
            [LAKeysOfNeeds(LANeedEverything & ~needs) componentsJoinedByString:@"\", \""]];
    [j appendFormat:@"  \"hostname\": %@,\n", jsonEscape(hostname)];
    [j appendFormat:@"  \"kernel\": %@,\n", jsonEscape(kernelRelease)];
    [j appendFormat:@"  \"cpuModel\": %@,\n", jsonEscape(cpuModel)];
    [j appendFormat:@"  \"uptimeSeconds\": %@,\n", jsonNum(uptimeSeconds, 2)];
    [j appendString:@"  \"processUnits\": \"cpuPercent is a share of all cores. cpuCorePercent counts one core in full "
        "use as 100. powerWatts is an estimate; below powerWattsBelow it is too small to measure.\",\n"];

    [j appendFormat:@"  \"load\": {\"load1\": %@, \"load5\": %@, \"load15\": %@},\n",
        jsonNum(load1, 2), jsonNum(load5, 2), jsonNum(load15, 2)];

    [j appendString:@"  \"cpu\": {\n"];
    [j appendFormat:@"    \"totalPercent\": %@,\n", jsonNum(cpuTotalPercent, 2)];
    [j appendFormat:@"    \"userPercent\": %@,\n", jsonNum(cpuUserPercent, 2)];
    [j appendFormat:@"    \"systemPercent\": %@,\n", jsonNum(cpuSystemPercent, 2)];
    [j appendFormat:@"    \"ioWaitPercent\": %@,\n", jsonNum(cpuIOWaitPercent, 2)];
    [j appendFormat:@"    \"idlePercent\": %@,\n", jsonNum(cpuIdlePercent, 2)];
    [j appendFormat:@"    \"coreCount\": %lu,\n", (unsigned long)coreCount];
    [j appendString:@"    \"cores\": ["];
    for (NSUInteger i = 0; i < coreCount; i++) {
        if (i > 0) [j appendString:@", "];
        [j appendString:jsonNum([self corePercentAtIndex:i], 2)];
    }
    [j appendString:@"]\n  },\n"];

    [j appendString:@"  \"memory\": {\n"];
    [j appendFormat:@"    \"totalBytes\": %llu,\n", memTotalBytes];
    [j appendFormat:@"    \"usedBytes\": %llu,\n", memUsedBytes];
    [j appendFormat:@"    \"availableBytes\": %llu,\n", memAvailableBytes];
    [j appendFormat:@"    \"buffersBytes\": %llu,\n", memBuffersBytes];
    [j appendFormat:@"    \"cachedBytes\": %llu,\n", memCachedBytes];
    [j appendFormat:@"    \"reclaimableBytes\": %llu,\n", memReclaimableBytes];
    [j appendFormat:@"    \"sharedBytes\": %llu,\n", memSharedBytes];
    [j appendFormat:@"    \"freeBytes\": %llu,\n", memFreeBytes];
    [j appendFormat:@"    \"usedPercent\": %@,\n", jsonNum(memUsedPercent, 2)];
    [j appendFormat:@"    \"swapTotalBytes\": %llu,\n", swapTotalBytes];
    [j appendFormat:@"    \"swapUsedBytes\": %llu,\n", swapUsedBytes];
    [j appendFormat:@"    \"swapUsedPercent\": %@\n", jsonNum(swapUsedPercent, 2)];
    [j appendString:@"  },\n"];

    if (!(needs & LANeedGraphics)) [j appendString:@"  \"gpus\": null,\n"];
    else {
        [j appendString:@"  \"gpus\": ["];
        for (NSUInteger i = 0; i < [gpus count]; i++) {
            LAGPU *g = [gpus objectAtIndex:i];
            if (i > 0) [j appendString:@","];
            [j appendString:@"\n    {"];
            [j appendFormat:@"\"name\": %@, \"model\": %@, \"suspended\": %s, ",
                jsonEscape([g name]), jsonEscape([g model]), [g suspended] ? "true" : "false"];
            [j appendFormat:@"\"utilization\": %@, \"vramUsedBytes\": %llu, \"vramTotalBytes\": %llu, \"vramPercent\": %@, ",
                jsonNum([g utilization], 2), [g vramUsed], [g vramTotal], jsonNum([g vramPercent], 2)];
            [j appendFormat:@"\"tempEdgeCelsius\": %@, \"tempHotspotCelsius\": %@, \"tempMemCelsius\": %@, ",
                jsonNum([g tempEdgeCelsius], 2), jsonNum([g tempHotspotCelsius], 2), jsonNum([g tempMemCelsius], 2)];
            [j appendFormat:@"\"fanRPM\": %@, \"powerWatts\": %@, \"coreClockMHz\": %@, \"memClockMHz\": %@",
                jsonNum([g fanRPM], 1), jsonNum([g powerWatts], 2), jsonNum([g coreClockMHz], 1), jsonNum([g memClockMHz], 1)];
            [j appendString:@"}"];
        }
        [j appendString:[gpus count] ? @"\n  ],\n" : @"],\n"];
    }

    if (!(needs & LANeedTemperatures)) [j appendString:@"  \"temperatures\": null,\n  \"fans\": null,\n"];
    else {
        NSArray *temps = telemetry ? [telemetry temperatures] : nil;
        [j appendString:@"  \"temperatures\": ["];
        for (NSUInteger i = 0; i < [temps count]; i++) {
            LATempSensor *t = [temps objectAtIndex:i];
            if (i > 0) [j appendString:@","];
            [j appendString:@"\n    {"];
            [j appendFormat:@"\"id\": %@, \"label\": %@, \"driver\": %@, \"category\": %@, ",
                jsonEscape([t sensorID]), jsonEscape([t label]), jsonEscape([t driver]),
                jsonEscape([LATempSensor categoryTitle:[t category]])];
            [j appendFormat:@"\"celsius\": %@, \"maxCelsius\": %@, \"critCelsius\": %@, \"suspended\": %s}",
                jsonNum([t celsius], 2), jsonNum([t maxCelsius], 2), jsonNum([t critCelsius], 2),
                [t suspended] ? "true" : "false"];
        }
        [j appendString:[temps count] ? @"\n  ],\n" : @"],\n"];

        NSArray *fans = telemetry ? [telemetry fans] : nil;
        [j appendString:@"  \"fans\": ["];
        for (NSUInteger i = 0; i < [fans count]; i++) {
            LAFanSensor *fn = [fans objectAtIndex:i];
            if (i > 0) [j appendString:@","];
            [j appendString:@"\n    {"];
            [j appendFormat:@"\"id\": %@, \"label\": %@, \"driver\": %@, \"rpm\": %@, \"pwmPercent\": %@, \"suspended\": %s}",
                jsonEscape([fn sensorID]), jsonEscape([fn label]), jsonEscape([fn driver]),
                jsonNum([fn rpm], 1), jsonNum([fn pwmPercent], 1), [fn suspended] ? "true" : "false"];
        }
        [j appendString:[fans count] ? @"\n  ],\n" : @"],\n"];
    }

    if (!(needs & LANeedPower)) [j appendString:@"  \"power\": null,\n"];
    else {
        LAPowerStatus *pw = telemetry ? [telemetry power] : nil;
        [j appendString:@"  \"power\": {"];
        [j appendFormat:@"\"available\": %s, \"onAC\": %s, \"hasBattery\": %s, \"batteryStatus\": %@, ",
            [pw available] ? "true" : "false", [pw onAC] ? "true" : "false",
            [pw hasBattery] ? "true" : "false", jsonEscape([pw batteryStatus])];
        [j appendFormat:@"\"batteryPercent\": %@, \"batteryPowerWatts\": %@, \"batteryTempCelsius\": %@, ",
            jsonNum(pw ? [pw batteryPercent] : NAN, 2), jsonNum(pw ? [pw batteryPowerWatts] : NAN, 2),
            jsonNum(pw ? [pw batteryTempCelsius] : NAN, 2)];
        [j appendFormat:@"\"timeRemainingUntil\": %@, ",
            [pw timeRemainingUntil] ? jsonEscape([pw timeRemainingUntil]) : @"null"];
        [j appendFormat:@"\"timeRemainingSeconds\": %@, \"packagePowerWatts\": %@, \"headlinePowerWatts\": %@, ",
            jsonNum(pw ? [pw timeRemainingSeconds] : NAN, 1), jsonNum(pw ? [pw packagePowerWatts] : NAN, 2),
            jsonNum(pw ? [pw headlinePowerWatts] : NAN, 2)];
        [j appendFormat:@"\"cpuFreqAvgMHz\": %@, \"cpuFreqMinMHz\": %@, \"cpuFreqMaxMHz\": %@, ",
            jsonNum(pw ? [pw cpuFreqAvgMHz] : NAN, 1), jsonNum(pw ? [pw cpuFreqMinMHz] : NAN, 1),
            jsonNum(pw ? [pw cpuFreqMaxMHz] : NAN, 1)];
        [j appendFormat:@"\"cpuGovernor\": %@, \"powerProfile\": %@, \"hasThrottleInfo\": %s, \"thermalThrottleCount\": %llu},\n",
            jsonEscape([pw cpuGovernor]), jsonEscape([pw powerProfile]),
            [pw hasThrottleInfo] ? "true" : "false", pw ? [pw thermalThrottleCount] : 0ULL];
    }

    if (!(needs & LANeedDisk)) [j appendString:@"  \"disk\": null,\n"];
    else {
        LADiskStats *dk = telemetry ? [telemetry disk] : nil;
        [j appendFormat:@"  \"disk\": {\"available\": %s, \"readBytesPerSec\": %@, \"writeBytesPerSec\": %@, \"busyPercent\": %@, \"totalReadBytes\": %llu, \"totalWriteBytes\": %llu, \"devices\": [",
            [dk available] ? "true" : "false",
            jsonNum(dk ? [dk readBytesPerSec] : 0.0, 2), jsonNum(dk ? [dk writeBytesPerSec] : 0.0, 2),
            jsonNum(dk ? [dk busyPercent] : 0.0, 2),
            dk ? [dk totalReadBytes] : 0ULL, dk ? [dk totalWriteBytes] : 0ULL];
        NSArray *devs = [dk devices];
        for (NSUInteger i = 0; i < [devs count]; i++) {
            LADiskDevice *d = [devs objectAtIndex:i];
            if (i > 0) [j appendString:@", "];
            [j appendFormat:@"{\"name\": %@, \"readBytesPerSec\": %@, \"writeBytesPerSec\": %@, \"busyPercent\": %@, \"totalReadBytes\": %llu, \"totalWriteBytes\": %llu}",
                jsonEscape([d name]), jsonNum([d readBytesPerSec], 2), jsonNum([d writeBytesPerSec], 2),
                jsonNum([d busyPercent], 2), [d totalReadBytes], [d totalWriteBytes]];
        }
        [j appendString:@"]},\n"];
    }

    if (!(needs & LANeedNetwork)) [j appendString:@"  \"network\": null,\n"];
    else {
        LANetworkStats *net = telemetry ? [telemetry network] : nil;
        [j appendFormat:@"  \"network\": {\"available\": %s, \"rxBytesPerSec\": %@, \"txBytesPerSec\": %@, \"totalRxBytes\": %llu, \"totalTxBytes\": %llu, \"interfaces\": [",
            [net available] ? "true" : "false",
            jsonNum(net ? [net rxBytesPerSec] : 0.0, 2), jsonNum(net ? [net txBytesPerSec] : 0.0, 2),
            net ? [net totalRxBytes] : 0ULL, net ? [net totalTxBytes] : 0ULL];
        NSArray *ifaces = [net interfaces];
        for (NSUInteger i = 0; i < [ifaces count]; i++) {
            LANetInterface *iface = [ifaces objectAtIndex:i];
            if (i > 0) [j appendString:@", "];
            [j appendFormat:@"{\"name\": %@, \"rxBytesPerSec\": %@, \"txBytesPerSec\": %@, \"totalRxBytes\": %llu, \"totalTxBytes\": %llu}",
                jsonEscape([iface name]), jsonNum([iface rxBytesPerSec], 2), jsonNum([iface txBytesPerSec], 2),
                [iface totalRxBytes], [iface totalTxBytes]];
        }
        [j appendString:@"]},\n"];
    }

    if (!(needs & LANeedPressure)) [j appendString:@"  \"pressure\": null,\n"];
    else {
        LAPressureStats *psi = telemetry ? [telemetry pressure] : nil;
        [j appendFormat:@"  \"pressure\": {\"available\": %s, \"summary\": %@, \"cpuSome10\": %@, \"cpuSome60\": %@, \"memSome10\": %@, \"memFull10\": %@, \"memSome60\": %@, \"ioSome10\": %@, \"ioFull10\": %@, \"ioSome60\": %@},\n",
            [psi available] ? "true" : "false", jsonEscape(psi ? [psi summaryLabel] : @"Unavailable"),
            jsonNum(psi ? [psi cpuSome10] : NAN, 2), jsonNum(psi ? [psi cpuSome60] : NAN, 2),
            jsonNum(psi ? [psi memSome10] : NAN, 2), jsonNum(psi ? [psi memFull10] : NAN, 2),
            jsonNum(psi ? [psi memSome60] : NAN, 2), jsonNum(psi ? [psi ioSome10] : NAN, 2),
            jsonNum(psi ? [psi ioFull10] : NAN, 2), jsonNum(psi ? [psi ioSome60] : NAN, 2)];
    }

    NSArray *top = [self filteredProcessesWithScope:LAFilterAll
                                              query:@""
                                             sortBy:LASortByCPU
                                          ascending:NO
                                        displayMode:LAProcessListFlat];
    NSUInteger limit = MIN([top count], (NSUInteger)30);
    [j appendString:@"  \"processes\": ["];
    for (NSUInteger i = 0; i < limit; i++) {
        LAProcessEntry *p = [top objectAtIndex:i];
        if (i > 0) [j appendString:@","];
        [j appendString:@"\n    {"];
        [j appendFormat:@"\"pid\": %d, \"ppid\": %d, \"uid\": %@, \"user\": %@, \"name\": %@, \"appGroup\": %@, \"cgroupUnit\": %@, ",
            [p pid], [p ppid],
            needs & LANeedActivity ? [NSString stringWithFormat:@"%u", [p uid]] : @"null",
            jsonEscape(needs & LANeedActivity ? [p user] : nil), jsonEscape([p name]),
            jsonEscape(needs & LANeedCommands ? [p appGroup] : nil), jsonEscape([p cgroupUnit])];
        [j appendFormat:@"\"state\": %@, \"threads\": %ld, \"nice\": %ld, \"cpuPercent\": %@, \"cpuCorePercent\": %@, \"cpuTimeSeconds\": %@, ",
            jsonEscape([p stateLabel]), (long)[p threads], (long)[p niceValue],
            jsonNum([p cpuPercent], 2), jsonNum([p cpuCorePercent], 2), jsonNum([p cpuTimeSeconds], 2)];
        [j appendFormat:@"\"rssBytes\": %llu, \"vsizeBytes\": %llu, \"swapBytes\": %@, \"memPercent\": %@, ",
            [p rssBytes], [p vsizeBytes], jsonBytes([p hasSwap],[p swapBytes]), jsonNum([p memPercent], 2)];
        [j appendFormat:@"\"ioReadBytesPerSec\": %@, \"ioWriteBytesPerSec\": %@, ",
            jsonNum([p hasIORate] ? [p ioReadBytesPerSec] : NAN, 2),
            jsonNum([p hasIORate] ? [p ioWriteBytesPerSec] : NAN, 2)];
        double watts = [p hasPower] ? [p powerWatts] : NAN;
        if (isfinite(watts) && watts < LAPowerNoiseWatts) {
            [j appendFormat:@"\"powerWattsBelow\": %@, ", jsonNum(LAPowerNoiseWatts, 2)];
            watts = NAN;
        }
        [j appendFormat:@"\"powerScore\": %@, \"powerWatts\": %@, \"wakeupsPerSec\": %@, \"gpuPercent\": %@, \"commandLine\": %@",
            jsonNum([p hasPower] ? [p powerScore] : NAN, 2),
            jsonNum(watts, 2),
            jsonNum([p hasPower] ? [p wakeupsPerSec] : NAN, 1),
            jsonNum([p hasGPUActivity] ? [p gpuPercent] : NAN, 2),
            jsonEscape(needs & LANeedCommands ? [p commandLine] : nil)];
        [j appendString:@"}"];
    }
    [j appendString:limit ? @"\n  ]\n}\n" : @"]\n}\n"];
    return j;
}

@end

#include "Outline.inc"
