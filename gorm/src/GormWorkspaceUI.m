// SPDX-License-Identifier: GPL-2.0-or-later
#import "GormWorkspaceUI.h"
#import "LumenBar.inc"

NSString *GormKindForClass(NSString *name) {
    static NSDictionary *kinds;
    if (!kinds) kinds=[[NSDictionary alloc] initWithObjectsAndKeys:
        @"window",@"NSWindow", @"window",@"NSPanel", @"drawer",@"NSDrawer", @"menu",@"NSMenu",
        @"item",@"NSMenuItem", @"button",@"NSButton", @"popup",@"NSPopUpButton", @"popup",@"NSComboBox",
        @"field",@"NSTextField", @"field",@"NSSecureTextField", @"search",@"NSSearchField",
        @"form",@"NSForm", @"text",@"NSTextView", @"slider",@"NSSlider", @"stepper",@"NSStepper",
        @"progress",@"NSProgressIndicator", @"color",@"NSColorWell", @"radio",@"NSMatrix",
        @"box",@"NSBox", @"split",@"NSSplitView", @"tabs",@"NSTabView", @"scroll",@"NSScrollView",
        @"table",@"NSTableView", @"tree",@"NSOutlineView", @"columns",@"NSBrowser",
        @"image",@"NSImageView", @"format",@"NSDateFormatter", @"format",@"NSNumberFormatter",
        @"view",@"NSView", @"view",@"CustomView", @"first",@"FirstResponder", @"owner",@"NSApplication",nil];
    return [kinds objectForKey:name] ?: @"object";
}

NSString *GormKindForObject(id object) {
    NSString *name=[object className];
    if ([object isKindOfClass:[NSButton class]] && ![object isKindOfClass:[NSPopUpButton class]]) {
        if ([object image] && [(NSButton *)object imagePosition]!=NSNoImage && ![object isBordered])
            return [[[object image] name] rangeOfString:@"adio"].length ? @"radio" : @"check";
        return @"button";
    }
    if ([object isKindOfClass:[NSTextField class]] && ![object isEditable] && ![object drawsBackground]) return @"label";
    NSString *kind=GormKindForClass(name);
    if (![kind isEqual:@"object"]) return kind;
    // A renamed custom class still has the shape of its superclass.
    for (Class c=[object class]; c && c!=[NSObject class]; c=[c superclass])
        if (![(kind=GormKindForClass(NSStringFromClass(c))) isEqual:@"object"]) return kind;
    return @"object";
}

NSString *GormClassLabel(NSString *name) {
    if ([name hasPrefix:@"NS"] || [name hasPrefix:@"GS"]) name=[name substringFromIndex:2];
    NSMutableString *out=[NSMutableString string];
    for (NSUInteger i=0;i<[name length];i++) {
        unichar c=[name characterAtIndex:i];
        if (i && c>='A' && c<='Z' && [name characterAtIndex:i-1]>='a') [out appendString:@" "];
        [out appendFormat:@"%C",c];
    }
    return out;
}

static NSBezierPath *box(CGFloat x, CGFloat y, CGFloat w, CGFloat h, CGFloat r) {
    NSBezierPath *path=[NSBezierPath bezierPathWithRoundedRect:NSMakeRect(x,y,w,h) xRadius:r yRadius:r];
    [path setLineWidth:1.3];
    return path;
}
static void line(CGFloat x, CGFloat y, CGFloat x2, CGFloat y2) {
    NSBezierPath *path=[NSBezierPath bezierPath];
    [path moveToPoint:NSMakePoint(x,y)];
    [path lineToPoint:NSMakePoint(x2,y2)];
    [path setLineWidth:1.3];
    [path setLineCapStyle:NSRoundLineCapStyle];
    [path stroke];
}
static void dot(CGFloat x, CGFloat y, CGFloat r) {
    [[NSBezierPath bezierPathWithOvalInRect:NSMakeRect(x-r,y-r,2*r,2*r)] fill];
}
static void ring(CGFloat x, CGFloat y, CGFloat r) {
    NSBezierPath *path=[NSBezierPath bezierPathWithOvalInRect:NSMakeRect(x-r,y-r,2*r,2*r)];
    [path setLineWidth:1.3];
    [path stroke];
}
static void chevron(CGFloat x, CGFloat y, CGFloat dx, CGFloat dy) {
    line(x-(dy?3:dx),y-(dx?3:dy),x,y);
    line(x,y,dy?x+3:x-dx,dx?y+3:y-dy);
}

