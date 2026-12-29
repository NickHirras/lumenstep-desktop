// SPDX-License-Identifier: GPL-2.0-or-later
#import "Core.h"
#import <LumenStep/LumenPaneDivider.inc>

static const CGFloat Rail=248, EditorMinimum=720, CompactEditorMinimum=620;
static const CGFloat Toolbar=LMSizeHeader, TabHeight=36, JumpHeight=28, FindHeight=42, StatusHeight=26;

static NSHashTable *workspaces;    // weak, emptied by -detach
static NSString *const OpenFilesKey=@"LumenOpenFiles";

@interface LPCZoomLabel : NSTextField
@end
@implementation LPCZoomLabel
- (NSString *)accessibilityLabel { return [@"Editor zoom, " stringByAppendingString:[self stringValue]]; }
@end

@interface LPCClipView : NSView
@end
@implementation LPCClipView
- (id)initWithFrame:(NSRect)frame {
    if ((self=[super initWithFrame:frame])) [self setAutoresizesSubviews:NO];
    return self;
}
- (BOOL)isFlipped { return YES; }
@end

@interface LPCStatusPill : NSView {
@public
    LPCWorkspace *workspace;
    LMProgress *progress;
    LMControlMotion motion;
    LMValueMotion settle;
    NSTrackingRectTag tracking;
    BOOL hover, pressed, spaceDown;
}
- (id)initWithWorkspace:(LPCWorkspace *)owner;
- (void)syncProgressCompleted:(NSUInteger)done total:(NSUInteger)total
                        label:(NSString *)verb active:(BOOL)active;
- (void)noteOutcomeSettled;
@end

@implementation LPCStatusPill
- (id)initWithWorkspace:(LPCWorkspace *)owner {
    if ((self=[super initWithFrame:NSZeroRect])) {
        workspace=owner;
        progress=[[[LMProgress alloc] initWithFrame:NSMakeRect(0,0,LMSizeLoading,LMSizeLoading)] autorelease];
        [progress setStyle:LMProgressStyleCircular];
        [progress setWavy:NO];
        [progress setThickness:2.75];
        [progress setActive:NO];
        [self addSubview:progress];
        [self setToolTip:@"Show build status and issues"];
    }
    return self;
}
- (void)dealloc {
    if (tracking) [self removeTrackingRect:tracking];
    [super dealloc];
}
- (BOOL)isFlipped { return YES; }
- (BOOL)acceptsFirstMouse:(NSEvent *)event { return YES; }
- (BOOL)acceptsFirstResponder { return YES; }
- (BOOL)becomeFirstResponder { [self setNeedsDisplay:YES]; return YES; }
- (BOOL)resignFirstResponder { spaceDown=NO; [self setNeedsDisplay:YES]; return YES; }
- (void)refreshTracking {
    if (tracking) { [self removeTrackingRect:tracking]; tracking=0; }
    if ([self window] && !NSIsEmptyRect([self bounds]))
        tracking=[self addTrackingRect:[self bounds] owner:self userData:NULL assumeInside:NO];
}
- (void)layoutProgress {
    NSRect box=[self bounds];
    BOOL rtl=LMViewIsRTL(self);
    CGFloat side=MIN(LMSizeLoading,MAX(14,NSHeight(box)-8));
    NSRect pr=NSMakeRect(MAX(28,NSWidth(box)-10-side),floor((NSHeight(box)-side)/2.0),side,side);
    [progress setFrame:LMLogicalRect(box,pr,rtl)];
}
- (void)setFrame:(NSRect)frame {
    [super setFrame:frame];
    if (tracking) [self refreshTracking];
    [self layoutProgress];
}
- (void)setFrameSize:(NSSize)size {
    [super setFrameSize:size];
    if (tracking) [self refreshTracking];
    [self layoutProgress];
}
- (void)resetCursorRects {
    [super resetCursorRects];
    [self refreshTracking];
    hover=NO;
}
- (void)mouseEntered:(NSEvent *)e { hover=YES; [self setNeedsDisplay:YES]; }
- (void)mouseExited:(NSEvent *)e { hover=NO; [self setNeedsDisplay:YES]; }
- (void)syncProgressCompleted:(NSUInteger)done total:(NSUInteger)total
                        label:(NSString *)verb active:(BOOL)active {
    if (active) {
        [progress setCompleted:done total:total label:verb];
        [progress setWorking:YES];
        [progress setActive:YES];
        [self layoutProgress];
    } else {
        [progress setWorking:NO];
        [progress setActive:NO];
    }
    [self setNeedsDisplay:YES];
}
- (void)noteOutcomeSettled {
    LMValueChanged(&settle,self);
}
- (void)activatePill {
    LMControlActivate(&motion,self);
    [workspace showPanelTab:[[workspace issues] count] ? PanelIssues : PanelBuild];
}
- (void)mouseDown:(NSEvent *)e { pressed=YES; [self setNeedsDisplay:YES]; }
- (void)mouseDragged:(NSEvent *)e {
    BOOL inside=NSPointInRect([self convertPoint:[e locationInWindow] fromView:nil],[self bounds]);
    if (pressed!=inside) { pressed=inside; [self setNeedsDisplay:YES]; }
}
- (void)mouseUp:(NSEvent *)e {
    BOOL fire=pressed && NSPointInRect([self convertPoint:[e locationInWindow] fromView:nil],[self bounds]);
    pressed=NO;
    [self setNeedsDisplay:YES];
    if (fire) [workspace showPanelTab:[[workspace issues] count] ? PanelIssues : PanelBuild];
}
- (void)keyDown:(NSEvent *)e {
    NSString *k=[e charactersIgnoringModifiers];
    if ([k isEqual:@" "]) { spaceDown=YES; [self setNeedsDisplay:YES]; }
    else if (([k isEqual:@"\r"] || [k isEqual:@"\003"]) && ![e isARepeat]) [self activatePill];
    else [super keyDown:e];
}
- (void)keyUp:(NSEvent *)e {
    if (spaceDown && [[e charactersIgnoringModifiers] isEqual:@" "]) {
        spaceDown=NO;
        [self setNeedsDisplay:YES];
        [workspace showPanelTab:[[workspace issues] count] ? PanelIssues : PanelBuild];
    } else [super keyUp:e];
}
- (void)drawRect:(NSRect)dirty {
    LMPalette p=LMPaletteCurrent();
    NSRect box=[self bounds];
    LMControlUpdate(&motion,self,YES,hover,pressed || spaceDown,NO);
    CGFloat press=MAX(0,motion.press.value);
    CGFloat radius=LMInterpolateRadius(LMRadiusControl,LMRadiusControlPressed,press);
    NSRect face=NSInsetRect(box,1,1);
    NSBezierPath *path=[NSBezierPath bezierPathWithRoundedRect:face xRadius:radius yRadius:radius];
    [LMRawColor(p.controlBg) setFill];
    [path fill];
    if (motion.wash.value>0.001) {
        [[LMRawColor(p.ink) colorWithAlphaComponent:motion.wash.value] setFill];
        [path fill];
    }
    [LMRawColor(p.border) setStroke];
    [path setLineWidth:LMStrokeRule];
    [path stroke];
    if ([[self window] isKeyWindow] && [[self window] firstResponder]==self) {
        NSBezierPath *ring=[NSBezierPath bezierPathWithRoundedRect:NSInsetRect(box,1,1)
            xRadius:LMRadiusControl yRadius:LMRadiusControl];
        [LMRawColor(p.accentFocus) setStroke];
        [ring setLineWidth:LMStrokeFocus];
        [ring stroke];
    }

    Phase ph=[workspace phase];
    BOOL busy=(ph==PhaseBuilding || ph==PhaseCleaning);
    NSInteger errors=[workspace errorCount], warnings=[workspace warningCount];
    CGFloat dy=busy ? 0 : LMValueOffset(&settle,self)*0.35;
    CGFloat cx=11, cy=round(NSMidY(box)-7)+dy;
    NSString *msg=LPCGet(workspace,"status") ?: @"Ready";
    BOOL hasFailed=errors>0 || ([msg rangeOfString:@"failed" options:NSCaseInsensitiveSearch].length>0) ||
        ([msg rangeOfString:@"ended on signal" options:NSCaseInsensitiveSearch].length>0);
    BOOL hasStarted=LPCGet(workspace,"started")!=nil;
    if (ph==PhaseRunning || ph==PhaseDebugging) {
        [LMRawColor(p.success) setFill];
        [[NSBezierPath bezierPathWithOvalInRect:NSMakeRect(cx+2,round(NSMidY(box)-4.5)+dy,9,9)] fill];
    } else if (busy) {
        LPCDrawIconColor(IconBuild,cx,cy,14,LMRawColor(p.accentText));
    } else if (hasFailed) {
        LPCDrawIcon(IconError,cx,cy,14,Red);
    } else if (warnings) {
        LPCDrawIcon(IconWarning,cx,cy,14,Amber);
    } else if (hasStarted) {
        LPCDrawIcon(IconCheck,cx,cy,14,Green);
    } else {
        [LMRawColor(p.outline) setFill];
        [[NSBezierPath bezierPathWithOvalInRect:NSMakeRect(cx+3,round(NSMidY(box)-4),8,8)] fill];
    }

    CGFloat edge=NSWidth(box)-12;
    if (busy && ![progress isHidden]) {
        edge=NSMinX([progress frame])-10;
    } else {
        if (warnings && !busy) {
            NSString *wt=[NSString stringWithFormat:@"%ld",(long)warnings];
            edge-=18; LMLabel(wt,edge,round(NSMidY(box)-8)+dy,18,12,YES,Amber);
            edge-=16; LPCDrawIcon(IconWarning,edge,round(NSMidY(box)-6.5)+dy,13,Amber);
            edge-=6;
        }
        if (errors && !busy) {
            NSString *et=[NSString stringWithFormat:@"%ld",(long)errors];
            edge-=18; LMLabel(et,edge,round(NSMidY(box)-8)+dy,18,12,YES,Red);
            edge-=16; LPCDrawIcon(IconError,edge,round(NSMidY(box)-6.5)+dy,13,Red);
            edge-=6;
        }
    }
    LMDrawLabel(msg,NSMakeRect(cx+21,round(NSMidY(box)-8.5)+dy,MAX(0,edge-cx-24),18),
        LMFont(12,NO),LMRawColor(p.ink));
}
@end

// Files the source editor cannot show -------------------------------------

