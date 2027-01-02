// SPDX-License-Identifier: GPL-2.0-or-later
#import <AppKit/AppKit.h>
#import <GNUstepGUI/GSTheme.h>
#import <sys/stat.h>
#import "../kit/LumenUtility.inc"
#import "../kit/LumenSidebar.inc"
#import "../kit/LumenMenu.h"
#import "../kit/LumenNavigation.h"
#import "../kit/LumenFormats.h"
#import "../kit/LumenHelper.inc"
#import "../kit/LumenForm.inc"
#import "../kit/LumenChoice.h"
#import "../kit/LumenSetup.inc"
#import "../kit/LumenSegments.inc"
#import "../kit/LumenTask.h"
#import "Library.inc"
#import "VMDisplay.h"

static NSString *const AppTitle = @"Virtual Machines";
static const NSUInteger VMPointLimit = 64;

static void Replace(id *slot, id value) {
    [value retain];
    [*slot release];
    *slot = value;
}

static NSString *VMFingerprint(struct stat st) {
    return [NSString stringWithFormat:@"%llu:%llu:%lld:%lld:%lld",
        (unsigned long long)st.st_dev,(unsigned long long)st.st_ino,(long long)st.st_size,
        st.st_mtim.tv_sec*1000000000LL+st.st_mtim.tv_nsec,st.st_ctim.tv_sec*1000000000LL+st.st_ctim.tv_nsec];
}

// It runs, but its controls don't answer. Without a name or a revision the
// machine's own files can't be read, and there is nothing to act on.
static BOOL Unanswering(NSDictionary *m) {
    return [[m objectForKey:@"state"] isEqual:@"unavailable"] && [[m objectForKey:@"revision"] length];
}
// A restore point or a duplicate is being made from it.
static BOOL Busy(NSDictionary *m) { return [[m objectForKey:@"state"] isEqual:@"busy"]; }
static BOOL Live(NSDictionary *m) {
    return [[m objectForKey:@"state"] isEqual:@"running"] || [[m objectForKey:@"state"] isEqual:@"paused"];
}

static NSString *VMCopyTitle(NSString *verb) {
    if ([verb isEqual:@"download"]) return @"Downloading and verifying the installer";
    if ([verb isEqual:@"clone"]) return @"Cloning this computer";
    if ([verb isEqual:@"create"]) return @"Preparing your machine";
    if ([verb isEqual:@"save-point"]) return @"Saving a restore point";
    if ([verb isEqual:@"sandbox"]) return @"Preparing an offline sandbox";
    if ([verb isEqual:@"duplicate"]) return @"Making a new virtual machine";
    if ([verb isEqual:@"restore-point"]) return @"Restoring a virtual machine";
    return nil;
}

static NSDictionary *Find(NSArray *items, NSString *identifier) {
    for (NSDictionary *m in items) if ([[m objectForKey:@"id"] isEqual:identifier]) return m;
    return nil;
}

static NSArray *ImageTypes(void) {
    return [NSArray arrayWithObjects:@"iso",@"img",@"raw",@"qcow2",nil];
}

@interface VMController : NSObject <LMSetupFlowDelegate, VMSelection, VMPointSelection, LMHelperDelegate, LMFormSheetValidator, VMDisplayDelegate> {
    LMUtilityWindow *window;
    NSView *surface, *header, *sidebar;
    LMScrollView *listScroll, *detailsScroll;
    VMList *list;
    NSView *details;
    VMFacts *facts;
    VMLandscape *art;
    NSTextField *title, *subtitle, *hint, *group, *guestLabel, *connection;
    LMProgress *progress;
    NSString *forwardMachineID, *forwardPointsMachineID, *forwardCatalogID;
    LMBarButton *add, *trash, *back, *primary, *settings, *more, *disc, *restorePoints;
    LMBarButton *library, *full, *keyboard, *pause, *tools, *retry;
    LMBarButton *downloadButton, *cloneButton, *cloneSidebar, *bootHelp, *guestFinish;
    LMSetupFlow *catalogFlow;
    VMCatalogPane *catalogPane;
    LMSegments *catalogArch;
    NSArray *catalogArches;
    LMSetupChooser *catalogChoices;
    NSDictionary *profile;
    NSView *pointsPage;
    VMPointList *pointList;
    LMScrollView *pointScroll;
    NSTextField *pointTitle, *pointMachine, *pointNote, *pointEmpty;
    LMBarButton *pointBack, *pointCreate, *pointRestore, *pointBranch, *pointDelete;
    NSMenuItem *fullItem;
    VMDisplay *display, *preview;
    // Only the library owns screen controllers. A screen's machine ID never
    // changes, even when the user browses the library or another screen.
    VMController *owner;
    NSMutableDictionary *screens;
    NSMutableArray *commands;
    NSString *previewBoot;
    BOOL installingMenu, soundOn, resizeOn, closing;
    LMBarButton *transferStop, *soundButton, *shotButton;
    NSString *transferVerb, *transferText;
    NSData *input;
    NSString *noticeText;
    NSDictionary *snapshot, *selected, *reviewed, *reply, *queryReply;
    NSString *source, *fingerprint, *pendingOpen, *problem, *displayStatus, *shutdownID;
    NSString *pointID, *reviewPointID, *reviewPointVerb, *pointStatus;
    LMHelper *query, *job;
    LMActivity *activity, *captureActivity;
    NSArray *keyOrder;
    NSMutableDictionary *guests;
    BOOL inTrash, detailPage, showingPoints, viewing, canceling, layoutBusy, quitting, loadingFailed;
}
- (void)layout;
- (void)selectMachine:(NSDictionary *)machine open:(BOOL)open;
- (void)syncPreview;
- (void)syncScreens:(NSDictionary *)result;
- (void)connectScreen;
- (void)saveScreenshot:(id)sender;
- (void)cloneComputer:(id)sender;
- (void)sandbox:(id)sender;
- (void)keep:(id)sender;
- (void)sendFile:(id)sender;
- (void)sendText:(id)sender;
- (void)receiveText:(id)sender;
- (void)stopTransfer:(id)sender;
- (void)toggleSound:(id)sender;
- (void)toggleResize:(id)sender;
- (void)sharingHelp:(id)sender;
- (void)refresh;
- (void)presentTarget:(NSString *)path;
- (NSString *)navigationDestination:(NSInteger)direction;
- (void)navigateLibrary:(NSInteger)direction;
- (id)navigationIdentity;
- (void)openCatalogAt:(NSString *)identifier;
- (void)showLibrary:(id)sender;
- (void)toggleTrash:(id)sender;
- (void)restore:(id)sender;
- (void)offerDeletion:(NSString *)question explanation:(NSString *)message;
- (void)showWindow:(id)sender;
- (void)activate:(id)sender;
- (void)choose:(id)sender;
- (void)openCatalog:(id)sender;
- (void)closeCatalog;
- (void)leaveCatalog;
- (void)bootHelp:(id)sender;
- (void)finishInstall:(id)sender;
- (void)power:(id)sender;
- (void)changeMedia:(id)sender;
- (void)edit:(id)sender;
- (void)cancelCopy:(id)sender;
- (void)showRestorePoints:(id)sender;
- (void)closePoints:(id)sender;
- (void)createPoint:(id)sender;
- (void)duplicateMachine:(id)sender;
- (void)duplicatePoint:(id)sender;
- (void)restorePoint:(id)sender;
- (void)deletePoint:(id)sender;
- (void)toggleFullScreen:(id)sender;
- (void)releaseKeyboard:(id)sender;
- (void)showGuest;
- (void)closeGuest;
- (BOOL)key:(NSEvent *)event;
- (void)run:(NSString *)verb machine:(NSDictionary *)machine extra:(NSArray *)options;
- (BOOL)canOpen;
- (BOOL)allows:(SEL)action;
@end

@interface VMWindow : LMUtilityWindow { @public VMController *controller; }
@end
@implementation VMWindow
- (NSString *)lumenNavigationTitle:(NSInteger)direction at:(NSPoint)point {
    return [controller navigationDestination:direction];
}
- (void)lumenNavigate:(NSInteger)direction at:(NSPoint)point {
    [controller navigateLibrary:direction];
}
- (id)lumenNavigationIdentity { return [controller navigationIdentity]; }
- (NSString *)lumenDocumentTitle { return [self title]; }
@end

// Guest shortcuts must be handled before NSApplication tries the host menu.
@interface VMApplication : NSApplication
@end
@implementation VMApplication
- (void)sendEvent:(NSEvent *)event {
    if (([event type] == NSKeyDown || [event type] == NSKeyUp || [event type] == NSFlagsChanged)
        && [[self keyWindow] isKindOfClass:[VMWindow class]]
        && [((VMWindow *)[self keyWindow])->controller key:event]) return;
    [super sendEvent:event];
}
@end

@interface VMRoot : NSView
@end
@implementation VMRoot
// Keep the canvas opaque only here. GNUstep repaints from the closest
// opaque ancestor, which must include the sheet above the library or guest.
- (BOOL)isFlipped { return YES; }
- (BOOL)isOpaque { return YES; }
- (void)drawRect:(NSRect)dirty {
    [LMRawColor(LMPaletteCurrent().canvas) setFill];
    NSRectFill(dirty);
}
- (void)resizeSubviewsWithOldSize:(NSSize)old {
    [super resizeSubviewsWithOldSize:old];
    VMWindow *host = (VMWindow *)[self window];
    if (host) [host->controller layout];
}
- (NSString *)image:(id<NSDraggingInfo>)drag {
    NSArray *paths = [[drag draggingPasteboard] propertyListForType:NSFilenamesPboardType];
    if (![paths isKindOfClass:[NSArray class]] || [paths count] != 1 ||
        ![(VMController *)[NSApp delegate] canOpen]) return nil;
    NSString *path = [paths firstObject];
    return [path isKindOfClass:[NSString class]] && [ImageTypes() containsObject:[[path pathExtension] lowercaseString]] ? path : nil;
}
- (NSDragOperation)draggingEntered:(id<NSDraggingInfo>)drag {
    return [self image:drag] ? NSDragOperationCopy : NSDragOperationNone;
}
- (BOOL)performDragOperation:(id<NSDraggingInfo>)drag {
    NSString *path = [self image:drag];
    if (!path) return NO;
    [(VMController *)[NSApp delegate] presentTarget:path];
    return YES;
}
@end

@interface VMSidebar : NSView
@end
@implementation VMSidebar
- (BOOL)isFlipped { return YES; }
- (void)drawRect:(NSRect)dirty {
    [LMColorSidebarBg() setFill]; NSRectFill(dirty);
    [LMColorBorder() setFill];
    NSRectFill(NSMakeRect(LMViewIsRTL(self) ? 0 : NSWidth([self bounds])-LMStrokeRule,0,LMStrokeRule,NSHeight([self bounds])));
}
@end

