// SPDX-License-Identifier: GPL-2.0-or-later
#import "LTWindow.h"
#import <GNUstepGUI/GSTheme.h>
#include <stdlib.h>

@interface LTAppDelegate : NSObject {
    NSMutableArray *windows;
    GSTheme *lumenTheme;
    NSMenu *tabsMenu;
    BOOL awaitingQuitConfirm;
}
- (void)newWindow:(id)sender;
- (void)rebuildTabsMenu;
@end

@implementation LTAppDelegate

- (id)init {
    self = [super init];
    if (!self) return nil;
    windows = [[NSMutableArray alloc] init];
    return self;
}

- (void)dealloc {
    [windows release];
    [lumenTheme release];
    [tabsMenu release];
    [super dealloc];
}

- (void)loadLumenTheme {
    NSFileManager *fm = [NSFileManager defaultManager];
    NSString *bundleParent = [[[NSBundle mainBundle] bundlePath] stringByDeletingLastPathComponent];
    NSString *grandParent = [bundleParent stringByDeletingLastPathComponent];
    NSArray *candidates = [NSArray arrayWithObjects:
        [[NSUserDefaults standardUserDefaults] stringForKey:@"GSTheme"] ?: @"",
        @"/work/build/Lumen.theme",
        @"/theme/Lumen.theme",
        [bundleParent stringByAppendingPathComponent:@"Lumen.theme"],
        [grandParent stringByAppendingPathComponent:@"Lumen.theme"],
        nil];

    for (NSString *path in candidates) {
        if (![path length] || ![fm fileExistsAtPath:path]) continue;
        GSTheme *t = [GSTheme loadThemeNamed:path];
        if (t && [NSStringFromClass([t class]) isEqual:@"LumenTheme"]) {
            lumenTheme = [t retain];
            [[NSUserDefaults standardUserDefaults] registerDefaults:
                [NSDictionary dictionaryWithObject:path forKey:@"GSTheme"]];
            [GSTheme setTheme:lumenTheme];
            break;
        }
    }
}

- (NSMenuItem *)addItemTo:(NSMenu *)menu
                    title:(NSString *)title
                   action:(SEL)action
                   target:(id)target
            keyEquivalent:(NSString *)key
            modifierMask:(NSUInteger)mask {
    NSMenuItem *item = [menu addItemWithTitle:title action:action keyEquivalent:key ?: @""];
    if (target) [item setTarget:target];
    if ([key length] > 0) [item setKeyEquivalentModifierMask:mask];
    return item;
}