static NSString *gormLauncher(void) {
    NSFileManager *fm=[NSFileManager defaultManager];
    NSArray *scripts=getenv("LUMEN_INSTALLED")
        ? [NSArray arrayWithObjects:
            @"/usr/lib/lumenstep/work/interface-builder/start-installed",
            @"/usr/lib/lumenstep/work/gorm/start-installed",
            @"/usr/bin/lumen-interface-builder",
            @"/usr/bin/lumen-gorm",
            nil]
        : [NSArray arrayWithObjects:
            @"/work/interface-builder/start",
            @"/work/gorm/start",
            @"/usr/lib/lumenstep/work/interface-builder/start-installed",
            @"/usr/lib/lumenstep/work/gorm/start-installed",
            @"/usr/bin/lumen-interface-builder",
            @"/usr/bin/lumen-gorm",
            nil];
    for (NSString *path in scripts)
        if ([fm isReadableFileAtPath:path]) return path;
    NSArray *binaries=[NSArray arrayWithObjects:
        @"/usr/local/lib/GNUstep/Applications/InterfaceBuilder.app/InterfaceBuilder",
        @"/usr/lib/lumenstep/local/lib/GNUstep/Applications/InterfaceBuilder.app/InterfaceBuilder",
        nil];
    for (NSString *path in binaries)
        if ([fm isExecutableFileAtPath:path]) return path;
    return nil;
}

BOOL LPCCanOpenGorm(NSString *path) {
    return [[[path pathExtension] lowercaseString] isEqual:@"gorm"] && gormLauncher()!=nil;
}

void LPCOpenExternal(NSString *path) {
    NSString *launcher=gormLauncher();
    if (![[[path pathExtension] lowercaseString] isEqual:@"gorm"] || !launcher) {
        [[NSWorkspace sharedWorkspace] openFile:path];
        return;
    }
    // Repeated Design commands must not create competing writers for one archive.
    static NSMutableDictionary *designers;
    if (!designers) designers=[NSMutableDictionary new];
    for (NSString *file in [designers allKeys])
        if (![[designers objectForKey:file] isRunning]) [designers removeObjectForKey:file];
    NSString *file=[path stringByResolvingSymlinksInPath];
    if ([designers objectForKey:file]) {
        NSString *title=[NSString stringWithFormat:@"title:%@ — Interface Builder",[file lastPathComponent]];
        if ([[NSFileManager defaultManager] isExecutableFileAtPath:@"/usr/bin/wlrctl"])
            [NSTask launchedTaskWithLaunchPath:@"/usr/bin/wlrctl" arguments:
                [NSArray arrayWithObjects:@"toplevel",@"focus",@"app_id:InterfaceBuilder",title,nil]];
        return;
    }
    NSString *launchPath=[[launcher lastPathComponent] hasPrefix:@"start"] ? @"/bin/bash" : launcher;
    NSArray *args=[launchPath isEqual:@"/bin/bash"]
        ? [NSArray arrayWithObjects:launcher,path,nil]
        : [NSArray arrayWithObject:path];
    NSTask *task=[NSTask launchedTaskWithLaunchPath:launchPath arguments:args];
    [designers setObject:task forKey:file];
}

@interface LPCPreview : NSView {
@public
    NSString *path;
    NSImage *image;

}
@end
@implementation LPCPreview
- (void)dealloc { [path release]; [image release]; [super dealloc]; }
- (BOOL)isFlipped { return YES; }
- (void)open:(id)sender { LPCOpenExternal(path); }
- (void)installButton {
    if (image || ![[NSFileManager defaultManager] fileExistsAtPath:path]) return;
    NSString *label=LPCCanOpenGorm(path) ? @"Open in Interface Builder" : @"Open in Default App";
    CGFloat bw=MAX(176,ceil([label sizeWithAttributes:[NSDictionary dictionaryWithObject:LMFont(LMTypeActionSize,YES)
        forKey:NSFontAttributeName]].width)+2*LMSpace4);
    LMBarButton *openButton=[[[LMBarButton alloc] initWithFrame:NSMakeRect(NSMidX([self bounds])-bw/2,
        NSMidY([self bounds])+76,bw,LMSizeControl)] autorelease];
    [openButton setAutoresizingMask:NSViewMinXMargin|NSViewMaxXMargin|NSViewMinYMargin|NSViewMaxYMargin];
    [openButton setPrimary:YES];
    [openButton setFont:LMFont(LMTypeActionSize,YES)];
    [openButton configure:label label:label selected:NO palette:LMPaletteCurrent()];
    [openButton setTarget:self];
    [openButton setAction:@selector(open:)];
    [self addSubview:openButton];
}
- (void)centered:(NSString *)text y:(CGFloat)y size:(CGFloat)size bold:(BOOL)bold color:(int)color {
    CGFloat width=ceil([text sizeWithAttributes:[NSDictionary dictionaryWithObject:LMFont(size,bold)
        forKey:NSFontAttributeName]].width)+4;
    LMLabel(text,NSMidX([self bounds])-width/2,y,width,size,bold,color);
}
- (void)drawRect:(NSRect)dirty {
    LMFill([self bounds],0xf7f9fc,0);
    CGFloat x=NSMidX([self bounds]), y=NSMidY([self bounds]);
    NSDictionary *info=[[NSFileManager defaultManager] fileAttributesAtPath:path traverseLink:YES];
    if (image) {
        NSSize size=[image size];
        CGFloat scale=MIN(1,MIN((NSWidth([self bounds])-80)/size.width,(NSHeight([self bounds])-230)/size.height));
        NSRect r=NSMakeRect(x-size.width*scale/2,y-40-size.height*scale/2,size.width*scale,size.height*scale);
        LMFill(NSInsetRect(r,-9,-9),0xffffff,8);
        [image drawInRect:r fromRect:NSZeroRect operation:NSCompositeSourceOver fraction:1 respectFlipped:YES hints:nil];
        y=MAX(y,NSMaxY(r)-10);
        [self centered:[NSString stringWithFormat:@"%@  ·  %.0f × %.0f",[path lastPathComponent],size.width,size.height]
            y:y+24 size:13 bold:NO color:Muted];
        return;
    }
    LPCDrawFileTile(path,x-28,y-84,56);
    [self centered:[path lastPathComponent] y:y-10 size:16 bold:YES color:Ink];
    if (info && LPCCanOpenGorm(path)) {
        [self centered:@"Drag controls onto the window in Interface Builder. Control-drag to connect an action."
            y:y+20 size:LMTypeLabelSize bold:NO color:Muted];
        [self centered:@"Save in Interface Builder, then press Ctrl+R here to run the app."
            y:y+44 size:LMTypeLabelSize bold:NO color:Muted];
    } else {
        [self centered:info ? [NSString stringWithFormat:@"%llu bytes. ProjectCenter edits this type in another app.",
            [info fileSize]] : @"This file is missing from the project folder." y:y+18 size:12 bold:NO color:Muted];
    }
}
@end

@interface LPCWorkspace (Layout)
- (void)layout;
- (BOOL)compactSidebar;
- (void)updateSidebar:(BOOL)animated;
- (void)retireFocusFromView:(NSView *)container;
- (void)applyLayout;
- (void)updateToolbarState;
- (void)refreshSymbols;
- (void)saveOpenFiles;
- (void)closeSettled:(NSString *)next;
@end

@implementation LPCWorkspace

+ (void)initialize {
    if (!workspaces) workspaces=[[NSHashTable alloc] initWithOptions:NSPointerFunctionsOpaqueMemory capacity:4];
}

+ (LPCWorkspace *)workspaceForProject:(PCProject *)value {
    while ([value isSubproject] && [value superProject]) value=[value superProject];
    for (LPCWorkspace *one in workspaces) if (one->project==value) return one;
    return nil;
}
+ (LPCWorkspace *)current { return [self workspaceForProject:[LPCManager() activeProject]]; }

+ (void)installInWindow:(PCProjectWindow *)value project:(PCProject *)item {
    NSWindow *window=LPCGet(value,"projectWindow");
    [[LMLifetime shared] openWindow:window];
    NSView *content=[window contentView];
    // The classic views stay alive because the project model drives them.
    for (NSView *view in [content subviews]) [view setHidden:YES];
    for (int i=0; i<2; i++) [LPCGet(value,i?"h_split":"v_split") setDelegate:nil];
    [window setMinSize:NSMakeSize(CompactEditorMinimum+LMLayoutNavigationMin,640)];
    NSSize size=[content frame].size;
    if (size.width<980 || size.height<600) { [window setContentSize:NSMakeSize(1280,820)]; [window center]; }
    LPCWorkspace *view=[[[self alloc] initWithFrame:[content bounds] owner:value project:item] autorelease];
    [view setAutoresizingMask:NSViewWidthSizable|NSViewHeightSizable];
    [content addSubview:view];
    [LMHeaderClass() attachTo:view title:[item projectName]];
    [view layout];
    [view performSelector:@selector(restoreFiles) withObject:nil afterDelay:0];
}

