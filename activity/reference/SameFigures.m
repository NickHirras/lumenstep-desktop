// SPDX-License-Identifier: GPL-2.0-or-later
// FROZEN: see README.md in this folder. Never edited. activity/same/SameFigures.m is the live one.
// Every figure a person can see in Activity Monitor, one to a line, for each reading. activity/same-test
// builds this against the live sampler, and activity/reference/SameFigures.m against the frozen one, and
// compares what they print. A line "read" on standard input takes a reading. "end" closes its figures.
// A change to the sampler's API is met here. The words printed must stay the reference's.
#import <Foundation/Foundation.h>
#import "Figures.h"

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

int main(void) {
    NSAutoreleasePool *pool = [NSAutoreleasePool new];
    LAProcSampler *sample = nil;
    NSArray *shown = nil;
    double wallBefore = 0;
    char command[32];
    while (fgets(command,sizeof(command),stdin)) {
        NSAutoreleasePool *reading = [NSAutoreleasePool new];
        LAProcSampler *next = [[LAProcSampler alloc] initWithPrevious:sample];
        [sample release];
        sample = next;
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
