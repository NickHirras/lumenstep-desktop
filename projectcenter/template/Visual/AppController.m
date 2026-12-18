// SPDX-License-Identifier: GPL-2.0-or-later
#import "AppController.h"
#import <LumenStep/LumenUtility.inc>
#import <LumenStep/LumenField.inc>

@implementation AppController
- (IBAction)greet:(id)sender
{
    NSString *name = [[(LMLabeledField *)nameField currentValue] stringByTrimmingCharactersInSet:
        [NSCharacterSet whitespaceAndNewlineCharacterSet]];
    [message setStringValue:[name length] ?
        [NSString stringWithFormat:@"Hello, %@!", name] : @"Hello!"];
}
@end
