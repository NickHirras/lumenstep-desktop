// SPDX-License-Identifier: GPL-3.0-or-later
// Lumen Reader — Application Entry Point, LumenTheme Loader & Global Menu Bar
#import "LRWindow.h"
#import <GNUstepGUI/GSTheme.h>
#include <stdlib.h>

@interface LRAppDelegate : NSObject {
    LRReaderController *controller;
    GSTheme *lumenTheme;
}
- (BOOL)application:(NSApplication *)app openFile:(NSString *)filename;
@end

@implementation LRAppDelegate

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
    NSMenu *mainMenu = [[[NSMenu alloc] initWithTitle:@"Reader"] autorelease];
    NSUInteger cmd = NSCommandKeyMask;
    NSUInteger cmdShift = NSCommandKeyMask | NSShiftKeyMask;

    // Reader menu
    NSMenu *appMenu = [[[NSMenu alloc] initWithTitle:@"Reader"] autorelease];
    [[mainMenu addItemWithTitle:@"Reader" action:NULL keyEquivalent:@""] setSubmenu:appMenu];
    [self addItemTo:appMenu title:@"About Lumen Reader" action:@selector(showAboutPanel:) target:controller
      keyEquivalent:@"" modifierMask:0];
    [appMenu addItem:[NSMenuItem separatorItem]];
    [self addItemTo:appMenu title:@"Discover Feeds…" action:@selector(showDiscoverPanel:) target:controller
      keyEquivalent:@"D" modifierMask:cmdShift];
    [self addItemTo:appMenu title:@"Subscribe by Address…" action:@selector(showSubscribePanel:) target:controller
      keyEquivalent:@"n" modifierMask:cmd];
    [self addItemTo:appMenu title:@"Refresh All Feeds" action:@selector(refreshAllFeeds:) target:controller
      keyEquivalent:@"r" modifierMask:cmd];
    [self addItemTo:appMenu title:@"Refresh Selected Feed" action:@selector(refreshSelectedFeed:) target:controller
      keyEquivalent:@"" modifierMask:0];
    [self addItemTo:appMenu title:@"Feed Settings…" action:@selector(showFeedSettingsPanel:) target:controller
      keyEquivalent:@"" modifierMask:0];
    [self addItemTo:appMenu title:@"Unsubscribe Selected Feed" action:@selector(unsubscribeSelectedFeed:) target:controller
      keyEquivalent:@"" modifierMask:0];
    [appMenu addItem:[NSMenuItem separatorItem]];
    [self addItemTo:appMenu title:@"Import Feed List…" action:@selector(importOPMLAction:) target:controller
      keyEquivalent:@"i" modifierMask:cmd];
    [self addItemTo:appMenu title:@"Export Feed List…" action:@selector(exportOPMLAction:) target:controller
      keyEquivalent:@"e" modifierMask:cmd];
    [self addItemTo:appMenu title:@"Import Classic Grr Library…" action:@selector(importLegacyGrrAction:) target:controller
      keyEquivalent:@"" modifierMask:0];
    [appMenu addItem:[NSMenuItem separatorItem]];
    [self addItemTo:appMenu title:@"Cancel Refresh" action:@selector(cancelRefresh:) target:controller keyEquivalent:@"" modifierMask:0];
    [self addItemTo:appMenu title:@"Try Failed Feeds Again" action:@selector(retry:) target:controller keyEquivalent:@"" modifierMask:0];
    [self addItemTo:appMenu title:@"Restore Last Subscription" action:@selector(restoreSubscription:) target:controller keyEquivalent:@"" modifierMask:0];
    [appMenu addItem:[NSMenuItem separatorItem]];
    [self addItemTo:appMenu title:@"Close Window" action:@selector(performClose:) target:nil keyEquivalent:@"w" modifierMask:cmd];
    [self addItemTo:appMenu title:@"Quit Reader" action:@selector(terminate:) target:NSApp
      keyEquivalent:@"q" modifierMask:cmd];

    // File menu
    NSMenu *fileMenu = [[[NSMenu alloc] initWithTitle:@"File"] autorelease];
    [[mainMenu addItemWithTitle:@"File" action:NULL keyEquivalent:@""] setSubmenu:fileMenu];
    [self addItemTo:fileMenu title:@"Keep on Desktop" action:@selector(keepOnDesktop:) target:controller
      keyEquivalent:@"" modifierMask:0];

    // Edit menu
    NSMenu *editMenu = [[[NSMenu alloc] initWithTitle:@"Edit"] autorelease];
    [[mainMenu addItemWithTitle:@"Edit" action:NULL keyEquivalent:@""] setSubmenu:editMenu];
    [self addItemTo:editMenu title:@"Undo" action:@selector(undo:) target:controller keyEquivalent:@"z" modifierMask:cmd];
    [self addItemTo:editMenu title:@"Redo" action:@selector(redo:) target:controller keyEquivalent:@"Z" modifierMask:cmdShift];
    [self addItemTo:editMenu title:@"Cut" action:@selector(cut:) target:nil keyEquivalent:@"x" modifierMask:cmd];
    [self addItemTo:editMenu title:@"Paste" action:@selector(paste:) target:nil keyEquivalent:@"v" modifierMask:cmd];
    [self addItemTo:editMenu title:@"Copy" action:@selector(copy:) target:nil
      keyEquivalent:@"c" modifierMask:cmd];
    [self addItemTo:editMenu title:@"Select All" action:@selector(selectAll:) target:nil
      keyEquivalent:@"a" modifierMask:cmd];
    [editMenu addItem:[NSMenuItem separatorItem]];
    [self addItemTo:editMenu title:@"Find Articles…" action:@selector(focusSearchField:) target:controller
      keyEquivalent:@"f" modifierMask:cmd];
    [self addItemTo:editMenu title:@"Clear Search" action:@selector(clearSearch:) target:controller
      keyEquivalent:@"" modifierMask:0];

    // Article menu
    NSMenu *artMenu = [[[NSMenu alloc] initWithTitle:@"Article"] autorelease];
    [[mainMenu addItemWithTitle:@"Article" action:NULL keyEquivalent:@""] setSubmenu:artMenu];
    [self addItemTo:artMenu title:@"Next Article" action:@selector(selectNextArticle:) target:controller
      keyEquivalent:@"]" modifierMask:cmd];
    [self addItemTo:artMenu title:@"Previous Article" action:@selector(selectPreviousArticle:) target:controller
      keyEquivalent:@"[" modifierMask:cmd];
    [artMenu addItem:[NSMenuItem separatorItem]];
    [self addItemTo:artMenu title:@"Mark Read or Unread" action:@selector(toggleSelectedRead:) target:controller
      keyEquivalent:@"u" modifierMask:cmd];
    [self addItemTo:artMenu title:@"Add or Remove Favorite" action:@selector(toggleSelectedFavorite:) target:controller
      keyEquivalent:@"d" modifierMask:cmd];
    [self addItemTo:artMenu title:@"Mark Visible Articles Read" action:@selector(markAllReadAction:) target:controller
      keyEquivalent:@"A" modifierMask:cmdShift];
    [artMenu addItem:[NSMenuItem separatorItem]];
    [self addItemTo:artMenu title:@"Summarize" action:@selector(summarizeArticle:) target:controller
      keyEquivalent:@"S" modifierMask:cmdShift];
    [artMenu addItem:[NSMenuItem separatorItem]];
    [self addItemTo:artMenu title:@"Copy Article Link" action:@selector(copySelectedLink:) target:controller
      keyEquivalent:@"L" modifierMask:cmdShift];
    [self addItemTo:artMenu title:@"Open Article Link" action:@selector(openSelectedLink:) target:controller
      keyEquivalent:@"o" modifierMask:cmd];
    [artMenu addItem:[NSMenuItem separatorItem]];
    [self addItemTo:artMenu title:@"Print Article…" action:@selector(printSelectedArticle:) target:controller
      keyEquivalent:@"p" modifierMask:cmd];

    // View menu
    NSMenu *viewMenu = [[[NSMenu alloc] initWithTitle:@"View"] autorelease];
    [[mainMenu addItemWithTitle:@"View" action:NULL keyEquivalent:@""] setSubmenu:viewMenu];
    [self addItemTo:viewMenu title:@"Focus" action:@selector(toggleReadingMode:) target:controller
      keyEquivalent:@"R" modifierMask:cmdShift];
    [viewMenu addItem:[NSMenuItem separatorItem]];
    [self addItemTo:viewMenu title:@"Show All Articles" action:@selector(filterAllAction:) target:controller
      keyEquivalent:@"1" modifierMask:cmd];
    [self addItemTo:viewMenu title:@"Show Unread Only" action:@selector(filterUnreadAction:) target:controller
      keyEquivalent:@"2" modifierMask:cmd];
    [self addItemTo:viewMenu title:@"Show Favorites Only" action:@selector(filterFavoritesAction:) target:controller
      keyEquivalent:@"3" modifierMask:cmd];
    [viewMenu addItem:[NSMenuItem separatorItem]];
    [self addItemTo:viewMenu title:@"Text Options…" action:@selector(showType:) target:controller
      keyEquivalent:@"T" modifierMask:cmdShift];
    [self addItemTo:viewMenu title:@"Larger Text" action:@selector(increaseFontSize:) target:controller
      keyEquivalent:@"+" modifierMask:cmd];
    [self addItemTo:viewMenu title:@"Smaller Text" action:@selector(decreaseFontSize:) target:controller
      keyEquivalent:@"-" modifierMask:cmd];
    [self addItemTo:viewMenu title:@"Reset Text Size" action:@selector(resetFontSize:) target:controller
      keyEquivalent:@"0" modifierMask:cmd];
    [self addItemTo:viewMenu title:@"Serif Text" action:@selector(toggleSerifFont:) target:controller
      keyEquivalent:@"" modifierMask:0];
    [viewMenu addItem:[NSMenuItem separatorItem]];
    [self addItemTo:viewMenu title:@"Match System Theme" action:@selector(setThemeAuto:) target:controller
      keyEquivalent:@"" modifierMask:0];
    [self addItemTo:viewMenu title:@"Paper Light Theme" action:@selector(setThemeLight:) target:controller
      keyEquivalent:@"" modifierMask:0];
    [self addItemTo:viewMenu title:@"Warm Sepia Theme" action:@selector(setThemeSepia:) target:controller
      keyEquivalent:@"" modifierMask:0];
    [self addItemTo:viewMenu title:@"Slate Dark Theme" action:@selector(setThemeDark:) target:controller
      keyEquivalent:@"" modifierMask:0];

    [self addItemTo:viewMenu title:@"Folders" action:@selector(showFolders:) target:controller keyEquivalent:@"" modifierMask:0];
    [self addItemTo:viewMenu title:@"Articles" action:@selector(showList:) target:controller keyEquivalent:@"" modifierMask:0];
    [NSApp setMainMenu:mainMenu];
}

