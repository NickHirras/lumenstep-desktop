// SPDX-License-Identifier: GPL-2.0-or-later
#import "GormWorkspaceParts.h"
#import "GormViewWindow.h"
#import "GormNSWindow.h"

static const CGFloat Margin=44, Title=32, Row=28;

// Stands in for the part of NSWindow that paints behind a content view.
@interface GormHolder : NSView {
    @public
    GormCanvas *canvas;
}
@end
@implementation GormHolder
- (BOOL)isOpaque { return YES; }
- (void)drawRect:(NSRect)r {
    [([canvas->edited backgroundColor] ?: [NSColor windowBackgroundColor]) set];
    NSRectFill(r);
}
@end

@implementation GormCanvas
- (id)initWithWorkspace:(GormWorkspace *)owner {
    if (!(self=[super initWithFrame:NSMakeRect(0,0,600,400)])) return nil;
    workspace=owner;
    holder=[[GormHolder alloc] initWithFrame:NSZeroRect];
    ((GormHolder *)holder)->canvas=self;
    [self addSubview:holder];
    [holder release];
    return self;
}
- (void)dealloc { [[NSNotificationCenter defaultCenter] removeObserver:self]; [super dealloc]; }
- (BOOL)isFlipped { return YES; }
- (BOOL)isOpaque { return YES; }
- (BOOL)acceptsFirstMouse:(NSEvent *)e { return YES; }
- (BOOL)hasTitle { return edited && ![edited isKindOfClass:[GormViewWindow class]]; }
- (NSSize)contentSize {
    return [NSWindow contentRectForFrameRect:[edited frame] styleMask:[edited styleMask]].size;
}
- (NSRect)chrome {
    NSRect r=[holder frame];
    if ([self hasTitle]) { r.origin.y-=Title; r.size.height+=Title; }
    return r;
}

