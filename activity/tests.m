// SPDX-License-Identifier: GPL-2.0-or-later
#import "ProcSampler.h"
#import "../kit/LumenChart.h"
#include <signal.h>
#include <sys/resource.h>
#include <sys/stat.h>
#include <sys/wait.h>
#include <unistd.h>
#include <assert.h>
#include <math.h>
#include <stdlib.h>
#include <string.h>

static LAProcessEntry *find(LAProcSampler *sample, int pid) {
    NSArray *items = [sample filteredProcessesWithScope:LAFilterMine
        query:[NSString stringWithFormat:@"pid:%d",pid] sortBy:LASortByCPU ascending:NO];
    assert([items count]==1);
    return [items objectAtIndex:0];
}

// The test container mounts /tmp/drm read-only at /sys/class/drm.
static void writeMetric(const char *file, const char *value) {
    FILE *out = fopen(file,"w");
    assert(out);
    fprintf(out,"%s\n",value);
    assert(!fclose(out));
}

static void makeDir(const char *path) {
    NSFileManager *fm = [NSFileManager defaultManager];
    assert([fm createDirectoryAtPath:[NSString stringWithUTF8String:path]
         withIntermediateDirectories:YES attributes:nil error:NULL]);
}

static LAProcSampler *advance(LAProcSampler *sample) {
    usleep(20000);
    LAProcSampler *next = [[[LAProcSampler alloc] initWithPrevious:sample] autorelease];
    assert([next available]);
    return next;
}

// What does not change is taken over from the sample before. A process that
// becomes another program must not go on under its old name and command.
static void testBecomesAnotherProgram(void) {
    int go[2];
    assert(!pipe(go));
    pid_t child = fork();
    if (!child) {
        char byte;
        if (read(go[0],&byte,1) == 1) execl("/bin/sleep","sleep","31",(char *)NULL);
        _exit(1);
    }
    LAProcSampler *sample = advance([[[LAProcSampler alloc] init] autorelease]);
    LAProcessEntry *before = find(sample,child);
    NSString *name = [before name], *command = [before commandLine];
    assert([command rangeOfString:@"activity-tests"].location != NSNotFound);
    sample = advance(sample);
    assert([[find(sample,child) name] isEqual:name] && [[find(sample,child) commandLine] isEqual:command]);
    assert([find(sample,child) hasIORate] && [[find(sample,child) user] isEqual:[before user]]);
    assert(write(go[1],"x",1) == 1);
    for (int i=0; i<50 && ![[find(sample,child) name] isEqual:@"sleep"]; i++) sample = advance(sample);
    assert([[find(sample,child) commandLine] isEqual:@"sleep 31"]);
    // Work done between two samples shows as such.
    volatile double busy = 0;
    double until = [NSDate timeIntervalSinceReferenceDate] + .3;
    while ([NSDate timeIntervalSinceReferenceDate] < until) busy += 1;
    sample = advance(sample);
    assert([find(sample,getpid()) cpuPercent] > 0);
    kill(child,SIGKILL);
    waitpid(child,NULL,0);
    close(go[0]); close(go[1]);
}

// A program started with a file name from an old computer, and one whose long
// command is cut in the middle of a character, still say what they are.
static void testCommandsThatAreNotUTF8(void) {
    char longName[1400];
    for (size_t i=0; i+1<sizeof(longName); i+=2) memcpy(longName+i,"\xC3\xA9",2);
    longName[sizeof(longName)-2] = 0;
    const char *odd[] = { "caf\xE9 \xE6\x97\xA5\xE6\x9C\xAC.txt", longName };
    for (int i=0; i<2; i++) {
        int gate[2];
        assert(!pipe(gate));
        pid_t child = fork();
        if (!child) {
            dup2(gate[0],0);
            close(gate[1]);
            execl("/bin/sh","sh","-c","read xy",odd[i],(char *)NULL);
            _exit(1);
        }
        close(gate[0]);
        LAProcSampler *sample = [[[LAProcSampler alloc] init] autorelease];
        for (int n=0; n<50 && ![[find(sample,child) name] isEqual:@"sh"]; n++) {
            usleep(20000);
            sample = [[[LAProcSampler alloc] init] autorelease];
        }
        NSString *command = [find(sample,child) commandLine];
        if (!i) assert([command isEqual:[NSString stringWithUTF8String:"sh -c read xy caf\xC3\xA9 \xE6\x97\xA5\xE6\x9C\xAC.txt"]]);
        else {
            // Every character is whole, and nothing is made up at the cut.
            NSString *names = [command substringFromIndex:[@"sh -c read xy " length]];
            assert([names length] > 400);
            assert(![[names stringByTrimmingCharactersInSet:[NSCharacterSet characterSetWithCharactersInString:
                [NSString stringWithUTF8String:"\xC3\xA9"]]] length]);
        }
        close(gate[1]);
        kill(child,SIGKILL);
        waitpid(child,NULL,0);
    }
}

// The kernel cuts a name at 15 bytes, and rows keep their places for a person
// who is about to choose one.
static void testWholeNamesAndSteadyRows(void) {
    assert(!symlink("/bin/sh","/tmp/lumen-a-rather-long-name"));
    int gate[2];
    assert(!pipe(gate));
    pid_t child = fork();
    if (!child) {
        dup2(gate[0],0);
        close(gate[1]);
        execl("/tmp/lumen-a-rather-long-name","/tmp/lumen-a-rather-long-name","-c","read x",(char *)NULL);
        _exit(1);
    }
    close(gate[0]);
    LAProcSampler *sample = [[[LAProcSampler alloc] init] autorelease];
    for (int i=0; i<50 && ![[find(sample,child) name] hasPrefix:@"lumen-a-"]; i++) sample = advance(sample);
    assert([[find(sample,child) name] isEqual:@"lumen-a-rather-long-name"]);
    LAProcSampler *next = advance(sample);
    assert([[find(next,child) name] isEqual:@"lumen-a-rather-long-name"]);
    // It is still the process that Quit would ask about.
    assert([find(next,child) stillMatches]);

    LAProcessEntry *me = find(sample,getpid()), *other = find(sample,child);
    LAProcessEntry *meNow = find(next,getpid()), *otherNow = find(next,child);
    NSArray *shown = [NSArray arrayWithObjects:me,other,nil];
    NSArray *swapped = [NSArray arrayWithObjects:otherNow,meNow,nil];
    NSArray *steady = [NSArray arrayWithObjects:meNow,otherNow,nil];
    assert([LAKeepingOrder(shown,swapped) isEqual:steady]);
    // One that ended goes, and a new one comes last.
    assert([LAKeepingOrder([NSArray arrayWithObject:other],[NSArray arrayWithObject:meNow]) isEqual:[NSArray arrayWithObject:meNow]]);
    assert([LAKeepingOrder([NSArray arrayWithObject:other],[NSArray arrayWithObjects:meNow,otherNow,nil]) isEqual:swapped]);
    close(gate[1]);
    kill(child,SIGKILL);
    waitpid(child,NULL,0);
    unlink("/tmp/lumen-a-rather-long-name");
}

