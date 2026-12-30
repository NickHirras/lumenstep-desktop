// SPDX-License-Identifier: GPL-2.0-or-later
// Every figure a person can see in Activity Monitor, one to a line, for each reading. activity/same-test
// builds this against the live sampler, and activity/reference/SameFigures.m against the frozen one, and
// compares what they print. A line "read" on standard input takes a reading. "end" closes its figures.
// A change to the sampler's API is met here. The words printed must stay the reference's.
#import <Foundation/Foundation.h>
#import "Figures.h"
#include <math.h>
#include <stdlib.h>
#include <unistd.h>

static void emit(NSString *format, ...) NS_FORMAT_FUNCTION(1,2);
static void emit(NSString *format, ...) {
    va_list args;
    va_start(args,format);
    NSString *line = [[[NSString alloc] initWithFormat:format arguments:args] autorelease];
    va_end(args);
    line = [[line stringByReplacingOccurrencesOfString:@"\n" withString:@"\\n"]
        stringByReplacingOccurrencesOfString:@"\r" withString:@"\\r"];
    NSData *bytes = [line dataUsingEncoding:NSUTF8StringEncoding allowLossyConversion:YES];
    fwrite([bytes bytes],1,[bytes length],stdout);
    fputc('\n',stdout);
}

static NSString *joined(NSArray *a) { return [a componentsJoinedByString:@" | "]; }

static void emitProcess(NSString *tag, LAProcessEntry *e, LAProcessDetail *detail, LAProcessDisplayMode mode) {
    NSArray *row = LARowValues(e);
    static const char *column[] = {"cpu","memory","pid","name","user","threads","cpu-time","disk-io","power"};
    for (NSUInteger i = 0; i < [row count]; i++) emit(@"%@ row %s: %@",tag,column[i],[row objectAtIndex:i]);
    emit(@"%@ caption: %@",tag,LARowCaption(e));
    emit(@"%@ label: %@",tag,LARowLabel(e,mode));
    NSArray *fields = LAProcessFields(e,detail);
    emit(@"%@ pane title: %@",tag,[fields objectAtIndex:0]);
    emit(@"%@ pane subtitle: %@",tag,[fields objectAtIndex:1]);
    for (NSUInteger i = 2; i+1 < [fields count]; i += 2)
        emit(@"%@ pane %@: %@",tag,[fields objectAtIndex:i],[fields objectAtIndex:i+1]);
    emit(@"%@ copy: %@",tag,LACopyText(e));
}

// What a list shows, in order: the process, and in a tree how deep it sits.
static NSString *order(NSArray *rows, LAProcessDisplayMode mode) {
    NSMutableString *s = [NSMutableString string];
    for (LAProcessEntry *e in rows) {
        if ([e isGroup]) [s appendFormat:@" g%d*%lu",[e pid],(unsigned long)[e groupMemberCount]];
        else if (mode == LAProcessListTree)
            [s appendFormat:@" %d.%lu%s",[e pid],(unsigned long)[e treeDepth],[e treeLastChild] ? "$" : ""];
        else [s appendFormat:@" %d",[e pid]];
    }
    return s;
}

static void emitProcesses(LAProcSampler *sample) {
    NSArray *all = [[sample processes] sortedArrayUsingDescriptors:[NSArray arrayWithObject:
        [[[NSSortDescriptor alloc] initWithKey:@"pid" ascending:YES] autorelease]]];
    for (LAProcessEntry *e in all) {
        NSString *tag = [NSString stringWithFormat:@"process %d",[e pid]];
        LAProcessDetail *detail = [sample inspectDetailForPID:[e pid]];
        emitProcess(tag,e,detail,LAProcessListFlat);
        emit(@"%@ identity: %@ start %llu",tag,[e identity],[e startTimeTicks]);
        emit(@"%@ app group: %@   unit: %@",tag,[e appGroup],[e cgroupUnit]);
        emit(@"%@ state %c   priority %ld   memory share %@",tag,[e stateChar],(long)[e niceValue],
            LAPercent([e memPercent]));
        emit(@"%@ restriction: %@   holds session %d   still there %d",tag,[e signalRestriction] ?: @"none",
            [e holdsSession],[e stillMatches]);
    }
}

