// SPDX-License-Identifier: GPL-2.0-or-later
// The New File panel. PCFileCreator still writes the files and registers them.
#import "Core.h"
#import <ProjectCenter/PCFileCreator.h>

static NSString *const types[]={@"Objective-C Class",@"Objective-C Header",@"Objective-C Protocol",
    @"Objective-C++ Class",@"C File",@"C Header",@"GNUstep Markup"};
static NSString *const details[]={@"An implementation, with its interface",@"An interface declaration",
    @"A protocol declaration",@"Objective-C that mixes in C++",@"Plain C source, with its header",
    @"Plain C declarations",@"An interface written as text"};
static NSString *const examples[]={@"Class.m",@"Class.h",@"Proto.h",@"Class.mm",@"file.c",@"file.h",@"ui.gsmarkup"};
enum { TypeCount=7 };

static NSWindow *panel;

@implementation LPCNewFile

+ (void)showForProject:(PCProject *)target {
    if (!target) return;
    if (!panel) {
        LPCNewFile *view=[[[LPCNewFile alloc] initWithFrame:NSMakeRect(0,0,640,500)] autorelease];
        panel=LPCPanelWindow(view,@"New File — ProjectCenter");
        [LMHeaderClass() attachTo:view title:@"New File"];
    }
    LPCNewFile *view=(LPCNewFile *)[panel delegate];
    if (view->project!=target) { [view->project release]; view->project=[target retain]; }
    [view->error setStringValue:@""];
    [view->name setStringValue:@""];
    [view applyColors];
    [panel makeKeyAndOrderFront:nil];
    [panel makeFirstResponder:view->name];
}

- (id)initWithFrame:(NSRect)frame {
    if (!(self=[super initWithFrame:frame])) return nil;
    name=[[[LMBarField alloc] initWithFrame:NSMakeRect(110,352,490,34)] autorelease];
    [name setToolTip:@"File name"];
    [name setFont:LMFont(13,NO)];
    [self addSubview:name];
    pair=[[[NSButton alloc] initWithFrame:NSMakeRect(110,394,300,22)] autorelease];
    [pair setButtonType:NSSwitchButton];
    [pair setTitle:@"Create the header too"];
    [pair setFont:LMFont(12.5,NO)];
    [pair setState:NSOnState];
    [self addSubview:pair];
    error=[[[NSTextField alloc] initWithFrame:NSMakeRect(40,452,320,20)] autorelease];
    [error setBezeled:NO]; [error setEditable:NO]; [error setSelectable:NO]; [error setDrawsBackground:NO];
    [error setFont:LMFont(12,NO)];
    [self addSubview:error];
    NSButton *cancel=[[[NSButton alloc] initWithFrame:NSMakeRect(380,444,100,36)] autorelease];
    NSButton *create=[[[NSButton alloc] initWithFrame:NSMakeRect(490,444,110,36)] autorelease];
    [cancel setTitle:@"Cancel"]; [cancel setTarget:self]; [cancel setAction:@selector(cancel:)];
    [cancel setKeyEquivalent:@"\033"];
    [create setTitle:@"Create"]; [create setTarget:self]; [create setAction:@selector(create:)];
    [create setKeyEquivalent:@"\r"];
    for (NSButton *button in [NSArray arrayWithObjects:cancel,create,nil]) { [button setFont:LMFont(13,NO)]; [self addSubview:button]; }
    [self applyColors];
    return self;
}
- (void)applyColors {
    LMPalette p=LMPaletteCurrent();
    [name setBackgroundColor:LMColorSurfaceBg()];
    [name setTextColor:LMColorInk()];
    [error setTextColor:LMRawColor(p.critical)];
    [self setNeedsDisplay:YES];
}
- (BOOL)isFlipped { return YES; }
- (BOOL)acceptsFirstMouse:(NSEvent *)event { return YES; }
- (NSRect)card:(int)index { return NSMakeRect(40+(index%2)*285,72+(index/2)*66,275,58); }

- (void)drawRect:(NSRect)dirty {
    LMPalette p=LMPaletteCurrent();
    [LMRawColor(p.windowBg) setFill];
    NSRectFill([self bounds]);
    for (int i=0; i<TypeCount; i++) {
        NSRect r=[self card:i];
        LPCDrawCard(r,i==type);
        LPCDrawFileTile(examples[i],NSMinX(r)+14,NSMinY(r)+15,28);
        LMDrawLabel(types[i],NSMakeRect(NSMinX(r)+56,NSMinY(r)+10,NSWidth(r)-64,20),LMFont(13,YES),LMRawColor(p.ink));
        LMDrawLabel(details[i],NSMakeRect(NSMinX(r)+56,NSMinY(r)+31,NSWidth(r)-64,18),LMFont(11,NO),LMRawColor(p.muted));
    }
    LMDrawLabel(@"Name",NSMakeRect(40,360,64,20),LMFont(13,NO),LMRawColor(p.ink));
}
- (void)mouseDown:(NSEvent *)event {
    NSPoint p=[self convertPoint:[event locationInWindow] fromView:nil];
    for (int i=0; i<TypeCount; i++) if (NSPointInRect(p,[self card:i])) type=i;
    // Upstream pairs a header with these two kinds only.
    [pair setHidden:type!=0 && type!=4];
    [self setNeedsDisplay:YES];
}

- (void)cancel:(id)sender { [[self window] orderOut:nil]; }
- (void)create:(id)sender {
    NSString *base=[[name stringValue] stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceCharacterSet]];
    NSMutableCharacterSet *allowed=[[[NSCharacterSet alphanumericCharacterSet] mutableCopy] autorelease];
    [allowed addCharactersInString:@"_-+."];
    NSString *problem=nil;
    if (![base length]) problem=@"Enter a name for the file.";
    else if ([base hasPrefix:@"."] || [base rangeOfCharacterFromSet:[allowed invertedSet]].length)
        problem=@"Use only letters, digits, and - _ + in the name.";
    PCFileCreator *creator=[PCFileCreator sharedCreator];
    NSDictionary *files=problem ? nil : [creator filesToCreateForFileOfType:types[type]
        path:[[project projectPath] stringByAppendingPathComponent:base] withComplementary:[pair state]==NSOnState];
    for (NSString *path in files) if ([[NSFileManager defaultManager] fileExistsAtPath:path])
        problem=[NSString stringWithFormat:@"%@ already exists.",[path lastPathComponent]];
    if (!problem && ![creator createFiles:files inProject:project]) problem=@"The file could not be created.";
    if (problem) { [error setStringValue:problem]; return; }
    [[self window] orderOut:nil];
    LPCWorkspace *space=[LPCWorkspace workspaceForProject:project] ?: [LPCWorkspace current];
    [[space navigator] reload];
    NSArray *paths=[[files allKeys] sortedArrayUsingSelector:@selector(compare:)];
    [space openPath:[paths lastObject] line:0 column:0];
}
@end
