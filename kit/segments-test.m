// SPDX-License-Identifier: LGPL-2.1-or-later
#import <LumenStep/LumenSegments.inc>
#include <assert.h>
@interface Target : NSObject { @public int commits; }
@end
@implementation Target
- (void)select:(id)sender { commits++; }
@end
int main(void) {
    NSAutoreleasePool *pool = [NSAutoreleasePool new];
    [NSApplication sharedApplication];
    Target *target = [Target new];
    NSWindow *window = [[NSWindow alloc] initWithContentRect:NSMakeRect(0,0,320,64)
        styleMask:NSTitledWindowMask backing:NSBackingStoreBuffered defer:NO];
    LMSegments *group = [[LMSegments alloc] initWithFrame:NSMakeRect(0,0,300,40)
        labels:[NSArray arrayWithObjects:@"Day",@"Week",@"Month",nil] target:target action:@selector(select:)];
    [[window contentView] addSubview:group];
    [window makeFirstResponder:[group selectedButton]];
    [group setSelectedIndex:2];
    assert(!target->commits && [window firstResponder]==[group buttonAtIndex:2]);
    NSString *key = [NSString stringWithFormat:@"%C",(unichar)NSRightArrowFunctionKey];
    [[group selectedButton] keyDown:[NSEvent keyEventWithType:NSKeyDown location:NSZeroPoint modifierFlags:0
        timestamp:0 windowNumber:[window windowNumber] context:nil characters:key charactersIgnoringModifiers:key
        isARepeat:NO keyCode:0]];
    assert(target->commits==1 && [group selectedIndex]==0);
    LMSegmentButton *item = (LMSegmentButton *)[group buttonAtIndex:1];
    [item accessibilityPerformPress];
    [item accessibilityPerformPress];
    assert(target->commits==2 && [item accessibilitySelected] && [window firstResponder]==item);
    [group setFrameSize:NSMakeSize(319,40)];
    assert(NSMaxX([[group buttonAtIndex:2] frame])==319);
    [group release]; [target release]; [window close]; [pool drain];
    return 0;
}
