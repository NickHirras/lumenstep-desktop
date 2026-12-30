// SPDX-License-Identifier: GPL-2.0-or-later
#import "LWViews.h"
#import <GNUstepGUI/GSTheme.h>
#include <stdlib.h>

@interface LWAppDelegate : NSObject {
@public
    LWWatchController *controller;
    GSTheme *lumenTheme;
    NSMutableArray *pendingOpenURLs;
    BOOL installedWatchMenu;
}
- (BOOL)lumenOpenURLs:(NSArray *)urls action:(NSString *)action options:(NSDictionary *)options;
@end

@implementation LWAppDelegate

- (void)dealloc {
    [[NSNotificationCenter defaultCenter] removeObserver:self];
    [NSObject cancelPreviousPerformRequestsWithTarget:self];
    [controller release];
    [lumenTheme release];
    [pendingOpenURLs release];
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
    NSMenu *mainMenu = [[[NSMenu alloc] initWithTitle:@"Watch"] autorelease];

    BOOL movie = controller->moviePresentation;
    // Watch
    NSMenu *watchMenu = [[[NSMenu alloc] initWithTitle:@"Watch"] autorelease];
    [[mainMenu addItemWithTitle:@"Watch" action:NULL keyEquivalent:@""] setSubmenu:watchMenu];
    [self addItemTo:watchMenu title:@"About Watch" action:@selector(orderFrontStandardAboutPanel:) target:NSApp
      keyEquivalent:@"" modifierMask:0];
    if (!movie) {
        [self addItemTo:watchMenu title:@"Add Your Own Channels…" action:@selector(showAddSourceSheet:) target:controller
          keyEquivalent:@"" modifierMask:0];
        [self addItemTo:watchMenu title:@"Find Free Channels…" action:@selector(showDirectorySheet:) target:controller
          keyEquivalent:@"" modifierMask:0];
    }
    [watchMenu addItem:[NSMenuItem separatorItem]];
    [self addItemTo:watchMenu title:@"Quit Watch" action:@selector(terminate:) target:NSApp
      keyEquivalent:@"q" modifierMask:NSCommandKeyMask];

    // File
    NSMenu *fileMenu = [[[NSMenu alloc] initWithTitle:@"File"] autorelease];
    [[mainMenu addItemWithTitle:@"File" action:NULL keyEquivalent:@""] setSubmenu:fileMenu];
    [self addItemTo:fileMenu title:@"Open File…" action:@selector(openPlaylistOrStreamPanel:) target:controller
      keyEquivalent:@"o" modifierMask:NSCommandKeyMask];
    if (!movie) {
        [self addItemTo:fileMenu title:@"Add Your Own Channels…" action:@selector(showAddSourceSheet:) target:controller
          keyEquivalent:@"n" modifierMask:NSCommandKeyMask];
        [self addItemTo:fileMenu title:@"Find Free Channels…" action:@selector(showDirectorySheet:) target:controller
          keyEquivalent:@"D" modifierMask:NSCommandKeyMask | NSShiftKeyMask];
        [self addItemTo:fileMenu title:@"Save Channel List As…" action:@selector(exportPlaylistPanel:) target:controller
          keyEquivalent:@"S" modifierMask:NSCommandKeyMask | NSShiftKeyMask];
        [self addItemTo:fileMenu title:@"Refresh Channels" action:@selector(refreshSources:) target:controller
          keyEquivalent:@"r" modifierMask:NSCommandKeyMask];
    }
    [fileMenu addItem:[NSMenuItem separatorItem]];
    [self addItemTo:fileMenu title:@"Close Window" action:@selector(performClose:) target:nil
      keyEquivalent:@"w" modifierMask:NSCommandKeyMask];

    if (!movie) {
        // Edit
        NSMenu *editMenu = [[[NSMenu alloc] initWithTitle:@"Edit"] autorelease];
        [[mainMenu addItemWithTitle:@"Edit" action:NULL keyEquivalent:@""] setSubmenu:editMenu];
        [self addItemTo:editMenu title:@"Undo" action:@selector(undoAction:) target:controller
          keyEquivalent:@"z" modifierMask:NSCommandKeyMask];
        [self addItemTo:editMenu title:@"Redo" action:@selector(redoAction:) target:controller
          keyEquivalent:@"Z" modifierMask:NSCommandKeyMask | NSShiftKeyMask];
        [editMenu addItem:[NSMenuItem separatorItem]];
        [self addItemTo:editMenu title:@"Copy Channel Link" action:@selector(copyStreamAddress:) target:controller
          keyEquivalent:@"c" modifierMask:NSCommandKeyMask];
        [self addItemTo:editMenu title:@"Find Channel…" action:@selector(focusSearch:) target:controller
          keyEquivalent:@"f" modifierMask:NSCommandKeyMask];
    }
    // View
    NSMenu *viewMenu = [[[NSMenu alloc] initWithTitle:@"View"] autorelease];
    [[mainMenu addItemWithTitle:@"View" action:NULL keyEquivalent:@""] setSubmenu:viewMenu];
    if (movie) {
        [self addItemTo:viewMenu title:@"Show Watch" action:@selector(showWatch:) target:controller
          keyEquivalent:@"L" modifierMask:NSCommandKeyMask | NSShiftKeyMask];
        [self addItemTo:viewMenu title:@"Show Playback Controls" action:@selector(showMovieControls:) target:controller
          keyEquivalent:@"" modifierMask:0];
    } else {
        [self addItemTo:viewMenu title:@"Show Movie Window" action:@selector(showMovie:) target:controller
          keyEquivalent:@"M" modifierMask:NSCommandKeyMask | NSShiftKeyMask];
    }
    if (!movie) {
        [self addItemTo:viewMenu title:@"Live TV" action:@selector(switchToLiveMode:) target:controller
          keyEquivalent:@"1" modifierMask:NSCommandKeyMask];
        [self addItemTo:viewMenu title:@"Program Guide" action:@selector(switchToGuideMode:) target:controller
          keyEquivalent:@"2" modifierMask:NSCommandKeyMask];
        [self addItemTo:viewMenu title:@"Recordings" action:@selector(switchToRecordingsMode:) target:controller
          keyEquivalent:@"3" modifierMask:NSCommandKeyMask];
        [viewMenu addItem:[NSMenuItem separatorItem]];
        [self addItemTo:viewMenu title:@"Toggle Sidebar" action:@selector(toggleSidebar:) target:controller
          keyEquivalent:@"0" modifierMask:NSCommandKeyMask];
        [self addItemTo:viewMenu title:@"Reset Sidebar" action:@selector(resetSidebar:) target:controller
          keyEquivalent:@"" modifierMask:0];
        [self addItemTo:viewMenu title:@"Change Picture Shape" action:@selector(cycleAspectMode:) target:controller
          keyEquivalent:@"a" modifierMask:NSCommandKeyMask];
        [self addItemTo:viewMenu title:@"Theatre Mode" action:@selector(toggleTheatreMode:) target:controller
          keyEquivalent:@"t" modifierMask:NSCommandKeyMask];
    }
    [self addItemTo:viewMenu title:@"Full Screen" action:@selector(toggleFullScreen:) target:controller
      keyEquivalent:@"F" modifierMask:NSCommandKeyMask | NSShiftKeyMask];
    [self addItemTo:viewMenu title:@"Picture in Picture" action:@selector(togglePictureInPicture:) target:controller
      keyEquivalent:@"P" modifierMask:NSCommandKeyMask | NSShiftKeyMask];
    if (!movie) {
        [viewMenu addItem:[NSMenuItem separatorItem]];
        [self addItemTo:viewMenu title:@"Expand Program Guide" action:@selector(expandGuideSplit:) target:controller
          keyEquivalent:@"}" modifierMask:NSCommandKeyMask | NSShiftKeyMask];
        [self addItemTo:viewMenu title:@"Shrink Program Guide" action:@selector(shrinkGuideSplit:) target:controller
          keyEquivalent:@"{" modifierMask:NSCommandKeyMask | NSShiftKeyMask];
        [self addItemTo:viewMenu title:@"Reset Program Guide Split" action:@selector(resetGuideSplit:) target:controller
          keyEquivalent:@"" modifierMask:0];
    }
    // Playback
    NSMenu *playMenu = [[[NSMenu alloc] initWithTitle:@"Playback"] autorelease];
    [[mainMenu addItemWithTitle:@"Playback" action:NULL keyEquivalent:@""] setSubmenu:playMenu];
    [self addItemTo:playMenu title:@"Play / Pause" action:@selector(togglePlayPause:) target:controller
      keyEquivalent:@"p" modifierMask:NSCommandKeyMask];
    [self addItemTo:playMenu title:@"Stop" action:@selector(stopPlayback:) target:controller
      keyEquivalent:@"" modifierMask:0];
    if (!movie) {
        [self addItemTo:playMenu title:@"Previous Channel" action:@selector(previousChannel:) target:controller
          keyEquivalent:@"[" modifierMask:NSCommandKeyMask];
        [self addItemTo:playMenu title:@"Next Channel" action:@selector(nextChannel:) target:controller
          keyEquivalent:@"]" modifierMask:NSCommandKeyMask];
    }
    [self addItemTo:playMenu title:@"Back 5 Seconds" action:@selector(seekBackward:) target:controller
      keyEquivalent:@"" modifierMask:0];
    [self addItemTo:playMenu title:@"Forward 5 Seconds" action:@selector(seekForward:) target:controller
      keyEquivalent:@"" modifierMask:0];
    [playMenu addItem:[NSMenuItem separatorItem]];
    if (!movie) {
        [self addItemTo:playMenu title:@"Record" action:@selector(toggleRecording:) target:controller
          keyEquivalent:@"d" modifierMask:NSCommandKeyMask];
        [playMenu addItem:[NSMenuItem separatorItem]];
    }
    [self addItemTo:playMenu title:@"Audio Track…" action:@selector(showAudioTrackMenu:) target:controller
      keyEquivalent:@"" modifierMask:0];
    [self addItemTo:playMenu title:@"Subtitles…" action:@selector(showSubtitleTrackMenu:) target:controller
      keyEquivalent:@"" modifierMask:0];
    NSMenu *castMenu = [[[NSMenu alloc] initWithTitle:@"Cast to Device"] autorelease];
    [castMenu setDelegate:(id)controller];
    LMCastPopulateMenu(castMenu, YES, controller,
                       @selector(castToDeviceItem:),
                       @selector(stopCasting:),
                       @selector(openCastingSettings:));
    NSMenuItem *castRoot = [playMenu addItemWithTitle:@"Cast to Device" action:NULL keyEquivalent:@""];
    [castRoot setSubmenu:castMenu];
    [castRoot setEnabled:YES];
    [playMenu addItem:[NSMenuItem separatorItem]];
    [self addItemTo:playMenu title:@"Volume Up" action:@selector(volumeUp:) target:controller
      keyEquivalent:@"+" modifierMask:NSCommandKeyMask];
    [self addItemTo:playMenu title:@"Volume Down" action:@selector(volumeDown:) target:controller
      keyEquivalent:@"-" modifierMask:NSCommandKeyMask];
    [self addItemTo:playMenu title:@"Mute" action:@selector(toggleMute:) target:controller
      keyEquivalent:@"m" modifierMask:NSCommandKeyMask];

    if (!movie) {
        // Channels
        NSMenu *channelsMenu = [[[NSMenu alloc] initWithTitle:@"Channels"] autorelease];
        [[mainMenu addItemWithTitle:@"Channels" action:NULL keyEquivalent:@""] setSubmenu:channelsMenu];
        [self addItemTo:channelsMenu title:@"Find Free Channels…" action:@selector(showDirectorySheet:) target:controller
          keyEquivalent:@"" modifierMask:0];
        [self addItemTo:channelsMenu title:@"Edit Channel List…" action:@selector(editSelectedSource:) target:controller
          keyEquivalent:@"e" modifierMask:NSCommandKeyMask];
        [self addItemTo:channelsMenu title:@"Remove Channel List" action:@selector(removeSelectedSource:) target:controller
          keyEquivalent:@"" modifierMask:0];
        [channelsMenu addItem:[NSMenuItem separatorItem]];
        [self addItemTo:channelsMenu title:@"Filter by Language…" action:@selector(chooseLanguage:) target:controller
          keyEquivalent:@"" modifierMask:0];
        [channelsMenu addItem:[NSMenuItem separatorItem]];
        [self addItemTo:channelsMenu title:@"Add to Favorites" action:@selector(toggleFavoriteSelected:) target:controller
          keyEquivalent:@"b" modifierMask:NSCommandKeyMask];
        [self addItemTo:channelsMenu title:@"Move Favorite Up" action:@selector(moveFavoriteUp:) target:controller
          keyEquivalent:@"" modifierMask:0];
        [self addItemTo:channelsMenu title:@"Move Favorite Down" action:@selector(moveFavoriteDown:) target:controller
          keyEquivalent:@"" modifierMask:0];
        [self addItemTo:channelsMenu title:@"Restore Default Favorites" action:@selector(restoreDefaultFavorites:) target:controller
          keyEquivalent:@"" modifierMask:0];
    }
    // Window
    NSMenu *winMenu = [[[NSMenu alloc] initWithTitle:@"Window"] autorelease];
    [[mainMenu addItemWithTitle:@"Window" action:NULL keyEquivalent:@""] setSubmenu:winMenu];
    [self addItemTo:winMenu title:@"Minimize" action:@selector(performMiniaturize:) target:nil
      keyEquivalent:@"" modifierMask:0];
    [self addItemTo:winMenu title:@"Activity" action:@selector(showActivityWindow:) target:controller
      keyEquivalent:@"A" modifierMask:NSCommandKeyMask | NSShiftKeyMask];
    [self addItemTo:winMenu title:@"Watch" action:@selector(raisePlayer:) target:controller
      keyEquivalent:@"" modifierMask:0];

    if (!installedWatchMenu) {
        [NSApp setMainMenu:mainMenu];
        [NSApp setWindowsMenu:winMenu];
        installedWatchMenu = YES;
        return;
    }

    // Keep GNUstep's registered menu views and window list connected.
    NSMenu *installed = [NSApp mainMenu];
    NSMenu *installedWindows = [NSApp windowsMenu];
    NSArray *oldItems = [[[installed itemArray] copy] autorelease];
    for (NSMenuItem *item in oldItems) {
        if ([item submenu] == installedWindows || [[item title] isEqual:@"Help"]) continue;
        [installed removeItem:item];
    }
    NSArray *newItems = [[[mainMenu itemArray] copy] autorelease];
    NSInteger index = 0;
    for (NSMenuItem *item in newItems) {
        if ([item submenu] == winMenu) continue;
        [mainMenu removeItem:item];
        [installed insertItem:item atIndex:index++];
    }
}

