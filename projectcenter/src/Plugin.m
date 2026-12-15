// SPDX-License-Identifier: GPL-2.0-or-later
// Loads into the Debian ProjectCenter 0.7 binary and connects the LumenStep
// interface to the upstream project, editor, build and launch controllers.
#import "Core.h"
#import <ProjectCenter/PCFileCreator.h>

@interface NSObject (LPCAppController)
- (id)projectManager;
- (id)menuController;
- (id)logController;
- (id)prefController;
- (void)showPanel;
@end

static NSDictionary *childArguments;

PCProjectManager *LPCManager(void) { return [(id)[NSApp delegate] projectManager]; }
id LPCMenuController(void) { return [(id)[NSApp delegate] menuController]; }

// Application --------------------------------------------------------------

static BOOL opening;

static void finishLaunching(id self, SEL cmd, NSNotification *note) {
    // Upstream opens a scratch project in ~/PCExample for window-based menu
    // styles and deletes that folder on quit. Neither step happens here.
    if ([[self prefController] boolForKey:@"DisplayLog"]) [[self logController] showPanel];
    [[NSNotificationCenter defaultCenter] postNotificationName:PCAppDidInitNotification object:nil];
    [[LPCCommands shared] install];
    if (![[[self projectManager] loadedProjects] count] && !opening) [LPCWelcome show];
}

static IMP openFileOriginal;
static BOOL openFile(id self, SEL cmd, NSApplication *app, NSString *path) {
    BOOL folder=NO;
    if (![[NSFileManager defaultManager] fileExistsAtPath:path isDirectory:&folder]) return NO;
    while ([path hasSuffix:@"/"] && [path length]>1) path=[path substringToIndex:[path length]-1];
    opening=YES;
    BOOL done=NO;
    if ([[path pathExtension] isEqual:@"pcproj"] || [[path pathExtension] isEqual:@"project"] || folder) {
        NSString *project=path;
        if ([[path lastPathComponent] isEqual:@"PC.project"]) project=[path stringByDeletingLastPathComponent];
        if ([[project pathExtension] isEqual:@"pcproj"]) project=[project stringByDeletingLastPathComponent];
        done=[LPCWelcome openProjectAt:project];
    } else done=((BOOL(*)(id,SEL,id,id))openFileOriginal)(self,cmd,app,path);
    opening=NO;
    if (!done && ![[LPCManager() loadedProjects] count]) [LPCWelcome show];
    return done;
}

static IMP shouldTerminateOriginal;
static BOOL terminating;
static NSApplicationTerminateReply shouldTerminate(id self, SEL cmd, id sender) {
    terminating=YES;
    NSApplicationTerminateReply reply=((NSApplicationTerminateReply(*)(id,SEL,id))shouldTerminateOriginal)(self,cmd,sender);
    // Upstream answers "later" when a save panel is cancelled, but never
    // sends the later answer, so the application would stop responding.
    if (reply!=NSTerminateNow) { terminating=NO; return NSTerminateCancel; }
    return reply;
}

static IMP saveModified;
static BOOL askToSave(id self, SEL cmd, id manager, NSString *save, NSString *discard, NSString *cancel) {
    // Upstream discards every edit when Escape or the close button ends this
    // panel. Only a button may confirm that.
    BOOL go=((BOOL(*)(id,SEL,id,id,id,id))saveModified)(self,cmd,manager,save,discard,cancel);
    return LPCGet(self,"clickedButton") ? go : NO;
}

static void willTerminate(id self, SEL cmd, NSNotification *note) {
    // Upstream also deletes ~/PCExample here. The rest of its cleanup stays.
    id preferences=[self prefController];
    NSString *root=[preferences stringForKey:@"RootBuildDirectory"];
    if ([root length] && [preferences boolForKey:@"DeleteBuildCacheWhenQuitting"])
        for (NSString *item in [[NSFileManager defaultManager] directoryContentsAtPath:root])
            if ([[item pathExtension] isEqual:@"build"])
                [[PCFileManager defaultManager] removeFile:item fromDirectory:root removeDirsIfEmpty:YES];
    [LPCGet(self,"doConnection") invalidate];
}

