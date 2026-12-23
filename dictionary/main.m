// SPDX-License-Identifier: GPL-2.0-or-later
#import "LMDictViews.h"
#import <GNUstepGUI/GSTheme.h>
#include <stdlib.h>

@interface LMDictAppDelegate : NSObject {
    LMDictController *controller;
    GSTheme *lumenTheme;
}
@end

@implementation LMDictAppDelegate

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
    NSMenu *mainMenu = [[[NSMenu alloc] initWithTitle:@"Dictionary"] autorelease];

    // Dictionary menu
    NSMenu *appMenu = [[[NSMenu alloc] initWithTitle:@"Dictionary"] autorelease];
    [[mainMenu addItemWithTitle:@"Dictionary" action:NULL keyEquivalent:@""] setSubmenu:appMenu];
    [self addItemTo:appMenu title:@"About Dictionary" action:@selector(showAbout:) target:controller
      keyEquivalent:@"" modifierMask:0];
    [appMenu addItem:[NSMenuItem separatorItem]];
    [self addItemTo:appMenu title:@"Search Word…" action:@selector(focusSearch:) target:controller
      keyEquivalent:@"l" modifierMask:NSCommandKeyMask];
    [self addItemTo:appMenu title:@"Random Word" action:@selector(openRandomWord:) target:controller
      keyEquivalent:@"r" modifierMask:NSCommandKeyMask];
    [appMenu addItem:[NSMenuItem separatorItem]];
    [self addItemTo:appMenu title:@"Print Definition…" action:@selector(printDefinition:) target:controller
      keyEquivalent:@"p" modifierMask:NSCommandKeyMask];
    [appMenu addItem:[NSMenuItem separatorItem]];
    [self addItemTo:appMenu title:@"Close" action:@selector(performClose:) target:nil keyEquivalent:@"w" modifierMask:NSCommandKeyMask];
    [self addItemTo:appMenu title:@"Retry Save" action:@selector(retrySave:) target:controller
      keyEquivalent:@"s" modifierMask:NSCommandKeyMask];
    [self addItemTo:appMenu title:@"Quit Dictionary" action:@selector(terminate:) target:NSApp
      keyEquivalent:@"q" modifierMask:NSCommandKeyMask];

    // Edit menu
    NSMenu *editMenu = [[[NSMenu alloc] initWithTitle:@"Edit"] autorelease];
    [[mainMenu addItemWithTitle:@"Edit" action:NULL keyEquivalent:@""] setSubmenu:editMenu];
    [self addItemTo:editMenu title:@"Copy Definition" action:@selector(copyDefinition:) target:controller
      keyEquivalent:@"c" modifierMask:NSCommandKeyMask];
    [self addItemTo:editMenu title:@"Copy Headword" action:@selector(copyHeadword:) target:controller
      keyEquivalent:@"C" modifierMask:NSCommandKeyMask | NSShiftKeyMask];
    [editMenu addItem:[NSMenuItem separatorItem]];
    [self addItemTo:editMenu title:@"Find" action:@selector(focusSearch:) target:controller keyEquivalent:@"f" modifierMask:NSCommandKeyMask];
    [self addItemTo:editMenu title:@"Select All" action:@selector(selectAll:) target:nil
      keyEquivalent:@"a" modifierMask:NSCommandKeyMask];

    // Go menu
    NSMenu *goMenu = [[[NSMenu alloc] initWithTitle:@"Go"] autorelease];
    [[mainMenu addItemWithTitle:@"Go" action:NULL keyEquivalent:@""] setSubmenu:goMenu];
    [self addItemTo:goMenu title:@"Back" action:@selector(goBack:) target:controller
      keyEquivalent:@"[" modifierMask:NSCommandKeyMask];
    [self addItemTo:goMenu title:@"Forward" action:@selector(goForward:) target:controller
      keyEquivalent:@"]" modifierMask:NSCommandKeyMask];
    [goMenu addItem:[NSMenuItem separatorItem]];
    [self addItemTo:goMenu title:@"Save to Favorites" action:@selector(toggleFavoriteCurrent:) target:controller
      keyEquivalent:@"d" modifierMask:NSCommandKeyMask];
    [self addItemTo:goMenu title:@"Clear History…" action:@selector(clearHistory:) target:controller
      keyEquivalent:@"" modifierMask:0];

    // View menu
    NSMenu *viewMenu = [[[NSMenu alloc] initWithTitle:@"View"] autorelease];
    [[mainMenu addItemWithTitle:@"View" action:NULL keyEquivalent:@""] setSubmenu:viewMenu];
    [self addItemTo:viewMenu title:@"Search Tab" action:@selector(selectSearchTab:) target:controller
      keyEquivalent:@"1" modifierMask:NSCommandKeyMask];
    [self addItemTo:viewMenu title:@"History Tab" action:@selector(selectHistoryTab:) target:controller
      keyEquivalent:@"2" modifierMask:NSCommandKeyMask];
    [self addItemTo:viewMenu title:@"Favorites Tab" action:@selector(selectFavoritesTab:) target:controller
      keyEquivalent:@"3" modifierMask:NSCommandKeyMask];
    [viewMenu addItem:[NSMenuItem separatorItem]];
    [self addItemTo:viewMenu title:@"Cross-references" action:@selector(selectLinksTab:) target:controller keyEquivalent:@"4" modifierMask:NSCommandKeyMask];
    [self addItemTo:viewMenu title:@"All Dictionaries" action:@selector(selectFilterAll:) target:controller
      keyEquivalent:@"" modifierMask:0];
    for (LMDictDatabase *db in [[controller store] databases]) {
        NSMenuItem *it = [self addItemTo:viewMenu
                                   title:[db displayName]
                                  action:@selector(selectFilterMenuItem:)
                                  target:controller
                           keyEquivalent:@""
                            modifierMask:0];
        [it setRepresentedObject:[db dictId]];
    }
    [viewMenu addItem:[NSMenuItem separatorItem]];
    [self addItemTo:viewMenu title:@"Larger Text" action:@selector(zoomIn:) target:controller
      keyEquivalent:@"+" modifierMask:NSCommandKeyMask];
    [self addItemTo:viewMenu title:@"Smaller Text" action:@selector(zoomOut:) target:controller
      keyEquivalent:@"-" modifierMask:NSCommandKeyMask];
    [self addItemTo:viewMenu title:@"Actual Size" action:@selector(zoomReset:) target:controller
      keyEquivalent:@"0" modifierMask:NSCommandKeyMask];

    [NSApp setMainMenu:mainMenu];
}

