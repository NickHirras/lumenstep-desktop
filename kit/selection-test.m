// SPDX-License-Identifier: LGPL-2.1-or-later
#import <LumenStep/LumenSelection.inc>
#include <assert.h>
int main(void)
{
    NSAutoreleasePool *pool = [NSAutoreleasePool new];
    LMSelection *s = [LMSelection new];
    [s publish:[@"A B C D E" componentsSeparatedByString:@" "]];
    [s selectIndex:0 extend:NO toggle:NO];
    [s focusIndex:2];
    assert([[s selectedKeys] count] == 1);
    [s selectIndex:2 extend:NO toggle:YES];
    [s selectIndex:4 extend:NO toggle:YES];
    [s contextIndex:2];
    assert([[s selectedKeys] count] == 3 && [[s anchorKey] isEqual:@"E"]);
    LMSelection *snapshot = [s copy];
    [s selectIndex:1 extend:YES toggle:NO];
    [s selectIndex:3 extend:YES toggle:NO];
    assert([[s selectedKeys] count] == 2);
    [s contextIndex:0];
    assert([[s selectedKeys] count] == 1);
    [s publish:[@"E D C B" componentsSeparatedByString:@" "]];
    assert([[s focusedKey] isEqual:@"B"]);
    [snapshot publish:[@"E A D" componentsSeparatedByString:@" "]];
    assert([[snapshot focusedKey] isEqual:@"D"] && [[snapshot selectedKeys] count] == 2);
    [snapshot contextIndex:NSNotFound];
    assert(![[snapshot selectedKeys] count]);
    [snapshot release]; [s release];
    LMCollectionLayout grid = {{10,-10},{100,60},{90,55},3,5};
    assert(LMCollectionMove(grid,2,NSDownArrowFunctionKey) == 4);
    assert(LMCollectionMove(grid,2,NSRightArrowFunctionKey) == 2);
    assert(LMCollectionIndexAtPoint(grid,NSMakePoint(111,52)) == 4);
    assert(LMCollectionIndexAtPoint(grid,NSMakePoint(101,52)) == NSNotFound);
    assert(LMCollectionIndexAtPoint(grid,NSMakePoint(211,52)) == NSNotFound);
    [pool drain];
    return 0;
}
