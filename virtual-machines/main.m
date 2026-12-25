// SPDX-License-Identifier: GPL-2.0-or-later
#import <AppKit/AppKit.h>
#import <GNUstepGUI/GSTheme.h>
#import <sys/stat.h>
#import "../kit/LumenUtility.inc"
#import "../kit/LumenMenu.h"
#import "../kit/LumenHelper.inc"
#import "../kit/LumenForm.inc"
#import "../kit/LumenChoice.h"
#import "Library.inc"
#import "VMDisplay.h"

static NSString *const AppTitle = @"Virtual Machines";

static void Replace(id *slot, id value) {
    [value retain];
    [*slot release];
    *slot = value;
}

static BOOL Live(NSDictionary *m) {
    return [[m objectForKey:@"state"] isEqual:@"running"] || [[m objectForKey:@"state"] isEqual:@"paused"];
}

static NSDictionary *Find(NSArray *items, NSString *identifier) {
    for (NSDictionary *m in items) if ([[m objectForKey:@"id"] isEqual:identifier]) return m;
    return nil;
}

static NSArray *ImageTypes(void) {
    return [NSArray arrayWithObjects:@"iso",@"img",@"raw",@"qcow2",nil];
}

@interface VMController : NSObject <VMSelection, LMHelperDelegate, LMFormSheetValidator, VMDisplayDelegate> {
    LMUtilityWindow *window;
    NSView *surface, *header, *sidebar;
    LMScrollView *listScroll, *detailsScroll;
    VMList *list;
    NSView *details;
    VMFacts *facts;
    VMLandscape *art;
    NSTextField *title, *subtitle, *hint, *group, *guestLabel, *connection;
    LMProgress *progress;
    LMBarButton *add, *trash, *back, *primary, *settings, *more, *disc;
    LMBarButton *library, *full, *keyboard, *pause, *tools, *retry;
    NSMenuItem *fullItem;
    VMDisplay *display;
    NSDictionary *snapshot, *selected, *reviewed, *reply, *queryReply;
    NSString *source, *fingerprint, *pendingOpen, *problem, *displayStatus, *shutdownID;
    LMHelper *query, *job;
    LMActivity *activity;
    NSArray *keyOrder;
    NSMutableDictionary *guests;
    BOOL inTrash, detailPage, viewing, canceling, layoutBusy, quitting, loadingFailed;
}
- (void)layout;
- (void)refresh;
- (void)presentTarget:(NSString *)path;
- (void)showLibrary:(id)sender;
- (void)toggleTrash:(id)sender;
- (void)restore:(id)sender;
- (void)showWindow:(id)sender;
- (void)activate:(id)sender;
- (void)choose:(id)sender;
- (void)power:(id)sender;
- (void)changeMedia:(id)sender;
- (void)edit:(id)sender;
- (void)cancelImport:(id)sender;
- (void)toggleFullScreen:(id)sender;
- (void)releaseKeyboard:(id)sender;
- (void)showGuest;
- (void)closeGuest;
- (BOOL)key:(NSEvent *)event;
- (void)run:(NSString *)verb machine:(NSDictionary *)machine extra:(NSArray *)options;
- (BOOL)canOpen;
@end

@interface VMWindow : LMUtilityWindow
@end
@implementation VMWindow
- (NSString *)lumenDocumentTitle { return [self title]; }
@end

