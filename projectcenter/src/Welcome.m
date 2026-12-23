// SPDX-License-Identifier: GPL-2.0-or-later
#import "Core.h"
#import <LumenStep/LumenChoice.h>

static const CGFloat Split=LMLayoutDetailMin;
static NSWindow *welcome, *creator;

NSWindow *LPCPanelWindow(NSView *view, NSString *title) {
    NSWindow *window=[[NSWindow alloc] initWithContentRect:[view frame] styleMask:NSTitledWindowMask|
        NSClosableWindowMask|NSMiniaturizableWindowMask backing:NSBackingStoreBuffered defer:NO];
    [window setTitle:title];
    [window setReleasedWhenClosed:NO];
    [window setContentView:view];
    [window setDelegate:(id)view];
    [window center];
    return window;
}

@interface LPCStartButton : NSButton {
@public
    NSString *detail;
    IconName icon;
    BOOL primary, hover;
    LMControlMotion motion;
    NSTrackingRectTag tracking;
}
@end
@implementation LPCStartButton
- (BOOL)isFlipped { return YES; }
- (BOOL)acceptsFirstMouse:(NSEvent *)event { return YES; }
- (NSString *)accessibilityLabel { return [self title]; }
- (NSString *)accessibilityHelp { return detail; }
- (void)dealloc {
    if (tracking) [self removeTrackingRect:tracking];
    [detail release];
    [super dealloc];
}
- (void)refreshTracking {
    if (tracking) { [self removeTrackingRect:tracking]; tracking=0; }
    if ([self window] && !NSIsEmptyRect([self bounds]))
        tracking=[self addTrackingRect:[self bounds] owner:self userData:NULL assumeInside:NO];
}
- (void)setFrame:(NSRect)frame { [super setFrame:frame]; if (tracking) [self refreshTracking]; }
- (void)resetCursorRects { [super resetCursorRects]; [self refreshTracking]; hover=NO; }
- (void)mouseEntered:(NSEvent *)event { hover=YES; [self setNeedsDisplay:YES]; }
- (void)mouseExited:(NSEvent *)event { hover=NO; [self setNeedsDisplay:YES]; }
- (void)drawRect:(NSRect)dirty {
    LMPalette p=LMPaletteCurrent();
    BOOL down=[[self cell] isHighlighted], focus=[[self window] isKeyWindow] && [[self window] firstResponder]==self;
    LMControlUpdate(&motion,self,[self isEnabled],hover,down,primary);
    CGFloat press=MAX(0,motion.press.value);
    CGFloat radius=LMInterpolateRadius(LMRadiusControl,LMRadiusControlPressed,press);
    NSRect r=[self bounds];
    NSBezierPath *face=[NSBezierPath bezierPathWithRoundedRect:r xRadius:radius yRadius:radius];
    if (primary) {
        [LMRawColor(p.accentFill) setFill];
        [face fill];
        if (motion.wash.value>0.001) {
            [[[NSColor blackColor] colorWithAlphaComponent:motion.wash.value] setFill];
            [face fill];
        }
    } else if (motion.wash.value>0.001) {
        [[LMRawColor(p.ink) colorWithAlphaComponent:motion.wash.value] setFill];
        [face fill];
    }
    if (focus) {
        [LMRawColor(primary ? p.onAccent : p.accentText) setStroke];
        NSBezierPath *ring=[NSBezierPath bezierPathWithRoundedRect:NSInsetRect(r,LMStrokeFocusGap,LMStrokeFocusGap)
            xRadius:LMRadiusSelection yRadius:LMRadiusSelection];
        [ring setLineWidth:LMStrokeFocus]; [ring stroke];
    }
    CGFloat x=LMSpace3, textX=x+LMSizeIcon+LMSpace3;
    CGFloat iconScale=1.0-(LMReducedMotion() ? 0.0 : LMSpringCompression*press);
    CGFloat side=LMSizeIcon*iconScale;
    LPCDrawIconColor(icon,x+(LMSizeIcon-side)/2.0,NSMidY(r)-side/2.0,side,
        LMRawColor(primary ? p.onAccent : p.accentText));
    CGFloat width=NSWidth(r)-textX-LMSpace3, y=NSMidY(r)-(LMTypeActionHeight+LMTypeCaptionHeight)/2;
    LMDrawLabel([self title],NSMakeRect(textX,y,width,LMTypeActionHeight+2),
        LMFont(LMTypeActionSize,YES),LMRawColor(primary ? p.onAccent : p.ink));
    LMDrawLabel(detail,NSMakeRect(textX,y+LMTypeActionHeight,width,LMTypeCaptionHeight+2),
        LMFont(LMTypeCaptionSize,NO),LMRawColor(primary ? p.onAccent : p.mutedStrong));
}
@end

