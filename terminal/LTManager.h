// SPDX-License-Identifier: GPL-2.0-or-later
#pragma once
#import <AppKit/AppKit.h>

@interface LTManager : NSObject {
    id delegate;
    NSWindow *window;
    NSTextField *hostField, *nameField, *detail, *status;
    NSTextView *preview;
    NSTableView *table;
    NSButton *openButton, *endButton, *renameButton, *keepButton, *newButton;
    NSArray *sessions;
    NSString *host;
    NSOperationQueue *queries;
    NSUInteger generation;
}
- (id)initWithDelegate:(id)appDelegate;
- (void)show:(id)sender;
@end

@interface NSObject (LTManagerDelegate)
- (void)openSession:(NSString *)sid host:(NSString *)host directory:(NSString *)cwd;
- (void)session:(NSString *)sid host:(NSString *)host didRename:(NSString *)name;
@end