// The window's list of apps is not in the reference. Its groups have to say what the grouped rows of the same
// processes say, which are compared, so a line is printed only where one does not.
static void checkOutline(LAProcSampler *sample) {
    NSMutableDictionary *grouped = [NSMutableDictionary dictionary];
    for (LAProcessEntry *e in [sample filteredProcessesWithScope:LAFilterAll query:@"" sortBy:LASortByPID
            ascending:YES displayMode:LAProcessListGrouped])
        if ([e isGroup]) [grouped setObject:e forKey:[NSSet setWithArray:[e groupMemberPIDs]]];
    NSUInteger found = 0;
    for (LAProcessEntry *e in [[[LAOutline new] autorelease] rowsOf:sample scope:LAFilterAll query:@"" sortBy:LASortByCPU
            ascending:NO appsFirst:YES keeping:nil]) {
        LAProcessEntry *same = [e isGroup] ? [grouped objectForKey:[NSSet setWithArray:[e groupMemberPIDs]]] : nil;
        if (!same) continue;
        found++;
        for (int column = 0; column < 9; column++)
            if (column != LASortByUser && ![LARowValue(e,column) isEqual:LARowValue(same,column)])
                emit(@"outline row %d column %d: %@, and grouped %@",[e pid],column,LARowValue(e,column),
                    LARowValue(same,column));
        if (![LARowLabel(e,LAProcessListApps) isEqual:LARowLabel(same,LAProcessListGrouped)])
            emit(@"outline row %d label: %@, and grouped %@",[e pid],LARowLabel(e,LAProcessListApps),
                LARowLabel(same,LAProcessListGrouped));
    }
    if (!found && [grouped count]) emit(@"outline: none of its rows is one of the %lu groups",
        (unsigned long)[grouped count]);
}

static void emitLists(LAProcSampler *sample, NSArray **shownBefore) {
    static const char *modes[] = {"flat","tree","grouped"}, *scopes[] = {"all","mine","active"};
    static const char *columns[] = {"cpu","memory","pid","name","user","threads","cpu-time","disk-io","power"};
    for (int mode = 0; mode < 3; mode++)
        for (int scope = 0; scope < 3; scope++)
            for (int column = 0; column < 9; column++)
                for (int up = 0; up < 2; up++) {
                    NSArray *rows = [sample filteredProcessesWithScope:scope query:@"" sortBy:column
                        ascending:up displayMode:mode];
                    emit(@"list %s %s by %s %s:%@",modes[mode],scopes[scope],columns[column],
                        up ? "ascending" : "descending",order(rows,mode));
                }
    NSArray *processes = [sample processes];
    int some = [processes count] ? [[processes objectAtIndex:[processes count]/2] pid] : 1;
    NSArray *queries = [NSArray arrayWithObjects:@"app",@"  WAKER ",@"root",@"lumen",@"/usr",@"(",
        [NSString stringWithFormat:@"pid:%d",some],[NSString stringWithFormat:@"%d",some],
        @"pid:",@"no such process",nil];
    for (NSString *query in queries)
        for (int mode = 0; mode < 3; mode++) {
            NSArray *rows = [sample filteredProcessesWithScope:LAFilterAll query:query sortBy:LASortByCPU
                ascending:NO displayMode:mode];
            emit(@"search '%@' %s:%@",query,modes[mode],order(rows,mode));
        }
    for (int mode = 1; mode < 3; mode++)
        for (LAProcessEntry *e in [sample filteredProcessesWithScope:LAFilterAll query:@"" sortBy:LASortByPID
                ascending:YES displayMode:mode]) {
            NSString *tag = [NSString stringWithFormat:@"%s row %d",modes[mode],[e pid]];
            if ([e isGroup]) {
                emitProcess(tag,e,nil,mode);
                emit(@"%@ members: %@",tag,[[e groupMemberPIDs] componentsJoinedByString:@" "]);
            } else emit(@"%@ label: %@",tag,LARowLabel(e,mode));
        }
    checkOutline(sample);
    NSArray *now = [sample filteredProcessesWithScope:LAFilterAll query:@"" sortBy:LASortByCPU
        ascending:NO displayMode:LAProcessListFlat];
    if (*shownBefore) emit(@"list kept under the pointer:%@",order(LAKeepingOrder(*shownBefore,now),0));
    [*shownBefore release];
    *shownBefore = [now retain];
}

