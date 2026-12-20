// SPDX-License-Identifier: GPL-2.0-or-later
#pragma once
#import <AppKit/AppKit.h>
#import "../kit/LumenBar.h"
#import "../kit/LumenProgress.h"
#import "../kit/LumenUtility.h"

@interface LTManager : NSObject {
    id delegate;
    LMUtilityWindow *window;
    NSView *surface;
    NSTextField *sshLabel, *nameLabel, *detail, *status;
    LMBarField *hostField, *nameField;
    LMLoadingIndicator *progressBar;
    NSScrollView *listScroll, *outputScroll;
    NSTextView *preview;
    NSTableView *table;
    LMBarButton *localButton, *connectButton, *refreshButton;
    LMBarButton *openButton, *endButton, *renameButton, *newButton;
    NSButton *keepButton;
    NSArray *sessions;
    NSString *host;
    NSString *pendingEndID;
    NSOperationQueue *queries;
    NSUInteger generation;
    BOOL loading;
    BOOL editingHost;
}
- (id)initWithDelegate:(id)appDelegate;
- (void)show:(id)sender;
- (NSWindow *)window;
- (BOOL)isLoading;
- (LMLoadingIndicator *)progressBar;
- (NSString *)statusText;
- (void)layoutControls;
- (void)applyLoadedSessions:(NSArray *)rows error:(NSString *)error;
@end

@interface NSObject (LTManagerDelegate)
- (void)openSession:(NSString *)sid host:(NSString *)host directory:(NSString *)cwd;
- (void)session:(NSString *)sid host:(NSString *)host didRename:(NSString *)name;
@end