@implementation LPCWelcome

+ (BOOL)openProjectAt:(NSString *)path {
    PCProject *project=[LPCManager() openProjectAt:path makeActive:YES];
    if (project) [self hide];
    return project!=nil;
}

+ (void)openSampleFrom:(NSString *)source {
    NSFileManager *files=[NSFileManager defaultManager];
    NSString *folder=[NSHomeDirectory() stringByAppendingPathComponent:@"Documents/Projects"];
    NSString *path=[folder stringByAppendingPathComponent:[source lastPathComponent]];
    if (![files fileExistsAtPath:path]) {
        [files createDirectoryAtPath:folder withIntermediateDirectories:YES attributes:nil error:NULL];
        if (![files copyPath:source toPath:path handler:nil]) {
            NSRunAlertPanel(@"Open Sample",@"The sample could not be copied to %@.",@"OK",nil,nil,folder);
            return;
        }
    }
    [self openProjectAt:path];
}

+ (void)openSample {
    [self openSampleFrom:[[[NSBundle bundleForClass:self] resourcePath] stringByAppendingPathComponent:@"Samples/Tidewatch"]];
}

+ (void)show {
    if (!welcome) {
        LPCWelcome *view=[[[LPCWelcome alloc] initWithFrame:NSMakeRect(0,0,840,500)] autorelease];
        welcome=LPCPanelWindow(view,@"Welcome — ProjectCenter");
        [LMHeaderClass() attachTo:view title:@"ProjectCenter"];
    }
    [(LPCWelcome *)[welcome delegate] reload];
    [[LMLifetime shared] openWindow:welcome];
    [welcome makeKeyAndOrderFront:nil];
}
+ (void)hide { if (welcome) { [welcome orderOut:nil]; [[LMLifetime shared] retireWindow:welcome]; } }

