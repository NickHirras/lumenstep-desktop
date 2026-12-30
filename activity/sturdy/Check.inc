// SPDX-License-Identifier: GPL-2.0-or-later
// What must hold of every reading, whatever it was taken of. Part of sturdy.m.

static const char *part = "", *doing = "";
static char doingText[600];
static unsigned long long readings, broken, failures;

static void failFor(const char *complaint, const char *format, ...) __attribute__((format(printf,2,3)));
#define fail(format, ...) failFor(format,format,##__VA_ARGS__)
static void failFor(const char *complaint, const char *format, ...) {
    failures++;
    // The same complaint again and again hides the others.
    static struct { const char *said; int times; } known[200];
    int i = 0;
    while (i < 199 && known[i].said && known[i].said != complaint) i++;
    known[i].said = complaint;
    if (known[i].times++ >= 4) return;
    va_list more;
    va_start(more,format);
    printf("FAIL %s, %s: ",part,doing);
    vprintf(format,more);
    va_end(more);
    printf("\n");
    fflush(stdout);
}
static void now_doing(const char *format, ...) __attribute__((format(printf,1,2)));
static void now_doing(const char *format, ...) {
    va_list more;
    va_start(more,format);
    vsnprintf(doingText,sizeof(doingText),format,more);
    va_end(more);
    for (char *at = doingText; *at; at++) if ((unsigned char)*at < 32) *at = '~';
    doing = doingText;
}

static void range(const char *what, double value, double least, double most, BOOL mayLack) {
    if (mayLack && isnan(value)) return;
    if (!isfinite(value) || value < least || value > most) failFor(what,"%s is %g",what,value);
}
static void series(const char *what, const double *values, NSUInteger count, double most) {
    for (NSUInteger i=0; values && i<count; i++) range(what,values[i],0,most,YES);
}

// A list with one name many times over is one device.
static void checkDevices(NSArray *devices, const char *complaint) {
    NSMutableSet *names = [NSMutableSet set];
    for (id one in devices) [names addObject:[one name]];
    if ([names count] != [devices count]) failFor(complaint,"%s",complaint);
}

// No rate yet is no figure anywhere: not zero in a line of text, and no point in a chart. And it is so only
// right after a reading that left the part out, or whose own clock said nothing.
static BOOL rateIsKnown(const char *what, const double *rates, int count, const double *newest) {
    int known = 0;
    for (int i=0; i<count; i++) known += isfinite(rates[i]) != 0;
    if (known && known != count) fail("%s is known in part",what);
    if (!known && newest && isfinite(*newest)) fail("%s is drawn and not known",what);
    return known > 0;
}
static void checkRates(LAProcSampler *before, LAProcSampler *s) {
    LADiskStats *disk = [[s telemetry] disk];
    LANetworkStats *net = [[s telemetry] network];
    NSUInteger n = [s historyCount];
    // The time each was read at. The made-up clock can be missing, a computer's own can't.
    LASystemTelemetry *then = [before telemetry];
    BOOL hadDisk = !before || [[[then disk] valueForKey:@"sampleTimestamp"] doubleValue] > 0;
    BOOL hadNetwork = !before || [[[then network] valueForKey:@"sampleTimestamp"] doubleValue] > 0;
    // A reading in which the processors did not move adds nothing to a chart.
    BOOL grew = !before || n != [before historyCount] ||
        [disk historyReadBytesPerSec] != [[then disk] historyReadBytesPerSec];
    double reads[] = { [disk readBytesPerSec], [disk writeBytesPerSec], [disk busyPercent] };
    double moves[] = { [net rxBytesPerSec], [net txBytesPerSec] };
    if (!rateIsKnown("disk I/O",reads,3,n && grew && [disk available] ? [disk historyReadBytesPerSec]+n-1 : NULL)) {
        if (hadDisk) fail("there is no disk rate after a reading with one");
        if (![LADiskReading(disk) isEqual:@"R — · W —"] || [LADiskCaption(disk) rangeOfString:@"Busy"].length)
            fail("no disk rate is shown as %s, %s",[LADiskReading(disk) UTF8String],[LADiskCaption(disk) UTF8String]);
    }
    if (!rateIsKnown("the network",moves,2,n && grew && [net available] ? [net historyRxBytesPerSec]+n-1 : NULL)) {
        if (hadNetwork) fail("there is no network rate after a reading with one");
        if (![LANetworkReading(net) isEqual:@"↓ — · ↑ —"])
            fail("no network rate is shown as %s",[LANetworkReading(net) UTF8String]);
    }
}

