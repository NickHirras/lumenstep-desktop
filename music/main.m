// SPDX-License-Identifier: GPL-2.0-or-later
#import "LMViews.h"
#import <GNUstepGUI/GSTheme.h>
#include <stdlib.h>

@interface LMAppDelegate : NSObject {
@public
    LMMusicController *controller;
@private
    GSTheme *lumenTheme;
    NSMutableArray *pendingFiles;
}
@end

@implementation LMAppDelegate

- (void)dealloc {
    [controller release];
    [lumenTheme release];
    [pendingFiles release];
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
    NSMenu *mainMenu = [[[NSMenu alloc] initWithTitle:@"Listen"] autorelease];

    // Music menu
    NSMenu *appMenu = [[[NSMenu alloc] initWithTitle:@"Listen"] autorelease];
    [[mainMenu addItemWithTitle:@"Listen" action:NULL keyEquivalent:@""] setSubmenu:appMenu];
    [self addItemTo:appMenu title:@"Import Music Folder…" action:@selector(importFolderPanel:) target:controller
      keyEquivalent:@"o" modifierMask:NSCommandKeyMask|NSShiftKeyMask];
    [self addItemTo:appMenu title:@"Open Audio File…" action:@selector(openAudioFilePanel:) target:controller
      keyEquivalent:@"o" modifierMask:NSCommandKeyMask];
    [self addItemTo:appMenu title:@"Add to Library" action:@selector(addCurrentFileToLibrary:) target:controller
      keyEquivalent:@"" modifierMask:0];
    [appMenu addItem:[NSMenuItem separatorItem]];
    [self addItemTo:appMenu title:@"New Playlist…" action:@selector(showNewPlaylistPrompt:) target:controller
      keyEquivalent:@"n" modifierMask:NSCommandKeyMask];
    [self addItemTo:appMenu title:@"Import Playlist (M3U / PLS)…" action:@selector(importPlaylistPanel:) target:controller
      keyEquivalent:@"" modifierMask:0];
    [self addItemTo:appMenu title:@"Export Playlist as M3U…" action:@selector(exportActivePlaylistM3U:) target:controller
      keyEquivalent:@"" modifierMask:0];
    [self addItemTo:appMenu title:@"Export Playlist as PLS…" action:@selector(exportActivePlaylistPLS:) target:controller
      keyEquivalent:@"" modifierMask:0];
    [appMenu addItem:[NSMenuItem separatorItem]];
    [self addItemTo:appMenu title:@"Quit Listen" action:@selector(terminate:) target:NSApp
      keyEquivalent:@"q" modifierMask:NSCommandKeyMask];

    // Playback menu
    NSMenu *playMenu = [[[NSMenu alloc] initWithTitle:@"Playback"] autorelease];
    [[mainMenu addItemWithTitle:@"Playback" action:NULL keyEquivalent:@""] setSubmenu:playMenu];
    [self addItemTo:playMenu title:@"Play / Pause" action:@selector(togglePlayPause:) target:controller
      keyEquivalent:@"p" modifierMask:NSCommandKeyMask];
    [self addItemTo:playMenu title:@"Stop" action:@selector(stopPlayback:) target:controller
      keyEquivalent:@"" modifierMask:0];
    [self addItemTo:playMenu title:@"Return to Library Queue" action:@selector(resumeLibraryQueue:) target:controller
      keyEquivalent:@"p" modifierMask:NSCommandKeyMask|NSShiftKeyMask];
    [playMenu addItem:[NSMenuItem separatorItem]];
    [self addItemTo:playMenu title:@"Previous Track" action:@selector(previousTrack:) target:controller
      keyEquivalent:@"[" modifierMask:NSCommandKeyMask];
    [self addItemTo:playMenu title:@"Next Track" action:@selector(nextTrack:) target:controller
      keyEquivalent:@"]" modifierMask:NSCommandKeyMask];
    [self addItemTo:playMenu title:@"Seek Forward 5s" action:@selector(seekForward:) target:controller
      keyEquivalent:@"" modifierMask:0];
    [self addItemTo:playMenu title:@"Seek Backward 5s" action:@selector(seekBackward:) target:controller
      keyEquivalent:@"" modifierMask:0];
    [playMenu addItem:[NSMenuItem separatorItem]];
    [self addItemTo:playMenu title:@"Toggle Shuffle" action:@selector(toggleShuffle:) target:controller
      keyEquivalent:@"" modifierMask:0];
    [self addItemTo:playMenu title:@"Cycle Repeat Mode" action:@selector(cycleRepeatMode:) target:controller
      keyEquivalent:@"" modifierMask:0];
    [playMenu addItem:[NSMenuItem separatorItem]];
    [self addItemTo:playMenu title:@"Volume Up" action:@selector(volumeUp:) target:controller
      keyEquivalent:@"+" modifierMask:NSCommandKeyMask];
    [self addItemTo:playMenu title:@"Volume Down" action:@selector(volumeDown:) target:controller
      keyEquivalent:@"-" modifierMask:NSCommandKeyMask];
    [self addItemTo:playMenu title:@"Mute" action:@selector(toggleMute:) target:controller
      keyEquivalent:@"m" modifierMask:NSCommandKeyMask];
    [playMenu addItem:[NSMenuItem separatorItem]];
    NSMenu *castMenu = [[[NSMenu alloc] initWithTitle:@"Cast Audio to Device"] autorelease];
    [castMenu setDelegate:(id)controller];
    LMCastPopulateMenu(castMenu, NO, controller,
                       @selector(castToDeviceItem:),
                       @selector(stopCasting:),
                       @selector(openCastingSettings:));
    NSMenuItem *castRoot = [playMenu addItemWithTitle:@"Cast Audio to Device" action:NULL keyEquivalent:@""];
    [castRoot setSubmenu:castMenu];
    [castRoot setEnabled:YES];

    // Library menu
    NSMenu *libMenu = [[[NSMenu alloc] initWithTitle:@"Library"] autorelease];
    [[mainMenu addItemWithTitle:@"Library" action:NULL keyEquivalent:@""] setSubmenu:libMenu];
    [self addItemTo:libMenu title:@"All Songs" action:@selector(menuShowSongs:) target:self
      keyEquivalent:@"1" modifierMask:NSCommandKeyMask];
    [self addItemTo:libMenu title:@"Albums" action:@selector(menuShowAlbums:) target:self
      keyEquivalent:@"2" modifierMask:NSCommandKeyMask];
    [self addItemTo:libMenu title:@"Artists" action:@selector(menuShowArtists:) target:self
      keyEquivalent:@"3" modifierMask:NSCommandKeyMask];
    [self addItemTo:libMenu title:@"Up Next Queue" action:@selector(menuShowQueue:) target:self
      keyEquivalent:@"4" modifierMask:NSCommandKeyMask];
    [libMenu addItem:[NSMenuItem separatorItem]];
    [self addItemTo:libMenu title:@"Rescan Library" action:@selector(rescanLibrary:) target:controller
      keyEquivalent:@"r" modifierMask:NSCommandKeyMask];

    NSMenu *online = [[[NSMenu alloc] initWithTitle:@"Listen"] autorelease];
    [[mainMenu addItemWithTitle:@"Browse" action:NULL keyEquivalent:@""] setSubmenu:online];
    [self addItemTo:online title:@"Listen Now" action:@selector(goHome:) target:controller keyEquivalent:@"0" modifierMask:NSCommandKeyMask];
    [self addItemTo:online title:@"Podcasts" action:@selector(goShows:) target:controller keyEquivalent:@"5" modifierMask:NSCommandKeyMask];
    [self addItemTo:online title:@"Program Guide" action:@selector(goGuide:) target:controller keyEquivalent:@"\\" modifierMask:NSCommandKeyMask];
    [self addItemTo:online title:@"Toggle Live Programs" action:@selector(toggleLive:) target:controller keyEquivalent:@"" modifierMask:0];
    [self addItemTo:online title:@"Toggle Followed Programs" action:@selector(toggleFollowing:) target:controller keyEquivalent:@"" modifierMask:0];
    [self addItemTo:online title:@"Refresh Guide" action:@selector(refreshGuide:) target:controller keyEquivalent:@"" modifierMask:0];
    [self addItemTo:online title:@"Radio" action:@selector(goRadio:) target:controller keyEquivalent:@"6" modifierMask:NSCommandKeyMask];
    [self addItemTo:online title:@"Downloads" action:@selector(goDownloads:) target:controller keyEquivalent:@"7" modifierMask:NSCommandKeyMask];
    [self addItemTo:online title:@"Services" action:@selector(goServices:) target:controller keyEquivalent:@"/" modifierMask:NSCommandKeyMask];
    [self addItemTo:online title:@"Server Libraries" action:@selector(libraries:) target:controller keyEquivalent:@"" modifierMask:0];
    [self addItemTo:online title:@"Previous Server Page" action:@selector(previousPage:) target:controller keyEquivalent:@"" modifierMask:0];
    [self addItemTo:online title:@"Next Server Page" action:@selector(nextPage:) target:controller keyEquivalent:@"" modifierMask:0];
    [self addItemTo:online title:@"Disconnect Server" action:@selector(disconnectServer:) target:controller keyEquivalent:@"" modifierMask:0];
    [self addItemTo:online title:@"Now Playing" action:@selector(nowPlaying:) target:controller keyEquivalent:@";" modifierMask:NSCommandKeyMask];
    [self addItemTo:online title:@"Audiobooks" action:@selector(goBooks:) target:controller keyEquivalent:@"8" modifierMask:NSCommandKeyMask];
    [self addItemTo:online title:@"Add Audiobook…" action:@selector(addBook:) target:controller keyEquivalent:@"" modifierMask:0];
    [self addItemTo:online title:@"Add Audiobook Folder…" action:@selector(addBookFolder:) target:controller keyEquivalent:@"" modifierMask:0];
    [self addItemTo:online title:@"Remove from Shelf" action:@selector(removeBook:) target:controller keyEquivalent:@"" modifierMask:0];
    [self addItemTo:online title:@"Chapters" action:@selector(showChapters:) target:controller keyEquivalent:@"" modifierMask:0];
    [self addItemTo:online title:@"Bookmarks" action:@selector(showBookmarks:) target:controller keyEquivalent:@"9" modifierMask:NSCommandKeyMask];
    [self addItemTo:online title:@"Add Bookmark…" action:@selector(addBookmark:) target:controller keyEquivalent:@"'" modifierMask:NSCommandKeyMask];
    [self addItemTo:online title:@"Delete Bookmark" action:@selector(deleteBookmark:) target:controller keyEquivalent:@"" modifierMask:0];
    [self addItemTo:online title:@"Find Shows or Stations" action:@selector(findSources:) target:controller keyEquivalent:@"g" modifierMask:NSCommandKeyMask];
    [self addItemTo:online title:@"Subscribe, Favorite or Follow" action:@selector(toggleSaved:) target:controller keyEquivalent:@"b" modifierMask:NSCommandKeyMask];
    [self addItemTo:online title:@"Import Podcasts…" action:@selector(importShows:) target:controller keyEquivalent:@"" modifierMask:NSCommandKeyMask];
    [self addItemTo:online title:@"Refresh Show" action:@selector(refreshShow:) target:controller keyEquivalent:@"u" modifierMask:NSCommandKeyMask];
    [self addItemTo:online title:@"Download or Remove Episode" action:@selector(saveEpisode:) target:controller keyEquivalent:@"e" modifierMask:NSCommandKeyMask];
    [self addItemTo:online title:@"Show Notes" action:@selector(episodeNotes:) target:controller keyEquivalent:@"y" modifierMask:NSCommandKeyMask];
    [self addItemTo:online title:@"Auto-download Latest on Refresh" action:@selector(toggleAutomatic:) target:controller keyEquivalent:@"" modifierMask:NSCommandKeyMask];
    [self addItemTo:online title:@"Remove Finished Downloads" action:@selector(toggleCleanup:) target:controller keyEquivalent:@"" modifierMask:NSCommandKeyMask];
    [self addItemTo:online title:@"Cancel Task" action:@selector(cancelSource:) target:controller keyEquivalent:@"." modifierMask:NSCommandKeyMask];
    [playMenu addItem:[NSMenuItem separatorItem]];
    [self addItemTo:playMenu title:@"Transcribe Episode / Chapter" action:@selector(transcribe:) target:controller keyEquivalent:@"t" modifierMask:NSCommandKeyMask];
    [self addItemTo:playMenu title:@"Save Quote to Editor" action:@selector(saveQuote:) target:controller keyEquivalent:@"" modifierMask:0];
    [self addItemTo:playMenu title:@"Summarize in Assistant…" action:@selector(summarizeTranscript:) target:controller keyEquivalent:@"" modifierMask:0];
    [playMenu addItem:[NSMenuItem separatorItem]];
    [self addItemTo:playMenu title:@"Skip Back 15 Seconds" action:@selector(skipBack:) target:controller keyEquivalent:@"," modifierMask:NSCommandKeyMask];
    [self addItemTo:playMenu title:@"Skip Forward 30 Seconds" action:@selector(skipAhead:) target:controller keyEquivalent:@"" modifierMask:NSCommandKeyMask];
    [self addItemTo:playMenu title:@"Cycle Listening Speed" action:@selector(changeSpeed:) target:controller keyEquivalent:@"t" modifierMask:NSCommandKeyMask|NSShiftKeyMask];
    [self addItemTo:playMenu title:@"Sleep at End of Chapter" action:@selector(endChapter:) target:controller keyEquivalent:@"h" modifierMask:NSCommandKeyMask];
    [self addItemTo:playMenu title:@"Sleep Timer (30 Minutes)" action:@selector(sleepTimer:) target:controller keyEquivalent:@"" modifierMask:NSCommandKeyMask];

    // View menu
    NSMenu *viewMenu = [[[NSMenu alloc] initWithTitle:@"View"] autorelease];
    [[mainMenu addItemWithTitle:@"View" action:NULL keyEquivalent:@""] setSubmenu:viewMenu];
    [self addItemTo:viewMenu title:@"Toggle Sidebar" action:@selector(toggleSidebar:) target:controller
      keyEquivalent:@"B" modifierMask:NSCommandKeyMask|NSShiftKeyMask];
    [self addItemTo:viewMenu title:@"Reset Sidebar" action:@selector(resetSidebar:) target:controller
      keyEquivalent:@"" modifierMask:0];
    [self addItemTo:viewMenu title:@"Search Library" action:@selector(focusSearch:) target:controller
      keyEquivalent:@"f" modifierMask:NSCommandKeyMask];
    [self addItemTo:viewMenu title:@"Toggle Track Inspector" action:@selector(toggleInspector:) target:controller
      keyEquivalent:@"i" modifierMask:NSCommandKeyMask];
    [self addItemTo:viewMenu title:@"Cycle Sort Order" action:@selector(cycleSortMode:) target:controller
      keyEquivalent:@"" modifierMask:0];

    NSMenu *queue = [[[NSMenu alloc] initWithTitle:@"Queue"] autorelease];
    [[mainMenu addItemWithTitle:@"Queue" action:NULL keyEquivalent:@""] setSubmenu:queue];
    [self addItemTo:appMenu title:@"Close" action:@selector(closePlayer:) target:controller keyEquivalent:@"w" modifierMask:NSCommandKeyMask];
    [self addItemTo:libMenu title:@"Save Tags" action:@selector(saveInspectorMetadata:) target:controller keyEquivalent:@"s" modifierMask:NSCommandKeyMask];
    [self addItemTo:libMenu title:@"Toggle Favorite" action:@selector(favorite:) target:controller keyEquivalent:@"d" modifierMask:NSCommandKeyMask];
    [self addItemTo:libMenu title:@"Add to Playlist…" action:@selector(addToPlaylist:) target:controller keyEquivalent:@"l" modifierMask:NSCommandKeyMask];
    [self addItemTo:queue title:@"Play All" action:@selector(playAllVisible:) target:controller keyEquivalent:@"" modifierMask:NSCommandKeyMask];
    [self addItemTo:queue title:@"Shuffle All" action:@selector(shuffleAllVisible:) target:controller keyEquivalent:@"" modifierMask:NSCommandKeyMask];
    [self addItemTo:queue title:@"Play Next" action:@selector(playNext:) target:controller keyEquivalent:@"k" modifierMask:NSCommandKeyMask];
    [self addItemTo:queue title:@"Add to Queue" action:@selector(enqueue:) target:controller keyEquivalent:@"j" modifierMask:NSCommandKeyMask];
    [self addItemTo:queue title:@"Move Up" action:@selector(moveUp:) target:controller keyEquivalent:@"" modifierMask:NSCommandKeyMask];
    [self addItemTo:queue title:@"Move Down" action:@selector(moveDown:) target:controller keyEquivalent:@"" modifierMask:NSCommandKeyMask];
    [self addItemTo:queue title:@"Remove from Queue" action:@selector(removeEntry:) target:controller keyEquivalent:@"" modifierMask:NSCommandKeyMask];
    // MusicWindow handles Ctrl+Z before the focused collection. GNUstep's
    // menu lookup otherwise turns Ctrl+Shift+Z into a second Undo.
    [self addItemTo:queue title:@"Undo Queue Change" action:@selector(undoChange:) target:controller keyEquivalent:@"" modifierMask:NSCommandKeyMask];
    [self addItemTo:queue title:@"Redo Queue Change" action:@selector(redoChange:) target:controller keyEquivalent:@"" modifierMask:NSCommandKeyMask|NSShiftKeyMask];
    [self addItemTo:viewMenu title:@"Open Library" action:@selector(showLibrary:) target:controller
      keyEquivalent:@"l" modifierMask:NSCommandKeyMask|NSShiftKeyMask];
    NSMenu *windows=[[[NSMenu alloc] initWithTitle:@"Window"] autorelease];
    [[mainMenu addItemWithTitle:@"Window" action:NULL keyEquivalent:@""] setSubmenu:windows];
    [self addItemTo:windows title:@"Activity" action:@selector(showTransfer:) target:controller keyEquivalent:@"" modifierMask:0];
    [NSApp setMainMenu:mainMenu];
}

