// SPDX-License-Identifier: LGPL-2.1-or-later
#import <LumenStep/LumenDate.inc>
#include <assert.h>
int main(void) {
    NSAutoreleasePool *pool=[NSAutoreleasePool new];
    NSTimeZone *zone=[NSTimeZone timeZoneWithName:@"America/Toronto"];
    assert(!LMParseCivilDay(@"2026-+1-02") && !LMParseCivilDay(@"2026- 1-02"));
    assert(!LMParseCivilDay(@"2025-02-29") && !LMParseCivilDay(@"2026-03-08x"));
    NSCalendarDate *day=LMParseCivilDay(@"2026-03-08");
    assert(day && [LMParseCivilDay([LMCivilFormatter() stringFromDate:day]) isEqual:day]);
    assert(![LMWallTimes(day,2,30,zone) count]);
    NSArray *fold=LMWallTimes(LMParseCivilDay(@"2026-11-01"),1,30,zone);
    assert([fold count]==2 && [[fold lastObject] timeIntervalSinceDate:[fold firstObject]]==3600);
    assert([LMUTCOffset([fold firstObject]) isEqual:@"UTC-04:00"]);
    assert([LMUTCOffset([fold lastObject]) isEqual:@"UTC-05:00"]);
    zone=[NSTimeZone timeZoneWithName:@"Australia/Lord_Howe"];
    fold=LMWallTimes(LMParseCivilDay(@"2026-04-05"),1,45,zone);
    assert([fold count]==2 && [[fold lastObject] timeIntervalSinceDate:[fold firstObject]]==1800);
    [pool drain];
    return 0;
}