@implementation VMController
- (NSMenuItem *)menu:(NSMenu *)menu title:(NSString *)name action:(SEL)action key:(NSString *)key {
    id item = [menu addItemWithTitle:name action:action keyEquivalent:key];
    [item setTarget:self];
    if (installingMenu) [commands addObject:item];
    return item;
}
- (void)installMenu {
    NSMenu *machines = LMUtilityMenu(AppTitle, @"Machine", YES);
    [self menu:machines title:@"New Virtual Machine…" action:@selector(openCatalog:) key:@"n"];
    [self menu:machines title:@"Choose File…" action:@selector(choose:) key:@"o"];
    [self menu:machines title:@"Download a System…" action:@selector(openCatalog:) key:@"d"];
    [self menu:machines title:@"Clone This Computer…" action:@selector(cloneComputer:) key:@"k"];
    [self menu:machines title:@"Settings…" action:@selector(edit:) key:@","];
    [machines addItem:[NSMenuItem separatorItem]];
    [self menu:machines title:@"Start or Show Screen" action:@selector(activate:) key:@"r"];
    [self menu:machines title:@"Pause or Resume" action:@selector(power:) key:@"p"];
    [self menu:machines title:@"Shut Down" action:@selector(shutdown:) key:@""];
    [self menu:machines title:@"Force Off…" action:@selector(destructive:) key:@""];
    [machines addItem:[NSMenuItem separatorItem]];
    [self menu:machines title:@"Create Restore Point…" action:@selector(createPoint:) key:@""];
    [self menu:machines title:@"Restore Points" action:@selector(showRestorePoints:) key:@""];
    [self menu:machines title:@"Duplicate…" action:@selector(duplicateMachine:) key:@""];
    [self menu:machines title:@"Create Sandbox…" action:@selector(sandbox:) key:@"b"];
    [self menu:machines title:@"Keep Sandbox…" action:@selector(keep:) key:@""];
    [machines addItem:[NSMenuItem separatorItem]];
    [self menu:machines title:@"Installation Finished…" action:@selector(finishInstall:) key:@""];
    [self menu:machines title:@"Eject or Insert Disc" action:@selector(changeMedia:) key:@"e"];
    [self menu:machines title:@"Move to Trash" action:@selector(moveToTrash:) key:@""];
    [self menu:machines title:@"Restore" action:@selector(restore:) key:@""];
    [self menu:machines title:@"Delete Permanently…" action:@selector(destructiveTrash:) key:@""];
    NSMenu *view = LMSubmenu([NSApp mainMenu], @"View");
    [self menu:view title:@"Machines" action:@selector(showLibrary:) key:@"l"];
    [self menu:view title:@"Trash" action:@selector(toggleTrash:) key:@""];
    fullItem = [self menu:view title:@"Enter Full Screen" action:@selector(toggleFullScreen:)
        key:[NSString stringWithFormat:@"%C",(unichar)NSF11FunctionKey]];
    [fullItem setKeyEquivalentModifierMask:0];
    [self menu:view title:@"Release Keyboard" action:@selector(releaseKeyboard:) key:@""];
    [self menu:view title:@"Save Picture of Screen" action:@selector(saveScreenshot:) key:@"s"];
    [self menu:view title:@"Play Sound" action:@selector(toggleSound:) key:@""];
    [self menu:view title:@"Match Window Size" action:@selector(toggleResize:) key:@""];
    NSMenu *share = LMSubmenu([NSApp mainMenu],@"Share");
    [self menu:share title:@"Send Copied Text…" action:@selector(sendText:) key:@""];
    [self menu:share title:@"Get Text…" action:@selector(receiveText:) key:@""];
    [self menu:share title:@"Send File…" action:@selector(sendFile:) key:@""];
    [self menu:share title:@"About Sharing…" action:@selector(sharingHelp:) key:@""];
    [self menu:view title:@"Send Ctrl+Alt+Delete" action:@selector(sendCAD:) key:@""];
    [self menu:[NSApp windowsMenu] title:@"Activity" action:@selector(showWindow:) key:@""];
    NSMenu *helpMenu = LMSubmenu([NSApp mainMenu],@"Help");
    [self menu:helpMenu title:@"Startup Help" action:@selector(bootHelp:) key:@""];
    [self menu:helpMenu title:@"Using Virtual Machines" action:@selector(help:) key:@""];
}
- (void)makeLibrary {
    [surface registerForDraggedTypes:[NSArray arrayWithObject:NSFilenamesPboardType]];
    sidebar = [[[VMSidebar alloc] initWithFrame:NSZeroRect] autorelease];
    [surface addSubview:sidebar];
    group = VMLabel(sidebar,LMTypeHeadingSize,YES);
    list = [[[VMList alloc] initWithFrame:NSZeroRect] autorelease];
    [list setTracksHoveredRow:YES];
    listScroll = VMScroller(sidebar,list);
    add = VMButton(sidebar,self,@selector(openCatalog:));
    trash = VMButton(sidebar,self,@selector(toggleTrash:));
    cloneSidebar = VMButton(sidebar,self,@selector(cloneComputer:));
    [cloneSidebar setOutlined:NO];
    details = [[[LMFormPage alloc] initWithFrame:NSZeroRect] autorelease];
    detailsScroll = VMScroller(surface,details);
    art = [[[VMLandscape alloc] initWithFrame:NSZeroRect] autorelease];
    [details addSubview:art];
    preview = [[[VMDisplay alloc] initWithFrame:NSZeroRect] autorelease];
    [preview setPreviewOnly:YES];
    [preview setHidden:YES];
    [art addSubview:preview];
    title = VMLabel(details,LMTypeTitleSize,YES);
    subtitle = VMLabel(details,LMTypeBodySize,NO);
    hint = VMLabel(details,LMTypeLabelSize,NO);
    facts = [[[VMFacts alloc] initWithFrame:NSZeroRect] autorelease];
    [details addSubview:facts];
    progress = [[[LMProgress alloc] initWithFrame:NSZeroRect] autorelease];
    [details addSubview:progress];
    back = VMButton(surface,self,@selector(showLibrary:));
    primary = VMButton(details,self,@selector(primary:));
    downloadButton = VMButton(details,self,@selector(openCatalog:));
    cloneButton = VMButton(details,self,@selector(cloneComputer:));
    bootHelp = VMButton(details,self,@selector(bootHelp:));
    [bootHelp setOutlined:NO];
    settings = VMButton(details,self,@selector(edit:));
    more = VMButton(details,self,@selector(options:));
    disc = VMButton(details,self,@selector(changeMedia:));
    restorePoints = VMButton(details,self,@selector(showRestorePoints:));
    pointsPage = [[[LMFormPage alloc] initWithFrame:NSZeroRect] autorelease];
    [surface addSubview:pointsPage];
    pointBack = VMButton(pointsPage,self,@selector(closePoints:));
    pointCreate = VMButton(pointsPage,self,@selector(createPoint:));
    pointTitle = VMLabel(pointsPage,LMTypeTitleSize,YES);
    pointMachine = VMLabel(pointsPage,LMTypeBodySize,NO);
    pointNote = VMLabel(pointsPage,LMTypeLabelSize,NO);
    [[pointNote cell] setWraps:YES];
    pointEmpty = VMLabel(pointsPage,LMTypeBodySize,NO);
    pointList = [[[VMPointList alloc] initWithFrame:NSZeroRect] autorelease];
    [pointList setTracksHoveredRow:YES];
    pointScroll = VMScroller(pointsPage,pointList);
    pointRestore = VMButton(pointsPage,self,@selector(restorePoint:));
    pointBranch = VMButton(pointsPage,self,@selector(duplicatePoint:));
    pointDelete = VMButton(pointsPage,self,@selector(deletePoint:));
}
- (void)makeScreen {
    display = [[[VMDisplay alloc] initWithFrame:NSZeroRect] autorelease];
    [display setDelegate:self];
    [surface addSubview:display];
    guestLabel = VMLabel(surface,LMTypeLabelSize,YES);
    connection = VMLabel(surface,LMTypeBodySize,NO);
    guestFinish = VMButton(surface,self,@selector(finishInstall:));
    library = VMButton(surface,self,@selector(showLibrary:));
    full = VMButton(surface,self,@selector(toggleFullScreen:));
    keyboard = VMButton(surface,self,@selector(keyboard:));
    pause = VMButton(surface,self,@selector(power:));
    tools = VMButton(surface,self,@selector(options:));
    retry = VMButton(surface,self,@selector(retry:));
    transferStop = VMButton(surface,self,@selector(stopTransfer:));
    soundButton = VMButton(surface,self,@selector(toggleSound:));
    shotButton = VMButton(surface,self,@selector(saveScreenshot:));
}
- (void)makeWindow {
    NSRect rect = NSMakeRect(0,0,LMLayoutSetupWidth,LMLayoutSetupHeight+LMSizeHeader);
    window = [[VMWindow alloc] initWithContentRect:rect
        styleMask:NSTitledWindowMask | NSResizableWindowMask | NSMiniaturizableWindowMask | NSClosableWindowMask
        backing:NSBackingStoreBuffered defer:NO];
    [window setReleasedWhenClosed:NO];
    [window setTitle:AppTitle];
    [window setAcceptsMouseMovedEvents:YES];
    surface = [[[VMRoot alloc] initWithFrame:rect] autorelease];
    [surface setAutoresizingMask:NSViewWidthSizable|NSViewHeightSizable];
    [window setContentView:surface];
    if (LMHeaderClass()) {
        [LMHeaderClass() attachTo:surface title:AppTitle];
        header = [[surface subviews] firstObject];
    }
    ((VMWindow *)window)->controller = self;
    if (viewing) [self makeScreen];
    else [self makeLibrary];
    [window setContentMinSize:NSMakeSize(viewing ? LMSizeSheet : LMLayoutCompactMin,LMSizeSheet)];
    [window restoreUtilityGeometry:[[NSUserDefaults standardUserDefaults] dictionaryForKey:viewing ? @"ScreenGeometry" : @"Geometry"]];
    [window center];
    NSNotificationCenter *center = [NSNotificationCenter defaultCenter];
    [center addObserver:self selector:@selector(changed:) name:@"LumenToplevelStateDidChange" object:window];
    [center addObserver:self selector:@selector(changed:) name:LMAppearanceDidChangeNotification object:nil];
    [center addObserver:self selector:@selector(closed:) name:NSWindowWillCloseNotification object:window];
    [center addObserver:self selector:@selector(becameKey:) name:NSWindowDidBecomeKeyNotification object:window];
    [center addObserver:self selector:@selector(resignedKey:) name:NSWindowDidResignKeyNotification object:window];
    [center addObserver:self selector:@selector(changed:) name:NSWindowDidMiniaturizeNotification object:window];
    [center addObserver:self selector:@selector(changed:) name:NSWindowDidDeminiaturizeNotification object:window];
}
- (void)becameKey:(NSNotification *)note {
    VMController *root = owner ?: self;
    for (NSMenuItem *item in root->commands) [item setTarget:self];
    [self layout];
}
- (void)resignedKey:(NSNotification *)note {
    if (viewing && !closing && [window firstResponder] == display) [self releaseKeyboard:nil];
}
- (void)applicationDidFinishLaunching:(NSNotification *)note {
    NSString *theme = [[NSUserDefaults standardUserDefaults] stringForKey:@"GSTheme"];
    GSTheme *style = [theme length] ? [GSTheme loadThemeNamed:theme] : nil;
    if (style) [GSTheme setTheme:style];
    commands = [NSMutableArray new];
    installingMenu = YES;
    [self installMenu];
    installingMenu = NO;
    screens = [NSMutableDictionary new];
    [[LMLifetime shared] handleTerminationOnMainThread];
    guests = [NSMutableDictionary new];
    [self makeWindow];
    NSArray *args = [[NSProcessInfo processInfo] arguments];
    for (NSUInteger i=1; i<[args count]; i++) {
        NSString *arg = [args objectAtIndex:i];
        if ([arg hasPrefix:@"-"]) { i++; continue; }
        Replace(&pendingOpen,arg);
        break;
    }
    [self layout];
    [window makeKeyAndOrderFront:nil];
    [self refresh];
    [NSTimer scheduledTimerWithTimeInterval:2.0 target:self selector:@selector(tick:) userInfo:nil repeats:YES];
}
- (void)changed:(NSNotification *)note { [self layout]; }
- (void)tick:(NSTimer *)timer {
    if ([guests count] || [screens count] || ([window isVisible] && ![window isMiniaturized])) [self refresh];
    [self syncPreview];
}
- (BOOL)lumenActivateWithOptions:(NSDictionary *)options { [self showWindow:nil]; return YES; }
- (BOOL)lumenOpenURLs:(NSArray *)urls action:(NSString *)action options:(NSDictionary *)options {
    [self showWindow:nil];
    if ([urls count]) {
        // A launcher may have just started the guest from another process.
        // Resolve its ID in a fresh snapshot, never a cached power state.
        NSString *target = [urls firstObject];
        if ([target hasPrefix:@"lumen-vm:"]) {
            Replace(&pendingOpen,target);
            [query abandon:YES]; Replace(&query,nil); Replace(&queryReply,nil);
            [self refresh];
        } else [self presentTarget:target];
    }
    return YES;
}
- (void)showWindow:(id)sender {
    if ([window isMiniaturized]) [window deminiaturize:nil];
    [window makeKeyAndOrderFront:nil];
    [NSApp activateIgnoringOtherApps:YES];
    if ([sender isKindOfClass:[LMActivity class]]) {
        for (NSString *key in guests) if ([guests objectForKey:key] == sender)
            [self presentTarget:[@"lumen-vm:" stringByAppendingString:key]];
    } else if ([sender isKindOfClass:[NSMenuItem class]] && !job) [self showLibrary:nil];
    [self refresh];
}
- (void)saveGeometry {
    NSUserDefaults *defaults = [NSUserDefaults standardUserDefaults];
    if (!LMWindowIsFullScreen(window)) [defaults setObject:[window utilityGeometry]
        forKey:viewing ? @"ScreenGeometry" : @"Geometry"];
    if (viewing) return;
    if (selected && !inTrash) [defaults setObject:[selected objectForKey:@"id"] forKey:@"Selected"];
    [defaults synchronize];
}
- (void)closed:(NSNotification *)note {
    [self saveGeometry];
    if (!viewing) {
        [preview disconnect];
        Replace(&previewBoot,nil);
        return;
    }
    // The window can close during an outstanding guest operation. Its
    // controller must outlive this notification and any delayed callbacks.
    [[self retain] autorelease];
    closing = YES;
    for (NSMenuItem *item in owner->commands) if ([item target] == self) [item setTarget:owner];
    [LMReview cancelActiveIn:window];
    [display setDelegate:nil];
    [display disconnect];
    [job abandon:transferVerb != nil];
    [activity finish];
    [owner->screens removeObjectForKey:[selected objectForKey:@"id"]];
    [owner refresh];
}
- (void)dealloc {
    [[NSNotificationCenter defaultCenter] removeObserver:self];
    if (window) ((VMWindow *)window)->controller = nil;
    [window release];
    [forwardMachineID release];
    [forwardPointsMachineID release];
    [forwardCatalogID release];
    [keyOrder release]; [selected release]; [reviewed release]; [snapshot release];
    [problem release]; [displayStatus release]; [shutdownID release];
    [source release]; [fingerprint release]; [transferVerb release]; [transferText release];
    [input release]; [noticeText release]; [job release]; [reply release];
    [catalogArches release];
    [screens release]; [commands release]; [guests release]; [previewBoot release];
    [super dealloc];
}
// LMLifetime ends the app after the last window and activity have gone.
// GNUstep's utility default would also quit during a background import.
- (BOOL)applicationShouldTerminateAfterLastWindowClosed:(id)sender { return NO; }
- (NSApplicationTerminateReply)applicationShouldTerminate:(id)sender {
    if (job) {
        quitting = YES;
        if (VMCopyTitle([job name])) [self cancelCopy:nil];
        return NSTerminateLater;
    }
    return NSTerminateNow;
}
- (void)applicationWillTerminate:(NSNotification *)note {
    [self saveGeometry];
    for (VMController *screen in [screens allValues]) {
        [screen->display disconnect];
        [screen->job abandon:screen->transferVerb != nil];
    }
    [preview disconnect];
    [query abandon:YES];
}
- (CGFloat)inset { return header && !LMWindowIsFullScreen(window) ? LMSizeHeader : 0; }
- (NSString *)hostArch { return [[snapshot objectForKey:@"defaults"] objectForKey:@"arch"] ?: @"amd64"; }
- (NSArray *)items { return [snapshot objectForKey:inTrash ? @"trash" : @"machines"]; }
- (NSArray *)points { return [selected objectForKey:@"points"]; }
- (NSDictionary *)selectedPoint { return Find([self points],pointID); }
- (BOOL)canChangePoints {
    return !job && !inTrash && !viewing && ![[selected objectForKey:@"temporary"] boolValue] &&
        [[selected objectForKey:@"state"] isEqual:@"stopped"];
}
- (BOOL)canAddPoint { return [self canChangePoints] && [[self points] count] < VMPointLimit; }
- (BOOL)canUseSelectedPoint { return [self canChangePoints] && showingPoints && [self selectedPoint] != nil; }
- (BOOL)canOpen { return snapshot && !job && !viewing && ![LMReview activeIn:window]; }
- (void)help:(id)sender {
    [display releaseInput];
    [LMReview presentIn:window header:[self inset] title:@"Using Virtual Machines"
        explanation:@"A virtual machine is a second computer in a window. It has its own disk and can’t see your files.\n\nDownload a system, or choose an installer or disk file you already have. When its installer has finished, shut the machine down from its own menus and choose Installation Finished.\n\nClick the machine’s screen to type in it. Shortcuts such as Alt+Tab then go to the machine. To come back, click Release Keyboard or tap the left Ctrl and Alt keys together. F11 fills the screen.\n\nClosing the window leaves the machine on. Shut it down from its own menus before you log out."
        confirm:nil target:nil action:NULL];
}
- (void)showProblem:(NSString *)message {
    Replace(&problem,message);
    if (selected) detailPage = YES;
    [self layout];
    if (!viewing && !showingPoints) [hint scrollRectToVisible:[hint bounds]];
    LMAnnounce(surface,message);
}
- (NSString *)navigationDestination:(NSInteger)direction {
    if (viewing || job || loadingFailed ||
        [LMReview activeIn:window]) return nil;
    if (catalogFlow) {
        if (direction != LMNavigateBack) return nil;
        if (showingPoints) return @"Restore Points";
        if (detailPage && selected) return @"Machine Details";
        return inTrash ? @"Trash" : @"Machines";
    }
    if (direction == LMNavigateForward && forwardCatalogID &&
        Find([snapshot objectForKey:@"catalog"],forwardCatalogID)) return @"Choose an operating system";
    if (showingPoints) return direction == LMNavigateBack && selected ? @"Machine Details" : nil;
    if (direction == LMNavigateBack && selected && detailPage && [sidebar isHidden] && ![back isHidden])
        return inTrash ? @"Trash" : @"Machines";
    if (direction == LMNavigateForward) {
        NSString *identifier = [selected objectForKey:@"id"];
        if ([detailsScroll isHidden] && [forwardMachineID isEqual:identifier]) return @"Machine Details";
        if (![detailsScroll isHidden] && [forwardPointsMachineID isEqual:identifier] && [self canChangePoints])
            return @"Restore Points";
    }
    return nil;
}
- (id)navigationIdentity {
    return [NSArray arrayWithObjects:[selected objectForKey:@"id"] ?: [NSNull null],
        [NSNumber numberWithBool:inTrash], [NSNumber numberWithBool:detailPage],
        [NSNumber numberWithBool:showingPoints], [NSNumber numberWithBool:catalogFlow != nil],
        (id)(catalogFlow ? [[catalogChoices picker] selectedKey] : forwardCatalogID) ?: [NSNull null], nil];
}
- (void)navigateLibrary:(NSInteger)direction {
    NSString *destination = [self navigationDestination:direction];
    if (!destination) return;
    if (direction == LMNavigateBack) {
        if (catalogFlow) [self leaveCatalog];
        else if (showingPoints) [self closePoints:pointBack];
        else [self showLibrary:back];
    } else if (Find([snapshot objectForKey:@"catalog"],forwardCatalogID)) {
        [self openCatalogAt:forwardCatalogID];
    } else if (![detailsScroll isHidden]) {
        [self showRestorePoints:restorePoints];
    } else {
        detailPage = YES;
        [self layout];
        [window makeFirstResponder:primary];
    }
}
- (void)showLibrary:(id)sender {
    if ([LMReview activeIn:window] || VMCopyTitle([job name])) return;
    if (viewing) {
        [display releaseInput];
        [owner showWindow:nil];
        if ([owner canOpen] && !owner->catalogFlow) {
            owner->inTrash = NO;
            owner->showingPoints = NO;
            owner->detailPage = YES;
            [owner selectMachine:selected open:NO];
        }
        return;
    }
    if (catalogFlow) { [self leaveCatalog]; return; }
    showingPoints = NO;
    Replace(&forwardCatalogID,nil);
    if (sender != back && inTrash) { [self toggleTrash:nil]; return; }
    Replace(&forwardMachineID, [self navigationDestination:-1]
        ? [selected objectForKey:@"id"] : nil);
    detailPage = NO;
    [self layout];
    [window makeFirstResponder:[listScroll isHidden] ? primary : (NSView *)list];
}
- (void)toggleTrash:(id)sender {
    if (job || [LMReview activeIn:window]) return;
    showingPoints = NO;
    Replace(&forwardMachineID,nil);
    Replace(&forwardPointsMachineID,nil);
    Replace(&forwardCatalogID,nil);
    inTrash = !inTrash;
    detailPage = NO;
    Replace(&selected,[[self items] firstObject]);
    Replace(&problem,nil);
    [self layout];
    [window makeFirstResponder:[listScroll isHidden] ? primary : (NSView *)list];
}
- (void)selectMachine:(NSDictionary *)machine open:(BOOL)open {
    if (job || [LMReview activeIn:window]) return;
    if (selected != machine) {
        Replace(&forwardMachineID,nil);
        Replace(&forwardPointsMachineID,nil);
        Replace(&forwardCatalogID,nil);
        showingPoints = NO;
        Replace(&selected,machine);
        Replace(&problem,nil);
        [detailsScroll resetScroll];
    }
    BOOL compact = [detailsScroll isHidden] || [sidebar isHidden];
    BOOL showDetails = compact && open && !detailPage;
    if (open) Replace(&forwardCatalogID,nil);
    if (open) detailPage = YES;
    [self layout];
    if (showDetails) [window makeFirstResponder:primary];
    else if (open && !inTrash) [self activate:nil];
}

// Library and screen layout