static void testGPUs(void) {
    unsetenv("LUMEN_ACTIVITY_SYS_ROOT");
    unsetenv("LUMEN_ACTIVITY_PROC_ROOT");
    LAProcSampler *empty = [[[LAProcSampler alloc] init] autorelease];
    assert([empty available] && ![[empty gpus] count]);
    assert(!chdir("/tmp/drm"));
    writeMetric("card0/device/gpu_busy_percent","0");
    writeMetric("card0/device/mem_info_vram_total","4294967296");
    writeMetric("card0/device/mem_info_vram_used","1073741824");
    writeMetric("card1/device/gpu_busy_percent","100");
    writeMetric("card1/device/power/runtime_status","suspended");
    writeMetric("card0-DP-1/device/gpu_busy_percent","99");
    writeMetric("renderD128/device/gpu_busy_percent","99");
    LAProcSampler *first = advance(empty);
    assert([[first gpus] count]==2 && [first historyCount]==1);
    LAGPU *zero = [[first gpus] objectAtIndex:0], *sleeping = [[first gpus] objectAtIndex:1];
    assert([zero utilization]==0 && [zero vramPercent]==25 && [zero historyVRAM][0]==25);
    assert([sleeping suspended] && isnan([sleeping utilization]));

    writeMetric("card0/device/gpu_busy_percent","101");
    writeMetric("card0/device/mem_info_vram_total","0");
    writeMetric("card1/device/power/runtime_status","active");
    LAProcSampler *second = advance(first);
    LAGPU *bad = [[second gpus] objectAtIndex:0], *awake = [[second gpus] objectAtIndex:1];
    assert(isnan([bad utilization]) && isnan([bad vramPercent]));
    assert([awake utilization]==100 && isnan([awake vramPercent]));
    assert(isnan([awake historyUtilization][0]) && [awake historyUtilization][1]==100);
    assert([sleeping suspended] && [zero vramPercent]==25);

    writeMetric("card0/device/gpu_busy_percent","75");
    writeMetric("card0/device/mem_info_vram_total","4294967296");
    writeMetric("card0/device/mem_info_vram_used","123x");
    assert(!rename("card1","retired"));
    assert(!rename("replacement","card1"));
    writeMetric("card1/device/gpu_busy_percent","42");
    LAProcSampler *third = advance(second);
    LAGPU *back = [[third gpus] objectAtIndex:0], *replacement = [[third gpus] objectAtIndex:1];
    const double *history = [back historyUtilization];
    assert(history[0]==0 && isnan(history[1]) && history[2]==75 && isnan([back vramPercent]));
    assert(isnan([replacement historyUtilization][1]) && [replacement historyUtilization][2]==42);
    writeMetric("card0/device/mem_info_vram_used","1073741824");
}