- (id)initWithFrame:(NSRect)frame owner:(PCProjectWindow *)value project:(PCProject *)item {
    if (!(self=[super initWithFrame:frame])) return nil;
    owner=value;
    project=item;
    files=[NSMutableArray new];
    issues=[NSMutableArray new];
    outBuffer=[NSMutableData new]; errorBuffer=[NSMutableData new];
    runOutput=[NSMutableData new]; runErrors=[NSMutableData new];
    status=[@"Ready" copy];
    NSUserDefaults *defaults=[NSUserDefaults standardUserDefaults];
    sidebarState.navigationWidth=[defaults doubleForKey:@"LumenNavigatorWidth"];
    sidebarState.navigationHidden=[defaults boolForKey:@"LumenNavigatorHidden"];
    panelOpen=[defaults boolForKey:@"LumenPanelOpen"];
    panelHeight=[defaults floatForKey:@"LumenPanelHeight"] ?: 210;
    [workspaces addObject:self];

    sidebarReveal=[[LMDisclosure alloc] initWithLayoutDelegate:self];
    findReveal=[[LMDisclosure alloc] initWithLayoutDelegate:self];
    panelReveal=[[LMDisclosure alloc] initWithLayoutDelegate:self];

    host=LPCGet(owner,"customView");
    [[host retain] autorelease];
    [host removeFromSuperview];
    [host setAutoresizingMask:NSViewNotSizable];
    [host setHidden:NO];
    [self addSubview:host];

    runButton=[[[LMSplitButton alloc] initWithFrame:NSZeroRect title:@"Run" target:self action:@selector(run:)] autorelease];
    [runButton setIcon:LMIconPlay];
    [runButton setPrimary:YES];
    [runButton setFont:LMFont(13,YES)];
    [runButton setMenuProvider:self];
    [self addSubview:runButton];

    stopButton=[[[LPCBarButton alloc] initWithFrame:NSZeroRect] autorelease];
    [stopButton setIcon:LMIconStop];
    [stopButton setOutlined:YES];
    [stopButton setTarget:self];
    [stopButton setAction:@selector(stop:)];
    [self addSubview:stopButton];

    designButton=[[[LMBarButton alloc] initWithFrame:NSZeroRect] autorelease];
    [designButton setOutlined:YES];
    [designButton setFont:LMFont(12.5,NO)];
    [designButton setTarget:self];
    [designButton setAction:@selector(design:)];
    [self addSubview:designButton];

    statusPill=[[[LPCStatusPill alloc] initWithWorkspace:self] autorelease];
    [self addSubview:statusPill];
    zoomLabel=[[[LPCZoomLabel alloc] initWithFrame:NSZeroRect] autorelease];
    [zoomLabel setEditable:NO]; [zoomLabel setSelectable:NO];
    [zoomLabel setBezeled:NO]; [zoomLabel setBordered:NO];
    [zoomLabel setDrawsBackground:NO]; [zoomLabel setFont:LMFont(11,NO)];
    [zoomLabel setAlignment:NSCenterTextAlignment]; [zoomLabel setHidden:YES];
    [self addSubview:zoomLabel];

    sidebarButton=[[[LMBarButton alloc] initWithFrame:NSZeroRect] autorelease];
    [sidebarButton setIcon:LMIconList];
    [sidebarButton setTarget:self];
    [sidebarButton setAction:@selector(toggleSidebar:)];
    [self addSubview:sidebarButton];

    searchButton=[[[LMBarButton alloc] initWithFrame:NSZeroRect] autorelease];
    [searchButton setIcon:LMIconSearch];
    [searchButton setTarget:self];
    [searchButton setAction:@selector(openSearch:)];
    [self addSubview:searchButton];

    panelButton=[[[LPCBarButton alloc] initWithFrame:NSZeroRect] autorelease];
    [panelButton setCustomIcon:IconPanel];
    [panelButton setTarget:self];
    [panelButton setAction:@selector(togglePanel:)];
    [self addSubview:panelButton];

    infoButton=[[[LPCBarButton alloc] initWithFrame:NSZeroRect] autorelease];
    [infoButton setIcon:LMIconInfo];
    [infoButton setTarget:self];
    [infoButton setAction:@selector(openProjectSettings:)];
    [self addSubview:infoButton];

    navigator=[[[LPCNavigator alloc] initWithFrame:NSMakeRect(0,Toolbar,Rail,400) workspace:self] autorelease];
    tabs=[[[LPCTabs alloc] initWithFrame:NSMakeRect(Rail,Toolbar,400,TabHeight) workspace:self] autorelease];

    findClip=[[[LPCClipView alloc] initWithFrame:NSMakeRect(Rail,0,700,0)] autorelease];
    findBar=[[[LPCFindBar alloc] initWithFrame:NSMakeRect(0,0,700,FindHeight) workspace:self] autorelease];
    [findClip addSubview:findBar];

    panelClip=[[[LPCClipView alloc] initWithFrame:NSMakeRect(Rail,0,900,0)] autorelease];
    panel=[[[LPCPanel alloc] initWithFrame:NSMakeRect(0,0,900,panelHeight) workspace:self] autorelease];
    [panelClip addSubview:panel];

    [self addSubview:navigator];
    [self addSubview:tabs];
    [self addSubview:findClip];
    [self addSubview:panelClip];

    sidebarDivider=[[[LMPaneDivider alloc] initWithOwner:self pane:LMNavigation] autorelease];
    [self updateSidebar:NO];
    [findReveal setHeight:0 animated:NO];
    [panelReveal setHeight:panelOpen ? panelHeight : 0 animated:NO];
    [self updateToolbarState];

    NSNotificationCenter *center=[NSNotificationCenter defaultCenter];
    [center addObserver:self selector:@selector(editorOpened:) name:PCEditorDidOpenNotification object:nil];
    [center addObserver:self selector:@selector(editorClosed:) name:PCEditorDidCloseNotification object:nil];
    [center addObserver:self selector:@selector(editorActive:) name:PCEditorDidBecomeActiveNotification object:nil];
    [center addObserver:self selector:@selector(editorChanged:) name:PCEditorDidChangeNotification object:nil];
    [center addObserver:self selector:@selector(editorSaved:) name:PCEditorDidSaveNotification object:nil];
    [center addObserver:self selector:@selector(editorChanged:) name:PCEditorDidRevertNotification object:nil];
    [center addObserver:self selector:@selector(editorRenamed:) name:PCEditorDidChangeFileNameNotification object:nil];
    [center addObserver:self selector:@selector(projectChanged:) name:PCProjectDictDidChangeNotification object:nil];
    [center addObserver:self selector:@selector(projectChanged:) name:PCProjectDictDidSaveNotification object:nil];
    [center addObserver:self selector:@selector(windowClosed:) name:NSWindowWillCloseNotification
        object:LPCGet(owner,"projectWindow")];
    [navigator reload];
    return self;
}

- (void)dealloc {
    [self detach];
    [files release]; [issues release]; [matches release]; [symbols release];
    [outBuffer release]; [errorBuffer release]; [runOutput release]; [runErrors release];
    [status release]; [symbolName release]; [started release];
    [super dealloc];
}

- (void)detach {
    if (!project) return;
    [self saveOpenFiles];
    [findReveal invalidate]; [findReveal release]; findReveal=nil;
    [panelReveal invalidate]; [panelReveal release]; panelReveal=nil;
    [sidebarReveal invalidate]; [sidebarReveal release]; sidebarReveal=nil;
    [activityProgress release]; activityProgress=nil;
    [activity finish];
    activity=nil;
    [debugTask release]; debugTask=nil;
    [activityWindow setDelegate:nil];
    [activityWindow close];
    [activityWindow autorelease];
    activityWindow=nil;
    [NSObject cancelPreviousPerformRequestsWithTarget:self];
    [[NSNotificationCenter defaultCenter] removeObserver:self];
    [workspaces removeObject:self];
    project=nil;
    owner=nil;
}
- (void)windowClosed:(NSNotification *)note {
    // AppKit can still query the closing key window for Services while the
    // manager releases its PCProjectWindow delegate. End that non-owning link
    // only after the original save/close decision has succeeded.
    NSWindow *window=[note object];
    if ([window delegate]==owner) [window setDelegate:nil];
    [self detach];
}

- (BOOL)isFlipped { return YES; }
- (BOOL)acceptsFirstMouse:(NSEvent *)event { return YES; }
- (PCProject *)project { return project; }
- (PCProject *)activeProject {
    PCProject *active=[LPCManager() activeProject];
    return [LPCWorkspace workspaceForProject:active]==self ? active : project;
}
- (NSArray *)files { return files; }
- (NSArray *)issues { return issues; }
- (NSArray *)matches { return matches; }
- (NSArray *)symbols { return symbols; }
- (Phase)phase { return phase; }
- (LPCFindBar *)findBar { return findBar; }
- (LPCPanel *)panel { return panel; }
- (LPCNavigator *)navigator { return navigator; }
- (CGFloat)panelHeight { return panelHeight; }

- (id<CodeEditor>)editor {
    PCProjectEditor *editors=[project projectEditor];
    id<CodeEditor> active=[editors activeEditor];
    // Upstream can hold on to an editor that has just been closed.
    for (id<CodeEditor> one in [editors allEditors]) if (one==active) return one;
    return nil;
}
- (NSTextView *)textView {
    return preview ? nil : (NSTextView *)[[self editor] editorView];
}
- (NSString *)activePath {
    return preview ? ((LPCPreview *)preview)->path : [[self editor] path];
}
- (NSInteger)countLevel:(int)level {
    NSInteger count=0;
    for (LPCIssue *issue in issues) if (issue->level==level) count++;
    return count;
}
- (NSInteger)errorCount { return [self countLevel:0]; }
- (NSInteger)warningCount { return [self countLevel:1]; }

// Layout -------------------------------------------------------------------

- (void)setFrameSize:(NSSize)size { [super setFrameSize:size]; [self layout]; }
- (void)resizeSubviewsWithOldSize:(NSSize)old {
    [super resizeSubviewsWithOldSize:old];
    [self layout];
}

- (NSString *)designPath {
    if (!project) return nil;
    NSString *path=[self activePath];
    if (![[[path pathExtension] lowercaseString] isEqual:@"gorm"]) {
        NSString *main=[[project projectDict] objectForKey:PCMainInterfaceFile];
        if (![main length]) return nil;
        path=[project pathForFile:main forKey:PCInterfaces];
    }
    return LPCCanOpenGorm(path) && [[NSFileManager defaultManager] fileExistsAtPath:path] ? path : nil;
}
- (void)design:(id)sender {
    if (sender!=designButton) [designButton acknowledgePress];
    NSString *path=[self designPath];
    if (path) LPCOpenExternal(path);
}
- (void)openSearch:(id)sender {
    if (sender!=searchButton) [searchButton acknowledgePress];
    [self showPanelTab:PanelSearch];
    [panel focusSearch];
}
- (void)openProjectSettings:(id)sender {
    if (sender!=infoButton) [infoButton acknowledgePress];
    [LPCManager() showProjectInspector:self];
}

- (NSMenu *)menuForSplitButton:(LMSplitButton *)split {
    if (split!=runButton) return nil;
    BOOL busy=(phase==PhaseBuilding || phase==PhaseCleaning);
    BOOL runnable=(phase!=PhaseDebugging && [project isExecutable]);
    NSMenu *menu=[[[NSMenu alloc] initWithTitle:@"Build and Run"] autorelease];
    NSMenuItem *runItem=[menu addItemWithTitle:@"Run" action:@selector(run:) keyEquivalent:@"r"];
    [runItem setTarget:self]; [runItem setEnabled:runnable && !busy];
    NSMenuItem *buildItem=[menu addItemWithTitle:@"Build" action:@selector(build:) keyEquivalent:@"b"];
    [buildItem setTarget:self]; [buildItem setEnabled:!busy];
    [menu addItem:[NSMenuItem separatorItem]];
    NSMenuItem *cleanItem=[menu addItemWithTitle:@"Clean" action:@selector(clean:) keyEquivalent:@""];
    [cleanItem setTarget:self]; [cleanItem setEnabled:!busy];
    return menu;
}