static NSString *LRDecodeLocalPath(NSString *entry) {
    if (![entry isKindOfClass:[NSString class]] || ![entry length]) return nil;
    if ([entry rangeOfString:@"file://" options:NSCaseInsensitiveSearch | NSAnchoredSearch].location != NSNotFound) {
        NSURL *url = [NSURL URLWithString:entry];
        if ([url isFileURL]) {
            NSString *host = [url host];
            if ([host length] && [host caseInsensitiveCompare:@"localhost"] != NSOrderedSame) return nil;
            NSString *path = [url path];
            return [path isAbsolutePath] ? path : nil;
        }
        NSString *rest = [entry substringFromIndex:7];
        if ([rest rangeOfString:@"localhost/" options:NSCaseInsensitiveSearch | NSAnchoredSearch].location != NSNotFound) {
            rest = [rest substringFromIndex:9];
        } else if (![rest hasPrefix:@"/"]) {
            return nil;
        }
        NSString *decoded = [rest stringByReplacingPercentEscapesUsingEncoding:NSUTF8StringEncoding];
        return [decoded isAbsolutePath] ? decoded : nil;
    }
    if ([entry rangeOfString:@"://"].location != NSNotFound) return nil;
    if (![entry isAbsolutePath]) {
        NSString *caller = [[[NSProcessInfo processInfo] environment] objectForKey:@"LUMEN_CALLER_PWD"];
        NSString *base = [caller isAbsolutePath] ? caller : [[NSFileManager defaultManager] currentDirectoryPath];
        return [[base stringByAppendingPathComponent:entry] stringByStandardizingPath];
    }
    return entry;
}

