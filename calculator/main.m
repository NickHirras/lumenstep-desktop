// SPDX-License-Identifier: GPL-2.0-or-later
#import "LMCalcViews.h"
#import <GNUstepGUI/GSTheme.h>
#include <stdlib.h>

@interface LMCalcAppDelegate : NSObject {
    LMCalcController *controller;
    GSTheme *lumenTheme;
    NSMenuItem *stdItem;
    NSMenuItem *sciItem;
    NSMenuItem *histItem;
    NSMenuItem *degItem;
    NSMenuItem *radItem;
    NSMenuItem *gradItem;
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
    NSMenu *mainMenu = [[[NSMenu alloc] initWithTitle:@"Calculator"] autorelease];

    // Calculator menu
    NSMenu *appMenu = [[[NSMenu alloc] initWithTitle:@"Calculator"] autorelease];
    [[mainMenu addItemWithTitle:@"Calculator" action:NULL keyEquivalent:@""] setSubmenu:appMenu];
    [self addItemTo:appMenu title:@"About Calculator" action:@selector(showAbout:) target:controller
      keyEquivalent:@"" modifierMask:0];
    [appMenu addItem:[NSMenuItem separatorItem]];
    [self addItemTo:appMenu title:@"Clear Calculation" action:@selector(clearAll:) target:controller
      keyEquivalent:@"n" modifierMask:NSCommandKeyMask];
    [appMenu addItem:[NSMenuItem separatorItem]];
    [self addItemTo:appMenu title:@"Quit Calculator" action:@selector(terminate:) target:NSApp
      keyEquivalent:@"q" modifierMask:NSCommandKeyMask];

    // Edit menu
    NSMenu *editMenu = [[[NSMenu alloc] initWithTitle:@"Edit"] autorelease];
    [[mainMenu addItemWithTitle:@"Edit" action:NULL keyEquivalent:@""] setSubmenu:editMenu];
    [self addItemTo:editMenu title:@"Copy Result" action:@selector(copyResult:) target:controller
      keyEquivalent:@"c" modifierMask:NSCommandKeyMask];
    [self addItemTo:editMenu title:@"Copy Expression" action:@selector(copyExpression:) target:controller
      keyEquivalent:@"C" modifierMask:NSCommandKeyMask | NSShiftKeyMask];
    [self addItemTo:editMenu title:@"Paste" action:@selector(pasteExpression:) target:controller
      keyEquivalent:@"v" modifierMask:NSCommandKeyMask];
    [editMenu addItem:[NSMenuItem separatorItem]];
    [self addItemTo:editMenu title:@"Backspace" action:@selector(backspace:) target:controller
      keyEquivalent:@"" modifierMask:0];
    [self addItemTo:editMenu title:@"Clear History" action:@selector(clearHistory:) target:controller
      keyEquivalent:@"" modifierMask:0];

    // View menu
    NSMenu *viewMenu = [[[NSMenu alloc] initWithTitle:@"View"] autorelease];
    [[mainMenu addItemWithTitle:@"View" action:NULL keyEquivalent:@""] setSubmenu:viewMenu];
    stdItem = [self addItemTo:viewMenu title:@"Standard" action:@selector(switchToStandard:) target:controller
                keyEquivalent:@"1" modifierMask:NSCommandKeyMask];
    sciItem = [self addItemTo:viewMenu title:@"Scientific" action:@selector(switchToScientific:) target:controller
                keyEquivalent:@"2" modifierMask:NSCommandKeyMask];
    [viewMenu addItem:[NSMenuItem separatorItem]];
    histItem = [self addItemTo:viewMenu title:@"Show History" action:@selector(toggleHistory:) target:controller
                 keyEquivalent:@"h" modifierMask:NSCommandKeyMask];

    // Angle menu
    NSMenu *angleMenu = [[[NSMenu alloc] initWithTitle:@"Angle"] autorelease];
    [[mainMenu addItemWithTitle:@"Angle" action:NULL keyEquivalent:@""] setSubmenu:angleMenu];
    degItem = [self addItemTo:angleMenu title:@"Degrees (DEG)" action:@selector(setAngleDegrees:) target:controller
                keyEquivalent:@"" modifierMask:0];
    radItem = [self addItemTo:angleMenu title:@"Radians (RAD)" action:@selector(setAngleRadians:) target:controller
                keyEquivalent:@"" modifierMask:0];
    gradItem = [self addItemTo:angleMenu title:@"Gradians (GRAD)" action:@selector(setAngleGradians:) target:controller
                 keyEquivalent:@"" modifierMask:0];

    // Memory menu
    NSMenu *memMenu = [[[NSMenu alloc] initWithTitle:@"Memory"] autorelease];
    [[mainMenu addItemWithTitle:@"Memory" action:NULL keyEquivalent:@""] setSubmenu:memMenu];
    [self addItemTo:memMenu title:@"Memory Clear (MC)" action:@selector(memoryClear:) target:controller
      keyEquivalent:@"" modifierMask:0];
    [self addItemTo:memMenu title:@"Memory Recall (MR)" action:@selector(memoryRecall:) target:controller
      keyEquivalent:@"" modifierMask:0];
    [self addItemTo:memMenu title:@"Memory Add (M+)" action:@selector(memoryAdd:) target:controller
      keyEquivalent:@"" modifierMask:0];
    [self addItemTo:memMenu title:@"Memory Subtract (M−)" action:@selector(memorySubtract:) target:controller
      keyEquivalent:@"" modifierMask:0];

    [NSApp setMainMenu:mainMenu];
}

- (BOOL)validateMenuItem:(NSMenuItem *)item {
    if (item == stdItem) [item setState:([controller mode] == LMCalcModeStandard) ? NSOnState : NSOffState];
    else if (item == sciItem) [item setState:([controller mode] == LMCalcModeScientific) ? NSOnState : NSOffState];
    else if (item == histItem) [item setState:[controller showHistory] ? NSOnState : NSOffState];
    else if (item == degItem) [item setState:([[controller engine] angleType] == DEGREE) ? NSOnState : NSOffState];
    else if (item == radItem) [item setState:([[controller engine] angleType] == RADIAN) ? NSOnState : NSOffState];
    else if (item == gradItem) [item setState:([[controller engine] angleType] == GRADIENT) ? NSOnState : NSOffState];
    return YES;
}

- (void)applicationDidFinishLaunching:(NSNotification *)note {
    [self loadLumenTheme];
    controller = [[LMCalcController alloc] init];
    [self installMainMenu];
    [controller showWindow];
}

- (BOOL)applicationShouldTerminateAfterLastWindowClosed:(id)app {
    return YES;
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
