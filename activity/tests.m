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
        LAProcSampler *next = [[LAProcSampler alloc] initWithPrevious:sample];
        assert([next sampleCount]==[sample sampleCount]+1);
        assert([[find(next,getpid()) identity] isEqual:[me identity]]);
        NSUInteger count = [next historyCount];
        assert(count>0 && count<=LA_HISTORY_MAX);
        assert([next historyCpuTotal][count-1]==[next cpuTotalPercent]);
        assert([next historyMemPercent][count-1]==[next memUsedPercent]);
        if (count>1) assert([next historyCpuTotal][count-2]==[sample historyCpuTotal][[sample historyCount]-1]);
        [sample release]; sample = next;
        [step drain];
    }
    assert([sample historyCount]==LA_HISTORY_MAX);
    [sample release];
    [pool drain];
    puts("Verified chart range, gaps, snapshot rollover, process identity and signal guards");
    return 0;
}