- (void)applicationDidFinishLaunching:(NSNotification *)note {
    (void)note;
    [self loadLumenTheme];
    controller = [[LRReaderController alloc] init];
    [self installMainMenu];
    [controller startApplication];
    NSArray *args = [[NSProcessInfo processInfo] arguments];
    BOOL literal = NO;
    for (NSUInteger i = 1; i < [args count]; i++) {
        NSString *arg = [args objectAtIndex:i];
        if (!literal && [arg isEqual:@"--"]) { literal = YES; continue; }
        if (!literal && [arg hasPrefix:@"-"]) {
            if (([arg hasPrefix:@"-GS"] || [arg hasPrefix:@"-NS"] || [arg hasPrefix:@"-Lumen"] ||
                 [arg isEqual:@"-ImportOPML"] || [arg isEqual:@"-SubscribeURL"] ||
                 [arg isEqual:@"-SelectArticle"] ||
                 [arg isEqual:@"-ReaderSize"] || [arg isEqual:@"-ReaderPalette"] ||
                 [arg isEqual:@"-Theme"] || [arg isEqual:@"-Serif"] ||
                 [arg isEqual:@"-ReadingMode"]) &&
                i + 1 < [args count]) i++;
            continue;
        }
        NSString *path = LRDecodeLocalPath(arg);
        if ([path length]) [self application:NSApp openFile:path];
    }
}

