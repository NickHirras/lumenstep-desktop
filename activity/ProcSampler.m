// SPDX-License-Identifier: GPL-2.0-or-later
#import "ProcSampler.h"
#include <ctype.h>
#include <errno.h>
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
#include <sys/utsname.h>
#include <unistd.h>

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

static NSString *processName(const char *start, size_t length) {
    NSString *name = [[[NSString alloc] initWithBytes:start length:length encoding:NSUTF8StringEncoding] autorelease];
    if (!name) name = [[[NSString alloc] initWithBytes:start length:length encoding:NSISOLatin1StringEncoding] autorelease];
    return displayName(name);
}

@implementation LAProcessEntry
- (NSString *)identity {
    return [NSString stringWithFormat:@"%d:%llu", pid, startTimeTicks];
}

- (NSString *)signalRestriction {
    if (pid <= 1) return @"The system manager is protected.";
    if (pid == getpid()) return @"Use Ctrl+Q to quit Activity Monitor.";
    if (uid != getuid()) return @"Only your own processes can be stopped.";
    if (stateChar == 'Z' || stateChar == 'X') return @"This process has already exited.";
    return nil;
}

- (BOOL)stillMatches {
    char path[64], buffer[2048];
    snprintf(path,sizeof(path),"/proc/%d/stat",pid);
    FILE *file = fopen(path,"r");
    if (!file) return NO;
    size_t n = fread(buffer,1,sizeof(buffer)-1,file);
    fclose(file);
    buffer[n] = 0;
    char *start = strchr(buffer,'('), *end = strrchr(buffer,')');
    if (!start || !end || end <= start || end[1] != ' ' || end[2] == 'Z' || end[2] == 'X' ||
        ![processName(start+1,end-start-1) isEqual:name]) return NO;
    // Field 3 follows the closing parenthesis. Field 22 is starttime.
    char *token = end+2;
    for (int field = 3; field < 22; field++) {
        token = strchr(token,' ');
        if (!token) return NO;
        token++;
    }
    if (!startTimeTicks || strtoull(token,NULL,10) != startTimeTicks) return NO;
    snprintf(path,sizeof(path),"/proc/%d/status",pid);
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
        stateChar:(char)aState
        niceValue:(NSInteger)aNice
          threads:(NSInteger)aThreads
       cpuPercent:(double)aCpu
   cpuTimeSeconds:(double)aCpuTime
         rssBytes:(unsigned long long)aRss
       vsizeBytes:(unsigned long long)aVsize
        swapBytes:(unsigned long long)aSwap
       memPercent:(double)aMemPct
   startTimeTicks:(unsigned long long)aStart {
    self = [super init];
    if (!self) return nil;
    pid = aPid;
    ppid = aPpid;
    uid = aUid;
    user = [aUser copy];
    name = [aName copy];
    commandLine = [aCmd copy];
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
    return self;
}

- (void)dealloc {
    [user release];
    [name release];
    [commandLine release];
    [super dealloc];
}

- (int)pid { return pid; }
- (int)ppid { return ppid; }
- (unsigned int)uid { return uid; }
- (NSString *)user { return user ?: @"—"; }
- (NSString *)name { return name ?: @"(unknown)"; }
- (NSString *)commandLine { return [commandLine length] ? commandLine : (name ?: @""); }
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

@implementation LAProcessReview
- (id)initWithEntry:(LAProcessEntry *)process signal:(int)number error:(NSString **)error {
    if (!(self = [super init])) return nil;
    handle = -1;
    NSString *failure = [process signalRestriction];
    if (!process || (number != SIGTERM && number != SIGKILL)) failure = @"Select a process first.";
    if (!failure) {
        handle = pidfd_open([process pid],0);
        if (handle < 0) failure = [NSString stringWithFormat:@"Cannot open process · %s",strerror(errno)];
        else if (![process stillMatches]) failure = @"Process changed or exited. Refresh and select again.";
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
    if (!failure && ![entry stillMatches]) failure = @"Process changed or exited. Refresh and select again.";
    if (!failure && pidfd_send_signal(handle,requested,NULL,0) != 0)
        failure = [NSString stringWithFormat:@"Could not signal PID %d · %s",[entry pid],strerror(errno)];
    close(handle);
    handle = -1;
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
nonVoluntarySwitches:(unsigned long long)aNonVol {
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
    return self;
}

- (void)dealloc {
    [exePath release];
    [cwdPath release];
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
        }
        gpu->name = [[NSString alloc] initWithFormat:@"GPU %s",node+4];
        gpu->model = [(old ? old->model : gpuModel(device)) retain];

        // Reading a busy counter can wake a runtime-suspended discrete GPU.
        NSString *state = attribute(device,@"power/runtime_status");
        gpu->suspended = [state isEqual:@"suspended"] || [state isEqual:@"suspending"];
        gpu->utilization = gpu->vramPercent = NAN;
        if (!gpu->suspended && ![state isEqual:@"resuming"]) {
            unsigned long long busy;
            if (counter(device,@"gpu_busy_percent",&busy) && busy <= 100) gpu->utilization = busy;
            if (counter(device,@"mem_info_vram_total",&gpu->vramTotal) && gpu->vramTotal &&
                counter(device,@"mem_info_vram_used",&gpu->vramUsed) && gpu->vramUsed <= gpu->vramTotal)
                gpu->vramPercent = 100.0*gpu->vramUsed/gpu->vramTotal;
        }
        if (append) {
            pushHistory(gpu->histBusy,count,gpu->utilization);
            pushHistory(gpu->histVRAM,count,gpu->vramPercent);
        }
        [cards addObject:gpu];
    }
    return cards;
}
- (void)dealloc { [name release]; [model release]; [super dealloc]; }
- (NSString *)name { return name; }
- (NSString *)model { return model; }
- (BOOL)suspended { return suspended; }
- (double)utilization { return utilization; }
- (double)vramPercent { return vramPercent; }
- (unsigned long long)vramUsed { return vramUsed; }
- (unsigned long long)vramTotal { return vramTotal; }
- (const double *)historyUtilization { return histBusy; }
- (const double *)historyVRAM { return histVRAM; }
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

    FILE *f = fopen("/proc/cpuinfo", "r");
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

    prevProcTicks = [[NSMutableDictionary alloc] init];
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
        if (coreCount) memcpy(prevCoreTicks,previous->prevCoreTicks,coreCount*sizeof(LACpuTicks));
        [prevProcTicks setDictionary:previous->prevProcTicks];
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
    [prevProcTicks release];
    [uidCache release];
    [cpuModel release];
    [kernelRelease release];
    [hostname release];
    [gpus release];
    [processes release];
    [super dealloc];
}