// Drawn for flipped views on a 16-unit grid, so one icon set covers rows, tiles and buttons.
void GormGlyph(NSString *k, NSRect r, int hex) {
    [NSGraphicsContext saveGraphicsState];
    NSAffineTransform *t=[NSAffineTransform transform];
    [t translateXBy:NSMinX(r) yBy:NSMinY(r)];
    [t scaleBy:NSWidth(r)/16];
    [t concat];
    [(hex==GormAccent ? LMColorAccentText() : LMColor(hex)) set];
    if ([k isEqual:@"window"]) { [box(1.5,2.5,13,11,2) stroke]; line(2,6,14,6); dot(4,4.4,.7); dot(6.2,4.4,.7); }
    else if ([k isEqual:@"drawer"]) { [box(1.5,2.5,9,11,1.5) stroke]; [box(10.5,4.5,4,7,1) stroke]; }
    else if ([k isEqual:@"menu"]) { [box(1.5,1.5,13,3.6,1.2) stroke]; [box(3.5,5.2,8,9,1.2) stroke]; line(5.7,8.4,9.3,8.4); line(5.7,11,9.3,11); }
    else if ([k isEqual:@"item"]) { [box(1.5,5,13,6,1.5) stroke]; line(4.2,8,10,8); }
    else if ([k isEqual:@"button"]) { [box(1.5,4.5,13,7,3) stroke]; line(5,8,11,8); }
    else if ([k isEqual:@"check"]) { [box(2.5,2.5,11,11,2.5) stroke]; line(5.2,8.2,7.2,10.3); line(7.2,10.3,11,5.8); }
    else if ([k isEqual:@"radio"]) { ring(8,8,5.6); dot(8,8,2.3); }
    else if ([k isEqual:@"popup"]) { [box(1.5,4.5,13,7,2) stroke]; chevron(11,9,0,2); line(4,8,7,8); }
    else if ([k isEqual:@"field"]) { [box(1.5,4.5,13,7,1.2) stroke]; line(4.2,6.6,4.2,9.4); }
    else if ([k isEqual:@"search"]) { ring(7,7,4.3); line(10.3,10.3,13.6,13.6); }
    else if ([k isEqual:@"label"]) { line(3.2,12.5,7,3.5); line(7,3.5,10.8,12.5); line(4.7,9.4,9.3,9.4); line(13.4,8,13.4,12.5); }
    else if ([k isEqual:@"form"]) { line(1.8,5,4.5,5); line(1.8,11,4.5,11); [box(6.5,2.8,8,4.4,1) stroke]; [box(6.5,8.8,8,4.4,1) stroke]; }
    else if ([k isEqual:@"text"]) { [box(1.5,2.5,13,11,1.8) stroke]; line(4,5.7,12,5.7); line(4,8.1,12,8.1); line(4,10.5,9,10.5); }
    else if ([k isEqual:@"slider"]) { line(1.5,8,14.5,8); dot(9.5,8,2.9); }
    else if ([k isEqual:@"stepper"]) { [box(4.5,1.8,7,12.4,2) stroke]; line(5,8,11,8); chevron(8,4.2,0,-1.8); chevron(8,11.8,0,1.8); }
    else if ([k isEqual:@"progress"]) { [box(1.5,5.5,13,5,2.5) stroke]; [box(2.7,6.8,6.5,2.4,1.2) fill]; }
    else if ([k isEqual:@"color"]) { [box(2,2.5,12,11,2) stroke]; [box(4.3,4.8,7.4,6.4,1) fill]; }
    else if ([k isEqual:@"box"]) { [box(1.5,3.5,13,10,1.8) stroke]; line(4,1.8,8,1.8); }
    else if ([k isEqual:@"split"]) { [box(1.5,2.5,13,11,1.8) stroke]; line(8,3,8,13); }
    else if ([k isEqual:@"tabs"]) { [box(1.5,5.5,13,8,1.5) stroke]; line(3,2.8,6.5,2.8); line(9,2.8,12.5,2.8); line(3,5,6.5,5); }
    else if ([k isEqual:@"scroll"]) { [box(1.5,2.5,13,11,1.8) stroke]; line(12,5.5,12,9); }
    else if ([k isEqual:@"table"]) { [box(1.5,2.5,13,11,1.5) stroke]; line(2,6,14,6); line(2,9.7,14,9.7); line(6.2,6,6.2,13); }
    else if ([k isEqual:@"tree"]) { line(2,3.5,10,3.5); line(5,8,13,8); line(5,12.5,13,12.5); line(2.5,5.6,2.5,12.5); }
    else if ([k isEqual:@"columns"]) { [box(1.5,2.5,13,11,1.5) stroke]; line(5.8,3,5.8,13); line(10.2,3,10.2,13); }
    else if ([k isEqual:@"image"]) { [box(1.5,2.5,13,11,1.8) stroke]; dot(5.2,6,1.2); line(3,12,7,8.4); line(7,8.4,9,10.2); line(9,10.2,11,8); line(11,8,13.5,10.8); }
    else if ([k isEqual:@"format"]) { line(5.8,2.5,4.4,13.5); line(11.4,2.5,10,13.5); line(2.2,5.8,14,5.8); line(1.8,10.2,13.6,10.2); }
    else if ([k isEqual:@"view"]) {
        NSBezierPath *path=box(2,2.5,12,11,1.5);
        CGFloat dash[]={2,2};
        [path setLineDash:dash count:2 phase:0];
        [path stroke];
    }
    else if ([k isEqual:@"owner"]) { ring(8,5.2,2.7); line(3,13.4,4.3,10.4); line(4.3,10.4,11.7,10.4); line(11.7,10.4,13,13.4); line(3,13.4,13,13.4); }
    else if ([k isEqual:@"first"]) { ring(8,8,5.8); line(7,5.6,8.4,4.8); line(8.4,4.8,8.4,11.2); }
    else if ([k isEqual:@"play"]) {
        NSBezierPath *path=[NSBezierPath bezierPath];
        [path moveToPoint:NSMakePoint(4.5,2.8)];
        [path lineToPoint:NSMakePoint(13,8)];
        [path lineToPoint:NSMakePoint(4.5,13.2)];
        [path closePath];
        [path fill];
    }
    else if ([k isEqual:@"stop"]) [box(4,4,8,8,1.5) fill];
    else if ([k isEqual:@"plus"]) { line(8,3.5,8,12.5); line(3.5,8,12.5,8); }
    else if ([k isEqual:@"right"]) chevron(10,8,3,0);
    else if ([k isEqual:@"down"]) chevron(8,10,0,3);
    else { line(8,1.8,13.6,4.9); line(13.6,4.9,13.6,11.1); line(13.6,11.1,8,14.2); line(8,14.2,2.4,11.1); line(2.4,11.1,2.4,4.9); line(2.4,4.9,8,1.8);
        line(2.4,4.9,8,8); line(8,8,13.6,4.9); line(8,8,8,14.2); }
    [NSGraphicsContext restoreGraphicsState];
}

