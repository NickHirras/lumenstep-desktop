// SPDX-License-Identifier: GPL-2.0-or-later
#import <AppKit/AppKit.h>

// The outlets and actions are connected in Resources/MainMenu.gorm.
@interface ObservationController : NSObject
{
    IBOutlet NSTextField *speciesField;
    IBOutlet NSTextField *locationField;
    IBOutlet NSTextField *observerField;
    IBOutlet NSTextField *countField;
    IBOutlet NSTextField *statusLabel;
    IBOutlet NSPopUpButton *habitatMenu;
    IBOutlet NSTextView *notesView;
    IBOutlet NSButton *reviewBox;
}
- (IBAction)saveObservation:(id)sender;
- (IBAction)clearForm:(id)sender;
@end