- (void)updateToolbarState {
    LMPalette p=LMPaletteCurrent();
    BOOL busy=(phase==PhaseBuilding || phase==PhaseCleaning);
    BOOL runnable=(phase!=PhaseDebugging && [project isExecutable]);
    [runButton setPrimaryEnabled:runnable && !busy];
    [runButton setMenuEnabled:!busy];
    [runButton configure:@"Save, build and run (Ctrl+R)" label:@"Run" menuLabel:@"Build and run options" palette:p];
    [stopButton setEnabled:phase!=PhaseIdle];
    [stopButton configure:@"Stop (Ctrl+.)" label:@"" selected:NO palette:p];
    [designButton configure:@"Open interface in Interface Builder (Ctrl+Shift+D)" label:@"Design" selected:NO palette:p];
    BOOL shown=[sidebarReveal destinationHeight]>0;
    [sidebarButton configure:shown ? @"Hide Sidebar" : @"Show Sidebar"
                       label:@"" selected:shown palette:p];
    [searchButton configure:@"Find in project (Ctrl+Shift+F)" label:@""
                   selected:panelOpen && [panel tab]==PanelSearch palette:p];
    [panelButton configure:@"Show or hide the lower panel (Ctrl+J)" label:@"" selected:panelOpen palette:p];
    [infoButton configure:@"Project settings (Ctrl+I)" label:@"" selected:NO palette:p];
    [statusPill setNeedsDisplay:YES];
}

- (CGFloat)clampedPanelHeightForTop:(CGFloat)top totalHeight:(CGFloat)h {
    return MAX(120,MIN(panelHeight,MAX(120,h-StatusHeight-top-120)));
}

- (void)transition:(LMTransition *)change layoutAtProgress:(CGFloat)progress {
    [self applyLayout];
}

- (void)layout {
    CGFloat h=NSHeight([self bounds]);
    BOOL any=[files count]>0;
    CGFloat top=Toolbar+(any ? TabHeight+JumpHeight : 0);
    BOOL canFind=findOpen && any && !preview;
    if (!canFind && [findReveal destinationHeight]>0) [findReveal setHeight:0 animated:NO];
    else if (canFind && ![findReveal isRunning]) [findReveal setHeight:FindHeight animated:NO];
    [self updateSidebar:NO];
    CGFloat fullPanelH=[self clampedPanelHeightForTop:top+(canFind ? FindHeight : 0) totalHeight:h];
    if (![panelReveal isRunning]) [panelReveal setHeight:panelOpen ? fullPanelH : 0 animated:NO];
    [self applyLayout];
}

- (void)applyLayout {
    CGFloat w=NSWidth([self bounds]), h=NSHeight([self bounds]);
    if (w<=0 || h<=0) return;
    BOOL rtl=LMViewIsRTL(self);
    NSRect fullBounds=[self bounds];

    CGFloat x=[sidebarReveal height];
    [navigator setHidden:x<=0];
    [navigator setFrame:LMLogicalRect(fullBounds,NSMakeRect(x-sidebarWidth,Toolbar,sidebarWidth,MAX(0,h-Toolbar)),rtl)];
    NSRect area=NSMakeRect(0,Toolbar,w,MAX(0,h-Toolbar));
    if (!x && sidebarState.navigationHidden && ![self compactSidebar])
        [sidebarDivider placeFoldedInBounds:area rtl:rtl];
    else [sidebarDivider placeAt:rtl ? w-x : x inBounds:area rtl:rtl visible:x>0];

    CGFloat top=Toolbar;
    BOOL any=[files count]>0;
    [tabs setHidden:!any];
    if (any) {
        [tabs setFrame:LMLogicalRect(fullBounds,NSMakeRect(x,top,MAX(0,w-x),TabHeight),rtl)];
        [tabs syncMarkAnimated:NO];
        top+=TabHeight+JumpHeight;
    }

    CGFloat findH=findReveal ? [findReveal height] : ((findOpen && any && !preview) ? FindHeight : 0);
    if (!any || preview) findH=0;
    [findClip setHidden:!(findOpen && any && !preview) && findH<=0];
    [findBar setHidden:[findClip isHidden]];
    [findClip setFrame:LMLogicalRect(fullBounds,NSMakeRect(x,top,MAX(0,w-x),findH),rtl)];
    [findBar setFrame:NSMakeRect(0,0,MAX(0,w-x),FindHeight)];
    [findClip setBoundsOrigin:NSMakePoint(0,findH<FindHeight ? (FindHeight-findH) : 0)];
    top+=findH;

    CGFloat bottom=h-StatusHeight;
    [zoomLabel setFrame:NSMakeRect(w-LMSizeTouchTarget-LMSpace3,bottom+5,LMSizeTouchTarget,LMTypeCaptionHeight)];
    [self editorZoomChanged];
    CGFloat fullPanelH=[self clampedPanelHeightForTop:top totalHeight:h];
    CGFloat shownPanelH=panelReveal ? MIN([panelReveal height],MAX(0,bottom-top-80)) : (panelOpen ? fullPanelH : 0);
    [panelClip setHidden:!panelOpen && shownPanelH<=0];
    [panel setHidden:[panelClip isHidden]];
    [panelClip setFrame:LMLogicalRect(fullBounds,NSMakeRect(x,bottom-shownPanelH,MAX(0,w-x),shownPanelH),rtl)];
    [panel setFrame:NSMakeRect(0,0,MAX(0,w-x),fullPanelH)];
    bottom-=shownPanelH;

    NSRect middle=LMLogicalRect(fullBounds,NSMakeRect(x,top,MAX(0,w-x),MAX(0,bottom-top)),rtl);
    [host setHidden:preview!=nil || !any];
    [host setFrame:middle];
    [preview setFrame:middle];

    // 48-unit unified LumenHeader geometry:
    // Clear leading reservation (48 + project caption) and trailing reservation (164 = 116 controls + 48 drag).
    CGFloat y=floor((Toolbar-LMSizeControl)/2.0);
    CGFloat size=LMSizeControl;
    CGFloat leadX=MAX(Rail+14,LMHeaderLeadingInset()+140);
    NSRect runRect=NSMakeRect(leadX,y,112,size);
    NSRect stopRect=NSMakeRect(NSMaxX(runRect)+LMSpace2,y,size,size);

    CGFloat trailLimit=w-LMHeaderControlsInset()-LMSizeDragMin;
    NSRect infoRect=NSMakeRect(trailLimit-size,y,size,size);
    NSRect panelRect=NSMakeRect(NSMinX(infoRect)-4-size,y,size,size);
    NSRect searchRect=NSMakeRect(NSMinX(panelRect)-4-size,y,size,size);

    [sidebarButton setFrame:LMLogicalRect(fullBounds,NSMakeRect(leadX-size-LMSpace2,y,size,size),rtl)];
    [runButton setFrame:LMLogicalRect(fullBounds,runRect,rtl)];
    [runButton layoutSegments];
    [stopButton setFrame:LMLogicalRect(fullBounds,stopRect,rtl)];
    [searchButton setFrame:LMLogicalRect(fullBounds,searchRect,rtl)];
    [panelButton setFrame:LMLogicalRect(fullBounds,panelRect,rtl)];
    [infoButton setFrame:LMLogicalRect(fullBounds,infoRect,rtl)];

    CGFloat left=NSMaxX(stopRect)+LMSpace3, right=NSMinX(searchRect)-LMSpace3;
    BOOL showDesign=[self designPath]!=nil && (right-left)>250;
    [designButton setHidden:!showDesign];
    if (showDesign) {
        CGFloat dw=ceil([@"Design" sizeWithAttributes:[NSDictionary
            dictionaryWithObject:[designButton font] forKey:NSFontAttributeName]].width)+2*LMSpace3;
        NSRect dRect=NSMakeRect(left,y,dw,size);
        [designButton setFrame:LMLogicalRect(fullBounds,dRect,rtl)];
        left+=dw+LMSpace3;
    }
    CGFloat statusW=MIN(430,MAX(0,right-left));
    NSRect statusRect=NSMakeRect(left+floor((right-left-statusW)/2.0),y,statusW,size);
    [statusPill setFrame:LMLogicalRect(fullBounds,statusRect,rtl)];

    symbolsRect=LMLogicalRect(fullBounds,NSMakeRect(w-330,Toolbar+TabHeight,318,JumpHeight),rtl);
    [self updateToolbarState];
    [self setNeedsDisplay:YES];
}

