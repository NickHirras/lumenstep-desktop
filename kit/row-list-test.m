// SPDX-License-Identifier: LGPL-2.1-or-later
#import <LumenStep/LumenSelection.inc>
#import <LumenStep/LumenRowList.inc>
#import <LumenStep/LumenImageCollection.inc>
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
    [list publishRows:[NSArray arrayWithObjects:@"a",@"c",nil] selected:@"b"];
    NSCAssert(![[list lumenAccessibilitySelection] count] && [list lumenAccessibilityFocusIndex] == 0,
        @"a row that is gone selects nothing, and the keyboard goes on beside it");
    [list publishRows:[NSArray arrayWithObjects:@"b",@"a",nil] selected:@"b"];
    NSCAssert(![list lumenAccessibilitySetSelection:[NSIndexSet indexSetWithIndex:2]], @"stale");
    NSCAssert(![list lumenAccessibilitySetSelection:[NSIndexSet indexSetWithIndexesInRange:NSMakeRange(0,2)]], @"multiple");
    NSCAssert([list lumenAccessibilitySetSelection:[NSIndexSet indexSet]], @"clear");
    NSCAssert(![[list lumenAccessibilitySelection] count], @"empty selection");
    LMSelection *model = [LMSelection new];
    [model publish:[@"a b c d e f" componentsSeparatedByString:@" "]];
    [model selectIndex:0 extend:NO toggle:NO];
    LMImageCollection *photos = [[LMImageCollection alloc] initWithFrame:NSZeroRect];
    [photos useSelection:model];
    [photos layoutInViewport:NSMakeSize(720,400) filmstrip:NO minWidth:200 captionHeight:44];
    NSCAssert([photos lumenAccessibilityIsGrid], @"contact sheet");
    [photos choose:2 flags:NSShiftKeyMask pointer:YES];
    unichar end = NSEndFunctionKey;
    NSString *key = [NSString stringWithCharacters:&end length:1];
    [photos keyDown:[NSEvent keyEventWithType:NSKeyDown location:NSZeroPoint modifierFlags:NSControlKeyMask
        timestamp:0 windowNumber:0 context:nil characters:key charactersIgnoringModifiers:key isARepeat:NO keyCode:0]];
    NSCAssert([photos lumenAccessibilityFocusIndex]==5 && [[photos lumenAccessibilitySelection] count]==3,
        @"keyboard End moves only focus with Control");
    [photos choose:3 flags:NSControlKeyMask pointer:NO];
    NSCAssert([[photos lumenAccessibilitySelection] count]==3 && [photos lumenAccessibilityFocusIndex]==3,
        @"independent focus, fixed range");
    [photos layoutInViewport:NSMakeSize(320,96) filmstrip:YES minWidth:108 captionHeight:0];
    [photos choose:5 flags:0 pointer:NO];
    NSCAssert(![photos lumenAccessibilityIsGrid] && NSWidth([photos bounds])>320 &&
        [photos lumenAccessibilityFocusIndex]==5 && [[photos lumenAccessibilitySelection] count]==3,
        @"browse strip without replacing the batch");
    [photos layoutInViewport:NSMakeSize(320,400) filmstrip:NO minWidth:200 captionHeight:44];
    NSCAssert(NSHeight([photos bounds])>1000 && ![photos lumenAccessibilitySetSelection:[NSIndexSet indexSetWithIndex:6]],
        @"compact reflow rejects stale selection");
    [photos release]; [model release];
    [list release]; [pool drain];
    return 0;
}