static void emitSeries(NSString *name, const double *values, NSUInteger count, int kind) {
    NSMutableString *s = [NSMutableString string];
    for (NSUInteger i = 0; values && i < count; i++) {
        double v = values[i];
        if (!isfinite(v)) [s appendString:@" —"];
        else if (kind == 1) [s appendFormat:@" %@;",LARate(v)];
        else if (kind == 2) [s appendFormat:@" %@ %@;",LATemp(v,NO),LATemp(v,YES)];
        else if (kind == 3) [s appendFormat:@" %.1f",v];
        else [s appendFormat:@" %@",LAPercent(v)];
    }
    emit(@"history %@:%@",name,s);
}

static void emitSystem(LAProcSampler *sample) {
    NSUInteger n = [sample historyCount];
    emit(@"cpu total %@   user %@   system %@   waiting %@   idle %@",
        LAMeasured(sample,[sample cpuTotalPercent]),LAMeasured(sample,[sample cpuUserPercent]),
        LAMeasured(sample,[sample cpuSystemPercent]),LAMeasured(sample,[sample cpuIOWaitPercent]),
        LAMeasured(sample,[sample cpuIdlePercent]));
    for (NSUInteger i = 0; i < [sample coreCount]; i++) {
        emit(@"core %lu: %@",(unsigned long)i,LAMeasured(sample,[sample corePercentAtIndex:i]));
        emitSeries([NSString stringWithFormat:@"core %lu",(unsigned long)i],[sample historyForCoreAtIndex:i],n,0);
    }
    emit(@"memory %@ of %@   %@",LABytes([sample memUsedBytes]),LABytes([sample memTotalBytes]),
        LAPercent([sample memUsedPercent]));
    emit(@"memory free %@   swap %@",LABytes([sample memFreeBytes]),LAPercent([sample swapUsedPercent]));
    NSArray *breakdown = LABreakdown(sample);
    for (NSUInteger i = 0; i+1 < [breakdown count]; i += 2)
        emit(@"breakdown %@: %@",[breakdown objectAtIndex:i],[breakdown objectAtIndex:i+1]);
    emit(@"compact summary: %@",LACompactSummary(sample));
    emit(@"host: %@   %@",LAHostLine(sample),[sample cpuModel]);
    emitSeries(@"cpu",[sample historyCpuTotal],n,0);
    emitSeries(@"cpu user",[sample historyCpuUser],n,0);
    emitSeries(@"cpu system",[sample historyCpuSys],n,0);
    emitSeries(@"cpu waiting",[sample historyCpuIO],n,0);
    emitSeries(@"memory",[sample historyMemPercent],n,0);
    emitSeries(@"swap",[sample historySwapPercent],n,0);
    for (int memory = 0; memory < 2; memory++)
        for (int narrow = 0; narrow < 2; narrow++) {
            NSDictionary *texts = LAHistoryTexts(sample,memory,narrow);
            emit(@"%s chart%s: %@ | %@ | %@ | %@   top %.0f%%",memory ? "memory" : "cpu",
                narrow ? " narrow" : "",[texts objectForKey:@"title"],[texts objectForKey:@"reading"],
                [texts objectForKey:@"caption"],[texts objectForKey:@"last"],LAHistoryCeiling(sample,memory));
        }

    LASystemTelemetry *tel = [sample telemetry];
    for (int f = 0; f < 2; f++) {
        const char *unit = f ? "F" : "C";
        for (NSDictionary *s in LAOverviewSegments(sample,f))
            emit(@"overview strip %s: %@   level %@ dot %@",unit,[s objectForKey:@"text"],
                [s objectForKey:@"level"],[s objectForKey:@"dot"]);
        emit(@"overview spoken %s: %@",unit,LAStatsLabel(sample,f,NO));
        emit(@"resources spoken %s: %@",unit,LAStatsLabel(sample,f,YES));
        double ceiling = LAThermalCeiling(sample);
        emit(@"thermal chart %s: %@ | %@ | top %@",unit,LAThermalReading(sample,f),LAThermalCaption(sample,f),
            LAThermalTop(ceiling,f));
        for (LATempSensor *t in [tel temperatures])
            emit(@"temperature %s %@: %@   %@ %@",unit,[t sensorID],[t label],LATempValue(t,f),
                [LATempSensor categoryTitle:[t category]]);
        for (NSDictionary *r in LAPowerRows(sample,f))
            emit(@"power %s %@: %@   level %@ dot %@",unit,[r objectForKey:@"k"],[r objectForKey:@"v"],
                [r objectForKey:@"level"],[r objectForKey:@"dot"]);
        for (LAGPU *gpu in [sample gpus])
            emit(@"gpu %s %@ details: %@",unit,[gpu name],LAGPULine(gpu,f));
        emit(@"footer report %s: %@",unit,[sample exportTextReportFahrenheit:f]);
    }
    for (LATempSensor *t in [tel temperatures])
        emitSeries([NSString stringWithFormat:@"temperature %@",[t sensorID]],[t historyCelsius],n,2);
    emitSeries(@"cpu temperature",[tel historyCPUTemp],n,2);
    emitSeries(@"gpu temperature",[tel historyGPUTemp],n,2);
    for (LAFanSensor *fan in [tel fans]) {
        emit(@"fan %@: %@   %@",[fan sensorID],[fan label],LAFanValue(fan));
        emitSeries([NSString stringWithFormat:@"fan %@",[fan sensorID]],[fan historyRPM],n,3);
    }
    for (LAGPU *gpu in [sample gpus]) {
        emit(@"gpu %@: %@   suspended %d",[gpu name],LAGPUTitle(gpu),[gpu suspended]);
        for (int memory = 0; memory < 2; memory++)
            emit(@"gpu %@ %s: %@ | %@",[gpu name],memory ? "memory" : "use",LAGPUReading(gpu,memory),
                LAGPUCaption(gpu,memory,n));
        emitSeries([NSString stringWithFormat:@"gpu %@ use",[gpu name]],[gpu historyUtilization],n,0);
        emitSeries([NSString stringWithFormat:@"gpu %@ memory",[gpu name]],[gpu historyVRAM],n,0);
    }
    LADiskStats *disk = [tel disk];
    if ([disk available]) {
        emit(@"disk: %@ | top %@ | %@",LADiskReading(disk),LARate(LADiskCeiling(sample)),LADiskCaption(disk));
        emitSeries(@"disk read",[disk historyReadBytesPerSec],n,1);
        emitSeries(@"disk write",[disk historyWriteBytesPerSec],n,1);
    }
    LANetworkStats *net = [tel network];
    if ([net available]) {
        emit(@"network: %@ | top %@ | %@",LANetworkReading(net),LARate(LANetworkCeiling(sample)),
            LANetworkCaption(net));
        emitSeries(@"network receive",[net historyRxBytesPerSec],n,1);
        emitSeries(@"network send",[net historyTxBytesPerSec],n,1);
    }
    emitSeries(@"power",[[tel power] historyPowerWatts],n,3);
    for (int wide = 0; wide < 2; wide++)
        for (NSDictionary *r in LAPressureRows(sample,wide))
            emit(@"pressure%s %@: %@",wide ? " wide" : "",[r objectForKey:@"k"],[r objectForKey:@"v"]);
    emit(@"pressure summary: %@",[[tel pressure] summaryLabel]);
    emit(@"json report: %@",[sample exportJSONReport]);
}

