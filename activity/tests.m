// SPDX-License-Identifier: GPL-2.0-or-later
#import "ProcSampler.h"
#import "../kit/LumenChart.h"
#include <signal.h>
#include <unistd.h>
#include <assert.h>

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

static LAProcSampler *advance(LAProcSampler *sample) {
    usleep(15000);
    LAProcSampler *next = [[[LAProcSampler alloc] initWithPrevious:sample] autorelease];
    assert([next available]);
    return next;
}

static void testGPUs(void) {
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

    testGPUs();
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
        if (count>1) assert([next historyCpuTotal][count-2]==[sample historyCpuTotal][[sample historyCount]-1]);
        [sample release]; sample = next;
        [step drain];
    }
    assert([sample historyCount]==LA_HISTORY_MAX);
    [sample release];
    [pool drain];
    puts("Verified chart range, GPU suspend, hotplug, gaps, snapshot rollover, process identity and signal guards");
    return 0;
}
