// SPDX-License-Identifier: GPL-2.0-or-later
#import "Core.h"

static const CGFloat Split=400, RecentTop=96, RecentHeight=52;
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
        [LMHeaderClass() attachTo:view title:@"ProjectCenter" menuX:Split-38];
    }
    [(LPCWelcome *)[welcome delegate] reload];
    [welcome makeKeyAndOrderFront:nil];
}
+ (void)hide { [welcome orderOut:nil]; }

- (id)initWithFrame:(NSRect)frame {
    if ((self=[super initWithFrame:frame])) hover=-1;
    return self;
}
- (BOOL)isFlipped { return YES; }
- (BOOL)acceptsFirstMouse:(NSEvent *)event { return YES; }
- (void)dealloc { [recents release]; [super dealloc]; }

- (void)reload {
    NSMutableArray *found=[NSMutableArray array];
    for (NSURL *url in [[NSDocumentController sharedDocumentController] recentDocumentURLs]) {
        NSString *path=[url path];
        if ([[path pathExtension] isEqual:@"pcproj"]) path=[path stringByDeletingLastPathComponent];
        if ([[NSFileManager defaultManager] fileExistsAtPath:path] && ![found containsObject:path] && [found count]<7)
            [found addObject:path];
    }
    [recents release];
    recents=[found copy];
    [self setNeedsDisplay:YES];
}

- (BOOL)windowShouldClose:(id)sender {
    // The welcome window is the last thing on screen when no project is open.
    if (![[LPCManager() loadedProjects] count]) [NSApp performSelector:@selector(terminate:) withObject:nil afterDelay:0];
    return YES;
}