- (void)applicationDidFinishLaunching:(NSNotification *)note {
    [self loadLumenTheme];
    controller = [[LMDictController alloc] init];
    [self installMainMenu];
    [controller showWindow];
}

// LumenMenus looks for these on the app delegate.
- (NSDictionary *)lumenMCPContext { return [controller lumenMCPContext]; }
- (NSDictionary *)lumenMCPPerform:(NSString *)operation arguments:(NSDictionary *)args {
    return [controller lumenMCPPerform:operation arguments:args];
}

- (NSApplicationTerminateReply)applicationShouldTerminate:(NSApplication *)app {
    return [controller prepareToQuit] ? NSTerminateNow : NSTerminateCancel;
}

- (void)applicationWillTerminate:(NSNotification *)note { [controller finish]; }

- (BOOL)applicationShouldTerminateAfterLastWindowClosed:(id)app {
    return YES;
}

@end

int main(int argc, const char *argv[]) {
    NSAutoreleasePool *pool = [[NSAutoreleasePool alloc] init];
    [[NSUserDefaults standardUserDefaults] registerDefaults:
        [NSDictionary dictionaryWithObject:@"YES" forKey:@"GSSuppressAppIcon"]];
    [NSApplication sharedApplication];
    LMDictAppDelegate *delegate = [[LMDictAppDelegate alloc] init];
    [NSApp setDelegate:delegate];
    [NSApp run];
    [delegate release];
    [pool drain];
    return 0;
}
