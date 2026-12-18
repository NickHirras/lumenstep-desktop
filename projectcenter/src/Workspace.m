// SPDX-License-Identifier: GPL-2.0-or-later
#import "Core.h"

static const CGFloat Rail=248, Toolbar=59, TabHeight=36, JumpHeight=28, FindHeight=42, StatusHeight=26;
enum { ToolRun, ToolStop, ToolBuild, ToolStatus, ToolSearch, ToolPanel, ToolInfo, ToolSymbols };

static NSHashTable *workspaces;    // weak, emptied by -detach
static NSString *const OpenFilesKey=@"LumenOpenFiles";

// Files the source editor cannot show -------------------------------------

static NSString *gormLauncher(void) {
    return getenv("LUMEN_INSTALLED") ? @"/usr/lib/lumenstep/work/gorm/start-installed" : @"/work/gorm/start";
}

BOOL LPCCanOpenGorm(NSString *path) {
    return [[[path pathExtension] lowercaseString] isEqual:@"gorm"] &&
        [[NSFileManager defaultManager] isReadableFileAtPath:gormLauncher()];
}

void LPCOpenExternal(NSString *path) {
    if (!LPCCanOpenGorm(path)) { [[NSWorkspace sharedWorkspace] openFile:path]; return; }
    // Repeated Design commands must not create competing writers for one archive.
    static NSMutableDictionary *designers;
    if (!designers) designers=[NSMutableDictionary new];
    for (NSString *file in [designers allKeys])
        if (![[designers objectForKey:file] isRunning]) [designers removeObjectForKey:file];
    NSString *file=[path stringByResolvingSymlinksInPath];
    if ([designers objectForKey:file]) {
        NSString *title=[NSString stringWithFormat:@"title:%@ — Gorm",[file lastPathComponent]];
        if ([[NSFileManager defaultManager] isExecutableFileAtPath:@"/usr/bin/wlrctl"])
            [NSTask launchedTaskWithLaunchPath:@"/usr/bin/wlrctl" arguments:
                [NSArray arrayWithObjects:@"toplevel",@"focus",@"app_id:Gorm",title,nil]];
        return;
    }
    NSTask *task=[NSTask launchedTaskWithLaunchPath:@"/bin/bash"
        arguments:[NSArray arrayWithObjects:gormLauncher(),path,nil]];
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
    NSButton *openButton=[[[NSButton alloc] initWithFrame:NSMakeRect(NSMidX([self bounds])-88,
        NSMidY([self bounds])+76,176,LMSizeControl)] autorelease];
    [openButton setAutoresizingMask:NSViewMinXMargin|NSViewMaxXMargin|NSViewMinYMargin|NSViewMaxYMargin];
    [openButton setTitle:LPCCanOpenGorm(path) ? @"Open in Gorm" : @"Open in Default App"];
    [openButton setFont:LMFont(LMTypeActionSize,YES)];
    [openButton setTarget:self]; [openButton setAction:@selector(open:)];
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
        [self centered:@"Drag controls onto the window in Gorm. Control-drag to connect an action."
            y:y+20 size:LMTypeLabelSize bold:NO color:Muted];
        [self centered:@"Save in Gorm, then press Ctrl+R here to run the app."
            y:y+44 size:LMTypeLabelSize bold:NO color:Muted];
    } else {
        [self centered:info ? [NSString stringWithFormat:@"%llu bytes. ProjectCenter edits this type in another app.",
            [info fileSize]] : @"This file is missing from the project folder." y:y+18 size:12 bold:NO color:Muted];
    }
}
@end

