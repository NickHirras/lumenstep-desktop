// SPDX-License-Identifier: GPL-2.0-or-later
#import "SystemSensors.h"
#import "ProcSampler.h"
#import "ProcessSource.h"
#import "KeptFiles.h"
#include <ctype.h>
#include <dirent.h>
#include <errno.h>
#include <fcntl.h>
#include <gio/gio.h>
#include <math.h>
#include <signal.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <strings.h>
#include <sys/stat.h>
#include <time.h>
#include <unistd.h>

#include "KeptFiles.inc"

static NSArray *partsOf(LANeeds needs, BOOL keys) {
    static const struct { LANeeds need; NSString *name, *key; } parts[] = {
        { LANeedProcesses, @"processes", @"processes" },
        { LANeedActivity, @"process owners and power", @"processActivity" },
        { LANeedCommands, @"commands", @"commands" },
        { LANeedTemperatures, @"temperatures and fans", @"temperatures" },
        { LANeedPower, @"battery and clocks", @"power" },
        { LANeedDisk, @"disk I/O", @"disk" },
        { LANeedNetwork, @"network", @"network" },
        { LANeedPressure, @"pressure", @"pressure" },
        { LANeedGraphics, @"GPUs", @"gpus" },
    };
    NSMutableArray *list = [NSMutableArray array];
    for (size_t i=0; i<sizeof(parts)/sizeof(*parts); i++)
        if (needs & parts[i].need) [list addObject:keys ? parts[i].key : parts[i].name];
    return list;
}
NSString *LANamesOfNeeds(LANeeds needs) { return [partsOf(needs,NO) componentsJoinedByString:@", "]; }
NSArray *LAKeysOfNeeds(LANeeds needs) { return partsOf(needs,YES); }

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

// The numbers N of the names "<prefix>N<suffix>" in a folder, or of either suffix, in order.
enum { MostChannels = 64 };
static int channels(const LAFolder *folder, const char *prefix, const char *suffix, const char *other, int *out) {
    int count = 0;
    for (NSUInteger i=0; i<folder->count && count<MostChannels; i++) {
        int number = parseChannelNumber(folder->names[i],prefix,suffix), at = 0;
        if (number < 0 && other) number = parseChannelNumber(folder->names[i],prefix,other);
        if (number < 0) continue;
        while (at < count && out[at] < number) at++;
        if (at < count && out[at] == number) continue;
        memmove(out+at+1,out+at,(size_t)(count-at)*sizeof(int));
        out[at] = number;
        count++;
    }
    return count;
}

// Files are named by their folder and a format for the name.
static const char *in(const char *folder, const char *format, ...) __attribute__((format(printf,2,3)));
static const char *in(const char *folder, const char *format, ...) {
    static char path[PATH_MAX];     // inside a reading, so one thread at a time
    int length = snprintf(path,sizeof(path),"%s/",folder);
    va_list more;
    va_start(more,format);
    vsnprintf(path+length,sizeof(path)-(size_t)length,format,more);
    va_end(more);
    return path;
}
static LAText *now(const char *path) { return LARead(path,LAEveryReading,0); }

// The next line of `*at`, as much of it as fits. sscanf looks for the end of all it is given each time, so give
// it a line and not the file.
static BOOL nextLine(const char **at, char *line, size_t size) {
    if (!**at) return NO;
    const char *end = strchrnul(*at,'\n');
    size_t length = MIN((size_t)(end-*at),size-1);
    memcpy(line,*at,length);
    line[length] = 0;
    *at = *end ? end+1 : end;
    return YES;
}
// The disk or network card of a reading that has this name.
static id called(NSArray *list, NSString *name) {
    for (id one in list) if ([[one name] isEqualToString:name]) return one;
    return nil;
}
static LAText *nameOf(const char *path) { return LARead(path,LANameReadings,0); }

// A device that sleeps, or is on its way there or back. Opening its values would wake it.
static BOOL asleep(const char *device) {
    const char *status = now(in(device,"power/runtime_status"))->line;
    return status && (!strcmp(status,"suspended") || !strcmp(status,"suspending") || !strcmp(status,"resuming"));
}

