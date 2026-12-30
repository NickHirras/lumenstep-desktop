// SPDX-License-Identifier: GPL-2.0-or-later
#import "LTWindow.h"
#import <GNUstepGUI/GSTheme.h>
#include <stdlib.h>
#include <unistd.h>
#import "LTBridge.h"
#import "LTManager.h"
#import "LTSession.h"
#import "LTWorkspace.h"
#import "LTSessionStore.h"
#import "LTContainers.h"
#import "../kit/LumenForm.h"
#import "../kit/LumenLifetime.h"

@interface LTAppDelegate : NSObject {
    NSMutableArray *windows;
    LTWindowController *lastActive; // unretained, and only while in `windows`
    NSString *pendingPrompt;
    NSUInteger promptAttempts;
    GSTheme *lumenTheme;
    NSMenu *tabsMenu;
    BOOL awaitingQuitConfirm;
    LTManager *manager;
    LTWorkspace *workspace;
    LTContainers *containers;
    NSTimer *refresh;
    BOOL askingSessions;
    NSTask *lingerTask;
    NSMenuItem *lingerItem;
    NSString *cliProgram;
    NSArray *cliArguments;
    NSString *cliDirectory;
    NSString *cliTitle;
    BOOL cliHold;
    NSString *cliTerminal;
}
- (void)configureCommand:(NSString *)program
               arguments:(NSArray *)args
               directory:(NSString *)cwd
                   title:(NSString *)title
                    hold:(BOOL)hold;
- (void)configureTerminalToShow:(NSString *)path;
- (void)newWindow:(id)sender;
- (void)rebuildTabsMenu;
- (void)refreshSessions:(NSTimer *)timer;
- (void)lingerDone:(NSNotification *)note;
- (NSString *)outputOf:(LTTerminalView *)view lines:(NSUInteger)lines truncated:(BOOL *)truncated;
- (void)assistantUnavailable;
@end

@implementation LTAppDelegate

- (id)init {
    self = [super init];
    if (!self) return nil;
    windows = [[NSMutableArray alloc] init];
    return self;
}

- (void)dealloc {
    [pendingPrompt release];
    [cliProgram release];
    [cliArguments release];
    [cliDirectory release];
    [cliTitle release];
    [cliTerminal release];
    [containers release];
    [manager release];
    [workspace release];
    [windows release];
    [lumenTheme release];
    [tabsMenu release];
    [super dealloc];
}

- (void)configureCommand:(NSString *)program
               arguments:(NSArray *)args
               directory:(NSString *)cwd
                   title:(NSString *)title
                    hold:(BOOL)hold {
    [cliProgram release]; cliProgram = [program copy];
    [cliArguments release]; cliArguments = [args copy];
    [cliDirectory release]; cliDirectory = [cwd copy];
    [cliTitle release]; cliTitle = [title copy];
    cliHold = hold;
}

- (void)configureTerminalToShow:(NSString *)path {
    [cliTerminal release]; cliTerminal = [path copy];
}