- (NSRect)action:(int)index { return NSMakeRect(40,246+index*62,Split-80,52); }
- (void)drawRect:(NSRect)dirty {
    CGFloat w=NSWidth([self bounds]), h=NSHeight([self bounds]);
    LMFill([self bounds],0xffffff,0);
    LMFill(NSMakeRect(Split,0,w-Split,h),Side,0);
    LMFill(NSMakeRect(Split,0,1,h),Border,0);
    LMFill(NSMakeRect(40,86,64,64),Blue,15);
    LPCDrawIcon(IconBuild,53,99,38,0xffffff);
    LMLabel(@"ProjectCenter",40,166,Split-60,25,YES,Ink);
    NSString *version=[[[NSBundle mainBundle] infoDictionary] objectForKey:@"ApplicationRelease"];
    LMLabel([NSString stringWithFormat:@"GNUstep development%@%@",version?@"  ·  version ":@"",version?:@""],
        41,202,Split-60,13,NO,Muted);
    static NSString *const titles[]={@"Create a Project",@"Open a Project",@"Explore the Sample",@"Design an Interface"};
    static NSString *const notes[]={@"An app, tool, library or bundle",
        @"Choose an existing .pcproj folder",@"Build and run Tidewatch, a LumenKit app",@"Edit Fieldnotes in Gorm"};
    static const IconName icons[]={IconPlus,IconFolder,IconPlay,IconBuild};
    BOOL dark=LMIsDark();
    int count=LPCCanOpenGorm(@"MainMenu.gorm") ? 4 : 3;
    for (int i=0; i<count; i++) {
        NSRect r=[self action:i];
        LMFill(r,0xe2e7ee,10);
        LMFill(NSInsetRect(r,1,1),0xffffff,9);
        LMFill(NSMakeRect(NSMinX(r)+11,NSMinY(r)+11,30,30),Selected,8);
        LPCDrawIcon(icons[i],NSMinX(r)+18,NSMinY(r)+18,16,dark?0xffffff:Blue);
        LMLabel(titles[i],NSMinX(r)+54,NSMinY(r)+8,240,13,YES,Ink);
        LMLabel(notes[i],NSMinX(r)+54,NSMinY(r)+27,NSWidth(r)-60,11,NO,Muted);
    }
    LMLabel(@"Recent Projects",Split+28,68,200,12,YES,Muted);
    if (![recents count]) {
        CGFloat paneW=w-Split;
        CGFloat cardW=paneW-56, cardH=210;
        CGFloat cardX=Split+28, cardY=floor((h-cardH)*0.5)+18;
        NSRect emptyCard=NSMakeRect(cardX,cardY,cardW,cardH);
        LMFill(emptyCard,Border,12);
        LMFill(NSInsetRect(emptyCard,1,1),0xffffff,11);

        CGFloat badgeSz=52;
        NSRect badgeR=NSMakeRect(floor(NSMidX(emptyCard)-badgeSz*0.5),cardY+30,badgeSz,badgeSz);
        LMFill(badgeR,Selected,14);
        LPCDrawIcon(IconFolder,NSMinX(badgeR)+14,NSMinY(badgeR)+14,24,dark?0xffffff:Blue);

        NSMutableParagraphStyle *centerPS=[[[NSMutableParagraphStyle alloc] init] autorelease];
        [centerPS setAlignment:NSCenterTextAlignment];
        [centerPS setLineSpacing:3.0];

        NSDictionary *headAttrs=[NSDictionary dictionaryWithObjectsAndKeys:
            LMFont(14,YES),NSFontAttributeName,
            LMColorInk(),NSForegroundColorAttributeName,
            centerPS,NSParagraphStyleAttributeName,nil];
        [@"No Recent Projects" drawInRect:NSMakeRect(cardX+20,cardY+96,cardW-40,22) withAttributes:headAttrs];

        NSDictionary *hintAttrs=[NSDictionary dictionaryWithObjectsAndKeys:
            LMFont(12,NO),NSFontAttributeName,
            LMColorMuted(),NSForegroundColorAttributeName,
            centerPS,NSParagraphStyleAttributeName,nil];
        [@"Projects you create or open will appear here for quick access."
            drawInRect:NSMakeRect(cardX+28,cardY+124,cardW-56,38) withAttributes:hintAttrs];

        NSDictionary *subAttrs=[NSDictionary dictionaryWithObjectsAndKeys:
            LMFont(11,NO),NSFontAttributeName,
            LMColor(Faint),NSForegroundColorAttributeName,
            centerPS,NSParagraphStyleAttributeName,nil];
        [@"Try “Explore the Sample” on the left to build Tidewatch."
            drawInRect:NSMakeRect(cardX+24,cardY+168,cardW-48,24) withAttributes:subAttrs];
    }
    for (NSUInteger i=0; i<[recents count]; i++) {
        NSString *path=[recents objectAtIndex:i];
        CGFloat y=RecentTop+i*RecentHeight;
        LMFill(NSMakeRect(Split+18,y,w-Split-36,RecentHeight-5),0xf9fbfd,8);
        LMFill(NSMakeRect(Split+28,y+9,29,29),0xdceafd,8);
        LPCDrawIcon(IconBuild,Split+34,y+15,17,Blue);
        LMLabel([path lastPathComponent],Split+68,y+6,w-Split-100,13,YES,Ink);
        LMLabel([[path stringByDeletingLastPathComponent] stringByAbbreviatingWithTildeInPath],
            Split+68,y+25,w-Split-100,11,NO,Muted);
    }
}
- (void)mouseUp:(NSEvent *)event {
    NSPoint p=[self convertPoint:[event locationInWindow] fromView:nil];
    if (NSPointInRect(p,[self action:0])) [LPCNewProject show];
    else if (NSPointInRect(p,[self action:1])) { [LPCManager() openProject]; if ([[LPCManager() loadedProjects] count]) [LPCWelcome hide]; }
    else if (NSPointInRect(p,[self action:2])) [LPCWelcome openSample];
    else if (NSPointInRect(p,[self action:3]) && LPCCanOpenGorm(@"MainMenu.gorm"))
        [LPCWelcome openSampleFrom:(getenv("LUMEN_INSTALLED") ? @"/usr/lib/lumenstep/work/gorm/sample/Fieldnotes" : @"/work/gorm/sample/Fieldnotes")];
    else if (p.x>Split && p.y>=RecentTop) {
        NSUInteger index=(p.y-RecentTop)/RecentHeight;
        if (index<[recents count]) [LPCWelcome openProjectAt:[recents objectAtIndex:index]];
    }
}
@end