@interface LPCWorkspace (Layout)
- (void)layout;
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
    [window setMinSize:NSMakeSize(980,640)];
    NSSize size=[content frame].size;
    if (size.width<980 || size.height<600) { [window setContentSize:NSMakeSize(1280,820)]; [window center]; }
    LPCWorkspace *view=[[[self alloc] initWithFrame:[content bounds] owner:value project:item] autorelease];
    [view setAutoresizingMask:NSViewWidthSizable|NSViewHeightSizable];
    [content addSubview:view];
    [LMHeaderClass() attachTo:view title:[item projectName] menuX:Rail-26];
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
    status=@"Ready";
    pressedTool=-1;
    NSUserDefaults *defaults=[NSUserDefaults standardUserDefaults];
    panelOpen=[defaults boolForKey:@"LumenPanelOpen"];
    panelHeight=[defaults floatForKey:@"LumenPanelHeight"] ?: 210;
    [workspaces addObject:self];

    host=LPCGet(owner,"customView");
    [[host retain] autorelease];
    [host removeFromSuperview];
    [host setAutoresizingMask:NSViewNotSizable];
    [host setHidden:NO];
    [self addSubview:host];
    designButton=[[[NSButton alloc] initWithFrame:NSZeroRect] autorelease];
    [designButton setTitle:@"Design"];
    [designButton setFont:LMFont(LMTypeLabelSize,NO)];
    [designButton setToolTip:@"Open interface in Gorm (Ctrl+Shift+D)"];
    [designButton setTarget:self];
    [designButton setAction:@selector(design:)];
    [self addSubview:designButton];
    navigator=[[[LPCNavigator alloc] initWithFrame:NSMakeRect(0,Toolbar,Rail,400) workspace:self] autorelease];
    tabs=[[[LPCTabs alloc] initWithFrame:NSMakeRect(Rail,Toolbar,400,TabHeight) workspace:self] autorelease];
    findBar=[[[LPCFindBar alloc] initWithFrame:NSMakeRect(Rail,0,700,FindHeight) workspace:self] autorelease];
    panel=[[[LPCPanel alloc] initWithFrame:NSMakeRect(Rail,0,900,panelHeight) workspace:self] autorelease];
    [self addSubview:navigator]; [self addSubview:tabs]; [self addSubview:findBar]; [self addSubview:panel];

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
    NSString *path=[self designPath];
    if (path) LPCOpenExternal(path);
}

- (void)layout {
    CGFloat w=NSWidth([self bounds]), h=NSHeight([self bounds]), x=sidebarHidden?0:Rail;
    [navigator setHidden:sidebarHidden];
    [navigator setFrame:NSMakeRect(0,Toolbar,Rail,h-Toolbar)];
    CGFloat top=Toolbar;
    BOOL any=[files count]>0;
    [tabs setHidden:!any];
    if (any) { [tabs setFrame:NSMakeRect(x,top,w-x,TabHeight)]; top+=TabHeight+JumpHeight; }
    BOOL find=findOpen && any && !preview;
    [findBar setHidden:!find];
    if (find) { [findBar setFrame:NSMakeRect(x,top,w-x,FindHeight)]; top+=FindHeight; }
    CGFloat bottom=h-StatusHeight, height=MAX(120,MIN(panelHeight,bottom-top-120));
    [panel setHidden:!panelOpen];
    if (panelOpen) { [panel setFrame:NSMakeRect(x,bottom-height,w-x,height)]; bottom-=height; }
    NSRect middle=NSMakeRect(x,top,w-x,MAX(0,bottom-top));
    [host setHidden:preview!=nil || !any];
    [host setFrame:middle];
    [preview setFrame:middle];

    CGFloat y=13, size=34;
    toolRects[ToolRun]=NSMakeRect(Rail+14,y,86,size);
    toolRects[ToolStop]=NSMakeRect(Rail+108,y,size,size);
    toolRects[ToolBuild]=NSMakeRect(Rail+146,y,size,size);
    toolRects[ToolInfo]=NSMakeRect(w-14-size,y,size,size);
    toolRects[ToolPanel]=NSMakeRect(w-14-2*size-4,y,size,size);
    toolRects[ToolSearch]=NSMakeRect(w-14-3*size-8,y,size,size);
    CGFloat left=NSMaxX(toolRects[ToolBuild])+LMSpace4, right=NSMinX(toolRects[ToolSearch])-LMSpace4;
    BOOL design=[self designPath] && right-left>LMLayoutListMin;
    [designButton setHidden:!design];
    if (design) {
        CGFloat width=ceil([[designButton cell] cellSize].width)+2*LMSpace3;
        [designButton setFrame:NSMakeRect(left,y,width,size)];
        left+=width+LMSpace4;
    }
    CGFloat width=MIN(460,right-left);
    toolRects[ToolStatus]=NSMakeRect(left+(right-left-width)/2,y,width,size);
    toolRects[ToolSymbols]=NSMakeRect(w-330,Toolbar+TabHeight,318,JumpHeight);
    [self removeAllToolTips];
    static NSString *const tips[]={@"Save, build and run",@"Stop",@"Build",@"Show issues",@"Find in project",
        @"Show or hide the lower panel",@"Project settings"};
    for (int i=0; i<ToolSymbols; i++) [self addToolTipRect:toolRects[i] owner:tips[i] userData:NULL];
    [self setNeedsDisplay:YES];
}

