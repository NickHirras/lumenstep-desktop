// SPDX-License-Identifier: GPL-2.0-or-later
#ifndef _GNU_SOURCE
#define _GNU_SOURCE
#endif
#import "ProcSampler.h"
#import "ProcessSource.h"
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
#include <sys/un.h>
#include <sys/utsname.h>
#include <time.h>
#include <unistd.h>

// Looked up once for each sample, which reads hundreds of files under it.
static const char *scanRoot = "/proc";

static unsigned long long sumCpuTicks(const LACpuTicks *t) {
    return t->user + t->nice + t->system + t->idle +
           t->iowait + t->irq + t->softirq + t->steal;
}

static BOOL parseCpuLine(const char *line, LACpuTicks *out) {
    memset(out, 0, sizeof(*out));
    const char *p = line;
    while (*p && !isspace((unsigned char)*p)) p++;
    int n = sscanf(p, " %llu %llu %llu %llu %llu %llu %llu %llu",
                   &out->user, &out->nice, &out->system, &out->idle,
                   &out->iowait, &out->irq, &out->softirq, &out->steal);
    return n >= 4;
}

static void pushHistory(double *arr, NSUInteger count, double val) {
    if (count < LA_HISTORY_MAX) {
        arr[count] = val;
    } else {
        memmove(arr, arr + 1, sizeof(double) * (LA_HISTORY_MAX - 1));
        arr[LA_HISTORY_MAX - 1] = val;
    }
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
static pid_t parentOf(pid_t pid) {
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
        pid = parentOf(pid);
        if (pid == candidate) return YES;
    }
    return NO;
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
    if (outSecs) *outSecs = val * scale;
    return YES;
}