// Guest shortcuts must be handled before NSApplication tries the host menu.
@interface VMApplication : NSApplication
@end
@implementation VMApplication
- (void)sendEvent:(NSEvent *)event {
    if (([event type] == NSKeyDown || [event type] == NSKeyUp || [event type] == NSFlagsChanged)
        && [(VMController *)[self delegate] key:event]) return;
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
    [(VMController *)[NSApp delegate] layout];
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
    return item;
}
- (void)installMenu {
    NSMenu *machines = LMUtilityMenu(AppTitle, @"Machine", YES);
    [self menu:machines title:@"New Virtual Machine…" action:@selector(choose:) key:@"n"];
    [self menu:machines title:@"Settings…" action:@selector(edit:) key:@","];
    [machines addItem:[NSMenuItem separatorItem]];
    [self menu:machines title:@"Start or Show Screen" action:@selector(activate:) key:@"r"];
    [self menu:machines title:@"Pause or Resume" action:@selector(power:) key:@"p"];
    [self menu:machines title:@"Shut Down" action:@selector(shutdown:) key:@""];
    [self menu:machines title:@"Force Off…" action:@selector(destructive:) key:@""];
    [machines addItem:[NSMenuItem separatorItem]];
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
    [self menu:view title:@"Release Keyboard" action:@selector(releaseKeyboard:) key:@"g"].keyEquivalentModifierMask =
        NSCommandKeyMask | NSAlternateKeyMask;
    [self menu:view title:@"Send Ctrl+Alt+Delete" action:@selector(sendCAD:) key:@""];
    [self menu:[NSApp windowsMenu] title:@"Activity" action:@selector(showWindow:) key:@""];
    [self menu:LMSubmenu([NSApp mainMenu],@"Help") title:@"Using Virtual Machines" action:@selector(help:) key:@""];
}
- (void)applicationDidFinishLaunching:(NSNotification *)note {
    NSString *theme = [[NSUserDefaults standardUserDefaults] stringForKey:@"GSTheme"];
    GSTheme *style = [theme length] ? [GSTheme loadThemeNamed:theme] : nil;
    if (style) [GSTheme setTheme:style];
    [self installMenu];
    [[LMLifetime shared] handleTerminationOnMainThread];
    guests = [NSMutableDictionary new];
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
    [surface registerForDraggedTypes:[NSArray arrayWithObject:NSFilenamesPboardType]];
    sidebar = [[[VMSidebar alloc] initWithFrame:NSZeroRect] autorelease];
    [surface addSubview:sidebar];
    group = VMLabel(sidebar,LMTypeHeadingSize,YES);
    list = [[[VMList alloc] initWithFrame:NSZeroRect] autorelease];
    [list setTracksHoveredRow:YES];
    listScroll = VMScroller(sidebar,list);
    add = VMButton(sidebar,self,@selector(choose:));
    trash = VMButton(sidebar,self,@selector(toggleTrash:));
    details = [[[LMFormPage alloc] initWithFrame:NSZeroRect] autorelease];
    detailsScroll = VMScroller(surface,details);
    art = [[[VMLandscape alloc] initWithFrame:NSZeroRect] autorelease];
    [details addSubview:art];
    title = VMLabel(details,LMTypeTitleSize,YES);
    subtitle = VMLabel(details,LMTypeBodySize,NO);
    hint = VMLabel(details,LMTypeLabelSize,NO);
    facts = [[[VMFacts alloc] initWithFrame:NSZeroRect] autorelease];
    [details addSubview:facts];
    progress = [[[LMProgress alloc] initWithFrame:NSZeroRect] autorelease];
    [details addSubview:progress];
    back = VMButton(surface,self,@selector(showLibrary:));
    primary = VMButton(details,self,@selector(primary:));
    settings = VMButton(details,self,@selector(edit:));
    more = VMButton(details,self,@selector(options:));
    disc = VMButton(details,self,@selector(changeMedia:));
    display = [[[VMDisplay alloc] initWithFrame:NSZeroRect] autorelease];
    [display setDelegate:self];
    [surface addSubview:display];
    guestLabel = VMLabel(surface,LMTypeLabelSize,YES);
    connection = VMLabel(surface,LMTypeBodySize,NO);
    library = VMButton(surface,self,@selector(showLibrary:));
    full = VMButton(surface,self,@selector(toggleFullScreen:));
    keyboard = VMButton(surface,self,@selector(keyboard:));
    pause = VMButton(surface,self,@selector(power:));
    tools = VMButton(surface,self,@selector(options:));
    retry = VMButton(surface,self,@selector(retry:));
    [window setContentMinSize:NSMakeSize(LMLayoutCompactMin,LMSizeSheet)];
    [window restoreUtilityGeometry:[[NSUserDefaults standardUserDefaults] dictionaryForKey:@"Geometry"]];
    [window center];
    NSNotificationCenter *center = [NSNotificationCenter defaultCenter];
    [center addObserver:self selector:@selector(changed:) name:@"LumenToplevelStateDidChange" object:window];
    [center addObserver:self selector:@selector(changed:) name:LMAppearanceDidChangeNotification object:nil];
    [center addObserver:self selector:@selector(closed:) name:NSWindowWillCloseNotification object:window];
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
    if (![window isMiniaturized] && ([window isVisible] || [guests count])) [self refresh];
}
- (BOOL)lumenActivateWithOptions:(NSDictionary *)options { [self showWindow:nil]; return YES; }
- (BOOL)lumenOpenURLs:(NSArray *)urls action:(NSString *)action options:(NSDictionary *)options {
    [self showWindow:nil];
    if ([urls count]) [self presentTarget:[urls firstObject]];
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
    if (!LMWindowIsFullScreen(window)) [defaults setObject:[window utilityGeometry] forKey:@"Geometry"];
    if (selected && !inTrash) [defaults setObject:[selected objectForKey:@"id"] forKey:@"Selected"];
    [defaults synchronize];
}
- (void)closed:(NSNotification *)note { [self saveGeometry]; [self closeGuest]; }
// LMLifetime ends the app after the last window and activity have gone.
// GNUstep's utility default would also quit during a background import.
- (BOOL)applicationShouldTerminateAfterLastWindowClosed:(id)sender { return NO; }
- (NSApplicationTerminateReply)applicationShouldTerminate:(id)sender {
    if (job) {
        quitting = YES;
        if ([[job name] isEqual:@"create"]) [self cancelImport:nil];
        return NSTerminateLater;
    }
    return NSTerminateNow;
}
- (void)applicationWillTerminate:(NSNotification *)note {
    [self saveGeometry];
    [display disconnect];
    [query abandon:YES];
}
- (CGFloat)inset { return header && !LMWindowIsFullScreen(window) ? LMSizeHeader : 0; }
- (NSArray *)items { return [snapshot objectForKey:inTrash ? @"trash" : @"machines"]; }
- (BOOL)creating { return [[job name] isEqual:@"create"]; }
- (BOOL)canOpen { return snapshot && !job && !viewing && ![LMReview activeIn:window]; }
- (void)help:(id)sender {
    [display releaseInput];
    [LMReview presentIn:window header:[self inset] title:@"Using Virtual Machines"
        explanation:@"Choose an ISO to try or install a system. An installer sees only the virtual disk. After installing, eject the disc to start from that disk. For an existing IMG, RAW or QCOW2 disk, choose the image itself.\n\nClick the screen to type. The pointer is always free. Click Release Keyboard or press Ctrl+Alt+G to return here. F11 switches full screen.\n\nClosing the screen leaves the machine running. Shut it down from inside the guest before logging out."
        confirm:nil target:nil action:NULL];
}
- (void)showProblem:(NSString *)message {
    Replace(&problem,message);
    if (selected) detailPage = YES;
    [self layout];
    if (!viewing) [hint scrollRectToVisible:[hint bounds]];
    LMAnnounce(surface,message);
}
- (void)showLibrary:(id)sender {
    if ([LMReview activeIn:window] || [self creating]) return;
    [self closeGuest];
    if (sender != back && inTrash) { [self toggleTrash:nil]; return; }
    detailPage = NO;
    [self layout];
    [window makeFirstResponder:[listScroll isHidden] ? primary : (NSView *)list];
}
- (void)toggleTrash:(id)sender {
    if (job || [LMReview activeIn:window]) return;
    [self closeGuest];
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
        Replace(&selected,machine);
        Replace(&problem,nil);
        [detailsScroll resetScroll];
    }
    BOOL compact = NSWidth([surface bounds]) < LMLayoutListMin+LMLayoutDetailMin;
    BOOL showDetails = compact && open && !detailPage;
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
    [listScroll setFrame:NSMakeRect(0,LMSizeOptionRow,w-1,h-2*LMSizeOptionRow)];
    [listScroll setHasVerticalScroller:[[self items] count]*LMSizeOptionRow > NSHeight([listScroll frame])];
    [listScroll tile];
    NSSize size = [listScroll contentSize];
    [list setFrameSize:NSMakeSize(size.width,MAX(size.height,[[self items] count]*LMSizeOptionRow))];
    [list showMachines:[self items] selected:[selected objectForKey:@"id"] owner:self];
    NSString *label = inTrash ? @"All Machines" : [NSString stringWithFormat:@"Trash (%lu)",
        (unsigned long)[[snapshot objectForKey:@"trash"] count]];
    CGFloat tw = VMStyle(trash,label,inTrash ? LMIconBack : LMIconTrash,NO);
    [trash setOutlined:NO];
    [trash setEnabled:!job];
    [trash setFrame:LMLogicalRect(b,NSMakeRect(LMSpace2,h-LMSizeTarget-margin,tw,LMSizeTarget),rtl)];
    [sidebar setNeedsDisplay:YES];
}
- (void)arrangeDetails:(NSRect)frame {
    BOOL creating = [self creating];
    BOOL machine = selected && !creating;
    BOOL empty = !machine && !creating;
    BOOL live = machine && Live(selected);
    BOOL available = machine && (live || [[selected objectForKey:@"state"] isEqual:@"stopped"]);
    BOOL hasDisc = available && !inTrash && [[selected objectForKey:@"iso"] length];
    BOOL inserted = [[selected objectForKey:@"media"] length] > 0;
    BOOL firstRun = empty && !inTrash && !loadingFailed && snapshot;
    NSString *heading, *sub, *action, *note;
    NSInteger icon = -1;
    if (creating) {
        heading = canceling ? @"Canceling…" : @"Preparing your machine";
        sub = [source lastPathComponent];
        note = @"Making a private copy. You can close this window and follow progress in Activities.";
        action = @"Cancel";
    } else if (!snapshot || loadingFailed) {
        heading = loadingFailed ? @"Can’t open the library" : @"Opening your library…";
        sub = @"";
        note = @"";
        action = @"Try Again";
    } else if (empty) {
        heading = inTrash ? @"No virtual machines in Trash" : @"Try another operating system";
        sub = inTrash ? @"Machines you move to Trash also appear in Files." :
            @"Choose an installer or disk image. Your virtual machine gets its own disk, separate from this computer’s files.";
        action = inTrash ? @"All Machines" : @"Choose Image…";
        icon = inTrash ? LMIconBack : LMIconFolder;
        note = inTrash ? @"" : @"You can also drop an ISO, IMG, RAW or QCOW2 file here.";
    } else {
        heading = VMName([self items],selected);
        sub = inTrash ? [NSString stringWithFormat:@"Moved to Trash on %@", [NSDateFormatter
            localizedStringFromDate:[NSDate dateWithTimeIntervalSince1970:[[selected objectForKey:@"trashed"] doubleValue]]
            dateStyle:NSDateFormatterMediumStyle timeStyle:NSDateFormatterShortStyle]] : VMState(selected);
        action = !available ? @"Refresh" : inTrash ? @"Restore" : live ? @"Show Screen" : @"Start";
        icon = !available ? LMIconRefresh : inTrash ? LMIconUndo : live ? LMIconComputer : LMIconPlay;
        note = !available ? @"Check that your virtual machine files are available, then refresh." :
            inTrash ? @"Restore here or in Files. Emptying Trash in Files permanently deletes this machine and its virtual disk." :
            live ? @"Closing the screen leaves this machine on. Shut it down before logging out." :
            inserted ? @"The installer can only see the virtual disk. Eject the disc when you’re done installing." :
            @"Changes stay on this machine’s private disk.";
    }
    if (job && !creating) {
        sub = [[job name] isEqual:@"start"] ? @"Starting…" : @"Updating…";
    } else if ([shutdownID isEqual:[selected objectForKey:@"id"]] && live) {
        note = @"Shutdown requested. Check the machine’s screen for a question.";
    }
    if (problem) note = problem;
    [title setStringValue:heading];
    [title setTextColor:LMColorInk()];
    [subtitle setStringValue:sub];
    [subtitle setTextColor:live ? LMColorAccentText() : LMColorMuted()];
    [hint setStringValue:note];
    [hint setTextColor:problem ? LMRawColor(LMPaletteCurrent().critical) : LMColorMuted()];
    [art setHidden:creating || (!snapshot && !loadingFailed)];
    [art setNeedsDisplay:YES];
    [facts setHidden:!available];
    [progress setHidden:!creating];
    [primary setHidden:!snapshot && !loadingFailed];
    [primary setPrimary:!creating];
    [primary setEnabled:creating ? !canceling : !job];
    [settings setHidden:!available || inTrash || live];
    [disc setHidden:!hasDisc || (live && !inserted)];
    [more setHidden:!available];
    [more setEnabled:!job];
    [settings setEnabled:!job];
    [disc setEnabled:!job];
    CGFloat pw = VMStyle(primary,action,icon,NO);
    CGFloat sw = VMStyle(settings,@"Settings…",LMIconSliders,NO);
    CGFloat mw = VMStyle(more,@"More Actions",LMIconEllipsis,YES);
    CGFloat dw = VMStyle(disc,inserted ? @"Eject Disc" : @"Insert Disc",inserted ? LMIconEject : LMIconDrive,NO);
    [detailsScroll setFrame:frame];
    for (int pass=0; pass<2; pass++) {
        [detailsScroll tile];
        NSSize viewport = [detailsScroll contentSize];
        CGFloat col = MIN(LMSizeSheet,viewport.width-2*LMPageInset(viewport.width));
        CGFloat x = floor((viewport.width-col)/2), y = 0, center = floor(viewport.width/2);
        BOOL rtl = LMViewIsRTL(surface);
        if (![art isHidden]) {
            CGFloat w = firstRun ? LMLayoutNavigationInitial : LMSizeTabMin;
            CGFloat h = round(w*2/3);
            [art setFrame:NSMakeRect(center-w/2,y,w,h)];
            y += h+LMSpace4;
        }
        y = LMPlaceLabel(title,x,y,col,LMTypeTitleHeight,nil)+LMSpace2;
        y = LMPlaceLabel(subtitle,x,y,col,LMTypeBodyHeight,nil)+LMSpace5;
        if (creating) {
            [progress setFrame:NSMakeRect(x,y,col,LMSizeProgressHeight)];
            y += LMSizeProgressHeight+LMSpace6;
        }
        CGFloat groupWidth = pw;
        if (![more isHidden]) groupWidth += mw+LMSpace2;
        if (![settings isHidden]) {
            if (groupWidth+sw+LMSpace2 > col) sw = VMStyle(settings,@"Settings…",LMIconSliders,YES);
            groupWidth += sw+LMSpace2;
        }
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
        [primary setFrame:LMLogicalRect(buttons,NSMakeRect(bx,y,pw,LMSizeTarget),rtl)];
        y += LMSizeTarget + LMSpace5;
        if (available) {
            [facts setFrame:NSMakeRect(x,y,col,4*LMSpace8)];
            [facts showMachine:selected];
            y += NSHeight([facts frame])+LMSpace4;
        }
        if (![disc isHidden]) {
            [disc setFrame:NSMakeRect(center-dw/2,y,dw,LMSizeTarget)];
            y += LMSizeTarget+LMSpace3;
        }
        y = LMPlaceLabel(hint,x,y,col,LMTypeLabelHeight,nil);
        CGFloat top = MAX(LMSpace4,floor((viewport.height-y)/2));
        for (NSView *v in [details subviews]) if (![v isHidden])
            [v setFrameOrigin:NSMakePoint(NSMinX([v frame]),NSMinY([v frame])+top)];
        [details setFrameSize:NSMakeSize(viewport.width,MAX(viewport.height,top+y+LMSpace4))];
        BOOL scroll = y+2*LMSpace4 > viewport.height;
        if (scroll == [detailsScroll hasVerticalScroller]) break;
        [detailsScroll setHasVerticalScroller:scroll];
    }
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
    [keyboard setToolTip:focused ? @"Release Keyboard (Ctrl+Alt+G)" : @"Use Keyboard"];
    [library setFrame:LMLogicalRect(area,NSMakeRect(gap,y,lw,LMSizeTarget),rtl)];
    [library setEnabled:!job];
    CGFloat labelWidth = trailing-lw-4*gap;
    NSString *status = paused ? @"Paused" : focused ? @"Ctrl+Alt+G releases the keyboard" :
        [shutdownID isEqual:[selected objectForKey:@"id"]] ? @"Shutdown requested" : @"Click the screen to type";
    if (focused && LMStableTextWidth(status,LMTypeLabelSize,LMTypeBoldWeight) > labelWidth)
        status = @"Ctrl+Alt+G";
    NSString *label = fs ? [NSString stringWithFormat:@"%@  ·  %@",VMName([self items],selected),status] : status;
    if (LMStableTextWidth(label,LMTypeLabelSize,LMTypeBoldWeight) > labelWidth) label = status;
    [guestLabel setHidden:LMStableTextWidth(label,LMTypeLabelSize,LMTypeBoldWeight) > labelWidth];
    [guestLabel setStringValue:label];
    [guestLabel setTextColor:LMColorMuted()];
    [guestLabel setFrame:LMLogicalRect(area,NSMakeRect(lw+2*gap,y+LMSpace1,MAX(1,labelWidth),LMTypeBodyHeight),rtl)];
    NSRect screen = NSMakeRect(0,NSMinY(area)+LMSizeHeader,w,NSHeight(area)-LMSizeHeader);
    [display setFrame:screen];
    [display setHidden:displayStatus != nil];
    [connection setHidden:!displayStatus && !problem];
    [retry setHidden:!displayStatus || [displayStatus isEqual:@"Connecting…"]];
    if (![connection isHidden]) {
        [connection setStringValue:problem ?: displayStatus];
        [connection setTextColor:LMColorInk()];
        [connection setDrawsBackground:YES];
        [connection setBackgroundColor:LMColorWindowBg()];
        CGFloat width = MIN(w-2*LMSpace4,LMSizeSheet);
        LMPlaceLabel(connection,(w-width)/2,displayStatus ? NSMidY(screen)-LMSpace9 : NSMinY(screen),width,LMTypeBodyHeight,nil);
        CGFloat rw = VMStyle(retry,@"Reconnect",LMIconRefresh,NO);
        [retry setFrame:NSMakeRect((w-rw)/2,NSMaxY([connection frame])+LMSpace4,rw,LMSizeTarget)];
    }
}
- (void)layout {
    if (!retry || layoutBusy) return;
    layoutBusy = YES;
    NSRect area = [surface bounds];
    BOOL fs = LMWindowIsFullScreen(window);
    [header setHidden:fs && viewing];
    CGFloat inset = [header isHidden] || !header ? 0 : LMSizeHeader;
    area.origin.y += inset;
    area.size.height -= inset;
    BOOL focused = viewing && [window firstResponder] == display;
    NSString *caption = !viewing ? AppTitle : [NSString stringWithFormat:@"%@  —  %@",
        focused ? @"Ctrl+Alt+G releases keyboard" : AppTitle, VMName([self items],selected)];
    if (![[window title] isEqual:caption]) [window setTitle:caption];
    [fullItem setTitle:fs ? @"Leave Full Screen" : @"Enter Full Screen"];
    for (NSView *v in [NSArray arrayWithObjects:display,library,keyboard,full,tools,pause,guestLabel,connection,retry,nil])
        [v setHidden:!viewing];
    [back setAction:@selector(showLibrary:)];
    [back setHidden:YES];
    if (viewing) {
        [sidebar setHidden:YES];
        [detailsScroll setHidden:YES];
    }
    NSMutableArray *order = [NSMutableArray array];
    if (viewing) {
        [self arrangeGuest:area];
        [order addObjectsFromArray:[NSArray arrayWithObjects:library,keyboard,pause,tools,full,retry,nil]];
    } else {
        BOOL split = [[self items] count] && ![self creating] && !loadingFailed;
        LMColumnOptions opts = {.hasList=split, .page=detailPage ? LMDetail : LMList,
            .listWidth=LMLayoutListMin, .rtl=LMViewIsRTL(surface)};
        LMLayout panes = LMColumns(area,opts);
        [sidebar setHidden:NSWidth(panes.list)==0];
        [detailsScroll setHidden:NSWidth(panes.detail)==0];
        if (NSWidth(panes.list)>0) {
            [sidebar setHidden:NO];
            [self arrangeSidebar:panes.list];
            [order addObjectsFromArray:[NSArray arrayWithObjects:list,add,trash,nil]];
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
            [order addObjectsFromArray:[NSArray arrayWithObjects:back,more,settings,primary,disc,nil]];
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
    [surface setNeedsDisplay:YES];
    layoutBusy = NO;
}

// One asynchronous command path

- (BOOL)launch:(LMHelper *)task arguments:(NSArray *)args {
    NSArray *command = [LMHelper commandFromEnvironment:"LUMEN_VM_CLI"
        standard:[NSArray arrayWithObject:@"/usr/bin/lumen-vm"] action:@"--json"];
    command = [[command arrayByAddingObject:[task name]] arrayByAddingObjectsFromArray:args];
    return [task launch:command input:nil mergeReports:[[task name] isEqual:@"create"]];
}
- (void)refresh {
    if (query || job || quitting || [LMReview activeIn:window]) return;
    query = [[LMHelper alloc] initWithName:@"library" delegate:self];
    if (![self launch:query arguments:[NSArray array]]) [self task:query finished:1];
}
- (void)run:(NSString *)verb machine:(NSDictionary *)machine extra:(NSArray *)options {
    if (job || [LMReview activeIn:window]) return;
    [query abandon:YES];
    Replace(&query,nil); Replace(&queryReply,nil);
    Replace(&problem,nil);
    NSMutableArray *args = [NSMutableArray array];
    if (machine) {
        [args addObject:[machine objectForKey:@"id"]];
        [args addObject:@"--if-revision"];
        [args addObject:[machine objectForKey:@"revision"]];
    }
    if (options) [args addObjectsFromArray:options];
    job = [[LMHelper alloc] initWithName:verb delegate:self];
    BOOL importing = [self creating];
    activity = [LMActivity begin:importing ? @"Preparing a virtual machine" : @"Updating a virtual machine"
        owner:self show:@selector(showWindow:) stop:importing ? @selector(cancelImport:) : NULL];
    [activity setAppIdentifier:@"org.lumenstep.virtual-machines"];
    if (importing) {
        canceling = NO;
        [progress setCompleted:0 total:0 label:@"Copying image"];
        [progress setWorkingDelayed:YES];
        [detailsScroll resetScroll];
    }
    [self layout];
    if (![self launch:job arguments:args]) [self task:job finished:1];
}
- (void)cancelImport:(id)sender {
    if (![self creating] || canceling) return;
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
        [progress setCompleted:n total:total label:@"Copying image"];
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
    BOOL initial = !snapshot;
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
        if (viewing && !Live(match)) [self closeGuest];
        if (!match && !initial) detailPage = NO;
        Replace(&selected,match ?: [[self items] firstObject]);
        if (!Live(Find([snapshot objectForKey:@"machines"],shutdownID))) Replace(&shutdownID,nil);
        [self layout];
        if (initial) {
            [window makeFirstResponder:selected ? (NSView *)list : primary];
            if (selected) [list scrollRectToVisible:[list rectForRow:[[self items] indexOfObject:selected]]];
        }
    }
    if (pendingOpen && ![LMReview activeIn:window]) {
        NSString *target = [[pendingOpen retain] autorelease];
        Replace(&pendingOpen,nil);
        [self presentTarget:target];
    }
}
- (void)task:(LMHelper *)task finished:(int)status {
    NSString *verb = [[[task name] retain] autorelease];
    NSString *fallback = @"Couldn’t reach the virtual machine service. Check that lumen-vm is installed, then try again.";
    if (task == query) {
        NSDictionary *result = [queryReply autorelease];
        queryReply = nil;
        Replace(&query,nil);
        if ([LMReview activeIn:window]) return;
        if (!status && [result objectForKey:@"machines"]) [self receivedLibrary:result];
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
    [activity finish]; activity = nil;
    if ([verb isEqual:@"create"]) {
        Replace(&source,nil);
        [progress setWorkingDelayed:NO];
        [progress setActive:NO];
    }
    if (quitting) { [NSApp replyToApplicationShouldTerminate:YES]; return; }
    if (status || ![result objectForKey:@"id"]) {
        NSString *error = canceling ? @"Copy canceled. The original file is unchanged." :
            ([result objectForKey:@"error"] ?: fallback);
        canceling = NO;
        [self showProblem:error];
        [self refresh];
        return;
    }
    if ([verb isEqual:@"create"] || [verb isEqual:@"restore"]) inTrash = NO;
    if ([verb isEqual:@"trash"] || [verb isEqual:@"purge"]) {
        detailPage = NO;
        Replace(&selected,nil);
    } else {
        Replace(&selected,result);
        detailPage = YES;
    }
    if ([verb isEqual:@"create"] && !canceling) {
        [self run:@"start" machine:result extra:nil];
        return;
    }
    canceling = NO;
    if ([verb isEqual:@"shutdown"]) Replace(&shutdownID,[result objectForKey:@"id"]);
    if ([verb isEqual:@"start"] && Live(result)) {
        // A closed window still needs an activity before the last job ends.
        [self trackGuest:result];
        if ([window isVisible]) [self showGuest];
    }
    if (!Live(selected) && viewing) [self closeGuest];
    [self layout];
    [self refresh];
}

// Create and edit

- (void)choose:(id)sender {
    if (![self canOpen]) return;
    NSOpenPanel *panel = [NSOpenPanel openPanel];
    [panel setTitle:@"Choose an Installer or Disk Image"];
    [panel setPrompt:@"Image"];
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
    [self closeGuest];
    Replace(&problem,nil);
    if ([path hasPrefix:@"lumen-vm:"]) {
        NSDictionary *machine = Find([snapshot objectForKey:@"machines"],[path substringFromIndex:9]);
        if (!machine) { [self showProblem:@"This machine is no longer in the library."]; return; }
        inTrash = NO;
        detailPage = YES;
        [self selectMachine:machine open:NO];
        if (Live(machine)) [self showGuest];
        return;
    }
    if ([path hasPrefix:@"file:"]) path = [[NSURL URLWithString:path] path];
    struct stat st;
    if (![path isAbsolutePath] || ![ImageTypes() containsObject:[[path pathExtension] lowercaseString]] ||
        lstat([path fileSystemRepresentation],&st) || !S_ISREG(st.st_mode)) {
        [self showProblem:@"Choose a local ISO, IMG, RAW or QCOW2 file. Links and devices can’t be used."];
        return;
    }
    Replace(&fingerprint,[NSString stringWithFormat:@"%llu:%llu:%lld:%lld:%lld",
        (unsigned long long)st.st_dev,(unsigned long long)st.st_ino,(long long)st.st_size,
        st.st_mtim.tv_sec*1000000000LL+st.st_mtim.tv_nsec,st.st_ctim.tv_sec*1000000000LL+st.st_ctim.tv_nsec]);
    Replace(&source,path);
    [self edit:nil];
}
- (void)edit:(id)sender {
    if (![self canOpen]) return;
    BOOL creating = source != nil;
    BOOL installer = [[[source pathExtension] lowercaseString] isEqual:@"iso"];
    if (!creating && (inTrash || ![[selected objectForKey:@"state"] isEqual:@"stopped"])) return;
    Replace(&reviewed,creating ? [snapshot objectForKey:@"defaults"] : selected);
    NSString *name = creating ? [[source lastPathComponent] stringByDeletingPathExtension] : [reviewed objectForKey:@"name"];
    NSString *message = creating ? [NSString stringWithFormat:installer ?
        @"Start from a copy of “%@”. The installer gets a new virtual disk. Your original file and drives stay separate." :
        @"Start from a private copy of “%@”. Changes stay in the copy. Your original image and drives stay separate.",
        [source lastPathComponent]] :
        @"These settings apply to this machine the next time it starts.";
    LMFormSheet *sheet = [LMFormSheet presentFormIn:window header:[self inset]
        title:creating ? @"New Virtual Machine" : @"Machine Settings" explanation:message
        confirm:creating ? @"Create and Start" : @"Save" target:self action:@selector(save:)];
    [sheet setValidator:self];
    [sheet addField:@"name" label:@"Name" required:YES value:name help:@"Choose a name you’ll recognize in the library." remedy:@"Use 1 to 80 characters on one line."];
    LMChoice *net = [[[LMChoice alloc] initWithFrame:NSZeroRect pullsDown:NO] autorelease];
    [net addItemsWithTitles:[NSArray arrayWithObjects:@"Offline",@"Share this computer’s connection",nil]];
    [net selectItemAtIndex:[[reviewed objectForKey:@"network"] isEqual:@"nat"]];
    [net setToolTip:@"Network"];
    [sheet addControl:@"network" label:@"Network" control:net
        help:@"Sharing lets the machine reach the internet, your local network and services on this computer."];
    if (creating) [sheet addDetailsDisclosure:@"Customize hardware"];
    [sheet addField:@"memory" label:@"Memory (MiB)" required:YES value:[[reviewed objectForKey:@"memory"] stringValue]
        help:@"1,024 MiB is 1 GiB." remedy:@"Enter a whole number from 256 to 65536."];
    [sheet addField:@"cpus" label:@"Processors" required:YES value:[[reviewed objectForKey:@"cpus"] stringValue]
        help:nil remedy:@"Enter a whole number from 1 to 32."];
    if (installer) [sheet addField:@"disk" label:@"Virtual disk limit (GiB)" required:YES
        value:[[reviewed objectForKey:@"disk"] stringValue] help:@"Space is used as you fill the disk."
        remedy:@"Enter a whole number from 1 to 2048."];
    if ([[reviewed objectForKey:@"arch"] isEqual:@"amd64"]) {
        LMChoice *boot = [[[LMChoice alloc] initWithFrame:NSZeroRect pullsDown:NO] autorelease];
        [boot addItemsWithTitles:[NSArray arrayWithObjects:@"UEFI",@"Legacy BIOS",nil]];
        [boot selectItemAtIndex:[[reviewed objectForKey:@"firmware"] isEqual:@"bios"]];
        [boot setToolTip:@"Startup firmware"];
        [sheet addControl:@"firmware" label:@"Startup firmware" control:boot
            help:@"Use Legacy BIOS for older systems that won’t start with UEFI."];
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
        if (source) [args addObjectsFromArray:[NSArray arrayWithObjects:source,@"--if-source",fingerprint,@"--progress",nil]];
        for (NSString *key in [NSArray arrayWithObjects:@"name",@"cpus",@"memory",@"disk",nil]) {
            if (![sheet fieldForKey:key]) continue;
            [args addObject:[NSString stringWithFormat:@"--%@=%@",key,[sheet stringForKey:key]]];
        }
        [args addObject:[(LMChoice *)[sheet controlForKey:@"network"] indexOfSelectedItem] ? @"--network=nat" : @"--network=off"];
        [args addObject:[(LMChoice *)[sheet controlForKey:@"firmware"] indexOfSelectedItem] ? @"--firmware=bios" : @"--firmware=uefi"];
        [self run:source ? @"create" : @"configure" machine:source ? nil : reviewed extra:args];
    }
    Replace(&reviewed,nil);
    Replace(&fingerprint,nil);
    if (![sheet confirmed]) Replace(&source,nil);
}

// Machine commands

- (BOOL)allows:(SEL)action {
    if ([LMReview activeIn:window]) return NO;
    if (sel_isEqual(action,@selector(showWindow:))) return YES;
    if (job) return NO;
    BOOL running = [[selected objectForKey:@"state"] isEqual:@"running"];
    BOOL stopped = [[selected objectForKey:@"state"] isEqual:@"stopped"];
    if (sel_isEqual(action,@selector(help:)) || sel_isEqual(action,@selector(showLibrary:))) return YES;
    if (sel_isEqual(action,@selector(toggleFullScreen:))) return viewing && LMWindowSupportsFullScreen();
    if (sel_isEqual(action,@selector(releaseKeyboard:))) return [window firstResponder] == display;
    if (sel_isEqual(action,@selector(sendCAD:)) || sel_isEqual(action,@selector(sendF11:)) ||
        sel_isEqual(action,@selector(sendEscape:))) return viewing && running && [display isConnected];
    if (sel_isEqual(action,@selector(choose:))) return [self canOpen];
    if (sel_isEqual(action,@selector(toggleTrash:))) return !inTrash && !viewing;
    if (!selected) return NO;
    if (sel_isEqual(action,@selector(restore:)) || sel_isEqual(action,@selector(destructiveTrash:))) return inTrash && stopped;
    if (inTrash) return NO;
    if (sel_isEqual(action,@selector(edit:)) || sel_isEqual(action,@selector(moveToTrash:))) return stopped;
    if (sel_isEqual(action,@selector(activate:))) return !viewing && (stopped || Live(selected));
    if (sel_isEqual(action,@selector(shutdown:))) return running;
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
    return action && [self allows:action];
}
- (void)primary:(id)sender {
    if ([self creating]) { [self cancelImport:nil]; return; }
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
    if ([self allows:_cmd]) [self run:@"shutdown" machine:selected extra:nil];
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
        explanation:@"Unsaved work in this virtual machine will be lost. Try Shut Down first. This computer will stay on."
        confirm:@"Force Off" target:self action:@selector(confirm:)];
}
- (void)destructiveTrash:(id)sender {
    if (![self allows:_cmd]) return;
    Replace(&reviewed,selected);
    [LMReview presentIn:window header:[self inset]
        title:[NSString stringWithFormat:@"Delete “%@” permanently?",VMName([self items],reviewed)]
        explanation:@"This deletes the machine and everything on its virtual disk. Your original image is left alone. You can’t undo this."
        confirm:@"Delete Permanently" target:self action:@selector(confirm:)];
}
- (void)confirm:(LMReview *)sheet {
    if ([sheet confirmed]) [self run:Live(reviewed) ? @"force-off" : @"purge" machine:reviewed
        extra:[NSArray arrayWithObject:@"--yes"]];
    Replace(&reviewed,nil);
}
- (void)options:(LMBarButton *)sender {
    [display releaseInput];
    NSMenu *menu = [[[NSMenu alloc] initWithTitle:@"Machine"] autorelease];
    if (inTrash) [self menu:menu title:@"Delete Permanently…" action:@selector(destructiveTrash:) key:@""];
    else if (Live(selected)) {
        if (viewing) {
            [self menu:menu title:@"Send Ctrl+Alt+Delete" action:@selector(sendCAD:) key:@""];
            [self menu:menu title:@"Send F11" action:@selector(sendF11:) key:@""];
            [self menu:menu title:@"Send Escape" action:@selector(sendEscape:) key:@""];
            if ([[selected objectForKey:@"media"] length])
                [self menu:menu title:@"Eject Disc" action:@selector(changeMedia:) key:@""];
            [menu addItem:[NSMenuItem separatorItem]];
        }
        [self menu:menu title:[[selected objectForKey:@"state"] isEqual:@"paused"] ? @"Resume" : @"Pause"
            action:@selector(power:) key:@""];
        [self menu:menu title:@"Shut Down" action:@selector(shutdown:) key:@""];
        [self menu:menu title:@"Force Off…" action:@selector(destructive:) key:@""];
    } else [self menu:menu title:@"Move to Trash" action:@selector(moveToTrash:) key:@""];
    [menu addItem:[NSMenuItem separatorItem]];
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

- (void)showGuest {
    if (!Live(selected)) return;
    viewing = YES;
    Replace(&problem,nil);
    [display setInputEnabled:[[selected objectForKey:@"state"] isEqual:@"running"]];
    [display connectToSocket:[selected objectForKey:@"vnc"]];
    [window makeFirstResponder:library];
}
- (void)closeGuest {
    if (!viewing) return;
    viewing = NO;
    LMWindowSetFullScreen(window,NO);
    [display disconnect];
    Replace(&displayStatus,nil);
    [self layout];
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
        [LMReview activeIn:window] || [NSApp modalWindow]) return NO;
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
    if (viewing && [window firstResponder] == display) {
        if (control && (flags & NSAlternateKeyMask) && (key == 'g' || key == 'G' || [event keyCode] == 42)) {
            if (down) [self releaseKeyboard:nil];
            return YES;
        }
        return [display handleKeyEvent:event];
    }
    if (!down) return NO;
    if (key == 27) {
        if ([self creating]) [self cancelImport:nil];
        else if (LMWindowIsFullScreen(window)) [self toggleFullScreen:nil];
        else if (viewing || detailPage) [self showLibrary:nil];
        else return NO;
        return YES;
    }
    if (key == NSF6FunctionKey) {
        if (viewing) [window makeFirstResponder:keyboard];
        else if (![sidebar isHidden] && ![detailsScroll isHidden])
            [window makeFirstResponder:[window firstResponder] == list ? (NSView *)primary : list];
        return YES;
    }
    if (control && (key == 'o' || key == 'n')) { [self choose:nil]; return YES; }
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