- (void)drawTool:(int)tool icon:(IconName)icon enabled:(BOOL)enabled on:(BOOL)on {
    NSRect r=toolRects[tool];
    if (on || pressedTool==tool) LMFill(r,Selected,8);
    LPCDrawIcon(icon,NSMidX(r)-8.5,NSMidY(r)-8.5,17,enabled ? (on?SelectedText:0x46566e) : 0xbcc5d2);
}

- (void)drawRect:(NSRect)dirty {
    CGFloat w=NSWidth([self bounds]), h=NSHeight([self bounds]), x=sidebarHidden?0:Rail;
    LMFill([self bounds],0xffffff,0);
    LMFill(NSMakeRect(0,0,Rail,Toolbar),sidebarHidden?Bar:Side,0);
    LMFill(NSMakeRect(Rail,0,w-Rail,Toolbar),Bar,0);
    LMFill(NSMakeRect(x,Toolbar-1,w-x,1),Border,0);
    if (!sidebarHidden) LMFill(NSMakeRect(Rail-1,0,1,Toolbar),Border,0);

    BOOL busy=phase==PhaseBuilding || phase==PhaseCleaning, runnable=phase!=PhaseDebugging && [project isExecutable];
    NSRect r=toolRects[ToolRun];
    LMFill(r,!runnable||busy?0xdfe5ee:pressedTool==ToolRun?0x0e5ca8:Blue,8);
    int ink=!runnable||busy?0x97a3b4:0xffffff;
    LPCDrawIcon(IconPlay,NSMinX(r)+16,NSMinY(r)+10,14,ink);
    LMLabel(@"Run",NSMinX(r)+37,NSMinY(r)+8,46,13,YES,ink);
    [self drawTool:ToolStop icon:IconStop enabled:phase!=PhaseIdle on:NO];
    [self drawTool:ToolBuild icon:IconBuild enabled:!busy on:NO];
    [self drawTool:ToolSearch icon:IconSearch enabled:YES on:panelOpen && [panel tab]==PanelSearch];
    [self drawTool:ToolPanel icon:IconPanel enabled:YES on:panelOpen];
    [self drawTool:ToolInfo icon:IconInfo enabled:YES on:NO];

    r=toolRects[ToolStatus];
    LMFill(r,0xe1e7ef,9);
    LMFill(NSInsetRect(r,1,1),0xffffff,8);
    NSInteger errors=[self errorCount], warnings=[self warningCount];
    CGFloat cx=NSMinX(r)+12, cy=NSMinY(r)+10;
    if (phase==PhaseRunning) LMFill(NSMakeRect(cx+2,cy+2,10,10),Green,5);
    else if (busy) LPCDrawIcon(IconBuild,cx,cy,14,Blue);
    else if (failed) LPCDrawIcon(IconError,cx,cy,14,Red);
    else if (warnings) LPCDrawIcon(IconWarning,cx,cy,14,Amber);
    else if (started) LPCDrawIcon(IconCheck,cx,cy,14,Green);
    else LMFill(NSMakeRect(cx+3,cy+3,8,8),0xaab6c6,4);
    CGFloat edge=NSMaxX(r)-12;
    if (warnings && !busy) {
        NSString *text=[NSString stringWithFormat:@"%ld",(long)warnings];
        edge-=18; LMLabel(text,edge,NSMinY(r)+9,18,12,YES,Amber); edge-=17; LPCDrawIcon(IconWarning,edge,cy+1,13,Amber); edge-=8;
    }
    if (errors && !busy) {
        NSString *text=[NSString stringWithFormat:@"%ld",(long)errors];
        edge-=18; LMLabel(text,edge,NSMinY(r)+9,18,12,YES,Red); edge-=17; LPCDrawIcon(IconError,edge,cy+1,13,Red); edge-=8;
    }
    LMLabel(status,cx+23,NSMinY(r)+9,edge-cx-27,12,NO,Ink);
    if (busy) {
        CGFloat ratio=compileTotal ? MIN(1,(compiled+.3)/(compileTotal+1)) : .1;
        LMFill(NSMakeRect(NSMinX(r)+10,NSMaxY(r)-4,NSWidth(r)-20,2),0xe3e9f1,1);
        LMFill(NSMakeRect(NSMinX(r)+10,NSMaxY(r)-4,(NSWidth(r)-20)*ratio,2),Blue,1);
    }

    if ([files count]) {
        CGFloat y=Toolbar+TabHeight;
        LMFill(NSMakeRect(x,y,w-x,JumpHeight),0xffffff,0);
        LMFill(NSMakeRect(x,y+JumpHeight-1,w-x,1),0xedf1f6,0);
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
            LMLabel(part,at,y+5,MIN(width,NSMinX(toolRects[ToolSymbols])-at),12,NO,last?Ink:Muted);
            at+=width+3;
            if (!last) { LPCDrawIcon(IconRight,at,y+8,11,0xaab4c2); at+=15; }
        }
        if ([symbols count] && !preview) {
            NSRect s=toolRects[ToolSymbols];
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
    LMFill(NSMakeRect(x,y,w-x,StatusHeight),Bar,0);
    LMFill(NSMakeRect(x,y,w-x,1),Border,0);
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
        LMLabel(text,w-16-width,y+5,width,11,NO,Muted);
    }
}