static void emitServices(LAProcSampler *sample) {
    NSArray *services = [LASystemTelemetry sampleServicesWithProcesses:[sample processes]];
    for (LAServiceEntry *s in services) {
        NSString *tag = [NSString stringWithFormat:@"service %@",[s identity]];
        emit(@"%@ row: %@",tag,joined(LAServiceValues(s)));
        emit(@"%@ caption: %@",tag,LAServiceCaption(s));
        emit(@"%@ label: %@",tag,LAServiceLabel(s));
    }
    NSArray *queries = [NSArray arrayWithObjects:@"",@"pipe",@" FAIL",@"user",nil];
    for (NSString *query in queries)
        for (int scope = 0; scope < ServiceScopeCount; scope++) {
            NSArray *shown = LAServicesShown(services,scope,query);
            emit(@"services shown %d '%@': %@",scope,query,joined([shown valueForKey:@"unit"]));
            emit(@"services footer: %@",LAServiceStatus(services,[shown count],YES));
        }
    emit(@"services footer before reading: %@",LAServiceStatus(nil,0,NO));
}

// The needs pass: every figure of each part of a reading, unrounded, on lines that begin with the part's name.
// A part that was left out must say so, never zero.
static NSString *exact(const double *values, NSUInteger count) {
    NSMutableString *s = [NSMutableString string];
    for (NSUInteger i = 0; i < count; i++)
        [s appendFormat:@" %@",isfinite(values[i]) ? [NSString stringWithFormat:@"%.17g",values[i]] : @"—"];
    return s;
}
#define EXACT(...) exact((double[]){ __VA_ARGS__ },sizeof((double[]){ __VA_ARGS__ })/sizeof(double))