- (LPCStartButton *)button:(NSString *)title detail:(NSString *)detail icon:(IconName)icon
                    frame:(NSRect)frame action:(SEL)action {
    LPCStartButton *button=[[[LPCStartButton alloc] initWithFrame:frame] autorelease];
    [button setTitle:title];
    button->detail=[detail copy];
    button->icon=icon;
    [button setToolTip:detail];
    [button setTarget:self];
    [button setAction:action];
    [self addSubview:button];
    return button;
}
- (id)initWithFrame:(NSRect)frame {
    if (!(self=[super initWithFrame:frame])) return nil;
    hasGorm=LPCCanOpenGorm(@"MainMenu.gorm");
    CGFloat x=LMLayoutPageInset, width=Split-2*x;
    actions=[NSMutableArray new];
    if (hasGorm) {
        LPCStartButton *visual=[self button:@"New visual app…" detail:@"Design a working window in Interface Builder"
            icon:IconPlus frame:NSMakeRect(x,136,width,56) action:@selector(newVisual:)];
        visual->primary=YES;
        [actions addObject:visual];
    }
    [actions addObject:[self button:@"New project…" detail:@"Choose a form, reader, tool or library"
        icon:IconBuild frame:NSMakeRect(x,200,width,56) action:@selector(newProject:)]];
    [actions addObject:[self button:@"Open project…" detail:@"Choose an existing project folder"
        icon:IconFolder frame:NSMakeRect(x,260,width,56) action:@selector(openProject:)]];
    [actions addObject:[self button:@"Tidewatch" detail:@"Build and run a tide chart"
        icon:IconPlay frame:NSMakeRect(x,364,width,56) action:@selector(openSample:)]];
    if (hasGorm) [actions addObject:[self button:@"Fieldnotes" detail:@"Edit a data entry form in Interface Builder"
        icon:IconNote frame:NSMakeRect(x,424,width,56) action:@selector(openFieldnotes:)]];
    return self;
}
- (BOOL)isFlipped { return YES; }
- (void)dealloc { [actions release]; [recents release]; [super dealloc]; }
- (void)newVisual:(id)sender { [LPCNewProject showVisual]; }
- (void)newProject:(id)sender { [LPCNewProject show]; }
- (void)openProject:(id)sender {
    [LPCManager() openProject];
    if ([[LPCManager() loadedProjects] count]) [LPCWelcome hide];
}
- (void)openSample:(id)sender { [LPCWelcome openSample]; }
- (void)openFieldnotes:(id)sender {
    NSFileManager *fm=[NSFileManager defaultManager];
    NSArray *candidates=getenv("LUMEN_INSTALLED")
        ? [NSArray arrayWithObjects:
            @"/usr/lib/lumenstep/work/interface-builder/sample/Fieldnotes",
            @"/usr/lib/lumenstep/work/gorm/sample/Fieldnotes",
            nil]
        : [NSArray arrayWithObjects:
            @"/work/interface-builder/sample/Fieldnotes",
            @"/work/gorm/sample/Fieldnotes",
            nil];
    for (NSString *path in candidates)
        if ([fm fileExistsAtPath:path]) { [LPCWelcome openSampleFrom:path]; return; }
    [LPCWelcome openSampleFrom:[candidates lastObject]];
}
- (void)openRecent:(NSButton *)sender { [LPCWelcome openProjectAt:[recents objectAtIndex:[sender tag]]]; }
- (void)reload {
    NSRange previousRecents=NSMakeRange([actions count]-[recents count],[recents count]);
    for (NSButton *button in [actions subarrayWithRange:previousRecents]) [button removeFromSuperview];
    [actions removeObjectsInRange:previousRecents];
    NSMutableArray *found=[NSMutableArray array];
    for (NSURL *url in [[NSDocumentController sharedDocumentController] recentDocumentURLs]) {
        NSString *path=[url path];
        if ([[path pathExtension] isEqual:@"pcproj"]) path=[path stringByDeletingLastPathComponent];
        if (![[NSFileManager defaultManager] fileExistsAtPath:path] || [found containsObject:path]) continue;
        NSUInteger i=[found count];
        NSButton *button=[self button:[path lastPathComponent]
            detail:[[path stringByDeletingLastPathComponent] stringByAbbreviatingWithTildeInPath] icon:IconFolder
            frame:NSMakeRect(Split+LMSpace3,104+i*56,NSWidth([self bounds])-Split-2*LMSpace3,56)
            action:@selector(openRecent:)];
        [button setTag:i];
        [actions addObject:button];
        [found addObject:path];
        if ([found count]==7) break;
    }
    [recents release];
    recents=[found copy];
    NSButton *previous=[actions lastObject];
    for (NSButton *button in actions) { [previous setNextKeyView:button]; previous=button; }
    [[self window] setInitialFirstResponder:[actions firstObject]];
    [self setNeedsDisplay:YES];
}
- (void)drawRect:(NSRect)dirty {
    LMPalette p=LMPaletteCurrent();
    CGFloat w=NSWidth([self bounds]), h=NSHeight([self bounds]), inset=LMLayoutPageInset;
    CGFloat top=LMHeaderClass() ? LMSizeHeader : 0;
    [LMRawColor(p.dark ? LMPaletteDarkCanvas : LMPaletteLightCanvas) set]; NSRectFill([self bounds]);
    [LMRawColor(p.sidebarBg) set]; NSRectFill(NSMakeRect(Split,top,w-Split,h-top));
    [LMRawColor(p.border) set]; NSRectFill(NSMakeRect(Split-LMStrokeRule,top,LMStrokeRule,h-top));
    LMLabel(@"ProjectCenter",inset,76,Split-2*inset,LMTypeTitleSize,YES,p.ink);
    LMLabel(@"Sample projects",inset,332,Split-2*inset,LMTypeLabelSize,YES,p.mutedStrong);
    CGFloat x=Split+inset, width=w-x-inset;
    LMLabel(@"Recent projects",x,76,width,LMTypeHeadingSize,YES,p.ink);
    if ([recents count]) return;
    LMLabel(@"Projects you open will appear here.",x,112,width,LMTypeLabelSize,NO,p.mutedStrong);
    if (!hasGorm) return;
    LMLabel(@"Your first visual app",x,202,width,LMTypeHeadingSize,YES,p.ink);
    NSString *steps[]={@"Create a visual app and give it a name.",
        @"Drag controls from the library in Interface Builder.", @"Save, then return here and press Ctrl+R."};
    for (int i=0; i<3; i++) {
        CGFloat y=248+i*48;
        LMLabel([NSString stringWithFormat:@"%d",i+1],x,y,LMSizeIcon,LMTypeActionSize,YES,p.accentText);
        LMLabel(steps[i],x+inset,y,width-inset,LMTypeLabelSize,NO,p.ink);
    }
}
@end