- (void)menuShowSongs:(id)sender   { [controller selectSection:LMViewAllSongs]; }
- (void)menuShowAlbums:(id)sender  { [controller selectSection:LMViewAlbums]; }
- (void)menuShowArtists:(id)sender { [controller selectSection:LMViewArtists]; }
- (void)menuShowQueue:(id)sender   { [controller selectSection:LMViewQueue]; }

- (void)applicationDidFinishLaunching:(NSNotification *)note {
    [self loadLumenTheme];
    controller = [[LMMusicController alloc] init];
    [self installMainMenu];
    [controller startApplicationWithFiles:pendingFiles];
    [pendingFiles release]; pendingFiles=nil;
}

- (BOOL)application:(NSApplication *)app openFile:(NSString *)filename {
    if (!controller) {
        if (!pendingFiles) pendingFiles=[NSMutableArray new];
        [pendingFiles addObject:filename];
        return YES;
    }
    return [controller application:app openFile:filename];
}

- (BOOL)lumenOpenURLs:(NSArray *)urls action:(NSString *)action options:(NSDictionary *)options {
    (void)action; (void)options;
    return controller ? [controller openURLs:urls] : NO;
}

- (BOOL)lumenActivateWithOptions:(NSDictionary *)options {
    (void)options;
    if (!controller) return NO;
    [controller raisePlayer:nil];
    return YES;
}