static CGFloat labelWidth(NSString *s, CGFloat size, BOOL bold) {
    return ceil([s sizeWithAttributes:[NSDictionary dictionaryWithObject:LMFont(size,bold) forKey:NSFontAttributeName]].width);
}

@implementation GormSegments
- (id)initWithFrame:(NSRect)r {
    if ((self=[super initWithFrame:r])) {
        enabled=YES;
        pressed=hovered=-1;
    }
    return self;
}
- (void)dealloc {
    if (tracking) [self removeTrackingRect:tracking];
    [titles release];
    [super dealloc];
}
- (BOOL)isFlipped { return YES; }
- (BOOL)acceptsFirstMouse:(NSEvent *)e { return YES; }
- (BOOL)acceptsFirstResponder { return enabled && [titles count] > 0; }
- (BOOL)becomeFirstResponder { [self setNeedsDisplay:YES]; return YES; }
- (BOOL)resignFirstResponder { spaceDown=NO; [self setNeedsDisplay:YES]; return YES; }
- (void)refreshTracking {
    if (tracking) { [self removeTrackingRect:tracking]; tracking=0; }
    if ([self window] && !NSIsEmptyRect([self bounds]))
        tracking=[self addTrackingRect:[self bounds] owner:self userData:NULL assumeInside:NO];
}
- (void)setFrame:(NSRect)frame {
    [super setFrame:frame];
    if (tracking) [self refreshTracking];
}
- (void)setFrameSize:(NSSize)size {
    [super setFrameSize:size];
    if (tracking) [self refreshTracking];
}
- (void)resetCursorRects {
    [super resetCursorRects];
    [self refreshTracking];
    hovered=-1;
}
- (CGFloat)naturalWidth {
    CGFloat w=4;
    for (NSString *s in titles) w+=labelWidth(s,11,YES)+14;
    return w;
}
- (NSRect)cellAtIndex:(NSInteger)index {
    // Spare width is shared, while longer names keep the room they need.
    CGFloat spare=MAX(0,NSWidth([self bounds])-[self naturalWidth])/MAX(1,[titles count]), x=2;
    for (NSInteger i=0;i<(NSInteger)[titles count];i++) {
        CGFloat w=labelWidth([titles objectAtIndex:i],11,YES)+14+spare;
        if (i==index) return NSMakeRect(x,2,w,NSHeight([self bounds])-4);
        x+=w;
    }
    return NSZeroRect;
}
- (NSInteger)indexAtPoint:(NSPoint)p {
    for (NSInteger i=0; i<(NSInteger)[titles count]; i++)
        if (NSPointInRect(p,[self cellAtIndex:i])) return i;
    return -1;
}
- (void)updateHover:(NSEvent *)e {
    NSInteger next=enabled ? [self indexAtPoint:[self convertPoint:[e locationInWindow] fromView:nil]] : -1;
    if (next!=hovered) { hovered=next; [self setNeedsDisplay:YES]; }
}
- (void)mouseEntered:(NSEvent *)e { [self updateHover:e]; }
- (void)mouseMoved:(NSEvent *)e { [self updateHover:e]; }
- (void)mouseExited:(NSEvent *)e { if (hovered>=0) { hovered=-1; [self setNeedsDisplay:YES]; } }
- (void)setTitles:(NSArray *)names {
    BOOL countChanged=[titles count]!=[names count];
    ASSIGN(titles,names);
    if (countChanged) {
        mark.previousWidth=0;
        memset(cellMotions,0,sizeof(cellMotions));
    }
    if (selected>=(NSInteger)[titles count]) selected=MAX(0,(NSInteger)[titles count]-1);
    [self setNeedsDisplay:YES];
}
- (void)setTarget:(id)receiver action:(SEL)selector { target=receiver; action=selector; }
- (void)setSelected:(NSInteger)i {
    if (selected==i) return;
    selected=i;
    [self setNeedsDisplay:YES];
}
- (void)setEnabled:(BOOL)flag {
    if (enabled==flag) return;
    enabled=flag;
    if (!enabled) { pressed=hovered=-1; spaceDown=NO; }
    [self setNeedsDisplay:YES];
}
- (NSInteger)selected { return selected; }
- (void)commitIndex:(NSInteger)i {
    if (!enabled || i<0 || i>=(NSInteger)[titles count]) return;
    selected=i;
    [self setNeedsDisplay:YES];
    if (action) [NSApp sendAction:action to:target from:self];
}
- (void)drawRect:(NSRect)dirty {
    LMPalette p=LMPaletteCurrent();
    NSRect b=[self bounds];
    NSBezierPath *trackPath=[NSBezierPath bezierPathWithRoundedRect:b xRadius:LMRadiusControl yRadius:LMRadiusControl];
    [LMRawColor(p.segmentedBg) setFill];
    [trackPath fill];
    [LMRawColor(p.border) setStroke];
    [trackPath setLineWidth:LMStrokeRule];
    [trackPath stroke];

    NSInteger count=MIN((NSInteger)[titles count],GormMaxSegments);
    for (NSInteger i=0; i<count; i++) {
        BOOL on=enabled && i==selected;
        BOOL down=enabled && (pressed==i || (spaceDown && i==selected));
        LMControlUpdate(&cellMotions[i],self,enabled,enabled && hovered==i,down,on);
    }

    if (enabled && selected>=0 && selected<count) {
        NSRect targetCell=[self cellAtIndex:selected];
        NSRect pill=LMSegmentMarkRect(&mark,self,b,targetCell);
        CGFloat stretch=NSWidth(targetCell)>0 ? MAX(0,(NSWidth(pill)-NSWidth(targetCell))/NSWidth(targetCell)) : 0;
        CGFloat baseR=LMInterpolateRadius(LMRadiusControl,LMRadiusControlSelected,MIN(1.0,stretch*2.5));
        CGFloat pressT=MAX(0,cellMotions[selected].press.value);
        CGFloat pillR=LMInterpolateRadius(baseR,LMRadiusControlPressed,pressT);
        NSBezierPath *pillPath=[NSBezierPath bezierPathWithRoundedRect:pill xRadius:pillR yRadius:pillR];
        [LMRawColor(p.controlBg) setFill];
        [pillPath fill];
        [LMRawColor(p.accentBorder) setStroke];
        [pillPath setLineWidth:LMStrokeRule];
        [pillPath stroke];
    } else {
        mark.previousWidth=0;
    }

    BOOL focused=[[self window] isKeyWindow] && [[self window] firstResponder]==self;
    NSFont *font=LMFont(11,YES);
    for (NSInteger i=0; i<(NSInteger)[titles count]; i++) {
        NSRect r=[self cellAtIndex:i];
        BOOL on=enabled && i==selected;
        if (i<GormMaxSegments && cellMotions[i].wash.value>0.001) {
            CGFloat pressT=MAX(0,cellMotions[i].press.value);
            CGFloat rad=LMInterpolateRadius(LMRadiusControl,LMRadiusControlPressed,pressT);
            [[LMRawColor(p.ink) colorWithAlphaComponent:cellMotions[i].wash.value] setFill];
            [[NSBezierPath bezierPathWithRoundedRect:r xRadius:rad yRadius:rad] fill];
        }
        if (focused && on) {
            NSBezierPath *ring=[NSBezierPath bezierPathWithRoundedRect:NSInsetRect(r,1,1)
                xRadius:LMRadiusSelection yRadius:LMRadiusSelection];
            [LMRawColor(p.accentFocus) setStroke];
            [ring setLineWidth:LMStrokeFocus];
            [ring stroke];
        }
        NSString *s=[titles objectAtIndex:i];
        unsigned inkHex=!enabled ? p.disabledText : on ? p.accentText : p.ink;
        NSDictionary *attrs=[NSDictionary dictionaryWithObjectsAndKeys:font,NSFontAttributeName,
            LMRawColor(inkHex),NSForegroundColorAttributeName,nil];
        NSSize sz=[s sizeWithAttributes:attrs];
        [s drawAtPoint:NSMakePoint(round(NSMidX(r)-sz.width/2.0),round(NSMidY(r)-sz.height/2.0)) withAttributes:attrs];
    }
}
- (void)mouseDown:(NSEvent *)e {
    if (!enabled) return;
    NSInteger hit=[self indexAtPoint:[self convertPoint:[e locationInWindow] fromView:nil]];
    if (hit<0) return;
    pressed=hit;
    [self setNeedsDisplay:YES];
}
- (void)mouseDragged:(NSEvent *)e {
    if (pressed<0) return;
    NSInteger hit=[self indexAtPoint:[self convertPoint:[e locationInWindow] fromView:nil]];
    if (hit!=hovered) hovered=hit;
    [self setNeedsDisplay:YES];
}
- (void)mouseUp:(NSEvent *)e {
    if (pressed<0) return;
    NSInteger armed=pressed;
    pressed=-1;
    NSInteger hit=[self indexAtPoint:[self convertPoint:[e locationInWindow] fromView:nil]];
    [self setNeedsDisplay:YES];
    if (hit==armed) [self commitIndex:hit];
}
- (void)keyDown:(NSEvent *)e {
    if (!enabled || ![titles count]) { [super keyDown:e]; return; }
    NSString *chars=[e charactersIgnoringModifiers];
    unichar c=[chars length] ? [chars characterAtIndex:0] : 0;
    NSInteger count=[titles count];
    if (c==NSLeftArrowFunctionKey || c==NSUpArrowFunctionKey) {
        NSInteger next=(selected-1+count)%count;
        if (next<GormMaxSegments) LMControlActivate(&cellMotions[next],self);
        [self commitIndex:next];
    } else if (c==NSRightArrowFunctionKey || c==NSDownArrowFunctionKey) {
        NSInteger next=(selected+1)%count;
        if (next<GormMaxSegments) LMControlActivate(&cellMotions[next],self);
        [self commitIndex:next];
    } else if ([chars isEqual:@" "]) {
        spaceDown=YES;
        [self setNeedsDisplay:YES];
    } else if (c=='\r' || c=='\003') {
        if (![e isARepeat]) {
            if (selected>=0 && selected<GormMaxSegments) LMControlActivate(&cellMotions[selected],self);
            [self commitIndex:selected];
        }
    } else [super keyDown:e];
}
- (void)keyUp:(NSEvent *)e {
    if (spaceDown && [[e charactersIgnoringModifiers] isEqual:@" "]) {
        spaceDown=NO;
        [self setNeedsDisplay:YES];
        [self commitIndex:selected];
    } else [super keyUp:e];
}
@end