// New project --------------------------------------------------------------

static NSString *const types[]={@"LumenKit Application", @"Visual Application", @"Reader Application", @"Widget Application",
    @"Application",
    @"Tool", @"Library", @"Framework", @"Bundle"};
static NSString *const titles[]={@"LumenKit form", @"Visual app with Interface Builder", @"Collection with reader", @"Desktop widget",
    @"GNUstep application",
    @"Command-line tool", @"Library", @"Framework", @"Bundle"};
static NSString *const details[]={@"Build a reading time calculator with two fields and a shared form.",
    @"Design a window in Interface Builder. The Greet button already calls AppController.",
    @"Browse a field guide with a list and a reader that adapt to the window.",
    @"Write widget.json and source.py. Build checks the layout, Run previews it.",
    @"Start from the standard GNUstep application template.",
    @"Run a program in the terminal.", @"Share code through public headers.",
    @"Package a library with its resources.", @"Add a plug-in to an application."};

void LPCDrawCard(NSRect r, BOOL selected) {
    LMPalette p=LMPaletteCurrent();
    CGFloat edge=selected ? 2 : 1;
    [LMRawColor(selected ? p.accentFill : p.border) setFill];
    [[NSBezierPath bezierPathWithRoundedRect:r xRadius:10 yRadius:10] fill];
    [LMRawColor(selected ? p.accentSoft : p.controlBg) setFill];
    [[NSBezierPath bezierPathWithRoundedRect:NSInsetRect(r,edge,edge) xRadius:9 yRadius:9] fill];
}

// The starters share the project manifest. Only their controllers and
// startup paths differ. Never interpret a binary Gorm archive as source text.
static BOOL writeStarter(NSString *path, NSString *name, NSString *templateName) {
    NSFileManager *files=[NSFileManager defaultManager];
    NSString *root=[[[NSBundle bundleForClass:[LPCNewProject class]] resourcePath]
        stringByAppendingPathComponent:@"Templates"];
    NSString *source=[root stringByAppendingPathComponent:@"Application"];
    NSString *variant=[root stringByAppendingPathComponent:templateName];
    if (![files createDirectoryAtPath:path withIntermediateDirectories:NO attributes:nil error:NULL]) return NO;
    for (NSString *item in [files subpathsAtPath:source]) {
        NSString *from=[source stringByAppendingPathComponent:item];
        if ([item hasPrefix:@"AppController."] || ([templateName isEqual:@"Visual"] && [item isEqual:@"main.m"]) ||
            ([templateName isEqual:@"Widget"] && [item isEqual:@"GNUmakefile.postamble"]))
            from=[variant stringByAppendingPathComponent:item];
        NSString *to=[path stringByAppendingPathComponent:
            [item stringByReplacingOccurrencesOfString:@"PROJECTNAME" withString:name]];
        BOOL directory=NO;
        if (![files fileExistsAtPath:from isDirectory:&directory]) return NO;
        if (directory) {
            if (![files createDirectoryAtPath:to withIntermediateDirectories:YES attributes:nil error:NULL]) return NO;
            continue;
        }
        NSString *text=[NSString stringWithContentsOfFile:from encoding:NSUTF8StringEncoding error:NULL];
        text=[text stringByReplacingOccurrencesOfString:@"PROJECTNAME" withString:name];
        text=[text stringByReplacingOccurrencesOfString:@"CREATIONDATE" withString:[[NSCalendarDate date] description]];
        if (![text writeToFile:to atomically:YES encoding:NSUTF8StringEncoding error:NULL]) return NO;
    }
    BOOL widget=[templateName isEqual:@"Widget"];
    if (!widget && ![templateName isEqual:@"Visual"]) return YES;
    NSString *pc=[path stringByAppendingPathComponent:[name stringByAppendingString:@".pcproj/PC.project"]];
    NSString *info=[path stringByAppendingPathComponent:[name stringByAppendingString:@"Info.plist"]];
    NSMutableDictionary *manifest=[NSMutableDictionary dictionaryWithContentsOfFile:pc];
    NSString *resources=[path stringByAppendingPathComponent:@"Resources"];
    if (widget) {
        NSArray *supporting=[[manifest objectForKey:PCSupportingFiles] arrayByAddingObject:@"widget_check.py"];
        [manifest setObject:supporting forKey:PCSupportingFiles];
        [manifest setObject:[NSArray arrayWithObjects:@"widget.json",@"source.py",nil] forKey:PCOtherResources];
        return [manifest writeToFile:pc atomically:YES] &&
            [files copyItemAtPath:[variant stringByAppendingPathComponent:@"Resources"] toPath:resources error:NULL] &&
            [files copyItemAtPath:[variant stringByAppendingPathComponent:@"widget_check.py"]
                toPath:[path stringByAppendingPathComponent:@"widget_check.py"] error:NULL];
    }
    NSMutableDictionary *plist=[NSMutableDictionary dictionaryWithContentsOfFile:info];
    [manifest setObject:@"GORM" forKey:@"APP_TYPE"];
    [manifest setObject:@"MainMenu.gorm" forKey:PCMainInterfaceFile];
    [manifest setObject:[NSArray arrayWithObject:@"MainMenu.gorm"] forKey:PCInterfaces];
    [plist setObject:@"MainMenu.gorm" forKey:@"NSMainNibFile"];
    return [manifest writeToFile:pc atomically:YES] && [plist writeToFile:info atomically:YES] &&
        [files copyItemAtPath:[variant stringByAppendingPathComponent:@"Resources"] toPath:resources error:NULL] &&
        LPCWriteInterface([resources stringByAppendingPathComponent:@"MainMenu.gorm"], name);
}

