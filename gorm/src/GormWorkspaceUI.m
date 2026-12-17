// SPDX-License-Identifier: GPL-2.0-or-later
#import "GormWorkspaceUI.h"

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
- (id)initWithFrame:(NSRect)r { if ((self=[super initWithFrame:r])) { enabled=YES; pressed=-1; } return self; }
- (void)dealloc { [titles release]; [super dealloc]; }
- (BOOL)isFlipped { return YES; }
- (BOOL)acceptsFirstMouse:(NSEvent *)e { return YES; }
- (void)setTitles:(NSArray *)names { ASSIGN(titles,names); [self setNeedsDisplay:YES]; }
- (void)setTarget:(id)receiver action:(SEL)selector { target=receiver; action=selector; }
- (void)setSelected:(NSInteger)i { selected=i; [self setNeedsDisplay:YES]; }
- (void)setEnabled:(BOOL)flag { enabled=flag; [self setNeedsDisplay:YES]; }
- (NSInteger)selected { return selected; }
- (CGFloat)naturalWidth {
    CGFloat w=4;
    for (NSString *s in titles) w+=labelWidth(s,11,YES)+14;
    return w;
}
- (NSRect)cell:(NSInteger)index {
    // Spare width is shared, while longer names keep the room they need.
    CGFloat spare=MAX(0,NSWidth([self bounds])-[self naturalWidth])/MAX(1,[titles count]), x=2;
    for (NSInteger i=0;i<(NSInteger)[titles count];i++) {
        CGFloat w=labelWidth([titles objectAtIndex:i],11,YES)+14+spare;
        if (i==index) return NSMakeRect(x,2,w,NSHeight([self bounds])-4);
        x+=w;
    }
    return NSZeroRect;
}
- (void)drawRect:(NSRect)dirty {
    LMFill([self bounds],0xe8edf6,8);
    for (NSInteger i=0;i<(NSInteger)[titles count];i++) {
        NSRect r=[self cell:i];
        BOOL on=enabled && i==selected;
        if (on) {
            LMFill(NSOffsetRect(r,0,1),0xd3dbe8,6);
            LMFill(r,0xffffff,6);
        }
        NSString *s=[titles objectAtIndex:i];
        LMLabel(s,NSMidX(r)-labelWidth(s,11,YES)/2,NSMidY(r)-7,NSWidth(r),11,YES,
            !enabled ? 0xa6b0c0 : on ? GormAccent : i==pressed ? GormInk : 0x5d6a80);
    }
}
- (void)mouseDown:(NSEvent *)e {
    NSPoint p=[self convertPoint:[e locationInWindow] fromView:nil];
    for (NSInteger i=0;enabled && i<(NSInteger)[titles count];i++) if (NSPointInRect(p,[self cell:i])) {
        selected=i;
        [self setNeedsDisplay:YES];
        [NSApp sendAction:action to:target from:self];
        return;
    }
}
@end

@implementation GormPill
- (id)initWithTitle:(NSString *)name kind:(NSString *)glyph primary:(BOOL)flag target:(id)receiver action:(SEL)selector {
    if ((self=[super initWithFrame:NSMakeRect(0,0,labelWidth(name,12,YES)+(glyph?40:24),30)])) {
        title=[name copy]; kind=[glyph copy]; primary=flag; target=receiver; action=selector;
    }
    return self;
}
- (void)dealloc { [title release]; [kind release]; [super dealloc]; }
- (BOOL)isFlipped { return YES; }
- (BOOL)acceptsFirstMouse:(NSEvent *)e { return YES; }
- (void)drawRect:(NSRect)dirty {
    NSRect r=[self bounds];
    if (primary) LMFill(r,pressed?0x1a53bd:GormAccent,8);
    else { LMFill(r,0xd7dfec,8); LMFill(NSInsetRect(r,1,1),pressed?0xe8eef9:0xffffff,7); }
    int ink=primary?0xffffff:0x3b4a63;
    if (kind) GormGlyph(kind,NSMakeRect(11,8.5,13,13),ink);
    LMLabel(title,kind?29:12,7,NSWidth(r)-(kind?34:16),12,YES,ink);
}
- (void)mouseDown:(NSEvent *)e {
    BOOL inside=YES;
    while ([e type]!=NSLeftMouseUp) {
        if (pressed!=inside) { pressed=inside; [self display]; }
        e=[[self window] nextEventMatchingMask:NSLeftMouseUpMask|NSLeftMouseDraggedMask];
        inside=NSPointInRect([self convertPoint:[e locationInWindow] fromView:nil],[self bounds]);
    }
    pressed=NO;
    [self setNeedsDisplay:YES];
    if (inside) [NSApp sendAction:action to:target from:self];
}
@end
