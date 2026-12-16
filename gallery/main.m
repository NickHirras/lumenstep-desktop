// SPDX-License-Identifier: GPL-2.0-or-later
#import <AppKit/AppKit.h>
#import "../kit/LumenKit.h"
#import "../kit/LumenViewport.h"
#import <AppKit/NSSwitch.h>
#import <GNUstepGUI/GSTheme.h>

#define R NSMakeRect
#define P NSMakePoint
// Semantic roles. Resolve them while drawing so the page follows the desktop.
typedef enum {
    ink, navInk, navActive, muted, faint, accent, accentFill, accentEdge, onAccent,
    canvas, sidebar, paper, well, line, selected, pressed, markSoft, teal, tealSoft
} Role;
static GSTheme *lumen;
static LMPalette colors(void) {
    // Stock GNUstep controls have no dark variant, so keep their page light.
    return [GSTheme theme]==lumen ? LMPaletteCurrent() : LMPaletteForAppearance(LMAppearanceDefault());
}
static NSColor *color(Role role) {
    LMPalette p=colors();
    unsigned n=p.ink;
    switch (role) {
        case ink: n=p.ink; break;
        case navInk: n=p.mutedStrong; break;
        case navActive: n=p.dark?p.ink:p.accentText; break;
        case muted: n=p.muted; break;
        case faint: n=p.scrollerArrow; break;
        case accent: n=p.accentText; break;
        case accentFill: n=p.accentFill; break;
        case accentEdge: n=p.accentBorder; break;
        case onAccent: n=p.onAccent; break;
        case canvas: n=p.windowBg; break;
        case sidebar: n=p.sidebarBg; break;
        case paper: n=p.controlBg; break;
        case well: n=p.surfaceAltBg; break;
        case line: n=p.border; break;
        case selected: n=p.accentSoft; break;
        case pressed: n=p.track; break;
        case markSoft: n=LMMixHex(p.accentFill,0xffffff,.4); break;
        case teal: n=LMMapForegroundHexForPalette(0x008574,&p); break;
        case tealSoft: n=LMMapFillHexForPalette(0xd9f4ee,R(0,0,48,48),&p); break;
    }
    return LMRawColor(n);
}
static NSFont *font(int size, BOOL bold) {
    return [NSFont fontWithName:bold?@"Inter-SemiBold":@"Inter-Regular" size:size] ?:
        (bold?[NSFont boldSystemFontOfSize:size]:[NSFont systemFontOfSize:size]);
}
static NSDictionary *attrs(int size, BOOL bold, Role c) {
    return [NSDictionary dictionaryWithObjectsAndKeys:font(size,bold),NSFontAttributeName,color(c),NSForegroundColorAttributeName,nil];
}
static void fill(NSRect r,CGFloat radius,Role c) {
    [color(c) set];
    [[NSBezierPath bezierPathWithRoundedRect:r xRadius:radius yRadius:radius] fill];
}
static void stroke(const char *coords, Role c, CGFloat width) {
    NSBezierPath *p=[NSBezierPath bezierPath];
    [p setLineWidth:width]; [p setLineCapStyle:NSRoundLineCapStyle]; [p setLineJoinStyle:NSRoundLineJoinStyle];
    BOOL start=YES;
    while (*coords) {
        if (*coords=='|') { start=YES; coords++; continue; }
        char *end;
        double x=strtod(coords,&end), y=strtod(end,&end);
        if (coords==end) break;
        coords=end;
        if (start) [p moveToPoint:P(x,y)]; else [p lineToPoint:P(x,y)];
        start=NO;
    }
    [color(c) set]; [p stroke];
}
static void icon(int i,int x,int y,Role c) {
    const char *paths[]={
        "2 2 8 2 8 8 2 8 2 2|12 2 18 2 18 8 12 8 12 2|2 12 8 12 8 18 2 18 2 12|12 12 18 12 18 18 12 18 12 12",
        "3 3 17 9 11 11 9 17 3 3|12 12 18 18",
        "3 6 3 3 17 3 17 6|10 3 10 17|7 17 13 17",
        "17 11 17 17 3 17 3 3 13 3|7 9 10 12 19 3",
        "2 6 5 6|9 6 18 6|2 14 11 14|15 14 18 14",
        "2 3 18 3 18 17 2 17 2 3|2 8 18 8|2 12.5 18 12.5|8 8 8 17",
        "2 3 18 3 18 17 2 17 2 3|2 7 18 7|8 7 8 17",
        "2 3 14 3 14 7|2 3 2 13 6 13|7 8 18 8 18 17 7 17 7 8",
        "2 3 11 3 11 7|2 3 2 12 6 12|8 9 18 9 18 18 8 18 8 9|5 5 12 12|8 12 12 12 12 8",
    };
    [NSGraphicsContext saveGraphicsState];
    NSAffineTransform *tr=[NSAffineTransform transform];
    [tr translateXBy:x yBy:y]; [tr concat];
    stroke(paths[i],c,1.65);
    if (i==4) for(int j=0;j<2;j++) [[NSBezierPath bezierPathWithOvalInRect:R(5+j*6,4+j*8,4,4)] stroke];
    [NSGraphicsContext restoreGraphicsState];
}
// GNUstep GUI 0.32 asks the cell instance for these class defaults.
@interface GalleryTokenCell : NSTokenFieldCell @end
@implementation GalleryTokenCell
- (NSTimeInterval)defaultCompletionDelay { return [NSTokenFieldCell defaultCompletionDelay]; }
- (NSCharacterSet *)defaultTokenizingCharacterSet { return [NSTokenFieldCell defaultTokenizingCharacterSet]; }
@end

