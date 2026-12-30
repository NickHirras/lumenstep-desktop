// SPDX-License-Identifier: GPL-2.0-or-later
#import "LTWorkspace.h"
#import "../kit/LumenChoice.h"
#include <errno.h>
#include <signal.h>
#include <sys/stat.h>
#include <unistd.h>

@implementation LTWorkspace

- (id)initWithDelegate:(id)owner {
    if (!(self = [super init])) return nil;
    delegate = owner;
    const char *env = getenv("XDG_RUNTIME_DIR");
    NSString *runtime = env ? [NSString stringWithUTF8String:env] : nil;
    if ([runtime isAbsolutePath]) {
        NSString *dir = [runtime stringByAppendingPathComponent:@"lumen-terminal"];
        mkdir([dir fileSystemRepresentation], 0700);
        struct stat st;
        if (!lstat([dir fileSystemRepresentation], &st) && S_ISDIR(st.st_mode) &&
            st.st_uid == getuid() && !(st.st_mode & 077)) {
            recoveryFile = [[dir stringByAppendingPathComponent:
                [NSString stringWithFormat:@"%d.plist", getpid()]] copy];
            parkedFile = [[dir stringByAppendingPathComponent:
                [NSString stringWithFormat:@"parked-%d.plist", getpid()]] copy];
        }
    }
    return self;
}

- (void)dealloc {
    [panel release];
    [lastSnapshot release];
    [parkedFile release];
    [recoveryFile release];
    [super dealloc];
}

- (void)discard {
    if (recoveryFile) [[NSFileManager defaultManager] removeItemAtPath:recoveryFile error:NULL];
    if (!parked && parkedFile) [[NSFileManager defaultManager] removeItemAtPath:parkedFile error:NULL];
    [lastSnapshot release];
    lastSnapshot = nil;
}

- (BOOL)park:(NSArray *)layouts {
    if (!parkedFile || ![layouts count]) return NO;
    NSData *data = [NSPropertyListSerialization dataWithPropertyList:layouts
        format:NSPropertyListXMLFormat_v1_0 options:0 error:NULL];
    if (![data writeToFile:parkedFile atomically:YES]) return NO;
    chmod([parkedFile fileSystemRepresentation], 0600);
    parked = YES;
    if (recoveryFile) [[NSFileManager defaultManager] removeItemAtPath:recoveryFile error:NULL];
    [lastSnapshot release];
    lastSnapshot = nil;
    return YES;
}

- (BOOL)checkpoint:(NSArray *)layouts {
    if (!recoveryFile) return NO;
    if (![layouts count]) { [self discard]; return YES; }
    if (parked) {
        parked = NO;
        if (parkedFile) [[NSFileManager defaultManager] removeItemAtPath:parkedFile error:NULL];
    }
    if ([layouts isEqual:lastSnapshot] && [[NSFileManager defaultManager] fileExistsAtPath:recoveryFile]) return YES;
    // The shell reads this private checkpoint only on an opted-in logout.
    NSData *data = [NSPropertyListSerialization dataWithPropertyList:layouts
        format:NSPropertyListXMLFormat_v1_0 options:0 error:NULL];
    if ([data writeToFile:recoveryFile atomically:YES]) {
        chmod([recoveryFile fileSystemRepresentation], 0600);
        [lastSnapshot release];
        lastSnapshot = [layouts copy];
        return YES;
    }
    return NO;
}