- (void)arrangeSidebar:(NSRect)frame {
    [sidebar setFrame:frame];
    NSRect b = [sidebar bounds];
    CGFloat w = NSWidth(b), h = NSHeight(b), margin = LMSpace4;
    BOOL rtl = LMViewIsRTL(surface);
    [group setAlignment:rtl ? NSRightTextAlignment : NSLeftTextAlignment];
    [group setStringValue:inTrash ? @"Trash" : @"Machines"];
    [group setTextColor:LMColorInk()];
    CGFloat newWidth = VMStyle(add,@"New…",LMIconPlus,NO);
    [add setFrame:LMLogicalRect(b,NSMakeRect(w-margin-newWidth,margin,newWidth,LMSizeTarget),rtl)];
    [add setEnabled:!job];
    [group setFrame:LMLogicalRect(b,NSMakeRect(margin,margin+LMSpace1,w-3*margin-newWidth,LMTypeHeadingHeight),rtl)];
    [cloneSidebar setHidden:inTrash];
    CGFloat cloneWidth = VMStyle(cloneSidebar,@"Clone This Computer…",LMIconCopy,NO);
    CGFloat bottom = h-LMSizeTarget-margin;
    CGFloat extra = inTrash ? 0 : LMSizeTarget+LMSpace2;
    [cloneSidebar setEnabled:!job];
    [cloneSidebar setFrame:LMLogicalRect(b,NSMakeRect(LMSpace2,bottom-extra,cloneWidth,LMSizeTarget),rtl)];
    [listScroll setFrame:NSMakeRect(0,LMSizeOptionRow,w-1,h-2*LMSizeOptionRow-extra)];
    [listScroll setHasVerticalScroller:[[self items] count]*LMSizeOptionRow > NSHeight([listScroll frame])];
    [listScroll tile];
    NSSize size = [listScroll contentSize];
    [list setFrameSize:NSMakeSize(size.width,MAX(size.height,[[self items] count]*LMSizeOptionRow))];
    [list showMachines:[self items] selected:[selected objectForKey:@"id"] hostArch:[self hostArch] owner:self];
    NSString *label = inTrash ? @"All Machines" : [NSString stringWithFormat:@"Trash (%lu)",
        (unsigned long)[[snapshot objectForKey:@"trash"] count]];
    CGFloat tw = VMStyle(trash,label,inTrash ? LMIconBack : LMIconTrash,NO);
    [trash setOutlined:NO];
    [trash setEnabled:!job];
    [trash setFrame:LMLogicalRect(b,NSMakeRect(LMSpace2,bottom,tw,LMSizeTarget),rtl)];
    [sidebar setNeedsDisplay:YES];
}
- (void)arrangeDetails:(NSRect)frame {
    NSString *copyTitle = VMCopyTitle([job name]);
    BOOL copying = copyTitle != nil;
    BOOL machine = selected && !copying;
    BOOL empty = !machine && !copying;
    BOOL live = machine && Live(selected);
    BOOL available = machine && (live || [[selected objectForKey:@"state"] isEqual:@"stopped"] || Busy(selected));
    BOOL stuck = machine && Unanswering(selected), copied = machine && Busy(selected);
    BOOL lowSpace = available && [[selected objectForKey:@"low_space"] boolValue];
    BOOL hasDisc = available && !inTrash && [[selected objectForKey:@"iso"] length];
    BOOL inserted = [[selected objectForKey:@"media"] length] > 0;
    BOOL fromProfile = [[job name] isEqual:@"download"] || [[job name] isEqual:@"clone"];
    // The library has machines and none is chosen, such as after the chosen one went away.
    BOOL unchosen = empty && snapshot && !loadingFailed && [[self items] count];
    BOOL firstRun = empty && !unchosen && !inTrash && !loadingFailed && snapshot;
    NSString *heading, *sub, *action, *note;
    NSInteger icon = -1;
    if (copying) {
        heading = canceling ? @"Canceling…" : copyTitle;
        sub = fromProfile ? [profile objectForKey:@"name"] : [[job name] isEqual:@"create"] ? [source lastPathComponent] : VMName([self items],selected);
        note = @"You can close this window and follow progress in Activities.";
        action = @"Cancel";
    } else if (!snapshot || loadingFailed) {
        heading = loadingFailed ? @"Can’t open the library" : @"Opening your library…";
        sub = @"";
        note = @"";
        action = @"Try Again";
    } else if (unchosen) {
        heading = @"No machine selected";
        sub = @"Choose a machine in the list to see it here.";
        action = @"";
        note = @"";
    } else if (empty) {
        heading = inTrash ? @"No virtual machines in Trash" : @"Create a virtual machine";
        sub = inTrash ? @"Machines you move to Trash also appear in Files." :
            @"A virtual machine is a second computer in a window. Try another system without changing this one.";
        action = inTrash ? @"All Machines" : @"Choose File…";
        icon = inTrash ? LMIconBack : LMIconFolder;
        note = inTrash ? @"" : @"You can also drop an .iso, .img, .raw or .qcow2 file here.";
    } else {
        heading = VMName([self items],selected);
        sub = inTrash ? [NSString stringWithFormat:@"Moved to Trash on %@", LMFormatDateTime(
            [NSDate dateWithTimeIntervalSince1970:[[selected objectForKey:@"trashed"] doubleValue]],nil,LMDateYear)] : VMStateForHost(selected,[self hostArch]);
        if (live && ![[selected objectForKey:@"sandbox"] boolValue]) {
            NSString *acceleration = [selected objectForKey:@"acceleration"];
            if ([acceleration isEqual:@"tcg"]) sub = [sub stringByAppendingString:@" · Slower on this computer"];
        }
        action = !available ? @"Refresh" : inTrash ? @"Restore" : live ? @"Show Screen" : @"Start";
        icon = !available ? LMIconRefresh : inTrash ? LMIconUndo : live ? LMIconComputer : LMIconPlay;
        note = stuck ? @"This machine is on but doesn’t answer. It may be busy, so wait a moment and refresh. If that doesn’t help, choose Force Off in More Actions." :
            copied ? @"A copy of this machine is being made. You can use it again when that is done." :
            !available ? @"Its files may have been moved, or belong to a drive that isn’t connected. Look for them in Files, then refresh." :
            inTrash ? @"Restore here or in Files. Emptying Trash permanently deletes this machine, everything on its disk and its restore points." :
            [[selected objectForKey:@"temporary"] boolValue] ?
                @"Turning off this temporary clone permanently deletes it and everything on its disk. Closing its window leaves it running." :
            [[selected objectForKey:@"sandbox"] boolValue] ?
                ([[selected objectForKey:@"guest_commands"] boolValue] ?
                @"Tools you approve can run programs in this copy. Shut down and open Settings to turn that off." :
                @"Offline copy. Use More Actions to keep it or move it to Trash.") :
            live ? @"Closing the screen leaves this machine on. Shut it down before logging out." :
            inserted ? @"The installer can’t reach this computer’s files. It only sees this machine’s own disk." :
            @"Whatever you do in this machine stays in it.";
    }
    if (job && !copying) {
        sub = [[job name] isEqual:@"inspect"] ? @"Checking the file…" :
            ([[job name] isEqual:@"start"] || [[job name] isEqual:@"finish-install"]) ? @"Starting…" : @"Updating…";
    } else if ([shutdownID isEqual:[selected objectForKey:@"id"]] && live) {
        note = @"The machine was asked to shut down. If it stays on, look at its screen for a question.";
    } else if (lowSpace && !inTrash) {
        note = @"Low space on this computer. Free up space for this machine to run and save changes.";
    }
    if (problem) note = problem;
    [title setStringValue:heading];
    [title setTextColor:LMColorInk()];
    [subtitle setStringValue:sub];
    [subtitle setTextColor:live ? LMColorAccentText() : LMColorMuted()];
    [hint setStringValue:note];
    [hint setTextColor:problem ? LMRawColor(LMPaletteCurrent().critical) : LMColorMuted()];
    [art setHidden:copying || (!snapshot && !loadingFailed)];
    [art setNeedsDisplay:YES];
    [facts setHidden:!available];
    [progress setHidden:!copying];
    [primary setHidden:unchosen || (!snapshot && !loadingFailed)];
    [primary setPrimary:!copying];
    [primary setEnabled:copying ? !canceling : !job && !copied];
    [downloadButton setHidden:!firstRun];
    [downloadButton setEnabled:!job];
    [cloneButton setHidden:!firstRun];
    [cloneButton setEnabled:!job];
    [bootHelp setHidden:!available || copied || inTrash];
    [bootHelp setEnabled:!job];
    [settings setHidden:!available || copied || inTrash || live || [[selected objectForKey:@"temporary"] boolValue]];
    [disc setHidden:!hasDisc || copied || (live && !inserted)];
    [more setHidden:(!available && !stuck) || copied || (!live && [[selected objectForKey:@"temporary"] boolValue])];
    [restorePoints setHidden:!available || copied || inTrash || live || [[selected objectForKey:@"temporary"] boolValue]];
    [more setEnabled:!job];
    [settings setEnabled:!job];
    [disc setEnabled:!job];
    [restorePoints setEnabled:!job];
    CGFloat pw = VMStyle(primary,action,icon,NO);
    CGFloat sw = VMStyle(settings,@"Settings…",LMIconSliders,NO);
    CGFloat mw = VMStyle(more,@"More Actions",LMIconEllipsis,YES);
    [disc setAction:inserted ? @selector(finishInstall:) : @selector(changeMedia:)];
    CGFloat dw = VMStyle(disc,inserted ? @"Installation Finished…" : @"Insert Disc",inserted ? LMIconEject : LMIconDrive,NO);
    CGFloat downloadWidth = VMStyle(downloadButton,@"Download a System…",LMIconDown,NO);
    CGFloat cloneWidth = VMStyle(cloneButton,@"Clone This Computer…",LMIconCopy,NO);
    CGFloat helpWidth = VMStyle(bootHelp,@"Startup Help",LMIconInfo,NSWidth(frame) < LMSizeSheet+LMSpace8);
    NSString *pointsLabel = [NSString stringWithFormat:@"Restore Points (%lu)",(unsigned long)[[self points] count]];
    CGFloat rw = VMStyle(restorePoints,pointsLabel,LMIconHistory,NO);
    [detailsScroll setFrame:frame];
    for (int pass=0; pass<2; pass++) {
        [detailsScroll tile];
        NSSize viewport = [detailsScroll contentSize];
        CGFloat col = MIN(LMSizeSheet,viewport.width-2*LMPageInset(viewport.width));
        CGFloat x = floor((viewport.width-col)/2), y = 0, center = floor(viewport.width/2);
        BOOL rtl = LMViewIsRTL(surface);
        if (![art isHidden]) {
            CGFloat w = live ? MIN(col,LMLayoutNavigationInitial) : firstRun ? LMLayoutNavigationInitial : LMSizeTabMin;
            CGFloat h = round(w*2/3);
            [art setFrame:NSMakeRect(center-w/2,y,w,h)];
            y += h+LMSpace4;
        }
        y = LMPlaceLabel(title,x,y,col,LMTypeTitleHeight,nil)+LMSpace2;
        y = LMPlaceLabel(subtitle,x,y,col,LMTypeBodyHeight,nil)+LMSpace5;
        if (copying) {
            [progress setFrame:NSMakeRect(x,y,col,LMSizeProgressHeight)];
            y += LMSizeProgressHeight+LMSpace6;
        }
        CGFloat groupWidth = pw;
        if (![more isHidden]) groupWidth += mw+LMSpace2;
        if (![settings isHidden]) {
            if (groupWidth+sw+LMSpace2 > col) sw = VMStyle(settings,@"Settings…",LMIconSliders,YES);
            groupWidth += sw+LMSpace2;
        }
        BOOL paired = firstRun && groupWidth+downloadWidth+LMSpace2 <= col;
        if (paired) groupWidth += downloadWidth+LMSpace2;
        NSRect buttons = NSMakeRect(center-floor(groupWidth/2),y,groupWidth,LMSizeTarget);
        CGFloat bx = NSMinX(buttons);
        if (![more isHidden]) {
            [more setFrame:LMLogicalRect(buttons,NSMakeRect(bx,y,mw,LMSizeTarget),rtl)];
            bx += mw+LMSpace2;
        }
        if (![settings isHidden]) {
            [settings setFrame:LMLogicalRect(buttons,NSMakeRect(bx,y,sw,LMSizeTarget),rtl)];
            bx += sw+LMSpace2;
        }
        if (paired) {
            [downloadButton setFrame:LMLogicalRect(buttons,NSMakeRect(bx,y,downloadWidth,LMSizeTarget),rtl)];
            bx += downloadWidth+LMSpace2;
        }
        [primary setFrame:LMLogicalRect(buttons,NSMakeRect(bx,y,pw,LMSizeTarget),rtl)];
        if (firstRun && !paired) {
            y += LMSizeTarget + LMSpace2;
            [downloadButton setFrame:NSMakeRect(center-downloadWidth/2,y,downloadWidth,LMSizeTarget)];
        }
        if (firstRun) {
            y += LMSizeTarget + LMSpace2;
            [cloneButton setFrame:NSMakeRect(center-cloneWidth/2,y,cloneWidth,LMSizeTarget)];
        }
        y += LMSizeTarget + LMSpace5;
        if (![disc isHidden]) {
            BOOL shareRow = ![restorePoints isHidden] && dw+rw+LMSpace2 <= col;
            CGFloat width = shareRow ? dw+rw+LMSpace2 : dw;
            NSRect row = NSMakeRect(center-width/2,y,width,LMSizeTarget);
            [disc setFrame:LMLogicalRect(row,NSMakeRect(NSMinX(row),y,dw,LMSizeTarget),rtl)];
            if (shareRow)
                [restorePoints setFrame:LMLogicalRect(row,NSMakeRect(NSMaxX(row)-rw,y,rw,LMSizeTarget),rtl)];
            y += LMSizeTarget+LMSpace3;
            if (!shareRow && ![restorePoints isHidden]) {
                [restorePoints setFrame:NSMakeRect(center-rw/2,y,rw,LMSizeTarget)];
                y += LMSizeTarget+LMSpace3;
            }
        } else if (![restorePoints isHidden]) {
            [restorePoints setFrame:NSMakeRect(center-rw/2,y,rw,LMSizeTarget)];
            y += LMSizeTarget+LMSpace3;
        }
        if (available) {
            [facts setFrame:NSMakeRect(x,y,col,VMFactCount*LMSpace8)];
            [facts showMachine:selected];
            y += NSHeight([facts frame])+LMSpace4;
        }
        y = LMPlaceLabel(hint,x,y,col,LMTypeLabelHeight,nil);
        CGFloat top = MAX(LMSpace4,floor((viewport.height-y)/2));
        for (NSView *v in [details subviews]) if (![v isHidden])
            [v setFrameOrigin:NSMakePoint(NSMinX([v frame]),NSMinY([v frame])+top)];
        [details setFrameSize:NSMakeSize(viewport.width,MAX(viewport.height,top+y+LMSpace4))];
        // Scroll help with the artwork so it never covers actions or facts.
        [bootHelp setFrame:LMLogicalRect([details bounds],NSMakeRect(viewport.width-helpWidth-LMSpace4,
            LMSpace2,helpWidth,LMSizeTarget),rtl)];
        BOOL scroll = y+2*LMSpace4 > viewport.height;
        if (scroll == [detailsScroll hasVerticalScroller]) break;
        [detailsScroll setHasVerticalScroller:scroll];
    }
}
- (void)arrangePoints:(NSRect)area keyOrder:(NSMutableArray *)order {
    [pointsPage setFrame:area];
    NSRect bounds = [pointsPage bounds];
    BOOL rtl = LMViewIsRTL(surface);
    CGFloat width = MIN(LMLayoutSetupBodyMax,NSWidth(bounds)-2*LMPageInset(NSWidth(bounds)));
    CGFloat x = floor((NSWidth(bounds)-width)/2), y = LMSpace3;
    NSRect column = NSMakeRect(x,y,width,NSHeight(bounds)-2*y);
    NSArray *points = [self points];
    BOOL empty = ![points count];
    CGFloat backWidth = VMStyle(pointBack,@"Back to Machine",LMIconBack,NO);
    CGFloat createWidth = VMStyle(pointCreate,@"Create Restore Point…",LMIconPlus,NO);
    if (!empty && backWidth+createWidth+LMSpace3 > width)
        createWidth = VMButtonLabel(pointCreate,@"Create Restore Point…",@"Create Point…",-1);
    [pointBack setEnabled:!job];
    [pointCreate setEnabled:[self canAddPoint]];
    [pointCreate setPrimary:empty];
    [pointBack setFrame:LMLogicalRect(column,NSMakeRect(x,y,backWidth,LMSizeTarget),rtl)];
    if (backWidth+createWidth+LMSpace3 > width) y += LMSizeTarget+LMSpace2;
    [pointCreate setFrame:LMLogicalRect(column,NSMakeRect(NSMaxX(column)-createWidth,y,createWidth,LMSizeTarget),rtl)];
    [order addObjectsFromArray:[NSArray arrayWithObjects:pointBack,pointCreate,nil]];
    y += LMSizeTarget+LMSpace4;

    NSString *machine = VMName([self items],selected);
    NSString *note = problem ?: pointStatus;
    if (!note) {
        if (job) note = @"Deleting restore point…";
        else if (![[selected objectForKey:@"state"] isEqual:@"stopped"])
            note = @"Shut down this machine to make changes.";
        else if ([points count] >= VMPointLimit)
            note = [NSString stringWithFormat:@"This machine has %lu restore points. Delete one to save or restore another.",
                (unsigned long)VMPointLimit];
        else note = empty ? @"Save the disk and settings so you can return to them later." : @"Newest first · Space used on this computer";
    }
    for (NSTextField *label in [NSArray arrayWithObjects:pointTitle,pointMachine,pointNote,nil])
        [label setAlignment:rtl ? NSRightTextAlignment : NSLeftTextAlignment];
    [pointTitle setStringValue:@"Restore Points"];
    [pointTitle setTextColor:LMColorInk()];
    [pointTitle setFrame:NSMakeRect(x,y,width,LMTypeTitleHeight)];
    y += LMTypeTitleHeight+LMSpace1;
    [pointMachine setStringValue:machine ?: @""];
    [pointMachine setToolTip:machine];
    [[pointMachine cell] setLineBreakMode:NSLineBreakByTruncatingTail];
    [pointMachine setTextColor:LMColorInk()];
    [pointMachine setFrame:NSMakeRect(x,y,width,LMTypeBodyHeight)];
    y += LMTypeBodyHeight+LMSpace2;
    [pointNote setStringValue:note];
    [pointNote setToolTip:note];
    [pointNote setTextColor:problem ? LMRawColor(LMPaletteCurrent().critical) : LMColorMuted()];
    [pointNote setFrame:NSMakeRect(x,y,width,3*LMTypeLabelHeight)];
    y += 3*LMTypeLabelHeight+LMSpace1;

    for (NSView *v in [NSArray arrayWithObjects:pointScroll,pointRestore,pointBranch,pointDelete,nil]) [v setHidden:empty];
    [pointEmpty setHidden:!empty];
    if (empty) {
        [pointList showPoints:points selected:nil owner:self];
        [pointEmpty setStringValue:@"No restore points yet"];
        [pointEmpty setTextColor:LMColorMuted()];
        [pointEmpty setFrame:NSMakeRect(x,floor((y+NSMaxY(column)-LMTypeBodyHeight)/2),width,LMTypeBodyHeight)];
        return;
    }

    CGFloat rw = VMButtonLabel(pointRestore,@"Restore This Point…",@"Restore…",LMIconUndo);
    CGFloat nw = VMStyle(pointBranch,@"New Machine from Point…",LMIconCopy,NO);
    CGFloat dw = VMButtonLabel(pointDelete,@"Delete Restore Point…",@"Delete Point…",LMIconTrash);
    [pointRestore setPrimary:YES];
    BOOL canUsePoint = [self canUseSelectedPoint];
    [pointRestore setEnabled:canUsePoint && [self canAddPoint]];
    [pointBranch setEnabled:canUsePoint];
    [pointDelete setEnabled:canUsePoint];
    CGFloat footer = NSMaxY(column)-LMSizeTarget;
    [order addObject:pointList];
    if (rw+nw+dw+2*LMSpace2 <= width) {
        [pointDelete setFrame:LMLogicalRect(column,NSMakeRect(x,footer,dw,LMSizeTarget),rtl)];
        [pointRestore setFrame:LMLogicalRect(column,NSMakeRect(NSMaxX(column)-rw,footer,rw,LMSizeTarget),rtl)];
        [pointBranch setFrame:LMLogicalRect(column,NSMakeRect(NSMaxX(column)-rw-nw-LMSpace2,footer,nw,LMSizeTarget),rtl)];
        [order addObjectsFromArray:[NSArray arrayWithObjects:pointDelete,pointBranch,pointRestore,nil]];
    } else if (dw+rw+LMSpace2 <= width) {
        [pointRestore setFrame:LMLogicalRect(column,NSMakeRect(NSMaxX(column)-rw,footer,rw,LMSizeTarget),rtl)];
        [pointDelete setFrame:LMLogicalRect(column,NSMakeRect(x,footer,dw,LMSizeTarget),rtl)];
        footer -= LMSizeTarget+LMSpace2;
        [pointBranch setFrame:NSMakeRect(x,footer,width,LMSizeTarget)];
        [order addObjectsFromArray:[NSArray arrayWithObjects:pointBranch,pointDelete,pointRestore,nil]];
    } else {
        [pointDelete setFrame:NSMakeRect(x,footer,width,LMSizeTarget)];
        footer -= LMSizeTarget+LMSpace2;
        [pointBranch setFrame:NSMakeRect(x,footer,width,LMSizeTarget)];
        footer -= LMSizeTarget+LMSpace2;
        [pointRestore setFrame:NSMakeRect(x,footer,width,LMSizeTarget)];
        [order addObjectsFromArray:[NSArray arrayWithObjects:pointRestore,pointBranch,pointDelete,nil]];
    }
    CGFloat listHeight = MAX(1,footer-y-LMSpace3);
    [pointScroll setFrame:NSMakeRect(x,y,width,listHeight)];
    CGFloat rowsHeight = [points count]*LMSizeOptionRow;
    [pointScroll setHasVerticalScroller:rowsHeight > listHeight];
    [pointScroll tile];
    NSSize viewport = [pointScroll contentSize];
    [pointList setFrameSize:NSMakeSize(viewport.width,MAX(rowsHeight,viewport.height))];
    [pointList showPoints:points selected:pointID owner:self];
}
- (void)arrangeGuest:(NSRect)area {
    BOOL focused = [window firstResponder] == display;
    BOOL rtl = LMViewIsRTL(surface);
    BOOL fs = LMWindowIsFullScreen(window);
    BOOL paused = [[selected objectForKey:@"state"] isEqual:@"paused"];
    [display setInputEnabled:!paused];
    CGFloat w = NSWidth(area), gap = LMSpace2, y = NSMinY(area)+gap;
    CGFloat lw = VMStyle(library,@"Machines",LMIconBack,w < LMLayoutListMin+LMLayoutDetailMin);
    CGFloat fw = VMStyle(full,fs ? @"Leave Full Screen" : @"Full Screen",-1,NO);
    CGFloat kw = VMStyle(keyboard,focused ? @"Release Keyboard" : @"Use Keyboard",LMIconKeyboard,!focused && w < LMLayoutSettingsWidth);
    if (focused && w < LMSizeSheet) kw = VMStyle(keyboard,@"Release",LMIconKeyboard,NO);
    CGFloat aw = VMStyle(tools,@"Machine Actions",LMIconEllipsis,YES);
    CGFloat pw = VMStyle(pause,paused ? @"Resume" : @"Pause",-1,NO);
    CGFloat trailing = w-gap;
    [full setHidden:!LMWindowSupportsFullScreen()];
    if (![full isHidden]) {
        trailing -= fw;
        [full setFrame:LMLogicalRect(area,NSMakeRect(trailing,y,fw,LMSizeTarget),rtl)];
        trailing -= gap;
    }
    [tools setFrame:LMLogicalRect(area,NSMakeRect(trailing-aw,y,aw,LMSizeTarget),rtl)];
    trailing -= aw+gap;
    [tools setEnabled:!job];
    [pause setHidden:trailing < lw+kw+pw+4*gap];
    if (![pause isHidden]) {
        trailing -= pw;
        [pause setFrame:LMLogicalRect(area,NSMakeRect(trailing,y,pw,LMSizeTarget),rtl)];
        trailing -= gap;
    }
    [pause setEnabled:!job];
    trailing -= kw;
    [keyboard setFrame:LMLogicalRect(area,NSMakeRect(trailing,y,kw,LMSizeTarget),rtl)];
    [keyboard setEnabled:!paused && [display isConnected]];
    [keyboard setToolTip:focused ? @"Release Keyboard (Left Ctrl+Alt)" : @"Use Keyboard"];
    [library setFrame:LMLogicalRect(area,NSMakeRect(gap,y,lw,LMSizeTarget),rtl)];
    [library setEnabled:!job];
    CGFloat installWidth = VMStyle(guestFinish,@"Installation Finished…",LMIconEject,NO);
    [guestFinish setHidden:focused || ![[selected objectForKey:@"media"] length] ||
        trailing < lw+installWidth+4*gap];
    if (![guestFinish isHidden]) {
        trailing -= installWidth+gap;
        [guestFinish setFrame:LMLogicalRect(area,NSMakeRect(trailing,y,installWidth,LMSizeTarget),rtl)];
        [guestFinish setEnabled:!job];
    }
    // Preserve the release hint and full-screen escape route at every width.
    // The same actions remain in the menu when there is no room here.
    CGFloat reserve = lw+5*gap+LMStableTextWidth(focused ? @"Left Ctrl+Alt releases the keyboard" :
        @"Click the screen to type",LMTypeLabelSize,LMTypeBoldWeight);
    CGFloat soundWidth = VMStyle(soundButton,soundOn ? @"Mute" : @"Unmute",LMIconAudio,NO);
    CGFloat shotWidth = VMStyle(shotButton,@"Save Picture of Screen",LMIconImage,YES);
    [soundButton setHidden:trailing < reserve+soundWidth];
    if (![soundButton isHidden]) {
        trailing -= soundWidth+gap;
        [soundButton setFrame:LMLogicalRect(area,NSMakeRect(trailing,y,soundWidth,LMSizeTarget),rtl)];
        [soundButton setEnabled:!job];
    }
    [shotButton setHidden:trailing < reserve+shotWidth];
    if (![shotButton isHidden]) {
        trailing -= shotWidth+gap;
        [shotButton setFrame:LMLogicalRect(area,NSMakeRect(trailing,y,shotWidth,LMSizeTarget),rtl)];
        [shotButton setEnabled:!job && !captureActivity && [display isConnected]];
        [shotButton setToolTip:@"Save Picture of Screen (Ctrl+S)"];
    }
    CGFloat labelWidth = trailing-lw-4*gap;
    NSString *status = paused ? @"Paused" : focused ? @"Left Ctrl+Alt releases the keyboard" :
        [shutdownID isEqual:[selected objectForKey:@"id"]] ? @"Shutdown requested" : @"Click the screen to type";
    if (focused && LMStableTextWidth(status,LMTypeLabelSize,LMTypeBoldWeight) > labelWidth)
        status = @"Left Ctrl+Alt";
    NSString *label = fs ? [NSString stringWithFormat:@"%@  ·  %@",VMName([self items],selected),status] : status;
    if (LMStableTextWidth(label,LMTypeLabelSize,LMTypeBoldWeight) > labelWidth) label = status;
    [guestLabel setHidden:LMStableTextWidth(label,LMTypeLabelSize,LMTypeBoldWeight) > labelWidth];
    [guestLabel setStringValue:label];
    [guestLabel setTextColor:LMColorMuted()];
    [guestLabel setFrame:LMLogicalRect(area,NSMakeRect(lw+2*gap,y+LMSpace1,MAX(1,labelWidth),LMTypeBodyHeight),rtl)];
    NSRect screen = NSMakeRect(0,NSMinY(area)+LMSizeHeader,w,NSHeight(area)-LMSizeHeader);
    BOOL transferring = transferVerb && job;
    NSRect pixels = screen;
    if (transferring) {
        pixels.origin.y += LMSizeTarget+gap;
        pixels.size.height -= LMSizeTarget+gap;
    }
    [display setFrame:pixels];
    [display setHidden:displayStatus != nil];
    [transferStop setHidden:!transferring];
    [connection setHidden:!displayStatus && !problem && !transferring && !noticeText];
    [retry setHidden:!displayStatus || [displayStatus isEqual:@"Connecting…"]];
    if (![connection isHidden]) {
        NSString *message = displayStatus ?: problem ?: noticeText;
        if (transferring) {
            message = canceling ? @"Canceling…" : [transferVerb isEqual:@"send-text"] ? @"Paste in the machine now" :
                [transferVerb isEqual:@"receive-text"] ? @"Copy text in the machine now" : @"Sending the file…";
            CGFloat stopWidth = VMStyle(transferStop,@"Cancel",-1,NO);
            [transferStop setEnabled:!canceling];
            [transferStop setFrame:LMLogicalRect(area,NSMakeRect(w-stopWidth-gap,NSMinY(screen),stopWidth,LMSizeTarget),rtl)];
        }
        [connection setStringValue:message ?: @""];
        [connection setTextColor:LMColorInk()];
        [connection setDrawsBackground:YES];
        [connection setBackgroundColor:LMColorWindowBg()];
        CGFloat available = transferring ? w-NSWidth([transferStop frame])-2*gap : w;
        CGFloat width = MIN(available-2*gap,LMSizeSheet);
        CGFloat start = (available-width)/2+(rtl ? w-available : 0);
        LMPlaceLabel(connection,start,displayStatus && !transferring ? NSMidY(screen)-LMSpace9 : NSMinY(screen),width,LMTypeBodyHeight,nil);
        CGFloat rw = VMStyle(retry,@"Reconnect",LMIconRefresh,NO);
        [retry setFrame:NSMakeRect((w-rw)/2,NSMaxY([connection frame])+LMSpace4,rw,LMSizeTarget)];
    }
}
- (void)sidebarShowPage:(LMPane)destination { detailPage = destination == LMDetail; }
- (void)layout {
    if ((!retry && !pointDelete) || layoutBusy || closing) return;
    layoutBusy = YES;
    NSRect area = [surface bounds];
    BOOL fs = LMWindowIsFullScreen(window);
    [header setHidden:fs && viewing];
    CGFloat inset = [header isHidden] || !header ? 0 : LMSizeHeader;
    area.origin.y += inset;
    area.size.height -= inset;
    BOOL focused = viewing && [window firstResponder] == display;
    NSString *caption = !viewing ? AppTitle : [NSString stringWithFormat:@"%@  —  %@",
        focused ? @"Left Ctrl+Alt releases keyboard" : AppTitle, VMName([self items],selected)];
    if (viewing && [[selected objectForKey:@"temporary"] boolValue])
        caption = [caption stringByAppendingString:@"  ·  Temporary sandbox · Deleted at shutdown"];
    else if (viewing && [[selected objectForKey:@"sandbox"] boolValue])
        caption = [caption stringByAppendingString:[[selected objectForKey:@"guest_commands"] boolValue] ?
            @"  ·  Sandbox · Tools can run programs" : @"  ·  Sandbox"];
    if (![[window title] isEqual:caption]) [window setTitle:caption];
    if ([window isKeyWindow]) [(owner ?: self)->fullItem setTitle:fs ? @"Leave Full Screen" : @"Enter Full Screen"];
    for (NSView *v in [NSArray arrayWithObjects:display,library,guestFinish,keyboard,full,tools,pause,guestLabel,connection,retry,nil])
        [v setHidden:!viewing];
    [back setAction:@selector(showLibrary:)];
    [back setHidden:YES];
    [bootHelp setHidden:YES];
    BOOL copying = VMCopyTitle([job name]) != nil;
    BOOL timeline = showingPoints && !viewing && !copying && !catalogFlow;
    [pointsPage setHidden:!timeline];
    if (viewing || timeline || catalogFlow) {
        LMSidebarSuspend(surface);
        [sidebar setHidden:YES];
        [detailsScroll setHidden:YES];
    }
    NSMutableArray *order = [NSMutableArray array];
    if (catalogFlow) {
        [catalogFlow setFrame:area];
        [order addObjectsFromArray:[NSArray arrayWithObjects:[catalogArch selectedButton],
            [[catalogChoices picker] list],
            [catalogFlow buttonFor:LMSetupActionLeading],[catalogFlow buttonFor:LMSetupActionSecondary],
            [catalogFlow buttonFor:LMSetupActionPrimary],nil]];
    } else if (viewing) {
        [self arrangeGuest:area];
        [order addObjectsFromArray:[NSArray arrayWithObjects:library,shotButton,soundButton,guestFinish,keyboard,pause,tools,full,retry,transferStop,nil]];
    } else if (timeline) {
        [self arrangePoints:area keyOrder:order];
    } else {
        BOOL split = [[self items] count] && !copying && !loadingFailed;
        LMColumnOptions opts = {.hasList=split, .page=detailPage ? LMDetail : LMList,
            .listWidth=LMLayoutListMin, .rtl=LMViewIsRTL(surface)};
        LMLayout panes = LMSidebarColumns(surface,self,@selector(layout),area,opts);
        LMSidebarHeaderButtons(surface,AppTitle,nil,inset ? @"Machines" : nil);
        [sidebar setHidden:NSWidth(panes.list)==0];
        [detailsScroll setHidden:NSWidth(panes.detail)==0];
        if (NSWidth(panes.list)>0) {
            [sidebar setHidden:NO];
            [self arrangeSidebar:panes.list];
            [order addObjectsFromArray:[NSArray arrayWithObjects:list,add,cloneSidebar,trash,nil]];
        }
        if (NSWidth(panes.detail)>0) {
            [detailsScroll setHidden:NO];
            if (split && NSWidth(panes.list)==0) {
                [back setHidden:NO];
                CGFloat bw = VMStyle(back,inTrash ? @"Trash" : @"Machines",LMIconBack,NO);
                [back setFrame:NSMakeRect(LMSpace2,inset+LMSpace2,bw,LMSizeTarget)];
                panes.detail.origin.y += LMSizeHeader;
                panes.detail.size.height -= LMSizeHeader;
            }
            [self arrangeDetails:panes.detail];
            [order addObjectsFromArray:[NSArray arrayWithObjects:back,more,settings,downloadButton,primary,cloneButton,disc,restorePoints,bootHelp,nil]];
        }
        if (!split && !inTrash && [[snapshot objectForKey:@"trash"] count] && !job && !loadingFailed) {
            [back setHidden:NO];
            [back setAction:@selector(toggleTrash:)];
            CGFloat bw = VMStyle(back,@"Trash",LMIconTrash,NO);
            [back setFrame:NSMakeRect(LMSpace2,inset+LMSpace2,bw,LMSizeTarget)];
        }
    }
    // A single visible control must never become its own nextKeyView.
    // GNUstep walks that chain while hiding the old page.
    NSMutableArray *visible = [NSMutableArray array];
    for (NSView *v in order) if (![v isHiddenOrHasHiddenAncestor] &&
        (![v isKindOfClass:[NSControl class]] || [(NSControl *)v isEnabled])) [visible addObject:v];
    Replace(&keyOrder,visible);
    NSView *first = [visible firstObject];
    id focus = [window firstResponder];
    if (![LMReview activeIn:window] && [focus isKindOfClass:[NSView class]] && [focus isHiddenOrHasHiddenAncestor])
        [window makeFirstResponder:first];
    if (!viewing) [self syncPreview];
    [surface setNeedsDisplay:YES];
    layoutBusy = NO;
}

