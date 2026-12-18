// SPDX-License-Identifier: GPL-2.0-or-later
#import <AppKit/AppKit.h>
#import <LumenStep/LumenUtility.h>

@interface AppController : NSObject {
    IBOutlet NSTextField *nameField;
    IBOutlet NSTextField *message;
}
- (IBAction)greet:(id)sender;
@end