static void testTelemetryAndSensors(void) {
    const char *sys = "/tmp/test-sys";
    const char *proc = "/tmp/test-proc";
    [[NSFileManager defaultManager] removeItemAtPath:[NSString stringWithUTF8String:sys] error:NULL];
    [[NSFileManager defaultManager] removeItemAtPath:[NSString stringWithUTF8String:proc] error:NULL];

    // Create hwmon fixtures: CPU (k10temp), NVMe, RAM DIMM (jc42), Wi-Fi, ThinkPad EC + fans,
    // redundant acpi_fan, active GPU hwmon (deduped via DRM), and runtime-suspended GPU hwmon.
    makeDir("/tmp/test-sys/class/hwmon/hwmon0"); // k10temp
    writeMetric("/tmp/test-sys/class/hwmon/hwmon0/name", "k10temp");
    writeMetric("/tmp/test-sys/class/hwmon/hwmon0/temp1_label", "Tctl");
    writeMetric("/tmp/test-sys/class/hwmon/hwmon0/temp1_input", "64500");
    writeMetric("/tmp/test-sys/class/hwmon/hwmon0/temp1_max", "85000");
    writeMetric("/tmp/test-sys/class/hwmon/hwmon0/temp1_crit", "95000");

    makeDir("/tmp/test-sys/class/hwmon/hwmon1"); // nvme
    writeMetric("/tmp/test-sys/class/hwmon/hwmon1/name", "nvme");
    writeMetric("/tmp/test-sys/class/hwmon/hwmon1/temp1_label", "Composite");
    writeMetric("/tmp/test-sys/class/hwmon/hwmon1/temp1_input", "51000");
    writeMetric("/tmp/test-sys/class/hwmon/hwmon1/temp1_max", "70000");
    writeMetric("/tmp/test-sys/class/hwmon/hwmon1/temp1_crit", "80000");

    makeDir("/tmp/test-sys/class/hwmon/hwmon2"); // jc42 RAM DIMM
    writeMetric("/tmp/test-sys/class/hwmon/hwmon2/name", "jc42");
    writeMetric("/tmp/test-sys/class/hwmon/hwmon2/temp1_input", "44500");

    makeDir("/tmp/test-sys/class/hwmon/hwmon3"); // ath11k Wi-Fi
    writeMetric("/tmp/test-sys/class/hwmon/hwmon3/name", "ath11k_hwmon");
    writeMetric("/tmp/test-sys/class/hwmon/hwmon3/temp1_input", "54000");

    makeDir("/tmp/test-sys/class/hwmon/hwmon4"); // thinkpad EC + fans + bogus 1C channel
    writeMetric("/tmp/test-sys/class/hwmon/hwmon4/name", "thinkpad");
    writeMetric("/tmp/test-sys/class/hwmon/hwmon4/temp1_label", "CPU");
    writeMetric("/tmp/test-sys/class/hwmon/hwmon4/temp1_input", "63000");
    writeMetric("/tmp/test-sys/class/hwmon/hwmon4/temp4_input", "1000"); // 1C disconnected bogus
    writeMetric("/tmp/test-sys/class/hwmon/hwmon4/fan1_input", "3331");
    writeMetric("/tmp/test-sys/class/hwmon/hwmon4/fan2_input", "2717");
    writeMetric("/tmp/test-sys/class/hwmon/hwmon4/pwm1", "166");

    makeDir("/tmp/test-sys/class/hwmon/hwmon5"); // redundant acpi_fan at 0 RPM
    writeMetric("/tmp/test-sys/class/hwmon/hwmon5/name", "acpi_fan");
    writeMetric("/tmp/test-sys/class/hwmon/hwmon5/fan1_input", "0");

    makeDir("/tmp/test-sys/class/hwmon/hwmon6"); // acpitz static 20C dummy
    writeMetric("/tmp/test-sys/class/hwmon/hwmon6/name", "acpitz");
    writeMetric("/tmp/test-sys/class/hwmon/hwmon6/temp1_input", "20000");

    // DRM card0 (active with hwmon + DPM clocks) and card1 (suspended, chmod 000 on sensor files!)
    makeDir("/tmp/test-sys/class/drm/card0/device/power");
    makeDir("/tmp/test-sys/class/drm/card0/device/hwmon/hwmon7");
    writeMetric("/tmp/test-sys/class/drm/card0/device/power/runtime_status", "active");
    writeMetric("/tmp/test-sys/class/drm/card0/device/product_name", "AMD Radeon 680M");
    writeMetric("/tmp/test-sys/class/drm/card0/device/gpu_busy_percent", "55");
    writeMetric("/tmp/test-sys/class/drm/card0/device/mem_info_vram_total", "4294967296");
    writeMetric("/tmp/test-sys/class/drm/card0/device/mem_info_vram_used", "1073741824");
    writeMetric("/tmp/test-sys/class/drm/card0/device/pp_dpm_sclk", "0: 400Mhz\n1: 2100Mhz *");
    writeMetric("/tmp/test-sys/class/drm/card0/device/pp_dpm_mclk", "0: 800Mhz\n1: 1600Mhz *");
    writeMetric("/tmp/test-sys/class/drm/card0/device/hwmon/hwmon7/name", "amdgpu");
    writeMetric("/tmp/test-sys/class/drm/card0/device/hwmon/hwmon7/temp1_label", "edge");
    writeMetric("/tmp/test-sys/class/drm/card0/device/hwmon/hwmon7/temp1_input", "57000");
    writeMetric("/tmp/test-sys/class/drm/card0/device/hwmon/hwmon7/temp2_label", "junction");
    writeMetric("/tmp/test-sys/class/drm/card0/device/hwmon/hwmon7/temp2_input", "63000");
    writeMetric("/tmp/test-sys/class/drm/card0/device/hwmon/hwmon7/temp3_label", "mem");
    writeMetric("/tmp/test-sys/class/drm/card0/device/hwmon/hwmon7/temp3_input", "54000");
    writeMetric("/tmp/test-sys/class/drm/card0/device/hwmon/hwmon7/fan1_input", "1850");
    writeMetric("/tmp/test-sys/class/drm/card0/device/hwmon/hwmon7/power1_average", "35900000");
    assert(!symlink("../../drm/card0/device/hwmon/hwmon7", "/tmp/test-sys/class/hwmon/hwmon7"));
    assert(!symlink("../../drm/card0/device", "/tmp/test-sys/class/drm/card0/device/hwmon/hwmon7/device"));

    makeDir("/tmp/test-sys/class/drm/card1/device/power");
    makeDir("/tmp/test-sys/class/drm/card1/device/hwmon/hwmon8");
    writeMetric("/tmp/test-sys/class/drm/card1/device/power/runtime_status", "suspended");
    writeMetric("/tmp/test-sys/class/drm/card1/device/product_name", "AMD Radeon RX 6500M");
    writeMetric("/tmp/test-sys/class/drm/card1/device/gpu_busy_percent", "88");
    writeMetric("/tmp/test-sys/class/drm/card1/device/hwmon/hwmon8/name", "amdgpu");
    writeMetric("/tmp/test-sys/class/drm/card1/device/hwmon/hwmon8/temp1_label", "edge");
    writeMetric("/tmp/test-sys/class/drm/card1/device/hwmon/hwmon8/temp1_input", "79000");
    assert(!chmod("/tmp/test-sys/class/drm/card1/device/hwmon/hwmon8/temp1_input", 0));
    assert(!symlink("../../drm/card1/device/hwmon/hwmon8", "/tmp/test-sys/class/hwmon/hwmon8"));
    assert(!symlink("../../drm/card1/device", "/tmp/test-sys/class/drm/card1/device/hwmon/hwmon8/device"));

    // Power supply, cpufreq, platform_profile, thermal_throttle, block
    makeDir("/tmp/test-sys/class/power_supply/AC");
    writeMetric("/tmp/test-sys/class/power_supply/AC/type", "Mains");
    writeMetric("/tmp/test-sys/class/power_supply/AC/online", "1");
    makeDir("/tmp/test-sys/class/power_supply/BAT0");
    writeMetric("/tmp/test-sys/class/power_supply/BAT0/type", "Battery");
    writeMetric("/tmp/test-sys/class/power_supply/BAT0/status", "Charging");
    writeMetric("/tmp/test-sys/class/power_supply/BAT0/capacity", "70");
    writeMetric("/tmp/test-sys/class/power_supply/BAT0/power_now", "32100000");
    writeMetric("/tmp/test-sys/class/power_supply/BAT0/energy_now", "50400000");
    writeMetric("/tmp/test-sys/class/power_supply/BAT0/energy_full", "72000000");
    writeMetric("/tmp/test-sys/class/power_supply/BAT0/temp", "312");

    makeDir("/tmp/test-sys/devices/system/cpu/cpu0/cpufreq");
    makeDir("/tmp/test-sys/devices/system/cpu/cpu1/cpufreq");
    writeMetric("/tmp/test-sys/devices/system/cpu/cpu0/cpufreq/scaling_cur_freq", "4400000");
    writeMetric("/tmp/test-sys/devices/system/cpu/cpu1/cpufreq/scaling_cur_freq", "3600000");
    writeMetric("/tmp/test-sys/devices/system/cpu/cpu0/cpufreq/scaling_governor", "schedutil");
    makeDir("/tmp/test-sys/devices/system/cpu/cpu0/thermal_throttle");
    writeMetric("/tmp/test-sys/devices/system/cpu/cpu0/thermal_throttle/core_throttle_count", "2");
    makeDir("/tmp/test-sys/firmware/acpi");
    writeMetric("/tmp/test-sys/firmware/acpi/platform_profile", "balanced");
    makeDir("/tmp/test-sys/block/nvme0n1");

    // Proc telemetry: diskstats, net/dev, pressure/{cpu,memory,io}
    makeDir("/tmp/test-proc/net");
    makeDir("/tmp/test-proc/pressure");
    writeMetric("/tmp/test-proc/diskstats",
        "259 0 nvme0n1 100 0 2000 50 80 0 1000 40 0 100 90\n"
        "259 1 nvme0n1p1 100 0 2000 50 80 0 1000 40 0 100 90\n"
        "7 0 loop0 50 0 500 10 0 0 0 0 0 10 10");
    writeMetric("/tmp/test-proc/net/dev",
        "Inter-|   Receive                                                |  Transmit\n"
        " face |bytes    packets errs drop fifo frame compressed multicast|bytes    packets errs drop fifo colls carrier compressed\n"
        "    lo: 100000 100 0 0 0 0 0 0 100000 100 0 0 0 0 0 0\n"
        " wlan0: 1048576 900 0 0 0 0 0 0 524288 450 0 0 0 0 0 0\n"
        "  tun0: 1000000 900 0 0 0 0 0 0 500000 450 0 0 0 0 0 0");
    makeDir("/tmp/test-sys/class/net/wlan0/device");
    writeMetric("/tmp/test-proc/pressure/cpu", "some avg10=2.40 avg60=1.80 avg300=1.10 total=12345");
    writeMetric("/tmp/test-proc/pressure/memory",
        "some avg10=8.50 avg60=4.20 avg300=2.10 total=23456\n"
        "full avg10=1.20 avg60=0.80 avg300=0.40 total=3456");
    writeMetric("/tmp/test-proc/pressure/io",
        "some avg10=3.10 avg60=2.00 avg300=1.00 total=4567\n"
        "full avg10=0.50 avg60=0.30 avg300=0.10 total=567");

    setenv("LUMEN_ACTIVITY_SYS_ROOT", sys, 1);
    setenv("LUMEN_ACTIVITY_PROC_ROOT", proc, 1);

    LAProcSampler *s0 = [[[LAProcSampler alloc] init] autorelease];
    assert([s0 available]);
    assert([s0 sampleWallTime] > 1700000000.0);

    // Advance disk & network counters and warm CPU temp for second sample
    writeMetric("/tmp/test-sys/class/hwmon/hwmon0/temp1_input", "83000"); // warm (>= 85-5)
    writeMetric("/tmp/test-proc/diskstats",
        "259 0 nvme0n1 200 0 10192 80 120 0 5096 60 0 120 140\n"
        "259 1 nvme0n1p1 200 0 10192 80 120 0 5096 60 0 120 140\n"
        "7 0 loop0 80 0 800 20 0 0 0 0 0 20 20");
    writeMetric("/tmp/test-proc/net/dev",
        "Inter-|   Receive                                                |  Transmit\n"
        " face |bytes    packets errs drop fifo frame compressed multicast|bytes    packets errs drop fifo colls carrier compressed\n"
        "    lo: 900000 900 0 0 0 0 0 0 900000 900 0 0 0 0 0 0\n"
        " wlan0: 2097152 1800 0 0 0 0 0 0 1048576 900 0 0 0 0 0 0\n"
        "  tun0: 2000000 1800 0 0 0 0 0 0 1000000 900 0 0 0 0 0 0");

    LAProcSampler *s1 = advance(s0);
    assert([s1 historyCount] == 1);
    assert([s1 historyForCoreAtIndex:0] != NULL);

    // Check GPUs (active card0 has full hwmon/DPM stats; suspended card1 has NANs)
    assert([[s1 gpus] count] == 2);
    LAGPU *g0 = [[s1 gpus] objectAtIndex:0];
    LAGPU *g1 = [[s1 gpus] objectAtIndex:1];
    assert(![g0 suspended] && fabs([g0 tempEdgeCelsius] - 57.0) < 0.01);
    assert(fabs([g0 tempHotspotCelsius] - 63.0) < 0.01);
    assert(fabs([g0 tempMemCelsius] - 54.0) < 0.01);
    assert(fabs([g0 fanRPM] - 1850.0) < 0.1);
    assert(fabs([g0 powerWatts] - 35.9) < 0.05);
    assert(fabs([g0 coreClockMHz] - 2100.0) < 0.1);
    assert(fabs([g0 memClockMHz] - 1600.0) < 0.1);
    assert([g1 suspended] && isnan([g1 tempEdgeCelsius]) && isnan([g1 powerWatts]) && isnan([g1 fanRPM]));

    // Check temperatures: bogus 1C & static 20C acpitz filtered, GPU hwmon deduped
    LASystemTelemetry *tel = [s1 telemetry];
    assert(tel != nil);
    BOOL sawCPU = NO, sawNVMe = NO, sawMem = NO, sawWifi = NO;
    for (LATempSensor *t in [tel temperatures]) {
        assert([t celsius] > 2.0); // bogus 1C must be filtered
        assert(![[t driver] isEqual:@"amdgpu"]); // GPU hwmon must not duplicate
        assert(![[t driver] isEqual:@"acpitz"]); // dummy 20C acpitz filtered when real sensors exist
        if ([[t driver] isEqual:@"k10temp"]) {
            sawCPU = YES;
            assert(fabs([t celsius] - 83.0) < 0.01);
            assert([t alertLevel] == LASensorWarm);
        }
        if ([t category] == LASensorStorage) sawNVMe = YES;
        if ([t category] == LASensorMemory) sawMem = YES;
        if ([t category] == LASensorWireless) sawWifi = YES;
    }
    assert(sawCPU && sawNVMe && sawMem && sawWifi);
    assert(fabs([tel headlineCPUTempCelsius] - 83.0) < 0.01);
    assert(fabs([tel headlineGPUTempCelsius] - 57.0) < 0.01);
    assert([[LATempSensor formatTemp:100.0 fahrenheit:NO] isEqual:@"100.0°C"]);
    assert([[LATempSensor formatTemp:100.0 fahrenheit:YES] isEqual:@"212.0°F"]);

    // Critical threshold check on 3rd sample
    writeMetric("/tmp/test-sys/class/hwmon/hwmon0/temp1_input", "94000");
    LAProcSampler *s2 = advance(s1);
    BOOL sawCrit = NO;
    for (LATempSensor *t in [[s2 telemetry] temperatures]) {
        if ([[t driver] isEqual:@"k10temp"] && [t alertLevel] == LASensorCritical) sawCrit = YES;
    }
    assert(sawCrit);

    // Fans: thinkpad fan1/fan2 present, redundant 0 RPM acpi_fan filtered
    assert([[tel fans] count] == 2);
    LAFanSensor *f0 = [[tel fans] objectAtIndex:0];
    assert(fabs([f0 rpm] - 3331.0) < 0.1 && isfinite([f0 pwmPercent]) && [f0 pwmPercent] > 60.0);

    // Power, clocks, profile, throttle
    LAPowerStatus *pwr = [tel power];
    assert([pwr available] && [pwr onAC] && [pwr hasBattery]);
    assert(fabs([pwr batteryPercent] - 70.0) < 0.1);
    assert(fabs([pwr batteryPowerWatts] - 32.1) < 0.1);
    assert(fabs([pwr batteryTempCelsius] - 31.2) < 0.1);
    assert(isfinite([pwr timeRemainingSeconds]) && [pwr timeRemainingSeconds] > 1000.0);
    assert(fabs([pwr cpuFreqAvgMHz] - 4000.0) < 0.1);
    assert([[pwr cpuGovernor] isEqual:@"schedutil"]);
    assert([[pwr powerProfile] isEqual:@"balanced"]);
    assert([pwr hasThrottleInfo] && [pwr thermalThrottleCount] == 2);

    // Disk & Network rates (filtered to physical disk nvme0n1 & non-loopback wlan0)
    LADiskStats *disk = [tel disk];
    assert([disk available] && [[disk devices] count] == 1);
    assert([[[[disk devices] objectAtIndex:0] name] isEqual:@"nvme0n1"]);
    assert([disk readBytesPerSec] > 0 && [disk writeBytesPerSec] > 0);
    assert([disk historyReadBytesPerSec][0] > 0);

    LANetworkStats *net = [tel network];
    // A VPN's traffic is the network card's traffic too. It is listed, and counted once.
    assert([net available] && [[net interfaces] count] == 2);
    NSArray *names = [[net interfaces] valueForKey:@"name"];
    assert([names containsObject:@"wlan0"] && [names containsObject:@"tun0"]);
    assert([net totalRxBytes] == 2097152 && [net totalTxBytes] == 1048576);
    assert([net rxBytesPerSec] > 0 && [net txBytesPerSec] > 0);
    assert([net historyRxBytesPerSec][0] > 0);

    // Pressure (PSI)
    LAPressureStats *psi = [tel pressure];
    assert([psi available]);
    assert(fabs([psi cpuSome10] - 2.4) < 0.01);
    assert(fabs([psi memSome10] - 8.5) < 0.01);
    assert([[psi summaryLabel] isEqual:@"Elevated"]);

    // Export text & JSON reports
    NSString *txtC = [s2 exportTextReportFahrenheit:NO];
    NSString *txtF = [s2 exportTextReportFahrenheit:YES];
    assert([txtC rangeOfString:@"°C"].location != NSNotFound);
    assert([txtF rangeOfString:@"°F"].location != NSNotFound);
    assert([txtC rangeOfString:@"AMD Radeon 680M"].location != NSNotFound);
    NSString *json = [s2 exportJSONReport];
    assert([json length] > 200);
    assert([json writeToFile:@"/tmp/activity-snapshot-test.json" atomically:YES encoding:NSUTF8StringEncoding error:NULL]);

    // Thermal zone fallback when hwmon is empty
    [[NSFileManager defaultManager] removeItemAtPath:@"/tmp/test-sys/class/hwmon" error:NULL];
    makeDir("/tmp/test-sys/class/hwmon");
    makeDir("/tmp/test-sys/class/thermal/thermal_zone0");
    writeMetric("/tmp/test-sys/class/thermal/thermal_zone0/type", "x86_pkg_temp");
    writeMetric("/tmp/test-sys/class/thermal/thermal_zone0/temp", "58000");
    LAProcSampler *tz = [[[LAProcSampler alloc] init] autorelease];
    assert([[[tz telemetry] temperatures] count] >= 1);

    // Restore permissions before cleanup
    chmod("/tmp/test-sys/class/drm/card1/device/hwmon/hwmon8/temp1_input", 0644);
    unsetenv("LUMEN_ACTIVITY_SYS_ROOT");
    unsetenv("LUMEN_ACTIVITY_PROC_ROOT");
}