- (BOOL)ownsHeaderPoint:(NSPoint)p {
    for (int i=0; i<ToolSymbols; i++) if (NSPointInRect(p,toolRects[i])) return YES;
    return NO;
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
    pressedTool=-1;
    for (int i=0; i<ToolSymbols; i++) if (NSPointInRect(p,toolRects[i])) pressedTool=i;
    if (NSPointInRect(p,toolRects[ToolSymbols]) && [symbols count] && !preview) { [self showSymbols:event]; return; }
    [self setNeedsDisplay:YES];
}
- (void)mouseUp:(NSEvent *)event {
    NSInteger tool=pressedTool;
    pressedTool=-1;
    [self setNeedsDisplay:YES];
    if (tool<0 || !NSPointInRect([self convertPoint:[event locationInWindow] fromView:nil],toolRects[tool])) return;
    switch (tool) {
        case ToolRun: if (phase==PhaseIdle || phase==PhaseRunning) [self run:self]; break;
        case ToolStop: [self stop:self]; break;
        case ToolBuild: if (phase!=PhaseBuilding) [self build:self]; break;
        case ToolStatus: [self showPanelTab:[issues count] ? PanelIssues : PanelBuild]; break;
        case ToolSearch: [self showPanelTab:PanelSearch]; [panel focusSearch]; break;
        case ToolPanel: [self togglePanel:self]; break;
        case ToolInfo: [LPCManager() showProjectInspector:self]; break;
    }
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
    [tabs setNeedsDisplay:YES];
}