- (void)loadLumenTheme {
    // The launcher passes -GSTheme. Activating it twice recursively installs its cell overrides.
    if ([NSStringFromClass([[GSTheme theme] class]) isEqualToString:@"LumenTheme"]) return;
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
    containers = [[LTContainers alloc] initWithTarget:self action:@selector(newTabInContainer:)];
    [containers keepItemIn:appMenu atIndex:1];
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
    [self addItemTo:editMenu title:@"Confirm Multiline Paste" action:@selector(toggleConfirmMultilinePaste:) target:self
      keyEquivalent:@"" modifierMask:0];
    [editMenu addItem:[NSMenuItem separatorItem]];
    [self addItemTo:editMenu title:@"Find…" action:@selector(toggleFindBar:) target:self
      keyEquivalent:@"F" modifierMask:ctrlShift];
    [self addItemTo:editMenu title:@"Find Next" action:@selector(findNext:) target:self
      keyEquivalent:@"" modifierMask:0];
    [self addItemTo:editMenu title:@"Find Previous" action:@selector(findPrevious:) target:self
      keyEquivalent:@"G" modifierMask:ctrlShift];
    [editMenu addItem:[NSMenuItem separatorItem]];
    [self addItemTo:editMenu title:@"Clear Earlier Output" action:@selector(clearScrollback:) target:self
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

    NSMenu *sessions = [[[NSMenu alloc] initWithTitle:@"Sessions"] autorelease];
    [[mainMenu addItemWithTitle:@"Sessions" action:NULL keyEquivalent:@""] setSubmenu:sessions];
    [self addItemTo:sessions title:@"Running Sessions…" action:@selector(showSessions:) target:self keyEquivalent:@"M" modifierMask:ctrlShift];
    [self addItemTo:sessions title:@"Resume Last Session" action:@selector(resumeLastSession:) target:self keyEquivalent:@"R" modifierMask:ctrlShift];
    [sessions addItem:[NSMenuItem separatorItem]];
    [self addItemTo:sessions title:@"Split Right" action:@selector(splitRight:) target:self keyEquivalent:@"D" modifierMask:ctrlShift];
    [self addItemTo:sessions title:@"Split Below" action:@selector(splitBelow:) target:self keyEquivalent:@"E" modifierMask:ctrlShift];
    [self addItemTo:sessions title:@"Next Pane" action:@selector(nextPane:) target:self keyEquivalent:@"P" modifierMask:ctrlShift];
    [self addItemTo:sessions title:@"Close Pane" action:@selector(closePane:) target:self keyEquivalent:@"X" modifierMask:ctrlShift];
    [sessions addItem:[NSMenuItem separatorItem]];
    [self addItemTo:sessions title:@"Save Workspace…" action:@selector(saveWorkspace:) target:self keyEquivalent:@"S" modifierMask:ctrlShift];
    [self addItemTo:sessions title:@"Open Workspace…" action:@selector(openWorkspace:) target:self keyEquivalent:@"O" modifierMask:ctrlShift];
    [sessions addItem:[NSMenuItem separatorItem]];
    [self addItemTo:sessions title:@"Ask Assistant About Recent Output…" action:@selector(askAssistant:) target:self keyEquivalent:@"A" modifierMask:ctrlShift];
    if (getenv("LUMEN_INSTALLED") && !access("/usr/bin/loginctl", X_OK) && !access("/usr/bin/systemd-run", X_OK)) {
        NSMenuItem *toggle = [self addItemTo:sessions title:@"Keep Sessions After Logout" action:@selector(toggleLogout:) target:self keyEquivalent:@"" modifierMask:0];
        [toggle setState:[[NSUserDefaults standardUserDefaults] boolForKey:@"LTKeepAfterLogout"] ? NSOnState : NSOffState];
    }
    [NSApp setMainMenu:mainMenu];
}

- (LTWindowController *)activeController {
    NSWindow *kw = [NSApp keyWindow] ?: [NSApp mainWindow];
    for (LTWindowController *ctrl in windows) {
        if ([ctrl window] == kw) return ctrl;
    }
    // Another app has the focus. Use the Terminal window that had it last.
    return lastActive ?: [windows firstObject];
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
    [self addItemTo:tabsMenu title:@"Search Tabs…" action:@selector(searchTabs:) target:self
        keyEquivalent:@"L" modifierMask:NSCommandKeyMask|NSShiftKeyMask];
    [self addItemTo:tabsMenu title:@"Move Tab Left" action:@selector(moveLeft:) target:self keyEquivalent:@"" modifierMask:0];
    [self addItemTo:tabsMenu title:@"Move Tab Right" action:@selector(moveRight:) target:self keyEquivalent:@"" modifierMask:0];
    [self addItemTo:tabsMenu title:@"Move Tab to New Window" action:@selector(detachTab:) target:self keyEquivalent:@"" modifierMask:0];
    NSArray *tabs = [ctrl tabs];
    if ([tabs count] > 0) {
        [tabsMenu addItem:[NSMenuItem separatorItem]];
        NSInteger active = [ctrl activeIndex];
        for (NSUInteger i = 0; i < [tabs count]; i++) {
            LTTerminalTab *tab = [tabs objectAtIndex:i];
            NSString *label = [tab displayTitle];
            NSMenuItem *item = [tabsMenu addItemWithTitle:label
                                                   action:@selector(menuSelectTab:)
                                            keyEquivalent:@""];
            [item setTarget:self];
            [item setRepresentedObject:tab];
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

- (NSArray *)allTerminalViews {
    NSMutableArray *views = [NSMutableArray array];
    for (LTWindowController *ctrl in windows) [views addObjectsFromArray:[ctrl allTerminalViews]];
    return views;
}

- (void)detachAllSessions {
    for (LTTerminalView *view in [self allTerminalViews]) [view detachShell];
}

- (void)splitRight:(id)sender { [[self activeController] splitRight:sender]; }
- (void)splitBelow:(id)sender { [[self activeController] splitBelow:sender]; }
- (void)nextPane:(id)sender { [[self activeController] nextPane:sender]; }
- (void)closePane:(id)sender { [[self activeController] closePane:sender]; }

- (void)showSessions:(id)sender {
    if (!manager) manager = [[LTManager alloc] initWithDelegate:self];
    [manager show:sender];
}

- (void)openSession:(NSString *)sid host:(NSString *)host directory:(NSString *)cwd {
    if (sid) {
        for (LTWindowController *ctrl in windows) {
            for (LTTerminalTab *tab in [ctrl tabs]) {
                for (LTTerminalView *view in [tab allTerminalViews]) {
                    if (![view hasExited] && [[view sessionID] isEqual:sid] &&
                        [([view sessionHost] ?: @"") isEqual:(host ?: @"")]) {
                        [ctrl selectTabAtIndex:[[ctrl tabs] indexOfObject:tab]];
                        [[ctrl window] makeKeyAndOrderFront:nil];
                        [[ctrl window] makeFirstResponder:view];
                        return;
                    }
                }
            }
        }
    }
    LTWindowController *ctrl = [self activeController];
    if (!ctrl) {
        ctrl = [[[LTWindowController alloc] initWithDelegate:self] autorelease];
        [windows addObject:ctrl];
    }
    [ctrl openSession:sid host:host directory:cwd];
    [[ctrl window] makeKeyAndOrderFront:nil];
}

- (void)session:(NSString *)sid host:(NSString *)host didRename:(NSString *)name {
    for (LTTerminalView *view in [self allTerminalViews])
        if ([[view sessionID] isEqual:sid] && [([view sessionHost] ?: @"") isEqual:(host ?: @"")])
            [view updateSessionInfo:[NSDictionary dictionaryWithObject:name forKey:@"customName"]];
}

- (void)resumeLastSession:(id)sender {
    NSDictionary *latest = [[LTSessionStore sessionsForHost:nil error:NULL] firstObject];
    if (latest && ![[latest objectForKey:@"attached"] boolValue])
        [self openSession:[latest objectForKey:@"id"] host:nil directory:nil];
    else [self showSessions:sender];
}

- (NSArray *)windowLayouts {
    NSMutableArray *layouts = [NSMutableArray array];
    for (LTWindowController *ctrl in windows)
        if ([[ctrl tabs] count]) [layouts addObject:[ctrl workspaceLayout]];
    return layouts;
}

- (void)restoreLayouts:(NSArray *)layouts reconnect:(BOOL)reconnect {
    for (NSDictionary *layout in layouts) {
        LTWindowController *ctrl = [[[LTWindowController alloc] initWithDelegate:self] autorelease];
        [windows addObject:ctrl];
        [ctrl restoreWorkspaceLayout:layout reconnect:reconnect];
        [ctrl showWindow];
    }
    [self rebuildTabsMenu];
}

- (void)saveWorkspace:(id)sender { [workspace showSaving:YES]; }
- (void)openWorkspace:(id)sender { [workspace showSaving:NO]; }

- (void)sessionsKnown:(NSArray *)found {
    askingSessions = NO;
    for (LTTerminalView *view in [self allTerminalViews])
        if ([view needsSessionInfo])
            for (NSDictionary *info in found)
                if ([[info objectForKey:@"id"] isEqual:[view sessionID]]) [view updateSessionInfo:info];
}

// The session server can be slow to answer on a busy computer. Typing goes on meanwhile.
- (void)askSessions:(id)unused {
    (void)unused;
    NSAutoreleasePool *pool = [NSAutoreleasePool new];
    NSArray *found = [LTSessionStore sessionsForHost:nil error:NULL];
    [self performSelectorOnMainThread:@selector(sessionsKnown:) withObject:found waitUntilDone:NO];
    [pool drain];
}

// The timer asks on a thread. Assistant's calls need the answer now and pass no timer.
- (void)refreshSessions:(NSTimer *)timer {
    [workspace checkpoint:[self windowLayouts]];
    // Query the server only while a newly attached client still needs its shell PID.
    BOOL pending = NO;
    for (LTTerminalView *view in [self allTerminalViews]) {
        if ([view needsSessionInfo]) pending = YES;
        else [view checkForegroundJob];
    }
    if (!pending) return;
    if (!timer) {
        [self sessionsKnown:[LTSessionStore sessionsForHost:nil error:NULL]];
    } else if (!askingSessions) {
        askingSessions = YES;
        [NSThread detachNewThreadSelector:@selector(askSessions:) toTarget:self withObject:nil];
    }
}

- (void)toggleLogout:(NSMenuItem *)sender {
    if (lingerTask) return;
    NSUserDefaults *defaults = [NSUserDefaults standardUserDefaults];
    if ([defaults boolForKey:@"LTKeepAfterLogout"]) {
        [defaults setBool:NO forKey:@"LTKeepAfterLogout"];
        [sender setState:NSOffState];
        NSRunAlertPanel(@"New sessions will end when you log out",
            @"Sessions that are open now stay as they are. Other programs that run in the background for your account may still go on after you log out.",
            @"OK", nil, nil);
        return;
    }
    if (NSRunAlertPanel(@"Keep sessions after logout?",
        @"Your commands go on running after you log out, and you can return to them from the Sessions menu. Other background programs of your account may then also start with the computer and go on after you log out. This begins once all sessions that are open now have ended. Restarting the computer ends running commands.",
        @"Cancel", @"Keep Sessions", nil) != NSAlertAlternateReturn) return;
    lingerItem = [sender retain];
    lingerTask = [NSTask new];
    [lingerTask setLaunchPath:@"/usr/bin/timeout"];
    [lingerTask setArguments:[NSArray arrayWithObjects:@"-k", @"1", @"60", @"/usr/bin/loginctl", @"enable-linger", nil]];
    [[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(lingerDone:)
        name:NSTaskDidTerminateNotification object:lingerTask];
    @try { [lingerTask launch]; }
    @catch (NSException *exception) { [self lingerDone:nil]; }
}

- (void)lingerDone:(NSNotification *)note {
    [[NSNotificationCenter defaultCenter] removeObserver:self name:NSTaskDidTerminateNotification object:lingerTask];
    BOOL kept = note && ![lingerTask terminationStatus];
    if (kept) {
        NSUserDefaults *defaults = [NSUserDefaults standardUserDefaults];
        [defaults setBool:YES forKey:@"LTKeepAfterLogout"];
        [defaults synchronize];
        [lingerItem setState:NSOnState];
    }
    [lingerItem release];
    [lingerTask autorelease];
    lingerItem = nil;
    lingerTask = nil;
    if (!kept) NSRunAlertPanel(@"Sessions will still end when you log out",
        @"The computer did not allow it. Try again, or ask the person who looks after this computer.", @"OK", nil, nil);
}

- (void)newTab:(id)sender {
    LTWindowController *ctrl = [self activeController];
    if (!ctrl) [self newWindow:sender];
    else [ctrl newTab:sender];
}

- (void)addContainersToMenu:(NSMenu *)menu { [containers addItemToContextMenu:menu]; }

- (void)newTabInContainer:(NSMenuItem *)sender {
    NSDictionary *chosen = [sender representedObject];
    LTWindowController *ctrl = [self activeController];
    if ([ctrl isReviewing]) return;
    NSString *cwd = [[ctrl activeTerminalView] workingDirectory];
    if (!ctrl) {
        ctrl = [[[LTWindowController alloc] initWithDelegate:self] autorelease];
        [windows addObject:ctrl];
    }
    [ctrl openContainer:[chosen objectForKey:@"id"] name:[chosen objectForKey:@"name"] directory:cwd];
    [[ctrl window] makeKeyAndOrderFront:nil];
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

- (void)toggleConfirmMultilinePaste:(id)sender {
    (void)sender;
    NSUserDefaults *defaults = [NSUserDefaults standardUserDefaults];
    BOOL next = ![defaults boolForKey:LTConfirmMultilinePasteKey];
    [defaults setBool:next forKey:LTConfirmMultilinePasteKey];
    [defaults synchronize];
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

- (void)moveLeft:(id)sender { [[self activeController] moveLeft:sender]; }
- (void)moveRight:(id)sender { [[self activeController] moveRight:sender]; }
- (void)searchTabs:(id)sender { [[self activeController] searchTabs:sender]; }
- (void)detachTerminalTab:(LTTerminalTab *)item fromController:(LTWindowController *)source {
    if (!source || !item || [[source tabs] count] < 2) return;
    LTWindowController *dest = [[[LTWindowController alloc] initWithDelegate:self] autorelease];
    if (![source transferTab:item to:dest]) return;
    [windows addObject:dest];
    [dest showWindow];
}
- (void)detachTab:(id)sender {
    (void)sender;
    LTWindowController *source = [self activeController];
    [self detachTerminalTab:[source activeTab] fromController:source];
}
- (BOOL)validateMenuItem:(NSMenuItem *)item {
    LTWindowController *ctrl = [self activeController];
    if ([ctrl isReviewing]) return NO;
    SEL action = [item action];
    if (sel_isEqual(action,@selector(toggleConfirmMultilinePaste:))) {
        [item setState:[[NSUserDefaults standardUserDefaults] boolForKey:LTConfirmMultilinePasteKey] ? NSOnState : NSOffState];
        return YES;
    }
    if (sel_isEqual(action,@selector(askAssistant:))) {
        LTTerminalView *view = [ctrl activeTerminalView];
        return view && !pendingPrompt && ![view isInputHidden];
    }
    if (sel_isEqual(action,@selector(moveLeft:))) return [ctrl activeIndex] > 0;
    if (sel_isEqual(action,@selector(moveRight:))) return [ctrl activeIndex]+1 < (NSInteger)[[ctrl tabs] count];
    if (sel_isEqual(action,@selector(detachTab:))) return [[ctrl tabs] count] > 1;
    if (sel_isEqual(action,@selector(copyFromActiveTerminal:)) && ![ctrl isFindVisible])
        return [[[ctrl activeTerminalView] accessibilitySelectedText] length] > 0;
    return YES;
}

- (void)selectPreviousTab:(id)sender {
    [[self activeController] selectPreviousTab:sender];
}

- (void)selectNextTab:(id)sender {
    [[self activeController] selectNextTab:sender];
}

- (void)menuSelectTab:(NSMenuItem *)sender {
    LTWindowController *ctrl = [self activeController];
    NSUInteger index = [[ctrl tabs] indexOfObjectIdenticalTo:[sender representedObject]];
    if (index != NSNotFound) [ctrl selectTabAtIndex:index];
}

// ============================================================================
// Assistant
// ============================================================================

- (NSArray *)paneStates {
    for (LTTerminalView *view in [self allTerminalViews])
        if ([view needsSessionInfo]) { [self refreshSessions:nil]; break; }
    NSMutableArray *states = [NSMutableArray array];
    LTWindowController *front = [self activeController];
    for (NSUInteger w = 0; w < [windows count]; w++) {
        LTWindowController *ctrl = [windows objectAtIndex:w];
        for (LTTerminalTab *tab in [ctrl tabs]) {
            NSArray *panes = [tab allTerminalViews];
            for (LTTerminalView *view in panes) {
                NSMutableDictionary *state = [[[view paneState] mutableCopy] autorelease];
                [state setObject:[LTBridge redact:[state objectForKey:@"title"]] forKey:@"title"];
                [state setObject:[NSNumber numberWithUnsignedInteger:w + 1] forKey:@"window"];
                [state setObject:[NSNumber numberWithUnsignedInteger:[tab tabNumber]] forKey:@"tab"];
                [state setObject:[NSNumber numberWithUnsignedInteger:
                    [panes indexOfObjectIdenticalTo:view] + 1] forKey:@"pane"];
                [state setObject:[NSNumber numberWithBool:ctrl == front && tab == [ctrl activeTab] &&
                    view == [ctrl activeTerminalView]] forKey:@"active"];
                [states addObject:state];
            }
        }
    }
    return states;
}

- (NSDictionary *)lumenMCPContext {
    if ([LTBridge isSessionLocked]) {
        // Also blank the raw title that LumenMenus.bundle adds to this reply.
        NSMutableDictionary *refusal = [[[LTBridge failure:@"Session is locked."] mutableCopy] autorelease];
        [refusal setObject:@"" forKey:@"window_title"];
        return refusal;
    }
    NSArray *states = [self paneStates];
    NSDictionary *active = nil;
    for (NSDictionary *state in states)
        if ([[state objectForKey:@"active"] boolValue]) active = state;
    return [NSDictionary dictionaryWithObjectsAndKeys:
        [NSNumber numberWithBool:YES], @"ok", @"LumenTerminal", @"app",
        @"org.lumenstep.terminal", @"app_id",
        [NSNumber numberWithInt:getpid()], @"pid",
        [active objectForKey:@"title"] ?: @"", @"window_title",
        [NSNumber numberWithUnsignedInteger:[windows count]], @"window_count",
        [active objectForKey:@"session_id"] ?: @"", @"active_session_id",
        states, @"sessions", nil];
}

// Finds the pane that shows `sid` or, without one, that opened the terminal `path` itself.
- (LTTerminalView *)paneForSession:(NSString *)sid terminal:(NSString *)path owner:(LTWindowController **)owner {
    for (LTWindowController *ctrl in windows)
        for (LTTerminalView *view in [ctrl allTerminalViews]) {
            if ([view hasExited]) continue;
            if (sid ? [[view sessionID] isEqual:sid] && ![[view sessionHost] length]
                    : [[view terminalPath] isEqual:path]) {
                *owner = ctrl;
                return view;
            }
        }
    return nil;
}

// Show in Terminal, from Activity Monitor. It shows the errors to a person as they are.
- (NSDictionary *)showTerminal:(id)path {
    static NSString *const folder = @"/dev/pts/";
    BOOL valid = [path isKindOfClass:[NSString class]] && [path hasPrefix:folder] &&
        [path length] > [folder length] && [path length] <= [folder length] + 10;
    for (NSUInteger i = [folder length]; valid && i < [path length]; i++) {
        unichar c = [path characterAtIndex:i];
        valid = c >= '0' && c <= '9';
    }
    if (!valid) return [LTBridge failure:@"Terminal could not tell which tab this process belongs to."];

    LTWindowController *owner = nil;
    NSString *shown = @"open";
    // A command window has no session, and neither has the program that connects a tab to its session.
    LTTerminalView *view = [self paneForSession:nil terminal:path owner:&owner];
    if (!view) {
        NSArray *sessions = [LTSessionStore sessionsForHost:nil error:NULL];
        if (!sessions) return [LTBridge failure:@"Terminal could not look through its tabs just now. Try again in a moment."];
        NSDictionary *found = nil;
        for (NSDictionary *info in sessions)
            if ([[info objectForKey:@"tty"] isEqual:path]) found = info;
        if (!found) return [LTBridge failure:@"Terminal has no tab for this process, "
            "which may have been started in another app or in a window of its own."];
        NSString *sid = [found objectForKey:@"id"];
        view = [self paneForSession:sid terminal:nil owner:&owner];
        if (!view) {
            // Opening it here would take it away from the window that shows it.
            if ([[found objectForKey:@"attached"] boolValue])
                return [LTBridge failure:@"The tab with this process is open in a Terminal window that cannot be brought forward from here."];
            if ([[self activeController] isReviewing])
                return [LTBridge failure:@"Terminal is waiting for an answer in an open dialog."];
            [self openSession:sid host:nil directory:nil];
            view = [self paneForSession:sid terminal:nil owner:&owner];
            if (!view) return [LTBridge failure:@"Terminal could not open the tab with this process again."];
            [view updateSessionInfo:found];
            shown = @"reopened";
        }
    }
    if (![owner revealPane:view]) return [LTBridge failure:@"Terminal is waiting for an answer in an open dialog."];
    [NSApp activateIgnoringOtherApps:YES];
    [LTBridge raiseApplication];
    return [NSDictionary dictionaryWithObjectsAndKeys:[NSNumber numberWithBool:YES], @"ok",
        [view paneIdentifier], @"session_id", shown, @"shown", nil];
}

- (NSDictionary *)lumenMCPPerform:(NSString *)operation arguments:(NSDictionary *)arguments {
    if ([LTBridge isSessionLocked]) return [LTBridge failure:@"Session is locked."];
    if ([operation isEqualToString:@"list_sessions"]) return [self lumenMCPContext];
    if ([operation isEqualToString:@"show_tty"]) return [self showTerminal:[arguments objectForKey:@"tty"]];
    BOOL read = [operation isEqualToString:@"read_scrollback"];
    BOOL stage = [operation isEqualToString:@"stage_command"];
    if (!read && !stage && ![operation isEqualToString:@"focus_session"])
        return [LTBridge failure:@"Unknown Terminal operation."];

    NSString *command = nil, *problem = nil;
    if (stage && !(command = [LTBridge validatedCommand:[arguments objectForKey:@"command"] error:&problem]))
        return [LTBridge failure:problem];

    // Name a pane exactly or not at all. Never fall back to another one.
    id wanted = [arguments objectForKey:@"session_id"];
    if (wanted && ![wanted isKindOfClass:[NSString class]]) return [LTBridge failure:@"session_id must be text."];
    LTWindowController *owner = nil;
    LTTerminalView *view = nil;
    if ([wanted length]) {
        for (LTWindowController *ctrl in windows)
            for (LTTerminalView *candidate in [ctrl allTerminalViews])
                if ([[candidate paneIdentifier] isEqualToString:wanted]) { owner = ctrl; view = candidate; }
    } else {
        owner = [self activeController];
        view = [owner activeTerminalView];
    }
    if (!view) return [LTBridge failure:[wanted length] ? @"No open Terminal pane has that session_id."
                                                        : @"Terminal has no open panes."];
    if ([view needsSessionInfo]) [self refreshSessions:nil];
    NSMutableDictionary *reply = [NSMutableDictionary dictionaryWithObjectsAndKeys:
        [NSNumber numberWithBool:YES], @"ok", [view paneIdentifier], @"session_id", nil];

    if (read) {
        if ([view isInputHidden]) {
            NSMutableDictionary *refusal = [[[LTBridge failure:
                @"Terminal pane is awaiting secret input (echo disabled)."] mutableCopy] autorelease];
            [refusal setObject:[NSNumber numberWithBool:YES] forKey:@"password_prompt_active"];
            [refusal setObject:[view paneIdentifier] forKey:@"session_id"];
            return refusal;
        }
        id asked = [arguments objectForKey:@"max_lines"];
        NSInteger lines = [asked isKindOfClass:[NSNumber class]] ? [asked integerValue] : LTBridgeDefaultLines;
        lines = MAX(1, MIN(LTBridgeMaxLines, lines));
        BOOL truncated = NO;
        NSString *text = [self outputOf:view lines:lines truncated:&truncated];
        NSDictionary *state = [view paneState];
        for (NSString *key in [NSArray arrayWithObjects:@"cwd", @"shell_cwd", @"running", @"at_prompt",
                               @"password_prompt_active", @"last_exit_code", nil])
            [reply setObject:[state objectForKey:key] forKey:key];
        [reply setObject:text forKey:@"text"];
        [reply setObject:[NSNumber numberWithUnsignedInteger:
            [text length] ? [[text componentsSeparatedByString:@"\n"] count] : 0] forKey:@"line_count"];
        [reply setObject:[NSNumber numberWithBool:truncated] forKey:@"truncated"];
        return reply;
    }

    if ([owner isReviewing]) return [LTBridge failure:@"Terminal is waiting for an answer in an open dialog."];
    if (stage && ![view stageLine:command error:&problem]) return [LTBridge failure:problem];
    [owner revealPane:view];
    [NSApp activateIgnoringOtherApps:YES];
    [LTBridge raiseApplication];
    if (stage) {
        [reply setObject:command forKey:@"staged"];
        [reply setObject:[NSNumber numberWithBool:NO] forKey:@"executed"];
    }
    return reply;
}

- (NSString *)outputOf:(LTTerminalView *)view lines:(NSUInteger)lines truncated:(BOOL *)truncated {
    // Read further back than asked, so a private key is recognized by its first line.
    return [LTBridge boundedText:[view recentTextWithLineLimit:lines + 120] lines:lines truncated:truncated];
}

- (void)askAssistant:(id)sender {
    (void)sender;
    LTTerminalView *view = [[self activeController] activeTerminalView];
    if (!view || pendingPrompt || [[self activeController] isReviewing]) return;
    // The shortcut reaches here without menu validation.
    if ([view isInputHidden]) { NSBeep(); return; }
    NSString *output = [self outputOf:view lines:LTBridgeAskLines truncated:NULL];
    if (![output length]) { NSBeep(); return; }
    NSString *prompt = [LTBridge promptForOutput:output directory:[[view paneState] objectForKey:@"cwd"]];
    if ([LTBridge stagePrompt:prompt]) return;

    // Assistant is not listening yet. Start it, then hand over once it is.
    NSString *launcher = @"/usr/bin/lumen-assistant";
    if ([[NSFileManager defaultManager] isExecutableFileAtPath:launcher]) {
        @try {
            [NSTask launchedTaskWithLaunchPath:launcher arguments:[NSArray array]];
            pendingPrompt = [prompt copy];
            promptAttempts = 0;
            [NSTimer scheduledTimerWithTimeInterval:0.5 target:self selector:@selector(retryPrompt:)
                userInfo:nil repeats:YES];
            return;
        } @catch (NSException *exception) { (void)exception; }
    }
    [self assistantUnavailable];
}

- (void)retryPrompt:(NSTimer *)timer {
    BOOL sent = [LTBridge stagePrompt:pendingPrompt];
    if (!sent && ++promptAttempts < 12) return;
    [timer invalidate];
    [pendingPrompt release];
    pendingPrompt = nil;
    if (!sent) [self assistantUnavailable];
}

- (void)assistantUnavailable {
    LTWindowController *ctrl = [self activeController];
    if (!ctrl || [ctrl isReviewing]) return;
    [[LMReview presentIn:[ctrl window] header:LMSizeHeader title:@"Assistant isn’t available"
        explanation:@"Nothing was shared. Open Assistant from the LumenStep desktop and try again."
        confirm:@"OK" target:self action:@selector(dismissAssistantReview:)] setConstructive:YES];
}
- (void)dismissAssistantReview:(id)sender { (void)sender; }

// ============================================================================
// LTWindowControllerDelegate
// ============================================================================

- (void)terminalWindowDidChangeTabs:(LTWindowController *)controller {
    if ([[controller window] isKeyWindow]) lastActive = controller;
    [self rebuildTabsMenu];
}

- (void)parkAllWindows {
    NSArray *layouts = [self windowLayouts];
    if (workspace && [layouts count]) [workspace park:layouts];
}

- (void)terminalWindowWillPark:(LTWindowController *)controller {
    if (!workspace || [windows count] != 1 || [windows firstObject] != controller) return;
    if ([[controller tabs] count]) {
        [workspace park:[NSArray arrayWithObject:[controller workspaceLayout]]];
    }
}

- (void)terminalWindowWillClose:(LTWindowController *)controller {
    [[controller retain] autorelease];
    [windows removeObject:controller];
    if (lastActive == controller) lastActive = nil;
    [workspace checkpoint:[self windowLayouts]];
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
    [[LMLifetime shared] handleTerminationOnMainThread];
    [LTTerminalView enablePersistentSessions];
    [self installMainMenu];
    BOOL directCommand = ([cliProgram length] > 0);
    BOOL summoned = directCommand && getenv("LUMEN_SUMMON_TERMINAL");
    if (!directCommand) {
        workspace = [[LTWorkspace alloc] initWithDelegate:self];
        NSArray *live = [LTSessionStore sessionsForHost:nil error:NULL];
        [self restoreLayouts:[workspace recoverableWindows:live] reconnect:YES];
        for (NSDictionary *info in live)
            for (LTTerminalView *view in [self allTerminalViews])
                if ([[info objectForKey:@"id"] isEqual:[view sessionID]]) [view updateSessionInfo:info];
    }
    if (directCommand) {
        // The Wayland backend derives app_id from the process name at map
        // time. Only the shell's dedicated window gets the summon identity.
        NSProcessInfo *process = [NSProcessInfo processInfo];
        NSString *previous = nil;
        if (summoned) {
            unsetenv("LUMEN_SUMMON_TERMINAL");
            previous = [[process processName] copy];
            [process setProcessName:@"LumenSummon"];
        }
        LTWindowController *ctrl = [[[LTWindowController alloc] initWithDelegate:self] autorelease];
        [windows addObject:ctrl];
        [ctrl openCommand:cliProgram arguments:cliArguments directory:cliDirectory title:cliTitle hold:cliHold];
        [ctrl showWindow];
        if (previous) {
            [process setProcessName:previous];
            [previous release];
        }
        [self rebuildTabsMenu];
    } else if ([cliDirectory length] > 0) {
        [self openSession:nil host:nil directory:cliDirectory];
    } else if (![windows count]) {
        [self newWindow:nil];
    }
    // A hidden Lumen conversation must not take over Terminal's MCP bridge.
    if (!summoned) [LTBridge startForTarget:self];
    // A process that ended meanwhile, or runs elsewhere, leaves the windows as they were.
    if (cliTerminal && !directCommand)
        [self lumenMCPPerform:@"show_tty" arguments:[NSDictionary dictionaryWithObject:cliTerminal forKey:@"tty"]];
    if (workspace) [workspace checkpoint:[self windowLayouts]];
    refresh = [NSTimer scheduledTimerWithTimeInterval:1 target:self selector:@selector(refreshSessions:)
                                            userInfo:nil repeats:YES];
}

- (void)applicationWillTerminate:(NSNotification *)note {
    [LTBridge stop];
    [refresh invalidate];
    [workspace discard];
}

- (BOOL)lumenPrepareSessionExit {
    if (workspace) [workspace checkpoint:[self windowLayouts]];
    return YES;
}

- (NSApplicationTerminateReply)applicationShouldTerminate:(NSApplication *)sender {
    NSUInteger running = 0;
    BOOL resumable = YES;
    for (LTWindowController *ctrl in windows) {
        if ([ctrl isReviewing]) return NSTerminateCancel;
        for (LTTerminalView *view in [ctrl allTerminalViews]) {
            if ([view hasExited]) continue;
            running++;
            if (![view sessionID]) resumable = NO;
        }
    }
    if (running == 0) {
        for (LTWindowController *ctrl in windows) {
            [ctrl stopAllSessions];
        }
        return NSTerminateNow;
    }
    if (resumable && [[NSUserDefaults standardUserDefaults] boolForKey:@"LTKeepOnClose"]) {
        [self parkAllWindows];
        [self detachAllSessions];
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

static NSString *ltResolveWorkingDirectory(NSString *raw) {
    if (![raw length]) return nil;
    NSString *expanded = [raw stringByExpandingTildeInPath];
    if (![expanded isAbsolutePath]) {
        const char *caller = getenv("LUMEN_CALLER_PWD");
        NSString *base = (caller && caller[0] == '/')
            ? [NSString stringWithUTF8String:caller]
            : [[NSFileManager defaultManager] currentDirectoryPath];
        expanded = [base stringByAppendingPathComponent:expanded];
    }
    BOOL isDir = NO;
    if ([[NSFileManager defaultManager] fileExistsAtPath:expanded isDirectory:&isDir] && isDir) {
        return [expanded stringByStandardizingPath];
    }
    return nil;
}

static void ltParseLaunchArguments(int argc, const char *argv[], LTAppDelegate *delegate) {
    NSString *cwd = nil;
    NSString *title = nil;
    BOOL hold = NO;
    NSMutableArray *cmdTokens = nil;

    for (int i = 1; i < argc; i++) {
        NSString *arg = [NSString stringWithUTF8String:argv[i] ?: ""];
        if (cmdTokens) {
            [cmdTokens addObject:arg];
            continue;
        }
        if ([arg hasPrefix:@"-GS"] || [arg hasPrefix:@"-NS"]) {
            if (i + 1 < argc) i++;
            continue;
        }
        if ([arg isEqualToString:@"-e"] || [arg isEqualToString:@"-x"] || [arg isEqualToString:@"--"]) {
            cmdTokens = [NSMutableArray array];
            continue;
        }
        if ([arg isEqualToString:@"--hold"] || [arg isEqualToString:@"--noclose"]) {
            hold = YES;
            continue;
        }
        if ([arg isEqualToString:@"-T"] || [arg isEqualToString:@"--title"]) {
            if (i + 1 < argc) title = [NSString stringWithUTF8String:argv[++i] ?: ""];
            continue;
        }
        if ([arg hasPrefix:@"--title="]) {
            title = [arg substringFromIndex:[@"--title=" length]];
            continue;
        }
        if ([arg isEqualToString:@"--working-directory"] || [arg isEqualToString:@"--dir"]) {
            if (i + 1 < argc) cwd = ltResolveWorkingDirectory([NSString stringWithUTF8String:argv[++i] ?: ""]);
            continue;
        }
        if ([arg isEqualToString:@"--show-tty"]) {
            if (i + 1 < argc) [delegate configureTerminalToShow:[NSString stringWithUTF8String:argv[++i]]];
            continue;
        }
        if ([arg hasPrefix:@"--show-tty="]) {
            [delegate configureTerminalToShow:[arg substringFromIndex:[@"--show-tty=" length]]];
            continue;
        }
        if ([arg hasPrefix:@"--working-directory="]) {
            cwd = ltResolveWorkingDirectory([arg substringFromIndex:[@"--working-directory=" length]]);
            continue;
        }
        if ([arg hasPrefix:@"--dir="]) {
            cwd = ltResolveWorkingDirectory([arg substringFromIndex:[@"--dir=" length]]);
            continue;
        }
    }

    NSString *program = nil;
    NSArray *args = nil;
    if ([cmdTokens count] > 0) {
        NSString *first = [cmdTokens objectAtIndex:0];
        if ([cmdTokens count] == 1 &&
            ![LTSession resolveExecutablePath:first] &&
            [first rangeOfCharacterFromSet:[NSCharacterSet whitespaceCharacterSet]].location != NSNotFound) {
            program = @"/bin/sh";
            args = [NSArray arrayWithObjects:@"-c", first, nil];
        } else {
            program = first;
            args = [cmdTokens count] > 1
                ? [cmdTokens subarrayWithRange:NSMakeRange(1, [cmdTokens count] - 1)]
                : [NSArray array];
        }
    }
    if ([program length] > 0 || [cwd length] > 0) {
        [delegate configureCommand:program arguments:args directory:cwd title:title hold:hold];
    }
}

int main(int argc, const char *argv[]) {
    NSAutoreleasePool *pool = [[NSAutoreleasePool alloc] init];
    [[NSUserDefaults standardUserDefaults] registerDefaults:
        [NSDictionary dictionaryWithObjectsAndKeys:
            @"YES", @"GSSuppressAppIcon",
            [NSNumber numberWithBool:YES], @"LTKeepOnClose",
            [NSNumber numberWithBool:NO], LTConfirmMultilinePasteKey,
            nil]];
    [NSApplication sharedApplication];
    LTAppDelegate *delegate = [[LTAppDelegate alloc] init];
    ltParseLaunchArguments(argc, argv, delegate);
    [NSApp setDelegate:delegate];
    [NSApp run];
    [delegate release];
    [pool drain];
    return 0;
}