static void testTreeGroupServicesAndControls(void) {
    // Spawn two disposable sleep children to test Tree, App Grouping, SIGSTOP/SIGCONT, and nice.
    pid_t c1 = fork();
    assert(c1 >= 0);
    if (c1 == 0) { execl("/bin/sleep", "sleep", "30", (char *)NULL); _exit(1); }
    pid_t c2 = fork();
    assert(c2 >= 0);
    if (c2 == 0) { execl("/bin/sleep", "sleep", "30", (char *)NULL); _exit(1); }
    usleep(50000);

    LAProcSampler *s = [[[LAProcSampler alloc] init] autorelease];
    assert([s available]);

    // Tree mode: our children must sit at depth >= 1
    NSArray *tree = [s filteredProcessesWithScope:LAFilterMine query:@""
        sortBy:LASortByPID ascending:YES displayMode:LAProcessListTree];
    BOOL foundChildDepth = NO;
    for (LAProcessEntry *e in tree) {
        if ([e pid] == c1 && [e treeDepth] >= 1) foundChildDepth = YES;
    }
    assert(foundChildDepth);

    // Grouped mode: our two sleep children roll up into a group row
    NSArray *grouped = [s filteredProcessesWithScope:LAFilterMine query:@"sleep"
        sortBy:LASortByCPU ascending:NO displayMode:LAProcessListGrouped];
    BOOL foundSleepGroup = NO;
    for (LAProcessEntry *e in grouped) {
        if ([e isGroup] && [e groupMemberCount] >= 2) {
            foundSleepGroup = YES;
            assert([e signalRestriction] != nil);
            assert([[e identity] hasPrefix:@"group:"]);
            assert([[e groupMemberPIDs] count] == [e groupMemberCount]);
        }
    }
    assert(foundSleepGroup);

    // Safe SIGSTOP / SIGCONT & nice on disposable child c1
    LAProcessEntry *e1 = find(s, c1);
    NSString *err = nil;
    LAProcessReview *stopRev = [[[LAProcessReview alloc] initWithEntry:e1 signal:SIGSTOP error:&err] autorelease];
    assert(stopRev && !err);
    assert([stopRev sendOnce] == nil);
    usleep(40000);
    LAProcSampler *afterStop = advance(s);
    LAProcessEntry *stopped = find(afterStop, c1);
    assert([stopped stateChar] == 'T');

    LAProcessReview *contRev = [[[LAProcessReview alloc] initWithEntry:stopped signal:SIGCONT error:&err] autorelease];
    assert(contRev && !err);
    assert([contRev sendOnce] == nil);
    usleep(40000);
    LAProcSampler *afterCont = advance(afterStop);
    LAProcessEntry *resumed = find(afterCont, c1);
    assert([resumed stateChar] != 'T');

    assert([LAProcessReview setNice:19 forEntry:resumed] == nil);
    LAProcSampler *afterNice = advance(afterCont);
    assert([find(afterNice, c1) niceValue] == 19);

    // Linux keeps a priority for each thread, so lowering the main one alone
    // leaves the threads that do the work as they were.
    pid_t c3 = fork();
    assert(c3 >= 0);
    if (c3 == 0) {
        execlp("python3","python3","-c",
            "import threading,time\nfor i in range(3): threading.Thread(target=time.sleep,args=(30,)).start()",(char *)NULL);
        _exit(1);
    }
    usleep(600000);
    LAProcSampler *withThreads = advance(afterNice);
    LAProcessEntry *worker = find(withThreads,c3);
    assert([worker threads] == 4);
    int lowerNice = (int)MIN(19L, MAX([worker niceValue] + 1L, 10L));
    assert([LAProcessReview setNice:lowerNice forEntry:worker] == nil);
    NSString *tasks = [NSString stringWithFormat:@"/proc/%d/task",c3];
    NSArray *ids = [[NSFileManager defaultManager] contentsOfDirectoryAtPath:tasks error:NULL];
    assert([ids count] == 4);
    for (NSString *thread in ids) assert(getpriority(PRIO_PROCESS,[thread intValue]) == lowerNice);
    // Nobody but an administrator gets a priority back, so it is not offered.
    assert([LAProcessReview mayChangeNice:0 to:10] && [LAProcessReview mayChangeNice:10 to:10]);
    if (geteuid()) {
        struct rlimit none = {0,0};
        assert(setrlimit(RLIMIT_NICE,&none) == 0);
        assert(![LAProcessReview mayChangeNice:lowerNice to:0]);
        NSString *refusal = [LAProcessReview setNice:0 forEntry:find(advance(withThreads),c3)];
        assert([refusal rangeOfString:@"administrator"].location != NSNotFound);
    }
    kill(c3,SIGKILL);
    waitpid(c3,NULL,0);

    // What this session runs in is never suspended: nothing would be left to resume it.
    LAProcessEntry *above = find(withThreads,getppid());
    if (![above signalRestriction]) {
        assert([above holdsSession] && ![find(withThreads,c1) holdsSession]);
        assert(![[LAProcessReview alloc] initWithEntry:above signal:SIGSTOP error:&err] &&
            [err rangeOfString:@"freeze"].location != NSNotFound);
    }

    // Systemd services fixture test (sorting: failed -> running -> inactive)
    writeMetric("/tmp/test-services.tsv",
        "User\tdormant.service\tloaded\tinactive\tdead\tDormant Service\n"
        "System\tNetworkManager.service\tloaded\tactive\trunning\tNetwork Manager\n"
        "User\tpipewire.service\tloaded\tactive\trunning\tPipeWire Multimedia Service\n"
        "User\tbroken.service\tloaded\tfailed\tfailed\tBroken Example Unit");
    setenv("LUMEN_ACTIVITY_SERVICES_FILE", "/tmp/test-services.tsv", 1);
    NSArray *svcs = [LASystemTelemetry sampleServicesWithProcesses:[afterNice processes]];
    assert([svcs count] == 4);
    assert([[[svcs objectAtIndex:0] unit] isEqual:@"broken.service"] && [[svcs objectAtIndex:0] isFailed]);
    assert([[svcs objectAtIndex:1] isRunning] && [[svcs objectAtIndex:2] isRunning]);
    assert([[[svcs objectAtIndex:3] unit] isEqual:@"dormant.service"]);
    unsetenv("LUMEN_ACTIVITY_SERVICES_FILE");

    kill(c1, SIGKILL);
    kill(c2, SIGKILL);
    waitpid(c1, NULL, 0);
    waitpid(c2, NULL, 0);
}