static void checkNumbers(LAProcSampler *s) {
    NSUInteger n = [s historyCount];
    range("cpu",[s cpuTotalPercent],0,100,NO);
    range("cpu user",[s cpuUserPercent],0,100,NO);
    range("cpu system",[s cpuSystemPercent],0,100,NO);
    range("cpu waiting",[s cpuIOWaitPercent],0,100,NO);
    range("cpu idle",[s cpuIdlePercent],0,100,NO);
    if ([s coreCount] > 512) fail("%lu processors",(unsigned long)[s coreCount]);
    for (NSUInteger i=0; i<[s coreCount]; i++) {
        range("a processor",[s corePercentAtIndex:i],0,100,NO);
        series("a processor's chart",[s historyForCoreAtIndex:i],n,100);
    }
    range("memory",[s memUsedPercent],0,100,NO);
    range("swap",[s swapUsedPercent],0,100,NO);
    if ([s memUsedBytes] > [s memTotalBytes]) fail("more memory used than there is");
    if ([s swapUsedBytes] > [s swapTotalBytes]) fail("more swap used than there is");
    range("load",[s load1],0,1e9,NO);
    range("load",[s load5],0,1e9,NO);
    range("load",[s load15],0,1e9,NO);
    range("uptime",[s uptimeSeconds],0,1e12,NO);
    series("cpu chart",[s historyCpuTotal],n,100);
    series("cpu chart",[s historyCpuUser],n,100);
    series("cpu chart",[s historyCpuSys],n,100);
    series("cpu chart",[s historyCpuIO],n,100);
    series("memory chart",[s historyMemPercent],n,100);
    series("swap chart",[s historySwapPercent],n,100);

    LAPowerStatus *power = [[s telemetry] power];
    double battery = [power batteryPowerWatts], shared = 0, most = [s needs] & LANeedPower ? 0 : 2000;
    for (LAProcessEntry *e in [s processes]) {
        range("a process's cpu",[e cpuPercent],0,100,NO);
        range("a process's cpu of one core",[e cpuCorePercent],0,100.0*MAX((NSUInteger)1,[s coreCount]),NO);
        range("a process's cpu time",[e cpuTimeSeconds],0,1e18,NO);
        range("a process's memory",[e memPercent],0,100,NO);
        range("a process's graphics",[e gpuPercent],0,400,NO);
        range("a process's reads",[e ioReadBytesPerSec],0,1e24,NO);
        range("a process's writes",[e ioWriteBytesPerSec],0,1e24,NO);
        range("a process's wakeups",[e wakeupsPerSec],0,1e24,NO);
        range("a process's power",[e powerScore],0,1e24,NO);
        range("a process's watts",[e powerWatts],0,isfinite(battery) ? battery*1.0001 : most,YES);
        range("a process's priority",[e niceValue],-20,19,NO);
        range("a process's threads",[e threads],1,INT_MAX,NO);
        range("a process's parent",[e ppid],0,INT_MAX,NO);
        if (isfinite([e powerWatts])) shared += [e powerWatts];
        if (![e name] || ![e user] || ![e commandLine] || ![e appGroup]) fail("a process with no name");
    }
    if (shared > 0) range("the watts of all",shared,0,isfinite(battery) ? battery*1.0001 : most,NO);

    LASystemTelemetry *tel = [s telemetry];
    range("cpu temperature",[tel headlineCPUTempCelsius],2,150,YES);
    range("gpu temperature",[tel headlineGPUTempCelsius],2,150,YES);
    series("cpu temperature chart",[tel historyCPUTemp],n,150);
    series("gpu temperature chart",[tel historyGPUTemp],n,150);
    for (LATempSensor *t in [tel temperatures]) {
        range("a temperature",[t celsius],2,150,YES);
        range("a high limit",[t maxCelsius],0,200,YES);
        range("a critical limit",[t critCelsius],0,200,YES);
        series("a temperature chart",[t historyCelsius],n,150);
    }
    for (LAFanSensor *f in [tel fans]) {
        range("a fan",[f rpm],0,30000,YES);
        range("a fan's power",[f pwmPercent],0,100,YES);
    }
    range("battery",[power batteryPercent],0,100,YES);
    range("battery watts",battery,0,2000,YES);
    range("battery temperature",[power batteryTempCelsius],-20,100,YES);
    range("time left",[power timeRemainingSeconds],0,1e30,YES);
    range("processor watts",[power packagePowerWatts],0,1e6,YES);
    range("processor clock",[power cpuFreqAvgMHz],0,1e5,YES);
    series("power chart",[power historyPowerWatts],n,1e6);
    checkDevices([[tel disk] devices],"a disk of the list twice");
    checkDevices([[tel network] interfaces],"a network card of the list twice");
    // A part that was not read the time before has no rate yet. checkRates says when that may be.
    LADiskStats *disk = [tel disk];
    LANetworkStats *net = [tel network];
    range("disk reads",[disk readBytesPerSec],0,1e24,YES);
    range("disk writes",[disk writeBytesPerSec],0,1e24,YES);
    range("disk busy",[disk busyPercent],0,100,YES);
    range("network receive",[net rxBytesPerSec],0,1e24,YES);
    range("network send",[net txBytesPerSec],0,1e24,YES);
    series("disk reads chart",[disk historyReadBytesPerSec],n,1e24);
    series("disk writes chart",[disk historyWriteBytesPerSec],n,1e24);
    series("network receive chart",[net historyRxBytesPerSec],n,1e24);
    series("network send chart",[net historyTxBytesPerSec],n,1e24);
    range("the top of the disk chart",LADiskCeiling(s),1,1e25,NO);
    range("the top of the network chart",LANetworkCeiling(s),1,1e25,NO);
    LAPressureStats *psi = [tel pressure];
    double pressures[] = { [psi cpuSome10], [psi cpuSome60], [psi memSome10], [psi memSome60], [psi memFull10],
        [psi ioSome10], [psi ioSome60], [psi ioFull10] };
    for (int i=0; i<8; i++) range("pressure",pressures[i],0,100,YES);
    for (LAGPU *g in [s gpus]) {
        range("a card's use",[g utilization],0,100,YES);
        range("a card's memory",[g vramPercent],0,100,YES);
        range("a card's temperature",[g primaryTempCelsius],2,150,YES);
        range("a card's watts",[g powerWatts],0,2000,YES);
        range("a card's clock",[g coreClockMHz],0,50000,YES);
        series("a card's chart",[g historyUtilization],n,100);
        series("a card's memory chart",[g historyVRAM],n,100);
    }
}