static BOOL reopen(id self, SEL cmd, NSApplication *app, BOOL visible) {
    if (!visible && ![[LPCManager() loadedProjects] count]) [LPCWelcome show];
    return YES;
}

@interface LPCObserver : NSObject
@end
@implementation LPCObserver
+ (void)bundleLoaded:(NSNotification *)note { LPCInstallEditorHooks(); }
+ (void)activeProject:(NSNotification *)note {
    if (![note object] && !terminating) [self performSelector:@selector(welcome) withObject:nil afterDelay:0];
}
+ (void)appearance:(NSNotification *)note {
    for (PCProject *project in [[LPCManager() loadedProjects] allValues]) [[LPCWorkspace workspaceForProject:project] appearanceChanged];
    LPCRememberColors();
    for (NSWindow *window in [NSApp windows]) [[window contentView] setNeedsDisplay:YES];
}
+ (void)windowKey:(NSNotification *)note {
    NSWindow *window=[note object];
    if ([[window contentView] isKindOfClass:[LPCWorkspace class]]) return;
    LPCPolish([window contentView]);
    [[window contentView] setNeedsDisplay:YES];
}
+ (void)welcome { if (![[LPCManager() loadedProjects] count]) [LPCWelcome show]; }
@end

// Project window -----------------------------------------------------------

static IMP windowInit, windowTitle, windowContent, windowStatus;

static PCProject *projectOf(id window) { return LPCGet(window,"project"); }
static LPCWorkspace *spaceOf(id window) { return [LPCWorkspace workspaceForProject:projectOf(window)]; }

static id initWindow(id self, SEL cmd, PCProject *project) {
    id window=((id(*)(id,SEL,id))windowInit)(self,cmd,project);
    if (window) [LPCWorkspace installInWindow:window project:project];
    return window;
}
static void setTitle(id self, SEL cmd) {
    // The compositor matches this suffix to select the unified header.
    [LPCGet(self,"projectWindow") setTitle:[NSString stringWithFormat:@"%@ — ProjectCenter",[projectOf(self) projectName]]];
}
static void setContent(id self, SEL cmd, NSView *view) {
    LPCWorkspace *space=spaceOf(self);
    if (!space) ((void(*)(id,SEL,id))windowContent)(self,cmd,view);
    else [space setHostedView:view];
}
static void statusText(id self, SEL cmd, NSString *text) {
    ((void(*)(id,SEL,id))windowStatus)(self,cmd,text);
    if ([text length]) [spaceOf(self) setStatus:text];
}
static void showBuild(id self, SEL cmd, id sender) { [spaceOf(self) showPanelTab:PanelBuild]; }
static void showLaunch(id self, SEL cmd, id sender) { [spaceOf(self) showPanelTab:PanelOutput]; }
static void showLoaded(id self, SEL cmd, id sender) { }
static void toggleToolbar(id self, SEL cmd) { [spaceOf(self) toggleSidebar:nil]; }

static void newFile(id self, SEL cmd, PCProject *project) { [LPCNewFile showForProject:project]; }

static IMP removeOriginal;
static BOOL removeFiles(PCProjectManager *self, SEL cmd) {
    // Upstream's question does not name the file, and Return deletes it from disk.
    PCProject *project=[self rootActiveProject], *target=LPCGet(self,"activeProject");
    NSArray *files=[[project projectBrowser] selectedFiles];
    NSString *key=[project keyForCategory:[[project projectBrowser] nameOfSelectedCategory]];
    if (![files count] || !key || [key isEqual:PCSubprojects] || [key isEqual:PCLibraries])
        return ((BOOL(*)(id,SEL))removeOriginal)(self,cmd);
    NSString *what=[files count]==1 ? [[files objectAtIndex:0] lastPathComponent] :
        [NSString stringWithFormat:@"%lu files",(unsigned long)[files count]];
    NSInteger answer=NSRunAlertPanel(@"Remove from Project",@"Remove %@ from %@? The file can stay in the project folder.",
        @"Remove",@"Cancel",@"Delete from Disk",what,[target projectName]);
    BOOL erase=answer==NSAlertOtherReturn;
    if (answer!=NSAlertDefaultReturn && !erase) return NO;
    NSString *directory=[target dirForCategoryKey:key];
    BOOL done=[target removeFiles:files forKey:key notify:YES];
    if (done && erase) {
        done=[[PCFileManager defaultManager] removeFiles:files fromDirectory:directory removeDirsIfEmpty:YES];
        [target save];
    }
    if (!done) NSRunAlertPanel(@"Remove from Project",@"%@ could not be removed.",@"OK",nil,nil,what);
    return done;
}

