// SPDX-License-Identifier: LGPL-2.1-or-later
#import <LumenStep/LumenDate.inc>
#include <assert.h>
@interface DateProbe : NSObject {
    NSWindow *window;
    NSButton *button;
    int accepted;
}
@end
@implementation DateProbe
- (void)open:(id)sender {
    LMDatePicker *picker=[[[LMDatePicker alloc] init] autorelease];
    [picker openFrom:button day:LMParseCivilDay(accepted?@"9999-12-31":@"2027-01-31")
        target:self action:@selector(accept:)];
}
- (void)accept:(LMDatePicker *)sender {
    assert([window firstResponder]==button);
    NSCalendarDate *day=[sender civilDay];
    if (!accepted) assert([day isEqual:LMParseCivilDay(@"2027-02-28")]);
    else assert([day isEqual:LMParseCivilDay(@"9999-12-31")]);
    if (++accepted==2) [NSApp stop:self];
}
- (void)run {
    window=[[NSWindow alloc] initWithContentRect:NSMakeRect(0,0,520,440)
        styleMask:NSTitledWindowMask|NSResizableWindowMask backing:NSBackingStoreBuffered defer:NO];
    [window setTitle:@"Date picker probe"];
    button=[[NSButton alloc] initWithFrame:NSMakeRect(10,10,100,32)];
    [button setTitle:@"Date"]; [button setTarget:self]; [button setAction:@selector(open:)];
    [[window contentView] addSubview:button];
    [window makeKeyAndOrderFront:nil];
    [self open:nil];
    [NSApp run];
    assert(accepted==2);
}
@end
int main(void) {
    NSAutoreleasePool *pool=[NSAutoreleasePool new];
    [NSApplication sharedApplication];
    [[DateProbe new] run];
    [pool drain];
    return 0;
}