- (NSArray *)recoverableWindows:(NSArray *)sessions {
    if (!recoveryFile) return nil;
    // A login layout may mix surviving local sessions with fresh shells.
    // Claim it before launching any children and never reconnect remote hosts.
    const char *token = getenv("LUMEN_TERMINAL_LAYOUT");
    NSString *login = token ? [NSString stringWithUTF8String:token] : nil;
    unsetenv("LUMEN_TERMINAL_LAYOUT");
    if (!sessions && !login) return nil;
    NSMutableSet *available = [NSMutableSet set];
    for (NSDictionary *info in sessions)
        if (![[info objectForKey:@"attached"] boolValue]) [available addObject:[info objectForKey:@"id"]];
    NSFileManager *fm = [NSFileManager defaultManager];
    NSString *dir = [recoveryFile stringByDeletingLastPathComponent];
    NSMutableArray *restore = [NSMutableArray array];
    BOOL resume = [login hasPrefix:@"login-"] && [login isEqual:[login lastPathComponent]];
    if (resume) {
        for (NSString *stale in [fm contentsOfDirectoryAtPath:dir error:NULL]) {
            if ([stale hasPrefix:@"parked-"] && [[stale pathExtension] isEqual:@"plist"])
                [fm removeItemAtPath:[dir stringByAppendingPathComponent:stale] error:NULL];
        }
    }
    NSArray *files = resume ? [NSArray arrayWithObject:login]
                            : [[fm contentsOfDirectoryAtPath:dir error:NULL]
                                  sortedArrayUsingSelector:@selector(compare:)];
    for (NSString *file in files) {
        if (!resume) {
            if (![[file pathExtension] isEqual:@"plist"]) continue;
            if (![file hasPrefix:@"parked-"]) {
                int pid = [file intValue];
                if (pid <= 0 || !kill(pid, 0) || errno != ESRCH) continue;
            }
        }
        NSString *path = [dir stringByAppendingPathComponent:file];
        NSString *claim = [path stringByAppendingFormat:@".%d", getpid()];
        if (![fm moveItemAtPath:path toPath:claim error:NULL]) continue;
        for (NSDictionary *window in [NSArray arrayWithContentsOfFile:claim]) {
            NSMutableArray *tabs = [NSMutableArray array];
            for (NSDictionary *tab in [window objectForKey:@"tabs"]) {
                NSMutableArray *panes = [NSMutableArray array];
                for (NSDictionary *pane in [tab objectForKey:@"panes"]) {
                    NSString *sid = [pane objectForKey:@"id"];
                    if ([sid length] && ![[pane objectForKey:@"host"] length] && [available containsObject:sid]) {
                        [panes addObject:pane];
                        [available removeObject:sid];
                    } else if (resume) {
                        NSString *cwd = [pane objectForKey:@"cwd"];
                        BOOL directory = NO;
                        if (![cwd isAbsolutePath] || ![fm fileExistsAtPath:cwd isDirectory:&directory] || !directory)
                            cwd = NSHomeDirectory();
                        [panes addObject:[NSDictionary dictionaryWithObject:cwd forKey:@"cwd"]];
                    }
                }
                if (![panes count]) continue;
                NSMutableDictionary *saved = [[tab mutableCopy] autorelease];
                [saved setObject:panes forKey:@"panes"];
                [tabs addObject:saved];
            }
            if (![tabs count]) continue;
            NSMutableDictionary *saved = [[window mutableCopy] autorelease];
            [saved setObject:tabs forKey:@"tabs"];
            [restore addObject:saved];
        }
        [fm removeItemAtPath:claim error:NULL];
    }
    return restore;
}

- (NSDictionary *)saved {
    return [[NSUserDefaults standardUserDefaults] dictionaryForKey:@"LTWorkspaces"] ?: [NSDictionary dictionary];
}

- (void)cancel:(id)sender { [panel orderOut:nil]; }

- (void)apply:(id)sender {
    NSString *name = nameField ? [[nameField stringValue] stringByTrimmingCharactersInSet:
        [NSCharacterSet whitespaceAndNewlineCharacterSet]] : [picker titleOfSelectedItem];
    if (![name length]) { NSBeep(); return; }
    NSMutableDictionary *store = [[[self saved] mutableCopy] autorelease];
    if (nameField || [sender tag] == 1) {
        if ([store objectForKey:name] && NSRunAlertPanel(@"Terminal Workspaces",
                nameField ? @"Replace “%@” with the current layout?" : @"Remove the saved layout “%@”?",
                @"Cancel", nameField ? @"Replace" : @"Remove", nil, name) != NSAlertAlternateReturn) return;
        if (nameField) {
            // Saved layouts only need local folders. Strip session IDs and
            // SSH destinations before writing anything to user defaults.
            NSArray *layouts = [delegate windowLayouts];
            for (NSDictionary *layout in layouts) {
                for (NSDictionary *tab in [layout objectForKey:@"tabs"]) {
                    NSMutableArray *panes = [tab objectForKey:@"panes"];
                    for (NSUInteger i = 0; i < [panes count]; i++) {
                        NSString *cwd = [[panes objectAtIndex:i] objectForKey:@"cwd"];
                        [panes replaceObjectAtIndex:i withObject:[NSDictionary dictionaryWithObject:cwd forKey:@"cwd"]];
                    }
                }
            }
            [store setObject:layouts forKey:name];
        }
        else [store removeObjectForKey:name];
        [[NSUserDefaults standardUserDefaults] setObject:store forKey:@"LTWorkspaces"];
        [[NSUserDefaults standardUserDefaults] synchronize];
        [panel orderOut:nil];
    } else {
        [panel orderOut:nil];
        [delegate restoreLayouts:[store objectForKey:name] reconnect:NO];
    }
}

