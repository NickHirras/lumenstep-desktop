// SPDX-License-Identifier: GPL-2.0-or-later
#import "AppController.h"

@implementation AppController
- (IBAction)greet:(id)sender
{
    NSString *name = [[nameField stringValue] stringByTrimmingCharactersInSet:
        [NSCharacterSet whitespaceAndNewlineCharacterSet]];
    [message setStringValue:[name length] ?
        [NSString stringWithFormat:@"Hello, %@!", name] : @"Hello!"];
}
@end