@interface Canvas : NSView @end
@implementation Canvas
- (BOOL)isFlipped { return YES; }
- (void)drawRect:(NSRect)dirty {
    fill([self bounds],0,canvas);
    if ([self superview] && [[self superview] isKindOfClass:[Canvas class]]) return;
    fill(R(0,0,222,716),0,sidebar);
    fill(R(221,0,1,716),0,line);
    fill(R(20,633,181,1),0,line);
    [NSGraphicsContext saveGraphicsState];
    NSAffineTransform *tr=[NSAffineTransform transform]; [tr translateXBy:44 yBy:50]; [tr concat];
    for(int i=0;i<8;i++) {
        fill(R(-4,-20,8,18),4,i<4?accentFill:markSoft);
        NSAffineTransform *rot=[NSAffineTransform transform]; [rot rotateByDegrees:45]; [rot concat];
    }
    [NSGraphicsContext restoreGraphicsState];
}
@end
@interface SidebarButton : NSButton @end
@implementation SidebarButton
- (void)drawRect:(NSRect)dirty {
    BOOL active=[self state]==NSOnState;
    Role c=active?navActive:navInk;
    if (active || [[self cell] isHighlighted]) fill([self bounds],9,active?selected:pressed);
    icon([self tag],13,11,c);
    [[self title] drawAtPoint:P(45,11) withAttributes:attrs(15,active,c)];
}
@end
@interface Card : NSView @end
@implementation Card
- (BOOL)isFlipped { return YES; }
- (void)drawRect:(NSRect)dirty {
    NSRect r=[self bounds];
    fill(r,15,line);
    fill(NSInsetRect(r,1,1),14,paper);
}
@end
// Labels keep their role so an appearance change can recolor them in place.
@interface Label : NSTextField {
    Role role;
}
- (void)setRole:(Role)value;
- (void)recolor;
@end
@implementation Label
- (void)setRole:(Role)value { role=value; [self recolor]; }
- (void)recolor { [self setTextColor:color(role)]; }
@end
static void recolorLabels(NSView *v) {
    if ([v isKindOfClass:[Label class]]) [(Label *)v recolor];
    for (NSView *child in [v subviews]) recolorLabels(child);
}
// A plain NSBox fills itself with the window color, which clashes on a card.
@interface CardBox : NSBox @end
@implementation CardBox
- (NSColor *)fillColor { return color(paper); }
- (NSColor *)borderColor { return color(line); }
@end
static id add(NSView *v,Class cls,NSRect r) {
    id child=[[[cls alloc] initWithFrame:r] autorelease];
    [v addSubview:child];
    return child;
}
static NSTextField *label(NSView *v,NSString *s,int x,int y,int w,int sz,BOOL bold,Role c) {
    Label *t=add(v,[Label class],R(x,y,w,sz+11));
    [t setBezeled:NO]; [t setDrawsBackground:NO]; [t setEditable:NO]; [t setSelectable:NO];
    [t setFont:font(sz,bold)]; [t setRole:c]; [t setStringValue:s];
    return t;
}
static Card *card(NSView *v,NSString *s,int x,int y,int w,int h) {
    Card *b=add(v,[Card class],R(x,y,w,h));
    label(b,s,21,19,w-42,18,YES,ink);
    return b;
}
static NSTextField *field(NSView *v, Class cls, NSString *s, NSRect r) {
    NSTextField *t=add(v,cls,r);
    [t setFont:font(15,NO)]; [t setStringValue:s];
    return t;
}
static NSButton *button(NSView *v,NSString *s,NSRect r,id target,SEL action) {
    NSButton *b=add(v,[NSButton class],r);
    [b setTitle:s]; [b setFont:font(14,YES)]; [b setTarget:target]; [b setAction:action];
    return b;
}
static NSButton *choice(NSView *v,NSString *s,int x,int y,BOOL radio,BOOL on) {
    NSButton *b=button(v,s,R(x,y,155,28),nil,NULL);
    [b setButtonType:radio?NSRadioButton:NSSwitchButton];
    [b setFont:font(14,NO)]; [b setState:on];
    return b;
}
static NSSwitch *toggle(NSView *v,int x,int y,BOOL state) {
    NSSwitch *s=add(v,[NSSwitch class],R(x,y,42,24)); [s setEnabled:YES]; [s setState:state];
    return s;
}
static NSArray *items(NSString *s) { return [s componentsSeparatedByString:@"|"]; }
static NSPopUpButton *popup(NSView *v,NSString *s,NSRect r) {
    NSPopUpButton *p=add(v,[NSPopUpButton class],r);
    [p setFont:font(14,NO)]; [p addItemsWithTitles:items(s)];
    return p;
}
static NSSegmentedControl *segments(NSView *v,NSRect r) {
    NSSegmentedControl *s=add(v,[NSSegmentedControl class],r);
    [s setFont:font(14,NO)]; [s setSegmentCount:3]; [s setAlignment:NSLeftTextAlignment];
    for (int i=0;i<3;i++) {
        [s setLabel:[items(@"Day|Week|Month") objectAtIndex:i] forSegment:i];
        [s setWidth:NSWidth(r)/3 forSegment:i];
    }
    [s setSelectedSegment:1]; return s;
}
static NSScrollView *scroll(NSView *v,NSRect r) {
    NSScrollView *s=add(v,[NSScrollView class],r);
    [s setAutohidesScrollers:YES]; [s setHasVerticalScroller:YES]; [s setBorderType:NSBezelBorder]; return s;
}
#import "DragDrop.inc"
@interface Gallery : NSObject {
    NSWindow *window;
    Canvas *root;
    NSView *page;
    NSArray *names;
    NSInteger current;
    NSTextField *status,*percent,*quantity;
    NSProgressIndicator *progress;
    NSSlider *slider;
    NSStepper *stepper;
}
- (void)show:(id)sender;
@end
@implementation Gallery
- (void)applicationDidFinishLaunching:(NSNotification *)note {
    NSString *dir=[[[NSBundle mainBundle] bundlePath] stringByDeletingLastPathComponent];
    lumen=[[GSTheme loadThemeNamed:[dir stringByAppendingPathComponent:@"Lumen.theme"]] retain];
    if (![NSStringFromClass([lumen class]) isEqual:@"LumenTheme"]) {
        NSLog(@"Could not load Lumen.theme at %@",dir); exit(2);
    }
    [[NSUserDefaults standardUserDefaults] registerDefaults:[NSDictionary dictionaryWithObject:
        [dir stringByAppendingPathComponent:@"Lumen.theme"] forKey:@"GSTheme"]];
    [GSTheme setTheme:lumen];
    names=[items(@"Overview|Buttons|Text input|Selection|Indicators|Data views|Containers|Panels|Drag & drop") retain];
    if (getenv("LUMEN_DESKTOP")) {
        NSMenu *main=[[[NSMenu alloc] initWithTitle:@"Controls"] autorelease];
        NSMenu *pages=[[[NSMenu alloc] initWithTitle:@"View"] autorelease];
        [[main addItemWithTitle:@"View" action:NULL keyEquivalent:@""] setSubmenu:pages];
        for (NSInteger i=0;i<[names count];i++) {
            id item=[pages addItemWithTitle:[names objectAtIndex:i] action:@selector(show:) keyEquivalent:@""];
            [item setTarget:self];
            [item setTag:i];
        }
        NSMenu *edit=[[[NSMenu alloc] initWithTitle:@"Edit"] autorelease];
        [[main addItemWithTitle:@"Edit" action:NULL keyEquivalent:@""] setSubmenu:edit];
        [edit addItemWithTitle:@"Cut" action:@selector(cut:) keyEquivalent:@"x"];
        [edit addItemWithTitle:@"Copy" action:@selector(copy:) keyEquivalent:@"c"];
        [edit addItemWithTitle:@"Paste" action:@selector(paste:) keyEquivalent:@"v"];
        [edit addItemWithTitle:@"Select All" action:@selector(selectAll:) keyEquivalent:@"a"];
        [NSApp setMainMenu:main];
    }
    window=[[NSWindow alloc] initWithContentRect:R(0,0,1080,716)
        styleMask:NSTitledWindowMask|NSClosableWindowMask|NSMiniaturizableWindowMask
        backing:NSBackingStoreBuffered defer:NO];
    [window setTitle:@"Lumen — GNUstep Control Gallery"];
    root=[[[Canvas alloc] initWithFrame:R(0,0,1080,716)] autorelease]; [window setContentView:[[[LMViewport alloc] initWithSurface:root
        minimum:NSMakeSize(1080,716) limit:1080] autorelease]];
    label(root,@"Lumen",70,31,130,25,YES,ink);
    label(root,@"LIBRARY",26,99,150,11,YES,muted);
    for (int i=0;i<[names count];i++) {
        SidebarButton *b=add(root,[SidebarButton class],R(15,126+i*48,191,42));
        [b setTitle:[names objectAtIndex:i]]; [b setBordered:NO]; [b setTag:i];
        [b setTarget:self]; [b setAction:@selector(show:)];
    }
    label(root,@"Lumen theme",22,663,124,14,YES,ink);
    NSSwitch *sw=toggle(root,155,660,YES);
    [sw setTarget:self]; [sw setAction:@selector(changeTheme:)];
    [[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(appearanceChanged:)
        name:LMAppearanceDidChangeNotification object:nil];
    [self show:nil]; [window center]; [window makeKeyAndOrderFront:nil];
    [NSApp activateIgnoringOtherApps:YES];
}
- (BOOL)applicationShouldTerminateAfterLastWindowClosed:(id)app { return YES; }
- (void)appearanceChanged:(NSNotification *)note {
    recolorLabels(root);
    [root setNeedsDisplay:YES];
}
- (void)changeTheme:(NSSwitch *)sender {
    NSString *path=[sender state]?[[lumen bundle] bundlePath]:@"GNUstep";
    [[NSUserDefaults standardUserDefaults] registerDefaults:[NSDictionary dictionaryWithObject:path forKey:@"GSTheme"]];
    [GSTheme setTheme:[sender state]?lumen:nil];
    [self appearanceChanged:nil];
    [self show:nil];
}
- (void)clicked:(NSButton *)b {
    if (getenv("LUMEN_TEST")) NSLog(@"Pressed %@",[b title]);
    [status setStringValue:[NSString stringWithFormat:@"%@ clicked",[b title]]];
}
- (void)moveSlider:(NSSlider *)s {
    [percent setStringValue:[NSString stringWithFormat:@"%d%%",[s intValue]]];
    [progress setDoubleValue:[s doubleValue]];
    if (getenv("LUMEN_TEST")) NSLog(@"Volume %d",[s intValue]);
}
- (void)step:(NSStepper *)s { [quantity setIntValue:[s intValue]]; if (getenv("LUMEN_TEST")) NSLog(@"Copies %d",[s intValue]); }
- (void)actions:(NSView *)v {
    NSButton *primary=button(v,@"Primary",R(24,64,104,36),self,@selector(clicked:));
    [primary setKeyEquivalent:@"\r"]; [primary setImagePosition:NSNoImage];
    if ([GSTheme theme]==lumen) {
        NSMutableParagraphStyle *style=[[[NSMutableParagraphStyle alloc] init] autorelease];
        [style setAlignment:NSCenterTextAlignment];
        NSMutableDictionary *a=[NSMutableDictionary dictionaryWithDictionary:attrs(14,YES,onAccent)];
        [a setObject:style forKey:NSParagraphStyleAttributeName];
        [primary setAttributedTitle:[[[NSAttributedString alloc] initWithString:@"Primary" attributes:a] autorelease]];
    }
    button(v,@"Secondary",R(138,64,114,36),self,@selector(clicked:));
    [button(v,@"Disabled",R(262,64,94,36),nil,NULL) setEnabled:NO];
    label(v,@"Notifications",22,127,190,15,NO,ink); toggle(v,313,125,YES);
    label(v,@"Automatic updates",22,173,220,15,NO,ink); toggle(v,313,171,NO);
    status=label(v,@"",22,212,330,13,NO,accent);
}
- (void)controlTextDidChange:(NSNotification *)n {
    if (getenv("LUMEN_TEST") && [[(NSTextField *)[n object] stringValue] hasSuffix:@"Demo"]) NSLog(@"Edited name");
}
- (void)fields:(NSView *)v {
    label(v,@"Display name",22,60,300,13,YES,muted);
    NSTextField *name=field(v,[NSTextField class],@"Alex Morgan",R(24,86,332,35));
    [name setDelegate:(id)self];
    label(v,@"Password",22,144,300,13,YES,muted);
    field(v,[NSSecureTextField class],@"lumendemo",R(24,170,332,35));
}
- (void)storage:(NSButton *)sender {
    // GNUstep groups radio buttons by their target action.
    if (getenv("LUMEN_TEST")) NSLog(@"Storage %@",[sender title]);
}
- (void)choices:(NSView *)v {
    segments(v,R(24,62,332,36));
    choice(v,@"Favorites",24,117,NO,YES); choice(v,@"Archived",192,117,NO,NO);
    NSButton *local=choice(v,@"Local",24,160,YES,YES);
    NSButton *cloud=choice(v,@"Cloud",192,160,YES,NO);
    [local setTarget:self]; [local setAction:@selector(storage:)];
    [cloud setTarget:self]; [cloud setAction:@selector(storage:)];
    popup(v,@"Sort by name|Sort by date|Sort by size",R(24,207,332,35));
}
- (void)meters:(NSView *)v {
    label(v,@"Volume",22,63,200,14,YES,ink);
    percent=label(v,@"",298,63,60,14,YES,accent); [percent setAlignment:NSRightTextAlignment];
    slider=add(v,[NSSlider class],R(24,92,332,26)); [slider setMaxValue:100]; [slider setDoubleValue:64];
    [slider setContinuous:YES]; [slider setTarget:self]; [slider setAction:@selector(moveSlider:)];
    label(v,@"Progress",22,139,180,14,YES,ink);
    progress=add(v,[NSProgressIndicator class],R(24,171,332,9));
    [progress setIndeterminate:NO]; [progress setMaxValue:100]; [self moveSlider:slider];
    label(v,@"Copies",22,216,180,14,YES,ink);
    quantity=label(v,@"3",262,214,54,16,YES,ink); [quantity setAlignment:NSRightTextAlignment];
    stepper=add(v,[NSStepper class],R(330,206,26,36));
    [stepper setMinValue:1]; [stepper setMaxValue:99]; [stepper setIntValue:3];
    [stepper setTarget:self]; [stepper setAction:@selector(step:)];
}
- (void)moreButtons {
    Card *b=card(page,@"Button types",439,120,380,252);
    NSButton *lock=button(b,@"Toggle",R(24,64,144,36),nil,NULL);
    [lock setButtonType:NSPushOnPushOffButton]; [lock setState:NSOnState];
    NSButton *alt=button(b,@"Show",R(186,64,170,36),nil,NULL);
    [alt setButtonType:NSToggleButton]; [alt setAlternateTitle:@"Hide"];
    NSButton *img=button(b,@"",R(24,124,44,40),nil,NULL);
    [img setButtonType:NSOnOffButton]; [img setImage:[NSImage imageNamed:NSImageNameInfo]];
    [img setImagePosition:NSImageOnly];
    label(b,@"Image button",80,133,200,14,NO,ink);
    label(b,@"Disabled switch",22,193,210,14,NO,muted); [toggle(b,314,189,YES) setEnabled:NO];
    b=card(page,@"Checkboxes",39,392,380,280);
    choice(b,@"Unchecked",24,67,NO,NO);
    choice(b,@"Checked",24,116,NO,YES);
    NSButton *mixed=choice(b,@"Mixed state",24,165,NO,NO);
    [mixed setAllowsMixedState:YES]; [mixed setState:NSMixedState];
    [choice(b,@"Disabled",24,214,NO,NO) setEnabled:NO];
    b=card(page,@"Radio matrix",439,392,380,280);
    NSButtonCell *c=[[[NSButtonCell alloc] init] autorelease]; [c setButtonType:NSRadioButton];
    [c setFont:font(15,NO)];
    NSMatrix *m=[[[NSMatrix alloc] initWithFrame:R(24,65,310,170) mode:NSRadioModeMatrix
        prototype:c numberOfRows:4 numberOfColumns:1] autorelease];
    [m setCellSize:NSMakeSize(310,37)];
    for (int i=0;i<4;i++) [[m cellAtRow:i column:0] setTitle:[items(@"Automatic|Always|Only on Wi-Fi|Never") objectAtIndex:i]];
    [m selectCellAtRow:0 column:0]; [b addSubview:m];
}
- (void)moreText {
    Card *b=card(page,@"Search & suggestions",39,120,380,252);
    label(b,@"Search field",22,60,300,13,YES,muted);
    field(b,[NSSearchField class],@"Lumen",R(24,86,332,35));
    label(b,@"Combo box",22,144,300,13,YES,muted);
    NSComboBox *combo=(id)field(b,[NSComboBox class],@"Inter",R(24,170,332,35));
    [combo addItemsWithObjectValues:items(@"Inter|DejaVu Sans|DejaVu Serif|Monospace")];
    b=card(page,@"Text view",39,392,380,280);
    NSScrollView *sc=scroll(b,R(24,62,332,190));
    NSTextView *text=[[[NSTextView alloc] initWithFrame:(NSRect){NSZeroPoint,[sc contentSize]}] autorelease];
    [text setTextContainerInset:NSMakeSize(8,9)]; [text setFont:font(15,NO)];
    [text setString:@"The quick brown fox jumps over the lazy dog.\n\nEdit this paragraph, select a word or paste a few lines of your own."];
    [text setAllowsUndo:YES]; [sc setDocumentView:text];
    b=card(page,@"Field states",439,392,380,280);
    NSTextField *empty=field(b,[NSTextField class],@"",R(24,66,332,35));
    [[empty cell] setPlaceholderString:@"Type something here…"];
    [field(b,[NSTextField class],@"Read only — select to copy",R(24,126,332,35)) setEditable:NO];
    [field(b,[NSTextField class],@"Disabled",R(24,173,332,35)) setEnabled:NO];
    [NSTokenField setCellClass:[GalleryTokenCell class]];
    field(b,[NSTokenField class],@"Tags, design, native",R(24,223,332,35));
}
- (void)moreSelection {
    Card *b=card(page,@"Color wells",39,120,380,252);
    unsigned swatches[]={0x385ce4,0x8356df,0xd85188,0xf08844,0x15aa89};
    for(int i=0;i<5;i++) {
        NSColorWell *w=add(b,[NSColorWell class],R(24+68*i,68,58,48)); [w setColor:LMRawColor(swatches[i])];
    }
    label(b,@"Click a swatch to open the color panel.",22,147,340,14,NO,muted);
    b=card(page,@"Menus",439,120,380,252);
    label(b,@"Pop-up menu",22,60,300,13,YES,muted);
    popup(b,@"English|Deutsch|Español|Français|Italiano",R(24,86,332,35));
    label(b,@"Pull-down menu",22,144,300,13,YES,muted);
    NSPopUpButton *menu=popup(b,@"Actions|Select all|Clear selection",R(24,170,332,35));
    [menu setPullsDown:YES];
    [menu setTarget:self]; [menu setAction:@selector(selectAction:)];
    b=card(page,@"Date & path",439,392,380,280);
    label(b,@"Date field",22,60,300,13,YES,muted);
    NSDatePicker *d=add(b,[NSDatePicker class],R(24,86,332,35));
    [[d formatter] setDateFormat:@"%Y-%m-%d"]; [d setFont:font(15,NO)];
    [d setDateValue:[NSDate date]]; [d setBezeled:YES];
    label(b,@"Application location",22,148,300,13,YES,muted);
    NSPathControl *p=add(b,[NSPathControl class],R(24,178,332,34));
    [p setURL:[NSURL fileURLWithPath:[[NSBundle mainBundle] bundlePath]]];
}
- (void)selectAction:(NSPopUpButton *)p {
    for (NSView *v in [page subviews]) for (NSView *b in [v subviews])
        if ([b isMemberOfClass:[NSButton class]] && ([[ (NSButton *)b title] isEqual:@"Favorites"] || [[(NSButton *)b title] isEqual:@"Archived"]))
            [(NSButton *)b setState:[p indexOfSelectedItem]==1];
}
- (void)moreIndicators {
    Card *b=card(page,@"Level indicators",39,120,380,252);
    for(int i=0;i<3;i++) {
        NSLevelIndicator *l=add(b,[NSLevelIndicator class],R(24,69+55*i,332,22));
        [[l cell] setLevelIndicatorStyle:i+1]; [l setMaxValue:i==2?5:10];
        [l setWarningValue:8]; [l setCriticalValue:9]; [l setDoubleValue:i==2?4:6];
    }
    b=card(page,@"Activity",439,120,380,252);
    for(int i=0;i<2;i++) {
        NSProgressIndicator *p=add(b,[NSProgressIndicator class],i?R(24,151,32,32):R(24,76,332,18));
        [p setStyle:i?NSProgressIndicatorSpinningStyle:NSProgressIndicatorBarStyle];
        [p setIndeterminate:YES]; [p setUsesThreadedAnimation:NO]; [p startAnimation:nil];
    }
    label(b,@"Loading…",72,157,240,14,NO,muted);
    b=card(page,@"Slider styles",39,392,380,280);
    NSSlider *v=add(b,[NSSlider class],R(41,68,33,169)); [v setDoubleValue:.55];
    NSSlider *dial=add(b,[NSSlider class],R(177,66,64,64));
    [[dial cell] setSliderType:NSCircularSlider]; [dial setDoubleValue:.3];
    NSSlider *ticks=add(b,[NSSlider class],R(115,170,221,45));
    [ticks setNumberOfTickMarks:7]; [ticks setAllowsTickMarkValuesOnly:YES]; [ticks setDoubleValue:.5];
}
- (NSArray *)groups { return items(@"Buttons|Text input|Selection|Indicators|Data views|Containers"); }
- (NSArray *)children:(id)parent {
    if (!parent) return [self groups];
    NSArray *rows=items(@"NSButton,NSSwitch,NSMatrix|NSTextField,NSSecureTextField,NSSearchField,NSComboBox,NSTextView,NSTokenField|NSSegmentedControl,NSPopUpButton,NSColorWell,NSDatePicker,NSPathControl|NSSlider,NSStepper,NSProgressIndicator,NSLevelIndicator|NSTableView,NSOutlineView,NSScrollView,NSBrowser|NSBox,NSSplitView,NSTabView,NSImageView");
    NSUInteger idx=[[self groups] indexOfObject:parent];
    return idx==NSNotFound?[NSArray array]:[[rows objectAtIndex:idx] componentsSeparatedByString:@","];
}
- (NSInteger)numberOfRowsInTableView:(NSTableView *)t { return [[self groups] count]; }
- (id)tableView:(NSTableView *)t objectValueForTableColumn:(NSTableColumn *)c row:(NSInteger)i {
    NSString *s=[[self groups] objectAtIndex:i];
    return [[c identifier] isEqual:@"Group"]?(id)s:[NSNumber numberWithUnsignedInteger:[[self children:s] count]];
}
- (NSInteger)outlineView:(NSOutlineView *)v numberOfChildrenOfItem:(id)item { return [[self children:item] count]; }
- (BOOL)outlineView:(NSOutlineView *)v isItemExpandable:(id)item { return [[self children:item] count]!=0; }
- (id)outlineView:(NSOutlineView *)v child:(NSInteger)i ofItem:(id)item { return [[self children:item] objectAtIndex:i]; }
- (id)outlineView:(NSOutlineView *)v objectValueForTableColumn:(NSTableColumn *)c byItem:(id)item { return item; }
- (NSInteger)browser:(NSBrowser *)b numberOfRowsInColumn:(NSInteger)col {
    return [[self children:col?[[b selectedCellInColumn:0] stringValue]:nil] count];
}
- (void)browser:(NSBrowser *)b willDisplayCell:(NSBrowserCell *)cell atRow:(NSInteger)i column:(NSInteger)col {
    [cell setStringValue:[[self children:col?[[b selectedCellInColumn:0] stringValue]:nil] objectAtIndex:i]];
    [cell setLeaf:col!=0]; [cell setFont:font(14,NO)];
}
- (void)dataViews {
    for (int i=0;i<2;i++) {
        Card *b=card(page,i?@"Outline view":@"Table view",39+400*i,120,380,280);
        NSScrollView *s=scroll(b,R(24,60,332,195));
        NSTableView *t=[[[i?[NSOutlineView class]:[NSTableView class] alloc] initWithFrame:(NSRect){NSZeroPoint,[s contentSize]}] autorelease];
        [t setGridStyleMask:NSTableViewGridNone]; [t setRowHeight:25]; [t setAllowsMultipleSelection:YES];
        for (NSString *key in (i?items(@"Class browser"):items(@"Group|Classes"))) {
            NSTableColumn *c=[[[NSTableColumn alloc] initWithIdentifier:key] autorelease];
            [[c headerCell] setStringValue:key]; [c setWidth:i?305:([key isEqual:@"Group"]?196:106)];
            [[c dataCell] setFont:font(14,NO)]; [c setEditable:NO]; [t addTableColumn:c];
            if(i) [(NSOutlineView *)t setOutlineTableColumn:c];
        }
        [s setDocumentView:t]; [t setDataSource:self]; [t reloadData];
        if(i) [(NSOutlineView *)t expandItem:[(NSOutlineView *)t itemAtRow:0]];
        else [t selectRowIndexes:[NSIndexSet indexSetWithIndex:1] byExtendingSelection:NO];
    }
    Card *b=card(page,@"Column browser",39,420,780,252);
    NSBrowser *browser=add(b,[NSBrowser class],R(24,58,732,170));
    [browser setHasHorizontalScroller:NO]; [browser setTitled:NO]; [browser setMaxVisibleColumns:2]; [browser setMinColumnWidth:265];
    [browser setDelegate:self]; [browser loadColumnZero]; [browser selectRow:0 inColumn:0];
}
- (void)containers {
    Card *b=card(page,@"Tab view",39,120,380,252);
    NSTabView *tabs=add(b,[NSTabView class],R(24,63,332,162));
    for(NSString *name in items(@"General|Display|Sound")) {
        NSTabViewItem *tab=[[[NSTabViewItem alloc] initWithIdentifier:name] autorelease];
        [tab setLabel:name];
        NSView *v=[[[NSView alloc] initWithFrame:R(0,0,290,108)] autorelease];
        choice(v,[name isEqual:@"General"]?@"Auto save":([name isEqual:@"Display"]?@"Show toolbar":@"Play alerts"),23,52,NO,YES);
        [tab setView:v]; [tabs addTabViewItem:tab];
    }
    b=card(page,@"Box & image view",439,120,380,252);
    BOOL themed=[GSTheme theme]==lumen;
    NSBox *box=add(b,themed?[CardBox class]:[NSBox class],R(24,62,332,162)); [box setTitle:@"System artwork"];
    if (themed) { [box setBoxType:NSBoxCustom]; [box setBorderType:NSLineBorder]; [box setBorderWidth:1]; }
    NSImageView *image=add([box contentView],[NSImageView class],R(92,18,110,90));
    [image setImage:[NSApp applicationIconImage]];
    b=card(page,@"Split view",39,392,780,280);
    NSSplitView *split=add(b,[NSSplitView class],R(24,64,732,184)); [split setVertical:YES];
    for (int i=0;i<2;i++) {
        NSView *v=add(split,[NSView class],R(365*i,0,360,184));
        label(v,i?@"Detail":@"Sidebar",16,124,200,16,YES,ink);
        label(v,i?@"The panes resize together.":@"Drag the divider to resize.",16,85,290,14,NO,muted);
    }
    [split adjustSubviews];
}
- (void)openPanel:(NSButton *)b {
    switch([b tag]) {
        case 0: NSRunInformationalAlertPanel(@"Lumen",@"This is a native GNUstep alert.",@"OK",nil,nil); break;
        case 1: [[NSOpenPanel openPanel] runModal]; break;
        case 2: [[NSSavePanel savePanel] runModal]; break;
        case 3: [[NSColorPanel sharedColorPanel] orderFront:nil]; break;
        case 4: [[NSFontManager sharedFontManager] orderFrontFontPanel:nil]; break;
        case 5: [NSApp orderFrontStandardAboutPanel:nil]; break;
    }
}
- (void)panels {
    NSArray *titles=items(@"Alert|Open file|Save file|Colors|Fonts|About");
    NSArray *classes=items(@"NSAlert|NSOpenPanel|NSSavePanel|NSColorPanel|NSFontPanel|NSApplication");
    for(int i=0;i<6;i++) {
        Card *b=card(page,[titles objectAtIndex:i],39+400*(i%2),120+188*(i/2),380,168);
        label(b,[classes objectAtIndex:i],22,55,330,14,NO,muted);
        [button(b,@"Show panel",R(24,99,140,35),self,@selector(openPanel:)) setTag:i];
    }
}
- (void)show:(id)sender {
    if ([sender isKindOfClass:[SidebarButton class]] || [sender isKindOfClass:[NSMenuItem class]]) current=[sender tag];
    [window makeFirstResponder:window];
    for (NSView *card in [page subviews]) for (NSView *v in [card subviews])
        if ([v isKindOfClass:[NSProgressIndicator class]]) [(NSProgressIndicator *)v stopAnimation:nil];
    [page removeFromSuperview];
    for (NSView *v in [root subviews]) if ([v isKindOfClass:[SidebarButton class]])
        [(NSButton *)v setState:[v tag]==current];
    page=add(root,[Canvas class],R(222,0,858,716));
    label(page,current?[names objectAtIndex:current]:@"Control gallery",36,28,600,29,YES,ink);
    NSArray *sub=items(@"Explore native GNUstep controls in action.|Push buttons, switches and button states.|Single-line fields, search and rich text.|Choose one option or combine several.|Adjust values and track activity.|Browse and select rows.|Organize content into groups and tabs.|Try native system dialogs.|Copy files and text between applications.");
    label(page,[sub objectAtIndex:current],37,73,630,15,NO,muted);
    button(page,@"Reset",R(731,44,89,34),self,@selector(show:));
    if (!current || current==1) [self actions:card(page,@"Buttons & switches",39,120,380,252)];
    if (!current || current==2) [self fields:card(page,@"Text fields",439,120,380,252)];
    if (!current || current==3) [self choices:card(page,@"Selection",39,392,380,280)];
    if (!current || current==4) [self meters:card(page,@"Sliders & progress",439,392,380,280)];

    switch(current) {
        case 1: [self moreButtons]; break;
        case 2: [self moreText]; break;
        case 3: [self moreSelection]; break;
        case 4: [self moreIndicators]; break;
        case 5: [self dataViews]; break;
        case 6: [self containers]; break;
        case 7: [self panels]; break;
        case 8: dragPage(page); break;
    }
    [root setNeedsDisplay:YES];
    if (getenv("LUMEN_TEST")) NSLog(@"Page %ld %@", (long)current,[[GSTheme theme] name]);
}
@end
int main(void) {
    NSAutoreleasePool *pool=[NSAutoreleasePool new];
    [[NSUserDefaults standardUserDefaults] registerDefaults:[NSDictionary dictionaryWithObject:@"YES" forKey:@"GSSuppressAppIcon"]];
    [NSApplication sharedApplication];
    Gallery *app=[Gallery new]; [NSApp setDelegate:app]; [NSApp run];
    [app release]; [pool drain]; return 0;
}