static BOOL validProjectName(NSString *value) {
    NSCharacterSet *allowed=[NSCharacterSet characterSetWithCharactersInString:
        @"ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789_-"];
    return [value length] && [value rangeOfCharacterFromSet:[allowed invertedSet]].length==0 &&
        isalpha([value characterAtIndex:0]);
}
static BOOL validFolder(NSString *folder) {
    return [folder isAbsolutePath] && ![folder rangeOfCharacterFromSet:
        [NSCharacterSet whitespaceAndNewlineCharacterSet]].length;
}

@implementation LPCNewProject

+ (void)showType:(NSInteger)type {
    if (!creator) {
        LPCNewProject *view=[[[LPCNewProject alloc] initWithFrame:NSMakeRect(0,0,LMLayoutSettingsWidth,520)] autorelease];
        creator=LPCPanelWindow(view,@"New Project — ProjectCenter");
        [LMHeaderClass() attachTo:view title:@"New Project"];
    }
    LPCNewProject *view=(id)[creator delegate];
    [view->kind selectItemAtIndex:type];
    [view updateTemplate:view->kind];
    [[LMLifetime shared] openWindow:creator];
    [creator makeKeyAndOrderFront:nil];
    [view focusName];
}
+ (void)show { [self showType:0]; }
+ (void)showVisual { [self showType:1]; }
+ (PCProject *)createNamed:(NSString *)name inFolder:(NSString *)folder type:(NSString *)type error:(NSString **)error {
    NSFileManager *files=[NSFileManager defaultManager];
    folder=[folder stringByExpandingTildeInPath];
    NSString *path=[folder stringByAppendingPathComponent:name], *problem=nil;
    if (!validProjectName(name)) problem=@"Choose a valid project name.";
    else if (!validFolder(folder)) problem=@"Choose a valid folder.";
    else if ([files fileExistsAtPath:path]) problem=@"This folder already has an item with that name.";
    if (problem) { if (error) *error=problem; return nil; }
    if (![files createDirectoryAtPath:folder withIntermediateDirectories:YES attributes:nil error:NULL]) {
        if (error) *error=@"The project folder could not be created.";
        return nil;
    }
    PCProjectManager *manager=LPCManager();
    PCProject *project=nil;
    NSString *starter=[type isEqual:types[0]] ? @"Application" : [type isEqual:types[1]] ? @"Visual" :
        [type isEqual:types[2]] ? @"Reader" : [type isEqual:types[3]] ? @"Widget" : nil;
    if (starter) {
        if (!writeStarter(path,name,starter)) {
            if (error) *error=@"Couldn’t write the template. Check the folder and try a new name.";
            return nil;
        }
        project=[manager openProjectAt:path makeActive:YES];
        // Saving writes the makefiles from the project description.
        [project save];
    } else {
        project=[manager createProjectOfType:type path:path];
        if (project) {
            [[NSDocumentController sharedDocumentController] noteNewRecentDocumentURL:[NSURL fileURLWithPath:[project projectPath]]];
            [[manager loadedProjects] setObject:project forKey:[project projectPath]];
            [manager setActiveProject:project];
            [[project projectWindow] makeKeyAndOrderFront:nil];
        }
    }
    if (!project && error) *error=@"ProjectCenter could not create the project.";
    return project;
}