// The active "*" line of an AMD card's pp_dpm_sclk or pp_dpm_mclk, such as "1: 2100Mhz *".
static double activeClock(const LAText *text) {
    for (const char *line = text->length > 0 ? text->text : NULL; line && *line; ) {
        const char *end = strchrnul(line,'\n');
        const char *star = memchr(line,'*',(size_t)(end-line)), *at = memchr(line,':',(size_t)(end-line));
        for (at = at ? at+1 : line; star && at < end; ) {
            if (!isdigit((unsigned char)*at)) { at++; continue; }
            char *after = NULL;
            double value = strtod(at,&after);
            at = after;
            while (*after == ' ' || *after == '\t') after++;
            if (!strncasecmp(after,"mhz",3) && value <= 50000.0) return value;
        }
        line = *end ? end+1 : end;
    }
    return NAN;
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

static BOOL extractPSIField(const char *line, const char *key, double *outVal) {
    const char *pos = strstr(line, key);
    if (!pos) return NO;
    pos += strlen(key);
    char *end = NULL;
    errno = 0;
    double v = strtod(pos, &end);
    if (errno || end == pos || !(v >= 0.0 && v <= 100.0)) return NO;
    if (outVal) *outVal = v;
    return YES;
}


static BOOL parsePressure(const LAText *text, double *some10, double *some60, double *full10) {
    BOOL any = NO;
    for (const char *line = text->length > 0 ? text->text : NULL; line && *line; ) {
        const char *end = strchrnul(line,'\n');
        char one[256];
        snprintf(one,sizeof(one),"%.*s",(int)(end-line),line);
        if (!strncmp(one,"some ",5)) {
            any |= extractPSIField(one,"avg10=",some10);
            any |= extractPSIField(one,"avg60=",some60);
        } else if (full10 && !strncmp(one,"full ",5)) any |= extractPSIField(one,"avg10=",full10);
        line = *end ? end+1 : end;
    }
    return any;
}

static BOOL isBatteryLikeHwmonDriver(const char *driver) {
    return !strncasecmp(driver,"bat",3) || strcasestr(driver,"battery") || !strncasecmp(driver,"ucsi",4) ||
        !strncasecmp(driver,"hid",3);
}

// What a sensor is called and belongs to. It is made once, and every reading shares it.
@interface LASensorName : NSObject {
@public
    NSString *sensorID, *label, *driver;
    LASensorCategory category;
    unsigned long long deviceInode;
    BOOL acpi;          // the firmware's own zone
    BOOL acpiFan;       // and its own fan
    BOOL unnamedZone;   // a zone the firmware gives no name
    BOOL processor, package;    // the processor's own sensor, and the one that stands for all of it
}
@end
@implementation LASensorName
- (void)dealloc {
    [sensorID release];
    [label release];
    [driver release];
    [super dealloc];
}
@end

static LASensorName *sensorName(NSString *sensorID, NSString *driver, NSString *label, LASensorCategory category,
                                unsigned long long inode) {
    LASensorName *name = [[[LASensorName alloc] init] autorelease];
    name->sensorID = [sensorID copy];
    name->driver = [driver copy];
    name->label = [label copy];
    name->category = category;
    name->deviceInode = inode;
    const char *who = [driver UTF8String];
    name->acpi = !strcasecmp(who,"acpitz");
    name->acpiFan = !strcasecmp(who,"acpi_fan");
    name->unnamedZone = name->acpi && [label hasPrefix:@"ACPI Zone "];
    name->processor = category == LASensorCPU && (!strcasecmp(who,"k10temp") || !strcasecmp(who,"coretemp") ||
        !strcasecmp(who,"zenpower"));
    NSString *low = [label lowercaseString];
    name->package = [low rangeOfString:@"tctl"].location != NSNotFound ||
        [low rangeOfString:@"tdie"].location != NSNotFound || [low rangeOfString:@"package"].location != NSNotFound;
    return name;
}

// One sensor's figures in a reading, before the snapshot has an object for it.
typedef struct {
    LASensorName *name;
    double value, high, critical;   // a fan has its power in percent for `high`
    BOOL suspended;
} LASensorReading;

// ============================================================================
// Private internal helpers declared via categories
// ============================================================================
@interface LATempSensor (Private)
- (id)initWithReading:(const LASensorReading *)reading after:(LATempSensor *)old count:(NSUInteger)count
    append:(BOOL)append gap:(BOOL)gap;
@end

@interface LAFanSensor (Private)
- (id)initWithReading:(const LASensorReading *)reading after:(LAFanSensor *)old count:(NSUInteger)count
    append:(BOOL)append gap:(BOOL)gap;
@end

@interface LASystemTelemetry (Private)
// Also what a reading left out, for the charts.
- (NSArray *)allTemperatures;
- (NSArray *)allFans;
@end

@interface LAPowerStatus (Private)
+ (LAPowerStatus *)sampleWithSysRoot:(const char *)root needs:(LANeeds)needs previous:(LAPowerStatus *)before
    historyCount:(NSUInteger)count append:(BOOL)append gap:(BOOL)gap;
// Knows nothing but the chart, for a reading that left power out.
+ (LAPowerStatus *)unknownAfter:(LAPowerStatus *)battery;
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
- (void)forgetRates;
@end

@interface LADiskStats (Private)
+ (LADiskStats *)sampleWithSysRoot:(const char *)root procRoot:(const char *)procRoot wanted:(BOOL)wanted
    previous:(LADiskStats *)before historyCount:(NSUInteger)count append:(BOOL)append gap:(BOOL)gap;
@end

@interface LANetInterface (Private)
- (id)initWithName:(NSString *)aName
      totalRxBytes:(unsigned long long)rx
      totalTxBytes:(unsigned long long)tx
          previous:(LANetInterface *)oldIface
         deltaTime:(double)dt;
- (void)forgetRates;
@end

@interface LANetworkStats (Private)
+ (LANetworkStats *)sampleWithSysRoot:(const char *)root procRoot:(const char *)procRoot wanted:(BOOL)wanted
    previous:(LANetworkStats *)before historyCount:(NSUInteger)count append:(BOOL)append gap:(BOOL)gap;
@end

@interface LAPressureStats (Private)
+ (LAPressureStats *)sampleWithProcRoot:(const char *)procRoot wanted:(BOOL)wanted;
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
          cpuCores:(double)aCores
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

- (id)initWithReading:(const LASensorReading *)reading after:(LATempSensor *)old count:(NSUInteger)count
    append:(BOOL)append gap:(BOOL)gap {
    if (!(self = [super init])) return nil;
    name = [reading->name retain];
    celsius = reading->value;
    maxCelsius = reading->high;
    critCelsius = reading->critical;
    suspended = reading->suspended;
    double value = gap ? NAN : celsius;
    history = LAExtend(old ? old->history : (LATrack){0},1,count,append,&value);
    return self;
}

- (void)dealloc {
    [name release];
    [history.held release];
    [super dealloc];
}

- (LASensorName *)known { return name; }
- (NSString *)sensorID { return name->sensorID; }
- (NSString *)label { return name->label; }
- (NSString *)driver { return name->driver; }
- (LASensorCategory)category { return name->category; }
- (double)celsius { return celsius; }
- (double)maxCelsius { return maxCelsius; }
- (double)critCelsius { return critCelsius; }
- (BOOL)suspended { return suspended; }
- (unsigned long long)deviceInode { return name->deviceInode; }
- (const double *)historyCelsius { return LAColumn(history,0); }

- (LASensorAlert)alertLevel {
    if (!isfinite(celsius)) return LASensorNormal;
    if (isfinite(critCelsius) && celsius >= critCelsius - 3.0) return LASensorCritical;
    if (isfinite(maxCelsius) && celsius >= maxCelsius - 5.0) return LASensorWarm;
    if (!isfinite(critCelsius) && !isfinite(maxCelsius)) {
        double crit = 85.0, warm = 72.0;
        switch (name->category) {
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

- (id)initWithReading:(const LASensorReading *)reading after:(LAFanSensor *)old count:(NSUInteger)count
    append:(BOOL)append gap:(BOOL)gap {
    if (!(self = [super init])) return nil;
    name = [reading->name retain];
    rpm = reading->value;
    pwmPercent = reading->high;
    suspended = reading->suspended;
    double value = gap ? NAN : rpm;
    history = LAExtend(old ? old->history : (LATrack){0},1,count,append,&value);
    return self;
}

- (void)dealloc {
    [name release];
    [history.held release];
    [super dealloc];
}

- (LASensorName *)known { return name; }
- (NSString *)sensorID { return name->sensorID; }
- (NSString *)label { return name->label; }
- (NSString *)driver { return name->driver; }
- (double)rpm { return rpm; }
- (double)pwmPercent { return pwmPercent; }
- (BOOL)suspended { return suspended; }
- (unsigned long long)deviceInode { return name->deviceInode; }
- (const double *)historyRPM { return LAColumn(history,0); }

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
    if (!isfinite(seconds) || seconds < 0.0 || seconds > 1e12) return @"—";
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
    cpuFreqMaxMHz = NAN;    return self;
}

// The first battery of the computer itself, not of a mouse or a keyboard.
- (void)readSupplies:(const char *)root onlyBattery:(BOOL)onlyBattery {
    char folder[PATH_MAX/2], path[PATH_MAX-300];
    snprintf(folder,sizeof(folder),"%s/class/power_supply",root);
    LAFolder *supplies = LAList(folder);
    for (NSUInteger i=0; i<supplies->count; i++) {
        snprintf(path,sizeof(path),"%s/%s",folder,supplies->names[i]);
        LAFolder *files = LAList(path);
        const char *type = LAHas(files,"type") ? now(in(path,"type"))->line : NULL;
        if (!type) continue;
        if (!strcmp(type,"Mains")) {
            long long online = 0;
            if (!onlyBattery && LAHas(files,"online") && LAInteger(now(in(path,"online")),&online)) {
                available = YES;
                if (online == 1) onAC = YES;
            }
            continue;
        }
        if (strcmp(type,"Battery") || hasBattery) continue;
        const char *scope = LAHas(files,"scope") ? now(in(path,"scope"))->line : NULL;
        if (scope && !strcasecmp(scope,"Device")) continue;
        hasBattery = YES;
        available = YES;
        if (LAHas(files,"status")) batteryStatus = [LALine(now(in(path,"status"))) retain];

        // Read before anything is worked out, so that they belong together.
        enum { Capacity, EnergyNow, EnergyFull, ChargeNow, ChargeFull, Volts, Amperes, Watts, Heat, Figures };
        static const char *names[Figures] = { "capacity", "energy_now", "energy_full", "charge_now", "charge_full",
            "voltage_now", "current_now", "power_now", "temp" };
        double value[Figures];
        BOOL has[Figures];
        for (int f=0; f<Figures; f++) {
            value[f] = NAN;
            has[f] = LAHas(files,names[f]) && LADouble(now(in(path,"%s",names[f])),&value[f]);
        }
        if (has[Capacity] && value[Capacity] >= 0.0 && value[Capacity] <= 100.0) batteryPercent = value[Capacity];
        else if (has[EnergyNow] && has[EnergyFull] && value[EnergyFull] > 0.0)
            batteryPercent = MIN(100.0, MAX(0.0, (value[EnergyNow] / value[EnergyFull]) * 100.0));
        else if (has[ChargeNow] && has[ChargeFull] && value[ChargeFull] > 0.0)
            batteryPercent = MIN(100.0, MAX(0.0, (value[ChargeNow] / value[ChargeFull]) * 100.0));

        double watts = has[Watts] ? fabs(value[Watts]) / 1e6
            : has[Amperes] && has[Volts] ? (fabs(value[Amperes]) * fabs(value[Volts])) / 1e12 : NAN;
        if (isfinite(watts) && watts <= 2000.0) batteryPowerWatts = watts;
        double heat = value[Heat] / 10.0;
        if (has[Heat] && heat >= -20.0 && heat <= 100.0) batteryTempCelsius = heat;

        double left = NAN, full = NAN;
        if (has[EnergyNow] && value[EnergyNow] >= 0.0) left = value[EnergyNow] / 1e6;
        else if (has[ChargeNow] && has[Volts] && value[ChargeNow] >= 0.0 && value[Volts] > 0.0)
            left = (value[ChargeNow] * value[Volts]) / 1e12;
        if (has[EnergyFull] && value[EnergyFull] > 0.0) full = value[EnergyFull] / 1e6;
        else if (has[ChargeFull] && has[Volts] && value[ChargeFull] > 0.0 && value[Volts] > 0.0)
            full = (value[ChargeFull] * value[Volts]) / 1e12;
        if (!isfinite(batteryPowerWatts) || batteryPowerWatts <= 0.1 || !isfinite(left) || !batteryStatus) continue;
        if ([batteryStatus caseInsensitiveCompare:@"Discharging"] == NSOrderedSame)
            timeRemainingSeconds = (left / batteryPowerWatts) * 3600.0;
        else if ([batteryStatus caseInsensitiveCompare:@"Charging"] == NSOrderedSame && isfinite(full) && full > left)
            timeRemainingSeconds = ((full - left) / batteryPowerWatts) * 3600.0;
        if (timeRemainingSeconds > 1e12) timeRemainingSeconds = NAN;
    }
}

// What the chips measure of their own, except a battery's and what a sleeping device would say.
- (void)readPackagePower:(const char *)root {
    char folder[PATH_MAX/2], path[PATH_MAX-600], device[PATH_MAX-300];
    snprintf(folder,sizeof(folder),"%s/class/hwmon",root);
    LAFolder *chips = LAList(folder);
    double sum = 0.0;
    BOOL any = NO;
    for (NSUInteger i=0; i<chips->count; i++) {
        if (strncmp(chips->names[i],"hwmon",5)) continue;
        snprintf(path,sizeof(path),"%s/%s",folder,chips->names[i]);
        LAFolder *files = LAList(path);
        int numbers[MostChannels];
        int count = channels(files,"power","_average","_input",numbers);
        if (!count) continue;
        snprintf(device,sizeof(device),"%s/device",path);
        if (LAHas(files,"device") && asleep(device)) continue;
        if (isBatteryLikeHwmonDriver(nameOf(in(path,"name"))->line ?: "")) continue;
        for (int n=0; n<count; n++) {
            char average[32], input[32];
            snprintf(average,sizeof(average),"power%d_average",numbers[n]);
            snprintf(input,sizeof(input),"power%d_input",numbers[n]);
            double microwatts = NAN;
            if (!(LAHas(files,average) && LADouble(now(in(path,"%s",average)),&microwatts)) &&
                !(LAHas(files,input) && LADouble(now(in(path,"%s",input)),&microwatts))) continue;
            double watts = microwatts / 1e6;
            if (watts < 0.0 || watts > 2000.0) continue;
            sum += watts;
            any = YES;
        }
    }
    if (!any) return;
    packagePowerWatts = sum;
    available = YES;
}

- (void)readClocks:(const char *)root {
    char folder[PATH_MAX/2], path[PATH_MAX-300];
    snprintf(folder,sizeof(folder),"%s/devices/system/cpu",root);
    LAFolder *processors = LAList(folder);
    // One that is switched off takes files away that would still answer.
    if (LAHas(processors,"online")) {
        LAText *online = now(in(folder,"online"));
        if (online->made && online->madeFrom != online->change) {
            forgetBelow(folder);
            online = now(in(folder,"online"));
        }
        LALine(online);
    }
    double sum = 0.0, least = INFINITY, most = -INFINITY;
    NSUInteger count = 0;
    for (NSUInteger i=0; i<processors->count; i++) {
        const char *name = processors->names[i];
        if (strncmp(name,"cpu",3) || !name[3] || strspn(name+3,"0123456789") != strlen(name+3)) continue;
        snprintf(path,sizeof(path),"%s/%s",folder,name);
        double khz = NAN;
        if (LADouble(now(in(path,"cpufreq/scaling_cur_freq")),&khz) && khz > 0.0 && khz < 5e7) {
            double mhz = khz / 1000.0;
            sum += mhz;
            least = MIN(least,mhz);
            most = MAX(most,mhz);
            count++;
        }
        if (!cpuGovernor && (cpuGovernor = [LALine(now(in(path,"cpufreq/scaling_governor"))) retain])) available = YES;
        unsigned long long throttled = 0;
        if (LACounter(now(in(path,"thermal_throttle/core_throttle_count")),&throttled)) {
            hasThrottleInfo = YES;
            available = YES;
            thermalThrottleCount += throttled;
        }
    }
    if (count) {
        cpuFreqAvgMHz = sum / (double)count;
        cpuFreqMinMHz = least;
        cpuFreqMaxMHz = most;
        available = YES;
    }
    if ((powerProfile = [LALine(now(in(root,"firmware/acpi/platform_profile"))) retain])) available = YES;
}

+ (LAPowerStatus *)sampleWithSysRoot:(const char *)root needs:(LANeeds)needs previous:(LAPowerStatus *)before
    historyCount:(NSUInteger)count append:(BOOL)append gap:(BOOL)gap {
    LAPowerStatus *status = [[[LAPowerStatus alloc] init] autorelease];
    BOOL wanted = (needs & LANeedPower) != 0;
    // Each process's share needs what the battery gives, whoever looks at the battery.
    if (wanted || needs & LANeedActivity) [status readSupplies:root onlyBattery:!wanted];
    if (wanted) {
        [status readPackagePower:root];
        [status readClocks:root];
    }
    double watts = wanted && !gap ? [status headlinePowerWatts] : NAN;
    status->history = LAExtend(before ? before->history : (LATrack){0},1,count,append,&watts);
    return status;
}

+ (LAPowerStatus *)unknownAfter:(LAPowerStatus *)battery {
    LAPowerStatus *status = [[[LAPowerStatus alloc] init] autorelease];
    status->history = LAExtend(battery->history,1,0,NO,NULL);
    return status;
}

- (void)dealloc {
    [batteryStatus release];
    [cpuGovernor release];
    [powerProfile release];
    [history.held release];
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
- (NSString *)timeRemainingUntil {
    if (!isfinite(timeRemainingSeconds)) return nil;
    return [batteryStatus caseInsensitiveCompare:@"Charging"] == NSOrderedSame ? @"full" : @"empty";
}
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
- (const double *)historyPowerWatts { return LAColumn(history,0); }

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
- (void)forgetRates { readBytesPerSec = writeBytesPerSec = busyPercent = NAN; }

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
    devices = [[NSArray alloc] init];
    return self;
}

+ (LADiskStats *)sampleWithSysRoot:(const char *)root procRoot:(const char *)procRoot wanted:(BOOL)wanted
    previous:(LADiskStats *)before historyCount:(NSUInteger)count append:(BOOL)append gap:(BOOL)gap {
    LADiskStats *ds = [[[LADiskStats alloc] init] autorelease];
    double clock = LAReadingClock();
    ds->sampleTimestamp = wanted ? clock : 0.0;
    LAText *file = wanted ? LARead(in(procRoot,"diskstats"),LAEveryReading,LAWhole) : NULL;
    if (file && file->length >= 0) {
        LAFolder *blocks = LAList(in(root,"block"));
        double dt = !gap && before && before->sampleTimestamp > 0.0 ? clock-before->sampleTimestamp : 0.0;
        NSMutableArray *found = [NSMutableArray array];
        const char *text = file->text;
        for (char line[512]; nextLine(&text,line,sizeof(line)); ) {
            char name[128];
            unsigned long long sectorsRead = 0, sectorsWritten = 0, busy = 0;
            int parsed = sscanf(line," %*u %*u %127s %*u %*u %llu %*u %*u %*u %llu %*u %*u %llu",
                name,&sectorsRead,&sectorsWritten,&busy);
            if (parsed < 4 || isExcludedBlockDeviceName(name)) continue;
            if (blocks->count ? !LAHas(blocks,name) : !matchesWholePhysicalDiskPattern(name)) continue;
            NSString *title = [NSString stringWithUTF8String:name];
            // The same name again is the same disk, and counts once.
            if (!title || called(found,title)) continue;
            LADiskDevice *old = before ? called(before->devices,title) : nil;
            if (old) title = [old name];
            LADiskDevice *device = [[LADiskDevice alloc] initWithName:title readSectors:sectorsRead
                writeSectors:sectorsWritten ioTicks:busy previous:old deltaTime:dt];
            ds->readBytesPerSec += [device readBytesPerSec];
            ds->writeBytesPerSec += [device writeBytesPerSec];
            ds->totalReadBytes += [device totalReadBytes];
            ds->totalWriteBytes += [device totalWriteBytes];
            ds->busyPercent = MAX(ds->busyPercent,[device busyPercent]);
            [found addObject:device];
            [device release];
        }
        ds->available = [found count] > 0;
        [ds->devices release];
        ds->devices = [found copy];
    }
    // The reading before left the disks out, so there is nothing to count from. That is not a rate of zero.
    if (before && !gap && before->sampleTimestamp <= 0.0 && ds->available) {
        ds->readBytesPerSec = ds->writeBytesPerSec = ds->busyPercent = NAN;
        for (LADiskDevice *one in ds->devices) [one forgetRates];
    }
    BOOL measured = ds->available && !gap;
    double values[] = { measured ? ds->readBytesPerSec : NAN, measured ? ds->writeBytesPerSec : NAN };
    ds->history = LAExtend(before ? before->history : (LATrack){0},2,count,append,values);
    return ds;
}

- (void)dealloc {
    [devices release];
    [history.held release];
    [super dealloc];
}


- (BOOL)available { return available; }
- (double)readBytesPerSec { return readBytesPerSec; }
- (double)writeBytesPerSec { return writeBytesPerSec; }
- (double)busyPercent { return busyPercent; }
- (unsigned long long)totalReadBytes { return totalReadBytes; }
- (unsigned long long)totalWriteBytes { return totalWriteBytes; }
- (NSArray *)devices { return devices; }
- (const double *)historyReadBytesPerSec { return LAColumn(history,0); }
- (const double *)historyWriteBytesPerSec { return LAColumn(history,1); }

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
- (void)forgetRates { rxBytesPerSec = txBytesPerSec = NAN; }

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
    interfaces = [[NSArray alloc] init];
    return self;
}

+ (LANetworkStats *)sampleWithSysRoot:(const char *)root procRoot:(const char *)procRoot wanted:(BOOL)wanted
    previous:(LANetworkStats *)before historyCount:(NSUInteger)count append:(BOOL)append gap:(BOOL)gap {
    LANetworkStats *ns = [[[LANetworkStats alloc] init] autorelease];
    double clock = LAReadingClock();
    ns->sampleTimestamp = wanted ? clock : 0.0;
    LAText *file = wanted ? LARead(in(procRoot,"net/dev"),LAEveryReading,LAWhole) : NULL;
    if (file && file->length >= 0) {
        char folder[PATH_MAX-300];
        snprintf(folder,sizeof(folder),"%s/class/net",root);
        // Another network card may take a name over. One that is not listed has nothing to ask for.
        LAFolder *cards = LAList(folder);
        double dt = !gap && before && before->sampleTimestamp > 0.0 ? clock-before->sampleTimestamp : 0.0;
        NSMutableArray *found = [NSMutableArray array];
        // Everything a VPN, a bridge or a container carries also passes through
        // the network hardware. Count it there and once.
        NSMutableArray *hardware = [NSMutableArray array];
        int number = 0;
        const char *text = file->text;
        for (char line[512]; nextLine(&text,line,sizeof(line)); ) {
            const char *colon = strchr(line,':'), *start = line;
            if (++number <= 2 || !colon) continue;      // the heading
            while (start < colon && isspace((unsigned char)*start)) start++;
            char name[256];
            size_t length = MIN((size_t)(colon-start),sizeof(name)-1);
            memcpy(name,start,length);
            while (length && isspace((unsigned char)name[length-1])) length--;
            name[length] = 0;
            if (!length || !strcmp(name,"lo")) continue;
            unsigned long long received = 0, sent = 0;
            if (sscanf(colon+1," %llu %*u %*u %*u %*u %*u %*u %*u %llu",&received,&sent) != 2) continue;

            NSString *title = [NSString stringWithUTF8String:name];
            if (!title || called(found,title)) continue;
            BOOL listed = LAHas(cards,name);
            if (!received && !sent) {
                const char *state = !listed ? NULL : now(in(folder,"%s/operstate",name))->line;
                if (!state || (strcasecmp(state,"up") && strcasecmp(state,"unknown"))) continue;
            }
            LANetInterface *old = before ? called(before->interfaces,title) : nil;
            if (old) title = [old name];
            LANetInterface *interface = [[LANetInterface alloc] initWithName:title totalRxBytes:received
                totalTxBytes:sent previous:old deltaTime:dt];
            [found addObject:interface];
            if (listed && LAInode(in(folder,"%s/device",name))) [hardware addObject:interface];
            [interface release];
        }
        for (LANetInterface *one in [hardware count] ? hardware : found) {
            ns->rxBytesPerSec += [one rxBytesPerSec];
            ns->txBytesPerSec += [one txBytesPerSec];
            ns->totalRxBytes += [one totalRxBytes];
            ns->totalTxBytes += [one totalTxBytes];
        }
        [found sortUsingFunction:compareNetInterfaces context:NULL];
        ns->available = [found count] > 0;
        [ns->interfaces release];
        ns->interfaces = [found copy];
    }
    if (before && !gap && before->sampleTimestamp <= 0.0 && ns->available) {     // as for the disks
        ns->rxBytesPerSec = ns->txBytesPerSec = NAN;
        for (LANetInterface *one in ns->interfaces) [one forgetRates];
    }
    BOOL measured = ns->available && !gap;
    double values[] = { measured ? ns->rxBytesPerSec : NAN, measured ? ns->txBytesPerSec : NAN };
    ns->history = LAExtend(before ? before->history : (LATrack){0},2,count,append,values);
    return ns;
}

- (void)dealloc {
    [interfaces release];
    [history.held release];
    [super dealloc];
}


- (BOOL)available { return available; }
- (double)rxBytesPerSec { return rxBytesPerSec; }
- (double)txBytesPerSec { return txBytesPerSec; }
- (unsigned long long)totalRxBytes { return totalRxBytes; }
- (unsigned long long)totalTxBytes { return totalTxBytes; }
- (NSArray *)interfaces { return interfaces; }
- (const double *)historyRxBytesPerSec { return LAColumn(history,0); }
- (const double *)historyTxBytesPerSec { return LAColumn(history,1); }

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

+ (LAPressureStats *)sampleWithProcRoot:(const char *)procRoot wanted:(BOOL)wanted {
    LAPressureStats *psi = [[[LAPressureStats alloc] init] autorelease];
    if (!wanted) return psi;
    BOOL processor = parsePressure(now(in(procRoot,"pressure/cpu")),&psi->cpuSome10,&psi->cpuSome60,NULL);
    BOOL memory = parsePressure(now(in(procRoot,"pressure/memory")),&psi->memSome10,&psi->memSome60,&psi->memFull10);
    BOOL disk = parsePressure(now(in(procRoot,"pressure/io")),&psi->ioSome10,&psi->ioSome60,&psi->ioFull10);
    psi->available = processor || memory || disk;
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
          cpuCores:(double)aCores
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
    cpuCores = aCores;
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
- (double)cpuCorePercent { return cpuPercent * cpuCores; }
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
    double cpuPercent, cpuCores;
    unsigned long long rssBytes;
}
@end
@implementation LAServiceRollup
@end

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

static NSString *busText(const char *text) {
    return [NSString stringWithUTF8String:text] ?: @"";
}

// The services one systemd manager has loaded, asked over its bus. None where there is no manager to ask.
static void appendBusUnits(GBusType type, NSString *scope, NSMutableArray *rows) {
    GDBusConnection *bus = g_bus_get_sync(type,NULL,NULL);
    if (!bus) return;
    // A bus that goes away leaves the list empty. It does not end the app. (The session's is the menus' too.)
    if (type == G_BUS_TYPE_SYSTEM) g_dbus_connection_set_exit_on_close(bus,FALSE);
    GVariant *reply = g_dbus_connection_call_sync(bus,"org.freedesktop.systemd1","/org/freedesktop/systemd1",
        "org.freedesktop.systemd1.Manager","ListUnits",NULL,G_VARIANT_TYPE("(a(ssssssouso))"),
        G_DBUS_CALL_FLAGS_NO_AUTO_START,1500,NULL,NULL);
    g_object_unref(bus);
    if (!reply) return;
    GVariantIter *units = NULL;
    g_variant_get(reply,"(a(ssssssouso))",&units);
    const char *unit, *description, *load, *active, *sub;
    while (g_variant_iter_next(units,"(&s&s&s&s&s&s&ou&s&o)",&unit,&description,&load,&active,&sub,
            NULL,NULL,NULL,NULL,NULL))
        if (g_str_has_suffix(unit,".service"))
            [rows addObject:[NSArray arrayWithObjects:scope,busText(unit),busText(load),busText(active),
                busText(sub),busText(description),nil]];
    g_variant_iter_free(units);
    g_variant_unref(reply);
}
// ============================================================================
// LASystemTelemetry
// ============================================================================
static int compareReadings(const LASensorReading *a, const LASensorReading *b) {
    if (a->name->category != b->name->category) return a->name->category < b->name->category ? -1 : 1;
    NSComparisonResult order = [a->name->label caseInsensitiveCompare:b->name->label];
    return (int)(order ?: [a->name->sensorID compare:b->name->sensorID]);
}
// Few, and nearly always in order already.
static void sortReadings(LASensorReading *readings, NSUInteger count) {
    for (NSUInteger i=1; i<count; i++) {
        LASensorReading one = readings[i];
        NSUInteger at = i;
        while (at && compareReadings(&one,&readings[at-1]) < 0) { readings[at] = readings[at-1]; at--; }
        readings[at] = one;
    }
}

// The sensor of this name in the snapshot before.
static id sameSensor(NSArray *before, LASensorName *name) {
    for (LATempSensor *old in before)
        if ([old known] == name || [[old known]->sensorID isEqual:name->sensorID]) return old;
    return nil;
}

// A temperature as Linux gives it, in thousandths. The range a sensor can mean leaves out one that is not
// connected.
static BOOL degrees(const char *path, double *celsius) {
    long long thousandths = 0;
    if (!LAInteger(now(path),&thousandths)) return NO;
    *celsius = (double)thousandths / 1000.0;
    return *celsius > 2.0 && *celsius <= 150.0;
}
static double limitOf(const LAFolder *files, const char *path, int number, const char *which) {
    char name[32];
    long long thousandths = 0;
    snprintf(name,sizeof(name),"temp%d_%s",number,which);
    if (!LAHas(files,name) || !LAInteger(nameOf(in(path,"%s",name)),&thousandths)) return NAN;
    double celsius = (double)thousandths / 1000.0;
    return celsius > 0.0 && celsius <= 200.0 ? celsius : NAN;
}
static LAText *labelOf(const LAFolder *files, const char *path, const char *kind, int number) {
    char name[32];
    snprintf(name,sizeof(name),"%s%d_label",kind,number);
    return LAHas(files,name) ? nameOf(in(path,"%s",name)) : NULL;
}

// The same files are below the card and in the list of all sensors. Take them from the list, so that a
// reading reads each once.
static void sensorFolder(const char *device, const char *name, char *path, size_t size) {
    char listed[PATH_MAX-300], owner[PATH_MAX];
    snprintf(listed,sizeof(listed),"%s/class/hwmon",[[LASystemTelemetry sysRoot] UTF8String]);
    if (LAHas(LAList(listed),name)) {
        snprintf(owner,sizeof(owner),"%s/%s/device",listed,name);
        struct stat info;
        unsigned long long inode = LAInode(owner);
        if (inode && stat(device,&info) == 0 && info.st_ino == inode) {
            snprintf(path,size,"%s/%s",listed,name);
            return;
        }
    }
    snprintf(path,size,"%s/hwmon/%s",device,name);
}

void LAReadCard(const char *device, LACardReadings *out) {
    *out = (LACardReadings){ NAN, NAN, NAN, NAN, NAN, NAN, NAN };
    double frequency = NAN;
    char path[PATH_MAX-100];
    LAFolder *chips = LAList(in(device,"hwmon"));
    for (NSUInteger i=0; i<chips->count; i++) {
        if (strncmp(chips->names[i],"hwmon",5)) continue;
        sensorFolder(device,chips->names[i],path,sizeof(path));
        LAFolder *files = LAList(path);
        int numbers[MostChannels];
        int count = channels(files,"temp","_input",NULL,numbers);
        for (int n=0; n<count; n++) {
            double celsius;
            if (!degrees(in(path,"temp%d_input",numbers[n]),&celsius)) continue;
            LAText *label = labelOf(files,path,"temp",numbers[n]);
            const char *said = label && label->line ? label->line : "edge";
            double *which = strcasestr(said,"edge") ? &out->edge
                : strcasestr(said,"junction") || strcasestr(said,"hotspot") ? &out->hotspot
                : strcasestr(said,"mem") ? &out->memory : NULL;
            if (which && !isfinite(*which)) *which = celsius;
        }
        double value;
        if (!isfinite(out->fan) && LAHas(files,"fan1_input") && LADouble(now(in(path,"fan1_input")),&value) &&
            value >= 0.0 && value <= 30000.0) out->fan = value;
        if (!isfinite(out->watts) &&
            ((LAHas(files,"power1_average") && LADouble(now(in(path,"power1_average")),&value)) ||
             (LAHas(files,"power1_input") && LADouble(now(in(path,"power1_input")),&value))) &&
            value >= 0.0 && value / 1e6 <= 2000.0) out->watts = value / 1e6;
        if (!isfinite(frequency) && LAHas(files,"freq1_input") && LADouble(now(in(path,"freq1_input")),&value) &&
            value > 0.0 && value <= 5e10) frequency = value / 1e6;
    }
    out->coreClock = activeClock(now(in(device,"pp_dpm_sclk")));
    if (!isfinite(out->coreClock)) out->coreClock = frequency;
    out->memoryClock = activeClock(now(in(device,"pp_dpm_mclk")));
}

enum { MostSensors = 512 };
typedef struct { LASensorReading readings[MostSensors]; NSUInteger count; } LASensorList;

static void addReading(LASensorList *list, LASensorReading reading) {
    if (list->count < MostSensors) list->readings[list->count++] = reading;
}

// The name of a chip's channel, made again only when its files say something else.
static LASensorName *channelName(LAText *input, const char *kind, int number, LAText *driver, NSString *chip,
                                 LAText *label, unsigned long long inode) {
    unsigned long long from = ((unsigned long long)driver->change << 32) | (label ? label->change : 0);
    if (input->made && input->madeFrom == from) return input->made;
    NSString *who = LALine(driver) ?: chip, *said = label ? LALine(label) : nil;
    NSString *sensorID = inode ? [NSString stringWithFormat:@"hwmon:%@:%llu:%s%d",who,inode,kind,number]
        : [NSString stringWithFormat:@"hwmon:%@:%@:%s%d",who,chip,kind,number];
    BOOL fan = !strcmp(kind,"fan");
    LASensorName *name = sensorName(sensorID,who,!fan ? friendlyTempLabel(who,said,number)
        : said ?: [NSString stringWithFormat:@"Fan %d",number],fan ? LASensorBoard : categorizeTemp(who,said),inode);
    [input->made release];
    input->made = [name retain];
    input->madeFrom = from;
    return name;
}

// All temperatures and fans but a graphics card's own, which its card shows. Gives the highest of those.
static double readChips(const char *root, NSArray *cards, LASystemTelemetry *before, LASensorList *temps,
                        LASensorList *fans) {
    double hottestCard = NAN;
    char folder[PATH_MAX/2], path[PATH_MAX-600], device[PATH_MAX-300];
    snprintf(folder,sizeof(folder),"%s/class/hwmon",root);
    LAFolder *chips = LAList(folder);
    for (NSUInteger i=0; i<chips->count; i++) {
        if (strncmp(chips->names[i],"hwmon",5)) continue;
        snprintf(path,sizeof(path),"%s/%s",folder,chips->names[i]);
        snprintf(device,sizeof(device),"%s/device",path);
        LAFolder *files = LAList(path);
        int numbers[MostChannels], fanNumbers[MostChannels];
        int count = channels(files,"temp","_input",NULL,numbers), fanCount = channels(files,"fan","_input",NULL,fanNumbers);
        if (!count && !fanCount) continue;
        unsigned long long inode = LAHas(files,"device") ? LAInode(device) : 0;
        BOOL ofCard = NO;
        for (LAGPU *card in cards) ofCard |= inode && [card deviceInode] == inode;
        BOOL sleeping = inode && asleep(device);
        if (ofCard) {
            for (int n=0; n<count && !sleeping; n++) {
                double celsius;
                if (degrees(in(path,"temp%d_input",numbers[n]),&celsius) &&
                    !(celsius <= hottestCard)) hottestCard = celsius;
            }
            continue;
        }
        LAText *driver = nameOf(in(path,"name"));
        NSString *chip = [NSString stringWithUTF8String:chips->names[i]];
        if (sleeping) {
            // Its sensors are listed without opening them, by the names they had awake.
            for (int n=0; n<count+fanCount; n++) {
                BOOL fan = n >= count;
                const char *kind = fan ? "fan" : "temp";
                int number = fan ? fanNumbers[n-count] : numbers[n];
                LAText *input = LATextAt(in(path,"%s%d_input",kind,number));
                LASensorName *name = input->made ?: channelName(input,kind,number,driver,chip,NULL,inode);
                LATempSensor *old = sameSensor(fan ? [before allFans] : [before allTemperatures],name);
                if (old) name = [old known];
                else {
                    [input->made release];
                    input->made = nil;
                    name = channelName(input,kind,number,driver,chip,NULL,inode);
                }
                addReading(fan ? fans : temps,(LASensorReading){ name, NAN, NAN, NAN, YES });
            }
            continue;
        }

        double seen[MostChannels];
        int seenCount = 0;
        for (int n=0; n<count; n++) {
            double celsius;
            LAText *input = now(in(path,"temp%d_input",numbers[n]));
            if (!degrees(input->path,&celsius)) continue;
            // A chip that gives one measure twice names only one of them.
            LAText *label = labelOf(files,path,"temp",numbers[n]);
            BOOL twice = NO;
            for (int s=0; s<seenCount && !(label && label->line); s++) twice |= fabs(seen[s]-celsius) < 0.05;
            if (twice) continue;
            seen[seenCount++] = celsius;
            addReading(temps,(LASensorReading){ channelName(input,"temp",numbers[n],driver,chip,label,inode), celsius,
                limitOf(files,path,numbers[n],"max"), limitOf(files,path,numbers[n],"crit"), NO });
        }
        for (int n=0; n<fanCount; n++) {
            double turns, power;
            LAText *input = now(in(path,"fan%d_input",fanNumbers[n]));
            if (!LADouble(input,&turns) || turns < 0.0 || turns > 30000.0) continue;
            char name[32];
            snprintf(name,sizeof(name),"pwm%d",fanNumbers[n]);
            BOOL measured = LAHas(files,name) && LADouble(now(in(path,"%s",name)),&power) && power >= 0.0 && power <= 255.0;
            LAText *label = labelOf(files,path,"fan",fanNumbers[n]);
            addReading(fans,(LASensorReading){ channelName(input,"fan",fanNumbers[n],driver,chip,label,inode), turns,
                measured ? (power / 255.0) * 100.0 : NAN, NAN, NO });
        }
    }
    return hottestCard;
}

static void readThermalZones(const char *root, LASensorList *temps) {
    char folder[PATH_MAX/2], path[PATH_MAX-300];
    snprintf(folder,sizeof(folder),"%s/class/thermal",root);
    LAFolder *zones = LAList(folder);
    for (NSUInteger i=0; i<zones->count; i++) {
        if (strncmp(zones->names[i],"thermal_zone",12)) continue;
        snprintf(path,sizeof(path),"%s/%s",folder,zones->names[i]);
        double celsius;
        LAText *input = now(in(path,"temp"));
        if (!degrees(input->path,&celsius)) continue;
        LAText *type = nameOf(in(path,"type"));
        if (!input->made || input->madeFrom != type->change) {
            NSString *zone = [NSString stringWithUTF8String:zones->names[i]], *who = LALine(type) ?: zone;
            [input->made release];
            input->made = [sensorName([NSString stringWithFormat:@"thermal:%@",zone],who,friendlyTempLabel(who,nil,1),
                categorizeTemp(who,who),0) retain];
            input->madeFrom = type->change;
        }
        addReading(temps,(LASensorReading){ input->made, celsius, NAN, NAN, NO });
    }
}

// Leaves out what only repeats the rest: the firmware's zones that never change, and its fans that stand
// still, where the computer has better ones.
static void dropRepeats(LASensorList *temps, LASensorList *fans) {
    BOOL better = NO, betterFan = NO;
    NSUInteger left = 0;
    for (NSUInteger i=0; i<temps->count; i++) better |= !temps->readings[i].name->acpi && !temps->readings[i].suspended;
    for (NSUInteger i=0; i<temps->count; i++) {
        LASensorReading *one = &temps->readings[i];
        if (!better || !one->name->unnamedZone || !(one->value <= 20.5)) temps->readings[left++] = *one;
    }
    temps->count = left;
    left = 0;
    for (NSUInteger i=0; i<fans->count; i++) betterFan |= !fans->readings[i].name->acpiFan;
    for (NSUInteger i=0; i<fans->count; i++) {
        LASensorReading *one = &fans->readings[i];
        if (!betterFan || !one->name->acpiFan || !(one->value <= 0.0)) fans->readings[left++] = *one;
    }
    fans->count = left;
}

@implementation LASystemTelemetry

+ (NSArray *)readServiceUnits {
    NSMutableArray *rows = [NSMutableArray array];
    const char *fixtureEnv = getenv("LUMEN_ACTIVITY_SERVICES_FILE");
    if (!fixtureEnv || fixtureEnv[0] == '\0') {
        appendBusUnits(G_BUS_TYPE_SESSION,@"User",rows);
        appendBusUnits(G_BUS_TYPE_SYSTEM,@"System",rows);
        return rows;
    }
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
            [rows addObject:[NSArray arrayWithObjects:scope,unit,load,active,sub,desc,nil]];
        }
        fclose(f);
    }
    return rows;
}

