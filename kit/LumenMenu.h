// SPDX-License-Identifier: LGPL-2.1-or-later
#pragma once
#import <AppKit/AppKit.h>

static inline NSMenu *LMSubmenu(NSMenu *parent, NSString *title) {
    NSMenu *child = [[[NSMenu alloc] initWithTitle:title] autorelease];
    [parent setSubmenu:child forItem:[parent addItemWithTitle:title action:NULL keyEquivalent:@""]];
    return child;
}

// Install once in a code-built utility. Add the app's validated target/actions
// to the returned menu. AppKit routes the standard commands to the key window.
static inline NSMenu *LMUtilityMenu(NSString *name, NSString *domain, BOOL editable) {
    NSMenu *menu = [[[NSMenu alloc] initWithTitle:name] autorelease];
    NSMenu *app = LMSubmenu(menu, name);
    [[app addItemWithTitle:NSLocalizedString(@"Quit", nil) action:@selector(terminate:) keyEquivalent:@"q"]
        setTarget:NSApp];
    NSMenu *edit = LMSubmenu(menu, NSLocalizedString(@"Edit", nil));
    if (editable) {
        [edit addItemWithTitle:NSLocalizedString(@"Undo", nil) action:@selector(undo:) keyEquivalent:@"z"];
        [edit addItemWithTitle:NSLocalizedString(@"Redo", nil) action:@selector(redo:) keyEquivalent:@"Z"];
        [edit addItem:[NSMenuItem separatorItem]];
        [edit addItemWithTitle:NSLocalizedString(@"Cut", nil) action:@selector(cut:) keyEquivalent:@"x"];
    }
    [edit addItemWithTitle:NSLocalizedString(@"Copy", nil) action:@selector(copy:) keyEquivalent:@"c"];
    if (editable)
        [edit addItemWithTitle:NSLocalizedString(@"Paste", nil) action:@selector(paste:) keyEquivalent:@"v"];
    [edit addItemWithTitle:NSLocalizedString(@"Select All", nil) action:@selector(selectAll:) keyEquivalent:@"a"];
    NSMenu *task = LMSubmenu(menu, domain);
    NSMenu *windows = LMSubmenu(menu, NSLocalizedString(@"Window", nil));
    [windows addItemWithTitle:NSLocalizedString(@"Minimize", nil) action:@selector(performMiniaturize:) keyEquivalent:@"m"];
    [windows addItemWithTitle:NSLocalizedString(@"Close Window", nil) action:@selector(performClose:) keyEquivalent:@"w"];
    [NSApp setMainMenu:menu];
    [NSApp setWindowsMenu:windows];
    return task;
}