- (void)showSaving:(BOOL)saving {
    [panel orderOut:nil];
    [panel release];
    nameField = nil;
    picker = nil;
    // The menu of the picker opens inside the window: leave room for its rows under it.
    CGFloat room = saving ? 0 : 31 * (MAX(1, MIN(6, (NSInteger)[[self saved] count])) - 1);
    panel = [[NSPanel alloc] initWithContentRect:NSMakeRect(0,0,462,164+room)
        styleMask:NSTitledWindowMask | NSClosableWindowMask backing:NSBackingStoreBuffered defer:NO];
    [panel setReleasedWhenClosed:NO];
    [panel setTitle:saving ? @"Save Workspace" : @"Open Workspace"];
    LMPalette p = LMPaletteCurrent();
    [panel setBackgroundColor:LMRawColor(p.windowBg)];
    NSView *content = [panel contentView];
    NSTextField *label = [[[NSTextField alloc] initWithFrame:NSMakeRect(18,104+room,426,46)] autorelease];
    [label setEditable:NO]; [label setSelectable:NO]; [label setBordered:NO]; [label setDrawsBackground:NO];
    [label setFont:LMFont(LMTypeLabelSize, NO)];
    [label setTextColor:LMRawColor(p.ink)];
    [label setStringValue:saving ? @"Save the current windows, tabs, panes and local folders. Opening a workspace does not start the programs again." :
        @"Open a saved layout in new windows. Its programs are not started again, and panes from another computer open on this one."];
    [content addSubview:label];
    NSRect field = NSMakeRect(18,65+room,426,30);
    if (saving) {
        nameField = [[[NSTextField alloc] initWithFrame:field] autorelease];
        [nameField setFont:LMFont(LMTypeLabelSize, NO)];
        [nameField setTextColor:LMRawColor(p.ink)];
        [nameField setBackgroundColor:LMRawColor(p.canvas)];
        [nameField setStringValue:@"My workspace"];
        [nameField setTarget:self]; [nameField setAction:@selector(apply:)];
        [content addSubview:nameField];
    } else {
        picker = [[[LMChoice alloc] initWithFrame:field pullsDown:NO] autorelease];
        [picker addItemsWithTitles:[[[self saved] allKeys] sortedArrayUsingSelector:@selector(compare:)]];
        if (![picker numberOfItems]) { [picker addItemWithTitle:@"No saved workspaces"]; [picker setEnabled:NO]; }
        [content addSubview:picker];
    }
    for (int i = saving ? 1 : 0; i < 3; i++) {
        NSButton *button = [[[NSButton alloc] initWithFrame:NSMakeRect(i ? 126+i*108 : 16,14,104,34)] autorelease];
        [button setTitle:i == 0 ? @"Remove…" : i == 1 ? @"Cancel" : saving ? @"Save" : @"Open"];
        [button setTag:i == 0 ? 1 : 0];
        [button setTarget:self]; [button setAction:i == 1 ? @selector(cancel:) : @selector(apply:)];
        if (i != 1 && !saving && ![picker isEnabled]) [button setEnabled:NO];
        if (i == 1) [button setKeyEquivalent:@"\033"];
        if (i == 2) [button setKeyEquivalent:@"\r"];
        [content addSubview:button];
    }
    [panel center];
    [panel makeKeyAndOrderFront:nil];
    if (saving) [nameField selectText:nil];
    else [panel makeFirstResponder:picker];
}
@end
