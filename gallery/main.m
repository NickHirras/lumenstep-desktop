// SPDX-License-Identifier: GPL-2.0-or-later
#import <AppKit/AppKit.h>
#import "../kit/LumenKit.h"
#import "../kit/LumenNavigation.h"
#import "../kit/LumenViewport.h"
#import "../kit/LumenUtility.inc"
#import "../kit/LumenMenu.h"
#import "../kit/LumenForm.inc"
#import "../kit/LumenChoice.h"
#import "../kit/LumenArchive.h"
#import "../kit/LumenReader.inc"
#import "../kit/LumenProgress.inc"
#import "../kit/LumenBar.inc"
#import "../kit/LumenFloating.inc"
#import "../kit/LumenSegments.inc"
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
        case navActive: n=p.ink; break;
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
        case selected: n=LMSelectionOnSurface(&p,p.sidebarBg,YES); break;
        case pressed: n=p.track; break;
        case markSoft: n=LMMixHex(p.accentFill,0xffffff,.4); break;
        case teal: n=p.success; break;
        case tealSoft: n=LMMixHex(p.controlBg,p.success,LMOpacityPressed); break;
    }
    return LMRawColor(n);
}
static NSFont *font(int size, BOOL bold) {
    return LMFont(size,bold);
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
        "3 3 17 3 17 17 3 17 3 3|6 7 14 7|6 10 14 10|6 13 10 13",
        "2 4 8 4 10 6 12 4 18 4 18 16 12 16 10 18 8 16 2 16 2 4|10 6 10 18",
        "2 4 18 4 18 16 2 16 2 4|5 4 5 12 15 12 15 4|8 8 12 8",
        "2 4 9 4 9 11 2 11 2 4|9 7 16 7 16 14 9 14 9 7|5 11 5 17 12 17 12 14",
        "2 16 4 16 6 13 8 7 10 4 13 3 18 3|2 8 3 8|10 15 18 15",
    };
    [NSGraphicsContext saveGraphicsState];
    NSAffineTransform *tr=[NSAffineTransform transform];
    [tr translateXBy:x yBy:y]; [tr concat];
    stroke(paths[i],c,LMStrokeIcon);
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
}
@end

@interface Library : Canvas {
    LMSpring position;
    NSTimeInterval requested;
    BOOL hasSelection;
}
- (void)selectRow:(NSView *)row;
@end
@implementation Library
- (void)selectRow:(NSView *)row {
    LMSpringTargetSpatial(&position, NSMinY([row frame]), LMMotionNow(), LMSpringSpatialDefault, 0.25,
        !hasSelection || LMReducedMotion() || [self isHiddenOrHasHiddenAncestor]);
    hasSelection=YES;
    [self setNeedsDisplay:YES];
}
- (void)drawRect:(NSRect)dirty {
    CGFloat width=NSWidth([self bounds]);
    fill([self bounds],0,sidebar);
    fill(R(width-1,0,1,NSHeight([self bounds])),0,line);
    fill(R(20,658,width-40,1),0,line);
    if (hasSelection) {
        if (LMSpringAdvance(&position, LMMotionNow())) LMRequestFrame(self,&requested);
        if ([[self window] isKeyWindow])
            fill(R(6,position.value+6,LMStrokeFocus,LMSizeRow-12),1,accent);
    }
    [NSGraphicsContext saveGraphicsState];
    NSAffineTransform *tr=[NSAffineTransform transform]; [tr translateXBy:39 yBy:44]; [tr concat];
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
    NSRect b=[self bounds];
    BOOL key=[[self window] isKeyWindow];
    if (active || [[self cell] isHighlighted]) {
        LMPalette p=colors();
        unsigned wash=LMSelectionOnSurface(&p,p.sidebarBg,key);
        if ([[self cell] isHighlighted]) wash=LMMixHex(p.sidebarBg,p.ink,LMOpacityPressed);
        [LMRawColor(wash) setFill];
        [[NSBezierPath bezierPathWithRoundedRect:b xRadius:LMRadiusSelection yRadius:LMRadiusSelection] fill];

    }
    if ([[self window] firstResponder]==self && key) {
        [color(accent) setStroke];
        NSBezierPath *ring=[NSBezierPath bezierPathWithRoundedRect:NSInsetRect(b,1,1)
            xRadius:LMRadiusSelection yRadius:LMRadiusSelection];
        [ring setLineWidth:LMStrokeFocus]; [ring stroke];
    }
    icon([self tag],12,8,active && key?accent:c);
    [[self title] drawAtPoint:P(44,9) withAttributes:attrs(LMTypeLabelSize,active,c)];
}
@end
@interface Card : NSView {
@public
    NSRect sampleFrame;
    NSArray *originals;
}
@end
@implementation Card
- (void)dealloc { [originals release]; [super dealloc]; }
// Recalculate from the original frames so a round trip through compact width
// cannot gradually move controls or reset the values being demonstrated.
- (void)fitSample:(NSRect)rect {
    NSArray *views=[self subviews];
    if (!originals) {
        NSMutableArray *values=[NSMutableArray array];
        for (NSView *v in views) [values addObject:[NSValue valueWithRect:[v frame]]];
        originals=[values copy];
    }
    [self setFrame:rect];
    CGFloat width=NSWidth(rect);
    CGFloat delta=width-NSWidth(sampleFrame);
    for (NSUInteger i=0;i<[views count] && i<[originals count];i++) {
        NSView *v=[views objectAtIndex:i];
        NSRect r=[[originals objectAtIndex:i] rectValue];
        if (NSWidth(r)>=300 || ([v isKindOfClass:[NSSlider class]] && NSWidth(r)>200)) r.size.width+=delta;
        else if ((![v isKindOfClass:[NSButton class]] || !sel_isEqual([(NSButton *)v action],@selector(clicked:))) && ![v isKindOfClass:[LMSplitButton class]] && ![v isKindOfClass:[LMButtonGroup class]] && NSMaxX(r)>NSWidth(sampleFrame)-70 && NSWidth(r)<120) r.origin.x+=delta;
        else if (NSWidth(r)==155 || NSWidth(r)==170 || NSWidth(r)==144) {
            r.size.width+=delta/2;
            if (NSMinX(r)>150) r.origin.x+=delta/2;
        }
        if ([v isKindOfClass:[NSColorWell class]]) {
            r.origin.x=16+(i-1)*(width-24)/5;
            r.size.width=(width-24)/5-8;
        }
        if ([v isKindOfClass:[NSSegmentedControl class]]) {
            for (int k=0;k<3;k++) [(NSSegmentedControl *)v setWidth:NSWidth(r)/3 forSegment:k];
        }
        if ([v isKindOfClass:[NSButton class]] && sel_isEqual([(NSButton *)v action],@selector(clicked:))) {
            r.size.width+=delta/3;
            r.origin.x+=(i-1)*delta/3;
        }
        [v setFrame:r];
    }
}
- (NSComparisonResult)comparePosition:(Card *)other {
    NSRect a=sampleFrame,b=other->sampleFrame;
    if (NSMinY(a)!=NSMinY(b)) return NSMinY(a)<NSMinY(b)?NSOrderedAscending:NSOrderedDescending;
    return NSMinX(a)<NSMinX(b)?NSOrderedAscending:NSOrderedDescending;
}
- (BOOL)isFlipped { return YES; }
- (void)drawRect:(NSRect)dirty {
    CGFloat w=NSWidth([self bounds]);
    fill(R(21,0,w-42,LMStrokeRule),0,line);
    fill(R(21,0,LMSizeIcon,LMStrokeFocus),1,accentFill);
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
    b->sampleFrame=[b frame];
    label(b,s,21,19,w-42,LMTypeHeadingSize,YES,ink);
    return b;
}