// One asynchronous command path

- (BOOL)launch:(LMHelper *)task arguments:(NSArray *)args {
    NSArray *command = [LMHelper commandFromEnvironment:"LUMEN_VM_CLI"
        standard:[NSArray arrayWithObject:@"/usr/bin/lumen-vm"] action:@"--json"];
    command = [[command arrayByAddingObject:[task name]] arrayByAddingObjectsFromArray:args];
    return [task launch:command input:task == job ? input : nil
        mergeReports:VMCopyTitle([task name]) != nil || [[task name] isEqual:@"send-file"]];
}
- (void)refresh {
    if (owner) { [owner refresh]; return; }
    if (query || quitting || ((job || [LMReview activeIn:window]) && ![screens count])) return;
    query = [[LMHelper alloc] initWithName:@"library" delegate:self];
    if (![self launch:query arguments:[NSArray array]]) [self task:query finished:1];
}
- (void)run:(NSString *)verb machine:(NSDictionary *)machine extra:(NSArray *)options {
    if (job || [LMReview activeIn:window] || closing) return;
    [query abandon:YES];
    Replace(&query,nil); Replace(&queryReply,nil);
    Replace(&problem,nil);
    Replace(&pointStatus,nil);
    NSMutableArray *args = [NSMutableArray array];
    if (machine) {
        [args addObject:[machine objectForKey:@"id"]];
        [args addObject:@"--if-revision"];
        [args addObject:[machine objectForKey:@"revision"]];
    }
    if (options) [args addObjectsFromArray:options];
    job = [[LMHelper alloc] initWithName:verb delegate:self];
    NSString *copyTitle = VMCopyTitle(verb);
    activity = [LMActivity begin:copyTitle ?: (transferVerb ? @"Sharing with a virtual machine" : @"Updating a virtual machine")
        owner:self show:@selector(showWindow:) stop:copyTitle ? @selector(cancelCopy:) : transferVerb ? @selector(stopTransfer:) : NULL];
    [activity setAppIdentifier:@"org.lumenstep.virtual-machines"];
    [activity setStatusText:([verb isEqual:@"download"] || [verb isEqual:@"clone"]) ? [profile objectForKey:@"name"] : machine ? [machine objectForKey:@"name"] : [source lastPathComponent]];
    if (copyTitle) {
        canceling = NO;
        [progress setCompleted:0 total:0 label:[verb isEqual:@"download"] ? @"Downloading installer" : @"Copying files"];
        [progress setWorkingDelayed:YES];
        [detailsScroll resetScroll];
    }
    [self layout];
    if (copyTitle && [window isKeyWindow]) [window makeFirstResponder:primary];
    if (![self launch:job arguments:args]) [self task:job finished:1];
}
- (void)cancelCopy:(id)sender {
    if (!VMCopyTitle([job name]) || canceling ||
        ([sender isKindOfClass:[LMActivity class]] && sender != activity)) return;
    canceling = YES;
    [job requestCancellation];
    [activity setStatusText:@"Canceling…"];
    [self layout];
}
- (void)task:(LMHelper *)task report:(NSDictionary *)report {
    if (task == query) Replace(&queryReply,report);
    if (task != job) return;
    if ([report objectForKey:@"done"]) {
        NSUInteger n = [[report objectForKey:@"done"] unsignedLongLongValue];
        NSUInteger total = [[report objectForKey:@"total"] unsignedLongLongValue];
        [progress setCompleted:n total:total label:[[task name] isEqual:@"download"] ? @"Downloading installer" : @"Copying files"];
        [activity setProgressCompleted:n total:total];
    } else Replace(&reply,report);
}
- (void)trackGuest:(NSDictionary *)m {
    NSString *key = [m objectForKey:@"id"];
    LMActivity *entry = [guests objectForKey:key];
    if (!entry) {
        entry = [LMActivity begin:@"Virtual machine" owner:self show:@selector(showWindow:) stop:NULL];
        [entry setAppIdentifier:@"org.lumenstep.virtual-machines"];
        [guests setObject:entry forKey:key];
    }
    [entry setStatusText:[NSString stringWithFormat:@"%@ · %@",[m objectForKey:@"name"],VMState(m)]];
}
- (void)updateActivities {
    NSArray *all = [snapshot objectForKey:@"machines"];
    for (NSString *key in [guests allKeys]) {
        if (!Live(Find(all,key))) {
            [[guests objectForKey:key] finish];
            [guests removeObjectForKey:key];
        }
    }
    for (NSDictionary *m in all) if (Live(m)) [self trackGuest:m];
}
- (void)receivedLibrary:(NSDictionary *)result {
    BOOL initial = !snapshot, nothing = ![[self items] count];
    if (![result isEqual:snapshot] || loadingFailed) {
        if (loadingFailed) Replace(&problem,nil);
        loadingFailed = NO;
        Replace(&snapshot,result);
        [self updateActivities];
        NSString *identifier = initial ? [[NSUserDefaults standardUserDefaults] stringForKey:@"Selected"] :
            [selected objectForKey:@"id"];
        // Follow the selected machine when Files restores it.
        if (inTrash && Find([snapshot objectForKey:@"machines"],identifier)) inTrash = NO;
        NSDictionary *match = Find([self items],identifier);
        if (!match && !initial) {
            if (showingPoints) Replace(&problem,@"This machine is no longer in the library.");
            detailPage = NO;
            showingPoints = NO;
            Replace(&forwardMachineID,nil);
            Replace(&forwardPointsMachineID,nil);
        }
        // A machine that went away by itself leaves nothing selected. The next
        // command must not reach a machine the person did not choose.
        Replace(&selected,match ?: initial || nothing ? [[self items] firstObject] : nil);
        if (showingPoints && pointID && ![self selectedPoint]) {
            Replace(&pointID,[[[self points] firstObject] objectForKey:@"id"]);
            Replace(&pointStatus,nil);
        }
        if (!Live(Find([snapshot objectForKey:@"machines"],shutdownID))) Replace(&shutdownID,nil);
        [self layout];
        if (initial) {
            [window makeFirstResponder:selected ? (NSView *)list : primary];
            if (selected) [list scrollRectToVisible:[list rectForRow:[[self items] indexOfObject:selected]]];
        }
    }
    // Its buttons went with it. The list has the keyboard, with no row chosen.
    id focus = [window firstResponder];
    if (!selected && [[self items] count] && ![LMReview activeIn:window]
        && (![focus isKindOfClass:[NSView class]] || [focus isHiddenOrHasHiddenAncestor])) [window makeFirstResponder:list];
    if (pendingOpen && ![LMReview activeIn:window]) {
        NSString *target = [[pendingOpen retain] autorelease];
        Replace(&pendingOpen,nil);
        [self presentTarget:target];
    }
}
- (void)publishPointJobResult:(NSDictionary *)result verb:(NSString *)verb {
    NSMutableArray *machines = [NSMutableArray arrayWithArray:[snapshot objectForKey:@"machines"]];
    NSString *identifier = [result objectForKey:@"id"];
    NSDictionary *previous = Find(machines,identifier);
    if (previous) [machines replaceObjectAtIndex:[machines indexOfObjectIdenticalTo:previous] withObject:result];
    else {
        [machines addObject:result];
        [machines sortUsingDescriptors:[NSArray arrayWithObjects:
            [NSSortDescriptor sortDescriptorWithKey:@"name" ascending:YES selector:@selector(caseInsensitiveCompare:)],
            [NSSortDescriptor sortDescriptorWithKey:@"id" ascending:YES],nil]];
    }
    NSMutableDictionary *updated = [NSMutableDictionary dictionaryWithDictionary:snapshot];
    [updated setObject:machines forKey:@"machines"];
    Replace(&snapshot,updated);
    if ([verb isEqual:@"duplicate"] || [verb isEqual:@"sandbox"]) {
        showingPoints = NO;
        Replace(&pointID,nil);
        [detailsScroll resetScroll];
    } else if ([verb isEqual:@"save-point"]) {
        Replace(&pointID,[[[result objectForKey:@"points"] firstObject] objectForKey:@"id"]);
    } else if ([verb isEqual:@"delete-point"]) {
        NSArray *points = [result objectForKey:@"points"];
        NSArray *oldPoints = [previous objectForKey:@"points"];
        NSDictionary *removed = Find(oldPoints,pointID);
        NSUInteger index = removed ? [oldPoints indexOfObjectIdenticalTo:removed] : 0;
        Replace(&pointID,[points count] ? [[points objectAtIndex:MIN(index,[points count]-1)] objectForKey:@"id"] : nil);
    }
}
- (void)focusPoints {
    NSView *focus = [[self points] count] ? (NSView *)pointList : [pointCreate isEnabled] ? (NSView *)pointCreate : pointBack;
    [window makeFirstResponder:focus];
    NSDictionary *point = [self selectedPoint];
    if (point) [pointList lumenAccessibilityFocusAtIndex:[[self points] indexOfObjectIdenticalTo:point]];
}
#include "GuestActions.inc"

