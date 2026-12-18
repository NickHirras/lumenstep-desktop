// SPDX-License-Identifier: LGPL-2.1-or-later
#import <LumenStep/LumenSelection.inc>
#import <LumenStep/LumenRowList.inc>
@interface TestList : LMRowList
@end
@implementation TestList
- (BOOL)selectRow:(NSUInteger)i {
    NSArray *keys = [self lumenAccessibilityItemIDs];
    [self publishRows:keys selected:i == NSNotFound ? nil : [keys objectAtIndex:i]];
    return YES;
}
@end
int main(void) {
    NSAutoreleasePool *pool = [NSAutoreleasePool new];
    [NSApplication sharedApplication];
    TestList *list = [[TestList alloc] initWithFrame:NSMakeRect(0,0,100,100)];
    NSArray *keys = [NSArray arrayWithObjects:@"a",@"b",nil];
    [list publishRows:keys selected:@"b"];
    NSCAssert([list lumenAccessibilityFocusIndex] == 1, @"initial focus");
    [list publishRows:[NSArray arrayWithObjects:@"b",@"a",nil] selected:@"b"];
    NSCAssert([list lumenAccessibilityFocusIndex] == 0, @"stable identity");
    NSCAssert(![list lumenAccessibilitySetSelection:[NSIndexSet indexSetWithIndex:2]], @"stale");
    NSCAssert(![list lumenAccessibilitySetSelection:[NSIndexSet indexSetWithIndexesInRange:NSMakeRange(0,2)]], @"multiple");
    NSCAssert([list lumenAccessibilitySetSelection:[NSIndexSet indexSet]], @"clear");
    NSCAssert(![[list lumenAccessibilitySelection] count], @"empty selection");
    [list release]; [pool drain];
    return 0;
}
