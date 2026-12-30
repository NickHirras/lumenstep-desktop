// SPDX-License-Identifier: GPL-2.0-or-later
#import "SystemSensors.h"
#import "ProcSampler.h"
#import "ProcessSource.h"
#include <ctype.h>
#include <dirent.h>
#include <errno.h>
#include <fcntl.h>
#include <math.h>
#include <poll.h>
#include <signal.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <strings.h>
#include <sys/stat.h>
#include <sys/wait.h>
#include <time.h>
#include <unistd.h>

static double monotonicSeconds(void) {
    struct timespec ts;
    if (clock_gettime(CLOCK_MONOTONIC, &ts) == 0) {
        return (double)ts.tv_sec + (double)ts.tv_nsec * 1e-9;
    }
    return 0.0;
}

static void initHistoryNAN(double *arr) {
    for (NSUInteger i = 0; i < LA_HISTORY_MAX; i++) {
        arr[i] = NAN;
    }
}

static void pushHistoryVal(double *arr, NSUInteger count, double val) {
    if (count < LA_HISTORY_MAX) {
        arr[count] = val;
    } else {
        memmove(arr, arr + 1, sizeof(double) * (LA_HISTORY_MAX - 1));
        arr[LA_HISTORY_MAX - 1] = val;
    }
}