- (void)task:(LMHelper *)task finished:(int)status {
    NSString *verb = [[[task name] retain] autorelease];
    NSString *fallback = @"Virtual Machines couldn’t read your library. Try again. If it keeps happening, install Virtual Machines again from Store.";
    if (task == query) {
        NSDictionary *result = [queryReply autorelease];
        queryReply = nil;
        Replace(&query,nil);
        if (!status && [result objectForKey:@"machines"]) {
            [self syncScreens:result];
            if (!job && ![LMReview activeIn:window]) [self receivedLibrary:result];
        } else if (job || [LMReview activeIn:window]) return;
        else if (!loadingFailed) {
            loadingFailed = YES;
            [self showProblem:[result objectForKey:@"error"] ?: fallback];
        }
        return;
    }
    if (task != job) return;
    NSDictionary *result = [reply autorelease];
    reply = nil;
    Replace(&job,nil);
    // A refresh started during this operation can predate its result.
    [query abandon:YES]; Replace(&query,nil); Replace(&queryReply,nil);
    [activity finish]; activity = nil;
    BOOL imported = [verb isEqual:@"create"] || [verb isEqual:@"download"] || [verb isEqual:@"clone"];
    if (imported) { Replace(&source,nil); Replace(&profile,nil); }
    BOOL copying = VMCopyTitle(verb) != nil;
    if (copying) {
        [progress setWorkingDelayed:NO];
        [progress setActive:NO];
    }
    if (quitting) { [NSApp replyToApplicationShouldTerminate:YES]; return; }
    if (transferVerb) {
        [self transferFinished:result success:!status && [[result objectForKey:@"id"] isEqual:[selected objectForKey:@"id"]]];
        return;
    }
    BOOL cancellationRequested = canceling;
    canceling = NO;
    if ([verb isEqual:@"inspect"]) {
        if (status || ![[result objectForKey:@"compatible"] boolValue]) {
            NSString *reason = [result objectForKey:@"error"] ?: [result objectForKey:@"warning"] ?: fallback;
            Replace(&source,nil);
            Replace(&fingerprint,nil);
            [self layout];
            [LMReview presentIn:window header:[self inset] title:@"This file can’t be used"
                explanation:reason confirm:nil target:nil action:NULL];
        } else {
            Replace(&profile,result);
            [self layout];
            [self edit:nil];
        }
        return;
    }
    if (status || ![result objectForKey:@"id"]) {
        NSString *error = [result objectForKey:@"error"] ?: (cancellationRequested ?
            @"The copy stopped. Check the library before trying again." : fallback);
        if ([verb isEqual:@"clone"] && cancellationRequested) {
            [self layout];
            LMAnnounce(surface,@"Cloning canceled.");
        } else if ([verb isEqual:@"clone"] && [window isVisible]) {
            [self layout];
            [LMReview presentIn:window header:[self inset] title:@"Couldn’t clone this computer"
                explanation:error confirm:nil target:nil action:NULL];
        } else if ([verb isEqual:@"download"] && cancellationRequested) {
            [self layout];
            LMAnnounce(surface,@"Download canceled.");
        } else if ([verb isEqual:@"download"] && [window isVisible]) {
            [self layout];
            LMReview *sheet = [LMReview presentIn:window header:[self inset] title:@"Couldn’t download the installer"
                explanation:error confirm:@"Choose a System…" target:self action:@selector(chooseAgain:)];
            [sheet setConstructive:YES];
        } else if ([verb isEqual:@"eject"] && [window isVisible]) {
            [self layout];
            [LMReview presentIn:window header:[self inset] title:@"The installer is still attached"
                explanation:error confirm:nil target:nil action:NULL];
        } else if ([verb isEqual:@"trash"] && [[result objectForKey:@"full"] boolValue] && [window isVisible] &&
                   [[selected objectForKey:@"state"] isEqual:@"stopped"]) {
            [self layout];
            [self offerDeletion:[NSString stringWithFormat:@"“%@” couldn’t be moved to Trash",VMName([self items],selected)]
                explanation:@"This computer is full. To keep the machine, choose Cancel, then empty the Trash or delete files you don’t need.\n\nYou can also delete the machine right now. Everything on its disk and all of its restore points would be gone for good."];
        } else [self showProblem:error];
        if (showingPoints && [window isKeyWindow]) [self focusPoints];
        [self refresh];
        return;
    }
    NSString *notice = nil;
    if ([verb isEqual:@"save-point"]) notice = @"Restore point saved.";
    if ([verb isEqual:@"delete-point"]) notice = @"Restore point deleted.";
    if ([verb isEqual:@"restore-point"]) notice = @"Restored. You can return to the previous state with the new “Before restore” point.";
    if ([verb isEqual:@"duplicate"]) notice = @"New machine ready. Its network is offline.";
    if ([verb isEqual:@"sandbox"]) notice = @"Sandbox ready. It is offline and shares nothing.";
    if ([verb isEqual:@"keep"]) notice = @"Machine kept. Tools can’t run programs in it.";
    if (notice) {
        [self publishPointJobResult:result verb:verb];
        Replace(&pointStatus,showingPoints ? notice : nil);
    }
    if (imported || [verb isEqual:@"restore"]) inTrash = NO;
    if (imported) showingPoints = NO;
    if ([verb isEqual:@"trash"] || [verb isEqual:@"purge"]) {
        // After the person's own Move to Trash, the next machine takes its place.
        NSMutableArray *keys = [NSMutableArray array];
        for (NSDictionary *each in [self items]) [keys addObject:[each objectForKey:@"id"]];
        NSString *gone = [selected objectForKey:@"id"];
        NSMutableSet *left = [NSMutableSet setWithArray:keys];
        if (gone) [left removeObject:gone];
        NSString *next = gone ? LMCollectionNeighborKey(keys,[keys indexOfObject:gone],left) : nil;
        detailPage = NO;
        Replace(&selected,Find([self items],next));
    } else {
        Replace(&selected,result);
        detailPage = YES;
    }
    if (imported && !cancellationRequested) {
        [self run:@"start" machine:result extra:nil];
        return;
    }
    if ([verb isEqual:@"shutdown"]) Replace(&shutdownID,[result objectForKey:@"id"]);
    if (([verb isEqual:@"start"] || [verb isEqual:@"finish-install"]) && Live(result)) {
        // A closed window still needs an activity before the last job ends.
        [self trackGuest:result];
        if ([window isVisible]) [self showGuest];
    }
    if (!Live(selected) && viewing) {
        [self closeGuest];
        return;
    }
    [self layout];
    if (notice && [window isVisible]) {
        LMAnnounce(surface,notice);
        if (showingPoints && [window isKeyWindow]) [self focusPoints];
        else if ([verb isEqual:@"duplicate"] || [verb isEqual:@"sandbox"]) {
            [list scrollRectToVisible:[list rectForRow:[[self items] indexOfObjectIdenticalTo:selected]]];
            if ([window isKeyWindow]) [window makeFirstResponder:primary];
        }
    }
    [self refresh];
}

// A download begins only after reviewing the chosen installer and hardware.
// The catalog is part of the offline library snapshot.
- (void)chooseAgain:(LMReview *)sheet {
    if ([sheet confirmed]) [self openCatalog:nil];
}
- (void)catalogChanged:(LMOptionPicker *)picker {
    NSDictionary *item = Find([snapshot objectForKey:@"catalog"],[picker selectedKey]);
    NSString *host = [[NSURL URLWithString:[item objectForKey:@"url"]] host];
    BOOL emulated = item && ![[item objectForKey:@"arch"] isEqual:[self hostArch]];
    NSString *caption = item ? [NSString stringWithFormat:
        emulated ? @"%@ from %@ · Slower on this computer" : @"%@ from %@ · Checked before it starts",
        VMSize([item objectForKey:@"size"]),host] : @"Choose a system to continue.";
    [catalogChoices setCaption:caption attention:NO];
}
- (void)populateCatalogForArch:(NSString *)arch preferOS:(NSString *)osName selected:(NSString *)identifier {
    NSMutableArray *choices = [NSMutableArray array];
    NSString *firstKey = nil, *preferredKey = nil;
    for (NSDictionary *item in [snapshot objectForKey:@"catalog"]) {
        if (![[item objectForKey:@"arch"] isEqual:arch]) continue;
        NSString *key = [item objectForKey:@"id"];
        LMOption *option = [LMOption optionWithKey:key title:[item objectForKey:@"name"]
            detail:[item objectForKey:@"description"]];
        option->icon = LMIconComputer;
        option->image = [VMSystemImage([item objectForKey:@"os"]) retain];
        [choices addObject:option];
        if (!firstKey) firstKey = key;
        if ([key isEqual:identifier] || (!preferredKey && [[item objectForKey:@"os"] isEqual:osName]))
            preferredKey = key;
    }
    [catalogChoices setOptions:choices selected:preferredKey ?: firstKey];
    [self catalogChanged:[catalogChoices picker]];
}
- (void)catalogArchChanged:(LMSegments *)sender {
    NSInteger idx = [sender selectedIndex];
    if (idx < 0 || idx >= (NSInteger)[catalogArches count]) return;
    NSDictionary *current = Find([snapshot objectForKey:@"catalog"],[[catalogChoices picker] selectedKey]);
    [self populateCatalogForArch:[catalogArches objectAtIndex:idx] preferOS:[current objectForKey:@"os"] selected:nil];
    [self layout];
    if (![LMReview activeIn:window])
        [window makeFirstResponder:[sender selectedButton]];
}
- (void)openCatalog:(id)sender {
    [self openCatalogAt:nil];
}
- (void)openCatalogAt:(NSString *)identifier {
    if (![self canOpen] || catalogFlow) return;
    NSArray *catalog = [snapshot objectForKey:@"catalog"];
    NSDictionary *previous = Find(catalog,identifier);
    Replace(&forwardCatalogID,nil);
    if (![catalog count]) {
        [self showProblem:@"There is nothing to download right now. Choose a file you already have instead."];
        return;
    }
    Replace(&problem,nil);
    NSString *host = [self hostArch];
    NSString *other = [host isEqual:@"arm64"] ? @"amd64" : @"arm64";
    Replace(&catalogArches,[NSArray arrayWithObjects:host,other,nil]);
    NSInteger initialIndex = 0;
    BOOL hasHost = NO;
    for (NSDictionary *item in catalog) {
        if ([[item objectForKey:@"arch"] isEqual:host]) { hasHost = YES; break; }
    }
    if (previous ? [[previous objectForKey:@"arch"] isEqual:other] : !hasHost) initialIndex = 1;
    catalogFlow = [[[LMSetupFlow alloc] initWithFrame:[surface bounds] delegate:self] autorelease];
    [surface addSubview:catalogFlow];
    catalogChoices = [[[LMSetupChooser alloc] initWithName:@"Operating systems" searchable:NO compact:NO] autorelease];
    catalogPane = [[[VMCatalogPane alloc] initWithArches:[NSArray arrayWithObjects:@"This computer",VMArchLabel(other),nil]
        chooser:catalogChoices target:self action:@selector(catalogArchChanged:)] autorelease];
    catalogArch = [catalogPane archSegments];
    [catalogArch setSelectedIndex:initialIndex];
    [[catalogChoices picker] setTarget:self changed:@selector(catalogChanged:)];
    [self populateCatalogForArch:[catalogArches objectAtIndex:initialIndex] preferOS:nil selected:[previous objectForKey:@"id"]];
    LMSetupPage *page = [LMSetupPage pageWithIdentifier:@"catalog" title:@"Choose an operating system"
        message:@"The system is downloaded, checked and started in its own window. Nothing on this computer is replaced."];
    page->icon = LMIconDown;
    page->shape = 3;
    page->body = [catalogPane retain];
    page->focus = [[[catalogChoices picker] list] retain];
    page->leading = @"Back";
    page->secondary = @"Choose File…";
    page->primary = @"Continue";
    [catalogFlow present:page forward:YES animated:NO];
    [self layout];
}
- (void)closeCatalog {
    if (!catalogFlow) return;
    [window makeFirstResponder:nil];
    [[catalogChoices picker] setTarget:nil changed:NULL];
    [catalogFlow removeFromSuperview];
    catalogFlow = nil;
    catalogPane = nil;
    catalogArch = nil;
    catalogChoices = nil;
    Replace(&catalogArches,nil);
    [self layout];
    if (showingPoints) [self focusPoints];
    else [window makeFirstResponder:![sidebar isHidden] ? add : [downloadButton isHidden] ? primary : downloadButton];
}
- (void)leaveCatalog {
    if (!catalogFlow || job || [LMReview activeIn:window]) return;
    Replace(&forwardCatalogID,[[catalogChoices picker] selectedKey]);
    [self closeCatalog];
}
- (void)setupFlow:(LMSetupFlow *)flow perform:(LMSetupAction)action {
    if (job || flow != catalogFlow || [LMReview activeIn:window]) return;
    if (action == LMSetupActionLeading) { [self leaveCatalog]; return; }
    if (action == LMSetupActionSecondary) { [self choose:nil]; return; }
    NSDictionary *entry = Find([snapshot objectForKey:@"catalog"],[[catalogChoices picker] selectedKey]);
    if (!entry) { [catalogChoices setCaption:@"Choose an available system." attention:YES]; return; }
    Replace(&profile,entry);
    [self edit:nil];
}

