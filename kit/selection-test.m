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
    [snapshot release];
    assert([s focusIndex:2]);
    NSSet *before = [[s selectedKeys] retain];
    NSString *anchor = [[s anchorKey] retain];
    assert([s replaceSelection:[NSIndexSet indexSetWithIndex:0]]);
    assert([s focusIndex] == 2 && [[s anchorKey] isEqual:anchor]);
    assert([before containsObject:@"B"] && ![[s selectedKeys] containsObject:@"B"]);
    assert(![s replaceSelection:nil] && ![s setIndexes:[NSIndexSet indexSetWithIndex:4]]);
    assert([[s indexes] firstIndex] == 0 && [[s indexes] count] == 1);
    assert([s setIndexes:[s indexes]] && [s focusIndex] == 0);
    [before release]; [anchor release];
    [s publish:[@"D B E C" componentsSeparatedByString:@" "]];
    assert([s focusIndex] == 2 && [[s indexes] firstIndex] == 2);
    [s selectIndex:3 extend:NO toggle:NO];
    [s publish:[@"X E D B" componentsSeparatedByString:@" "]];
    assert([[s focusedKey] isEqual:@"E"] && [[s anchorKey] isEqual:@"E"]);
    [s publish:[NSArray arrayWithObject:@"New"]];
    assert([s focusIndex] == NSNotFound && ![[s indexes] count]);
    [s release];
    LMCollectionLayout grid = {{10,-10},{100,60},{90,55},3,5};
    assert(LMCollectionMove(grid,2,NSDownArrowFunctionKey) == 4);
    assert(LMCollectionMove(grid,2,NSRightArrowFunctionKey) == 2);
    assert(LMCollectionIndexAtPoint(grid,NSMakePoint(111,52)) == 4);
    assert(LMCollectionIndexAtPoint(grid,NSMakePoint(101,52)) == NSNotFound);
    assert(LMCollectionIndexAtPoint(grid,NSMakePoint(211,52)) == NSNotFound);
    NSUInteger next = 42;
    assert(!LMCollectionNavigate(grid,0,' ',&next) && next == 42);
    assert(!LMCollectionNavigate(grid,5,NSLeftArrowFunctionKey,&next));
    assert(LMCollectionNavigate(grid,NSNotFound,NSEndFunctionKey,&next) && next == 4);
    assert(LMCollectionNavigate(grid,2,NSDownArrowFunctionKey,&next) && next == 4);
    assert(LMCollectionNavigate(grid,3,NSLeftArrowFunctionKey,&next) && next == 3);
    grid.count = 0;
    assert(!LMCollectionNavigate(grid,NSNotFound,NSHomeFunctionKey,&next));
    [pool drain];
    return 0;
}