// The same rules for the words a person reads. The made-up names never have a number and a unit together.
static BOOL isWord(const char *text, const char *at, size_t length) {
    return (at == text || !isalnum((unsigned char)at[-1])) && !isalnum((unsigned char)at[length]);
}
// A process, a group and a service count one core as 100%, so theirs may reach this. Every other share stops at 100.
static double coreMost = 100;
static void checkLine(const char *line) {
    const char *at;
    static const char *const never[] = { "nan", "inf", "NaN", "infinity" };
    for (int i=0; i<4; i++)
        for (at = line; (at = strstr(at,never[i])); at++)
            if (isWord(line,at,strlen(never[i]))) { fail("it says: %.160s",line); return; }
    // These lines name what a view leaves out when it has none.
    if (strstr(line,"(null)") && strncmp(line,"process ",8) && strncmp(line,"gpu ",4) && !strstr(line,"chart") &&
        strncmp(line,"commands ",9) && strncmp(line,"power ",6) &&
        strncmp(line,"graphics ",9)) { fail("it says: %.160s",line); return; }
    BOOL card = strstr(line,"GPU activity") != NULL;
    BOOL cores = strstr(line," row cpu: ") || strstr(line," pane CPU of one core: ") ||
        (!strncmp(line,"service ",8) && strstr(line," row: "));
    // The text report is one line here, and its table of processes is its last part.
    const char *table = !strncmp(line,"footer report ",14) ? strstr(line,"Processes (by CPU, where 100% is one core") : NULL;
    for (at = line; (at = strchr(at,'%')); at++) {
        const char *start = at;
        while (start > line && (isdigit((unsigned char)start[-1]) || start[-1] == '.' || start[-1] == '-')) start--;
        if (start == at) continue;
        double value = strtod(start,NULL);
        double most = cores || (table && at > table) || !strncmp(at+1," of one core",12) ? coreMost : card ? 400 : 100;
        if (value < 0 || value > most) { fail("it says: %.160s",line); return; }
    }
    for (at = line; (at = strchr(at,'-')); at++) {
        if (!isdigit((unsigned char)at[1]) || (at > line && (isalnum((unsigned char)at[-1]) || strchr("-/_.",at[-1])))) continue;
        const char *unit = at+1+strspn(at+1,"0123456789.,");
        while (*unit == ' ') unit++;
        static const char *const units[] = { "%", "B", "KiB", "MiB", "GiB", "W", "RPM", "MHz", "GHz", "/s", "h", "m", "s", "°" };
        for (int i=0; i<14; i++)
            if (!strncmp(unit,units[i],strlen(units[i])) && !isalpha((unsigned char)unit[strlen(units[i])])) {
                fail("it says: %.160s",line);
                return;
            }
    }
}
static unsigned long long linesRead;
static void checkText(LAProcSampler *s, BOOL lists) {
    static NSArray *shown;
    coreMost = 100.0*MAX((NSUInteger)1,[s coreCount]);
    rewind(said);
    emit(@"footer: %@",LAProcessStatus(s,[s totalProcesses],2,NO));
    emitProcesses(s);
    emitSystem(s);
    emitParts(s,[s needs]);
    if (lists) {
        emitLists(s,&shown);
        emitServices(s);
        [shown release];
        shown = nil;
    }
    long length = ftell(said);
    fflush(said);
    saidText[length] = 0;
    for (char *line = saidText; *line; ) {
        char *newline = strchrnul(line,'\n');
        BOOL last = !*newline;
        *newline = 0;
        // The unrounded pass is for its last lines: what was left out must not be shown.
        if (!strncmp(line,"shown although",14)) fail("%s",line);
        checkLine(line);
        linesRead++;
        if (last) break;
        line = newline+1;
    }
    if (!lists) return;
    NSData *json = [[s exportJSONReport] dataUsingEncoding:NSUTF8StringEncoding];
    if (!json || ![NSJSONSerialization JSONObjectWithData:json options:0 error:NULL]) fail("a report that is not JSON");
}

// How many files this program has open.
static int openFiles(void) {
    int count = 0;
    DIR *folder = opendir("/proc/self/fd");
    while (readdir(folder)) count++;
    closedir(folder);
    return count-3;     // . and .. and the folder itself
}
static int openAtRest;
static void checkFiles(void) {
    int now = openFiles();
    NSUInteger kept = [LAProcSampler filesKeptOpen];
    if (now != openAtRest+(int)kept) fail("%d files are open, %d of them this test's and %lu kept",now,openAtRest,(unsigned long)kept);
}
static double seconds(void) {
    struct timespec now;
    clock_gettime(CLOCK_MONOTONIC,&now);
    return (double)now.tv_sec+(double)now.tv_nsec*1e-9;
}
