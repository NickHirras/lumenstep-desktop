// SPDX-License-Identifier: GPL-2.0-or-later
#import "LMCalcViews.h"
#import <GNUstepGUI/GSTheme.h>
#import "../kit/LumenMenu.h"

@interface LMCalcAppDelegate : NSObject {
    LMCalcController *controller;
    GSTheme *lumenTheme;
}
@end

@implementation LMCalcAppDelegate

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

- (void)installMainMenu {
    NSMenu *view = LMUtilityMenu(@"Calculator", @"View", NO);
    NSMenu *root = [NSApp mainMenu];
    NSMenu *app = [[root itemAtIndex:0] submenu];
    [[app insertItemWithTitle:@"About Calculator" action:@selector(showAbout:)
                keyEquivalent:@"" atIndex:0] setTarget:controller];
    [app insertItem:[NSMenuItem separatorItem] atIndex:1];

    // Replace generic text selection commands with expression commands.
    NSMenu *edit = [[root itemAtIndex:1] submenu];
    while ([edit numberOfItems]) [edit removeItemAtIndex:0];
    #define COMMAND(menu, title, actionName, key) \
        [[menu addItemWithTitle:title action:@selector(actionName:) keyEquivalent:key] setTarget:controller]
    COMMAND(edit, @"Undo", undo, @"z");
    COMMAND(edit, @"Redo", redo, @"Z");
    [[edit itemWithTitle:@"Redo"] setKeyEquivalentModifierMask:NSCommandKeyMask | NSShiftKeyMask];
    [edit addItem:[NSMenuItem separatorItem]];
    COMMAND(edit, @"Cut", cut, @"x");
    COMMAND(edit, @"Copy", copy, @"c");
    COMMAND(edit, @"Copy Result", copyResult, @"");
    COMMAND(edit, @"Copy Expression", copyExpression, @"C");
    [[edit itemWithTitle:@"Copy Expression"] setKeyEquivalentModifierMask:NSCommandKeyMask | NSShiftKeyMask];
    COMMAND(edit, @"Paste", pasteExpression, @"v");
    COMMAND(edit, @"Select All", selectAll, @"a");
    COMMAND(app, @"Save Calculator State", saveSession, @"s");
    [edit addItem:[NSMenuItem separatorItem]];
    COMMAND(edit, @"Backspace", backspace, @"");
    COMMAND(edit, @"Clear Calculation", clearAll, @"n");
    COMMAND(edit, @"Clear History", clearHistory, @"");

    COMMAND(view, @"Standard", switchToStandard, @"1");
    COMMAND(view, @"Scientific", switchToScientific, @"2");
    [view addItem:[NSMenuItem separatorItem]];
    COMMAND(view, @"Show History", toggleHistory, @"h");
    COMMAND(view, @"Reset History Pane", resetHistoryPane, @"");

    NSMenu *angle = LMSubmenu(root, @"Angle");
    COMMAND(angle, @"Degrees (DEG)", setAngleDegrees, @"");
    COMMAND(angle, @"Radians (RAD)", setAngleRadians, @"");
    COMMAND(angle, @"Gradians (GRAD)", setAngleGradians, @"");

    NSMenu *memory = LMSubmenu(root, @"Memory");
    COMMAND(memory, @"Clear Memory (MC)", memoryClear, @"");
    COMMAND(memory, @"Recall Memory (MR)", memoryRecall, @"");
    COMMAND(memory, @"Add to Memory (M+)", memoryAdd, @"");
    COMMAND(memory, @"Subtract from Memory (M−)", memorySubtract, @"");
    #undef COMMAND
}

- (NSApplicationTerminateReply)applicationShouldTerminate:(NSApplication *)app {
    return [controller prepareToQuit] ? NSTerminateNow : NSTerminateCancel;
}

- (void)applicationDidFinishLaunching:(NSNotification *)note {
    [self loadLumenTheme];
    controller = [[LMCalcController alloc] init];
    [self installMainMenu];
    [controller showWindow];
}

@end

int main(int argc, const char *argv[]) {
    NSAutoreleasePool *pool = [[NSAutoreleasePool alloc] init];
    [[NSUserDefaults standardUserDefaults] registerDefaults:
        [NSDictionary dictionaryWithObject:@"YES" forKey:@"GSSuppressAppIcon"]];
    [NSApplication sharedApplication];
    LMCalcAppDelegate *delegate = [[LMCalcAppDelegate alloc] init];
    [NSApp setDelegate:delegate];
    [NSApp run];
    [delegate release];
    [pool drain];
    return 0;
}