- (void)drawRect:(NSRect)dirty {
    CGFloat w=NSWidth([self bounds]), h=NSHeight([self bounds]);
    CGFloat x=[sidebarReveal height];
    LMPalette p=LMPaletteCurrent();
    [LMRawColor(p.controlBg) setFill];
    NSRectFill([self bounds]);

    if (!LMHeaderClass()) {
        [LMRawColor(p.headerBg) setFill];
        NSRectFill(NSMakeRect(0,0,w,Toolbar));
        [LMRawColor(p.border) setFill];
        NSRectFill(NSMakeRect(0,Toolbar-LMStrokeRule,w,LMStrokeRule));
        LMDrawLabel([project projectName],NSMakeRect(LMHeaderLeadingInset(),14,180,20),
            LMFont(LMTypeActionSize,YES),LMRawColor(p.ink));
    }

    if ([files count]) {
        CGFloat y=Toolbar+TabHeight;
        [LMRawColor(p.controlBg) setFill];
        NSRectFill(NSMakeRect(x,y,MAX(0,w-x),JumpHeight));
        [LMRawColor(p.border) setFill];
        NSRectFill(NSMakeRect(x,y+JumpHeight-1,MAX(0,w-x),1));
        NSString *path=[self activePath], *root=[project projectPath];
        NSString *shown=[path hasPrefix:[root stringByAppendingString:@"/"]] ?
            [path substringFromIndex:[root length]+1] : [path stringByAbbreviatingWithTildeInPath];
        NSMutableArray *parts=[NSMutableArray arrayWithObject:[project projectName]];
        [parts addObjectsFromArray:[shown pathComponents]];
        CGFloat at=x+16;
        for (NSUInteger i=0; i<[parts count]; i++) {
            NSString *part=[parts objectAtIndex:i];
            BOOL last=i+1==[parts count];
            CGFloat width=ceil([part sizeWithAttributes:[NSDictionary dictionaryWithObject:LMFont(12,NO)
                forKey:NSFontAttributeName]].width)+3;
            LMLabel(part,at,y+5,MIN(width,NSMinX(symbolsRect)-at),12,NO,last?Ink:Muted);
            at+=width+3;
            if (!last) { LPCDrawIcon(IconRight,at,y+8,11,0xaab4c2); at+=15; }
        }
        if ([symbols count] && !preview) {
            NSRect s=symbolsRect;
            NSString *label=symbolName ?: @"Jump to symbol";
            CGFloat width=MIN(290,ceil([label sizeWithAttributes:[NSDictionary dictionaryWithObject:LMFont(12,NO)
                forKey:NSFontAttributeName]].width)+3);
            LMLabel(label,NSMaxX(s)-22-width,y+5,width,12,NO,symbolName?0x4c5a70:Muted);
            LPCDrawIcon(IconDown,NSMaxX(s)-15,y+8,11,0x76849a);
        }
    } else {
        LMLabel(@"No file open",x+(w-x)/2-50,h/2-40,200,16,YES,0x55637a);
        LMLabel(@"Choose a file in the sidebar to edit it.",x+(w-x)/2-114,h/2-12,300,12,NO,Muted);
    }

    CGFloat y=h-StatusHeight;
    [LMRawColor(p.windowBg) setFill];
    NSRectFill(NSMakeRect(x,y,MAX(0,w-x),StatusHeight));
    [LMRawColor(p.border) setFill];
    NSRectFill(NSMakeRect(x,y,MAX(0,w-x),1));
    LMLabel([[project projectPath] stringByAbbreviatingWithTildeInPath],x+16,y+5,(w-x)*.45,11,NO,Muted);
    NSTextView *view=[self textView];
    if (view) {
        NSUInteger index=[view selectedRange].location;
        NSString *string=[view string];
        if (index>[string length]) index=[string length];
        NSUInteger line=[LPCGutterFor(view) lineForIndex:index];
        NSUInteger start=[string lineRangeForRange:NSMakeRange(index,0)].location;
        NSString *extension=[[[self activePath] pathExtension] lowercaseString];
        NSString *language=[extension isEqual:@"m"]||[extension isEqual:@"h"] ? @"Objective-C" :
            [extension isEqual:@"mm"] ? @"Objective-C++" : [extension isEqual:@"c"] ? @"C" :
            [extension isEqual:@"plist"] ? @"Property list" : [extension isEqual:@"md"] ? @"Markdown" :
            [[[self activePath] lastPathComponent] hasPrefix:@"GNUmakefile"] ? @"Makefile" : @"Plain text";
        NSString *text=[NSString stringWithFormat:@"%@Ln %lu, Col %lu     %lu spaces     %@",
            [view isEditable]?@"":@"Read-only     ",(unsigned long)line,(unsigned long)(index-start+1),
            (unsigned long)LPCIndentWidth(string),language];
        CGFloat width=ceil([text sizeWithAttributes:[NSDictionary dictionaryWithObject:LMFont(11,NO)
            forKey:NSFontAttributeName]].width)+4;
        CGFloat right=w-16-([zoomLabel isHidden] ? 0 : LMSizeTouchTarget);
        LMLabel(text,right-width,y+5,width,11,NO,Muted);
    }
}

- (void)showSymbols:(NSEvent *)event {
    NSMenu *menu=[[[NSMenu alloc] initWithTitle:@"Symbols"] autorelease];
    for (NSUInteger i=0; i<[symbols count]; i++) {
        LPCSymbol *symbol=[symbols objectAtIndex:i];
        if (symbol->kind==0 && i) [menu addItem:[NSMenuItem separatorItem]];
        NSMenuItem *item=(NSMenuItem *)[menu addItemWithTitle:[NSString stringWithFormat:@"%@%@",
            symbol->kind==0?@"":@"   ",symbol->name] action:@selector(chooseSymbol:) keyEquivalent:@""];
        [item setTarget:self];
        [item setRepresentedObject:symbol];
    }
    [NSMenu popUpContextMenu:menu withEvent:event forView:self];
}
- (void)chooseSymbol:(id)item { [self selectSymbol:[item representedObject]]; }

- (void)mouseDown:(NSEvent *)event {
    NSPoint p=[self convertPoint:[event locationInWindow] fromView:nil];
    if (NSPointInRect(p,symbolsRect) && [symbols count] && !preview) {
        [self showSymbols:event];
        return;
    }
    [super mouseDown:event];
}

// Files --------------------------------------------------------------------

- (NSString *)categoryForPath:(NSString *)path in:(PCProject *)item prefix:(NSString *)prefix {
    for (NSString *title in [item rootCategories]) {
        NSString *key=[item keyForCategory:title];
        NSArray *names=[[item projectDict] objectForKey:key];
        if (![names isKindOfClass:[NSArray class]] || [key isEqual:PCLibraries]) continue;
        NSString *group=[prefix stringByAppendingPathComponent:title];
        for (NSString *name in names) {
            if (![name length]) continue;
            NSString *category=[group stringByAppendingPathComponent:name];
            if ([key isEqual:PCSubprojects]) {
                PCProject *child=[item subprojectWithName:name];
                NSString *inner=child ? [self categoryForPath:path in:child prefix:category] : nil;
                if (inner) return inner;
            } else if ([[item pathForFile:name forKey:key] isEqual:path]) return category;
        }
    }
    return nil;
}
- (NSString *)categoryForPath:(NSString *)path { return [self categoryForPath:path in:project prefix:@"/"]; }

- (void)showPreview:(NSString *)path {
    [preview removeFromSuperview];
    preview=nil;
    if (path) {
        LPCPreview *view=[[[LPCPreview alloc] initWithFrame:[host frame]] autorelease];
        view->path=[path copy];
        if ([[NSImage imageFileTypes] containsObject:[[path pathExtension] lowercaseString]])
            view->image=[[NSImage alloc] initWithContentsOfFile:path];
        if (view->image && [view->image size].width<1) { [view->image release]; view->image=nil; }
        [view installButton];
        [self addSubview:view positioned:NSWindowBelow relativeTo:navigator];
        preview=view;
        if (![files containsObject:path]) [files addObject:path];
    }
    [self refreshSymbols];
    [self layout];
    [tabs syncMarkAnimated:YES];
    [tabs setNeedsDisplay:YES];
    [navigator syncActiveFile];
}

- (void)openFile:(NSString *)path category:(NSString *)category {
    if (sidebarTemporary) { sidebarTemporary=NO; [self layout]; }
    BOOL folder=NO;
    if (![[NSFileManager defaultManager] fileExistsAtPath:path isDirectory:&folder]) { [self showPreview:path]; return; }
    PCProjectEditor *editors=[project projectEditor];
    if ([editors editorForFile:path]) { [self activatePath:path]; return; }
    id<CodeEditor> opened=nil;
    if (!folder && category) {
        [[project projectBrowser] setPath:category];
        opened=[editors openEditorForCategoryPath:category windowed:NO];
    } else if (!folder) opened=[editors openEditorForFilePath:path windowed:NO];
    if (opened) { LPCInstallEditorHooks(); [self activatePath:path]; }
    else [self showPreview:path];
    [self saveOpenFiles];
}

- (void)activatePath:(NSString *)path {
    PCProjectEditor *editors=[project projectEditor];
    id<CodeEditor> editor=[editors editorForFile:path];
    if (!editor) { [self showPreview:path]; return; }
    [preview removeFromSuperview];
    preview=nil;
    [editors setActiveEditor:editor];
    [editors orderFrontEditorForFile:path];
    [self layout];
    [self refreshSymbols];
    if (findOpen) [findBar updateCount];
    [tabs syncMarkAnimated:YES];
    [tabs setNeedsDisplay:YES];
    [navigator syncActiveFile];
    [self saveOpenFiles];
}

- (void)moveFile:(NSString *)path toIndex:(NSUInteger)index {
    NSUInteger cur=[files indexOfObject:path];
    if (cur==NSNotFound || index>=[files count] || cur==index) return;
    NSString *hold=[path retain];
    [files removeObjectAtIndex:cur];
    [files insertObject:hold atIndex:index];
    [hold release];
    [tabs syncMarkAnimated:YES];
    [self saveOpenFiles];
}

- (void)closePath:(NSString *)path {
    if ([files count]==1 && [files containsObject:path]) {
        [[self window] performClose:self];
        return;
    }
    id<CodeEditor> editor=[[project projectEditor] editorForFile:path];
    if (editor) { if ([editor isEdited]) [self activatePath:path]; [editor close:self]; }
    else [self closeSettled:path];
}

// Called after an editor or preview is gone. Activates its neighbor.
- (void)closeSettled:(NSString *)path {
    NSUInteger index=[files indexOfObject:path];
    if (index==NSNotFound) return;
    BOOL wasPreview=preview && [((LPCPreview *)preview)->path isEqual:path];
    NSString *active=[[[self activePath] retain] autorelease];
    [files removeObjectAtIndex:index];
    if (wasPreview) { [preview removeFromSuperview]; preview=nil; active=nil; }
    if (active && ![active isEqual:path] && [files containsObject:active]) [self activatePath:active];
    else if ([files count]) [self activatePath:[files objectAtIndex:MIN(index,[files count]-1)]];
    else { [self layout]; [self refreshSymbols]; [tabs setNeedsDisplay:YES]; }
    [self saveOpenFiles];
}

