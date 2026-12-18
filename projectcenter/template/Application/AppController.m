// SPDX-License-Identifier: GPL-2.0-or-later
#import "AppController.h"
#import <LumenStep/LumenUtility.inc>
#import <LumenStep/LumenMenu.h>
#import <LumenStep/LumenForm.inc>

@implementation AppController

- (void)applicationDidFinishLaunching:(NSNotification *)note
{
    NSMenu *menu = LMUtilityMenu(@"PROJECTNAME", @"Reading", YES);
    NSRect frame = NSMakeRect(0, 0, LMLayoutSettingsWidth, LMLayoutDetailMin);
    window = [[LMUtilityWindow alloc] initWithContentRect:frame
        styleMask:NSTitledWindowMask | NSClosableWindowMask |
            NSMiniaturizableWindowMask | NSResizableWindowMask
        backing:NSBackingStoreBuffered defer:NO];
    [window setTitle:@"PROJECTNAME"];
    [window setContentMinSize:NSMakeSize(LMLayoutCompactMin, LMLayoutCompactMin)];
    LMForm *form = [[[LMForm alloc] initWithFrame:frame title:@"Reading time"
        action:@"Calculate" resultExample:@"About 999999 minutes" delegate:self] autorelease];
    NSTextField *words = [form addField:@"words" label:@"Word count" required:YES
        value:@"1800" help:@"Count the words in your article."
        remedy:@"Enter a whole number from 1 to 999999."];
    [form addField:@"speed" label:@"Words per minute" required:YES
        value:@"225" help:@"Use your usual reading speed."
        remedy:@"Enter a whole number from 1 to 999."];
    [[menu insertItemWithTitle:@"Calculate" action:@selector(submit:) keyEquivalent:@"r" atIndex:0]
        setTarget:form];
    [window setContentView:form];
    [window setInitialFirstResponder:words];
    [window center];
    [window makeKeyAndOrderFront:nil];
}

- (BOOL)form:(LMForm *)form acceptsValue:(NSString *)value forKey:(NSString *)key
{
    NSScanner *scanner = [NSScanner scannerWithString:value];
    NSInteger count;
    NSInteger limit = [key isEqual:@"words"] ? 999999 : 999;
    return [scanner scanInteger:&count] && [scanner isAtEnd] && count > 0 && count <= limit;
}

- (void)submitForm:(LMForm *)form
{
    NSInteger words = [[form stringForKey:@"words"] integerValue];
    NSInteger speed = [[form stringForKey:@"speed"] integerValue];
    NSInteger minutes = (words + speed - 1) / speed;
    [form showResult:minutes == 1 ? @"About 1 minute" :
        [NSString stringWithFormat:@"About %ld minutes", (long)minutes]];
}


@end