- (BOOL)application:(NSApplication *)app openFile:(NSString *)filename {
    (void)app;
    NSString *ext = [[filename pathExtension] lowercaseString];
    if ([ext isEqualToString:@"opml"] || [ext isEqualToString:@"xml"]) {
        [controller openOPMLFile:filename];
        return YES;
    }
    return NO;
}

- (BOOL)lumenActivateWithOptions:(NSDictionary *)options {
    (void)options;
    if (!controller) return NO;
    NSWindow *w = [controller window];
    if ([w isMiniaturized]) [w deminiaturize:nil];
    if (![w isVisible]) [controller reopen:nil];
    else { [w makeKeyAndOrderFront:nil]; [NSApp activateIgnoringOtherApps:YES]; }
    return YES;
}

- (BOOL)lumenOpenURLs:(NSArray *)urls action:(NSString *)action options:(NSDictionary *)options {
    (void)action;
    if (![self lumenActivateWithOptions:options]) return NO;
    if (![urls count]) return YES;
    BOOL opened = NO;
    for (NSString *entry in urls) {
        NSString *path = LRDecodeLocalPath(entry);
        if ([path length] && [self application:NSApp openFile:path]) opened = YES;
    }
    return opened;
}

- (NSDictionary *)lumenMCPContext {
    return controller ? [controller lumenMCPContext] : nil;
}

- (NSDictionary *)lumenMCPPerform:(NSString *)op arguments:(NSDictionary *)args {
    if (!controller) {
        return [NSDictionary dictionaryWithObjectsAndKeys:
            [NSNumber numberWithBool:NO], @"ok",
            @"Reader controller is not initialized.", @"error",
            nil];
    }
    return [controller lumenMCPPerform:op arguments:args];
}

- (NSApplicationTerminateReply)applicationShouldTerminate:(id)app { return [controller prepareToQuit]; }

- (void)applicationWillTerminate:(NSNotification *)note { [controller endSummary]; }

- (BOOL)applicationShouldHandleReopen:(id)app hasVisibleWindows:(BOOL)visible {
    if (!visible) [controller reopen:nil];
    return YES;
}

@end

int main(int argc, const char *argv[]) {
    signal(SIGPIPE, SIG_IGN); // A cancelled summary may close its input during a write.
    NSAutoreleasePool *pool = [[NSAutoreleasePool alloc] init];
    [[NSUserDefaults standardUserDefaults] registerDefaults:
        [NSDictionary dictionaryWithObject:@"YES" forKey:@"GSSuppressAppIcon"]];
    [NSApplication sharedApplication];
    LRAppDelegate *delegate = [[LRAppDelegate alloc] init];
    [NSApp setDelegate:delegate];
    [NSApp run];
    [delegate release];
    [pool drain];
    return 0;
}