static NSString *readSysLine(NSString *path) {
    if (![path length]) return nil;
    FILE *f = fopen([path fileSystemRepresentation], "r");
    if (!f) return nil;
    char buf[512];
    char *got = fgets(buf, sizeof(buf), f);
    fclose(f);
    if (!got) return nil;
    NSString *s = [NSString stringWithUTF8String:buf];
    if (!s) {
        s = [[[NSString alloc] initWithBytes:buf
                                      length:strlen(buf)
                                    encoding:NSISOLatin1StringEncoding] autorelease];
    }
    NSString *trimmed = [s stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    return [trimmed length] ? trimmed : nil;
}

static BOOL readSysDouble(NSString *path, double *outVal) {
    NSString *line = readSysLine(path);
    if (!line) return NO;
    const char *text = [line UTF8String];
    if (!text || !*text) return NO;
    char *end = NULL;
    errno = 0;
    double v = strtod(text, &end);
    if (errno || end == text || *end != '\0' || !isfinite(v)) return NO;
    if (outVal) *outVal = v;
    return YES;
}

static BOOL readSysLL(NSString *path, long long *outVal) {
    NSString *line = readSysLine(path);
    if (!line) return NO;
    const char *text = [line UTF8String];
    if (!text || !*text) return NO;
    char *end = NULL;
    errno = 0;
    long long v = strtoll(text, &end, 10);
    if (errno || end == text || *end != '\0') return NO;
    if (outVal) *outVal = v;
    return YES;
}

static BOOL readSysULL(NSString *path, unsigned long long *outVal) {
    NSString *line = readSysLine(path);
    if (!line) return NO;
    const char *text = [line UTF8String];
    if (!text || !isdigit((unsigned char)*text)) return NO;
    char *end = NULL;
    errno = 0;
    unsigned long long v = strtoull(text, &end, 10);
    if (errno || end == text || *end != '\0') return NO;
    if (outVal) *outVal = v;
    return YES;
}

static unsigned long long statInode(NSString *path) {
    if (![path length]) return 0;
    struct stat st;
    if (stat([path fileSystemRepresentation], &st) == 0) {
        return (unsigned long long)st.st_ino;
    }
    return 0;
}

static BOOL isDeviceRuntimeSuspended(NSString *devicePath) {
    if (![devicePath length]) return NO;
    NSString *statusPath = [devicePath stringByAppendingPathComponent:@"power/runtime_status"];
    NSString *status = readSysLine(statusPath);
    if (!status) return NO;
    return [status isEqualToString:@"suspended"] ||
           [status isEqualToString:@"suspending"] ||
           [status isEqualToString:@"resuming"];
}

static BOOL isHwmonRuntimeSuspended(NSString *hwmonPath) {
    return isDeviceRuntimeSuspended([hwmonPath stringByAppendingPathComponent:@"device"]);
}

// Parse channel index from filename like "<prefix><N><suffix>", returning -1 on mismatch.
static int parseChannelNumber(const char *name, const char *prefix, const char *suffix) {
    size_t plen = strlen(prefix);
    size_t slen = strlen(suffix);
    size_t nlen = strlen(name);
    if (nlen <= plen + slen) return -1;
    if (strncmp(name, prefix, plen) != 0) return -1;
    if (strcmp(name + nlen - slen, suffix) != 0) return -1;
    size_t dlen = nlen - plen - slen;
    if (dlen == 0 || dlen > 6) return -1;
    for (size_t i = 0; i < dlen; i++) {
        if (!isdigit((unsigned char)name[plen + i])) return -1;
    }
    char numBuf[8];
    memcpy(numBuf, name + plen, dlen);
    numBuf[dlen] = '\0';
    int v = atoi(numBuf);
    return v > 0 ? v : -1;
}

static NSComparisonResult compareIntNumbers(id a, id b, void *ctx) {
    (void)ctx;
    int ia = [a intValue], ib = [b intValue];
    if (ia < ib) return NSOrderedAscending;
    if (ia > ib) return NSOrderedDescending;
    return NSOrderedSame;
}

static NSArray *sortedChannelNumbers(NSArray *entries, const char *prefix, const char *suffix) {
    NSMutableSet *seen = [NSMutableSet set];
    for (NSString *entry in entries) {
        int n = parseChannelNumber([entry UTF8String], prefix, suffix);
        if (n > 0) {
            [seen addObject:[NSNumber numberWithInt:n]];
        }
    }
    return [[seen allObjects] sortedArrayUsingFunction:compareIntNumbers context:NULL];
}

// Parse active "*" line from AMD/DRM pp_dpm_sclk or pp_dpm_mclk (e.g. "1: 2100Mhz *").
static BOOL parseActiveDPMClockMHz(NSString *path, double *outMHz) {
    FILE *f = fopen([path fileSystemRepresentation], "r");
    if (!f) return NO;
    char line[256];
    BOOL found = NO;
    double mhz = NAN;
    while (fgets(line, sizeof(line), f)) {
        if (!strchr(line, '*')) continue;
        const char *p = strchr(line, ':');
        p = p ? (p + 1) : line;
        while (*p) {
            while (*p && !isdigit((unsigned char)*p)) p++;
            if (!*p) break;
            char *end = NULL;
            double v = strtod(p, &end);
            if (end > p) {
                const char *u = end;
                while (*u == ' ' || *u == '\t') u++;
                if (strncasecmp(u, "mhz", 3) == 0 && isfinite(v) && v >= 0.0 && v <= 50000.0) {
                    mhz = v;
                    found = YES;
                    break;
                }
                p = end;
            } else {
                p++;
            }
        }
        if (found) break;
    }
    fclose(f);
    if (found && outMHz) *outMHz = mhz;
    return found;
}

static LASensorCategory categorizeTemp(NSString *driver, NSString *rawLabel) {
    NSString *d = [driver lowercaseString] ?: @"";
    NSString *l = [rawLabel lowercaseString] ?: @"";

    if ([d isEqualToString:@"k10temp"] || [d isEqualToString:@"coretemp"] ||
        [d isEqualToString:@"zenpower"] || [d isEqualToString:@"cpu_thermal"] ||
        [d isEqualToString:@"x86_pkg_temp"]) {
        return LASensorCPU;
    }
    if ([d isEqualToString:@"amdgpu"] || [d isEqualToString:@"nouveau"] ||
        [d isEqualToString:@"i915"] || [d isEqualToString:@"xe"] ||
        [d isEqualToString:@"radeon"]) {
        return LASensorGPU;
    }
    if ([d isEqualToString:@"jc42"] || [d isEqualToString:@"spd5118"]) {
        return LASensorMemory;
    }
    if ([d isEqualToString:@"nvme"] || [d isEqualToString:@"drivetemp"]) {
        return LASensorStorage;
    }
    if ([d hasPrefix:@"ath11k"] || [d hasPrefix:@"iwlwifi"] ||
        [d hasPrefix:@"mt79"] || [d hasPrefix:@"rtw"]) {
        return LASensorWireless;
    }

    if ([l rangeOfString:@"cpu"].location != NSNotFound ||
        [l rangeOfString:@"package"].location != NSNotFound ||
        [l rangeOfString:@"tctl"].location != NSNotFound ||
        [l rangeOfString:@"tdie"].location != NSNotFound ||
        [l rangeOfString:@"tccd"].location != NSNotFound ||
        [l rangeOfString:@"core"].location != NSNotFound) {
        return LASensorCPU;
    }
    if ([l rangeOfString:@"gpu"].location != NSNotFound) {
        return LASensorGPU;
    }
    if ([l rangeOfString:@"dimm"].location != NSNotFound ||
        [l rangeOfString:@"ram"].location != NSNotFound ||
        [l rangeOfString:@"dram"].location != NSNotFound ||
        [l rangeOfString:@"memory"].location != NSNotFound) {
        return LASensorMemory;
    }
    if ([l rangeOfString:@"nvme"].location != NSNotFound ||
        [l rangeOfString:@"ssd"].location != NSNotFound ||
        [l rangeOfString:@"drive"].location != NSNotFound) {
        return LASensorStorage;
    }
    if ([l rangeOfString:@"wi-fi"].location != NSNotFound ||
        [l rangeOfString:@"wifi"].location != NSNotFound ||
        [l rangeOfString:@"wireless"].location != NSNotFound ||
        [l rangeOfString:@"wlan"].location != NSNotFound) {
        return LASensorWireless;
    }
    return LASensorBoard;
}

static NSString *friendlyTempLabel(NSString *driver, NSString *rawLabel, int chanNum) {
    NSString *d = [driver lowercaseString] ?: @"";
    if ([d isEqualToString:@"k10temp"] || [d isEqualToString:@"zenpower"]) {
        return [rawLabel length] ? [NSString stringWithFormat:@"CPU (%@)", rawLabel] : @"CPU";
    }
    if ([d isEqualToString:@"coretemp"]) {
        if ([rawLabel length]) {
            if ([[rawLabel lowercaseString] hasPrefix:@"cpu"]) return rawLabel;
            return [NSString stringWithFormat:@"CPU (%@)", rawLabel];
        }
        return @"CPU";
    }
    if ([d isEqualToString:@"cpu_thermal"] || [d isEqualToString:@"x86_pkg_temp"]) {
        return [rawLabel length] ? rawLabel : @"CPU Package";
    }
    if ([d isEqualToString:@"nvme"]) {
        if ([rawLabel length]) {
            if ([[rawLabel lowercaseString] rangeOfString:@"nvme"].location != NSNotFound) return rawLabel;
            return [NSString stringWithFormat:@"NVMe %@", rawLabel];
        }
        return @"NVMe";
    }
    if ([d isEqualToString:@"drivetemp"]) {
        return [rawLabel length] ? rawLabel : @"Drive";
    }
    if ([d isEqualToString:@"jc42"]) {
        return [rawLabel length] ? rawLabel : @"Memory DIMM";
    }
    if ([d isEqualToString:@"spd5118"]) {
        return [rawLabel length] ? rawLabel : @"DDR5 DIMM";
    }
    if ([d hasPrefix:@"ath11k"] || [d hasPrefix:@"iwlwifi"] ||
        [d hasPrefix:@"mt79"] || [d hasPrefix:@"rtw"]) {
        return [rawLabel length] ? [NSString stringWithFormat:@"Wi-Fi (%@)", rawLabel] : @"Wi-Fi";
    }
    if ([d isEqualToString:@"thinkpad"]) {
        if ([rawLabel length]) {
            if ([rawLabel caseInsensitiveCompare:@"CPU"] == NSOrderedSame) return @"CPU (EC)";
            return rawLabel;
        }
        return [NSString stringWithFormat:@"Board %d", chanNum];
    }
    if ([d isEqualToString:@"amdgpu"] || [d isEqualToString:@"nouveau"] ||
        [d isEqualToString:@"i915"] || [d isEqualToString:@"xe"] ||
        [d isEqualToString:@"radeon"]) {
        return [rawLabel length] ? [NSString stringWithFormat:@"GPU (%@)", rawLabel] : @"GPU";
    }
    if ([d isEqualToString:@"acpitz"]) {
        return [rawLabel length] ? rawLabel : [NSString stringWithFormat:@"ACPI Zone %d", chanNum];
    }
    if ([rawLabel length]) return rawLabel;
    if ([driver length]) return [NSString stringWithFormat:@"%@ %d", driver, chanNum];
    return [NSString stringWithFormat:@"Sensor %d", chanNum];
}

static BOOL isExcludedBlockDeviceName(const char *dev) {
    if (!dev || !*dev) return YES;
    if (strncmp(dev, "loop", 4) == 0) return YES;
    if (strncmp(dev, "ram", 3) == 0) return YES;
    if (strncmp(dev, "zram", 4) == 0) return YES;
    if (strncmp(dev, "sr", 2) == 0) return YES;
    if (strncmp(dev, "fd", 2) == 0) return YES;
    if (strncmp(dev, "dm-", 3) == 0) return YES;
    return NO;
}

static BOOL matchesWholePhysicalDiskPattern(const char *dev) {
    if (isExcludedBlockDeviceName(dev)) return NO;
    if (strncmp(dev, "nvme", 4) == 0) {
        const char *p = dev + 4;
        if (!isdigit((unsigned char)*p)) return NO;
        while (isdigit((unsigned char)*p)) p++;
        if (*p != 'n') return NO;
        p++;
        if (!isdigit((unsigned char)*p)) return NO;
        while (isdigit((unsigned char)*p)) p++;
        return *p == '\0';
    }
    if (strncmp(dev, "mmcblk", 6) == 0) {
        const char *p = dev + 6;
        if (!isdigit((unsigned char)*p)) return NO;
        while (isdigit((unsigned char)*p)) p++;
        return *p == '\0';
    }
    const char *p = NULL;
    if (strncmp(dev, "sd", 2) == 0 || strncmp(dev, "vd", 2) == 0 || strncmp(dev, "hd", 2) == 0) {
        p = dev + 2;
    } else if (strncmp(dev, "xvd", 3) == 0) {
        p = dev + 3;
    }
    if (p) {
        if (!isalpha((unsigned char)*p)) return NO;
        while (isalpha((unsigned char)*p)) p++;
        return *p == '\0';
    }
    return NO;
}

static BOOL isWholePhysicalDisk(NSString *devName, NSString *sysBlockDir, BOOL hasSysBlockEntries) {
    const char *dev = [devName UTF8String];
    if (isExcludedBlockDeviceName(dev)) return NO;
    if (hasSysBlockEntries) {
        NSString *entry = [sysBlockDir stringByAppendingPathComponent:devName];
        struct stat st;
        return stat([entry fileSystemRepresentation], &st) == 0;
    }
    return matchesWholePhysicalDiskPattern(dev);
}

static BOOL extractPSIField(const char *line, const char *key, double *outVal) {
    const char *pos = strstr(line, key);
    if (!pos) return NO;
    pos += strlen(key);
    char *end = NULL;
    errno = 0;
    double v = strtod(pos, &end);
    if (errno || end == pos || !isfinite(v)) return NO;
    if (outVal) *outVal = v;
    return YES;
}

static BOOL parsePSIFile(NSString *path, double *outSome10, double *outSome60, double *outFull10) {
    FILE *f = fopen([path fileSystemRepresentation], "r");
    if (!f) return NO;
    char line[256];
    BOOL any = NO;
    while (fgets(line, sizeof(line), f)) {
        if (strncmp(line, "some ", 5) == 0) {
            if (outSome10 && extractPSIField(line, "avg10=", outSome10)) any = YES;
            if (outSome60 && extractPSIField(line, "avg60=", outSome60)) any = YES;
        } else if (strncmp(line, "full ", 5) == 0) {
            if (outFull10 && extractPSIField(line, "avg10=", outFull10)) any = YES;
        }
    }
    fclose(f);
    return any;
}

static BOOL isBatteryLikeHwmonDriver(NSString *driver) {
    NSString *d = [driver lowercaseString] ?: @"";
    if ([d hasPrefix:@"bat"] || [d rangeOfString:@"battery"].location != NSNotFound) return YES;
    if ([d hasPrefix:@"ucsi"] || [d hasPrefix:@"hid"]) return YES;
    return NO;
}

// ============================================================================
// Private internal helpers declared via categories
// ============================================================================
@interface LATempSensor (Private)
- (id)initWithID:(NSString *)aId
           label:(NSString *)aLabel
          driver:(NSString *)aDriver
        category:(LASensorCategory)aCat
         celsius:(double)aCelsius
      maxCelsius:(double)aMax
     critCelsius:(double)aCrit
       suspended:(BOOL)aSuspended
     deviceInode:(unsigned long long)aInode;
- (void)applyHistoryFrom:(LATempSensor *)previous count:(NSUInteger)count append:(BOOL)append;
@end

@interface LAFanSensor (Private)
- (id)initWithID:(NSString *)aId
           label:(NSString *)aLabel
          driver:(NSString *)aDriver
             rpm:(double)aRpm
      pwmPercent:(double)aPwm
       suspended:(BOOL)aSuspended
     deviceInode:(unsigned long long)aInode;
- (void)applyHistoryFrom:(LAFanSensor *)previous count:(NSUInteger)count append:(BOOL)append;
@end

@interface LAPowerStatus (Private)
+ (LAPowerStatus *)sampleWithSysRoot:(NSString *)sysRoot
                            previous:(LAPowerStatus *)prevPower
                        historyCount:(NSUInteger)count
                              append:(BOOL)append;
@end

@interface LADiskDevice (Private)
- (id)initWithName:(NSString *)aName
       readSectors:(unsigned long long)rSect
      writeSectors:(unsigned long long)wSect
           ioTicks:(unsigned long long)ioMs
          previous:(LADiskDevice *)oldDev
         deltaTime:(double)dt;
- (unsigned long long)prevReadSectors;
- (unsigned long long)prevWriteSectors;
- (unsigned long long)prevIOTicks;
@end

@interface LADiskStats (Private)
+ (LADiskStats *)sampleWithSysRoot:(NSString *)sysRoot
                          procRoot:(NSString *)procRoot
                          previous:(LADiskStats *)prevDisk
                      historyCount:(NSUInteger)count
                            append:(BOOL)append;
- (double)sampleTimestamp;
@end

@interface LANetInterface (Private)
- (id)initWithName:(NSString *)aName
      totalRxBytes:(unsigned long long)rx
      totalTxBytes:(unsigned long long)tx
          previous:(LANetInterface *)oldIface
         deltaTime:(double)dt;
@end

@interface LANetworkStats (Private)
+ (LANetworkStats *)sampleWithSysRoot:(NSString *)sysRoot
                             procRoot:(NSString *)procRoot
                             previous:(LANetworkStats *)prevNet
                         historyCount:(NSUInteger)count
                               append:(BOOL)append;
- (double)sampleTimestamp;
@end

@interface LAPressureStats (Private)
+ (LAPressureStats *)sampleWithProcRoot:(NSString *)procRoot;
@end

@interface LAServiceEntry (Private)
- (id)initWithUnit:(NSString *)aUnit
             scope:(NSString *)aScope
         loadState:(NSString *)aLoad
       activeState:(NSString *)aActive
          subState:(NSString *)aSub
   descriptionText:(NSString *)aDesc
      processCount:(NSUInteger)aCount
        cpuPercent:(double)aCpu
          rssBytes:(unsigned long long)aRss;
@end

// ============================================================================
// LATempSensor
// ============================================================================
@implementation LATempSensor

+ (double)displayValue:(double)celsius fahrenheit:(BOOL)useFahrenheit {
    if (!isfinite(celsius)) return NAN;
    return useFahrenheit ? (celsius * 9.0 / 5.0 + 32.0) : celsius;
}

+ (NSString *)formatTemp:(double)celsius fahrenheit:(BOOL)useFahrenheit {
    if (!isfinite(celsius)) return @"—";
    double v = [self displayValue:celsius fahrenheit:useFahrenheit];
    if (fabs(v) < 0.05) v = 0.0;
    return [NSString stringWithFormat:@"%.1f°%@", v, useFahrenheit ? @"F" : @"C"];
}

+ (NSString *)categoryTitle:(LASensorCategory)cat {
    switch (cat) {
        case LASensorCPU: return @"CPU";
        case LASensorGPU: return @"GPU";
        case LASensorMemory: return @"Memory";
        case LASensorStorage: return @"Storage";
        case LASensorWireless: return @"Wireless";
        case LASensorBoard:
        default: return @"Board";
    }
}

- (id)init {
    self = [super init];
    if (!self) return nil;
    celsius = NAN;
    maxCelsius = NAN;
    critCelsius = NAN;
    initHistoryNAN(histCelsius);
    return self;
}

- (id)initWithID:(NSString *)aId
           label:(NSString *)aLabel
          driver:(NSString *)aDriver
        category:(LASensorCategory)aCat
         celsius:(double)aCelsius
      maxCelsius:(double)aMax
     critCelsius:(double)aCrit
       suspended:(BOOL)aSuspended
     deviceInode:(unsigned long long)aInode {
    self = [self init];
    if (!self) return nil;
    sensorID = [aId copy];
    label = [aLabel copy];
    driver = [aDriver copy];
    category = aCat;
    celsius = aCelsius;
    maxCelsius = aMax;
    critCelsius = aCrit;
    suspended = aSuspended;
    deviceInode = aInode;
    return self;
}

- (void)applyHistoryFrom:(LATempSensor *)previous count:(NSUInteger)count append:(BOOL)append {
    NSUInteger copyCount = MIN(count, (NSUInteger)LA_HISTORY_MAX);
    const double *oldHist = previous ? [previous historyCelsius] : NULL;
    for (NSUInteger i = 0; i < copyCount; i++) {
        histCelsius[i] = oldHist ? oldHist[i] : NAN;
    }
    if (append) {
        pushHistoryVal(histCelsius, count, celsius);
    }
}

- (void)dealloc {
    [sensorID release];
    [label release];
    [driver release];
    [super dealloc];
}

- (NSString *)sensorID { return sensorID; }
- (NSString *)label { return label; }
- (NSString *)driver { return driver; }
- (LASensorCategory)category { return category; }
- (double)celsius { return celsius; }
- (double)maxCelsius { return maxCelsius; }
- (double)critCelsius { return critCelsius; }
- (BOOL)suspended { return suspended; }
- (unsigned long long)deviceInode { return deviceInode; }
- (const double *)historyCelsius { return histCelsius; }

- (LASensorAlert)alertLevel {
    if (!isfinite(celsius)) return LASensorNormal;
    if (isfinite(critCelsius) && celsius >= critCelsius - 3.0) return LASensorCritical;
    if (isfinite(maxCelsius) && celsius >= maxCelsius - 5.0) return LASensorWarm;
    if (!isfinite(critCelsius) && !isfinite(maxCelsius)) {
        double crit = 85.0, warm = 72.0;
        switch (category) {
            case LASensorCPU:
            case LASensorGPU:
                crit = 95.0; warm = 82.0; break;
            case LASensorMemory:
            case LASensorStorage:
                crit = 75.0; warm = 65.0; break;
            case LASensorWireless:
            case LASensorBoard:
            default:
                crit = 85.0; warm = 72.0; break;
        }
        if (celsius >= crit) return LASensorCritical;
        if (celsius >= warm) return LASensorWarm;
    }
    return LASensorNormal;
}

@end

// ============================================================================
// LAFanSensor
// ============================================================================
@implementation LAFanSensor

- (id)init {
    self = [super init];
    if (!self) return nil;
    rpm = NAN;
    pwmPercent = NAN;
    initHistoryNAN(histRPM);
    return self;
}

- (id)initWithID:(NSString *)aId
           label:(NSString *)aLabel
          driver:(NSString *)aDriver
             rpm:(double)aRpm
      pwmPercent:(double)aPwm
       suspended:(BOOL)aSuspended
     deviceInode:(unsigned long long)aInode {
    self = [self init];
    if (!self) return nil;
    sensorID = [aId copy];
    label = [aLabel copy];
    driver = [aDriver copy];
    rpm = aRpm;
    pwmPercent = aPwm;
    suspended = aSuspended;
    deviceInode = aInode;
    return self;
}

- (void)applyHistoryFrom:(LAFanSensor *)previous count:(NSUInteger)count append:(BOOL)append {
    NSUInteger copyCount = MIN(count, (NSUInteger)LA_HISTORY_MAX);
    const double *oldHist = previous ? [previous historyRPM] : NULL;
    for (NSUInteger i = 0; i < copyCount; i++) {
        histRPM[i] = oldHist ? oldHist[i] : NAN;
    }
    if (append) {
        pushHistoryVal(histRPM, count, rpm);
    }
}

- (void)dealloc {
    [sensorID release];
    [label release];
    [driver release];
    [super dealloc];
}

- (NSString *)sensorID { return sensorID; }
- (NSString *)label { return label; }
- (NSString *)driver { return driver; }
- (double)rpm { return rpm; }
- (double)pwmPercent { return pwmPercent; }
- (BOOL)suspended { return suspended; }
- (unsigned long long)deviceInode { return deviceInode; }
- (const double *)historyRPM { return histRPM; }

@end

// ============================================================================
// LAPowerStatus
// ============================================================================
@implementation LAPowerStatus

+ (NSString *)formatWatts:(double)watts {
    if (!isfinite(watts)) return @"—";
    if (fabs(watts) < 0.05) watts = 0.0;
    return [NSString stringWithFormat:@"%.1f W", watts];
}

+ (NSString *)formatFrequencyMHz:(double)mhz {
    if (!isfinite(mhz) || mhz < 0.0) return @"—";
    if (mhz >= 1000.0) {
        return [NSString stringWithFormat:@"%.2f GHz", mhz / 1000.0];
    }
    return [NSString stringWithFormat:@"%.0f MHz", round(mhz)];
}

+ (NSString *)formatDuration:(double)seconds {
    if (!isfinite(seconds) || seconds < 0.0) return @"—";
    unsigned long long totalMins = (unsigned long long)llround(seconds / 60.0);
    unsigned long long hrs = totalMins / 60ULL;
    unsigned long long mins = totalMins % 60ULL;
    if (hrs > 0) {
        return [NSString stringWithFormat:@"%lluh %02llum", hrs, mins];
    }
    return [NSString stringWithFormat:@"%llum", mins];
}

- (id)init {
    self = [super init];
    if (!self) return nil;
    batteryPercent = NAN;
    batteryPowerWatts = NAN;
    batteryTempCelsius = NAN;
    timeRemainingSeconds = NAN;
    packagePowerWatts = NAN;
    cpuFreqAvgMHz = NAN;
    cpuFreqMinMHz = NAN;
    cpuFreqMaxMHz = NAN;
    initHistoryNAN(histPowerWatts);
    return self;
}

+ (LAPowerStatus *)sampleWithSysRoot:(NSString *)sysRoot
                            previous:(LAPowerStatus *)prevPower
                        historyCount:(NSUInteger)count
                              append:(BOOL)append {
    LAPowerStatus *ps = [[[LAPowerStatus alloc] init] autorelease];
    NSFileManager *fm = [NSFileManager defaultManager];

    // 1. Power supplies (Mains & Battery)
    NSString *psDir = [sysRoot stringByAppendingPathComponent:@"class/power_supply"];
    NSArray *psEntries = [[fm contentsOfDirectoryAtPath:psDir error:NULL]
        sortedArrayUsingSelector:@selector(compare:)];

    for (NSString *entry in psEntries) {
        NSString *p = [psDir stringByAppendingPathComponent:entry];
        NSString *type = readSysLine([p stringByAppendingPathComponent:@"type"]);
        if (!type) continue;

        if ([type isEqualToString:@"Mains"]) {
            long long online = 0;
            if (readSysLL([p stringByAppendingPathComponent:@"online"], &online)) {
                ps->available = YES;
                if (online == 1) ps->onAC = YES;
            }
        } else if ([type isEqualToString:@"Battery"] && !ps->hasBattery) {
            NSString *scope = readSysLine([p stringByAppendingPathComponent:@"scope"]);
            if (scope && [scope caseInsensitiveCompare:@"Device"] == NSOrderedSame) {
                continue;
            }
            ps->hasBattery = YES;
            ps->available = YES;
            ps->batteryStatus = [readSysLine([p stringByAppendingPathComponent:@"status"]) copy];

            double cap = NAN;
            if (readSysDouble([p stringByAppendingPathComponent:@"capacity"], &cap) &&
                cap >= 0.0 && cap <= 100.0) {
                ps->batteryPercent = cap;
            }

            double energyNow = NAN, energyFull = NAN;
            double chargeNow = NAN, chargeFull = NAN;
            double voltNow = NAN, currNow = NAN, powerNow = NAN;
            BOOL hasEnergyNow = readSysDouble([p stringByAppendingPathComponent:@"energy_now"], &energyNow);
            BOOL hasEnergyFull = readSysDouble([p stringByAppendingPathComponent:@"energy_full"], &energyFull);
            BOOL hasChargeNow = readSysDouble([p stringByAppendingPathComponent:@"charge_now"], &chargeNow);
            BOOL hasChargeFull = readSysDouble([p stringByAppendingPathComponent:@"charge_full"], &chargeFull);
            BOOL hasVolt = readSysDouble([p stringByAppendingPathComponent:@"voltage_now"], &voltNow);
            BOOL hasCurr = readSysDouble([p stringByAppendingPathComponent:@"current_now"], &currNow);
            BOOL hasPower = readSysDouble([p stringByAppendingPathComponent:@"power_now"], &powerNow);

            if (!isfinite(ps->batteryPercent)) {
                if (hasEnergyNow && hasEnergyFull && energyFull > 0.0) {
                    ps->batteryPercent = MIN(100.0, MAX(0.0, (energyNow / energyFull) * 100.0));
                } else if (hasChargeNow && hasChargeFull && chargeFull > 0.0) {
                    ps->batteryPercent = MIN(100.0, MAX(0.0, (chargeNow / chargeFull) * 100.0));
                }
            }

            if (hasPower) {
                double w = fabs(powerNow) / 1e6;
                if (isfinite(w) && w >= 0.0 && w <= 2000.0) ps->batteryPowerWatts = w;
            } else if (hasCurr && hasVolt) {
                double w = (fabs(currNow) * fabs(voltNow)) / 1e12;
                if (isfinite(w) && w >= 0.0 && w <= 2000.0) ps->batteryPowerWatts = w;
            }

            double rawTemp = NAN;
            if (readSysDouble([p stringByAppendingPathComponent:@"temp"], &rawTemp)) {
                double tc = rawTemp / 10.0;
                if (tc >= -20.0 && tc <= 100.0) ps->batteryTempCelsius = tc;
            }

            double eNowWh = NAN, eFullWh = NAN;
            if (hasEnergyNow && energyNow >= 0.0) eNowWh = energyNow / 1e6;
            else if (hasChargeNow && hasVolt && chargeNow >= 0.0 && voltNow > 0.0) {
                eNowWh = (chargeNow * voltNow) / 1e12;
            }
            if (hasEnergyFull && energyFull > 0.0) eFullWh = energyFull / 1e6;
            else if (hasChargeFull && hasVolt && chargeFull > 0.0 && voltNow > 0.0) {
                eFullWh = (chargeFull * voltNow) / 1e12;
            }

            if (isfinite(ps->batteryPowerWatts) && ps->batteryPowerWatts > 0.1 && isfinite(eNowWh)) {
                if (ps->batteryStatus && [ps->batteryStatus caseInsensitiveCompare:@"Discharging"] == NSOrderedSame) {
                    ps->timeRemainingSeconds = (eNowWh / ps->batteryPowerWatts) * 3600.0;
                } else if (ps->batteryStatus &&
                           [ps->batteryStatus caseInsensitiveCompare:@"Charging"] == NSOrderedSame &&
                           isfinite(eFullWh) && eFullWh > eNowWh) {
                    ps->timeRemainingSeconds = ((eFullWh - eNowWh) / ps->batteryPowerWatts) * 3600.0;
                }
            }
        }
    }

    // 2. Package power from non-battery, non-suspended hwmon
    NSString *hwmonRoot = [sysRoot stringByAppendingPathComponent:@"class/hwmon"];
    NSArray *hwmons = [[fm contentsOfDirectoryAtPath:hwmonRoot error:NULL]
        sortedArrayUsingSelector:@selector(compare:)];
    double pkgPowerSum = 0.0;
    BOOL hasPkgPower = NO;
    for (NSString *hdir in hwmons) {
        if (![hdir hasPrefix:@"hwmon"]) continue;
        NSString *hpath = [hwmonRoot stringByAppendingPathComponent:hdir];
        if (isHwmonRuntimeSuspended(hpath)) continue;
        NSString *driver = readSysLine([hpath stringByAppendingPathComponent:@"name"]) ?: @"";
        if (isBatteryLikeHwmonDriver(driver)) continue;

        NSArray *files = [fm contentsOfDirectoryAtPath:hpath error:NULL];
        NSMutableSet *powerChans = [NSMutableSet set];
        for (NSString *fn in files) {
            const char *cstr = [fn UTF8String];
            int n = parseChannelNumber(cstr, "power", "_average");
            if (n < 0) n = parseChannelNumber(cstr, "power", "_input");
            if (n > 0) [powerChans addObject:[NSNumber numberWithInt:n]];
        }
        NSArray *sortedP = [[powerChans allObjects] sortedArrayUsingFunction:compareIntNumbers context:NULL];
        for (NSNumber *num in sortedP) {
            int n = [num intValue];
            double uw = NAN;
            BOOL got = readSysDouble([hpath stringByAppendingPathComponent:
                [NSString stringWithFormat:@"power%d_average", n]], &uw);
            if (!got) {
                got = readSysDouble([hpath stringByAppendingPathComponent:
                    [NSString stringWithFormat:@"power%d_input", n]], &uw);
            }
            if (got) {
                double w = uw / 1e6;
                if (isfinite(w) && w >= 0.0 && w <= 2000.0) {
                    pkgPowerSum += w;
                    hasPkgPower = YES;
                }
            }
        }
    }
    if (hasPkgPower) {
        ps->packagePowerWatts = pkgPowerSum;
        ps->available = YES;
    }

    // 3. CPU frequency, governor, and thermal throttle counts
    NSString *cpuRoot = [sysRoot stringByAppendingPathComponent:@"devices/system/cpu"];
    NSArray *cpuEntries = [[fm contentsOfDirectoryAtPath:cpuRoot error:NULL]
        sortedArrayUsingSelector:@selector(compare:)];
    double freqSum = 0.0, freqMin = INFINITY, freqMax = -INFINITY;
    NSUInteger freqCount = 0;

    for (NSString *entry in cpuEntries) {
        const char *cstr = [entry UTF8String];
        if (strncmp(cstr, "cpu", 3) != 0 || !isdigit((unsigned char)cstr[3])) continue;
        const char *p = cstr + 3;
        BOOL allDigits = YES;
        while (*p) {
            if (!isdigit((unsigned char)*p)) { allDigits = NO; break; }
            p++;
        }
        if (!allDigits) continue;

        NSString *cpuPath = [cpuRoot stringByAppendingPathComponent:entry];
        double khz = NAN;
        if (readSysDouble([cpuPath stringByAppendingPathComponent:@"cpufreq/scaling_cur_freq"], &khz) &&
            khz > 0.0 && khz < 5e7) {
            double mhz = khz / 1000.0;
            freqSum += mhz;
            if (mhz < freqMin) freqMin = mhz;
            if (mhz > freqMax) freqMax = mhz;
            freqCount++;
        }
        if (!ps->cpuGovernor) {
            NSString *gov = readSysLine([cpuPath stringByAppendingPathComponent:@"cpufreq/scaling_governor"]);
            if (gov) {
                ps->cpuGovernor = [gov copy];
                ps->available = YES;
            }
        }

        unsigned long long throttle = 0;
        if (readSysULL([cpuPath stringByAppendingPathComponent:@"thermal_throttle/core_throttle_count"], &throttle)) {
            ps->hasThrottleInfo = YES;
            ps->available = YES;
            ps->thermalThrottleCount += throttle;
        }
    }

    if (freqCount > 0) {
        ps->cpuFreqAvgMHz = freqSum / (double)freqCount;
        ps->cpuFreqMinMHz = freqMin;
        ps->cpuFreqMaxMHz = freqMax;
        ps->available = YES;
    }

    // 4. Platform power profile
    NSString *profile = readSysLine([sysRoot stringByAppendingPathComponent:@"firmware/acpi/platform_profile"]);
    if (profile) {
        ps->powerProfile = [profile copy];
        ps->available = YES;
    }

    // 5. Power history
    NSUInteger copyCount = MIN(count, (NSUInteger)LA_HISTORY_MAX);
    const double *oldHist = prevPower ? [prevPower historyPowerWatts] : NULL;
    for (NSUInteger i = 0; i < copyCount; i++) {
        ps->histPowerWatts[i] = oldHist ? oldHist[i] : NAN;
    }
    if (append) {
        pushHistoryVal(ps->histPowerWatts, count, [ps headlinePowerWatts]);
    }

    return ps;
}

- (void)dealloc {
    [batteryStatus release];
    [cpuGovernor release];
    [powerProfile release];
    [super dealloc];
}

- (BOOL)available { return available; }
- (BOOL)onAC { return onAC; }
- (BOOL)hasBattery { return hasBattery; }
- (NSString *)batteryStatus { return batteryStatus; }
- (double)batteryPercent { return batteryPercent; }
- (double)batteryPowerWatts { return batteryPowerWatts; }
- (double)batteryTempCelsius { return batteryTempCelsius; }
- (double)timeRemainingSeconds { return timeRemainingSeconds; }
- (double)packagePowerWatts { return packagePowerWatts; }
- (double)headlinePowerWatts {
    if (isfinite(batteryPowerWatts) && batteryPowerWatts > 0.0) return batteryPowerWatts;
    return packagePowerWatts;
}
- (double)cpuFreqAvgMHz { return cpuFreqAvgMHz; }
- (double)cpuFreqMinMHz { return cpuFreqMinMHz; }
- (double)cpuFreqMaxMHz { return cpuFreqMaxMHz; }
- (NSString *)cpuGovernor { return cpuGovernor; }
- (NSString *)powerProfile { return powerProfile; }
- (BOOL)hasThrottleInfo { return hasThrottleInfo; }
- (unsigned long long)thermalThrottleCount { return thermalThrottleCount; }
- (const double *)historyPowerWatts { return histPowerWatts; }

@end

// ============================================================================
// LADiskDevice & LADiskStats
// ============================================================================
@implementation LADiskDevice

- (id)initWithName:(NSString *)aName
       readSectors:(unsigned long long)rSect
      writeSectors:(unsigned long long)wSect
           ioTicks:(unsigned long long)ioMs
          previous:(LADiskDevice *)oldDev
         deltaTime:(double)dt {
    self = [super init];
    if (!self) return nil;
    name = [aName copy];
    totalReadBytes = rSect * 512ULL;
    totalWriteBytes = wSect * 512ULL;
    prevReadSectors = rSect;
    prevWriteSectors = wSect;
    prevIOTicks = ioMs;
    if (oldDev && dt > 0.001) {
        unsigned long long oldR = [oldDev prevReadSectors];
        unsigned long long oldW = [oldDev prevWriteSectors];
        unsigned long long oldIO = [oldDev prevIOTicks];
        unsigned long long dr = (rSect >= oldR) ? (rSect - oldR) : 0;
        unsigned long long dw = (wSect >= oldW) ? (wSect - oldW) : 0;
        unsigned long long dio = (ioMs >= oldIO) ? (ioMs - oldIO) : 0;
        readBytesPerSec = (double)(dr * 512ULL) / dt;
        writeBytesPerSec = (double)(dw * 512ULL) / dt;
        busyPercent = MIN(100.0, MAX(0.0, ((double)dio / (dt * 1000.0)) * 100.0));
    }
    return self;
}

- (void)dealloc {
    [name release];
    [super dealloc];
}

- (NSString *)name { return name; }
- (double)readBytesPerSec { return readBytesPerSec; }
- (double)writeBytesPerSec { return writeBytesPerSec; }
- (double)busyPercent { return busyPercent; }
- (unsigned long long)totalReadBytes { return totalReadBytes; }
- (unsigned long long)totalWriteBytes { return totalWriteBytes; }
- (unsigned long long)prevReadSectors { return prevReadSectors; }
- (unsigned long long)prevWriteSectors { return prevWriteSectors; }
- (unsigned long long)prevIOTicks { return prevIOTicks; }

@end

@implementation LADiskStats

+ (NSString *)formatRate:(double)bytesPerSec {
    if (!isfinite(bytesPerSec) || bytesPerSec < 0.0) return @"—";
    if (bytesPerSec >= 1024.0 * 1024.0 * 1024.0) {
        return [NSString stringWithFormat:@"%.2f GiB/s", bytesPerSec / (1024.0 * 1024.0 * 1024.0)];
    }
    if (bytesPerSec >= 1024.0 * 1024.0) {
        return [NSString stringWithFormat:@"%.1f MiB/s", bytesPerSec / (1024.0 * 1024.0)];
    }
    if (bytesPerSec >= 1024.0) {
        return [NSString stringWithFormat:@"%.0f KiB/s", bytesPerSec / 1024.0];
    }
    return [NSString stringWithFormat:@"%.0f B/s", bytesPerSec];
}

- (id)init {
    self = [super init];
    if (!self) return nil;
    initHistoryNAN(histReadBps);
    initHistoryNAN(histWriteBps);
    devices = [[NSArray alloc] init];
    return self;
}

+ (LADiskStats *)sampleWithSysRoot:(NSString *)sysRoot
                          procRoot:(NSString *)procRoot
                          previous:(LADiskStats *)prevDisk
                      historyCount:(NSUInteger)count
                            append:(BOOL)append {
    LADiskStats *ds = [[[LADiskStats alloc] init] autorelease];
    double now = LAReadingClock();
    ds->sampleTimestamp = now;

    NSString *path = [procRoot stringByAppendingPathComponent:@"diskstats"];
    FILE *f = fopen([path fileSystemRepresentation], "r");
    NSUInteger copyCount = MIN(count, (NSUInteger)LA_HISTORY_MAX);
    const double *oldRHist = prevDisk ? [prevDisk historyReadBytesPerSec] : NULL;
    const double *oldWHist = prevDisk ? [prevDisk historyWriteBytesPerSec] : NULL;

    if (!f) {
        for (NSUInteger i = 0; i < copyCount; i++) {
            ds->histReadBps[i] = oldRHist ? oldRHist[i] : NAN;
            ds->histWriteBps[i] = oldWHist ? oldWHist[i] : NAN;
        }
        if (append) {
            pushHistoryVal(ds->histReadBps, count, NAN);
            pushHistoryVal(ds->histWriteBps, count, NAN);
        }
        return ds;
    }

    NSFileManager *fm = [NSFileManager defaultManager];
    NSString *sysBlockDir = [sysRoot stringByAppendingPathComponent:@"block"];
    NSArray *blockEntries = [fm contentsOfDirectoryAtPath:sysBlockDir error:NULL];
    BOOL hasSysBlockEntries = ([blockEntries count] > 0);

    NSMutableDictionary *prevByName = [NSMutableDictionary dictionary];
    for (LADiskDevice *d in [prevDisk devices]) {
        if ([d name]) [prevByName setObject:d forKey:[d name]];
    }

    double prevTs = prevDisk ? [prevDisk sampleTimestamp] : 0.0;
    double dt = (prevTs > 0.0) ? (now - prevTs) : 0.0;
    NSMutableArray *devList = [NSMutableArray array];
    char line[512];
    while (fgets(line, sizeof(line), f)) {
        unsigned int major = 0, minor = 0;
        char devBuf[128];
        unsigned long long rComp = 0, rMerg = 0, rSect = 0, rMs = 0;
        unsigned long long wComp = 0, wMerg = 0, wSect = 0, wMs = 0;
        unsigned long long inProg = 0, ioMs = 0, weightedMs = 0;
        int n = sscanf(line, " %u %u %127s %llu %llu %llu %llu %llu %llu %llu %llu %llu %llu %llu",
                       &major, &minor, devBuf,
                       &rComp, &rMerg, &rSect, &rMs,
                       &wComp, &wMerg, &wSect, &wMs,
                       &inProg, &ioMs, &weightedMs);
        if (n < 13) continue;

        NSString *devName = [NSString stringWithUTF8String:devBuf];
        if (!devName || !isWholePhysicalDisk(devName, sysBlockDir, hasSysBlockEntries)) continue;

        LADiskDevice *oldDev = [prevByName objectForKey:devName];
        LADiskDevice *dev = [[[LADiskDevice alloc] initWithName:devName
                                                    readSectors:rSect
                                                   writeSectors:wSect
                                                        ioTicks:ioMs
                                                       previous:oldDev
                                                      deltaTime:dt] autorelease];

        ds->readBytesPerSec += [dev readBytesPerSec];
        ds->writeBytesPerSec += [dev writeBytesPerSec];
        ds->totalReadBytes += [dev totalReadBytes];
        ds->totalWriteBytes += [dev totalWriteBytes];
        if ([dev busyPercent] > ds->busyPercent) ds->busyPercent = [dev busyPercent];
        [devList addObject:dev];
    }
    fclose(f);

    ds->available = ([devList count] > 0);
    [ds->devices release];
    ds->devices = [devList copy];

    for (NSUInteger i = 0; i < copyCount; i++) {
        ds->histReadBps[i] = oldRHist ? oldRHist[i] : NAN;
        ds->histWriteBps[i] = oldWHist ? oldWHist[i] : NAN;
    }
    if (append) {
        pushHistoryVal(ds->histReadBps, count, ds->available ? ds->readBytesPerSec : NAN);
        pushHistoryVal(ds->histWriteBps, count, ds->available ? ds->writeBytesPerSec : NAN);
    }

    return ds;
}

- (void)dealloc {
    [devices release];
    [super dealloc];
}

- (BOOL)available { return available; }
- (double)readBytesPerSec { return readBytesPerSec; }
- (double)writeBytesPerSec { return writeBytesPerSec; }
- (double)busyPercent { return busyPercent; }
- (unsigned long long)totalReadBytes { return totalReadBytes; }
- (unsigned long long)totalWriteBytes { return totalWriteBytes; }
- (double)sampleTimestamp { return sampleTimestamp; }
- (NSArray *)devices { return devices; }
- (const double *)historyReadBytesPerSec { return histReadBps; }
- (const double *)historyWriteBytesPerSec { return histWriteBps; }

@end

// ============================================================================
// LANetInterface & LANetworkStats
// ============================================================================
@implementation LANetInterface

- (id)initWithName:(NSString *)aName
      totalRxBytes:(unsigned long long)rx
      totalTxBytes:(unsigned long long)tx
          previous:(LANetInterface *)oldIface
         deltaTime:(double)dt {
    self = [super init];
    if (!self) return nil;
    name = [aName copy];
    totalRxBytes = rx;
    totalTxBytes = tx;
    if (oldIface && dt > 0.001) {
        unsigned long long oldRx = [oldIface totalRxBytes];
        unsigned long long oldTx = [oldIface totalTxBytes];
        unsigned long long drx = (rx >= oldRx) ? (rx - oldRx) : 0;
        unsigned long long dtx = (tx >= oldTx) ? (tx - oldTx) : 0;
        rxBytesPerSec = (double)drx / dt;
        txBytesPerSec = (double)dtx / dt;
    }
    return self;
}

- (void)dealloc {
    [name release];
    [super dealloc];
}

- (NSString *)name { return name; }
- (double)rxBytesPerSec { return rxBytesPerSec; }
- (double)txBytesPerSec { return txBytesPerSec; }
- (unsigned long long)totalRxBytes { return totalRxBytes; }
- (unsigned long long)totalTxBytes { return totalTxBytes; }

@end

static NSComparisonResult compareNetInterfaces(id a, id b, void *ctx) {
    (void)ctx;
    LANetInterface *ia = (LANetInterface *)a;
    LANetInterface *ib = (LANetInterface *)b;
    double ra = [ia rxBytesPerSec] + [ia txBytesPerSec];
    double rb = [ib rxBytesPerSec] + [ib txBytesPerSec];
    if (ra != rb) return (ra > rb) ? NSOrderedAscending : NSOrderedDescending;
    unsigned long long ta = [ia totalRxBytes] + [ia totalTxBytes];
    unsigned long long tb = [ib totalRxBytes] + [ib totalTxBytes];
    if (ta != tb) return (ta > tb) ? NSOrderedAscending : NSOrderedDescending;
    return [[ia name] compare:[ib name]];
}

@implementation LANetworkStats

- (id)init {
    self = [super init];
    if (!self) return nil;
    initHistoryNAN(histRxBps);
    initHistoryNAN(histTxBps);
    interfaces = [[NSArray alloc] init];
    return self;
}

+ (LANetworkStats *)sampleWithSysRoot:(NSString *)sysRoot
                             procRoot:(NSString *)procRoot
                             previous:(LANetworkStats *)prevNet
                         historyCount:(NSUInteger)count
                               append:(BOOL)append {
    LANetworkStats *ns = [[[LANetworkStats alloc] init] autorelease];
    double now = LAReadingClock();
    ns->sampleTimestamp = now;

    NSString *path = [procRoot stringByAppendingPathComponent:@"net/dev"];
    FILE *f = fopen([path fileSystemRepresentation], "r");
    NSUInteger copyCount = MIN(count, (NSUInteger)LA_HISTORY_MAX);
    const double *oldRxHist = prevNet ? [prevNet historyRxBytesPerSec] : NULL;
    const double *oldTxHist = prevNet ? [prevNet historyTxBytesPerSec] : NULL;

    if (!f) {
        for (NSUInteger i = 0; i < copyCount; i++) {
            ns->histRxBps[i] = oldRxHist ? oldRxHist[i] : NAN;
            ns->histTxBps[i] = oldTxHist ? oldTxHist[i] : NAN;
        }
        if (append) {
            pushHistoryVal(ns->histRxBps, count, NAN);
            pushHistoryVal(ns->histTxBps, count, NAN);
        }
        return ns;
    }

    NSMutableDictionary *prevByName = [NSMutableDictionary dictionary];
    for (LANetInterface *iface in [prevNet interfaces]) {
        if ([iface name]) [prevByName setObject:iface forKey:[iface name]];
    }

    double prevTs = prevNet ? [prevNet sampleTimestamp] : 0.0;
    double dt = (prevTs > 0.0) ? (now - prevTs) : 0.0;
    NSMutableArray *ifList = [NSMutableArray array];
    // Everything a VPN, a bridge or a container carries also passes through
    // the network hardware. Count it there and once.
    NSMutableArray *hardware = [NSMutableArray array];
    char line[512];
    int lineNo = 0;
    while (fgets(line, sizeof(line), f)) {
        lineNo++;
        if (lineNo <= 2) continue;
        char *colon = strchr(line, ':');
        if (!colon) continue;
        *colon = '\0';
        char *start = line;
        while (*start && isspace((unsigned char)*start)) start++;
        char *end = colon;
        while (end > start && isspace((unsigned char)end[-1])) *(--end) = '\0';
        if (!*start || strcmp(start, "lo") == 0) continue;

        unsigned long long rxBytes = 0, txBytes = 0;
        if (sscanf(colon + 1, " %llu %*u %*u %*u %*u %*u %*u %*u %llu",
                   &rxBytes, &txBytes) != 2) {
            continue;
        }

        NSString *ifName = [NSString stringWithUTF8String:start];
        if (!ifName) continue;

        NSString *opPath = [[sysRoot stringByAppendingPathComponent:@"class/net"]
            stringByAppendingPathComponent:[ifName stringByAppendingPathComponent:@"operstate"]];
        NSString *opState = readSysLine(opPath);
        BOOL isOperational = (opState && ([opState caseInsensitiveCompare:@"up"] == NSOrderedSame ||
                                          [opState caseInsensitiveCompare:@"unknown"] == NSOrderedSame));

        if (rxBytes == 0 && txBytes == 0 && !isOperational) continue;

        LANetInterface *oldIface = [prevByName objectForKey:ifName];
        LANetInterface *iface = [[[LANetInterface alloc] initWithName:ifName
                                                         totalRxBytes:rxBytes
                                                         totalTxBytes:txBytes
                                                             previous:oldIface
                                                            deltaTime:dt] autorelease];

        [ifList addObject:iface];
        NSString *device = [[opPath stringByDeletingLastPathComponent] stringByAppendingPathComponent:@"device"];
        if (access([device fileSystemRepresentation], F_OK) == 0) [hardware addObject:iface];
    }
    fclose(f);
    for (LANetInterface *iface in [hardware count] ? hardware : ifList) {
        ns->rxBytesPerSec += [iface rxBytesPerSec];
        ns->txBytesPerSec += [iface txBytesPerSec];
        ns->totalRxBytes += [iface totalRxBytes];
        ns->totalTxBytes += [iface totalTxBytes];
    }

    [ifList sortUsingFunction:compareNetInterfaces context:NULL];
    ns->available = ([ifList count] > 0);
    [ns->interfaces release];
    ns->interfaces = [ifList copy];

    for (NSUInteger i = 0; i < copyCount; i++) {
        ns->histRxBps[i] = oldRxHist ? oldRxHist[i] : NAN;
        ns->histTxBps[i] = oldTxHist ? oldTxHist[i] : NAN;
    }
    if (append) {
        pushHistoryVal(ns->histRxBps, count, ns->available ? ns->rxBytesPerSec : NAN);
        pushHistoryVal(ns->histTxBps, count, ns->available ? ns->txBytesPerSec : NAN);
    }

    return ns;
}

- (void)dealloc {
    [interfaces release];
    [super dealloc];
}

- (BOOL)available { return available; }
- (double)rxBytesPerSec { return rxBytesPerSec; }
- (double)txBytesPerSec { return txBytesPerSec; }
- (unsigned long long)totalRxBytes { return totalRxBytes; }
- (unsigned long long)totalTxBytes { return totalTxBytes; }
- (double)sampleTimestamp { return sampleTimestamp; }
- (NSArray *)interfaces { return interfaces; }
- (const double *)historyRxBytesPerSec { return histRxBps; }
- (const double *)historyTxBytesPerSec { return histTxBps; }

@end

// ============================================================================
// LAPressureStats
// ============================================================================
@implementation LAPressureStats

+ (NSString *)levelLabelForPercent:(double)pct {
    if (!isfinite(pct)) return @"—";
    if (pct < 5.0) return @"Normal";
    if (pct < 25.0) return @"Elevated";
    return @"High";
}

- (id)init {
    self = [super init];
    if (!self) return nil;
    cpuSome10 = NAN;
    cpuSome60 = NAN;
    memSome10 = NAN;
    memFull10 = NAN;
    memSome60 = NAN;
    ioSome10 = NAN;
    ioFull10 = NAN;
    ioSome60 = NAN;
    return self;
}

+ (LAPressureStats *)sampleWithProcRoot:(NSString *)procRoot {
    LAPressureStats *psi = [[[LAPressureStats alloc] init] autorelease];
    NSString *pdir = [procRoot stringByAppendingPathComponent:@"pressure"];
    BOOL gotCPU = parsePSIFile([pdir stringByAppendingPathComponent:@"cpu"],
                               &psi->cpuSome10, &psi->cpuSome60, NULL);
    BOOL gotMem = parsePSIFile([pdir stringByAppendingPathComponent:@"memory"],
                               &psi->memSome10, &psi->memSome60, &psi->memFull10);
    BOOL gotIO = parsePSIFile([pdir stringByAppendingPathComponent:@"io"],
                              &psi->ioSome10, &psi->ioSome60, &psi->ioFull10);
    psi->available = (gotCPU || gotMem || gotIO);
    return psi;
}

- (BOOL)available { return available; }
- (double)cpuSome10 { return cpuSome10; }
- (double)cpuSome60 { return cpuSome60; }
- (double)memSome10 { return memSome10; }
- (double)memFull10 { return memFull10; }
- (double)memSome60 { return memSome60; }
- (double)ioSome10 { return ioSome10; }
- (double)ioFull10 { return ioFull10; }
- (double)ioSome60 { return ioSome60; }

- (double)peakSome10 {
    double peak = NAN;
    double vals[3] = { cpuSome10, memSome10, ioSome10 };
    for (int i = 0; i < 3; i++) {
        if (isfinite(vals[i]) && (!isfinite(peak) || vals[i] > peak)) {
            peak = vals[i];
        }
    }
    return peak;
}

- (NSString *)summaryLabel {
    if (!available) return @"Unavailable";
    return [LAPressureStats levelLabelForPercent:[self peakSome10]];
}

@end

// ============================================================================
// LAServiceEntry
// ============================================================================
@implementation LAServiceEntry

- (id)initWithUnit:(NSString *)aUnit
             scope:(NSString *)aScope
         loadState:(NSString *)aLoad
       activeState:(NSString *)aActive
          subState:(NSString *)aSub
   descriptionText:(NSString *)aDesc
      processCount:(NSUInteger)aCount
        cpuPercent:(double)aCpu
          rssBytes:(unsigned long long)aRss {
    self = [super init];
    if (!self) return nil;
    unit = [aUnit copy];
    scope = [aScope copy];
    loadState = [aLoad copy];
    activeState = [aActive copy];
    subState = [aSub copy];
    descriptionText = [aDesc copy];
    processCount = aCount;
    cpuPercent = aCpu;
    rssBytes = aRss;
    return self;
}

- (void)dealloc {
    [unit release];
    [scope release];
    [loadState release];
    [activeState release];
    [subState release];
    [descriptionText release];
    [super dealloc];
}

- (NSString *)identity {
    return [NSString stringWithFormat:@"%@:%@", scope ?: @"", unit ?: @""];
}

- (NSString *)unit { return unit ?: @""; }
- (NSString *)scope { return scope ?: @""; }
- (NSString *)loadState { return loadState ?: @""; }
- (NSString *)activeState { return activeState ?: @""; }
- (NSString *)subState { return subState ?: @""; }
- (NSString *)descriptionText { return descriptionText ?: @""; }
- (NSUInteger)processCount { return processCount; }
- (double)cpuPercent { return cpuPercent; }
- (unsigned long long)rssBytes { return rssBytes; }

- (BOOL)isRunning {
    return [activeState isEqualToString:@"active"] && [subState isEqualToString:@"running"];
}

- (BOOL)isFailed {
    return [activeState isEqualToString:@"failed"] || [subState isEqualToString:@"failed"];
}

- (NSString *)stateSummary {
    if ([self isFailed]) return @"failed";
    if ([activeState length] && [subState length]) {
        return [NSString stringWithFormat:@"%@ · %@", activeState, subState];
    }
    if ([activeState length]) return activeState;
    if ([subState length]) return subState;
    return @"unknown";
}

@end

// Internal accumulator for cgroup-matched service process stats
@interface LAServiceRollup : NSObject {
@public
    NSUInteger count;
    double cpuPercent;
    unsigned long long rssBytes;
}
@end
@implementation LAServiceRollup
@end

static NSString *runReadOnlyCommand(char *const argv[], int timeoutMs) {
    int pipefd[2];
    if (pipe(pipefd) != 0) return nil;

    pid_t pid = fork();
    if (pid < 0) {
        close(pipefd[0]);
        close(pipefd[1]);
        return nil;
    }
    if (pid == 0) {
        close(pipefd[0]);
        if (dup2(pipefd[1], STDOUT_FILENO) < 0) _exit(127);
        close(pipefd[1]);

        int devnullIn = open("/dev/null", O_RDONLY);
        if (devnullIn >= 0) {
            dup2(devnullIn, STDIN_FILENO);
            if (devnullIn > 2) close(devnullIn);
        }
        int devnullErr = open("/dev/null", O_WRONLY);
        if (devnullErr >= 0) {
            dup2(devnullErr, STDERR_FILENO);
            if (devnullErr > 2) close(devnullErr);
        }
        execvp(argv[0], argv);
        _exit(127);
    }

    close(pipefd[1]);
    int flags = fcntl(pipefd[0], F_GETFL, 0);
    if (flags >= 0) fcntl(pipefd[0], F_SETFL, flags | O_NONBLOCK);

    NSMutableData *buf = [NSMutableData dataWithCapacity:8192];
    const size_t maxBytes = 1024 * 1024;
    double deadline = monotonicSeconds() + (double)timeoutMs / 1000.0;
    BOOL timedOut = NO;
    BOOL eof = NO;

    while (!eof && [buf length] < maxBytes) {
        double remSec = deadline - monotonicSeconds();
        if (remSec <= 0.0) {
            timedOut = YES;
            break;
        }
        int waitMs = (int)(remSec * 1000.0);
        if (waitMs < 1) waitMs = 1;
        struct pollfd pfd;
        pfd.fd = pipefd[0];
        pfd.events = POLLIN;
        pfd.revents = 0;
        int rc = poll(&pfd, 1, waitMs);
        if (rc < 0) {
            if (errno == EINTR) continue;
            break;
        }
        if (rc == 0) {
            timedOut = YES;
            break;
        }
        if (pfd.revents & (POLLIN | POLLHUP | POLLERR)) {
            char chunk[4096];
            for (;;) {
                ssize_t n = read(pipefd[0], chunk, sizeof(chunk));
                if (n > 0) {
                    size_t take = (size_t)n;
                    if ([buf length] + take > maxBytes) take = maxBytes - [buf length];
                    [buf appendBytes:chunk length:take];
                    if ([buf length] >= maxBytes) break;
                } else if (n == 0) {
                    eof = YES;
                    break;
                } else {
                    if (errno == EAGAIN || errno == EWOULDBLOCK) break;
                    if (errno == EINTR) continue;
                    eof = YES;
                    break;
                }
            }
        }
    }

    close(pipefd[0]);
    if (timedOut) {
        kill(pid, SIGKILL);
    }
    int status = 0;
    while (waitpid(pid, &status, 0) < 0 && errno == EINTR) {
    }

    if (timedOut || [buf length] == 0) return nil;
    NSString *out = [[[NSString alloc] initWithData:buf encoding:NSUTF8StringEncoding] autorelease];
    if (!out) {
        out = [[[NSString alloc] initWithData:buf encoding:NSISOLatin1StringEncoding] autorelease];
    }
    return out;
}

static NSComparisonResult compareServices(id a, id b, void *ctx) {
    (void)ctx;
    LAServiceEntry *sa = (LAServiceEntry *)a;
    LAServiceEntry *sb = (LAServiceEntry *)b;

    BOOL fa = [sa isFailed], fb = [sb isFailed];
    if (fa != fb) return fa ? NSOrderedAscending : NSOrderedDescending;

    BOOL ra = [sa isRunning], rb = [sb isRunning];
    if (ra != rb) return ra ? NSOrderedAscending : NSOrderedDescending;

    if (ra && rb) {
        double ca = [sa cpuPercent], cb = [sb cpuPercent];
        if (fabs(ca - cb) > 1e-6) return (ca > cb) ? NSOrderedAscending : NSOrderedDescending;
        unsigned long long ma = [sa rssBytes], mb = [sb rssBytes];
        if (ma != mb) return (ma > mb) ? NSOrderedAscending : NSOrderedDescending;
    }

    NSComparisonResult r = [[sa unit] caseInsensitiveCompare:[sb unit]];
    if (r != NSOrderedSame) return r;
    return [[sa scope] compare:[sb scope]];
}

static void appendSystemctlOutput(NSString *output,
                                  NSString *scope,
                                  NSDictionary *unitStats,
                                  NSMutableSet *seenIds,
                                  NSMutableArray *outList) {
    if (![output length]) return;
    NSArray *lines = [output componentsSeparatedByCharactersInSet:[NSCharacterSet newlineCharacterSet]];
    NSCharacterSet *ws = [NSCharacterSet whitespaceCharacterSet];
    for (NSString *rawLine in lines) {
        NSString *line = [rawLine stringByTrimmingCharactersInSet:ws];
        if (![line length]) continue;

        const char *p = [line UTF8String];
        if (!p || !*p) continue;
        char tok[4][256];
        int tokCount = 0;
        while (tokCount < 4) {
            while (*p && isspace((unsigned char)*p)) p++;
            if (!*p) break;
            const char *start = p;
            while (*p && !isspace((unsigned char)*p)) p++;
            size_t len = (size_t)(p - start);
            if (len >= sizeof(tok[0])) len = sizeof(tok[0]) - 1;
            memcpy(tok[tokCount], start, len);
            tok[tokCount][len] = '\0';
            tokCount++;
        }
        if (tokCount < 4) continue;
        while (*p && isspace((unsigned char)*p)) p++;

        NSString *unit = [NSString stringWithUTF8String:tok[0]];
        if (![unit hasSuffix:@".service"]) continue;
        NSString *load = [NSString stringWithUTF8String:tok[1]] ?: @"";
        NSString *active = [NSString stringWithUTF8String:tok[2]] ?: @"";
        NSString *sub = [NSString stringWithUTF8String:tok[3]] ?: @"";
        NSString *desc = *p ? ([NSString stringWithUTF8String:p] ?: @"") : @"";

        NSString *ident = [NSString stringWithFormat:@"%@:%@", scope, unit];
        if ([seenIds containsObject:ident]) continue;
        [seenIds addObject:ident];

        LAServiceRollup *rollup = [unitStats objectForKey:unit];
        LAServiceEntry *entry = [[[LAServiceEntry alloc]
            initWithUnit:unit
                   scope:scope
               loadState:load
             activeState:active
                subState:sub
         descriptionText:desc
            processCount:rollup ? rollup->count : 0
              cpuPercent:rollup ? MIN(100.0, rollup->cpuPercent) : 0.0
                rssBytes:rollup ? rollup->rssBytes : 0ULL] autorelease];
        [outList addObject:entry];
    }
}

// ============================================================================
// LASystemTelemetry
// ============================================================================
static NSComparisonResult compareTempSensors(id a, id b, void *ctx) {
    (void)ctx;
    LATempSensor *sa = (LATempSensor *)a;
    LATempSensor *sb = (LATempSensor *)b;
    if ([sa category] != [sb category]) {
        return ([sa category] < [sb category]) ? NSOrderedAscending : NSOrderedDescending;
    }
    NSComparisonResult r = [[sa label] caseInsensitiveCompare:[sb label]];
    if (r != NSOrderedSame) return r;
    return [[sa sensorID] compare:[sb sensorID]];
}

static NSComparisonResult compareFanSensors(id a, id b, void *ctx) {
    (void)ctx;
    LAFanSensor *fa = (LAFanSensor *)a;
    LAFanSensor *fb = (LAFanSensor *)b;
    NSComparisonResult r = [[fa label] caseInsensitiveCompare:[fb label]];
    if (r != NSOrderedSame) return r;
    return [[fa sensorID] compare:[fb sensorID]];
}

@implementation LASystemTelemetry

+ (NSArray *)sampleServicesWithProcesses:(NSArray *)processes {
    NSMutableDictionary *unitStats = [NSMutableDictionary dictionary];
    for (LAProcessEntry *p in processes) {
        NSString *u = [p cgroupUnit];
        if (![u length]) continue;
        LAServiceRollup *rollup = [unitStats objectForKey:u];
        if (!rollup) {
            rollup = [[[LAServiceRollup alloc] init] autorelease];
            [unitStats setObject:rollup forKey:u];
        }
        rollup->count += 1;
        rollup->cpuPercent += [p cpuPercent];
        rollup->rssBytes += [p rssBytes];
    }

    NSMutableArray *list = [NSMutableArray array];
    NSMutableSet *seenIds = [NSMutableSet set];

    const char *fixtureEnv = getenv("LUMEN_ACTIVITY_SERVICES_FILE");
    if (fixtureEnv && fixtureEnv[0] != '\0') {
        FILE *f = fopen(fixtureEnv, "r");
        if (f) {
            char line[1024];
            while (fgets(line, sizeof(line), f)) {
                size_t len = strlen(line);
                while (len > 0 && (line[len - 1] == '\n' || line[len - 1] == '\r')) {
                    line[--len] = '\0';
                }
                if (len == 0 || line[0] == '#') continue;
                NSString *nsLine = [NSString stringWithUTF8String:line];
                if (!nsLine) continue;
                NSArray *parts = [nsLine componentsSeparatedByString:@"\t"];
                if ([parts count] < 5) continue;
                NSString *scope = [[parts objectAtIndex:0] stringByTrimmingCharactersInSet:
                    [NSCharacterSet whitespaceCharacterSet]];
                NSString *unit = [[parts objectAtIndex:1] stringByTrimmingCharactersInSet:
                    [NSCharacterSet whitespaceCharacterSet]];
                NSString *load = [[parts objectAtIndex:2] stringByTrimmingCharactersInSet:
                    [NSCharacterSet whitespaceCharacterSet]];
                NSString *active = [[parts objectAtIndex:3] stringByTrimmingCharactersInSet:
                    [NSCharacterSet whitespaceCharacterSet]];
                NSString *sub = [[parts objectAtIndex:4] stringByTrimmingCharactersInSet:
                    [NSCharacterSet whitespaceCharacterSet]];
                NSString *desc = @"";
                if ([parts count] > 5) {
                    NSArray *tail = [parts subarrayWithRange:NSMakeRange(5, [parts count] - 5)];
                    desc = [[tail componentsJoinedByString:@" "] stringByTrimmingCharactersInSet:
                        [NSCharacterSet whitespaceCharacterSet]];
                }
                if (![unit length]) continue;
                NSString *ident = [NSString stringWithFormat:@"%@:%@", scope, unit];
                if ([seenIds containsObject:ident]) continue;
                [seenIds addObject:ident];

                LAServiceRollup *rollup = [unitStats objectForKey:unit];
                LAServiceEntry *entry = [[[LAServiceEntry alloc]
                    initWithUnit:unit
                           scope:scope
                       loadState:load
                     activeState:active
                        subState:sub
                 descriptionText:desc
                    processCount:rollup ? rollup->count : 0
                      cpuPercent:rollup ? MIN(100.0, rollup->cpuPercent) : 0.0
                        rssBytes:rollup ? rollup->rssBytes : 0ULL] autorelease];
                [list addObject:entry];
            }
            fclose(f);
        }
    } else {
        char *userArgv[] = {
            "systemctl", "--user", "list-units", "--type=service",
            "--all", "--no-pager", "--no-legend", "--plain", NULL
        };
        NSString *userOut = runReadOnlyCommand(userArgv, 1500);
        appendSystemctlOutput(userOut, @"User", unitStats, seenIds, list);

        char *sysArgv[] = {
            "systemctl", "list-units", "--type=service",
            "--all", "--no-pager", "--no-legend", "--plain", NULL
        };
        NSString *sysOut = runReadOnlyCommand(sysArgv, 1500);
        appendSystemctlOutput(sysOut, @"System", unitStats, seenIds, list);
    }

    [list sortUsingFunction:compareServices context:NULL];
    return list;
}

+ (NSString *)sysRoot {
    const char *env = getenv("LUMEN_ACTIVITY_SYS_ROOT");
    if (env && env[0] != '\0') return [NSString stringWithUTF8String:env];
    return @"/sys";
}

+ (NSString *)procRoot {
    const char *env = getenv("LUMEN_ACTIVITY_PROC_ROOT");
    if (env && env[0] != '\0') return [NSString stringWithUTF8String:env];
    return @"/proc";
}

+ (void)sampleGPUDevice:(NSString *)devicePath
              suspended:(BOOL)suspended
               tempEdge:(double *)outEdge
            tempHotspot:(double *)outHotspot
                tempMem:(double *)outMem
                 fanRPM:(double *)outFanRPM
             powerWatts:(double *)outPowerWatts
           coreClockMHz:(double *)outCoreClockMHz
            memClockMHz:(double *)outMemClockMHz {
    if (outEdge) *outEdge = NAN;
    if (outHotspot) *outHotspot = NAN;
    if (outMem) *outMem = NAN;
    if (outFanRPM) *outFanRPM = NAN;
    if (outPowerWatts) *outPowerWatts = NAN;
    if (outCoreClockMHz) *outCoreClockMHz = NAN;
    if (outMemClockMHz) *outMemClockMHz = NAN;

    if (suspended || ![devicePath length] || isDeviceRuntimeSuspended(devicePath)) {
        return;
    }

    double edge = NAN, hotspot = NAN, mem = NAN, fallbackEdge = NAN;
    double fan = NAN, watts = NAN, coreClock = NAN, memClock = NAN, hwmonFreqMHz = NAN;

    NSFileManager *fm = [NSFileManager defaultManager];
    NSString *hwmonRoot = [devicePath stringByAppendingPathComponent:@"hwmon"];
    NSArray *hwmons = [[fm contentsOfDirectoryAtPath:hwmonRoot error:NULL]
        sortedArrayUsingSelector:@selector(compare:)];

    for (NSString *hdir in hwmons) {
        if (![hdir hasPrefix:@"hwmon"]) continue;
        NSString *hpath = [hwmonRoot stringByAppendingPathComponent:hdir];
        if (isHwmonRuntimeSuspended(hpath)) continue;

        NSArray *files = [fm contentsOfDirectoryAtPath:hpath error:NULL];
        NSArray *tempChans = sortedChannelNumbers(files, "temp", "_input");
        for (NSNumber *num in tempChans) {
            int n = [num intValue];
            long long milli = 0;
            NSString *inPath = [hpath stringByAppendingPathComponent:
                [NSString stringWithFormat:@"temp%d_input", n]];
            if (!readSysLL(inPath, &milli)) continue;
            double c = (double)milli / 1000.0;
            if (c < -40.0 || c > 150.0 || c <= 2.0) continue;

            NSString *lbl = readSysLine([hpath stringByAppendingPathComponent:
                [NSString stringWithFormat:@"temp%d_label", n]]);
            NSString *ll = [lbl lowercaseString];
            if ([ll rangeOfString:@"edge"].location != NSNotFound) {
                if (!isfinite(edge)) edge = c;
            } else if ([ll rangeOfString:@"junction"].location != NSNotFound ||
                       [ll rangeOfString:@"hotspot"].location != NSNotFound) {
                if (!isfinite(hotspot)) hotspot = c;
            } else if ([ll rangeOfString:@"mem"].location != NSNotFound) {
                if (!isfinite(mem)) mem = c;
            } else if (![lbl length]) {
                if (n == 1 && !isfinite(edge)) edge = c;
                else if (!isfinite(fallbackEdge)) fallbackEdge = c;
            }
        }
        if (!isfinite(edge) && isfinite(fallbackEdge)) {
            edge = fallbackEdge;
        }

        if (!isfinite(fan)) {
            double fval = NAN;
            if (readSysDouble([hpath stringByAppendingPathComponent:@"fan1_input"], &fval) &&
                fval >= 0.0 && fval <= 30000.0) {
                fan = fval;
            }
        }

        if (!isfinite(watts)) {
            double uw = NAN;
            BOOL gotP = readSysDouble([hpath stringByAppendingPathComponent:@"power1_average"], &uw);
            if (!gotP) gotP = readSysDouble([hpath stringByAppendingPathComponent:@"power1_input"], &uw);
            if (gotP) {
                double w = uw / 1e6;
                if (isfinite(w) && w >= 0.0 && w <= 2000.0) watts = w;
            }
        }

        if (!isfinite(hwmonFreqMHz)) {
            double hz = NAN;
            if (readSysDouble([hpath stringByAppendingPathComponent:@"freq1_input"], &hz) &&
                hz > 0.0 && hz <= 5e10) {
                hwmonFreqMHz = hz / 1e6;
            }
        }
    }

    parseActiveDPMClockMHz([devicePath stringByAppendingPathComponent:@"pp_dpm_sclk"], &coreClock);
    if (!isfinite(coreClock) && isfinite(hwmonFreqMHz)) {
        coreClock = hwmonFreqMHz;
    }
    parseActiveDPMClockMHz([devicePath stringByAppendingPathComponent:@"pp_dpm_mclk"], &memClock);

    if (outEdge) *outEdge = edge;
    if (outHotspot) *outHotspot = hotspot;
    if (outMem) *outMem = mem;
    if (outFanRPM) *outFanRPM = fan;
    if (outPowerWatts) *outPowerWatts = watts;
    if (outCoreClockMHz) *outCoreClockMHz = coreClock;
    if (outMemClockMHz) *outMemClockMHz = memClock;
}

+ (LASystemTelemetry *)sampleWithPrevious:(LASystemTelemetry *)previous
                                gpuInodes:(NSSet *)gpuInodes
                             historyCount:(NSUInteger)count
                                   append:(BOOL)append {
    LASystemTelemetry *tel = [[[LASystemTelemetry alloc] init] autorelease];
    NSString *sysRoot = [self sysRoot];
    NSString *procRoot = [self procRoot];
    NSFileManager *fm = [NSFileManager defaultManager];

    NSMutableDictionary *prevTemps = [NSMutableDictionary dictionary];
    for (LATempSensor *t in [previous temperatures]) {
        if ([t sensorID]) [prevTemps setObject:t forKey:[t sensorID]];
    }
    NSMutableDictionary *prevFans = [NSMutableDictionary dictionary];
    for (LAFanSensor *fn in [previous fans]) {
        if ([fn sensorID]) [prevFans setObject:fn forKey:[fn sensorID]];
    }

    NSMutableArray *tempList = [NSMutableArray array];
    NSMutableArray *fanList = [NSMutableArray array];
    double gpuHwmonBestTemp = NAN;
    BOOL hasNonAcpiTemp = NO;

    NSString *hwmonRoot = [sysRoot stringByAppendingPathComponent:@"class/hwmon"];
    NSArray *hwmons = [[fm contentsOfDirectoryAtPath:hwmonRoot error:NULL]
        sortedArrayUsingSelector:@selector(compare:)];

    for (NSString *hdir in hwmons) {
        if (![hdir hasPrefix:@"hwmon"]) continue;
        NSString *hpath = [hwmonRoot stringByAppendingPathComponent:hdir];
        NSString *driver = readSysLine([hpath stringByAppendingPathComponent:@"name"]) ?: hdir;
        unsigned long long devInode = statInode([hpath stringByAppendingPathComponent:@"device"]);
        BOOL isOwnedGPU = (devInode != 0 && [gpuInodes containsObject:[NSNumber numberWithUnsignedLongLong:devInode]]);
        BOOL suspended = isHwmonRuntimeSuspended(hpath);

        if (suspended) {
            // Never open sensor value files on runtime-suspended devices!
            if (isOwnedGPU) continue;
            NSArray *files = [fm contentsOfDirectoryAtPath:hpath error:NULL];
            NSArray *tempChans = sortedChannelNumbers(files, "temp", "_input");
            for (NSNumber *num in tempChans) {
                int n = [num intValue];
                NSString *sid = (devInode != 0)
                    ? [NSString stringWithFormat:@"hwmon:%@:%llu:temp%d", driver, devInode, n]
                    : [NSString stringWithFormat:@"hwmon:%@:%@:temp%d", driver, hdir, n];
                LATempSensor *old = [prevTemps objectForKey:sid];
                LATempSensor *s = [[[LATempSensor alloc]
                    initWithID:sid
                         label:(old ? [old label] : friendlyTempLabel(driver, nil, n))
                        driver:driver
                      category:(old ? [old category] : categorizeTemp(driver, nil))
                       celsius:NAN
                    maxCelsius:NAN
                   critCelsius:NAN
                     suspended:YES
                   deviceInode:devInode] autorelease];
                [tempList addObject:s];
            }
            NSArray *fanChans = sortedChannelNumbers(files, "fan", "_input");
            for (NSNumber *num in fanChans) {
                int n = [num intValue];
                NSString *sid = (devInode != 0)
                    ? [NSString stringWithFormat:@"hwmon:%@:%llu:fan%d", driver, devInode, n]
                    : [NSString stringWithFormat:@"hwmon:%@:%@:fan%d", driver, hdir, n];
                LAFanSensor *old = [prevFans objectForKey:sid];
                LAFanSensor *fs = [[[LAFanSensor alloc]
                    initWithID:sid
                         label:(old ? [old label] : [NSString stringWithFormat:@"Fan %d", n])
                        driver:driver
                           rpm:NAN
                    pwmPercent:NAN
                     suspended:YES
                   deviceInode:devInode] autorelease];
                [fanList addObject:fs];
            }
            continue;
        }

        NSArray *files = [fm contentsOfDirectoryAtPath:hpath error:NULL];
        NSArray *tempChans = sortedChannelNumbers(files, "temp", "_input");

        if (isOwnedGPU) {
            // Owned by LAGPU cards; skip generic temps/fans, only update headlineGPUTempCelsius.
            for (NSNumber *num in tempChans) {
                int n = [num intValue];
                long long milli = 0;
                NSString *inPath = [hpath stringByAppendingPathComponent:
                    [NSString stringWithFormat:@"temp%d_input", n]];
                if (!readSysLL(inPath, &milli)) continue;
                double c = (double)milli / 1000.0;
                if (c <= 2.0 || c > 150.0) continue;
                if (!isfinite(gpuHwmonBestTemp) || c > gpuHwmonBestTemp) {
                    gpuHwmonBestTemp = c;
                }
            }
            continue;
        }

        double seenChipVals[64];
        NSUInteger seenChipCount = 0;
        BOOL isAcpiTZ = ([[driver lowercaseString] isEqualToString:@"acpitz"]);

        for (NSNumber *num in tempChans) {
            int n = [num intValue];
            long long milli = 0;
            NSString *inPath = [hpath stringByAppendingPathComponent:
                [NSString stringWithFormat:@"temp%d_input", n]];
            if (!readSysLL(inPath, &milli)) continue;
            double c = (double)milli / 1000.0;
            if (c <= 2.0 || c > 150.0) continue;

            NSString *rawLabel = readSysLine([hpath stringByAppendingPathComponent:
                [NSString stringWithFormat:@"temp%d_label", n]]);
            BOOL isUnlabeled = ![rawLabel length];

            if (isUnlabeled) {
                BOOL dup = NO;
                for (NSUInteger i = 0; i < seenChipCount; i++) {
                    if (fabs(seenChipVals[i] - c) < 0.05) {
                        dup = YES;
                        break;
                    }
                }
                if (dup) continue;
            }
            if (seenChipCount < 64) {
                seenChipVals[seenChipCount++] = c;
            }

            NSString *sid = (devInode != 0)
                ? [NSString stringWithFormat:@"hwmon:%@:%llu:temp%d", driver, devInode, n]
                : [NSString stringWithFormat:@"hwmon:%@:%@:temp%d", driver, hdir, n];
            double maxC = NAN, critC = NAN;
            long long maxM = 0;
            if (readSysLL([hpath stringByAppendingPathComponent:
                    [NSString stringWithFormat:@"temp%d_max", n]], &maxM)) {
                double mc = (double)maxM / 1000.0;
                if (mc > 0.0 && mc <= 200.0) maxC = mc;
            }
            long long critM = 0;
            if (readSysLL([hpath stringByAppendingPathComponent:
                    [NSString stringWithFormat:@"temp%d_crit", n]], &critM)) {
                double cc = (double)critM / 1000.0;
                if (cc > 0.0 && cc <= 200.0) critC = cc;
            }

            LATempSensor *s = [[[LATempSensor alloc]
                initWithID:sid
                     label:friendlyTempLabel(driver, rawLabel, n)
                    driver:driver
                  category:categorizeTemp(driver, rawLabel)
                   celsius:c
                maxCelsius:maxC
               critCelsius:critC
                 suspended:NO
               deviceInode:devInode] autorelease];

            if (!isAcpiTZ) hasNonAcpiTemp = YES;
            [tempList addObject:s];
        }

        NSArray *fanChans = sortedChannelNumbers(files, "fan", "_input");
        for (NSNumber *num in fanChans) {
            int n = [num intValue];
            double rpmVal = NAN;
            NSString *inPath = [hpath stringByAppendingPathComponent:
                [NSString stringWithFormat:@"fan%d_input", n]];
            if (!readSysDouble(inPath, &rpmVal)) continue;
            if (rpmVal < 0.0 || rpmVal > 30000.0) continue;

            NSString *sid = (devInode != 0)
                ? [NSString stringWithFormat:@"hwmon:%@:%llu:fan%d", driver, devInode, n]
                : [NSString stringWithFormat:@"hwmon:%@:%@:fan%d", driver, hdir, n];
            NSString *rawLabel = readSysLine([hpath stringByAppendingPathComponent:
                [NSString stringWithFormat:@"fan%d_label", n]]);
            NSString *fanLabel = [rawLabel length] ? rawLabel : [NSString stringWithFormat:@"Fan %d", n];

            double pwmPct = NAN;
            double pwmVal = NAN;
            if (readSysDouble([hpath stringByAppendingPathComponent:
                    [NSString stringWithFormat:@"pwm%d", n]], &pwmVal) &&
                pwmVal >= 0.0 && pwmVal <= 255.0) {
                pwmPct = MIN(100.0, MAX(0.0, (pwmVal / 255.0) * 100.0));
            }

            LAFanSensor *fs = [[[LAFanSensor alloc]
                initWithID:sid
                     label:fanLabel
                    driver:driver
                       rpm:rpmVal
                pwmPercent:pwmPct
                 suspended:NO
               deviceInode:devInode] autorelease];
            [fanList addObject:fs];
        }
    }

    // Filter out static dummy unlabeled acpitz zones (<= 20.5°C) when real hwmon sensors exist
    if (hasNonAcpiTemp && [tempList count] > 0) {
        NSMutableArray *filtered = [NSMutableArray arrayWithCapacity:[tempList count]];
        for (LATempSensor *s in tempList) {
            BOOL isDummyAcpi = ([[[s driver] lowercaseString] isEqualToString:@"acpitz"] &&
                                [[s label] hasPrefix:@"ACPI Zone "] &&
                                isfinite([s celsius]) && [s celsius] <= 20.5);
            if (!isDummyAcpi) [filtered addObject:s];
        }
        tempList = filtered;
    }

    // Fallback to /sys/class/thermal/thermal_zone* ONLY if hwmon yielded zero temperature sensors
    if ([tempList count] == 0) {
        NSString *tzRoot = [sysRoot stringByAppendingPathComponent:@"class/thermal"];
        NSArray *zones = [[fm contentsOfDirectoryAtPath:tzRoot error:NULL]
            sortedArrayUsingSelector:@selector(compare:)];
        for (NSString *zdir in zones) {
            if (![zdir hasPrefix:@"thermal_zone"]) continue;
            NSString *zpath = [tzRoot stringByAppendingPathComponent:zdir];
            long long milli = 0;
            if (!readSysLL([zpath stringByAppendingPathComponent:@"temp"], &milli)) continue;
            double c = (double)milli / 1000.0;
            if (c <= 2.0 || c > 150.0) continue;
            NSString *type = readSysLine([zpath stringByAppendingPathComponent:@"type"]) ?: zdir;

            LATempSensor *s = [[[LATempSensor alloc]
                initWithID:[NSString stringWithFormat:@"thermal:%@", zdir]
                     label:friendlyTempLabel(type, nil, 1)
                    driver:type
                  category:categorizeTemp(type, type)
                   celsius:c
                maxCelsius:NAN
               critCelsius:NAN
                 suspended:NO
               deviceInode:0] autorelease];
            [tempList addObject:s];
        }
    }

    // Filter out redundant 0 RPM acpi_fan entries when non-acpi_fan sensors exist
    BOOL hasNonAcpiFan = NO;
    for (LAFanSensor *fs in fanList) {
        if (![[[fs driver] lowercaseString] isEqualToString:@"acpi_fan"]) {
            hasNonAcpiFan = YES;
            break;
        }
    }
    if (hasNonAcpiFan) {
        NSMutableArray *filteredFans = [NSMutableArray arrayWithCapacity:[fanList count]];
        for (LAFanSensor *fs in fanList) {
            BOOL isRedundant = ([[[fs driver] lowercaseString] isEqualToString:@"acpi_fan"] &&
                                isfinite([fs rpm]) && [fs rpm] <= 0.0);
            if (!isRedundant) [filteredFans addObject:fs];
        }
        fanList = filteredFans;
    }

    // Preserve 60-sample histories by sensorID
    for (LATempSensor *s in tempList) {
        [s applyHistoryFrom:[prevTemps objectForKey:[s sensorID]] count:count append:append];
    }
    for (LAFanSensor *fs in fanList) {
        [fs applyHistoryFrom:[prevFans objectForKey:[fs sensorID]] count:count append:append];
    }

    [tempList sortUsingFunction:compareTempSensors context:NULL];
    [fanList sortUsingFunction:compareFanSensors context:NULL];

    [tel->temperatures release];
    tel->temperatures = [tempList copy];
    [tel->fans release];
    tel->fans = [fanList copy];

    // Compute headline CPU & GPU temperatures
    double primaryCPUTemp = NAN;
    BOOL primaryCPUIsPreferred = NO;
    double highestCPUTemp = NAN;
    double highestAnyTemp = NAN;
    double highestGPUTemp = gpuHwmonBestTemp;

    for (LATempSensor *s in tel->temperatures) {
        double c = [s celsius];
        if (!isfinite(c)) continue;
        if (!isfinite(highestAnyTemp) || c > highestAnyTemp) {
            highestAnyTemp = c;
        }
        if ([s category] == LASensorCPU) {
            if (!isfinite(highestCPUTemp) || c > highestCPUTemp) {
                highestCPUTemp = c;
            }
            NSString *dl = [[s driver] lowercaseString] ?: @"";
            if ([dl isEqualToString:@"k10temp"] || [dl isEqualToString:@"coretemp"] ||
                [dl isEqualToString:@"zenpower"]) {
                NSString *ll = [[s label] lowercaseString] ?: @"";
                BOOL isPrimaryLabel = ([ll rangeOfString:@"tctl"].location != NSNotFound ||
                                       [ll rangeOfString:@"tdie"].location != NSNotFound ||
                                       [ll rangeOfString:@"package"].location != NSNotFound);
                if (!isfinite(primaryCPUTemp) || (isPrimaryLabel && !primaryCPUIsPreferred)) {
                    primaryCPUTemp = c;
                    primaryCPUIsPreferred = isPrimaryLabel;
                }
            }
        } else if ([s category] == LASensorGPU) {
            if (!isfinite(highestGPUTemp) || c > highestGPUTemp) {
                highestGPUTemp = c;
            }
        }
    }

    if (isfinite(primaryCPUTemp)) tel->headlineCPUTempCelsius = primaryCPUTemp;
    else if (isfinite(highestCPUTemp)) tel->headlineCPUTempCelsius = highestCPUTemp;
    else tel->headlineCPUTempCelsius = highestAnyTemp;

    if (!isfinite(highestGPUTemp)) {
        NSString *drmRoot = [sysRoot stringByAppendingPathComponent:@"class/drm"];
        NSArray *drmEntries = [[fm contentsOfDirectoryAtPath:drmRoot error:NULL]
            sortedArrayUsingSelector:@selector(compare:)];
        for (NSString *entry in drmEntries) {
            const char *node = [entry UTF8String];
            if (strncmp(node, "card", 4) != 0 || !node[4] ||
                strspn(node + 4, "0123456789") != strlen(node + 4)) continue;
            NSString *devPath = [[drmRoot stringByAppendingPathComponent:entry]
                stringByAppendingPathComponent:@"device"];
            if (isDeviceRuntimeSuspended(devPath)) continue;
            double edge = NAN, hot = NAN, mem = NAN;
            [self sampleGPUDevice:devPath
                        suspended:NO
                         tempEdge:&edge
                      tempHotspot:&hot
                          tempMem:&mem
                           fanRPM:NULL
                       powerWatts:NULL
                     coreClockMHz:NULL
                      memClockMHz:NULL];
            double best = isfinite(edge) ? edge : (isfinite(hot) ? hot : mem);
            if (isfinite(best) && (!isfinite(highestGPUTemp) || best > highestGPUTemp)) {
                highestGPUTemp = best;
            }
        }
    }

    tel->headlineGPUTempCelsius = highestGPUTemp;

    NSUInteger copyCount = MIN(count, (NSUInteger)LA_HISTORY_MAX);
    const double *oldCPUHist = previous ? [previous historyCPUTemp] : NULL;
    const double *oldGPUHist = previous ? [previous historyGPUTemp] : NULL;
    for (NSUInteger i = 0; i < copyCount; i++) {
        tel->histCPUTemp[i] = oldCPUHist ? oldCPUHist[i] : NAN;
        tel->histGPUTemp[i] = oldGPUHist ? oldGPUHist[i] : NAN;
    }
    if (append) {
        pushHistoryVal(tel->histCPUTemp, count, tel->headlineCPUTempCelsius);
        pushHistoryVal(tel->histGPUTemp, count, tel->headlineGPUTempCelsius);
    }

    tel->power = [[LAPowerStatus sampleWithSysRoot:sysRoot
                                          previous:[previous power]
                                      historyCount:count
                                            append:append] retain];
    tel->disk = [[LADiskStats sampleWithSysRoot:sysRoot
                                       procRoot:procRoot
                                       previous:[previous disk]
                                   historyCount:count
                                         append:append] retain];
    tel->network = [[LANetworkStats sampleWithSysRoot:sysRoot
                                             procRoot:procRoot
                                             previous:[previous network]
                                         historyCount:count
                                               append:append] retain];
    tel->pressure = [[LAPressureStats sampleWithProcRoot:procRoot] retain];

    return tel;
}

- (id)init {
    self = [super init];
    if (!self) return nil;
    temperatures = [[NSArray alloc] init];
    fans = [[NSArray alloc] init];
    headlineCPUTempCelsius = NAN;
    headlineGPUTempCelsius = NAN;
    initHistoryNAN(histCPUTemp);
    initHistoryNAN(histGPUTemp);
    return self;
}

- (void)dealloc {
    [temperatures release];
    [fans release];
    [power release];
    [disk release];
    [network release];
    [pressure release];
    [super dealloc];
}

- (NSArray *)temperatures { return temperatures; }
- (NSArray *)fans { return fans; }
- (LAPowerStatus *)power { return power; }
- (LADiskStats *)disk { return disk; }
- (LANetworkStats *)network { return network; }
- (LAPressureStats *)pressure { return pressure; }
- (double)headlineCPUTempCelsius { return headlineCPUTempCelsius; }
- (double)headlineGPUTempCelsius { return headlineGPUTempCelsius; }
- (const double *)historyCPUTemp { return histCPUTemp; }
- (const double *)historyGPUTemp { return histGPUTemp; }

@end
