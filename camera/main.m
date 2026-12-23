// SPDX-License-Identifier: GPL-2.0-or-later
#import "LCViews.h"
#import <GNUstepGUI/GSTheme.h>
#include <stdlib.h>

@interface LCAppDelegate : NSObject {
    LCCameraController *controller;
    GSTheme *lumenTheme;
}
@end

@implementation LCAppDelegate

- (void)dealloc {
    [controller release];
    [lumenTheme release];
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
        if (t && [NSStringFromClass([t class]) isEqualToString:@"LumenTheme"]) {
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
    NSMenu *mainMenu = [[[NSMenu alloc] initWithTitle:@"Camera"] autorelease];

    // Camera menu
    NSMenu *appMenu = [[[NSMenu alloc] initWithTitle:@"Camera"] autorelease];
    [[mainMenu addItemWithTitle:@"Camera" action:NULL keyEquivalent:@""] setSubmenu:appMenu];
    [self addItemTo:appMenu title:@"Open Folder / SD Card…" action:@selector(openFolderPanel:) target:controller
      keyEquivalent:@"o" modifierMask:NSCommandKeyMask];
    [self addItemTo:appMenu title:@"Choose Import Destination…" action:@selector(chooseDestinationPanel:) target:controller
      keyEquivalent:@"d" modifierMask:NSCommandKeyMask];
    [self addItemTo:appMenu title:@"Rescan Sources" action:@selector(rescanSources:) target:controller
      keyEquivalent:@"r" modifierMask:NSCommandKeyMask];
    [appMenu addItem:[NSMenuItem separatorItem]];
    [self addItemTo:appMenu title:@"Quit Camera" action:@selector(terminate:) target:NSApp
      keyEquivalent:@"q" modifierMask:NSCommandKeyMask];

    // Import menu (strictly non-destructive)
    NSMenu *impMenu = [[[NSMenu alloc] initWithTitle:@"Import"] autorelease];
    [[mainMenu addItemWithTitle:@"Import" action:NULL keyEquivalent:@""] setSubmenu:impMenu];
    [self addItemTo:impMenu title:@"Import Selected Photos" action:@selector(importSelected:) target:controller
      keyEquivalent:@"i" modifierMask:NSCommandKeyMask];
    [self addItemTo:impMenu title:@"Import All New Photos" action:@selector(importAllNew:) target:controller
      keyEquivalent:@"" modifierMask:0];
    [impMenu addItem:[NSMenuItem separatorItem]];
    [self addItemTo:impMenu title:@"Select All" action:@selector(selectAllVisible:) target:controller
      keyEquivalent:@"a" modifierMask:NSCommandKeyMask];
    [self addItemTo:impMenu title:@"Select New Only" action:@selector(selectNewOnly:) target:controller
      keyEquivalent:@"" modifierMask:0];
    [self addItemTo:impMenu title:@"Clear Selection" action:@selector(clearSelection:) target:controller
      keyEquivalent:@"" modifierMask:0];
    [impMenu addItem:[NSMenuItem separatorItem]];
    [self addItemTo:impMenu title:@"View Imported Library" action:@selector(selectImportedLibrary:) target:controller
      keyEquivalent:@"l" modifierMask:NSCommandKeyMask];

    // View menu
    NSMenu *viewMenu = [[[NSMenu alloc] initWithTitle:@"View"] autorelease];
    [[mainMenu addItemWithTitle:@"View" action:NULL keyEquivalent:@""] setSubmenu:viewMenu];
    [self addItemTo:viewMenu title:@"Thumbnail Grid" action:@selector(menuGridView:) target:self
      keyEquivalent:@"1" modifierMask:NSCommandKeyMask];
    [self addItemTo:viewMenu title:@"Loupe Preview" action:@selector(menuLoupeView:) target:self
      keyEquivalent:@"2" modifierMask:NSCommandKeyMask];
    [self addItemTo:viewMenu title:@"Toggle Photo Inspector" action:@selector(toggleInspector:) target:controller
      keyEquivalent:@"3" modifierMask:NSCommandKeyMask];
    [viewMenu addItem:[NSMenuItem separatorItem]];
    [self addItemTo:viewMenu title:@"Extract Text & Codes" action:@selector(extractText:) target:controller
      keyEquivalent:@"T" modifierMask:NSCommandKeyMask|NSShiftKeyMask];
    [self addItemTo:viewMenu title:@"Ask Assistant…" action:@selector(askAssistant:) target:controller
      keyEquivalent:@"A" modifierMask:NSCommandKeyMask|NSShiftKeyMask];
    [viewMenu addItem:[NSMenuItem separatorItem]];
    [self addItemTo:viewMenu title:@"Previous Photo" action:@selector(previousPhoto:) target:controller
      keyEquivalent:@"[" modifierMask:NSCommandKeyMask];
    [self addItemTo:viewMenu title:@"Next Photo" action:@selector(nextPhoto:) target:controller
      keyEquivalent:@"]" modifierMask:NSCommandKeyMask];

    // Capture menu (opt-in webcam only)
    NSMenu *capMenu = [[[NSMenu alloc] initWithTitle:@"Capture"] autorelease];
    [[mainMenu addItemWithTitle:@"Capture" action:NULL keyEquivalent:@""] setSubmenu:capMenu];
    [self addItemTo:capMenu title:@"Webcam" action:@selector(selectWebcamView:) target:controller
      keyEquivalent:@"4" modifierMask:NSCommandKeyMask];
    [self addItemTo:capMenu title:@"Stop Webcam" action:@selector(deactivateWebcam:) target:controller
      keyEquivalent:@"" modifierMask:0];

    NSMenu *win = [[[NSMenu alloc] initWithTitle:@"Window"] autorelease];
    [[mainMenu addItemWithTitle:@"Window" action:NULL keyEquivalent:@""] setSubmenu:win];
    [self addItemTo:win title:@"Activity" action:@selector(showActivity:) target:controller keyEquivalent:@"5" modifierMask:NSCommandKeyMask];
    [self addItemTo:win title:@"Close" action:@selector(performClose:) target:nil keyEquivalent:@"w" modifierMask:NSCommandKeyMask];
    [self addItemTo:viewMenu title:@"Zoom In" action:@selector(zoomIn:) target:controller keyEquivalent:@"=" modifierMask:NSCommandKeyMask];
    [self addItemTo:viewMenu title:@"Zoom Out" action:@selector(zoomOut:) target:controller keyEquivalent:@"-" modifierMask:NSCommandKeyMask];
    [self addItemTo:viewMenu title:@"Actual Size" action:@selector(actual:) target:controller keyEquivalent:@"0" modifierMask:NSCommandKeyMask];
    [self addItemTo:viewMenu title:@"Fit" action:@selector(fit:) target:controller keyEquivalent:@"9" modifierMask:NSCommandKeyMask];
    [NSApp setMainMenu:mainMenu];
}

- (void)menuGridView:(id)sender  { [controller setViewMode:LCModeGrid]; }
- (void)menuLoupeView:(id)sender { [controller setViewMode:LCModeLoupe]; }

- (BOOL)validateMenuItem:(NSMenuItem *)item {
    SEL action = [item action];
    if (sel_isEqual(action, @selector(menuGridView:))) {
        [item setState:[controller viewMode] == LCModeGrid ? NSOnState : NSOffState];
        return YES;
    }
    if (sel_isEqual(action, @selector(menuLoupeView:))) {
        [item setState:[controller viewMode] == LCModeLoupe ? NSOnState : NSOffState];
        return [controller focusedItem] != nil;
    }
    return YES;
}

- (void)applicationDidFinishLaunching:(NSNotification *)note {
    [self loadLumenTheme];
    controller = [[LCCameraController alloc] init];
    [self installMainMenu];
    [controller startApplication];
}

- (BOOL)application:(NSApplication *)app openFile:(NSString *)filename {
    return [controller application:app openFile:filename];
}

- (NSApplicationTerminateReply)applicationShouldTerminate:(NSApplication *)app {
    return [controller prepareQuit] ? NSTerminateNow : NSTerminateCancel;
}

- (void)applicationWillTerminate:(NSNotification *)note {
    [controller shutdown];
}

@end

int main(int argc, const char *argv[]) {
    NSAutoreleasePool *pool = [[NSAutoreleasePool alloc] init];
    [[NSUserDefaults standardUserDefaults] registerDefaults:
        [NSDictionary dictionaryWithObject:@"YES" forKey:@"GSSuppressAppIcon"]];
    [NSApplication sharedApplication];
    LCAppDelegate *delegate = [[LCAppDelegate alloc] init];
    [NSApp setDelegate:delegate];
    [NSApp run];
    [delegate release];
    [pool drain];
    return 0;
}