- (NSDictionary *)lumenMCPContext { return [controller lumenMCPContext]; }
- (NSDictionary *)lumenMCPPerform:(NSString *)operation arguments:(NSDictionary *)args {
    return [controller lumenMCPPerform:operation arguments:args];
}

- (BOOL)applicationShouldTerminateAfterLastWindowClosed:(id)app {
    return NO;
}

- (BOOL)lumenPrepareSessionExit { return [controller saveState]; }
- (NSApplicationTerminateReply)applicationShouldTerminate:(NSApplication *)app {
    return [controller saveState] ? NSTerminateNow : NSTerminateCancel;
}

- (void)applicationWillTerminate:(NSNotification *)note {
    [controller shutdown];
}

@end

// GNUstep menu lookup can dispatch Ctrl+P, Ctrl+L or Ctrl+T before their
// shifted variants. Route these player commands before the unshifted actions.
// An unshifted command must come first in the menus for the same reason.
@interface LMListenApplication : NSApplication
@end

@implementation LMListenApplication
- (void)sendEvent:(NSEvent *)event {
    if ([event type]==NSKeyDown && ![self modalWindow] && ![[self keyWindow] attachedSheet]) {
        NSUInteger mods=[event modifierFlags];
        if ((mods&(NSCommandKeyMask|NSControlKeyMask)) && (mods&NSShiftKeyMask) && !(mods&NSAlternateKeyMask)) {
            LMAppDelegate *delegate=(LMAppDelegate *)[self delegate];
            LMMusicController *player=delegate ? delegate->controller : nil;
            NSString *key=[[event charactersIgnoringModifiers] lowercaseString];
            if (player && ([self keyWindow]==player->fileWindow || [self keyWindow]==player->window)) {
                if ([key isEqual:@"l"]) {
                    if (![event isARepeat]) [player showLibrary:self];
                    return;
                }
                if ([key isEqual:@"t"]) {
                    if (![event isARepeat] && [player allowed:@selector(changeSpeed:)]) [player changeSpeed:self];
                    return;
                }
                if ([key isEqual:@"p"]) {
                    if (![event isARepeat]) [player resumeLibraryQueue:self];
                    return;
                }
            }
        }
    }
    [super sendEvent:event];
}
@end

int main(int argc, const char *argv[]) {
    NSAutoreleasePool *pool = [[NSAutoreleasePool alloc] init];
    [[NSUserDefaults standardUserDefaults] registerDefaults:
        [NSDictionary dictionaryWithObject:@"YES" forKey:@"GSSuppressAppIcon"]];
    [LMListenApplication sharedApplication];
    LMAppDelegate *delegate = [[LMAppDelegate alloc] init];
    [NSApp setDelegate:delegate];
    [NSApp run];
    [delegate release];
    [pool drain];
    return 0;
}