- (void)bootHelp:(id)sender {
    if (![self allows:_cmd]) return;
    [display releaseInput];
    NSString *tips = [[selected objectForKey:@"boot_tips"] componentsJoinedByString:@"\n\n"];
    if (![tips length]) tips = @"Choose Machines, then Refresh. If the machine still doesn’t start, look for its files in Files.";
    NSString *question = [NSString stringWithFormat:@"Starting “%@”",VMName([self items],selected)];
    [LMReview presentIn:window header:[self inset] title:question explanation:tips confirm:nil target:nil action:NULL];
}
- (void)finishInstall:(id)sender {
    if (![self allows:_cmd]) return;
    [display releaseInput];
    Replace(&reviewed,selected);
    BOOL live = Live(reviewed);
    NSString *message = live ?
        @"If the installer asks you to remove the disc, eject it here. Then follow its restart instructions inside the machine. If it hasn’t finished, choose Cancel." :
        @"This removes the installer disc and starts the installed system. You can insert the disc again while the machine is shut down.";
    if (!live && [[reviewed objectForKey:@"network"] isEqual:@"nat"])
        message = [message stringByAppendingString:@" This machine shares your network connection."];
    LMReview *sheet = [LMReview presentIn:window header:[self inset]
        title:[NSString stringWithFormat:@"Finished installing “%@”?",VMName([self items],reviewed)]
        explanation:message confirm:live ? @"Eject Disc" : @"Eject and Start" target:self action:@selector(confirmInstallation:)];
    [sheet setConstructive:YES];
}
- (void)confirmInstallation:(LMReview *)sheet {
    if ([sheet confirmed]) {
        BOOL live = Live(reviewed);
        [self run:live ? @"eject" : @"finish-install" machine:reviewed
            extra:live ? nil : [NSArray arrayWithObject:@"--yes"]];
    }
    Replace(&reviewed,nil);
}

// Create and edit

- (void)choose:(id)sender {
    if (![self canOpen]) return;
    NSOpenPanel *panel = [NSOpenPanel openPanel];
    [panel setTitle:@"Choose an Installer or Disk File"];
    [panel setPrompt:@"File"];
    [panel setResolvesAliases:NO];
    NSString *downloads = [NSHomeDirectory() stringByAppendingPathComponent:@"Downloads"];
    [panel setDirectory:[[NSFileManager defaultManager] fileExistsAtPath:downloads] ? downloads : NSHomeDirectory()];
    [panel setCanChooseDirectories:NO];
    [panel setCanChooseFiles:YES];
    [panel setAllowsMultipleSelection:NO];
    if ([panel runModalForTypes:ImageTypes()] == NSOKButton) [self presentTarget:[panel filename]];
}
- (void)presentTarget:(NSString *)path {
    if (!snapshot || job || [LMReview activeIn:window]) {
        Replace(&pendingOpen,path);
        return;
    }
    [self closeCatalog];
    Replace(&problem,nil);
    if ([path hasPrefix:@"lumen-vm:"]) {
        NSDictionary *machine = Find([snapshot objectForKey:@"machines"],[path substringFromIndex:9]);
        if (!machine) { [self showProblem:@"This machine is no longer in the library."]; return; }
        inTrash = NO;
        showingPoints = NO;
        detailPage = YES;
        [self selectMachine:machine open:NO];
        if (Live(machine)) [self showGuest];
        return;
    }
    if ([path hasPrefix:@"file:"]) path = [[NSURL URLWithString:path] path];
    struct stat st;
    if (![path isAbsolutePath] || ![ImageTypes() containsObject:[[path pathExtension] lowercaseString]] ||
        lstat([path fileSystemRepresentation],&st) || !S_ISREG(st.st_mode)) {
        [self showProblem:@"Choose an installer or disk file on this computer. Its name ends in .iso, .img, .raw or .qcow2."];
        return;
    }
    Replace(&fingerprint,VMFingerprint(st));
    Replace(&source,path);
    [self run:@"inspect" machine:nil extra:[NSArray arrayWithObjects:path,@"--if-source",fingerprint,nil]];
}
- (void)addSwitch:(NSString *)key label:(NSString *)label to:(LMFormSheet *)sheet help:(NSString *)help {
    LMChoice *choice = [[[LMChoice alloc] initWithFrame:NSZeroRect pullsDown:NO] autorelease];
    [choice addItemsWithTitles:[NSArray arrayWithObjects:@"Off",@"On",nil]];
    [choice selectItemAtIndex:[[reviewed objectForKey:key] boolValue]];
    [choice setToolTip:label];
    [sheet addControl:key label:label control:choice help:help];
}
- (NSString *)hardwareSuggestionForProfile:(NSDictionary *)data arch:(NSString *)arch {
    NSNumber *cpus = [data objectForKey:@"cpus"];
    NSString *disk = [data objectForKey:@"disk_bytes"] ? VMSize([data objectForKey:@"disk_bytes"]) :
        [NSString stringWithFormat:@"%@ GB",[data objectForKey:@"disk"]];
    return [NSString stringWithFormat:@"%@%@ memory · %@ %@ · %@ disk",
        [arch isEqual:[self hostArch]] ? @"" : [VMArchLabel(arch) stringByAppendingString:@" · "],VMMemory(data),cpus,[cpus integerValue] == 1 ? @"processor" : @"processors",disk];
}
- (void)sheetArchChanged:(LMChoice *)sender {
    LMFormSheet *sheet = (LMFormSheet *)[LMReview activeIn:window];
    if (![sheet isKindOfClass:[LMFormSheet class]]) return;
    NSString *host = [self hostArch];
    NSString *other = [host isEqual:@"arm64"] ? @"amd64" : @"arm64";
    NSString *arch = [sender indexOfSelectedItem] == 1 ? other : host;
    BOOL isAMD64 = [arch isEqual:@"amd64"];
    LMChoice *boot = (LMChoice *)[sheet controlForKey:@"firmware"];
    if (boot) {
        if (!isAMD64) [boot selectItemAtIndex:0];
        [boot setEnabled:isAMD64];
        [boot setNeedsDisplay:YES];
    }
    LMFormInput *nameInput = (LMFormInput *)[sheet fieldForKey:@"name"];
    if (nameInput && profile) {
        NSString *suggestion = [self hardwareSuggestionForProfile:profile arch:arch];
        [nameInput->help autorelease];
        nameInput->help = [suggestion copy];
        if (!nameInput->invalid) [nameInput->hint setStringValue:suggestion];
    }
    [sheet resizeSubviewsWithOldSize:NSZeroSize];
    [sheet rebuildFocusRing];
}
- (void)edit:(id)sender {
    if (![self canOpen]) return;
    BOOL downloading = [profile objectForKey:@"url"] != nil;
    BOOL creating = source != nil || downloading;
    BOOL installer = downloading || [[[source pathExtension] lowercaseString] isEqual:@"iso"];
    if (!creating && (inTrash || ![[selected objectForKey:@"state"] isEqual:@"stopped"])) return;
    Replace(&reviewed,creating ? profile : selected);
    NSString *host = [self hostArch];
    NSString *other = [host isEqual:@"arm64"] ? @"amd64" : @"arm64";
    NSString *guestArch = [reviewed objectForKey:@"arch"] ?: host;
    BOOL crossArch = ![guestArch isEqual:host];
    NSString *name = [reviewed objectForKey:@"name"];
    NSString *message = downloading ? [NSString stringWithFormat:
        @"This computer will download %@ from %@ and check it. The machine gets its own disk and can’t change your files.",
        VMSize([profile objectForKey:@"size"]),[[NSURL URLWithString:[profile objectForKey:@"url"]] host]] :
        creating ? [NSString stringWithFormat:installer ?
        @"Start from a copy of “%@”. The machine gets its own disk and can’t change your files." :
        @"Start from a copy of “%@”. Your file stays as it is, and the machine can’t change your other files.",
        [source lastPathComponent]] :
        @"These settings apply to this machine the next time it starts.";
    if (downloading && crossArch) {
        NSString *tag = VMArchLabel(guestArch);
        if ([name rangeOfString:tag options:NSCaseInsensitiveSearch].location == NSNotFound) {
            NSString *tagged = [NSString stringWithFormat:@"%@ (%@)",name,tag];
            if ([tagged length] <= 80) name = tagged;
        }
        message = [message stringByAppendingFormat:
            @" It is made for %@ computers, so it is slower on this one.",tag];
    }
    if ([[profile objectForKey:@"warning"] length])
        message = [message stringByAppendingFormat:@"\n\n%@",[profile objectForKey:@"warning"]];
    LMFormSheet *sheet = [LMFormSheet presentFormIn:window header:[self inset]
        title:creating ? @"New Virtual Machine" : @"Machine Settings" explanation:message
        confirm:downloading ? @"Download and Start" : creating ? @"Create and Start" : @"Save" target:self action:@selector(save:)];
    [sheet setValidator:self];
    NSString *suggestion = creating ? [self hardwareSuggestionForProfile:profile arch:guestArch] :
        @"Choose a name you’ll recognize in the library.";
    [sheet addField:@"name" label:@"Name" required:YES value:name help:suggestion
        remedy:@"Use 1 to 80 characters on one line."];
    BOOL sandboxed = [[reviewed objectForKey:@"sandbox"] boolValue];
    LMChoice *net = [[[LMChoice alloc] initWithFrame:NSZeroRect pullsDown:NO] autorelease];
    [net addItemsWithTitles:[NSArray arrayWithObjects:@"Offline",@"Use this computer’s connection",nil]];
    [net selectItemAtIndex:[[reviewed objectForKey:@"network"] isEqual:@"nat"]];
    [net setToolTip:@"Network"];
    [net setEnabled:!sandboxed];
    [sheet addControl:@"network" label:@"Network" control:net
        help:sandboxed ? @"A sandbox stays offline. To connect it, choose Keep Sandbox first." :
            @"Connected, the machine can reach the internet, the other devices on your network and this computer."];
    if (!creating) {
        if (sandboxed) {
            [self addSwitch:@"guest_commands" label:@"Let tools run programs" to:sheet
                help:@"Tools you approve, such as Assistant, can run programs in this copy, also as its administrator. The copy needs the helper program “qemu-guest-agent”."];
        } else {
            [self addSwitch:@"clipboard" label:@"Share text" to:sheet
                help:@"Send or get copied text, one piece at a time. Nothing is shared by itself."];
            [self addSwitch:@"files" label:@"Send files" to:sheet
                help:@"Send one file at a time. No folders are shared."];
        }
        [self addSwitch:@"sound" label:@"Play sound" to:sheet help:@"Only while the machine’s screen is open. It can’t use your microphone."];
        [self addSwitch:@"auto_resize" label:@"Match window size" to:sheet
            help:@"The machine’s screen changes size with its window."];
    }
    [sheet addDetailsDisclosure:@"Customize hardware"];
    NSArray *allowed = [profile objectForKey:@"supported_arches"];
    if (creating && !downloading) {
        LMChoice *archChoice = [[[LMChoice alloc] initWithFrame:NSZeroRect pullsDown:NO] autorelease];
        [archChoice setAutoenablesItems:NO];
        [archChoice setShowsNotes:YES];     // which kind this computer is, after its item
        [archChoice addItemsWithTitles:[NSArray arrayWithObjects:@"This computer’s kind",[VMArchLabel(other) stringByAppendingString:@" (slower)"],nil]];
        [[archChoice itemAtIndex:0] setRepresentedObject:VMArchLabel(host)];
        [archChoice selectItemAtIndex:[guestArch isEqual:other] ? 1 : 0];
        [archChoice setToolTip:@"Made for"];
        BOOL locked = [allowed isKindOfClass:[NSArray class]] && [allowed count] == 1;
        if (locked) {
            [[archChoice itemAtIndex:[guestArch isEqual:host] ? 1 : 0] setEnabled:NO];
            [archChoice setEnabled:NO];
        } else {
            [archChoice setTarget:self];
            [archChoice setAction:@selector(sheetArchChanged:)];
        }
        [sheet addControl:@"arch" label:@"Made for" control:archChoice
            help:locked ? [NSString stringWithFormat:@"This system only runs on %@ computers.",VMArchLabel(guestArch)] :
                @"The kind of processor the system is made for. If you aren’t sure, leave it."];
    }
    [sheet addField:@"memory" label:@"Memory (MB)" required:YES value:[[reviewed objectForKey:@"memory"] stringValue]
        help:@"1,024 MB is 1 GB." remedy:@"Enter a whole number from 256 to 65536."];
    [sheet addField:@"cpus" label:@"Processors" required:YES value:[[reviewed objectForKey:@"cpus"] stringValue]
        help:nil remedy:@"Enter a whole number from 1 to 32."];
    if (installer) [sheet addField:@"disk" label:@"Disk size (GB)" required:YES
        value:[[reviewed objectForKey:@"disk"] stringValue] help:@"Space is used as you fill the disk."
        remedy:@"Enter a whole number from 1 to 2048."];
    BOOL canOfferBios = [guestArch isEqual:@"amd64"] || (creating && !downloading &&
        (![allowed isKindOfClass:[NSArray class]] || [allowed count] != 1 || [allowed containsObject:@"amd64"]));
    if (canOfferBios) {
        LMChoice *boot = [[[LMChoice alloc] initWithFrame:NSZeroRect pullsDown:NO] autorelease];
        [boot addItemsWithTitles:[NSArray arrayWithObjects:@"Standard (UEFI)",@"Older systems (BIOS)",nil]];
        [boot selectItemAtIndex:[guestArch isEqual:@"amd64"] && [[reviewed objectForKey:@"firmware"] isEqual:@"bios"]];
        [boot setEnabled:[guestArch isEqual:@"amd64"]];
        [boot setToolTip:@"Start as"];
        [sheet addControl:@"firmware" label:@"Start as" control:boot
            help:@"Choose Older systems if one from before about 2012 doesn’t start. You can switch back."];
    }
    [sheet setTextScale:1 touch:NO rightToLeft:LMViewIsRTL(surface)];
    [sheet focusFieldForKey:@"name" selectingRange:NSMakeRange(0,[name length])];
}
- (BOOL)formSheet:(LMFormSheet *)sheet acceptsValue:(NSString *)value forKey:(NSString *)key {
    if ([key isEqual:@"name"]) return [value length]<=80 &&
        [value rangeOfCharacterFromSet:[NSCharacterSet controlCharacterSet]].location == NSNotFound;
    if ([value rangeOfCharacterFromSet:[[NSCharacterSet characterSetWithCharactersInString:@"0123456789"] invertedSet]].location != NSNotFound) return NO;
    NSInteger n = [value integerValue];
    if ([key isEqual:@"memory"]) return n>=256 && n<=65536;
    return n>=1 && n<=([key isEqual:@"disk"] ? 2048 : 32);
}
- (void)save:(LMFormSheet *)sheet {
    if ([sheet confirmed]) {
        NSMutableArray *args = [NSMutableArray array];
        BOOL downloading = [profile objectForKey:@"url"] != nil;
        if (downloading) {
            [args addObjectsFromArray:[NSArray arrayWithObjects:[profile objectForKey:@"id"],@"--if-digest",
                [profile objectForKey:@"sha256"] ?: [profile objectForKey:@"sha512"],@"--progress",nil]];
            [self closeCatalog];
        }
        if (source) [args addObjectsFromArray:[NSArray arrayWithObjects:source,@"--if-source",fingerprint,@"--progress",nil]];
        for (NSString *key in [NSArray arrayWithObjects:@"name",@"cpus",@"memory",@"disk",nil]) {
            if (![sheet fieldForKey:key]) continue;
            [args addObject:[NSString stringWithFormat:@"--%@=%@",key,[sheet stringForKey:key]]];
        }
        NSString *effectiveArch = [reviewed objectForKey:@"arch"] ?: [self hostArch];
        LMChoice *archChoice = (LMChoice *)[sheet controlForKey:@"arch"];
        if (source && archChoice) {
            NSString *host = [self hostArch];
            NSString *other = [host isEqual:@"arm64"] ? @"amd64" : @"arm64";
            effectiveArch = [archChoice indexOfSelectedItem] == 1 ? other : host;
            [args addObject:[@"--arch=" stringByAppendingString:effectiveArch]];
        }
        [args addObject:[(LMChoice *)[sheet controlForKey:@"network"] indexOfSelectedItem] ? @"--network=nat" : @"--network=off"];
        LMChoice *bootChoice = (LMChoice *)[sheet controlForKey:@"firmware"];
        BOOL useBios = [effectiveArch isEqual:@"amd64"] && bootChoice && [bootChoice indexOfSelectedItem] == 1;
        [args addObject:useBios ? @"--firmware=bios" : @"--firmware=uefi"];
        if (source || downloading) showingPoints = NO;
        else for (NSString *key in [NSArray arrayWithObjects:@"guest_commands",@"clipboard",@"files",@"sound",@"auto_resize",nil]) {
            LMChoice *choice = (LMChoice *)[sheet controlForKey:key];
            if (!choice) continue;
            [args addObject:[NSString stringWithFormat:@"--%@=%@",[key stringByReplacingOccurrencesOfString:@"_" withString:@"-"],
                [choice indexOfSelectedItem] ? @"on" : @"off"]];
        }
        [self run:downloading ? @"download" : source ? @"create" : @"configure"
            machine:source || downloading ? nil : reviewed extra:args];
    }
    Replace(&reviewed,nil);
    Replace(&fingerprint,nil);
    if (![sheet confirmed]) { Replace(&source,nil); Replace(&profile,nil); }
}