static void testProcessPowerScoring(void) {
    // 1. DRM fdinfo parser: sums all drm-engine-* lines and ignores drm-engine-capacity-*.
    const char *i915Info =
        "pos:\t0\n"
        "flags:\t0100002\n"
        "drm-driver:\ti915\n"
        "drm-client-id:\t79\n"
        "drm-engine-render:\t1500000000 ns\n"
        "drm-engine-video:\t500000000 ns\n"
        "drm-engine-capacity-render:\t1\n";
    NSString *drv = nil, *cid = nil;
    BOOL hasDRM = NO;
    double secs = [LAProcessEntry parseDRMEngineSecondsFromFDInfo:i915Info
                                                           driver:&drv
                                                         clientID:&cid
                                                           hasDRM:&hasDRM];
    assert(hasDRM && [drv isEqual:@"i915"] && [cid isEqual:@"79"]);
    assert(fabs(secs - 2.0) < 1e-6);

    const char *amdInfo =
        "drm-driver:\tamdgpu\n"
        "drm-client-id:\t42\n"
        "drm-engine-gfx:\t250 ms\n"
        "drm-engine-dec:\t100000 us\n"
        "drm-engine-compute:\t1.5 s\n"
        "drm-engine-capacity-gfx:\t4\n";
    secs = [LAProcessEntry parseDRMEngineSecondsFromFDInfo:amdInfo
                                                    driver:&drv
                                                  clientID:&cid
                                                    hasDRM:&hasDRM];
    assert(hasDRM && [drv isEqual:@"amdgpu"] && [cid isEqual:@"42"]);
    assert(fabs(secs - 1.85) < 1e-6);

    const char *plainPipe = "pos:\t0\nflags:\t00\nmnt_id:\t15\nino:\t9912\n";
    secs = [LAProcessEntry parseDRMEngineSecondsFromFDInfo:plainPipe
                                                    driver:&drv
                                                  clientID:&cid
                                                    hasDRM:&hasDRM];
    assert(!hasDRM && secs == 0.0 && drv == nil);

    // 2. Weighted Energy Impact score formula (CPU + GPU + Wakeups + Disk I/O).
    double pCPU = 0, pGPU = 0, pWake = 0, pIO = 0;
    double score = [LAProcessEntry powerScoreForCPUPercent:12.5
                                                     cores:8
                                                gpuPercent:50.0
                                             wakeupsPerSec:200.0
                                             ioBytesPerSec:(10.0 * 1024.0 * 1024.0)
                                                    outCPU:&pCPU
                                                    outGPU:&pGPU
                                                 outWakeup:&pWake
                                                     outIO:&pIO];
    assert(fabs(pCPU - 100.0) < 1e-6);
    assert(fabs(pGPU - 60.0) < 1e-6);
    assert(fabs(pWake - 2.0) < 1e-6);
    assert(fabs(pIO - 5.0) < 1e-6);
    assert(fabs(score - 167.0) < 1e-6);

    // 3. Formatting across unavailable, idle, AC score, and battery watts.
    assert([[LAProcessEntry formatPowerScore:50.0 watts:NAN available:NO] isEqual:@"—"]);
    assert([[LAProcessEntry formatPowerScore:0.01 watts:NAN available:YES] isEqual:@"—"]);
    assert([[LAProcessEntry formatPowerScore:42.5 watts:NAN available:YES] isEqual:@"42.5"]);
    assert([[LAProcessEntry formatPowerScore:142.4 watts:NAN available:YES] isEqual:@"142"]);
    assert([[LAProcessEntry formatPowerScore:12.0 watts:1.44 available:YES] isEqual:@"~1.4 W"]);
    assert([[LAProcessEntry formatPowerScore:0.5 watts:0.02 available:YES] isEqual:@"<0.1 W"]);

    // 4. Live process power sampling: Charging (no ~W) vs Discharging (~W attributed).
    const char *sys = "/tmp/test-power-sys";
    [[NSFileManager defaultManager] removeItemAtPath:[NSString stringWithUTF8String:sys] error:NULL];
    makeDir("/tmp/test-power-sys/class/power_supply/AC");
    makeDir("/tmp/test-power-sys/class/power_supply/BAT0");
    writeMetric("/tmp/test-power-sys/class/power_supply/AC/type", "Mains");
    writeMetric("/tmp/test-power-sys/class/power_supply/AC/online", "1");
    writeMetric("/tmp/test-power-sys/class/power_supply/BAT0/type", "Battery");
    writeMetric("/tmp/test-power-sys/class/power_supply/BAT0/status", "Charging");
    writeMetric("/tmp/test-power-sys/class/power_supply/BAT0/capacity", "80");
    writeMetric("/tmp/test-power-sys/class/power_supply/BAT0/power_now", "25000000");

    setenv("LUMEN_ACTIVITY_SYS_ROOT", sys, 1);
    pid_t sleeper = fork();
    assert(sleeper >= 0);
    if (sleeper == 0) { execl("/bin/sleep", "sleep", "30", (char *)NULL); _exit(1); }

    LAProcSampler *s0 = [[[LAProcSampler alloc] init] autorelease];
    assert([s0 available]);
    assert(![find(s0, getpid()) hasPower]);

    // Burn CPU briefly so our own process has clear non-zero power impact.
    volatile double spin = 0;
    double until = [NSDate timeIntervalSinceReferenceDate] + 0.25;
    while ([NSDate timeIntervalSinceReferenceDate] < until) spin += 1.0;

    // While Charging on AC: powerScore > 0, but powerWatts MUST be NAN (not charging rate!).
    LAProcSampler *sCharge = advance(s0);
    LAProcessEntry *meCharge = find(sCharge, getpid());
    LAProcessEntry *sleepCharge = find(sCharge, sleeper);
    assert([meCharge hasPower] && [meCharge powerScore] > [sleepCharge powerScore]);
    assert(isnan([meCharge powerWatts]));
    assert([[meCharge formattedPowerDetail] rangeOfString:@"Impact"].location != NSNotFound);
    assert([[meCharge formattedPowerBreakdown] rangeOfString:@"CPU"].location != NSNotFound);

    // Switch battery to Discharging at 12.0 W: powerWatts must be attributed and bounded.
    writeMetric("/tmp/test-power-sys/class/power_supply/AC/online", "0");
    writeMetric("/tmp/test-power-sys/class/power_supply/BAT0/status", "Discharging");
    writeMetric("/tmp/test-power-sys/class/power_supply/BAT0/power_now", "12000000");

    until = [NSDate timeIntervalSinceReferenceDate] + 0.25;
    while ([NSDate timeIntervalSinceReferenceDate] < until) spin += 1.0;
    LAProcSampler *sBatt = advance(sCharge);
    LAProcessEntry *meBatt = find(sBatt, getpid());
    LAProcessEntry *sleepBatt = find(sBatt, sleeper);
    assert([meBatt hasPower] && [meBatt powerScore] > [sleepBatt powerScore]);
    assert(isfinite([meBatt powerWatts]) && [meBatt powerWatts] > 0.0 && [meBatt powerWatts] < 12.0);
    assert([[meBatt formattedPower] hasPrefix:@"~"] || [[meBatt formattedPower] isEqual:@"<0.1 W"]);
    assert([[meBatt formattedPowerDetail] rangeOfString:@"W"].location != NSNotFound);

    double totalWatts = 0.0;
    for (LAProcessEntry *e in [sBatt processes]) {
        if (isfinite([e powerWatts])) totalWatts += [e powerWatts];
    }
    assert(totalWatts > 0.0 && totalWatts <= 12.001);

    // Sorting by LASortByPower puts busy process ahead of sleeper.
    NSArray *byPower = [sBatt filteredProcessesWithScope:LAFilterMine
                                                   query:@""
                                                  sortBy:LASortByPower
                                               ascending:NO
                                             displayMode:LAProcessListFlat];
    NSUInteger idxMe = NSNotFound, idxSleep = NSNotFound;
    for (NSUInteger i = 0; i < [byPower count]; i++) {
        int p = [[byPower objectAtIndex:i] pid];
        if (p == getpid()) idxMe = i;
        if (p == sleeper) idxSleep = i;
    }
    assert(idxMe != NSNotFound && idxSleep != NSNotFound && idxMe < idxSleep);

    // Tree copy preserves power fields.
    LAProcessEntry *treeCopy = [[meBatt copyWithTreeDepth:2 lastChild:YES] autorelease];
    assert([treeCopy hasPower] == [meBatt hasPower]);
    assert(fabs([treeCopy powerScore] - [meBatt powerScore]) < 1e-6);
    assert(fabs([treeCopy powerWatts] - [meBatt powerWatts]) < 1e-6);

    // JSON export includes power fields.
    NSString *json = [sBatt exportJSONReport];
    assert([json rangeOfString:@"\"powerScore\":"].location != NSNotFound);
    assert([json rangeOfString:@"\"powerWatts\":"].location != NSNotFound);
    assert([json rangeOfString:@"\"wakeupsPerSec\":"].location != NSNotFound);
    assert([json rangeOfString:@"\"gpuPercent\":"].location != NSNotFound);

    kill(sleeper, SIGKILL);
    waitpid(sleeper, NULL, 0);
    unsetenv("LUMEN_ACTIVITY_SYS_ROOT");
    [[NSFileManager defaultManager] removeItemAtPath:[NSString stringWithUTF8String:sys] error:NULL];
}