- (void)installMainMenu {
    NSMenu *mainMenu = [[[NSMenu alloc] initWithTitle:@"Terminal"] autorelease];
    NSUInteger ctrlShift = NSCommandKeyMask | NSShiftKeyMask;

    // Terminal menu
    NSMenu *appMenu = [[[NSMenu alloc] initWithTitle:@"Terminal"] autorelease];
    [[mainMenu addItemWithTitle:@"Terminal" action:NULL keyEquivalent:@""] setSubmenu:appMenu];
    [self addItemTo:appMenu title:@"New Tab" action:@selector(newTab:) target:self
      keyEquivalent:@"T" modifierMask:ctrlShift];
    [self addItemTo:appMenu title:@"New Window" action:@selector(newWindow:) target:self
      keyEquivalent:@"N" modifierMask:ctrlShift];
    [appMenu addItem:[NSMenuItem separatorItem]];
    [self addItemTo:appMenu title:@"Close Tab" action:@selector(closeActiveTab:) target:self
      keyEquivalent:@"W" modifierMask:ctrlShift];
    [self addItemTo:appMenu title:@"Close Window" action:@selector(closeActiveWindow:) target:self
      keyEquivalent:@"" modifierMask:0];
    [appMenu addItem:[NSMenuItem separatorItem]];
    [self addItemTo:appMenu title:@"Quit Terminal" action:@selector(terminate:) target:NSApp
      keyEquivalent:@"Q" modifierMask:ctrlShift];

    // Edit menu
    NSMenu *editMenu = [[[NSMenu alloc] initWithTitle:@"Edit"] autorelease];
    [[mainMenu addItemWithTitle:@"Edit" action:NULL keyEquivalent:@""] setSubmenu:editMenu];
    [self addItemTo:editMenu title:@"Copy" action:@selector(copyFromActiveTerminal:) target:self
      keyEquivalent:@"C" modifierMask:ctrlShift];
    [self addItemTo:editMenu title:@"Paste" action:@selector(pasteToActiveTerminal:) target:self
      keyEquivalent:@"V" modifierMask:ctrlShift];
    [editMenu addItem:[NSMenuItem separatorItem]];
    [self addItemTo:editMenu title:@"Find…" action:@selector(toggleFindBar:) target:self
      keyEquivalent:@"F" modifierMask:ctrlShift];
    [self addItemTo:editMenu title:@"Find Next" action:@selector(findNext:) target:self
      keyEquivalent:@"" modifierMask:0];
    [self addItemTo:editMenu title:@"Find Previous" action:@selector(findPrevious:) target:self
      keyEquivalent:@"G" modifierMask:ctrlShift];
    [editMenu addItem:[NSMenuItem separatorItem]];
    [self addItemTo:editMenu title:@"Clear Scrollback" action:@selector(clearScrollback:) target:self
      keyEquivalent:@"K" modifierMask:ctrlShift];

    // View menu
    NSMenu *viewMenu = [[[NSMenu alloc] initWithTitle:@"View"] autorelease];
    [[mainMenu addItemWithTitle:@"View" action:NULL keyEquivalent:@""] setSubmenu:viewMenu];
    [self addItemTo:viewMenu title:@"Zoom In" action:@selector(zoomIn:) target:self
      keyEquivalent:@"+" modifierMask:NSCommandKeyMask];
    [self addItemTo:viewMenu title:@"Zoom Out" action:@selector(zoomOut:) target:self
      keyEquivalent:@"-" modifierMask:NSCommandKeyMask];
    [self addItemTo:viewMenu title:@"Reset Zoom" action:@selector(zoomReset:) target:self
      keyEquivalent:@"0" modifierMask:NSCommandKeyMask];

    // Tabs menu (dynamically synced with active window)
    tabsMenu = [[NSMenu alloc] initWithTitle:@"Tabs"];
    [[mainMenu addItemWithTitle:@"Tabs" action:NULL keyEquivalent:@""] setSubmenu:tabsMenu];
    [self rebuildTabsMenu];

    [NSApp setMainMenu:mainMenu];
}

- (LTWindowController *)activeController {
    NSWindow *kw = [NSApp keyWindow] ?: [NSApp mainWindow];
    for (LTWindowController *ctrl in windows) {
        if ([ctrl window] == kw) return ctrl;
    }
    return [windows count] > 0 ? [windows objectAtIndex:0] : nil;
}

- (void)rebuildTabsMenu {
    if (!tabsMenu) return;
    while ([tabsMenu numberOfItems] > 0) {
        [tabsMenu removeItemAtIndex:0];
    }
    [self addItemTo:tabsMenu title:@"Previous Tab" action:@selector(selectPreviousTab:) target:self
      keyEquivalent:@"" modifierMask:0];
    [self addItemTo:tabsMenu title:@"Next Tab" action:@selector(selectNextTab:) target:self
      keyEquivalent:@"" modifierMask:0];

    LTWindowController *ctrl = [self activeController];
    NSArray *tabs = [ctrl tabs];
    if ([tabs count] > 0) {
        [tabsMenu addItem:[NSMenuItem separatorItem]];
        NSInteger active = [ctrl activeIndex];
        for (NSUInteger i = 0; i < [tabs count]; i++) {
            LTTerminalTab *tab = [tabs objectAtIndex:i];
            NSString *label = [NSString stringWithFormat:@"%lu. %@",
                (unsigned long)(i + 1), [tab title]];
            NSMenuItem *item = [tabsMenu addItemWithTitle:label
                                                   action:@selector(menuSelectTab:)
                                            keyEquivalent:@""];
            [item setTarget:self];
            [item setTag:(NSInteger)i];
            [item setState:((NSInteger)i == active) ? NSOnState : NSOffState];
        }
    }
}

// ============================================================================
// Application Actions
// ============================================================================

- (void)newWindow:(id)sender {
    LTWindowController *ctrl = [[[LTWindowController alloc] initWithDelegate:self] autorelease];
    [windows addObject:ctrl];
    [ctrl showWindow];
    [self rebuildTabsMenu];
}