- (NSString *)usernameForUid:(unsigned int)uid {
    NSNumber *key = [NSNumber numberWithUnsignedInt:uid];
    NSString *cached = [uidCache objectForKey:key];
    if (cached) return cached;
    struct passwd record, *pw = NULL;
    char storage[16384];
    getpwuid_r((uid_t)uid,&record,storage,sizeof(storage),&pw);
    NSString *name = (pw && pw->pw_name)
        ? [NSString stringWithUTF8String:pw->pw_name]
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
    if (prevCoreTicks && coreCapacity > 0) {
        memcpy(newPrev, prevCoreTicks, sizeof(LACpuTicks) * coreCapacity);
    }
    if (corePercents && coreCapacity > 0) {
        memcpy(newPct, corePercents, sizeof(double) * coreCapacity);
    }
    free(prevCoreTicks);
    free(corePercents);
    prevCoreTicks = newPrev;
    corePercents = newPct;
    coreCapacity = newCap;
}

- (unsigned long long)sampleCPU {
    FILE *f = fopen("/proc/stat", "r");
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
    FILE *f = fopen("/proc/meminfo", "r");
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
    FILE *f = fopen("/proc/loadavg", "r");
    if (f) {
        if (fscanf(f, "%lf %lf %lf", &load1, &load5, &load15) != 3) {
            load1 = load5 = load15 = 0.0;
        }
        fclose(f);
    }
    f = fopen("/proc/uptime", "r");
    if (f) {
        if (fscanf(f, "%lf", &uptimeSeconds) != 1) {
            uptimeSeconds = 0.0;
        }
        fclose(f);
    }
}

