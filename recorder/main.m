// SPDX-License-Identifier: GPL-2.0-or-later
#import "LRViews.h"
#import <GNUstepGUI/GSTheme.h>

@interface LRRecorderAppDelegate : NSObject {
    LRStore *store;
    LRRecorderController *controller;
    GSTheme *lumenTheme;
}
@end

@implementation LRRecorderAppDelegate

- (void)dealloc {
    [controller release];
    [store release];
    [lumenTheme release];
    [super dealloc];
}

- (void)loadLumenTheme {
    NSFileManager *fm = [NSFileManager defaultManager];
    NSString *bundleParent = [[[NSBundle mainBundle] bundlePath] stringByDeletingLastPathComponent];
    NSString *grandParent = [bundleParent stringByDeletingLastPathComponent];
    NSArray *candidates = [NSArray arrayWithObjects:
        [[NSUserDefaults standardUserDefaults] stringForKey:@"GSTheme"] ?: @"",
        @"/usr/lib/lumenstep/work/build/Lumen.theme",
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
                      key:(NSString *)key
                     mask:(NSUInteger)mask {
    NSMenuItem *item = [menu addItemWithTitle:title action:action keyEquivalent:(key ?: @"")];
    if (target) [item setTarget:target];
    if ([key length]) [item setKeyEquivalentModifierMask:mask];
    return item;
}

- (void)installMainMenu {
    // Standard HIG menu order: Recorder · File · Edit · Recording · Playback · Window · Help
    NSMenu *root = [[[NSMenu alloc] initWithTitle:@"Recorder"] autorelease];

    // 1. Recorder
    NSMenu *appMenu = [[[NSMenu alloc] initWithTitle:@"Recorder"] autorelease];
    [[root addItemWithTitle:@"Recorder" action:NULL keyEquivalent:@""] setSubmenu:appMenu];
    [self addItemTo:appMenu title:@"About Recorder" action:@selector(showAbout:) target:controller
                key:@"" mask:0];
    [appMenu addItem:[NSMenuItem separatorItem]];
    [self addItemTo:appMenu title:@"Quit Recorder" action:@selector(terminate:) target:NSApp
                key:@"q" mask:NSCommandKeyMask];

    // 2. File
    NSMenu *fileMenu = [[[NSMenu alloc] initWithTitle:@"File"] autorelease];
    [[root addItemWithTitle:@"File" action:NULL keyEquivalent:@""] setSubmenu:fileMenu];
    [self addItemTo:fileMenu title:@"New Recording" action:@selector(startNewRecording:) target:controller
                key:@"n" mask:NSCommandKeyMask];
    [fileMenu addItem:[NSMenuItem separatorItem]];
    [self addItemTo:fileMenu title:@"Open in Editor" action:@selector(openTranscriptInEditor:) target:controller
                key:@"e" mask:NSCommandKeyMask];
    [self addItemTo:fileMenu title:@"Save Transcript…" action:@selector(exportMarkdown:) target:controller
                key:@"E" mask:NSCommandKeyMask | NSShiftKeyMask];
    [self addItemTo:fileMenu title:@"Add to Notes" action:@selector(addToNotes:) target:controller
                key:@"N" mask:NSCommandKeyMask | NSShiftKeyMask];
    [self addItemTo:fileMenu title:@"Add to Notes with Transcript" action:@selector(addWithTranscriptToNotes:) target:controller
                key:@"" mask:0];
    [self addItemTo:fileMenu title:@"Summarize in Assistant…" action:@selector(summarizeInAssistant:) target:controller
                key:@"A" mask:NSCommandKeyMask | NSShiftKeyMask];
    [self addItemTo:fileMenu title:@"Keep on Desktop" action:@selector(keepOnDesktop:) target:controller
                key:@"" mask:0];
    [fileMenu addItem:[NSMenuItem separatorItem]];
    [self addItemTo:fileMenu title:@"Delete Recording" action:@selector(deleteSelectedRecording:) target:controller
                key:@"" mask:0];
    [fileMenu addItem:[NSMenuItem separatorItem]];
    [self addItemTo:fileMenu title:@"Close Window" action:@selector(performClose:) target:nil
                key:@"w" mask:NSCommandKeyMask];

    // 3. Edit
    NSMenu *editMenu = [[[NSMenu alloc] initWithTitle:@"Edit"] autorelease];
    [[root addItemWithTitle:@"Edit" action:NULL keyEquivalent:@""] setSubmenu:editMenu];
    [self addItemTo:editMenu title:@"Copy Transcript" action:@selector(copyTranscript:) target:controller
                key:@"C" mask:NSCommandKeyMask | NSShiftKeyMask];
    [self addItemTo:editMenu title:@"Copy Selected Line" action:@selector(copySelectedSegment:) target:controller
                key:@"c" mask:NSCommandKeyMask];
    [self addItemTo:editMenu title:@"Rename Recording…" action:@selector(beginRenameRecording:) target:controller
                key:@"" mask:0];
    [editMenu addItem:[NSMenuItem separatorItem]];
    [self addItemTo:editMenu title:@"Find…" action:@selector(focusSearch:) target:controller
                key:@"f" mask:NSCommandKeyMask];

    // 4. Recording
    NSMenu *recMenu = [[[NSMenu alloc] initWithTitle:@"Recording"] autorelease];
    [[root addItemWithTitle:@"Recording" action:NULL keyEquivalent:@""] setSubmenu:recMenu];
    [self addItemTo:recMenu title:@"Start Recording" action:@selector(startNewRecording:) target:controller
                key:@"r" mask:NSCommandKeyMask];
    [self addItemTo:recMenu title:@"Pause Recording" action:@selector(pauseOrResumeRecording:) target:controller
                key:@"" mask:0];
    [self addItemTo:recMenu title:@"Stop Recording" action:@selector(stopRecording:) target:controller
                key:@"." mask:NSCommandKeyMask];
    [self addItemTo:recMenu title:@"Make Transcript" action:@selector(makeTranscript:) target:controller
                key:@"" mask:0];
    [recMenu addItem:[NSMenuItem separatorItem]];
    [self addItemTo:recMenu title:@"Microphone" action:@selector(selectSourceMicrophone:) target:controller
                key:@"1" mask:NSCommandKeyMask];
    [self addItemTo:recMenu title:@"System Audio" action:@selector(selectSourceSystemAudio:) target:controller
                key:@"2" mask:NSCommandKeyMask];
    [self addItemTo:recMenu title:@"Meeting" action:@selector(selectSourceMeeting:) target:controller
                key:@"3" mask:NSCommandKeyMask];

    // 5. Playback
    NSMenu *playMenu = [[[NSMenu alloc] initWithTitle:@"Playback"] autorelease];
    [[root addItemWithTitle:@"Playback" action:NULL keyEquivalent:@""] setSubmenu:playMenu];
    [self addItemTo:playMenu title:@"Play / Pause" action:@selector(togglePlayPause:) target:controller
                key:@"" mask:0];
    [self addItemTo:playMenu title:@"Stop Playback" action:@selector(stopPlayback:) target:controller
                key:@"" mask:0];
    [playMenu addItem:[NSMenuItem separatorItem]];
    [self addItemTo:playMenu title:@"Skip Back 15 Seconds" action:@selector(skipBackward15:) target:controller
                key:@"[" mask:NSCommandKeyMask];
    [self addItemTo:playMenu title:@"Skip Forward 15 Seconds" action:@selector(skipForward15:) target:controller
                key:@"]" mask:NSCommandKeyMask];
    [self addItemTo:playMenu title:@"Jump to Beginning" action:@selector(jumpToBeginning:) target:controller
                key:@"" mask:0];

    // 6. Window
    NSMenu *winMenu = [[[NSMenu alloc] initWithTitle:@"Window"] autorelease];
    [[root addItemWithTitle:@"Window" action:NULL keyEquivalent:@""] setSubmenu:winMenu];
    [self addItemTo:winMenu title:@"Minimize" action:@selector(performMiniaturize:) target:nil
                key:@"" mask:0];
    [self addItemTo:winMenu title:@"Recorder" action:@selector(lumenActivateWithOptions:) target:controller
                key:@"" mask:0];

    // 7. Help
    NSMenu *helpMenu = [[[NSMenu alloc] initWithTitle:@"Help"] autorelease];
    [[root addItemWithTitle:@"Help" action:NULL keyEquivalent:@""] setSubmenu:helpMenu];
    [self addItemTo:helpMenu title:@"Recorder Shortcuts" action:@selector(showHelp:) target:controller
                key:@"" mask:0];

    [NSApp setMainMenu:root];
    [NSApp setWindowsMenu:winMenu];
}

- (void)applicationDidFinishLaunching:(NSNotification *)note {
    (void)note;
    [[LMLifetime shared] handleTerminationOnMainThread];
    [self loadLumenTheme];

    store = [[LRStore alloc] initWithDataDirectory:nil];
    controller = [[LRRecorderController alloc] initWithStore:store headless:NO];
    [self installMainMenu];
    [controller showWindow];

    NSArray *args = [[NSProcessInfo processInfo] arguments];
    [controller applyCommandLineArguments:args];

    for (NSUInteger i = 1; i < [args count]; i++) {
        NSString *a = [args objectAtIndex:i];
        if ([a isEqualToString:@"-StartRecordingOnLaunch"]) {
            [controller startNewRecording:nil];
            break;
        }
    }
}

- (BOOL)application:(NSApplication *)app openFile:(NSString *)filename {
    (void)app;
    if (!controller || ![filename length]) return NO;
    [controller lumenOpenURLs:[NSArray arrayWithObject:filename] action:nil options:nil];
    return YES;
}

- (BOOL)applicationShouldHandleReopen:(NSApplication *)app hasVisibleWindows:(BOOL)visible {
    (void)app;
    if (!visible) [controller showWindow];
    return YES;
}

- (void)lumenOpenURLs:(NSArray *)urls action:(NSString *)action options:(NSDictionary *)options {
    [controller lumenOpenURLs:urls action:action options:options];
}

- (void)lumenActivateWithOptions:(NSDictionary *)options {
    [controller lumenActivateWithOptions:options];
}

- (NSDictionary *)lumenMCPContext {
    return controller ? [controller lumenMCPContext] : nil;
}

- (NSDictionary *)lumenMCPPerform:(NSString *)op arguments:(NSDictionary *)args {
    if (!controller) {
        return [NSDictionary dictionaryWithObjectsAndKeys:
            [NSNumber numberWithBool:NO], @"ok",
            @"Recorder controller is not initialized.", @"error",
            nil];
    }
    return [controller lumenMCPPerform:op arguments:args];
}

- (BOOL)applicationShouldTerminateAfterLastWindowClosed:(id)app {
    (void)app;
    // LMLifetime owns last-window exit so active background recordings stay
    // controllable in Activities while closing an idle window exits cleanly.
    return NO;
}

- (NSApplicationTerminateReply)applicationShouldTerminate:(NSApplication *)app {
    (void)app;
    if ([[controller capture] isActive]) {
        [controller stopRecording:nil];
    }
    [controller prepareForSessionExit];
    LRReleaseMicPrivacyLease();
    return NSTerminateNow;
}

- (BOOL)lumenPrepareSessionExit {
    return controller ? [controller prepareForSessionExit] : YES;
}

@end

int main(int argc, const char *argv[]) {
    (void)argc;
    (void)argv;
    NSAutoreleasePool *pool = [[NSAutoreleasePool alloc] init];
    [[NSUserDefaults standardUserDefaults] registerDefaults:
        [NSDictionary dictionaryWithObject:@"YES" forKey:@"GSSuppressAppIcon"]];
    [NSApplication sharedApplication];
    LRRecorderAppDelegate *delegate = [[LRRecorderAppDelegate alloc] init];
    [NSApp setDelegate:delegate];
    [NSApp run];
    LRReleaseMicPrivacyLease();
    [delegate release];
    [pool drain];
    return 0;
}