- (void)showWindow:(NSWindow *)window {
    if (edited!=window) {
        [self release:edited];
        edited=window;
        [[NSNotificationCenter defaultCenter] removeObserver:self name:NSWindowDidResizeNotification object:nil];
        if (window) [[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(resized:)
            name:NSWindowDidResizeNotification object:window];
    }
    NSView *view=[edited contentView];
    if (view && [view superview]!=holder) {
        [view retain];
        [view removeFromSuperview];
        [holder addSubview:view];
        [view setNextResponder:holder]; // it was the edited window, where keys would be lost
        [view release];
    }
    [holder setHidden:edited==nil];
    [self tile];
}
// Gorm archives a window only after its content view is back in place.
- (void)release:(NSWindow *)window {
    if (!window || window!=edited) return;
    NSView *view=[[holder subviews] lastObject];
    if (!view) return;
    [view retain];
    [view removeFromSuperview];
    [window setContentView:view];
    [view release];
}
- (void)resized:(NSNotification *)note { [self tile]; }
- (void)tile {
    if (tiling) return;
    tiling=YES;
    NSSize room=[[workspace->canvasScroll contentView] bounds].size, size=edited ? [self contentSize] : NSZeroSize;
    CGFloat top=[self hasTitle] ? Margin+Title : Margin;
    NSSize need=NSMakeSize(MAX(room.width,size.width+2*Margin),MAX(room.height,size.height+top+Margin+20));
    if (!NSEqualSizes(need,[self frame].size)) [self setFrameSize:need];
    CGFloat spare=MAX(0,room.height-size.height-top-Margin)*.35;
    [holder setFrame:NSMakeRect(floor((need.width-size.width)/2),floor(top+spare),size.width,size.height)];
    [(NSView *)[[holder subviews] lastObject] setFrame:[holder bounds]];
    [self setNeedsDisplay:YES];
    tiling=NO;
}

- (void)drawRect:(NSRect)dirty {
    [LMColor(0xeef2f9) set];
    NSRectFill(dirty);
    [LMColor(0xd9e0ec) set];
    for (CGFloat y=floor(NSMinY(dirty)/20)*20+10;y<NSMaxY(dirty);y+=20)
        for (CGFloat x=floor(NSMinX(dirty)/20)*20+10;x<NSMaxX(dirty);x+=20) NSRectFill(NSMakeRect(x,y,1.5,1.5));
    if (!edited) {
        NSString *s=@"Drag a Window from the Library to begin";
        LMLabel(s,NSMidX([self bounds])-130,NSMidY([self bounds])-40,320,14,YES,GormMuted);
        return;
    }
    NSRect r=[self chrome];
    for (int i=6;i>0;i--) {
        [[NSColor colorWithCalibratedRed:.12 green:.2 blue:.38 alpha:.018] set];
        [[NSBezierPath bezierPathWithRoundedRect:NSOffsetRect(NSInsetRect(r,-i*2.5,-i*2.5),0,6) xRadius:12+i*2 yRadius:12+i*2] fill];
    }
    BOOL on=[workspace selectedObject]==edited;
    LMFill(NSInsetRect(r,on?-2:-1,on?-2:-1),on?GormAccent:0xc9d3e3,[self hasTitle]?11:2);
    if ([self hasTitle]) {
        LMFill(NSMakeRect(NSMinX(r),NSMinY(r),NSWidth(r),Title),0xeef3fb,10);
        LMFill(NSMakeRect(NSMinX(r),NSMinY(r)+Title-12,NSWidth(r),12),0xeef3fb,0);
        LMFill(NSMakeRect(NSMinX(r),NSMinY(r)+Title-1,NSWidth(r),1),0xd8e1ef,0);
        unsigned mask=[edited respondsToSelector:@selector(_styleMask)] ? [(GormNSWindow *)edited _styleMask] : [edited styleMask];
        CGFloat cy=NSMinY(r)+Title*0.5;
        NSString *title=[edited title] ?: @"";
        // Miniature leading tonal app chip matching LumenHeader.
        LMFill(NSMakeRect(NSMinX(r)+8,cy-10,20,20),GormTint,6);
        NSString *glyph=title.length ? [[title substringToIndex:1] uppercaseString] : @"W";
        NSDictionary *ga=[NSDictionary dictionaryWithObjectsAndKeys:LMFont(10.5,YES),NSFontAttributeName,LMColor(GormAccent),NSForegroundColorAttributeName,nil];
        NSSize gs=[glyph sizeWithAttributes:ga];
        [glyph drawAtPoint:NSMakePoint(NSMinX(r)+18-gs.width*0.5,cy-gs.height*0.5) withAttributes:ga];
        // Trailing connected [Minimize | Maximize] capsule, anti-slip gap, and standalone [Close] circle.
        CGFloat bw=20, bh=20, by=cy-bh*0.5, seam=1, gap=8;
        CGFloat closeX=NSMaxX(r)-8-bw;
        CGFloat maxX=closeX-gap-bw;
        CGFloat minX=maxX-seam-bw;
        NSColor *pill=LMColor(0xe1eaf7);
        [pill setFill];
        // Left half of connected capsule (Minimize: outer radius 10, inner radius 3).
        NSBezierPath *mp=[NSBezierPath bezierPath];
        [mp moveToPoint:NSMakePoint(minX+10,by)];
        [mp lineToPoint:NSMakePoint(minX+bw-3,by)];
        [mp appendBezierPathWithArcWithCenter:NSMakePoint(minX+bw-3,by+3) radius:3 startAngle:270 endAngle:360];
        [mp lineToPoint:NSMakePoint(minX+bw,by+bh-3)];
        [mp appendBezierPathWithArcWithCenter:NSMakePoint(minX+bw-3,by+bh-3) radius:3 startAngle:0 endAngle:90];
        [mp lineToPoint:NSMakePoint(minX+10,by+bh)];
        [mp appendBezierPathWithArcWithCenter:NSMakePoint(minX+10,by+bh-10) radius:10 startAngle:90 endAngle:180];
        [mp lineToPoint:NSMakePoint(minX,by+10)];
        [mp appendBezierPathWithArcWithCenter:NSMakePoint(minX+10,by+10) radius:10 startAngle:180 endAngle:270];
        [mp closePath];
        [mp fill];
        // Right half of connected capsule (Maximize: inner radius 3, outer radius 10).
        NSBezierPath *xp=[NSBezierPath bezierPath];
        [xp moveToPoint:NSMakePoint(maxX+3,by)];
        [xp lineToPoint:NSMakePoint(maxX+bw-10,by)];
        [xp appendBezierPathWithArcWithCenter:NSMakePoint(maxX+bw-10,by+10) radius:10 startAngle:270 endAngle:360];
        [xp lineToPoint:NSMakePoint(maxX+bw,by+bh-10)];
        [xp appendBezierPathWithArcWithCenter:NSMakePoint(maxX+bw-10,by+bh-10) radius:10 startAngle:0 endAngle:90];
        [xp lineToPoint:NSMakePoint(maxX+3,by+bh)];
        [xp appendBezierPathWithArcWithCenter:NSMakePoint(maxX+3,by+bh-3) radius:3 startAngle:90 endAngle:180];
        [xp lineToPoint:NSMakePoint(maxX,by+3)];
        [xp appendBezierPathWithArcWithCenter:NSMakePoint(maxX+3,by+3) radius:3 startAngle:180 endAngle:270];
        [xp closePath];
        [xp fill];
        // Standalone Close circle.
        LMFill(NSMakeRect(closeX,by,bw,bh),0xe1eaf7,10);
        // Vector strokes matching enabled window style mask bits.
        BOOL canMin=(mask&NSMiniaturizableWindowMask)!=0;
        BOOL canMax=(mask&NSResizableWindowMask)!=0;
        BOOL canClose=(mask&NSClosableWindowMask)!=0;
        NSBezierPath *s;
        [LMColor(canMin?0x3b4a63:0xb8c3d6) setStroke];
        s=[NSBezierPath bezierPath]; [s setLineWidth:1.4]; [s setLineCapStyle:NSRoundLineCapStyle];
        [s moveToPoint:NSMakePoint(minX+6.5,cy+3.5)]; [s lineToPoint:NSMakePoint(minX+bw-6.5,cy+3.5)];
        [s stroke];
        [LMColor(canMax?0x3b4a63:0xb8c3d6) setStroke];
        s=[NSBezierPath bezierPath]; [s setLineWidth:1.4]; [s setLineCapStyle:NSRoundLineCapStyle]; [s setLineJoinStyle:NSRoundLineJoinStyle];
        [s moveToPoint:NSMakePoint(maxX+7,cy-1)]; [s lineToPoint:NSMakePoint(maxX+7,cy-4)]; [s lineToPoint:NSMakePoint(maxX+10,cy-4)];
        [s moveToPoint:NSMakePoint(maxX+bw-7,cy+1)]; [s lineToPoint:NSMakePoint(maxX+bw-7,cy+4)]; [s lineToPoint:NSMakePoint(maxX+bw-10,cy+4)];
        [s stroke];
        [LMColor(canClose?0x3b4a63:0xb8c3d6) setStroke];
        s=[NSBezierPath bezierPath]; [s setLineWidth:1.4]; [s setLineCapStyle:NSRoundLineCapStyle];
        [s moveToPoint:NSMakePoint(closeX+7,cy-3)]; [s lineToPoint:NSMakePoint(closeX+bw-7,cy+3)];
        [s moveToPoint:NSMakePoint(closeX+bw-7,cy-3)]; [s lineToPoint:NSMakePoint(closeX+7,cy+3)];
        [s stroke];
        // Left-aligned bold window title between chip and trailing controls.
        LMLabel(title,NSMinX(r)+34,NSMinY(r)+9,MAX(0,minX-NSMinX(r)-42),12,YES,0x3b4a63);
    }
    NSRect h=[holder frame];
    LMFill(NSMakeRect(NSMidX(h)-12,NSMaxY(h)+7,24,4),0xaebbd0,2);
    LMFill(NSMakeRect(NSMaxX(h)+7,NSMidY(h)-12,4,24),0xaebbd0,2);
    LMFill(NSMakeRect(NSMaxX(h)+5,NSMaxY(h)+5,8,8),GormAccent,4);
    NSString *size=[NSString stringWithFormat:@"%g × %g",NSWidth(h),NSHeight(h)];
    LMLabel(size,NSMinX(h),NSMaxY(h)+12,120,11,NO,GormMuted);
}

- (void)mouseDown:(NSEvent *)e {
    NSPoint p=[self convertPoint:[e locationInWindow] fromView:nil];
    if (!edited) return;
    NSRect h=[holder frame];
    BOOL right=p.x>=NSMaxX(h) && p.x<NSMaxX(h)+16 && p.y>=NSMinY(h) && p.y<NSMaxY(h)+16;
    BOOL bottom=p.y>=NSMaxY(h) && p.y<NSMaxY(h)+16 && p.x>=NSMinX(h) && p.x<NSMaxX(h)+16;
    if (bottom && !right && fabs(p.x-NSMidX(h))>60) bottom=NO;
    if (right && !bottom && fabs(p.y-NSMidY(h))>60) right=NO;
    if (!right && !bottom) {
        [workspace selectObject:NSPointInRect(p,[self chrome]) ? (id)edited : nil];
        return;
    }
    NSSize start=[self contentSize], size=start;
    NSPoint from=[e locationInWindow];
    BOOL changed=NO;
    while ([(e=[[self window] nextEventMatchingMask:NSLeftMouseUpMask|NSLeftMouseDraggedMask]) type]!=NSLeftMouseUp) {
        NSPoint now=[e locationInWindow];
        // The preview stays centred, so each edge follows the pointer at half speed.
        if (right) size.width=MAX(60,floor(start.width+(now.x-from.x)*(NSWidth([self frame])>start.width+2*Margin+1?2:1)));
        if (bottom) size.height=MAX(40,floor(start.height+from.y-now.y));
        [edited setContentSize:size];
        [self tile];
        [[self window] displayIfNeeded];
        changed=YES;
    }
    if (!changed) return;
    [workspace->document touch];
    [workspace selectObject:edited];
}
@end

// The main menu strip and the columns opened from it. Gorm's menu editor owns selection and data.
@implementation GormMenuPane
- (id)initWithWorkspace:(GormWorkspace *)owner strip:(BOOL)flag {
    if (!(self=[super initWithFrame:NSMakeRect(0,0,220,36)])) return nil;
    workspace=owner;
    strip=flag;
    insertion=-1;
    [self registerForDraggedTypes:[NSArray arrayWithObjects:IBMenuPboardType,GormLinkPboardType,nil]];
    return self;
}
- (void)dealloc { [menu release]; [super dealloc]; }
- (BOOL)isFlipped { return YES; }
- (BOOL)isOpaque { return strip; }
- (BOOL)acceptsFirstMouse:(NSEvent *)e { return YES; }
- (BOOL)acceptsFirstResponder { return YES; }
- (void)setMenu:(NSMenu *)m selected:(NSMenuItem *)item {
    ASSIGN(menu,m);
    selected=item;
    [self setNeedsDisplay:YES];
}
- (CGFloat)naturalHeight { return ([menu numberOfItems]+1)*Row+12; }
- (CGFloat)widthOf:(NSMenuItem *)item {
    return ceil([[item title] sizeWithAttributes:[NSDictionary dictionaryWithObject:LMFont(12,YES) forKey:NSFontAttributeName]].width)+22;
}
- (NSRect)rectAt:(NSInteger)index {
    if (!strip) return NSMakeRect(6,6+index*Row,NSWidth([self bounds])-12,Row);
    CGFloat x=14;
    NSInteger i=0, count=[menu numberOfItems];
    for (;i<index && i<count;i++) x+=[self widthOf:(NSMenuItem *)[menu itemAtIndex:i]];
    return NSMakeRect(x,4,index<count ? [self widthOf:(NSMenuItem *)[menu itemAtIndex:index]] : 28,NSHeight([self bounds])-8);
}
- (NSRect)rectOfItem:(NSMenuItem *)item {
    NSInteger index=[menu indexOfItem:item];
    return index<0 || index==NSNotFound ? NSZeroRect : [self rectAt:index];
}
- (NSInteger)indexAt:(NSPoint)p {
    for (NSInteger i=0;i<=[menu numberOfItems];i++) if (NSPointInRect(p,[self rectAt:i])) return i;
    return -1;
}
- (NSMenuItem *)itemAt:(NSPoint)p {
    NSInteger i=[self indexAt:p];
    return i>=0 && i<[menu numberOfItems] ? (NSMenuItem *)[menu itemAtIndex:i] : nil;
}

- (void)drawRect:(NSRect)dirty {
    NSRect b=[self bounds];
    NSInteger count=[menu numberOfItems];
    if (strip) {
        LMFill(b,0xfbfcfe,0);
        LMFill(NSMakeRect(0,NSHeight(b)-1,NSWidth(b),1),GormRule,0);
        if (!menu) {
            LMLabel(@"+  Add Main Menu",18,9,160,12,YES,GormAccent);
            return;
        }
    } else {
        LMFill(b,0xc5cfdf,9);
        LMFill(NSInsetRect(b,1,1),0xffffff,8);
    }
    for (NSInteger i=0;i<count;i++) {
        NSMenuItem *item=(NSMenuItem *)[menu itemAtIndex:i];
        NSRect r=[self rectAt:i];
        BOOL on=item==selected;
        if ([item isSeparatorItem]) {
            if (on) LMFill(r,GormTint,6);
            LMFill(strip ? NSMakeRect(NSMidX(r),NSMinY(r)+6,1,NSHeight(r)-12) : NSMakeRect(NSMinX(r)+8,NSMidY(r),NSWidth(r)-16,1),0xcfd8e6,0);
            continue;
        }
        if (on) LMFill(NSInsetRect(r,1,1),GormAccent,6);
        int ink=on ? 0xffffff : GormInk;
        LMLabel([item title],NSMinX(r)+11,NSMidY(r)-8,NSWidth(r)-(strip?14:62),12,strip,ink);
        if (strip) continue;
        if ([item hasSubmenu]) GormGlyph(@"right",NSMakeRect(NSMaxX(r)-20,NSMidY(r)-6,12,12),on?0xffffff:GormMuted);
        else if ([[item keyEquivalent] length]) {
            NSString *key=[item keyEquivalent], *upper=[key uppercaseString];
            BOOL shift=([item keyEquivalentModifierMask]&NSShiftKeyMask) || ([key isEqual:upper] && ![key isEqual:[key lowercaseString]]);
            LMLabel([NSString stringWithFormat:@"%@⌘%@",shift?@"⇧":@"",upper],NSMaxX(r)-42,NSMidY(r)-8,40,11,NO,on?0xdfe9ff:GormMuted);
        }
    }
    NSRect r=[self rectAt:count];
    if (strip) GormGlyph(@"plus",NSMakeRect(NSMidX(r)-6,NSMidY(r)-6,12,12),GormMuted);
    else {
        GormGlyph(@"plus",NSMakeRect(NSMinX(r)+10,NSMidY(r)-6,12,12),GormAccent);
        LMLabel(@"Add Item",NSMinX(r)+28,NSMidY(r)-8,120,12,YES,GormAccent);
    }
    if (insertion>=0) {
        NSRect at=[self rectAt:insertion];
        LMFill(strip ? NSMakeRect(NSMinX(at)-1,4,2,NSHeight(b)-8) : NSMakeRect(10,NSMinY(at)-1,NSWidth(b)-20,2),GormAccent,0);
    }
}

- (void)changed {
    [menu sizeToFit];
    [workspace->document touch];
}
- (void)insert:(NSArray *)items at:(NSInteger)index {
    for (NSMenuItem *item in items) {
        if (![item isKindOfClass:[NSMenuItem class]]) return;
        [menu insertItem:item atIndex:index++];
    }
    [self changed];
    [workspace selectMenuItem:[items lastObject]];
}
- (void)addItem:(id)sender {
    GormDocument *document=workspace->document;
    NSMenuItem *item=[[[NSMenuItem alloc] initWithTitle:strip?@"Menu":@"Item" action:NULL keyEquivalent:@""] autorelease];
    if (strip) {
        NSMenu *sub=[[[NSMenu allocSubstitute] initWithTitle:@"Menu"] autorelease];
        [sub addItemWithTitle:@"Item" action:NULL keyEquivalent:@""];
        [item setSubmenu:sub];
    }
    [menu addItem:item];
    [document attachObject:item toParent:menu];
    [self changed];
    [workspace selectMenuItem:item];
}

- (void)rename:(NSMenuItem *)item {
    if (!item || [item isSeparatorItem] || field) return;
    NSRect r=NSInsetRect([self rectOfItem:item],3,2);
    r.size.width=MAX(NSWidth(r),90);
    field=[[NSTextField alloc] initWithFrame:r];
    [field setFont:LMFont(12,strip)];
    [field setStringValue:[item title]];
    [field setDelegate:(id)self];
    [self addSubview:field];
    [field selectText:self];
}
- (void)controlTextDidEndEditing:(NSNotification *)note {
    NSTextField *done=field;
    field=nil;
    NSString *title=[done stringValue];
    if ([title length] && ![title isEqual:[selected title]]) {
        [selected setTitle:title];
        if ([selected hasSubmenu]) [[selected submenu] setTitle:title];
        [self changed];
        [workspace selectMenuItem:selected];
    }
    [done performSelector:@selector(removeFromSuperview) withObject:nil afterDelay:0];
    [done autorelease];
    [self setNeedsDisplay:YES];
}
- (void)rightMouseDown:(NSEvent *)e {
    if (!strip) return;
    [super rightMouseDown:e];
}
- (void)otherMouseDown:(NSEvent *)e {
    if (!strip) return;
    [super otherMouseDown:e];
}
- (void)scrollWheel:(NSEvent *)e {
    if (!strip) return;
    [super scrollWheel:e];
}
- (void)keyDown:(NSEvent *)e {
    unichar key=[[e charactersIgnoringModifiers] length] ? [[e charactersIgnoringModifiers] characterAtIndex:0] : 0;
    if ((key==NSDeleteCharacter || key==NSBackspaceCharacter || key==NSDeleteFunctionKey) && selected) {
        [(id)[(id<IB>)[NSApp delegate] selectionOwner] deleteSelection];
        [self changed];
        [workspace showMenu:menu];
    } else if (key=='\r') [self rename:selected];
    else [super keyDown:e];
}

- (void)mouseDown:(NSEvent *)e {
    NSPoint p=[self convertPoint:[e locationInWindow] fromView:nil];
    if (!menu) { [workspace addMainMenu]; return; }
    NSInteger index=[self indexAt:p];
    if (index==[menu numberOfItems]) { [self addItem:self]; return; }
    NSMenuItem *item=[self itemAt:p];
    if (!item) { [workspace showMenu:menu]; return; }
    if ([e modifierFlags]&NSControlKeyMask) {
        [workspace selectMenuItem:item];
        [GormLocalDrag linkFrom:item view:self document:workspace->document event:e];
        return;
    }
    if ([e clickCount]==2) { [self rename:item]; return; }
    [workspace selectMenuItem:item];
    [[self window] makeFirstResponder:self];
    NSPoint start=p;
    while ([(e=[[self window] nextEventMatchingMask:NSLeftMouseUpMask|NSLeftMouseDraggedMask]) type]!=NSLeftMouseUp) {
        p=[self convertPoint:[e locationInWindow] fromView:nil];
        if (insertion<0 && hypot(p.x-start.x,p.y-start.y)<5) continue;
        insertion=[menu numberOfItems];
        for (NSInteger i=0;i<[menu numberOfItems];i++) {
            NSRect r=[self rectAt:i];
            if (strip ? p.x<NSMidX(r) : p.y<NSMidY(r)) { insertion=i; break; }
        }
        [self display];
    }
    NSInteger to=insertion;
    insertion=-1;
    [self setNeedsDisplay:YES];
    if (to<0 || to==index || to==index+1) return;
    [item retain];
    [menu removeItemAtIndex:index];
    [menu insertItem:item atIndex:to>index?to-1:to];
    [item release];
    [self changed];
    [workspace selectMenuItem:item];
}

- (NSDragOperation)draggingEntered:(id<NSDraggingInfo>)sender { return [self draggingUpdated:sender]; }
- (NSDragOperation)draggingUpdated:(id<NSDraggingInfo>)sender {
    NSPoint p=[self convertPoint:[sender draggingLocation] fromView:nil];
    if ([[[sender draggingPasteboard] types] containsObject:GormLinkPboardType]) {
        id delegate=[NSApp delegate];
        link=[self itemAt:p];
        if (link==[delegate connectSource]) link=nil;
        [delegate displayConnectionBetween:[delegate connectSource] and:link];
        return link ? NSDragOperationLink : NSDragOperationNone;
    }
    if (!menu) return NSDragOperationNone;
    insertion=[menu numberOfItems];
    for (NSInteger i=0;i<[menu numberOfItems];i++) {
        NSRect r=[self rectAt:i];
        if (strip ? p.x<NSMidX(r) : p.y<NSMidY(r)) { insertion=i; break; }
    }
    [self setNeedsDisplay:YES];
    return NSDragOperationCopy;
}
- (void)draggingExited:(id<NSDraggingInfo>)sender {
    if ([[[sender draggingPasteboard] types] containsObject:GormLinkPboardType])
        [[NSApp delegate] displayConnectionBetween:[[NSApp delegate] connectSource] and:nil];
    insertion=-1;
    link=nil;
    [self setNeedsDisplay:YES];
}
- (BOOL)prepareForDragOperation:(id<NSDraggingInfo>)sender { return YES; }
- (BOOL)performDragOperation:(id<NSDraggingInfo>)sender {
    NSInteger at=insertion;
    insertion=-1;
    if ([[[sender draggingPasteboard] types] containsObject:GormLinkPboardType]) {
        if (!link) return NO;
        [[NSApp delegate] displayConnectionBetween:[[NSApp delegate] connectSource] and:link];
        [[NSApp delegate] startConnecting];
        return YES;
    }
    [self insert:[workspace->document pasteType:IBMenuPboardType fromPasteboard:[sender draggingPasteboard] parent:menu] at:at];
    return YES;
}
@end