- (void)moviePresentationDidChange:(NSNotification *)note {
    (void)note;
    // A command may have changed the presentation while its menu is dispatching.
    [NSObject cancelPreviousPerformRequestsWithTarget:self selector:@selector(installMainMenu) object:nil];
    [self performSelector:@selector(installMainMenu) withObject:nil afterDelay:0];
}

- (void)applicationDidFinishLaunching:(NSNotification *)note {
    (void)note;
    [self loadLumenTheme];

    const char *envState = getenv("LUMEN_TV_STATE_DIR");
    NSString *stateDir = (envState && envState[0])
        ? [NSString stringWithUTF8String:envState]
        : [NSHomeDirectory() stringByAppendingPathComponent:@".local/share/lumen-tv"];

    const char *envRec = getenv("LUMEN_TV_RECORDINGS_DIR");
    NSString *recDir = (envRec && envRec[0])
        ? [NSString stringWithUTF8String:envRec]
        : (getenv("LUMEN_PERSONAL")
            ? [NSHomeDirectory() stringByAppendingPathComponent:@"Videos/Watch"]
            : @"/tmp/lumen-tv-recordings");

    NSFileManager *fm = [NSFileManager defaultManager];
    [fm createDirectoryAtPath:stateDir withIntermediateDirectories:YES attributes:nil error:NULL];
    [fm createDirectoryAtPath:recDir withIntermediateDirectories:YES attributes:nil error:NULL];

    controller = [[LWWatchController alloc] initWithStateDirectory:stateDir
                                               recordingsDirectory:recDir];
    [[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(moviePresentationDidChange:)
        name:LWMoviePresentationDidChangeNotification object:controller];
    [self installMainMenu];
    if ([pendingOpenURLs count]) {
        [controller lumenOpenURLs:pendingOpenURLs action:nil options:nil];
        [pendingOpenURLs release];
        pendingOpenURLs = nil;
    } else if (![controller openCommandLineArguments:[[NSProcessInfo processInfo] arguments]]) {
        [controller showMainWindow];
    }
}

- (BOOL)application:(NSApplication *)app openFile:(NSString *)filename {
    (void)app;
    if (![filename length]) return NO;
    return [self lumenOpenURLs:[NSArray arrayWithObject:filename] action:nil options:nil];
}

- (BOOL)lumenOpenURLs:(NSArray *)urls action:(NSString *)action options:(NSDictionary *)options {
    if (![urls count]) return NO;
    if (!controller) {
        if (!pendingOpenURLs) pendingOpenURLs = [[NSMutableArray alloc] init];
        [pendingOpenURLs addObjectsFromArray:urls];
    } else {
        [controller lumenOpenURLs:urls action:action options:options];
    }
    return YES;
}

- (BOOL)lumenActivateWithOptions:(NSDictionary *)options {
    if (!controller) return NO;
    [controller lumenActivateWithOptions:options];
    return YES;
}

- (NSDictionary *)lumenMCPContext {
    return controller ? [controller lumenMCPContext] : nil;
}

- (NSDictionary *)lumenMCPPerform:(NSString *)op arguments:(NSDictionary *)args {
    if (!controller) {
        return [NSDictionary dictionaryWithObjectsAndKeys:
            [NSNumber numberWithBool:NO], @"ok",
            @"Watch controller is not initialized.", @"error",
            nil];
    }
    return [controller lumenMCPPerform:op arguments:args];
}

- (BOOL)applicationShouldTerminateAfterLastWindowClosed:(id)app {
    (void)app;
    return NO;
}

- (BOOL)lumenPrepareSessionExit {
    [controller flushCheckpointSilently];
    return YES;
}

- (NSApplicationTerminateReply)applicationShouldTerminate:(NSApplication *)app {
    (void)app;
    [controller flushCheckpointSilently];
    return NSTerminateNow;
}

- (void)applicationWillTerminate:(NSNotification *)note {
    (void)note;
    [controller shutdownForTermination];
    // Give healthy background GStreamer teardowns a brief 50 ms window to finish;
    // if a wedged stream lock is stuck in the background, exit immediately via _exit(0)
    // so shared-library atexit destructors never block on the wedged GStreamer thread.
    if (![LWStreamEngine waitForPendingTeardownsWithTimeout:0.05]) {
        _exit(0);
    }
}

@end

@interface LMWatchApplication : NSApplication
@end

@implementation LMWatchApplication
- (void)sendEvent:(NSEvent *)event {
    if ([event type] == NSKeyDown && ![NSApp modalWindow]) {
        NSUInteger mods = [event modifierFlags];
        if ((mods & (NSCommandKeyMask | NSControlKeyMask)) && (mods & NSShiftKeyMask) &&
            !(mods & NSAlternateKeyMask) && ![[self keyWindow] attachedSheet]) {
            NSString *chars = [event charactersIgnoringModifiers];
            unichar k = [chars length] ? [chars characterAtIndex:0] : 0;
            LWAppDelegate *del = (LWAppDelegate *)[self delegate];
            if (del && del->controller) {
                if (!del->controller->moviePresentation && (k == '[' || k == '{')) {
                    [del->controller shrinkGuideSplit:self];
                    return;
                }
                if (!del->controller->moviePresentation && (k == ']' || k == '}')) {
                    [del->controller expandGuideSplit:self];
                    return;
                }
                // Handle these before GNUstep tries the unshifted menu commands.
                if (del->controller->moviePresentation && (k == 'l' || k == 'L')) {
                    if (![event isARepeat]) [del->controller showWatch:self];
                    return;
                }
                if (!del->controller->moviePresentation && (k == 'm' || k == 'M')) {
                    if (![event isARepeat]) [del->controller showMovie:self];
                    return;
                }
                if (!del->controller->moviePresentation && (k == 'd' || k == 'D')) {
                    if (![event isARepeat]) [del->controller showDirectorySheet:self];
                    return;
                }
                if (!del->controller->moviePresentation && (k == 's' || k == 'S')) {
                    if (![event isARepeat]) [del->controller exportPlaylistPanel:self];
                    return;
                }
                if (del->controller->moviePresentation && (k == 'f' || k == 'F')) {
                    if (![event isARepeat]) [del->controller toggleFullScreen:self];
                    return;
                }
                if ((k == 'p' || k == 'P') && ![event isARepeat]) {
                    [del->controller togglePictureInPicture:self];
                    return;
                }
            }
        }
    }
    [super sendEvent:event];
}
@end

int main(int argc, const char *argv[]) {
    (void)argc; (void)argv;
    NSAutoreleasePool *pool = [[NSAutoreleasePool alloc] init];
    [[NSUserDefaults standardUserDefaults] registerDefaults:
        [NSDictionary dictionaryWithObject:@"YES" forKey:@"GSSuppressAppIcon"]];
    [LMWatchApplication sharedApplication];
    LWAppDelegate *delegate = [[LWAppDelegate alloc] init];
    [NSApp setDelegate:delegate];
    [NSApp run];
    [delegate release];
    [pool drain];
    return 0;
}