// Restore points

- (void)showRestorePoints:(id)sender {
    if (![self allows:_cmd]) return;
    if (!showingPoints) {
        BOOL returning = [forwardPointsMachineID isEqual:[selected objectForKey:@"id"]];
        Replace(&forwardPointsMachineID,nil);
        Replace(&forwardCatalogID,nil);
        showingPoints = YES;
        detailPage = YES;
        if (!returning) {
            Replace(&pointID,[[[self points] firstObject] objectForKey:@"id"]);
            [pointScroll resetScroll];
            [[pointScroll contentView] scrollToPoint:NSZeroPoint];
            [pointScroll reflectScrolledClipView:[pointScroll contentView]];
        } else if (![self selectedPoint]) Replace(&pointID,nil);
        Replace(&problem,nil);
        Replace(&pointStatus,nil);
        [self layout];
        LMAnnounce(pointsPage,[NSString stringWithFormat:@"Restore Points for %@",VMName([self items],selected)]);
    }
    [self focusPoints];
}
- (void)closePoints:(id)sender {
    if (!showingPoints || job || [LMReview activeIn:window]) return;
    showingPoints = NO;
    detailPage = YES;
    Replace(&forwardPointsMachineID,[selected objectForKey:@"id"]);
    Replace(&forwardCatalogID,nil);
    Replace(&pointStatus,nil);
    Replace(&problem,nil);
    [self layout];
    NSView *focus = [restorePoints isHidden] ? primary : restorePoints;
    [window makeFirstResponder:focus];
    [focus scrollRectToVisible:[focus bounds]];
}
- (BOOL)selectPoint:(NSString *)identifier open:(BOOL)open {
    if (!showingPoints || job || [LMReview activeIn:window] || (identifier && !Find([self points],identifier))) return NO;
    Replace(&pointID,identifier);
    [self layout];
    if (open && [pointRestore isEnabled]) [window makeFirstResponder:pointRestore];
    return YES;
}
- (void)capturePointCommand:(NSString *)verb point:(NSDictionary *)point {
    Replace(&reviewed,selected);
    Replace(&reviewPointID,[point objectForKey:@"id"]);
    Replace(&reviewPointVerb,verb);
}
- (void)clearPointCommand {
    Replace(&reviewed,nil);
    Replace(&reviewPointID,nil);
    Replace(&reviewPointVerb,nil);
}
- (void)runPointCommand:(NSArray *)options {
    BOOL sameMachine = !inTrash && [[selected objectForKey:@"state"] isEqual:@"stopped"] &&
        [[selected objectForKey:@"id"] isEqual:[reviewed objectForKey:@"id"]] &&
        [[selected objectForKey:@"revision"] isEqual:[reviewed objectForKey:@"revision"]];
    if (!sameMachine || (reviewPointID && !Find([self points],reviewPointID))) {
        [self showProblem:@"This machine or restore point changed. Review it again before continuing."];
        [self refresh];
        return;
    }
    NSMutableArray *args = [NSMutableArray arrayWithArray:options];
    if (reviewPointID) [args addObjectsFromArray:[NSArray arrayWithObjects:@"--point",reviewPointID,nil]];
    if (VMCopyTitle(reviewPointVerb)) [args addObject:@"--progress"];
    [self run:reviewPointVerb machine:reviewed extra:args];
}
- (void)namePointCommand:(NSString *)verb point:(NSDictionary *)point title:(NSString *)heading
    explanation:(NSString *)message confirm:(NSString *)confirm name:(NSString *)name {
    [self capturePointCommand:verb point:point];
    LMFormSheet *sheet = [LMFormSheet presentFormIn:window header:[self inset] title:heading
        explanation:message confirm:confirm target:self action:@selector(savePointName:)];
    if (!sheet) { [self clearPointCommand]; return; }
    [sheet setValidator:self];
    [sheet addField:@"name" label:@"Name" required:YES value:name help:nil remedy:@"Use 1 to 80 characters on one line."];
    [sheet setTextScale:1 touch:NO rightToLeft:LMViewIsRTL(surface)];
    [sheet focusFieldForKey:@"name" selectingRange:NSMakeRange(0,[name length])];
}
- (void)savePointName:(LMFormSheet *)sheet {
    if ([sheet confirmed]) [self runPointCommand:[NSArray arrayWithObject:[@"--name=" stringByAppendingString:[sheet stringForKey:@"name"]]]];
    [self clearPointCommand];
}
- (void)createPoint:(id)sender {
    if (![self allows:_cmd]) return;
    NSString *message = [NSString stringWithFormat:@"Save “%@” as it is now, with its files and settings, so you can return to it later.",
        VMName([self items],selected)];
    [self namePointCommand:@"save-point" point:nil title:@"Create Restore Point" explanation:message confirm:@"Create" name:@""];
}
- (void)cloneComputer:(id)sender {
    if (![self allows:_cmd]) return;
    NSString *name = @"LumenStep Clone";
    LMFormSheet *sheet = [LMFormSheet presentFormIn:window header:[self inset]
        title:@"Clone This Computer"
        explanation:@"Copy system apps and your Dock preferences into an offline sandbox. It signs in by itself with administrator access. You may be asked for a password."
        confirm:@"Clone and Start" target:self action:@selector(confirmClone:)];
    [sheet setValidator:self];
    [sheet addField:@"name" label:@"Name" required:YES value:name help:@"It has room for 32 GB, or more if your files need it."
        remedy:@"Use 1 to 80 characters on one line."];
    NSButton *personal = [[[NSButton alloc] initWithFrame:NSZeroRect] autorelease];
    [personal setButtonType:NSSwitchButton];
    [personal setTitle:@"Include my files and app settings"];
    [personal setState:NSOffState];
    [sheet addControl:@"personal" label:@"Home folder" control:personal
        help:@"Only your files are copied. Your saved passwords and the keys in .ssh stay here, but apps may hold sign-ins or other secrets of their own. Anyone with the clone can read what is in it."];
    LMChoice *lifetime = [[[LMChoice alloc] initWithFrame:NSZeroRect pullsDown:NO] autorelease];
    [lifetime addItemsWithTitles:[NSArray arrayWithObjects:@"Keep in Library",@"Delete Permanently",nil]];
    [lifetime selectItemAtIndex:0];
    [lifetime setToolTip:@"After shutdown"];
    [sheet addControl:@"temporary" label:@"After shutdown" control:lifetime
        help:@"Keep the clone to reopen it later. “Delete Permanently” removes the clone and all its changes when it turns off, even after a crash."];
    [sheet setTextScale:1 touch:NO rightToLeft:LMViewIsRTL(surface)];
    [sheet focusFieldForKey:@"name" selectingRange:NSMakeRange(0,[name length])];
}
- (void)confirmClone:(LMFormSheet *)sheet {
    if (![sheet confirmed]) return;
    NSString *name = [sheet stringForKey:@"name"];
    NSMutableArray *args = [NSMutableArray arrayWithObjects:@"--yes",[@"--name=" stringByAppendingString:name],@"--progress",nil];
    if ([(NSButton *)[sheet controlForKey:@"personal"] state] == NSOnState) [args addObject:@"--personal"];
    if ([(LMChoice *)[sheet controlForKey:@"temporary"] indexOfSelectedItem] == 1) [args addObject:@"--temporary"];
    Replace(&profile,[NSDictionary dictionaryWithObject:name forKey:@"name"]);
    showingPoints = NO;
    [self run:@"clone" machine:nil extra:args];
}
- (void)sandbox:(id)sender {
    if (![self allows:_cmd]) return;
    NSDictionary *point = showingPoints ? [self selectedPoint] : nil;
    NSString *machine = VMName([self items],selected);
    NSString *from = point ? [NSString stringWithFormat:@"“%@” on “%@”",VMPointName([self points],point),machine] :
        [NSString stringWithFormat:@"“%@”",machine];
    NSString *message = [NSString stringWithFormat:@"Try changes in a separate copy of %@. It includes the files and accounts on that disk. The original stays untouched.\n\nThe copy starts offline and shares nothing with this computer. Keep it or move it to Trash when you’re done.",from];
    NSString *name = [@"Sandbox of " stringByAppendingString:[selected objectForKey:@"name"]];
    [self namePointCommand:@"sandbox" point:point title:@"Create Sandbox" explanation:message
        confirm:@"Create Sandbox" name:[name length] <= 80 ? name : @"Sandbox"];
}
- (void)keep:(id)sender {
    if (![self allows:_cmd]) return;
    Replace(&reviewed,selected);
    LMReview *sheet = [LMReview presentIn:window header:[self inset]
        title:[NSString stringWithFormat:@"Keep “%@”?",VMName([self items],reviewed)]
        explanation:@"This copy becomes a regular virtual machine. It stays offline and shares nothing until you change that in Settings."
        confirm:@"Keep Machine" target:self action:@selector(confirmSandbox:)];
    [sheet setConstructive:YES];
}
- (void)confirmSandbox:(LMReview *)sheet {
    if ([sheet confirmed]) [self run:@"keep" machine:reviewed extra:[NSArray arrayWithObject:@"--yes"]];
    Replace(&reviewed,nil);
}
- (void)nameDuplicate:(NSDictionary *)point {
    NSString *machine = VMName([self items],selected);
    NSString *message = point ? [NSString stringWithFormat:@"Use “%@” from %@ on “%@” to make an independent machine. The new machine stays shut down, with its network offline.",
        VMPointName([self points],point),VMPointDate(point,LMDateYear),machine] :
        [NSString stringWithFormat:@"Make an independent copy of “%@” with its current disk and settings. The copy stays shut down, with its network offline. Restore points stay with the original.",machine];
    NSString *name = [@"Copy of " stringByAppendingString:[selected objectForKey:@"name"]];
    if ([name length] > 80) name = [selected objectForKey:@"name"];
    [self namePointCommand:@"duplicate" point:point title:point ? @"New Machine from Point" : @"Duplicate Virtual Machine"
        explanation:message confirm:point ? @"Create Machine" : @"Duplicate" name:name];
}
- (void)duplicateMachine:(id)sender { if ([self allows:_cmd]) [self nameDuplicate:nil]; }
- (void)duplicatePoint:(id)sender { if ([self allows:_cmd]) [self nameDuplicate:[self selectedPoint]]; }
- (void)reviewPoint:(BOOL)restore {
    NSDictionary *point = [self selectedPoint];
    [self capturePointCommand:restore ? @"restore-point" : @"delete-point" point:point];
    NSString *name = VMPointName([self points],point), *date = VMPointDate(point,LMDateYear);
    NSString *machine = VMName([self items],reviewed);
    NSString *heading = [NSString stringWithFormat:restore ? @"Restore “%@”?" : @"Delete “%@” permanently?",name];
    NSString *message = restore ? [NSString stringWithFormat:
        @"Set “%@” back to its disk and settings from %@. Its current disk and settings will be saved as a new restore point. The machine keeps its current name and network setting.",machine,date] :
        [NSString stringWithFormat:@"Permanently remove this restore point from %@ for “%@”. You’ll lose the option to return to this saved disk and settings.",date,machine];
    LMReview *sheet = [LMReview presentIn:window header:[self inset] title:heading explanation:message
        confirm:restore ? @"Restore" : @"Delete Permanently" target:self action:@selector(confirmPoint:)];
    if (!sheet) { [self clearPointCommand]; return; }
    [sheet setConstructive:restore];
    [sheet setTextScale:1 touch:NO rightToLeft:LMViewIsRTL(surface)];
}
- (void)restorePoint:(id)sender { if ([self allows:_cmd]) [self reviewPoint:YES]; }
- (void)deletePoint:(id)sender { if ([self allows:_cmd]) [self reviewPoint:NO]; }
- (void)confirmPoint:(LMReview *)sheet {
    if ([sheet confirmed]) [self runPointCommand:[NSArray arrayWithObject:@"--yes"]];
    [self clearPointCommand];
}

// Machine commands

