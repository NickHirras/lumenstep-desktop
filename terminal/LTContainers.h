// SPDX-License-Identifier: LGPL-2.1-or-later
// The Podman containers of this account: what they are called, a shell in one, and New Tab in Container.
#pragma once
#import <AppKit/AppKit.h>

// Podman's id: exactly 64 lowercase hexadecimal digits. Nothing else is ever given to a command.
BOOL LTIsContainerID(NSString *text);
// The name as a person sees it, on one line and of a sensible length, or the start of the id without one.
NSString *LTContainerDisplayName(NSString *name, NSString *container);
// The program and its arguments for a shell in there. It says why when there is none. Nil for what is no id.
NSArray *LTContainerShellCommand(NSString *container);
// What Podman lists, as dictionaries with "id" and "name", in order of name.
NSArray *LTContainersInList(NSString *list);

// The menu item New Tab in Container with the running containers under it. Podman is asked on a thread, and only
// when someone looks at a menu. Its rows send `action`, with one of the dictionaries above as represented object.
@interface LTContainers : NSObject {
    id target; // unretained
    SEL action;
    NSMenu *home, *menuBar;    // the menu that lasts, and the one it is in
    NSInteger place;           // where in it the item goes
    NSMenu *lasting, *passing; // the rows in that menu, and in the last context menu
    NSArray *containers;
    NSString *problem;
    NSTimeInterval answered;
    NSTimeInterval everything; // when the whole menu bar was last brought up to date
    BOOL asking;
}
- (id)initWithTarget:(id)aTarget action:(SEL)anAction;
// The item comes and goes with Podman.
- (void)keepItemIn:(NSMenu *)menu atIndex:(NSInteger)index;
- (void)addItemToContextMenu:(NSMenu *)menu;
@end