static NSString *trimmedFieldValue(const char *s) {
    NSString *str = [NSString stringWithUTF8String:s];
    if (!str) return nil;
    NSString *t = [str stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    return [t length] ? t : nil;
}

@implementation LAProcessEntry
- (BOOL)holdsSession {
    if (groupMemberCount > 0 || pid <= 1 || pid == getpid()) return NO;
    pid_t compositor = compositorPID();
    return pid == compositor || isAncestor(pid,getpid()) || (compositor > 1 && isAncestor(pid,compositor));
}
- (NSString *)identity {
    if (groupMemberCount > 0) {
        return [NSString stringWithFormat:@"group:%@", [self appGroup]];
    }
    return [NSString stringWithFormat:@"%d:%llu", pid, startTimeTicks];
}

- (NSString *)signalRestriction {
    if (groupMemberCount > 0) return @"Expand this group or switch to Flat/Tree view to control individual processes.";
    if (pid <= 1) return @"This process runs the whole computer, so it can’t be stopped here.";
    if (pid == getpid()) return @"Use Ctrl+Q to quit Activity Monitor.";
    if (uid != getuid()) return @"Only your own processes can be stopped.";
    if (stateChar == 'Z' || stateChar == 'X') return @"This process has already exited.";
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
        !sameName(name,processName(start+1,end-start-1),end-start-1)) return NO;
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


- (id)initWithPID:(int)aPid
             ppid:(int)aPpid
              uid:(unsigned int)aUid
             user:(NSString *)aUser
             name:(NSString *)aName
      commandLine:(NSString *)aCmd
         appGroup:(NSString *)aAppGroup
       cgroupUnit:(NSString *)aCgroupUnit
        stateChar:(char)aState
        niceValue:(NSInteger)aNice
          threads:(NSInteger)aThreads
       cpuPercent:(double)aCpu
   cpuTimeSeconds:(double)aCpuTime
         rssBytes:(unsigned long long)aRss
       vsizeBytes:(unsigned long long)aVsize
        swapBytes:(unsigned long long)aSwap
       memPercent:(double)aMemPct
   startTimeTicks:(unsigned long long)aStart
        hasIORate:(BOOL)aHasIO
ioReadBytesPerSec:(double)aIoRead
ioWriteBytesPerSec:(double)aIoWrite
         hasPower:(BOOL)aHasPower
       powerScore:(double)aPowerScore
       powerWatts:(double)aPowerWatts
         powerCPU:(double)aPowerCPU
         powerGPU:(double)aPowerGPU
      powerWakeup:(double)aPowerWakeup
          powerIO:(double)aPowerIO
    wakeupsPerSec:(double)aWakeups
   hasGPUActivity:(BOOL)aHasGPU
       gpuPercent:(double)aGpuPct
        treeDepth:(NSUInteger)aDepth
    treeLastChild:(BOOL)aLastChild
 groupMemberCount:(NSUInteger)aGroupCount
  groupMemberPIDs:(NSArray *)aGroupPIDs {
    self = [super init];
    if (!self) return nil;
    pid = aPid;
    ppid = aPpid;
    uid = aUid;
    user = [aUser copy];
    name = [aName copy];
    commandLine = [aCmd copy];
    appGroup = [aAppGroup copy];
    cgroupUnit = [aCgroupUnit copy];
    stateChar = aState;
    niceValue = aNice;
    threads = aThreads;
    cpuPercent = aCpu;
    cpuTimeSeconds = aCpuTime;
    rssBytes = aRss;
    vsizeBytes = aVsize;
    swapBytes = aSwap;
    memPercent = aMemPct;
    startTimeTicks = aStart;
    hasIORate = aHasIO;
    ioReadBytesPerSec = aIoRead;
    ioWriteBytesPerSec = aIoWrite;
    hasPower = aHasPower;
    powerScore = aPowerScore;
    powerWatts = aPowerWatts;
    powerCPU = aPowerCPU;
    powerGPU = aPowerGPU;
    powerWakeup = aPowerWakeup;
    powerIO = aPowerIO;
    wakeupsPerSec = aWakeups;
    hasGPUActivity = aHasGPU;
    gpuPercent = aGpuPct;
    treeDepth = aDepth;
    treeLastChild = aLastChild;
    groupMemberCount = aGroupCount;
    groupMemberPIDs = [aGroupPIDs copy];
    return self;
}

- (void)dealloc {
    [user release];
    [name release];
    [commandLine release];
    [appGroup release];
    [cgroupUnit release];
    [groupMemberPIDs release];
    [drmFDs release];
    [super dealloc];
}

- (int)pid { return pid; }
- (int)ppid { return ppid; }
- (unsigned int)uid { return uid; }
- (NSString *)user { return user ?: @"—"; }
- (NSString *)name { return name ?: @"(unknown)"; }
- (NSString *)commandLine { return [commandLine length] ? commandLine : (name ?: @""); }
- (NSString *)appGroup { return [appGroup length] ? appGroup : [self name]; }
- (NSString *)cgroupUnit { return cgroupUnit; }
- (char)stateChar { return stateChar; }
- (NSInteger)niceValue { return niceValue; }
- (NSInteger)threads { return threads; }
- (double)cpuPercent { return cpuPercent; }
- (double)cpuTimeSeconds { return cpuTimeSeconds; }
- (unsigned long long)rssBytes { return rssBytes; }
- (unsigned long long)vsizeBytes { return vsizeBytes; }
- (unsigned long long)swapBytes { return swapBytes; }
- (double)memPercent { return memPercent; }
- (unsigned long long)startTimeTicks { return startTimeTicks; }
- (BOOL)hasIORate { return hasIORate; }
- (double)ioReadBytesPerSec { return ioReadBytesPerSec; }
- (double)ioWriteBytesPerSec { return ioWriteBytesPerSec; }
- (double)ioTotalBytesPerSec { return hasIORate ? (ioReadBytesPerSec + ioWriteBytesPerSec) : 0.0; }
- (BOOL)hasPower { return hasPower; }
- (double)powerScore { return powerScore; }
- (double)powerWatts { return powerWatts; }
- (double)powerCPU { return powerCPU; }
- (double)powerGPU { return powerGPU; }
- (double)powerWakeup { return powerWakeup; }
- (double)powerIO { return powerIO; }
- (double)wakeupsPerSec { return wakeupsPerSec; }
- (BOOL)hasGPUActivity { return hasGPUActivity; }
- (double)gpuPercent { return gpuPercent; }

+ (NSString *)formatPowerScore:(double)score watts:(double)watts available:(BOOL)available {
    if (!available || !isfinite(score) || score < 0.05) return @"—";
    if (isfinite(watts) && watts >= 0.0) {
        if (watts < 0.05) return @"<0.1 W";
        return [NSString stringWithFormat:@"~%.1f W", watts];
    }
    if (score >= 100.0) return [NSString stringWithFormat:@"%.0f", score];
    return [NSString stringWithFormat:@"%.1f", score];
}

- (NSString *)formattedPower {
    return [LAProcessEntry formatPowerScore:powerScore watts:powerWatts available:hasPower];
}

- (NSString *)formattedPowerDetail {
    if (!hasPower || !isfinite(powerScore)) return @"—";
    if (powerScore < 0.05) return @"Idle";
    NSString *impact = powerScore >= 100.0
        ? [NSString stringWithFormat:@"Impact %.0f", powerScore]
        : [NSString stringWithFormat:@"Impact %.1f", powerScore];
    if (isfinite(powerWatts) && powerWatts >= 0.0) {
        NSString *wStr = powerWatts < 0.05 ? @"<0.1 W" : [NSString stringWithFormat:@"~%.1f W", powerWatts];
        return [NSString stringWithFormat:@"%@ · %@", wStr, impact];
    }
    return impact;
}

- (NSString *)formattedPowerBreakdown {
    if (!hasPower || !isfinite(powerScore) || powerScore < 0.05) return nil;
    double sum = MAX(0.0, powerCPU) + MAX(0.0, powerGPU) + MAX(0.0, powerWakeup) + MAX(0.0, powerIO);
    if (sum <= 0.0) return nil;
    const char *labels[] = {"CPU", "GPU", "Wakeups", "I/O"};
    double vals[] = {MAX(0.0, powerCPU), MAX(0.0, powerGPU), MAX(0.0, powerWakeup), MAX(0.0, powerIO)};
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

+ (double)parseDRMEngineSecondsFromFDInfo:(const char *)text
                                   driver:(NSString **)outDriver
                                 clientID:(NSString **)outClientID
                                   hasDRM:(BOOL *)outHasDRM {
    if (outDriver) *outDriver = nil;
    if (outClientID) *outClientID = nil;
    if (outHasDRM) *outHasDRM = NO;
    if (!text || !*text) return 0.0;

    NSString *drv = nil;
    NSString *cid = nil;
    BOOL hasDRM = NO;
    double engineSecs = 0.0;

    const char *p = text;
    while (*p) {
        const char *nl = strchr(p, '\n');
        size_t len = nl ? (size_t)(nl - p) : strlen(p);
        char line[256];
        size_t copyLen = MIN(len, sizeof(line) - 1);
        memcpy(line, p, copyLen);
        line[copyLen] = '\0';

        if (strncmp(line, "drm-driver:", 11) == 0) {
            NSString *val = trimmedFieldValue(line + 11);
            if (val) { drv = val; hasDRM = YES; }
        } else if (strncmp(line, "drm-client-id:", 14) == 0) {
            NSString *val = trimmedFieldValue(line + 14);
            if (val) cid = val;
        } else if (strncmp(line, "drm-engine-", 11) == 0 &&
                   strncmp(line + 11, "capacity-", 9) != 0) {
            const char *colon = strchr(line + 11, ':');
            if (colon) {
                double sec = 0.0;
                if (parseDRMEngineSeconds(colon + 1, &sec)) {
                    engineSecs += sec;
                    hasDRM = YES;
                }
            }
        }
        if (!nl) break;
        p = nl + 1;
    }
    if (outDriver) *outDriver = drv;
    if (outClientID) *outClientID = cid;
    if (outHasDRM) *outHasDRM = hasDRM;
    return engineSecs;
}

+ (void)attributePowerWatts:(double)batteryDrainWatts
                discharging:(BOOL)discharging
                toProcesses:(NSArray *)entries {
    // Platform/display/idle baseline prevents a single nearly-idle process from
    // claiming the entire laptop's battery draw.
    static const double kPowerBaselineScore = 25.0;
    BOOL canAttribute = discharging && isfinite(batteryDrainWatts) && batteryDrainWatts > 0.05;
    double totalScore = 0.0;
    if (canAttribute) {
        for (LAProcessEntry *e in entries) {
            if (e->hasPower && isfinite(e->powerScore) && e->powerScore > 0.0) {
                totalScore += e->powerScore;
            }
        }
    }
    double denom = totalScore + kPowerBaselineScore;
    for (LAProcessEntry *e in entries) {
        if (canAttribute && e->hasPower) {
            e->powerWatts = (e->powerScore > 0.0)
                ? (batteryDrainWatts * (e->powerScore / denom))
                : 0.0;
        } else {
            e->powerWatts = NAN;
        }
    }
}

- (NSUInteger)treeDepth { return treeDepth; }
- (BOOL)treeLastChild { return treeLastChild; }
- (BOOL)isGroup { return groupMemberCount > 0; }
- (NSUInteger)groupMemberCount { return groupMemberCount; }
- (NSArray *)groupMemberPIDs { return groupMemberPIDs; }

- (LAProcessEntry *)copyWithTreeDepth:(NSUInteger)depth lastChild:(BOOL)last {
    return [[LAProcessEntry alloc]
        initWithPID:pid
               ppid:ppid
                uid:uid
               user:user
               name:name
        commandLine:commandLine
           appGroup:appGroup
         cgroupUnit:cgroupUnit
          stateChar:stateChar
          niceValue:niceValue
            threads:threads
         cpuPercent:cpuPercent
     cpuTimeSeconds:cpuTimeSeconds
           rssBytes:rssBytes
         vsizeBytes:vsizeBytes
          swapBytes:swapBytes
         memPercent:memPercent
     startTimeTicks:startTimeTicks
          hasIORate:hasIORate
  ioReadBytesPerSec:ioReadBytesPerSec
 ioWriteBytesPerSec:ioWriteBytesPerSec
           hasPower:hasPower
         powerScore:powerScore
         powerWatts:powerWatts
           powerCPU:powerCPU
           powerGPU:powerGPU
        powerWakeup:powerWakeup
            powerIO:powerIO
      wakeupsPerSec:wakeupsPerSec
     hasGPUActivity:hasGPUActivity
         gpuPercent:gpuPercent
          treeDepth:depth
      treeLastChild:last
   groupMemberCount:groupMemberCount
    groupMemberPIDs:groupMemberPIDs];
}

- (NSString *)stateLabel {
    switch (stateChar) {
        case 'R': return @"Running";
        case 'S': return @"Sleeping";
        case 'D': return @"Disk Wait";
        case 'Z': return @"Zombie";
        case 'T': return @"Stopped";
        case 't': return @"Tracing";
        case 'I': return @"Idle";
        default: return [NSString stringWithFormat:@"State %c", stateChar ? stateChar : '?'];
    }
}

- (NSString *)formattedCPUTime {
    unsigned long long totalTenths = (unsigned long long)(cpuTimeSeconds * 10.0);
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

static BOOL counter(NSString *device, NSString *key, unsigned long long *value) {
    const char *text = [attribute(device,key) UTF8String];
    if (!text || !isdigit((unsigned char)*text)) return NO;
    char *end;
    errno = 0;
    unsigned long long number = strtoull(text,&end,10);
    if (errno || *end) return NO;
    *value = number;
    return YES;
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

@implementation LAGPU
+ (NSArray *)sampleCards:(NSArray *)previous historyCount:(NSUInteger)count append:(BOOL)append {
    NSFileManager *files = [NSFileManager defaultManager];
    NSString *root = @"/sys/class/drm";
    const char *sysEnv = getenv("LUMEN_ACTIVITY_SYS_ROOT");
    if (sysEnv && sysEnv[0] != '\0') {
        NSString *custom = [[NSString stringWithUTF8String:sysEnv] stringByAppendingPathComponent:@"class/drm"];
        BOOL isDir = NO;
        if ([files fileExistsAtPath:custom isDirectory:&isDir] && isDir) {
            root = custom;
        }
    }
    NSArray *entries = [files contentsOfDirectoryAtPath:root error:NULL];
    NSMutableArray *cards = [NSMutableArray array];
    for (NSString *entry in [entries sortedArrayUsingSelector:@selector(compare:)]) {
        const char *node = [entry UTF8String];
        if (strncmp(node,"card",4) || !node[4] || strspn(node+4,"0123456789")!=strlen(node+4)) continue;
        NSString *device = [[root stringByAppendingPathComponent:entry] stringByAppendingPathComponent:@"device"];
        struct stat info;
        if (stat([device fileSystemRepresentation],&info)) continue;
        if (![files fileExistsAtPath:[device stringByAppendingPathComponent:@"gpu_busy_percent"]] &&
            ![files fileExistsAtPath:[device stringByAppendingPathComponent:@"mem_info_vram_used"]]) continue;

        LAGPU *gpu = [[[LAGPU alloc] init] autorelease];
        gpu->deviceInode = info.st_ino;
        // A newly attached device can reuse a card number. Only inherit
        // readings from the same kernel device, padding earlier slots with gaps.
        LAGPU *old = nil;
        for (LAGPU *candidate in previous)
            if (candidate->deviceInode == gpu->deviceInode) { old = candidate; break; }
        for (NSUInteger i=0; i<count; i++) {
            gpu->histBusy[i] = old ? old->histBusy[i] : NAN;
            gpu->histVRAM[i] = old ? old->histVRAM[i] : NAN;
            gpu->histTemp[i] = old ? old->histTemp[i] : NAN;
        }
        gpu->name = [[NSString alloc] initWithFormat:@"GPU %s",node+4];
        gpu->model = [(old ? old->model : gpuModel(device)) retain];

        // Reading a busy counter can wake a runtime-suspended discrete GPU.
        NSString *state = attribute(device,@"power/runtime_status");
        gpu->suspended = [state isEqual:@"suspended"] || [state isEqual:@"suspending"];
        gpu->utilization = gpu->vramPercent = NAN;
        gpu->tempEdgeCelsius = gpu->tempHotspotCelsius = gpu->tempMemCelsius = NAN;
        gpu->fanRPM = gpu->powerWatts = gpu->coreClockMHz = gpu->memClockMHz = NAN;
        BOOL skipSensors = gpu->suspended || [state isEqual:@"resuming"];
        if (!skipSensors) {
            unsigned long long busy;
            if (counter(device,@"gpu_busy_percent",&busy) && busy <= 100) gpu->utilization = busy;
            if (counter(device,@"mem_info_vram_total",&gpu->vramTotal) && gpu->vramTotal &&
                counter(device,@"mem_info_vram_used",&gpu->vramUsed) && gpu->vramUsed <= gpu->vramTotal)
                gpu->vramPercent = 100.0*gpu->vramUsed/gpu->vramTotal;
        }
        [LASystemTelemetry sampleGPUDevice:device
                                 suspended:skipSensors
                                  tempEdge:&gpu->tempEdgeCelsius
                               tempHotspot:&gpu->tempHotspotCelsius
                                   tempMem:&gpu->tempMemCelsius
                                    fanRPM:&gpu->fanRPM
                                powerWatts:&gpu->powerWatts
                              coreClockMHz:&gpu->coreClockMHz
                               memClockMHz:&gpu->memClockMHz];
        if (append) {
            pushHistory(gpu->histBusy,count,gpu->utilization);
            pushHistory(gpu->histVRAM,count,gpu->vramPercent);
            pushHistory(gpu->histTemp,count,[gpu primaryTempCelsius]);
        }
        [cards addObject:gpu];
    }
    return cards;
}
- (void)dealloc { [name release]; [model release]; [super dealloc]; }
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
- (const double *)historyUtilization { return histBusy; }
- (const double *)historyVRAM { return histVRAM; }
- (const double *)historyTemp { return histTemp; }
@end

@interface LAProcSampler ()
- (void)ensureCoreBuffers:(NSUInteger)needed;
- (void)sampleNow:(LAProcSampler *)previous;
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
    unsigned long long s = (unsigned long long)(seconds > 0 ? seconds : 0);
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
    self = [super init];
    if (!self) return nil;
    clockTicksPerSec = sysconf(_SC_CLK_TCK);
    if (clockTicksPerSec <= 0) clockTicksPerSec = 100;
    pageSizeBytes = sysconf(_SC_PAGESIZE);
    if (pageSizeBytes <= 0) pageSizeBytes = 4096;
    currentUid = (unsigned int)getuid();
    if (LAMadeUpProcesses()) {
        clockTicksPerSec = LAReadingNumber("tick",clockTicksPerSec);
        pageSizeBytes = LAReadingNumber("page",pageSizeBytes);
    }

    uidCache = [[NSMutableDictionary alloc] init];
    processes = [[NSArray alloc] init];
    cpuIdlePercent = 100.0;

    if (previous) {
        cpuModel = [previous->cpuModel retain];
        kernelRelease = [previous->kernelRelease retain];
        hostname = [previous->hostname retain];
        hasPreviousSample = previous->hasPreviousSample;
        prevTotalTicks = previous->prevTotalTicks;
        coreCount = previous->coreCount;
        [self ensureCoreBuffers:coreCount];
        if (coreCount) {
            memcpy(prevCoreTicks, previous->prevCoreTicks, coreCount * sizeof(LACpuTicks));
            if (previous->coreHistory && coreHistory) {
                memcpy(coreHistory, previous->coreHistory, coreCount * LA_HISTORY_MAX * sizeof(double));
            }
        }
        sampleTimestamp = previous->sampleTimestamp;
        [uidCache setDictionary:previous->uidCache];
        sampleCount = previous->sampleCount;
        historyCount = previous->historyCount;
        for (NSUInteger i = 0; i < historyCount; i++) {
            histCpuUser[i] = previous->histCpuUser[i];
            histCpuSys[i] = previous->histCpuSys[i];
            histCpuIO[i] = previous->histCpuIO[i];
            histCpuTotal[i] = previous->histCpuTotal[i];
            histMemPct[i] = previous->histMemPct[i];
            histSwapPct[i] = previous->histSwapPct[i];
        }
    } else [self readStaticSystemInfo];
    [self sampleNow:previous];
    return self;
}

- (void)dealloc {
    free(prevCoreTicks);
    free(corePercents);
    free(coreHistory);
    [knownProcesses release];
    [uidCache release];
    [cpuModel release];
    [kernelRelease release];
    [hostname release];
    [gpus release];
    [telemetry release];
    [processes release];
    [super dealloc];
}

- (NSString *)usernameForUid:(unsigned int)uid {
    NSNumber *key = [NSNumber numberWithUnsignedInt:uid];
    NSString *cached = [uidCache objectForKey:key];
    if (cached) return cached;
    struct passwd record, *pw = NULL;
    char storage[16384], made[256], fact[32];
    const char *found = NULL;
    if (LAMadeUpProcesses()) {
        snprintf(fact,sizeof(fact),"user %u",uid);
        if (LAReadingFact(fact,made,sizeof(made))) found = made;
    } else {
        getpwuid_r((uid_t)uid,&record,storage,sizeof(storage),&pw);
        if (pw) found = pw->pw_name;
    }
    NSString *name = found ? [NSString stringWithUTF8String:found]
        : [NSString stringWithFormat:@"%u", uid];
    if (!name) return [key stringValue];
    [uidCache setObject:name forKey:key];
    return name;
}

- (void)ensureCoreBuffers:(NSUInteger)needed {
    if (needed <= coreCapacity) return;
    NSUInteger newCap = MAX(needed, MAX(coreCapacity*2,4U));
    LACpuTicks *newPrev = (LACpuTicks *)calloc(newCap, sizeof(LACpuTicks));
    double *newPct = (double *)calloc(newCap, sizeof(double));
    double *newHist = (double *)malloc(newCap * LA_HISTORY_MAX * sizeof(double));
    for (NSUInteger i = 0; i < newCap * LA_HISTORY_MAX; i++) {
        newHist[i] = NAN;
    }
    if (prevCoreTicks && coreCapacity > 0) {
        memcpy(newPrev, prevCoreTicks, sizeof(LACpuTicks) * coreCapacity);
    }
    if (corePercents && coreCapacity > 0) {
        memcpy(newPct, corePercents, sizeof(double) * coreCapacity);
    }
    if (coreHistory && coreCapacity > 0) {
        memcpy(newHist, coreHistory, sizeof(double) * coreCapacity * LA_HISTORY_MAX);
    }
    free(prevCoreTicks);
    free(corePercents);
    free(coreHistory);
    prevCoreTicks = newPrev;
    corePercents = newPct;
    coreHistory = newHist;
    coreCapacity = newCap;
}

- (unsigned long long)sampleCPU {
    FILE *f = LAOpenSystemFile("stat");
    if (!f) return 0;

    LACpuTicks curTotal;
    memset(&curTotal, 0, sizeof(curTotal));
    BOOL gotTotal = NO;
    NSUInteger seenCores = 0;
    unsigned long long deltaTotal = 0;

    char line[512];
    while (fgets(line, sizeof(line), f)) {
        if (strncmp(line, "cpu ", 4) == 0) {
            gotTotal = parseCpuLine(line, &curTotal);
        } else if (strncmp(line, "cpu", 3) == 0 && isdigit((unsigned char)line[3])) {
            unsigned long idx = strtoul(line + 3, NULL, 10);
            if (idx < 512) {
                [self ensureCoreBuffers:(NSUInteger)idx + 1];
                LACpuTicks ct;
                if (parseCpuLine(line, &ct)) {
                    if (hasPreviousSample && idx < coreCount) {
                        unsigned long long prevSum = sumCpuTicks(&prevCoreTicks[idx]);
                        unsigned long long curSum = sumCpuTicks(&ct);
                        unsigned long long dt = (curSum > prevSum) ? (curSum - prevSum) : 0;
                        unsigned long long dIdle = (ct.idle + ct.iowait > prevCoreTicks[idx].idle + prevCoreTicks[idx].iowait)
                            ? ((ct.idle + ct.iowait) - (prevCoreTicks[idx].idle + prevCoreTicks[idx].iowait)) : 0;
                        if (dt > 0) {
                            double busy = (dt > dIdle) ? (double)(dt - dIdle) * 100.0 / (double)dt : 0.0;
                            corePercents[idx] = MIN(100.0, MAX(0.0, busy));
                        }
                    }
                    prevCoreTicks[idx] = ct;
                    if (idx + 1 > seenCores) seenCores = (NSUInteger)(idx + 1);
                }
            }
        }
    }
    fclose(f);

    if (seenCores > 0) coreCount = seenCores;
    if (gotTotal) {
        available = YES;
        if (hasPreviousSample) {
            unsigned long long prevSum = sumCpuTicks(&prevTotalTicks);
            unsigned long long curSum = sumCpuTicks(&curTotal);
            deltaTotal = (curSum > prevSum) ? (curSum - prevSum) : 0;
            if (deltaTotal > 0) {
                unsigned long long dUser = ((curTotal.user + curTotal.nice) > (prevTotalTicks.user + prevTotalTicks.nice))
                    ? ((curTotal.user + curTotal.nice) - (prevTotalTicks.user + prevTotalTicks.nice)) : 0;
                unsigned long long dSys = ((curTotal.system + curTotal.irq + curTotal.softirq + curTotal.steal) >
                                           (prevTotalTicks.system + prevTotalTicks.irq + prevTotalTicks.softirq + prevTotalTicks.steal))
                    ? ((curTotal.system + curTotal.irq + curTotal.softirq + curTotal.steal) -
                       (prevTotalTicks.system + prevTotalTicks.irq + prevTotalTicks.softirq + prevTotalTicks.steal)) : 0;
                unsigned long long dIO = (curTotal.iowait > prevTotalTicks.iowait)
                    ? (curTotal.iowait - prevTotalTicks.iowait) : 0;

                cpuUserPercent = MIN(100.0, (double)dUser * 100.0 / (double)deltaTotal);
                cpuSystemPercent = MIN(100.0, (double)dSys * 100.0 / (double)deltaTotal);
                cpuIOWaitPercent = MIN(100.0, (double)dIO * 100.0 / (double)deltaTotal);
                cpuTotalPercent = MIN(100.0, cpuUserPercent + cpuSystemPercent + cpuIOWaitPercent);
                cpuIdlePercent = MAX(0.0, 100.0 - cpuTotalPercent);
            }
        } else {
            cpuUserPercent = 0.0;
            cpuSystemPercent = 0.0;
            cpuIOWaitPercent = 0.0;
            cpuTotalPercent = 0.0;
            cpuIdlePercent = 100.0;
        }
        prevTotalTicks = curTotal;
    }
    return deltaTotal;
}

- (void)sampleMemory {
    FILE *f = LAOpenSystemFile("meminfo");
    if (!f) return;

    unsigned long long mTotal = 0, mFree = 0, mAvail = 0, mBuf = 0, mCached = 0;
    unsigned long long mReclaim = 0, mShmem = 0, sTotal = 0, sFree = 0;
    BOOL hasAvail = NO;

    char line[256];
    while (fgets(line, sizeof(line), f)) {
        unsigned long long kb = 0;
        if (sscanf(line, "MemTotal: %llu kB", &kb) == 1) mTotal = kb * 1024ULL;
        else if (sscanf(line, "MemFree: %llu kB", &kb) == 1) mFree = kb * 1024ULL;
        else if (sscanf(line, "MemAvailable: %llu kB", &kb) == 1) { mAvail = kb * 1024ULL; hasAvail = YES; }
        else if (sscanf(line, "Buffers: %llu kB", &kb) == 1) mBuf = kb * 1024ULL;
        else if (sscanf(line, "Cached: %llu kB", &kb) == 1) mCached = kb * 1024ULL;
        else if (sscanf(line, "SReclaimable: %llu kB", &kb) == 1) mReclaim = kb * 1024ULL;
        else if (sscanf(line, "Shmem: %llu kB", &kb) == 1) mShmem = kb * 1024ULL;
        else if (sscanf(line, "SwapTotal: %llu kB", &kb) == 1) sTotal = kb * 1024ULL;
        else if (sscanf(line, "SwapFree: %llu kB", &kb) == 1) sFree = kb * 1024ULL;
    }
    fclose(f);

    if (!hasAvail) {
        mAvail = mFree + mBuf + mCached + mReclaim;
    }
    memTotalBytes = mTotal;
    memFreeBytes = mFree;
    memAvailableBytes = mAvail;
    memBuffersBytes = mBuf;
    memCachedBytes = mCached;
    memReclaimableBytes = mReclaim;
    memSharedBytes = mShmem;
    memUsedBytes = (mTotal > mAvail) ? (mTotal - mAvail) : 0;
    swapTotalBytes = sTotal;
    swapUsedBytes = (sTotal > sFree) ? (sTotal - sFree) : 0;

    memUsedPercent = (memTotalBytes > 0) ? ((double)memUsedBytes * 100.0 / (double)memTotalBytes) : 0.0;
    swapUsedPercent = (swapTotalBytes > 0) ? ((double)swapUsedBytes * 100.0 / (double)swapTotalBytes) : 0.0;
}

- (void)sampleLoadAndUptime {
    FILE *f = LAOpenSystemFile("loadavg");
    if (f) {
        if (fscanf(f, "%lf %lf %lf", &load1, &load5, &load15) != 3) {
            load1 = load5 = load15 = 0.0;
        }
        fclose(f);
    }
    f = LAOpenSystemFile("uptime");
    if (f) {
        if (fscanf(f, "%lf", &uptimeSeconds) != 1) {
            uptimeSeconds = 0.0;
        }
        fclose(f);
    }
}

// One small file of a process, in one read. Hundreds are read for each sample,
// and a stream costs a buffer and two more system calls for every one.
static ssize_t readProcess(int pid, const char *file, char *buffer, size_t size) {
    char path[PATH_MAX];
    snprintf(path, sizeof(path), "%s/%d/%s", scanRoot, pid, file);
    int fd = open(path, O_RDONLY | O_CLOEXEC);
    if (fd < 0) return -1;
    ssize_t length = read(fd, buffer, size - 1);
    close(fd);
    buffer[MAX(0, length)] = 0;
    return length;
}
// The number after a line's name in such a file.
static BOOL numberIn(const char *text, const char *name, unsigned long long *value) {
    const char *line = strstr(text, name);
    if (!line) return NO;
    char *end = NULL;
    const char *start = line + strlen(name);
    *value = strtoull(start, &end, 10);
    return end != start;
}

static NSString *unescapeSystemdUnit(NSString *s) {
    if ([s rangeOfString:@"\\x2d"].location == NSNotFound) return s;
    return [s stringByReplacingOccurrencesOfString:@"\\x2d" withString:@"-"];
}

static NSString *extractCgroupUnit(int pid) {
    char buf[512];
    if (readProcess(pid, "cgroup", buf, sizeof(buf)) <= 0) return nil;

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

// Read DRM engine times (in seconds) keyed by unique "driver:clientId" for one
// process. Reuses cached DRM FD numbers across ticks so non-GPU processes incur
// zero extra syscalls on 7 of 8 samples, and rescans /proc/<pid>/fd on "again"
// or if any cached FD no longer points to a DRM client.
static NSDictionary *readProcessDRMClients(int pid, NSArray *cachedFDs, BOOL forceScan, NSArray **outFDs) {
    char buf[4096];
    char path[PATH_MAX];

    if (!forceScan && cachedFDs != nil) {
        if ([cachedFDs count] == 0) {
            if (outFDs) *outFDs = cachedFDs;
            return nil;
        }
        NSMutableDictionary *clients = [NSMutableDictionary dictionaryWithCapacity:[cachedFDs count]];
        BOOL allValid = YES;
        for (NSNumber *fdNum in cachedFDs) {
            int fdn = [fdNum intValue];
            snprintf(path, sizeof(path), "%s/%d/fdinfo/%d", scanRoot, pid, fdn);
            int fd = open(path, O_RDONLY | O_CLOEXEC);
            if (fd < 0) { allValid = NO; break; }
            ssize_t n = read(fd, buf, sizeof(buf) - 1);
            close(fd);
            if (n <= 0) { allValid = NO; break; }
            buf[n] = '\0';
            NSString *drv = nil, *cid = nil;
            BOOL hasDRM = NO;
            double secs = [LAProcessEntry parseDRMEngineSecondsFromFDInfo:buf
                                                                   driver:&drv
                                                                 clientID:&cid
                                                                   hasDRM:&hasDRM];
            if (!hasDRM) { allValid = NO; break; }
            NSString *key = [cid length]
                ? [NSString stringWithFormat:@"%@:%@", drv ?: @"", cid]
                : [NSString stringWithFormat:@"%d:fd:%d", pid, fdn];
            if (![clients objectForKey:key]) {
                [clients setObject:[NSNumber numberWithDouble:secs] forKey:key];
            }
        }
        if (allValid) {
            if (outFDs) *outFDs = cachedFDs;
            return [clients count] ? clients : nil;
        }
    }

    snprintf(path, sizeof(path), "%s/%d/fd", scanRoot, pid);
    DIR *fdd = opendir(path);
    if (!fdd) {
        if (outFDs) *outFDs = [NSArray array];
        return nil;
    }

    NSMutableArray *foundFDs = [NSMutableArray array];
    NSMutableDictionary *clients = [NSMutableDictionary dictionary];
    struct dirent *de;
    NSUInteger scanned = 0;
    while (scanned < 512 && [foundFDs count] < 16 && (de = readdir(fdd)) != NULL) {
        if (!isdigit((unsigned char)de->d_name[0])) continue;
        scanned++;
        int fdn = atoi(de->d_name);
        char linkPath[PATH_MAX], target[128];
        snprintf(linkPath, sizeof(linkPath), "%s/%d/fd/%d", scanRoot, pid, fdn);
        ssize_t tlen = readlink(linkPath, target, sizeof(target) - 1);
        if (tlen < 9) continue;
        target[tlen] = '\0';
        if (strncmp(target, "/dev/dri/", 9) != 0) continue;

        snprintf(path, sizeof(path), "%s/%d/fdinfo/%d", scanRoot, pid, fdn);
        int fd = open(path, O_RDONLY | O_CLOEXEC);
        if (fd < 0) continue;
        ssize_t n = read(fd, buf, sizeof(buf) - 1);
        close(fd);
        if (n <= 0) continue;
        buf[n] = '\0';

        NSString *drv = nil, *cid = nil;
        BOOL hasDRM = NO;
        double secs = [LAProcessEntry parseDRMEngineSecondsFromFDInfo:buf
                                                               driver:&drv
                                                             clientID:&cid
                                                               hasDRM:&hasDRM];
        if (!hasDRM) continue;

        NSString *key = [cid length]
            ? [NSString stringWithFormat:@"%@:%@", drv ?: @"", cid]
            : [NSString stringWithFormat:@"%d:fd:%d", pid, fdn];
        if ([clients objectForKey:key]) continue;
        [clients setObject:[NSNumber numberWithDouble:secs] forKey:key];
        [foundFDs addObject:[NSNumber numberWithInt:fdn]];
    }
    closedir(fdd);

    if (outFDs) *outFDs = [NSArray arrayWithArray:foundFDs];
    return [clients count] ? clients : nil;
}

- (void)sampleProcesses:(NSDictionary *)before cpuDelta:(unsigned long long)deltaTotalTicks
              deltaTime:(double)dt {
    DIR *dir = opendir(scanRoot);
    if (!dir) return;

    NSMutableArray *list = [NSMutableArray arrayWithCapacity:256];
    NSMutableDictionary *next = [NSMutableDictionary dictionaryWithCapacity:MAX([before count], 256)];
    NSMutableDictionary *entryClients = [NSMutableDictionary dictionary];
    NSMutableDictionary *clientOwner = [NSMutableDictionary dictionary];

    NSUInteger nRun = 0, nSleep = 0, nThreads = 0;

    struct dirent *ent;
    while ((ent = readdir(dir)) != NULL) {
        const char *dn = ent->d_name;
        if (!isdigit((unsigned char)dn[0])) continue;
        BOOL allDigits = YES;
        for (const char *c = dn; *c; c++) {
            if (!isdigit((unsigned char)*c)) { allDigits = NO; break; }
        }
        if (!allDigits) continue;

        int pid = atoi(dn);
        if (pid <= 0) continue;

        char statBuf[2048];
        if (readProcess(pid, "stat", statBuf, sizeof(statBuf)) <= 0) continue;

        // Handle comm names containing spaces or parentheses by matching the LAST ')'
        char *openP = strchr(statBuf, '(');
        char *closeP = strrchr(statBuf, ')');
        if (!openP || !closeP || closeP <= openP) continue;

        NSString *comm = processName(openP+1,closeP-openP-1);
        BOOL shortened = closeP-openP-1 >= 15;

        char state = '?';
        int ppid = 0, pgrp = 0, session = 0, ttyNr = 0, tpgid = 0;
        unsigned int flags = 0;
        unsigned long minflt = 0, cminflt = 0, majflt = 0, cmajflt = 0;
        unsigned long long utime = 0, stime = 0;
        long long cutime = 0, cstime = 0, priority = 0, niceVal = 0, numThreads = 1, itreal = 0;
        unsigned long long startTime = 0, vsize = 0;
        long rssPages = 0;

        int parsed = sscanf(closeP + 2,
            "%c %d %d %d %d %d %u %lu %lu %lu %lu %llu %llu %lld %lld %lld %lld %lld %lld %llu %llu %ld",
            &state, &ppid, &pgrp, &session, &ttyNr, &tpgid, &flags,
            &minflt, &cminflt, &majflt, &cmajflt,
            &utime, &stime, &cutime, &cstime, &priority, &niceVal, &numThreads, &itreal,
            &startTime, &vsize, &rssPages);
        if (parsed < 22) continue;

        unsigned int uid = UINT_MAX;
        unsigned long long swapBytes = 0;
        unsigned long long ctxtSwitches = 0;
        BOOL hasCtxt = NO;
        unsigned long long rssBytes = (rssPages > 0) ? ((unsigned long long)rssPages * (unsigned long long)pageSizeBytes) : 0;

        // The owner, what of it is swapped out, and main-thread context switches.
        // The first bytes of the file are the name, which may say anything but a
        // line of its own.
        char status[4096];
        if (readProcess(pid, "status", status, sizeof(status)) > 0) {
            unsigned long long number = 0, vol = 0, nonvol = 0;
            if (numberIn(status, "\nUid:", &number)) uid = (unsigned int)number;
            if (numberIn(status, "\nVmSwap:", &number)) swapBytes = number * 1024ULL;
            BOOL gotVol = numberIn(status, "\nvoluntary_ctxt_switches:", &vol);
            BOOL gotNonVol = numberIn(status, "\nnonvoluntary_ctxt_switches:", &nonvol);
            if (gotVol || gotNonVol) {
                ctxtSwitches = vol + nonvol;
                hasCtxt = YES;
            }
        }

        unsigned long long procTotal = utime + stime;
        NSString *procKey = [NSString stringWithFormat:@"%d:%llu", pid, startTime];
        // What a process was started as stays the same, unless it becomes another
        // program or moves to another unit. It is read again every eighth time.
        LAProcessEntry *known = [before objectForKey:procKey];
        BOOL again = !known || (sampleCount + (NSUInteger)pid) % 8 == 0 ||
            !sameName([known name],comm,closeP-openP-1);

        // NUL-separated
        NSString *cmdLine = again ? nil : [known commandLine];
        if (!again) comm = [known name];  // The history keeps one copy, not sixty.
        char cbuf[1024];
        ssize_t cn = again ? readProcess(pid, "cmdline", cbuf, sizeof(cbuf)) : 0;
        // During execve(), stat's comm updates briefly before mm->arg_start is set.
        for (int tries = 0; again && cn == 0 && vsize > 0 && state != 'Z' && state != 'X' && tries < 4; tries++) {
            usleep(500);
            cn = readProcess(pid, "cmdline", cbuf, sizeof(cbuf));
        }
        if (cn > 0) {
            BOOL cut = cn == (ssize_t)sizeof(cbuf)-1;
            while (cn > 0 && cbuf[cn - 1] == '\0') cn--;
            cbuf[cn] = '\0';
            // The whole of a name that was cut is in the program it was started
            // as, or in the script that program reads.
            char *program = cbuf, *script = cbuf+strlen(cbuf)+1;
            for (int n=0; shortened && n<2; n++) {
                char *word = n ? script : program;
                if (word >= cbuf+cn) break;
                char *slash = strrchr(word,'/');
                NSString *whole = processName(slash ? slash+1 : word,strlen(slash ? slash+1 : word));
                if ([whole length] <= 64 && [whole hasPrefix:comm]) { comm = whole; break; }
            }
            for (ssize_t i = 0; i < cn; i++) if (cbuf[i] == '\0') cbuf[i] = ' ';
            cbuf[cn] = '\0';
            cmdLine = readableText(cbuf,(size_t)cn,cut);
        }

        double cpuPct = 0.0;
        // Normalized 0..100% of total machine CPU capacity so process sum matches CPU gauge
        if (known && deltaTotalTicks > 0 && procTotal >= known->cpuTicks)
            cpuPct = MIN(100.0, (double)(procTotal - known->cpuTicks) * 100.0 / (double)deltaTotalTicks);

        double cpuSecs = (double)procTotal / (double)clockTicksPerSec;
        double memPct = (memTotalBytes > 0) ? ((double)rssBytes * 100.0 / (double)memTotalBytes) : 0.0;

        BOOL hasIORate = NO, hasIO = NO;
        unsigned long long rBytes = 0, wBytes = 0;
        double ioReadBps = 0.0, ioWriteBps = 0.0;
        NSDictionary *drmClients = nil;
        NSArray *drmFDs = nil;
        if (uid == currentUid) {
            char io[512];
            if (readProcess(pid, "io", io, sizeof(io)) > 0) {
                BOOL gotR = numberIn(io, "\nread_bytes:", &rBytes), gotW = numberIn(io, "\nwrite_bytes:", &wBytes);
                hasIO = gotR || gotW;
                if (hasIO && known && known->hasIOBytes && dt > 0.01) {
                    hasIORate = YES;
                    ioReadBps = rBytes >= known->readBytes ? (double)(rBytes - known->readBytes) / dt : 0;
                    ioWriteBps = wBytes >= known->writtenBytes ? (double)(wBytes - known->writtenBytes) / dt : 0;
                }
            }
            drmClients = readProcessDRMClients(pid, known ? known->drmFDs : nil, again, &drmFDs);
        }

        double wakeupsPerSec = 0.0;
        if (hasCtxt && known && known->hasCtxtSwitches && dt > 0.01 && ctxtSwitches >= known->ctxtSwitches) {
            wakeupsPerSec = (double)(ctxtSwitches - known->ctxtSwitches) / dt;
        }

        NSString *cgUnit = again ? extractCgroupUnit(pid) : [known cgroupUnit];
        NSString *appGrp = again ? deriveAppGroup(cgUnit, comm) : [known appGroup];

        if (state == 'R') nRun++;
        else if (state == 'S' || state == 'I') nSleep++;
        if (numThreads > 0) nThreads += (NSUInteger)numThreads;

        BOOL hasPower = (known != nil && dt > 0.01);
        double pCPU = 0.0, pGPU = 0.0, pWake = 0.0, pIO = 0.0;
        double pScore = 0.0;
        if (hasPower) {
            pScore = [LAProcessEntry powerScoreForCPUPercent:cpuPct
                                                       cores:coreCount
                                                  gpuPercent:0.0
                                               wakeupsPerSec:wakeupsPerSec
                                               ioBytesPerSec:hasIORate ? (ioReadBps + ioWriteBps) : 0.0
                                                      outCPU:&pCPU
                                                      outGPU:&pGPU
                                                   outWakeup:&pWake
                                                       outIO:&pIO];
        }

        LAProcessEntry *entry = [[[LAProcessEntry alloc]
            initWithPID:pid
                   ppid:ppid
                    uid:uid
                   user:uid == UINT_MAX ? @"Unknown" : [self usernameForUid:uid]
                   name:comm
            commandLine:cmdLine
               appGroup:appGrp
             cgroupUnit:cgUnit
              stateChar:state
              niceValue:(NSInteger)niceVal
                threads:(NSInteger)MAX(1LL, numThreads)
             cpuPercent:cpuPct
         cpuTimeSeconds:cpuSecs
               rssBytes:rssBytes
             vsizeBytes:vsize
              swapBytes:swapBytes
             memPercent:memPct
         startTimeTicks:startTime
              hasIORate:hasIORate
      ioReadBytesPerSec:ioReadBps
     ioWriteBytesPerSec:ioWriteBps
               hasPower:hasPower
             powerScore:pScore
             powerWatts:NAN
               powerCPU:pCPU
               powerGPU:pGPU
            powerWakeup:pWake
                powerIO:pIO
          wakeupsPerSec:wakeupsPerSec
         hasGPUActivity:NO
             gpuPercent:0.0
              treeDepth:0
          treeLastChild:NO
       groupMemberCount:0
        groupMemberPIDs:nil] autorelease];
        entry->cpuTicks = procTotal;
        entry->hasIOBytes = hasIO;
        entry->readBytes = rBytes;
        entry->writtenBytes = wBytes;
        entry->hasCtxtSwitches = hasCtxt;
        entry->ctxtSwitches = ctxtSwitches;
        entry->drmFDs = [drmFDs retain];
        if ([drmClients count]) {
            [entryClients setObject:drmClients forKey:procKey];
            for (NSString *ckey in drmClients) {
                LAProcessEntry *owner = [clientOwner objectForKey:ckey];
                if (!owner ||
                    startTime < [owner startTimeTicks] ||
                    (startTime == [owner startTimeTicks] && pid < [owner pid])) {
                    [clientOwner setObject:entry forKey:ckey];
                }
            }
        }
        [list addObject:entry];
        [next setObject:entry forKey:procKey];
    }
    closedir(dir);

    // Deduplicate inherited DRM client FDs across processes: only the earliest-
    // started process holding a (driver, client-id) pair is credited with its
    // GPU engine time, then fold GPU activity into powerScore.
    if ([entryClients count]) {
        for (NSString *procKey in entryClients) {
            LAProcessEntry *entry = [next objectForKey:procKey];
            if (!entry) continue;
            NSDictionary *clients = [entryClients objectForKey:procKey];
            double totalGpuSecs = 0.0;
            BOOL ownsClient = NO;
            for (NSString *ckey in clients) {
                if ([clientOwner objectForKey:ckey] == entry) {
                    totalGpuSecs += [[clients objectForKey:ckey] doubleValue];
                    ownsClient = YES;
                }
            }
            if (!ownsClient) continue;
            entry->hasGPUEngineSeconds = YES;
            entry->gpuEngineSeconds = totalGpuSecs;
            LAProcessEntry *known = [before objectForKey:procKey];
            if (known && known->hasGPUEngineSeconds && dt > 0.01) {
                double dGpu = (totalGpuSecs >= known->gpuEngineSeconds)
                    ? (totalGpuSecs - known->gpuEngineSeconds) : 0.0;
                double gPct = MIN(400.0, MAX(0.0, (dGpu / dt) * 100.0));
                double pCPU = 0.0, pGPU = 0.0, pWake = 0.0, pIO = 0.0;
                double pScore = [LAProcessEntry powerScoreForCPUPercent:[entry cpuPercent]
                                                                  cores:coreCount
                                                             gpuPercent:gPct
                                                          wakeupsPerSec:[entry wakeupsPerSec]
                                                          ioBytesPerSec:[entry ioTotalBytesPerSec]
                                                                 outCPU:&pCPU
                                                                 outGPU:&pGPU
                                                              outWakeup:&pWake
                                                                  outIO:&pIO];
                // Replace with updated GPU + power breakdown while preserving caches.
                LAProcessEntry *updated = [[[LAProcessEntry alloc]
                    initWithPID:[entry pid]
                           ppid:[entry ppid]
                            uid:[entry uid]
                           user:[entry user]
                           name:[entry name]
                    commandLine:[entry commandLine]
                       appGroup:[entry appGroup]
                     cgroupUnit:[entry cgroupUnit]
                      stateChar:[entry stateChar]
                      niceValue:[entry niceValue]
                        threads:[entry threads]
                     cpuPercent:[entry cpuPercent]
                 cpuTimeSeconds:[entry cpuTimeSeconds]
                       rssBytes:[entry rssBytes]
                     vsizeBytes:[entry vsizeBytes]
                      swapBytes:[entry swapBytes]
                     memPercent:[entry memPercent]
                 startTimeTicks:[entry startTimeTicks]
                      hasIORate:[entry hasIORate]
              ioReadBytesPerSec:[entry ioReadBytesPerSec]
             ioWriteBytesPerSec:[entry ioWriteBytesPerSec]
                       hasPower:YES
                     powerScore:pScore
                     powerWatts:NAN
                       powerCPU:pCPU
                       powerGPU:pGPU
                    powerWakeup:pWake
                        powerIO:pIO
                  wakeupsPerSec:[entry wakeupsPerSec]
                 hasGPUActivity:YES
                     gpuPercent:gPct
                      treeDepth:0
                  treeLastChild:NO
               groupMemberCount:0
                groupMemberPIDs:nil] autorelease];
                updated->cpuTicks = entry->cpuTicks;
                updated->hasIOBytes = entry->hasIOBytes;
                updated->readBytes = entry->readBytes;
                updated->writtenBytes = entry->writtenBytes;
                updated->hasCtxtSwitches = entry->hasCtxtSwitches;
                updated->ctxtSwitches = entry->ctxtSwitches;
                updated->hasGPUEngineSeconds = YES;
                updated->gpuEngineSeconds = totalGpuSecs;
                updated->drmFDs = [entry->drmFDs retain];
                NSUInteger idx = [list indexOfObjectIdenticalTo:entry];
                if (idx != NSNotFound) [list replaceObjectAtIndex:idx withObject:updated];
                [next setObject:updated forKey:procKey];
            }
        }
    }

    [knownProcesses release];
    knownProcesses = [next copy];
    [processes release];
    processes = [list copy];
    totalProcesses = [processes count];
    runningProcesses = nRun;
    sleepingProcesses = nSleep;
    totalThreads = nThreads;
}

- (void)sampleNow:(LAProcSampler *)previous {
    scanRoot = LAProcessRoot();
    double nowTs = LAReadingClock();
    double dt = (previous && previous->sampleTimestamp > 0.0) ? (nowTs - previous->sampleTimestamp) : 0.0;
    sampleTimestamp = nowTs;
    sampleWallTime = LAMadeUpProcesses() ? LAReadingNumber("wall",0)
        : [[NSDate date] timeIntervalSince1970];

    unsigned long long deltaTotal = [self sampleCPU];
    [self sampleMemory];
    [self sampleLoadAndUptime];
    [self sampleProcesses:previous ? previous->knownProcesses : nil cpuDelta:deltaTotal deltaTime:dt];

    available = available && memTotalBytes && totalProcesses;
    BOOL append = hasPreviousSample && deltaTotal;
    gpus = [[LAGPU sampleCards:[previous gpus] historyCount:historyCount append:append] copy];

    NSMutableSet *gpuInodes = [NSMutableSet setWithCapacity:[gpus count]];
    for (LAGPU *g in gpus) {
        if ([g deviceInode] != 0) {
            [gpuInodes addObject:[NSNumber numberWithUnsignedLongLong:[g deviceInode]]];
        }
    }
    telemetry = [[LASystemTelemetry sampleWithPrevious:[previous telemetry]
                                             gpuInodes:gpuInodes
                                          historyCount:historyCount
                                                append:append] retain];

    LAPowerStatus *pw = [telemetry power];
    BOOL discharging = pw && [pw hasBattery] && [pw batteryStatus] &&
        [[pw batteryStatus] caseInsensitiveCompare:@"Discharging"] == NSOrderedSame;
    [LAProcessEntry attributePowerWatts:(pw ? [pw batteryPowerWatts] : NAN)
                            discharging:discharging
                            toProcesses:processes];

    if (append) {
        if (coreHistory) {
            for (NSUInteger i = 0; i < coreCount; i++) {
                pushHistory(coreHistory + i * LA_HISTORY_MAX, historyCount, corePercents[i]);
            }
        }
        pushHistory(histCpuUser, historyCount, cpuUserPercent);
        pushHistory(histCpuSys, historyCount, cpuSystemPercent);
        pushHistory(histCpuIO, historyCount, cpuIOWaitPercent);
        pushHistory(histCpuTotal, historyCount, cpuTotalPercent);
        pushHistory(histMemPct, historyCount, memUsedPercent);
        pushHistory(histSwapPct, historyCount, swapUsedPercent);
        if (historyCount < LA_HISTORY_MAX) historyCount++;
    }
    hasPreviousSample = YES;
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
    if (outBytes) *outBytes = (unsigned long long)llround(val * mult);
    return YES;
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
    DIR *fdd = opendir(path);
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
    FILE *iof = fopen(path, "r");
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
    FILE *stf = fopen(path, "r");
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
    DIR *fdi = opendir(path);
    if (fdi) {
        NSMutableSet *seenClients = [NSMutableSet set];
        struct dirent *de;
        NSUInteger scanned = 0;
        while (scanned < 512 && (de = readdir(fdi)) != NULL) {
            if (de->d_name[0] == '.') continue;
            scanned++;
            char fdPath[PATH_MAX];
            snprintf(fdPath, sizeof(fdPath), "%s/%d/fdinfo/%s", root, pid, de->d_name);
            FILE *ff = fopen(fdPath, "r");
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
    return (index < coreCount && corePercents) ? corePercents[index] : 0.0;
}
- (const double *)historyForCoreAtIndex:(NSUInteger)index {
    return (index < coreCount && coreHistory) ? (coreHistory + index * LA_HISTORY_MAX) : NULL;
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

- (NSArray *)gpus { return gpus; }
- (LASystemTelemetry *)telemetry { return telemetry; }
- (NSUInteger)historyCount { return historyCount; }
- (const double *)historyCpuUser { return histCpuUser; }
- (const double *)historyCpuSys { return histCpuSys; }
- (const double *)historyCpuIO { return histCpuIO; }
- (const double *)historyCpuTotal { return histCpuTotal; }
- (const double *)historyMemPercent { return histMemPct; }
- (const double *)historySwapPercent { return histSwapPct; }
- (NSArray *)processes { return processes; }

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
    NSString *q = [[query ?: @"" stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]] lowercaseString];
    NSMutableArray *res = [NSMutableArray arrayWithCapacity:[processes count]];
    for (LAProcessEntry *p in processes) {
        if (scope == LAFilterMine && [p uid] != currentUid) continue;
        if (scope == LAFilterActive && [p cpuPercent] < 0.05 && [p gpuPercent] < 0.5 && [p stateChar] != 'R') continue;
        if ([q length]) {
            NSString *pidStr = [NSString stringWithFormat:@"%d", [p pid]];
            if ([q hasPrefix:@"pid:"]) {
                if ([[q substringFromIndex:4] isEqual:pidStr]) [res addObject:p];
                continue;
            }
            BOOL hit = ([[[p name] lowercaseString] rangeOfString:q].location != NSNotFound) ||
                       ([[[p appGroup] lowercaseString] rangeOfString:q].location != NSNotFound) ||
                       ([[[p commandLine] lowercaseString] rangeOfString:q].location != NSNotFound) ||
                       ([[[p user] lowercaseString] rangeOfString:q].location != NSNotFound) ||
                       ([pidStr rangeOfString:q].location != NSNotFound);
            if (!hit) continue;
        }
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
            double sumCpu = 0.0, sumCpuTime = 0.0, sumMemPct = 0.0;
            double sumIoRead = 0.0, sumIoWrite = 0.0;
            double sumPowerScore = 0.0, sumPowerWatts = 0.0;
            double sumPowerCPU = 0.0, sumPowerGPU = 0.0, sumPowerWake = 0.0, sumPowerIO = 0.0;
            double sumWakeups = 0.0, sumGpuPct = 0.0;
            BOOL anyIO = NO, anyRunning = NO, anyPower = NO, anyWatts = NO, anyGPU = NO;
            unsigned long long sumRss = 0, sumVsize = 0, sumSwap = 0;
            NSInteger sumThreads = 0;

            for (LAProcessEntry *m in members) {
                [pids addObject:[NSNumber numberWithInt:[m pid]]];
                if ([m cpuPercent] > [lead cpuPercent] ||
                    ([m cpuPercent] == [lead cpuPercent] && [m rssBytes] > [lead rssBytes]) ||
                    ([m cpuPercent] == [lead cpuPercent] && [m rssBytes] == [lead rssBytes] && [m pid] < [lead pid])) {
                    lead = m;
                }
                sumCpu += [m cpuPercent];
                sumCpuTime += [m cpuTimeSeconds];
                sumRss += [m rssBytes];
                sumVsize += [m vsizeBytes];
                sumSwap += [m swapBytes];
                sumMemPct += [m memPercent];
                sumThreads += [m threads];
                if ([m hasIORate]) {
                    anyIO = YES;
                    sumIoRead += [m ioReadBytesPerSec];
                    sumIoWrite += [m ioWriteBytesPerSec];
                }
                if ([m hasPower]) {
                    anyPower = YES;
                    sumPowerScore += [m powerScore];
                    sumPowerCPU += [m powerCPU];
                    sumPowerGPU += [m powerGPU];
                    sumPowerWake += [m powerWakeup];
                    sumPowerIO += [m powerIO];
                    sumWakeups += [m wakeupsPerSec];
                    if (isfinite([m powerWatts])) {
                        anyWatts = YES;
                        sumPowerWatts += [m powerWatts];
                    }
                }
                if ([m hasGPUActivity]) {
                    anyGPU = YES;
                    sumGpuPct += [m gpuPercent];
                }
                if ([m stateChar] == 'R') anyRunning = YES;
            }

            NSString *displayGrp = [groupDisplayName objectForKey:key];
            NSString *summaryCmd = [NSString stringWithFormat:@"%lu processes in %@",
                (unsigned long)[members count], displayGrp];
            LAProcessEntry *agg = [[[LAProcessEntry alloc]
                initWithPID:[lead pid]
                       ppid:[lead ppid]
                        uid:[lead uid]
                       user:[lead user]
                       name:displayGrp
                commandLine:summaryCmd
                   appGroup:displayGrp
                 cgroupUnit:[lead cgroupUnit]
                  stateChar:anyRunning ? 'R' : 'S'
                  niceValue:[lead niceValue]
                    threads:sumThreads
                 cpuPercent:MIN(100.0, sumCpu)
             cpuTimeSeconds:sumCpuTime
                   rssBytes:sumRss
                 vsizeBytes:sumVsize
                  swapBytes:sumSwap
                 memPercent:MIN(100.0, sumMemPct)
             startTimeTicks:[lead startTimeTicks]
                  hasIORate:anyIO
          ioReadBytesPerSec:sumIoRead
         ioWriteBytesPerSec:sumIoWrite
                   hasPower:anyPower
                 powerScore:sumPowerScore
                 powerWatts:anyWatts ? sumPowerWatts : NAN
                   powerCPU:sumPowerCPU
                   powerGPU:sumPowerGPU
                powerWakeup:sumPowerWake
                    powerIO:sumPowerIO
              wakeupsPerSec:sumWakeups
             hasGPUActivity:anyGPU
                 gpuPercent:MIN(400.0, sumGpuPct)
                  treeDepth:0
              treeLastChild:NO
           groupMemberCount:[members count]
            groupMemberPIDs:pids] autorelease];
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
static NSString *formatISO8601UTC(double wallTime) {
    time_t secs = (wallTime > 0.0) ? (time_t)wallTime : time(NULL);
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

- (NSString *)exportTextReportFahrenheit:(BOOL)useFahrenheit {
    NSMutableString *out = [NSMutableString stringWithCapacity:4096];
    [out appendFormat:@"LumenStep Activity Monitor Snapshot\n"];
    [out appendFormat:@"Timestamp: %@\n", formatISO8601UTC(sampleWallTime)];
    [out appendFormat:@"Host: %@ | Kernel: %@\n", hostname ?: @"—", kernelRelease ?: @"—"];
    [out appendFormat:@"CPU Model: %@ (%lu cores)\n", cpuModel ?: @"—", (unsigned long)coreCount];
    [out appendFormat:@"Uptime: %@ | Load: %.2f, %.2f, %.2f\n\n",
        [LAProcSampler formatUptime:uptimeSeconds], load1, load5, load15];

    [out appendFormat:@"CPU: %.1f%% total (user %.1f%%, system %.1f%%, I/O wait %.1f%%, idle %.1f%%)\n",
        cpuTotalPercent, cpuUserPercent, cpuSystemPercent, cpuIOWaitPercent, cpuIdlePercent];
    [out appendFormat:@"Memory: %@ / %@ (%.1f%%) | Available: %@ | Cache: %@ | Buffers: %@\n",
        [LAProcSampler formatBytes:memUsedBytes], [LAProcSampler formatBytes:memTotalBytes],
        memUsedPercent, [LAProcSampler formatBytes:memAvailableBytes],
        [LAProcSampler formatBytes:memCachedBytes], [LAProcSampler formatBytes:memBuffersBytes]];
    [out appendFormat:@"Swap: %@ / %@ (%.1f%%)\n",
        [LAProcSampler formatBytes:swapUsedBytes], [LAProcSampler formatBytes:swapTotalBytes], swapUsedPercent];
    [out appendFormat:@"Tasks: %lu total (%lu running, %lu sleeping, %lu threads)\n",
        (unsigned long)totalProcesses, (unsigned long)runningProcesses,
        (unsigned long)sleepingProcesses, (unsigned long)totalThreads];

    if ([gpus count]) {
        [out appendString:@"\nGPUs:\n"];
        for (LAGPU *g in gpus) {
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
                    [out appendFormat:@"  [Fan] %@: %.0f RPM (%.0f%%)\n", [fn label], [fn rpm], [fn pwmPercent]];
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
                [out appendFormat:@"  Battery: %@ %.0f%% | Power %@ | Remaining %@\n",
                    [pw batteryStatus] ?: @"—",
                    isfinite([pw batteryPercent]) ? [pw batteryPercent] : 0.0,
                    [LAPowerStatus formatWatts:[pw batteryPowerWatts]],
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
            [out appendFormat:@"\nDisk I/O: Read %@ | Write %@ | Busy %.1f%%\n",
                [LADiskStats formatRate:[dk readBytesPerSec]],
                [LADiskStats formatRate:[dk writeBytesPerSec]],
                [dk busyPercent]];
            for (LADiskDevice *d in [dk devices]) {
                [out appendFormat:@"  %@: Read %@ | Write %@ | Busy %.1f%%\n",
                    [d name], [LADiskStats formatRate:[d readBytesPerSec]],
                    [LADiskStats formatRate:[d writeBytesPerSec]], [d busyPercent]];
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
    [out appendFormat:@"\nTop %lu Processes (by CPU):\n", (unsigned long)limit];
    for (NSUInteger i = 0; i < limit; i++) {
        LAProcessEntry *p = [top objectAtIndex:i];
        [out appendFormat:@"  %6d  %-12s  %5.1f%%  %7s  %9s  %-9s  %@\n",
            [p pid], [[p user] UTF8String], [p cpuPercent],
            [[p formattedPower] UTF8String],
            [[LAProcSampler formatBytes:[p rssBytes]] UTF8String],
            [[p stateLabel] UTF8String], [p name]];
    }
    return out;
}

- (NSString *)exportJSONReport {
    NSMutableString *j = [NSMutableString stringWithCapacity:8192];
    [j appendString:@"{\n"];
    [j appendFormat:@"  \"timestamp\": %@,\n", jsonEscape(formatISO8601UTC(sampleWallTime))];
    [j appendFormat:@"  \"sampleWallTime\": %@,\n", jsonNum(sampleWallTime, 3)];
    [j appendFormat:@"  \"hostname\": %@,\n", jsonEscape(hostname)];
    [j appendFormat:@"  \"kernel\": %@,\n", jsonEscape(kernelRelease)];
    [j appendFormat:@"  \"cpuModel\": %@,\n", jsonEscape(cpuModel)];
    [j appendFormat:@"  \"uptimeSeconds\": %@,\n", jsonNum(uptimeSeconds, 2)];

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

    LAPowerStatus *pw = telemetry ? [telemetry power] : nil;
    [j appendString:@"  \"power\": {"];
    [j appendFormat:@"\"available\": %s, \"onAC\": %s, \"hasBattery\": %s, \"batteryStatus\": %@, ",
        [pw available] ? "true" : "false", [pw onAC] ? "true" : "false",
        [pw hasBattery] ? "true" : "false", jsonEscape([pw batteryStatus])];
    [j appendFormat:@"\"batteryPercent\": %@, \"batteryPowerWatts\": %@, \"batteryTempCelsius\": %@, ",
        jsonNum(pw ? [pw batteryPercent] : NAN, 2), jsonNum(pw ? [pw batteryPowerWatts] : NAN, 2),
        jsonNum(pw ? [pw batteryTempCelsius] : NAN, 2)];
    [j appendFormat:@"\"timeRemainingSeconds\": %@, \"packagePowerWatts\": %@, \"headlinePowerWatts\": %@, ",
        jsonNum(pw ? [pw timeRemainingSeconds] : NAN, 1), jsonNum(pw ? [pw packagePowerWatts] : NAN, 2),
        jsonNum(pw ? [pw headlinePowerWatts] : NAN, 2)];
    [j appendFormat:@"\"cpuFreqAvgMHz\": %@, \"cpuFreqMinMHz\": %@, \"cpuFreqMaxMHz\": %@, ",
        jsonNum(pw ? [pw cpuFreqAvgMHz] : NAN, 1), jsonNum(pw ? [pw cpuFreqMinMHz] : NAN, 1),
        jsonNum(pw ? [pw cpuFreqMaxMHz] : NAN, 1)];
    [j appendFormat:@"\"cpuGovernor\": %@, \"powerProfile\": %@, \"hasThrottleInfo\": %s, \"thermalThrottleCount\": %llu},\n",
        jsonEscape([pw cpuGovernor]), jsonEscape([pw powerProfile]),
        [pw hasThrottleInfo] ? "true" : "false", pw ? [pw thermalThrottleCount] : 0ULL];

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

    LAPressureStats *psi = telemetry ? [telemetry pressure] : nil;
    [j appendFormat:@"  \"pressure\": {\"available\": %s, \"summary\": %@, \"cpuSome10\": %@, \"cpuSome60\": %@, \"memSome10\": %@, \"memFull10\": %@, \"memSome60\": %@, \"ioSome10\": %@, \"ioFull10\": %@, \"ioSome60\": %@},\n",
        [psi available] ? "true" : "false", jsonEscape(psi ? [psi summaryLabel] : @"Unavailable"),
        jsonNum(psi ? [psi cpuSome10] : NAN, 2), jsonNum(psi ? [psi cpuSome60] : NAN, 2),
        jsonNum(psi ? [psi memSome10] : NAN, 2), jsonNum(psi ? [psi memFull10] : NAN, 2),
        jsonNum(psi ? [psi memSome60] : NAN, 2), jsonNum(psi ? [psi ioSome10] : NAN, 2),
        jsonNum(psi ? [psi ioFull10] : NAN, 2), jsonNum(psi ? [psi ioSome60] : NAN, 2)];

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
        [j appendFormat:@"\"pid\": %d, \"ppid\": %d, \"uid\": %u, \"user\": %@, \"name\": %@, \"appGroup\": %@, \"cgroupUnit\": %@, ",
            [p pid], [p ppid], [p uid], jsonEscape([p user]), jsonEscape([p name]),
            jsonEscape([p appGroup]), jsonEscape([p cgroupUnit])];
        [j appendFormat:@"\"state\": %@, \"threads\": %ld, \"nice\": %ld, \"cpuPercent\": %@, \"cpuTimeSeconds\": %@, ",
            jsonEscape([p stateLabel]), (long)[p threads], (long)[p niceValue],
            jsonNum([p cpuPercent], 2), jsonNum([p cpuTimeSeconds], 2)];
        [j appendFormat:@"\"rssBytes\": %llu, \"vsizeBytes\": %llu, \"swapBytes\": %llu, \"memPercent\": %@, ",
            [p rssBytes], [p vsizeBytes], [p swapBytes], jsonNum([p memPercent], 2)];
        [j appendFormat:@"\"ioReadBytesPerSec\": %@, \"ioWriteBytesPerSec\": %@, ",
            jsonNum([p hasIORate] ? [p ioReadBytesPerSec] : NAN, 2),
            jsonNum([p hasIORate] ? [p ioWriteBytesPerSec] : NAN, 2)];
        [j appendFormat:@"\"powerScore\": %@, \"powerWatts\": %@, \"wakeupsPerSec\": %@, \"gpuPercent\": %@, \"commandLine\": %@",
            jsonNum([p hasPower] ? [p powerScore] : NAN, 2),
            jsonNum([p hasPower] ? [p powerWatts] : NAN, 2),
            jsonNum([p hasPower] ? [p wakeupsPerSec] : NAN, 1),
            jsonNum([p hasGPUActivity] ? [p gpuPercent] : NAN, 2),
            jsonEscape([p commandLine])];
        [j appendString:@"}"];
    }
    [j appendString:limit ? @"\n  ]\n}\n" : @"]\n}\n"];
    return j;
}

@end