static IMP preferenceBool;
static BOOL boolForKey(id self, SEL cmd, NSString *key) {
    // One window holds the editor, build and run views.
    if ([key isEqual:@"UseTearOffWindows"]) return NO;
    return ((BOOL(*)(id,SEL,id))preferenceBool)(self,cmd,key);
}

// Build --------------------------------------------------------------------

static IMP buildOriginal, cleanupOriginal;
static LPCWorkspace *spaceFor(id controller) { return [LPCWorkspace workspaceForProject:LPCGet(controller,"project")]; }

static void build(PCProjectBuilder *self, SEL cmd, id sender) {
    [spaceFor(self) buildStartedCleaning:[self isCleaning]];
    ((void(*)(id,SEL,id))buildOriginal)(self,cmd,sender);
}
static void buildData(id self, SEL cmd, NSData *data, BOOL error) { [spaceFor(self) buildData:data error:error]; }
static void cleanup(id self, SEL cmd, NSString *message) {
    ((void(*)(id,SEL,id))cleanupOriginal)(self,cmd,message);
    [spaceFor(self) buildFinished:message];
}

// Run ----------------------------------------------------------------------

static IMP runOriginal, runEnded, taskArguments;
static BOOL launching;

static void setArguments(NSTask *self, SEL cmd, NSArray *arguments) {
    if (launching) {
        // A child app joins the same theme, display backend and menu style.
        NSMutableArray *all=[NSMutableArray arrayWithArray:arguments];
        for (NSString *key in childArguments) {
            [all addObject:[@"-" stringByAppendingString:key]];
            [all addObject:[childArguments objectForKey:key]];
        }
        arguments=all;
    }
    ((void(*)(id,SEL,id))taskArguments)(self,cmd,arguments);
}
static void run(PCProjectLauncher *self, SEL cmd, id sender) {
    id before=LPCGet(self,"launchTask");
    launching=[[LPCGet(self,"project") projectTypeName] isEqual:@"Application"];
    ((void(*)(id,SEL,id))runOriginal)(self,cmd,sender);
    launching=NO;
    if (!before && LPCGet(self,"launchTask")) [spaceFor(self) runStarted];
}
static void runData(id self, SEL cmd, NSData *data, BOOL error) { [spaceFor(self) runData:data error:error]; }
static void ended(id self, SEL cmd, NSNotification *note) {
    NSTask *task=[[[note object] retain] autorelease];
    BOOL mine=task==LPCGet(self,"launchTask");
    LPCWorkspace *space=mine ? spaceFor(self) : nil;
    ((void(*)(id,SEL,id))runEnded)(self,cmd,note);
    if (!mine) return;
    [space runFinishedWithStatus:[task terminationStatus]
        signalled:[task terminationReason]==NSTaskTerminationReasonUncaughtSignal];
}

@interface ProjectCenterLumen : NSObject
@end
@implementation ProjectCenterLumen