// New project --------------------------------------------------------------

static NSString *const types[]={@"LumenKit Application",@"Application",@"Tool",@"Library",@"Framework",@"Bundle"};
static NSString *const details[]={@"A starter window, ready to run",@"A window built with a Gorm interface file",
    @"A command-line program",@"A shared library with public headers",@"A framework with headers and resources",
    @"A loadable plug-in"};
static const int tints[]={Blue,0x8a63c8,0x2b9188,0xc7772b,0xbf5b87,0x5f7389};

void LPCDrawCard(NSRect r, BOOL selected) {
    CGFloat edge=selected ? 2 : 1;
    LMFill(r,selected?Blue:Border,10);
    LMFill(NSInsetRect(r,edge,edge),selected?0xf2f7fe:0xffffff,9);
}

@implementation LPCNewProject

+ (void)show {
    if (!creator) {
        LPCNewProject *view=[[[LPCNewProject alloc] initWithFrame:NSMakeRect(0,0,700,520)] autorelease];
        creator=LPCPanelWindow(view,@"New Project — ProjectCenter");
        [LMHeaderClass() attachTo:view title:@"New Project" menuX:NSWidth([view bounds])-38];
    }
    [creator makeKeyAndOrderFront:nil];
    [(LPCNewProject *)[creator delegate] focusName];
}