static NSButton *choice(NSView *v,NSString *s,int x,int y,BOOL radio,BOOL on);
@interface FloatingSpecimen : Card {
    LMFloatingAction *composeFab;
    LMFloatingAction *tonalFab;
    LMFloatingAction *menuFab;
    LMFloatingBar *contextBar;
    NSButton *collapseToggle;
    NSTextField *floatNote;
}
- (void)buildWithOwner:(id)owner;
@end
@implementation FloatingSpecimen
- (void)buildWithOwner:(id)owner {
    sampleFrame=[self frame];
    label(self,@"Floating actions & contextual toolbar",21,19,738,LMTypeHeadingSize,YES,ink);
    label(self,@"Reserve a single floating creation action for collection stages; use a floating pill bar for transient canvas or reader tools.",22,52,732,13,NO,muted);

    composeFab=[[[LMFloatingAction alloc] initWithFrame:NSZeroRect title:@"Compose" icon:LMIconEdit target:owner action:@selector(floatingTriggered:)] autorelease];
    [composeFab setCommand:@"Compose"];
    [self addSubview:composeFab];

    tonalFab=[[[LMFloatingAction alloc] initWithFrame:NSZeroRect title:@"New event" icon:LMIconCalendar target:owner action:@selector(floatingTriggered:)] autorelease];
    [tonalFab setTonal:YES];
    [tonalFab setCommand:@"New event"];
    [self addSubview:tonalFab];

    menuFab=[[[LMFloatingAction alloc] initWithFrame:NSZeroRect title:@"" icon:LMIconPlus target:nil action:NULL] autorelease];
    [menuFab setCommand:@"Create item"];
    [menuFab addMenuItemWithTitle:@"New note" icon:LMIconEdit target:owner action:@selector(floatingMenuPicked:)];
    [menuFab addMenuItemWithTitle:@"New folder" icon:LMIconFolder target:owner action:@selector(floatingMenuPicked:)];
    [menuFab addMenuItemWithTitle:@"New document" icon:LMIconDocument target:owner action:@selector(floatingMenuPicked:)];
    [self addSubview:menuFab];

    collapseToggle=choice(self,@"Collapse on scroll",24,150,NO,NO);
    [collapseToggle setFrameSize:NSMakeSize(176,28)];
    [collapseToggle setTarget:self];
    [collapseToggle setAction:@selector(toggleCollapse:)];

    contextBar=[[[LMFloatingBar alloc] initWithFrame:NSZeroRect] autorelease];
    [contextBar setBarLabel:@"Reader tools"];
    [contextBar addItemWithTitle:@"Search" icon:LMIconSearch command:@"Search" target:owner action:@selector(floatingTriggered:)];
    [contextBar addToggleWithTitle:@"Tag" icon:LMIconTag command:@"Tag" selected:YES target:owner action:@selector(floatingTriggered:)];
    [contextBar addSeparator];
    [contextBar addItemWithTitle:@"" icon:LMIconSend command:@"Share" target:owner action:@selector(floatingTriggered:)];
    [contextBar addItemWithTitle:@"" icon:LMIconInfo command:@"Details" target:owner action:@selector(floatingTriggered:)];
    [self addSubview:contextBar];

    floatNote=label(self,@"Click + to fan out the upward FAB menu, or toggle scroll collapse.",22,198,732,13,NO,accent);
}
- (void)toggleCollapse:(NSButton *)sender {
    BOOL c=([sender state]==NSOnState);
    [composeFab setCollapsed:c animated:YES];
    [tonalFab setCollapsed:c animated:YES];
    [self fitSample:[self frame]];
}
- (void)setStatusText:(NSString *)msg {
    [floatNote setStringValue:msg];
}
- (void)fitSample:(NSRect)rect {
    [self setFrame:rect];
    CGFloat w=NSWidth(rect);
    BOOL wide=(w>=640);
    NSSize s1=[composeFab fittingSize];
    NSSize s2=[tonalFab fittingSize];
    NSSize s3=[menuFab fittingSize];
    [composeFab setFrame:R(24,88,s1.width,s1.height)];
    [tonalFab setFrame:R(24+s1.width+12,88,s2.width,s2.height)];
    [menuFab setFrame:R(24+s1.width+12+s2.width+12,88,s3.width,s3.height)];
    [collapseToggle setFrame:R(24,148,180,28)];
    NSSize barSz=[contextBar fittingSize];
    if (wide) {
        CGFloat bw=MIN(barSz.width,MAX(180,w-400));
        [contextBar setFrame:R(w-24-bw,90,bw,barSz.height)];
        [floatNote setFrame:R(22,194,w-44,22)];
    } else {
        CGFloat bw=MIN(barSz.width,MAX(180,w-48));
        [contextBar setFrame:R(24,184,bw,barSz.height)];
        [floatNote setFrame:R(22,232,w-44,22)];
    }
}
@end