- (BOOL)isMine:(id)editor {
    return project && [editor respondsToSelector:@selector(editorManager)] && [editor editorManager]==[project projectEditor];
}
- (void)editorOpened:(NSNotification *)note {
    if (![self isMine:[note object]]) return;
    LPCInstallEditorHooks();
    NSString *path=[[note object] path];
    if (path && ![files containsObject:path]) [files addObject:path];
    [self layout];
}
- (void)editorClosed:(NSNotification *)note {
    if (![self isMine:[note object]]) return;
    [self performSelector:@selector(closeSettled:) withObject:[[[[note object] path] copy] autorelease] afterDelay:0];
}
- (void)editorActive:(NSNotification *)note {
    if (![self isMine:[note object]]) return;
    [tabs syncMarkAnimated:YES];
    [self setNeedsDisplay:YES];
}
- (void)editorChanged:(NSNotification *)note {
    if (![self isMine:[note object]]) return;
    [tabs syncMarkAnimated:NO];
    [navigator setNeedsDisplay:YES];
    [self editorTextChanged];
}
- (void)editorSaved:(NSNotification *)note {
    if (![self isMine:[note object]]) return;
    if (phase==PhaseIdle) [self setStatus:[@"Saved " stringByAppendingString:[[[note object] path] lastPathComponent]]];
    [tabs syncMarkAnimated:NO];
    [navigator setNeedsDisplay:YES];
}
- (void)editorRenamed:(NSNotification *)note {
    NSDictionary *info=[note object];
    NSUInteger index=[files indexOfObject:[info objectForKey:@"OldFile"]];
    if (index!=NSNotFound) [files replaceObjectAtIndex:index withObject:[info objectForKey:@"NewFile"]];
    [tabs syncMarkAnimated:NO];
}
- (void)projectChanged:(NSNotification *)note { [navigator reload]; [self layout]; [self setNeedsDisplay:YES]; }

- (void)saveOpenFiles {
    if (!project) return;
    NSUserDefaults *defaults=[NSUserDefaults standardUserDefaults];
    NSMutableDictionary *all=[NSMutableDictionary dictionaryWithDictionary:[defaults dictionaryForKey:OpenFilesKey]];
    // The editors are already gone while the app quits. Keep the last known tab then.
    NSString *active=[self activePath] ?: [[all objectForKey:[project projectPath]] objectForKey:@"Active"] ?: @"";
    [all setObject:[NSDictionary dictionaryWithObjectsAndKeys:[NSArray arrayWithArray:files],@"Files",active,@"Active",nil] forKey:[project projectPath]];
    [defaults setObject:all forKey:OpenFilesKey];
}

- (void)restoreFiles {
    NSDictionary *saved=[[[NSUserDefaults standardUserDefaults] dictionaryForKey:OpenFilesKey]
        objectForKey:[project projectPath]];
    NSString *active=[saved objectForKey:@"Active"];
    NSFileManager *manager=[NSFileManager defaultManager];
    for (NSString *path in [saved objectForKey:@"Files"])
        if ([manager fileExistsAtPath:path] && [self categoryForPath:path])
            [self openFile:path category:[self categoryForPath:path]];
    if (![files count]) {
        for (NSString *key in [NSArray arrayWithObjects:PCClasses,PCOtherSources,PCHeaders,nil]) {
            NSArray *names=[[project projectDict] objectForKey:key];
            NSString *path=[names count] ? [project pathForFile:[names objectAtIndex:0] forKey:key] : nil;
            if (!path) continue;
            [self openFile:path category:[self categoryForPath:path]];
            break;
        }
    } else if ([files containsObject:active]) [self activatePath:active];
    [navigator reload];
    [self layout];
}

- (void)openPath:(NSString *)path line:(NSInteger)line column:(NSInteger)column {
    [self openFile:path category:[self categoryForPath:path]];
    NSTextView *view=[self textView];
    if (!view || line<1) return;
    NSString *string=[view string];
    NSUInteger at=0;
    for (NSInteger n=1; n<line && at<[string length]; n++) at=NSMaxRange([string lineRangeForRange:NSMakeRange(at,0)]);
    NSRange row=[string lineRangeForRange:NSMakeRange(at,0)];
    at=MIN(at+MAX(0,column-1),NSMaxRange(row)>row.location ? NSMaxRange(row)-1 : row.location);
    [view setSelectedRange:NSMakeRange(MIN(at,[string length]),0)];
    [view centerSelectionInVisibleArea:self];
    [[self window] makeFirstResponder:view];
    [self selectionChanged];
}
- (void)showIssue:(LPCIssue *)issue {
    if (issue->path) [self openPath:issue->path line:issue->line column:issue->column];
    else [self showPanelTab:PanelBuild];
}
- (void)selectSymbol:(LPCSymbol *)symbol {
    NSTextView *view=[self textView];
    if (NSMaxRange(symbol->range)>[[view string] length]) return;
    [view setSelectedRange:NSMakeRange(symbol->range.location,0)];
    [view centerSelectionInVisibleArea:self];
    [[self window] makeFirstResponder:view];
}

- (void)searchFor:(NSString *)word {
    NSMutableArray *found=[NSMutableArray array];
    NSCharacterSet *blank=[NSCharacterSet whitespaceCharacterSet];
    NSMutableArray *queue=[NSMutableArray arrayWithObject:project];
    while ([word length] && [queue count]) {
        PCProject *item=[queue objectAtIndex:0];
        [queue removeObjectAtIndex:0];
        for (NSString *title in [item rootCategories]) {
            NSString *key=[item keyForCategory:title];
            NSArray *names=[[item projectDict] objectForKey:key];
            if (![names isKindOfClass:[NSArray class]] || [key isEqual:PCLibraries]) continue;
            for (NSString *name in names) {
                if (![name length]) continue;
                if ([key isEqual:PCSubprojects]) {
                    PCProject *child=[item subprojectWithName:name];
                    if (child) [queue addObject:child];
                    continue;
                }
                NSString *path=[item pathForFile:name forKey:key];
                id<CodeEditor> open=[[project projectEditor] editorForFile:path];
                NSString *text=open ? [(NSTextView *)[open editorView] string] : nil;
                BOOL folder=NO;
                if (!text && [[NSFileManager defaultManager] fileExistsAtPath:path isDirectory:&folder] && !folder &&
                    [[PCFileManager defaultManager] isTextFile:path])
                    text=[NSString stringWithContentsOfFile:path encoding:NSUTF8StringEncoding error:NULL];
                NSInteger number=0;
                for (NSString *line in [text componentsSeparatedByString:@"\n"]) {
                    number++;
                    NSRange hit=[line rangeOfString:word options:NSCaseInsensitiveSearch];
                    if (!hit.length || [found count]>=500) continue;
                    LPCIssue *match=[[LPCIssue new] autorelease];
                    match->path=[path copy];
                    match->message=[[line stringByTrimmingCharactersInSet:blank] copy];
                    match->line=number;
                    match->column=hit.location+1;
                    match->level=3;
                    [found addObject:match];
                }
            }
        }
    }
    [matches release];
    matches=[found copy];
    if ([word length]) [self setStatus:[NSString stringWithFormat:@"%lu match%@ for “%@”",
        (unsigned long)[found count],[found count]==1?@"":@"es",word]];
    [panel refresh];
}

- (void)refreshSymbols {
    NSTextView *view=[self textView];
    NSString *extension=[[[self activePath] pathExtension] lowercaseString];
    [symbols release];
    symbols=view && [@" m mm h c cc cpp hh " rangeOfString:[NSString stringWithFormat:@" %@ ",extension]].length ?
        [[LPCSymbol symbolsInString:[view string]] copy] : nil;
    [self selectionChanged];
    [navigator reload];
}
- (void)editorTextChanged {
    [NSObject cancelPreviousPerformRequestsWithTarget:self selector:@selector(refreshSymbols) object:nil];
    [self performSelector:@selector(refreshSymbols) withObject:nil afterDelay:.5];
    [tabs setNeedsDisplay:YES];
}
- (void)selectionChanged {
    NSUInteger at=[[self textView] selectedRange].location;
    NSString *name=nil;
    for (LPCSymbol *symbol in symbols) if (symbol->range.location<=at && symbol->kind!=3) name=symbol->name;
    [symbolName release];
    symbolName=[name copy];
    CGFloat w=NSWidth([self bounds]);
    [self setNeedsDisplayInRect:NSMakeRect(0,Toolbar+TabHeight,w,JumpHeight)];
    [self setNeedsDisplayInRect:NSMakeRect(0,NSHeight([self bounds])-StatusHeight,w,StatusHeight)];
}

// Panels -------------------------------------------------------------------

- (void)retireFocusFromView:(NSView *)container {
    NSResponder *focus=[[self window] firstResponder];
    if (![focus isKindOfClass:[NSView class]]) return;
    if ([focus isKindOfClass:[NSText class]] && [(NSText *)focus isFieldEditor] &&
        [[(NSText *)focus delegate] isKindOfClass:[NSView class]]) focus=[(NSText *)focus delegate];
    if ([(NSView *)focus isDescendantOf:container]) {
        if ([self textView]) [[self window] makeFirstResponder:[self textView]];
        else [[self window] makeFirstResponder:self];
    }
}