static void emitParts(LAProcSampler *s, LANeeds needs) {
    NSUInteger n = [s historyCount];
    LASystemTelemetry *tel = [s telemetry];
    emit(@"system %lu %d %@",(unsigned long)n,[s available],EXACT([s cpuTotalPercent],[s cpuUserPercent],
        [s cpuSystemPercent],[s cpuIOWaitPercent],[s cpuIdlePercent],[s memUsedBytes],[s memFreeBytes],
        [s swapUsedBytes],[s load1],[s load5],[s load15],[s uptimeSeconds]));
    emit(@"system charts%@%@%@%@%@%@",exact([s historyCpuTotal],n),exact([s historyCpuUser],n),
        exact([s historyCpuSys],n),exact([s historyCpuIO],n),exact([s historyMemPercent],n),
        exact([s historySwapPercent],n));
    for (NSUInteger i = 0; i < [s coreCount]; i++)
        emit(@"system core %lu %.17g%@",(unsigned long)i,[s corePercentAtIndex:i],exact([s historyForCoreAtIndex:i],n));

    if (needs & LANeedProcesses) {
        emit(@"processes %lu, %lu running, %lu sleeping, %lu threads",(unsigned long)[s totalProcesses],
            (unsigned long)[s runningProcesses],(unsigned long)[s sleepingProcesses],(unsigned long)[s totalThreads]);
        for (LAProcessEntry *e in [s processes]) {
            emit(@"processes %@ %c %d %ld %ld%@",[e identity],[e stateChar],[e ppid],(long)[e niceValue],
                (long)[e threads],EXACT([e rssBytes],[e vsizeBytes],[e cpuPercent],[e cpuTimeSeconds],[e memPercent]));
            if (needs & LANeedActivity) emit(@"activity %d %u %@ swap %d io %d gpu %d power %d%@",[e pid],[e uid],[e user],
                [e hasSwap],[e hasIORate],[e hasGPUActivity],[e hasPower],EXACT([e swapBytes],[e ioReadBytesPerSec],
                [e ioWriteBytesPerSec],[e wakeupsPerSec],[e gpuPercent],[e powerScore],[e powerWatts]));
            else if ([e hasSwap] || [e hasIORate] || [e hasGPUActivity] || [e hasPower] || ![[e user] isEqual:@"—"])
                emit(@"shown although left out: activity of %d",[e pid]);
            if (needs & LANeedCommands) emit(@"commands %d %@ | %@ | %@ | %@",[e pid],[e name],[e commandLine],
                [e appGroup],[e cgroupUnit]);
        }
        if (needs & LANeedCommands)
            for (LAServiceEntry *one in [LASystemTelemetry sampleServicesWithProcesses:[s processes]])
                emit(@"commands service %@ %lu%@",[one identity],(unsigned long)[one processCount],
                    EXACT([one cpuPercent],[one rssBytes]));
    } else if ([[s processes] count]) emit(@"shown although left out: processes");

    if (needs & LANeedTemperatures) {
        emit(@"temperatures%@%@%@",EXACT([tel headlineCPUTempCelsius],[tel headlineGPUTempCelsius]),
            exact([tel historyCPUTemp],n),exact([tel historyGPUTemp],n));
        for (LATempSensor *t in [tel temperatures])
            emit(@"temperatures %@ %@ %d %d%@%@",[t sensorID],[t label],[t category],[t suspended],
                EXACT([t celsius],[t maxCelsius],[t critCelsius]),exact([t historyCelsius],n));
        for (LAFanSensor *f in [tel fans])
            emit(@"temperatures %@ %@ %d%@%@",[f sensorID],[f label],[f suspended],EXACT([f rpm],[f pwmPercent]),
                exact([f historyRPM],n));
    } else if ([[tel temperatures] count] || [[tel fans] count] || isfinite([tel headlineCPUTempCelsius]) ||
        isfinite([tel headlineGPUTempCelsius])) emit(@"shown although left out: temperatures");

    LAPowerStatus *power = [tel power];
    if (needs & LANeedPower) emit(@"power %d %d %d %@ %@ %@ %d%@%@",[power available],[power onAC],[power hasBattery],
        [power batteryStatus],[power cpuGovernor],[power powerProfile],[power hasThrottleInfo],
        EXACT([power batteryPercent],[power batteryPowerWatts],[power batteryTempCelsius],[power timeRemainingSeconds],
            [power packagePowerWatts],[power headlinePowerWatts],[power cpuFreqAvgMHz],[power cpuFreqMinMHz],
            [power cpuFreqMaxMHz],[power thermalThrottleCount]),exact([power historyPowerWatts],n));
    else if ([power available] || [power hasBattery] || isfinite([power headlinePowerWatts]))
        emit(@"shown although left out: power");

    LADiskStats *disk = [tel disk];
    if (needs & LANeedDisk) emit(@"disk %d %@%@%@%@",[disk available],joined([[disk devices] valueForKey:@"name"]),
        EXACT([disk readBytesPerSec],[disk writeBytesPerSec],[disk busyPercent],[disk totalReadBytes],
            [disk totalWriteBytes]),exact([disk historyReadBytesPerSec],n),exact([disk historyWriteBytesPerSec],n));
    else if ([disk available] || [[disk devices] count]) emit(@"shown although left out: disk");

    LANetworkStats *net = [tel network];
    if (needs & LANeedNetwork) emit(@"network %d %@%@%@%@",[net available],joined([[net interfaces] valueForKey:@"name"]),
        EXACT([net rxBytesPerSec],[net txBytesPerSec],[net totalRxBytes],[net totalTxBytes]),
        exact([net historyRxBytesPerSec],n),exact([net historyTxBytesPerSec],n));
    else if ([net available] || [[net interfaces] count]) emit(@"shown although left out: network");

    LAPressureStats *psi = [tel pressure];
    if (needs & LANeedPressure) emit(@"pressure %d%@",[psi available],EXACT([psi cpuSome10],[psi cpuSome60],
        [psi memSome10],[psi memSome60],[psi memFull10],[psi ioSome10],[psi ioSome60],[psi ioFull10]));
    else if ([psi available]) emit(@"shown although left out: pressure");

    if (needs & LANeedGraphics) for (LAGPU *gpu in [s gpus])
        emit(@"graphics %@ %@ %d%@%@%@%@",[gpu name],[gpu model],[gpu suspended],EXACT([gpu utilization],
            [gpu vramUsed],[gpu vramTotal],[gpu vramPercent],[gpu tempEdgeCelsius],[gpu tempHotspotCelsius],
            [gpu tempMemCelsius],[gpu fanRPM],[gpu powerWatts],[gpu coreClockMHz],[gpu memClockMHz]),
            exact([gpu historyUtilization],n),exact([gpu historyVRAM],n),exact([gpu historyTemp],n));
    else if ([[s gpus] count]) emit(@"shown although left out: graphics");
}