@implementation GormPill
- (id)initWithTitle:(NSString *)name kind:(NSString *)glyph primary:(BOOL)flag target:(id)receiver action:(SEL)selector {
    if ((self=[super initWithFrame:NSMakeRect(0,0,labelWidth(name,12,YES)+(glyph?42:26),LMSizeControl)])) {
        title=[name copy]; kind=[glyph copy]; primary=flag; target=receiver; action=selector;
        [self setToolTip:name];
    }
    return self;
}
- (void)dealloc {
    if (tracking) [self removeTrackingRect:tracking];
    [title release]; [kind release];
    [super dealloc];
}
- (BOOL)isFlipped { return YES; }
- (BOOL)acceptsFirstMouse:(NSEvent *)e { return YES; }
- (BOOL)acceptsFirstResponder { return YES; }
- (BOOL)becomeFirstResponder { [self setNeedsDisplay:YES]; return YES; }
- (BOOL)resignFirstResponder { spaceDown=NO; [self setNeedsDisplay:YES]; return YES; }
- (NSString *)accessibilityLabel { return title; }
- (void)acknowledgePress { LMControlActivate(&motion,self); }
- (void)refreshTracking {
    if (tracking) { [self removeTrackingRect:tracking]; tracking=0; }
    if ([self window] && !NSIsEmptyRect([self bounds]))
        tracking=[self addTrackingRect:[self bounds] owner:self userData:NULL assumeInside:NO];
}
- (void)setFrame:(NSRect)frame {
    [super setFrame:frame];
    if (tracking) [self refreshTracking];
}
- (void)setFrameSize:(NSSize)size {
    [super setFrameSize:size];
    if (tracking) [self refreshTracking];
}
- (void)resetCursorRects {
    [super resetCursorRects];
    [self refreshTracking];
    hover=NO;
}
- (void)mouseEntered:(NSEvent *)e { hover=YES; [self setNeedsDisplay:YES]; }
- (void)mouseExited:(NSEvent *)e { hover=NO; [self setNeedsDisplay:YES]; }
- (void)drawRect:(NSRect)dirty {
    LMPalette p=LMPaletteCurrent();
    NSRect r=[self bounds];
    LMControlUpdate(&motion,self,YES,hover,pressed || spaceDown,primary);
    CGFloat press=MAX(0,motion.press.value);
    CGFloat radius=LMInterpolateRadius(LMRadiusControl,LMRadiusControlPressed,press);
    NSRect face=NSInsetRect(r,1,1);
    NSBezierPath *path=[NSBezierPath bezierPathWithRoundedRect:face xRadius:radius yRadius:radius];
    if (primary) {
        [LMRawColor(p.accentFill) setFill];
        [path fill];
        if (motion.wash.value>0.001) {
            [[[NSColor blackColor] colorWithAlphaComponent:motion.wash.value] setFill];
            [path fill];
        }
    } else {
        [LMRawColor(p.controlBg) setFill];
        [path fill];
        if (motion.wash.value>0.001) {
            [[LMRawColor(p.ink) colorWithAlphaComponent:motion.wash.value] setFill];
            [path fill];
        }
        [LMRawColor(p.outline) setStroke];
        [path setLineWidth:LMStrokeRule];
        [path stroke];
    }
    if ([[self window] isKeyWindow] && [[self window] firstResponder]==self) {
        NSBezierPath *ring=[NSBezierPath bezierPathWithRoundedRect:NSInsetRect(r,0.5,0.5)
            xRadius:LMRadiusControl yRadius:LMRadiusControl];
        [LMRawColor(primary ? p.ink : p.accentFocus) setStroke];
        [ring setLineWidth:LMStrokeFocus];
        [ring stroke];
    }
    int glyphHex=primary ? 0xffffff : GormInk;
    NSColor *labelColor=LMRawColor(primary ? p.onAccent : p.ink);
    if (kind) {
        CGFloat scale=1.0-(LMReducedMotion() ? 0.0 : LMSpringCompression*press);
        NSRect gBox=NSMakeRect(12,round(NSMidY(r)-6.5),13,13);
        CGFloat inset=13.0*(1.0-scale)*0.5;
        GormGlyph(kind,NSInsetRect(gBox,inset,inset),glyphHex);
    }
    NSFont *font=LMFont(12,YES);
    NSDictionary *attrs=[NSDictionary dictionaryWithObjectsAndKeys:font,NSFontAttributeName,
        labelColor,NSForegroundColorAttributeName,nil];
    NSSize sz=[title sizeWithAttributes:attrs];
    CGFloat tx=kind ? 30 : round(NSMidX(r)-sz.width/2.0);
    [title drawAtPoint:NSMakePoint(tx,round(NSMidY(r)-sz.height/2.0)) withAttributes:attrs];
}
- (void)mouseDown:(NSEvent *)e {
    pressed=YES;
    [self setNeedsDisplay:YES];
}
- (void)mouseDragged:(NSEvent *)e {
    BOOL inside=NSPointInRect([self convertPoint:[e locationInWindow] fromView:nil],[self bounds]);
    if (pressed!=inside) { pressed=inside; [self setNeedsDisplay:YES]; }
}
- (void)mouseUp:(NSEvent *)e {
    BOOL fire=pressed && NSPointInRect([self convertPoint:[e locationInWindow] fromView:nil],[self bounds]);
    pressed=NO;
    [self setNeedsDisplay:YES];
    if (fire && action) [NSApp sendAction:action to:target from:self];
}
- (void)keyDown:(NSEvent *)e {
    NSString *key=[e charactersIgnoringModifiers];
    if ([key isEqual:@" "]) { spaceDown=YES; [self setNeedsDisplay:YES]; }
    else if (([key isEqual:@"\r"] || [key isEqual:@"\003"]) && ![e isARepeat]) {
        [self acknowledgePress];
        if (action) [NSApp sendAction:action to:target from:self];
    } else [super keyDown:e];
}
- (void)keyUp:(NSEvent *)e {
    if (spaceDown && [[e charactersIgnoringModifiers] isEqual:@" "]) {
        spaceDown=NO;
        [self setNeedsDisplay:YES];
        if (action) [NSApp sendAction:action to:target from:self];
    } else [super keyUp:e];
}
@end