- (void)setHostedView:(NSView *)view { [(NSBox *)host setContentView:view]; [self layout]; }
- (void)editorZoomChanged {
    CGFloat zoom=[LPCGutterFor([self textView]) zoom];
    BOOL shown=zoom>0 && lround(zoom*100)!=100;
    [zoomLabel setHidden:!shown];
    if (shown) {
        [zoomLabel setStringValue:LMZoomLabel(zoom)];
        [zoomLabel setTextColor:LPCTextColor(Muted)];
    }
    [self setNeedsDisplayInRect:NSMakeRect(0,NSHeight([self bounds])-StatusHeight,NSWidth([self bounds]),StatusHeight)];
}
- (void)setStatus:(NSString *)text {
    [status autorelease];
    status=[[text stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]] copy];
    [statusPill setNeedsDisplay:YES];
    [self setNeedsDisplayInRect:NSMakeRect(0,0,NSWidth([self bounds]),Toolbar)];
}
- (void)rememberPanel {
    [[NSUserDefaults standardUserDefaults] setBool:panelOpen forKey:@"LumenPanelOpen"];
    [[NSUserDefaults standardUserDefaults] setFloat:panelHeight forKey:@"LumenPanelHeight"];
}
- (void)showPanelTab:(PanelTab)value {
    BOOL wasOpen=panelOpen;
    panelOpen=YES;
    [panel showTab:value animated:wasOpen];
    [panel refresh];
    CGFloat top=Toolbar+([files count] ? TabHeight+JumpHeight : 0)+(findOpen ? FindHeight : 0);
    [panelReveal setHeight:[self clampedPanelHeightForTop:top totalHeight:NSHeight([self bounds])] animated:YES];
    [self applyLayout];
    [self rememberPanel];
}
- (void)setPanelHeight:(CGFloat)height {
    panelHeight=MAX(120,MIN(height,NSHeight([self bounds])-320));
    if (panelOpen) {
        CGFloat top=Toolbar+([files count] ? TabHeight+JumpHeight : 0)+(findOpen ? FindHeight : 0);
        [panelReveal setHeight:[self clampedPanelHeightForTop:top totalHeight:NSHeight([self bounds])] animated:NO];
    }
    [self applyLayout];
    [self rememberPanel];
}
- (void)togglePanel:(id)sender {
    if (sender!=panelButton) [panelButton acknowledgePress];
    panelOpen=!panelOpen;
    if (!panelOpen) [self retireFocusFromView:panelClip];
    [panel refresh];
    CGFloat top=Toolbar+([files count] ? TabHeight+JumpHeight : 0)+(findOpen ? FindHeight : 0);
    [panelReveal setHeight:panelOpen ? [self clampedPanelHeightForTop:top totalHeight:NSHeight([self bounds])] : 0 animated:YES];
    [self applyLayout];
    [self rememberPanel];
}
- (BOOL)compactSidebar {
    LMColumnOptions options={.hasNavigation=YES,.detailMin=EditorMinimum};
    return LMSinglePage([self bounds],options,YES);
}
- (void)updateSidebar:(BOOL)animated {
    NSRect b=[self bounds];
    BOOL compact=[self compactSidebar];
    if (!compact) sidebarTemporary=NO;
    LMColumnOptions options={.hasNavigation=YES,.page=LMDetail,.navigationWidth=Rail,
                             .detailMin=compact ? CompactEditorMinimum : EditorMinimum,.rtl=LMViewIsRTL(self)};
    LMPanePreferences prefs=sidebarState;
    if (compact) prefs.navigationHidden=!sidebarTemporary;
    LMLayout layout=LMAdaptiveColumns(b,options,prefs,NO);
    CGFloat width=NSWidth(layout.navigation);
    if (width>0) sidebarWidth=width;
    else {
        if (!sidebarWidth) sidebarWidth=Rail;
        if (![navigator isHidden]) [self retireFocusFromView:navigator];
    }
    [sidebarReveal setHeight:width animated:animated];
}

- (void)rememberSidebar {
    NSUserDefaults *defaults=[NSUserDefaults standardUserDefaults];
    [defaults setDouble:sidebarState.navigationWidth forKey:@"LumenNavigatorWidth"];
    [defaults setBool:sidebarState.navigationHidden forKey:@"LumenNavigatorHidden"];
}
- (void)resizePane:(LMPane)pane by:(CGFloat)delta finished:(BOOL)finished {
    if (!sidebarDragging) {
        sidebarDragging=YES;
        sidebarStart=sidebarState;
        sidebarStartWidth=[sidebarReveal height];
    }
    CGFloat detail=[self compactSidebar] ? CompactEditorMinimum : EditorMinimum;
    CGFloat maximum=MIN(LMLayoutNavigationMax,NSWidth([self bounds])-detail);
    sidebarState=LMResizePane(sidebarStart,pane,sidebarStartWidth,delta,LMLayoutNavigationMin,maximum);
    if ([self compactSidebar]) {
        // A temporary navigator never changes the desktop preference.
        sidebarTemporary=!delta || !sidebarState.navigationHidden;
        sidebarState.navigationHidden=sidebarStart.navigationHidden;
    }
    if (finished) { sidebarDragging=NO; [self rememberSidebar]; }
    [self layout];
}
- (void)toggleSidebar:(id)sender {
    if ([self compactSidebar]) sidebarTemporary=!sidebarTemporary;
    else {
        sidebarState.navigationHidden=!sidebarState.navigationHidden;
        [self rememberSidebar];
    }
    [self updateSidebar:YES];
    [self applyLayout];
}
- (void)resetSidebar:(id)sender {
    sidebarState=(LMPanePreferences){0};
    sidebarTemporary=NO;
    [self rememberSidebar];
    [self layout];
}
- (void)focusSidebar {
    if (![sidebarReveal destinationHeight]) [self toggleSidebar:nil];
    [navigator setHidden:NO];
    [navigator focusFilter];
}
- (void)showFind:(id)sender {
    if (![self textView]) return;
    findOpen=YES;
    [findReveal setHeight:FindHeight animated:YES];
    [self applyLayout];
    [findBar focus];
}
- (void)hideFind:(id)sender {
    findOpen=NO;
    [self retireFocusFromView:findClip];
    [findReveal setHeight:0 animated:YES];
    [self applyLayout];
    if ([self textView]) [[self window] makeFirstResponder:[self textView]];
}

// Build and run ------------------------------------------------------------

// The shell's Activities bridge is optional. Keep a modeless window with the
// same operation and controls while the classic project controller owns it.
- (void)beginActivity:(NSString *)verb {
    NSString *name=[NSString stringWithFormat:@"%@ %@",verb,[project projectName]];
    LMActivity *next=[LMActivity begin:name owner:self show:@selector(restoreProject:) stop:@selector(stopActivity:)];
    [activity finish];
    activity=next;
    if (activityWindow) [self showActivityIfBusy];
}
- (void)restoreProject:(id)sender {
    if (!project || ([sender isKindOfClass:[LMActivity class]] && sender!=activity)) return;
    if (!activityWindow && !sender) return;
    NSWindow *window=[self window];
    [[LMLifetime shared] openWindow:window];
    if (activityWindow) {
        [activityWindow setDelegate:nil];
        [activityWindow close];
        [activityWindow autorelease];
        activityWindow=nil;
    }
    [window makeKeyAndOrderFront:nil];
}
- (BOOL)windowShouldClose:(id)window {
    if (window!=activityWindow) return YES;
    if (LPCCancelReview(window)) return NO;
    // Never hide the last control path. Return to the running project.
    [self restoreProject:nil];
    return NO;
}
- (BOOL)showActivityIfBusy {
    if (!activity) return NO;
    if ([[project projectEditor] hasModifiedFiles] || [project isProjectChanged]) {
        [self setStatus:@"Save your changes before closing while work is running."];
        return YES;
    }
    if (!activityWindow) {
        activityWindow=[[NSWindow alloc] initWithContentRect:NSMakeRect(0,0,LMSizeSheet+2*LMSpace4,LMSizeHeader*5)
            styleMask:NSTitledWindowMask|NSClosableWindowMask|NSMiniaturizableWindowMask
            backing:NSBackingStoreBuffered defer:NO];
        [activityWindow setReleasedWhenClosed:NO];
        [activityWindow setDelegate:self];
        [activityWindow center];
        [[LMLifetime shared] openWindow:activityWindow];
    }
    [activityWindow setTitle:[NSString stringWithFormat:@"Activity — %@",[project projectName]]];
    LMForm *body=[[[LMForm alloc] initWithFrame:[[activityWindow contentView] bounds]
        title:[activity label] action:@"Open Project" resultExample:@"" delegate:self] autorelease];
    NSButton *stop=[body addAction:@"Stop" target:activity selector:@selector(stop:)];
    [stop setEnabled:[activity canStop]];
    NSView *root=[[[NSView alloc] initWithFrame:[body frame]] autorelease];
    [root addSubview:body];
    if (phase==PhaseBuilding || phase==PhaseCleaning) {
        [activityProgress release];
        activityProgress=[[LMProgress alloc] initWithFrame:NSMakeRect(LMLayoutPageInset,
            LMLayoutPageInset+LMSpace2,
            NSWidth([root bounds])-2*LMLayoutPageInset,LMSizeProgressHeight)];
        [activityProgress setAutoresizingMask:NSViewWidthSizable|NSViewMaxYMargin];
        [activityProgress setWavy:YES];
        NSUInteger total=phase==PhaseBuilding ? (NSUInteger)MAX(0,compileTotal) : 0;
        NSUInteger done=total ? (NSUInteger)MIN(MAX(0,compiled),compileTotal-1) : 0;
        [activityProgress setCompleted:done total:total label:[activity label]];
        [activityProgress setWorking:YES];
        [activityProgress setActive:YES];
        [root addSubview:activityProgress];
    }
    [activityWindow setContentView:root];
    [activityWindow makeKeyAndOrderFront:nil];
    [[self window] orderOut:nil];
    [[LMLifetime shared] retireWindow:[self window]];
    return YES;
}
- (void)submitForm:(LMForm *)form { [activity showActivity:self]; }
- (void)completeActivity {
    [activity finish];
    activity=nil;
    if (activityWindow) {
        // A worker callback may still be using the project. Close on the
        // next turn, unless reopening the project or starting new work wins.
        [self performSelector:@selector(closeFinishedProject) withObject:nil afterDelay:0];
    }
    LPCActivityEnded();
}
- (void)closeFinishedProject {
    if (!activityWindow || activity || !project) return;
    if ([[self window] isVisible] || [[self window] isMiniaturized] ||
        [[project projectEditor] hasModifiedFiles] || [project isProjectChanged]) {
        [self restoreProject:nil];
        return;
    }
    [[self window] performClose:self];
    if (project) [self restoreProject:nil];
}

- (BOOL)prepare {
    if (![[project projectEditor] saveAllFiles]) return NO;
    if ([project isProjectChanged]) [project save];
    return YES;
}
- (void)build:(id)sender {
    if (sender && sender!=[runButton primaryButton]) [runButton acknowledgePress];
    if (phase!=PhaseIdle || ![self prepare]) return;
    if (sender) runAfterBuild=NO;
    [[project projectBuilder] componentView];
    [[project projectBuilder] startBuild:self];
}
- (void)clean:(id)sender {
    if (phase!=PhaseIdle || ![self prepare]) return;
    runAfterBuild=NO;
    [[project projectBuilder] componentView];
    [[project projectBuilder] startClean:self];
}
- (void)launch {
    [[project projectLauncher] componentView];
    [[project projectLauncher] run:self];
    if (phase==PhaseIdle) [self completeActivity];
}
- (void)run:(id)sender {
    if (sender && sender!=[runButton primaryButton]) [runButton acknowledgePress];
    if ((phase!=PhaseIdle && phase!=PhaseRunning) || ![project isExecutable]) return;
    if (phase==PhaseRunning) { runAfterStop=YES; [self stop:nil]; return; }
    runAfterBuild=YES;
    [self build:nil];
}
- (void)stop:(id)sender {
    if (sender && sender!=stopButton) [stopButton acknowledgePress];
    if (sender) runAfterStop=NO;
    [activity stop:self];
}
- (void)stopActivity:(LMActivity *)job {
    if (activity!=job) return;
    BOOL requested=NO;
    if (phase==PhaseBuilding || phase==PhaseCleaning) {
        runAfterBuild=NO;
        requested=[[project projectBuilder] stopMake:self];
    } else {
        NSTask *task=phase==PhaseDebugging ? debugTask : LPCGet([project projectLauncher],"launchTask");
        @try {
            if ([task isRunning]) { [task terminate]; requested=YES; }
        } @catch (NSException *exception) { requested=NO; }
    }
    if (!requested && activity==job) {
        [job stopFailed];
        LPCStopFailed();
        [self restoreProject:nil];
        [self setStatus:@"The task did not stop. Check its output and try Stop again."];
    }
}

