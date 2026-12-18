// SPDX-License-Identifier: LGPL-2.1-or-later
#import <LumenStep/LumenTableColumns.inc>
#include <assert.h>
int main(void)
{
    NSAutoreleasePool *pool = [NSAutoreleasePool new];
    NSArray *keys = [NSArray arrayWithObjects:@"name",@"date",@"owner",nil];
    NSDictionary *pref = [NSDictionary dictionaryWithObjectsAndKeys:
        [NSNumber numberWithInt:160],@"date",[NSNumber numberWithInt:100],@"owner",nil];
    LMTableColumns *c = [[LMTableColumns alloc] initWithKeys:keys defaults:keys saved:nil];
    [c layoutWidth:560 preferred:pref minimumPinned:180];
    assert([c pinnedWidth] == 300 && [c originForKey:@"owner"] == 460 && ![c limit]);
    [c toggle:@"name"]; [c toggle:@"unknown"]; [c move:@"date" by:-1];
    assert([[c visibleKeys] isEqual:keys]);
    [c setWidth:210 forKey:@"date"];
    [c move:@"date" by:1];
    NSDictionary *saved = [c snapshot];
    [c toggle:@"owner"];
    [c release];
    c = [[LMTableColumns alloc] initWithKeys:keys defaults:keys saved:saved];
    [c layoutWidth:320 preferred:pref minimumPinned:180];
    assert([c pinnedWidth] == 160 && [c columnWidth:@"date"] == 210 && [c limit] == 150);
    [c reveal:@"date"];
    assert([c offset] == 100 && [c originForKey:@"date"] == 160 && [c originForKey:@"name"] == 0);
    [c scrollBy:900];
    assert([c offset] == 150);
    [c layoutWidth:800 preferred:pref minimumPinned:180];
    assert([c offset] == 0 && [c pinnedWidth] == 490);
    [c release];
    NSArray *bad = [NSArray arrayWithObjects:@"owner",@"owner",@"gone",@"name",nil];
    c = [[LMTableColumns alloc] initWithKeys:keys defaults:keys saved:
        [NSDictionary dictionaryWithObjectsAndKeys:bad,@"order",@"invalid",@"widths",nil]];
    assert([[c visibleKeys] count] == 2 && [[[c visibleKeys] firstObject] isEqual:@"name"]);
    [c toggle:@"owner"];
    [c layoutWidth:320 preferred:pref minimumPinned:180];
    assert([c pinnedWidth] == 320 && ![c limit]);
    [c release];
    [pool drain];
    return 0;
}