- (void)updateTemplate:(id)sender {
    NSInteger index=[kind indexOfSelectedItem];
    NSString *help=details[index];
    if (index==1 && !LPCCanOpenGorm(@"MainMenu.gorm"))
        help=@"You can run the app now. Install lumenstep-interface-builder to edit its window.";
    [form setLeadingControl:kind help:help];
}
- (id)initWithFrame:(NSRect)frame {
    if (!(self=[super initWithFrame:frame])) return nil;
    NSRect body=[self bounds];
    body.origin.y=LMSizeHeader;
    body.size.height-=LMSizeHeader;
    form=[[[LMForm alloc] initWithFrame:body title:@"Project template" action:@"Create"
        resultExample:@"Couldn’t write the template. Check the folder and try a new name." delegate:self] autorelease];
    [form setAutoresizingMask:NSViewWidthSizable | NSViewHeightSizable];
    [self addSubview:form];
    kind=[[[LMChoice alloc] initWithFrame:NSZeroRect pullsDown:NO] autorelease];
    for (NSUInteger i=0; i<sizeof(types)/sizeof(*types); i++) [kind addItemWithTitle:titles[i]];
    [kind setToolTip:@"Project template"];
    [kind setTarget:self];
    [kind setAction:@selector(updateTemplate:)];
    [self updateTemplate:kind];
    [form addField:@"name" label:@"Project name" required:YES value:@"MyApp"
        help:@"This is also the name of the project folder."
        remedy:@"Start with a letter. Use letters, digits, hyphens or underscores."];
    [form addField:@"folder" label:@"Parent folder" required:YES value:@"~/Documents/Projects"
        help:@"Choose where to create the project."
        remedy:@"Use an absolute path without spaces, or choose a folder."];
    [form addAction:@"Choose folder…" target:self selector:@selector(chooseFolder:)];
    NSButton *cancel=[form addAction:@"Cancel" target:self selector:@selector(cancel:)];
    [cancel setKeyEquivalent:@"\033"];
    return self;
}
- (BOOL)isFlipped { return YES; }
- (void)focusName {
    [form showResult:@""];
    [[form fieldForKey:@"name"] selectText:nil];
}
- (BOOL)form:(LMForm *)sender acceptsValue:(NSString *)value forKey:(NSString *)key {
    if ([key isEqual:@"name"]) return validProjectName(value);
    return validFolder([value stringByExpandingTildeInPath]);
}
- (void)chooseFolder:(id)sender {
    NSOpenPanel *panel=[NSOpenPanel openPanel];
    [panel setCanChooseDirectories:YES];
    [panel setCanChooseFiles:NO];
    [panel setAllowsMultipleSelection:NO];
    if ([panel runModalForDirectory:[[form stringForKey:@"folder"] stringByExpandingTildeInPath] file:nil types:nil]==NSOKButton)
        [[form fieldForKey:@"folder"] setStringValue:[[[panel filenames] lastObject] stringByAbbreviatingWithTildeInPath]];
}
- (void)cancel:(id)sender { [[self window] performClose:sender]; }
- (void)submitForm:(LMForm *)sender {
    NSString *problem=nil;
    NSInteger index=[kind indexOfSelectedItem];
    PCProject *created=[LPCNewProject createNamed:[form stringForKey:@"name"]
        inFolder:[form stringForKey:@"folder"] type:types[index] error:&problem];
    if (!created) {
        [form showResult:problem];
        [[form fieldForKey:@"name"] selectText:nil];
        return;
    }
    [[self window] close];
    [LPCWelcome hide];
    if (index==1) {
        LPCWorkspace *space=[LPCWorkspace workspaceForProject:created];
        NSString *path=[[created projectPath] stringByAppendingPathComponent:@"Resources/MainMenu.gorm"];
        [space openFile:path category:nil];
        if (LPCCanOpenGorm(path)) [space design:self];
    } else if ([types[index] isEqual:types[3]]) {
        [[LPCWorkspace workspaceForProject:created]
            openPath:[[created projectPath] stringByAppendingPathComponent:@"Resources/widget.json"] line:1 column:1];
    }
}
@end