- (void)newTab:(id)sender {
    LTWindowController *ctrl = [self activeController];
    if (!ctrl) [self newWindow:sender];
    else [ctrl newTab:sender];
}

- (void)closeActiveTab:(id)sender {
    [[self activeController] closeActiveTab:sender];
}

- (void)closeActiveWindow:(id)sender {
    LTWindowController *ctrl = [self activeController];
    if (ctrl) [[ctrl window] performClose:sender];
}

- (void)copyFromActiveTerminal:(id)sender {
    [[self activeController] copyFromActiveTerminal:sender];
}

- (void)pasteToActiveTerminal:(id)sender {
    [[self activeController] pasteToActiveTerminal:sender];
}

- (void)toggleFindBar:(id)sender {
    [[self activeController] toggleFindBar:sender];
}

- (void)findNext:(id)sender {
    [[self activeController] findNext:sender];
}

- (void)findPrevious:(id)sender {
    [[self activeController] findPrevious:sender];
}

- (void)clearScrollback:(id)sender {
    [[self activeController] clearScrollback:sender];
}

- (void)zoomIn:(id)sender {
    [[self activeController] zoomIn:sender];
}

- (void)zoomOut:(id)sender {
    [[self activeController] zoomOut:sender];
}

- (void)zoomReset:(id)sender {
    [[self activeController] zoomReset:sender];
}

- (void)selectPreviousTab:(id)sender {
    [[self activeController] selectPreviousTab:sender];
}

- (void)selectNextTab:(id)sender {
    [[self activeController] selectNextTab:sender];
}

- (void)menuSelectTab:(NSMenuItem *)sender {
    [[self activeController] selectTabAtIndex:[sender tag]];
}

// ============================================================================
// LTWindowControllerDelegate
// ============================================================================

- (void)terminalWindowDidChangeTabs:(LTWindowController *)controller {
    [self rebuildTabsMenu];
}

- (void)terminalWindowWillClose:(LTWindowController *)controller {
    [[controller retain] autorelease];
    [windows removeObject:controller];
    [self rebuildTabsMenu];
}

- (void)terminalWindowDidConfirmQuit:(BOOL)shouldQuit {
    if (!awaitingQuitConfirm) return;
    awaitingQuitConfirm = NO;
    if (shouldQuit) {
        for (LTWindowController *ctrl in windows) {
            [ctrl stopAllSessions];
        }
    }
    [NSApp replyToApplicationShouldTerminate:shouldQuit];
}

// ============================================================================
// NSApplicationDelegate
// ============================================================================

- (void)applicationDidFinishLaunching:(NSNotification *)note {
    [self loadLumenTheme];
    if (getenv("LUMEN_DESKTOP") || getenv("LUMEN_TERMINAL_MENU")) {
        [self installMainMenu];
    }
    [self newWindow:nil];
}

- (BOOL)applicationShouldTerminateAfterLastWindowClosed:(id)app {
    return YES;
}

- (NSApplicationTerminateReply)applicationShouldTerminate:(NSApplication *)sender {
    NSUInteger running = 0;
    for (LTWindowController *ctrl in windows) {
        running += [ctrl runningSessionCount];
    }
    if (running == 0) {
        for (LTWindowController *ctrl in windows) {
            [ctrl stopAllSessions];
        }
        return NSTerminateNow;
    }
    if (awaitingQuitConfirm) {
        return NSTerminateLater;
    }
    LTWindowController *ctrl = [self activeController];
    if (!ctrl) {
        return NSTerminateNow;
    }
    awaitingQuitConfirm = YES;
    [ctrl presentQuitConfirmationWithRunningCount:running];
    return NSTerminateLater;
}

@end

int main(int argc, const char *argv[]) {
    NSAutoreleasePool *pool = [[NSAutoreleasePool alloc] init];
    [[NSUserDefaults standardUserDefaults] registerDefaults:
        [NSDictionary dictionaryWithObject:@"YES" forKey:@"GSSuppressAppIcon"]];
    if (getenv("LUMEN_HOST_TERMINAL"))
        [[NSProcessInfo processInfo] setProcessName:@"LumenHostTerminal"];
    [NSApplication sharedApplication];
    LTAppDelegate *delegate = [[LTAppDelegate alloc] init];
    [NSApp setDelegate:delegate];
    [NSApp run];
    [delegate release];
    [pool drain];
    return 0;
}