- (void)openFile:(NSString *)path category:(NSString *)category {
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
    [tabs setNeedsDisplay:YES];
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
    [tabs setNeedsDisplay:YES];
    [self setNeedsDisplay:YES];
}
- (void)editorChanged:(NSNotification *)note {
    if (![self isMine:[note object]]) return;
    [tabs setNeedsDisplay:YES];
    [navigator setNeedsDisplay:YES];
    [self editorTextChanged];
}
- (void)editorSaved:(NSNotification *)note {
    if (![self isMine:[note object]]) return;
    if (phase==PhaseIdle) [self setStatus:[@"Saved " stringByAppendingString:[[[note object] path] lastPathComponent]]];
    [tabs setNeedsDisplay:YES];
    [navigator setNeedsDisplay:YES];
}
- (void)editorRenamed:(NSNotification *)note {
    NSDictionary *info=[note object];
    NSUInteger index=[files indexOfObject:[info objectForKey:@"OldFile"]];
    if (index!=NSNotFound) [files replaceObjectAtIndex:index withObject:[info objectForKey:@"NewFile"]];
    [tabs setNeedsDisplay:YES];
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

- (void)setHostedView:(NSView *)view { [(NSBox *)host setContentView:view]; [self layout]; }
- (void)setStatus:(NSString *)text {
    [status autorelease];
    status=[[text stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]] copy];
    [self setNeedsDisplayInRect:NSMakeRect(0,0,NSWidth([self bounds]),Toolbar)];
}
- (void)rememberPanel {
    [[NSUserDefaults standardUserDefaults] setBool:panelOpen forKey:@"LumenPanelOpen"];
    [[NSUserDefaults standardUserDefaults] setFloat:panelHeight forKey:@"LumenPanelHeight"];
}
- (void)showPanelTab:(PanelTab)value {
    panelOpen=YES;
    [panel showTab:value];
    [panel refresh];
    [self layout];
    [self rememberPanel];
}
- (void)setPanelHeight:(CGFloat)height {
    panelHeight=MAX(120,MIN(height,NSHeight([self bounds])-320));
    [self layout];
    [self rememberPanel];
}
- (void)togglePanel:(id)sender { panelOpen=!panelOpen; [panel refresh]; [self layout]; [self rememberPanel]; }
- (void)toggleSidebar:(id)sender { sidebarHidden=!sidebarHidden; [self layout]; }
- (void)showFind:(id)sender {
    if (![self textView]) return;
    findOpen=YES;
    [self layout];
    [findBar focus];
}
- (void)hideFind:(id)sender {
    findOpen=NO;
    [self layout];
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
    if ((phase!=PhaseIdle && phase!=PhaseRunning) || ![project isExecutable]) return;
    if (phase==PhaseRunning) { runAfterStop=YES; [self stop:nil]; return; }
    runAfterBuild=YES;
    [self build:nil];
}
- (void)stop:(id)sender {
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
- (void)buildStartedCleaning:(BOOL)cleaning {
    phase=cleaning ? PhaseCleaning : PhaseBuilding;
    [self beginActivity:cleaning ? @"Cleaning" : @"Building"];
    failed=NO;
    compiled=0;
    compileTotal=cleaning ? 0 : [self sourceCountIn:project];
    [issues removeAllObjects];
    [outBuffer setLength:0];
    [errorBuffer setLength:0];
    [started release];
    started=[NSDate new];
    [self setStatus:cleaning ? @"Cleaning…" : @"Building…"];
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
    [self setNeedsDisplayInRect:NSMakeRect(0,0,NSWidth([self bounds]),Toolbar)];
}

- (void)buildFinished:(NSString *)message {
    BOOL cleaned=phase==PhaseCleaning, good=[message hasSuffix:@"succeeded"], launch=good && runAfterBuild;
    BOOL stopped=[message hasSuffix:@"terminated"];
    NSTimeInterval time=-[started timeIntervalSinceNow];
    phase=PhaseIdle;
    runAfterBuild=NO;
    failed=!good && !stopped;
    NSInteger errors=[self errorCount];
    if (cleaned) [self setStatus:good ? @"Removed build products" : @"Clean failed"];
    else if (good) [self setStatus:[NSString stringWithFormat:@"Build succeeded in %.1f s",time]];
    else if (stopped) [self setStatus:@"Build stopped"];
    else [self setStatus:errors ? [NSString stringWithFormat:@"Build failed with %ld error%@",(long)errors,errors==1?@"":@"s"]
        : @"Build failed"];
    if (failed) [self showPanelTab:errors ? PanelIssues : PanelBuild];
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
    [panel applyColors];
    [navigator applyColors];
    [self setNeedsDisplay:YES];
}
@end