- (void)sampleProcessesWithTotalCpuDelta:(unsigned long long)deltaTotalTicks {
    DIR *dir = opendir("/proc");
    if (!dir) return;

    NSMutableArray *list = [NSMutableArray arrayWithCapacity:256];
    NSMutableDictionary *nextProcTicks = [NSMutableDictionary dictionaryWithCapacity:256];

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

        char path[128];
        snprintf(path, sizeof(path), "/proc/%d/stat", pid);
        FILE *sf = fopen(path, "r");
        if (!sf) continue;
        char statBuf[2048];
        size_t nRead = fread(statBuf, 1, sizeof(statBuf) - 1, sf);
        fclose(sf);
        if (nRead == 0) continue;
        statBuf[nRead] = '\0';

        // Handle comm names containing spaces or parentheses by matching the LAST ')'
        char *openP = strchr(statBuf, '(');
        char *closeP = strrchr(statBuf, ')');
        if (!openP || !closeP || closeP <= openP) continue;

        NSString *comm = processName(openP+1,closeP-openP-1);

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
        unsigned long long rssBytes = (rssPages > 0) ? ((unsigned long long)rssPages * (unsigned long long)pageSizeBytes) : 0;

        // Read Uid & VmSwap from /proc/[pid]/status
        snprintf(path, sizeof(path), "/proc/%d/status", pid);
        FILE *stf = fopen(path, "r");
        if (stf) {
            char sline[256];
            while (fgets(sline, sizeof(sline), stf)) {
                if (strncmp(sline, "Uid:", 4) == 0) {
                    sscanf(sline + 4, " %u", &uid);
                } else if (strncmp(sline, "VmSwap:", 7) == 0) {
                    unsigned long long skb = 0;
                    if (sscanf(sline + 7, " %llu", &skb) == 1) swapBytes = skb * 1024ULL;
                }
            }
            fclose(stf);
        }

        // Read /proc/[pid]/cmdline (NUL-separated)
        NSString *cmdLine = nil;
        snprintf(path, sizeof(path), "/proc/%d/cmdline", pid);
        FILE *cf = fopen(path, "r");
        if (cf) {
            char cbuf[1024];
            size_t cn = fread(cbuf, 1, sizeof(cbuf) - 1, cf);
            fclose(cf);
            if (cn > 0) {
                while (cn > 0 && cbuf[cn - 1] == '\0') cn--;
                for (size_t i = 0; i < cn; i++) {
                    if (cbuf[i] == '\0') cbuf[i] = ' ';
                }
                cbuf[cn] = '\0';
                cmdLine = [NSString stringWithUTF8String:cbuf];
            }
        }

        unsigned long long procTotal = utime + stime;
        NSString *procKey = [NSString stringWithFormat:@"%d:%llu", pid, startTime];
        [nextProcTicks setObject:[NSNumber numberWithUnsignedLongLong:procTotal] forKey:procKey];

        double cpuPct = 0.0;
        NSNumber *prevNum = [prevProcTicks objectForKey:procKey];
        if (prevNum && deltaTotalTicks > 0) {
            unsigned long long prevVal = [prevNum unsignedLongLongValue];
            if (procTotal >= prevVal) {
                unsigned long long dp = procTotal - prevVal;
                // Normalized 0..100% of total machine CPU capacity so process sum matches CPU gauge
                cpuPct = MIN(100.0, (double)dp * 100.0 / (double)deltaTotalTicks);
            }
        }

        double cpuSecs = (double)procTotal / (double)clockTicksPerSec;
        double memPct = (memTotalBytes > 0) ? ((double)rssBytes * 100.0 / (double)memTotalBytes) : 0.0;

        if (state == 'R') nRun++;
        else if (state == 'S' || state == 'I') nSleep++;
        if (numThreads > 0) nThreads += (NSUInteger)numThreads;

        LAProcessEntry *entry = [[[LAProcessEntry alloc]
            initWithPID:pid
                   ppid:ppid
                    uid:uid
                   user:uid == UINT_MAX ? @"Unknown" : [self usernameForUid:uid]
                   name:comm
            commandLine:cmdLine
              stateChar:state
              niceValue:(NSInteger)niceVal
                threads:(NSInteger)MAX(1LL, numThreads)
             cpuPercent:cpuPct
         cpuTimeSeconds:cpuSecs
               rssBytes:rssBytes
             vsizeBytes:vsize
              swapBytes:swapBytes
             memPercent:memPct
         startTimeTicks:startTime] autorelease];
        [list addObject:entry];
    }
    closedir(dir);

    [prevProcTicks setDictionary:nextProcTicks];
    [processes release];
    processes = [list copy];
    totalProcesses = [processes count];
    runningProcesses = nRun;
    sleepingProcesses = nSleep;
    totalThreads = nThreads;
}

