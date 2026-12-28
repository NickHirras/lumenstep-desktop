// SPDX-License-Identifier: GPL-2.0-or-later
#import "LCWindow.h"
#import <GNUstepGUI/GSTheme.h>
#include <stdlib.h>

@interface LCAppDelegate : NSObject <LCWindowControllerDelegate> {
    LCWindowController *windowController;
    GSTheme *lumenTheme;
    NSMenuItem *itemLegalMoves;
    NSMenuItem *itemCoordinates;
    NSMenuItem *itemPlayWhite;
    NSMenuItem *itemPlayBlack;
    NSMenuItem *diffItems[5];
    NSMenuItem *themeItems[3];
}
@end

@implementation LCAppDelegate

- (void)dealloc {
    [windowController release];
    [lumenTheme release];
    [super dealloc];
}

- (void)loadLumenTheme {
    if ([NSStringFromClass([[GSTheme theme] class]) isEqualToString:@"LumenTheme"]) {
        return;
    }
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
             modifierMask:(NSUInteger)mask
                      tag:(NSInteger)tag {
    NSMenuItem *item = [menu addItemWithTitle:title action:action keyEquivalent:key ?: @""];
    if (target) [item setTarget:target];
    if ([key length] > 0) [item setKeyEquivalentModifierMask:mask];
    [item setTag:tag];
    return item;
}

- (void)installMainMenu {
    NSMenu *mainMenu = [[[NSMenu alloc] initWithTitle:@"Chess"] autorelease];
    NSUInteger cmd = NSCommandKeyMask;
    NSUInteger cmdShift = NSCommandKeyMask | NSShiftKeyMask;

    // Chess menu
    NSMenu *appMenu = [[[NSMenu alloc] initWithTitle:@"Chess"] autorelease];
    [[mainMenu addItemWithTitle:@"Chess" action:NULL keyEquivalent:@""] setSubmenu:appMenu];
    [self addItemTo:appMenu title:@"New Game" action:@selector(menuNewGame:) target:self
      keyEquivalent:@"n" modifierMask:cmd tag:0];
    [self addItemTo:appMenu title:@"New Game Against Computer" action:@selector(menuNewComputer:) target:self
      keyEquivalent:@"" modifierMask:0 tag:0];
    [self addItemTo:appMenu title:@"New Game for Two Players" action:@selector(menuNewTwoPlayer:) target:self
      keyEquivalent:@"" modifierMask:0 tag:0];
    [appMenu addItem:[NSMenuItem separatorItem]];
    [self addItemTo:appMenu title:@"Open Game…" action:@selector(menuOpenGame:) target:self
      keyEquivalent:@"o" modifierMask:cmd tag:0];
    [self addItemTo:appMenu title:@"Save Game…" action:@selector(menuSaveGame:) target:self
      keyEquivalent:@"s" modifierMask:cmd tag:0];
    [appMenu addItem:[NSMenuItem separatorItem]];
    [self addItemTo:appMenu title:@"Copy Position" action:@selector(menuCopyFEN:) target:self
      keyEquivalent:@"c" modifierMask:cmdShift tag:0];
    [self addItemTo:appMenu title:@"Paste Position or Game" action:@selector(menuPasteFEN:) target:self
      keyEquivalent:@"v" modifierMask:cmdShift tag:0];
    [appMenu addItem:[NSMenuItem separatorItem]];
    [self addItemTo:appMenu title:@"Quit Chess" action:@selector(terminate:) target:NSApp
      keyEquivalent:@"q" modifierMask:cmd tag:0];

    // Game menu
    NSMenu *gameMenu = [[[NSMenu alloc] initWithTitle:@"Game"] autorelease];
    [[mainMenu addItemWithTitle:@"Game" action:NULL keyEquivalent:@""] setSubmenu:gameMenu];
    [self addItemTo:gameMenu title:@"Undo Move" action:@selector(menuUndo:) target:self
      keyEquivalent:@"z" modifierMask:cmd tag:0];
    [self addItemTo:gameMenu title:@"Redo Move" action:@selector(menuRedo:) target:self
      keyEquivalent:@"Z" modifierMask:cmdShift tag:0];
    [gameMenu addItem:[NSMenuItem separatorItem]];
    [self addItemTo:gameMenu title:@"Hint" action:@selector(menuHint:) target:self
      keyEquivalent:@"h" modifierMask:cmd tag:0];
    [gameMenu addItem:[NSMenuItem separatorItem]];
    itemPlayWhite = [self addItemTo:gameMenu title:@"Play as White" action:@selector(menuPlayWhite:) target:self
                      keyEquivalent:@"" modifierMask:0 tag:0];
    itemPlayBlack = [self addItemTo:gameMenu title:@"Play as Black" action:@selector(menuPlayBlack:) target:self
                      keyEquivalent:@"" modifierMask:0 tag:0];

    NSMenu *diffMenu = [[[NSMenu alloc] initWithTitle:@"Difficulty"] autorelease];
    [[gameMenu addItemWithTitle:@"Difficulty" action:NULL keyEquivalent:@""] setSubmenu:diffMenu];
    for (int i = 0; i < 5; i++) {
        diffItems[i] = [self addItemTo:diffMenu
                                 title:[LCUCIEngine displayNameForDifficulty:(LCDifficulty)i]
                                action:@selector(menuSelectDifficulty:)
                                target:self
                         keyEquivalent:@""
                          modifierMask:0
                                   tag:i];
    }

    [gameMenu addItem:[NSMenuItem separatorItem]];
    [self addItemTo:gameMenu title:@"Agree Draw" action:@selector(menuOfferDraw:) target:self
      keyEquivalent:@"" modifierMask:0 tag:0];
    [self addItemTo:gameMenu title:@"Resign" action:@selector(menuResign:) target:self
      keyEquivalent:@"" modifierMask:0 tag:0];

    // View menu
    NSMenu *viewMenu = [[[NSMenu alloc] initWithTitle:@"View"] autorelease];
    [[mainMenu addItemWithTitle:@"View" action:NULL keyEquivalent:@""] setSubmenu:viewMenu];
    [self addItemTo:viewMenu title:@"Flip Board" action:@selector(menuFlipBoard:) target:self
      keyEquivalent:@"f" modifierMask:cmd tag:0];
    [viewMenu addItem:[NSMenuItem separatorItem]];
    [self addItemTo:viewMenu title:@"Toggle Moves Pane" action:@selector(menuToggleMoves:) target:self
      keyEquivalent:@"b" modifierMask:cmd tag:0];
    [self addItemTo:viewMenu title:@"Reset Moves Pane" action:@selector(menuResetMoves:) target:self
      keyEquivalent:@"" modifierMask:0 tag:0];
    [viewMenu addItem:[NSMenuItem separatorItem]];
    itemLegalMoves = [self addItemTo:viewMenu title:@"Show Legal Moves" action:@selector(menuToggleLegal:) target:self
                       keyEquivalent:@"" modifierMask:0 tag:0];
    itemCoordinates = [self addItemTo:viewMenu title:@"Show Coordinates" action:@selector(menuToggleCoords:) target:self
                        keyEquivalent:@"" modifierMask:0 tag:0];
    [viewMenu addItem:[NSMenuItem separatorItem]];

    NSMenu *themeMenu = [[[NSMenu alloc] initWithTitle:@"Board Theme"] autorelease];
    [[viewMenu addItemWithTitle:@"Board Theme" action:NULL keyEquivalent:@""] setSubmenu:themeMenu];
    for (int i = 0; i < 3; i++) {
        themeItems[i] = [self addItemTo:themeMenu
                                  title:[LCBoardView displayNameForTheme:(LCBoardTheme)i]
                                 action:@selector(menuSelectTheme:)
                                 target:self
                          keyEquivalent:@""
                           modifierMask:0
                                    tag:i];
    }

    [self addItemTo:gameMenu title:@"Restore Previous Game" action:@selector(menuRestore:) target:self
      keyEquivalent:@"" modifierMask:0 tag:0];
    NSMenu *windows = [[[NSMenu alloc] initWithTitle:@"Window"] autorelease];
    [[mainMenu addItemWithTitle:@"Window" action:NULL keyEquivalent:@""] setSubmenu:windows];
    [self addItemTo:windows title:@"Close Window" action:@selector(performClose:) target:nil
      keyEquivalent:@"w" modifierMask:cmd tag:0];
    [NSApp setMainMenu:mainMenu];
}

- (void)syncMenuStates {
    if (!windowController) return;
    [itemLegalMoves setState:[windowController showLegalMoves] ? NSOnState : NSOffState];
    [itemCoordinates setState:[windowController showCoordinates] ? NSOnState : NSOffState];
    [itemPlayWhite setState:([windowController humanColor] == LCColorWhite) ? NSOnState : NSOffState];
    [itemPlayBlack setState:([windowController humanColor] == LCColorBlack) ? NSOnState : NSOffState];
    for (int i = 0; i < 5; i++) {
        [diffItems[i] setState:((int)[windowController difficulty] == i) ? NSOnState : NSOffState];
    }
    for (int i = 0; i < 3; i++) {
        [themeItems[i] setState:((int)[windowController boardTheme] == i) ? NSOnState : NSOffState];
    }
}

- (BOOL)validateMenuItem:(NSMenuItem *)item {
    if (!windowController) return YES;
    SEL act = [item action];
    if (sel_isEqual(act, @selector(menuRestore:))) return [windowController canRestore];
    if (sel_isEqual(act, @selector(menuUndo:))) return [windowController canUndo];
    if (sel_isEqual(act, @selector(menuRedo:))) return [windowController canRedo];
    if (sel_isEqual(act, @selector(menuHint:))) return [windowController canRequestHint];
    if (sel_isEqual(act, @selector(menuResign:)) || sel_isEqual(act, @selector(menuOfferDraw:))) {
        return [windowController canEndGame];
    }
    return YES;
}

- (void)menuRestore:(id)sender { [windowController restorePrevious:sender]; }
- (void)menuNewGame:(id)sender          { [windowController newGame:sender]; }
- (void)menuNewComputer:(id)sender      { [windowController newComputerGame:sender]; }
- (void)menuNewTwoPlayer:(id)sender     { [windowController newTwoPlayerGame:sender]; }
- (void)menuOpenGame:(id)sender         { [windowController openGamePanel:sender]; }
- (void)menuSaveGame:(id)sender         { [windowController saveGamePanel:sender]; }
- (void)menuCopyFEN:(id)sender          { [windowController copyFEN:sender]; }
- (void)menuPasteFEN:(id)sender         { [windowController pasteFEN:sender]; }
- (void)menuUndo:(id)sender             { [windowController undoMove:sender]; }
- (void)menuRedo:(id)sender             { [windowController redoMove:sender]; }
- (void)menuHint:(id)sender             { [windowController requestHint:sender]; }
- (void)menuPlayWhite:(id)sender        { [windowController setHumanColor:LCColorWhite]; }
- (void)menuPlayBlack:(id)sender        { [windowController setHumanColor:LCColorBlack]; }
- (void)menuSelectDifficulty:(NSMenuItem *)sender {
    [windowController setDifficulty:(LCDifficulty)[sender tag]];
}
- (void)menuOfferDraw:(id)sender        { [windowController offerDraw:sender]; }
- (void)menuResign:(id)sender           { [windowController resignGame:sender]; }
- (void)menuFlipBoard:(id)sender        { [windowController flipBoard:sender]; }
- (void)menuToggleMoves:(id)sender      { [windowController toggleMovesPane:sender]; }
- (void)menuResetMoves:(id)sender       { [windowController resetMovesPane:sender]; }
- (void)menuToggleLegal:(id)sender      { [windowController toggleLegalMoves:sender]; }
- (void)menuToggleCoords:(id)sender     { [windowController toggleCoordinates:sender]; }
- (void)menuSelectTheme:(NSMenuItem *)sender {
    [windowController setBoardTheme:(LCBoardTheme)[sender tag]];
}

- (void)chessWindowDidUpdateState:(LCWindowController *)controller {
    [self syncMenuStates];
}

// ---- Startup Options ----

- (void)applyStartupDefaults {
    NSUserDefaults *defs = [NSUserDefaults standardUserDefaults];

    NSString *modeStr = [defs stringForKey:@"LCMode"];
    if (modeStr) {
        if ([[modeStr lowercaseString] isEqualToString:@"2p"] ||
            [[modeStr lowercaseString] isEqualToString:@"local"]) {
            [windowController setGameMode:LCGameModeTwoPlayer];
        } else if ([[modeStr lowercaseString] isEqualToString:@"computer"]) {
            [windowController setGameMode:LCGameModeComputer];
        }
    }

    NSString *diffStr = [defs stringForKey:@"LCDifficulty"];
    if (diffStr) {
        int d = [diffStr intValue];
        if (d >= 0 && d <= 4) [windowController setDifficulty:(LCDifficulty)d];
    }

    NSString *themeStr = [defs stringForKey:@"LCTheme"];
    if (themeStr) {
        NSString *lt = [themeStr lowercaseString];
        if ([lt isEqualToString:@"walnut"]) [windowController setBoardTheme:LCBoardThemeWalnut];
        else if ([lt isEqualToString:@"sage"]) [windowController setBoardTheme:LCBoardThemeSage];
        else if ([lt isEqualToString:@"slate"]) [windowController setBoardTheme:LCBoardThemeSlate];
    }

    NSString *filePath = [defs stringForKey:@"LCFile"];
    if (!filePath || [filePath length] == 0) {
        NSArray *args = [[NSProcessInfo processInfo] arguments];
        for (NSUInteger i = 1; i < [args count]; i++) {
            NSString *a = [args objectAtIndex:i];
            if ([a hasPrefix:@"-"]) { i++; continue; }
            NSString *ext = [[a pathExtension] lowercaseString];
            if ([ext isEqualToString:@"pgn"] || [ext isEqualToString:@"fen"]) {
                filePath = a;
                break;
            }
        }
    }
    if ([filePath length]) [windowController openGameFile:filePath];
}

- (void)applicationDidFinishLaunching:(NSNotification *)note {
    [self loadLumenTheme];
    [self installMainMenu];
    windowController = [[LCWindowController alloc] initWithDelegate:self];
    [self applyStartupDefaults];
    [self syncMenuStates];
    [windowController showWindow];
}

- (NSApplicationTerminateReply)applicationShouldTerminate:(id)app {
    return [windowController prepareClose] ? NSTerminateNow : NSTerminateCancel;
}

- (void)applicationWillTerminate:(NSNotification *)note {
    [windowController shutdown];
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