static NSArray *items(NSString *s);
@interface TypographySpecimen : Card {
    LMButtonGroup *jitterGroup;
    LMSegments *jitterSegs;
}
- (void)build;
@end
@implementation TypographySpecimen
- (void)build {
    sampleFrame=[self frame];
    label(self,@"Typography & optical hierarchy",21,19,738,LMTypeHeadingSize,YES,ink);
    jitterGroup=[[[LMButtonGroup alloc] initWithFrame:R(426,80,330,LMSizeControl)
        labels:items(@"Bold|Italic|Mono|Code") target:nil action:NULL] autorelease];
    [jitterGroup setGroupLabel:@"Zero-jitter formatting toggles"];
    [jitterGroup setOutlined:YES];
    [jitterGroup setToggleable:YES];
    [jitterGroup setEqualWidths:NO];
    [jitterGroup setFont:LMFontWeight(LMTypeActionSize,LMTypeRegularWeight)];
    [jitterGroup setSelected:YES atIndex:0];
    [jitterGroup setSelected:YES atIndex:2];
    [self addSubview:jitterGroup];

    jitterSegs=[[[LMSegments alloc] initWithFrame:R(426,120,330,LMSizeControl)
        labels:items(@"Day|Week|Month") target:nil action:NULL] autorelease];
    [jitterSegs setSegmentFont:LMFontWeight(LMTypeActionSize,LMTypeRegularWeight)];
    [jitterSegs setSelectedIndex:1];
    [self addSubview:jitterSegs];
}
- (void)fitSample:(NSRect)rect {
    [self setFrame:rect];
    CGFloat w=NSWidth(rect);
    BOOL wide=(w>=620);
    if (wide) {
        CGFloat rightX=floor(w*0.546);
        CGFloat rightW=MAX(200,w-rightX-24);
        [jitterGroup setFrame:R(rightX,80,rightW,LMSizeControl)];
        [jitterSegs setFrame:R(rightX,120,rightW,LMSizeControl)];
    } else {
        CGFloat inner=MAX(180,w-48);
        [jitterGroup setFrame:R(24,296,inner,LMSizeControl)];
        [jitterSegs setFrame:R(24,336,inner,LMSizeControl)];
    }
    [self setNeedsDisplay:YES];
}
- (void)drawRect:(NSRect)dirty {
    [super drawRect:dirty];
    CGFloat w=NSWidth([self bounds]);
    BOOL wide=(w>=620);
    NSDictionary *capAttrs=[NSDictionary dictionaryWithObjectsAndKeys:
        LMFontWeight(LMTypeCaptionSize,LMTypeSemiBoldWeight),NSFontAttributeName,
        color(muted),NSForegroundColorAttributeName,nil];
    NSDictionary *dispAttrs=[NSDictionary dictionaryWithObjectsAndKeys:
        LMFontWeight(LMTypeDisplaySize,LMTypeSemiBoldWeight),NSFontAttributeName,
        color(ink),NSForegroundColorAttributeName,nil];
    NSDictionary *titleAttrs=[NSDictionary dictionaryWithObjectsAndKeys:
        LMFontWeight(LMTypeTitleSize,LMTypeSemiBoldWeight),NSFontAttributeName,
        color(ink),NSForegroundColorAttributeName,nil];
    NSDictionary *metaAttrs=[NSDictionary dictionaryWithObjectsAndKeys:
        LMFontWeight(LMTypeCaptionSize,LMTypeRegularWeight),NSFontAttributeName,
        color(muted),NSForegroundColorAttributeName,nil];
    NSDictionary *w400=[NSDictionary dictionaryWithObjectsAndKeys:
        LMFontWeight(LMTypeLabelSize,LMTypeRegularWeight),NSFontAttributeName,
        color(ink),NSForegroundColorAttributeName,nil];
    NSDictionary *w500=[NSDictionary dictionaryWithObjectsAndKeys:
        LMFontWeight(LMTypeLabelSize,LMTypeMediumWeight),NSFontAttributeName,
        color(navInk),NSForegroundColorAttributeName,nil];
    NSDictionary *w600=[NSDictionary dictionaryWithObjectsAndKeys:
        LMFontWeight(LMTypeLabelSize,LMTypeSemiBoldWeight),NSFontAttributeName,
        color(accent),NSForegroundColorAttributeName,nil];
    NSDictionary *numLarge=[NSDictionary dictionaryWithObjectsAndKeys:
        LMFontWeight(LMTypeTitleSize,LMTypeSemiBoldWeight),NSFontAttributeName,
        color(ink),NSForegroundColorAttributeName,nil];
    NSDictionary *numPct=[NSDictionary dictionaryWithObjectsAndKeys:
        LMFontWeight(LMTypeActionSize,LMTypeSemiBoldWeight),NSFontAttributeName,
        color(accent),NSForegroundColorAttributeName,nil];

    [@"DISPLAY (≥ 20 pt · Google Sans Flex)" drawAtPoint:P(24,58) withAttributes:capAttrs];
    [@"Aa 52" drawAtPoint:P(24,74) withAttributes:dispAttrs];
    if (wide) [@"52 / 64 · SemiBold" drawAtPoint:P(204,104) withAttributes:metaAttrs];
    [[NSString stringWithFormat:@"Title %d · Display", LMTypeTitleSize] drawAtPoint:P(24,142) withAttributes:titleAttrs];
    [@"UI WEIGHTS (< 20 pt · Google Sans Flex)" drawAtPoint:P(24,186) withAttributes:capAttrs];
    [@"400 Regular · Resting labels and body text" drawAtPoint:P(24,208) withAttributes:w400];
    [@"500 Medium · Hover and subtle emphasis" drawAtPoint:P(24,232) withAttributes:w500];
    [@"600 SemiBold · Active tabs and primary actions" drawAtPoint:P(24,256) withAttributes:w600];

    CGFloat rightX=wide?floor(w*0.546):24;
    CGFloat rightW=wide?MAX(200,w-rightX-24):MAX(180,w-48);
    CGFloat zY=wide?58:276;
    CGFloat numY=wide?166:380;
    if (wide) fill(R(rightX-20,60,LMStrokeRule,210),0,line);

    [@"ZERO-JITTER SELECTION (0.0 pt shift)" drawAtPoint:P(rightX,zY) withAttributes:capAttrs];
    [@"TABULAR LIVE NUMERALS (Uniform 0–9)" drawAtPoint:P(rightX,numY) withAttributes:capAttrs];

    NSRect wellRect=R(rightX,numY+22,rightW,82);
    fill(wellRect,LMRadiusControl,well);
    CGFloat pad=14;
    CGFloat row1Y=NSMinY(wellRect)+9;
    CGFloat row2Y=NSMinY(wellRect)+47;
    [@"ELAPSED" drawAtPoint:P(NSMinX(wellRect)+pad,row1Y+9) withAttributes:capAttrs];
    [@"TOTAL" drawAtPoint:P(NSMinX(wellRect)+pad,row2Y+9) withAttributes:capAttrs];
    CGFloat numX=NSMinX(wellRect)+pad+80;
    LMDrawTabularString(@"11:11.1",P(numX,row1Y),numLarge);
    LMDrawTabularString(@"88:88.8",P(numX,row2Y),numLarge);
    CGFloat trailX=NSMaxX(wellRect)-pad;
    NSSize p11=LMMeasureTabularString(@"11%",numPct);
    NSSize p88=LMMeasureTabularString(@"88%",numPct);
    LMDrawTabularString(@"11%",P(trailX-ceil(p11.width),row1Y+7),numPct);
    LMDrawTabularString(@"88%",P(trailX-ceil(p88.width),row2Y+7),numPct);
    fill(R(NSMinX(wellRect)+pad,NSMinY(wellRect)+41,NSWidth(wellRect)-2*pad,LMStrokeRule),0,line);
}
@end
static NSTextField *field(NSView *v, Class cls, NSString *s, NSRect r) {
    NSTextField *t=add(v,cls,r);
    [t setFont:font(15,NO)]; [t setStringValue:s];
    return t;
}
static NSButton *button(NSView *v,NSString *s,NSRect r,id target,SEL action) {
    NSButton *b=add(v,[NSButton class],r);
    [b setTitle:s]; [b setFont:font(LMTypeActionSize,YES)]; [b setTarget:target]; [b setAction:action];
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
    NSScrollView *s=add(v,[LMScrollView class],r);
    [s setAutohidesScrollers:YES]; [s setHasVerticalScroller:YES]; [s setBorderType:NSBezelBorder]; return s;
}
#import "DragDrop.inc"
#import "Palette.inc"
#import "Motion.inc"
@interface Gallery : NSObject <LMFormDelegate> {
    NSWindow *window;
    Canvas *root, *page;
    Library *library;
    LMViewport *libraryScroll;
    NSScrollView *scrollPage;
    NSArray *names;
    NSInteger current;
    CGFloat header;
    BOOL showingLibrary, layingOut;
    NSTextField *heading, *subtitle, *status, *splitStatus, *percent, *quantity;
    NSButton *reset, *back;
    NSProgressIndicator *progress;
    LMProgress *wavyMeter, *ringMeter;
    NSSlider *slider;
    NSStepper *stepper;
    LMForm *form;
    LMReader *reader;
    LMReview *review;
    NSView *sample;
    NSButton *narrow, *large, *mirror;
    NSTextField *dimensions;
}
- (void)show:(id)sender;
- (void)reflow;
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
    names=[items(@"Overview|Buttons|Text input|Selection|Indicators|Data views|Containers|Panels|Drag & drop|Forms|Reader|Sheets|Colors|Motion") retain];
    if (getenv("LUMEN_DESKTOP")) {
        NSMenu *pages=LMUtilityMenu(@"Controls",@"View",YES);
        for (NSInteger i=0;i<[names count];i++) {
            id item=[pages addItemWithTitle:[names objectAtIndex:i] action:@selector(show:) keyEquivalent:@""];
            [item setTarget:self];
            [item setTag:i];
        }
    }
    BOOL unified=[LMHeaderClass() respondsToSelector:@selector(attachTo:title:)];
    header=unified?LMSizeHeader:0;
    NSRect bounds=R(0,0,1080,716+header);
    window=[[LMUtilityWindow alloc] initWithContentRect:bounds
        styleMask:NSTitledWindowMask|NSClosableWindowMask|NSMiniaturizableWindowMask|NSResizableWindowMask
        backing:NSBackingStoreBuffered defer:NO];
    [window setTitle:@"Lumen — GNUstep Control Gallery"];
    [window setDelegate:(id)self];
    [window setContentMinSize:NSMakeSize(LMLayoutCompactMin,320)];
    [window setAcceptsMouseMovedEvents:YES];
    root=[[[Canvas alloc] initWithFrame:bounds] autorelease];
    [window setContentView:root];
    if (unified) [LMHeaderClass() attachTo:root title:@"Controls"];
    library=[[[Library alloc] initWithFrame:R(0,0,LMLayoutNavigationInitial,716)] autorelease];
    libraryScroll=[[[LMViewport alloc] initWithSurface:library minimum:NSMakeSize(LMLayoutNavigationMin,716) limit:0] autorelease];
    [root addSubview:libraryScroll];
    label(library,@"LumenKit",65,28,155,LMTypeTitleSize,YES,ink);
    label(library,@"CONTROLS",25,82,156,LMTypeCaptionSize,YES,muted);
    label(library,@"WORKFLOWS",25,447,156,LMTypeCaptionSize,YES,muted);
    for (int i=0;i<[names count];i++) {
        SidebarButton *b=add(library,[SidebarButton class],R(12,(i<9?110:150)+i*LMSizeRow,199,LMSizeRow));
        [b setAutoresizingMask:NSViewWidthSizable];
        [b setTitle:[names objectAtIndex:i]]; [b setBordered:NO]; [b setTag:i];
        [b setTarget:self]; [b setAction:@selector(show:)];
    }
    label(library,@"Lumen theme",22,674,124,14,YES,ink);
    NSSwitch *sw=toggle(library,155,671,YES);
    [sw setTarget:self]; [sw setAction:@selector(changeTheme:)];
    back=button(root,@"All controls",NSZeroRect,self,@selector(openLibrary:));
    scrollPage=add(root,[LMScrollView class],NSZeroRect);
    [scrollPage setBorderType:NSNoBorder]; [scrollPage setDrawsBackground:NO];
    [[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(focusMoved:)
        name:@"LumenKeyboardFocus" object:nil];
    [[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(appearanceChanged:)
        name:LMAppearanceDidChangeNotification object:nil];
    [self show:nil]; [window center]; [window makeKeyAndOrderFront:nil];
    [NSApp activateIgnoringOtherApps:YES];
}
// GNUstep's own indicators go on turning in a window nobody looks at.
- (void)focusMoved:(NSNotification *)note {
    BOOL here=[[note object] integerValue]!=0;
    for (NSView *box in [page subviews]) for (NSView *v in [box subviews])
        if ([v isKindOfClass:[NSProgressIndicator class]] && [(NSProgressIndicator *)v isIndeterminate]) {
            if (here) [(NSProgressIndicator *)v startAnimation:nil]; else [(NSProgressIndicator *)v stopAnimation:nil];
        }
}
- (void)windowDidBecomeKey:(NSNotification *)note { [library setNeedsDisplay:YES]; }
- (void)windowDidResignKey:(NSNotification *)note { [library setNeedsDisplay:YES]; }
- (void)adjustTallPage {
    if (!page || sample || !scrollPage) return;
    CGFloat bottom=716;
    for (NSView *v in [page subviews])
        if ([v isKindOfClass:[Card class]])
            bottom=MAX(bottom,NSMaxY([v frame])+LMSpace6);
    if (bottom<=716) return;
    BOOL vertical=NSHeight([scrollPage bounds])<bottom;
    if (vertical!=[scrollPage hasVerticalScroller]) {
        [scrollPage setHasVerticalScroller:vertical];
        [scrollPage tile];
    }
    CGFloat width=[scrollPage contentSize].width;
    if (NSHeight([page frame])<bottom)
        [page setFrameSize:NSMakeSize(MAX(width,NSWidth([page frame])),bottom)];
}
- (void)windowDidResize:(NSNotification *)note { [self reflow]; [self adjustTallPage]; }
- (BOOL)windowShouldClose:(id)sender {
    if (!review) return YES;
    [review cancel:self];
    return NO;
}
- (void)openLibrary:(id)sender {
    showingLibrary=YES;
    [self reflow];
    for (NSView *v in [library subviews]) {
        if ([v isKindOfClass:[SidebarButton class]] && [v tag]==current) {
            [window makeFirstResponder:v];
            [v scrollRectToVisible:[v bounds]];
        }
    }
    if (getenv("LUMEN_TEST")) NSLog(@"Library from %ld",(long)current);
}
- (id)lumenNavigationIdentity { return [names objectAtIndex:current]; }
- (NSString *)lumenNavigationTitle:(NSInteger)direction at:(NSPoint)point {
    if (review) return nil;
    if (direction==LMNavigateBack && ![back isHidden]) return @"All controls";
    if (direction==LMNavigateForward && showingLibrary && [scrollPage isHidden])
        return [names objectAtIndex:current];
    return nil;
}
- (void)resumePage {
    // The samples and their scroll position are still live behind the library.
    showingLibrary=NO;
    [self reflow];
    [self adjustTallPage];
    [window makeFirstResponder:back];
    if (getenv("LUMEN_TEST")) NSLog(@"Resumed %ld",(long)current);
}
- (void)lumenNavigate:(NSInteger)direction at:(NSPoint)point {
    if (![self lumenNavigationTitle:direction at:point]) return;
    if (direction==LMNavigateBack) [self openLibrary:nil];
    else [self resumePage];
}
- (void)appearanceChanged:(NSNotification *)note {
    recolorLabels(root);
    for (NSView *v in [page subviews]) {
        if ([v isKindOfClass:[PaletteGroup class]]) [(PaletteGroup *)v refresh];
        else if ([v isKindOfClass:[TypographySpecimen class]]) [v setNeedsDisplay:YES];
        else if ([v isKindOfClass:[FloatingSpecimen class]]) [v setNeedsDisplay:YES];
        for (NSView *sub in [v subviews]) {
            if ([sub isKindOfClass:[LMSplitButton class]]) [(LMSplitButton *)sub refreshAppearance];
            else if ([sub isKindOfClass:[LMButtonGroup class]]) [(LMButtonGroup *)sub refreshAppearance];
            else if ([sub isKindOfClass:[LMFloatingBar class]]) [(LMFloatingBar *)sub refreshAppearance];
            else if ([sub isKindOfClass:[LMSegments class]]) [sub setNeedsDisplay:YES];
        }
    }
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
    [wavyMeter setCompleted:(NSUInteger)MAX(0, [s intValue]) total:100 label:@"Volume progress"];
    [ringMeter setCompleted:(NSUInteger)MAX(0, [s intValue]) total:100 label:@"Circular progress"];
    if (getenv("LUMEN_TEST")) NSLog(@"Volume %d",[s intValue]);
}
- (void)step:(NSStepper *)s { [quantity setIntValue:[s intValue]]; if (getenv("LUMEN_TEST")) NSLog(@"Copies %d",[s intValue]); }
- (void)actions:(NSView *)v {
    NSButton *primary=button(v,@"Primary",R(24,64,104,36),self,@selector(clicked:));
    [primary setKeyEquivalent:@"\r"]; [primary setImagePosition:NSNoImage];
    button(v,@"Secondary",R(138,64,114,36),self,@selector(clicked:));
    [button(v,@"Disabled",R(262,64,94,36),self,@selector(clicked:)) setEnabled:NO];
    label(v,@"Notifications",22,127,190,15,NO,ink); toggle(v,313,125,YES);
    label(v,@"Automatic updates",22,173,220,15,NO,ink); toggle(v,313,171,NO);
    status=label(v,@"",22,212,330,13,NO,accent);
}
- (void)controlTextDidChange:(NSNotification *)n {
    if (getenv("LUMEN_TEST") && [[(NSTextField *)[n object] stringValue] hasSuffix:@"Demo"]) NSLog(@"Edited name");
}
- (void)fields:(NSView *)v {
    NSTextField *title=label(v,@"Display name",22,60,300,13,YES,muted);
    LMLabeledField *name=(id)field(v,[LMLabeledField class],@"Alex Morgan",R(24,86,332,35));
    [name setFieldLabel:title];
    [name setLeadingIcon:LMIconPerson];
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
    wavyMeter=add(v,[LMProgress class],R(24,167,292,LMSizeProgressHeight));
    [wavyMeter setWavy:YES];
    ringMeter=add(v,[LMProgress class],R(328,159,28,28));
    [ringMeter setStyle:LMProgressStyleCircular];
    [ringMeter setWavy:YES];
    progress=add(v,[NSProgressIndicator class],R(24,185,292,6));
    [progress setIndeterminate:NO]; [progress setMaxValue:100]; [progress setHidden:YES];
    [self moveSlider:slider];
    label(v,@"Copies",22,216,180,14,YES,ink);
    quantity=label(v,@"3",262,214,54,16,YES,ink); [quantity setAlignment:NSRightTextAlignment];
    stepper=add(v,[NSStepper class],R(330,206,26,36));
    [stepper setMinValue:1]; [stepper setMaxValue:99]; [stepper setIntValue:3];
    [stepper setTarget:self]; [stepper setAction:@selector(step:)];
}
- (void)splitAction:(id)sender {
    NSString *name = [sender isKindOfClass:[NSMenuItem class]] ? [(NSMenuItem *)sender title] :
                     ([sender isKindOfClass:[NSButton class]] ? [(NSButton *)sender title] : @"Split");
    if (getenv("LUMEN_TEST")) NSLog(@"Split %@", name);
    [splitStatus setStringValue:[NSString stringWithFormat:@"Split action: %@", name]];
}
- (void)groupChanged:(LMButtonGroup *)group {
    NSInteger idx = [group activatedIndex];
    NSString *name = (idx >= 0) ? [[group buttonAtIndex:(NSUInteger)idx] title] : @"";
    if ([group isToggleable]) {
        NSMutableArray *active = [NSMutableArray array];
        NSIndexSet *sel = [group selectedIndexes];
        for (NSUInteger i = [sel firstIndex]; i != NSNotFound; i = [sel indexGreaterThanIndex:i]) {
            [active addObject:[[group buttonAtIndex:i] title]];
        }
        NSString *summary = [active count] ? [active componentsJoinedByString:@", "] : @"None";
        if (getenv("LUMEN_TEST")) NSLog(@"Group toggles: %@", summary);
        [splitStatus setStringValue:[NSString stringWithFormat:@"Active: %@", summary]];
    } else {
        if (getenv("LUMEN_TEST")) NSLog(@"Group action: %@", name);
        [splitStatus setStringValue:[NSString stringWithFormat:@"Action: %@", name]];
    }
}
- (NSMenu *)makeSplitMenu:(NSString *)title items:(NSString *)list {
    NSMenu *menu = [[[NSMenu alloc] initWithTitle:title] autorelease];
    for (NSString *labelText in items(list)) {
        NSMenuItem *item = [menu addItemWithTitle:labelText action:@selector(splitAction:) keyEquivalent:@""];
        [item setTarget:self];
    }
    return menu;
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

    b=card(page,@"Checkboxes & radios",39,392,380,280);
    NSButton *cb0=choice(b,@"Unchecked",24,67,NO,NO); [cb0 setFrameSize:NSMakeSize(160,28)];
    NSButton *cb1=choice(b,@"Checked",24,116,NO,YES); [cb1 setFrameSize:NSMakeSize(160,28)];
    NSButton *mixed=choice(b,@"Mixed state",24,165,NO,NO); [mixed setFrameSize:NSMakeSize(160,28)];
    [mixed setAllowsMixedState:YES]; [mixed setState:NSMixedState];
    NSButton *cb3=choice(b,@"Disabled",24,214,NO,NO); [cb3 setFrameSize:NSMakeSize(160,28)]; [cb3 setEnabled:NO];
    NSButtonCell *c=[[[NSButtonCell alloc] init] autorelease]; [c setButtonType:NSRadioButton];
    [c setFont:font(14,NO)];
    NSMatrix *m=[[[NSMatrix alloc] initWithFrame:R(198,65,160,176) mode:NSRadioModeMatrix
        prototype:c numberOfRows:4 numberOfColumns:1] autorelease];
    [m setCellSize:NSMakeSize(160,40)];
    for (int i=0;i<4;i++) [[m cellAtRow:i column:0] setTitle:[items(@"Automatic|Always|On Wi-Fi|Never") objectAtIndex:i]];
    [m selectCellAtRow:0 column:0]; [b addSubview:m];

    b=card(page,@"Split & connected buttons",439,392,380,280);
    LMSplitButton *runSplit=add(b,[LMSplitButton class],R(24,60,108,LMSizeControl));
    [runSplit setTitle:@"Run"];
    [runSplit setIcon:LMIconPlay];
    [runSplit setPrimary:YES];
    [runSplit setTarget:self]; [runSplit setAction:@selector(splitAction:)];
    [runSplit setPrimaryLabel:@"Run project"];
    [runSplit setMenuLabel:@"Build and run options"];
    [runSplit setAttachedMenu:[self makeSplitMenu:@"Run Options" items:@"Run|Build|Clean"]];
    [runSplit setFont:font(13,YES)];

    LMSplitButton *exportSplit=add(b,[LMSplitButton class],R(142,60,104,LMSizeControl));
    [exportSplit setTitle:@"Export"];
    [exportSplit setOutlined:YES];
    [exportSplit setTarget:self]; [exportSplit setAction:@selector(splitAction:)];
    [exportSplit setPrimaryLabel:@"Export document"];
    [exportSplit setMenuLabel:@"Export options"];
    [exportSplit setAttachedMenu:[self makeSplitMenu:@"Export Options" items:@"Export PDF…|Save a Copy…|Export PNG…"]];
    [exportSplit setFont:font(13,NO)];

    LMSplitButton *replySplit=add(b,[LMSplitButton class],R(256,60,96,LMSizeControl));
    [replySplit setTitle:@"Reply"];
    [replySplit setTonal:YES];
    [replySplit setTarget:self]; [replySplit setAction:@selector(splitAction:)];
    [replySplit setPrimaryLabel:@"Reply"];
    [replySplit setMenuLabel:@"Reply options"];
    [replySplit setAttachedMenu:[self makeSplitMenu:@"Reply Options" items:@"Reply|Reply All|Forward"]];
    [replySplit setFont:font(13,NO)];

    label(b,@"Connected formatting toggles",22,104,332,12,YES,muted);
    LMButtonGroup *fmt=[[[LMButtonGroup alloc] initWithFrame:R(24,128,332,LMSizeControl)
        labels:items(@"Bold|Italic|Underline|Code") target:self action:@selector(groupChanged:)] autorelease];
    [fmt setGroupLabel:@"Formatting toggles"];
    [fmt setOutlined:YES];
    [fmt setToggleable:YES];
    [fmt setFont:font(13,NO)];
    [fmt setSelected:YES atIndex:0];
    [fmt setSelected:YES atIndex:3];
    [b addSubview:fmt];

    LMButtonGroup *acts=[[[LMButtonGroup alloc] initWithFrame:R(24,174,332,LMSizeControl)
        labels:nil target:self action:@selector(groupChanged:)] autorelease];
    [acts setGroupLabel:@"Connected actions"];
    [acts setTonal:YES];
    [acts setToggleable:NO];
    [acts setEqualWidths:YES];
    [acts setFont:font(12.5,NO)];
    [acts addItemWithTitle:@"Undo" icon:LMIconUndo command:@"Undo" target:nil action:NULL];
    [acts addItemWithTitle:@"Redo" icon:LMIconRedo command:@"Redo" target:nil action:NULL];
    [acts addItemWithTitle:@"Copy" icon:LMIconCopy command:@"Copy" target:nil action:NULL];
    [acts addItemWithTitle:@"Locked" icon:-1 command:@"Locked" target:nil action:NULL];
    [acts setEnabled:NO atIndex:3];
    [b addSubview:acts];

    splitStatus=label(b,@"Active: Bold, Code",22,220,332,13,NO,accent);

    FloatingSpecimen *fl=add(page,[FloatingSpecimen class],R(39,692,780,260));
    [fl buildWithOwner:self];
}
- (void)floatingTriggered:(id)sender {
    NSString *name=[sender respondsToSelector:@selector(command)] && [(id)sender command] ? [(id)sender command] :
                   ([sender respondsToSelector:@selector(title)] ? [(id)sender title] : @"Action");
    for (NSView *v in [page subviews])
        if ([v isKindOfClass:[FloatingSpecimen class]])
            [(FloatingSpecimen *)v setStatusText:[NSString stringWithFormat:@"Triggered: %@",name]];
}
- (void)floatingMenuPicked:(id)sender {
    (void)sender;
    for (NSView *v in [page subviews])
        if ([v isKindOfClass:[FloatingSpecimen class]])
            [(FloatingSpecimen *)v setStatusText:@"Created item from FAB menu"];
}
- (void)moreText {
    TypographySpecimen *spec=add(page,[TypographySpecimen class],R(39,120,780,288));
    [spec build];
    Card *b=card(page,@"Search & suggestions",39,424,380,252);
    label(b,@"Search field",22,60,300,13,YES,muted);
    field(b,[NSSearchField class],@"Lumen",R(24,86,332,35));
    label(b,@"Combo box",22,144,300,13,YES,muted);
    NSComboBox *combo=(id)field(b,[NSComboBox class],@"Google Sans Flex",R(24,170,332,35));
    [combo addItemsWithObjectValues:items(@"Google Sans Flex|Geist Mono|Inter|DejaVu Sans|DejaVu Serif|Monospace")];
    b=card(page,@"Text view",39,692,380,280);
    NSScrollView *sc=scroll(b,R(24,62,332,190));
    NSTextView *text=[[[NSTextView alloc] initWithFrame:(NSRect){NSZeroPoint,[sc contentSize]}] autorelease];
    [text setTextContainerInset:NSMakeSize(8,9)]; [text setFont:font(15,NO)];
    [text setString:@"The quick brown fox jumps over the lazy dog.\n\nEdit this paragraph, select a word or paste a few lines of your own."];
    [text setAllowsUndo:YES]; [sc setDocumentView:text];
    b=card(page,@"Field states",439,692,380,280);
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
    b=card(page,@"Loading & progress",439,120,380,252);
    LMLoadingIndicator *inlineLoad=add(b,[LMLoadingIndicator class],R(24,66,22,22));
    [inlineLoad setLabel:@"Short inline wait"];
    label(b,@"Short wait (< 5 s)",56,64,132,13,NO,muted);
    LMLoadingIndicator *containedLoad=add(b,[LMLoadingIndicator class],R(202,59,LMSizeLoadingContainer,LMSizeLoadingContainer));
    [containedLoad setContained:YES];
    [containedLoad setLabel:@"Contained stage wait"];
    label(b,@"Contained",248,64,108,13,NO,muted);

    label(b,@"Measured wavy & traveling unknown",24,106,260,12,YES,muted);
    LMProgress *detWave=add(b,[LMProgress class],R(24,132,244,LMSizeProgressHeight));
    [detWave setWavy:YES];
    [detWave setCompleted:64 total:100 label:@"Measured progress"];
    LMProgress *indetWave=add(b,[LMProgress class],R(24,158,244,LMSizeProgressHeight));
    [indetWave setWavy:YES];
    [indetWave setCompleted:0 total:0 label:@"Sustained job"];
    LMProgress *circDet=add(b,[LMProgress class],R(284,128,32,32));
    [circDet setStyle:LMProgressStyleCircular];
    [circDet setWavy:YES];
    [circDet setCompleted:68 total:100 label:@"Circular progress"];
    LMProgress *circIndet=add(b,[LMProgress class],R(324,128,32,32));
    [circIndet setStyle:LMProgressStyleCircular];
    [circIndet setWavy:NO];
    [circIndet setCompleted:0 total:0 label:@"Circular indeterminate"];

    NSProgressIndicator *appkitSpin=add(b,[NSProgressIndicator class],R(24,196,22,22));
    [appkitSpin setStyle:NSProgressIndicatorSpinningStyle];
    [appkitSpin setIndeterminate:YES]; [appkitSpin setUsesThreadedAnimation:NO]; [appkitSpin startAnimation:nil];
    NSProgressIndicator *appkitBar=add(b,[NSProgressIndicator class],R(58,203,298,8));
    [appkitBar setStyle:NSProgressIndicatorBarStyle];
    [appkitBar setIndeterminate:YES]; [appkitBar setUsesThreadedAnimation:NO]; [appkitBar startAnimation:nil];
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
#import "Workflows.inc"
- (void)copyColor:(ColorSample *)sender {
    NSPasteboard *pb=[NSPasteboard generalPasteboard];
    [pb declareTypes:[NSArray arrayWithObject:NSStringPboardType] owner:nil];
    BOOL written=[pb setString:[sender hex] forType:NSStringPboardType];
    NSString *message=written?[NSString stringWithFormat:@"Copied %@ · %@",[sender title],[sender hex]]:@"Couldn’t copy this color.";
    [subtitle setStringValue:message];
    if (getenv("LUMEN_TEST")) NSLog(@"%@",message);
}
- (void)show:(id)sender {
    if (review) return;
    if ([sender isKindOfClass:[SidebarButton class]] || [sender isKindOfClass:[NSMenuItem class]]) {
        if (showingLibrary && current==[sender tag]) { [self resumePage]; return; }
        current=[sender tag];
    }
    [window makeFirstResponder:window];
    for (NSView *cardView in [page subviews]) for (NSView *v in [cardView subviews]) {
        if ([v isKindOfClass:[NSProgressIndicator class]]) [(NSProgressIndicator *)v stopAnimation:nil];
        else if ([v isKindOfClass:[LMProgress class]]) [(LMProgress *)v setActive:NO];
        else if ([v isKindOfClass:[LMLoadingIndicator class]]) [(LMLoadingIndicator *)v setActive:NO];
    }
    wavyMeter=nil; ringMeter=nil; progress=nil; splitStatus=nil;
    form=nil; reader=nil; sample=nil;
    showingLibrary=NO;
    for (NSView *v in [library subviews]) if ([v isKindOfClass:[SidebarButton class]]) {
        [(NSButton *)v setState:[v tag]==current];
        if ([v tag]==current) [library selectRow:v];
    }
    page=[[[Canvas alloc] initWithFrame:R(0,0,856,716)] autorelease];
    [scrollPage setDocumentView:page];
    heading=label(page,current?[names objectAtIndex:current]:@"Control gallery",36,28,600,LMTypeTitleSize,YES,ink);
    NSArray *sub=items(@"Try the controls, then open a workflow to see them together.|Push buttons, switches and button states.|Single-line fields, search and rich text.|Choose one option or combine several.|Adjust values and track activity.|Browse and select rows.|Organize content into groups and tabs.|Try native system dialogs.|Copy files and text between applications.|Try an invalid value, then correct it without losing the other fields.|Select a topic and narrow the reader. Your place follows you.|Review a change without losing your place in the window.|Choose a color to copy its value. Ratios use canvas or white on fill.|Try a transition at normal speed, then drag the time slider to inspect it.");
    subtitle=label(page,[sub objectAtIndex:current],37,73,630,LMTypeLabelSize,NO,muted);
    reset=button(page,@"Reset",R(731,44,89,34),self,@selector(show:));
    if (!current || current==1) [self actions:card(page,@"Buttons & switches",39,120,380,252)];
    if (!current || current==2) [self fields:card(page,@"Text fields",439,current==2?424:120,380,252)];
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
        case 9: case 10: case 11: [self workflow]; break;
        case 13: {
            MotionPlot *plot=add(page,[MotionPlot class],R(39,120,780,552));
            plot->sampleFrame=[plot frame];
            [plot build];
            break;
        }
        case 12:
            for (int i=0;i<2;i++) {
                PaletteGroup *group=add(page,[PaletteGroup class],R(39+i*400,120,380,548));
                group->sampleFrame=[group frame];
                [group build:i owner:self];
            }
            break;
    }
    [self reflow];
    [self adjustTallPage];
    [page scrollPoint:NSZeroPoint];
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
