// SPDX-License-Identifier: GPL-2.0-or-later
#import <AppKit/AppKit.h>

// Automatic recovery lives only in the login runtime directory. Named layouts
// are an explicit save and never contain terminal output or shell commands.
@interface LTWorkspace : NSObject {
    NSString *recoveryFile;
    NSArray *lastSnapshot;
    id delegate;
    NSPanel *panel;
    NSTextField *nameField;
    NSPopUpButton *picker;
}
- (id)initWithDelegate:(id)owner;
- (NSArray *)recoverableWindows:(NSArray *)sessions;
- (void)checkpoint:(NSArray *)layouts;
- (void)discard;
- (void)showSaving:(BOOL)saving;
@end

@interface NSObject (LTWorkspaceDelegate)
- (NSArray *)windowLayouts;
- (void)restoreLayouts:(NSArray *)layouts reconnect:(BOOL)reconnect;
@end