int main(void) {
    NSAutoreleasePool *pool = [NSAutoreleasePool new];
    double readings[] = {NAN, 12, 6, INFINITY, 3};
    assert(!LMChartMeasure(NULL,0).count);
    assert(!LMChartMeasure(readings,1).count);
    LMChartRange range = LMChartMeasure(readings,5);
    assert(range.count==3 && range.mean==7 && range.minimum==3 && range.maximum==12);
    NSRect plot = NSMakeRect(10,20,120,60);
    assert(NSEqualPoints(LMChartPoint(plot,0,1,25,100),NSMakePoint(130,65)));
    assert(NSEqualPoints(LMChartPoint(plot,0,3,-1,100),NSMakePoint(10,80)));
    assert(NSEqualPoints(LMChartPoint(plot,1,3,200,100),NSMakePoint(70,20)));

    testBecomesAnotherProgram();
    testCommandsThatAreNotUTF8();
    testWholeNamesAndSteadyRows();
    testGPUs();
    testTelemetryAndSensors();
    testTreeGroupServicesAndControls();
    testProcessPowerScoring();

    LAProcSampler *sample = [LAProcSampler new];
    assert([sample available] && ![sample historyCount]);
    LAProcessEntry *me = [[find(sample,getpid()) retain] autorelease];
    assert([me signalRestriction] && [me stillMatches]);
    NSString *error = nil;
    assert(![[LAProcessReview alloc] initWithEntry:me signal:SIGTERM error:&error] && error);
    assert(![[LAProcessReview alloc] initWithEntry:nil signal:SIGKILL error:NULL]);
    LAProcessEntry *parent = find(sample,getppid());
    assert([parent stillMatches]);
    NSNumber *start = [NSNumber numberWithUnsignedLongLong:[parent startTimeTicks]];
    [parent setValue:[NSNumber numberWithInt:0] forKey:@"startTimeTicks"];
    assert(![parent stillMatches]);
    assert(![[LAProcessReview alloc] initWithEntry:parent signal:SIGKILL error:NULL]);
    [parent setValue:start forKey:@"startTimeTicks"];
    assert([parent stillMatches]);
    [parent setValue:[NSNumber numberWithInt:getuid()+1] forKey:@"uid"];
    assert([parent signalRestriction] && ![parent stillMatches]);
    assert(![[LAProcessReview alloc] initWithEntry:parent signal:SIGTERM error:NULL]);

    for (int i=0;i<LA_HISTORY_MAX+2;i++) {
        NSAutoreleasePool *step = [NSAutoreleasePool new];
        usleep(15000);
        char busy[16];
        snprintf(busy,sizeof(busy),"%d",i);
        writeMetric("card0/device/gpu_busy_percent",busy);
        LAProcSampler *next = [[LAProcSampler alloc] initWithPrevious:sample];
        assert([next sampleCount]==[sample sampleCount]+1);
        assert([[find(next,getpid()) identity] isEqual:[me identity]]);
        NSUInteger count = [next historyCount];
        assert(count>0 && count<=LA_HISTORY_MAX);
        LAGPU *gpu = [[next gpus] objectAtIndex:0];
        assert([gpu historyUtilization][count-1]==i && [gpu historyVRAM][count-1]==25);
        assert([gpu historyUtilization][0]==i+1-count);
        assert([next historyCpuTotal][count-1]==[next cpuTotalPercent]);
        assert([next historyMemPercent][count-1]==[next memUsedPercent]);
        assert([next historyForCoreAtIndex:0] != NULL);
        if (count>1) assert([next historyCpuTotal][count-2]==[sample historyCpuTotal][[sample historyCount]-1]);
        [sample release]; sample = next;
        [step drain];
    }
    assert([sample historyCount]==LA_HISTORY_MAX);
    [sample release];
    [pool drain];
    puts("Verified charts, GPUs, hwmon/thermal/fans/power/disk/net/PSI, tree, groups, SIGSTOP/SIGCONT/nice, services, exports, rollover and signal guards");
    return 0;
}