+ (NSArray *)servicesFromUnits:(NSArray *)units processes:(NSArray *)processes {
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
        rollup->cpuCores = [p cpuCores];
        rollup->rssBytes += [p rssBytes];
    }

    NSMutableArray *list = [NSMutableArray array];
    NSMutableSet *seenIds = [NSMutableSet set];
    for (NSArray *row in units) {
        NSString *scope = [row objectAtIndex:0], *unit = [row objectAtIndex:1];
        NSString *ident = [NSString stringWithFormat:@"%@:%@", scope, unit];
        if ([seenIds containsObject:ident]) continue;
        [seenIds addObject:ident];

        LAServiceRollup *rollup = [unitStats objectForKey:unit];
        [list addObject:[[[LAServiceEntry alloc]
            initWithUnit:unit
                   scope:scope
               loadState:[row objectAtIndex:2]
             activeState:[row objectAtIndex:3]
                subState:[row objectAtIndex:4]
         descriptionText:[row objectAtIndex:5]
            processCount:rollup ? rollup->count : 0
              cpuPercent:rollup ? MIN(100.0, rollup->cpuPercent) : 0.0
                cpuCores:rollup ? rollup->cpuCores : 1.0
                rssBytes:rollup ? rollup->rssBytes : 0ULL] autorelease]];
    }
    [list sortUsingFunction:compareServices context:NULL];
    return list;
}