- (void)sampleNow:(LAProcSampler *)previous {
    unsigned long long deltaTotal = [self sampleCPU];
    [self sampleMemory];
    [self sampleLoadAndUptime];
    [self sampleProcessesWithTotalCpuDelta:deltaTotal];

    available = available && memTotalBytes && totalProcesses;
    BOOL append = hasPreviousSample && deltaTotal;
    gpus = [[LAGPU sampleCards:[previous gpus] historyCount:historyCount append:append] copy];
    if (append) {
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

- (LAProcessDetail *)inspectDetailForPID:(int)pid {
    if (pid <= 0) return nil;
    char path[128];
    char linkBuf[PATH_MAX];

    NSString *exePath = nil;
    snprintf(path, sizeof(path), "/proc/%d/exe", pid);
    ssize_t elen = readlink(path, linkBuf, sizeof(linkBuf) - 1);
    if (elen > 0) {
        linkBuf[elen] = '\0';
        exePath = [NSString stringWithUTF8String:linkBuf];
    }

    NSString *cwdPath = nil;
    snprintf(path, sizeof(path), "/proc/%d/cwd", pid);
    ssize_t clen = readlink(path, linkBuf, sizeof(linkBuf) - 1);
    if (clen > 0) {
        linkBuf[clen] = '\0';
        cwdPath = [NSString stringWithUTF8String:linkBuf];
    }

    NSInteger fdCount = -1;
    snprintf(path, sizeof(path), "/proc/%d/fd", pid);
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
    snprintf(path, sizeof(path), "/proc/%d/io", pid);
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
    snprintf(path, sizeof(path), "/proc/%d/status", pid);
    FILE *stf = fopen(path, "r");
    if (stf) {
        char line[256];
        while (fgets(line, sizeof(line), stf)) {
            sscanf(line, "voluntary_ctxt_switches: %llu", &vol);
            sscanf(line, "nonvoluntary_ctxt_switches: %llu", &nonvol);
        }
        fclose(stf);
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
nonVoluntarySwitches:nonvol] autorelease];
}

// Accessors
- (NSUInteger)sampleCount { return sampleCount; }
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

- (NSArray *)filteredProcessesWithScope:(LAProcessScope)scope
                                  query:(NSString *)query
                                 sortBy:(LASortColumn)column
                              ascending:(BOOL)ascending {
    NSString *q = [[query ?: @"" stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]] lowercaseString];
    NSMutableArray *res = [NSMutableArray arrayWithCapacity:[processes count]];
    for (LAProcessEntry *p in processes) {
        if (scope == LAFilterMine && [p uid] != currentUid) continue;
        if (scope == LAFilterActive && [p cpuPercent] < 0.05 && [p stateChar] != 'R') continue;
        if ([q length]) {
            NSString *pidStr = [NSString stringWithFormat:@"%d", [p pid]];
            if ([q hasPrefix:@"pid:"]) {
                if ([[q substringFromIndex:4] isEqual:pidStr]) [res addObject:p];
                continue;
            }
            BOOL hit = ([[[p name] lowercaseString] rangeOfString:q].location != NSNotFound) ||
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
    [res sortUsingFunction:compareProcesses context:&ctx];
    return res;
}

@end