// ProjectCenter 0.7's debugger plug-in owns its own NSTask. A breakpoint
// leaves that task live. Merely opening a debugger panel starts no activity.
- (void)debug:(id)sender {
    if (phase!=PhaseIdle && phase!=PhaseDebugging) return;
    PCProjectLauncher *launcher=[project projectLauncher];
    [launcher componentView];
    [launcher debug:sender];
    id debugger=LPCGet(launcher,"debugger");
    NSWindow *window=[debugger debuggerWindow];
    if ([window isVisible]) [[LMLifetime shared] openWindow:window];
    NSTask *task=LPCGet(LPCGet(debugger,"debuggerWrapper"),"task");
    if (debugTask || ![task isRunning]) return;
    debugTask=[task retain];
    [[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(debugEnded:)
        name:NSTaskDidTerminateNotification object:task];
    phase=PhaseDebugging;
    [self beginActivity:@"Debugging"];
    [self setStatus:[activity label]];
}
- (void)debugEnded:(NSNotification *)note {
    if ([note object]!=debugTask) return;
    [[NSNotificationCenter defaultCenter] removeObserver:self name:NSTaskDidTerminateNotification object:debugTask];
    [debugTask release]; debugTask=nil;
    phase=PhaseIdle;
    [self setStatus:@"Debugging ended"];
    [self completeActivity];
}

- (NSInteger)sourceCountIn:(PCProject *)item {
    NSInteger count=0;
    for (NSString *key in [NSArray arrayWithObjects:PCClasses,PCOtherSources,nil])
        for (NSString *file in [[item projectDict] objectForKey:key]) if ([file length] && ![file hasSuffix:@".h"]) count++;
    for (PCProject *child in [item loadedSubprojects]) count+=[self sourceCountIn:child];
    return count;
}
- (void)syncBuildProgress {
    BOOL busy=(phase==PhaseBuilding || phase==PhaseCleaning);
    NSString *verb=(phase==PhaseCleaning) ? @"Cleaning" : @"Building";
    NSUInteger total=(phase==PhaseBuilding && compileTotal>0) ? (NSUInteger)compileTotal : 0;
    NSUInteger done=total ? (NSUInteger)MIN(MAX(0,compiled),(NSInteger)total-1) : 0;
    [statusPill syncProgressCompleted:done total:total label:verb active:busy];
    if (activityProgress) {
        if (busy) {
            [activityProgress setCompleted:done total:total label:[activity label] ?: verb];
            [activityProgress setWorking:YES];
            [activityProgress setActive:YES];
        } else {
            [activityProgress setWorking:NO];
            [activityProgress setActive:NO];
        }
    }
}

- (void)buildStartedCleaning:(BOOL)cleaning {
    phase=cleaning ? PhaseCleaning : PhaseBuilding;
    [self beginActivity:cleaning ? @"Cleaning" : @"Building"];
    failed=NO;
    compiled=0;
    NSInteger sources=cleaning ? 0 : [self sourceCountIn:project];
    compileTotal=sources>0 ? sources+1 : 0;
    [issues removeAllObjects];
    [outBuffer setLength:0];
    [errorBuffer setLength:0];
    [started release];
    started=[NSDate new];
    [self setStatus:cleaning ? @"Cleaning…" : @"Building…"];
    [self syncBuildProgress];
    [self updateToolbarState];
    [panel refresh];
    [self setNeedsDisplay:YES];
}

- (void)buildData:(NSData *)data error:(BOOL)error {
    PCProjectBuilder *builder=[project projectBuilder];
    NSMutableData *buffer=error ? errorBuffer : outBuffer;
    [buffer appendData:data];
    while (1) {
        const char *bytes=[buffer bytes], *end=[buffer length] ? memchr(bytes,'\n',[buffer length]) : NULL;
        if (!end) break;
        NSMutableData *part=[NSMutableData dataWithBytes:bytes length:end-bytes+1];
        [buffer replaceBytesInRange:NSMakeRange(0,end-bytes+1) withBytes:NULL length:0];
        NSString *line=LPCTakeString(part);
        NSTextView *log=LPCGet(builder,"logOutput");
        if (!error) {
            if ([line rangeOfString:@" -c"].length && [[line stringByTrimmingCharactersInSet:
                [NSCharacterSet whitespaceCharacterSet]] rangeOfString:@"gcc"].location==0) compiled++;
            [builder logBuildString:line newLine:NO];
            continue;
        }
        // Upstream keeps the count that its final message reports.
        if ([builder isBuilding]) [builder logErrorString:line];
        NSString *directory=LPCGet(builder,"currentBuildPath") ?: [project projectPath];
        LPCIssue *issue=[LPCIssue issueFromCompilerLine:line directory:[[directory copy] autorelease]];
        if (issue) {
            BOOL known=NO;
            for (LPCIssue *old in issues)
                if (old->line==issue->line && old->level==issue->level && [old->message isEqual:issue->message] &&
                    (old->path==issue->path || [old->path isEqual:issue->path])) known=YES;
            if (!known) [issues addObject:issue];
        }
        int color=!issue ? 0x6a778b : issue->level==0 ? Red : issue->level==1 ? Amber : 0x6a778b;
        NSDictionary *style=[NSDictionary dictionaryWithObjectsAndKeys:[log font],NSFontAttributeName,
            LPCTextColor(color),NSForegroundColorAttributeName,nil];
        [[log textStorage] appendAttributedString:[[[NSAttributedString alloc] initWithString:line attributes:style] autorelease]];
        [log scrollRangeToVisible:NSMakeRange([[log string] length],0)];
    }
    if (error) { [panel refresh]; [navigator setNeedsDisplay:YES]; }
    [self syncBuildProgress];
    [self setNeedsDisplayInRect:NSMakeRect(0,0,NSWidth([self bounds]),Toolbar)];
}

- (void)buildFinished:(NSString *)message {
    BOOL cleaned=phase==PhaseCleaning, good=[message hasSuffix:@"succeeded"], launch=good && runAfterBuild;
    BOOL stopped=[message hasSuffix:@"terminated"];
    NSTimeInterval time=-[started timeIntervalSinceNow];
    phase=PhaseIdle;
    runAfterBuild=NO;
    failed=!good && !stopped;
    [self syncBuildProgress];
    [statusPill noteOutcomeSettled];
    NSInteger errors=[self errorCount];
    if (cleaned) [self setStatus:good ? @"Removed build products" : @"Clean failed"];
    else if (good) [self setStatus:[NSString stringWithFormat:@"Build succeeded in %.1f s",time]];
    else if (stopped) [self setStatus:@"Build stopped"];
    else [self setStatus:errors ? [NSString stringWithFormat:@"Build failed with %ld error%@",(long)errors,errors==1?@"":@"s"]
        : @"Build failed"];
    if (failed) [self showPanelTab:errors ? PanelIssues : PanelBuild];
    [self updateToolbarState];
    [panel refresh];
    [navigator reload];
    [self setNeedsDisplay:YES];
    [[self textView] setNeedsDisplay:YES];
    [LPCGutterFor([self textView]) setNeedsDisplay:YES];
    if (launch) [self performSelector:@selector(launch) withObject:nil afterDelay:0];
    else [self completeActivity];
}

- (void)appendOutput:(NSString *)text color:(int)color {
    NSTextView *view=LPCGet([project projectLauncher],"stdOut");
    NSDictionary *style=[NSDictionary dictionaryWithObjectsAndKeys:[view font],NSFontAttributeName,
        LPCTextColor(color),NSForegroundColorAttributeName,nil];
    [[view textStorage] appendAttributedString:[[[NSAttributedString alloc] initWithString:text attributes:style] autorelease]];
    [view scrollRangeToVisible:NSMakeRange([[view string] length],0)];
}
- (void)runStarted {
    phase=PhaseRunning;
    [self beginActivity:@"Running"];
    [runOutput setLength:0];
    [runErrors setLength:0];
    [self setStatus:[NSString stringWithFormat:@"%@ is running",[project projectName]]];
    [self updateToolbarState];
    [self showPanelTab:PanelOutput];
}
- (void)runData:(NSData *)data error:(BOOL)error {
    NSMutableData *buffer=error ? runErrors : runOutput;
    [buffer appendData:data];
    [self appendOutput:LPCTakeString(buffer) color:error ? 0x9a5b1c : 0x3a475b];
}
- (void)runFinishedWithStatus:(int)code signalled:(BOOL)signalled {
    phase=PhaseIdle;
    NSString *name=[project projectName];
    NSString *text=signalled ? (code==15 ? [name stringByAppendingString:@" stopped"] :
        [NSString stringWithFormat:@"%@ ended on signal %d",name,code]) :
        [NSString stringWithFormat:@"%@ finished with exit code %d",name,code];
    failed=signalled ? code!=15 : code!=0;
    [self appendOutput:[NSString stringWithFormat:@"%@.\n",text] color:failed ? Red : Muted];
    [self setStatus:text];
    [statusPill noteOutcomeSettled];
    [self updateToolbarState];
    [self completeActivity];
    if (runAfterStop) { runAfterStop=NO; [self performSelector:@selector(run:) withObject:self afterDelay:0]; }
}

- (void)appearanceChanged {
    for (NSString *path in files) {
        id editor=[[project projectEditor] editorForFile:path];
        NSTextView *view=editor ? LPCGet(editor,"_intEditorView") : nil;
        if (!view) continue;
        LPCRecolorText([view textStorage]);
        LPCStyleEditor(view);
    }
    [tabs applyColors];
    [findBar applyColors];
    [panel applyColors];
    [navigator applyColors];
    [self updateToolbarState];
    [self setNeedsDisplay:YES];
}
@end