+ (PCProject *)createNamed:(NSString *)name inFolder:(NSString *)folder type:(NSString *)type error:(NSString **)error {
    NSFileManager *files=[NSFileManager defaultManager];
    NSMutableCharacterSet *allowed=[[[NSCharacterSet characterSetWithCharactersInString:
        @"ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789_-"] mutableCopy] autorelease];
    folder=[folder stringByExpandingTildeInPath];
    NSString *path=[folder stringByAppendingPathComponent:name], *problem=nil;
    if (![name length]) problem=@"Enter a name for the project.";
    else if ([name rangeOfCharacterFromSet:[allowed invertedSet]].length || !isalpha([name characterAtIndex:0]))
        problem=@"Start with a letter. Use only letters, digits, - and _.";
    else if (![folder isAbsolutePath] || [folder rangeOfCharacterFromSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]].length)
        problem=@"GNUstep Make needs a folder path without spaces.";
    else if ([files fileExistsAtPath:path]) problem=@"This folder already has an item with that name.";
    if (problem) { if (error) *error=problem; return nil; }
    if (![files createDirectoryAtPath:folder withIntermediateDirectories:YES attributes:nil error:NULL]) {
        if (error) *error=@"The project folder could not be created.";
        return nil;
    }
    PCProjectManager *manager=LPCManager();
    PCProject *project=nil;
    if ([type isEqual:types[0]]) {
        NSString *source=[[[NSBundle bundleForClass:self] resourcePath] stringByAppendingPathComponent:@"Templates/Application"];
        [files createDirectoryAtPath:path withIntermediateDirectories:YES attributes:nil error:NULL];
        for (NSString *item in [files subpathsAtPath:source]) {
            BOOL directory=NO;
            NSString *from=[source stringByAppendingPathComponent:item];
            NSString *to=[path stringByAppendingPathComponent:
                [item stringByReplacingOccurrencesOfString:@"PROJECTNAME" withString:name]];
            [files fileExistsAtPath:from isDirectory:&directory];
            if (directory) { [files createDirectoryAtPath:to withIntermediateDirectories:YES attributes:nil error:NULL]; continue; }
            NSString *text=[NSString stringWithContentsOfFile:from encoding:NSUTF8StringEncoding error:NULL];
            text=[text stringByReplacingOccurrencesOfString:@"PROJECTNAME" withString:name];
            text=[text stringByReplacingOccurrencesOfString:@"CREATIONDATE" withString:[[NSCalendarDate date] description]];
            if (![text writeToFile:to atomically:YES encoding:NSUTF8StringEncoding error:NULL]) {
                if (error) *error=@"The project files could not be written.";
                return nil;
            }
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

- (NSTextField *)field:(NSRect)frame value:(NSString *)value {
    NSTextField *field=[[[NSTextField alloc] initWithFrame:frame] autorelease];
    [field setStringValue:value];
    [field setFont:LMFont(13,NO)];
    [self addSubview:field];
    return field;
}
- (NSButton *)button:(NSRect)frame title:(NSString *)title action:(SEL)action {
    NSButton *button=[[[NSButton alloc] initWithFrame:frame] autorelease];
    [button setTitle:title];
    [button setFont:LMFont(13,NO)];
    [button setTarget:self];
    [button setAction:action];
    [self addSubview:button];
    return button;
}
- (id)initWithFrame:(NSRect)frame {
    if (!(self=[super initWithFrame:frame])) return nil;
    name=[self field:NSMakeRect(130,322,530,34) value:@"MyApp"];
    folder=[self field:NSMakeRect(130,368,420,34) value:@"~/Documents/Projects"];
    [self button:NSMakeRect(560,368,100,34) title:@"Choose…" action:@selector(chooseFolder:)];
    error=[[[NSTextField alloc] initWithFrame:NSMakeRect(130,412,530,20)] autorelease];
    [error setBezeled:NO]; [error setEditable:NO]; [error setSelectable:NO]; [error setDrawsBackground:NO];
    [error setFont:LMFont(12,NO)];
    [error setTextColor:LMColor(Red)];
    [self addSubview:error];
    [self button:NSMakeRect(440,462,100,36) title:@"Cancel" action:@selector(cancel:)];
    [[self button:NSMakeRect(550,462,110,36) title:@"Create" action:@selector(create:)] setKeyEquivalent:@"\r"];
    [name setNextKeyView:folder];
    [folder setNextKeyView:name];
    return self;
}
- (BOOL)isFlipped { return YES; }
- (BOOL)acceptsFirstMouse:(NSEvent *)event { return YES; }
- (void)focusName { [error setStringValue:@""]; [[self window] makeFirstResponder:name]; [name selectText:nil]; }
- (NSRect)card:(int)index { return NSMakeRect(40+(index%2)*315,76+(index/2)*76,305,66); }

- (void)drawRect:(NSRect)dirty {
    LMFill([self bounds],0xffffff,0);
    for (int i=0; i<6; i++) {
        NSRect r=[self card:i];
        LPCDrawCard(r,i==type);
        LMFill(NSMakeRect(NSMinX(r)+14,NSMinY(r)+17,32,32),tints[i],8);
        NSString *letter=[types[i] substringToIndex:1];
        LMLabel(letter,NSMinX(r)+25,NSMinY(r)+23,20,15,YES,0xffffff);
        LMLabel(types[i],NSMinX(r)+60,NSMinY(r)+14,230,13,YES,Ink);
        LMLabel(details[i],NSMinX(r)+60,NSMinY(r)+35,238,11,NO,Muted);
    }
    LMLabel(@"Name",40,330,80,13,NO,Ink);
    LMLabel(@"Folder",40,376,80,13,NO,Ink);
}
- (void)mouseDown:(NSEvent *)event {
    NSPoint p=[self convertPoint:[event locationInWindow] fromView:nil];
    for (int i=0; i<6; i++) if (NSPointInRect(p,[self card:i])) type=i;
    [self setNeedsDisplay:YES];
}
- (void)chooseFolder:(id)sender {
    NSOpenPanel *panel=[NSOpenPanel openPanel];
    [panel setCanChooseDirectories:YES];
    [panel setCanChooseFiles:NO];
    [panel setAllowsMultipleSelection:NO];
    if ([panel runModalForDirectory:[[folder stringValue] stringByExpandingTildeInPath] file:nil types:nil]==NSOKButton)
        [folder setStringValue:[[[panel filenames] lastObject] stringByAbbreviatingWithTildeInPath]];
}
- (void)cancel:(id)sender { [[self window] orderOut:nil]; }
- (void)create:(id)sender {
    NSString *problem=nil;
    if (![LPCNewProject createNamed:[name stringValue] inFolder:[folder stringValue] type:types[type] error:&problem]) {
        [error setStringValue:problem ?: @""];
        return;
    }
    [[self window] orderOut:nil];
    [LPCWelcome hide];
}
@end