+ (void)load {
    NSAutoreleasePool *pool=[NSAutoreleasePool new];
    // Upstream reads its settings, and stores the missing ones, before launch ends.
    [[NSUserDefaults standardUserDefaults] registerDefaults:[NSDictionary dictionaryWithObjectsAndKeys:
        @"DejaVuSansMono",@"EditorTextFont",@"13",@"EditorTextFontSize",
        @"DejaVuSansMono",@"ConsoleFixedFont",@"12",@"ConsoleFixedFontSize",
        @"RGB 0.141 0.173 0.224",@"EditorForegroundColor",@"White 1.0",@"EditorBackgroundColor",
        @"RGB 0.812 0.886 0.980",@"EditorSelectionColor",
        @"NO",@"PromtOnClean",@"NO",@"PromtOnQuit",@"NO",@"DisplayLog",@"YES",@"RememberWindows",
        @"NO",@"SaveOnQuit",@"YES",@"KeepBackup",nil]];
    [[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(start:)
        name:NSApplicationWillFinishLaunchingNotification object:nil];
    [pool release];
}

+ (void)start:(NSNotification *)note {
    NSUserDefaults *defaults=[NSUserDefaults standardUserDefaults];
    NSMutableDictionary *pass=[NSMutableDictionary dictionary];
    NSDictionary *given=[defaults volatileDomainForName:NSArgumentDomain];
    for (NSString *key in [NSArray arrayWithObjects:@"GSBackend",@"GSTheme",@"GSSuppressAppIcon",
            @"NSInterfaceStyleDefault",@"NSMenuInterfaceStyle",nil])
        if ([given objectForKey:key]) [pass setObject:[[given objectForKey:key] description] forKey:key];
    childArguments=[pass copy];
    LPCInstallMenus();

    Class app=[[NSApp delegate] class] ?: NSClassFromString(@"PCAppController");
    LPCHook(app,@selector(applicationDidFinishLaunching:),(IMP)finishLaunching);
    openFileOriginal=LPCHook(app,@selector(application:openFile:),(IMP)openFile);
    shouldTerminateOriginal=LPCHook(app,@selector(applicationShouldTerminate:),(IMP)shouldTerminate);
    LPCHook(app,@selector(applicationWillTerminate:),(IMP)willTerminate);
    saveModified=LPCHook(NSClassFromString(@"PCSaveModified"),
        NSSelectorFromString(@"saveFilesWithEditorManager:defaultButtonText:alternateButtonText:otherButtonText:"),(IMP)askToSave);
    class_addMethod(app,@selector(applicationShouldHandleReopen:hasVisibleWindows:),(IMP)reopen,"c@:@c");
    preferenceBool=LPCHook(NSClassFromString(@"PCPrefController"),@selector(boolForKey:),(IMP)boolForKey);

    removeOriginal=LPCHook([PCProjectManager class],@selector(removeProjectFiles),(IMP)removeFiles);
    LPCHook([PCFileCreator class],@selector(newFileInProject:),(IMP)newFile);

    Class window=[PCProjectWindow class];
    windowInit=LPCHook(window,@selector(initWithProject:),(IMP)initWindow);
    windowTitle=LPCHook(window,@selector(setTitle),(IMP)setTitle);
    windowContent=LPCHook(window,@selector(setCustomContentView:),(IMP)setContent);
    windowStatus=LPCHook(window,@selector(updateStatusLineWithText:),(IMP)statusText);
    LPCHook(window,@selector(showProjectBuild:),(IMP)showBuild);
    LPCHook(window,@selector(showProjectLaunch:),(IMP)showLaunch);
    LPCHook(window,@selector(showProjectLoadedFiles:),(IMP)showLoaded);
    LPCHook(window,@selector(toggleToolbar),(IMP)toggleToolbar);

    Class builder=[PCProjectBuilder class];
    buildOriginal=LPCHook(builder,@selector(build:),(IMP)build);
    cleanupOriginal=LPCHook(builder,@selector(cleanupAfterMake:),(IMP)cleanup);
    LPCHook(builder,@selector(logData:error:),(IMP)buildData);

    Class launcher=[PCProjectLauncher class];
    runOriginal=LPCHook(launcher,@selector(run:),(IMP)run);
    runEnded=LPCHook(launcher,@selector(runDidTerminate:),(IMP)ended);
    LPCHook(launcher,@selector(logData:error:),(IMP)runData);
    // NSTask is a class cluster, so the hook belongs on the concrete class.
    taskArguments=LPCHook(object_getClass([[NSTask new] autorelease]),@selector(setArguments:),(IMP)setArguments);

    NSNotificationCenter *center=[NSNotificationCenter defaultCenter];
    [center addObserver:[LPCObserver class] selector:@selector(bundleLoaded:) name:NSBundleDidLoadNotification object:nil];
    [center addObserver:[LPCObserver class] selector:@selector(activeProject:)
        name:PCActiveProjectDidChangeNotification object:nil];
    [center addObserver:[LPCObserver class] selector:@selector(windowKey:) name:NSWindowDidBecomeKeyNotification object:nil];
    [center addObserver:[LPCObserver class] selector:@selector(appearance:)
        name:LMAppearanceDidChangeNotification object:nil];
}
@end