+ (NSArray *)sampleServicesWithProcesses:(NSArray *)processes {
    return [self servicesFromUnits:[self readServiceUnits] processes:processes];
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

// A card that no sensor in the list belongs to still has its own.
static double hottestCard(const char *root) {
    double hottest = NAN;
    char folder[PATH_MAX/2], device[PATH_MAX-600];
    snprintf(folder,sizeof(folder),"%s/class/drm",root);
    LAFolder *entries = LAList(folder);
    for (NSUInteger i=0; i<entries->count; i++) {
        const char *node = entries->names[i];
        if (strncmp(node,"card",4) || !node[4] || strspn(node+4,"0123456789") != strlen(node+4)) continue;
        snprintf(device,sizeof(device),"%s/%s/device",folder,node);
        if (asleep(device)) continue;
        LACardReadings card;
        LAReadCard(device,&card);
        double celsius = isfinite(card.edge) ? card.edge : isfinite(card.hotspot) ? card.hotspot : card.memory;
        if (isfinite(celsius) && !(celsius <= hottest)) hottest = celsius;
    }
    return hottest;
}

- (void)readSensors:(const char *)root cards:(NSArray *)cards after:(LASystemTelemetry *)before
       historyCount:(NSUInteger)count append:(BOOL)append gap:(BOOL)gap {
    static LASensorList temps, fanList;
    temps.count = fanList.count = 0;
    double card = NAN;
    if (needs & LANeedTemperatures) {
        card = readChips(root,cards,before,&temps,&fanList);
        dropRepeats(&temps,&fanList);
        if (!temps.count) readThermalZones(root,&temps);
        sortReadings(temps.readings,temps.count);
        sortReadings(fanList.readings,fanList.count);
    } else {
        // Not shown now, but their charts go on with a gap.
        for (LATempSensor *old in [before allTemperatures])
            addReading(&temps,(LASensorReading){ [old known], NAN, NAN, NAN, NO });
        for (LAFanSensor *old in [before allFans]) addReading(&fanList,(LASensorReading){ [old known], NAN, NAN, NAN, NO });
    }

    NSMutableArray *list = [NSMutableArray arrayWithCapacity:temps.count];
    double processor = NAN, hottestProcessor = NAN, hottest = NAN;
    BOOL package = NO;
    for (NSUInteger i=0; i<temps.count; i++) {
        const LASensorReading *one = &temps.readings[i];
        LATempSensor *sensor = [[LATempSensor alloc] initWithReading:one after:sameSensor([before allTemperatures],one->name)
            count:count append:append gap:gap];
        [list addObject:sensor];
        [sensor release];
        if (!isfinite(one->value)) continue;
        if (!(one->value <= hottest)) hottest = one->value;
        if (one->name->category == LASensorGPU && !(one->value <= card)) card = one->value;
        if (one->name->category != LASensorCPU) continue;
        if (!(one->value <= hottestProcessor)) hottestProcessor = one->value;
        if (one->name->processor && (!isfinite(processor) || (one->name->package && !package))) {
            processor = one->value;
            package = one->name->package;
        }
    }
    temperatures = [list copy];
    list = [NSMutableArray arrayWithCapacity:fanList.count];
    for (NSUInteger i=0; i<fanList.count; i++) {
        LAFanSensor *fan = [[LAFanSensor alloc] initWithReading:&fanList.readings[i]
            after:sameSensor([before allFans],fanList.readings[i].name) count:count append:append gap:gap];
        [list addObject:fan];
        [fan release];
    }
    fans = [list copy];

    headlineCPUTempCelsius = isfinite(processor) ? processor : isfinite(hottestProcessor) ? hottestProcessor : hottest;
    headlineGPUTempCelsius = isfinite(card) || !(needs & LANeedTemperatures) ? card : hottestCard(root);
    double values[] = { gap ? NAN : headlineCPUTempCelsius, gap ? NAN : headlineGPUTempCelsius };
    history = LAExtend(before ? before->history : (LATrack){0},2,count,append,values);
}

+ (LASystemTelemetry *)sampleWithPrevious:(LASystemTelemetry *)previous cards:(NSArray *)cards needs:(LANeeds)needs
    historyCount:(NSUInteger)count append:(BOOL)append afterGap:(BOOL)gap {
    LASystemTelemetry *tel = [[[LASystemTelemetry alloc] init] autorelease];
    const char *root = [[self sysRoot] UTF8String], *procRoot = [[self procRoot] UTF8String];
    LABeginReading();
    tel->needs = needs;
    [tel readSensors:root cards:cards after:previous historyCount:count append:append gap:gap];
    tel->battery = [[LAPowerStatus sampleWithSysRoot:root needs:needs previous:previous ? previous->battery : nil
        historyCount:count append:append gap:gap] retain];
    tel->power = needs & LANeedPower ? [tel->battery retain] : [[LAPowerStatus unknownAfter:tel->battery] retain];
    tel->disk = [[LADiskStats sampleWithSysRoot:root procRoot:procRoot wanted:(needs & LANeedDisk) != 0
        previous:[previous disk] historyCount:count append:append gap:gap] retain];
    tel->network = [[LANetworkStats sampleWithSysRoot:root procRoot:procRoot wanted:(needs & LANeedNetwork) != 0
        previous:[previous network] historyCount:count append:append gap:gap] retain];
    tel->pressure = [[LAPressureStats sampleWithProcRoot:procRoot wanted:(needs & LANeedPressure) != 0] retain];
    LAEndReading();
    return tel;
}

- (void)dealloc {
    [temperatures release];
    [fans release];
    [power release];
    [battery release];
    [disk release];
    [network release];
    [pressure release];
    [history.held release];
    [super dealloc];
}

- (NSArray *)allTemperatures { return temperatures; }
- (NSArray *)allFans { return fans; }
- (LAPowerStatus *)battery { return battery; }
- (NSArray *)temperatures { return needs & LANeedTemperatures ? temperatures : [NSArray array]; }
- (NSArray *)fans { return needs & LANeedTemperatures ? fans : [NSArray array]; }
- (LAPowerStatus *)power { return power; }
- (LADiskStats *)disk { return disk; }
- (LANetworkStats *)network { return network; }
- (LAPressureStats *)pressure { return pressure; }
- (double)headlineCPUTempCelsius { return headlineCPUTempCelsius; }
- (double)headlineGPUTempCelsius { return headlineGPUTempCelsius; }
- (const double *)historyCPUTemp { return LAColumn(history,0); }
- (const double *)historyGPUTemp { return LAColumn(history,1); }

@end