// What a program with too many open files leaves the sampler: one. The recording's clock is read with it.
static void takeEveryFile(void) {
    int file, last = -1;
    while ((file = dup(0)) >= 0) last = file;
    if (last >= 0) close(last);
}

// With no argument, every figure of a full reading. With numbers, the parts of a reading that takes what each
// number asks for (LANeeds), by turns. SAME_CROWD=N takes all but one of the files the program may still open before reading N, and SAME_STOP=N has
// the sampler let go of all its files before it.
int main(int argc, char **argv) {
    int crowded = getenv("SAME_CROWD") ? atoi(getenv("SAME_CROWD")) : -1, turn = 0;
    int stopped = getenv("SAME_STOP") ? atoi(getenv("SAME_STOP")) : -1;
    NSAutoreleasePool *pool = [NSAutoreleasePool new];
    LAProcSampler *sample = nil;
    NSArray *shown = nil;
    double wallBefore = 0;
    char command[32];
    while (fgets(command,sizeof(command),stdin)) {
        NSAutoreleasePool *reading = [NSAutoreleasePool new];
        if (++turn == crowded) takeEveryFile();
        if (turn == stopped) {
            [LAProcSampler stopReading];
            if ([LAProcSampler filesKeptOpen]) emit(@"files are open after stopping");
        }
        LANeeds needs = argc > 1 ? (LANeeds)atoi(argv[1+(turn-1)%(argc-1)]) : LANeedEverything;
        LAProcSampler *next = [[LAProcSampler alloc] initWithPrevious:sample needs:needs afterGap:NO];
        [sample release];
        sample = next;
        if (argc > 1) {
            emitParts(sample,needs);
            puts("=== end");
            fflush(stdout);
            [reading drain];
            continue;
        }
        emit(@"reading %lu   available %d",(unsigned long)[sample sampleCount],[sample available]);
        emit(@"footer: %@",LAProcessStatus(sample,[[sample processes] count],2,NO));
        emit(@"footer compact: %@",LAProcessStatus(sample,1,.25,YES));
        emit(@"footer history: %@",LAHistoryStatus(sample,2));
        emit(@"flight recorder: %@ | %@",LARecorderText(2,0,[sample sampleWallTime]-wallBefore),
            LARecorderText(3,2,0));
        wallBefore = [sample sampleWallTime];
        emitProcesses(sample);
        emitLists(sample,&shown);
        emitSystem(sample);
        emitServices(sample);
        puts("=== end");
        fflush(stdout);
        [reading drain];
    }
    [shown release];
    [sample release];
    [pool drain];
    return 0;
}