- (BOOL)allows:(SEL)action {
    if ([LMReview activeIn:window]) return NO;
    if (sel_isEqual(action,@selector(showWindow:))) return YES;
    if (sel_isEqual(action,@selector(releaseKeyboard:))) return viewing && [window firstResponder] == display;
    if (sel_isEqual(action,@selector(toggleFullScreen:))) return viewing && LMWindowSupportsFullScreen();
    if (job) return NO;
    BOOL running = [[selected objectForKey:@"state"] isEqual:@"running"];
    BOOL stopped = [[selected objectForKey:@"state"] isEqual:@"stopped"];
    if (sel_isEqual(action,@selector(help:)) || sel_isEqual(action,@selector(showLibrary:))) return YES;
    if (catalogFlow) return sel_isEqual(action,@selector(choose:));
    if (sel_isEqual(action,@selector(openCatalog:)) || sel_isEqual(action,@selector(cloneComputer:))) return [self canOpen];
    if (sel_isEqual(action,@selector(saveScreenshot:))) return viewing && [display isConnected] && !captureActivity;
    if (sel_isEqual(action,@selector(toggleSound:)) || sel_isEqual(action,@selector(toggleResize:))) return viewing;
    if (sel_isEqual(action,@selector(sharingHelp:))) return viewing && ![[selected objectForKey:@"sandbox"] boolValue];
    if (sel_isEqual(action,@selector(sendFile:))) return viewing && running && [[selected objectForKey:@"files"] boolValue];
    if (sel_isEqual(action,@selector(sendText:)) || sel_isEqual(action,@selector(receiveText:)))
        return viewing && running && [[selected objectForKey:@"clipboard"] boolValue];
    if (sel_isEqual(action,@selector(sendCAD:)) || sel_isEqual(action,@selector(sendF11:)) ||
        sel_isEqual(action,@selector(sendEscape:))) return viewing && running && [display isConnected];
    if (sel_isEqual(action,@selector(choose:))) return [self canOpen];
    if (sel_isEqual(action,@selector(toggleTrash:))) return !inTrash && !viewing;
    if (!selected) return NO;
    if (sel_isEqual(action,@selector(restore:)) || sel_isEqual(action,@selector(destructiveTrash:))) return inTrash && stopped;
    if (inTrash) return NO;
    if (sel_isEqual(action,@selector(showRestorePoints:)) || sel_isEqual(action,@selector(duplicateMachine:)))
        return [self canChangePoints];
    if (sel_isEqual(action,@selector(sandbox:))) return [self canChangePoints] && (!showingPoints || [self selectedPoint]);
    if (sel_isEqual(action,@selector(keep:))) return [self canChangePoints] && !showingPoints && [[selected objectForKey:@"sandbox"] boolValue];
    if (sel_isEqual(action,@selector(createPoint:))) return [self canAddPoint];
    if (sel_isEqual(action,@selector(restorePoint:)))
        return [self canUseSelectedPoint] && [self canAddPoint];
    if (sel_isEqual(action,@selector(deletePoint:)) || sel_isEqual(action,@selector(duplicatePoint:)))
        return [self canUseSelectedPoint];
    if (showingPoints) return NO;
    if (sel_isEqual(action,@selector(bootHelp:))) return YES;
    if (sel_isEqual(action,@selector(finishInstall:))) return [[selected objectForKey:@"media"] length] && (stopped || Live(selected));
    if (sel_isEqual(action,@selector(edit:)) || sel_isEqual(action,@selector(moveToTrash:)))
        return stopped && ![[selected objectForKey:@"temporary"] boolValue];
    if (sel_isEqual(action,@selector(activate:))) return !viewing && (stopped || Live(selected));
    if (sel_isEqual(action,@selector(shutdown:))) return running;
    // It runs and doesn't answer. Waiting and Force Off are what is left.
    if (sel_isEqual(action,@selector(destructive:))) return Live(selected) || Unanswering(selected);
    if (sel_isEqual(action,@selector(changeMedia:))) return [[selected objectForKey:@"media"] length] ||
        (stopped && [[selected objectForKey:@"iso"] length]);
    return Live(selected);
}
- (SEL)optionAction:(NSMenuItem *)item {
    NSArray *target = [item representedObject];
    if (![[target objectAtIndex:1] isEqual:[selected objectForKey:@"id"]] ||
        ![[target objectAtIndex:2] isEqual:[selected objectForKey:@"revision"]]) return NULL;
    return NSSelectorFromString([target firstObject]);
}
- (void)dispatchOption:(NSMenuItem *)item {
    SEL action = [self optionAction:item];
    if (action && [self allows:action]) [self performSelector:action withObject:item];
    else [self showProblem:@"The machine changed. Open its actions again."];
}
- (BOOL)validateMenuItem:(id)item {
    SEL action = [item action];
    if (sel_isEqual(action,@selector(dispatchOption:))) action = [self optionAction:item];
    if (action && sel_isEqual(action,@selector(toggleSound:))) [item setState:viewing && soundOn ? NSOnState : NSOffState];
    if (action && sel_isEqual(action,@selector(toggleResize:))) [item setState:viewing && resizeOn ? NSOnState : NSOffState];
    return action && [self allows:action];
}
- (void)primary:(id)sender {
    if (VMCopyTitle([job name])) { [self cancelCopy:nil]; return; }
    if (loadingFailed || [[selected objectForKey:@"state"] isEqual:@"unavailable"]) { [self refresh]; return; }
    if (inTrash && !selected) [self toggleTrash:nil];
    else if (!selected) [self choose:nil];
    else if (inTrash) [self restore:nil];
    else [self activate:nil];
}
- (void)activate:(id)sender {
    if (![self allows:_cmd]) return;
    if (Live(selected)) [self showGuest];
    else [self run:@"start" machine:selected extra:nil];
}
- (void)power:(id)sender {
    if (![self allows:_cmd]) return;
    [display releaseInput];
    [self run:[[selected objectForKey:@"state"] isEqual:@"paused"] ? @"resume" : @"pause" machine:selected extra:nil];
}
- (void)shutdown:(id)sender {
    if (![self allows:_cmd]) return;
    if (![[selected objectForKey:@"temporary"] boolValue]) {
        [self run:@"shutdown" machine:selected extra:nil];
        return;
    }
    [display releaseInput];
    Replace(&reviewed,selected);
    [LMReview presentIn:window header:[self inset]
        title:[NSString stringWithFormat:@"Shut down and delete “%@”?",VMName([self items],reviewed)]
        explanation:@"When this temporary clone turns off, its disk and all your changes will be permanently deleted."
        confirm:@"Shut Down and Delete" target:self action:@selector(confirmShutdown:)];
}
- (void)confirmShutdown:(LMReview *)sheet {
    if ([sheet confirmed]) [self run:@"shutdown" machine:reviewed extra:nil];
    Replace(&reviewed,nil);
}
- (void)changeMedia:(id)sender {
    if ([self allows:_cmd]) [self run:[[selected objectForKey:@"media"] length] ? @"eject" : @"insert" machine:selected extra:nil];
}
- (void)moveToTrash:(id)sender {
    if ([self allows:_cmd]) [self run:@"trash" machine:selected extra:nil];
}
- (void)restore:(id)sender {
    if ([self allows:_cmd]) [self run:@"restore" machine:selected extra:nil];
}
- (void)destructive:(id)sender {
    if (![self allows:_cmd]) return;
    [display releaseInput];
    Replace(&reviewed,selected);
    [LMReview presentIn:window header:[self inset]
        title:[NSString stringWithFormat:@"Force “%@” off?",VMName([self items],reviewed)]
        explanation:[[reviewed objectForKey:@"temporary"] boolValue] ?
            @"This immediately stops and permanently deletes the temporary clone, its disk and all your changes." :
            @"Unsaved work in this virtual machine will be lost. Try Shut Down first. This computer will stay on."
        confirm:[[reviewed objectForKey:@"temporary"] boolValue] ? @"Force Off and Delete" : @"Force Off" target:self action:@selector(confirm:)];
}
- (void)offerDeletion:(NSString *)question explanation:(NSString *)message {
    Replace(&reviewed,selected);
    [LMReview presentIn:window header:[self inset] title:question explanation:message
        confirm:@"Delete Permanently" target:self action:@selector(confirm:)];
}
- (void)destructiveTrash:(id)sender {
    if (![self allows:_cmd]) return;
    [self offerDeletion:[NSString stringWithFormat:@"Delete “%@” permanently?",VMName([self items],selected)]
        explanation:@"This deletes the machine, everything on its disk and all of its restore points. The installer or disk file you started from stays."];
}
- (void)confirm:(LMReview *)sheet {
    if ([sheet confirmed]) [self run:Live(reviewed) || Unanswering(reviewed) ? @"force-off" : @"purge" machine:reviewed
        extra:[NSArray arrayWithObject:@"--yes"]];
    Replace(&reviewed,nil);
}
- (void)options:(LMBarButton *)sender {
    [display releaseInput];
    Replace(&problem,nil);
    NSMenu *menu = [[[NSMenu alloc] initWithTitle:@"Machine"] autorelease];
    if (!inTrash && [[selected objectForKey:@"media"] length]) {
        [self menu:menu title:@"Installation Finished…" action:@selector(finishInstall:) key:@""];
        [self menu:menu title:@"Eject Disc" action:@selector(changeMedia:) key:@""];
        [menu addItem:[NSMenuItem separatorItem]];
    }
    if (inTrash) [self menu:menu title:@"Delete Permanently…" action:@selector(destructiveTrash:) key:@""];
    else if (Live(selected)) {
        if (viewing) {
            [self menu:menu title:@"Save Picture of Screen" action:@selector(saveScreenshot:) key:@""];
            [self menu:menu title:@"Play Sound" action:@selector(toggleSound:) key:@""];
            [self menu:menu title:@"Match Window Size" action:@selector(toggleResize:) key:@""];
            [menu addItem:[NSMenuItem separatorItem]];
            if (![[selected objectForKey:@"sandbox"] boolValue]) {
                if ([[selected objectForKey:@"clipboard"] boolValue]) {
                    [self menu:menu title:@"Send Copied Text…" action:@selector(sendText:) key:@""];
                    [self menu:menu title:@"Get Text…" action:@selector(receiveText:) key:@""];
                }
                if ([[selected objectForKey:@"files"] boolValue])
                    [self menu:menu title:@"Send File…" action:@selector(sendFile:) key:@""];
                [self menu:menu title:@"About Sharing…" action:@selector(sharingHelp:) key:@""];
                [menu addItem:[NSMenuItem separatorItem]];
            }
            [self menu:menu title:@"Send Ctrl+Alt+Delete" action:@selector(sendCAD:) key:@""];
            [self menu:menu title:@"Send F11" action:@selector(sendF11:) key:@""];
            [self menu:menu title:@"Send Escape" action:@selector(sendEscape:) key:@""];
            [menu addItem:[NSMenuItem separatorItem]];
        }
        [self menu:menu title:[[selected objectForKey:@"state"] isEqual:@"paused"] ? @"Resume" : @"Pause"
            action:@selector(power:) key:@""];
        [self menu:menu title:@"Shut Down" action:@selector(shutdown:) key:@""];
        [self menu:menu title:@"Force Off…" action:@selector(destructive:) key:@""];
    } else if (Unanswering(selected)) {
        [self menu:menu title:@"Force Off…" action:@selector(destructive:) key:@""];
    } else if (!Busy(selected) && ![[selected objectForKey:@"temporary"] boolValue]) {
        [self menu:menu title:@"Create Restore Point…" action:@selector(createPoint:) key:@""];
        [self menu:menu title:@"Restore Points" action:@selector(showRestorePoints:) key:@""];
        [self menu:menu title:@"Duplicate…" action:@selector(duplicateMachine:) key:@""];
        [self menu:menu title:@"Create Sandbox…" action:@selector(sandbox:) key:@""];
        BOOL sandboxed = [[selected objectForKey:@"sandbox"] boolValue];
        if (sandboxed) [self menu:menu title:@"Keep Sandbox…" action:@selector(keep:) key:@""];
        [menu addItem:[NSMenuItem separatorItem]];
        [self menu:menu title:sandboxed ? @"Discard Sandbox to Trash" : @"Move to Trash" action:@selector(moveToTrash:) key:@""];
    }
    [menu addItem:[NSMenuItem separatorItem]];
    if (!inTrash) [self menu:menu title:@"Startup Help" action:@selector(bootHelp:) key:@""];
    [self menu:menu title:@"Using Virtual Machines" action:@selector(help:) key:@""];
    // A popup can outlive a library refresh or a restart by another client.
    // Bind each command to the exact row the user opened it on.
    for (NSMenuItem *item in [menu itemArray]) {
        if ([item isSeparatorItem] || sel_isEqual([item action],@selector(help:))) continue;
        [item setRepresentedObject:[NSArray arrayWithObjects:NSStringFromSelector([item action]),
            [selected objectForKey:@"id"],[selected objectForKey:@"revision"],nil]];
        [item setAction:@selector(dispatchOption:)];
    }
    [sender showMenu:menu];
}

// Guest input belongs to the visible, focused screen only

- (void)syncPreview {
    NSString *boot = [window isVisible] && ![window isMiniaturized] && Live(selected) &&
        ![art isHiddenOrHasHiddenAncestor] ? [selected objectForKey:@"boot_id"] : nil;
    [preview setFrame:[art bounds]];
    [preview setHidden:!boot];
    if (boot == previewBoot || [boot isEqual:previewBoot]) return;
    Replace(&previewBoot,boot);
    [preview disconnect];
    if (boot) [preview connectToSocket:[selected objectForKey:@"vnc"]];
}
- (void)syncScreens:(NSDictionary *)result {
    for (VMController *screen in [screens allValues]) {
        NSDictionary *machine = Find([result objectForKey:@"machines"],[screen->selected objectForKey:@"id"]);
        if (!Live(machine) || ![([machine objectForKey:@"boot_id"] ?: @"")
                isEqual:([screen->selected objectForKey:@"boot_id"] ?: @"")]) {
            [screen closeGuest];
        } else if (!screen->job && ![LMReview activeIn:screen->window]) {
            Replace(&screen->snapshot,result);
            Replace(&screen->selected,machine);
            [screen layout];
        }
    }
}
- (void)showGuest {
    if (!Live(selected)) return;
    if (viewing) { [self connectScreen]; return; }
    NSString *key = [selected objectForKey:@"id"];
    VMController *screen = [screens objectForKey:key];
    if (!screen) {
        screen = [[[VMController alloc] init] autorelease];
        screen->owner = self;
        screen->viewing = YES;
        screen->soundOn = [[selected objectForKey:@"sound"] boolValue];
        screen->resizeOn = [[selected objectForKey:@"auto_resize"] boolValue];
        Replace(&screen->snapshot,snapshot);
        Replace(&screen->selected,selected);
        [screens setObject:screen forKey:key];
        [screen makeWindow];
        [screen layout];
        [screen connectScreen];
    }
    if ([screen->window isMiniaturized]) [screen->window deminiaturize:nil];
    [screen->window makeKeyAndOrderFront:nil];
}
- (void)connectScreen {
    Replace(&problem,nil);
    [display setInputEnabled:[[selected objectForKey:@"state"] isEqual:@"running"]];
    [display setSoundEnabled:soundOn];
    [display setAutomaticResize:resizeOn];
    [display connectToSocket:[selected objectForKey:@"vnc"]];
    [window makeFirstResponder:library];
}
- (void)closeGuest {
    if (viewing && !closing) [window close];
}
- (void)display:(VMDisplay *)view status:(NSString *)message {
    Replace(&displayStatus,message);
    [self layout];
}
- (void)displayFocusChanged:(VMDisplay *)view { [self layout]; }
- (void)toggleFullScreen:(id)sender {
    if ([self allows:_cmd]) LMWindowSetFullScreen(window,!LMWindowIsFullScreen(window));
}
- (void)releaseKeyboard:(id)sender {
    [display releaseInput];
    [window makeFirstResponder:keyboard];
    [self layout];
}
- (void)keyboard:(id)sender {
    if ([[keyboard command] hasPrefix:@"Release"]) [self releaseKeyboard:nil];
    else if ([display isConnected]) [window makeFirstResponder:display];
}
- (void)sendCAD:(id)sender { if ([self allows:_cmd]) [display sendCtrlAltDelete]; }
- (void)sendF11:(id)sender { if ([self allows:_cmd]) [display sendF11]; }
- (void)sendEscape:(id)sender { if ([self allows:_cmd]) [display sendEscape]; }
- (void)retry:(id)sender { [self showGuest]; }
- (BOOL)key:(NSEvent *)event {
    if (!window || [NSApp keyWindow] != window || [event windowNumber] != [window windowNumber] ||
        [NSApp modalWindow]) return NO;
    // A form covering the chooser owns Return, Tab and Escape before the
    // setup flow below it can handle a page shortcut.
    LMReview *sheet = [LMReview activeIn:window];
    if (sheet) return [event type] == NSKeyDown && [sheet performKeyEquivalent:event];
    if ([event type] == NSFlagsChanged) return viewing && [display handleKeyEvent:event];
    NSString *chars = [event charactersIgnoringModifiers];
    unichar key = [chars length] == 1 ? [chars characterAtIndex:0] : 0;
    NSUInteger flags = [event modifierFlags];
    BOOL down = [event type] == NSKeyDown && ![event isARepeat];
    BOOL control = (flags & (NSCommandKeyMask|NSControlKeyMask)) != 0;
    if (viewing && key == NSF11FunctionKey) {
        if (down) [self toggleFullScreen:nil];
        return YES;
    }
    if (viewing && [window firstResponder] == display)
        return [display handleKeyEvent:event];
    if (!down) return NO;
    if (key == 27) {
        if (transferVerb && job) [self stopTransfer:nil];
        else if (VMCopyTitle([job name])) [self cancelCopy:nil];
        else if (catalogFlow) [self leaveCatalog];
        else if (LMWindowIsFullScreen(window)) [self toggleFullScreen:nil];
        else if (showingPoints) [self closePoints:nil];
        else if (viewing || detailPage) [self showLibrary:nil];
        else return NO;
        return YES;
    }
    if (key == NSF6FunctionKey) {
        if (catalogFlow) [window makeFirstResponder:[[catalogChoices picker] list]];
        else if (viewing) [window makeFirstResponder:keyboard];
        else if (showingPoints && ![pointsPage isHidden]) {
            if ([window firstResponder] == pointList || ![[self points] count]) [window makeFirstResponder:pointBack];
            else [window makeFirstResponder:pointList];
        }
        else if (![sidebar isHidden] && ![detailsScroll isHidden])
            [window makeFirstResponder:[window firstResponder] == list ? (NSView *)primary : list];
        return YES;
    }
    if (showingPoints && ![pointsPage isHidden]) {
        if ((key == NSDeleteCharacter || key == NSDeleteFunctionKey) && !control && [window firstResponder] == pointList) {
            [self deletePoint:nil];
            return YES;
        }
    }
    if (viewing && control && key == 'p') { [self power:nil]; return YES; }
    if (viewing && control && key == 's') { [self saveScreenshot:nil]; return YES; }
    if (!viewing && control && key == 'k') { [self cloneComputer:nil]; return YES; }
    if (!viewing && control && key == 'b') { [self sandbox:nil]; return YES; }
    if (!viewing && control && key == ',') { if ([self allows:@selector(edit:)]) [self edit:nil]; return YES; }
    if (control && key == 'l') { [self showLibrary:nil]; return YES; }
    if (!viewing && control && key == 'o') { [self choose:nil]; return YES; }
    if (!viewing && control && (key == 'n' || key == 'd')) { [self openCatalog:nil]; return YES; }
    if (key == NSTabCharacter || key == NSBackTabCharacter) {
        NSUInteger n = [keyOrder count];
        if (!n) return YES;
        NSUInteger i = [keyOrder indexOfObjectIdenticalTo:[window firstResponder]];
        BOOL reverse = (flags & NSShiftKeyMask) || key == NSBackTabCharacter;
        i = i==NSNotFound ? (reverse ? n-1 : 0) : (reverse ? i+n-1 : i+1)%n;
        NSView *next = [keyOrder objectAtIndex:i];
        [window makeFirstResponder:next];
        [next scrollRectToVisible:[next bounds]];
        return YES;
    }
    return NO;
}
@end

int main(int argc, const char **argv) {
    NSAutoreleasePool *pool = [NSAutoreleasePool new];
    signal(SIGPIPE,SIG_IGN);
    [VMApplication sharedApplication];
    VMController *controller = [VMController new];
    [NSApp setDelegate:controller];
    [NSApp run];
    [controller release];
    [pool drain];
    return 0;
}
